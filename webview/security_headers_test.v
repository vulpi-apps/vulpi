module webview

fn test_configurable_response_headers_and_cross_origin_isolation() ! {
	mut reg := new_protocol_registry()
	reg.register_asset('index.html', '<html><body>hi</body></html>'.bytes(), 'text/html; charset=utf-8')!

	// Configure COOP/COEP headers for SharedArrayBuffer / crossOriginIsolated === true.
	reg.enable_cross_origin_isolation()
	resp := reg.resolve_request(ProtocolRequest{
		method: 'GET'
		uri:    'vulpi://app/index.html'
	})!
	assert resp.status == 200
	assert resp.headers['Cross-Origin-Opener-Policy'] == 'same-origin'
	assert resp.headers['Cross-Origin-Embedder-Policy'] == 'require-corp'
	assert resp.headers['Cross-Origin-Resource-Policy'] == 'same-origin'

	// Custom headers validate and reject CRLF injection & transport overrides.
	reg.set_response_headers({
		'Cross-Origin-Opener-Policy':   'same-origin'
		'Cross-Origin-Embedder-Policy': 'require-corp'
		'Permissions-Policy':           'geolocation=()'
	})!
	resp2 := reg.resolve_request(ProtocolRequest{
		method: 'GET'
		uri:    'vulpi://app/index.html'
	})!
	assert resp2.headers['Permissions-Policy'] == 'geolocation=()'
	assert resp2.headers['Cross-Origin-Opener-Policy'] == 'same-origin'

	if _ := reg.set_response_headers({
		'X-Test': 'ok\r\nEvil: injected'
	}) {
		assert false, 'CRLF in header value must be rejected'
	}
	if _ := reg.set_response_headers({
		'Content-Length': '999'
	}) {
		assert false, 'transport framing header override must be rejected'
	}
	if _ := reg.set_response_headers({
		'Set-Cookie': 'a=b'
	}) {
		assert false, 'Set-Cookie header override must be rejected'
	}
}

fn test_strict_csp_and_per_response_nonces() ! {
	assert !strict_csp_header.contains("'unsafe-inline'")
	assert strict_csp_header.contains("script-src 'self' vulpi:")
	assert strict_csp_header.contains("style-src 'self' vulpi:")

	mut reg := new_protocol_registry()
	reg.set_csp(strict_csp_header)
	reg.set_csp_nonce_enabled(true)
	html := '<!doctype html><html><head><style>body{color:red}</style></head><body><script>console.log(1)</script></body></html>'
	reg.register_asset('index.html', html.bytes(), 'text/html; charset=utf-8')!

	r1 := reg.resolve_request(ProtocolRequest{
		method: 'GET'
		uri:    'vulpi://app/index.html'
	})!
	r2 := reg.resolve_request(ProtocolRequest{
		method: 'GET'
		uri:    'vulpi://app/index.html'
	})!
	csp1 := r1.headers['Content-Security-Policy']
	csp2 := r2.headers['Content-Security-Policy']
	assert csp1.contains("'nonce-")
	assert !csp1.contains("'unsafe-inline'")
	assert csp1 != csp2, 'each HTML response must receive a fresh cryptographic nonce'
	body1 := r1.body.bytestr()
	assert body1.contains('<style nonce="')
	assert body1.contains('<script nonce="')

	// Hash computation matches W3C sha256-<base64> syntax.
	h := compute_csp_sha256_hash('body{color:red}')
	assert h.starts_with("'sha256-") && h.ends_with("'")
	merged := inject_csp_sources_into_policy(default_csp_header, [], [h], true)
	assert !merged.contains("'unsafe-inline'")
	assert merged.contains(h)
}

fn test_freeze_prototype_init_script_contents() {
	assert freeze_prototype_init_script.contains('Object.freeze')
	assert freeze_prototype_init_script.contains('Object.prototype')
	assert freeze_prototype_init_script.contains('Array.prototype')
}
