module confinement

import os

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include <sys/resource.h>

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

fn C.setpgid(pid i32, pgid i32) int
fn C.killpg(pgrp i32, sig int) int
fn C.setrlimit(resource int, rlim &C.rlimit) int
fn C.getrlimit(resource int, rlim &C.rlimit) int

// platform_capabilities probes macOS Seatbelt (`/usr/bin/sandbox-exec`),
// `FD_CLOEXEC`, process-group isolation, and `setrlimit`.
fn platform_capabilities() ConfinementCapabilities {
	has_seatbelt := os.exists('/usr/bin/sandbox-exec')
	return ConfinementCapabilities{
		os:                     'macos'
		process_groups:         true
		rlimits:                true
		close_range_supported:  true
		seatbelt_exec:          has_seatbelt
		fd_cloexec:             true
		app_container_strategy: 'seatbelt_sandbox_exec+app_sandbox_adr'
	}
}

// platform_terminate_process_group sends SIGKILL to process group `pgid` on macOS.
fn platform_terminate_process_group(pgid int) ! {
	if C.killpg(i32(pgid), C.SIGKILL) != 0 {
		err_no := int(C.errno)
		if err_no != C.ESRCH {
			return error('vulpi.plugins.confinement: killpg(${pgid}) failed: ${os.posix_get_error_msg(err_no)}')
		}
	}
}

// darwin_close_or_cloexec marks descriptors >= 3 as `FD_CLOEXEC` (or closes them
// when `close_all` is true) using `/dev/fd` enumeration.
fn darwin_close_or_cloexec(close_all bool) {
	if entries := os.ls('/dev/fd') {
		for entry in entries {
			fd := entry.int()
			if fd >= 3 {
				if close_all {
					C.close(fd)
				} else {
					C.fcntl(fd, C.F_SETFD, C.FD_CLOEXEC)
				}
			}
		}
		return
	}
	for fd := 3; fd < 1024; fd++ {
		if close_all {
			C.close(fd)
		} else {
			C.fcntl(fd, C.F_SETFD, C.FD_CLOEXEC)
		}
	}
}

// darwin_clamp_rlimit applies resource limits clamped to current hard limit.
fn darwin_clamp_rlimit(res int, requested u64) ! {
	if requested == 0 {
		return
	}
	mut cur := C.rlimit{}
	if C.getrlimit(res, &cur) != 0 {
		return error('vulpi.plugins.confinement: getrlimit(${res}) failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
	mut target := requested
	if cur.rlim_max != u64(C.RLIM_INFINITY) && target > cur.rlim_max {
		target = cur.rlim_max
	}
	mut next := C.rlimit{
		rlim_cur: target
		rlim_max: target
	}
	if C.setrlimit(res, &next) != 0 {
		return error('vulpi.plugins.confinement: setrlimit(${res}, ${target}) failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
}

// platform_apply_current_process enforces macOS process-group isolation,
// FD_CLOEXEC / descriptor cleanup, clamped rlimits, and builds the Seatbelt profile.
fn platform_apply_current_process(policy ConfinementPolicy) !ConfinementReport {
	if policy.mandatory && !os.exists('/usr/bin/sandbox-exec') {
		return error('vulpi.plugins.confinement: mandatory confinement requires /usr/bin/sandbox-exec on macOS')
	}
	mut isolated_pgid := 0
	if policy.isolate_process_group {
		if C.setpgid(0, 0) != 0 && int(C.errno) != C.EPERM {
			return error('vulpi.plugins.confinement: setpgid failed: ${os.posix_get_error_msg(int(C.errno))}')
		}
		isolated_pgid = os.getpid()
	}
	if policy.close_inherited_fds {
		darwin_close_or_cloexec(true)
	} else {
		darwin_close_or_cloexec(false)
	}
	mut enforced_rlimits := false
	if policy.max_memory_bytes > 0 || policy.max_open_files > 0 || policy.max_processes > 0
		|| policy.max_cpu_seconds > 0 {
		mut all_rlimits_ok := true
		for pair in [
			[u64(C.RLIMIT_AS), policy.max_memory_bytes],
			[u64(C.RLIMIT_NOFILE), policy.max_open_files],
			[u64(C.RLIMIT_NPROC), policy.max_processes],
			[u64(C.RLIMIT_CPU), policy.max_cpu_seconds],
		] {
			if pair[1] == 0 {
				continue
			}
			darwin_clamp_rlimit(int(pair[0]), pair[1]) or {
				if policy.mandatory {
					return err
				}
				all_rlimits_ok = false
			}
		}
		enforced_rlimits = all_rlimits_ok
	}
	profile := build_seatbelt_profile(policy)
	return ConfinementReport{
		os:                 'macos'
		enforced_rlimits:   enforced_rlimits
		isolated_pgid:      isolated_pgid
		closed_fds_applied: policy.close_inherited_fds
		seatbelt_profile:   profile
	}
}
