module main

import os
import strings
import vulpi.bundler

// Check is one doctor check result.
pub struct Check {
pub:
	// name is the identifier-safe check name.
	name string
	// ok reports whether the check passed.
	ok bool
	// detail is a short human-readable observation.
	detail string
	// optional marks tooling that is advisory rather than required for core builds.
	optional bool
}

// json_escape escapes a string for inclusion in a JSON string value.
pub fn json_escape(s string) string {
	mut out := strings.new_builder(s.len)
	for c in s.runes() {
		match c {
			`"` { out.write_string('\\"') }
			`\\` { out.write_string('\\\\') }
			`\n` { out.write_string('\\n') }
			`\r` { out.write_string('\\r') }
			`\t` { out.write_string('\\t') }
			else { out.write_string(c.str()) }
		}
	}
	return out.str()
}

// run_command runs a command through os.exec and returns its first line.
fn run_command(args []string) (bool, string) {
	result := os.exec(args)
	detail := result.output.trim_space().split('\n')[0].trim_space()
	return result.exit_code == 0, detail
}

// check_tool probes `tool` on `PATH` and optionally runs `version_args`.
fn check_tool(name string, tool string, version_args []string, optional bool) Check {
	path := os.find_abs_path_of_executable(tool) or {
		return Check{
			name:     name
			ok:       false
			detail:   '${tool} not found on PATH'
			optional: optional
		}
	}
	if version_args.len == 0 {
		return Check{
			name:     name
			ok:       true
			detail:   path
			optional: optional
		}
	}
	mut cmd := [path]
	cmd << version_args
	ok, detail := run_command(cmd)
	return Check{
		name:     name
		ok:       ok
		detail:   if detail != '' { detail } else { path }
		optional: optional
	}
}

// resolve_linux_display_backend resolves the effective Linux display backend
// from `XDG_SESSION_TYPE`, `GDK_BACKEND`, `WAYLAND_DISPLAY`, and `DISPLAY`
// without pulling GTK/WebKitGTK C headers into the standalone CLI binary.
fn resolve_linux_display_backend(session_type string, gdk_backend string, wayland_display string, display string) string {
	st := session_type.trim_space().to_lower()
	gdk := gdk_backend.trim_space().to_lower()
	has_wayland := wayland_display.trim_space() != ''
	has_x11 := display.trim_space() != ''
	if gdk == 'x11' && has_x11 {
		if has_wayland || st == 'wayland' {
			return 'xwayland'
		}
		return 'x11'
	}
	if gdk == 'wayland' && has_wayland {
		return 'wayland'
	}
	if has_wayland {
		return 'wayland'
	}
	if has_x11 {
		if st == 'wayland' {
			return 'xwayland'
		}
		return 'x11'
	}
	return 'unknown'
}

// linux_display_check_from_env evaluates Wayland and X11 display availability
// from explicit session environment values.
pub fn linux_display_check_from_env(session_type string, gdk_backend string, wayland_display string, display string) Check {
	backend := resolve_linux_display_backend(session_type, gdk_backend, wayland_display,
		display)
	has_wl := wayland_display.trim_space() != ''
	has_x11 := display.trim_space() != ''
	if has_wl || has_x11 {
		mut parts := []string{}
		parts << 'backend=${backend}'
		if has_wl {
			parts << 'WAYLAND_DISPLAY=${wayland_display.trim_space()}'
		}
		if has_x11 {
			parts << 'DISPLAY=${display.trim_space()}'
		}
		if session_type.trim_space() != '' {
			parts << 'XDG_SESSION_TYPE=${session_type.trim_space()}'
		}
		if gdk_backend.trim_space() != '' {
			parts << 'GDK_BACKEND=${gdk_backend.trim_space()}'
		}
		return Check{
			name:   'display'
			ok:     true
			detail: parts.join(' ')
		}
	}
	return Check{
		name:   'display'
		ok:     false
		detail: 'neither WAYLAND_DISPLAY nor DISPLAY is set'
	}
}

// run_doctor runs every doctor check for the default desktop target and
// returns the results in order.
pub fn run_doctor() []Check {
	return run_doctor_for_target('')
}

// run_doctor_for_project runs doctor checks tailored to `project_dir` and
// `target`. For desktop-only projects (where `vulpi.config.json` exists with
// no `mobile` block and `target` is empty), mobile/Android/javac checks are
// skipped (`CLI-10`).
pub fn run_doctor_for_project(project_dir string, target string) []Check {
	mut eff_target := target
	if eff_target == '' && project_dir != '' {
		abs_dir := os.abs_path(project_dir)
		if cfg := load_project_config(abs_dir) {
			if cfg.has_config_file && !cfg.has_mobile_config {
				eff_target = 'desktop-only'
			}
		}
	}
	mut checks := run_doctor_for_target(eff_target)
	checks << vulpi_module_version_check(project_dir)
	return checks
}

// vulpi_module_version_check verifies presence, version, and content hash/commit
// of the active `vulpi` V module against the CLI build (`#222`, `CLI-3`).
pub fn vulpi_module_version_check(project_dir string) Check {
	rep := verify_toolchain_and_module(project_dir,
		v_version_override: 'V ${tested_v_version} ${tested_v_short_commit}'
	)
	if rep.module_missing {
		return Check{
			name:     'vulpi_module_version'
			ok:       false
			detail:   'missing: no active vulpi module found in VMODULES or ~/.vmodules/vulpi (CLI ${cli_version}; run `v install --git https://github.com/vulpi-apps/vulpi`)'
			optional: true
		}
	}
	if rep.module_version == '' {
		return Check{
			name:     'vulpi_module_version'
			ok:       false
			detail:   'active module at ${rep.module_root} has no version field (CLI ${cli_version})'
			optional: true
		}
	}
	if rep.module_version_mismatch {
		return Check{
			name:     'vulpi_module_version'
			ok:       false
			detail:   'mismatch: CLI is ${cli_version}, active module at ${rep.module_root} is ${rep.module_version} (run `v install --git https://github.com/vulpi-apps/vulpi`)'
			optional: true
		}
	}
	if rep.module_fingerprint_mismatch {
		commit_info := if rep.module_commit != '' {
			', commit ${short_hash(rep.module_commit)}'
		} else {
			''
		}
		return Check{
			name:     'vulpi_module_version'
			ok:       false
			detail:   'content hash mismatch at ${rep.module_root} (${rep.module_version}${commit_info}, hash ${short_hash(rep.module_fingerprint)} != CLI ${short_hash(rep.expected_fingerprint)}; reinstall vulpi or pass --allow-version-mismatch)'
			optional: true
		}
	}
	fp_note := if rep.module_fingerprint != '' {
		', hash ${short_hash(rep.module_fingerprint)}'
	} else {
		''
	}
	return Check{
		name:     'vulpi_module_version'
		ok:       true
		detail:   '${rep.module_version} matches CLI (${rep.module_root}${fp_note})'
		optional: true
	}
}

// check_tcc_and_libgc_from_v_exe checks whether V's bundled `tcc` compiler is
// present (V-5); when absent, non-`-prod` builds require `-d use_bundled_libgc`.
pub fn check_tcc_and_libgc_from_v_exe(v_exe string) Check {
	if v_exe != '' {
		v_real := os.real_path(v_exe)
		v_root := os.dir(v_real)
		tcc_name := $if windows { 'tcc.exe' } $else { 'tcc' }
		tcc_bin := os.join_path(v_root, 'thirdparty', 'tcc', tcc_name)
		if os.is_file(tcc_bin) {
			return Check{
				name:     'v_tcc_libgc'
				ok:       true
				detail:   'bundled tcc present (${tcc_bin})'
				optional: true
			}
		}
	}
	if tcc_path := os.find_abs_path_of_executable('tcc') {
		return Check{
			name:     'v_tcc_libgc'
			ok:       true
			detail:   'tcc found on PATH (${tcc_path})'
			optional: true
		}
	}
	return Check{
		name:     'v_tcc_libgc'
		ok:       false
		detail:   'bundled tcc not found; non-`-prod` builds may require `-d use_bundled_libgc` (V-5)'
		optional: true
	}
}

// run_doctor_for_target runs doctor checks tailored to `target` (`''`,
// `'desktop'`, `'desktop-only'`, `'linux'`, `'macos'`, `'windows'`,
// `'android'`, `'ios'`, or `'ios-sim'`). When targeting mobile (`android`,
// `ios`, `ios-sim`), desktop GUI checks (`gtk+-3.0`, `webkit2gtk-4.1`, `display`)
// are marked `optional: true` so headless mobile CI runners pass cleanly.
pub fn run_doctor_for_target(target string) []Check {
	is_mobile := target in ['android', 'ios', 'ios-sim']
	mut checks := []Check{}
	v_ok, v_detail := run_command(['v', 'version'])
	v_parsed := parse_v_version_output(v_detail)
	v_matches := v_version_matches_tested(v_parsed)
	checks << Check{
		name:   'v_version'
		ok:     v_ok
		detail: if v_ok && v_matches {
			'${v_detail} (matches tested V ${tested_v_version} ${tested_v_short_commit})'
		} else if v_ok {
			'${v_detail} (tested compiler is V ${tested_v_version} ${tested_v_short_commit})'
		} else {
			v_detail
		}
	}
	checks << Check{
		name:     'v_toolchain_match'
		ok:       v_ok && v_matches
		detail:   if v_ok && v_matches {
			'exact match: V ${tested_v_version} ${tested_v_short_commit}'
		} else if v_ok {
			'mismatch: found "${v_detail}", tested is V ${tested_v_version} ${tested_v_short_commit} (use --locked in CI to enforce)'
		} else {
			'v compiler not available'
		}
		optional: true
	}
	v_exe := os.find_abs_path_of_executable('v') or { '' }
	checks << check_tcc_and_libgc_from_v_exe(v_exe)
	$if linux {
		gtk_ok, gtk_detail := run_command(['pkg-config', '--modversion', 'gtk+-3.0'])
		checks << Check{
			name:     'pkg_config_gtk_3_0'
			ok:       gtk_ok
			detail:   if gtk_ok {
				'gtk+-3.0 ${gtk_detail}'
			} else {
				'gtk+-3.0 not found by pkg-config'
			}
			optional: is_mobile
		}
		webkit_ok, webkit_detail := run_command(['pkg-config', '--modversion', 'webkit2gtk-4.1'])
		checks << Check{
			name:     'pkg_config_webkit2gtk_4_1'
			ok:       webkit_ok
			detail:   if webkit_ok {
				'webkit2gtk-4.1 ${webkit_detail}'
			} else {
				'webkit2gtk-4.1 not found by pkg-config'
			}
			optional: is_mobile
		}
		session_type := os.getenv('XDG_SESSION_TYPE').trim_space().to_lower()
		gdk_backend := os.getenv('GDK_BACKEND').trim_space().to_lower()
		wayland_display := os.getenv('WAYLAND_DISPLAY').trim_space()
		display := os.getenv('DISPLAY').trim_space()
		disp_chk := linux_display_check_from_env(session_type, gdk_backend, wayland_display,
			display)
		checks << Check{
			name:     disp_chk.name
			ok:       disp_chk.ok
			detail:   disp_chk.detail
			optional: is_mobile
		}
		checks << Check{
			name:     'session_env'
			ok:       true
			detail:   'XDG_SESSION_TYPE=${session_type} GDK_BACKEND=${gdk_backend}'
			optional: true
		}
		checks << check_tool('dpkg_deb', 'dpkg-deb', ['--version'], true)
		checks << check_tool('rpmbuild', 'rpmbuild', ['--version'], true)
		checks << check_tool('appimagetool', 'appimagetool', ['--version'], true)
	} $else $if darwin {
		checks << check_tool('xcodebuild', 'xcodebuild', ['-version'], target == 'android')
		checks << check_tool('codesign', 'codesign', ['--help'], true)
		checks << check_tool('hdiutil', 'hdiutil', ['info'], true)
		checks << check_tool('pkgbuild', 'pkgbuild', ['--version'], true)
	} $else $if windows {
		checks << check_tool('gxx', 'g++', ['--version'], is_mobile)
		vulpi_root := find_vulpi_module_root(os.getwd())
		wv2 := inspect_webview2_cache(webview2_cache_dir(), vulpi_root)
		has_header := os.is_file(os.join_path(wv2.include_dir, 'WebView2.h'))
		has_dll := os.is_file(wv2.loader_dll)
		checks << Check{
			name:     'webview2_sdk'
			ok:       has_header && has_dll
			detail:   if has_header && has_dll {
				'cached ${webview2_sdk_version} at ${wv2.cache_root}'
			} else {
				'WebView2 ${webview2_sdk_version} not yet cached (auto-fetched on build at ${wv2.cache_root})'
			}
			optional: true
		}
		checks << check_tool('makensis', 'makensis', ['-VERSION'], true)
	}
	checks << check_tool('node', 'node', ['--version'], true)
	checks << check_tool('npm', 'npm', ['--version'], true)
	checks << mobile_doctor_checks_for_target(target)
	return checks
}

// mobile_doctor_checks_for_target probes Android and/or iOS mobile SDK toolchains
// tailored to `target` (`'android'`, `'ios'`, `'ios-sim'`, or all when desktop/empty).
pub fn mobile_doctor_checks_for_target(target string) []Check {
	mut out := []Check{}
	if target == 'desktop-only' {
		return out
	}
	want_android := target in ['', 'desktop', 'android']
	want_ios := target in ['', 'desktop', 'ios', 'ios-sim']
	if want_android {
		tc := bundler.discover_android_toolchain(34) or { bundler.AndroidToolchain{} }
		out << Check{
			name:     'android_sdk'
			ok:       tc.sdk_root != ''
			detail:   if tc.sdk_root != '' {
				tc.sdk_root
			} else {
				'ANDROID_SDK_ROOT / ANDROID_HOME not found'
			}
			optional: true
		}
		out << Check{
			name:     'android_ndk'
			ok:       tc.ndk_root != ''
			detail:   if tc.ndk_root != '' { tc.ndk_root } else { 'ANDROID_NDK_ROOT not found' }
			optional: true
		}
		out << if tc.aapt2 != '' {
			Check{
				name:     'aapt2'
				ok:       true
				detail:   tc.aapt2
				optional: true
			}
		} else {
			check_tool('aapt2', 'aapt2', ['version'], true)
		}
		out << if tc.apksigner != '' {
			Check{
				name:     'apksigner'
				ok:       true
				detail:   tc.apksigner
				optional: true
			}
		} else {
			check_tool('apksigner', 'apksigner', ['version'], true)
		}
		adb_chk := if tc.adb != '' {
			Check{
				name:     'adb'
				ok:       true
				detail:   tc.adb
				optional: true
			}
		} else {
			check_tool('adb', 'adb', ['version'], true)
		}
		out << adb_chk
		if adb_chk.ok {
			adb_bin := if tc.adb != '' { tc.adb } else { 'adb' }
			dev_ok, dev_out := run_command([adb_bin, 'devices'])
			mut ready := 0
			if dev_ok {
				for line in dev_out.split('\n') {
					tr := line.trim_space()
					if tr != '' && !tr.starts_with('List of devices')
						&& (tr.ends_with('\tdevice') || tr.ends_with(' device')) {
						ready++
					}
				}
			}
			out << Check{
				name:     'android_devices'
				ok:       ready > 0
				detail:   if ready > 0 {
					'${ready} connected device(s)/emulator(s)'
				} else {
					'no connected adb devices'
				}
				optional: true
			}
		} else {
			out << Check{
				name:     'android_devices'
				ok:       false
				detail:   'adb unavailable'
				optional: true
			}
		}
		out << check_tool('javac', 'javac', ['-version'], true)
	}

	if want_ios {
		$if darwin {
			ios_ok, ios_detail := run_command(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'])
			out << Check{
				name:     'ios_sdk'
				ok:       ios_ok
				detail:   if ios_ok { ios_detail } else { 'iphoneos SDK not found via xcrun' }
				optional: true
			}
			sim_ok, sim_detail := run_command(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'])
			out << Check{
				name:     'ios_sim_sdk'
				ok:       sim_ok
				detail:   if sim_ok {
					sim_detail
				} else {
					'iphonesimulator SDK not found via xcrun'
				}
				optional: true
			}
			simctl_ok, _ := run_command(['xcrun', 'simctl', 'help'])
			out << Check{
				name:     'simctl'
				ok:       simctl_ok
				detail:   if simctl_ok {
					'xcrun simctl available'
				} else {
					'xcrun simctl unavailable'
				}
				optional: true
			}
		} $else {
			if target in ['ios', 'ios-sim'] {
				out << Check{
					name:     'ios_host_os'
					ok:       false
					detail:   'iOS SDK and xcrun simctl require a macOS host'
					optional: true
				}
			}
		}
	}
	return out
}

// mobile_target_ready returns true when the minimum toolchain checks for a
// mobile `target` (`android`, `ios`, `ios-sim`) all report `ok`.
pub fn mobile_target_ready(target string, checks []Check) bool {
	required_names := match target {
		'android' { ['v_version', 'android_sdk', 'android_ndk', 'aapt2', 'javac'] }
		'ios' { ['v_version', 'ios_sdk', 'xcodebuild'] }
		'ios-sim' { ['v_version', 'ios_sim_sdk', 'simctl'] }
		else { return doctor_ok(checks) }
	}
	for req in required_names {
		mut found := false
		for c in checks {
			if c.name == req && c.ok {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

// doctor_ok reports whether every required check passed.
pub fn doctor_ok(checks []Check) bool {
	for check in checks {
		if !check.optional && !check.ok {
			return false
		}
	}
	return true
}

// doctor_json renders doctor checks as a JSON object.
pub fn doctor_json(checks []Check) string {
	mut parts := []string{}
	for check in checks {
		parts << '{"name":"${json_escape(check.name)}","ok":${check.ok},"optional":${check.optional},"detail":"${json_escape(check.detail)}"}'
	}
	return '{"command":"doctor","ok":${doctor_ok(checks)},"checks":[${parts.join(',')}]}'
}

// doctor_json_for_target renders doctor checks with target and readiness metadata.
pub fn doctor_json_for_target(target string, checks []Check) string {
	if target.trim_space() == '' {
		return doctor_json(checks)
	}
	mut parts := []string{}
	for check in checks {
		parts << '{"name":"${json_escape(check.name)}","ok":${check.ok},"optional":${check.optional},"detail":"${json_escape(check.detail)}"}'
	}
	ready := mobile_target_ready(target, checks)
	return '{"command":"doctor","target":"${json_escape(target)}","ok":${doctor_ok(checks)},"ready":${ready},"checks":[${parts.join(',')}]}'
}

// doctor_text renders doctor checks as plain text.
pub fn doctor_text(checks []Check) string {
	mut out := 'vulpi doctor\n'
	for check in checks {
		status := if check.ok {
			'ok'
		} else if check.optional {
			'WARN'
		} else {
			'FAIL'
		}
		out += '  [${status}] ${check.name}: ${check.detail}\n'
	}
	out += if doctor_ok(checks) { 'result: ok\n' } else { 'result: FAIL\n' }
	return out
}
