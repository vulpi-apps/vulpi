// Pure-V ISO/IEC 18004 QR Code encoder (Byte mode, Versions 1-20, ECC Levels
// L & M, GF(256) Reed-Solomon, 8-mask ISO penalty evaluation) and terminal
// Unicode half-block / ASCII / SVG renderers with zero external dependencies.
module main

import strings

// QrErrorLevel selects the ISO/IEC 18004 error-correction level.
pub enum QrErrorLevel {
	l
	m
}

// QrEncodeError is returned when a QR payload is empty or exceeds Version 20 capacity.
pub struct QrEncodeError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the QrEncodeError message (IError).
pub fn (e QrEncodeError) msg() string {
	return e.message
}

// code returns 1 for QrEncodeError (IError).
pub fn (e QrEncodeError) code() int {
	return 1
}

// QrMatrix holds the encoded QR symbol grid (`true` = dark module).
pub struct QrMatrix {
pub:
	// version is the ISO/IEC 18004 symbol version (1..20).
	version int
	// size is the grid width and height (`4 * version + 17`).
	size int
	// ecc is the error-correction level used (`l` or `m`).
	ecc QrErrorLevel
	// mask is the winning mask pattern index (`0..7`).
	mask int
	// modules stores row-major `size * size` boolean modules (`true` = dark).
	modules []bool
}

// at returns whether the module at `(row, col)` is dark (`false` out of bounds).
pub fn (m QrMatrix) at(row int, col int) bool {
	if row < 0 || row >= m.size || col < 0 || col >= m.size {
		return false
	}
	return m.modules[row * m.size + col]
}

struct QrVersionSpec {
	data_cw    int
	ec_per_blk int
	g1_blocks  int
	g1_data_cw int
	g2_blocks  int
	g2_data_cw int
}

const qr_specs_l = [
	QrVersionSpec{19, 7, 1, 19, 0, 0}, // V1
	QrVersionSpec{34, 10, 1, 34, 0, 0}, // V2
	QrVersionSpec{55, 15, 1, 55, 0, 0}, // V3
	QrVersionSpec{80, 20, 1, 80, 0, 0}, // V4
	QrVersionSpec{108, 26, 1, 108, 0, 0}, // V5
	QrVersionSpec{136, 18, 2, 68, 0, 0}, // V6
	QrVersionSpec{156, 20, 2, 78, 0, 0}, // V7
	QrVersionSpec{194, 24, 2, 97, 0, 0}, // V8
	QrVersionSpec{232, 30, 2, 116, 0, 0}, // V9
	QrVersionSpec{274, 18, 2, 68, 2, 69}, // V10
	QrVersionSpec{324, 20, 4, 81, 0, 0}, // V11
	QrVersionSpec{370, 24, 2, 92, 2, 93}, // V12
	QrVersionSpec{428, 26, 4, 107, 0, 0}, // V13
	QrVersionSpec{461, 30, 3, 115, 1, 116}, // V14
	QrVersionSpec{523, 22, 5, 87, 1, 88}, // V15
	QrVersionSpec{589, 24, 5, 98, 1, 99}, // V16
	QrVersionSpec{647, 28, 1, 107, 5, 108}, // V17
	QrVersionSpec{721, 30, 5, 120, 1, 121}, // V18
	QrVersionSpec{795, 28, 3, 113, 4, 114}, // V19
	QrVersionSpec{861, 28, 3, 107, 5, 108}, // V20
]

const qr_specs_m = [
	QrVersionSpec{16, 10, 1, 16, 0, 0}, // V1
	QrVersionSpec{28, 16, 1, 28, 0, 0}, // V2
	QrVersionSpec{44, 26, 1, 44, 0, 0}, // V3
	QrVersionSpec{64, 18, 2, 32, 0, 0}, // V4
	QrVersionSpec{86, 24, 2, 43, 0, 0}, // V5
	QrVersionSpec{108, 16, 4, 27, 0, 0}, // V6
	QrVersionSpec{124, 18, 4, 31, 0, 0}, // V7
	QrVersionSpec{154, 22, 2, 38, 2, 39}, // V8
	QrVersionSpec{182, 22, 3, 36, 2, 37}, // V9
	QrVersionSpec{216, 26, 4, 43, 1, 44}, // V10
	QrVersionSpec{254, 30, 1, 50, 4, 51}, // V11
	QrVersionSpec{290, 22, 6, 36, 2, 37}, // V12
	QrVersionSpec{334, 22, 8, 37, 1, 38}, // V13
	QrVersionSpec{365, 24, 4, 40, 5, 41}, // V14
	QrVersionSpec{415, 24, 5, 41, 5, 42}, // V15
	QrVersionSpec{453, 28, 7, 45, 3, 46}, // V16
	QrVersionSpec{507, 28, 10, 46, 1, 47}, // V17
	QrVersionSpec{563, 26, 9, 43, 4, 44}, // V18
	QrVersionSpec{627, 26, 3, 44, 11, 45}, // V19
	QrVersionSpec{669, 26, 3, 41, 13, 42}, // V20
]

fn qr_spec(version int, ecc QrErrorLevel) QrVersionSpec {
	idx := version - 1
	return match ecc {
		.l { qr_specs_l[idx] }
		.m { qr_specs_m[idx] }
	}
}

fn qr_alignment_positions(version int) []int {
	return match version {
		1 { []int{} }
		2 { [6, 18] }
		3 { [6, 22] }
		4 { [6, 26] }
		5 { [6, 30] }
		6 { [6, 34] }
		7 { [6, 22, 38] }
		8 { [6, 24, 42] }
		9 { [6, 26, 46] }
		10 { [6, 28, 50] }
		11 { [6, 30, 54] }
		12 { [6, 32, 58] }
		13 { [6, 34, 62] }
		14 { [6, 26, 46, 66] }
		15 { [6, 26, 48, 70] }
		16 { [6, 26, 50, 74] }
		17 { [6, 30, 54, 78] }
		18 { [6, 30, 56, 82] }
		19 { [6, 30, 58, 86] }
		20 { [6, 34, 62, 90] }
		else { []int{} }
	}
}

// qr_max_byte_capacity returns the maximum UTF-8 byte length encodable in
// Byte mode for `version` (`1..20`) and `ecc`.
pub fn qr_max_byte_capacity(version int, ecc QrErrorLevel) int {
	if version < 1 || version > 20 {
		return 0
	}
	spec := qr_spec(version, ecc)
	total_bits := spec.data_cw * 8
	cc_bits := if version <= 9 { 8 } else { 16 }
	avail := total_bits - 4 - cc_bits
	return if avail > 0 { avail / 8 } else { 0 }
}

// qr_encode encodes `payload` into a QR Code matrix using ECC Level M by default.
pub fn qr_encode(payload string) !QrMatrix {
	return qr_encode_with_ecc(payload, .m)
}

// qr_encode_with_ecc encodes `payload` in ISO/IEC 18004 Byte mode using `ecc`
// (`l` or `m`), selecting the smallest Version (1..20) that fits `payload`.
pub fn qr_encode_with_ecc(payload string, ecc QrErrorLevel) !QrMatrix {
	data := payload.bytes()
	if data.len == 0 {
		return QrEncodeError{
			message: 'QR payload must not be empty'
		}
	}
	mut version := 0
	for v in 1 .. 21 {
		if data.len <= qr_max_byte_capacity(v, ecc) {
			version = v
			break
		}
	}
	if version == 0 {
		max_cap := qr_max_byte_capacity(20, ecc)
		return QrEncodeError{
			message: 'QR payload length (${data.len} bytes) exceeds Version 20 capacity (${max_cap} bytes)'
		}
	}

	spec := qr_spec(version, ecc)
	codewords := encode_data_and_ecc(data, version, spec)

	size := 4 * version + 17
	mut best_mask := 0
	mut best_score := int(0x7fffffff)
	mut best_modules := []bool{}

	for mask_id in 0 .. 8 {
		mut grid := []bool{len: size * size}
		mut is_fn := []bool{len: size * size}
		place_function_patterns(version, size, mut grid, mut is_fn)
		place_data_bits(size, codewords, is_fn, mut grid)
		apply_mask(size, mask_id, is_fn, mut grid)
		place_format_info(size, ecc, mask_id, mut grid)
		if version >= 7 {
			place_version_info(version, size, mut grid)
		}
		score := evaluate_penalty(size, grid)
		if score < best_score {
			best_score = score
			best_mask = mask_id
			best_modules = grid.clone()
		}
	}

	return QrMatrix{
		version: version
		size:    size
		ecc:     ecc
		mask:    best_mask
		modules: best_modules
	}
}

fn encode_data_and_ecc(data []u8, version int, spec QrVersionSpec) []u8 {
	total_bits := spec.data_cw * 8
	mut bits := []bool{cap: total_bits}

	// Byte mode indicator: 0100
	append_bits(mut bits, 0b0100, 4)
	// Character count indicator: 8 bits (V1..9) or 16 bits (V10..20)
	cc_len := if version <= 9 { 8 } else { 16 }
	append_bits(mut bits, data.len, cc_len)
	for b in data {
		append_bits(mut bits, int(b), 8)
	}
	// Terminator: up to 4 zero bits
	for _ in 0 .. 4 {
		if bits.len >= total_bits {
			break
		}
		bits << false
	}
	// Byte align
	for bits.len % 8 != 0 && bits.len < total_bits {
		bits << false
	}
	// Pack bits into data codewords
	mut data_cw := []u8{cap: spec.data_cw}
	for i := 0; i < bits.len; i += 8 {
		mut byte_val := u8(0)
		for b in 0 .. 8 {
			byte_val <<= 1
			if i + b < bits.len && bits[i + b] {
				byte_val |= 1
			}
		}
		data_cw << byte_val
	}
	// Pad alternating 0xEC, 0x11
	mut pad_toggle := true
	for data_cw.len < spec.data_cw {
		data_cw << if pad_toggle { u8(0xEC) } else { u8(0x11) }
		pad_toggle = !pad_toggle
	}

	// Split into blocks and compute Reed-Solomon ECC codewords per block
	total_blocks := spec.g1_blocks + spec.g2_blocks
	mut data_blocks := [][]u8{len: total_blocks}
	mut ecc_blocks := [][]u8{len: total_blocks}
	rs_gen := rs_generator_poly(spec.ec_per_blk)

	mut offset := 0
	for i in 0 .. total_blocks {
		blk_len := if i < spec.g1_blocks { spec.g1_data_cw } else { spec.g2_data_cw }
		blk := data_cw[offset..offset + blk_len].clone()
		offset += blk_len
		data_blocks[i] = blk
		ecc_blocks[i] = rs_remainder(blk, rs_gen, spec.ec_per_blk)
	}

	// Interleave data codewords, then ECC codewords
	max_data_len := if spec.g2_blocks > 0 { spec.g2_data_cw } else { spec.g1_data_cw }
	mut out := []u8{cap: spec.data_cw + total_blocks * spec.ec_per_blk}
	for col in 0 .. max_data_len {
		for b in 0 .. total_blocks {
			if col < data_blocks[b].len {
				out << data_blocks[b][col]
			}
		}
	}
	for col in 0 .. spec.ec_per_blk {
		for b in 0 .. total_blocks {
			out << ecc_blocks[b][col]
		}
	}
	return out
}

fn append_bits(mut bits []bool, val int, count int) {
	for i := count - 1; i >= 0; i-- {
		bits << (((val >> i) & 1) != 0)
	}
}

fn gf_tables() ([]u8, []int) {
	mut exp := []u8{len: 512}
	mut log := []int{len: 256}
	mut x := 1
	for i in 0 .. 255 {
		exp[i] = u8(x)
		log[x] = i
		x <<= 1
		if (x & 0x100) != 0 {
			x ^= 0x11d
		}
	}
	for i in 255 .. 512 {
		exp[i] = exp[i - 255]
	}
	return exp, log
}

fn gf_mul(a u8, b u8, exp []u8, log []int) u8 {
	if a == 0 || b == 0 {
		return 0
	}
	return exp[log[a] + log[b]]
}

fn rs_generator_poly(degree int) []u8 {
	exp, log := gf_tables()
	mut gen := []u8{len: degree + 1}
	gen[degree] = 1
	// Build polynomial coefficients in descending power order: gen[0]*x^degree + ... + gen[degree]
	// Using standard iterative multiplication (x - alpha^i)
	mut cur := [u8(1)]
	for i in 0 .. degree {
		root := exp[i]
		mut next := []u8{len: cur.len + 1}
		for j in 0 .. cur.len {
			next[j] ^= cur[j]
			next[j + 1] ^= gf_mul(cur[j], root, exp, log)
		}
		cur = next.clone()
	}
	return cur
}

fn rs_remainder(data []u8, gen []u8, ec_len int) []u8 {
	exp, log := gf_tables()
	mut rem := []u8{len: ec_len}
	for b in data {
		factor := b ^ rem[0]
		for i in 0 .. ec_len - 1 {
			rem[i] = rem[i + 1]
		}
		rem[ec_len - 1] = 0
		if factor != 0 {
			for i in 0 .. ec_len {
				rem[i] ^= gf_mul(gen[i + 1], factor, exp, log)
			}
		}
	}
	return rem
}

fn set_fn_module(size int, row int, col int, dark bool, mut grid []bool, mut is_fn []bool) {
	idx := row * size + col
	grid[idx] = dark
	is_fn[idx] = true
}

fn place_finder(size int, top int, left int, mut grid []bool, mut is_fn []bool) {
	for dr in -1 .. 8 {
		for dc in -1 .. 8 {
			r := top + dr
			c := left + dc
			if r < 0 || r >= size || c < 0 || c >= size {
				continue
			}
			in_outer := dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6
			dark := in_outer && (dr == 0 || dr == 6 || dc == 0 || dc == 6
				|| (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4))
			set_fn_module(size, r, c, dark, mut grid, mut is_fn)
		}
	}
}

fn place_alignment(size int, center_r int, center_c int, mut grid []bool, mut is_fn []bool) {
	for dr in -2 .. 3 {
		for dc in -2 .. 3 {
			dark := dr == -2 || dr == 2 || dc == -2 || dc == 2 || (dr == 0 && dc == 0)
			set_fn_module(size, center_r + dr, center_c + dc, dark, mut grid, mut is_fn)
		}
	}
}

fn place_function_patterns(version int, size int, mut grid []bool, mut is_fn []bool) {
	// 1. Finder patterns + 1-module separators
	place_finder(size, 0, 0, mut grid, mut is_fn)
	place_finder(size, 0, size - 7, mut grid, mut is_fn)
	place_finder(size, size - 7, 0, mut grid, mut is_fn)

	// 2. Timing patterns
	for i in 8 .. size - 8 {
		dark := (i % 2) == 0
		set_fn_module(size, 6, i, dark, mut grid, mut is_fn)
		set_fn_module(size, i, 6, dark, mut grid, mut is_fn)
	}

	// 3. Alignment patterns
	pos := qr_alignment_positions(version)
	for r in pos {
		for c in pos {
			if (r <= 8 && c <= 8) || (r <= 8 && c >= size - 9) || (r >= size - 9 && c <= 8) {
				continue
			}
			place_alignment(size, r, c, mut grid, mut is_fn)
		}
	}

	// 4. Dark module
	set_fn_module(size, 4 * version + 9, 8, true, mut grid, mut is_fn)

	// 5. Reserve format info areas (filled after mask selection)
	for i in 0 .. 9 {
		if i != 6 {
			set_fn_module(size, 8, i, false, mut grid, mut is_fn)
			set_fn_module(size, i, 8, false, mut grid, mut is_fn)
		}
	}
	for i in 0 .. 8 {
		set_fn_module(size, 8, size - 1 - i, false, mut grid, mut is_fn)
	}
	for i in 0 .. 7 {
		set_fn_module(size, size - 1 - i, 8, false, mut grid, mut is_fn)
	}

	// 6. Reserve version info areas for V >= 7
	if version >= 7 {
		for i in 0 .. 6 {
			for j in 0 .. 3 {
				set_fn_module(size, i, size - 11 + j, false, mut grid, mut is_fn)
				set_fn_module(size, size - 11 + j, i, false, mut grid, mut is_fn)
			}
		}
	}
}

fn place_data_bits(size int, codewords []u8, is_fn []bool, mut grid []bool) {
	mut bit_idx := 0
	total_bits := codewords.len * 8
	mut upward := true
	mut col := size - 1
	for col > 0 {
		if col == 6 {
			col--
		}
		for step in 0 .. size {
			row := if upward { size - 1 - step } else { step }
			for dc in 0 .. 2 {
				c := col - dc
				idx := row * size + c
				if is_fn[idx] {
					continue
				}
				if bit_idx < total_bits {
					cw := codewords[bit_idx >> 3]
					bit := (cw >> (7 - (bit_idx & 7))) & 1
					grid[idx] = bit != 0
					bit_idx++
				} else {
					grid[idx] = false
				}
			}
		}
		upward = !upward
		col -= 2
	}
}

fn mask_matches(mask_id int, r int, c int) bool {
	return match mask_id {
		0 { (r + c) % 2 == 0 }
		1 { r % 2 == 0 }
		2 { c % 3 == 0 }
		3 { (r + c) % 3 == 0 }
		4 { (r / 2 + c / 3) % 2 == 0 }
		5 { ((r * c) % 2 + (r * c) % 3) == 0 }
		6 { (((r * c) % 2 + (r * c) % 3) % 2) == 0 }
		7 { (((r + c) % 2 + (r * c) % 3) % 2) == 0 }
		else { false }
	}
}

fn apply_mask(size int, mask_id int, is_fn []bool, mut grid []bool) {
	for r in 0 .. size {
		for c in 0 .. size {
			idx := r * size + c
			if !is_fn[idx] && mask_matches(mask_id, r, c) {
				grid[idx] = !grid[idx]
			}
		}
	}
}

fn bch_format_bits(ecc QrErrorLevel, mask_id int) int {
	ecc_bits := match ecc {
		.l { 0b01 }
		.m { 0b00 }
	}
	data := (ecc_bits << 3) | (mask_id & 0x7)
	mut rem := data << 10
	for bit := 14; bit >= 10; bit-- {
		if ((rem >> bit) & 1) != 0 {
			rem ^= 0x537 << (bit - 10)
		}
	}
	return ((data << 10) | rem) ^ 0x5412
}

fn place_format_info(size int, ecc QrErrorLevel, mask_id int, mut grid []bool) {
	bits := bch_format_bits(ecc, mask_id)
	// Top-left copy: bit 0 (LSB) at (0, 8) -> bit 14 (MSB) at (8, 0)
	for i in 0 .. 15 {
		dark := ((bits >> i) & 1) != 0
		if i < 6 {
			grid[i * size + 8] = dark
		} else if i == 6 {
			grid[7 * size + 8] = dark
		} else if i == 7 {
			grid[8 * size + 8] = dark
		} else if i == 8 {
			grid[8 * size + 7] = dark
		} else {
			grid[8 * size + (14 - i)] = dark
		}
	}
	// Bottom-left & top-right split copy: bit 0..7 at (8, size-1..size-8),
	// bit 8..14 at (size-7..size-1, 8)
	for i in 0 .. 15 {
		dark := ((bits >> i) & 1) != 0
		if i < 8 {
			grid[8 * size + (size - 1 - i)] = dark
		} else {
			grid[(size - 15 + i) * size + 8] = dark
		}
	}
}

fn bch_version_bits(version int) int {
	mut rem := version << 12
	for bit := 17; bit >= 12; bit-- {
		if ((rem >> bit) & 1) != 0 {
			rem ^= 0x1f25 << (bit - 12)
		}
	}
	return (version << 12) | rem
}

fn place_version_info(version int, size int, mut grid []bool) {
	bits := bch_version_bits(version)
	for i in 0 .. 18 {
		dark := ((bits >> i) & 1) != 0
		a := i / 3
		b := size - 11 + (i % 3)
		grid[a * size + b] = dark
		grid[b * size + a] = dark
	}
}

fn evaluate_penalty(size int, grid []bool) int {
	mut penalty := 0

	// N1: 5+ consecutive same-color modules in row or column
	for r in 0 .. size {
		mut run_color := grid[r * size]
		mut run_len := 1
		for c in 1 .. size {
			cur := grid[r * size + c]
			if cur == run_color {
				run_len++
			} else {
				if run_len >= 5 {
					penalty += 3 + (run_len - 5)
				}
				run_color = cur
				run_len = 1
			}
		}
		if run_len >= 5 {
			penalty += 3 + (run_len - 5)
		}
	}
	for c in 0 .. size {
		mut run_color := grid[c]
		mut run_len := 1
		for r in 1 .. size {
			cur := grid[r * size + c]
			if cur == run_color {
				run_len++
			} else {
				if run_len >= 5 {
					penalty += 3 + (run_len - 5)
				}
				run_color = cur
				run_len = 1
			}
		}
		if run_len >= 5 {
			penalty += 3 + (run_len - 5)
		}
	}

	// N2: 2x2 same-color blocks
	for r in 0 .. size - 1 {
		for c in 0 .. size - 1 {
			v := grid[r * size + c]
			if grid[r * size + c + 1] == v && grid[(r + 1) * size + c] == v
				&& grid[(r + 1) * size + c + 1] == v {
				penalty += 3
			}
		}
	}

	// N3: 1:1:3:1:1 finder-like pattern with 4 light modules before or after
	for r in 0 .. size {
		for c in 0 .. size - 10 {
			if match_finder_run_row(grid, size, r, c) {
				penalty += 40
			}
		}
	}
	for c in 0 .. size {
		for r in 0 .. size - 10 {
			if match_finder_run_col(grid, size, r, c) {
				penalty += 40
			}
		}
	}

	// N4: dark ratio deviation from 50%
	mut dark_count := 0
	for v in grid {
		if v {
			dark_count++
		}
	}
	total := size * size
	pct := (dark_count * 100) / total
	prev := (pct / 5) * 5
	next := prev + 5
	d1 := if prev >= 50 { prev - 50 } else { 50 - prev }
	d2 := if next >= 50 { next - 50 } else { 50 - next }
	min_d := if d1 < d2 { d1 } else { d2 }
	penalty += (min_d / 5) * 10

	return penalty
}

fn match_finder_run_row(grid []bool, size int, r int, c int) bool {
	base := r * size + c
	// Pattern A: 1 0 1 1 1 0 1 0 0 0 0
	a := grid[base] && !grid[base + 1] && grid[base + 2] && grid[base + 3] && grid[base + 4]
		&& !grid[base + 5] && grid[base + 6] && !grid[base + 7] && !grid[base + 8]
		&& !grid[base + 9] && !grid[base + 10]
	if a {
		return true
	}
	// Pattern B: 0 0 0 0 1 0 1 1 1 0 1
	return !grid[base] && !grid[base + 1] && !grid[base + 2] && !grid[base + 3] && grid[base + 4]
		&& !grid[base + 5] && grid[base + 6] && grid[base + 7] && grid[base + 8]
		&& !grid[base + 9] && grid[base + 10]
}

fn match_finder_run_col(grid []bool, size int, r int, c int) bool {
	// Pattern A: 1 0 1 1 1 0 1 0 0 0 0
	a := grid[r * size + c] && !grid[(r + 1) * size + c] && grid[(r + 2) * size + c]
		&& grid[(r + 3) * size + c] && grid[(r + 4) * size + c] && !grid[(r + 5) * size + c]
		&& grid[(r + 6) * size + c] && !grid[(r + 7) * size + c] && !grid[(r + 8) * size + c]
		&& !grid[(r + 9) * size + c] && !grid[(r + 10) * size + c]
	if a {
		return true
	}
	// Pattern B: 0 0 0 0 1 0 1 1 1 0 1
	return !grid[r * size + c] && !grid[(r + 1) * size + c] && !grid[(r + 2) * size + c]
		&& !grid[(r + 3) * size + c] && grid[(r + 4) * size + c] && !grid[(r + 5) * size + c]
		&& grid[(r + 6) * size + c] && grid[(r + 7) * size + c] && grid[(r + 8) * size + c]
		&& !grid[(r + 9) * size + c] && grid[(r + 10) * size + c]
}

// qr_terminal_unicode renders `m` using compact Unicode half-block glyphs
// (`▀`, `▄`, `█`, ` `) with a 2-module quiet zone.
pub fn qr_terminal_unicode(m QrMatrix) string {
	qz := 2
	total := m.size + qz * 2
	mut out := strings.new_builder(total * total)
	mut r := 0
	for r < total {
		for c in 0 .. total {
			top := m.at(r - qz, c - qz)
			bot := if r + 1 < total { m.at(r + 1 - qz, c - qz) } else { false }
			if top && bot {
				out.write_string('█')
			} else if top && !bot {
				out.write_string('▀')
			} else if !top && bot {
				out.write_string('▄')
			} else {
				out.write_string(' ')
			}
		}
		out.write_u8(`\n`)
		r += 2
	}
	return out.str()
}

// qr_terminal_ascii renders `m` using pure ASCII (`##` for dark modules, `  `
// for light modules) with a 2-module quiet zone.
pub fn qr_terminal_ascii(m QrMatrix) string {
	qz := 2
	total := m.size + qz * 2
	mut out := strings.new_builder(total * total * 2)
	for r in 0 .. total {
		for c in 0 .. total {
			if m.at(r - qz, c - qz) {
				out.write_string('##')
			} else {
				out.write_string('  ')
			}
		}
		out.write_u8(`\n`)
	}
	return out.str()
}

// qr_svg renders `m` as a crisp self-contained SVG string with a 4-module
// quiet zone (`viewBox="0 0 N N"`).
pub fn qr_svg(m QrMatrix) string {
	qz := 4
	total := m.size + qz * 2
	mut out := strings.new_builder(m.size * m.size * 12)
	out.write_string('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${total} ${total}" shape-rendering="crispEdges">')
	out.write_string('<rect width="100%" height="100%" fill="#ffffff"/>')
	out.write_string('<path fill="#000000" d="')
	for r in 0 .. m.size {
		for c in 0 .. m.size {
			if m.at(r, c) {
				out.write_string('M${c + qz},${r + qz}h1v1h-1z')
			}
		}
	}
	out.write_string('"/></svg>')
	return out.str()
}
