#ifndef VULPI_KEYBOARD_IOS_H
#define VULPI_KEYBOARD_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>

typedef void (*VulpiKeyboardIosEventCb)(int visible, int height_px, int duration_ms);

static VulpiKeyboardIosEventCb g_vulpi_keyboard_ios_cb = NULL;
static id g_vulpi_kb_show_obs = nil;
static id g_vulpi_kb_hide_obs = nil;
static int g_vulpi_kb_resize_mode = 0;

static inline void vulpi_keyboard_ios_set_callback(void *cb) {
	g_vulpi_keyboard_ios_cb = (VulpiKeyboardIosEventCb)cb;
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
			if (g_vulpi_kb_show_obs != nil) {
				[nc removeObserver:g_vulpi_kb_show_obs];
				[g_vulpi_kb_show_obs release];
				g_vulpi_kb_show_obs = nil;
			}
			if (g_vulpi_kb_hide_obs != nil) {
				[nc removeObserver:g_vulpi_kb_hide_obs];
				[g_vulpi_kb_hide_obs release];
				g_vulpi_kb_hide_obs = nil;
			}
			if (g_vulpi_keyboard_ios_cb != NULL) {
				g_vulpi_kb_show_obs = [[nc addObserverForName:UIKeyboardWillShowNotification
				    object:nil queue:[NSOperationQueue mainQueue]
				    usingBlock:^(NSNotification *note) {
					if (g_vulpi_keyboard_ios_cb == NULL) return;
					NSDictionary *info = note.userInfo;
					CGRect frame = [[info objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
					double dur = [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
					g_vulpi_keyboard_ios_cb(1, (int)frame.size.height, (int)(dur * 1000.0));
				}] retain];
				g_vulpi_kb_hide_obs = [[nc addObserverForName:UIKeyboardWillHideNotification
				    object:nil queue:[NSOperationQueue mainQueue]
				    usingBlock:^(NSNotification *note) {
					if (g_vulpi_keyboard_ios_cb == NULL) return;
					NSDictionary *info = note.userInfo;
					double dur = [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
					g_vulpi_keyboard_ios_cb(0, 0, (int)(dur * 1000.0));
				}] retain];
			}
		}
	});
}

static inline int vulpi_keyboard_ios_show(void) {
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			UIWindow *win = [UIApplication sharedApplication].keyWindow;
			if (win != nil) {
				[win.rootViewController.view becomeFirstResponder];
			}
		}
	});
	return 1;
}

static inline int vulpi_keyboard_ios_hide(void) {
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			[[UIApplication sharedApplication] sendAction:@selector(resignFirstResponder)
			    to:nil from:nil forEvent:nil];
		}
	});
	return 1;
}

static inline int vulpi_keyboard_ios_set_resize_mode(int mode_code) {
	g_vulpi_kb_resize_mode = mode_code;
	return 1;
}
#endif

#endif
