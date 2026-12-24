#ifndef VULPI_NOTIFICATION_APPLE_H
#define VULPI_NOTIFICATION_APPLE_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>
#include <string.h>

static inline UNUserNotificationCenter *vulpi_notif_apple_center(void) {
#if !TARGET_OS_IPHONE
	NSBundle *bundle = [NSBundle mainBundle];
	if (!bundle.bundleIdentifier || ![bundle.bundlePath.pathExtension isEqualToString:@"app"]) {
		return nil;
	}
#endif
	@try {
		return [UNUserNotificationCenter currentNotificationCenter];
	} @catch (NSException *ex) {
		(void)ex;
		return nil;
	}
}

static inline int vulpi_notif_apple_schedule(const char *id, const char *title, const char *body,
    const char *subtitle, const char *sound, const char *image, const char *group,
    const char *action_type_id, int silent, double delay_sec, int repeats) {
	@autoreleasepool {
		UNUserNotificationCenter *center = vulpi_notif_apple_center();
		if (center == nil) return 0;
		NSString *reqId = (id && *id) ? [NSString stringWithUTF8String:id] : [[NSUUID UUID] UUIDString];
		UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
		content.title = title ? [NSString stringWithUTF8String:title] : @"";
		content.body = body ? [NSString stringWithUTF8String:body] : @"";
		if (subtitle && *subtitle) {
			content.subtitle = [NSString stringWithUTF8String:subtitle];
		}
		if (silent) {
			content.sound = nil;
		} else if (sound && *sound && strcmp(sound, "default") != 0) {
			content.sound = [UNNotificationSound soundNamed:[NSString stringWithUTF8String:sound]];
		} else {
			content.sound = [UNNotificationSound defaultSound];
		}
		if (group && *group) {
			content.threadIdentifier = [NSString stringWithUTF8String:group];
		}
		if (action_type_id && *action_type_id) {
			content.categoryIdentifier = [NSString stringWithUTF8String:action_type_id];
		}
		if (image && *image) {
			NSString *imgPath = [NSString stringWithUTF8String:image];
			if (imgPath && [[NSFileManager defaultManager] fileExistsAtPath:imgPath]) {
				NSError *attErr = nil;
				UNNotificationAttachment *att = [UNNotificationAttachment
				    attachmentWithIdentifier:@"vulpi.image"
				                         URL:[NSURL fileURLWithPath:imgPath]
				                     options:nil
				                       error:&attErr];
				if (att != nil) content.attachments = @[att];
			}
		}
		double interval = delay_sec >= 1.0 ? delay_sec : 1.0;
		if (repeats && interval < 60.0) interval = 60.0;
		UNTimeIntervalNotificationTrigger *trigger = [UNTimeIntervalNotificationTrigger
		    triggerWithTimeInterval:interval repeats:(repeats != 0)];
		UNNotificationRequest *req = [UNNotificationRequest
		    requestWithIdentifier:reqId content:content trigger:trigger];
		[content release];
		if (req == nil) return 0;
		[center addNotificationRequest:req withCompletionHandler:^(NSError *err) {
			(void)err;
		}];
		return 1;
	}
}

static inline int vulpi_notif_apple_cancel_pending(const char *id) {
	if (!id || !*id) return 0;
	@autoreleasepool {
		UNUserNotificationCenter *center = vulpi_notif_apple_center();
		if (center == nil) return 0;
		NSString *ident = [NSString stringWithUTF8String:id];
		if (ident == nil) return 0;
		[center removePendingNotificationRequestsWithIdentifiers:@[ident]];
		return 1;
	}
}

static inline int vulpi_notif_apple_remove_delivered(const char *id) {
	if (!id || !*id) return 0;
	@autoreleasepool {
		UNUserNotificationCenter *center = vulpi_notif_apple_center();
		if (center == nil) return 0;
		NSString *ident = [NSString stringWithUTF8String:id];
		if (ident == nil) return 0;
		[center removeDeliveredNotificationsWithIdentifiers:@[ident]];
		return 1;
	}
}

static inline int vulpi_notif_apple_register_categories(const char *categories_json) {
	if (!categories_json || !*categories_json) return 0;
	@autoreleasepool {
		UNUserNotificationCenter *center = vulpi_notif_apple_center();
		if (center == nil) return 0;
		NSData *data = [NSData dataWithBytes:categories_json length:strnlen(categories_json, 65536)];
		NSError *err = nil;
		id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
		if (err != nil || ![parsed isKindOfClass:[NSArray class]]) return 0;
		NSMutableSet<UNNotificationCategory *> *cats = [NSMutableSet set];
		for (id item in (NSArray *)parsed) {
			if (![item isKindOfClass:[NSDictionary class]]) continue;
			NSDictionary *dict = (NSDictionary *)item;
			NSString *cid = dict[@"id"];
			NSArray *acts = dict[@"actions"];
			if (![cid isKindOfClass:[NSString class]] || ![acts isKindOfClass:[NSArray class]]) continue;
			NSMutableArray<UNNotificationAction *> *unActs = [NSMutableArray array];
			for (id a in acts) {
				if (![a isKindOfClass:[NSDictionary class]]) continue;
				NSDictionary *ad = (NSDictionary *)a;
				NSString *aid = ad[@"id"];
				NSString *atitle = ad[@"title"];
				if (![aid isKindOfClass:[NSString class]] || ![atitle isKindOfClass:[NSString class]]) continue;
				UNNotificationActionOptions opts = UNNotificationActionOptionNone;
				if ([ad[@"foreground"] boolValue]) opts |= UNNotificationActionOptionForeground;
				if ([ad[@"destructive"] boolValue]) opts |= UNNotificationActionOptionDestructive;
				if ([ad[@"input"] boolValue]) {
					NSString *btnTitle = [ad[@"input_button_title"] isKindOfClass:[NSString class]]
					    ? ad[@"input_button_title"] : @"Send";
					NSString *ph = [ad[@"input_placeholder"] isKindOfClass:[NSString class]]
					    ? ad[@"input_placeholder"] : @"";
					UNTextInputNotificationAction *ti = [UNTextInputNotificationAction
					    actionWithIdentifier:aid
					                   title:atitle
					                 options:opts
					    textInputButtonTitle:btnTitle
					    textInputPlaceholder:ph];
					if (ti != nil) [unActs addObject:ti];
				} else {
					UNNotificationAction *act = [UNNotificationAction
					    actionWithIdentifier:aid title:atitle options:opts];
					if (act != nil) [unActs addObject:act];
				}
			}
			UNNotificationCategory *cat = [UNNotificationCategory
			    categoryWithIdentifier:cid
			                   actions:unActs
			         intentIdentifiers:@[]
			                   options:UNNotificationCategoryOptionCustomDismissAction];
			if (cat != nil) [cats addObject:cat];
		}
		if (cats.count > 0) {
			[center setNotificationCategories:cats];
			return 1;
		}
		return 0;
	}
}
#else
static inline int vulpi_notif_apple_schedule(const char *id, const char *title, const char *body,
    const char *subtitle, const char *sound, const char *image, const char *group,
    const char *action_type_id, int silent, double delay_sec, int repeats) {
	(void)id; (void)title; (void)body; (void)subtitle; (void)sound; (void)image;
	(void)group; (void)action_type_id; (void)silent; (void)delay_sec; (void)repeats;
	return 0;
}
static inline int vulpi_notif_apple_cancel_pending(const char *id) { (void)id; return 0; }
static inline int vulpi_notif_apple_remove_delivered(const char *id) { (void)id; return 0; }
static inline int vulpi_notif_apple_register_categories(const char *categories_json) { (void)categories_json; return 0; }
#endif

#endif
