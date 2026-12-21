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
	// output is the binary path relative to project_dir.
	output string
	// build_cmd is the argv array executed first, in project_dir.
	build_cmd []string
	// run_cmd is the argv array executed after a successful build.
	run_cmd []string
	// before_dev_cmd is the optional frontend dev-server command (`build.beforeDevCommand`).
	before_dev_cmd string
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
	if target in ['android', 'ios', 'ios-sim'] {
		return make_mobile_build_plan(project_dir, project_name, entry, profile, target)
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
	if target != '' && target !in ['linux', 'macos', 'windows', 'android', 'ios', 'ios-sim'] {
		return error('unknown target OS: ${target} (want linux, macos, windows, android, ios, or ios-sim)')
	}
	eff_target := if target != '' {
		target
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
					// Limit C optimization time on clean builds and recompiles.
					cmd << '-O1 -ffunction-sections -fdata-sections -fno-lto'
					// WebKitGTK pulls in GModule's --export-dynamic via libsoup.
					// Exporting every global keeps unused sections live even with
					// --gc-sections. Override it after the pkg-config flags.
					cmd << '-ldflags'
					cmd << '-Wl,--gc-sections,--no-export-dynamic'
				}
			}
			'macos' {
				if norm_cc != 'tcc' {
					cmd << '-cflags'
					// Native Apple Clang can remove unused code across modules.
					// Keep the existing flags for other compilers and cross builds.
					lto := if host_os_name() == 'macos' && norm_cc in ['', 'clang'] {
						'-flto=thin'
					} else {
						'-fno-lto'
					}
					cmd << '-Os -ffunction-sections -fdata-sections ${lto}'
					cmd << '-ldflags'
					cmd << '-Wl,-dead_strip'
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
	if target != '' {
		cmd << '-os'
		cmd << target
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

// make_check_plan builds a CheckPlan without touching the filesystem.
pub fn make_check_plan(project_dir string, project_name string) CheckPlan {
	return CheckPlan{
		project_dir:  project_dir
		project_name: project_name
		fmt_cmd:      ['v', 'fmt', '-verify', '.']
		test_cmd:     ['v', 'test', '.']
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
	if profile == '' && target == '' && entry_arg == '.' {
		return make_build_plan(abs_dir, name)
	}
	return make_build_plan_with_options(abs_dir, name, entry_arg, profile, target, host_is_windows())!
}

// dev_plan validates dir and returns its DevPlan.
pub fn dev_plan(dir string) !DevPlan {
	return dev_plan_with_options(dir, false)!
}

// dev_plan_with_options validates `dir` and builds a `DevPlan`.
pub fn dev_plan_with_options(dir string, devtools bool) !DevPlan {
	abs_dir, name, cfg, entry_file := resolve_project_details(dir)!
	entry_arg := if cfg.entry != '' { entry_file } else { '.' }
	if entry_arg == '.' && cfg.dev_url == '' && cfg.before_dev_command == '' && !devtools {
		return make_dev_plan(abs_dir, name)
	}
	base := make_dev_plan_with_options(abs_dir, name, entry_arg, cfg.dev_url, devtools,
		host_is_windows())
	return DevPlan{
		project_dir:    base.project_dir
		project_name:   base.project_name
		entry:          base.entry
		dev_url:        base.dev_url
		devtools:       base.devtools
		output:         base.output
		build_cmd:      base.build_cmd
		run_cmd:        base.run_cmd
		before_dev_cmd: cfg.before_dev_command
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

// run_build_plan prepares output dirs, runs configured frontend build,
// embeds `dist/` assets into `vulpi://app/`, stages Windows WebView2 shim/DLL,
// executes `plan.build_cmd`, and strips host release binaries when `strip` is available.
pub fn run_build_plan(plan BuildPlan) int {
	out_abs := os.join_path(plan.project_dir, plan.output)
	os.mkdir_all(os.dir(out_abs)) or {
		eprintln('error: cannot create output directory in ${plan.project_dir}: ${err.msg()}')
		return 1
	}
	cfg := load_project_config(plan.project_dir) or { VulpiProjectConfig{} }
	run_frontend_build_if_configured(plan.project_dir, cfg) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	dist_rel := resolve_dist_dir(plan.project_dir, cfg)
	if dist_rel != '' {
		entry_file := if plan.entry != '.' { plan.entry } else { 'main.v' }
		generate_embedded_assets_file(plan.project_dir, entry_file, dist_rel, plan.output) or {
			eprintln('error: asset embedding failed: ${err.msg()}')
			return 1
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
	mut extra_env := map[string]string{}
	if plan.target in ['', 'windows'] {
		vmodules_override := prepare_windows_build(plan.project_dir, plan.output) or {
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
	if plan.profile == 'release' && (plan.target == '' || plan.target == host_os_name()) {
		strip_exe := os.find_abs_path_of_executable('strip') or { '' }
		if strip_exe == '' {
			eprintln('notice: strip executable not found in PATH; skipping binary strip for ${plan.output}')
		} else {
			eff_target := if plan.target != '' { plan.target } else { host_os_name() }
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

// collect_watch_snapshot captures deterministic `relpath -> mtime:size` state
// for V/config files inside `project_dir` (excluding `target`, `node_modules`,
// `.git`, `.vulpi`, and generated `vulpi_assets_gen.v`).
pub fn collect_watch_snapshot(project_dir string) map[string]string {
	mut snap := map[string]string{}
	walk_watch_dir(project_dir, '', mut snap)
	return snap
}

fn walk_watch_dir(base string, sub string, mut snap map[string]string) {
	cur := if sub == '' { base } else { os.join_path(base, sub) }
	entries := os.ls(cur) or { return }
	for entry in entries {
		if entry in ['.git', 'target', 'node_modules', '.vulpi', 'vulpi_assets_gen.v'] {
			continue
		}
		rel := if sub == '' { entry } else { '${sub}/${entry}' }
		full := os.join_path(base, rel)
		if os.is_dir(full) {
			walk_watch_dir(base, rel, mut snap)
		} else if os.is_file(full)
			&& (entry.ends_with('.v') || entry == 'v.mod' || entry == 'vulpi.config.json'
				|| entry == 'vulpi.capabilities.json') {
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
	if !os.is_dir(project_dir) {
		return error('project directory not found: ${project_dir}')
	}
	shell_exe := $if windows { 'cmd' } $else { '/bin/sh' }
	shell_args := $if windows { ['/C', trimmed] } $else { ['-c', trimmed] }
	mut proc := os.new_process(shell_exe)
	proc.use_pgroup = true
	proc.set_args(shell_args)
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
	if proc.pid > 0 {
		proc.signal_pgkill()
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

// run_dev_loop coordinates `.vulpi/dev-url` HMR metadata, spawns `beforeDevCommand`
// with process-group cleanup, builds the project, runs the binary with inherited
// parent environment plus `VULPI_DEVTOOLS=1` / `VULPI_DEV_URL`, and watches source
// files to rebuild and restart on changes.
pub fn run_dev_loop(plan DevPlan, devtools bool) int {
	if plan.dev_url != '' {
		write_dev_url_marker(plan.project_dir, plan.dev_url) or {
			eprintln('warning: could not write .vulpi/dev-url: ${err.msg()}')
		}
		defer {
			remove_dev_url_marker(plan.project_dir)
		}
	}
	mut before_proc := &os.Process(unsafe { nil })
	if plan.before_dev_cmd.trim_space() != '' {
		before_proc = start_before_dev_command(plan.project_dir, plan.before_dev_cmd) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
	}
	defer {
		if before_proc != unsafe { nil } {
			stop_before_dev_command(mut before_proc)
		}
	}
	if before_proc != unsafe { nil } && plan.dev_url.trim_space() != '' {
		wait_for_dev_url_ready(plan.dev_url, 30000, mut before_proc) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
	}
	build := make_build_plan_with_options(plan.project_dir, plan.project_name, plan.entry,
		'dev', '', host_is_windows()) or {
		make_build_plan(plan.project_dir, plan.project_name)
	}
	build_code := run_build_plan(BuildPlan{
		project_dir:  plan.project_dir
		project_name: plan.project_name
		entry:        plan.entry
		profile:      'dev'
		output:       plan.output
		build_cmd:    plan.build_cmd
	})
	if build_code != 0 {
		return build_code
	}
	_ = build
	mut snap := collect_watch_snapshot(plan.project_dir)
	bin_abs := os.join_path(plan.project_dir, plan.output)
	for {
		println('running ${plan.output}')
		mut child := os.new_process(bin_abs)
		child.set_work_folder(plan.project_dir)
		env_map := dev_child_environment(os.environ(), plan.dev_url, devtools)
		child.set_environment(env_map)
		child.run()
		mut restart := false
		for child.is_alive() {
			time.sleep(500 * time.millisecond)
			next_snap := collect_watch_snapshot(plan.project_dir)
			if snapshots_changed(snap, next_snap) {
				snap = next_snap.clone()
				println('change detected; rebuilding ${plan.project_name}...')
				child.signal_term()
				time.sleep(150 * time.millisecond)
				if child.is_alive() {
					child.signal_kill()
				}
				child.wait()
				child.close()
				re_code := run_build_plan(BuildPlan{
					project_dir:  plan.project_dir
					project_name: plan.project_name
					entry:        plan.entry
					profile:      'dev'
					output:       plan.output
					build_cmd:    plan.build_cmd
				})
				if re_code == 0 {
					restart = true
				} else {
					eprintln('rebuild failed (exit ${re_code}); waiting for next file change...')
					for {
						time.sleep(500 * time.millisecond)
						poll := collect_watch_snapshot(plan.project_dir)
						if snapshots_changed(snap, poll) {
							snap = poll.clone()
							if run_build_plan(BuildPlan{
								project_dir:  plan.project_dir
								project_name: plan.project_name
								entry:        plan.entry
								profile:      'dev'
								output:       plan.output
								build_cmd:    plan.build_cmd
							}) == 0 {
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
