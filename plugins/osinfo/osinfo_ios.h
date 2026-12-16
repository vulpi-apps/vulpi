#ifndef VULPI_OSINFO_IOS_H
#define VULPI_OSINFO_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>

static inline void vulpi_osinfo_ios_props(char *os_ver, int os_ver_cap,
    char *model, int model_cap, char *mfr, int mfr_cap) {
	if (os_ver && os_ver_cap > 0) os_ver[0] = '\0';
	if (model && model_cap > 0) model[0] = '\0';
	if (mfr && mfr_cap > 0) snprintf(mfr, (size_t)mfr_cap, "Apple");
	@autoreleasepool {
		UIDevice *dev = [UIDevice currentDevice];
		if (dev != nil) {
			const char *sv = dev.systemVersion != nil ? [dev.systemVersion UTF8String] : NULL;
			const char *md = dev.model != nil ? [dev.model UTF8String] : NULL;
			if (sv != NULL && os_ver && os_ver_cap > 0) {
				snprintf(os_ver, (size_t)os_ver_cap, "%s", sv);
			}
			if (md != NULL && model && model_cap > 0) {
				snprintf(model, (size_t)model_cap, "%s", md);
			}
		}
	}
}

static inline void vulpi_osinfo_ios_memory(uint64_t *total_out, uint64_t *avail_out) {
	uint64_t total = (uint64_t)[NSProcessInfo processInfo].physicalMemory;
	uint64_t avail = 0;
	vm_size_t page_size = 0;
	mach_port_t host = mach_host_self();
	vm_statistics64_data_t vm_stat;
	mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
	if (host_page_size(host, &page_size) == KERN_SUCCESS
	    && host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm_stat, &count) == KERN_SUCCESS) {
		avail = (uint64_t)(vm_stat.free_count + vm_stat.inactive_count) * (uint64_t)page_size;
	}
	if (total_out) *total_out = total;
	if (avail_out) *avail_out = avail;
}

static inline void vulpi_osinfo_ios_dirs(char *app_support_out, int app_support_cap,
    char *caches_out, int caches_cap, char *tmp_out, int tmp_cap) {
	if (app_support_out && app_support_cap > 0) app_support_out[0] = '\0';
	if (caches_out && caches_cap > 0) caches_out[0] = '\0';
	if (tmp_out && tmp_cap > 0) tmp_out[0] = '\0';
	@autoreleasepool {
		NSArray<NSString *> *appDirs = NSSearchPathForDirectoriesInDomains(
		    NSApplicationSupportDirectory, NSUserDomainMask, YES);
		if ([appDirs count] > 0 && app_support_out && app_support_cap > 0) {
			const char *u = [appDirs[0] UTF8String];
			if (u != NULL) snprintf(app_support_out, (size_t)app_support_cap, "%s", u);
		}
		NSArray<NSString *> *cacheDirs = NSSearchPathForDirectoriesInDomains(
		    NSCachesDirectory, NSUserDomainMask, YES);
		if ([cacheDirs count] > 0 && caches_out && caches_cap > 0) {
			const char *u = [cacheDirs[0] UTF8String];
			if (u != NULL) snprintf(caches_out, (size_t)caches_cap, "%s", u);
		}
		NSString *tmp = NSTemporaryDirectory();
		if (tmp != nil && tmp_out && tmp_cap > 0) {
			const char *u = [tmp UTF8String];
			if (u != NULL) snprintf(tmp_out, (size_t)tmp_cap, "%s", u);
		}
	}
}
#endif

#endif
