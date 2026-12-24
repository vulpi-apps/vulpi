// POSIX (Linux + macOS) native process runner for `vulpi.plugins.sidecar`,
// preparing Landlock ruleset FDs and Seccomp-BPF arrays in the parent before
// `fork()`, and enforcing them alongside setrlimit, CLOSE_RANGE_CLOEXEC,
// setpgid, signal reset, and Seatbelt sandbox-exec around child `execve`.
module sidecar

import os
import vulpi.plugins.confinement

$if linux || macos {
	#include "@VMODROOT/sidecar/runner_nix_native.h"

	@[typedef]
	struct C.VulpiSidecarBpfInsn {
	mut:
		code u16
		jt   u8
		jf   u8
		k    u32
	}

	@[typedef]
	struct C.VulpiSidecarNixSpawnCfg {
	mut:
		exec_path           &char
		argv                &&char
		envp                &&char
		working_dir         &char
		isolate_pgid        i32
		close_fds           i32
		mandatory           i32
		rlimit_as           u64
		rlimit_data         u64
		rlimit_nofile       u64
		rlimit_nproc        u64
		rlimit_cpu          u64
		landlock_ruleset_fd i32
		apply_seccomp       i32
		seccomp_insns       &C.VulpiSidecarBpfInsn
		seccomp_len         i32
		kill_on_parent_exit i32
		pre_exec_fn         voidptr
		pre_exec_ctx        voidptr
	}

	@[typedef]
	struct C.VulpiSidecarNixSpawnResult {
	mut:
		pid       i32
		pgid      i32
		stdin_fd  i32
		stdout_fd i32
		stderr_fd i32
		err_msg   [256]u8
		warn_msg  [512]u8
	}

	fn C.vulpi_sidecar_spawn_nix(cfg &C.VulpiSidecarNixSpawnCfg, out &C.VulpiSidecarNixSpawnResult) i32
	fn C.vulpi_sidecar_run_inherit_nix(exec_path &char, argv &&char, envp &&char, out_exit_code &i32) i32
	fn C.vulpi_sidecar_write_fd(fd i32, buf voidptr, len uint) i32
	fn C.vulpi_sidecar_write_fd_cancellable(fd i32, buf voidptr, len uint, cancelled &i32, out_errno &i32) i32
	fn C.vulpi_sidecar_read_fd(fd i32, buf voidptr, cap uint) i32
	fn C.vulpi_sidecar_read_fd_cancellable(fd i32, buf voidptr, cap uint, stop_flag &i32) i32
	fn C.vulpi_sidecar_wait_pid_nowait(pid i32) i32
	fn C.vulpi_sidecar_wait_pid(pid i32, exit_code &i32, term_signal &i32) i32
	fn C.close(fd i32) i32
	fn C.kill(pid i32, sig i32) i32

	// detect_shebang_interpreter inspects `exec_path` for a `#!<interp>` header
	// so Landlock / Seatbelt can grant exec permission to the script interpreter.
	fn detect_shebang_interpreter(exec_path string) string {
		mut f := os.open_file(exec_path, 'rb') or { return '' }
		defer { f.close() }
		mut buf := []u8{len: 256}
		n := f.read(mut buf) or { return '' }
		if n < 3 || buf[0] != `#` || buf[1] != `!` {
			return ''
		}
		line := buf[2..n].bytestr().all_before('\n').trim_space()
		if line == '' {
			return ''
		}
		first := line.all_before(' ').all_before('\t').trim_space()
		if os.is_abs_path(first) && os.is_file(first) {
			return first
		}
		return ''
	}

	// sbpl_escape_str escapes quotes and backslashes for macOS Seatbelt literals.
	fn sbpl_escape_str(raw string) string {
		return raw.replace('\\', '\\\\').replace('"', '\\"')
	}

	// append_seatbelt_path_rule appends Seatbelt `(literal ...)` / `(subpath ...)`
	// allow rules for both `raw_path` and its resolved canonical path.
	fn append_seatbelt_path_rule(mut lines []string, op string, raw_path string) {
		if raw_path.trim_space() == '' {
			return
		}
		abs := if os.is_abs_path(raw_path) { raw_path } else { os.abs_path(raw_path) }
		mut candidates := [abs]
		if os.exists(abs) {
			real := os.real_path(abs)
			if real != '' && real !in candidates {
				candidates << real
			}
		}
		for c in candidates {
			esc := sbpl_escape_str(c)
			if os.is_file(c) {
				lines << '(allow ${op} (literal "${esc}"))'
			} else {
				lines << '(allow ${op} (subpath "${esc}"))'
			}
		}
	}

	// append_seatbelt_append_rule appends non-destructive regular-file write/create
	// rules for `raw_path` and its resolved canonical path.
	fn append_seatbelt_append_rule(mut lines []string, raw_path string) {
		if raw_path.trim_space() == '' {
			return
		}
		abs := if os.is_abs_path(raw_path) { raw_path } else { os.abs_path(raw_path) }
		mut candidates := [abs]
		if os.exists(abs) {
			real := os.real_path(abs)
			if real != '' && real !in candidates {
				candidates << real
			}
		}
		for c in candidates {
			esc := sbpl_escape_str(c)
			lines << '(allow file-read-data file-write-data (subpath "${esc}"))'
			lines << '(allow file-write-create (require-all (subpath "${esc}") (vnode-type REGULAR-FILE)))'
		}
	}

	fn sidecar_seatbelt_ops_for_rights(r confinement.LandlockRights) []string {
		mut ops := []string{}
		has_read := r.read_file || r.read_dir || r.execute
		has_write := r.write_file || r.remove_dir || r.remove_file || r.make_dir || r.make_reg
			|| r.make_sym || r.make_fifo || r.make_sock || r.make_char || r.make_block
			|| r.truncate || r.refer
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

	// build_sidecar_seatbelt_profile builds a macOS 15-compatible Seatbelt profile
	// (or returns `policy.custom_seatbelt_profile` when provided).
	fn build_sidecar_seatbelt_profile(policy confinement.ConfinementPolicy) string {
		if policy.custom_seatbelt_profile.trim_space() != '' {
			return policy.custom_seatbelt_profile
		}
		mut lines := [
			'(version 1)',
			'(deny default)',
		]
		if os.exists('/System/Library/Sandbox/Profiles/system.sb') {
			lines << '(import "system.sb")'
		}
		lines << [
			'(allow process-fork)',
			'(allow process-info* (target self))',
			'(allow signal (target self))',
			'(allow sysctl-read)',
			'(allow mach-lookup)',
			'(allow file-read-metadata)',
			'(allow file-map-executable)',
			'(allow file-ioctl (literal "/dev/null") (literal "/dev/dtracehelper"))',
			'(allow file-read* file-write* (literal "/dev/null"))',
			'(allow file-read* (literal "/") (literal "/dev") (literal "/dev/random") (literal "/dev/urandom") (subpath "/System") (subpath "/usr/lib") (subpath "/usr/share") (subpath "/Library/Preferences") (subpath "/private/var/db") (literal "/private/etc/localtime") (subpath "/private/etc/ssl"))',
		]
		for p in policy.read_paths {
			append_seatbelt_path_rule(mut lines, 'file-read*', p)
		}
		for p in policy.write_paths {
			append_seatbelt_path_rule(mut lines, 'file-read* file-write*', p)
		}
		for p in policy.owned_write_paths {
			append_seatbelt_path_rule(mut lines, 'file-read* file-write*', p)
		}
		for p in policy.append_create_paths {
			append_seatbelt_append_rule(mut lines, p)
		}
		for rule in policy.path_rules {
			ops := sidecar_seatbelt_ops_for_rights(rule.rights)
			if ops.len > 0 {
				append_seatbelt_path_rule(mut lines, ops.join(' '), rule.path)
			}
			if rule.rights.ioctl_dev {
				append_seatbelt_path_rule(mut lines, 'file-ioctl', rule.path)
			}
		}
		if policy.deny_symlinks {
			lines << '(deny file-write-create (vnode-type SYMLINK))'
		}
		for p in policy.exec_paths {
			append_seatbelt_path_rule(mut lines, 'process-exec file-read*', p)
			if p == '/bin/sh' && '/bin/bash' !in policy.exec_paths {
				append_seatbelt_path_rule(mut lines, 'process-exec file-read*', '/bin/bash')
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

	// build_sidecar_sandbox_exec_args wraps `command` and `args` with `/usr/bin/sandbox-exec`,
	// optional `-D KEY=VAL` parameters from `policy.seatbelt_params`, and `-p <profile>`.
	pub fn build_sidecar_sandbox_exec_args(policy confinement.ConfinementPolicy, command string, args []string) []string {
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
		out << build_sidecar_seatbelt_profile(policy)
		out << command
		out << args
		return out
	}

	// build_nix_c_str_array allocates a NUL-terminated `char **` array for C FFI.
	fn build_nix_c_str_array(items []string) []&char {
		mut ptrs := []&char{cap: items.len + 1}
		for s in items {
			ptrs << &char(s.str)
		}
		ptrs << unsafe { &char(nil) }
		return ptrs
	}

	fn path_covered_by_rules(rules []confinement.PathRule, path string) bool {
		for r in rules {
			if r.path == path {
				return true
			}
		}
		return false
	}

	// platform_run_inherit_nix synchronously executes `executable` with `args`,
	// inheriting stdio while resetting SIGINT/SIGTERM to SIG_DFL (LIFE-4) and
	// marking extra FDs >= 3 as FD_CLOEXEC (V-4).
	fn platform_run_inherit_nix(executable string, args []string) !int {
		mut full_argv := [executable]
		full_argv << args
		mut env_list := []string{}
		for k, v in os.environ() {
			env_list << '${k}=${v}'
		}
		argv_c := build_nix_c_str_array(full_argv)
		envp_c := build_nix_c_str_array(env_list)
		mut code := i32(0)
		rc := unsafe {
			C.vulpi_sidecar_run_inherit_nix(&char(executable.str), &&char(argv_c.data),
				&&char(envp_c.data), &code)
		}
		if rc != 0 {
			return error('sidecar: process launch failed')
		}
		return int(code)
	}

	// platform_spawn_confined prepares all C buffers and Landlock/Seccomp state
	// in the parent before `fork()`, launches the child process, enforces
	// Landlock/Seccomp/rlimits/FD_CLOEXEC/setpgid/Seatbelt, and returns open
	// pipe handles for non-blocking streaming I/O.
	fn platform_spawn_confined(cfg SpawnProcessConfig) !SpawnedChild {
		return platform_spawn_confined_nix(cfg, false, unsafe { nil }, unsafe { nil })
	}

	// platform_spawn_confined_nix extends `platform_spawn_confined` with POSIX-only
	// `PR_SET_PDEATHSIG` and async-signal-safe C `pre_exec_fn` hooks.
	fn platform_spawn_confined_nix(cfg SpawnProcessConfig, kill_on_parent_exit bool, pre_exec_fn voidptr, pre_exec_ctx voidptr) !SpawnedChild {
		mut target_exec := cfg.executable
		mut full_argv := [cfg.executable]
		full_argv << cfg.args

		mut policy := cfg.confinement
		if cfg.mandatory_confinement && !policy.mandatory {
			policy = confinement.ConfinementPolicy{
				...cfg.confinement
				mandatory: true
			}
		}
		confinement.validate_policy(policy)!
		caps := confinement.capabilities()

		mut enable_landlock := cfg.mandatory_confinement || policy.mandatory
			|| policy.read_paths.len > 0 || policy.write_paths.len > 0
			|| policy.owned_write_paths.len > 0 || policy.append_create_paths.len > 0
			|| policy.exec_paths.len > 0 || policy.path_rules.len > 0

		$if linux {
			if policy.mandatory {
				if !caps.landlock_fs && enable_landlock {
					return IError(confinement.ConfinementError{
						reason:  .landlock_unsupported
						message: 'vulpi.plugins.sidecar: mandatory confinement requires Linux Landlock support'
					})
				}
				if !caps.seccomp_bpf {
					return IError(confinement.ConfinementError{
						reason:  .seccomp_unsupported
						message: 'vulpi.plugins.sidecar: mandatory confinement requires Linux Seccomp-BPF support'
					})
				}
			}
		}
		$if macos {
			if kill_on_parent_exit {
				return error('vulpi.plugins.sidecar: kill_on_parent_exit is only supported on Linux (macOS has no PR_SET_PDEATHSIG equivalent)')
			}
			if policy.mandatory && !caps.seatbelt_exec {
				return IError(confinement.ConfinementError{
					reason:  .seatbelt_missing
					message: 'vulpi.plugins.sidecar: mandatory confinement requires /usr/bin/sandbox-exec on macOS'
				})
			}
		}

		interp := detect_shebang_interpreter(cfg.executable)

		$if macos {
			use_seatbelt := policy.mandatory || cfg.mandatory_confinement
				|| policy.custom_seatbelt_profile.trim_space() != ''
				|| policy.seatbelt_params.len > 0 || policy.read_paths.len > 0
				|| policy.write_paths.len > 0 || policy.owned_write_paths.len > 0
				|| policy.append_create_paths.len > 0 || policy.path_rules.len > 0
				|| policy.deny_symlinks || policy.exec_paths.len > 0
				|| policy.allowed_tcp_ports.len > 0
			if use_seatbelt && caps.seatbelt_exec {
				mut ll_exec := policy.exec_paths.clone()
				if cfg.executable !in ll_exec {
					ll_exec << cfg.executable
				}
				if interp != '' && interp !in ll_exec {
					ll_exec << interp
				}
				sb_policy := confinement.ConfinementPolicy{
					...policy
					exec_paths: ll_exec
				}
				sb_args := build_sidecar_sandbox_exec_args(sb_policy, cfg.executable, cfg.args)
				target_exec = sb_args[0]
				full_argv = sb_args.clone()
			}
		}

		// CONF-2: Build Landlock ruleset FD in the parent BEFORE fork().
		mut landlock_ruleset_fd := i32(-1)
		$if linux {
			if enable_landlock && caps.landlock_fs {
				mut extra_rules := policy.path_rules.clone()
				if cfg.executable !in policy.exec_paths
					&& !path_covered_by_rules(extra_rules, cfg.executable) {
					extra_rules << confinement.PathRule{
						path:     cfg.executable
						rights:   confinement.LandlockRights{
							read_file: true
							execute:   true
						}
						required: policy.mandatory
					}
				}
				if interp != '' && interp !in policy.exec_paths
					&& !path_covered_by_rules(extra_rules, interp) {
					extra_rules << confinement.PathRule{
						path:     interp
						rights:   confinement.LandlockRights{
							read_file: true
							execute:   true
						}
						required: policy.mandatory
					}
				}
				if cfg.allow_system_runtime {
					// Keep /lib* execute+read_file only (no READ_DIR unless opted in),
					// /dev/null RW, /dev/urandom RO, omit /dev/zero.
					for p in ['/etc/ld.so.cache', '/etc/ld.so.conf', '/etc/ld.so.conf.d', '/dev/urandom'] {
						if p !in policy.read_paths && !path_covered_by_rules(extra_rules, p)
							&& os.exists(p) {
							extra_rules << confinement.PathRule{
								path:     p
								rights:   confinement.LandlockRights{
									read_file: true
									read_dir:  true
								}
								required: false
							}
						}
					}
					if '/dev/null' !in policy.write_paths
						&& !path_covered_by_rules(extra_rules, '/dev/null')
						&& os.exists('/dev/null') {
						extra_rules << confinement.PathRule{
							path:     '/dev/null'
							rights:   confinement.LandlockRights{
								read_file:  true
								write_file: true
							}
							required: false
						}
					}
					for p in ['/lib', '/lib64', '/usr/lib', '/usr/lib64'] {
						if p !in policy.exec_paths && !path_covered_by_rules(extra_rules, p)
							&& os.exists(p) {
							extra_rules << confinement.PathRule{
								path:     p
								rights:   confinement.LandlockRights{
									read_file: true
									read_dir:  policy.allow_read_dir_on_lib
									execute:   true
								}
								required: false
							}
						}
					}
				}
				if cfg.working_dir != '' && cfg.working_dir !in policy.read_paths
					&& cfg.working_dir !in policy.write_paths
					&& cfg.working_dir !in policy.owned_write_paths
					&& cfg.working_dir !in policy.append_create_paths
					&& !path_covered_by_rules(extra_rules, cfg.working_dir) {
					extra_rules << confinement.PathRule{
						path:     cfg.working_dir
						rights:   confinement.LandlockRights{
							read_file: true
							read_dir:  true
						}
						required: policy.mandatory
					}
				}
				ll_policy := confinement.ConfinementPolicy{
					...policy
					path_rules: extra_rules
				}
				prep := confinement.prepare_landlock_ruleset(ll_policy)!
				for w in prep.warnings {
					eprintln('vulpi.plugins.sidecar: warning: ${w}')
				}
				landlock_ruleset_fd = prep.ruleset_fd
			}
		}
		defer {
			$if linux {
				confinement.close_landlock_ruleset(landlock_ruleset_fd)
			}
		}

		argv_c := build_nix_c_str_array(full_argv)
		envp_c := build_nix_c_str_array(cfg.env)

		mut bpf_insns := []C.VulpiSidecarBpfInsn{}
		mut apply_seccomp := i32(0)
		$if linux {
			enable_seccomp := policy.mandatory || policy.strict_seccomp || policy.deny_ptrace
				|| policy.deny_raw_sockets || policy.deny_unix_sockets || !policy.allow_network
				|| policy.extra_denied_syscalls.len > 0
			if enable_seccomp && caps.seccomp_bpf {
				raw_bpf := confinement.build_seccomp_filter(policy)
				for ins in raw_bpf {
					bpf_insns << C.VulpiSidecarBpfInsn{
						code: ins.code
						jt:   ins.jt
						jf:   ins.jf
						k:    ins.k
					}
				}
				apply_seccomp = if bpf_insns.len > 0 { i32(1) } else { i32(0) }
			}
		}

		c_cfg := C.VulpiSidecarNixSpawnCfg{
			exec_path:           &char(target_exec.str)
			argv:                unsafe { &&char(argv_c.data) }
			envp:                unsafe { &&char(envp_c.data) }
			working_dir:         if cfg.working_dir != '' {
				&char(cfg.working_dir.str)
			} else {
				unsafe { &char(nil) }
			}
			isolate_pgid:        if policy.isolate_process_group { i32(1) } else { i32(0) }
			close_fds:           if policy.close_inherited_fds { i32(1) } else { i32(0) }
			mandatory:           if policy.mandatory { i32(1) } else { i32(0) }
			rlimit_as:           policy.max_memory_bytes
			rlimit_data:         policy.max_data_bytes
			rlimit_nofile:       policy.max_open_files
			rlimit_nproc:        policy.max_processes
			rlimit_cpu:          policy.max_cpu_seconds
			landlock_ruleset_fd: landlock_ruleset_fd
			apply_seccomp:       apply_seccomp
			seccomp_insns:       if bpf_insns.len > 0 {
				unsafe { &C.VulpiSidecarBpfInsn(bpf_insns.data) }
			} else {
				unsafe { &C.VulpiSidecarBpfInsn(nil) }
			}
			seccomp_len:         i32(bpf_insns.len)
			kill_on_parent_exit: if kill_on_parent_exit { i32(1) } else { i32(0) }
			pre_exec_fn:         pre_exec_fn
			pre_exec_ctx:        pre_exec_ctx
		}

		mut res := C.VulpiSidecarNixSpawnResult{}
		rc := unsafe { C.vulpi_sidecar_spawn_nix(&c_cfg, &res) }
		warn_str := unsafe { cstring_to_vstring(&char(&res.warn_msg[0])) }
		if warn_str != '' {
			eprintln('vulpi.plugins.sidecar: warning: ${warn_str}')
		}
		if rc != 0 {
			err_str := unsafe { cstring_to_vstring(&char(&res.err_msg[0])) }
			return error(if err_str != '' {
				err_str
			} else {
				'vulpi.plugins.sidecar: native spawn failed'
			})
		}
		return SpawnedChild{
			pid:       int(res.pid)
			pgid:      int(res.pgid)
			stdin_fd:  int(res.stdin_fd)
			stdout_fd: int(res.stdout_fd)
			stderr_fd: int(res.stderr_fd)
		}
	}

	fn platform_write_pipe(child &SpawnedChild, data []u8) !int {
		return platform_write_pipe_cancellable(child, data, unsafe { nil })
	}

	fn platform_write_pipe_cancellable(child &SpawnedChild, data []u8, cancelled &i32) !int {
		if data.len == 0 {
			return 0
		}
		mut err_no := i32(0)
		n := unsafe {
			C.vulpi_sidecar_write_fd_cancellable(i32(child.stdin_fd), data.data, uint(data.len),
				cancelled, &err_no)
		}
		if n == -3 {
			return error('vulpi.plugins.sidecar: stdin write cancelled')
		}
		if n == -2 {
			return error('vulpi.plugins.sidecar: stdin pipe closed (EPIPE)')
		}
		if n < 0 {
			return error('vulpi.plugins.sidecar: stdin pipe write failed (${os.posix_get_error_msg(int(err_no))})')
		}
		return int(n)
	}

	fn platform_read_stdout(child &SpawnedChild, mut buf []u8) int {
		return int(unsafe { C.vulpi_sidecar_read_fd(i32(child.stdout_fd), buf.data, uint(buf.len)) })
	}

	fn platform_read_stdout_cancellable(child &SpawnedChild, mut buf []u8, stop_flag &i32) int {
		return int(unsafe {
			C.vulpi_sidecar_read_fd_cancellable(i32(child.stdout_fd), buf.data, uint(buf.len),
				stop_flag)
		})
	}

	fn platform_read_stderr(child &SpawnedChild, mut buf []u8) int {
		return int(unsafe { C.vulpi_sidecar_read_fd(i32(child.stderr_fd), buf.data, uint(buf.len)) })
	}

	fn platform_read_stderr_cancellable(child &SpawnedChild, mut buf []u8, stop_flag &i32) int {
		return int(unsafe {
			C.vulpi_sidecar_read_fd_cancellable(i32(child.stderr_fd), buf.data, uint(buf.len),
				stop_flag)
		})
	}

	fn platform_close_stdin(mut child SpawnedChild) {
		if child.stdin_fd >= 0 {
			unsafe { C.close(i32(child.stdin_fd)) }
			child.stdin_fd = -1
		}
	}

	fn platform_close_stdout(mut child SpawnedChild) {
		if child.stdout_fd >= 0 {
			unsafe { C.close(i32(child.stdout_fd)) }
			child.stdout_fd = -1
		}
	}

	fn platform_close_stderr(mut child SpawnedChild) {
		if child.stderr_fd >= 0 {
			unsafe { C.close(i32(child.stderr_fd)) }
			child.stderr_fd = -1
		}
	}

	fn platform_wait_child_nowait(child &SpawnedChild) ! {
		if unsafe { C.vulpi_sidecar_wait_pid_nowait(i32(child.pid)) } != 0 {
			return error('vulpi.plugins.sidecar: waitid(${child.pid}, WNOWAIT) failed')
		}
	}

	fn platform_reap_child(child &SpawnedChild) !ChildWaitOutcome {
		mut exit_code := i32(0)
		mut sig := i32(0)
		if unsafe { C.vulpi_sidecar_wait_pid(i32(child.pid), &exit_code, &sig) } != 0 {
			return error('vulpi.plugins.sidecar: waitpid(${child.pid}) failed')
		}
		return ChildWaitOutcome{
			exit_code: int(exit_code)
			signal:    int(sig)
		}
	}

	fn platform_wait_child(child &SpawnedChild) !ChildWaitOutcome {
		return platform_reap_child(child)
	}

	fn platform_terminate_tree(child &SpawnedChild) ! {
		if child.pgid > 0 {
			confinement.terminate_process_group(child.pgid) or {}
		}
		if child.pid > 0 {
			unsafe { C.kill(i32(child.pid), i32(C.SIGKILL)) }
		}
	}

	fn platform_release_child(mut child SpawnedChild) {
		platform_close_stdin(mut child)
		platform_close_stdout(mut child)
		platform_close_stderr(mut child)
	}
}
