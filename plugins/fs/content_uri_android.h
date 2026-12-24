// Android ContentResolver JNI bridge for granted SAF `content://` URIs.
#ifndef VULPI_FS_CONTENT_URI_ANDROID_H
#define VULPI_FS_CONTENT_URI_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

static inline JNIEnv *vulpi_fs_android_env(int *attached) {
	*attached = 0;
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class) return NULL;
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

static inline void vulpi_fs_android_release_env(int attached) {
	if (attached && vulpi_android_get_jvm) {
		JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
		if (vm != NULL) (*vm)->DetachCurrentThread(vm);
	}
}

static inline int vulpi_fs_android_clear_exc(JNIEnv *env) {
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	return 0;
}

static inline void vulpi_fs_android_content_free(void *ptr) {
	if (ptr != NULL) free(ptr);
}

// Returns 1 on success (*out_ptr may be NULL when *out_len == 0), 0 on failure.
static inline int vulpi_fs_android_content_read(const char *uri, void **out_ptr, int64_t *out_len) {
	if (out_ptr != NULL) *out_ptr = NULL;
	if (out_len != NULL) *out_len = 0;
	if (uri == NULL || out_ptr == NULL || out_len == NULL) return 0;
	int attached = 0;
	JNIEnv *env = vulpi_fs_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "contentReadBytes", "(Ljava/lang/String;)[B");
	if (vulpi_fs_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring juri = (*env)->NewStringUTF(env, uri);
		if (!vulpi_fs_android_clear_exc(env) && juri != NULL) {
			jbyteArray arr = (jbyteArray)(*env)->CallStaticObjectMethod(env, cls, mid, juri);
			if (!vulpi_fs_android_clear_exc(env) && arr != NULL) {
				jsize len = (*env)->GetArrayLength(env, arr);
				if (len == 0) {
					*out_ptr = NULL;
					*out_len = 0;
					ok = 1;
				} else if (len > 0) {
					void *buf = calloc((size_t)len, 1);
					if (buf != NULL) {
						(*env)->GetByteArrayRegion(env, arr, 0, len, (jbyte *)buf);
						if (!vulpi_fs_android_clear_exc(env)) {
							*out_ptr = buf;
							*out_len = (int64_t)len;
							ok = 1;
						} else {
							free(buf);
						}
					}
				}
				(*env)->DeleteLocalRef(env, arr);
			}
			(*env)->DeleteLocalRef(env, juri);
		}
	}
	vulpi_fs_android_release_env(attached);
	return ok;
}

// Returns 1 on success, 0 on failure.
static inline int vulpi_fs_android_content_write(const char *uri, const void *data, int64_t len) {
	if (uri == NULL || len < 0) return 0;
	if (len > 0 && data == NULL) return 0;
	int attached = 0;
	JNIEnv *env = vulpi_fs_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "contentWriteBytes", "(Ljava/lang/String;[B)Z");
	if (vulpi_fs_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring juri = (*env)->NewStringUTF(env, uri);
		jbyteArray jarr = (*env)->NewByteArray(env, (jsize)len);
		if (!vulpi_fs_android_clear_exc(env) && juri != NULL && jarr != NULL) {
			if (len > 0) {
				(*env)->SetByteArrayRegion(env, jarr, 0, (jsize)len, (const jbyte *)data);
			}
			if (!vulpi_fs_android_clear_exc(env)) {
				ok = (*env)->CallStaticBooleanMethod(env, cls, mid, juri, jarr) ? 1 : 0;
				if (vulpi_fs_android_clear_exc(env)) ok = 0;
			}
		}
		vulpi_fs_android_clear_exc(env);
		if (jarr != NULL) (*env)->DeleteLocalRef(env, jarr);
		if (juri != NULL) (*env)->DeleteLocalRef(env, juri);
	}
	vulpi_fs_android_release_env(attached);
	return ok;
}

// Returns 1 on success, 0 on failure.
static inline int vulpi_fs_android_content_stat(const char *uri, int64_t *out_size, int *out_is_dir, int64_t *out_mod_sec) {
	if (uri == NULL) return 0;
	int attached = 0;
	JNIEnv *env = vulpi_fs_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "contentStat", "(Ljava/lang/String;)[J");
	if (vulpi_fs_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring juri = (*env)->NewStringUTF(env, uri);
		if (!vulpi_fs_android_clear_exc(env) && juri != NULL) {
			jlongArray arr = (jlongArray)(*env)->CallStaticObjectMethod(env, cls, mid, juri);
			if (!vulpi_fs_android_clear_exc(env) && arr != NULL) {
				if ((*env)->GetArrayLength(env, arr) >= 3) {
					jlong vals[3] = {0, 0, 0};
					(*env)->GetLongArrayRegion(env, arr, 0, 3, vals);
					if (!vulpi_fs_android_clear_exc(env)) {
						if (out_size != NULL) *out_size = (int64_t)vals[0];
						if (out_is_dir != NULL) *out_is_dir = vals[1] != 0 ? 1 : 0;
						if (out_mod_sec != NULL) *out_mod_sec = (int64_t)vals[2];
						ok = 1;
					}
				}
				(*env)->DeleteLocalRef(env, arr);
			}
			(*env)->DeleteLocalRef(env, juri);
		}
	}
	vulpi_fs_android_release_env(attached);
	return ok;
}

// Returns a calloc-owned newline-delimited list string, or NULL on error.
static inline char *vulpi_fs_android_content_list(const char *uri) {
	if (uri == NULL) return NULL;
	int attached = 0;
	JNIEnv *env = vulpi_fs_android_env(&attached);
	if (env == NULL) return NULL;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	char *out = NULL;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "contentList", "(Ljava/lang/String;)Ljava/lang/String;");
	if (vulpi_fs_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring juri = (*env)->NewStringUTF(env, uri);
		if (!vulpi_fs_android_clear_exc(env) && juri != NULL) {
			jstring jres = (jstring)(*env)->CallStaticObjectMethod(env, cls, mid, juri);
			if (!vulpi_fs_android_clear_exc(env) && jres != NULL) {
				const char *utf = (*env)->GetStringUTFChars(env, jres, NULL);
				if (utf != NULL) {
					size_t n = strnlen(utf, 4 * 1024 * 1024);
					out = (char *)calloc(n + 1, 1);
					if (out != NULL) {
						for (size_t i = 0; i < n; ++i) out[i] = utf[i];
					}
					(*env)->ReleaseStringUTFChars(env, jres, utf);
				}
				(*env)->DeleteLocalRef(env, jres);
			}
			(*env)->DeleteLocalRef(env, juri);
		}
	}
	vulpi_fs_android_release_env(attached);
	return out;
}

static inline int vulpi_fs_android_content_exists(const char *uri) {
	if (uri == NULL) return 0;
	int attached = 0;
	JNIEnv *env = vulpi_fs_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "contentExists", "(Ljava/lang/String;)Z");
	if (vulpi_fs_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring juri = (*env)->NewStringUTF(env, uri);
		if (!vulpi_fs_android_clear_exc(env) && juri != NULL) {
			ok = (*env)->CallStaticBooleanMethod(env, cls, mid, juri) ? 1 : 0;
			if (vulpi_fs_android_clear_exc(env)) ok = 0;
			(*env)->DeleteLocalRef(env, juri);
		}
	}
	vulpi_fs_android_release_env(attached);
	return ok;
}

static inline int vulpi_fs_android_content_delete(const char *uri) {
	if (uri == NULL) return 0;
	int attached = 0;
	JNIEnv *env = vulpi_fs_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "contentDelete", "(Ljava/lang/String;)Z");
	if (vulpi_fs_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring juri = (*env)->NewStringUTF(env, uri);
		if (!vulpi_fs_android_clear_exc(env) && juri != NULL) {
			ok = (*env)->CallStaticBooleanMethod(env, cls, mid, juri) ? 1 : 0;
			if (vulpi_fs_android_clear_exc(env)) ok = 0;
			(*env)->DeleteLocalRef(env, juri);
		}
	}
	vulpi_fs_android_release_env(attached);
	return ok;
}
#endif

#endif
