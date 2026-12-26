// POSIX (Linux and macOS) real PTY process backend for `vulpi.plugins.terminal`.
module terminal

$if (linux && !android) || macos {
	#include "@VMODROOT/terminal/pty_nix_native.h"

	@[typedef]
	struct C.VulpiTermPtyNixResult {
	mut:
		pid       i32
		pgid      i32
		master_fd i32
		err_msg   [256]u8
	}

	fn C.vulpi_term_pty_spawn_nix(exec_path &char, argv &&char, envp &&char, working_dir &char, cols u16, rows u16, out &C.VulpiTermPtyNixResult) i32
	fn C.vulpi_term_pty_read_nix(master_fd i32, buf voidptr, cap uint, timeout_ms i32, stop_flag &i32) i32
	fn C.vulpi_term_pty_write_nix(master_fd i32, buf voidptr, len uint) i32
	fn C.vulpi_term_pty_resize_nix(master_fd i32, pgid i32, cols u16, rows u16) i32
	fn C.vulpi_term_pty_signal_nix(pgid i32, pid i32, sig i32) i32
	fn C.vulpi_term_pty_wait_nix(pid i32, blocking i32, exit_code &i32, term_signal &i32) i32
	fn C.vulpi_term_pty_close_fd(fd i32)

	fn pty_platform_supported() bool {
		return true
	}

	fn pty_spawn(cfg PtySpawnConfig) !PtyProcess {
		mut argv_strs := []string{cap: cfg.args.len + 1}
		argv_strs << cfg.executable
		for a in cfg.args {
			argv_strs << a
		}
		mut argv_ptrs := []&char{cap: argv_strs.len + 1}
		for s in argv_strs {
			argv_ptrs << s.str
		}
		argv_ptrs << unsafe { &char(nil) }

		mut envp_ptrs := []&char{cap: cfg.env.len + 1}
		for e in cfg.env {
			envp_ptrs << e.str
		}
		envp_ptrs << unsafe { &char(nil) }

		wd := if cfg.working_dir != '' { cfg.working_dir.str } else { unsafe { &char(nil) } }
		mut res := C.VulpiTermPtyNixResult{}
		rc := unsafe {
			C.vulpi_term_pty_spawn_nix(cfg.executable.str, &argv_ptrs[0], &envp_ptrs[0], wd,
				u16(cfg.cols), u16(cfg.rows), &res)
		}
		if rc != 0 {
			msg := unsafe { cstring_to_vstring(&char(&res.err_msg[0])) }
			return error('vulpi.plugins.terminal: PTY spawn failed: ${msg}')
		}
		return PtyProcess{
			pid:       int(res.pid)
			pgid:      int(res.pgid)
			master_fd: res.master_fd
		}
	}

	fn pty_read(proc &PtyProcess, mut buf []u8, timeout_ms int, stop_flag &i32) int {
		if proc.master_fd < 0 || buf.len == 0 {
			return -1
		}
		return int(unsafe {
			C.vulpi_term_pty_read_nix(proc.master_fd, buf.data, uint(buf.len), i32(timeout_ms),
				stop_flag)
		})
	}

	fn pty_write(proc &PtyProcess, data []u8) !int {
		if proc.master_fd < 0 {
			return error('vulpi.plugins.terminal: PTY closed')
		}
		n := int(unsafe { C.vulpi_term_pty_write_nix(proc.master_fd, data.data, uint(data.len)) })
		if n < 0 {
			return error('vulpi.plugins.terminal: PTY write failed')
		}
		return n
	}

	fn pty_resize(proc &PtyProcess, cols int, rows int) ! {
		if proc.master_fd < 0 {
			return error('vulpi.plugins.terminal: PTY closed')
		}
		rc := unsafe {
			C.vulpi_term_pty_resize_nix(proc.master_fd, i32(proc.pgid), u16(cols), u16(rows))
		}
		if rc != 0 {
			return error('vulpi.plugins.terminal: PTY resize failed')
		}
	}

	fn pty_signal(proc &PtyProcess, sig int) ! {
		if proc.pid <= 0 {
			return error('vulpi.plugins.terminal: invalid process id')
		}
		rc := unsafe { C.vulpi_term_pty_signal_nix(i32(proc.pgid), i32(proc.pid), i32(sig)) }
		if rc != 0 {
			return error('vulpi.plugins.terminal: failed to send signal ${sig}')
		}
	}

	fn pty_wait(proc &PtyProcess, blocking bool) PtyWaitResult {
		if proc.pid <= 0 {
			return PtyWaitResult{
				exited: true
			}
		}
		mut code := i32(0)
		mut sig := i32(0)
		rc := unsafe {
			C.vulpi_term_pty_wait_nix(i32(proc.pid), if blocking { i32(1) } else { i32(0) }, &code,
				&sig)
		}
		if rc == 1 {
			return PtyWaitResult{
				exited:    true
				exit_code: int(code)
				signal:    int(sig)
			}
		}
		return PtyWaitResult{
			exited: false
		}
	}

	fn pty_close(mut proc PtyProcess) {
		if proc.master_fd >= 0 {
			unsafe { C.vulpi_term_pty_close_fd(proc.master_fd) }
			proc.master_fd = -1
		}
	}

	fn pty_signal_number(name string) !int {
		match name.trim_space().to_upper() {
			'', 'TERM', 'SIGTERM' { return 15 }
			'INT', 'SIGINT' { return 2 }
			'KILL', 'SIGKILL' { return 9 }
			'HUP', 'SIGHUP' { return 1 }
			'QUIT', 'SIGQUIT' { return 3 }
			'STOP', 'SIGSTOP' { return 19 }
			'CONT', 'SIGCONT' { return 18 }
			else { return error('vulpi.plugins.terminal: unsupported signal "${name}"') }
		}
	}
}
