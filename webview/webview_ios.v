// iOS backend for vulpi.webview using UIKit and WKWebView.
//
// Shares the WKUserContentController / WKURLSchemeHandler / WKNavigationDelegate
// architecture from Darwin while replacing AppKit/NSWindow with
// UIApplicationMain / UIWindow / UIViewController.
module webview

import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc

$if ios {
	@[heap]
	struct IosNavGuard {
		cfg Config
	}

	@[heap]
	struct IosGuardRegistry {
	mut:
		mu     &sync.Mutex = sync.new_mutex()
		guards map[u64]&IosNavGuard
	}

	const g_ios_registry = &IosGuardRegistry{
		mu: sync.new_mutex()
	}

	@[heap]
	struct IosFilterCtx {
	mut:
		done    bool
		ok      bool
		schemes []string
	}

	@[heap]
	struct IosFilterRegistry {
	mut:
		mu      &sync.Mutex = sync.new_mutex()
		pending map[u64]&IosFilterCtx
	}

	const g_ios_filters = &IosFilterRegistry{
		mu: sync.new_mutex()
	}

	// IosWebView is the iOS WebView backend (UIKit + WKWebView).
	// Its native handle is owned by the Objective-C shim and released only
	// by `close`; do not copy this struct after creation.
	pub struct IosWebView {
	mut:
		// handle is the opaque Objective-C shim handle pointer.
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

	fn ios_eval_script_raw(handle voidptr, script string) {
		if handle == unsafe { nil } || script == '' {
			return
		}
		unsafe {
			C.vulpi_ios_eval(handle, script.str)
		}
	}

	// on_ios_main_dispatch invokes a queued `dispatch_main` task on GCD main queue.
	fn on_ios_main_dispatch(data voidptr) {
		task_id := u64(data)
		run_dispatched_task(task_id)
	}

	fn on_ios_lifecycle(_ctx voidptr, event_code i64) {
		dispatch_mobile_lifecycle_code(int(event_code))
	}

	fn on_ios_deep_link(_ctx voidptr, c_url &char) {
		unsafe {
			if c_url == nil {
				return
			}
			dispatch_mobile_deep_link(c_url.vstring().clone())
		}
	}

	fn apply_ios_status_bar(handle voidptr, cfg StatusBarConfig) {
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
			C.vulpi_ios_set_status_bar(handle, i64(status_bar_style_code(cfg.style)),
				bg, i64(has_bg), i64(if cfg.overlay { 1 } else { 0 }), i64(if cfg.visible {
					1
				} else {
					0
				}))
		}
	}

	fn on_ios_filter_ready(user_data voidptr, ok i64) {
		if user_data == unsafe { nil } {
			return
		}
		key := u64(user_data)
		mut freg := unsafe { g_ios_filters }
		freg.mu.lock()
		mut fctx := freg.pending[key] or { &IosFilterCtx(user_data) }
		freg.pending.delete(key)
		freg.mu.unlock()
		fctx.ok = ok != 0
		fctx.done = true
		if fctx.ok {
			mut p_reg := default_protocol_registry()
			for s in fctx.schemes {
				p_reg.mark_scheme_ready(s)
			}
		}
	}

	fn ios_scheme_headers(mime string, fields map[string]string) voidptr {
		for name, value in fields {
			if !name.is_pure_ascii() || !value.is_pure_ascii() || name.contains_any(':\0')
				|| value.contains('\0') {
				block := format_http_headers_block(fields)
				return C.vulpi_ios_scheme_headers(mime.str, block.str)
			}
		}
		headers := C.vulpi_ios_scheme_headers(mime.str, c'')
		for k, v in fields {
			name := clean_header_field(k)
			if name == '' {
				continue
			}
			value := clean_header_field(v)
			C.vulpi_ios_add_header(headers, name.str, u64(name.len), value.str, u64(value.len))
		}
		return headers
	}

	fn on_ios_scheme_request(_ctx voidptr, task_ptr voidptr, c_uri &char, c_method &char, c_range &char) {
		unsafe {
			if task_ptr == nil || c_uri == nil {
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
				C.vulpi_ios_scheme_fail(task_ptr, err.msg().str)
				return
			}
			headers := ios_scheme_headers(resp.mime_type, resp.headers)
			body_ptr := if resp.body.len > 0 { voidptr(resp.body.data) } else { nil }
			C.vulpi_ios_scheme_reply(task_ptr, i64(resp.status), headers, resp.file_path.str,
				resp.range_start, resp.range_end, i64(if resp.is_partial { 1 } else { 0 }),
				body_ptr, i64(resp.body.len))
		}
	}

	fn on_ios_nav_policy(user_data voidptr, c_url &char, is_main_frame i64) i64 {
		unsafe {
			if user_data == nil || c_url == nil {
				return i64(1)
			}
			ctx := &BridgeContext(user_data)
			target := c_url.vstring().clone()
			mut reg := g_ios_registry
			reg.mu.lock()
			guard := reg.guards[ctx.view_id] or {
				reg.mu.unlock()
				return i64(1)
			}
			reg.mu.unlock()
			return if check_navigation_frame(target, guard.cfg, is_main_frame != 0) {
				i64(1)
			} else {
				i64(0)
			}
		}
	}

	fn on_ios_script_message(user_data voidptr, c_text &char, text_len u64, c_origin &char, is_main_frame i64) voidptr {
		unsafe {
			if user_data == nil || c_text == nil || text_len > u64(max_int) {
				return nil
			}
			ctx := &BridgeContext(user_data)
			if ctx == nil || !ctx.enabled || ctx.view == nil {
				return nil
			}
			if is_main_frame == 0 && ctx.allow_subframe_origins.len == 0 {
				return nil
			}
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
			return C.vulpi_ios_reply_string(outcome.ok, text.str, u64(text.len))
		}
	}

	fn install_ios_content_rules_wait(handle voidptr, rules_json string, schemes []string) {
		if handle == unsafe { nil } || rules_json.trim_space() == '' {
			return
		}
		mut p_reg := default_protocol_registry()
		for s in schemes {
			p_reg.set_scheme_gate(s, true)
		}
		mut fctx := &IosFilterCtx{
			schemes: schemes.clone()
		}
		key := u64(voidptr(fctx))
		mut freg := unsafe { g_ios_filters }
		freg.mu.lock()
		freg.pending[key] = fctx
		freg.mu.unlock()
		ident := 'vulpi-ios-rules-${os.getpid()}-${key}-${time.now().unix_milli()}'
		unsafe {
			C.vulpi_ios_install_content_rules(handle, ident.str, rules_json.str,
				voidptr(on_ios_filter_ready), voidptr(fctx))
		}
	}

	// create_backend creates an IosWebView or returns a typed error.
	fn create_backend(cfg Config) !WebView {
		return new_ios_webview(cfg)!
	}

	fn new_ios_webview(cfg Config) !IosWebView {
		unsafe {
			C.vulpi_ios_set_lifecycle_callback(voidptr(on_ios_lifecycle), nil)
			view_id := register_window(cfg.exit_on_last_window_closed)
			limit := if cfg.max_payload_bytes > 0 {
				cfg.max_payload_bytes
			} else {
				ipc.default_max_message_bytes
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
				eval_script_fn:         ios_eval_script_raw
			}
			retain_bridge_context(view_id, bridge_ctx)
			mut reg := g_ios_registry
			reg.mu.lock()
			reg.guards[view_id] = &IosNavGuard{
				cfg: cfg
			}
			reg.mu.unlock()
			schemes := merge_custom_schemes(cfg)
			schemes_csv := schemes.join(',')
			debug_flag := if effective_debug_for_config(cfg) { 1 } else { 0 }
			allow_sub := !cfg.bridge_main_frame_only && cfg.allow_subframe_origins.len > 0
			subframes_flag := if allow_sub { 1 } else { 0 }
			auto_flag := if automation_enabled(cfg) { 1 } else { 0 }
			preconnect_flag := if cfg.disable_link_preconnect { 1 } else { 0 }
			webrtc_flag := if cfg.disable_webrtc { 1 } else { 0 }
			mut source := bridge_script_for_config(cfg)
			if allow_sub {
				source = 'window.__vulpi_allow_subframe__=true;\n' + source
			}
			handle := C.vulpi_ios_create(cfg.title.str, source.str, bridge_handler_name.str,
				schemes_csv.str, i64(debug_flag), i64(subframes_flag), i64(auto_flag),
				i64(preconnect_flag), i64(webrtc_flag), i64(limit), voidptr(on_ios_script_message),
				voidptr(on_ios_scheme_request), voidptr(on_ios_nav_policy), voidptr(bridge_ctx))
			if handle == nil {
				reg.mu.lock()
				reg.guards.delete(view_id)
				reg.mu.unlock()
				release_bridge_context(view_id)
				mark_window_closed(view_id)
				return BackendError{
					message: 'webview: vulpi_ios_create returned nil'
				}
			}
			bridge_ctx.view = handle
			register_mobile_view_target(view_id, handle, ios_eval_script_raw, cfg.url_schemes)
			C.vulpi_ios_set_deep_link_callback(voidptr(on_ios_deep_link), nil)
			apply_ios_status_bar(handle, cfg.status_bar)
			if cfg.content_rules_json.trim_space() != '' {
				install_ios_content_rules_wait(handle, cfg.content_rules_json, schemes)
			}
			mut wv := IosWebView{
				handle:     handle
				cfg:        cfg
				bridge_ctx: bridge_ctx
				view_id:    view_id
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

	// attach_bridge supplies the IPC router and capability set used to
	// dispatch bridge messages from this view.
	pub fn (mut wv IosWebView) attach_bridge(mut router ipc.Router, perms capabilities.PermissionSet, window string, origin string) {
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
	pub fn (mut wv IosWebView) attach_async_queue(mut queue ipc.DispatchQueue) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.dispatch_queue = &queue
	}

	// navigate loads `url` in the WKWebView.
	pub fn (wv IosWebView) navigate(url string) ! {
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
			C.vulpi_ios_navigate(wv.handle, url.str)
		}
	}

	// load_html loads raw UTF-8 HTML with `vulpi://app/` base URL.
	pub fn (wv IosWebView) load_html(html string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: load_html called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_ios_load_html(wv.handle, html.str)
		}
	}

	// eval evaluates `js` in the current page.
	pub fn (wv IosWebView) eval(js string) ! {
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
			C.vulpi_ios_eval(wv.handle, js.str)
		}
	}

	fn on_ios_eval_ready(eval_id u64, c_result &char, c_err &char) {
		unsafe {
			res := if c_result != nil { c_result.vstring().clone() } else { '' }
			err_msg := if c_err != nil { c_err.vstring().clone() } else { '' }
			complete_eval_task(eval_id, res, err_msg)
		}
	}

	// eval_result evaluates `js` and delivers the result or error to `cb`.
	pub fn (wv IosWebView) eval_result(js string, cb EvalCallback) ! {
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
			C.vulpi_ios_eval_result(wv.handle, js.str, voidptr(on_ios_eval_ready),
				eval_id)
		}
	}

	// emit pushes a native-to-JS event via `window.__vulpi__.emit`.
	pub fn (wv IosWebView) emit(event string, payload_json string) ! {
		wv.eval(bridge_emit_script(event, payload_json))!
	}

	// set_title sets the UIViewController title.
	pub fn (wv IosWebView) set_title(title string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: set_title called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_ios_set_title(wv.handle, title.str)
		}
	}

	// set_menu is unsupported on iOS mobile views.
	pub fn (wv IosWebView) set_menu(_items []MenuItem) ! {
		_ = wv
		return unsupported_error('ios application menu')
	}

	// show_context_menu is unsupported on iOS mobile views.
	pub fn (wv IosWebView) show_context_menu(_items []MenuItem) ! {
		_ = wv
		return unsupported_error('ios context menu')
	}

	// gdk_backend reports `'ios'`.
	pub fn (wv IosWebView) gdk_backend() string {
		_ = wv
		return 'ios'
	}

	// set_status_bar applies status-bar style, background color, overlay, and visibility.
	pub fn (wv IosWebView) set_status_bar(cfg StatusBarConfig) ! {
		validate_status_bar_config(cfg)!
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: set_status_bar called on a closed webview'
			}
		}
		apply_ios_status_bar(wv.handle, cfg)
	}

	// install_content_rules compiles and installs a WKContentRuleList on the webview.
	pub fn (wv IosWebView) install_content_rules(rules_json string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: install_content_rules called on a closed webview'
			}
		}
		parse_content_rules(rules_json)!
		install_ios_content_rules_wait(wv.handle, rules_json, merge_custom_schemes(wv.cfg))
	}

	// capture_snapshot captures the live iOS WKWebView viewport as encoded PNG or JPEG bytes.
	pub fn (wv IosWebView) capture_snapshot(opts SnapshotOptions) ![]u8 {
		clean := validate_snapshot_options(opts)!
		assert_main_thread()!
		if wv.closed || wv.handle == unsafe { nil } {
			return BackendError{
				message: 'webview: capture_snapshot called on a closed webview'
			}
		}
		fmt_code := if clean.format == .jpeg { 1 } else { 0 }
		mut raw_ptr := unsafe { nil }
		mut raw_len := 0
		ok := unsafe {
			C.vulpi_ios_capture_snapshot(wv.handle, fmt_code, clean.quality, clean.width,
				clean.height, &raw_ptr, &raw_len)
		}
		if ok == 0 || raw_ptr == unsafe { nil } || raw_len <= 0 {
			return BackendError{
				message: 'webview: iOS WKWebView snapshot capture failed'
			}
		}
		mut out := []u8{len: raw_len}
		unsafe {
			vmemcpy(out.data, raw_ptr, raw_len)
			C.vulpi_ios_free_bytes(raw_ptr)
		}
		return out
	}

	// native_window_handle returns nil on iOS (UIKit scene window managed natively).
	pub fn (wv IosWebView) native_window_handle() voidptr {
		_ = wv
		return unsafe { nil }
	}

	// native_webview_handle returns the underlying opaque iOS WKWebView shim handle.
	pub fn (wv IosWebView) native_webview_handle() voidptr {
		if wv.closed {
			return unsafe { nil }
		}
		return wv.handle
	}

	// guard_status returns the hardening guard status for the iOS WKWebView.
	pub fn (wv IosWebView) guard_status() GuardStatus {
		return GuardStatus{
			disable_webrtc_active:     wv.cfg.disable_webrtc
			disable_preconnect_active: wv.cfg.disable_link_preconnect
			content_rules_active:      effective_content_rules_json(wv.cfg).trim_space() != ''
		}
	}

	// is_visible reports whether the iOS WebView has not been closed.
	pub fn (wv IosWebView) is_visible() bool {
		return !wv.closed && wv.handle != unsafe { nil }
	}

	// page_generation returns the current page generation counter (1 initially on iOS).
	pub fn (wv IosWebView) page_generation() u64 {
		_ = wv
		return 1
	}

	// close removes the script message handler, clears delegates, and releases the handle.
	pub fn (mut wv IosWebView) close() {
		if wv.closed {
			return
		}
		wv.closed = true
		if wv.bridge_ctx != unsafe { nil } {
			wv.bridge_ctx.native_closed = true
			wv.bridge_ctx.enabled = false
		}
		mut reg := unsafe { g_ios_registry }
		reg.mu.lock()
		reg.guards.delete(wv.view_id)
		reg.mu.unlock()
		unregister_mobile_view_target(wv.view_id)
		default_protocol_registry().unregister_webview_schemes(wv.view_id)
		release_bridge_context(wv.view_id)
		unsafe {
			if wv.handle != nil {
				C.vulpi_ios_destroy(wv.handle)
			}
		}
		wv.handle = unsafe { nil }
		mark_window_closed(wv.view_id)
	}

	// run invokes `UIApplicationMain` on the main thread.
	pub fn (wv &IosWebView) run() {
		if wv.closed || wv.handle == unsafe { nil } {
			return
		}
		unsafe {
			if C.vulpi_ios_is_closed(wv.handle) != 0 {
				return
			}
			C.vulpi_ios_run(wv.handle)
		}
	}

	// ios_engine_version returns the iOS OS version, which determines the
	// WKWebView (WebKit) patch level.
	fn ios_engine_version() ?EngineVersion {
		mut major := 0
		mut minor := 0
		mut patch := 0
		unsafe { C.vulpi_ios_os_version(&major, &minor, &patch) }
		if major == 0 {
			return none
		}
		return EngineVersion{
			engine: 'ios_wkwebview'
			major:  major
			minor:  minor
			micro:  patch
			raw:    '${major}.${minor}.${patch}'
		}
	}
}
