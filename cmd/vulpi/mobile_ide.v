// Mobile IDE project commands (`vulpi android init|open`, `vulpi ios init|open`)
// and `vulpi.config.json` mobile third-party native dependency parsers.
module main

import json2
import os
import vulpi.bundler

fn parse_android_maven_deps(m map[string]json2.Any, key string) []bundler.AndroidMavenDependency {
	raw_any := m[key] or { return []bundler.AndroidMavenDependency{} }
	if raw_any !is []json2.Any {
		return []bundler.AndroidMavenDependency{}
	}
	mut out := []bundler.AndroidMavenDependency{}
	for item in raw_any.as_array() {
		if item !is map[string]json2.Any {
			continue
		}
		im := item.as_map()
		scope := cfg_str(im, 'scope')
		out << bundler.AndroidMavenDependency{
			group:      cfg_str(im, 'group')
			artifact:   cfg_str(im, 'artifact')
			version:    cfg_str(im, 'version')
			sha256:     cfg_str(im, 'sha256')
			scope:      if scope != '' { scope } else { 'implementation' }
			repository: cfg_str(im, 'repository')
		}
	}
	return out
}

fn parse_ios_swift_packages(m map[string]json2.Any, key string) []bundler.IosSwiftPackageDependency {
	raw_any := m[key] or { return []bundler.IosSwiftPackageDependency{} }
	if raw_any !is []json2.Any {
		return []bundler.IosSwiftPackageDependency{}
	}
	mut out := []bundler.IosSwiftPackageDependency{}
	for item in raw_any.as_array() {
		if item !is map[string]json2.Any {
			continue
		}
		im := item.as_map()
		out << bundler.IosSwiftPackageDependency{
			name:     cfg_str(im, 'name')
			url:      cfg_str(im, 'url')
			version:  cfg_str(im, 'version')
			revision: cfg_str(im, 'revision')
			checksum: cfg_str(im, 'checksum')
			products: cfg_str_list(im, 'products')
		}
	}
	return out
}

fn parse_ios_cocoapods(m map[string]json2.Any, key string) []bundler.IosCocoaPodDependency {
	raw_any := m[key] or { return []bundler.IosCocoaPodDependency{} }
	if raw_any !is []json2.Any {
		return []bundler.IosCocoaPodDependency{}
	}
	mut out := []bundler.IosCocoaPodDependency{}
	for item in raw_any.as_array() {
		if item !is map[string]json2.Any {
			continue
		}
		im := item.as_map()
		out << bundler.IosCocoaPodDependency{
			name:    cfg_str(im, 'name')
			version: cfg_str(im, 'version')
			sha256:  cfg_str(im, 'sha256')
			source:  cfg_str(im, 'source')
		}
	}
	return out
}

fn parse_mobile_native_plugins(m map[string]json2.Any, key string) []bundler.MobileNativePluginSpec {
	raw_any := m[key] or { return []bundler.MobileNativePluginSpec{} }
	if raw_any !is []json2.Any {
		return []bundler.MobileNativePluginSpec{}
	}
	mut out := []bundler.MobileNativePluginSpec{}
	for item in raw_any.as_array() {
		if item !is map[string]json2.Any {
			continue
		}
		im := item.as_map()
		out << bundler.MobileNativePluginSpec{
			name:                     cfg_str(im, 'name')
			android_sources:          cfg_str_list(im, 'android_sources')
			ios_sources:              cfg_str_list(im, 'ios_sources')
			android_dependencies:     parse_android_maven_deps(im, 'android_dependencies')
			ios_swift_packages:       parse_ios_swift_packages(im, 'ios_swift_packages')
			ios_cocoapods:            parse_ios_cocoapods(im, 'ios_cocoapods')
			android_permissions:      cfg_str_list(im, 'android_permissions')
			android_manifest_entries: cfg_str_list(im, 'android_manifest_entries')
			ios_info_plist:           cfg_str_map(im, 'ios_info_plist')
			ios_entitlements:         cfg_str_map(im, 'ios_entitlements')
		}
	}
	return out
}

fn build_mobile_ide_package_config(name string, cfg VulpiProjectConfig) bundler.PackageConfig {
	version := if cfg.version != '' { cfg.version } else { '0.1.0' }
	bundle_id := if cfg.mobile.bundle_id != '' {
		cfg.mobile.bundle_id
	} else if cfg.bundle.bundle_id != '' {
		cfg.bundle.bundle_id
	} else if cfg.app_id != '' {
		cfg.app_id
	} else {
		'dev.vulpi.${name}'
	}
	return bundler.PackageConfig{
		name:                         name
		version:                      version
		binary:                       name
		icon:                         cfg.bundle.icon
		bundle_id:                    bundle_id
		mobile_min_sdk:               cfg.mobile.android.min_sdk
		mobile_target_sdk:            cfg.mobile.android.target_sdk
		mobile_orientation:           cfg.mobile.orientation
		mobile_abis:                  cfg.mobile.android.abis
		mobile_permissions:           merge_mobile_permissions(cfg.mobile.permissions, cfg.mobile.android.permissions)
		mobile_url_schemes:           cfg.mobile.url_schemes
		mobile_status_bar_style:      cfg.mobile.status_bar.style
		mobile_status_bar_background: cfg.mobile.status_bar.background
		mobile_status_bar_overlay:    cfg.mobile.status_bar.overlay
		mobile_status_bar_visible:    cfg.mobile.status_bar.visible
		mobile_usage_descriptions:    cfg.mobile.ios.usage_descriptions
		android_application_id:       cfg.mobile.android.application_id
		android_maven_dependencies:   cfg.mobile.android.dependencies
		android_kotlin_enabled:       cfg.mobile.android.kotlin
		android_gradle_version:       cfg.mobile.android.gradle_version
		android_agp_version:          cfg.mobile.android.agp_version
		ios_bundle_id:                cfg.mobile.ios.bundle_id
		ios_deployment_target:        cfg.mobile.ios.deployment_target
		ios_team_id:                  cfg.mobile.ios.team_id
		ios_swift_packages:           cfg.mobile.ios.swift_packages
		ios_cocoapods:                cfg.mobile.ios.cocoapods
		mobile_native_plugins:        cfg.mobile.plugins
	}
}

fn resolve_mobile_ide_dir(abs_project_dir string, platform string, out_override string) string {
	if out_override.trim_space() != '' {
		return if os.is_abs_path(out_override.trim_space()) {
			out_override.trim_space()
		} else {
			os.join_path(abs_project_dir, out_override.trim_space())
		}
	}
	return os.join_path(abs_project_dir, 'gen', platform)
}

// handle_mobile_ide executes `vulpi android init|open` and `vulpi ios init|open`.
pub fn handle_mobile_ide(parsed ParsedArgs) int {
	platform := parsed.command
	action := parsed.subcommand.trim_space().to_lower()
	if action !in ['init', 'open'] {
		eprintln('error: vulpi ${platform} requires subcommand `init` or `open`')
		return 2
	}
	abs_dir, name, cfg, _ := resolve_project_details(parsed.path) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	pkg := build_mobile_ide_package_config(name, cfg)
	ide_dir := resolve_mobile_ide_dir(abs_dir, platform, parsed.out_path)

	if action == 'init' {
		opts := bundler.MobileProjectInitOptions{
			force: parsed.force
		}
		res := if platform == 'android' {
			pkg.init_android_project(abs_dir, ide_dir, opts)
		} else {
			pkg.init_ios_project(abs_dir, ide_dir, opts)
		} or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		if parsed.json {
			println('{"command":"${platform}","action":"init","project_dir":"${json_escape(res.project_dir)}","open_target":"${json_escape(res.open_target)}","created":${json_string_array(res.created)},"updated":${json_string_array(res.updated)},"preserved_user_files":${json_string_array(res.preserved_user_files)}}')
		} else {
			println('initialized ${platform} IDE project -> ${res.project_dir}')
			println('  open target: ${res.open_target}')
			println('  created: ${res.created.len}, updated: ${res.updated.len}, preserved user files: ${res.preserved_user_files.len}')
		}
		return 0
	}

	plan := if platform == 'android' {
		bundler.android_studio_open_plan(ide_dir)
	} else {
		pkg.xcode_open_plan(ide_dir)
	} or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	if parsed.dry_run || parsed.json {
		if parsed.json {
			println('{"command":"${platform}","action":"open","ide":"${json_escape(plan.ide)}","target":"${json_escape(plan.target)}","cmd":${json_string_array(plan.command)},"dry_run":true}')
		} else {
			println('would open ${plan.ide}: ${plan.command.join(' ')}')
		}
		return 0
	}
	if platform == 'ios' {
		$if !macos {
			eprintln('error: opening Xcode projects requires macOS (use --dry-run to inspect the command)')
			return 1
		}
	}
	if plan.command.len == 0 {
		eprintln('error: unable to resolve IDE executable for ${platform}')
		return 1
	}
	exec_res := os.exec(plan.command)
	if exec_res.exit_code != 0 {
		eprintln('error: failed launching ${plan.ide}: ${exec_res.output.trim_space()}')
		return 1
	}
	println('opened ${plan.target} in ${plan.ide}')
	return 0
}
