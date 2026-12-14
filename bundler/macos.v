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

// build_codesign_args builds the `codesign` argv for signing `app_path`.
// Ad-hoc signing (`identity == '-'`) omits `--options runtime` unless an
// explicit certificate identity is used, while still attaching `--entitlements`
// when provided.
pub fn build_codesign_args(codesign_bin string, app_path string, identity string, entitlements_path string) ![]string {
	id := identity.trim_space()
	if id == '' {
		return MacosBuildError{
			message: 'codesign identity must not be empty'
		}
	}
	mut args := [codesign_bin, '--force', '--deep']
	if id != '-' {
		args << '--options'
		args << 'runtime'
	}
	args << '--sign'
	args << id
	if entitlements_path.trim_space() != '' {
		args << '--entitlements'
		args << entitlements_path.trim_space()
	}
	args << app_path
	return args
}

// codesign_macos_bundle signs `app_path` using `codesign` when an identity
// is provided (or ad-hoc `-` when `identity` is `'-'`).
pub fn codesign_macos_bundle(app_path string, identity string, entitlements_path string) ! {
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
	args := build_codesign_args(tool, app_path, identity, entitlements_path)!
	res := os.exec(args)
	if res.exit_code != 0 {
		return MacosBuildError{
			message: 'codesign failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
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
	sign_id := if c.codesign_identity.trim_space() != '' {
		c.codesign_identity.trim_space()
	} else if c.adhoc_sign {
		'-'
	} else {
		''
	}
	if sign_id != '' {
		mut ent_path := ''
		if c.entitlements != '' {
			ent_path = resolve_bundle_source(source_dir, 'entitlements', c.entitlements)!
		}
		codesign_macos_bundle(app_path, sign_id, ent_path)!
	}
	dmg_path := os.join_path(out_dir, c.macos_dmg_file_name()!)
	if os.exists(dmg_path) {
		os.rm(dmg_path)!
	}
	vol_name := macos_display_name(c.name)
	mut created_via_layout := false
	if osascript := os.find_abs_path_of_executable('osascript') {
		rw_dmg := os.join_path(out_dir, 'rw-${os.getpid()}.dmg')
		if os.exists(rw_dmg) {
			os.rm(rw_dmg) or {}
		}
		rw_res := os.exec([hdiutil, 'create', '-volname', vol_name, '-srcfolder', stage_dir, '-ov',
			'-format', 'UDRW', rw_dmg])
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
					// Best-effort Finder layout: headless/CI macOS runners may lack an interactive WindowServer.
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
	if !created_via_layout {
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
	sign_id := if c.codesign_identity.trim_space() != '' {
		c.codesign_identity.trim_space()
	} else if c.adhoc_sign {
		'-'
	} else {
		''
	}
	if sign_id != '' {
		mut ent_path := ''
		if c.entitlements != '' {
			ent_path = resolve_bundle_source(source_dir, 'entitlements', c.entitlements)!
		}
		codesign_macos_bundle(app_path, sign_id, ent_path)!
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
	lines << '    close'
	lines << '  end tell'
	lines << 'end tell'
	return lines.join('\n') + '\n'
}
