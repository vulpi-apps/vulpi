// Android JNI shim for native file/folder (SAF) and AlertDialog dialogs.
#ifndef VULPI_DIALOGS_ANDROID_H
#define VULPI_DIALOGS_ANDROID_H

#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "webview_android_jni.h"

static inline JNIEnv *vulpi_dlg_android_env(int *attached) {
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

static inline void vulpi_dlg_android_release(int attached) {
	if (attached) {
		JavaVM *vm = (JavaVM *)vulpi_android_get_jvm();
		if (vm != NULL) (*vm)->DetachCurrentThread(vm);
	}
}

static inline int vulpi_dlg_android_clear_exc(JNIEnv *env) {
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		return 1;
	}
	return 0;
}

static inline char *vulpi_dlg_android_dup_jstr(JNIEnv *env, jstring jstr, size_t max_bytes) {
	if (env == NULL || jstr == NULL) return NULL;
	const char *utf = (*env)->GetStringUTFChars(env, jstr, NULL);
	if (utf == NULL) {
		vulpi_dlg_android_clear_exc(env);
		return NULL;
	}
	size_t n = strnlen(utf, max_bytes + 1);
	char *out = NULL;
	if (n <= max_bytes) {
		out = (char *)calloc(n + 1, 1);
		if (out != NULL) {
			for (size_t i = 0; i < n; ++i) out[i] = utf[i];
		}
	}
	(*env)->ReleaseStringUTFChars(env, jstr, utf);
	return out;
}

static inline void vulpi_dialog_free(char *text) {
	if (text != NULL) free(text);
}

static inline char *vulpi_dialog_pick_ex(int kind, const char *title, const char *default_path,
    const char *default_name, const char *filters_spec, int multiple, int confirm_overwrite,
    int *status) {
	(void)confirm_overwrite;
	if (status != NULL) *status = -1;
	int attached = 0;
	JNIEnv *env = vulpi_dlg_android_env(&attached);
	if (env == NULL) return NULL;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	char *out = NULL;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "dialogPick",
	    "(ILjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Z)[Ljava/lang/String;");
	if (vulpi_dlg_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring jtitle = (*env)->NewStringUTF(env, title != NULL ? title : "");
		jstring jpath = (*env)->NewStringUTF(env, default_path != NULL ? default_path : "");
		jstring jname = (*env)->NewStringUTF(env, default_name != NULL ? default_name : "");
		jstring jfilt = (*env)->NewStringUTF(env, filters_spec != NULL ? filters_spec : "");
		if (!vulpi_dlg_android_clear_exc(env)) {
			jobjectArray res = (jobjectArray)(*env)->CallStaticObjectMethod(env, cls, mid,
			    (jint)kind, jtitle, jpath, jname, jfilt, multiple ? JNI_TRUE : JNI_FALSE);
			if (!vulpi_dlg_android_clear_exc(env) && res != NULL) {
				jsize n = (*env)->GetArrayLength(env, res);
				if (n >= 1) {
					jstring jst = (jstring)(*env)->GetObjectArrayElement(env, res, 0);
					char *st_str = vulpi_dlg_android_dup_jstr(env, jst, 64);
					if (jst != NULL) (*env)->DeleteLocalRef(env, jst);
					if (st_str != NULL) {
						if (strcmp(st_str, "ok") == 0 && n >= 2) {
							jstring jval = (jstring)(*env)->GetObjectArrayElement(env, res, 1);
							out = vulpi_dlg_android_dup_jstr(env, jval, 262144);
							if (jval != NULL) (*env)->DeleteLocalRef(env, jval);
							if (out != NULL && out[0] != '\0') {
								if (status != NULL) *status = 1;
							} else {
								free(out);
								out = NULL;
								if (status != NULL) *status = 0;
							}
						} else if (strcmp(st_str, "cancelled") == 0) {
							if (status != NULL) *status = 0;
						}
						free(st_str);
					}
				}
				(*env)->DeleteLocalRef(env, res);
			}
		}
		vulpi_dlg_android_clear_exc(env);
		if (jfilt != NULL) (*env)->DeleteLocalRef(env, jfilt);
		if (jname != NULL) (*env)->DeleteLocalRef(env, jname);
		if (jpath != NULL) (*env)->DeleteLocalRef(env, jpath);
		if (jtitle != NULL) (*env)->DeleteLocalRef(env, jtitle);
	}
	vulpi_dlg_android_release(attached);
	return out;
}

static inline char *vulpi_dialog_pick(int kind, const char *title, int *status) {
	return vulpi_dialog_pick_ex(kind, title, "", "", "", 0, 1, status);
}

static inline int vulpi_message_dialog(int kind, int buttons, const char *title,
    const char *message, const char *ok_label, const char *cancel_label, int *out_confirmed) {
	if (out_confirmed != NULL) *out_confirmed = 0;
	int attached = 0;
	JNIEnv *env = vulpi_dlg_android_env(&attached);
	if (env == NULL) return 0;
	jclass cls = (jclass)vulpi_android_get_bridge_class();
	int ok = 0;
	jmethodID mid = (*env)->GetStaticMethodID(env, cls, "showMessageDialog",
	    "(IILjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)I");
	if (vulpi_dlg_android_clear_exc(env)) mid = NULL;
	if (mid != NULL) {
		jstring jtitle = (*env)->NewStringUTF(env, title != NULL ? title : "");
		jstring jmsg = (*env)->NewStringUTF(env, message != NULL ? message : "");
		jstring jok = (*env)->NewStringUTF(env, ok_label != NULL ? ok_label : "");
		jstring jcancel = (*env)->NewStringUTF(env, cancel_label != NULL ? cancel_label : "");
		if (!vulpi_dlg_android_clear_exc(env)) {
			jint rc = (*env)->CallStaticIntMethod(env, cls, mid, (jint)kind, (jint)buttons,
			    jtitle, jmsg, jok, jcancel);
			if (!vulpi_dlg_android_clear_exc(env) && rc >= 0) {
				if (out_confirmed != NULL) *out_confirmed = (rc == 1) ? 1 : 0;
				ok = 1;
			}
		}
		vulpi_dlg_android_clear_exc(env);
		if (jcancel != NULL) (*env)->DeleteLocalRef(env, jcancel);
		if (jok != NULL) (*env)->DeleteLocalRef(env, jok);
		if (jmsg != NULL) (*env)->DeleteLocalRef(env, jmsg);
		if (jtitle != NULL) (*env)->DeleteLocalRef(env, jtitle);
	}
	vulpi_dlg_android_release(attached);
	return ok;
}
#endif

#endif
