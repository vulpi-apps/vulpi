// Build-time `vulpi.config.json` embedding codegen (`vulpi_config_gen.v`) and
// schema-to-consumer wiring audit for `vulpi check` and `vulpi build`.
module main

import json2
import os
import vulpi.capabilities

// ConfigFieldStatus classifies how a `vulpi.config.json` schema property is consumed.
pub enum ConfigFieldStatus {
	wired
	cli_only
	unimplemented
}

// ConfigFieldSpec describes one schema field under `window`, `webview`, `security`, or `updater`.
pub struct ConfigFieldSpec {
pub:
	section     string
	field       string
	status      ConfigFieldStatus
	is_security bool
	note        string
}

// ConfigWiringAudit summarizes errors (blocking unwired security settings) and
// warnings (non-security unimplemented settings) detected in `vulpi.config.json`.
pub struct ConfigWiringAudit {
pub mut:
	errors                     []string
	warnings                   []string
	configured_security_fields []string
}

// config_wiring_registry returns the authoritative mapping of every `window`,
// `webview`, `security`, and `updater` schema field to its wiring status.
// Tests verify zero drift against `schemas/v1/vulpi.config.schema.json`.
pub fn config_wiring_registry() []ConfigFieldSpec {
	return [
		// window (windowOptions)
		ConfigFieldSpec{
			section: 'window'
			field:   'id'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'title'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'width'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'height'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'min_width'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'min_height'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'resizable'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'fullscreen'
			status:  .unimplemented
			note:    'native initial fullscreen startup is not wired yet'
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'maximized'
			status:  .unimplemented
			note:    'native initial maximized startup is not wired yet'
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'decorations'
			status:  .unimplemented
			note:    'borderless window decorations toggle has no native implementation yet'
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'transparent'
			status:  .unimplemented
			note:    'transparent window surface has no native implementation yet'
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'always_on_top'
			status:  .unimplemented
			note:    'always_on_top window flag has no native implementation yet'
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'devtools'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'visible'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'drag_drop_enabled'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'url'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'icon'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'user_data_folder'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'data_dir'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'window'
			field:   'cache_dir'
			status:  .wired
		},
		ConfigFieldSpec{
			section:     'window'
			field:       'allow_devtools_release'
			status:      .wired
			is_security: true
		},
		// webview
		ConfigFieldSpec{
			section: 'webview'
			field:   'devtools'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'user_agent'
			status:  .unimplemented
			note:    'custom User-Agent override has no native implementation yet'
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'zoom_hotkeys'
			status:  .unimplemented
			note:    'zoom_hotkeys toggle has no native implementation yet'
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'background_color'
			status:  .unimplemented
			note:    'webview background_color override has no native implementation yet'
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'autoplay'
			status:  .unimplemented
			note:    'media autoplay toggle has no native implementation yet'
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'incognito'
			status:      .unimplemented
			is_security: true
			note:        'ephemeral/incognito webview profile has no native implementation yet; refusing to silently persist profile data'
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'origins'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'dev_origins'
			status:  .wired
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'csp'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'data_dir'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'cache_dir'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'user_data_folder'
			status:  .wired
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'allow_devtools_release'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'require_sandbox'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'min_engine_version'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'engine_policy'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'strict_guards'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'bridge_main_frame_only'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'allowed_schemes'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'disable_webrtc'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'webview'
			field:       'disable_link_preconnect'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'devtoolsShortcut'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'webview'
			field:   'devtools_shortcut_enabled'
			status:  .wired
		},
		// security
		ConfigFieldSpec{
			section:     'security'
			field:       'csp'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'allow_devtools_release'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'require_sandbox'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'min_engine_version'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'engine_policy'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'bridge_main_frame_only'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'allowed_schemes'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section: 'security'
			field:   'capabilities_file'
			status:  .cli_only
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'dangerous_remote_domain_ipc_access'
			status:      .unimplemented
			is_security: true
			note:        'dangerous_remote_domain_ipc_access is not wired into runtime; configure remote/capabilities allowlists explicitly'
		},
		ConfigFieldSpec{
			section: 'security'
			field:   'remote'
			status:  .wired
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'headers'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'response_headers'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'freeze_prototype'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'freezePrototype'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'csp_nonces'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'cspNonces'
			status:      .wired
			is_security: true
		},
		ConfigFieldSpec{
			section:     'security'
			field:       'auto_csp_hashes'
			status:      .wired
			is_security: true
		},
		// updater
		ConfigFieldSpec{
			section: 'updater'
			field:   'active'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'enabled'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'channel'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'endpoints'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'pubkey'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'public_key'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'trusted_keys'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'auto_check'
			status:  .wired
		},
		ConfigFieldSpec{
			section: 'updater'
			field:   'dialog'
			status:  .wired
		},
	]
}

fn is_non_default_config_value(section string, field string, val json2.Any) bool {
	if section == 'window' && field == 'decorations' {
		return match val {
			bool { !val }
			else { false }
		}
	}
	if section == 'webview' && field == 'zoom_hotkeys' {
		return match val {
			bool { !val }
			else { false }
		}
	}
	if field == 'bridge_main_frame_only' {
		return match val {
			bool { !val }
			else { false }
		}
	}
	if field == 'engine_policy' {
		return match val {
			string { val.trim_space() != '' && val.trim_space() != 'warn' }
			else { false }
		}
	}
	if field == 'csp' {
		return match val {
			string { val.trim_space() != '' }
			bool { !val }
			json2.Null { true }
			else { false }
		}
	}
	return match val {
		bool { val }
		string { val.trim_space() != '' }
		[]json2.Any { val.len > 0 }
		map[string]json2.Any { val.len > 0 }
		int, i64, f64 { val.i64() != 0 }
		else { false }
	}
}

// audit_config_wiring_json inspects `raw_json` (`vulpi.config.json`) against
// `config_wiring_registry()`, returning blocking errors for unimplemented
// security settings and warnings for non-security unimplemented settings.
pub fn audit_config_wiring_json(raw_json string) ConfigWiringAudit {
	mut audit := ConfigWiringAudit{}
	decoded := json2.decode[json2.Any](raw_json.trim_space()) or { return audit }
	root := decoded.as_map()
	specs := config_wiring_registry()
	mut by_section := map[string][]ConfigFieldSpec{}
	for spec in specs {
		mut list := by_section[spec.section] or { []ConfigFieldSpec{} }
		list << spec
		by_section[spec.section] = list
	}
	for sec_name in ['window', 'webview', 'security', 'updater'] {
		sec_any := root[sec_name] or { continue }
		sec_map := sec_any.as_map()
		sec_specs := by_section[sec_name] or { continue }
		for spec in sec_specs {
			val := sec_map[spec.field] or { continue }
			if !is_non_default_config_value(spec.section, spec.field, val) {
				continue
			}
			json_path := '$.${spec.section}.${spec.field}'
			if spec.is_security {
				audit.configured_security_fields << json_path
			}
			if spec.status == .unimplemented {
				msg := '${json_path}: ${spec.note}'
				if spec.is_security {
					audit.errors << 'unwired security setting ${msg}'
				} else {
					audit.warnings << 'setting has no native effect yet: ${msg}'
				}
			}
		}
	}
	return audit
}

// project_uses_vulpi_runtime reports whether the project's V sources import
// `vulpi.runtime` (or `vulpi.webview`). Checking source imports rather than
// merely `~/.vmodules/vulpi` presence ensures pure-V projects without GTK/WebKit
// dependencies never get a generated `import vulpi.runtime` file injected.
pub fn project_uses_vulpi_runtime(project_dir string, entry_file string) bool {
	entry_dir_rel := os.dir(entry_file)
	entry_dir_abs := if entry_dir_rel == '.' || entry_dir_rel == '' {
		project_dir
	} else {
		os.join_path(project_dir, entry_dir_rel)
	}
	if dir_imports_vulpi_runtime(entry_dir_abs) {
		return true
	}
	if entry_dir_abs != project_dir && dir_imports_vulpi_runtime(project_dir) {
		return true
	}
	return false
}

fn dir_imports_vulpi_runtime(dir string) bool {
	entries := os.ls(dir) or { return false }
	for e in entries {
		if !e.ends_with('.v') || e.ends_with('_test.v')
			|| e in ['vulpi_assets_gen.v', 'vulpi_config_gen.v'] {
			continue
		}
		src := os.read_file(os.join_path(dir, e)) or { continue }
		if src.contains('vulpi.runtime') || src.contains('vulpi.webview') {
			return true
		}
	}
	return false
}

// audit_project_config_wiring audits `vulpi.config.json` in `project_dir` and
// fails loudly if security settings are configured that cannot be applied.
pub fn audit_project_config_wiring(project_dir string, entry_file string) ConfigWiringAudit {
	cfg_path := os.join_path(project_dir, 'vulpi.config.json')
	if !os.is_file(cfg_path) {
		return ConfigWiringAudit{}
	}
	raw := os.read_file(cfg_path) or { return ConfigWiringAudit{} }
	mut audit := audit_config_wiring_json(raw)
	if audit.configured_security_fields.len > 0 && !project_uses_vulpi_runtime(project_dir, entry_file) {
		audit.errors << 'security settings (${audit.configured_security_fields.join(', ')}) are configured in vulpi.config.json, but vulpi.runtime is not linked in this project and cannot enforce them'
	}
	return audit
}

fn escape_v_single_quoted_string(s string) string {
	return s.replace('\\', '\\\\').replace("'", "\\'").replace('\r', '\\r').replace('\n',
		'\\n').replace('$', '\\$')
}

// render_embedded_config_v renders `vulpi_config_gen.v`, embedding the resolved
// `vulpi.config.json` text directly as a V string literal and registering it
// with `vulpi.runtime` in `fn init()`.
pub fn render_embedded_config_v(module_name string, raw_config_json string) string {
	escaped := escape_v_single_quoted_string(raw_config_json.trim_space())
	mut lines := []string{}
	lines << '// Code generated by vulpi build. DO NOT EDIT.'
	lines << 'module ${module_name}'
	lines << ''
	lines << 'import vulpi.runtime'
	lines << ''
	lines << 'fn init() {'
	lines << '\truntime.register_embedded_config_json(vulpi_embedded_config_json()) or {}'
	lines << '}'
	lines << ''
	lines << '// vulpi_embedded_config_json returns the build-time embedded vulpi.config.json.'
	lines << 'pub fn vulpi_embedded_config_json() string {'
	lines << "\treturn '${escaped}'"
	lines << '}'
	return lines.join('\n') + '\n'
}

// validate_project_capability_manifests parses and validates capability
// manifests in `project_dir` (`vulpi.config.json`, `vulpi.capabilities.json`,
// and `capabilities/*.json`), failing the build on unknown permission sets,
// cycles, or invalid platform filters.
pub fn validate_project_capability_manifests(project_dir string, target_platform string) ![]capabilities.ResolvedWindowPermissions {
	mut resolved := []capabilities.ResolvedWindowPermissions{}
	mut candidates := []string{}
	for name in ['vulpi.config.json', 'vulpi.capabilities.json'] {
		p := os.join_path(project_dir, name)
		if os.is_file(p) {
			candidates << p
		}
	}
	caps_dir := os.join_path(project_dir, 'capabilities')
	if os.is_dir(caps_dir) {
		mut entries := os.ls(caps_dir) or { []string{} }
		entries.sort()
		for entry in entries {
			if entry.ends_with('.json') {
				full := os.join_path(caps_dir, entry)
				if os.is_file(full) {
					candidates << full
				}
			}
		}
	}
	for path in candidates {
		raw := os.read_file(path)!
		manifest := capabilities.load_manifest_json(raw) or {
			return error('${os.base(path)}: ${err.msg()}')
		}
		wins := manifest.resolve_window_permissions(target_platform: target_platform)!
		resolved << wins
	}
	return resolved
}

// generate_embedded_config_file writes `vulpi_config_gen.v` beside `entry_file`
// when `vulpi.config.json` exists and `vulpi.runtime` is available. Returns the
// generated file path or `''` if skipped. Fails on unwired security settings or
// invalid capability manifests (such as unknown permission set names).
pub fn generate_embedded_config_file(project_dir string, entry_file string) !string {
	validate_project_capability_manifests(project_dir, '')!
	cfg_path := os.join_path(project_dir, 'vulpi.config.json')
	if !os.is_file(cfg_path) {
		return ''
	}
	audit := audit_project_config_wiring(project_dir, entry_file)
	for w in audit.warnings {
		eprintln('warning: ${w}')
	}
	if audit.errors.len > 0 {
		return error('config wiring check failed: ${audit.errors.join('; ')}')
	}
	if !project_uses_vulpi_runtime(project_dir, entry_file) {
		return ''
	}
	raw := os.read_file(cfg_path)!
	entry_dir_rel := os.dir(entry_file)
	entry_dir_abs := if entry_dir_rel == '.' || entry_dir_rel == '' {
		project_dir
	} else {
		os.join_path(project_dir, entry_dir_rel)
	}
	gen_path := os.join_path(entry_dir_abs, 'vulpi_config_gen.v')
	os.write_file(gen_path, render_embedded_config_v('main', raw))!
	return gen_path
}
