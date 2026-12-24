// Capability-gated IPC adapters for Wave 3 Track 3:
//   - Process lifecycle (`#286`): `process.exit`, `process.relaunch`
//   - Declarative CLI arguments (`#277`): `cli.matches`
module adapters

import json2
import vulpi.ipc
import vulpi.plugins.cli as cli_plugin
import vulpi.plugins.process as process_plugin

// command_process_exit is the IPC command and capability name for terminating the app.
pub const command_process_exit = 'process.exit'

// command_process_relaunch is the IPC command and capability name for relaunching the app.
pub const command_process_relaunch = 'process.relaunch'

// command_cli_matches is the IPC command and capability name for reading parsed CLI matches.
pub const command_cli_matches = 'cli.matches'

// ProcessExitResult is the JSON response returned by `process.exit`.
pub struct ProcessExitResult {
pub:
	// ok is true when the exit sequence was initiated.
	ok bool
	// code is the exit status code passed to the process manager.
	code int
}

// ProcessRelaunchResult is the JSON response returned by `process.relaunch`.
pub struct ProcessRelaunchResult {
pub:
	// ok is true when relaunch succeeded.
	ok bool
	// executable is the resolved executable or launcher path.
	executable string
	// args lists arguments passed to the relaunched process.
	args []string
	// argv is the complete relaunch command vector.
	argv []string
}

// set_process_manager attaches a custom `process_plugin.ProcessManager` to `a`
// and binds adapter sidecar/single-instance teardown callbacks when absent.
pub fn (a Adapters) set_process_manager(mgr &process_plugin.ProcessManager) {
	mut st := a.state
	st.mu.lock()
	st.process_mgr = unsafe { mgr }
	st.process_mgr_wired = false
	st.mu.unlock()
	a.ensure_process_manager_wired()
}

// process_manager returns the active `process_plugin.ProcessManager`,
// initializing it lazily and wiring adapter resource cleanup and single-instance
// release callbacks.
pub fn (a Adapters) process_manager() &process_plugin.ProcessManager {
	a.ensure_process_manager_wired()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.process_mgr
}

fn (a Adapters) ensure_process_manager_wired() {
	mut st := a.state
	st.mu.lock()
	if isnil(st.process_mgr) {
		st.process_mgr = process_plugin.new_manager()
	}
	mut mgr := st.process_mgr
	already_wired := st.process_mgr_wired
	st.process_mgr_wired = true
	st.mu.unlock()

	if !already_wired {
		mgr.set_sidecar_stopper(fn [a] () {
			a.close_sidecar_resources()
		})
		mgr.set_single_instance_releaser(fn [a] () {
			a.close_single_instance_resources()
		})
	}
}

// set_cli_manager attaches a custom `cli_plugin.CliManager` to `a`.
pub fn (a Adapters) set_cli_manager(mgr &cli_plugin.CliManager) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.cli_mgr = unsafe { mgr }
}

// cli_manager returns the active `cli_plugin.CliManager`, initializing an empty
// one lazily if none has been attached yet.
pub fn (a Adapters) cli_manager() &cli_plugin.CliManager {
	mut st := a.state
	st.mu.lock()
	if isnil(st.cli_mgr) {
		st.cli_mgr = cli_plugin.new_manager(cli_plugin.CliConfig{})
	}
	mgr := st.cli_mgr
	st.mu.unlock()
	return mgr
}

// register_wave3_track3_adapters registers `process.exit`, `process.relaunch`,
// and `cli.matches` on `router` (all deny-by-default).
pub fn register_wave3_track3_adapters(mut router ipc.Router, a Adapters) {
	router.register(command_process_exit, fn [a] (msg ipc.Message) !string {
		return a.handle_process_exit(msg)!
	})
	router.register(command_process_relaunch, fn [a] (msg ipc.Message) !string {
		return a.handle_process_relaunch(msg)!
	})
	router.register(command_cli_matches, fn [a] (msg ipc.Message) !string {
		return a.handle_cli_matches(msg)!
	})
}

fn (a Adapters) handle_process_exit(msg ipc.Message) !string {
	a.require_capability_msg(command_process_exit, msg)!
	mut code := 0
	raw := msg.payload.trim_space()
	if raw != '' && raw != '{}' {
		if raw.starts_with('{') {
			root := json2.decode[json2.Any](raw) or {
				return error('process.exit: invalid JSON payload: ${err.msg()}')
			}
			m := root.as_map()
			if c_any := m['code'] {
				code = match c_any {
					int { c_any }
					i64 { int(c_any) }
					u64 { int(c_any) }
					f64 { int(c_any) }
					else { return error('process.exit: "code" must be an integer') }
				}
			}
		} else {
			code = raw.int()
		}
	}
	mut mgr := a.process_manager()
	mgr.exit(code)!
	return json2.encode(ProcessExitResult{
		ok:   true
		code: code
	})
}

fn (a Adapters) handle_process_relaunch(msg ipc.Message) !string {
	a.require_capability_msg(command_process_relaunch, msg)!
	mut extra_args := []string{}
	raw := msg.payload.trim_space()
	if raw != '' && raw != '{}' {
		root := json2.decode[json2.Any](raw) or {
			return error('process.relaunch: invalid JSON payload: ${err.msg()}')
		}
		m := root.as_map()
		if args_any := m['args'] {
			for item in args_any.as_array() {
				if item is string {
					extra_args << item
				} else {
					return error('process.relaunch: "args" entries must be strings')
				}
			}
		}
	}
	mut mgr := a.process_manager()
	cmd := mgr.relaunch(args: extra_args)!
	return json2.encode(ProcessRelaunchResult{
		ok:         true
		executable: cmd.executable
		args:       cmd.args
		argv:       cmd.argv
	})
}

fn (a Adapters) handle_cli_matches(msg ipc.Message) !string {
	a.require_capability_msg(command_cli_matches, msg)!
	mut mgr := a.cli_manager()
	raw := msg.payload.trim_space()
	if raw != '' && raw != '{}' {
		root := json2.decode[json2.Any](raw) or {
			return error('cli.matches: invalid JSON payload: ${err.msg()}')
		}
		m := root.as_map()
		if args_any := m['args'] {
			mut argv := []string{}
			for item in args_any.as_array() {
				if item is string {
					argv << item
				} else {
					return error('cli.matches: "args" entries must be strings')
				}
			}
			parsed := mgr.parse_second_launch(argv)!
			return cli_plugin.encode_matches_json(parsed)
		}
	}
	return cli_plugin.encode_matches_json(mgr.matches())
}

// wave3_track3_command_specs returns `ipc.CommandSpec` descriptors for
// `process.exit`, `process.relaunch`, and `cli.matches`.
pub fn wave3_track3_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:          command_process_exit
			description:      'Run cleanup hooks once, stop sidecars, and exit the application with an exit code.'
			capability:       command_process_exit
			payload_format:   'json'
			input_type_name:  'ProcessExitInput'
			input_fields:     [
				ipc.FieldSpec{
					name:     'code'
					kind:     .int_type
					required: false
				},
			]
			output_type_name: 'ProcessExitResult'
			output_fields:    [
				ipc.FieldSpec{
					name: 'ok'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'code'
					kind: .int_type
				},
			]
		},
		ipc.CommandSpec{
			command:          command_process_relaunch
			description:      'Run cleanup hooks once, release single-instance lock, relaunch the application, and exit.'
			capability:       command_process_relaunch
			payload_format:   'json'
			input_type_name:  'ProcessRelaunchInput'
			input_fields:     [
				ipc.FieldSpec{
					name:     'args'
					kind:     .array_type
					required: false
				},
			]
			output_type_name: 'ProcessRelaunchResult'
			output_fields:    [
				ipc.FieldSpec{
					name: 'ok'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'executable'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'args'
					kind: .array_type
				},
				ipc.FieldSpec{
					name: 'argv'
					kind: .array_type
				},
			]
		},
		ipc.CommandSpec{
			command:          command_cli_matches
			description:      'Return parsed declarative CLI argument matches for the current or second launch.'
			capability:       command_cli_matches
			payload_format:   'json'
			input_type_name:  'CliMatchesInput'
			input_fields:     [
				ipc.FieldSpec{
					name:     'args'
					kind:     .array_type
					required: false
				},
			]
			output_type_name: 'CliMatches'
			output_fields:    [
				ipc.FieldSpec{
					name: 'args'
					kind: .object_type
				},
				ipc.FieldSpec{
					name:     'subcommand'
					kind:     .object_type
					required: false
				},
			]
		},
	]
}
