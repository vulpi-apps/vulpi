// Windows C FFI declarations for vulpi.webview (WebView2).
//
// This file is the only Windows place that declares C symbols. The
// real C++/COM implementation lives in webview_windows_shim.cpp and
// is precompiled to webview_windows_shim.o by CI before any V build
// (ADR 0007 step 0 verdict: prebuilt C++ object + `-cc gcc`, never
// tcc).
module webview

$if windows {
	#flag windows @VMODROOT/webview_windows_shim.o
	#flag windows -lstdc++
	#flag windows -lole32 -loleaut32 -luuid -luser32 -lgdi32 -lshell32 -lversion -lshlwapi -ladvapi32
	#include "@VMODROOT/webview_windows_shim.h"

	// vulpi_wv2_init_dispatcher initializes the message-only dispatcher HWND.
	fn C.vulpi_wv2_init_dispatcher()

	// vulpi_wv2_scheme_request_headers iterates incoming HTTP headers on a request.
	fn C.vulpi_wv2_scheme_request_headers(req_ctx voidptr, cb voidptr, ctx voidptr)

	// vulpi_wv2_scheme_request_frame_info extracts frame kind and Origin header.
	fn C.vulpi_wv2_scheme_request_frame_info(req_ctx voidptr, out_frame_kind &i32, origin_buf &char, origin_cap i32)

	// vulpi_wv2_scheme_request_body copies incoming request body bytes (`vulpi_wv2_free_bytes`).
	fn C.vulpi_wv2_scheme_request_body(req_ctx voidptr, out_len &i32) voidptr

	// vulpi_wv2_scheme_request_body_status reports body overflow or stream read errors.
	fn C.vulpi_wv2_scheme_request_body_status(req_ctx voidptr, out_too_large &i32, out_read_error &i32)

	// vulpi_wv2_scheme_reply completes a WebResourceRequested event (sync or async deferral).
	fn C.vulpi_wv2_scheme_reply(req_ctx voidptr, status i32, reason &char, mime_type &char, headers_block &char, file_path &char, range_start u64, range_end u64, is_partial i32, body voidptr, body_len i32)

	// vulpi_wv2_create builds the Win32 window and WebView2 controller.
	fn C.vulpi_wv2_create(title &char, width i32, height i32, adapter_and_bridge_script &char, user_data_folder &char, app_id &char, custom_schemes_csv &char, min_width i32, min_height i32, resizable i32, drag_drop_enabled i32, debug i32, visible i32, exit_on_last i32, automation i32, disable_preconnect i32, disable_webrtc i32, has_content_rules i32, max_payload_bytes i32, callback voidptr, scheme_cb voidptr, nav_cb voidptr, rule_cb voidptr, geo_cb voidptr, dnd_cb voidptr, ctx voidptr, timeout_ms i32, out_hresult &i32) voidptr

	// C.VulpiWindowOptions mirrors `VulpiWindowOptions` in `window_options_native.h`.
	pub struct C.VulpiWindowOptions {
	pub mut:
		min_width                  i32
		min_height                 i32
		max_width                  i32
		max_height                 i32
		x                          i32
		y                          i32
		has_position               i32
		center                     i32
		resizable                  i32
		decorations                i32
		transparent                i32
		always_on_top              i32
		always_on_bottom           i32
		maximized                  i32
		fullscreen                 i32
		focused                    i32
		closable                   i32
		minimizable                i32
		maximizable                i32
		custom_titlebar            i32
		autoplay                   i32
		element_fullscreen         i32
		parent_window              voidptr
		title_bar_style            i32
		hidden_title               i32
		has_traffic_light_position i32
		traffic_light_x            f64
		traffic_light_y            f64
		has_background_color       i32
		bg_r                       i32
		bg_g                       i32
		bg_b                       i32
		bg_a                       i32
		content_protected          i32
		has_shadow                 i32
		shadow_enabled             i32
		skip_taskbar               i32
		visible_on_all_workspaces  i32
		effect                     i32
		effect_radius              f64
		theme                      i32
		zoom                       f64
		zoom_hotkeys_enabled       i32
		incognito                  i32
		user_agent                 &char = unsafe { nil }
		proxy_url                  &char = unsafe { nil }
		data_store_identifier      &char = unsafe { nil }
	}

	// vulpi_wv2_create_with_options builds the Win32 window and WebView2 controller with full options.
	fn C.vulpi_wv2_create_with_options(title &char, width i32, height i32, adapter_and_bridge_script &char, user_data_folder &char, app_id &char, custom_schemes_csv &char, opts &C.VulpiWindowOptions, drag_drop_enabled i32, debug i32, allow_devtools_release i32, visible i32, exit_on_last i32, automation i32, disable_preconnect i32, disable_webrtc i32, has_content_rules i32, graceful_signal_quit i32, max_payload_bytes i32, callback voidptr, oversize_cb voidptr, scheme_cb voidptr, nav_cb voidptr, page_load_cb voidptr, close_cb voidptr, rule_cb voidptr, geo_cb voidptr, dnd_cb voidptr, harden_mask_out &i32, ctx voidptr, timeout_ms i32, out_hresult &i32) voidptr

	// vulpi_wv2_create_ex builds the Win32 window and WebView2 controller with extended hooks.
	fn C.vulpi_wv2_create_ex(title &char, width i32, height i32, adapter_and_bridge_script &char, user_data_folder &char, app_id &char, custom_schemes_csv &char, min_width i32, min_height i32, resizable i32, drag_drop_enabled i32, debug i32, allow_devtools_release i32, visible i32, exit_on_last i32, automation i32, disable_preconnect i32, disable_webrtc i32, has_content_rules i32, graceful_signal_quit i32, max_payload_bytes i32, callback voidptr, oversize_cb voidptr, scheme_cb voidptr, nav_cb voidptr, page_load_cb voidptr, close_cb voidptr, rule_cb voidptr, geo_cb voidptr, dnd_cb voidptr, harden_mask_out &i32, ctx voidptr, timeout_ms i32, out_hresult &i32) voidptr

	// vulpi_wv2_set_content_rules_active toggles WebView2 subresource content rule checks.
	fn C.vulpi_wv2_set_content_rules_active(handle voidptr, active i32)

	// vulpi_wv2_set_lifecycle_callbacks registers navigation failure and process failed callbacks.
	fn C.vulpi_wv2_set_lifecycle_callbacks(handle voidptr, load_failed_cb voidptr, process_term_cb voidptr)

	// vulpi_wv2_set_payload_limit_hooks updates the max payload ceiling and per-command URI body limit callback.
	fn C.vulpi_wv2_set_payload_limit_hooks(handle voidptr, max_payload_bytes i32, body_limit_cb voidptr)

	// vulpi_wv2_set_devtools_shortcut toggles Ctrl+Shift+I devtools shortcut in non-release builds.
	fn C.vulpi_wv2_set_devtools_shortcut(handle voidptr, enabled i32)

	// vulpi_wv2_schedule_show_fallback schedules auto-show of a hidden window after `timeout_ms`.
	fn C.vulpi_wv2_schedule_show_fallback(handle voidptr, timeout_ms i32)

	// vulpi_wv2_destroy closes the controller/window and releases the handle.
	fn C.vulpi_wv2_destroy(handle voidptr)

	// vulpi_wv2_navigate loads `url` (UTF-8, copied synchronously).
	fn C.vulpi_wv2_navigate(handle voidptr, url &char)

	// vulpi_wv2_load_html loads raw UTF-8 HTML via NavigateToString.
	fn C.vulpi_wv2_load_html(handle voidptr, html &char)

	// vulpi_wv2_eval evaluates `script` (UTF-8) fire-and-forget via ExecuteScript.
	fn C.vulpi_wv2_eval(handle voidptr, script &char)

	// vulpi_wv2_eval_result evaluates `script` and invokes `cb` with result/error.
	fn C.vulpi_wv2_eval_result(handle voidptr, script &char, cb voidptr, eval_id u64)

	// vulpi_wv2_set_title sets the window title (UTF-8, copied).
	fn C.vulpi_wv2_set_title(handle voidptr, title &char)

	// vulpi_wv2_show shows the window and WebView2 controller.
	fn C.vulpi_wv2_show(handle voidptr)

	// vulpi_wv2_hide hides the window and WebView2 controller.
	fn C.vulpi_wv2_hide(handle voidptr)

	// vulpi_wv2_focus focuses the window.
	fn C.vulpi_wv2_focus(handle voidptr)

	// vulpi_wv2_is_focused reports whether the window holds focus (1/0).
	fn C.vulpi_wv2_is_focused(handle voidptr) i32

	// vulpi_wv2_scale_factor returns the window DPI scale factor.
	fn C.vulpi_wv2_scale_factor(handle voidptr) f64

	// vulpi_wv2_set_size resizes the window in logical or physical pixels.
	fn C.vulpi_wv2_set_size(handle voidptr, w i32, h i32, logical i32)

	// vulpi_wv2_set_position moves the window in logical or physical coordinates.
	fn C.vulpi_wv2_set_position(handle voidptr, x i32, y i32, logical i32)

	// vulpi_wv2_maximize maximizes the window.
	fn C.vulpi_wv2_maximize(handle voidptr)

	// vulpi_wv2_unmaximize restores a maximized window.
	fn C.vulpi_wv2_unmaximize(handle voidptr)

	// vulpi_wv2_minimize minimizes the window.
	fn C.vulpi_wv2_minimize(handle voidptr)

	// vulpi_wv2_unminimize restores a minimized window.
	fn C.vulpi_wv2_unminimize(handle voidptr)

	// vulpi_wv2_is_maximized reports whether the window is maximized (1/0).
	fn C.vulpi_wv2_is_maximized(handle voidptr) i32

	// vulpi_wv2_is_minimized reports whether the window is minimized (1/0).
	fn C.vulpi_wv2_is_minimized(handle voidptr) i32

	// vulpi_wv2_is_fullscreen reports whether the window is fullscreen (1/0).
	fn C.vulpi_wv2_is_fullscreen(handle voidptr) i32

	// vulpi_wv2_set_fullscreen toggles borderless monitor fullscreen.
	fn C.vulpi_wv2_set_fullscreen(handle voidptr, enabled i32)

	// vulpi_wv2_set_decorations toggles Win32 window chrome borders and caption.
	fn C.vulpi_wv2_set_decorations(handle voidptr, enabled i32)

	// vulpi_wv2_set_always_on_top pins or unpins the Win32 window above normal windows.
	fn C.vulpi_wv2_set_always_on_top(handle voidptr, enabled i32)

	// vulpi_wv2_set_always_on_bottom pins or unpins the Win32 window below normal windows.
	fn C.vulpi_wv2_set_always_on_bottom(handle voidptr, enabled i32)

	// vulpi_wv2_set_resizable toggles WS_THICKFRAME resizability.
	fn C.vulpi_wv2_set_resizable(handle voidptr, enabled i32)

	// vulpi_wv2_set_closable toggles SC_CLOSE and user close veto.
	fn C.vulpi_wv2_set_closable(handle voidptr, enabled i32)

	// vulpi_wv2_set_minimizable toggles WS_MINIMIZEBOX.
	fn C.vulpi_wv2_set_minimizable(handle voidptr, enabled i32)

	// vulpi_wv2_set_maximizable toggles WS_MAXIMIZEBOX.
	fn C.vulpi_wv2_set_maximizable(handle voidptr, enabled i32)

	// vulpi_wv2_set_min_size updates WM_GETMINMAXINFO minimum dimensions.
	fn C.vulpi_wv2_set_min_size(handle voidptr, w i32, h i32)

	// vulpi_wv2_set_max_size updates WM_GETMINMAXINFO maximum dimensions.
	fn C.vulpi_wv2_set_max_size(handle voidptr, w i32, h i32)

	// vulpi_wv2_center centers the Win32 window on its monitor work area.
	fn C.vulpi_wv2_center(handle voidptr)

	// vulpi_wv2_get_geometry reads client size, frame size, position, and scale factor.
	fn C.vulpi_wv2_get_geometry(handle voidptr, inner_w &i32, inner_h &i32, outer_w &i32, outer_h &i32, outer_x &i32, outer_y &i32, out_scale &f64)

	// vulpi_wv2_monitor_count returns the number of Win32 monitors.
	fn C.vulpi_wv2_monitor_count() i32

	// vulpi_wv2_monitor_at reads monitor metadata at index `idx`.
	fn C.vulpi_wv2_monitor_at(idx i32, x &i32, y &i32, w &i32, h &i32, scale &f64, is_primary &i32, name_buf &char, name_cap i32) i32

	// vulpi_wv2_monitor_at_ex reads monitor geometry and work area metadata at index `idx`.
	fn C.vulpi_wv2_monitor_at_ex(idx i32, x &i32, y &i32, w &i32, h &i32, wx &i32, wy &i32, ww &i32, wh &i32, scale &f64, is_primary &i32, name_buf &char, name_cap i32) i32

	// vulpi_wv2_open_devtools opens WebView2 DevTools.
	fn C.vulpi_wv2_open_devtools(handle voidptr)

	// vulpi_wv2_open_devtools_ex opens WebView2 DevTools honoring `allow_in_release`.
	fn C.vulpi_wv2_open_devtools_ex(handle voidptr, allow_in_release i32)

	// vulpi_wv2_native_window returns the underlying Win32 HWND.
	fn C.vulpi_wv2_native_window(handle voidptr) voidptr

	// vulpi_wv2_native_webview returns the underlying ICoreWebView2Controller*.
	fn C.vulpi_wv2_native_webview(handle voidptr) voidptr

	// vulpi_wv2_is_visible reports whether the Win32 window is visible (1/0).
	fn C.vulpi_wv2_is_visible(handle voidptr) i32

	// vulpi_wv2_set_window_icon_file sets window icons from an ICO path.
	fn C.vulpi_wv2_set_window_icon_file(handle voidptr, path &char) i32

	// vulpi_wv2_set_window_icon_rgba sets window icons from RGBA pixels.
	fn C.vulpi_wv2_set_window_icon_rgba(handle voidptr, rgba &u8, w i32, h i32) i32

	// vulpi_wv2_set_menu_hooks registers check-toggle sync callback and popup closed script.
	fn C.vulpi_wv2_set_menu_hooks(handle voidptr, check_fn voidptr, check_ctx voidptr, closed_script &char)

	// vulpi_wv2_menu_set_action_cb registers the V-side native menu action callback.
	fn C.vulpi_wv2_menu_set_action_cb(cb voidptr)

	// vulpi_wv2_is_closed reports the handle closed flag (1/0).
	fn C.vulpi_wv2_is_closed(handle voidptr) i32

	// vulpi_wv2_run runs the Win32 message loop until close.
	fn C.vulpi_wv2_run(handle voidptr)

	// vulpi_wv2_menu_set installs or clears the Win32 menu bar.
	fn C.vulpi_wv2_menu_set(handle voidptr, entries voidptr, count i32) i32

	// vulpi_wv2_menu_update_item_enabled updates a Win32 menu item's enabled state in-place.
	fn C.vulpi_wv2_menu_update_item_enabled(handle voidptr, id &char, enabled i32) i32

	// vulpi_wv2_menu_update_item_checked updates a Win32 menu item's check state in-place.
	fn C.vulpi_wv2_menu_update_item_checked(handle voidptr, id &char, checked i32) i32

	// vulpi_wv2_menu_update_item_accelerator updates a Win32 menu item's shortcut label and HACCEL in-place.
	fn C.vulpi_wv2_menu_update_item_accelerator(handle voidptr, id &char, accel &char) i32

	// vulpi_wv2_menu_update_accelerators atomically updates multiple Win32 menu shortcuts in-place.
	fn C.vulpi_wv2_menu_update_accelerators(handle voidptr, ids &&char, accels &&char, count i32) i32

	// vulpi_wv2_menu_popup queues a Win32 context menu at the pointer.
	fn C.vulpi_wv2_menu_popup(handle voidptr, entries voidptr, count i32) i32

	// vulpi_wv2_menu_popup_at queues a Win32 context menu at optional coordinates `(x, y)`.
	fn C.vulpi_wv2_menu_popup_at(handle voidptr, entries voidptr, count i32, has_pos i32, x f64, y f64, closed_script &char) i32

	// vulpi_wv2_run_tray runs the native tray loop; 0 means setup failed.
	fn C.vulpi_wv2_run_tray(handle voidptr, icon_name &char, tooltip &char) i32
	fn C.vulpi_wv2_run_tray_ex(handle voidptr, icon_name &char, icon_png &u8, icon_png_len i32, tooltip &char, items voidptr, item_count i32, close_to_tray i32, action_cb voidptr, action_ctx voidptr) i32
	fn C.vulpi_wv2_tray_update_menu(items voidptr, count i32)
	fn C.vulpi_wv2_tray_update_tooltip(tooltip &char)
	fn C.vulpi_wv2_tray_set_close_to_tray(enabled i32)
	fn C.vulpi_wv2_tray_show()
	fn C.vulpi_wv2_tray_hide()
	fn C.vulpi_wv2_tray_toggle()
	fn C.vulpi_wv2_tray_quit()
	fn C.vulpi_wv2_tray_is_active() i32

	// vulpi_wv2_dispatch_main posts `fn(data)` to the main-thread message loop.
	fn C.vulpi_wv2_dispatch_main(cb voidptr, data voidptr)

	// vulpi_wv2_runtime_version writes the installed WebView2 runtime version
	// (UTF-8, NUL-terminated) into `buf`. Returns 0 on success, non-zero when
	// no runtime or loader is available.
	fn C.vulpi_wv2_runtime_version(buf &char, buf_len i32) i32

	// vulpi_wv2_capture_snapshot captures the WebView2 viewport into a PNG or JPEG byte buffer.
	fn C.vulpi_wv2_capture_snapshot(handle voidptr, format_code i32, quality i32, out_ptr &voidptr, out_len &i32) i32

	// vulpi_wv2_free_bytes frees buffers allocated by `vulpi_wv2_capture_snapshot`.
	fn C.vulpi_wv2_free_bytes(ptr voidptr)

	// Wave 4 Track 1 Windows native bindings.
	fn C.vulpi_wv2_set_polish_callbacks(handle voidptr, focus_cb voidptr, scale_cb voidptr, theme_cb voidptr, destroyed_cb voidptr)
	fn C.vulpi_wv2_start_dragging(handle voidptr) i32
	fn C.vulpi_wv2_start_resize_dragging(handle voidptr, dir i32) i32
	fn C.vulpi_wv2_get_theme(handle voidptr) i32
	fn C.vulpi_wv2_set_theme(handle voidptr, theme_code i32)
	fn C.vulpi_wv2_set_progress_bar(handle voidptr, status i32, progress i32) i32
	fn C.vulpi_wv2_set_overlay_icon_file(handle voidptr, path &char) i32
	fn C.vulpi_wv2_set_overlay_icon_rgba(handle voidptr, rgba &u8, w i32, h i32) i32
	fn C.vulpi_wv2_clear_overlay_icon(handle voidptr)
	fn C.vulpi_wv2_request_user_attention(handle voidptr, kind i32)
	fn C.vulpi_wv2_set_skip_taskbar(handle voidptr, skip i32) i32
	fn C.vulpi_wv2_set_effects(handle voidptr, effect i32) i32
	fn C.vulpi_wv2_set_content_protected(handle voidptr, enabled i32) i32
	fn C.vulpi_wv2_set_background_color(handle voidptr, r i32, g i32, b i32, a i32)
	fn C.vulpi_wv2_set_cursor_icon(handle voidptr, icon &char)
	fn C.vulpi_wv2_set_cursor_visible(handle voidptr, visible i32)
	fn C.vulpi_wv2_set_cursor_position(handle voidptr, x f64, y f64, logical i32) i32
	fn C.vulpi_wv2_set_cursor_grab(handle voidptr, grab i32) i32
	fn C.vulpi_wv2_set_ignore_cursor_events(handle voidptr, ignore i32)
	fn C.vulpi_wv2_set_shadow(handle voidptr, enabled i32)

	// Wave 5 Track 1 Windows native bindings (#266-#269).
	fn C.vulpi_wv2_set_zoom(handle voidptr, factor f64)
	fn C.vulpi_wv2_get_zoom(handle voidptr) f64
	fn C.vulpi_wv2_set_zoom_hotkeys(handle voidptr, enabled i32)
	fn C.vulpi_wv2_set_user_agent(handle voidptr, ua &char)
	fn C.vulpi_wv2_add_init_script(handle voidptr, source &char)
	fn C.vulpi_wv2_set_download_callbacks(handle voidptr, decide_cb voidptr, progress_cb voidptr, finished_cb voidptr)
	fn C.vulpi_wv2_cookies_get_for_url(handle voidptr, url &char, op_id u64, cb voidptr) i32
	fn C.vulpi_wv2_cookie_set(handle voidptr, name &char, value &char, domain &char, path &char, http_only i32, secure i32, same_site &char, expires i64, op_id u64, cb voidptr) i32
	fn C.vulpi_wv2_cookie_delete(handle voidptr, name &char, domain &char, path &char, op_id u64, cb voidptr) i32
	fn C.vulpi_wv2_clear_browsing_data(handle voidptr, op_id u64, cb voidptr) i32
	fn C.vulpi_wv2_child_create(parent_handle voidptr, x f64, y f64, w f64, h f64, visible i32, focused i32, transparent i32, has_bg i32, bg_r i32, bg_g i32, bg_b i32, bg_a i32, incognito i32, data_store_id &char, user_agent &char, zoom f64, zoom_hotkeys i32, bridge_script &char, custom_schemes_csv &char, debug i32, max_payload_bytes i32, callback voidptr, scheme_cb voidptr, ctx voidptr, timeout_ms i32) voidptr
	fn C.vulpi_wv2_child_add_init_script(child voidptr, source &char)
	fn C.vulpi_wv2_child_navigate(child voidptr, url &char)
	fn C.vulpi_wv2_child_eval(child voidptr, script &char)
	fn C.vulpi_wv2_child_set_bounds(child voidptr, x f64, y f64, w f64, h f64)
	fn C.vulpi_wv2_child_focus(child voidptr)
	fn C.vulpi_wv2_child_is_focused(child voidptr) i32
	fn C.vulpi_wv2_child_set_visible(child voidptr, visible i32)
	fn C.vulpi_wv2_child_set_zoom(child voidptr, factor f64)
	fn C.vulpi_wv2_child_get_zoom(child voidptr) f64
	fn C.vulpi_wv2_child_set_background_color(child voidptr, r i32, g i32, b i32, a i32)
	fn C.vulpi_wv2_child_destroy(child voidptr)
	fn C.vulpi_wv2_focus_primary_webview(handle voidptr)
}
