// RFC 7541 HPACK header compression encoder and decoder for HTTP/2 (#254).
//
// Enforces dynamic table bounds, header count caps, total header byte limits,
// and strict RFC 7541 Appendix B Huffman decoding with padding validation.
module http

// default_hpack_table_size is the RFC 7541 default dynamic table size: 4096 bytes.
pub const default_hpack_table_size = 4096

// hard_max_hpack_table_size caps the maximum permitted HPACK dynamic table size: 64 KiB.
pub const hard_max_hpack_table_size = 64 * 1024

// HpackHeader represents one `(name, value)` header field in HPACK.
pub struct HpackHeader {
pub:
	// name is the lowercased HTTP/2 header field name (or pseudo-header).
	name string
	// value is the header field value.
	value string
}

// RFC 7541 Appendix A Static Table (1-based indices 1..61; index 0 is unused).
const hpack_static_table = [
	HpackHeader{'', ''},
	HpackHeader{':authority', ''},
	HpackHeader{':method', 'GET'},
	HpackHeader{':method', 'POST'},
	HpackHeader{':path', '/'},
	HpackHeader{':path', '/index.html'},
	HpackHeader{':scheme', 'http'},
	HpackHeader{':scheme', 'https'},
	HpackHeader{':status', '200'},
	HpackHeader{':status', '204'},
	HpackHeader{':status', '206'},
	HpackHeader{':status', '304'},
	HpackHeader{':status', '400'},
	HpackHeader{':status', '404'},
	HpackHeader{':status', '500'},
	HpackHeader{'accept-charset', ''},
	HpackHeader{'accept-encoding', 'gzip, deflate'},
	HpackHeader{'accept-language', ''},
	HpackHeader{'accept-ranges', ''},
	HpackHeader{'accept', ''},
	HpackHeader{'access-control-allow-origin', ''},
	HpackHeader{'age', ''},
	HpackHeader{'allow', ''},
	HpackHeader{'authorization', ''},
	HpackHeader{'cache-control', ''},
	HpackHeader{'content-disposition', ''},
	HpackHeader{'content-encoding', ''},
	HpackHeader{'content-language', ''},
	HpackHeader{'content-length', ''},
	HpackHeader{'content-location', ''},
	HpackHeader{'content-range', ''},
	HpackHeader{'content-type', ''},
	HpackHeader{'cookie', ''},
	HpackHeader{'date', ''},
	HpackHeader{'etag', ''},
	HpackHeader{'expect', ''},
	HpackHeader{'expires', ''},
	HpackHeader{'from', ''},
	HpackHeader{'host', ''},
	HpackHeader{'if-match', ''},
	HpackHeader{'if-modified-since', ''},
	HpackHeader{'if-none-match', ''},
	HpackHeader{'if-range', ''},
	HpackHeader{'if-unmodified-since', ''},
	HpackHeader{'last-modified', ''},
	HpackHeader{'link', ''},
	HpackHeader{'location', ''},
	HpackHeader{'max-forwards', ''},
	HpackHeader{'proxy-authenticate', ''},
	HpackHeader{'proxy-authorization', ''},
	HpackHeader{'range', ''},
	HpackHeader{'referer', ''},
	HpackHeader{'refresh', ''},
	HpackHeader{'retry-after', ''},
	HpackHeader{'server', ''},
	HpackHeader{'set-cookie', ''},
	HpackHeader{'strict-transport-security', ''},
	HpackHeader{'transfer-encoding', ''},
	HpackHeader{'user-agent', ''},
	HpackHeader{'vary', ''},
	HpackHeader{'via', ''},
	HpackHeader{'www-authenticate', ''},
]

// RFC 7541 Appendix B Huffman codes (symbol 0..255).
const hpack_huffman_codes = [
	u32(0x1ff8),
	u32(0x7fffd8),
	u32(0xfffffe2),
	u32(0xfffffe3),
	u32(0xfffffe4),
	u32(0xfffffe5),
	u32(0xfffffe6),
	u32(0xfffffe7),
	u32(0xfffffe8),
	u32(0xffffea),
	u32(0x3ffffffc),
	u32(0xfffffe9),
	u32(0xfffffea),
	u32(0x3ffffffd),
	u32(0xfffffeb),
	u32(0xfffffec),
	u32(0xfffffed),
	u32(0xfffffee),
	u32(0xfffffef),
	u32(0xffffff0),
	u32(0xffffff1),
	u32(0xffffff2),
	u32(0x3ffffffe),
	u32(0xffffff3),
	u32(0xffffff4),
	u32(0xffffff5),
	u32(0xffffff6),
	u32(0xffffff7),
	u32(0xffffff8),
	u32(0xffffff9),
	u32(0xffffffa),
	u32(0xffffffb),
	u32(0x14),
	u32(0x3f8),
	u32(0x3f9),
	u32(0xffa),
	u32(0x1ff9),
	u32(0x15),
	u32(0xf8),
	u32(0x7fa),
	u32(0x3fa),
	u32(0x3fb),
	u32(0xf9),
	u32(0x7fb),
	u32(0xfa),
	u32(0x16),
	u32(0x17),
	u32(0x18),
	u32(0x0),
	u32(0x1),
	u32(0x2),
	u32(0x19),
	u32(0x1a),
	u32(0x1b),
	u32(0x1c),
	u32(0x1d),
	u32(0x1e),
	u32(0x1f),
	u32(0x5c),
	u32(0xfb),
	u32(0x7ffc),
	u32(0x20),
	u32(0xffb),
	u32(0x3fc),
	u32(0x1ffa),
	u32(0x21),
	u32(0x5d),
	u32(0x5e),
	u32(0x5f),
	u32(0x60),
	u32(0x61),
	u32(0x62),
	u32(0x63),
	u32(0x64),
	u32(0x65),
	u32(0x66),
	u32(0x67),
	u32(0x68),
	u32(0x69),
	u32(0x6a),
	u32(0x6b),
	u32(0x6c),
	u32(0x6d),
	u32(0x6e),
	u32(0x6f),
	u32(0x70),
	u32(0x71),
	u32(0x72),
	u32(0xfc),
	u32(0x73),
	u32(0xfd),
	u32(0x1ffb),
	u32(0x7fff0),
	u32(0x1ffc),
	u32(0x3ffc),
	u32(0x22),
	u32(0x7ffd),
	u32(0x3),
	u32(0x23),
	u32(0x4),
	u32(0x24),
	u32(0x5),
	u32(0x25),
	u32(0x26),
	u32(0x27),
	u32(0x6),
	u32(0x74),
	u32(0x75),
	u32(0x28),
	u32(0x29),
	u32(0x2a),
	u32(0x7),
	u32(0x2b),
	u32(0x76),
	u32(0x2c),
	u32(0x8),
	u32(0x9),
	u32(0x2d),
	u32(0x77),
	u32(0x78),
	u32(0x79),
	u32(0x7a),
	u32(0x7b),
	u32(0x7ffe),
	u32(0x7fc),
	u32(0x3ffd),
	u32(0x1ffd),
	u32(0xffffffc),
	u32(0xfffe6),
	u32(0x3fffd2),
	u32(0xfffe7),
	u32(0xfffe8),
	u32(0x3fffd3),
	u32(0x3fffd4),
	u32(0x3fffd5),
	u32(0x7fffd9),
	u32(0x3fffd6),
	u32(0x7fffda),
	u32(0x7fffdb),
	u32(0x7fffdc),
	u32(0x7fffdd),
	u32(0x7fffde),
	u32(0xffffeb),
	u32(0x7fffdf),
	u32(0xffffec),
	u32(0xffffed),
	u32(0x3fffd7),
	u32(0x7fffe0),
	u32(0xffffee),
	u32(0x7fffe1),
	u32(0x7fffe2),
	u32(0x7fffe3),
	u32(0x7fffe4),
	u32(0x1fffdc),
	u32(0x3fffd8),
	u32(0x7fffe5),
	u32(0x3fffd9),
	u32(0x7fffe6),
	u32(0x7fffe7),
	u32(0xffffef),
	u32(0x3fffda),
	u32(0x1fffdd),
	u32(0xfffe9),
	u32(0x3fffdb),
	u32(0x3fffdc),
	u32(0x7fffe8),
	u32(0x7fffe9),
	u32(0x1fffde),
	u32(0x7fffea),
	u32(0x3fffdd),
	u32(0x3fffde),
	u32(0xfffff0),
	u32(0x1fffdf),
	u32(0x3fffdf),
	u32(0x7fffeb),
	u32(0x7fffec),
	u32(0x1fffe0),
	u32(0x1fffe1),
	u32(0x3fffe0),
	u32(0x1fffe2),
	u32(0x7fffed),
	u32(0x3fffe1),
	u32(0x7fffee),
	u32(0x7fffef),
	u32(0xfffea),
	u32(0x3fffe2),
	u32(0x3fffe3),
	u32(0x3fffe4),
	u32(0x7ffff0),
	u32(0x3fffe5),
	u32(0x3fffe6),
	u32(0x7ffff1),
	u32(0x3ffffe0),
	u32(0x3ffffe1),
	u32(0xfffeb),
	u32(0x7fff1),
	u32(0x3fffe7),
	u32(0x7ffff2),
	u32(0x3fffe8),
	u32(0x1ffffec),
	u32(0x3ffffe2),
	u32(0x3ffffe3),
	u32(0x3ffffe4),
	u32(0x7ffffde),
	u32(0x7ffffdf),
	u32(0x3ffffe5),
	u32(0xfffff1),
	u32(0x1ffffed),
	u32(0x7fff2),
	u32(0x1fffe3),
	u32(0x3ffffe6),
	u32(0x7ffffe0),
	u32(0x7ffffe1),
	u32(0x3ffffe7),
	u32(0x7ffffe2),
	u32(0xfffff2),
	u32(0x1fffe4),
	u32(0x1fffe5),
	u32(0x3ffffe8),
	u32(0x3ffffe9),
	u32(0xffffffd),
	u32(0x7ffffe3),
	u32(0x7ffffe4),
	u32(0x7ffffe5),
	u32(0xfffec),
	u32(0xfffff3),
	u32(0xfffed),
	u32(0x1fffe6),
	u32(0x3fffe9),
	u32(0x1fffe7),
	u32(0x1fffe8),
	u32(0x7ffff3),
	u32(0x3fffea),
	u32(0x3fffeb),
	u32(0x1ffffee),
	u32(0x1ffffef),
	u32(0xfffff4),
	u32(0xfffff5),
	u32(0x3ffffea),
	u32(0x7ffff4),
	u32(0x3ffffeb),
	u32(0x7ffffe6),
	u32(0x3ffffec),
	u32(0x3ffffed),
	u32(0x7ffffe7),
	u32(0x7ffffe8),
	u32(0x7ffffe9),
	u32(0x7ffffea),
	u32(0x7ffffeb),
	u32(0xffffffe),
	u32(0x7ffffec),
	u32(0x7ffffed),
	u32(0x7ffffee),
	u32(0x7ffffef),
	u32(0x7fffff0),
	u32(0x3ffffee),
]

const hpack_huffman_bits = [
	u8(13),
	23,
	28,
	28,
	28,
	28,
	28,
	28,
	28,
	24,
	30,
	28,
	28,
	30,
	28,
	28,
	28,
	28,
	28,
	28,
	28,
	28,
	30,
	28,
	28,
	28,
	28,
	28,
	28,
	28,
	28,
	28,
	6,
	10,
	10,
	12,
	13,
	6,
	8,
	11,
	10,
	10,
	8,
	11,
	8,
	6,
	6,
	6,
	5,
	5,
	5,
	6,
	6,
	6,
	6,
	6,
	6,
	6,
	7,
	8,
	15,
	6,
	12,
	10,
	13,
	6,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	7,
	8,
	7,
	8,
	13,
	19,
	13,
	14,
	6,
	15,
	5,
	6,
	5,
	6,
	5,
	6,
	6,
	6,
	5,
	7,
	7,
	6,
	6,
	6,
	5,
	6,
	7,
	6,
	5,
	5,
	6,
	7,
	7,
	7,
	7,
	7,
	15,
	11,
	14,
	13,
	28,
	20,
	22,
	20,
	20,
	22,
	22,
	22,
	23,
	22,
	23,
	23,
	23,
	23,
	23,
	24,
	23,
	24,
	24,
	22,
	23,
	24,
	23,
	23,
	23,
	23,
	21,
	22,
	23,
	22,
	23,
	23,
	24,
	22,
	21,
	20,
	22,
	22,
	23,
	23,
	21,
	23,
	22,
	22,
	24,
	21,
	22,
	23,
	23,
	21,
	21,
	22,
	21,
	23,
	22,
	23,
	23,
	20,
	22,
	22,
	22,
	23,
	22,
	22,
	23,
	26,
	26,
	20,
	19,
	22,
	23,
	22,
	25,
	26,
	26,
	26,
	27,
	27,
	26,
	24,
	25,
	19,
	21,
	26,
	27,
	27,
	26,
	27,
	24,
	21,
	21,
	26,
	26,
	28,
	27,
	27,
	27,
	20,
	24,
	20,
	21,
	22,
	21,
	21,
	23,
	22,
	22,
	25,
	25,
	24,
	24,
	26,
	23,
	26,
	27,
	26,
	26,
	27,
	27,
	27,
	27,
	27,
	28,
	27,
	27,
	27,
	27,
	27,
	26,
]

struct HuffmanNode {
mut:
	left  int = -1
	right int = -1
	sym   int = -1
}

const hpack_huffman_tree = build_hpack_huffman_tree()

fn build_hpack_huffman_tree() []HuffmanNode {
	mut nodes := [HuffmanNode{}]
	for sym := 0; sym < 256; sym++ {
		code := hpack_huffman_codes[sym]
		bits := int(hpack_huffman_bits[sym])
		mut cur := 0
		for b := bits - 1; b >= 0; b-- {
			bit := (code >> u32(b)) & 1
			if bit == 0 {
				if nodes[cur].left < 0 {
					nodes[cur].left = nodes.len
					nodes << HuffmanNode{}
				}
				cur = nodes[cur].left
			} else {
				if nodes[cur].right < 0 {
					nodes[cur].right = nodes.len
					nodes << HuffmanNode{}
				}
				cur = nodes[cur].right
			}
		}
		nodes[cur].sym = sym
	}
	return nodes
}

// hpack_huffman_encode encodes `raw` using the RFC 7541 Appendix B Huffman code
// padded with trailing 1-bits to the next octet boundary.
pub fn hpack_huffman_encode(raw string) []u8 {
	mut out := []u8{cap: raw.len}
	mut acc := u64(0)
	mut nbits := 0
	for ch in raw.bytes() {
		code := u64(hpack_huffman_codes[ch])
		bits := int(hpack_huffman_bits[ch])
		acc = (acc << u64(bits)) | code
		nbits += bits
		for nbits >= 8 {
			nbits -= 8
			out << u8((acc >> u64(nbits)) & 0xff)
		}
	}
	if nbits > 0 {
		pad := 8 - nbits
		acc = (acc << u64(pad)) | ((u64(1) << u64(pad)) - 1)
		out << u8(acc & 0xff)
	}
	return out
}

// hpack_huffman_decode decodes an RFC 7541 Appendix B Huffman-encoded byte slice,
// enforcing `max_out` bytes and rejecting invalid EOS symbols or non-1 padding.
pub fn hpack_huffman_decode(data []u8, max_out int) !string {
	limit := if max_out > 0 { max_out } else { default_max_header_bytes }
	mut out := []u8{cap: if data.len * 2 < limit { data.len * 2 } else { limit }}
	mut cur := 0
	mut bits_since_sym := 0
	mut all_ones_since_sym := true
	for b in data {
		for shift := 7; shift >= 0; shift-- {
			bit := (b >> u8(shift)) & 1
			bits_since_sym++
			if bit == 0 {
				all_ones_since_sym = false
				cur = hpack_huffman_tree[cur].left
			} else {
				cur = hpack_huffman_tree[cur].right
			}
			if cur < 0 {
				return error('vulpi.plugins.http: invalid HPACK Huffman sequence')
			}
			sym := hpack_huffman_tree[cur].sym
			if sym >= 0 {
				if out.len >= limit {
					return error('vulpi.plugins.http: HPACK Huffman string exceeds max header bytes ${limit}')
				}
				out << u8(sym)
				cur = 0
				bits_since_sym = 0
				all_ones_since_sym = true
			}
		}
	}
	if cur != 0 {
		// Remaining bits must be a valid EOS prefix: strictly < 8 bits and all 1s.
		if bits_since_sym >= 8 || !all_ones_since_sym {
			return error('vulpi.plugins.http: invalid HPACK Huffman padding')
		}
	}
	return out.bytestr()
}

fn hpack_encode_int(mut out []u8, value int, prefix_bits u8, first_mask u8) {
	max_prefix := (1 << int(prefix_bits)) - 1
	if value < max_prefix {
		out << first_mask | u8(value)
		return
	}
	out << first_mask | u8(max_prefix)
	mut rem := value - max_prefix
	for rem >= 128 {
		out << u8((rem & 0x7f) | 0x80)
		rem >>= 7
	}
	out << u8(rem)
}

fn hpack_decode_int(buf []u8, pos int, prefix_bits u8) !(int, int) {
	if pos >= buf.len {
		return error('vulpi.plugins.http: truncated HPACK integer')
	}
	max_prefix := (1 << int(prefix_bits)) - 1
	mut value := u64(buf[pos] & u8(max_prefix))
	mut idx := pos + 1
	if value < u64(max_prefix) {
		return int(value), idx
	}
	mut m := u64(0)
	for {
		if idx >= buf.len {
			return error('vulpi.plugins.http: truncated HPACK multi-byte integer')
		}
		if m > 28 {
			return error('vulpi.plugins.http: HPACK integer overflow')
		}
		b := buf[idx]
		idx++
		value += u64(b & 0x7f) << m
		if value > u64(0x7fffffff) {
			return error('vulpi.plugins.http: HPACK integer exceeds 31-bit limit')
		}
		if (b & 0x80) == 0 {
			break
		}
		m += 7
	}
	return int(value), idx
}

fn hpack_encode_string(mut out []u8, value string) {
	huff := hpack_huffman_encode(value)
	if huff.len < value.len {
		hpack_encode_int(mut out, huff.len, 7, 0x80)
		out << huff
		return
	}
	hpack_encode_int(mut out, value.len, 7, 0x00)
	out << value.bytes()
}

fn hpack_decode_string(buf []u8, pos int, max_bytes int) !(string, int) {
	if pos >= buf.len {
		return error('vulpi.plugins.http: truncated HPACK string')
	}
	is_huffman := (buf[pos] & 0x80) != 0
	str_len, next := hpack_decode_int(buf, pos, 7)!
	if str_len < 0 || next + str_len > buf.len {
		return error('vulpi.plugins.http: truncated HPACK string payload')
	}
	if !is_huffman && max_bytes > 0 && str_len > max_bytes {
		return error('vulpi.plugins.http: HPACK string of ${str_len} bytes exceeds limit ${max_bytes}')
	}
	slice := buf[next..next + str_len]
	if is_huffman {
		decoded := hpack_huffman_decode(slice, max_bytes)!
		return decoded, next + str_len
	}
	return slice.bytestr(), next + str_len
}

// HpackDynamicTable maintains the FIFO dynamic header table defined by RFC 7541.
pub struct HpackDynamicTable {
mut:
	entries  []HpackHeader
	size     int
	max_size int = default_hpack_table_size
	hard_max int = hard_max_hpack_table_size
}

// new_hpack_dynamic_table constructs a bounded dynamic table capped at `max_size`.
pub fn new_hpack_dynamic_table(max_size int, hard_max int) HpackDynamicTable {
	hmax := if hard_max > 0 { hard_max } else { hard_max_hpack_table_size }
	mut msize := if max_size >= 0 { max_size } else { default_hpack_table_size }
	if msize > hmax {
		msize = hmax
	}
	return HpackDynamicTable{
		entries:  []HpackHeader{}
		size:     0
		max_size: msize
		hard_max: hmax
	}
}

fn (mut t HpackDynamicTable) set_max_size(new_max int) ! {
	if new_max < 0 || new_max > t.hard_max {
		return error('vulpi.plugins.http: HPACK dynamic table size ${new_max} exceeds limit ${t.hard_max}')
	}
	t.max_size = new_max
	t.evict()
}

fn (mut t HpackDynamicTable) evict() {
	for t.size > t.max_size && t.entries.len > 0 {
		last := t.entries[t.entries.len - 1]
		t.size -= last.name.len + last.value.len + 32
		t.entries.delete(t.entries.len - 1)
	}
	if t.size < 0 {
		t.size = 0
	}
}

fn (mut t HpackDynamicTable) add(name string, value string) {
	entry_size := name.len + value.len + 32
	if entry_size > t.max_size {
		t.entries.clear()
		t.size = 0
		return
	}
	for t.size + entry_size > t.max_size && t.entries.len > 0 {
		last := t.entries[t.entries.len - 1]
		t.size -= last.name.len + last.value.len + 32
		t.entries.delete(t.entries.len - 1)
	}
	t.entries.prepend(HpackHeader{
		name:  name
		value: value
	})
	t.size += entry_size
}

fn (t HpackDynamicTable) lookup(index int) !HpackHeader {
	if index <= 0 {
		return error('vulpi.plugins.http: invalid HPACK table index 0')
	}
	if index < hpack_static_table.len {
		return hpack_static_table[index]
	}
	dyn_idx := index - hpack_static_table.len
	if dyn_idx < 0 || dyn_idx >= t.entries.len {
		return error('vulpi.plugins.http: HPACK index ${index} out of range')
	}
	return t.entries[dyn_idx]
}

// HpackDecoder decodes HTTP/2 HPACK header blocks across frames on one connection.
pub struct HpackDecoder {
mut:
	table HpackDynamicTable
}

// new_hpack_decoder constructs an `HpackDecoder` with `max_table_size` initial limit.
pub fn new_hpack_decoder(max_table_size int) HpackDecoder {
	return HpackDecoder{
		table: new_hpack_dynamic_table(max_table_size, hard_max_hpack_table_size)
	}
}

// set_max_table_size updates the decoder dynamic table ceiling (from SETTINGS).
pub fn (mut d HpackDecoder) set_max_table_size(size int) ! {
	d.table.set_max_size(size)!
}

// decode parses an HPACK header block fragment into ordered `(name, value)` pairs,
// enforcing `max_headers` and `max_header_bytes` during decoding to prevent HPACK bombs.
pub fn (mut d HpackDecoder) decode(block []u8, max_headers int, max_header_bytes int) ![][2]string {
	hdr_cap := if max_headers > 0 { max_headers } else { default_max_response_headers }
	byte_cap := if max_header_bytes > 0 { max_header_bytes } else { default_max_header_bytes }
	mut out := [][2]string{}
	mut total_bytes := 0
	mut pos := 0
	mut seen_non_update := false
	for pos < block.len {
		b := block[pos]
		if (b & 0x80) != 0 {
			// Indexed Header Field Representation (Section 6.1)
			seen_non_update = true
			idx, next := hpack_decode_int(block, pos, 7)!
			pos = next
			hdr := d.table.lookup(idx)!
			total_bytes += hdr.name.len + hdr.value.len + 32
			if out.len >= hdr_cap {
				return error('vulpi.plugins.http: HPACK header count exceeds limit ${hdr_cap}')
			}
			if total_bytes > byte_cap {
				return error('vulpi.plugins.http: HPACK decoded header size ${total_bytes} exceeds limit ${byte_cap}')
			}
			out << [hdr.name, hdr.value]!
		} else if (b & 0xc0) == 0x40 {
			// Literal Header Field with Incremental Indexing (Section 6.2.1)
			seen_non_update = true
			idx, next := hpack_decode_int(block, pos, 6)!
			pos = next
			mut name := ''
			if idx > 0 {
				hdr := d.table.lookup(idx)!
				name = hdr.name
			} else {
				rem_bytes := byte_cap - total_bytes
				if rem_bytes <= 0 {
					return error('vulpi.plugins.http: HPACK decoded header size exceeds limit ${byte_cap}')
				}
				n_str, next2 := hpack_decode_string(block, pos, rem_bytes)!
				name = n_str
				pos = next2
			}
			rem_bytes := byte_cap - total_bytes
			if rem_bytes <= 0 {
				return error('vulpi.plugins.http: HPACK decoded header size exceeds limit ${byte_cap}')
			}
			val, next3 := hpack_decode_string(block, pos, rem_bytes)!
			pos = next3
			total_bytes += name.len + val.len + 32
			if out.len >= hdr_cap {
				return error('vulpi.plugins.http: HPACK header count exceeds limit ${hdr_cap}')
			}
			if total_bytes > byte_cap {
				return error('vulpi.plugins.http: HPACK decoded header size ${total_bytes} exceeds limit ${byte_cap}')
			}
			d.table.add(name, val)
			out << [name, val]!
		} else if (b & 0xe0) == 0x20 {
			// Dynamic Table Size Update (Section 6.3)
			if seen_non_update {
				return error('vulpi.plugins.http: HPACK dynamic table size update must precede header fields')
			}
			new_size, next := hpack_decode_int(block, pos, 5)!
			pos = next
			d.table.set_max_size(new_size)!
		} else {
			// Literal Header Field without Indexing (0000xxxx) or Never Indexed (0001xxxx)
			seen_non_update = true
			idx, next := hpack_decode_int(block, pos, 4)!
			pos = next
			mut name := ''
			if idx > 0 {
				hdr := d.table.lookup(idx)!
				name = hdr.name
			} else {
				rem_bytes := byte_cap - total_bytes
				if rem_bytes <= 0 {
					return error('vulpi.plugins.http: HPACK decoded header size exceeds limit ${byte_cap}')
				}
				n_str, next2 := hpack_decode_string(block, pos, rem_bytes)!
				name = n_str
				pos = next2
			}
			rem_bytes := byte_cap - total_bytes
			if rem_bytes <= 0 {
				return error('vulpi.plugins.http: HPACK decoded header size exceeds limit ${byte_cap}')
			}
			val, next3 := hpack_decode_string(block, pos, rem_bytes)!
			pos = next3
			total_bytes += name.len + val.len + 32
			if out.len >= hdr_cap {
				return error('vulpi.plugins.http: HPACK header count exceeds limit ${hdr_cap}')
			}
			if total_bytes > byte_cap {
				return error('vulpi.plugins.http: HPACK decoded header size ${total_bytes} exceeds limit ${byte_cap}')
			}
			out << [name, val]!
		}
	}
	return out
}

// HpackEncoder encodes HTTP/2 request header blocks using static table lookups
// and RFC 7541 literal representations (never indexing sensitive auth/cookie headers).
pub struct HpackEncoder {}

// new_hpack_encoder constructs an `HpackEncoder`.
pub fn new_hpack_encoder() HpackEncoder {
	return HpackEncoder{}
}

fn find_static_hpack_match(name string, value string) (int, bool) {
	mut name_only_idx := 0
	for i := 1; i < hpack_static_table.len; i++ {
		entry := hpack_static_table[i]
		if entry.name == name {
			if entry.value == value {
				return i, true
			}
			if name_only_idx == 0 {
				name_only_idx = i
			}
		}
	}
	return name_only_idx, false
}

fn is_sensitive_h2_header(name string) bool {
	return name in ['authorization', 'proxy-authorization', 'cookie', 'set-cookie']
}

// encode_headers encodes ordered `(name, value)` header pairs into an HPACK block.
pub fn (e HpackEncoder) encode_headers(headers [][2]string) []u8 {
	mut out := []u8{cap: headers.len * 24}
	for pair in headers {
		name := pair[0].to_lower()
		val := pair[1]
		idx, exact := find_static_hpack_match(name, val)
		if exact {
			hpack_encode_int(mut out, idx, 7, 0x80)
			continue
		}
		prefix_mask := if is_sensitive_h2_header(name) { u8(0x10) } else { u8(0x00) }
		if idx > 0 {
			hpack_encode_int(mut out, idx, 4, prefix_mask)
		} else {
			out << prefix_mask
			hpack_encode_string(mut out, name)
		}
		hpack_encode_string(mut out, val)
	}
	return out
}
