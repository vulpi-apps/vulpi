#ifndef VULPI_BIOMETRICS_IOS_H
#define VULPI_BIOMETRICS_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <LocalAuthentication/LocalAuthentication.h>
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <unistd.h>

// Returns: 0=unavailable, 1=available+enrolled, 2=not_enrolled.
// biometry_type: 0=none, 1=touch_id, 2=face_id, 3=optic_id.
static inline int vulpi_biometrics_ios_available(int *biometry_type_out) {
	int bt = 0;
	int status = 0;
	@autoreleasepool {
		LAContext *ctx = [[LAContext alloc] init];
		NSError *err = nil;
		BOOL ok = [ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&err];
		if (@available(iOS 11.0, *)) {
			if (ctx.biometryType == LABiometryTypeTouchID) bt = 1;
			else if (ctx.biometryType == LABiometryTypeFaceID) bt = 2;
#ifdef __IPHONE_17_0
			else if (@available(iOS 17.0, *)) {
				if (ctx.biometryType == LABiometryTypeOpticID) bt = 3;
			}
#endif
		}
		if (ok) {
			status = 1;
		} else if (err != nil && err.code == LAErrorBiometryNotEnrolled) {
			status = 2;
		} else {
			status = 0;
		}
		[ctx release];
	}
	if (biometry_type_out) *biometry_type_out = bt;
	return status;
}

// Returns: 0=failed/unavailable, 1=succeeded, 2=cancelled.
static inline int vulpi_biometrics_ios_authenticate(const char *reason, int allow_device_credential) {
	__block volatile int done = 0;
	__block int out = 0;
	@autoreleasepool {
		LAContext *ctx = [[LAContext alloc] init];
		LAPolicy policy = allow_device_credential
		    ? LAPolicyDeviceOwnerAuthentication
		    : LAPolicyDeviceOwnerAuthenticationWithBiometrics;
		NSError *err = nil;
		if (![ctx canEvaluatePolicy:policy error:&err]) {
			[ctx release];
			return 0;
		}
		NSString *reasonStr = (reason != NULL && reason[0] != '\0')
		    ? [NSString stringWithUTF8String:reason]
		    : @"Authenticate";
		[ctx evaluatePolicy:policy localizedReason:reasonStr reply:^(BOOL success, NSError *authErr) {
			if (success) {
				out = 1;
			} else if (authErr != nil && (authErr.code == LAErrorUserCancel
			    || authErr.code == LAErrorAppCancel
			    || authErr.code == LAErrorSystemCancel)) {
				out = 2;
			} else {
				out = 0;
			}
			done = 1;
		}];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!done && [[NSDate date] compare:deadline] == NSOrderedAscending) {
			if ([NSThread isMainThread]) {
				[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
				                         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
			} else {
				usleep(10000);
			}
		}
		if (!done) {
			[ctx invalidate];
			out = 2;
		}
		[ctx release];
	}
	return out;
}
#endif

#endif
