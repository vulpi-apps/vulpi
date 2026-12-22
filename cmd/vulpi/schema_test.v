module main

import json2
import os
import vulpi.bundler

fn schema_props_keys(schema_raw string) []string {
	doc := json2.decode[json2.Any](schema_raw) or { return []string{} }
	root := doc.as_map()
	props := root['properties'] or { return []string{} }
	return props.as_map().keys()
}

fn schema_def_props_keys(schema_raw string, def_name string) []string {
	doc := json2.decode[json2.Any](schema_raw) or { return []string{} }
	root := doc.as_map()
	defs := (root[r'$defs'] or { return []string{} }).as_map()
	def_obj := (defs[def_name] or { return []string{} }).as_map()
	props := def_obj['properties'] or { return []string{} }
	return props.as_map().keys()
}

fn test_embedded_schemas_match_disk_files_and_ids() {
	expected := {
		'config':            ['vulpi.config.schema.json', vulpi_config_schema_uri]
		'capabilities':      ['capabilities.schema.json', vulpi_capabilities_schema_uri]
		'updater':           ['updater.schema.json', vulpi_updater_schema_uri]
		'resource-manifest': ['resource-manifest.schema.json', vulpi_resource_manifest_schema_uri]
	}
	repo_root := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	for name, meta in expected {
		embedded := embedded_schema_json(name)!
		disk_path := os.join_path(repo_root, 'schemas', 'v1', meta[0])
		assert os.is_file(disk_path), 'missing ${disk_path}'
		on_disk := os.read_file(disk_path)!
		assert embedded == on_disk, 'embedded schema drift detected for ${meta[0]}'

		decoded := json2.decode[json2.Any](embedded)!.as_map()
		assert (decoded[r'$schema'] or { json2.Any('') }).str() == 'https://json-schema.org/draft/2020-12/schema'
		assert (decoded[r'$id'] or { json2.Any('') }).str() == meta[1]
	}
}

fn test_schema_zero_drift_vulpi_config_and_bundler_fields() {
	cfg_schema := embedded_schema_json('config')!
	top_keys := schema_props_keys(cfg_schema)
	for required_top in [r'$schema', 'app_id', 'id', 'identifier', 'name', 'version', 'description',
		'entry', 'dist_dir', 'distDir', 'dev_url', 'devUrl', 'frontend_build', 'frontendBuild',
		'buildCmd', 'app', 'build', 'window', 'windows', 'webview', 'capabilities', 'plugins',
		'bundle', 'bundler', 'updater', 'security', 'mobile', 'cef', 'resources'] {
		assert required_top in top_keys, 'missing top-level property "${required_top}" in vulpi.config.schema.json'
	}
	bundle_keys := schema_def_props_keys(cfg_schema, 'bundleConfig')
	for required_bundle in ['bundle_id', 'id', 'identifier', 'icon', 'icns', 'ico', 'architecture',
		'maintainer', 'category', 'mime_types', 'license', 'homepage', 'webview2_loader',
		'webview2_bootstrapper', 'entitlements', 'codesign_identity', 'notarize_profile',
		'wix_upgrade_code', 'formats', 'bundle_media_framework', 'assets_car', 'external_bins',
		'dmg_background', 'dmg_window_width', 'dmg_window_height', 'dmg_icon_size', 'dmg_app_x',
		'dmg_app_y', 'dmg_applications_x', 'dmg_applications_y', 'emit_dpi_manifest',
		'deterministic_timestamp'] {
		assert required_bundle in bundle_keys, 'missing bundleConfig property "${required_bundle}" in vulpi.config.schema.json'
	}
	win_keys := schema_def_props_keys(cfg_schema, 'windowOptions')
	assert 'visible' in win_keys
	cfg_doc := json2.decode[json2.Any](cfg_schema)!.as_map()
	wv_props := (((cfg_doc['properties'] or { json2.Any('') }).as_map()['webview'] or {
		json2.Any('')
	}).as_map()['properties'] or { json2.Any('') }).as_map()
	assert 'disable_webrtc' in wv_props
	assert 'disable_link_preconnect' in wv_props
}

fn test_schema_zero_drift_capabilities_updater_and_resource_manifest() {
	cap_schema := embedded_schema_json('capabilities')!
	cap_keys := schema_props_keys(cap_schema)
	for k in [r'$schema', 'app_id', 'id', 'identifier', 'name', 'version', 'entry', 'app',
		'capabilities', 'allow', 'deny', 'permissions', 'windows', 'allowed_origins',
		'http_allowed_hosts', 'http', 'path_scopes', 'fs', 'navigation_allowlist', 'csp', 'remote',
		'remote_content', 'security', 'grants'] {
		assert k in cap_keys, 'missing property "${k}" in capabilities.schema.json'
	}
	rule_keys := schema_def_props_keys(cap_schema, 'permissionRule')
	for k in ['window', 'command', 'commands', 'scopes', 'paths', 'origins', 'expires', 'effect'] {
		assert k in rule_keys, 'missing permissionRule field "${k}"'
	}
	grant_keys := schema_def_props_keys(cap_schema, 'dynamicGrant')
	for k in ['id', 'path', 'mode', 'persistent', 'webview_id', 'expires_at', 'created_at'] {
		assert k in grant_keys, 'missing dynamicGrant field "${k}"'
	}

	upd_schema := embedded_schema_json('updater')!
	upd_keys := schema_props_keys(upd_schema)
	for k in [r'$schema', 'version', 'pub_date', 'notes', 'url', 'sha256', 'channel', 'key_id',
		'signature', 'platforms'] {
		assert k in upd_keys, 'missing property "${k}" in updater.schema.json'
	}

	res_schema := embedded_schema_json('resource-manifest')!
	res_keys := schema_props_keys(res_schema)
	for k in [r'$schema', 'version', 'base_dir', 'files'] {
		assert k in res_keys, 'missing property "${k}" in resource-manifest.schema.json'
	}
	entry_keys := schema_def_props_keys(res_schema, 'fileEntryObject')
	for k in ['path', 'sha256', 'size', 'mime_type', 'executable'] {
		assert k in entry_keys, 'missing fileEntryObject field "${k}"'
	}
}

fn test_schema_validation_accepts_dollar_schema_and_rejects_bad_configs() {
	valid_cfg := '{"\$schema":"${vulpi_config_schema_uri}","app_id":"dev.vulpi.demo","name":"demo","version":"0.14.0","distDir":"dist","plugins":["fs","storage"],"capabilities":["fs.read"],"bundler":{"formats":["deb","dmg","nsis"],"bundle_media_framework":true,"assets_car":"assets/Assets.car","external_bins":["bin/helper"]},"updater":{"active":true,"channel":"stable","endpoints":["https://releases.example.com/latest.json"]},"mobile":{"orientation":"portrait"},"cef":{"enabled":false}}'
	cfg_issues := validate_json_against_schema(valid_cfg, 'config', 'vulpi.config.json')
	assert cfg_issues.len == 0, 'unexpected issues: ${cfg_issues}'

	// Parser still accepts vulpi.config.json with $schema cleanly
	root := os.join_path(os.temp_dir(), 'vulpi-schema-check-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(root)!
	os.write_file(os.join_path(root, 'v.mod'), "Module {\n\tname: 'demo'\n\tversion: '0.14.0'\n}\n")!
	os.write_file(os.join_path(root, 'main.v'), 'fn main() {}\n')!
	os.write_file(os.join_path(root, 'vulpi.config.json'), valid_cfg)!
	loaded := load_project_config(root)!
	assert loaded.app_id == 'dev.vulpi.demo'
	assert loaded.plugins == ['fs', 'storage']
	assert loaded.bundle.bundle_media_framework

	// Unknown field + invalid enum rejected cleanly
	bad_cfg := '{"\$schema":"${vulpi_config_schema_uri}","unknown_typo":1,"bundler":{"architecture":"sparc","dmg_window_width":0}}'
	bad_issues := validate_json_against_schema(bad_cfg, 'config', 'vulpi.config.json')
	assert bad_issues.any(it.path == r'$.unknown_typo')
	assert bad_issues.any(it.path == r'$.bundler.architecture')
	assert bad_issues.any(it.path == r'$.bundler.dmg_window_width')

	// Valid config with window.visible, webview.disable_webrtc, webview.disable_link_preconnect
	hardened_cfg := '{"\$schema":"${vulpi_config_schema_uri}","app_id":"dev.vulpi.demo","name":"demo","version":"0.14.0","window":{"visible":false},"webview":{"disable_webrtc":true,"disable_link_preconnect":true}}'
	hardened_issues := validate_json_against_schema(hardened_cfg, 'config', 'vulpi.config.json')
	assert hardened_issues.len == 0, 'unexpected hardened config issues: ${hardened_issues}'

	// Updater validation rejects http:// and bad sha256, and rejects platforms-only without top-level url/sha256
	bad_upd := '{"version":"1.0.0","url":"http://insecure.example.com/app.tar.gz","sha256":"short"}'
	upd_issues := validate_json_against_schema(bad_upd, 'updater', 'latest.json')
	assert upd_issues.any(it.path == r'$.url')
	assert upd_issues.any(it.path == r'$.sha256')
	platforms_only_upd := '{"version":"1.0.0","platforms":{"linux-x86_64":{"url":"https://example.com/a.tar.gz","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}}}'
	plat_upd_issues := validate_json_against_schema(platforms_only_upd, 'updater', 'latest.json')
	assert plat_upd_issues.any(it.path == r'$.url')
	assert plat_upd_issues.any(it.path == r'$.sha256')

	// Invalid regex pattern fails closed (returns false, never true).
	assert !matches_schema_pattern('anything', '[unclosed-regex')

	// Resource manifest supports both array and map, and rejects path traversal
	ok_res := '{"\$schema":"${vulpi_resource_manifest_schema_uri}","files":[{"path":"assets/app.txt","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","size":14}]}'
	assert validate_json_against_schema(ok_res, 'resource-manifest', 'manifest.json').len == 0
	bad_res := '{"files":{"../escape":{"sha256":"not-hex","size":1}}}'
	res_issues := validate_json_against_schema(bad_res, 'resource-manifest', 'manifest.json')
	assert res_issues.len > 0

	// verify_bundle_manifest also tolerates $schema cleanly
	os.mkdir_all(os.join_path(root, 'assets'))!
	asset := os.join_path(root, 'assets', 'app.txt')
	os.write_file(asset, 'hello-manifest')!
	sha := bundler.compute_sha256_file(asset)!
	os.write_file(os.join_path(root, 'manifest.json'),
		'{"\$schema":"${vulpi_resource_manifest_schema_uri}","files":[{"path":"assets/app.txt","sha256":"${sha}","size":14}]}')!
	assert verify_bundle_manifest(root, 'manifest.json')! == 1
}

fn test_vulpi_schema_cli_default_emission_and_check_integration() {
	root := os.join_path(os.temp_dir(), 'vulpi-schema-cli-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(root)!

	// CLI schema listing & export
	assert parse_args(['schema'])!.command == 'schema'
	s_arg := parse_args(['schema', 'config', '--out', 'out.json'])!
	assert s_arg.command == 'schema' && s_arg.subcommand == 'config' && s_arg.out_path == 'out.json'
	assert resolve_schema_name('latest.json')! == 'updater'
	assert resolve_schema_name('manifest.json')! == 'resource-manifest'
	assert parse_args(['schema', 'capabilities'])!.subcommand == 'capabilities'
	assert parse_args(['schema', 'updater'])!.subcommand == 'updater'
	assert parse_args(['schema', 'resource-manifest'])!.subcommand == 'resource-manifest'
	assert run_cli(['vulpi', 'schema']) == 0
	assert run_cli(['vulpi', 'schema', '--json']) == 0
	assert run_cli(['vulpi', 'schema', 'config']) == 0
	assert run_cli(['vulpi', 'schema', 'capabilities']) == 0
	assert run_cli(['vulpi', 'schema', 'updater']) == 0
	assert run_cli(['vulpi', 'schema', 'resource-manifest']) == 0

	export_dir := os.join_path(root, 'exported')
	assert run_cli(['vulpi', 'schema', '--out', export_dir]) == 0
	assert os.is_file(os.join_path(export_dir, 'vulpi.config.schema.json'))
	assert os.is_file(os.join_path(export_dir, 'capabilities.schema.json'))
	assert os.is_file(os.join_path(export_dir, 'updater.schema.json'))
	assert os.is_file(os.join_path(export_dir, 'resource-manifest.schema.json'))

	// Default generated templates include $schema and pass schema validation
	caps_tpl := default_capabilities_manifest_json(root)
	assert caps_tpl.contains(vulpi_capabilities_schema_uri)
	assert validate_json_against_schema(caps_tpl, 'capabilities', 'vulpi.capabilities.json').len == 0

	proj := os.join_path(root, 'demo')
	os.mkdir_all(proj)!
	os.write_file(os.join_path(proj, 'v.mod'), "Module {\n\tname: 'demo'\n\tversion: '0.1.0'\n\tdependencies: []\n}\n")!
	os.write_file(os.join_path(proj, 'main.v'), 'fn main() {}\n')!
	mutate_project_plugins(proj, 'add', 'fs')!
	generated_cfg := os.read_file(os.join_path(proj, 'vulpi.config.json'))!
	assert generated_cfg.contains(vulpi_config_schema_uri)
	assert validate_project_json_files(proj).len == 0

	// Bad capabilities/*.json fails `vulpi check` before invoking V
	os.mkdir_all(os.join_path(proj, 'capabilities'))!
	os.write_file(os.join_path(proj, 'capabilities', 'bad.json'), '{"allow":[{"effect":"maybe","command":"fs.read"}]}')!
	assert validate_project_json_files(proj).len > 0
	assert run_cli(['vulpi', 'check', proj]) == 1
	assert run_cli(['vulpi', 'check', proj, '--json']) == 1
}

fn test_bundler_resources_and_macos_parity_config_and_schema() {
	raw := '{
  "name": "dez",
  "version": "1.0.0",
  "identifier": "com.taoeffect.dez",
  "bundle": {
    "assets_car": "macos/Assets.car",
    "external_bins": ["binaries/ffmpeg", "binaries/ffprobe", "binaries/deno"],
    "info_plist_merge": "macos/Info.extra.plist",
    "info_plist_extra": {
      "LSUIElement": true,
      "NSCameraUsageDescription": "Capture photos"
    },
    "minimum_system_version": "13.0",
    "copyright": "Copyright 2026 Tao Effect",
    "adhoc_sign": true,
    "resources": [
      "assets/prompts",
      {
        "src": "scripts/helper.sh",
        "dst": "bin/helper.sh",
        "os": ["linux", "macos"],
        "arch": ["x86_64", "aarch64"],
        "executable": true
      }
    ]
  }
}'
	issues := validate_json_against_schema(raw, 'config', 'vulpi.config.json')
	assert issues.len == 0, 'unexpected schema issues: ${issues}'

	cfg := parse_vulpi_config_json(raw, '', [])!
	assert cfg.bundle.bundle_id == 'com.taoeffect.dez'
	assert cfg.bundle.assets_car == 'macos/Assets.car'
	assert cfg.bundle.external_bins == ['binaries/ffmpeg', 'binaries/ffprobe', 'binaries/deno']
	assert cfg.bundle.info_plist_merge == 'macos/Info.extra.plist'
	assert cfg.bundle.info_plist_extra['LSUIElement'] == 'true'
	assert cfg.bundle.info_plist_extra['NSCameraUsageDescription'] == 'Capture photos'
	assert cfg.bundle.minimum_system_version == '13.0'
	assert cfg.bundle.copyright == 'Copyright 2026 Tao Effect'
	assert cfg.bundle.adhoc_sign
	assert cfg.bundle.resources.len == 2
	assert cfg.bundle.resources[0].src == 'assets/prompts'
	assert cfg.bundle.resources[1].src == 'scripts/helper.sh'
	assert cfg.bundle.resources[1].dst == 'bin/helper.sh'
	assert cfg.bundle.resources[1].os == ['linux', 'macos']
	assert cfg.bundle.resources[1].arch == ['x86_64', 'aarch64']
	assert cfg.bundle.resources[1].executable

	// Map-style resources shorthand is also accepted by schema and parser.
	map_raw := '{"name":"dez","version":"1.0.0","bundle":{"resources":{"assets/a.txt":"a.txt"}}}'
	assert validate_json_against_schema(map_raw, 'config', 'vulpi.config.json').len == 0
	map_cfg := parse_vulpi_config_json(map_raw, '', [])!
	assert map_cfg.bundle.resources.len == 1
	assert map_cfg.bundle.resources[0].src == 'assets/a.txt'
	assert map_cfg.bundle.resources[0].dst == 'a.txt'
}

fn test_mobile_schema_and_config_parsing() {
	raw := '{
  "name": "mobile-demo",
  "version": "0.17.0",
  "app_id": "dev.vulpi.mobiledemo",
  "build": {
    "target": "android"
  },
  "bundle": {
    "formats": ["apk", "aab", "ios-app", "ipa"],
    "resources": [
      {
        "src": "assets/data.json",
        "os": ["android", "ios"]
      }
    ]
  },
  "mobile": {
    "bundle_id": "dev.vulpi.mobiledemo",
    "orientation": "portrait",
    "ios": {
      "team_id": "ABC123DEF",
      "deployment_target": "16.0",
      "bundle_id": "dev.vulpi.mobiledemo.ios"
    },
    "android": {
      "min_sdk": 24,
      "target_sdk": 34,
      "application_id": "dev.vulpi.mobiledemo.android",
      "abis": ["arm64-v8a", "x86_64"],
      "permissions": ["android.permission.CAMERA"]
    }
  }
}'
	issues := validate_json_against_schema(raw, 'config', 'vulpi.config.json')
	assert issues.len == 0, 'unexpected mobile schema issues: ${issues}'
	cfg := parse_vulpi_config_json(raw, '', [])!
	assert cfg.mobile.bundle_id == 'dev.vulpi.mobiledemo'
	assert cfg.mobile.orientation == 'portrait'
	assert cfg.mobile.ios.team_id == 'ABC123DEF'
	assert cfg.mobile.ios.deployment_target == '16.0'
	assert cfg.mobile.ios.bundle_id == 'dev.vulpi.mobiledemo.ios'
	assert cfg.mobile.android.min_sdk == 24
	assert cfg.mobile.android.target_sdk == 34
	assert cfg.mobile.android.application_id == 'dev.vulpi.mobiledemo.android'
	assert cfg.mobile.android.abis == ['arm64-v8a', 'x86_64']
	assert cfg.mobile.android.permissions == ['android.permission.CAMERA']

	// Reject unknown Android ABI
	bad_abi := '{"name":"mobile-demo","version":"0.17.0","mobile":{"android":{"abis":["mips64"]}}}'
	bad_issues := validate_json_against_schema(bad_abi, 'config', 'vulpi.config.json')
	assert bad_issues.len > 0
}

fn extract_json_code_blocks(md string) []string {
	mut blocks := []string{}
	lines := md.split('\n')
	mut in_json := false
	mut cur := []string{}
	for line in lines {
		trimmed := line.trim_space()
		if !in_json && (trimmed == '```json' || trimmed.starts_with('```json ')) {
			in_json = true
			cur = []string{}
			continue
		}
		if in_json && trimmed == '```' {
			in_json = false
			blocks << cur.join('\n')
			continue
		}
		if in_json {
			cur << line
		}
	}
	return blocks
}

fn test_m6_schema_extensions_and_skills_json_examples() ! {
	// DEV-4, DEV-5, DEV-8, DESK-13, CLI-1, CLI-2, CLI-5, PKG-1, PKG-2, PKG-5, PKG-6, PKG-7, PKG-8
	cfg_raw := '{
  "\$schema": "${vulpi_config_schema_uri}",
  "app_id": "com.example.m6app",
  "name": "m6app",
  "version": "0.22.0",
  "build": {
    "beforeBuildCommand": ["npm run typecheck", "npm run build"],
    "beforeDevCommand": "npm run dev",
    "devStopTimeoutMs": 3000,
    "watchPaths": ["src-native", "assets/prompts"],
    "watchIgnore": ["src-native/tmp"],
    "vFlags": {
      "default": ["-d", "vulpi_custom"],
      "dev": "-g",
      "release": ["-d", "vulpi_allow_devtools"]
    },
    "target": "linux-x86_64"
  },
  "webview": {
    "devtoolsShortcut": true,
    "origins": ["vulpi://app"],
    "dev_origins": ["http://localhost:5173"]
  },
  "bundle": {
    "build_version": "42",
    "display_name": "M6 App",
    "icon_composer_path": "assets/M6App.icon",
    "external_bins": ["bin/deno"],
    "external_bin_entitlements": {
      "deno": "macos/Deno.entitlements"
    },
    "appimage": {
      "full_bundle": true,
      "appimagetool_path": "tools/appimagetool",
      "appimage_runtime_file": "tools/runtime-x86_64",
      "appimagetool_sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
      "appimage_runtime_sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    },
    "dmg": {
      "background": "assets/bg.png",
      "window_size": { "width": 720, "height": 480 },
      "files": [
        "README.txt",
        { "src": "docs/GUIDE.txt", "dst": "Guide.txt", "x": 300, "y": 300 }
      ]
    }
  }
}'
	cfg_issues := validate_json_against_schema(cfg_raw, 'config', 'vulpi.config.json')
	assert cfg_issues.len == 0, 'unexpected M6 config schema issues: ${cfg_issues}'

	cap_raw := '{
  "\$schema": "${vulpi_capabilities_schema_uri}",
  "app_id": "com.example.m6app",
  "version": "0.22.0",
  "dev_origins": ["http://localhost:5173"],
  "windows": [
    {
      "id": "main",
      "origins": ["vulpi://app"],
      "dev_origins": ["http://localhost:5173"],
      "allow": [
        { "command": "app:ping", "dev_origins": ["http://localhost:5173"] }
      ]
    }
  ]
}'
	cap_issues := validate_json_against_schema(cap_raw, 'capabilities', 'vulpi.capabilities.json')
	assert cap_issues.len == 0, 'unexpected M6 capabilities schema issues: ${cap_issues}'

	// DOC-1 & DOC-2: validate every JSON block in skills/**/*.md and ensure zero vulpi://localhost.
	repo_root := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	skills_dir := os.join_path(repo_root, 'skills')
	skill_files := os.walk_ext(skills_dir, '.md')
	assert skill_files.len >= 3
	mut validated_blocks := 0
	for sf in skill_files {
		md := os.read_file(sf)!
		assert !md.contains('vulpi://localhost'), 'deprecated vulpi://localhost found in ${sf}'
		for block in extract_json_code_blocks(md) {
			if block.contains('vulpi.config.schema.json') {
				iss := validate_json_against_schema(block, 'config', sf)
				assert iss.len == 0, 'invalid config JSON example in ${sf}: ${iss}'
				validated_blocks++
			} else if block.contains('capabilities.schema.json') {
				iss := validate_json_against_schema(block, 'capabilities', sf)
				assert iss.len == 0, 'invalid capabilities JSON example in ${sf}: ${iss}'
				validated_blocks++
			}
		}
	}
	assert validated_blocks >= 2
}
