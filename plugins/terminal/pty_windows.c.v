// Windows ConPTY (with pipe fallback and Job Object teardown) backend for `vulpi.plugins.terminal`.
module terminal

import strings

$if windows {
	#include "@VMODROOT/terminal/pty_windows_native.h"

	@[typedef]
	struct C.VulpiTermPtyWinResult {
	mut:
		pid            i32
		process_handle voidptr
		job_handle     voidptr
		conpty_handle  voidptr
		in_write       voidptr
		out_read       voidptr
		using_conpty   i32
		err_msg        [256]u8
	}

	fn C.vulpi_term_pty_spawn_win(app_path &u16, cmd_line &u16, env_block voidptr, working_dir &u16, cols i16, rows i16, out &C.VulpiTermPtyWinResult) i32
	fn C.vulpi_term_pty_read_win(out_read voidptr, buf voidptr, cap uint, timeout_ms i32, stop_flag &i32) i32
	fn C.vulpi_term_pty_write_win(in_write voidptr, buf voidptr, len uint) i32
	fn C.vulpi_term_pty_resize_win(hpc voidptr, cols i16, rows i16) i32
	fn C.vulpi_term_pty_terminate_win(job voidptr, proc voidptr) i32
	fn C.vulpi_term_pty_wait_win(proc voidptr, blocking i32, exit_code &i32) i32
	fn C.vulpi_term_pty_close_win(hpc voidptr, in_write voidptr, out_read voidptr, job voidptr, proc voidptr)

	fn pty_platform_supported() bool {
		return true
	}

	fn quote_windows_arg(arg string) string {
		if arg.len == 0 {
			return '""'
		}
		if !arg.contains_any(' \t\n\v"') {
			return arg
		}
		mut b := strings.new_builder(arg.len + 4)
		b.write_u8(`"`)
		mut backslashes := 0
		for ch in arg {
			if ch == `\\` {
				backslashes++
			} else if ch == `"` {
				for _ in 0 .. (backslashes * 2 + 1) {
					b.write_u8(`\\`)
				}
				b.write_u8(`"`)
				backslashes = 0
			} else {
				for _ in 0 .. backslashes {
					b.write_u8(`\\`)
				}
				b.write_u8(ch)
				backslashes = 0
			}
		}
		for _ in 0 .. (backslashes * 2) {
			b.write_u8(`\\`)
		}
		b.write_u8(`"`)
		return b.str()
	}

	fn build_windows_cmdline(exec string, args []string) string {
		mut parts := []string{cap: args.len + 1}
		parts << quote_windows_arg(exec)
		for a in args {
			parts << quote_windows_arg(a)
		}
		return parts.join(' ')
	}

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

	fn pty_spawn(cfg PtySpawnConfig) !PtyProcess {
		cmd_str := build_windows_cmdline(cfg.executable, cfg.args)
		mut cmd_wide := []u16{}
		w_ptr := cmd_str.to_wide()
		unsafe {
			mut i := 0
			for w_ptr[i] != 0 {
				cmd_wide << w_ptr[i]
				i++
			}
		}
		cmd_wide << u16(0)

		env_block := build_windows_env_block(cfg.env)
		wd_wide := if cfg.working_dir != '' {
			cfg.working_dir.to_wide()
		} else {
			unsafe { &u16(nil) }
		}

		mut res := C.VulpiTermPtyWinResult{}
		rc := unsafe {
			C.vulpi_term_pty_spawn_win(cfg.executable.to_wide(), &cmd_wide[0],
				voidptr(env_block.data), wd_wide, i16(cfg.cols), i16(cfg.rows), &res)
		}
		if rc != 0 {
			msg := unsafe { cstring_to_vstring(&char(&res.err_msg[0])) }
			return error('vulpi.plugins.terminal: Windows PTY spawn failed: ${msg}')
		}
		return PtyProcess{
			pid:           int(res.pid)
			pgid:          int(res.pid)
			proc_handle:   res.process_handle
			job_handle:    res.job_handle
			conpty_handle: res.conpty_handle
			in_write:      res.in_write
			out_read:      res.out_read
			using_conpty:  res.using_conpty != 0
		}
	}

	fn pty_read(proc &PtyProcess, mut buf []u8, timeout_ms int, stop_flag &i32) int {
		if isnil(proc.out_read) || buf.len == 0 {
			return -1
		}
		return int(unsafe {
			C.vulpi_term_pty_read_win(proc.out_read, buf.data, uint(buf.len), i32(timeout_ms),
				stop_flag)
		})
	}

	fn pty_write(proc &PtyProcess, data []u8) !int {
		if isnil(proc.in_write) {
			return error('vulpi.plugins.terminal: PTY closed')
		}
		n := int(unsafe { C.vulpi_term_pty_write_win(proc.in_write, data.data, uint(data.len)) })
		if n < 0 {
			return error('vulpi.plugins.terminal: Windows PTY write failed')
		}
		return n
	}

	fn pty_resize(proc &PtyProcess, cols int, rows int) ! {
		rc := unsafe { C.vulpi_term_pty_resize_win(proc.conpty_handle, i16(cols), i16(rows)) }
		if rc != 0 {
			return error('vulpi.plugins.terminal: Windows ConPTY resize failed')
		}
	}

	fn pty_signal(proc &PtyProcess, sig int) ! {
		if sig == 2 && !isnil(proc.in_write) {
			// Send ETX (^C) to ConPTY input for SIGINT.
			ctrl_c := [u8(0x03)]
			_ = pty_write(proc, ctrl_c) or { 0 }
			return
		}
		unsafe { C.vulpi_term_pty_terminate_win(proc.job_handle, proc.proc_handle) }
	}

	fn pty_wait(proc &PtyProcess, blocking bool) PtyWaitResult {
		mut code := i32(0)
		rc := unsafe {
			C.vulpi_term_pty_wait_win(proc.proc_handle, if blocking { i32(1) } else { i32(0) },
				&code)
		}
		if rc == 1 {
			return PtyWaitResult{
				exited:    true
				exit_code: int(code)
				signal:    0
			}
		}
		return PtyWaitResult{
			exited: false
		}
	}

	fn pty_close(mut proc PtyProcess) {
		unsafe {
			C.vulpi_term_pty_close_win(proc.conpty_handle, proc.in_write, proc.out_read,
				proc.job_handle, proc.proc_handle)
		}
		proc.conpty_handle = unsafe { nil }
		proc.in_write = unsafe { nil }
		proc.out_read = unsafe { nil }
		proc.job_handle = unsafe { nil }
		proc.proc_handle = unsafe { nil }
	}

	fn pty_signal_number(name string) !int {
		match name.trim_space().to_upper() {
			'', 'TERM', 'SIGTERM' { return 15 }
			'INT', 'SIGINT' { return 2 }
			'KILL', 'SIGKILL' { return 9 }
			'HUP', 'SIGHUP' { return 1 }
			'QUIT', 'SIGQUIT' { return 3 }
			else { return error('vulpi.plugins.terminal: unsupported signal "${name}"') }
		}
	}
}
