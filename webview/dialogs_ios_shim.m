// iOS Objective-C shim for UIDocumentPickerViewController and UIAlertController.
// Compiled under manual retain/release (-fno-objc-arc) into vulpi_ios.c.
#ifndef VULPI_DIALOGS_IOS_SHIM_M
#define VULPI_DIALOGS_IOS_SHIM_M

#if defined(__APPLE__) && defined(__OBJC__)
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static pthread_mutex_t g_ios_sec_scope_mu = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary<NSString *, NSURL *> *g_ios_sec_scoped_urls = nil;

static void vulpi_ios_retain_security_scoped_url(NSURL *url) {
	if (url == nil) return;
	[url startAccessingSecurityScopedResource];
	NSString *pathKey = url.path;
	NSString *absKey = url.absoluteString;
	pthread_mutex_lock(&g_ios_sec_scope_mu);
	if (g_ios_sec_scoped_urls == nil) {
		g_ios_sec_scoped_urls = [[NSMutableDictionary alloc] init];
	}
	if (pathKey != nil && pathKey.length > 0) {
		[g_ios_sec_scoped_urls setObject:url forKey:pathKey];
	}
	if (absKey != nil && absKey.length > 0) {
		[g_ios_sec_scoped_urls setObject:url forKey:absKey];
	}
	pthread_mutex_unlock(&g_ios_sec_scope_mu);
}

static UIViewController *vulpi_ios_dialog_top_vc(void) {
	UIWindow *keyWin = nil;
	if (@available(iOS 13.0, *)) {
		NSSet<UIScene *> *scenes = [UIApplication sharedApplication].connectedScenes;
		for (UIScene *scene in scenes) {
			if ([scene isKindOfClass:[UIWindowScene class]]) {
				UIWindowScene *ws = (UIWindowScene *)scene;
				for (UIWindow *w in ws.windows) {
					if (w.isKeyWindow) {
						keyWin = w;
						break;
					}
					if (keyWin == nil) keyWin = w;
				}
				if (keyWin != nil && keyWin.isKeyWindow) break;
			}
		}
	}
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	if (keyWin == nil) {
		keyWin = [UIApplication sharedApplication].keyWindow;
	}
#pragma clang diagnostic pop
	UIViewController *vc = keyWin != nil ? keyWin.rootViewController : nil;
	while (vc.presentedViewController != nil) {
		vc = vc.presentedViewController;
	}
	return vc;
}

static void vulpi_ios_dialog_wait(volatile int *done_flag, double timeout_secs) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout_secs];
	while (!(*done_flag) && [[NSDate date] compare:deadline] == NSOrderedAscending) {
		if ([NSThread isMainThread]) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
			                         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
		} else {
			usleep(10000);
		}
	}
}

static char *vulpi_ios_dialog_dup_cstr(NSString *s) {
	if (s == nil || s.length == 0) return NULL;
	const char *utf = [s UTF8String];
	if (utf == NULL || utf[0] == '\0') return NULL;
	size_t n = strnlen(utf, 262144);
	char *out = (char *)calloc(n + 1, 1);
	if (out != NULL) {
		for (size_t i = 0; i < n; ++i) out[i] = utf[i];
	}
	return out;
}

static NSArray<UTType *> *vulpi_ios_parse_uttypes(const char *filters_spec) {
	NSMutableArray<UTType *> *types = [NSMutableArray array];
	if (filters_spec != NULL && filters_spec[0] != '\0') {
		NSString *spec = [NSString stringWithUTF8String:filters_spec];
		if (spec != nil) {
			NSArray<NSString *> *lines = [spec componentsSeparatedByString:@"\n"];
			for (NSString *line in lines) {
				NSRange bar = [line rangeOfString:@"|"];
				if (bar.location == NSNotFound || bar.location + 1 >= line.length) continue;
				NSString *extsPart = [line substringFromIndex:bar.location + 1];
				NSArray<NSString *> *exts = [extsPart componentsSeparatedByString:@","];
				for (NSString *rawExt in exts) {
					NSString *ext = [[rawExt stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
					if (ext.length == 0) continue;
					UTType *t = [UTType typeWithFilenameExtension:ext];
					if (t != nil && ![types containsObject:t]) {
						[types addObject:t];
					}
				}
			}
		}
	}
	if (types.count == 0) {
		[types addObject:UTTypeItem];
	}
	return types;
}

@interface VulpiIosDialogCoordinator : NSObject <UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@property (atomic, assign) int done;
@property (atomic, assign) int statusCode;
@property (nonatomic, assign) int kind;
@property (nonatomic, copy) NSString *defaultName;
@property (nonatomic, copy) NSString *resultJoined;
@end

@implementation VulpiIosDialogCoordinator
- (void)dealloc {
	[_defaultName release];
	[_resultJoined release];
	[super dealloc];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
	(void)controller;
	NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
	for (NSURL *url in urls) {
		if (url == nil) continue;
		vulpi_ios_retain_security_scoped_url(url);
		if (self.kind == 1) {
			// Save file picker selected a destination folder: append default_name.
			NSString *fname = (self.defaultName != nil && self.defaultName.length > 0)
			    ? self.defaultName
			    : @"untitled";
			NSURL *destUrl = [url URLByAppendingPathComponent:fname];
			if (destUrl.path != nil && destUrl.path.length > 0) {
				[paths addObject:destUrl.path];
			}
		} else {
			if (url.path != nil && url.path.length > 0) {
				[paths addObject:url.path];
			} else if (url.absoluteString != nil && url.absoluteString.length > 0) {
				[paths addObject:url.absoluteString];
			}
		}
	}
	if (paths.count > 0) {
		self.resultJoined = [paths componentsJoinedByString:@"\x1e"];
		self.statusCode = 1;
	} else {
		self.statusCode = 0;
	}
	self.done = 1;
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
	(void)controller;
	self.statusCode = 0;
	self.done = 1;
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
	(void)presentationController;
	if (!self.done) {
		self.statusCode = 0;
		self.done = 1;
	}
}
@end

static void vulpi_ios_dialog_wait_coord(VulpiIosDialogCoordinator *coord, double timeout_secs) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout_secs];
	while (!coord.done && [[NSDate date] compare:deadline] == NSOrderedAscending) {
		if ([NSThread isMainThread]) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
			                         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
		} else {
			usleep(10000);
		}
	}
}

void vulpi_dialog_free(char *text) {
	if (text != NULL) free(text);
}

char *vulpi_dialog_pick_ex(int kind, const char *title, const char *default_path,
    const char *default_name, const char *filters_spec, int multiple, int confirm_overwrite,
    int *status) {
	(void)title;
	(void)default_path;
	(void)confirm_overwrite;
	if (status != NULL) *status = -1;
	@autoreleasepool {
		VulpiIosDialogCoordinator *coord = [[VulpiIosDialogCoordinator alloc] init];
		coord.done = 0;
		coord.statusCode = -1;
		coord.kind = kind;
		if (default_name != NULL && default_name[0] != '\0') {
			coord.defaultName = [NSString stringWithUTF8String:default_name];
		}
		NSArray<UTType *> *types = (kind == 1 || kind == 2)
		    ? @[UTTypeFolder]
		    : vulpi_ios_parse_uttypes(filters_spec);
		[types retain];
		BOOL allowMultiple = (kind == 0 && multiple != 0) ? YES : NO;

		dispatch_block_t presentBlock = ^{
			@autoreleasepool {
				UIViewController *host = vulpi_ios_dialog_top_vc();
				if (host == nil) {
					coord.statusCode = -1;
					coord.done = 1;
					[types release];
					return;
				}
				UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
				    initForOpeningContentTypes:types asCopy:NO];
				picker.delegate = coord;
				picker.allowsMultipleSelection = allowMultiple;
				if (picker.presentationController != nil) {
					picker.presentationController.delegate = coord;
				}
				[host presentViewController:picker animated:YES completion:nil];
				[picker release];
				[types release];
			}
		};
		if ([NSThread isMainThread]) {
			presentBlock();
		} else {
			dispatch_async(dispatch_get_main_queue(), presentBlock);
		}
		vulpi_ios_dialog_wait_coord(coord, 300.0);
		int st = coord.statusCode;
		char *out = NULL;
		if (st == 1 && coord.resultJoined != nil) {
			out = vulpi_ios_dialog_dup_cstr(coord.resultJoined);
			if (out != NULL) {
				if (status != NULL) *status = 1;
			} else {
				if (status != NULL) *status = -1;
			}
		} else {
			if (status != NULL) *status = (st == 0) ? 0 : -1;
		}
		[coord release];
		return out;
	}
}

char *vulpi_dialog_pick(int kind, const char *title, int *status) {
	return vulpi_dialog_pick_ex(kind, title, "", "", "", 0, 1, status);
}

int vulpi_message_dialog(int kind, int buttons, const char *title, const char *message,
    const char *ok_label, const char *cancel_label, int *out_confirmed) {
	(void)kind;
	if (out_confirmed != NULL) *out_confirmed = 0;
	@autoreleasepool {
		__block volatile int done = 0;
		__block int confirmed = 0;
		__block int ok = 0;
		NSString *nsTitle = (title != NULL && title[0] != '\0')
		    ? [[NSString stringWithUTF8String:title] copy]
		    : [@"" copy];
		NSString *nsMsg = (message != NULL && message[0] != '\0')
		    ? [[NSString stringWithUTF8String:message] copy]
		    : [@"" copy];
		NSString *nsOk = (ok_label != NULL && ok_label[0] != '\0')
		    ? [[NSString stringWithUTF8String:ok_label] copy]
		    : [(buttons == 2 ? @"Yes" : @"OK") copy];
		NSString *nsCancel = (cancel_label != NULL && cancel_label[0] != '\0')
		    ? [[NSString stringWithUTF8String:cancel_label] copy]
		    : [(buttons == 2 ? @"No" : @"Cancel") copy];

		dispatch_block_t presentBlock = ^{
			@autoreleasepool {
				UIViewController *host = vulpi_ios_dialog_top_vc();
				if (host == nil) {
					ok = 0;
					done = 1;
				} else {
					UIAlertController *alert = [UIAlertController
					    alertControllerWithTitle:(nsTitle.length > 0 ? nsTitle : nil)
					                     message:(nsMsg.length > 0 ? nsMsg : nil)
					              preferredStyle:UIAlertControllerStyleAlert];
					if (buttons == 1 || buttons == 2) {
						UIAlertAction *cancelAct = [UIAlertAction
						    actionWithTitle:nsCancel
						              style:UIAlertActionStyleCancel
						            handler:^(UIAlertAction *action) {
							(void)action;
							confirmed = 0;
							ok = 1;
							done = 1;
						}];
						[alert addAction:cancelAct];
					}
					UIAlertAction *okAct = [UIAlertAction
					    actionWithTitle:nsOk
					              style:UIAlertActionStyleDefault
					            handler:^(UIAlertAction *action) {
						(void)action;
						confirmed = 1;
						ok = 1;
						done = 1;
					}];
					[alert addAction:okAct];
					[host presentViewController:alert animated:YES completion:nil];
				}
				[nsTitle release];
				[nsMsg release];
				[nsOk release];
				[nsCancel release];
			}
		};
		if ([NSThread isMainThread]) {
			presentBlock();
		} else {
			dispatch_async(dispatch_get_main_queue(), presentBlock);
		}
		vulpi_ios_dialog_wait(&done, 300.0);
		if (out_confirmed != NULL) *out_confirmed = confirmed;
		return ok;
	}
}
#endif

#endif
