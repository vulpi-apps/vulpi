// iOS packaging and Simulator `.app` / device `.ipa` build orchestration for vulpi.bundler.
//
// Emits V C via `v -os ios`, compiles `vulpi_ios.c` + `@VEXEROOT/thirdparty/ios/ios.m`
// with `-x objective-c` (manual retain/release matching `webview/webview_ios_shim.m`),
// compiles V runtime C units (`gc.c`, etc.) with `-x c`, links via Xcode
// `iphonesimulator` / `iphoneos` SDK `clang`, materializes `<Name>.app/` with
// `Info.plist`, and packages `.ipa` (`Payload/<Name>.app/...`) using pure-V
// `compress.szip`.
module bundler

import compress.szip
import os

// IosBuildError is returned when iOS SDK discovery, Objective-C/C compilation,
// `.app` materialization, or `.ipa` packaging fails or runs on non-macOS hosts.
pub struct IosBuildError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the IosBuildError message (IError).
pub fn (e IosBuildError) msg() string {
	return e.message
}

// code returns 1 for IosBuildError (IError).
pub fn (e IosBuildError) code() int {
	return 1
}

// IosToolchain holds discovered Xcode `xcrun` and iOS/Simulator SDK paths.
pub struct IosToolchain {
pub:
	// xcrun is the path to `xcrun`.
	xcrun string
	// sdk_name is `iphonesimulator` or `iphoneos`.
	sdk_name string
	// sdk_path is the resolved Xcode SDK sysroot path.
	sdk_path string
	// clang is the resolved clang compiler inside the Xcode toolchain.
	clang string
	// codesign is the optional path to `codesign`.
	codesign string
}

// effective_ios_bundle_id returns the iOS `CFBundleIdentifier`
// (`ios_bundle_id` -> `bundle_id` -> `dev.vulpi.<name>`).
pub fn (c PackageConfig) effective_ios_bundle_id() string {
	if c.ios_bundle_id.trim_space() != '' {
		return c.ios_bundle_id.trim_space()
	}
	return c.effective_bundle_id()
}

// ios_app_dir_name returns `<Name>.app` for `c`.
pub fn (c PackageConfig) ios_app_dir_name() string {
	return '${macos_display_name(c.name)}.app'
}

// ios_ipa_file_name returns the `.ipa` filename (`<name>-<version>.ipa`).
pub fn (c PackageConfig) ios_ipa_file_name() !string {
	c.validate()!
	return '${c.name}-${c.version}.ipa'
}

// IosDistributionPlan describes validated iOS release signing and
// TestFlight / App Store Connect / notarization dry-run commands.
pub struct IosDistributionPlan {
pub:
	// bundle_id is the effective iOS CFBundleIdentifier.
	bundle_id string
	// team_id is the Apple Developer Team ID.
	team_id string
	// signing_identity is the resolved codesign identity (`-` for ad-hoc).
	signing_identity string
	// provisioning_profile is the optional `.mobileprovision` path.
	provisioning_profile string
	// export_method is `ad-hoc`, `development`, or `app-store`.
	export_method string
	// upload_testflight is true when TestFlight upload helper is requested.
	upload_testflight bool
	// notarize is true when notarization helper is requested.
	notarize bool
	// codesign_cmd is the dry-run `codesign` command vector.
	codesign_cmd []string
	// upload_cmd is the dry-run TestFlight / App Store Connect upload command vector.
	upload_cmd []string
	// notarize_cmd is the dry-run `xcrun notarytool` command vector.
	notarize_cmd []string
}

// validate_ios_release_signing validates iOS release signing and store distribution
// configuration for `c` and returns a deterministic dry-run plan without requiring macOS/Xcode.
pub fn (c PackageConfig) validate_ios_release_signing() !IosDistributionPlan {
	c.validate()!
	bundle_id := c.effective_ios_bundle_id()
	if !is_valid_bundle_id(bundle_id) {
		return IosBuildError{
			message: 'package ios bundle_id "${bundle_id}" must be a reverse-DNS identifier'
		}
	}
	export_method := if c.ios_export_method.trim_space() != '' {
		c.ios_export_method.trim_space().to_lower()
	} else {
		'ad-hoc'
	}
	if export_method !in ['ad-hoc', 'development', 'app-store'] {
		return IosBuildError{
			message: 'unsupported ios export_method "${export_method}" (want ad-hoc, development, or app-store)'
		}
	}
	team_id := c.ios_team_id.trim_space()
	if (export_method == 'app-store' || c.ios_upload_testflight) && team_id == '' {
		return IosBuildError{
			message: 'iOS app-store / TestFlight distribution requires mobile.ios.team_id'
		}
	}
	sign_id := if c.ios_signing_identity.trim_space() != '' {
		c.ios_signing_identity.trim_space()
	} else if c.codesign_identity.trim_space() != '' {
		c.codesign_identity.trim_space()
	} else {
		'-'
	}
	ipa_name := c.ios_ipa_file_name()!
	app_name := c.ios_app_dir_name()
	mut cs_cmd := ['codesign', '--force', '--deep', '--sign', sign_id]
	if c.entitlements.trim_space() != '' {
		cs_cmd << ['--entitlements', c.entitlements.trim_space()]
	}
	cs_cmd << app_name
	upload_cmd := if c.ios_upload_testflight {
		['xcrun', 'altool', '--upload-app', '--type', 'ios', '--file', ipa_name, '--apiKey',
			'$APP_STORE_CONNECT_API_KEY_ID', '--apiIssuer', '$APP_STORE_CONNECT_API_ISSUER_ID']
	} else {
		[]string{}
	}
	notary_profile := if c.notarize_profile.trim_space() != '' {
		c.notarize_profile.trim_space()
	} else {
		'vulpi-notary'
	}
	notarize_cmd := if c.ios_notarize {
		['xcrun', 'notarytool', 'submit', ipa_name, '--keychain-profile', notary_profile, '--wait']
	} else {
		[]string{}
	}
	return IosDistributionPlan{
		bundle_id:            bundle_id
		team_id:              team_id
		signing_identity:     sign_id
		provisioning_profile: c.ios_provisioning_profile.trim_space()
		export_method:        export_method
		upload_testflight:    c.ios_upload_testflight
		notarize:             c.ios_notarize
		codesign_cmd:         cs_cmd
		upload_cmd:           upload_cmd
		notarize_cmd:         notarize_cmd
	}
}

// ios_bundle_plan returns the relative destination paths inside an iOS `.app`
// (or `Payload/<Name>.app/` when `for_ipa` is true).
pub fn (c PackageConfig) ios_bundle_plan(for_ipa bool) ![]string {
	c.validate()!
	app := c.ios_app_dir_name()
	prefix := if for_ipa { 'Payload/${app}' } else { app }
	mut plan := [
		'${prefix}/${c.name}',
		'${prefix}/Info.plist',
	]
	if c.icon != '' {
		plan << '${prefix}/${base_name(c.icon)}'
	}
	if c.ios_provisioning_profile != '' {
		plan << '${prefix}/embedded.mobileprovision'
	}
	return plan
}

// ios_info_plist renders a valid iOS `Info.plist` for `c` targeting either
// `iPhoneSimulator` (`is_simulator == true`) or `iPhoneOS` (`is_simulator == false`).
pub fn (c PackageConfig) ios_info_plist(is_simulator bool) !string {
	c.validate()!
	bundle_id := c.effective_ios_bundle_id()
	if !is_valid_bundle_id(bundle_id) {
		return error('package ios bundle_id "${bundle_id}" must be a reverse-DNS identifier')
	}
	display := macos_display_name(c.name)
	min_os := if c.ios_deployment_target.trim_space() != '' {
		c.ios_deployment_target.trim_space()
	} else {
		'15.0'
	}
	platform_name := if is_simulator { 'iPhoneSimulator' } else { 'iPhoneOS' }
	build_num := android_version_code(c.version)
	orientations := match c.mobile_orientation {
		'portrait' {
			['UIInterfaceOrientationPortrait']
		}
		'landscape' {
			['UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']
		}
		else {
			['UIInterfaceOrientationPortrait', 'UIInterfaceOrientationLandscapeLeft',
				'UIInterfaceOrientationLandscapeRight']
		}
	}

	mut lines := []string{}
	lines << '<?xml version="1.0" encoding="UTF-8"?>'
	lines << '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
	lines << '<plist version="1.0">'
	lines << '<dict>'
	lines << '\t<key>CFBundleName</key>'
	lines << '\t<string>${xml_escape(display)}</string>'
	lines << '\t<key>CFBundleDisplayName</key>'
	lines << '\t<string>${xml_escape(display)}</string>'
	lines << '\t<key>CFBundleExecutable</key>'
	lines << '\t<string>${xml_escape(c.name)}</string>'
	lines << '\t<key>CFBundleIdentifier</key>'
	lines << '\t<string>${xml_escape(bundle_id)}</string>'
	lines << '\t<key>CFBundleShortVersionString</key>'
	lines << '\t<string>${xml_escape(c.version)}</string>'
	lines << '\t<key>CFBundleVersion</key>'
	lines << '\t<string>${build_num}</string>'
	lines << '\t<key>CFBundlePackageType</key>'
	lines << '\t<string>APPL</string>'
	lines << '\t<key>LSRequiresIPhoneOS</key>'
	lines << '\t<true/>'
	lines << '\t<key>MinimumOSVersion</key>'
	lines << '\t<string>${xml_escape(min_os)}</string>'
	lines << '\t<key>UIDeviceFamily</key>'
	lines << '\t<array>'
	lines << '\t\t<integer>1</integer>'
	lines << '\t\t<integer>2</integer>'
	lines << '\t</array>'
	lines << '\t<key>CFBundleSupportedPlatforms</key>'
	lines << '\t<array>'
	lines << '\t\t<string>${platform_name}</string>'
	lines << '\t</array>'
	lines << '\t<key>UISupportedInterfaceOrientations</key>'
	lines << '\t<array>'
	for ori in orientations {
		lines << '\t\t<string>${ori}</string>'
	}
	lines << '\t</array>'
	if c.icon != '' {
		lines << '\t<key>CFBundleIconFile</key>'
		lines << '\t<string>${xml_escape(base_name(c.icon))}</string>'
	}
	if c.copyright.trim_space() != '' {
		lines << '\t<key>NSHumanReadableCopyright</key>'
		lines << '\t<string>${xml_escape(c.copyright.trim_space())}</string>'
	}
	lines << '\t<key>UIViewControllerBasedStatusBarAppearance</key>'
	lines << '\t<true/>'
	lines << '\t<key>UIApplicationSceneManifest</key>'
	lines << '\t<dict>'
	lines << '\t\t<key>UIApplicationSupportsMultipleScenes</key>'
	lines << '\t\t<false/>'
	lines << '\t\t<key>UISceneConfigurations</key>'
	lines << '\t\t<dict>'
	lines << '\t\t\t<key>UIWindowSceneSessionRoleApplication</key>'
	lines << '\t\t\t<array>'
	lines << '\t\t\t\t<dict>'
	lines << '\t\t\t\t\t<key>UISceneConfigurationName</key>'
	lines << '\t\t\t\t\t<string>Default Configuration</string>'
	lines << '\t\t\t\t\t<key>UISceneDelegateClassName</key>'
	lines << '\t\t\t\t\t<string>VulpiIosSceneDelegate</string>'
	lines << '\t\t\t\t</dict>'
	lines << '\t\t\t</array>'
	lines << '\t\t</dict>'
	lines << '\t</dict>'
	sb_style := match c.mobile_status_bar_style.trim_space().to_lower() {
		'light' { 'UIStatusBarStyleLightContent' }
		'dark' { 'UIStatusBarStyleDarkContent' }
		else { 'UIStatusBarStyleDefault' }
	}
	lines << '\t<key>UIStatusBarStyle</key>'
	lines << '\t<string>${sb_style}</string>'
	if !c.mobile_status_bar_visible {
		lines << '\t<key>UIStatusBarHidden</key>'
		lines << '\t<true/>'
	}
	url_types := c.ios_url_types_plist(bundle_id)
	if url_types != '' {
		lines << '\t<key>CFBundleURLTypes</key>'
		lines << '\t${url_types}'
	}
	mut usage_desc := map[string]string{}
	for p in c.mobile_permissions {
		for k, v in ios_usage_descriptions_for_permission(p) {
			if k !in usage_desc {
				usage_desc[k] = v
			}
		}
	}
	for k, v in c.effective_ios_plugin_info_plist() {
		if k !in usage_desc {
			usage_desc[k] = v
		}
	}
	for k, v in c.mobile_usage_descriptions {
		trimmed_k := k.trim_space()
		if trimmed_k != '' && v.trim_space() != '' {
			usage_desc[trimmed_k] = v.trim_space()
		}
	}
	mut usage_keys := usage_desc.keys()
	usage_keys.sort()
	for uk in usage_keys {
		lines << '\t<key>${xml_escape(uk)}</key>'
		lines << '\t<string>${xml_escape(usage_desc[uk])}</string>'
	}
	lines << '</dict>'
	lines << '</plist>'
	base := lines.join('\n') + '\n'
	if c.info_plist_extra.len > 0 {
		return merge_info_plist(base, '', c.info_plist_extra)!
	}
	return base
}

// ios_usage_descriptions_for_permission returns default iOS `NS*UsageDescription`
// Info.plist keys for a logical mobile permission name.
pub fn ios_usage_descriptions_for_permission(raw string) map[string]string {
	return match raw.trim_space().to_lower() {
		'camera' {
			{
				'NSCameraUsageDescription': 'Allow camera access when requested by the app.'
			}
		}
		'microphone', 'audio' {
			{
				'NSMicrophoneUsageDescription': 'Allow microphone access when requested by the app.'
			}
		}
		'geolocation', 'location' {
			{
				'NSLocationWhenInUseUsageDescription': 'Allow location access when requested by the app.'
			}
		}
		'photos', 'photo_library', 'media_library' {
			{
				'NSPhotoLibraryUsageDescription': 'Allow photo library access when requested by the app.'
			}
		}
		'biometrics', 'biometric' {
			{
				'NSFaceIDUsageDescription': 'Allow Face ID / biometric authentication for secure verification.'
			}
		}
		'nfc' {
			{
				'NFCReaderUsageDescription': 'Allow NFC tag reading and writing when requested by the app.'
			}
		}
		else {
			map[string]string{}
		}
	}
}

// has_nfc_permission reports whether `c` explicitly enabled NFC (so apps
// without NFC never emit NFC usage descriptions, entitlements, or CoreNFC linkage).
pub fn (c PackageConfig) has_nfc_permission() bool {
	for p in c.mobile_permissions {
		low := p.trim_space().to_lower()
		if low == 'nfc' || low == 'android.permission.nfc' {
			return true
		}
	}
	return 'NFCReaderUsageDescription' in c.mobile_usage_descriptions
}

// ios_entitlements_plist renders an iOS `.entitlements` plist when NFC or
// plugin entitlements are declared, or an empty string when no entitlements are needed.
pub fn (c PackageConfig) ios_entitlements_plist() string {
	has_nfc := c.has_nfc_permission()
	plugin_ents := c.effective_ios_plugin_entitlements()
	if !has_nfc && plugin_ents.len == 0 {
		return ''
	}
	mut lines := [
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
		'<plist version="1.0">',
		'<dict>',
	]
	if has_nfc {
		lines << '\t<key>com.apple.developer.nfc.readersession.formats</key>'
		lines << '\t<array>'
		lines << '\t\t<string>NDEF</string>'
		lines << '\t\t<string>TAG</string>'
		lines << '\t</array>'
	}
	mut keys := plugin_ents.keys()
	keys.sort()
	for k in keys {
		lines << '\t<key>${xml_escape(k)}</key>'
		lines << '\t<string>${xml_escape(plugin_ents[k])}</string>'
	}
	lines << '</dict>'
	lines << '</plist>'
	return lines.join('\n') + '\n'
}

// ios_ota_manifest_plist renders an Apple `itms-services` OTA `manifest.plist`
// pointing to `ipa_url` for `bundle_id`, `version`, and `title`.
pub fn ios_ota_manifest_plist(ipa_url string, bundle_id string, version string, title string) string {
	return [
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
		'<plist version="1.0">',
		'<dict>',
		'\t<key>items</key>',
		'\t<array>',
		'\t\t<dict>',
		'\t\t\t<key>assets</key>',
		'\t\t\t<array>',
		'\t\t\t\t<dict>',
		'\t\t\t\t\t<key>kind</key>',
		'\t\t\t\t\t<string>software-package</string>',
		'\t\t\t\t\t<key>url</key>',
		'\t\t\t\t\t<string>${xml_escape(ipa_url)}</string>',
		'\t\t\t\t</dict>',
		'\t\t\t</array>',
		'\t\t\t<key>metadata</key>',
		'\t\t\t<dict>',
		'\t\t\t\t<key>bundle-identifier</key>',
		'\t\t\t\t<string>${xml_escape(bundle_id)}</string>',
		'\t\t\t\t<key>bundle-version</key>',
		'\t\t\t\t<string>${xml_escape(version)}</string>',
		'\t\t\t\t<key>kind</key>',
		'\t\t\t\t<string>software</string>',
		'\t\t\t\t<key>title</key>',
		'\t\t\t\t<string>${xml_escape(title)}</string>',
		'\t\t\t</dict>',
		'\t\t</dict>',
		'\t</array>',
		'</dict>',
		'</plist>',
	].join('\n') + '\n'
}

// discover_ios_toolchain locates `xcrun`, the target SDK sysroot, and `clang`
// on macOS. Returns `IosBuildError` on non-macOS hosts or missing Xcode SDKs.
pub fn discover_ios_toolchain(is_simulator bool) !IosToolchain {
	$if !macos {
		return IosBuildError{
			message: 'building iOS artifacts requires macOS with Xcode SDK'
		}
	}
	xcrun := os.find_abs_path_of_executable('xcrun') or {
		return IosBuildError{
			message: 'xcrun not found on PATH; install Xcode Command Line Tools'
		}
	}
	sdk_name := if is_simulator { 'iphonesimulator' } else { 'iphoneos' }
	sdk_res := os.exec([xcrun, '--sdk', sdk_name, '--show-sdk-path'])
	if sdk_res.exit_code != 0 {
		return IosBuildError{
			message: 'Xcode ${sdk_name} SDK not found (install iOS platform in Xcode): ${sdk_res.output.trim_space()}'
		}
	}
	sdk_path := sdk_res.output.trim_space()
	if !os.is_dir(sdk_path) {
		return IosBuildError{
			message: 'Xcode ${sdk_name} SDK path does not exist: ${sdk_path}'
		}
	}
	clang_res := os.exec([xcrun, '--sdk', sdk_name, '--find', 'clang'])
	if clang_res.exit_code != 0 {
		return IosBuildError{
			message: 'clang not found for ${sdk_name} SDK: ${clang_res.output.trim_space()}'
		}
	}
	clang := clang_res.output.trim_space()
	codesign := os.find_abs_path_of_executable('codesign') or { '' }
	return IosToolchain{
		xcrun:    xcrun
		sdk_name: sdk_name
		sdk_path: sdk_path
		clang:    clang
		codesign: codesign
	}
}

// materialize_ios_bundle writes `<Name>.app/` into `out_dir`, copying the
// binary, optional icon/resources, and `Info.plist`. Works cross-platform on
// any pre-built binary for deterministic staging and unit tests.
pub fn (c PackageConfig) materialize_ios_bundle(source_dir string, out_dir string, is_simulator bool) ![]string {
	plan := c.ios_bundle_plan(false)!
	bin_src := resolve_bundle_source(source_dir, 'binary', c.binary)!
	mut icon_src := ''
	if c.icon != '' {
		icon_src = resolve_bundle_source(source_dir, 'icon', c.icon)!
	}
	mut prov_src := ''
	if c.ios_provisioning_profile != '' {
		prov_src = resolve_bundle_source(source_dir, 'ios_provisioning_profile', c.ios_provisioning_profile)!
	}
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'ios', c.architecture)!
	}
	mut plist := c.ios_info_plist(is_simulator)!
	if c.info_plist_merge != '' {
		merge_path := resolve_bundle_source(source_dir, 'info_plist_merge', c.info_plist_merge)!
		merge_xml := os.read_file(merge_path)!
		plist = merge_info_plist(plist, merge_xml, c.info_plist_extra)!
	}

	app_dir_name := c.ios_app_dir_name()
	mut written := []string{}
	for rel in plan {
		dest := os.join_path(out_dir, rel)
		os.mkdir_all(os.dir(dest))!
		if rel.ends_with('/Info.plist') {
			os.write_file(dest, plist)!
		} else if rel == '${app_dir_name}/${c.name}' {
			os.cp(bin_src, dest)!
			$if !windows {
				os.chmod(dest, 0o755)!
			}
		} else if rel == '${app_dir_name}/embedded.mobileprovision' {
			os.cp(prov_src, dest)!
		} else {
			os.cp(icon_src, dest)!
		}
		written << rel
	}
	if c.resources_dir != '' {
		written << copy_resources_tree(source_dir, c.resources_dir, os.join_path(out_dir,
			app_dir_name, 'dist'), '${app_dir_name}/dist')!
	}
	if res_entries.len > 0 {
		written << stage_resources(source_dir, res_entries, os.join_path(out_dir, app_dir_name,
			'resources'), '${app_dir_name}/resources', 'ios', c.architecture)!
	}
	return written
}

// package_ios_ipa packages an existing `<Name>.app` directory into `ipa_out`
// with `Payload/<Name>.app/...` entries using pure-V `compress.szip`.
pub fn package_ios_ipa(app_dir string, ipa_out string) !string {
	clean_app := app_dir.trim_right('/').trim_right('\\')
	if !os.is_dir(clean_app) {
		return IosBuildError{
			message: 'iOS .app bundle directory not found: ${app_dir}'
		}
	}
	app_base := os.base(clean_app)
	mut rels := []string{}
	collect_files_rel(clean_app, '', mut rels)!
	rels.sort()
	if rels.len == 0 {
		return IosBuildError{
			message: 'iOS .app bundle directory is empty: ${app_dir}'
		}
	}
	os.mkdir_all(os.dir(ipa_out))!
	if os.exists(ipa_out) {
		os.rm(ipa_out)!
	}
	mut zip := szip.open(ipa_out, .default_compression, .write) or {
		return IosBuildError{
			message: 'failed creating .ipa archive ${ipa_out}: ${err.msg()}'
		}
	}
	for rel in rels {
		src_abs := os.join_path(clean_app, rel)
		zip_entry := 'Payload/${app_base}/${rel}'
		zip.open_entry(zip_entry) or {
			zip.close()
			return IosBuildError{
				message: 'failed opening .ipa entry ${zip_entry}: ${err.msg()}'
			}
		}
		zip.create_entry(src_abs) or {
			zip.close()
			return IosBuildError{
				message: 'failed writing .ipa entry ${zip_entry}: ${err.msg()}'
			}
		}
		zip.close_entry()
	}
	zip.close()
	if !os.is_file(ipa_out) || os.file_size(ipa_out) == 0 {
		return IosBuildError{
			message: 'failed finalizing .ipa archive ${ipa_out}'
		}
	}
	return ipa_out
}

// build_ios_app compiles a Vulpi application for iOS (`is_simulator == true`
// for `iphonesimulator`, `false` for `iphoneos`) on macOS, materializes
// `<Name>.app`, and returns the `.app` path (or `.ipa` path when `emit_ipa` is true).
pub fn (c PackageConfig) build_ios_app(source_dir string, entry_target string, out_dir string, is_simulator bool, emit_ipa bool, release_mode bool) !string {
	c.validate()!
	tc := discover_ios_toolchain(is_simulator)!
	vexeroot := find_vexeroot() or {
		return IosBuildError{
			message: err.msg()
		}
	}
	os.mkdir_all(out_dir)!
	stage_dir := os.join_path(out_dir, 'stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	os.mkdir_all(stage_dir)!

	// 1. Determine target arch & emit iOS C translation unit via `v -os ios -arch <v_arch>`.
	arch := if is_simulator {
		if c.architecture != '' {
			normalize_ios_arch(c.architecture)
		} else {
			$if arm64 {
				'arm64'
			} $else {
				'x86_64'
			}
		}
	} else {
		'arm64'
	}
	v_arch := ios_v_arch(arch)
	c_out := os.join_path(stage_dir, 'vulpi_ios.c')
	v_exe := os.find_abs_path_of_executable('v') or { 'v' }
	mut v_cmd := [v_exe, '-no-parallel', '-os', 'ios', '-arch', v_arch]
	if release_mode {
		v_cmd << '-prod'
	}
	v_cmd << '-o'
	v_cmd << c_out
	v_cmd << if entry_target.trim_space() == '' { '.' } else { entry_target.trim_space() }
	v_res := run_in_dir(source_dir, v_cmd)
	if v_res.exit_code != 0 {
		return IosBuildError{
			message: 'v -os ios codegen failed (exit ${v_res.exit_code}): ${v_res.output.trim_space()}'
		}
	}
	c_text := os.read_file(c_out) or { '' }
	if c_text.contains('#include <mach/mach_vm.h>') {
		patched_c := c_text.replace('#include <mach/mach_vm.h>', '#if !defined(__ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__)\n#include <mach/mach_vm.h>\n#endif')
		os.write_file(c_out, patched_c)!
	}
	needs_mbedtls := c_text.contains('mbedtls_')

	// 2. Determine min-version flag.
	deploy_target := if c.ios_deployment_target.trim_space() != '' {
		c.ios_deployment_target.trim_space()
	} else {
		'15.0'
	}
	ver_flag := if is_simulator {
		'-mios-simulator-version-min=${deploy_target}'
	} else {
		'-miphoneos-version-min=${deploy_target}'
	}

	gc_inc := os.join_path(vexeroot, 'thirdparty', 'libgc', 'include')
	atomic_inc := os.join_path(vexeroot, 'thirdparty', 'stdatomic', 'nix')
	mbedtls_inc := os.join_path(vexeroot, 'thirdparty', 'mbedtls', 'include')
	mbedtls_lib := os.join_path(vexeroot, 'thirdparty', 'mbedtls', 'library')
	everest_inc := os.join_path(vexeroot, 'thirdparty', 'mbedtls', '3rdparty', 'everest', 'include')
	everest_krem := os.join_path(everest_inc, 'everest', 'kremlib')
	everest_vs := os.join_path(everest_inc, 'everest', 'vs2013')

	mut common_flags := [
		'-arch',
		arch,
		'-isysroot',
		tc.sdk_path,
		ver_flag,
		'-DGC_THREADS=1',
		'-DTHREAD_LOCAL_ALLOC=1',
		'-DALL_INTERIOR_POINTERS=1',
		'-DGC_BUILTIN_ATOMIC=1',
		'-DUSE_MMAP=1',
		'-DUSE_MUNMAP=1',
		'-DHANDLE_FORK=1',
		'-DV_GCBOEHM_NATIVE',
		'-I${gc_inc}',
		'-I${atomic_inc}',
		'-w',
	]
	if release_mode {
		common_flags << '-O2'
	} else {
		common_flags << '-O0'
	}
	if needs_mbedtls {
		common_flags << '-I${mbedtls_inc}'
		common_flags << '-I${mbedtls_lib}'
		common_flags << '-I${everest_inc}'
		common_flags << '-I${everest_krem}'
		common_flags << '-I${everest_vs}'
	}

	mut obj_files := []string{}
	// Objective-C compile for `vulpi_ios.c` (includes `webview_ios_shim.m`) + `thirdparty/ios/ios.m`
	app_obj := os.join_path(stage_dir, 'vulpi_ios.o')
	mut app_cmd := [tc.clang, '-x', 'objective-c', '-c', c_out, '-o', app_obj]
	app_cmd << common_flags
	app_res := os.exec(app_cmd)
	if app_res.exit_code != 0 {
		return IosBuildError{
			message: 'clang -x objective-c failed compiling ${c_out}: ${app_res.output.trim_space()}'
		}
	}
	obj_files << app_obj

	ios_m := os.join_path(vexeroot, 'thirdparty', 'ios', 'ios.m')
	if os.is_file(ios_m) {
		ios_m_obj := os.join_path(stage_dir, 'ios_m.o')
		mut ios_m_cmd := [tc.clang, '-x', 'objective-c', '-c', ios_m, '-o', ios_m_obj]
		ios_m_cmd << common_flags
		ios_m_res := os.exec(ios_m_cmd)
		if ios_m_res.exit_code != 0 {
			return IosBuildError{
				message: 'clang -x objective-c failed compiling ${ios_m}: ${ios_m_res.output.trim_space()}'
			}
		}
		obj_files << ios_m_obj
	}

	// Plain C compile for V runtime units (`gc.c`, etc.)
	runtime_c_files := collect_v_runtime_c_files(vexeroot, false, needs_mbedtls)
	for idx, rt_c in runtime_c_files {
		rt_obj := os.join_path(stage_dir, 'rt_${idx}_${os.base(rt_c)}.o')
		mut rt_cmd := [tc.clang, '-x', 'c', '-c', rt_c, '-o', rt_obj]
		rt_cmd << common_flags
		rt_res := os.exec(rt_cmd)
		if rt_res.exit_code != 0 {
			return IosBuildError{
				message: 'clang -x c failed compiling runtime unit ${rt_c}: ${rt_res.output.trim_space()}'
			}
		}
		obj_files << rt_obj
	}

	// Link Mach-O binary with UIKit, WebKit, Foundation
	bin_out := os.join_path(stage_dir, c.name)
	mut link_cmd := [tc.clang, '-arch', arch, '-isysroot', tc.sdk_path, ver_flag, '-o', bin_out]
	link_cmd << obj_files
	link_cmd << ['-framework', 'UIKit', '-framework', 'WebKit', '-framework', 'Foundation', '-framework',
		'CoreGraphics', '-framework', 'Network', '-framework', 'LocalAuthentication', '-framework',
		'AVFoundation', '-framework', 'CoreLocation', '-framework', 'UserNotifications', '-framework',
		'Photos', '-framework', 'UniformTypeIdentifiers', '-ldl', '-lm', '-pthread']
	if c.has_nfc_permission() {
		link_cmd << ['-weak_framework', 'CoreNFC']
	}
	link_res := os.exec(link_cmd)
	if link_res.exit_code != 0 {
		return IosBuildError{
			message: 'clang failed linking iOS binary ${bin_out}: ${link_res.output.trim_space()}'
		}
	}

	// Materialize `<Name>.app`
	app_stage_parent := os.join_path(stage_dir, 'bundle')
	os.mkdir_all(app_stage_parent)!
	mut stage_cfg := c
	stage_cfg = PackageConfig{
		...c
		binary: os.base(bin_out)
	}
	// Ensure binary is placed in `stage_dir` without self-copy truncation.
	dest_bin := os.join_path(stage_dir, os.base(bin_out))
	if os.abs_path(bin_out) != os.abs_path(dest_bin) {
		os.cp(bin_out, dest_bin)!
	}
	// Copy configured icon/merge plist/resources from source_dir if present
	if c.icon != '' {
		if resolved := resolve_bundle_source(source_dir, 'icon', c.icon) {
			os.cp(resolved, os.join_path(stage_dir, base_name(c.icon))) or {}
			stage_cfg = PackageConfig{
				...stage_cfg
				icon: base_name(c.icon)
			}
		}
	}
	if c.info_plist_merge != '' {
		if resolved_merge := resolve_bundle_source(source_dir, 'info_plist_merge', c.info_plist_merge) {
			os.cp(resolved_merge, os.join_path(stage_dir, base_name(c.info_plist_merge))) or {}
			stage_cfg = PackageConfig{
				...stage_cfg
				info_plist_merge: base_name(c.info_plist_merge)
			}
		}
	}
	stage_cfg = PackageConfig{
		...stage_cfg
		resources_dir: ''
		resources:     []
		resource_dirs: []
	}
	stage_cfg.materialize_ios_bundle(stage_dir, app_stage_parent, is_simulator)!
	staged_app := os.join_path(app_stage_parent, c.ios_app_dir_name())
	if c.resources_dir != '' {
		copy_resources_tree(source_dir, c.resources_dir, os.join_path(staged_app, 'dist'),
			'${c.ios_app_dir_name()}/dist')!
	}
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		stage_resources(source_dir, res_entries, os.join_path(staged_app, 'resources'),
			'${c.ios_app_dir_name()}/resources', 'ios', c.architecture)!
	}

	// Sign when requested or for simulator app
	sign_id := if c.ios_signing_identity.trim_space() != '' {
		c.ios_signing_identity.trim_space()
	} else if c.codesign_identity.trim_space() != '' {
		c.codesign_identity.trim_space()
	} else if is_simulator || c.adhoc_sign {
		'-'
	} else {
		''
	}
	if sign_id != '' && tc.codesign != '' {
		sign_res := os.exec([tc.codesign, '--force', '--deep', '--sign', sign_id, staged_app])
		if sign_res.exit_code != 0 {
			return IosBuildError{
				message: 'codesign failed for ${staged_app}: ${sign_res.output.trim_space()}'
			}
		}
	}

	if emit_ipa {
		ipa_out := os.join_path(out_dir, c.ios_ipa_file_name()!)
		return package_ios_ipa(staged_app, ipa_out)!
	}

	final_app := os.join_path(out_dir, c.ios_app_dir_name())
	if os.exists(final_app) {
		os.rmdir_all(final_app)!
	}
	os.cp_all(staged_app, final_app, true)!
	$if !windows {
		os.chmod(os.join_path(final_app, c.name), 0o755) or {}
	}
	return final_app
}

fn normalize_ios_arch(arch string) string {
	match arch.trim_space().to_lower() {
		'x86_64', 'amd64', 'x64' { return 'x86_64' }
		else { return 'arm64' }
	}
}

fn ios_v_arch(arch string) string {
	return match normalize_ios_arch(arch) {
		'x86_64' { 'amd64' }
		else { 'arm64' }
	}
}
