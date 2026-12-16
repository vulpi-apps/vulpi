module ipc

// Property-based and corpus-driven fuzz tests. Seeds live in
// fuzz/corpus/<target>/ and are mutated with a deterministic PRNG. Set
// VULPI_FUZZ_ITERS to raise the mutation count and VULPI_FUZZ_SEED to
// explore a different deterministic stream.
import os

struct FuzzRng {
mut:
	state u64
}

fn new_fuzz_rng(salt u64) FuzzRng {
	seed := os.getenv('VULPI_FUZZ_SEED').u64()
	mut r := FuzzRng{
		state: 0x9e3779b97f4a7c15 ^ (salt * 0x100000001b3) ^ seed
	}
	if r.state == 0 {
		r.state = 1
	}
	return r
}

fn (mut r FuzzRng) next() u64 {
	r.state ^= r.state << 13
	r.state ^= r.state >> 7
	r.state ^= r.state << 17
	return r.state
}

fn (mut r FuzzRng) below(n int) int {
	if n <= 1 {
		return 0
	}
	return int(r.next() % u64(n))
}

fn fuzz_iters() int {
	n := os.getenv('VULPI_FUZZ_ITERS').int()
	if n > 0 {
		return n
	}
	return 3000
}

// fuzz_corpus loads every seed file for `target`. A missing or empty corpus
// fails the test so a deleted seed directory cannot silently disable it.
fn fuzz_corpus(target string) []string {
	dir := os.join_path(os.dir(@FILE), '..', 'fuzz', 'corpus', target)
	files := os.ls(dir) or { panic('missing fuzz corpus ${dir}') }
	mut out := []string{}
	for f in files {
		out << os.read_file(os.join_path(dir, f)) or { panic('unreadable seed ${f}') }
	}
	assert out.len > 0, 'empty fuzz corpus for ${target}'
	return out
}

const fuzz_dictionary = ['..', '/', '\\', '%2e', '%2E', '%00', '%252e', '%5c', '\0', '"', '{',
	'}', ':', ',', '-', '=', 'bytes=', '://', '@', '?', '#', '\n', ' ', '\t', '0', '9',
	'18446744073709551615', '18446744073709551616']

fn (mut r FuzzRng) mutate(seed string) string {
	mut b := seed.bytes()
	rounds := 1 + r.below(4)
	for _ in 0 .. rounds {
		match r.below(6) {
			0 {
				if b.len > 0 {
					b[r.below(b.len)] ^= u8(1 << r.below(8))
				}
			}
			1 {
				if b.len > 0 {
					b.delete(r.below(b.len))
				}
			}
			2 {
				pos := r.below(b.len + 1)
				b.insert(pos, u8(r.next() & 0xff))
			}
			3 {
				tok := fuzz_dictionary[r.below(fuzz_dictionary.len)]
				pos := r.below(b.len + 1)
				b.insert(pos, tok.bytes())
			}
			4 {
				if b.len > 1 {
					cut := r.below(b.len)
					b = b[..cut].clone()
				}
			}
			else {
				if b.len > 0 && b.len < 1024 {
					b << b.clone()
				}
			}
		}
	}
	return b.bytestr()
}

fn (mut r FuzzRng) random_string(max_len int) string {
	n := r.below(max_len + 1)
	mut b := []u8{len: n}
	for i in 0 .. n {
		b[i] = u8(r.next() & 0xff)
	}
	return b.bytestr()
}

fn test_property_decode_message_and_channel_frame() {
	mut rng := new_fuzz_rng(11)
	seeds := fuzz_corpus('ipc_message')
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		limit := [1, 16, 64, 256, 4096, 0][rng.below(6)]
		eff := if limit > 0 { limit } else { default_max_message_bytes }
		if msg := decode_message(raw, limit) {
			assert raw.len <= eff
			assert msg.id.trim_space() != ''
			assert msg.command.trim_space() != ''
		}
		if raw.len > eff {
			mut rejected := false
			decode_message(raw, limit) or { rejected = true }
			assert rejected, 'oversized message accepted'
		}
		if frame := decode_channel_frame(raw, limit) {
			assert raw.len <= eff
			assert frame.channel_id.trim_space() != ''
			assert frame.event.trim_space() != ''
		}
	}
}

fn test_property_decode_binary_envelope_respects_caps() {
	mut rng := new_fuzz_rng(12)
	seeds := fuzz_corpus('binary_envelope')
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		limit := [1, 3, 16, 64, 1024, 0][rng.below(6)]
		eff := if limit > 0 { limit } else { default_max_binary_bytes }
		payload := decode_binary_envelope(raw, limit) or { continue }
		assert payload.data.len <= eff, 'decoded payload ${payload.data.len} exceeds cap ${eff}'
		assert payload.id.trim_space() != ''
		// A decoded payload must round-trip through the encoder.
		again := encode_binary_envelope(payload) or { continue }
		back := decode_binary_envelope(again, limit) or {
			assert false, 'round trip failed for ${raw.bytes()}'
			return
		}
		assert back.data == payload.data
		assert back.id == payload.id
	}
}

fn test_property_binary_assembler_never_exceeds_cap() {
	mut rng := new_fuzz_rng(13)
	seeds := fuzz_corpus('binary_envelope')
	mut assembler := new_binary_assembler(64)
	for i in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		total_chunks := 1 + rng.below(4)
		res := assembler.add_chunk(BinaryChunk{
			id:           'f-${rng.below(6)}'
			index:        rng.below(total_chunks + 1) - (i % 2)
			total_chunks: total_chunks
			total_bytes:  rng.below(200) - 20
			data_b64:     raw
			is_last:      i % 3 == 0
		}) or { continue }
		if res.complete {
			assert res.payload.data.len <= 64
		}
	}
	// Pending state must stay bounded by the number of distinct ids used.
	assert assembler.pending_count() <= 6
}
