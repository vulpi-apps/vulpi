module main

fn iso_decode_format_top_left(m QrMatrix) int {
	mut bits := 0
	for i in 0 .. 15 {
		dark := if i < 6 {
			m.at(i, 8)
		} else if i == 6 {
			m.at(7, 8)
		} else if i == 7 {
			m.at(8, 8)
		} else if i == 8 {
			m.at(8, 7)
		} else {
			m.at(8, 14 - i)
		}
		if dark {
			bits |= (1 << i)
		}
	}
	return bits
}

fn iso_decode_format_split(m QrMatrix) int {
	mut bits := 0
	for i in 0 .. 15 {
		dark := if i < 8 {
			m.at(8, m.size - 1 - i)
		} else {
			m.at(m.size - 15 + i, 8)
		}
		if dark {
			bits |= (1 << i)
		}
	}
	return bits
}

fn iso_decode_version_bits(m QrMatrix) (int, int) {
	mut v_tr := 0
	mut v_bl := 0
	for i in 0 .. 18 {
		a := i / 3
		b := m.size - 11 + (i % 3)
		if m.at(a, b) {
			v_tr |= (1 << i)
		}
		if m.at(b, a) {
			v_bl |= (1 << i)
		}
	}
	return v_tr, v_bl
}

fn iso_decode_byte_payload(m QrMatrix) ![]u8 {
	mut is_fn := []bool{len: m.size * m.size}
	mut dummy := []bool{len: m.size * m.size}
	place_function_patterns(m.version, m.size, mut dummy, mut is_fn)

	mut raw_bits := []bool{}
	mut upward := true
	mut col := m.size - 1
	for col > 0 {
		if col == 6 {
			col--
		}
		for step in 0 .. m.size {
			row := if upward { m.size - 1 - step } else { step }
			for dc in 0 .. 2 {
				c := col - dc
				if !is_fn[row * m.size + c] {
					mut bit := m.at(row, c)
					if mask_matches(m.mask, row, c) {
						bit = !bit
					}
					raw_bits << bit
				}
			}
		}
		upward = !upward
		col -= 2
	}

	spec := qr_spec(m.version, m.ecc)
	total_blocks := spec.g1_blocks + spec.g2_blocks
	total_cw := spec.data_cw + total_blocks * spec.ec_per_blk
	mut cw := []u8{cap: total_cw}
	for i in 0 .. total_cw {
		mut val := u8(0)
		for b in 0 .. 8 {
			val <<= 1
			if raw_bits[i * 8 + b] {
				val |= 1
			}
		}
		cw << val
	}

	// De-interleave Group 1 and Group 2 data blocks + ECC blocks
	mut blk_lens := []int{cap: total_blocks}
	for _ in 0 .. spec.g1_blocks {
		blk_lens << spec.g1_data_cw
	}
	for _ in 0 .. spec.g2_blocks {
		blk_lens << spec.g2_data_cw
	}
	mut data_blocks := [][]u8{len: total_blocks}
	mut ecc_blocks := [][]u8{len: total_blocks}
	mut idx := 0
	max_d := if spec.g2_blocks > 0 { spec.g2_data_cw } else { spec.g1_data_cw }
	for col_i in 0 .. max_d {
		for b_i in 0 .. total_blocks {
			if col_i < blk_lens[b_i] {
				data_blocks[b_i] << cw[idx]
				idx++
			}
		}
	}
	for _ in 0 .. spec.ec_per_blk {
		for b_i in 0 .. total_blocks {
			ecc_blocks[b_i] << cw[idx]
			idx++
		}
	}

	// Verify Reed-Solomon syndrome == 0 across every interleaved block
	exp, log := gf_tables()
	for b_i in 0 .. total_blocks {
		mut full := data_blocks[b_i].clone()
		full << ecc_blocks[b_i]
		for r_i in 0 .. spec.ec_per_blk {
			root := exp[r_i]
			mut syn := u8(0)
			for coef in full {
				syn = gf_mul(syn, root, exp, log) ^ coef
			}
			if syn != 0 {
				return error('RS syndrome non-zero in block ${b_i} root ${r_i}')
			}
		}
	}

	// Reassemble Byte-mode bitstream
	mut dbits := []bool{cap: spec.data_cw * 8}
	for blk in data_blocks {
		for byte_val in blk {
			for b := 7; b >= 0; b-- {
				dbits << (((byte_val >> b) & 1) != 0)
			}
		}
	}
	mut mode := u32(0)
	for i in 0 .. 4 {
		mode = (mode << 1) | if dbits[i] { u32(1) } else { u32(0) }
	}
	if mode != 0b0100 {
		return error('unexpected QR mode ${mode}')
	}
	cc_len := if m.version <= 9 { 8 } else { 16 }
	mut count := u32(0)
	for i in 0 .. cc_len {
		count = (count << 1) | if dbits[4 + i] { u32(1) } else { u32(0) }
	}
	mut out := []u8{cap: int(count)}
	mut pos := 4 + cc_len
	for _ in 0 .. int(count) {
		mut bv := u8(0)
		for _ in 0 .. 8 {
			bv = (bv << 1) | if dbits[pos] { u8(1) } else { u8(0) }
			pos++
		}
		out << bv
	}
	return out
}

fn test_qr_iso18004_format_info_version_info_and_roundtrip_decode() {
	payloads := [
		'http://a.co/1',
		'http://192.168.1.42:8787/install?token=deadbeef01234567',
		'https://vulpi.example.org/install?token=' + 'a'.repeat(55),
		'https://vulpi.example.org/install?v7=' + 'b'.repeat(85),
		'https://vulpi.example.org/install?v10=' + 'c'.repeat(175),
		'X'.repeat(qr_max_byte_capacity(20, .m)),
	]
	for ecc in [QrErrorLevel.l, .m] {
		for payload in payloads {
			m := qr_encode_with_ecc(payload, ecc)!
			want_fmt := bch_format_bits(ecc, m.mask)
			got_tl := iso_decode_format_top_left(m)
			got_sp := iso_decode_format_split(m)
			assert got_tl == want_fmt, 'V${m.version} (${ecc}) top-left format bits 0x${got_tl:04x} != ISO 18004 0x${want_fmt:04x}'
			assert got_sp == want_fmt, 'V${m.version} (${ecc}) split format bits 0x${got_sp:04x} != ISO 18004 0x${want_fmt:04x}'
			if m.version >= 7 {
				want_ver := bch_version_bits(m.version)
				v_tr, v_bl := iso_decode_version_bits(m)
				assert v_tr == want_ver
				assert v_bl == want_ver
			}
			decoded := iso_decode_byte_payload(m)!
			assert decoded.bytestr() == payload
		}
	}
}
