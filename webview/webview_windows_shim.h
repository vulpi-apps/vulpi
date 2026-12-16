// Windows WebView2 shim header for vulpi.webview.
//
// Plain-C ABI included by webview_windows.c.v into V's generated
// translation unit on Windows only. All COM, WRL-style refcounting,
// Win32 and WebView2 code lives in webview_windows_shim.cpp.
#ifndef VULPI_WEBVIEW_WINDOWS_SHIM_H
#define VULPI_WEBVIEW_WINDOWS_SHIM_H

#include "menu_native.h"

#ifdef __cplusplus
extern "C" {
#endif

// VulpiWv2MessageCallback borrows the UTF-8 message, frame source URL and
// top-level URL. All three pointers are valid only during the callback.
typedef void (*VulpiWv2MessageCallback)(void *ctx, const char *text, const char *source_url, const char *top_url);

// VulpiWv2SchemeCallback handles a custom scheme request synchronously.
typedef void (*VulpiWv2SchemeCallback)(void *ctx, void *req_ctx, const char *uri,
    const char *method, const char *range_hdr);

// VulpiWv2NavCallback returns 1 to allow navigation/popup, 0 to cancel.
typedef int (*VulpiWv2NavCallback)(void *ctx, const char *url, int is_popup, int is_main_frame);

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

// vulpi_wv2_runtime_version writes the installed WebView2 runtime version as
// UTF-8 into `buf`; returns 0 on success.
int vulpi_wv2_runtime_version(char *buf, int buf_len);

// vulpi_wv2_init_dispatcher initializes the main-thread message-only window.
void vulpi_wv2_init_dispatcher(void);

// vulpi_wv2_scheme_reply completes a WebResourceRequested callback synchronously.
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

// vulpi_wv2_set_content_rules_active toggles WebView2 WebResourceRequested rule filtering.
void vulpi_wv2_set_content_rules_active(void *handle, int active);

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

// vulpi_wv2_is_maximized reports whether the Win32 window is zoomed (1/0).
int vulpi_wv2_is_maximized(void *handle);

// vulpi_wv2_is_minimized reports whether the Win32 window is iconic (1/0).
int vulpi_wv2_is_minimized(void *handle);

// vulpi_wv2_is_fullscreen reports whether the Win32 window is fullscreen (1/0).
int vulpi_wv2_is_fullscreen(void *handle);

// vulpi_wv2_set_fullscreen toggles borderless monitor fullscreen on Win32.
void vulpi_wv2_set_fullscreen(void *handle, int enabled);

// vulpi_wv2_get_geometry reads client size, frame size, position, and scale factor.
void vulpi_wv2_get_geometry(void *handle, int *inner_w, int *inner_h,
    int *outer_w, int *outer_h, int *outer_x, int *outer_y, double *out_scale);

// vulpi_wv2_monitor_count returns the number of connected Win32 monitors.
int vulpi_wv2_monitor_count(void);

// vulpi_wv2_monitor_at reads monitor `idx` metadata into output parameters.
int vulpi_wv2_monitor_at(int idx, int *x, int *y, int *w, int *h,
    double *scale, int *is_primary, char *name_buf, int name_cap);

// vulpi_wv2_open_devtools opens WebView2 DevTools.
void vulpi_wv2_open_devtools(void *handle);

// vulpi_wv2_is_closed reports the handle closed flag (1/0).
int vulpi_wv2_is_closed(void *handle);

// vulpi_wv2_run runs the Win32 message loop until WM_QUIT/close.
void vulpi_wv2_run(void *handle);

// Install a window menu bar or clear it when count is zero.
int vulpi_wv2_menu_set(void *handle, const VulpiMenuEntry *entries, int count);

// Queue a native popup at the pointer; it is tracked by the message loop.
int vulpi_wv2_menu_popup(void *handle, const VulpiMenuEntry *entries, int count);

// vulpi_wv2_run_tray runs with a notification icon; 0 means setup failure.
int vulpi_wv2_run_tray(void *handle, const char *icon_name, const char *tooltip);

// vulpi_wv2_dispatch_main posts `fn(data)` to the main-thread message loop.
void vulpi_wv2_dispatch_main(VulpiWv2DispatchFn fn, void *data);

int vulpi_wv2_bounds_get(void *handle, int *x, int *y, int *w, int *h, int *position);
int vulpi_wv2_bounds_set(void *handle, int x, int y, int w, int h, int position);
int vulpi_wv2_capture_snapshot(void *handle, int format_code, int quality, void **out_ptr, int *out_len);
void vulpi_wv2_free_bytes(void *ptr);

#ifdef __cplusplus
}
#endif

#endif
