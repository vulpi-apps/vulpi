// iOS Objective-C shim for UIPasteboard plain-text clipboard access.
// Compiled under manual retain/release (-fno-objc-arc) into vulpi_ios.c.
#ifndef VULPI_CLIPBOARD_IOS_H
#define VULPI_CLIPBOARD_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dispatch/dispatch.h>
#include <stdlib.h>
#include <string.h>

static void vulpi_clipboard_free(char *text) {
	if (text != NULL) free(text);
}

static char *vulpi_clipboard_ios_read_on_main(int limit, int *status) {
	if (status != NULL) *status = -1;
	if (limit < 0) return NULL;
	@autoreleasepool {
		UIPasteboard *pb = [UIPasteboard generalPasteboard];
		if (pb == nil) return NULL;
		if (!pb.hasStrings) {
			if (status != NULL) *status = 0;
			return NULL;
		}
		NSString *text = pb.string;
		if (text == nil) {
			if (status != NULL) *status = 0;
			return NULL;
		}
		NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
		if (bytes == nil || bytes.length > (NSUInteger)limit) return NULL;
		if (bytes.length > 0 && memchr(bytes.bytes, 0, bytes.length) != NULL) return NULL;
		size_t n = (size_t)bytes.length;
		char *out = (char *)calloc(n + 1, 1);
		if (out != NULL) {
			const char *src = (const char *)bytes.bytes;
			for (size_t i = 0; i < n; ++i) out[i] = src[i];
			if (status != NULL) *status = 1;
		}
		return out;
	}
}

static char *vulpi_clipboard_read(int limit, int *status) {
	if ([NSThread isMainThread]) {
		return vulpi_clipboard_ios_read_on_main(limit, status);
	}
	__block char *out = NULL;
	__block int st = -1;
	dispatch_sync(dispatch_get_main_queue(), ^{
		out = vulpi_clipboard_ios_read_on_main(limit, &st);
	});
	if (status != NULL) *status = st;
	return out;
}

static int vulpi_clipboard_ios_write_on_main(const char *text) {
	if (text == NULL) return 0;
	@autoreleasepool {
		NSString *value = [NSString stringWithUTF8String:text];
		UIPasteboard *pb = [UIPasteboard generalPasteboard];
		if (value == nil || pb == nil) return 0;
		pb.string = value;
		return 1;
	}
}

static int vulpi_clipboard_write(const char *text) {
	if (text == NULL) return 0;
	if ([NSThread isMainThread]) {
		return vulpi_clipboard_ios_write_on_main(text);
	}
	__block int ok = 0;
	dispatch_sync(dispatch_get_main_queue(), ^{
		ok = vulpi_clipboard_ios_write_on_main(text);
	});
	return ok;
}
#endif

#endif
