module webview

import os

$if linux {
	fn C.g_input_stream_read(stream voidptr, buffer voidptr, count uint, cancellable voidptr, err voidptr) int
	fn C.g_input_stream_close(stream voidptr, cancellable voidptr, err voidptr) bool
	fn C.g_cancellable_new() voidptr
	fn C.g_cancellable_cancel(cancellable voidptr)
}

fn test_bounded_stream_stops_at_range_end() ! {
	$if linux {
		path := os.join_path(os.temp_dir(), 'vulpi-range-${os.getpid()}.bin')
		os.write_file(path, '0123456789')!
		defer { os.rm(path) or { panic(err) } }
		stream := C.vulpi_gtk_open_bounded_file_stream(path.str, 3, 5)
		assert stream != unsafe { nil }
		defer { C.g_object_unref(stream) }
		mut buf := []u8{len: 8}
		unsafe {
			assert C.g_input_stream_read(stream, buf.data, 2, nil, nil) == 2
			assert buf[..2].bytestr() == '34'
			assert C.g_input_stream_read(stream, buf.data, 8, nil, nil) == 3
			assert buf[..3].bytestr() == '567'
			assert C.g_input_stream_read(stream, buf.data, 8, nil, nil) == 0
			assert C.g_input_stream_close(stream, nil, nil)
		}
	}
}

fn test_bounded_stream_cancel_does_not_consume_bytes() ! {
	$if linux {
		path := os.join_path(os.temp_dir(), 'vulpi-cancel-${os.getpid()}.bin')
		os.write_file(path, 'abc')!
		defer { os.rm(path) or { panic(err) } }
		stream := C.vulpi_gtk_open_bounded_file_stream(path.str, 1, 5)
		assert stream != unsafe { nil }
		defer { C.g_object_unref(stream) }
		cancel := C.g_cancellable_new()
		defer { C.g_object_unref(cancel) }
		C.g_cancellable_cancel(cancel)
		mut buf := []u8{len: 5}
		unsafe {
			assert C.g_input_stream_read(stream, buf.data, 5, cancel, nil) == -1
			assert C.g_input_stream_read(stream, buf.data, 5, nil, nil) == 2
			assert buf[..2].bytestr() == 'bc'
			assert C.g_input_stream_read(stream, buf.data, 5, nil, nil) == 0
		}
	}
}

fn test_bounded_stream_rejects_directory() {
	$if linux {
		path := os.temp_dir()
		assert C.vulpi_gtk_open_bounded_file_stream(path.str, 0, 1) == unsafe { nil }
	}
}

fn test_bounded_stream_rejects_offset_overflow() {
	$if linux {
		path := os.executable()
		assert C.vulpi_gtk_open_bounded_file_stream(path.str, u64(0x7fffffffffffffff), 2) == unsafe { nil }
	}
}
