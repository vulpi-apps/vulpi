module cli

fn sample_vulpi_config_json() string {
	return '{
  "name": "notes",
  "version": "1.2.3",
  "description": "Fast notes app",
  "cli": {
    "description": "Fast desktop notes app",
    "args": [
      {"name": "minimized", "short": "m", "description": "Start minimized"},
      {"name": "verbose", "short": "v", "multipleOccurrences": true, "description": "Increase verbosity"},
      {"name": "config", "short": "c", "takesValue": true, "defaultValue": "notes.json", "description": "Config file path"},
      {"name": "tag", "short": "t", "takesValue": true, "multiple": true, "description": "Filter tag"},
      {"name": "format", "takesValue": true, "possibleValues": ["md", "txt", "json"], "description": "Output format"},
      {"name": "file", "index": 1, "description": "File to open"}
    ],
    "subcommands": {
      "open": {
        "description": "Open one or more notes",
        "args": [
          {"name": "readonly", "short": "r", "description": "Open read-only"},
          {"name": "files", "index": 1, "multiple": true, "required": true, "description": "Paths to open"}
        ]
      }
    }
  }
}'
}

fn test_load_config_and_parse_flags_values_multiple_and_positionals() {
	cfg := load_config_from_json(sample_vulpi_config_json())!
	assert cfg.name == 'notes'
	assert cfg.version == '1.2.3'

	outcome := parse_args(cfg, ['-m', '-vvv', '--config=custom.json', '-t', 'work', '--tag=urgent',
		'--format', 'md', 'todo.md'])!
	assert outcome.action == .matched
	m := outcome.matches
	assert m.args['minimized'].as_bool()
	assert m.args['minimized'].occurrences == 1
	assert m.args['verbose'].as_bool()
	assert m.args['verbose'].occurrences == 3
	assert m.args['config'].as_string() == 'custom.json'
	assert m.args['tag'].as_strings() == ['work', 'urgent']
	assert m.args['tag'].occurrences == 2
	assert m.args['format'].as_string() == 'md'
	assert m.args['file'].as_string() == 'todo.md'
	assert m.subcommand == none

	encoded := encode_matches_json(m)
	assert encoded.contains('"minimized":{"value":true,"occurrences":1}')
	assert encoded.contains('"verbose":{"value":true,"occurrences":3}')
	assert encoded.contains('"tag":{"value":["work","urgent"],"occurrences":2}')
	assert encoded.contains('"file":{"value":"todo.md","occurrences":1}')
	assert encoded.contains('"subcommand":null')
}

fn test_parse_subcommands_and_multi_positionals() {
	cfg := load_config_from_json(sample_vulpi_config_json())!
	outcome := parse_args(cfg, ['--minimized', 'open', '-r', 'a.md', 'b.md'])!
	assert outcome.action == .matched
	assert outcome.matches.args['minimized'].as_bool()
	assert outcome.matches.args['config'].as_string() == 'notes.json'
	assert outcome.matches.args['config'].occurrences == 0

	sub := outcome.matches.subcommand or { panic('expected subcommand match') }
	assert sub.name == 'open'
	assert sub.matches.args['readonly'].as_bool()
	assert sub.matches.args['files'].as_strings() == ['a.md', 'b.md']

	encoded := encode_matches_json(outcome.matches)
	assert encoded.contains('"subcommand":{"name":"open","matches":{')
	assert encoded.contains('"files":{"value":["a.md","b.md"],"occurrences":2}')
}

fn test_help_and_version_output_without_opening_window() {
	cfg := load_config_from_json(sample_vulpi_config_json())!

	help_out := parse_args(cfg, ['--help'])!
	assert help_out.action == .print_help
	assert help_out.output.contains('notes 1.2.3')
	assert help_out.output.contains('--minimized')
	assert help_out.output.contains('--config <CONFIG>')
	assert help_out.output.contains('open')

	sub_help := parse_args(cfg, ['open', '-h'])!
	assert sub_help.action == .print_help
	assert sub_help.output.contains('notes open')
	assert sub_help.output.contains('--readonly')

	ver_out := parse_args(cfg, ['--version'])!
	assert ver_out.action == .print_version
	assert ver_out.output == 'notes 1.2.3\n'

	short_ver := parse_args(cfg, ['-V'])!
	assert short_ver.action == .print_version
	assert short_ver.output == 'notes 1.2.3\n'
}

fn test_second_instance_args_parsed_identically() {
	cfg := load_config_from_json(sample_vulpi_config_json())!
	mut mgr := new_manager(cfg)
	_ = mgr.parse_and_store(['--minimized'])!
	assert mgr.matches().args['minimized'].as_bool()

	second := mgr.parse_second_launch(['open', '--readonly', 'second.md'])!
	sub := second.subcommand or { panic('expected subcommand from second launch') }
	assert sub.name == 'open'
	assert sub.matches.args['readonly'].as_bool()
	assert sub.matches.args['files'].as_strings() == ['second.md']
}

fn test_validation_errors_for_required_possible_values_and_double_dash() {
	cfg := load_config_from_json(sample_vulpi_config_json())!

	// Double-dash allows positional starting with `-`.
	dd := parse_args(cfg, ['--', '-literal-file.md'])!
	assert dd.action == .matched
	assert dd.matches.args['file'].as_string() == '-literal-file.md'

	// Invalid possible value fails cleanly.
	mut bad_val := false
	_ = parse_args(cfg, ['--format', 'xml']) or {
		bad_val = err.msg().contains('invalid value')
		ParseOutcome{}
	}
	assert bad_val

	// Missing required positional in subcommand fails cleanly.
	mut missing_req := false
	_ = parse_args(cfg, ['open', '-r']) or {
		missing_req = err.msg().contains('missing required argument')
		ParseOutcome{}
	}
	assert missing_req
}
