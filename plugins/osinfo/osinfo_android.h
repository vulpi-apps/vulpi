#ifndef VULPI_OSINFO_ANDROID_H
#define VULPI_OSINFO_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/system_properties.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_activity(void) __attribute__((weak));

static inline void vulpi_osinfo_read_prop(const char *key, char *out, int out_cap) {
	if (out == NULL || out_cap <= 0) {
		return;
	}
	out[0] = '\0';
	if (key == NULL) {
		return;
	}
	char val[PROP_VALUE_MAX];
	memset(val, 0, sizeof(val)); // DevSkim: ignore DS121708
	int len = __system_property_get(key, val);
	if (len > 0) {
		snprintf(out, (size_t)out_cap, "%s", val);
	}
}

static inline void vulpi_osinfo_android_props(char *os_ver, int os_ver_cap,
    char *model, int model_cap, char *mfr, int mfr_cap) {
	vulpi_osinfo_read_prop("ro.build.version.release", os_ver, os_ver_cap);
	vulpi_osinfo_read_prop("ro.product.model", model, model_cap);
	vulpi_osinfo_read_prop("ro.product.manufacturer", mfr, mfr_cap);
}

static inline int vulpi_osinfo_android_dirs(char *files_out, int files_cap,
    char *cache_out, int cache_cap) {
	if (files_out && files_cap > 0) files_out[0] = '\0';
	if (cache_out && cache_cap > 0) cache_out[0] = '\0';
	if (!vulpi_android_get_jvm || !vulpi_android_get_activity) {
		return 0;
	}
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jobject act = (jobject)vulpi_android_get_activity();
	if (vm == NULL || act == NULL) {
		return 0;
	}
	JNIEnv *env = NULL;
	int attached = 0;
	jint get_rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) {
			return 0;
		}
		attached = 1;
	} else if (get_rc != JNI_OK || env == NULL) {
		return 0;
	}
	int ok = 0;
	jclass ctx_cls = (*env)->GetObjectClass(env, act);
	if (ctx_cls != NULL) {
		jmethodID m_files = (*env)->GetMethodID(env, ctx_cls, "getFilesDir", "()Ljava/io/File;");
		jmethodID m_cache = (*env)->GetMethodID(env, ctx_cls, "getCacheDir", "()Ljava/io/File;");
		jclass file_cls = (*env)->FindClass(env, "java/io/File");
		jmethodID m_abs = file_cls != NULL
		    ? (*env)->GetMethodID(env, file_cls, "getAbsolutePath", "()Ljava/lang/String;")
		    : NULL;
		if (m_files != NULL && m_abs != NULL && files_out != NULL && files_cap > 0) {
			jobject f = (*env)->CallObjectMethod(env, act, m_files);
			if (f != NULL) {
				jstring s = (jstring)(*env)->CallObjectMethod(env, f, m_abs);
				if (s != NULL) {
					const char *u = (*env)->GetStringUTFChars(env, s, NULL);
					if (u != NULL) {
						snprintf(files_out, (size_t)files_cap, "%s", u);
						(*env)->ReleaseStringUTFChars(env, s, u);
						ok = 1;
					}
					(*env)->DeleteLocalRef(env, s);
				}
				(*env)->DeleteLocalRef(env, f);
			}
		}
		if (m_cache != NULL && m_abs != NULL && cache_out != NULL && cache_cap > 0) {
			jobject f = (*env)->CallObjectMethod(env, act, m_cache);
			if (f != NULL) {
				jstring s = (jstring)(*env)->CallObjectMethod(env, f, m_abs);
				if (s != NULL) {
					const char *u = (*env)->GetStringUTFChars(env, s, NULL);
					if (u != NULL) {
						snprintf(cache_out, (size_t)cache_cap, "%s", u);
						(*env)->ReleaseStringUTFChars(env, s, u);
					}
					(*env)->DeleteLocalRef(env, s);
				}
				(*env)->DeleteLocalRef(env, f);
			}
		}
		if (file_cls != NULL) (*env)->DeleteLocalRef(env, file_cls);
		(*env)->DeleteLocalRef(env, ctx_cls);
	}
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return ok;
}
#endif

#endif
