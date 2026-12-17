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
	// allow_read_dir_on_lib permits `LANDLOCK_ACCESS_FS_READ_DIR` on `exec_paths` (false by default).
	allow_read_dir_on_lib bool
	// isolate_ipc enables Landlock ABI >= 6 scoping (`ABSTRACT_UNIX_SOCKET`, `SIGNAL`) and ABI >= 9 `RESOLVE_UNIX`.
	isolate_ipc bool = true
	// isolate_process_group places the process in its own process group / Job Object.
	isolate_process_group bool = true
	// close_inherited_fds closes non-stdio file descriptors (>= 3) before running.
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
				return error('vulpi.plugins.confinement: policy path must not be empty or contain NUL')
			}
		}
	}
	if !policy.allow_network && policy.allowed_tcp_ports.len > 0 {
		return error('vulpi.plugins.confinement: allowed_tcp_ports cannot be non-empty when allow_network is false')
	}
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
		return error('vulpi.plugins.confinement: invalid process group id ${pgid}')
	}
	platform_terminate_process_group(pgid)!
}

// build_seatbelt_profile generates a fail-closed macOS Seatbelt (SBPL) policy
// string from `policy`. Exported across all OSes for testing and codegen.
pub fn build_seatbelt_profile(policy ConfinementPolicy) string {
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

// build_sandbox_exec_args wraps `command` and `args` with `/usr/bin/sandbox-exec -p <profile>`
// for macOS child execution.
pub fn build_sandbox_exec_args(policy ConfinementPolicy, command string, args []string) []string {
	mut out := ['/usr/bin/sandbox-exec', '-p', build_seatbelt_profile(policy), command]
	out << args
	return out
}

// sbpl_escape escapes backslashes and quotes for SBPL string literals.
fn sbpl_escape(raw string) string {
	return raw.replace('\\', '\\\\').replace('"', '\\"')
}
