#ifndef VULPI_SHARE_IOS_H
#define VULPI_SHARE_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>

static inline UIViewController *vulpi_share_top_vc(void) {
	UIApplication *app = [UIApplication sharedApplication];
	UIWindow *win = nil;
	if (@available(iOS 13.0, *)) {
		for (UIScene *scene in app.connectedScenes) {
			if ([scene isKindOfClass:[UIWindowScene class]]) {
				UIWindowScene *ws = (UIWindowScene *)scene;
				for (UIWindow *w in ws.windows) {
					if (w.isKeyWindow) {
						win = w;
						break;
					}
				}
				if (win == nil && [ws.windows count] > 0) {
					win = ws.windows[0];
				}
			}
			if (win != nil) break;
		}
	}
	if (win == nil && [app.windows count] > 0) {
		win = app.windows[0];
	}
	UIViewController *vc = win.rootViewController;
	while (vc.presentedViewController != nil) {
		vc = vc.presentedViewController;
	}
	return vc;
}

static inline int vulpi_share_ios_can_share(void) {
	return [UIApplication sharedApplication] != nil ? 1 : 0;
}

static inline int vulpi_share_ios_invoke(const char *title, const char *text,
    const char *url, const char **files, int file_count) {
	NSString *titleStr = (title != NULL && title[0] != '\0') ? [[NSString alloc] initWithUTF8String:title] : nil;
	NSString *textStr = (text != NULL && text[0] != '\0') ? [[NSString alloc] initWithUTF8String:text] : nil;
	NSString *urlStr = (url != NULL && url[0] != '\0') ? [[NSString alloc] initWithUTF8String:url] : nil;
	NSMutableArray<NSString *> *filePaths = [[NSMutableArray alloc] init];
	if (files != NULL && file_count > 0) {
		for (int i = 0; i < file_count; i++) {
			if (files[i] != NULL && files[i][0] != '\0') {
				NSString *fp = [NSString stringWithUTF8String:files[i]];
				if (fp != nil) [filePaths addObject:fp];
			}
		}
	}

	dispatch_block_t present_block = ^{
		@autoreleasepool {
			NSMutableArray *items = [NSMutableArray array];
			if (textStr != nil) [items addObject:textStr];
			if (urlStr != nil) {
				NSURL *parsed = [NSURL URLWithString:urlStr];
				if (parsed != nil) [items addObject:parsed];
				else [items addObject:urlStr];
			}
			for (NSString *fp in filePaths) {
				[items addObject:[NSURL fileURLWithPath:fp]];
			}
			if ([items count] == 0 && titleStr != nil) {
				[items addObject:titleStr];
			}
			UIViewController *top = vulpi_share_top_vc();
			if (top != nil && [items count] > 0) {
				UIActivityViewController *avc = [[UIActivityViewController alloc]
				    initWithActivityItems:items applicationActivities:nil];
				if (titleStr != nil && [avc respondsToSelector:@selector(setTitle:)]) {
					avc.title = titleStr;
				}
				if (avc.popoverPresentationController != nil) {
					avc.popoverPresentationController.sourceView = top.view;
					CGRect b = top.view.bounds;
					avc.popoverPresentationController.sourceRect = CGRectMake(b.size.width / 2.0, b.size.height / 2.0, 1.0, 1.0);
				}
				[top presentViewController:avc animated:YES completion:nil];
				[avc release];
			}
		}
		[titleStr release];
		[textStr release];
		[urlStr release];
		[filePaths release];
	};
	if ([NSThread isMainThread]) {
		present_block();
	} else {
		dispatch_async(dispatch_get_main_queue(), present_block);
	}
	return 1;
}
#endif

#endif
