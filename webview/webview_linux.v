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

// LinuxNavGuard holds pinned navigation policy config for one LinuxWebView.
@[heap]
struct LinuxNavGuard {
	cfg Config
}

// LinuxGuardRegistry pins per-view navigation guards and scheme registration.
@[heap]
struct LinuxGuardRegistry {
mut:
	mu                 &sync.Mutex = sync.new_mutex()
	registered_schemes map[string]bool
	guards             map[u64]&LinuxNavGuard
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
	// delete_handler_id is the GLib signal id for delete-event.
	delete_handler_id u64
	// destroy_handler_id is the GLib signal id for destroy.
	destroy_handler_id u64
	// configure_handler_id is the GLib signal id for configure-event.
	configure_handler_id u64
	// closed records whether `close` has released the window.
	closed bool
}

// linux_eval_script_raw evaluates a raw JS script on a WebKitWebView pointer.
fn linux_eval_script_raw(view voidptr, script string) {
	if view == unsafe { nil } || script == '' {
		return
	}
	unsafe {
		C.webkit_web_view_evaluate_javascript(view, script.str, -1, nil, nil, nil,
			nil, nil)
	}
}

// on_linux_idle_dispatch runs one queued `dispatch_main` task on the GTK
// main loop and returns 0 (`G_SOURCE_REMOVE`) so GLib removes the idle source.
fn on_linux_idle_dispatch(data voidptr) int {
	task_id := u64(data)
	run_dispatched_task(task_id)
	return 0
}

// ensure_linux_protocol_registered registers `vulpi://` and all configured
// custom URI schemes on the default `WebKitWebContext` as secure & CORS-enabled.
fn ensure_linux_protocol_registered(schemes []string) {
	unsafe {
		ctx := C.webkit_web_context_get_default()
		if ctx == nil {
			return
		}
		mut to_register := []string{}
		mut reg := g_linux_registry
		reg.mu.lock()
		for s in schemes {
			norm := s.trim_space().to_lower()
			if norm != '' && !reg.registered_schemes[norm] {
				reg.registered_schemes[norm] = true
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
		c_range := C.vulpi_gtk_scheme_request_header(request, c'Range')
		range_hdr := if c_range != nil { c_range.vstring().clone() } else { '' }
		mut req_headers := map[string]string{}
		if range_hdr != '' {
			req_headers['Range'] = range_hdr
		}
		resp := resolve_native_protocol_request(ProtocolRequest{
			uri:     raw_uri
			method:  method
			headers: req_headers
			range:   range_hdr
		}) or {
			quark := C.g_quark_from_static_string(c'vulpi-protocol')
			gerr := C.g_error_new_literal(quark, 400, err.msg().str)
			C.webkit_uri_scheme_request_finish_error(request, gerr)
			C.g_error_free(gerr)
			return
		}
		mut stream := voidptr(nil)
		mut stream_len := i64(0)
		if resp.file_path != '' {
			byte_len := if resp.is_partial {
				resp.range_end - resp.range_start + 1
			} else {
				resp.total_size
			}
			stream = C.vulpi_gtk_open_bounded_file_stream(resp.file_path.str,
				resp.range_start, byte_len)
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
			for k, v in resp.headers {
				C.soup_message_headers_append(headers, k.str, v.str)
			}
			C.webkit_uri_scheme_response_set_http_headers(scheme_resp, headers)
		}
		C.webkit_uri_scheme_request_finish_with_response(request, scheme_resp)
		C.g_object_unref(scheme_resp)
		C.g_object_unref(stream)
	}
}

// on_linux_decide_policy enforces navigation allowlist and denies external popups.
fn on_linux_decide_policy(_web_view voidptr, decision voidptr, decision_type int, user_data voidptr) bool {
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
			if (guard.cfg.navigation_filter != unsafe { nil }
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
			if navigation_frame_decision(target, guard.cfg, kind) == .deny {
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
				|| !check_navigation_frame(c_uri.vstring().clone(), guard.cfg, is_main == 1) {
				C.webkit_policy_decision_ignore(decision)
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
	} else {
		emit_window_moved_event(ctx, a, b)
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

// on_linux_filter_ready opens the associated SchemeGates when WebKit content rules compile.
fn on_linux_filter_ready(user_data voidptr, ok int) {
	if user_data == unsafe { nil } {
		return
	}
	mut fctx := &LinuxFilterCtx(user_data)
	fctx.ok = ok != 0
	fctx.done = true
	if fctx.rule_gate != unsafe { nil } {
		if fctx.ok {
			fctx.rule_gate.set_ready()
		} else {
			fctx.rule_gate.set_failed('content rule compilation failed')
		}
	}
	if fctx.ok {
		mut p_reg := default_protocol_registry()
		for s in fctx.schemes {
			p_reg.mark_scheme_ready(s)
		}
	}
}

// on_linux_delete_event handles window manager close (`delete-event`) and
// quits the GTK main loop only when the last open window closes and
// `exit_on_last_window_closed` is enabled.
fn on_linux_delete_event(_widget voidptr, _event voidptr, user_data voidptr) bool {
	view_id := u64(user_data)
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	reg.guards.delete(view_id)
	reg.mu.unlock()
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

// install_linux_content_rules_sync_wait installs `rules_json` on `manager` and
// gates `schemes` fail-closed until `WebKitUserContentFilterStore` finishes.
fn install_linux_content_rules_sync_wait(manager voidptr, app_id string, rules_json string, schemes []string) ! {
	if manager == unsafe { nil } || rules_json.trim_space() == '' {
		return
	}
	mut p_reg := default_protocol_registry()
	for s in schemes {
		p_reg.set_scheme_gate(s, true)
	}
	clean_app := if app_id.trim_space() != '' { app_id.trim_space() } else { 'vulpi' }
	store_dir := os.join_path(os.temp_dir(), 'vulpi-content-filters-${clean_app}')
	os.mkdir_all(store_dir) or {}
	mut fctx := &LinuxFilterCtx{
		schemes:   schemes.clone()
		rule_gate: new_scheme_gate()
	}
	filter_id := 'vulpi-rules-${os.getpid()}-${time.now().unix_milli()}'
	unsafe {
		C.vulpi_gtk_install_content_rules(manager, store_dir.str, filter_id.str,
			rules_json.str, voidptr(on_linux_filter_ready), voidptr(fctx))
	}
	deadline := time.now().unix_milli() + 1000
	for !fctx.done && time.now().unix_milli() < deadline {
		unsafe {
			C.g_main_context_iteration(nil, false)
		}
		time.sleep(2 * time.millisecond)
	}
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
		ctx := C.webkit_web_context_get_default()
		if ctx != nil && auto_on {
			C.vulpi_gtk_set_automation_allowed(ctx, 1)
		}
		ensure_linux_protocol_registered(schemes)
		window := C.gtk_window_new(0) // 0 = GTK_WINDOW_TOPLEVEL
		if window == nil {
			return BackendError{
				message: 'webview: gtk_window_new returned nil'
			}
		}
		view := if auto_on {
			C.vulpi_gtk_new_automation_view(ctx)
		} else {
			C.webkit_web_view_new()
		}
		if view == nil {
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
		}
		settings := C.webkit_web_view_get_settings(view)
		if settings != nil {
			if use_software_compositing(window) {
				C.webkit_settings_set_hardware_acceleration_policy(settings,
					C.WEBKIT_HARDWARE_ACCELERATION_POLICY_NEVER)
			}
			C.webkit_settings_set_enable_developer_extras(settings, effective_debug(cfg.debug))
			C.vulpi_gtk_settings_harden(settings, if cfg.disable_link_preconnect {
				1
			} else {
				0
			}, if cfg.disable_webrtc { 1 } else { 0 })
		}
		C.vulpi_gtk_drag_drop_set(view, if cfg.drag_drop_enabled { 1 } else { 0 })
		view_id := register_window(cfg.exit_on_last_window_closed)
		limit := if cfg.max_payload_bytes > 0 {
			cfg.max_payload_bytes
		} else {
			ipc.default_max_message_bytes
		}
		token := generate_bridge_frame_token() or {
			mark_window_closed(view_id)
			return BackendError{
				message: err.msg()
			}
		}
		bridge_ctx := &BridgeContext{
			view:                   view
			router:                 &ipc.Router{}
			view_id:                view_id
			max_payload_bytes:      limit
			allow_subframe_origins: cfg.allow_subframe_origins.clone()
			eval_script_fn:         linux_eval_script_raw
			frame_token:            token
		}
		retain_bridge_context(view_id, bridge_ctx)
		if cfg.drag_drop_enabled {
			C.vulpi_gtk_connect_dnd(view, voidptr(on_linux_dnd_event), voidptr(bridge_ctx))
		}
		manager, signal_id := install_bridge(view, bridge_ctx, cfg) or {
			release_bridge_context(view_id)
			mark_window_closed(view_id)
			C.gtk_widget_destroy(window)
			return err
		}
		rules_json := effective_content_rules_json(cfg)
		if rules_json.trim_space() != '' {
			install_linux_content_rules_sync_wait(manager, cfg.app_id,
				rules_json, schemes) or {}
		}
		mut reg := g_linux_registry
		reg.mu.lock()
		reg.guards[view_id] = &LinuxNavGuard{
			cfg: cfg
		}
		reg.mu.unlock()
		policy_id := C.g_signal_connect_data(view, c'decide-policy',
			voidptr(on_linux_decide_policy), voidptr(view_id), nil, 0)
		permission_id := C.g_signal_connect_data(view, c'permission-request',
			voidptr(on_linux_permission_request), voidptr(view_id), nil, 0)
		delete_id := C.g_signal_connect_data(window, c'delete-event',
			voidptr(on_linux_delete_event), voidptr(view_id), nil, 0)
		C.gtk_window_set_title(window, cfg.title.str)
		C.gtk_window_set_default_size(window, cfg.width, cfg.height)
		C.vulpi_gtk_set_window_constraints(window, cfg.min_width, cfg.min_height,
			if cfg.resizable { 1 } else { 0 })
		C.vulpi_gtk_menu_layout(window, view)
		configure_id := C.vulpi_gtk_connect_configure(window,
			voidptr(on_linux_geometry_event), voidptr(bridge_ctx))
		destroy_id := C.g_signal_connect_data(window, c'destroy',
			voidptr(on_linux_window_destroy), voidptr(bridge_ctx), nil, 0)
		if cfg.visible {
			C.gtk_widget_show_all(window)
		}
		mut wv := LinuxWebView{
			window:                window
			view:                  view
			manager:               manager
			cfg:                   cfg
			bridge_ctx:            bridge_ctx
			view_id:               view_id
			signal_handler_id:     signal_id
			policy_handler_id:     policy_id
			permission_handler_id: permission_id
			delete_handler_id:     delete_id
			destroy_handler_id:    destroy_id
			configure_handler_id:  configure_id
		}
		if cfg.url != '' {
			wv.navigate(cfg.url) or {
				wv.close()
				return err
			}
		}
		return wv
	}
}

// on_linux_window_destroy invalidates the borrowed handles and wakes
// the GTK main loop when a user closes the window.
fn on_linux_window_destroy(_window voidptr, user_data voidptr) {
	unsafe {
		if user_data != nil {
			mut ctx := &BridgeContext(user_data)
			ctx.native_closed = true
			ctx.enabled = false
		}
		if C.gtk_main_level() > 0 {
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
	handle_linux_message(js_result, unsafe { nil }, user_data)
}

// WebKitGTK 2.40+ binds this reply to the original postMessage promise.
fn on_script_message_with_reply(_manager voidptr, value voidptr, reply voidptr, user_data voidptr) i32 {
	handle_linux_message(value, reply, user_data)
	return 1
}

fn handle_linux_message(value voidptr, reply voidptr, user_data voidptr) {
	unsafe {
		if value == nil || user_data == nil {
			return
		}
		ctx := &BridgeContext(user_data)
		if ctx == nil || !ctx.enabled || ctx.native_closed || ctx.view == nil {
			return
		}
		js_value := if reply == nil {
			C.webkit_javascript_result_get_js_value(value)
		} else {
			value
		}
		if js_value == nil || !C.jsc_value_is_string(js_value) {
			return
		}
		inner_raw, sender_origin := decode_linux_message(js_value, ctx) or { return }
		outcome := dispatch_bridge_message(ctx, inner_raw, sender_origin)
		if outcome.id == '' {
			// WebKit replies with undefined. Queued work settles via dispatch_main.
			return
		}
		if reply != nil {
			// A one-byte status keeps both success and error strings lossless.
			text := if outcome.ok { outcome.result } else { outcome.error_msg }
			C.vulpi_gtk_reply_string(js_value, reply, outcome.ok, text.str, text.len)
			return
		}
		linux_eval_script_raw(ctx.view, bridge_response_script(outcome))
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
		if ctx.max_payload_bytes > 0 && raw.len > ctx.max_payload_bytes + 4096 {
			return error('Linux bridge envelope too large')
		}
		c_uri := C.webkit_web_view_get_uri(ctx.view)
		top_uri := if c_uri == nil { '' } else { c_uri.vstring_literal() }
		return unwrap_linux_bridge_message(raw, ctx.frame_token, top_uri, ctx.allow_subframe_origins)
	}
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
		top_source := wrap_linux_bridge_script(bridge_script(), ctx.frame_token) +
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
		if cfg.allow_subframe_origins.len > 0 {
			sub_source := 'window.__vulpi_allow_subframe__=true;\n' +
				wrap_linux_bridge_script(bridge_script(), ctx.frame_token)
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
	validate_url_with_schemes(url, wv.cfg.custom_schemes)!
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
			nil, nil)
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

// emit pushes a native-to-JS event via `window.__vulpi__.emit`.
pub fn (wv LinuxWebView) emit(event string, payload_json string) ! {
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

// is_maximized reports whether the GTK window is maximized.
pub fn (wv LinuxWebView) is_maximized() !bool {
	assert_main_thread()!
	if wv.closed || wv.window == nil {
		return BackendError{
			message: 'webview: is_maximized called on a closed webview'
		}
	}
	mut is_max := 0
	mut is_min := 0
	mut is_fs := 0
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
	mut is_max := 0
	mut is_min := 0
	mut is_fs := 0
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
	mut is_max := 0
	mut is_min := 0
	mut is_fs := 0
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
		C.vulpi_gtk_set_fullscreen(wv.window, if enabled { 1 } else { 0 })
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
	mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := 0, 0, 0, 0, 0, 0
	mut sf := 1.0
	unsafe {
		C.vulpi_gtk_get_geometry(wv.window, wv.view, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
	}
	return WindowSize{
		width:  iw
		height: ih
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
	mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := 0, 0, 0, 0, 0, 0
	mut sf := 1.0
	unsafe {
		C.vulpi_gtk_get_geometry(wv.window, wv.view, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
	}
	return WindowSize{
		width:  ow
		height: oh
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
	mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := 0, 0, 0, 0, 0, 0
	mut sf := 1.0
	unsafe {
		C.vulpi_gtk_get_geometry(wv.window, wv.view, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
	}
	return WindowPosition{
		x: ox
		y: oy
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
	count := unsafe { C.vulpi_gtk_monitor_count(wv.window) }
	mut out := []MonitorInfo{cap: count}
	for i in 0 .. count {
		mut x, mut y, mut w, mut h, mut primary := 0, 0, 0, 0, 0
		mut sf := 1.0
		mut buf := [128]u8{}
		ok := unsafe {
			C.vulpi_gtk_monitor_at(wv.window, i, &x, &y, &w, &h, &sf, &primary,
				&char(&buf[0]), 128)
		}
		if ok != 0 {
			name := unsafe { cstring_to_vstring(&char(&buf[0])) }
			out << MonitorInfo{
				name:         name
				x:            x
				y:            y
				width:        w
				height:       h
				scale_factor: sf
				is_primary:   primary != 0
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
		C.vulpi_gtk_open_devtools(wv.view)
	}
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
	install_linux_content_rules_sync_wait(wv.manager, wv.cfg.app_id, rules_json,
		merge_custom_schemes(wv.cfg))!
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
	fmt_code := if clean.format == .jpeg { 1 } else { 0 }
	mut raw_ptr := unsafe { nil }
	mut raw_len := 0
	ok := unsafe {
		C.vulpi_gtk_capture_snapshot(wv.view, fmt_code, clean.quality, clean.width,
			clean.height, &raw_ptr, &raw_len)
	}
	if ok == 0 || raw_ptr == unsafe { nil } || raw_len <= 0 {
		return BackendError{
			message: 'webview: WebKitGTK snapshot capture failed'
		}
	}
	mut out := []u8{len: raw_len}
	unsafe {
		vmemcpy(out.data, raw_ptr, raw_len)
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
	mut reg := unsafe { g_linux_registry }
	reg.mu.lock()
	reg.guards.delete(wv.view_id)
	reg.mu.unlock()
	release_bridge_context(wv.view_id)
	store_menu_tree(u64(wv.window), []MenuItem{})
	unsafe {
		if wv.window != nil && !native_closed {
			C.gtk_widget_destroy(wv.window)
		}
	}
	wv.window = unsafe { nil }
	wv.view = unsafe { nil }
	wv.manager = unsafe { nil }
	wv.signal_handler_id = 0
	wv.policy_handler_id = 0
	wv.permission_handler_id = 0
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
	result := unsafe { C.vulpi_linux_run_tray(wv.window, cfg.icon_name.str, cfg.tooltip.str) }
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
		mut reg := unsafe { g_linux_registry }
		reg.mu.lock()
		reg.guards.delete(wv.view_id)
		reg.mu.unlock()
		release_bridge_context(wv.view_id)
		mark_window_closed(wv.view_id)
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
