module http

fn h2_fuzz_next_u64(state u64) u64 {
	mut x := state
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	return x
}

fn h2_fuzz_bytes(seed u64, max_len int) ([]u8, u64) {
	mut s := h2_fuzz_next_u64(seed)
	n := int(s % u64(max_len + 1))
	mut out := []u8{len: n}
	for i := 0; i < n; i++ {
		s = h2_fuzz_next_u64(s)
		out[i] = u8(s & 0xff)
	}
	return out, s
}

fn test_fuzz_hpack_header_limits_and_malformed_inputs() {
	mut s := u64(0x9e3779b97f4a7c15)
	// Fuzz 400 random byte slices through HPACK decoder and Huffman decoder with strict bounds.
	for _ in 0 .. 400 {
		data, next_s := h2_fuzz_bytes(s, 128)
		s = next_s
		mut dec := new_hpack_decoder(128)
		if hdrs := dec.decode(data, 16, 512) {
			assert hdrs.len <= 16
			mut total := 0
			for pair in hdrs {
				total += pair[0].len + pair[1].len + 32
			}
			assert total <= 512
		}
		if decoded := hpack_huffman_decode(data, 256) {
			assert decoded.len <= 256
		}
	}

	// Crafted HPACK bomb: repeated indexed static entries must hit header/byte limits immediately.
	mut bomb := []u8{len: 2048, init: u8(0x82)} // :method: GET repeated 2048 times
	mut bomb_dec := new_hpack_decoder(default_hpack_table_size)
	mut bomb_rejected := false
	bomb_dec.decode(bomb, 64, 4096) or { bomb_rejected = true }
	assert bomb_rejected

	// Dynamic table size update exceeding hard_max_hpack_table_size must fail.
	mut oversized_update := []u8{}
	hpack_encode_int(mut oversized_update, hard_max_hpack_table_size + 1, 5, 0x20)
	mut upd_rejected := false
	bomb_dec.decode(oversized_update, 64, 4096) or { upd_rejected = true }
	assert upd_rejected

	// Dynamic table size update appearing after a header field must fail per RFC 7541 §4.2.
	mut late_update := [u8(0x82), u8(0x20)]
	mut late_rejected := false
	bomb_dec.decode(late_update, 64, 4096) or { late_rejected = true }
	assert late_rejected
}

fn test_fuzz_h2_frame_and_flow_control_limits() {
	mut s := u64(0xd1b54a32d192ed03)
	for _ in 0 .. 400 {
		data, next_s := h2_fuzz_bytes(s, 64)
		s = next_s
		_ = parse_h2_frame_header(data) or { H2FrameHeader{} }
		if settings := parse_h2_settings(data) {
			if push := settings[h2_setting_enable_push] {
				assert push <= 1
			}
			if win := settings[h2_setting_initial_window_size] {
				assert win <= u32(h2_max_window_size)
			}
			if mfs := settings[h2_setting_max_frame_size] {
				assert mfs >= h2_default_max_frame_size && mfs <= h2_hard_max_frame_size
			}
		}
		if inc := parse_h2_window_update(data) {
			assert inc > 0 && inc <= u32(h2_max_window_size)
		}
		_ = parse_h2_rst_stream(data) or { u32(0) }
		_, _ = parse_h2_goaway(data) or { u32(0), u32(0) }
		_ = strip_h2_padding(data, true) or { []u8{} }
	}

	// Explicit flow-control boundary checks: zero increment and 31-bit overflow must fail.
	mut zero_failed := false
	parse_h2_window_update([u8(0), 0, 0, 0]) or { zero_failed = true }
	assert zero_failed

	mut zero_apply_failed := false
	apply_h2_window_update(h2_default_window_size, 0) or { zero_apply_failed = true }
	assert zero_apply_failed

	mut overflow_failed := false
	apply_h2_window_update(h2_max_window_size, 1) or { overflow_failed = true }
	assert overflow_failed

	next_ok := apply_h2_window_update(h2_default_window_size, 1024) or {
		assert false, 'expected valid window update'
		i64(0)
	}
	assert next_ok == h2_default_window_size + 1024

	// Invalid SETTINGS_MAX_FRAME_SIZE (< 16384) and ENABLE_PUSH (> 1) must fail.
	mut bad_mfs := false
	parse_h2_settings(encode_h2_settings([[u32(h2_setting_max_frame_size), u32(1024)]!])) or {
		bad_mfs = true
	}
	assert bad_mfs

	mut bad_push := false
	parse_h2_settings(encode_h2_settings([[u32(h2_setting_enable_push), u32(2)]!])) or {
		bad_push = true
	}
	assert bad_push
}
