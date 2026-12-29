// Windows WebView2 shim header for vulpi.webview.
//
// Plain-C ABI included by webview_windows.c.v into V's generated
// translation unit on Windows only. All COM, WRL-style refcounting,
// Win32 and WebView2 code lives in webview_windows_shim.cpp.
#ifndef VULPI_WEBVIEW_WINDOWS_SHIM_H
#define VULPI_WEBVIEW_WINDOWS_SHIM_H

#include "menu_native.h"
#include "tray_native.h"
#include "window_options_native.h"

#ifdef __cplusplus
extern "C" {
#endif

// VulpiWv2MessageCallback borrows the UTF-8 message, frame source URL and
// top-level URL. All three pointers are valid only during the callback.
typedef void (*VulpiWv2MessageCallback)(void *ctx, const char *text, const char *source_url, const char *top_url);

// VulpiWv2SchemeCallback handles a custom scheme request (sync or async deferral).
typedef void (*VulpiWv2SchemeCallback)(void *ctx, void *req_ctx, const char *uri,
    const char *method, const char *range_hdr);

// VulpiWv2HeaderCallback iterates incoming request headers for a scheme task.
typedef void (*VulpiWv2HeaderCallback)(void *ctx, const char *name, const char *value);

// VulpiWv2OversizeCallback notifies V of an oversized WebMessage envelope prefix.
typedef void (*VulpiWv2OversizeCallback)(void *ctx, const char *prefix);

// VulpiWv2BodyLimitCallback returns a per-command request body limit in bytes (<= 0 = default).
typedef int (*VulpiWv2BodyLimitCallback)(void *ctx, const char *uri);

// VulpiWv2PageLoadCallback notifies V of main-frame navigation phases (0=started, 1=committed, 2=finished).
typedef void (*VulpiWv2PageLoadCallback)(void *ctx, int phase, const char *url);

// VulpiWv2LoadFailedCallback notifies V when navigation completes with a non-cancelled error.
typedef void (*VulpiWv2LoadFailedCallback)(void *ctx, const char *url, const char *err_msg, int err_code);

// VulpiWv2ProcessTermCallback notifies V when the WebView2 browser/renderer process fails.
typedef void (*VulpiWv2ProcessTermCallback)(void *ctx, int kind_code);

// VulpiWv2CloseCallback returns 1 to veto closing the window, 0 to allow close.
typedef int (*VulpiWv2CloseCallback)(void *ctx);

// VulpiWv2NavCallback returns 1 to allow navigation/popup, 0 to cancel.
// phase: 0=request, 1=new_window(popup); is_main_frame: 1=main, 0=subframe.
typedef int (*VulpiWv2NavCallback)(void *ctx, int phase, const char *url, int is_main_frame);

// VulpiWv2RuleCallback returns 1 to block a subresource request under content rules.
typedef int (*VulpiWv2RuleCallback)(void *ctx, const char *url, const char *resource_type);

// VulpiWv2EvalCallback receives the eval_result outcome.
typedef void (*VulpiWv2EvalCallback)(unsigned long long eval_id, const char *result, const char *err_msg);

// VulpiWv2DispatchFn runs a queued callback on the Win32 main thread.
typedef void (*VulpiWv2DispatchFn)(void *data);

// VulpiWv2GeometryCallback notifies V of WM_MOVE / WM_SIZE events.
typedef void (*VulpiWv2GeometryCallback)(void *ctx, int is_resize, int a, int b);

// VulpiWv2DndCallback notifies V of main-webview OS file drag-and-drop transitions.
typedef void (*VulpiWv2DndCallback)(void *ctx, int kind, const char * const *paths, int count, double x, double y);

// Wave 4 Track 1 window event callbacks.
typedef void (*VulpiWv2FocusCallback)(void *ctx, int focused);
typedef void (*VulpiWv2ScaleCallback)(void *ctx, double scale, int width, int height);
typedef void (*VulpiWv2ThemeCallback)(void *ctx, int is_dark);
typedef void (*VulpiWv2DestroyedCallback)(void *ctx);

// Wave 5 Track 1 callbacks (#267, #268).
typedef void (*VulpiWv2CookiesCallback)(unsigned long long op_id, const char *json, const char *err_msg);
typedef void (*VulpiWv2VoidCallback)(unsigned long long op_id, const char *err_msg);
typedef int (*VulpiWv2DownloadDecideCallback)(void *ctx, const char *dl_id, const char *url,
    const char *suggested_filename, const char *source_uri, char *dest_buf, int dest_cap);
typedef void (*VulpiWv2DownloadProgressCallback)(void *ctx, const char *dl_id, const char *url,
    const char *dest, unsigned long long received, unsigned long long total);
typedef void (*VulpiWv2DownloadFinishedCallback)(void *ctx, const char *dl_id, const char *url,
    const char *dest, int success, const char *err_msg);

// vulpi_wv2_runtime_version writes the installed WebView2 runtime version as
// UTF-8 into `buf`; returns 0 on success.
int vulpi_wv2_runtime_version(char *buf, int buf_len);

// vulpi_wv2_init_dispatcher initializes the main-thread message-only window.
void vulpi_wv2_init_dispatcher(void);

// vulpi_wv2_scheme_request_headers iterates incoming HTTP request headers.
void vulpi_wv2_scheme_request_headers(void *req_ctx, VulpiWv2HeaderCallback cb, void *ctx);

// vulpi_wv2_scheme_request_frame_info extracts frame kind and Origin header.
void vulpi_wv2_scheme_request_frame_info(void *req_ctx, int *out_frame_kind, char *origin_buf, int origin_cap);

// vulpi_wv2_scheme_request_body copies incoming HTTP request body bytes (`vulpi_wv2_free_bytes`).
void *vulpi_wv2_scheme_request_body(void *req_ctx, int *out_len);

// vulpi_wv2_scheme_request_body_status reports body overflow or stream read errors.
void vulpi_wv2_scheme_request_body_status(void *req_ctx, int *out_too_large, int *out_read_error);

// vulpi_wv2_scheme_reply completes a WebResourceRequested callback (sync or async).
void vulpi_wv2_scheme_reply(void *req_ctx, int status, const char *reason,
    const char *mime_type, const char *headers_block, const char *file_path,
    unsigned long long range_start, unsigned long long range_end, int is_partial,
    const void *body, int body_len);

// vulpi_wv2_create builds the Win32 window and WebView2 controller.
void *vulpi_wv2_create(const char *title, int width, int height,
    const char *adapter_and_bridge_script, const char *user_data_folder,
    const char *app_id, const char *custom_schemes_csv, int min_width,
    int min_height, int resizable, int drag_drop_enabled, int debug,
    int visible, int exit_on_last, int automation, int disable_preconnect,
    int disable_webrtc, int has_content_rules, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2SchemeCallback scheme_cb,
    VulpiWv2NavCallback nav_cb, VulpiWv2RuleCallback rule_cb,
    VulpiWv2GeometryCallback geo_cb, VulpiWv2DndCallback dnd_cb,
    void *ctx, int timeout_ms, long *out_hresult);

// vulpi_wv2_create_with_options builds the Win32 window and WebView2 controller with full window options.
void *vulpi_wv2_create_with_options(const char *title, int width, int height,
    const char *adapter_and_bridge_script, const char *user_data_folder,
    const char *app_id, const char *custom_schemes_csv,
    const VulpiWindowOptions *opts, int drag_drop_enabled, int debug,
    int allow_devtools_release, int visible, int exit_on_last, int automation,
    int disable_preconnect, int disable_webrtc, int has_content_rules,
    int graceful_signal_quit, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2OversizeCallback oversize_cb,
    VulpiWv2SchemeCallback scheme_cb, VulpiWv2NavCallback nav_cb,
    VulpiWv2PageLoadCallback page_load_cb, VulpiWv2CloseCallback close_cb,
    VulpiWv2RuleCallback rule_cb, VulpiWv2GeometryCallback geo_cb,
    VulpiWv2DndCallback dnd_cb, int *harden_mask_out, void *ctx,
    int timeout_ms, long *out_hresult);

// vulpi_wv2_create_ex builds the Win32 window and WebView2 controller with extended lifecycle hooks.
void *vulpi_wv2_create_ex(const char *title, int width, int height,
    const char *adapter_and_bridge_script, const char *user_data_folder,
    const char *app_id, const char *custom_schemes_csv, int min_width,
    int min_height, int resizable, int drag_drop_enabled, int debug,
    int allow_devtools_release, int visible, int exit_on_last, int automation,
    int disable_preconnect, int disable_webrtc, int has_content_rules,
    int graceful_signal_quit, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2OversizeCallback oversize_cb,
    VulpiWv2SchemeCallback scheme_cb, VulpiWv2NavCallback nav_cb,
    VulpiWv2PageLoadCallback page_load_cb, VulpiWv2CloseCallback close_cb,
    VulpiWv2RuleCallback rule_cb, VulpiWv2GeometryCallback geo_cb,
    VulpiWv2DndCallback dnd_cb, int *harden_mask_out, void *ctx,
    int timeout_ms, long *out_hresult);

// vulpi_wv2_set_content_rules_active toggles WebView2 WebResourceRequested rule filtering.
void vulpi_wv2_set_content_rules_active(void *handle, int active);

// vulpi_wv2_set_lifecycle_callbacks registers navigation failure and process failed callbacks.
void vulpi_wv2_set_lifecycle_callbacks(void *handle, VulpiWv2LoadFailedCallback load_failed_cb, VulpiWv2ProcessTermCallback process_term_cb);

// vulpi_wv2_set_payload_limit_hooks updates the max payload ceiling and per-command URI body limit callback.
void vulpi_wv2_set_payload_limit_hooks(void *handle, int max_payload_bytes, VulpiWv2BodyLimitCallback body_limit_cb);

// vulpi_wv2_set_devtools_shortcut toggles Ctrl+Shift+I devtools shortcut in non-release builds.
void vulpi_wv2_set_devtools_shortcut(void *handle, int enabled);

// vulpi_wv2_schedule_show_fallback schedules auto-show of a hidden window after `timeout_ms`.
void vulpi_wv2_schedule_show_fallback(void *handle, int timeout_ms);

// vulpi_wv2_destroy closes the controller/window and quits only on the last window.
void vulpi_wv2_destroy(void *handle);

// vulpi_wv2_navigate loads `url` (UTF-8, copied synchronously).
void vulpi_wv2_navigate(void *handle, const char *url);

// vulpi_wv2_load_html loads raw UTF-8 HTML via NavigateToString.
void vulpi_wv2_load_html(void *handle, const char *html);

// vulpi_wv2_eval evaluates `script` (UTF-8) fire-and-forget via ExecuteScript.
void vulpi_wv2_eval(void *handle, const char *script);

// vulpi_wv2_eval_result evaluates `script` and invokes `cb` with result/error.
void vulpi_wv2_eval_result(void *handle, const char *script,
    VulpiWv2EvalCallback cb, unsigned long long eval_id);

// vulpi_wv2_set_title sets the Win32 window title (UTF-8, copied).
void vulpi_wv2_set_title(void *handle, const char *title);

// vulpi_wv2_show shows the Win32 window and WebView2 controller.
void vulpi_wv2_show(void *handle);

// vulpi_wv2_hide hides the Win32 window and WebView2 controller.
void vulpi_wv2_hide(void *handle);

// vulpi_wv2_focus focuses the Win32 window.
void vulpi_wv2_focus(void *handle);

// vulpi_wv2_is_focused reports whether `handle` currently holds focus (1/0).
int vulpi_wv2_is_focused(void *handle);

// vulpi_wv2_scale_factor returns the DPI scale factor (`dpi / 96.0`).
double vulpi_wv2_scale_factor(void *handle);

// vulpi_wv2_set_size resizes the window in logical or physical pixels.
void vulpi_wv2_set_size(void *handle, int w, int h, int logical);

// vulpi_wv2_set_position moves the window in logical or physical coordinates.
void vulpi_wv2_set_position(void *handle, int x, int y, int logical);

// vulpi_wv2_maximize maximizes the Win32 window.
void vulpi_wv2_maximize(void *handle);

// vulpi_wv2_unmaximize restores a maximized Win32 window.
void vulpi_wv2_unmaximize(void *handle);

// vulpi_wv2_minimize minimizes the Win32 window.
void vulpi_wv2_minimize(void *handle);

// vulpi_wv2_unminimize restores a minimized Win32 window.
void vulpi_wv2_unminimize(void *handle);

// vulpi_wv2_is_maximized reports whether the Win32 window is zoomed (1/0).
int vulpi_wv2_is_maximized(void *handle);

// vulpi_wv2_is_minimized reports whether the Win32 window is iconic (1/0).
int vulpi_wv2_is_minimized(void *handle);

// vulpi_wv2_is_fullscreen reports whether the Win32 window is fullscreen (1/0).
int vulpi_wv2_is_fullscreen(void *handle);

// vulpi_wv2_set_fullscreen toggles borderless monitor fullscreen on Win32.
void vulpi_wv2_set_fullscreen(void *handle, int enabled);

// vulpi_wv2_set_decorations toggles Win32 window chrome borders and caption.
void vulpi_wv2_set_decorations(void *handle, int enabled);

// vulpi_wv2_set_always_on_top pins or unpins the Win32 window above normal windows.
void vulpi_wv2_set_always_on_top(void *handle, int enabled);

// vulpi_wv2_set_always_on_bottom pins or unpins the Win32 window below normal windows.
void vulpi_wv2_set_always_on_bottom(void *handle, int enabled);

// vulpi_wv2_set_resizable toggles WS_THICKFRAME resizability on Win32.
void vulpi_wv2_set_resizable(void *handle, int enabled);

// vulpi_wv2_set_closable toggles SC_CLOSE and user close veto on Win32.
void vulpi_wv2_set_closable(void *handle, int enabled);

// vulpi_wv2_set_minimizable toggles WS_MINIMIZEBOX on Win32.
void vulpi_wv2_set_minimizable(void *handle, int enabled);

// vulpi_wv2_set_maximizable toggles WS_MAXIMIZEBOX on Win32.
void vulpi_wv2_set_maximizable(void *handle, int enabled);

// vulpi_wv2_set_min_size updates WM_GETMINMAXINFO minimum dimensions (0 clears an axis).
void vulpi_wv2_set_min_size(void *handle, int w, int h);

// vulpi_wv2_set_max_size updates WM_GETMINMAXINFO maximum dimensions (0 clears an axis).
void vulpi_wv2_set_max_size(void *handle, int w, int h);

// vulpi_wv2_center centers the Win32 window on its current monitor work area.
void vulpi_wv2_center(void *handle);

// vulpi_wv2_get_geometry reads client size, frame size, position, and scale factor.
void vulpi_wv2_get_geometry(void *handle, int *inner_w, int *inner_h,
    int *outer_w, int *outer_h, int *outer_x, int *outer_y, double *out_scale);

// vulpi_wv2_monitor_count returns the number of connected Win32 monitors.
int vulpi_wv2_monitor_count(void);

// vulpi_wv2_monitor_at reads monitor `idx` metadata into output parameters.
int vulpi_wv2_monitor_at(int idx, int *x, int *y, int *w, int *h,
    double *scale, int *is_primary, char *name_buf, int name_cap);

// vulpi_wv2_monitor_at_ex reads monitor `idx` geometry and work area metadata.
int vulpi_wv2_monitor_at_ex(int idx, int *x, int *y, int *w, int *h,
    int *wx, int *wy, int *ww, int *wh, double *scale, int *is_primary,
    char *name_buf, int name_cap);

// vulpi_wv2_open_devtools opens WebView2 DevTools.
void vulpi_wv2_open_devtools(void *handle);

// vulpi_wv2_open_devtools_ex opens DevTools honoring `allow_in_release`.
void vulpi_wv2_open_devtools_ex(void *handle, int allow_in_release);

void *vulpi_wv2_native_window(void *handle);
void *vulpi_wv2_native_webview(void *handle);
int vulpi_wv2_is_visible(void *handle);
int vulpi_wv2_set_window_icon_file(void *handle, const char *path);
int vulpi_wv2_set_window_icon_rgba(void *handle, const unsigned char *rgba, int w, int h);
void vulpi_wv2_set_menu_hooks(void *handle, VulpiMenuCheckToggleFn check_fn, void *check_ctx, const char *closed_script);
void vulpi_wv2_menu_set_action_cb(void *cb);

// vulpi_wv2_is_closed reports the handle closed flag (1/0).
int vulpi_wv2_is_closed(void *handle);

// vulpi_wv2_run runs the Win32 message loop until WM_QUIT/close.
void vulpi_wv2_run(void *handle);

// Install a window menu bar or clear it when count is zero.
int vulpi_wv2_menu_set(void *handle, const VulpiMenuEntry *entries, int count);

// Update native Win32 menu item enabled state in-place without rebuilding HMENU.
int vulpi_wv2_menu_update_item_enabled(void *handle, const char *id, int enabled);

// Update native Win32 menu item check state in-place without rebuilding HMENU.
int vulpi_wv2_menu_update_item_checked(void *handle, const char *id, int checked);

// Update a single Win32 menu item accelerator and label in-place.
int vulpi_wv2_menu_update_item_accelerator(void *handle, const char *id, const char *accel);

// Atomically update multiple Win32 menu item accelerators and HACCEL in-place.
int vulpi_wv2_menu_update_accelerators(void *handle, const char * const *ids,
    const char * const *accels, int count);

// Queue a native popup at the pointer; it is tracked by the message loop.
int vulpi_wv2_menu_popup(void *handle, const VulpiMenuEntry *entries, int count);

// Queue a native popup at optional client coordinates `(x, y)` with optional closed script.
int vulpi_wv2_menu_popup_at(void *handle, const VulpiMenuEntry *entries, int count,
    int has_pos, double x, double y, const char *closed_script);

// vulpi_wv2_run_tray runs with a notification icon; 0 means setup failure.
int vulpi_wv2_run_tray(void *handle, const char *icon_name, const char *tooltip);

// vulpi_wv2_run_tray_ex runs with a notification icon, custom PNG icon, dynamic menu, and callback.
int vulpi_wv2_run_tray_ex(void *handle, const char *icon_name,
    const unsigned char *icon_png, int icon_png_len,
    const char *tooltip,
    const VulpiTrayMenuItem *items, int item_count,
    int close_to_tray,
    VulpiTrayActionCb action_cb, void *action_ctx);

void vulpi_wv2_tray_update_menu(const VulpiTrayMenuItem *items, int count);
void vulpi_wv2_tray_update_tooltip(const char *tooltip);
void vulpi_wv2_tray_set_close_to_tray(int enabled);
void vulpi_wv2_tray_show(void);
void vulpi_wv2_tray_hide(void);
void vulpi_wv2_tray_toggle(void);
void vulpi_wv2_tray_quit(void);
int vulpi_wv2_tray_is_active(void);

// vulpi_wv2_dispatch_main posts `fn(data)` to the main-thread message loop.
void vulpi_wv2_dispatch_main(VulpiWv2DispatchFn fn, void *data);

int vulpi_wv2_bounds_get(void *handle, int *x, int *y, int *w, int *h, int *position);
int vulpi_wv2_bounds_set(void *handle, int x, int y, int w, int h, int position);
int vulpi_wv2_capture_snapshot(void *handle, int format_code, int quality, void **out_ptr, int *out_len);
void vulpi_wv2_free_bytes(void *ptr);

// Wave 4 Track 1 Windows native bindings.
void vulpi_wv2_set_polish_callbacks(void *handle, VulpiWv2FocusCallback focus_cb,
    VulpiWv2ScaleCallback scale_cb, VulpiWv2ThemeCallback theme_cb,
    VulpiWv2DestroyedCallback destroyed_cb);
int vulpi_wv2_start_dragging(void *handle);
int vulpi_wv2_start_resize_dragging(void *handle, int dir);
int vulpi_wv2_get_theme(void *handle);
void vulpi_wv2_set_theme(void *handle, int theme_code);
int vulpi_wv2_set_progress_bar(void *handle, int status, int progress);
int vulpi_wv2_set_overlay_icon_file(void *handle, const char *path);
int vulpi_wv2_set_overlay_icon_rgba(void *handle, const unsigned char *rgba, int w, int h);
void vulpi_wv2_clear_overlay_icon(void *handle);
void vulpi_wv2_request_user_attention(void *handle, int kind);
int vulpi_wv2_set_skip_taskbar(void *handle, int skip);
int vulpi_wv2_set_effects(void *handle, int effect);
int vulpi_wv2_set_content_protected(void *handle, int enabled);
void vulpi_wv2_set_background_color(void *handle, int r, int g, int b, int a);
void vulpi_wv2_set_cursor_icon(void *handle, const char *icon);
void vulpi_wv2_set_cursor_visible(void *handle, int visible);
int vulpi_wv2_set_cursor_position(void *handle, double x, double y, int logical);
int vulpi_wv2_set_cursor_grab(void *handle, int grab);
void vulpi_wv2_set_ignore_cursor_events(void *handle, int ignore);
void vulpi_wv2_set_shadow(void *handle, int enabled);

// Wave 5 Track 1 Windows native bindings (#266-#269).
void vulpi_wv2_set_zoom(void *handle, double factor);
double vulpi_wv2_get_zoom(void *handle);
void vulpi_wv2_set_zoom_hotkeys(void *handle, int enabled);
void vulpi_wv2_set_user_agent(void *handle, const char *ua);
void vulpi_wv2_add_init_script(void *handle, const char *source);
void vulpi_wv2_set_download_callbacks(void *handle,
    VulpiWv2DownloadDecideCallback decide_cb,
    VulpiWv2DownloadProgressCallback progress_cb,
    VulpiWv2DownloadFinishedCallback finished_cb);
int vulpi_wv2_cookies_get_for_url(void *handle, const char *url,
    unsigned long long op_id, VulpiWv2CookiesCallback cb);
int vulpi_wv2_cookie_set(void *handle, const char *name, const char *value,
    const char *domain, const char *path, int http_only, int secure,
    const char *same_site, long long expires, unsigned long long op_id, VulpiWv2VoidCallback cb);
int vulpi_wv2_cookie_delete(void *handle, const char *name, const char *domain,
    const char *path, unsigned long long op_id, VulpiWv2VoidCallback cb);
int vulpi_wv2_clear_browsing_data(void *handle, unsigned long long op_id, VulpiWv2VoidCallback cb);
void *vulpi_wv2_child_create(void *parent_handle, double x, double y, double w, double h,
    int visible, int focused, int transparent, int has_bg, int bg_r, int bg_g, int bg_b, int bg_a,
    int incognito, const char *data_store_id, const char *user_agent, double zoom, int zoom_hotkeys,
    const char *bridge_script, const char *custom_schemes_csv, int debug, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2SchemeCallback scheme_cb, void *ctx, int timeout_ms);
void vulpi_wv2_child_add_init_script(void *child, const char *source);
void vulpi_wv2_child_navigate(void *child, const char *url);
void vulpi_wv2_child_eval(void *child, const char *script);
void vulpi_wv2_child_set_bounds(void *child, double x, double y, double w, double h);
void vulpi_wv2_child_focus(void *child);
int vulpi_wv2_child_is_focused(void *child);
void vulpi_wv2_child_set_visible(void *child, int visible);
void vulpi_wv2_child_set_zoom(void *child, double factor);
double vulpi_wv2_child_get_zoom(void *child);
void vulpi_wv2_child_set_background_color(void *child, int r, int g, int b, int a);
void vulpi_wv2_child_destroy(void *child);
void vulpi_wv2_focus_primary_webview(void *handle);

#ifdef __cplusplus
}
#endif

#endif
