module main

import os

fn test_cli_parses_android_and_ios_init_open() ! {
	p1 := parse_args(['android', 'init', '/tmp/proj', '--force', '--json'])!
	assert p1.command == 'android'
	assert p1.subcommand == 'init'
	assert p1.path == '/tmp/proj'
	assert p1.force
	assert p1.json

	p2 := parse_args(['ios', 'open', '--dry-run', '--out', 'gen/apple'])!
	assert p2.command == 'ios'
	assert p2.subcommand == 'open'
	assert p2.dry_run
	assert p2.out_path == 'gen/apple'
}

fn test_mobile_native_deps_config_schema_and_cli_init_open() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_cli_mobile_ide_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }

	os.mkdir_all(os.join_path(tmp, 'native', 'android'))!
	os.mkdir_all(os.join_path(tmp, 'native', 'ios'))!
	os.write_file(os.join_path(tmp, 'native', 'android', 'SamplePlugin.kt'), 'package plugins.sample\nclass SamplePlugin\n')!
	os.write_file(os.join_path(tmp, 'native', 'ios', 'SamplePlugin.swift'), 'import Foundation\npublic class SamplePlugin {}\n')!
	os.write_file(os.join_path(tmp, 'v.mod'), "Module {\n\tname: 'mobile_demo'\n\tversion: '0.2.0'\n}\n")!
	os.write_file(os.join_path(tmp, 'main.v'), 'module main\nfn main() {}\n')!

	pin := 'b'.repeat(64)
	cfg_json := '{
  "name": "mobile_demo",
  "version": "0.2.0",
  "app_id": "dev.vulpi.mobiledemo",
  "mobile": {
    "bundle_id": "dev.vulpi.mobiledemo",
    "permissions": ["nfc", "notifications"],
    "android": {
      "min_sdk": 24,
      "target_sdk": 34,
      "kotlin": true,
      "dependencies": [
        {
          "group": "com.squareup.okhttp3",
          "artifact": "okhttp",
          "version": "4.12.0",
          "sha256": "${pin}"
        }
      ]
    },
    "ios": {
      "deployment_target": "16.0",
      "swift_packages": [
        {
          "name": "Alamofire",
          "url": "https://github.com/Alamofire/Alamofire.git",
          "version": "5.9.1"
        }
      ],
      "cocoapods": [
        {
          "name": "KeychainAccess",
          "version": "4.2.2"
        }
      ]
    },
    "plugins": [
      {
        "name": "sample",
        "android_sources": ["native/android/SamplePlugin.kt"],
        "ios_sources": ["native/ios/SamplePlugin.swift"]
      }
    ]
  }
}'
	os.write_file(os.join_path(tmp, 'vulpi.config.json'), cfg_json)!

	// 1. JSON Schema validates new mobile native dependencies & plugins cleanly.
	issues := validate_json_against_schema(cfg_json, 'config', 'vulpi.config.json')
	assert issues.len == 0, 'unexpected schema issues: ${issues}'

	// 2. Config loader parses all Android Maven, iOS SwiftPM/CocoaPods, and plugin specs.
	cfg := load_project_config(tmp)!
	assert cfg.mobile.android.kotlin
	assert cfg.mobile.android.dependencies.len == 1
	assert cfg.mobile.android.dependencies[0].artifact == 'okhttp'
	assert cfg.mobile.ios.swift_packages.len == 1
	assert cfg.mobile.ios.swift_packages[0].name == 'Alamofire'
	assert cfg.mobile.ios.cocoapods.len == 1
	assert cfg.mobile.plugins.len == 1

	// 3. `vulpi android init` + `vulpi android open --dry-run` + `vulpi ios init` + `vulpi ios open --dry-run`.
	assert run_cli(['vulpi', 'android', 'init', tmp, '--json']) == 0
	assert os.is_file(os.join_path(tmp, 'gen', 'android', 'app', 'build.gradle.kts'))
	assert os.is_file(os.join_path(tmp, 'gen', 'android', 'gradle', 'verification-metadata.xml'))
	assert run_cli(['vulpi', 'android', 'open', tmp, '--dry-run', '--json']) == 0

	assert run_cli(['vulpi', 'ios', 'init', tmp, '--json']) == 0
	assert os.is_file(os.join_path(tmp, 'gen', 'ios', 'Package.swift'))
	assert os.is_file(os.join_path(tmp, 'gen', 'ios', 'Podfile'))
	assert run_cli(['vulpi', 'ios', 'open', tmp, '--dry-run', '--json']) == 0
}
