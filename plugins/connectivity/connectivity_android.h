#ifndef VULPI_CONNECTIVITY_ANDROID_H
#define VULPI_CONNECTIVITY_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

// Returns: -1=bridge unavailable, 0=offline, 1=wifi, 2=cellular, 3=ethernet, 4=other.
static inline int vulpi_connectivity_android_query(void) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class) {
		return -1;
	}
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) {
		return -1;
	}
	JNIEnv *env = NULL;
	int attached = 0;
	jint get_rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) {
			return -1;
		}
		attached = 1;
	} else if (get_rc != JNI_OK || env == NULL) {
		return -1;
	}
	int res = -1;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "getConnectivityInfo", "()I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		res = (int)(*env)->CallStaticIntMethod(env, cls, mid);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			res = -1;
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return res;
}
#endif

#endif
