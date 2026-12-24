// Native C FFI bindings for the per-user single-instance forwarding channel.
module single_instance

$if linux || macos || windows {
	#flag windows -ladvapi32
	#include "@VMODROOT/single_instance/single_instance_native.h"

	fn C.vulpi_si_listen(dir &char, name &char, status &i32) voidptr
	fn C.vulpi_si_poll_take(handle voidptr, buf &char, cap i32, timeout_ms i32, flags &i32) i32
	fn C.vulpi_si_close(handle voidptr)
	fn C.vulpi_si_send(dir &char, name &char, buf &char, len i32) i32
}

fn native_si_listen(dir string, name string) !(voidptr, bool) {
	$if linux || macos || windows {
		mut status := i32(-1)
		handle := unsafe { C.vulpi_si_listen(&char(dir.str), &char(name.str), &status) }
		if status == 1 && handle != unsafe { nil } {
			return handle, true
		}
		if status == 0 {
			return unsafe { nil }, false
		}
		return error('single_instance: failed to initialize per-user IPC endpoint (status=${status})')
	} $else {
		return error('single_instance: unsupported on this platform')
	}
}

fn native_si_poll_take(handle voidptr, timeout_ms int) (string, int, bool) {
	$if linux || macos || windows {
		mut buf := []u8{len: max_payload_bytes}
		mut flags := i32(0)
		n := unsafe { C.vulpi_si_poll_take(handle, &char(buf.data), i32(max_payload_bytes), i32(timeout_ms), &flags) }
		if n < 0 {
			return '', 0, false
		}
		return buf[..int(n)].bytestr(), int(flags), true
	} $else {
		return '', 0, false
	}
}

fn native_si_close(handle voidptr) {
	$if linux || macos || windows {
		if handle != unsafe { nil } {
			unsafe { C.vulpi_si_close(handle) }
		}
	}
}

fn native_si_send(dir string, name string, payload string) ! {
	$if linux || macos || windows {
		rc := unsafe { C.vulpi_si_send(&char(dir.str), &char(name.str), &char(payload.str), i32(payload.len)) }
		if rc != 0 {
			return error('single_instance: failed to forward launch payload to running instance')
		}
	} $else {
		return error('single_instance: unsupported on this platform')
	}
}
