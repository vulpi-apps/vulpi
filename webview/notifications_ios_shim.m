// iOS UserNotifications shim for local notifications with foreground delegate
// and click activation. Compiled under manual retain/release (-fno-objc-arc).
#ifndef VULPI_NOTIFICATIONS_IOS_SHIM_M
#define VULPI_NOTIFICATIONS_IOS_SHIM_M

#if defined(__APPLE__) && defined(__OBJC__)
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <string.h>

typedef void (*VulpiIosNotifActivatedFn)(const char *id, const char *action, const char *token, int already_focused);
typedef void (*VulpiIosNotifClosedFn)(const char *id, unsigned int reason);
typedef void (*VulpiIosNotifStateFn)(const char *id, int state, const char *error_msg);
typedef void (*VulpiIosNotifReplyFn)(const char *id, const char *action, const char *input_value);

static VulpiIosNotifActivatedFn g_ios_notif_cb = NULL;
static VulpiIosNotifClosedFn g_ios_notif_closed_cb = NULL;
static VulpiIosNotifStateFn g_ios_notif_state_cb = NULL;
static VulpiIosNotifReplyFn g_ios_notif_reply_cb = NULL;
static char g_ios_notif_app_name[128] = "Vulpi";
static char g_ios_notif_click_actions[256] = "default";

void vulpi_notification_set_activated_cb(void *cb) {
	g_ios_notif_cb = (VulpiIosNotifActivatedFn)cb;
}

void vulpi_notification_set_closed_cb(void *cb) {
	g_ios_notif_closed_cb = (VulpiIosNotifClosedFn)cb;
}

void vulpi_notification_set_state_cb(void *cb) {
	g_ios_notif_state_cb = (VulpiIosNotifStateFn)cb;
}

void vulpi_notification_set_reply_cb(void *cb) {
	g_ios_notif_reply_cb = (VulpiIosNotifReplyFn)cb;
}

static void vulpi_ios_emit_state_async(NSString *ident, int state, NSString *errMsg) {
	if (g_ios_notif_state_cb == NULL) return;
	NSString *idCopy = [(ident ?: @"") copy];
	NSString *errCopy = [(errMsg ?: @"") copy];
	dispatch_async(dispatch_get_main_queue(), ^{
		if (g_ios_notif_state_cb != NULL) {
			g_ios_notif_state_cb([idCopy UTF8String] ?: "", state, [errCopy UTF8String] ?: "");
		}
		[idCopy release];
		[errCopy release];
	});
}

void vulpi_notification_set_focus_window(void *win) {
	(void)win;
}

void vulpi_notification_set_click_actions(const char *actions_csv) {
	const char *val = (actions_csv != NULL && actions_csv[0] != '\0') ? actions_csv : "default";
	snprintf(g_ios_notif_click_actions, sizeof(g_ios_notif_click_actions), "%s", val);
}

static int vulpi_ios_notif_action_matches(const char *filter_csv, const char *action) {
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

void vulpi_notification_set_app_name(const char *app_name) {
	const char *val = (app_name != NULL && app_name[0] != '\0') ? app_name : "Vulpi";
	snprintf(g_ios_notif_app_name, sizeof(g_ios_notif_app_name), "%s", val);
}

void vulpi_notification_get_app_name(char *buf, int cap) {
	if (buf == NULL || cap <= 0) return;
	snprintf(buf, (size_t)cap, "%s",
	    g_ios_notif_app_name[0] != '\0' ? g_ios_notif_app_name : "Vulpi");
}

@interface VulpiIosNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation VulpiIosNotificationDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
	(void)center;
	(void)notification;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	UNNotificationPresentationOptions opts = UNNotificationPresentationOptionSound;
	if (@available(iOS 14.0, *)) {
		opts |= UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList;
	} else {
		opts |= UNNotificationPresentationOptionAlert;
	}
#pragma clang diagnostic pop
	completionHandler(opts);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler {
	(void)center;
	NSString *identCopy = [(response.notification.request.identifier ?: @"") copy];
	NSString *actRaw = response.actionIdentifier ?: @"default";
	if ([response isKindOfClass:[UNTextInputNotificationResponse class]]) {
		UNTextInputNotificationResponse *textResp = (UNTextInputNotificationResponse *)response;
		NSString *replyAct = [actRaw copy];
		NSString *userText = [(textResp.userText ?: @"") copy];
		dispatch_async(dispatch_get_main_queue(), ^{
			if (g_ios_notif_reply_cb != NULL) {
				g_ios_notif_reply_cb([identCopy UTF8String] ?: "",
				    [replyAct UTF8String] ?: "reply",
				    [userText UTF8String] ?: "");
			}
			[identCopy release];
			[replyAct release];
			[userText release];
		});
		completionHandler();
		return;
	}
	if ([actRaw isEqualToString:UNNotificationDefaultActionIdentifier]) {
		actRaw = @"default";
	}
	NSString *actCopy = [actRaw copy];
	NSString *filterCopy = [[NSString stringWithUTF8String:g_ios_notif_click_actions] copy];
	dispatch_async(dispatch_get_main_queue(), ^{
		const char *actStr = [actCopy UTF8String] ?: "default";
		const char *filterStr = [filterCopy UTF8String] ?: "default";
		if (vulpi_ios_notif_action_matches(filterStr, actStr)) {
			if (g_ios_notif_cb != NULL) {
				g_ios_notif_cb([identCopy UTF8String] ?: "", actStr, "", 0);
			}
		}
		[identCopy release];
		[actCopy release];
		[filterCopy release];
	});
	completionHandler();
}
@end

static VulpiIosNotificationDelegate *g_ios_notif_delegate = nil;

@interface VulpiIosNotificationJob : NSObject
@property(atomic, assign) int submissionState;
@property(atomic, copy) NSString *errorMessage;
@end

@implementation VulpiIosNotificationJob
- (void)dealloc {
	[_errorMessage release];
	[super dealloc];
}
@end

void *vulpi_notification_show_ex(const char *id, const char *title, const char *body,
    const char *action_label) {
	@autoreleasepool {
		NSString *heading = (title != NULL) ? [NSString stringWithUTF8String:title] : nil;
		NSString *message = (body != NULL) ? [NSString stringWithUTF8String:body] : @"";
		if (heading == nil || message == nil) return NULL;
		UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
		if (center == nil) return NULL;
		if (g_ios_notif_delegate == nil) {
			g_ios_notif_delegate = [[VulpiIosNotificationDelegate alloc] init];
		}
		if (center.delegate == nil) {
			center.delegate = g_ios_notif_delegate;
		}
		VulpiIosNotificationJob *job = [[VulpiIosNotificationJob alloc] init];
		if (job == nil) return NULL;
		job.submissionState = 0;
		job.errorMessage = @"";

		UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
		content.title = heading;
		content.body = message;
		content.sound = [UNNotificationSound defaultSound];
		if (action_label != NULL && action_label[0] != '\0') {
			NSString *actTitle = [NSString stringWithUTF8String:action_label];
			if (actTitle != nil && actTitle.length > 0) {
				UNNotificationAction *act = [UNNotificationAction
				    actionWithIdentifier:actTitle
				                   title:actTitle
				                 options:UNNotificationActionOptionForeground];
				NSString *catId = [@"vulpi.action." stringByAppendingString:actTitle];
				UNNotificationCategory *cat = [UNNotificationCategory
				    categoryWithIdentifier:catId
				                   actions:@[act]
				         intentIdentifiers:@[]
				                   options:UNNotificationCategoryOptionNone];
				[center setNotificationCategories:[NSSet setWithObject:cat]];
				content.categoryIdentifier = catId;
			}
		}

		NSString *reqId = (id != NULL && id[0] != '\0')
		    ? [NSString stringWithUTF8String:id]
		    : [[NSUUID UUID] UUIDString];
		if (reqId == nil || reqId.length == 0) reqId = [[NSUUID UUID] UUIDString];
		UNNotificationRequest *request = [UNNotificationRequest
		    requestWithIdentifier:reqId content:content trigger:nil];
		[content release];
		if (request == nil) {
			[job release];
			return NULL;
		}
		NSString *reqIdCopy = [reqId copy];
		[center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
		                      completionHandler:^(BOOL granted, NSError *error) {
			if (!granted || error != nil) {
				NSString *errText = error != nil ? error.localizedDescription : @"notification authorization denied";
				job.errorMessage = errText;
				job.submissionState = -1;
				vulpi_ios_emit_state_async(reqIdCopy, -1, errText);
				[reqIdCopy release];
				return;
			}
			[center addNotificationRequest:request withCompletionHandler:^(NSError *submitError) {
				if (submitError != nil) {
					NSString *errText = submitError.localizedDescription ?: @"notification submission failed";
					job.errorMessage = errText;
					job.submissionState = -1;
					vulpi_ios_emit_state_async(reqIdCopy, -1, errText);
				} else {
					job.errorMessage = @"";
					job.submissionState = 1;
					vulpi_ios_emit_state_async(reqIdCopy, 1, @"");
				}
				[reqIdCopy release];
			}];
		}];
		return (void *)job;
	}
}

void *vulpi_notification_show_rich(const char *id, const char *title, const char *body,
    const char *subtitle, const char *action_label, const char *app_name,
    const char *sound, const char *image, const char *group, const char *channel_id,
    const char *action_type_id, int silent, int ongoing) {
	(void)app_name; (void)channel_id; (void)ongoing;
	@autoreleasepool {
		NSString *heading = (title != NULL) ? [NSString stringWithUTF8String:title] : nil;
		NSString *message = (body != NULL) ? [NSString stringWithUTF8String:body] : @"";
		if (heading == nil || message == nil) return NULL;
		UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
		if (center == nil) return NULL;
		if (g_ios_notif_delegate == nil) {
			g_ios_notif_delegate = [[VulpiIosNotificationDelegate alloc] init];
		}
		if (center.delegate == nil) {
			center.delegate = g_ios_notif_delegate;
		}
		VulpiIosNotificationJob *job = [[VulpiIosNotificationJob alloc] init];
		if (job == nil) return NULL;
		job.submissionState = 0;
		job.errorMessage = @"";
		UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
		content.title = heading;
		content.body = message;
		if (subtitle != NULL && subtitle[0] != '\0') {
			NSString *subStr = [NSString stringWithUTF8String:subtitle];
			if (subStr != nil) content.subtitle = subStr;
		}
		if (silent) {
			content.sound = nil;
		} else if (sound != NULL && sound[0] != '\0' && strcmp(sound, "default") != 0) {
			NSString *sndName = [NSString stringWithUTF8String:sound];
			if (sndName != nil) {
				content.sound = [UNNotificationSound soundNamed:sndName];
			}
		} else {
			content.sound = [UNNotificationSound defaultSound];
		}
		if (group != NULL && group[0] != '\0') {
			NSString *grp = [NSString stringWithUTF8String:group];
			if (grp != nil) content.threadIdentifier = grp;
		}
		if (image != NULL && image[0] != '\0') {
			NSString *imgPath = [NSString stringWithUTF8String:image];
			if (imgPath != nil && [[NSFileManager defaultManager] fileExistsAtPath:imgPath]) {
				NSURL *imgUrl = [NSURL fileURLWithPath:imgPath];
				NSError *attErr = nil;
				UNNotificationAttachment *att = [UNNotificationAttachment
				    attachmentWithIdentifier:@"vulpi.image" URL:imgUrl options:nil error:&attErr];
				if (att != nil) {
					content.attachments = @[att];
				}
			}
		}
		if (action_type_id != NULL && action_type_id[0] != '\0') {
			NSString *cat = [NSString stringWithUTF8String:action_type_id];
			if (cat != nil) content.categoryIdentifier = cat;
		} else if (action_label != NULL && action_label[0] != '\0') {
			NSString *actTitle = [NSString stringWithUTF8String:action_label];
			if (actTitle != nil && actTitle.length > 0) {
				UNNotificationAction *act = [UNNotificationAction
				    actionWithIdentifier:actTitle
				                   title:actTitle
				                 options:UNNotificationActionOptionForeground];
				NSString *catId = [@"vulpi.action." stringByAppendingString:actTitle];
				UNNotificationCategory *cat = [UNNotificationCategory
				    categoryWithIdentifier:catId
				                   actions:@[act]
				         intentIdentifiers:@[]
				                   options:UNNotificationCategoryOptionNone];
				[center setNotificationCategories:[NSSet setWithObject:cat]];
				content.categoryIdentifier = catId;
			}
		}
		NSString *reqId = (id != NULL && id[0] != '\0')
		    ? [NSString stringWithUTF8String:id]
		    : [[NSUUID UUID] UUIDString];
		if (reqId == nil || reqId.length == 0) reqId = [[NSUUID UUID] UUIDString];
		UNNotificationRequest *request = [UNNotificationRequest
		    requestWithIdentifier:reqId content:content trigger:nil];
		[content release];
		if (request == nil) {
			[job release];
			return NULL;
		}
		NSString *reqIdCopy = [reqId copy];
		[center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
		                      completionHandler:^(BOOL granted, NSError *error) {
			if (!granted || error != nil) {
				NSString *errText = error != nil ? error.localizedDescription : @"notification authorization denied";
				job.errorMessage = errText;
				job.submissionState = -1;
				vulpi_ios_emit_state_async(reqIdCopy, -1, errText);
				[reqIdCopy release];
				return;
			}
			[center addNotificationRequest:request withCompletionHandler:^(NSError *submitError) {
				if (submitError != nil) {
					NSString *errText = submitError.localizedDescription ?: @"notification submission failed";
					job.errorMessage = errText;
					job.submissionState = -1;
					vulpi_ios_emit_state_async(reqIdCopy, -1, errText);
				} else {
					job.errorMessage = @"";
					job.submissionState = 1;
					vulpi_ios_emit_state_async(reqIdCopy, 1, @"");
				}
				[reqIdCopy release];
			}];
		}];
		return (void *)job;
	}
}

int vulpi_notification_close_id(const char *id) {
	if (id == NULL || id[0] == '\0') return 0;
	@autoreleasepool {
		UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
		if (center == nil) return 0;
		NSString *ident = [NSString stringWithUTF8String:id];
		if (ident == nil) return 0;
		[center removeDeliveredNotificationsWithIdentifiers:@[ident]];
		[center removePendingNotificationRequestsWithIdentifiers:@[ident]];
		return 1;
	}
}

void *vulpi_notification_show_with_app(const char *id, const char *title, const char *body,
    const char *action_label, const char *app_name) {
	(void)app_name;
	return vulpi_notification_show_ex(id, title, body, action_label);
}

void *vulpi_notification_show(const char *title, const char *body) {
	return vulpi_notification_show_ex("", title, body, "");
}

int vulpi_notification_state(void *handle) {
	if (handle == NULL) return -1;
	return ((VulpiIosNotificationJob *)handle).submissionState;
}

const char *vulpi_notification_error(void *handle) {
	if (handle == NULL) return "";
	NSString *msg = ((VulpiIosNotificationJob *)handle).errorMessage;
	return msg != nil ? [msg UTF8String] : "";
}

void vulpi_notification_close(void *handle) {
	if (handle != NULL) {
		[(VulpiIosNotificationJob *)handle release];
	}
}
#endif

#endif
