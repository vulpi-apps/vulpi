#ifndef VULPI_BIOMETRICS_ANDROID_H
#define VULPI_BIOMETRICS_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

// Returns: 0=unavailable, 1=available+enrolled, 2=not_enrolled.
static inline int vulpi_biometrics_android_available(void) {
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "biometricsAvailable", "()I");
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
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return rc;
}

// Returns: 0=failed, 1=succeeded, 2=cancelled.
static inline int vulpi_biometrics_android_authenticate(const char *reason, int allow_device_credential) {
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "authenticateBiometric", "(Ljava/lang/String;Z)I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jstring jreason = (*env)->NewStringUTF(env, reason ? reason : "Authenticate");
		rc = (int)(*env)->CallStaticIntMethod(env, cls, mid, jreason,
		    allow_device_credential ? JNI_TRUE : JNI_FALSE);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			rc = 0;
		}
		if (jreason) (*env)->DeleteLocalRef(env, jreason);
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return rc;
}
#endif

#endif
