// Embedded Draft 2020-12 JSON Schemas, `vulpi schema` CLI handler, and
// schema-driven structural validation for `vulpi.config.json`,
// `vulpi.capabilities.json` / `capabilities/*.json`, `latest.json`, and
// bundle `manifest.json`.
module main

import json2
import os
import regex

// vulpi_config_schema_uri is the canonical v1 schema URI for `vulpi.config.json`.
pub const vulpi_config_schema_uri = 'https://vulpi-apps.github.io/schemas/v1/vulpi.config.schema.json'

// vulpi_capabilities_schema_uri is the canonical v1 schema URI for capability manifests.
pub const vulpi_capabilities_schema_uri = 'https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json'

// vulpi_updater_schema_uri is the canonical v1 schema URI for updater release manifests.
pub const vulpi_updater_schema_uri = 'https://vulpi-apps.github.io/schemas/v1/updater.schema.json'

// vulpi_resource_manifest_schema_uri is the canonical v1 schema URI for bundle resource manifests.
pub const vulpi_resource_manifest_schema_uri = 'https://vulpi-apps.github.io/schemas/v1/resource-manifest.schema.json'

// SchemaDescriptor describes one embedded Draft 2020-12 JSON Schema.
pub struct SchemaDescriptor {
pub:
	// name is the short CLI name (e.g. `config`, `capabilities`).
	name string
	// id is the public `$id` URI published by Vulpi.
	id string
	// filename is the canonical schema file name.
	filename string
	// title is the human-readable schema title.
	title string
	// description summarizes which files use this schema.
	description string
}

// SchemaValidationIssue represents a single JSON Schema validation diagnostic.
pub struct SchemaValidationIssue {
pub:
	// file is the relative or display file path checked.
	file string
	// path is the JSON path where validation failed (e.g. `$.bundler.formats[0]`).
	path string
	// message describes the schema violation.
	message string
}

// available_schemas returns metadata for every bundled Vulpi JSON Schema.
pub fn available_schemas() []SchemaDescriptor {
	return [
		SchemaDescriptor{
			name:        'config'
			id:          vulpi_config_schema_uri
			filename:    'vulpi.config.schema.json'
			title:       'Vulpi Project Configuration'
			description: 'vulpi.config.json build, window, webview, capabilities, plugins, bundler, updater, security, mobile, CEF, and resources'
		},
		SchemaDescriptor{
			name:        'capabilities'
			id:          vulpi_capabilities_schema_uri
			filename:    'capabilities.schema.json'
			title:       'Vulpi Capabilities Manifest'
			description: 'vulpi.capabilities.json and capabilities/*.json deny-by-default permissions and remote policies'
		},
		SchemaDescriptor{
			name:        'updater'
			id:          vulpi_updater_schema_uri
			filename:    'updater.schema.json'
			title:       'Vulpi Signed Update Manifest'
			description: 'latest.json release updater manifest with Ed25519 ADR-0008 signatures and optional platform map'
		},
		SchemaDescriptor{
			name:        'resource-manifest'
			id:          vulpi_resource_manifest_schema_uri
			filename:    'resource-manifest.schema.json'
			title:       'Vulpi Resource & Sidecar Integrity Manifest'
			description: 'manifest.json SHA-256 and byte-size verification manifest for vulpi bundle/package'
		},
	]
}

// resolve_schema_name normalizes aliases (such as `vulpi.config.json`, `latest.json`,
// or `manifest`) to a canonical schema key.
pub fn resolve_schema_name(raw string) !string {
	norm := raw.trim_space().to_lower()
	match norm {
		'config', 'vulpi.config', 'vulpi.config.json', 'vulpi.config.schema.json' {
			return 'config'
		}
		'capabilities', 'caps', 'vulpi.capabilities', 'vulpi.capabilities.json',
		'capabilities.schema.json' {
			return 'capabilities'
		}
		'updater', 'update', 'latest', 'latest.json', 'updater.schema.json' {
			return 'updater'
		}
		'resource-manifest', 'resource_manifest', 'resources', 'manifest', 'manifest.json',
		'resource-manifest.schema.json' {
			return 'resource-manifest'
		}
		else {
			return error('unknown schema "${raw}" (want config, capabilities, updater, or resource-manifest)')
		}
	}
}

// embedded_schema_json returns the compiled-in Draft 2020-12 JSON Schema
// string for `name` completely offline.
pub fn embedded_schema_json(name string) !string {
	canon := resolve_schema_name(name)!
	match canon {
		'config' {
			return $embed_file('../../schemas/v1/vulpi.config.schema.json').to_string()
		}
		'capabilities' {
			return $embed_file('../../schemas/v1/capabilities.schema.json').to_string()
		}
		'updater' {
			return $embed_file('../../schemas/v1/updater.schema.json').to_string()
		}
		'resource-manifest' {
			return $embed_file('../../schemas/v1/resource-manifest.schema.json').to_string()
		}
		else {
			return error('unknown schema "${name}"')
		}
	}
}

// schema_issues_json formats schema validation issues for `--json` output in
// `vulpi check` and tooling consumers.
pub fn schema_issues_json(command string, project_dir string, project_name string, issues []SchemaValidationIssue) string {
	mut items := []string{cap: issues.len}
	for issue in issues {
		items << '{"file":"${json_escape(issue.file)}","path":"${json_escape(issue.path)}","message":"${json_escape(issue.message)}"}'
	}
	return '{"command":"${json_escape(command)}","ok":false,"stage":"schema","exit_code":1,"project_dir":"${json_escape(project_dir)}","project_name":"${json_escape(project_name)}","issues":[${items.join(',')}]}'
}

// handle_schema executes `vulpi schema [name] [--out <path>] [--json]`.
pub fn handle_schema(parsed ParsedArgs) int {
	schemas := available_schemas()
	if parsed.subcommand == '' {
		if parsed.out_path != '' {
			out_dir := if os.is_abs_path(parsed.out_path) {
				parsed.out_path
			} else {
				os.join_path(os.abs_path(parsed.path), parsed.out_path)
			}
			os.mkdir_all(out_dir) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			mut written := []string{}
			for desc in schemas {
				body := embedded_schema_json(desc.name) or {
					eprintln('error: ${err.msg()}')
					return 1
				}
				dest := os.join_path(out_dir, desc.filename)
				os.write_file(dest, body) or {
					eprintln('error: ${err.msg()}')
					return 1
				}
				written << dest
			}
			if parsed.json {
				println('{"command":"schema","action":"export","out_dir":"${json_escape(out_dir)}","files":${json_string_array(written)}}')
			} else {
				for f in written {
					println(f)
				}
			}
			return 0
		}
		if parsed.json {
			mut items := []string{}
			for desc in schemas {
				items << '{"name":"${json_escape(desc.name)}","id":"${json_escape(desc.id)}","filename":"${json_escape(desc.filename)}","title":"${json_escape(desc.title)}"}'
			}
			println('{"command":"schema","schemas":[${items.join(',')}]}')
		} else {
			println('Available Vulpi Draft 2020-12 JSON Schemas:')
			for desc in schemas {
				println('  ${desc.name:-18s} ${desc.id}')
				println('    ${desc.description}')
			}
			println('\nUsage:\n  vulpi schema <name> [--out <file>]')
			println('  vulpi schema --out <dir>')
		}
		return 0
	}

	canon := resolve_schema_name(parsed.subcommand) or {
		eprintln('error: ${err.msg()}')
		return 2
	}
	content := embedded_schema_json(canon) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	mut selected := SchemaDescriptor{}
	for desc in schemas {
		if desc.name == canon {
			selected = desc
			break
		}
	}
	if parsed.out_path != '' {
		out_abs := if os.is_abs_path(parsed.out_path) {
			parsed.out_path
		} else {
			os.join_path(os.abs_path(parsed.path), parsed.out_path)
		}
		dest := if os.is_dir(out_abs) { os.join_path(out_abs, selected.filename) } else { out_abs }
		os.mkdir_all(os.dir(dest)) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		os.write_file(dest, content) or {
			eprintln('error: ${err.msg()}')
			return 1
		}
		if parsed.json {
			println('{"command":"schema","name":"${json_escape(selected.name)}","id":"${json_escape(selected.id)}","out":"${json_escape(dest)}","bytes":${content.len}}')
		} else {
			println(dest)
		}
		return 0
	}
	print(content)
	if !content.ends_with('\n') {
		println('')
	}
	return 0
}

// validate_json_against_schema checks `raw_json` structurally against the
// embedded Draft 2020-12 JSON Schema named `schema_name`.
pub fn validate_json_against_schema(raw_json string, schema_name string, file_label string) []SchemaValidationIssue {
	label := if file_label == '' { '<memory>' } else { file_label }
	schema_raw := embedded_schema_json(schema_name) or {
		return [
			SchemaValidationIssue{
				file:    label
				path:    r'$'
				message: err.msg()
			},
		]
	}
	schema_any := json2.decode[json2.Any](schema_raw) or {
		return [
			SchemaValidationIssue{
				file:    label
				path:    r'$'
				message: 'internal schema parse failure: ${err.msg()}'
			},
		]
	}
	doc_any := json2.decode[json2.Any](raw_json.trim_space()) or {
		return [
			SchemaValidationIssue{
				file:    label
				path:    r'$'
				message: 'invalid JSON: ${err.msg()}'
			},
		]
	}
	root_schema := schema_any.as_map()
	mut defs := map[string]json2.Any{}
	if defs_any := root_schema[r'$defs'] {
		defs = defs_any.as_map()
	}
	mut issues := []SchemaValidationIssue{}
	if schema_name == 'config' && doc_any is map[string]json2.Any {
		mut doc_map := doc_any.as_map()
		if cli_val := doc_map['cli'] {
			validate_cli_config_schema(cli_val, r'$.cli', label, mut issues)
			doc_map.delete('cli')
			validate_node(json2.Any(doc_map), root_schema, defs, r'$', label, mut issues)
			return issues
		}
	}
	validate_node(doc_any, root_schema, defs, r'$', label, mut issues)
	return issues
}

fn validate_cli_config_schema(node json2.Any, path string, file_label string, mut issues []SchemaValidationIssue) {
	if node !is map[string]json2.Any {
		issues << SchemaValidationIssue{
			file:    file_label
			path:    path
			message: 'expected object for declarative cli configuration'
		}
		return
	}
	m := node.as_map()
	allowed := ['name', 'version', 'description', 'longDescription', 'long_description', 'beforeHelp',
		'before_help', 'afterHelp', 'after_help', 'args', 'subcommands']
	for k, v in m {
		if k !in allowed {
			issues << SchemaValidationIssue{
				file:    file_label
				path:    '${path}.${k}'
				message: 'unknown field "${k}" in cli configuration'
			}
			continue
		}
		match k {
			'args' {
				if v !is []json2.Any {
					issues << SchemaValidationIssue{
						file:    file_label
						path:    '${path}.args'
						message: 'expected array for cli.args'
					}
					continue
				}
				arg_allowed := ['name', 'short', 'long', 'description', 'takesValue', 'takes_value',
					'multiple', 'multipleOccurrences', 'multiple_occurrences', 'required', 'index',
					'defaultValue', 'default_value', 'possibleValues', 'possible_values']
				for i, item in v.as_array() {
					if item !is map[string]json2.Any {
						issues << SchemaValidationIssue{
							file:    file_label
							path:    '${path}.args[${i}]'
							message: 'expected object for cli arg definition'
						}
						continue
					}
					am := item.as_map()
					if 'name' !in am {
						issues << SchemaValidationIssue{
							file:    file_label
							path:    '${path}.args[${i}].name'
							message: 'missing required field "name"'
						}
					}
					for ak, _ in am {
						if ak !in arg_allowed {
							issues << SchemaValidationIssue{
								file:    file_label
								path:    '${path}.args[${i}].${ak}'
								message: 'unknown field "${ak}" in cli arg definition'
							}
						}
					}
				}
			}
			'subcommands' {
				if v !is map[string]json2.Any {
					issues << SchemaValidationIssue{
						file:    file_label
						path:    '${path}.subcommands'
						message: 'expected object for cli.subcommands'
					}
					continue
				}
				for sub_name, sub_val in v.as_map() {
					validate_cli_config_schema(sub_val, '${path}.subcommands.${sub_name}',
						file_label, mut issues)
				}
			}
			else {
				if v !is string {
					issues << SchemaValidationIssue{
						file:    file_label
						path:    '${path}.${k}'
						message: 'expected string for cli.${k}'
					}
				}
			}
		}
	}
}

// validate_project_json_files checks `vulpi.config.json`,
// `vulpi.capabilities.json`, and `capabilities/*.json` under `project_dir`
// against their Draft 2020-12 JSON Schemas.
pub fn validate_project_json_files(project_dir string) []SchemaValidationIssue {
	abs_dir := os.abs_path(project_dir)
	mut issues := []SchemaValidationIssue{}
	cfg_path := os.join_path(abs_dir, 'vulpi.config.json')
	if os.is_file(cfg_path) {
		raw := os.read_file(cfg_path) or { '' }
		issues << validate_json_against_schema(raw, 'config', 'vulpi.config.json')
	}
	caps_path := os.join_path(abs_dir, 'vulpi.capabilities.json')
	if os.is_file(caps_path) {
		raw := os.read_file(caps_path) or { '' }
		issues << validate_json_against_schema(raw, 'capabilities', 'vulpi.capabilities.json')
	}
	caps_dir := os.join_path(abs_dir, 'capabilities')
	if os.is_dir(caps_dir) {
		mut entries := os.ls(caps_dir) or { []string{} }
		entries.sort()
		for entry in entries {
			if !entry.ends_with('.json') {
				continue
			}
			full := os.join_path(caps_dir, entry)
			if os.is_file(full) {
				raw := os.read_file(full) or { '' }
				issues << validate_json_against_schema(raw, 'capabilities', 'capabilities/${entry}')
			}
		}
	}
	return issues
}

fn resolve_schema_node(schema_map map[string]json2.Any, defs map[string]json2.Any) map[string]json2.Any {
	mut cur := schema_map.clone()
	ref_prefix := r'#/$defs/'
	for _ in 0 .. 8 {
		ref_any := cur[r'$ref'] or { break }
		ref_str := json_as_string(ref_any)
		if !ref_str.starts_with(ref_prefix) {
			break
		}
		def_key := ref_str[ref_prefix.len..]
		target := defs[def_key] or { break }
		cur = target.as_map()
	}
	return cur
}

fn validate_node(val json2.Any, raw_schema map[string]json2.Any, defs map[string]json2.Any, path string, file_label string, mut issues []SchemaValidationIssue) {
	schema := resolve_schema_node(raw_schema, defs)

	if one_of_any := schema['oneOf'] {
		branches := one_of_any.as_array()
		mut matches := 0
		for branch_any in branches {
			mut sub_issues := []SchemaValidationIssue{}
			validate_node(val, branch_any.as_map(), defs, path, file_label, mut sub_issues)
			if sub_issues.len == 0 {
				matches++
			}
		}
		if matches != 1 {
			issues << SchemaValidationIssue{
				file:    file_label
				path:    path
				message: if matches == 0 {
					'value does not match any allowed oneOf schema variant'
				} else {
					'value ambiguously matches multiple oneOf schema variants'
				}
			}
		}
		return
	}

	if expected_type_any := schema['type'] {
		expected_type := json_as_string(expected_type_any)
		if !json_matches_type(val, expected_type) {
			issues << SchemaValidationIssue{
				file:    file_label
				path:    path
				message: 'expected type "${expected_type}", got ${json_type_name(val)}'
			}
			return
		}
	}

	if any_of_any := schema['anyOf'] {
		branches := any_of_any.as_array()
		mut matched := false
		for branch_any in branches {
			mut sub_issues := []SchemaValidationIssue{}
			validate_node(val, branch_any.as_map(), defs, path, file_label, mut sub_issues)
			if sub_issues.len == 0 {
				matched = true
				break
			}
		}
		if !matched {
			issues << SchemaValidationIssue{
				file:    file_label
				path:    path
				message: 'object is missing required fields (failed anyOf constraint)'
			}
		}
	}

	if enum_any := schema['enum'] {
		allowed := enum_any.as_array()
		val_str := json_scalar_str(val)
		mut found := false
		mut allowed_strs := []string{}
		for item in allowed {
			s := json_scalar_str(item)
			allowed_strs << s
			if s == val_str && json_type_name(item) == json_type_name(val) {
				found = true
			}
		}
		if !found {
			issues << SchemaValidationIssue{
				file:    file_label
				path:    path
				message: 'value "${val_str}" must be one of [${allowed_strs.join(', ')}]'
			}
		}
	}

	if val is string {
		validate_string_constraints(val, schema, path, file_label, mut issues)
		return
	}
	if json_matches_type(val, 'integer') {
		num := json_as_i64(val)
		if min_any := schema['minimum'] {
			min_val := json_as_i64(min_any)
			if num < min_val {
				issues << SchemaValidationIssue{
					file:    file_label
					path:    path
					message: 'integer ${num} is less than minimum ${min_val}'
				}
			}
		}
		if max_any := schema['maximum'] {
			max_val := json_as_i64(max_any)
			if num > max_val {
				issues << SchemaValidationIssue{
					file:    file_label
					path:    path
					message: 'integer ${num} exceeds maximum ${max_val}'
				}
			}
		}
		return
	}
	if val is []json2.Any {
		if min_items_any := schema['minItems'] {
			min_items := int(json_as_i64(min_items_any))
			if val.len < min_items {
				issues << SchemaValidationIssue{
					file:    file_label
					path:    path
					message: 'array requires at least ${min_items} item(s)'
				}
			}
		}
		if items_any := schema['items'] {
			item_schema := items_any.as_map()
			for idx, elem in val {
				validate_node(elem, item_schema, defs, '${path}[${idx}]', file_label, mut
					issues)
			}
		}
		return
	}
	if val is map[string]json2.Any {
		if min_props_any := schema['minProperties'] {
			min_props := int(json_as_i64(min_props_any))
			if val.len < min_props {
				issues << SchemaValidationIssue{
					file:    file_label
					path:    path
					message: 'object requires at least ${min_props} property(ies)'
				}
			}
		}
		if req_any := schema['required'] {
			for r in req_any.as_array() {
				req_key := json_as_string(r)
				if req_key !in val {
					issues << SchemaValidationIssue{
						file:    file_label
						path:    '${path}.${req_key}'
						message: 'missing required property "${req_key}"'
					}
				}
			}
		}
		mut props_map := map[string]json2.Any{}
		if p_any := schema['properties'] {
			props_map = p_any.as_map()
		}
		mut reject_additional := false
		mut additional_schema := map[string]json2.Any{}
		mut has_additional_schema := false
		if add_any := schema['additionalProperties'] {
			if add_any is bool {
				reject_additional = !add_any
			} else if add_any is map[string]json2.Any {
				additional_schema = add_any.as_map()
				has_additional_schema = true
			}
		}
		mut keys := val.keys()
		keys.sort()
		for k in keys {
			child := val[k] or { continue }
			child_path := '${path}.${k}'
			if prop_any := props_map[k] {
				validate_node(child, prop_any.as_map(), defs, child_path, file_label, mut
					issues)
			} else if reject_additional {
				issues << SchemaValidationIssue{
					file:    file_label
					path:    child_path
					message: 'unknown field "${k}" is not allowed by schema'
				}
			} else if has_additional_schema {
				validate_node(child, additional_schema, defs, child_path, file_label, mut
					issues)
			}
		}
	}
}

fn validate_string_constraints(s string, schema map[string]json2.Any, path string, file_label string, mut issues []SchemaValidationIssue) {
	if min_len_any := schema['minLength'] {
		min_len := int(json_as_i64(min_len_any))
		if s.len < min_len {
			issues << SchemaValidationIssue{
				file:    file_label
				path:    path
				message: 'string length ${s.len} is shorter than minLength ${min_len}'
			}
		}
	}
	if pat_any := schema['pattern'] {
		pat := json_as_string(pat_any)
		if pat != '' && !matches_schema_pattern(s, pat) {
			issues << SchemaValidationIssue{
				file:    file_label
				path:    path
				message: 'string "${s}" does not match pattern "${pat}"'
			}
		}
	}
}

fn is_hex_str(s string) bool {
	if s.len == 0 {
		return false
	}
	for ch in s {
		if !((ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`) || (ch >= `A` && ch <= `F`)) {
			return false
		}
	}
	return true
}

fn is_reverse_dns_app_id(s string) bool {
	parts := s.split('.')
	if parts.len < 2 || parts[0].len == 0 {
		return false
	}
	first := parts[0][0]
	if !((first >= `a` && first <= `z`) || (first >= `A` && first <= `Z`)) {
		return false
	}
	for part in parts {
		if part.len == 0 {
			return false
		}
		for ch in part {
			if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
				|| (ch >= `0` && ch <= `9`) || ch == `_` || ch == `-`) {
				return false
			}
		}
	}
	return true
}

fn is_semver_str(s string) bool {
	mut base := s
	if plus_idx := base.index('+') {
		if plus_idx + 1 >= base.len {
			return false
		}
		base = base[..plus_idx]
	}
	if dash_idx := base.index('-') {
		if dash_idx + 1 >= base.len {
			return false
		}
		base = base[..dash_idx]
	}
	parts := base.split('.')
	if parts.len != 3 {
		return false
	}
	for part in parts {
		if part.len == 0 {
			return false
		}
		for ch in part {
			if ch < `0` || ch > `9` {
				return false
			}
		}
	}
	return true
}

fn matches_schema_pattern(s string, pat string) bool {
	if pat == r'^(?!(javascript|data|vbscript):).+$' {
		lower := s.trim_space().to_lower()
		return s.len > 0 && !lower.starts_with('javascript:') && !lower.starts_with('data:')
			&& !lower.starts_with('vbscript:')
	}
	if pat == r'^(?!/)(?!.*\.\.).+$' {
		return s.len > 0 && !s.starts_with('/') && !s.contains('..') && !s.contains('\0')
	}
	if pat == r'^https://.+$' || pat == r'^https://.+' {
		return s.starts_with('https://') && s.len > 'https://'.len
	}
	if pat == r'^[^:/\s*@]+(:[0-9]{1,5})?$' {
		return s.len > 0 && !s.contains('://') && !s.contains('/') && !s.contains('*')
			&& !s.contains('@') && !s.contains(' ')
	}
	if pat == r'^[0-9a-fA-F]{64}$' {
		return s.len == 64 && is_hex_str(s)
	}
	if pat == r'^([0-9a-fA-F]{16})?$' {
		return s == '' || (s.len == 16 && is_hex_str(s))
	}
	if pat == r'^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$' {
		return s.starts_with('#') && (s.len == 7 || s.len == 9) && is_hex_str(s[1..])
	}
	if pat == r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' {
		parts := s.split('-')
		return parts.len == 5 && parts[0].len == 8 && parts[1].len == 4 && parts[2].len == 4
			&& parts[3].len == 4 && parts[4].len == 12 && parts.all(is_hex_str(it))
	}
	if pat.contains(r'(\.[A-Za-z0-9_-]+)+') {
		return is_reverse_dns_app_id(s)
	}
	if pat.starts_with(r'^[0-9]+\.[0-9]+\.[0-9]+') {
		return is_semver_str(s)
	}
	mut re := regex.regex_opt(pat) or { return false }
	start, end := re.match_string(s)
	return start == 0 && end == s.len
}

fn json_matches_type(v json2.Any, want string) bool {
	match want {
		'string' {
			return v is string
		}
		'boolean' {
			return v is bool
		}
		'object' {
			return v is map[string]json2.Any
		}
		'array' {
			return v is []json2.Any
		}
		'integer' {
			return match v {
				i8, i16, i32, int, i64, u8, u16, u32, u64 { true }
				f64 { v == f64(i64(v)) }
				else { false }
			}
		}
		'number' {
			return match v {
				i8, i16, i32, int, i64, u8, u16, u32, u64, f32, f64 { true }
				else { false }
			}
		}
		else {
			return true
		}
	}
}

fn json_type_name(v json2.Any) string {
	return match v {
		string { 'string' }
		bool { 'boolean' }
		map[string]json2.Any { 'object' }
		[]json2.Any { 'array' }
		i8, i16, i32, int, i64, u8, u16, u32, u64 { 'integer' }
		f32, f64 { 'number' }
		json2.Null { 'null' }
		else { 'unknown' }
	}
}

fn json_as_string(v json2.Any) string {
	return match v {
		string { v }
		else { '' }
	}
}

fn json_as_i64(v json2.Any) i64 {
	return match v {
		i8, i16, i32, int, i64, u8, u16, u32, u64, f32, f64 { v.i64() }
		else { 0 }
	}
}

fn json_scalar_str(v json2.Any) string {
	return match v {
		string { v }
		bool {
			if v { 'true' } else { 'false' }
		}
		i8, i16, i32, int, i64, u8, u16, u32, u64 { v.i64().str() }
		else { '' }
	}
}
