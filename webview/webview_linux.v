// Linux backend for vulpi.webview using GTK 3 and WebKitGTK 4.1.
//
// Headless safety: `create_backend` validates the config and checks the
// display environment (DISPLAY / WAYLAND_DISPLAY) before any GTK call,
// and then uses gtk_init_check (never gtk_init), so a missing or broken
// display returns NoDisplayError / BackendError instead of aborting.
//
// Thread affinity: all methods must run on the main thread, the thread
// that created the view. Ownership: LinuxWebView owns the GTK window;
// destroying the window destroys the contained WebKitWebView.
module webview

import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc

// LinuxViewState pins per-view navigation policy, lifecycle hooks, page generation,
// live guard status, event stream, and content filter store path for one LinuxWebView.
@[heap]
struct LinuxViewState {
mut:
	cfg                  Config
	window               voidptr
	view                 voidptr
	page_generation      u64 = 1
	has_committed        bool
	filter_store_dir     string
	content_rules_active bool
	event_stream         voidptr
	min_width            int
	min_height           int
	max_width            int
	max_height           int
	resizable            bool = true
	closable             bool = true
	minimizable          bool = true
	maximizable          bool = true
	win_size             WindowSize
	children             map[string]&LinuxChildWebView
}

// LinuxGuardRegistry pins per-view navigation guards, scheme registrations, and states.
@[heap]
struct LinuxGuardRegistry {
mut:
	mu                     &sync.Mutex = sync.new_mutex()
	registered_ctx_schemes map[string]bool
	guards                 map[u64]&LinuxViewState
	view_ptr_to_id         map[u64]u64
	pending_filters        map[u64]&LinuxFilterCtx
	pending_scheme_states  map[u64]&LinuxAsyncSchemeState
}

const g_linux_registry = &LinuxGuardRegistry{
	mu: sync.new_mutex()
}

// LinuxFilterCtx tracks one asynchronous WebKitUserContentFilterStore save.
@[heap]
struct LinuxFilterCtx {
mut:
	done      bool
	ok        bool
	err_msg   string
	view_id   u64
	schemes   []string
	rule_gate &SchemeGate = unsafe { nil }
}

// LinuxWebView is the Linux WebView backend (GTK 3 + WebKitGTK 4.1).
// Its native handles are borrowed from GTK/WebKitGTK and are released
// only by `close`; do not copy this struct after creation.
pub struct LinuxWebView {
mut:
	// window is the GtkWindow handle (voidptr to C.GtkWidget).
	window voidptr
	// view is the WebKitWebView handle contained in `window`.
	view voidptr
	// manager is the borrowed WebKitUserContentManager handle.
	manager voidptr
	// web_context is the custom WebKitWebContext when data_dir/cache_dir is set.
	web_context voidptr
	// cfg is the validated configuration used at creation.
	cfg Config
	// bridge_ctx is the heap bridge state kept as signal user_data.
	bridge_ctx &BridgeContext
	// view_id is the WindowManager / BridgeContext registry id.
	view_id u64
	// signal_handler_id is the GLib signal id for the bridge callback.
	signal_handler_id u64
	// policy_handler_id is the GLib signal id for decide-policy.
	policy_handler_id u64
	// permission_handler_id is the GLib signal id for permission-request.
	permission_handler_id u64
	// load_handler_id is the GLib signal id for load-changed.
	load_handler_id u64
	// load_failed_handler_id is the GLib signal id for load-failed.
	load_failed_handler_id u64
	// process_term_handler_id is the GLib signal id for web-process-terminated.
	process_term_handler_id u64
	// devtools_shortcut_id is the GLib signal id for Ctrl+Shift+I devtools shortcut.
	devtools_shortcut_id u64
	// close_handler_id is the GLib signal id for WebKitWebView::close.
	close_handler_id u64
	// delete_handler_id is the GLib signal id for delete-event.
	delete_handler_id u64
	// destroy_handler_id is the GLib signal id for destroy.
	destroy_handler_id u64
	// configure_handler_id is the GLib signal id for configure-event.
	configure_handler_id u64
	// show_fallback_timer_id is the GLib timeout source for show_fallback_timeout_ms.
	show_fallback_timer_id u32
	// guards records runtime security guard probes captured at view creation.
	guards GuardStatus
	// filter_store_dir is the private per-PID filter directory to clean on close.
	filter_store_dir string
	// closed records whether `close` has released the window.
	closed bool
}

// on_linux_eval_check logs any JS evaluation error from fire-and-forget eval (`SEC-3`).
fn on_linux_eval_check(source_object voidptr, res voidptr, _user_data voidptr) {
	unsafe {
		mut gerr := voidptr(nil)
		jsc_val := C.webkit_web_view_evaluate_javascript_finish(source_object, res, &gerr)
		if gerr != nil {
			c_msg := C.vulpi_gtk_gerror_message(gerr)
			if c_msg != nil {
				eprintln('vulpi.webview: linux eval failed: ${c_msg.vstring()}')
			}
			C.g_error_free(gerr)
			return
		}
		if jsc_val != nil {
			C.g_object_unref(jsc_val)
		}
	}
}

// linux_eval_script_raw evaluates a raw JS script on a WebKitWebView pointer.
fn linux_eval_script_raw(view voidptr, script string) {
	if view == unsafe { nil } || script == '' {
		return
	}
	unsafe {
		C.webkit_web_view_evaluate_javascript(view, script.str, -1, nil, nil, nil,
			voidptr(on_linux_eval_check), nil)
	}
}

// on_linux_idle_dispatch runs one queued `dispatch_main` task on the GTK
// main loop and returns 0 (`G_SOURCE_REMOVE`) so GLib removes the idle source.
fn on_linux_idle_dispatch(data voidptr) i32 {
	task_id := u64(data)
	run_dispatched_task(task_id)
	return 0
}

// ensure_linux_protocol_registered registers `vulpi://` and all configured
// custom URI schemes on `ctx` (or the default `WebKitWebContext`) as secure & CORS-enabled.
fn ensure_linux_protocol_registered(ctx_ptr voidptr, schemes []string) {
	unsafe {
		ctx := if ctx_ptr != nil { ctx_ptr } else { C.webkit_web_context_get_default() }
		if ctx == nil {
			return
		}
		ctx_key := u64(ctx)
		mut to_register := []string{}
		mut reg := g_linux_registry
		reg.mu.lock()
		for s in schemes {
			norm := s.trim_space().to_lower()
			if norm == '' {
				continue
			}
			key := '${ctx_key}:${norm}'
			if !reg.registered_ctx_schemes[key] {
				reg.registered_ctx_schemes[key] = true
				to_register << norm
			}
		}
		reg.mu.unlock()
		if to_register.len == 0 {
			return
		}
		sec := C.webkit_web_context_get_security_manager(ctx)
		for scheme in to_register {
			C.webkit_web_context_register_uri_scheme(ctx, scheme.str,
				voidptr(on_linux_uri_scheme), nil, nil)
			if sec != nil {
				C.webkit_security_manager_register_uri_scheme_as_secure(sec, scheme.str)
				C.webkit_security_manager_register_uri_scheme_as_cors_enabled(sec,
					scheme.str)
			}
		}
	}
}

@[heap]
struct LinuxHeaderCollector {
mut:
	headers     map[string]string
	raw_headers [][2]string
}

fn on_linux_collect_scheme_header(user_data voidptr, name_c &char, val_c &char) {
	if user_data == unsafe { nil } || name_c == unsafe { nil } {
		return
	}
	mut col := &LinuxHeaderCollector(user_data)
	name := unsafe { name_c.vstring().clone() }
	val := if val_c != unsafe { nil } { unsafe { val_c.vstring().clone() } } else { '' }
	if name !in col.headers {
		col.headers[name] = val
	}
	col.raw_headers << [name, val]!
}

@[heap]
struct LinuxAsyncSchemeState {
mut:
	mu           &sync.Mutex = sync.new_mutex()
	request      voidptr
	dispatch_tid u64
	resolved     bool
	succeeded    bool
	resp         ProtocolResponse
	err_msg      string
	finished     bool
}

fn finish_linux_scheme_request(request voidptr, ok bool, resp ProtocolResponse, err_msg string) {
	unsafe {
		if request == nil {
			close_protocol_fd(resp.file_fd)
			return
		}
		if !ok {
			close_protocol_fd(resp.file_fd)
			quark := C.g_quark_from_static_string(c'vulpi-protocol')
			gerr := C.g_error_new_literal(quark, 400, err_msg.str)
			C.webkit_uri_scheme_request_finish_error(request, gerr)
			C.g_error_free(gerr)
			return
		}
		mut stream := voidptr(nil)
		mut stream_len := i64(0)
		if resp.file_fd >= 0 {
			byte_len := if resp.is_partial {
				resp.range_end - resp.range_start + 1
			} else {
				resp.total_size
			}
			stream = C.vulpi_gtk_open_bounded_fd_stream(i32(resp.file_fd), resp.range_start,
				byte_len)
			if stream == nil {
				quark := C.g_quark_from_static_string(c'vulpi-protocol')
				gerr := C.g_error_new_literal(quark, 404, c'failed to open protocol descriptor')
				C.webkit_uri_scheme_request_finish_error(request, gerr)
				C.g_error_free(gerr)
				return
			}
			stream_len = i64(byte_len)
		} else if resp.file_path != '' {
			byte_len := if resp.is_partial {
				resp.range_end - resp.range_start + 1
			} else {
				resp.total_size
			}
			stream = C.vulpi_gtk_open_bounded_file_stream_ex(resp.file_path.str,
				resp.range_start, byte_len, if resp.file_nofollow { i32(1) } else { i32(0) },
				resp.file_dev, resp.file_inode)
			if stream == nil {
				quark := C.g_quark_from_static_string(c'vulpi-protocol')
				gerr := C.g_error_new_literal(quark, 404, c'failed to open protocol file')
				C.webkit_uri_scheme_request_finish_error(request, gerr)
				C.g_error_free(gerr)
				return
			}
			stream_len = i64(byte_len)
		} else {
			body_len := resp.body.len
			stream_len = i64(body_len)
			if body_len > 0 {
				buf := C.g_malloc(u64(body_len))
				if buf == nil {
					quark := C.g_quark_from_static_string(c'vulpi-protocol')
					gerr := C.g_error_new_literal(quark, 500, c'out of memory')
					C.webkit_uri_scheme_request_finish_error(request, gerr)
					C.g_error_free(gerr)
					return
				}
				C.memcpy(buf, resp.body.data, u64(body_len))
				stream = C.g_memory_input_stream_new_from_data(buf, i64(body_len),
					voidptr(C.g_free))
			} else {
				stream = C.g_memory_input_stream_new_from_data(nil, 0, nil)
			}
		}
		if stream == nil {
			quark := C.g_quark_from_static_string(c'vulpi-protocol')
			gerr := C.g_error_new_literal(quark, 500, c'failed to create response stream')
			C.webkit_uri_scheme_request_finish_error(request, gerr)
			C.g_error_free(gerr)
			return
		}
		scheme_resp := C.webkit_uri_scheme_response_new(stream, stream_len)
		if scheme_resp == nil {
			C.g_object_unref(stream)
			quark := C.g_quark_from_static_string(c'vulpi-protocol')
			gerr := C.g_error_new_literal(quark, 500, c'failed to create scheme response')
			C.webkit_uri_scheme_request_finish_error(request, gerr)
			C.g_error_free(gerr)
			return
		}
		C.webkit_uri_scheme_response_set_status(scheme_resp, u32(resp.status),
			resp.reason.str)
		C.webkit_uri_scheme_response_set_content_type(scheme_resp, resp.mime_type.str)
		headers := C.soup_message_headers_new(1) // 1 = SOUP_MESSAGE_HEADERS_RESPONSE
		if headers != nil {
			mut has_ct := false
			for k, v in resp.headers {
				if k.to_lower() == 'content-type' {
					has_ct = true
				}
				C.soup_message_headers_append(headers, k.str, v.str)
			}
			if !has_ct && resp.mime_type != '' {
				C.soup_message_headers_append(headers, c'Content-Type', resp.mime_type.str)
			}
			C.webkit_uri_scheme_response_set_http_headers(scheme_resp, headers)
		}
		C.webkit_uri_scheme_request_finish_with_response(request, scheme_resp)
		C.g_object_unref(scheme_resp)
		C.g_object_unref(stream)
	}
}

fn on_linux_scheme_idle_finish(user_data voidptr) i32 {
	if user_data == unsafe { nil } {
		return 0
	}
	mut st := &LinuxAsyncSchemeState(user_data)
	st.mu.lock()
	if st.finished {
		st.mu.unlock()
		return 0
	}
	st.finished = true
	req := st.request
	ok := st.succeeded
	resp := st.resp
	err_msg := st.err_msg
	st.request = unsafe { nil }
	st.resp = ProtocolResponse{}
	st.err_msg = ''
	st.mu.unlock()
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	reg.pending_scheme_states.delete(u64(user_data))
	reg.mu.unlock()
	finish_linux_scheme_request(req, ok, resp, err_msg)
	unsafe {
		if req != nil {
			C.g_object_unref(req)
		}
	}
	return 0
}

fn on_linux_scheme_reply(user_data voidptr, resp ProtocolResponse) {
	if user_data == unsafe { nil } {
		close_protocol_fd(resp.file_fd)
		return
	}
	mut st := &LinuxAsyncSchemeState(user_data)
	st.mu.lock()
	if st.finished || st.resolved {
		st.mu.unlock()
		close_protocol_fd(resp.file_fd)
		return
	}
	st.resolved = true
	st.succeeded = true
	sync_now := st.dispatch_tid == current_thread_id()
	mut req := unsafe { nil }
	if sync_now {
		st.finished = true
		req = st.request
		st.request = unsafe { nil }
		st.resp = ProtocolResponse{}
		st.err_msg = ''
	} else {
		st.resp = resp
	}
	st.mu.unlock()
	if sync_now {
		mut r2 := unsafe { g_linux_registry }
		r2.mu.lock()
		r2.pending_scheme_states.delete(u64(user_data))
		r2.mu.unlock()
		finish_linux_scheme_request(req, true, resp, '')
		unsafe {
			if req != nil {
				C.g_object_unref(req)
			}
		}
	} else {
		unsafe {
			C.vulpi_gtk_idle_add(voidptr(on_linux_scheme_idle_finish), user_data)
		}
	}
}

fn on_linux_scheme_fail(user_data voidptr, reason string) {
	if user_data == unsafe { nil } {
		return
	}
	mut st := &LinuxAsyncSchemeState(user_data)
	st.mu.lock()
	if st.finished || st.resolved {
		st.mu.unlock()
		return
	}
	st.resolved = true
	st.succeeded = false
	sync_now := st.dispatch_tid == current_thread_id()
	mut req := unsafe { nil }
	if sync_now {
		st.finished = true
		req = st.request
		st.request = unsafe { nil }
		st.resp = ProtocolResponse{}
		st.err_msg = ''
	} else {
		st.err_msg = reason
	}
	st.mu.unlock()
	if sync_now {
		mut r2 := unsafe { g_linux_registry }
		r2.mu.lock()
		r2.pending_scheme_states.delete(u64(user_data))
		r2.mu.unlock()
		finish_linux_scheme_request(req, false, ProtocolResponse{}, reason)
		unsafe {
			if req != nil {
				C.g_object_unref(req)
			}
		}
	} else {
		unsafe {
			C.vulpi_gtk_idle_add(voidptr(on_linux_scheme_idle_finish), user_data)
		}
	}
}

// handle_linux_event_stream opens a long-lived non-script `vulpi://ipc-bin/__events`
// stream for `webview_id` so native-to-JS events never invoke host JS evaluation
// and never consume transient user activation.
fn handle_linux_event_stream(request voidptr, req ProtocolRequest, webview_id u64) bool {
	if webview_id == 0 || req.method.to_upper() != 'GET' {
		return false
	}
	parsed := parse_protocol_uri(req.uri) or { return false }
	if parsed.scheme != 'vulpi' || parsed.host != 'ipc-bin' || parsed.path != '__events' {
		return false
	}
	if is_child_frame_request(req) {
		finish_linux_scheme_request(request, true, finalize_native_body_error(req, 403,
			'Forbidden', 'Child frame event stream denied', 'ipc_bin_forbidden_child_frame'),
			'')
		return true
	}
	mut bctx := lookup_bridge_context(webview_id) or { unsafe { nil } }
	if bctx == unsafe { nil } || bctx.frame_token.trim_space() == '' {
		finish_linux_scheme_request(request, true, finalize_native_body_error(req, 403,
			'Forbidden', 'Event stream unavailable', 'capability_denied'), '')
		return true
	}
	req_tok := req.header('X-Vulpi-Frame-Token').trim_space()
	if req_tok == '' || !bridge_token_match(req_tok, bctx.frame_token) {
		finish_linux_scheme_request(request, true, finalize_native_body_error(req, 403,
			'Forbidden', 'Missing or invalid frame token for event stream', 'capability_denied'),
			'')
		return true
	}
	mut preg := default_protocol_registry()
	preg.mu.lock()
	cors_origin := effective_request_cors_origin(req, preg.cors_origin, preg.dev_origins)
	base_cors := preg.cors_origin
	allowed_origins := preg.ipc_bin_allowed_origins.clone()
	dev_origins := preg.dev_origins.clone()
	preg.mu.unlock()
	caller_origin := if req.header('Origin').trim_space() != '' {
		req.header('Origin').trim_space()
	} else {
		req.request_origin.trim_space()
	}
	if req.request_origin.trim_space().to_lower() == 'null'
		|| !is_ipc_bin_origin_trusted(caller_origin, base_cors, allowed_origins, dev_origins) {
		finish_linux_scheme_request(request, true, finalize_native_body_error(req, 403,
			'Forbidden', 'Untrusted origin for event stream', 'capability_denied'), '')
		return true
	}
	unsafe {
		stream := C.vulpi_gtk_event_stream_new()
		if stream == nil {
			finish_linux_scheme_request(request, false, ProtocolResponse{},
				'failed to allocate event stream')
			return true
		}
		// Flush an empty NDJSON separator immediately so WebKit resolves fetch()
		// headers without waiting for the first application event.
		C.vulpi_gtk_event_stream_push(stream, c'\n', 1)
		mut old_stream := voidptr(nil)
		mut reg := g_linux_registry
		reg.mu.lock()
		if mut st := reg.guards[webview_id] {
			old_stream = st.event_stream
			C.g_object_ref(stream)
			st.event_stream = stream
		}
		reg.mu.unlock()
		if old_stream != nil {
			C.vulpi_gtk_event_stream_close_and_unref(old_stream)
		}
		scheme_resp := C.webkit_uri_scheme_response_new(stream, -1)
		if scheme_resp == nil {
			C.g_object_unref(stream)
			finish_linux_scheme_request(request, false, ProtocolResponse{},
				'failed to create event stream response')
			return true
		}
		C.webkit_uri_scheme_response_set_status(scheme_resp, u32(200), c'OK')
		C.webkit_uri_scheme_response_set_content_type(scheme_resp,
			c'application/x-ndjson; charset=utf-8')
		headers := C.soup_message_headers_new(1)
		if headers != nil {
			C.soup_message_headers_append(headers, c'Content-Type',
				c'application/x-ndjson; charset=utf-8')
			C.soup_message_headers_append(headers, c'Cache-Control', c'no-store')
			C.soup_message_headers_append(headers, c'X-Content-Type-Options', c'nosniff')
			if cors_origin != '' {
				C.soup_message_headers_append(headers, c'Access-Control-Allow-Origin',
					cors_origin.str)
				C.soup_message_headers_append(headers, c'Access-Control-Expose-Headers',
					default_exposed_cors_headers.str)
			}
			C.webkit_uri_scheme_response_set_http_headers(scheme_resp, headers)
		}
		C.webkit_uri_scheme_request_finish_with_response(request, scheme_resp)
		C.g_object_unref(scheme_resp)
		C.g_object_unref(stream)
	}
	return true
}

// on_linux_uri_scheme handles `vulpi://` and custom scheme requests through `ProtocolRegistry`.
fn on_linux_uri_scheme(request voidptr, _user_data voidptr) {
	unsafe {
		if request == nil {
			return
		}
		c_uri := C.webkit_uri_scheme_request_get_uri(request)
		if c_uri == nil {
			return
		}
		raw_uri := c_uri.vstring().clone()
		c_method := C.vulpi_gtk_scheme_request_method(request)
		method := if c_method != nil { c_method.vstring().clone() } else { 'GET' }
		mut col := &LinuxHeaderCollector{}
		C.vulpi_gtk_scheme_request_headers(request, voidptr(on_linux_collect_scheme_header),
			voidptr(col))
		c_range := C.vulpi_gtk_scheme_request_header(request, c'Range')
		range_hdr := if c_range != nil { c_range.vstring().clone() } else { '' }
		if range_hdr != '' && 'Range' !in col.headers {
			col.headers['Range'] = range_hdr
		}
		view_ptr := C.vulpi_gtk_scheme_request_view(request)
		mut webview_id := u64(0)
		mut max_body := ipc.default_max_message_bytes
		if view_ptr != nil {
			mut reg := g_linux_registry
			reg.mu.lock()
			webview_id = reg.view_ptr_to_id[u64(view_ptr)]
			if st_g := reg.guards[webview_id] {
				if st_g.cfg.max_payload_bytes > 0 {
					max_body = st_g.cfg.max_payload_bytes
				}
			}
			reg.mu.unlock()
		}
		if webview_id != 0 {
			max_body = effective_scheme_body_limit(lookup_bridge_context(webview_id) or {
				unsafe { nil }
			}, raw_uri, max_body)
		}
		fk := match C.vulpi_gtk_scheme_request_frame_kind(request) {
			1 { FrameKind.main }
			2 { FrameKind.child }
			else { FrameKind.unknown }
		}
		c_orig := C.vulpi_gtk_scheme_request_header(request, c'Origin')
		req_origin := if c_orig != nil { c_orig.vstring().clone() } else { '' }
		_, raw_host, raw_path, _ := split_uri_raw(raw_uri) or { '', '', '', '' }
		base_req := ProtocolRequest{
			uri:            raw_uri
			method:         method
			headers:        col.headers
			raw_headers:    col.raw_headers
			range:          range_hdr
			raw_range:      range_hdr
			raw_host:       raw_host
			raw_path:       raw_path
			frame_kind:     fk
			request_origin: req_origin
			webview_id:     webview_id
		}
		if handle_linux_event_stream(request, base_req, webview_id) {
			return
		}
		mut body_bytes := []u8{}
		mut body_len := i32(0)
		mut too_large := i32(0)
		mut read_error := i32(0)
		raw_body := C.vulpi_gtk_scheme_request_body(request, u64(max_body), &body_len,
			&too_large, &read_error)
		if read_error != 0 {
			if raw_body != nil {
				C.g_free(raw_body)
			}
			finish_linux_scheme_request(request, true, finalize_native_body_error(base_req,
				400, 'Bad Request', 'request body read failed', 'body_read_error'), '')
			return
		}
		if too_large != 0 {
			if raw_body != nil {
				C.g_free(raw_body)
			}
			msg := format_payload_too_large_message(base_req, max_body)
			finish_linux_scheme_request(request, true, finalize_native_body_error(base_req,
				413, 'Payload Too Large', msg, 'payload_too_large'), '')
			return
		}
		if raw_body != nil && body_len > 0 {
			body_bytes = []u8{len: int(body_len)}
			C.memcpy(body_bytes.data, raw_body, u64(body_len))
		}
		if raw_body != nil {
			C.g_free(raw_body)
		}
		full_req := ProtocolRequest{
			...base_req
			body: body_bytes
		}
		if len_err := validate_request_body_length(full_req) {
			finish_linux_scheme_request(request, true, len_err, '')
			return
		}

		C.g_object_ref(request)
		mut st := &LinuxAsyncSchemeState{
			request:      request
			dispatch_tid: current_thread_id()
		}
		mut reg := g_linux_registry
		reg.mu.lock()
		reg.pending_scheme_states[u64(voidptr(st))] = st
		reg.mu.unlock()
		resolve_native_protocol_request_async_raw(full_req, voidptr(st),
			on_linux_scheme_reply, on_linux_scheme_fail)
	}
}

// on_linux_decide_policy enforces navigation allowlist and denies external popups.
fn on_linux_decide_policy(_web_view voidptr, decision voidptr, decision_type i32, user_data voidptr) bool {
	unsafe {
		if decision == nil {
			return false
		}
		view_id := u64(user_data)
		mut reg := g_linux_registry
		reg.mu.lock()
		guard := reg.guards[view_id] or {
			reg.mu.unlock()
			return false
		}
		reg.mu.unlock()
		// 0 = WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION
		// 1 = WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION
		if decision_type == 1 {
			action := C.webkit_navigation_policy_decision_get_navigation_action(decision)
			mut target := ''
			if action != nil {
				req := C.webkit_navigation_action_get_request(action)
				if req != nil {
					c_uri := C.webkit_uri_request_get_uri(req)
					if c_uri != nil {
						target = c_uri.vstring().clone()
					}
				}
			}
			if guard.cfg.on_new_window != none {
				mut src_origin := ''
				if _web_view != nil {
					c_src := C.webkit_web_view_get_uri(_web_view)
					if c_src != nil {
						src_origin = extract_origin(c_src.vstring().clone())
					}
				}
				dec := evaluate_new_window_request(NewWindowRequest{
					url:              target
					source_window_id: int(view_id)
					source_origin:    src_origin
				}, guard.cfg)
				C.webkit_policy_decision_ignore(decision)
				if dec.action == .allow_in_current && _web_view != nil && target != '' {
					C.webkit_web_view_load_uri(_web_view, target.str)
				}
				return true
			}
			ctx_ok := if guard.cfg.navigation_context_filter != unsafe { nil } {
				guard.cfg.navigation_context_filter(NavigationDecisionContext{
					target_url: target
					phase:      .new_window
					frame_kind: .unknown
				})
			} else {
				true
			}
			if !ctx_ok
				|| (guard.cfg.navigation_filter != unsafe { nil }
					&& !guard.cfg.navigation_filter(target, false))
				|| !should_allow_popup(target, guard.cfg) {
				C.webkit_policy_decision_ignore(decision)
				return true
			}
			return false
		}
		if decision_type == 0 {
			action := C.webkit_navigation_policy_decision_get_navigation_action(decision)
			if action == nil {
				return false
			}
			req := C.webkit_navigation_action_get_request(action)
			if req == nil {
				return false
			}
			c_uri := C.webkit_uri_request_get_uri(req)
			if c_uri == nil {
				return false
			}
			target := c_uri.vstring().clone()
			kind := match C.vulpi_gtk_decision_frame_kind(decision) {
				1 { NavFrameKind.main_frame }
				0 { NavFrameKind.sub_frame }
				else { NavFrameKind.unknown }
			}
			// WebKitGTK does not report the target frame of an action, so
			// `.unknown` navigations that the host policy treats differently
			// per frame kind (`.defer`) are enforced in the response phase.
			if navigation_context_decision(NavigationDecisionContext{
				target_url: target
				phase:      .request
				frame_kind: kind
			}, guard.cfg) == .deny {
				C.webkit_policy_decision_ignore(decision)
				return true
			}
		}
		// 2 = WEBKIT_POLICY_DECISION_TYPE_RESPONSE: WebKit reports reliably
		// whether the resource belongs to the main frame. Re-check it with
		// the real frame kind; fail closed when it cannot be determined.
		if decision_type == 2 {
			mut c_uri := &char(nil)
			is_main := C.vulpi_gtk_response_frame_info(decision, &c_uri)
			if is_main < 0 || c_uri == nil
				|| !check_navigation_with_context(NavigationDecisionContext{
					target_url: c_uri.vstring().clone()
					phase:      .response
					frame_kind: if is_main == 1 {
						NavFrameKind.main_frame
					} else {
						NavFrameKind.sub_frame
					}
				}, guard.cfg) {
				C.webkit_policy_decision_ignore(decision)
				return true
			}
			if C.vulpi_gtk_response_should_download(decision) != 0 {
				C.vulpi_gtk_policy_download(decision)
				return true
			}
		}
		return false
	}
}

// on_linux_permission_request answers a WebKit `permission-request` signal
// from `Config.permissions`. Every request is answered here, so WebKit's
// default handling never runs. Unknown request types, a missing guard, and
// any request not granted by an explicit capability are denied.
fn on_linux_permission_request(web_view voidptr, request voidptr, user_data voidptr) bool {
	unsafe {
		if request == nil {
			return true
		}
		view_id := u64(user_data)
		mut reg := g_linux_registry
		reg.mu.lock()
		guard := reg.guards[view_id] or {
			reg.mu.unlock()
			C.vulpi_gtk_permission_respond(request, 0)
			return true
		}
		reg.mu.unlock()
		mut page_uri := ''
		if web_view != nil {
			c_uri := C.webkit_web_view_get_uri(web_view)
			if c_uri != nil {
				page_uri = c_uri.vstring().clone()
			}
		}
		kinds := permission_kinds_from_native_code(C.vulpi_gtk_permission_kind(request))
		decision := decide_permission_request(guard.cfg.permissions, guard.cfg.permission_window,
			kinds, page_uri)
		C.vulpi_gtk_permission_respond(request, if decision.allowed { 1 } else { 0 })
		return true
	}
}

// on_linux_geometry_event emits `window:moved` and `window:resized` on GtkWindow configure.
fn on_linux_geometry_event(user_data voidptr, is_resize int, a int, b int) {
	if user_data == unsafe { nil } {
		return
	}
	ctx := &BridgeContext(user_data)
	if is_resize != 0 {
		emit_window_resized_event(ctx, a, b)
		linux_resize_children_for_window(ctx.view_id, a, b)
	} else {
		emit_window_moved_event(ctx, a, b)
	}
}

fn on_linux_focus_event(user_data voidptr, focused_code i32) {
	if user_data == unsafe { nil } {
		return
	}
	ctx := &BridgeContext(user_data)
	focused := focused_code != 0
	emit_window_focus_changed_event(ctx, focused)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[ctx.view_id] or {
		reg.mu.unlock()
		return
	}
	cb := st.cfg.on_focus_changed
	reg.mu.unlock()
	if cb_fn := cb {
		cb_fn(int(ctx.view_id), focused)
	}
}

fn on_linux_scale_event(user_data voidptr, scale f64, width i32, height i32) {
	if user_data == unsafe { nil } {
		return
	}
	ctx := &BridgeContext(user_data)
	emit_window_scale_changed_event(ctx, scale, int(width), int(height))
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[ctx.view_id] or {
		reg.mu.unlock()
		return
	}
	cb := st.cfg.on_scale_changed
	reg.mu.unlock()
	if cb_fn := cb {
		cb_fn(int(ctx.view_id), scale, int(width), int(height))
	}
}

fn on_linux_theme_event(user_data voidptr, is_dark i32) {
	if user_data == unsafe { nil } {
		return
	}
	ctx := &BridgeContext(user_data)
	theme := if is_dark != 0 { WindowTheme.dark } else { WindowTheme.light }
	emit_window_theme_changed_event(ctx, theme)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[ctx.view_id] or {
		reg.mu.unlock()
		return
	}
	cb := st.cfg.on_theme_changed
	reg.mu.unlock()
	if cb_fn := cb {
		cb_fn(int(ctx.view_id), theme)
	}
}

// on_linux_dnd_event maps GTK3 drag signals onto `FileDropEvent`.
fn on_linux_dnd_event(user_data voidptr, kind int, paths_ptr &&char, count int, x f64, y f64) {
	if user_data == unsafe { nil } {
		return
	}
	ctx := &BridgeContext(user_data)
	mut paths := []string{}
	unsafe {
		if paths_ptr != nil && count > 0 {
			for i in 0 .. count {
				p := paths_ptr[i]
				if p != nil {
					paths << p.vstring().clone()
				}
			}
		}
	}
	ev_kind := match kind {
		0 { FileDropEventKind.enter }
		1 { FileDropEventKind.over }
		2 { FileDropEventKind.drop }
		else { FileDropEventKind.leave }
	}
	emit_file_drop_event(ctx, FileDropEvent{
		kind:  ev_kind
		paths: paths
		x:     x
		y:     y
	})
}

// on_linux_filter_ready opens the associated per-webview SchemeGates when content rules compile.
fn on_linux_filter_ready(user_data voidptr, ok i32, err_c &char) {
	if user_data == unsafe { nil } {
		return
	}
	mut fctx := &LinuxFilterCtx(user_data)
	fctx.ok = ok != 0
	fctx.err_msg = if err_c != unsafe { nil } { unsafe { err_c.vstring().clone() } } else { '' }
	fctx.done = true
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	reg.pending_filters.delete(u64(user_data))
	mut guard_opt := &LinuxViewState{}
	if mut guard_state := reg.guards[fctx.view_id] {
		guard_state.content_rules_active = fctx.ok
		guard_opt = guard_state
	}
	view_ptr := guard_opt.view
	rules_cb := guard_opt.cfg.on_content_rules_compiled
	reg.mu.unlock()
	if fctx.rule_gate != unsafe { nil } {
		if fctx.ok {
			fctx.rule_gate.set_ready()
		} else {
			fctx.rule_gate.set_failed(if fctx.err_msg != '' {
				fctx.err_msg
			} else {
				'content rule compilation failed'
			})
		}
	}
	mut p_reg := default_protocol_registry()
	if fctx.ok {
		for s in fctx.schemes {
			p_reg.mark_webview_scheme_ready(fctx.view_id, s)
		}
	} else {
		msg := if fctx.err_msg != '' { fctx.err_msg } else { 'content rule compilation failed' }
		for s in fctx.schemes {
			p_reg.mark_webview_scheme_failed(fctx.view_id, s, msg)
		}
	}
	if view_ptr != unsafe { nil } {
		linux_eval_script_raw(view_ptr, bridge_content_rules_status_script(ContentRulesStatusEvent{
			ok:            fctx.ok
			error_message: fctx.err_msg
		}))
	}
	if cb := rules_cb {
		cb(int(fctx.view_id), fctx.ok, fctx.err_msg)
	}
}

fn on_linux_load_changed(user_data voidptr, phase_code i32, uri_c &char) {
	view_id := u64(user_data)
	url := if uri_c != unsafe { nil } { unsafe { uri_c.vstring().clone() } } else { '' }
	phase := match phase_code {
		0 { PageLoadPhase.started }
		2 { PageLoadPhase.committed }
		3 { PageLoadPhase.finished }
		else { return }
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut state := reg.guards[view_id] or {
		reg.mu.unlock()
		return
	}
	if phase == .committed {
		if state.has_committed {
			state.page_generation++
		} else {
			state.has_committed = true
		}
	}
	gen := state.page_generation
	cb := state.cfg.on_page_load
	reg.mu.unlock()
	if cb_fn := cb {
		cb_fn(int(view_id), PageLoadEvent{
			url:        url
			phase:      phase
			generation: gen
		})
	}
}

fn on_linux_load_failed(user_data voidptr, provisional i32, uri_c &char, err_c &char) {
	view_id := u64(user_data)
	url := if uri_c != unsafe { nil } { unsafe { uri_c.vstring().clone() } } else { '' }
	err_msg := if err_c != unsafe { nil } {
		unsafe { err_c.vstring().clone() }
	} else {
		'load failed'
	}
	eprintln('vulpi.webview: page load failed (url=${url}, provisional=${provisional != 0}): ${err_msg}')
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	state := reg.guards[view_id] or {
		reg.mu.unlock()
		return
	}
	view_ptr := state.view
	cb := state.cfg.on_page_load_error
	reg.mu.unlock()
	ev := PageLoadErrorEvent{
		url:           url
		error_message: err_msg
		provisional:   provisional != 0
	}
	if view_ptr != unsafe { nil } {
		linux_eval_script_raw(view_ptr, bridge_page_load_error_script(ev))
	}
	if cb_fn := cb {
		cb_fn(int(view_id), ev)
	}
}

fn on_linux_web_process_terminated(user_data voidptr, reason_c &char) {
	view_id := u64(user_data)
	reason := if reason_c != unsafe { nil } {
		unsafe { reason_c.vstring().clone() }
	} else {
		'unknown'
	}
	eprintln('vulpi.webview: web content process terminated (reason=${reason})')
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	state := reg.guards[view_id] or {
		reg.mu.unlock()
		return
	}
	view_ptr := state.view
	cb := state.cfg.on_web_process_terminated
	reg.mu.unlock()
	ev := WebProcessTerminatedEvent{
		reason: reason
	}
	if view_ptr != unsafe { nil } {
		linux_eval_script_raw(view_ptr, bridge_web_process_terminated_script(ev))
	}
	if cb_fn := cb {
		cb_fn(int(view_id), ev)
	}
}

fn on_linux_unix_signal_quit(_user_data voidptr) {
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut win_ids := []u64{}
	mut wins := []voidptr{}
	for vid, st in reg.guards {
		if st.cfg.graceful_signal_quit && st.window != unsafe { nil } {
			win_ids << vid
			wins << st.window
		}
	}
	reg.mu.unlock()
	for i, w in wins {
		vid := win_ids[i]
		if unsafe { C.gtk_widget_get_realized(w) == 0 } {
			cleanup_linux_view_state(vid)
			release_bridge_context(vid)
			should_quit := mark_window_closed(vid)
			unsafe {
				C.vulpi_gtk_window_close_now(w)
				if should_quit && C.gtk_main_level() > 0 {
					C.gtk_main_quit()
				}
			}
		} else {
			unsafe {
				C.vulpi_gtk_window_close_now(w)
			}
		}
	}
}

fn cleanup_linux_view_state(view_id u64) {
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	state := reg.guards[view_id] or { &LinuxViewState{} }
	view_ptr := state.view
	win_ptr := state.window
	ev_stream := state.event_stream
	app_id := effective_app_id(state.cfg)
	destroyed_cb := state.cfg.on_window_destroyed
	reg.guards.delete(view_id)
	if view_ptr != unsafe { nil } {
		reg.view_ptr_to_id.delete(u64(view_ptr))
	}
	reg.mu.unlock()
	if win_ptr != unsafe { nil } {
		unsafe {
			C.vulpi_gtk_request_user_attention(win_ptr, 0)
			C.vulpi_gtk_unity_launcher_update(app_id.str, 1, 0.0, 0, 1, 0, 0)
		}
	}
	if ev_stream != unsafe { nil } {
		unsafe {
			C.vulpi_gtk_event_stream_close_and_unref(ev_stream)
		}
	}
	default_protocol_registry().unregister_webview_schemes(view_id)
	if cb := destroyed_cb {
		cb(int(view_id))
	}
}

// on_linux_delete_event checks any `on_close_requested` veto hook, then cleans up
// per-view guards and quits the GTK main loop when the last window closes.
fn on_linux_delete_event(_widget voidptr, _event voidptr, user_data voidptr) bool {
	view_id := u64(user_data)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut close_cb := ?fn (int) bool(none)
	mut closable := true
	if st := reg.guards[view_id] {
		close_cb = st.cfg.on_close_requested
		closable = st.closable
	}
	reg.mu.unlock()
	if !closable {
		return true
	}
	if cb := close_cb {
		if cb(int(view_id)) {
			// Host vetoed close.
			return true
		}
	}
	cleanup_linux_view_state(view_id)
	release_bridge_context(view_id)
	if mark_window_closed(view_id) {
		unsafe {
			if C.gtk_main_level() > 0 {
				C.gtk_main_quit()
			}
		}
	}
	return false
}

// build_webkit_allow_lines formats `origins` into WebKit user script allow_list patterns.
fn build_webkit_allow_lines(origins []string) string {
	mut lines := []string{}
	for o in origins {
		t := o.trim_space()
		if t == '' || t == '*' {
			continue
		}
		if t.ends_with('/') {
			lines << '${t}*'
		} else {
			lines << '${t}/*'
		}
	}
	return lines.join('\n')
}

fn sanitize_linux_cache_app_id(app_id string) string {
	raw := if app_id.trim_space() != '' { app_id.trim_space() } else { 'vulpi' }
	mut out := []u8{cap: raw.len}
	for ch in raw.bytes() {
		if (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
			|| (ch >= `0` && ch <= `9`) || ch in [`.`, `-`, `_`] {
			out << ch
		} else {
			out << `_`
		}
	}
	clean := out.bytestr().trim('.')
	return if clean != '' { clean } else { 'vulpi' }
}

fn linux_content_rules_store_dir(cfg Config) string {
	if cfg.content_rules_store_dir.trim_space() != '' {
		return cfg.content_rules_store_dir.trim_space()
	}
	clean_app := sanitize_linux_cache_app_id(effective_app_id(cfg))
	xdg_cache := (os.getenv_opt('XDG_CACHE_HOME') or { '' }).trim_space()
	cache_base := if xdg_cache != '' && os.is_abs_path(xdg_cache) {
		xdg_cache
	} else {
		home := os.home_dir().trim_space()
		if home != '' {
			os.join_path(home, '.cache')
		} else {
			os.temp_dir()
		}
	}
	return os.join_path(cache_base, clean_app, 'vulpi-rules')
}

fn ensure_private_cache_dir(dir_path string) ! {
	parent := os.dir(dir_path)
	if parent != '' && parent != '.' && parent != '/' {
		if os.is_link(parent) {
			return error('webview: refusing symlink content filter parent dir "${parent}"')
		}
		os.mkdir_all(parent) or {
			return error('webview: failed to create content filter parent dir "${parent}": ${err.msg()}')
		}
		os.chmod(parent, 0o700) or {}
	}
	if os.is_link(dir_path) {
		return error('webview: refusing symlink content filter dir "${dir_path}"')
	}
	os.mkdir_all(dir_path) or {
		return error('webview: failed to create content filter dir "${dir_path}": ${err.msg()}')
	}
	os.chmod(dir_path, 0o700) or {
		return error('webview: failed to chmod content filter dir "${dir_path}": ${err.msg()}')
	}
}

// install_linux_content_rules_async starts async WebKit content-rule compilation
// without blocking the GTK main thread. Failures are reported through guard
// status and `cfg.on_content_rules_compiled` without aborting window creation.
fn install_linux_content_rules_async(manager voidptr, view_id u64, cfg Config, rules_json string, schemes []string) string {
	if manager == unsafe { nil } || rules_json.trim_space() == '' {
		return ''
	}
	mut p_reg := default_protocol_registry()
	for s in schemes {
		mut gate := p_reg.set_webview_scheme_gate(view_id, s, true)
		gate.set_compiling(default_scheme_gate_timeout_ms)
	}
	store_dir := linux_content_rules_store_dir(cfg)
	ensure_private_cache_dir(store_dir) or {
		msg := err.msg()
		for s in schemes {
			p_reg.mark_webview_scheme_failed(view_id, s, msg)
		}
		if cb := cfg.on_content_rules_compiled {
			cb(int(view_id), false, msg)
		}
		return ''
	}
	mut fctx := &LinuxFilterCtx{
		view_id:   view_id
		schemes:   schemes.clone()
		rule_gate: new_scheme_gate()
	}
	mut lreg := g_linux_registry
	lreg.mu.lock()
	lreg.pending_filters[u64(voidptr(fctx))] = fctx
	lreg.mu.unlock()
	filter_id := 'vulpi-rules'
	unsafe {
		C.vulpi_gtk_install_content_rules(manager, store_dir.str, filter_id.str,
			rules_json.str, voidptr(on_linux_filter_ready), voidptr(fctx))
	}
	return store_dir
}

// install_linux_content_rules_sync_wait installs `rules_json` on `manager` and
// holds per-webview `SchemeGate`s while `WebKitUserContentFilterStore` compiles.
fn install_linux_content_rules_sync_wait(manager voidptr, view_id u64, cfg Config, rules_json string, schemes []string) !(string, bool) {
	if manager == unsafe { nil } || rules_json.trim_space() == '' {
		return '', true
	}
	mut p_reg := default_protocol_registry()
	for s in schemes {
		mut gate := p_reg.set_webview_scheme_gate(view_id, s, true)
		gate.set_compiling(default_scheme_gate_timeout_ms)
	}
	store_dir := linux_content_rules_store_dir(cfg)
	ensure_private_cache_dir(store_dir) or {
		for s in schemes {
			p_reg.mark_webview_scheme_failed(view_id, s, err.msg())
		}
		return err
	}
	mut fctx := &LinuxFilterCtx{
		view_id:   view_id
		schemes:   schemes.clone()
		rule_gate: new_scheme_gate()
	}
	mut lreg := g_linux_registry
	lreg.mu.lock()
	lreg.pending_filters[u64(voidptr(fctx))] = fctx
	lreg.mu.unlock()
	filter_id := 'vulpi-rules'
	unsafe {
		C.vulpi_gtk_install_content_rules(manager, store_dir.str, filter_id.str,
			rules_json.str, voidptr(on_linux_filter_ready), voidptr(fctx))
	}
	deadline := time.now().unix_milli() + 2000
	for !fctx.done && time.now().unix_milli() < deadline {
		unsafe {
			C.g_main_context_iteration(nil, false)
		}
		time.sleep(2 * time.millisecond)
	}
	if fctx.done && !fctx.ok {
		err_detail := if fctx.err_msg != '' {
			fctx.err_msg
		} else {
			'WebKit content rule compilation failed'
		}
		return error('webview: ${err_detail}')
	}
	return store_dir, fctx.done && fctx.ok
}

// create_backend creates a LinuxWebView or returns a typed error.
// It never calls GTK when no display environment is present.
fn create_backend(cfg Config) !WebView {
	ensure_display()!
	enforce_sandbox_policy(sandbox_status(), cfg.require_sandbox)!
	return new_linux_webview(cfg)!
}

// Without a GPU, accelerated compositing can load a software GL stack and
// allocate extra backing buffers even for a static page. Use the actual GDK
// display and leave explicit WebKit renderer choices alone.
fn use_software_compositing(window voidptr) bool {
	backend := unsafe { C.vulpi_gtk_gdk_backend_name(window).vstring() }
	return backend == 'x11' && !os.exists('/dev/dri') && !os.exists('/dev/nvidiactl')
		&& os.getenv_opt('WEBKIT_DISABLE_COMPOSITING_MODE') == none
		&& os.getenv_opt('WEBKIT_DISABLE_DMABUF_RENDERER') == none
}

// new_linux_webview initialises GTK (check variant) and builds the window.
fn new_linux_webview(cfg Config) !LinuxWebView {
	unsafe {
		// gtk_init_check with nil argc/argv: returns false, never aborts,
		// when the display cannot be opened.
		if !C.gtk_init_check(nil, nil) {
			return NoDisplayError{
				message: 'webview: gtk_init_check failed: display cannot be opened'
			}
		}
		schemes := merge_custom_schemes(cfg)
		auto_on := automation_enabled(cfg)
		eff_data_dir := effective_data_directory(cfg)
		eff_cache_dir := if cfg.incognito { '' } else { cfg.cache_dir.trim_space() }
		if cfg.app_id.trim_space() != '' {
			C.vulpi_gtk_set_prgname(cfg.app_id.trim_space().str)
		}
		custom_ctx := C.vulpi_gtk_create_web_context_ex(eff_data_dir.str, eff_cache_dir.str,
			if cfg.incognito { i32(1) } else { i32(0) }, cfg.proxy_url.trim_space().str)
		ctx := if custom_ctx != nil { custom_ctx } else { C.webkit_web_context_get_default() }
		if ctx != nil && auto_on {
			C.vulpi_gtk_set_automation_allowed(ctx, 1)
			C.vulpi_gtk_set_automation_graceful_quit(ctx, if cfg.graceful_webdriver_quit {
				1
			} else {
				0
			})
		}
		ensure_linux_protocol_registered(ctx, schemes)
		window := C.gtk_window_new(0) // 0 = GTK_WINDOW_TOPLEVEL
		if window == nil {
			if custom_ctx != nil {
				C.g_object_unref(custom_ctx)
			}
			return BackendError{
				message: 'webview: gtk_window_new returned nil'
			}
		}
		view := C.vulpi_gtk_new_view_with_options(custom_ctx, if auto_on { 1 } else { 0 },
			if cfg.autoplay { 1 } else { 0 })
		if view == nil {
			if custom_ctx != nil {
				C.g_object_unref(custom_ctx)
			}
			C.gtk_widget_destroy(window)
			return BackendError{
				message: 'webview: webkit_web_view_new returned nil'
			}
		}
		if ctx != nil && auto_on {
			app_label := if cfg.app_id.trim_space() != '' {
				cfg.app_id.trim_space()
			} else {
				cfg.title.trim_space()
			}
			C.vulpi_gtk_register_automation_view(ctx, view, app_label.str)
			C.vulpi_gtk_register_automation_window(ctx, window)
		}
		mut guard_state := GuardStatus{}
		settings := C.webkit_web_view_get_settings(view)
		if settings != nil {
			if use_software_compositing(window) {
				C.webkit_settings_set_hardware_acceleration_policy(settings,
					C.WEBKIT_HARDWARE_ACCELERATION_POLICY_NEVER)
			}
			C.webkit_settings_set_enable_developer_extras(settings, effective_debug_for_config(cfg))
			C.vulpi_gtk_settings_set_element_fullscreen(settings, if cfg.element_fullscreen {
				i32(1)
			} else {
				i32(0)
			})
			if cfg.user_agent.trim_space() != '' {
				C.vulpi_gtk_set_user_agent(view, cfg.user_agent.trim_space().str)
			}
			harden_mask := C.vulpi_gtk_settings_harden(settings, if cfg.disable_link_preconnect {
				1
			} else {
				0
			}, if cfg.disable_webrtc { 1 } else { 0 })
			guard_state = GuardStatus{
				disable_preconnect_active: (harden_mask & 1) != 0
				disable_webrtc_active:     (harden_mask & 2) != 0
			}
			if cfg.strict_guards {
				enforce_webview_strict_guards(cfg, guard_state, 'WebKitGTK') or {
					if custom_ctx != nil {
						C.g_object_unref(custom_ctx)
					}
					C.gtk_widget_destroy(window)
					return err
				}
			} else {
				if cfg.disable_link_preconnect && !guard_state.disable_preconnect_active {
					eprintln('vulpi: warning: disable_link_preconnect requested but unsupported by WebKitGTK runtime')
				}
				if cfg.disable_webrtc && !guard_state.disable_webrtc_active {
					eprintln('vulpi: warning: disable_webrtc requested but unsupported by WebKitGTK runtime')
				}
			}
		}
		C.vulpi_gtk_drag_drop_set(view, if cfg.drag_drop_enabled { i32(1) } else { i32(0) })
		C.vulpi_gtk_setup_dbus_close_handler(if cfg.exit_on_dbus_close { i32(1) } else { i32(0) })
		view_id := register_window(cfg.exit_on_last_window_closed)
		if open_window_count() <= 1 {
			C.vulpi_gtk_reset_unix_signal_quit_state()
		}
		limit := if cfg.max_payload_bytes > 0 {
			cfg.max_payload_bytes
		} else {
			ipc.default_max_message_bytes
		}
		token := generate_bridge_frame_token() or {
			mark_window_closed(view_id)
			if custom_ctx != nil {
				C.g_object_unref(custom_ctx)
			}
			return BackendError{
				message: err.msg()
			}
		}
		bridge_ctx := &BridgeContext{
			view:                   view
			router:                 &ipc.Router{}
			view_id:                view_id
			max_payload_bytes:      limit
			allow_subframe_origins: if cfg.bridge_main_frame_only {
				[]string{}
			} else {
				cfg.allow_subframe_origins.clone()
			}
			eval_script_fn:         linux_eval_script_raw
			frame_token:            token
			require_frame_token:    true
		}
		retain_bridge_context(view_id, bridge_ctx)
		if cfg.drag_drop_enabled {
			C.vulpi_gtk_connect_dnd(view, voidptr(on_linux_dnd_event), voidptr(bridge_ctx))
		}
		manager, signal_id := install_bridge(view, bridge_ctx, cfg) or {
			release_bridge_context(view_id)
			mark_window_closed(view_id)
			if custom_ctx != nil {
				C.g_object_unref(custom_ctx)
			}
			C.gtk_widget_destroy(window)
			return err
		}
		// Register initialization scripts strictly AFTER the frozen bridge script (#266).
		for s in cfg.initialization_scripts {
			wrapped := wrap_init_script_for_frame(s, true)
			C.vulpi_gtk_add_init_script(view, wrapped.str, if s.for_all_frames {
				i32(1)
			} else {
				i32(0)
			})
		}
		if cfg.zoom > 0 {
			C.vulpi_gtk_set_zoom(view, cfg.zoom)
		}
		C.vulpi_gtk_set_zoom_hotkeys(view, if cfg.zoom_hotkeys_enabled { i32(1) } else { i32(0) })
		mut reg := g_linux_registry
		reg.mu.lock()
		reg.guards[view_id] = &LinuxViewState{
			cfg:         cfg
			window:      window
			view:        view
			min_width:   cfg.min_width
			min_height:  cfg.min_height
			max_width:   cfg.max_width
			max_height:  cfg.max_height
			resizable:   cfg.resizable
			closable:    cfg.closable
			minimizable: cfg.minimizable
			maximizable: cfg.maximizable
			win_size:    WindowSize{
				width:  cfg.width
				height: cfg.height
			}
		}
		reg.view_ptr_to_id[u64(view)] = view_id
		reg.mu.unlock()
		rules_json := effective_content_rules_json(cfg)
		rule_schemes := effective_content_rules_schemes(cfg)
		mut filter_dir := ''
		if rules_json.trim_space() != '' {
			if cfg.strict_guards {
				dir_path, compiled_ok := install_linux_content_rules_sync_wait(manager,
					view_id, cfg, rules_json, rule_schemes) or {
					cleanup_linux_view_state(view_id)
					release_bridge_context(view_id)
					mark_window_closed(view_id)
					if custom_ctx != nil {
						C.g_object_unref(custom_ctx)
					}
					C.gtk_widget_destroy(window)
					return BackendError{
						message: err.msg()
					}
				}
				filter_dir = dir_path
				guard_state = GuardStatus{
					disable_webrtc_active:     guard_state.disable_webrtc_active
					disable_preconnect_active: guard_state.disable_preconnect_active
					content_rules_active:      compiled_ok
				}
				if !compiled_ok {
					cleanup_linux_view_state(view_id)
					release_bridge_context(view_id)
					mark_window_closed(view_id)
					if custom_ctx != nil {
						C.g_object_unref(custom_ctx)
					}
					C.gtk_widget_destroy(window)
					return BackendError{
						message: 'webview: strict_guards enabled but content rule list did not compile cleanly'
					}
				}
			} else {
				filter_dir = install_linux_content_rules_async(manager, view_id, cfg,
					rules_json, rule_schemes)
				reg.mu.lock()
				live_rules_ok := if st := reg.guards[view_id] {
					st.content_rules_active
				} else {
					false
				}
				reg.mu.unlock()
				guard_state = GuardStatus{
					disable_webrtc_active:     guard_state.disable_webrtc_active
					disable_preconnect_active: guard_state.disable_preconnect_active
					content_rules_active:      live_rules_ok
				}
			}
			reg.mu.lock()
			if mut st := reg.guards[view_id] {
				st.filter_store_dir = filter_dir
				st.content_rules_active = guard_state.content_rules_active
			}
			reg.mu.unlock()
		}
		policy_id := C.g_signal_connect_data(view, c'decide-policy',
			voidptr(on_linux_decide_policy), voidptr(view_id), nil, 0)
		C.vulpi_gtk_connect_downloads(view, voidptr(view_id), voidptr(on_linux_download_decide),
			voidptr(on_linux_download_progress), voidptr(on_linux_download_finished))
		permission_id := C.g_signal_connect_data(view, c'permission-request',
			voidptr(on_linux_permission_request), voidptr(view_id), nil, 0)
		load_id := C.vulpi_gtk_connect_load_changed(view, voidptr(on_linux_load_changed),
			voidptr(view_id))
		load_failed_id := C.vulpi_gtk_connect_load_failed(view, voidptr(on_linux_load_failed),
			voidptr(view_id))
		proc_term_id := C.vulpi_gtk_connect_web_process_terminated(view,
			voidptr(on_linux_web_process_terminated), voidptr(view_id))
		devtools_sc_id := if effective_devtools_shortcut_enabled(cfg) {
			C.vulpi_gtk_connect_devtools_shortcut(view)
		} else {
			u64(0)
		}
		close_id := if cfg.graceful_webdriver_quit {
			C.vulpi_gtk_connect_view_close(view, window)
		} else {
			u64(0)
		}
		delete_id := C.g_signal_connect_data(window, c'delete-event',
			voidptr(on_linux_delete_event), voidptr(view_id), nil, 0)
		if cfg.graceful_signal_quit {
			C.vulpi_gtk_install_unix_signal_quit(voidptr(on_linux_unix_signal_quit), nil)
		}
		C.gtk_window_set_title(window, cfg.title.str)
		C.gtk_window_set_default_size(window, i32(cfg.width), i32(cfg.height))
		native_opts := C.VulpiWindowOptions{
			min_width:                  i32(cfg.min_width)
			min_height:                 i32(cfg.min_height)
			max_width:                  i32(cfg.max_width)
			max_height:                 i32(cfg.max_height)
			x:                          i32(cfg.x)
			y:                          i32(cfg.y)
			has_position:               if cfg.has_position { i32(1) } else { i32(0) }
			center:                     if cfg.center { i32(1) } else { i32(0) }
			resizable:                  if cfg.resizable { i32(1) } else { i32(0) }
			decorations:                if cfg.decorations { i32(1) } else { i32(0) }
			transparent:                if cfg.transparent { i32(1) } else { i32(0) }
			always_on_top:              if cfg.always_on_top { i32(1) } else { i32(0) }
			always_on_bottom:           if cfg.always_on_bottom { i32(1) } else { i32(0) }
			maximized:                  if cfg.maximized { i32(1) } else { i32(0) }
			fullscreen:                 if cfg.fullscreen { i32(1) } else { i32(0) }
			focused:                    if cfg.focused { i32(1) } else { i32(0) }
			closable:                   if cfg.closable { i32(1) } else { i32(0) }
			minimizable:                if cfg.minimizable { i32(1) } else { i32(0) }
			maximizable:                if cfg.maximizable { i32(1) } else { i32(0) }
			custom_titlebar:            if cfg.custom_titlebar { i32(1) } else { i32(0) }
			autoplay:                   if cfg.autoplay { i32(1) } else { i32(0) }
			element_fullscreen:         if cfg.element_fullscreen { i32(1) } else { i32(0) }
			parent_window:              cfg.parent_window
			title_bar_style:            i32(int(cfg.title_bar_style))
			hidden_title:               if cfg.hidden_title { i32(1) } else { i32(0) }
			has_traffic_light_position: if cfg.has_traffic_light_position { i32(1) } else { i32(0) }
			traffic_light_x:            cfg.traffic_light_x
			traffic_light_y:            cfg.traffic_light_y
			has_background_color:       if cfg.background_color.set { i32(1) } else { i32(0) }
			bg_r:                       i32(cfg.background_color.r)
			bg_g:                       i32(cfg.background_color.g)
			bg_b:                       i32(cfg.background_color.b)
			bg_a:                       i32(cfg.background_color.a)
			content_protected:          if cfg.content_protected { i32(1) } else { i32(0) }
			has_shadow:                 if cfg.has_shadow { i32(1) } else { i32(0) }
			shadow_enabled:             if cfg.shadow { i32(1) } else { i32(0) }
			skip_taskbar:               if cfg.skip_taskbar { i32(1) } else { i32(0) }
			visible_on_all_workspaces:  if cfg.visible_on_all_workspaces { i32(1) } else { i32(0) }
			effect:                     i32(int(cfg.effects.effect))
			effect_radius:              cfg.effects.radius
			theme:                      i32(int(cfg.theme))
		}
		C.vulpi_gtk_apply_window_options(window, view, &native_opts)
		if cfg.icon_rgba.len >= 4 && cfg.icon_width > 0 && cfg.icon_height > 0 {
			C.vulpi_gtk_set_window_icon_rgba(window, cfg.icon_rgba.data, i32(cfg.icon_width),
				i32(cfg.icon_height))
		} else if cfg.icon_path.trim_space() != '' {
			C.vulpi_gtk_set_window_icon_file(window, cfg.icon_path.trim_space().str)
		}
		overlay := C.vulpi_gtk_overlay_wrap(window, view)
		C.vulpi_gtk_menu_layout(window, if overlay != nil { overlay } else { view })
		configure_id := C.vulpi_gtk_connect_configure(window,
			voidptr(on_linux_geometry_event), voidptr(bridge_ctx))
		C.vulpi_gtk_connect_focus(window, voidptr(on_linux_focus_event), voidptr(bridge_ctx))
		C.vulpi_gtk_connect_scale(window, voidptr(on_linux_scale_event), voidptr(bridge_ctx))
		C.vulpi_gtk_connect_theme(window, voidptr(on_linux_theme_event), voidptr(bridge_ctx))
		destroy_id := C.g_signal_connect_data(window, c'destroy',
			voidptr(on_linux_window_destroy), voidptr(bridge_ctx), nil, 0)
		if cfg.visible {
			C.gtk_widget_show_all(window)
		}
		show_fallback_id := if !cfg.visible && cfg.show_fallback_timeout_ms > 0 {
			C.vulpi_gtk_schedule_show_fallback(window, i32(cfg.show_fallback_timeout_ms))
		} else {
			u32(0)
		}
		mut wv := LinuxWebView{
			window:                  window
			view:                    view
			manager:                 manager
			web_context:             custom_ctx
			cfg:                     cfg
			bridge_ctx:              bridge_ctx
			view_id:                 view_id
			signal_handler_id:       signal_id
			policy_handler_id:       policy_id
			permission_handler_id:   permission_id
			load_handler_id:         load_id
			load_failed_handler_id:  load_failed_id
			process_term_handler_id: proc_term_id
			devtools_shortcut_id:    devtools_sc_id
			close_handler_id:        close_id
			delete_handler_id:       delete_id
			destroy_handler_id:      destroy_id
			configure_handler_id:    configure_id
			show_fallback_timer_id:  show_fallback_id
			guards:                  guard_state
			filter_store_dir:        filter_dir
		}
		if ready_cb := cfg.on_webview_ready {
			ready_cb(int(view_id), view)
		}
		if cfg.url != '' {
			wv.navigate(cfg.url) or {
				wv.close()
				return err
			}
		}
		if devtools_allowed() && effective_debug_for_config(cfg) && devtools_env_requested() {
			C.vulpi_gtk_open_devtools_ex(view, if cfg.allow_devtools_release {
				i32(1)
			} else {
				i32(0)
			})
		}
		return wv
	}
}

// on_linux_window_destroy invalidates the borrowed handles and wakes
// the GTK main loop when a user closes the window.
fn on_linux_window_destroy(_window voidptr, user_data voidptr) {
	unsafe {
		mut view_id := u64(0)
		if user_data != nil {
			mut ctx := &BridgeContext(user_data)
			ctx.native_closed = true
			ctx.enabled = false
			view_id = ctx.view_id
		}
		if view_id != 0 {
			cleanup_linux_view_state(view_id)
			release_bridge_context(view_id)
			_ = mark_window_closed(view_id)
		}
		if C.gtk_main_level() > 0 && open_window_count() == 0 {
			C.gtk_main_quit()
		}
	}
}

// attach_bridge supplies the IPC router and capability set used to
// dispatch bridge messages from this view.
pub fn (mut wv LinuxWebView) attach_bridge(mut router ipc.Router, perms capabilities.PermissionSet, window string, origin string) {
	if wv.bridge_ctx == unsafe { nil } {
		return
	}
	wv.bridge_ctx.router = &router
	wv.bridge_ctx.perms = perms
	wv.bridge_ctx.window = window
	wv.bridge_ctx.origin = origin
	wv.bridge_ctx.enabled = true
	if wv.view != unsafe { nil } {
		cmd_limits := router.command_payload_limits()
		if cmd_limits.len > 0 {
			linux_eval_script_raw(wv.view, bridge_command_limits_script(cmd_limits))
		}
	}
	ctx := wv.bridge_ctx
	mut preg := default_protocol_registry()
	preg.register_webview_ipc_bin_invoke_handler(wv.view_id, fn [ctx] (req ProtocolRequest) ProtocolResponse {
		return handle_bridge_ipc_bin_invoke(ctx, req)
	})
	preg.register_webview_ipc_bin_invoke_async_handler(wv.view_id, fn [ctx] (req ProtocolRequest, mut responder SchemeResponder) {
		handle_bridge_ipc_bin_invoke_async(ctx, req, mut responder)
	})
}

// attach_async_queue configures a bounded worker pool for non-blocking
// IPC execution on this view.
pub fn (mut wv LinuxWebView) attach_async_queue(mut queue ipc.DispatchQueue) {
	if wv.bridge_ctx == unsafe { nil } {
		return
	}
	wv.bridge_ctx.dispatch_queue = &queue
}

// on_file_drop registers a native main-webview OS file drag-and-drop callback.
pub fn (mut wv LinuxWebView) on_file_drop(cb FileDropCallback) {
	if wv.bridge_ctx == unsafe { nil } {
		return
	}
	wv.bridge_ctx.file_drop_cb = cb
}

// Older WebKit versions pass a WebKitJavascriptResult instead of a JSCValue.
fn on_script_message_received(_manager voidptr, js_result voidptr, user_data voidptr) {
	_ = handle_linux_message(js_result, unsafe { nil }, user_data)
}

// WebKitGTK 2.40+ binds this reply to the original postMessage promise.
fn on_script_message_with_reply(_manager voidptr, value voidptr, reply voidptr, user_data voidptr) i32 {
	return handle_linux_message(value, reply, user_data)
}

fn handle_linux_message(value voidptr, reply voidptr, user_data voidptr) i32 {
	unsafe {
		if value == nil || user_data == nil {
			return 0
		}
		ctx := &BridgeContext(user_data)
		if ctx == nil || !ctx.enabled || ctx.native_closed || ctx.view == nil {
			return 0
		}
		js_value := if reply == nil {
			C.webkit_javascript_result_get_js_value(value)
		} else {
			value
		}
		if js_value == nil || !C.jsc_value_is_string(js_value) {
			return 0
		}
		inner_raw, sender_origin := decode_linux_message(js_value, ctx) or {
			if err.msg().starts_with('oversize:') {
				rest := err.msg().all_after('oversize:')
				req_id := rest.all_before(':')
				lim_str := rest.all_after(':')
				eff_lim := if lim_str != '' && lim_str != rest {
					lim_str.int()
				} else {
					ctx.max_payload_bytes
				}
				msg := 'payload_too_large: message exceeds max_payload_bytes ${eff_lim}'
				if reply != nil {
					C.vulpi_gtk_reply_string(js_value, reply, false, msg.str, u64(msg.len))
					return 1
				} else if req_id != '' {
					linux_eval_script_raw(ctx.view, bridge_response_script(BridgeOutcome{
						id:        req_id
						ok:        false
						error_msg: msg
					}))
				}
			} else if reply != nil {
				C.vulpi_gtk_reply_undefined(js_value, reply)
				return 1
			}
			return 0
		}
		outcome := dispatch_bridge_message(ctx, inner_raw, sender_origin)
		if outcome.id == '' {
			if reply != nil {
				// Queued work settles via dispatch_main; reply undefined immediately.
				C.vulpi_gtk_reply_undefined(js_value, reply)
				return 1
			}
			return 0
		}
		if reply != nil {
			// A one-byte status keeps both success and error strings lossless.
			text := if outcome.ok { outcome.result } else { outcome.error_msg }
			C.vulpi_gtk_reply_string(js_value, reply, outcome.ok, text.str, u64(text.len))
			return 1
		}
		linux_eval_script_raw(ctx.view, bridge_response_script(outcome))
		return 0
	}
}

// Borrow both native strings only during synchronous envelope decoding. Release
// the JSC allocation before dispatch, which may reenter WebKit or queue work.
fn decode_linux_message(js_value voidptr, ctx &BridgeContext) !(string, string) {
	// A blank token would make unwrap_linux_bridge_message return its input.
	if ctx.frame_token.trim_space() == '' {
		return error('missing Linux bridge frame token')
	}
	unsafe {
		c_text := C.jsc_value_to_string(js_value)
		if c_text == nil {
			return error('missing Linux bridge message')
		}
		defer {
			C.g_free(voidptr(c_text))
		}
		raw := c_text.vstring_literal()
		cmd_hint := extract_bridge_message_command(raw)
		effective_limit := resolve_bridge_command_limit(ctx.router, cmd_hint, ctx.max_payload_bytes)
		if effective_limit > 0 && raw.len > effective_limit + 4096 {
			req_id := extract_envelope_id_prefix(raw)
			return error('oversize:${req_id}:${effective_limit}')
		}
		c_uri := C.webkit_web_view_get_uri(ctx.view)
		top_uri := if c_uri == nil { '' } else { c_uri.vstring_literal() }
		return unwrap_linux_bridge_message(raw, ctx.frame_token, top_uri, ctx.allow_subframe_origins)
	}
}

fn linux_frame_token_script(token string, allow_subframes bool) string {
	if token.trim_space() == '' {
		return ''
	}
	allow_sub := if allow_subframes { 'true' } else { 'false' }
	return '(function(){var __isTop=(window===window.top);if(!__isTop&&!${allow_sub}){return;}var __o=(typeof window.origin==="string")?window.origin:"";var __p=(window.location&&window.location.protocol)||"";var __h=(window.location&&window.location.href)||"";if((__o===""||__o==="null")&&(!__isTop||(__p!=="file:"&&__h!=="about:blank"))){return;}try{Object.defineProperty(window,"__vulpi_frame_token__",{value:"${token}",enumerable:false,writable:false,configurable:false});}catch(_e){window.__vulpi_frame_token__="${token}";}})();\n'
}

// install_bridge connects the WebKit message signal, registers the
// handler, and injects `bridge_script_source` (top-frame only by default).
fn install_bridge(view voidptr, ctx &BridgeContext, cfg Config) !(voidptr, u64) {
	unsafe {
		manager := C.webkit_web_view_get_user_content_manager(view)
		if manager == nil {
			return BackendError{
				message: 'webview: webkit_web_view_get_user_content_manager returned nil'
			}
		}
		with_reply := C.vulpi_gtk_supports_reply()
		signal_name := if with_reply {
			'script-message-with-reply-received::${bridge_handler_name}'
		} else {
			'script-message-received::${bridge_handler_name}'
		}
		callback := if with_reply {
			voidptr(on_script_message_with_reply)
		} else {
			voidptr(on_script_message_received)
		}
		handler_id := C.g_signal_connect_data(manager, signal_name.str,
			callback, voidptr(ctx), nil, 0)
		if handler_id == 0 {
			return BackendError{
				message: 'webview: failed to connect "${signal_name}" signal'
			}
		}
		if !C.vulpi_gtk_register_bridge(manager,
			bridge_handler_name.str)
		{
			C.g_signal_handler_disconnect(manager, handler_id)
			return BackendError{
				message: 'webview: failed to register script message handler "${bridge_handler_name}"'
			}
		}
		top_source := 'window.__vulpi_event_stream__=true;\n' +
			linux_frame_token_script(ctx.frame_token, false) +
			wrap_linux_bridge_script(bridge_script_for_config(cfg), ctx.frame_token) +
			trusted_origin_csp_script(cfg)
		// 1 = WEBKIT_USER_CONTENT_INJECT_TOP_FRAME (always confine top-frame bridge).
		top_script := C.webkit_user_script_new(top_source.str, 1, 0, nil, nil)
		if top_script == nil {
			C.webkit_user_content_manager_unregister_script_message_handler(manager,
				bridge_handler_name.str)
			C.g_signal_handler_disconnect(manager, handler_id)
			return BackendError{
				message: 'webview: webkit_user_script_new returned nil for the bridge script'
			}
		}
		C.webkit_user_content_manager_add_script(manager, top_script)
		C.webkit_user_script_unref(top_script)
		if !cfg.bridge_main_frame_only && cfg.allow_subframe_origins.len > 0 {
			sub_source := 'window.__vulpi_allow_subframe__=true;\n' +
				linux_frame_token_script(ctx.frame_token, true) +
				wrap_linux_bridge_script(bridge_script_for_config(cfg), ctx.frame_token)
			allow_lines := build_webkit_allow_lines(cfg.allow_subframe_origins)
			if allow_lines != '' || '*' in cfg.allow_subframe_origins {
				C.vulpi_gtk_add_user_script_allowlist(manager, sub_source.str, 1,
					allow_lines.str)
			}
		}
		return manager, handler_id
	}
}

// navigate loads `url` in the web view. Main thread only.
pub fn (wv LinuxWebView) navigate(url string) ! {
	mut nav_schemes := merge_custom_schemes(wv.cfg)
	for s in wv.cfg.allowed_schemes {
		n := s.trim_space().to_lower()
		if n != '' && n !in nav_schemes {
			nav_schemes << n
		}
	}
	validate_url_with_schemes(url, nav_schemes)!
	assert_main_thread()!
	if wv.closed || wv.view == nil || (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: navigate called on a closed webview'
		}
	}
	unsafe {
		C.webkit_web_view_load_uri(wv.view, url.str)
	}
}

// load_html loads raw HTML directly with `vulpi://app/` base URI. Main thread only.
pub fn (wv LinuxWebView) load_html(html string) ! {
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: load_html called on a closed webview'
		}
	}
	unsafe {
		C.webkit_web_view_load_html(wv.view, html.str, c'vulpi://app/')
	}
}

// eval evaluates `js` in the current page. Main thread only.
pub fn (wv LinuxWebView) eval(js string) ! {
	if js.len == 0 {
		return InvalidConfigError{
			message: 'webview: eval requires a non-empty script'
		}
	}
	assert_main_thread()!
	if wv.closed || wv.view == nil || (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: eval called on a closed webview'
		}
	}
	unsafe {
		C.webkit_web_view_evaluate_javascript(wv.view, js.str, -1, nil, nil, nil,
			voidptr(on_linux_eval_check), nil)
	}
}

// on_linux_eval_ready completes `eval_result` from WebKitGTK's async callback.
fn on_linux_eval_ready(source_object voidptr, res voidptr, user_data voidptr) {
	eval_id := u64(user_data)
	unsafe {
		mut gerr := voidptr(nil)
		jsc_val := C.webkit_web_view_evaluate_javascript_finish(source_object, res, &gerr)
		if gerr != nil {
			C.g_error_free(gerr)
			complete_eval_task(eval_id, '', 'webview: eval_result failed')
			return
		}
		if jsc_val == nil {
			complete_eval_task(eval_id, '', '')
			return
		}
		c_str := C.jsc_value_to_string(jsc_val)
		mut out := ''
		if c_str != nil {
			out = c_str.vstring().clone()
			C.g_free(voidptr(c_str))
		}
		C.g_object_unref(jsc_val)
		complete_eval_task(eval_id, out, '')
	}
}

// eval_result evaluates `js` and delivers the serialized string result to `cb`.
pub fn (wv LinuxWebView) eval_result(js string, cb EvalCallback) ! {
	if js.len == 0 {
		return InvalidConfigError{
			message: 'webview: eval_result requires a non-empty script'
		}
	}
	if cb == unsafe { nil } {
		return InvalidConfigError{
			message: 'webview: eval_result requires a non-nil callback'
		}
	}
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: eval_result called on a closed webview'
		}
	}
	eval_id := enqueue_eval_task(cb)
	unsafe {
		C.webkit_web_view_evaluate_javascript(wv.view, js.str, -1, nil, nil, nil,
			voidptr(on_linux_eval_ready), voidptr(eval_id))
	}
}

// try_emit_stream delivers one native-to-JS event over the non-script
// `vulpi://ipc-bin/__events` stream when connected, preserving transient
// user activation on WebKitGTK. Returns false if no stream is open.
pub fn (wv LinuxWebView) try_emit_stream(event string, payload_json string, raw bool) !bool {
	assert_main_thread()!
	if wv.closed || wv.view == unsafe { nil }
		|| (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: emit called on a closed webview'
		}
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut stream := unsafe { nil }
	if st := reg.guards[wv.view_id] {
		stream = st.event_stream
		if stream != unsafe { nil } {
			unsafe {
				C.g_object_ref(stream)
			}
		}
	}
	reg.mu.unlock()
	if stream == unsafe { nil } {
		return false
	}
	line := format_event_stream_line(event, payload_json, raw)
	pushed := unsafe {
		C.vulpi_gtk_event_stream_push(stream, line.str, u64(line.len)) != 0
	}
	unsafe {
		C.g_object_unref(stream)
	}
	if !pushed {
		mut stale := unsafe { nil }
		reg.mu.lock()
		if mut st := reg.guards[wv.view_id] {
			if st.event_stream == stream {
				stale = st.event_stream
				st.event_stream = unsafe { nil }
			}
		}
		reg.mu.unlock()
		if stale != unsafe { nil } {
			unsafe {
				C.vulpi_gtk_event_stream_close_and_unref(stale)
			}
		}
		return false
	}
	return true
}

// emit pushes a native-to-JS event via the non-script event stream when
// connected, falling back to `window.__vulpi__.emit` via `eval`.
pub fn (wv LinuxWebView) emit(event string, payload_json string) ! {
	if wv.try_emit_stream(event, payload_json, false)! {
		return
	}
	wv.eval(bridge_emit_script(event, payload_json))!
}

// set_title sets the GTK window title. Main thread only.
pub fn (wv LinuxWebView) set_title(title string) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil || (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: set_title called on a closed webview'
		}
	}
	unsafe {
		C.gtk_window_set_title(wv.window, title.str)
	}
}

// show shows the GTK window. Main thread only.
pub fn (wv LinuxWebView) show() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: show called on a closed webview'
		}
	}
	unsafe {
		C.gtk_widget_show_all(wv.window)
	}
}

// hide hides the GTK window. Main thread only.
pub fn (wv LinuxWebView) hide() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: hide called on a closed webview'
		}
	}
	unsafe {
		C.gtk_widget_hide(wv.window)
	}
}

// focus raises and focuses the GTK window. Main thread only.
pub fn (wv LinuxWebView) focus() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: focus called on a closed webview'
		}
	}
	unsafe {
		C.gtk_window_present(wv.window)
	}
}

// is_focused reports whether the GTK window is currently active. Main thread only.
pub fn (wv LinuxWebView) is_focused() !bool {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: is_focused called on a closed webview'
		}
	}
	return unsafe { C.vulpi_gtk_is_focused(wv.window) != 0 }
}

// set_size resizes the GTK window using logical or physical coordinates.
pub fn (wv LinuxWebView) set_size(w int, h int, logical bool) ! {
	if w <= 0 || h <= 0 {
		return InvalidConfigError{
			message: 'webview: set_size requires positive dimensions, got ${w}x${h}'
		}
	}
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_size called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_size(wv.window, w, h, if logical { 1 } else { 0 })
	}
}

// set_position moves the GTK window using logical or physical coordinates.
pub fn (wv LinuxWebView) set_position(x int, y int, logical bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_position called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_position(wv.window, x, y, if logical { 1 } else { 0 })
	}
}

// maximize maximizes the GTK window.
pub fn (wv LinuxWebView) maximize() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: maximize called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_maximize(wv.window)
	}
}

// unmaximize unmaximizes the GTK window.
pub fn (wv LinuxWebView) unmaximize() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: unmaximize called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_unmaximize(wv.window)
	}
}

// minimize iconifies the GTK window.
pub fn (wv LinuxWebView) minimize() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: minimize called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_minimize(wv.window)
	}
}

// unminimize restores an iconified GTK window.
pub fn (wv LinuxWebView) unminimize() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: unminimize called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_unminimize(wv.window)
	}
}

// is_maximized reports whether the GTK window is maximized.
pub fn (wv LinuxWebView) is_maximized() !bool {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: is_maximized called on a closed webview'
		}
	}
	mut is_max := i32(0)
	mut is_min := i32(0)
	mut is_fs := i32(0)
	unsafe {
		C.vulpi_gtk_window_states(wv.window, &is_max, &is_min, &is_fs)
	}
	return is_max != 0
}

// is_minimized reports whether the GTK window is iconified.
pub fn (wv LinuxWebView) is_minimized() !bool {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: is_minimized called on a closed webview'
		}
	}
	mut is_max := i32(0)
	mut is_min := i32(0)
	mut is_fs := i32(0)
	unsafe {
		C.vulpi_gtk_window_states(wv.window, &is_max, &is_min, &is_fs)
	}
	return is_min != 0
}

// is_fullscreen reports whether the GTK window is fullscreen.
pub fn (wv LinuxWebView) is_fullscreen() !bool {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: is_fullscreen called on a closed webview'
		}
	}
	mut is_max := i32(0)
	mut is_min := i32(0)
	mut is_fs := i32(0)
	unsafe {
		C.vulpi_gtk_window_states(wv.window, &is_max, &is_min, &is_fs)
	}
	return is_fs != 0
}

// set_fullscreen enters or exits GTK window fullscreen mode.
pub fn (wv LinuxWebView) set_fullscreen(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_fullscreen called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_fullscreen(wv.window, if enabled { i32(1) } else { i32(0) })
	}
}

// set_decorations toggles GTK window chrome borders and titlebar.
pub fn (wv LinuxWebView) set_decorations(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_decorations called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_decorations(wv.window, if enabled { i32(1) } else { i32(0) })
	}
}

// set_always_on_top pins or unpins the GTK window above normal windows (X11 only;
// returns `UnsupportedError` on Wayland).
pub fn (wv LinuxWebView) set_always_on_top(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_always_on_top called on a closed webview'
		}
	}
	if unsafe { C.vulpi_gtk_set_always_on_top(wv.window, if enabled { i32(1) } else { i32(0) }) } == 0 {
		return UnsupportedError{
			message: 'webview: set_always_on_top is unsupported on Wayland'
		}
	}
}

// set_always_on_bottom pins or unpins the GTK window below normal windows (X11 only;
// returns `UnsupportedError` on Wayland).
pub fn (wv LinuxWebView) set_always_on_bottom(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_always_on_bottom called on a closed webview'
		}
	}
	if unsafe { C.vulpi_gtk_set_always_on_bottom(wv.window, if enabled { i32(1) } else { i32(0) }) } == 0 {
		return UnsupportedError{
			message: 'webview: set_always_on_bottom is unsupported on Wayland'
		}
	}
}

// set_resizable toggles user resizability on the GTK window.
pub fn (wv LinuxWebView) set_resizable(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_resizable called on a closed webview'
		}
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut minable := true
	mut maxable := true
	mut closable := true
	if mut st := reg.guards[wv.view_id] {
		st.resizable = enabled
		minable = st.minimizable
		maxable = st.maximizable
		closable = st.closable
	}
	reg.mu.unlock()
	unsafe {
		C.vulpi_gtk_set_resizable(wv.window, if enabled { i32(1) } else { i32(0) })
		C.vulpi_gtk_set_wm_functions(wv.window, if enabled { i32(1) } else { i32(0) },
			if minable { i32(1) } else { i32(0) }, if maxable { i32(1) } else { i32(0) },
			if closable { i32(1) } else { i32(0) })
	}
}

// set_closable toggles whether the user may close the GTK window via OS chrome.
pub fn (wv LinuxWebView) set_closable(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_closable called on a closed webview'
		}
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut res := true
	mut minable := true
	mut maxable := true
	if mut st := reg.guards[wv.view_id] {
		st.closable = enabled
		res = st.resizable
		minable = st.minimizable
		maxable = st.maximizable
	}
	reg.mu.unlock()
	unsafe {
		C.vulpi_gtk_set_closable(wv.window, if enabled { i32(1) } else { i32(0) })
		C.vulpi_gtk_set_wm_functions(wv.window, if res { i32(1) } else { i32(0) },
			if minable { i32(1) } else { i32(0) }, if maxable { i32(1) } else { i32(0) },
			if enabled { i32(1) } else { i32(0) })
	}
}

// set_minimizable toggles whether the GTK window may be minimized via OS chrome
// (X11 only; returns `UnsupportedError` on Wayland).
pub fn (wv LinuxWebView) set_minimizable(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_minimizable called on a closed webview'
		}
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut res := true
	mut maxable := true
	mut closable := true
	if mut st := reg.guards[wv.view_id] {
		res = st.resizable
		maxable = st.maximizable
		closable = st.closable
	}
	reg.mu.unlock()
	if unsafe {
		C.vulpi_gtk_set_wm_functions(wv.window, if res { i32(1) } else { i32(0) },
			if enabled { i32(1) } else { i32(0) }, if maxable { i32(1) } else { i32(0) },
			if closable { i32(1) } else { i32(0) })
	} == 0 {
		return UnsupportedError{
			message: 'webview: set_minimizable is unsupported on Wayland'
		}
	}
	reg.mu.lock()
	if mut st := reg.guards[wv.view_id] {
		st.minimizable = enabled
	}
	reg.mu.unlock()
}

// set_maximizable toggles whether the GTK window may be maximized via OS chrome
// (X11 only; returns `UnsupportedError` on Wayland).
pub fn (wv LinuxWebView) set_maximizable(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_maximizable called on a closed webview'
		}
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut res := true
	mut minable := true
	mut closable := true
	if mut st := reg.guards[wv.view_id] {
		res = st.resizable
		minable = st.minimizable
		closable = st.closable
	}
	reg.mu.unlock()
	if unsafe {
		C.vulpi_gtk_set_wm_functions(wv.window, if res { i32(1) } else { i32(0) },
			if minable { i32(1) } else { i32(0) }, if enabled { i32(1) } else { i32(0) },
			if closable { i32(1) } else { i32(0) })
	} == 0 {
		return UnsupportedError{
			message: 'webview: set_maximizable is unsupported on Wayland'
		}
	}
	reg.mu.lock()
	if mut st := reg.guards[wv.view_id] {
		st.maximizable = enabled
	}
	reg.mu.unlock()
}

// set_min_size sets minimum logical dimensions on the GTK window (0 clears an axis).
pub fn (wv LinuxWebView) set_min_size(w int, h int) ! {
	if w < 0 || h < 0 {
		return InvalidConfigError{
			message: 'webview: set_min_size requires non-negative dimensions, got ${w}x${h}'
		}
	}
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_min_size called on a closed webview'
		}
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut max_w := 0
	mut max_h := 0
	if mut st := reg.guards[wv.view_id] {
		if (st.max_width > 0 && w > st.max_width) || (st.max_height > 0 && h > st.max_height) {
			reg.mu.unlock()
			return InvalidConfigError{
				message: 'webview: min_size (${w}x${h}) exceeds max_size (${st.max_width}x${st.max_height})'
			}
		}
		st.min_width = w
		st.min_height = h
		max_w = st.max_width
		max_h = st.max_height
	}
	reg.mu.unlock()
	unsafe {
		C.vulpi_gtk_set_size_constraints(wv.window, i32(w), i32(h), i32(max_w), i32(max_h))
	}
}

// set_max_size sets maximum logical dimensions on the GTK window (0 clears an axis).
pub fn (wv LinuxWebView) set_max_size(w int, h int) ! {
	if w < 0 || h < 0 {
		return InvalidConfigError{
			message: 'webview: set_max_size requires non-negative dimensions, got ${w}x${h}'
		}
	}
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_max_size called on a closed webview'
		}
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut min_w := 0
	mut min_h := 0
	if mut st := reg.guards[wv.view_id] {
		if (w > 0 && st.min_width > w) || (h > 0 && st.min_height > h) {
			reg.mu.unlock()
			return InvalidConfigError{
				message: 'webview: max_size (${w}x${h}) is smaller than min_size (${st.min_width}x${st.min_height})'
			}
		}
		st.max_width = w
		st.max_height = h
		min_w = st.min_width
		min_h = st.min_height
	}
	reg.mu.unlock()
	unsafe {
		C.vulpi_gtk_set_size_constraints(wv.window, i32(min_w), i32(min_h), i32(w), i32(h))
	}
}

// set_icon updates the GTK window icon from file path or RGBA pixels (X11 only;
// returns `UnsupportedError` on Wayland).
pub fn (wv LinuxWebView) set_icon(icon WindowIcon) ! {
	icon.validate()!
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_icon called on a closed webview'
		}
	}
	if unsafe { C.vulpi_gtk_is_wayland_window(wv.window) } != 0 {
		return UnsupportedError{
			message: 'webview: set_icon is unsupported on Wayland (icons come from desktop app_id)'
		}
	}
	ok := unsafe {
		if icon.rgba.len >= 4 {
			C.vulpi_gtk_set_window_icon_rgba(wv.window, icon.rgba.data, i32(icon.width),
				i32(icon.height))
		} else {
			C.vulpi_gtk_set_window_icon_file(wv.window, icon.path.trim_space().str)
		}
	}
	if ok == 0 {
		return BackendError{
			message: 'webview: failed to apply GTK window icon'
		}
	}
}

// center centers the GTK window on its current/primary monitor work area (X11 only;
// returns `UnsupportedError` on Wayland).
pub fn (wv LinuxWebView) center() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: center called on a closed webview'
		}
	}
	if unsafe { C.vulpi_gtk_center(wv.window) } == 0 {
		return UnsupportedError{
			message: 'webview: center is unsupported on Wayland'
		}
	}
}

// inner_size returns the WebKitGTK viewport size in physical pixels.
pub fn (wv LinuxWebView) inner_size() !WindowSize {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: inner_size called on a closed webview'
		}
	}
	mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
	mut sf := 1.0
	unsafe {
		C.vulpi_gtk_get_geometry(wv.window, wv.view, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
	}
	return WindowSize{
		width:  int(iw)
		height: int(ih)
	}
}

// content_size returns the realized WebKitWebView viewport size in physical pixels,
// excluding any packed GTK menu bar (falling back to the window size when unrealized).
pub fn (wv LinuxWebView) content_size() !WindowSize {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: content_size called on a closed webview'
		}
	}
	mut cw, mut ch := i32(0), i32(0)
	unsafe {
		C.vulpi_gtk_get_content_size(wv.window, wv.view, &cw, &ch)
	}
	return WindowSize{
		width:  int(cw)
		height: int(ch)
	}
}

// outer_size returns the GTK window outer frame size in physical pixels.
pub fn (wv LinuxWebView) outer_size() !WindowSize {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: outer_size called on a closed webview'
		}
	}
	mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
	mut sf := 1.0
	unsafe {
		C.vulpi_gtk_get_geometry(wv.window, wv.view, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
	}
	return WindowSize{
		width:  int(ow)
		height: int(oh)
	}
}

// outer_position returns the GTK window position in physical pixels.
pub fn (wv LinuxWebView) outer_position() !WindowPosition {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: outer_position called on a closed webview'
		}
	}
	mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
	mut sf := 1.0
	unsafe {
		C.vulpi_gtk_get_geometry(wv.window, wv.view, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
	}
	return WindowPosition{
		x: int(ox)
		y: int(oy)
	}
}

// scale_factor returns the GTK window scale factor.
pub fn (wv LinuxWebView) scale_factor() !f64 {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: scale_factor called on a closed webview'
		}
	}
	return unsafe { C.vulpi_gtk_scale_factor(wv.window) }
}

// available_monitors enumerates connected GDK monitors.
pub fn (wv LinuxWebView) available_monitors() ![]MonitorInfo {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: available_monitors called on a closed webview'
		}
	}
	count := int(unsafe { C.vulpi_gtk_monitor_count(wv.window) })
	mut out := []MonitorInfo{cap: count}
	for i in 0 .. count {
		mut x, mut y, mut w, mut h := i32(0), i32(0), i32(0), i32(0)
		mut wx, mut wy, mut ww, mut wh := i32(0), i32(0), i32(0), i32(0)
		mut primary := i32(0)
		mut sf := 1.0
		mut buf := [128]u8{}
		ok := unsafe {
			C.vulpi_gtk_monitor_at(wv.window, i32(i), &x, &y, &w, &h, &wx, &wy, &ww,
				&wh, &sf, &primary, &char(&buf[0]), 128)
		}
		if ok != 0 {
			name := unsafe { cstring_to_vstring(&char(&buf[0])) }
			out << MonitorInfo{
				name:         name
				x:            int(x)
				y:            int(y)
				width:        int(w)
				height:       int(h)
				scale_factor: sf
				is_primary:   primary != 0
				work_area:    MonitorWorkArea{
					x:      int(wx)
					y:      int(wy)
					width:  int(ww)
					height: int(wh)
				}
			}
		}
	}
	return out
}

// primary_monitor returns the primary GDK monitor.
pub fn (wv LinuxWebView) primary_monitor() !MonitorInfo {
	mons := wv.available_monitors()!
	for m in mons {
		if m.is_primary {
			return m
		}
	}
	if mons.len > 0 {
		return mons[0]
	}
	return BackendError{
		message: 'webview: no monitors available'
	}
}

// open_devtools enables developer extras and shows the WebKitGTK inspector.
pub fn (wv LinuxWebView) open_devtools() ! {
	assert_main_thread()!
	if !devtools_allowed() {
		return devtools_disabled_error()
	}
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: open_devtools called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_open_devtools_ex(wv.view, if wv.cfg.allow_devtools_release {
			i32(1)
		} else {
			i32(0)
		})
	}
}

// native_window_handle returns the underlying `GtkWindow*` pointer (borrowed).
pub fn (wv LinuxWebView) native_window_handle() voidptr {
	if wv.closed {
		return unsafe { nil }
	}
	return wv.window
}

// native_webview_handle returns the underlying `WebKitWebView*` pointer (borrowed).
pub fn (wv LinuxWebView) native_webview_handle() voidptr {
	if wv.closed {
		return unsafe { nil }
	}
	return wv.view
}

// guard_status returns the live runtime hardening guard status for this view.
pub fn (wv LinuxWebView) guard_status() GuardStatus {
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut rules_active := wv.guards.content_rules_active
	if st := reg.guards[wv.view_id] {
		rules_active = st.content_rules_active
	}
	reg.mu.unlock()
	return GuardStatus{
		disable_webrtc_active:     wv.guards.disable_webrtc_active
		disable_preconnect_active: wv.guards.disable_preconnect_active
		content_rules_active:      rules_active
	}
}

// is_visible reports whether the underlying GTK window is currently visible.
pub fn (wv LinuxWebView) is_visible() bool {
	if wv.closed || wv.window == unsafe { nil } {
		return false
	}
	return unsafe { C.vulpi_gtk_is_visible(wv.window) != 0 }
}

// page_generation returns the monotonically increasing page load generation counter.
pub fn (wv LinuxWebView) page_generation() u64 {
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	defer { reg.mu.unlock() }
	if st := reg.guards[wv.view_id] {
		return st.page_generation
	}
	return 1
}

// gdk_backend reports the active GTK display backend (`'x11'` or `'wayland'`).
pub fn (wv LinuxWebView) gdk_backend() string {
	if !wv.closed && wv.window != unsafe { nil } {
		c_name := unsafe { C.vulpi_gtk_gdk_backend_name(wv.window) }
		if c_name != unsafe { nil } {
			name := unsafe { c_name.vstring().clone() }
			if name != '' {
				return name
			}
		}
	}
	return platform_gdk_backend()
}

// install_content_rules compiles and installs a WebKit Content Blocker rule list.
pub fn (wv LinuxWebView) install_content_rules(rules_json string) ! {
	assert_main_thread()!
	if wv.closed || wv.manager == unsafe { nil } {
		return BackendError{
			message: 'webview: install_content_rules called on a closed webview'
		}
	}
	parse_content_rules(rules_json)!
	dir_path, compiled_ok := install_linux_content_rules_sync_wait(wv.manager, wv.view_id,
		wv.cfg, rules_json, effective_content_rules_schemes(wv.cfg))!
	if dir_path != '' {
		mut reg := unsafe { g_linux_registry }
		reg.mu.lock()
		if mut st := reg.guards[wv.view_id] {
			st.filter_store_dir = dir_path
		}
		reg.mu.unlock()
	}
	if wv.cfg.strict_guards && !compiled_ok {
		return BackendError{
			message: 'webview: strict_guards enabled and content rules did not finish compiling'
		}
	}
}

// capture_snapshot captures the live WebKitGTK viewport as encoded PNG or JPEG bytes.
pub fn (wv LinuxWebView) capture_snapshot(opts SnapshotOptions) ![]u8 {
	clean := validate_snapshot_options(opts)!
	assert_main_thread()!
	if wv.closed || wv.view == unsafe { nil } {
		return BackendError{
			message: 'webview: capture_snapshot called on a closed webview'
		}
	}
	fmt_code := if clean.format == .jpeg { i32(1) } else { i32(0) }
	mut raw_ptr := unsafe { nil }
	mut raw_len := i32(0)
	ok := unsafe {
		C.vulpi_gtk_capture_snapshot(wv.view, fmt_code, i32(clean.quality),
			i32(clean.width), i32(clean.height), &raw_ptr, &raw_len)
	}
	if ok == 0 || raw_ptr == unsafe { nil } || raw_len <= 0 {
		return BackendError{
			message: 'webview: WebKitGTK snapshot capture failed'
		}
	}
	mut out := []u8{len: int(raw_len)}
	unsafe {
		vmemcpy(out.data, raw_ptr, int(raw_len))
		C.g_free(raw_ptr)
	}
	return out
}

// close disconnects native signals, unregisters the script handler,
// releases the BridgeContext from the GC pin registry, destroys the GTK
// window, and quits the GTK main loop only when the last window closes
// and `exit_on_last_window_closed` is enabled. Idempotent. Main thread only.
pub fn (mut wv LinuxWebView) close() {
	if wv.closed {
		return
	}
	wv.closed = true
	native_closed := wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed
	if wv.bridge_ctx != unsafe { nil } {
		wv.bridge_ctx.enabled = false
	}
	if wv.show_fallback_timer_id != 0 {
		unsafe {
			C.vulpi_gtk_cancel_source(wv.show_fallback_timer_id)
		}
		wv.show_fallback_timer_id = 0
	}
	if !native_closed {
		unsafe {
			if wv.manager != nil {
				if wv.signal_handler_id != 0 {
					C.g_signal_handler_disconnect(wv.manager, wv.signal_handler_id)
				}
				C.webkit_user_content_manager_unregister_script_message_handler(wv.manager,
					bridge_handler_name.str)
			}
			if wv.view != nil && wv.policy_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.view, wv.policy_handler_id)
			}
			if wv.view != nil && wv.permission_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.view, wv.permission_handler_id)
			}
			if wv.view != nil && wv.load_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.view, wv.load_handler_id)
			}
			if wv.view != nil && wv.load_failed_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.view, wv.load_failed_handler_id)
			}
			if wv.view != nil && wv.process_term_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.view, wv.process_term_handler_id)
			}
			if wv.view != nil && wv.devtools_shortcut_id != 0 {
				C.g_signal_handler_disconnect(wv.view, wv.devtools_shortcut_id)
			}
			if wv.view != nil && wv.close_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.view, wv.close_handler_id)
			}
			if wv.view != nil {
				C.vulpi_gtk_disconnect_dnd(wv.view, voidptr(wv.bridge_ctx))
			}
			if wv.window != nil && wv.configure_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.window, wv.configure_handler_id)
			}
			if wv.window != nil && wv.delete_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.window, wv.delete_handler_id)
			}
			if wv.window != nil && wv.destroy_handler_id != 0 {
				C.g_signal_handler_disconnect(wv.window, wv.destroy_handler_id)
			}
		}
	}
	cleanup_linux_view_state(wv.view_id)
	wv.filter_store_dir = ''
	release_bridge_context(wv.view_id)
	store_menu_tree(u64(wv.window), []MenuItem{})
	unsafe {
		if wv.window != nil && !native_closed {
			C.gtk_widget_destroy(wv.window)
		}
		if wv.web_context != nil {
			C.g_object_unref(wv.web_context)
			wv.web_context = nil
		}
	}
	wv.window = unsafe { nil }
	wv.view = unsafe { nil }
	wv.manager = unsafe { nil }
	wv.signal_handler_id = 0
	wv.policy_handler_id = 0
	wv.permission_handler_id = 0
	wv.load_handler_id = 0
	wv.load_failed_handler_id = 0
	wv.process_term_handler_id = 0
	wv.devtools_shortcut_id = 0
	wv.close_handler_id = 0
	wv.configure_handler_id = 0
	wv.delete_handler_id = 0
	wv.destroy_handler_id = 0
	if mark_window_closed(wv.view_id) {
		unsafe {
			if C.gtk_main_level() > 0 {
				C.gtk_main_quit()
			}
		}
	}
}

// run runs the GTK main loop. It blocks until the last window closes
// (`exit_on_last_window_closed`) and must be called on the main thread.
// It is not called by `create`, so headless callers and tests never
// enter the GUI loop implicitly.
pub fn (wv &LinuxWebView) run() {
	if wv.closed || wv.window == nil || (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return
	}
	unsafe {
		C.gtk_main()
	}
}

// run_tray starts the opt-in tray event loop for an existing webview.
// The tray owns its resources only while this call blocks; the webview
// remains owned by V and is closed on successful return.
fn (mut wv LinuxWebView) run_tray(cfg TrayConfig) ! {
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: cannot run tray on a closed webview'
		}
	}
	unsafe {
		if wv.window != nil && wv.delete_handler_id != 0 {
			C.g_signal_handler_disconnect(wv.window, wv.delete_handler_id)
			wv.delete_handler_id = 0
		}
	}
	c_items := to_c_tray_items(cfg.menu)
	items_ptr := if c_items.len > 0 { voidptr(c_items.data) } else { unsafe { nil } }
	png_ptr := if cfg.icon_png.len > 0 { &u8(cfg.icon_png.data) } else { unsafe { nil } }
	mut cb_box := &TrayCallbackBox{}
	cb_fn := if cfg.on_action != unsafe { nil } {
		cb_box.set(cfg.on_action)
		voidptr(vulpi_tray_action_trampoline)
	} else {
		unsafe { nil }
	}
	cb_ctx := if cb_fn != unsafe { nil } { voidptr(cb_box) } else { unsafe { nil } }
	close_flag := if cfg.close_to_tray { i32(1) } else { i32(0) }
	result := unsafe {
		C.vulpi_linux_run_tray_ex(wv.window, cfg.id.str, cfg.icon_name.str, png_ptr,
			i32(cfg.icon_png.len), cfg.tooltip.str, items_ptr, i32(c_items.len), close_flag,
			cb_fn, cb_ctx)
	}
	cb_box.clear()
	if result == 0 {
		unsafe {
			if wv.window != nil && wv.delete_handler_id == 0 {
				wv.delete_handler_id = C.g_signal_connect_data(wv.window, c'delete-event',
					voidptr(on_linux_delete_event), voidptr(wv.view_id), nil, 0)
			}
		}
		return BackendError{
			message: 'webview: could not create tray (missing themed icon, session bus setup failure, or active GTK main loop)'
		}
	}
	if result == 2 {
		// The native window was destroyed during the loop. Do not destroy
		// its released handle again, but still clean up bridge/window state.
		wv.closed = true
		if wv.bridge_ctx != unsafe { nil } {
			wv.bridge_ctx.enabled = false
		}
		cleanup_linux_view_state(wv.view_id)
		wv.filter_store_dir = ''
		release_bridge_context(wv.view_id)
		mark_window_closed(wv.view_id)
		unsafe {
			if wv.web_context != nil {
				C.g_object_unref(wv.web_context)
				wv.web_context = nil
			}
		}
		wv.window = unsafe { nil }
		wv.view = unsafe { nil }
		wv.manager = unsafe { nil }
		wv.signal_handler_id = 0
		wv.policy_handler_id = 0
		wv.configure_handler_id = 0
		wv.delete_handler_id = 0
		return
	}
	wv.close()
}

// linux_engine_version returns the WebKitGTK version of the loaded runtime
// library (not the headers the app was built against). The probe does not
// need a display or GTK initialisation.
fn linux_engine_version() ?EngineVersion {
	major := int(C.webkit_get_major_version())
	minor := int(C.webkit_get_minor_version())
	micro := int(C.webkit_get_micro_version())
	if major == 0 {
		return none
	}
	return EngineVersion{
		engine: 'webkitgtk'
		major:  major
		minor:  minor
		micro:  micro
		raw:    '${major}.${minor}.${micro}'
	}
}

// --- Wave 4 Track 1: Linux WindowPolishHost implementation ---

// start_dragging initiates a native window move drag.
pub fn (wv LinuxWebView) start_dragging() ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: start_dragging called on a closed webview'
		}
	}
	if unsafe { C.vulpi_gtk_start_dragging(wv.window) } == 0 {
		return BackendError{
			message: 'webview: failed to start window drag on GTK'
		}
	}
}

// start_resize_dragging initiates a native window resize drag.
pub fn (wv LinuxWebView) start_resize_dragging(dir ResizeDirection) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: start_resize_dragging called on a closed webview'
		}
	}
	if unsafe { C.vulpi_gtk_start_resize_dragging(wv.window, i32(int(dir))) } == 0 {
		return BackendError{
			message: 'webview: failed to start resize drag on GTK'
		}
	}
}

// set_title_bar_style updates the native title bar style where supported.
pub fn (wv LinuxWebView) set_title_bar_style(style TitleBarStyle) ! {
	_ = style
	return UnsupportedError{
		message: 'webview: title_bar_style is macOS-only'
	}
}

// set_hidden_title toggles hidden title text where supported.
pub fn (wv LinuxWebView) set_hidden_title(hidden bool) ! {
	_ = hidden
	return UnsupportedError{
		message: 'webview: hidden_title is macOS-only'
	}
}

// set_traffic_light_position repositions macOS window control buttons.
pub fn (wv LinuxWebView) set_traffic_light_position(x f64, y f64) ! {
	_ = x
	_ = y
	return UnsupportedError{
		message: 'webview: traffic_light_position is macOS-only'
	}
}

// theme returns the resolved window color scheme (light or dark).
pub fn (wv LinuxWebView) theme() !WindowTheme {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: theme called on a closed webview'
		}
	}
	code := unsafe { C.vulpi_gtk_get_theme(wv.window) }
	return if code == 2 { WindowTheme.dark } else { WindowTheme.light }
}

// set_theme forces light/dark theme or reverts to system appearance.
pub fn (wv LinuxWebView) set_theme(t WindowTheme) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_theme called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_theme(wv.window, i32(int(t)))
	}
}

// set_progress_bar updates the taskbar or dock progress indicator.
pub fn (wv LinuxWebView) set_progress_bar(state ProgressBarState) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_progress_bar called on a closed webview'
		}
	}
	if state.status in [.indeterminate, .paused, .error] {
		return UnsupportedError{
			message: 'webview: Linux Unity LauncherEntry D-Bus supports only none and normal progress bar states'
		}
	}
	app_id := effective_app_id(wv.cfg)
	visible := if state.status == .normal { i32(1) } else { i32(0) }
	pct := if state.progress < 0 {
		0.0
	} else if state.progress > 100 {
		1.0
	} else {
		f64(state.progress) / 100.0
	}
	unsafe {
		C.vulpi_gtk_unity_launcher_update(app_id.str, 1, pct, visible, 0, 0, 0)
	}
}

// set_badge_count sets or clears the numeric taskbar/dock badge.
pub fn (wv LinuxWebView) set_badge_count(count ?int) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_badge_count called on a closed webview'
		}
	}
	app_id := effective_app_id(wv.cfg)
	if c := count {
		unsafe {
			C.vulpi_gtk_unity_launcher_update(app_id.str, 0, 0.0, 0, 1, i64(c), 1)
		}
	} else {
		unsafe {
			C.vulpi_gtk_unity_launcher_update(app_id.str, 0, 0.0, 0, 1, 0, 0)
		}
	}
}

// set_badge_label sets or clears the text dock badge label.
pub fn (wv LinuxWebView) set_badge_label(label ?string) ! {
	_ = label
	return UnsupportedError{
		message: 'webview: set_badge_label is macOS-only'
	}
}

// set_overlay_icon sets or clears the Windows taskbar overlay icon.
pub fn (wv LinuxWebView) set_overlay_icon(icon ?WindowIcon) ! {
	_ = icon
	return UnsupportedError{
		message: 'webview: set_overlay_icon is Windows-only'
	}
}

// request_user_attention requests or cancels OS user attention.
pub fn (wv LinuxWebView) request_user_attention(kind AttentionType) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: request_user_attention called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_request_user_attention(wv.window, i32(int(kind)))
	}
}

// set_skip_taskbar hides or shows the window in the OS taskbar.
pub fn (wv LinuxWebView) set_skip_taskbar(skip bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_skip_taskbar called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_skip_taskbar(wv.window, if skip { i32(1) } else { i32(0) })
	}
}

// set_effects applies or clears native window backdrop/vibrancy effects.
pub fn (wv LinuxWebView) set_effects(cfg WindowEffectsConfig) ! {
	if cfg.effect == .none {
		return
	}
	return UnsupportedError{
		message: 'webview: native window backdrop effects are unsupported on Linux'
	}
}

// set_content_protected toggles screen-capture exclusion on the window.
pub fn (wv LinuxWebView) set_content_protected(enabled bool) ! {
	_ = enabled
	return UnsupportedError{
		message: 'webview: screen-capture content protection is unsupported on Linux'
	}
}

// set_background_color updates the native window and webview background color.
pub fn (wv LinuxWebView) set_background_color(color RgbaColor) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_background_color called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_background_color(wv.window, wv.view, i32(color.r), i32(color.g),
			i32(color.b), i32(color.a))
	}
}

// set_cursor_icon sets the window cursor icon.
pub fn (wv LinuxWebView) set_cursor_icon(icon string) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_cursor_icon called on a closed webview'
		}
	}
	norm := normalize_cursor_icon(icon)!
	unsafe {
		C.vulpi_gtk_set_cursor_icon(wv.window, norm.str)
	}
}

// set_cursor_visible hides or shows the cursor over the window.
pub fn (wv LinuxWebView) set_cursor_visible(visible bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_cursor_visible called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_cursor_visible(wv.window, if visible { i32(1) } else { i32(0) })
	}
}

// set_cursor_position warps the cursor relative to the window.
pub fn (wv LinuxWebView) set_cursor_position(x f64, y f64, logical bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_cursor_position called on a closed webview'
		}
	}
	if unsafe {
		C.vulpi_gtk_set_cursor_position(wv.window, x, y, if logical { i32(1) } else { i32(0) })
	} == 0 {
		return UnsupportedError{
			message: 'webview: set_cursor_position is unsupported on Wayland'
		}
	}
}

// set_cursor_grab confines or releases the cursor within the window.
pub fn (wv LinuxWebView) set_cursor_grab(grab bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_cursor_grab called on a closed webview'
		}
	}
	if unsafe { C.vulpi_gtk_set_cursor_grab(wv.window, if grab { i32(1) } else { i32(0) }) } == 0 {
		return BackendError{
			message: 'webview: failed to update cursor grab on GTK'
		}
	}
}

// set_ignore_cursor_events toggles click-through pointer passthrough.
pub fn (wv LinuxWebView) set_ignore_cursor_events(ignore bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_ignore_cursor_events called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_ignore_cursor_events(wv.window, if ignore { i32(1) } else { i32(0) })
	}
}

// set_visible_on_all_workspaces pins or unpins the window across workspaces.
pub fn (wv LinuxWebView) set_visible_on_all_workspaces(visible bool) ! {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: set_visible_on_all_workspaces called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_set_visible_on_all_workspaces(wv.window, if visible { i32(1) } else { i32(0) })
	}
}

// set_shadow toggles the native OS window drop shadow.
pub fn (wv LinuxWebView) set_shadow(enabled bool) ! {
	_ = enabled
	return UnsupportedError{
		message: 'webview: window drop shadow control is unsupported on Linux'
	}
}

// set_simple_fullscreen toggles macOS borderless simple fullscreen.
pub fn (wv LinuxWebView) set_simple_fullscreen(enabled bool) ! {
	_ = enabled
	return UnsupportedError{
		message: 'webview: set_simple_fullscreen is macOS-only'
	}
}

// --- Wave 5 Track 1 (#266-#269): Linux WebKitGTK Implementations ---

fn on_linux_cookies_cb(op_id u64, json_c &char, err_c &char) {
	cb := take_cookies_cb(op_id) or { return }
	err_msg := if err_c != unsafe { nil } { unsafe { err_c.vstring().clone() } } else { '' }
	raw_json := if json_c != unsafe { nil } { unsafe { json_c.vstring().clone() } } else { '[]' }
	if err_msg != '' {
		cb([]WebviewCookie{}, err_msg)
		return
	}
	cb(decode_cookies_json(raw_json), '')
}

fn on_linux_void_cb(op_id u64, err_c &char) {
	cb := take_void_cb(op_id) or { return }
	err_msg := if err_c != unsafe { nil } { unsafe { err_c.vstring().clone() } } else { '' }
	cb(err_msg)
}

fn on_linux_download_decide(user_data voidptr, dl_id_c &char, url_c &char,
	suggested_c &char, source_uri_c &char, dest_buf &char, dest_cap i32) i32 {
	view_id := u64(user_data)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[view_id] or {
		reg.mu.unlock()
		return 0
	}
	cfg := st.cfg
	reg.mu.unlock()
	dl_id := if dl_id_c != unsafe { nil } {
		unsafe { dl_id_c.vstring().clone() }
	} else {
		next_download_id()
	}
	url := if url_c != unsafe { nil } { unsafe { url_c.vstring().clone() } } else { '' }
	raw_suggested := if suggested_c != unsafe { nil } {
		unsafe { suggested_c.vstring().clone() }
	} else {
		''
	}
	src_uri := if source_uri_c != unsafe { nil } {
		unsafe { source_uri_c.vstring().clone() }
	} else {
		''
	}
	src_origin := extract_origin(src_uri)
	sanitized_name := sanitize_download_filename(raw_suggested)
	req := DownloadRequest{
		id:                 dl_id
		url:                url
		suggested_filename: sanitized_name
		source_origin:      src_origin
		is_trusted_origin:  is_trusted_download_origin(src_origin, cfg)
	}
	dec := evaluate_download_request(req, cfg)
	if ev_cb := cfg.on_download_event {
		ev_cb(DownloadEvent{
			id:                 dl_id
			kind:               .requested
			url:                url
			suggested_filename: sanitized_name
			destination:        dec.destination
		})
	}
	if !dec.allow || dec.destination == '' || dest_buf == unsafe { nil } || dest_cap <= 1 {
		return 0
	}
	max_copy := int(dest_cap) - 1
	copy_len := if dec.destination.len < max_copy { dec.destination.len } else { max_copy }
	unsafe {
		C.memcpy(dest_buf, dec.destination.str, u64(copy_len))
		dest_buf[copy_len] = 0
	}
	return 1
}

fn on_linux_download_progress(user_data voidptr, dl_id_c &char, url_c &char,
	dest_c &char, received u64, total u64) {
	view_id := u64(user_data)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[view_id] or {
		reg.mu.unlock()
		return
	}
	ev_cb_opt := st.cfg.on_download_event
	reg.mu.unlock()
	if ev_cb := ev_cb_opt {
		ev_cb(DownloadEvent{
			id:             if dl_id_c != unsafe { nil } {
				unsafe { dl_id_c.vstring().clone() }
			} else {
				''
			}
			kind:           .progress
			url:            if url_c != unsafe { nil } {
				unsafe { url_c.vstring().clone() }
			} else {
				''
			}
			destination:    if dest_c != unsafe { nil } {
				unsafe { dest_c.vstring().clone() }
			} else {
				''
			}
			received_bytes: received
			total_bytes:    total
		})
	}
}

fn on_linux_download_finished(user_data voidptr, dl_id_c &char, url_c &char,
	dest_c &char, success i32, err_c &char) {
	view_id := u64(user_data)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[view_id] or {
		reg.mu.unlock()
		return
	}
	ev_cb_opt := st.cfg.on_download_event
	reg.mu.unlock()
	if ev_cb := ev_cb_opt {
		ev_cb(DownloadEvent{
			id:            if dl_id_c != unsafe { nil } {
				unsafe { dl_id_c.vstring().clone() }
			} else {
				''
			}
			kind:          .finished
			url:           if url_c != unsafe { nil } {
				unsafe { url_c.vstring().clone() }
			} else {
				''
			}
			destination:   if dest_c != unsafe { nil } {
				unsafe { dest_c.vstring().clone() }
			} else {
				''
			}
			success:       success != 0
			error_message: if err_c != unsafe { nil } {
				unsafe { err_c.vstring().clone() }
			} else {
				''
			}
		})
	}
}

// set_zoom sets the WebKitGTK zoom level.
pub fn (wv LinuxWebView) set_zoom(factor f64) ! {
	validated := validate_zoom_factor(factor)!
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: set_zoom called on a closed webview'
		}
	}
	unsafe { C.vulpi_gtk_set_zoom(wv.view, validated) }
}

// zoom returns the current WebKitGTK zoom level.
pub fn (wv LinuxWebView) zoom() !f64 {
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: zoom called on a closed webview'
		}
	}
	return unsafe { C.vulpi_gtk_get_zoom(wv.view) }
}

// set_zoom_hotkeys_enabled toggles Ctrl +/-/0 zoom shortcuts on GTK.
pub fn (wv LinuxWebView) set_zoom_hotkeys_enabled(enabled bool) ! {
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: set_zoom_hotkeys_enabled called on a closed webview'
		}
	}
	unsafe { C.vulpi_gtk_set_zoom_hotkeys(wv.view, if enabled { i32(1) } else { i32(0) }) }
}

// set_user_agent updates the WebKitGTK User-Agent setting.
pub fn (wv LinuxWebView) set_user_agent(user_agent string) ! {
	validated := validate_user_agent(user_agent)!
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: set_user_agent called on a closed webview'
		}
	}
	unsafe { C.vulpi_gtk_set_user_agent(wv.view, validated.str) }
}

// add_initialization_script registers a user script on WebKitGTK strictly after the bridge.
pub fn (wv LinuxWebView) add_initialization_script(script InitScript) ! {
	validate_init_script(script)!
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: add_initialization_script called on a closed webview'
		}
	}
	wrapped := wrap_init_script_for_frame(script, true)
	unsafe {
		C.vulpi_gtk_add_init_script(wv.view, wrapped.str, if script.for_all_frames {
			i32(1)
		} else {
			i32(0)
		})
	}
}

// cookies_async retrieves all cookies in this WebKitGTK view's cookie manager.
pub fn (wv LinuxWebView) cookies_async(cb CookiesCallback) ! {
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: cookies_async called on a closed webview'
		}
	}
	op_id := register_cookies_cb(cb)
	if unsafe { C.vulpi_gtk_cookies_get_all(wv.view, op_id, voidptr(on_linux_cookies_cb)) } == 0 {
		_ = take_cookies_cb(op_id)
		return BackendError{
			message: 'webview: WebKitCookieManager unavailable'
		}
	}
}

// cookies_for_url_async retrieves cookies matching `url` in this WebKitGTK view.
pub fn (wv LinuxWebView) cookies_for_url_async(url string, cb CookiesCallback) ! {
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: cookies_for_url_async called on a closed webview'
		}
	}
	op_id := register_cookies_cb(cb)
	if unsafe {
		C.vulpi_gtk_cookies_get_for_url(wv.view, url.str, op_id, voidptr(on_linux_cookies_cb))
	} == 0 {
		_ = take_cookies_cb(op_id)
		return BackendError{
			message: 'webview: WebKitCookieManager unavailable'
		}
	}
}

// set_cookie_async adds or updates `cookie` in this WebKitGTK view's cookie manager.
pub fn (wv LinuxWebView) set_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) ! {
	validate_webview_cookie(cookie)!
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: set_cookie_async called on a closed webview'
		}
	}
	op_id := register_void_cb(cb)
	ss := normalize_cookie_same_site(cookie.same_site)
	c_path := if cookie.path.trim_space() != '' { cookie.path.trim_space() } else { '/' }
	if unsafe {
		C.vulpi_gtk_cookie_set(wv.view, cookie.name.str, cookie.value.str, cookie.domain.str,
			c_path.str, if cookie.http_only { i32(1) } else { i32(0) }, if cookie.secure {
				i32(1)
			} else {
				i32(0)
			}, ss.str, cookie.expires, op_id, voidptr(on_linux_void_cb))
	} == 0 {
		_ = take_void_cb(op_id)
		return BackendError{
			message: 'webview: failed to set cookie on WebKitCookieManager'
		}
	}
}

// delete_cookie_async removes `cookie` from this WebKitGTK view's cookie manager.
pub fn (wv LinuxWebView) delete_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) ! {
	validate_webview_cookie(cookie)!
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: delete_cookie_async called on a closed webview'
		}
	}
	op_id := register_void_cb(cb)
	ss := normalize_cookie_same_site(cookie.same_site)
	c_path := if cookie.path.trim_space() != '' { cookie.path.trim_space() } else { '/' }
	if unsafe {
		C.vulpi_gtk_cookie_delete(wv.view, cookie.name.str, cookie.value.str, cookie.domain.str,
			c_path.str, if cookie.http_only { i32(1) } else { i32(0) }, if cookie.secure {
				i32(1)
			} else {
				i32(0)
			}, ss.str, cookie.expires, op_id, voidptr(on_linux_void_cb))
	} == 0 {
		_ = take_void_cb(op_id)
		return BackendError{
			message: 'webview: failed to delete cookie on WebKitCookieManager'
		}
	}
}

// clear_all_browsing_data_async clears cookies, cache, localStorage, and IndexedDB.
pub fn (wv LinuxWebView) clear_all_browsing_data_async(cb VoidAsyncCallback) ! {
	assert_main_thread()!
	if wv.closed || wv.view == nil {
		return BackendError{
			message: 'webview: clear_all_browsing_data_async called on a closed webview'
		}
	}
	op_id := register_void_cb(cb)
	if unsafe { C.vulpi_gtk_clear_browsing_data(wv.view, op_id, voidptr(on_linux_void_cb)) } == 0 {
		_ = take_void_cb(op_id)
		return BackendError{
			message: 'webview: WebKitWebsiteDataManager unavailable'
		}
	}
}

// LinuxChildWebView is a positioned WebKitGTK child webview embedded inside a
// host `GtkWindow` overlay with its own bridge and capability set (#269).
@[heap]
pub struct LinuxChildWebView {
mut:
	parent_window   voidptr
	parent_view_id  u64
	view            voidptr
	manager         voidptr
	web_context     voidptr
	bridge_ctx      &BridgeContext = unsafe { nil }
	signal_id       u64
	child_id        u64
	lbl             string
	cfg             ChildWebviewConfig
	cur_bounds      WebviewBounds
	initial_bounds  WebviewBounds
	initial_win     WindowSize
	auto_resize_cfg AutoResizeConfig
	vis             bool = true
	closed          bool
}

// id returns the unique child view identifier.
pub fn (c LinuxChildWebView) id() u64 {
	return c.child_id
}

// label returns the child webview label.
pub fn (c LinuxChildWebView) label() string {
	return c.lbl
}

// navigate loads `url` in this child webview.
pub fn (c LinuxChildWebView) navigate(url string) ! {
	validate_url_with_schemes(url, c.cfg.custom_schemes)!
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	unsafe { C.webkit_web_view_load_uri(c.view, url.str) }
}

// eval evaluates `js` in this child webview.
pub fn (c LinuxChildWebView) eval(js string) ! {
	if js.trim_space() == '' {
		return InvalidConfigError{
			message: 'webview: eval script must not be empty'
		}
	}
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	linux_eval_script_raw(c.view, js)
}

// set_bounds updates this child webview's position and size inside the host window.
pub fn (mut c LinuxChildWebView) set_bounds(bounds WebviewBounds) ! {
	validate_webview_bounds(bounds)!
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	c.cur_bounds = bounds
	c.initial_bounds = bounds
	unsafe {
		C.vulpi_gtk_overlay_set_child_bounds(c.parent_window, c.view, i32(bounds.x),
			i32(bounds.y), i32(bounds.width), i32(bounds.height))
	}
}

// bounds returns this child webview's current bounds.
pub fn (c LinuxChildWebView) bounds() WebviewBounds {
	return c.cur_bounds
}

// set_auto_resize updates how this child webview adapts on host window resize.
pub fn (mut c LinuxChildWebView) set_auto_resize(auto_resize AutoResizeConfig) ! {
	c.auto_resize_cfg = auto_resize
}

// focus moves keyboard focus to this child webview.
pub fn (c LinuxChildWebView) focus() ! {
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	unsafe { C.vulpi_gtk_widget_focus(c.view) }
}

// is_focused reports whether this child webview currently holds focus.
pub fn (c LinuxChildWebView) is_focused() bool {
	if c.closed || c.view == unsafe { nil } {
		return false
	}
	return unsafe { C.vulpi_gtk_widget_is_focused(c.view) != 0 }
}

// set_visible shows or hides this child webview.
pub fn (mut c LinuxChildWebView) set_visible(visible bool) ! {
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	c.vis = visible
	unsafe { C.vulpi_gtk_widget_set_visible(c.view, if visible { i32(1) } else { i32(0) }) }
}

// is_visible reports whether this child webview is visible.
pub fn (c LinuxChildWebView) is_visible() bool {
	if c.closed || c.view == unsafe { nil } {
		return false
	}
	return c.vis
}

// set_zoom updates this child webview's zoom level.
pub fn (c LinuxChildWebView) set_zoom(factor f64) ! {
	validated := validate_zoom_factor(factor)!
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	unsafe { C.vulpi_gtk_set_zoom(c.view, validated) }
}

// zoom returns this child webview's zoom level.
pub fn (c LinuxChildWebView) zoom() !f64 {
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	return unsafe { C.vulpi_gtk_get_zoom(c.view) }
}

// set_background_color updates this child webview's background color.
pub fn (c LinuxChildWebView) set_background_color(color RgbaColor) ! {
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	unsafe {
		C.vulpi_gtk_set_view_background_color(c.view, i32(color.r), i32(color.g), i32(color.b),
			i32(color.a))
	}
}

// emit dispatches an event to JS listeners in this child webview.
pub fn (c LinuxChildWebView) emit(event string, payload_json string) ! {
	assert_main_thread()!
	if c.closed || c.view == unsafe { nil } {
		return BackendError{
			message: 'webview: child webview "${c.lbl}" is closed'
		}
	}
	linux_eval_script_raw(c.view, bridge_emit_script(event, payload_json))
}

// close destroys only this child webview, leaving the host window and siblings running.
pub fn (mut c LinuxChildWebView) close() ! {
	if c.closed {
		return
	}
	assert_main_thread()!
	c.closed = true
	if c.bridge_ctx != unsafe { nil } {
		c.bridge_ctx.native_closed = true
		c.bridge_ctx.enabled = false
	}
	release_bridge_context(c.child_id)
	_ = mark_window_closed(c.child_id)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	if mut st := reg.guards[c.parent_view_id] {
		st.children.delete(c.lbl)
	}
	reg.mu.unlock()
	unsafe {
		if c.manager != nil && c.signal_id != 0 {
			C.g_signal_handler_disconnect(c.manager, c.signal_id)
			C.webkit_user_content_manager_unregister_script_message_handler(c.manager,
				bridge_handler_name.str)
		}
		if c.view != nil {
			C.vulpi_gtk_overlay_remove_child(c.parent_window, c.view)
			c.view = nil
		}
		if c.web_context != nil {
			C.g_object_unref(c.web_context)
			c.web_context = nil
		}
	}
}

fn linux_resize_children_for_window(parent_view_id u64, width int, height int) {
	if width <= 0 || height <= 0 {
		return
	}
	new_win := WindowSize{
		width:  width
		height: height
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	mut st := reg.guards[parent_view_id] or {
		reg.mu.unlock()
		return
	}
	st.win_size = new_win
	mut kids := []&LinuxChildWebView{cap: st.children.len}
	for _, k in st.children {
		kids << k
	}
	reg.mu.unlock()
	for mut k in kids {
		if k.closed || k.view == unsafe { nil } {
			continue
		}
		nb := compute_resized_bounds(k.initial_bounds, k.initial_win, new_win, k.auto_resize_cfg)
		k.cur_bounds = nb
		unsafe {
			C.vulpi_gtk_overlay_set_child_bounds(k.parent_window, k.view, i32(nb.x), i32(nb.y),
				i32(nb.width), i32(nb.height))
		}
	}
}

// add_child_webview embeds a positioned child webview inside this host window (#269).
pub fn (mut wv LinuxWebView) add_child_webview(cfg ChildWebviewConfig, mut router ipc.Router, origin string) !ChildWebview {
	validate_child_webview_config(cfg)!
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: add_child_webview called on a closed host window'
		}
	}
	lbl := cfg.label.trim_space()
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[wv.view_id] or {
		reg.mu.unlock()
		return BackendError{
			message: 'webview: host window state not found'
		}
	}
	if lbl in st.children {
		reg.mu.unlock()
		return InvalidConfigError{
			message: 'webview: duplicate child webview label "${lbl}"'
		}
	}
	win_sz := if st.win_size.width > 0 && st.win_size.height > 0 {
		st.win_size
	} else {
		WindowSize{
			width:  wv.cfg.width
			height: wv.cfg.height
		}
	}
	reg.mu.unlock()

	child_wv_cfg := Config{
		title:                   lbl
		url:                     cfg.url
		debug:                   cfg.debug
		max_payload_bytes:       cfg.max_payload_bytes
		allow_remote_navigation: cfg.allow_remote_navigation
		navigation_allowlist:    cfg.navigation_allowlist
		custom_schemes:          cfg.custom_schemes
		incognito:               cfg.incognito
		data_directory:          cfg.data_directory
		data_store_identifier:   cfg.data_store_identifier
		proxy_url:               cfg.proxy_url
		user_agent:              cfg.user_agent
		zoom:                    cfg.zoom
		zoom_hotkeys_enabled:    cfg.zoom_hotkeys_enabled
		background_color:        cfg.background_color
		transparent:             cfg.transparent
		initialization_scripts:  cfg.initialization_scripts
		permissions:             cfg.permissions
		permission_window:       lbl
	}
	eff_dir := effective_data_directory(child_wv_cfg)
	unsafe {
		custom_ctx := C.vulpi_gtk_create_web_context_ex(eff_dir.str, c'', if cfg.incognito {
			i32(1)
		} else {
			i32(0)
		}, cfg.proxy_url.trim_space().str)
		ctx := if custom_ctx != nil { custom_ctx } else { C.webkit_web_context_get_default() }
		ensure_linux_protocol_registered(ctx, merge_custom_schemes(child_wv_cfg))
		cview := C.vulpi_gtk_new_view_with_options(custom_ctx, 0, 0)
		if cview == nil {
			if custom_ctx != nil {
				C.g_object_unref(custom_ctx)
			}
			return BackendError{
				message: 'webview: failed to create child WebKitWebView'
			}
		}
		if cfg.user_agent.trim_space() != '' {
			C.vulpi_gtk_set_user_agent(cview, cfg.user_agent.trim_space().str)
		}
		if cfg.zoom > 0 {
			C.vulpi_gtk_set_zoom(cview, cfg.zoom)
		}
		C.vulpi_gtk_set_zoom_hotkeys(cview, if cfg.zoom_hotkeys_enabled { i32(1) } else { i32(0) })
		if cfg.background_color.set {
			C.vulpi_gtk_set_view_background_color(cview, i32(cfg.background_color.r),
				i32(cfg.background_color.g), i32(cfg.background_color.b), i32(cfg.background_color.a))
		} else if cfg.transparent {
			C.vulpi_gtk_set_view_background_color(cview, 0, 0, 0, 0)
		}
		token := generate_bridge_frame_token() or {
			if custom_ctx != nil {
				C.g_object_unref(custom_ctx)
			}
			C.gtk_widget_destroy(cview)
			return BackendError{
				message: err.msg()
			}
		}
		child_id := register_window(false)
		bctx := &BridgeContext{
			view:                cview
			router:              &router
			perms:               cfg.permissions
			window:              lbl
			origin:              origin
			enabled:             true
			view_id:             child_id
			max_payload_bytes:   if cfg.max_payload_bytes > 0 {
				cfg.max_payload_bytes
			} else {
				ipc.default_max_message_bytes
			}
			eval_script_fn:      linux_eval_script_raw
			frame_token:         token
			require_frame_token: true
		}
		retain_bridge_context(child_id, bctx)
		mgr, sig_id := install_bridge(cview, bctx, child_wv_cfg) or {
			release_bridge_context(child_id)
			_ = mark_window_closed(child_id)
			if custom_ctx != nil {
				C.g_object_unref(custom_ctx)
			}
			C.gtk_widget_destroy(cview)
			return err
		}
		for s in cfg.initialization_scripts {
			wrapped := wrap_init_script_for_frame(s, true)
			C.vulpi_gtk_add_init_script(cview, wrapped.str, if s.for_all_frames {
				i32(1)
			} else {
				i32(0)
			})
		}
		C.vulpi_gtk_overlay_add_child(wv.window, cview, i32(cfg.bounds.x), i32(cfg.bounds.y),
			i32(cfg.bounds.width), i32(cfg.bounds.height), if cfg.visible { i32(1) } else { i32(0) })
		if cfg.focused {
			C.vulpi_gtk_widget_focus(cview)
		}
		child := &LinuxChildWebView{
			parent_window:   wv.window
			parent_view_id:  wv.view_id
			view:            cview
			manager:         mgr
			web_context:     custom_ctx
			bridge_ctx:      bctx
			signal_id:       sig_id
			child_id:        child_id
			lbl:             lbl
			cfg:             cfg
			cur_bounds:      cfg.bounds
			initial_bounds:  cfg.bounds
			initial_win:     win_sz
			auto_resize_cfg: cfg.auto_resize
			vis:             cfg.visible
		}
		reg.mu.lock()
		if mut host_st := reg.guards[wv.view_id] {
			host_st.children[lbl] = child
		}
		reg.mu.unlock()
		if cfg.url != '' {
			C.webkit_web_view_load_uri(cview, cfg.url.str)
		}
		return ChildWebview(child)
	}
}

// child_webviews returns all open child webviews attached to this host window.
pub fn (mut wv LinuxWebView) child_webviews() []ChildWebview {
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	defer { reg.mu.unlock() }
	st := reg.guards[wv.view_id] or { return []ChildWebview{} }
	mut out := []ChildWebview{cap: st.children.len}
	for _, k in st.children {
		if !k.closed {
			out << ChildWebview(k)
		}
	}
	return out
}

// remove_child_webview closes and detaches the named child webview.
pub fn (mut wv LinuxWebView) remove_child_webview(label string) ! {
	lbl := label.trim_space()
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[wv.view_id] or {
		reg.mu.unlock()
		return error('webview: unknown child webview "${lbl}"')
	}
	mut child := st.children[lbl] or {
		reg.mu.unlock()
		return error('webview: unknown child webview "${lbl}"')
	}
	reg.mu.unlock()
	child.close()!
}

// focus_child_webview moves focus to `label` (or back to the primary view when empty).
pub fn (mut wv LinuxWebView) focus_child_webview(label string) ! {
	assert_main_thread()!
	lbl := label.trim_space()
	if lbl == '' {
		if wv.view != unsafe { nil } {
			unsafe { C.vulpi_gtk_widget_focus(wv.view) }
		}
		return
	}
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	st := reg.guards[wv.view_id] or {
		reg.mu.unlock()
		return error('webview: unknown child webview "${lbl}"')
	}
	child := st.children[lbl] or {
		reg.mu.unlock()
		return error('webview: unknown child webview "${lbl}"')
	}
	reg.mu.unlock()
	child.focus()!
}
