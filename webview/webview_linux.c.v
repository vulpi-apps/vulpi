// Linux C FFI declarations for vulpi.webview (WebKitGTK 4.1 / GTK 3).
//
// This file is the only place that declares C symbols. See webview.v
// for the documented FFI boundary: V-owned WebView, main-thread-only
// calls, and UTF-8 `.str` strings that native code must not retain.
//
// Flags are resolved through pkg-config when available. The compile-time
// `$pkgconfig(...)` guard probes `pkg-config --exists <name>`; when a
// package is missing the build falls back to explicit `-l` flags so the
// failure, if any, is a normal linker error, not a crash.
// Local reference pins (observed, see repo AGENTS.md): gtk+-3.0 3.24.52,
// webkit2gtk-4.1 2.54.4, V 0.5.3.
module webview

$if linux {
	$if $pkgconfig('webkit2gtk-4.1') {
		#pkgconfig --cflags --libs gtk+-3.0 webkit2gtk-4.1
	} $else $if $pkgconfig('gtk+-3.0') {
		#pkgconfig --cflags --libs gtk+-3.0
		#flag linux -lwebkit2gtk-4.1 -ljavascriptcoregtk-4.1 -lsoup-3.0
	} $else {
		#flag linux -lgtk-3 -lgdk-3 -lwebkit2gtk-4.1 -ljavascriptcoregtk-4.1
		#flag linux -lgobject-2.0 -lglib-2.0
	}
	#include <gtk/gtk.h>
	#include <webkit2/webkit2.h>
	#include <string.h>
	#include "@VMODROOT/boehm_fork_linux.h"
	#include "@VMODROOT/tray_linux.h"
	#include "@VMODROOT/menu_linux.h"
	#include "@VMODROOT/webview_linux_native.h"
}

// memcpy copies `n` bytes from `src` to `dest`.
fn C.memcpy(dest voidptr, src voidptr, n u64) voidptr

// C.GtkWidget is an opaque GTK widget handle borrowed from GTK.
@[typedef]
pub struct C.GtkWidget {
}

// C.WebKitWebView is an opaque WebKitGTK web view handle borrowed from WebKitGTK.
@[typedef]
pub struct C.WebKitWebView {
}

// gtk_init_check initialises GTK only when a display can be opened.
// It returns false instead of aborting when no display is available,
// unlike gtk_init. Arguments are `&argc`/`&argv` pointers or nil.
fn C.gtk_init_check(argc voidptr, argv voidptr) bool

// webkit_get_major_version returns the WebKitGTK runtime major version.
fn C.webkit_get_major_version() u32

// webkit_get_minor_version returns the WebKitGTK runtime minor version.
fn C.webkit_get_minor_version() u32

// webkit_get_micro_version returns the WebKitGTK runtime micro version.
fn C.webkit_get_micro_version() u32

// gtk_window_new creates a top-level GTK window (type 0 = GTK_WINDOW_TOPLEVEL).
fn C.gtk_window_new(window_type i32) voidptr

// gtk_window_set_title copies `title` (UTF-8, NUL-terminated) synchronously.
fn C.gtk_window_set_title(window voidptr, title &char)

// gtk_window_set_default_size sets the default window size in pixels.
fn C.gtk_window_set_default_size(window voidptr, width i32, height i32)

// gtk_container_add adds `widget` to `container`; GTK takes its own reference.
fn C.gtk_container_add(container voidptr, widget voidptr)

// gtk_widget_show_all shows `widget` and all of its children.
fn C.gtk_widget_show_all(widget voidptr)

// gtk_widget_destroy destroys `widget`; a window destroys its children.
fn C.gtk_widget_destroy(widget voidptr)

// gtk_main runs the GTK main loop on the calling (main) thread.
fn C.gtk_main()

// gtk_main_quit exits the innermost GTK main loop.
fn C.gtk_main_quit()

// webkit_web_view_new creates a WebKitWebView owned by its container.
fn C.webkit_web_view_new() voidptr

// webkit_web_view_load_uri loads `uri` (UTF-8, NUL-terminated), copied synchronously.
fn C.webkit_web_view_load_uri(web_view voidptr, uri &char)

// webkit_web_view_evaluate_javascript evaluates `script` (UTF-8).
// A length of -1 means NUL-terminated; nil callback means fire-and-forget.
fn C.webkit_web_view_evaluate_javascript(web_view voidptr, script &char, length i64, world_name voidptr, source_uri voidptr, cancellable voidptr, callback voidptr, user_data voidptr)

// C.WebKitUserContentManager is an opaque WebKitGTK user content
// manager handle borrowed from the web view that owns it.
@[typedef]
pub struct C.WebKitUserContentManager {
}

// C.WebKitUserScript is an opaque WebKitGTK user script handle.
// It is reference counted; see webkit_user_script_unref.
@[typedef]
pub struct C.WebKitUserScript {
}

// webkit_web_view_get_user_content_manager returns the user content
// manager borrowed from `web_view`; the view owns it, so callers must
// not free it.
fn C.webkit_web_view_get_user_content_manager(web_view voidptr) voidptr

fn C.vulpi_gtk_supports_reply() bool
fn C.vulpi_gtk_register_bridge(manager voidptr, name &char) bool
fn C.vulpi_gtk_reply_bytes(ok bool, text &char, len u64) voidptr
fn C.g_bytes_get_data(bytes voidptr, size &u64) &u8
fn C.g_bytes_unref(bytes voidptr)
fn C.vulpi_gtk_reply_string(value voidptr, reply voidptr, ok bool, text &char, len u64)
fn C.vulpi_gtk_reply_undefined(value voidptr, reply voidptr)

// webkit_user_content_manager_add_script adds a user `script` to
// `manager`; the manager takes its own reference.
fn C.webkit_user_content_manager_add_script(manager voidptr, script voidptr)

// webkit_user_script_new creates a user script from `source` (UTF-8,
// NUL-terminated). `injected_frames` 0 means all frames and
// `injection_time` 0 means inject at document start (the WebKitGTK
// enum values). Nil allow/deny lists mean all origins.
fn C.webkit_user_script_new(source &char, injected_frames i32, injection_time i32, allow_list voidptr, deny_list voidptr) voidptr

// webkit_user_script_unref drops one reference to a user script.
fn C.webkit_user_script_unref(script voidptr)

// C.WebKitJavascriptResult is an opaque WebKitGTK javascript result
// handle. It is the `script-message-received` signal argument; the
// signal emission owns it, so callers must not free it.
// Header evidence: WebKitJavascriptResult.h typedefs
// `struct _WebKitJavascriptResult` and declares
// `webkit_javascript_result_get_js_value` returning `JSCValue *`.
@[typedef]
pub struct C.WebKitJavascriptResult {
}

// C.JSCValue is an opaque JavaScriptCore value handle borrowed from
// its WebKitJavascriptResult; callers must not free it.
// Header evidence: jsc/JSCValue.h declares
// `gboolean jsc_value_is_string(JSCValue *)` and
// `char *jsc_value_to_string(JSCValue *)` (caller frees with g_free).
@[typedef]
pub struct C.JSCValue {
}

// g_signal_connect_data connects a signal handler and returns its
// handler id (0 on failure in practice for a bad signal name).
// Header evidence: glib-2.0/gobject/gsignal.h declares
// `gulong g_signal_connect_data(gpointer, const gchar *, GCallback,
// gpointer, GClosureNotify, GConnectFlags)`, and the
// `g_signal_connect` macro expands to it with nil destroy_data and
// flags 0. WebKitUserContentManager.h documents connecting
// `"script-message-received::foobar"` with `G_CALLBACK(...)` before
// registering the handler name. The GIR WebKit2-4.1 entry for
// `script-message-received` (detailed, since 2.8) shows one
// `JavascriptResult` parameter, so the V callback takes
// (manager, js_result, user_data).
fn C.g_signal_connect_data(instance voidptr, detailed_signal &char, c_handler voidptr, data voidptr, destroy_data voidptr, connect_flags i32) u64

// webkit_javascript_result_get_js_value returns the JSCValue borrowed
// from `js_result`; the result owns it.
// Header evidence: WebKitJavascriptResult.h declares
// `JSCValue *webkit_javascript_result_get_js_value(WebKitJavascriptResult *)`.
fn C.webkit_javascript_result_get_js_value(js_result voidptr) voidptr

// jsc_value_is_string reports whether `value` is a JS string.
// Header evidence: jsc/JSCValue.h declares
// `gboolean jsc_value_is_string(JSCValue *)`.
fn C.jsc_value_is_string(value voidptr) bool

// jsc_value_to_string converts `value` to a newly allocated UTF-8
// string. The caller owns it and must release it with `g_free`.
// Header evidence: jsc/JSCValue.h declares
// `char *jsc_value_to_string(JSCValue *)`.
fn C.jsc_value_to_string(value voidptr) &char

// g_free releases memory allocated by GLib/JavaScriptCore, such as
// the string returned by `jsc_value_to_string`.
// Header evidence: glib-2.0/glib/gmem.h declares `void g_free(gpointer)`.
fn C.g_free(mem voidptr)

// gtk_main_level reports the nesting level of the GTK main loop.
fn C.gtk_main_level() u32

// vulpi_gtk_menu_layout prepares the window container for a menu bar and view.
fn C.vulpi_gtk_menu_layout(window voidptr, view voidptr)

// vulpi_gtk_menu_set installs or clears the GTK application menu bar.
fn C.vulpi_gtk_menu_set(window voidptr, view voidptr, entries voidptr, count i32) i32

// vulpi_gtk_menu_popup shows a GTK context menu at the pointer.
fn C.vulpi_gtk_menu_popup(window voidptr, view voidptr, entries voidptr, count i32) i32

// vulpi_linux_run_tray runs the GTK tray loop for a borrowed window.
// 0 = setup failed, 1 = quit requested, 2 = window destroyed externally.
fn C.vulpi_linux_run_tray(window voidptr, icon_name &char, tooltip &char) i32
fn C.vulpi_linux_run_tray_ex(window voidptr, app_id &char, icon_name &char, icon_png &u8, icon_png_len i32, tooltip &char, items voidptr, item_count i32, close_to_tray i32, action_cb voidptr, action_ctx voidptr) i32
fn C.vulpi_linux_tray_update_menu(items voidptr, count i32)
fn C.vulpi_linux_tray_update_tooltip(tooltip &char)
fn C.vulpi_linux_tray_set_close_to_tray(enabled i32)
fn C.vulpi_linux_tray_show()
fn C.vulpi_linux_tray_hide()
fn C.vulpi_linux_tray_toggle()
fn C.vulpi_linux_tray_quit()
fn C.vulpi_linux_tray_is_active() i32

// g_malloc allocates `n_bytes` from GLib's allocator.
fn C.g_malloc(n_bytes u64) voidptr

// g_object_ref increments one GObject reference.
fn C.g_object_ref(object voidptr) voidptr

// g_object_unref drops one GObject reference.
fn C.g_object_unref(object voidptr)

// g_signal_handler_disconnect disconnects a GLib signal handler by id.
fn C.g_signal_handler_disconnect(instance voidptr, handler_id u64)

// g_idle_add schedules `function(data)` on the default GLib main loop.
fn C.g_idle_add(function voidptr, data voidptr) u32

// g_error_new_literal creates a GLib GError with a static domain and code.
fn C.g_error_new_literal(domain u32, code i32, message &char) voidptr

// g_error_free frees a GLib GError.
fn C.g_error_free(err voidptr)

// g_quark_from_static_string interns a static GLib quark string.
fn C.g_quark_from_static_string(str &char) u32

// g_memory_input_stream_new_from_data wraps a heap buffer in a GInputStream.
fn C.g_memory_input_stream_new_from_data(data voidptr, len i64, destroy voidptr) voidptr

// webkit_user_content_manager_unregister_script_message_handler removes
// the registered script message handler `name`.
fn C.webkit_user_content_manager_unregister_script_message_handler(manager voidptr, name &char)

// webkit_web_view_get_settings returns the borrowed WebKitSettings for `web_view`.
fn C.webkit_web_view_get_settings(web_view voidptr) voidptr

// webkit_settings_set_enable_developer_extras toggles WebKitGTK DevTools.
fn C.webkit_settings_set_enable_developer_extras(settings voidptr, enabled bool)

// Set the compositing policy on this view's borrowed settings before navigation.
fn C.webkit_settings_set_hardware_acceleration_policy(settings voidptr, policy i32)

// Read the current compositing policy for comparison with WebKit's default.
fn C.webkit_settings_get_hardware_acceleration_policy(settings voidptr) i32

// webkit_settings_new returns a new owned settings object.
fn C.webkit_settings_new() voidptr

// webkit_web_view_get_uri returns the current committed/active URI of `web_view`.
fn C.webkit_web_view_get_uri(web_view voidptr) &char

// webkit_web_view_load_html loads UTF-8 HTML content with `base_uri`.
fn C.webkit_web_view_load_html(web_view voidptr, content &char, base_uri &char)

// webkit_web_view_evaluate_javascript_finish completes an async JS eval.
fn C.webkit_web_view_evaluate_javascript_finish(web_view voidptr, result voidptr, error &voidptr) voidptr

// webkit_web_context_get_default returns the default WebKitWebContext.
fn C.webkit_web_context_get_default() voidptr

// webkit_web_context_register_uri_scheme registers a custom URI scheme handler.
fn C.webkit_web_context_register_uri_scheme(context voidptr, scheme &char, callback voidptr, user_data voidptr, destroy_notify voidptr)

// webkit_web_context_get_security_manager returns the WebKitSecurityManager.
fn C.webkit_web_context_get_security_manager(context voidptr) voidptr

// webkit_security_manager_register_uri_scheme_as_secure marks `scheme` secure.
fn C.webkit_security_manager_register_uri_scheme_as_secure(security_manager voidptr, scheme &char)

// webkit_security_manager_register_uri_scheme_as_cors_enabled marks `scheme` CORS-enabled.
fn C.webkit_security_manager_register_uri_scheme_as_cors_enabled(security_manager voidptr, scheme &char)

// webkit_uri_scheme_request_get_uri returns the requested custom URI.
fn C.webkit_uri_scheme_request_get_uri(request voidptr) &char

// webkit_uri_scheme_request_finish_with_response completes a custom URI request.
fn C.webkit_uri_scheme_request_finish_with_response(request voidptr, response voidptr)

// webkit_uri_scheme_request_finish_error fails a custom URI request with GError.
fn C.webkit_uri_scheme_request_finish_error(request voidptr, error voidptr)

// webkit_uri_scheme_response_new allocates a WebKitURISchemeResponse.
fn C.webkit_uri_scheme_response_new(input_stream voidptr, stream_length i64) voidptr

// webkit_uri_scheme_response_set_status sets status code and reason phrase.
fn C.webkit_uri_scheme_response_set_status(response voidptr, status_code u32, reason_phrase &char)

// webkit_uri_scheme_response_set_content_type sets the response MIME type.
fn C.webkit_uri_scheme_response_set_content_type(response voidptr, content_type &char)

// webkit_uri_scheme_response_set_http_headers assigns SoupMessageHeaders (full transfer).
fn C.webkit_uri_scheme_response_set_http_headers(response voidptr, headers voidptr)

// soup_message_headers_new allocates SoupMessageHeaders (1 = SOUP_MESSAGE_HEADERS_RESPONSE).
fn C.soup_message_headers_new(header_type i32) voidptr

// soup_message_headers_append appends one header name/value pair.
fn C.soup_message_headers_append(hdrs voidptr, name &char, value &char)

// webkit_policy_decision_use permits a navigation policy decision.
fn C.webkit_policy_decision_use(decision voidptr)

// webkit_policy_decision_ignore rejects a navigation policy decision.
fn C.webkit_policy_decision_ignore(decision voidptr)

// webkit_navigation_policy_decision_get_navigation_action returns the action.
fn C.webkit_navigation_policy_decision_get_navigation_action(decision voidptr) voidptr

// webkit_navigation_action_get_request returns the WebKitURIRequest.
fn C.webkit_navigation_action_get_request(navigation voidptr) voidptr

// webkit_uri_request_get_uri returns the target URI string of `request`.
fn C.webkit_uri_request_get_uri(request voidptr) &char

// gtk_widget_hide hides `widget`.
fn C.gtk_widget_hide(widget voidptr)

// gtk_window_present raises/focuses `window`.
fn C.gtk_window_present(window voidptr)

// g_main_context_iteration dispatches pending GLib main context events once.
fn C.g_main_context_iteration(context voidptr, may_block bool) bool

// vulpi_gtk_open_bounded_file_stream opens a bounded stream at a byte offset.
fn C.vulpi_gtk_open_bounded_file_stream(file_path &char, start u64, length u64) voidptr

// vulpi_gtk_open_bounded_file_stream_ex opens a bounded stream with optional
// `O_NOFOLLOW` and `dev`/`ino` verification.
fn C.vulpi_gtk_open_bounded_file_stream_ex(file_path &char, start u64, length u64, nofollow i32, expected_dev u64, expected_ino u64) voidptr

// vulpi_gtk_open_bounded_fd_stream takes ownership of `fd` and returns a bounded stream.
fn C.vulpi_gtk_open_bounded_fd_stream(fd i32, start u64, length u64) voidptr

// vulpi_gtk_event_stream_new allocates a pollable event GInputStream.
fn C.vulpi_gtk_event_stream_new() voidptr

// vulpi_gtk_event_stream_push appends bytes to an active event stream (1=ok, 0=closed/full).
fn C.vulpi_gtk_event_stream_push(stream voidptr, data &char, len u64) i32

// vulpi_gtk_event_stream_close_and_unref closes and releases an event stream handle.
fn C.vulpi_gtk_event_stream_close_and_unref(stream voidptr)

// vulpi_gtk_scheme_request_method returns the HTTP method string for `request`.
fn C.vulpi_gtk_scheme_request_method(request voidptr) &char

// vulpi_gtk_scheme_request_header returns one request header value for `request`.
fn C.vulpi_gtk_scheme_request_header(request voidptr, name &char) &char

// vulpi_gtk_scheme_request_headers iterates all incoming headers via `fn_cb`.
fn C.vulpi_gtk_scheme_request_headers(request voidptr, fn_cb voidptr, user_data voidptr)

// vulpi_gtk_read_bounded_stream reads a GInputStream into a GLib buffer (`g_free`),
// distinguishing size overflow and read errors from normal EOF.
fn C.vulpi_gtk_read_bounded_stream(stream voidptr, max_body_bytes u64, out_len &i32, out_too_large &i32, out_read_error &i32) voidptr

// vulpi_gtk_scheme_request_body reads the HTTP request body stream into a GLib buffer (`g_free`).
fn C.vulpi_gtk_scheme_request_body(request voidptr, max_body_bytes u64, out_len &i32, out_too_large &i32, out_read_error &i32) voidptr

// vulpi_gtk_scheme_request_view returns the borrowed WebKitWebView for `request`.
fn C.vulpi_gtk_scheme_request_view(request voidptr) voidptr

// vulpi_gtk_scheme_request_frame_kind classifies request frame context (0=unknown, 1=main, 2=child).
fn C.vulpi_gtk_scheme_request_frame_kind(request voidptr) i32

// vulpi_gtk_gerror_message returns the message of a non-cancelled GError, or nil.
fn C.vulpi_gtk_gerror_message(err voidptr) &char

// vulpi_gtk_set_prgname sets the GLib program name if unset or default.
fn C.vulpi_gtk_set_prgname(app_id &char)

// vulpi_gtk_create_web_context creates a custom WebKitWebContext with `data_dir` / `cache_dir`.
fn C.vulpi_gtk_create_web_context(data_dir &char, cache_dir &char) voidptr

// vulpi_gtk_new_view_with_context creates a WebKitWebView on `ctx` with optional automation.
fn C.vulpi_gtk_new_view_with_context(ctx voidptr, controlled_by_automation i32) voidptr

// vulpi_gtk_idle_add schedules `fn_cb(user_data)` on the GTK main loop.
fn C.vulpi_gtk_idle_add(fn_cb voidptr, user_data voidptr) u32

// vulpi_gtk_connect_view_close connects `WebKitWebView::close` to `gtk_window_close`.
fn C.vulpi_gtk_connect_view_close(view voidptr, win voidptr) u64

// vulpi_gtk_set_automation_allowed enables WebDriver automation on `ctx`.
fn C.vulpi_gtk_set_automation_allowed(ctx voidptr, allowed i32)

// vulpi_gtk_set_automation_graceful_quit toggles graceful close on WebDriver `will-close`.
fn C.vulpi_gtk_set_automation_graceful_quit(ctx voidptr, enabled i32)

// vulpi_gtk_new_automation_view constructs a WebKitWebView with `is-controlled-by-automation` set.
fn C.vulpi_gtk_new_automation_view(ctx voidptr) voidptr

// vulpi_gtk_register_automation_view registers `view` on `ctx` for WebDriver lifecycle.
fn C.vulpi_gtk_register_automation_view(ctx voidptr, view voidptr, app_name &char)

// vulpi_gtk_register_automation_window associates `win` with `ctx` for WebDriver shutdown.
fn C.vulpi_gtk_register_automation_window(ctx voidptr, win voidptr)

// vulpi_gtk_is_controlled_by_automation reports whether `view` allows WebDriver control.
fn C.vulpi_gtk_is_controlled_by_automation(view voidptr) i32

// vulpi_gtk_settings_harden applies LinkPreconnect and WebRTC hardening toggles
// and returns a bitmask (`1` = preconnect disabled, `2` = webrtc disabled).
fn C.vulpi_gtk_settings_harden(settings voidptr, disable_preconnect i32, disable_webrtc i32) i32

// vulpi_gtk_settings_harden_with_features applies hardening toggles with explicit
// feature identifiers (for verifying missing/renamed feature detection).
fn C.vulpi_gtk_settings_harden_with_features(settings voidptr, disable_preconnect i32, disable_webrtc i32, preconnect_feature &char, webrtc_feature &char) i32

// vulpi_gtk_feature_enabled queries a WebKitSettings feature toggle (1=on, 0=off, -1=unavailable).
fn C.vulpi_gtk_feature_enabled(settings voidptr, feature_name &char) i32

// vulpi_gtk_dns_prefetch_enabled queries WebKitSettings DNS prefetching (1=on, 0=off, -1=unavailable).
fn C.vulpi_gtk_dns_prefetch_enabled(settings voidptr) i32

// vulpi_gtk_open_devtools enables developer extras and shows the WebKit inspector.
fn C.vulpi_gtk_open_devtools(view voidptr)

// vulpi_gtk_open_devtools_ex enables developer extras honoring `allow_in_release`.
fn C.vulpi_gtk_open_devtools_ex(view voidptr, allow_in_release i32)

// vulpi_gtk_connect_devtools_shortcut connects Ctrl+Shift+I inspector shortcut when enabled.
fn C.vulpi_gtk_connect_devtools_shortcut(view voidptr) u64

// vulpi_gtk_connect_load_changed connects WebKitWebView::load-changed to `fn_cb`.
fn C.vulpi_gtk_connect_load_changed(view voidptr, fn_cb voidptr, user_data voidptr) u64

// vulpi_gtk_connect_load_failed connects WebKitWebView::load-failed to `fn_cb`.
fn C.vulpi_gtk_connect_load_failed(view voidptr, fn_cb voidptr, user_data voidptr) u64

// vulpi_gtk_connect_web_process_terminated connects WebKitWebView::web-process-terminated to `fn_cb`.
fn C.vulpi_gtk_connect_web_process_terminated(view voidptr, fn_cb voidptr, user_data voidptr) u64

// vulpi_gtk_schedule_show_fallback schedules a fallback show timer for hidden windows.
fn C.vulpi_gtk_schedule_show_fallback(window voidptr, timeout_ms i32) u32

// vulpi_gtk_cancel_source removes a pending GLib timer/idle source.
fn C.vulpi_gtk_cancel_source(source_id u32)

// vulpi_gtk_setup_dbus_close_handler hooks session D-Bus close logging and exit-on-close policy.
fn C.vulpi_gtk_setup_dbus_close_handler(exit_on_close i32) i32

// vulpi_gtk_install_unix_signal_quit installs GLib Unix signal handlers for SIGINT/SIGTERM/SIGHUP.
fn C.vulpi_gtk_install_unix_signal_quit(fn_cb voidptr, user_data voidptr)

// vulpi_gtk_reset_unix_signal_quit_state resets the multi-signal force-quit counter.
fn C.vulpi_gtk_reset_unix_signal_quit_state()

// vulpi_gtk_is_visible reports whether `window` is currently visible (1/0).
fn C.vulpi_gtk_is_visible(window voidptr) i32

// gtk_widget_get_realized reports whether `widget` is realized.
fn C.gtk_widget_get_realized(widget voidptr) i32

// vulpi_gtk_window_close_now closes realized windows or destroys unrealized windows.
fn C.vulpi_gtk_window_close_now(window voidptr)

// vulpi_gtk_set_window_icon_file sets window icon from `path`.
fn C.vulpi_gtk_set_window_icon_file(window voidptr, path &char) i32

// vulpi_gtk_set_window_icon_rgba sets window icon from RGBA pixels.
fn C.vulpi_gtk_set_window_icon_rgba(window voidptr, rgba &u8, w i32, h i32) i32

// vulpi_gtk_new_view_with_options creates a WebKitWebView with optional WebContext, automation, and autoplay policy.
fn C.vulpi_gtk_new_view_with_options(ctx voidptr, controlled_by_automation i32, autoplay i32) voidptr

// vulpi_gtk_settings_set_element_fullscreen toggles DOM element.requestFullscreen() on WebKitSettings.
fn C.vulpi_gtk_settings_set_element_fullscreen(settings voidptr, enabled i32)

// vulpi_gtk_view_autoplay_policy returns the active WebKitAutoplayPolicy enum code (or -1).
fn C.vulpi_gtk_view_autoplay_policy(view voidptr) i32

// vulpi_gtk_settings_element_fullscreen_enabled reports whether enable-fullscreen is set (1/0/-1).
fn C.vulpi_gtk_settings_element_fullscreen_enabled(settings voidptr) i32

// vulpi_gtk_drag_drop_set toggles GTK drag destination acceptance on `view`.
fn C.vulpi_gtk_drag_drop_set(view voidptr, enabled i32)

// vulpi_gtk_add_user_script_allowlist adds a user script with optional newline allowlist.
fn C.vulpi_gtk_add_user_script_allowlist(manager voidptr, source &char, all_frames i32, allow_lines &char)

// vulpi_gtk_install_content_rules compiles and installs a Content Rule List asynchronously.
fn C.vulpi_gtk_install_content_rules(manager voidptr, store_dir &char, identifier &char, rules_json &char, ready_cb voidptr, user_data voidptr)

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

// vulpi_gtk_set_window_constraints configures min width/height and resizability.
fn C.vulpi_gtk_set_window_constraints(window voidptr, min_w i32, min_h i32, resizable i32)

// vulpi_gtk_set_size_constraints configures min and max window geometry hints.
fn C.vulpi_gtk_set_size_constraints(window voidptr, min_w i32, min_h i32, max_w i32, max_h i32)

// vulpi_gtk_apply_window_options applies creation-time window options to GTK3/WebKitGTK.
fn C.vulpi_gtk_apply_window_options(window voidptr, view voidptr, opts &C.VulpiWindowOptions)

// vulpi_gtk_set_decorations toggles GTK window chrome borders and titlebar.
fn C.vulpi_gtk_set_decorations(window voidptr, enabled i32)

// vulpi_gtk_set_always_on_top toggles always-on-top on X11 (returns 0 on Wayland).
fn C.vulpi_gtk_set_always_on_top(window voidptr, enabled i32) i32

// vulpi_gtk_set_always_on_bottom toggles always-on-bottom on X11 (returns 0 on Wayland).
fn C.vulpi_gtk_set_always_on_bottom(window voidptr, enabled i32) i32

// vulpi_gtk_set_resizable toggles GTK window resizability.
fn C.vulpi_gtk_set_resizable(window voidptr, enabled i32)

// vulpi_gtk_set_closable toggles GTK window deletable state.
fn C.vulpi_gtk_set_closable(window voidptr, enabled i32)

// vulpi_gtk_set_wm_functions configures X11 Motif WM functions (returns 0 on Wayland).
fn C.vulpi_gtk_set_wm_functions(window voidptr, resizable i32, minimizable i32, maximizable i32, closable i32) i32

// vulpi_gtk_center centers the window on X11 (returns 0 on Wayland).
fn C.vulpi_gtk_center(window voidptr) i32

// vulpi_gtk_is_wayland_window reports whether `window` runs on Wayland (1/0).
fn C.vulpi_gtk_is_wayland_window(window voidptr) i32

// vulpi_gtk_is_focused reports whether `window` is currently active (1/0).
fn C.vulpi_gtk_is_focused(window voidptr) i32

// vulpi_gtk_window_states reads maximized, minimized, and fullscreen flags.
fn C.vulpi_gtk_window_states(window voidptr, is_max &i32, is_min &i32, is_fs &i32)

// vulpi_gtk_maximize maximizes `window`.
fn C.vulpi_gtk_maximize(window voidptr)

// vulpi_gtk_unmaximize unmaximizes `window`.
fn C.vulpi_gtk_unmaximize(window voidptr)

// vulpi_gtk_minimize minimizes (iconifies) `window`.
fn C.vulpi_gtk_minimize(window voidptr)

// vulpi_gtk_unminimize restores (deiconifies) `window`.
fn C.vulpi_gtk_unminimize(window voidptr)

// vulpi_gtk_set_fullscreen toggles fullscreen state on `window`.
fn C.vulpi_gtk_set_fullscreen(window voidptr, enabled i32)

// vulpi_gtk_scale_factor returns the window's integer/float scale factor.
fn C.vulpi_gtk_scale_factor(window voidptr) f64

// vulpi_gtk_set_size resizes `window` in logical or physical pixels.
fn C.vulpi_gtk_set_size(window voidptr, w i32, h i32, logical i32)

// vulpi_gtk_set_position moves `window` in logical or physical pixels.
fn C.vulpi_gtk_set_position(window voidptr, x i32, y i32, logical i32)

// vulpi_gtk_get_geometry reads physical window inner size, frame size, position, and scale.
fn C.vulpi_gtk_get_geometry(window voidptr, view voidptr, inner_w &i32, inner_h &i32, outer_w &i32, outer_h &i32, outer_x &i32, outer_y &i32, scale &f64)

// vulpi_gtk_get_content_size reads the realized WebKitWebView viewport size in physical pixels.
fn C.vulpi_gtk_get_content_size(window voidptr, view voidptr, cw &i32, ch &i32)

// vulpi_gtk_monitor_count returns the number of monitors on the display.
fn C.vulpi_gtk_monitor_count(window voidptr) i32

// vulpi_gtk_monitor_at reads monitor `idx` geometry and workarea metadata into output buffers.
fn C.vulpi_gtk_monitor_at(window voidptr, idx i32, x &i32, y &i32, w &i32, h &i32, wx &i32, wy &i32, ww &i32, wh &i32, scale &f64, is_primary &i32, name_buf &char, name_cap i32) i32

// vulpi_gtk_gdk_backend_name returns `'wayland'`, `'x11'`, or `''`.
fn C.vulpi_gtk_gdk_backend_name(window voidptr) &char

// vulpi_gtk_connect_configure connects geometry change events for `window:moved` / `window:resized`.
fn C.vulpi_gtk_connect_configure(window voidptr, fn_cb voidptr, user_data voidptr) u64

// vulpi_gtk_connect_dnd connects GTK3 OS file drag-and-drop hooks on `view`.
fn C.vulpi_gtk_connect_dnd(view voidptr, fn_cb voidptr, user_data voidptr)

// vulpi_gtk_disconnect_dnd disconnects GTK3 OS file drag-and-drop hooks on `view`.
fn C.vulpi_gtk_disconnect_dnd(view voidptr, user_data voidptr)

// vulpi_gtk_decision_frame_kind classifies a navigation action decision:
// 1 = provably the main frame, 0 = provably a sub-frame, -1 = unknown.
fn C.vulpi_gtk_decision_frame_kind(decision voidptr) i32

// vulpi_gtk_response_frame_info reports 1 for the main frame's main resource,
// 0 for a sub-frame resource and -1 when unusable. `uri_out` receives the
// borrowed request URI.
fn C.vulpi_gtk_response_frame_info(decision voidptr, uri_out &&char) i32

// vulpi_gtk_permission_kind classifies a WebKitPermissionRequest into the
// integer codes decoded by `permission_kinds_from_native_code`.
fn C.vulpi_gtk_permission_kind(request voidptr) i32

// vulpi_gtk_permission_respond allows (1) or denies (0) the request.
fn C.vulpi_gtk_permission_respond(request voidptr, allow i32)

// vulpi_gtk_capture_snapshot captures the visible WebKitGTK viewport as PNG/JPEG bytes.
fn C.vulpi_gtk_capture_snapshot(view voidptr, format_code i32, quality i32, target_w i32, target_h i32, out_ptr &voidptr, out_len &i32) i32

// Wave 4 Track 1 Linux native bindings.
fn C.vulpi_gtk_start_dragging(window voidptr) i32
fn C.vulpi_gtk_start_resize_dragging(window voidptr, dir i32) i32
fn C.vulpi_gtk_connect_focus(window voidptr, fn_cb voidptr, user_data voidptr) u64
fn C.vulpi_gtk_connect_scale(window voidptr, fn_cb voidptr, user_data voidptr) u64
fn C.vulpi_gtk_connect_theme(window voidptr, fn_cb voidptr, user_data voidptr)
fn C.vulpi_gtk_get_theme(window voidptr) i32
fn C.vulpi_gtk_set_theme(window voidptr, theme_code i32)
fn C.vulpi_gtk_unity_launcher_update(app_id &char, has_progress i32, progress f64, progress_visible i32, has_count i32, count i64, count_visible i32) i32
fn C.vulpi_gtk_request_user_attention(window voidptr, kind i32)
fn C.vulpi_gtk_set_skip_taskbar(window voidptr, skip i32)
fn C.vulpi_gtk_set_background_color(window voidptr, view voidptr, r i32, g i32, b i32, a i32)
fn C.vulpi_gtk_set_cursor_icon(window voidptr, icon &char)
fn C.vulpi_gtk_set_cursor_visible(window voidptr, visible i32)
fn C.vulpi_gtk_set_cursor_position(window voidptr, x f64, y f64, logical i32) i32
fn C.vulpi_gtk_set_cursor_grab(window voidptr, grab i32) i32
fn C.vulpi_gtk_set_ignore_cursor_events(window voidptr, ignore i32)
fn C.vulpi_gtk_set_visible_on_all_workspaces(window voidptr, visible i32)

// Wave 5 Track 1 Linux native bindings (#266-#269).
fn C.vulpi_gtk_create_web_context_ex(data_dir &char, cache_dir &char, incognito i32, proxy_url &char) voidptr
fn C.vulpi_gtk_set_zoom(view voidptr, factor f64)
fn C.vulpi_gtk_get_zoom(view voidptr) f64
fn C.vulpi_gtk_set_zoom_hotkeys(view voidptr, enabled i32)
fn C.vulpi_gtk_set_user_agent(view voidptr, ua &char)
fn C.vulpi_gtk_add_init_script(view voidptr, source &char, for_all_frames i32)
fn C.vulpi_gtk_set_view_background_color(view voidptr, r i32, g i32, b i32, a i32)
fn C.vulpi_gtk_cookies_get_all(view voidptr, op_id u64, cb voidptr) i32
fn C.vulpi_gtk_cookies_get_for_url(view voidptr, url &char, op_id u64, cb voidptr) i32
fn C.vulpi_gtk_cookie_set(view voidptr, name &char, value &char, domain &char, path &char, http_only i32, secure i32, same_site &char, expires i64, op_id u64, cb voidptr) i32
fn C.vulpi_gtk_cookie_delete(view voidptr, name &char, value &char, domain &char, path &char, http_only i32, secure i32, same_site &char, expires i64, op_id u64, cb voidptr) i32
fn C.vulpi_gtk_clear_browsing_data(view voidptr, op_id u64, cb voidptr) i32
fn C.vulpi_gtk_connect_downloads(view voidptr, user_data voidptr, decide_fn voidptr, progress_fn voidptr, finished_fn voidptr)
fn C.vulpi_gtk_response_should_download(decision voidptr) i32
fn C.vulpi_gtk_policy_download(decision voidptr)
fn C.vulpi_gtk_overlay_wrap(window voidptr, primary_view voidptr) voidptr
fn C.vulpi_gtk_overlay_add_child(window voidptr, child_view voidptr, x i32, y i32, width i32, height i32, visible i32)
fn C.vulpi_gtk_overlay_set_child_bounds(window voidptr, child_view voidptr, x i32, y i32, width i32, height i32)
fn C.vulpi_gtk_overlay_remove_child(window voidptr, child_view voidptr)
fn C.vulpi_gtk_widget_focus(widget voidptr)
fn C.vulpi_gtk_widget_is_focused(widget voidptr) i32
fn C.vulpi_gtk_widget_set_visible(widget voidptr, visible i32)
fn C.vulpi_gtk_widget_is_visible(widget voidptr) i32
