// Darwin backend for vulpi.webview using WKWebView and Cocoa.
//
// Headless safety: `create_backend` asks the shim whether a display
// exists before creating any window, so a missing display returns
// NoDisplayError instead of aborting.
//
// Thread affinity: all methods must run on the main thread, the thread
// that created the view. Ownership: DarwinWebView owns the opaque shim
// handle; `close` destroys it exactly once.
module webview

import sync
import time
import vulpi.capabilities
import vulpi.ipc

$if darwin {
	// DarwinNavGuard holds pinned navigation config, lifecycle hooks, guard state, and page generation per view ID.
	@[heap]
	struct DarwinNavGuard {
	mut:
		cfg                  Config
		handle               voidptr
		page_generation      u64 = 1
		has_committed        bool
		content_rules_active bool
		win_size             WindowSize
		children             map[string]&DarwinChildWebView
	}

	@[heap]
	struct DarwinGuardRegistry {
	mut:
		mu     &sync.Mutex = sync.new_mutex()
		guards map[u64]&DarwinNavGuard
	}

	const g_darwin_registry = &DarwinGuardRegistry{
		mu: sync.new_mutex()
	}

	// DarwinFilterCtx tracks one asynchronous WKContentRuleListStore compile.
	@[heap]
	struct DarwinFilterCtx {
	mut:
		done    bool
		ok      bool
		err_msg string
		view_id u64
		schemes []string
	}

	@[heap]
	struct DarwinFilterRegistry {
	mut:
		mu      &sync.Mutex = sync.new_mutex()
		pending map[u64]&DarwinFilterCtx
	}

	const g_darwin_filters = &DarwinFilterRegistry{
		mu: sync.new_mutex()
	}

	@[heap]
	struct DarwinTerminateRegistry {
	mut:
		mu    &sync.Mutex = sync.new_mutex()
		hooks []fn ()
		fired bool
	}

	const g_darwin_terminate = &DarwinTerminateRegistry{
		mu: sync.new_mutex()
	}

	// register_darwin_terminate_hook registers a cleanup callback to run when
	// macOS sends `NSApplicationWillTerminateNotification` (idempotent).
	pub fn register_darwin_terminate_hook(hook fn ()) {
		if hook == unsafe { nil } {
			return
		}
		mut reg := unsafe { g_darwin_terminate }
		reg.mu.lock()
		reg.hooks << hook
		reg.mu.unlock()
		unsafe {
			C.vulpi_darwin_register_terminate_hook(voidptr(on_darwin_will_terminate))
		}
	}

	fn on_darwin_will_terminate() {
		mut reg := unsafe { g_darwin_terminate }
		reg.mu.lock()
		if reg.fired {
			reg.mu.unlock()
			return
		}
		reg.fired = true
		hooks := reg.hooks.clone()
		reg.mu.unlock()
		for h in hooks {
			h()
		}
	}

	fn darwin_reset_terminate_hooks_for_test() {
		mut reg := unsafe { g_darwin_terminate }
		reg.mu.lock()
		reg.hooks.clear()
		reg.fired = false
		reg.mu.unlock()
		unsafe {
			C.vulpi_darwin_reset_terminate_hook_for_test()
		}
	}

	fn on_darwin_show_fallback_main(data voidptr) {
		view_id := u64(data)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		guard := reg.guards[view_id] or {
			reg.mu.unlock()
			return
		}
		handle := guard.handle
		timeout_ms := guard.cfg.show_fallback_timeout_ms
		reg.mu.unlock()
		if handle == unsafe { nil } {
			return
		}
		if unsafe { C.vulpi_darwin_is_visible(handle) == 0 } {
			eprintln('vulpi.webview: show_fallback_timeout_ms (${timeout_ms}ms) elapsed while window hidden; showing window')
			unsafe {
				C.vulpi_darwin_show(handle)
			}
		}
	}

	fn darwin_show_fallback_wait(view_id u64, timeout_ms int) {
		time.sleep(time.Duration(timeout_ms) * time.millisecond)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		still_open := view_id in reg.guards
		reg.mu.unlock()
		if still_open {
			unsafe {
				C.vulpi_darwin_dispatch_main(voidptr(on_darwin_show_fallback_main),
					voidptr(view_id))
			}
		}
	}

	// DarwinWebView is the macOS WebView backend (WKWebView + Cocoa).
	// Its native handle is owned by the shim and is released only by
	// `close`; do not copy this struct after creation.
	pub struct DarwinWebView {
	mut:
		// handle is the opaque shim handle (window + web view pair).
		handle voidptr
		// cfg is the validated configuration used at creation.
		cfg Config
		// bridge_ctx is the heap bridge state kept as callback ctx.
		bridge_ctx &BridgeContext
		// view_id is the WindowManager / BridgeContext registry id.
		view_id u64
		// guards records runtime security guard probes captured at view creation.
		guards GuardStatus
		// closed records whether `close` has released the handle.
		closed bool
	}

	// darwin_eval_script_raw evaluates JS on a Darwin handle pointer.
	fn darwin_eval_script_raw(handle voidptr, script string) {
		if handle == unsafe { nil } || script == '' {
			return
		}
		unsafe {
			C.vulpi_darwin_eval(handle, script.str)
		}
	}

	// on_darwin_main_dispatch invokes a queued `dispatch_main` task.
	fn on_darwin_main_dispatch(data voidptr) {
		task_id := u64(data)
		run_dispatched_task(task_id)
	}

	// on_darwin_geometry_event emits `window:moved` and `window:resized`.
	fn on_darwin_geometry_event(user_data voidptr, is_resize i32, a i32, b i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		if is_resize != 0 {
			emit_window_resized_event(ctx, int(a), int(b))
			darwin_resize_children_for_window(ctx.view_id, int(a), int(b))
		} else {
			emit_window_moved_event(ctx, int(a), int(b))
		}
	}

	// on_darwin_dnd_event maps macOS WKWebView drag events onto `FileDropEvent`.
	fn on_darwin_dnd_event(user_data voidptr, kind i32, paths_ptr &&char, count i32, x f64, y f64) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		mut paths := []string{}
		unsafe {
			if paths_ptr != nil && count > 0 {
				for i in 0 .. int(count) {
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

	// on_darwin_filter_ready opens per-webview gated custom schemes when WKContentRuleList finishes.
	fn on_darwin_filter_ready(user_data voidptr, ok i32, err_c &char) {
		if user_data == unsafe { nil } {
			return
		}
		key := u64(user_data)
		mut freg := unsafe { g_darwin_filters }
		freg.mu.lock()
		mut fctx := freg.pending[key] or { &DarwinFilterCtx(user_data) }
		freg.pending.delete(key)
		freg.mu.unlock()
		fctx.ok = ok != 0
		fctx.err_msg = if err_c != unsafe { nil } {
			unsafe { err_c.vstring().clone() }
		} else {
			''
		}
		fctx.done = true
		mut p_reg := default_protocol_registry()
		if fctx.ok {
			for s in fctx.schemes {
				p_reg.mark_webview_scheme_ready(fctx.view_id, s)
			}
		} else {
			msg := if fctx.err_msg != '' {
				fctx.err_msg
			} else {
				'WKContentRuleList compilation failed'
			}
			for s in fctx.schemes {
				p_reg.mark_webview_scheme_failed(fctx.view_id, s, msg)
			}
		}
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		mut guard_opt := &DarwinNavGuard{}
		if mut guard := reg.guards[fctx.view_id] {
			guard.content_rules_active = fctx.ok
			guard_opt = guard
		}
		handle := guard_opt.handle
		rules_cb := guard_opt.cfg.on_content_rules_compiled
		reg.mu.unlock()
		if handle != unsafe { nil } {
			darwin_eval_script_raw(handle, bridge_content_rules_status_script(ContentRulesStatusEvent{
				ok:            fctx.ok
				error_message: fctx.err_msg
			}))
		}
		if cb := rules_cb {
			cb(int(fctx.view_id), fctx.ok, fctx.err_msg)
		}
	}

	// Copy ordinary fields directly into Foundation. Preserve the block parser's
	// Unicode whitespace, embedded NUL and first-colon behavior for custom headers.
	fn darwin_scheme_headers(mime string, fields map[string]string) voidptr {
		for name, value in fields {
			if !name.is_pure_ascii() || !value.is_pure_ascii() || name.contains_any(':\0')
				|| value.contains('\0') {
				block := format_http_headers_block(fields)
				return C.vulpi_darwin_scheme_headers(mime.str, block.str)
			}
		}
		headers := C.vulpi_darwin_scheme_headers(mime.str, c'')
		for k, v in fields {
			name := clean_header_field(k)
			if name == '' {
				continue
			}
			value := clean_header_field(v)
			C.vulpi_darwin_add_header(headers, name.str, u64(name.len), value.str, u64(value.len))
		}
		return headers
	}

	@[heap]
	struct DarwinHeaderCollector {
	mut:
		headers     map[string]string
		raw_headers [][2]string
	}

	fn on_darwin_collect_scheme_header(user_data voidptr, name_c &char, val_c &char) {
		if user_data == unsafe { nil } || name_c == unsafe { nil } {
			return
		}
		mut col := &DarwinHeaderCollector(user_data)
		name := unsafe { name_c.vstring().clone() }
		val := if val_c != unsafe { nil } { unsafe { val_c.vstring().clone() } } else { '' }
		if name !in col.headers {
			col.headers[name] = val
		}
		col.raw_headers << [name, val]!
	}

	// on_darwin_scheme_request serves `vulpi://` and custom schemes via `ProtocolRegistry`
	// (supporting async completion & compiling `SchemeGate` holds without blocking Cocoa).
	fn on_darwin_scheme_reply(task_ptr voidptr, resp ProtocolResponse) {
		unsafe {
			headers := darwin_scheme_headers(resp.mime_type, resp.headers)
			body_ptr := if resp.body.len > 0 { voidptr(resp.body.data) } else { nil }
			C.vulpi_darwin_scheme_reply_ex(task_ptr, i32(resp.status), headers,
				resp.file_path.str, i32(resp.file_fd), if resp.file_nofollow {
					i32(1)
				} else {
					i32(0)
				}, resp.file_dev, resp.file_inode, resp.range_start, resp.range_end,
				if resp.is_partial { i32(1) } else { i32(0) }, body_ptr, i32(resp.body.len))
			C.vulpi_darwin_release_headers(headers)
		}
	}

	fn on_darwin_scheme_fail(task_ptr voidptr, reason string) {
		unsafe {
			C.vulpi_darwin_scheme_fail(task_ptr, reason.str)
		}
	}

	fn on_darwin_scheme_request(ctx_ptr voidptr, task_ptr voidptr, c_uri &char, c_method &char, c_range &char) {
		unsafe {
			if task_ptr == nil || c_uri == nil {
				return
			}
			raw_uri := c_uri.vstring().clone()
			method := if c_method != nil { c_method.vstring().clone() } else { 'GET' }
			mut col := &DarwinHeaderCollector{}
			C.vulpi_darwin_scheme_request_headers(task_ptr,
				voidptr(on_darwin_collect_scheme_header), voidptr(col))
			range_hdr := if c_range != nil { c_range.vstring().clone() } else { '' }
			if range_hdr != '' && 'Range' !in col.headers {
				col.headers['Range'] = range_hdr
			}
			mut webview_id := u64(0)
			mut max_body := ipc.default_max_message_bytes
			mut bctx := &BridgeContext(nil)
			if ctx_ptr != nil {
				bctx = &BridgeContext(ctx_ptr)
				webview_id = bctx.view_id
				if bctx.max_payload_bytes > 0 {
					max_body = bctx.max_payload_bytes
				}
			}
			max_body = effective_scheme_body_limit(bctx, raw_uri, max_body)
			mut fk_code := i32(0)
			mut orig_buf := [512]u8{}
			C.vulpi_darwin_scheme_request_frame_info(task_ptr, &fk_code,
				&char(&orig_buf[0]), i32(512))
			req_origin := cstring_to_vstring(&char(&orig_buf[0]))
			fk := match fk_code {
				1 { FrameKind.main }
				2 { FrameKind.child }
				else { FrameKind.unknown }
			}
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
			mut body_bytes := []u8{}
			mut body_len := i32(0)
			mut too_large := i32(0)
			mut read_error := i32(0)
			raw_body := C.vulpi_darwin_scheme_request_body(task_ptr, i32(max_body), &body_len,
				&too_large, &read_error)
			if read_error != 0 {
				if raw_body != nil {
					C.vulpi_darwin_free_bytes(raw_body)
				}
				on_darwin_scheme_reply(task_ptr, finalize_native_body_error(base_req,
					400, 'Bad Request', 'request body read failed', 'body_read_error'))
				return
			}
			if too_large != 0 {
				if raw_body != nil {
					C.vulpi_darwin_free_bytes(raw_body)
				}
				msg := format_payload_too_large_message(base_req, max_body)
				on_darwin_scheme_reply(task_ptr, finalize_native_body_error(base_req,
					413, 'Payload Too Large', msg, 'payload_too_large'))
				return
			}
			if raw_body != nil && body_len > 0 {
				body_bytes = []u8{len: int(body_len)}
				C.memcpy(body_bytes.data, raw_body, int(body_len))
			}
			if raw_body != nil {
				C.vulpi_darwin_free_bytes(raw_body)
			}
			full_req := ProtocolRequest{
				...base_req
				body: body_bytes
			}
			if len_err := validate_request_body_length(full_req) {
				on_darwin_scheme_reply(task_ptr, len_err)
				return
			}
			resolve_native_protocol_request_async_raw(full_req, task_ptr,
				on_darwin_scheme_reply, on_darwin_scheme_fail)
		}
	}

	fn on_darwin_page_load(user_data voidptr, phase_code i32, c_url &char) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		url := if c_url != unsafe { nil } { unsafe { c_url.vstring().clone() } } else { '' }
		phase := match phase_code {
			0 { PageLoadPhase.started }
			1 { PageLoadPhase.committed }
			2 { PageLoadPhase.finished }
			else { return }
		}
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		mut guard := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		if phase == .committed {
			if guard.has_committed {
				guard.page_generation++
			} else {
				guard.has_committed = true
			}
		}
		gen := guard.page_generation
		cb := guard.cfg.on_page_load
		reg.mu.unlock()
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), PageLoadEvent{
				url:        url
				phase:      phase
				generation: gen
			})
		}
	}

	fn on_darwin_load_failed(user_data voidptr, c_url &char, c_err &char, err_code i32, is_provisional i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		url := if c_url != unsafe { nil } { unsafe { c_url.vstring().clone() } } else { '' }
		err_msg := if c_err != unsafe { nil } {
			unsafe { c_err.vstring().clone() }
		} else {
			'load failed'
		}
		eprintln('vulpi.webview: page load failed (url=${url}, code=${err_code}, provisional=${is_provisional != 0}): ${err_msg}')
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		guard := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		handle := guard.handle
		cb := guard.cfg.on_page_load_error
		reg.mu.unlock()
		ev := PageLoadErrorEvent{
			url:           url
			error_message: err_msg
			provisional:   is_provisional != 0
		}
		if handle != unsafe { nil } {
			darwin_eval_script_raw(handle, bridge_page_load_error_script(ev))
		}
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), ev)
		}
	}

	fn on_darwin_process_terminated(user_data voidptr, _reason i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		eprintln('vulpi.webview: web content process terminated (darwin)')
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		guard := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		handle := guard.handle
		cb := guard.cfg.on_web_process_terminated
		reg.mu.unlock()
		ev := WebProcessTerminatedEvent{
			reason: 'terminated'
		}
		if handle != unsafe { nil } {
			darwin_eval_script_raw(handle, bridge_web_process_terminated_script(ev))
		}
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), ev)
		}
	}

	fn on_darwin_close_requested(user_data voidptr) i32 {
		if user_data == unsafe { nil } {
			return 0
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		mut close_cb := ?fn (int) bool(none)
		if g := reg.guards[ctx.view_id] {
			close_cb = g.cfg.on_close_requested
		}
		reg.mu.unlock()
		if cb := close_cb {
			return if cb(int(ctx.view_id)) { i32(1) } else { i32(0) }
		}
		return 0
	}

	fn on_darwin_focus_changed(user_data voidptr, focused_code i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		focused := focused_code != 0
		emit_window_focus_changed_event(ctx, focused)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		cb := g.cfg.on_focus_changed
		reg.mu.unlock()
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), focused)
		}
	}

	fn on_darwin_scale_changed(user_data voidptr, scale f64, width i32, height i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		emit_window_scale_changed_event(ctx, scale, int(width), int(height))
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		cb := g.cfg.on_scale_changed
		reg.mu.unlock()
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), scale, int(width), int(height))
		}
	}

	fn on_darwin_theme_changed(user_data voidptr, is_dark i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		theme := if is_dark != 0 { WindowTheme.dark } else { WindowTheme.light }
		emit_window_theme_changed_event(ctx, theme)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		cb := g.cfg.on_theme_changed
		reg.mu.unlock()
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), theme)
		}
	}

	fn on_darwin_destroyed(user_data voidptr) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		cb := g.cfg.on_window_destroyed
		reg.mu.unlock()
		if cb_fn := cb {
			cb_fn(int(ctx.view_id))
		}
	}

	fn on_darwin_open_panel_policy(user_data voidptr, is_main_frame i32, c_origin &char) i32 {
		if is_main_frame != 0 {
			return 1
		}
		if user_data == unsafe { nil } {
			return 0
		}
		ctx := &BridgeContext(user_data)
		origin := if c_origin != unsafe { nil } {
			unsafe { c_origin.vstring().clone() }
		} else {
			''
		}
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		guard := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return 0
		}
		reg.mu.unlock()
		return if should_allow_open_panel(false, origin, guard.cfg) { i32(1) } else { i32(0) }
	}

	// on_darwin_nav_policy enforces navigation allowlists, context filters, and popup denial.
	fn on_darwin_nav_policy(user_data voidptr, phase_code i32, c_url &char, fk_code i32) i32 {
		unsafe {
			if user_data == nil || c_url == nil {
				return if phase_code == 1 { i32(0) } else { i32(1) }
			}
			ctx := &BridgeContext(user_data)
			target := c_url.vstring().clone()
			mut reg := g_darwin_registry
			reg.mu.lock()
			guard := reg.guards[ctx.view_id] or {
				reg.mu.unlock()
				return if phase_code == 1 { i32(0) } else { i32(1) }
			}
			reg.mu.unlock()
			phase := match phase_code {
				1 { NavigationPhase.new_window }
				2 { NavigationPhase.response }
				else { NavigationPhase.request }
			}
			frame_kind := if fk_code == 0 {
				NavFrameKind.main_frame
			} else {
				NavFrameKind.sub_frame
			}
			if phase == .new_window {
				if guard.cfg.on_new_window != none {
					dec := evaluate_new_window_request(NewWindowRequest{
						url:              target
						source_window_id: int(ctx.view_id)
						source_origin:    ctx.origin
					}, guard.cfg)
					return if dec.action == .allow_in_current { i32(1) } else { i32(0) }
				}
				ctx_ok := if guard.cfg.navigation_context_filter != unsafe { nil } {
					guard.cfg.navigation_context_filter(NavigationDecisionContext{
						target_url: target
						phase:      phase
						frame_kind: frame_kind
					})
				} else {
					true
				}
				return if ctx_ok && should_allow_popup(target, guard.cfg) {
					i32(1)
				} else {
					i32(0)
				}
			}
			return if navigation_context_decision(NavigationDecisionContext{
				target_url: target
				phase:      phase
				frame_kind: frame_kind
			}, guard.cfg) == .allow {
				i32(1)
			} else {
				i32(0)
			}
		}
	}

	// install_darwin_content_rules_wait compiles WKContentRuleList and gates configured schemes per-webview until ready.
	fn install_darwin_content_rules_wait(handle voidptr, view_id u64, cfg Config, rules_json string, schemes []string) {
		if handle == unsafe { nil } || rules_json.trim_space() == '' {
			return
		}
		mut p_reg := default_protocol_registry()
		for s in schemes {
			mut gate := p_reg.set_webview_scheme_gate(view_id, s, true)
			gate.set_compiling(default_scheme_gate_timeout_ms)
		}
		mut fctx := &DarwinFilterCtx{
			view_id: view_id
			schemes: schemes.clone()
		}
		key := u64(voidptr(fctx))
		mut freg := unsafe { g_darwin_filters }
		freg.mu.lock()
		freg.pending[key] = fctx
		freg.mu.unlock()
		ident := effective_content_rules_identifier(cfg)
		store_dir := cfg.content_rules_store_dir.trim_space()
		unsafe {
			C.vulpi_darwin_install_content_rules(handle, ident.str, store_dir.str,
				rules_json.str, voidptr(on_darwin_filter_ready), voidptr(fctx))
		}
	}

	// create_backend creates a DarwinWebView or returns a typed error.
	fn create_backend(cfg Config) !WebView {
		return new_darwin_webview(cfg)!
	}

	// new_darwin_webview checks display availability and builds the window.
	fn new_darwin_webview(cfg Config) !DarwinWebView {
		unsafe {
			if C.vulpi_darwin_gui_available() == 0 {
				return NoDisplayError{
					message: 'webview: no display available (Darwin WindowServer unavailable)'
				}
			}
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
				router:                 &ipc.Router{}
				view_id:                view_id
				max_payload_bytes:      limit
				allow_subframe_origins: if cfg.bridge_main_frame_only {
					[]string{}
				} else {
					cfg.allow_subframe_origins.clone()
				}
				eval_script_fn:         darwin_eval_script_raw
				frame_token:            token
				require_frame_token:    true
			}
			retain_bridge_context(view_id, bridge_ctx)
			mut reg := g_darwin_registry
			reg.mu.lock()
			reg.guards[view_id] = &DarwinNavGuard{
				cfg:      cfg
				win_size: WindowSize{
					width:  cfg.width
					height: cfg.height
				}
			}
			reg.mu.unlock()
			schemes := merge_custom_schemes(cfg)
			schemes_csv := schemes.join(',')
			eff_data_dir := effective_data_directory(cfg)
			debug_flag := if effective_debug_for_config(cfg) { i32(1) } else { i32(0) }
			allow_dev_rel := i32(0)
			visible_flag := if cfg.visible { i32(1) } else { i32(0) }
			exit_flag := if cfg.exit_on_last_window_closed { i32(1) } else { i32(0) }
			subframes_flag := if !cfg.bridge_main_frame_only && cfg.allow_subframe_origins.len > 0 {
				i32(1)
			} else {
				i32(0)
			}
			resizable_flag := if cfg.resizable { i32(1) } else { i32(0) }
			drag_drop_flag := if cfg.drag_drop_enabled { i32(1) } else { i32(0) }
			auto_flag := if automation_enabled(cfg) { i32(1) } else { i32(0) }
			preconnect_flag := if cfg.disable_link_preconnect { i32(1) } else { i32(0) }
			webrtc_flag := if cfg.disable_webrtc { i32(1) } else { i32(0) }
			sig_quit_flag := if cfg.graceful_signal_quit { i32(1) } else { i32(0) }
			mut source := 'window.__vulpi_frame_token__=' + js_string_literal(token) + ';\n' +
				bridge_script_for_config(cfg) + trusted_origin_csp_script(cfg)
			if !cfg.bridge_main_frame_only && cfg.allow_subframe_origins.len > 0 {
				source = 'window.__vulpi_allow_subframe__=true;\n' + source
			}
			mut harden_mask := i32(0)
			native_opts := C.VulpiWindowOptions{
				min_width:                  i32(cfg.min_width)
				min_height:                 i32(cfg.min_height)
				max_width:                  i32(cfg.max_width)
				max_height:                 i32(cfg.max_height)
				x:                          i32(cfg.x)
				y:                          i32(cfg.y)
				has_position:               if cfg.has_position { i32(1) } else { i32(0) }
				center:                     if cfg.center { i32(1) } else { i32(0) }
				resizable:                  resizable_flag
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
				has_traffic_light_position: if cfg.has_traffic_light_position {
					i32(1)
				} else {
					i32(0)
				}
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
				visible_on_all_workspaces:  if cfg.visible_on_all_workspaces {
					i32(1)
				} else {
					i32(0)
				}
				effect:                     i32(int(cfg.effects.effect))
				effect_radius:              cfg.effects.radius
				theme:                      i32(int(cfg.theme))
				zoom:                       cfg.zoom
				zoom_hotkeys_enabled:       if cfg.zoom_hotkeys_enabled { i32(1) } else { i32(0) }
				incognito:                  if cfg.incognito { i32(1) } else { i32(0) }
				user_agent:                 cfg.user_agent.trim_space().str
				proxy_url:                  cfg.proxy_url.trim_space().str
				data_store_identifier:      cfg.data_store_identifier.trim_space().str
			}
			handle := C.vulpi_darwin_create_with_options(cfg.title.str, i32(cfg.width),
				i32(cfg.height), source.str, bridge_handler_name.str, schemes_csv.str,
				eff_data_dir.str, &native_opts, drag_drop_flag, debug_flag, allow_dev_rel,
				visible_flag, exit_flag, subframes_flag, auto_flag, preconnect_flag,
				webrtc_flag, sig_quit_flag, i32(limit), voidptr(on_darwin_script_message),
				voidptr(on_darwin_scheme_request), voidptr(on_darwin_nav_policy),
				voidptr(on_darwin_page_load), voidptr(on_darwin_close_requested),
				voidptr(on_darwin_geometry_event), voidptr(on_darwin_dnd_event),
				&harden_mask, voidptr(bridge_ctx))
			if handle == nil {
				reg.mu.lock()
				reg.guards.delete(view_id)
				reg.mu.unlock()
				release_bridge_context(view_id)
				mark_window_closed(view_id)
				return BackendError{
					message: 'webview: vulpi_darwin_create returned nil'
				}
			}
			reg.mu.lock()
			if mut g := reg.guards[view_id] {
				g.handle = handle
			}
			reg.mu.unlock()
			C.vulpi_darwin_set_lifecycle_callbacks(handle, voidptr(on_darwin_load_failed),
				voidptr(on_darwin_process_terminated))
			C.vulpi_darwin_set_polish_callbacks(handle, voidptr(on_darwin_focus_changed),
				voidptr(on_darwin_scale_changed), voidptr(on_darwin_theme_changed),
				voidptr(on_darwin_destroyed))
			C.vulpi_darwin_set_download_callbacks(handle, voidptr(on_darwin_download_decide),
				voidptr(on_darwin_download_progress), voidptr(on_darwin_download_finished))
			for s in cfg.initialization_scripts {
				wrapped := wrap_init_script_for_frame(s, true)
				C.vulpi_darwin_add_init_script(handle, wrapped.str, if s.for_all_frames {
					i32(1)
				} else {
					i32(0)
				})
			}
			if cfg.effects.effect != .none {
				st_code := match cfg.effects.state.trim_space().to_lower() {
					'active' { i32(1) }
					'inactive' { i32(2) }
					else { i32(0) }
				}
				C.vulpi_darwin_set_effects(handle, i32(int(cfg.effects.effect)), cfg.effects.radius,
					st_code)
			}
			C.vulpi_darwin_set_open_panel_callback(handle, voidptr(on_darwin_open_panel_policy))
			C.vulpi_darwin_set_devtools_shortcut(handle,
				if effective_devtools_shortcut_enabled(cfg) { i32(1) } else { i32(0) })
			C.vulpi_darwin_register_terminate_hook(voidptr(on_darwin_will_terminate))
			C.vulpi_darwin_set_menu_hooks(handle, voidptr(on_darwin_menu_check_toggle),
				handle, menu_closed_script().str)
			if cfg.icon_rgba.len >= 4 && cfg.icon_width > 0 && cfg.icon_height > 0 {
				C.vulpi_darwin_set_app_icon_rgba(cfg.icon_rgba.data, i32(cfg.icon_width),
					i32(cfg.icon_height))
			} else if cfg.icon_path.trim_space() != '' {
				C.vulpi_darwin_set_app_icon_file(cfg.icon_path.trim_space().str)
			}
			bridge_ctx.view = handle
			rules_json := effective_content_rules_json(cfg)
			rule_schemes := effective_content_rules_schemes(cfg)
			mut guard_state := GuardStatus{
				disable_preconnect_active: (harden_mask & 1) != 0
				disable_webrtc_active:     (harden_mask & 2) != 0
				content_rules_active:      false
			}
			if cfg.strict_guards {
				enforce_webview_strict_guards(cfg, guard_state, 'WKWebView') or {
					reg.mu.lock()
					reg.guards.delete(view_id)
					reg.mu.unlock()
					release_bridge_context(view_id)
					C.vulpi_darwin_destroy(handle)
					mark_window_closed(view_id)
					return err
				}
			} else {
				if cfg.disable_link_preconnect && !guard_state.disable_preconnect_active {
					eprintln('vulpi: warning: disable_link_preconnect requested but unsupported by WKWebView runtime')
				}
				if cfg.disable_webrtc && !guard_state.disable_webrtc_active {
					eprintln('vulpi: warning: disable_webrtc requested but unsupported by WKWebView runtime')
				}
			}
			if rules_json.trim_space() != '' {
				install_darwin_content_rules_wait(handle, view_id, cfg, rules_json,
					rule_schemes)
			}
			if !cfg.visible && cfg.show_fallback_timeout_ms > 0 {
				spawn darwin_show_fallback_wait(view_id, cfg.show_fallback_timeout_ms)
			}
			mut wv := DarwinWebView{
				handle:     handle
				cfg:        cfg
				bridge_ctx: bridge_ctx
				view_id:    view_id
				guards:     guard_state
			}
			if ready_cb := cfg.on_webview_ready {
				ready_cb(int(view_id), handle)
			}
			if cfg.url != '' {
				wv.navigate(cfg.url) or {
					wv.close()
					return err
				}
			}
			if devtools_allowed() && effective_debug_for_config(cfg) && devtools_env_requested() {
				C.vulpi_darwin_open_devtools_ex(handle, if cfg.allow_devtools_release {
					i32(1)
				} else {
					i32(0)
				})
			}
			return wv
		}
	}

	// attach_bridge supplies the IPC router and capability set used to
	// dispatch bridge messages from this view.
	pub fn (mut wv DarwinWebView) attach_bridge(mut router ipc.Router, perms capabilities.PermissionSet, window string, origin string) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.router = &router
		wv.bridge_ctx.perms = perms
		wv.bridge_ctx.window = window
		wv.bridge_ctx.origin = origin
		wv.bridge_ctx.enabled = true
		max_limit := router.max_registered_payload_bytes(wv.bridge_ctx.max_payload_bytes)
		if wv.handle != unsafe { nil } {
			unsafe {
				C.vulpi_darwin_set_max_payload_bytes(wv.handle, i32(max_limit))
			}
			cmd_limits := router.command_payload_limits()
			if cmd_limits.len > 0 {
				darwin_eval_script_raw(wv.handle, bridge_command_limits_script(cmd_limits))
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

	// attach_async_queue configures a bounded worker pool for non-blocking IPC.
	pub fn (mut wv DarwinWebView) attach_async_queue(mut queue ipc.DispatchQueue) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.dispatch_queue = &queue
	}

	// on_file_drop registers a native main-webview OS file drag-and-drop callback.
	pub fn (mut wv DarwinWebView) on_file_drop(cb FileDropCallback) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.file_drop_cb = cb
	}

	// on_darwin_script_message is the shim callback for script messages.
	//
	// Receives the real per-frame `origin` extracted from
	// `message.frameInfo.securityOrigin`, enforces payload limits and origin
	// verification, and dispatches through `dispatch_bridge_message`.
	fn on_darwin_script_message(user_data voidptr, c_text &char, text_len u64, c_origin &char, is_main_frame i32) voidptr {
		unsafe {
			if user_data == nil || c_text == nil || text_len > u64(max_int) {
				return nil
			}
			ctx := &BridgeContext(user_data)
			if ctx == nil || !ctx.enabled || ctx.view == nil {
				return nil
			}
			if is_main_frame == 0 {
				mut allow_sub := ctx.allow_subframe_origins.len > 0
				mut dreg := g_darwin_registry
				dreg.mu.lock()
				if g := dreg.guards[ctx.view_id] {
					if g.cfg.bridge_main_frame_only {
						allow_sub = false
					}
				}
				dreg.mu.unlock()
				if !allow_sub {
					return nil
				}
			}
			// json2 copies the decoded message fields before any worker can
			// receive them. Neither native string is retained by dispatch.
			raw := c_text.vstring_literal_with_len(int(text_len))
			sender_origin := if c_origin != nil {
				c_origin.vstring_literal()
			} else {
				''
			}
			outcome := dispatch_bridge_message(ctx, raw, sender_origin)
			if outcome.id == '' {
				return nil
			}
			text := if outcome.ok { outcome.result } else { outcome.error_msg }
			return C.vulpi_darwin_reply_string(outcome.ok, text.str, u64(text.len))
		}
	}

	// navigate loads `url` in the web view. Main thread only.
	pub fn (wv DarwinWebView) navigate(url string) ! {
		mut nav_schemes := merge_custom_schemes(wv.cfg)
		for s in wv.cfg.allowed_schemes {
			n := s.trim_space().to_lower()
			if n != '' && n !in nav_schemes {
				nav_schemes << n
			}
		}
		validate_url_with_schemes(url, nav_schemes)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: navigate called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_navigate(wv.handle, url.str)
		}
	}

	// load_html loads raw HTML with `vulpi://app/` base URL. Main thread only.
	pub fn (wv DarwinWebView) load_html(html string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: load_html called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_load_html(wv.handle, html.str)
		}
	}

	// eval evaluates `js` in the current page. Main thread only.
	pub fn (wv DarwinWebView) eval(js string) ! {
		if js.len == 0 {
			return InvalidConfigError{
				message: 'webview: eval requires a non-empty script'
			}
		}
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: eval called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_eval(wv.handle, js.str)
		}
	}

	// on_darwin_eval_ready forwards `vulpi_darwin_eval_result` to the EvalTask registry.
	fn on_darwin_eval_ready(eval_id u64, c_result &char, c_err &char) {
		unsafe {
			res := if c_result != nil { c_result.vstring().clone() } else { '' }
			err_msg := if c_err != nil { c_err.vstring().clone() } else { '' }
			complete_eval_task(eval_id, res, err_msg)
		}
	}

	// eval_result evaluates `js` and delivers the result or error to `cb`.
	pub fn (wv DarwinWebView) eval_result(js string, cb EvalCallback) ! {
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
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: eval_result called on a closed webview'
			}
		}
		eval_id := enqueue_eval_task(cb)
		unsafe {
			C.vulpi_darwin_eval_result(wv.handle, js.str,
				voidptr(on_darwin_eval_ready), eval_id)
		}
	}

	// emit pushes a native-to-JS event via `window.__vulpi__.emit`.
	// Note: unlike WebKitGTK's `webkit_web_view_evaluate_javascript`, macOS
	// `WKWebView.evaluateJavaScript:completionHandler:` does not grant or consume
	// transient user activation, so host evaluation preserves click activation.
	pub fn (wv DarwinWebView) emit(event string, payload_json string) ! {
		wv.eval(bridge_emit_script(event, payload_json))!
	}

	// set_title sets the NSWindow title. Main thread only.
	pub fn (wv DarwinWebView) set_title(title string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_title called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_title(wv.handle, title.str)
		}
	}

	// show displays the NSWindow. Main thread only.
	pub fn (wv DarwinWebView) show() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: show called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_show(wv.handle)
		}
	}

	// hide hides the NSWindow. Main thread only.
	pub fn (wv DarwinWebView) hide() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: hide called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_hide(wv.handle)
		}
	}

	// focus activates and focuses the NSWindow. Main thread only.
	pub fn (wv DarwinWebView) focus() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: focus called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_focus(wv.handle)
		}
	}

	// is_focused reports whether the NSWindow is the current key window.
	pub fn (wv DarwinWebView) is_focused() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_focused called on a closed webview'
			}
		}
		return unsafe { C.vulpi_darwin_is_focused(wv.handle) != 0 }
	}

	// set_size resizes the NSWindow content area in logical or physical pixels.
	pub fn (wv DarwinWebView) set_size(w int, h int, logical bool) ! {
		if w <= 0 || h <= 0 {
			return InvalidConfigError{
				message: 'webview: set_size requires positive dimensions, got ${w}x${h}'
			}
		}
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_size called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_size(wv.handle, w, h, if logical { 1 } else { 0 })
		}
	}

	// set_position positions the NSWindow in top-left logical or physical coordinates.
	pub fn (wv DarwinWebView) set_position(x int, y int, logical bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_position called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_position(wv.handle, x, y, if logical { 1 } else { 0 })
		}
	}

	// maximize zooms the NSWindow.
	pub fn (wv DarwinWebView) maximize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: maximize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_maximize(wv.handle)
		}
	}

	// unmaximize unzooms the NSWindow.
	pub fn (wv DarwinWebView) unmaximize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: unmaximize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_unmaximize(wv.handle)
		}
	}

	// minimize miniaturizes the NSWindow.
	pub fn (wv DarwinWebView) minimize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: minimize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_minimize(wv.handle)
		}
	}

	// unminimize restores a miniaturized NSWindow.
	pub fn (wv DarwinWebView) unminimize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: unminimize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_unminimize(wv.handle)
		}
	}

	// is_maximized reports whether the NSWindow is zoomed.
	pub fn (wv DarwinWebView) is_maximized() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_maximized called on a closed webview'
			}
		}
		return unsafe { C.vulpi_darwin_is_maximized(wv.handle) != 0 }
	}

	// is_minimized reports whether the NSWindow is miniaturized.
	pub fn (wv DarwinWebView) is_minimized() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_minimized called on a closed webview'
			}
		}
		return unsafe { C.vulpi_darwin_is_minimized(wv.handle) != 0 }
	}

	// is_fullscreen reports whether the NSWindow is in macOS fullscreen mode.
	pub fn (wv DarwinWebView) is_fullscreen() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_fullscreen called on a closed webview'
			}
		}
		return unsafe { C.vulpi_darwin_is_fullscreen(wv.handle) != 0 }
	}

	// set_fullscreen enters or exits macOS fullscreen mode.
	pub fn (wv DarwinWebView) set_fullscreen(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_fullscreen called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_fullscreen(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_decorations toggles NSWindow borderless vs titled chrome.
	pub fn (wv DarwinWebView) set_decorations(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_decorations called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_decorations(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_always_on_top pins or unpins the NSWindow above standard windows.
	pub fn (wv DarwinWebView) set_always_on_top(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_always_on_top called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_always_on_top(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_always_on_bottom pins or unpins the NSWindow below standard windows.
	pub fn (wv DarwinWebView) set_always_on_bottom(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_always_on_bottom called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_always_on_bottom(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_resizable toggles user resizability on the NSWindow.
	pub fn (wv DarwinWebView) set_resizable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_resizable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_resizable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_closable toggles whether the user may close the NSWindow.
	pub fn (wv DarwinWebView) set_closable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_closable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_closable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_minimizable toggles whether the NSWindow may be minimized.
	pub fn (wv DarwinWebView) set_minimizable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_minimizable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_minimizable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_maximizable toggles whether the NSWindow may be zoomed/maximized.
	pub fn (wv DarwinWebView) set_maximizable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_maximizable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_maximizable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_min_size sets minimum logical dimensions on the NSWindow (0 clears an axis).
	pub fn (wv DarwinWebView) set_min_size(w int, h int) ! {
		if w < 0 || h < 0 {
			return InvalidConfigError{
				message: 'webview: set_min_size requires non-negative dimensions, got ${w}x${h}'
			}
		}
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_min_size called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_min_size(wv.handle, i32(w), i32(h))
		}
	}

	// set_max_size sets maximum logical dimensions on the NSWindow (0 clears an axis).
	pub fn (wv DarwinWebView) set_max_size(w int, h int) ! {
		if w < 0 || h < 0 {
			return InvalidConfigError{
				message: 'webview: set_max_size requires non-negative dimensions, got ${w}x${h}'
			}
		}
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_max_size called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_max_size(wv.handle, i32(w), i32(h))
		}
	}

	// set_icon updates the macOS application icon from file path or RGBA pixels.
	pub fn (wv DarwinWebView) set_icon(icon WindowIcon) ! {
		icon.validate()!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_icon called on a closed webview'
			}
		}
		unsafe {
			if icon.rgba.len >= 4 {
				C.vulpi_darwin_set_app_icon_rgba(icon.rgba.data, i32(icon.width),
					i32(icon.height))
			} else {
				C.vulpi_darwin_set_app_icon_file(icon.path.trim_space().str)
			}
		}
	}

	// center centers the NSWindow on screen.
	pub fn (wv DarwinWebView) center() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: center called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_center(wv.handle)
		}
	}

	// inner_size returns the WKWebView viewport size in physical pixels.
	pub fn (wv DarwinWebView) inner_size() !WindowSize {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: inner_size called on a closed webview'
			}
		}
		mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
		mut sf := 1.0
		unsafe {
			C.vulpi_darwin_get_geometry(wv.handle, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
		}
		return WindowSize{
			width:  int(iw)
			height: int(ih)
		}
	}

	// content_size returns the WKWebView viewport size in physical pixels.
	pub fn (wv DarwinWebView) content_size() !WindowSize {
		return wv.inner_size()
	}

	// outer_size returns the NSWindow frame size in physical pixels.
	pub fn (wv DarwinWebView) outer_size() !WindowSize {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: outer_size called on a closed webview'
			}
		}
		mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
		mut sf := 1.0
		unsafe {
			C.vulpi_darwin_get_geometry(wv.handle, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
		}
		return WindowSize{
			width:  int(ow)
			height: int(oh)
		}
	}

	// outer_position returns the NSWindow top-left position in physical pixels.
	pub fn (wv DarwinWebView) outer_position() !WindowPosition {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: outer_position called on a closed webview'
			}
		}
		mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
		mut sf := 1.0
		unsafe {
			C.vulpi_darwin_get_geometry(wv.handle, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
		}
		return WindowPosition{
			x: int(ox)
			y: int(oy)
		}
	}

	// scale_factor returns the NSWindow backingScaleFactor.
	pub fn (wv DarwinWebView) scale_factor() !f64 {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: scale_factor called on a closed webview'
			}
		}
		return unsafe { C.vulpi_darwin_scale_factor(wv.handle) }
	}

	// available_monitors enumerates connected NSScreen displays.
	pub fn (wv DarwinWebView) available_monitors() ![]MonitorInfo {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: available_monitors called on a closed webview'
			}
		}
		count := int(unsafe { C.vulpi_darwin_monitor_count() })
		mut out := []MonitorInfo{cap: count}
		for i in 0 .. count {
			mut x, mut y, mut w, mut h := i32(0), i32(0), i32(0), i32(0)
			mut wx, mut wy, mut ww, mut wh := i32(0), i32(0), i32(0), i32(0)
			mut primary := i32(0)
			mut sf := 1.0
			mut buf := [128]u8{}
			ok := unsafe {
				C.vulpi_darwin_monitor_at_ex(i32(i), &x, &y, &w, &h, &wx, &wy, &ww, &wh,
					&sf, &primary, &char(&buf[0]), i32(128))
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

	// primary_monitor returns the primary NSScreen display.
	pub fn (wv DarwinWebView) primary_monitor() !MonitorInfo {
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

	// open_devtools enables and displays the WKWebView inspector.
	pub fn (wv DarwinWebView) open_devtools() ! {
		assert_main_thread()!
		if !devtools_allowed() {
			return devtools_disabled_error()
		}
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: open_devtools called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_open_devtools_ex(wv.handle, 0)
		}
	}

	// gdk_backend reports `'macos'` on Darwin.
	pub fn (wv DarwinWebView) gdk_backend() string {
		_ = wv
		return 'macos'
	}

	// native_window_handle returns the underlying `NSWindow*` pointer (borrowed).
	pub fn (wv DarwinWebView) native_window_handle() voidptr {
		if wv.closed || wv.handle == unsafe { nil } {
			return unsafe { nil }
		}
		return unsafe { C.vulpi_darwin_native_window(wv.handle) }
	}

	// native_webview_handle returns the underlying `WKWebView*` pointer (borrowed).
	pub fn (wv DarwinWebView) native_webview_handle() voidptr {
		if wv.closed || wv.handle == unsafe { nil } {
			return unsafe { nil }
		}
		return unsafe { C.vulpi_darwin_native_webview(wv.handle) }
	}

	// guard_status returns the live runtime hardening guard status for this view.
	pub fn (wv DarwinWebView) guard_status() GuardStatus {
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		mut rules_active := wv.guards.content_rules_active
		if g := reg.guards[wv.view_id] {
			rules_active = g.content_rules_active
		}
		reg.mu.unlock()
		return GuardStatus{
			disable_webrtc_active:     wv.guards.disable_webrtc_active
			disable_preconnect_active: wv.guards.disable_preconnect_active
			content_rules_active:      rules_active
		}
	}

	// is_visible reports whether the underlying Cocoa window is currently visible.
	pub fn (wv DarwinWebView) is_visible() bool {
		if wv.closed || wv.handle == unsafe { nil } {
			return false
		}
		return unsafe { C.vulpi_darwin_is_visible(wv.handle) != 0 }
	}

	// page_generation returns the monotonically increasing page load generation counter.
	pub fn (wv DarwinWebView) page_generation() u64 {
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		defer { reg.mu.unlock() }
		if g := reg.guards[wv.view_id] {
			return g.page_generation
		}
		return 1
	}

	// install_content_rules compiles and installs a WKContentRuleList on the webview.
	pub fn (wv DarwinWebView) install_content_rules(rules_json string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: install_content_rules called on a closed webview'
			}
		}
		parse_content_rules(rules_json)!
		install_darwin_content_rules_wait(wv.handle, wv.view_id, wv.cfg, rules_json,
			effective_content_rules_schemes(wv.cfg))
	}

	// capture_snapshot captures the live WKWebView viewport as encoded PNG or JPEG bytes.
	pub fn (wv DarwinWebView) capture_snapshot(opts SnapshotOptions) ![]u8 {
		clean := validate_snapshot_options(opts)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: capture_snapshot called on a closed webview'
			}
		}
		fmt_code := if clean.format == .jpeg { i32(1) } else { i32(0) }
		mut raw_ptr := unsafe { nil }
		mut raw_len := i32(0)
		ok := unsafe {
			C.vulpi_darwin_capture_snapshot(wv.handle, fmt_code, i32(clean.quality),
				i32(clean.width), i32(clean.height), &raw_ptr, &raw_len)
		}
		if ok == 0 || raw_ptr == unsafe { nil } || raw_len <= 0 {
			return BackendError{
				message: 'webview: WKWebView snapshot capture failed'
			}
		}
		mut out := []u8{len: int(raw_len)}
		unsafe {
			vmemcpy(out.data, raw_ptr, int(raw_len))
			C.vulpi_darwin_free_bytes(raw_ptr)
		}
		return out
	}

	// close destroys the shim handle, clears the BridgeContext registry
	// entry, and stops the run loop only on the last window. Idempotent.
	pub fn (mut wv DarwinWebView) close() {
		if wv.closed {
			return
		}
		wv.closed = true
		if wv.bridge_ctx != unsafe { nil } {
			wv.bridge_ctx.enabled = false
		}
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		reg.guards.delete(wv.view_id)
		reg.mu.unlock()
		default_protocol_registry().unregister_webview_schemes(wv.view_id)
		release_bridge_context(wv.view_id)
		store_menu_tree(u64(wv.handle), []MenuItem{})
		unsafe {
			if wv.handle != nil {
				C.vulpi_darwin_destroy(wv.handle)
			}
		}
		wv.handle = unsafe { nil }
		mark_window_closed(wv.view_id)
	}

	// run runs the NSApplication run loop. It blocks until the last window
	// closes (`exit_on_last_window_closed`) and must be called on the main thread.
	pub fn (wv &DarwinWebView) run() {
		if wv.closed || wv.handle == nil {
			return
		}
		unsafe {
			if C.vulpi_darwin_is_closed(wv.handle) != 0 {
				return
			}
			C.vulpi_darwin_run(wv.handle)
		}
	}

	// run_tray enters the native tray loop; the handle is closed on return.
	fn (mut wv DarwinWebView) run_tray(cfg TrayConfig) ! {
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: cannot run tray on a closed webview'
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
			C.vulpi_darwin_run_tray_ex(wv.handle, cfg.icon_name.str, png_ptr,
				i32(cfg.icon_png.len), cfg.tooltip.str, items_ptr, i32(c_items.len), close_flag,
				cb_fn, cb_ctx)
		}
		cb_box.clear()
		if result == 0 {
			return BackendError{
				message: 'webview: could not create native tray icon'
			}
		}
		wv.close()
	}

	// darwin_engine_version returns the macOS version, which determines the
	// WKWebView (WebKit) patch level.
	fn darwin_engine_version() ?EngineVersion {
		mut major := i32(0)
		mut minor := i32(0)
		mut patch := i32(0)
		unsafe { C.vulpi_darwin_os_version(&major, &minor, &patch) }
		if major == 0 {
			return none
		}
		return EngineVersion{
			engine: 'wkwebview'
			major:  int(major)
			minor:  int(minor)
			micro:  int(patch)
			raw:    '${major}.${minor}.${patch}'
		}
	}

	// --- Wave 4 Track 1: macOS WindowPolishHost implementation ---

	// start_dragging initiates a native window move drag.
	pub fn (wv DarwinWebView) start_dragging() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: start_dragging called on a closed webview'
			}
		}
		if unsafe { C.vulpi_darwin_start_dragging(wv.handle) } == 0 {
			return BackendError{
				message: 'webview: start_dragging requires an active mouse event on macOS'
			}
		}
	}

	// start_resize_dragging initiates a native window resize drag.
	pub fn (wv DarwinWebView) start_resize_dragging(dir ResizeDirection) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: start_resize_dragging called on a closed webview'
			}
		}
		if unsafe { C.vulpi_darwin_start_resize_dragging(wv.handle, i32(int(dir))) } == 0 {
			return BackendError{
				message: 'webview: failed to start resize drag on macOS'
			}
		}
	}

	// set_title_bar_style updates the native title bar style where supported.
	pub fn (wv DarwinWebView) set_title_bar_style(style TitleBarStyle) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_title_bar_style called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_title_bar_style(wv.handle, i32(int(style)))
		}
	}

	// set_hidden_title toggles hidden title text where supported.
	pub fn (wv DarwinWebView) set_hidden_title(hidden bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_hidden_title called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_hidden_title(wv.handle, if hidden { i32(1) } else { i32(0) })
		}
	}

	// set_traffic_light_position repositions macOS window control buttons.
	pub fn (wv DarwinWebView) set_traffic_light_position(x f64, y f64) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_traffic_light_position called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_traffic_light_position(wv.handle, x, y)
		}
	}

	// theme returns the resolved window color scheme (light or dark).
	pub fn (wv DarwinWebView) theme() !WindowTheme {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: theme called on a closed webview'
			}
		}
		code := unsafe { C.vulpi_darwin_get_theme(wv.handle) }
		return if code == 2 { WindowTheme.dark } else { WindowTheme.light }
	}

	// set_theme forces light/dark theme or reverts to system appearance.
	pub fn (wv DarwinWebView) set_theme(t WindowTheme) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_theme called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_theme(wv.handle, i32(int(t)))
		}
	}

	// set_progress_bar updates the taskbar or dock progress indicator.
	pub fn (wv DarwinWebView) set_progress_bar(state ProgressBarState) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_progress_bar called on a closed webview'
			}
		}
		rc := unsafe {
			C.vulpi_darwin_set_progress_bar(wv.handle, i32(int(state.status)), i32(state.progress))
		}
		if rc == -1 {
			return UnsupportedError{
				message: 'webview: macOS NSDockTile does not support paused or error progress bar states'
			}
		}
		if rc == 0 {
			return BackendError{
				message: 'webview: failed to update macOS dock progress bar'
			}
		}
	}

	// set_badge_count sets or clears the numeric taskbar/dock badge.
	pub fn (wv DarwinWebView) set_badge_count(count ?int) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_badge_count called on a closed webview'
			}
		}
		label := if c := count { '${c}' } else { '' }
		unsafe {
			C.vulpi_darwin_set_badge_label(wv.handle, label.str)
		}
	}

	// set_badge_label sets or clears the text dock badge label.
	pub fn (wv DarwinWebView) set_badge_label(label ?string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_badge_label called on a closed webview'
			}
		}
		val := label or { '' }
		unsafe {
			C.vulpi_darwin_set_badge_label(wv.handle, val.str)
		}
	}

	// set_overlay_icon sets or clears the Windows taskbar overlay icon.
	pub fn (wv DarwinWebView) set_overlay_icon(icon ?WindowIcon) ! {
		_ = icon
		return UnsupportedError{
			message: 'webview: set_overlay_icon is Windows-only'
		}
	}

	// request_user_attention requests or cancels OS user attention.
	pub fn (wv DarwinWebView) request_user_attention(kind AttentionType) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: request_user_attention called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_request_user_attention(wv.handle, i32(int(kind)))
		}
	}

	// set_skip_taskbar hides or shows the window in the OS taskbar.
	pub fn (wv DarwinWebView) set_skip_taskbar(skip bool) ! {
		_ = skip
		return UnsupportedError{
			message: 'webview: set_skip_taskbar is unsupported on macOS (dock visibility is app-wide)'
		}
	}

	// set_effects applies or clears native window backdrop/vibrancy effects.
	pub fn (wv DarwinWebView) set_effects(cfg WindowEffectsConfig) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_effects called on a closed webview'
			}
		}
		st_code := match cfg.state.trim_space().to_lower() {
			'active' { i32(1) }
			'inactive' { i32(2) }
			else { i32(0) }
		}
		rc := unsafe {
			C.vulpi_darwin_set_effects(wv.handle, i32(int(cfg.effect)), cfg.radius, st_code)
		}
		if rc == -1 {
			return UnsupportedError{
				message: 'webview: requested window effect is unsupported on macOS'
			}
		}
		if rc == 0 {
			return BackendError{
				message: 'webview: failed to apply macOS vibrancy effect'
			}
		}
	}

	// set_content_protected toggles screen-capture exclusion on the window.
	pub fn (wv DarwinWebView) set_content_protected(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_content_protected called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_content_protected(wv.handle, if enabled { i32(1) } else { i32(0) })
		}
	}

	// set_background_color updates the native window and webview background color.
	pub fn (wv DarwinWebView) set_background_color(color RgbaColor) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_background_color called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_background_color(wv.handle, i32(color.r), i32(color.g),
				i32(color.b), i32(color.a))
		}
	}

	// set_cursor_icon sets the window cursor icon.
	pub fn (wv DarwinWebView) set_cursor_icon(icon string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_icon called on a closed webview'
			}
		}
		norm := normalize_cursor_icon(icon)!
		unsafe {
			C.vulpi_darwin_set_cursor_icon(wv.handle, norm.str)
		}
	}

	// set_cursor_visible hides or shows the cursor over the window.
	pub fn (wv DarwinWebView) set_cursor_visible(visible bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_visible called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_cursor_visible(wv.handle, if visible { i32(1) } else { i32(0) })
		}
	}

	// set_cursor_position warps the cursor relative to the window.
	pub fn (wv DarwinWebView) set_cursor_position(x f64, y f64, logical bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_position called on a closed webview'
			}
		}
		if unsafe {
			C.vulpi_darwin_set_cursor_position(wv.handle, x, y, if logical {
				i32(1)
			} else {
				i32(0)
			})
		} == 0 {
			return BackendError{
				message: 'webview: failed to warp cursor position on macOS'
			}
		}
	}

	// set_cursor_grab confines or releases the cursor within the window.
	pub fn (wv DarwinWebView) set_cursor_grab(grab bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_grab called on a closed webview'
			}
		}
		if unsafe { C.vulpi_darwin_set_cursor_grab(wv.handle, if grab { i32(1) } else { i32(0) }) } == 0 {
			return BackendError{
				message: 'webview: failed to update cursor grab on macOS'
			}
		}
	}

	// set_ignore_cursor_events toggles click-through pointer passthrough.
	pub fn (wv DarwinWebView) set_ignore_cursor_events(ignore bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_ignore_cursor_events called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_ignore_cursor_events(wv.handle, if ignore { i32(1) } else { i32(0) })
		}
	}

	// set_visible_on_all_workspaces pins or unpins the window across workspaces.
	pub fn (wv DarwinWebView) set_visible_on_all_workspaces(visible bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_visible_on_all_workspaces called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_visible_on_all_workspaces(wv.handle, if visible {
				i32(1)
			} else {
				i32(0)
			})
		}
	}

	// set_shadow toggles the native OS window drop shadow.
	pub fn (wv DarwinWebView) set_shadow(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_shadow called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_shadow(wv.handle, if enabled { i32(1) } else { i32(0) })
		}
	}

	// set_simple_fullscreen toggles macOS borderless simple fullscreen.
	pub fn (wv DarwinWebView) set_simple_fullscreen(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_simple_fullscreen called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_darwin_set_simple_fullscreen(wv.handle, if enabled { i32(1) } else { i32(0) })
		}
	}

	// --- Wave 5 Track 1 (#266-#269): macOS WKWebView Implementations ---

	fn on_darwin_cookies_cb(op_id u64, json_c &char, err_c &char) {
		cb := take_cookies_cb(op_id) or { return }
		err_msg := if err_c != unsafe { nil } { unsafe { err_c.vstring().clone() } } else { '' }
		raw_json := if json_c != unsafe { nil } {
			unsafe { json_c.vstring().clone() }
		} else {
			'[]'
		}
		if err_msg != '' {
			cb([]WebviewCookie{}, err_msg)
			return
		}
		cb(decode_cookies_json(raw_json), '')
	}

	fn on_darwin_void_cb(op_id u64, err_c &char) {
		cb := take_void_cb(op_id) or { return }
		err_msg := if err_c != unsafe { nil } { unsafe { err_c.vstring().clone() } } else { '' }
		cb(err_msg)
	}

	fn on_darwin_download_decide(user_data voidptr, dl_id_c &char, url_c &char,
		suggested_c &char, source_uri_c &char, dest_buf &char, dest_cap i32) i32 {
		if user_data == unsafe { nil } {
			return 0
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return 0
		}
		cfg := g.cfg
		reg.mu.unlock()
		dl_id := if dl_id_c != unsafe { nil } {
			unsafe { dl_id_c.vstring().clone() }
		} else {
			next_download_id()
		}
		url := if url_c != unsafe { nil } { unsafe { url_c.vstring().clone() } } else { '' }
		raw_sugg := if suggested_c != unsafe { nil } {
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
		sugg := sanitize_download_filename(raw_sugg)
		dec := evaluate_download_request(DownloadRequest{
			id:                 dl_id
			url:                url
			suggested_filename: sugg
			source_origin:      src_origin
			is_trusted_origin:  is_trusted_download_origin(src_origin, cfg)
		}, cfg)
		if ev_cb := cfg.on_download_event {
			ev_cb(DownloadEvent{
				id:                 dl_id
				kind:               .requested
				url:                url
				suggested_filename: sugg
				destination:        dec.destination
			})
		}
		if !dec.allow || dec.destination == '' || dest_buf == unsafe { nil } || dest_cap <= 1 {
			return 0
		}
		max_copy := int(dest_cap) - 1
		copy_len := if dec.destination.len < max_copy { dec.destination.len } else { max_copy }
		unsafe {
			vmemcpy(dest_buf, dec.destination.str, copy_len)
			dest_buf[copy_len] = 0
		}
		return 1
	}

	fn on_darwin_download_progress(user_data voidptr, dl_id_c &char, url_c &char,
		dest_c &char, received u64, total u64) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		ev_cb_opt := g.cfg.on_download_event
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

	fn on_darwin_download_finished(user_data voidptr, dl_id_c &char, url_c &char,
		dest_c &char, success i32, err_c &char) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		ev_cb_opt := g.cfg.on_download_event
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

	// set_zoom sets the WKWebView page zoom scale factor.
	pub fn (wv DarwinWebView) set_zoom(factor f64) ! {
		validated := validate_zoom_factor(factor)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_zoom called on a closed webview'
			}
		}
		unsafe { C.vulpi_darwin_set_zoom(wv.handle, validated) }
	}

	// zoom returns the current WKWebView page zoom scale factor.
	pub fn (wv DarwinWebView) zoom() !f64 {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: zoom called on a closed webview'
			}
		}
		return unsafe { C.vulpi_darwin_get_zoom(wv.handle) }
	}

	// set_zoom_hotkeys_enabled toggles Cmd +/-/0 zoom shortcuts on macOS.
	pub fn (wv DarwinWebView) set_zoom_hotkeys_enabled(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_zoom_hotkeys_enabled called on a closed webview'
			}
		}
		unsafe { C.vulpi_darwin_set_zoom_hotkeys(wv.handle, if enabled { i32(1) } else { i32(0) }) }
	}

	// set_user_agent updates `WKWebView.customUserAgent`.
	pub fn (wv DarwinWebView) set_user_agent(user_agent string) ! {
		validated := validate_user_agent(user_agent)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_user_agent called on a closed webview'
			}
		}
		unsafe { C.vulpi_darwin_set_user_agent(wv.handle, validated.str) }
	}

	// add_initialization_script registers a WKUserScript strictly after the bridge.
	pub fn (wv DarwinWebView) add_initialization_script(script InitScript) ! {
		validate_init_script(script)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: add_initialization_script called on a closed webview'
			}
		}
		wrapped := wrap_init_script_for_frame(script, true)
		unsafe {
			C.vulpi_darwin_add_init_script(wv.handle, wrapped.str, if script.for_all_frames {
				i32(1)
			} else {
				i32(0)
			})
		}
	}

	// cookies_async retrieves all cookies in `WKHTTPCookieStore`.
	pub fn (wv DarwinWebView) cookies_async(cb CookiesCallback) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: cookies_async called on a closed webview'
			}
		}
		op_id := register_cookies_cb(cb)
		if unsafe { C.vulpi_darwin_cookies_get_all(wv.handle, op_id, voidptr(on_darwin_cookies_cb)) } == 0 {
			_ = take_cookies_cb(op_id)
			return BackendError{
				message: 'webview: WKHTTPCookieStore unavailable'
			}
		}
	}

	// cookies_for_url_async retrieves cookies matching `url` from `WKHTTPCookieStore`.
	pub fn (wv DarwinWebView) cookies_for_url_async(url string, cb CookiesCallback) ! {
		target := url
		wv.cookies_async(fn [target, cb] (all []WebviewCookie, err_msg string) {
			if err_msg != '' {
				cb([]WebviewCookie{}, err_msg)
				return
			}
			mut matched := []WebviewCookie{}
			for c in all {
				if cookie_matches_url(c, target) {
					matched << c
				}
			}
			cb(matched, '')
		})!
	}

	// set_cookie_async adds or updates `cookie` in `WKHTTPCookieStore`.
	pub fn (wv DarwinWebView) set_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) ! {
		validate_webview_cookie(cookie)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cookie_async called on a closed webview'
			}
		}
		op_id := register_void_cb(cb)
		ss := normalize_cookie_same_site(cookie.same_site)
		c_path := if cookie.path.trim_space() != '' { cookie.path.trim_space() } else { '/' }
		if unsafe {
			C.vulpi_darwin_cookie_set(wv.handle, cookie.name.str, cookie.value.str,
				cookie.domain.str, c_path.str, if cookie.http_only { i32(1) } else { i32(0) },
				if cookie.secure { i32(1) } else { i32(0) }, ss.str, cookie.expires, op_id,
				voidptr(on_darwin_void_cb))
		} == 0 {
			_ = take_void_cb(op_id)
			return BackendError{
				message: 'webview: failed to set cookie on WKHTTPCookieStore'
			}
		}
	}

	// delete_cookie_async deletes `cookie` from `WKHTTPCookieStore`.
	pub fn (wv DarwinWebView) delete_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) ! {
		validate_webview_cookie(cookie)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: delete_cookie_async called on a closed webview'
			}
		}
		op_id := register_void_cb(cb)
		ss := normalize_cookie_same_site(cookie.same_site)
		c_path := if cookie.path.trim_space() != '' { cookie.path.trim_space() } else { '/' }
		if unsafe {
			C.vulpi_darwin_cookie_delete(wv.handle, cookie.name.str, cookie.value.str,
				cookie.domain.str, c_path.str, if cookie.http_only { i32(1) } else { i32(0) },
				if cookie.secure { i32(1) } else { i32(0) }, ss.str, cookie.expires, op_id,
				voidptr(on_darwin_void_cb))
		} == 0 {
			_ = take_void_cb(op_id)
			return BackendError{
				message: 'webview: failed to delete cookie on WKHTTPCookieStore'
			}
		}
	}

	// clear_all_browsing_data_async removes cookies, cache, localStorage, and IndexedDB.
	pub fn (wv DarwinWebView) clear_all_browsing_data_async(cb VoidAsyncCallback) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: clear_all_browsing_data_async called on a closed webview'
			}
		}
		op_id := register_void_cb(cb)
		if unsafe {
			C.vulpi_darwin_clear_browsing_data(wv.handle, op_id, voidptr(on_darwin_void_cb))
		} == 0 {
			_ = take_void_cb(op_id)
			return BackendError{
				message: 'webview: WKWebsiteDataStore unavailable'
			}
		}
	}

	fn darwin_child_eval_raw(child_ptr voidptr, script string) {
		if child_ptr == unsafe { nil } || script == '' {
			return
		}
		unsafe { C.vulpi_darwin_child_eval(child_ptr, script.str) }
	}

	// DarwinChildWebView is a positioned WKWebView subview embedded inside a
	// host `NSWindow` with its own bridge and capability set (#269).
	@[heap]
	pub struct DarwinChildWebView {
	mut:
		parent_view_id  u64
		child_handle    voidptr
		bridge_ctx      &BridgeContext = unsafe { nil }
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
	pub fn (c DarwinChildWebView) id() u64 {
		return c.child_id
	}

	// label returns the child webview label.
	pub fn (c DarwinChildWebView) label() string {
		return c.lbl
	}

	// navigate loads `url` in this child webview.
	pub fn (c DarwinChildWebView) navigate(url string) ! {
		validate_url_with_schemes(url, c.cfg.custom_schemes)!
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe { C.vulpi_darwin_child_navigate(c.child_handle, url.str) }
	}

	// eval evaluates `js` in this child webview.
	pub fn (c DarwinChildWebView) eval(js string) ! {
		if js.trim_space() == '' {
			return InvalidConfigError{
				message: 'webview: eval script must not be empty'
			}
		}
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe { C.vulpi_darwin_child_eval(c.child_handle, js.str) }
	}

	// set_bounds updates this child webview's logical bounds inside the host window.
	pub fn (mut c DarwinChildWebView) set_bounds(bounds WebviewBounds) ! {
		validate_webview_bounds(bounds)!
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		c.cur_bounds = bounds
		c.initial_bounds = bounds
		unsafe {
			C.vulpi_darwin_child_set_bounds(c.child_handle, bounds.x, bounds.y, bounds.width,
				bounds.height)
		}
	}

	// bounds returns this child webview's current bounds.
	pub fn (c DarwinChildWebView) bounds() WebviewBounds {
		return c.cur_bounds
	}

	// set_auto_resize updates how this child webview adapts on host window resize.
	pub fn (mut c DarwinChildWebView) set_auto_resize(auto_resize AutoResizeConfig) ! {
		c.auto_resize_cfg = auto_resize
	}

	// focus moves keyboard focus to this child webview.
	pub fn (c DarwinChildWebView) focus() ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe { C.vulpi_darwin_child_focus(c.child_handle) }
	}

	// is_focused reports whether this child webview currently holds focus.
	pub fn (c DarwinChildWebView) is_focused() bool {
		if c.closed || c.child_handle == unsafe { nil } {
			return false
		}
		return unsafe { C.vulpi_darwin_child_is_focused(c.child_handle) != 0 }
	}

	// set_visible shows or hides this child webview.
	pub fn (mut c DarwinChildWebView) set_visible(visible bool) ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		c.vis = visible
		unsafe {
			C.vulpi_darwin_child_set_visible(c.child_handle, if visible { i32(1) } else { i32(0) })
		}
	}

	// is_visible reports whether this child webview is visible.
	pub fn (c DarwinChildWebView) is_visible() bool {
		return !c.closed && c.vis
	}

	// set_zoom updates this child webview's zoom scale factor.
	pub fn (c DarwinChildWebView) set_zoom(factor f64) ! {
		validated := validate_zoom_factor(factor)!
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe { C.vulpi_darwin_child_set_zoom(c.child_handle, validated) }
	}

	// zoom returns this child webview's zoom scale factor.
	pub fn (c DarwinChildWebView) zoom() !f64 {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		return unsafe { C.vulpi_darwin_child_get_zoom(c.child_handle) }
	}

	// set_background_color updates this child webview's background color.
	pub fn (c DarwinChildWebView) set_background_color(color RgbaColor) ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe {
			C.vulpi_darwin_child_set_background_color(c.child_handle, i32(color.r), i32(color.g),
				i32(color.b), i32(color.a))
		}
	}

	// emit dispatches an event to JS listeners inside this child webview.
	pub fn (c DarwinChildWebView) emit(event string, payload_json string) ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		darwin_child_eval_raw(c.child_handle, bridge_emit_script(event, payload_json))
	}

	// close destroys only this child webview, leaving the host window and siblings running.
	pub fn (mut c DarwinChildWebView) close() ! {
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
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		if mut g := reg.guards[c.parent_view_id] {
			g.children.delete(c.lbl)
		}
		reg.mu.unlock()
		if c.child_handle != unsafe { nil } {
			unsafe { C.vulpi_darwin_child_destroy(c.child_handle) }
			c.child_handle = unsafe { nil }
		}
	}

	fn darwin_resize_children_for_window(parent_view_id u64, width int, height int) {
		if width <= 0 || height <= 0 {
			return
		}
		new_win := WindowSize{
			width:  width
			height: height
		}
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		mut g := reg.guards[parent_view_id] or {
			reg.mu.unlock()
			return
		}
		g.win_size = new_win
		mut kids := []&DarwinChildWebView{cap: g.children.len}
		for _, k in g.children {
			kids << k
		}
		reg.mu.unlock()
		for mut k in kids {
			if k.closed || k.child_handle == unsafe { nil } {
				continue
			}
			nb := compute_resized_bounds(k.initial_bounds, k.initial_win, new_win, k.auto_resize_cfg)
			k.cur_bounds = nb
			unsafe {
				C.vulpi_darwin_child_set_bounds(k.child_handle, nb.x, nb.y, nb.width, nb.height)
			}
		}
	}

	// add_child_webview embeds a positioned child WKWebView inside this host window (#269).
	pub fn (mut wv DarwinWebView) add_child_webview(cfg ChildWebviewConfig, mut router ipc.Router, origin string) !ChildWebview {
		validate_child_webview_config(cfg)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: add_child_webview called on a closed host window'
			}
		}
		lbl := cfg.label.trim_space()
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[wv.view_id] or {
			reg.mu.unlock()
			return BackendError{
				message: 'webview: host window state not found'
			}
		}
		if lbl in g.children {
			reg.mu.unlock()
			return InvalidConfigError{
				message: 'webview: duplicate child webview label "${lbl}"'
			}
		}
		win_sz := if g.win_size.width > 0 && g.win_size.height > 0 {
			g.win_size
		} else {
			WindowSize{
				width:  wv.cfg.width
				height: wv.cfg.height
			}
		}
		reg.mu.unlock()

		child_wv_cfg := Config{
			title:             lbl
			url:               cfg.url
			debug:             cfg.debug
			max_payload_bytes: cfg.max_payload_bytes
			custom_schemes:    cfg.custom_schemes
			incognito:         cfg.incognito
			data_directory:    cfg.data_directory
		}
		token := generate_bridge_frame_token() or {
			return BackendError{
				message: err.msg()
			}
		}
		child_id := register_window(false)
		limit := if cfg.max_payload_bytes > 0 {
			cfg.max_payload_bytes
		} else {
			ipc.default_max_message_bytes
		}
		mut bctx := &BridgeContext{
			router:              &router
			perms:               cfg.permissions
			window:              lbl
			origin:              origin
			enabled:             true
			view_id:             child_id
			max_payload_bytes:   limit
			eval_script_fn:      darwin_child_eval_raw
			frame_token:         token
			require_frame_token: true
		}
		retain_bridge_context(child_id, bctx)
		src := 'window.__vulpi_frame_token__=' + js_string_literal(token) + ';\n' +
			bridge_script_for_config(child_wv_cfg)
		schemes_csv := merge_custom_schemes(child_wv_cfg).join(',')
		eff_dir := effective_data_directory(child_wv_cfg)
		ch := unsafe {
			C.vulpi_darwin_child_create(wv.handle, cfg.bounds.x, cfg.bounds.y, cfg.bounds.width,
				cfg.bounds.height, if cfg.visible { i32(1) } else { i32(0) }, if cfg.focused {
					i32(1)
				} else {
					i32(0)
				}, if cfg.transparent { i32(1) } else { i32(0) }, if cfg.background_color.set {
					i32(1)
				} else {
					i32(0)
				}, i32(cfg.background_color.r), i32(cfg.background_color.g),
				i32(cfg.background_color.b), i32(cfg.background_color.a), if cfg.incognito {
					i32(1)
				} else {
					i32(0)
				}, eff_dir.str, cfg.data_store_identifier.trim_space().str,
				cfg.proxy_url.trim_space().str, cfg.user_agent.trim_space().str, cfg.zoom,
				if cfg.zoom_hotkeys_enabled { i32(1) } else { i32(0) }, src.str,
				bridge_handler_name.str, schemes_csv.str, if cfg.debug { i32(1) } else { i32(0) },
				i32(limit), voidptr(on_darwin_script_message), voidptr(on_darwin_scheme_request),
				voidptr(bctx))
		}
		if ch == unsafe { nil } {
			release_bridge_context(child_id)
			_ = mark_window_closed(child_id)
			return BackendError{
				message: 'webview: failed to create child WKWebView'
			}
		}
		bctx.view = ch
		for s in cfg.initialization_scripts {
			wrapped := wrap_init_script_for_frame(s, true)
			unsafe {
				C.vulpi_darwin_child_add_init_script(ch, wrapped.str, if s.for_all_frames {
					i32(1)
				} else {
					i32(0)
				})
			}
		}
		child := &DarwinChildWebView{
			parent_view_id:  wv.view_id
			child_handle:    ch
			bridge_ctx:      bctx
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
		if mut host_g := reg.guards[wv.view_id] {
			host_g.children[lbl] = child
		}
		reg.mu.unlock()
		if cfg.url != '' {
			unsafe { C.vulpi_darwin_child_navigate(ch, cfg.url.str) }
		}
		return ChildWebview(child)
	}

	// child_webviews returns all open child webviews attached to this host window.
	pub fn (mut wv DarwinWebView) child_webviews() []ChildWebview {
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		defer { reg.mu.unlock() }
		g := reg.guards[wv.view_id] or { return []ChildWebview{} }
		mut out := []ChildWebview{cap: g.children.len}
		for _, k in g.children {
			if !k.closed {
				out << ChildWebview(k)
			}
		}
		return out
	}

	// remove_child_webview closes and detaches the named child webview.
	pub fn (mut wv DarwinWebView) remove_child_webview(label string) ! {
		lbl := label.trim_space()
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[wv.view_id] or {
			reg.mu.unlock()
			return error('webview: unknown child webview "${lbl}"')
		}
		mut child := g.children[lbl] or {
			reg.mu.unlock()
			return error('webview: unknown child webview "${lbl}"')
		}
		reg.mu.unlock()
		child.close()!
	}

	// focus_child_webview moves focus to `label` (or back to primary view when empty).
	pub fn (mut wv DarwinWebView) focus_child_webview(label string) ! {
		assert_main_thread()!
		lbl := label.trim_space()
		if lbl == '' {
			unsafe { C.vulpi_darwin_focus_primary_webview(wv.handle) }
			return
		}
		mut reg := unsafe { g_darwin_registry }
		reg.mu.lock()
		g := reg.guards[wv.view_id] or {
			reg.mu.unlock()
			return error('webview: unknown child webview "${lbl}"')
		}
		child := g.children[lbl] or {
			reg.mu.unlock()
			return error('webview: unknown child webview "${lbl}"')
		}
		reg.mu.unlock()
		child.focus()!
	}
}
