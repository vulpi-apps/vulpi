// Pure-C ABI declarations shared between V (`webview_android.c.v`)
// and the Android JNI shim (`webview_android_jni.c`).
//
// Scalar and callback parameter types match V 0.5.3's emitted C types
// (`int64_t` for V `int`, `uint64_t` for V `u64`, `char *` for V `&char`)
// 1:1 so NDK clang compiles `vulpi_android.c` with zero implicit-declaration,
// int-conversion, or function-pointer-type warnings.

#ifndef VULPI_WEBVIEW_ANDROID_JNI_H
#define VULPI_WEBVIEW_ANDROID_JNI_H

#include <stdint.h>

typedef void (*VulpiAndroidMessageCallback)(void *ctx, char *raw, uint64_t raw_len,
    char *origin, int64_t is_main_frame);
typedef void (*VulpiAndroidSchemeCallback)(void *ctx, void *resp_ctx, char *uri,
    char *method, char *range_hdr);
typedef int64_t (*VulpiAndroidNavCallback)(void *ctx, char *url, int64_t is_main_frame);
typedef void (*VulpiAndroidDispatchFn)(void *data);
typedef void (*VulpiAndroidLifecycleCallback)(void *ctx, int64_t event_code);
typedef void (*VulpiAndroidEvalCallback)(uint64_t eval_id, char *result, char *err_msg);
typedef void (*VulpiAndroidDeepLinkCallback)(void *ctx, char *url);
typedef int64_t (*VulpiAndroidBackCallback)(void *ctx);

int64_t vulpi_android_has_attached_activity(void);
void *vulpi_android_get_jvm(void);
void *vulpi_android_get_activity(void);
void *vulpi_android_get_bridge_class(void);
void vulpi_android_set_lifecycle_callback(VulpiAndroidLifecycleCallback cb, void *ctx);
void vulpi_android_set_deep_link_callback(VulpiAndroidDeepLinkCallback cb, void *ctx);
void vulpi_android_set_back_callback(VulpiAndroidBackCallback cb, void *ctx);
void *vulpi_android_create(const char *title, const char *url, const char *bridge_script,
    int64_t debug, int64_t allow_subframes, int64_t max_payload_bytes,
    VulpiAndroidMessageCallback msg_cb, VulpiAndroidSchemeCallback scheme_cb,
    VulpiAndroidNavCallback nav_cb, void *ctx);
void vulpi_android_navigate(void *handle_ptr, const char *url);
void vulpi_android_load_html(void *handle_ptr, const char *html);
void vulpi_android_eval(void *handle_ptr, const char *js);
void vulpi_android_eval_result(void *handle_ptr, uint64_t eval_id, const char *js,
    VulpiAndroidEvalCallback cb);
void vulpi_android_set_title(void *handle_ptr, const char *title);
void vulpi_android_set_status_bar(void *handle_ptr, int64_t style_code, uint32_t bg_argb,
    int64_t has_bg, int64_t overlay, int64_t visible);
int64_t vulpi_android_check_permission(int64_t kind_code);
int64_t vulpi_android_request_permission(int64_t kind_code);
void vulpi_android_run(void *handle_ptr);
void vulpi_android_close(void *handle_ptr);
void vulpi_android_destroy(void *handle_ptr);
void vulpi_android_dispatch_main(VulpiAndroidDispatchFn fn, void *data);
void vulpi_android_scheme_reply(void *resp_ctx, int64_t status, const char *reason,
    const char *mime_type, const char *headers_block, const void *body, int64_t body_len);
int64_t vulpi_android_webview_version(char *buf, int64_t buf_len);
int64_t vulpi_android_capture_snapshot(void *handle_ptr, int64_t format_code, int64_t quality,
    int64_t target_w, int64_t target_h, void **out_ptr, int64_t *out_len);
void vulpi_android_register_notification_cb(void *cb);
void vulpi_android_free_bytes(void *ptr);

#endif
