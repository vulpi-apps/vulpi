module main

import os
import vulpi.capabilities

fn test_wave4_capabilities_sets_platforms_and_vulpi_check() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_w4t3_caps_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }
	os.mkdir_all(tmp)!

	os.write_file(os.join_path(tmp, 'v.mod'), "Module {\n\tname: 'capsapp'\n\tversion: '0.1.0'\n}\n")!
	os.write_file(os.join_path(tmp, 'main.v'), 'module main\n\nfn main() {}\n')!
	cfg_json := '{
  "\$schema": "${vulpi_config_schema_uri}",
  "app_id": "com.example.capsapp",
  "name": "capsapp",
  "version": "0.1.0",
  "allowed_origins": ["vulpi://app"],
  "permission_sets": {
    "doc_reader": {
      "description": "Read files and open file picker",
      "sets": ["fs:default", "dialog:allow-open"]
    }
  },
  "windows": [
    {
      "id": "main",
      "permission_sets": ["doc_reader"],
      "allow": [
        { "command": "haptics.impact", "platforms": ["android"] }
      ]
    }
  ]
}'
	os.write_file(os.join_path(tmp, 'vulpi.config.json'), cfg_json)!
	issues := validate_json_against_schema(cfg_json, 'config', 'vulpi.config.json')
	assert issues.len == 0, 'unexpected schema issues: ${issues}'

	resolved_linux := validate_project_capability_manifests(tmp, 'linux')!
	assert resolved_linux.len == 1
	assert resolved_linux[0].window == 'main'
	assert resolved_linux[0].allow.any(it.command == 'fs.read')
	assert resolved_linux[0].allow.any(it.command == 'dialog.open')
	assert !resolved_linux[0].allow.any(it.command == 'haptics.impact')

	resolved_android := validate_project_capability_manifests(tmp, 'android')!
	assert resolved_android[0].allow.any(it.command == 'haptics.impact')

	// Unknown permission set fails manifest validation & build config generation!
	bad_caps := '{"\$schema":"${vulpi_capabilities_schema_uri}","app_id":"com.example.capsapp","windows":[{"id":"main","permission_sets":["no_such_set"]}]}'
	os.write_file(os.join_path(tmp, 'vulpi.capabilities.json'), bad_caps)!
	if _ := validate_project_capability_manifests(tmp, 'linux') {
		assert false, 'unknown set name must fail validation'
	}
	if _ := generate_embedded_config_file(tmp, 'main.v') {
		assert false, 'unknown set name must fail build config generation'
	}
	assert run_cli(['vulpi', 'check', '--allow-version-mismatch', tmp]) == 1
}

fn test_wave4_build_time_csp_hashes_and_security_headers_schema() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_w4t3_csp_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }
	os.mkdir_all(os.join_path(tmp, 'dist'))!
	os.write_file(os.join_path(tmp, 'v.mod'), "Module {\n\tname: 'cspapp'\n\tversion: '0.1.0'\n}\n")!
	os.write_file(os.join_path(tmp, 'main.v'), 'module main\nimport vulpi.runtime\nfn main() {}\n')!
	html := '<!doctype html><html><head><style>body { margin: 0; }</style><script src="/app.js"></script></head><body><script>window.__boot = true;</script></body></html>'
	os.write_file(os.join_path(tmp, 'dist', 'index.html'), html)!

	cfg_json := '{
  "\$schema": "${vulpi_config_schema_uri}",
  "app_id": "com.example.cspapp",
  "name": "cspapp",
  "version": "0.1.0",
  "distDir": "dist",
  "security": {
    "freeze_prototype": true,
    "csp_nonces": true,
    "auto_csp_hashes": true,
    "headers": {
      "Cross-Origin-Opener-Policy": "same-origin",
      "Cross-Origin-Embedder-Policy": "require-corp"
    }
  }
}'
	os.write_file(os.join_path(tmp, 'vulpi.config.json'), cfg_json)!
	assert validate_json_against_schema(cfg_json, 'config', 'vulpi.config.json').len == 0
	audit := audit_project_config_wiring(tmp, 'main.v')
	assert audit.errors.len == 0, 'unexpected wiring errors: ${audit.errors}'

	report := compute_dist_csp_hashes(os.join_path(tmp, 'dist'), '')!
	assert report.html_files == ['index.html']
	assert report.script_hashes.len == 1
	assert report.style_hashes.len == 1
	assert !report.csp.contains("'unsafe-inline'")
	assert report.csp.contains(report.script_hashes[0])
	assert report.csp.contains(report.style_hashes[0])

	gen_path := generate_embedded_assets_file(tmp, 'main.v', 'dist', 'target/release/cspapp')!
	gen_src := os.read_file(gen_path)!
	assert gen_src.contains('pub fn vulpi_build_csp() string')
	assert gen_src.contains('reg.set_csp(vulpi_build_csp())')
	assert !gen_src.contains("'unsafe-inline'")
}

fn test_wave4_windows_installer_file_associations_schema_and_migrate() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_w4t3_mig_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }
	os.mkdir_all(os.join_path(tmp, 'src-tauri'))!

	tauri_conf := '{
  "productName": "Acme Notes",
  "version": "1.2.3",
  "identifier": "com.acme.notes",
  "build": { "frontendDist": "../dist" },
  "app": {
    "security": {
      "freezePrototype": true,
      "headers": {
        "Cross-Origin-Opener-Policy": "same-origin",
        "Cross-Origin-Embedder-Policy": "require-corp"
      }
    }
  },
  "bundle": {
    "fileAssociations": [
      {
        "ext": ["md", "vnote"],
        "name": "Acme Note",
        "description": "Acme Markdown Note",
        "mimeType": "text/x-acme-note",
        "role": "Editor",
        "rank": "Owner"
      }
    ],
    "windows": {
      "allowDowngrades": true,
      "webviewInstallMode": {
        "type": "fixedRuntime",
        "path": "vendor/webview2-fixed"
      },
      "nsis": {
        "installMode": "both",
        "languages": ["English", "Spanish"],
        "displayLanguageSelector": true,
        "licenseFile": "LICENSE.txt",
        "compression": "lzma",
        "startMenuFolder": "Acme"
      },
      "wix": {
        "language": "en-US",
        "bannerPath": "assets/banner.bmp"
      }
    }
  }
}'
	os.write_file(os.join_path(tmp, 'src-tauri', 'tauri.conf.json'), tauri_conf)!
	report := analyze_migration(tmp, 'tauri')!
	assert report.vulpi_config_json.contains('webview_install_mode')
	assert report.vulpi_config_json.contains('file_associations')
	assert report.vulpi_config_json.contains('freeze_prototype')
	assert report.vulpi_config_json.contains('Cross-Origin-Opener-Policy')

	// Migrated config validates cleanly against Draft 2020-12 schema and parses cleanly!
	issues := validate_json_against_schema(report.vulpi_config_json, 'config', 'vulpi.config.json')
	assert issues.len == 0, 'migrated config schema issues: ${issues}'
	parsed := parse_vulpi_config_json(report.vulpi_config_json, '', [])!
	assert parsed.bundle.windows_nsis.install_mode == 'both'
	assert parsed.bundle.windows_nsis.languages == ['English', 'Spanish']
	assert parsed.bundle.windows_nsis.display_language_selector
	assert parsed.bundle.windows_nsis.compression == 'lzma'
	assert parsed.bundle.windows_wix.banner_path == 'assets/banner.bmp'
	assert parsed.bundle.webview2_install_mode.mode == 'fixedRuntime'
	assert parsed.bundle.webview2_install_mode.path == 'vendor/webview2-fixed'
	assert parsed.bundle.file_associations.len == 1
	assert parsed.bundle.file_associations[0].ext == ['md', 'vnote']
	assert parsed.security.freeze_prototype
	assert parsed.security.headers['Cross-Origin-Opener-Policy'] == 'same-origin'
}

fn test_wave4_universal_macos_and_windows_arm64_cli_targets() ! {
	// Parse universal macOS and Windows arm64 targets
	for alias in ['macos-universal', 'darwin-universal', 'universal-apple-darwin'] {
		pa := parse_args(['build', '--target', alias])!
		assert pa.target_os == alias
		tos, tarch := parse_target_triple(alias)!
		assert tos == 'macos' && tarch == 'universal'
		assert is_macos_universal_target(alias)
		validate_target_host_compatibility(alias, 'macos', 'arm64')!
		validate_target_host_compatibility(alias, 'macos', 'x86_64')!
		if _ := validate_target_host_compatibility(alias, 'linux', 'x86_64') {
			assert false, 'macos-universal must be rejected on Linux'
		}
	}

	arm_plan, x64_plan := make_macos_universal_slice_plans('/tmp/demo', 'demo', '.', 'release',
		'clang', VulpiProjectConfig{})!
	assert arm_plan.output == 'target/release/slices/arm64/demo'
	assert x64_plan.output == 'target/release/slices/x86_64/demo'
	assert arm_plan.build_cmd.any(it.contains('-arch arm64'))
	assert x64_plan.build_cmd.any(it.contains('-arch x86_64'))

	// Windows arm64 target & WebView2Loader.dll arch selection
	wa := parse_args(['build', '--target', 'windows-arm64'])!
	assert wa.target_os == 'windows-arm64'
	wos, warch := parse_target_triple('windows-arm64')!
	assert wos == 'windows' && warch == 'arm64'
	validate_target_host_compatibility('windows-arm64', 'windows', 'arm64')!
	assert webview2_arch_folder_for_target('windows-arm64') == 'arm64'
	assert webview2_arch_folder_for_target('windows-x86_64') == 'x64'
	arm_paths := inspect_webview2_cache_for_arch('/tmp/wv2cache', '', 'windows-arm64')
	assert arm_paths.loader_dll.replace('\\', '/').ends_with('/build/native/arm64/WebView2Loader.dll')
	x64_paths := inspect_webview2_cache_for_arch('/tmp/wv2cache', '', 'windows-x86_64')
	assert x64_paths.loader_dll.replace('\\', '/').ends_with('/build/native/x64/WebView2Loader.dll')

	// Capabilities helper sanity
	assert capabilities.current_platform_name() != ''
}
