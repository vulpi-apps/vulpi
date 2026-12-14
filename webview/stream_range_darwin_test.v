module webview

import os

$if darwin {
	#include "@VMODROOT/stream_range_darwin_test.h"

	fn C.vulpi_range_test_receiver() voidptr
	fn C.vulpi_range_test_release(receiver voidptr)
	fn C.vulpi_range_test_matches(receiver voidptr, expected &u8, length u64) int
	fn C.vulpi_darwin_stream_range(receiver voidptr, path &char, start u64, end u64) int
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
