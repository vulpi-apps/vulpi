// Android JNI shim for local NotificationManager + NotificationChannel notifications.
#ifndef VULPI_NOTIFICATIONS_ANDROID_H
#define VULPI_NOTIFICATIONS_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "webview_android_jni.h"

typedef void (*VulpiAndroidNotifActivatedFn)(const char *id, const char *action, const char *token, int already_focused);
typedef void (*VulpiAndroidNotifClosedFn)(const char *id, unsigned int reason);
typedef void (*VulpiAndroidNotifStateFn)(const char *id, int state, const char *error_msg);
typedef void (*VulpiAndroidNotifReplyFn)(const char *id, const char *action, const char *input_value);

typedef struct VulpiAndroidNotifJob {
	int state; // 0=pending, 1=submitted, -1=failed
	char error_msg[256];
} VulpiAndroidNotifJob;

static VulpiAndroidNotifActivatedFn g_android_notif_cb = NULL;
static VulpiAndroidNotifClosedFn g_android_notif_closed_cb = NULL;
static VulpiAndroidNotifStateFn g_android_notif_state_cb = NULL;
static VulpiAndroidNotifReplyFn g_android_notif_reply_cb = NULL;
static char g_android_notif_app_name[128] = "Vulpi";
static char g_android_notif_click_actions[256] = "default";

static inline int vulpi_android_notif_action_matches(const char *filter_csv, const char *action) {
	const char *act = (action != NULL && action[0] != '\0') ? action : "default";
	const char *csv = (filter_csv != NULL && filter_csv[0] != '\0') ? filter_csv : "default";
	if (strcmp(csv, "*") == 0) return 1;
	size_t act_len = strnlen(act, 256);
	const char *p = csv;
	while (*p) {
		const char *comma = strchr(p, ',');
		size_t len = comma ? (size_t)(comma - p) : strnlen(p, 256);
		if (len == 1 && p[0] == '*') return 1;
		if (len > 0 && act_len == len && strncmp(p, act, len) == 0) return 1;
		if (!comma) break;
		p = comma + 1;
	}
	return 0;
}

static inline void vulpi_android_notif_dispatch_activated(const char *id, const char *action) {
	if (g_android_notif_cb == NULL) return;
	const char *act = (action != NULL && action[0] != '\0') ? action : "default";
	if (vulpi_android_notif_action_matches(g_android_notif_click_actions, act)) {
		g_android_notif_cb(id != NULL ? id : "", act, "", 0);
	}
}

static inline JNIEnv *vulpi_notif_android_env(int *attached) {
	*attached = 0;
	JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
	if (vm == NULL || vulpi_android_get_bridge_class() == NULL) return NULL;
	JNIEnv *env = NULL;
	jint rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (rc == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK || env == NULL) return NULL;
		*attached = 1;
	} else if (rc != JNI_OK || env == NULL) {
		return NULL;
	}
	return env;
}

static inline void vulpi_notif_android_release(int attached) {
	if (attached) {
		JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
		if (vm != NULL) (*vm)->DetachCurrentThread(vm);
	}
}

static inline int vulpi_notif_android_clear_exc(JNIEnv *env) {
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	return 0;
}

static inline void vulpi_notification_set_activated_cb(void *cb) {
	g_android_notif_cb = (VulpiAndroidNotifActivatedFn)cb;
	vulpi_android_register_notification_cb((void *)vulpi_android_notif_dispatch_activated);
}

static inline void vulpi_notification_set_closed_cb(void *cb) {
	g_android_notif_closed_cb = (VulpiAndroidNotifClosedFn)cb;
}

static inline void vulpi_notification_set_state_cb(void *cb) {
	g_android_notif_state_cb = (VulpiAndroidNotifStateFn)cb;
}

static inline void vulpi_notification_set_reply_cb(void *cb) {
	g_android_notif_reply_cb = (VulpiAndroidNotifReplyFn)cb;
}

static inline void vulpi_notification_set_focus_window(void *win) {
	(void)win;
}

static inline void vulpi_notification_set_click_actions(const char *actions_csv) {
	const char *val = (actions_csv != NULL && actions_csv[0] != '\0') ? actions_csv : "default";
	snprintf(g_android_notif_click_actions, sizeof(g_android_notif_click_actions), "%s", val);
}

static inline void vulpi_notification_set_app_name(const char *app_name) {
	const char *val = (app_name != NULL && app_name[0] != '\0') ? app_name : "Vulpi";
	snprintf(g_android_notif_app_name, sizeof(g_android_notif_app_name), "%s", val);
}

static inline void vulpi_notification_get_app_name(char *buf, int cap) {
	if (buf == NULL || cap <= 0) return;
	snprintf(buf, (size_t)cap, "%s",
	    g_android_notif_app_name[0] != '\0' ? g_android_notif_app_name : "Vulpi");
}

static inline void *vulpi_notification_show_with_app(const char *id, const char *title,
    const char *body, const char *action_label, const char *app_name) {
	VulpiAndroidNotifJob *job = (VulpiAndroidNotifJob *)calloc(1, sizeof(VulpiAndroidNotifJob));
	if (job == NULL) return NULL;
	job->state = -1;
	int attached = 0;
	JNIEnv *env = vulpi_notif_android_env(&attached);
	if (env == NULL) {
		snprintf(job->error_msg, sizeof(job->error_msg), "%s", "Android bridge unavailable");
		return (void *)job;
	}
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "showLocalNotification",
	    "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
	if (vulpi_notif_android_clear_exc(env)) mid = NULL;
	if (mid == NULL) {
		snprintf(job->error_msg, sizeof(job->error_msg), "%s", "Android local notification bridge missing");
		vulpi_notif_android_release(attached);
		return (void *)job;
	}
	const char *eff_app = (app_name != NULL && app_name[0] != '\0') ? app_name : g_android_notif_app_name;
	jstring jid = (*env)->NewStringUTF(env, id != NULL ? id : "");
	jstring jtitle = (*env)->NewStringUTF(env, title != NULL ? title : "");
	jstring jbody = (*env)->NewStringUTF(env, body != NULL ? body : "");
	jstring jact = (*env)->NewStringUTF(env, action_label != NULL ? action_label : "");
	jstring japp = (*env)->NewStringUTF(env, eff_app != NULL ? eff_app : "Vulpi");
	if (!vulpi_notif_android_clear_exc(env)) {
		jstring jres = (jstring)(*env)->CallStaticObjectMethod(env, cls, mid,
		    jid, jtitle, jbody, jact, japp);
		if (!vulpi_notif_android_clear_exc(env) && jres != NULL) {
			const char *utf = (*env)->GetStringUTFChars(env, jres, NULL);
			if (utf != NULL) {
				if (strcmp(utf, "ok") == 0) {
					job->state = 1;
					job->error_msg[0] = '\0';
				} else {
					job->state = -1;
					snprintf(job->error_msg, sizeof(job->error_msg), "%s", utf);
				}
				(*env)->ReleaseStringUTFChars(env, jres, utf);
			}
			(*env)->DeleteLocalRef(env, jres);
		} else {
			snprintf(job->error_msg, sizeof(job->error_msg), "%s", "Android notification submission failed");
		}
	}
	vulpi_notif_android_clear_exc(env);
	if (japp != NULL) (*env)->DeleteLocalRef(env, japp);
	if (jact != NULL) (*env)->DeleteLocalRef(env, jact);
	if (jbody != NULL) (*env)->DeleteLocalRef(env, jbody);
	if (jtitle != NULL) (*env)->DeleteLocalRef(env, jtitle);
	if (jid != NULL) (*env)->DeleteLocalRef(env, jid);
	vulpi_notif_android_release(attached);
	if (g_android_notif_state_cb != NULL) {
		g_android_notif_state_cb(id != NULL ? id : "", job->state, job->error_msg);
	}
	return (void *)job;
}

static inline void *vulpi_notification_show_rich(const char *id, const char *title,
    const char *body, const char *subtitle, const char *action_label, const char *app_name,
    const char *sound, const char *image, const char *group, const char *channel_id,
    const char *action_type_id, int silent, int ongoing) {
	(void)subtitle;
	VulpiAndroidNotifJob *job = (VulpiAndroidNotifJob *)calloc(1, sizeof(VulpiAndroidNotifJob));
	if (job == NULL) return NULL;
	job->state = -1;
	int attached = 0;
	JNIEnv *env = vulpi_notif_android_env(&attached);
	if (env == NULL) {
		snprintf(job->error_msg, sizeof(job->error_msg), "%s", "Android bridge unavailable");
		return (void *)job;
	}
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "showRichNotification",
	    "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;ZZ)Ljava/lang/String;");
	if (vulpi_notif_android_clear_exc(env)) mid = NULL;
	if (mid == NULL) {
		vulpi_notif_android_release(attached);
		free(job);
		return vulpi_notification_show_with_app(id, title, body, action_label, app_name);
	}
	const char *eff_app = (app_name != NULL && app_name[0] != '\0') ? app_name : g_android_notif_app_name;
	jstring jid = (*env)->NewStringUTF(env, id != NULL ? id : "");
	jstring jtitle = (*env)->NewStringUTF(env, title != NULL ? title : "");
	jstring jbody = (*env)->NewStringUTF(env, body != NULL ? body : "");
	jstring jact = (*env)->NewStringUTF(env, action_label != NULL ? action_label : "");
	jstring japp = (*env)->NewStringUTF(env, eff_app != NULL ? eff_app : "Vulpi");
	jstring jsound = (*env)->NewStringUTF(env, sound != NULL ? sound : "");
	jstring jimage = (*env)->NewStringUTF(env, image != NULL ? image : "");
	jstring jgroup = (*env)->NewStringUTF(env, group != NULL ? group : "");
	jstring jchan = (*env)->NewStringUTF(env, channel_id != NULL ? channel_id : "");
	jstring jact_type = (*env)->NewStringUTF(env, action_type_id != NULL ? action_type_id : "");
	if (!vulpi_notif_android_clear_exc(env)) {
		jstring jres = (jstring)(*env)->CallStaticObjectMethod(env, cls, mid,
		    jid, jtitle, jbody, jact, japp, jsound, jimage, jgroup, jchan, jact_type,
		    silent ? JNI_TRUE : JNI_FALSE, ongoing ? JNI_TRUE : JNI_FALSE);
		if (!vulpi_notif_android_clear_exc(env) && jres != NULL) {
			const char *utf = (*env)->GetStringUTFChars(env, jres, NULL);
			if (utf != NULL) {
				if (strcmp(utf, "ok") == 0) {
					job->state = 1;
					job->error_msg[0] = '\0';
				} else {
					job->state = -1;
					snprintf(job->error_msg, sizeof(job->error_msg), "%s", utf);
				}
				(*env)->ReleaseStringUTFChars(env, jres, utf);
			}
			(*env)->DeleteLocalRef(env, jres);
		}
	}
	vulpi_notif_android_clear_exc(env);
	if (jact_type) (*env)->DeleteLocalRef(env, jact_type);
	if (jchan) (*env)->DeleteLocalRef(env, jchan);
	if (jgroup) (*env)->DeleteLocalRef(env, jgroup);
	if (jimage) (*env)->DeleteLocalRef(env, jimage);
	if (jsound) (*env)->DeleteLocalRef(env, jsound);
	if (japp) (*env)->DeleteLocalRef(env, japp);
	if (jact) (*env)->DeleteLocalRef(env, jact);
	if (jbody) (*env)->DeleteLocalRef(env, jbody);
	if (jtitle) (*env)->DeleteLocalRef(env, jtitle);
	if (jid) (*env)->DeleteLocalRef(env, jid);
	vulpi_notif_android_release(attached);
	if (g_android_notif_state_cb != NULL) {
		g_android_notif_state_cb(id != NULL ? id : "", job->state, job->error_msg);
	}
	return (void *)job;
}

static inline int vulpi_notification_close_id(const char *id) {
	if (id == NULL || id[0] == '\0') return 0;
	int attached = 0;
	JNIEnv *env = vulpi_notif_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "cancelNotification", "(Ljava/lang/String;)Z");
	if (vulpi_notif_android_clear_exc(env)) mid = NULL;
	int ok = 0;
	if (mid != NULL) {
		jstring jid = (*env)->NewStringUTF(env, id);
		ok = (*env)->CallStaticBooleanMethod(env, cls, mid, jid) ? 1 : 0;
		vulpi_notif_android_clear_exc(env);
		if (jid) (*env)->DeleteLocalRef(env, jid);
	}
	vulpi_notif_android_release(attached);
	return ok;
}

static inline void *vulpi_notification_show_ex(const char *id, const char *title,
    const char *body, const char *action_label) {
	return vulpi_notification_show_with_app(id, title, body, action_label, "");
}

static inline void *vulpi_notification_show(const char *title, const char *body) {
	return vulpi_notification_show_with_app("", title, body, "", "");
}

static inline int vulpi_notification_state(void *handle) {
	if (handle == NULL) return -1;
	return ((VulpiAndroidNotifJob *)handle)->state;
}

static inline const char *vulpi_notification_error(void *handle) {
	if (handle == NULL) return "";
	return ((VulpiAndroidNotifJob *)handle)->error_msg;
}

static inline void vulpi_notification_close(void *handle) {
	if (handle != NULL) free(handle);
}
#endif

#endif
