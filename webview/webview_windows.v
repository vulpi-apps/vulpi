// Windows backend for vulpi.webview using WebView2.
//
// Thread affinity: all methods must run on the main thread, the thread
// that created the view. Ownership: WindowsWebView owns the opaque shim
// handle; `close` destroys it exactly once.
module webview

import sync
import vulpi.capabilities
import vulpi.ipc

$if windows {
	// WindowsNavGuard holds pinned navigation policy, content rules, lifecycle hooks,
	// and page generation per view ID.
	@[heap]
	struct WindowsNavGuard {
	mut:
		cfg             Config
		handle          voidptr
		content_rules   string
		page_generation u64 = 1
		has_committed   bool
		win_size        WindowSize
		children        map[string]&WindowsChildWebView
	}

	@[heap]
	struct WindowsGuardRegistry {
	mut:
		mu     &sync.Mutex = sync.new_mutex()
		guards map[u64]&WindowsNavGuard
	}

	const g_windows_registry = &WindowsGuardRegistry{
		mu: sync.new_mutex()
	}

	// WindowsWebView is the Windows WebView backend (WebView2 + Win32).
	// Its native handle is owned by the shim and is released only by
	// `close`; do not copy this struct after creation.
	pub struct WindowsWebView {
	mut:
		// handle is the opaque shim handle (window + controller pair).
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

	// windows_eval_script_raw evaluates JS on a Windows handle pointer.
	fn windows_eval_script_raw(handle voidptr, script string) {
		if handle == unsafe { nil } || script == '' {
			return
		}
		unsafe {
			C.vulpi_wv2_eval(handle, script.str)
		}
	}

	// on_windows_main_dispatch invokes one queued `dispatch_main` task.
	fn on_windows_main_dispatch(data voidptr) {
		task_id := u64(data)
		run_dispatched_task(task_id)
	}

	// on_windows_geometry_event emits `window:moved` and `window:resized`.
	fn on_windows_geometry_event(user_data voidptr, is_resize i32, a i32, b i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		if is_resize != 0 {
			emit_window_resized_event(ctx, int(a), int(b))
			windows_resize_children_for_window(ctx.view_id, int(a), int(b))
		} else {
			emit_window_moved_event(ctx, int(a), int(b))
		}
	}

	// on_windows_dnd_event maps Win32 IDropTarget transitions onto `FileDropEvent`.
	fn on_windows_dnd_event(user_data voidptr, kind i32, paths_ptr &&char, count i32, x f64, y f64) {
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

	@[heap]
	struct WindowsHeaderCollector {
	mut:
		headers     map[string]string
		raw_headers [][2]string
	}

	fn on_windows_collect_scheme_header(user_data voidptr, name_c &char, val_c &char) {
		if user_data == unsafe { nil } || name_c == unsafe { nil } {
			return
		}
		mut col := &WindowsHeaderCollector(user_data)
		name := unsafe { name_c.vstring().clone() }
		val := if val_c != unsafe { nil } { unsafe { val_c.vstring().clone() } } else { '' }
		if name !in col.headers {
			col.headers[name] = val
		}
		col.raw_headers << [name, val]!
	}

	// on_windows_scheme_request serves `vulpi://` and custom schemes via `ProtocolRegistry`
	// with async `ICoreWebView2Deferral` support.
	fn on_windows_scheme_reply(req_ctx voidptr, resp ProtocolResponse) {
		unsafe {
			hdr_block := format_http_headers_block(resp.headers)
			body_ptr := if resp.body.len > 0 { voidptr(resp.body.data) } else { nil }
			C.vulpi_wv2_scheme_reply(req_ctx, i32(resp.status), resp.reason.str,
				resp.mime_type.str, hdr_block.str, resp.file_path.str,
				resp.range_start, resp.range_end,
				if resp.is_partial { i32(1) } else { i32(0) }, body_ptr,
				i32(resp.body.len))
		}
	}

	fn on_windows_scheme_fail(req_ctx voidptr, reason string) {
		unsafe {
			msg := reason.bytes()
			C.vulpi_wv2_scheme_reply(req_ctx, i32(400), c'Bad Request',
				c'text/plain; charset=utf-8', c'', c'', 0, 0, i32(0),
				voidptr(msg.data), i32(msg.len))
		}
	}

	fn on_windows_scheme_request(ctx_ptr voidptr, req_ctx voidptr, c_uri &char, c_method &char, c_range &char) {
		unsafe {
			if req_ctx == nil || c_uri == nil {
				return
			}
			raw_uri := c_uri.vstring().clone()
			method := if c_method != nil { c_method.vstring().clone() } else { 'GET' }
			mut col := &WindowsHeaderCollector{}
			C.vulpi_wv2_scheme_request_headers(req_ctx,
				voidptr(on_windows_collect_scheme_header), voidptr(col))
			range_hdr := if c_range != nil { c_range.vstring().clone() } else { '' }
			if range_hdr != '' && 'Range' !in col.headers {
				col.headers['Range'] = range_hdr
			}
			mut fk_code := i32(0)
			mut orig_buf := [512]u8{}
			C.vulpi_wv2_scheme_request_frame_info(req_ctx, &fk_code,
				&char(&orig_buf[0]), i32(512))
			req_origin := cstring_to_vstring(&char(&orig_buf[0]))
			fk := match fk_code {
				1 { FrameKind.main }
				2 { FrameKind.child }
				else { FrameKind.unknown }
			}
			_, raw_host, raw_path, _ := split_uri_raw(raw_uri) or { '', '', '', '' }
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
			mut too_large := i32(0)
			mut read_error := i32(0)
			C.vulpi_wv2_scheme_request_body_status(req_ctx, &too_large, &read_error)
			if read_error != 0 {
				on_windows_scheme_reply(req_ctx, finalize_native_body_error(base_req,
					400, 'Bad Request', 'request body read failed', 'body_read_error'))
				return
			}
			if too_large != 0 {
				msg := format_payload_too_large_message(base_req, max_body)
				on_windows_scheme_reply(req_ctx, finalize_native_body_error(base_req,
					413, 'Payload Too Large', msg, 'payload_too_large'))
				return
			}
			mut body_bytes := []u8{}
			mut body_len := i32(0)
			raw_body := C.vulpi_wv2_scheme_request_body(req_ctx, &body_len)
			if raw_body != nil && body_len > 0 {
				body_bytes = []u8{len: int(body_len)}
				C.memcpy(body_bytes.data, raw_body, int(body_len))
			}
			if raw_body != nil {
				C.vulpi_wv2_free_bytes(raw_body)
			}
			full_req := ProtocolRequest{
				...base_req
				body: body_bytes
			}
			if len_err := validate_request_body_length(full_req) {
				on_windows_scheme_reply(req_ctx, len_err)
				return
			}
			resolve_native_protocol_request_async_raw(full_req, req_ctx,
				on_windows_scheme_reply, on_windows_scheme_fail)
		}
	}

	fn on_windows_body_limit(user_data voidptr, c_uri &char) i32 {
		if user_data == unsafe { nil } || c_uri == unsafe { nil } {
			return 0
		}
		ctx := &BridgeContext(user_data)
		raw_uri := unsafe { c_uri.vstring().clone() }
		return i32(effective_scheme_body_limit(ctx, raw_uri, ctx.max_payload_bytes))
	}

	fn on_windows_oversize_message(user_data voidptr, c_prefix &char) {
		unsafe {
			if user_data == nil || c_prefix == nil {
				return
			}
			ctx := &BridgeContext(user_data)
			if ctx == nil || !ctx.enabled || ctx.view == nil {
				return
			}
			prefix := c_prefix.vstring().clone()
			req_id := extract_envelope_id_prefix(prefix)
			if req_id != '' {
				script := bridge_response_script(BridgeOutcome{
					id:        req_id
					ok:        false
					error_msg: 'payload_too_large: message exceeds max_payload_bytes ${ctx.max_payload_bytes}'
				})
				C.vulpi_wv2_eval(ctx.view, script.str)
			}
		}
	}

	fn on_windows_page_load(user_data voidptr, phase_code i32, c_url &char) {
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
		mut reg := unsafe { g_windows_registry }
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

	fn on_windows_load_failed(user_data voidptr, c_url &char, c_err &char, err_code i32) {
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
		eprintln('vulpi.webview: page load failed (url=${url}, code=${err_code}): ${err_msg}')
		mut reg := unsafe { g_windows_registry }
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
			provisional:   false
		}
		if handle != unsafe { nil } {
			windows_eval_script_raw(handle, bridge_page_load_error_script(ev))
		}
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), ev)
		}
	}

	fn on_windows_process_terminated(user_data voidptr, kind_code i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		eprintln('vulpi.webview: web content process terminated (windows, kind=${kind_code})')
		mut reg := unsafe { g_windows_registry }
		reg.mu.lock()
		guard := reg.guards[ctx.view_id] or {
			reg.mu.unlock()
			return
		}
		handle := guard.handle
		cb := guard.cfg.on_web_process_terminated
		reg.mu.unlock()
		ev := WebProcessTerminatedEvent{
			reason: 'process_failed_${kind_code}'
		}
		if handle != unsafe { nil } {
			windows_eval_script_raw(handle, bridge_web_process_terminated_script(ev))
		}
		if cb_fn := cb {
			cb_fn(int(ctx.view_id), ev)
		}
	}

	fn on_windows_close_requested(user_data voidptr) i32 {
		if user_data == unsafe { nil } {
			return 0
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_windows_registry }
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

	fn on_windows_focus_changed(user_data voidptr, focused_code i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		focused := focused_code != 0
		emit_window_focus_changed_event(ctx, focused)
		mut reg := unsafe { g_windows_registry }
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

	fn on_windows_scale_changed(user_data voidptr, scale f64, width i32, height i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		emit_window_scale_changed_event(ctx, scale, int(width), int(height))
		mut reg := unsafe { g_windows_registry }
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

	fn on_windows_theme_changed(user_data voidptr, is_dark i32) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		theme := if is_dark != 0 { WindowTheme.dark } else { WindowTheme.light }
		emit_window_theme_changed_event(ctx, theme)
		mut reg := unsafe { g_windows_registry }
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

	fn on_windows_destroyed(user_data voidptr) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_windows_registry }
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

	// on_windows_nav_policy enforces navigation allowlists, context filters, and popup denial.
	fn on_windows_nav_policy(user_data voidptr, phase_code i32, c_url &char, is_main_frame i32) i32 {
		unsafe {
			if user_data == nil || c_url == nil {
				return if phase_code == 1 { i32(0) } else { i32(1) }
			}
			ctx := &BridgeContext(user_data)
			target := c_url.vstring().clone()
			mut reg := g_windows_registry
			reg.mu.lock()
			guard := reg.guards[ctx.view_id] or {
				reg.mu.unlock()
				return if phase_code == 1 { i32(0) } else { i32(1) }
			}
			reg.mu.unlock()
			phase := match phase_code {
				1 { NavigationPhase.new_window }
				else { NavigationPhase.request }
			}
			frame_kind := if is_main_frame != 0 {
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

	// on_windows_rule_check enforces WebKit-equivalent content rules on WebView2 requests.
	fn on_windows_rule_check(user_data voidptr, c_url &char, c_res_type &char) i32 {
		unsafe {
			if user_data == nil || c_url == nil {
				return 0
			}
			ctx := &BridgeContext(user_data)
			url := c_url.vstring().clone()
			res_type := if c_res_type != nil { c_res_type.vstring().clone() } else { '' }
			mut reg := g_windows_registry
			reg.mu.lock()
			guard := reg.guards[ctx.view_id] or {
				reg.mu.unlock()
				return 0
			}
			rules := guard.content_rules
			top_url := guard.cfg.url
			reg.mu.unlock()
			if rules == '' {
				return 0
			}
			return if is_request_blocked_by_rules(rules, url, res_type, top_url) { 1 } else { 0 }
		}
	}

	// create_backend creates a WindowsWebView or returns a typed error.
	fn create_backend(cfg Config) !WebView {
		C.vulpi_wv2_init_dispatcher()
		return new_windows_webview(cfg)!
	}

	// new_windows_webview builds the window via the synchronous shim create.
	fn new_windows_webview(cfg Config) !WindowsWebView {
		unsafe {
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
				eval_script_fn:         windows_eval_script_raw
				frame_token:            token
				require_frame_token:    true
			}
			retain_bridge_context(view_id, bridge_ctx)
			mut reg := g_windows_registry
			reg.mu.lock()
			reg.guards[view_id] = &WindowsNavGuard{
				cfg:           cfg
				content_rules: effective_content_rules_json(cfg)
				win_size:      WindowSize{
					width:  cfg.width
					height: cfg.height
				}
			}
			reg.mu.unlock()
			schemes := merge_custom_schemes(cfg)
			schemes_csv := schemes.join(',')
			eff_udf := effective_data_directory(cfg)
			debug_flag := if effective_debug_for_config(cfg) { i32(1) } else { i32(0) }
			allow_dev_rel := i32(0)
			visible_flag := if cfg.visible { i32(1) } else { i32(0) }
			exit_flag := if cfg.exit_on_last_window_closed { i32(1) } else { i32(0) }
			resizable_flag := if cfg.resizable { i32(1) } else { i32(0) }
			drag_drop_flag := if cfg.drag_drop_enabled { i32(1) } else { i32(0) }
			auto_flag := if automation_enabled(cfg) { i32(1) } else { i32(0) }
			preconnect_flag := if cfg.disable_link_preconnect { i32(1) } else { i32(0) }
			webrtc_flag := if cfg.disable_webrtc { i32(1) } else { i32(0) }
			sig_quit_flag := if cfg.graceful_signal_quit { i32(1) } else { i32(0) }
			rules_json := effective_content_rules_json(cfg)
			has_rules_flag := if rules_json.trim_space() != '' { i32(1) } else { i32(0) }
			bridge_src := bridge_script_for_config(cfg) + trusted_origin_csp_script(cfg)
			allow_sub := !cfg.bridge_main_frame_only && cfg.allow_subframe_origins.len > 0
			combined_script := wrap_windows_bridge_script(bridge_src, token, allow_sub)
			mut hresult := i32(0)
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
			handle := C.vulpi_wv2_create_with_options(cfg.title.str, i32(cfg.width),
				i32(cfg.height), combined_script.str, eff_udf.str, cfg.app_id.str,
				schemes_csv.str, &native_opts, drag_drop_flag, debug_flag, allow_dev_rel,
				visible_flag, exit_flag, auto_flag, preconnect_flag, webrtc_flag,
				has_rules_flag, sig_quit_flag, i32(limit), voidptr(on_windows_script_message),
				voidptr(on_windows_oversize_message), voidptr(on_windows_scheme_request),
				voidptr(on_windows_nav_policy), voidptr(on_windows_page_load),
				voidptr(on_windows_close_requested), voidptr(on_windows_rule_check),
				voidptr(on_windows_geometry_event), voidptr(on_windows_dnd_event),
				&harden_mask, voidptr(bridge_ctx), i32(10000), &hresult)
			if handle == nil {
				reg.mu.lock()
				reg.guards.delete(view_id)
				reg.mu.unlock()
				release_bridge_context(view_id)
				mark_window_closed(view_id)
				return BackendError{
					message: 'webview: vulpi_wv2_create failed (HRESULT ${hresult})'
				}
			}
			reg.mu.lock()
			if mut g := reg.guards[view_id] {
				g.handle = handle
			}
			reg.mu.unlock()
			C.vulpi_wv2_set_lifecycle_callbacks(handle, voidptr(on_windows_load_failed),
				voidptr(on_windows_process_terminated))
			C.vulpi_wv2_set_polish_callbacks(handle, voidptr(on_windows_focus_changed),
				voidptr(on_windows_scale_changed), voidptr(on_windows_theme_changed),
				voidptr(on_windows_destroyed))
			C.vulpi_wv2_set_download_callbacks(handle, voidptr(on_windows_download_decide),
				voidptr(on_windows_download_progress), voidptr(on_windows_download_finished))
			for s in cfg.initialization_scripts {
				wrapped := wrap_init_script_for_frame(s, false)
				C.vulpi_wv2_add_init_script(handle, wrapped.str)
			}
			C.vulpi_wv2_set_devtools_shortcut(handle,
				if effective_devtools_shortcut_enabled(cfg) { i32(1) } else { i32(0) })
			C.vulpi_wv2_set_menu_hooks(handle, voidptr(on_windows_menu_check_toggle),
				handle, menu_closed_script().str)
			if cfg.icon_rgba.len >= 4 && cfg.icon_width > 0 && cfg.icon_height > 0 {
				C.vulpi_wv2_set_window_icon_rgba(handle, cfg.icon_rgba.data,
					i32(cfg.icon_width), i32(cfg.icon_height))
			} else if cfg.icon_path.trim_space() != '' {
				C.vulpi_wv2_set_window_icon_file(handle, cfg.icon_path.trim_space().str)
			}
			bridge_ctx.view = handle
			guard_state := GuardStatus{
				disable_preconnect_active: (harden_mask & 1) != 0
				disable_webrtc_active:     (harden_mask & 2) != 0
				content_rules_active:      has_rules_flag != 0
			}
			if has_rules_flag != 0 {
				mut p_reg := default_protocol_registry()
				for s in effective_content_rules_schemes(cfg) {
					p_reg.mark_webview_scheme_ready(view_id, s)
				}
				windows_eval_script_raw(handle, bridge_content_rules_status_script(ContentRulesStatusEvent{
					ok: true
				}))
				if rules_cb := cfg.on_content_rules_compiled {
					rules_cb(int(view_id), true, '')
				}
			}
			if !cfg.visible && cfg.show_fallback_timeout_ms > 0 {
				C.vulpi_wv2_schedule_show_fallback(handle, i32(cfg.show_fallback_timeout_ms))
			}
			mut wv := WindowsWebView{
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
				C.vulpi_wv2_open_devtools_ex(handle, if cfg.allow_devtools_release {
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
	pub fn (mut wv WindowsWebView) attach_bridge(mut router ipc.Router, perms capabilities.PermissionSet, window string, origin string) {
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
				C.vulpi_wv2_set_payload_limit_hooks(wv.handle, i32(max_limit),
					voidptr(on_windows_body_limit))
			}
			cmd_limits := router.command_payload_limits()
			if cmd_limits.len > 0 {
				windows_eval_script_raw(wv.handle, bridge_command_limits_script(cmd_limits))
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
	pub fn (mut wv WindowsWebView) attach_async_queue(mut queue ipc.DispatchQueue) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.dispatch_queue = &queue
	}

	// on_file_drop registers a native main-webview OS file drag-and-drop callback.
	pub fn (mut wv WindowsWebView) on_file_drop(cb FileDropCallback) {
		if wv.bridge_ctx == unsafe { nil } {
			return
		}
		wv.bridge_ctx.file_drop_cb = cb
	}

	// on_windows_script_message is the shim callback for WebMessages.
	//
	// Validates the per-view sealed frame token envelope via
	// `unwrap_windows_bridge_message`, rejects opaque-origin or unauthorized
	// child frames (e.g. `<iframe sandbox="allow-scripts" src="vulpi://app/...">`),
	// and dispatches through `handle_bridge_context_message`.
	fn on_windows_script_message(user_data voidptr, c_text &char, c_source_url &char, c_top_url &char) {
		unsafe {
			if user_data == nil || c_text == nil {
				return
			}
			ctx := &BridgeContext(user_data)
			if ctx == nil || !ctx.enabled || ctx.view == nil {
				return
			}
			// WebMessageHandler::Invoke owns all three strings until we return.
			// Only the decoded message and normalized origin can reach dispatch.
			raw := c_text.vstring_literal()
			source_url := if c_source_url != nil { c_source_url.vstring_literal() } else { '' }
			top_url := if c_top_url != nil { c_top_url.vstring_literal() } else { '' }
			inner_raw, sender_origin := unwrap_windows_bridge_message(raw, ctx.frame_token,
				source_url, top_url, ctx.allow_subframe_origins) or { return }
			script := handle_bridge_context_message(ctx, inner_raw, sender_origin)
			if script == '' {
				return
			}
			C.vulpi_wv2_eval(ctx.view, script.str)
		}
	}

	// navigate loads `url` in the web view. Main thread only.
	pub fn (wv WindowsWebView) navigate(url string) ! {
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
			C.vulpi_wv2_navigate(wv.handle, url.str)
		}
	}

	// load_html loads raw HTML directly into WebView2. Main thread only.
	pub fn (wv WindowsWebView) load_html(html string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: load_html called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_load_html(wv.handle, html.str)
		}
	}

	// eval evaluates `js` in the current page. Main thread only.
	pub fn (wv WindowsWebView) eval(js string) ! {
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
			C.vulpi_wv2_eval(wv.handle, js.str)
		}
	}

	// on_windows_eval_ready forwards `vulpi_wv2_eval_result` to the EvalTask registry.
	fn on_windows_eval_ready(eval_id u64, c_result &char, c_err &char) {
		unsafe {
			res := if c_result != nil { c_result.vstring().clone() } else { '' }
			err_msg := if c_err != nil { c_err.vstring().clone() } else { '' }
			complete_eval_task(eval_id, res, err_msg)
		}
	}

	// eval_result evaluates `js` and delivers the result or error to `cb`.
	pub fn (wv WindowsWebView) eval_result(js string, cb EvalCallback) ! {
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
			C.vulpi_wv2_eval_result(wv.handle, js.str,
				voidptr(on_windows_eval_ready), eval_id)
		}
	}

	// emit pushes a native-to-JS event via `window.__vulpi__.emit`.
	pub fn (wv WindowsWebView) emit(event string, payload_json string) ! {
		wv.eval(bridge_emit_script(event, payload_json))!
	}

	// set_title sets the Win32 window title. Main thread only.
	pub fn (wv WindowsWebView) set_title(title string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_title called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_title(wv.handle, title.str)
		}
	}

	// show displays the Win32 window and WebView2 controller. Main thread only.
	pub fn (wv WindowsWebView) show() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: show called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_show(wv.handle)
		}
	}

	// hide hides the Win32 window and WebView2 controller. Main thread only.
	pub fn (wv WindowsWebView) hide() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: hide called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_hide(wv.handle)
		}
	}

	// focus activates and focuses the Win32 window. Main thread only.
	pub fn (wv WindowsWebView) focus() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: focus called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_focus(wv.handle)
		}
	}

	// is_focused reports whether the Win32 window holds foreground focus.
	pub fn (wv WindowsWebView) is_focused() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_focused called on a closed webview'
			}
		}
		return unsafe { C.vulpi_wv2_is_focused(wv.handle) != 0 }
	}

	// set_size resizes the Win32 window in logical or physical pixels.
	pub fn (wv WindowsWebView) set_size(w int, h int, logical bool) ! {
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
			C.vulpi_wv2_set_size(wv.handle, w, h, if logical { 1 } else { 0 })
		}
	}

	// set_position moves the Win32 window in logical or physical coordinates.
	pub fn (wv WindowsWebView) set_position(x int, y int, logical bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_position called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_position(wv.handle, x, y, if logical { 1 } else { 0 })
		}
	}

	// maximize maximizes the Win32 window.
	pub fn (wv WindowsWebView) maximize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: maximize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_maximize(wv.handle)
		}
	}

	// unmaximize restores a maximized Win32 window.
	pub fn (wv WindowsWebView) unmaximize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: unmaximize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_unmaximize(wv.handle)
		}
	}

	// minimize minimizes the Win32 window.
	pub fn (wv WindowsWebView) minimize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: minimize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_minimize(wv.handle)
		}
	}

	// unminimize restores a minimized Win32 window.
	pub fn (wv WindowsWebView) unminimize() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: unminimize called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_unminimize(wv.handle)
		}
	}

	// is_maximized reports whether the Win32 window is maximized.
	pub fn (wv WindowsWebView) is_maximized() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_maximized called on a closed webview'
			}
		}
		return unsafe { C.vulpi_wv2_is_maximized(wv.handle) != 0 }
	}

	// is_minimized reports whether the Win32 window is minimized.
	pub fn (wv WindowsWebView) is_minimized() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_minimized called on a closed webview'
			}
		}
		return unsafe { C.vulpi_wv2_is_minimized(wv.handle) != 0 }
	}

	// is_fullscreen reports whether the Win32 window is fullscreen.
	pub fn (wv WindowsWebView) is_fullscreen() !bool {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: is_fullscreen called on a closed webview'
			}
		}
		return unsafe { C.vulpi_wv2_is_fullscreen(wv.handle) != 0 }
	}

	// set_fullscreen toggles borderless monitor fullscreen on Win32.
	pub fn (wv WindowsWebView) set_fullscreen(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_fullscreen called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_fullscreen(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_decorations toggles Win32 window chrome borders and titlebar.
	pub fn (wv WindowsWebView) set_decorations(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_decorations called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_decorations(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_always_on_top pins or unpins the Win32 window above normal windows.
	pub fn (wv WindowsWebView) set_always_on_top(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_always_on_top called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_always_on_top(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_always_on_bottom pins or unpins the Win32 window below normal windows.
	pub fn (wv WindowsWebView) set_always_on_bottom(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_always_on_bottom called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_always_on_bottom(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_resizable toggles user resizability on the Win32 window.
	pub fn (wv WindowsWebView) set_resizable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_resizable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_resizable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_closable toggles whether the user may close the Win32 window.
	pub fn (wv WindowsWebView) set_closable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_closable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_closable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_minimizable toggles whether the Win32 window may be minimized.
	pub fn (wv WindowsWebView) set_minimizable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_minimizable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_minimizable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_maximizable toggles whether the Win32 window may be maximized.
	pub fn (wv WindowsWebView) set_maximizable(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_maximizable called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_maximizable(wv.handle, if enabled { 1 } else { 0 })
		}
	}

	// set_min_size sets minimum logical dimensions on the Win32 window (0 clears an axis).
	pub fn (wv WindowsWebView) set_min_size(w int, h int) ! {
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
			C.vulpi_wv2_set_min_size(wv.handle, i32(w), i32(h))
		}
	}

	// set_max_size sets maximum logical dimensions on the Win32 window (0 clears an axis).
	pub fn (wv WindowsWebView) set_max_size(w int, h int) ! {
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
			C.vulpi_wv2_set_max_size(wv.handle, i32(w), i32(h))
		}
	}

	// set_icon updates the Win32 window icon from file path or RGBA pixels.
	pub fn (wv WindowsWebView) set_icon(icon WindowIcon) ! {
		icon.validate()!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_icon called on a closed webview'
			}
		}
		ok := unsafe {
			if icon.rgba.len >= 4 {
				C.vulpi_wv2_set_window_icon_rgba(wv.handle, icon.rgba.data, i32(icon.width),
					i32(icon.height))
			} else {
				C.vulpi_wv2_set_window_icon_file(wv.handle, icon.path.trim_space().str)
			}
		}
		if ok == 0 {
			return BackendError{
				message: 'webview: failed to apply Win32 window icon'
			}
		}
	}

	// center centers the Win32 window on its monitor work area.
	pub fn (wv WindowsWebView) center() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: center called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_center(wv.handle)
		}
	}

	// inner_size returns the WebView2 client area size in physical pixels.
	pub fn (wv WindowsWebView) inner_size() !WindowSize {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: inner_size called on a closed webview'
			}
		}
		mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
		mut sf := 1.0
		unsafe {
			C.vulpi_wv2_get_geometry(wv.handle, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
		}
		return WindowSize{
			width:  int(iw)
			height: int(ih)
		}
	}

	// content_size returns the WebView2 client viewport size in physical pixels.
	pub fn (wv WindowsWebView) content_size() !WindowSize {
		return wv.inner_size()
	}

	// outer_size returns the Win32 window frame size in physical pixels.
	pub fn (wv WindowsWebView) outer_size() !WindowSize {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: outer_size called on a closed webview'
			}
		}
		mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
		mut sf := 1.0
		unsafe {
			C.vulpi_wv2_get_geometry(wv.handle, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
		}
		return WindowSize{
			width:  int(ow)
			height: int(oh)
		}
	}

	// outer_position returns the Win32 window frame position in physical pixels.
	pub fn (wv WindowsWebView) outer_position() !WindowPosition {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: outer_position called on a closed webview'
			}
		}
		mut iw, mut ih, mut ow, mut oh, mut ox, mut oy := i32(0), i32(0), i32(0), i32(0), i32(0), i32(0)
		mut sf := 1.0
		unsafe {
			C.vulpi_wv2_get_geometry(wv.handle, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
		}
		return WindowPosition{
			x: int(ox)
			y: int(oy)
		}
	}

	// scale_factor returns the Win32 window DPI scale factor (`dpi / 96.0`).
	pub fn (wv WindowsWebView) scale_factor() !f64 {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: scale_factor called on a closed webview'
			}
		}
		return unsafe { C.vulpi_wv2_scale_factor(wv.handle) }
	}

	// available_monitors enumerates connected Win32 display monitors.
	pub fn (wv WindowsWebView) available_monitors() ![]MonitorInfo {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: available_monitors called on a closed webview'
			}
		}
		count := int(unsafe { C.vulpi_wv2_monitor_count() })
		mut out := []MonitorInfo{cap: count}
		for i in 0 .. count {
			mut x, mut y, mut w, mut h := i32(0), i32(0), i32(0), i32(0)
			mut wx, mut wy, mut ww, mut wh := i32(0), i32(0), i32(0), i32(0)
			mut primary := i32(0)
			mut sf := 1.0
			mut buf := [128]u8{}
			ok := unsafe {
				C.vulpi_wv2_monitor_at_ex(i32(i), &x, &y, &w, &h, &wx, &wy, &ww, &wh,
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

	// primary_monitor returns the primary Win32 display monitor.
	pub fn (wv WindowsWebView) primary_monitor() !MonitorInfo {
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

	// open_devtools enables DevTools and opens the WebView2 DevTools window.
	pub fn (wv WindowsWebView) open_devtools() ! {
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
			C.vulpi_wv2_open_devtools_ex(wv.handle, 0)
		}
	}

	// gdk_backend reports `'windows'` on Windows.
	pub fn (wv WindowsWebView) gdk_backend() string {
		_ = wv
		return 'windows'
	}

	// native_window_handle returns the underlying Win32 `HWND` pointer (borrowed).
	pub fn (wv WindowsWebView) native_window_handle() voidptr {
		if wv.closed || wv.handle == unsafe { nil } {
			return unsafe { nil }
		}
		return unsafe { C.vulpi_wv2_native_window(wv.handle) }
	}

	// native_webview_handle returns the underlying `ICoreWebView2Controller*` (borrowed).
	pub fn (wv WindowsWebView) native_webview_handle() voidptr {
		if wv.closed || wv.handle == unsafe { nil } {
			return unsafe { nil }
		}
		return unsafe { C.vulpi_wv2_native_webview(wv.handle) }
	}

	// guard_status returns the runtime hardening guard status probed for this view.
	pub fn (wv WindowsWebView) guard_status() GuardStatus {
		return wv.guards
	}

	// is_visible reports whether the underlying Win32 window is currently visible.
	pub fn (wv WindowsWebView) is_visible() bool {
		if wv.closed || wv.handle == unsafe { nil } {
			return false
		}
		return unsafe { C.vulpi_wv2_is_visible(wv.handle) != 0 }
	}

	// page_generation returns the monotonically increasing page load generation counter.
	pub fn (wv WindowsWebView) page_generation() u64 {
		mut reg := unsafe { g_windows_registry }
		reg.mu.lock()
		defer { reg.mu.unlock() }
		if g := reg.guards[wv.view_id] {
			return g.page_generation
		}
		return 1
	}

	// install_content_rules activates WebView2 subresource content rule filtering.
	pub fn (wv WindowsWebView) install_content_rules(rules_json string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: install_content_rules called on a closed webview'
			}
		}
		parse_content_rules(rules_json)!
		mut reg := unsafe { g_windows_registry }
		reg.mu.lock()
		if mut guard := reg.guards[wv.view_id] {
			guard.content_rules = rules_json
		}
		reg.mu.unlock()
		active := if rules_json.trim_space() != '' { i32(1) } else { i32(0) }
		unsafe {
			C.vulpi_wv2_set_content_rules_active(wv.handle, active)
		}
		if active != 0 {
			mut p_reg := default_protocol_registry()
			for s in effective_content_rules_schemes(wv.cfg) {
				p_reg.mark_webview_scheme_ready(wv.view_id, s)
			}
			windows_eval_script_raw(wv.handle, bridge_content_rules_status_script(ContentRulesStatusEvent{
				ok: true
			}))
			if rules_cb := wv.cfg.on_content_rules_compiled {
				rules_cb(int(wv.view_id), true, '')
			}
		}
	}

	// capture_snapshot captures the live WebView2 viewport as encoded PNG or JPEG bytes.
	pub fn (wv WindowsWebView) capture_snapshot(opts SnapshotOptions) ![]u8 {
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
			C.vulpi_wv2_capture_snapshot(wv.handle, fmt_code, i32(clean.quality), &raw_ptr,
				&raw_len)
		}
		if ok == 0 || raw_ptr == unsafe { nil } || raw_len <= 0 {
			return BackendError{
				message: 'webview: WebView2 snapshot capture failed'
			}
		}
		mut out := []u8{len: int(raw_len)}
		unsafe {
			vmemcpy(out.data, raw_ptr, int(raw_len))
			C.vulpi_wv2_free_bytes(raw_ptr)
		}
		return out
	}

	// close destroys the shim handle, clears the BridgeContext registry
	// entry, and quits the message loop only on the last window. Idempotent.
	pub fn (mut wv WindowsWebView) close() {
		if wv.closed {
			return
		}
		wv.closed = true
		if wv.bridge_ctx != unsafe { nil } {
			wv.bridge_ctx.enabled = false
		}
		mut reg := unsafe { g_windows_registry }
		reg.mu.lock()
		reg.guards.delete(wv.view_id)
		reg.mu.unlock()
		default_protocol_registry().unregister_webview_schemes(wv.view_id)
		release_bridge_context(wv.view_id)
		store_menu_tree(u64(wv.handle), []MenuItem{})
		unsafe {
			if wv.handle != nil {
				C.vulpi_wv2_destroy(wv.handle)
			}
		}
		wv.handle = unsafe { nil }
		mark_window_closed(wv.view_id)
	}

	// run runs the Win32 message loop. It blocks until the last window
	// closes (`exit_on_last_window_closed`) and must be called on the main thread.
	pub fn (wv &WindowsWebView) run() {
		if wv.closed || wv.handle == nil {
			return
		}
		unsafe {
			if C.vulpi_wv2_is_closed(wv.handle) != 0 {
				return
			}
			C.vulpi_wv2_run(wv.handle)
		}
	}

	// run_tray enters the native tray loop; the handle is closed on return.
	fn (mut wv WindowsWebView) run_tray(cfg TrayConfig) ! {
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
			C.vulpi_wv2_run_tray_ex(wv.handle, cfg.icon_name.str, png_ptr,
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

	// windows_engine_version returns the installed WebView2 runtime version.
	fn windows_engine_version() ?EngineVersion {
		mut buf := [64]u8{}
		rc := unsafe { C.vulpi_wv2_runtime_version(&char(&buf[0]), 64) }
		if rc != 0 {
			return none
		}
		raw := unsafe { cstring_to_vstring(&char(&buf[0])) }
		return parse_engine_version('webview2', raw) or { return none }
	}

	// --- Wave 4 Track 1: Windows WindowPolishHost implementation ---

	// start_dragging initiates a native window move drag.
	pub fn (wv WindowsWebView) start_dragging() ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: start_dragging called on a closed webview'
			}
		}
		if unsafe { C.vulpi_wv2_start_dragging(wv.handle) } == 0 {
			return BackendError{
				message: 'webview: failed to start window drag on Windows'
			}
		}
	}

	// start_resize_dragging initiates a native window resize drag.
	pub fn (wv WindowsWebView) start_resize_dragging(dir ResizeDirection) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: start_resize_dragging called on a closed webview'
			}
		}
		if unsafe { C.vulpi_wv2_start_resize_dragging(wv.handle, i32(int(dir))) } == 0 {
			return BackendError{
				message: 'webview: failed to start resize drag on Windows'
			}
		}
	}

	// set_title_bar_style updates the native title bar style where supported.
	pub fn (wv WindowsWebView) set_title_bar_style(style TitleBarStyle) ! {
		_ = style
		return UnsupportedError{
			message: 'webview: title_bar_style is macOS-only'
		}
	}

	// set_hidden_title toggles hidden title text where supported.
	pub fn (wv WindowsWebView) set_hidden_title(hidden bool) ! {
		_ = hidden
		return UnsupportedError{
			message: 'webview: hidden_title is macOS-only'
		}
	}

	// set_traffic_light_position repositions macOS window control buttons.
	pub fn (wv WindowsWebView) set_traffic_light_position(x f64, y f64) ! {
		_ = x
		_ = y
		return UnsupportedError{
			message: 'webview: traffic_light_position is macOS-only'
		}
	}

	// theme returns the resolved window color scheme (light or dark).
	pub fn (wv WindowsWebView) theme() !WindowTheme {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: theme called on a closed webview'
			}
		}
		code := unsafe { C.vulpi_wv2_get_theme(wv.handle) }
		return if code == 2 { WindowTheme.dark } else { WindowTheme.light }
	}

	// set_theme forces light/dark theme or reverts to system appearance.
	pub fn (wv WindowsWebView) set_theme(t WindowTheme) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_theme called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_theme(wv.handle, i32(int(t)))
		}
	}

	// set_progress_bar updates the taskbar or dock progress indicator.
	pub fn (wv WindowsWebView) set_progress_bar(state ProgressBarState) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_progress_bar called on a closed webview'
			}
		}
		if unsafe {
			C.vulpi_wv2_set_progress_bar(wv.handle, i32(int(state.status)), i32(state.progress))
		} == 0 {
			return BackendError{
				message: 'webview: failed to update Windows taskbar progress bar'
			}
		}
	}

	// set_badge_count sets or clears the numeric taskbar/dock badge.
	pub fn (wv WindowsWebView) set_badge_count(count ?int) ! {
		_ = count
		return UnsupportedError{
			message: 'webview: set_badge_count is unsupported on Windows (use set_overlay_icon)'
		}
	}

	// set_badge_label sets or clears the text dock badge label.
	pub fn (wv WindowsWebView) set_badge_label(label ?string) ! {
		_ = label
		return UnsupportedError{
			message: 'webview: set_badge_label is macOS-only'
		}
	}

	// set_overlay_icon sets or clears the Windows taskbar overlay icon.
	pub fn (wv WindowsWebView) set_overlay_icon(icon ?WindowIcon) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_overlay_icon called on a closed webview'
			}
		}
		if ic := icon {
			if ic.rgba.len >= 4 && ic.width > 0 && ic.height > 0 {
				if unsafe {
					C.vulpi_wv2_set_overlay_icon_rgba(wv.handle, ic.rgba.data, i32(ic.width),
						i32(ic.height))
				} == 0 {
					return BackendError{
						message: 'webview: failed to set RGBA taskbar overlay icon on Windows'
					}
				}
				return
			}
			if ic.path.trim_space() != '' {
				if unsafe { C.vulpi_wv2_set_overlay_icon_file(wv.handle, ic.path.trim_space().str) } == 0 {
					return BackendError{
						message: 'webview: failed to load taskbar overlay icon from "${ic.path}"'
					}
				}
				return
			}
		}
		unsafe {
			C.vulpi_wv2_clear_overlay_icon(wv.handle)
		}
	}

	// request_user_attention requests or cancels OS user attention.
	pub fn (wv WindowsWebView) request_user_attention(kind AttentionType) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: request_user_attention called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_request_user_attention(wv.handle, i32(int(kind)))
		}
	}

	// set_skip_taskbar hides or shows the window in the OS taskbar.
	pub fn (wv WindowsWebView) set_skip_taskbar(skip bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_skip_taskbar called on a closed webview'
			}
		}
		if unsafe { C.vulpi_wv2_set_skip_taskbar(wv.handle, if skip { i32(1) } else { i32(0) }) } == 0 {
			return BackendError{
				message: 'webview: failed to update taskbar visibility on Windows'
			}
		}
	}

	// set_effects applies or clears native window backdrop/vibrancy effects.
	pub fn (wv WindowsWebView) set_effects(cfg WindowEffectsConfig) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_effects called on a closed webview'
			}
		}
		rc := unsafe { C.vulpi_wv2_set_effects(wv.handle, i32(int(cfg.effect))) }
		if rc == -1 {
			return UnsupportedError{
				message: 'webview: requested window effect is unsupported on Windows'
			}
		}
		if rc == 0 {
			return BackendError{
				message: 'webview: DWM backdrop effect requires Windows 11 22H2 or later'
			}
		}
	}

	// set_content_protected toggles screen-capture exclusion on the window.
	pub fn (wv WindowsWebView) set_content_protected(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_content_protected called on a closed webview'
			}
		}
		if unsafe {
			C.vulpi_wv2_set_content_protected(wv.handle, if enabled { i32(1) } else { i32(0) })
		} == 0 {
			return BackendError{
				message: 'webview: SetWindowDisplayAffinity failed on Windows'
			}
		}
	}

	// set_background_color updates the native window and webview background color.
	pub fn (wv WindowsWebView) set_background_color(color RgbaColor) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_background_color called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_background_color(wv.handle, i32(color.r), i32(color.g),
				i32(color.b), i32(color.a))
		}
	}

	// set_cursor_icon sets the window cursor icon.
	pub fn (wv WindowsWebView) set_cursor_icon(icon string) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_icon called on a closed webview'
			}
		}
		norm := normalize_cursor_icon(icon)!
		unsafe {
			C.vulpi_wv2_set_cursor_icon(wv.handle, norm.str)
		}
	}

	// set_cursor_visible hides or shows the cursor over the window.
	pub fn (wv WindowsWebView) set_cursor_visible(visible bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_visible called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_cursor_visible(wv.handle, if visible { i32(1) } else { i32(0) })
		}
	}

	// set_cursor_position warps the cursor relative to the window.
	pub fn (wv WindowsWebView) set_cursor_position(x f64, y f64, logical bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_position called on a closed webview'
			}
		}
		if unsafe {
			C.vulpi_wv2_set_cursor_position(wv.handle, x, y, if logical { i32(1) } else { i32(0) })
		} == 0 {
			return BackendError{
				message: 'webview: SetCursorPos failed on Windows'
			}
		}
	}

	// set_cursor_grab confines or releases the cursor within the window.
	pub fn (wv WindowsWebView) set_cursor_grab(grab bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_cursor_grab called on a closed webview'
			}
		}
		if unsafe { C.vulpi_wv2_set_cursor_grab(wv.handle, if grab { i32(1) } else { i32(0) }) } == 0 {
			return BackendError{
				message: 'webview: ClipCursor failed on Windows'
			}
		}
	}

	// set_ignore_cursor_events toggles click-through pointer passthrough.
	pub fn (wv WindowsWebView) set_ignore_cursor_events(ignore bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_ignore_cursor_events called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_ignore_cursor_events(wv.handle, if ignore { i32(1) } else { i32(0) })
		}
	}

	// set_visible_on_all_workspaces pins or unpins the window across workspaces.
	pub fn (wv WindowsWebView) set_visible_on_all_workspaces(visible bool) ! {
		_ = visible
		return UnsupportedError{
			message: 'webview: set_visible_on_all_workspaces is unsupported on Windows'
		}
	}

	// set_shadow toggles the native OS window drop shadow.
	pub fn (wv WindowsWebView) set_shadow(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_shadow called on a closed webview'
			}
		}
		unsafe {
			C.vulpi_wv2_set_shadow(wv.handle, if enabled { i32(1) } else { i32(0) })
		}
	}

	// set_simple_fullscreen toggles macOS borderless simple fullscreen.
	pub fn (wv WindowsWebView) set_simple_fullscreen(enabled bool) ! {
		_ = enabled
		return UnsupportedError{
			message: 'webview: set_simple_fullscreen is macOS-only'
		}
	}

	// --- Wave 5 Track 1 (#266-#269): Windows WebView2 Implementations ---

	fn on_windows_cookies_cb(op_id u64, json_c &char, err_c &char) {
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

	fn on_windows_void_cb(op_id u64, err_c &char) {
		cb := take_void_cb(op_id) or { return }
		err_msg := if err_c != unsafe { nil } { unsafe { err_c.vstring().clone() } } else { '' }
		cb(err_msg)
	}

	fn on_windows_download_decide(user_data voidptr, dl_id_c &char, url_c &char,
		suggested_c &char, source_uri_c &char, dest_buf &char, dest_cap i32) i32 {
		if user_data == unsafe { nil } {
			return 0
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_windows_registry }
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

	fn on_windows_download_progress(user_data voidptr, dl_id_c &char, url_c &char,
		dest_c &char, received u64, total u64) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_windows_registry }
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

	fn on_windows_download_finished(user_data voidptr, dl_id_c &char, url_c &char,
		dest_c &char, success i32, err_c &char) {
		if user_data == unsafe { nil } {
			return
		}
		ctx := &BridgeContext(user_data)
		mut reg := unsafe { g_windows_registry }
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

	// set_zoom sets the WebView2 zoom scale factor.
	pub fn (wv WindowsWebView) set_zoom(factor f64) ! {
		validated := validate_zoom_factor(factor)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_zoom called on a closed webview'
			}
		}
		unsafe { C.vulpi_wv2_set_zoom(wv.handle, validated) }
	}

	// zoom returns the current WebView2 zoom scale factor.
	pub fn (wv WindowsWebView) zoom() !f64 {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: zoom called on a closed webview'
			}
		}
		return unsafe { C.vulpi_wv2_get_zoom(wv.handle) }
	}

	// set_zoom_hotkeys_enabled toggles WebView2 zoom keyboard/scroll controls.
	pub fn (wv WindowsWebView) set_zoom_hotkeys_enabled(enabled bool) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_zoom_hotkeys_enabled called on a closed webview'
			}
		}
		unsafe { C.vulpi_wv2_set_zoom_hotkeys(wv.handle, if enabled { i32(1) } else { i32(0) }) }
	}

	// set_user_agent updates the WebView2 User-Agent setting.
	pub fn (wv WindowsWebView) set_user_agent(user_agent string) ! {
		validated := validate_user_agent(user_agent)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: set_user_agent called on a closed webview'
			}
		}
		unsafe { C.vulpi_wv2_set_user_agent(wv.handle, validated.str) }
	}

	// add_initialization_script registers a WebView2 document-created script strictly after the bridge.
	pub fn (wv WindowsWebView) add_initialization_script(script InitScript) ! {
		validate_init_script(script)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: add_initialization_script called on a closed webview'
			}
		}
		wrapped := wrap_init_script_for_frame(script, false)
		unsafe { C.vulpi_wv2_add_init_script(wv.handle, wrapped.str) }
	}

	// cookies_async retrieves all cookies in `ICoreWebView2CookieManager`.
	pub fn (wv WindowsWebView) cookies_async(cb CookiesCallback) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: cookies_async called on a closed webview'
			}
		}
		op_id := register_cookies_cb(cb)
		if unsafe {
			C.vulpi_wv2_cookies_get_for_url(wv.handle, c'', op_id, voidptr(on_windows_cookies_cb))
		} == 0 {
			_ = take_cookies_cb(op_id)
			return BackendError{
				message: 'webview: ICoreWebView2CookieManager unavailable'
			}
		}
	}

	// cookies_for_url_async retrieves cookies matching `url` in `ICoreWebView2CookieManager`.
	pub fn (wv WindowsWebView) cookies_for_url_async(url string, cb CookiesCallback) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: cookies_for_url_async called on a closed webview'
			}
		}
		op_id := register_cookies_cb(cb)
		if unsafe {
			C.vulpi_wv2_cookies_get_for_url(wv.handle, url.str, op_id,
				voidptr(on_windows_cookies_cb))
		} == 0 {
			_ = take_cookies_cb(op_id)
			return BackendError{
				message: 'webview: ICoreWebView2CookieManager unavailable'
			}
		}
	}

	// set_cookie_async adds or updates `cookie` in `ICoreWebView2CookieManager`.
	pub fn (wv WindowsWebView) set_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) ! {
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
			C.vulpi_wv2_cookie_set(wv.handle, cookie.name.str, cookie.value.str, cookie.domain.str,
				c_path.str, if cookie.http_only { i32(1) } else { i32(0) }, if cookie.secure {
					i32(1)
				} else {
					i32(0)
				}, ss.str, cookie.expires, op_id, voidptr(on_windows_void_cb))
		} == 0 {
			_ = take_void_cb(op_id)
			return BackendError{
				message: 'webview: failed to set cookie on ICoreWebView2CookieManager'
			}
		}
	}

	// delete_cookie_async deletes `cookie` from `ICoreWebView2CookieManager`.
	pub fn (wv WindowsWebView) delete_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) ! {
		validate_webview_cookie(cookie)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: delete_cookie_async called on a closed webview'
			}
		}
		op_id := register_void_cb(cb)
		c_path := if cookie.path.trim_space() != '' { cookie.path.trim_space() } else { '/' }
		if unsafe {
			C.vulpi_wv2_cookie_delete(wv.handle, cookie.name.str, cookie.domain.str, c_path.str,
				op_id, voidptr(on_windows_void_cb))
		} == 0 {
			_ = take_void_cb(op_id)
			return BackendError{
				message: 'webview: failed to delete cookie on ICoreWebView2CookieManager'
			}
		}
	}

	// clear_all_browsing_data_async clears cookies, cache, localStorage, and IndexedDB.
	pub fn (wv WindowsWebView) clear_all_browsing_data_async(cb VoidAsyncCallback) ! {
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: clear_all_browsing_data_async called on a closed webview'
			}
		}
		op_id := register_void_cb(cb)
		if unsafe {
			C.vulpi_wv2_clear_browsing_data(wv.handle, op_id, voidptr(on_windows_void_cb))
		} == 0 {
			_ = take_void_cb(op_id)
			return BackendError{
				message: 'webview: ICoreWebView2Profile2 ClearBrowsingDataAll unavailable'
			}
		}
	}

	fn windows_child_eval_raw(child_ptr voidptr, script string) {
		if child_ptr == unsafe { nil } || script == '' {
			return
		}
		unsafe { C.vulpi_wv2_child_eval(child_ptr, script.str) }
	}

	fn on_windows_child_message(user_data voidptr, c_text &char, c_source_url &char, c_top_url &char) {
		unsafe {
			if user_data == nil || c_text == nil {
				return
			}
			ctx := &BridgeContext(user_data)
			if ctx == nil || !ctx.enabled || ctx.view == nil {
				return
			}
			raw := c_text.vstring_literal()
			source_url := if c_source_url != nil { c_source_url.vstring_literal() } else { '' }
			top_url := if c_top_url != nil { c_top_url.vstring_literal() } else { '' }
			inner_raw, sender_origin := unwrap_windows_bridge_message(raw, ctx.frame_token,
				source_url, top_url, ctx.allow_subframe_origins) or { return }
			script := handle_bridge_context_message(ctx, inner_raw, sender_origin)
			if script != '' {
				C.vulpi_wv2_child_eval(ctx.view, script.str)
			}
		}
	}

	// WindowsChildWebView is a positioned WebView2 child controller embedded in
	// a host Win32 `HWND` with its own bridge and capability set (#269).
	@[heap]
	pub struct WindowsChildWebView {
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
	pub fn (c WindowsChildWebView) id() u64 {
		return c.child_id
	}

	// label returns the child webview label.
	pub fn (c WindowsChildWebView) label() string {
		return c.lbl
	}

	// navigate loads `url` in this child webview.
	pub fn (c WindowsChildWebView) navigate(url string) ! {
		validate_url_with_schemes(url, c.cfg.custom_schemes)!
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe { C.vulpi_wv2_child_navigate(c.child_handle, url.str) }
	}

	// eval evaluates `js` in this child webview.
	pub fn (c WindowsChildWebView) eval(js string) ! {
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
		unsafe { C.vulpi_wv2_child_eval(c.child_handle, js.str) }
	}

	// set_bounds updates this child webview's logical bounds inside the host window.
	pub fn (mut c WindowsChildWebView) set_bounds(bounds WebviewBounds) ! {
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
			C.vulpi_wv2_child_set_bounds(c.child_handle, bounds.x, bounds.y, bounds.width,
				bounds.height)
		}
	}

	// bounds returns this child webview's current bounds.
	pub fn (c WindowsChildWebView) bounds() WebviewBounds {
		return c.cur_bounds
	}

	// set_auto_resize updates how this child webview adapts on host window resize.
	pub fn (mut c WindowsChildWebView) set_auto_resize(auto_resize AutoResizeConfig) ! {
		c.auto_resize_cfg = auto_resize
	}

	// focus moves keyboard focus to this child webview.
	pub fn (c WindowsChildWebView) focus() ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe { C.vulpi_wv2_child_focus(c.child_handle) }
	}

	// is_focused reports whether this child webview currently holds focus.
	pub fn (c WindowsChildWebView) is_focused() bool {
		if c.closed || c.child_handle == unsafe { nil } {
			return false
		}
		return unsafe { C.vulpi_wv2_child_is_focused(c.child_handle) != 0 }
	}

	// set_visible shows or hides this child webview.
	pub fn (mut c WindowsChildWebView) set_visible(visible bool) ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		c.vis = visible
		unsafe {
			C.vulpi_wv2_child_set_visible(c.child_handle, if visible { i32(1) } else { i32(0) })
		}
	}

	// is_visible reports whether this child webview is visible.
	pub fn (c WindowsChildWebView) is_visible() bool {
		return !c.closed && c.vis
	}

	// set_zoom updates this child webview's zoom scale factor.
	pub fn (c WindowsChildWebView) set_zoom(factor f64) ! {
		validated := validate_zoom_factor(factor)!
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe { C.vulpi_wv2_child_set_zoom(c.child_handle, validated) }
	}

	// zoom returns this child webview's zoom scale factor.
	pub fn (c WindowsChildWebView) zoom() !f64 {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		return unsafe { C.vulpi_wv2_child_get_zoom(c.child_handle) }
	}

	// set_background_color updates this child webview's background color.
	pub fn (c WindowsChildWebView) set_background_color(color RgbaColor) ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		unsafe {
			C.vulpi_wv2_child_set_background_color(c.child_handle, i32(color.r), i32(color.g),
				i32(color.b), i32(color.a))
		}
	}

	// emit dispatches an event to JS listeners inside this child webview.
	pub fn (c WindowsChildWebView) emit(event string, payload_json string) ! {
		assert_main_thread()!
		if c.closed || c.child_handle == unsafe { nil } {
			return BackendError{
				message: 'webview: child webview "${c.lbl}" is closed'
			}
		}
		windows_child_eval_raw(c.child_handle, bridge_emit_script(event, payload_json))
	}

	// close destroys only this child webview, leaving the host window and siblings running.
	pub fn (mut c WindowsChildWebView) close() ! {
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
		mut reg := unsafe { g_windows_registry }
		reg.mu.lock()
		if mut g := reg.guards[c.parent_view_id] {
			g.children.delete(c.lbl)
		}
		reg.mu.unlock()
		if c.child_handle != unsafe { nil } {
			unsafe { C.vulpi_wv2_child_destroy(c.child_handle) }
			c.child_handle = unsafe { nil }
		}
	}

	fn windows_resize_children_for_window(parent_view_id u64, width int, height int) {
		if width <= 0 || height <= 0 {
			return
		}
		new_win := WindowSize{
			width:  width
			height: height
		}
		mut reg := unsafe { g_windows_registry }
		reg.mu.lock()
		mut g := reg.guards[parent_view_id] or {
			reg.mu.unlock()
			return
		}
		g.win_size = new_win
		mut kids := []&WindowsChildWebView{cap: g.children.len}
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
				C.vulpi_wv2_child_set_bounds(k.child_handle, nb.x, nb.y, nb.width, nb.height)
			}
		}
	}

	// add_child_webview embeds a positioned child WebView2 controller inside this host HWND (#269).
	pub fn (mut wv WindowsWebView) add_child_webview(cfg ChildWebviewConfig, mut router ipc.Router, origin string) !ChildWebview {
		validate_child_webview_config(cfg)!
		assert_main_thread()!
		if wv.closed || wv.handle == nil {
			return BackendError{
				message: 'webview: add_child_webview called on a closed host window'
			}
		}
		lbl := cfg.label.trim_space()
		mut reg := unsafe { g_windows_registry }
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
			eval_script_fn:      windows_child_eval_raw
			frame_token:         token
			require_frame_token: true
		}
		retain_bridge_context(child_id, bctx)
		combined := wrap_windows_bridge_script(bridge_script_for_config(child_wv_cfg), token, false)
		schemes_csv := merge_custom_schemes(child_wv_cfg).join(',')
		ch := unsafe {
			C.vulpi_wv2_child_create(wv.handle, cfg.bounds.x, cfg.bounds.y, cfg.bounds.width,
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
				}, cfg.data_store_identifier.trim_space().str, cfg.user_agent.trim_space().str,
				cfg.zoom, if cfg.zoom_hotkeys_enabled { i32(1) } else { i32(0) }, combined.str,
				schemes_csv.str, if cfg.debug { i32(1) } else { i32(0) }, i32(limit),
				voidptr(on_windows_child_message), nil, voidptr(bctx), i32(10000))
		}
		if ch == unsafe { nil } {
			release_bridge_context(child_id)
			_ = mark_window_closed(child_id)
			return BackendError{
				message: 'webview: failed to create child WebView2 controller'
			}
		}
		bctx.view = ch
		for s in cfg.initialization_scripts {
			wrapped := wrap_init_script_for_frame(s, false)
			unsafe { C.vulpi_wv2_child_add_init_script(ch, wrapped.str) }
		}
		child := &WindowsChildWebView{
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
			unsafe { C.vulpi_wv2_child_navigate(ch, cfg.url.str) }
		}
		return ChildWebview(child)
	}

	// child_webviews returns all open child webviews attached to this host window.
	pub fn (mut wv WindowsWebView) child_webviews() []ChildWebview {
		mut reg := unsafe { g_windows_registry }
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
	pub fn (mut wv WindowsWebView) remove_child_webview(label string) ! {
		lbl := label.trim_space()
		mut reg := unsafe { g_windows_registry }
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
	pub fn (mut wv WindowsWebView) focus_child_webview(label string) ! {
		assert_main_thread()!
		lbl := label.trim_space()
		if lbl == '' {
			unsafe { C.vulpi_wv2_focus_primary_webview(wv.handle) }
			return
		}
		mut reg := unsafe { g_windows_registry }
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
