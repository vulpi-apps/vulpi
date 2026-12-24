// Third-party native mobile dependencies (Gradle/Maven, SwiftPM, CocoaPods),
// plugin native metadata declarations, checksum verification, and safe
// regeneration tracking that preserves user modifications in IDE projects.
module bundler

import crypto.sha256
import json2
import os

// AndroidMavenDependency declares a pinned Maven/Gradle dependency for Android IDE builds.
pub struct AndroidMavenDependency {
pub:
	// group is the Maven groupId (for example `com.stripe`).
	group string
	// artifact is the Maven artifactId (for example `stripe-android`).
	artifact string
	// version is the exact pinned artifact version (dynamic versions like `+` or `LATEST` are rejected).
	version string
	// sha256 optionally pins the 64-hex SHA-256 checksum written into `gradle/verification-metadata.xml`.
	sha256 string
	// scope is the Gradle dependency configuration (`implementation`, `api`, `compileOnly`, `runtimeOnly`).
	scope string = 'implementation'
	// repository optionally adds a custom HTTPS Maven repository URL.
	repository string
}

// IosSwiftPackageDependency declares a pinned Swift Package Manager (SwiftPM) dependency.
pub struct IosSwiftPackageDependency {
pub:
	// name is the Swift package / default product name.
	name string
	// url is the HTTPS Git repository URL (or relative local package path).
	url string
	// version is the pinned exact semver tag (required unless `revision` is set).
	version string
	// revision optionally pins an exact Git commit SHA.
	revision string
	// checksum optionally pins a 64-hex SHA-256 checksum for binary/XCFramework verification.
	checksum string
	// products lists linked SwiftPM product names (defaults to `[name]` when empty).
	products []string
}

// IosCocoaPodDependency declares a pinned CocoaPods dependency for `Podfile` generation.
pub struct IosCocoaPodDependency {
pub:
	// name is the CocoaPods pod name.
	name string
	// version is the pinned CocoaPods version (for example `1.2.3`).
	version string
	// sha256 optionally records an artifact SHA-256 checksum for auditability.
	sha256 string
	// source optionally specifies a custom HTTPS CocoaPods spec repository URL.
	source string
}

// MobileNativePluginSpec describes native Android/iOS sources, third-party
// dependencies, permissions, and manifest/Info.plist entries contributed by a plugin.
pub struct MobileNativePluginSpec {
pub:
	// name is the unique plugin identifier.
	name string
	// android_sources lists relative Kotlin/Java source files or directories copied into the Android IDE project.
	android_sources []string
	// ios_sources lists relative Swift/Objective-C source files or directories copied into the Xcode project.
	ios_sources []string
	// android_dependencies lists pinned Maven dependencies required by this plugin.
	android_dependencies []AndroidMavenDependency
	// ios_swift_packages lists pinned SwiftPM dependencies required by this plugin.
	ios_swift_packages []IosSwiftPackageDependency
	// ios_cocoapods lists pinned CocoaPods dependencies required by this plugin.
	ios_cocoapods []IosCocoaPodDependency
	// android_permissions lists Android permissions contributed by this plugin.
	android_permissions []string
	// android_manifest_entries lists raw XML elements inserted inside `<application>` in `AndroidManifest.xml`.
	android_manifest_entries []string
	// ios_info_plist maps extra `Info.plist` keys to string values contributed by this plugin.
	ios_info_plist map[string]string
	// ios_entitlements maps extra iOS entitlement keys to string/array values contributed by this plugin.
	ios_entitlements map[string]string
}

// MobileProjectInitOptions controls `init_android_project` and `init_ios_project`.
pub struct MobileProjectInitOptions {
pub:
	// force overwrites even user-modified managed files when true (default false preserves user edits).
	force bool
}

// MobileProjectInitResult reports created, updated, and user-preserved files from IDE project generation.
pub struct MobileProjectInitResult {
pub:
	// platform is `android` or `ios`.
	platform string
	// project_dir is the absolute generated IDE project directory.
	project_dir string
	// open_target is the path passed to Android Studio (project dir) or Xcode (`.xcodeproj`).
	open_target string
	// created lists relative file paths newly created.
	created []string
	// updated lists relative file paths cleanly updated (unmodified by user or managed section updated).
	updated []string
	// preserved_user_files lists relative file paths kept intact because the user edited or owns them.
	preserved_user_files []string
}

// MobileIdeOpenPlan describes the deterministic IDE launch command for Android Studio or Xcode.
pub struct MobileIdeOpenPlan {
pub:
	// platform is `android` or `ios`.
	platform string
	// ide is `android-studio` or `xcode`.
	ide string
	// target is the project directory or `.xcodeproj` path to open.
	target string
	// command is the OS command vector used to launch the IDE.
	command []string
}

struct GeneratedFileManifest {
mut:
	schema_version int = 1
	files          map[string]string
}

fn is_hex_sha256(s string) bool {
	if s.len != 64 {
		return false
	}
	for ch in s {
		ok := (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`) || (ch >= `A` && ch <= `F`)
		if !ok {
			return false
		}
	}
	return true
}

fn is_dynamic_version(ver string) bool {
	v := ver.trim_space()
	if v == '' {
		return true
	}
	upper := v.to_upper()
	if upper == 'LATEST' || upper == 'RELEASE' || upper.contains('+') || v.contains('[')
		|| v.contains(']') || v.contains('(') || v.contains(')') || v.contains('*')
		|| v.contains(',') || v.contains(' ') {
		return true
	}
	return false
}

fn validate_safe_rel_source(path string, label string) ! {
	trimmed := path.trim_space()
	if trimmed == '' {
		return error('${label} must not be empty')
	}
	if os.is_abs_path(trimmed) || trimmed.starts_with('/') || trimmed.starts_with('\\') {
		return error('${label} "${trimmed}" must be a relative path')
	}
	for seg in trimmed.replace('\\', '/').split('/') {
		if seg == '..' {
			return error('${label} "${trimmed}" must not contain ".." traversal')
		}
	}
}

fn validate_https_url_or_rel_path(raw string, label string, allow_rel bool) ! {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return error('${label} must not be empty')
	}
	if trimmed.starts_with('https://') {
		if trimmed.len <= 'https://'.len || trimmed.contains(' ') || trimmed.contains('\n')
			|| trimmed.contains('\r') {
			return error('${label} "${trimmed}" is not a valid HTTPS URL')
		}
		return
	}
	if allow_rel && !trimmed.contains('://') {
		validate_safe_rel_source(trimmed, label)!
		return
	}
	return error('${label} "${trimmed}" must use https://')
}

// validate_android_maven_dependency validates a single pinned Maven dependency.
pub fn validate_android_maven_dependency(dep AndroidMavenDependency) ! {
	if dep.group.trim_space() == '' || dep.group.contains(':') || dep.group.contains(' ')
		|| dep.group.contains('\n') {
		return error('android maven dependency group "${dep.group}" is invalid')
	}
	if dep.artifact.trim_space() == '' || dep.artifact.contains(':') || dep.artifact.contains(' ')
		|| dep.artifact.contains('\n') {
		return error('android maven dependency artifact "${dep.artifact}" is invalid')
	}
	if is_dynamic_version(dep.version) {
		return error('android maven dependency "${dep.group}:${dep.artifact}" requires a pinned version (got "${dep.version}")')
	}
	scope := if dep.scope.trim_space() != '' { dep.scope.trim_space() } else { 'implementation' }
	if scope !in ['implementation', 'api', 'compileOnly', 'runtimeOnly'] {
		return error('android maven dependency "${dep.group}:${dep.artifact}" has unsupported scope "${scope}"')
	}
	if dep.sha256.trim_space() != '' && !is_hex_sha256(dep.sha256.trim_space()) {
		return error('android maven dependency "${dep.group}:${dep.artifact}" sha256 must be 64 hex characters')
	}
	if dep.repository.trim_space() != '' {
		validate_https_url_or_rel_path(dep.repository, 'android maven repository', false)!
	}
}

// validate_ios_swift_package validates a single pinned SwiftPM package dependency.
pub fn validate_ios_swift_package(pkg IosSwiftPackageDependency) ! {
	if pkg.name.trim_space() == '' || pkg.name.contains(' ') || pkg.name.contains('\n')
		|| pkg.name.contains('"') {
		return error('ios swift package name "${pkg.name}" is invalid')
	}
	validate_https_url_or_rel_path(pkg.url, 'ios swift package "${pkg.name}" url', true)!
	has_ver := pkg.version.trim_space() != ''
	has_rev := pkg.revision.trim_space() != ''
	if !has_ver && !has_rev {
		return error('ios swift package "${pkg.name}" must pin version or revision')
	}
	if has_ver && is_dynamic_version(pkg.version) {
		return error('ios swift package "${pkg.name}" requires a pinned exact version (got "${pkg.version}")')
	}
	if pkg.checksum.trim_space() != '' && !is_hex_sha256(pkg.checksum.trim_space()) {
		return error('ios swift package "${pkg.name}" checksum must be 64 hex characters')
	}
}

// validate_ios_cocoapod validates a single pinned CocoaPods dependency.
pub fn validate_ios_cocoapod(pod IosCocoaPodDependency) ! {
	if pod.name.trim_space() == '' || pod.name.contains('\n') || pod.name.contains("'") {
		return error('ios cocoapod name "${pod.name}" is invalid')
	}
	if is_dynamic_version(pod.version) {
		return error('ios cocoapod "${pod.name}" requires a pinned version (got "${pod.version}")')
	}
	if pod.sha256.trim_space() != '' && !is_hex_sha256(pod.sha256.trim_space()) {
		return error('ios cocoapod "${pod.name}" sha256 must be 64 hex characters')
	}
	if pod.source.trim_space() != '' {
		validate_https_url_or_rel_path(pod.source, 'ios cocoapod "${pod.name}" source', false)!
	}
}

// validate_mobile_native_deps validates all Android Maven, iOS SwiftPM, iOS
// CocoaPods, and native mobile plugin declarations on `c`.
pub fn (c PackageConfig) validate_mobile_native_deps() ! {
	for dep in c.android_maven_dependencies {
		validate_android_maven_dependency(dep)!
	}
	for pkg in c.ios_swift_packages {
		validate_ios_swift_package(pkg)!
	}
	for pod in c.ios_cocoapods {
		validate_ios_cocoapod(pod)!
	}
	for plug in c.mobile_native_plugins {
		if plug.name.trim_space() == '' || plug.name.contains('\n') {
			return error('mobile native plugin name must not be empty')
		}
		for s in plug.android_sources {
			validate_safe_rel_source(s, 'plugin "${plug.name}" android_sources')!
		}
		for s in plug.ios_sources {
			validate_safe_rel_source(s, 'plugin "${plug.name}" ios_sources')!
		}
		for dep in plug.android_dependencies {
			validate_android_maven_dependency(dep)!
		}
		for pkg in plug.ios_swift_packages {
			validate_ios_swift_package(pkg)!
		}
		for pod in plug.ios_cocoapods {
			validate_ios_cocoapod(pod)!
		}
	}
}

// effective_android_maven_deps returns all deduplicated Maven dependencies
// from `c.android_maven_dependencies` and `c.mobile_native_plugins`.
pub fn (c PackageConfig) effective_android_maven_deps() []AndroidMavenDependency {
	mut seen := map[string]bool{}
	mut out := []AndroidMavenDependency{}
	for dep in c.android_maven_dependencies {
		key := '${dep.group.trim_space()}:${dep.artifact.trim_space()}'
		if !seen[key] {
			seen[key] = true
			out << dep
		}
	}
	for plug in c.mobile_native_plugins {
		for dep in plug.android_dependencies {
			key := '${dep.group.trim_space()}:${dep.artifact.trim_space()}'
			if !seen[key] {
				seen[key] = true
				out << dep
			}
		}
	}
	return out
}

// effective_ios_swift_packages returns all deduplicated SwiftPM packages
// from `c.ios_swift_packages` and `c.mobile_native_plugins`.
pub fn (c PackageConfig) effective_ios_swift_packages() []IosSwiftPackageDependency {
	mut seen := map[string]bool{}
	mut out := []IosSwiftPackageDependency{}
	for pkg in c.ios_swift_packages {
		key := pkg.name.trim_space()
		if !seen[key] {
			seen[key] = true
			out << pkg
		}
	}
	for plug in c.mobile_native_plugins {
		for pkg in plug.ios_swift_packages {
			key := pkg.name.trim_space()
			if !seen[key] {
				seen[key] = true
				out << pkg
			}
		}
	}
	return out
}

// effective_ios_cocoapods returns all deduplicated CocoaPods dependencies
// from `c.ios_cocoapods` and `c.mobile_native_plugins`.
pub fn (c PackageConfig) effective_ios_cocoapods() []IosCocoaPodDependency {
	mut seen := map[string]bool{}
	mut out := []IosCocoaPodDependency{}
	for pod in c.ios_cocoapods {
		key := pod.name.trim_space()
		if !seen[key] {
			seen[key] = true
			out << pod
		}
	}
	for plug in c.mobile_native_plugins {
		for pod in plug.ios_cocoapods {
			key := pod.name.trim_space()
			if !seen[key] {
				seen[key] = true
				out << pod
			}
		}
	}
	return out
}

// effective_android_plugin_permissions collects permissions declared by mobile native plugins.
pub fn (c PackageConfig) effective_android_plugin_permissions() []string {
	mut out := []string{}
	for plug in c.mobile_native_plugins {
		for p in plug.android_permissions {
			for exp in android_permission_entries(p) {
				if exp != '' && exp !in out {
					out << exp
				}
			}
		}
	}
	return out
}

// effective_android_manifest_entries collects extra `<application>` XML elements from plugins.
pub fn (c PackageConfig) effective_android_manifest_entries() []string {
	mut out := []string{}
	for plug in c.mobile_native_plugins {
		for entry in plug.android_manifest_entries {
			trimmed := entry.trim_space()
			if trimmed != '' {
				out << trimmed
			}
		}
	}
	return out
}

// effective_ios_plugin_info_plist collects merged `Info.plist` keys declared by plugins.
pub fn (c PackageConfig) effective_ios_plugin_info_plist() map[string]string {
	mut out := map[string]string{}
	for plug in c.mobile_native_plugins {
		for k, v in plug.ios_info_plist {
			tk := k.trim_space()
			if tk != '' && v.trim_space() != '' {
				out[tk] = v.trim_space()
			}
		}
	}
	return out
}

// effective_ios_plugin_entitlements collects merged iOS entitlement keys declared by plugins.
pub fn (c PackageConfig) effective_ios_plugin_entitlements() map[string]string {
	mut out := map[string]string{}
	for plug in c.mobile_native_plugins {
		for k, v in plug.ios_entitlements {
			tk := k.trim_space()
			if tk != '' && v.trim_space() != '' {
				out[tk] = v.trim_space()
			}
		}
	}
	return out
}

fn load_generated_manifest(project_dir string) GeneratedFileManifest {
	path := os.join_path(project_dir, '.vulpi-manifest.json')
	if !os.is_file(path) {
		return GeneratedFileManifest{}
	}
	raw := os.read_file(path) or { return GeneratedFileManifest{} }
	return json2.decode[GeneratedFileManifest](raw) or { GeneratedFileManifest{} }
}

fn save_generated_manifest(project_dir string, manifest GeneratedFileManifest) ! {
	path := os.join_path(project_dir, '.vulpi-manifest.json')
	os.mkdir_all(project_dir)!
	os.write_file(path, json2.encode(manifest))!
}

fn sha256_str(s string) string {
	return sha256.hexhash(s)
}

// write_managed_project_file writes `content` to `<project_dir>/<rel>`.
// If the file already exists and its current hash differs from the last
// generated hash recorded in `manifest` (meaning the user modified it), the
// user's file is preserved unless `force` is true.
fn write_managed_project_file(project_dir string, rel string, content string, force bool, mut manifest GeneratedFileManifest, mut created []string, mut updated []string, mut preserved []string) ! {
	dest := os.join_path(project_dir, rel)
	new_hash := sha256_str(content)
	if !os.is_file(dest) {
		os.mkdir_all(os.dir(dest))!
		os.write_file(dest, content)!
		manifest.files[rel] = new_hash
		created << rel
		return
	}
	existing := os.read_file(dest) or { '' }
	existing_hash := sha256_str(existing)
	if existing_hash == new_hash {
		manifest.files[rel] = new_hash
		return
	}
	prev_hash := manifest.files[rel] or { '' }
	if !force && (prev_hash == '' || existing_hash != prev_hash) {
		preserved << rel
		return
	}
	os.write_file(dest, content)!
	manifest.files[rel] = new_hash
	updated << rel
}

// write_user_owned_project_file writes `content` only when `<project_dir>/<rel>`
// does not already exist (unless `force` is true), guaranteeing user edits in
// editable entry files (such as `MainActivity.kt` or `AppDelegate.swift`) are
// never overwritten on regeneration.
fn write_user_owned_project_file(project_dir string, rel string, content string, force bool, mut created []string, mut updated []string, mut preserved []string) ! {
	dest := os.join_path(project_dir, rel)
	if !os.is_file(dest) {
		os.mkdir_all(os.dir(dest))!
		os.write_file(dest, content)!
		created << rel
		return
	}
	if force {
		os.write_file(dest, content)!
		updated << rel
		return
	}
	preserved << rel
}

// write_file_with_managed_block creates `rel` with `full_default` if absent,
// or updates ONLY the region between `start_marker` and `end_marker` in place
// so all user edits outside the managed block are preserved on regeneration.
fn write_file_with_managed_block(project_dir string, rel string, full_default string, start_marker string, end_marker string, managed_inner string, force bool, mut created []string, mut updated []string, mut preserved []string) ! {
	dest := os.join_path(project_dir, rel)
	if !os.is_file(dest) {
		os.mkdir_all(os.dir(dest))!
		os.write_file(dest, full_default)!
		created << rel
		return
	}
	if force {
		os.write_file(dest, full_default)!
		updated << rel
		return
	}
	existing := os.read_file(dest) or { '' }
	s_idx := existing.index(start_marker) or {
		preserved << rel
		return
	}
	e_idx := existing.index_after(end_marker, s_idx + start_marker.len) or {
		preserved << rel
		return
	}
	replacement := '${existing[..s_idx]}${start_marker}\n${managed_inner}\n${end_marker}${existing[e_idx + end_marker.len..]}'
	if replacement != existing {
		os.write_file(dest, replacement)!
		updated << rel
	} else {
		preserved << rel
	}
}

fn copy_plugin_sources(source_dir string, rel_paths []string, dest_root string, rel_prefix string, mut created []string, mut updated []string) ! {
	for rel_src in rel_paths {
		src_abs := os.join_path(source_dir, rel_src)
		if os.is_file(src_abs) {
			dest_rel := '${rel_prefix}/${os.base(src_abs)}'
			dest_abs := os.join_path(dest_root, os.base(src_abs))
			existed := os.is_file(dest_abs)
			os.mkdir_all(os.dir(dest_abs))!
			os.cp(src_abs, dest_abs)!
			if existed {
				updated << dest_rel
			} else {
				created << dest_rel
			}
		} else if os.is_dir(src_abs) {
			mut files := []string{}
			collect_files_rel(src_abs, '', mut files)!
			files.sort()
			for f in files {
				f_src := os.join_path(src_abs, f)
				dest_rel := '${rel_prefix}/${f}'
				dest_abs := os.join_path(dest_root, f)
				existed := os.is_file(dest_abs)
				os.mkdir_all(os.dir(dest_abs))!
				os.cp(f_src, dest_abs)!
				if existed {
					updated << dest_rel
				} else {
					created << dest_rel
				}
			}
		}
	}
}
