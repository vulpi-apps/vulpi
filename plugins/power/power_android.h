#ifndef VULPI_POWER_ANDROID_H
#define VULPI_POWER_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

static inline int vulpi_power_android_query(int *pct_out, int *charging_out, int *low_power_out) {
	if (pct_out) *pct_out = -1;
	if (charging_out) *charging_out = 0;
	if (low_power_out) *low_power_out = 0;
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "getPowerInfo", "()[I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jintArray arr = (jintArray)(*env)->CallStaticObjectMethod(env, cls, mid);
		if (!(*env)->ExceptionCheck(env) && arr != NULL) {
			jsize len = (*env)->GetArrayLength(env, arr);
			if (len >= 3) {
				jint buf[3] = {-1, 0, 0};
				(*env)->GetIntArrayRegion(env, arr, 0, 3, buf);
				if (pct_out) *pct_out = (int)buf[0];
				if (charging_out) *charging_out = (int)buf[1];
				if (low_power_out) *low_power_out = (int)buf[2];
				ok = 1;
			}
			(*env)->DeleteLocalRef(env, arr);
		} else if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return ok;
}
#endif

#endif
