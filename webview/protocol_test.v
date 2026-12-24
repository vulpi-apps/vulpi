module webview

import net.urllib
import os
import time
import vulpi.ipc

fn test_protocol_header_preserves_first_case_insensitive_match() {
	req := ProtocolRequest{
		headers: {
			'X-Range': 'unrelated'
			'rAnGe':   ' bytes=0-3 '
			'Range':   'bytes=4-7'
		}
	}
	assert req.header('RANGE') == ' bytes=0-3 '
	assert req.effective_range() == 'bytes=0-3'
	assert req.header('missing') == ''
}

fn test_protocol_header_preserves_unicode_case_matching() {
	req := ProtocolRequest{
		headers: {
			'Other': 'a'
			'X-Ä':   'b'
		}
	}
	assert req.header('x-ä') == 'b'
}

fn test_protocol_explicit_range_precedes_header_lookup() {
	req := ProtocolRequest{
		range:   ' bytes=1-2 '
		headers: {
			'Range': 'bytes=0-3'
		}
	}
	assert req.effective_range() == 'bytes=1-2'
}

fn test_native_binary_response_reuses_bytes_while_public_response_owns_snapshot() {
	mut reg := new_protocol_registry()
	mut store := ipc.new_binary_store(1024)
	reg.attach_binary_store(&store)
	data := [u8(11), 22, 33, 44]
	uri := store.put(ipc.BinaryPayload{
		id:   'blob'
		data: data
	})!
	req := ProtocolRequest{
		uri:     uri
		headers: {
			'Origin': 'vulpi://app'
		}
	}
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

fn test_binary_snapshot_omits_spare_capacity() ! {
	mut reg := new_protocol_registry()
	mut store := ipc.new_binary_store(4)
	reg.attach_binary_store(&store)
	mut data := []u8{cap: 4096}
	data << [u8(1), 2, 3, 4]
	uri := store.put(ipc.BinaryPayload{ id: 'short', data: data })!
	snapshot := reg.resolve_request(ProtocolRequest{
		uri:     uri
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert snapshot.body.cap == 4
	assert snapshot.body.data != data.data
	assert snapshot.body == data
	assert snapshot.headers['Content-Length'] == '4'
}

fn test_registered_asset_owns_only_live_bytes() ! {
	mut reg := new_protocol_registry()
	mut data := []u8{len: 4096, init: 42}
	data.trim(2)
	reg.register_asset('short.bin', data, 'application/octet-stream')!
	data[0] = 99
	assert reg.assets['short.bin'].data.cap == 2
	resp := reg.resolve_uri('vulpi://app/short.bin')!
	assert resp.body == [u8(42), 42]
}

fn test_empty_snapshot_drops_reserved_buffer() {
	data := []u8{cap: 4096}
	resp := build_ranged_bytes_response(data, 'application/octet-stream', 'GET', '', {})
	assert resp.status == 200
	assert resp.body.len == 0
	assert resp.body.cap == 0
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

fn test_custom_ranges_leave_handler_headers_unchanged() ! {
	source := ProtocolResponse{
		status:  200
		body:    'abcdef'.bytes()
		headers: {
			'Cache-Control': 'private'
			'ETag':          '"original"'
		}
	}
	partial := finalize_protocol_response(source, 'GET', 'bytes=1-3', '*')!
	assert partial.status == 206
	assert partial.body.bytestr() == 'bcd'
	assert partial.headers['Content-Type'] == 'application/octet-stream'
	assert partial.headers['Access-Control-Allow-Origin'] == '*'
	assert partial.headers['Cache-Control'] == 'private'
	assert partial.headers['X-Content-Type-Options'] == 'nosniff'
	assert partial.headers['Accept-Ranges'] == 'bytes'
	rejected := finalize_protocol_response(source, 'HEAD', 'bytes=6-', '')!
	assert rejected.status == 416
	assert rejected.headers['Content-Range'] == 'bytes */6'
	assert 'Access-Control-Allow-Origin' !in rejected.headers
	assert partial.headers['Content-Range'] == 'bytes 1-3/6'
	assert source.headers.len == 2
	assert source.headers['ETag'] == '"original"'
}

fn test_public_range_builder_preserves_caller_headers() {
	headers := {
		'Accept-Ranges': 'none'
	}
	resp := build_ranged_bytes_response('abcdef'.bytes(), 'text/plain', 'HEAD', 'bytes=1-3', headers)
	assert resp.status == 206
	assert resp.body.len == 0
	assert resp.headers['Content-Length'] == '3'
	assert resp.headers['Accept-Ranges'] == 'none'
	assert headers.len == 1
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

fn test_registered_file_headers_match_memory_across_range_requests() ! {
	mut reg := new_protocol_registry()
	reg.register_file_asset('file.bin', @FILE, '  application/octet-stream  ')!
	reg.register_asset('memory.bin', os.read_bytes(@FILE)!, 'application/octet-stream')!
	reg.set_csp("default-src 'none'")
	for origin in ['https://app.example', ''] {
		reg.set_cors_origin(origin)
		for range in ['', 'bytes=1-2', 'bytes=999999999-'] {
			req := ProtocolRequest{
				uri:    'vulpi://app/file.bin'
				method: 'HEAD'
				range:  range
			}
			file := reg.resolve_request(req)!
			memory := reg.resolve_request(ProtocolRequest{ ...req, uri: 'vulpi://app/memory.bin' })!
			assert file.status == memory.status
			assert file.headers == memory.headers
			assert file.headers['Content-Security-Policy'] == "default-src 'none'"
			assert file.headers['Content-Type'] == 'application/octet-stream'
			assert file.file_path == ''
		}
	}
}

fn test_asset_response_headers_are_independent_across_policy_changes() ! {
	mut reg := new_protocol_registry()
	reg.register_text_asset('item', 'abc', 'text/plain')!
	uri := 'vulpi://app/item'
	first := reg.resolve_request(ProtocolRequest{ uri: uri, range: 'bytes=0-1' })!
	reg.set_csp("default-src 'none'")
	reg.set_cors_origin('')
	second := reg.resolve_uri(uri)!
	assert 'Content-Range' !in second.headers
	assert 'Access-Control-Allow-Origin' !in second.headers
	assert 'Access-Control-Expose-Headers' !in second.headers
	assert second.headers['Content-Security-Policy'] == "default-src 'none'"
	assert first.headers['Content-Security-Policy'] == default_csp_header
	assert first.headers['Access-Control-Allow-Origin'] == '*'
	assert first.headers['Content-Range'] == 'bytes 0-1/3'
}

fn test_binary_response_headers_follow_current_origin_without_asset_csp() ! {
	mut reg := new_protocol_registry()
	mut store := ipc.new_binary_store(1024)
	reg.attach_binary_store(&store)
	uri := store.put(ipc.BinaryPayload{ id: 'blob', mime_type: 'image/png', data: [u8(1)] })!
	reg.set_cors_origin('https://app.example')
	first := reg.resolve_request(ProtocolRequest{
		uri:     uri
		headers: {
			'Origin': 'https://app.example'
		}
	})!
	reg.set_cors_origin('')
	second := reg.resolve_request(ProtocolRequest{
		uri:     uri
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert 'Access-Control-Allow-Origin' !in second.headers
	assert 'Access-Control-Expose-Headers' !in second.headers
	assert first.headers['Access-Control-Allow-Origin'] == 'https://app.example'
	assert first.headers['Access-Control-Expose-Headers'] == 'Content-Range, Accept-Ranges, Content-Length, Content-Type, X-Vulpi-Error-Code'
	assert first.headers['Content-Type'] == 'image/png'
	assert 'Content-Security-Policy' !in first.headers
}

fn test_empty_registered_route_wins_over_spa_fallback() ! {
	mut reg := new_protocol_registry()
	reg.register_text_asset('index.html', 'fallback', 'text/html')!
	reg.register_asset('empty', []u8{}, 'application/octet-stream')!
	empty := reg.resolve_uri('vulpi://app/empty')!
	assert empty.status == 200
	assert empty.body.len == 0
	assert reg.resolve_uri('vulpi://app/missing')!.body.bytestr() == 'fallback'
	reg.set_spa_fallback(false)
	assert reg.resolve_uri('vulpi://app/missing')!.status == 404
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

fn test_protocol_component_matches_lowercase_and_override_rules() {
	for value in ['', ' ', 'ipc-bin', '  App  ', 'LOCALHOST:8080', 'Éxample.ORG', 'aΩ'] {
		expected := if value.trim_space() == '' {
			'fallback'
		} else {
			value.trim_space().to_lower()
		}
		assert protocol_component(value, 'FallBack') == expected
	}
	assert protocol_component('', 'aΩ') == 'aΩ'.to_lower()
}

fn test_protocol_routing_uses_current_binary_store() ! {
	mut reg := new_protocol_registry()
	uri := 'vulpi://ipc-bin/item'
	req := ProtocolRequest{
		uri:     uri
		headers: {
			'Origin': 'vulpi://app'
		}
	}
	assert reg.resolve_request(req)!.status == 404
	mut first := ipc.new_binary_store(16)
	first.put(ipc.BinaryPayload{ id: 'item', data: 'first'.bytes() })!
	reg.attach_binary_store(&first)
	assert reg.resolve_request(req)!.body.bytestr() == 'first'
	mut second := ipc.new_binary_store(16)
	second.put(ipc.BinaryPayload{ id: 'item', data: 'second'.bytes() })!
	reg.attach_binary_store(&second)
	assert reg.resolve_request(req)!.body.bytestr() == 'second'
	reg.clear()
	assert reg.resolve_request(req)!.status == 404
}

fn test_protocol_uri_matches_url_parser_for_builtin_paths() ! {
	for uri in ['vulpi://app/', 'vulpi://app/static/A_z-1.~js', 'vulpi://localhost/a//b',
		'vulpi://ipc-bin/payload-42'] {
		actual := parse_protocol_uri(uri)!
		expected := urllib.parse(uri)!
		assert actual.scheme == expected.scheme
		assert actual.host == expected.host
		assert actual.path == expected.path
	}
}

fn test_protocol_uri_preserves_url_decoding_and_authority_boundaries() ! {
	mut reg := new_protocol_registry()
	reg.register_text_asset('main.js', 'ok', 'application/javascript')!
	resp := reg.resolve_uri('vulpi://app/m%61in.js?v=2#entry')!
	assert resp.body.bytestr() == 'ok'
	unknown := reg.resolve_uri('vulpi://app.example/main.js')!
	assert unknown.status == 404
}

fn test_protocol_uri_rejects_malformed_escape_with_explicit_path() {
	mut reg := new_protocol_registry()
	mut rejected := false
	reg.resolve_request(ProtocolRequest{
		uri:  'vulpi://app/bad%zz'
		path: '/main.js'
	}) or { rejected = true }
	assert rejected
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

fn test_http_headers_block_preserves_range_and_empty_values() {
	assert format_http_headers_block({
		'Content-Range': 'bytes 0-9/100'
		'X-Empty':       ''
		'X-Label':       'café  au lait'
	}) == 'Content-Range: bytes 0-9/100\r\nX-Empty: \r\nX-Label: café  au lait'
}

fn test_http_headers_block_strips_line_breaks_and_padding() {
	assert format_http_headers_block({
		' \tX-\rName\n ': ' \nfoo\r\nbar\t'
		'\tX-Test ':      ' padded '
	}) == 'X-Name: foobar\r\nX-Test: padded'
}

fn test_http_headers_block_omits_blank_names() {
	assert format_http_headers_block(map[string]string{}) == ''
	assert format_http_headers_block({
		'\r\n ': 'ignored'
		'':      'ignored'
	}) == ''
}

fn test_header_block_grows_past_initial_capacity() {
	value := 'ab'.repeat(8192)
	assert format_http_headers_block({
		'X-Long': value
	}) == 'X-Long: ${value}'
}

fn test_header_block_keeps_fields_after_initial_reservation_limit() {
	mut headers := map[string]string{}
	mut lines := []string{}
	for i in 0 .. 140 {
		headers['X-Field-${i}'] = 'value'
		lines << 'X-Field-${i}: value'
	}
	assert format_http_headers_block(headers) == lines.join('\r\n')
}

fn test_protocol_file_slice_short_read_and_independent_storage() ! {
	path := os.join_path(os.temp_dir(), 'vulpi_short_slice_${os.getpid()}')
	os.write_file(path, '0123456789')!
	defer { os.rm(path) or {} }
	first := read_protocol_file_slice(path, 2, 5)!
	last := read_protocol_file_slice(path, 8, 262151)!
	assert last == '89'.bytes()
	assert last.cap == last.len
	assert first == '2345'.bytes()
	assert read_protocol_file_slice(path, 10, 20)!.len == 0
	assert read_protocol_file_slice(path, 9, 8)!.len == 0
}

fn test_protocol_slices_reopen_replaced_file() ! {
	path := os.join_path(os.temp_dir(), 'vulpi_replace_slice_${os.getpid()}')
	os.write_file(path, '012345')!
	defer { os.rm(path) or {} }
	assert read_protocol_file_slice(path, 1, 3)! == '123'.bytes()
	os.rm(path)!
	os.write_file(path, 'abcdef')!
	mut buf := []u8{len: 3}
	assert read_protocol_file_slice_into(path, 1, 3, mut buf)! == 3
	assert buf == 'bcd'.bytes()
}

fn test_protocol_missing_file_leaves_reusable_buffer_untouched() {
	path := os.join_path(os.temp_dir(), 'vulpi_missing_slice_${os.getpid()}')
	mut buf := [u8(42)]
	mut failed := false
	read_protocol_file_slice_into(path, 0, 0, mut buf) or { failed = true }
	assert failed
	assert buf == [u8(42)]
}

fn test_protocol_file_slice_inclusive_length_overflow() {
	mut rejected := false
	read_protocol_file_slice('', 0, max_u64) or {
		rejected = err.msg().contains('exceeds bounded read limit')
	}
	assert rejected
}

fn test_protocol_file_range_refreshes_metadata() ! {
	path := os.join_path(os.temp_dir(), 'vulpi_range_resize_${os.getpid()}')
	os.write_file(path, 'abcd')!
	defer { os.rm(path) or {} }
	mut reg := new_protocol_registry()
	reg.register_file_asset('clip.bin', path, '')!
	req := ProtocolRequest{
		uri:    'vulpi://app/clip.bin'
		method: 'HEAD'
		range:  'ByTeS=2-'
	}
	original := reg.resolve_request(req)!
	assert original.status == 206
	assert original.file_path == ''
	assert original.headers['Content-Range'] == 'bytes 2-3/4'
	os.write_file(path, 'a')!
	short := reg.resolve_request(req)!
	assert short.status == 416
	assert short.headers['Content-Range'] == 'bytes */1'
	os.rm(path)!
	missing := reg.resolve_request(req)!
	assert missing.status == 404
	assert missing.body.len == 0
}

fn test_stream_protocol_file_preserves_caller_headers() ! {
	extra := {
		'Cache-Control': 'private'
	}
	resp := stream_protocol_file(@FILE, 'text/plain', 'bytes=0-0', extra)!
	assert resp.status == 206
	assert resp.headers['Cache-Control'] == 'private'
	assert extra.len == 1
	assert 'Content-Range' !in extra
}

fn test_protocol_rejects_overflowing_range_bounds() ! {
	for header in ['bytes=18446744073709551616-', 'bytes=0-18446744073709551616',
		'bytes=-18446744073709551616'] {
		resp := stream_protocol_file(@FILE, 'text/plain', header, {})!
		assert resp.status == 416
	}
}

fn test_protocol_reusable_slice_buffer() ! {
	path := os.join_path(os.temp_dir(), 'vulpi_reuse_slice_${os.getpid()}')
	os.write_file(path, '0123456789')!
	defer { os.rm(path) or {} }
	mut buf := []u8{len: 4}
	assert read_protocol_file_slice_into(path, 1, 4, mut buf)! == 4
	assert buf == '1234'.bytes()
	assert read_protocol_file_slice_into(path, 5, 6, mut buf)! == 2
	assert buf == '5634'.bytes()
	assert read_protocol_file_slice_into(path, 9, 12, mut buf)! == 1
	assert buf == '9634'.bytes()
	assert read_protocol_file_slice_into(path, 10, 13, mut buf)! == 0
}

fn test_protocol_reusable_slice_rejects_small_buffer() {
	mut buf := [u8(42)]
	mut rejected := false
	read_protocol_file_slice_into(@FILE, 0, 1, mut buf) or {
		rejected = err.msg().contains('buffer has 1')
	}
	assert rejected
	assert buf == [u8(42)]
}

fn test_byte_range_preserves_whitespace_and_case_handling() {
	start, end := parse_byte_range(' \tByTeS= 2 \t- 5\r\n', 10)!
	assert start == 2
	assert end == 5
	suffix_start, suffix_end := parse_byte_range('bytes= \t- 3 ', 10)!
	assert suffix_start == 7
	assert suffix_end == 9
	open_start, open_end := parse_byte_range('bytes= 4 - \t', 10)!
	assert open_start == 4
	assert open_end == 9
}

fn test_byte_range_rejects_invalid_decimal_intervals() {
	for header in ['bytes= - ', 'bytes=1 2-3', 'bytes=0-2 3', 'bytes=0--1', 'bytes=1-2,4-5',
		'bytes=+1-2', 'bytes=0-18446744073709551616', 'bytes=-18446744073709551616'] {
		mut rejected := false
		parse_byte_range(header, 100) or { rejected = true }
		assert rejected, header
	}
}

fn test_byte_range_accepts_max_u64_and_clamps_end() {
	start, end := parse_byte_range('bytes=18446744073709551614-18446744073709551615', max_u64)!
	assert start == max_u64 - 1
	assert end == max_u64 - 1
}

fn test_byte_range_decimal_boundaries_and_leading_zeroes() {
	start, end := parse_byte_range('bytes=9999999999999999999-10000000000000000000', max_u64)!
	assert start == u64(9999999999999999999)
	assert end == u64(10000000000000000000)
	padded_start, padded_end := parse_byte_range('bytes=00000000000000000000001-00000000000000000000003', 10)!
	assert padded_start == 1
	assert padded_end == 3
}

fn test_byte_range_rejects_overflow_with_leading_zeroes() {
	mut rejected := false
	parse_byte_range('bytes=0-00018446744073709551616', max_u64) or {
		rejected = err.msg().contains('overflow')
	}
	assert rejected
}

fn test_custom_scheme_allow_raw_uri_delegates_safe_path_and_intact_uri() ! {
	mut reg := new_protocol_registry()
	mut seen_paths := []string{}
	mut seen_uris := []string{}
	paths_ref := &seen_paths
	uris_ref := &seen_uris
	locked_csp := "default-src 'none'; sandbox"

	reg.register_scheme_handler_with_options('dezapp', fn [paths_ref, uris_ref, locked_csp] (req ProtocolRequest) !ProtocolResponse {
		unsafe {
			*paths_ref << req.path
			*uris_ref << req.uri
		}
		if req.path == '' {
			return ProtocolResponse{
				status:    404
				reason:    'Not Found'
				mime_type: 'text/plain; charset=utf-8'
				body:      'No such file in this app.'.bytes()
				headers:   {
					'Content-Security-Policy': locked_csp
				}
			}
		}
		return ProtocolResponse{
			status:    200
			reason:    'OK'
			mime_type: 'text/plain; charset=utf-8'
			body:      'ok:${req.path}'.bytes()
			headers:   {
				'Content-Security-Policy': locked_csp
			}
		}
	}, CustomSchemeOptions{
		allow_raw_uri: true
	})!

	ok_resp := reg.resolve_uri('dezapp://localhost/works/chapter1.html')!
	assert ok_resp.status == 200
	assert ok_resp.body.bytestr() == 'ok:works/chapter1.html'
	assert ok_resp.headers['Content-Security-Policy'] or { '' } == locked_csp

	for bad_uri in [
		'dezapp://localhost/works/..%2f..%2fapp_state.json',
		'dezapp://localhost/works/../../app_state.json',
		'dezapp://app/%2e%2e/secret',
		'dezapp://app/foo%00bar',
	] {
		resp := reg.resolve_uri(bad_uri)!
		assert resp.status == 404, 'expected 404 for "${bad_uri}", got ${resp.status}'
		assert resp.body.bytestr() == 'No such file in this app.'
		assert resp.headers['Content-Security-Policy'] or { '' } == locked_csp
	}
	assert seen_paths == ['works/chapter1.html', '', '', '', '']
	assert seen_uris == [
		'dezapp://localhost/works/chapter1.html',
		'dezapp://localhost/works/..%2f..%2fapp_state.json',
		'dezapp://localhost/works/../../app_state.json',
		'dezapp://app/%2e%2e/secret',
		'dezapp://app/foo%00bar',
	]

	// Re-registering without allow_raw_uri restores default fail-closed 400 behavior.
	reg.register_scheme_handler('dezapp', fn (req ProtocolRequest) !ProtocolResponse {
		return ProtocolResponse{
			status:    200
			reason:    'OK'
			mime_type: 'text/plain; charset=utf-8'
			body:      'ok:${req.path}'.bytes()
		}
	})!
	default_resp := reg.resolve_uri('dezapp://localhost/works/..%2f..%2fapp_state.json')!
	assert default_resp.status == 400
	assert default_resp.body.bytestr() == 'Invalid path'

	// Built-in vulpi:// still rejects traversal unconditionally.
	mut vulpi_err := false
	reg.resolve_uri('vulpi://app/works/..%2f..%2fapp_state.json') or { vulpi_err = true }
	assert vulpi_err
}

fn test_ipc_bin_oneshot_refcount_and_delete() ! {
	mut reg := new_protocol_registry()
	mut store := new_ipc_binary_store(64 * 1024)
	reg.attach_binary_store(&store)

	// Per-entry one-shot via mark_ipc_bin_oneshot.
	uri1 := store.put(ipc.BinaryPayload{
		id:        'one'
		mime_type: 'application/octet-stream'
		data:      [
			u8(1),
			2,
			3,
		]
	})!
	reg.mark_ipc_bin_oneshot('one')
	r1 := reg.resolve_request(ProtocolRequest{
		uri:     uri1
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert r1.status == 200
	assert r1.body == [u8(1), 2, 3]
	assert reg.resolve_request(ProtocolRequest{
		uri:     uri1
		headers: {
			'Origin': 'vulpi://app'
		}
	})!.status == 404
	assert store.total_bytes_used() == 0

	// Refcounted payload evicts after N fetches.
	uri2 := store.put(ipc.BinaryPayload{ id: 'ref2', data: [u8(9), 8] })!
	reg.set_ipc_bin_refcount('ref2', 2)
	assert reg.resolve_request(ProtocolRequest{
		uri:     uri2
		headers: {
			'Origin': 'vulpi://app'
		}
	})!.status == 200
	assert reg.resolve_request(ProtocolRequest{
		uri:     uri2
		headers: {
			'Origin': 'vulpi://app'
		}
	})!.status == 200
	assert reg.resolve_request(ProtocolRequest{
		uri:     uri2
		headers: {
			'Origin': 'vulpi://app'
		}
	})!.status == 404

	// Global consume-on-fetch + DELETE + query parameter ?oneshot=1.
	uri3 := store.put(ipc.BinaryPayload{ id: 'delme', data: [u8(7)] })!
	del_resp := reg.resolve_request(ProtocolRequest{
		uri:     uri3
		method:  'DELETE'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert del_resp.status == 204
	assert reg.resolve_request(ProtocolRequest{
		uri:     uri3
		headers: {
			'Origin': 'vulpi://app'
		}
	})!.status == 404

	reg.set_ipc_bin_consume_on_fetch(true)
	uri4 := store.put(ipc.BinaryPayload{ id: 'auto', data: [u8(5), 6] })!
	assert reg.resolve_request(ProtocolRequest{
		uri:     uri4
		headers: {
			'Origin': 'vulpi://app'
		}
	})!.status == 200
	assert reg.resolve_request(ProtocolRequest{
		uri:     uri4
		headers: {
			'Origin': 'vulpi://app'
		}
	})!.status == 404
}

fn test_per_webview_scheme_gate_isolation_and_compile_hold() ! {
	mut reg := new_protocol_registry()
	reg.register_scheme_handler('dezapp', fn (req ProtocolRequest) !ProtocolResponse {
		return ProtocolResponse{ status: 200, mime_type: 'text/plain', body: 'ok:${req.webview_id}'.bytes() }
	})!

	// View 1 compiles rules; view 2 has an independent manual gate (not ready).
	mut gate1 := reg.set_webview_scheme_gate(1, 'dezapp', true)
	gate1.set_compiling(2000)
	_ = reg.set_webview_scheme_gate(2, 'dezapp', true)
	global_gate := reg.set_scheme_gate('dezapp', true)

	// Marking view 1 ready must NOT open view 2 or global gate!
	spawn fn [mut reg] () {
		time.sleep(25 * time.millisecond)
		reg.mark_webview_scheme_ready(1, 'dezapp')
	}()

	v1 := reg.resolve_request(ProtocolRequest{ uri: 'dezapp://localhost/index.html', webview_id: 1 })!
	assert v1.status == 200
	assert v1.body.bytestr() == 'ok:1'

	v2 := reg.resolve_request(ProtocolRequest{ uri: 'dezapp://localhost/index.html', webview_id: 2 })!
	assert v2.status == 503
	assert !global_gate.is_ready()

	reg.clear_webview_scheme_gates(1)
	reg.mark_scheme_ready('dezapp')
	assert global_gate.is_ready()
}

fn test_http_range_rfc9110_and_mime_sniffing_and_cors_expose() ! {
	mut reg := new_protocol_registry()
	reg.register_asset('data.bin', '0123456789'.bytes(), 'application/octet-stream')!

	// Malformed, inverted, multi-range, and unsupported units return 200 full body.
	for ignored in ['bytes=abc', 'bytes=5-2', 'bytes=0-1,3-4', 'items=0-5'] {
		r := reg.resolve_request(ProtocolRequest{ uri: 'vulpi://app/data.bin', range: ignored })!
		assert r.status == 200, 'expected 200 for "${ignored}", got ${r.status}'
		assert r.body.bytestr() == '0123456789'
		assert r.headers['Access-Control-Expose-Headers'] == 'Content-Range, Accept-Ranges, Content-Length, Content-Type, X-Vulpi-Error-Code'
	}

	// Valid single range beyond EOF returns 416.
	oob := reg.resolve_request(ProtocolRequest{ uri: 'vulpi://app/data.bin', range: 'bytes=50-60' })!
	assert oob.status == 416
	assert oob.headers['Content-Range'] == 'bytes */10'

	// Magic-byte MIME sniffing fallback when path lacks known extension.
	assert sniff_mime_type([u8(0x89), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], 'blob') == 'image/png'
	assert sniff_mime_type([u8(0xFF), 0xD8, 0xFF, 0xE0], 'blob.bin') == 'image/jpeg'
	assert sniff_mime_type('%PDF-1.7'.bytes(), '') == 'application/pdf'
	assert sniff_mime_type('<svg xmlns="http://www.w3.org/2000/svg"/>'.bytes(), 'icon') == 'image/svg+xml'
	assert sniff_mime_type([u8(0x89), 0x50, 0x4E, 0x47], 'style.css') == 'text/css; charset=utf-8'
}

fn test_async_scheme_handler_and_request_headers_body_options() ! {
	mut reg := new_protocol_registry()
	reg.register_scheme_handler_async_with_options('api', fn (req ProtocolRequest, mut responder SchemeResponder) {
		spawn fn [req, mut responder] () {
			time.sleep(10 * time.millisecond)
			if req.method == 'OPTIONS' {
				responder.reply(ProtocolResponse{
					status:    200
					mime_type: 'text/plain; charset=utf-8'
					body:      'custom-options:${req.header('Access-Control-Request-Method')}'.bytes()
				})
				return
			}
			responder.reply(ProtocolResponse{
				status:    200
				mime_type: 'text/plain; charset=utf-8'
				body:      '${req.method}:${req.header('X-Custom')}:${req.body.bytestr()}'.bytes()
			})
		}()
	}, CustomSchemeOptions{
		pass_options_to_handler: true
	})!

	post_resp := reg.resolve_request(ProtocolRequest{
		uri:         'api://localhost/submit'
		method:      'POST'
		headers:     {
			'X-Custom': 'v42'
		}
		raw_headers: [['X-Custom', 'v42']]
		body:        'payload-body'.bytes()
	})!
	assert post_resp.status == 200
	assert post_resp.body.bytestr() == 'POST:v42:payload-body'
	assert post_resp.headers['Access-Control-Expose-Headers'] == 'Content-Range, Accept-Ranges, Content-Length, Content-Type, X-Vulpi-Error-Code'

	opt_resp := reg.resolve_request(ProtocolRequest{
		uri:     'api://localhost/submit'
		method:  'OPTIONS'
		headers: {
			'Access-Control-Request-Method': 'POST'
		}
	})!
	assert opt_resp.status == 200
	assert opt_resp.body.bytestr() == 'custom-options:POST'

	reg.set_csp_disabled(true)
	reg.register_text_asset('index.html', '<h1>No CSP</h1>', 'text/html')!
	no_csp := reg.resolve_uri('vulpi://app/index.html')!
	assert 'Content-Security-Policy' !in no_csp.headers
}

fn test_ipc_bin_one_shot_consumes_when_global_consume_disabled_and_invoke_dispatch() ! {
	mut reg := new_protocol_registry()
	reg.set_ipc_bin_consume_on_fetch(false)
	mut store := ipc.new_binary_store(0)
	reg.attach_binary_store(&store)

	one_shot_uri := store.put_one_shot(ipc.BinaryPayload{
		id:        'shot1'
		mime_type: 'application/octet-stream'
		data:      [u8(1), 2, 3, 4]
	})!
	head_resp := reg.resolve_request(ProtocolRequest{
		uri:     one_shot_uri
		method:  'HEAD'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert head_resp.status == 200
	first_get := reg.resolve_request(ProtocolRequest{
		uri:     one_shot_uri
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert first_get.status == 200
	assert first_get.body == [u8(1), 2, 3, 4]
	second_get := reg.resolve_request(ProtocolRequest{
		uri:     one_shot_uri
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert second_get.status == 404

	// Persistent entry stays readable when ipc_bin_consume_on_fetch is false.
	persist_uri := store.put(ipc.BinaryPayload{
		id:        'keep1'
		mime_type: 'application/octet-stream'
		data:      [u8(9), 8, 7]
	})!
	assert (reg.resolve_request(ProtocolRequest{
		uri:     persist_uri
		headers: {
			'Origin': 'vulpi://app'
		}
	})!).status == 200
	assert (reg.resolve_request(ProtocolRequest{
		uri:     persist_uri
		headers: {
			'Origin': 'vulpi://app'
		}
	})!).status == 200

	// Fail closed with 403 when no secure invoke handler is configured.
	unconfigured_resp := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/echo_bin'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    [u8(0x41), 0x42]
	})!
	assert unconfigured_resp.status == 403

	reg.register_ipc_bin_invoke_handler(fn (req ProtocolRequest) ProtocolResponse {
		if req.path == 'echo_json' {
			return ProtocolResponse{
				status:    501
				reason:    'Not Implemented'
				mime_type: 'text/plain; charset=utf-8'
				body:      'fallback to envelope IPC'.bytes()
			}
		}
		if req.path == 'echo_bin' {
			mut out := req.body.clone()
			out << req.header('X-Vulpi-Args').bytes()
			return ProtocolResponse{
				status:    200
				reason:    'OK'
				mime_type: 'application/octet-stream'
				body:      out
			}
		}
		return ProtocolResponse{
			status:    404
			reason:    'Not Found'
			mime_type: 'text/plain; charset=utf-8'
			body:      'unknown command'.bytes()
		}
	})

	// Fail closed with 403 when Origin is missing or null even with handler attached.
	no_origin_resp := reg.resolve_request(ProtocolRequest{
		uri:    'vulpi://ipc-bin/__invoke/echo_bin'
		method: 'POST'
		body:   [u8(0x41), 0x42]
	})!
	assert no_origin_resp.status == 403

	null_origin_resp := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/echo_bin'
		method:  'POST'
		headers: {
			'Origin': 'null'
		}
		body:    [u8(0x41), 0x42]
	})!
	assert null_origin_resp.status == 403

	// Preserve BOTH raw binary body AND X-Vulpi-Args + headers for binary handler.
	bin_resp := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/echo_bin'
		method:  'POST'
		headers: {
			'Origin':       'vulpi://app'
			'X-Vulpi-Args': '{"tag":7}'
		}
		body:    [u8(0x00), 0x41, 0xFF]
	})!
	assert bin_resp.status == 200
	assert bin_resp.mime_type == 'application/octet-stream'
	assert bin_resp.body == [u8(0x00), 0x41, 0xFF, `{`, `"`, `t`, `a`, `g`, `"`, `:`, `7`, `}`]
	assert bin_resp.headers['Access-Control-Allow-Origin'] == '*'

	// Non-binary command returns 501 so JS invokeBinary triggers fallbackInvoke().
	fallback_resp := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/echo_json'
		method:  'PUT'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert fallback_resp.status == 501

	// Explicit cors_origin rejects untrusted foreign Origin fail-closed with 403.
	reg.set_cors_origin('vulpi://app')
	evil_origin_resp := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/echo_bin'
		method:  'POST'
		headers: {
			'Origin': 'https://evil.example'
		}
		body:    [u8(1)]
	})!
	assert evil_origin_resp.status == 403

	unknown_resp := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/missing_cmd'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert unknown_resp.status == 404
	assert unknown_resp.headers['X-Vulpi-Error-Code'] == 'unknown_command'
}

fn test_protocol_finalize_content_type_length_range_handled_and_cors_preserve() ! {
	mut reg := new_protocol_registry()
	reg.register_scheme_handler('custom', fn (req ProtocolRequest) !ProtocolResponse {
		if req.path == 'script.js' {
			// WEB-5 & WEB-7: mime_type becomes Content-Type, body.len becomes Content-Length.
			return ProtocolResponse{
				status:    200
				reason:    'OK'
				mime_type: 'application/javascript; charset=utf-8'
				body:      'console.log(1);'.bytes()
			}
		}
		if req.path == 'already-ranged' {
			// WEB-6: range_handled skips re-slicing a 200 response.
			return ProtocolResponse{
				status:        200
				reason:        'OK'
				mime_type:     'text/plain'
				body:          'full-payload'.bytes()
				range_handled: true
				headers:       {
					'Access-Control-Expose-Headers': 'X-Custom-Expose'
				}
			}
		}
		return ProtocolResponse{ status: 404, body: 'nope'.bytes() }
	})!

	js_resp := reg.resolve_uri('custom://localhost/script.js')!
	assert js_resp.headers['Content-Type'] == 'application/javascript; charset=utf-8'
	assert js_resp.headers['Content-Length'] == '15'

	rh_resp := reg.resolve_request(ProtocolRequest{
		uri:    'custom://localhost/already-ranged'
		method: 'GET'
		range:  'bytes=0-3'
	})!
	assert rh_resp.status == 200
	assert rh_resp.body.bytestr() == 'full-payload'
	assert rh_resp.headers['Content-Length'] == '12'
	assert rh_resp.headers['Access-Control-Expose-Headers'] == 'X-Custom-Expose'
}

fn test_protocol_raw_fields_malformed_percent_and_window_name() ! {
	mut reg := new_protocol_registry()
	reg.register_webview_name(7, 'editor')
	reg.register_scheme_handler('appx', fn (req ProtocolRequest) !ProtocolResponse {
		return ProtocolResponse{
			status:        200
			mime_type:     'text/plain'
			body:          '${req.window_name}|${req.raw_host}|${req.raw_path}|${req.raw_range}'.bytes()
			range_handled: true
		}
	})!
	r := reg.resolve_request(ProtocolRequest{
		uri:        'appx://MixedHost/hello%20world'
		webview_id: 7
		headers:    {
			'Range': '  bytes=0-4\t'
		}
	})!
	assert r.status == 200
	assert r.body.bytestr() == 'editor|MixedHost|/hello%20world|  bytes=0-4\t'

	// WEB-11: Malformed percent escape fails cleanly with 400.
	bad := reg.resolve_uri('appx://host/bad%ZZpath')!
	assert bad.status == 400

	// WEB-3: 503 response includes locked CSP header.
	_ = reg.set_scheme_gate('appx', true)
	r503 := reg.resolve_uri('appx://host/ok')!
	assert r503.status == 503
	assert r503.headers['Content-Security-Policy'] == "default-src 'none'; frame-ancestors 'none'"
}

fn test_protocol_worker_pool_and_backpressure_503() ! {
	mut reg := new_protocol_registry()
	gate_ch := chan bool{cap: 1}
	reg.register_scheme_handler_pooled('pooled', fn [gate_ch] (req ProtocolRequest) !ProtocolResponse {
		if req.path == 'block' {
			_ := <-gate_ch
		}
		return ProtocolResponse{
			status:    200
			mime_type: 'text/plain'
			body:      'ok:${req.path}'.bytes()
		}
	}, SchemeWorkerPoolConfig{
		workers:   1
		queue_cap: 1
	})!
	defer { reg.unregister_scheme_handler('pooled') }

	// Fill the 1 worker and 1 queue slot, then verify the 3rd gets 503 backpressure.
	res1_ch := chan int{cap: 1}
	res2_ch := chan int{cap: 1}
	res3_ch := chan int{cap: 1}
	mut resp1 := new_scheme_responder(fn [res1_ch] (r ProtocolResponse) {
		res1_ch <- r.status
	}, fn [res1_ch] (_ string) {
		res1_ch <- 500
	})
	mut resp2 := new_scheme_responder(fn [res2_ch] (r ProtocolResponse) {
		res2_ch <- r.status
	}, fn [res2_ch] (_ string) {
		res2_ch <- 500
	})
	mut resp3 := new_scheme_responder(fn [res3_ch] (r ProtocolResponse) {
		res3_ch <- r.status
	}, fn [res3_ch] (_ string) {
		res3_ch <- 500
	})
	reg.resolve_request_async(ProtocolRequest{ uri: 'pooled://localhost/block' }, mut resp1)
	time.sleep(15 * time.millisecond)
	reg.resolve_request_async(ProtocolRequest{ uri: 'pooled://localhost/second' }, mut resp2)
	reg.resolve_request_async(ProtocolRequest{ uri: 'pooled://localhost/overflow' }, mut resp3)

	r3 := <-res3_ch
	assert r3 == 503
	gate_ch <- true
	r1 := <-res1_ch
	assert r1 == 200
	r2 := <-res2_ch
	assert r2 == 200
}

fn test_protocol_ipc_bin_origin_and_app_child_frame_guards_and_mime_first() ! {
	mut reg := new_protocol_registry()
	mut store := ipc.new_binary_store(4096)
	reg.attach_binary_store(&store)
	reg.register_text_asset('index.html', '<h1>Hi</h1>', 'text/html')!

	// SEC-10: Child frames and opaque origin denied for vulpi://app/.
	child_app := reg.resolve_request(ProtocolRequest{
		uri:        'vulpi://app/index.html'
		frame_kind: .child
	})!
	assert child_app.status == 403
	iframe_app := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://app/index.html'
		headers: {
			'Sec-Fetch-Dest': 'iframe'
		}
	})!
	assert iframe_app.status == 403

	// SEC-9: Strict ipc-bin Origin/token check blocks missing/evil origins on GET and DELETE.
	reg.set_cors_origin('vulpi://app')
	reg.set_require_ipc_bin_origin(true)
	reg.set_ipc_bin_frame_token('bin-tok-99')
	reg.set_dev_origins(['http://localhost:1420'])
	_, uri := store.put_random('application/octet-stream', 'secret'.bytes(), {}, 1, false)!

	assert (reg.resolve_request(ProtocolRequest{ uri: uri, method: 'GET' })!).status == 403
	assert (reg.resolve_request(ProtocolRequest{
		uri:     uri
		method:  'GET'
		headers: {
			'Origin':              'https://evil.example'
			'X-Vulpi-Frame-Token': 'bin-tok-99'
		}
	})!).status == 403
	assert (reg.resolve_request(ProtocolRequest{
		uri:     uri
		method:  'DELETE'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!).status == 403

	ok_get := reg.resolve_request(ProtocolRequest{
		uri:     uri
		method:  'GET'
		headers: {
			'Origin':              'http://localhost:1420'
			'X-Vulpi-Frame-Token': 'bin-tok-99'
		}
	})!
	$if prod || vulpi_release ? {
		assert ok_get.status == 403
	} $else {
		assert ok_get.status == 200
		assert ok_get.headers['Access-Control-Allow-Origin'] == 'http://localhost:1420'
	}

	// WEB-13: Magic bytes take precedence for images/audio/video; .aac and .jfif updated.
	png_hdr := [u8(0x89), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
	assert sniff_mime_type(png_hdr, 'photo.jpg') == 'image/png'
	assert mime_type_for_path('track.aac') == 'audio/aac'
	assert mime_type_for_path('photo.jfif') == 'image/jpeg'

	// IPC-10 / V-2: >= 2 GiB slice length returns bounded read error cleanly.
	read_protocol_file_slice(@FILE, 0, u64(max_i32) + 10) or {
		assert err.msg().contains('bounded read limit')
		return
	}
	assert false, 'expected >= 2 GiB slice to fail cleanly'
}

fn test_protocol_gate_wait_state_concurrent_completion_and_timeout() ! {
	mut reg := new_protocol_registry()
	reg.register_scheme_handler('race', fn (_ ProtocolRequest) !ProtocolResponse {
		return ProtocolResponse{ status: 200, body: 'ok'.bytes() }
	})!
	mut gate := reg.set_scheme_gate('race', true)
	gate.set_compiling(30)
	res_ch := chan int{cap: 1}
	mut responder := new_scheme_responder(fn [res_ch] (r ProtocolResponse) {
		res_ch <- r.status
	}, fn [res_ch] (_ string) {
		res_ch <- 500
	})
	reg.resolve_request_async(ProtocolRequest{ uri: 'race://localhost/item' }, mut responder)
	time.sleep(80 * time.millisecond)
	r_race := <-res_ch
	assert r_race == 503
	gate.set_ready()
}

fn test_ipc_bin_default_origin_tightening_child_frames_and_async_invoke() ! {
	mut reg := new_protocol_registry()
	mut store := ipc.new_binary_store(4096)
	reg.attach_binary_store(&store)
	_, uri := store.put_random('application/octet-stream', 'secret'.bytes(), {}, 1, false)!

	// require_ipc_bin_origin defaults to true and cors_origin == '*' rejects foreign Origin.
	assert (reg.resolve_uri(uri)!).status == 403
	assert (reg.resolve_request(ProtocolRequest{
		uri:     uri
		headers: {
			'Origin': 'https://evil.example'
		}
	})!).status == 403
	assert (reg.resolve_request(ProtocolRequest{
		uri:     uri
		headers: {
			'Origin': 'vulpi://app'
		}
	})!).status == 200

	// Register async ipc-bin invoke handler and verify async + child-frame blocking.
	mut invoked := false
	mut invoked_ptr := &invoked
	reg.register_ipc_bin_invoke_async_handler(fn [mut invoked_ptr] (req ProtocolRequest, mut responder SchemeResponder) {
		spawn fn [req, mut responder, mut invoked_ptr] () {
			unsafe {
				*invoked_ptr = true
			}
			if req.path == 'missing' {
				responder.reply(ProtocolResponse{
					status:    404
					reason:    'Not Found'
					mime_type: 'text/plain; charset=utf-8'
					body:      'missing'.bytes()
				})
				return
			}
			responder.reply(ProtocolResponse{
				status:    200
				reason:    'OK'
				mime_type: 'application/octet-stream'
				body:      req.body
			})
		}()
	})

	for dest in ['iframe', 'frame', 'embed', 'object'] {
		blocked := reg.resolve_request(ProtocolRequest{
			uri:     'vulpi://ipc-bin/__invoke/echo'
			method:  'POST'
			headers: {
				'Origin':         'vulpi://app'
				'Sec-Fetch-Dest': dest
			}
			body:    [u8(1), 2]
		})!
		assert blocked.status == 403
		assert blocked.headers['X-Vulpi-Error-Code'] == 'ipc_bin_forbidden_child_frame'

		async_ch := chan ProtocolResponse{cap: 1}
		mut r_block := new_scheme_responder(fn [async_ch] (r ProtocolResponse) {
			async_ch <- r
		}, fn [async_ch] (err_msg string) {
			async_ch <- ProtocolResponse{ status: 500, body: err_msg.bytes() }
		})
		reg.resolve_request_async(ProtocolRequest{
			uri:     'vulpi://ipc-bin/__invoke/echo'
			method:  'POST'
			headers: {
				'Origin':         'vulpi://app'
				'Sec-Fetch-Dest': dest
			}
			body:    [u8(1), 2]
		}, mut r_block)
		ab := <-async_ch
		assert ab.status == 403
		assert ab.headers['X-Vulpi-Error-Code'] == 'ipc_bin_forbidden_child_frame'
	}
	assert !invoked

	// Foreign origin fails closed on async __invoke even with default cors_origin == '*'.
	foreign_ch := chan ProtocolResponse{cap: 1}
	mut r_foreign := new_scheme_responder(fn [foreign_ch] (r ProtocolResponse) {
		foreign_ch <- r
	}, fn [foreign_ch] (err_msg string) {
		foreign_ch <- ProtocolResponse{ status: 500, body: err_msg.bytes() }
	})
	reg.resolve_request_async(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/echo'
		method:  'POST'
		headers: {
			'Origin': 'https://evil.example'
		}
		body:    [u8(5), 6]
	}, mut r_foreign)
	foreign_resp := <-foreign_ch
	assert foreign_resp.status == 403

	// Trusted Origin succeeds via async SchemeResponder dispatch.
	ok_ch := chan ProtocolResponse{cap: 1}
	mut r_ok := new_scheme_responder(fn [ok_ch] (r ProtocolResponse) {
		ok_ch <- r
	}, fn [ok_ch] (err_msg string) {
		ok_ch <- ProtocolResponse{ status: 500, body: err_msg.bytes() }
	})
	reg.resolve_request_async(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/echo'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    [u8(0xAA), 0xBB]
	}, mut r_ok)
	ok_resp := <-ok_ch
	assert ok_resp.status == 200
	assert ok_resp.body == [u8(0xAA), 0xBB]
	assert invoked

	// 404 gets X-Vulpi-Error-Code: unknown_command.
	miss_ch := chan ProtocolResponse{cap: 1}
	mut r_miss := new_scheme_responder(fn [miss_ch] (r ProtocolResponse) {
		miss_ch <- r
	}, fn [miss_ch] (err_msg string) {
		miss_ch <- ProtocolResponse{ status: 500, body: err_msg.bytes() }
	})
	reg.resolve_request_async(ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/missing'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
	}, mut r_miss)
	miss_resp := <-miss_ch
	assert miss_resp.status == 404
	assert miss_resp.headers['X-Vulpi-Error-Code'] == 'unknown_command'
}
