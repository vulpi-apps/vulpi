#ifndef VULPI_NOTIFICATION_ANDROID_H
#define VULPI_NOTIFICATION_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>

extern void *vulpi_android_get_jvm(void) __attribute__((weak));
extern void *vulpi_android_get_bridge_class(void) __attribute__((weak));

static inline JNIEnv *vulpi_notif_plug_android_env(int *attached) {
	*attached = 0;
	if (!vulpi_android_get_jvm || !vulpi_android_get_bridge_class) return NULL;
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	if (!vm || !cls) return NULL;
	JNIEnv *env = NULL;
	jint rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || !env) return NULL;
		*attached = 1;
	} else if (rc != JNI_OK || !env) {
		return NULL;
	}
	return env;
}

static inline void vulpi_notif_plug_android_detach(int attached) {
	if (attached && vulpi_android_get_jvm) {
		JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
		if (vm) (*vm)->DetachCurrentThread(vm);
	}
}

static inline int vulpi_notif_android_schedule(const char *id, const char *title, const char *body,
    const char *channel_id, const char *sound, const char *image, const char *group,
    const char *action_type_id, int silent, int ongoing, int64_t trigger_at_ms,
    int64_t interval_ms, int repeats, int allow_while_idle) {
	int attached = 0;
	JNIEnv *env = vulpi_notif_plug_android_env(&attached);
	if (!env) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "scheduleNotification",
	    "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;ZZJJZZ)Z");
	if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); mid = NULL; }
	int ok = 0;
	if (mid) {
		jstring jid = (*env)->NewStringUTF(env, id ? id : "");
		jstring jt = (*env)->NewStringUTF(env, title ? title : "");
		jstring jb = (*env)->NewStringUTF(env, body ? body : "");
		jstring jc = (*env)->NewStringUTF(env, channel_id ? channel_id : "");
		jstring js = (*env)->NewStringUTF(env, sound ? sound : "");
		jstring ji = (*env)->NewStringUTF(env, image ? image : "");
		jstring jg = (*env)->NewStringUTF(env, group ? group : "");
		jstring ja = (*env)->NewStringUTF(env, action_type_id ? action_type_id : "");
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jid, jt, jb, jc, js, ji, jg, ja,
		    silent ? JNI_TRUE : JNI_FALSE, ongoing ? JNI_TRUE : JNI_FALSE,
		    (jlong)trigger_at_ms, (jlong)interval_ms,
		    repeats ? JNI_TRUE : JNI_FALSE, allow_while_idle ? JNI_TRUE : JNI_FALSE) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); ok = 0; }
		if (ja) (*env)->DeleteLocalRef(env, ja);
		if (jg) (*env)->DeleteLocalRef(env, jg);
		if (ji) (*env)->DeleteLocalRef(env, ji);
		if (js) (*env)->DeleteLocalRef(env, js);
		if (jc) (*env)->DeleteLocalRef(env, jc);
		if (jb) (*env)->DeleteLocalRef(env, jb);
		if (jt) (*env)->DeleteLocalRef(env, jt);
		if (jid) (*env)->DeleteLocalRef(env, jid);
	}
	vulpi_notif_plug_android_detach(attached);
	return ok;
}

static inline int vulpi_notif_android_cancel_pending(const char *id) {
	int attached = 0;
	JNIEnv *env = vulpi_notif_plug_android_env(&attached);
	if (!env) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "cancelScheduledNotification", "(Ljava/lang/String;)Z");
	if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); mid = NULL; }
	int ok = 0;
	if (mid) {
		jstring jid = (*env)->NewStringUTF(env, id ? id : "");
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jid) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); ok = 0; }
		if (jid) (*env)->DeleteLocalRef(env, jid);
	}
	vulpi_notif_plug_android_detach(attached);
	return ok;
}

static inline int vulpi_notif_android_remove_delivered(const char *id) {
	int attached = 0;
	JNIEnv *env = vulpi_notif_plug_android_env(&attached);
	if (!env) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "cancelNotification", "(Ljava/lang/String;)Z");
	if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); mid = NULL; }
	int ok = 0;
	if (mid) {
		jstring jid = (*env)->NewStringUTF(env, id ? id : "");
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jid) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); ok = 0; }
		if (jid) (*env)->DeleteLocalRef(env, jid);
	}
	vulpi_notif_plug_android_detach(attached);
	return ok;
}

static inline int vulpi_notif_android_create_channel(const char *id, const char *name,
    const char *desc, const char *importance, const char *sound, int vibration, int lights) {
	int attached = 0;
	JNIEnv *env = vulpi_notif_plug_android_env(&attached);
	if (!env) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "createNotificationChannel",
	    "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;ZZ)Z");
	if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); mid = NULL; }
	int ok = 0;
	if (mid) {
		jstring jid = (*env)->NewStringUTF(env, id ? id : "");
		jstring jn = (*env)->NewStringUTF(env, name ? name : "");
		jstring jd = (*env)->NewStringUTF(env, desc ? desc : "");
		jstring ji = (*env)->NewStringUTF(env, importance ? importance : "default");
		jstring js = (*env)->NewStringUTF(env, sound ? sound : "");
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jid, jn, jd, ji, js,
		    vibration ? JNI_TRUE : JNI_FALSE, lights ? JNI_TRUE : JNI_FALSE) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); ok = 0; }
		if (js) (*env)->DeleteLocalRef(env, js);
		if (ji) (*env)->DeleteLocalRef(env, ji);
		if (jd) (*env)->DeleteLocalRef(env, jd);
		if (jn) (*env)->DeleteLocalRef(env, jn);
		if (jid) (*env)->DeleteLocalRef(env, jid);
	}
	vulpi_notif_plug_android_detach(attached);
	return ok;
}

static inline int vulpi_notif_android_remove_channel(const char *id) {
	int attached = 0;
	JNIEnv *env = vulpi_notif_plug_android_env(&attached);
	if (!env) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "deleteNotificationChannel", "(Ljava/lang/String;)Z");
	if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); mid = NULL; }
	int ok = 0;
	if (mid) {
		jstring jid = (*env)->NewStringUTF(env, id ? id : "");
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jid) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); ok = 0; }
		if (jid) (*env)->DeleteLocalRef(env, jid);
	}
	vulpi_notif_plug_android_detach(attached);
	return ok;
}

static inline int vulpi_notif_android_register_action_types(const char *types_json) {
	int attached = 0;
	JNIEnv *env = vulpi_notif_plug_android_env(&attached);
	if (!env) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "registerNotificationActionTypes", "(Ljava/lang/String;)Z");
	if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); mid = NULL; }
	int ok = 0;
	if (mid) {
		jstring jjson = (*env)->NewStringUTF(env, types_json ? types_json : "[]");
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jjson) ? 1 : 0;
		if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); ok = 0; }
		if (jjson) (*env)->DeleteLocalRef(env, jjson);
	}
	vulpi_notif_plug_android_detach(attached);
	return ok;
}
#endif

#endif
