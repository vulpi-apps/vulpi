// POSIX (Linux + macOS) native process runner for `vulpi.plugins.sidecar`,
// applying Landlock, Seccomp-BPF, setrlimit, close_range, setpgid, and
// Seatbelt sandbox-exec confinement atomically around child `execve`.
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
		exec_path             &char
		argv                  &&char
		envp                  &&char
		working_dir           &char
		isolate_pgid          int
		close_fds             int
		mandatory             int
		rlimit_as             u64
		rlimit_data           u64
		rlimit_nofile         u64
		rlimit_nproc          u64
		rlimit_cpu            u64
		apply_landlock        int
		landlock_abi          int
		allow_network         int
		deny_symlinks         int
		ll_read_paths         &&char
		ll_read_len           int
		ll_write_paths        &&char
		ll_write_len          int
		ll_owned_write_paths  &&char
		ll_owned_write_len    int
		ll_append_paths       &&char
		ll_append_len         int
		ll_exec_paths         &&char
		ll_exec_len           int
		net_ports             &u16
		net_ports_len         int
		apply_seccomp         int
		seccomp_insns         &C.VulpiSidecarBpfInsn
		seccomp_len           int
		isolate_ipc           int
		allow_read_dir_on_lib int
		kill_on_parent_exit   int
		pre_exec_fn           voidptr
		pre_exec_ctx          voidptr
	}

	@[typedef]
	struct C.VulpiSidecarNixSpawnResult {
	mut:
		pid       int
		pgid      int
		stdin_fd  int
		stdout_fd int
		stderr_fd int
		err_msg   [256]u8
		warn_msg  [512]u8
	}

	fn C.vulpi_sidecar_spawn_nix(cfg &C.VulpiSidecarNixSpawnCfg, out &C.VulpiSidecarNixSpawnResult) int
	fn C.vulpi_sidecar_write_fd(fd int, buf voidptr, len uint) int
	fn C.vulpi_sidecar_write_fd_cancellable(fd int, buf voidptr, len uint, cancelled &int, out_errno &int) int
	fn C.vulpi_sidecar_read_fd(fd int, buf voidptr, cap uint) int
	fn C.vulpi_sidecar_read_fd_cancellable(fd int, buf voidptr, cap uint, stop_flag &int) int
	fn C.vulpi_sidecar_wait_pid(pid int, exit_code &int, term_signal &int) int
	fn C.close(fd int) int
	fn C.kill(pid i32, sig int) int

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

	// collect_existing_runtime_paths appends existing system runtime paths
	// needed for ELF dynamic linking under Landlock (`read_paths` + `exec_paths`).
	fn append_existing_paths(candidates []string, mut dst []string) {
		for p in candidates {
			if os.exists(p) && p !in dst {
				dst << p
			}
		}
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

	// build_sidecar_seatbelt_profile builds a macOS 15-compatible Seatbelt profile
	// importing system.sb when available and enforcing read/write/exec/network rules.
	fn build_sidecar_seatbelt_profile(policy confinement.ConfinementPolicy) string {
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

	// build_nix_c_str_array allocates a NUL-terminated `char **` array for C FFI.
	fn build_nix_c_str_array(items []string) []&char {
		mut ptrs := []&char{cap: items.len + 1}
		for s in items {
			ptrs << &char(s.str)
		}
		ptrs << unsafe { &char(nil) }
		return ptrs
	}

	// platform_spawn_confined prepares all C buffers before `fork()`, launches the
	// child process, enforces Landlock/Seccomp/rlimits/setpgid/Seatbelt, and
	// returns open pipe handles for non-blocking streaming I/O.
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
			|| policy.exec_paths.len > 0

		$if linux {
			if policy.mandatory {
				if !caps.landlock_fs && enable_landlock {
					return error('vulpi.plugins.sidecar: mandatory confinement requires Linux Landlock support')
				}
				if !caps.seccomp_bpf {
					return error('vulpi.plugins.sidecar: mandatory confinement requires Linux Seccomp-BPF support')
				}
			}
		}
		$if macos {
			if policy.mandatory && !caps.seatbelt_exec {
				return error('vulpi.plugins.sidecar: mandatory confinement requires /usr/bin/sandbox-exec on macOS')
			}
		}

		mut ll_read := policy.read_paths.clone()
		mut ll_write := policy.write_paths.clone()
		mut ll_exec := policy.exec_paths.clone()
		if cfg.executable !in ll_exec {
			ll_exec << cfg.executable
		}
		interp := detect_shebang_interpreter(cfg.executable)
		if interp != '' && interp !in ll_exec {
			ll_exec << interp
		}
		if cfg.allow_system_runtime && enable_landlock {
			$if linux {
				// CONF-10: Keep /lib* in ll_exec only (no READ_DIR unless opted in),
				// grant /dev/null RW via ll_write, /dev/urandom RO via ll_read, omit /dev/zero.
				append_existing_paths(['/etc/ld.so.cache', '/etc/ld.so.conf', '/etc/ld.so.conf.d',
					'/dev/urandom'], mut ll_read)
				append_existing_paths(['/dev/null'], mut ll_write)
				if policy.allow_read_dir_on_lib {
					append_existing_paths(['/lib', '/lib64', '/usr/lib', '/usr/lib64'], mut ll_read)
				}
				append_existing_paths(['/lib', '/lib64', '/usr/lib', '/usr/lib64'], mut ll_exec)
			}
		}
		if cfg.working_dir != '' && enable_landlock && cfg.working_dir !in ll_read
			&& cfg.working_dir !in ll_write && cfg.working_dir !in policy.owned_write_paths
			&& cfg.working_dir !in policy.append_create_paths {
			ll_read << cfg.working_dir
		}

		$if macos {
			use_seatbelt := policy.mandatory || cfg.mandatory_confinement
				|| policy.read_paths.len > 0 || policy.write_paths.len > 0
				|| policy.owned_write_paths.len > 0 || policy.append_create_paths.len > 0
				|| policy.deny_symlinks || policy.exec_paths.len > 0
				|| policy.allowed_tcp_ports.len > 0
			if use_seatbelt && caps.seatbelt_exec {
				sb_policy := confinement.ConfinementPolicy{
					...policy
					exec_paths: ll_exec
				}
				sb_profile := build_sidecar_seatbelt_profile(sb_policy)
				mut sb_args := ['/usr/bin/sandbox-exec', '-p', sb_profile, cfg.executable]
				sb_args << cfg.args
				target_exec = sb_args[0]
				full_argv = sb_args.clone()
			}
		}

		argv_c := build_nix_c_str_array(full_argv)
		envp_c := build_nix_c_str_array(cfg.env)
		ll_read_c := build_nix_c_str_array(ll_read)
		ll_write_c := build_nix_c_str_array(ll_write)
		ll_owned_c := build_nix_c_str_array(policy.owned_write_paths)
		ll_append_c := build_nix_c_str_array(policy.append_create_paths)
		ll_exec_c := build_nix_c_str_array(ll_exec)

		mut bpf_insns := []C.VulpiSidecarBpfInsn{}
		mut apply_seccomp := 0
		$if linux {
			enable_seccomp := policy.mandatory || policy.strict_seccomp || policy.deny_ptrace
				|| policy.deny_raw_sockets || policy.deny_unix_sockets || !policy.allow_network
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
				apply_seccomp = if bpf_insns.len > 0 { 1 } else { 0 }
			}
		}

		mut net_ports := policy.allowed_tcp_ports.clone()
		c_cfg := C.VulpiSidecarNixSpawnCfg{
			exec_path:             &char(target_exec.str)
			argv:                  unsafe { &&char(argv_c.data) }
			envp:                  unsafe { &&char(envp_c.data) }
			working_dir:           if cfg.working_dir != '' {
				&char(cfg.working_dir.str)
			} else {
				unsafe { &char(nil) }
			}
			isolate_pgid:          if policy.isolate_process_group { 1 } else { 0 }
			close_fds:             if policy.close_inherited_fds { 1 } else { 0 }
			mandatory:             if policy.mandatory { 1 } else { 0 }
			rlimit_as:             policy.max_memory_bytes
			rlimit_data:           policy.max_data_bytes
			rlimit_nofile:         policy.max_open_files
			rlimit_nproc:          policy.max_processes
			rlimit_cpu:            policy.max_cpu_seconds
			apply_landlock:        if enable_landlock && caps.landlock_fs { 1 } else { 0 }
			landlock_abi:          caps.landlock_abi
			allow_network:         if policy.allow_network { 1 } else { 0 }
			deny_symlinks:         if policy.deny_symlinks { 1 } else { 0 }
			ll_read_paths:         unsafe { &&char(ll_read_c.data) }
			ll_read_len:           ll_read.len
			ll_write_paths:        unsafe { &&char(ll_write_c.data) }
			ll_write_len:          ll_write.len
			ll_owned_write_paths:  unsafe { &&char(ll_owned_c.data) }
			ll_owned_write_len:    policy.owned_write_paths.len
			ll_append_paths:       unsafe { &&char(ll_append_c.data) }
			ll_append_len:         policy.append_create_paths.len
			ll_exec_paths:         unsafe { &&char(ll_exec_c.data) }
			ll_exec_len:           ll_exec.len
			net_ports:             if net_ports.len > 0 {
				unsafe { &u16(net_ports.data) }
			} else {
				unsafe { &u16(nil) }
			}
			net_ports_len:         net_ports.len
			apply_seccomp:         apply_seccomp
			seccomp_insns:         if bpf_insns.len > 0 {
				unsafe { &C.VulpiSidecarBpfInsn(bpf_insns.data) }
			} else {
				unsafe { &C.VulpiSidecarBpfInsn(nil) }
			}
			seccomp_len:           bpf_insns.len
			isolate_ipc:           if policy.isolate_ipc { 1 } else { 0 }
			allow_read_dir_on_lib: if policy.allow_read_dir_on_lib { 1 } else { 0 }
			kill_on_parent_exit:   if kill_on_parent_exit { 1 } else { 0 }
			pre_exec_fn:           pre_exec_fn
			pre_exec_ctx:          pre_exec_ctx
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
			pid:       res.pid
			pgid:      res.pgid
			stdin_fd:  res.stdin_fd
			stdout_fd: res.stdout_fd
			stderr_fd: res.stderr_fd
		}
	}

	fn platform_write_pipe(child &SpawnedChild, data []u8) !int {
		return platform_write_pipe_cancellable(child, data, unsafe { nil })
	}

	fn platform_write_pipe_cancellable(child &SpawnedChild, data []u8, cancelled &int) !int {
		if data.len == 0 {
			return 0
		}
		mut err_no := 0
		n := unsafe {
			C.vulpi_sidecar_write_fd_cancellable(child.stdin_fd, data.data, uint(data.len),
				cancelled, &err_no)
		}
		if n == -3 {
			return error('vulpi.plugins.sidecar: stdin write cancelled')
		}
		if n == -2 {
			return error('vulpi.plugins.sidecar: stdin pipe closed (EPIPE)')
		}
		if n < 0 {
			return error('vulpi.plugins.sidecar: stdin pipe write failed (${os.posix_get_error_msg(err_no)})')
		}
		return n
	}

	fn platform_read_stdout(child &SpawnedChild, mut buf []u8) int {
		return unsafe { C.vulpi_sidecar_read_fd(child.stdout_fd, buf.data, uint(buf.len)) }
	}

	fn platform_read_stdout_cancellable(child &SpawnedChild, mut buf []u8, stop_flag &int) int {
		return unsafe {
			C.vulpi_sidecar_read_fd_cancellable(child.stdout_fd, buf.data, uint(buf.len),
				stop_flag)
		}
	}

	fn platform_read_stderr(child &SpawnedChild, mut buf []u8) int {
		return unsafe { C.vulpi_sidecar_read_fd(child.stderr_fd, buf.data, uint(buf.len)) }
	}

	fn platform_read_stderr_cancellable(child &SpawnedChild, mut buf []u8, stop_flag &int) int {
		return unsafe {
			C.vulpi_sidecar_read_fd_cancellable(child.stderr_fd, buf.data, uint(buf.len),
				stop_flag)
		}
	}

	fn platform_close_stdin(mut child SpawnedChild) {
		if child.stdin_fd >= 0 {
			unsafe { C.close(child.stdin_fd) }
			child.stdin_fd = -1
		}
	}

	fn platform_close_stdout(mut child SpawnedChild) {
		if child.stdout_fd >= 0 {
			unsafe { C.close(child.stdout_fd) }
			child.stdout_fd = -1
		}
	}

	fn platform_close_stderr(mut child SpawnedChild) {
		if child.stderr_fd >= 0 {
			unsafe { C.close(child.stderr_fd) }
			child.stderr_fd = -1
		}
	}

	fn platform_wait_child(child &SpawnedChild) !ChildWaitOutcome {
		mut exit_code := 0
		mut sig := 0
		if unsafe { C.vulpi_sidecar_wait_pid(child.pid, &exit_code, &sig) } != 0 {
			return error('vulpi.plugins.sidecar: waitpid(${child.pid}) failed')
		}
		return ChildWaitOutcome{
			exit_code: exit_code
			signal:    sig
		}
	}

	fn platform_terminate_tree(child &SpawnedChild) ! {
		if child.pgid > 0 {
			confinement.terminate_process_group(child.pgid) or {}
		}
		if child.pid > 0 {
			unsafe { C.kill(i32(child.pid), C.SIGKILL) }
		}
	}

	fn platform_release_child(mut child SpawnedChild) {
		platform_close_stdin(mut child)
		platform_close_stdout(mut child)
		platform_close_stderr(mut child)
	}
}
