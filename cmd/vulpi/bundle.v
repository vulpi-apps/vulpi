module main

import json2
import os
import vulpi.bundler

// supported_bundle_formats lists every `--format` accepted by `bundle`/`package`.
pub const supported_bundle_formats = ['bundle', 'deb', 'appimage', 'rpm', 'tar.gz', 'app', 'dmg',
	'pkg', 'windows', 'nsis', 'msi']

// BundlePlan is the pure, testable plan for the bundle command.
pub struct BundlePlan {
pub:
	// command is the subcommand name (`bundle` or `package`).
	command string = 'bundle'
	// project_dir is the absolute project directory.
	project_dir string
	// project_name is the identifier-safe project name from v.mod.
	project_name string
	// package_name is the bundler package name (lowercased project name).
	package_name string
	// version is the package version from v.mod/config.
	version string
	// binary is the built binary path relative to project_dir.
	binary string
	// icon is the optional icon path relative to project_dir.
	icon string
	// description is the optional one-line description from v.mod/config.
	description string
	// output is the bundle output directory relative to project_dir.
	output string = 'target/bundle'
	// files is the bundle plan (relative paths inside output).
	files []string
	// format is the requested bundle format (`bundle`, `deb`, `appimage`, `rpm`, `tar.gz`, `app`, `dmg`, `pkg`, `windows`, `nsis`, `msi`).
	format string = 'bundle'
	// deb_file is the .deb file name, only for format 'deb'.
	deb_file string
	// package_output is the directory relative to project_dir that holds packaged artifacts.
	package_output string
	// staging is the staging directory relative to project_dir.
	staging string
	// bundle_id is the configured reverse-DNS bundle identifier.
	bundle_id string
	// architecture is the optional target architecture.
	architecture string
	// maintainer is the optional package maintainer.
	maintainer string
	// category is the optional freedesktop category.
	category string
	// mime_types lists optional XDG MIME types.
	mime_types []string
	// icns is the optional macOS `.icns` icon path.
	icns string
	// ico is the optional Windows `.ico` icon path.
	ico string
	// webview2_loader is the optional relative path to `WebView2Loader.dll`.
	webview2_loader string
	// webview2_bootstrapper is the optional relative path to evergreen bootstrapper.
	webview2_bootstrapper string
	// entitlements is the optional macOS entitlements plist path.
	entitlements string
	// codesign_identity is the optional signing identity.
	codesign_identity string
	// notarize_profile is the optional macOS notarytool profile.
	notarize_profile string
	// wix_upgrade_code is the optional WiX MSI upgrade GUID.
	wix_upgrade_code string
	// license is the optional SPDX license string.
	license string
	// homepage is the optional homepage URL.
	homepage string
	// resources_dir is the optional frontend `dist/` directory relative to project_dir.
	resources_dir string
	// bundle_media_framework opts Linux AppImage into GStreamer + patchelf RPATH bundling.
	bundle_media_framework bool
	// assets_car is the optional macOS `Assets.car` relative path.
	assets_car string
	// external_bins lists auxiliary external/sidecar binaries.
	external_bins []string
	// dmg_background is the optional custom DMG background image path.
	dmg_background string
	// resources lists declarative production resource mappings.
	resources []bundler.ResourceEntry
	// info_plist_merge is the optional custom macOS Info.plist merge path.
	info_plist_merge string
	// info_plist_extra maps extra macOS Info.plist keys to values.
	info_plist_extra map[string]string
	// minimum_system_version is the optional macOS LSMinimumSystemVersion.
	minimum_system_version string
	// copyright is the optional NSHumanReadableCopyright string.
	copyright string
	// adhoc_sign enables ad-hoc macOS codesign when codesign_identity is empty.
	adhoc_sign bool
}

// parse_vmod_field extracts a quoted or bare field value from v.mod content.
pub fn parse_vmod_field(content string, field string) string {
	prefix := '${field}:'
	for line in content.split('\n') {
		trimmed := line.trim_space()
		if !trimmed.starts_with(prefix) {
			continue
		}
		rest := trimmed[prefix.len..].trim_space()
		if rest.len >= 2 && (rest[0] == `'` || rest[0] == `"`) {
			quote := rest[0]
			end := rest.index_after(quote.ascii_str(), 1) or { continue }
			return rest[1..end]
		}
		if rest.len > 0 {
			return rest.split_any(' \t,')[0]
		}
	}
	return ''
}

// bundle_icon_candidates lists conventional icon locations, in search order.
pub fn bundle_icon_candidates(project_name string) []string {
	return ['assets/icon.png', 'assets/icon.svg', 'assets/icon.xpm', 'assets/${project_name}.png',
		'assets/${project_name}.svg', 'icon.png', 'icon.svg', 'icon.xpm']
}

// find_bundle_icon returns the first existing conventional icon, or ''.
pub fn find_bundle_icon(project_dir string, project_name string) string {
	for cand in bundle_icon_candidates(project_name) {
		if os.is_file(os.join_path(project_dir, cand)) {
			return cand
		}
	}
	return ''
}

// make_bundle_plan builds a BundlePlan without touching the filesystem.
pub fn make_bundle_plan(project_dir string, project_name string, vmod_content string, icon string) !BundlePlan {
	return make_bundle_plan_format(project_dir, project_name, vmod_content, icon, 'bundle')!
}

// make_bundle_plan_format builds a BundlePlan for `format` without touching
// the filesystem.
pub fn make_bundle_plan_format(project_dir string, project_name string, vmod_content string, icon string, format string) !BundlePlan {
	return make_bundle_plan_with_config(project_dir, project_name, vmod_content, icon, format,
		VulpiProjectConfig{}, host_is_windows())!
}

// make_bundle_plan_with_config constructs a validated `BundlePlan` combining
// `v.mod`, optional `VulpiProjectConfig`, and host/target conventions.
pub fn make_bundle_plan_with_config(project_dir string, project_name string, vmod_content string, icon string, format string, proj_cfg VulpiProjectConfig, is_windows bool) !BundlePlan {
	if format !in supported_bundle_formats {
		return error('unknown format: ${format} (want ${supported_bundle_formats.join(', ')})')
	}
	version_raw := if proj_cfg.version != '' {
		proj_cfg.version
	} else {
		parse_vmod_field(vmod_content, 'version')
	}
	version := if version_raw != '' { version_raw } else { '0.1.0' }
	desc := if proj_cfg.description != '' {
		proj_cfg.description
	} else {
		parse_vmod_field(vmod_content, 'description')
	}
	resolved_icon := if proj_cfg.bundle.icon != '' { proj_cfg.bundle.icon } else { icon }
	binary_rel := platform_binary_output(project_name, 'release', is_windows)

	mut wv2_loader := proj_cfg.bundle.webview2_loader
	if wv2_loader == '' && is_windows {
		if os.is_file(os.join_path(project_dir, 'target', 'release', 'WebView2Loader.dll')) {
			wv2_loader = 'target/release/WebView2Loader.dll'
		}
	}
	dist_rel := resolve_dist_dir(project_dir, proj_cfg)

	cfg := bundler.PackageConfig{
		name:                   project_name.to_lower()
		version:                version
		binary:                 binary_rel
		icon:                   resolved_icon
		description:            desc
		bundle_id:              proj_cfg.bundle.bundle_id
		app_category:           proj_cfg.bundle.category
		mime_types:             proj_cfg.bundle.mime_types
		icns:                   proj_cfg.bundle.icns
		ico:                    proj_cfg.bundle.ico
		webview2_loader:        wv2_loader
		webview2_bootstrapper:  proj_cfg.bundle.webview2_bootstrapper
		entitlements:           proj_cfg.bundle.entitlements
		codesign_identity:      proj_cfg.bundle.codesign_identity
		notarize_profile:       proj_cfg.bundle.notarize_profile
		architecture:           proj_cfg.bundle.architecture
		maintainer:             proj_cfg.bundle.maintainer
		license:                proj_cfg.bundle.license
		homepage:               proj_cfg.bundle.homepage
		resources_dir:          dist_rel
		bundle_media_framework: proj_cfg.bundle.bundle_media_framework
		assets_car:             proj_cfg.bundle.assets_car
		external_bins:          proj_cfg.bundle.external_bins
		dmg_background:         proj_cfg.bundle.dmg_background
		resources:              proj_cfg.bundle.resources
		info_plist_merge:       proj_cfg.bundle.info_plist_merge
		info_plist_extra:       proj_cfg.bundle.info_plist_extra
		minimum_system_version: proj_cfg.bundle.minimum_system_version
		copyright:              proj_cfg.bundle.copyright
		adhoc_sign:             proj_cfg.bundle.adhoc_sign
	}

	mut output := 'target/bundle'
	mut package_output := ''
	mut staging := ''
	mut deb_file := ''
	mut files := []string{}

	match format {
		'deb' {
			files = cfg.deb_stage_plan()!
			deb_file = cfg.deb_package_file_name()!
			output = 'target/package'
			package_output = 'target/package'
			staging = 'target/package/staging'
		}
		'appimage' {
			files = cfg.appimage_plan()!
			output = 'target/package'
			package_output = 'target/package'
			staging = 'target/package/AppDir'
		}
		'rpm' {
			files = cfg.rpm_stage_plan()!
			output = 'target/package'
			package_output = 'target/package'
			staging = 'target/package/rpmbuild'
		}
		'tar.gz' {
			files = cfg.bundle_plan()!
			output = 'target/package'
			package_output = 'target/package'
		}
		'app', 'dmg', 'pkg' {
			files = cfg.macos_bundle_plan()!
			if format != 'app' {
				output = 'target/package'
				package_output = 'target/package'
			}
		}
		'windows', 'nsis', 'msi' {
			files = cfg.windows_bundle_plan()!
			if format != 'windows' {
				output = 'target/package'
				package_output = 'target/package'
			}
		}
		else {
			files = cfg.bundle_plan()!
		}
	}

	return BundlePlan{
		project_dir:            project_dir
		project_name:           project_name
		package_name:           cfg.name
		version:                cfg.version
		binary:                 cfg.binary
		icon:                   cfg.icon
		description:            cfg.description
		output:                 output
		files:                  files
		format:                 format
		deb_file:               deb_file
		package_output:         package_output
		staging:                staging
		bundle_id:              cfg.bundle_id
		architecture:           cfg.architecture
		maintainer:             cfg.maintainer
		category:               cfg.app_category
		mime_types:             cfg.mime_types
		icns:                   cfg.icns
		ico:                    cfg.ico
		webview2_loader:        cfg.webview2_loader
		webview2_bootstrapper:  cfg.webview2_bootstrapper
		entitlements:           cfg.entitlements
		codesign_identity:      cfg.codesign_identity
		notarize_profile:       cfg.notarize_profile
		wix_upgrade_code:       proj_cfg.bundle.wix_upgrade_code
		license:                cfg.license
		homepage:               cfg.homepage
		resources_dir:          cfg.resources_dir
		bundle_media_framework: proj_cfg.bundle.bundle_media_framework
		assets_car:             proj_cfg.bundle.assets_car
		external_bins:          proj_cfg.bundle.external_bins
		dmg_background:         proj_cfg.bundle.dmg_background
		resources:              proj_cfg.bundle.resources
		info_plist_merge:       proj_cfg.bundle.info_plist_merge
		info_plist_extra:       proj_cfg.bundle.info_plist_extra
		minimum_system_version: proj_cfg.bundle.minimum_system_version
		copyright:              proj_cfg.bundle.copyright
		adhoc_sign:             proj_cfg.bundle.adhoc_sign
	}
}

// bundle_config maps a BundlePlan to a bundler PackageConfig.
pub fn bundle_config(plan BundlePlan) bundler.PackageConfig {
	return bundler.PackageConfig{
		name:                   plan.package_name
		version:                plan.version
		binary:                 plan.binary
		icon:                   plan.icon
		description:            plan.description
		bundle_id:              plan.bundle_id
		app_category:           plan.category
		mime_types:             plan.mime_types
		icns:                   plan.icns
		ico:                    plan.ico
		webview2_loader:        plan.webview2_loader
		webview2_bootstrapper:  plan.webview2_bootstrapper
		entitlements:           plan.entitlements
		codesign_identity:      plan.codesign_identity
		notarize_profile:       plan.notarize_profile
		architecture:           plan.architecture
		maintainer:             plan.maintainer
		license:                plan.license
		homepage:               plan.homepage
		resources_dir:          plan.resources_dir
		bundle_media_framework: plan.bundle_media_framework
		assets_car:             plan.assets_car
		external_bins:          plan.external_bins
		dmg_background:         plan.dmg_background
		resources:              plan.resources
		info_plist_merge:       plan.info_plist_merge
		info_plist_extra:       plan.info_plist_extra
		minimum_system_version: plan.minimum_system_version
		copyright:              plan.copyright
		adhoc_sign:             plan.adhoc_sign
	}
}

// bundle_plan validates dir and returns its BundlePlan.
pub fn bundle_plan(dir string) !BundlePlan {
	return bundle_plan_format(dir, 'bundle')!
}

// bundle_plan_format validates dir and returns its BundlePlan for `format`.
pub fn bundle_plan_format(dir string, format string) !BundlePlan {
	abs_dir, name, cfg, _ := resolve_project_details(dir)!
	vmod := os.read_file(os.join_path(abs_dir, 'v.mod')) or {
		return error('missing v.mod in project directory: ${abs_dir}')
	}
	icon := find_bundle_icon(abs_dir, name)
	return make_bundle_plan_with_config(abs_dir, name, vmod, icon, format, cfg, host_is_windows())!
}

// deb_plan is an alias for bundle_plan_format(dir, 'deb').
pub fn deb_plan(dir string) !BundlePlan {
	return bundle_plan_format(dir, 'deb')!
}

// bundle_plan_json renders a BundlePlan as a JSON object.
pub fn bundle_plan_json(plan BundlePlan) string {
	if plan.format == 'deb' {
		return '{"command":"bundle","format":"deb","project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","package_name":"${json_escape(plan.package_name)}","version":"${json_escape(plan.version)}","binary":"${json_escape(plan.binary)}","icon":"${json_escape(plan.icon)}","description":"${json_escape(plan.description)}","output":"${json_escape(plan.output)}","package_output":"${json_escape(plan.package_output)}","staging":"${json_escape(plan.staging)}","deb_file":"${json_escape(plan.deb_file)}","files":${json_string_array(plan.files)},"plan_only":true}'
	}
	return '{"command":"bundle","format":"${json_escape(plan.format)}","project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","package_name":"${json_escape(plan.package_name)}","version":"${json_escape(plan.version)}","binary":"${json_escape(plan.binary)}","icon":"${json_escape(plan.icon)}","description":"${json_escape(plan.description)}","output":"${json_escape(plan.output)}","files":${json_string_array(plan.files)},"plan_only":true}'
}

// verify_bundle_manifest verifies SHA-256 checksums and exact byte sizes in
// `<project_dir>/<manifest_rel>` (default `manifest.json`) before bundling.
pub fn verify_bundle_manifest(project_dir string, manifest_rel string) !int {
	rel := if manifest_rel.trim_space() == '' { 'manifest.json' } else { manifest_rel.trim_space() }
	mpath := os.join_path(project_dir, rel)
	if !os.is_file(mpath) {
		return 0
	}
	raw := os.read_file(mpath)!
	root_any := json2.decode[json2.Any](raw) or {
		return error('vulpi.bundle: invalid ${rel} JSON: ${err.msg()}')
	}
	root_map := root_any.as_map()
	files_any := root_map['files'] or { return 0 }
	mut checked := 0
	match files_any {
		[]json2.Any {
			for item in files_any {
				fm := item.as_map()
				f_path := cfg_str(fm, 'path')
				want_sha := cfg_str(fm, 'sha256').to_lower()
				want_size := if sz := fm['size'] { sz.i64() } else { i64(-1) }
				verify_manifest_entry(project_dir, f_path, want_sha, want_size)!
				checked++
			}
		}
		map[string]json2.Any {
			for f_path, item in files_any {
				fm := item.as_map()
				want_sha := cfg_str(fm, 'sha256').to_lower()
				want_size := if sz := fm['size'] { sz.i64() } else { i64(-1) }
				verify_manifest_entry(project_dir, f_path, want_sha, want_size)!
				checked++
			}
		}
		else {}
	}
	return checked
}

fn verify_manifest_entry(project_dir string, rel string, want_sha string, want_size i64) ! {
	if rel.trim_space() == '' || rel.contains('..') || rel.starts_with('/') || rel.contains('\0') {
		return error('vulpi.bundle: unsafe manifest entry path "${rel}"')
	}
	full := os.join_path(project_dir, rel)
	if !os.is_file(full) {
		return error('vulpi.bundle: manifest entry missing file "${rel}"')
	}
	if want_size >= 0 {
		actual_size := i64(os.file_size(full))
		if actual_size != want_size {
			return error('vulpi.bundle: manifest size mismatch for "${rel}" (got ${actual_size}, want ${want_size})')
		}
	}
	if want_sha != '' {
		actual_sha := bundler.compute_sha256_file(full)!
		if actual_sha.to_lower() != want_sha {
			return error('vulpi.bundle: manifest SHA-256 mismatch for "${rel}" (got ${actual_sha}, want ${want_sha})')
		}
	}
}

// run_bundle_plan materializes a BundlePlan into <project>/target/bundle.
pub fn run_bundle_plan(plan BundlePlan) ![]string {
	verify_bundle_manifest(plan.project_dir, 'manifest.json')!
	bin_abs := os.join_path(plan.project_dir, plan.binary)
	if !os.is_file(bin_abs) {
		return error('built binary not found: ${bin_abs} (run `vulpi build ${plan.project_dir}` first)')
	}
	out_dir := os.join_path(plan.project_dir, plan.output)
	cfg := bundle_config(plan)
	match plan.format {
		'app' {
			return cfg.materialize_macos_bundle(plan.project_dir, out_dir)!
		}
		'windows' {
			return cfg.materialize_windows_bundle(plan.project_dir, out_dir)!
		}
		else {
			return cfg.materialize_bundle(plan.project_dir, out_dir)!
		}
	}
}

// run_deb_package_plan builds a real .deb for a deb BundlePlan into
// <project>/target/package and returns its absolute path.
pub fn run_deb_package_plan(plan BundlePlan) !string {
	if plan.format != 'deb' {
		return error('run_deb_package_plan requires a deb plan (format: ${plan.format})')
	}
	bin_abs := os.join_path(plan.project_dir, plan.binary)
	if !os.is_file(bin_abs) {
		return error('built binary not found: ${bin_abs} (run `vulpi build ${plan.project_dir}` first)')
	}
	staging_abs := os.join_path(plan.project_dir, plan.staging)
	deb_abs := os.join_path(plan.project_dir, plan.package_output, plan.deb_file)
	deb_path := bundle_config(plan).build_deb_package(plan.project_dir, staging_abs) or {
		if os.exists(deb_abs) {
			os.rm(deb_abs) or {}
		}
		return err
	}
	if deb_path != deb_abs {
		return error('built .deb at unexpected path: ${deb_path} (want ${deb_abs})')
	}
	return deb_path
}

// run_bundle_plan_format dispatches on plan.format and returns created artifact paths.
pub fn run_bundle_plan_format(plan BundlePlan) ![]string {
	verify_bundle_manifest(plan.project_dir, 'manifest.json')!
	bin_abs := os.join_path(plan.project_dir, plan.binary)
	if !os.is_file(bin_abs) {
		return error('built binary not found: ${bin_abs} (run `vulpi build ${plan.project_dir}` first)')
	}
	cfg := bundle_config(plan)
	out_abs := os.join_path(plan.project_dir, plan.output)
	match plan.format {
		'deb' {
			return [run_deb_package_plan(plan)!]
		}
		'appimage' {
			return [cfg.build_appimage(plan.project_dir, os.join_path(plan.project_dir, plan.staging))!]
		}
		'rpm' {
			return [cfg.build_rpm_package(plan.project_dir, os.join_path(plan.project_dir, plan.staging))!]
		}
		'tar.gz' {
			return [cfg.build_tar_gz(plan.project_dir, out_abs)!]
		}
		'dmg' {
			return [cfg.build_macos_dmg(plan.project_dir, out_abs)!]
		}
		'pkg' {
			return [cfg.build_macos_pkg(plan.project_dir, out_abs)!]
		}
		'nsis' {
			return [cfg.build_windows_nsis(plan.project_dir, out_abs)!]
		}
		'msi' {
			upgrade_code := if plan.wix_upgrade_code != '' {
				plan.wix_upgrade_code
			} else {
				'00000000-0000-4000-8000-000000000001'
			}
			return [cfg.build_windows_msi(plan.project_dir, out_abs, upgrade_code)!]
		}
		else {
			return run_bundle_plan(plan)!
		}
	}
}
