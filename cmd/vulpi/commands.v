// Subcommand implementations for `run`, `test`, `package`, `lint`, `plugin`,
// `permissions`, `update`, `migrate`, `benchmark`, `clean`, `codegen`, and `init`.
module main

import json2
import os
import time
import vulpi.bundler
import vulpi.capabilities
import vulpi.ipc
import vulpi.updater

// OfficialPluginInfo describes one official non-reserved Vulpi plugin.
pub struct OfficialPluginInfo {
pub:
	// name is the short plugin identifier (e.g. `fs`, `storage`).
	name string
	// module_path is the V import path (`vulpi.plugins.<name>`).
	module_path string
	// npm_package is the corresponding `@vulpi-apps/plugin-*` package.
	npm_package string
	// description summarizes the plugin's capabilities.
	description string
}

// official_plugins returns the catalog of official non-reserved Vulpi plugins.
pub fn official_plugins() []OfficialPluginInfo {
	return [
		OfficialPluginInfo{
			name:        'fs'
			module_path: 'vulpi.plugins.fs'
			npm_package: '@vulpi-apps/plugin-fs'
			description: 'Scoped filesystem read/write/list/stat/mkdir/remove/copy/binary'
		},
		OfficialPluginInfo{
			name:        'storage'
			module_path: 'vulpi.plugins.storage'
			npm_package: '@vulpi-apps/plugin-storage'
			description: 'Scoped plain JSON key-value persistence'
		},
		OfficialPluginInfo{
			name:        'http'
			module_path: 'vulpi.plugins.http'
			npm_package: '@vulpi-apps/plugin-http'
			description: 'Allowlisted HTTP/HTTPS client with streaming size caps'
		},
		OfficialPluginInfo{
			name:        'log'
			module_path: 'vulpi.plugins.log'
			npm_package: '@vulpi-apps/plugin-log'
			description: 'Structured logging with rotating file sink and secret redaction'
		},
		OfficialPluginInfo{
			name:        'osinfo'
			module_path: 'vulpi.plugins.osinfo'
			npm_package: '@vulpi-apps/plugin-os'
			description: 'Host OS, architecture, CPU/memory stats, and standard dirs'
		},
		OfficialPluginInfo{
			name:        'i18n'
			module_path: 'vulpi.plugins.i18n'
			npm_package: '@vulpi-apps/plugin-i18n'
			description: 'Native OS locale, language, region, and timezone detection'
		},
		OfficialPluginInfo{
			name:        'localhost'
			module_path: 'vulpi.plugins.localhost'
			npm_package: '@vulpi-apps/plugin-localhost'
			description: 'Explicitly loopback-bound asset and OAuth callback server'
		},
		OfficialPluginInfo{
			name:        'oauth'
			module_path: 'vulpi.plugins.oauth'
			npm_package: '@vulpi-apps/plugin-oauth'
			description: 'System-browser OAuth 2.0 PKCE (S256) flow helper'
		},
		OfficialPluginInfo{
			name:        'power'
			module_path: 'vulpi.plugins.power'
			npm_package: '@vulpi-apps/plugin-power'
			description: 'Battery level, AC status, and thermal state queries'
		},
		OfficialPluginInfo{
			name:        'connectivity'
			module_path: 'vulpi.plugins.connectivity'
			npm_package: '@vulpi-apps/plugin-connectivity'
			description: 'Online/offline status and local network interface metadata'
		},
		OfficialPluginInfo{
			name:        'printing'
			module_path: 'vulpi.plugins.printing'
			npm_package: '@vulpi-apps/plugin-printing'
			description: 'Webview print and PDF export hook interface'
		},
		OfficialPluginInfo{
			name:        'process_info'
			module_path: 'vulpi.plugins.process_info'
			npm_package: '@vulpi-apps/plugin-process-info'
			description: 'Current process PID, uptime, executable, and RSS memory'
		},
		OfficialPluginInfo{
			name:        'confinement'
			module_path: 'vulpi.plugins.confinement'
			npm_package: '@vulpi-apps/plugin-confinement'
			description: 'OS-level process confinement discovery and fail-closed enforcement'
		},
		OfficialPluginInfo{
			name:        'opener'
			module_path: 'vulpi.plugins.opener'
			npm_package: '@vulpi-apps/plugin-opener'
			description: 'Scoped external URL, local file open, and file manager reveal'
		},
		OfficialPluginInfo{
			name:        'idle'
			module_path: 'vulpi.plugins.idle'
			npm_package: '@vulpi-apps/plugin-idle'
			description: 'OS user inactivity duration queries'
		},
		OfficialPluginInfo{
			name:        'paths'
			module_path: 'vulpi.plugins.paths'
			npm_package: '@vulpi-apps/plugin-paths'
			description: 'Standard OS app directories and scoped resource resolution'
		},
		OfficialPluginInfo{
			name:        'haptics'
			module_path: 'vulpi.plugins.haptics'
			npm_package: '@vulpi-apps/plugin-haptics'
			description: 'Mobile tactile impact, notification, selection, and vibration haptics'
		},
		OfficialPluginInfo{
			name:        'share'
			module_path: 'vulpi.plugins.share'
			npm_package: '@vulpi-apps/plugin-share'
			description: 'Native mobile share sheet for text, URLs, and scoped files'
		},
		OfficialPluginInfo{
			name:        'biometrics'
			module_path: 'vulpi.plugins.biometrics'
			npm_package: '@vulpi-apps/plugin-biometrics'
			description: 'Mobile biometric availability and OS authentication prompts'
		},
		OfficialPluginInfo{
			name:        'geolocation'
			module_path: 'vulpi.plugins.geolocation'
			npm_package: '@vulpi-apps/plugin-geolocation'
			description: 'Mobile GPS and network geolocation queries and streaming watches'
		},
		OfficialPluginInfo{
			name:        'keyboard'
			module_path: 'vulpi.plugins.keyboard'
			npm_package: '@vulpi-apps/plugin-keyboard'
			description: 'Mobile soft-keyboard visibility control, resize modes, and height events'
		},
		OfficialPluginInfo{
			name:        'camera'
			module_path: 'vulpi.plugins.camera'
			npm_package: '@vulpi-apps/plugin-camera'
			description: 'Mobile photo capture, library picker, and native QR/barcode scanning'
		},
		OfficialPluginInfo{
			name:        'push'
			module_path: 'vulpi.plugins.push'
			npm_package: '@vulpi-apps/plugin-push'
			description: 'Native remote push notifications (UnifiedPush, APNs, FCM) with RFC 8291 encrypted payload passthrough'
		},
	]
}

// reserved_native_plugin_names lists the 14 reserved native capability names
// managed natively by `vulpi.webview` / `@medvednikov` rather than third-party plugins.
pub const reserved_native_plugin_names = ['tray', 'menu', 'menus', 'dialog', 'dialogs', 'clipboard',
	'notification', 'notifications', 'shortcut', 'shortcuts', 'global-shortcuts', 'shell', 'sidecar',
	'sql', 'sqlite', 'secure-storage', 'deep-link', 'deep-links', 'autostart', 'single-instance',
	'window-state', 'dnd', 'drag-and-drop', 'file-drop']

// default_package_format returns the host OS default package format for `vulpi package`.
pub fn default_package_format() string {
	$if linux {
		return 'deb'
	} $else $if macos {
		return 'dmg'
	} $else $if windows {
		return 'nsis'
	}
	return 'bundle'
}

// handle_run executes `vulpi run [path] [--json]`.
pub fn handle_run(parsed ParsedArgs) int {
	abs_dir, name, cfg, entry_file := resolve_project_details(parsed.path) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	entry_arg := if cfg.entry != '' { entry_file } else { '.' }
	build := make_build_plan_with_options(abs_dir, name, entry_arg, 'release', '', host_is_windows()) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	run_bin := if host_is_windows() { build.output } else { './${build.output}' }
	if parsed.json {
		println('{"command":"run","project_dir":"${json_escape(abs_dir)}","project_name":"${json_escape(name)}","binary":"${json_escape(build.output)}","run_cmd":["${json_escape(run_bin)}"],"plan_only":true}')
		return 0
	}
	bin_abs := os.join_path(abs_dir, build.output)
	if !os.is_file(bin_abs) {
		println('building ${name} -> ${build.output}')
		code := run_build_plan(build)
		if code != 0 {
			return code
		}
	}
	println('running ${build.output}')
	return run_exec_in(abs_dir, [run_bin])
}

// handle_test executes `vulpi test [path] [--prod] [--json]`.
pub fn handle_test(parsed ParsedArgs) int {
	abs_dir := os.abs_path(parsed.path)
	if !os.is_dir(abs_dir) {
		eprintln('error: project directory not found: ${parsed.path}')
		return 1
	}
	bin_test := os.join_path(abs_dir, 'bin', 'test')
	mut test_cmd := []string{}
	if os.is_file(bin_test) && os.is_file(os.join_path(abs_dir, 'v.mod')) {
		test_cmd << bin_test
		if parsed.profile == 'release' {
			test_cmd << '--prod'
		}
	} else {
		_, _, cfg, entry_file := resolve_project_details(abs_dir) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		_ = cfg
		ensure_empty_assets_stub(abs_dir, entry_file, false) or {
			eprintln('error: could not prepare vulpi_assets_gen.v stub: ${err.msg()}')
			return 1
		}
		_, test_targets := discover_check_v_targets(abs_dir)
		test_cmd << 'v'
		test_cmd << '-no-parallel'
		if parsed.profile == 'release' {
			test_cmd << '-prod'
		}
		test_cmd << 'test'
		if test_targets.len > 0 {
			test_cmd << test_targets
		} else {
			test_cmd << '.'
		}
	}
	code := run_exec_in(abs_dir, test_cmd)
	if parsed.json {
		println('{"command":"test","ok":${code == 0},"exit_code":${code},"project_dir":"${json_escape(abs_dir)}","cmd":${json_string_array(test_cmd)}}')
	}
	return code
}

// handle_package executes `vulpi package [path] [--format <fmt>] [--json]`.
pub fn handle_package(parsed ParsedArgs) int {
	format := if parsed.format == '' { default_package_format() } else { parsed.format }
	plan := bundle_plan_format(parsed.path, format) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	if parsed.json {
		println(bundle_plan_json(plan).replace('"command":"bundle"', '"command":"package"'))
		return 0
	}
	written := run_bundle_plan_format_with_options(plan, parsed.no_sign) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	out_dir := os.join_path(plan.project_dir, plan.output)
	mut artifact_rels := []string{}
	mut hashes := map[string]string{}
	for item in written {
		rel := if os.is_abs_path(item) {
			item.replace(out_dir.trim_right('/') + '/', '').replace(out_dir.trim_right('\\') + '\\',
				'')
		} else {
			item
		}
		full := if os.is_abs_path(item) { item } else { os.join_path(out_dir, item) }
		if os.is_file(full) {
			if digest := bundler.compute_sha256_file(full) {
				artifact_rels << rel
				hashes[rel] = digest
			}
		}
	}
	if artifact_rels.len > 0 {
		sums_path := os.join_path(out_dir, 'SHA256SUMS')
		bundler.write_sha256sums(out_dir, artifact_rels, sums_path) or {
			eprintln('warning: failed writing SHA256SUMS: ${err.msg()}')
		}
		cfg := bundle_config(plan)
		if cdx := cfg.generate_cyclonedx_sbom(hashes) {
			os.write_file(os.join_path(out_dir, '${plan.package_name}-sbom.cdx.json'), cdx) or {}
		}
		if spdx := cfg.generate_spdx_sbom(hashes) {
			os.write_file(os.join_path(out_dir, '${plan.package_name}-sbom.spdx.json'),
				spdx) or {}
		}
	}
	for p in written {
		println(p)
	}
	return 0
}

// LintResult captures the outcome of one `vulpi lint` sub-check.
pub struct LintCheckResult {
pub:
	// name is the check identifier.
	name string
	// ok reports whether the check succeeded.
	ok bool
	// detail holds diagnostic output or status text.
	detail string
}

// audit_public_docs_script_path returns the path to `tools/audit_public_docs.vsh` under `project_dir`.
pub fn audit_public_docs_script_path(project_dir string) string {
	return os.join_path(project_dir, 'tools', 'audit_public_docs.vsh')
}

// audit_public_docs_cmd builds the argv array to run `audit_script` in summary mode.
pub fn audit_public_docs_cmd(audit_script string) []string {
	v_exe := os.find_abs_path_of_executable('v') or { 'v' }
	return [v_exe, '-no-parallel', 'run', audit_script, '--summary']
}

// run_lint_checks runs fmt, vet, public docs audit (if present), and manifest
// validation inside `project_dir`.
pub fn run_lint_checks(project_dir string) ![]LintCheckResult {
	abs_dir := os.abs_path(project_dir)
	if !os.is_dir(abs_dir) {
		return error('project directory not found: ${project_dir}')
	}
	mut results := []LintCheckResult{}

	// 1. v fmt -verify .
	fmt_code := run_exec_in(abs_dir, ['v', '-no-parallel', 'fmt', '-verify', '.'])
	results << LintCheckResult{
		name:   'v_fmt'
		ok:     fmt_code == 0
		detail: if fmt_code == 0 { 'formatted cleanly' } else { 'v fmt -verify exited ${fmt_code}' }
	}

	// 2. v vet .
	vet_code := run_exec_in(abs_dir, ['v', '-no-parallel', 'vet', '.'])
	results << LintCheckResult{
		name:   'v_vet'
		ok:     vet_code == 0
		detail: if vet_code == 0 { 'v vet passed' } else { 'v vet exited ${vet_code}' }
	}

	// 3. audit_public_docs.vsh if present
	audit_script := audit_public_docs_script_path(abs_dir)
	if os.is_file(audit_script) {
		audit_code := run_exec_in(abs_dir, audit_public_docs_cmd(audit_script))
		results << LintCheckResult{
			name:   'public_docs'
			ok:     audit_code == 0
			detail: if audit_code == 0 {
				'missing_public_docs=0'
			} else {
				'audit_public_docs.vsh exited ${audit_code}'
			}
		}
	}

	// 4. Manifest + JSON Schema validation if vulpi.config.json / capabilities exist
	for mfile in ['vulpi.config.json', 'vulpi.capabilities.json'] {
		mp := os.join_path(abs_dir, mfile)
		if os.is_file(mp) {
			raw := os.read_file(mp) or { '' }
			mut ok := true
			mut detail := '${mfile} valid'
			capabilities.load_manifest_json(raw) or {
				ok = false
				detail = err.msg()
			}
			results << LintCheckResult{
				name:   'manifest_${mfile}'
				ok:     ok
				detail: detail
			}
			schema_name := if mfile == 'vulpi.config.json' { 'config' } else { 'capabilities' }
			issues := validate_json_against_schema(raw, schema_name, mfile)
			results << LintCheckResult{
				name:   'schema_${mfile}'
				ok:     issues.len == 0
				detail: if issues.len == 0 {
					'${mfile} matches Draft 2020-12 schema'
				} else {
					'${issues[0].path}: ${issues[0].message}'
				}
			}
		}
	}
	return results
}

// handle_lint executes `vulpi lint [path] [--json]`.
pub fn handle_lint(parsed ParsedArgs) int {
	checks := run_lint_checks(parsed.path) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	mut all_ok := true
	for c in checks {
		if !c.ok {
			all_ok = false
		}
	}
	if parsed.json {
		mut parts := []string{}
		for c in checks {
			parts << '{"name":"${json_escape(c.name)}","ok":${c.ok},"detail":"${json_escape(c.detail)}"}'
		}
		println('{"command":"lint","ok":${all_ok},"checks":[${parts.join(',')}]}')
	} else {
		for c in checks {
			tag := if c.ok { 'ok' } else { 'FAIL' }
			println('  [${tag}] ${c.name}: ${c.detail}')
		}
	}
	return if all_ok { 0 } else { 1 }
}

// handle_plugin executes `vulpi plugin <list|search|add|remove|update> [arg] [path] [--json]`.
pub fn handle_plugin(parsed ParsedArgs) int {
	sub := if parsed.subcommand == '' { 'list' } else { parsed.subcommand }
	match sub {
		'list' {
			catalog := official_plugins()
			mut installed := []string{}
			if os.is_dir(os.abs_path(parsed.path)) {
				if cfg := load_project_config(os.abs_path(parsed.path)) {
					installed = cfg.plugins.clone()
				}
			}
			if parsed.json {
				mut items := []string{}
				for p in catalog {
					items << '{"name":"${json_escape(p.name)}","module":"${json_escape(p.module_path)}","npm":"${json_escape(p.npm_package)}","installed":${p.name in installed},"description":"${json_escape(p.description)}"}'
				}
				println('{"command":"plugin","action":"list","plugins":[${items.join(',')}]}')
			} else {
				println('official non-reserved plugins:')
				for p in catalog {
					mark := if p.name in installed { ' [installed]' } else { '' }
					println('  ${p.name}${mark} (${p.module_path}) - ${p.description}')
				}
			}
			return 0
		}
		'search' {
			query := parsed.target.to_lower()
			catalog := official_plugins()
			mut matches := []OfficialPluginInfo{}
			for p in catalog {
				if query == '' || p.name.to_lower().contains(query)
					|| p.description.to_lower().contains(query) {
					matches << p
				}
			}
			if parsed.json {
				mut items := []string{}
				for p in matches {
					items << '{"name":"${json_escape(p.name)}","module":"${json_escape(p.module_path)}","npm":"${json_escape(p.npm_package)}","description":"${json_escape(p.description)}"}'
				}
				println('{"command":"plugin","action":"search","query":"${json_escape(query)}","plugins":[${items.join(',')}]}')
			} else {
				for p in matches {
					println('  ${p.name}: ${p.description} (${p.module_path})')
				}
			}
			return 0
		}
		'add', 'remove', 'update' {
			plugin_name := parsed.target.trim_space()
			if sub != 'update' && plugin_name == '' {
				eprintln('error: plugin ${sub} requires a plugin name')
				return 2
			}
			if plugin_name in reserved_native_plugin_names {
				eprintln('error: "${plugin_name}" is a reserved native capability built into vulpi.webview (not an external plugin)')
				return 1
			}
			if sub == 'add' && !is_official_plugin(plugin_name) {
				eprintln('error: unknown official plugin "${plugin_name}" (run `vulpi plugin list` to inspect available plugins)')
				return 1
			}
			abs_dir := os.abs_path(parsed.path)
			vmod_path := os.join_path(abs_dir, 'v.mod')
			if !os.is_file(vmod_path) {
				eprintln('error: missing v.mod in project directory: ${abs_dir}')
				return 1
			}
			updated := mutate_project_plugins(abs_dir, sub, plugin_name) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.json {
				println('{"command":"plugin","action":"${sub}","plugin":"${json_escape(plugin_name)}","plugins":${json_string_array(updated)}}')
			} else {
				println('plugin ${sub} complete; configured plugins: ${updated.join(', ')}')
			}
			return 0
		}
		else {
			eprintln('error: unknown plugin subcommand: ${sub} (want list, search, add, remove, or update)')
			return 2
		}
	}
}

fn is_official_plugin(name string) bool {
	for p in official_plugins() {
		if p.name == name {
			return true
		}
	}
	return false
}

// mutate_project_plugins updates `"plugins"` in `vulpi.config.json` and
// ensures `v.mod` lists the `vulpi` dependency when adding plugins.
pub fn mutate_project_plugins(project_dir string, action string, plugin_name string) ![]string {
	cfg_path := os.join_path(project_dir, 'vulpi.config.json')
	mut root := map[string]json2.Any{}
	if os.is_file(cfg_path) {
		raw := os.read_file(cfg_path)!
		decoded := json2.decode[json2.Any](raw.trim_space()) or {
			return error('invalid vulpi.config.json: ${err.msg()}')
		}
		root = decoded.as_map()
	} else {
		root[r'$schema'] = json2.Any(vulpi_config_schema_uri)
	}
	mut current := cfg_str_list(root, 'plugins')
	match action {
		'add' {
			if plugin_name !in current {
				current << plugin_name
			}
			ensure_vmod_vulpi_dep(os.join_path(project_dir, 'v.mod'))!
		}
		'remove' {
			current = current.filter(it != plugin_name)
		}
		'update' {
			// Verify all declared plugins are valid official plugins
			for p in current {
				if !is_official_plugin(p) {
					return error('unknown plugin in vulpi.config.json: "${p}"')
				}
			}
			ensure_vmod_vulpi_dep(os.join_path(project_dir, 'v.mod'))!
		}
		else {}
	}
	mut arr := []json2.Any{cap: current.len}
	for p in current {
		arr << json2.Any(p)
	}
	root['plugins'] = json2.Any(arr)
	os.write_file(cfg_path, json2.encode(root, prettify: true, indent_string: '  '))!
	return current
}

fn ensure_vmod_vulpi_dep(vmod_path string) ! {
	content := os.read_file(vmod_path)!
	if content.contains('vulpi-apps/vulpi') || content.contains("'vulpi'") {
		return
	}
	if content.contains('dependencies: []') {
		updated := content.replace('dependencies: []', "dependencies: ['https://github.com/vulpi-apps/vulpi']")
		os.write_file(vmod_path, updated)!
	}
}

// handle_permissions executes `vulpi permissions <validate|inspect|scaffold> [path] [--json]`.
pub fn handle_permissions(parsed ParsedArgs) int {
	sub := if parsed.subcommand == '' { 'inspect' } else { parsed.subcommand }
	abs_dir := os.abs_path(parsed.path)
	match sub {
		'scaffold' {
			out_path := os.join_path(abs_dir, 'vulpi.capabilities.json')
			template := default_capabilities_manifest_json(abs_dir)
			if os.is_file(out_path) {
				eprintln('error: ${out_path} already exists')
				return 1
			}
			os.mkdir_all(abs_dir) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			os.write_file(out_path, template) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.json {
				println('{"command":"permissions","action":"scaffold","path":"${json_escape(out_path)}"}')
			} else {
				println(out_path)
			}
			return 0
		}
		'validate', 'inspect' {
			mut manifest_path := ''
			for cand in ['vulpi.capabilities.json', 'vulpi.config.json'] {
				p := os.join_path(abs_dir, cand)
				if os.is_file(p) {
					manifest_path = p
					break
				}
			}
			if manifest_path == '' {
				// Deny-by-default empty manifest when only v.mod is present
				if os.is_file(os.join_path(abs_dir, 'v.mod')) {
					vmod := os.read_file(os.join_path(abs_dir, 'v.mod')) or { '' }
					caps := parse_vmod_capabilities(vmod)
					if parsed.json {
						println('{"command":"permissions","action":"${sub}","ok":true,"policy":"deny-by-default","capabilities":${json_string_array(caps)}}')
					} else {
						println('policy: deny-by-default (no manifest file; v.mod grants: ${if caps.len > 0 {
							caps.join(', ')
						} else {
							'none'
						}})')
					}
					return 0
				}
				eprintln('error: no vulpi.capabilities.json, vulpi.config.json, or v.mod found in ${abs_dir}')
				return 1
			}
			raw := os.read_file(manifest_path) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			rel_name := os.base(manifest_path)
			schema_name := if rel_name == 'vulpi.config.json' { 'config' } else { 'capabilities' }
			if sub == 'validate' {
				schema_issues := validate_json_against_schema(raw, schema_name, rel_name)
				if schema_issues.len > 0 {
					if parsed.json {
						println(schema_issues_json('permissions', abs_dir, rel_name,
							schema_issues))
					} else {
						for issue in schema_issues {
							eprintln('schema error (${issue.file} ${issue.path}): ${issue.message}')
						}
					}
					return 1
				}
			}
			manifest := capabilities.load_manifest_json(raw) or {
				if parsed.json {
					println('{"command":"permissions","action":"${sub}","ok":false,"error":"${json_escape(err.msg())}"}')
				} else {
					eprintln('error: ${err.msg()}')
				}
				return 1
			}
			localhost_warnings := warn_deprecated_localhost_in_raw(rel_name, raw)
			if !parsed.json {
				for w in localhost_warnings {
					eprintln('warning: ${w}')
				}
			}
			pset := manifest.to_permission_set()
			mut allow_cmds := []string{}
			for r in pset.allow {
				allow_cmds << '${r.window}:${r.command}'
			}
			mut deny_cmds := []string{}
			for r in pset.deny {
				deny_cmds << '${r.window}:${r.command}'
			}
			if parsed.json {
				println('{"command":"permissions","action":"${sub}","ok":true,"manifest":"${json_escape(manifest_path)}","allow":${json_string_array(allow_cmds)},"deny":${json_string_array(deny_cmds)},"http_allowed_hosts":${json_string_array(manifest.http_allowed_hosts)},"path_scopes":${json_string_array(manifest.path_scopes)},"allowed_origins":${json_string_array(manifest.allowed_origins)},"warnings":${json_string_array(localhost_warnings)}}')
			} else {
				println('manifest: ${manifest_path}')
				println('policy: deny-by-default')
				println('allow: ${if allow_cmds.len > 0 { allow_cmds.join(', ') } else { 'none' }}')
				println('deny: ${if deny_cmds.len > 0 { deny_cmds.join(', ') } else { 'none' }}')
				println('http_allowed_hosts: ${if manifest.http_allowed_hosts.len > 0 {
					manifest.http_allowed_hosts.join(', ')
				} else {
					'none'
				}}')
				println('path_scopes: ${if manifest.path_scopes.len > 0 {
					manifest.path_scopes.join(', ')
				} else {
					'none'
				}}')
			}
			return 0
		}
		else {
			eprintln('error: unknown permissions subcommand: ${sub} (want validate, inspect, or scaffold)')
			return 2
		}
	}
}

// warn_deprecated_localhost_in_raw flags deprecated `vulpi://localhost` origins (`DOC-2`).
pub fn warn_deprecated_localhost_in_raw(file_label string, raw string) []string {
	if raw.contains('vulpi://localhost') {
		return ['${file_label} uses deprecated origin "vulpi://localhost"; use "vulpi://app" instead']
	}
	return []string{}
}

// warn_deprecated_localhost_origin checks project manifests for `vulpi://localhost`.
pub fn warn_deprecated_localhost_origin(project_dir string) []string {
	abs_dir := os.abs_path(project_dir)
	mut out := []string{}
	for name in ['vulpi.capabilities.json', 'vulpi.config.json'] {
		p := os.join_path(abs_dir, name)
		if os.is_file(p) {
			raw := os.read_file(p) or { continue }
			out << warn_deprecated_localhost_in_raw(name, raw)
		}
	}
	return out
}

// project_capabilities_summary returns a project-specific capability summary when
// `vulpi.capabilities.json` or `vulpi.config.json` exists in `project_dir` (`CLI-9`).
pub fn project_capabilities_summary(project_dir string, as_json bool) ?string {
	abs_dir := os.abs_path(project_dir)
	mut manifest_path := ''
	for cand in ['vulpi.capabilities.json', 'vulpi.config.json'] {
		p := os.join_path(abs_dir, cand)
		if os.is_file(p) {
			manifest_path = p
			break
		}
	}
	if manifest_path == '' {
		return none
	}
	raw := os.read_file(manifest_path) or { return none }
	manifest := capabilities.load_manifest_json(raw) or { return none }
	pset := manifest.to_permission_set()
	mut allow_cmds := []string{}
	for r in pset.allow {
		allow_cmds << '${r.window}:${r.command}'
	}
	mut deny_cmds := []string{}
	for r in pset.deny {
		deny_cmds << '${r.window}:${r.command}'
	}
	if as_json {
		return '{"command":"capabilities","policy":"deny-by-default","manifest":"${json_escape(manifest_path)}","app_id":"${json_escape(manifest.app_id)}","allow":${json_string_array(allow_cmds)},"deny":${json_string_array(deny_cmds)},"allowed_origins":${json_string_array(manifest.allowed_origins)},"http_allowed_hosts":${json_string_array(manifest.http_allowed_hosts)},"path_scopes":${json_string_array(manifest.path_scopes)}}\n'
	}
	mut lines := []string{}
	lines << 'policy: deny-by-default'
	lines << 'manifest: ${manifest_path}'
	if manifest.app_id != '' {
		lines << 'app_id: ${manifest.app_id}'
	}
	lines << 'allow: ${if allow_cmds.len > 0 { allow_cmds.join(', ') } else { 'none' }}'
	lines << 'deny: ${if deny_cmds.len > 0 { deny_cmds.join(', ') } else { 'none' }}'
	lines << 'allowed_origins: ${if manifest.allowed_origins.len > 0 {
		manifest.allowed_origins.join(', ')
	} else {
		'none'
	}}'
	lines << 'http_allowed_hosts: ${if manifest.http_allowed_hosts.len > 0 {
		manifest.http_allowed_hosts.join(', ')
	} else {
		'none'
	}}'
	lines << 'path_scopes: ${if manifest.path_scopes.len > 0 {
		manifest.path_scopes.join(', ')
	} else {
		'none'
	}}'
	lines << 'hint: run `vulpi permissions validate` to verify schema and manifest rules'
	return lines.join('\n') + '\n'
}

// default_capabilities_manifest_json generates a minimal deny-by-default
// `vulpi.capabilities.json` template.
pub fn default_capabilities_manifest_json(project_dir string) string {
	app_name := sanitize_project_name(os.base(project_dir.trim_right('/')))
	return '{\n' +
		'  "\$schema": "${vulpi_capabilities_schema_uri}",\n' +
		'  "app_id": "dev.vulpi.${app_name}",\n' +
		'  "capabilities": {\n' +
		'    "allow": [],\n' +
		'    "deny": [],\n' +
		'    "http": { "allowed_hosts": [] },\n' +
		'    "fs": { "scopes": [] },\n' +
		'    "remote": {\n' +
		'      "allow_remote": false,\n' +
		'      "allow_insecure_http": false,\n' +
		'      "navigation_allowlist": []\n' +
		'    }\n' +
		'  }\n' +
		'}\n'
}

// handle_update executes `vulpi update <keygen|sign|verify|check> ... [--json]`.
pub fn handle_update(parsed ParsedArgs) int {
	sub := if parsed.subcommand == '' { 'check' } else { parsed.subcommand }
	match sub {
		'keygen' {
			kp := updater.generate_keypair() or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.out_path != '' {
				os.mkdir_all(parsed.out_path) or {
					eprintln('error: ${err.msg()}')
					return 1
				}
				pub_file := os.join_path(parsed.out_path, 'vulpi-update-trusted.json')
				key_file := os.join_path(parsed.out_path, 'vulpi-update.key')
				os.write_file(pub_file, '{\n  "${kp.key_id}": "${kp.public_key_hex}"\n}\n') or {
					eprintln('error: ${err.msg()}')
					return 1
				}
				os.write_file(key_file, kp.seed_hex + '\n') or {
					eprintln('error: ${err.msg()}')
					return 1
				}
				$if !windows {
					os.chmod(key_file, 0o600) or {}
				}
			}
			if parsed.json {
				println('{"command":"update","action":"keygen","key_id":"${json_escape(kp.key_id)}","public_key_hex":"${json_escape(kp.public_key_hex)}","seed_hex":"${json_escape(kp.seed_hex)}"}')
			} else {
				println('key_id: ${kp.key_id}')
				println('public_key_hex: ${kp.public_key_hex}')
				println('seed_hex: ${kp.seed_hex}')
				if parsed.out_path != '' {
					println('wrote keys under ${parsed.out_path} (keep private key external to git)')
				}
			}
			return 0
		}
		'sign' {
			if parsed.manifest_path == '' || parsed.key_input == '' {
				eprintln('error: update sign requires --manifest <file> and --key <hex-or-file>')
				return 2
			}
			raw_manifest := os.read_file(parsed.manifest_path) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			priv_hex := resolve_key_material(parsed.key_input) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.manifest_format != 0 && parsed.manifest_format != updater.manifest_format_v1
				&& parsed.manifest_format != updater.manifest_format_v2 {
				eprintln('error: --manifest-format must be 1 or 2')
				return 2
			}
			signed := updater.sign_manifest_json_with(raw_manifest, priv_hex, updater.SignOptions{
				format_version: if parsed.manifest_format == updater.manifest_format_v1 {
					0
				} else {
					parsed.manifest_format
				}
				ttl_sec:        parsed.ttl_sec
			}) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.out_path != '' {
				os.write_file(parsed.out_path, signed + '\n') or {
					eprintln('error: ${err.msg()}')
					return 1
				}
			}
			if parsed.json {
				println(signed)
			} else {
				println(signed)
			}
			return 0
		}
		'verify' {
			if parsed.manifest_path == '' || parsed.pub_input == '' {
				eprintln('error: update verify requires --manifest <file> and --pub <hex-or-file>')
				return 2
			}
			raw_manifest := os.read_file(parsed.manifest_path) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			trusted := resolve_trusted_keys(parsed.pub_input) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			cur := if parsed.current_ver != '' { parsed.current_ver } else { '0.0.0' }
			ch := if parsed.channel != '' { parsed.channel } else { 'stable' }
			policy := updater.VerifyPolicy{
				channel:          ch
				platform:         if parsed.platform != '' {
					parsed.platform
				} else {
					updater.current_platform()
				}
				arch:             if parsed.arch != '' {
					parsed.arch
				} else {
					updater.current_arch()
				}
				max_validity_sec: parsed.max_validity_sec
				allow_legacy:     !parsed.require_v2
			}
			newer := updater.verify_manifest_json_with(cur, raw_manifest, trusted, policy) or {
				if parsed.json {
					println('{"command":"update","action":"verify","ok":false,"error":"${json_escape(err.msg())}"}')
				} else {
					eprintln('error: ${err.msg()}')
				}
				return 1
			}
			if parsed.json {
				println('{"command":"update","action":"verify","ok":true,"update_available":${newer},"current":"${json_escape(cur)}","channel":"${json_escape(ch)}","platform":"${json_escape(policy.platform)}","arch":"${json_escape(policy.arch)}"}')
			} else {
				println('verified=true update_available=${newer} current=${cur} channel=${ch}')
			}
			return 0
		}
		'check' {
			if parsed.manifest_path == '' {
				eprintln('error: update check requires --manifest <file>')
				return 2
			}
			raw_manifest := os.read_file(parsed.manifest_path) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			m := json2.decode[updater.UpdateManifest](raw_manifest) or {
				eprintln('error: invalid manifest JSON: ${err.msg()}')
				return 1
			}
			cur := if parsed.current_ver != '' { parsed.current_ver } else { '0.0.0' }
			newer := updater.check(cur, m) or {
				if parsed.json {
					println('{"command":"update","action":"check","ok":false,"error":"${json_escape(err.msg())}"}')
				} else {
					eprintln('error: ${err.msg()}')
				}
				return 1
			}
			if parsed.json {
				println('{"command":"update","action":"check","ok":true,"update_available":${newer},"current":"${json_escape(cur)}","target":"${json_escape(m.version)}"}')
			} else {
				println('update_available=${newer} current=${cur} target=${m.version}')
			}
			return 0
		}
		else {
			eprintln('error: unknown update subcommand: ${sub} (want keygen, sign, verify, or check)')
			return 2
		}
	}
}

fn resolve_key_material(input string) !string {
	if os.is_file(input) {
		return (os.read_file(input)!).trim_space()
	}
	return input.trim_space()
}

fn resolve_trusted_keys(input string) !map[string]string {
	if os.is_file(input) {
		raw := os.read_file(input)!
		return updater.trusted_keys_from_json(raw)!
	}
	trimmed := input.trim_space()
	if trimmed.starts_with('{') {
		return updater.trusted_keys_from_json(trimmed)!
	}
	kid := updater.key_id_for_public_key(trimmed)!
	return {
		kid: trimmed
	}
}

// MigrationFinding describes an unsafe or manual-review pattern detected by `migrate`.
pub struct MigrationFinding {
pub:
	// severity is `high`, `medium`, or `info`.
	severity string
	// source_file is the file where the pattern was detected.
	source_file string
	// message explains the finding and Vulpi mitigation.
	message string
}

// MigrationReport summarizes an analyzed Tauri/Electron/Wails/Neutralino project.
pub struct MigrationReport {
pub:
	// source_framework is `tauri`, `electron`, `wails`, or `neutralino`.
	source_framework string
	// project_name is the inferred safe project name.
	project_name string
	// app_id is the inferred reverse-DNS application identifier.
	app_id string
	// version is the inferred semver version.
	version string
	// dist_dir is the inferred frontend dist directory.
	dist_dir string
	// dev_url is the inferred frontend dev server URL.
	dev_url string
	// findings lists security/compatibility issues flagged during analysis.
	findings []MigrationFinding
	// vulpi_config_json is the generated `vulpi.config.json` text.
	vulpi_config_json string
	// capabilities_json is the generated `vulpi.capabilities.json` text.
	capabilities_json string
}

// analyze_migration inspects `project_dir` (auto-detecting or forcing `from_framework`)
// and produces a `MigrationReport` with unsafe pattern diagnostics and Vulpi config.
pub fn analyze_migration(project_dir string, from_framework string) !MigrationReport {
	abs_dir := os.abs_path(project_dir)
	if !os.is_dir(abs_dir) {
		return error('project directory not found: ${project_dir}')
	}
	mut fw := from_framework.to_lower().trim_space()
	if fw == '' {
		if os.is_file(os.join_path(abs_dir, 'src-tauri', 'tauri.conf.json'))
			|| os.is_file(os.join_path(abs_dir, 'tauri.conf.json')) {
			fw = 'tauri'
		} else if os.is_file(os.join_path(abs_dir, 'wails.json')) {
			fw = 'wails'
		} else if os.is_file(os.join_path(abs_dir, 'neutralino.config.json')) {
			fw = 'neutralino'
		} else if os.is_file(os.join_path(abs_dir, 'package.json')) {
			fw = 'electron'
		} else {
			return error('could not detect Tauri, Electron, Wails, or Neutralino config in ${abs_dir} (pass --from <framework>)')
		}
	}
	if fw !in ['tauri', 'electron', 'wails', 'neutralino'] {
		return error('unsupported migration source "${fw}" (want tauri, electron, wails, or neutralino)')
	}

	mut findings := []MigrationFinding{}
	mut name := sanitize_project_name(os.base(abs_dir.trim_right('/')))
	mut app_id := 'dev.vulpi.${name}'
	mut version := '0.1.0'
	mut dist_dir := 'dist'
	mut dev_url := ''
	mut granted_caps := []string{}
	mut migrated_bundle := map[string]json2.Any{}
	mut migrated_security := map[string]json2.Any{}

	match fw {
		'tauri' {
			conf_path := if os.is_file(os.join_path(abs_dir, 'src-tauri', 'tauri.conf.json')) {
				os.join_path(abs_dir, 'src-tauri', 'tauri.conf.json')
			} else {
				os.join_path(abs_dir, 'tauri.conf.json')
			}
			raw := os.read_file(conf_path) or { '{}' }
			if raw.contains('"withGlobalTauri": true') || raw.contains('"withGlobalTauri":true') {
				findings << MigrationFinding{
					severity:    'medium'
					source_file: conf_path
					message:     'withGlobalTauri exposes global IPC; Vulpi scopes window.__vulpi__ per-origin to top frame by default.'
				}
			}
			if raw.contains('"all": true') || raw.contains('allow-all') || raw.contains('"*') {
				findings << MigrationFinding{
					severity:    'high'
					source_file: conf_path
					message:     'Broad/wildcard Tauri capability or allowlist detected; replaced with explicit deny-by-default vulpi.capabilities.json.'
				}
			}
			if decoded := json2.decode[json2.Any](raw) {
				m := decoded.as_map()
				pn := cfg_str(m, 'productName')
				if pn != '' {
					name = sanitize_project_name(pn)
				}
				ident := cfg_str(m, 'identifier')
				if ident != '' {
					app_id = ident
				}
				v := cfg_str(m, 'version')
				if v != '' {
					version = v
				}
				if b_any := m['build'] {
					bm := b_any.as_map()
					fd := cfg_str(bm, 'frontendDist')
					if fd != '' {
						dist_dir = fd.trim_left('./')
					}
					du := cfg_str(bm, 'devUrl')
					if du != '' {
						dev_url = du
					}
				}
				if bdl_any := m['bundle'] {
					bdlm := bdl_any.as_map()
					if eb_any := bdlm['externalBin'] {
						for item in eb_any.as_array() {
							if item is string {
								findings << MigrationFinding{
									severity:    'info'
									source_file: conf_path
									message:     'Mapped Tauri externalBin "${item}" to bundle.external_bins.'
								}
							}
						}
					}
					if res_any := bdlm['resources'] {
						findings << MigrationFinding{
							severity:    'medium'
							source_file: conf_path
							message:     'Tauri bundle.resources detected (${res_any.str()}): declare under vulpi.config.json "bundle.resources" and verify paths.'
						}
					}
					if win_any := bdlm['windows'] {
						wm := win_any.as_map()
						mut migrated_win := map[string]json2.Any{}
						if 'allowDowngrades' in wm {
							migrated_win['allow_downgrades'] = json2.Any(cfg_bool(wm,
								'allowDowngrades'))
						}
						if wv_mode_any := wm['webviewInstallMode'] {
							migrated_win['webview_install_mode'] = wv_mode_any
							findings << MigrationFinding{
								severity:    'info'
								source_file: conf_path
								message:     'Migrated Tauri bundle.windows.webviewInstallMode to bundle.windows.webview_install_mode.'
							}
						}
						if nsis_any := wm['nsis'] {
							nm := nsis_any.as_map()
							mut mn := map[string]json2.Any{}
							for src_k, dst_k in {
								'installMode':             'install_mode'
								'license':                 'license_file'
								'licenseFile':             'license_file'
								'headerImage':             'header_image'
								'sidebarImage':            'sidebar_image'
								'installerIcon':           'installer_icon'
								'uninstallIcon':           'uninstall_icon'
								'installerHooks':          'installer_hooks'
								'template':                'template'
								'compression':             'compression'
								'startMenuFolder':         'start_menu_folder'
								'languages':               'languages'
								'displayLanguageSelector': 'display_language_selector'
							} {
								if nv := nm[src_k] {
									mn[dst_k] = nv
								}
							}
							if mn.len > 0 {
								migrated_win['nsis'] = json2.Any(mn)
								findings << MigrationFinding{
									severity:    'info'
									source_file: conf_path
									message:     'Migrated Tauri bundle.windows.nsis customization fields to bundle.windows.nsis.'
								}
							}
						}
						if wix_any := wm['wix'] {
							wxm := wix_any.as_map()
							mut mw := map[string]json2.Any{}
							for src_k, dst_k in {
								'installMode':        'install_mode'
								'language':           'language'
								'license':            'license_file'
								'licenseFile':        'license_file'
								'bannerPath':         'banner_path'
								'dialogImagePath':    'dialog_image_path'
								'template':           'template'
								'fragmentPaths':      'fragment_paths'
								'componentGroupRefs': 'component_group_refs'
								'componentRefs':      'component_refs'
								'featureGroupRefs':   'feature_group_refs'
								'startMenuFolder':    'start_menu_folder'
								'upgradeCode':        'upgrade_code'
							} {
								if wv := wxm[src_k] {
									mw[dst_k] = wv
								}
							}
							if mw.len > 0 {
								migrated_win['wix'] = json2.Any(mw)
								findings << MigrationFinding{
									severity:    'info'
									source_file: conf_path
									message:     'Migrated Tauri bundle.windows.wix customization fields to bundle.windows.wix.'
								}
							}
						}
						if migrated_win.len > 0 {
							migrated_bundle['windows'] = json2.Any(migrated_win)
						}
					}
					if fa_any := bdlm['fileAssociations'] {
						mut fa_out := []json2.Any{}
						for fa_item in fa_any.as_array() {
							fm := fa_item.as_map()
							mut mfa := map[string]json2.Any{}
							if ext_v := fm['ext'] {
								mfa['ext'] = ext_v
							}
							for src_k, dst_k in {
								'name':         'name'
								'description':  'description'
								'mimeType':     'mime_type'
								'contentTypes': 'content_types'
								'role':         'role'
								'rank':         'rank'
								'exportedType': 'exported_type'
							} {
								if fv := fm[src_k] {
									mfa[dst_k] = fv
								}
							}
							if mfa.len > 0 {
								fa_out << json2.Any(mfa)
							}
						}
						if fa_out.len > 0 {
							migrated_bundle['file_associations'] = json2.Any(fa_out)
							findings << MigrationFinding{
								severity:    'info'
								source_file: conf_path
								message:     'Migrated Tauri bundle.fileAssociations (${fa_out.len} entries) to bundle.file_associations.'
							}
						}
					}
				}
				if app_any := m['app'] {
					am := app_any.as_map()
					if wins_any := am['windows'] {
						for win_item in wins_any.as_array() {
							wm := win_item.as_map()
							if 'visible' in wm {
								findings << MigrationFinding{
									severity:    'info'
									source_file: conf_path
									message:     'Tauri window.visible option detected: configure window.visible in vulpi.config.json and show window from page if false.'
								}
							}
							if 'dragDropEnabled' in wm {
								findings << MigrationFinding{
									severity:    'info'
									source_file: conf_path
									message:     'Tauri window.dragDropEnabled detected: map to window.drag_drop_enabled in vulpi.config.json.'
								}
							}
							if 'minWidth' in wm || 'minHeight' in wm {
								findings << MigrationFinding{
									severity:    'info'
									source_file: conf_path
									message:     'Tauri window minWidth/minHeight detected: map to window.min_width / window.min_height in vulpi.config.json.'
								}
							}
						}
					}
					if sec_any := am['security'] {
						sm := sec_any.as_map()
						if 'csp' in sm {
							findings << MigrationFinding{
								severity:    'medium'
								source_file: conf_path
								message:     'Tauri app.security.csp detected: migrate CSP explicitly to security.csp / webview.csp in vulpi.config.json.'
							}
						}
						if 'assetProtocol' in sm {
							findings << MigrationFinding{
								severity:    'medium'
								source_file: conf_path
								message:     'Tauri assetProtocol detected: configure webview.new_asset_registry() and GrantRegistry scopes explicitly.'
							}
						}
						if hdrs_any := sm['headers'] {
							migrated_security['headers'] = hdrs_any
							findings << MigrationFinding{
								severity:    'info'
								source_file: conf_path
								message:     'Migrated Tauri app.security.headers to security.headers.'
							}
						}
						if 'freezePrototype' in sm && cfg_bool(sm, 'freezePrototype') {
							migrated_security['freeze_prototype'] = json2.Any(true)
							findings << MigrationFinding{
								severity:    'info'
								source_file: conf_path
								message:     'Migrated Tauri app.security.freezePrototype to security.freeze_prototype.'
							}
						}
					}
				}
				if plug_any := m['plugins'] {
					pm := plug_any.as_map()
					for pk, _ in pm {
						findings << MigrationFinding{
							severity:    'info'
							source_file: conf_path
							message:     'Tauri plugin "${pk}" configured: verify corresponding Vulpi plugin or native capability.'
						}
					}
				}
			}
			// Inspect Tauri v2 capability JSON files under src-tauri/capabilities/ by exact permission name (SEC-11)
			caps_dir := os.join_path(abs_dir, 'src-tauri', 'capabilities')
			if os.is_dir(caps_dir) {
				for cf in os.ls(caps_dir) or { []string{} } {
					if !cf.ends_with('.json') {
						continue
					}
					cf_path := os.join_path(caps_dir, cf)
					c_raw := os.read_file(cf_path) or { continue }
					c_doc := json2.decode[json2.Any](c_raw) or { continue }
					c_map := c_doc.as_map()
					if perms_any := c_map['permissions'] {
						for perm_item in perms_any.as_array() {
							perm_id := match perm_item {
								string {
									perm_item.trim_space()
								}
								map[string]json2.Any {
									cfg_str(perm_item, 'identifier').trim_space()
								}
								else {
									''
								}
							}
							if perm_id == '' {
								continue
							}
							if perm_id.starts_with('shell:allow') {
								findings << MigrationFinding{
									severity:    'high'
									source_file: cf_path
									message:     'Tauri shell capability "${perm_id}" found; migrate arbitrary shell commands to scoped sidecar + confinement (no grant emitted).'
								}
								continue
							}
							if mapped := map_tauri_v2_permission(perm_id) {
								if mapped !in granted_caps {
									granted_caps << mapped
								}
								findings << MigrationFinding{
									severity:    'info'
									source_file: cf_path
									message:     'Granted Vulpi capability "${mapped}" from exact Tauri permission "${perm_id}".'
								}
							} else {
								findings << MigrationFinding{
									severity:    'medium'
									source_file: cf_path
									message:     'Unrecognized Tauri permission "${perm_id}": no Vulpi capability granted; review manually.'
								}
							}
						}
					}
				}
			}
			// Inspect src-tauri/src/*.rs and Cargo.toml for unmigrated commands, custom schemes, and plugins (CLI-11)
			tauri_src_dir := os.join_path(abs_dir, 'src-tauri', 'src')
			if os.is_dir(tauri_src_dir) {
				findings << scan_tauri_rust_sources(tauri_src_dir)
			}
			cargo_toml := os.join_path(abs_dir, 'src-tauri', 'Cargo.toml')
			if os.is_file(cargo_toml) {
				findings << scan_tauri_cargo_plugins(cargo_toml)
			}
		}
		'electron' {
			pkg_path := os.join_path(abs_dir, 'package.json')
			pkg_raw := os.read_file(pkg_path) or { '{}' }
			if decoded := json2.decode[json2.Any](pkg_raw) {
				m := decoded.as_map()
				pn := cfg_str(m, 'name')
				if pn != '' {
					name = sanitize_project_name(pn)
					app_id = 'dev.vulpi.${name}'
				}
				v := cfg_str(m, 'version')
				if v != '' {
					version = v
				}
			}
			for cand in ['main.js', 'main.ts', 'src/main.js', 'src/main.ts', 'electron/main.js',
				'electron/main.ts'] {
				fp := os.join_path(abs_dir, cand)
				if !os.is_file(fp) {
					continue
				}
				txt := os.read_file(fp) or { continue }
				if txt.contains('nodeIntegration: true') || txt.contains('nodeIntegration:true') {
					findings << MigrationFinding{
						severity:    'high'
						source_file: fp
						message:     'nodeIntegration: true is unsafe; Vulpi runs native code in V behind typed capability-gated IPC.'
					}
				}
				if txt.contains('contextIsolation: false') || txt.contains('contextIsolation:false') {
					findings << MigrationFinding{
						severity:    'high'
						source_file: fp
						message:     'contextIsolation: false detected; Vulpi enforces strict origin & frame isolation.'
					}
				}
				if txt.contains('webSecurity: false') || txt.contains('webSecurity:false') {
					findings << MigrationFinding{
						severity:    'high'
						source_file: fp
						message:     'webSecurity: false disables SOP/CORS; Vulpi enforces CSP and navigation allowlists.'
					}
				}
				if txt.contains('ipcMain') {
					findings << MigrationFinding{
						severity:    'info'
						source_file: fp
						message:     'Migrate ipcMain.handle(...) handlers to vulpi.ipc.Router commands.'
					}
				}
			}
			for cfg_cand in ['forge.config.js', 'forge.config.ts', 'electron-builder.yml'] {
				cp := os.join_path(abs_dir, cfg_cand)
				if os.is_file(cp) {
					findings << MigrationFinding{
						severity:    'info'
						source_file: cp
						message:     'Map ${cfg_cand} packaging metadata into vulpi.config.json "bundle" section.'
					}
				}
			}
		}
		'wails' {
			wails_path := os.join_path(abs_dir, 'wails.json')
			raw := os.read_file(wails_path) or { '{}' }
			if decoded := json2.decode[json2.Any](raw) {
				m := decoded.as_map()
				pn := cfg_str(m, 'name')
				if pn != '' {
					name = sanitize_project_name(pn)
					app_id = 'dev.vulpi.${name}'
				}
				fd := cfg_str(m, 'frontend:dir')
				if fd != '' {
					dist_dir = '${fd}/dist'
				}
				du := cfg_str(m, 'frontend:dev:serverUrl')
				if du != '' {
					dev_url = du
				}
			}
			findings << MigrationFinding{
				severity:    'info'
				source_file: wails_path
				message:     'Migrate Go bound struct methods to typed V IPC commands in main.v.'
			}
		}
		'neutralino' {
			neu_path := os.join_path(abs_dir, 'neutralino.config.json')
			raw := os.read_file(neu_path) or { '{}' }
			if raw.contains('"enableNativeAPI": true') || raw.contains('"enableNativeAPI":true') {
				findings << MigrationFinding{
					severity:    'medium'
					source_file: neu_path
					message:     'Neutralino enableNativeAPI mapped to explicit deny-by-default Vulpi capability grants.'
				}
			}
			if raw.contains('nativeAllowList') && raw.contains('*') {
				findings << MigrationFinding{
					severity:    'high'
					source_file: neu_path
					message:     'Wildcard nativeAllowList ("*") detected; stripped in generated deny-by-default capabilities.'
				}
			}
			if decoded := json2.decode[json2.Any](raw) {
				m := decoded.as_map()
				aid := cfg_str(m, 'applicationId')
				if aid != '' {
					app_id = aid
				}
				v := cfg_str(m, 'version')
				if v != '' {
					version = v
				}
				dr := cfg_str(m, 'documentRoot')
				if dr != '' {
					dist_dir = dr.trim('/')
				}
				u := cfg_str(m, 'url')
				if u.starts_with('http://localhost') || u.starts_with('http://127.0.0.1') {
					dev_url = u
				}
			}
		}
		else {}
	}

	mut cfg_obj := map[string]json2.Any{}
	cfg_obj[r'$schema'] = json2.Any(vulpi_config_schema_uri)
	cfg_obj['app_id'] = json2.Any(app_id)
	cfg_obj['name'] = json2.Any(name)
	cfg_obj['version'] = json2.Any(version)
	cfg_obj['entry'] = json2.Any('main.v')
	cfg_obj['distDir'] = json2.Any(dist_dir)
	if dev_url != '' {
		cfg_obj['devUrl'] = json2.Any(dev_url)
	}
	mut caps_arr := []json2.Any{cap: granted_caps.len}
	for c in granted_caps {
		caps_arr << json2.Any(c)
	}
	cfg_obj['capabilities'] = json2.Any(caps_arr)
	if migrated_bundle.len > 0 {
		cfg_obj['bundle'] = json2.Any(migrated_bundle)
	}
	if migrated_security.len > 0 {
		cfg_obj['security'] = json2.Any(migrated_security)
	}
	vulpi_cfg_json := json2.encode(cfg_obj, prettify: true, indent_string: '  ')

	caps_json := default_capabilities_manifest_json(abs_dir)
	return MigrationReport{
		source_framework:  fw
		project_name:      name
		app_id:            app_id
		version:           version
		dist_dir:          dist_dir
		dev_url:           dev_url
		findings:          findings
		vulpi_config_json: vulpi_cfg_json
		capabilities_json: caps_json
	}
}

// handle_migrate executes `vulpi migrate [path] [--from <fw>] [--write] [--json]`.
pub fn handle_migrate(parsed ParsedArgs) int {
	report := analyze_migration(parsed.path, parsed.from_framework) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	abs_dir := os.abs_path(parsed.path)
	if parsed.write_files {
		os.write_file(os.join_path(abs_dir, 'vulpi.config.json'), report.vulpi_config_json + '\n') or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		os.write_file(os.join_path(abs_dir, 'vulpi.capabilities.json'), report.capabilities_json) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
	}
	if parsed.json {
		mut f_json := []string{}
		for f in report.findings {
			f_json << '{"severity":"${json_escape(f.severity)}","source_file":"${json_escape(f.source_file)}","message":"${json_escape(f.message)}"}'
		}
		println('{"command":"migrate","source":"${json_escape(report.source_framework)}","project_name":"${json_escape(report.project_name)}","app_id":"${json_escape(report.app_id)}","version":"${json_escape(report.version)}","dist_dir":"${json_escape(report.dist_dir)}","dev_url":"${json_escape(report.dev_url)}","wrote_files":${parsed.write_files},"findings":[${f_json.join(',')}]}')
	} else {
		println('migrated from: ${report.source_framework}')
		println('project_name: ${report.project_name} (${report.app_id} v${report.version})')
		println('distDir: ${report.dist_dir}')
		if report.findings.len > 0 {
			println('findings:')
			for f in report.findings {
				println('  [${f.severity}] ${f.message}')
			}
		}
		if parsed.write_files {
			println('wrote vulpi.config.json and vulpi.capabilities.json')
		} else {
			println('dry-run complete (pass --write to write vulpi.config.json and vulpi.capabilities.json)')
		}
	}
	return 0
}

// handle_benchmark executes `vulpi benchmark [path] [--json]`.
pub fn handle_benchmark(parsed ParsedArgs) int {
	abs_dir := os.abs_path(parsed.path)
	if !os.is_dir(abs_dir) {
		eprintln('error: project directory not found: ${parsed.path}')
		return 1
	}
	bench_py := os.join_path(abs_dir, 'bench.py')
	if os.is_file(bench_py) {
		py := os.find_abs_path_of_executable('python3') or { 'python3' }
		return run_exec_in(abs_dir, [py, bench_py])
	}
	_, name, _, _ := resolve_project_details(abs_dir) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	sw := time.new_stopwatch()
	bin_rel := platform_binary_output(name, 'release', host_is_windows())
	bin_abs := os.join_path(abs_dir, bin_rel)
	bin_bytes := if os.is_file(bin_abs) { os.file_size(bin_abs) } else { u64(0) }
	mut v_files := 0
	mut v_lines := 0
	for entry in os.ls(abs_dir) or { []string{} } {
		if entry.ends_with('.v') && !entry.ends_with('_test.v') {
			v_files++
			txt := os.read_file(os.join_path(abs_dir, entry)) or { '' }
			v_lines += txt.split_into_lines().len
		}
	}
	elapsed_ms := sw.elapsed().milliseconds()
	if parsed.json {
		println('{"command":"benchmark","project_dir":"${json_escape(abs_dir)}","project_name":"${json_escape(name)}","binary_exists":${bin_bytes > 0},"binary_bytes":${bin_bytes},"v_source_files":${v_files},"v_source_lines":${v_lines},"elapsed_ms":${elapsed_ms}}')
	} else {
		println('benchmark ${name}: binary_bytes=${bin_bytes} v_files=${v_files} v_lines=${v_lines} elapsed_ms=${elapsed_ms}')
	}
	return 0
}

// clean_project removes `target/`, `.vulpi/`, and `vulpi_assets_gen.v` inside
// `project_dir` and returns the removed relative paths.
pub fn clean_project(project_dir string) ![]string {
	abs_dir := os.abs_path(project_dir)
	if !os.is_dir(abs_dir) {
		return error('project directory not found: ${project_dir}')
	}
	if !os.is_file(os.join_path(abs_dir, 'v.mod')) {
		return error('missing v.mod in project directory: ${abs_dir}')
	}
	mut removed := []string{}
	for rel in ['target', '.vulpi', 'vulpi_assets_gen.v', 'src-vulpi/vulpi_assets_gen.v',
		'vulpi_config_gen.v', 'src-vulpi/vulpi_config_gen.v'] {
		full := os.join_path(abs_dir, rel)
		if os.is_dir(full) {
			os.rmdir_all(full)!
			removed << rel
		} else if os.is_file(full) {
			os.rm(full)!
			removed << rel
		}
	}
	return removed
}

// handle_clean executes `vulpi clean [path] [--json]`.
pub fn handle_clean(parsed ParsedArgs) int {
	removed := clean_project(parsed.path) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	if parsed.json {
		println('{"command":"clean","ok":true,"removed":${json_string_array(removed)}}')
	} else if removed.len == 0 {
		println('clean: nothing to remove')
	} else {
		println('removed: ${removed.join(', ')}')
	}
	return 0
}

// generate_codegen_output generates TypeScript bindings, `.d.ts` declarations,
// or JSON Schema via `vulpi.ipc` from `core_command_specs()`.
pub fn generate_codegen_output(mode string) string {
	specs := core_command_specs()
	return match mode {
		'dts' { ipc.generate_typescript_dts(specs) }
		'schema' { ipc.export_json_schema(specs) }
		else { ipc.generate_typescript_bindings(specs) }
	}
}

// handle_codegen executes `vulpi codegen [path] [--out <file>] [--dts] [--schema] [--json]`.
pub fn handle_codegen(parsed ParsedArgs) int {
	mode := if parsed.codegen_dts {
		'dts'
	} else if parsed.codegen_schema {
		'schema'
	} else {
		'ts'
	}
	content := generate_codegen_output(mode)
	if parsed.out_path != '' {
		out_abs := if os.is_abs_path(parsed.out_path) {
			parsed.out_path
		} else {
			os.join_path(os.abs_path(parsed.path), parsed.out_path)
		}
		os.mkdir_all(os.dir(out_abs)) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		os.write_file(out_abs, content) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		if parsed.json {
			println('{"command":"codegen","mode":"${mode}","out":"${json_escape(out_abs)}","bytes":${content.len}}')
		} else {
			println(out_abs)
		}
		return 0
	}
	if parsed.json {
		println('{"command":"codegen","mode":"${mode}","bytes":${content.len},"content":"${json_escape(content)}"}')
	} else {
		print(content)
	}
	return 0
}

// build_init_delegation_cmd builds the external scaffolder command delegating
// strictly to `create-vlang-app` (`runner == 'v'`) or `create-node-app` (`runner == 'node'`).
// Vulpi never embeds a separate scaffolding engine.
pub fn build_init_delegation_cmd(project_name string, runner string, template string) ![]string {
	r := if runner.trim_space() == '' { 'v' } else { runner.trim_space().to_lower() }
	match r {
		'v', 'cva', 'create-vlang-app' {
			tmpl := if template.trim_space() != '' { template.trim_space() } else { 'vulpi' }
			if bin := os.find_abs_path_of_executable('create-vlang-app') {
				mut cmd := [bin]
				if project_name != '' && project_name != '.' {
					cmd << project_name
				}
				cmd << '--template'
				cmd << tmpl
				return cmd
			}
			mut cmd := ['v', 'create']
			if project_name != '' && project_name != '.' {
				cmd << project_name
			}
			cmd << '--template'
			cmd << tmpl
			return cmd
		}
		'node', 'cna', 'create-node-app' {
			tmpl := if template.trim_space() != '' {
				template.trim_space()
			} else {
				'vulpi-starter'
			}
			npx := os.find_abs_path_of_executable('npx') or { 'npx' }
			mut cmd := [npx, '--yes', 'create-node-app']
			if project_name != '' && project_name != '.' {
				cmd << project_name
			}
			cmd << '--template'
			cmd << tmpl
			return cmd
		}
		else {
			return error('unknown init runner "${runner}" (want v [create-vlang-app] or node [create-node-app])')
		}
	}
}

// handle_init executes `vulpi init [name] [--runner <v|node>] [--template <t>] [--dry-run] [--json]`.
pub fn handle_init(parsed ParsedArgs) int {
	name := if parsed.target != '' {
		parsed.target
	} else if parsed.path != '.' {
		parsed.path
	} else {
		''
	}
	cmd := build_init_delegation_cmd(name, parsed.runner, parsed.template) or {
		eprintln('error: ${err.msg()}')
		return 2
	}
	if parsed.json || parsed.dry_run {
		println('{"command":"init","delegates_to":"${if parsed.runner == 'node' {
			'create-node-app'
		} else {
			'create-vlang-app'
		}}","cmd":${json_string_array(cmd)},"dry_run":true}')
		return 0
	}
	return run_exec_in(os.getwd(), cmd)
}

// map_tauri_v2_permission maps an exact Tauri v2 permission identifier to its
// single corresponding Vulpi capability. Unknown identifiers return `none`
// and never grant broad wildcard/prefix capabilities (`SEC-11`).
pub fn map_tauri_v2_permission(perm_id string) ?string {
	match perm_id.trim_space() {
		'fs:default', 'fs:allow-read-text-file', 'fs:allow-read-file' {
			return 'fs.read'
		}
		'fs:allow-write-text-file', 'fs:allow-write-file' {
			return 'fs.write'
		}
		'fs:allow-read-dir' {
			return 'fs.list'
		}
		'fs:allow-stat', 'fs:allow-lstat', 'fs:allow-exists' {
			return 'fs.stat'
		}
		'fs:allow-mkdir' {
			return 'fs.mkdir'
		}
		'fs:allow-remove' {
			return 'fs.remove'
		}
		'fs:allow-copy-file' {
			return 'fs.copy'
		}
		'fs:allow-rename' {
			return 'fs.move'
		}
		'http:default', 'http:allow-fetch', 'http:allow-fetch-send' {
			return 'http.request'
		}
		'opener:default', 'opener:allow-open-url', 'opener:allow-default-urls' {
			return 'opener.open_url'
		}
		'opener:allow-open-path' {
			return 'opener.open_path'
		}
		'opener:allow-reveal-item-in-dir' {
			return 'opener.reveal_in_dir'
		}
		'dialog:default', 'dialog:allow-open' {
			return 'dialog.open'
		}
		'dialog:allow-save' {
			return 'dialog.save'
		}
		'dialog:allow-message', 'dialog:allow-ask', 'dialog:allow-confirm' {
			return 'dialog.message'
		}
		'notification:default', 'notification:allow-notify' {
			return 'notification.show'
		}
		'clipboard-manager:allow-read-text' {
			return 'clipboard.read_text'
		}
		'clipboard-manager:allow-write-text' {
			return 'clipboard.write_text'
		}
		'core:path:default', 'path:default' {
			return 'paths.app_data_dir'
		}
		'core:window:allow-show' {
			return 'window.show'
		}
		'core:window:allow-hide' {
			return 'window.hide'
		}
		'core:window:allow-set-title' {
			return 'window.set_title'
		}
		'core:window:allow-minimize' {
			return 'window.minimize'
		}
		'core:window:allow-unminimize' {
			return 'window.unminimize'
		}
		'core:window:allow-maximize' {
			return 'window.maximize'
		}
		'core:window:allow-unmaximize' {
			return 'window.unmaximize'
		}
		'core:window:allow-close' {
			return 'window.close'
		}
		else {
			return none
		}
	}
}

fn scan_tauri_rust_sources(src_dir string) []MigrationFinding {
	mut findings := []MigrationFinding{}
	mut rust_files := []string{}
	collect_rust_files(src_dir, mut rust_files)
	rust_files.sort()
	for rf in rust_files {
		content := os.read_file(rf) or { continue }
		lines := content.split('\n')
		mut cmds := []string{}
		for idx, line in lines {
			trimmed := line.trim_space()
			if trimmed.contains('#[tauri::command]') {
				for look := idx + 1; look < lines.len && look <= idx + 4; look++ {
					fn_line := lines[look].trim_space()
					if fn_idx := fn_line.index('fn ') {
						after := fn_line[fn_idx + 3..].trim_space()
						fn_name := after.split_any('( <')[0].trim_space()
						if fn_name != '' && fn_name !in cmds {
							cmds << fn_name
						}
						break
					}
				}
			}
			if trimmed.contains('register_uri_scheme_protocol(')
				|| trimmed.contains('register_asynchronous_uri_scheme_protocol(') {
				findings << MigrationFinding{
					severity:    'medium'
					source_file: rf
					message:     'Custom Tauri URI scheme registration detected: migrate to ProtocolRegistry.register_scheme_handler[_with_options] in V.'
				}
			}
			if trimmed.contains('tauri_plugin_') {
				findings << MigrationFinding{
					severity:    'info'
					source_file: rf
					message:     'Rust Tauri plugin reference detected (${trimmed}): check equivalent Vulpi module or native webview API.'
				}
			}
		}
		if cmds.len > 0 {
			findings << MigrationFinding{
				severity:    'medium'
				source_file: rf
				message:     'Unmigrated #[tauri::command] handlers detected (${cmds.join(', ')}): port each handler to ipc.Router.register(...) and grant in vulpi.capabilities.json.'
			}
		}
	}
	return findings
}

fn collect_rust_files(dir string, mut out []string) {
	entries := os.ls(dir) or { return }
	for entry in entries {
		full := os.join_path(dir, entry)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			collect_rust_files(full, mut out)
		} else if os.is_file(full) && entry.ends_with('.rs') {
			out << full
		}
	}
}

fn scan_tauri_cargo_plugins(cargo_path string) []MigrationFinding {
	mut findings := []MigrationFinding{}
	content := os.read_file(cargo_path) or { return findings }
	mut plugins := []string{}
	for line in content.split('\n') {
		tr := line.trim_space()
		if tr.starts_with('#') || !tr.contains('tauri-plugin-') {
			continue
		}
		dep := tr.split_any(' =')[0].trim_space()
		if dep.starts_with('tauri-plugin-') && dep !in plugins {
			plugins << dep
		}
	}
	if plugins.len > 0 {
		findings << MigrationFinding{
			severity:    'medium'
			source_file: cargo_path
			message:     'Tauri Cargo plugins detected (${plugins.join(', ')}): replace with Vulpi plugins or native webview capabilities.'
		}
	}
	return findings
}
