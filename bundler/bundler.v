// Module vulpi.bundler provides bundle planning and Linux,
// Windows, and macOS bundle materialization for Vulpi. It
// validates a package description, renders a Linux desktop
// entry, a Debian control file, and a macOS Info.plist, returns
// the relative files a bundle contains, and can copy those files
// into an output directory. It never executes an installer;
// `build_deb_package` only invokes the external `dpkg-deb`
// builder on Linux when it is present.
module bundler

import encoding.xml
import os
import semver

// DmgFileEntry declares an additional file or folder staged into a macOS DMG image.
pub struct DmgFileEntry {
pub:
	// src is the relative source file or directory path inside the project.
	src string
	// dst is the optional relative destination path inside the DMG root.
	dst string
	// x is the optional Finder/DS_Store X coordinate inside the DMG window.
	x int
	// y is the optional Finder/DS_Store Y coordinate inside the DMG window.
	y int
}

// PackageConfig describes an application package to bundle.
pub struct PackageConfig {
pub:
	// name is the package identifier. It must start with a lowercase
	// letter and contain only lowercase letters, digits, hyphens,
	// and underscores, so it is safe as a desktop file basename.
	name string
	// version is the package version in semver-ish
	// `MAJOR.MINOR.PATCH` form, with an optional `-prerelease` or
	// `+build` suffix.
	version string
	// binary is the relative path to the built executable inside
	// the project. It must not be absolute and must not contain a
	// `..` traversal segment.
	binary string
	// icon is the optional relative path to the package icon. When
	// set, it must not be absolute, must not contain a `..`
	// traversal segment, and must end in `.png`, `.svg`, or `.xpm`.
	icon string
	// description is the optional one-line human description. It
	// must not contain a newline, because it is rendered as the
	// desktop entry `Comment`.
	description string
	// webview2_loader is the optional relative path to a
	// WebView2 loader DLL. When set, it must not be absolute and
	// must not contain a `..` traversal segment. It is only used
	// by the Windows bundle, where it is copied as
	// `WebView2Loader.dll` beside the executable.
	webview2_loader string
	// architecture is the optional Debian architecture for the
	// package, such as `amd64` or `arm64`. When empty, the Debian
	// control file defaults it to `amd64`. It must be a single
	// token with no whitespace.
	architecture string
	// maintainer is the optional Debian maintainer for the
	// package, such as `Jane Doe <jane@example.com>`. When set,
	// it is rendered in the Debian control file; it must be a
	// single line.
	maintainer string
	// bundle_id is the optional reverse-DNS identifier (for example
	// `com.example.myapp`). When empty, `info_plist` falls back to
	// `dev.vulpi.<name>`.
	bundle_id string
	// app_category is the optional freedesktop category (default `Utility`).
	app_category string
	// mime_types is the optional list of XDG MIME types for `.desktop`.
	mime_types []string
	// icns is the optional relative path to a macOS `.icns` icon.
	icns string
	// ico is the optional relative path to a Windows `.ico` icon.
	ico string
	// emit_dpi_manifest writes `<exe>.manifest` (`PerMonitorV2`) in the
	// Windows bundle when true.
	emit_dpi_manifest bool
	// webview2_bootstrapper is the optional relative path to the Windows
	// WebView2 evergreen bootstrapper installer (`MicrosoftEdgeWebview2Setup.exe`).
	webview2_bootstrapper string
	// entitlements is the optional relative path to a macOS entitlements plist.
	entitlements string
	// codesign_identity is the optional macOS `codesign` or Windows `signtool` identity.
	codesign_identity string
	// notarize_profile is the optional macOS `notarytool` keychain profile.
	notarize_profile string
	// universal_binary is the optional secondary architecture binary path for macOS `lipo`.
	universal_binary string
	// license is the optional SPDX license identifier (default `MIT`).
	license string
	// homepage is the optional project homepage URL.
	homepage string
	// resources_dir is the optional relative directory of frontend `dist/` assets.
	resources_dir string
	// deterministic_epoch sets a reproducible archive timestamp when `> 0`.
	deterministic_epoch i64
	// bundle_media_framework enables opt-in GStreamer + patchelf RPATH bundling
	// inside Linux AppImage artifacts.
	bundle_media_framework bool
	// assets_car is the optional relative path to a compiled macOS `Assets.car`.
	assets_car string
	// external_bins lists relative paths to auxiliary/sidecar binaries bundled
	// alongside the main binary (`Contents/MacOS/` / `usr/bin/`).
	external_bins []string
	// dmg_background is an optional relative image path for custom DMG layouts.
	dmg_background string
	// dmg_window_width sets custom Finder window width for macOS DMG creation.
	dmg_window_width int = 640
	// dmg_window_height sets custom Finder window height for macOS DMG creation.
	dmg_window_height int = 400
	// dmg_icon_size sets custom icon size for macOS DMG Finder layouts.
	dmg_icon_size int = 96
	// dmg_app_x sets the `.app` icon X coordinate inside custom DMG layouts.
	dmg_app_x int = 180
	// dmg_app_y sets the `.app` icon Y coordinate inside custom DMG layouts.
	dmg_app_y int = 200
	// dmg_applications_x sets the `/Applications` alias X coordinate in DMG layouts.
	dmg_applications_x int = 460
	// dmg_applications_y sets the `/Applications` alias Y coordinate in DMG layouts.
	dmg_applications_y int = 200
	// resources lists declarative production resource files and directories
	// staged into the platform-native resources directory.
	resources []ResourceEntry
	// resource_dirs lists declarative directory-tree / sidecar asset directories
	// staged recursively alongside `resources`.
	resource_dirs []ResourceEntry
	// info_plist_merge is an optional relative path to a custom macOS `.plist`
	// file whose `<dict>` entries are merged into the generated `Info.plist`.
	info_plist_merge string
	// info_plist_extra maps additional macOS `Info.plist` keys to values
	// merged into the generated `Info.plist`.
	info_plist_extra map[string]string
	// minimum_system_version sets `LSMinimumSystemVersion` in macOS `Info.plist`.
	minimum_system_version string
	// copyright sets `NSHumanReadableCopyright` in macOS `Info.plist`.
	copyright string
	// adhoc_sign enables ad-hoc macOS code signing (`codesign --force --sign - --options runtime`)
	// when `codesign_identity` is empty.
	adhoc_sign bool
	// external_bin_entitlements maps external_bins entries (or canonical binary names)
	// to dedicated macOS entitlements plist paths.
	external_bin_entitlements map[string]string
	// build_version sets macOS `CFBundleVersion` (defaults to `version`).
	build_version string
	// display_name sets macOS `CFBundleDisplayName` (defaults to capitalized `name`).
	display_name string
	// dmg_files lists extra files/folders staged into the macOS `.dmg` root.
	dmg_files []DmgFileEntry
	// icon_composer_path sets a relative `.icon` document compiled via `xcrun actool`.
	icon_composer_path string
	// appimage_full_bundle enables full self-contained AppImage mode (linuxdeploy GTK/GStreamer + WebKit helpers).
	appimage_full_bundle bool
	// appimagetool_path sets an explicit path to a pinned `appimagetool` binary.
	appimagetool_path string
	// appimage_runtime_file sets an explicit path to a pinned AppImage runtime file (`--runtime-file`).
	appimage_runtime_file string
	// appimagetool_sha256 verifies SHA-256 of `appimagetool_path` when set.
	appimagetool_sha256 string
	// appimage_runtime_sha256 verifies SHA-256 of `appimage_runtime_file` when set.
	appimage_runtime_sha256 string
	// mobile_min_sdk sets Android minSdkVersion (default 24).
	mobile_min_sdk int = 24
	// mobile_target_sdk sets Android targetSdkVersion (default 34).
	mobile_target_sdk int = 34
	// mobile_orientation sets screen orientation (`portrait`, `landscape`, or `unspecified`).
	mobile_orientation string = 'unspecified'
	// mobile_abis lists Android ABIs to compile into `lib/<abi>/libvulpi_app.so`.
	mobile_abis []string
	// mobile_permissions lists extra Android `<uses-permission>` entries.
	mobile_permissions []string
	// android_application_id overrides the Android package/applicationId.
	android_application_id string
	// ios_bundle_id overrides the iOS CFBundleIdentifier.
	ios_bundle_id string
	// ios_deployment_target sets iOS MinimumOSVersion (default `15.0`).
	ios_deployment_target string = '15.0'
	// ios_team_id sets the optional Apple Developer team identifier.
	ios_team_id string
	// dev_cleartext_traffic allows Android cleartext HTTP traffic for local dev HMR only.
	dev_cleartext_traffic bool
	// url_schemes lists application-owned custom URL schemes (for example
	// `myapp`) the package registers with the operating system: Linux
	// `x-scheme-handler/<scheme>` desktop entry associations (the Exec line
	// then accepts a URL via `%u`), macOS `CFBundleURLTypes`, and per-user
	// per-user Windows protocol registration in the installers. Each scheme must be
	// lower-case, 2 to 64 characters and must not be a reserved scheme.
	url_schemes []string
	// mobile_url_schemes lists mobile-specific custom deep-link URL schemes.
	mobile_url_schemes []string
	// mobile_status_bar_style sets initial mobile status-bar style (`auto`, `light`, `dark`).
	mobile_status_bar_style string = 'auto'
	// mobile_status_bar_background optionally sets the initial mobile status-bar hex color.
	mobile_status_bar_background string
	// mobile_status_bar_overlay enables edge-to-edge safe-area overlay on mobile.
	mobile_status_bar_overlay bool = true
	// mobile_status_bar_visible controls initial mobile status-bar visibility.
	mobile_status_bar_visible bool = true
	// mobile_usage_descriptions overrides iOS `NS*UsageDescription` strings.
	mobile_usage_descriptions map[string]string
	// android_keystore_path sets the path to the Android release keystore.
	android_keystore_path string
	// android_keystore_env sets the env var name holding the Android release keystore path.
	android_keystore_env string
	// android_key_alias sets the signing key alias inside the Android release keystore.
	android_key_alias string
	// android_play_app_signing enables Google Play App Signing upload-key mode.
	android_play_app_signing bool
	// android_reproducible_foss enables F-Droid reproducible FOSS builds (no proprietary SDK hooks, normalized ZIP timestamps).
	android_reproducible_foss bool
	// ios_signing_identity sets the Apple Distribution/Development signing identity for iOS builds.
	ios_signing_identity string
	// ios_provisioning_profile sets the relative path to an iOS `.mobileprovision` profile.
	ios_provisioning_profile string
	// ios_export_method sets the iOS IPA export method (`ad-hoc`, `development`, or `app-store`).
	ios_export_method string
	// ios_upload_testflight enables TestFlight / App Store Connect upload planning.
	ios_upload_testflight bool
	// ios_notarize enables Apple notarization helper planning.
	ios_notarize bool
	// deb holds Debian `.deb` package relationships, metadata, extra files, and maintainer scripts.
	deb DebConfig
	// rpm holds RPM `.rpm` package relationships, metadata, extra files, and scripts.
	rpm RpmConfig
	// windows_sign holds Windows Authenticode signing options (custom sign_command, digest, timestamp).
	windows_sign WindowsSignConfig
	// windows_nsis customizes generated Windows NSIS (`.nsi`) installers.
	windows_nsis WindowsNsisConfig
	// windows_wix customizes generated Windows WiX v3/v4 (`.wxs`) MSI installers.
	windows_wix WindowsWixConfig
	// webview2_install_mode selects Windows WebView2 runtime delivery (`skip`,
	// `downloadBootstrapper`, `embedBootstrapper`, `offlineInstaller`, `fixedRuntime`).
	webview2_install_mode WebView2InstallModeConfig
	// file_associations declares cross-platform document/file associations emitted
	// across Linux (`.desktop` + shared-mime-info), macOS (`CFBundleDocumentTypes`),
	// Windows (ProgID + `OpenWithProgids`), and Android (`AndroidManifest.xml`).
	file_associations []FileAssociation
	// android_maven_dependencies lists pinned Maven/Gradle dependencies for Android IDE builds.
	android_maven_dependencies []AndroidMavenDependency
	// android_kotlin_enabled enables the Kotlin Android Gradle plugin in generated Android IDE projects.
	android_kotlin_enabled bool
	// android_gradle_version pins the Gradle wrapper version in generated Android IDE projects.
	android_gradle_version string
	// android_agp_version pins the Android Gradle Plugin version in generated Android IDE projects.
	android_agp_version string
	// ios_swift_packages lists pinned SwiftPM dependencies for generated Xcode IDE projects.
	ios_swift_packages []IosSwiftPackageDependency
	// ios_cocoapods lists pinned CocoaPods dependencies for `Podfile` generation.
	ios_cocoapods []IosCocoaPodDependency
	// mobile_native_plugins lists plugin-declared native sources, deps, permissions, and manifest entries.
	mobile_native_plugins []MobileNativePluginSpec
}

// validate reports whether the package configuration is well formed.
// It denies a bad name, a version that is not semver-ish, an empty
// or unsafe binary path, an unsafe icon path, and a description
// that contains a newline.
pub fn (c PackageConfig) validate() ! {
	if !is_valid_name(c.name) {
		return error('package name "${c.name}" is invalid (want lowercase letter followed by lowercase letters, digits, hyphens, or underscores)')
	}
	if !is_semver(c.version) {
		return error('package version "${c.version}" is not semver-ish (want MAJOR.MINOR.PATCH)')
	}
	validate_relative_path('binary', c.binary)!
	if c.binary.contains(' ') {
		return error('package binary "${c.binary}" must not contain spaces')
	}
	if c.icon != '' {
		validate_relative_path('icon', c.icon)!
		lower := c.icon.to_lower()
		if !lower.ends_with('.png') && !lower.ends_with('.svg') && !lower.ends_with('.xpm') {
			return error('package icon "${c.icon}" must end in .png, .svg, or .xpm')
		}
	}
	if c.description.contains('\n') || c.description.contains('\r') {
		return error('package description must be a single line')
	}
	if c.webview2_loader != '' {
		validate_relative_path('webview2_loader', c.webview2_loader)!
	}
	if c.architecture != '' && !is_valid_architecture(c.architecture) {
		return error('package architecture "${c.architecture}" is invalid (want a single token of lowercase letters, digits, and hyphens)')
	}
	if c.maintainer.contains('\n') || c.maintainer.contains('\r') {
		return error('package maintainer must be a single line')
	}
	if c.bundle_id != '' && !is_valid_bundle_id(c.bundle_id) {
		return error('package bundle_id "${c.bundle_id}" is invalid (want reverse-DNS letters, digits, dots, hyphens)')
	}
	if c.app_category.contains('\n') || c.app_category.contains('\r') {
		return error('package app_category must be a single line')
	}
	for mt in c.mime_types {
		if mt.trim_space() == '' || !mt.contains('/') || mt.contains(';') || mt.contains('\n')
			|| mt.contains('\r') {
			return error('package mime_type "${mt}" is invalid')
		}
	}
	for scheme in c.url_schemes {
		validate_url_scheme(scheme)!
	}
	if c.icns != '' {
		validate_relative_path('icns', c.icns)!
		if !c.icns.to_lower().ends_with('.icns') {
			return error('package icns "${c.icns}" must end in .icns')
		}
	}
	if c.ico != '' {
		validate_relative_path('ico', c.ico)!
		if !c.ico.to_lower().ends_with('.ico') {
			return error('package ico "${c.ico}" must end in .ico')
		}
	}
	if c.webview2_bootstrapper != '' {
		validate_relative_path('webview2_bootstrapper', c.webview2_bootstrapper)!
	}
	if c.entitlements != '' {
		validate_relative_path('entitlements', c.entitlements)!
	}
	if c.universal_binary != '' {
		validate_relative_path('universal_binary', c.universal_binary)!
	}
	if c.resources_dir != '' {
		validate_relative_path('resources_dir', c.resources_dir)!
	}
	if c.assets_car != '' {
		validate_relative_path('assets_car', c.assets_car)!
	}
	if c.dmg_background != '' {
		validate_relative_path('dmg_background', c.dmg_background)!
	}
	for eb in c.external_bins {
		validate_relative_path('external_bins', eb)!
	}
	validate_resource_entries(c.resources)!
	validate_resource_entries(c.resource_dirs)!
	if c.info_plist_merge != '' {
		validate_relative_path('info_plist_merge', c.info_plist_merge)!
	}
	for eb_key, eb_ent in c.external_bin_entitlements {
		if eb_key.trim_space() == '' || eb_key.contains('\n') || eb_key.contains('\r') {
			return error('package external_bin_entitlements key "${eb_key}" is invalid')
		}
		validate_relative_path('external_bin_entitlements', eb_ent)!
	}
	if c.build_version.contains('\n') || c.build_version.contains('\r') {
		return error('package build_version must be a single line')
	}
	if c.display_name.contains('\n') || c.display_name.contains('\r') {
		return error('package display_name must be a single line')
	}
	for df in c.dmg_files {
		validate_relative_path('dmg_files.src', df.src)!
		if df.dst != '' {
			validate_relative_path('dmg_files.dst', df.dst)!
		}
	}
	if c.icon_composer_path != '' {
		validate_relative_path('icon_composer_path', c.icon_composer_path)!
		if !c.icon_composer_path.to_lower().ends_with('.icon') {
			return error('package icon_composer_path "${c.icon_composer_path}" must end in .icon')
		}
	}
	for label, tool_path in {
		'appimagetool_path':     c.appimagetool_path
		'appimage_runtime_file': c.appimage_runtime_file
	} {
		if tool_path != '' {
			if tool_path.contains('\n') || tool_path.contains('\r') || tool_path.contains('\0')
				|| tool_path.split('/').any(it == '..') || tool_path.split('\\').any(it == '..') {
				return error('package ${label} "${tool_path}" contains unsafe characters or traversal')
			}
		}
	}
	for label, digest in {
		'appimagetool_sha256':     c.appimagetool_sha256
		'appimage_runtime_sha256': c.appimage_runtime_sha256
	} {
		if digest != '' && !is_valid_sha256_hex(digest) {
			return error('package ${label} "${digest}" must be a 64-character hex SHA-256 digest')
		}
	}
	if c.ios_provisioning_profile != '' {
		validate_relative_path('ios_provisioning_profile', c.ios_provisioning_profile)!
		if !c.ios_provisioning_profile.to_lower().ends_with('.mobileprovision') {
			return error('package ios_provisioning_profile "${c.ios_provisioning_profile}" must end in .mobileprovision')
		}
	}
	if c.ios_export_method != '' {
		em := c.ios_export_method.trim_space().to_lower()
		if em !in ['ad-hoc', 'development', 'app-store'] {
			return error('package ios_export_method "${c.ios_export_method}" must be ad-hoc, development, or app-store')
		}
	}
	if c.android_keystore_env != '' {
		ke := c.android_keystore_env.trim_space()
		for i, ch in ke {
			is_alpha := (ch >= `A` && ch <= `Z`) || (ch >= `a` && ch <= `z`) || ch == `_`
			is_digit := ch >= `0` && ch <= `9`
			if (i == 0 && !is_alpha) || (i > 0 && !is_alpha && !is_digit) {
				return error('package android_keystore_env "${c.android_keystore_env}" must be a valid environment variable name')
			}
		}
	}
	for k, _ in c.info_plist_extra {
		if k.trim_space() == '' || k.contains('\n') || k.contains('\r') || k.contains('<')
			|| k.contains('>') {
			return error('package info_plist_extra key "${k}" is invalid')
		}
	}
	if c.minimum_system_version.contains('\n') || c.minimum_system_version.contains('\r') {
		return error('package minimum_system_version must be a single line')
	}
	if c.copyright.contains('\n') || c.copyright.contains('\r') {
		return error('package copyright must be a single line')
	}
	if c.license.contains('\n') || c.license.contains('\r') {
		return error('package license must be a single line')
	}
	if c.homepage.contains('\n') || c.homepage.contains('\r') {
		return error('package homepage must be a single line')
	}
	if c.mobile_min_sdk != 0 && c.mobile_min_sdk < 21 {
		return error('package mobile_min_sdk (${c.mobile_min_sdk}) must be >= 21')
	}
	eff_min_sdk := if c.mobile_min_sdk > 0 { c.mobile_min_sdk } else { 24 }
	if c.mobile_target_sdk != 0 && c.mobile_target_sdk < eff_min_sdk {
		return error('package mobile_target_sdk (${c.mobile_target_sdk}) must be >= mobile_min_sdk (${eff_min_sdk})')
	}
	if c.mobile_orientation != ''
		&& c.mobile_orientation !in ['portrait', 'landscape', 'unspecified'] {
		return error('package mobile_orientation "${c.mobile_orientation}" is invalid (want portrait, landscape, or unspecified)')
	}
	for abi in c.mobile_abis {
		if abi !in ['arm64-v8a', 'armeabi-v7a', 'x86_64', 'x86'] {
			return error('package mobile_abi "${abi}" is unsupported (want arm64-v8a, armeabi-v7a, x86_64, or x86)')
		}
	}
	for perm in c.mobile_permissions {
		if perm.trim_space() == '' || perm.contains('\n') || perm.contains('\r') || perm.contains('<')
			|| perm.contains('>') || perm.contains('"') {
			return error('package mobile_permission "${perm}" is invalid')
		}
	}
	if c.android_application_id != '' && !is_valid_bundle_id(c.android_application_id) {
		return error('package android_application_id "${c.android_application_id}" is invalid')
	}
	if c.ios_bundle_id != '' && !is_valid_bundle_id(c.ios_bundle_id) {
		return error('package ios_bundle_id "${c.ios_bundle_id}" is invalid')
	}
	if c.ios_deployment_target != '' {
		for ch in c.ios_deployment_target {
			if (ch < `0` || ch > `9`) && ch != `.` {
				return error('package ios_deployment_target "${c.ios_deployment_target}" is invalid')
			}
		}
	}
	if c.ios_team_id.contains('\n') || c.ios_team_id.contains('\r') || c.ios_team_id.contains('<')
		|| c.ios_team_id.contains('>') {
		return error('package ios_team_id is invalid')
	}
	for scheme in c.mobile_url_schemes {
		validate_url_scheme(scheme)!
	}
	if c.mobile_status_bar_style.trim_space() != ''
		&& c.mobile_status_bar_style.trim_space().to_lower() !in ['auto', 'light', 'dark'] {
		return error('package mobile_status_bar_style "${c.mobile_status_bar_style}" is invalid (want auto, light, or dark)')
	}
	if c.mobile_status_bar_background.trim_space() != '' {
		bg := c.mobile_status_bar_background.trim_space()
		if !bg.starts_with('#') || bg.len !in [4, 7, 9] {
			return error('package mobile_status_bar_background "${bg}" must be #RGB, #RRGGBB, or #AARRGGBB')
		}
	}
	c.validate_linux_and_windows_pkg_configs()!
	c.validate_windows_installer_configs()!
	validate_file_associations(c.file_associations)!
}

// desktop_entry returns the text of a valid Linux `.desktop` file
// for the package. The configuration is validated first, so an
// invalid configuration never produces an entry.
pub fn (c PackageConfig) desktop_entry() !string {
	c.validate()!
	cat := if c.app_category.trim_space() != '' {
		c.app_category.trim_space().trim_right(';')
	} else {
		'Utility'
	}
	mut lines := []string{}
	lines << '[Desktop Entry]'
	lines << 'Type=Application'
	lines << 'Version=1.0'
	lines << 'Name=${c.name}'
	if c.description.trim_space() != '' {
		lines << 'Comment=${c.description}'
	}
	if c.file_associations.len > 0 {
		lines << 'Exec=${base_name(c.binary)} %U'
	} else if c.url_schemes.len > 0 {
		lines << 'Exec=${base_name(c.binary)} %u'
	} else {
		lines << 'Exec=${base_name(c.binary)}'
	}
	if c.icon != '' {
		lines << 'Icon=${icon_name(c.icon)}'
	}
	lines << 'Terminal=false'
	lines << 'Categories=${cat};'
	mut mimes := c.mime_types.clone()
	for mt in c.file_association_mime_types() {
		if mt !in mimes {
			mimes << mt
		}
	}
	for scheme in c.url_schemes {
		handler := 'x-scheme-handler/${scheme}'
		if handler !in mimes {
			mimes << handler
		}
	}
	if mimes.len > 0 {
		lines << 'MimeType=${mimes.join(';')};'
	}
	return lines.join('\n') + '\n'
}

// reserved_url_schemes are never registered as application schemes.
const reserved_url_schemes = ['http', 'https', 'file', 'data', 'javascript', 'about', 'vulpi',
	'mailto', 'ftp', 'ws', 'wss', 'blob']

// validate_url_scheme checks one custom URL scheme for packaging. The
// rules match `webview.DeepLinkRoute`, so a declared route can always be
// registered.
fn validate_url_scheme(scheme string) ! {
	if scheme.len < 2 || scheme.len > 64 || scheme[0] < `a` || scheme[0] > `z` {
		return error('package url_scheme "${scheme}" is invalid (want 2-64 lower-case characters starting with a letter)')
	}
	for ch in scheme {
		if !((ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `+` || ch == `-`
			|| ch == `.`) {
			return error('package url_scheme "${scheme}" is invalid (want lower-case letters, digits, "+", "-", ".")')
		}
	}
	if scheme in reserved_url_schemes {
		return error('package url_scheme "${scheme}" is reserved')
	}
}

// macos_url_types_plist renders the `CFBundleURLTypes` value (an `<array>`)
// for the configured URL schemes, or an empty string when none are set.
fn (c PackageConfig) macos_url_types_plist() string {
	if c.url_schemes.len == 0 {
		return ''
	}
	mut lines := []string{}
	lines << '<array>'
	lines << '\t\t<dict>'
	lines << '\t\t\t<key>CFBundleURLName</key>'
	lines << '\t\t\t<string>${xml_escape(c.effective_bundle_id())}</string>'
	lines << '\t\t\t<key>CFBundleURLSchemes</key>'
	lines << '\t\t\t<array>'
	for scheme in c.url_schemes {
		lines << '\t\t\t\t<string>${xml_escape(scheme)}</string>'
	}
	lines << '\t\t\t</array>'
	lines << '\t\t</dict>'
	lines << '\t</array>'
	return lines.join('\n')
}

// effective_mobile_url_schemes returns deduplicated URL schemes configured on mobile or root package config.
pub fn (c PackageConfig) effective_mobile_url_schemes() []string {
	mut seen := map[string]bool{}
	mut out := []string{}
	for raw in c.url_schemes {
		s := raw.trim_space().to_lower()
		if s != '' && s !in seen {
			seen[s] = true
			out << s
		}
	}
	for raw in c.mobile_url_schemes {
		s := raw.trim_space().to_lower()
		if s != '' && s !in seen {
			seen[s] = true
			out << s
		}
	}
	return out
}

// ios_url_types_plist renders the `CFBundleURLTypes` `<array>` for iOS using
// `effective_mobile_url_schemes` and `effective_ios_bundle_id`.
fn (c PackageConfig) ios_url_types_plist(bundle_id string) string {
	schemes := c.effective_mobile_url_schemes()
	if schemes.len == 0 {
		return ''
	}
	mut lines := []string{}
	lines << '<array>'
	lines << '\t\t<dict>'
	lines << '\t\t\t<key>CFBundleTypeRole</key>'
	lines << '\t\t\t<string>Editor</string>'
	lines << '\t\t\t<key>CFBundleURLName</key>'
	lines << '\t\t\t<string>${xml_escape(bundle_id)}</string>'
	lines << '\t\t\t<key>CFBundleURLSchemes</key>'
	lines << '\t\t\t<array>'
	for scheme in schemes {
		lines << '\t\t\t\t<string>${xml_escape(scheme)}</string>'
	}
	lines << '\t\t\t</array>'
	lines << '\t\t</dict>'
	lines << '\t</array>'
	return lines.join('\n')
}

// bundle_plan returns the relative destination files a bundle for
// the package would contain, in install order. It always contains
// the binary under `bin/` and the desktop entry under
// `share/applications/`, and it contains the icon under
// `share/icons/` only when an icon is configured. The
// configuration is validated first. No files are created.
pub fn (c PackageConfig) bundle_plan() ![]string {
	c.validate()!
	mut plan := []string{}
	plan << 'bin/${base_name(c.binary)}'
	for eb in c.external_bins {
		plan << 'bin/${canonical_external_bin_name(eb, 'linux')}'
	}
	plan << 'share/applications/${c.name}.desktop'
	if c.has_xdg_mime_package() {
		plan << 'share/mime/packages/${c.name}.xml'
	}
	if c.icon != '' {
		plan << 'share/icons/hicolor/256x256/apps/${base_name(c.icon)}'
	}
	return plan
}

// materialize_bundle writes the bundle into `out_dir`, copying
// the binary and optional icon from `source_dir` and writing the
// desktop entry. It returns the written relative paths in bundle
// plan order. The binary and icon sources must exist before any
// file is written, so a missing source never leaves a partial
// bundle that looks complete. The copied binary is made
// executable. Destination paths come only from the validated
// configuration, so they cannot escape `out_dir`.
pub fn (c PackageConfig) materialize_bundle(source_dir string, out_dir string) ![]string {
	plan := c.bundle_plan()!
	bin_src := resolve_bundle_source(source_dir, 'binary', c.binary)!
	mut icon_src := ''
	if c.icon != '' {
		icon_src = resolve_bundle_source(source_dir, 'icon', c.icon)!
	}
	resolved_bins := resolve_external_bins_for_target(source_dir, c.external_bins, base_name(c.binary),
		'linux', c.architecture)!
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'linux', c.architecture)!
	}
	entry := c.desktop_entry()!
	mut mime_xml := ''
	if c.has_xdg_mime_package() {
		mime_xml = c.xdg_mime_package_xml()!
	}
	mut written := []string{}
	for rel in plan {
		dest := os.join_path(out_dir, rel)
		os.mkdir_all(os.dir(dest))!
		if rel == 'bin/${base_name(c.binary)}' {
			os.cp(bin_src, dest)!
			os.chmod(dest, 0o755)!
		} else if rel.starts_with('bin/') {
			eb_name := base_name(rel)
			for rb in resolved_bins {
				if rb.canonical_name == eb_name {
					os.cp(rb.src_abs, dest)!
					$if !windows {
						os.chmod(dest, 0o755)!
					}
					break
				}
			}
		} else if rel.ends_with('.desktop') {
			os.write_file(dest, entry)!
		} else if rel == 'share/mime/packages/${c.name}.xml' {
			os.write_file(dest, mime_xml)!
		} else {
			os.cp(icon_src, dest)!
		}
		written << rel
	}
	if res_entries.len > 0 {
		written << stage_resources(source_dir, res_entries, os.join_path(out_dir, 'resources'),
			'resources', 'linux', c.architecture)!
	}
	return written
}

// deb_package_name returns the Debian Policy-compliant package name
// (`_` replaced with `-` because Debian `Package:` forbids underscores).
pub fn (c PackageConfig) deb_package_name() string {
	return c.name.replace('_', '-')
}

// deb_control returns the text of a Debian `DEBIAN/control`
// file for the package, including default WebKitGTK/GTK runtime
// dependencies (`libwebkit2gtk-4.1-0`, `libgtk-3-0`), `Section`,
// `Priority`, optional `Maintainer`/`Homepage`, and any configured
// `deb` relationships. The configuration is validated first, so an
// invalid configuration never produces a control file.
pub fn (c PackageConfig) deb_control() !string {
	return c.deb_control_with_metadata(0, []string{})
}

// deb_control_with_metadata renders `DEBIAN/control` including optional
// computed `Installed-Size` (in KiB) and auto-detected shared-library
// dependencies merged with defaults and `c.deb` relationships.
pub fn (c PackageConfig) deb_control_with_metadata(installed_size_kb i64, detected_depends []string) !string {
	c.validate()!
	arch := if c.architecture != '' { c.architecture } else { 'amd64' }
	section := if c.deb.section.trim_space() != '' {
		c.deb.section.trim_space()
	} else {
		'utils'
	}
	priority := if c.deb.priority.trim_space() != '' {
		c.deb.priority.trim_space()
	} else {
		'optional'
	}
	mut deps := []string{}
	if !c.deb.disable_default_depends {
		for d in default_deb_depends {
			if d !in deps {
				deps << d
			}
		}
	}
	for d in detected_depends {
		t := d.trim_space()
		if t != '' && t !in deps {
			deps << t
		}
	}
	for d in c.deb.depends {
		t := d.trim_space()
		if t != '' && t !in deps {
			deps << t
		}
	}
	mut lines := []string{}
	lines << 'Package: ${c.deb_package_name()}'
	lines << 'Version: ${c.version}'
	lines << 'Section: ${section}'
	lines << 'Priority: ${priority}'
	lines << 'Architecture: ${arch}'
	if c.maintainer != '' {
		lines << 'Maintainer: ${c.maintainer}'
	}
	if c.homepage.trim_space() != '' {
		lines << 'Homepage: ${c.homepage.trim_space()}'
	}
	if installed_size_kb > 0 {
		lines << 'Installed-Size: ${installed_size_kb}'
	}
	if deps.len > 0 {
		lines << 'Depends: ${deps.join(', ')}'
	}
	if c.deb.recommends.len > 0 {
		lines << 'Recommends: ${c.deb.recommends.join(', ')}'
	}
	if c.deb.provides.len > 0 {
		lines << 'Provides: ${c.deb.provides.join(', ')}'
	}
	if c.deb.conflicts.len > 0 {
		lines << 'Conflicts: ${c.deb.conflicts.join(', ')}'
	}
	if c.deb.replaces.len > 0 {
		lines << 'Replaces: ${c.deb.replaces.join(', ')}'
	}
	desc := if c.description.trim_space() != '' {
		c.description
	} else {
		'${c.name} application'
	}
	lines << 'Description: ${desc}'
	return lines.join('\n') + '\n'
}

// deb_stage_plan returns the relative destination files a
// Debian staging tree for the package would contain, in install
// order. It always contains the binary as `usr/bin/<name>`,
// the desktop entry as `usr/share/applications/<name>.desktop`,
// and the control file as `DEBIAN/control`, and it contains
// the icon as `usr/share/icons/hicolor/256x256/apps/<iconbase>`
// only when an icon is configured, where `<name>` is the
// package name and `<iconbase>` is the icon basename. The
// configuration is validated first. No files are created.
pub fn (c PackageConfig) deb_stage_plan() ![]string {
	c.validate()!
	mut plan := []string{}
	plan << 'usr/bin/${c.name}'
	for eb in c.external_bins {
		plan << 'usr/bin/${canonical_external_bin_name(eb, 'linux')}'
	}
	plan << 'usr/share/applications/${c.name}.desktop'
	if c.has_xdg_mime_package() {
		plan << 'usr/share/mime/packages/${c.name}.xml'
	}
	if c.icon != '' {
		plan << 'usr/share/icons/hicolor/256x256/apps/${base_name(c.icon)}'
	}
	plan << 'DEBIAN/control'
	return plan
}

// materialize_deb_staging writes a Debian staging tree into
// `out_dir`, copying the binary and, when configured, the icon
// from `source_dir` and writing the desktop entry and the
// `DEBIAN/control` file. It returns the written relative paths
// in Debian stage plan order. The binary and icon sources must
// exist before any file is written, and the desktop entry and
// control file are rendered before any write, so a missing
// source never leaves a partial staging tree that looks
// complete. The copied binary is made executable. Destination
// paths come only from the validated configuration, so they
// cannot escape `out_dir`.
//
// This stages a `.deb` layout only: it does NOT invoke
// `dpkg-deb` and does NOT produce or claim a built `.deb`
// file. Building a `.deb` from this staging tree is a separate
// step that this function never performs.
pub fn (c PackageConfig) materialize_deb_staging(source_dir string, out_dir string) ![]string {
	plan := c.deb_stage_plan()!
	bin_src := resolve_bundle_source(source_dir, 'binary', c.binary)!
	mut icon_src := ''
	if c.icon != '' {
		icon_src = resolve_bundle_source(source_dir, 'icon', c.icon)!
	}
	resolved_bins := resolve_external_bins_for_target(source_dir, c.external_bins, c.name, 'linux',
		c.architecture)!
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'linux', c.architecture)!
	}
	entry := c.desktop_entry()!
	control := c.deb_control()!
	mut mime_xml := ''
	if c.has_xdg_mime_package() {
		mime_xml = c.xdg_mime_package_xml()!
	}
	mut written := []string{}
	for rel in plan {
		dest := os.join_path(out_dir, rel)
		os.mkdir_all(os.dir(dest))!
		if rel == 'DEBIAN/control' {
			os.write_file(dest, control)!
		} else if rel.ends_with('.desktop') {
			os.write_file(dest, entry)!
		} else if rel == 'usr/share/mime/packages/${c.name}.xml' {
			os.write_file(dest, mime_xml)!
		} else if rel == 'usr/bin/${c.name}' {
			os.cp(bin_src, dest)!
			os.chmod(dest, 0o755)!
		} else if rel.starts_with('usr/bin/') {
			eb_name := base_name(rel)
			for rb in resolved_bins {
				if rb.canonical_name == eb_name {
					os.cp(rb.src_abs, dest)!
					$if !windows {
						os.chmod(dest, 0o755)!
					}
					break
				}
			}
		} else {
			os.cp(icon_src, dest)!
		}
		written << rel
	}
	if res_entries.len > 0 {
		written << stage_resources(source_dir, res_entries, os.join_path(out_dir, 'usr', 'lib',
			c.name, 'resources'), 'usr/lib/${c.name}/resources', 'linux', c.architecture)!
	}
	return written
}

// DebBuildError is returned when a real `.deb` cannot be built:
// on a non-Linux platform, when `dpkg-deb` is absent, or when
// `dpkg-deb --build` fails. It never accompanies a fake `.deb`.
pub struct DebBuildError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the DebBuildError message (IError).
pub fn (e DebBuildError) msg() string {
	return e.message
}

// code returns 1 for DebBuildError (IError).
pub fn (e DebBuildError) code() int {
	return 1
}

// deb_package_file_name returns the conventional `.deb` file
// name `<name>_<version>_<arch>.deb` for the package, where
// `<arch>` is the configured architecture or `amd64`. The
// configuration is validated first.
pub fn (c PackageConfig) deb_package_file_name() !string {
	c.validate()!
	arch := if c.architecture != '' { c.architecture } else { 'amd64' }
	return '${c.deb_package_name()}_${c.version}_${arch}.deb'
}

// build_deb_package validates the configuration, materializes
// the Debian staging tree into `staging_root` from `source_dir`,
// and builds a real `.deb` beside `staging_root` named by
// `deb_package_file_name`. It returns the `.deb` path.
//
// The build is gated: on non-Linux, or when `dpkg-deb` is not
// found on `PATH`, it returns a `DebBuildError` and produces no
// `.deb`. On Linux with `dpkg-deb` present it invokes
// `dpkg-deb --build` via `os.exec` with an argument array, so
// no user data is interpolated into a shell string. A failed
// build removes any partial `.deb` and returns a
// `DebBuildError`; a successful return means `dpkg-deb`
// reported success and the file exists and is non-empty.
pub fn (c PackageConfig) build_deb_package(source_dir string, staging_root string) !string {
	c.validate()!
	$if !linux {
		return DebBuildError{
			message: 'building a .deb requires Linux with dpkg-deb; this platform is not Linux'
		}
	}
	dpkg_deb := os.find_abs_path_of_executable('dpkg-deb') or {
		return DebBuildError{
			message: 'dpkg-deb not found on PATH; cannot build a .deb (install dpkg-deb or use materialize_deb_staging for staging only)'
		}
	}
	c.materialize_deb_staging(source_dir, staging_root)!
	c.write_deb_extras(source_dir, staging_root)!
	detected_deps := detect_deb_shlibdeps(staging_root, os.join_path(staging_root, 'usr', 'bin',
		c.name))
	installed_kb := compute_dir_size_kb(staging_root)
	final_control := c.deb_control_with_metadata(installed_kb, detected_deps)!
	control_path := os.join_path(staging_root, 'DEBIAN', 'control')
	os.write_file(control_path, final_control)!
	$if !windows {
		os.chmod(control_path, 0o644) or {}
	}
	file_name := c.deb_package_file_name()!
	parent := os.dir(staging_root.trim_right('/'))
	os.mkdir_all(parent)!
	deb_path := os.join_path(parent, file_name)
	if os.exists(deb_path) {
		os.rm(deb_path)!
	}
	mut result := os.exec([dpkg_deb, '--build', '--root-owner-group', staging_root, deb_path])
	if result.exit_code != 0 && result.output.contains('root-owner-group') {
		result = os.exec([dpkg_deb, '--build', staging_root, deb_path])
	}
	if result.exit_code != 0 {
		if os.exists(deb_path) {
			os.rm(deb_path) or {}
		}
		return DebBuildError{
			message: 'dpkg-deb --build failed (exit ${result.exit_code}): ${result.output.trim_space()}'
		}
	}
	if !os.is_file(deb_path) || os.file_size(deb_path) == 0 {
		return DebBuildError{
			message: 'dpkg-deb --build reported success but produced no .deb at ${deb_path}'
		}
	}
	return deb_path
}

// windows_bundle_plan returns the relative destination files a
// Windows bundle for the package would contain, in install
// order. It always contains the executable as `<base>.exe` at
// the bundle root, where `<base>` is the binary basename without
// any `.exe` suffix, and it contains `WebView2Loader.dll` at
// the bundle root only when a WebView2 loader is configured.
// The configuration is validated first. No files are created.
pub fn (c PackageConfig) windows_bundle_plan() ![]string {
	c.validate()!
	mut plan := []string{}
	exe_name := windows_exe_name(c.binary)
	plan << exe_name
	for eb in c.external_bins {
		plan << canonical_external_bin_name(eb, 'windows')
	}
	if c.webview2_loader != '' {
		plan << 'WebView2Loader.dll'
	}
	wv_mode := c.effective_webview2_mode()
	wv_payload := c.effective_webview2_payload_path()
	if wv_mode in ['embedBootstrapper', 'offlineInstaller'] && wv_payload != '' {
		plan << base_name(wv_payload)
	}
	if c.ico != '' {
		plan << base_name(c.ico)
	}
	if c.emit_dpi_manifest {
		plan << '${exe_name}.manifest'
	}
	return plan
}

// materialize_windows_bundle writes the Windows bundle into
// `out_dir`, copying the executable and, when configured, the
// WebView2 loader from `source_dir`. It returns the written
// relative paths in Windows bundle plan order. The executable
// and loader sources must exist before any file is written, so
// a missing source never leaves a partial bundle that looks
// complete. Destination paths come only from the validated
// configuration, so they cannot escape `out_dir`.
pub fn (c PackageConfig) materialize_windows_bundle(source_dir string, out_dir string) ![]string {
	plan := c.windows_bundle_plan()!
	exe_name := windows_exe_name(c.binary)
	exe_src := resolve_bundle_source(source_dir, 'binary', c.binary)!
	mut loader_src := ''
	if c.webview2_loader != '' {
		loader_src = resolve_bundle_source(source_dir, 'webview2_loader', c.webview2_loader)!
	}
	wv_mode := c.effective_webview2_mode()
	wv_payload := c.effective_webview2_payload_path()
	mut bootstrapper_src := ''
	mut bootstrapper_base := ''
	if wv_mode in ['embedBootstrapper', 'offlineInstaller'] && wv_payload != '' {
		bootstrapper_src = resolve_bundle_source(source_dir, 'webview2_installer', wv_payload)!
		bootstrapper_base = base_name(wv_payload)
	}
	mut ico_src := ''
	if c.ico != '' {
		ico_src = resolve_bundle_source(source_dir, 'ico', c.ico)!
	}
	resolved_bins := resolve_external_bins_for_target(source_dir, c.external_bins, exe_name, 'windows',
		c.architecture)!
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'windows', c.architecture)!
	}
	mut dpi_xml := ''
	if c.emit_dpi_manifest {
		dpi_xml = c.windows_dpi_manifest()!
	}
	mut written := []string{}
	for rel in plan {
		dest := os.join_path(out_dir, rel)
		os.mkdir_all(os.dir(dest))!
		if rel == 'WebView2Loader.dll' {
			os.cp(loader_src, dest)!
		} else if bootstrapper_base != '' && rel == bootstrapper_base {
			os.cp(bootstrapper_src, dest)!
		} else if rel.ends_with('.ico') {
			os.cp(ico_src, dest)!
		} else if rel.ends_with('.manifest') {
			os.write_file(dest, dpi_xml)!
		} else if rel == exe_name {
			os.cp(exe_src, dest)!
			$if !windows {
				os.chmod(dest, 0o755)!
			}
		} else {
			for rb in resolved_bins {
				if rb.canonical_name == rel {
					os.cp(rb.src_abs, dest)!
					$if !windows {
						os.chmod(dest, 0o755)!
					}
					break
				}
			}
		}
		written << rel
	}
	if wv_mode == 'fixedRuntime' && wv_payload != '' {
		written << stage_fixed_webview2_runtime(source_dir, wv_payload, out_dir)!
	}
	if c.resources_dir != '' {
		written << copy_resources_tree(source_dir, c.resources_dir, os.join_path(out_dir,
			'resources', 'dist'), 'resources/dist')!
	}
	if res_entries.len > 0 {
		written << stage_resources(source_dir, res_entries, os.join_path(out_dir, 'resources'),
			'resources', 'windows', c.architecture)!
	}
	return written
}

// macos_bundle_plan returns the relative destination files a
// macOS `.app` bundle for the package would contain, in install
// order. It always contains the executable as
// `<Name>.app/Contents/MacOS/<name>` and the property list as
// `<Name>.app/Contents/Info.plist`, where `<Name>` is the
// package name with its first letter uppercased and `<name>` is
// the package name as-is, and it contains the icon as
// `<Name>.app/Contents/Resources/<iconbase>` only when an icon
// is configured. The configuration is validated first. No files
// are created.
pub fn (c PackageConfig) macos_bundle_plan() ![]string {
	c.validate()!
	app := '${macos_display_name(c.name)}.app'
	mut plan := []string{}
	plan << '${app}/Contents/MacOS/${c.name}'
	plan << '${app}/Contents/Info.plist'
	if c.icns != '' {
		plan << '${app}/Contents/Resources/${base_name(c.icns)}'
	} else if c.icon != '' {
		plan << '${app}/Contents/Resources/${base_name(c.icon)}'
	}
	if c.assets_car != '' {
		plan << '${app}/Contents/Resources/${base_name(c.assets_car)}'
	}
	for eb in c.external_bins {
		plan << '${app}/Contents/MacOS/${macos_external_bin_name(eb)}'
	}
	return plan
}

// effective_bundle_id returns `bundle_id` when configured, or falls back
// to `dev.vulpi.<name>`.
pub fn (c PackageConfig) effective_bundle_id() string {
	if c.bundle_id.trim_space() != '' {
		return c.bundle_id.trim_space()
	}
	return 'dev.vulpi.' + c.name
}

// info_plist returns the text of a valid macOS `Info.plist` for
// the package. All rendered values are XML-escaped. The
// `CFBundleIconFile` entry is present only when an icon is
// configured. The configuration is validated first, so an
// invalid configuration never produces a plist.
pub fn (c PackageConfig) info_plist() !string {
	c.validate()!
	icon_file := if c.icns != '' {
		base_name(c.icns)
	} else if c.icon != '' {
		base_name(c.icon)
	} else {
		''
	}
	disp_name := if c.display_name.trim_space() != '' {
		c.display_name.trim_space()
	} else {
		macos_display_name(c.name)
	}
	build_ver := if c.build_version.trim_space() != '' {
		c.build_version.trim_space()
	} else {
		c.version
	}
	mut lines := []string{}
	lines << '<?xml version="1.0" encoding="UTF-8"?>'
	lines << '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
	lines << '<plist version="1.0">'
	lines << '<dict>'
	lines << '\t<key>CFBundleName</key>'
	lines << '\t<string>${xml_escape(macos_display_name(c.name))}</string>'
	lines << '\t<key>CFBundleDisplayName</key>'
	lines << '\t<string>${xml_escape(disp_name)}</string>'
	lines << '\t<key>CFBundleExecutable</key>'
	lines << '\t<string>${xml_escape(c.name)}</string>'
	lines << '\t<key>CFBundleIdentifier</key>'
	lines << '\t<string>${xml_escape(c.effective_bundle_id())}</string>'
	lines << '\t<key>CFBundleVersion</key>'
	lines << '\t<string>${xml_escape(build_ver)}</string>'
	lines << '\t<key>CFBundleShortVersionString</key>'
	lines << '\t<string>${xml_escape(c.version)}</string>'
	lines << '\t<key>CFBundlePackageType</key>'
	lines << '\t<string>APPL</string>'
	lines << '\t<key>NSHighResolutionCapable</key>'
	lines << '\t<true/>'
	if icon_file != '' {
		lines << '\t<key>CFBundleIconFile</key>'
		lines << '\t<string>${xml_escape(icon_file)}</string>'
	}
	if c.minimum_system_version.trim_space() != '' {
		lines << '\t<key>LSMinimumSystemVersion</key>'
		lines << '\t<string>${xml_escape(c.minimum_system_version.trim_space())}</string>'
	}
	if c.copyright.trim_space() != '' {
		lines << '\t<key>NSHumanReadableCopyright</key>'
		lines << '\t<string>${xml_escape(c.copyright.trim_space())}</string>'
	}
	if c.url_schemes.len > 0 {
		lines << '\t<key>CFBundleURLTypes</key>'
		lines << '\t${c.macos_url_types_plist()}'
	}
	if c.file_associations.len > 0 {
		lines << '\t<key>CFBundleDocumentTypes</key>'
		lines << '\t${c.macos_document_types_plist()}'
		exported_xml := c.macos_exported_types_plist()
		if exported_xml != '' {
			lines << '\t<key>UTExportedTypeDeclarations</key>'
			lines << '\t${exported_xml}'
		}
	}
	lines << '</dict>'
	lines << '</plist>'
	base := lines.join('\n') + '\n'
	if c.info_plist_extra.len > 0 {
		return merge_info_plist(base, '', c.info_plist_extra)!
	}
	return base
}

// materialize_macos_bundle writes the macOS `.app` bundle into
// `out_dir`, copying the binary and, when configured, the icon
// from `source_dir` and writing the Info.plist. It returns the
// written relative paths in macOS bundle plan order. The binary
// and icon sources must exist before any file is written, so a
// missing source never leaves a partial bundle that looks
// complete. Destination paths come only from the validated
// configuration, so they cannot escape `out_dir`.
pub fn (c PackageConfig) materialize_macos_bundle(source_dir string, out_dir string) ![]string {
	plan := c.macos_bundle_plan()!
	bin_src := resolve_bundle_source(source_dir, 'binary', c.binary)!
	mut icon_src := ''
	if c.icns != '' {
		icon_src = resolve_bundle_source(source_dir, 'icns', c.icns)!
	} else if c.icon != '' {
		icon_src = resolve_bundle_source(source_dir, 'icon', c.icon)!
	}
	mut car_src := ''
	if c.assets_car != '' {
		car_src = resolve_bundle_source(source_dir, 'assets_car', c.assets_car)!
		assert_not_lfs_pointer(car_src, 'assets_car')!
	}
	resolved_bins := resolve_external_bins_for_target(source_dir, c.external_bins, c.name, 'macos',
		c.architecture)!
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'macos', c.architecture)!
	}
	plist := c.render_info_plist(source_dir)!
	mut written := []string{}
	for rel in plan {
		dest := os.join_path(out_dir, rel)
		os.mkdir_all(os.dir(dest))!
		if rel.ends_with('/Info.plist') {
			os.write_file(dest, plist)!
		} else if rel.contains('/Contents/MacOS/${c.name}') && rel.ends_with('/${c.name}') {
			if c.universal_binary != '' {
				sec_src := resolve_bundle_source(source_dir, 'universal_binary', c.universal_binary)!
				$if macos {
					build_macos_universal_binary(bin_src, sec_src, dest)!
				} $else {
					os.cp(bin_src, dest)!
				}
			} else {
				os.cp(bin_src, dest)!
			}
			$if !windows {
				os.chmod(dest, 0o755)!
			}
		} else if rel.contains('/Contents/MacOS/') {
			eb_name := base_name(rel)
			for rb in resolved_bins {
				if rb.canonical_name == eb_name {
					if c.architecture == 'universal' || c.universal_binary != '' {
						$if macos {
							merged := try_merge_macos_universal_sidecar(source_dir, rb.declared,
								dest)!
							if !merged {
								os.cp(rb.src_abs, dest)!
							}
						} $else {
							os.cp(rb.src_abs, dest)!
						}
					} else {
						os.cp(rb.src_abs, dest)!
					}
					$if !windows {
						os.chmod(dest, 0o755)!
					}
					break
				}
			}
		} else if c.assets_car != '' && rel.ends_with('/${base_name(c.assets_car)}') {
			os.cp(car_src, dest)!
		} else {
			os.cp(icon_src, dest)!
		}
		written << rel
	}
	app := '${macos_display_name(c.name)}.app'
	if c.resources_dir != '' {
		written << copy_resources_tree(source_dir, c.resources_dir, os.join_path(out_dir,
			app, 'Contents', 'Resources', 'dist'), '${app}/Contents/Resources/dist')!
	}
	if res_entries.len > 0 {
		written << stage_resources(source_dir, res_entries, os.join_path(out_dir, app, 'Contents',
			'Resources'), '${app}/Contents/Resources', 'macos', c.architecture)!
	}
	if c.icon_composer_path != '' {
		written << c.compile_macos_icon_composer(source_dir, os.join_path(out_dir, app,
			'Contents', 'Resources'), '${app}/Contents/Resources')!
	}
	return written
}

fn is_valid_sha256_hex(s string) bool {
	if s.len != 64 {
		return false
	}
	for ch in s {
		if !((ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`) || (ch >= `A` && ch <= `F`)) {
			return false
		}
	}
	return true
}

// effective_resources merges `c.resources` and `c.resource_dirs` into a unified
// resource entry list for cross-platform staging.
pub fn (c PackageConfig) effective_resources() []ResourceEntry {
	mut out := []ResourceEntry{cap: c.resources.len + c.resource_dirs.len}
	for r in c.resources {
		out << r
	}
	for d in c.resource_dirs {
		out << d
	}
	return out
}

// macos_external_bin_name strips common target triple suffixes so bundled
// external binaries match `Contents/MacOS/<name>` lookups at runtime.
pub fn macos_external_bin_name(rel string) string {
	return canonical_external_bin_name(rel, 'macos')
}

// macos_display_name returns `name` with its first letter
// uppercased. The name is validated before this is called, so
// it starts with a lowercase ASCII letter.
fn macos_display_name(name string) string {
	if name == '' {
		return name
	}
	return name[..1].to_upper() + name[1..]
}

// xml_escape escapes a value for use in XML text content.
fn xml_escape(value string) string {
	return xml.escape_text(value)
}

// windows_exe_name returns the Windows executable file name for
// `binary`: its basename with any `.exe` suffix removed, plus
// `.exe`.
fn windows_exe_name(binary string) string {
	base := base_name(binary)
	if base.to_lower().ends_with('.exe') {
		return base[..base.len - 4] + '.exe'
	}
	return base + '.exe'
}

// resolve_bundle_source finds a configured source file inside
// `source_dir`: first at its configured relative path, then by
// basename directly in `source_dir`. This lets callers pass
// either a project tree or a flat build-output directory.
fn resolve_bundle_source(source_dir string, field string, rel string) !string {
	full := os.join_path(source_dir, rel)
	if os.is_file(full) {
		return full
	}
	flat := os.join_path(source_dir, base_name(rel))
	if flat != full && os.is_file(flat) {
		return flat
	}
	return error('bundle ${field} source "${full}" does not exist')
}

// is_valid_name reports whether `name` is a safe package name.
fn is_valid_name(name string) bool {
	if name == '' {
		return false
	}
	for i, ch in name {
		is_digit := ch >= `0` && ch <= `9`
		is_lower := ch >= `a` && ch <= `z`
		if i == 0 {
			if !is_lower {
				return false
			}
		} else if !is_lower && !is_digit && ch != `-` && ch != `_` {
			return false
		}
	}
	return true
}

// is_valid_architecture reports whether `architecture` is a
// single Debian architecture token: lowercase letters, digits,
// and hyphens, starting with a lowercase letter or digit.
fn is_valid_architecture(architecture string) bool {
	if architecture == '' {
		return false
	}
	for ch in architecture {
		is_digit := ch >= `0` && ch <= `9`
		is_lower := ch >= `a` && ch <= `z`
		if !is_lower && !is_digit && ch != `-` {
			return false
		}
	}
	return true
}

// validate_relative_path denies an empty, absolute, or traversal
// path for the field named `field`.
fn validate_relative_path(field string, path string) ! {
	if path.trim_space() == '' {
		return error('package ${field} must not be empty')
	}
	if path.starts_with('/') || path.starts_with('~') || path.starts_with('\\') {
		return error('package ${field} "${path}" must be a relative path')
	}
	if path.len >= 2 && path[1] == `:` {
		return error('package ${field} "${path}" must be a relative path')
	}
	if path.contains('\\') || path.contains('\n') || path.contains('\r') {
		return error('package ${field} "${path}" contains a forbidden character')
	}
	for part in path.split('/') {
		if part == '..' {
			return error('package ${field} "${path}" must not contain a ".." traversal segment')
		}
		if part == '' {
			return error('package ${field} "${path}" must not contain an empty path segment')
		}
	}
}

// base_name returns the final segment of a slash-separated path.
fn base_name(path string) string {
	parts := path.split('/')
	return parts[parts.len - 1]
}

// icon_name returns the desktop entry icon name for `icon`, which
// is its basename without a known image extension.
fn icon_name(icon string) string {
	base := base_name(icon)
	lower := base.to_lower()
	for ext in ['.png', '.svg', '.xpm'] {
		if lower.ends_with(ext) {
			return base[..base.len - ext.len]
		}
	}
	return base
}

// is_semver reports whether `version` is semver-ish.
fn is_semver(version string) bool {
	if version == '' || version.contains(' ') {
		return false
	}
	mut core := version
	if plus := core.index('+') {
		if !is_dot_parts(core[plus + 1..]) {
			return false
		}
		core = core[..plus]
	}
	if dash := core.index('-') {
		if !is_dot_parts(core[dash + 1..]) {
			return false
		}
		core = core[..dash]
	}
	parts := core.split('.')
	if parts.len != 3 {
		return false
	}
	for part in parts {
		if part == '' {
			return false
		}
		for ch in part {
			if ch < `0` || ch > `9` {
				return false
			}
		}
	}
	return semver.is_valid(version)
}

// parse_core returns the numeric components of a semver-ish version via `vlib/semver`.
fn parse_core(version string) ?[]int {
	sv := semver.from(version) or { return none }
	return [sv.major, sv.minor, sv.patch]
}

// is_dot_parts reports whether `value` is a non-empty dot-separated
// list of alphanumeric or hyphen parts.
fn is_dot_parts(value string) bool {
	if value == '' {
		return false
	}
	for part in value.split('.') {
		if part == '' {
			return false
		}
		for ch in part {
			is_digit := ch >= `0` && ch <= `9`
			is_lower := ch >= `a` && ch <= `z`
			is_upper := ch >= `A` && ch <= `Z`
			if !is_digit && !is_lower && !is_upper && ch != `-` {
				return false
			}
		}
	}
	return true
}

// is_valid_bundle_id reports whether `id` is a safe reverse-DNS bundle identifier.
fn is_valid_bundle_id(id string) bool {
	if id.trim_space() == '' || !id.contains('.') {
		return false
	}
	for part in id.split('.') {
		if part == '' {
			return false
		}
		for ch in part {
			is_digit := ch >= `0` && ch <= `9`
			is_lower := ch >= `a` && ch <= `z`
			is_upper := ch >= `A` && ch <= `Z`
			if !is_digit && !is_lower && !is_upper && ch != `-` && ch != `_` {
				return false
			}
		}
	}
	return true
}

// copy_resources_tree copies frontend `dist/` files from `source_dir/rel_dir`
// into `dest_dir` with deterministic permissions (`0o644`) and returns written
// relative paths prefixed with `prefix`.
fn copy_resources_tree(source_dir string, rel_dir string, dest_dir string, prefix string) ![]string {
	src_root := os.join_path(source_dir, rel_dir)
	if !os.is_dir(src_root) {
		return error('bundle resources_dir "${src_root}" does not exist')
	}
	mut rels := []string{}
	collect_files_rel(src_root, '', mut rels)!
	rels.sort()
	mut written := []string{}
	for rel in rels {
		src_file := os.join_path(src_root, rel)
		dst_file := os.join_path(dest_dir, rel)
		os.mkdir_all(os.dir(dst_file))!
		os.cp(src_file, dst_file)!
		$if !windows {
			os.chmod(dst_file, 0o644) or {}
		}
		written << '${prefix}/${rel}'
	}
	return written
}

// collect_files_rel recursively collects regular file relative paths inside `base`.
fn collect_files_rel(base string, sub string, mut out []string) ! {
	cur := if sub == '' { base } else { os.join_path(base, sub) }
	mut entries := os.ls(cur)!
	entries.sort()
	for entry in entries {
		rel := if sub == '' { entry } else { '${sub}/${entry}' }
		full := os.join_path(base, rel)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			collect_files_rel(base, rel, mut out)!
		} else if os.is_file(full) {
			out << rel
		}
	}
}
