module webview

// test_fuzz_protocol_uri_resolver exercises `resolve_uri` and `clean_protocol_path`
// across adversarial traversal, encoding, null-byte, and malformed URI inputs.
fn test_fuzz_protocol_uri_resolver() {
	mut reg := new_protocol_registry()
	reg.register_text_asset('index.html', '<h1>ok</h1>', '')!
	corpus := [
		'',
		'   ',
		'http://app/index.html',
		'javascript:alert(1)',
		'vulpi://app/',
		'vulpi://app/../etc/passwd',
		'vulpi://app/..%2f..%2fetc%2fpasswd',
		'vulpi://app/%2e%2e/%2e%2e/secret',
		'vulpi://app/%252e%252e/secret',
		'vulpi://app/sub\\..\\secret',
		'vulpi://app/file\0.txt',
		'vulpi://ipc-bin/../../etc/passwd',
		'vulpi://unknown/index.html',
		'vulpi://app/' + 'a/'.repeat(64) + 'index.html',
	]
	for raw in corpus {
		resp := reg.resolve_uri(raw) or { continue }
		assert resp.status in [200, 404]
	}
}

// test_fuzz_origin_and_bridge_parse_corpus exercises `extract_origin`,
// `check_navigation`, and `parse_bridge_message_with_limit` with malformed inputs.
fn test_fuzz_origin_and_bridge_parse_corpus() {
	cfg := Config{
		url: 'vulpi://app/index.html'
	}
	urls := [
		'',
		'\0',
		'javascript:void(0)',
		'DATA:text/html;base64,SGk=',
		'vbscript:msgbox(1)',
		'https://' + 'user:pass@example.com/a',
		'http://[::1]:8080/test',
		'vulpi://app/foo?bar=baz#frag',
		'file:///tmp/x/../y',
		'not a url ::: ///',
	]
	for u in urls {
		origin := extract_origin(u)
		if u.to_lower().starts_with('javascript:') || u.to_lower().starts_with('data:')
			|| u.to_lower().starts_with('vbscript:') {
			assert origin == ''
			assert !check_navigation(u, cfg)
		}
	}
	payloads := [
		'',
		'{',
		'{"id":"","command":"x","payload":""}',
		'{"id":"1","command":"","payload":""}',
		'{"id":"1","command":"x","payload":"' + 'z'.repeat(500) + '"}',
	]
	for raw in payloads {
		parse_bridge_message_with_limit(raw, 128) or { continue }
	}
	for range_hdr in ['', 'bytes=', 'bytes=-0', 'bytes=5-2', 'bytes=0-1,2-3', 'items=0-5',
		'bytes=abc-def'] {
		parse_byte_range(range_hdr, 100) or { continue }
	}
	for env_raw in ['', '{}', '{"__vulpi_t":"wrong"}', 'not-json'] {
		unwrap_linux_bridge_message(env_raw, 'secret', 'vulpi://app/', []) or { continue }
	}
}
