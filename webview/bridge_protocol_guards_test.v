module webview

import os

fn test_life2_and_life6_config_fields_and_error_event_scripts() ! {
	mut ready_calls := 0
	mut ready_ptr := &ready_calls
	mut err_calls := 0
	mut err_ptr := &err_calls
	mut term_calls := 0
	mut term_ptr := &term_calls
	mut rules_calls := 0
	mut rules_ptr := &rules_calls

	cfg := Config{
		url:                       'vulpi://app/index.html'
		visible:                   false
		show_fallback_timeout_ms:  5000
		exit_on_dbus_close:        false
		on_webview_ready:          fn [mut ready_ptr] (_wid int, _view voidptr) {
			unsafe {
				(*ready_ptr)++
			}
		}
		on_page_load_error:        fn [mut err_ptr] (_wid int, _ev PageLoadErrorEvent) {
			unsafe {
				(*err_ptr)++
			}
		}
		on_web_process_terminated: fn [mut term_ptr] (_wid int, _ev WebProcessTerminatedEvent) {
			unsafe {
				(*term_ptr)++
			}
		}
		on_content_rules_compiled: fn [mut rules_ptr] (_wid int, _ok bool, _msg string) {
			unsafe {
				(*rules_ptr)++
			}
		}
	}
	cfg.validate()!
	assert cfg.show_fallback_timeout_ms == 5000
	assert !cfg.exit_on_dbus_close

	if cb := cfg.on_webview_ready {
		cb(1, unsafe { nil })
	}
	if cb := cfg.on_page_load_error {
		cb(1, PageLoadErrorEvent{
			url:           'http://127.0.0.1:9999'
			error_message: 'connection refused'
			provisional:   true
		})
	}
	if cb := cfg.on_web_process_terminated {
		cb(1, WebProcessTerminatedEvent{
			reason: 'crashed'
		})
	}
	if cb := cfg.on_content_rules_compiled {
		cb(1, true, '')
	}
	assert ready_calls == 1
	assert err_calls == 1
	assert term_calls == 1
	assert rules_calls == 1

	// Negative fallback timeout fails config validation.
	Config{
		show_fallback_timeout_ms: -1
	}.validate() or {
		assert err is InvalidConfigError
		// Verify emitted event script serialization.
		err_js := bridge_page_load_error_script(PageLoadErrorEvent{
			url:           'http://localhost:1420'
			error_message: 'connection refused'
			provisional:   true
		})
		assert err_js.contains('window.__vulpi__.emit("webview:load_failed"')
		assert err_js.contains('connection refused')

		term_js := bridge_web_process_terminated_script(WebProcessTerminatedEvent{
			reason: 'exceeded_memory'
		})
		assert term_js.contains('window.__vulpi__.emit("webview:process_terminated"')
		assert term_js.contains('exceeded_memory')

		rules_js := bridge_content_rules_status_script(ContentRulesStatusEvent{
			ok:            false
			error_message: 'invalid regex'
		})
		assert rules_js.contains('window.__vulpi__.emit("webview:content_rules_status"')
		assert rules_js.contains('invalid regex')
		return
	}
	assert false
}

fn test_dev7_and_sec2_env_gates_for_debug_vs_release() {
	base_cfg := Config{}
	// Debug build honors VULPI_DEVTOOLS=1; release build ignores it.
	assert effective_debug_for_config_with_env(base_cfg, false, true, '1')
	assert effective_debug_for_config_with_env(base_cfg, false, true, 'true')
	assert !effective_debug_for_config_with_env(base_cfg, false, true, '')
	assert !effective_debug_for_config_with_env(base_cfg, true, true, '1')
	assert !effective_debug_for_config_with_env(Config{ debug: true }, true, false, '1')
	assert effective_debug_for_config_with_env(Config{ allow_devtools_release: true },
		true, true, '')

	// SEC-2: automation_enabled rejects env var and Config.automation when gated off.
	assert !automation_enabled_with_gate(Config{ automation: true }, false, '1')
	assert automation_enabled_with_gate(Config{ automation: true }, true, '')
	assert automation_enabled_with_gate(Config{}, true, '1')

	old_dt := os.getenv('VULPI_DEVTOOLS')
	defer {
		if old_dt == '' {
			os.unsetenv('VULPI_DEVTOOLS')
		} else {
			os.setenv('VULPI_DEVTOOLS', old_dt, true)
		}
	}
	os.setenv('VULPI_DEVTOOLS', '1', true)
	assert devtools_env_requested()
	$if (prod || vulpi_release ?) && !vulpi_allow_devtools ? {
		assert !effective_debug_for_config(Config{})
		assert !effective_devtools_shortcut_enabled(Config{})
	} $else {
		assert effective_debug_for_config(Config{})
		assert effective_devtools_shortcut_enabled(Config{})
	}
	assert !effective_devtools_shortcut_enabled(Config{ devtools_shortcut_enabled: false })
}

fn test_bridge_script_ipc1_ipc4_ipc5_ipc6_ipc7_contracts() {
	src := bridge_script()
	// IPC-1: postMessage promise reply is awaited when available.
	assert src.contains('reply && typeof reply.then === "function"')
	// IPC-4: non-vulpi dev origins with frameToken use binary protocol, 404 throws without retrying,
	// and only explicit 501 not_binary_handler falls back.
	assert src.contains('X-Vulpi-Error-Code')
	assert src.contains('not_binary_handler')
	assert src.contains('vulpi: unknown binary command')
	assert src.contains('frameToken:')
	// IPC-5: \uXXXX escaping for non-ASCII X-Vulpi-Args header.
	assert src.contains('toAsciiJson')
	assert src.contains(r'[\u0080-\uffff]')
	// IPC-6: listenChannel auto-unsubscribes on end and error frames.
	assert src.contains('closeChannel();')
	// IPC-7: stopOnError defaults to false (`opts.stopOnError === true`).
	assert src.contains('var stopOnError = opts.stopOnError === true;')
}

fn test_web1_web2_content_rules_schemes_and_identifier() ! {
	cfg := Config{
		app_id:             'com.example.App'
		custom_schemes:     ['vulpi', 'dezapp', 'media']
		content_rules_json: default_child_frame_block_rules_json()
	}
	cfg.validate()!
	// WEB-1: vulpi and ipc-bin are never gated by default.
	schemes := effective_content_rules_schemes(cfg)
	assert schemes == ['dezapp', 'media']
	assert 'vulpi' !in schemes

	// Explicit opt-in can override gated schemes.
	explicit := Config{
		custom_schemes:        ['dezapp', 'media']
		content_rules_schemes: ['media']
	}
	assert effective_content_rules_schemes(explicit) == ['media']

	// WEB-2: deterministic per-app identifier unless explicitly overridden.
	assert effective_content_rules_identifier(cfg) == 'com.example.App-rules'
	assert effective_content_rules_identifier(Config{
		app_id:                   'com.example.App'
		content_rules_identifier: 'custom-rules-v1'
	}) == 'custom-rules-v1'
}

fn test_web12_navigation_decision_context_phase_and_frame_kind() {
	mut seen := []string{}
	mut seen_ptr := &seen
	cfg := Config{
		url:                       'vulpi://app/index.html'
		custom_schemes:            ['dezapp']
		navigation_context_filter: fn [mut seen_ptr] (ctx NavigationDecisionContext) bool {
			unsafe {
				*seen_ptr << '${ctx.phase}:${ctx.frame_kind}:${ctx.target_url}'
			}
			if ctx.frame_kind == .sub_frame && ctx.target_url.starts_with('vulpi://app') {
				return false
			}
			return true
		}
	}
	assert navigation_context_decision(NavigationDecisionContext{
		target_url: 'vulpi://app/index.html'
		phase:      .request
		frame_kind: .main_frame
	}, cfg) == .allow

	assert navigation_context_decision(NavigationDecisionContext{
		target_url: 'vulpi://app/index.html'
		phase:      .response
		frame_kind: .sub_frame
	}, cfg) == .deny

	assert navigation_context_decision(NavigationDecisionContext{
		target_url: 'dezapp://localhost/index.html'
		phase:      .request
		frame_kind: .unknown
	}, cfg) == .allow

	assert seen == [
		'request:main_frame:vulpi://app/index.html',
		'response:sub_frame:vulpi://app/index.html',
		'request:unknown:dezapp://localhost/index.html',
	]
}
