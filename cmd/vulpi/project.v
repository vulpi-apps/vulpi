module main

import net
import net.urllib
import os
import time
import vulpi.bundler

// BuildPlan is the pure, testable plan for the build command.
pub struct BuildPlan {
pub:
	// command is the subcommand name, always build.
	command string = 'build'
	// project_dir is the absolute project directory.
	project_dir string
	// project_name is the identifier-safe project name from v.mod/config.
	project_name string
	// entry is the V entry target passed to `v` (e.g. `.` or `src-vulpi/main.v`).
	entry string = '.'
	// profile is `'release'` or `'dev'`.
	profile string = 'release'
	// target is the optional cross-compile OS (`linux`, `macos`, `windows`, `android`, `ios`, `ios-sim`).
	target string
	// output is the binary path relative to project_dir.
	output string
	// build_cmd is the argv array executed in project_dir via os.exec.
	build_cmd []string
	// skip_frontend_build skips beforeBuildCommand and writes an empty assets stub when true (`vulpi dev` with `devUrl`).
	skip_frontend_build bool
}

// DevPlan is the pure, testable plan for the dev command.
pub struct DevPlan {
pub:
	// command is the subcommand name, always dev.
	command string = 'dev'
	// project_dir is the absolute project directory.
	project_dir string
	// project_name is the identifier-safe project name from v.mod/config.
	project_name string
	// entry is the V entry target passed to `v`.
	entry string = '.'
	// dev_url is the optional frontend HMR dev-server URL.
	dev_url string
	// devtools enables webview developer tools when true.
	devtools bool
	// once exits on initial build failure instead of entering the watch retry loop.
	once bool
	// output is the binary path relative to project_dir.
	output string
	// build_cmd is the argv array executed first, in project_dir.
	build_cmd []string
	// run_cmd is the argv array executed after a successful build.
	run_cmd []string
	// before_dev_cmd is the optional frontend dev-server command (`build.beforeDevCommand`).
	before_dev_cmd string
	// before_dev_cmds holds normalized command strings/args for `beforeDevCommand`.
	before_dev_cmds []string
	// dev_stop_timeout_ms sets graceful stop wait before SIGKILL (default 3000).
	dev_stop_timeout_ms int = 3000
	// dev_url_ready_timeout_ms sets how long `vulpi dev` waits for `devUrl` to accept connections (default 30000).
	dev_url_ready_timeout_ms int = 30000
	// watch_paths lists extra relative paths watched by `vulpi dev`.
	watch_paths []string
	// watch_ignore lists relative path prefixes ignored by `vulpi dev`.
	watch_ignore []string
}

// CheckPlan is the pure, testable plan for the check command.
pub struct CheckPlan {
pub:
	// command is the subcommand name, always check.
	command string = 'check'
	// project_dir is the absolute project directory.
	project_dir string
	// project_name is the identifier-safe project name from v.mod/config.
	project_name string
	// fmt_cmd is the argv array that verifies formatting.
	fmt_cmd []string
	// test_cmd is the argv array that runs project tests.
	test_cmd []string
}

// host_is_windows reports whether the CLI was compiled for Windows.
pub fn host_is_windows() bool {
	$if windows {
		return true
	}
	return false
}

// host_os_name returns the normalized host OS name (`linux`, `macos`, or `windows`).
pub fn host_os_name() string {
	$if windows {
		return 'windows'
	} $else $if macos {
		return 'macos'
	}
	return 'linux'
}

// host_arch_name returns the normalized host CPU architecture (`x86_64` or `arm64`).
pub fn host_arch_name() string {
	$if arm64 {
		return 'arm64'
	}
	return 'x86_64'
}

// parse_target_triple parses `--target` into `(os_name, arch_name)`.
pub fn parse_target_triple(target string) !(string, string) {
	t := target.trim_space().to_lower()
	match t {
		'' { return '', '' }
		'linux', 'macos', 'windows', 'android', 'ios', 'ios-sim' { return t, '' }
		'linux-x86_64' { return 'linux', 'x86_64' }
		'linux-arm64' { return 'linux', 'arm64' }
		'darwin-x86_64' { return 'macos', 'x86_64' }
		'darwin-arm64' { return 'macos', 'arm64' }
		'macos-universal', 'darwin-universal', 'universal-apple-darwin' {
			return 'macos', 'universal'
		}
		'windows-x86_64' { return 'windows', 'x86_64' }
		'windows-arm64' { return 'windows', 'arm64' }
		else {
			return error('unknown target OS: ${target} (want linux, macos, windows, linux-x86_64, linux-arm64, darwin-x86_64, darwin-arm64, macos-universal, windows-x86_64, windows-arm64, android, ios, or ios-sim)')
		}
	}
}

// is_macos_universal_target reports whether `target` selects a universal
// (`arm64` + `x86_64`) macOS binary build.
pub fn is_macos_universal_target(target string) bool {
	tos, tarch := parse_target_triple(target) or { return false }
	return tos == 'macos' && tarch == 'universal'
}

// make_macos_universal_slice_plans returns the `(arm64_plan, x86_64_plan)`
// build plans required to produce a universal macOS binary merged via `lipo`.
pub fn make_macos_universal_slice_plans(project_dir string, project_name string, entry string, profile string, cc string, cfg VulpiProjectConfig) !(BuildPlan, BuildPlan) {
	norm_profile := if profile == '' {
		'release'
	} else if profile in ['dev', 'debug'] {
		'dev'
	} else {
		'release'
	}
	slice_root := if norm_profile == 'dev' {
		'target/debug/slices'
	} else {
		'target/release/slices'
	}
	mut arm_plan := make_build_plan_with_config(project_dir, project_name, entry, norm_profile,
		'darwin-arm64', false, cc, cfg)!
	mut x64_plan := make_build_plan_with_config(project_dir, project_name, entry, norm_profile,
		'darwin-x86_64', false, cc, cfg)!
	arm_out := '${slice_root}/arm64/${project_name}'
	x64_out := '${slice_root}/x86_64/${project_name}'
	arm_cmd := replace_build_output_flag(arm_plan.build_cmd, arm_out)
	x64_cmd := replace_build_output_flag(x64_plan.build_cmd, x64_out)
	return BuildPlan{
		...arm_plan
		output:    arm_out
		build_cmd: arm_cmd
	}, BuildPlan{
		...x64_plan
		output:    x64_out
		build_cmd: x64_cmd
	}
}

fn replace_build_output_flag(cmd []string, new_out string) []string {
	mut out := cmd.clone()
	for i in 0 .. out.len - 1 {
		if out[i] == '-o' {
			out[i + 1] = new_out
			break
		}
	}
	return out
}

// validate_target_host_compatibility checks whether desktop `target` can be
// compiled on `(host_os, host_arch)` and returns an actionable diagnostic when not.
pub fn validate_target_host_compatibility(target string, host_os string, host_arch string) ! {
	if target.trim_space() == '' || target in ['android', 'ios', 'ios-sim'] {
		return
	}
	tos, tarch := parse_target_triple(target)!
	if tos != host_os {
		return error('cannot compile desktop target "${target}" on ${host_os}/${host_arch} host (cross-OS desktop builds require a native ${tos} runner)')
	}
	if tarch != '' && tarch != host_arch && tos != 'macos' {
		return error('cannot compile desktop target "${target}" on ${host_os}/${host_arch} host (cross-architecture ${tos} builds require a native ${tos}-${tarch} runner or matching cross-toolchain)')
	}
}

// check_vulpi_module_version verifies that an active `vulpi` V module exists
// and matches `cli_version` (and emits content-hash drift warnings), failing
// unless `allow_mismatch` or `VULPI_ALLOW_TOOLCHAIN_MISMATCH=1` is set.
pub fn check_vulpi_module_version(project_dir string, allow_mismatch bool) ! {
	enforce_toolchain_and_module(project_dir, false, allow_mismatch)!
}

// platform_binary_output computes the relative output binary path for
// `project_name`, `profile`, and `is_windows`.
pub fn platform_binary_output(project_name string, profile string, is_windows bool) string {
	dir := if profile == 'dev' || profile == 'debug' { 'target/debug' } else { 'target/release' }
	suffix := if is_windows { '.exe' } else { '' }
	return '${dir}/${project_name}${suffix}'
}

// parse_vmod_name extracts the name value from v.mod content.
pub fn parse_vmod_name(content string) string {
	for line in content.split('\n') {
		trimmed := line.trim_space()
		if !trimmed.starts_with('name:') {
			continue
		}
		rest := trimmed['name:'.len..].trim_space()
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

// sanitize_project_name converts a value to an identifier-safe name.
pub fn sanitize_project_name(value string) string {
	mut out := ''
	for c in value.runes() {
		if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`)
			|| c == `_` {
			out += c.str()
		} else {
			out += '_'
		}
	}
	if out == '' {
		return 'app'
	}
	if out[0] >= `0` && out[0] <= `9` {
		return 'app_${out}'
	}
	return out
}

// project_name_from resolves a project name from v.mod content and dir.
pub fn project_name_from(vmod_content string, project_dir string) string {
	raw := parse_vmod_name(vmod_content)
	if raw != '' {
		parts := raw.split('.')
		return sanitize_project_name(parts[parts.len - 1])
	}
	return sanitize_project_name(os.base(project_dir.trim_right('/')))
}

// make_build_plan builds a BuildPlan without touching the filesystem.
pub fn make_build_plan(project_dir string, project_name string) BuildPlan {
	return make_build_plan_with_options(project_dir, project_name, '.', '', '', host_is_windows()) or {
		output := platform_binary_output(project_name, 'release', host_is_windows())
		BuildPlan{
			project_dir:  project_dir
			project_name: project_name
			output:       output
			build_cmd:    ['v', '-prod', '-d', 'vulpi_release', '-o', output, '.']
		}
	}
}

// make_build_plan_with_options constructs a `BuildPlan` with explicit
// `entry`, `profile` (`''`, `'dev'`, `'release'`), `target`, and `is_windows`.
pub fn make_build_plan_with_options(project_dir string, project_name string, entry string, profile string, target string, is_windows bool) !BuildPlan {
	return make_build_plan_with_cc(project_dir, project_name, entry, profile, target,
		is_windows, '')
}

// v_compile_target normalizes `resolved_entry` into the package directory or
// target passed to `v` (e.g. `'src-vulpi/main.v'` -> `'src-vulpi'`), while
// keeping `BuildPlan.entry` intact for asset codegen (`vulpi_assets_gen.v`).
pub fn v_compile_target(resolved_entry string) string {
	trimmed := resolved_entry.trim_space()
	if trimmed == '' || trimmed == '.' || trimmed == 'main.v' {
		return '.'
	}
	if trimmed.ends_with('/main.v') {
		dir := trimmed[..trimmed.len - '/main.v'.len].trim_right('/')
		return if dir == '' { '.' } else { dir }
	}
	if trimmed.ends_with('\\main.v') {
		dir := trimmed[..trimmed.len - '\\main.v'.len].trim_right('\\')
		return if dir == '' { '.' } else { dir }
	}
	return trimmed
}

// make_mobile_build_plan constructs a `BuildPlan` for `android`, `ios`, or `ios-sim`.
pub fn make_mobile_build_plan(project_dir string, project_name string, entry string, profile string, target string) !BuildPlan {
	return make_mobile_build_plan_with_version(project_dir, project_name, entry, profile,
		target, '0.1.0')
}

// make_mobile_build_plan_with_version constructs a mobile `BuildPlan` with an explicit `version`.
pub fn make_mobile_build_plan_with_version(project_dir string, project_name string, entry string, profile string, target string, version string) !BuildPlan {
	norm_profile := if profile == '' {
		'release'
	} else if profile in ['dev', 'debug'] {
		'dev'
	} else if profile == 'release' {
		'release'
	} else {
		return error('unknown build profile: ${profile} (want dev or release)')
	}
	if target !in ['android', 'ios', 'ios-sim'] {
		return error('unknown mobile target: ${target} (want android, ios, or ios-sim)')
	}
	resolved_entry := if entry.trim_space() == '' || entry.trim_space() == 'main.v' {
		'.'
	} else {
		entry.trim_space()
	}
	v_target := v_compile_target(resolved_entry)
	lower_name := project_name.to_lower()
	ver := if version.trim_space() != '' { version.trim_space() } else { '0.1.0' }
	display_name := if lower_name.len > 0 {
		lower_name[..1].to_upper() + lower_name[1..]
	} else {
		'App'
	}
	output := match target {
		'android' { 'target/mobile/android/${lower_name}-${norm_profile}.apk' }
		'ios-sim' { 'target/mobile/ios-sim/${display_name}.app' }
		else { 'target/mobile/ios/${lower_name}-${ver}.ipa' }
	}
	v_os := if target == 'android' { 'android' } else { 'ios' }
	stage_c := match target {
		// The bundler emits one C unit per ABI; the plan shows the default ABI.
		'android' { 'target/mobile/android/stage/vulpi_android_arm64-v8a.c' }
		'ios-sim' { 'target/mobile/ios-sim/stage/vulpi_ios.c' }
		else { 'target/mobile/ios/stage/vulpi_ios.c' }
	}
	mut cmd := ['v', '-no-parallel']
	if norm_profile == 'release' {
		cmd << '-prod'
		cmd << '-d'
		cmd << 'vulpi_release'
	}
	cmd << '-os'
	cmd << v_os
	if target == 'android' {
		cmd << '-arch'
		cmd << 'arm64'
	}
	cmd << '-o'
	cmd << stage_c
	cmd << v_target
	return BuildPlan{
		project_dir:  project_dir
		project_name: project_name
		entry:        resolved_entry
		profile:      norm_profile
		target:       target
		output:       output
		build_cmd:    cmd
	}
}

// make_build_plan_with_cc constructs a `BuildPlan` with explicit `entry`,
// `profile` (`''`, `'dev'`, `'release'`), `target`, `is_windows`, and
// optional C compiler override `cc` (e.g. `'gcc'` for MinGW on Windows).
pub fn make_build_plan_with_cc(project_dir string, project_name string, entry string, profile string, target string, is_windows bool, cc string) !BuildPlan {
	return make_build_plan_with_config(project_dir, project_name, entry, profile, target,
		is_windows, cc, VulpiProjectConfig{})
}

// make_build_plan_with_config constructs a `BuildPlan` applying `VulpiProjectConfig`
// (`build.vFlags`, `bundle.minimum_system_version`, desktop `<os>-<arch>` triples).
pub fn make_build_plan_with_config(project_dir string, project_name string, entry string, profile string, target string, is_windows bool, cc string, cfg VulpiProjectConfig) !BuildPlan {
	if target in ['android', 'ios', 'ios-sim'] {
		ver := if cfg.version != '' { cfg.version } else { '0.1.0' }
		return make_mobile_build_plan_with_version(project_dir, project_name, entry, profile,
			target, ver)
	}
	norm_profile := if profile == '' {
		'release'
	} else if profile in ['dev', 'debug'] {
		'dev'
	} else if profile == 'release' {
		'release'
	} else {
		return error('unknown build profile: ${profile} (want dev or release)')
	}
	target_os, target_arch := parse_target_triple(target)!
	eff_target := if target_os != '' {
		target_os
	} else if is_windows {
		'windows'
	} else {
		host_os_name()
	}
	target_win := eff_target == 'windows'
	output := platform_binary_output(project_name, norm_profile, target_win)
	resolved_entry := if entry.trim_space() == '' || entry.trim_space() == 'main.v' {
		'.'
	} else {
		entry.trim_space()
	}
	v_target := v_compile_target(resolved_entry)
	norm_cc := cc.trim_space().to_lower()
	mut cmd := ['v']
	mut macos_cflags := ''
	mut macos_ldflags := ''
	if norm_profile == 'release' {
		cmd << '-prod'
		// Compile-time guard: strips WebView developer tools from release
		// binaries regardless of runtime Config.debug (see webview/release_build.v).
		cmd << '-d'
		cmd << 'vulpi_release'
		if norm_cc != '' {
			cmd << '-cc'
			cmd << norm_cc
		}
		match eff_target {
			'linux' {
				if norm_cc != 'tcc' {
					cmd << '-cflags'
					// Optimize for lean binaries with section-level dead code stripping.
					cmd << '-Os -ffunction-sections -fdata-sections -fno-lto'
					// WebKitGTK pulls in GModule's --export-dynamic via libsoup.
					// Exporting every global keeps unused sections live even with
					// --gc-sections. Override it after the pkg-config flags and
					// drop unused shared library DT_NEEDED entries.
					cmd << '-ldflags'
					cmd << '-Wl,--gc-sections,--no-export-dynamic,--as-needed'
				}
			}
			'macos' {
				if norm_cc != 'tcc' {
					lto := if host_os_name() == 'macos' && norm_cc in ['', 'clang'] {
						'-flto=thin'
					} else {
						'-fno-lto'
					}
					macos_cflags = '-Os -ffunction-sections -fdata-sections ${lto}'
					macos_ldflags = '-Wl,-dead_strip'
				}
			}
			'windows' {
				if norm_cc == 'gcc' {
					cmd << '-cflags'
					cmd << '-Os -ffunction-sections -fdata-sections -fno-lto'
					cmd << '-ldflags'
					cmd << '-Wl,--gc-sections'
				}
			}
			else {}
		}
	} else if norm_cc != '' {
		cmd << '-cc'
		cmd << norm_cc
	}
	if eff_target == 'macos' {
		if target_arch != '' && target_arch != 'universal' {
			arch_flag := '-arch ${target_arch}'
			macos_cflags = if macos_cflags != '' {
				'${macos_cflags} ${arch_flag}'
			} else {
				arch_flag
			}
			macos_ldflags = if macos_ldflags != '' {
				'${macos_ldflags} ${arch_flag}'
			} else {
				arch_flag
			}
		}
		min_ver := cfg.bundle.minimum_system_version.trim_space()
		if min_ver != '' {
			ver_flag := '-mmacosx-version-min=${min_ver}'
			macos_cflags = if macos_cflags != '' { '${macos_cflags} ${ver_flag}' } else { ver_flag }
			macos_ldflags = if macos_ldflags != '' {
				'${macos_ldflags} ${ver_flag}'
			} else {
				ver_flag
			}
		}
		if macos_cflags != '' {
			cmd << '-cflags'
			cmd << macos_cflags
		}
		if macos_ldflags != '' {
			cmd << '-ldflags'
			cmd << macos_ldflags
		}
	}
	if target_os != '' {
		cmd << '-os'
		cmd << target_os
	}
	for vf in cfg.v_flags_for_profile(norm_profile) {
		cmd << vf
	}
	cmd << '-o'
	cmd << output
	cmd << v_target
	return BuildPlan{
		project_dir:  project_dir
		project_name: project_name
		entry:        resolved_entry
		profile:      norm_profile
		target:       target
		output:       output
		build_cmd:    cmd
	}
}

// make_dev_plan builds a DevPlan without touching the filesystem.
pub fn make_dev_plan(project_dir string, project_name string) DevPlan {
	return make_dev_plan_with_options(project_dir, project_name, '.', '', false, host_is_windows())
}

// make_dev_plan_with_options constructs a `DevPlan` with entry, devUrl, and devtools flags.
pub fn make_dev_plan_with_options(project_dir string, project_name string, entry string, dev_url string, devtools bool, is_windows bool) DevPlan {
	build := make_build_plan_with_options(project_dir, project_name, entry, 'dev', '',
		is_windows) or { make_build_plan(project_dir, project_name) }
	// Keep default output path compatible when profile isn't overridden
	compat_output := if entry == '.' && dev_url == '' && !devtools {
		platform_binary_output(project_name, 'release', is_windows)
	} else {
		build.output
	}
	compat_cmd := if entry == '.' && dev_url == '' && !devtools {
		['v', '-o', compat_output, '.']
	} else {
		build.build_cmd
	}
	run_bin := if is_windows { compat_output } else { './${compat_output}' }
	return DevPlan{
		project_dir:  project_dir
		project_name: project_name
		entry:        build.entry
		dev_url:      dev_url
		devtools:     devtools
		output:       compat_output
		build_cmd:    compat_cmd
		run_cmd:      [run_bin]
	}
}

// discover_check_v_targets scans `project_dir` for V source/test targets while
// skipping `node_modules`, `target`, `.git`, `.vulpi`, and hidden dot-dirs.
pub fn discover_check_v_targets(project_dir string) ([]string, []string) {
	if !os.is_dir(project_dir) {
		return ['.'], ['.']
	}
	mut fmt_targets := []string{}
	mut test_targets := []string{}
	walk_check_targets(project_dir, '', mut fmt_targets, mut test_targets)
	if fmt_targets.len == 0 {
		fmt_targets << '.'
	}
	return fmt_targets, test_targets
}

fn walk_check_targets(base string, sub string, mut fmt_targets []string, mut test_targets []string) {
	cur := if sub == '' { base } else { os.join_path(base, sub) }
	mut entries := os.ls(cur) or { return }
	entries.sort()
	mut has_v := false
	mut has_test := false
	mut has_ignored_child := false
	mut v_files := []string{}
	mut test_files := []string{}
	mut subdirs := []string{}
	for entry in entries {
		if entry in ['node_modules', 'target', '.git', '.vulpi', '.agents']
			|| entry.starts_with('.') {
			has_ignored_child = true
			continue
		}
		rel := if sub == '' { entry } else { '${sub}/${entry}' }
		full := os.join_path(base, rel)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			subdirs << rel
		} else if os.is_file(full) && entry.ends_with('.v') {
			has_v = true
			v_files << rel
			if entry.ends_with('_test.v') {
				has_test = true
				test_files << rel
			}
		}
	}
	if sub == '' && has_ignored_child {
		for vf in v_files {
			fmt_targets << vf
		}
		for tf in test_files {
			test_targets << tf
		}
	} else if !has_ignored_child && subdirs.len == 0 {
		dir_rel := if sub == '' { '.' } else { sub }
		if has_v {
			fmt_targets << dir_rel
		}
		if has_test {
			test_targets << dir_rel
		}
	} else {
		for vf in v_files {
			fmt_targets << vf
		}
		for tf in test_files {
			test_targets << tf
		}
	}
	for sd in subdirs {
		walk_check_targets(base, sd, mut fmt_targets, mut test_targets)
	}
}

// make_check_plan builds a CheckPlan without touching the filesystem when
// `project_dir` does not exist, or filtering ignored directories when present.
pub fn make_check_plan(project_dir string, project_name string) CheckPlan {
	fmt_targets, test_targets := discover_check_v_targets(project_dir)
	mut fmt_cmd := ['v', 'fmt', '-verify']
	fmt_cmd << fmt_targets
	mut test_cmd := []string{}
	if test_targets.len > 0 {
		test_cmd << 'v'
		test_cmd << 'test'
		test_cmd << test_targets
	}
	return CheckPlan{
		project_dir:  project_dir
		project_name: project_name
		fmt_cmd:      fmt_cmd
		test_cmd:     test_cmd
	}
}

// has_main_entry reports whether a file listing contains a V entry point.
pub fn has_main_entry(file_names []string) bool {
	for name in file_names {
		if name == 'main.v' {
			return true
		}
	}
	return false
}

// resolve_project validates a project directory and returns its name.
//
// It guards a missing directory, a missing v.mod, and a missing main
// entry point (`vulpi.config.json` `"entry"`, `main.v`, or another `.v`
// file that declares `fn main`).
pub fn resolve_project(dir string) !(string, string) {
	abs_dir, name, _, _ := resolve_project_details(dir)!
	return abs_dir, name
}

// resolve_project_details validates `dir` and returns `(abs_dir, project_name, cfg, entry_file)`.
pub fn resolve_project_details(dir string) !(string, string, VulpiProjectConfig, string) {
	abs_dir := os.abs_path(dir)
	if !os.is_dir(abs_dir) {
		return error('project directory not found: ${dir}')
	}
	vmod_path := os.join_path(abs_dir, 'v.mod')
	if !os.exists(vmod_path) {
		return error('missing v.mod in project directory: ${abs_dir}')
	}
	vmod := os.read_file(vmod_path) or {
		return error('missing v.mod in project directory: ${abs_dir}')
	}
	cfg := load_project_config(abs_dir)!
	mut entry_file := ''
	if cfg.entry != '' {
		entry_abs := os.join_path(abs_dir, cfg.entry)
		if !os.is_file(entry_abs) {
			return error('configured entry file not found: ${cfg.entry} in ${abs_dir}')
		}
		entry_file = cfg.entry
	} else {
		entries := os.ls(abs_dir) or {
			return error('cannot list project directory: ${abs_dir}')
		}
		if has_main_entry(entries) {
			entry_file = 'main.v'
		} else {
			mut found := ''
			for name in entries {
				if !name.ends_with('.v') || name.ends_with('_test.v') {
					continue
				}
				content := os.read_file(os.join_path(abs_dir, name)) or { continue }
				if content.contains('fn main(') {
					found = name
					break
				}
			}
			if found == '' {
				return error('missing main entry point (main.v or fn main) in project directory: ${abs_dir}')
			}
			entry_file = found
		}
	}
	mut resolved_name := project_name_from(vmod, abs_dir)
	if parse_vmod_name(vmod) == '' && cfg.name != '' {
		resolved_name = sanitize_project_name(cfg.name)
	}
	return abs_dir, resolved_name, cfg, entry_file
}

// build_plan validates dir and returns its BuildPlan.
pub fn build_plan(dir string) !BuildPlan {
	return build_plan_with_options(dir, '', '')!
}

// build_plan_with_options validates `dir` and returns a `BuildPlan` with
// optional `--profile` and `--target`.
pub fn build_plan_with_options(dir string, profile string, target string) !BuildPlan {
	abs_dir, name, cfg, entry_file := resolve_project_details(dir)!
	entry_arg := if cfg.entry != '' { entry_file } else { '.' }
	if target in ['android', 'ios', 'ios-sim'] {
		ver := if cfg.version != '' { cfg.version } else { '0.1.0' }
		return make_mobile_build_plan_with_version(abs_dir, name, entry_arg, profile,
			target, ver)
	}
	eff_profile := if profile == '' { 'release' } else { profile }
	has_custom_cfg := cfg.v_flags_for_profile(eff_profile).len > 0
		|| cfg.bundle.minimum_system_version.trim_space() != ''
	if profile == '' && target == '' && entry_arg == '.' && !has_custom_cfg {
		return make_build_plan(abs_dir, name)
	}
	return make_build_plan_with_config(abs_dir, name, entry_arg, profile, target, host_is_windows(),
		'', cfg)!
}

// dev_plan validates dir and returns its DevPlan.
pub fn dev_plan(dir string) !DevPlan {
	return dev_plan_with_options(dir, false)!
}

// dev_plan_with_options validates `dir` and builds a `DevPlan`.
pub fn dev_plan_with_options(dir string, devtools bool) !DevPlan {
	abs_dir, name, cfg, entry_file := resolve_project_details(dir)!
	entry_arg := if cfg.entry != '' { entry_file } else { '.' }
	has_vflags := cfg.v_flags_for_profile('dev').len > 0
	if entry_arg == '.' && cfg.dev_url == '' && cfg.before_dev_command == '' && !devtools
		&& !has_vflags && cfg.dev_stop_timeout_ms == 3000 && cfg.watch_paths.len == 0
		&& cfg.watch_ignore.len == 0 {
		return make_dev_plan(abs_dir, name)
	}
	build := make_build_plan_with_config(abs_dir, name, entry_arg, 'dev', '', host_is_windows(),
		'', cfg)!
	compat_output := if entry_arg == '.' && cfg.dev_url == '' && !devtools && !has_vflags {
		platform_binary_output(name, 'release', host_is_windows())
	} else {
		build.output
	}
	compat_cmd := if entry_arg == '.' && cfg.dev_url == '' && !devtools && !has_vflags {
		['v', '-o', compat_output, '.']
	} else {
		build.build_cmd
	}
	run_bin := if host_is_windows() { compat_output } else { './${compat_output}' }
	return DevPlan{
		project_dir:         abs_dir
		project_name:        name
		entry:               build.entry
		dev_url:             cfg.dev_url
		devtools:            devtools
		output:              compat_output
		build_cmd:           compat_cmd
		run_cmd:             [run_bin]
		before_dev_cmd:      cfg.before_dev_command
		before_dev_cmds:     cfg.before_dev_cmds
		dev_stop_timeout_ms: cfg.dev_stop_timeout_ms
		watch_paths:         cfg.watch_paths
		watch_ignore:        cfg.watch_ignore
	}
}

// check_plan validates dir and returns its CheckPlan.
pub fn check_plan(dir string) !CheckPlan {
	abs_dir, name := resolve_project(dir)!
	return make_check_plan(abs_dir, name)
}

// json_string_array renders a string array as a JSON array.
pub fn json_string_array(values []string) string {
	mut parts := []string{}
	for value in values {
		parts << '"${json_escape(value)}"'
	}
	return '[${parts.join(',')}]'
}

// build_plan_json renders a BuildPlan as a JSON object.
pub fn build_plan_json(plan BuildPlan) string {
	return '{"command":"build","project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","profile":"${json_escape(plan.profile)}","entry":"${json_escape(plan.entry)}","output":"${json_escape(plan.output)}","build_cmd":${json_string_array(plan.build_cmd)}}'
}

// dev_plan_json renders a DevPlan as a JSON object.
//
// The dev JSON form is a plan only: it never builds or runs the binary.
pub fn dev_plan_json(plan DevPlan) string {
	return '{"command":"dev","project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","output":"${json_escape(plan.output)}","dev_url":"${json_escape(plan.dev_url)}","devtools":${plan.devtools},"before_dev_cmd":"${json_escape(plan.before_dev_cmd)}","build_cmd":${json_string_array(plan.build_cmd)},"run_cmd":${json_string_array(plan.run_cmd)},"plan_only":true}'
}

// check_plan_json renders a CheckPlan as a JSON object.
pub fn check_plan_json(plan CheckPlan) string {
	return '{"command":"check","project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","fmt_cmd":${json_string_array(plan.fmt_cmd)},"test_cmd":${json_string_array(plan.test_cmd)}}'
}

// build_result_json renders a completed build result as a JSON object.
pub fn build_result_json(plan BuildPlan, ok bool, exit_code int) string {
	return '{"command":"build","ok":${ok},"exit_code":${exit_code},"project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","profile":"${json_escape(plan.profile)}","entry":"${json_escape(plan.entry)}","output":"${json_escape(plan.output)}","build_cmd":${json_string_array(plan.build_cmd)}}'
}

// run_exec_in runs an argv array inside dir via os.new_process and prints output.
pub fn run_exec_in(dir string, args []string) int {
	return run_exec_in_with_env(dir, args, map[string]string{})
}

// run_exec_in_with_env runs `args` inside `dir` with additional environment overrides.
pub fn run_exec_in_with_env(dir string, args []string, extra_env map[string]string) int {
	if args.len == 0 {
		return 2
	}
	if !os.is_dir(dir) {
		eprintln('error: cannot enter project directory: ${dir}')
		return 1
	}
	exe := if os.is_abs_path(args[0]) || args[0].contains('/') || args[0].contains('\\') {
		args[0]
	} else {
		os.find_abs_path_of_executable(args[0]) or { args[0] }
	}
	mut p := os.new_process(exe)
	p.set_args(args[1..])
	p.set_work_folder(dir)
	p.set_redirect_stdio_merged()
	if extra_env.len > 0 {
		mut env := os.environ()
		for k, v in extra_env {
			env[k] = v
		}
		p.set_environment(env)
	}
	p.run()
	if p.status == .aborted {
		msg := p.err
		p.close()
		if msg != '' {
			eprintln(msg)
		}
		return 1
	}
	output := p.stdout_slurp()
	p.wait()
	code := p.code
	p.close()
	if output.len > 0 {
		print(output)
		if !output.ends_with('\n') {
			println('')
		}
	}
	return code
}

// strip_command_for_target returns the strip argv for `out_path` on `target_os`.
pub fn strip_command_for_target(strip_exe string, out_path string, target_os string) []string {
	if target_os == 'macos' {
		return [strip_exe, '-x', out_path]
	}
	return [strip_exe, '--strip-all', out_path]
}

// stage_dev_resources_and_bins copies configured `bundle.resources`,
// `bundle.resource_dirs`, and `bundle.external_bins` into the dev build output
// directory (`<output_dir>/resources/` and `<output_dir>/`) so `paths.discover_resource_dir`
// and sidecar lookups work identically in dev and bundle modes.
pub fn stage_dev_resources_and_bins(project_dir string, output_bin string, cfg VulpiProjectConfig, target_os string, target_arch string) ![]string {
	out_dir := os.dir(os.join_path(project_dir, output_bin))
	os.mkdir_all(out_dir)!
	mut staged := []string{}
	mut entries := []bundler.ResourceEntry{cap: cfg.bundle.resources.len + cfg.bundle.resource_dirs.len}
	for r in cfg.bundle.resources {
		entries << r
	}
	for d in cfg.bundle.resource_dirs {
		entries << d
	}
	if entries.len > 0 {
		res_dir := os.join_path(out_dir, 'resources')
		staged << bundler.stage_resources(project_dir, entries, res_dir, 'resources',
			target_os, target_arch)!
	}
	if cfg.bundle.external_bins.len > 0 {
		resolved := bundler.resolve_external_bins_for_target(project_dir, cfg.bundle.external_bins,
			os.base(output_bin), target_os, target_arch)!
		for rb in resolved {
			dst := os.join_path(out_dir, rb.canonical_name)
			os.cp(rb.src_abs, dst)!
			$if !windows {
				os.chmod(dst, 0o755)!
			}
			staged << rb.canonical_name
		}
	}
	return staged
}

// run_build_plan prepares output dirs, runs configured frontend build (unless
// `skip_frontend_build` is true), embeds `dist/` assets (or writes an empty
// stub when skipping frontend build), stages dev resources/external bins,
// stages Windows WebView2 shim/DLL, executes `plan.build_cmd`, and strips
// host release binaries when `strip` is available.
pub fn run_build_plan(plan BuildPlan) int {
	validate_target_host_compatibility(plan.target, host_os_name(), host_arch_name()) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	out_abs := os.join_path(plan.project_dir, plan.output)
	os.mkdir_all(os.dir(out_abs)) or {
		eprintln('error: cannot create output directory in ${plan.project_dir}: ${err.msg()}')
		return 1
	}
	cfg := load_project_config(plan.project_dir) or { VulpiProjectConfig{} }
	if cfg.deprecated_top_level_resources {
		eprintln('warning: top-level "resources" in vulpi.config.json is deprecated; move it under "bundle.resources"')
	}
	entry_file := if plan.entry != '.' { plan.entry } else { 'main.v' }
	generate_embedded_config_file(plan.project_dir, entry_file) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	if plan.skip_frontend_build {
		ensure_empty_assets_stub(plan.project_dir, entry_file, true) or {
			eprintln('error: could not write empty assets stub: ${err.msg()}')
			return 1
		}
	} else {
		run_frontend_build_if_configured(plan.project_dir, cfg) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		dist_rel := resolve_dist_dir(plan.project_dir, cfg)
		if dist_rel != '' {
			generate_embedded_assets_file(plan.project_dir, entry_file, dist_rel, plan.output) or {
				eprintln('error: asset embedding failed: ${err.msg()}')
				return 1
			}
		}
	}
	if plan.target in ['android', 'ios', 'ios-sim'] {
		artifact := build_mobile_artifact(plan) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		_ = artifact
		return 0
	}
	if plan.profile == 'dev' {
		tos, tarch := parse_target_triple(plan.target) or { '', '' }
		eff_os := if tos != '' { tos } else { host_os_name() }
		eff_arch := if tarch != '' { tarch } else { host_arch_name() }
		stage_dev_resources_and_bins(plan.project_dir, plan.output, cfg, eff_os, eff_arch) or {
			eprintln('error: dev resource/external_bin staging failed: ${err.msg()}')
			return 1
		}
	}
	if is_macos_universal_target(plan.target) {
		arm_plan, x64_plan := make_macos_universal_slice_plans(plan.project_dir, plan.project_name,
			plan.entry, plan.profile, 'clang', cfg) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		arm_abs := os.join_path(plan.project_dir, arm_plan.output)
		x64_abs := os.join_path(plan.project_dir, x64_plan.output)
		os.mkdir_all(os.dir(arm_abs)) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		os.mkdir_all(os.dir(x64_abs)) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		mut arm_cmd := arm_plan.build_cmd.clone()
		if host_arch_name() != 'arm64' {
			// Cross-compiling arm64 slice on Intel macOS uses bundled libgc.
			arm_cmd.insert(1, 'use_bundled_libgc')
			arm_cmd.insert(1, '-d')
		}
		rc_arm := run_exec_in(plan.project_dir, arm_cmd)
		if rc_arm != 0 {
			return rc_arm
		}
		rc_x64 := run_exec_in(plan.project_dir, x64_plan.build_cmd)
		if rc_x64 != 0 {
			return rc_x64
		}
		bundler.build_macos_universal_binary(arm_abs, x64_abs, out_abs) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		if cfg.bundle.external_bins.len > 0 {
			bundler.merge_macos_universal_external_bins(plan.project_dir, os.dir(out_abs),
				cfg.bundle.external_bins) or {
				eprintln('error: universal sidecar merge failed: ${err.msg()}')
				return 1
			}
		}
		return 0
	}
	mut extra_env := map[string]string{}
	if plan.target in ['', 'windows', 'windows-x86_64', 'windows-arm64'] {
		vmodules_override := prepare_windows_build_for_target(plan.project_dir, plan.output,
			plan.target) or {
			eprintln('error: Windows WebView2 setup failed: ${err.msg()}')
			return 1
		}
		if vmodules_override != '' {
			extra_env['VMODULES'] = vmodules_override
		}
	}
	rc := run_exec_in_with_env(plan.project_dir, plan.build_cmd, extra_env)
	if rc != 0 {
		return rc
	}
	if plan.profile == 'release' && (plan.target == '' || plan.target == host_os_name()
		|| plan.target.starts_with('${host_os_name()}-')) {
		strip_exe := os.find_abs_path_of_executable('strip') or { '' }
		if strip_exe == '' {
			eprintln('notice: strip executable not found in PATH; skipping binary strip for ${plan.output}')
		} else {
			tos, _ := parse_target_triple(plan.target) or { host_os_name(), '' }
			eff_target := if tos != '' { tos } else { host_os_name() }
			strip_cmd := strip_command_for_target(strip_exe, out_abs, eff_target)
			strip_rc := run_exec_in_with_env(plan.project_dir, strip_cmd, map[string]string{})
			if strip_rc != 0 {
				eprintln('error: strip failed for ${plan.output} (exit ${strip_rc})')
				return strip_rc
			}
		}
	}
	return 0
}

// is_watched_source_file reports whether `name` is a source/native/config file
// monitored by `vulpi dev`.
pub fn is_watched_source_file(name string) bool {
	for ext in ['.v', '.h', '.c', '.m', '.mm', '.cpp'] {
		if name.ends_with(ext) {
			return true
		}
	}
	return name in ['v.mod', 'vulpi.config.json', 'vulpi.capabilities.json']
}

fn is_watch_ignored(rel string, watch_ignore []string) bool {
	norm := rel.replace('\\', '/').trim_left('./')
	base := os.base(norm)
	if base in ['.git', 'target', 'node_modules', '.vulpi', 'vulpi_assets_gen.v', 'vulpi_config_gen.v'] {
		return true
	}
	for ig in watch_ignore {
		clean := ig.replace('\\', '/').trim_left('./').trim_right('/')
		if clean == '' {
			continue
		}
		if norm == clean || norm.starts_with('${clean}/') {
			return true
		}
	}
	return false
}

// collect_watch_dirs returns non-symlink directories watched by `vulpi dev`.
pub fn collect_watch_dirs(project_dir string, watch_paths []string, watch_ignore []string) []string {
	mut dirs := []string{}
	if !os.is_dir(project_dir) || os.is_link(project_dir) {
		return dirs
	}
	dirs << project_dir
	walk_watch_dirs_only(project_dir, '', watch_ignore, mut dirs)
	for wp in watch_paths {
		clean := wp.replace('\\', '/').trim_left('./').trim_right('/')
		if clean == '' || is_watch_ignored(clean, watch_ignore) {
			continue
		}
		full := os.join_path(project_dir, clean)
		if os.is_link(full) || !os.is_dir(full) {
			continue
		}
		if full !in dirs {
			dirs << full
		}
		walk_watch_dirs_only(project_dir, clean, watch_ignore, mut dirs)
	}
	return dirs
}

fn walk_watch_dirs_only(base string, sub string, watch_ignore []string, mut dirs []string) {
	cur := if sub == '' { base } else { os.join_path(base, sub) }
	entries := os.ls(cur) or { return }
	for entry in entries {
		rel := if sub == '' { entry } else { '${sub}/${entry}' }
		if is_watch_ignored(rel, watch_ignore) {
			continue
		}
		full := os.join_path(base, rel)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			if full !in dirs {
				dirs << full
			}
			walk_watch_dirs_only(base, rel, watch_ignore, mut dirs)
		}
	}
}

// collect_watch_snapshot captures deterministic `relpath -> mtime:size` state
// for V/native/config files inside `project_dir` (excluding symlinks, `target`,
// `node_modules`, `.git`, `.vulpi`, and generated `vulpi_assets_gen.v`).
pub fn collect_watch_snapshot(project_dir string) map[string]string {
	return collect_watch_snapshot_with_config(project_dir, []string{}, []string{})
}

// collect_watch_snapshot_with_config captures deterministic `relpath -> mtime:size`
// state including `.h`/`.c`/`.m`/`.mm`/`.cpp` and `watch_paths`, honoring
// `watch_ignore` and never following directory symlinks.
pub fn collect_watch_snapshot_with_config(project_dir string, watch_paths []string, watch_ignore []string) map[string]string {
	mut snap := map[string]string{}
	walk_watch_dir_filtered(project_dir, '', watch_ignore, false, mut snap)
	for wp in watch_paths {
		clean := wp.replace('\\', '/').trim_left('./').trim_right('/')
		if clean == '' || is_watch_ignored(clean, watch_ignore) {
			continue
		}
		full := os.join_path(project_dir, clean)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			walk_watch_dir_filtered(project_dir, clean, watch_ignore, true, mut snap)
		} else if os.is_file(full) {
			mtime := os.file_last_mod_unix(full)
			size := os.file_size(full)
			snap[clean] = '${mtime}:${size}'
		}
	}
	return snap
}

fn walk_watch_dir_filtered(base string, sub string, watch_ignore []string, include_all_files bool, mut snap map[string]string) {
	cur := if sub == '' { base } else { os.join_path(base, sub) }
	entries := os.ls(cur) or { return }
	for entry in entries {
		rel := if sub == '' { entry } else { '${sub}/${entry}' }
		if is_watch_ignored(rel, watch_ignore) {
			continue
		}
		full := os.join_path(base, rel)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			walk_watch_dir_filtered(base, rel, watch_ignore, include_all_files, mut snap)
		} else if os.is_file(full) && (include_all_files || is_watched_source_file(entry)) {
			mtime := os.file_last_mod_unix(full)
			size := os.file_size(full)
			snap[rel] = '${mtime}:${size}'
		}
	}
}

// snapshots_changed reports whether two watch snapshots differ.
pub fn snapshots_changed(a map[string]string, b map[string]string) bool {
	if a.len != b.len {
		return true
	}
	for k, v in a {
		if (b[k] or { '' }) != v {
			return true
		}
	}
	return false
}

// dev_child_environment overlays `VULPI_DEV_URL` and `VULPI_DEVTOOLS` onto
// `base_env` without discarding inherited parent environment variables.
pub fn dev_child_environment(base_env map[string]string, dev_url string, devtools bool) map[string]string {
	mut env_map := base_env.clone()
	if dev_url != '' {
		env_map['VULPI_DEV_URL'] = dev_url
	}
	if devtools {
		env_map['VULPI_DEVTOOLS'] = '1'
	}
	return env_map
}

// start_before_dev_command spawns `cmd_str` in its own process group inside `project_dir`
// inheriting the parent environment.
pub fn start_before_dev_command(project_dir string, cmd_str string) !&os.Process {
	trimmed := cmd_str.trim_space()
	if trimmed == '' {
		return error('empty beforeDevCommand')
	}
	return start_before_dev_command_list(project_dir, [trimmed])
}

// start_before_dev_command_list spawns `beforeDevCommand` (string or list) in
// its own process group inside `project_dir` using unified shell/list rules.
pub fn start_before_dev_command_list(project_dir string, cmds []string) !&os.Process {
	if !os.is_dir(project_dir) {
		return error('project directory not found: ${project_dir}')
	}
	invocations := resolve_command_invocations(cmds)
	if invocations.len == 0 {
		return error('empty beforeDevCommand')
	}
	mut argv := invocations[0]
	if invocations.len > 1 {
		joined := cmds.join(' && ')
		$if windows {
			argv = ['cmd', '/C', joined]
		} $else {
			argv = ['/bin/sh', '-c', joined]
		}
	}
	exe := if os.is_abs_path(argv[0]) || argv[0].contains('/') || argv[0].contains('\\') {
		argv[0]
	} else {
		os.find_abs_path_of_executable(argv[0]) or { argv[0] }
	}
	mut proc := os.new_process(exe)
	proc.use_pgroup = true
	proc.set_args(argv[1..])
	proc.set_work_folder(project_dir)
	proc.set_environment(os.environ())
	proc.run()
	if proc.status == .aborted {
		msg := if proc.err != '' { proc.err } else { 'failed to spawn beforeDevCommand' }
		proc.close()
		return error(msg)
	}
	return proc
}

// stop_before_dev_command terminates the `beforeDevCommand` process group and closes the handle.
pub fn stop_before_dev_command(mut proc os.Process) {
	if proc.status == .closed {
		return
	}
	if proc.pid > 0 && proc.status == .running {
		proc.signal_pgkill()
		proc.wait()
	} else if proc.pid > 0 && proc.status != .exited && proc.status != .aborted {
		proc.wait()
	}
	proc.close()
}

// wait_for_dev_url_ready polls `dev_url` TCP socket connectivity until ready,
// `timeout_ms` expires, or `proc` exits early.
pub fn wait_for_dev_url_ready(dev_url string, timeout_ms int, mut proc os.Process) ! {
	trimmed := dev_url.trim_space()
	if trimmed == '' {
		return
	}
	parsed := urllib.parse(trimmed) or {
		return error('invalid devUrl "${dev_url}": ${err.msg()}')
	}
	host := parsed.hostname()
	if host == '' {
		return error('devUrl missing host: "${dev_url}"')
	}
	port_str := parsed.port()
	port := if port_str != '' {
		port_str.int()
	} else if parsed.scheme.to_lower() == 'https' {
		443
	} else {
		80
	}
	addr := if host.contains(':') { '[${host}]:${port}' } else { '${host}:${port}' }
	limit := if timeout_ms > 0 { timeout_ms } else { 30000 }
	sw := time.new_stopwatch()
	for sw.elapsed().milliseconds() < limit {
		if dev_signal_requested() {
			return error('interrupted while waiting for devUrl ${dev_url}')
		}
		if !proc.is_alive() {
			proc.wait()
			return error('beforeDevCommand exited with code ${proc.code} before ${dev_url} became ready')
		}
		if mut conn := net.dial_tcp(addr) {
			conn.close() or {}
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('timed out after ${limit}ms waiting for devUrl ${dev_url}')
}

// format_dev_elapsed formats milliseconds as `X.Xs` for `vulpi dev` step logs.
pub fn format_dev_elapsed(elapsed_ms i64) string {
	tenths := if elapsed_ms < 0 { i64(0) } else { (elapsed_ms + 50) / 100 }
	secs := tenths / 10
	rem := tenths % 10
	return '${secs}.${rem}s'
}

// format_dev_step formats a numbered `[step/total] label...` progress message.
pub fn format_dev_step(step int, total int, label string, elapsed_ms i64) string {
	if elapsed_ms >= 0 {
		return '[${step}/${total}] ${label} (${format_dev_elapsed(elapsed_ms)})'
	}
	return '[${step}/${total}] ${label}'
}

// dev_should_retry_initial_build reports whether `vulpi dev` should wait for
// file changes after a failed initial build (`exit_code != 0`).
pub fn dev_should_retry_initial_build(exit_code int, once bool) bool {
	return exit_code != 0 && !once
}

// DevManagedProcess tracks a spawned dev child or `beforeDevCommand` process
// with explicit lifecycle state so cleanup is always nil-safe and idempotent.
pub struct DevManagedProcess {
pub mut:
	proc   &os.Process = unsafe { nil }
	active bool
	reaped bool
	closed bool
}

// attach binds a live spawned process to this managed slot.
pub fn (mut p DevManagedProcess) attach(proc &os.Process) {
	p.proc = proc
	p.active = voidptr(proc) != unsafe { nil }
	p.reaped = false
	p.closed = false
}

// mark_reaped records that the underlying process has already been waited on.
pub fn (mut p DevManagedProcess) mark_reaped() {
	p.reaped = true
}

// stop_dev_child_gracefully sends SIGTERM, polls every 50 ms up to `timeout_ms`
// (default 3000 ms), then sends SIGKILL if the child is still running.
pub fn stop_dev_child_gracefully(mut child os.Process, timeout_ms int) {
	if child.status == .closed {
		return
	}
	if child.pid <= 0 {
		child.close()
		return
	}
	limit := if timeout_ms > 0 { timeout_ms } else { 0 }
	if child.is_alive() {
		child.signal_term()
		sw := time.new_stopwatch()
		for child.is_alive() && sw.elapsed().milliseconds() < limit {
			time.sleep(50 * time.millisecond)
		}
		if child.is_alive() {
			child.signal_kill()
		}
	}
	if child.status != .exited && child.status != .aborted {
		child.wait()
	}
	child.close()
}

// cleanup_dev_state idempotently stops the running app child (if any), stops
// the `beforeDevCommand` process group (if any), and removes `.vulpi/dev-url`.
pub fn cleanup_dev_state(project_dir string, mut child DevManagedProcess, mut before DevManagedProcess, stop_timeout_ms int) {
	if child.active && !child.closed && voidptr(child.proc) != unsafe { nil } {
		mut cproc := child.proc
		if child.reaped {
			if cproc.status != .closed {
				cproc.close()
			}
		} else {
			stop_dev_child_gracefully(mut cproc, stop_timeout_ms)
		}
		child.active = false
		child.reaped = true
		child.closed = true
		child.proc = unsafe { nil }
	}
	if before.active && !before.closed && voidptr(before.proc) != unsafe { nil } {
		mut bproc := before.proc
		if before.reaped {
			if bproc.status != .closed {
				bproc.close()
			}
		} else {
			stop_before_dev_command(mut bproc)
		}
		before.active = false
		before.reaped = true
		before.closed = true
		before.proc = unsafe { nil }
	}
	remove_dev_url_marker(project_dir)
}

// cleanup_dev_processes stops the running app child (if any), stops the
// `beforeDevCommand` process group (if any), and removes `.vulpi/dev-url`.
pub fn cleanup_dev_processes(project_dir string, mut child &os.Process, mut before_proc &os.Process, stop_timeout_ms int) {
	if voidptr(child) != unsafe { nil } {
		stop_dev_child_gracefully(mut child, stop_timeout_ms)
		child = unsafe { nil }
	}
	if voidptr(before_proc) != unsafe { nil } {
		stop_before_dev_command(mut before_proc)
		before_proc = unsafe { nil }
	}
	remove_dev_url_marker(project_dir)
}

fn dev_build_plan_for(plan DevPlan) BuildPlan {
	return BuildPlan{
		project_dir:         plan.project_dir
		project_name:        plan.project_name
		entry:               plan.entry
		profile:             'dev'
		output:              plan.output
		build_cmd:           plan.build_cmd
		skip_frontend_build: plan.dev_url.trim_space() != ''
	}
}

// run_dev_loop coordinates `.vulpi/dev-url` HMR metadata, spawns `beforeDevCommand`
// with process-group + OS signal cleanup, builds the project (skipping frontend
// build when `devUrl` is set), runs the binary with inherited parent environment
// plus `VULPI_DEVTOOLS=1` / `VULPI_DEV_URL`, and watches source/native files.
pub fn run_dev_loop(plan DevPlan, devtools bool) int {
	install_dev_signal_handlers()
	defer {
		clear_dev_signal()
	}
	total_sw := time.new_stopwatch()
	mut child_state := DevManagedProcess{}
	mut before_state := DevManagedProcess{}
	defer {
		cleanup_dev_state(plan.project_dir, mut child_state, mut before_state,
			plan.dev_stop_timeout_ms)
	}

	if plan.dev_url != '' {
		write_dev_url_marker(plan.project_dir, plan.dev_url) or {
			eprintln('warning: could not write .vulpi/dev-url: ${err.msg()}')
		}
	}
	dev_cmds := if plan.before_dev_cmds.len > 0 {
		plan.before_dev_cmds.clone()
	} else if plan.before_dev_cmd.trim_space() != '' {
		[plan.before_dev_cmd.trim_space()]
	} else {
		[]string{}
	}
	println(format_dev_step(1, 4, 'Starting dev server...', -1))
	if dev_cmds.len > 0 {
		server_sw := time.new_stopwatch()
		mut started_before := start_before_dev_command_list(plan.project_dir, dev_cmds) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		before_state.attach(started_before)
		if plan.dev_url.trim_space() != '' {
			ready_timeout := if plan.dev_url_ready_timeout_ms > 0 {
				plan.dev_url_ready_timeout_ms
			} else {
				30000
			}
			wait_for_dev_url_ready(plan.dev_url, ready_timeout, mut started_before) or {
				if started_before.status == .exited || started_before.status == .aborted {
					before_state.mark_reaped()
				}
				if dev_signal_requested() {
					return 0
				}
				eprintln('error: ${err.msg()}')
				return 1
			}
			println(format_dev_step(1, 4, 'Dev server ready', server_sw.elapsed().milliseconds()))
		}
	}
	if dev_signal_requested() {
		return 0
	}

	bplan := dev_build_plan_for(plan)
	mut snap := collect_watch_snapshot_with_config(plan.project_dir, plan.watch_paths,
		plan.watch_ignore)
	mut watcher := new_dev_dir_watcher(plan.project_dir, plan.watch_paths, plan.watch_ignore)
	defer {
		watcher.close()
	}

	println(format_dev_step(2, 4, 'Compiling backend...', -1))
	compile_sw := time.new_stopwatch()
	mut build_code := run_build_plan(bplan)
	if dev_signal_requested() {
		return 0
	}
	if build_code == 0 {
		println(format_dev_step(2, 4, 'Compiled backend', compile_sw.elapsed().milliseconds()))
	} else {
		if !dev_should_retry_initial_build(build_code, plan.once) {
			return build_code
		}
		eprintln('initial build failed (exit ${build_code}); waiting for file change...')
		for {
			if dev_signal_requested() {
				return 0
			}
			_ = watcher.wait_tick(150)
			if dev_signal_requested() {
				return 0
			}
			watcher.refresh_dirs(plan.project_dir, plan.watch_paths, plan.watch_ignore)
			poll := collect_watch_snapshot_with_config(plan.project_dir, plan.watch_paths,
				plan.watch_ignore)
			if snapshots_changed(snap, poll) {
				snap = poll.clone()
				println(format_dev_step(2, 4, 'Recompiling backend...', -1))
				re_sw := time.new_stopwatch()
				build_code = run_build_plan(bplan)
				if dev_signal_requested() {
					return 0
				}
				if build_code == 0 {
					println(format_dev_step(2, 4, 'Compiled backend', re_sw.elapsed().milliseconds()))
					break
				}
				eprintln('build failed (exit ${build_code}); waiting for next file change...')
			}
		}
	}

	bin_abs := os.join_path(plan.project_dir, plan.output)
	mut first_launch := true
	for {
		if dev_signal_requested() {
			return 0
		}
		println(format_dev_step(3, 4, 'Starting app (${plan.output})...', -1))
		mut child := os.new_process(bin_abs)
		child.set_work_folder(plan.project_dir)
		env_map := dev_child_environment(os.environ(), plan.dev_url, devtools)
		child.set_environment(env_map)
		child.run()
		child_state.attach(child)
		if first_launch {
			println(format_dev_step(4, 4, 'Ready (window shown in ${format_dev_elapsed(total_sw.elapsed().milliseconds())})',
				-1))
			first_launch = false
		} else {
			println(format_dev_step(4, 4, 'Restarted app', -1))
		}
		mut restart := false
		for child.is_alive() {
			if dev_signal_requested() {
				return 0
			}
			_ = watcher.wait_tick(150)
			if dev_signal_requested() {
				return 0
			}
			watcher.refresh_dirs(plan.project_dir, plan.watch_paths, plan.watch_ignore)
			next_snap := collect_watch_snapshot_with_config(plan.project_dir, plan.watch_paths,
				plan.watch_ignore)
			if snapshots_changed(snap, next_snap) {
				snap = next_snap.clone()
				println('change detected; rebuilding ${plan.project_name}...')
				stop_dev_child_gracefully(mut child, plan.dev_stop_timeout_ms)
				child_state.active = false
				child_state.reaped = true
				child_state.closed = true
				child_state.proc = unsafe { nil }
				re_sw := time.new_stopwatch()
				re_code := run_build_plan(bplan)
				if dev_signal_requested() {
					return 0
				}
				if re_code == 0 {
					println(format_dev_step(2, 4, 'Rebuilt backend', re_sw.elapsed().milliseconds()))
					restart = true
				} else {
					eprintln('rebuild failed (exit ${re_code}); waiting for next file change...')
					for {
						if dev_signal_requested() {
							return 0
						}
						_ = watcher.wait_tick(150)
						if dev_signal_requested() {
							return 0
						}
						watcher.refresh_dirs(plan.project_dir, plan.watch_paths, plan.watch_ignore)
						poll := collect_watch_snapshot_with_config(plan.project_dir, plan.watch_paths,
							plan.watch_ignore)
						if snapshots_changed(snap, poll) {
							snap = poll.clone()
							retry_sw := time.new_stopwatch()
							if run_build_plan(bplan) == 0 {
								println(format_dev_step(2, 4, 'Rebuilt backend', retry_sw.elapsed().milliseconds()))
								restart = true
								break
							}
						}
					}
				}
				break
			}
		}
		if !restart {
			child.wait()
			code := child.code
			child.close()
			child_state.active = false
			child_state.reaped = true
			child_state.closed = true
			child_state.proc = unsafe { nil }
			if dev_signal_requested() {
				return 0
			}
			return code
		}
	}
	return 0
}

// mobile_package_config_for_project builds a `bundler.PackageConfig` populated
// with mobile metadata from `VulpiProjectConfig` and `v.mod`.
pub fn mobile_package_config_for_project(project_dir string, project_name string, cfg VulpiProjectConfig, dev_cleartext bool) bundler.PackageConfig {
	vmod := os.read_file(os.join_path(project_dir, 'v.mod')) or { '' }
	ver := if cfg.version != '' {
		cfg.version
	} else {
		pv := parse_vmod_field(vmod, 'version')
		if pv != '' { pv } else { '0.1.0' }
	}
	desc := if cfg.description != '' {
		cfg.description
	} else {
		parse_vmod_field(vmod, 'description')
	}
	icon := if cfg.bundle.icon != '' {
		cfg.bundle.icon
	} else {
		find_bundle_icon(project_dir, project_name)
	}
	dist_rel := resolve_dist_dir(project_dir, cfg)
	bid := if cfg.mobile.bundle_id != '' {
		cfg.mobile.bundle_id
	} else if cfg.bundle.bundle_id != '' {
		cfg.bundle.bundle_id
	} else {
		cfg.app_id
	}
	return bundler.PackageConfig{
		name:                         project_name.to_lower()
		version:                      ver
		binary:                       platform_binary_output(project_name, 'release', false)
		icon:                         icon
		description:                  desc
		bundle_id:                    bid
		architecture:                 cfg.bundle.architecture
		codesign_identity:            cfg.bundle.codesign_identity
		entitlements:                 cfg.bundle.entitlements
		resources_dir:                dist_rel
		resources:                    cfg.bundle.resources
		info_plist_merge:             cfg.bundle.info_plist_merge
		info_plist_extra:             cfg.bundle.info_plist_extra
		copyright:                    cfg.bundle.copyright
		adhoc_sign:                   cfg.bundle.adhoc_sign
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
		ios_bundle_id:                cfg.mobile.ios.bundle_id
		ios_deployment_target:        cfg.mobile.ios.deployment_target
		ios_team_id:                  cfg.mobile.ios.team_id
		android_keystore_path:        cfg.mobile.android.keystore_path
		android_keystore_env:         cfg.mobile.android.keystore_env
		android_key_alias:            cfg.mobile.android.key_alias
		android_play_app_signing:     cfg.mobile.android.play_app_signing
		android_reproducible_foss:    cfg.mobile.android.reproducible_foss
		ios_signing_identity:         cfg.mobile.ios.signing_identity
		ios_provisioning_profile:     cfg.mobile.ios.provisioning_profile
		ios_export_method:            cfg.mobile.ios.export_method
		ios_upload_testflight:        cfg.mobile.ios.upload_testflight
		ios_notarize:                 cfg.mobile.ios.notarize
		dev_cleartext_traffic:        dev_cleartext
	}
}

// build_mobile_artifact executes the Android APK or iOS `.app`/`.ipa` build
// for a mobile `BuildPlan` and returns the created artifact path.
pub fn build_mobile_artifact(plan BuildPlan) !string {
	cfg := load_project_config(plan.project_dir) or { VulpiProjectConfig{} }
	is_release := plan.profile == 'release'
	pkg_cfg := mobile_package_config_for_project(plan.project_dir, plan.project_name, cfg,
		!is_release)
	v_target := v_compile_target(plan.entry)
	return match plan.target {
		'android' {
			out_dir := os.join_path(plan.project_dir, 'target', 'mobile', 'android')
			pkg_cfg.build_android_apk(plan.project_dir, v_target, out_dir, is_release)!
		}
		'ios-sim' {
			out_dir := os.join_path(plan.project_dir, 'target', 'mobile', 'ios-sim')
			pkg_cfg.build_ios_app(plan.project_dir, v_target, out_dir, true, false, is_release)!
		}
		'ios' {
			out_dir := os.join_path(plan.project_dir, 'target', 'mobile', 'ios')
			pkg_cfg.build_ios_app(plan.project_dir, v_target, out_dir, false, true, is_release)!
		}
		else {
			return error('unsupported mobile target: ${plan.target}')
		}
	}
}
