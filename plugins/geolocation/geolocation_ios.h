#ifndef VULPI_GEOLOCATION_IOS_H
#define VULPI_GEOLOCATION_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <stdint.h>

typedef void (*VulpiGeoIosWatchCb)(const char *watch_id, double lat, double lon,
    double acc, double alt, double alt_acc, double bearing, double speed,
    int64_t ts_ms, const char *err);

static VulpiGeoIosWatchCb g_vulpi_geo_ios_cb = NULL;

@interface VulpiGeoDelegate : NSObject <CLLocationManagerDelegate>
@property (nonatomic, assign) dispatch_semaphore_t singleSem;
@property (nonatomic, assign) BOOL singleDone;
@property (nonatomic, assign) BOOL singleSuccess;
@property (nonatomic, assign) CLLocation *singleLocation;
@property (nonatomic, copy) NSString *activeWatchId;
@property (nonatomic, strong) CLLocationManager *manager;
@end

@implementation VulpiGeoDelegate
- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
	(void)manager;
	CLLocation *loc = [locations lastObject];
	if (loc == nil) return;
	if (self.singleSem != NULL && !self.singleDone) {
		self.singleDone = YES;
		self.singleSuccess = YES;
		self.singleLocation = [loc retain];
		dispatch_semaphore_signal(self.singleSem);
	}
	if (self.activeWatchId != nil && g_vulpi_geo_ios_cb != NULL) {
		int64_t ts = (int64_t)([loc.timestamp timeIntervalSince1970] * 1000.0);
		g_vulpi_geo_ios_cb([self.activeWatchId UTF8String],
		    loc.coordinate.latitude, loc.coordinate.longitude,
		    loc.horizontalAccuracy, loc.altitude, loc.verticalAccuracy,
		    loc.course, loc.speed, ts, "");
	}
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
	(void)manager;
	if (self.singleSem != NULL && !self.singleDone) {
		self.singleDone = YES;
		self.singleSuccess = NO;
		dispatch_semaphore_signal(self.singleSem);
	}
	if (self.activeWatchId != nil && g_vulpi_geo_ios_cb != NULL) {
		const char *msg = error != nil ? [[error localizedDescription] UTF8String] : "location error";
		g_vulpi_geo_ios_cb([self.activeWatchId UTF8String], 0, 0, 0, 0, 0, 0, 0, 0, msg);
	}
}
@end

static NSMutableDictionary<NSString *, VulpiGeoDelegate *> *g_vulpi_geo_watches = nil;

static inline void vulpi_geolocation_ios_set_callback(void *cb) {
	g_vulpi_geo_ios_cb = (VulpiGeoIosWatchCb)cb;
}

static inline int vulpi_geo_ios_auth_denied(void) {
	CLAuthorizationStatus st = [CLLocationManager authorizationStatus];
	return (st == kCLAuthorizationStatusDenied || st == kCLAuthorizationStatusRestricted) ? 1 : 0;
}

static inline int vulpi_geolocation_ios_get_current(int high_accuracy, int timeout_ms,
    double *out_vals, int64_t *out_ts) {
	if (out_vals == NULL || out_ts == NULL) return 0;
	if (vulpi_geo_ios_auth_denied()) return 2;
	if ([NSThread isMainThread]) {
		return 0;
	}
	__block int rc = 0;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	VulpiGeoDelegate *del = [[VulpiGeoDelegate alloc] init];
	del.singleSem = sem;
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			CLLocationManager *mgr = [[CLLocationManager alloc] init];
			mgr.desiredAccuracy = high_accuracy ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters;
			mgr.delegate = del;
			del.manager = mgr;
			[mgr requestWhenInUseAuthorization];
			[mgr requestLocation];
			[mgr release];
		}
	});
	int64_t wait_ns = (int64_t)(timeout_ms > 0 ? timeout_ms : 10000) * NSEC_PER_MSEC;
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, wait_ns));
	if (del.singleSuccess && del.singleLocation != nil) {
		CLLocation *loc = del.singleLocation;
		out_vals[0] = loc.coordinate.latitude;
		out_vals[1] = loc.coordinate.longitude;
		out_vals[2] = loc.horizontalAccuracy;
		out_vals[3] = loc.altitude;
		out_vals[4] = loc.verticalAccuracy;
		out_vals[5] = loc.course;
		out_vals[6] = loc.speed;
		*out_ts = (int64_t)([loc.timestamp timeIntervalSince1970] * 1000.0);
		rc = 1;
		[del.singleLocation release];
		del.singleLocation = nil;
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		del.manager.delegate = nil;
		[del release];
	});
	dispatch_release(sem);
	return rc;
}

static inline int vulpi_geolocation_ios_start_watch(const char *watch_id, int high_accuracy,
    double min_distance_m) {
	if (watch_id == NULL) return 0;
	if (vulpi_geo_ios_auth_denied()) return 2;
	NSString *wid = [NSString stringWithUTF8String:watch_id];
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			if (g_vulpi_geo_watches == nil) {
				g_vulpi_geo_watches = [[NSMutableDictionary alloc] init];
			}
			VulpiGeoDelegate *del = [[VulpiGeoDelegate alloc] init];
			del.activeWatchId = wid;
			CLLocationManager *mgr = [[CLLocationManager alloc] init];
			mgr.desiredAccuracy = high_accuracy ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters;
			mgr.distanceFilter = min_distance_m > 0.0 ? min_distance_m : kCLDistanceFilterNone;
			mgr.delegate = del;
			del.manager = mgr;
			[g_vulpi_geo_watches setObject:del forKey:wid];
			[mgr requestWhenInUseAuthorization];
			[mgr startUpdatingLocation];
			[mgr release];
			[del release];
		}
	});
	return 1;
}

static inline void vulpi_geolocation_ios_stop_watch(const char *watch_id) {
	if (watch_id == NULL) return;
	NSString *wid = [NSString stringWithUTF8String:watch_id];
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			if (g_vulpi_geo_watches == nil) return;
			VulpiGeoDelegate *del = [g_vulpi_geo_watches objectForKey:wid];
			if (del != nil) {
				[del.manager stopUpdatingLocation];
				del.manager.delegate = nil;
				[g_vulpi_geo_watches removeObjectForKey:wid];
			}
		}
	});
}
#endif

#endif
