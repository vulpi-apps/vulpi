module webview

import json2
import time
import vulpi.capabilities
import vulpi.ipc

// bridge_echo_handler returns the payload prefixed with `echo:`.
fn bridge_echo_handler(msg ipc.Message) !string {
	return 'echo:${msg.payload}'
}

// bridge_fail_handler always returns an error.
fn bridge_fail_handler(_msg ipc.Message) !string {
	return error('handler failed')
}

// granted_router returns a router and a set granting echo on main.
fn granted_router() (ipc.Router, capabilities.PermissionSet) {
	mut router := ipc.new_router()
	router.register('echo', bridge_echo_handler)
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: 'echo'
	})
	return router, perms
}

fn test_bridge_message_fields_outlive_native_input() ! {
	mut bytes := '{"id":"req-1","command":"echo","payload":"hello 🌍"}'.bytes()
	raw := unsafe { (&char(bytes.data)).vstring_literal_with_len(bytes.len) }
	msg := parse_bridge_message(raw)!
	for i in 0 .. bytes.len {
		bytes[i] = 0
	}
	assert msg.id == 'req-1'
	assert msg.command == 'echo'
	assert msg.payload == 'hello 🌍'
}

fn test_darwin_bridge_uses_explicit_message_length() {
	$if darwin {
		router, perms := granted_router()
		ctx := &BridgeContext{
			view:    unsafe { voidptr(1) }
			router:  &router
			perms:   perms
			window:  'main'
			origin:  'vulpi://app'
			enabled: true
		}
		raw := '{"id":"1","command":"echo","payload":"hi"}'
		reply := on_darwin_script_message(voidptr(ctx), &char(raw.str), u64(raw.len - 1), c'vulpi://app', 1)
		assert reply == unsafe { nil }
	}
}

fn test_plain_bridge_message_owns_fields() ! {
	mut bytes := '{"id":"req-1","command":"bench.ping","payload":"hello !~"}'.bytes()
	raw := unsafe { (&char(bytes.data)).vstring_literal_with_len(bytes.len) }
	msg := plain_bridge_message(raw) or { return error('expected compact message') }
	assert parse_bridge_message_with_limit(raw, raw.len)! == msg
	for i in 0 .. bytes.len {
		bytes[i] = 0
	}
	assert msg.id == 'req-1'
	assert msg.command == 'bench.ping'
	assert msg.payload == 'hello !~'
}

fn test_plain_bridge_message_requires_exact_layout() {
	raw := '{"id":"1","command":"echo","payload":""}'
	msg := plain_bridge_message(raw) or { panic('expected compact message') }
	assert msg.payload == ''
	for i in 0 .. raw.len {
		assert plain_bridge_message(raw[..i]) == none
	}
	for other in [raw + ' ', raw.replace('}', ',"extra":1}'), raw.replace('command', 'cmd'),
		raw.replace('echo', 'e\ncho'), raw.replace('echo', r'e\"cho'),
		raw.replace('1', 'x'.repeat(256))] {
		assert plain_bridge_message(other) == none
	}
}

fn test_plain_bridge_message_accepts_utf8_in_each_field() {
	raw := '{"id":"№1","command":"écho","payload":"你好 🌍"}'
	msg := plain_bridge_message(raw) or { panic('expected compact UTF-8 message') }
	assert msg.id == '№1'
	assert msg.command == 'écho'
	assert msg.payload == '你好 🌍'
}

fn test_plain_bridge_message_defers_invalid_utf8_to_decoder() {
	raw := '{"id":"1","command":"echo","payload":"hello"}'
	for field in ['1', 'echo', 'hello'] {
		assert plain_bridge_message(raw.replace(field, '\xf0\x9f')) == none
	}
}

fn test_parse_bridge_message_decodes_escaped_fields() ! {
	msg := parse_bridge_message(r'{"id":"a\\b","command":"e\u0063ho","payload":"\"hi\""}')!
	assert msg.id == r'a\b'
	assert msg.command == 'echo'
	assert msg.payload == '"hi"'
}

fn test_compact_bridge_message_respects_limit() {
	raw := '{"id":"1","command":"echo","payload":""}'
	parse_bridge_message_with_limit(raw, raw.len - 1) or {
		assert err.msg().contains('exceeds max_payload_bytes')
		return
	}
	assert false, 'expected size limit error'
}

// test_parse_bridge_message_accepts_wire_format covers the happy path.
fn test_parse_bridge_message_accepts_wire_format() {
	msg := parse_bridge_message('{"id":"req-1","command":"echo","payload":"hi"}')!
	assert msg.id == 'req-1'
	assert msg.command == 'echo'
	assert msg.payload == 'hi'
}

// test_parse_bridge_message_rejects_bad_input covers fail-closed parsing.
fn test_parse_bridge_message_rejects_bad_input() {
	parse_bridge_message('') or {
		assert err.msg().contains('empty')
		parse_bridge_message('not json') or {
			assert err.msg().contains('not valid JSON')
			parse_bridge_message('{"id":"","command":"echo","payload":""}') or {
				assert err.msg().contains('empty id')
				parse_bridge_message('{"id":"1","command":"","payload":""}') or {
					assert err.msg().contains('empty command')
					return
				}
				assert false, 'expected empty command error'
				return
			}
			assert false, 'expected empty id error'
			return
		}
		assert false, 'expected JSON error'
		return
	}
	assert false, 'expected empty message error'
}

// test_handle_bridge_message_dispatches_when_granted covers allow.
fn test_handle_bridge_message_dispatches_when_granted() {
	router, perms := granted_router()
	outcome := handle_bridge_message('{"id":"1","command":"echo","payload":"hello"}',
		router, perms, 'main', '')
	assert outcome.ok
	assert outcome.id == '1'
	assert outcome.result == 'echo:hello'
	assert outcome.error_msg == ''
}

// test_handle_bridge_message_denies_without_capability covers the gate:
// a registered handler must not run when the capability check fails.
fn test_handle_bridge_message_denies_without_capability() {
	router, _ := granted_router()
	empty_perms := capabilities.new_permission_set()
	outcome := handle_bridge_message('{"id":"2","command":"echo","payload":"hello"}',
		router, empty_perms, 'main', '')
	assert !outcome.ok
	assert outcome.id == '2'
	assert outcome.result == ''
	assert outcome.error_msg.contains('capability denied')
	// A wrong window is denied too.
	_, perms := granted_router()
	other := handle_bridge_message('{"id":"3","command":"echo","payload":"hello"}',
		router, perms, 'other', '')
	assert !other.ok
	assert other.error_msg.contains('capability denied')
}

// test_handle_bridge_message_unknown_and_handler_error covers dispatch errors.
fn test_handle_bridge_message_unknown_and_handler_error() {
	mut router := ipc.new_router()
	router.register('fail', bridge_fail_handler)
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  '*'
		command: '*'
	})
	unknown := handle_bridge_message('{"id":"4","command":"nope","payload":""}',
		router, perms, 'main', '')
	assert !unknown.ok
	assert unknown.error_msg.contains('unknown command')
	failed := handle_bridge_message('{"id":"5","command":"fail","payload":""}',
		router, perms, 'main', '')
	assert !failed.ok
	assert failed.error_msg.contains('handler failed')
}

// test_handle_bridge_message_malformed_has_no_id covers unparseable input.
fn test_handle_bridge_message_malformed_has_no_id() {
	router, perms := granted_router()
	outcome := handle_bridge_message('{broken', router, perms, 'main', '')
	assert !outcome.ok
	assert outcome.id == ''
	assert bridge_response_script(outcome) == ''
}

fn test_js_string_literal_matches_encoder_for_every_ascii_byte() {
	for b in 0 .. 128 {
		value := 'before' + [u8(b)].bytestr() + '/after'
		assert js_string_literal(value) == escape_js_json_literal(json2.encode(value))
	}
}

fn test_js_string_literal_matches_encoder_at_scan_boundary() {
	for value in ['', 'x'.repeat(32), 'x'.repeat(33), 'x'.repeat(31) + '"', 'x'.repeat(32) + '\\',
		'α</script>\u2028\u2029'] {
		assert js_string_literal(value) == escape_js_json_literal(json2.encode(value))
	}
}

// test_bridge_response_script_escapes_values covers JS string safety.
fn test_bridge_response_script_escapes_values() {
	script := bridge_resolve_script('a"b', 'line1\nline2\\end')
	assert script.contains('window.__vulpi__._resolve(')
	assert script.contains('a\\"b')
	assert script.contains('line1\\nline2')
	reject := bridge_reject_script('1', 'bad "news"')
	assert reject.contains('window.__vulpi__._reject(')
	assert reject.contains('bad \\"news\\"')
	ok_script := bridge_response_script(BridgeOutcome{
		id:     '9'
		ok:     true
		result: 'done'
	})
	assert ok_script.contains('_resolve("9", "done")')
}

// test_bridge_script_exposes_resolve_hooks checks the JS response hooks.
fn test_bridge_script_exposes_resolve_hooks() {
	script := bridge_script()
	assert script.contains('function _resolve(id, result)')
	assert script.contains('function _reject(id, message)')
	assert script.contains('_resolve: _resolve')
	assert script.contains('return promise;')
}

// test_bridge_emit_script_matches_menu_action_convention checks structured JSON
// delivery without double-encoding and safe fallback for plain strings.
fn test_bridge_emit_script_matches_menu_action_convention() {
	script := bridge_emit_script('menu:action', '{"id":"save"}')
	assert script == 'window.__vulpi__ && window.__vulpi__.emit("menu:action", {"id":"save"});'
	plain := bridge_emit_script('menu:action', 'save')
	assert plain == 'window.__vulpi__ && window.__vulpi__.emit("menu:action", "save");'
}

// test_bridge_emit_script_channel_frame_shape verifies exact emitted JS payload
// shape for ChannelFrame objects without re-encoding key order and rejects
// trailing JS injection tokens (#218).
fn test_bridge_emit_script_channel_frame_shape() {
	frame_json := '{"channel_id":"stream-1","event":"channel:stream-1:data","kind":"data","seq":1,"payload":{"kind":"chunk","data_b64":"aGk="}}'
	script := bridge_emit_script('channel:stream-1:data', frame_json)
	assert script == 'window.__vulpi__ && window.__vulpi__.emit("channel:stream-1:data", {"channel_id":"stream-1","event":"channel:stream-1:data","kind":"data","seq":1,"payload":{"kind":"chunk","data_b64":"aGk="}});'

	// Trailing JS code must not decode as raw JSON; it falls back to a safe string literal.
	injected := bridge_emit_script('channel:stream-1:data', '{"a":1};alert(1)')
	assert injected == 'window.__vulpi__ && window.__vulpi__.emit("channel:stream-1:data", "{\\"a\\":1};alert(1)");'
}

// test_bridge_rejects_oversized_payload_before_json_decode checks max_payload_bytes.
fn test_bridge_rejects_oversized_payload_before_json_decode() {
	router, perms := granted_router()
	oversized := '{"id":"1","command":"echo","payload":"' + 'a'.repeat(128) + '"}'
	outcome := handle_bridge_message_with_limits(oversized, router, perms, 'main',
		'', 64)
	assert !outcome.ok
	assert outcome.id == ''
	assert outcome.error_msg.contains('exceeds max_payload_bytes')
}

// test_handle_bridge_context_message_enforces_per_message_origin verifies origin check.
fn test_handle_bridge_context_message_enforces_per_message_origin() {
	mut router, mut perms := granted_router()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: 'echo'
		scopes:  ['vulpi://app']
	})
	ctx := &BridgeContext{
		view:                   unsafe { voidptr(1) }
		router:                 &router
		perms:                  perms
		window:                 'main'
		origin:                 'vulpi://app'
		enabled:                true
		max_payload_bytes:      4096
		allow_subframe_origins: ['https://trusted-iframe.example']
	}
	ok_script := handle_bridge_context_message(ctx, '{"id":"10","command":"echo","payload":"hi"}',
		'vulpi://app')
	assert ok_script.contains('_resolve("10", "echo:hi")')

	denied_script := handle_bridge_context_message(ctx, '{"id":"11","command":"echo","payload":"hi"}',
		'https://evil.example')
	assert denied_script.contains('_reject("11"')
	assert denied_script.contains('origin')

	subframe_script := handle_bridge_context_message(ctx, '{"id":"12","command":"echo","payload":"hi"}',
		'https://trusted-iframe.example')
	assert subframe_script.contains('_reject("12"') // perms scope only grants vulpi://app unless also scoped
}

fn test_linux_envelope_results_outlive_native_buffers() {
	for encoded in ['ping', r'{\"id\":\"1\"}'] {
		mut envelope := ('{"__vulpi_t":"token","__vulpi_top":true,"__vulpi_o":"vulpi://app","__vulpi_m":"' + encoded + '"}').bytes()
		mut uri := 'vulpi://app/index.html'.bytes()
		envelope << u8(0)
		uri << u8(0)
		raw := unsafe { (&u8(envelope.data)).vstring_literal() }
		top_uri := unsafe { (&u8(uri.data)).vstring_literal() }
		msg, origin := unwrap_linux_bridge_message(raw, 'token', top_uri, [])!
		for i in 0 .. envelope.len { envelope[i] = 0 }
		for i in 0 .. uri.len { uri[i] = 0 }
		assert msg == if encoded == 'ping' { 'ping' } else { '{"id":"1"}' }
		assert origin == 'vulpi://app'
	}
}

// test_linux_per_frame_token_sealing verifies child frames cannot spoof parent origin
// and that the Linux prelude roots the patched WebKit message-handler wrapper chain
// on `window` so JSC GC cannot collect it and restore an unpatched native wrapper (#44).
fn test_linux_per_frame_token_sealing() {
	token := 'tok-secret-123'
	wrapped_js := wrap_linux_bridge_script(bridge_script(), token)
	assert wrapped_js.contains('__vulpi_t')
	assert wrapped_js.contains('window === window.top')
	assert wrapped_js.contains('__vulpi_handler_root__')
	assert wrapped_js.contains('Object.freeze([window.webkit, __handlers, __orig])')
	assert wrapped_js.contains('enumerable: false')

	// Legitimate top frame envelope -> resolves top-frame native URI.
	inner, origin := unwrap_linux_bridge_message('{"__vulpi_t":"tok-secret-123","__vulpi_top":true,"__vulpi_u":"https://spoof.example/","__vulpi_o":"vulpi://app","__vulpi_m":"{\\"id\\":\\"1\\",\\"command\\":\\"echo\\",\\"payload\\":\\"ok\\"}"}',
		token, 'vulpi://app/index.html', [])!
	assert inner.contains('"command":"echo"')
	assert origin == 'vulpi://app'

	// Forged raw message from child iframe without token -> rejected!
	mut missing_tok := false
	unwrap_linux_bridge_message('{"id":"2","command":"echo","payload":"evil"}', token,
		'vulpi://app/index.html', []) or { missing_tok = true }
	assert missing_tok

	// Unauthorized child frame even with token when allow_subframe_origins is empty -> rejected!
	mut denied_sub := false
	unwrap_linux_bridge_message('{"__vulpi_t":"tok-secret-123","__vulpi_top":false,"__vulpi_u":"https://child.example/","__vulpi_o":"https://child.example","__vulpi_m":"{}"}',
		token, 'vulpi://app/index.html', []) or { denied_sub = true }
	assert denied_sub

	// Opted-in subframe -> preserves child's own origin (never masks as parent vulpi://app).
	_, sub_origin := unwrap_linux_bridge_message('{"__vulpi_t":"tok-secret-123","__vulpi_top":false,"__vulpi_u":"https://child.example/frame.html","__vulpi_o":"https://child.example","__vulpi_m":"{\\"id\\":\\"3\\",\\"command\\":\\"echo\\",\\"payload\\":\\"ok\\"}"}',
		token, 'vulpi://app/index.html', ['https://child.example'])!
	assert sub_origin == 'https://child.example'

	// H-1: Neither Linux nor Windows bridge wrappers may pass an object literal
	// containing `__tok` to `__json(...)` (prevents Object.prototype.toJSON hijacking).
	assert !wrapped_js.contains('__json({ __vulpi_t')
	assert wrapped_js.contains('__json(__str(__tok))')
	win_wrapped_js := wrap_windows_bridge_script(bridge_script(), token, false)
	assert !win_wrapped_js.contains('__json({ __vulpi_t')
	assert win_wrapped_js.contains('__json(__str(__tok))')

	// H-2: Linux wrapper refuses opaque-origin sandboxed frames and unwrapper rejects them.
	assert wrapped_js.contains('__jsOrigin === "null"')
	mut opaque_top_denied := false
	unwrap_linux_bridge_message('{"__vulpi_t":"tok-secret-123","__vulpi_top":true,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"null","__vulpi_m":"{}"}',
		token, 'vulpi://app/index.html', []) or { opaque_top_denied = true }
	assert opaque_top_denied

	mut opaque_sub_denied := false
	unwrap_linux_bridge_message('{"__vulpi_t":"tok-secret-123","__vulpi_top":false,"__vulpi_u":"https://child.example/frame.html","__vulpi_o":"null","__vulpi_m":"{}"}',
		token, 'vulpi://app/index.html', ['https://child.example']) or { opaque_sub_denied = true }
	assert opaque_sub_denied
}

fn test_escape_js_json_literal_handles_each_escape_independently() {
	assert escape_js_json_literal('{"text":"hello α"}') == '{"text":"hello α"}'
	assert escape_js_json_literal('"</p>"') == '"<\\/p>"'
	assert escape_js_json_literal('"a\u2028b"') == '"a\\u2028b"'
	assert escape_js_json_literal('"a\u2029b"') == '"a\\u2029b"'
}

// test_bridge_script_escapes_script_breakout_and_line_separators covers Challenger Probe 3D.
fn test_bridge_script_escapes_script_breakout_and_line_separators() {
	ev_script := bridge_emit_script('ev</script>', '</script>; alert(1)\u2028\u2029')
	assert !ev_script.contains('</script>')
	assert ev_script.contains('"ev<\\/script>"')
	assert ev_script.contains('<\\/script>; alert(1)\\u2028\\u2029')
	assert !ev_script.contains('\u2028')
	assert !ev_script.contains('\u2029')

	res_script := bridge_resolve_script('id</script>\u2028', 'ok</script>\u2029')
	assert !res_script.contains('</script>')
	assert res_script.contains('id<\\/script>\\u2028')
	assert res_script.contains('ok<\\/script>\\u2029')
	assert !res_script.contains('\u2028')
	assert !res_script.contains('\u2029')

	rej_script := bridge_reject_script('id</script>\u2029', '</script>; alert(1)\u2028')
	assert !rej_script.contains('</script>')
	assert rej_script.contains('id<\\/script>\\u2029')
	assert rej_script.contains('<\\/script>; alert(1)\\u2028')
	assert !rej_script.contains('\u2028')
	assert !rej_script.contains('\u2029')
}

fn test_windows_bridge_serializes_frame_metadata_once_per_document() {
	wrapped := wrap_windows_bridge_script('', 'win-token', false)
	prelude := wrapped.all_before('function __sealedPost(payload)')
	post := wrapped.all_after('function __sealedPost(payload)').all_before('return __boundPost')
	assert prelude.contains('var __prefix =')
	for field in ['__tok', '__frameUrl', '__jsOrigin'] {
		assert prelude.contains('__json(__str(${field}))')
		assert !post.contains(field)
	}
	assert post.contains('__prefix + __json(__str(payload))')
}

fn test_windows_envelope_results_outlive_shim_buffers() {
	for is_top in [true, false] {
		expected_origin := if is_top { 'vulpi://app' } else { 'https://child.example' }
		payload := if is_top { r'{\"id\":\"1\"}' } else { 'ping' }
		mut envelope := ('{"__vulpi_t":"token","__vulpi_top":${is_top},"__vulpi_o":"${expected_origin}","__vulpi_m":"${payload}"}').bytes()
		mut source := '${expected_origin}/frame.html'.bytes()
		mut top := 'vulpi://app/index.html'.bytes()
		envelope << u8(0)
		source << u8(0)
		top << u8(0)
		raw := unsafe { (&u8(envelope.data)).vstring_literal() }
		source_url := unsafe { (&u8(source.data)).vstring_literal() }
		top_url := unsafe { (&u8(top.data)).vstring_literal() }
		msg, origin := unwrap_windows_bridge_message(raw, 'token', source_url, top_url,
			['https://child.example'])!
		unsafe {
			envelope.reset()
			source.reset()
			top.reset()
		}
		assert msg == if is_top { '{"id":"1"}' } else { 'ping' }
		assert origin == expected_origin
	}
}

// test_windows_bridge_origin_and_opaque_subframe_isolation verifies WebView2
// rejects sandboxed opaque-origin subframes (`<iframe sandbox="allow-scripts" src="vulpi://app/...">`)
// and unsealed direct `window.chrome.webview.postMessage(...)` calls.
fn test_windows_bridge_origin_and_opaque_subframe_isolation() {
	token := 'win-tok-secret-456'
	wrapped := wrap_windows_bridge_script(bridge_script(), token, false)
	assert wrapped.contains('__vulpi_t')
	assert wrapped.contains('window === window.top')
	assert wrapped.contains('window.origin')

	// 1. Legitimate top-frame vulpi://app message succeeds.
	inner, origin := unwrap_windows_bridge_message('{"__vulpi_t":"win-tok-secret-456","__vulpi_top":true,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"vulpi://app","__vulpi_m":"{\\"id\\":\\"1\\",\\"command\\":\\"echo\\",\\"payload\\":\\"ok\\"}"}',
		token, 'vulpi://app/index.html', 'vulpi://app/index.html', [])!
	assert inner.contains('"command":"echo"')
	assert origin == 'vulpi://app'

	// 2. Legitimate top-frame file:// page (opaque JS origin "null" on file://) succeeds.
	_, file_origin := unwrap_windows_bridge_message('{"__vulpi_t":"win-tok-secret-456","__vulpi_top":true,"__vulpi_u":"file:///tmp/page.html","__vulpi_o":"null","__vulpi_m":"{\\"id\\":\\"2\\",\\"command\\":\\"echo\\",\\"payload\\":\\"ok\\"}"}',
		token, 'file:///tmp/page.html', 'file:///tmp/page.html', [])!
	assert file_origin == 'file://'

	// 3. Direct unsealed window.chrome.webview.postMessage(...) from sandboxed same-URL iframe fails closed!
	mut unsealed_denied := false
	unwrap_windows_bridge_message('{"id":"3","command":"os.info","payload":""}', token,
		'vulpi://app/index.html', 'vulpi://app/index.html', []) or { unsealed_denied = true }
	assert unsealed_denied

	// 4. Forged token fails closed.
	mut forged_denied := false
	unwrap_windows_bridge_message('{"__vulpi_t":"forged","__vulpi_top":true,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"vulpi://app","__vulpi_m":"{}"}',
		token, 'vulpi://app/index.html', 'vulpi://app/index.html', []) or { forged_denied = true }
	assert forged_denied

	// 5. Sandboxed iframe (`window.origin === "null"`) with same URL fails closed even when allow_subframe_origins is set!
	mut opaque_sub_denied := false
	unwrap_windows_bridge_message('{"__vulpi_t":"win-tok-secret-456","__vulpi_top":false,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"null","__vulpi_m":"{}"}',
		token, 'vulpi://app/index.html', 'vulpi://app/index.html', ['vulpi://app']) or {
		opaque_sub_denied = true
	}
	assert opaque_sub_denied

	// 6. Non-sandboxed subframe when allow_subframe_origins is empty fails closed.
	mut dis_sub_denied := false
	unwrap_windows_bridge_message('{"__vulpi_t":"win-tok-secret-456","__vulpi_top":false,"__vulpi_u":"vulpi://app/frame.html","__vulpi_o":"vulpi://app","__vulpi_m":"{}"}',
		token, 'vulpi://app/frame.html', 'vulpi://app/index.html', []) or { dis_sub_denied = true }
	assert dis_sub_denied

	// 7. Opted-in non-opaque subframe succeeds with its own origin.
	_, sub_origin := unwrap_windows_bridge_message('{"__vulpi_t":"win-tok-secret-456","__vulpi_top":false,"__vulpi_u":"https://widget.example/frame.html","__vulpi_o":"https://widget.example","__vulpi_m":"{\\"id\\":\\"4\\",\\"command\\":\\"echo\\",\\"payload\\":\\"ok\\"}"}',
		token, 'https://widget.example/frame.html', 'vulpi://app/index.html', [
			'https://widget.example',
		])!
	assert sub_origin == 'https://widget.example'
}

$if darwin {
	fn C.CFRunLoopRunInMode(mode voidptr, seconds f64, return_after_source bool) int
	fn C.CFStringGetLength(value voidptr) i64
	fn C.CFStringGetCharacterAtIndex(value voidptr, index i64) u16
}

fn test_darwin_reply_preserves_status_and_payload() {
	$if darwin {
		for ok in [true, false] {
			for payload in ['', '+-α\0b', 'x'.repeat(255), 'x'.repeat(256), 'α\0'.repeat(100)] {
				reply := C.vulpi_darwin_reply_string(ok, payload.str, u64(payload.len))
				expected := if ok { '+' + payload } else { '-' + payload }
				assert_darwin_reply(reply, expected)
			}
		}
	}
}

fn test_darwin_invalid_utf8_reply_rejects_on_both_buffer_paths() {
	$if darwin {
		for size in [0, 256] {
			payload := 'a'.repeat(size) + [u8(0xff)].bytestr()
			reply := C.vulpi_darwin_reply_string(true, payload.str, u64(payload.len))
			assert_darwin_reply(reply, '-vulpi: invalid UTF-8 reply')
		}
	}
}

// The fixtures use only characters that occupy a single UTF-16 code unit.
fn assert_darwin_reply(reply voidptr, expected string) {
	$if darwin {
		assert reply != unsafe { nil }
		chars := expected.runes()
		assert C.CFStringGetLength(reply) == chars.len
		for i, ch in chars {
			assert C.CFStringGetCharacterAtIndex(reply, i) == u16(ch)
		}
	}
}

// Exercise the document-start script and native WebKit transport on a live display.
fn test_webkit_bridge_concurrent_replies_and_denial() ! {
	check_webkit_bridge_replies(false)!
}

fn test_webkit_bridge_queued_replies_and_denial() ! {
	check_webkit_bridge_replies(true)!
}

fn check_webkit_bridge_replies(queued bool) ! {
	$if linux || darwin {
		mut view := $if darwin {
			if C.vulpi_darwin_gui_available() == 0 {
				return
			}
			new_darwin_webview(Config{ visible: false })!
		} $else {
			if !has_display() {
				return
			}
			new_linux_webview(Config{ visible: false })!
		}
		defer { view.close() }
		mut router := ipc.new_router()
		router.register('echo', bridge_echo_handler)
		mut perms := capabilities.new_permission_set()
		report := chan string{cap: 1}
		router.register('report', fn [report] (msg ipc.Message) !string {
			report <- msg.payload
			return ''
		})
		for command in ['echo', 'report'] {
			perms.grant(capabilities.Capability{
				window:  'main'
				command: command
				scopes:  ['vulpi://app']
			})
		}
		view.attach_bridge(mut router, perms, 'main', 'vulpi://app')
		if queued {
			mut queue := ipc.new_dispatch_queue(router, 2, 8)!
			view.attach_async_queue(mut queue)
		}
		defer {
			if queued {
				view.bridge_ctx.dispatch_queue.close()
			}
		}
		view.load_html('<!doctype html><script>
(async function () {
  const invoke = window.__vulpi__.invoke;
  try {
    const payloads = ["", "+first", "-second", "雪" + String.fromCharCode(0) + "tail"];
    const results = await Promise.all(payloads.map(p => invoke("echo", p)));
    if (!results.every((r, i) => r === "echo:" + payloads[i])) throw Error("reply mismatch");
    async function checkBinary(bytes) {
      const reply = await window.__vulpi__.invokeBinary("echo", bytes);
      const envelope = JSON.parse(reply.slice("echo:".length));
      const decoded = atob(envelope.data_b64);
      if (envelope.total_bytes !== bytes.length || decoded.length !== bytes.length ||
          btoa(decoded) !== envelope.data_b64 ||
          !bytes.every((byte, i) => decoded.charCodeAt(i) === byte)) {
        throw Error("binary reply mismatch");
      }
    }
    const data = Uint8Array.from({length: 98310}, (_, i) => i & 255);
    await checkBinary(data.subarray(1, 24579));
    const encoder = Uint8Array.prototype.toBase64;
    try {
      if (encoder) Uint8Array.prototype.toBase64 = undefined;
      for (const length of [0, 1023, 1024, 1025, 12287, 12288, 12289, 24578, 49151, 49152, 49153, 98309]) {
        await checkBinary(data.subarray(1, 1 + length));
      }
      const decoder = window.TextDecoder;
      try {
        window.TextDecoder = undefined;
        await checkBinary(data.subarray(1, 24579));
      } finally {
        window.TextDecoder = decoder;
      }
    } finally {
      if (encoder) Uint8Array.prototype.toBase64 = encoder;
    }
    const denial = await invoke("ungranted", "").then(() => "unexpected success", e => e.message);
    if (!denial.includes("capability denied")) throw Error(denial);
    await invoke("report", "ok");
  } catch (err) {
    await invoke("report", String(err));
  }
})();
</script>')!
		timer := time.new_stopwatch()
		for report.len == 0 && timer.elapsed() < 10 * time.second {
			$if darwin {
				C.CFRunLoopRunInMode(C.kCFRunLoopDefaultMode, 0.01, true)
			} $else {
				unsafe { C.g_main_context_iteration(nil, false) }
				time.sleep(time.millisecond)
			}
		}
		assert report.len == 1
		result := <-report
		assert result == 'ok'
	}
}

fn test_extract_bridge_message_id_and_oversized_rejection() {
	assert extract_bridge_message_id('{"id":"req-42","command":"echo","payload":"' +
		'x'.repeat(2048) + '"}') == 'req-42'
	wrapped := '{"__vulpi_t":"tok","__vulpi_top":true,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"vulpi://app","__vulpi_m":"{\\"id\\":\\"wrap-7\\",\\"command\\":\\"echo\\",\\"payload\\":\\"' +
		'x'.repeat(2048) + '\\"}"}'
	assert extract_bridge_message_id(wrapped) == 'wrap-7'
	assert extract_bridge_message_id('not-json') == ''

	rej := bridge_payload_too_large_script('{"id":"big-1","command":"echo","payload":"x"}',
		4096, 1024)
	assert rej.contains('window.__vulpi__._reject("big-1"')
	assert rej.contains('payload_too_large')

	router, perms := granted_router()
	ctx := &BridgeContext{
		view:              unsafe { voidptr(1) }
		router:            &router
		perms:             perms
		window:            'main'
		origin:            'vulpi://app'
		enabled:           true
		max_payload_bytes: 64
	}
	oversized := '{"id":"ovr-1","command":"echo","payload":"' + 'a'.repeat(128) + '"}'
	script := handle_bridge_context_message(ctx, oversized, 'vulpi://app')
	assert script.contains('_reject("ovr-1"')
	assert script.contains('payload_too_large')
}

fn test_bridge_script_limits_and_channel_throw_isolation() {
	src := bridge_script()
	assert src.contains('limits: limits')
	assert src.contains('maxPayloadBytes')
	assert src.contains('stopOnError')
	assert src.contains('queueMicrotask')
	assert src.contains('closeChannel')

	cfg_src := bridge_script_for_config(Config{ max_payload_bytes: 8388608 })
	assert cfg_src.contains('window.__vulpi_max_payload_bytes__=8388608;')
}

fn test_bridge_emit_raw_script_preserves_key_order_and_blocks_injection() {
	raw := '{"z":1,"a":[1,2,3],"m":"ok"}'
	script := bridge_emit_raw_script('channel:s1:data', raw)
	assert script == 'window.__vulpi__ && window.__vulpi__.emit("channel:s1:data", {"z":1,"a":[1,2,3],"m":"ok"});'

	xss := bridge_emit_raw_script('ev', '{"html":"</script>\u2028\u2029"}')
	assert !xss.contains('</script>')
	assert xss.contains('<\\/script>\\u2028\\u2029')

	injected := bridge_emit_raw_script('ev', '{"a":1};alert(1)')
	assert injected == 'window.__vulpi__ && window.__vulpi__.emit("ev", "{\\"a\\":1};alert(1)");'
}

struct MockPlainBridgeView {}

fn (m MockPlainBridgeView) navigate(url string) ! {}

fn (m MockPlainBridgeView) eval(js string) ! {}

fn (m MockPlainBridgeView) set_title(title string) ! {}

fn (m MockPlainBridgeView) set_menu(items []MenuItem) ! {}

fn (m MockPlainBridgeView) show_context_menu(items []MenuItem) ! {}

fn test_config_track_a_fields_csp_mode_and_provider_helpers() ! {
	cfg := Config{
		data_dir:                '/tmp/vdata'
		cache_dir:               '/tmp/vcache'
		allow_devtools_release:  true
		csp_disabled:            true
		strict_guards:           true
		bridge_main_frame_only:  true
		allowed_schemes:         ['mailto', 'dezapp']
		icon_rgba:               [u8(255), 0, 0, 255]
		icon_width:              1
		icon_height:             1
		graceful_signal_quit:    true
		graceful_webdriver_quit: true
	}
	cfg.validate()!
	assert csp_mode(cfg) == .disabled
	assert csp_mode(Config{ csp: "default-src 'self'" }) == .custom
	assert csp_mode(Config{}) == .default_policy

	bad_icon := Config{
		icon_rgba:   [u8(1), 2, 3]
		icon_width:  1
		icon_height: 1
	}
	mut bad_icon_err := false
	bad_icon.validate() or { bad_icon_err = true }
	assert bad_icon_err

	bad_scheme := Config{
		allowed_schemes: ['javascript']
	}
	mut bad_scheme_err := false
	bad_scheme.validate() or { bad_scheme_err = true }
	assert bad_scheme_err

	plain := MockPlainBridgeView{}
	assert native_window_handle(plain) == unsafe { nil }
	assert native_webview_handle(plain) == unsafe { nil }
	assert view_guard_status(plain) == GuardStatus{}
	assert !is_view_visible(plain)
	assert view_page_generation(plain) == 0
}

fn test_bridge_sanitizes_invalid_utf8_in_resolve_reject_and_emit() {
	bad_bytes := [u8(`o`), `k`, 0xff, 0xfe, `e`, `n`, `d`].bytestr()
	trunc_mb := [u8(`a`), 0xf0, 0x9f, `b`].bytestr()
	res := bridge_resolve_script('id-1', bad_bytes)
	rej := bridge_reject_script('id-2', trunc_mb)
	em := bridge_emit_script('ev', bad_bytes)
	raw_em := bridge_emit_raw_script('ev', '{"msg":"' + bad_bytes + '"}')
	for s in [res, rej, em, raw_em] {
		assert s.contains('\ufffd')
	}
}

fn test_bridge_ipc_bin_invoke_requires_frame_token_and_emits_error_codes() {
	mut router := ipc.new_router()
	router.register('plain_cmd', fn (_msg ipc.Message) !string {
		return 'ok'
	})
	router.register_binary_raw('bin_cmd', fn (req ipc.BinaryRequest) ![]u8 {
		return req.data
	})
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: '*'
		scopes:  ['vulpi://app']
	})
	ctx := &BridgeContext{
		view:                unsafe { voidptr(1) }
		router:              &router
		perms:               perms
		window:              'main'
		origin:              'vulpi://app'
		enabled:             true
		frame_token:         'tok-abc-123'
		require_frame_token: true
	}

	// SEC-8: Missing token -> 403.
	missing := handle_bridge_ipc_bin_invoke(ctx, ProtocolRequest{
		path:    'bin_cmd'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    [u8(1), 2]
	})
	assert missing.status == 403
	assert missing.headers['X-Vulpi-Error-Code'] == 'capability_denied'

	// Wrong token -> 403.
	wrong := handle_bridge_ipc_bin_invoke(ctx, ProtocolRequest{
		path:    'bin_cmd'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'wrong-tok'
		}
		body:    [u8(1), 2]
	})
	assert wrong.status == 403

	// Valid token -> 200.
	ok := handle_bridge_ipc_bin_invoke(ctx, ProtocolRequest{
		path:    'bin_cmd'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'tok-abc-123'
		}
		body:    [u8(9), 8]
	})
	assert ok.status == 200
	assert ok.body == [u8(9), 8]

	// IPC-4: Unknown command returns 404 with X-Vulpi-Error-Code: unknown_command.
	unk := handle_bridge_ipc_bin_invoke(ctx, ProtocolRequest{
		path:    'no_such_cmd'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'tok-abc-123'
		}
	})
	assert unk.status == 404
	assert unk.headers['X-Vulpi-Error-Code'] == 'unknown_command'
}

fn test_bridge_dev_vs_release_capability_error_distinction() {
	// Dev mode distinguishes unregistered command from registered-but-ungranted command.
	assert capability_denied_error_msg_with_release('typo_cmd', false, false).contains('ipc: unknown command')
	assert !capability_denied_error_msg_with_release('echo', true, false).contains('ipc: unknown command')
	// Release mode always fails closed uniformly without revealing registered commands.
	assert !capability_denied_error_msg_with_release('typo_cmd', false, true).contains('unknown command')
	assert capability_denied_error_msg_with_release('typo_cmd', false, true).contains('capability denied')
}

fn test_bridge_ipc_bin_invoke_async_dispatch_and_child_frame_isolation() ! {
	mut router := ipc.new_router()
	router.register_binary_raw('bin_async', fn (req ipc.BinaryRequest) ![]u8 {
		mut out := req.data.clone()
		out << `:`
		out << req.args_json.bytes()
		return out
	})
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: '*'
		scopes:  ['vulpi://app', 'https://sub.example']
	})
	mut queue := ipc.new_dispatch_queue(router, 2, 16)!
	defer {
		queue.close()
	}

	// 1. With dispatch_queue != nil: executes asynchronously via submit_binary and replies via responder.
	ctx_async := &BridgeContext{
		view:                   unsafe { voidptr(1) }
		router:                 &router
		perms:                  perms
		window:                 'main'
		origin:                 'vulpi://app'
		enabled:                true
		dispatch_queue:         queue
		frame_token:            'tok-async-1'
		require_frame_token:    true
		bridge_main_frame_only: true
	}
	res_ch := chan ProtocolResponse{cap: 1}
	mut responder := new_scheme_responder(fn [res_ch] (r ProtocolResponse) {
		res_ch <- r
	}, fn [res_ch] (err_msg string) {
		res_ch <- ProtocolResponse{ status: 500, body: err_msg.bytes() }
	})
	handle_bridge_ipc_bin_invoke_async(ctx_async, ProtocolRequest{
		path:    'bin_async'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'tok-async-1'
			'X-Vulpi-Args':        '{"n":42}'
		}
		body:    [u8(0x41), 0x42]
	}, mut responder)
	async_resp := <-res_ch
	assert async_resp.status == 200
	assert async_resp.body.bytestr() == 'AB:{"n":42}'

	// 2. Child frame via Sec-Fetch-Dest (iframe/frame/embed/object) is denied even with valid token.
	for dest in ['iframe', 'frame', 'embed', 'object'] {
		deny_ch := chan ProtocolResponse{cap: 1}
		mut deny_resp := new_scheme_responder(fn [deny_ch] (r ProtocolResponse) {
			deny_ch <- r
		}, fn [deny_ch] (err_msg string) {
			deny_ch <- ProtocolResponse{ status: 500, body: err_msg.bytes() }
		})
		handle_bridge_ipc_bin_invoke_async(ctx_async, ProtocolRequest{
			path:    'bin_async'
			method:  'POST'
			headers: {
				'Origin':              'vulpi://app'
				'X-Vulpi-Frame-Token': 'tok-async-1'
				'Sec-Fetch-Dest':      dest
			}
			body:    [u8(1)]
		}, mut deny_resp)
		deny_val := <-deny_ch
		assert deny_val.status == 403
	}

	// 3. Even when bridge_main_frame_only == false, child frame origin NOT in allow_subframe_origins is denied,
	// whereas an explicitly listed subframe origin succeeds synchronously when dispatch_queue == nil.
	ctx_sub := &BridgeContext{
		view:                   unsafe { voidptr(1) }
		router:                 &router
		perms:                  perms
		window:                 'main'
		origin:                 'vulpi://app'
		allow_subframe_origins: ['https://sub.example']
		enabled:                true
		frame_token:            'tok-sub-1'
		require_frame_token:    true
		bridge_main_frame_only: false
	}
	same_origin_child := handle_bridge_ipc_bin_invoke(ctx_sub, ProtocolRequest{
		path:       'bin_async'
		method:     'POST'
		frame_kind: .child
		headers:    {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'tok-sub-1'
		}
		body:       [u8(1)]
	})
	assert same_origin_child.status == 403

	sub_ch := chan ProtocolResponse{cap: 1}
	mut sub_resp := new_scheme_responder(fn [sub_ch] (r ProtocolResponse) {
		sub_ch <- r
	}, fn [sub_ch] (err_msg string) {
		sub_ch <- ProtocolResponse{ status: 500, body: err_msg.bytes() }
	})
	handle_bridge_ipc_bin_invoke_async(ctx_sub, ProtocolRequest{
		path:       'bin_async'
		method:     'POST'
		frame_kind: .child
		headers:    {
			'Origin':              'https://sub.example'
			'X-Vulpi-Frame-Token': 'tok-sub-1'
			'X-Vulpi-Args':        'ok'
		}
		body:       [u8(0x58)]
	}, mut sub_resp)
	sub_val := <-sub_ch
	assert sub_val.body.bytestr() == 'X:ok'
}

// test_per_command_payload_limits_json_and_raw_parity verifies #215 across both
// JSON postMessage and raw `vulpi://ipc-bin/__invoke/<cmd>` transports.
fn test_per_command_payload_limits_json_and_raw_parity() ! {
	mut router := ipc.new_router()
	router.register_with_limit('small.json', 80, fn (msg ipc.Message) !string {
		return 'small:${msg.payload.len}'
	})
	router.register_with_limit('big.json', 4096, fn (msg ipc.Message) !string {
		return 'big:${msg.payload.len}'
	})
	router.register_binary_raw_with_limit('small.bin', 16, fn (req ipc.BinaryRequest) ![]u8 {
		return req.data
	})
	router.register_binary_raw_with_limit('big.bin', 2048, fn (req ipc.BinaryRequest) ![]u8 {
		return req.data
	})
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: '*'
		scopes:  ['vulpi://app']
	})
	ctx := &BridgeContext{
		view:                unsafe { voidptr(1) }
		router:              &router
		perms:               perms
		window:              'main'
		origin:              'vulpi://app'
		enabled:             true
		max_payload_bytes:   256
		frame_token:         'tok-limits'
		require_frame_token: true
	}

	// 1. Lower per-command limit rejects a payload under the global 256-byte default.
	small_over := '{"id":"s1","command":"small.json","payload":"' + 'x'.repeat(60) + '"}'
	assert small_over.len < 256 && small_over.len > 80
	rej_small := handle_bridge_context_message(ctx, small_over, 'vulpi://app')
	assert rej_small.contains('_reject("s1"') && rej_small.contains('payload_too_large')
	assert rej_small.contains('80')

	// Key-reordering bypass attempt (`payload` before `command`) is still rejected.
	reordered := '{"payload":"' + 'x'.repeat(60) + '","id":"s2","command":"small.json"}'
	rej_reorder := handle_bridge_context_message(ctx, reordered, 'vulpi://app')
	assert rej_reorder.contains('_reject("s2"') && rej_reorder.contains('payload_too_large')

	// 2. Higher per-command limit accepts a payload above the global 256-byte default.
	big_ok := '{"id":"b1","command":"big.json","payload":"' + 'y'.repeat(512) + '"}'
	assert big_ok.len > 256 && big_ok.len < 4096
	res_big := handle_bridge_context_message(ctx, big_ok, 'vulpi://app')
	assert res_big.contains('_resolve("b1", "big:512")')

	// 3. Raw binary pre-buffering URI resolver returns exact per-command limits.
	assert effective_scheme_body_limit(ctx, 'vulpi://ipc-bin/__invoke/small.bin', 256) == 16
	assert effective_scheme_body_limit(ctx, 'vulpi://ipc-bin/__invoke/big.bin', 256) == 2048
	assert effective_scheme_body_limit(ctx, 'vulpi://ipc-bin/__invoke/other', 256) == 256

	// 4. Raw binary transport enforces identical lower and higher per-command limits.
	raw_small_over := handle_bridge_ipc_bin_invoke(ctx, ProtocolRequest{
		path:    'small.bin'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'tok-limits'
		}
		body:    []u8{len: 32, init: 1}
	})
	assert raw_small_over.status == 413

	raw_big_ok := handle_bridge_ipc_bin_invoke(ctx, ProtocolRequest{
		path:    'big.bin'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'tok-limits'
		}
		body:    []u8{len: 1024, init: 7}
	})
	assert raw_big_ok.status == 200
	assert raw_big_ok.body.len == 1024

	// 5. Page-side bridge script carries per-command preflight limits.
	preflight_src := bridge_script_for_config(Config{
		max_payload_bytes:      256
		command_payload_limits: {
			'big.bin':   2048
			'small.bin': 16
		}
	})
	assert preflight_src.contains('window.__vulpi_command_limits__={"big.bin":2048,"small.bin":16};')
	sync_js := bridge_command_limits_script(router.command_payload_limits())
	assert sync_js.contains('_setCommandLimits(')
	assert sync_js.contains('"big.bin":2048')
}

// test_single_stringify_raw_json_payload_and_injection_guards verifies #218.
fn test_single_stringify_raw_json_payload_and_injection_guards() ! {
	// Single-stringify raw JSON payload (object/array/null/bool/number) decodes identically
	// without double-escaping quotes on the wire.
	obj_msg := parse_bridge_message('{"id":"r1","command":"fs.read","payload":{"path":"/tmp/a","n":2}}')!
	assert obj_msg.id == 'r1'
	assert obj_msg.command == 'fs.read'
	assert obj_msg.payload == '{"path":"/tmp/a","n":2}'

	arr_msg := parse_bridge_message('{"id":"r2","command":"batch","payload":[1,"two",true,null]}')!
	assert arr_msg.payload == '[1,"two",true,null]'

	null_msg := parse_bridge_message('{"id":"r3","command":"ping","payload":null}')!
	assert null_msg.payload == 'null'

	// Legacy string-encoded payload remains 100% wire-compatible.
	str_msg := parse_bridge_message('{"id":"r4","command":"echo","payload":"hello"}')!
	assert str_msg.payload == 'hello'

	// Invalid JSON can never be injected into evaluated JS via bridge_emit_script.
	for bad in ['{"a":1};alert(1)', 'undefined', 'NaN', 'function(){}()', '{"k":1,}', '1+1'] {
		em := bridge_emit_script('ev', bad)
		assert em.starts_with('window.__vulpi__ && window.__vulpi__.emit("ev", "')
		assert em.ends_with('");')
	}
}
