module webview

$if linux || windows {
	#include "@VMODROOT/deep_link_forward_native.h"

	fn C.vulpi_dl_listen(dir &char, name &char, status &i32) voidptr
	fn C.vulpi_dl_take(handle voidptr, buf &u8, cap i32, flags &i32) i32
	fn C.vulpi_dl_close(handle voidptr)
	fn C.vulpi_dl_send(dir &char, name &char, buf &u8, len i32) i32

	fn native_deep_link_listen(dir string, name string) !voidptr {
		mut status := i32(-1)
		handle := C.vulpi_dl_listen(dir.str, name.str, &status)
		if handle != unsafe { nil } {
			return handle
		}
		if status == 0 {
			return error('deep link: another instance is already listening')
		}
		return error('deep link: could not create a private forwarding endpoint')
	}

	// native_deep_link_take returns the payload, native flags and whether a
	// connection was accepted.
	fn native_deep_link_take(handle voidptr) (string, int, bool) {
		mut buf := []u8{len: forward_payload_cap}
		mut flags := i32(0)
		n := C.vulpi_dl_take(handle, buf.data, i32(buf.len), &flags)
		if n < 0 {
			return '', 0, false
		}
		return unsafe { tos(buf.data, int(n)).clone() }, int(flags), true
	}

	fn native_deep_link_listener_close(handle voidptr) {
		C.vulpi_dl_close(handle)
	}

	fn native_deep_link_send(dir string, name string, payload string) ! {
		if C.vulpi_dl_send(dir.str, name.str, payload.str, i32(payload.len)) != 0 {
			return error('deep link: no trusted running instance accepted the URLs')
		}
	}
}
