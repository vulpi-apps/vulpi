// Android backend of webview.CredentialStore: JNI calls into the static
// VulpiBridge.credentialSet/Get/Delete methods, which keep secrets encrypted
// under an Android Keystore AES-GCM key (see bundler/android.v). // DevSkim: ignore DS440011
#ifndef VULPI_SECURE_STORAGE_ANDROID_H
#define VULPI_SECURE_STORAGE_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "webview_android_jni.h"

// vulpi_cred_env returns a JNIEnv for the calling thread, attaching it when
// needed (IPC workers are native threads). *attached tells the caller to detach.
static inline JNIEnv *vulpi_cred_env(int *attached) {
	*attached = 0;
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	if (vm == NULL || vulpi_android_get_bridge_class() == NULL) {
		return NULL;
	}
	JNIEnv *env = NULL;
	jint rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) {
			return NULL;
		}
		*attached = 1;
	} else if (rc != JNI_OK) {
		return NULL;
	}
	return env;
}

static inline void vulpi_cred_release(int attached) {
	if (attached) {
		JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
		(*vm)->DetachCurrentThread(vm);
	}
}

static inline int vulpi_cred_clear_exception(JNIEnv *env) {
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	return 0;
}

// Returns 1 on success, 0 on failure.
static inline int vulpi_credential_android_set(const char *app, const char *key,
    const unsigned char *value, int value_len) {
	int attached = 0;
	JNIEnv *env = vulpi_cred_env(&attached);
	if (env == NULL) {
		return 0;
	}
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "credentialSet", "(Ljava/lang/String;Ljava/lang/String;[B)Z");
	if (vulpi_cred_clear_exception(env)) {
		mid = NULL;
	}
	if (mid != NULL) {
		jstring japp = (*env)->NewStringUTF(env, app);
		jstring jkey = (*env)->NewStringUTF(env, key);
		jbyteArray jval = (*env)->NewByteArray(env, value_len);
		if (japp != NULL && jkey != NULL && jval != NULL) {
			(*env)->SetByteArrayRegion(env, jval, 0, value_len, (const jbyte *)value);
			ok = (*env)->CallStaticBooleanMethod(env, cls, mid, japp, jkey, jval) ? 1 : 0;
			if (vulpi_cred_clear_exception(env)) {
				ok = 0;
			}
		}
		vulpi_cred_clear_exception(env);
		if (jval != NULL) (*env)->DeleteLocalRef(env, jval);
		if (jkey != NULL) (*env)->DeleteLocalRef(env, jkey);
		if (japp != NULL) (*env)->DeleteLocalRef(env, japp);
	}
	vulpi_cred_release(attached);
	return ok;
}

// Returns a malloc'd copy of the secret (NUL-terminated, *out_len bytes) and
// *status = 1; NULL with *status = 0 when missing, or -1 on vault error.
static inline unsigned char *vulpi_credential_android_get(const char *app, const char *key,
    int *status, int *out_len) {
	*status = -1;
	*out_len = 0;
	int attached = 0;
	JNIEnv *env = vulpi_cred_env(&attached);
	if (env == NULL) {
		return NULL;
	}
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	unsigned char *out = NULL;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "credentialGet", "(Ljava/lang/String;Ljava/lang/String;)[B");
	if (vulpi_cred_clear_exception(env)) {
		mid = NULL;
	}
	if (mid != NULL) {
		jstring japp = (*env)->NewStringUTF(env, app);
		jstring jkey = (*env)->NewStringUTF(env, key);
		jbyteArray res = NULL;
		if (japp != NULL && jkey != NULL) {
			res = (jbyteArray)(*env)->CallStaticObjectMethod(env, cls, mid, japp, jkey);
			if (vulpi_cred_clear_exception(env)) {
				res = NULL;
			}
		}
		if (res != NULL) {
			jsize n = (*env)->GetArrayLength(env, res);
			jbyte *bytes = n > 0 ? (*env)->GetByteArrayElements(env, res, NULL) : NULL;
			if (bytes != NULL) {
				if (bytes[0] == 0) {
					*status = 0;
				} else if (bytes[0] == 1) {
					out = (unsigned char *)malloc((size_t)n); // DevSkim: ignore DS161085 (bounded by jbyteArray length n)
					if (out != NULL) {
						memcpy(out, bytes + 1, (size_t)(n - 1)); // DevSkim: ignore DS121708 (exact n-1 copy into n-byte buffer)
						out[n - 1] = 0;
						*out_len = (int)(n - 1);
						*status = 1;
					}
				}
				memset(bytes, 0, (size_t)n);
				(*env)->ReleaseByteArrayElements(env, res, bytes, 0);
			}
			(*env)->DeleteLocalRef(env, res);
		}
		vulpi_cred_clear_exception(env);
		if (jkey != NULL) (*env)->DeleteLocalRef(env, jkey);
		if (japp != NULL) (*env)->DeleteLocalRef(env, japp);
	}
	vulpi_cred_release(attached);
	return out;
}

// Returns 1 on success (also when the entry did not exist), 0 on failure.
static inline int vulpi_credential_android_delete(const char *app, const char *key) {
	int attached = 0;
	JNIEnv *env = vulpi_cred_env(&attached);
	if (env == NULL) {
		return 0;
	}
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "credentialDelete", "(Ljava/lang/String;Ljava/lang/String;)Z");
	if (vulpi_cred_clear_exception(env)) {
		mid = NULL;
	}
	if (mid != NULL) {
		jstring japp = (*env)->NewStringUTF(env, app);
		jstring jkey = (*env)->NewStringUTF(env, key);
		if (japp != NULL && jkey != NULL) {
			ok = (*env)->CallStaticBooleanMethod(env, cls, mid, japp, jkey) ? 1 : 0;
			if (vulpi_cred_clear_exception(env)) {
				ok = 0;
			}
		}
		vulpi_cred_clear_exception(env);
		if (jkey != NULL) (*env)->DeleteLocalRef(env, jkey);
		if (japp != NULL) (*env)->DeleteLocalRef(env, japp);
	}
	vulpi_cred_release(attached);
	return ok;
}

// vulpi_credential_android_free wipes and frees a secret returned by get.
static inline void vulpi_credential_android_free(unsigned char *value, int len) {
	if (value != NULL) {
		memset(value, 0, (size_t)len);
		free(value);
	}
}
#endif

#endif
