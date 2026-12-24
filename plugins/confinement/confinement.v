// Module vulpi.plugins.confinement provides cross-platform OS-level process
// confinement, capability discovery, fail-closed policy enforcement,
// Linux Landlock + Seccomp-BPF + rlimits + close_range + process-group tree
// killing, macOS Seatbelt profile generation + sandbox-exec + FD_CLOEXEC,
// and Windows Job Object + restricted-token strategy.
module confinement

import os

// ConfinementCapabilities describes which OS confinement primitives are
// supported on the current host kernel/platform.
pub struct ConfinementCapabilities {
pub:
	// os identifies the host platform (`linux`, `macos`, `windows`, `unknown`).
	os string
	// landlock_abi is the active Linux Landlock ABI version (0 if unsupported).
	landlock_abi int
	// landlock_fs reports whether Landlock filesystem access control is available.
	landlock_fs bool
	// landlock_net reports whether Landlock TCP network rules (ABI >= 4) are available.
	landlock_net bool
	// landlock_scope reports whether Landlock signal/Unix IPC scoping (ABI >= 6) is available.
	landlock_scope bool
	// seccomp_bpf reports whether Seccomp-BPF filtering is available on this kernel.
	seccomp_bpf bool
	// process_groups reports whether process-group isolation (`setpgid`/`killpg`) is supported.
	process_groups bool
	// rlimits reports whether POSIX resource limits (`setrlimit`) are supported.
	rlimits bool
	// close_range_supported reports whether fast fd range closing / CLOEXEC sweep works.
	close_range_supported bool
	// seatbelt_exec reports whether macOS `/usr/bin/sandbox-exec` is available.
	seatbelt_exec bool
	// fd_cloexec reports whether `FD_CLOEXEC` descriptor sanitation is available.
	fd_cloexec bool
	// job_objects reports whether Windows Job Object tree limits are available.
	job_objects bool
	// restricted_token reports whether Windows restricted token mitigation is available.
	restricted_token bool
	// app_container_strategy documents the active Windows mitigation mode.
	app_container_strategy string
}

// LandlockRights specifies granular per-right Linux Landlock filesystem permissions.
pub struct LandlockRights {
pub:
	read_file    bool
	read_dir     bool
	write_file   bool
	remove_dir   bool
	remove_file  bool
	make_dir     bool
	make_reg     bool
	make_sym     bool
	make_fifo    bool
	make_sock    bool
	make_char    bool
	make_block   bool
	truncate     bool
	refer        bool
	execute      bool
	ioctl_dev    bool
	resolve_unix bool
}

// any reports whether at least one Landlock filesystem right is enabled.
pub fn (r LandlockRights) any() bool {
	return r.read_file || r.read_dir || r.write_file || r.remove_dir || r.remove_file
		|| r.make_dir || r.make_reg || r.make_sym || r.make_fifo || r.make_sock
		|| r.make_char || r.make_block || r.truncate || r.refer || r.execute
		|| r.ioctl_dev || r.resolve_unix
}

// PathRule defines an explicit per-path confinement rule with granular rights.
pub struct PathRule {
pub:
	// path is the file, directory, or device node path.
	path string
	// rights selects the exact Landlock/Seatbelt permissions for `path`.
	rights LandlockRights
	// required fails confinement when `path` is missing or cannot be added (default true).
	required bool = true
}

// SyscallDenyRule defines an extra Linux syscall to deny via Seccomp-BPF with a custom errno.
pub struct SyscallDenyRule {
pub:
	// syscall_nr is the architecture syscall number.
	syscall_nr int
	// name is an optional descriptive syscall label for diagnostics.
	name string
	// err_no is the POSIX errno returned when invoked (defaults to EPERM when 0).
	err_no int
}

// ConfinementFailureReason classifies why policy validation, preflight check, or enforcement failed.
pub enum ConfinementFailureReason {
	landlock_unsupported
	seccomp_unsupported
	seatbelt_missing
	rule_path_missing
	rlimit_failed
	invalid_policy
	process_group_failed
	fd_sanitation_failed
	unsupported_os
}

// ConfinementError is a typed `IError` returned on confinement policy, support, or enforcement failure.
pub struct ConfinementError {
pub:
	reason  ConfinementFailureReason
	message string
	path    string
	err_no  int
}

// msg returns the human-readable ConfinementError message (`IError`).
pub fn (e ConfinementError) msg() string {
	if e.message != '' {
		return e.message
	}
	return 'vulpi.plugins.confinement: ${e.reason}'
}

// code returns a non-zero status code derived from `reason` (`IError`).
pub fn (e ConfinementError) code() int {
	return int(e.reason) + 1
}

// ConfinementPolicy defines the requested OS-level containment policy.
// When `mandatory` is true (default), `apply_current_process` fails closed if
// any requested primitive cannot be enforced on the current OS/kernel.
pub struct ConfinementPolicy {
pub:
	// mandatory fails closed if requested enforcement cannot be applied.
	mandatory bool = true
	// read_paths lists files/directories permitted for read access.
	read_paths []string
	// write_paths lists files/directories permitted for write/create/unlink access.
	write_paths []string
	// owned_write_paths lists files/directories permitted for write/create/unlink
	// without cross-directory `LANDLOCK_ACCESS_FS_REFER` or symlink creation.
	owned_write_paths []string
	// append_create_paths lists directories permitted for non-destructive file
	// creation and writing without delete/mkdir/symlink/refer rights.
	append_create_paths []string
	// exec_paths lists binaries/directories permitted for execution.
	exec_paths []string
	// path_rules lists granular per-path rules (devices, combined write+exec, etc.).
	path_rules []PathRule
	// allow_network permits TCP/outbound networking (denied when false if supported).
	allow_network bool
	// allowed_tcp_ports restricts outbound TCP connects when `allow_network` is true.
	allowed_tcp_ports []u16
	// deny_raw_sockets blocks `AF_PACKET`/raw sockets and dangerous syscalls via Seccomp.
	deny_raw_sockets bool = true
	// deny_ptrace blocks `ptrace`/`process_vm_readv`/`process_vm_writev`.
	deny_ptrace bool = true
	// deny_symlinks blocks symlink and special-file creation in confined paths.
	deny_symlinks bool
	// strict_seccomp enables full syscall hardening (`AF_UNIX`, `io_uring_setup` -> `ENOSYS`,
	// metadata/xattr/SysV IPC/POSIX MQ/keyrings/pgid/prlimit64 guards).
	strict_seccomp bool
	// deny_unix_sockets blocks `socket(AF_UNIX, ...)` even when `strict_seccomp` is false.
	deny_unix_sockets bool
	// extra_denied_syscalls specifies additional syscalls to deny with custom errno via Seccomp-BPF.
	extra_denied_syscalls []SyscallDenyRule
	// allow_read_dir_on_lib permits `LANDLOCK_ACCESS_FS_READ_DIR` on `exec_paths` (false by default).
	allow_read_dir_on_lib bool
	// isolate_ipc enables Landlock ABI >= 6 scoping (`ABSTRACT_UNIX_SOCKET`, `SIGNAL`) and ABI >= 9 `RESOLVE_UNIX`.
	isolate_ipc bool = true
	// isolate_process_group places the process in its own process group / Job Object.
	isolate_process_group bool = true
	// close_inherited_fds marks/closes non-stdio file descriptors (>= 3) before running.
	close_inherited_fds bool = true
	// max_memory_bytes caps address space (`RLIMIT_AS` / Job memory limit) when > 0.
	max_memory_bytes u64
	// max_data_bytes caps heap/data segment (`RLIMIT_DATA` on Linux) when > 0.
	max_data_bytes u64
	// max_open_files caps open file descriptors (`RLIMIT_NOFILE`) when > 0.
	max_open_files u64
	// max_processes caps child process count (`RLIMIT_NPROC` / Job limit) when > 0.
	max_processes u64
	// max_cpu_seconds caps CPU time (`RLIMIT_CPU`) when > 0.
	max_cpu_seconds u64
	// custom_seatbelt_profile optionally replaces the generated macOS Seatbelt SBPL profile.
	custom_seatbelt_profile string
	// seatbelt_params passes `-D KEY=VAL` arguments to `/usr/bin/sandbox-exec` on macOS.
	seatbelt_params map[string]string
}

// ConfinementReport summarizes which primitives were actually enforced.
pub struct ConfinementReport {
pub:
	// os identifies the host OS that applied the policy.
	os string
	// enforced_landlock reports whether a Landlock ruleset was enforced.
	enforced_landlock bool
	// landlock_abi records the Landlock ABI applied (0 if none).
	landlock_abi int
	// enforced_seccomp reports whether a Seccomp-BPF filter was installed.
	enforced_seccomp bool
	// enforced_rlimits reports whether non-root resource limits were applied.
	enforced_rlimits bool
	// isolated_pgid records the process group id (>0) or Job handle when isolated.
	isolated_pgid int
	// closed_fds_applied reports whether non-stdio inherited fds were closed/marked CLOEXEC.
	closed_fds_applied bool
	// seatbelt_profile records the generated macOS Seatbelt SBPL profile (when applicable).
	seatbelt_profile string
}

// SeccompInstruction mirrors Linux `struct sock_filter` for testable BPF inspection.
pub struct SeccompInstruction {
pub:
	// code is the BPF opcode (`u16`).
	code u16
	// jt is the true branch jump offset.
	jt u8
	// jf is the false branch jump offset.
	jf u8
	// k is the immediate argument or constant.
	k u32
}

// capabilities probes the current OS and kernel for supported confinement primitives.
pub fn capabilities() ConfinementCapabilities {
	return platform_capabilities()
}

// validate_policy performs platform-agnostic validation of `policy`.
pub fn validate_policy(policy ConfinementPolicy) ! {
	for list in [policy.read_paths, policy.write_paths, policy.owned_write_paths,
		policy.append_create_paths, policy.exec_paths] {
		for p in list {
			if p.trim_space() == '' || p.contains('\0') {
				return IError(ConfinementError{
					reason:  .invalid_policy
					path:    p
					message: 'vulpi.plugins.confinement: policy path must not be empty or contain NUL'
				})
			}
		}
	}
	for rule in policy.path_rules {
		if rule.path.trim_space() == '' || rule.path.contains('\0') {
			return IError(ConfinementError{
				reason:  .invalid_policy
				path:    rule.path
				message: 'vulpi.plugins.confinement: PathRule path must not be empty or contain NUL'
			})
		}
	}
	if !policy.allow_network && policy.allowed_tcp_ports.len > 0 {
		return IError(ConfinementError{
			reason:  .invalid_policy
			message: 'vulpi.plugins.confinement: allowed_tcp_ports cannot be non-empty when allow_network is false'
		})
	}
	for sc in policy.extra_denied_syscalls {
		if sc.syscall_nr < 0 {
			return IError(ConfinementError{
				reason:  .invalid_policy
				message: 'vulpi.plugins.confinement: SyscallDenyRule syscall_nr must be >= 0 (got ${sc.syscall_nr})'
			})
		}
		if sc.err_no < 0 || sc.err_no > 4095 {
			return IError(ConfinementError{
				reason:  .invalid_policy
				message: 'vulpi.plugins.confinement: SyscallDenyRule err_no must be in 0..4095 (got ${sc.err_no})'
			})
		}
	}
	if policy.custom_seatbelt_profile.contains('\0') {
		return IError(ConfinementError{
			reason:  .invalid_policy
			message: 'vulpi.plugins.confinement: custom_seatbelt_profile must not contain NUL'
		})
	}
	for k, v in policy.seatbelt_params {
		if k == '' || k.trim_space() != k || k.contains('=') || k.contains('\0')
			|| k.contains('\n') || k.contains('\r') || k.contains(' ') || k.contains('\t') {
			return IError(ConfinementError{
				reason:  .invalid_policy
				message: 'vulpi.plugins.confinement: invalid seatbelt_params key "${k}"'
			})
		}
		if v.contains('\0') {
			return IError(ConfinementError{
				reason:  .invalid_policy
				message: 'vulpi.plugins.confinement: seatbelt_params value for "${k}" must not contain NUL'
			})
		}
	}
	platform_validate_policy(policy)!
}

// expand_path_rules converts the five convenience path lists on `policy` into
// explicit `PathRule` entries followed by `policy.path_rules`.
pub fn expand_path_rules(policy ConfinementPolicy) []PathRule {
	total := policy.read_paths.len + policy.write_paths.len + policy.owned_write_paths.len +
		policy.append_create_paths.len + policy.exec_paths.len + policy.path_rules.len
	mut out := []PathRule{cap: total}
	read_rights := LandlockRights{
		read_file: true
		read_dir:  true
	}
	write_rights := LandlockRights{
		read_file:   true
		read_dir:    true
		write_file:  true
		remove_dir:  true
		remove_file: true
		make_dir:    true
		make_reg:    true
		make_sym:    !policy.deny_symlinks
		truncate:    true
		refer:       true
	}
	owned_rights := LandlockRights{
		read_file:   true
		read_dir:    true
		write_file:  true
		remove_dir:  true
		remove_file: true
		make_dir:    true
		make_reg:    true
		truncate:    true
	}
	append_rights := LandlockRights{
		read_file:  true
		read_dir:   true
		write_file: true
		make_reg:   true
		truncate:   true
	}
	exec_rights := LandlockRights{
		read_file: true
		read_dir:  policy.allow_read_dir_on_lib
		execute:   true
	}
	for p in policy.read_paths {
		out << PathRule{
			path:     p
			rights:   read_rights
			required: policy.mandatory
		}
	}
	for p in policy.write_paths {
		out << PathRule{
			path:     p
			rights:   write_rights
			required: policy.mandatory
		}
	}
	for p in policy.owned_write_paths {
		out << PathRule{
			path:     p
			rights:   owned_rights
			required: policy.mandatory
		}
	}
	for p in policy.append_create_paths {
		out << PathRule{
			path:     p
			rights:   append_rights
			required: policy.mandatory
		}
	}
	for p in policy.exec_paths {
		out << PathRule{
			path:     p
			rights:   exec_rights
			required: policy.mandatory
		}
	}
	for r in policy.path_rules {
		out << r
	}
	return out
}

// check_policy_support performs a pre-flight check verifying whether the current
// host OS and kernel support enforcing `policy` (returning typed `ConfinementError` on failure).
pub fn check_policy_support(policy ConfinementPolicy) !ConfinementCapabilities {
	validate_policy(policy)!
	caps := capabilities()
	platform_check_policy_support(policy, caps)!
	return caps
}

// apply_current_process enforces `policy` on the calling process.
// Call this only in dedicated worker/child processes (never the main UI/test runner).
pub fn apply_current_process(policy ConfinementPolicy) !ConfinementReport {
	validate_policy(policy)!
	return platform_apply_current_process(policy)
}

// terminate_process_group sends SIGKILL to process group `pgid` (POSIX) or
// terminates the tracked process tree.
pub fn terminate_process_group(pgid int) ! {
	if pgid <= 0 {
		return IError(ConfinementError{
			reason:  .process_group_failed
			message: 'vulpi.plugins.confinement: invalid process group id ${pgid}'
		})
	}
	platform_terminate_process_group(pgid)!
}

fn seatbelt_ops_for_rights(r LandlockRights) []string {
	mut ops := []string{}
	has_read := r.read_file || r.read_dir || r.execute
	has_write := r.write_file || r.remove_dir || r.remove_file || r.make_dir || r.make_reg
		|| r.make_sym || r.make_fifo || r.make_sock || r.make_char || r.make_block || r.truncate
		|| r.refer
	if r.execute {
		ops << 'process-exec'
	}
	if has_read {
		ops << 'file-read*'
	}
	if has_write {
		ops << 'file-write*'
	}
	return ops
}

// build_seatbelt_profile generates a fail-closed macOS Seatbelt (SBPL) policy
// string from `policy` (or returns `policy.custom_seatbelt_profile` when set).
// Exported across all OSes for testing and codegen.
pub fn build_seatbelt_profile(policy ConfinementPolicy) string {
	if policy.custom_seatbelt_profile.trim_space() != '' {
		return policy.custom_seatbelt_profile
	}
	mut lines := [
		'(version 1)',
		'(deny default)',
		'(allow process-exec (literal "/usr/bin/env"))',
		'(allow sysctl-read)',
		'(allow mach-lookup)',
		'(allow file-read-metadata)',
		'(allow file-read* (subpath "/System/Library") (subpath "/usr/lib") (subpath "/dev"))',
	]
	for p in policy.read_paths {
		escaped := sbpl_escape(if p.starts_with('/') { p } else { os.abs_path(p) })
		lines << '(allow file-read* (subpath "${escaped}"))'
	}
	for p in policy.write_paths {
		escaped := sbpl_escape(if p.starts_with('/') { p } else { os.abs_path(p) })
		lines << '(allow file-read* file-write* (subpath "${escaped}"))'
	}
	for p in policy.owned_write_paths {
		escaped := sbpl_escape(if p.starts_with('/') { p } else { os.abs_path(p) })
		lines << '(allow file-read* file-write* (subpath "${escaped}"))'
	}
	for p in policy.append_create_paths {
		escaped := sbpl_escape(if p.starts_with('/') { p } else { os.abs_path(p) })
		lines << '(allow file-read-data file-write-data (subpath "${escaped}"))'
		lines << '(allow file-write-create (require-all (subpath "${escaped}") (vnode-type REGULAR-FILE)))'
	}
	for rule in policy.path_rules {
		abs := if rule.path.starts_with('/') { rule.path } else { os.abs_path(rule.path) }
		escaped := sbpl_escape(abs)
		matcher := if os.is_file(abs) { 'literal' } else { 'subpath' }
		ops := seatbelt_ops_for_rights(rule.rights)
		if ops.len > 0 {
			lines << '(allow ${ops.join(' ')} (${matcher} "${escaped}"))'
		}
		if rule.rights.ioctl_dev {
			lines << '(allow file-ioctl (${matcher} "${escaped}"))'
		}
	}
	if policy.deny_symlinks {
		lines << '(deny file-write-create (vnode-type SYMLINK))'
	}
	for p in policy.exec_paths {
		escaped := sbpl_escape(if p.starts_with('/') { p } else { os.abs_path(p) })
		lines << '(allow process-exec file-read* (subpath "${escaped}"))'
		if p == '/bin/sh' && '/bin/bash' !in policy.exec_paths {
			lines << '(allow process-exec file-read* (subpath "/bin/bash"))'
		}
	}
	if policy.allow_network {
		if policy.allowed_tcp_ports.len == 0 {
			lines << '(allow network-outbound)'
		} else {
			for port in policy.allowed_tcp_ports {
				lines << '(allow network-outbound (remote tcp "*:${port}"))'
			}
		}
	} else {
		lines << '(deny network*)'
	}
	return lines.join('\n')
}

// build_sandbox_exec_args wraps `command` and `args` with `/usr/bin/sandbox-exec`
// (including `-D KEY=VAL` arguments from `policy.seatbelt_params` and `-p <profile>`)
// for macOS child execution.
pub fn build_sandbox_exec_args(policy ConfinementPolicy, command string, args []string) []string {
	mut out := ['/usr/bin/sandbox-exec']
	if policy.seatbelt_params.len > 0 {
		mut keys := policy.seatbelt_params.keys()
		keys.sort()
		for k in keys {
			out << '-D'
			out << '${k}=${policy.seatbelt_params[k]}'
		}
	}
	out << '-p'
	out << build_seatbelt_profile(policy)
	out << command
	out << args
	return out
}

// sbpl_escape escapes backslashes and quotes for SBPL string literals.
fn sbpl_escape(raw string) string {
	return raw.replace('\\', '\\\\').replace('"', '\\"')
}
