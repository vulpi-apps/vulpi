// iOS C FFI declarations for vulpi.webview (UIKit + WKWebView).
//
// `webview_ios_shim.m` is textually included here on iOS only and compiled
// by `bundler/ios.v` with `-x objective-c` (manual retain/release).
module webview

$if ios {
	#flag ios -framework UIKit -framework WebKit -framework Foundation -framework CoreGraphics -framework AVFoundation -framework CoreLocation -framework UserNotifications -framework Photos -framework LocalAuthentication
	#include "@VMODROOT/webview_ios_shim.m"

	fn C.vulpi_ios_set_lifecycle_callback(cb voidptr, ctx voidptr)
	fn C.vulpi_ios_scheme_headers(mime_type &char, block &char) voidptr
	fn C.vulpi_ios_add_header(headers voidptr, name &char, name_len u64, value &char, value_len u64)
	fn C.vulpi_ios_scheme_reply(task_ptr voidptr, status int, headers voidptr, file_path &char, range_start u64, range_end u64, is_partial int, body voidptr, body_len int)
	fn C.vulpi_ios_scheme_fail(task_ptr voidptr, err_msg &char)
	fn C.vulpi_ios_reply_string(ok bool, bytes &char, length u64) voidptr

	fn C.vulpi_ios_create(title &char, bridge_script &char, handler_name &char, custom_schemes_csv &char, debug int, allow_subframes int, automation int, disable_preconnect int, disable_webrtc int, max_payload_bytes int, callback voidptr, scheme_cb voidptr, nav_cb voidptr, ctx voidptr) voidptr
	fn C.vulpi_ios_set_message_callback(handle voidptr, cb voidptr, ctx voidptr)
	fn C.vulpi_ios_set_scheme_callback(handle voidptr, cb voidptr, ctx voidptr)
	fn C.vulpi_ios_set_nav_filter_callback(handle voidptr, cb voidptr, ctx voidptr)
	fn C.vulpi_ios_add_content_rule(handle voidptr, rules_json &char)
	fn C.vulpi_ios_clear_content_rules(handle voidptr)
	fn C.vulpi_ios_install_content_rules(handle voidptr, identifier &char, rules_json &char, cb voidptr, user_data voidptr)
	fn C.vulpi_ios_navigate(handle voidptr, url &char)
	fn C.vulpi_ios_load_html(handle voidptr, html &char)
	fn C.vulpi_ios_eval(handle voidptr, script &char)
	fn C.vulpi_ios_eval_result(handle voidptr, script &char, cb voidptr, eval_id u64)
	fn C.vulpi_ios_set_title(handle voidptr, title &char)
	fn C.vulpi_ios_scale_factor(handle voidptr) f64
	fn C.vulpi_ios_get_geometry(handle voidptr, inner_w &int, inner_h &int)
	fn C.vulpi_ios_is_closed(handle voidptr) int
	fn C.vulpi_ios_run(handle voidptr)
	fn C.vulpi_ios_close(handle voidptr)
	fn C.vulpi_ios_destroy(handle voidptr)
	fn C.vulpi_ios_dispatch_main(cb voidptr, data voidptr)
	fn C.vulpi_ios_free_cstr(p &char)
	fn C.vulpi_ios_os_version(major &int, minor &int, patch &int)
	fn C.vulpi_ios_set_deep_link_callback(cb voidptr, ctx voidptr)
	fn C.vulpi_ios_set_status_bar(handle voidptr, style_code int, bg_argb u32, has_bg int, overlay int, visible int)
	fn C.vulpi_ios_check_permission(kind_code int) int
	fn C.vulpi_ios_request_permission(kind_code int) int
}
