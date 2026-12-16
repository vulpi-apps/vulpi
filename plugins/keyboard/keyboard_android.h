#ifndef VULPI_KEYBOARD_ANDROID_H
#define VULPI_KEYBOARD_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>

typedef void (*VulpiKeyboardAndroidEventCb)(int visible, int height_px, int duration_ms);

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));
extern void vulpi_android_register_keyboard_cb(void *cb) __attribute__((weak));

static VulpiKeyboardAndroidEventCb g_vulpi_keyboard_android_cb = NULL;

static inline void vulpi_keyboard_android_set_callback(void *cb) {
	g_vulpi_keyboard_android_cb = (VulpiKeyboardAndroidEventCb)cb;
	if (vulpi_android_register_keyboard_cb) {
		vulpi_android_register_keyboard_cb(cb);
	}
}

static inline int vulpi_keyboard_android_call_void(const char *method_name) {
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, method_name, "()Z");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jboolean res = (*env)->CallStaticBooleanMethod(env, cls, mid);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else {
			ok = res ? 1 : 0;
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return ok;
}

static inline int vulpi_keyboard_android_show(void) {
	return vulpi_keyboard_android_call_void("showKeyboard");
}

static inline int vulpi_keyboard_android_hide(void) {
	return vulpi_keyboard_android_call_void("hideKeyboard");
}

static inline int vulpi_keyboard_android_set_resize_mode(int mode_code) {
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "setKeyboardResizeMode", "(I)Z");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jboolean res = (*env)->CallStaticBooleanMethod(env, cls, mid, (jint)mode_code);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else {
			ok = res ? 1 : 0;
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return ok;
}
#endif

#endif
