module http

// HttpPrng holds deterministic xorshift64 state for HTTP fuzzing.
struct HttpPrng {
mut:
	state u64
}

// next advances the PRNG and returns the next 64-bit word.
fn (mut p HttpPrng) next() u64 {
	p.state ^= p.state << 13
	p.state ^= p.state >> 7
	p.state ^= p.state << 17
	return p.state
}

// next_str produces a deterministic pseudo-random byte string.
fn (mut p HttpPrng) next_str(max_len int) string {
	n := int(p.next() % u64(max_len + 1))
	mut out := []u8{len: n}
	for i in 0 .. n {
		out[i] = u8(p.next() & 0xff)
	}
	return out.bytestr()
}

// test_fuzz_http_url_and_header_validation exercises validate_url and
// validate_headers against adversarial and PRNG-generated inputs.
fn test_fuzz_http_url_and_header_validation() {
	client := HttpClient{
		allowed_hosts: ['api.example.com', 'localhost']
	}
	bad_urls := [
		'',
		' ',
		'https://' + 'user:pass@api.example.com/path',
		'https://api.example.com/#frag',
		'http://api.example.com/plain',
		'javascript:alert(1)',
		'file:///etc/passwd',
		'https://evil.example.com/',
		'https://sub.api.example.com/',
		'https://api.example.com/\r\nX-Injected: 1',
		'https://api.example.com/\x00',
	]
	for u in bad_urls {
		mut failed := false
		_ = client.validate_url(u) or {
			failed = true
			''
		}
		assert failed, 'expected URL rejected: "${u}"'
	}

	bad_headers := [
		map[string]string{
			'': 'val'
		},
		map[string]string{
			'Bad Header': 'val'
		},
		map[string]string{
			'X-Test:': 'val'
		},
		map[string]string{
			'X-Test': 'val\r\nEvil: 1'
		},
		map[string]string{
			'X-Test': 'val\nEvil: 1'
		},
		map[string]string{
			'X-Test': 'val\x00'
		},
	]
	for h in bad_headers {
		mut failed := false
		validate_headers(h) or { failed = true }
		assert failed
	}

	mut prng := HttpPrng{
		state: 0x1122334455667788
	}
	for _ in 0 .. 250 {
		raw := prng.next_str(128)
		_ = client.validate_url(raw) or { '' }
		_ = parse_http_url(raw, true) or { ParsedHttpUrl{} }
		_, _, _, _ := parse_response_head(raw.bytes(), 64) or { 0, '', [][2]string{}, map[string]string{} }
		_ = parse_method(raw) or { HttpMethod.get }
		validate_headers({
			raw: raw
		}) or {}
	}
}
