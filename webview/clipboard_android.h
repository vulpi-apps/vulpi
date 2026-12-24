// Android JNI shim for plain-text ClipboardManager access.
#ifndef VULPI_CLIPBOARD_ANDROID_H
#define VULPI_CLIPBOARD_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "webview_android_jni.h"

static inline JNIEnv *vulpi_clip_android_env(int *attached) {
	*attached = 0;
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	if (vm == NULL || vulpi_android_get_bridge_class() == NULL) return NULL;
	JNIEnv *env = NULL;
	jint rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) return NULL;
		*attached = 1;
	} else if (rc != JNI_OK || env == NULL) {
		return NULL;
	}
	return env;
}

static inline void vulpi_clip_android_release(int attached) {
	if (attached) {
		JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
		if (vm != NULL) (*vm)->DetachCurrentThread(vm);
	}
}

static inline int vulpi_clip_android_clear_exc(JNIEnv *env) {
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	return 0;
}

static inline void vulpi_clipboard_free(char *text) {
	if (text != NULL) free(text);
}

static inline char *vulpi_clipboard_read(int limit, int *status) {
	if (status != NULL) *status = -1;
	if (limit < 0) return NULL;
	int attached = 0;
	JNIEnv *env = vulpi_clip_android_env(&attached);
	if (env == NULL) return NULL;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	char *out = NULL;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "clipboardReadText", "()Ljava/lang/String;");
	if (vulpi_clip_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring jres = (jstring)(*env)->CallStaticObjectMethod(env, cls, mid);
		if (!vulpi_clip_android_clear_exc(env)) {
			if (jres == NULL) {
				if (status != NULL) *status = 0;
			} else {
				const char *utf = (*env)->GetStringUTFChars(env, jres, NULL);
				if (utf != NULL) {
					size_t max_len = (size_t)limit;
					size_t len = strnlen(utf, max_len + 1);
					if (len <= max_len) {
						out = (char *)calloc(len + 1, 1);
						if (out != NULL) {
							for (size_t i = 0; i < len; ++i) out[i] = utf[i];
							if (status != NULL) *status = 1;
						}
					}
					(*env)->ReleaseStringUTFChars(env, jres, utf);
				}
				(*env)->DeleteLocalRef(env, jres);
			}
		}
	}
	vulpi_clip_android_release(attached);
	return out;
}

static inline int vulpi_clipboard_write(const char *text) {
	if (text == NULL) return 0;
	int attached = 0;
	JNIEnv *env = vulpi_clip_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "clipboardWriteText", "(Ljava/lang/String;)Z");
	if (vulpi_clip_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring jtext = (*env)->NewStringUTF(env, text);
		if (!vulpi_clip_android_clear_exc(env) && jtext != NULL) {
			ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jtext) ? 1 : 0;
			if (vulpi_clip_android_clear_exc(env)) ok = 0;
			(*env)->DeleteLocalRef(env, jtext);
		}
	}
	vulpi_clip_android_release(attached);
	return ok;
}
#endif

#endif
