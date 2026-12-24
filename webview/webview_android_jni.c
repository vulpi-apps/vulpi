// Android JNI bridge shim for vulpi.webview (Android WebView + Activity).
//
// Compiled into the app's native shared library alongside V's `-os android`
// C output (`-Dmain=vulpi_v_main -llog -landroid`).
//
// Thread & GC safety:
//   - JavaBridge.postMessage, WebViewClient.shouldInterceptRequest,
//     shouldOverrideUrlLoading, and nativeEvalResult can run on Chromium/WebView
//     or UI threads not created via GC_pthread_create. Every JNI entry point
//     copies Java strings synchronously in pure C first, registers the thread
//     with Boehm GC when needed via GC_register_my_thread, calls V, and
//     unregisters before returning to the JVM.
//   - Callback parameter types match V 0.5.3's emitted C types (`int64_t`,
//     `uint64_t`, `char *`) 1:1.

#include "webview_android_jni.h"

#include <jni.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef __ANDROID__
#include <android/log.h>
#define VULPI_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, "VulpiJNI", __VA_ARGS__)
#else
#define VULPI_LOGE(...) fprintf(stderr, "VulpiJNI: " __VA_ARGS__) // DevSkim: ignore DS154189
#endif

#ifndef GC_THREADS
#define GC_THREADS 1
#endif

#if defined(__has_include)
#  if __has_include(<gc.h>)
#    include <gc.h>
#    define VULPI_HAS_GC_H 1
#  elif __has_include(<gc/gc.h>)
#    include <gc/gc.h>
#    define VULPI_HAS_GC_H 1
#  endif
#endif

#ifndef VULPI_HAS_GC_H
struct vulpi_gc_stack_base {
	void *mem_base;
	void *reg_base;
};
extern int GC_thread_is_registered(void) __attribute__((weak));
extern int GC_get_stack_base(struct vulpi_gc_stack_base *) __attribute__((weak));
extern int GC_register_my_thread(const struct vulpi_gc_stack_base *) __attribute__((weak));
extern int GC_unregister_my_thread(void) __attribute__((weak));
extern void GC_init(void) __attribute__((weak));
extern void GC_allow_register_threads(void) __attribute__((weak));
#endif

// V's entry point when compiled with `-Dmain=vulpi_v_main`.
extern int vulpi_v_main(int argc, char **argv) __attribute__((weak));

typedef struct VulpiAndroidHandle {
	VulpiAndroidMessageCallback msg_cb;
	VulpiAndroidSchemeCallback scheme_cb;
	VulpiAndroidNavCallback nav_cb;
	void *ctx;
	char *title;
	char *last_url;
	char *bridge_script;
	int debug;
	int allow_subframes;
	int max_payload_bytes;
	int closed;
	struct VulpiAndroidHandle *next;
} VulpiAndroidHandle;

typedef struct VulpiAndroidSchemeResult {
	int status;
	char *reason;
	char *mime_type;
	char *headers_block;
	void *body;
	int body_len;
	int ok;
} VulpiAndroidSchemeResult;

typedef struct VulpiGcGuard {
	int registered;
} VulpiGcGuard;

static pthread_mutex_t g_jni_mu = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *g_jvm = NULL;
static jobject g_activity = NULL;
static jobject g_bridge_obj = NULL;
static jclass g_bridge_cls = NULL;
static int g_v_main_started = 0;

typedef void (*VulpiGeoWatchNativeCb)(const char *, double, double, double, double, double, double, int64_t, const char *);
typedef void (*VulpiKeyboardNativeCb)(int, int, int);
typedef void (*VulpiPushTokenNativeCb)(const char *, const char *, const char *, const char *);
typedef void (*VulpiPushMsgNativeCb)(const char *, const char *, const char *, const char *, int, const char *, const char *, int);
typedef void (*VulpiNotifActivatedNativeCb)(const char *, const char *);

static VulpiGeoWatchNativeCb g_geo_watch_cb = NULL;
static VulpiKeyboardNativeCb g_keyboard_ev_cb = NULL;
static VulpiPushTokenNativeCb g_push_token_cb = NULL;
static VulpiPushMsgNativeCb g_push_msg_cb = NULL;
static VulpiNotifActivatedNativeCb g_notif_activated_cb = NULL;

static jmethodID g_m_create_webview = NULL;
static jmethodID g_m_navigate = NULL;
static jmethodID g_m_eval_js = NULL;
static jmethodID g_m_eval_js_with_result = NULL;
static jmethodID g_m_set_title = NULL;
static jmethodID g_m_destroy = NULL;
static jmethodID g_m_dispatch_main = NULL;
static jmethodID g_m_set_bridge_script = NULL;
static jmethodID g_m_load_html = NULL;
static jmethodID g_m_set_status_bar = NULL;
static jmethodID g_m_check_permission = NULL;
static jmethodID g_m_request_permission = NULL;

static VulpiAndroidHandle *g_handles_head = NULL;
static VulpiAndroidDispatchFn g_dispatch_fn = NULL;
static VulpiAndroidLifecycleCallback g_lifecycle_cb = NULL;
static void *g_lifecycle_ctx = NULL;
static VulpiAndroidEvalCallback g_eval_cb = NULL;
static VulpiAndroidDeepLinkCallback g_deep_link_cb = NULL;
static void *g_deep_link_ctx = NULL;
static char *g_pending_deep_link = NULL;
static VulpiAndroidBackCallback g_back_cb = NULL;
static void *g_back_ctx = NULL;

static VulpiGcGuard vulpi_gc_enter(void) {
	VulpiGcGuard guard = {0};
#ifdef VULPI_HAS_GC_H
	if (!GC_thread_is_registered()) {
		struct GC_stack_base sb;
		memset(&sb, 0, sizeof(sb));
		if (GC_get_stack_base(&sb) == GC_SUCCESS) {
			if (GC_register_my_thread(&sb) == GC_SUCCESS) {
				guard.registered = 1;
			}
		}
	}
#else
	if (GC_thread_is_registered && GC_get_stack_base && GC_register_my_thread) {
		if (!GC_thread_is_registered()) {
			struct vulpi_gc_stack_base sb;
			memset(&sb, 0, sizeof(sb));
			if (GC_get_stack_base(&sb) == 0) {
				if (GC_register_my_thread(&sb) == 0) {
					guard.registered = 1;
				}
			}
		}
	}
#endif
	return guard;
}

// vulpi_gc_enable_thread_registration initializes Boehm GC on the calling
// thread (the Activity UI thread, which runs `vulpi_v_main`) and enables
// explicit thread registration. Without it, the first GC_register_my_thread
// call from vulpi_gc_enter aborts the process with "Threads explicit
// registering is not previously enabled". GC init is idempotent, so V's own
// GC_INIT in `vulpi_v_main` is unaffected.
static void vulpi_gc_enable_thread_registration(void) {
#ifdef VULPI_HAS_GC_H
	GC_INIT();
	GC_allow_register_threads();
#else
	if (GC_init && GC_allow_register_threads) {
		GC_init();
		GC_allow_register_threads();
	}
#endif
}

static void vulpi_gc_leave(VulpiGcGuard guard) {
	if (guard.registered) {
#ifdef VULPI_HAS_GC_H
		GC_unregister_my_thread();
#else
		if (GC_unregister_my_thread) {
			GC_unregister_my_thread();
		}
#endif
	}
}

static JNIEnv *vulpi_attach_env(int *did_attach) {
	if (did_attach) {
		*did_attach = 0;
	}
	JavaVM *vm = NULL;
	pthread_mutex_lock(&g_jni_mu);
	vm = g_jvm;
	pthread_mutex_unlock(&g_jni_mu);
	if (vm == NULL) {
		return NULL;
	}
	JNIEnv *env = NULL;
	jint rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (rc == JNI_OK) {
		return env;
	}
	if (rc == JNI_EDETACHED) {
#ifdef __ANDROID__
		jint arc = (*vm)->AttachCurrentThread(vm, &env, NULL);
#else
		jint arc = (*vm)->AttachCurrentThread(vm, (void **)&env, NULL);
#endif
		if (arc == JNI_OK) {
			if (did_attach) {
				*did_attach = 1;
			}
			return env;
		}
	}
	return NULL;
}

static void vulpi_detach_env(int did_attach) {
	if (!did_attach) {
		return;
	}
	JavaVM *vm = NULL;
	pthread_mutex_lock(&g_jni_mu);
	vm = g_jvm;
	pthread_mutex_unlock(&g_jni_mu);
	if (vm != NULL) {
		(*vm)->DetachCurrentThread(vm);
	}
}

static char *vulpi_strdup_c(const char *s) {
	if (s == NULL) {
		return NULL;
	}
	size_t n = strlen(s); // DevSkim: ignore DS121708,DS161085,DS140021
	char *out = (char *)malloc(n + 1); // DevSkim: ignore DS121708,DS161085,DS140021
	if (out != NULL) {
		memcpy(out, s, n + 1); // DevSkim: ignore DS121708,DS161085,DS140021
	}
	return out;
}

static char *vulpi_dup_jstring(JNIEnv *env, jstring jstr, size_t *out_len) {
	if (out_len) {
		*out_len = 0;
	}
	if (env == NULL || jstr == NULL) {
		return vulpi_strdup_c("");
	}
	const char *utf = (*env)->GetStringUTFChars(env, jstr, NULL);
	if (utf == NULL) {
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		}
		return vulpi_strdup_c("");
	}
	size_t len = strlen(utf); // DevSkim: ignore DS121708,DS161085,DS140021
	char *copy = (char *)malloc(len + 1); // DevSkim: ignore DS121708,DS161085,DS140021
	if (copy != NULL) {
		memcpy(copy, utf, len + 1); // DevSkim: ignore DS121708,DS161085,DS140021
	}
	(*env)->ReleaseStringUTFChars(env, jstr, utf);
	if (out_len) {
		*out_len = copy != NULL ? len : 0;
	}
	return copy != NULL ? copy : vulpi_strdup_c("");
}

static jmethodID vulpi_find_optional_static_method(JNIEnv *env, jclass cls,
    const char *name, const char *sig) {
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, name, sig);
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return NULL;
	}
	return mid;
}

static int vulpi_handle_is_valid_locked(VulpiAndroidHandle *h) {
	VulpiAndroidHandle *cur = g_handles_head;
	while (cur != NULL) {
		if (cur == h) {
			return !cur->closed;
		}
		cur = cur->next;
	}
	return 0;
}

static int vulpi_clear_jni_exception(JNIEnv *env) {
	if (env != NULL && (*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	return 0;
}

static void vulpi_android_invoke_create_java(VulpiAndroidHandle *h) {
	if (h == NULL || h->closed) {
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	jclass cls = g_bridge_cls;
	jmethodID m_script = g_m_set_bridge_script;
	jmethodID m_create = g_m_create_webview;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls != NULL && m_script != NULL && h->bridge_script != NULL) {
		jstring jscript = (*env)->NewStringUTF(env, h->bridge_script);
		vulpi_clear_jni_exception(env);
		if (jscript != NULL) {
			(*env)->CallStaticVoidMethod(env, cls, m_script, (jlong)(uintptr_t)h, jscript);
			vulpi_clear_jni_exception(env);
			(*env)->DeleteLocalRef(env, jscript);
		}
	}
	if (cls != NULL && m_create != NULL) {
		jstring jtitle = (*env)->NewStringUTF(env, h->title != NULL ? h->title : "Vulpi");
		vulpi_clear_jni_exception(env);
		jstring jurl = (*env)->NewStringUTF(env, h->last_url != NULL ? h->last_url : "");
		vulpi_clear_jni_exception(env);
		(*env)->CallStaticVoidMethod(env, cls, m_create, (jlong)(uintptr_t)h,
		    jtitle, jurl, h->debug ? JNI_TRUE : JNI_FALSE);
		vulpi_clear_jni_exception(env);
		if (jtitle != NULL) {
			(*env)->DeleteLocalRef(env, jtitle);
		}
		if (jurl != NULL) {
			(*env)->DeleteLocalRef(env, jurl);
		}
	}
	vulpi_detach_env(did_attach);
}

// ---------------------------------------------------------------------------
// Pure-C API exported to V (`webview_android.c.v`)
// ---------------------------------------------------------------------------

int64_t vulpi_android_has_attached_activity(void) {
	pthread_mutex_lock(&g_jni_mu);
	int64_t ok = (g_jvm != NULL && g_activity != NULL && g_bridge_cls != NULL) ? 1 : 0;
	pthread_mutex_unlock(&g_jni_mu);
	return ok;
}

void vulpi_android_set_lifecycle_callback(VulpiAndroidLifecycleCallback cb, void *ctx) {
	pthread_mutex_lock(&g_jni_mu);
	g_lifecycle_cb = cb;
	g_lifecycle_ctx = ctx;
	pthread_mutex_unlock(&g_jni_mu);
}

void *vulpi_android_create(const char *title, const char *url, const char *bridge_script,
    int64_t debug, int64_t allow_subframes, int64_t max_payload_bytes,
    VulpiAndroidMessageCallback msg_cb, VulpiAndroidSchemeCallback scheme_cb,
    VulpiAndroidNavCallback nav_cb, void *ctx) {
	if (!vulpi_android_has_attached_activity()) {
		return NULL;
	}
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)calloc(1, sizeof(VulpiAndroidHandle));
	if (h == NULL) {
		return NULL;
	}
	h->msg_cb = msg_cb;
	h->scheme_cb = scheme_cb;
	h->nav_cb = nav_cb;
	h->ctx = ctx;
	h->title = vulpi_strdup_c(title != NULL ? title : "Vulpi");
	h->last_url = vulpi_strdup_c(url != NULL ? url : "");
	h->bridge_script = vulpi_strdup_c(bridge_script != NULL ? bridge_script : "");
	h->debug = (int)debug;
	h->allow_subframes = (int)allow_subframes;
	h->max_payload_bytes = (int)max_payload_bytes;
	h->closed = 0;

	pthread_mutex_lock(&g_jni_mu);
	h->next = g_handles_head;
	g_handles_head = h;
	pthread_mutex_unlock(&g_jni_mu);

	vulpi_android_invoke_create_java(h);
	return (void *)h;
}

void vulpi_android_navigate(void *handle_ptr, const char *url) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL || url == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	if (!vulpi_handle_is_valid_locked(h)) {
		pthread_mutex_unlock(&g_jni_mu);
		return;
	}
	free(h->last_url);
	h->last_url = vulpi_strdup_c(url);
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_navigate;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls == NULL || mid == NULL) {
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return;
	}
	jstring jurl = (*env)->NewStringUTF(env, url);
	vulpi_clear_jni_exception(env);
	if (jurl != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jurl);
		vulpi_clear_jni_exception(env);
		(*env)->DeleteLocalRef(env, jurl);
	}
	vulpi_detach_env(did_attach);
}

void vulpi_android_load_html(void *handle_ptr, const char *html) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL || html == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	if (!vulpi_handle_is_valid_locked(h)) {
		pthread_mutex_unlock(&g_jni_mu);
		return;
	}
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_load_html;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls == NULL || mid == NULL) {
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return;
	}
	jstring jhtml = (*env)->NewStringUTF(env, html);
	vulpi_clear_jni_exception(env);
	if (jhtml != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jhtml);
		vulpi_clear_jni_exception(env);
		(*env)->DeleteLocalRef(env, jhtml);
	}
	vulpi_detach_env(did_attach);
}

void vulpi_android_eval(void *handle_ptr, const char *js) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL || js == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	if (!vulpi_handle_is_valid_locked(h)) {
		pthread_mutex_unlock(&g_jni_mu);
		return;
	}
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_eval_js;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls == NULL || mid == NULL) {
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return;
	}
	jstring jjs = (*env)->NewStringUTF(env, js);
	vulpi_clear_jni_exception(env);
	if (jjs != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jjs);
		vulpi_clear_jni_exception(env);
		(*env)->DeleteLocalRef(env, jjs);
	}
	vulpi_detach_env(did_attach);
}

void vulpi_android_eval_result(void *handle_ptr, uint64_t eval_id, const char *js,
    VulpiAndroidEvalCallback cb) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL || js == NULL || cb == NULL) {
		if (cb != NULL) {
			cb(eval_id, (char *)"", (char *)"webview: invalid eval_result args");
		}
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	if (!vulpi_handle_is_valid_locked(h)) {
		pthread_mutex_unlock(&g_jni_mu);
		cb(eval_id, (char *)"", (char *)"webview: eval_result called on a closed webview");
		return;
	}
	g_eval_cb = cb;
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_eval_js_with_result;
	jmethodID fallback_mid = g_m_eval_js;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls == NULL) {
		cb(eval_id, (char *)"", (char *)"webview: Android bridge not initialized");
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		cb(eval_id, (char *)"", (char *)"webview: failed to attach JNI thread");
		return;
	}
	jstring jjs = (*env)->NewStringUTF(env, js);
	vulpi_clear_jni_exception(env);
	if (jjs == NULL) {
		vulpi_detach_env(did_attach);
		cb(eval_id, (char *)"", (char *)"webview: failed to allocate JS string");
		return;
	}
	if (mid != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h,
		    (jlong)eval_id, jjs);
		vulpi_clear_jni_exception(env);
	} else if (fallback_mid != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, fallback_mid, (jlong)(uintptr_t)h, jjs);
		vulpi_clear_jni_exception(env);
		cb(eval_id, (char *)"", (char *)"");
	}
	(*env)->DeleteLocalRef(env, jjs);
	vulpi_detach_env(did_attach);
}

void vulpi_android_set_title(void *handle_ptr, const char *title) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL || title == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	if (!vulpi_handle_is_valid_locked(h)) {
		pthread_mutex_unlock(&g_jni_mu);
		return;
	}
	free(h->title);
	h->title = vulpi_strdup_c(title);
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_set_title;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls == NULL || mid == NULL) {
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return;
	}
	jstring jtitle = (*env)->NewStringUTF(env, title);
	vulpi_clear_jni_exception(env);
	if (jtitle != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jtitle);
		vulpi_clear_jni_exception(env);
		(*env)->DeleteLocalRef(env, jtitle);
	}
	vulpi_detach_env(did_attach);
}

void vulpi_android_run(void *handle_ptr) {
	(void)handle_ptr;
	// Android Activity owns the Looper on the UI thread; return immediately
	// so `vulpi_v_main` returns cleanly to Java `onCreate()`.
}

void vulpi_android_close(void *handle_ptr) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	if (!vulpi_handle_is_valid_locked(h)) {
		pthread_mutex_unlock(&g_jni_mu);
		return;
	}
	h->closed = 1;
	h->msg_cb = NULL;
	h->scheme_cb = NULL;
	h->nav_cb = NULL;
	h->ctx = NULL;
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_destroy;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls != NULL && mid != NULL) {
		int did_attach = 0;
		JNIEnv *env = vulpi_attach_env(&did_attach);
		if (env != NULL) {
			(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h);
			vulpi_clear_jni_exception(env);
			vulpi_detach_env(did_attach);
		}
	}
}

void vulpi_android_destroy(void *handle_ptr) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL) {
		return;
	}
	vulpi_android_close(handle_ptr);
	pthread_mutex_lock(&g_jni_mu);
	VulpiAndroidHandle **prev = &g_handles_head;
	int found = 0;
	while (*prev != NULL) {
		if (*prev == h) {
			*prev = h->next;
			found = 1;
			break;
		}
		prev = &((*prev)->next);
	}
	pthread_mutex_unlock(&g_jni_mu);
	if (found) {
		free(h->title);
		free(h->last_url);
		free(h->bridge_script);
		free(h);
	}
}

void vulpi_android_dispatch_main(VulpiAndroidDispatchFn fn, void *data) {
	if (fn == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	g_dispatch_fn = fn;
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_dispatch_main;
	pthread_mutex_unlock(&g_jni_mu);

	if (cls == NULL || mid == NULL) {
		fn(data);
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		fn(data);
		return;
	}
	(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)data);
	vulpi_clear_jni_exception(env);
	vulpi_detach_env(did_attach);
}

void vulpi_android_scheme_reply(void *resp_ctx, int64_t status, const char *reason,
    const char *mime_type, const char *headers_block, const void *body, int64_t body_len) {
	VulpiAndroidSchemeResult *res = (VulpiAndroidSchemeResult *)resp_ctx;
	if (res == NULL) {
		return;
	}
	res->status = (int)status;
	res->reason = vulpi_strdup_c(reason != NULL ? reason : "OK");
	res->mime_type = vulpi_strdup_c(mime_type != NULL ? mime_type : "application/octet-stream");
	res->headers_block = vulpi_strdup_c(headers_block != NULL ? headers_block : "");
	if (body != NULL && body_len > 0) {
		res->body = malloc((size_t)body_len); // DevSkim: ignore DS121708,DS161085,DS140021
		if (res->body != NULL) {
			memcpy(res->body, body, (size_t)body_len); // DevSkim: ignore DS121708,DS161085,DS140021
			res->body_len = (int)body_len;
		} else {
			res->body_len = 0;
		}
	} else {
		res->body = NULL;
		res->body_len = 0;
	}
	res->ok = 1;
}

void *vulpi_android_get_jvm(void) {
	pthread_mutex_lock(&g_jni_mu);
	void *vm = (void *)g_jvm;
	pthread_mutex_unlock(&g_jni_mu);
	return vm;
}

void *vulpi_android_get_activity(void) {
	pthread_mutex_lock(&g_jni_mu);
	void *act = (void *)g_activity;
	pthread_mutex_unlock(&g_jni_mu);
	return act;
}

void *vulpi_android_get_bridge_class(void) {
	pthread_mutex_lock(&g_jni_mu);
	void *cls = (void *)g_bridge_cls;
	pthread_mutex_unlock(&g_jni_mu);
	return cls;
}

void vulpi_android_set_deep_link_callback(VulpiAndroidDeepLinkCallback cb, void *ctx) {
	pthread_mutex_lock(&g_jni_mu);
	g_deep_link_cb = cb;
	g_deep_link_ctx = ctx;
	char *pending = NULL;
	if (cb != NULL && g_pending_deep_link != NULL) {
		pending = g_pending_deep_link;
		g_pending_deep_link = NULL;
	}
	pthread_mutex_unlock(&g_jni_mu);
	if (pending != NULL) {
		cb(ctx, pending);
		free(pending);
	}
}

void vulpi_android_set_back_callback(VulpiAndroidBackCallback cb, void *ctx) {
	pthread_mutex_lock(&g_jni_mu);
	g_back_cb = cb;
	g_back_ctx = ctx;
	pthread_mutex_unlock(&g_jni_mu);
}

void vulpi_android_set_status_bar(void *handle_ptr, int64_t style_code, uint32_t bg_argb,
    int64_t has_bg, int64_t overlay, int64_t visible) {
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)handle_ptr;
	if (h == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	int valid = vulpi_handle_is_valid_locked(h);
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_set_status_bar;
	pthread_mutex_unlock(&g_jni_mu);
	if (!valid || cls == NULL || mid == NULL) {
		return;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return;
	}
	(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, (jint)style_code,
	    (jint)bg_argb, has_bg ? JNI_TRUE : JNI_FALSE, overlay ? JNI_TRUE : JNI_FALSE,
	    visible ? JNI_TRUE : JNI_FALSE);
	vulpi_clear_jni_exception(env);
	vulpi_detach_env(did_attach);
}

int64_t vulpi_android_check_permission(int64_t kind_code) {
	pthread_mutex_lock(&g_jni_mu);
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_check_permission;
	pthread_mutex_unlock(&g_jni_mu);
	if (cls == NULL || mid == NULL) {
		return 4; // unsupported
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return 4;
	}
	jint rc = (*env)->CallStaticIntMethod(env, cls, mid, (jint)kind_code);
	if (vulpi_clear_jni_exception(env)) {
		rc = 4;
	}
	vulpi_detach_env(did_attach);
	return (int64_t)rc;
}

int64_t vulpi_android_request_permission(int64_t kind_code) {
	pthread_mutex_lock(&g_jni_mu);
	jclass cls = g_bridge_cls;
	jmethodID mid = g_m_request_permission;
	pthread_mutex_unlock(&g_jni_mu);
	if (cls == NULL || mid == NULL) {
		return 4; // unsupported
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return 4;
	}
	jint rc = (*env)->CallStaticIntMethod(env, cls, mid, (jint)kind_code);
	if (vulpi_clear_jni_exception(env)) {
		rc = 4;
	}
	vulpi_detach_env(did_attach);
	return (int64_t)rc;
}

// ---------------------------------------------------------------------------
// JNI Entry Points (`dev.vulpi.runtime.VulpiBridge`)
// ---------------------------------------------------------------------------

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeInit(
    JNIEnv *env, jclass clazz, jobject activity, jobject bridge) {
	if (env == NULL || clazz == NULL || activity == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	if (g_jvm == NULL) {
		(*env)->GetJavaVM(env, &g_jvm);
	}
	if (g_activity != NULL) {
		(*env)->DeleteGlobalRef(env, g_activity);
		g_activity = NULL;
	}
	g_activity = (*env)->NewGlobalRef(env, activity);

	if (g_bridge_obj != NULL) {
		(*env)->DeleteGlobalRef(env, g_bridge_obj);
		g_bridge_obj = NULL;
	}
	if (bridge != NULL) {
		g_bridge_obj = (*env)->NewGlobalRef(env, bridge);
	}
	if (g_bridge_cls != NULL) {
		(*env)->DeleteGlobalRef(env, g_bridge_cls);
		g_bridge_cls = NULL;
	}
	g_bridge_cls = (jclass)(*env)->NewGlobalRef(env, clazz);

	g_m_create_webview = vulpi_find_optional_static_method(env, clazz, "createWebView",
	    "(JLjava/lang/String;Ljava/lang/String;Z)V");
	g_m_navigate = vulpi_find_optional_static_method(env, clazz, "navigate",
	    "(JLjava/lang/String;)V");
	g_m_eval_js = vulpi_find_optional_static_method(env, clazz, "evalJs",
	    "(JLjava/lang/String;)V");
	g_m_eval_js_with_result = vulpi_find_optional_static_method(env, clazz,
	    "evalJsWithResult", "(JJLjava/lang/String;)V");
	g_m_set_title = vulpi_find_optional_static_method(env, clazz, "setTitle",
	    "(JLjava/lang/String;)V");
	g_m_destroy = vulpi_find_optional_static_method(env, clazz, "destroy", "(J)V");
	g_m_dispatch_main = vulpi_find_optional_static_method(env, clazz,
	    "dispatchMain", "(J)V");
	g_m_set_bridge_script = vulpi_find_optional_static_method(env, clazz,
	    "setBridgeScript", "(JLjava/lang/String;)V");
	g_m_load_html = vulpi_find_optional_static_method(env, clazz,
	    "loadHtml", "(JLjava/lang/String;)V");
	g_m_set_status_bar = vulpi_find_optional_static_method(env, clazz,
	    "setStatusBar", "(JIIZZZ)V");
	g_m_check_permission = vulpi_find_optional_static_method(env, clazz,
	    "checkPermission", "(I)I");
	g_m_request_permission = vulpi_find_optional_static_method(env, clazz,
	    "requestPermission", "(I)I");

	int should_start = 0;
	VulpiAndroidHandle *reattach = NULL;
	if (!g_v_main_started || g_handles_head == NULL) {
		g_v_main_started = 1;
		should_start = 1;
	} else {
		reattach = g_handles_head;
	}
	pthread_mutex_unlock(&g_jni_mu);

	if (should_start) {
		if (vulpi_v_main != NULL) {
			char *argv[] = {"vulpi", NULL};
			vulpi_gc_enable_thread_registration();
			vulpi_v_main(1, argv);
		} else {
			VULPI_LOGE("vulpi_v_main symbol missing; link with -Dmain=vulpi_v_main");
		}
	} else if (reattach != NULL && !reattach->closed) {
		vulpi_android_invoke_create_java(reattach);
	}
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativePostMessage(
    JNIEnv *env, jclass clazz, jlong handle, jstring raw, jstring origin,
    jboolean is_main_frame) {
	(void)clazz;
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)(uintptr_t)handle;
	if (env == NULL || h == NULL || raw == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	int valid = vulpi_handle_is_valid_locked(h);
	VulpiAndroidMessageCallback cb = valid ? h->msg_cb : NULL;
	void *ctx = valid ? h->ctx : NULL;
	int limit = valid ? h->max_payload_bytes : 0;
	pthread_mutex_unlock(&g_jni_mu);
	if (!valid || cb == NULL || ctx == NULL) {
		return;
	}

	size_t raw_len = 0;
	char *raw_copy = vulpi_dup_jstring(env, raw, &raw_len);
	char *origin_copy = vulpi_dup_jstring(env, origin, NULL);
	if (limit > 0 && raw_len > (size_t)limit) {
		free(raw_copy);
		free(origin_copy);
		return;
	}

	VulpiGcGuard gc = vulpi_gc_enter();
	cb(ctx, raw_copy, (uint64_t)raw_len, origin_copy, is_main_frame ? 1 : 0);
	vulpi_gc_leave(gc);

	free(raw_copy);
	free(origin_copy);
}

JNIEXPORT jobjectArray JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeSchemeRequest(
    JNIEnv *env, jclass clazz, jlong handle, jstring url, jstring method,
    jstring range_hdr) {
	(void)clazz;
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)(uintptr_t)handle;
	if (env == NULL || h == NULL || url == NULL) {
		return NULL;
	}
	pthread_mutex_lock(&g_jni_mu);
	int valid = vulpi_handle_is_valid_locked(h);
	VulpiAndroidSchemeCallback cb = valid ? h->scheme_cb : NULL;
	void *ctx = valid ? h->ctx : NULL;
	pthread_mutex_unlock(&g_jni_mu);
	if (!valid || cb == NULL) {
		return NULL;
	}

	char *uri_copy = vulpi_dup_jstring(env, url, NULL);
	char *method_copy = method != NULL ? vulpi_dup_jstring(env, method, NULL) : vulpi_strdup_c("GET");
	char *range_copy = range_hdr != NULL ? vulpi_dup_jstring(env, range_hdr, NULL) : vulpi_strdup_c("");

	VulpiAndroidSchemeResult res;
	memset(&res, 0, sizeof(res));

	VulpiGcGuard gc = vulpi_gc_enter();
	cb(ctx, (void *)&res, uri_copy, method_copy, range_copy);
	vulpi_gc_leave(gc);

	free(uri_copy);
	free(method_copy);
	free(range_copy);

	if (!res.ok) {
		free(res.reason);
		free(res.mime_type);
		free(res.headers_block);
		free(res.body);
		return NULL;
	}

	jclass obj_cls = (*env)->FindClass(env, "java/lang/Object");
	if (vulpi_clear_jni_exception(env) || obj_cls == NULL) {
		free(res.reason);
		free(res.mime_type);
		free(res.headers_block);
		free(res.body);
		return NULL;
	}
	jclass int_cls = (*env)->FindClass(env, "java/lang/Integer");
	if (vulpi_clear_jni_exception(env) || int_cls == NULL) {
		(*env)->DeleteLocalRef(env, obj_cls);
		free(res.reason);
		free(res.mime_type);
		free(res.headers_block);
		free(res.body);
		return NULL;
	}
	jmethodID int_init = (*env)->GetMethodID(env, int_cls, "<init>", "(I)V");
	if (vulpi_clear_jni_exception(env) || int_init == NULL) {
		(*env)->DeleteLocalRef(env, obj_cls);
		(*env)->DeleteLocalRef(env, int_cls);
		free(res.reason);
		free(res.mime_type);
		free(res.headers_block);
		free(res.body);
		return NULL;
	}

	jobjectArray arr = (*env)->NewObjectArray(env, 5, obj_cls, NULL);
	if (vulpi_clear_jni_exception(env) || arr == NULL) {
		(*env)->DeleteLocalRef(env, obj_cls);
		(*env)->DeleteLocalRef(env, int_cls);
		free(res.reason);
		free(res.mime_type);
		free(res.headers_block);
		free(res.body);
		return NULL;
	}

	jobject jstatus = (*env)->NewObject(env, int_cls, int_init, (jint)res.status);
	jstring jreason = (*env)->NewStringUTF(env, res.reason != NULL ? res.reason : "OK");
	jstring jmime = (*env)->NewStringUTF(env, res.mime_type != NULL ? res.mime_type : "application/octet-stream");
	jstring jhdrs = (*env)->NewStringUTF(env, res.headers_block != NULL ? res.headers_block : "");
	jbyteArray jbody = (*env)->NewByteArray(env, (jsize)res.body_len);
	if (!vulpi_clear_jni_exception(env)) {
		if (jbody != NULL && res.body != NULL && res.body_len > 0) {
			(*env)->SetByteArrayRegion(env, jbody, 0, (jsize)res.body_len,
			    (const jbyte *)res.body);
		}
		if (!vulpi_clear_jni_exception(env)) {
			(*env)->SetObjectArrayElement(env, arr, 0, jstatus);
			(*env)->SetObjectArrayElement(env, arr, 1, jreason);
			(*env)->SetObjectArrayElement(env, arr, 2, jmime);
			(*env)->SetObjectArrayElement(env, arr, 3, jhdrs);
			(*env)->SetObjectArrayElement(env, arr, 4, jbody);
			if (vulpi_clear_jni_exception(env)) {
				(*env)->DeleteLocalRef(env, arr);
				arr = NULL;
			}
		} else {
			(*env)->DeleteLocalRef(env, arr);
			arr = NULL;
		}
	} else {
		(*env)->DeleteLocalRef(env, arr);
		arr = NULL;
	}
	if (jstatus) (*env)->DeleteLocalRef(env, jstatus);
	if (jreason) (*env)->DeleteLocalRef(env, jreason);
	if (jmime) (*env)->DeleteLocalRef(env, jmime);
	if (jhdrs) (*env)->DeleteLocalRef(env, jhdrs);
	if (jbody) (*env)->DeleteLocalRef(env, jbody);
	(*env)->DeleteLocalRef(env, obj_cls);
	(*env)->DeleteLocalRef(env, int_cls);

	free(res.reason);
	free(res.mime_type);
	free(res.headers_block);
	free(res.body);
	return arr;
}

JNIEXPORT jboolean JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeShouldOverrideUrl(
    JNIEnv *env, jclass clazz, jlong handle, jstring url, jboolean is_main_frame) {
	(void)clazz;
	VulpiAndroidHandle *h = (VulpiAndroidHandle *)(uintptr_t)handle;
	if (env == NULL || h == NULL || url == NULL) {
		return JNI_TRUE;
	}
	pthread_mutex_lock(&g_jni_mu);
	int valid = vulpi_handle_is_valid_locked(h);
	VulpiAndroidNavCallback cb = valid ? h->nav_cb : NULL;
	void *ctx = valid ? h->ctx : NULL;
	pthread_mutex_unlock(&g_jni_mu);
	if (!valid || cb == NULL) {
		return JNI_TRUE;
	}

	char *url_copy = vulpi_dup_jstring(env, url, NULL);
	VulpiGcGuard gc = vulpi_gc_enter();
	int64_t allowed = cb(ctx, url_copy, is_main_frame ? 1 : 0);
	vulpi_gc_leave(gc);
	free(url_copy);
	return allowed ? JNI_FALSE : JNI_TRUE;
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnLifecycle(
    JNIEnv *env, jclass clazz, jint event_code) {
	(void)env;
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiAndroidLifecycleCallback cb = g_lifecycle_cb;
	void *ctx = g_lifecycle_ctx;
	pthread_mutex_unlock(&g_jni_mu);
	if (cb == NULL) {
		return;
	}
	VulpiGcGuard gc = vulpi_gc_enter();
	cb(ctx, (int64_t)event_code);
	vulpi_gc_leave(gc);
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeDispatchMain(
    JNIEnv *env, jclass clazz, jlong fn_id) {
	(void)env;
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiAndroidDispatchFn fn = g_dispatch_fn;
	pthread_mutex_unlock(&g_jni_mu);
	if (fn == NULL) {
		return;
	}
	VulpiGcGuard gc = vulpi_gc_enter();
	fn((void *)(uintptr_t)fn_id);
	vulpi_gc_leave(gc);
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeEvalResult(
    JNIEnv *env, jclass clazz, jlong eval_id, jstring result, jstring err) {
	(void)clazz;
	if (env == NULL) {
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	VulpiAndroidEvalCallback cb = g_eval_cb;
	pthread_mutex_unlock(&g_jni_mu);
	if (cb == NULL) {
		return;
	}

	char *res_copy = vulpi_dup_jstring(env, result, NULL);
	char *err_copy = vulpi_dup_jstring(env, err, NULL);

	VulpiGcGuard gc = vulpi_gc_enter();
	cb((uint64_t)eval_id, res_copy, err_copy);
	vulpi_gc_leave(gc);

	free(res_copy);
	free(err_copy);
}

int64_t vulpi_android_webview_version(char *buf, int64_t buf_len) {
	if (buf == NULL || buf_len <= 1) {
		return -1;
	}
	buf[0] = '\0';
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return -1;
	}
	int64_t rc = -1;
	jclass wv_cls = (*env)->FindClass(env, "android/webkit/WebView");
	if (wv_cls != NULL) {
		jmethodID mid = (*env)->GetStaticMethodID(
		    env, wv_cls, "getCurrentWebViewPackage", "()Landroid/content/pm/PackageInfo;");
		if (mid != NULL) {
			jobject pkg = (*env)->CallStaticObjectMethod(env, wv_cls, mid);
			if (pkg != NULL && !(*env)->ExceptionCheck(env)) {
				jclass pkg_cls = (*env)->GetObjectClass(env, pkg);
				if (pkg_cls != NULL) {
					jfieldID fid = (*env)->GetFieldID(env, pkg_cls, "versionName", "Ljava/lang/String;");
					if (fid != NULL) {
						jstring jver = (jstring)(*env)->GetObjectField(env, pkg, fid);
						if (jver != NULL) {
							const char *utf = (*env)->GetStringUTFChars(env, jver, NULL);
							if (utf != NULL) {
								size_t cap = (size_t)buf_len;
								size_t i = 0;
								while (i + 1 < cap && utf[i] != '\0') {
									buf[i] = utf[i];
									i++;
								}
								buf[i] = '\0';
								if (i > 0 && utf[i] == '\0') {
									rc = 0;
								}
								(*env)->ReleaseStringUTFChars(env, jver, utf);
							}
							(*env)->DeleteLocalRef(env, jver);
						}
					}
					(*env)->DeleteLocalRef(env, pkg_cls);
				}
				(*env)->DeleteLocalRef(env, pkg);
			}
		}
		(*env)->DeleteLocalRef(env, wv_cls);
	}
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
	}
	vulpi_detach_env(did_attach);
	return rc;
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnDeepLink(
    JNIEnv *env, jclass clazz, jstring url) {
	(void)clazz;
	if (env == NULL || url == NULL) {
		return;
	}
	char *url_copy = vulpi_dup_jstring(env, url, NULL);
	if (url_copy == NULL || url_copy[0] == '\0') {
		free(url_copy);
		return;
	}
	pthread_mutex_lock(&g_jni_mu);
	VulpiAndroidDeepLinkCallback cb = g_deep_link_cb;
	void *ctx = g_deep_link_ctx;
	if (cb == NULL) {
		free(g_pending_deep_link);
		g_pending_deep_link = url_copy;
		pthread_mutex_unlock(&g_jni_mu);
		return;
	}
	pthread_mutex_unlock(&g_jni_mu);

	VulpiGcGuard gc = vulpi_gc_enter();
	cb(ctx, url_copy);
	vulpi_gc_leave(gc);
	free(url_copy);
}

JNIEXPORT jint JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnBackPressed(
    JNIEnv *env, jclass clazz) {
	(void)env;
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiAndroidBackCallback cb = g_back_cb;
	void *ctx = g_back_ctx;
	pthread_mutex_unlock(&g_jni_mu);
	if (cb == NULL) {
		return 0;
	}
	VulpiGcGuard gc = vulpi_gc_enter();
	int64_t handled = cb(ctx);
	vulpi_gc_leave(gc);
	return handled ? 1 : 0;
}

void vulpi_android_register_geo_cb(void *cb) {
	pthread_mutex_lock(&g_jni_mu);
	g_geo_watch_cb = (VulpiGeoWatchNativeCb)cb;
	pthread_mutex_unlock(&g_jni_mu);
}

void vulpi_android_register_keyboard_cb(void *cb) {
	pthread_mutex_lock(&g_jni_mu);
	g_keyboard_ev_cb = (VulpiKeyboardNativeCb)cb;
	pthread_mutex_unlock(&g_jni_mu);
}

void vulpi_android_register_push_token_cb(void *cb) {
	pthread_mutex_lock(&g_jni_mu);
	g_push_token_cb = (VulpiPushTokenNativeCb)cb;
	pthread_mutex_unlock(&g_jni_mu);
}

void vulpi_android_register_push_message_cb(void *cb) {
	pthread_mutex_lock(&g_jni_mu);
	g_push_msg_cb = (VulpiPushMsgNativeCb)cb;
	pthread_mutex_unlock(&g_jni_mu);
}

void vulpi_android_register_notification_cb(void *cb) {
	pthread_mutex_lock(&g_jni_mu);
	g_notif_activated_cb = (VulpiNotifActivatedNativeCb)cb;
	pthread_mutex_unlock(&g_jni_mu);
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnNotificationActivated(
    JNIEnv *env, jclass clazz, jstring id, jstring action) {
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiNotifActivatedNativeCb cb = g_notif_activated_cb;
	pthread_mutex_unlock(&g_jni_mu);
	if (env == NULL || cb == NULL) {
		return;
	}
	char *id_copy = vulpi_dup_jstring(env, id, NULL);
	char *act_copy = vulpi_dup_jstring(env, action, NULL);
	VulpiGcGuard gc = vulpi_gc_enter();
	cb(id_copy != NULL ? id_copy : "", act_copy != NULL ? act_copy : "default");
	vulpi_gc_leave(gc);
	free(id_copy);
	free(act_copy);
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnLocationUpdate(
    JNIEnv *env, jclass clazz, jstring watch_id, jdouble lat, jdouble lon,
    jdouble acc, jdouble alt, jdouble bearing, jdouble speed, jlong ts_ms, jstring err_str) {
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiGeoWatchNativeCb cb = g_geo_watch_cb;
	pthread_mutex_unlock(&g_jni_mu);
	if (env == NULL || cb == NULL) {
		return;
	}
	char *wid_copy = vulpi_dup_jstring(env, watch_id, NULL);
	char *err_copy = vulpi_dup_jstring(env, err_str, NULL);
	VulpiGcGuard gc = vulpi_gc_enter();
	cb(wid_copy != NULL ? wid_copy : "", (double)lat, (double)lon, (double)acc,
	   (double)alt, (double)bearing, (double)speed, (int64_t)ts_ms,
	   err_copy != NULL ? err_copy : "");
	vulpi_gc_leave(gc);
	free(wid_copy);
	free(err_copy);
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnKeyboardEvent(
    JNIEnv *env, jclass clazz, jint visible, jint height_px, jint duration_ms) {
	(void)env;
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiKeyboardNativeCb cb = g_keyboard_ev_cb;
	pthread_mutex_unlock(&g_jni_mu);
	if (cb == NULL) {
		return;
	}
	VulpiGcGuard gc = vulpi_gc_enter();
	cb((int)visible, (int)height_px, (int)duration_ms);
	vulpi_gc_leave(gc);
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnPushToken(
    JNIEnv *env, jclass clazz, jstring endpoint, jstring token, jstring transport, jstring distributor) {
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiPushTokenNativeCb cb = g_push_token_cb;
	pthread_mutex_unlock(&g_jni_mu);
	if (env == NULL || cb == NULL) {
		return;
	}
	char *ep_copy = vulpi_dup_jstring(env, endpoint, NULL);
	char *tok_copy = vulpi_dup_jstring(env, token, NULL);
	char *tr_copy = vulpi_dup_jstring(env, transport, NULL);
	char *dist_copy = vulpi_dup_jstring(env, distributor, NULL);
	VulpiGcGuard gc = vulpi_gc_enter();
	cb(ep_copy != NULL ? ep_copy : "", tok_copy != NULL ? tok_copy : "",
	   tr_copy != NULL ? tr_copy : "unifiedpush", dist_copy != NULL ? dist_copy : "");
	vulpi_gc_leave(gc);
	free(ep_copy);
	free(tok_copy);
	free(tr_copy);
	free(dist_copy);
}

JNIEXPORT void JNICALL Java_dev_vulpi_runtime_VulpiBridge_nativeOnPushMessage(
    JNIEnv *env, jclass clazz, jstring id, jstring title, jstring body, jstring transport,
    jint encrypted, jstring encoding, jstring ciphertext, jint opened) {
	(void)clazz;
	pthread_mutex_lock(&g_jni_mu);
	VulpiPushMsgNativeCb cb = g_push_msg_cb;
	pthread_mutex_unlock(&g_jni_mu);
	if (env == NULL || cb == NULL) {
		return;
	}
	char *id_copy = vulpi_dup_jstring(env, id, NULL);
	char *title_copy = vulpi_dup_jstring(env, title, NULL);
	char *body_copy = vulpi_dup_jstring(env, body, NULL);
	char *tr_copy = vulpi_dup_jstring(env, transport, NULL);
	char *enc_copy = vulpi_dup_jstring(env, encoding, NULL);
	char *ct_copy = vulpi_dup_jstring(env, ciphertext, NULL);
	VulpiGcGuard gc = vulpi_gc_enter();
	cb(id_copy != NULL ? id_copy : "", title_copy != NULL ? title_copy : "",
	   body_copy != NULL ? body_copy : "", tr_copy != NULL ? tr_copy : "unifiedpush",
	   (int)encrypted, enc_copy != NULL ? enc_copy : "", ct_copy != NULL ? ct_copy : "",
	   (int)opened);
	vulpi_gc_leave(gc);
	free(id_copy);
	free(title_copy);
	free(body_copy);
	free(tr_copy);
	free(enc_copy);
	free(ct_copy);
}

void vulpi_android_free_bytes(void *ptr) {
	if (ptr != NULL) {
		free(ptr);
	}
}

int64_t vulpi_android_capture_snapshot(void *handle_ptr, int64_t format_code, int64_t quality,
    int64_t target_w, int64_t target_h, void **out_ptr, int64_t *out_len) {
	if (out_ptr != NULL) *out_ptr = NULL;
	if (out_len != NULL) *out_len = 0;
	if (handle_ptr == NULL || out_ptr == NULL || out_len == NULL) {
		return 0;
	}
	int did_attach = 0;
	JNIEnv *env = vulpi_attach_env(&did_attach);
	if (env == NULL) {
		return 0;
	}
	pthread_mutex_lock(&g_jni_mu);
	jclass bridge_cls = g_bridge_cls;
	pthread_mutex_unlock(&g_jni_mu);
	int64_t rc = 0;
	if (bridge_cls != NULL) {
		jmethodID mid = (*env)->GetStaticMethodID(env, bridge_cls, "captureSnapshot", "(JIIII)[B");
		if (vulpi_clear_jni_exception(env)) {
			mid = NULL;
		}
		if (mid != NULL) {
			jbyteArray arr = (jbyteArray)(*env)->CallStaticObjectMethod(env, bridge_cls, mid,
			    (jlong)(uintptr_t)handle_ptr, (jint)format_code, (jint)quality,
			    (jint)target_w, (jint)target_h);
			if (!vulpi_clear_jni_exception(env) && arr != NULL) {
				jsize len = (*env)->GetArrayLength(env, arr);
				if (len > 0) {
					void *buf = calloc((size_t)len, 1);
					if (buf != NULL) {
						(*env)->GetByteArrayRegion(env, arr, 0, len, (jbyte *)buf);
						if (!vulpi_clear_jni_exception(env)) {
							*out_ptr = buf;
							*out_len = (int64_t)len;
							rc = 1;
						} else {
							free(buf);
						}
					}
				}
				(*env)->DeleteLocalRef(env, arr);
			}
		}
	}
	vulpi_detach_env(did_attach);
	return rc;
}
