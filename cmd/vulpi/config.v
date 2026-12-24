// Project configuration parser (`vulpi.config.json` + `v.mod` fallback)
// preserving full backward compatibility for `v.mod`-only Vulpi projects.
module main

import json2
import os
import vulpi.bundler
import vulpi.capabilities

// VulpiBundleConfig holds optional bundle metadata from `vulpi.config.json`.
pub struct VulpiBundleConfig {
pub:
	// bundle_id is the reverse-DNS application identifier (e.g. `com.example.app`).
	bundle_id string
	// icon is the relative path to the primary icon (`.png`, `.svg`, `.xpm`).
	icon string
	// icns is the relative path to a macOS `.icns` icon.
	icns string
	// ico is the relative path to a Windows `.ico` icon.
	ico string
	// architecture overrides the target package architecture (e.g. `amd64`, `arm64`).
	architecture string
	// maintainer is the Debian/RPM package maintainer string.
	maintainer string
	// category is the freedesktop `.desktop` category (default `Utility`).
	category string
	// mime_types lists XDG MIME types handled by the application.
	mime_types []string
	// license is the SPDX license identifier.
	license string
	// homepage is the project URL.
	homepage string
	// webview2_loader is a custom relative path to `WebView2Loader.dll`.
	webview2_loader string
	// webview2_bootstrapper is a relative path to the evergreen bootstrapper.
	webview2_bootstrapper string
	// entitlements is a relative path to a macOS entitlements plist.
	entitlements string
	// codesign_identity is the macOS/Windows code-signing identity.
	codesign_identity string
	// notarize_profile is the macOS `notarytool` keychain profile.
	notarize_profile string
	// wix_upgrade_code is the Windows WiX MSI upgrade GUID.
	wix_upgrade_code string
	// formats lists preferred bundle/package formats.
	formats []string
	// bundle_media_framework opts Linux AppImage into GStreamer + patchelf RPATH bundling.
	bundle_media_framework bool
	// assets_car specifies a compiled macOS `Assets.car` path.
	assets_car string
	// external_bins lists auxiliary external/sidecar binary paths.
	external_bins []string
	// dmg_background specifies a custom macOS DMG background image.
	dmg_background string
	// resources lists declarative production resources staged into the bundle.
	resources []bundler.ResourceEntry
	// resource_dirs lists declarative directory-tree resources staged recursively into the bundle.
	resource_dirs []bundler.ResourceEntry
	// info_plist_merge specifies a relative path to a custom macOS Info.plist merge file.
	info_plist_merge string
	// info_plist_extra specifies extra macOS Info.plist key/value pairs.
	info_plist_extra map[string]string
	// minimum_system_version sets LSMinimumSystemVersion on macOS.
	minimum_system_version string
	// copyright sets NSHumanReadableCopyright on macOS.
	copyright string
	// adhoc_sign enables ad-hoc macOS codesign (`--sign -`) when codesign_identity is empty.
	adhoc_sign bool
	// external_bin_entitlements maps external binary names/paths to dedicated entitlements plists.
	external_bin_entitlements map[string]string
	// build_version sets macOS CFBundleVersion (defaults to version).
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
	// appimage_runtime_file sets a pinned AppImage runtime file (`--runtime-file`).
	appimage_runtime_file string
	// appimagetool_sha256 verifies SHA-256 of appimagetool_path.
	appimagetool_sha256 string
	// appimage_runtime_sha256 verifies SHA-256 of appimage_runtime_file.
	appimage_runtime_sha256 string
	// emit_dpi_manifest emits a Win32 PerMonitorV2 DPI-aware sidecar manifest (default true).
	emit_dpi_manifest bool = true
	// deb holds Debian `.deb` relationships, metadata, extra files, and maintainer scripts.
	deb bundler.DebConfig
	// rpm holds RPM `.rpm` relationships, metadata, extra files, and scriptlets.
	rpm bundler.RpmConfig
	// windows_sign holds Windows Authenticode code-signing configuration (`bundle.windows`).
	windows_sign bundler.WindowsSignConfig
	// windows_nsis holds Windows NSIS installer customization (`bundle.windows.nsis`).
	windows_nsis bundler.WindowsNsisConfig
	// windows_wix holds Windows WiX MSI installer customization (`bundle.windows.wix`).
	windows_wix bundler.WindowsWixConfig
	// webview2_install_mode configures Windows WebView2 runtime delivery (`bundle.windows.webview_install_mode`).
	webview2_install_mode bundler.WebView2InstallModeConfig
	// file_associations lists cross-platform document/file associations (`bundle.file_associations`).
	file_associations []bundler.FileAssociation
	// universal_binary holds the optional secondary macOS slice binary for `lipo`.
	universal_binary string
	// url_schemes lists custom application URL schemes (`bundle.url_schemes`).
	url_schemes []string
}

// VulpiUpdaterConfig holds top-level `updater` settings from `vulpi.config.json`.
pub struct VulpiUpdaterConfig {
pub:
	// active enables runtime auto-updater checks.
	active bool
	// channel sets the expected signed release channel (default `stable`).
	channel string = 'stable'
	// endpoints lists HTTPS update manifest endpoints (`latest.json`).
	endpoints []string
	// pubkey holds an Ed25519 public key hex string or JSON trust map.
	pubkey string
	// trusted_keys maps 16-hex `key_id` values to 64-hex Ed25519 public keys.
	trusted_keys map[string]string
	// auto_check controls automatic startup update checks (default true).
	auto_check bool = true
	// dialog controls whether built-in update dialogs are shown.
	dialog bool
}

// VulpiMobileIosConfig holds iOS-specific mobile configuration from `vulpi.config.json`.
pub struct VulpiMobileIosConfig {
pub:
	// team_id is the optional Apple Developer team identifier.
	team_id string
	// deployment_target is the minimum iOS version (default `15.0`).
	deployment_target string = '15.0'
	// bundle_id overrides the iOS CFBundleIdentifier.
	bundle_id string
	// usage_descriptions overrides iOS Info.plist `NS*UsageDescription` strings.
	usage_descriptions map[string]string
	// signing_identity sets the Apple Distribution/Development signing identity.
	signing_identity string
	// provisioning_profile sets the path to an iOS `.mobileprovision` file.
	provisioning_profile string
	// export_method sets `ad-hoc`, `development`, or `app-store`.
	export_method string
	// upload_testflight enables TestFlight / App Store Connect upload validation.
	upload_testflight bool
	// notarize enables Apple notarization helper validation.
	notarize bool
	// swift_packages lists pinned SwiftPM package dependencies for Xcode IDE projects.
	swift_packages []bundler.IosSwiftPackageDependency
	// cocoapods lists pinned CocoaPods dependencies for Podfile generation.
	cocoapods []bundler.IosCocoaPodDependency
}

// VulpiMobileAndroidConfig holds Android-specific mobile configuration from `vulpi.config.json`.
pub struct VulpiMobileAndroidConfig {
pub:
	// min_sdk is the Android minSdkVersion (default 24).
	min_sdk int = 24
	// target_sdk is the Android targetSdkVersion (default 34).
	target_sdk int = 34
	// application_id overrides the Android package/applicationId.
	application_id string
	// abis lists Android ABIs to compile into `lib/<abi>/libvulpi_app.so`.
	abis []string
	// permissions lists additional Android `<uses-permission>` names.
	permissions []string
	// keystore_path sets the path to a release keystore (JKS or PKCS12).
	keystore_path string
	// keystore_env sets the env var name holding the release keystore path.
	keystore_env string
	// key_alias sets the signing key alias inside the release keystore.
	key_alias string
	// play_app_signing enables Play App Signing upload-key mode.
	play_app_signing bool
	// reproducible_foss enables F-Droid reproducible FOSS builds.
	reproducible_foss bool
	// dependencies lists pinned Maven/Gradle dependencies for Android Studio IDE projects.
	dependencies []bundler.AndroidMavenDependency
	// kotlin enables Kotlin Android Gradle plugin support.
	kotlin bool
	// gradle_version pins the Gradle wrapper version.
	gradle_version string
	// agp_version pins the Android Gradle Plugin version.
	agp_version string
}

// VulpiMobileStatusBarConfig holds mobile status-bar styling options from `vulpi.config.json`.
pub struct VulpiMobileStatusBarConfig {
pub:
	// style controls light/dark foreground appearance (`auto`, `light`, `dark`).
	style string = 'auto'
	// background sets an optional hex color (`#RGB`, `#RRGGBB`, or `#AARRGGBB`).
	background string
	// overlay keeps web content behind the translucent status bar with safe-area insets.
	overlay bool = true
	// visible shows or hides the status bar at startup.
	visible bool = true
}

// VulpiMobileConfig holds optional mobile build/packaging metadata from `vulpi.config.json`.
pub struct VulpiMobileConfig {
pub:
	// bundle_id is the shared reverse-DNS mobile application identifier.
	bundle_id string
	// orientation is `portrait`, `landscape`, or `unspecified`.
	orientation string = 'unspecified'
	// status_bar configures initial mobile status-bar appearance.
	status_bar VulpiMobileStatusBarConfig
	// url_schemes lists custom mobile deep-link URL schemes.
	url_schemes []string
	// permissions lists logical mobile runtime permissions.
	permissions []string
	// ios holds iOS-specific overrides.
	ios VulpiMobileIosConfig
	// android holds Android-specific overrides.
	android VulpiMobileAndroidConfig
	// plugins lists third-party native mobile plugin declarations (sources, Maven/SPM/Pods, permissions, manifest entries).
	plugins []bundler.MobileNativePluginSpec
}

// VulpiWindowConfig holds window configuration parsed from `window` or `windows[]`.
pub struct VulpiWindowConfig {
pub:
	// id is the window identifier (default `'main'`).
	id string = 'main'
	// title is the initial window title.
	title string
	// width is the initial window width in pixels.
	width int
	// height is the initial window height in pixels.
	height int
	// min_width is the optional minimum window width in pixels.
	min_width int
	// min_height is the optional minimum window height in pixels.
	min_height int
	// resizable controls whether the window can be resized (default true).
	resizable bool = true
	// fullscreen controls whether the window launches fullscreen.
	fullscreen bool
	// maximized controls whether the window launches maximized.
	maximized bool
	// decorations controls native window titlebar/borders (default true).
	decorations bool = true
	// transparent requests a transparent window surface.
	transparent bool
	// always_on_top keeps the window above other windows.
	always_on_top bool
	// visible controls whether the window is initially shown (default true).
	visible bool = true
	// drag_drop_enabled controls whether OS drag-and-drop is enabled (default true).
	drag_drop_enabled bool = true
	// devtools enables developer tools on this window.
	devtools bool
	// url is the initial URL loaded by this window.
	url string
	// icon is the relative path to the window icon image.
	icon string
	// user_data_folder overrides the WebView user data directory.
	user_data_folder string
	// data_dir overrides the persistent WebView data directory.
	data_dir string
	// cache_dir overrides the WebView cache directory.
	cache_dir string
	// allow_devtools_release permits developer tools when built with `-d vulpi_allow_devtools`.
	allow_devtools_release bool
}

// VulpiWebviewConfig holds webview engine and security guard settings from `webview`.
pub struct VulpiWebviewConfig {
pub:
	// devtools enables developer tools inspector when permitted.
	devtools bool
	// user_agent overrides the default User-Agent string.
	user_agent string
	// zoom_hotkeys permits zoom keyboard shortcuts inside the webview.
	zoom_hotkeys bool = true
	// background_color sets the initial hex background color.
	background_color string
	// autoplay permits media autoplay when true.
	autoplay bool
	// incognito uses ephemeral non-persistent profile storage when true.
	incognito bool
	// origins lists additional allowed origins.
	origins []string
	// dev_origins lists development-only origins permitted in non-release builds.
	dev_origins []string
	// devtools_shortcut_enabled enables Ctrl+Shift+I / Cmd+Option+I when devtools are permitted.
	devtools_shortcut_enabled bool = true
	// csp holds an optional Content-Security-Policy string.
	csp string
	// csp_disabled is true when `csp` was explicitly set to `false` or `null`.
	csp_disabled bool
	// disable_webrtc disables WebRTC peer connections where supported.
	disable_webrtc bool
	// disable_link_preconnect disables speculative link preconnect hints.
	disable_link_preconnect bool
	// data_dir overrides the persistent WebView data directory.
	data_dir string
	// cache_dir overrides the WebView cache directory.
	cache_dir string
	// user_data_folder overrides the WebView user data directory.
	user_data_folder string
	// allow_devtools_release permits developer tools when built with `-d vulpi_allow_devtools`.
	allow_devtools_release bool
	// require_sandbox fails WebView creation when sandboxing is unavailable.
	require_sandbox bool
	// min_engine_version specifies the minimum acceptable web engine version.
	min_engine_version string
	// engine_policy specifies `warn`, `block_remote`, or `refuse`.
	engine_policy string = 'warn'
	// strict_guards fails WebView creation when requested security guards are unsupported.
	strict_guards bool
	// bridge_main_frame_only restricts native bridge registration and script injection to the main frame.
	bridge_main_frame_only bool = true
	// allowed_schemes lists additional app-registered URI schemes allowed by navigation policy.
	allowed_schemes []string
	// headers lists custom HTTP response headers emitted on `vulpi://app/` responses.
	headers map[string]string
	// freeze_prototype freezes core JS prototypes at document start when true.
	freeze_prototype bool
	// csp_nonces enables per-response cryptographic CSP nonces for HTML responses.
	csp_nonces bool
	// auto_csp_hashes computes build-time SHA-256 CSP hashes for bundled inline scripts/styles (default true).
	auto_csp_hashes bool = true
}

// VulpiSecurityConfig holds top-level `security` settings from `vulpi.config.json`.
pub struct VulpiSecurityConfig {
pub:
	// csp holds an optional Content-Security-Policy string.
	csp string
	// csp_disabled is true when `csp` was explicitly set to `false` or `null`.
	csp_disabled bool
	// capabilities_file points to an external capabilities manifest file.
	capabilities_file string
	// allow_devtools_release permits developer tools when built with `-d vulpi_allow_devtools`.
	allow_devtools_release bool
	// require_sandbox fails WebView creation when sandboxing is unavailable.
	require_sandbox bool
	// min_engine_version specifies the minimum acceptable web engine version.
	min_engine_version string
	// engine_policy specifies `warn`, `block_remote`, or `refuse`.
	engine_policy string = 'warn'
	// bridge_main_frame_only restricts native bridge registration and script injection to the main frame.
	bridge_main_frame_only bool = true
	// allowed_schemes lists additional app-registered URI schemes allowed by navigation policy.
	allowed_schemes []string
	// headers lists custom HTTP response headers emitted on `vulpi://app/` responses.
	headers map[string]string
	// freeze_prototype freezes core JS prototypes at document start when true.
	freeze_prototype bool
	// csp_nonces enables per-response cryptographic CSP nonces for HTML responses.
	csp_nonces bool
	// auto_csp_hashes computes build-time SHA-256 CSP hashes for bundled inline scripts/styles (default true).
	auto_csp_hashes bool = true
}

// VulpiProjectConfig holds parsed `vulpi.config.json` and `v.mod` fields.
pub struct VulpiProjectConfig {
pub:
	// has_config_file is true when `vulpi.config.json` was present.
	has_config_file bool
	// entry is the optional V entrypoint file path (e.g. `main.v` or `src-vulpi/main.v`).
	entry string
	// app_id is the reverse-DNS application identifier.
	app_id string
	// name is the configured application name.
	name string
	// version is the configured application version.
	version string
	// description is the one-line application description.
	description string
	// dist_dir is the frontend build output directory (e.g. `dist` or `frontend/dist`).
	dist_dir string
	// dev_url is the frontend dev-server URL used during `vulpi dev` HMR.
	dev_url string
	// frontend_build is the optional command run before `v` compile (e.g. `npm run build`).
	frontend_build string
	// frontend_build_cmds holds normalized string/array commands from beforeBuildCommand.
	frontend_build_cmds []string
	// capabilities lists granted capability identifiers.
	capabilities []string
	// plugins lists declared plugin names in `vulpi.config.json`.
	plugins []string
	// bundle holds optional bundler settings.
	bundle VulpiBundleConfig
	// mobile holds optional Android and iOS mobile packaging settings.
	mobile VulpiMobileConfig
	// has_mobile_config is true when `mobile` is explicitly configured in `vulpi.config.json`.
	has_mobile_config bool
	// before_dev_command is the optional command spawned by `vulpi dev` (`build.beforeDevCommand`).
	before_dev_command string
	// before_dev_cmds holds normalized string/array commands from beforeDevCommand.
	before_dev_cmds []string
	// dev_stop_timeout_ms sets graceful stop timeout before SIGKILL in `vulpi dev` (default 3000).
	dev_stop_timeout_ms int = 3000
	// watch_paths lists extra relative paths watched by `vulpi dev`.
	watch_paths []string
	// watch_ignore lists relative path prefixes ignored by `vulpi dev`.
	watch_ignore []string
	// v_flags_default holds default V compiler flags from `build.vFlags`.
	v_flags_default []string
	// v_flags_dev holds dev-profile V compiler flags from `build.vFlags`.
	v_flags_dev []string
	// v_flags_release holds release-profile V compiler flags from `build.vFlags`.
	v_flags_release []string
	// deprecated_top_level_resources is true when deprecated top-level `resources` was merged into `bundle.resources`.
	deprecated_top_level_resources bool
	// window holds primary window configuration from top-level `window`.
	window VulpiWindowConfig
	// windows holds multi-window configuration entries from top-level `windows`.
	windows []VulpiWindowConfig
	// webview holds default webview engine and security guard settings.
	webview VulpiWebviewConfig
	// security holds top-level `security` configuration settings.
	security VulpiSecurityConfig
	// updater holds top-level `updater` configuration settings.
	updater VulpiUpdaterConfig
	// has_cli_config is true when a declarative `cli` section is declared in `vulpi.config.json`.
	has_cli_config bool
}

// load_project_config loads optional `vulpi.config.json` and `v.mod` from
// `project_dir`. Projects without `vulpi.config.json` succeed with defaults.
pub fn load_project_config(project_dir string) !VulpiProjectConfig {
	cfg_path := os.join_path(project_dir, 'vulpi.config.json')
	vmod_path := os.join_path(project_dir, 'v.mod')
	vmod := os.read_file(vmod_path) or { '' }
	vmod_caps := parse_vmod_capabilities(vmod)

	if !os.is_file(cfg_path) {
		return VulpiProjectConfig{
			has_config_file: false
			name:            parse_vmod_field(vmod, 'name')
			version:         parse_vmod_field(vmod, 'version')
			description:     parse_vmod_field(vmod, 'description')
			capabilities:    vmod_caps
		}
	}
	raw := os.read_file(cfg_path)!
	return parse_vulpi_config_json(raw, vmod, vmod_caps)!
}

// parse_vulpi_config_json parses `raw` `vulpi.config.json` text and merges
// `v.mod` defaults.
pub fn parse_vulpi_config_json(raw string, vmod_content string, vmod_caps []string) !VulpiProjectConfig {
	root_any := json2.decode[json2.Any](raw.trim_space()) or {
		return error('invalid vulpi.config.json: ${err.msg()}')
	}
	root := root_any.as_map()

	mut entry := cfg_str(root, 'entry')
	mut app_id := cfg_str(root, 'app_id')
	if app_id == '' {
		app_id = cfg_str(root, 'id')
	}
	if app_id == '' {
		app_id = cfg_str(root, 'identifier')
	}
	mut name := cfg_str(root, 'name')
	mut version := cfg_str(root, 'version')
	mut description := cfg_str(root, 'description')
	mut dist_dir := cfg_str(root, 'distDir')
	if dist_dir == '' {
		dist_dir = cfg_str(root, 'dist_dir')
	}
	mut dev_url := cfg_str(root, 'devUrl')
	if dev_url == '' {
		dev_url = cfg_str(root, 'dev_url')
	}
	mut frontend_build := cfg_str(root, 'frontendBuild')
	if frontend_build == '' {
		frontend_build = cfg_str(root, 'frontend_build')
	}
	if frontend_build == '' {
		frontend_build = cfg_str(root, 'buildCmd')
	}

	if app_any := root['app'] {
		app_map := app_any.as_map()
		if entry == '' {
			entry = cfg_str(app_map, 'entry')
		}
		if app_id == '' {
			app_id = cfg_str(app_map, 'id')
		}
		if name == '' {
			name = cfg_str(app_map, 'name')
		}
		if version == '' {
			version = cfg_str(app_map, 'version')
		}
		if description == '' {
			description = cfg_str(app_map, 'description')
		}
	}
	mut before_dev_command := cfg_str(root, 'beforeDevCommand')
	if before_dev_command == '' {
		before_dev_command = cfg_str(root, 'before_dev_command')
	}
	mut frontend_build_cmds := if frontend_build != '' { [frontend_build] } else { []string{} }
	mut before_dev_cmds := if before_dev_command != '' { [before_dev_command] } else { []string{} }
	mut dev_stop_timeout_ms := 3000
	mut watch_paths := []string{}
	mut watch_ignore := []string{}
	mut v_flags_default := []string{}
	mut v_flags_dev := []string{}
	mut v_flags_release := []string{}
	if build_any := root['build'] {
		build_map := build_any.as_map()
		if dist_dir == '' {
			dist_dir = cfg_str(build_map, 'distDir')
		}
		if dist_dir == '' {
			dist_dir = cfg_str(build_map, 'frontendDist')
		}
		if dev_url == '' {
			dev_url = cfg_str(build_map, 'devUrl')
		}
		if dev_url == '' {
			dev_url = cfg_str(build_map, 'dev_url')
		}
		if frontend_build == '' {
			cmds := cfg_cmd_list(build_map, 'beforeBuildCommand')
			if cmds.len > 0 {
				frontend_build_cmds = cmds.clone()
				frontend_build = cmds.join(' && ')
			} else {
				fb := first_non_empty(cfg_str(build_map, 'frontendBuild'), first_non_empty(cfg_str(build_map,
					'frontend_build'), cfg_str(build_map, 'buildCmd')))
				if fb != '' {
					frontend_build = fb
					frontend_build_cmds = [fb]
				}
			}
		}
		if before_dev_command == '' {
			dcmds := cfg_cmd_list(build_map, 'beforeDevCommand')
			if dcmds.len > 0 {
				before_dev_cmds = dcmds.clone()
				before_dev_command = dcmds.join(' && ')
			}
		}
		if 'devStopTimeoutMs' in build_map {
			dev_stop_timeout_ms = cfg_int(build_map, 'devStopTimeoutMs', 3000)
		} else if 'dev_stop_timeout_ms' in build_map {
			dev_stop_timeout_ms = cfg_int(build_map, 'dev_stop_timeout_ms', 3000)
		}
		if dev_stop_timeout_ms < 0 {
			dev_stop_timeout_ms = 0
		}
		watch_paths = cfg_str_list(build_map, 'watchPaths')
		if watch_paths.len == 0 {
			watch_paths = cfg_str_list(build_map, 'watch_paths')
		}
		watch_ignore = cfg_str_list(build_map, 'watchIgnore')
		if watch_ignore.len == 0 {
			watch_ignore = cfg_str_list(build_map, 'watch_ignore')
		}
		vf_def, vf_dev, vf_rel := parse_v_flags_config(build_map)
		v_flags_default = vf_def.clone()
		v_flags_dev = vf_dev.clone()
		v_flags_release = vf_rel.clone()
	}

	if entry != '' {
		validate_relative_entry(entry)!
	}

	if name == '' {
		name = parse_vmod_field(vmod_content, 'name')
	}
	if version == '' {
		version = parse_vmod_field(vmod_content, 'version')
	}
	if description == '' {
		description = parse_vmod_field(vmod_content, 'description')
	}

	mut caps := vmod_caps.clone()
	if cap_any := root['capabilities'] {
		match cap_any {
			[]json2.Any {
				for item in cap_any {
					if item is string {
						if item !in caps {
							caps << item
						}
					}
				}
			}
			map[string]json2.Any {
				if manifest := capabilities.load_manifest_json(raw) {
					pset := manifest.to_permission_set()
					for allow in pset.allow {
						if allow.command != '' && allow.command !in caps {
							caps << allow.command
						}
					}
				}
			}
			else {}
		}
	}

	mut plugins := cfg_str_list(root, 'plugins')
	mut b_map := map[string]json2.Any{}
	if b_any := root['bundle'] {
		b_map = b_any.as_map()
	} else if b_any := root['bundler'] {
		b_map = b_any.as_map()
	}
	mut bundle_id := cfg_str(b_map, 'bundle_id')
	if bundle_id == '' {
		bundle_id = cfg_str(b_map, 'id')
	}
	if bundle_id == '' {
		bundle_id = cfg_str(b_map, 'identifier')
	}
	if bundle_id == '' {
		bundle_id = app_id
	}
	mut bundle_resources := cfg_resource_entries(b_map, 'resources')
	mut deprecated_top_level_resources := false
	if top_res_any := root['resources'] {
		if top_res_any is []json2.Any || top_res_any is map[string]json2.Any {
			top_res := cfg_resource_entries(root, 'resources')
			if top_res.len > 0 {
				deprecated_top_level_resources = true
				for tr in top_res {
					bundle_resources << tr
				}
			}
		}
	}
	mut dmg_map := map[string]json2.Any{}
	if dmg_any := b_map['dmg'] {
		dmg_map = dmg_any.as_map()
	}
	dmg_bg := first_non_empty(cfg_str(dmg_map, 'background'), cfg_str(b_map, 'dmg_background'))
	mut dmg_w := cfg_int(dmg_map, 'window_width', cfg_int(b_map, 'dmg_window_width', 640))
	mut dmg_h := cfg_int(dmg_map, 'window_height', cfg_int(b_map, 'dmg_window_height', 400))
	if ws_any := dmg_map['window_size'] {
		match ws_any {
			map[string]json2.Any {
				w := cfg_int(ws_any, 'width', 0)
				h := cfg_int(ws_any, 'height', 0)
				if w > 0 {
					dmg_w = w
				}
				if h > 0 {
					dmg_h = h
				}
			}
			[]json2.Any {
				if ws_any.len >= 2 {
					w := ws_any[0].int()
					h := ws_any[1].int()
					if w > 0 {
						dmg_w = w
					}
					if h > 0 {
						dmg_h = h
					}
				}
			}
			else {}
		}
	}
	mut ai_map := map[string]json2.Any{}
	if ai_any := b_map['appimage'] {
		ai_map = ai_any.as_map()
	}
	ai_full := cfg_bool(b_map, 'appimage_full_bundle') || cfg_bool(ai_map, 'full_bundle')
		|| cfg_bool(ai_map, 'self_contained')
	ai_tool := first_non_empty(cfg_str(ai_map, 'appimagetool_path'), cfg_str(b_map, 'appimagetool_path'))
	ai_rt := first_non_empty(cfg_str(ai_map, 'appimage_runtime_file'), cfg_str(b_map, 'appimage_runtime_file'))
	ai_tool_sha := first_non_empty(cfg_str(ai_map, 'appimagetool_sha256'), cfg_str(b_map,
		'appimagetool_sha256'))
	ai_rt_sha := first_non_empty(cfg_str(ai_map, 'appimage_runtime_sha256'), cfg_str(b_map,
		'appimage_runtime_sha256'))

	mut deb_map := map[string]json2.Any{}
	if dm_any := b_map['deb'] {
		deb_map = dm_any.as_map()
	}
	deb_cfg := bundler.DebConfig{
		depends:                 cfg_str_list(deb_map, 'depends')
		recommends:              cfg_str_list(deb_map, 'recommends')
		provides:                cfg_str_list(deb_map, 'provides')
		conflicts:               cfg_str_list(deb_map, 'conflicts')
		replaces:                cfg_str_list(deb_map, 'replaces')
		files:                   cfg_str_map(deb_map, 'files')
		section:                 cfg_str(deb_map, 'section')
		priority:                cfg_str(deb_map, 'priority')
		changelog:               cfg_str(deb_map, 'changelog')
		pre_install_script:      cfg_str(deb_map, 'pre_install_script')
		post_install_script:     cfg_str(deb_map, 'post_install_script')
		pre_remove_script:       cfg_str(deb_map, 'pre_remove_script')
		post_remove_script:      cfg_str(deb_map, 'post_remove_script')
		disable_default_depends: cfg_bool(deb_map, 'disable_default_depends')
	}

	mut rpm_map := map[string]json2.Any{}
	if rm_any := b_map['rpm'] {
		rpm_map = rm_any.as_map()
	}
	rpm_cfg := bundler.RpmConfig{
		depends:             cfg_str_list(rpm_map, 'depends')
		recommends:          cfg_str_list(rpm_map, 'recommends')
		provides:            cfg_str_list(rpm_map, 'provides')
		conflicts:           cfg_str_list(rpm_map, 'conflicts')
		replaces:            cfg_str_list(rpm_map, 'replaces')
		files:               cfg_str_map(rpm_map, 'files')
		release:             cfg_str(rpm_map, 'release')
		pre_install_script:  cfg_str(rpm_map, 'pre_install_script')
		post_install_script: cfg_str(rpm_map, 'post_install_script')
		pre_remove_script:   cfg_str(rpm_map, 'pre_remove_script')
		post_remove_script:  cfg_str(rpm_map, 'post_remove_script')
	}

	mut win_map := map[string]json2.Any{}
	if wm_any := b_map['windows'] {
		win_map = wm_any.as_map()
	}
	win_sign_cfg := bundler.WindowsSignConfig{
		sign_command:           first_non_empty(cfg_str(win_map, 'sign_command'), cfg_str(win_map,
			'signCommand'))
		digest_algorithm:       first_non_empty(cfg_str(win_map, 'digest_algorithm'),
			cfg_str(win_map, 'digestAlgorithm'))
		timestamp_url:          first_non_empty(cfg_str(win_map, 'timestamp_url'), cfg_str(win_map,
			'timestampUrl'))
		tsp:                    cfg_bool_default(win_map, 'tsp', true)
		certificate_thumbprint: first_non_empty(cfg_str(win_map, 'certificate_thumbprint'),
			cfg_str(win_map, 'certificateThumbprint'))
	}
	win_allow_downgrades := cfg_bool(win_map, 'allow_downgrades')
		|| cfg_bool(win_map, 'allowDowngrades')
	mut nsis_map := map[string]json2.Any{}
	if nm_any := win_map['nsis'] {
		nsis_map = nm_any.as_map()
	}
	win_nsis_cfg := bundler.WindowsNsisConfig{
		install_mode:              first_non_empty(cfg_str(nsis_map, 'install_mode'),
			cfg_str(nsis_map, 'installMode'))
		languages:                 cfg_str_list(nsis_map, 'languages')
		display_language_selector: cfg_bool(nsis_map, 'display_language_selector')
			|| cfg_bool(nsis_map, 'displayLanguageSelector')
		license_file:              first_non_empty(cfg_str(nsis_map, 'license_file'),
			cfg_str(nsis_map, 'licenseFile'))
		header_image:              first_non_empty(cfg_str(nsis_map, 'header_image'),
			cfg_str(nsis_map, 'headerImage'))
		sidebar_image:             first_non_empty(cfg_str(nsis_map, 'sidebar_image'),
			cfg_str(nsis_map, 'sidebarImage'))
		installer_icon:            first_non_empty(cfg_str(nsis_map, 'installer_icon'),
			cfg_str(nsis_map, 'installerIcon'))
		uninstall_icon:            first_non_empty(cfg_str(nsis_map, 'uninstall_icon'),
			cfg_str(nsis_map, 'uninstallIcon'))
		installer_hooks:           first_non_empty(cfg_str(nsis_map, 'installer_hooks'),
			cfg_str(nsis_map, 'installerHooks'))
		template:                  cfg_str(nsis_map, 'template')
		compression:               cfg_str(nsis_map, 'compression')
		start_menu_folder:         first_non_empty(cfg_str(nsis_map, 'start_menu_folder'),
			cfg_str(nsis_map, 'startMenuFolder'))
		allow_downgrades:          win_allow_downgrades || cfg_bool(nsis_map, 'allow_downgrades')
			|| cfg_bool(nsis_map, 'allowDowngrades')
	}
	mut wix_map := map[string]json2.Any{}
	if wm_wix := win_map['wix'] {
		wix_map = wm_wix.as_map()
	}
	win_wix_cfg := bundler.WindowsWixConfig{
		install_mode:         first_non_empty(cfg_str(wix_map, 'install_mode'), cfg_str(wix_map,
			'installMode'))
		language:             cfg_str(wix_map, 'language')
		languages:            cfg_str_list(wix_map, 'languages')
		license_file:         first_non_empty(cfg_str(wix_map, 'license_file'), cfg_str(wix_map,
			'licenseFile'))
		banner_path:          first_non_empty(cfg_str(wix_map, 'banner_path'), cfg_str(wix_map,
			'bannerPath'))
		dialog_image_path:    first_non_empty(cfg_str(wix_map, 'dialog_image_path'),
			cfg_str(wix_map, 'dialogImagePath'))
		template:             cfg_str(wix_map, 'template')
		fragment_paths:       if cfg_str_list(wix_map, 'fragment_paths').len > 0 {
			cfg_str_list(wix_map, 'fragment_paths')
		} else {
			cfg_str_list(wix_map, 'fragmentPaths')
		}
		component_group_refs: if cfg_str_list(wix_map, 'component_group_refs').len > 0 {
			cfg_str_list(wix_map, 'component_group_refs')
		} else {
			cfg_str_list(wix_map, 'componentGroupRefs')
		}
		component_refs:       if cfg_str_list(wix_map, 'component_refs').len > 0 {
			cfg_str_list(wix_map, 'component_refs')
		} else {
			cfg_str_list(wix_map, 'componentRefs')
		}
		feature_group_refs:   if cfg_str_list(wix_map, 'feature_group_refs').len > 0 {
			cfg_str_list(wix_map, 'feature_group_refs')
		} else {
			cfg_str_list(wix_map, 'featureGroupRefs')
		}
		start_menu_folder:    first_non_empty(cfg_str(wix_map, 'start_menu_folder'),
			cfg_str(wix_map, 'startMenuFolder'))
		allow_downgrades:     win_allow_downgrades || cfg_bool(wix_map, 'allow_downgrades')
			|| cfg_bool(wix_map, 'allowDowngrades')
		upgrade_code:         first_non_empty(cfg_str(wix_map, 'upgrade_code'), cfg_str(wix_map,
			'upgradeCode'))
	}
	wv2_mode_cfg := parse_webview2_install_mode_config(win_map)
	file_assocs := parse_file_associations_config(b_map)

	bundle_cfg := VulpiBundleConfig{
		bundle_id:                 bundle_id
		icon:                      cfg_str(b_map, 'icon')
		icns:                      cfg_str(b_map, 'icns')
		ico:                       cfg_str(b_map, 'ico')
		architecture:              cfg_str(b_map, 'architecture')
		maintainer:                cfg_str(b_map, 'maintainer')
		category:                  cfg_str(b_map, 'category')
		mime_types:                cfg_str_list(b_map, 'mime_types')
		license:                   cfg_str(b_map, 'license')
		homepage:                  cfg_str(b_map, 'homepage')
		webview2_loader:           cfg_str(b_map, 'webview2_loader')
		webview2_bootstrapper:     cfg_str(b_map, 'webview2_bootstrapper')
		entitlements:              cfg_str(b_map, 'entitlements')
		codesign_identity:         cfg_str(b_map, 'codesign_identity')
		notarize_profile:          cfg_str(b_map, 'notarize_profile')
		wix_upgrade_code:          first_non_empty(cfg_str(b_map, 'wix_upgrade_code'),
			win_wix_cfg.upgrade_code)
		formats:                   cfg_str_list(b_map, 'formats')
		bundle_media_framework:    cfg_bool(b_map, 'bundle_media_framework')
		assets_car:                cfg_str(b_map, 'assets_car')
		external_bins:             cfg_str_list(b_map, 'external_bins')
		dmg_background:            dmg_bg
		resources:                 bundle_resources
		resource_dirs:             cfg_resource_entries(b_map, 'resource_dirs')
		info_plist_merge:          cfg_str(b_map, 'info_plist_merge')
		info_plist_extra:          cfg_str_map(b_map, 'info_plist_extra')
		minimum_system_version:    cfg_str(b_map, 'minimum_system_version')
		copyright:                 cfg_str(b_map, 'copyright')
		adhoc_sign:                cfg_bool(b_map, 'adhoc_sign')
		external_bin_entitlements: cfg_str_map(b_map, 'external_bin_entitlements')
		build_version:             cfg_str(b_map, 'build_version')
		display_name:              cfg_str(b_map, 'display_name')
		dmg_files:                 cfg_dmg_files(dmg_map, 'files')
		dmg_window_width:          dmg_w
		dmg_window_height:         dmg_h
		dmg_icon_size:             cfg_int(dmg_map, 'icon_size', cfg_int(b_map, 'dmg_icon_size', 96))
		dmg_app_x:                 cfg_int(dmg_map, 'app_x', cfg_int(b_map, 'dmg_app_x', 180))
		dmg_app_y:                 cfg_int(dmg_map, 'app_y', cfg_int(b_map, 'dmg_app_y', 200))
		dmg_applications_x:        cfg_int(dmg_map, 'applications_x', cfg_int(b_map,
			'dmg_applications_x', 460))
		dmg_applications_y:        cfg_int(dmg_map, 'applications_y', cfg_int(b_map,
			'dmg_applications_y', 200))
		icon_composer_path:        cfg_str(b_map, 'icon_composer_path')
		appimage_full_bundle:      ai_full
		appimagetool_path:         ai_tool
		appimage_runtime_file:     ai_rt
		appimagetool_sha256:       ai_tool_sha
		appimage_runtime_sha256:   ai_rt_sha
		emit_dpi_manifest:         cfg_bool_default(b_map, 'emit_dpi_manifest', true)
		deb:                       deb_cfg
		rpm:                       rpm_cfg
		windows_sign:              win_sign_cfg
		windows_nsis:              win_nsis_cfg
		windows_wix:               win_wix_cfg
		webview2_install_mode:     wv2_mode_cfg
		file_associations:         file_assocs
		universal_binary:          cfg_str(b_map, 'universal_binary')
		url_schemes:               cfg_str_list(b_map, 'url_schemes')
	}

	mut has_mobile_config := false
	mut m_map := map[string]json2.Any{}
	if m_any := root['mobile'] {
		has_mobile_config = true
		m_map = m_any.as_map()
	}
	mut m_ios_map := map[string]json2.Any{}
	if mi_any := m_map['ios'] {
		m_ios_map = mi_any.as_map()
	}
	mut m_and_map := map[string]json2.Any{}
	if ma_any := m_map['android'] {
		m_and_map = ma_any.as_map()
	}
	mut mobile_bundle_id := cfg_str(m_map, 'bundle_id')
	if mobile_bundle_id == '' {
		mobile_bundle_id = bundle_id
	}
	mut mobile_orientation := cfg_str(m_map, 'orientation')
	if mobile_orientation == '' {
		mobile_orientation = 'unspecified'
	}
	mut ios_deploy := cfg_str(m_ios_map, 'deployment_target')
	if ios_deploy == '' {
		ios_deploy = '15.0'
	}
	mut ios_bid := cfg_str(m_ios_map, 'bundle_id')
	if ios_bid == '' {
		ios_bid = mobile_bundle_id
	}
	mut and_min_sdk := cfg_int(m_and_map, 'min_sdk', 24)
	if and_min_sdk <= 0 {
		and_min_sdk = 24
	}
	mut and_target_sdk := cfg_int(m_and_map, 'target_sdk', 34)
	if and_target_sdk <= 0 {
		and_target_sdk = 34
	}
	mut and_app_id := cfg_str(m_and_map, 'application_id')
	if and_app_id == '' {
		and_app_id = mobile_bundle_id
	}
	mut m_sb_map := map[string]json2.Any{}
	if sb_any := m_map['status_bar'] {
		m_sb_map = sb_any.as_map()
	}
	mut sb_style := cfg_str(m_sb_map, 'style')
	if sb_style == '' {
		sb_style = 'auto'
	}
	mobile_cfg := VulpiMobileConfig{
		bundle_id:   mobile_bundle_id
		orientation: mobile_orientation
		status_bar:  VulpiMobileStatusBarConfig{
			style:      sb_style
			background: cfg_str(m_sb_map, 'background')
			overlay:    cfg_bool_default(m_sb_map, 'overlay', true)
			visible:    cfg_bool_default(m_sb_map, 'visible', true)
		}
		url_schemes: cfg_str_list(m_map, 'url_schemes')
		permissions: cfg_str_list(m_map, 'permissions')
		ios:         VulpiMobileIosConfig{
			team_id:              cfg_str(m_ios_map, 'team_id')
			deployment_target:    ios_deploy
			bundle_id:            ios_bid
			usage_descriptions:   cfg_str_map(m_ios_map, 'usage_descriptions')
			signing_identity:     cfg_str(m_ios_map, 'signing_identity')
			provisioning_profile: cfg_str(m_ios_map, 'provisioning_profile')
			export_method:        cfg_str(m_ios_map, 'export_method')
			upload_testflight:    cfg_bool(m_ios_map, 'upload_testflight')
			notarize:             cfg_bool(m_ios_map, 'notarize')
			swift_packages:       parse_ios_swift_packages(m_ios_map, 'swift_packages')
			cocoapods:            parse_ios_cocoapods(m_ios_map, 'cocoapods')
		}
		android:     VulpiMobileAndroidConfig{
			min_sdk:           and_min_sdk
			target_sdk:        and_target_sdk
			application_id:    and_app_id
			abis:              cfg_str_list(m_and_map, 'abis')
			permissions:       cfg_str_list(m_and_map, 'permissions')
			keystore_path:     cfg_str(m_and_map, 'keystore_path')
			keystore_env:      cfg_str(m_and_map, 'keystore_env')
			key_alias:         cfg_str(m_and_map, 'key_alias')
			play_app_signing:  cfg_bool(m_and_map, 'play_app_signing')
			reproducible_foss: cfg_bool(m_and_map, 'reproducible_foss')
			dependencies:      parse_android_maven_deps(m_and_map, 'dependencies')
			kotlin:            cfg_bool(m_and_map, 'kotlin')
			gradle_version:    cfg_str(m_and_map, 'gradle_version')
			agp_version:       cfg_str(m_and_map, 'agp_version')
		}
		plugins:     parse_mobile_native_plugins(m_map, 'plugins')
	}

	window_cfg := if w_any := root['window'] {
		parse_window_config(w_any.as_map(), 'main')
	} else {
		VulpiWindowConfig{}
	}
	mut windows_cfg := []VulpiWindowConfig{}
	if ws_any := root['windows'] {
		for item in ws_any.as_array() {
			windows_cfg << parse_window_config(item.as_map(), '')
		}
	}
	mut sec_map := map[string]json2.Any{}
	if sec_any := root['security'] {
		sec_map = sec_any.as_map()
	}
	sec_csp, sec_csp_disabled := parse_csp_setting(sec_map)
	mut sec_engine_policy := cfg_str(sec_map, 'engine_policy')
	if sec_engine_policy == '' {
		sec_engine_policy = 'warn'
	}
	mut sec_headers := cfg_str_map(sec_map, 'headers')
	if sec_headers.len == 0 {
		sec_headers = cfg_str_map(sec_map, 'response_headers')
	}
	security_cfg := VulpiSecurityConfig{
		csp:                    sec_csp
		csp_disabled:           sec_csp_disabled
		capabilities_file:      cfg_str(sec_map, 'capabilities_file')
		allow_devtools_release: cfg_bool(sec_map, 'allow_devtools_release')
		require_sandbox:        cfg_bool(sec_map, 'require_sandbox')
		min_engine_version:     cfg_str(sec_map, 'min_engine_version')
		engine_policy:          sec_engine_policy
		bridge_main_frame_only: cfg_bool_default(sec_map, 'bridge_main_frame_only', true)
		allowed_schemes:        cfg_str_list(sec_map, 'allowed_schemes')
		headers:                sec_headers
		freeze_prototype:       cfg_bool(sec_map, 'freeze_prototype')
			|| cfg_bool(sec_map, 'freezePrototype')
		csp_nonces:             cfg_bool(sec_map, 'csp_nonces') || cfg_bool(sec_map, 'cspNonces')
		auto_csp_hashes:        cfg_bool_default(sec_map, 'auto_csp_hashes', true)
	}
	mut wv_map := map[string]json2.Any{}
	if wv_any := root['webview'] {
		wv_map = wv_any.as_map()
	}
	root_csp, root_csp_disabled := parse_csp_setting(root)
	wv_csp_raw, wv_csp_disabled_raw := parse_csp_setting(wv_map)
	eff_wv_csp := if wv_csp_raw != '' {
		wv_csp_raw
	} else if sec_csp != '' {
		sec_csp
	} else {
		root_csp
	}
	eff_wv_csp_disabled := wv_csp_disabled_raw || sec_csp_disabled || root_csp_disabled
	mut wv_engine_policy := cfg_str(wv_map, 'engine_policy')
	if wv_engine_policy == '' {
		wv_engine_policy = sec_engine_policy
	}
	mut wv_min_ver := cfg_str(wv_map, 'min_engine_version')
	if wv_min_ver == '' {
		wv_min_ver = security_cfg.min_engine_version
	}
	mut wv_allowed_schemes := cfg_str_list(wv_map, 'allowed_schemes')
	for s in security_cfg.allowed_schemes {
		if s !in wv_allowed_schemes {
			wv_allowed_schemes << s
		}
	}
	devtools_shortcut := if 'devtoolsShortcut' in wv_map {
		cfg_bool_default(wv_map, 'devtoolsShortcut', true)
	} else {
		cfg_bool_default(wv_map, 'devtools_shortcut_enabled', true)
	}
	webview_cfg := VulpiWebviewConfig{
		devtools:                  cfg_bool(wv_map, 'devtools') || window_cfg.devtools
		user_agent:                cfg_str(wv_map, 'user_agent')
		zoom_hotkeys:              cfg_bool_default(wv_map, 'zoom_hotkeys', true)
		background_color:          cfg_str(wv_map, 'background_color')
		autoplay:                  cfg_bool(wv_map, 'autoplay')
		incognito:                 cfg_bool(wv_map, 'incognito')
		origins:                   cfg_str_list(wv_map, 'origins')
		dev_origins:               cfg_str_list(wv_map, 'dev_origins')
		devtools_shortcut_enabled: devtools_shortcut
		csp:                       eff_wv_csp
		csp_disabled:              eff_wv_csp_disabled
		disable_webrtc:            cfg_bool(wv_map, 'disable_webrtc')
		disable_link_preconnect:   cfg_bool(wv_map, 'disable_link_preconnect')
		data_dir:                  first_non_empty(cfg_str(wv_map, 'data_dir'), window_cfg.data_dir)
		cache_dir:                 first_non_empty(cfg_str(wv_map, 'cache_dir'), window_cfg.cache_dir)
		user_data_folder:          first_non_empty(cfg_str(wv_map, 'user_data_folder'), window_cfg.user_data_folder)
		allow_devtools_release:    cfg_bool(wv_map, 'allow_devtools_release')
			|| security_cfg.allow_devtools_release || window_cfg.allow_devtools_release
		require_sandbox:           cfg_bool(wv_map, 'require_sandbox') || security_cfg.require_sandbox
		min_engine_version:        wv_min_ver
		engine_policy:             wv_engine_policy
		strict_guards:             cfg_bool(wv_map, 'strict_guards')
		bridge_main_frame_only:    cfg_bool_default(wv_map, 'bridge_main_frame_only',
			security_cfg.bridge_main_frame_only)
		allowed_schemes:           wv_allowed_schemes
	}

	mut upd_map := map[string]json2.Any{}
	if u_any := root['updater'] {
		upd_map = u_any.as_map()
	}
	mut upd_channel := cfg_str(upd_map, 'channel')
	if upd_channel == '' {
		upd_channel = 'stable'
	}
	updater_cfg := VulpiUpdaterConfig{
		active:       cfg_bool(upd_map, 'active') || cfg_bool(upd_map, 'enabled')
		channel:      upd_channel
		endpoints:    cfg_str_list(upd_map, 'endpoints')
		pubkey:       first_non_empty(cfg_str(upd_map, 'pubkey'), cfg_str(upd_map, 'public_key'))
		trusted_keys: cfg_str_map(upd_map, 'trusted_keys')
		auto_check:   cfg_bool_default(upd_map, 'auto_check', true)
		dialog:       cfg_bool(upd_map, 'dialog')
	}

	return VulpiProjectConfig{
		has_config_file:                true
		entry:                          entry
		app_id:                         app_id
		name:                           name
		version:                        version
		description:                    description
		dist_dir:                       dist_dir
		dev_url:                        dev_url
		frontend_build:                 frontend_build
		frontend_build_cmds:            frontend_build_cmds
		capabilities:                   caps
		plugins:                        plugins
		bundle:                         bundle_cfg
		mobile:                         mobile_cfg
		has_mobile_config:              has_mobile_config
		before_dev_command:             before_dev_command
		before_dev_cmds:                before_dev_cmds
		dev_stop_timeout_ms:            dev_stop_timeout_ms
		watch_paths:                    watch_paths
		watch_ignore:                   watch_ignore
		v_flags_default:                v_flags_default
		v_flags_dev:                    v_flags_dev
		v_flags_release:                v_flags_release
		deprecated_top_level_resources: deprecated_top_level_resources
		window:                         window_cfg
		windows:                        windows_cfg
		webview:                        webview_cfg
		security:                       security_cfg
		updater:                        updater_cfg
		has_cli_config:                 'cli' in root
	}
}

fn first_non_empty(a string, b string) string {
	return if a != '' { a } else { b }
}

fn parse_webview2_install_mode_config(win_map map[string]json2.Any) bundler.WebView2InstallModeConfig {
	val := win_map['webview_install_mode'] or {
		win_map['webviewInstallMode'] or { return bundler.WebView2InstallModeConfig{} }
	}
	return match val {
		string {
			bundler.WebView2InstallModeConfig{
				mode:   val.trim_space()
				silent: true
			}
		}
		map[string]json2.Any {
			bundler.WebView2InstallModeConfig{
				mode:   first_non_empty(cfg_str(val, 'type'), cfg_str(val, 'mode'))
				path:   cfg_str(val, 'path')
				silent: cfg_bool_default(val, 'silent', true)
			}
		}
		else {
			bundler.WebView2InstallModeConfig{}
		}
	}
}

fn parse_file_associations_config(b_map map[string]json2.Any) []bundler.FileAssociation {
	val := b_map['file_associations'] or {
		b_map['fileAssociations'] or { return []bundler.FileAssociation{} }
	}
	mut out := []bundler.FileAssociation{}
	for item in val.as_array() {
		if item !is map[string]json2.Any {
			continue
		}
		fm := item.as_map()
		mut exts := cfg_str_list(fm, 'ext')
		if exts.len == 0 {
			if single := fm['ext'] {
				if single is string && single.trim_space() != '' {
					exts << single.trim_space()
				}
			}
		}
		if exts.len == 0 {
			exts = cfg_str_list(fm, 'extensions')
		}
		mut content_types := cfg_str_list(fm, 'content_types')
		if content_types.len == 0 {
			content_types = cfg_str_list(fm, 'contentTypes')
		}
		mut exp := bundler.ExportedTypeConfig{}
		exp_any := fm['exported_type'] or { fm['exportedType'] or { json2.Any(false) } }
		if exp_any is map[string]json2.Any {
			em := exp_any.as_map()
			mut conforms := cfg_str_list(em, 'conforms_to')
			if conforms.len == 0 {
				conforms = cfg_str_list(em, 'conformsTo')
			}
			exp = bundler.ExportedTypeConfig{
				identifier:  cfg_str(em, 'identifier')
				conforms_to: conforms
				description: cfg_str(em, 'description')
			}
		}
		out << bundler.FileAssociation{
			ext:           exts
			name:          cfg_str(fm, 'name')
			description:   cfg_str(fm, 'description')
			mime_type:     first_non_empty(cfg_str(fm, 'mime_type'), cfg_str(fm, 'mimeType'))
			content_types: content_types
			role:          cfg_str(fm, 'role')
			rank:          cfg_str(fm, 'rank')
			icon:          cfg_str(fm, 'icon')
			exported_type: exp
		}
	}
	return out
}

fn parse_csp_setting(m map[string]json2.Any) (string, bool) {
	v := m['csp'] or { return '', false }
	return match v {
		string { v, false }
		bool { '', !v }
		json2.Null { '', true }
		else { '', false }
	}
}

fn parse_window_config(m map[string]json2.Any, default_id string) VulpiWindowConfig {
	mut id := cfg_str(m, 'id')
	if id == '' {
		id = cfg_str(m, 'label')
	}
	if id == '' {
		id = default_id
	}
	return VulpiWindowConfig{
		id:                     id
		title:                  cfg_str(m, 'title')
		width:                  cfg_int(m, 'width', 0)
		height:                 cfg_int(m, 'height', 0)
		min_width:              cfg_int(m, 'min_width', 0)
		min_height:             cfg_int(m, 'min_height', 0)
		resizable:              cfg_bool_default(m, 'resizable', true)
		fullscreen:             cfg_bool(m, 'fullscreen')
		maximized:              cfg_bool(m, 'maximized')
		decorations:            cfg_bool_default(m, 'decorations', true)
		transparent:            cfg_bool(m, 'transparent')
		always_on_top:          cfg_bool(m, 'always_on_top')
		visible:                cfg_bool_default(m, 'visible', true)
		drag_drop_enabled:      cfg_bool_default(m, 'drag_drop_enabled', true)
		devtools:               cfg_bool(m, 'devtools')
		url:                    cfg_str(m, 'url')
		icon:                   cfg_str(m, 'icon')
		user_data_folder:       cfg_str(m, 'user_data_folder')
		data_dir:               cfg_str(m, 'data_dir')
		cache_dir:              cfg_str(m, 'cache_dir')
		allow_devtools_release: cfg_bool(m, 'allow_devtools_release')
	}
}

// validate_relative_entry ensures a configured `entry` path is a clean
// relative `.v` path without traversal segments.
fn validate_relative_entry(entry string) ! {
	t := entry.trim_space()
	if t == '' || t.starts_with('/') || t.starts_with('\\') || t.contains('\\')
		|| t.contains('\0') {
		return error('invalid entry path in vulpi.config.json: "${entry}"')
	}
	if t.len >= 2 && t[1] == `:` {
		return error('invalid entry path in vulpi.config.json: "${entry}"')
	}
	for seg in t.split('/') {
		if seg == '..' || seg == '' {
			return error('invalid entry path in vulpi.config.json: "${entry}"')
		}
	}
	if !t.ends_with('.v') {
		return error('entry path in vulpi.config.json must end with .v: "${entry}"')
	}
}

fn cfg_str(m map[string]json2.Any, key string) string {
	v := m[key] or { return '' }
	return match v {
		string { v }
		else { '' }
	}
}

fn cfg_int(m map[string]json2.Any, key string, fallback int) int {
	v := m[key] or { return fallback }
	return match v {
		int { v }
		i64 { int(v) }
		f64 { int(v) }
		else { fallback }
	}
}

fn cfg_bool(m map[string]json2.Any, key string) bool {
	v := m[key] or { return false }
	return match v {
		bool { v }
		else { false }
	}
}

fn cfg_str_list(m map[string]json2.Any, key string) []string {
	v := m[key] or { return []string{} }
	mut out := []string{}
	for item in v.as_array() {
		if item is string {
			out << item
		}
	}
	return out
}

fn cfg_str_map(m map[string]json2.Any, key string) map[string]string {
	v := m[key] or { return map[string]string{} }
	mut out := map[string]string{}
	match v {
		map[string]json2.Any {
			for k, val in v {
				match val {
					string { out[k] = val }
					bool { out[k] = if val { 'true' } else { 'false' } }
					int, i64, f64 { out[k] = val.str() }
					else {}
				}
			}
		}
		else {}
	}
	return out
}

fn cfg_resource_entries(m map[string]json2.Any, key string) []bundler.ResourceEntry {
	v := m[key] or { return []bundler.ResourceEntry{} }
	mut out := []bundler.ResourceEntry{}
	match v {
		[]json2.Any {
			for item in v {
				match item {
					string {
						if item.trim_space() != '' {
							out << bundler.ResourceEntry{
								src: item.trim_space()
							}
						}
					}
					map[string]json2.Any {
						src := cfg_str(item, 'src')
						if src.trim_space() != '' {
							out << bundler.ResourceEntry{
								src:        src
								dst:        cfg_str(item, 'dst')
								os:         cfg_str_list(item, 'os')
								arch:       cfg_str_list(item, 'arch')
								executable: cfg_bool(item, 'executable')
							}
						}
					}
					else {}
				}
			}
		}
		map[string]json2.Any {
			mut keys := v.keys()
			keys.sort()
			for src in keys {
				dst_any := v[src] or { continue }
				if dst_any is string {
					out << bundler.ResourceEntry{
						src: src
						dst: dst_any
					}
				}
			}
		}
		else {}
	}
	return out
}

fn cfg_bool_default(m map[string]json2.Any, key string, fallback bool) bool {
	v := m[key] or { return fallback }
	match v {
		bool { return v }
		string { return v.trim_space().to_lower() == 'true' }
		else { return fallback }
	}
}

fn cfg_cmd_list(m map[string]json2.Any, key string) []string {
	v := m[key] or { return []string{} }
	match v {
		string {
			t := v.trim_space()
			return if t != '' { [t] } else { []string{} }
		}
		[]json2.Any {
			mut out := []string{}
			for item in v {
				if item is string {
					t := item.trim_space()
					if t != '' {
						out << t
					}
				}
			}
			return out
		}
		else {
			return []string{}
		}
	}
}

// split_shell_flag_string splits a compiler flag string respecting single/double quotes.
pub fn split_shell_flag_string(raw string) []string {
	mut out := []string{}
	mut cur := ''
	mut in_single := false
	mut in_double := false
	mut has_token := false
	for ch in raw.bytes() {
		if ch == `'` && !in_double {
			in_single = !in_single
			has_token = true
			continue
		}
		if ch == `"` && !in_single {
			in_double = !in_double
			has_token = true
			continue
		}
		if !in_single && !in_double && (ch == ` ` || ch == `\t` || ch == `\n` || ch == `\r`) {
			if has_token {
				out << cur
				cur = ''
				has_token = false
			}
			continue
		}
		cur += ch.ascii_str()
		has_token = true
	}
	if has_token {
		out << cur
	}
	return out
}

fn parse_v_flags_node(v json2.Any) []string {
	match v {
		string {
			return split_shell_flag_string(v)
		}
		[]json2.Any {
			mut out := []string{}
			for item in v {
				if item is string {
					t := item.trim_space()
					if t != '' {
						out << t
					}
				}
			}
			return out
		}
		else {
			return []string{}
		}
	}
}

fn parse_v_flags_config(build_map map[string]json2.Any) ([]string, []string, []string) {
	v := build_map['vFlags'] or { build_map['v_flags'] or { return []string{}, []string{}, []string{} } }
	match v {
		string, []json2.Any {
			flags := parse_v_flags_node(v)
			return flags, []string{}, []string{}
		}
		map[string]json2.Any {
			mut def := []string{}
			mut dev := []string{}
			mut rel := []string{}
			if d := v['default'] {
				def = parse_v_flags_node(d)
			}
			if dv := v['dev'] {
				dev = parse_v_flags_node(dv)
			} else if dbg := v['debug'] {
				dev = parse_v_flags_node(dbg)
			}
			if rl := v['release'] {
				rel = parse_v_flags_node(rl)
			}
			return def, dev, rel
		}
		else {
			return []string{}, []string{}, []string{}
		}
	}
}

// v_flags_for_profile returns the configured `build.vFlags` for `profile` (`dev` or `release`).
pub fn (c VulpiProjectConfig) v_flags_for_profile(profile string) []string {
	mut out := c.v_flags_default.clone()
	norm := if profile in ['dev', 'debug'] { 'dev' } else { 'release' }
	extra := if norm == 'dev' { c.v_flags_dev } else { c.v_flags_release }
	for f in extra {
		out << f
	}
	return out
}

fn cfg_dmg_files(m map[string]json2.Any, key string) []bundler.DmgFileEntry {
	v := m[key] or { return []bundler.DmgFileEntry{} }
	mut out := []bundler.DmgFileEntry{}
	if v is []json2.Any {
		for item in v {
			match item {
				string {
					if item.trim_space() != '' {
						out << bundler.DmgFileEntry{
							src: item.trim_space()
						}
					}
				}
				map[string]json2.Any {
					src := cfg_str(item, 'src')
					if src.trim_space() != '' {
						dst := first_non_empty(cfg_str(item, 'dst'), cfg_str(item, 'dest'))
						out << bundler.DmgFileEntry{
							src: src.trim_space()
							dst: dst.trim_space()
							x:   cfg_int(item, 'x', 0)
							y:   cfg_int(item, 'y', 0)
						}
					}
				}
				else {}
			}
		}
	}
	return out
}
