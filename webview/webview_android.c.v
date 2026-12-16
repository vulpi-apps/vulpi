// Android C FFI declarations for vulpi.webview (Android WebView + JNI).
//
// `webview/webview_android_jni.c` is compiled by `bundler/android.v` into the
// shared library alongside V's `-os android` C translation unit (`-Dmain=vulpi_v_main`).
module webview

$if android {
	#flag android -llog -landroid
	#include "@VMODROOT/webview_android_jni.h"

	// vulpi_android_has_attached_activity reports whether a Java Activity & VulpiBridge are attached (1/0).
	fn C.vulpi_android_has_attached_activity() int

	// vulpi_android_set_lifecycle_callback registers the V mobile lifecycle receiver.
	fn C.vulpi_android_set_lifecycle_callback(cb voidptr, ctx voidptr)

	// vulpi_android_create creates the Android WebView inside the attached Activity.
	fn C.vulpi_android_create(title &char, url &char, bridge_script &char, debug int, allow_subframes int, max_payload_bytes int, msg_cb voidptr, scheme_cb voidptr, nav_cb voidptr, ctx voidptr) voidptr

	// vulpi_android_navigate loads `url` on the Android UI thread.
	fn C.vulpi_android_navigate(handle voidptr, url &char)

	// vulpi_android_load_html loads raw HTML with `vulpi://app/` base URL.
	fn C.vulpi_android_load_html(handle voidptr, html &char)

	// vulpi_android_eval evaluates `js` on the Android WebView UI thread.
	fn C.vulpi_android_eval(handle voidptr, js &char)

	// vulpi_android_eval_result evaluates `js` on the Android WebView UI thread
	// and delivers the result or error asynchronously to `cb(eval_id, res, err)`.
	fn C.vulpi_android_eval_result(handle voidptr, eval_id u64, js &char, cb voidptr)

	// vulpi_android_set_title updates the Android Activity title.
	fn C.vulpi_android_set_title(handle voidptr, title &char)

	// vulpi_android_run is a non-blocking no-op on Android (Activity owns Looper).
	fn C.vulpi_android_run(handle voidptr)

	// vulpi_android_close detaches and destroys the Java WebView idempotently.
	fn C.vulpi_android_close(handle voidptr)

	// vulpi_android_destroy closes and frees the native C handle.
	fn C.vulpi_android_destroy(handle voidptr)

	// vulpi_android_dispatch_main posts `fn(data)` onto Android's main Looper.
	fn C.vulpi_android_dispatch_main(cb voidptr, data voidptr)

	// vulpi_android_scheme_reply copies a resolved custom-scheme response back to JNI.
	fn C.vulpi_android_scheme_reply(resp_ctx voidptr, status int, reason &char, mime_type &char, headers_block &char, body voidptr, body_len int)

	// vulpi_android_webview_version writes the installed Android WebView version into `buf`.
	fn C.vulpi_android_webview_version(buf &char, buf_len i64) i64

	// vulpi_android_set_deep_link_callback registers the V deep-link receiver.
	fn C.vulpi_android_set_deep_link_callback(cb voidptr, ctx voidptr)

	// vulpi_android_set_back_callback registers the V back-button callback.
	fn C.vulpi_android_set_back_callback(cb voidptr, ctx voidptr)

	// vulpi_android_set_status_bar configures status-bar style, color, overlay, and visibility.
	fn C.vulpi_android_set_status_bar(handle voidptr, style_code int, bg_argb u32, has_bg int, overlay int, visible int)

	// vulpi_android_check_permission checks OS runtime permission state for `kind_code`.
	fn C.vulpi_android_check_permission(kind_code int) int

	// vulpi_android_request_permission requests OS runtime permission for `kind_code`.
	fn C.vulpi_android_request_permission(kind_code int) int

	// vulpi_android_capture_snapshot captures the Android WebView viewport into PNG/JPEG bytes.
	fn C.vulpi_android_capture_snapshot(handle voidptr, format_code i64, quality i64, target_w i64, target_h i64, out_ptr &voidptr, out_len &i64) i64

	// vulpi_android_free_bytes frees buffers allocated by `vulpi_android_capture_snapshot`.
	fn C.vulpi_android_free_bytes(ptr voidptr)
}
