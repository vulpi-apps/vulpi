module main

import os

fn make_solid_gradient_rgba(w int, h int) RgbaImage {
	mut pixels := []u8{len: w * h * 4}
	for y in 0 .. h {
		for x in 0 .. w {
			idx := (y * w + x) * 4
			pixels[idx] = u8((x * 255) / if w > 1 { w - 1 } else { 1 })
			pixels[idx + 1] = u8((y * 255) / if h > 1 { h - 1 } else { 1 })
			pixels[idx + 2] = u8(180)
			pixels[idx + 3] = u8(255)
		}
	}
	return RgbaImage{
		width:  w
		height: h
		pixels: pixels
	}
}

fn test_toolchain_and_module_verification_all_three_cases() {
	root := os.join_path(os.temp_dir(), 'vulpi_w3t3_tc_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	old_override := os.getenv(toolchain_override_env_var)
	defer { os.setenv(toolchain_override_env_var, old_override, true) }
	os.setenv(toolchain_override_env_var, '', true)

	// Case 1: Missing Vulpi module fails clearly with actionable message.
	missing_rep := verify_toolchain_and_module(root,
		v_version_override:   'V ${tested_v_version} ${tested_v_short_commit}'
		module_root_override: ''
	)
	assert !missing_rep.ok
	assert missing_rep.module_missing
	assert missing_rep.errors.any(it.contains('vulpi module not found')
		&& it.contains('v install --git'))

	// Explicit override allows framework developers to proceed.
	missing_ov := verify_toolchain_and_module(root,
		allow_mismatch:       true
		v_version_override:   'V ${tested_v_version} ${tested_v_short_commit}'
		module_root_override: ''
	)
	assert missing_ov.ok
	assert missing_ov.overridden

	// Case 2: Untested V compiler warns by default and fails under --locked.
	v_warn := verify_toolchain_and_module(root,
		locked:               false
		v_version_override:   'V 0.5.2 deadbee'
		module_root_override: os.real_path(os.join_path(@DIR, '..', '..'))
	)
	assert v_warn.ok
	assert !v_warn.v_matches_tested
	assert v_warn.warnings.any(it.contains('V compiler mismatch') && it.contains(tested_v_short_commit))

	v_locked := verify_toolchain_and_module(root,
		locked:               true
		v_version_override:   'V 0.5.2 deadbee'
		module_root_override: os.real_path(os.join_path(@DIR, '..', '..'))
	)
	assert !v_locked.ok
	assert v_locked.errors.any(it.contains('V compiler mismatch'))

	// Env override permits untested V compiler even with --locked.
	os.setenv(toolchain_override_env_var, '1', true)
	v_env_ov := verify_toolchain_and_module(root,
		locked:               true
		v_version_override:   'V 0.5.2 deadbee'
		module_root_override: os.real_path(os.join_path(@DIR, '..', '..'))
	)
	assert v_env_ov.ok
	os.setenv(toolchain_override_env_var, '', true)

	// Case 3: Same-version Vulpi module at a different commit/content hash.
	drifted_mod := os.join_path(root, 'drifted_vulpi')
	os.mkdir_all(os.join_path(drifted_mod, 'plugins', 'adapters'))!
	os.mkdir_all(os.join_path(drifted_mod, 'capabilities'))!
	os.mkdir_all(os.join_path(drifted_mod, 'ipc'))!
	os.mkdir_all(os.join_path(drifted_mod, 'webview'))!
	os.write_file(os.join_path(drifted_mod, 'v.mod'),
		"Module {\n\tname: 'vulpi'\n\tversion: '${cli_version}'\n}\n")!
	os.write_file(os.join_path(drifted_mod, 'plugins', 'adapters', 'commands.manifest'),
		'builtin:ipc.cancel\nadapter:drifted.cmd\n')!
	os.write_file(os.join_path(drifted_mod, 'capabilities', 'capabilities.v'), 'module capabilities\n')!
	os.write_file(os.join_path(drifted_mod, 'ipc', 'ipc.v'), 'module ipc\n')!

	drift_warn := verify_toolchain_and_module(root,
		locked:               false
		v_version_override:   'V ${tested_v_version} ${tested_v_short_commit}'
		module_root_override: drifted_mod
	)
	assert drift_warn.ok
	assert drift_warn.module_fingerprint_mismatch
	assert drift_warn.warnings.any(it.contains('content mismatch'))

	drift_locked := verify_toolchain_and_module(root,
		locked:               true
		v_version_override:   'V ${tested_v_version} ${tested_v_short_commit}'
		module_root_override: drifted_mod
	)
	assert !drift_locked.ok
	assert drift_locked.errors.any(it.contains('content mismatch'))

	// Exact match against current repo passes even with --locked.
	repo_root := os.real_path(os.join_path(@DIR, '..', '..'))
	exact_rep := verify_toolchain_and_module(root,
		locked:               true
		v_version_override:   'V ${tested_v_version} ${tested_v_short_commit}'
		module_root_override: repo_root
	)
	assert exact_rep.ok
	assert exact_rep.v_matches_tested
	assert !exact_rep.module_fingerprint_mismatch
	assert exact_rep.warnings.len == 0
	assert exact_rep.errors.len == 0

	// CLI parser recognizes --locked and --allow-toolchain-mismatch on build and run.
	p_build := parse_args(['build', '--locked', root])!
	assert p_build.command == 'build' && p_build.locked
	p_run := parse_args(['run', '--locked', '--allow-toolchain-mismatch', root])!
	assert p_run.command == 'run' && p_run.locked && p_run.allow_version_mismatch
}

fn test_icon_generator_rejects_small_and_non_square_inputs() {
	root := os.join_path(os.temp_dir(), 'vulpi_w3t3_icon_err_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	small_png := os.join_path(root, 'small.png')
	os.write_file_array(small_png, encode_png_bytes(make_solid_gradient_rgba(128, 128))!)!
	mut small_err := ''
	_ = generate_platform_icons(source_path: small_png, output_dir: os.join_path(root, 'out1')) or {
		small_err = err.msg()
		IconGenerateResult{}
	}
	assert small_err.contains('too small')

	rect_png := os.join_path(root, 'rect.png')
	os.write_file_array(rect_png, encode_png_bytes(make_solid_gradient_rgba(1024, 512))!)!
	mut rect_err := ''
	_ = generate_platform_icons(source_path: rect_png, output_dir: os.join_path(root, 'out2')) or {
		rect_err = err.msg()
		IconGenerateResult{}
	}
	assert rect_err.contains('square')
}

fn test_icon_generator_deterministic_outputs_and_bundler_integration() {
	root := os.join_path(os.temp_dir(), 'vulpi_w3t3_icon_ok_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	// Create a valid 1024x1024 PNG source image.
	src_png := os.join_path(root, 'source-1024.png')
	os.write_file_array(src_png, encode_png_bytes(make_solid_gradient_rgba(1024, 1024))!)!

	out_a := os.join_path(root, 'icons')
	out_b := os.join_path(root, 'icons_verify')

	// Create a minimal Vulpi project so --update-config and bundling both run end-to-end.
	os.write_file(os.join_path(root, 'v.mod'),
		"Module {\n\tname: 'icondemo'\n\tversion: '1.0.0'\n\tdescription: 'Icon demo app'\n}\n")!
	os.write_file(os.join_path(root, 'vulpi.config.json'),
		'{"name":"icondemo","version":"1.0.0","app_id":"dev.vulpi.icondemo"}\n')!

	res_a := generate_platform_icons(
		source_path:   src_png
		output_dir:    out_a
		project_dir:   root
		update_config: true
	)!
	res_b := generate_platform_icons(
		source_path: src_png
		output_dir:  out_b
		project_dir: root
	)!

	assert res_a.source_width == 1024 && res_a.source_height == 1024
	assert res_a.config_updated
	assert res_a.files == res_b.files
	assert res_a.files.len >= 45

	// Determinism: every generated file matches byte-for-byte across independent runs.
	for rel in res_a.files {
		a_bytes := os.read_bytes(os.join_path(out_a, rel))!
		b_bytes := os.read_bytes(os.join_path(out_b, rel))!
		assert a_bytes == b_bytes, 'non-deterministic icon output for ${rel}'
	}

	// Verify PNG dimensions, ICO header, ICNS header, Android adaptive XML, iOS Contents.json.
	png32 := decode_png_bytes(os.read_bytes(os.join_path(out_a, '32x32.png'))!)!
	assert png32.width == 32 && png32.height == 32
	png256 := decode_png_bytes(os.read_bytes(os.join_path(out_a, '128x128@2x.png'))!)!
	assert png256.width == 256 && png256.height == 256
	android_fg := decode_png_bytes(os.read_bytes(os.join_path(out_a, 'android', 'mipmap-xxxhdpi',
		'ic_launcher_foreground.png'))!)!
	assert android_fg.width == 432 && android_fg.height == 432
	ios_1024_bytes := os.read_bytes(os.join_path(out_a, 'ios', 'AppIcon.appiconset',
		'AppIcon-1024x1024@1x.png'))!
	assert ios_1024_bytes[25] == 2 // IHDR color_type == 2 (opaque RGB, no alpha for App Store)
	ios_1024 := decode_png_bytes(ios_1024_bytes)!
	assert ios_1024.width == 1024 && ios_1024.height == 1024

	ico_bytes := os.read_bytes(os.join_path(out_a, 'icon.ico'))!
	assert ico_bytes.len > 100
	assert ico_bytes[0] == 0 && ico_bytes[1] == 0 && ico_bytes[2] == 1 && ico_bytes[3] == 0
	assert ico_bytes[4] == 7 && ico_bytes[5] == 0

	icns_bytes := os.read_bytes(os.join_path(out_a, 'icon.icns'))!
	assert icns_bytes[0..4].bytestr() == 'icns'
	assert int(read_be_u32(icns_bytes, 4)) == icns_bytes.len
	assert icns_bytes.bytestr().contains('ic07') && icns_bytes.bytestr().contains('ic10')

	android_xml := os.read_file(os.join_path(out_a, 'android', 'mipmap-anydpi-v26',
		'ic_launcher.xml'))!
	assert android_xml.contains('<adaptive-icon')
	ios_json := os.read_file(os.join_path(out_a, 'ios', 'AppIcon.appiconset', 'Contents.json'))!
	assert ios_json.contains('AppIcon-1024x1024@1x.png')

	// Verify updated vulpi.config.json passes schema validation and feeds bundle materializers.
	cfg_raw := os.read_file(os.join_path(root, 'vulpi.config.json'))!
	schema_issues := validate_json_against_schema(cfg_raw, 'config', 'vulpi.config.json')
	assert schema_issues.len == 0, 'unexpected schema issues: ${schema_issues}'

	cfg := load_project_config(root)!
	assert cfg.bundle.icon == 'icons/icon.png'
	assert cfg.bundle.icns == 'icons/icon.icns'
	assert cfg.bundle.ico == 'icons/icon.ico'

	// Stage dummy built binaries and run bundle + app + windows packagers with the generated icons.
	os.mkdir_all(os.join_path(root, 'target', 'release'))!
	os.write_file(os.join_path(root, 'target', 'release', 'icondemo'), 'ELF-BIN')!
	os.write_file(os.join_path(root, 'target', 'release', 'icondemo.exe'), 'PE-BIN')!
	vmod := os.read_file(os.join_path(root, 'v.mod'))!

	linux_plan := make_bundle_plan_with_config(root, 'icondemo', vmod, '', 'bundle', cfg, false)!
	linux_written := run_bundle_plan_format_with_options(linux_plan, true)!
	assert linux_written.any(it.contains('icon.png'))

	mac_plan := make_bundle_plan_with_config(root, 'icondemo', vmod, '', 'app', cfg, false)!
	mac_written := run_bundle_plan_format_with_options(mac_plan, true)!
	assert mac_written.any(it.contains('.icns'))

	win_plan := make_bundle_plan_with_config(root, 'icondemo', vmod, '', 'windows', cfg, true)!
	win_written := run_bundle_plan_format_with_options(win_plan, true)!
	assert win_written.any(it.contains('.ico'))

	// CLI parser recognizes `vulpi icon <src> --output <dir> --update-config`.
	p_icon := parse_args(['icon', src_png, '--output', out_a, '--update-config', '--json'])!
	assert p_icon.command == 'icon'
	assert p_icon.target == src_png
	assert p_icon.out_path == out_a
	assert p_icon.write_files && p_icon.json
}

fn test_vulpi_config_schema_accepts_declarative_cli_section() {
	valid_cfg := '{
  "name": "demo",
  "version": "1.0.0",
  "cli": {
    "description": "Demo CLI",
    "args": [
      {"name": "minimized", "short": "m", "description": "Start minimized"},
      {"name": "file", "index": 1, "description": "File to open"}
    ],
    "subcommands": {
      "open": {
        "description": "Open files",
        "args": [{"name": "files", "index": 1, "multiple": true}]
      }
    }
  }
}'
	issues := validate_json_against_schema(valid_cfg, 'config', 'vulpi.config.json')
	assert issues.len == 0, 'unexpected schema issues: ${issues}'

	invalid_cfg := '{"name":"demo","cli":{"unknownField":true}}'
	bad_issues := validate_json_against_schema(invalid_cfg, 'config', 'vulpi.config.json')
	assert bad_issues.any(it.path == r'$.cli.unknownField')
}
