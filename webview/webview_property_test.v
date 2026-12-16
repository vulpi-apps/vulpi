module webview

// Property-based and corpus-driven fuzz tests for the parsers that sit on the
// webview trust boundary: the bridge envelope parser, DeepLinkRoute.accepts,
// clean_protocol_path, parse_byte_range, and the origin helpers.
//
// Seed inputs live in fuzz/corpus/<target>/. Each seed is mutated with a
// deterministic PRNG. Set VULPI_FUZZ_ITERS to raise the per-target mutation
// count (CI uses a larger value; the default keeps local runs fast) and
// VULPI_FUZZ_SEED to explore a different deterministic stream.
import os
import json2
import vulpi.ipc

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

// --- DeepLinkRoute.accepts ---------------------------------------------

fn deep_link_reference(scheme string, authority string, url string) bool {
	if url.len > 8192 {
		return false
	}
	for ch in url {
		if ch <= 32 || ch == 127 || ch == 92 {
			return false
		}
	}
	prefix := scheme + '://' + authority
	if !url.starts_with(prefix) {
		return false
	}
	if url.len == prefix.len {
		return true
	}
	return url[prefix.len] in [`/`, `?`, `#`]
}

fn test_property_deep_link_accepts() {
	route := DeepLinkRoute{
		scheme:    'example-app'
		authority: 'auth.callback'
	}
	// Known confusion attempts must all be rejected.
	for bad in ['example-app://auth.callback@evil.test/', 'example-app://auth.callback.evil.test/',
		'example-app://auth.callbackevil/', 'example-app://auth.callback:80/',
		'example-app://AUTH.callback/', 'EXAMPLE-APP://auth.callback/', 'example-app:/auth.callback/',
		'example-app://auth.callback\\@evil/', 'example-app://auth.callback/ x',
		'example-app://auth.callback/\r\nX: y', ' example-app://auth.callback/',
		'example-app://auth.callback/\0', 'example-app://auth.callback/\x7f', 'example-app://',
		''] {
		assert !route.accepts(bad), 'must reject ${bad.bytes()}'
	}
	assert route.accepts('example-app://auth.callback')
	assert route.accepts('example-app://auth.callback/path?code=1#f')
	assert route.accepts('example-app://auth.callback?x=1')
	assert route.accepts('example-app://auth.callback#f')

	mut rng := new_fuzz_rng(1)
	seeds := fuzz_corpus('deep_link')
	for _ in 0 .. fuzz_iters() {
		url := rng.mutate(seeds[rng.below(seeds.len)])
		got := route.accepts(url)
		assert got == deep_link_reference(route.scheme, route.authority, url), 'accepts mismatch for ${url.bytes()}'
		if got {
			assert url.starts_with('example-app://auth.callback')
		}
	}
	// Random (often invalid) routes: accepts must never panic, and a route
	// that fails validation must never accept anything.
	for _ in 0 .. fuzz_iters() {
		r := DeepLinkRoute{
			scheme:    rng.mutate('example-app')
			authority: rng.mutate('auth.callback')
		}
		url := rng.mutate('${r.scheme}://${r.authority}/cb')
		valid := if _ := r.validate() { true } else { false }
		got := r.accepts(url)
		if !valid {
			assert !got
		}
		if got {
			assert deep_link_reference(r.scheme, r.authority, url)
			assert r.scheme !in ['http', 'https', 'file', 'data', 'javascript', 'about', 'vulpi']
		}
	}
}

// --- bridge envelope -----------------------------------------------------

fn test_property_bridge_message_parser() {
	mut rng := new_fuzz_rng(2)
	seeds := fuzz_corpus('bridge')
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		limit := [1, 16, 64, 128, 256, 4096, 0][rng.below(7)]
		eff := if limit > 0 { limit } else { ipc.default_max_message_bytes }
		if msg := parse_bridge_message_with_limit(raw, limit) {
			assert raw.len <= eff
			assert msg.id != ''
			assert msg.command != ''
		} else {
			// nothing to assert beyond "did not crash"
		}
		if raw.len > eff {
			mut rejected := false
			parse_bridge_message_with_limit(raw, limit) or { rejected = true }
			assert rejected, 'oversized envelope accepted'
		}
		// Differential: the compact fast path must agree with the JSON decoder.
		if fast := plain_bridge_message(raw) {
			full := json2.decode_standard[ipc.Message](raw) or {
				assert false, 'fast path accepted input json2 rejects: ${raw.bytes()}'
				return
			}
			assert fast.id == full.id
			assert fast.command == full.command
			assert fast.payload == full.payload
		}
	}
	for _ in 0 .. fuzz_iters() / 4 {
		raw := rng.random_string(300)
		parse_bridge_message_with_limit(raw, 256) or { continue }
	}
}

// --- clean_protocol_path -------------------------------------------------

fn fuzz_percent_decode(s string) string {
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len + 0 && s[i + 1].is_hex_digit() && s[i + 2].is_hex_digit() {
			out << u8(('0x' + s[i + 1..i + 3]).int())
			i += 3
			continue
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

fn assert_path_is_safe(path string, original string) {
	assert !path.contains('\\'), 'backslash survived: ${original.bytes()}'
	assert !path.contains('\0'), 'NUL survived: ${original.bytes()}'
	assert !path.starts_with('/'), 'absolute path: ${original.bytes()}'
	for seg in path.split('/') {
		assert seg != '..', 'dot-dot survived: ${original.bytes()}'
	}
	// Anything a downstream layer could percent-decode (up to three layers)
	// must still be free of traversal.
	mut cur := path
	for _ in 0 .. 3 {
		cur = fuzz_percent_decode(cur)
		for seg in cur.replace('\\', '/').split('/') {
			assert seg != '..', 'encoded traversal survived: ${original.bytes()}'
		}
		assert !cur.contains('\0'), 'encoded NUL survived: ${original.bytes()}'
	}
}

fn test_property_clean_protocol_path() {
	mut rng := new_fuzz_rng(3)
	seeds := fuzz_corpus('protocol_path')
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		cleaned := clean_protocol_path(raw) or { continue }
		assert_path_is_safe(cleaned, raw)
		again := clean_protocol_path(cleaned) or {
			assert false, 'cleaned path is not stable: ${raw.bytes()} -> ${cleaned.bytes()}'
			return
		}
		assert again == cleaned
	}
}

// --- parse_byte_range ----------------------------------------------------

fn test_property_parse_byte_range() {
	mut rng := new_fuzz_rng(4)
	seeds := fuzz_corpus('byte_range')
	totals := [u64(1), 2, 10, 100, 4096, 1 << 32, max_u64 - 1, max_u64]
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		total := totals[rng.below(totals.len)]
		start, end := parse_byte_range(raw, total) or { continue }
		assert start <= end, 'inverted range from ${raw.bytes()}'
		assert end < total, 'range past end from ${raw.bytes()}'
	}
	// Grammar-based oracle for well-formed single ranges.
	for _ in 0 .. fuzz_iters() {
		total := u64(1 + rng.below(5000))
		a := u64(rng.below(6000))
		b := u64(rng.below(6000))
		got_s, got_e := parse_byte_range('bytes=${a}-${b}', total) or {
			assert a >= total || b < a, 'valid range rejected bytes=${a}-${b} total=${total}'
			continue
		}
		assert a < total && b >= a
		assert got_s == a
		assert got_e == if b >= total { total - 1 } else { b }
	}
	// Integer overflow boundaries must be rejected, never wrapped.
	for huge in ['18446744073709551616', '99999999999999999999999', '184467440737095516150'] {
		mut failed := false
		parse_byte_range('bytes=${huge}-', 100) or { failed = true }
		assert failed
		failed = false
		parse_byte_range('bytes=-${huge}', 100) or { failed = true }
		assert failed
		failed = false
		parse_byte_range('bytes=0-${huge}', 100) or { failed = true }
		// An end bound that overflows u64 is rejected rather than clamped.
		assert failed
	}
}

// --- origin helpers ------------------------------------------------------

fn test_property_extract_origin_and_matcher() {
	mut rng := new_fuzz_rng(5)
	seeds := fuzz_corpus('origin')
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		o := extract_origin(raw)
		if o != '' && o != 'about:blank' && o != 'file://' {
			assert o.contains('://')
			assert !o.contains('@'), 'credentials in origin ${o.bytes()} from ${raw.bytes()}'
			assert !o.contains_u8(0), 'NUL in origin ${o.bytes()} from ${raw.bytes()}'
			assert !o.contains('/') || o.count('/') == 2, 'path in origin ${o.bytes()}'
			for ch in o {
				assert ch > 32 && ch != 127, 'control/space in origin ${o.bytes()}'
			}
			// Origins are canonical: extracting from an origin is a no-op.
			assert extract_origin(o) == o, 'origin not idempotent ${o.bytes()}'
		}
		lower := raw.trim_space().to_lower()
		if lower.starts_with('javascript:') || lower.starts_with('data:')
			|| lower.starts_with('vbscript:') {
			assert o == ''
		}
		sender := rng.mutate(raw)
		expected := rng.mutate(raw)
		allowed := is_bridge_origin_allowed(sender, expected, [])
		if sender.trim_space() == '' && expected.trim_space() != '' {
			assert !allowed, 'empty sender allowed'
		}
		if allowed && expected.trim_space() != '*' {
			assert sender.trim_space() == expected.trim_space()
		}
		// Subframe opt-ins never widen access unless listed.
		sub := rng.mutate(raw)
		with_list := is_bridge_origin_allowed(sender, expected, [sub])
		if with_list && !allowed {
			assert sender.trim_space() == sub.trim_space() || sub.trim_space() == '*'
		}
	}
}

fn test_property_unwrap_linux_bridge_message() {
	mut rng := new_fuzz_rng(6)
	seeds := fuzz_corpus('bridge_envelope')
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		msg, origin := unwrap_linux_bridge_message(raw, 'tok-123', 'vulpi://app/index.html',
			[]) or { continue }
		// Success requires the exact token to be present in the envelope.
		assert raw.contains('tok-123')
		assert origin != ''
		_ = msg
	}
	// A wrong or empty token must never unwrap.
	for _ in 0 .. fuzz_iters() / 4 {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		unwrap_linux_bridge_message(raw, 'other-token', 'vulpi://app/', []) or { continue }
		assert raw.contains('other-token')
	}
}

// Regression: percent-escapes in the authority are decoded by the URL parser
// and must not smuggle NUL, whitespace or delimiters into an origin string.
fn test_extract_origin_rejects_decoded_authority_delimiters() {
	for url in ['https://example%00.test:8443/app', 'https://example%2f.test/', 'https://a%40evil.test/',
		'https://exa%20mple.test/', 'https://exa%0d%0ample.test/', 'https://example%5c.test/',
		'https://example%23.test/', 'https://example%3f.test/'] {
		assert extract_origin(url) == '', 'unsafe origin accepted for ${url}'
		assert !check_navigation(url, Config{
			url:                     'https://example.test/'
			allow_remote_navigation: true
		}), 'navigation allowed for ${url}'
	}
	assert extract_origin('https://Example.test:8443/app') == 'https://example.test:8443'
	assert extract_origin('http://[::1]:8080/x') == 'http://[::1]:8080'
}
