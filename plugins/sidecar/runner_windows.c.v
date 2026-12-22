// Windows Win32 process runner for `vulpi.plugins.sidecar`, isolating child
// trees inside Job Objects (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) and clean
// UTF-16 environment blocks.
module sidecar

import vulpi.plugins.confinement

$if windows {
	#include "@VMODROOT/sidecar/runner_windows_native.h"

	@[typedef]
	struct C.VulpiSidecarWinSpawnResult {
	mut:
		pid            i32
		process_handle voidptr
		job_handle     voidptr
		stdin_handle   voidptr
		stdout_handle  voidptr
		stderr_handle  voidptr
		err_msg        [256]u8
	}

	fn C.vulpi_sidecar_win_spawn(app_path &u16, cmd_line &u16, env_block voidptr, working_dir &u16, mandatory i32, max_mem u64, max_procs u64, max_cpu u64, out &C.VulpiSidecarWinSpawnResult) i32
	fn C.vulpi_sidecar_win_write(h voidptr, buf voidptr, len uint) i32
	fn C.vulpi_sidecar_win_read(h voidptr, buf voidptr, cap uint) i32
	fn C.vulpi_sidecar_win_wait(proc voidptr, exit_code &i32) i32
	fn C.vulpi_sidecar_win_terminate_tree(job voidptr, proc voidptr)
	fn C.vulpi_sidecar_win_close_handle(h voidptr)

	// quote_windows_arg quotes a Windows CreateProcessW argument token cleanly.
	fn quote_windows_arg(arg string) string {
		if arg.len == 0 {
			return '""'
		}
		needs_quote := arg.contains_any(' \t\n\v"')
		if !needs_quote {
			return arg
		}
		mut out := []u8{cap: arg.len + 8}
		out << `"`
		mut backslashes := 0
		for ch in arg.bytes() {
			if ch == `\\` {
				backslashes++
			} else if ch == `"` {
				for _ in 0 .. (backslashes * 2 + 1) {
					out << `\\`
				}
				out << `"`
				backslashes = 0
			} else {
				for _ in 0 .. backslashes {
					out << `\\`
				}
				backslashes = 0
				out << ch
			}
		}
		for _ in 0 .. (backslashes * 2) {
			out << `\\`
		}
		out << `"`
		return out.bytestr()
	}

	// build_windows_env_block creates a double-NUL-terminated UTF-16 block.
	fn build_windows_env_block(env []string) []u16 {
		mut units := []u16{}
		for entry in env {
			wide := entry.to_wide()
			unsafe {
				mut i := 0
				for wide[i] != 0 {
					units << wide[i]
					i++
				}
			}
			units << u16(0)
		}
		if units.len == 0 {
			units << u16(0)
		}
		units << u16(0)
		return units
	}

	// platform_spawn_confined spawns a suspended Win32 child, assigns it to a
	// Job Object before resuming, and returns pipe handles for streaming I/O.
	fn platform_spawn_confined(cfg SpawnProcessConfig) !SpawnedChild {
		mut policy := cfg.confinement
		if cfg.mandatory_confinement && !policy.mandatory {
			policy = confinement.ConfinementPolicy{
				...cfg.confinement
				mandatory: true
			}
		}
		confinement.validate_policy(policy)!

		mut quoted_args := [quote_windows_arg(cfg.executable)]
		for a in cfg.args {
			quoted_args << quote_windows_arg(a)
		}
		cmd_str := quoted_args.join(' ')
		env_block := build_windows_env_block(cfg.env)
		wd_wide := if cfg.working_dir != '' {
			cfg.working_dir.to_wide()
		} else {
			unsafe { &u16(nil) }
		}
		mut res := C.VulpiSidecarWinSpawnResult{}
		rc := unsafe {
			C.vulpi_sidecar_win_spawn(cfg.executable.to_wide(), cmd_str.to_wide(),
				voidptr(env_block.data), wd_wide, if policy.mandatory { i32(1) } else { i32(0) },
				policy.max_memory_bytes, policy.max_processes, policy.max_cpu_seconds, &res)
		}
		if rc != 0 {
			err_str := unsafe { cstring_to_vstring(&char(&res.err_msg[0])) }
			return error(if err_str != '' {
				err_str
			} else {
				'vulpi.plugins.sidecar: Windows spawn failed'
			})
		}
		return SpawnedChild{
			pid:           int(res.pid)
			pgid:          int(res.pid)
			proc_handle:   res.process_handle
			job_handle:    res.job_handle
			stdin_handle:  res.stdin_handle
			stdout_handle: res.stdout_handle
			stderr_handle: res.stderr_handle
		}
	}

	fn platform_write_pipe(child &SpawnedChild, data []u8) !int {
		if data.len == 0 {
			return 0
		}
		n := unsafe { C.vulpi_sidecar_win_write(child.stdin_handle, data.data, uint(data.len)) }
		if n < 0 {
			return error('vulpi.plugins.sidecar: Windows stdin write failed')
		}
		return int(n)
	}

	fn platform_read_stdout(child &SpawnedChild, mut buf []u8) int {
		return int(unsafe { C.vulpi_sidecar_win_read(child.stdout_handle, buf.data, uint(buf.len)) })
	}

	fn platform_read_stderr(child &SpawnedChild, mut buf []u8) int {
		return int(unsafe { C.vulpi_sidecar_win_read(child.stderr_handle, buf.data, uint(buf.len)) })
	}

	fn platform_close_stdin(mut child SpawnedChild) {
		if !isnil(child.stdin_handle) {
			unsafe { C.vulpi_sidecar_win_close_handle(child.stdin_handle) }
			child.stdin_handle = unsafe { nil }
		}
	}

	fn platform_close_stdout(mut child SpawnedChild) {
		if !isnil(child.stdout_handle) {
			unsafe { C.vulpi_sidecar_win_close_handle(child.stdout_handle) }
			child.stdout_handle = unsafe { nil }
		}
	}

	fn platform_close_stderr(mut child SpawnedChild) {
		if !isnil(child.stderr_handle) {
			unsafe { C.vulpi_sidecar_win_close_handle(child.stderr_handle) }
			child.stderr_handle = unsafe { nil }
		}
	}

	fn platform_wait_child(child &SpawnedChild) !ChildWaitOutcome {
		mut code := i32(0)
		if unsafe { C.vulpi_sidecar_win_wait(child.proc_handle, &code) } != 0 {
			return error('vulpi.plugins.sidecar: WaitForSingleObject failed')
		}
		return ChildWaitOutcome{
			exit_code: int(code)
		}
	}

	fn platform_terminate_tree(child &SpawnedChild) ! {
		unsafe { C.vulpi_sidecar_win_terminate_tree(child.job_handle, child.proc_handle) }
	}

	fn platform_release_child(mut child SpawnedChild) {
		platform_close_stdin(mut child)
		platform_close_stdout(mut child)
		platform_close_stderr(mut child)
		if !isnil(child.proc_handle) {
			unsafe { C.vulpi_sidecar_win_close_handle(child.proc_handle) }
			child.proc_handle = unsafe { nil }
		}
		if !isnil(child.job_handle) {
			unsafe { C.vulpi_sidecar_win_close_handle(child.job_handle) }
			child.job_handle = unsafe { nil }
		}
	}
}
