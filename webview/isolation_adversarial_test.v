module webview

import os
import vulpi.capabilities
import vulpi.ipc

// test_adversarial_nested_iframes_and_forged_bridge_tokens tests iframe and token isolation.
fn test_adversarial_nested_iframes_and_forged_bridge_tokens() {
	assert bridge_script_source.contains('window !== window.top && !window.__vulpi_allow_subframe__')

	// Forged or missing Linux bridge token fails closed.
	unwrap_linux_bridge_message('not-json', 'secret-tok', 'vulpi://app/', []) or {
		assert err.msg().contains('missing Linux bridge frame envelope')
		unwrap_linux_bridge_message('{"id":"1","command":"fs.read","payload":"x"}',
			'secret-tok', 'vulpi://app/', []) or {
			assert err.msg().contains('invalid or forged frame token')
			unwrap_linux_bridge_message('{"__vulpi_t":"forged","__vulpi_top":true,"__vulpi_u":"vulpi://app/","__vulpi_m":"{}"}',
				'secret-tok', 'vulpi://app/', []) or {
				assert err.msg().contains('invalid or forged frame token')
				// Nested iframe call fails closed when allow_subframe_origins is empty.
				unwrap_linux_bridge_message('{"__vulpi_t":"secret-tok","__vulpi_top":false,"__vulpi_u":"https://evil.example/frame.html","__vulpi_m":"{}"}',
					'secret-tok', 'vulpi://app/', []) or {
					assert err.msg().contains('subframe bridge call denied')
					// Even with opt-in subframe origins, untrusted iframe origin fails origin check.
					_, sub_origin := unwrap_linux_bridge_message('{"__vulpi_t":"secret-tok","__vulpi_top":false,"__vulpi_u":"https://evil.example/frame.html","__vulpi_o":"https://evil.example","__vulpi_m":"{}"}',
						'secret-tok', 'vulpi://app/', ['https://trusted.example'])!
					assert !is_bridge_origin_allowed(sub_origin, 'vulpi://app', ['https://trusted.example'])
					return
				}
				assert false, 'expected nested iframe call to be denied'
			}
			assert false, 'expected forged token to be denied'
		}
		assert false, 'expected missing token in JSON to be denied'
	}
	assert false, 'expected missing envelope to be denied'
}

// test_adversarial_urls_srcdoc_blob_data_and_popups verifies dangerous scheme & popup blocking.
fn test_adversarial_urls_srcdoc_blob_data_and_popups() {
	cfg := Config{
		url: 'vulpi://app/index.html'
	}
	for dangerous in [
		'javascript:alert(1)',
		'DATA:text/html,<script>alert(1)</script>',
		'vbscript:msgbox(1)',
		'blob:https://evil.example/1234',
		'about:srcdoc',
		'https://user:pass@evil.example/phish',
		'https://evil.example/a\x00b',
	] {
		if dangerous == 'about:srcdoc' {
			// about:srcdoc must not inherit app origin
			assert extract_origin(dangerous) == 'about:blank'
			assert !is_bridge_origin_allowed('about:blank', 'vulpi://app', [])
			continue
		}
		assert extract_origin(dangerous) == '', 'expected empty origin for ${dangerous}'
		assert !check_navigation(dangerous, cfg), 'expected navigation denied for ${dangerous}'
		assert !should_allow_popup(dangerous, cfg), 'expected popup denied for ${dangerous}'
	}
	assert !should_allow_popup('https://evil.example/', Config{ allow_remote_navigation: false })
	assert !should_allow_popup('https://evil.example/', Config{
		allow_remote_navigation: true
		navigation_allowlist:    ['https://docs.example.com']
	})
}

// test_adversarial_websocket_webrtc_dns_prefetch_and_content_rules verifies network isolation.
fn test_adversarial_websocket_webrtc_dns_prefetch_and_content_rules() {
	rules := default_child_frame_block_rules_json()
	assert is_request_blocked_by_rules(rules, 'https://tracker.example/beacon.js', 'script',
		'vulpi://app/index.html')
	assert is_request_blocked_by_rules(rules, 'wss://c2.example/socket', 'raw', 'vulpi://app/index.html')
	assert !is_request_blocked_by_rules(rules, 'vulpi://app/main.js', 'script', 'vulpi://app/index.html')

	// Config surface exposes WebRTC & link preconnect hardening flags.
	hardened := Config{
		url:                     'vulpi://app/'
		disable_link_preconnect: true
		disable_webrtc:          true
		content_rules_json:      rules
	}
	hardened.validate()!
	assert hardened.disable_webrtc
	assert hardened.disable_link_preconnect
}

// test_adversarial_range_dos_and_scheme_gate verifies Range DoS bounds and 503 SchemeGate.
fn test_adversarial_range_dos_and_scheme_gate() {
	tmp := os.join_path(os.temp_dir(), 'vulpi_adv_range_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }
	fp := os.join_path(tmp, 'sample.bin')
	os.write_file(fp, '0123456789')!

	// Multi-range, inverted, zero-suffix, and huge ranges fail closed (416 / error).
	for bad_range in ['bytes=0-1,2-3', 'bytes=8-2', 'bytes=-0', 'bytes=999999999999-', 'items=0-5'] {
		resp := stream_protocol_file(fp, 'application/octet-stream', bad_range, {})!
		assert resp.status == 416, 'expected 416 for ${bad_range}, got ${resp.status}'
	}

	// Bounded read refuses allocating huge slices (> 128 MiB).
	read_protocol_file_slice(fp, 0, protocol_stream_chunk_bytes * 65) or {
		assert err.msg().contains('exceeds bounded read limit')
		// SchemeGate returns 503 before readiness.
		mut proto := new_protocol_registry()
		_ = proto.set_scheme_gate('dezapp', true)
		proto.register_scheme_handler('dezapp', fn (_req ProtocolRequest) !ProtocolResponse {
			return ProtocolResponse{ status: 200, body: 'ok'.bytes() }
		})!
		r503 := proto.resolve_uri('dezapp://localhost/index.html')!
		assert r503.status == 503
		proto.mark_scheme_ready('dezapp')
		r200 := proto.resolve_uri('dezapp://localhost/index.html')!
		assert r200.status == 200
		return
	}
	assert false, 'expected oversized slice read to be rejected'
}

fn test_navigation_filter_blocks_custom_scheme_blob_and_subframes() {
	// Without navigation_filter, any custom_schemes entry is permitted by check_navigation.
	base_cfg := Config{
		url:            'vulpi://app/index.html'
		custom_schemes: ['dezapp', 'asset']
	}
	assert check_navigation('dezapp://localhost/calc/index.html', base_cfg)
	assert check_navigation('asset://localhost/media/clip.mp4', base_cfg)
	assert check_navigation('about:blank', base_cfg)

	// With navigation_filter, custom schemes (`asset://`), `about:blank`, `blob:`,
	// and subframe/popup targets can be rejected before scheme allowlists apply.
	filtered_cfg := Config{
		url:                     'vulpi://app/index.html'
		custom_schemes:          ['dezapp', 'asset']
		allow_remote_navigation: true
		navigation_allowlist:    ['https://docs.example.com']
		navigation_filter:       fn (target_url string, is_main_frame bool) bool {
			if target_url.starts_with('vulpi://app') {
				return is_main_frame
			}
			return target_url.starts_with('dezapp://localhost')
		}
	}
	assert check_navigation_frame('vulpi://app/index.html', filtered_cfg, true)
	assert !check_navigation_frame('vulpi://app/index.html', filtered_cfg, false)
	assert check_navigation_frame('dezapp://localhost/calc/index.html', filtered_cfg, false)
	assert !check_navigation_frame('asset://localhost/media/clip.mp4', filtered_cfg, false)
	assert !check_navigation_frame('asset://localhost/media/clip.mp4', filtered_cfg, true)
	assert !check_navigation_frame('about:blank', filtered_cfg, false)
	assert !check_navigation_frame('blob:vulpi://app/1234', filtered_cfg, true)
	assert !should_allow_popup('https://docs.example.com/page', filtered_cfg)

	// Even if navigation_filter permits `blob:`, dangerous schemes remain denied.
	permissive_filter_cfg := Config{
		url:               'vulpi://app/index.html'
		navigation_filter: fn (_target string, _is_main bool) bool {
			return true
		}
	}
	assert !check_navigation_frame('javascript:alert(1)', permissive_filter_cfg, true)
	assert !check_navigation_frame('data:text/html,hi', permissive_filter_cfg, true)
	assert !check_navigation_frame('blob:vulpi://app/1234', permissive_filter_cfg, true)
}

fn test_untrusted_frame_defaults_isolates_child_frames_from_bridge_and_schemes() ! {
	cfg := untrusted_frame_defaults()
	cfg.validate()!
	assert cfg.bridge_main_frame_only
	assert cfg.allow_subframe_origins.len == 0
	assert cfg.disable_webrtc
	assert cfg.disable_link_preconnect
	assert cfg.strict_guards
	assert cfg.csp == default_csp_header

	// Child frames cannot navigate to vulpi:// or asset:// under untrusted_frame_defaults.
	assert !check_navigation_frame('vulpi://app/index.html', cfg, false)
	assert !check_navigation_frame('vulpi://ipc-bin/payload', cfg, false)
	assert !check_navigation_frame('asset://localhost/tmp/secret.txt', cfg, false)
	// Main frame can still load app scheme.
	assert check_navigation_frame('vulpi://app/index.html', cfg, true)

	// Child frames cannot initialize window.__vulpi__ unless explicitly opted in.
	assert bridge_script_source.contains('window !== window.top && !window.__vulpi_allow_subframe__')

	// ProtocolRegistry and AssetRegistry refuse child-frame requests with 403.
	mut reg := new_protocol_registry()
	reg.register_text_asset('index.html', '<h1>App</h1>', 'text/html')!
	mut store := new_ipc_binary_store(1024)
	reg.attach_binary_store(&store)
	_, bin_uri := store.put_random('application/octet-stream', [u8(1), 2], {}, 1, false)!

	assert (reg.resolve_request(ProtocolRequest{
		uri:        'vulpi://app/index.html'
		frame_kind: .child
	})!).status == 403
	assert (reg.resolve_request(ProtocolRequest{
		uri:        bin_uri
		frame_kind: .child
	})!).status == 403

	tmp := os.join_path(os.temp_dir(), 'vulpi_doc5_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }
	fp := os.join_path(tmp, 'data.txt')
	os.write_file(fp, 'secret')!
	mut assets := new_asset_registry()
	asset := assets.register_asset(path: fp)!
	assets.install(mut reg, 'asset')!
	assert (reg.resolve_request(ProtocolRequest{
		uri:        asset.url
		frame_kind: .child
	})!).status == 403
}

fn test_child_frame_cannot_invoke_ipc_bin() ! {
	mut reg := new_protocol_registry()
	reg.set_cors_origin('vulpi://app')
	reg.register_ipc_bin_invoke_handler(fn (req ProtocolRequest) ProtocolResponse {
		return ProtocolResponse{
			status: 200
			body:   req.body
		}
	})

	// Child frame POST to vulpi://ipc-bin/__invoke/<cmd> must fail closed with 403.
	child_reg_resp := reg.resolve_request(ProtocolRequest{
		uri:        'vulpi://ipc-bin/__invoke/echo'
		method:     'POST'
		frame_kind: .child
		headers:    {
			'Origin':         'vulpi://app'
			'Sec-Fetch-Dest': 'iframe'
		}
		body:       [u8(1), 2, 3]
	})!
	assert child_reg_resp.status == 403

	// Same-origin child frame reading parent's frame_token must still be denied
	// when bridge_main_frame_only is true and allow_subframe_origins is empty.
	mut router := ipc.new_router()
	router.register_binary_raw('bin.echo', fn (req ipc.BinaryRequest) ![]u8 {
		return req.data
	})
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: '*'
		scopes:  ['vulpi://app']
	})
	ctx := &BridgeContext{
		view:                   unsafe { voidptr(1) }
		router:                 &router
		perms:                  perms
		window:                 'main'
		origin:                 'vulpi://app'
		enabled:                true
		frame_token:            'tok-child-leak'
		require_frame_token:    true
		bridge_main_frame_only: true
	}
	child_bridge_resp := handle_bridge_ipc_bin_invoke(ctx, ProtocolRequest{
		path:       'bin.echo'
		method:     'POST'
		frame_kind: .child
		headers:    {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'tok-child-leak'
			'Sec-Fetch-Dest':      'iframe'
		}
		body:       [u8(9), 8]
	})
	assert child_bridge_resp.status == 403
}
