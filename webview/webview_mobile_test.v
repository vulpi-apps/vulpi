module webview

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
