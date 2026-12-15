module main

fn test_qr_versions_1_to_20_module_capacity_and_structure() {
	for ecc in [QrErrorLevel.l, .m] {
		for version in 1 .. 21 {
			size := 4 * version + 17
			mut grid := []bool{len: size * size}
			mut is_fn := []bool{len: size * size}
			place_function_patterns(version, size, mut grid, mut is_fn)

			mut free_bits := 0
			for fn_bit in is_fn {
				if !fn_bit {
					free_bits++
				}
			}
			spec := qr_spec(version, ecc)
			total_cw := spec.data_cw + (spec.g1_blocks + spec.g2_blocks) * spec.ec_per_blk
			assert free_bits / 8 == total_cw, 'V${version} (${ecc}) free_bits/8=${free_bits / 8} != total_cw=${total_cw}'
		}
	}
}

fn test_qr_reed_solomon_roots_and_encode_basics() {
	// Verify RS remainder makes the full codeword polynomial divisible by every generator root alpha^i
	exp, log := gf_tables()
	data := 'http://192.168.1.42:8787/install?token=deadbeef'.bytes()
	for ec_len in [7, 10, 16, 20, 26, 30] {
		gen := rs_generator_poly(ec_len)
		rem := rs_remainder(data, gen, ec_len)
		assert rem.len == ec_len
		mut full := data.clone()
		full << rem
		for root_idx in 0 .. ec_len {
			root := exp[root_idx]
			mut val := u8(0)
			for coef in full {
				val = gf_mul(val, root, exp, log) ^ coef
			}
			assert val == 0, 'RS codeword failed root check alpha^${root_idx} for ec_len=${ec_len}'
		}
	}

	url := 'http://192.168.1.42:8787/install?token=abc123'
	m1 := qr_encode(url)!
	m2 := qr_encode(url)!
	assert m1.version >= 1 && m1.version <= 20
	assert m1.size == 4 * m1.version + 17
	assert m1.modules == m2.modules

	// Finder patterns top-left, top-right, bottom-left (7x7 outer border + 3x3 center)
	for top_left in [[0, 0], [0, m1.size - 7], [m1.size - 7, 0]] {
		tr := top_left[0]
		tc := top_left[1]
		assert m1.at(tr, tc)
		assert m1.at(tr + 3, tc + 3)
		assert !m1.at(tr + 1, tc + 1)
		assert m1.at(tr + 6, tc + 6)
	}
	// Dark module at (4*version + 9, 8)
	assert m1.at(4 * m1.version + 9, 8)
}

fn test_qr_large_payload_uses_version_ge_7_and_rejects_overflow() {
	// 350 bytes requires Version >= 12 (tests Version Info BCH placement for V>=7)
	big := 'https://vulpi.example/install?data=' + 'a'.repeat(320)
	m := qr_encode_with_ecc(big, .m)!
	assert m.version >= 7 && m.version <= 20
	assert m.size == 4 * m.version + 17

	// Empty payload -> QrEncodeError
	mut empty_err := false
	qr_encode('') or { empty_err = err is QrEncodeError }
	assert empty_err

	// Overflow (> V20 capacity) -> QrEncodeError
	too_big := 'x'.repeat(qr_max_byte_capacity(20, .m) + 1)
	mut over_err := false
	qr_encode_with_ecc(too_big, .m) or { over_err = err is QrEncodeError }
	assert over_err
}

fn test_qr_renderers_unicode_ascii_and_svg() {
	m := qr_encode('http://127.0.0.1:8787/install?token=test')!
	uni := qr_terminal_unicode(m)
	assert uni.contains('█') || uni.contains('▀') || uni.contains('▄')
	uni_lines := uni.trim_right('\n').split('\n')
	expected_rows := (m.size + 4 + 1) / 2
	assert uni_lines.len == expected_rows

	ascii := qr_terminal_ascii(m)
	assert ascii.contains('##')
	assert ascii.contains('  ')
	ascii_lines := ascii.trim_right('\n').split('\n')
	assert ascii_lines.len == m.size + 4
	assert ascii_lines[0].len == (m.size + 4) * 2

	svg := qr_svg(m)
	assert svg.starts_with('<svg xmlns="http://www.w3.org/2000/svg"')
	assert svg.contains('viewBox="0 0 ${m.size + 8} ${m.size + 8}"')
	assert svg.contains('<path fill="#000000" d="')
	assert svg.ends_with('</svg>')
}
