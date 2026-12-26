// Stub PTY backend for mobile and non-desktop targets (Android, iOS, WASM).
// The VT state engine (`BuiltinVtEngine`) remains fully functional on all targets.
module terminal

$if !((linux && !android) || macos || windows) {
	fn pty_platform_supported() bool {
		return false
	}

	fn pty_spawn(_cfg PtySpawnConfig) !PtyProcess {
		return error('vulpi.plugins.terminal: interactive PTY spawning is unsupported on this platform')
	}

	fn pty_read(_proc &PtyProcess, mut _buf []u8, _timeout_ms int, _stop_flag &i32) int {
		return -1
	}

	fn pty_write(_proc &PtyProcess, _data []u8) !int {
		return error('vulpi.plugins.terminal: PTY unsupported on this platform')
	}

	fn pty_resize(_proc &PtyProcess, _cols int, _rows int) ! {
		return error('vulpi.plugins.terminal: PTY unsupported on this platform')
	}

	fn pty_signal(_proc &PtyProcess, _sig int) ! {
		return error('vulpi.plugins.terminal: PTY unsupported on this platform')
	}

	fn pty_wait(_proc &PtyProcess, _blocking bool) PtyWaitResult {
		return PtyWaitResult{
			exited: true
		}
	}

	fn pty_close(mut _proc PtyProcess) {}

	fn pty_signal_number(name string) !int {
		match name.trim_space().to_upper() {
			'', 'TERM', 'SIGTERM' { return 15 }
			'INT', 'SIGINT' { return 2 }
			'KILL', 'SIGKILL' { return 9 }
			else { return error('vulpi.plugins.terminal: unsupported signal "${name}"') }
		}
	}
}
