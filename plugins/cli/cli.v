// Module vulpi.plugins.cli provides declarative command-line argument parsing
// driven by a `cli` section in `vulpi.config.json`, automatic `--help` and
// `--version` generation (with Windows parent-console attachment), second-launch
// argument parsing, and JSON serialization for the gated `cli.matches` command.
module cli

import json2
import strings
import sync

// ArgDef declares a single flag, option, or positional argument.
pub struct ArgDef {
pub:
	// name is the unique key used in `Matches.args` (and default `--<name>` flag).
	name string
	// short is an optional single-character short flag (e.g. `m` for `-m`).
	short string
	// long optionally overrides the long flag name (`--<long>`). Defaults to `name` when `index == 0`.
	long string
	// description is shown in generated `--help` output.
	description string
	// takes_value indicates whether the option expects a value (`true`) or is a boolean flag (`false`).
	takes_value bool
	// multiple allows the option or positional argument to collect multiple values.
	multiple bool
	// multiple_occurrences allows repeated boolean flags (e.g. `-vvv`) and counts occurrences.
	multiple_occurrences bool
	// required fails parsing if the argument is absent and has no `default_value`.
	required bool
	// index is the 1-based positional slot (`0` means named flag/option; `>= 1` means positional).
	index int
	// default_value supplies a fallback string value when the argument is omitted.
	default_value string
	// possible_values constrains accepted string values when non-empty.
	possible_values []string
}

// SubcommandDef declares a nested command with its own arguments and subcommands.
pub struct SubcommandDef {
pub:
	// description is shown in generated `--help` output.
	description string
	// long_description is shown as extended help for the subcommand.
	long_description string
	// before_help is printed before the usage header.
	before_help string
	// after_help is printed after options/subcommands.
	after_help string
	// args lists arguments accepted by this subcommand.
	args []ArgDef
	// subcommands maps nested subcommand names to their definitions.
	subcommands map[string]SubcommandDef
}

// CliConfig is the declarative CLI specification loaded from `vulpi.config.json` (`cli` block).
pub struct CliConfig {
pub:
	// name is the application binary name shown in usage/version output.
	name string
	// version is the version string printed by `--version` / `-V`.
	version string
	// description is the short summary printed by `--help`.
	description string
	// long_description is an optional extended description printed by `--help`.
	long_description string
	// before_help is optional text printed before the usage header.
	before_help string
	// after_help is optional text printed at the end of `--help`.
	after_help string
	// args lists top-level flags, options, and positional arguments.
	args []ArgDef
	// subcommands maps subcommand names to their definitions.
	subcommands map[string]SubcommandDef
}

// ArgValueKind identifies the value variant stored inside an `ArgMatch`.
pub enum ArgValueKind {
	none_value
	bool_value
	string_value
	string_list_value
}

// ArgMatch represents one parsed argument entry in `Matches.args`.
pub struct ArgMatch {
pub:
	// kind distinguishes absent/null, boolean flag, single string, or multi-string values.
	kind ArgValueKind
	// bool_val stores the boolean flag state when `kind == .bool_value`.
	bool_val bool
	// str_val stores the single string value when `kind == .string_value`.
	str_val string
	// list_val stores multiple values when `kind == .string_list_value`.
	list_val []string
	// occurrences counts how many times the flag or option appeared in argv.
	occurrences int
}

// is_present returns true when the argument appeared on the command line or received a value.
pub fn (m ArgMatch) is_present() bool {
	return m.occurrences > 0 || m.kind != .none_value
}

// as_bool returns the boolean value of a flag match.
pub fn (m ArgMatch) as_bool() bool {
	return m.kind == .bool_value && m.bool_val
}

// as_string returns the string value (or first item of a multi-value match).
pub fn (m ArgMatch) as_string() string {
	if m.kind == .string_value {
		return m.str_val
	}
	if m.kind == .string_list_value && m.list_val.len > 0 {
		return m.list_val[0]
	}
	return ''
}

// as_strings returns all string values for single-value or multi-value matches.
pub fn (m ArgMatch) as_strings() []string {
	if m.kind == .string_list_value {
		return m.list_val.clone()
	}
	if m.kind == .string_value {
		return [m.str_val]
	}
	return []string{}
}

// SubcommandMatch captures a matched subcommand name and its nested `Matches`.
@[heap]
pub struct SubcommandMatch {
pub:
	// name is the matched subcommand name.
	name string
	// matches holds the parsed arguments and any further nested subcommand.
	matches Matches
}

// Matches is the complete parsed argument tree returned to V and JS callers.
pub struct Matches {
pub:
	// args maps declared argument names to their matched values and occurrence counts.
	args map[string]ArgMatch
	// subcommand holds the matched subcommand, if any.
	subcommand ?&SubcommandMatch
}

// ParseAction indicates whether argument parsing produced matches or a
// help/version early-exit response.
pub enum ParseAction {
	matched
	print_help
	print_version
}

// ParseOutcome is the pure result returned by `parse_args`.
pub struct ParseOutcome {
pub:
	// action reports whether normal matches were produced or help/version was requested.
	action ParseAction
	// matches holds the parsed argument matches when `action == .matched`.
	matches Matches
	// output holds formatted help or version text when `action != .matched`.
	output string
}

// CliManager holds the active declarative `CliConfig` and parsed launch `Matches`
// so both V application code and the `cli.matches` IPC adapter share one state.
@[heap]
pub struct CliManager {
mut:
	mu           sync.Mutex
	config       CliConfig
	has_config   bool
	last_matches Matches
	has_matches  bool
}

// new_manager creates a `CliManager` with optional initial `CliConfig`.
pub fn new_manager(cfg CliConfig) &CliManager {
	return &CliManager{
		config:     cfg
		has_config: cfg.name != '' || cfg.args.len > 0 || cfg.subcommands.len > 0
	}
}

// set_config replaces the active `CliConfig`.
pub fn (mut m CliManager) set_config(cfg CliConfig) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.config = cfg
	m.has_config = true
}

// config returns a copy of the active `CliConfig`.
pub fn (mut m CliManager) config() CliConfig {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.config
}

// set_matches stores pre-parsed `Matches` (for example after `run_or_exit`).
pub fn (mut m CliManager) set_matches(matches Matches) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.last_matches = matches
	m.has_matches = true
}

// matches returns the stored `Matches` from initial launch (or empty `Matches`).
pub fn (mut m CliManager) matches() Matches {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.last_matches
}

// parse_and_store parses `args` using the configured `CliConfig` and records
// the resulting `Matches` when `action == .matched`.
pub fn (mut m CliManager) parse_and_store(args []string) !ParseOutcome {
	cfg := m.config()
	outcome := parse_args(cfg, args)!
	if outcome.action == .matched {
		m.set_matches(outcome.matches)
	}
	return outcome
}

// parse_second_launch parses forwarded arguments from a second application
// instance using the same declarative `CliConfig` without exiting.
pub fn (mut m CliManager) parse_second_launch(args []string) !Matches {
	cfg := m.config()
	return parse_second_instance(cfg, args)!
}

// load_config_from_json parses a `CliConfig` from either a full `vulpi.config.json`
// document containing a `"cli"` block or a standalone CLI config JSON object.
pub fn load_config_from_json(raw_json string) !CliConfig {
	root_any := json2.decode[json2.Any](raw_json.trim_space()) or {
		return error('cli: invalid JSON config: ${err.msg()}')
	}
	root := root_any.as_map()

	mut fallback_name := json_str(root, 'name')
	mut fallback_version := json_str(root, 'version')
	mut fallback_desc := json_str(root, 'description')
	if app_any := root['app'] {
		app_map := app_any.as_map()
		if fallback_name == '' {
			fallback_name = json_str(app_map, 'name')
		}
		if fallback_version == '' {
			fallback_version = json_str(app_map, 'version')
		}
		if fallback_desc == '' {
			fallback_desc = json_str(app_map, 'description')
		}
	}

	cli_map := if cli_any := root['cli'] {
		cli_any.as_map()
	} else {
		root
	}

	mut name := json_str(cli_map, 'name')
	if name == '' {
		name = fallback_name
	}
	mut version := json_str(cli_map, 'version')
	if version == '' {
		version = fallback_version
	}
	mut desc := json_str(cli_map, 'description')
	if desc == '' {
		desc = fallback_desc
	}

	args := parse_arg_defs_json(cli_map)!
	subs := parse_subcommands_json(cli_map)!
	cfg := CliConfig{
		name:             name
		version:          version
		description:      desc
		long_description: first_str(cli_map, 'longDescription', 'long_description')
		before_help:      first_str(cli_map, 'beforeHelp', 'before_help')
		after_help:       first_str(cli_map, 'afterHelp', 'after_help')
		args:             args
		subcommands:      subs
	}
	validate_config(cfg)!
	return cfg
}

// validate_config checks `cfg` for duplicate or invalid argument declarations.
pub fn validate_config(cfg CliConfig) ! {
	validate_scope_defs(cfg.args, cfg.subcommands)!
}

fn validate_scope_defs(args []ArgDef, subcommands map[string]SubcommandDef) ! {
	mut seen_names := map[string]bool{}
	mut seen_shorts := map[string]bool{}
	mut seen_longs := map[string]bool{}
	mut seen_indices := map[int]bool{}
	for a in args {
		if a.name.trim_space() == '' {
			return error('cli: arg declaration missing name')
		}
		if seen_names[a.name] {
			return error('cli: duplicate arg name "${a.name}"')
		}
		seen_names[a.name] = true
		if a.index < 0 {
			return error('cli: arg "${a.name}" has negative positional index ${a.index}')
		}
		if a.index > 0 {
			if seen_indices[a.index] {
				return error('cli: duplicate positional index ${a.index}')
			}
			seen_indices[a.index] = true
			if a.short != '' || a.long != '' {
				return error('cli: positional arg "${a.name}" cannot set short or long flag names')
			}
		} else {
			if a.short != '' {
				if a.short.len != 1 {
					return error('cli: short flag for "${a.name}" must be 1 character, got "${a.short}"')
				}
				if seen_shorts[a.short] {
					return error('cli: duplicate short flag "-${a.short}"')
				}
				seen_shorts[a.short] = true
			}
			long_name := effective_long_name(a)
			if seen_longs[long_name] {
				return error('cli: duplicate long flag "--${long_name}"')
			}
			seen_longs[long_name] = true
		}
	}
	for sub_name, sub_def in subcommands {
		if sub_name.trim_space() == '' {
			return error('cli: subcommand name cannot be empty')
		}
		validate_scope_defs(sub_def.args, sub_def.subcommands)!
	}
}

// parse_args parses `args` (typically `os.args[1..]`) against `cfg`.
// When `--help`/`-h` or `--version`/`-V` is encountered, returns a `ParseOutcome`
// with `.print_help` or `.print_version` and rendered output instead of exiting.
pub fn parse_args(cfg CliConfig, args []string) !ParseOutcome {
	validate_config(cfg)!
	return parse_scope(cfg, [], cfg.args, cfg.subcommands, args, true)
}

// parse_second_instance parses forwarded arguments from a second launch using
// `cfg` without exiting on help/version flags.
pub fn parse_second_instance(cfg CliConfig, args []string) !Matches {
	validate_config(cfg)!
	outcome := parse_scope(cfg, [], cfg.args, cfg.subcommands, args, false)!
	return outcome.matches
}

// run_or_exit parses `args` during startup; if `--help` or `--version` is
// requested, it attaches to the parent console on Windows, prints the text,
// and exits with status `0` before any window is created.
pub fn run_or_exit(cfg CliConfig, args []string) !Matches {
	outcome := parse_args(cfg, args)!
	match outcome.action {
		.print_help, .print_version {
			_ = attach_parent_console()
			print(outcome.output)
			if !outcome.output.ends_with('\n') {
				println('')
			}
			exit(0)
		}
		.matched {
			return outcome.matches
		}
	}
}

// format_version renders the `--version` output for `cfg`.
pub fn format_version(cfg CliConfig) string {
	app_name := if cfg.name.trim_space() != '' { cfg.name.trim_space() } else { 'app' }
	ver := if cfg.version.trim_space() != '' { cfg.version.trim_space() } else { '0.0.0' }
	return '${app_name} ${ver}\n'
}

// format_help renders the `--help` output for `cfg` or a nested subcommand path.
pub fn format_help(cfg CliConfig, subcommand_path []string) string {
	mut scope_args := cfg.args.clone()
	mut scope_subs := cfg.subcommands.clone()
	mut desc := cfg.description
	mut long_desc := cfg.long_description
	mut before_help := cfg.before_help
	mut after_help := cfg.after_help

	for step in subcommand_path {
		if sub := scope_subs[step] {
			scope_args = sub.args.clone()
			scope_subs = sub.subcommands.clone()
			desc = sub.description
			long_desc = sub.long_description
			before_help = sub.before_help
			after_help = sub.after_help
		}
	}

	app_name := if cfg.name.trim_space() != '' { cfg.name.trim_space() } else { 'app' }
	mut cmd_header := app_name
	if subcommand_path.len > 0 {
		cmd_header += ' ' + subcommand_path.join(' ')
	}

	mut out := strings.new_builder(256)
	if before_help.trim_space() != '' {
		out.writeln(before_help.trim_space())
		out.writeln('')
	}
	if subcommand_path.len == 0 && cfg.version.trim_space() != '' {
		out.writeln('${cmd_header} ${cfg.version.trim_space()}')
	} else {
		out.writeln(cmd_header)
	}
	if long_desc.trim_space() != '' {
		out.writeln(long_desc.trim_space())
	} else if desc.trim_space() != '' {
		out.writeln(desc.trim_space())
	}

	mut positionals := []ArgDef{}
	mut options := []ArgDef{}
	for a in scope_args {
		if a.index > 0 {
			positionals << a
		} else {
			options << a
		}
	}
	positionals.sort(a.index < b.index)

	out.writeln('')
	mut usage := 'Usage: ${cmd_header}'
	if options.len > 0 || true {
		usage += ' [OPTIONS]'
	}
	for p in positionals {
		label := p.name.to_upper()
		if p.required {
			usage += if p.multiple { ' <${label}>...' } else { ' <${label}>' }
		} else {
			usage += if p.multiple { ' [${label}]...' } else { ' [${label}]' }
		}
	}
	if scope_subs.len > 0 {
		usage += ' [COMMAND]'
	}
	out.writeln(usage)

	if positionals.len > 0 {
		out.writeln('')
		out.writeln('Arguments:')
		for p in positionals {
			mut spec := '<${p.name}>'
			if p.multiple {
				spec += '...'
			}
			out.writeln('  ${spec:-22s} ${p.description}')
		}
	}

	out.writeln('')
	out.writeln('Options:')
	mut has_h := false
	mut has_v := false
	for opt in options {
		if opt.short == 'h' {
			has_h = true
		}
		if opt.short == 'V' {
			has_v = true
		}
		long_name := effective_long_name(opt)
		mut spec := if opt.short != '' {
			'-${opt.short}, --${long_name}'
		} else {
			'    --${long_name}'
		}
		if opt.takes_value {
			spec += ' <${opt.name.to_upper()}>'
		}
		mut note := opt.description
		if opt.default_value != '' {
			note += if note != '' {
				' [default: ${opt.default_value}]'
			} else {
				'[default: ${opt.default_value}]'
			}
		}
		if opt.possible_values.len > 0 {
			note += if note != '' {
				' [possible values: ${opt.possible_values.join(', ')}]'
			} else {
				'[possible values: ${opt.possible_values.join(', ')}]'
			}
		}
		out.writeln('  ${spec:-26s} ${note}')
	}
	help_spec := if has_h { '    --help' } else { '-h, --help' }
	out.writeln('  ${help_spec:-26s} Print help')
	if subcommand_path.len == 0 {
		ver_spec := if has_v { '    --version' } else { '-V, --version' }
		out.writeln('  ${ver_spec:-26s} Print version')
	}

	if scope_subs.len > 0 {
		out.writeln('')
		out.writeln('Commands:')
		mut names := scope_subs.keys()
		names.sort()
		for sub_name in names {
			sub := scope_subs[sub_name]
			out.writeln('  ${sub_name:-22s} ${sub.description}')
		}
	}

	if after_help.trim_space() != '' {
		out.writeln('')
		out.writeln(after_help.trim_space())
	}
	return out.str()
}

// encode_matches_json serializes `m` into canonical JSON matching `@vulpi-apps/api`
// `CliMatches` (`{"args": {...}, "subcommand": null | {"name": "...", "matches": {...}}}`).
pub fn encode_matches_json(m Matches) string {
	mut out := strings.new_builder(128)
	write_matches_json(mut out, m)
	return out.str()
}

fn write_matches_json(mut out strings.Builder, m Matches) {
	out.write_string('{"args":{')
	mut keys := m.args.keys()
	keys.sort()
	for i, k in keys {
		if i > 0 {
			out.write_byte(`,`)
		}
		am := m.args[k]
		out.write_string('"${escape_json_str(k)}":{"value":')
		match am.kind {
			.none_value {
				out.write_string('null')
			}
			.bool_value {
				out.write_string(if am.bool_val { 'true' } else { 'false' })
			}
			.string_value {
				out.write_string('"${escape_json_str(am.str_val)}"')
			}
			.string_list_value {
				out.write_byte(`[`)
				for j, v in am.list_val {
					if j > 0 {
						out.write_byte(`,`)
					}
					out.write_string('"${escape_json_str(v)}"')
				}
				out.write_byte(`]`)
			}
		}
		out.write_string(',"occurrences":${am.occurrences}}')
	}
	out.write_string('},"subcommand":')
	if sub := m.subcommand {
		out.write_string('{"name":"${escape_json_str(sub.name)}","matches":')
		write_matches_json(mut out, sub.matches)
		out.write_byte(`}`)
	} else {
		out.write_string('null')
	}
	out.write_byte(`}`)
}

fn effective_long_name(a ArgDef) string {
	return if a.long.trim_space() != '' { a.long.trim_space() } else { a.name.trim_space() }
}

fn parse_scope(cfg CliConfig, sub_path []string, defs []ArgDef, subcommands map[string]SubcommandDef, args []string, allow_builtin_exits bool) !ParseOutcome {
	mut by_long := map[string]ArgDef{}
	mut by_short := map[string]ArgDef{}
	mut positionals := []ArgDef{}
	for d in defs {
		if d.index > 0 {
			positionals << d
		} else {
			by_long[effective_long_name(d)] = d
			if d.short != '' {
				by_short[d.short] = d
			}
		}
	}
	positionals.sort(a.index < b.index)

	mut occurrences := map[string]int{}
	mut values := map[string][]string{}
	mut pos_values := []string{}
	mut end_of_options := false
	mut sub_match := ?&SubcommandMatch(none)

	mut i := 0
	for i < args.len {
		tok := args[i]
		i++

		if !end_of_options && tok == '--' {
			end_of_options = true
			continue
		}

		if !end_of_options && allow_builtin_exits {
			if tok == '--help' || (tok == '-h' && 'h' !in by_short) {
				return ParseOutcome{
					action: .print_help
					output: format_help(cfg, sub_path)
				}
			}
			if sub_path.len == 0 && (tok == '--version' || (tok == '-V' && 'V' !in by_short)) {
				return ParseOutcome{
					action: .print_version
					output: format_version(cfg)
				}
			}
		}

		if !end_of_options && tok.starts_with('--') && tok.len > 2 {
			body := tok[2..]
			mut flag_name := body
			mut inline_val := ''
			mut has_inline := false
			eq := body.index_u8(`=`)
			if eq >= 0 {
				flag_name = body[..eq]
				inline_val = body[eq + 1..]
				has_inline = true
			}
			def := by_long[flag_name] or { return error('cli: unknown option "--${flag_name}"') }
			if def.takes_value || def.multiple {
				mut val := inline_val
				if !has_inline {
					if i >= args.len {
						return error('cli: option "--${flag_name}" requires a value')
					}
					val = args[i]
					i++
				}
				validate_possible_value(def, val)!
				occurrences[def.name] = occurrences[def.name] + 1
				if def.multiple {
					values[def.name] << val
				} else {
					values[def.name] = [val]
				}
			} else {
				if has_inline {
					return error('cli: flag "--${flag_name}" does not take a value')
				}
				occurrences[def.name] = occurrences[def.name] + 1
				if occurrences[def.name] > 1 && !def.multiple_occurrences {
					return error('cli: flag "--${flag_name}" was provided more than once')
				}
			}
			continue
		}

		if !end_of_options && tok.starts_with('-') && tok.len >= 2 {
			body := tok[1..]
			// Support `-o=value` syntax directly.
			if body.len >= 2 && body[1] == `=` {
				ch := body[0..1]
				val := body[2..]
				def := by_short[ch] or { return error('cli: unknown flag "-${ch}"') }
				if !def.takes_value && !def.multiple {
					return error('cli: flag "-${ch}" does not take a value')
				}
				validate_possible_value(def, val)!
				occurrences[def.name] = occurrences[def.name] + 1
				if def.multiple {
					values[def.name] << val
				} else {
					values[def.name] = [val]
				}
				continue
			}

			// Support single or combined short flags (e.g. `-m`, `-vvv`, `-mc foo`).
			mut idx := 0
			for idx < body.len {
				ch := body[idx..idx + 1]
				idx++
				if allow_builtin_exits && ch == 'h' && 'h' !in by_short {
					return ParseOutcome{
						action: .print_help
						output: format_help(cfg, sub_path)
					}
				}
				if allow_builtin_exits && sub_path.len == 0 && ch == 'V' && 'V' !in by_short {
					return ParseOutcome{
						action: .print_version
						output: format_version(cfg)
					}
				}
				def := by_short[ch] or { return error('cli: unknown flag "-${ch}"') }
				if def.takes_value || def.multiple {
					mut val := ''
					if idx < body.len {
						val = body[idx..]
						idx = body.len
					} else {
						if i >= args.len {
							return error('cli: option "-${ch}" requires a value')
						}
						val = args[i]
						i++
					}
					validate_possible_value(def, val)!
					occurrences[def.name] = occurrences[def.name] + 1
					if def.multiple {
						values[def.name] << val
					} else {
						values[def.name] = [val]
					}
				} else {
					occurrences[def.name] = occurrences[def.name] + 1
					if occurrences[def.name] > 1 && !def.multiple_occurrences {
						return error('cli: flag "-${ch}" was provided more than once')
					}
				}
			}
			continue
		}

		// Subcommand dispatch when token matches a declared subcommand (and no
		// required positional precedes it, or positionals are already filled).
		if !end_of_options && tok in subcommands {
			sub_def := subcommands[tok]
			mut next_path := sub_path.clone()
			next_path << tok
			rest := if i < args.len { args[i..] } else { []string{} }
			sub_outcome := parse_scope(cfg, next_path, sub_def.args, sub_def.subcommands,
				rest, allow_builtin_exits)!
			if sub_outcome.action != .matched {
				return sub_outcome
			}
			sub_match = &SubcommandMatch{
				name:    tok
				matches: sub_outcome.matches
			}
			break
		}

		pos_values << tok
	}

	// Bind positional arguments in declared `index` order.
	mut pos_cursor := 0
	for pi, pdef in positionals {
		if pos_cursor >= pos_values.len {
			break
		}
		if pdef.multiple {
			// Consume remaining positionals (leaving space for any later single positionals).
			remaining_after := positionals.len - pi - 1
			stop_at := if pos_values.len > remaining_after {
				pos_values.len - remaining_after
			} else {
				pos_cursor
			}
			for pos_cursor < stop_at {
				val := pos_values[pos_cursor]
				validate_possible_value(pdef, val)!
				values[pdef.name] << val
				occurrences[pdef.name] = occurrences[pdef.name] + 1
				pos_cursor++
			}
		} else {
			val := pos_values[pos_cursor]
			validate_possible_value(pdef, val)!
			values[pdef.name] = [val]
			occurrences[pdef.name] = 1
			pos_cursor++
		}
	}
	if pos_cursor < pos_values.len {
		return error('cli: unexpected positional argument "${pos_values[pos_cursor]}"')
	}

	// Build final `Matches.args` map and enforce `required` / `default_value`.
	mut result_args := map[string]ArgMatch{}
	for d in defs {
		occ := occurrences[d.name] or { 0 }
		vals := values[d.name] or { []string{} }
		is_value_arg := d.takes_value || d.index > 0 || d.multiple
		if is_value_arg {
			if vals.len > 0 {
				if d.multiple {
					result_args[d.name] = ArgMatch{
						kind:        .string_list_value
						list_val:    vals.clone()
						occurrences: occ
					}
				} else {
					result_args[d.name] = ArgMatch{
						kind:        .string_value
						str_val:     vals[vals.len - 1]
						occurrences: occ
					}
				}
			} else if d.default_value != '' {
				validate_possible_value(d, d.default_value)!
				if d.multiple {
					result_args[d.name] = ArgMatch{
						kind:        .string_list_value
						list_val:    [d.default_value]
						occurrences: 0
					}
				} else {
					result_args[d.name] = ArgMatch{
						kind:        .string_value
						str_val:     d.default_value
						occurrences: 0
					}
				}
			} else if d.required {
				return error('cli: missing required argument "${d.name}"')
			} else {
				result_args[d.name] = ArgMatch{
					kind:        .none_value
					occurrences: 0
				}
			}
		} else {
			if occ > 0 {
				result_args[d.name] = ArgMatch{
					kind:        .bool_value
					bool_val:    true
					occurrences: occ
				}
			} else if d.required {
				return error('cli: missing required flag "--${effective_long_name(d)}"')
			} else {
				result_args[d.name] = ArgMatch{
					kind:        .bool_value
					bool_val:    false
					occurrences: 0
				}
			}
		}
	}

	return ParseOutcome{
		action:  .matched
		matches: Matches{
			args:       result_args
			subcommand: sub_match
		}
	}
}

fn validate_possible_value(def ArgDef, val string) ! {
	if def.possible_values.len > 0 && val !in def.possible_values {
		return error('cli: invalid value "${val}" for "${def.name}" (expected one of: ${def.possible_values.join(', ')})')
	}
}

fn parse_arg_defs_json(m map[string]json2.Any) ![]ArgDef {
	mut out := []ArgDef{}
	args_any := m['args'] or { return out }
	arr := args_any.as_array()
	for item in arr {
		am := item.as_map()
		mut pvals := []string{}
		if pv_any := am['possibleValues'] {
			for p in pv_any.as_array() {
				pvals << p.str()
			}
		} else if pv_any := am['possible_values'] {
			for p in pv_any.as_array() {
				pvals << p.str()
			}
		}
		out << ArgDef{
			name:                 json_str(am, 'name')
			short:                json_str(am, 'short')
			long:                 json_str(am, 'long')
			description:          json_str(am, 'description')
			takes_value:          first_bool(am, 'takesValue', 'takes_value')
			multiple:             json_bool(am, 'multiple')
			multiple_occurrences: first_bool(am, 'multipleOccurrences', 'multiple_occurrences')
			required:             json_bool(am, 'required')
			index:                json_int(am, 'index')
			default_value:        first_str(am, 'defaultValue', 'default_value')
			possible_values:      pvals
		}
	}
	return out
}

fn parse_subcommands_json(m map[string]json2.Any) !map[string]SubcommandDef {
	mut out := map[string]SubcommandDef{}
	subs_any := m['subcommands'] or { return out }
	smap := subs_any.as_map()
	for sub_name, sub_val in smap {
		sm := sub_val.as_map()
		out[sub_name] = SubcommandDef{
			description:      json_str(sm, 'description')
			long_description: first_str(sm, 'longDescription', 'long_description')
			before_help:      first_str(sm, 'beforeHelp', 'before_help')
			after_help:       first_str(sm, 'afterHelp', 'after_help')
			args:             parse_arg_defs_json(sm)!
			subcommands:      parse_subcommands_json(sm)!
		}
	}
	return out
}

fn json_str(m map[string]json2.Any, key string) string {
	val := m[key] or { return '' }
	if val is string {
		return val
	}
	return ''
}

fn first_str(m map[string]json2.Any, k1 string, k2 string) string {
	s1 := json_str(m, k1)
	return if s1 != '' { s1 } else { json_str(m, k2) }
}

fn json_bool(m map[string]json2.Any, key string) bool {
	val := m[key] or { return false }
	if val is bool {
		return val
	}
	return false
}

fn first_bool(m map[string]json2.Any, k1 string, k2 string) bool {
	if k1 in m {
		return json_bool(m, k1)
	}
	return json_bool(m, k2)
}

fn json_int(m map[string]json2.Any, key string) int {
	val := m[key] or { return 0 }
	return match val {
		int { val }
		i64 { int(val) }
		u64 { int(val) }
		f64 { int(val) }
		else { 0 }
	}
}

fn escape_json_str(s string) string {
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
