module webview

import os
import time
import vulpi.ipc

fn test_native_binary_response_reuses_bytes_while_public_response_owns_snapshot() {
	mut reg := new_protocol_registry()
	mut store := ipc.new_binary_store(1024)
	reg.attach_binary_store(&store)
	data := [u8(11), 22, 33, 44]
	uri := store.put(ipc.BinaryPayload{
		id:   'blob'
		data: data
	})!
	req := ProtocolRequest{ uri: uri }
	native := reg.resolve_with_body_mode(req, .native_copy)!
	snapshot := reg.resolve_request(req)!
	assert native.status == 200
	assert native.body.data == data.data
	assert snapshot.body.data != data.data
	assert native.headers == snapshot.headers
	assert native.headers['Content-Length'] == '4'
	assert native.headers['Cache-Control'] == 'no-store'
	assert native.headers['Access-Control-Allow-Origin'] == '*'
	store.delete('blob')
	assert native.body == data
	assert snapshot.body == data
	assert reg.resolve_with_body_mode(req, .native_copy)!.status == 404
}

fn test_native_asset_range_matches_public_response() {
	mut reg := new_protocol_registry()
	reg.register_asset('data.bin', [u8(1), 2, 3, 4], 'application/octet-stream')!
	req := ProtocolRequest{
		uri:   'vulpi://app/data.bin'
		range: 'bytes=1-2'
	}
	partial := reg.resolve_with_body_mode(req, .native_copy)!
	assert partial.status == 206
	assert partial.body == [u8(2), 3]
	assert partial.headers == reg.resolve_request(req)!.headers
	assert partial.headers['Content-Range'] == 'bytes 1-2/4'
	head := reg.resolve_with_body_mode(ProtocolRequest{ ...req, method: 'HEAD' }, .native_copy)!
	assert head.status == 206
	assert head.headers == partial.headers
	assert head.body.len == 0
	invalid := reg.resolve_with_body_mode(ProtocolRequest{ ...req, range: 'bytes=5-' }, .native_copy)!
	assert invalid.status == 416
	assert invalid.body.len == 0
	assert invalid.headers['Content-Range'] == 'bytes */4'
}

// test_custom_scheme_registry_headers_cors_and_csp tests custom scheme registration,
// CORS, no-store, X-Content-Type-Options, HEAD requests, and per-route CSP overrides.
fn test_custom_scheme_registry_headers_cors_and_csp() {
	mut reg := new_protocol_registry()
	mut reserved_err := false
	reg.register_scheme_handler('https', fn (_req ProtocolRequest) !ProtocolResponse {
		return ProtocolResponse{ status: 200 }
	}) or { reserved_err = true }
	assert reserved_err

	reg.register_scheme_handler('dezapp', fn (req ProtocolRequest) !ProtocolResponse {
		if req.path == 'app.html' {
			return ProtocolResponse{
				status:    200
				reason:    'OK'
				mime_type: 'text/html; charset=utf-8'
				body:      '<h1>App</h1>'.bytes()
				headers:   {
					'Content-Security-Policy': "default-src 'none'; script-src 'self'"
					'Cache-Control':           'no-store'
				}
			}
		}
		return ProtocolResponse{
			status:    404
			reason:    'Not Found'
			mime_type: 'text/plain; charset=utf-8'
			body:      'missing'.bytes()
		}
	})!
	assert 'dezapp' in reg.registered_schemes()

	resp := reg.resolve_request(ProtocolRequest{
		uri:    'dezapp://localhost/app.html'
		method: 'GET'
	})!
	assert resp.status == 200
	assert resp.body.bytestr() == '<h1>App</h1>'
	assert resp.headers['Access-Control-Allow-Origin'] or { '' } == '*'
	assert resp.headers['X-Content-Type-Options'] or { '' } == 'nosniff'
	assert resp.headers['Cache-Control'] or { '' } == 'no-store'
	assert resp.headers['Content-Security-Policy'] or { '' } == "default-src 'none'; script-src 'self'"

	head_resp := reg.resolve_request(ProtocolRequest{
		uri:    'dezapp://localhost/app.html'
		method: 'HEAD'
	})!
	assert head_resp.status == 200
	assert head_resp.body.len == 0
	assert head_resp.headers['Content-Length'] or { '' } == '12'

	opt_resp := reg.resolve_request(ProtocolRequest{
		uri:    'dezapp://localhost/app.html'
		method: 'OPTIONS'
	})!
	assert opt_resp.status == 204
	assert opt_resp.headers['Access-Control-Allow-Methods'] or { '' }.contains('GET')

	reg.unregister_scheme_handler('dezapp')
	assert 'dezapp' !in reg.registered_schemes()
}

// test_protocol_range_206_and_disk_streaming tests Range parsing (`206` & `416`)
// and disk-backed file streaming without pre-loading full file into RAM.
fn test_protocol_range_206_and_disk_streaming() {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_proto_stream_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }

	media_path := os.join_path(tmp_dir, 'clip.mp4')
	payload := '0123456789ABCDEF'.bytes() // 16 bytes
	os.write_file_array(media_path, payload)!

	mut reg := new_protocol_registry()
	reg.register_file_asset('media/clip.mp4', media_path, '')!

	// Probe first byte (Range: bytes=0-0)
	probe := reg.resolve_request(ProtocolRequest{
		uri:   'vulpi://app/media/clip.mp4'
		range: 'bytes=0-0'
	})!
	assert probe.status == 206
	assert probe.is_partial
	assert probe.file_path == media_path
	assert probe.range_start == 0
	assert probe.range_end == 0
	assert probe.total_size == 16
	assert probe.body.len == 0 // Disk response streams via file_path, not RAM body!
	assert probe.headers['Content-Range'] or { '' } == 'bytes 0-0/16'
	assert probe.headers['Accept-Ranges'] or { '' } == 'bytes'
	assert probe.headers['Content-Length'] or { '' } == '1'
	assert probe.mime_type == 'video/mp4'
	assert read_protocol_file_slice(probe.file_path, probe.range_start, probe.range_end)! == '0'.bytes()

	// Mid-file slice
	mid := reg.resolve_request(ProtocolRequest{
		uri:   'vulpi://app/media/clip.mp4'
		range: 'bytes=4-7'
	})!
	assert mid.status == 206
	assert mid.headers['Content-Range'] or { '' } == 'bytes 4-7/16'
	assert read_protocol_file_slice(mid.file_path, mid.range_start, mid.range_end)! == '4567'.bytes()

	// Suffix range
	sfx := reg.resolve_request(ProtocolRequest{
		uri:   'vulpi://app/media/clip.mp4'
		range: 'bytes=-4'
	})!
	assert sfx.status == 206
	assert sfx.range_start == 12 && sfx.range_end == 15
	assert read_protocol_file_slice(sfx.file_path, sfx.range_start, sfx.range_end)! == 'CDEF'.bytes()

	// Out of bounds -> 416 Range Not Satisfiable
	oob := reg.resolve_request(ProtocolRequest{
		uri:   'vulpi://app/media/clip.mp4'
		range: 'bytes=99-120'
	})!
	assert oob.status == 416
	assert oob.headers['Content-Range'] or { '' } == 'bytes */16'
}

// test_scheme_gate_fails_closed_with_503_until_ready verifies readiness gate behavior.
fn test_scheme_gate_fails_closed_with_503_until_ready() {
	mut reg := new_protocol_registry()
	reg.register_scheme_handler('asset', fn (_req ProtocolRequest) !ProtocolResponse {
		return ProtocolResponse{
			status:    200
			reason:    'OK'
			mime_type: 'text/plain; charset=utf-8'
			body:      'ready'.bytes()
		}
	})!
	gate := reg.set_scheme_gate('asset', true)
	assert !gate.is_ready()

	blocked := reg.resolve_uri('asset://localhost/file.txt')!
	assert blocked.status == 503
	assert blocked.headers['Cache-Control'] or { '' } == 'no-store'

	reg.mark_scheme_ready('asset')
	assert gate.is_ready()
	ok := reg.resolve_uri('asset://localhost/file.txt')!
	assert ok.status == 200
	assert ok.body.bytestr() == 'ready'
}

// test_mime_types_media_and_fonts verifies newly added audio/video/font/doc MIME types.
fn test_mime_types_media_and_fonts() {
	assert mime_type_for_path('a.mp3') == 'audio/mpeg'
	assert mime_type_for_path('a.wav') == 'audio/wav'
	assert mime_type_for_path('a.ogg') == 'audio/ogg'
	assert mime_type_for_path('a.opus') == 'audio/opus'
	assert mime_type_for_path('a.m4a') == 'audio/mp4'
	assert mime_type_for_path('a.aac') == 'audio/aac'
	assert mime_type_for_path('a.flac') == 'audio/flac'
	assert mime_type_for_path('a.weba') == 'audio/webm'
	assert mime_type_for_path('v.mp4') == 'video/mp4'
	assert mime_type_for_path('v.m4v') == 'video/mp4'
	assert mime_type_for_path('v.webm') == 'video/webm'
	assert mime_type_for_path('v.ogv') == 'video/ogg'
	assert mime_type_for_path('v.mov') == 'video/quicktime'
	assert mime_type_for_path('i.avif') == 'image/avif'
	assert mime_type_for_path('i.bmp') == 'image/bmp'
	assert mime_type_for_path('f.otf') == 'font/otf'
	assert mime_type_for_path('d.csv') == 'text/csv; charset=utf-8'
	assert mime_type_for_path('r.md') == 'text/markdown; charset=utf-8'
}

// test_content_rules_and_custom_scheme_config verifies rule parsing, third-party
// block evaluation, and Config validation with Track A fields.
fn test_content_rules_and_custom_scheme_config() {
	rules := default_child_frame_block_rules_json()
	parsed := parse_content_rules(rules)!
	assert parsed.len == 2
	assert is_request_blocked_by_rules(rules, 'https://evil.example/a.js', 'script',
		'dezapp://localhost/index.html')
	assert is_request_blocked_by_rules(rules, 'wss://evil.example/ws', 'raw', 'dezapp://localhost/index.html')
	assert !is_request_blocked_by_rules(rules, 'dezapp://localhost/chunk.js', 'script',
		'dezapp://localhost/index.html')

	cfg := Config{
		title:                   'Dez'
		width:                   1200
		height:                  800
		url:                     'dezapp://localhost/index.html'
		min_width:               600
		min_height:              400
		resizable:               true
		drag_drop_enabled:       true
		automation:              true
		custom_schemes:          ['dezapp', 'asset']
		content_rules_json:      rules
		disable_link_preconnect: true
		disable_webrtc:          true
	}
	cfg.validate()!
	assert check_navigation('dezapp://localhost/view', cfg)
	assert check_navigation('asset://localhost/clip.mp4', cfg)
	assert !check_navigation('https://evil.example/', cfg)
}

// test_scheme_gate_wait_ready_channel verifies event-driven SchemeGate wakeup and reset.
fn test_scheme_gate_wait_ready_channel() {
	mut gate := new_scheme_gate()
	assert !gate.wait_ready(15)

	t := spawn fn (mut g SchemeGate) {
		time.sleep(20 * time.millisecond)
		g.set_ready()
	}(mut gate)
	assert gate.wait_ready(1000)
	t.wait()
	assert gate.wait_ready(0)

	gate.reset()
	assert !gate.is_ready()
	assert !gate.wait_ready(10)
}

fn test_custom_scheme_and_vulpi_both_reject_traversal() {
	mut reg := new_protocol_registry()
	reg.register_text_asset('index.html', 'ok', 'text/html')!
	mut handler_calls := 0
	calls_ref := &handler_calls
	reg.register_scheme_handler('dezapp', fn [calls_ref] (req ProtocolRequest) !ProtocolResponse {
		unsafe {
			*calls_ref = *calls_ref + 1
		}
		return ProtocolResponse{
			status:    200
			reason:    'OK'
			mime_type: 'text/plain; charset=utf-8'
			body:      'ok:${req.path}'.bytes()
		}
	})!

	// Legitimate custom-scheme routes continue to work cleanly.
	ok_resp := reg.resolve_uri('dezapp://localhost/works/chapter1.html')!
	assert ok_resp.status == 200
	assert ok_resp.body.bytestr() == 'ok:works/chapter1.html'
	assert handler_calls == 1

	// H-4: Custom scheme handlers must NEVER receive traversal paths (`..`, `%2e%2e`, NUL).
	for bad_uri in [
		'dezapp://app/../../etc/passwd',
		'dezapp://localhost/works/..%2f..%2fapp_state.json',
		'dezapp://app/%2e%2e/secret',
		'dezapp://app/foo%00bar',
	] {
		resp := reg.resolve_uri(bad_uri)!
		assert resp.status == 400, 'expected 400 for "${bad_uri}", got ${resp.status}'
	}
	assert handler_calls == 1

	// Built-in vulpi:// still strictly rejects traversal before asset lookup.
	mut vulpi_err := false
	reg.resolve_uri('vulpi://app/works/..%2f..%2fapp_state.json') or { vulpi_err = true }
	assert vulpi_err
}
