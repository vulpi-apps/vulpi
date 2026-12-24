// Darwin UserNotifications shim with foreground delegate and click activation (Objective-C).
#import <Cocoa/Cocoa.h>
#import <UserNotifications/UserNotifications.h>

typedef void (*VulpiDarwinNotifActivatedFn)(const char *id, const char *action, const char *token, int already_focused);
typedef void (*VulpiDarwinNotifClosedFn)(const char *id, unsigned int reason);
typedef void (*VulpiDarwinNotifStateFn)(const char *id, int state, const char *error_msg);
typedef void (*VulpiDarwinNotifReplyFn)(const char *id, const char *action, const char *input_value);

static VulpiDarwinNotifActivatedFn g_darwin_notif_cb = NULL;
static VulpiDarwinNotifClosedFn g_darwin_notif_closed_cb = NULL;
static VulpiDarwinNotifStateFn g_darwin_notif_state_cb = NULL;
static VulpiDarwinNotifReplyFn g_darwin_notif_reply_cb = NULL;
static void *g_darwin_notif_focus_window = NULL;
static char g_darwin_notif_app_name[128] = "Vulpi";
static char g_darwin_notif_click_actions[256] = "default";

void vulpi_notification_set_activated_cb(void *cb) {
	g_darwin_notif_cb = (VulpiDarwinNotifActivatedFn)cb;
}

void vulpi_notification_set_closed_cb(void *cb) {
	g_darwin_notif_closed_cb = (VulpiDarwinNotifClosedFn)cb;
}

void vulpi_notification_set_state_cb(void *cb) {
	g_darwin_notif_state_cb = (VulpiDarwinNotifStateFn)cb;
}

void vulpi_notification_set_reply_cb(void *cb) {
	g_darwin_notif_reply_cb = (VulpiDarwinNotifReplyFn)cb;
}

static void vulpi_darwin_emit_state_async(NSString *ident, int state, NSString *errMsg) {
	if (g_darwin_notif_state_cb == NULL) return;
	NSString *idCopy = [(ident ?: @"") copy];
	NSString *errCopy = [(errMsg ?: @"") copy];
	dispatch_async(dispatch_get_main_queue(), ^{
		if (g_darwin_notif_state_cb != NULL) {
			g_darwin_notif_state_cb([idCopy UTF8String] ?: "", state, [errCopy UTF8String] ?: "");
		}
		[idCopy release];
		[errCopy release];
	});
}

void vulpi_notification_set_focus_window(void *win) {
	g_darwin_notif_focus_window = win;
}

void vulpi_notification_set_click_actions(const char *actions_csv) {
	const char *val = (actions_csv != NULL && actions_csv[0] != '\0') ? actions_csv : "default";
	snprintf(g_darwin_notif_click_actions, sizeof(g_darwin_notif_click_actions), "%s", val);
}

static int vulpi_darwin_action_matches(const char *filter_csv, const char *action) {
	const char *act = (action != NULL && action[0] != '\0') ? action : "default";
	const char *csv = (filter_csv != NULL && filter_csv[0] != '\0') ? filter_csv : "default";
	if (strcmp(csv, "*") == 0) return 1;
	const char *p = csv;
	while (*p) {
		const char *comma = strchr(p, ',');
		size_t len = comma ? (size_t)(comma - p) : strlen(p); // DevSkim: ignore DS140021 (NUL-terminated CSV filter)
		if (len == 1 && p[0] == '*') return 1;
		if (len > 0 && strlen(act) == len && strncmp(p, act, len) == 0) { // DevSkim: ignore DS140021 (NUL-terminated action id)
			return 1;
		}
		if (!comma) break;
		p = comma + 1;
	}
	return 0;
}

void vulpi_notification_set_app_name(const char *app_name) {
	const char *val = (app_name != NULL && app_name[0] != '\0') ? app_name : "Vulpi";
	snprintf(g_darwin_notif_app_name, sizeof(g_darwin_notif_app_name), "%s", val);
}

void vulpi_notification_get_app_name(char *buf, int cap) {
	if (buf == NULL || cap <= 0) return;
	snprintf(buf, (size_t)cap, "%s",
	    g_darwin_notif_app_name[0] != '\0' ? g_darwin_notif_app_name : "Vulpi");
}

@interface VulpiNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation VulpiNotificationDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
	(void)center;
	(void)notification;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	UNNotificationPresentationOptions opts = UNNotificationPresentationOptionSound;
	if (@available(macOS 11.0, *)) {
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
	if ([actRaw isEqualToString:UNNotificationDismissActionIdentifier]) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (g_darwin_notif_closed_cb != NULL) {
				// Reason 2 matches D-Bus NotificationClosed "dismissed by user".
				g_darwin_notif_closed_cb([identCopy UTF8String] ?: "", 2u);
			}
			[identCopy release];
		});
		completionHandler();
		return;
	}
	if ([response isKindOfClass:[UNTextInputNotificationResponse class]]) {
		UNTextInputNotificationResponse *textResp = (UNTextInputNotificationResponse *)response;
		NSString *replyAct = [actRaw copy];
		NSString *userText = [(textResp.userText ?: @"") copy];
		dispatch_async(dispatch_get_main_queue(), ^{
			if (g_darwin_notif_reply_cb != NULL) {
				g_darwin_notif_reply_cb([identCopy UTF8String] ?: "",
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
	NSString *filterCopy = [[NSString stringWithUTF8String:g_darwin_notif_click_actions] copy];
	dispatch_async(dispatch_get_main_queue(), ^{
		const char *actStr = [actCopy UTF8String] ?: "default";
		const char *filterStr = [filterCopy UTF8String] ?: "default";
		if (vulpi_darwin_action_matches(filterStr, actStr)) {
			NSApplication *app = [NSApplication sharedApplication];
			[app activateIgnoringOtherApps:YES];
			NSWindow *win = (g_darwin_notif_focus_window != NULL)
			    ? (NSWindow *)g_darwin_notif_focus_window
			    : [app mainWindow];
			if (win == nil && app.windows.count > 0) {
				win = app.windows[0];
			}
			int focused = 0;
			if (win != nil) {
				[win makeKeyAndOrderFront:nil];
				focused = 1;
			}
			if (g_darwin_notif_cb != NULL) {
				g_darwin_notif_cb([identCopy UTF8String] ?: "", actStr, "", focused);
			}
		}
		[identCopy release];
		[actCopy release];
		[filterCopy release];
	});
	completionHandler();
}
@end

static VulpiNotificationDelegate *g_darwin_notif_delegate = nil;

// Copied completion blocks retain the ticket until asynchronous
// authorization/submission completes, even if the V owner closes it.
@interface VulpiNotificationJob : NSObject
@property(atomic, assign) int submissionState;
@property(atomic, copy) NSString *errorMessage;
@end

@implementation VulpiNotificationJob
- (void)dealloc {
	[_errorMessage release];
	[super dealloc];
}
@end

void *vulpi_notification_show_ex(const char *id, const char *title, const char *body, const char *action_label) {
	if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
	@autoreleasepool {
		NSString *heading = [NSString stringWithUTF8String:title];
		NSString *message = [NSString stringWithUTF8String:body];
		if (!heading || !message) return NULL;
		NSString *reqId = (id != NULL && id[0] != '\0')
		    ? [NSString stringWithUTF8String:id]
		    : [[NSUUID UUID] UUIDString];
		if (reqId == nil || reqId.length == 0) reqId = [[NSUUID UUID] UUIDString];
		NSBundle *bundle = [NSBundle mainBundle];
		// UNUserNotificationCenter requires a bundled .app with CFBundleIdentifier.
		// Report an explicit failure status and emit one failure state event for
		// unbundled binaries rather than silently dropping click/close callbacks (#234).
		if (!bundle.bundleIdentifier ||
		    ![bundle.bundlePath.pathExtension isEqualToString:@"app"]) {
			VulpiNotificationJob *unbundledJob = [[VulpiNotificationJob alloc] init];
			if (!unbundledJob) return NULL;
			NSString *errText = @"notifications require a bundled .app with CFBundleIdentifier on macOS";
			unbundledJob.submissionState = -1;
			unbundledJob.errorMessage = errText;
			vulpi_darwin_emit_state_async(reqId, -1, errText);
			return (void *)unbundledJob;
		}
		UNUserNotificationCenter *center = nil;
		@try {
			center = [UNUserNotificationCenter currentNotificationCenter];
		} @catch (NSException *exception) {
			(void)exception;
			return NULL;
		}
		if (!center) return NULL;
		if (g_darwin_notif_delegate == nil) {
			g_darwin_notif_delegate = [[VulpiNotificationDelegate alloc] init];
		}
		if (center.delegate == nil) {
			center.delegate = g_darwin_notif_delegate;
		}
		VulpiNotificationJob *job = [[VulpiNotificationJob alloc] init];
		if (!job) return NULL;
		job.submissionState = 0;
		job.errorMessage = @"";
		UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
		content.title = heading;
		content.body = message;
		// Register category with UNNotificationCategoryOptionCustomDismissAction so
		// macOS delivers UNNotificationDismissActionIdentifier to onNotificationClosed (#234).
		NSString *catId = @"vulpi.notification.default";
		NSMutableArray<UNNotificationAction *> *catActions = [NSMutableArray array];
		if (action_label != NULL && action_label[0] != '\0') {
			NSString *actTitle = [NSString stringWithUTF8String:action_label];
			if (actTitle != nil && actTitle.length > 0) {
				UNNotificationAction *act = [UNNotificationAction
				    actionWithIdentifier:actTitle
				                   title:actTitle
				                 options:UNNotificationActionOptionForeground];
				if (act != nil) {
					[catActions addObject:act];
					catId = [@"vulpi.notification.action." stringByAppendingString:actTitle];
				}
			}
		}
		UNNotificationCategory *cat = [UNNotificationCategory
		    categoryWithIdentifier:catId
		                   actions:catActions
		         intentIdentifiers:@[]
		                   options:UNNotificationCategoryOptionCustomDismissAction];
		if (cat != nil) {
			[center setNotificationCategories:[NSSet setWithObject:cat]];
			content.categoryIdentifier = catId;
		}
		UNNotificationRequest *request = [UNNotificationRequest
		    requestWithIdentifier:reqId content:content trigger:nil];
		[content release];
		if (!request) { [job release]; return NULL; }
		NSString *reqIdCopy = [reqId copy];
		[center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
		    completionHandler:^(BOOL granted, NSError *error) {
			if (!granted || error) {
				NSString *errText = error ? error.localizedDescription : @"notification authorization denied";
				job.errorMessage = errText;
				job.submissionState = -1;
				vulpi_darwin_emit_state_async(reqIdCopy, -1, errText);
				[reqIdCopy release];
				return;
			}
			[center addNotificationRequest:request withCompletionHandler:^(NSError *submitError) {
				if (submitError) {
					NSString *errText = submitError.localizedDescription ?: @"notification submission failed";
					job.errorMessage = errText;
					job.submissionState = -1;
					vulpi_darwin_emit_state_async(reqIdCopy, -1, errText);
				} else {
					job.errorMessage = @"";
					job.submissionState = 1;
					vulpi_darwin_emit_state_async(reqIdCopy, 1, @"");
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
	if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
	@autoreleasepool {
		NSString *heading = [NSString stringWithUTF8String:title];
		NSString *message = [NSString stringWithUTF8String:body];
		if (!heading || !message) return NULL;
		NSString *reqId = (id != NULL && id[0] != '\0')
		    ? [NSString stringWithUTF8String:id]
		    : [[NSUUID UUID] UUIDString];
		if (reqId == nil || reqId.length == 0) reqId = [[NSUUID UUID] UUIDString];
		NSBundle *bundle = [NSBundle mainBundle];
		if (!bundle.bundleIdentifier ||
		    ![bundle.bundlePath.pathExtension isEqualToString:@"app"]) {
			VulpiNotificationJob *unbundledJob = [[VulpiNotificationJob alloc] init];
			if (!unbundledJob) return NULL;
			NSString *errText = @"notifications require a bundled .app with CFBundleIdentifier on macOS";
			unbundledJob.submissionState = -1;
			unbundledJob.errorMessage = errText;
			vulpi_darwin_emit_state_async(reqId, -1, errText);
			return (void *)unbundledJob;
		}
		UNUserNotificationCenter *center = nil;
		@try {
			center = [UNUserNotificationCenter currentNotificationCenter];
		} @catch (NSException *exception) {
			(void)exception;
			return NULL;
		}
		if (!center) return NULL;
		if (g_darwin_notif_delegate == nil) {
			g_darwin_notif_delegate = [[VulpiNotificationDelegate alloc] init];
		}
		if (center.delegate == nil) {
			center.delegate = g_darwin_notif_delegate;
		}
		VulpiNotificationJob *job = [[VulpiNotificationJob alloc] init];
		if (!job) return NULL;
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
		} else {
			NSString *catId = @"vulpi.notification.default";
			NSMutableArray<UNNotificationAction *> *catActions = [NSMutableArray array];
			if (action_label != NULL && action_label[0] != '\0') {
				NSString *actTitle = [NSString stringWithUTF8String:action_label];
				if (actTitle != nil && actTitle.length > 0) {
					UNNotificationAction *act = [UNNotificationAction
					    actionWithIdentifier:actTitle
					                   title:actTitle
					                 options:UNNotificationActionOptionForeground];
					if (act != nil) {
						[catActions addObject:act];
						catId = [@"vulpi.notification.action." stringByAppendingString:actTitle];
					}
				}
			}
			UNNotificationCategory *cat = [UNNotificationCategory
			    categoryWithIdentifier:catId
			                   actions:catActions
			         intentIdentifiers:@[]
			                   options:UNNotificationCategoryOptionCustomDismissAction];
			if (cat != nil) {
				[center setNotificationCategories:[NSSet setWithObject:cat]];
				content.categoryIdentifier = catId;
			}
		}
		UNNotificationRequest *request = [UNNotificationRequest
		    requestWithIdentifier:reqId content:content trigger:nil];
		[content release];
		if (!request) { [job release]; return NULL; }
		NSString *reqIdCopy = [reqId copy];
		[center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
		    completionHandler:^(BOOL granted, NSError *error) {
			if (!granted || error) {
				NSString *errText = error ? error.localizedDescription : @"notification authorization denied";
				job.errorMessage = errText;
				job.submissionState = -1;
				vulpi_darwin_emit_state_async(reqIdCopy, -1, errText);
				[reqIdCopy release];
				return;
			}
			[center addNotificationRequest:request withCompletionHandler:^(NSError *submitError) {
				if (submitError) {
					NSString *errText = submitError.localizedDescription ?: @"notification submission failed";
					job.errorMessage = errText;
					job.submissionState = -1;
					vulpi_darwin_emit_state_async(reqIdCopy, -1, errText);
				} else {
					job.errorMessage = @"";
					job.submissionState = 1;
					vulpi_darwin_emit_state_async(reqIdCopy, 1, @"");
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
		NSBundle *bundle = [NSBundle mainBundle];
		if (!bundle.bundleIdentifier ||
		    ![bundle.bundlePath.pathExtension isEqualToString:@"app"]) {
			return 0;
		}
		UNUserNotificationCenter *center = nil;
		@try {
			center = [UNUserNotificationCenter currentNotificationCenter];
		} @catch (NSException *exception) {
			(void)exception;
			return 0;
		}
		if (!center) return 0;
		NSString *ident = [NSString stringWithUTF8String:id];
		if (ident == nil) return 0;
		[center removeDeliveredNotificationsWithIdentifiers:@[ident]];
		[center removePendingNotificationRequestsWithIdentifiers:@[ident]];
		return 1;
	}
}

void *vulpi_notification_show_with_app(const char *id, const char *title, const char *body, const char *action_label, const char *app_name) {
	(void)app_name;
	return vulpi_notification_show_ex(id, title, body, action_label);
}

void *vulpi_notification_show(const char *title, const char *body) {
	return vulpi_notification_show_ex("", title, body, "");
}

int vulpi_notification_state(void *handle) {
	return ((VulpiNotificationJob *)handle).submissionState;
}

const char *vulpi_notification_error(void *handle) {
	if (handle == NULL) return "";
	NSString *msg = ((VulpiNotificationJob *)handle).errorMessage;
	return msg != nil ? [msg UTF8String] : "";
}

void vulpi_notification_close(void *handle) {
	[(VulpiNotificationJob *)handle release];
}
