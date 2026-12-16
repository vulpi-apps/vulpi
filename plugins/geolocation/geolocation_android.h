#ifndef VULPI_GEOLOCATION_ANDROID_H
#define VULPI_GEOLOCATION_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>

typedef void (*VulpiGeoAndroidWatchCb)(const char *watch_id, double lat, double lon,
    double acc, double alt, double bearing, double speed, int64_t ts_ms, const char *err);

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));
extern void vulpi_android_register_geo_cb(void *cb) __attribute__((weak));

static VulpiGeoAndroidWatchCb g_vulpi_geo_android_cb = NULL;

static inline void vulpi_geolocation_android_set_callback(void *cb) {
	g_vulpi_geo_android_cb = (VulpiGeoAndroidWatchCb)cb;
	if (vulpi_android_register_geo_cb) {
		vulpi_android_register_geo_cb(cb);
	}
}

static inline int vulpi_geolocation_android_get_current(int high_accuracy, int timeout_ms,
    double *out_vals, int64_t *out_ts) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class || out_vals == NULL || out_ts == NULL) {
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
	jmethodID perm_mid = (*env)->GetStaticMethodID(env, cls, "checkPermission", "(I)I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		perm_mid = NULL;
	}
	if (perm_mid != NULL) {
		jint perm_rc = (*env)->CallStaticIntMethod(env, cls, perm_mid, (jint)3);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else if (perm_rc != 1) {
			if (attached) (*vm)->DetachCurrentThread(vm);
			return 2;
		}
	}
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "getCurrentLocation", "(ZI)[D");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jdoubleArray arr = (jdoubleArray)(*env)->CallStaticObjectMethod(env, cls, mid,
		    high_accuracy ? JNI_TRUE : JNI_FALSE, (jint)timeout_ms);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
		} else if (arr != NULL) {
			jsize n = (*env)->GetArrayLength(env, arr);
			if (n >= 7) {
				jdouble buf[7];
				(*env)->GetDoubleArrayRegion(env, arr, 0, 7, buf);
				for (int i = 0; i < 6; i++) {
					out_vals[i] = (double)buf[i];
				}
				*out_ts = (int64_t)buf[6];
				rc = 1;
			}
			(*env)->DeleteLocalRef(env, arr);
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return rc;
}

static inline int vulpi_geolocation_android_start_watch(const char *watch_id, int high_accuracy,
    int interval_ms, double min_distance_m) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class || watch_id == NULL) {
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
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "startLocationWatch",
	    "(Ljava/lang/String;ZID)I");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jstring jid = (*env)->NewStringUTF(env, watch_id);
		if (jid != NULL) {
			rc = (int)(*env)->CallStaticIntMethod(env, cls, mid, jid,
			    high_accuracy ? JNI_TRUE : JNI_FALSE, (jint)interval_ms,
			    (jdouble)min_distance_m);
			if ((*env)->ExceptionCheck(env)) {
				(*env)->ExceptionClear(env);
				rc = 0;
			}
			(*env)->DeleteLocalRef(env, jid);
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
	return rc;
}

static inline void vulpi_geolocation_android_stop_watch(const char *watch_id) {
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class || watch_id == NULL) {
		return;
	}
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (vm == NULL || cls == NULL) {
		return;
	}
	JNIEnv *env = NULL;
	int attached = 0;
	jint get_rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) {
			return;
		}
		attached = 1;
	} else if (get_rc != JNI_OK || env == NULL) {
		return;
	}
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "stopLocationWatch",
	    "(Ljava/lang/String;)V");
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		mid = NULL;
	}
	if (mid != NULL) {
		jstring jid = (*env)->NewStringUTF(env, watch_id);
		if (jid != NULL) {
			(*env)->CallStaticVoidMethod(env, cls, mid, jid);
			if ((*env)->ExceptionCheck(env)) {
				(*env)->ExceptionClear(env);
			}
			(*env)->DeleteLocalRef(env, jid);
		}
	}
	if (attached) {
		(*vm)->DetachCurrentThread(vm);
	}
}
#endif

#endif
