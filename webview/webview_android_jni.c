// Android JNI bridge shim for vulpi.webview (Android WebView + Activity).
//
// Compiled into the app's native shared library alongside V's `-os android`
// C output (`-Dmain=vulpi_v_main -llog -landroid`).
//
// Thread & GC safety:
//   - JavaBridge.postMessage, WebViewClient.shouldInterceptRequest, and
//     shouldOverrideUrlLoading can run on Chromium/WebView binder threads that
//     were not created via GC_pthread_create. Every JNI entry point copies
//     Java strings synchronously in pure C first, registers the thread with
//     Boehm GC when needed via GC_register_my_thread, calls V, and unregisters
//     before returning to the JVM.
//   - Calls from V into Java use GetEnv / AttachCurrentThread safely.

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
#define VULPI_LOGE(...) fprintf(stderr, "VulpiJNI: " __VA_ARGS__)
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
#endif

// V's entry point when compiled with `-Dmain=vulpi_v_main`.
extern int vulpi_v_main(int argc, char **argv) __attribute__((weak));

typedef void (*VulpiAndroidMessageCallback)(void *ctx, const char *raw, size_t raw_len,
    const char *origin, int is_main_frame);
typedef void (*VulpiAndroidSchemeCallback)(void *ctx, void *resp_ctx, const char *uri,
    const char *method, const char *range_hdr);
typedef int (*VulpiAndroidNavCallback)(void *ctx, const char *url, int is_main_frame);
typedef void (*VulpiAndroidDispatchFn)(void *data);
typedef void (*VulpiAndroidLifecycleCallback)(void *ctx, int event_code);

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

static jmethodID g_m_create_webview = NULL;
static jmethodID g_m_navigate = NULL;
static jmethodID g_m_eval_js = NULL;
static jmethodID g_m_set_title = NULL;
static jmethodID g_m_destroy = NULL;
static jmethodID g_m_dispatch_main = NULL;
static jmethodID g_m_set_bridge_script = NULL;
static jmethodID g_m_load_html = NULL;

static VulpiAndroidHandle *g_handles_head = NULL;
static VulpiAndroidDispatchFn g_dispatch_fn = NULL;
static VulpiAndroidLifecycleCallback g_lifecycle_cb = NULL;
static void *g_lifecycle_ctx = NULL;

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
	size_t n = strlen(s);
	char *out = (char *)malloc(n + 1);
	if (out != NULL) {
		memcpy(out, s, n + 1);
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
		return vulpi_strdup_c("");
	}
	size_t len = strlen(utf);
	char *copy = (char *)malloc(len + 1);
	if (copy != NULL) {
		memcpy(copy, utf, len + 1);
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
		if (jscript != NULL) {
			(*env)->CallStaticVoidMethod(env, cls, m_script, (jlong)(uintptr_t)h, jscript);
			(*env)->DeleteLocalRef(env, jscript);
			if ((*env)->ExceptionCheck(env)) {
				(*env)->ExceptionClear(env);
			}
		}
	}
	if (cls != NULL && m_create != NULL) {
		jstring jtitle = (*env)->NewStringUTF(env, h->title != NULL ? h->title : "Vulpi");
		jstring jurl = (*env)->NewStringUTF(env, h->last_url != NULL ? h->last_url : "");
		(*env)->CallStaticVoidMethod(env, cls, m_create, (jlong)(uintptr_t)h,
		    jtitle, jurl, h->debug ? JNI_TRUE : JNI_FALSE);
		if (jtitle != NULL) {
			(*env)->DeleteLocalRef(env, jtitle);
		}
		if (jurl != NULL) {
			(*env)->DeleteLocalRef(env, jurl);
		}
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		}
	}
	vulpi_detach_env(did_attach);
}

// ---------------------------------------------------------------------------
// Pure-C API exported to V (`webview_android.c.v`)
// ---------------------------------------------------------------------------

int vulpi_android_has_attached_activity(void) {
	pthread_mutex_lock(&g_jni_mu);
	int ok = (g_jvm != NULL && g_activity != NULL && g_bridge_cls != NULL) ? 1 : 0;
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
    int debug, int allow_subframes, int max_payload_bytes,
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
	h->debug = debug;
	h->allow_subframes = allow_subframes;
	h->max_payload_bytes = max_payload_bytes;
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
	if (jurl != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jurl);
		(*env)->DeleteLocalRef(env, jurl);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		}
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
	if (jhtml != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jhtml);
		(*env)->DeleteLocalRef(env, jhtml);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		}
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
	if (jjs != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jjs);
		(*env)->DeleteLocalRef(env, jjs);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		}
	}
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
	if (jtitle != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jlong)(uintptr_t)h, jtitle);
		(*env)->DeleteLocalRef(env, jtitle);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		}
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
			if ((*env)->ExceptionCheck(env)) {
				(*env)->ExceptionClear(env);
			}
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
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
	}
	vulpi_detach_env(did_attach);
}

void vulpi_android_scheme_reply(void *resp_ctx, int status, const char *reason,
    const char *mime_type, const char *headers_block, const void *body, int body_len) {
	VulpiAndroidSchemeResult *res = (VulpiAndroidSchemeResult *)resp_ctx;
	if (res == NULL) {
		return;
	}
	res->status = status;
	res->reason = vulpi_strdup_c(reason != NULL ? reason : "OK");
	res->mime_type = vulpi_strdup_c(mime_type != NULL ? mime_type : "application/octet-stream");
	res->headers_block = vulpi_strdup_c(headers_block != NULL ? headers_block : "");
	if (body != NULL && body_len > 0) {
		res->body = malloc((size_t)body_len);
		if (res->body != NULL) {
			memcpy(res->body, body, (size_t)body_len);
			res->body_len = body_len;
		} else {
			res->body_len = 0;
		}
	} else {
		res->body = NULL;
		res->body_len = 0;
	}
	res->ok = 1;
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

	g_m_create_webview = (*env)->GetStaticMethodID(env, clazz, "createWebView",
	    "(JLjava/lang/String;Ljava/lang/String;Z)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		g_m_create_webview = NULL;
	}
	g_m_navigate = (*env)->GetStaticMethodID(env, clazz, "navigate",
	    "(JLjava/lang/String;)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		g_m_navigate = NULL;
	}
	g_m_eval_js = (*env)->GetStaticMethodID(env, clazz, "evalJs",
	    "(JLjava/lang/String;)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		g_m_eval_js = NULL;
	}
	g_m_set_title = (*env)->GetStaticMethodID(env, clazz, "setTitle",
	    "(JLjava/lang/String;)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		g_m_set_title = NULL;
	}
	g_m_destroy = (*env)->GetStaticMethodID(env, clazz, "destroy", "(J)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		g_m_destroy = NULL;
	}
	g_m_dispatch_main = (*env)->GetStaticMethodID(env, clazz, "dispatchMain", "(J)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		g_m_dispatch_main = NULL;
	}
	g_m_set_bridge_script = vulpi_find_optional_static_method(env, clazz,
	    "setBridgeScript", "(JLjava/lang/String;)V");
	g_m_load_html = vulpi_find_optional_static_method(env, clazz,
	    "loadHtml", "(JLjava/lang/String;)V");

	int should_start = 0;
	if (!g_v_main_started) {
		g_v_main_started = 1;
		should_start = 1;
	}
	VulpiAndroidHandle *reattach = should_start ? NULL : g_handles_head;
	pthread_mutex_unlock(&g_jni_mu);

	if (should_start) {
		if (vulpi_v_main != NULL) {
			char *argv[] = {"vulpi", NULL};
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
	cb(ctx, raw_copy, raw_len, origin_copy, is_main_frame ? 1 : 0);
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
	jclass int_cls = (*env)->FindClass(env, "java/lang/Integer");
	jmethodID int_init = int_cls != NULL ? (*env)->GetMethodID(env, int_cls, "<init>", "(I)V") : NULL;
	if (obj_cls == NULL || int_cls == NULL || int_init == NULL) {
		free(res.reason);
		free(res.mime_type);
		free(res.headers_block);
		free(res.body);
		return NULL;
	}

	jobjectArray arr = (*env)->NewObjectArray(env, 5, obj_cls, NULL);
	if (arr != NULL) {
		jobject jstatus = (*env)->NewObject(env, int_cls, int_init, (jint)res.status);
		jstring jreason = (*env)->NewStringUTF(env, res.reason != NULL ? res.reason : "OK");
		jstring jmime = (*env)->NewStringUTF(env, res.mime_type != NULL ? res.mime_type : "application/octet-stream");
		jstring jhdrs = (*env)->NewStringUTF(env, res.headers_block != NULL ? res.headers_block : "");
		jbyteArray jbody = (*env)->NewByteArray(env, (jsize)res.body_len);
		if (jbody != NULL && res.body != NULL && res.body_len > 0) {
			(*env)->SetByteArrayRegion(env, jbody, 0, (jsize)res.body_len, (const jbyte *)res.body);
		}
		(*env)->SetObjectArrayElement(env, arr, 0, jstatus);
		(*env)->SetObjectArrayElement(env, arr, 1, jreason);
		(*env)->SetObjectArrayElement(env, arr, 2, jmime);
		(*env)->SetObjectArrayElement(env, arr, 3, jhdrs);
		(*env)->SetObjectArrayElement(env, arr, 4, jbody);
		if (jstatus) (*env)->DeleteLocalRef(env, jstatus);
		if (jreason) (*env)->DeleteLocalRef(env, jreason);
		if (jmime) (*env)->DeleteLocalRef(env, jmime);
		if (jhdrs) (*env)->DeleteLocalRef(env, jhdrs);
		if (jbody) (*env)->DeleteLocalRef(env, jbody);
	}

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
	int allowed = cb(ctx, url_copy, is_main_frame ? 1 : 0);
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
	cb(ctx, (int)event_code);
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
