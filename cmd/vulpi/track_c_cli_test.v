module main

import json2
import os
import time

// Acceptance test for #224: every field under `window`, `webview`, `security`,
// and `updater` in `schemas/v1/vulpi.config.schema.json` MUST have either a
// wired/CLI consumer or an explicit `.unimplemented` entry in `config_wiring_registry()`.
fn test_config_schema_fields_have_consumer_or_unimplemented_marker() ! {
	schema_raw := embedded_schema_json('config')!
	doc := json2.decode[json2.Any](schema_raw)!.as_map()
	root_props := (doc['properties'] or { return error('missing properties') }).as_map()
	defs := (doc[r'$defs'] or { return error('missing defs') }).as_map()

	mut registered := map[string]ConfigFieldSpec{}
	for spec in config_wiring_registry() {
		registered['${spec.section}.${spec.field}'] = spec
	}

	win_props := ((defs['windowOptions'] or { return error('missing windowOptions') }).as_map()['properties'] or {
		return error('missing windowOptions.properties')
	}).as_map()
	for k in win_props.keys() {
		assert 'window.${k}' in registered, 'schema field window.${k} has neither a consumer nor an explicit unimplemented marker'
	}

	for sec in ['webview', 'security', 'updater'] {
		sec_props := ((root_props[sec] or { return error('missing ${sec}') }).as_map()['properties'] or {
			return error('missing ${sec}.properties')
		}).as_map()
		for k in sec_props.keys() {
			assert '${sec}.${k}' in registered, 'schema field ${sec}.${k} has neither a consumer nor an explicit unimplemented marker'
		}
	}
}

fn test_config_wiring_audit_rejects_unwired_security_settings_and_generates_embed() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-config-wiring-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	// 1. Unimplemented security setting (`webview.incognito: true`) fails audit & `vulpi check`
	incog_proj := os.join_path(root, 'incog-proj')
	os.mkdir_all(incog_proj)!
	os.write_file(os.join_path(incog_proj, 'v.mod'), "Module {\n\tname: 'incog'\n\tversion: '0.1.0'\n}\n")!
	os.write_file(os.join_path(incog_proj, 'main.v'), 'module main\nimport vulpi.runtime\nfn main() { _ = runtime.AppConfig{} }\n')!
	os.write_file(os.join_path(incog_proj, 'vulpi.config.json'),
		'{"name":"incog","version":"0.1.0","webview":{"incognito":true}}')!
	incog_audit := audit_project_config_wiring(incog_proj, 'main.v')
	assert incog_audit.errors.any(it.contains('$.webview.incognito'))
	assert run_cli(['vulpi', 'check', incog_proj, '--allow-version-mismatch']) == 1
	assert run_cli(['vulpi', 'check', incog_proj, '--json', '--allow-version-mismatch']) == 1

	mut gen_err := ''
	generate_embedded_config_file(incog_proj, 'main.v') or { gen_err = err.msg() }
	assert gen_err.contains('$.webview.incognito')

	// 2. Non-security unimplemented setting produces warning (not error) while wired security settings generate `vulpi_config_gen.v`
	wired_proj := os.join_path(root, 'wired-proj')
	os.mkdir_all(wired_proj)!
	os.write_file(os.join_path(wired_proj, 'v.mod'), "Module {\n\tname: 'wired'\n\tversion: '0.2.0'\n}\n")!
	os.write_file(os.join_path(wired_proj, 'main.v'), 'module main\nimport vulpi.runtime\nfn main() { _ = runtime.AppConfig{} }\n')!
	wired_cfg := '{"name":"wired","version":"0.2.0","window":{"title":"Wired App","width":1200,"height":800,"transparent":true},"webview":{"strict_guards":true,"disable_webrtc":true,"disable_link_preconnect":true,"require_sandbox":true,"engine_policy":"refuse","csp":"default-src \'self\'"},"updater":{"active":true,"channel":"beta","endpoints":["https://updates.example.com/latest.json"]}}'
	os.write_file(os.join_path(wired_proj, 'vulpi.config.json'), wired_cfg)!

	wired_audit := audit_project_config_wiring(wired_proj, 'main.v')
	assert wired_audit.errors.len == 0, 'unexpected wiring errors: ${wired_audit.errors}'
	assert wired_audit.warnings.any(it.contains('$.window.transparent'))
	assert '$.webview.strict_guards' in wired_audit.configured_security_fields
	assert '$.webview.disable_webrtc' in wired_audit.configured_security_fields

	gen_path := generate_embedded_config_file(wired_proj, 'main.v')!
	assert gen_path == os.join_path(wired_proj, 'vulpi_config_gen.v')
	gen_src := os.read_file(gen_path)!
	assert gen_src.contains('import vulpi.runtime')
	assert gen_src.contains('runtime.register_embedded_config_json(vulpi_embedded_config_json())')
	assert gen_src.contains('strict_guards')

	// 3. Pure-V project (no vulpi.runtime import) skips config codegen when no security settings are configured,
	//    and fails loudly when security settings are configured without vulpi.runtime.
	pure_proj := os.join_path(root, 'pure-proj')
	os.mkdir_all(pure_proj)!
	os.write_file(os.join_path(pure_proj, 'v.mod'), "Module {\n\tname: 'pure'\n\tversion: '0.1.0'\n}\n")!
	os.write_file(os.join_path(pure_proj, 'main.v'), 'module main\nfn main() { println("ok") }\n')!
	os.write_file(os.join_path(pure_proj, 'vulpi.config.json'),
		'{"name":"pure","version":"0.1.0"}')!
	assert generate_embedded_config_file(pure_proj, 'main.v')! == ''
	assert !os.exists(os.join_path(pure_proj, 'vulpi_config_gen.v'))

	os.write_file(os.join_path(pure_proj, 'vulpi.config.json'),
		'{"name":"pure","version":"0.1.0","webview":{"strict_guards":true}}')!
	mut no_rt_err := ''
	generate_embedded_config_file(pure_proj, 'main.v') or { no_rt_err = err.msg() }
	assert no_rt_err.contains('vulpi.runtime is not linked')

	// 4. New bundle.deb, bundle.rpm, bundle.windows, and updater fields parse and validate against schema
	pkg_cfg_json := '{"app_id":"com.example.pkg","name":"pkg","version":"1.0.0","updater":{"active":true,"channel":"stable","endpoints":["https://updates.example.com/latest.json"],"auto_check":false},"bundle":{"emit_dpi_manifest":true,"deb":{"depends":["libnotify4"],"section":"net","priority":"optional"},"rpm":{"depends":["webkit2gtk4.1"],"release":"2"},"windows":{"sign_command":"osslsigncode sign {file}","digest_algorithm":"SHA256","timestamp_url":"https://timestamp.example.com","tsp":true}}}'
	assert validate_json_against_schema(pkg_cfg_json, 'config', 'vulpi.config.json').len == 0
	parsed := parse_vulpi_config_json(pkg_cfg_json, '', [])!
	assert parsed.updater.active == true
	assert parsed.updater.auto_check == false
	assert parsed.bundle.deb.depends == ['libnotify4']
	assert parsed.bundle.deb.section == 'net'
	assert parsed.bundle.rpm.release == '2'
	assert parsed.bundle.windows_sign.sign_command == 'osslsigncode sign {file}'
	assert parsed.bundle.windows_sign.tsp == true
}

fn test_vulpi_dev_before_dev_early_exit_timeout_and_signal_cleanup_no_crash() ! {
	$if windows {
		return
	}
	root := os.join_path(os.temp_dir(), 'vulpi-cli-dev-crash-221-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	// 1. Early exit of beforeDevCommand ("false") exits with status 1, no segfault, removes .vulpi/dev-url
	p1 := os.join_path(root, 'early-exit')
	os.mkdir_all(p1)!
	rc1 := run_dev_loop(DevPlan{
		project_dir:              p1
		project_name:             'early'
		dev_url:                  'http://127.0.0.1:19991'
		before_dev_cmd:           'false'
		before_dev_cmds:          ['false']
		dev_stop_timeout_ms:      200
		dev_url_ready_timeout_ms: 2000
		once:                     true
	}, false)
	assert rc1 == 1
	assert !os.exists(os.join_path(p1, '.vulpi', 'dev-url'))

	// 2. devUrl timeout before server opens port exits with status 1, stops beforeDevCommand, removes .vulpi/dev-url
	p2 := os.join_path(root, 'timeout')
	os.mkdir_all(p2)!
	rc2 := run_dev_loop(DevPlan{
		project_dir:              p2
		project_name:             'timeout'
		dev_url:                  'http://127.0.0.1:19992'
		before_dev_cmd:           'sleep 10'
		before_dev_cmds:          ['sleep 10']
		dev_stop_timeout_ms:      200
		dev_url_ready_timeout_ms: 250
		once:                     true
	}, false)
	assert rc2 == 1
	assert !os.exists(os.join_path(p2, '.vulpi', 'dev-url'))

	// 3. Interrupt (Ctrl+C / signal) while waiting for devUrl before app child exists exits cleanly and removes .vulpi/dev-url
	p3 := os.join_path(root, 'sigint')
	os.mkdir_all(p3)!
	sig_thread := spawn fn () {
		time.sleep(150 * time.millisecond)
		on_dev_signal_received(.int)
	}()
	rc3 := run_dev_loop(DevPlan{
		project_dir:              p3
		project_name:             'sigint'
		dev_url:                  'http://127.0.0.1:19993'
		before_dev_cmd:           'sleep 10'
		before_dev_cmds:          ['sleep 10']
		dev_stop_timeout_ms:      200
		dev_url_ready_timeout_ms: 5000
		once:                     true
	}, false)
	sig_thread.wait()
	assert rc3 == 0
	assert !os.exists(os.join_path(p3, '.vulpi', 'dev-url'))

	// 4. Idempotent double cleanup with nil child_st and running before_st
	mut child_st := DevManagedProcess{}
	mut before_st := DevManagedProcess{}
	marker4 := write_dev_url_marker(p3, 'http://127.0.0.1:19994')!
	assert os.is_file(marker4)
	mut sp := start_before_dev_command(p3, 'sleep 10')!
	before_st.attach(sp)
	cleanup_dev_state(p3, mut child_st, mut before_st, 200)
	cleanup_dev_state(p3, mut child_st, mut before_st, 200)
	assert !os.exists(marker4)
	assert !before_st.active && before_st.closed
}

fn test_dev_profile_embedded_assets_fallback_to_staged_resources_dist() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-dev-assets-223-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	proj := os.join_path(root, 'app')
	os.mkdir_all(os.join_path(proj, 'dist', 'assets'))!
	os.write_file(os.join_path(proj, 'dist', 'index.html'), '<h1>hello-dev</h1>')!
	os.write_file(os.join_path(proj, 'dist', 'assets', 'app.js'), 'console.log(1)')!

	out_rel := platform_binary_output('assetdemo', 'dev', host_is_windows())
	gen_path := generate_embedded_assets_file(proj, 'main.v', 'dist', out_rel)!
	gen_src := os.read_file(gen_path)!
	assert gen_src.contains(r'$if prod {')
	assert gen_src.contains('vulpi_read_dev_asset(')
	assert gen_src.contains('vulpi_load_embedded_assets()')
	// Release branch remains unchanged with $embed_file
	assert gen_src.contains(r"$embed_file('dist/index.html').to_bytes()")
	// Staged copy exists beside target/debug binary
	staged_idx := os.join_path(proj, 'target', 'debug', 'resources', 'dist', 'index.html')
	assert os.read_file(staged_idx)! == '<h1>hello-dev</h1>'
	// is_assets_gen_stale still detects deleted dist/ files cleanly
	assert !is_assets_gen_stale(proj)
	os.rmdir_all(os.join_path(proj, 'dist'))!
	assert is_assets_gen_stale(proj)
}
