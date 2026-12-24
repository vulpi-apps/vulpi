module main

import json2
import os
import vulpi.bundler

// supported_bundle_formats lists every `--format` accepted by `bundle`/`package`.
pub const supported_bundle_formats = ['bundle', 'deb', 'appimage', 'rpm', 'tar.gz', 'app', 'dmg',
	'pkg', 'windows', 'nsis', 'msi', 'apk', 'aab', 'ios-app', 'ipa']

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
	// format is the requested bundle format (`bundle`, `deb`, `appimage`, `rpm`, `tar.gz`, `app`, `dmg`, `pkg`, `windows`, `nsis`, `msi`, `apk`, `aab`, `ios-app`, `ipa`).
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
	// resource_dirs lists declarative directory-tree resource mappings.
	resource_dirs []bundler.ResourceEntry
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
	// external_bin_entitlements maps external binary names/paths to dedicated entitlements plists.
	external_bin_entitlements map[string]string
	// build_version sets macOS CFBundleVersion.
	build_version string
	// display_name sets macOS CFBundleDisplayName.
	display_name string
	// dmg_files lists extra files/folders staged into macOS DMG images.
	dmg_files []bundler.DmgFileEntry
	// dmg_window_width sets custom DMG window width.
	dmg_window_width int = 640
	// dmg_window_height sets custom DMG window height.
	dmg_window_height int = 400
	// dmg_icon_size sets custom DMG icon size.
	dmg_icon_size int = 96
	// dmg_app_x sets custom DMG app icon X coordinate.
	dmg_app_x int = 180
	// dmg_app_y sets custom DMG app icon Y coordinate.
	dmg_app_y int = 200
	// dmg_applications_x sets custom DMG Applications link X coordinate.
	dmg_applications_x int = 460
	// dmg_applications_y sets custom DMG Applications link Y coordinate.
	dmg_applications_y int = 200
	// icon_composer_path specifies a `.icon` document compiled via `xcrun actool`.
	icon_composer_path string
	// appimage_full_bundle enables full self-contained AppImage mode.
	appimage_full_bundle bool
	// appimagetool_path sets a pinned appimagetool path.
	appimagetool_path string
	// appimage_runtime_file sets a pinned AppImage runtime file.
	appimage_runtime_file string
	// appimagetool_sha256 verifies SHA-256 of appimagetool_path.
	appimagetool_sha256 string
	// appimage_runtime_sha256 verifies SHA-256 of appimage_runtime_file.
	appimage_runtime_sha256 string
	// entry is the optional V entry target for mobile source-to-package builds.
	entry string
	// mobile_min_sdk sets Android minSdkVersion (default 24).
	mobile_min_sdk int = 24
	// mobile_target_sdk sets Android targetSdkVersion (default 34).
	mobile_target_sdk int = 34
	// mobile_orientation sets mobile screen orientation.
	mobile_orientation string = 'unspecified'
	// mobile_abis lists Android ABIs to compile.
	mobile_abis []string
	// mobile_permissions lists extra Android permissions.
	mobile_permissions []string
	// android_application_id overrides the Android package/applicationId.
	android_application_id string
	// ios_bundle_id overrides the iOS CFBundleIdentifier.
	ios_bundle_id string
	// ios_deployment_target sets iOS MinimumOSVersion.
	ios_deployment_target string = '15.0'
	// ios_team_id sets the Apple Developer team identifier.
	ios_team_id string
	// mobile_url_schemes lists mobile deep-link schemes.
	mobile_url_schemes []string
	// mobile_status_bar_style sets initial status-bar style (`auto`, `light`, `dark`).
	mobile_status_bar_style string = 'auto'
	// mobile_status_bar_background sets optional status-bar hex color.
	mobile_status_bar_background string
	// mobile_status_bar_overlay sets edge-to-edge overlay mode.
	mobile_status_bar_overlay bool = true
	// mobile_status_bar_visible sets initial status-bar visibility.
	mobile_status_bar_visible bool = true
	// mobile_usage_descriptions maps iOS NS*UsageDescription keys.
	mobile_usage_descriptions map[string]string
	// android_keystore_path sets the Android release keystore path.
	android_keystore_path string
	// android_keystore_env sets the env var name for the Android release keystore.
	android_keystore_env string
	// android_key_alias sets the Android release signing key alias.
	android_key_alias string
	// android_play_app_signing enables Play App Signing upload-key mode.
	android_play_app_signing bool
	// android_reproducible_foss enables F-Droid reproducible FOSS builds.
	android_reproducible_foss bool
	// ios_signing_identity sets the iOS signing identity.
	ios_signing_identity string
	// ios_provisioning_profile sets the iOS `.mobileprovision` path.
	ios_provisioning_profile string
	// ios_export_method sets `ad-hoc`, `development`, or `app-store`.
	ios_export_method string
	// ios_upload_testflight enables TestFlight upload helper planning.
	ios_upload_testflight bool
	// ios_notarize enables Apple notarization helper planning.
	ios_notarize bool
	// emit_dpi_manifest emits a Win32 PerMonitorV2 DPI manifest (default true).
	emit_dpi_manifest bool = true
	// deb holds Debian `.deb` relationships, metadata, extra files, and maintainer scripts.
	deb bundler.DebConfig
	// rpm holds RPM `.rpm` relationships, metadata, extra files, and scriptlets.
	rpm bundler.RpmConfig
	// windows_sign holds Windows Authenticode code-signing options.
	windows_sign bundler.WindowsSignConfig
	// windows_nsis holds Windows NSIS installer customization options.
	windows_nsis bundler.WindowsNsisConfig
	// windows_wix holds Windows WiX MSI installer customization options.
	windows_wix bundler.WindowsWixConfig
	// webview2_install_mode selects Windows WebView2 runtime delivery mode.
	webview2_install_mode bundler.WebView2InstallModeConfig
	// file_associations lists cross-platform document/file associations.
	file_associations []bundler.FileAssociation
	// universal_binary sets the optional secondary macOS slice binary for `lipo`.
	universal_binary string
	// url_schemes lists custom application URL schemes.
	url_schemes []string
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

	eff_bundle_id := if proj_cfg.bundle.bundle_id != '' {
		proj_cfg.bundle.bundle_id
	} else if proj_cfg.mobile.bundle_id != '' {
		proj_cfg.mobile.bundle_id
	} else {
		proj_cfg.app_id
	}
	cfg := bundler.PackageConfig{
		name:                         project_name.to_lower()
		version:                      version
		binary:                       binary_rel
		icon:                         resolved_icon
		description:                  desc
		bundle_id:                    eff_bundle_id
		app_category:                 proj_cfg.bundle.category
		mime_types:                   proj_cfg.bundle.mime_types
		icns:                         proj_cfg.bundle.icns
		ico:                          proj_cfg.bundle.ico
		webview2_loader:              wv2_loader
		webview2_bootstrapper:        proj_cfg.bundle.webview2_bootstrapper
		entitlements:                 proj_cfg.bundle.entitlements
		codesign_identity:            proj_cfg.bundle.codesign_identity
		notarize_profile:             proj_cfg.bundle.notarize_profile
		architecture:                 proj_cfg.bundle.architecture
		maintainer:                   proj_cfg.bundle.maintainer
		license:                      proj_cfg.bundle.license
		homepage:                     proj_cfg.bundle.homepage
		resources_dir:                dist_rel
		bundle_media_framework:       proj_cfg.bundle.bundle_media_framework
		assets_car:                   proj_cfg.bundle.assets_car
		external_bins:                proj_cfg.bundle.external_bins
		dmg_background:               proj_cfg.bundle.dmg_background
		resources:                    proj_cfg.bundle.resources
		resource_dirs:                proj_cfg.bundle.resource_dirs
		info_plist_merge:             proj_cfg.bundle.info_plist_merge
		info_plist_extra:             proj_cfg.bundle.info_plist_extra
		minimum_system_version:       proj_cfg.bundle.minimum_system_version
		copyright:                    proj_cfg.bundle.copyright
		adhoc_sign:                   proj_cfg.bundle.adhoc_sign
		external_bin_entitlements:    proj_cfg.bundle.external_bin_entitlements
		build_version:                proj_cfg.bundle.build_version
		display_name:                 proj_cfg.bundle.display_name
		dmg_files:                    proj_cfg.bundle.dmg_files
		dmg_window_width:             proj_cfg.bundle.dmg_window_width
		dmg_window_height:            proj_cfg.bundle.dmg_window_height
		dmg_icon_size:                proj_cfg.bundle.dmg_icon_size
		dmg_app_x:                    proj_cfg.bundle.dmg_app_x
		dmg_app_y:                    proj_cfg.bundle.dmg_app_y
		dmg_applications_x:           proj_cfg.bundle.dmg_applications_x
		dmg_applications_y:           proj_cfg.bundle.dmg_applications_y
		icon_composer_path:           proj_cfg.bundle.icon_composer_path
		appimage_full_bundle:         proj_cfg.bundle.appimage_full_bundle
		appimagetool_path:            proj_cfg.bundle.appimagetool_path
		appimage_runtime_file:        proj_cfg.bundle.appimage_runtime_file
		appimagetool_sha256:          proj_cfg.bundle.appimagetool_sha256
		appimage_runtime_sha256:      proj_cfg.bundle.appimage_runtime_sha256
		mobile_min_sdk:               proj_cfg.mobile.android.min_sdk
		mobile_target_sdk:            proj_cfg.mobile.android.target_sdk
		mobile_orientation:           proj_cfg.mobile.orientation
		mobile_abis:                  proj_cfg.mobile.android.abis
		mobile_permissions:           merge_mobile_permissions(proj_cfg.mobile.permissions, proj_cfg.mobile.android.permissions)
		android_application_id:       proj_cfg.mobile.android.application_id
		ios_bundle_id:                proj_cfg.mobile.ios.bundle_id
		ios_deployment_target:        proj_cfg.mobile.ios.deployment_target
		ios_team_id:                  proj_cfg.mobile.ios.team_id
		mobile_url_schemes:           proj_cfg.mobile.url_schemes
		mobile_status_bar_style:      proj_cfg.mobile.status_bar.style
		mobile_status_bar_background: proj_cfg.mobile.status_bar.background
		mobile_status_bar_overlay:    proj_cfg.mobile.status_bar.overlay
		mobile_status_bar_visible:    proj_cfg.mobile.status_bar.visible
		mobile_usage_descriptions:    proj_cfg.mobile.ios.usage_descriptions
		android_keystore_path:        proj_cfg.mobile.android.keystore_path
		android_keystore_env:         proj_cfg.mobile.android.keystore_env
		android_key_alias:            proj_cfg.mobile.android.key_alias
		android_play_app_signing:     proj_cfg.mobile.android.play_app_signing
		android_reproducible_foss:    proj_cfg.mobile.android.reproducible_foss
		ios_signing_identity:         proj_cfg.mobile.ios.signing_identity
		ios_provisioning_profile:     proj_cfg.mobile.ios.provisioning_profile
		ios_export_method:            proj_cfg.mobile.ios.export_method
		ios_upload_testflight:        proj_cfg.mobile.ios.upload_testflight
		ios_notarize:                 proj_cfg.mobile.ios.notarize
		emit_dpi_manifest:            proj_cfg.bundle.emit_dpi_manifest
		deb:                          proj_cfg.bundle.deb
		rpm:                          proj_cfg.bundle.rpm
		windows_sign:                 proj_cfg.bundle.windows_sign
		windows_nsis:                 proj_cfg.bundle.windows_nsis
		windows_wix:                  proj_cfg.bundle.windows_wix
		webview2_install_mode:        proj_cfg.bundle.webview2_install_mode
		file_associations:            proj_cfg.bundle.file_associations
		universal_binary:             proj_cfg.bundle.universal_binary
		url_schemes:                  proj_cfg.bundle.url_schemes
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
		'apk' {
			files = ['AndroidManifest.xml', 'res/values/strings.xml',
				'java/dev/vulpi/runtime/VulpiActivity.java', 'java/dev/vulpi/runtime/VulpiBridge.java',
				cfg.android_apk_file_name('release')!]
			output = 'target/mobile/android'
			package_output = 'target/mobile/android'
			staging = 'target/mobile/android/stage'
		}
		'aab' {
			files = ['AndroidManifest.xml', cfg.android_aab_file_name()!]
			output = 'target/mobile/android'
			package_output = 'target/mobile/android'
			staging = 'target/mobile/android/aab-stage'
		}
		'ios-app' {
			files = cfg.ios_bundle_plan(false)!
			output = 'target/mobile/ios-sim'
			package_output = 'target/mobile/ios-sim'
		}
		'ipa' {
			files = cfg.ios_bundle_plan(true)!
			output = 'target/mobile/ios'
			package_output = 'target/mobile/ios'
		}
		else {
			files = cfg.bundle_plan()!
		}
	}

	return BundlePlan{
		project_dir:                  project_dir
		project_name:                 project_name
		package_name:                 cfg.name
		version:                      cfg.version
		binary:                       cfg.binary
		icon:                         cfg.icon
		description:                  cfg.description
		output:                       output
		files:                        files
		format:                       format
		deb_file:                     deb_file
		package_output:               package_output
		staging:                      staging
		bundle_id:                    cfg.bundle_id
		architecture:                 cfg.architecture
		maintainer:                   cfg.maintainer
		category:                     cfg.app_category
		mime_types:                   cfg.mime_types
		icns:                         cfg.icns
		ico:                          cfg.ico
		webview2_loader:              cfg.webview2_loader
		webview2_bootstrapper:        cfg.webview2_bootstrapper
		entitlements:                 cfg.entitlements
		codesign_identity:            cfg.codesign_identity
		notarize_profile:             cfg.notarize_profile
		wix_upgrade_code:             proj_cfg.bundle.wix_upgrade_code
		license:                      cfg.license
		homepage:                     cfg.homepage
		resources_dir:                cfg.resources_dir
		bundle_media_framework:       proj_cfg.bundle.bundle_media_framework
		assets_car:                   proj_cfg.bundle.assets_car
		external_bins:                proj_cfg.bundle.external_bins
		dmg_background:               proj_cfg.bundle.dmg_background
		resources:                    proj_cfg.bundle.resources
		resource_dirs:                proj_cfg.bundle.resource_dirs
		info_plist_merge:             proj_cfg.bundle.info_plist_merge
		info_plist_extra:             proj_cfg.bundle.info_plist_extra
		minimum_system_version:       proj_cfg.bundle.minimum_system_version
		copyright:                    proj_cfg.bundle.copyright
		adhoc_sign:                   proj_cfg.bundle.adhoc_sign
		external_bin_entitlements:    proj_cfg.bundle.external_bin_entitlements
		build_version:                proj_cfg.bundle.build_version
		display_name:                 proj_cfg.bundle.display_name
		dmg_files:                    proj_cfg.bundle.dmg_files
		dmg_window_width:             proj_cfg.bundle.dmg_window_width
		dmg_window_height:            proj_cfg.bundle.dmg_window_height
		dmg_icon_size:                proj_cfg.bundle.dmg_icon_size
		dmg_app_x:                    proj_cfg.bundle.dmg_app_x
		dmg_app_y:                    proj_cfg.bundle.dmg_app_y
		dmg_applications_x:           proj_cfg.bundle.dmg_applications_x
		dmg_applications_y:           proj_cfg.bundle.dmg_applications_y
		icon_composer_path:           proj_cfg.bundle.icon_composer_path
		appimage_full_bundle:         proj_cfg.bundle.appimage_full_bundle
		appimagetool_path:            proj_cfg.bundle.appimagetool_path
		appimage_runtime_file:        proj_cfg.bundle.appimage_runtime_file
		appimagetool_sha256:          proj_cfg.bundle.appimagetool_sha256
		appimage_runtime_sha256:      proj_cfg.bundle.appimage_runtime_sha256
		entry:                        proj_cfg.entry
		mobile_min_sdk:               proj_cfg.mobile.android.min_sdk
		mobile_target_sdk:            proj_cfg.mobile.android.target_sdk
		mobile_orientation:           proj_cfg.mobile.orientation
		mobile_abis:                  proj_cfg.mobile.android.abis
		mobile_permissions:           merge_mobile_permissions(proj_cfg.mobile.permissions, proj_cfg.mobile.android.permissions)
		android_application_id:       proj_cfg.mobile.android.application_id
		ios_bundle_id:                proj_cfg.mobile.ios.bundle_id
		ios_deployment_target:        proj_cfg.mobile.ios.deployment_target
		ios_team_id:                  proj_cfg.mobile.ios.team_id
		mobile_url_schemes:           proj_cfg.mobile.url_schemes
		mobile_status_bar_style:      proj_cfg.mobile.status_bar.style
		mobile_status_bar_background: proj_cfg.mobile.status_bar.background
		mobile_status_bar_overlay:    proj_cfg.mobile.status_bar.overlay
		mobile_status_bar_visible:    proj_cfg.mobile.status_bar.visible
		mobile_usage_descriptions:    proj_cfg.mobile.ios.usage_descriptions
		android_keystore_path:        proj_cfg.mobile.android.keystore_path
		android_keystore_env:         proj_cfg.mobile.android.keystore_env
		android_key_alias:            proj_cfg.mobile.android.key_alias
		android_play_app_signing:     proj_cfg.mobile.android.play_app_signing
		android_reproducible_foss:    proj_cfg.mobile.android.reproducible_foss
		ios_signing_identity:         proj_cfg.mobile.ios.signing_identity
		ios_provisioning_profile:     proj_cfg.mobile.ios.provisioning_profile
		ios_export_method:            proj_cfg.mobile.ios.export_method
		ios_upload_testflight:        proj_cfg.mobile.ios.upload_testflight
		ios_notarize:                 proj_cfg.mobile.ios.notarize
		emit_dpi_manifest:            proj_cfg.bundle.emit_dpi_manifest
		deb:                          proj_cfg.bundle.deb
		rpm:                          proj_cfg.bundle.rpm
		windows_sign:                 proj_cfg.bundle.windows_sign
		windows_nsis:                 proj_cfg.bundle.windows_nsis
		windows_wix:                  proj_cfg.bundle.windows_wix
		webview2_install_mode:        proj_cfg.bundle.webview2_install_mode
		file_associations:            proj_cfg.bundle.file_associations
		universal_binary:             proj_cfg.bundle.universal_binary
		url_schemes:                  proj_cfg.bundle.url_schemes
	}
}

fn merge_mobile_permissions(base []string, extra []string) []string {
	mut seen := map[string]bool{}
	mut out := []string{}
	for p in base {
		t := p.trim_space()
		if t != '' && t !in seen {
			seen[t] = true
			out << t
		}
	}
	for p in extra {
		t := p.trim_space()
		if t != '' && t !in seen {
			seen[t] = true
			out << t
		}
	}
	return out
}

// bundle_config maps a BundlePlan to a bundler PackageConfig.
pub fn bundle_config(plan BundlePlan) bundler.PackageConfig {
	return bundler.PackageConfig{
		name:                         plan.package_name
		version:                      plan.version
		binary:                       plan.binary
		icon:                         plan.icon
		description:                  plan.description
		bundle_id:                    plan.bundle_id
		app_category:                 plan.category
		mime_types:                   plan.mime_types
		icns:                         plan.icns
		ico:                          plan.ico
		webview2_loader:              plan.webview2_loader
		webview2_bootstrapper:        plan.webview2_bootstrapper
		entitlements:                 plan.entitlements
		codesign_identity:            plan.codesign_identity
		notarize_profile:             plan.notarize_profile
		architecture:                 plan.architecture
		maintainer:                   plan.maintainer
		license:                      plan.license
		homepage:                     plan.homepage
		resources_dir:                plan.resources_dir
		bundle_media_framework:       plan.bundle_media_framework
		assets_car:                   plan.assets_car
		external_bins:                plan.external_bins
		dmg_background:               plan.dmg_background
		resources:                    plan.resources
		resource_dirs:                plan.resource_dirs
		info_plist_merge:             plan.info_plist_merge
		info_plist_extra:             plan.info_plist_extra
		minimum_system_version:       plan.minimum_system_version
		copyright:                    plan.copyright
		adhoc_sign:                   plan.adhoc_sign
		external_bin_entitlements:    plan.external_bin_entitlements
		build_version:                plan.build_version
		display_name:                 plan.display_name
		dmg_files:                    plan.dmg_files
		dmg_window_width:             plan.dmg_window_width
		dmg_window_height:            plan.dmg_window_height
		dmg_icon_size:                plan.dmg_icon_size
		dmg_app_x:                    plan.dmg_app_x
		dmg_app_y:                    plan.dmg_app_y
		dmg_applications_x:           plan.dmg_applications_x
		dmg_applications_y:           plan.dmg_applications_y
		icon_composer_path:           plan.icon_composer_path
		appimage_full_bundle:         plan.appimage_full_bundle
		appimagetool_path:            plan.appimagetool_path
		appimage_runtime_file:        plan.appimage_runtime_file
		appimagetool_sha256:          plan.appimagetool_sha256
		appimage_runtime_sha256:      plan.appimage_runtime_sha256
		mobile_min_sdk:               plan.mobile_min_sdk
		mobile_target_sdk:            plan.mobile_target_sdk
		mobile_orientation:           plan.mobile_orientation
		mobile_abis:                  plan.mobile_abis
		mobile_permissions:           plan.mobile_permissions
		android_application_id:       plan.android_application_id
		ios_bundle_id:                plan.ios_bundle_id
		ios_deployment_target:        plan.ios_deployment_target
		ios_team_id:                  plan.ios_team_id
		mobile_url_schemes:           plan.mobile_url_schemes
		mobile_status_bar_style:      plan.mobile_status_bar_style
		mobile_status_bar_background: plan.mobile_status_bar_background
		mobile_status_bar_overlay:    plan.mobile_status_bar_overlay
		mobile_status_bar_visible:    plan.mobile_status_bar_visible
		mobile_usage_descriptions:    plan.mobile_usage_descriptions
		android_keystore_path:        plan.android_keystore_path
		android_keystore_env:         plan.android_keystore_env
		android_key_alias:            plan.android_key_alias
		android_play_app_signing:     plan.android_play_app_signing
		android_reproducible_foss:    plan.android_reproducible_foss
		ios_signing_identity:         plan.ios_signing_identity
		ios_provisioning_profile:     plan.ios_provisioning_profile
		ios_export_method:            plan.ios_export_method
		ios_upload_testflight:        plan.ios_upload_testflight
		ios_notarize:                 plan.ios_notarize
		emit_dpi_manifest:            plan.emit_dpi_manifest
		deb:                          plan.deb
		rpm:                          plan.rpm
		windows_sign:                 plan.windows_sign
		windows_nsis:                 plan.windows_nsis
		windows_wix:                  plan.windows_wix
		webview2_install_mode:        plan.webview2_install_mode
		file_associations:            plan.file_associations
		universal_binary:             plan.universal_binary
		url_schemes:                  plan.url_schemes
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
	return run_bundle_plan_with_options(plan, false)
}

// run_bundle_plan_with_options materializes a BundlePlan and signs `--format app`
// bundles on macOS unless `no_sign` is true.
pub fn run_bundle_plan_with_options(plan BundlePlan, no_sign bool) ![]string {
	verify_bundle_manifest(plan.project_dir, 'manifest.json')!
	bin_abs := os.join_path(plan.project_dir, plan.binary)
	if !os.is_file(bin_abs) {
		return error('built binary not found: ${bin_abs} (run `vulpi build ${plan.project_dir}` first)')
	}
	out_dir := os.join_path(plan.project_dir, plan.output)
	cfg := bundle_config(plan)
	match plan.format {
		'app' {
			written := cfg.materialize_macos_bundle(plan.project_dir, out_dir)!
			cfg.sign_macos_app_bundle(plan.project_dir, out_dir, no_sign)!
			return written
		}
		'windows' {
			written := cfg.materialize_windows_bundle(plan.project_dir, out_dir)!
			cfg.sign_windows_bundle_dir(out_dir, written, no_sign)!
			return written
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
	return run_bundle_plan_format_with_options(plan, false)
}

// run_bundle_plan_format_with_options dispatches on plan.format with optional `no_sign`.
pub fn run_bundle_plan_format_with_options(plan BundlePlan, no_sign bool) ![]string {
	verify_bundle_manifest(plan.project_dir, 'manifest.json')!
	cfg := bundle_config(plan)
	out_abs := os.join_path(plan.project_dir, plan.output)
	if plan.format in ['apk', 'aab', 'ios-app', 'ipa'] {
		proj_cfg := load_project_config(plan.project_dir) or { VulpiProjectConfig{} }
		dist_rel := resolve_dist_dir(plan.project_dir, proj_cfg)
		entry_file := if plan.entry != '' { plan.entry } else { 'main.v' }
		if dist_rel != '' {
			generate_embedded_assets_file(plan.project_dir, entry_file, dist_rel, plan.output)!
		}
		v_target := v_compile_target(if plan.entry != '' { plan.entry } else { '.' })
		return match plan.format {
			'apk' {
				[cfg.build_android_apk(plan.project_dir, v_target, out_abs, true)!]
			}
			'aab' {
				[cfg.build_android_aab(plan.project_dir, v_target, out_abs, true)!]
			}
			'ios-app' {
				[cfg.build_ios_app(plan.project_dir, v_target, out_abs, true, false, true)!]
			}
			else {
				[cfg.build_ios_app(plan.project_dir, v_target, out_abs, false, true, true)!]
			}
		}
	}
	bin_abs := os.join_path(plan.project_dir, plan.binary)
	if !os.is_file(bin_abs) {
		return error('built binary not found: ${bin_abs} (run `vulpi build ${plan.project_dir}` first)')
	}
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
			return [cfg.build_windows_nsis_with_options(plan.project_dir, out_abs, no_sign)!]
		}
		'msi' {
			upgrade_code := cfg.effective_wix_upgrade_code(plan.wix_upgrade_code)
			return [cfg.build_windows_msi_with_options(plan.project_dir, out_abs, upgrade_code,
				no_sign)!]
		}
		else {
			return run_bundle_plan_with_options(plan, no_sign)!
		}
	}
}
