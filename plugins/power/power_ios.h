#ifndef VULPI_POWER_IOS_H
#define VULPI_POWER_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <stdint.h>

static inline void vulpi_power_ios_query(int *pct_out, int *charging_out,
    int *has_bat_out, int *thermal_out) {
	int pct = -1;
	int charging = -1; // -1=unknown, 0=unplugged, 1=ac/charging
	int has_bat = 0;
	int thermal = 0;   // 0=unknown, 1=nominal, 2=fair, 3=serious, 4=critical

	@autoreleasepool {
		UIDevice *dev = [UIDevice currentDevice];
		if (dev != nil) {
			if (!dev.batteryMonitoringEnabled) {
				dev.batteryMonitoringEnabled = YES;
			}
			float level = dev.batteryLevel;
			if (level >= 0.0f && level <= 1.0f) {
				pct = (int)(level * 100.0f + 0.5f);
				has_bat = 1;
			}
			UIDeviceBatteryState st = dev.batteryState;
			if (st == UIDeviceBatteryStateCharging || st == UIDeviceBatteryStateFull) {
				charging = 1;
				has_bat = 1;
			} else if (st == UIDeviceBatteryStateUnplugged) {
				charging = 0;
				has_bat = 1;
			}
		}
		if (@available(iOS 11.0, *)) {
			NSProcessInfoThermalState ts = [NSProcessInfo processInfo].thermalState;
			if (ts == NSProcessInfoThermalStateNominal) thermal = 1;
			else if (ts == NSProcessInfoThermalStateFair) thermal = 2;
			else if (ts == NSProcessInfoThermalStateSerious) thermal = 3;
			else if (ts == NSProcessInfoThermalStateCritical) thermal = 4;
		}
	}
	if (pct_out) *pct_out = pct;
	if (charging_out) *charging_out = charging;
	if (has_bat_out) *has_bat_out = has_bat;
	if (thermal_out) *thermal_out = thermal;
}
#endif

#endif
