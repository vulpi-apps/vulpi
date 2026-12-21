#ifndef VULPI_PUSH_ANDROID_H
#define VULPI_PUSH_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>
#include <string.h>

typedef void (*VulpiPushAndroidTokenCb)(const char *endpoint, const char *token,
    const char *transport, const char *distributor);
typedef void (*VulpiPushAndroidMsgCb)(const char *id, const char *title, const char *body,
    const char *transport, int encrypted, const char *encoding, const char *ciphertext, int opened);

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));
extern void vulpi_android_register_push_token_cb(void *cb) __attribute__((weak));
extern void vulpi_android_register_push_message_cb(void *cb) __attribute__((weak));

static inline void vulpi_push_android_set_callbacks(void *token_cb, void *msg_cb) {
	if (vulpi_android_register_push_token_cb) {
		vulpi_android_register_push_token_cb(token_cb);
	}
	if (vulpi_android_register_push_message_cb) {
		vulpi_android_register_push_message_cb(msg_cb);
	}
}

static inline int vulpi_push_android_register(const char *transport, const char *distributor,
    const char *vapid_key, char *out_ep, int out_ep_cap, char *out_dist, int out_dist_cap) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class || out_ep == NULL || out_ep_cap <= 0) {
		return 0;
	}
	out_ep[0] = '\0';
	if (out_dist != NULL && out_dist_cap > 0) {
		out_dist[0] = '\0';
	}
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) {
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
	int rc = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "pushRegister",
	    "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)[Ljava/lang/String;");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jstring jtr = (*env)->NewStringUTF(env, transport != NULL ? transport : "unifiedpush");
		jstring jdist = (*env)->NewStringUTF(env, distributor != NULL ? distributor : "");
		jstring jvapid = (*env)->NewStringUTF(env, vapid_key != NULL ? vapid_key : "");
		jobjectArray res = (jobjectArray)(*env)->CallStaticObjectMethod(env, cls, mid, jtr, jdist, jvapid);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			res = NULL;
		}
		if (res != NULL) {
			jsize n = (*env)->GetArrayLength(env, res);
			if (n >= 1) {
				jstring jep = (jstring)(*env)->GetObjectArrayElement(env, res, 0);
				if (jep != NULL) {
					const char *ep_utf = (*env)->GetStringUTFChars(env, jep, NULL);
					if (ep_utf != NULL) {
						if (strcmp(ep_utf, "__PERMISSION_DENIED__") == 0) {
							rc = 2;
						} else if (ep_utf[0] != '\0') {
							strncpy(out_ep, ep_utf, (size_t)(out_ep_cap - 1));
							out_ep[out_ep_cap - 1] = '\0';
							rc = 1;
						}
						(*env)->ReleaseStringUTFChars(env, jep, ep_utf);
					}
					(*env)->DeleteLocalRef(env, jep);
				}
			}
			if (rc == 1 && n >= 2 && out_dist != NULL && out_dist_cap > 0) {
				jstring jd = (jstring)(*env)->GetObjectArrayElement(env, res, 1);
				if (jd != NULL) {
					const char *d_utf = (*env)->GetStringUTFChars(env, jd, NULL);
					if (d_utf != NULL) {
						strncpy(out_dist, d_utf, (size_t)(out_dist_cap - 1));
						out_dist[out_dist_cap - 1] = '\0';
						(*env)->ReleaseStringUTFChars(env, jd, d_utf);
					}
					(*env)->DeleteLocalRef(env, jd);
				}
			}
			(*env)->DeleteLocalRef(env, res);
		}
		if (jtr != NULL) (*env)->DeleteLocalRef(env, jtr);
		if (jdist != NULL) (*env)->DeleteLocalRef(env, jdist);
		if (jvapid != NULL) (*env)->DeleteLocalRef(env, jvapid);
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return rc;
}

static inline int vulpi_push_android_unregister(void) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class) {
		return 0;
	}
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) {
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
	int rc = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "pushUnregister", "()Z");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jboolean ok = (*env)->CallStaticBooleanMethod(env, cls, mid);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else if (ok == JNI_TRUE) {
			rc = 1;
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return rc;
}

static inline int vulpi_push_android_perm_call(const char *method_name) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class) {
		return 0;
	}
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) {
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
	int rc = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, method_name, "(I)I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		// Permission code 4 corresponds to notifications (POST_NOTIFICATIONS).
		rc = (int)(*env)->CallStaticIntMethod(env, cls, mid, (jint)4);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			rc = 0;
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return rc;
}

static inline int vulpi_push_android_get_permission_state(void) {
	return vulpi_push_android_perm_call("checkPermission");
}

static inline int vulpi_push_android_request_permission(void) {
	return vulpi_push_android_perm_call("requestPermission");
}
#endif

#endif
