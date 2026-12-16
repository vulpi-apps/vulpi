#ifndef VULPI_CAMERA_ANDROID_H
#define VULPI_CAMERA_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>
#include <string.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

static inline void vulpi_camera_copy_jstr(JNIEnv *env, jstring js, char *dst, int cap) {
	if (dst == NULL || cap <= 0) return;
	dst[0] = '\0';
	if (js == NULL) return;
	const char *utf = (*env)->GetStringUTFChars(env, js, NULL);
	if (utf != NULL) {
		size_t n = strlen(utf);
		if (n >= (size_t)cap) n = (size_t)cap - 1;
		memcpy(dst, utf, n);
		dst[n] = '\0';
		(*env)->ReleaseStringUTFChars(env, js, utf);
	}
}

static inline int vulpi_camera_android_check_perm(JNIEnv *env, jclass cls, int kind) {
	jmethodID perm_mid = (*env)->GetStaticMethodID(env, cls, "checkPermission", "(I)I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	if (perm_mid == NULL) return 1;
	jint rc = (*env)->CallStaticIntMethod(env, cls, perm_mid, (jint)kind);
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	return rc == 1 ? 1 : 0;
}

static inline int vulpi_camera_android_capture(int quality, int front, int max_w, int max_h,
    char *out_path, int path_cap, int *out_w, int *out_h, int64_t *out_size) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class || out_path == NULL) return 0;
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) return 0;
	JNIEnv *env = NULL;
	int attached = 0;
	jint get_rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) return 0;
		attached = 1;
	} else if (get_rc != JNI_OK || env == NULL) {
		return 0;
	}
	if (!vulpi_camera_android_check_perm(env, cls, 1)) {
		if (attached) (*vm)->DetachCurrentThread(vm);
		return 2;
	}
	int rc = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "capturePhoto", "(IZII)[Ljava/lang/String;");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jobjectArray res = (jobjectArray)(*env)->CallStaticObjectMethod(env, cls, mid,
		    (jint)quality, front ? JNI_TRUE : JNI_FALSE, (jint)max_w, (jint)max_h);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else if (res != NULL) {
			jsize n = (*env)->GetArrayLength(env, res);
			if (n >= 1) {
				jstring jstatus = (jstring)(*env)->GetObjectArrayElement(env, res, 0);
				char status_buf[32];
				vulpi_camera_copy_jstr(env, jstatus, status_buf, sizeof(status_buf));
				if (jstatus) (*env)->DeleteLocalRef(env, jstatus);
				if (strcmp(status_buf, "ok") == 0 && n >= 2) {
					jstring jpath = (jstring)(*env)->GetObjectArrayElement(env, res, 1);
					vulpi_camera_copy_jstr(env, jpath, out_path, path_cap);
					if (jpath) (*env)->DeleteLocalRef(env, jpath);
					if (out_w) *out_w = 0;
					if (out_h) *out_h = 0;
					if (out_size) *out_size = 0;
					rc = 1;
				} else if (strcmp(status_buf, "cancelled") == 0) {
					rc = 3;
				} else if (strcmp(status_buf, "denied") == 0) {
					rc = 2;
				}
			}
			(*env)->DeleteLocalRef(env, res);
		}
	}
	if (attached) (*vm)->DetachCurrentThread(vm);
	return rc;
}

static inline int vulpi_camera_android_pick(int quality, int multiple, int limit,
    char *out_paths, int paths_cap) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class || out_paths == NULL) return 0;
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) return 0;
	JNIEnv *env = NULL;
	int attached = 0;
	jint get_rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) return 0;
		attached = 1;
	} else if (get_rc != JNI_OK || env == NULL) {
		return 0;
	}
	if (!vulpi_camera_android_check_perm(env, cls, 5)) {
		if (attached) (*vm)->DetachCurrentThread(vm);
		return 2;
	}
	int rc = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "pickImages", "(IZI)[Ljava/lang/String;");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jobjectArray res = (jobjectArray)(*env)->CallStaticObjectMethod(env, cls, mid,
		    (jint)quality, multiple ? JNI_TRUE : JNI_FALSE, (jint)limit);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else if (res != NULL) {
			jsize n = (*env)->GetArrayLength(env, res);
			if (n >= 1) {
				jstring jstatus = (jstring)(*env)->GetObjectArrayElement(env, res, 0);
				char status_buf[32];
				vulpi_camera_copy_jstr(env, jstatus, status_buf, sizeof(status_buf));
				if (jstatus) (*env)->DeleteLocalRef(env, jstatus);
				if (strcmp(status_buf, "ok") == 0 && n >= 2) {
					jstring jpaths = (jstring)(*env)->GetObjectArrayElement(env, res, 1);
					vulpi_camera_copy_jstr(env, jpaths, out_paths, paths_cap);
					if (jpaths) (*env)->DeleteLocalRef(env, jpaths);
					rc = 1;
				} else if (strcmp(status_buf, "cancelled") == 0) {
					rc = 3;
				} else if (strcmp(status_buf, "denied") == 0) {
					rc = 2;
				}
			}
			(*env)->DeleteLocalRef(env, res);
		}
	}
	if (attached) (*vm)->DetachCurrentThread(vm);
	return rc;
}

static inline int vulpi_camera_android_scan_barcode(const char *formats_csv, int timeout_ms, int front,
    char *out_val, int val_cap, char *out_fmt, int fmt_cap) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class || out_val == NULL || out_fmt == NULL) return 0;
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) return 0;
	JNIEnv *env = NULL;
	int attached = 0;
	jint get_rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) return 0;
		attached = 1;
	} else if (get_rc != JNI_OK || env == NULL) {
		return 0;
	}
	if (!vulpi_camera_android_check_perm(env, cls, 1)) {
		if (attached) (*vm)->DetachCurrentThread(vm);
		return 2;
	}
	int rc = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "scanBarcode",
	    "(Ljava/lang/String;IZ)[Ljava/lang/String;");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jstring jfmts = (*env)->NewStringUTF(env, formats_csv != NULL ? formats_csv : "");
		jobjectArray res = (jobjectArray)(*env)->CallStaticObjectMethod(env, cls, mid,
		    jfmts, (jint)timeout_ms, front ? JNI_TRUE : JNI_FALSE);
		if (jfmts) (*env)->DeleteLocalRef(env, jfmts);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else if (res != NULL) {
			jsize n = (*env)->GetArrayLength(env, res);
			if (n >= 1) {
				jstring jstatus = (jstring)(*env)->GetObjectArrayElement(env, res, 0);
				char status_buf[32];
				vulpi_camera_copy_jstr(env, jstatus, status_buf, sizeof(status_buf));
				if (jstatus) (*env)->DeleteLocalRef(env, jstatus);
				if (strcmp(status_buf, "ok") == 0 && n >= 3) {
					jstring jval = (jstring)(*env)->GetObjectArrayElement(env, res, 1);
					jstring jfmt = (jstring)(*env)->GetObjectArrayElement(env, res, 2);
					vulpi_camera_copy_jstr(env, jval, out_val, val_cap);
					vulpi_camera_copy_jstr(env, jfmt, out_fmt, fmt_cap);
					if (jval) (*env)->DeleteLocalRef(env, jval);
					if (jfmt) (*env)->DeleteLocalRef(env, jfmt);
					rc = 1;
				} else if (strcmp(status_buf, "cancelled") == 0) {
					rc = 3;
				} else if (strcmp(status_buf, "denied") == 0) {
					rc = 2;
				}
			}
			(*env)->DeleteLocalRef(env, res);
		}
	}
	if (attached) (*vm)->DetachCurrentThread(vm);
	return rc;
}
#endif

#endif
