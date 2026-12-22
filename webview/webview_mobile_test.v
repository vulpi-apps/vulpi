module webview

import os
import vulpi.ipc
import vulpi.platform

// test_android_bridge_envelope_unwrapping_and_opaque_origin verifies Android
// per-view frame token sealing, top-level vulpi:// "null" origin handling,
// and subframe/forged-token fail-closed rejections.
fn test_android_bridge_envelope_unwrapping_and_opaque_origin() {
	tok := 'tok-android-1234'
	wrapped := wrap_android_bridge_script(bridge_script(), tok, false)
	assert wrapped.contains(tok)
	assert wrapped.contains('window.vulpiAndroid')
	guard_idx := wrapped.index('if (window.__vulpi__)') or { -1 }
	define_idx := wrapped.index('Object.defineProperty(window, "vulpiAndroid"') or { -1 }
	assert guard_idx >= 0
	assert define_idx > guard_idx

	// Valid top-level vulpi://app/ message where Android WebView reports window.origin === "null".
	raw_ok := '{"__vulpi_t":"tok-android-1234","__vulpi_top":true,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"null","__vulpi_m":"{\\"id\\":\\"1\\",\\"command\\":\\"os.info\\",\\"payload\\":\\"{}\\"}"}'
	msg, orig := unwrap_android_bridge_message(raw_ok, tok, 'vulpi://app', true, []string{})!
	assert msg.contains('os.info')
	assert orig == 'vulpi://app'

	// Custom scheme top-level message with "null" JS origin also succeeds when native origin matches.
	raw_custom := '{"__vulpi_t":"tok-android-1234","__vulpi_top":true,"__vulpi_u":"dezapp://localhost/index.html","__vulpi_o":"null","__vulpi_m":"ping"}'
	msg_c, orig_c := unwrap_android_bridge_message(raw_custom, tok, 'dezapp://localhost',
		true, []string{})!
	assert msg_c == 'ping'
	assert orig_c == 'dezapp://localhost'

	// Forged or missing frame token must fail closed.
	mut failed := false
	unwrap_android_bridge_message(raw_ok, 'wrong-tok', 'vulpi://app', true, []string{}) or {
		failed = true
	}
	assert failed

	// Unsealed raw payload without envelope must fail closed.
	failed = false
	unwrap_android_bridge_message('{"id":"1","command":"os.info","payload":"{}"}', tok,
		'vulpi://app', true, []string{}) or { failed = true }
	assert failed

	// Subframe message must be denied when allow_subframe_origins is empty.
	raw_sub := '{"__vulpi_t":"tok-android-1234","__vulpi_top":false,"__vulpi_u":"https://widget.example.com/","__vulpi_o":"https://widget.example.com","__vulpi_m":"ping"}'
	failed = false
	unwrap_android_bridge_message(raw_sub, tok, 'vulpi://app', false, []string{}) or {
		failed = true
	}
	assert failed

	// Opaque subframe ("null") must still fail closed even when subframes are opted in.
	raw_opaque_sub := '{"__vulpi_t":"tok-android-1234","__vulpi_top":false,"__vulpi_u":"vulpi://app/sub.html","__vulpi_o":"null","__vulpi_m":"ping"}'
	failed = false
	unwrap_android_bridge_message(raw_opaque_sub, tok, 'vulpi://app', false, [
		'https://widget.example.com',
	]) or { failed = true }
	assert failed

	// Opaque top-level http(s) origin must fail closed.
	raw_http_opaque := '{"__vulpi_t":"tok-android-1234","__vulpi_top":true,"__vulpi_u":"https://evil.com/","__vulpi_o":"null","__vulpi_m":"ping"}'
	failed = false
	unwrap_android_bridge_message(raw_http_opaque, tok, 'https://evil.com', true, []string{}) or {
		failed = true
	}
	assert failed
}

// test_android_bridge_accepts_host_less_custom_scheme_origin verifies that a
// top-level vulpi:// page is accepted when Android WebView reports
// window.origin as the bare "vulpi://", as newer WebView versions do.
fn test_android_bridge_accepts_host_less_custom_scheme_origin() {
	tok := 'tok-android-1234'
	raw := '{"__vulpi_t":"tok-android-1234","__vulpi_top":true,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"vulpi://","__vulpi_m":"ping"}'
	msg, orig := unwrap_android_bridge_message(raw, tok, 'vulpi://app', true, []string{})!
	assert msg == 'ping'
	assert orig == 'vulpi://app'

	// The bare scheme must still match the native origin's scheme.
	raw_other := '{"__vulpi_t":"tok-android-1234","__vulpi_top":true,"__vulpi_u":"vulpi://app/index.html","__vulpi_o":"evil://","__vulpi_m":"ping"}'
	mut failed := false
	unwrap_android_bridge_message(raw_other, tok, 'vulpi://app', true, []string{}) or {
		failed = true
	}
	assert failed

	// A host-less http(s) origin is never accepted.
	raw_https := '{"__vulpi_t":"tok-android-1234","__vulpi_top":true,"__vulpi_u":"https://evil.com/","__vulpi_o":"https://","__vulpi_m":"ping"}'
	failed = false
	unwrap_android_bridge_message(raw_https, tok, 'https://evil.com', true, []string{}) or {
		failed = true
	}
	assert failed

	// Subframes keep failing closed with a host-less origin.
	raw_sub := '{"__vulpi_t":"tok-android-1234","__vulpi_top":false,"__vulpi_u":"vulpi://app/sub.html","__vulpi_o":"vulpi://","__vulpi_m":"ping"}'
	failed = false
	unwrap_android_bridge_message(raw_sub, tok, 'vulpi://app', false, ['vulpi://app']) or {
		failed = true
	}
	assert failed
}

// test_mobile_lifecycle_dispatch_forwards_valid_codes verifies native code mapping.
fn test_mobile_lifecycle_dispatch_forwards_valid_codes() {
	mut events := []platform.MobileLifecycleEvent{}
	mut ref := &events
	set_mobile_lifecycle_handler(fn [mut ref] (ev platform.MobileLifecycleEvent) {
		unsafe {
			(*ref) << ev
		}
	})
	defer {
		set_mobile_lifecycle_handler(unsafe { nil })
	}
	dispatch_mobile_lifecycle_code(0)
	dispatch_mobile_lifecycle_code(2)
	dispatch_mobile_lifecycle_code(3)
	dispatch_mobile_lifecycle_code(5)
	dispatch_mobile_lifecycle_code(6)
	dispatch_mobile_lifecycle_code(-1)
	dispatch_mobile_lifecycle_code(42)

	assert events == [
		platform.MobileLifecycleEvent.on_create,
		platform.MobileLifecycleEvent.on_resume,
		platform.MobileLifecycleEvent.on_pause,
		platform.MobileLifecycleEvent.on_destroy,
		platform.MobileLifecycleEvent.on_low_memory,
	]
}

// test_mobile_navigation_and_backend_label verifies fail-closed nav checks.
fn test_mobile_navigation_and_backend_label() {
	cfg := Config{
		url: 'vulpi://app/index.html'
	}
	assert check_navigation_frame('vulpi://app/main.js', cfg, true)
	assert check_navigation_frame('about:blank', cfg, true)
	assert !check_navigation_frame('https://evil.com/', cfg, true)
	assert !check_navigation_frame('javascript:alert(1)', cfg, true)
	assert platform_gdk_backend() != ''
}

fn test_mobile_status_bar_safe_area_and_viewport_js() {
	assert parse_status_bar_style('light')! == .light
	assert parse_status_bar_style('dark')! == .dark
	assert status_bar_style_code(.auto) == 0
	assert status_bar_style_code(.light) == 1
	assert status_bar_style_code(.dark) == 2

	argb := parse_hex_color_argb('#112233')!
	assert argb == u32(0xFF112233)
	argb8 := parse_hex_color_argb('#80AABBCC')!
	assert argb8 == u32(0x80AABBCC)

	css_js := safe_area_css_js(SafeAreaInsets{
		top:    44
		right:  0
		bottom: 34
		left:   0
	})
	assert css_js.contains('--vulpi-safe-area-top')
	assert css_js.contains('44.00px')
	assert css_js.contains('--vulpi-safe-area-bottom')
	assert css_js.contains('34.00px')

	vp_js := viewport_fit_cover_js()
	assert vp_js.contains('viewport-fit=cover')

	mut bad := Config{
		status_bar: StatusBarConfig{
			background: 'red'
		}
	}
	mut failed := false
	bad.validate() or { failed = true }
	assert failed
}

fn test_mobile_deep_link_validation_queue_and_emit() {
	clear_mobile_deep_link_state()
	defer {
		clear_mobile_deep_link_state()
	}

	assert validate_mobile_deep_link_url('vulpiprobe://open?tab=1', ['vulpiprobe'])! == 'vulpiprobe://open?tab=1'
	for bad_url in ['', 'javascript:alert(1)', 'data:text/html,hi', 'other://open'] {
		mut failed := false
		validate_mobile_deep_link_url(bad_url, ['vulpiprobe']) or { failed = true }
		assert failed, 'expected rejection for ${bad_url}'
	}

	// Queue cold-start deep link before a view registers, then flush.
	assert dispatch_mobile_deep_link('vulpiprobe://launch?x=1')
	mut scripts := []string{}
	mut ref := &scripts
	eval_cb := fn [mut ref] (_view voidptr, js string) {
		unsafe {
			(*ref) << js
		}
	}
	register_mobile_view_target(77, unsafe { voidptr(u64(1)) }, eval_cb, ['vulpiprobe'])
	sent := flush_pending_mobile_deep_links(77)
	assert sent == 1
	assert scripts.len == 1
	assert scripts[0].contains('deep-link://new-url')
	assert scripts[0].contains('vulpiprobe://launch?x=1')

	// Hot dispatch emits immediately and rejects unallowlisted scheme.
	assert !dispatch_mobile_deep_link('other://evil')
	assert dispatch_mobile_deep_link('vulpiprobe://warm?ok=yes')
	assert scripts.len == 2
	assert scripts[1].contains('vulpiprobe://warm?ok=yes')
	assert last_mobile_deep_link() == 'vulpiprobe://warm?ok=yes'
}

fn test_mobile_asset_range_206_and_binary_store_parity() ! {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_mobile_parity_${os.getpid()}')
	os.mkdir_all(tmp_dir)!
	defer {
		os.rmdir_all(tmp_dir) or {}
	}
	asset_file := os.join_path(tmp_dir, 'sample.bin')
	payload := '0123456789ABCDEF'.bytes()
	os.write_file_array(asset_file, payload)!

	mut assets := new_asset_registry()
	registered := assets.register_asset(RegisterAssetOptions{
		path:       asset_file
		mime_type:  'application/octet-stream'
		webview_id: 'main'
	})!
	asset_url := registered.url
	assert asset_url.starts_with('asset://localhost/')
	path_part := asset_url.all_after('asset://localhost')

	// Asset Range 206 partial request parity (shared by desktop + Android + iOS scheme layers).
	ranged := assets.resolve_request(ProtocolRequest{
		scheme: 'asset'
		host:   'localhost'
		path:   path_part
		method: 'GET'
		range:  'bytes=4-9'
	})!
	assert ranged.status == 206
	assert ranged.is_partial
	assert ranged.range_start == 4
	assert ranged.range_end == 9
	assert ranged.headers['Content-Range'] or { '' } == 'bytes 4-9/16'
	slice := read_protocol_file_slice(ranged.file_path, ranged.range_start, ranged.range_end)!
	assert slice.bytestr() == '456789'

	// BinaryStore `vulpi://ipc-bin/<id>` parity with 206 Range and fail-closed on missing id.
	mut reg := new_protocol_registry()
	mut store := ipc.new_binary_store(1024 * 1024)
	reg.attach_binary_store(&store)
	bin_id := store.put(ipc.BinaryPayload{
		id:        'sample-bin-1'
		mime_type: 'application/octet-stream'
		data:      payload
	})!

	full_bin := reg.resolve_request(ProtocolRequest{
		uri:     bin_id
		method:  'GET'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert full_bin.status == 200
	assert full_bin.body == payload

	partial_bin := reg.resolve_request(ProtocolRequest{
		uri:     bin_id
		method:  'GET'
		range:   'bytes=10-15'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert partial_bin.status == 206
	assert partial_bin.body.bytestr() == 'ABCDEF'

	missing_bin := reg.resolve_request(ProtocolRequest{
		uri:     'vulpi://ipc-bin/missing-id'
		method:  'GET'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert missing_bin.status == 404
}
