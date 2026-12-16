#ifndef VULPI_HAPTICS_IOS_H
#define VULPI_HAPTICS_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <UIKit/UIKit.h>
#include <dispatch/dispatch.h>

static inline int vulpi_haptics_ios_trigger(int kind, int duration_ms) {
	(void)duration_ms;
	dispatch_block_t run_block = ^{
		@autoreleasepool {
			if (kind >= 0 && kind <= 4) {
				UIImpactFeedbackStyle st = UIImpactFeedbackStyleMedium;
				if (kind == 0) st = UIImpactFeedbackStyleLight;
				else if (kind == 1) st = UIImpactFeedbackStyleMedium;
				else if (kind == 2) st = UIImpactFeedbackStyleHeavy;
				else if (kind == 3) st = UIImpactFeedbackStyleSoft;
				else if (kind == 4) st = UIImpactFeedbackStyleRigid;
				UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:st];
				[gen prepare];
				[gen impactOccurred];
				[gen release];
			} else if (kind == 10 || kind == 11 || kind == 12) {
				UINotificationFeedbackType nt = UINotificationFeedbackTypeSuccess;
				if (kind == 11) nt = UINotificationFeedbackTypeWarning;
				else if (kind == 12) nt = UINotificationFeedbackTypeError;
				UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
				[gen prepare];
				[gen notificationOccurred:nt];
				[gen release];
			} else if (kind == 20) {
				UISelectionFeedbackGenerator *gen = [[UISelectionFeedbackGenerator alloc] init];
				[gen prepare];
				[gen selectionChanged];
				[gen release];
			} else {
				UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
				[gen prepare];
				[gen impactOccurred];
				[gen release];
			}
		}
	};
	if ([NSThread isMainThread]) {
		run_block();
	} else {
		dispatch_async(dispatch_get_main_queue(), run_block);
	}
	return 1;
}
#endif

#endif
