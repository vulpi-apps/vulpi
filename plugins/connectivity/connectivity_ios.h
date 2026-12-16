#ifndef VULPI_CONNECTIVITY_IOS_H
#define VULPI_CONNECTIVITY_IOS_H

#if defined(__APPLE__)
#import <Network/Network.h>
#include <dispatch/dispatch.h>

// Returns: -1=timeout/unavailable, 0=offline, 1=wifi, 2=cellular, 3=ethernet, 4=other.
static inline int vulpi_connectivity_ios_query(void) {
	nw_path_monitor_t monitor = nw_path_monitor_create();
	if (monitor == NULL) {
		return -1;
	}
	dispatch_queue_t q = dispatch_queue_create("dev.vulpi.connectivity.probe", DISPATCH_QUEUE_SERIAL);
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	__block int result = -1;
	nw_path_monitor_set_queue(monitor, q);
	nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
		nw_path_status_t status = nw_path_get_status(path);
		if (status == nw_path_status_satisfied || status == nw_path_status_satisfiable) {
			if (nw_path_uses_interface_type(path, nw_interface_type_wifi)) {
				result = 1;
			} else if (nw_path_uses_interface_type(path, nw_interface_type_cellular)) {
				result = 2;
			} else if (nw_path_uses_interface_type(path, nw_interface_type_wired)) {
				result = 3;
			} else {
				result = 4;
			}
		} else {
			result = 0;
		}
		dispatch_semaphore_signal(sem);
	});
	nw_path_monitor_start(monitor);
	dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC));
	if (dispatch_semaphore_wait(sem, deadline) != 0) {
		result = -1;
	}
	nw_path_monitor_cancel(monitor);
	nw_release(monitor);
	dispatch_release(sem);
	dispatch_release(q);
	return result;
}
#endif

#endif
