module webview

import os

$if darwin {
	#include "@VMODROOT/stream_range_darwin_test.h"

	fn C.vulpi_range_test_receiver() voidptr
	fn C.vulpi_range_test_release(receiver voidptr)
	fn C.vulpi_range_test_matches(receiver voidptr, expected &u8, length u64) int
	fn C.vulpi_darwin_stream_range(receiver voidptr, path &char, start u64, end u64) int
	fn C.vulpi_range_test_start_async_reply(receiver voidptr, path &char, start u64, end u64, stop_after_chunks i32)
	fn C.vulpi_range_test_pump_until_done(receiver voidptr, timeout_sec f64) i32
	fn C.vulpi_range_test_async_stats(receiver voidptr, out_finished &i32, out_failed &i32, out_after_stop &i32, out_off_main &i32, out_chunk_count &i32) i32
	fn C.vulpi_darwin_nav_delegate_supports_open_panel() i32
}

fn test_darwin_stream_retained_chunks_preserve_exact_slice() ! {
	$if darwin {
		path := os.join_path(os.temp_dir(), 'vulpi-range-${os.getpid()}.bin')
		data := []u8{len: 524320, init: u8(index % 251)}
		os.write_file_array(path, data)!
		defer { os.rm(path) or { panic(err) } }
		receiver := C.vulpi_range_test_receiver()
		defer { C.vulpi_range_test_release(receiver) }
		assert C.vulpi_darwin_stream_range(receiver, path.str, 7, 524308) == 0
		expected := data[7..524309]
		assert C.vulpi_range_test_matches(receiver, expected.data, u64(expected.len)) == 1
	}
}

fn test_darwin_stream_reports_early_eof() ! {
	$if darwin {
		path := os.join_path(os.temp_dir(), 'vulpi-short-${os.getpid()}.bin')
		os.write_file(path, 'abc')!
		defer { os.rm(path) or { panic(err) } }
		receiver := C.vulpi_range_test_receiver()
		defer { C.vulpi_range_test_release(receiver) }
		assert C.vulpi_darwin_stream_range(receiver, path.str, 1, 100) != 0
		assert C.vulpi_range_test_matches(receiver, c'bc', 2) == 1
	}
}

// test_darwin_async_file_streaming_and_cancellation verifies #227 and #226 on macOS.
fn test_darwin_async_file_streaming_and_cancellation() ! {
	$if darwin {
		// #226: UI delegate implements runOpenPanelWithParameters:.
		assert C.vulpi_darwin_nav_delegate_supports_open_panel() == 1

		// #227: background file streaming preserves exact bytes and runs task callbacks on main thread.
		path := os.join_path(os.temp_dir(), 'vulpi-async-range-${os.getpid()}.bin')
		data := []u8{len: 800000, init: u8((index * 7) % 251)}
		os.write_file_array(path, data)!
		defer { os.rm(path) or { panic(err) } }

		receiver := C.vulpi_range_test_receiver()
		defer { C.vulpi_range_test_release(receiver) }
		C.vulpi_range_test_start_async_reply(receiver, path.str, 13, 799990, 0)
		assert C.vulpi_range_test_pump_until_done(receiver, 5.0) == 1
		mut finished := i32(0)
		mut failed := i32(0)
		mut after_stop := i32(0)
		mut off_main := i32(0)
		mut chunk_count := i32(0)
		assert C.vulpi_range_test_async_stats(receiver, &finished, &failed, &after_stop,
			&off_main, &chunk_count) == 1
		assert finished == 1
		assert failed == 0
		assert after_stop == 0
		assert off_main == 0
		assert chunk_count >= 3
		expected := data[13..799991]
		assert C.vulpi_range_test_matches(receiver, expected.data, u64(expected.len)) == 1

		// #227: stopping a task after chunk 1 aborts the background read and never messages it again.
		stop_recv := C.vulpi_range_test_receiver()
		defer { C.vulpi_range_test_release(stop_recv) }
		C.vulpi_range_test_start_async_reply(stop_recv, path.str, 0, u64(data.len - 1), 1)
		assert C.vulpi_range_test_pump_until_done(stop_recv, 5.0) == 1
		mut s_fin := i32(0)
		mut s_fail := i32(0)
		mut s_after := i32(0)
		mut s_off := i32(0)
		mut s_chunks := i32(0)
		assert C.vulpi_range_test_async_stats(stop_recv, &s_fin, &s_fail, &s_after, &s_off,
			&s_chunks) == 1
		assert s_fin == 0
		assert s_fail == 0
		assert s_after == 0
		assert s_off == 0
		assert s_chunks == 1
	}
}
