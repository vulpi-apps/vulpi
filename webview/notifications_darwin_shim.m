// Darwin UserNotifications shim with foreground delegate and click activation (Objective-C).
#import <Cocoa/Cocoa.h>
#import <UserNotifications/UserNotifications.h>

typedef void (*VulpiDarwinNotifActivatedFn)(const char *id, const char *action, const char *token);

static VulpiDarwinNotifActivatedFn g_darwin_notif_cb = NULL;
static void *g_darwin_notif_focus_window = NULL;
static char g_darwin_notif_app_name[128] = "Vulpi";
static char g_darwin_notif_click_actions[256] = "default";

void vulpi_notification_set_activated_cb(void *cb) {
	g_darwin_notif_cb = (VulpiDarwinNotifActivatedFn)cb;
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
			if (win != nil) {
				[win makeKeyAndOrderFront:nil];
			}
			if (g_darwin_notif_cb != NULL) {
				g_darwin_notif_cb([identCopy UTF8String] ?: "", actStr, "");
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
@end

@implementation VulpiNotificationJob
@end

void *vulpi_notification_show_ex(const char *id, const char *title, const char *body, const char *action_label) {
	(void)action_label;
	if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
	@autoreleasepool {
		NSBundle *bundle = [NSBundle mainBundle];
		// UNUserNotificationCenter needs a real application identity.
		if (!bundle.bundleIdentifier ||
		    ![bundle.bundlePath.pathExtension isEqualToString:@"app"]) return NULL;
		NSString *heading = [NSString stringWithUTF8String:title];
		NSString *message = [NSString stringWithUTF8String:body];
		if (!heading || !message) return NULL;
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
		UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
		content.title = heading;
		content.body = message;
		NSString *reqId = (id != NULL && id[0] != '\0')
		    ? [NSString stringWithUTF8String:id]
		    : [[NSUUID UUID] UUIDString];
		if (reqId == nil || reqId.length == 0) reqId = [[NSUUID UUID] UUIDString];
		UNNotificationRequest *request = [UNNotificationRequest
		    requestWithIdentifier:reqId content:content trigger:nil];
		[content release];
		if (!request) { [job release]; return NULL; }
		[center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
		    completionHandler:^(BOOL granted, NSError *error) {
			if (!granted || error) { job.submissionState = -1; return; }
			[center addNotificationRequest:request withCompletionHandler:^(NSError *submitError) {
				job.submissionState = submitError ? -1 : 1;
			}];
		}];
		return (void *)job;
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

void vulpi_notification_close(void *handle) {
	[(VulpiNotificationJob *)handle release];
}
