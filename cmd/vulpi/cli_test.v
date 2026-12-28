module main

import net
import net.http
import os
import vulpi.bundler
import vulpi.updater

fn test_parse_args_defaults_to_help() {
	parsed := parse_args([]string{})!
	assert parsed.command == 'help'
	assert parsed.json == false
}

fn test_parse_args_doctor_json() {
	parsed := parse_args(['doctor', '--json'])!
	assert parsed.command == 'doctor'
	assert parsed.json == true
}

fn test_parse_args_json_before_command() {
	parsed := parse_args(['--json', 'doctor'])!
	assert parsed.command == 'doctor'
	assert parsed.json == true
}

fn test_parse_args_capabilities() {
	parsed := parse_args(['capabilities'])!
	assert parsed.command == 'capabilities'
	assert parsed.json == false
}

fn test_parse_args_help_flags() {
	assert parse_args(['--help'])!.command == 'help'
	assert parse_args(['-h'])!.command == 'help'
	assert parse_args(['help'])!.command == 'help'
}

fn test_parse_args_unknown_command() {
	parse_args(['bogus']) or {
		assert err.msg().contains('unknown command')
		return
	}
	assert false, 'expected unknown command error'
}

fn test_parse_args_unknown_flag() {
	parse_args(['doctor', '--bogus']) or {
		assert err.msg().contains('unknown flag')
		return
	}
	assert false, 'expected unknown flag error'
}

fn test_doctor_json_escapes_and_reports() {
	checks := [Check{
		name:   'v_version'
		ok:     true
		detail: 'V 0.5.3 "test"'
	}, Check{
		name:   'display'
		ok:     false
		detail: 'DISPLAY is not set'
	}]
	out := doctor_json(checks)
	assert out.contains('"command":"doctor"')
	assert out.contains('"ok":false')
	assert out.contains('\\"test\\"')
	assert doctor_ok(checks) == false
}

fn test_parse_args_build_dev_check() {
	assert parse_args(['build'])!.command == 'build'
	assert parse_args(['build'])!.path == '.'
	assert parse_args(['dev'])!.command == 'dev'
	assert parse_args(['check'])!.command == 'check'
	b := parse_args(['build', '/tmp/myapp', '--json'])!
	assert b.command == 'build' && b.json && b.path == '/tmp/myapp'
	d := parse_args(['--json', 'dev', 'examples/minimal'])!
	assert d.command == 'dev' && d.json && d.path == 'examples/minimal'
	c := parse_args(['check', '.'])!
	assert c.command == 'check' && !c.json && c.path == '.'
}

fn test_parse_args_extra_arg_rejected() {
	parse_args(['build', 'a', 'b']) or {
		assert err.msg().contains('unexpected argument')
		return
	}
	assert false, 'expected unexpected argument error'
}

fn test_parse_args_project_path_rejected_for_info() {
	parse_args(['info', 'somewhere']) or {
		assert err.msg().contains('unexpected argument')
		return
	}
	assert false, 'expected unexpected argument error'
}

fn test_vmod_and_sanitize_names() {
	assert parse_vmod_name("Module {\n\tname: 'my-app'\n\tversion: '0.1.0'\n}\n") == 'my-app'
	assert parse_vmod_name('Module {\n\tname: "cool_app"\n}\n') == 'cool_app'
	assert parse_vmod_name('Module {\n}\n') == ''
	assert sanitize_project_name('my-app') == 'my_app'
	assert sanitize_project_name('9lives') == 'app_9lives'
	assert sanitize_project_name('') == 'app'
	assert project_name_from("Module {\n\tname: 'vulpi.platform'\n}\n", '/tmp/x') == 'platform'
	assert project_name_from('', '/tmp/my-app') == 'my_app'
}

fn test_build_plan_json() {
	plan := make_build_plan('/tmp/myapp', 'myapp')
	expected_out := $if windows { 'target/release/myapp.exe' } $else { 'target/release/myapp' }
	expected_cmd := $if windows {
		['v', '-prod', '-d', 'vulpi_release', '-o', expected_out, '.']
	} $else $if macos {
		['v', '-prod', '-d', 'vulpi_release', '-cflags',
			'-Os -ffunction-sections -fdata-sections -flto=thin', '-ldflags', '-Wl,-dead_strip',
			'-o', expected_out, '.']
	} $else {
		['v', '-prod', '-d', 'vulpi_release', '-cflags',
			'-Os -ffunction-sections -fdata-sections -fno-lto', '-ldflags',
			'-Wl,--gc-sections,--no-export-dynamic,--as-needed', '-o', expected_out, '.']
	}
	assert plan.profile == 'release'
	assert plan.output == expected_out
	assert plan.build_cmd == expected_cmd
	out := build_plan_json(plan)
	assert out.contains('"command":"build"')
	assert out.contains('"project_name":"myapp"')
	assert out.contains('"profile":"release"')
	assert out.contains('"output":"${expected_out}"')
	assert out.contains('"build_cmd":${json_string_array(expected_cmd)}')
	assert build_result_json(plan, true, 0).contains('"ok":true')
}

fn test_dev_plan_json_is_plan_only() {
	plan := make_dev_plan('/tmp/myapp', 'myapp')
	expected_run := $if windows { 'target/release/myapp.exe' } $else { './target/release/myapp' }
	assert plan.run_cmd == [expected_run]
	out := dev_plan_json(plan)
	assert out.contains('"command":"dev"')
	assert out.contains('"plan_only":true')
	assert out.contains('"run_cmd":["${expected_run}"]')
}

fn test_check_plan_json() {
	plan := make_check_plan('/tmp/myapp', 'myapp')
	assert plan.fmt_cmd == ['v', 'fmt', '-verify', '.']
	assert plan.test_cmd == ['v', 'test', '.']
	out := check_plan_json(plan)
	assert out.contains('"command":"check"')
	assert out.contains('"fmt_cmd":["v","fmt","-verify","."]')
	assert out.contains('"test_cmd":["v","test","."]')
}

fn test_has_main_entry() {
	assert has_main_entry(['v.mod', 'main.v'])
	assert !has_main_entry(['v.mod', 'app.v'])
}

fn test_parse_args_bundle() {
	assert parse_args(['bundle'])!.command == 'bundle'
	assert parse_args(['bundle'])!.path == '.'
	b := parse_args(['bundle', '/tmp/myapp', '--json'])!
	assert b.command == 'bundle' && b.json && b.path == '/tmp/myapp'
	j := parse_args(['--json', 'bundle', 'examples/minimal'])!
	assert j.command == 'bundle' && j.json && j.path == 'examples/minimal'
	assert help_text().contains('bundle [path]')
	assert info_text().contains('version: ${cli_version}')
}

// make_bundle_fixture creates a temp project; with_binary/with_icon toggle sources.
fn make_bundle_fixture(root string, version string, with_binary bool, with_icon bool) !string {
	os.rmdir_all(root) or {}
	proj := os.join_path(root, 'proj')
	os.mkdir_all(os.join_path(proj, 'target', 'release'))!
	os.mkdir_all(os.join_path(proj, 'assets'))!
	os.write_file(os.join_path(proj, 'v.mod'),
		"Module {\n\tname: 'myapp'\n\tversion: '${version}'\n\tdescription: 'My app'\n}\n")!
	os.write_file(os.join_path(proj, 'main.v'), 'module main\nfn main() {}\n')!
	if with_binary {
		bin_name := $if windows { 'myapp.exe' } $else { 'myapp' }
		os.write_file(os.join_path(proj, 'target', 'release', bin_name), 'binary-bytes')!
	}
	if with_icon {
		os.write_file(os.join_path(proj, 'assets', 'icon.png'), 'icon-bytes')!
	}
	return proj
}

fn test_bundle_json_plan_writes_nothing() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-bundle-json')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, '1.2.3', true, true)!
	plan := bundle_plan(proj)!
	assert plan.package_name == 'myapp'
	assert plan.version == '1.2.3'
	expected_bin := $if windows { 'target/release/myapp.exe' } $else { 'target/release/myapp' }
	expected_bundle_bin := $if windows { 'bin/myapp.exe' } $else { 'bin/myapp' }
	assert plan.binary == expected_bin
	assert plan.icon == 'assets/icon.png'
	assert plan.files == [expected_bundle_bin, 'share/applications/myapp.desktop',
		'share/icons/hicolor/256x256/apps/icon.png']
	out := bundle_plan_json(plan)
	assert out.contains('"command":"bundle"')
	assert out.contains('"plan_only":true')
	assert out.contains('"output":"target/bundle"')
	// JSON plan mode is render-only in run_cli; planning must not write.
	assert !os.exists(os.join_path(proj, 'target', 'bundle'))
}

fn test_bundle_invalid_config_writes_nothing() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-bundle-invalid')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, 'not-semver', true, false)!
	bundle_plan(proj) or {
		assert err.msg().contains('version')
		assert !os.exists(os.join_path(proj, 'target', 'bundle'))
		return
	}
	assert false, 'expected invalid version to be denied'
}

fn test_bundle_missing_binary_writes_nothing() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-bundle-missing')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, '1.0.0', false, false)!
	plan := bundle_plan(proj)!
	run_bundle_plan(plan) or {
		assert err.msg().contains('built binary not found')
		assert err.msg().contains('vulpi build')
		assert !os.exists(os.join_path(proj, 'target', 'bundle'))
		return
	}
	assert false, 'expected missing binary to be denied'
}

fn test_bundle_materialize_happy_path() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-bundle-happy')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, '1.2.3', true, true)!
	plan := bundle_plan(proj)!
	written := run_bundle_plan(plan)!
	assert written == plan.files
	out := os.join_path(proj, 'target', 'bundle')
	bin_name := $if windows { 'myapp.exe' } $else { 'myapp' }
	assert os.read_file(os.join_path(out, 'bin', bin_name))! == 'binary-bytes'
	$if !windows {
		assert os.is_executable(os.join_path(out, 'bin', bin_name))
	}
	assert os.read_file(os.join_path(out, 'share', 'applications', 'myapp.desktop'))!.contains('Name=myapp')
	assert os.read_file(os.join_path(out, 'share', 'icons', 'hicolor', '256x256', 'apps',
		'icon.png'))! == 'icon-bytes'
}

fn test_parse_args_bundle_format_deb() {
	assert parse_args(['bundle', '--format', 'deb'])!.format == 'deb'
	assert parse_args(['bundle', '--format=deb'])!.format == 'deb'
	b := parse_args(['bundle', '/tmp/myapp', '--format', 'deb', '--json'])!
	assert b.command == 'bundle' && b.json && b.path == '/tmp/myapp' && b.format == 'deb'
	j := parse_args(['--json', '--format', 'deb', 'bundle', 'examples/minimal'])!
	assert j.command == 'bundle' && j.format == 'deb' && j.path == 'examples/minimal'
	assert parse_args(['bundle'])!.format == ''
	assert help_text().contains('--format deb')
}

fn test_parse_args_bundle_format_rejected() {
	parse_args(['bundle', '--format', 'zip']) or {
		assert err.msg().contains('unknown format')
		return
	}
	assert false, 'expected unknown format error'
}

fn test_parse_args_format_requires_value_and_bundle() {
	parse_args(['bundle', '--format']) or {
		assert err.msg().contains('--format requires a value')
		parse_args(['build', '--format', 'deb']) or {
			assert err.msg().contains('--format is only valid with bundle')
			return
		}
		assert false, 'expected format-only-with-bundle error'
	}
	assert false, 'expected missing format value error'
}

fn test_deb_json_plan_writes_nothing() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-deb-json')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, '1.2.3', true, true)!
	plan := bundle_plan_format(proj, 'deb')!
	assert plan.format == 'deb'
	assert plan.deb_file == 'myapp_1.2.3_amd64.deb'
	assert plan.deb_file == bundle_config(plan).deb_package_file_name()!
	assert plan.package_output == 'target/package'
	assert plan.output == 'target/package'
	out := bundle_plan_json(plan)
	assert out.contains('"command":"bundle"')
	assert out.contains('"format":"deb"')
	assert out.contains('"deb_file":"myapp_1.2.3_amd64.deb"')
	assert out.contains('"plan_only":true')
	assert !os.exists(os.join_path(proj, 'target', 'package'))
	assert !os.exists(os.join_path(proj, 'target', 'bundle'))
}

fn test_deb_invalid_project_errors() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-deb-invalid')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, 'not-semver', true, false)!
	bundle_plan_format(proj, 'deb') or {
		assert err.msg().contains('version')
		assert !os.exists(os.join_path(proj, 'target', 'package'))
		bundle_plan_format('/nonexistent-vulpi-proj', 'deb') or {
			assert err.msg().contains('not found') || err.msg().contains('missing v.mod')
			return
		}
		assert false, 'expected missing project error'
	}
	assert false, 'expected invalid version to be denied'
}

fn test_deb_missing_binary_writes_no_deb() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-deb-missing')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, '1.0.0', false, false)!
	plan := bundle_plan_format(proj, 'deb')!
	run_deb_package_plan(plan) or {
		assert err.msg().contains('built binary not found')
		assert !os.exists(os.join_path(proj, 'target', 'package', plan.deb_file))
		return
	}
	assert false, 'expected missing binary to be denied'
}

fn test_deb_package_linux() {
	$if linux {
		if os.find_abs_path_of_executable('dpkg-deb') or { '' } == '' {
			return
		}
		root := os.join_path(os.temp_dir(), 'vulpi-cli-deb-linux')
		defer {
			os.rmdir_all(root) or {}
		}
		proj := make_bundle_fixture(root, '1.2.3', true, true)!
		plan := bundle_plan_format(proj, 'deb')!
		deb_path := run_deb_package_plan(plan)!
		assert deb_path == os.join_path(proj, 'target', 'package', 'myapp_1.2.3_amd64.deb')
		assert os.base(deb_path) == bundle_config(plan).deb_package_file_name()!
		assert os.is_file(deb_path)
		assert os.file_size(deb_path) > 0
	}
}

fn test_parse_args_completion() {
	b := parse_args(['completion', 'bash'])!
	assert b.command == 'completion' && b.shell == 'bash'
	z := parse_args(['completion', 'zsh'])!
	assert z.command == 'completion' && z.shell == 'zsh'
	f := parse_args(['completion', 'fish'])!
	assert f.command == 'completion' && f.shell == 'fish'
	p := parse_args(['completion', 'pwsh'])!
	assert p.command == 'completion' && p.shell == 'pwsh'
	assert help_text().contains('completion <bash|zsh|fish|pwsh>')
}

fn test_parse_args_completion_missing_shell() {
	parse_args(['completion']) or {
		assert err.msg().contains('completion requires a shell')
		assert err.msg().contains('bash')
		assert err.msg().contains('zsh')
		return
	}
	assert false, 'expected missing shell error'
}

fn test_completion_bash_contains_every_command() {
	out := completion_script('bash')!
	for cmd in cli_commands() {
		assert out.contains(cmd), 'bash completion missing ${cmd}'
	}
	assert out.contains('complete -F _vulpi vulpi')
	assert out.contains('--json')
	assert out.contains('--format')
	assert out.contains('bundle deb') || (out.contains('bundle') && out.contains('deb'))
	assert out.contains('bash zsh fish pwsh')
	assert completion_script('bash')! == out
}

fn test_completion_zsh_contains_every_command() {
	out := completion_script('zsh')!
	for cmd in cli_commands() {
		assert out.contains(cmd), 'zsh completion missing ${cmd}'
	}
	assert out.contains('#compdef vulpi')
	assert out.contains('--json')
	assert out.contains('--format')
	assert out.contains('bundle') && out.contains('deb')
	assert out.contains('bash zsh fish pwsh')
	assert completion_script('zsh')! == out
}

fn test_completion_fish_and_pwsh_contain_every_command() {
	fish_out := completion_script('fish')!
	pwsh_out := completion_script('pwsh')!
	for cmd in cli_commands() {
		assert fish_out.contains(cmd), 'fish completion missing ${cmd}'
		assert pwsh_out.contains(cmd), 'pwsh completion missing ${cmd}'
	}
	assert fish_out.contains('complete -c vulpi')
	assert pwsh_out.contains('Register-ArgumentCompleter')
	assert completion_script('fish')! == fish_out
	assert completion_script('pwsh')! == pwsh_out
}

fn test_completion_unknown_shell_rejected() {
	completion_script('tcsh') or {
		assert err.msg().contains('unknown shell: tcsh')
		assert err.msg().contains('bash, zsh, fish, or pwsh')
		parse_args(['completion', 'tcsh']) or {
			assert err.msg().contains('unknown shell: tcsh')
			return
		}
		assert false, 'expected parse unknown shell error'
	}
	assert false, 'expected unknown shell error'
}

fn test_parse_args_inspect() {
	assert parse_args(['inspect'])!.command == 'inspect'
	assert parse_args(['inspect'])!.path == '.'
	b := parse_args(['inspect', '/tmp/myapp', '--json'])!
	assert b.command == 'inspect' && b.json && b.path == '/tmp/myapp'
	j := parse_args(['--json', 'inspect', 'examples/minimal'])!
	assert j.command == 'inspect' && j.json && j.path == 'examples/minimal'
	assert help_text().contains('inspect [path]')
}

fn test_parse_vmod_capabilities() {
	assert parse_vmod_capabilities("Module {\n\tname: 'myapp'\n}\n") == []string{}
	assert parse_vmod_capabilities("Module {\n\tcapabilities: ['fs.read', 'net.fetch']\n}\n") == [
		'fs.read',
		'net.fetch',
	]
	assert parse_vmod_capabilities('Module {\n\tcapabilities: ["fs.read", \'fs.read\']\n}\n') == [
		'fs.read',
	]
}

fn test_inspect_fixture_project() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-inspect')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, '1.2.3', true, true)!
	plan := inspect_plan(proj)!
	assert plan.project_name == 'myapp'
	assert plan.version == '1.2.3'
	assert plan.capabilities == []string{}
	assert plan.bundle_package_name == 'myapp'
	assert plan.bundle_output == 'target/bundle'
	expected_bundle_bin := $if windows { 'bin/myapp.exe' } $else { 'bin/myapp' }
	assert plan.bundle_files.contains(expected_bundle_bin)
	assert plan.webview_backend == current_webview_backend()
	$if linux {
		assert plan.webview_backend == 'WebKitGTK 4.1'
	}
	text := inspect_text(plan)
	assert text.contains('name: myapp')
	assert text.contains('version: 1.2.3')
	assert text.contains('capabilities: none')
	assert text.contains('bundle: package=myapp output=target/bundle')
	assert text.contains('webview: ${plan.webview_backend}')
	out := inspect_json(plan)
	assert out.contains('"command":"inspect"')
	assert out.contains('"project_name":"myapp"')
	assert out.contains('"version":"1.2.3"')
	assert out.contains('"capabilities":[]')
	assert out.contains('"bundle_output":"target/bundle"')
	assert out.contains('"webview_backend":"${plan.webview_backend}"')
	assert inspect_json(plan) == out
	assert !os.exists(os.join_path(proj, 'target', 'bundle'))
}

fn test_inspect_configured_capabilities() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-inspect-caps')
	defer {
		os.rmdir_all(root) or {}
	}
	proj := make_bundle_fixture(root, '1.2.3', true, false)!
	os.write_file(os.join_path(proj, 'v.mod'),
		"Module {\n\tname: 'myapp'\n\tversion: '1.2.3'\n\tcapabilities: ['fs.read', 'net.fetch']\n}\n")!
	plan := inspect_plan(proj)!
	assert plan.capabilities == ['fs.read', 'net.fetch']
	assert inspect_text(plan).contains('capabilities: fs.read, net.fetch')
	assert inspect_json(plan).contains('"capabilities":["fs.read","net.fetch"]')
}

fn test_inspect_outside_project_errors() {
	inspect_plan('/nonexistent-vulpi-proj') or {
		assert err.msg().contains('not found') || err.msg().contains('missing v.mod')
		root := os.join_path(os.temp_dir(), 'vulpi-cli-inspect-empty')
		defer {
			os.rmdir_all(root) or {}
		}
		os.mkdir_all(root) or { assert false, 'mkdir failed' }
		inspect_plan(root) or {
			assert err.msg().contains('missing v.mod')
			return
		}
		assert false, 'expected missing v.mod error'
	}
	assert false, 'expected missing project error'
}

fn test_text_outputs_cover_policy() {
	assert help_text().contains('doctor')
	assert info_text().contains('WebKitGTK 4.1')
	assert info_text().contains('MIT')
	assert capabilities_text().contains('deny-by-default')
	assert capabilities_text().contains('denied')
}

fn test_version_sync_with_vmod() {
	vmod_path := os.real_path(os.join_path(os.dir(@FILE), '..', '..', 'v.mod'))
	vmod_ver := parse_vmod_field(os.read_file(vmod_path)!, 'version')
	assert vmod_ver != ''
	assert vulpi_version == vmod_ver
	assert cli_version == vulpi_version
	assert info_text().contains('version: ${cli_version}')
	assert info_json().contains('"version":"${cli_version}"')
	assert parse_args(['--version'])!.command == 'version'
	assert parse_args(['-V'])!.command == 'version'
	assert parse_args(['version'])!.command == 'version'
}

fn test_vulpi_config_json_custom_entry_and_windows_exe_suffix() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-config-entry')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	proj := os.join_path(root, 'customapp')
	os.mkdir_all(os.join_path(proj, 'src-vulpi'))!
	os.write_file(os.join_path(proj, 'v.mod'),
		"Module {\n\tname: 'customapp'\n\tversion: '0.4.0'\n}\n")!
	os.write_file(os.join_path(proj, 'src-vulpi', 'main.v'), 'module main\nfn main() {}\n')!
	os.write_file(os.join_path(proj, 'vulpi.config.json'),
		'{\n  "entry": "src-vulpi/main.v",\n  "app_id": "com.acme.customapp",\n  "distDir": "frontend/dist",\n  "devUrl": "http://localhost:5173",\n  "capabilities": ["fs.read"],\n  "bundle": { "bundle_id": "com.acme.customapp", "category": "Development" }\n}\n')!
	abs_dir, name, cfg, entry_file := resolve_project_details(proj)!
	assert abs_dir == os.abs_path(proj)
	assert name == 'customapp'
	assert entry_file == 'src-vulpi/main.v'
	assert cfg.dev_url == 'http://localhost:5173'
	assert cfg.capabilities == ['fs.read']

	win_plan := make_build_plan_with_options(proj, name, entry_file, 'release', 'windows', true)!
	assert win_plan.entry == 'src-vulpi/main.v'
	assert win_plan.output == 'target/release/customapp.exe'
	assert win_plan.build_cmd == ['v', '-prod', '-d', 'vulpi_release', '-os', 'windows', '-o',
		'target/release/customapp.exe', 'src-vulpi']
	dev_plan := make_build_plan_with_options(proj, name, entry_file, 'dev', 'linux', false)!
	assert dev_plan.entry == 'src-vulpi/main.v'
	assert dev_plan.output == 'target/debug/customapp'
	assert dev_plan.build_cmd == ['v', '-os', 'linux', '-o', 'target/debug/customapp', 'src-vulpi']

	dev_loop_plan := dev_plan_with_options(proj, false)!
	assert dev_loop_plan.entry == 'src-vulpi/main.v'
	assert dev_loop_plan.build_cmd.last() == 'src-vulpi'
}

fn test_asset_embedding_codegen_and_dev_url_marker() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-assets')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	proj := os.join_path(root, 'app')
	os.mkdir_all(os.join_path(proj, 'dist', 'assets'))!
	os.mkdir_all(os.join_path(proj, 'target', 'release'))!
	os.write_file(os.join_path(proj, 'dist', 'index.html'), '<html></html>')!
	os.write_file(os.join_path(proj, 'dist', 'assets', 'app.js'), 'console.log(1)')!

	gen_path := generate_embedded_assets_file(proj, 'main.v', 'dist', 'target/release/app')!
	assert os.is_file(gen_path)
	gen_txt := os.read_file(gen_path)!
	assert gen_txt.contains("\$embed_file('dist/index.html').to_bytes()")
	assert gen_txt.contains("\$embed_file('dist/assets/app.js').to_bytes()")
	assert os.is_file(os.join_path(proj, 'target', 'release', 'resources', 'dist', 'index.html'))

	marker := write_dev_url_marker(proj, 'http://localhost:5173')!
	assert os.read_file(marker)!.trim_space() == 'http://localhost:5173'
	remove_dev_url_marker(proj)
	assert !os.exists(marker)
}

fn test_doctor_wayland_and_x11_display_checks() {
	wl := linux_display_check_from_env('wayland', 'wayland', 'wayland-0', '')
	assert wl.ok
	assert wl.detail.contains('WAYLAND_DISPLAY=wayland-0')
	x11 := linux_display_check_from_env('x11', 'x11', '', ':0')
	assert x11.ok
	assert x11.detail.contains('DISPLAY=:0')
	none_disp := linux_display_check_from_env('', '', '', '')
	assert !none_disp.ok
}

fn test_webview2_cache_and_shim_command() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-wv2-cache')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	inc := os.join_path(root, 'build', 'native', 'include')
	arch_dir := os.join_path(root, 'build', 'native', webview2_arch_folder())
	os.mkdir_all(inc)!
	os.mkdir_all(arch_dir)!
	os.write_file(os.join_path(inc, 'WebView2.h'), '// header')!
	os.write_file(os.join_path(arch_dir, 'WebView2Loader.dll'), 'dll')!
	paths := inspect_webview2_cache(root, '')
	assert paths.include_dir == inc
	assert os.is_file(paths.loader_dll)
	cmd := compile_windows_shim_command('webview_windows_shim.cpp', inc, paths.shim_object)
	assert cmd[0] == 'g++' && cmd.contains('-std=c++17')
}

fn test_all_new_subcommands_parse_and_execute() {
	assert parse_args(['run', '--json'])!.command == 'run'
	assert parse_args(['test', '--prod', '--json'])!.command == 'test'
	assert parse_args(['package', '--format', 'tar.gz', '--json'])!.command == 'package'
	assert parse_args(['lint', '--json'])!.command == 'lint'
	assert parse_args(['plugin', 'list', '--json'])!.command == 'plugin'
	assert parse_args(['permissions', 'validate', '--json'])!.command == 'permissions'
	assert parse_args(['update', 'keygen', '--json'])!.command == 'update'
	assert parse_args(['migrate', '--from', 'electron', '--json'])!.command == 'migrate'
	assert parse_args(['benchmark', '--json'])!.command == 'benchmark'
	assert parse_args(['clean', '--json'])!.command == 'clean'
	assert parse_args(['codegen', '--dts', '--json'])!.command == 'codegen'
	assert parse_args(['init', 'myapp', '--runner', 'node', '--dry-run'])!.command == 'init'

	// Verify codegen outputs deterministic TS, .d.ts, and JSON Schema
	ts := generate_codegen_output('ts')
	assert ts.contains('createTypedClient')
	dts := generate_codegen_output('dts')
	assert dts.contains('export interface VulpiTypedClient')
	schema := generate_codegen_output('schema')
	assert schema.contains('Vulpi IPC Command Schema')

	// Verify init strictly delegates to create-vlang-app / create-node-app
	cva := build_init_delegation_cmd('demo', 'v', 'vulpi')!
	assert cva.contains('--template') && cva.contains('vulpi')
	cna := build_init_delegation_cmd('demo', 'node', 'vulpi-starter')!
	assert cna.contains('create-node-app') && cna.contains('vulpi-starter')
}

fn test_plugin_permissions_migrate_and_clean_workflows() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-workflows')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	proj := os.join_path(root, 'electron-app')
	os.mkdir_all(os.join_path(proj, 'target', 'release'))!
	os.write_file(os.join_path(proj, 'v.mod'),
		"Module {\n\tname: 'electron_app'\n\tversion: '0.1.0'\n\tdependencies: []\n}\n")!
	os.write_file(os.join_path(proj, 'package.json'),
		'{"name":"electron-app","version":"1.0.0","dependencies":{"electron":"^30.0.0"}}')!
	os.write_file(os.join_path(proj, 'main.js'),
		'new BrowserWindow({ webPreferences: { nodeIntegration: true, contextIsolation: false } })')!

	// Migrate detects unsafe Electron flags and generates clean Vulpi config
	rep := analyze_migration(proj, 'electron')!
	assert rep.source_framework == 'electron'
	assert rep.findings.len >= 2
	assert rep.vulpi_config_json.contains('"distDir"')

	// Plugin management adds/removes non-reserved plugins and rejects reserved names
	added := mutate_project_plugins(proj, 'add', 'fs')!
	assert added == ['fs']
	assert os.read_file(os.join_path(proj, 'v.mod'))!.contains('vulpi-apps/vulpi')
	removed_p := mutate_project_plugins(proj, 'remove', 'fs')!
	assert removed_p.len == 0
	assert run_cli(['vulpi', 'plugin', 'add', 'tray', proj]) == 1

	// Clean removes target/
	cleaned := clean_project(proj)!
	assert cleaned.contains('target')
	assert !os.exists(os.join_path(proj, 'target'))
}

fn test_verify_bundle_manifest_and_tauri_v2_migration() {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-dez-verify-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(os.join_path(root, 'assets'))!
	asset := os.join_path(root, 'assets', 'app.txt')
	os.write_file(asset, 'hello-manifest')!
	sha := bundler.compute_sha256_file(asset)!
	os.write_file(os.join_path(root, 'manifest.json'),
		'{"files":[{"path":"assets/app.txt","sha256":"${sha}","size":14}]}')!
	assert verify_bundle_manifest(root, 'manifest.json')! == 1

	// Tampered file fails closed
	os.write_file(asset, 'tampered-bytes')!
	mut failed := false
	verify_bundle_manifest(root, 'manifest.json') or { failed = true }
	assert failed

	// Tauri v2 capability + externalBin migration inspection
	tauri_proj := os.join_path(root, 'tauri-v2')
	os.mkdir_all(os.join_path(tauri_proj, 'src-tauri', 'capabilities'))!
	os.write_file(os.join_path(tauri_proj, 'src-tauri', 'tauri.conf.json'),
		'{"productName":"DeskApp","identifier":"com.example.desk","version":"1.2.3","bundle":{"externalBin":["bin/worker"]},"build":{"frontendDist":"../dist"}}')!
	os.write_file(os.join_path(tauri_proj, 'src-tauri', 'capabilities', 'default.json'),
		'{"permissions":["fs:default","http:default","opener:default","shell:allow-execute"]}')!
	t_rep := analyze_migration(tauri_proj, 'tauri')!
	assert t_rep.app_id == 'com.example.desk'
	assert t_rep.vulpi_config_json.contains('fs.read')
	assert t_rep.vulpi_config_json.contains('http.request')
	assert t_rep.findings.any(it.message.contains('externalBin'))
	assert t_rep.findings.any(it.message.contains('Tauri shell capability'))

	// Codegen specs cover Track B+D+F + Track C-1 + Track C-2 + M2/M4/M6 mobile, snapshot, and desktop additions (136 total)
	specs := core_command_specs()
	assert specs.len == 136
	ts := generate_codegen_output('ts')
	assert ts.contains('windowIsVisible') && ts.contains('work_area')
	assert ts.contains('windowUnminimize') && ts.contains('windowMinSize')
		&& ts.contains('frame_known') && ts.contains('menuSetAccelerators')
		&& ts.contains('idleStart')
	assert ts.contains('fsMove') && ts.contains('httpStream') && ts.contains('grantCheck')
		&& ts.contains('openerOpenUrl') && ts.contains('idleUserIdleMs')
		&& ts.contains('confinementCapabilities') && ts.contains('menuSet')
		&& ts.contains('dialogOpen') && ts.contains('notificationShow')
		&& ts.contains('fileDropGrantPaths') && ts.contains('clipboardReadText')
		&& ts.contains('secureStorageGet') && ts.contains('windowBoundsCapture')
		&& ts.contains('sidecarRun') && ts.contains('sidecarWriteStdin')
		&& ts.contains('sidecarCancel') && ts.contains('sidecarList')
		&& ts.contains('windowSetStatusBar') && ts.contains('permissionsCheck')
		&& ts.contains('permissionsRequest') && ts.contains('hapticsImpact')
		&& ts.contains('shareShare') && ts.contains('biometricsAuthenticate')
		&& ts.contains('geolocationGetCurrentPosition') && ts.contains('keyboardShow')
		&& ts.contains('cameraCapturePhoto') && ts.contains('webviewCaptureSnapshot')
}

fn test_linux_release_compiler_overrides() {
	for cc in ['gcc', 'clang'] {
		plan := make_build_plan_with_cc('/tmp/app', 'app', '.', 'release', 'linux', false, cc)!
		assert plan.build_cmd[..8] == ['v', '-prod', '-d', 'vulpi_release', '-cc', cc, '-cflags',
			'-Os -ffunction-sections -fdata-sections -fno-lto']
	}
	tcc := make_build_plan_with_cc('/tmp/app', 'app', '.', 'release', 'linux', false, 'tcc')!
	assert '-cflags' !in tcc.build_cmd
	assert '-ldflags' !in tcc.build_cmd
}

fn test_release_build_plan_flags_cross_os_strip_and_schema_drag_drop() {
	// Empty profile defaults to 'release' (`norm_profile` fix) and emits host OS release flags.
	default_linux := make_build_plan_with_options('/tmp/app', 'app', 'main.v', '', 'linux',
		false)!
	assert default_linux.profile == 'release'
	assert default_linux.build_cmd == [
		'v',
		'-prod',
		'-d',
		'vulpi_release',
		'-cflags',
		'-Os -ffunction-sections -fdata-sections -fno-lto',
		'-ldflags',
		'-Wl,--gc-sections,--no-export-dynamic,--as-needed',
		'-os',
		'linux',
		'-o',
		'target/release/app',
		'.',
	]

	macos_plan := make_build_plan_with_options('/tmp/app', 'app', 'src-vulpi/main.v', 'release',
		'macos', false)!
	assert macos_plan.entry == 'src-vulpi/main.v'
	macos_lto := $if macos { '-flto=thin' } $else { '-fno-lto' }
	assert macos_plan.build_cmd == [
		'v',
		'-prod',
		'-d',
		'vulpi_release',
		'-cflags',
		'-Os -ffunction-sections -fdata-sections ${macos_lto}',
		'-ldflags',
		'-Wl,-dead_strip',
		'-os',
		'macos',
		'-o',
		'target/release/app',
		'src-vulpi',
	]

	// Windows default (MSVC/TCC compatible): `-prod` only, no GCC flags.
	win_default := make_build_plan_with_options('/tmp/app', 'app', '.', '', 'windows', true)!
	assert win_default.profile == 'release'
	assert win_default.build_cmd == ['v', '-prod', '-d', 'vulpi_release', '-os', 'windows', '-o',
		'target/release/app.exe', '.']

	// Windows MinGW GCC (`-cc gcc`): emits GCC size-optimization flags.
	win_gcc := make_build_plan_with_cc('/tmp/app', 'app', '.', '', 'windows', true, 'gcc')!
	assert win_gcc.build_cmd == [
		'v',
		'-prod',
		'-d',
		'vulpi_release',
		'-cc',
		'gcc',
		'-cflags',
		'-Os -ffunction-sections -fdata-sections -fno-lto',
		'-ldflags',
		'-Wl,--gc-sections',
		'-os',
		'windows',
		'-o',
		'target/release/app.exe',
		'.',
	]

	// `dev` profile omits `-prod`, `-cflags`, and `-ldflags`.
	dev_plan := make_build_plan_with_options('/tmp/app', 'app', '.', 'dev', 'linux', false)!
	assert dev_plan.profile == 'dev'
	assert '-prod' !in dev_plan.build_cmd
	assert '-cflags' !in dev_plan.build_cmd
	assert '-ldflags' !in dev_plan.build_cmd

	// Strip command selection per target OS.
	assert strip_command_for_target('strip', '/tmp/a', 'macos') == ['strip', '-x', '/tmp/a']
	assert strip_command_for_target('strip', '/tmp/a', 'linux') == ['strip', '--strip-all', '/tmp/a']
	assert strip_command_for_target('strip', 'a.exe', 'windows') == ['strip', '--strip-all', 'a.exe']

	// Verify run_build_plan strip invocation + missing-strip skip + nonzero-strip failure on Unix.
	$if !windows {
		root := os.join_path(os.temp_dir(), 'vulpi-cli-strip-${os.getpid()}')
		os.rmdir_all(root) or {}
		defer { os.rmdir_all(root) or {} }
		proj := os.join_path(root, 'proj')
		bin_dir := os.join_path(root, 'bin')
		os.mkdir_all(os.join_path(proj, 'target', 'release'))!
		os.mkdir_all(bin_dir)!
		os.write_file(os.join_path(proj, 'v.mod'),
			"Module {\n\tname: 'stripapp'\n\tversion: '0.1.0'\n}\n")!
		os.write_file(os.join_path(proj, 'main.v'), 'module main\nfn main() {}\n')!
		os.write_file(os.join_path(proj, 'target', 'release', 'stripapp'), 'dummy')!

		// 1. Missing `strip` on PATH -> non-fatal skip, returns 0.
		old_path := os.getenv('PATH')
		defer { os.setenv('PATH', old_path, true) }
		true_exe := os.find_abs_path_of_executable('true') or { '/bin/true' }
		os.setenv('PATH', bin_dir, true)
		plan := BuildPlan{
			project_dir:  proj
			project_name: 'stripapp'
			entry:        '.'
			profile:      'release'
			output:       'target/release/stripapp'
			build_cmd:    [true_exe]
		}
		assert run_build_plan(plan) == 0

		// 2. Present `strip` that succeeds -> returns 0 and receives expected args.
		marker := os.join_path(root, 'strip_args.txt')
		fake_strip := os.join_path(bin_dir, 'strip')
		os.write_file(fake_strip, '#!/bin/sh\nprintf "%s\\n" "$@" > "${marker}"\nexit 0\n')!
		os.chmod(fake_strip, 0o755)!
		assert run_build_plan(plan) == 0
		recorded := os.read_file(marker)!
		expected_flag := $if macos { '-x' } $else { '--strip-all' }
		assert recorded.contains(expected_flag)
		assert recorded.contains(os.join_path(proj, 'target', 'release', 'stripapp'))

		// 3. Present `strip` that exits nonzero -> fails with nonzero exit code.
		os.write_file(fake_strip, '#!/bin/sh\necho "strip error" >&2\nexit 7\n')!
		os.chmod(fake_strip, 0o755)!
		assert run_build_plan(plan) == 7
	}

	// Schema accepts `window.drag_drop_enabled` boolean and rejects non-boolean values.
	ok_cfg := '{"\$schema":"${vulpi_config_schema_uri}","app_id":"dev.vulpi.demo","name":"demo","version":"${vulpi_version}","window":{"visible":false,"drag_drop_enabled":false}}'
	assert validate_json_against_schema(ok_cfg, 'config', 'vulpi.config.json').len == 0
	bad_cfg := '{"\$schema":"${vulpi_config_schema_uri}","app_id":"dev.vulpi.demo","name":"demo","version":"${vulpi_version}","window":{"drag_drop_enabled":"yes"}}'
	bad_issues := validate_json_against_schema(bad_cfg, 'config', 'vulpi.config.json')
	assert bad_issues.any(it.path == r'$.window.drag_drop_enabled')
}

fn test_multifile_src_vulpi_entry_compiles_sibling_files_and_embeds_assets() {
	assert v_compile_target('main.v') == '.'
	assert v_compile_target('./main.v') == '.'
	assert v_compile_target('src-vulpi/main.v') == 'src-vulpi'
	assert v_compile_target(r'src-vulpi\main.v') == 'src-vulpi'
	assert v_compile_target('src/app/main.v') == 'src/app'
	assert v_compile_target('cmd/tool.v') == 'cmd/tool.v'

	if os.find_abs_path_of_executable('v') or { '' } == '' {
		return
	}
	root := os.join_path(os.temp_dir(), 'vulpi-cli-multifile-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	proj := os.join_path(root, 'multifile')
	os.mkdir_all(os.join_path(proj, 'src-vulpi'))!
	os.write_file(os.join_path(proj, 'v.mod'),
		"Module {\n\tname: 'multifile'\n\tversion: '0.1.0'\n}\n")!
	os.write_file(os.join_path(proj, 'vulpi.config.json'),
		'{"entry":"src-vulpi/main.v"}\n')!
	os.write_file(os.join_path(proj, 'src-vulpi', 'helper.v'),
		"module main\nfn helper_value() string {\n\treturn 'helper-ok'\n}\n")!
	os.write_file(os.join_path(proj, 'src-vulpi', 'main.v'),
		'module main\nfn main() {\n\tprintln(helper_value())\n}\n')!

	rel_plan := build_plan_with_options(proj, 'release', '')!
	assert rel_plan.entry == 'src-vulpi/main.v'
	assert rel_plan.build_cmd.last() == 'src-vulpi'

	dev_plan := build_plan_with_options(proj, 'dev', '')!
	assert dev_plan.entry == 'src-vulpi/main.v'
	assert dev_plan.build_cmd.last() == 'src-vulpi'
	build_rc := run_build_plan(dev_plan)
	assert build_rc == 0
	out_bin := os.join_path(proj, dev_plan.output)
	assert os.is_file(out_bin)
	exec_res := os.exec([out_bin])
	assert exec_res.exit_code == 0, exec_res.output
	assert exec_res.output.trim_space() == 'helper-ok'

	// Asset codegen uses `plan.entry` ('src-vulpi/main.v') to emit `src-vulpi/vulpi_assets_gen.v`.
	os.mkdir_all(os.join_path(proj, 'dist'))!
	os.write_file(os.join_path(proj, 'dist', 'index.html'), '<h1>ok</h1>')!
	gen_path := generate_embedded_assets_file(proj, rel_plan.entry, 'dist', rel_plan.output)!
	assert gen_path == os.join_path(proj, 'src-vulpi', 'vulpi_assets_gen.v')
	assert os.is_file(gen_path)
	assert os.read_file(gen_path)!.contains("\$embed_file('../dist/index.html').to_bytes()")
}

fn test_macos_release_lto_compiler_selection() {
	clang := make_build_plan_with_cc('/tmp/app', 'app', '.', 'release', 'macos', false, 'clang')!
	$if macos {
		assert '-Os -ffunction-sections -fdata-sections -flto=thin' in clang.build_cmd
	} $else {
		assert '-Os -ffunction-sections -fdata-sections -fno-lto' in clang.build_cmd
	}
	gcc := make_build_plan_with_cc('/tmp/app', 'app', '.', 'release', 'macos', false, 'gcc')!
	assert '-Os -ffunction-sections -fdata-sections -fno-lto' in gcc.build_cmd
	tcc := make_build_plan_with_cc('/tmp/app', 'app', '.', 'release', 'macos', false, 'tcc')!
	assert '-cflags' !in tcc.build_cmd
	assert '-ldflags' !in tcc.build_cmd
	dev := make_build_plan_with_options('/tmp/app', 'app', '.', 'dev', 'macos', false)!
	assert '-cflags' !in dev.build_cmd
}

fn test_mobile_cli_args_build_bundle_doctor_and_completions() {
	for tgt in ['android', 'ios', 'ios-sim'] {
		p := parse_args(['build', '--target', tgt, '--profile=dev'])!
		assert p.command == 'build'
		assert p.target_os == tgt
		assert p.profile == 'dev'

		d := parse_args(['dev', '--target=${tgt}', '--host=10.0.0.5', '--port', '8888', '--no-qr',
			'--devtools', '--json'])!
		assert d.command == 'dev'
		assert d.target_os == tgt
		assert d.host == '10.0.0.5'
		assert d.port == 8888
		assert d.no_qr
		assert d.devtools
		assert d.json
	}
	for fmt in ['apk', 'aab', 'ios-app', 'ipa'] {
		b := parse_args(['bundle', '--format', fmt])!
		assert b.command == 'bundle'
		assert b.format == fmt
	}

	// Reject invalid port
	mut bad_port_err := false
	parse_args(['dev', '--target', 'android', '--port', 'notaport']) or {
		bad_port_err = err.msg().contains('--port')
	}
	assert bad_port_err

	root := os.join_path(os.temp_dir(), 'vulpi-cli-mobile-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(root)!
	os.write_file(os.join_path(root, 'v.mod'),
		"Module {\n\tname: 'mobileprobe'\n\tversion: '0.17.0'\n}\n")!
	os.write_file(os.join_path(root, 'main.v'), 'fn main() {}\n')!
	os.write_file(os.join_path(root, 'vulpi.config.json'),
		'{"name":"mobileprobe","version":"0.17.0","mobile":{"bundle_id":"dev.vulpi.mobileprobe"}}')!

	and_plan := build_plan_with_options(root, 'dev', 'android')!
	assert and_plan.output == 'target/mobile/android/mobileprobe-dev.apk'
	assert '-os' in and_plan.build_cmd && 'android' in and_plan.build_cmd

	sim_plan := build_plan_with_options(root, 'release', 'ios-sim')!
	assert sim_plan.output == 'target/mobile/ios-sim/Mobileprobe.app'
	assert '-os' in sim_plan.build_cmd && 'ios' in sim_plan.build_cmd

	ipa_plan := build_plan_with_options(root, 'release', 'ios')!
	assert ipa_plan.output == 'target/mobile/ios/mobileprobe-0.17.0.ipa'

	// Bundle plan formats
	apk_bp := bundle_plan_format(root, 'apk')!
	assert apk_bp.output == 'target/mobile/android'
	assert 'java/dev/vulpi/runtime/VulpiBridge.java' in apk_bp.files

	aab_bp := bundle_plan_format(root, 'aab')!
	assert 'mobileprobe-0.17.0.aab' in aab_bp.files

	sim_bp := bundle_plan_format(root, 'ios-app')!
	assert sim_bp.output == 'target/mobile/ios-sim'
	assert 'Mobileprobe.app/Info.plist' in sim_bp.files

	ipa_bp := bundle_plan_format(root, 'ipa')!
	assert ipa_bp.output == 'target/mobile/ios'
	assert 'Payload/Mobileprobe.app/Info.plist' in ipa_bp.files

	// `vulpi dev --target android --json` succeeds offline without sockets or NDK
	assert run_cli(['vulpi', 'dev', '--target', 'android', '--json', root]) == 0
	assert run_cli(['vulpi', 'dev', '--target', 'ios-sim', '--json', root]) == 0

	// Doctor checks include optional mobile probes without breaking doctor_ok
	doc_checks := run_doctor()
	doc_names := doc_checks.map(it.name)
	for req_name in ['android_sdk', 'android_ndk', 'aapt2', 'apksigner', 'adb', 'javac'] {
		assert req_name in doc_names
		for chk in doc_checks {
			if chk.name == req_name {
				assert chk.optional
			}
		}
	}

	// `vulpi doctor --target android` marks desktop GUI checks optional so headless CI passes
	and_doc := run_doctor_for_target('android')
	for chk in and_doc {
		if chk.name in ['pkg_config_gtk_3_0', 'pkg_config_webkit2gtk_4_1', 'display'] {
			assert chk.optional
		}
	}
	assert parse_args(['doctor', '--target', 'desktop', '--json'])!.target_os == 'desktop'
	mut bad_desktop_build := false
	parse_args(['build', '--target', 'desktop']) or { bad_desktop_build = true }
	assert bad_desktop_build

	// Completion scripts expose mobile targets and formats in all 4 shells
	for sh in completion_shells() {
		script := completion_script(sh)!
		for tok in ['android', 'ios', 'ios-sim', 'apk', 'aab', 'ios-app', 'ipa'] {
			assert script.contains(tok), 'shell ${sh} completion missing ${tok}'
		}
	}
}

// test_update_v2_flags_parse covers the manifest v2 flags of `update sign/verify`.
fn test_update_v2_flags_parse() {
	p := parse_args(['update', 'sign', '--manifest', 'm.json', '--key', 'k', '--manifest-format',
		'2', '--ttl', '86400'])!
	assert p.manifest_format == 2
	assert p.ttl_sec == 86400
	v := parse_args(['update', 'verify', '--manifest=m.json', '--pub=p', '--platform=linux',
		'--arch=x86_64', '--max-validity=2592000', '--require-v2'])!
	assert v.platform == 'linux'
	assert v.arch == 'x86_64'
	assert v.max_validity_sec == 2592000
	assert v.require_v2
	assert !parse_args(['update', 'verify'])!.require_v2
}

// test_update_v2_flags_reject_bad_numbers covers fail-closed flag parsing.
fn test_update_v2_flags_reject_bad_numbers() {
	for bad in ['-5', 'abc', '', '1.5', '99999999999999999999'] {
		parse_args(['update', 'sign', '--ttl', bad]) or { continue }
		assert false, 'expected --ttl ${bad} to be rejected'
	}
	parse_args(['update', 'sign', '--ttl']) or { return }
	assert false, 'expected missing --ttl value to be rejected'
}

// test_update_sign_and_verify_v2_end_to_end runs the real handlers on a v2 manifest.
fn test_update_sign_and_verify_v2_end_to_end() {
	dir := os.join_path(os.temp_dir(), 'vulpi-update-v2-cli-${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	kp := updater.generate_keypair()!
	manifest := os.join_path(dir, 'latest.json')
	signed := os.join_path(dir, 'latest.signed.json')
	trusted := os.join_path(dir, 'trusted.json')
	key := os.join_path(dir, 'update.key')
	os.write_file(manifest, '{"version":"2.0.0","url":"https://example.com/app.tar.gz","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","channel":"stable","platform":"linux","arch":"x86_64"}')!
	os.write_file(trusted, '{"${kp.key_id}":"${kp.public_key_hex}"}')!
	os.write_file(key, kp.seed_hex)!

	// Without a validity window a v2 sign is refused.
	assert handle_update(ParsedArgs{
		command:         'update'
		subcommand:      'sign'
		manifest_path:   manifest
		key_input:       key
		manifest_format: 2
	}) == 1
	assert handle_update(ParsedArgs{
		command:         'update'
		subcommand:      'sign'
		manifest_path:   manifest
		key_input:       key
		manifest_format: 2
		ttl_sec:         3600
		out_path:        signed
	}) == 0
	verify := ParsedArgs{
		command:       'update'
		subcommand:    'verify'
		manifest_path: signed
		pub_input:     trusted
		current_ver:   '1.0.0'
		platform:      'linux'
		arch:          'x86_64'
		require_v2:    true
	}
	assert handle_update(verify) == 0
	// Wrong platform and wrong arch are rejected.
	assert handle_update(ParsedArgs{ ...verify, platform: 'windows' }) == 1
	assert handle_update(ParsedArgs{ ...verify, arch: 'aarch64' }) == 1
}

fn test_release_build_plan_sets_release_define() {
	for target in ['linux', 'macos', 'windows'] {
		plan := make_build_plan_with_options('/tmp/app', 'app', '.', 'release', target,
			target == 'windows')!
		assert plan.build_cmd[1..4] == ['-prod', '-d', 'vulpi_release']
	}
	dev_plan := make_build_plan_with_options('/tmp/app', 'app', '.', 'dev', 'linux', false)!
	assert 'vulpi_release' !in dev_plan.build_cmd
}

fn test_mobile_package_config_propagates_m2_metadata() {
	repo_root := os.dir(os.dir(os.dir(@FILE)))
	probe_dir := os.join_path(repo_root, 'examples', 'mobile-probe')
	assert os.is_file(os.join_path(probe_dir, 'vulpi.config.json'))
	cfg := load_project_config(probe_dir)!
	pkg := mobile_package_config_for_project(probe_dir, cfg.name, cfg, false)
	assert pkg.mobile_url_schemes == ['vulpiprobe']
	assert pkg.mobile_status_bar_style == 'light'
	assert pkg.mobile_status_bar_background == '#0f172a'
	assert pkg.mobile_status_bar_overlay == true
	assert pkg.mobile_status_bar_visible == true
	assert pkg.mobile_permissions.len > 0
	assert 'camera' in pkg.mobile_permissions
	assert 'notifications' in pkg.mobile_permissions
	assert pkg.mobile_usage_descriptions['NSCameraUsageDescription'] == 'Mobile probe checks camera permission gating.'
}

fn test_mobile_dev_live_reload_sse_and_doctor_target_json() ! {
	before := {
		'main.v':          '10'
		'dist/index.html': '20'
		'dist/app.js':     '30'
	}
	assert classify_mobile_change(before, before, ['dist']) == 'none'
	after_asset := {
		'main.v':          '10'
		'dist/index.html': '21'
		'dist/app.js':     '30'
	}
	assert classify_mobile_change(before, after_asset, ['dist']) == 'assets'
	after_native := {
		'main.v':          '11'
		'dist/index.html': '21'
		'dist/app.js':     '30'
	}
	assert classify_mobile_change(before, after_native, ['dist']) == 'native'

	mut srv := new_mobile_dev_server(
		target:         'android'
		app_name:       'livedemo'
		app_id:         'dev.vulpi.livedemo'
		bind_host:      '127.0.0.1'
		advertise_host: '127.0.0.1'
		port:           0
		token:          'tok-sse'
	)!
	srv.start()!
	defer { srv.stop() }

	ev1 := http.get('${srv.url()}/events')!
	assert ev1.status_code == 200
	assert ev1.header.get(.content_type) or { '' } == 'text/event-stream; charset=utf-8'
	assert ev1.body.contains('event: reload')
	assert ev1.body.contains('"asset_seq":1')

	srv.notify_asset_reload('dist_updated')
	assert srv.asset_seq() == 2
	st := http.get('${srv.url()}/status.json')!
	assert st.body.contains('"asset_seq":2')
	assert st.body.contains('"reload_reason":"dist_updated"')
	ev2 := http.get('${srv.url()}/events')!
	assert ev2.body.contains('"asset_seq":2')

	android_checks := run_doctor_for_target('android')
	assert android_checks.any(it.name == 'android_sdk')
	assert android_checks.any(it.name == 'android_devices')
	a_json := doctor_json_for_target('android', android_checks)
	assert a_json.contains('"target":"android"')
	assert a_json.contains('"ready":')

	plugins := official_plugins()
	assert plugins.any(it.name == 'geolocation')
	assert plugins.any(it.name == 'keyboard')
	assert plugins.any(it.name == 'camera')

	// G-22 resource_dirs config parsing & bundle propagation
	res_root := os.join_path(os.temp_dir(), 'vulpi-cli-resource-dirs-${os.getpid()}')
	os.rmdir_all(res_root) or {}
	defer { os.rmdir_all(res_root) or {} }
	os.mkdir_all(os.join_path(res_root, 'assets', 'fonts'))!
	os.write_file(os.join_path(res_root, 'v.mod'), "Module {\n\tname: 'resdemo'\n\tversion: '0.2.0'\n}\n")!
	os.write_file(os.join_path(res_root, 'main.v'), 'module main\nfn main() {}\n')!
	os.write_file(os.join_path(res_root, 'assets', 'fonts', 'inter.woff2'), 'woff2')!
	os.write_file(os.join_path(res_root, 'vulpi.config.json'),
		'{"bundle":{"resource_dirs":[{"src":"assets","dst":"web/assets"}]}}')!
	bplan := bundle_plan_format(res_root, 'bundle')!
	assert bplan.resource_dirs.len == 1
	bcfg := bundle_config(bplan)
	assert bcfg.effective_resources().len == 1
	assert bcfg.effective_resources()[0].dst == 'web/assets'
}

fn test_dev_environment_inheritance_and_before_dev_command() ! {
	// PRE-1: dev_child_environment preserves inherited environment variables while overlaying dev vars.
	base := {
		'HOME':            '/home/tester'
		'DISPLAY':         ':99'
		'WAYLAND_DISPLAY': 'wayland-0'
	}
	dev_env := dev_child_environment(base, 'http://127.0.0.1:5173', true)
	assert dev_env['HOME'] == '/home/tester'
	assert dev_env['DISPLAY'] == ':99'
	assert dev_env['WAYLAND_DISPLAY'] == 'wayland-0'
	assert dev_env['VULPI_DEV_URL'] == 'http://127.0.0.1:5173'
	assert dev_env['VULPI_DEVTOOLS'] == '1'

	// PRE-1: start_before_dev_command + wait_for_dev_url_ready + stop_before_dev_command lifecycle.
	tmp := os.join_path(os.temp_dir(), 'vulpi-cli-dev-cmd-${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }

	$if !windows {
		mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
		port := ln.addr()!.port()!
		defer { ln.close() or {} }
		mut proc := start_before_dev_command(tmp, 'sleep 15')!
		wait_for_dev_url_ready('http://127.0.0.1:${port}', 1500, mut proc)!
		stop_before_dev_command(mut proc)

		mut fail_proc := start_before_dev_command(tmp, 'exit 3')!
		mut early_exit := false
		wait_for_dev_url_ready('http://127.0.0.1:1', 1500, mut fail_proc) or {
			early_exit = err.msg().contains('beforeDevCommand exited')
		}
		stop_before_dev_command(mut fail_proc)
		assert early_exit
	}
}

fn test_m6_dev_hardening_and_staging() ! {
	// DEV-1: progress formatter
	assert format_dev_step(1, 4, 'Starting dev server...', -1) == '[1/4] Starting dev server...'
	assert format_dev_step(4, 4, 'Ready', 1250) == '[4/4] Ready (1.3s)'
	assert format_dev_elapsed(0) == '0.0s'

	// DEV-2: skip_frontend_build is false for build, true in dev_build_plan_for when dev_url != ''
	b_default := make_build_plan('/tmp/app', 'app')
	assert !b_default.skip_frontend_build
	d_with_url := dev_build_plan_for(DevPlan{
		project_dir:  '/tmp/app'
		project_name: 'app'
		dev_url:      'http://localhost:5173'
		output:       'target/debug/app'
		build_cmd:    ['v', '-o', 'target/debug/app', '.']
	})
	assert d_with_url.skip_frontend_build
	d_no_url := dev_build_plan_for(DevPlan{
		project_dir:  '/tmp/app'
		project_name: 'app'
		output:       'target/debug/app'
		build_cmd:    ['v', '-o', 'target/debug/app', '.']
	})
	assert !d_no_url.skip_frontend_build

	// DEV-6: initial build failure retry helper
	assert dev_should_retry_initial_build(1, false)
	assert !dev_should_retry_initial_build(1, true)
	assert !dev_should_retry_initial_build(0, false)
	assert parse_args(['dev', '--once'])!.once

	// DEV-4, DEV-5, DEV-9, CLI-1, CLI-2, CLI-6: config parsing, watchPaths/watchIgnore, symlink safety, dev staging
	root := os.join_path(os.temp_dir(), 'vulpi-cli-m6-dev-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	proj := os.join_path(root, 'proj')
	outside := os.join_path(root, 'outside')
	os.mkdir_all(os.join_path(proj, 'native'))!
	os.mkdir_all(os.join_path(proj, 'assets'))!
	os.mkdir_all(os.join_path(proj, 'bin'))!
	os.mkdir_all(os.join_path(proj, 'ignored'))!
	os.mkdir_all(outside)!
	os.write_file(os.join_path(proj, 'v.mod'), "Module {\n\tname: 'm6dev'\n\tversion: '0.22.0'\n}\n")!
	os.write_file(os.join_path(proj, 'main.v'), 'module main\nfn main() {}\n')!
	os.write_file(os.join_path(proj, 'native', 'shim.h'), '// header')!
	os.write_file(os.join_path(proj, 'native', 'shim.c'), '// c')!
	os.write_file(os.join_path(proj, 'native', 'shim.m'), '// objc')!
	os.write_file(os.join_path(proj, 'assets', 'prompt.txt'), 'prompt-data')!
	os.write_file(os.join_path(proj, 'ignored', 'skip.h'), '// skip')!
	os.write_file(os.join_path(outside, 'loop.h'), '// outside')!
	ext_name := $if windows { 'tool.exe' } $else { 'tool' }
	os.write_file(os.join_path(proj, 'bin', ext_name), 'tool-bin')!
	$if !windows {
		os.symlink(outside, os.join_path(proj, 'sym_loop'))!
	}

	cfg_json := '{
  "name": "m6dev",
  "version": "0.22.0",
  "resources": ["assets/prompt.txt"],
  "build": {
    "devUrl": "http://127.0.0.1:5173",
    "devStopTimeoutMs": 4500,
    "watchPaths": ["assets"],
    "watchIgnore": ["ignored"],
    "beforeBuildCommand": ["echo one", "echo two"],
    "beforeDevCommand": ["echo dev"],
    "vFlags": { "default": "-d custom_def", "dev": ["-g"], "release": ["-d", "rel_flag"] }
  },
  "bundle": {
    "external_bins": ["bin/${ext_name}"],
    "minimum_system_version": "13.0"
  }
}'
	os.write_file(os.join_path(proj, 'vulpi.config.json'), cfg_json)!
	cfg := load_project_config(proj)!
	assert cfg.dev_stop_timeout_ms == 4500
	assert cfg.deprecated_top_level_resources
	assert cfg.bundle.resources.len == 1
	assert cfg.v_flags_for_profile('dev') == ['-d', 'custom_def', '-g']
	assert cfg.v_flags_for_profile('release') == ['-d', 'custom_def', '-d', 'rel_flag']

	// CLI-2: unified shell/list invocations
	shell_inv := resolve_command_invocations(['echo a && echo b'])
	assert shell_inv.len == 1 && (shell_inv[0].contains('-c') || shell_inv[0].contains('/C'))
	argv_inv := resolve_command_invocations(['npm', 'run', 'build'])
	assert argv_inv == [['npm', 'run', 'build']]
	multi_inv := resolve_command_invocations(['npm run lint', 'npm run build'])
	assert multi_inv.len == 2

	// DEV-5: watch snapshot detects .h/.c/.m & watchPaths, respects watchIgnore, never follows symlinks
	snap := collect_watch_snapshot_with_config(proj, cfg.watch_paths, cfg.watch_ignore)
	assert 'native/shim.h' in snap
	assert 'native/shim.c' in snap
	assert 'native/shim.m' in snap
	assert 'assets/prompt.txt' in snap
	assert 'ignored/skip.h' !in snap
	assert 'sym_loop/loop.h' !in snap

	// DEV-9: dev staging copies bundle.resources and bundle.external_bins
	dev_out := 'target/debug/m6dev'
	staged := stage_dev_resources_and_bins(proj, dev_out, cfg, host_os_name(), host_arch_name())!
	assert 'resources/assets/prompt.txt' in staged
	assert ext_name in staged
	assert os.read_file(os.join_path(proj, 'target', 'debug', 'resources', 'assets', 'prompt.txt'))! == 'prompt-data'
	assert os.read_file(os.join_path(proj, 'target', 'debug', ext_name))! == 'tool-bin'

	// DEV-3 & DEV-4: cleanup_dev_processes stops child, before_proc, and removes .vulpi/dev-url
	$if !windows {
		marker := write_dev_url_marker(proj, 'http://127.0.0.1:5173')!
		assert os.is_file(marker)
		mut bproc := start_before_dev_command(proj, 'sleep 15')!
		mut cproc := os.new_process('/bin/sh')
		cproc.set_args(['-c', 'sleep 15'])
		cproc.run()
		cleanup_dev_processes(proj, mut cproc, mut bproc, 200)
		assert !os.is_file(marker)
	}
}

fn test_m6_sec5_sec11_cli3_to_cli11_and_pkg9() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-cli-m6-cmds-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	// SEC-5: permissions validate rejects schema-invalid manifest with exit 1
	bad_perm_proj := os.join_path(root, 'bad-perms')
	os.mkdir_all(bad_perm_proj)!
	os.write_file(os.join_path(bad_perm_proj, 'vulpi.capabilities.json'),
		'{"version":"1","capabilities":[{"command":"fs.read"}]}')!
	assert run_cli(['vulpi', 'permissions', 'validate', bad_perm_proj]) == 1
	assert run_cli(['vulpi', 'permissions', 'validate', bad_perm_proj, '--json']) == 1

	// SEC-11 & CLI-11: vulpi migrate exact mapping + findings + unknown permissions grant nothing
	tauri_proj := os.join_path(root, 'tauri-exact')
	os.mkdir_all(os.join_path(tauri_proj, 'src-tauri', 'capabilities'))!
	os.mkdir_all(os.join_path(tauri_proj, 'src-tauri', 'src'))!
	os.write_file(os.join_path(tauri_proj, 'src-tauri', 'tauri.conf.json'),
		'{"productName":"ExactApp","identifier":"com.example.exact","version":"1.0.0","app":{"windows":[{"label":"main","visible":false,"dragDropEnabled":false,"minWidth":600,"minHeight":400}],"security":{"csp":"default-src \'self\'"}},"bundle":{"resources":["prompts/*"]},"plugins":{"custom-plug":{}}}')!
	os.write_file(os.join_path(tauri_proj, 'src-tauri', 'capabilities', 'default.json'),
		'{"permissions":["fs:allow-write-text-file","custom:unknown-perm"]}')!
	os.write_file(os.join_path(tauri_proj, 'src-tauri', 'src', 'lib.rs'),
		'#[tauri::command]\nfn my_cmd() {}\nfn setup() { builder.register_uri_scheme_protocol("myapp", |_, _| {}); }\n')!
	os.write_file(os.join_path(tauri_proj, 'src-tauri', 'Cargo.toml'),
		'[dependencies]\ntauri-plugin-shell = "2"\n')!
	rep := analyze_migration(tauri_proj, 'tauri')!
	assert rep.vulpi_config_json.contains('"fs.write"')
	assert !rep.vulpi_config_json.contains('"fs.read"')
	assert !rep.vulpi_config_json.contains('"fs.list"')
	assert !rep.vulpi_config_json.contains('"fs.stat"')
	assert !rep.vulpi_config_json.contains('unknown-perm')
	assert rep.findings.any(it.message.contains('Granted Vulpi capability "fs.write"'))
	assert rep.findings.any(it.message.contains('Unrecognized Tauri permission "custom:unknown-perm"'))
	assert rep.findings.any(it.message.contains('#[tauri::command]') && it.message.contains('my_cmd'))
	assert rep.findings.any(it.message.contains('URI scheme'))
	assert rep.findings.any(it.message.contains('bundle.resources'))
	assert rep.findings.any(it.message.contains('window.visible'))
	assert rep.findings.any(it.message.contains('app.security.csp'))
	assert rep.findings.any(it.message.contains('tauri-plugin-shell'))

	// CLI-3: module version mismatch detection
	mod_root := os.join_path(root, 'vmodules')
	os.mkdir_all(os.join_path(mod_root, 'vulpi', 'webview'))!
	os.write_file(os.join_path(mod_root, 'vulpi', 'v.mod'),
		"Module {\n\tname: 'vulpi'\n\tversion: '0.19.0'\n}\n")!
	old_vmods := os.getenv('VMODULES')
	defer { os.setenv('VMODULES', old_vmods, true) }
	os.setenv('VMODULES', mod_root, true)
	mut mismatch_err := ''
	check_vulpi_module_version(root, false) or { mismatch_err = err.msg() }
	assert mismatch_err.contains('0.19.0') && mismatch_err.contains(cli_version)
	check_vulpi_module_version(root, true)!
	os.write_file(os.join_path(mod_root, 'vulpi', 'v.mod'),
		"Module {\n\tname: 'vulpi'\n\tversion: '${cli_version}'\n}\n")!
	check_vulpi_module_version(root, false)!

	// CLI-5: desktop target triples + host mismatch diagnostics + PKG-9 minimum_system_version
	tos, tarch := parse_target_triple('darwin-arm64')!
	assert tos == 'macos' && tarch == 'arm64'
	mut host_err := ''
	validate_target_host_compatibility('windows-x86_64', 'linux', 'x86_64') or {
		host_err = err.msg()
	}
	assert host_err.contains('cannot compile desktop target')
	mac_plan := make_build_plan_with_config('/tmp/app', 'app', '.', 'release', 'darwin-arm64',
		false, 'clang', VulpiProjectConfig{
			bundle: VulpiBundleConfig{
				minimum_system_version: '13.0'
			}
		})!
	assert mac_plan.build_cmd.join(' ').contains('-arch arm64')
	cflags_idx := mac_plan.build_cmd.index('-cflags')
	ldflags_idx := mac_plan.build_cmd.index('-ldflags')
	assert cflags_idx >= 0
		&& mac_plan.build_cmd[cflags_idx + 1].contains('-mmacosx-version-min=13.0')
	assert ldflags_idx >= 0
		&& mac_plan.build_cmd[ldflags_idx + 1].contains('-mmacosx-version-min=13.0')

	// CLI-7 & CLI-8: check excludes node_modules/target/hidden dirs and creates empty assets stub when stale
	chk_proj := os.join_path(root, 'chk-proj')
	os.mkdir_all(os.join_path(chk_proj, 'node_modules', 'bad'))!
	os.mkdir_all(os.join_path(chk_proj, 'target', 'debug'))!
	os.mkdir_all(os.join_path(chk_proj, '.vulpi'))!
	os.write_file(os.join_path(chk_proj, 'v.mod'), "Module {\n\tname: 'chkproj'\n\tversion: '0.1.0'\n}\n")!
	os.write_file(os.join_path(chk_proj, 'main.v'), 'module main\nfn main() {}\n')!
	os.write_file(os.join_path(chk_proj, 'node_modules', 'bad', 'bad_test.v'), 'syntax error')!
	os.write_file(os.join_path(chk_proj, 'target', 'debug', 'old_test.v'), 'syntax error')!
	os.write_file(os.join_path(chk_proj, 'vulpi_assets_gen.v'),
		"module main\nfn x() { _ = \$embed_file('dist/missing.js') }\n")!
	cplan := check_plan(chk_proj)!
	assert !cplan.fmt_cmd.join(' ').contains('node_modules')
	assert !cplan.test_cmd.join(' ').contains('node_modules')
	assert is_assets_gen_stale(chk_proj)
	ensure_empty_assets_stub(chk_proj, 'main.v', false)!
	assert !is_assets_gen_stale(chk_proj)

	// CLI-9: vulpi capabilities prints project manifest summary when present
	cap_proj := os.join_path(root, 'cap-proj')
	os.mkdir_all(cap_proj)!
	os.write_file(os.join_path(cap_proj, 'vulpi.capabilities.json'),
		'{"app_id":"com.example.cap","allow":[{"window":"main","command":"app.ping","origins":["vulpi://localhost"]}]}')!
	summary := project_capabilities_summary(cap_proj, false) or {
		assert false, 'expected project capabilities summary'
		''
	}
	assert summary.contains('com.example.cap') && summary.contains('main:app.ping')
	assert warn_deprecated_localhost_origin(cap_proj).len == 1

	// CLI-10 & V-5: desktop-only doctor skips Android/javac; checks tcc/libgc
	desk_proj := os.join_path(root, 'desk-only')
	os.mkdir_all(desk_proj)!
	os.write_file(os.join_path(desk_proj, 'vulpi.config.json'),
		'{"name":"deskonly","version":"0.1.0"}')!
	desk_checks := run_doctor_for_project(desk_proj, '')
	assert !desk_checks.any(it.name == 'android_sdk' || it.name == 'javac')
	assert desk_checks.any(it.name == 'v_tcc_libgc')
	missing_tcc := check_tcc_and_libgc_from_v_exe('')
	assert missing_tcc.name == 'v_tcc_libgc'
}

fn test_audit_public_docs_vsh_command() {
	script := audit_public_docs_script_path('/tmp/vulpi-proj')
	assert script == os.join_path('/tmp/vulpi-proj', 'tools', 'audit_public_docs.vsh')
	cmd := audit_public_docs_cmd(script)
	assert cmd.len == 5
	assert cmd[1] == '-no-parallel'
	assert cmd[2] == 'run'
	assert cmd[3] == script
	assert cmd[4] == '--summary'
}
