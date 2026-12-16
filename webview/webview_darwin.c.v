// Darwin C FFI declarations for vulpi.webview (WKWebView / Cocoa).
//
// This file is the only Darwin place that declares C symbols. The
// real Objective-C implementation lives in webview_darwin_shim.m and
// is textually included here on Darwin only (ADR 0006 Step 0 verdict:
// textual Objective-C inclusion PASS on macos-15).
module webview

$if darwin {
	#flag darwin -framework Cocoa -framework WebKit
	#flag darwin -mmacosx-version-min=11.0
	#include "@VMODROOT/webview_darwin_shim.m"

	// vulpi_darwin_gui_available reports whether a main display exists (1/0).
	fn C.vulpi_darwin_gui_available() int

	fn C.vulpi_darwin_scheme_headers(mime_type &char, block &char) voidptr
	fn C.vulpi_darwin_add_header(headers voidptr, name &char, name_len u64, value &char, value_len u64)

	// vulpi_darwin_scheme_reply completes a WKURLSchemeTask synchronously.
	fn C.vulpi_darwin_scheme_reply(task_ptr voidptr, status int, headers voidptr, file_path &char, range_start u64, range_end u64, is_partial int, body voidptr, body_len int)

	// vulpi_darwin_scheme_fail fails a WKURLSchemeTask with an error message.
	fn C.vulpi_darwin_scheme_fail(task_ptr voidptr, err_msg &char)

	// vulpi_darwin_create builds the NSWindow/WKWebView pair, registers
	// the bridge handler, custom scheme handlers, and navigation delegate.
	fn C.vulpi_darwin_create(title &char, width int, height int, bridge_script &char, handler_name &char, custom_schemes_csv &char, min_width int, min_height int, resizable int, drag_drop_enabled int, debug int, visible int, exit_on_last int, allow_subframes int, automation int, disable_preconnect int, disable_webrtc int, max_payload_bytes int, callback voidptr, scheme_cb voidptr, nav_cb voidptr, geo_cb voidptr, dnd_cb voidptr, ctx voidptr) voidptr

	// vulpi_darwin_install_content_rules compiles and installs a WKContentRuleList asynchronously.
	fn C.vulpi_darwin_install_content_rules(handle voidptr, identifier &char, rules_json &char, cb voidptr, user_data voidptr)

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
	fn C.vulpi_darwin_is_focused(handle voidptr) int

	// vulpi_darwin_scale_factor returns the window backingScaleFactor.
	fn C.vulpi_darwin_scale_factor(handle voidptr) f64

	// vulpi_darwin_set_size resizes the window content size.
	fn C.vulpi_darwin_set_size(handle voidptr, w int, h int, logical int)

	// vulpi_darwin_set_position moves the window top-left origin.
	fn C.vulpi_darwin_set_position(handle voidptr, x int, y int, logical int)

	// vulpi_darwin_maximize zooms the window if not already zoomed.
	fn C.vulpi_darwin_maximize(handle voidptr)

	// vulpi_darwin_unmaximize unzooms the window if zoomed.
	fn C.vulpi_darwin_unmaximize(handle voidptr)

	// vulpi_darwin_minimize miniaturizes the window.
	fn C.vulpi_darwin_minimize(handle voidptr)

	// vulpi_darwin_is_maximized reports whether the window is zoomed (1/0).
	fn C.vulpi_darwin_is_maximized(handle voidptr) int

	// vulpi_darwin_is_minimized reports whether the window is miniaturized (1/0).
	fn C.vulpi_darwin_is_minimized(handle voidptr) int

	// vulpi_darwin_is_fullscreen reports whether the window is fullscreen (1/0).
	fn C.vulpi_darwin_is_fullscreen(handle voidptr) int

	// vulpi_darwin_set_fullscreen toggles macOS fullscreen mode.
	fn C.vulpi_darwin_set_fullscreen(handle voidptr, enabled int)

	// vulpi_darwin_get_geometry reads viewport size, frame size, origin, and scale.
	fn C.vulpi_darwin_get_geometry(handle voidptr, inner_w &int, inner_h &int, outer_w &int, outer_h &int, outer_x &int, outer_y &int, out_scale &f64)

	// vulpi_darwin_monitor_count returns the number of NSScreen displays.
	fn C.vulpi_darwin_monitor_count() int

	// vulpi_darwin_monitor_at reads monitor metadata at index `idx`.
	fn C.vulpi_darwin_monitor_at(idx int, x &int, y &int, w &int, h &int, scale &f64, is_primary &int, name_buf &char, name_cap int) int

	// vulpi_darwin_open_devtools enables and opens the WebKit inspector.
	fn C.vulpi_darwin_open_devtools(handle voidptr)

	// vulpi_darwin_is_closed reports the handle closed flag (1/0).
	fn C.vulpi_darwin_is_closed(handle voidptr) int

	// vulpi_darwin_run runs the NSApplication run loop until close/stop.
	fn C.vulpi_darwin_run(handle voidptr)

	// vulpi_darwin_menu_set installs or clears the application menu bar.
	fn C.vulpi_darwin_menu_set(handle voidptr, entries voidptr, count int) int

	// vulpi_darwin_menu_popup shows a Cocoa popup menu at the pointer.
	fn C.vulpi_darwin_menu_popup(handle voidptr, entries voidptr, count int) int

	// vulpi_darwin_run_tray runs the native tray loop; 0 means setup failed.
	fn C.vulpi_darwin_run_tray(handle voidptr, icon_name &char, tooltip &char) int

	// vulpi_darwin_dispatch_main schedules `cb(data)` on GCD's main queue.
	fn C.vulpi_darwin_dispatch_main(cb voidptr, data voidptr)

	// vulpi_darwin_os_version reports the macOS version that WKWebView tracks.
	fn C.vulpi_darwin_os_version(major &int, minor &int, patch &int)

	// vulpi_darwin_capture_snapshot captures the WKWebView viewport as PNG/JPEG bytes.
	fn C.vulpi_darwin_capture_snapshot(handle voidptr, format_code int, quality int, target_w int, target_h int, out_ptr &voidptr, out_len &int) int

	// vulpi_darwin_free_bytes frees buffers returned by `vulpi_darwin_capture_snapshot`.
	fn C.vulpi_darwin_free_bytes(ptr voidptr)
}
