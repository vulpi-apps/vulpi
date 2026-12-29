// Darwin C FFI declarations for vulpi.webview (WKWebView / Cocoa).
//
// This file is the only Darwin place that declares C symbols. The
// real Objective-C implementation lives in webview_darwin_shim.m and
// is textually included here on Darwin only (ADR 0006 Step 0 verdict:
// textual Objective-C inclusion PASS on macos-15).
module webview

$if darwin {
	#flag darwin -framework Cocoa -framework WebKit -framework Network
	#include "@VMODROOT/webview_darwin_shim.m"

	// vulpi_darwin_gui_available reports whether a main display exists (1/0).
	fn C.vulpi_darwin_gui_available() i32

	fn C.vulpi_darwin_scheme_headers(mime_type &char, block &char) voidptr
	fn C.vulpi_darwin_add_header(headers voidptr, name &char, name_len u64, value &char, value_len u64)
	fn C.vulpi_darwin_release_headers(headers voidptr)

	// vulpi_darwin_scheme_request_headers iterates incoming HTTP headers on a task.
	fn C.vulpi_darwin_scheme_request_headers(task_ptr voidptr, cb voidptr, ctx voidptr)

	// vulpi_darwin_scheme_request_frame_info extracts Sec-Fetch-Dest frame kind and Origin/document origin.
	fn C.vulpi_darwin_scheme_request_frame_info(task_ptr voidptr, out_frame_kind &i32, origin_buf &char, origin_cap i32)

	// vulpi_darwin_scheme_request_body copies incoming request body bytes (`vulpi_darwin_free_bytes`).
	fn C.vulpi_darwin_scheme_request_body(task_ptr voidptr, max_body_bytes i32, out_len &i32, out_too_large &i32, out_read_error &i32) voidptr

	// vulpi_darwin_scheme_reply completes a WKURLSchemeTask (sync or async).
	fn C.vulpi_darwin_scheme_reply(task_ptr voidptr, status i32, headers voidptr, file_path &char, range_start u64, range_end u64, is_partial i32, body voidptr, body_len i32)

	// vulpi_darwin_scheme_reply_ex completes a WKURLSchemeTask with descriptor and nofollow/dev/ino support.
	fn C.vulpi_darwin_scheme_reply_ex(task_ptr voidptr, status i32, headers voidptr, file_path &char, file_fd i32, file_nofollow i32, file_dev u64, file_inode u64, range_start u64, range_end u64, is_partial i32, body voidptr, body_len i32)

	// vulpi_darwin_scheme_fail fails a WKURLSchemeTask with an error message.
	fn C.vulpi_darwin_scheme_fail(task_ptr voidptr, err_msg &char)

	// vulpi_darwin_create builds the NSWindow/WKWebView pair, registers
	// the bridge handler, custom scheme handlers, and navigation delegate.
	fn C.vulpi_darwin_create(title &char, width i32, height i32, bridge_script &char, handler_name &char, custom_schemes_csv &char, min_width i32, min_height i32, resizable i32, drag_drop_enabled i32, debug i32, visible i32, exit_on_last i32, allow_subframes i32, automation i32, disable_preconnect i32, disable_webrtc i32, max_payload_bytes i32, callback voidptr, scheme_cb voidptr, nav_cb voidptr, geo_cb voidptr, dnd_cb voidptr, ctx voidptr) voidptr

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

	// vulpi_darwin_create_with_options builds the NSWindow/WKWebView pair with full window options.
	fn C.vulpi_darwin_create_with_options(title &char, width i32, height i32, bridge_script &char, handler_name &char, custom_schemes_csv &char, data_dir &char, opts &C.VulpiWindowOptions, drag_drop_enabled i32, debug i32, allow_devtools_release i32, visible i32, exit_on_last i32, allow_subframes i32, automation i32, disable_preconnect i32, disable_webrtc i32, graceful_signal_quit i32, max_payload_bytes i32, callback voidptr, scheme_cb voidptr, nav_cb voidptr, page_load_cb voidptr, close_cb voidptr, geo_cb voidptr, dnd_cb voidptr, harden_mask_out &i32, ctx voidptr) voidptr

	// vulpi_darwin_create_ex builds the NSWindow/WKWebView pair with extended options.
	fn C.vulpi_darwin_create_ex(title &char, width i32, height i32, bridge_script &char, handler_name &char, custom_schemes_csv &char, data_dir &char, min_width i32, min_height i32, resizable i32, drag_drop_enabled i32, debug i32, allow_devtools_release i32, visible i32, exit_on_last i32, allow_subframes i32, automation i32, disable_preconnect i32, disable_webrtc i32, graceful_signal_quit i32, max_payload_bytes i32, callback voidptr, scheme_cb voidptr, nav_cb voidptr, page_load_cb voidptr, close_cb voidptr, geo_cb voidptr, dnd_cb voidptr, harden_mask_out &i32, ctx voidptr) voidptr

	// vulpi_darwin_set_lifecycle_callbacks registers load-failed and web-process-terminated callbacks.
	fn C.vulpi_darwin_set_lifecycle_callbacks(handle voidptr, load_failed_cb voidptr, process_term_cb voidptr)

	// vulpi_darwin_set_open_panel_callback registers the child-frame file open panel policy callback.
	fn C.vulpi_darwin_set_open_panel_callback(handle voidptr, cb voidptr)

	// vulpi_darwin_set_max_payload_bytes updates the native bridge message ceiling (for higher per-command limits).
	fn C.vulpi_darwin_set_max_payload_bytes(handle voidptr, max_payload_bytes i32)

	// vulpi_darwin_set_devtools_shortcut toggles Cmd+Option+I devtools shortcut in non-release builds.
	fn C.vulpi_darwin_set_devtools_shortcut(handle voidptr, enabled i32)

	// vulpi_darwin_register_terminate_hook registers the idempotent NSApplicationWillTerminateNotification callback.
	fn C.vulpi_darwin_register_terminate_hook(cb voidptr)

	// vulpi_darwin_reset_terminate_hook_for_test resets the terminate-hook fired gate for unit tests.
	fn C.vulpi_darwin_reset_terminate_hook_for_test()

	// vulpi_darwin_install_content_rules compiles and installs a WKContentRuleList asynchronously.
	fn C.vulpi_darwin_install_content_rules(handle voidptr, identifier &char, store_dir &char, rules_json &char, cb voidptr, user_data voidptr)

	// vulpi_darwin_destroy removes the handler, closes the window, wakes
	// the run loop when the last window closes, and releases the handle.
	fn C.vulpi_darwin_destroy(handle voidptr)

	// vulpi_darwin_navigate loads `url` (UTF-8, copied synchronously).
	fn C.vulpi_darwin_navigate(handle voidptr, url &char)

	// vulpi_darwin_load_html loads UTF-8 HTML with `vulpi://app/` base URL.
	fn C.vulpi_darwin_load_html(handle voidptr, html &char)

	fn C.vulpi_darwin_reply_string(ok bool, bytes &char, length u64) voidptr

	// vulpi_darwin_eval evaluates `script` (UTF-8) fire-and-forget.
	fn C.vulpi_darwin_eval(handle voidptr, script &char)

	// vulpi_darwin_eval_result evaluates `script` and invokes `cb` with result/error.
	fn C.vulpi_darwin_eval_result(handle voidptr, script &char, cb voidptr, eval_id u64)

	// vulpi_darwin_set_title sets the window title (UTF-8, copied).
	fn C.vulpi_darwin_set_title(handle voidptr, title &char)

	// vulpi_darwin_show shows the window.
	fn C.vulpi_darwin_show(handle voidptr)

	// vulpi_darwin_hide hides the window.
	fn C.vulpi_darwin_hide(handle voidptr)

	// vulpi_darwin_focus focuses the window.
	fn C.vulpi_darwin_focus(handle voidptr)

	// vulpi_darwin_is_focused reports whether the window is key (1/0).
	fn C.vulpi_darwin_is_focused(handle voidptr) i32

	// vulpi_darwin_scale_factor returns the window backingScaleFactor.
	fn C.vulpi_darwin_scale_factor(handle voidptr) f64

	// vulpi_darwin_set_size resizes the window content size.
	fn C.vulpi_darwin_set_size(handle voidptr, w i32, h i32, logical i32)

	// vulpi_darwin_set_position moves the window top-left origin.
	fn C.vulpi_darwin_set_position(handle voidptr, x i32, y i32, logical i32)

	// vulpi_darwin_maximize zooms the window if not already zoomed.
	fn C.vulpi_darwin_maximize(handle voidptr)

	// vulpi_darwin_unmaximize unzooms the window if zoomed.
	fn C.vulpi_darwin_unmaximize(handle voidptr)

	// vulpi_darwin_minimize miniaturizes the window.
	fn C.vulpi_darwin_minimize(handle voidptr)

	// vulpi_darwin_unminimize deminiaturizes the window if minimized.
	fn C.vulpi_darwin_unminimize(handle voidptr)

	// vulpi_darwin_is_maximized reports whether the window is zoomed (1/0).
	fn C.vulpi_darwin_is_maximized(handle voidptr) i32

	// vulpi_darwin_is_minimized reports whether the window is miniaturized (1/0).
	fn C.vulpi_darwin_is_minimized(handle voidptr) i32

	// vulpi_darwin_is_fullscreen reports whether the window is fullscreen (1/0).
	fn C.vulpi_darwin_is_fullscreen(handle voidptr) i32

	// vulpi_darwin_set_fullscreen toggles macOS fullscreen mode.
	fn C.vulpi_darwin_set_fullscreen(handle voidptr, enabled i32)

	// vulpi_darwin_set_decorations toggles NSWindow borderless vs titled style.
	fn C.vulpi_darwin_set_decorations(handle voidptr, enabled i32)

	// vulpi_darwin_set_always_on_top toggles NSFloatingWindowLevel.
	fn C.vulpi_darwin_set_always_on_top(handle voidptr, enabled i32)

	// vulpi_darwin_set_always_on_bottom pins the window below normal level.
	fn C.vulpi_darwin_set_always_on_bottom(handle voidptr, enabled i32)

	// vulpi_darwin_set_resizable toggles NSWindowStyleMaskResizable.
	fn C.vulpi_darwin_set_resizable(handle voidptr, enabled i32)

	// vulpi_darwin_set_closable toggles NSWindowStyleMaskClosable and close veto.
	fn C.vulpi_darwin_set_closable(handle voidptr, enabled i32)

	// vulpi_darwin_set_minimizable toggles NSWindowStyleMaskMiniaturizable.
	fn C.vulpi_darwin_set_minimizable(handle voidptr, enabled i32)

	// vulpi_darwin_set_maximizable toggles NSWindow zoom button and fullscreen behavior.
	fn C.vulpi_darwin_set_maximizable(handle voidptr, enabled i32)

	// vulpi_darwin_set_min_size sets NSWindow content minimum size.
	fn C.vulpi_darwin_set_min_size(handle voidptr, w i32, h i32)

	// vulpi_darwin_set_max_size sets NSWindow content maximum size.
	fn C.vulpi_darwin_set_max_size(handle voidptr, w i32, h i32)

	// vulpi_darwin_center centers the NSWindow on screen.
	fn C.vulpi_darwin_center(handle voidptr)

	// vulpi_darwin_get_geometry reads viewport size, frame size, origin, and scale.
	fn C.vulpi_darwin_get_geometry(handle voidptr, inner_w &i32, inner_h &i32, outer_w &i32, outer_h &i32, outer_x &i32, outer_y &i32, out_scale &f64)

	// vulpi_darwin_monitor_count returns the number of NSScreen displays.
	fn C.vulpi_darwin_monitor_count() i32

	// vulpi_darwin_monitor_at reads monitor metadata at index `idx`.
	fn C.vulpi_darwin_monitor_at(idx i32, x &i32, y &i32, w &i32, h &i32, scale &f64, is_primary &i32, name_buf &char, name_cap i32) i32

	// vulpi_darwin_monitor_at_ex reads monitor geometry and work area metadata at index `idx`.
	fn C.vulpi_darwin_monitor_at_ex(idx i32, x &i32, y &i32, w &i32, h &i32, wx &i32, wy &i32, ww &i32, wh &i32, scale &f64, is_primary &i32, name_buf &char, name_cap i32) i32

	// vulpi_darwin_open_devtools enables and opens the WebKit inspector.
	fn C.vulpi_darwin_open_devtools(handle voidptr)

	// vulpi_darwin_open_devtools_ex enables/opens the inspector honoring `allow_in_release`.
	fn C.vulpi_darwin_open_devtools_ex(handle voidptr, allow_in_release i32)

	// vulpi_darwin_native_window returns the underlying NSWindow pointer.
	fn C.vulpi_darwin_native_window(handle voidptr) voidptr

	// vulpi_darwin_native_webview returns the underlying WKWebView pointer.
	fn C.vulpi_darwin_native_webview(handle voidptr) voidptr

	// vulpi_darwin_is_visible reports whether the NSWindow is currently visible (1/0).
	fn C.vulpi_darwin_is_visible(handle voidptr) i32

	// vulpi_darwin_set_app_icon_file updates NSApp application icon from an image file.
	fn C.vulpi_darwin_set_app_icon_file(path &char)

	// vulpi_darwin_set_app_icon_rgba updates NSApp application icon from RGBA pixels.
	fn C.vulpi_darwin_set_app_icon_rgba(rgba &u8, w i32, h i32)

	// vulpi_darwin_menu_popup_at shows a Cocoa popup menu optionally at (x, y) and evaluates `closed_script` after dismissal.
	fn C.vulpi_darwin_menu_popup_at(handle voidptr, entries voidptr, count i32, has_pos i32, x f64, y f64, closed_script &char) i32

	// vulpi_darwin_set_menu_hooks registers the check-toggle sync callback and popup-closed JS emitter.
	fn C.vulpi_darwin_set_menu_hooks(handle voidptr, check_fn voidptr, check_ctx voidptr, closed_script &char)

	// vulpi_darwin_menu_set_action_cb registers the V-side native menu action callback.
	fn C.vulpi_darwin_menu_set_action_cb(cb voidptr)

	// vulpi_darwin_is_closed reports the handle closed flag (1/0).
	fn C.vulpi_darwin_is_closed(handle voidptr) i32

	// vulpi_darwin_run runs the NSApplication run loop until close/stop.
	fn C.vulpi_darwin_run(handle voidptr)

	// vulpi_darwin_menu_set installs or clears the application menu bar.
	fn C.vulpi_darwin_menu_set(handle voidptr, entries voidptr, count i32) i32

	// vulpi_darwin_menu_update_item_enabled updates an NSMenuItem's enabled state in-place.
	fn C.vulpi_darwin_menu_update_item_enabled(handle voidptr, id &char, enabled i32) i32

	// vulpi_darwin_menu_update_item_checked updates an NSMenuItem's check state in-place.
	fn C.vulpi_darwin_menu_update_item_checked(handle voidptr, id &char, checked i32) i32

	// vulpi_darwin_menu_update_item_accelerator updates an NSMenuItem's key equivalent in-place.
	fn C.vulpi_darwin_menu_update_item_accelerator(handle voidptr, id &char, accel &char) i32

	// vulpi_darwin_menu_update_accelerators atomically updates multiple NSMenuItems' key equivalents in-place.
	fn C.vulpi_darwin_menu_update_accelerators(handle voidptr, ids &&char, accels &&char, count i32) i32

	// vulpi_darwin_menu_popup shows a Cocoa popup menu at the pointer.
	fn C.vulpi_darwin_menu_popup(handle voidptr, entries voidptr, count i32) i32

	// vulpi_darwin_run_tray runs the native tray loop; 0 means setup failed.
	fn C.vulpi_darwin_run_tray(handle voidptr, icon_name &char, tooltip &char) i32
	fn C.vulpi_darwin_run_tray_ex(handle voidptr, icon_name &char, icon_png &u8, icon_png_len i32, tooltip &char, items voidptr, item_count i32, close_to_tray i32, action_cb voidptr, action_ctx voidptr) i32
	fn C.vulpi_darwin_tray_update_menu(items voidptr, count i32)
	fn C.vulpi_darwin_tray_update_tooltip(tooltip &char)
	fn C.vulpi_darwin_tray_set_close_to_tray(enabled i32)
	fn C.vulpi_darwin_tray_show()
	fn C.vulpi_darwin_tray_hide()
	fn C.vulpi_darwin_tray_toggle()
	fn C.vulpi_darwin_tray_quit()
	fn C.vulpi_darwin_tray_is_active() i32

	// vulpi_darwin_dispatch_main schedules `cb(data)` on GCD's main queue.
	fn C.vulpi_darwin_dispatch_main(cb voidptr, data voidptr)

	// vulpi_darwin_os_version reports the macOS version that WKWebView tracks.
	fn C.vulpi_darwin_os_version(major &i32, minor &i32, patch &i32)

	// vulpi_darwin_capture_snapshot captures the WKWebView viewport as PNG/JPEG bytes.
	fn C.vulpi_darwin_capture_snapshot(handle voidptr, format_code i32, quality i32, target_w i32, target_h i32, out_ptr &voidptr, out_len &i32) i32

	// vulpi_darwin_free_bytes frees buffers returned by `vulpi_darwin_capture_snapshot`.
	fn C.vulpi_darwin_free_bytes(ptr voidptr)

	// Wave 4 Track 1 macOS native bindings.
	fn C.vulpi_darwin_set_polish_callbacks(handle voidptr, focus_cb voidptr, scale_cb voidptr, theme_cb voidptr, destroyed_cb voidptr)
	fn C.vulpi_darwin_start_dragging(handle voidptr) i32
	fn C.vulpi_darwin_start_resize_dragging(handle voidptr, dir i32) i32
	fn C.vulpi_darwin_set_title_bar_style(handle voidptr, style i32)
	fn C.vulpi_darwin_set_hidden_title(handle voidptr, hidden i32)
	fn C.vulpi_darwin_set_traffic_light_position(handle voidptr, x f64, y f64)
	fn C.vulpi_darwin_get_theme(handle voidptr) i32
	fn C.vulpi_darwin_set_theme(handle voidptr, theme_code i32)
	fn C.vulpi_darwin_set_progress_bar(handle voidptr, status i32, progress i32) i32
	fn C.vulpi_darwin_set_badge_label(handle voidptr, label &char)
	fn C.vulpi_darwin_request_user_attention(handle voidptr, kind i32)
	fn C.vulpi_darwin_set_effects(handle voidptr, effect i32, radius f64, state_code i32) i32
	fn C.vulpi_darwin_set_content_protected(handle voidptr, enabled i32)
	fn C.vulpi_darwin_set_background_color(handle voidptr, r i32, g i32, b i32, a i32)
	fn C.vulpi_darwin_set_cursor_icon(handle voidptr, icon &char)
	fn C.vulpi_darwin_set_cursor_visible(handle voidptr, visible i32)
	fn C.vulpi_darwin_set_cursor_position(handle voidptr, x f64, y f64, logical i32) i32
	fn C.vulpi_darwin_set_cursor_grab(handle voidptr, grab i32) i32
	fn C.vulpi_darwin_set_ignore_cursor_events(handle voidptr, ignore i32)
	fn C.vulpi_darwin_set_visible_on_all_workspaces(handle voidptr, visible i32)
	fn C.vulpi_darwin_set_shadow(handle voidptr, enabled i32)
	fn C.vulpi_darwin_set_simple_fullscreen(handle voidptr, enabled i32)

	// Wave 5 Track 1 macOS native bindings (#266-#269).
	fn C.vulpi_darwin_set_zoom(handle voidptr, factor f64)
	fn C.vulpi_darwin_get_zoom(handle voidptr) f64
	fn C.vulpi_darwin_set_zoom_hotkeys(handle voidptr, enabled i32)
	fn C.vulpi_darwin_set_user_agent(handle voidptr, ua &char)
	fn C.vulpi_darwin_add_init_script(handle voidptr, source &char, for_all_frames i32)
	fn C.vulpi_darwin_set_download_callbacks(handle voidptr, decide_cb voidptr, progress_cb voidptr, finished_cb voidptr)
	fn C.vulpi_darwin_cookies_get_all(handle voidptr, op_id u64, cb voidptr) i32
	fn C.vulpi_darwin_cookie_set(handle voidptr, name &char, value &char, domain &char, path &char, http_only i32, secure i32, same_site &char, expires i64, op_id u64, cb voidptr) i32
	fn C.vulpi_darwin_cookie_delete(handle voidptr, name &char, value &char, domain &char, path &char, http_only i32, secure i32, same_site &char, expires i64, op_id u64, cb voidptr) i32
	fn C.vulpi_darwin_clear_browsing_data(handle voidptr, op_id u64, cb voidptr) i32
	fn C.vulpi_darwin_child_create(parent_handle voidptr, x f64, y f64, w f64, h f64, visible i32, focused i32, transparent i32, has_bg i32, bg_r i32, bg_g i32, bg_b i32, bg_a i32, incognito i32, data_dir &char, data_store_id &char, proxy_url &char, user_agent &char, zoom f64, zoom_hotkeys i32, bridge_script &char, handler_name &char, custom_schemes_csv &char, debug i32, max_payload_bytes i32, callback voidptr, scheme_cb voidptr, ctx voidptr) voidptr
	fn C.vulpi_darwin_child_add_init_script(child voidptr, source &char, for_all_frames i32)
	fn C.vulpi_darwin_child_navigate(child voidptr, url &char)
	fn C.vulpi_darwin_child_eval(child voidptr, script &char)
	fn C.vulpi_darwin_child_set_bounds(child voidptr, x f64, y f64, w f64, h f64)
	fn C.vulpi_darwin_child_focus(child voidptr)
	fn C.vulpi_darwin_child_is_focused(child voidptr) i32
	fn C.vulpi_darwin_child_set_visible(child voidptr, visible i32)
	fn C.vulpi_darwin_child_set_zoom(child voidptr, factor f64)
	fn C.vulpi_darwin_child_get_zoom(child voidptr) f64
	fn C.vulpi_darwin_child_set_background_color(child voidptr, r i32, g i32, b i32, a i32)
	fn C.vulpi_darwin_child_destroy(child voidptr)
	fn C.vulpi_darwin_focus_primary_webview(handle voidptr)
}
