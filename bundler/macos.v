// macOS packaging builders for vulpi.bundler: entitlements plist, `.dmg`
// (`hdiutil`), `.pkg` (`pkgbuild`), universal binary (`lipo`), `codesign`, and
// `xcrun notarytool` hooks.
module bundler

import os

// MacosBuildError is returned when a macOS packaging or signing command fails
// or is invoked on a non-macOS host.
pub struct MacosBuildError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the MacosBuildError message (IError).
pub fn (e MacosBuildError) msg() string {
	return e.message
}

// code returns 1 for MacosBuildError (IError).
pub fn (e MacosBuildError) code() int {
	return 1
}

// macos_entitlements_plist renders a hardened-runtime entitlements XML plist
// suitable for WKWebView desktop apps on macOS.
pub fn (c PackageConfig) macos_entitlements_plist() !string {
	c.validate()!
	return [
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
		'<plist version="1.0">',
		'<dict>',
		'\t<key>com.apple.security.network.client</key>',
		'\t<true/>',
		'\t<key>com.apple.security.files.user-selected.read-write</key>',
		'\t<true/>',
		'\t<key>com.apple.security.cs.allow-jit</key>',
		'\t<true/>',
		'</dict>',
		'</plist>',
	].join('\n') + '\n'
}

// macos_dmg_file_name returns the conventional `.dmg` filename.
pub fn (c PackageConfig) macos_dmg_file_name() !string {
	c.validate()!
	arch := if c.architecture != '' { c.architecture } else { 'universal' }
	return '${macos_display_name(c.name)}-${c.version}-${arch}.dmg'
}

// macos_pkg_file_name returns the conventional `.pkg` filename.
pub fn (c PackageConfig) macos_pkg_file_name() !string {
	c.validate()!
	arch := if c.architecture != '' { c.architecture } else { 'universal' }
	return '${c.name}-${c.version}-${arch}.pkg'
}

// build_macos_universal_binary combines two architecture Mach-O binaries into
// `out_bin` via `lipo -create` on macOS.
pub fn build_macos_universal_binary(primary_bin string, secondary_bin string, out_bin string) !string {
	$if !macos {
		return MacosBuildError{
			message: 'lipo universal binary creation requires macOS'
		}
	}
	lipo := os.find_abs_path_of_executable('lipo') or {
		return MacosBuildError{
			message: 'lipo not found on PATH; install Xcode Command Line Tools'
		}
	}
	if !os.is_file(primary_bin) || !os.is_file(secondary_bin) {
		return MacosBuildError{
			message: 'both primary and secondary binaries must exist for lipo'
		}
	}
	os.mkdir_all(os.dir(out_bin))!
	res := os.exec([lipo, '-create', primary_bin, secondary_bin, '-output', out_bin])
	if res.exit_code != 0 {
		return MacosBuildError{
			message: 'lipo failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
	return out_bin
}

// find_macos_universal_sidecar_slices locates both `aarch64-apple-darwin` and
// `x86_64-apple-darwin` slices for a declared `external_bins` entry inside
// `source_dir`. Returns `(arm64_abs, x64_abs)` when both slices exist.
pub fn find_macos_universal_sidecar_slices(source_dir string, declared string) ?(string, string) {
	mut stem := declared
	if stem.to_lower().ends_with('.exe') && stem.len > 4 {
		stem = stem[..stem.len - 4]
	}
	for suffix in known_target_triple_suffixes {
		if stem.ends_with(suffix) && stem.len > suffix.len {
			stem = stem[..stem.len - suffix.len]
			break
		}
	}
	arm_rel := '${stem}-aarch64-apple-darwin'
	x64_rel := '${stem}-x86_64-apple-darwin'
	arm_src := resolve_bundle_source(source_dir, 'external_bin', arm_rel) or { return none }
	x64_src := resolve_bundle_source(source_dir, 'external_bin', x64_rel) or { return none }
	return arm_src, x64_src
}

// try_merge_macos_universal_sidecar merges `aarch64-apple-darwin` and
// `x86_64-apple-darwin` sidecar slices into `dest_abs` via `lipo` when both
// slices exist. Returns `true` if a merged universal binary was written.
pub fn try_merge_macos_universal_sidecar(source_dir string, declared string, dest_abs string) !bool {
	arm_src, x64_src := find_macos_universal_sidecar_slices(source_dir, declared) or {
		return false
	}
	assert_not_lfs_pointer(arm_src, 'external_bin')!
	assert_not_lfs_pointer(x64_src, 'external_bin')!
	build_macos_universal_binary(arm_src, x64_src, dest_abs)!
	return true
}

// merge_macos_universal_external_bins merges all declared `external_bins` that
// ship dual macOS architecture slices (`-aarch64-apple-darwin` and
// `-x86_64-apple-darwin`) into `out_dir/<canonical_name>` via `lipo`.
pub fn merge_macos_universal_external_bins(source_dir string, out_dir string, declared_bins []string) ![]string {
	mut merged := []string{}
	for eb in declared_bins {
		canon := macos_external_bin_name(eb)
		dst := os.join_path(out_dir, canon)
		if try_merge_macos_universal_sidecar(source_dir, eb, dst)! {
			merged << canon
		}
	}
	return merged
}

// PlistEntry represents a single top-level `<key>` + value pair inside a plist `<dict>`.
struct PlistEntry {
	key       string
	value_xml string
}

// extract_plist_dict_body extracts the inner XML between the outermost `<dict>` and `</dict>`.
fn extract_plist_dict_body(xml_text string) !string {
	open_idx := xml_text.index('<dict>') or {
		return error('bundler.macos: plist is missing opening <dict> element')
	}
	close_idx := xml_text.last_index('</dict>') or {
		return error('bundler.macos: plist is missing closing </dict> element')
	}
	if close_idx <= open_idx {
		return error('bundler.macos: plist has malformed <dict> bounds')
	}
	return xml_text[open_idx + 6..close_idx]
}

// parse_plist_dict_entries parses top-level `<key>...</key>` + value XML pairs
// from a plist `<dict>` body, supporting nested `<dict>` and `<array>` values.
fn parse_plist_dict_entries(xml_text string) ![]PlistEntry {
	body := extract_plist_dict_body(xml_text)!
	mut entries := []PlistEntry{}
	mut pos := 0
	for pos < body.len {
		// Skip whitespace and XML comments.
		for pos < body.len && body[pos] in [` `, `\t`, `\n`, `\r`] {
			pos++
		}
		if pos >= body.len {
			break
		}
		if body[pos..].starts_with('<!--') {
			end_comment := body.index_after('-->', pos + 4) or {
				return error('bundler.macos: unclosed XML comment in plist')
			}
			pos = end_comment + 3
			continue
		}
		if !body[pos..].starts_with('<key>') {
			return error('bundler.macos: expected <key> in plist <dict>')
		}
		key_start := pos + 5
		key_end := body.index_after('</key>', key_start) or {
			return error('bundler.macos: unclosed <key> element in plist')
		}
		key_name := body[key_start..key_end].trim_space()
		pos = key_end + 6
		for pos < body.len && body[pos] in [` `, `\t`, `\n`, `\r`] {
			pos++
		}
		if pos >= body.len || body[pos] != `<` {
			return error('bundler.macos: missing value element for plist key "${key_name}"')
		}
		val_start := pos
		// Parse the opening tag name.
		tag_gt := body.index_after('>', pos + 1) or {
			return error('bundler.macos: unclosed value tag for plist key "${key_name}"')
		}
		open_tag := body[pos + 1..tag_gt].trim_space()
		// Self-closing tag such as `<true/>`, `<false/>`, `<string/>`, `<array/>`, `<dict/>`.
		if open_tag.ends_with('/') {
			val_end := tag_gt + 1
			entries << PlistEntry{
				key:       key_name
				value_xml: body[val_start..val_end].trim_space()
			}
			pos = val_end
			continue
		}
		tag_name := open_tag.split_any(' \t\n\r')[0]
		if tag_name == '' {
			return error('bundler.macos: empty value tag for plist key "${key_name}"')
		}
		open_pat := '<${tag_name}>'
		close_pat := '</${tag_name}>'
		mut depth := 1
		mut scan := tag_gt + 1
		for scan < body.len && depth > 0 {
			next_close := body.index_after(close_pat, scan) or {
				return error('bundler.macos: unclosed <${tag_name}> for plist key "${key_name}"')
			}
			// Count any nested occurrences of `<tag_name>` before `next_close`.
			mut inner := scan
			for {
				next_open := body.index_after(open_pat, inner) or { break }
				if next_open >= next_close {
					break
				}
				depth++
				inner = next_open + open_pat.len
			}
			depth--
			scan = next_close + close_pat.len
		}
		if depth != 0 {
			return error('bundler.macos: unbalanced <${tag_name}> for plist key "${key_name}"')
		}
		entries << PlistEntry{
			key:       key_name
			value_xml: body[val_start..scan].trim_space()
		}
		pos = scan
	}
	return entries
}

// format_plist_extra_value formats an `info_plist_extra` value as plist XML.
fn format_plist_extra_value(raw string) string {
	trimmed := raw.trim_space()
	if trimmed == 'true' {
		return '<true/>'
	}
	if trimmed == 'false' {
		return '<false/>'
	}
	if trimmed.starts_with('<') && trimmed.ends_with('>') {
		return trimmed
	}
	return '<string>${xml_escape(raw)}</string>'
}

// merge_info_plist merges custom plist XML entries (`merge_plist_xml`) and
// `extra_keys` into `base_plist`, overriding duplicate keys in-place and
// appending new keys deterministically.
pub fn merge_info_plist(base_plist string, merge_plist_xml string, extra_keys map[string]string) !string {
	mut entries := parse_plist_dict_entries(base_plist)!
	if merge_plist_xml.trim_space() != '' {
		merged := parse_plist_dict_entries(merge_plist_xml)!
		for item in merged {
			mut replaced := false
			for i in 0 .. entries.len {
				if entries[i].key == item.key {
					entries[i] = item
					replaced = true
					break
				}
			}
			if !replaced {
				entries << item
			}
		}
	}
	if extra_keys.len > 0 {
		mut keys := extra_keys.keys()
		keys.sort()
		for k in keys {
			entry := PlistEntry{
				key:       k
				value_xml: format_plist_extra_value(extra_keys[k])
			}
			mut replaced := false
			for i in 0 .. entries.len {
				if entries[i].key == k {
					entries[i] = entry
					replaced = true
					break
				}
			}
			if !replaced {
				entries << entry
			}
		}
	}
	mut lines := [
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
		'<plist version="1.0">',
		'<dict>',
	]
	for entry in entries {
		lines << '\t<key>${xml_escape(entry.key)}</key>'
		for vline in entry.value_xml.split('\n') {
			lines << '\t${vline}'
		}
	}
	lines << '</dict>'
	lines << '</plist>'
	return lines.join('\n') + '\n'
}

// render_info_plist renders `Info.plist` for `c`, merging any custom
// `info_plist_merge` file from `source_dir` and `info_plist_extra` overrides.
pub fn (c PackageConfig) render_info_plist(source_dir string) !string {
	base := c.info_plist()!
	if c.info_plist_merge == '' {
		return base
	}
	merge_path := resolve_bundle_source(source_dir, 'info_plist_merge', c.info_plist_merge)!
	merge_xml := os.read_file(merge_path)!
	return merge_info_plist(base, merge_xml, c.info_plist_extra)!
}

// MacosCodesignTarget represents a single binary or bundle path and its optional
// dedicated entitlements plist path for inside-out macOS signing.
pub struct MacosCodesignTarget {
pub:
	// path is the file or bundle path passed to `codesign`.
	path string
	// entitlements is the optional entitlements plist path for this target only.
	entitlements string
}

// build_codesign_args builds the `codesign` argv for signing a single target
// path without `--deep`, always enabling `--options runtime` (hardened runtime)
// and adding `--timestamp` for non-ad-hoc identities.
pub fn build_codesign_args(codesign_bin string, target_path string, identity string, entitlements_path string) ![]string {
	id := identity.trim_space()
	if id == '' {
		return MacosBuildError{
			message: 'codesign identity must not be empty'
		}
	}
	mut args := [codesign_bin, '--force', '--options', 'runtime']
	if id != '-' {
		args << '--timestamp'
	}
	args << '--sign'
	args << id
	if entitlements_path.trim_space() != '' {
		args << '--entitlements'
		args << entitlements_path.trim_space()
	}
	args << target_path
	return args
}

// effective_macos_sign_identity resolves the signing identity for macOS formats.
// `--format app` defaults to ad-hoc `'-'` when no explicit identity is set
// unless `no_sign` is true.
pub fn effective_macos_sign_identity(format string, configured_id string, adhoc_sign bool, no_sign bool) string {
	if no_sign {
		return ''
	}
	trimmed := configured_id.trim_space()
	if trimmed != '' {
		return trimmed
	}
	if adhoc_sign || format == 'app' {
		return '-'
	}
	return ''
}

fn collect_macos_nested_binaries(dir string, mut libs []string, mut bundles []string) {
	mut entries := os.ls(dir) or { return }
	entries.sort()
	for entry in entries {
		full := os.join_path(dir, entry)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			lower := entry.to_lower()
			collect_macos_nested_binaries(full, mut libs, mut bundles)
			if lower.ends_with('.framework') || lower.ends_with('.xpc') || lower.ends_with('.app') {
				bundles << full
			}
		} else if os.is_file(full) {
			lower := entry.to_lower()
			if lower.ends_with('.dylib') || lower.ends_with('.so') || lower.ends_with('.node') {
				libs << full
			}
		}
	}
}

fn resolve_external_bin_entitlement(source_dir string, declared string, canon_name string, ext_entitlements map[string]string) !string {
	for key in [declared, canon_name, base_name(declared)] {
		if key != '' {
			if rel := ext_entitlements[key] {
				if rel.trim_space() != '' {
					return resolve_bundle_source(source_dir, 'external_bin_entitlements',
						rel.trim_space())!
				}
			}
		}
	}
	return ''
}

// collect_macos_inside_out_targets builds the ordered list of inside-out
// signing targets: nested dylibs/so/node modules, nested frameworks/xpc/app
// bundles (deepest first), declared `external_bins` with per-binary
// entitlements, and finally the outer `.app` bundle with `main_entitlements`.
pub fn collect_macos_inside_out_targets(app_path string, source_dir string, external_bins []string, ext_entitlements map[string]string, main_entitlements string) ![]MacosCodesignTarget {
	mut targets := []MacosCodesignTarget{}
	contents_dir := os.join_path(app_path, 'Contents')
	mut libs := []string{}
	mut bundles := []string{}
	if os.is_dir(contents_dir) {
		collect_macos_nested_binaries(contents_dir, mut libs, mut bundles)
	}
	libs.sort()
	for lib in libs {
		targets << MacosCodesignTarget{
			path: lib
		}
	}
	// Sign deepest nested bundles before enclosing bundles.
	bundles.sort(a.len > b.len)
	for b in bundles {
		targets << MacosCodesignTarget{
			path: b
		}
	}
	for eb in external_bins {
		canon := macos_external_bin_name(eb)
		eb_path := os.join_path(app_path, 'Contents', 'MacOS', canon)
		if os.is_file(eb_path) {
			eb_ent := resolve_external_bin_entitlement(source_dir, eb, canon, ext_entitlements)!
			targets << MacosCodesignTarget{
				path:         eb_path
				entitlements: eb_ent
			}
		}
	}
	targets << MacosCodesignTarget{
		path:         app_path
		entitlements: main_entitlements.trim_space()
	}
	return targets
}

// codesign_macos_bundle signs `app_path` inside-out without `--deep` using `identity`.
pub fn codesign_macos_bundle(app_path string, identity string, entitlements_path string) ! {
	codesign_macos_bundle_inside_out('', app_path, identity, entitlements_path, []string{},
		map[string]string{})!
}

// codesign_macos_bundle_inside_out signs nested libraries, frameworks,
// `external_bins` (with per-binary `ext_entitlements`), and the outer `.app`
// bundle strictly inside-out without `--deep`.
pub fn codesign_macos_bundle_inside_out(source_dir string, app_path string, identity string, entitlements_path string, external_bins []string, ext_entitlements map[string]string) ! {
	$if !macos {
		return MacosBuildError{
			message: 'codesign requires macOS'
		}
	}
	tool := os.find_abs_path_of_executable('codesign') or {
		return MacosBuildError{
			message: 'codesign not found on PATH'
		}
	}
	targets := collect_macos_inside_out_targets(app_path, source_dir, external_bins,
		ext_entitlements, entitlements_path)!
	for t in targets {
		args := build_codesign_args(tool, t.path, identity, t.entitlements)!
		res := os.exec(args)
		if res.exit_code != 0 {
			return MacosBuildError{
				message: 'codesign failed for "${t.path}" (exit ${res.exit_code}): ${res.output.trim_space()}'
			}
		}
	}
}

// sign_macos_app_bundle signs a materialized `<out_dir>/<App>.app` bundle
// when running on macOS (for `--format app`). Returns `true` if signing ran.
pub fn (c PackageConfig) sign_macos_app_bundle(source_dir string, out_dir string, no_sign bool) !bool {
	sign_id := effective_macos_sign_identity('app', c.codesign_identity, c.adhoc_sign,
		no_sign)
	if sign_id == '' {
		return false
	}
	$if !macos {
		return false
	}
	app_path := os.join_path(out_dir, '${macos_display_name(c.name)}.app')
	mut ent_path := ''
	if c.entitlements != '' {
		ent_path = resolve_bundle_source(source_dir, 'entitlements', c.entitlements)!
	}
	codesign_macos_bundle_inside_out(source_dir, app_path, sign_id, ent_path, c.external_bins,
		c.external_bin_entitlements)!
	return true
}

// build_actool_args constructs the `xcrun actool` invocation compiling an Xcode
// `.icon` document into `Assets.car` inside `out_resources_dir`.
pub fn build_actool_args(xcrun_bin string, icon_doc_abs string, out_resources_dir string, min_sys_ver string, partial_plist_path string) []string {
	min_ver := if min_sys_ver.trim_space() != '' { min_sys_ver.trim_space() } else { '11.0' }
	mut app_icon := base_name(icon_doc_abs.replace('\\', '/'))
	if app_icon.to_lower().ends_with('.icon') {
		app_icon = app_icon[..app_icon.len - 5]
	}
	if app_icon == '' {
		app_icon = 'AppIcon'
	}
	return [
		xcrun_bin,
		'actool',
		icon_doc_abs,
		'--compile',
		out_resources_dir,
		'--output-format',
		'human-readable-text',
		'--notices',
		'--warnings',
		'--errors',
		'--app-icon',
		app_icon,
		'--include-all-app-icons',
		'--enable-on-demand-resources',
		'NO',
		'--development-region',
		'en',
		'--target-device',
		'mac',
		'--minimum-deployment-target',
		min_ver,
		'--platform',
		'macosx',
		'--output-partial-info-plist',
		partial_plist_path,
	]
}

// compile_macos_icon_composer compiles `c.icon_composer_path` (`.icon`
// document) into `out_resources_dir` via `xcrun actool` on macOS.
pub fn (c PackageConfig) compile_macos_icon_composer(source_dir string, out_resources_dir string, rel_prefix string) ![]string {
	if c.icon_composer_path.trim_space() == '' {
		return []string{}
	}
	icon_abs := os.join_path(source_dir, c.icon_composer_path)
	if !os.exists(icon_abs) {
		return error('bundle icon_composer_path "${icon_abs}" does not exist')
	}
	$if !macos {
		return []string{}
	}
	xcrun := os.find_abs_path_of_executable('xcrun') or {
		return MacosBuildError{
			message: 'xcrun not found on PATH; cannot compile .icon document via actool'
		}
	}
	os.mkdir_all(out_resources_dir)!
	partial_plist := os.join_path(out_resources_dir, '.actool-partial.plist')
	defer {
		os.rm(partial_plist) or {}
	}
	args := build_actool_args(xcrun, icon_abs, out_resources_dir, c.minimum_system_version,
		partial_plist)
	res := os.exec(args)
	if res.exit_code != 0 {
		return MacosBuildError{
			message: 'xcrun actool failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
	mut written := []string{}
	prefix := rel_prefix.trim_right('/')
	for fname in ['Assets.car', 'AppIcon.icns'] {
		p := os.join_path(out_resources_dir, fname)
		if os.is_file(p) {
			written << '${prefix}/${fname}'
		}
	}
	return written
}

// notarize_macos_artifact submits `artifact_path` to Apple notarization via
// `xcrun notarytool submit --wait` using a configured keychain profile.
pub fn notarize_macos_artifact(artifact_path string, keychain_profile string) ! {
	$if !macos {
		return MacosBuildError{
			message: 'notarytool requires macOS'
		}
	}
	if keychain_profile.trim_space() == '' {
		return MacosBuildError{
			message: 'notarytool keychain profile must not be empty'
		}
	}
	xcrun := os.find_abs_path_of_executable('xcrun') or {
		return MacosBuildError{
			message: 'xcrun not found on PATH'
		}
	}
	res := os.exec([xcrun, 'notarytool', 'submit', artifact_path, '--keychain-profile',
		keychain_profile, '--wait'])
	if res.exit_code != 0 {
		return MacosBuildError{
			message: 'notarytool submit failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
}

// build_macos_dmg materializes the `.app` bundle and creates a `.dmg` via
// `hdiutil create` on macOS.
pub fn (c PackageConfig) build_macos_dmg(source_dir string, out_dir string) !string {
	c.validate()!
	$if !macos {
		return MacosBuildError{
			message: 'building a .dmg requires macOS with hdiutil; this platform is not macOS'
		}
	}
	hdiutil := os.find_abs_path_of_executable('hdiutil') or {
		return MacosBuildError{
			message: 'hdiutil not found on PATH; cannot build .dmg'
		}
	}
	stage_dir := os.join_path(out_dir, 'dmg-stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	c.materialize_macos_bundle(source_dir, stage_dir)!
	app_path := os.join_path(stage_dir, '${macos_display_name(c.name)}.app')
	apps_link := os.join_path(stage_dir, 'Applications')
	if !os.exists(apps_link) {
		os.symlink('/Applications', apps_link) or {}
	}
	if c.dmg_background != '' {
		bg_src := resolve_bundle_source(source_dir, 'dmg_background', c.dmg_background)!
		bg_dir := os.join_path(stage_dir, '.background')
		os.mkdir_all(bg_dir)!
		os.cp(bg_src, os.join_path(bg_dir, base_name(c.dmg_background)))!
	}
	if c.dmg_files.len > 0 {
		stage_dmg_files(source_dir, stage_dir, c.dmg_files)!
	}
	sign_id := effective_macos_sign_identity('dmg', c.codesign_identity, c.adhoc_sign,
		false)
	if sign_id != '' {
		mut ent_path := ''
		if c.entitlements != '' {
			ent_path = resolve_bundle_source(source_dir, 'entitlements', c.entitlements)!
		}
		codesign_macos_bundle_inside_out(source_dir, app_path, sign_id, ent_path, c.external_bins,
			c.external_bin_entitlements)!
	}
	dmg_path := os.join_path(out_dir, c.macos_dmg_file_name()!)
	if os.exists(dmg_path) {
		os.rm(dmg_path)!
	}
	vol_name := macos_display_name(c.name)
	mut created_via_layout := false
	headless_env := os.getenv('CI') != '' || os.getenv('VULPI_DMG_HEADLESS') == '1'
	if !headless_env {
		if osascript := os.find_abs_path_of_executable('osascript') {
			rw_dmg := os.join_path(out_dir, 'rw-${os.getpid()}.dmg')
			if os.exists(rw_dmg) {
				os.rm(rw_dmg) or {}
			}
			rw_res := os.exec([hdiutil, 'create', '-volname', vol_name, '-srcfolder', stage_dir,
				'-ov', '-format', 'UDRW', rw_dmg])
			if rw_res.exit_code == 0 {
				defer {
					os.rm(rw_dmg) or {}
				}
				attach_res := os.exec([hdiutil, 'attach', '-readwrite', '-noverify', '-noautoopen',
					rw_dmg])
				if attach_res.exit_code == 0 {
					vol_path := '/Volumes/${vol_name}'
					layout_script := c.macos_dmg_layout_script(vol_name)!
					script_path := os.join_path(out_dir, 'dmg-layout-${os.getpid()}.applescript')
					if _ := os.write_file(script_path, layout_script) {
						_ = os.exec([osascript, script_path])
						os.rm(script_path) or {}
					}
					det_res := os.exec([hdiutil, 'detach', vol_path])
					if det_res.exit_code != 0 {
						_ = os.exec([hdiutil, 'detach', '-force', vol_path])
					}
				}
				conv_res := os.exec([hdiutil, 'convert', rw_dmg, '-format', 'UDZO', '-imagekey',
					'zlib-level=9', '-o', dmg_path])
				if conv_res.exit_code == 0 {
					created_via_layout = true
				} else if os.exists(dmg_path) {
					os.rm(dmg_path) or {}
				}
			}
		}
	}
	if !created_via_layout {
		ds_path := os.join_path(stage_dir, '.DS_Store')
		if !os.exists(ds_path) {
			ds_bytes := c.build_dmg_ds_store_bytes()!
			os.write_file_array(ds_path, ds_bytes)!
		}
		res := os.exec([hdiutil, 'create', '-volname', vol_name, '-srcfolder', stage_dir, '-ov',
			'-format', 'UDZO', dmg_path])
		if res.exit_code != 0 {
			if os.exists(dmg_path) {
				os.rm(dmg_path) or {}
			}
			return MacosBuildError{
				message: 'hdiutil create failed (exit ${res.exit_code}): ${res.output.trim_space()}'
			}
		}
	}
	if c.notarize_profile.trim_space() != '' {
		notarize_macos_artifact(dmg_path, c.notarize_profile)!
	}
	return dmg_path
}

// build_macos_pkg materializes the `.app` bundle and creates a `.pkg` installer
// via `pkgbuild` on macOS.
pub fn (c PackageConfig) build_macos_pkg(source_dir string, out_dir string) !string {
	c.validate()!
	$if !macos {
		return MacosBuildError{
			message: 'building a .pkg requires macOS with pkgbuild; this platform is not macOS'
		}
	}
	pkgbuild := os.find_abs_path_of_executable('pkgbuild') or {
		return MacosBuildError{
			message: 'pkgbuild not found on PATH; cannot build .pkg'
		}
	}
	stage_dir := os.join_path(out_dir, 'pkg-stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	c.materialize_macos_bundle(source_dir, stage_dir)!
	app_path := os.join_path(stage_dir, '${macos_display_name(c.name)}.app')
	sign_id := effective_macos_sign_identity('pkg', c.codesign_identity, c.adhoc_sign,
		false)
	if sign_id != '' {
		mut ent_path := ''
		if c.entitlements != '' {
			ent_path = resolve_bundle_source(source_dir, 'entitlements', c.entitlements)!
		}
		codesign_macos_bundle_inside_out(source_dir, app_path, sign_id, ent_path, c.external_bins,
			c.external_bin_entitlements)!
	}
	pkg_path := os.join_path(out_dir, c.macos_pkg_file_name()!)
	if os.exists(pkg_path) {
		os.rm(pkg_path)!
	}
	res := os.exec([pkgbuild, '--component', app_path, '--install-location', '/Applications',
		'--identifier', c.effective_bundle_id(), '--version', c.version, pkg_path])
	if res.exit_code != 0 {
		if os.exists(pkg_path) {
			os.rm(pkg_path) or {}
		}
		return MacosBuildError{
			message: 'pkgbuild failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
	return pkg_path
}

// macos_dmg_layout_script renders the AppleScript Finder layout specification
// configuring custom window dimensions, icon size, Applications shortcut position,
// and optional background image for `.dmg` packaging.
pub fn (c PackageConfig) macos_dmg_layout_script(vol_name string) !string {
	c.validate()!
	app_bundle := '${macos_display_name(c.name)}.app'
	w := if c.dmg_window_width > 0 { c.dmg_window_width } else { 640 }
	h := if c.dmg_window_height > 0 { c.dmg_window_height } else { 400 }
	icon_sz := if c.dmg_icon_size > 0 { c.dmg_icon_size } else { 96 }
	ax := if c.dmg_app_x > 0 { c.dmg_app_x } else { 180 }
	ay := if c.dmg_app_y > 0 { c.dmg_app_y } else { 200 }
	px := if c.dmg_applications_x > 0 { c.dmg_applications_x } else { 460 }
	py := if c.dmg_applications_y > 0 { c.dmg_applications_y } else { 200 }
	mut lines := [
		'tell application "Finder"',
		'  tell disk "${vol_name}"',
		'    open',
		'    set current view of container window to icon view',
		'    set toolbar visible of container window to false',
		'    set statusbar visible of container window to false',
		'    set the bounds of container window to {100, 100, ${100 + w}, ${100 + h}}',
		'    set viewOptions to the icon view options of container window',
		'    set icon size of viewOptions to ${icon_sz}',
		'    set position of item "${app_bundle}" of container window to {${ax}, ${ay}}',
		'    set position of item "Applications" of container window to {${px}, ${py}}',
	]
	if c.dmg_background != '' {
		bg := base_name(c.dmg_background)
		lines << '    set background picture of viewOptions to file ".background:${bg}"'
	}
	for df in c.dmg_files {
		if df.x > 0 || df.y > 0 {
			name := if df.dst != '' { df.dst } else { base_name(df.src) }
			lines << '    set position of item "${name}" of container window to {${df.x}, ${df.y}}'
		}
	}
	lines << '    close'
	lines << '  end tell'
	lines << 'end tell'
	return lines.join('\n') + '\n'
}

// stage_dmg_files validates and copies `dmg_files` entries into `stage_dir`.
pub fn stage_dmg_files(source_dir string, stage_dir string, files []DmgFileEntry) ![]string {
	mut entries := []ResourceEntry{cap: files.len}
	for df in files {
		dst := if df.dst != '' { df.dst } else { base_name(df.src) }
		entries << ResourceEntry{
			src: df.src
			dst: dst
		}
	}
	return stage_resources(source_dir, entries, stage_dir, '', 'macos', '')
}

// build_dmg_ds_store_bytes builds a minimal deterministic macOS `.DS_Store`
// (`Bud1` binary B-tree) recording icon locations (`Iloc`) for the app bundle,
// `Applications` alias, and `dmg_files` without requiring Finder or WindowServer.
pub fn (c PackageConfig) build_dmg_ds_store_bytes() ![]u8 {
	c.validate()!
	app_bundle := '${macos_display_name(c.name)}.app'
	ax := if c.dmg_app_x > 0 { c.dmg_app_x } else { 180 }
	ay := if c.dmg_app_y > 0 { c.dmg_app_y } else { 200 }
	px := if c.dmg_applications_x > 0 { c.dmg_applications_x } else { 460 }
	py := if c.dmg_applications_y > 0 { c.dmg_applications_y } else { 200 }

	mut records := [][]u8{}
	records << encode_ds_store_iloc_record(app_bundle, ax, ay)
	records << encode_ds_store_iloc_record('Applications', px, py)
	for df in c.dmg_files {
		if df.x > 0 || df.y > 0 {
			name := if df.dst != '' { df.dst } else { base_name(df.src) }
			records << encode_ds_store_iloc_record(name, df.x, df.y)
		}
	}

	// Build a single leaf B-tree node (block 2, 4096 bytes at file offset 4 + 0x3000).
	mut leaf := []u8{len: 4096, init: 0}
	ds_write_u32_be(mut leaf, 0, 0)
	ds_write_u32_be(mut leaf, 4, u32(records.len))
	mut lp := 8
	for rec in records {
		if lp + rec.len <= leaf.len {
			for i in 0 .. rec.len {
				leaf[lp + i] = rec[i]
			}
			lp += rec.len
		}
	}

	// B-tree header block (block 1, 4096 bytes at file offset 4 + 0x2000).
	mut btree_hdr := []u8{len: 4096, init: 0}
	ds_write_u32_be(mut btree_hdr, 0, 2)
	ds_write_u32_be(mut btree_hdr, 4, 0)
	ds_write_u32_be(mut btree_hdr, 8, u32(records.len))
	ds_write_u32_be(mut btree_hdr, 12, 1)
	ds_write_u32_be(mut btree_hdr, 16, 4096)

	// Allocator root block (block 0, 4096 bytes at file offset 4 + 0x1000).
	mut root_blk := []u8{len: 4096, init: 0}
	ds_write_u32_be(mut root_blk, 0, 3)
	ds_write_u32_be(mut root_blk, 4, 0)
	ds_write_u32_be(mut root_blk, 8, 0x0000100c)
	ds_write_u32_be(mut root_blk, 12, 0x0000200c)
	ds_write_u32_be(mut root_blk, 16, 0x0000300c)
	ds_write_u32_be(mut root_blk, 256 * 4 + 8, 1)
	root_blk[256 * 4 + 12] = 4
	root_blk[256 * 4 + 13] = `D`
	root_blk[256 * 4 + 14] = `S`
	root_blk[256 * 4 + 15] = `D`
	root_blk[256 * 4 + 16] = `B`
	ds_write_u32_be(mut root_blk, 256 * 4 + 17, 1)

	mut out := []u8{len: 4 + 4 * 4096, init: 0}
	ds_write_u32_be(mut out, 0, 1)
	out[4] = `B`
	out[5] = `u`
	out[6] = `d`
	out[7] = `1`
	ds_write_u32_be(mut out, 8, 0x1000)
	ds_write_u32_be(mut out, 12, 0x1000)
	ds_write_u32_be(mut out, 16, 0x1000)
	for i in 0 .. 4096 {
		out[4 + 0x1000 + i] = root_blk[i]
		out[4 + 0x2000 + i] = btree_hdr[i]
		out[4 + 0x3000 + i] = leaf[i]
	}
	return out
}

fn ds_write_u32_be(mut buf []u8, offset int, val u32) {
	if offset + 4 > buf.len {
		return
	}
	buf[offset] = u8((val >> 24) & 0xff)
	buf[offset + 1] = u8((val >> 16) & 0xff)
	buf[offset + 2] = u8((val >> 8) & 0xff)
	buf[offset + 3] = u8(val & 0xff)
}

fn encode_ds_store_iloc_record(name string, x int, y int) []u8 {
	runes := name.runes()
	mut rec := []u8{}
	mut hdr := []u8{len: 4}
	ds_write_u32_be(mut hdr, 0, u32(runes.len))
	rec << hdr
	for r in runes {
		cp := u32(r)
		rec << u8((cp >> 8) & 0xff)
		rec << u8(cp & 0xff)
	}
	rec << 'Ilocblob'.bytes()
	mut payload := []u8{len: 20}
	ds_write_u32_be(mut payload, 0, 16)
	ds_write_u32_be(mut payload, 4, u32(x))
	ds_write_u32_be(mut payload, 8, u32(y))
	ds_write_u32_be(mut payload, 12, 0xffffffff)
	ds_write_u32_be(mut payload, 16, 0)
	rec << payload
	return rec
}
