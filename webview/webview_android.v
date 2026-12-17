// Android backend for vulpi.webview using android.webkit.WebView via JNI.
//
// Security:
//   - Java exposes a single `@JavascriptInterface` method (`vulpiAndroid.postMessage`).
//   - Per-view `frame_token` sealing rejects unsealed subframe spoofing.
//   - `onPageStarted` tracks top-level origin on the UI thread without blocking
//     on `webView.getUrl()`, and `shouldOverrideUrlLoading` delegates to
//     `check_navigation_frame`.
module webview

import sync
import vulpi.capabilities
import vulpi.ipc

$if android {
	@[heap]
	struct AndroidNavGuard {
		cfg Config
	}

	@[heap]
	struct AndroidGuardRegistry {
	mut:
		mu     &sync.Mutex = sync.new_mutex()
		guards map[u64]&AndroidNavGuard
	}

	const g_android_registry = &AndroidGuardRegistry{
		mu: sync.new_mutex()
	}

	// AndroidWebView is the Android WebView backend (`android.webkit.WebView`).
	// Its native handle is owned by the JNI shim and released by `close`; do not
	// copy this struct after creation.
	pub struct AndroidWebView {
	mut:
		// handle is the opaque JNI handle pointer.
		handle voidptr
		// cfg is the validated configuration used at creation.
		cfg Config
		// bridge_ctx is the heap bridge state kept as callback ctx.
		bridge_ctx &BridgeContext
		// view_id is the WindowManager / BridgeContext registry id.
		view_id u64
		// closed records whether `close` has released the handle.
		closed bool
	}

	fn android_eval_script_raw(handle voidptr, script string) {
		if handle == unsafe { nil } || script == '' {
			return
		}
		unsafe {
			C.vulpi_android_eval(handle, script.str)
		}
	}

	// on_android_main_dispatch invokes a queued `dispatch_main` task on the Android UI thread.
	fn on_android_main_dispatch(data voidptr) {
		task_id := u64(data)
		run_dispatched_task(task_id)
	}

	fn on_android_lifecycle(_ctx voidptr, event_code int) {
		dispatch_mobile_lifecycle_code(event_code)
	}

	fn on_android_deep_link(_ctx voidptr, c_url &char) {
		unsafe {
			if c_url == nil {
				return
			}
			dispatch_mobile_deep_link(c_url.vstring().clone())
		}
	}

	fn apply_android_status_bar(handle voidptr, cfg StatusBarConfig) {
		if handle == unsafe { nil } {
			return
		}
		mut bg := u32(0)
		mut has_bg := 0
		if cfg.background.trim_space() != '' {
			if parsed := parse_hex_color_argb(cfg.background) {
				bg = parsed
				has_bg = 1
			}
		}
		unsafe {
			C.vulpi_android_set_status_bar(handle, status_bar_style_code(cfg.style),
				bg, has_bg, if cfg.overlay { 1 } else { 0 }, if cfg.visible { 1 } else { 0 })
		}
	}

	fn on_android_bridge_message(user_data voidptr, c_raw &char, raw_len u64, c_origin &char, is_main_frame int) {
		unsafe {
			if user_data == nil || c_raw == nil || raw_len > u64(max_int) {
				return
			}
			ctx := &BridgeContext(user_data)
			if ctx == nil || !ctx.enabled || ctx.native_closed || ctx.view == nil {
				return
			}
			raw := c_raw.vstring_literal_with_len(int(raw_len)).clone()
			native_origin := if c_origin != nil { c_origin.vstring().clone() } else { '' }
			inner_raw, verified_origin := unwrap_android_bridge_message(raw, ctx.frame_token,
				native_origin, is_main_frame != 0, ctx.allow_subframe_origins) or { return }
			outcome := dispatch_bridge_message(ctx, inner_raw, verified_origin)
			if outcome.id == '' {
				return
			}
			resp_script := bridge_response_script(outcome)
			if resp_script != '' {
				android_eval_script_raw(ctx.view, resp_script)
			}
		}
	}

	fn on_android_scheme_request(_ctx voidptr, resp_ctx voidptr, c_uri &char, c_method &char, c_range &char) {
		unsafe {
			if resp_ctx == nil || c_uri == nil {
				return
			}
			raw_uri := c_uri.vstring().clone()
			method := if c_method != nil { c_method.vstring().clone() } else { 'GET' }
			range_hdr := if c_range != nil { c_range.vstring().clone() } else { '' }
			mut req_headers := map[string]string{}
			if range_hdr != '' {
				req_headers['Range'] = range_hdr
			}
			webview_id := if _ctx != nil { (&BridgeContext(_ctx)).view_id } else { u64(0) }
			resp := resolve_native_protocol_request(ProtocolRequest{
				uri:        raw_uri
				method:     method
				headers:    req_headers
				range:      range_hdr
				webview_id: webview_id
			}) or {
				err_bytes := err.msg().bytes()
				hdrs := 'X-Content-Type-Options: nosniff\r\nCache-Control: no-store'
				ptr := if err_bytes.len > 0 { voidptr(err_bytes.data) } else { nil }
				C.vulpi_android_scheme_reply(resp_ctx, 400, c'Bad Request', c'text/plain; charset=utf-8',
					hdrs.str, ptr, err_bytes.len)
				return
			}
			mut body := resp.body
			if resp.file_path != '' && method.to_upper() != 'HEAD' {
				end_off := if resp.is_partial || resp.range_end >= resp.range_start {
					resp.range_end
				} else if resp.total_size > 0 {
					resp.total_size - 1
				} else {
					u64(0)
				}
				if resp.total_size > 0 || resp.is_partial {
					body = read_protocol_file_slice(resp.file_path, resp.range_start,
						end_off) or { []u8{} }
				}
			}
			headers_block := format_http_headers_block(resp.headers)
			body_ptr := if body.len > 0 { voidptr(body.data) } else { nil }
			C.vulpi_android_scheme_reply(resp_ctx, resp.status, resp.reason.str,
				resp.mime_type.str, headers_block.str, body_ptr, body.len)
		}
	}

	fn on_android_nav_policy(user_data voidptr, c_url &char, is_main_frame int) int {
		unsafe {
			if user_data == nil || c_url == nil {
				return 0
			}
			ctx := &BridgeContext(user_data)
			target := c_url.vstring().clone()
			mut reg := g_android_registry
			reg.mu.lock()
			guard := reg.guards[ctx.view_id] or {
				reg.mu.unlock()
				return 0
			}
			reg.mu.unlock()
			if !guard.cfg.allow_remote_navigation && guard.cfg.allow_subframe_origins.len == 0
				&& is_main_frame == 0 {
				return 0
			}
			return if check_navigation_frame(target, guard.cfg, is_main_frame != 0) {
				1
			} else {
				0
			}
		}
	}

	// create_backend creates an AndroidWebView or returns a typed error.
	fn create_backend(cfg Config) !WebView {
		return new_android_webview(cfg)!
	}

	// new_android_webview validates that an Android Activity is attached and
	// builds the Java WebView through JNI.
	fn new_android_webview(cfg Config) !AndroidWebView {
		unsafe {
			if C.vulpi_android_has_attached_activity() == 0 {
				return NoDisplayError{
					message: 'webview: no attached Android Activity (VulpiBridge.nativeInit not called)'
				}
			}
			C.vulpi_android_set_lifecycle_callback(voidptr(on_android_lifecycle), nil)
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
				eval_script_fn:         android_eval_script_raw
				frame_token:            token
			}
			retain_bridge_context(view_id, bridge_ctx)
			mut reg := g_android_registry
			reg.mu.lock()
			reg.guards[view_id] = &AndroidNavGuard{
				cfg: cfg
			}
			reg.mu.unlock()

			allow_sub := !cfg.bridge_main_frame_only && cfg.allow_subframe_origins.len > 0
			source := wrap_android_bridge_script(bridge_script_for_config(cfg), token,
				allow_sub)
			debug_flag := if effective_debug_for_config(cfg) { 1 } else { 0 }
			subframes_flag := if allow_sub { 1 } else { 0 }
			handle := C.vulpi_android_create(cfg.title.str, cfg.url.str, source.str,
				debug_flag, subframes_flag, limit, voidptr(on_android_bridge_message),
				voidptr(on_android_scheme_request), voidptr(on_android_nav_policy),
				voidptr(bridge_ctx))
			if handle == nil {
				reg.mu.lock()
				reg.guards.delete(view_id)
				reg.mu.unlock()
				release_bridge_context(view_id)
				mark_window_closed(view_id)
				return BackendError{
					message: 'webview: vulpi_android_create returned nil'
				}
			}
			bridge_ctx.view = handle
			register_mobile_view_target(view_id, handle, android_eval_script_raw,
				cfg.url_schemes)
			C.vulpi_android_set_deep_link_callback(voidptr(on_android_deep_link), nil)
			apply_android_status_bar(handle, cfg.status_bar)
			flush_pending_mobile_deep_links(view_id)
			return AndroidWebView{
				handle:     handle
				cfg:        cfg
				bridge_ctx: bridge_ctx
				view_id:    view_id
			}
		}
	}

	// attach_bridge supplies the IPC router and capability set used to
	// dispatch bridge messages from this view.
	pub fn (mut wv AndroidWebView) attach_bridge(mut router ipc.Router, perms capabilities.PermissionSet, window string, origin string) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.router = &router
		wv.bridge_ctx.perms = perms
		wv.bridge_ctx.window = window
		wv.bridge_ctx.origin = origin
		wv.bridge_ctx.enabled = true
		ctx := wv.bridge_ctx
		mut preg := default_protocol_registry()
		preg.register_webview_ipc_bin_invoke_handler(wv.view_id, fn [ctx] (req ProtocolRequest) ProtocolResponse {
			return handle_bridge_ipc_bin_invoke(ctx, req)
		})
	}

	// attach_async_queue configures a bounded worker pool for non-blocking IPC.
	pub fn (mut wv AndroidWebView) attach_async_queue(mut queue ipc.DispatchQueue) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.dispatch_queue = &queue
	}

	// navigate loads `url` in the Android WebView.
	pub fn (wv AndroidWebView) navigate(url string) ! {
		mut nav_schemes := merge_custom_schemes(wv.cfg)
		for s in wv.cfg.allowed_schemes {
			n := s.trim_space().to_lower()
			if n != '' && n !in nav_schemes {
				nav_schemes << n
			}
		}
		validate_url_with_schemes(url, nav_schemes)!
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: navigate called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_android_navigate(wv.handle, url.str)
		}
	}

	// load_html loads raw UTF-8 HTML with `vulpi://app/` base URL.
	pub fn (wv AndroidWebView) load_html(html string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: load_html called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_android_load_html(wv.handle, html.str)
		}
	}

	// eval evaluates `js` in the current page.
	pub fn (wv AndroidWebView) eval(js string) ! {
		if js.len == 0 {
			return InvalidConfigError{
				message: 'webview: eval requires a non-empty script'
			}
		}
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: eval called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_android_eval(wv.handle, js.str)
		}
	}

	// on_android_eval_ready forwards `vulpi_android_eval_result` to the EvalTask registry.
	fn on_android_eval_ready(eval_id u64, c_result &char, c_err &char) {
		unsafe {
			res := if c_result != nil { c_result.vstring().clone() } else { '' }
			err_msg := if c_err != nil { c_err.vstring().clone() } else { '' }
			complete_eval_task(eval_id, res, err_msg)
		}
	}

	// eval_result evaluates `js` on the Android WebView and delivers the result or error to `cb`.
	pub fn (wv AndroidWebView) eval_result(js string, cb EvalCallback) ! {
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
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: eval_result called on a closed webview'
			}
		}
		eval_id := enqueue_eval_task(cb)
		unsafe {
			C.vulpi_android_eval_result(wv.handle, eval_id, js.str, voidptr(on_android_eval_ready))
		}
	}

	// emit pushes a native-to-JS event via `window.__vulpi__.emit`.
	pub fn (wv AndroidWebView) emit(event string, payload_json string) ! {
		wv.eval(bridge_emit_script(event, payload_json))!
	}

	// set_title updates the Android Activity title.
	pub fn (wv AndroidWebView) set_title(title string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: set_title called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_android_set_title(wv.handle, title.str)
		}
	}

	// set_menu is an explicit no-op/unsupported error on Android mobile views.
	pub fn (wv AndroidWebView) set_menu(_items []MenuItem) ! {
		_ = wv
		return unsupported_error('android application menu')
	}

	// show_context_menu is unsupported on Android mobile views.
	pub fn (wv AndroidWebView) show_context_menu(_items []MenuItem) ! {
		_ = wv
		return unsupported_error('android context menu')
	}

	// gdk_backend reports `'android'`.
	pub fn (wv AndroidWebView) gdk_backend() string {
		_ = wv
		return 'android'
	}

	// set_status_bar applies status-bar style, background color, overlay, and visibility.
	pub fn (wv AndroidWebView) set_status_bar(cfg StatusBarConfig) ! {
		validate_status_bar_config(cfg)!
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: set_status_bar called on a closed webview'
			}
		}
		apply_android_status_bar(wv.handle, cfg)
	}

	// capture_snapshot captures the live Android WebView viewport as encoded PNG or JPEG bytes.
	pub fn (wv AndroidWebView) capture_snapshot(opts SnapshotOptions) ![]u8 {
		clean := validate_snapshot_options(opts)!
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: capture_snapshot called on a closed webview'
			}
		}
		fmt_code := if clean.format == .jpeg { 1 } else { 0 }
		mut raw_ptr := unsafe { nil }
		mut raw_len := i64(0)
		ok := unsafe {
			C.vulpi_android_capture_snapshot(wv.handle, fmt_code, clean.quality,
				clean.width, clean.height, &raw_ptr, &raw_len)
		}
		if ok == 0 || raw_ptr == unsafe { nil } || raw_len <= 0 {
			return BackendError{
				message: 'webview: Android WebView snapshot capture failed'
			}
		}
		mut out := []u8{len: int(raw_len)}
		unsafe {
			vmemcpy(out.data, raw_ptr, int(raw_len))
			C.vulpi_android_free_bytes(raw_ptr)
		}
		return out
	}

	// native_window_handle returns nil on Android (no desktop window handle).
	pub fn (wv AndroidWebView) native_window_handle() voidptr {
		_ = wv
		return unsafe { nil }
	}

	// native_webview_handle returns the underlying opaque Android WebView handle.
	pub fn (wv AndroidWebView) native_webview_handle() voidptr {
		if wv.closed {
			return unsafe { nil }
		}
		return wv.handle
	}

	// guard_status returns the hardening guard status for the Android WebView.
	pub fn (wv AndroidWebView) guard_status() GuardStatus {
		return GuardStatus{
			disable_webrtc_active:     wv.cfg.disable_webrtc
			disable_preconnect_active: wv.cfg.disable_link_preconnect
			content_rules_active:      effective_content_rules_json(wv.cfg).trim_space() != ''
		}
	}

	// is_visible reports whether the Android WebView has not been closed.
	pub fn (wv AndroidWebView) is_visible() bool {
		return !wv.closed && wv.handle != unsafe { nil }
	}

	// page_generation returns the current page generation counter (1 initially on Android).
	pub fn (wv AndroidWebView) page_generation() u64 {
		_ = wv
		return 1
	}

	// close destroys the Java WebView handle and releases the BridgeContext. Idempotent.
	pub fn (mut wv AndroidWebView) close() {
		if wv.closed {
			return
		}
		wv.closed = true
		if wv.bridge_ctx != unsafe { nil } {
			wv.bridge_ctx.native_closed = true
			wv.bridge_ctx.enabled = false
		}
		mut reg := unsafe { g_android_registry }
		reg.mu.lock()
		reg.guards.delete(wv.view_id)
		reg.mu.unlock()
		unregister_mobile_view_target(wv.view_id)
		default_protocol_registry().unregister_webview_schemes(wv.view_id)
		release_bridge_context(wv.view_id)
		unsafe {
			if wv.handle != nil {
				C.vulpi_android_destroy(wv.handle)
			}
		}
		wv.handle = unsafe { nil }
		mark_window_closed(wv.view_id)
	}

	// run returns immediately on Android because the Activity owns the Looper.
	pub fn (wv &AndroidWebView) run() {
		if wv.closed || wv.handle == unsafe { nil } {
			return
		}
		unsafe {
			C.vulpi_android_run(wv.handle)
		}
	}

	// android_engine_version returns the installed Android System WebView version.
	fn android_engine_version() ?EngineVersion {
		mut buf := [64]u8{}
		rc := unsafe { C.vulpi_android_webview_version(&char(&buf[0]), 64) }
		if rc != 0 {
			return none
		}
		raw := unsafe { cstring_to_vstring(&char(&buf[0])) }
		return parse_engine_version('android_webview', raw) or { return none }
	}
}
