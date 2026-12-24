module confinement

import os

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>

struct C.sock_filter {
mut:
	code u16
	jt   u8
	jf   u8
	k    u32
}

struct C.sock_fprog {
mut:
	len    u16
	filter &C.sock_filter
}

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

struct LandlockPathBeneathAttrPacked {
mut:
	allowed_access u64
	parent_fd      i32
}

struct LandlockNetPortAttr {
mut:
	allowed_access u64
	port           u64
}

// PreparedLandlock holds a pre-built Landlock ruleset FD created in the parent
// process before `fork()`, ready for async-signal-safe enforcement in the child.
pub struct PreparedLandlock {
pub:
	ruleset_fd i32 = -1
	abi        int
	warnings   []string
}

fn C.syscall(number i64, ...voidptr) i64
fn C.prctl(option i32, arg2 u64, arg3 u64, arg4 u64, arg5 u64) i32
fn C.setpgid(pid i32, pgid i32) i32
fn C.killpg(pgrp i32, sig i32) i32
fn C.setrlimit(resource i32, rlim &C.rlimit) i32
fn C.getrlimit(resource i32, rlim &C.rlimit) i32

const nr_landlock_create_ruleset = i64(444)
const nr_landlock_add_rule = i64(445)
const nr_landlock_restrict_self = i64(446)
const nr_close_range = i64(436)
const close_range_cloexec = u64(4)

const nr_io_uring_setup = u32(425)
const nr_fchmodat2 = u32(452)
const nr_setxattrat = u32(463)
const nr_getxattrat = u32(464)
const nr_listxattrat = u32(465)
const nr_removexattrat = u32(466)
const nr_file_setattr = u32(469)

const landlock_create_ruleset_version = u32(1)
const landlock_rule_path_beneath = u32(1)
const landlock_rule_net_port = u32(2)

const landlock_fs_execute = u64(1) << 0
const landlock_fs_write_file = u64(1) << 1
const landlock_fs_read_file = u64(1) << 2
const landlock_fs_read_dir = u64(1) << 3
const landlock_fs_remove_dir = u64(1) << 4
const landlock_fs_remove_file = u64(1) << 5
const landlock_fs_make_char = u64(1) << 6
const landlock_fs_make_dir = u64(1) << 7
const landlock_fs_make_reg = u64(1) << 8
const landlock_fs_make_sock = u64(1) << 9
const landlock_fs_make_fifo = u64(1) << 10
const landlock_fs_make_block = u64(1) << 11
const landlock_fs_make_sym = u64(1) << 12
const landlock_fs_refer = u64(1) << 13
const landlock_fs_truncate = u64(1) << 14
const landlock_fs_ioctl_dev = u64(1) << 15
const landlock_fs_resolve_unix = u64(1) << 16

const landlock_net_bind_tcp = u64(1) << 0
const landlock_net_connect_tcp = u64(1) << 1
const landlock_scope_abstract_unix_socket = u64(1) << 0
const landlock_scope_signal = u64(1) << 1

const bpf_ld = u16(0x00)
const bpf_jmp = u16(0x05)
const bpf_ret = u16(0x06)
const bpf_w = u16(0x00)
const bpf_abs = u16(0x20)
const bpf_jeq = u16(0x10)
const bpf_jge = u16(0x30)
const bpf_k = u16(0x00)

const seccomp_ret_kill_process = u32(0x80000000)
const seccomp_ret_errno = u32(0x00050000)
const seccomp_ret_allow = u32(0x7fff0000)

const seccomp_data_nr_offset = u32(0)
const seccomp_data_arch_offset = u32(4)
const seccomp_data_arg0_lo_offset = u32(16)

// detect_landlock_abi probes the kernel's highest supported Landlock ABI.
fn detect_landlock_abi() int {
	ver := C.syscall(nr_landlock_create_ruleset, unsafe { nil }, u64(0), u64(landlock_create_ruleset_version))
	if ver < 0 {
		return 0
	}
	return int(ver)
}

// seccomp_audit_arch returns the Linux `AUDIT_ARCH_*` constant for verified
// host CPU architectures (x86_64 and aarch64), or `0` on unsupported architectures.
fn seccomp_audit_arch() u32 {
	return $if amd64 {
		u32(C.AUDIT_ARCH_X86_64)
	} $else $if arm64 {
		u32(C.AUDIT_ARCH_AARCH64)
	} $else {
		u32(0)
	}
}

// validate_seccomp_arch fails closed when the target audit architecture is unsupported.
fn validate_seccomp_arch(arch u32) ! {
	if arch == 0 {
		return IError(ConfinementError{
			reason:  .seccomp_unsupported
			message: 'vulpi.plugins.confinement: seccomp-bpf is unsupported on this CPU architecture (supported Linux architectures: x86_64, aarch64)'
		})
	}
}

// detect_seccomp_support_for_arch reports whether seccomp mode filtering is
// supported for `arch` on the current kernel.
fn detect_seccomp_support_for_arch(arch u32) bool {
	if arch == 0 {
		return false
	}
	res := C.prctl(i32(C.PR_GET_SECCOMP), 0, 0, 0, 0)
	return res >= 0
}

// detect_seccomp_support reports whether seccomp mode filtering is supported.
fn detect_seccomp_support() bool {
	return detect_seccomp_support_for_arch(seccomp_audit_arch())
}

// platform_validate_policy enforces Linux-specific policy invariants, including
// rejecting unsupported CPU architectures instead of omitting the seccomp arch check.
fn platform_validate_policy(policy ConfinementPolicy) ! {
	uses_seccomp := policy.mandatory || policy.strict_seccomp || policy.deny_ptrace
		|| policy.deny_raw_sockets || policy.deny_unix_sockets || !policy.allow_network
		|| policy.extra_denied_syscalls.len > 0
	if uses_seccomp {
		validate_seccomp_arch(seccomp_audit_arch())!
	}
}

// platform_capabilities reports Linux Landlock, Seccomp-BPF, pgid, rlimits,
// and close_range availability.
fn platform_capabilities() ConfinementCapabilities {
	abi := detect_landlock_abi()
	return ConfinementCapabilities{
		os:                    'linux'
		landlock_abi:          abi
		landlock_fs:           abi >= 1
		landlock_net:          abi >= 4
		landlock_scope:        abi >= 6
		seccomp_bpf:           detect_seccomp_support()
		process_groups:        true
		rlimits:               true
		close_range_supported: true
		fd_cloexec:            true
	}
}

// platform_check_policy_support verifies Linux Landlock/Seccomp availability
// and checks that required paths exist.
fn platform_check_policy_support(policy ConfinementPolicy, caps ConfinementCapabilities) ! {
	if policy.mandatory {
		if !caps.landlock_fs {
			return IError(ConfinementError{
				reason:  .landlock_unsupported
				message: 'vulpi.plugins.confinement: mandatory confinement requires Linux Landlock ABI >= 1 (kernel returned ABI ${caps.landlock_abi})'
			})
		}
		if !caps.seccomp_bpf {
			return IError(ConfinementError{
				reason:  .seccomp_unsupported
				message: 'vulpi.plugins.confinement: mandatory confinement requires Linux Seccomp-BPF support'
			})
		}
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

// platform_terminate_process_group sends SIGKILL to process group `pgid`.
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

fn mark_fd_cloexec(fd i32) {
	flags := C.fcntl(fd, C.F_GETFD, 0)
	if flags >= 0 && (flags & C.FD_CLOEXEC) == 0 {
		C.fcntl(fd, C.F_SETFD, flags | C.FD_CLOEXEC)
	}
}

// mark_fds_cloexec_fallback marks all open descriptors >= `start_fd` with
// `FD_CLOEXEC` using async-signal-safe `/proc/self/fd` `getdents64` enumeration
// (zero heap allocations) or an `RLIMIT_NOFILE` `fcntl` loop fallback.
fn mark_fds_cloexec_fallback(start_fd i32) ! {
	proc_fd := C.open(c'/proc/self/fd', C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)
	if proc_fd >= 0 {
		mut dbuf := [2048]u8{}
		for {
			nread := C.syscall(i64(C.SYS_getdents64), i64(proc_fd), voidptr(&dbuf[0]), u64(2048))
			if nread <= 0 {
				break
			}
			mut pos := i64(0)
			for pos < nread {
				mut reclen := u16(0)
				unsafe {
					C.memcpy(&reclen, &dbuf[pos + 16], 2)
				}
				if reclen == 0 {
					break
				}
				mut fd := i32(0)
				mut valid := true
				mut idx := pos + 19
				if dbuf[idx] < `0` || dbuf[idx] > `9` {
					valid = false
				}
				for valid && idx < pos + i64(reclen) && dbuf[idx] != 0 {
					ch := dbuf[idx]
					if ch < `0` || ch > `9` {
						valid = false
						break
					}
					if fd > 10000000 {
						valid = false
						break
					}
					fd = fd * 10 + i32(ch - `0`)
					idx++
				}
				if valid && fd >= start_fd && fd != proc_fd {
					mark_fd_cloexec(fd)
				}
				pos += i64(reclen)
			}
		}
		C.close(proc_fd)
		return
	}
	mut rl := C.rlimit{}
	mut max_fd := i32(1024)
	if C.getrlimit(i32(C.RLIMIT_NOFILE), &rl) == 0 && rl.rlim_cur != u64(C.RLIM_INFINITY) {
		if rl.rlim_cur > 65536 {
			max_fd = 65536
		} else {
			max_fd = i32(rl.rlim_cur)
		}
	}
	for fd := start_fd; fd < max_fd; fd++ {
		mark_fd_cloexec(fd)
	}
}

// close_inherited_fds marks fds >= 3 with `CLOSE_RANGE_CLOEXEC` and falls back
// on ANY error (`ENOSYS`, `EINVAL`, `EPERM`, etc.) to `/proc/self/fd` or
// `fcntl(F_SETFD, FD_CLOEXEC)` loop so start-error pipes remain open until `execve`.
fn close_inherited_fds() ! {
	if C.syscall(nr_close_range, u64(3), u64(0xffffffff), close_range_cloexec) == 0 {
		return
	}
	mark_fds_cloexec_fallback(3)!
}

// apply_clamp_rlimit clamps resource `res` without exceeding current hard limit.
fn apply_clamp_rlimit(res int, requested u64) ! {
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

// build_seccomp_filter constructs the Linux Seccomp-BPF filter program for `policy`.
// Returns an empty slice on unsupported CPU architectures so callers never install
// a filter without an architecture check.
pub fn build_seccomp_filter(policy ConfinementPolicy) []SeccompInstruction {
	return build_seccomp_filter_for_arch(policy, seccomp_audit_arch()) or {
		return []SeccompInstruction{}
	}
}

// build_seccomp_filter_for_arch constructs the Linux Seccomp-BPF filter program
// for `policy` pinned to `arch`, failing closed when `arch == 0`.
fn build_seccomp_filter_for_arch(policy ConfinementPolicy, arch u32) ![]SeccompInstruction {
	validate_seccomp_arch(arch)!

	mut blocked_syscalls := []u32{}
	if policy.deny_ptrace {
		blocked_syscalls << u32(C.SYS_ptrace)
		blocked_syscalls << u32(C.SYS_process_vm_readv)
		blocked_syscalls << u32(C.SYS_process_vm_writev)
	}
	blocked_syscalls << [
		u32(C.SYS_kexec_load),
		u32(C.SYS_mount),
		u32(C.SYS_umount2),
		u32(C.SYS_pivot_root),
		u32(C.SYS_reboot),
		u32(C.SYS_swapon),
		u32(C.SYS_swapoff),
		u32(C.SYS_init_module),
		u32(C.SYS_finit_module),
		u32(C.SYS_delete_module),
		u32(C.SYS_bpf),
		u32(C.SYS_userfaultfd),
	]
	mut enosys_syscalls := []u32{}
	if policy.strict_seccomp {
		blocked_syscalls << [
			u32(C.SYS_fchmodat),
			nr_fchmodat2,
			u32(C.SYS_fchownat),
			u32(C.SYS_utimensat),
			u32(C.SYS_setxattr),
			u32(C.SYS_lsetxattr),
			u32(C.SYS_removexattr),
			u32(C.SYS_lremovexattr),
			nr_setxattrat,
			nr_removexattrat,
			nr_file_setattr,
			u32(C.SYS_truncate),
			u32(C.SYS_getxattr),
			u32(C.SYS_lgetxattr),
			u32(C.SYS_listxattr),
			u32(C.SYS_llistxattr),
			nr_getxattrat,
			nr_listxattrat,
			u32(C.SYS_inotify_add_watch),
			u32(C.SYS_fanotify_init),
			u32(C.SYS_shmget),
			u32(C.SYS_shmat),
			u32(C.SYS_shmctl),
			u32(C.SYS_msgget),
			u32(C.SYS_msgsnd),
			u32(C.SYS_msgrcv),
			u32(C.SYS_msgctl),
			u32(C.SYS_semget),
			u32(C.SYS_semop),
			u32(C.SYS_semtimedop),
			u32(C.SYS_semctl),
			u32(C.SYS_mq_open),
			u32(C.SYS_mq_unlink),
			u32(C.SYS_add_key),
			u32(C.SYS_request_key),
			u32(C.SYS_keyctl),
			u32(C.SYS_setsid),
			u32(C.SYS_setpgid),
		]
		$if amd64 {
			blocked_syscalls << [
				u32(C.SYS_chmod),
				u32(C.SYS_chown),
				u32(C.SYS_lchown),
				u32(C.SYS_utime),
				u32(C.SYS_utimes),
				u32(C.SYS_futimesat),
			]
		}
		enosys_syscalls << nr_io_uring_setup
	}

	// Use an explicit allowlist of socket domains whenever any socket
	// restriction is active (no network, deny raw sockets, strict seccomp, or
	// deny unix sockets). All unlisted families (AF_SMC, AF_VSOCK, AF_PACKET, etc.)
	// return EPERM while preserving socketpair(AF_UNIX, ...).
	restrict_sockets := !policy.allow_network || policy.deny_raw_sockets
		|| policy.strict_seccomp || policy.deny_unix_sockets
	mut allowed_domains := []u32{}
	if restrict_sockets {
		if !policy.strict_seccomp && !policy.deny_unix_sockets {
			allowed_domains << u32(C.AF_UNIX)
		}
		if policy.allow_network {
			allowed_domains << u32(C.AF_INET)
			allowed_domains << u32(C.AF_INET6)
			if !policy.strict_seccomp {
				allowed_domains << u32(C.AF_NETLINK)
			}
		}
		if allowed_domains.len == 0 {
			blocked_syscalls << u32(C.SYS_socket)
		}
	}

	mut prog := []SeccompInstruction{cap: 96 + policy.extra_denied_syscalls.len * 2}
	// 1. Validate architecture unconditionally (fail closed on mismatch).
	prog << SeccompInstruction{
		code: bpf_ld | bpf_w | bpf_abs
		k:    seccomp_data_arch_offset
	}
	prog << SeccompInstruction{
		code: bpf_jmp | bpf_jeq | bpf_k
		jt:   1
		jf:   0
		k:    arch
	}
	prog << SeccompInstruction{
		code: bpf_ret | bpf_k
		k:    seccomp_ret_kill_process
	}

	// 2. Load syscall number.
	prog << SeccompInstruction{
		code: bpf_ld | bpf_w | bpf_abs
		k:    seccomp_data_nr_offset
	}
	$if amd64 {
		// Reject x32 ABI syscall numbers (nr >= 0x40000000) on x86_64.
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jge | bpf_k
			jt:   0
			jf:   1
			k:    u32(0x40000000)
		}
		prog << SeccompInstruction{
			code: bpf_ret | bpf_k
			k:    seccomp_ret_kill_process
		}
	}

	// 2b. Caller-supplied extra_denied_syscalls with per-rule custom errno.
	// Emitted inline before default blocked_syscalls so user errno overrides apply
	// and fixed jump offsets below remain invariant.
	for sc in policy.extra_denied_syscalls {
		if sc.syscall_nr < 0 {
			continue
		}
		eff_errno := if sc.err_no > 0 { u32(sc.err_no) } else { u32(C.EPERM) }
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jeq | bpf_k
			jt:   0
			jf:   1
			k:    u32(sc.syscall_nr)
		}
		prog << SeccompInstruction{
			code: bpf_ret | bpf_k
			k:    seccomp_ret_errno | eff_errno
		}
	}

	// Calculate offset of terminal return statements at the tail.
	socket_guard_len := if restrict_sockets && allowed_domains.len > 0 {
		3 + allowed_domains.len
	} else {
		0
	}
	prlimit_guard_len := if policy.strict_seccomp { 3 } else { 0 }
	for i, nr in blocked_syscalls {
		rem_blocked := blocked_syscalls.len - 1 - i
		dist_to_deny := u8(rem_blocked + enosys_syscalls.len + socket_guard_len +
			prlimit_guard_len + 1)
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jeq | bpf_k
			jt:   dist_to_deny
			jf:   0
			k:    nr
		}
	}
	for i, nr in enosys_syscalls {
		rem_enosys := enosys_syscalls.len - 1 - i
		dist_to_enosys := u8(rem_enosys + socket_guard_len + prlimit_guard_len + 2)
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jeq | bpf_k
			jt:   dist_to_enosys
			jf:   0
			k:    nr
		}
	}

	// 3. Optional SYS_socket domain allowlist checks.
	if restrict_sockets && allowed_domains.len > 0 {
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jeq | bpf_k
			jt:   0
			jf:   u8(2 + allowed_domains.len)
			k:    u32(C.SYS_socket)
		}
		prog << SeccompInstruction{
			code: bpf_ld | bpf_w | bpf_abs
			k:    seccomp_data_arg0_lo_offset
		}
		for i, dom in allowed_domains {
			rem_dom := allowed_domains.len - 1 - i
			prog << SeccompInstruction{
				code: bpf_jmp | bpf_jeq | bpf_k
				jt:   u8(rem_dom + 1 + prlimit_guard_len)
				jf:   0
				k:    dom
			}
		}
		prog << SeccompInstruction{
			code: bpf_ret | bpf_k
			k:    seccomp_ret_errno | u32(C.EPERM)
		}
	}

	// 4. Optional SYS_prlimit64 guard: permit only pid == 0 (self).
	if policy.strict_seccomp {
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jeq | bpf_k
			jt:   0
			jf:   2
			k:    u32(C.SYS_prlimit64)
		}
		prog << SeccompInstruction{
			code: bpf_ld | bpf_w | bpf_abs
			k:    seccomp_data_arg0_lo_offset
		}
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jeq | bpf_k
			jt:   0
			jf:   1
			k:    u32(0)
		}
	}

	// Allow & Deny terminal statements.
	prog << SeccompInstruction{
		code: bpf_ret | bpf_k
		k:    seccomp_ret_allow
	}
	prog << SeccompInstruction{
		code: bpf_ret | bpf_k
		k:    seccomp_ret_errno | u32(C.EPERM)
	}
	if enosys_syscalls.len > 0 {
		prog << SeccompInstruction{
			code: bpf_ret | bpf_k
			k:    seccomp_ret_errno | u32(C.ENOSYS)
		}
	}
	return prog
}

// prepare_seccomp_c_filter constructs the flat `C.sock_filter` array in the
// parent process so the child can install it with zero heap allocations.
pub fn prepare_seccomp_c_filter(policy ConfinementPolicy) []C.sock_filter {
	insns := build_seccomp_filter(policy)
	mut c_insns := []C.sock_filter{len: insns.len}
	for i, ins in insns {
		c_insns[i] = C.sock_filter{
			code: ins.code
			jt:   ins.jt
			jf:   ins.jf
			k:    ins.k
		}
	}
	return c_insns
}

// enforce_seccomp_noalloc installs a pre-built Seccomp-BPF filter array using
// strictly async-signal-safe syscalls with zero V heap allocations.
pub fn enforce_seccomp_noalloc(insns &C.sock_filter, count i32) i32 {
	if count <= 0 || isnil(insns) {
		return 0
	}
	mut prog := unsafe {
		C.sock_fprog{
			len:    u16(count)
			filter: insns
		}
	}
	if C.prctl(i32(C.PR_SET_NO_NEW_PRIVS), 1, 0, 0, 0) != 0 {
		return i32(C.errno)
	}
	if C.prctl(i32(C.PR_SET_SECCOMP), u64(C.SECCOMP_MODE_FILTER), u64(voidptr(&prog)),
		0, 0) != 0 {
		return i32(C.errno)
	}
	return 0
}

// landlock_rights_to_mask converts `LandlockRights` flags into a Landlock FS access bitmask.
pub fn landlock_rights_to_mask(r LandlockRights) u64 {
	mut mask := u64(0)
	if r.execute {
		mask |= landlock_fs_execute
	}
	if r.write_file {
		mask |= landlock_fs_write_file
	}
	if r.read_file {
		mask |= landlock_fs_read_file
	}
	if r.read_dir {
		mask |= landlock_fs_read_dir
	}
	if r.remove_dir {
		mask |= landlock_fs_remove_dir
	}
	if r.remove_file {
		mask |= landlock_fs_remove_file
	}
	if r.make_char {
		mask |= landlock_fs_make_char
	}
	if r.make_dir {
		mask |= landlock_fs_make_dir
	}
	if r.make_reg {
		mask |= landlock_fs_make_reg
	}
	if r.make_sock {
		mask |= landlock_fs_make_sock
	}
	if r.make_fifo {
		mask |= landlock_fs_make_fifo
	}
	if r.make_block {
		mask |= landlock_fs_make_block
	}
	if r.make_sym {
		mask |= landlock_fs_make_sym
	}
	if r.refer {
		mask |= landlock_fs_refer
	}
	if r.truncate {
		mask |= landlock_fs_truncate
	}
	if r.ioctl_dev {
		mask |= landlock_fs_ioctl_dev
	}
	if r.resolve_unix {
		mask |= landlock_fs_resolve_unix
	}
	return mask
}

// landlock_fs_mask_for_abi returns the supported FS access mask for `abi`.
fn landlock_fs_mask_for_abi(abi int) u64 {
	mut mask := landlock_fs_execute | landlock_fs_write_file | landlock_fs_read_file | landlock_fs_read_dir | landlock_fs_remove_dir | landlock_fs_remove_file | landlock_fs_make_char | landlock_fs_make_dir | landlock_fs_make_reg | landlock_fs_make_sock | landlock_fs_make_fifo | landlock_fs_make_block | landlock_fs_make_sym
	if abi >= 2 {
		mask |= landlock_fs_refer
	}
	if abi >= 3 {
		mask |= landlock_fs_truncate
	}
	if abi >= 5 {
		mask |= landlock_fs_ioctl_dev
	}
	if abi >= 9 {
		mask |= landlock_fs_resolve_unix
	}
	return mask
}

// landlock_dir_only_rights lists FS flags valid only on directories.
const landlock_dir_only_mask = landlock_fs_read_dir | landlock_fs_remove_dir | landlock_fs_remove_file | landlock_fs_make_char | landlock_fs_make_dir | landlock_fs_make_reg | landlock_fs_make_sock | landlock_fs_make_fifo | landlock_fs_make_block | landlock_fs_make_sym | landlock_fs_refer | landlock_fs_resolve_unix

// add_landlock_path_rule opens `path` with O_PATH and registers `rights`.
fn add_landlock_path_rule(ruleset_fd i32, path string, rights u64, abi int) ! {
	if !os.exists(path) {
		return IError(ConfinementError{
			reason:  .rule_path_missing
			path:    path
			err_no:  C.ENOENT
			message: 'vulpi.plugins.confinement: landlock rule path does not exist: "${path}"'
		})
	}
	fd := C.open(&char(path.str), C.O_PATH | C.O_CLOEXEC)
	if fd < 0 {
		err_no := int(C.errno)
		reason := if err_no == C.ENOENT || err_no == C.ENOTDIR {
			ConfinementFailureReason.rule_path_missing
		} else {
			ConfinementFailureReason.landlock_unsupported
		}
		return IError(ConfinementError{
			reason:  reason
			path:    path
			err_no:  err_no
			message: 'vulpi.plugins.confinement: cannot open "${path}" for landlock: ${os.posix_get_error_msg(err_no)}'
		})
	}
	defer { C.close(fd) }
	is_dir := os.is_dir(path)
	mut effective := rights & landlock_fs_mask_for_abi(abi)
	if !is_dir {
		effective &= ~landlock_dir_only_mask
	}
	if effective == 0 {
		return
	}
	mut attr := [3]u32{}
	// Pack u64 allowed_access + s32 parent_fd into 12-byte packed layout!
	unsafe {
		mut p := &u64(&attr[0])
		*p = effective
		mut fd_ptr := &i32(&attr[2])
		*fd_ptr = i32(fd)
	}
	if C.syscall(nr_landlock_add_rule, i64(ruleset_fd), i64(landlock_rule_path_beneath),
		voidptr(&attr[0]), u64(0)) != 0 {
		err_no := int(C.errno)
		return IError(ConfinementError{
			reason:  .landlock_unsupported
			path:    path
			err_no:  err_no
			message: 'vulpi.plugins.confinement: landlock_add_rule failed for "${path}": ${os.posix_get_error_msg(err_no)}'
		})
	}
}

// prepare_landlock_ruleset creates and populates a Landlock ruleset FD in the
// parent process before `fork()` so the child only calls `landlock_restrict_self`.
pub fn prepare_landlock_ruleset(policy ConfinementPolicy) !PreparedLandlock {
	abi := detect_landlock_abi()
	if abi < 1 {
		if policy.mandatory {
			return IError(ConfinementError{
				reason:  .landlock_unsupported
				message: 'vulpi.plugins.confinement: mandatory confinement requires Landlock ABI >= 1 (kernel returned ABI ${abi})'
			})
		}
		return PreparedLandlock{
			ruleset_fd: -1
			abi:        abi
			warnings:   ['Landlock is unsupported by this Linux kernel']
		}
	}
	fs_mask := landlock_fs_mask_for_abi(abi)
	mut net_mask := u64(0)
	if abi >= 4 && (!policy.allow_network || policy.allowed_tcp_ports.len > 0) {
		net_mask = landlock_net_bind_tcp | landlock_net_connect_tcp
	}
	mut scope_mask := u64(0)
	if abi >= 6 && policy.isolate_ipc {
		scope_mask = landlock_scope_abstract_unix_socket | landlock_scope_signal
	}
	mut attr := [3]u64{}
	attr[0] = if policy.isolate_ipc { fs_mask } else { fs_mask & ~landlock_fs_resolve_unix }
	attr[1] = net_mask
	attr[2] = scope_mask
	attr_size := if abi >= 6 {
		u64(24)
	} else if abi >= 4 {
		u64(16)
	} else {
		u64(8)
	}
	ruleset_fd := i32(C.syscall(nr_landlock_create_ruleset, voidptr(&attr[0]), attr_size,
		u64(0)))
	if ruleset_fd < 0 {
		err_no := int(C.errno)
		if policy.mandatory {
			return IError(ConfinementError{
				reason:  .landlock_unsupported
				err_no:  err_no
				message: 'vulpi.plugins.confinement: landlock_create_ruleset failed: ${os.posix_get_error_msg(err_no)}'
			})
		}
		return PreparedLandlock{
			ruleset_fd: -1
			abi:        abi
			warnings:   ['landlock_create_ruleset failed: ${os.posix_get_error_msg(err_no)}']
		}
	}
	mark_fd_cloexec(ruleset_fd)

	mut warnings := []string{}
	for rule in expand_path_rules(policy) {
		rights_mask := landlock_rights_to_mask(rule.rights)
		add_landlock_path_rule(ruleset_fd, rule.path, rights_mask, abi) or {
			if rule.required {
				C.close(ruleset_fd)
				return err
			}
			warnings << err.msg()
		}
	}
	if abi >= 4 && policy.allow_network && policy.allowed_tcp_ports.len > 0 {
		for port in policy.allowed_tcp_ports {
			mut net_attr := LandlockNetPortAttr{
				allowed_access: landlock_net_connect_tcp | landlock_net_bind_tcp
				port:           u64(port)
			}
			if C.syscall(nr_landlock_add_rule, i64(ruleset_fd), i64(landlock_rule_net_port),
				voidptr(&net_attr), u64(0)) != 0 {
				err_no := int(C.errno)
				if policy.mandatory {
					C.close(ruleset_fd)
					return IError(ConfinementError{
						reason:  .landlock_unsupported
						err_no:  err_no
						message: 'vulpi.plugins.confinement: landlock_add_rule(net_port:${port}) failed: ${os.posix_get_error_msg(err_no)}'
					})
				}
				warnings << 'landlock_add_rule(net_port:${port}) failed: ${os.posix_get_error_msg(err_no)}'
			}
		}
	}

	return PreparedLandlock{
		ruleset_fd: ruleset_fd
		abi:        abi
		warnings:   warnings
	}
}

// close_landlock_ruleset closes a pre-built Landlock ruleset FD in the parent after `fork()`.
pub fn close_landlock_ruleset(ruleset_fd i32) {
	if ruleset_fd >= 0 {
		C.close(ruleset_fd)
	}
}

// enforce_landlock_ruleset_noalloc restricts the calling process using a pre-built
// Landlock ruleset FD with zero V heap allocations (returns 0 or POSIX errno).
pub fn enforce_landlock_ruleset_noalloc(ruleset_fd i32) i32 {
	if ruleset_fd < 0 {
		return 0
	}
	if C.prctl(i32(C.PR_SET_NO_NEW_PRIVS), 1, 0, 0, 0) != 0 {
		return i32(C.errno)
	}
	if C.syscall(nr_landlock_restrict_self, i64(ruleset_fd), u64(0)) != 0 {
		return i32(C.errno)
	}
	return 0
}

// apply_landlock enforces Landlock filesystem/network/scope confinement.
fn apply_landlock(policy ConfinementPolicy, _abi int) ! {
	prep := prepare_landlock_ruleset(policy)!
	if prep.ruleset_fd < 0 {
		if policy.mandatory {
			return IError(ConfinementError{
				reason:  .landlock_unsupported
				message: 'vulpi.plugins.confinement: Landlock is unsupported by this Linux kernel'
			})
		}
		return
	}
	defer { close_landlock_ruleset(prep.ruleset_fd) }
	for w in prep.warnings {
		eprintln('vulpi.plugins.confinement: warning: ${w}')
	}
	rc := enforce_landlock_ruleset_noalloc(prep.ruleset_fd)
	if rc != 0 {
		return IError(ConfinementError{
			reason:  .landlock_unsupported
			err_no:  int(rc)
			message: 'vulpi.plugins.confinement: landlock_restrict_self failed: ${os.posix_get_error_msg(int(rc))}'
		})
	}
}

// apply_seccomp installs the BPF filter on the calling thread/process.
fn apply_seccomp(policy ConfinementPolicy) ! {
	insns := build_seccomp_filter_for_arch(policy, seccomp_audit_arch())!
	if insns.len == 0 {
		return IError(ConfinementError{
			reason:  .seccomp_unsupported
			message: 'vulpi.plugins.confinement: empty seccomp-bpf filter program'
		})
	}
	mut c_insns := []C.sock_filter{len: insns.len}
	for i, ins in insns {
		c_insns[i] = C.sock_filter{
			code: ins.code
			jt:   ins.jt
			jf:   ins.jf
			k:    ins.k
		}
	}
	rc := enforce_seccomp_noalloc(unsafe { &C.sock_filter(c_insns.data) }, i32(c_insns.len))
	if rc != 0 {
		return IError(ConfinementError{
			reason:  .seccomp_unsupported
			err_no:  int(rc)
			message: 'vulpi.plugins.confinement: PR_SET_SECCOMP failed: ${os.posix_get_error_msg(int(rc))}'
		})
	}
}

// platform_apply_current_process enforces all requested Linux primitives fail-closed.
fn platform_apply_current_process(policy ConfinementPolicy) !ConfinementReport {
	mut isolated_pgid := 0
	if policy.isolate_process_group {
		if C.setpgid(0, 0) != 0 {
			err_no := int(C.errno)
			// Session leaders already own their process group; EPERM on setsid/session leader is ok.
			if err_no != C.EPERM {
				return IError(ConfinementError{
					reason:  .process_group_failed
					err_no:  err_no
					message: 'vulpi.plugins.confinement: setpgid failed: ${os.posix_get_error_msg(err_no)}'
				})
			}
		}
		isolated_pgid = os.getpid()
	}

	mut closed_fds := false
	if policy.close_inherited_fds {
		mut fds_ok := true
		close_inherited_fds() or {
			if policy.mandatory {
				return err
			}
			fds_ok = false
		}
		closed_fds = fds_ok
	}

	mut enforced_rlimits := false
	if policy.max_memory_bytes > 0 || policy.max_data_bytes > 0 || policy.max_open_files > 0
		|| policy.max_processes > 0 || policy.max_cpu_seconds > 0 {
		mut all_rlimits_ok := true
		for pair in [
			[u64(C.RLIMIT_AS), policy.max_memory_bytes],
			[u64(C.RLIMIT_DATA), policy.max_data_bytes],
			[u64(C.RLIMIT_NOFILE), policy.max_open_files],
			[u64(C.RLIMIT_NPROC), policy.max_processes],
			[u64(C.RLIMIT_CPU), policy.max_cpu_seconds],
		] {
			if pair[1] == 0 {
				continue
			}
			apply_clamp_rlimit(int(pair[0]), pair[1]) or {
				if policy.mandatory {
					return err
				}
				all_rlimits_ok = false
			}
		}
		enforced_rlimits = all_rlimits_ok
	}

	abi := detect_landlock_abi()
	mut enforced_landlock := false
	if abi >= 1 {
		mut ll_ok := true
		apply_landlock(policy, abi) or {
			if policy.mandatory {
				return err
			}
			ll_ok = false
		}
		enforced_landlock = ll_ok
	} else if policy.mandatory {
		return IError(ConfinementError{
			reason:  .landlock_unsupported
			message: 'vulpi.plugins.confinement: mandatory confinement requires Landlock ABI >= 1 (kernel returned ABI ${abi})'
		})
	}

	mut enforced_seccomp := false
	if detect_seccomp_support() {
		mut sc_ok := true
		apply_seccomp(policy) or {
			if policy.mandatory {
				return err
			}
			sc_ok = false
		}
		enforced_seccomp = sc_ok
	} else if policy.mandatory {
		return IError(ConfinementError{
			reason:  .seccomp_unsupported
			message: 'vulpi.plugins.confinement: mandatory confinement requires Seccomp-BPF support'
		})
	}

	return ConfinementReport{
		os:                 'linux'
		enforced_landlock:  enforced_landlock
		landlock_abi:       abi
		enforced_seccomp:   enforced_seccomp
		enforced_rlimits:   enforced_rlimits
		isolated_pgid:      isolated_pgid
		closed_fds_applied: closed_fds
	}
}
