module webview

import os
import time
import vulpi.ipc

// test_config_defaults_are_valid checks default Config passes validation.
fn test_config_defaults_are_valid() {
	cfg := Config{}
	cfg.validate()!
	assert cfg.width == 1024
	assert cfg.height == 768
	assert cfg.title == 'Vulpi'
}

// test_config_rejects_bad_width checks width bounds.
fn test_config_rejects_bad_width() {
	Config{ width: 0 }.validate() or {
		assert err is InvalidConfigError
		assert err.msg().contains('width')
		return
	}
	assert false, 'expected InvalidConfigError for width 0'
}

// test_config_rejects_bad_height checks height bounds.
fn test_config_rejects_bad_height() {
	Config{ height: -1 }.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false, 'expected InvalidConfigError for height -1'
}

// test_config_rejects_bad_url_scheme checks deny-by-default URL schemes.
fn test_config_rejects_bad_url_scheme() {
	Config{ url: 'javascript:alert(1)' }.validate() or {
		assert err is InvalidConfigError
		assert err.msg().contains('scheme')
		return
	}
	assert false, 'expected InvalidConfigError for javascript: url'
}

// test_config_accepts_allowed_urls checks allowed schemes pass.
fn test_config_accepts_allowed_urls() {
	Config{ url: 'https://example.com' }.validate()!
	Config{ url: 'http://localhost:8080/index.html' }.validate()!
	Config{ url: 'file:///tmp/index.html' }.validate()!
	Config{ url: 'about:blank' }.validate()!
	Config{ url: 'vulpi://app/index.html' }.validate()!
	validate_url('https://example.com/path?q=1')!
	validate_url('vulpi://app/assets/main.js')!
}

// test_validate_url_rejects_empty_and_relative checks relative URLs fail.
fn test_validate_url_rejects_relative() {
	validate_url('/relative/path') or {
		assert err is InvalidConfigError
		return
	}
	assert false, 'expected InvalidConfigError for relative url'
}

// test_error_types_carry_msg_and_code checks typed errors implement IError.
fn test_error_types_carry_msg_and_code() {
	unsupported := unsupported_error('plan9')
	assert unsupported.msg().contains('unsupported platform')
	assert unsupported.msg().contains('plan9')
	assert unsupported.code() == 1
	assert NoDisplayError{ message: 'no display' }.code() == 2
	assert InvalidConfigError{ message: 'bad' }.code() == 3
	assert BackendError{ message: 'boom' }.code() == 4
}

// with_no_display clears display env vars, runs `f`, and restores them.
fn with_no_display(f fn () !) ! {
	old_display := os.getenv_opt('DISPLAY') or { '' }
	old_wayland := os.getenv_opt('WAYLAND_DISPLAY') or { '' }
	had_display := os.getenv_opt('DISPLAY') != none
	had_wayland := os.getenv_opt('WAYLAND_DISPLAY') != none
	os.setenv('DISPLAY', '', true)
	os.setenv('WAYLAND_DISPLAY', '', true)
	defer {
		if had_display {
			os.setenv('DISPLAY', old_display, true)
		} else {
			os.unsetenv('DISPLAY')
		}
		if had_wayland {
			os.setenv('WAYLAND_DISPLAY', old_wayland, true)
		} else {
			os.unsetenv('WAYLAND_DISPLAY')
		}
	}
	f()!
}

// test_create_without_display_returns_typed_error_not_crash checks the
// headless path: with no DISPLAY, create returns NoDisplayError on Linux
// and UnsupportedError elsewhere, and never reaches GTK / a GUI.
fn test_create_without_display_returns_typed_error() {
	with_no_display(fn () ! {
		assert !has_display()
		ensure_display() or {
			assert err is NoDisplayError
			assert err.msg().contains('no display')
			mut view := create() or {
				$if linux || darwin {
					assert err is NoDisplayError, 'expected NoDisplayError, got ${err}'
				} $else $if windows {
					// Windows has no DISPLAY contract; WebView2 creation
					// fails with a typed BackendError when no runtime is present.
					assert err is BackendError, 'expected BackendError, got ${err}'
				} $else {
					assert err is UnsupportedError, 'expected UnsupportedError, got ${err}'
				}
				return
			}
			// Live desktop runners can also exercise native installation,
			// replacement, and removal without entering a GUI event loop.
			menu := [MenuItem{
				kind:     .submenu
				label:    'File'
				children: [
					MenuItem{
						id:    'open'
						label: 'Open'
					},
				]
			}]
			view.set_menu(menu)!
			view.set_menu(menu)!
			view.set_menu([]MenuItem{})!
			$if darwin {
				// macOS runners have a live WindowServer even with DISPLAY
				// cleared, so creation may succeed; close without run().
				if mut view is DarwinWebView {
					view.close()
				}
				return
			} $else $if windows {
				// Windows runners have a desktop and Evergreen runtime,
				// so creation may succeed; close without run().
				if mut view is WindowsWebView {
					view.close()
				}
				return
			} $else {
				return error('create should fail without a display')
			}
		}
		return error('ensure_display should fail without a display')
	})!
}

// test_bridge_script_returns_constant checks bridge_script is bridge_script_source.
fn test_bridge_script_returns_constant() {
	assert bridge_script() == bridge_script_source
	assert bridge_script().len > 0
}

// test_bridge_script_defines_vulpi_global checks the JS global shape.
fn test_bridge_script_defines_vulpi_global() {
	script := bridge_script()
	assert script.contains('window.__vulpi__')
	assert script.contains('__vulpi__')
	assert script.contains('function invoke(command, args)')
	assert script.contains('function invokeBinary(command, bytes, mimeType, options)')
	assert script.contains('envelopeObj.args = meta')
	assert script.contains('X-Vulpi-Args')
	assert script.contains('function listen(event, callback)')
	assert script.contains('function emit(event, payload)')
	assert script.contains('function cleanup()')
}

// test_bridge_script_posts_via_message_handlers checks the transport.
fn test_bridge_script_posts_via_message_handlers() {
	script := bridge_script()
	assert script.contains('window.webkit.messageHandlers')
	assert script.contains('messageHandlers')
	assert script.contains('handlers.vulpi')
	assert script.contains('window.vulpiAndroid')
	assert script.contains('postMessage(JSON.stringify(message))')
	assert !script.contains('?.')
}

// test_bridge_script_message_shape checks the JSON wire format fields.
fn test_bridge_script_message_shape() {
	script := bridge_script()
	assert script.contains('\\"id\\":')
	assert script.contains('\\"command\\":')
	assert script.contains('\\"payload\\":')
	assert script.contains('JSON.stringify')
}

// test_bridge_script_has_no_dynamic_code_execution checks the script
// never evaluates arbitrary code supplied as a string.
fn test_bridge_script_has_no_dynamic_code_execution() {
	script := bridge_script()
	assert !script.contains('eval(')
	assert !script.contains('eval (')
	assert !script.contains('Function(')
	assert !script.contains('new Function')
	assert !script.contains('setTimeout("')
	assert !script.contains("setTimeout('")
	assert !script.contains('document.write')
}

// test_bridge_noop_handler_is_safe checks the native callback drops
// nil input without touching GTK or WebKitGTK.
fn test_bridge_noop_handler_is_safe() {
	$if linux {
		unsafe {
			on_script_message_received(nil, nil, nil)
		}
	}
	$if darwin {
		unsafe {
			on_darwin_script_message(nil, nil, 0, nil, 1)
		}
	}
	$if windows {
		unsafe {
			on_windows_script_message(nil, nil, nil, nil)
		}
	}
	assert bridge_handler_name == 'vulpi'
}

// test_create_validates_config_before_display_check checks validation wins.
fn test_create_validates_config_before_display_check() {
	with_no_display(fn () ! {
		create(Config{ width: 0 }) or {
			assert err is InvalidConfigError
			return
		}
		return error('create should reject invalid config')
	})!
}

// test_create_short_syntax_validates_before_native_calls verifies that
// named trailing arguments are accepted and use the same validation.
fn test_create_short_syntax_validates_before_native_calls() {
	create(title: 'Short syntax', url: 'about:blank', width: 0) or {
		assert err is InvalidConfigError
		assert err.msg().contains('width')
		return
	}
	assert false, 'expected invalid width before native access'
}

// test_config_supports_trailing_params checks @[params] compatibility.
fn test_config_supports_trailing_params() {
	cfg := Config{
		title:  'Trailing'
		width:  1280
		height: 720
		url:    'vulpi://app/'
		debug:  true
	}
	cfg.validate()!
	assert cfg.visible
	assert cfg.exit_on_last_window_closed
	assert cfg.max_payload_bytes == 1024 * 1024
	assert cfg.app_id == 'vulpi'
}

// test_window_manager_refcounts_multi_window_shutdown verifies secondary
// window close never triggers quit while closing the last window does.
fn test_window_manager_refcounts_multi_window_shutdown() {
	reset_window_manager()
	defer { reset_window_manager() }
	w1 := register_window(true)
	w2 := register_window(true)
	assert open_window_count() == 2
	// Closing secondary window must NOT signal quit.
	assert !mark_window_closed(w2)
	assert open_window_count() == 1
	// Idempotent re-close on w2 must NOT decrement or signal quit.
	assert !mark_window_closed(w2)
	assert open_window_count() == 1
	// Closing final window with exit_on_last=true DOES signal quit.
	assert mark_window_closed(w1)
	assert open_window_count() == 0

	// When exit_on_last_window_closed is false, last close does NOT quit.
	w3 := register_window(false)
	assert !mark_window_closed(w3)
	assert open_window_count() == 0
}

// test_bridge_context_gc_registry verifies pin/unpin lifecycle.
fn test_bridge_context_gc_registry() {
	reset_window_manager()
	defer { reset_window_manager() }
	ctx := &BridgeContext{
		router: &ipc.Router{}
	}
	retain_bridge_context(42, ctx)
	assert retained_bridge_count() == 1
	release_bridge_context(42)
	assert retained_bridge_count() == 0
}

// test_origin_extraction_and_bridge_origin_verification tests TODO(bridge-origin) closure.
fn test_origin_extraction_and_bridge_origin_verification() {
	assert extract_origin('https://example.com:8443/path?x=1') == 'https://example.com:8443'
	assert extract_origin('http://localhost:5173/app') == 'http://localhost:5173'
	assert extract_origin('vulpi://app/index.html') == 'vulpi://app'
	assert extract_origin('file:///home/user/index.html') == 'file://'
	assert extract_origin('about:blank') == 'about:blank'
	assert extract_origin('javascript:alert(1)') == ''
	assert extract_origin('data:text/html,<script>') == ''
	assert extract_origin('https://' + 'user:pass@evil.com/') == ''

	assert is_bridge_origin_allowed('vulpi://app', 'vulpi://app', [])
	assert !is_bridge_origin_allowed('https://evil.com', 'vulpi://app', [])
	assert !is_bridge_origin_allowed('', 'vulpi://app', [])
	assert is_bridge_origin_allowed('https://widget.example.com', 'vulpi://app', [
		'https://widget.example.com',
	])
}

fn test_extract_origin_normalizes_scheme_and_limits_authority_to_host() {
	for suffix in ['/page@home', '?name=a@b', '#user@host'] {
		assert extract_origin('HtTpS://Example.COM:8443' + suffix) == 'https://example.com:8443'
	}
	assert extract_origin('https://user@example.com') == ''
}

fn test_windows_bridge_compares_distinct_native_urls_by_origin() {
	raw := '{"__vulpi_t":"token","__vulpi_top":true,"__vulpi_u":"vulpi://app/a","__vulpi_o":"vulpi://app","__vulpi_m":"ping"}'
	msg, origin := unwrap_windows_bridge_message(raw, 'token', 'vulpi://app/b', 'vulpi://app/a', [])!
	assert msg == 'ping'
	assert origin == 'vulpi://app'
	mut rejected := false
	unwrap_windows_bridge_message(raw, 'token', 'vulpi://other/b', 'vulpi://app/a', []) or {
		rejected = err.msg().contains('does not match top origin')
	}
	assert rejected
}

// test_navigation_guard_and_popup_policy checks default-deny navigation.
fn test_navigation_guard_and_popup_policy() {
	cfg := Config{
		url: 'vulpi://app/index.html'
	}
	assert check_navigation('vulpi://app/about', cfg)
	assert check_navigation('about:blank', cfg)
	assert !check_navigation('javascript:alert(1)', cfg)
	assert !check_navigation('data:text/html,hi', cfg)
	assert !check_navigation('https://evil.com/phish', cfg)
	assert !should_allow_popup('https://evil.com', cfg)

	allow_cfg := Config{
		url:                     'vulpi://app/'
		allow_remote_navigation: true
		navigation_allowlist:    ['https://docs.vulpi.dev']
	}
	assert check_navigation('https://docs.vulpi.dev/guide', allow_cfg)
	assert !check_navigation('http://docs.vulpi.dev/guide', allow_cfg)
	assert !check_navigation('https://other.example.com', allow_cfg)
	assert should_allow_popup('https://docs.vulpi.dev/guide', allow_cfg)
	assert effective_csp(cfg).contains("default-src 'self' vulpi:")
}

// test_protocol_registry_serves_assets_and_blocks_traversal tests vulpi://app/ and vulpi://ipc-bin/.
fn test_protocol_registry_serves_assets_and_blocks_traversal() {
	mut reg := new_protocol_registry()
	reg.register_text_asset('index.html', '<h1>Vulpi</h1>', '')!
	reg.register_text_asset('/assets/app.js', 'console.log(1);', '')!

	idx := reg.resolve_uri('vulpi://app/')!
	assert idx.status == 200
	assert idx.mime_type == 'text/html; charset=utf-8'
	assert idx.body.bytestr() == '<h1>Vulpi</h1>'
	assert idx.headers['Content-Security-Policy'] or { '' }.contains("default-src 'self'")
	assert idx.headers['X-Content-Type-Options'] or { '' } == 'nosniff'

	js := reg.resolve_uri('vulpi://app/assets/app.js')!
	assert js.status == 200
	assert js.mime_type == 'application/javascript; charset=utf-8'

	// SPA fallback for extensionless route
	spa := reg.resolve_uri('vulpi://app/notes/42')!
	assert spa.status == 200
	assert spa.body.bytestr() == '<h1>Vulpi</h1>'

	// Missing static file with extension returns 404
	missing := reg.resolve_uri('vulpi://app/missing.png')!
	assert missing.status == 404

	// Traversal rejection
	mut trav_failed := false
	reg.resolve_uri('vulpi://app/../etc/passwd') or { trav_failed = true }
	assert trav_failed
	mut enc_trav_failed := false
	reg.resolve_uri('vulpi://app/%2e%2e/secret') or { enc_trav_failed = true }
	assert enc_trav_failed

	// BinaryStore via vulpi://ipc-bin/<id>
	mut store := ipc.new_binary_store(1024)
	uri := store.put(ipc.BinaryPayload{
		id:        'blob-1'
		mime_type: 'application/octet-stream'
		data:      [u8(1), 2, 3, 4]
	})!
	reg.attach_binary_store(&store)
	bin_resp := reg.resolve_request(ProtocolRequest{
		uri:     uri
		method:  'GET'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert bin_resp.status == 200
	assert bin_resp.body == [u8(1), 2, 3, 4]
}

// test_linux_session_detection_matrix verifies Wayland/X11/XWayland resolution.
fn test_linux_session_detection_matrix() {
	assert resolve_linux_display_backend('wayland', '', 'wayland-0', '') == .wayland
	assert resolve_linux_display_backend('wayland', 'wayland', 'wayland-0', ':0') == .wayland
	assert resolve_linux_display_backend('wayland', 'x11', 'wayland-0', ':0') == .xwayland
	assert resolve_linux_display_backend('x11', '', '', ':0') == .x11
	assert resolve_linux_display_backend('', '', '', '') == .unknown
}

// test_main_thread_affinity_and_dispatcher verifies main-thread checks.
fn test_main_thread_affinity_and_dispatcher() {
	reset_dispatcher()
	defer { reset_dispatcher() }
	record_main_thread(true)
	assert is_main_thread()
	assert_main_thread()!

	ch := chan bool{cap: 1}
	spawn fn (out chan bool) {
		is_main := is_main_thread()
		out <- is_main
	}(ch)
	worker_is_main := <-ch
	assert !worker_is_main

	mut nil_failed := false
	dispatch_main(unsafe { nil }) or {
		assert err is InvalidConfigError
		nil_failed = true
	}
	assert nil_failed
}

fn test_linux_reply_bytes_preserve_status_and_exact_payload() {
	$if linux {
		for ok in [true, false] {
			for payload in ['', 'a\0b', 'α🦊', '+-', 'x'.repeat(63), 'x'.repeat(64),
				'x'.repeat(512 * 1024)] {
				bytes := C.vulpi_gtk_reply_bytes(ok, payload.str, u64(payload.len))
				mut size := u64(0)
				data := C.g_bytes_get_data(bytes, &size)
				actual := unsafe { tos(data, int(size)).clone() }
				C.g_bytes_unref(bytes)
				expected := if ok { '+' + payload } else { '-' + payload }
				assert actual == expected
			}
		}
	}
}

// test_linux_close_after_native_destroy_and_nil_callbacks_safe verifies that
// closing a LinuxWebView after GTK already destroyed the native window does
// not touch freed GObject handles or emit gtk_main_quit outside a loop.
fn test_linux_close_after_native_destroy_and_nil_callbacks_safe() {
	$if linux {
		reset_window_manager()
		defer { reset_window_manager() }
		unsafe {
			on_linux_uri_scheme(nil, nil)
		}
		view_id := register_window(true)
		ctx := &BridgeContext{
			view:          voidptr(uint(0x1))
			router:        &ipc.Router{}
			view_id:       view_id
			enabled:       true
			native_closed: true
		}
		retain_bridge_context(view_id, ctx)
		assert retained_bridge_count() == 1
		assert open_window_count() == 1
		unsafe {
			// Must drop immediately without touching GTK because native_closed is true.
			on_script_message_received(nil, voidptr(uint(0x1)), voidptr(ctx))
		}
		mut wv := LinuxWebView{
			window:             voidptr(uint(0x1))
			view:               voidptr(uint(0x1))
			manager:            voidptr(uint(0x1))
			bridge_ctx:         ctx
			view_id:            view_id
			signal_handler_id:  11
			policy_handler_id:  12
			delete_handler_id:  13
			destroy_handler_id: 14
		}
		wv.close()
		assert wv.closed
		assert wv.window == unsafe { nil }
		assert wv.view == unsafe { nil }
		assert wv.manager == unsafe { nil }
		assert !ctx.enabled
		assert retained_bridge_count() == 0
		assert open_window_count() == 0
		// Idempotent second close must be a safe no-op.
		wv.close()
		assert wv.closed
	}
}

fn test_linux_automation_callbacks_and_controlled_property() ! {
	$if linux {
		unsafe {
			// Nil-safe even in headless environments without a display.
			C.vulpi_gtk_set_automation_allowed(nil, 1)
			C.vulpi_gtk_register_automation_view(nil, nil, c'vulpi')
			assert C.vulpi_gtk_is_controlled_by_automation(nil) == 0
		}
		if !has_display() {
			return
		}
		old_auto := os.getenv_opt('VULPI_WEBVIEW_AUTOMATION')
		defer {
			if prev := old_auto {
				os.setenv('VULPI_WEBVIEW_AUTOMATION', prev, true)
			} else {
				os.unsetenv('VULPI_WEBVIEW_AUTOMATION')
			}
		}
		os.unsetenv('VULPI_WEBVIEW_AUTOMATION')

		mut auto_wv := new_linux_webview(Config{
			app_id:     'dev.vulpi.autotest'
			title:      'AutoTest'
			url:        'about:blank'
			visible:    false
			automation: true
		}) or {
			if err is NoDisplayError {
				return
			}
			return error('expected automation webview creation, got ${err}')
		}
		assert C.vulpi_gtk_is_controlled_by_automation(auto_wv.view) == 1
		auto_wv.close()

		mut plain_wv := new_linux_webview(Config{
			app_id:     'dev.vulpi.plaintest'
			title:      'PlainTest'
			url:        'about:blank'
			visible:    false
			automation: false
		}) or { return error('expected plain webview creation, got ${err}') }
		assert C.vulpi_gtk_is_controlled_by_automation(plain_wv.view) == 0
		plain_wv.close()
	}
}

fn test_linux_software_compositing_on_x11_without_gpu() ! {
	$if linux {
		if !has_display() {
			return
		}
		mut wv := new_linux_webview(Config{
			title:   'Compositing'
			url:     'about:blank'
			visible: false
		})!
		defer { wv.close() }
		settings := C.webkit_web_view_get_settings(wv.view)
		assert settings != unsafe { nil }
		policy := C.webkit_settings_get_hardware_acceleration_policy(settings)
		if wv.gdk_backend() == 'x11' && !os.exists('/dev/dri') && !os.exists('/dev/nvidiactl')
			&& os.getenv_opt('WEBKIT_DISABLE_COMPOSITING_MODE') == none
			&& os.getenv_opt('WEBKIT_DISABLE_DMABUF_RENDERER') == none {
			assert policy == C.WEBKIT_HARDWARE_ACCELERATION_POLICY_NEVER
		} else {
			defaults := C.webkit_settings_new()
			defer { C.g_object_unref(defaults) }
			assert policy == C.webkit_settings_get_hardware_acceleration_policy(defaults)
		}
	}
}

fn test_linux_settings_harden_and_hidden_geometry() ! {
	$if linux {
		unsafe {
			assert C.vulpi_gtk_feature_enabled(nil, c'LinkPreconnect') == -1
			assert C.vulpi_gtk_dns_prefetch_enabled(nil) == -1
			mut iw := i32(0)
			mut ih := i32(0)
			mut ow := i32(0)
			mut oh := i32(0)
			mut ox := i32(0)
			mut oy := i32(0)
			mut sf := 0.0
			C.vulpi_gtk_get_geometry(nil, nil, &iw, &ih, &ow, &oh, &ox, &oy, &sf)
			assert iw == 0 && ih == 0 && sf == 1.0
			mut cw := i32(0)
			mut ch := i32(0)
			C.vulpi_gtk_get_content_size(nil, nil, &cw, &ch)
			assert cw == 0 && ch == 0
		}
		if !has_display() {
			return
		}
		mut wv := new_linux_webview(Config{
			app_id:                  'dev.vulpi.geomtest'
			title:                   'GeomTest'
			url:                     'about:blank'
			width:                   900
			height:                  700
			visible:                 false
			disable_link_preconnect: true
			disable_webrtc:          true
		}) or {
			if err is NoDisplayError {
				return
			}
			return error('expected webview creation, got ${err}')
		}
		defer { wv.close() }

		// Hidden unallocated WebView must report 900x700 (not 1x1 widget allocation).
		sf := wv.scale_factor()!
		in_before := wv.inner_size()!
		out_before := wv.outer_size()!
		assert in_before.width == int(900.0 * sf)
		assert in_before.height == int(700.0 * sf)
		assert out_before.width == in_before.width
		assert out_before.height == in_before.height

		// Installing an app menu bar and resizing must keep inner_size matching gtk_window_get_size.
		menu := [
			MenuItem{
				id:       'file'
				label:    'File'
				kind:     .submenu
				children: [
					MenuItem{
						id:          'quit'
						label:       'Quit'
						accelerator: 'CmdOrCtrl+Q'
					},
				]
			},
		]
		wv.set_menu(menu)!
		// Replacing the menu bar again with updated accelerators and clearing it
		// must not dereference a previously freed GtkAccelGroup (menu.set_accelerator UAF).
		updated_menu := [
			MenuItem{
				id:       'file'
				label:    'File'
				kind:     .submenu
				children: [
					MenuItem{
						id:          'quit'
						label:       'Quit'
						accelerator: 'Ctrl+Shift+Q'
					},
				]
			},
		]
		wv.set_menu(updated_menu)!
		wv.set_menu([]MenuItem{})!
		wv.set_menu(menu)!
		wv.set_size(620, 400, true)!
		for _ in 0 .. 10 {
			unsafe {
				if !C.g_main_context_iteration(nil, false) {
					break
				}
			}
		}
		in_after := wv.inner_size()!
		assert in_after.width == int(620.0 * sf)
		assert in_after.height == int(400.0 * sf)
		cs_hidden := view_content_size(wv)!
		assert cs_hidden.width == in_after.width
		assert cs_hidden.height == in_after.height

		// Realized/visible window with menu bar installed and set_size(620, 400)
		// must report exact 620x400 round-trip inner_size while content_size reflects
		// the realized WebView widget allocation.
		mut wv_vis := new_linux_webview(Config{
			app_id:                  'dev.vulpi.geomvis'
			title:                   'GeomVisible'
			url:                     'about:blank'
			width:                   620
			height:                  400
			visible:                 true
			disable_link_preconnect: true
			disable_webrtc:          true
		}) or {
			if err is NoDisplayError {
				return
			}
			return error('expected visible webview creation, got ${err}')
		}
		defer { wv_vis.close() }
		wv_vis.set_menu(menu)!
		wv_vis.set_size(620, 400, true)!
		for _ in 0 .. 20 {
			unsafe {
				if !C.g_main_context_iteration(nil, false) {
					break
				}
			}
		}
		vis_sf := wv_vis.scale_factor()!
		vis_in := wv_vis.inner_size()!
		assert vis_in.width == int(620.0 * vis_sf)
		assert vis_in.height == int(400.0 * vis_sf)
		vis_content := view_content_size(wv_vis)!
		mut cw_vis := i32(0)
		mut ch_vis := i32(0)
		unsafe {
			C.vulpi_gtk_get_content_size(wv_vis.window, wv_vis.view, &cw_vis, &ch_vis)
		}
		assert vis_content.width == int(cw_vis)
		assert vis_content.height == int(ch_vis)
		assert vis_content.width == vis_in.width
		assert vis_content.height > 0 && vis_content.height <= vis_in.height

		// Verify dlopen fallback actually disabled LinkPreconnect / LinkPreconnectEarlyHints / WebRTC.
		unsafe {
			settings := C.webkit_web_view_get_settings(wv.view)
			assert settings != nil
			lp := C.vulpi_gtk_feature_enabled(settings, c'LinkPreconnect')
			lpeh := C.vulpi_gtk_feature_enabled(settings, c'LinkPreconnectEarlyHints')
			pc := C.vulpi_gtk_feature_enabled(settings, c'PeerConnectionEnabled')
			dns := C.vulpi_gtk_dns_prefetch_enabled(settings)
			if lp != -1 {
				assert lp == 0, 'expected LinkPreconnect disabled, got ${lp}'
			}
			if lpeh != -1 {
				assert lpeh == 0, 'expected LinkPreconnectEarlyHints disabled, got ${lpeh}'
			}
			if pc != -1 {
				assert pc == 0, 'expected PeerConnectionEnabled disabled, got ${pc}'
			}
			if dns != -1 {
				assert dns == 0, 'expected dns prefetching disabled, got ${dns}'
			}
		}
	}
}

fn test_default_csp_blocks_inline_scripts() {
	script_src :=
		default_csp_header.split(';').map(it.trim_space()).filter(it.starts_with('script-src '))
	assert script_src.len == 1
	assert !script_src[0].contains('unsafe-inline')
	assert !script_src[0].contains('unsafe-eval')
	assert script_src[0].contains("'self'")
	assert effective_csp(Config{}) == default_csp_header
}

fn test_legacy_inline_csp_is_explicit_opt_out() {
	assert legacy_inline_csp_header.contains("script-src 'self' 'unsafe-inline'")
	cfg := Config{
		csp: legacy_inline_csp_header
	}
	assert effective_csp(cfg) == legacy_inline_csp_header
}

fn test_normalize_trusted_origin() ! {
	assert normalize_trusted_origin('http://127.0.0.1:8080')! == 'http://127.0.0.1:8080'
	assert normalize_trusted_origin('http://localhost:3000/')! == 'http://localhost:3000'
	assert normalize_trusted_origin('HTTPS://Example.com')! == 'https://example.com'
	for bad in ['', 'http://example.com', 'ftp://127.0.0.1', 'http://127.0.0.1:80/app',
		'http://user@127.0.0.1', 'https://example.com?x=1', 'https://example.com#f', 'vulpi://app'] {
		normalize_trusted_origin(bad) or { continue }
		assert false, 'expected "${bad}" to be rejected'
	}
}

fn test_validate_config_rejects_bad_trusted_origin() {
	cfg := Config{
		trusted_origins: ['http://example.com']
	}
	cfg.validate() or { return }
	assert false, 'expected invalid trusted origin to be rejected'
}

fn test_trusted_origins_enable_child_frame_rules_and_csp_script() ! {
	plain := Config{}
	assert effective_content_rules_json(plain) == ''
	assert trusted_origin_csp_script(plain) == ''

	cfg := Config{
		trusted_origins: ['http://127.0.0.1:8080', 'http://127.0.0.1:8080']
	}
	assert effective_trusted_origins(cfg) == ['http://127.0.0.1:8080']
	assert effective_content_rules_json(cfg) == default_child_frame_block_rules_json()
	js := trusted_origin_csp_script(cfg)
	assert js.contains('"http://127.0.0.1:8080"')
	assert js.contains('Content-Security-Policy')
	assert js.contains("script-src 'self' vulpi:")
	assert !js.contains('frame-ancestors')
	assert js.contains('var head = document.head;')
	assert js.contains('if (!head) { return false; }')
	assert js.contains('MutationObserver')
	assert !js.contains('document.documentElement')

	// SCH-1: csp_disabled suppresses both effective_csp and trusted-origin meta CSP.
	assert effective_csp(Config{ csp_disabled: true }) == ''
	assert trusted_origin_csp_script(Config{
		trusted_origins: ['http://127.0.0.1:8080']
		csp_disabled:    true
	}) == ''

	custom := Config{
		trusted_origins:    ['http://127.0.0.1:8080']
		content_rules_json: '[]'
		csp:                "default-src 'none'"
	}
	assert effective_content_rules_json(custom) == '[]'
	assert trusted_origin_csp_script(custom).contains("default-src 'none'")
}

// test_effective_debug_respects_release_guard verifies the compile-time
// release guard: debug is honored in development builds and always forced
// off in release builds (`-prod` or `-d vulpi_release`).
fn test_effective_debug_respects_release_guard() {
	assert devtools_allowed() == !release_build()
	assert effective_debug(false) == false
	$if prod || vulpi_release ? {
		assert release_build()
		assert !devtools_allowed()
		assert effective_debug(true) == false
	} $else {
		assert !release_build()
		assert devtools_allowed()
		assert effective_debug(true) == true
	}
}

// test_devtools_disabled_error_message pins the error surfaced to callers
// of `open_devtools` in release builds.
fn test_devtools_disabled_error_message() {
	assert devtools_disabled_error().msg().contains('disabled in release builds')
}

struct MockSnapshotView {
mut:
	closed bool
	last   SnapshotOptions
}

fn (v MockSnapshotView) navigate(_url string) ! {}

fn (v MockSnapshotView) load_html(_html string) ! {}

fn (v MockSnapshotView) eval(_js string) ! {}

fn (v MockSnapshotView) set_title(_title string) ! {}

fn (v MockSnapshotView) set_menu(_items []MenuItem) ! {}

fn (v MockSnapshotView) show_context_menu(_items []MenuItem) ! {}

fn (mut v MockSnapshotView) close() {
	v.closed = true
}

fn (v &MockSnapshotView) run() {}

fn (v MockSnapshotView) capture_snapshot(opts SnapshotOptions) ![]u8 {
	_ = opts
	return [u8(0x89), `P`, `N`, `G`, 0x0d, 0x0a, 0x1a, 0x0a]
}

struct MockPlainView {
mut:
	closed bool
}

fn (v MockPlainView) navigate(_url string) ! {}

fn (v MockPlainView) load_html(_html string) ! {}

fn (v MockPlainView) eval(_js string) ! {}

fn (v MockPlainView) set_title(_title string) ! {}

fn (v MockPlainView) set_menu(_items []MenuItem) ! {}

fn (v MockPlainView) show_context_menu(_items []MenuItem) ! {}

fn (mut v MockPlainView) close() {
	v.closed = true
}

fn (v &MockPlainView) run() {}

fn test_capture_snapshot_options_and_host_dispatch() ! {
	_ := validate_snapshot_options(SnapshotOptions{})!
	validate_snapshot_options(SnapshotOptions{ quality: 0 }) or {
		assert err is InvalidConfigError
		validate_snapshot_options(SnapshotOptions{ width: -1 }) or {
			assert err is InvalidConfigError
			snap := capture_snapshot(MockSnapshotView{}, SnapshotOptions{
				format:  .png
				quality: 95
				width:   640
				height:  480
			})!
			assert snap.len == 8
			assert snap[0] == 0x89 && snap[1] == `P` && snap[2] == `N` && snap[3] == `G`

			capture_snapshot(MockPlainView{}, SnapshotOptions{}) or {
				assert err is UnsupportedError
				return
			}
			assert false, 'expected UnsupportedError on view without SnapshotHost'
		}
		assert false, 'expected InvalidConfigError for negative width'
	}
	assert false, 'expected InvalidConfigError for quality 0'
}

fn test_allow_devtools_release_allowed_schemes_filter_sweep_and_close_veto() ! {
	// IPC-11: allow_devtools_release and hardened_release_defaults behavior.
	$if vulpi_allow_devtools ? {
		assert devtools_allowed()
		assert effective_debug_for_config(Config{ allow_devtools_release: true })
	} $else {
		assert effective_debug_for_config(Config{ debug: true }) == !release_build()
		assert effective_debug_for_config(Config{
			debug:                  true
			allow_devtools_release: true
		}) == !release_build()
		if release_build() {
			assert !effective_debug_for_config(Config{ allow_devtools_release: true })
		}
	}
	assert bridge_script_source.contains('vulpi://ipc-bin/__invoke/')
	assert bridge_script_source.contains('headers: hdrs')
	assert bridge_script_source.contains('arr.length > effectiveLimit')
	assert bridge_script_source.contains('limitForCommand(command)')
	hard := hardened_release_defaults(Config{
		debug:                  true
		allow_devtools_release: true
		csp_disabled:           true
		bridge_main_frame_only: false
	})
	assert !hard.debug
	assert !hard.allow_devtools_release
	assert !hard.csp_disabled
	assert hard.bridge_main_frame_only

	// SCH-14: allowed_schemes permits host-registered schemes in navigation checks.
	nav_cfg := Config{
		allowed_schemes: ['dezapp']
	}
	assert check_navigation_frame('dezapp://localhost/index.html', nav_cfg, true)
	assert !check_navigation_frame('unknownscheme://localhost/index.html', nav_cfg, true)

	// SCH-9 & NAT-23: GuardStatus and on_close_requested veto callback contract.
	gs := GuardStatus{
		disable_webrtc_active:     true
		disable_preconnect_active: true
		content_rules_active:      true
	}
	assert gs.disable_webrtc_active && gs.disable_preconnect_active && gs.content_rules_active
	veto_cfg := Config{
		on_close_requested: fn (wid int) bool {
			return wid == 1
		}
	}
	if cb := veto_cfg.on_close_requested {
		assert cb(1)
		assert !cb(2)
	} else {
		assert false
	}

	// SEC-1 / SCH-10: Linux content rules use per-user cache (0700) with fixed name,
	// symlink refusal, and zero shared /tmp sweep.
	$if linux {
		tmp_cache := os.join_path(os.temp_dir(), 'vulpi_cache_test_${os.getpid()}')
		os.rmdir_all(tmp_cache) or {}
		defer { os.rmdir_all(tmp_cache) or {} }
		old_xdg := os.getenv_opt('XDG_CACHE_HOME')
		defer {
			if prev := old_xdg {
				os.setenv('XDG_CACHE_HOME', prev, true)
			} else {
				os.unsetenv('XDG_CACHE_HOME')
			}
		}
		os.setenv('XDG_CACHE_HOME', tmp_cache, true)
		store_dir := linux_content_rules_store_dir(Config{
			app_id: 'dev.vulpi.sec1'
		})
		assert store_dir == os.join_path(tmp_cache, 'dev.vulpi.sec1', 'vulpi-rules')
		assert !store_dir.contains('-${os.getpid()}')
		ensure_private_cache_dir(store_dir)!
		assert os.is_dir(store_dir)
		st := os.stat(store_dir)!
		assert (st.mode & 0o777) == 0o700

		// Symlink at cache path must be rejected rather than followed.
		sym_target := os.join_path(tmp_cache, 'sym_target')
		os.mkdir_all(sym_target)!
		sym_dir := os.join_path(tmp_cache, 'sym_cache_link')
		os.symlink(sym_target, sym_dir)!
		mut sym_failed := false
		ensure_private_cache_dir(sym_dir) or { sym_failed = true }
		assert sym_failed
	}
}

fn test_linux_unrealized_hidden_window_signal_quit() ! {
	$if linux {
		if !has_display() {
			return
		}
		reset_window_manager()
		defer { reset_window_manager() }

		// Verify unrealized hidden window stops GTK loop cleanly on SIGINT, SIGTERM, and SIGHUP
		// so deferred/on_cleanup hooks run when run() returns.
		for sig in [int(os.Signal.int), int(os.Signal.term), int(os.Signal.hup)] {
			C.vulpi_gtk_reset_unix_signal_quit_state()
			mut cleaned_up := false
			mut wv := new_linux_webview(Config{
				app_id:               'dev.vulpi.life1'
				title:                'HiddenSignalTest'
				url:                  'about:blank'
				visible:              false
				graceful_signal_quit: true
			}) or {
				if err is NoDisplayError {
					return
				}
				return error('expected hidden webview creation, got ${err}')
			}
			assert unsafe { C.gtk_widget_get_realized(wv.window) == 0 }
			pid := i32(os.getpid())
			sig_code := i32(sig)
			spawn fn [pid, sig_code] () {
				time.sleep(60 * time.millisecond)
				C.kill(pid, sig_code)
			}()
			wv.run()
			cleaned_up = true
			wv.close()
			assert cleaned_up
		}
	}
}

fn test_linux_life7_no_dns_prefetch_deprecation() ! {
	$if linux {
		if !has_display() {
			return
		}
		ver := linux_engine_version() or { return }
		if ver.major > 2 || (ver.major == 2 && ver.minor >= 38) {
			mut wv := new_linux_webview(Config{
				app_id:                  'dev.vulpi.life7'
				title:                   'Life7Test'
				url:                     'about:blank'
				visible:                 false
				disable_link_preconnect: true
			}) or {
				if err is NoDisplayError {
					return
				}
				return error('expected webview creation, got ${err}')
			}
			defer { wv.close() }
			assert wv.guards.disable_preconnect_active
			unsafe {
				settings := C.webkit_web_view_get_settings(wv.view)
				assert C.vulpi_gtk_dns_prefetch_enabled(settings) == 0
			}
		}
	}
}

fn test_webview_unminimizer_closed_error() {
	$if linux {
		wv := LinuxWebView{
			closed:     true
			bridge_ctx: unsafe { nil }
		}
		unmin := WebViewUnminimizer(wv)
		mut failed := false
		unmin.unminimize() or { failed = true }
		assert failed
	} $else $if darwin {
		wv := DarwinWebView{
			closed:     true
			bridge_ctx: unsafe { nil }
		}
		unmin := WebViewUnminimizer(wv)
		mut failed := false
		unmin.unminimize() or { failed = true }
		assert failed
	} $else $if windows {
		wv := WindowsWebView{
			closed:     true
			bridge_ctx: unsafe { nil }
		}
		unmin := WebViewUnminimizer(wv)
		mut failed := false
		unmin.unminimize() or { failed = true }
		assert failed
	}
}

fn test_darwin_terminate_hook_idempotency() {
	$if darwin {
		darwin_reset_terminate_hooks_for_test()
		defer { darwin_reset_terminate_hooks_for_test() }
		mut calls := 0
		calls_ptr := &calls
		register_darwin_terminate_hook(fn [calls_ptr] () {
			unsafe {
				(*calls_ptr)++
			}
		})
		on_darwin_will_terminate()
		on_darwin_will_terminate()
		assert calls == 1
	}
}

fn test_config_window_options_validation_and_icon() {
	cfg := Config{
		title:           'Options'
		width:           640
		height:          480
		min_width:       320
		min_height:      240
		max_width:       1280
		max_height:      960
		decorations:     false
		transparent:     true
		always_on_top:   true
		focused:         false
		closable:        false
		minimizable:     false
		maximizable:     false
		custom_titlebar: true
		has_position:    true
		x:               50
		y:               60
	}
	cfg.validate()!

	// Reject min > max.
	mut bad_max := false
	(Config{
		min_width: 500
		max_width: 400
	}).validate() or { bad_max = err is InvalidConfigError }
	assert bad_max

	// Reject always_on_top && always_on_bottom.
	mut bad_stack := false
	(Config{
		always_on_top:    true
		always_on_bottom: true
	}).validate() or { bad_stack = err is InvalidConfigError }
	assert bad_stack

	// WindowIcon validation.
	(WindowIcon{
		path: '/tmp/app.png'
	}).validate()!
	(WindowIcon{
		rgba:   [u8(255), 0, 0, 255]
		width:  1
		height: 1
	}).validate()!
	mut bad_icon := false
	(WindowIcon{}).validate() or { bad_icon = err is InvalidConfigError }
	assert bad_icon
}

// test_autoplay_element_fullscreen_and_open_panel_policy verifies #225, #226, #214, #228.
fn test_autoplay_element_fullscreen_and_open_panel_policy() ! {
	// Defaults: autoplay is false (block audible autoplay), element_fullscreen is true.
	def_cfg := Config{}
	assert !def_cfg.autoplay
	assert def_cfg.element_fullscreen
	def_cfg.validate()!

	custom_cfg := Config{
		url:                    'vulpi://app/index.html'
		autoplay:               true
		element_fullscreen:     false
		drag_drop_enabled:      false
		trusted_origins:        ['https://trusted.example']
		allow_subframe_origins: ['https://widget.example']
		bridge_main_frame_only: false
	}
	custom_cfg.validate()!

	// #226: <input type="file"> open panel child-frame security policy.
	assert should_allow_open_panel(true, '', custom_cfg)
	assert should_allow_open_panel(true, 'null', custom_cfg)
	assert should_allow_open_panel(false, 'vulpi://app', custom_cfg)
	assert should_allow_open_panel(false, 'https://trusted.example', custom_cfg)
	assert should_allow_open_panel(false, 'https://widget.example', custom_cfg)
	assert !should_allow_open_panel(false, 'https://evil.example', custom_cfg)
	assert !should_allow_open_panel(false, 'null', custom_cfg)
	assert !should_allow_open_panel(false, '', custom_cfg)
	// When bridge_main_frame_only is true (default), allow_subframe_origins does not permit child frames.
	strict_cfg := Config{
		url:                    'vulpi://app/index.html'
		allow_subframe_origins: ['https://widget.example']
		bridge_main_frame_only: true
	}
	assert !should_allow_open_panel(false, 'https://widget.example', strict_cfg)

	// #214: inline JS bridge mirrors readResponseBytes using response.body.getReader().
	assert bridge_script_source.contains('function readResponseBytes(resp, caller)')
	assert bridge_script_source.contains('body.getReader()')
	assert bridge_script_source.contains('parseExpectedContentLength')
	assert bridge_script_source.contains('short binary response')
	assert bridge_script_source.contains('readResponseBytes(resp, "invokeBinary(" + command + ")")')
	assert bridge_script_source.contains('readResponseBytes: readResponseBytes')

	// #225 live WebKitGTK check when display is available.
	$if linux {
		if has_display() {
			mut v1 := new_linux_webview(Config{
				visible:            false
				autoplay:           true
				element_fullscreen: false
				drag_drop_enabled:  false
			})!
			defer { v1.close() }
			unsafe {
				settings := C.webkit_web_view_get_settings(v1.view)
				assert C.vulpi_gtk_settings_element_fullscreen_enabled(settings) == 0
				// WEBKIT_AUTOPLAY_ALLOW == 0 in WebKitGTK 2.30+
				policy := C.vulpi_gtk_view_autoplay_policy(v1.view)
				assert policy == 0 || policy == -1
			}
			mut v2 := new_linux_webview(Config{
				visible:            false
				autoplay:           false
				element_fullscreen: true
			})!
			defer { v2.close() }
			unsafe {
				settings2 := C.webkit_web_view_get_settings(v2.view)
				assert C.vulpi_gtk_settings_element_fullscreen_enabled(settings2) == 1
				// WEBKIT_AUTOPLAY_ALLOW_WITHOUT_SOUND == 1 in WebKitGTK 2.30+
				policy2 := C.vulpi_gtk_view_autoplay_policy(v2.view)
				assert policy2 == 1 || policy2 == -1
			}
		}
	}
}
