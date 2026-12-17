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

fn C.syscall(number i64, ...voidptr) i64
fn C.prctl(option int, arg2 u64, arg3 u64, arg4 u64, arg5 u64) int
fn C.setpgid(pid i32, pgid i32) int
fn C.killpg(pgrp i32, sig int) int
fn C.setrlimit(resource int, rlim &C.rlimit) int
fn C.getrlimit(resource int, rlim &C.rlimit) int

const nr_landlock_create_ruleset = i64(444)
const nr_landlock_add_rule = i64(445)
const nr_landlock_restrict_self = i64(446)
const nr_close_range = i64(436)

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

// detect_seccomp_support reports whether seccomp mode filtering is supported.
fn detect_seccomp_support() bool {
	res := C.prctl(u64(C.PR_GET_SECCOMP), 0, 0, 0, 0)
	return res >= 0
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

// platform_terminate_process_group sends SIGKILL to process group `pgid`.
fn platform_terminate_process_group(pgid int) ! {
	if C.killpg(i32(pgid), C.SIGKILL) != 0 {
		err_no := int(C.errno)
		if err_no != C.ESRCH {
			return error('vulpi.plugins.confinement: killpg(${pgid}) failed: ${os.posix_get_error_msg(err_no)}')
		}
	}
}

// close_inherited_fds closes fds >= 3 via `close_range(3, ~0U, 0)` with a safe
// `/proc/self/fd` fallback when running on older kernels returning `ENOSYS`.
fn close_inherited_fds() ! {
	if C.syscall(nr_close_range, u64(3), u64(0xffffffff), u64(0)) == 0 {
		return
	}
	err_no := int(C.errno)
	if err_no != C.ENOSYS {
		return error('vulpi.plugins.confinement: close_range failed: ${os.posix_get_error_msg(err_no)}')
	}
	// Fallback: inspect open descriptor entries in /proc/self/fd and mark CLOEXEC or close >= 3.
	if entries := os.ls('/proc/self/fd') {
		for entry in entries {
			fd := entry.int()
			if fd >= 3 {
				C.close(fd)
			}
		}
		return
	}
	for fd := 3; fd < 1024; fd++ {
		C.close(fd)
	}
}

// apply_clamp_rlimit clamps resource `res` without exceeding current hard limit.
fn apply_clamp_rlimit(res int, requested u64) ! {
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

// build_seccomp_filter constructs the Linux Seccomp-BPF filter program for `policy`.
pub fn build_seccomp_filter(policy ConfinementPolicy) []SeccompInstruction {
	arch := $if amd64 {
		u32(C.AUDIT_ARCH_X86_64)
	} $else $if arm64 {
		u32(C.AUDIT_ARCH_AARCH64)
	} $else {
		u32(0)
	}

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

	// CONF-1: Use an explicit allowlist of socket domains whenever any socket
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

	mut prog := []SeccompInstruction{cap: 96}
	// 1. Validate architecture.
	if arch != 0 {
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
	}

	// 2. Load syscall number.
	prog << SeccompInstruction{
		code: bpf_ld | bpf_w | bpf_abs
		k:    seccomp_data_nr_offset
	}
	$if amd64 {
		// CONF-3: Reject x32 ABI syscall numbers (nr >= 0x40000000) on x86_64.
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

	// Calculate offset of terminal return statements at the tail.
	// Layout after syscall load:
	//   - blocked_syscalls checks (each jumps jt->deny_eperm if eq, jf->next)
	//   - enosys_syscalls checks (each jumps jt->deny_enosys if eq, jf->next)
	//   - optional socket domain allowlist guard (3 + allowed_domains.len)
	//   - optional SYS_prlimit64 arg0 == 0 guard
	//   - allow_stmt
	//   - deny_eperm
	//   - optional deny_enosys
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
		// If syscall != SYS_socket, skip past ld arg0, allowed checks, and ret EPERM.
		prog << SeccompInstruction{
			code: bpf_jmp | bpf_jeq | bpf_k
			jt:   0
			jf:   u8(2 + allowed_domains.len)
			k:    u32(C.SYS_socket)
		}
		// Load socket domain (arg0 low 32 bits).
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
		return error('vulpi.plugins.confinement: landlock rule path does not exist: "${path}"')
	}
	fd := C.open(&char(path.str), C.O_PATH | C.O_CLOEXEC)
	if fd < 0 {
		return error('vulpi.plugins.confinement: cannot open "${path}" for landlock: ${os.posix_get_error_msg(int(C.errno))}')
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
		return error('vulpi.plugins.confinement: landlock_add_rule failed for "${path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
}

// apply_landlock enforces Landlock filesystem/network/scope confinement.
fn apply_landlock(policy ConfinementPolicy, abi int) ! {
	if abi < 1 {
		return error('vulpi.plugins.confinement: Landlock is unsupported by this Linux kernel')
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
		return error('vulpi.plugins.confinement: landlock_create_ruleset failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
	defer { C.close(ruleset_fd) }

	special_and_sym := landlock_fs_make_sym | landlock_fs_make_fifo | landlock_fs_make_sock | landlock_fs_make_char | landlock_fs_make_block
	mut read_rights := landlock_fs_read_file | landlock_fs_read_dir
	mut write_rights := read_rights | landlock_fs_write_file | landlock_fs_remove_dir | landlock_fs_remove_file | landlock_fs_make_dir | landlock_fs_make_reg | landlock_fs_make_sym | landlock_fs_truncate | landlock_fs_refer
	if policy.deny_symlinks {
		write_rights &= ~special_and_sym
	}
	owned_write_rights := (read_rights | landlock_fs_write_file | landlock_fs_remove_dir | landlock_fs_remove_file | landlock_fs_make_dir | landlock_fs_make_reg | landlock_fs_truncate) & ~special_and_sym
	append_create_rights := landlock_fs_read_file | landlock_fs_read_dir | landlock_fs_write_file | landlock_fs_make_reg | landlock_fs_truncate
	mut exec_rights := landlock_fs_read_file | landlock_fs_execute
	if policy.allow_read_dir_on_lib {
		exec_rights |= landlock_fs_read_dir
	}

	for p in policy.read_paths {
		add_landlock_path_rule(ruleset_fd, p, read_rights, abi) or {
			if policy.mandatory {
				return err
			}
			eprintln('vulpi.plugins.confinement: warning: skipping read rule: ${err.msg()}')
		}
	}
	for p in policy.write_paths {
		add_landlock_path_rule(ruleset_fd, p, write_rights, abi) or {
			if policy.mandatory {
				return err
			}
			eprintln('vulpi.plugins.confinement: warning: skipping write rule: ${err.msg()}')
		}
	}
	for p in policy.owned_write_paths {
		add_landlock_path_rule(ruleset_fd, p, owned_write_rights, abi) or {
			if policy.mandatory {
				return err
			}
			eprintln('vulpi.plugins.confinement: warning: skipping owned_write rule: ${err.msg()}')
		}
	}
	for p in policy.append_create_paths {
		add_landlock_path_rule(ruleset_fd, p, append_create_rights, abi) or {
			if policy.mandatory {
				return err
			}
			eprintln('vulpi.plugins.confinement: warning: skipping append_create rule: ${err.msg()}')
		}
	}
	for p in policy.exec_paths {
		add_landlock_path_rule(ruleset_fd, p, exec_rights, abi) or {
			if policy.mandatory {
				return err
			}
			eprintln('vulpi.plugins.confinement: warning: skipping exec rule: ${err.msg()}')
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
				return error('vulpi.plugins.confinement: landlock_add_rule(net_port:${port}) failed: ${os.posix_get_error_msg(int(C.errno))}')
			}
		}
	}

	if C.prctl(u64(C.PR_SET_NO_NEW_PRIVS), 1, 0, 0, 0) != 0 {
		return error('vulpi.plugins.confinement: PR_SET_NO_NEW_PRIVS failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
	if C.syscall(nr_landlock_restrict_self, i64(ruleset_fd), u64(0)) != 0 {
		return error('vulpi.plugins.confinement: landlock_restrict_self failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
}

// apply_seccomp installs the BPF filter on the calling thread/process.
fn apply_seccomp(policy ConfinementPolicy) ! {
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
	mut prog := C.sock_fprog{
		len:    u16(c_insns.len)
		filter: unsafe { &C.sock_filter(c_insns.data) }
	}
	if C.prctl(u64(C.PR_SET_NO_NEW_PRIVS), 1, 0, 0, 0) != 0 {
		return error('vulpi.plugins.confinement: PR_SET_NO_NEW_PRIVS failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
	if C.prctl(u64(C.PR_SET_SECCOMP), u64(C.SECCOMP_MODE_FILTER), u64(voidptr(&prog)),
		0, 0) != 0 {
		return error('vulpi.plugins.confinement: PR_SET_SECCOMP failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
}

// platform_apply_current_process enforces all requested Linux primitives fail-closed.
fn platform_apply_current_process(policy ConfinementPolicy) !ConfinementReport {
	mut isolated_pgid := 0
	if policy.isolate_process_group {
		if C.setpgid(0, 0) != 0 {
			err_no := int(C.errno)
			// Session leaders already own their process group; EPERM on setsid/session leader is ok if getpgrp() == getpid().
			if err_no != C.EPERM || policy.mandatory {
				if err_no != C.EPERM {
					return error('vulpi.plugins.confinement: setpgid failed: ${os.posix_get_error_msg(err_no)}')
				}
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
		return error('vulpi.plugins.confinement: mandatory confinement requires Landlock ABI >= 1 (kernel returned ABI ${abi})')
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
		return error('vulpi.plugins.confinement: mandatory confinement requires Seccomp-BPF support')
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
