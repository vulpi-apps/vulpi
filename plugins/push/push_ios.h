#ifndef VULPI_PUSH_IOS_H
#define VULPI_PUSH_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <Foundation/Foundation.h>
#import <TargetConditionals.h>
#import <UserNotifications/UserNotifications.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#include <dispatch/dispatch.h>
#include <string.h>

extern void vulpi_ios_register_push_token_cb(void *cb) __attribute__((weak));
extern void vulpi_ios_register_push_message_cb(void *cb) __attribute__((weak));
extern int vulpi_ios_get_cached_apns_token(char *out_buf, int out_cap) __attribute__((weak));

static inline void vulpi_push_ios_set_callbacks(void *token_cb, void *msg_cb) {
	if (vulpi_ios_register_push_token_cb) {
		vulpi_ios_register_push_token_cb(token_cb);
	}
	if (vulpi_ios_register_push_message_cb) {
		vulpi_ios_register_push_message_cb(msg_cb);
	}
}

static inline int vulpi_push_ios_get_permission_state(void) {
	if ([NSThread isMainThread]) {
		return 3;
	}
	__block int rc = 0;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
	[center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
		switch (settings.authorizationStatus) {
			case UNAuthorizationStatusAuthorized:
			case UNAuthorizationStatusProvisional:
				rc = 1;
				break;
			case UNAuthorizationStatusDenied:
				rc = 2;
				break;
			case UNAuthorizationStatusNotDetermined:
				rc = 3;
				break;
			default:
				rc = 0;
				break;
		}
		dispatch_semaphore_signal(sem);
	}];
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)));
	dispatch_release(sem);
	return rc;
}

static inline int vulpi_push_ios_request_permission(void) {
	if ([NSThread isMainThread]) {
		return 3;
	}
	__block int rc = 2;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
	UNAuthorizationOptions opts = UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge;
	[center requestAuthorizationWithOptions:opts completionHandler:^(BOOL granted, NSError *err) {
		(void)err;
		rc = granted ? 1 : 2;
		dispatch_semaphore_signal(sem);
	}];
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)));
	dispatch_release(sem);
	return rc;
}

static inline int vulpi_push_ios_register(char *out_token, int out_token_cap) {
	if (out_token == NULL || out_token_cap <= 0) {
		return 0;
	}
	out_token[0] = '\0';
	int perm = vulpi_push_ios_get_permission_state();
	if (perm == 2) {
		return 2;
	}
#if TARGET_OS_IPHONE
	dispatch_async(dispatch_get_main_queue(), ^{
		[[UIApplication sharedApplication] registerForRemoteNotifications];
	});
#endif
	if (vulpi_ios_get_cached_apns_token) {
		if (vulpi_ios_get_cached_apns_token(out_token, out_token_cap) == 1 && out_token[0] != '\0') {
			return 1;
		}
	}
	return 0;
}

static inline int vulpi_push_ios_unregister(void) {
#if TARGET_OS_IPHONE
	dispatch_async(dispatch_get_main_queue(), ^{
		[[UIApplication sharedApplication] unregisterForRemoteNotifications];
	});
	return 1;
#else
	return 0;
#endif
}
#else
static inline void vulpi_push_ios_set_callbacks(void *token_cb, void *msg_cb) {
	(void)token_cb;
	(void)msg_cb;
}
static inline int vulpi_push_ios_get_permission_state(void) { return 0; }
static inline int vulpi_push_ios_request_permission(void) { return 0; }
static inline int vulpi_push_ios_register(char *out_token, int out_token_cap) {
	(void)out_token;
	(void)out_token_cap;
	return 0;
}
static inline int vulpi_push_ios_unregister(void) { return 0; }
#endif

#endif
