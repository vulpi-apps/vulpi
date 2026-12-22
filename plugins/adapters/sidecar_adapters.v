// Capability-gated IPC adapters (`sidecar.run`, `sidecar.write_stdin`,
// `sidecar.cancel`, `sidecar.list`) and `ipc.CommandSpec` definitions for
// `vulpi.plugins.sidecar`.
module adapters

import encoding.base64
import json2
import sync
import vulpi.ipc
import vulpi.plugins.sidecar

// command_sidecar_run is the capability and IPC command name for launching a sidecar.
pub const command_sidecar_run = 'sidecar.run'

// command_sidecar_write_stdin is the capability and IPC command name for writing to sidecar stdin.
pub const command_sidecar_write_stdin = 'sidecar.write_stdin'

// command_sidecar_cancel is the capability and IPC command name for cancelling a sidecar run.
pub const command_sidecar_cancel = 'sidecar.cancel'

// command_sidecar_list is the capability and IPC command name for listing sidecar profiles and runs.
pub const command_sidecar_list = 'sidecar.list'

@[heap]
struct SidecarAdapterStore {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	managers map[uint]&sidecar.SidecarManager
}

const g_sidecar_stores = &SidecarAdapterStore{}

struct SidecarRunInput {
	name             string
	args             []string
	run_id           string
	channel_id       string
	working_dir      string
	timeout_ms       int
	max_output_bytes u64
	stream           bool
	wait             bool
}

struct SidecarWriteStdinInput {
	run_id   string
	data     string
	data_b64 string
	close    bool
}

struct SidecarCancelInput {
	run_id string
}

struct SidecarStreamStartOutput {
	run_id     string
	channel_id string
	command    string
	streaming  bool
}

struct SidecarSyncRunOutput {
	run_id          string
	command         string
	exit_code       int
	signal          int
	end_reason      string
	stdout_b64      string
	stderr_b64      string
	stdout_text     string
	stderr_text     string
	cancelled       bool
	timed_out       bool
	output_exceeded bool
}

fn sidecar_end_reason_name(reason sidecar.SidecarEndReason) string {
	return match reason {
		.exited { 'exited' }
		.timed_out { 'timed_out' }
		.output_exceeded { 'output_exceeded' }
		.cancelled { 'cancelled' }
		.spawn_failed { 'spawn_failed' }
	}
}

struct SidecarWriteStdinOutput {
	written int
	closed  bool
}

struct SidecarListOutput {
	commands    []sidecar.SidecarProfileSummary
	active_runs []sidecar.SidecarRunInfo
}

@[heap]
struct SyncCaptureBuf {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	stdout_buf []u8
	stderr_buf []u8
}

// sidecar_manager returns (and lazily initializes) the `sidecar.SidecarManager`
// bound to this `Adapters` instance.
pub fn (a Adapters) sidecar_manager() &sidecar.SidecarManager {
	key := uint(voidptr(a.state))
	mut store := unsafe { g_sidecar_stores }
	store.mu.lock()
	defer { store.mu.unlock() }
	if mgr := store.managers[key] {
		return mgr
	}
	mgr := sidecar.new_sidecar_manager(sidecar.Registry{})
	store.managers[key] = mgr
	return mgr
}

// set_sidecar_registry installs `reg` on the `SidecarManager` bound to `a`.
pub fn (a Adapters) set_sidecar_registry(reg sidecar.Registry) {
	mut mgr := a.sidecar_manager()
	mgr.set_registry(reg)
}

// register_sidecar_profile registers a `SidecarProfile` on `a`'s `SidecarManager`.
pub fn (a Adapters) register_sidecar_profile(profile sidecar.SidecarProfile) ! {
	mut mgr := a.sidecar_manager()
	mgr.register_profile(profile)!
}

// close_sidecar_resources cancels and reaps all active sidecar process trees
// associated with `a`, releasing OS handles during runtime shutdown.
pub fn (a Adapters) close_sidecar_resources() {
	key := uint(voidptr(a.state))
	mut store := unsafe { g_sidecar_stores }
	store.mu.lock()
	mut mgr := store.managers[key] or {
		store.mu.unlock()
		return
	}
	store.managers.delete(key)
	store.mu.unlock()
	mgr.shutdown()
}

// register_sidecar_commands registers `sidecar.run`, `sidecar.write_stdin`,
// `sidecar.cancel`, and `sidecar.list` on `router` (all deny-by-default).
pub fn register_sidecar_commands(mut router ipc.Router, a Adapters) {
	router.register(command_sidecar_run, fn [a] (msg ipc.Message) !string {
		return a.handle_sidecar_run(msg)!
	})
	router.register(command_sidecar_write_stdin, fn [a] (msg ipc.Message) !string {
		return a.handle_sidecar_write_stdin(msg)!
	})
	router.register(command_sidecar_cancel, fn [a] (msg ipc.Message) !string {
		return a.handle_sidecar_cancel(msg)!
	})
	router.register(command_sidecar_list, fn [a] (msg ipc.Message) !string {
		return a.handle_sidecar_list(msg)!
	})
}

// register_sidecar_commands_with_specs registers all `sidecar.*` handlers and
// their canonical `ipc.CommandSpec` entries on `router`.
pub fn register_sidecar_commands_with_specs(mut router ipc.Router, a Adapters) ! {
	register_sidecar_commands(mut router, a)
	for spec in sidecar_command_specs() {
		router.register_spec(spec)!
	}
}

// handle_sidecar_run handles `sidecar.run` in streaming (`channel_id` / `stream: true`)
// or synchronous wait mode, validating args, integrity, env, and OS confinement.
pub fn (a Adapters) handle_sidecar_run(msg ipc.Message) !string {
	a.require_capability(command_sidecar_run)!
	inp := json2.decode[SidecarRunInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid sidecar.run JSON: ${err.msg()}')
	}
	if inp.name.trim_space() == '' {
		return error('vulpi.plugins.adapters: sidecar.run requires non-empty command name')
	}

	mut st := a.state
	st.mu.lock()
	emitter := st.channel_emit
	gr := st.grants
	st.mu.unlock()

	mut mgr := a.sidecar_manager()
	streaming := (inp.stream || inp.channel_id.trim_space() != '') && !inp.wait
	if streaming {
		ch_id := if inp.channel_id.trim_space() != '' {
			inp.channel_id.trim_space()
		} else if inp.run_id.trim_space() != '' {
			inp.run_id.trim_space()
		} else {
			'sidecar-${msg.id}'
		}
		run_id := mgr.spawn_streaming(inp.name, sidecar.SidecarRunOptions{
			run_id:           inp.run_id
			channel_id:       ch_id
			args:             inp.args
			working_dir:      inp.working_dir
			timeout_ms:       inp.timeout_ms
			max_output_bytes: inp.max_output_bytes
			grants:           gr
			window_id:        a.window
		}, fn [emitter] (ev sidecar.SidecarStreamEvent) {
			match ev.kind {
				.stdout {
					ev_map := {
						'kind':     json2.Any('stdout')
						'run_id':   json2.Any(ev.run_id)
						'command':  json2.Any(ev.command)
						'data_b64': json2.Any(base64.encode(ev.chunk))
						'text':     json2.Any(ev.text)
						'bytes':    json2.Any(ev.chunk.len)
					}
					emitter(ev.channel_id, .data, json2.encode(ev_map))
				}
				.stderr {
					ev_map := {
						'kind':     json2.Any('stderr')
						'run_id':   json2.Any(ev.run_id)
						'command':  json2.Any(ev.command)
						'data_b64': json2.Any(base64.encode(ev.chunk))
						'text':     json2.Any(ev.text)
						'bytes':    json2.Any(ev.chunk.len)
					}
					emitter(ev.channel_id, .data, json2.encode(ev_map))
				}
				.exit {
					ev_map := {
						'kind':       json2.Any('exit')
						'run_id':     json2.Any(ev.run_id)
						'command':    json2.Any(ev.command)
						'exit_code':  json2.Any(ev.exit_code)
						'signal':     json2.Any(ev.signal)
						'end_reason': json2.Any(sidecar_end_reason_name(ev.end_reason))
					}
					emitter(ev.channel_id, .data, json2.encode(ev_map))
					emitter(ev.channel_id, .end, '')
				}
				.error {
					ev_map := {
						'kind':       json2.Any('error')
						'run_id':     json2.Any(ev.run_id)
						'command':    json2.Any(ev.command)
						'message':    json2.Any(ev.message)
						'code':       json2.Any(ev.code)
						'end_reason': json2.Any(sidecar_end_reason_name(ev.end_reason))
					}
					emitter(ev.channel_id, .data, json2.encode(ev_map))
					emitter(ev.channel_id, .error, json2.encode(ev_map))
				}
			}
		})!
		return json2.encode(SidecarStreamStartOutput{
			run_id:     run_id
			channel_id: ch_id
			command:    inp.name
			streaming:  true
		})
	}

	cap_buf := &SyncCaptureBuf{}
	run_id := mgr.spawn_streaming(inp.name, sidecar.SidecarRunOptions{
		run_id:           inp.run_id
		channel_id:       inp.channel_id
		args:             inp.args
		working_dir:      inp.working_dir
		timeout_ms:       inp.timeout_ms
		max_output_bytes: inp.max_output_bytes
		grants:           gr
		window_id:        a.window
	}, fn [cap_buf] (ev sidecar.SidecarStreamEvent) {
		mut c := unsafe { cap_buf }
		c.mu.lock()
		defer { c.mu.unlock() }
		match ev.kind {
			.stdout { c.stdout_buf << ev.chunk }
			.stderr { c.stderr_buf << ev.chunk }
			else {}
		}
	})!
	res := mgr.wait_run(run_id)!
	cap_buf.mu.lock()
	out_bytes := cap_buf.stdout_buf.clone()
	err_bytes := cap_buf.stderr_buf.clone()
	cap_buf.mu.unlock()

	return json2.encode(SidecarSyncRunOutput{
		run_id:          res.run_id
		command:         res.command
		exit_code:       res.exit_code
		signal:          res.signal
		end_reason:      sidecar_end_reason_name(res.end_reason)
		stdout_b64:      base64.encode(out_bytes)
		stderr_b64:      base64.encode(err_bytes)
		stdout_text:     out_bytes.bytestr()
		stderr_text:     err_bytes.bytestr()
		cancelled:       res.cancelled
		timed_out:       res.timed_out
		output_exceeded: res.output_exceeded
	})
}

// handle_sidecar_write_stdin handles `sidecar.write_stdin`.
pub fn (a Adapters) handle_sidecar_write_stdin(msg ipc.Message) !string {
	a.require_capability(command_sidecar_write_stdin)!
	inp := json2.decode[SidecarWriteStdinInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid sidecar.write_stdin JSON: ${err.msg()}')
	}
	if inp.run_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: sidecar.write_stdin requires run_id')
	}
	mut raw := []u8{}
	if inp.data_b64 != '' {
		raw = base64.decode_strict(inp.data_b64) or {
			return error('vulpi.plugins.adapters: invalid base64 in sidecar.write_stdin: ${err.msg()}')
		}
	} else if inp.data != '' {
		raw = inp.data.bytes()
	}
	mut mgr := a.sidecar_manager()
	mut written := 0
	if raw.len > 0 {
		written = mgr.write_stdin(inp.run_id, raw)!
	}
	if inp.close {
		mgr.close_stdin(inp.run_id)!
	}
	return json2.encode(SidecarWriteStdinOutput{
		written: written
		closed:  inp.close
	})
}

// handle_sidecar_cancel handles `sidecar.cancel`.
pub fn (a Adapters) handle_sidecar_cancel(msg ipc.Message) !string {
	a.require_capability(command_sidecar_cancel)!
	trimmed := msg.payload.trim_space()
	run_id := if trimmed.starts_with('{') {
		inp := json2.decode[SidecarCancelInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid sidecar.cancel JSON: ${err.msg()}')
		}
		inp.run_id
	} else {
		trimmed
	}
	mut mgr := a.sidecar_manager()
	return if mgr.cancel_run(run_id) { 'true' } else { 'false' }
}

// handle_sidecar_list handles `sidecar.list`.
pub fn (a Adapters) handle_sidecar_list(_msg ipc.Message) !string {
	a.require_capability(command_sidecar_list)!
	mut mgr := a.sidecar_manager()
	reg := mgr.registry()
	return json2.encode(SidecarListOutput{
		commands:    reg.list_profiles()
		active_runs: mgr.active_runs()
	})
}

// sidecar_command_specs returns canonical `ipc.CommandSpec` descriptors for
// `sidecar.run`, `sidecar.write_stdin`, `sidecar.cancel`, and `sidecar.list`.
pub fn sidecar_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:          command_sidecar_run
			description:      'Launch a registered, integrity-verified, OS-confined sidecar with validated arguments.'
			capability:       command_sidecar_run
			payload_format:   'json'
			input_type_name:  'SidecarRunInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'args', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'run_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'working_dir', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_output_bytes', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'stream', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'wait', kind: .bool_type, required: false },
			]
			output_type_name: 'SidecarRunResult'
		},
		ipc.CommandSpec{
			command:          command_sidecar_write_stdin
			description:      'Write UTF-8 or Base64 bytes to an active sidecar stdin pipe and optionally close EOF.'
			capability:       command_sidecar_write_stdin
			payload_format:   'json'
			input_type_name:  'SidecarWriteStdinInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'run_id', kind: .string_type },
				ipc.FieldSpec{ name: 'data', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'close', kind: .bool_type, required: false },
			]
			output_type_name: 'SidecarWriteStdinOutput'
			output_fields:    [
				ipc.FieldSpec{ name: 'written', kind: .int_type },
				ipc.FieldSpec{ name: 'closed', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:         command_sidecar_cancel
			description:     'Cancel an active sidecar process tree or record a pre-spawn tombstone.'
			capability:      command_sidecar_cancel
			payload_format:  'json'
			input_type_name: 'SidecarCancelInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'run_id', kind: .string_type },
			]
			output_kind:     .bool_type
		},
		ipc.CommandSpec{
			command:          command_sidecar_list
			description:      'List registered sidecar profiles and currently active run IDs.'
			capability:       command_sidecar_list
			payload_format:   'empty'
			output_type_name: 'SidecarListOutput'
			output_fields:    [
				ipc.FieldSpec{ name: 'commands', kind: .array_type },
				ipc.FieldSpec{ name: 'active_runs', kind: .array_type },
			]
		},
	]
}
