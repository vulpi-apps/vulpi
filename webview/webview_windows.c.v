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

	// vulpi_wv2_scheme_request_body copies incoming request body bytes (`vulpi_wv2_free_bytes`).
	fn C.vulpi_wv2_scheme_request_body(req_ctx voidptr, out_len &int) voidptr

	// vulpi_wv2_scheme_reply completes a WebResourceRequested event (sync or async deferral).
	fn C.vulpi_wv2_scheme_reply(req_ctx voidptr, status int, reason &char, mime_type &char, headers_block &char, file_path &char, range_start u64, range_end u64, is_partial int, body voidptr, body_len int)

	// vulpi_wv2_create builds the Win32 window and WebView2 controller.
	fn C.vulpi_wv2_create(title &char, width int, height int, adapter_and_bridge_script &char, user_data_folder &char, app_id &char, custom_schemes_csv &char, min_width int, min_height int, resizable int, drag_drop_enabled int, debug int, visible int, exit_on_last int, automation int, disable_preconnect int, disable_webrtc int, has_content_rules int, max_payload_bytes int, callback voidptr, scheme_cb voidptr, nav_cb voidptr, rule_cb voidptr, geo_cb voidptr, dnd_cb voidptr, ctx voidptr, timeout_ms int, out_hresult &i32) voidptr

	// vulpi_wv2_create_ex builds the Win32 window and WebView2 controller with extended hooks.
	fn C.vulpi_wv2_create_ex(title &char, width int, height int, adapter_and_bridge_script &char, user_data_folder &char, app_id &char, custom_schemes_csv &char, min_width int, min_height int, resizable int, drag_drop_enabled int, debug int, allow_devtools_release int, visible int, exit_on_last int, automation int, disable_preconnect int, disable_webrtc int, has_content_rules int, graceful_signal_quit int, max_payload_bytes int, callback voidptr, oversize_cb voidptr, scheme_cb voidptr, nav_cb voidptr, page_load_cb voidptr, close_cb voidptr, rule_cb voidptr, geo_cb voidptr, dnd_cb voidptr, harden_mask_out &int, ctx voidptr, timeout_ms int, out_hresult &i32) voidptr

	// vulpi_wv2_set_content_rules_active toggles WebView2 subresource content rule checks.
	fn C.vulpi_wv2_set_content_rules_active(handle voidptr, active int)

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
	fn C.vulpi_wv2_is_focused(handle voidptr) int

	// vulpi_wv2_scale_factor returns the window DPI scale factor.
	fn C.vulpi_wv2_scale_factor(handle voidptr) f64

	// vulpi_wv2_set_size resizes the window in logical or physical pixels.
	fn C.vulpi_wv2_set_size(handle voidptr, w int, h int, logical int)

	// vulpi_wv2_set_position moves the window in logical or physical coordinates.
	fn C.vulpi_wv2_set_position(handle voidptr, x int, y int, logical int)

	// vulpi_wv2_maximize maximizes the window.
	fn C.vulpi_wv2_maximize(handle voidptr)

	// vulpi_wv2_unmaximize restores a maximized window.
	fn C.vulpi_wv2_unmaximize(handle voidptr)

	// vulpi_wv2_minimize minimizes the window.
	fn C.vulpi_wv2_minimize(handle voidptr)

	// vulpi_wv2_is_maximized reports whether the window is maximized (1/0).
	fn C.vulpi_wv2_is_maximized(handle voidptr) int

	// vulpi_wv2_is_minimized reports whether the window is minimized (1/0).
	fn C.vulpi_wv2_is_minimized(handle voidptr) int

	// vulpi_wv2_is_fullscreen reports whether the window is fullscreen (1/0).
	fn C.vulpi_wv2_is_fullscreen(handle voidptr) int

	// vulpi_wv2_set_fullscreen toggles borderless monitor fullscreen.
	fn C.vulpi_wv2_set_fullscreen(handle voidptr, enabled int)

	// vulpi_wv2_get_geometry reads client size, frame size, position, and scale factor.
	fn C.vulpi_wv2_get_geometry(handle voidptr, inner_w &int, inner_h &int, outer_w &int, outer_h &int, outer_x &int, outer_y &int, out_scale &f64)

	// vulpi_wv2_monitor_count returns the number of Win32 monitors.
	fn C.vulpi_wv2_monitor_count() int

	// vulpi_wv2_monitor_at reads monitor metadata at index `idx`.
	fn C.vulpi_wv2_monitor_at(idx int, x &int, y &int, w &int, h &int, scale &f64, is_primary &int, name_buf &char, name_cap int) int

	// vulpi_wv2_monitor_at_ex reads monitor geometry and work area metadata at index `idx`.
	fn C.vulpi_wv2_monitor_at_ex(idx int, x &int, y &int, w &int, h &int, wx &int, wy &int, ww &int, wh &int, scale &f64, is_primary &int, name_buf &char, name_cap int) int

	// vulpi_wv2_open_devtools opens WebView2 DevTools.
	fn C.vulpi_wv2_open_devtools(handle voidptr)

	// vulpi_wv2_open_devtools_ex opens WebView2 DevTools honoring `allow_in_release`.
	fn C.vulpi_wv2_open_devtools_ex(handle voidptr, allow_in_release int)

	// vulpi_wv2_native_window returns the underlying Win32 HWND.
	fn C.vulpi_wv2_native_window(handle voidptr) voidptr

	// vulpi_wv2_native_webview returns the underlying ICoreWebView2Controller*.
	fn C.vulpi_wv2_native_webview(handle voidptr) voidptr

	// vulpi_wv2_is_visible reports whether the Win32 window is visible (1/0).
	fn C.vulpi_wv2_is_visible(handle voidptr) int

	// vulpi_wv2_set_window_icon_file sets window icons from an ICO path.
	fn C.vulpi_wv2_set_window_icon_file(handle voidptr, path &char) int

	// vulpi_wv2_set_window_icon_rgba sets window icons from RGBA pixels.
	fn C.vulpi_wv2_set_window_icon_rgba(handle voidptr, rgba &u8, w int, h int) int

	// vulpi_wv2_set_menu_hooks registers check-toggle sync callback and popup closed script.
	fn C.vulpi_wv2_set_menu_hooks(handle voidptr, check_fn voidptr, check_ctx voidptr, closed_script &char)

	// vulpi_wv2_is_closed reports the handle closed flag (1/0).
	fn C.vulpi_wv2_is_closed(handle voidptr) int

	// vulpi_wv2_run runs the Win32 message loop until close.
	fn C.vulpi_wv2_run(handle voidptr)

	// vulpi_wv2_menu_set installs or clears the Win32 menu bar.
	fn C.vulpi_wv2_menu_set(handle voidptr, entries voidptr, count int) int

	// vulpi_wv2_menu_popup queues a Win32 context menu at the pointer.
	fn C.vulpi_wv2_menu_popup(handle voidptr, entries voidptr, count int) int

	// vulpi_wv2_menu_popup_at queues a Win32 context menu at optional coordinates `(x, y)`.
	fn C.vulpi_wv2_menu_popup_at(handle voidptr, entries voidptr, count int, has_pos int, x f64, y f64, closed_script &char) int

	// vulpi_wv2_run_tray runs the native tray loop; 0 means setup failed.
	fn C.vulpi_wv2_run_tray(handle voidptr, icon_name &char, tooltip &char) int

	// vulpi_wv2_dispatch_main posts `cb(data)` to the main-thread message loop.
	fn C.vulpi_wv2_dispatch_main(cb voidptr, data voidptr)

	// vulpi_wv2_runtime_version writes the installed WebView2 runtime version
	// (UTF-8, NUL-terminated) into `buf`. Returns 0 on success, non-zero when
	// no runtime or loader is available.
	fn C.vulpi_wv2_runtime_version(buf &char, buf_len int) int

	// vulpi_wv2_capture_snapshot captures the WebView2 viewport into a PNG or JPEG byte buffer.
	fn C.vulpi_wv2_capture_snapshot(handle voidptr, format_code int, quality int, out_ptr &voidptr, out_len &int) int

	// vulpi_wv2_free_bytes frees buffers allocated by `vulpi_wv2_capture_snapshot`.
	fn C.vulpi_wv2_free_bytes(ptr voidptr)
}
