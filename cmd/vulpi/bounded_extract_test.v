module main

import compress.szip
import compress.zlib
import hash.crc32
import os

fn test_extract_zip_bounded_blocks_bomb_and_traversal() {
	tmp := os.join_path(os.temp_dir(), 'vulpi-bounded-zip-${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. Valid archive extracts cleanly under untrusted_limits().
	ok_zip := os.join_path(tmp, 'ok.zip')
	{
		mut z := szip.open(ok_zip, .default_compression, .write)!
		z.open_entry('dir/hello.txt')!
		z.write_entry('hello vulpi'.bytes())!
		z.close_entry()
		z.close()
	}
	ok_out := os.join_path(tmp, 'ok-out')
	os.mkdir_all(ok_out)!
	extract_zip_bounded(ok_zip, ok_out, szip.untrusted_limits())!
	assert os.read_file(os.join_path(ok_out, 'dir', 'hello.txt'))! == 'hello vulpi'

	// 2. Archive exceeding max_entry_size is rejected before exhausting RAM.
	bomb_zip := os.join_path(tmp, 'bomb.zip')
	{
		mut z := szip.open(bomb_zip, .default_compression, .write)!
		z.open_entry('big.bin')!
		z.write_entry([]u8{len: 64 * 1024, init: u8(0)})!
		z.close_entry()
		z.close()
	}
	bomb_out := os.join_path(tmp, 'bomb-out')
	os.mkdir_all(bomb_out)!
	tight := szip.Limits{
		max_entry_size: 4096
		max_total_size: 8192
		max_ratio:      50.0
	}
	if _ := extract_zip_bounded(bomb_zip, bomb_out, tight) {
		assert false, 'expected extract_zip_bounded to reject oversized/high-ratio entry'
	}

	// 3. Zip-slip traversal entry is rejected.
	slip_zip := os.join_path(tmp, 'slip.zip')
	{
		mut z := szip.open(slip_zip, .default_compression, .write)!
		z.open_entry('../escape.txt')!
		z.write_entry('bad'.bytes())!
		z.close_entry()
		z.close()
	}
	slip_out := os.join_path(tmp, 'slip-out')
	os.mkdir_all(slip_out)!
	if _ := extract_zip_bounded(slip_zip, slip_out, szip.untrusted_limits()) {
		assert false, 'expected extract_zip_bounded to reject ../ traversal entry'
	}
}

fn make_png_chunk(tag string, payload []u8) []u8 {
	mut out := []u8{cap: 12 + payload.len}
	n := u32(payload.len)
	out << u8((n >> 24) & 0xff)
	out << u8((n >> 16) & 0xff)
	out << u8((n >> 8) & 0xff)
	out << u8(n & 0xff)
	mut crc_in := []u8{cap: 4 + payload.len}
	crc_in << tag.bytes()
	crc_in << payload
	out << crc_in
	c := crc32.sum(crc_in)
	out << u8((c >> 24) & 0xff)
	out << u8((c >> 16) & 0xff)
	out << u8((c >> 8) & 0xff)
	out << u8(c & 0xff)
	return out
}

fn test_decode_png_blocks_zlib_bomb() {
	// Declare a 1x1 RGBA PNG (expected raw scanline size = 5 bytes), but stuff
	// a compressed 256 KiB payload into IDAT. zlib.decompress_bounded must reject it.
	mut png := [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
	ihdr := [
		u8(0),
		0,
		0,
		1, // width = 1
		0,
		0,
		0,
		1, // height = 1
		8, // bit depth = 8
		6, // RGBA
		0,
		0,
		0,
	]
	png << make_png_chunk('IHDR', ihdr)
	bomb_idat := zlib.compress([]u8{len: 256 * 1024, init: u8(0)})!
	png << make_png_chunk('IDAT', bomb_idat)
	png << make_png_chunk('IEND', []u8{})

	if _ := decode_png_bytes(png) {
		assert false, 'expected decode_png_bytes to reject oversized zlib IDAT stream'
	} else {
		assert err.msg().contains('zlib decompress failed')
	}
}
