// Canonical command schema descriptors, JSON Schema export, and
// deterministic TypeScript + `.d.ts` binding generation for vulpi.ipc.
module ipc

import json2
import strings

// SchemaKind identifies the primitive or composite type of a command
// input/output field or top-level command return value.
pub enum SchemaKind {
	// string_type maps to TypeScript `string` / JSON Schema `"string"`.
	string_type
	// int_type maps to TypeScript `number` / JSON Schema `"integer"`.
	int_type
	// float_type maps to TypeScript `number` / JSON Schema `"number"`.
	float_type
	// bool_type maps to TypeScript `boolean` / JSON Schema `"boolean"`.
	bool_type
	// bytes_type maps to TypeScript `Uint8Array` / JSON Schema `"string"` (base64).
	bytes_type
	// object_type maps to TypeScript `Record<string, unknown>` / JSON Schema `"object"`.
	object_type
	// array_type maps to TypeScript `string[]` / JSON Schema `"array"`.
	array_type
	// void_type maps to TypeScript `void` / JSON Schema `"null"`.
	void_type
}

// FieldSpec describes one typed field of a command input or output.
pub struct FieldSpec {
pub:
	// name is the property or parameter identifier.
	name string
	// kind is the canonical schema type.
	kind SchemaKind = .string_type
	// required marks whether the field must be provided.
	required bool = true
	// description documents the field for generated TS comments and schemas.
	description string
	// ts_type overrides the emitted TypeScript type when non-empty.
	ts_type string
}

// CommandSpec is the canonical V source-of-truth descriptor for one IPC
// command, driving JSON Schema export and TypeScript binding codegen.
pub struct CommandSpec {
pub:
	// command is the IPC command name (for example `fs.read`).
	command string
	// description summarizes what the command does.
	description string
	// capability is the capability name required to invoke this command.
	capability string
	// payload_format describes the wire payload (`text`, `json`, `binary`, `empty`).
	payload_format string = 'text'
	// streaming is true when the command emits frames via `ipc.Channel`.
	streaming bool
	// input_type_name names the generated TypeScript input interface.
	input_type_name string
	// input_fields lists the structured fields of the command input.
	input_fields []FieldSpec
	// output_type_name names the generated TypeScript output interface.
	output_type_name string
	// output_kind describes the return value when `output_fields` is empty.
	output_kind SchemaKind = .string_type
	// output_fields lists the structured fields of a JSON object response.
	output_fields []FieldSpec
	// max_payload_bytes optionally overrides the global payload limit for this command (0 = default).
	max_payload_bytes int
}

// register_spec registers a `CommandSpec` on the router for schema
// export and codegen. It returns an error when `spec.command` is empty.
// If `spec.max_payload_bytes > 0`, it also registers the per-command limit
// on the router unless a handler-level override was already set.
pub fn (mut r Router) register_spec(spec CommandSpec) ! {
	if spec.command.trim_space() == '' {
		return error('ipc: command spec must have a non-empty command')
	}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.schemas[spec.command] = spec
	if spec.max_payload_bytes > 0 && spec.command !in st.command_max_payload_bytes {
		st.command_max_payload_bytes[spec.command] = spec.max_payload_bytes
	}
}

// get_spec returns the registered `CommandSpec` for `command`.
pub fn (r Router) get_spec(command string) !CommandSpec {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	return st.schemas[command] or {
		return error('ipc: unknown command spec "${command}"')
	}
}

// specs returns all registered `CommandSpec` entries sorted by `command`.
pub fn (r Router) specs() []CommandSpec {
	mut st := r.ensure_state()
	st.mu.rlock()
	mut keys := st.schemas.keys()
	keys.sort()
	mut out := []CommandSpec{cap: keys.len}
	for k in keys {
		if s := st.schemas[k] {
			out << s
		}
	}
	st.mu.runlock()
	return out
}

// schema_kind_ts returns the TypeScript type name for a `SchemaKind`.
fn schema_kind_ts(kind SchemaKind) string {
	return match kind {
		.string_type { 'string' }
		.int_type, .float_type { 'number' }
		.bool_type { 'boolean' }
		.bytes_type { 'Uint8Array' }
		.object_type { 'Record<string, string>' }
		.array_type { 'string[]' }
		.void_type { 'void' }
	}
}

// schema_kind_json returns the JSON Schema type string for a `SchemaKind`.
fn schema_kind_json(kind SchemaKind) string {
	return match kind {
		.string_type, .bytes_type { 'string' }
		.int_type { 'integer' }
		.float_type { 'number' }
		.bool_type { 'boolean' }
		.object_type { 'object' }
		.array_type { 'array' }
		.void_type { 'null' }
	}
}

// sorted_specs returns a deterministically sorted copy of `specs`.
fn sorted_specs(specs []CommandSpec) []CommandSpec {
	mut out := specs.clone()
	out.sort(a.command < b.command)
	return out
}

// pascal_case converts `fs.read_bytes` or `os.info` to `FsReadBytes` / `OsInfo`.
fn pascal_case(command string) string {
	mut b := strings.new_builder(command.len)
	mut upper_next := true
	for ch in command {
		if ch == `.` || ch == `_` || ch == `-` || ch == `:` {
			upper_next = true
			continue
		}
		if upper_next {
			b.write_string(ch.ascii_str().to_upper())
			upper_next = false
		} else {
			b.write_u8(ch)
		}
	}
	return b.str()
}

// camel_case converts `fs.read_bytes` to `fsReadBytes`.
fn camel_case(command string) string {
	p := pascal_case(command)
	if p == '' {
		return ''
	}
	return p[..1].to_lower() + p[1..]
}

// JsonSchemaField is the JSON-serializable schema for one field.
struct JsonSchemaField {
	field_type  string @[json: 'type']
	description string
	format      string
}

// JsonSchemaCommand is the JSON-serializable schema for one command.
struct JsonSchemaCommand {
	command           string
	description       string
	capability        string
	payload_format    string
	streaming         bool
	max_payload_bytes int
	input_schema      map[string]JsonSchemaField
	required_input    []string
	output_type       string
	output_schema     map[string]JsonSchemaField
}

// JsonSchemaCatalog is the top-level exported schema catalog.
struct JsonSchemaCatalog {
	schema   string @[json: '$schema']
	title    string
	commands []JsonSchemaCommand
}

// export_json_schema exports `specs` as a deterministic JSON Schema
// catalog document serialized via `x.json2`.
pub fn export_json_schema(specs []CommandSpec) string {
	ordered := sorted_specs(specs)
	mut cmds := []JsonSchemaCommand{cap: ordered.len}
	for spec in ordered {
		mut in_map := map[string]JsonSchemaField{}
		mut req := []string{}
		for f in spec.input_fields {
			in_map[f.name] = JsonSchemaField{
				field_type:  schema_kind_json(f.kind)
				description: f.description
				format:      if f.kind == .bytes_type { 'byte' } else { '' }
			}
			if f.required {
				req << f.name
			}
		}
		mut out_map := map[string]JsonSchemaField{}
		for f in spec.output_fields {
			out_map[f.name] = JsonSchemaField{
				field_type:  schema_kind_json(f.kind)
				description: f.description
				format:      if f.kind == .bytes_type { 'byte' } else { '' }
			}
		}
		out_type := if spec.output_fields.len > 0 {
			'object'
		} else {
			schema_kind_json(spec.output_kind)
		}
		cmds << JsonSchemaCommand{
			command:           spec.command
			description:       spec.description
			capability:        spec.capability
			payload_format:    spec.payload_format
			streaming:         spec.streaming
			max_payload_bytes: spec.max_payload_bytes
			input_schema:      in_map
			required_input:    req
			output_type:       out_type
			output_schema:     out_map
		}
	}
	catalog := JsonSchemaCatalog{
		schema:   'https://json-schema.org/draft/2020-12/schema'
		title:    'Vulpi IPC Command Schema'
		commands: cmds
	}
	return json2.encode(catalog, prettify: true, indent_string: '  ')
}

// resolve_input_type returns the TypeScript type for a command's input.
fn resolve_input_type(spec CommandSpec) string {
	if spec.input_fields.len == 0 {
		return if spec.payload_format == 'empty' { 'void' } else { 'string' }
	}
	return if spec.input_type_name != '' {
		spec.input_type_name
	} else {
		'${pascal_case(spec.command)}Input'
	}
}

// resolve_output_type returns the TypeScript type for a command's output.
fn resolve_output_type(spec CommandSpec) string {
	if spec.output_fields.len > 0 {
		return if spec.output_type_name != '' {
			spec.output_type_name
		} else {
			'${pascal_case(spec.command)}Output'
		}
	}
	return schema_kind_ts(spec.output_kind)
}

// write_ts_interfaces writes shared TypeScript interfaces for `ordered`.
fn write_ts_interfaces(mut b strings.Builder, ordered []CommandSpec) {
	b.write_string('export interface VulpiInvoker {\n')
	b.write_string('  invoke<T = string>(command: string, payload?: string): Promise<T>;\n')
	b.write_string('}\n\n')
	for spec in ordered {
		if spec.input_fields.len > 0 {
			in_name := resolve_input_type(spec)
			b.write_string('export interface ${in_name} {\n')
			for f in spec.input_fields {
				ts_t := if f.ts_type != '' { f.ts_type } else { schema_kind_ts(f.kind) }
				opt := if f.required { '' } else { '?' }
				if f.description != '' {
					b.write_string('  /** ${f.description} */\n')
				}
				b.write_string('  ${f.name}${opt}: ${ts_t};\n')
			}
			b.write_string('}\n\n')
		}
		if spec.output_fields.len > 0 {
			out_name := resolve_output_type(spec)
			b.write_string('export interface ${out_name} {\n')
			for f in spec.output_fields {
				ts_t := if f.ts_type != '' { f.ts_type } else { schema_kind_ts(f.kind) }
				opt := if f.required { '' } else { '?' }
				if f.description != '' {
					b.write_string('  /** ${f.description} */\n')
				}
				b.write_string('  ${f.name}${opt}: ${ts_t};\n')
			}
			b.write_string('}\n\n')
		}
	}
	b.write_string('export interface VulpiCommandMap {\n')
	for spec in ordered {
		in_t := resolve_input_type(spec)
		out_t := resolve_output_type(spec)
		b.write_string("  '${spec.command}': { input: ${in_t}; output: ${out_t} };\n")
	}
	b.write_string('}\n\n')
	b.write_string('export type VulpiCommandName = keyof VulpiCommandMap;\n\n')
}

// write_ts_command_limits_dts writes the per-command payload byte limits declaration
// when any spec sets `max_payload_bytes > 0`.
fn write_ts_command_limits_dts(mut b strings.Builder, ordered []CommandSpec) {
	mut has_limits := false
	for spec in ordered {
		if spec.max_payload_bytes > 0 {
			has_limits = true
			break
		}
	}
	if !has_limits {
		return
	}
	b.write_string('export declare const VULPI_COMMAND_LIMITS: Readonly<Partial<Record<VulpiCommandName, number>>>;\n\n')
}

// write_ts_command_limits_runtime writes the frozen per-command payload byte limits map
// when any spec sets `max_payload_bytes > 0`.
fn write_ts_command_limits_runtime(mut b strings.Builder, ordered []CommandSpec) {
	mut has_limits := false
	for spec in ordered {
		if spec.max_payload_bytes > 0 {
			has_limits = true
			break
		}
	}
	if !has_limits {
		return
	}
	b.write_string('export const VULPI_COMMAND_LIMITS: Readonly<Partial<Record<VulpiCommandName, number>>> = Object.freeze({\n')
	for spec in ordered {
		if spec.max_payload_bytes > 0 {
			b.write_string("  '${spec.command}': ${spec.max_payload_bytes},\n")
		}
	}
	b.write_string('});\n\n')
}

// generate_typescript_dts generates deterministic TypeScript `.d.ts`
// declarations from `specs`.
pub fn generate_typescript_dts(specs []CommandSpec) string {
	ordered := sorted_specs(specs)
	mut b := strings.new_builder(2048)
	b.write_string('// Code generated by vulpi.ipc. DO NOT EDIT.\n\n')
	write_ts_interfaces(mut b, ordered)
	write_ts_command_limits_dts(mut b, ordered)
	b.write_string('export interface VulpiTypedClient {\n')
	for spec in ordered {
		fn_name := camel_case(spec.command)
		in_t := resolve_input_type(spec)
		out_t := resolve_output_type(spec)
		arg := if in_t == 'void' { '' } else { 'input: ${in_t}' }
		if spec.description != '' {
			b.write_string('  /** ${spec.description} */\n')
		}
		b.write_string('  ${fn_name}(${arg}): Promise<${out_t}>;\n')
	}
	b.write_string('}\n\n')
	b.write_string('export declare function createTypedClient(invoker: VulpiInvoker): VulpiTypedClient;\n')
	return b.str()
}

// generate_typescript_bindings generates deterministic, strict
// TypeScript bindings and runtime typed wrappers from `specs`.
pub fn generate_typescript_bindings(specs []CommandSpec) string {
	ordered := sorted_specs(specs)
	mut b := strings.new_builder(4096)
	b.write_string('// Code generated by vulpi.ipc. DO NOT EDIT.\n\n')
	write_ts_interfaces(mut b, ordered)
	write_ts_command_limits_runtime(mut b, ordered)
	b.write_string('export interface VulpiTypedClient {\n')
	for spec in ordered {
		fn_name := camel_case(spec.command)
		in_t := resolve_input_type(spec)
		out_t := resolve_output_type(spec)
		arg := if in_t == 'void' { '' } else { 'input: ${in_t}' }
		b.write_string('  ${fn_name}(${arg}): Promise<${out_t}>;\n')
	}
	b.write_string('}\n\n')
	b.write_string('export function createTypedClient(invoker: VulpiInvoker): VulpiTypedClient {\n')
	b.write_string('  return {\n')
	for spec in ordered {
		fn_name := camel_case(spec.command)
		in_t := resolve_input_type(spec)
		out_t := resolve_output_type(spec)
		arg := if in_t == 'void' { '' } else { 'input: ${in_t}' }
		b.write_string('    async ${fn_name}(${arg}): Promise<${out_t}> {\n')
		mut payload_expr := "''"
		if in_t != 'void' {
			if spec.input_fields.len == 0 {
				payload_expr = 'input'
			} else if spec.payload_format == 'json' {
				payload_expr = 'JSON.stringify(input)'
			} else if spec.input_fields.len == 2 {
				f0 := spec.input_fields[0].name
				f1 := spec.input_fields[1].name
				payload_expr = '`\${input.${f0}}\\n\${input.${f1}}`'
			} else {
				payload_expr = 'JSON.stringify(input)'
			}
		}
		if spec.max_payload_bytes > 0 && in_t != 'void' {
			b.write_string('      const __payload = ${payload_expr};\n')
			b.write_string('      if (typeof __payload === "string" && __payload.length > ${spec.max_payload_bytes}) {\n')
			b.write_string('        throw new Error(\'payload_too_large: command "${spec.command}" payload exceeds max_payload_bytes ${spec.max_payload_bytes}\');\n')
			b.write_string('      }\n')
			payload_expr = '__payload'
		}
		if spec.output_fields.len > 0 {
			b.write_string("      const raw = await invoker.invoke<string>('${spec.command}', ${payload_expr});\n")
			b.write_string('      return JSON.parse(raw) as ${out_t};\n')
		} else if spec.output_kind == .bool_type {
			b.write_string("      const raw = await invoker.invoke<string>('${spec.command}', ${payload_expr});\n")
			b.write_string("      return raw === 'true';\n")
		} else if spec.output_kind == .int_type || spec.output_kind == .float_type {
			b.write_string("      const raw = await invoker.invoke<string>('${spec.command}', ${payload_expr});\n")
			b.write_string('      return Number(raw);\n')
		} else if spec.output_kind == .array_type {
			b.write_string("      const raw = await invoker.invoke<string>('${spec.command}', ${payload_expr});\n")
			b.write_string("      return raw === '' ? [] : raw.split('\\n');\n")
		} else if spec.output_kind == .void_type {
			b.write_string("      await invoker.invoke<string>('${spec.command}', ${payload_expr});\n")
		} else {
			b.write_string("      return invoker.invoke<${out_t}>('${spec.command}', ${payload_expr});\n")
		}
		b.write_string('    },\n')
	}
	b.write_string('  };\n')
	b.write_string('}\n')
	return b.str()
}
