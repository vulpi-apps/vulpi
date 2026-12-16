#ifndef VULPI_HAPTICS_ANDROID_H
#define VULPI_HAPTICS_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

static inline int vulpi_haptics_android_trigger(int kind, int duration_ms) {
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
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "triggerHaptic", "(II)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		(*env)->CallStaticVoidMethod(env, cls, mid, (jint)kind, (jint)duration_ms);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else {
			ok = 1;
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return ok;
}
#endif

#endif
