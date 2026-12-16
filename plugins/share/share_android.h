#ifndef VULPI_SHARE_ANDROID_H
#define VULPI_SHARE_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

static inline int vulpi_share_android_can_share(void) {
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "canShare", "()Z");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			ok = 0;
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return ok;
}

static inline int vulpi_share_android_invoke(const char *title, const char *text,
    const char *url, const char **files, int file_count) {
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "shareContent",
	    "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;[Ljava/lang/String;)Z");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jstring jtitle = (*env)->NewStringUTF(env, title ? title : "");
		jstring jtext = (*env)->NewStringUTF(env, text ? text : "");
		jstring jurl = (*env)->NewStringUTF(env, url ? url : "");
		jclass str_cls = (*env)->FindClass(env, "java/lang/String");
		jobjectArray jfiles = (str_cls != NULL && file_count > 0)
		    ? (*env)->NewObjectArray(env, (jsize)file_count, str_cls, NULL)
		    : NULL;
		if (jfiles != NULL && files != NULL) {
			for (int i = 0; i < file_count; i++) {
				jstring jf = (*env)->NewStringUTF(env, files[i] ? files[i] : "");
				if (jf != NULL) {
					(*env)->SetObjectArrayElement(env, jfiles, (jsize)i, jf);
					(*env)->DeleteLocalRef(env, jf);
				}
			}
		}
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jtitle, jtext, jurl, jfiles) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			ok = 0;
		}
		if (jtitle) (*env)->DeleteLocalRef(env, jtitle);
		if (jtext) (*env)->DeleteLocalRef(env, jtext);
		if (jurl) (*env)->DeleteLocalRef(env, jurl);
		if (jfiles) (*env)->DeleteLocalRef(env, jfiles);
		if (str_cls) (*env)->DeleteLocalRef(env, str_cls);
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return ok;
}
#endif

#endif
