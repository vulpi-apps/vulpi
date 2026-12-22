module runtime

import os
import vulpi.webview

fn reset_protocol_registry_defaults_for_devtools_test() {
	mut reg := webview.default_protocol_registry()
	reg.set_require_ipc_bin_origin(false)
	reg.set_ipc_bin_allowed_origins([]string{})
	reg.set_dev_origins([]string{})
	reg.set_cors_origin('')
	reg.set_ipc_bin_frame_token('')
}

@[heap]
struct DevtoolsCallbackState {
mut:
	ready_called    bool
	load_err_called bool
	term_called     bool
	rules_called    bool
}

fn test_devtools_env_and_lifecycle_config_wiring() {
	defer {
		reset_protocol_registry_defaults_for_devtools_test()
	}
	old_dt := os.getenv_opt('VULPI_DEVTOOLS') or { '' }
	had_dt := os.getenv_opt('VULPI_DEVTOOLS') != none
	os.setenv('VULPI_DEVTOOLS', '1', true)
	defer {
		if had_dt {
			os.setenv('VULPI_DEVTOOLS', old_dt, true)
		} else {
			os.unsetenv('VULPI_DEVTOOLS')
		}
	}

	mut state := &DevtoolsCallbackState{}

	b := new_webview_backend(WebviewBackendConfig{
		url:                       'vulpi://app/'
		debug:                     false
		show_fallback_timeout_ms:  750
		exit_on_dbus_close:        false
		devtools_shortcut_enabled: false
		content_rules_schemes:     ['https', 'vulpi']
		content_rules_identifier:  'org.vulpi.custom.rules'
		content_rules_store_dir:   '/tmp/vulpi-rules-test'
		on_webview_ready:          fn [mut state] (_wid int, _view voidptr) {
			state.ready_called = true
		}
		on_page_load_error:        fn [mut state] (_wid int, _ev webview.PageLoadErrorEvent) {
			state.load_err_called = true
		}
		on_web_process_terminated: fn [mut state] (_wid int, _ev webview.WebProcessTerminatedEvent) {
			state.term_called = true
		}
		on_content_rules_compiled: fn [mut state] (_wid int, _ok bool, _msg string) {
			state.rules_called = true
		}
	})!

	wv_cfg := b.build_webview_config('DevTools Test', 800, 600)
	// DEV-7: VULPI_DEVTOOLS=1 enables debug in non-release builds only.
	if webview.release_build() {
		assert !wv_cfg.debug
	} else {
		assert wv_cfg.debug
	}
	// LIFE-2, LIFE-5, LIFE-6, WEB-1..3, DESK-13 propagation.
	assert wv_cfg.show_fallback_timeout_ms == 750
	assert wv_cfg.exit_on_dbus_close == false
	assert wv_cfg.devtools_shortcut_enabled == false
	assert wv_cfg.content_rules_schemes == ['https', 'vulpi']
	assert wv_cfg.content_rules_identifier == 'org.vulpi.custom.rules'
	assert wv_cfg.content_rules_store_dir == '/tmp/vulpi-rules-test'
	assert wv_cfg.on_webview_ready != none
	assert wv_cfg.on_page_load_error != none
	assert wv_cfg.on_web_process_terminated != none
	assert wv_cfg.on_content_rules_compiled != none

	if cb := wv_cfg.on_webview_ready {
		cb(1, unsafe { nil })
	}
	if cb := wv_cfg.on_page_load_error {
		cb(1, webview.PageLoadErrorEvent{})
	}
	if cb := wv_cfg.on_web_process_terminated {
		cb(1, webview.WebProcessTerminatedEvent{})
	}
	if cb := wv_cfg.on_content_rules_compiled {
		cb(1, true, '')
	}
	assert state.ready_called
	assert state.load_err_called
	assert state.term_called
	assert state.rules_called
}

fn test_dev_origins_matching_active_dev_url_and_mismatch_exclusion() {
	defer {
		reset_protocol_registry_defaults_for_devtools_test()
	}
	manifest_json := '{
		"id": "com.example.devapp",
		"dev_url": "http://localhost:5173",
		"dev_origins": ["http://localhost:5173", "http://127.0.0.1:4173"],
		"allow": [
			{
				"window": "main",
				"command": "ipc.ping",
				"origins": ["vulpi://app"],
				"dev_origins": ["http://localhost:5173"]
			}
		]
	}'

	// Matching active dev_url in non-release mode grants the matching dev origin.
	b_match := new_webview_backend(WebviewBackendConfig{
		window_name:   'main'
		url:           'http://localhost:5173/index.html'
		dev_url:       'http://localhost:5173'
		manifest_json: manifest_json
	})!
	perms_match := b_match.permission_set()
	assert perms_match.check('ipc.ping', 'main', 'vulpi://app')
	if webview.release_build() {
		assert !perms_match.check('ipc.ping', 'main', 'http://localhost:5173')
	} else {
		assert perms_match.check('ipc.ping', 'main', 'http://localhost:5173')
		assert !perms_match.check('ipc.ping', 'main', 'http://127.0.0.1:4173')
	}

	// Production / mismatched active URL excludes dev_origins even when manifest sets dev_url.
	b_mismatch := new_webview_backend(WebviewBackendConfig{
		window_name:   'main'
		url:           'vulpi://app/index.html'
		dev_url:       'http://localhost:5173'
		manifest_json: manifest_json
	})!
	perms_mismatch := b_mismatch.permission_set()
	assert perms_mismatch.check('ipc.ping', 'main', 'vulpi://app')
	assert !perms_mismatch.check('ipc.ping', 'main', 'http://localhost:5173')
}
