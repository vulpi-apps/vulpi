#ifndef VULPI_NFC_ANDROID_H
#define VULPI_NFC_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdio.h>
#include <string.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

static inline JNIEnv *vulpi_nfc_android_env(int *attached) {
	*attached = 0;
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class) {
		return NULL;
	}
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) {
		return NULL;
	}
	JNIEnv *env = NULL;
	jint get_rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) {
			return NULL;
		}
		*attached = 1;
	} else if (get_rc != JNI_OK || env == NULL) {
		return NULL;
	}
	return env;
}

static inline void vulpi_nfc_android_detach(int attached) {
	if (attached && vulpi_android_get_jvm) {
		JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
		if (vm != NULL) (*vm)->DetachCurrentThread(vm);
	}
}

// Returns: 0=unavailable, 1=available+enabled, 2=disabled.
static inline int vulpi_nfc_android_available(void) {
	int attached = 0;
	JNIEnv *env = vulpi_nfc_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int rc = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "nfcIsAvailable", "()I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		rc = (int)(*env)->CallStaticIntMethod(env, cls, mid);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			rc = 0;
		}
	}
	vulpi_nfc_android_detach(attached);
	return rc;
}

static inline int vulpi_nfc_android_scan(int timeout_ms, const char *kind, char *out_buf, int out_cap) {
	if (out_buf && out_cap > 0) out_buf[0] = '\0';
	int attached = 0;
	JNIEnv *env = vulpi_nfc_android_env(&attached);
	if (env == NULL) {
		if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: Android bridge not attached");
		return 0;
	}
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "nfcScan", "(ILjava/lang/String;)Ljava/lang/String;");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	int ok = 0;
	if (mid != NULL) {
		jstring jkind = (*env)->NewStringUTF(env, kind ? kind : "ndef");
		jstring jres = (jstring)(*env)->CallStaticObjectMethod(env, cls, mid, (jint)timeout_ms, jkind);
		if (!(*env)->ExceptionCheck(env) && jres != NULL) {
			const char *utf = (*env)->GetStringUTFChars(env, jres, NULL);
			if (utf != NULL) {
				if (strncmp(utf, "error:", 6) == 0) {
					if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", utf + 6);
					ok = 0;
				} else {
					if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", utf);
					ok = 1;
				}
				(*env)->ReleaseStringUTFChars(env, jres, utf);
			}
			(*env)->DeleteLocalRef(env, jres);
		} else {
			(*env)->ExceptionClear(env);
			if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "NFC scan failed");
		}
		if (jkind) (*env)->DeleteLocalRef(env, jkind);
	} else if (out_buf && out_cap > 0) {
		snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: nfcScan bridge missing");
	}
	vulpi_nfc_android_detach(attached);
	return ok;
}

static inline int vulpi_nfc_android_write(const unsigned char *ndef_bytes, int ndef_len,
    int timeout_ms, int make_read_only, char *out_buf, int out_cap) {
	if (out_buf && out_cap > 0) out_buf[0] = '\0';
	int attached = 0;
	JNIEnv *env = vulpi_nfc_android_env(&attached);
	if (env == NULL) {
		if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: Android bridge not attached");
		return 0;
	}
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "nfcWrite", "([BIZ)Ljava/lang/String;");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	int ok = 0;
	if (mid != NULL) {
		jbyteArray jarr = (*env)->NewByteArray(env, (jsize)ndef_len);
		if (jarr != NULL && ndef_len > 0 && ndef_bytes != NULL) {
			(*env)->SetByteArrayRegion(env, jarr, 0, (jsize)ndef_len, (const jbyte *)ndef_bytes);
		}
		jstring jres = (jstring)(*env)->CallStaticObjectMethod(env, cls, mid, jarr,
		    (jint)timeout_ms, make_read_only ? JNI_TRUE : JNI_FALSE);
		if (!(*env)->ExceptionCheck(env) && jres != NULL) {
			const char *utf = (*env)->GetStringUTFChars(env, jres, NULL);
			if (utf != NULL) {
				if (strncmp(utf, "error:", 6) == 0) {
					if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", utf + 6);
					ok = 0;
				} else {
					if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", utf);
					ok = 1;
				}
				(*env)->ReleaseStringUTFChars(env, jres, utf);
			}
			(*env)->DeleteLocalRef(env, jres);
		} else {
			(*env)->ExceptionClear(env);
			if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "NFC write failed");
		}
		if (jarr) (*env)->DeleteLocalRef(env, jarr);
	} else if (out_buf && out_cap > 0) {
		snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: nfcWrite bridge missing");
	}
	vulpi_nfc_android_detach(attached);
	return ok;
}

static inline int vulpi_nfc_android_cancel(void) {
	int attached = 0;
	JNIEnv *env = vulpi_nfc_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "nfcCancel", "()Z");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	int rc = 0;
	if (mid != NULL) {
		rc = (*env)->CallStaticBooleanMethod(env, cls, mid) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			rc = 0;
		}
	}
	vulpi_nfc_android_detach(attached);
	return rc;
}
#endif

#endif
