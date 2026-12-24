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

fn C.setpgid(pid i32, pgid i32) i32
fn C.killpg(pgrp i32, sig i32) i32
fn C.setrlimit(resource i32, rlim &C.rlimit) i32
fn C.getrlimit(resource i32, rlim &C.rlimit) i32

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

// platform_validate_policy performs macOS-specific policy validation.
fn platform_validate_policy(_policy ConfinementPolicy) ! {}

// platform_check_policy_support verifies macOS Seatbelt availability and required paths.
fn platform_check_policy_support(policy ConfinementPolicy, caps ConfinementCapabilities) ! {
	if policy.mandatory && !caps.seatbelt_exec {
		return IError(ConfinementError{
			reason:  .seatbelt_missing
			message: 'vulpi.plugins.confinement: mandatory confinement requires /usr/bin/sandbox-exec on macOS'
		})
	}
	for rule in expand_path_rules(policy) {
		if rule.required && !os.exists(rule.path) {
			return IError(ConfinementError{
				reason:  .rule_path_missing
				path:    rule.path
				message: 'vulpi.plugins.confinement: required confinement path does not exist: "${rule.path}"'
			})
		}
	}
}

// platform_terminate_process_group sends SIGKILL to process group `pgid` on macOS.
fn platform_terminate_process_group(pgid int) ! {
	if C.killpg(i32(pgid), i32(C.SIGKILL)) != 0 {
		err_no := int(C.errno)
		if err_no != C.ESRCH {
			return IError(ConfinementError{
				reason:  .process_group_failed
				err_no:  err_no
				message: 'vulpi.plugins.confinement: killpg(${pgid}) failed: ${os.posix_get_error_msg(err_no)}'
			})
		}
	}
}

// darwin_mark_fds_cloexec marks descriptors >= 3 as `FD_CLOEXEC` up to `RLIMIT_NOFILE`
// without heap allocations so start-error pipes remain open until `execve`.
fn darwin_mark_fds_cloexec() {
	mut rl := C.rlimit{}
	mut max_fd := i32(1024)
	if C.getrlimit(i32(C.RLIMIT_NOFILE), &rl) == 0 && rl.rlim_cur != u64(C.RLIM_INFINITY) {
		if rl.rlim_cur > 65536 {
			max_fd = 65536
		} else {
			max_fd = i32(rl.rlim_cur)
		}
	}
	for fd := i32(3); fd < max_fd; fd++ {
		flags := C.fcntl(fd, C.F_GETFD, 0)
		if flags >= 0 && (flags & C.FD_CLOEXEC) == 0 {
			C.fcntl(fd, C.F_SETFD, flags | C.FD_CLOEXEC)
		}
	}
}

// darwin_clamp_rlimit applies resource limits clamped to current hard limit.
fn darwin_clamp_rlimit(res int, requested u64) ! {
	if requested == 0 {
		return
	}
	mut cur := C.rlimit{}
	if C.getrlimit(i32(res), &cur) != 0 {
		err_no := int(C.errno)
		return IError(ConfinementError{
			reason:  .rlimit_failed
			err_no:  err_no
			message: 'vulpi.plugins.confinement: getrlimit(${res}) failed: ${os.posix_get_error_msg(err_no)}'
		})
	}
	mut target := requested
	if cur.rlim_max != u64(C.RLIM_INFINITY) && target > cur.rlim_max {
		target = cur.rlim_max
	}
	mut next := C.rlimit{
		rlim_cur: target
		rlim_max: target
	}
	if C.setrlimit(i32(res), &next) != 0 {
		err_no := int(C.errno)
		return IError(ConfinementError{
			reason:  .rlimit_failed
			err_no:  err_no
			message: 'vulpi.plugins.confinement: setrlimit(${res}, ${target}) failed: ${os.posix_get_error_msg(err_no)}'
		})
	}
}

// platform_apply_current_process enforces macOS process-group isolation,
// FD_CLOEXEC descriptor sanitation, clamped rlimits, and builds the Seatbelt profile.
fn platform_apply_current_process(policy ConfinementPolicy) !ConfinementReport {
	if policy.mandatory && !os.exists('/usr/bin/sandbox-exec') {
		return IError(ConfinementError{
			reason:  .seatbelt_missing
			message: 'vulpi.plugins.confinement: mandatory confinement requires /usr/bin/sandbox-exec on macOS'
		})
	}
	mut isolated_pgid := 0
	if policy.isolate_process_group {
		if C.setpgid(0, 0) != 0 && int(C.errno) != C.EPERM {
			err_no := int(C.errno)
			return IError(ConfinementError{
				reason:  .process_group_failed
				err_no:  err_no
				message: 'vulpi.plugins.confinement: setpgid failed: ${os.posix_get_error_msg(err_no)}'
			})
		}
		isolated_pgid = os.getpid()
	}
	if policy.close_inherited_fds {
		darwin_mark_fds_cloexec()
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
