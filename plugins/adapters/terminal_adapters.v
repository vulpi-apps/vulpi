// Capability-gated IPC adapters (`terminal.spawn`, `terminal.write`,
// `terminal.resize`, `terminal.snapshot`, `terminal.kill`, `terminal.list`,
// `terminal.engine_info`, `terminal.search`, `terminal.selection`,
// `terminal.memory_usage`, `terminal.format`, `terminal.kitty_graphics`) and
// `ipc.CommandSpec` definitions for `vulpi.plugins.terminal`.
module adapters

import encoding.base64
import json2
import sync
import vulpi.ipc
import vulpi.plugins.terminal as term_plugin

// command_terminal_spawn is the capability and IPC command name for spawning a PTY session.
pub const command_terminal_spawn = 'terminal.spawn'

// command_terminal_write is the capability and IPC command name for writing to a PTY session.
pub const command_terminal_write = 'terminal.write'

// command_terminal_resize is the capability and IPC command name for resizing a PTY session.
pub const command_terminal_resize = 'terminal.resize'

// command_terminal_snapshot is the capability and IPC command name for snapshotting VT state.
pub const command_terminal_snapshot = 'terminal.snapshot'

// command_terminal_kill is the capability and IPC command name for signalling or closing a PTY session.
pub const command_terminal_kill = 'terminal.kill'

// command_terminal_list is the capability and IPC command name for listing active PTY sessions.
pub const command_terminal_list = 'terminal.list'

// command_terminal_engine_info is the capability and IPC command name for querying active VT backend info.
pub const command_terminal_engine_info = 'terminal.engine_info'

// command_terminal_search is the capability and IPC command name for searching scrollback and viewport rows.
pub const command_terminal_search = 'terminal.search'

// command_terminal_selection is the capability and IPC command name for getting, setting, or clearing selections.
pub const command_terminal_selection = 'terminal.selection'

// command_terminal_memory_usage is the capability and IPC command name for inspecting VT memory accounting.
pub const command_terminal_memory_usage = 'terminal.memory_usage'

// command_terminal_format is the capability and IPC command name for formatting terminal output as plain/vt/html.
pub const command_terminal_format = 'terminal.format'

// command_terminal_kitty_graphics is the capability and IPC command name for querying Kitty/Sixel graphics metadata.
pub const command_terminal_kitty_graphics = 'terminal.kitty_graphics'

@[heap]
struct TerminalAdapterStore {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	managers map[uint]&term_plugin.TerminalManager
}

const g_terminal_stores = &TerminalAdapterStore{}

struct TerminalSpawnInput {
	session_id     string
	channel_id     string
	command        string
	args           []string
	cwd            string
	env            map[string]string
	cols           int
	rows           int
	max_scrollback int
	term           string
}

struct TerminalWriteInput {
	session_id string
	data       string
	data_b64   string
}

struct TerminalWriteOutput {
	session_id string
	written    int
}

struct TerminalResizeInput {
	session_id string
	cols       int
	rows       int
}

struct TerminalResizeOutput {
	session_id string
	cols       int
	rows       int
	ok         bool
}

struct TerminalSnapshotInput {
	session_id        string
	include_cells     bool
	scrollback_offset int
	scrollback_limit  int
	clear_dirty       bool
}

struct TerminalKillInput {
	session_id string
	signal     string
	close      bool = true
}

struct TerminalKillOutput {
	session_id string
	killed     bool
	closed     bool
}

struct TerminalSearchInput {
	session_id     string
	query          string
	case_sensitive bool
	use_regex      bool
	wrap           bool
	max_matches    int
}

struct TerminalSelectionInput {
	session_id string
	action     string = 'get'
	start_row  int
	start_col  int
	end_row    int
	end_col    int
	mode       string = 'char'
}

struct TerminalSelectionOutput {
	session_id string
	range      term_plugin.SelectionRange
	text       string
}

struct TerminalSessionIdInput {
	session_id string
}

struct TerminalFormatInput {
	session_id   string
	format       string = 'plain'
	unwrap       bool
	trim         bool = true
	emit_style   bool
	emit_cursor  bool
	emit_palette bool
}

struct TerminalFormatOutput {
	session_id string
	format     string
	content    string
}

// terminal_manager returns (and lazily initializes) the `terminal.TerminalManager`
// bound to this `Adapters` instance with a deny-by-default `TerminalPolicy`.
pub fn (a Adapters) terminal_manager() &term_plugin.TerminalManager {
	key := uint(voidptr(a.state))
	mut store := unsafe { g_terminal_stores }
	store.mu.lock()
	defer { store.mu.unlock() }
	if mgr := store.managers[key] {
		return mgr
	}
	mut policy := term_plugin.TerminalPolicy{}
	if a.scoped.root != '' {
		policy = term_plugin.TerminalPolicy{
			allowed_cwd_roots: [a.scoped.root]
		}
	}
	mgr := term_plugin.new_terminal_manager(policy)
	store.managers[key] = mgr
	return mgr
}

// set_terminal_policy installs `policy` on the `TerminalManager` bound to `a`.
pub fn (a Adapters) set_terminal_policy(policy term_plugin.TerminalPolicy) {
	mut mgr := a.terminal_manager()
	mgr.set_policy(policy)
}

// close_terminal_resources terminates and reaps all active PTY sessions
// associated with `a` during runtime shutdown.
pub fn (a Adapters) close_terminal_resources() {
	key := uint(voidptr(a.state))
	mut store := unsafe { g_terminal_stores }
	store.mu.lock()
	mut mgr := store.managers[key] or {
		store.mu.unlock()
		return
	}
	store.managers.delete(key)
	store.mu.unlock()
	mgr.shutdown()
}

// register_terminal_commands registers all `terminal.*` IPC handlers on `router`
// (all deny-by-default).
pub fn register_terminal_commands(mut router ipc.Router, a Adapters) {
	router.register(command_terminal_spawn, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_spawn(msg)!
	})
	router.register(command_terminal_write, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_write(msg)!
	})
	router.register(command_terminal_resize, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_resize(msg)!
	})
	router.register(command_terminal_snapshot, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_snapshot(msg)!
	})
	router.register(command_terminal_kill, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_kill(msg)!
	})
	router.register(command_terminal_list, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_list(msg)!
	})
	router.register(command_terminal_engine_info, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_engine_info(msg)!
	})
	router.register(command_terminal_search, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_search(msg)!
	})
	router.register(command_terminal_selection, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_selection(msg)!
	})
	router.register(command_terminal_memory_usage, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_memory_usage(msg)!
	})
	router.register(command_terminal_format, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_format(msg)!
	})
	router.register(command_terminal_kitty_graphics, fn [a] (msg ipc.Message) !string {
		return a.handle_terminal_kitty_graphics(msg)!
	})
}

// register_terminal_commands_with_specs registers all `terminal.*` IPC handlers
// and their canonical `ipc.CommandSpec` entries on `router`.
pub fn register_terminal_commands_with_specs(mut router ipc.Router, a Adapters) ! {
	register_terminal_commands(mut router, a)
	for spec in terminal_command_specs() {
		router.register_spec(spec)!
	}
}

fn (a Adapters) effective_window(msg ipc.Message) string {
	return if msg.window != '' { msg.window } else { a.window }
}

// handle_terminal_spawn handles `terminal.spawn`, enforcing capability,
// command allowlist, working directory scope, and bounded event streaming.
pub fn (a Adapters) handle_terminal_spawn(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_spawn, msg)!
	inp := if msg.payload.trim_space() == '' {
		TerminalSpawnInput{}
	} else {
		json2.decode[TerminalSpawnInput](msg.payload) or {
			return error('vulpi.plugins.adapters: invalid terminal.spawn JSON: ${err.msg()}')
		}
	}

	mut st := a.state
	st.mu.lock()
	emitter := st.channel_emit
	fwd_opt := st.window_event_forwarder
	st.mu.unlock()

	win := a.effective_window(msg)
	mut mgr := a.terminal_manager()
	info := mgr.spawn(term_plugin.SpawnOptions{
		session_id:     inp.session_id
		channel_id:     inp.channel_id
		window:         win
		command:        inp.command
		args:           inp.args
		cwd:            inp.cwd
		env:            inp.env
		cols:           inp.cols
		rows:           inp.rows
		max_scrollback: inp.max_scrollback
		term:           inp.term
	}, fn [emitter, fwd_opt] (ev term_plugin.TerminalEvent) {
		match ev.kind {
			.output {
				payload := json2.encode({
					'kind':           json2.Any('output')
					'session_id':     json2.Any(ev.session_id)
					'data_b64':       json2.Any(base64.encode(ev.chunk))
					'text':           json2.Any(ev.text)
					'bytes':          json2.Any(ev.chunk.len)
					'seq':            json2.Any(i64(ev.seq))
					'dropped_chunks': json2.Any(i64(ev.dropped_chunks))
				})
				if ev.channel_id != '' {
					emitter(ev.channel_id, .data, payload)
				}
				if fwd := fwd_opt {
					_ = fwd('terminal', ev.window, 'terminal:output', payload)
				}
			}
			.title {
				payload := json2.encode({
					'kind':       json2.Any('title')
					'session_id': json2.Any(ev.session_id)
					'title':      json2.Any(ev.title)
				})
				if ev.channel_id != '' {
					emitter(ev.channel_id, .data, payload)
				}
				if fwd := fwd_opt {
					_ = fwd('terminal', ev.window, 'terminal:title', payload)
				}
			}
			.exit {
				payload := json2.encode({
					'kind':       json2.Any('exit')
					'session_id': json2.Any(ev.session_id)
					'exit_code':  json2.Any(ev.exit_code)
					'signal':     json2.Any(ev.signal)
				})
				if ev.channel_id != '' {
					emitter(ev.channel_id, .data, payload)
					emitter(ev.channel_id, .end, payload)
				}
				if fwd := fwd_opt {
					_ = fwd('terminal', ev.window, 'terminal:exit', payload)
				}
			}
		}
	})!
	return json2.encode(info)
}

// handle_terminal_write handles `terminal.write` with UTF-8 text or base64 bytes.
pub fn (a Adapters) handle_terminal_write(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_write, msg)!
	inp := json2.decode[TerminalWriteInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.write JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.write requires session_id')
	}
	bytes := if inp.data_b64 != '' {
		base64.decode(inp.data_b64)
	} else {
		inp.data.bytes()
	}
	mut mgr := a.terminal_manager()
	written := mgr.write(inp.session_id, a.effective_window(msg), bytes)!
	return json2.encode(TerminalWriteOutput{
		session_id: inp.session_id
		written:    written
	})
}

// handle_terminal_resize handles `terminal.resize`.
pub fn (a Adapters) handle_terminal_resize(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_resize, msg)!
	inp := json2.decode[TerminalResizeInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.resize JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.resize requires session_id')
	}
	mut mgr := a.terminal_manager()
	mgr.resize(inp.session_id, a.effective_window(msg), inp.cols, inp.rows)!
	return json2.encode(TerminalResizeOutput{
		session_id: inp.session_id
		cols:       inp.cols
		rows:       inp.rows
		ok:         true
	})
}

// handle_terminal_snapshot handles `terminal.snapshot`.
pub fn (a Adapters) handle_terminal_snapshot(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_snapshot, msg)!
	inp := json2.decode[TerminalSnapshotInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.snapshot JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.snapshot requires session_id')
	}
	mut mgr := a.terminal_manager()
	snap := mgr.snapshot(inp.session_id, a.effective_window(msg), term_plugin.SnapshotOptions{
		include_cells:     inp.include_cells
		scrollback_offset: inp.scrollback_offset
		scrollback_limit:  inp.scrollback_limit
		clear_dirty:       inp.clear_dirty
	})!
	return json2.encode(snap)
}

// handle_terminal_kill handles `terminal.kill`, supporting signal delivery and clean close.
pub fn (a Adapters) handle_terminal_kill(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_kill, msg)!
	inp := json2.decode[TerminalKillInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.kill JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.kill requires session_id')
	}
	mut mgr := a.terminal_manager()
	killed := mgr.kill(inp.session_id, a.effective_window(msg), inp.signal, inp.close)!
	return json2.encode(TerminalKillOutput{
		session_id: inp.session_id
		killed:     killed
		closed:     inp.close
	})
}

// handle_terminal_list handles `terminal.list` scoped to the calling window.
pub fn (a Adapters) handle_terminal_list(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_list, msg)!
	mut mgr := a.terminal_manager()
	sessions := mgr.list(a.effective_window(msg))
	return json2.encode(sessions)
}

// handle_terminal_engine_info handles `terminal.engine_info`.
pub fn (a Adapters) handle_terminal_engine_info(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_engine_info, msg)!
	mut mgr := a.terminal_manager()
	return json2.encode(mgr.engine_info())
}

// handle_terminal_search handles `terminal.search` across scrollback and viewport rows.
pub fn (a Adapters) handle_terminal_search(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_search, msg)!
	inp := json2.decode[TerminalSearchInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.search JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.search requires session_id')
	}
	mut mgr := a.terminal_manager()
	res := mgr.search(inp.session_id, a.effective_window(msg), inp.query, term_plugin.SearchOptions{
		case_sensitive: inp.case_sensitive
		use_regex:      inp.use_regex
		wrap:           inp.wrap
		max_matches:    inp.max_matches
	})!
	return json2.encode(res)
}

// handle_terminal_selection handles `terminal.selection` (`get`, `set`, or `clear`).
pub fn (a Adapters) handle_terminal_selection(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_selection, msg)!
	inp := json2.decode[TerminalSelectionInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.selection JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.selection requires session_id')
	}
	mut mgr := a.terminal_manager()
	win := a.effective_window(msg)
	action := if inp.action.trim_space() == '' { 'get' } else { inp.action.trim_space().to_lower() }
	match action {
		'get' {
			sel, text := mgr.selection_get(inp.session_id, win)!
			return json2.encode(TerminalSelectionOutput{
				session_id: inp.session_id
				range:      sel
				text:       text
			})
		}
		'set' {
			sel, text := mgr.selection_set(inp.session_id, win, term_plugin.SelectionRange{
				active:    true
				start_row: inp.start_row
				start_col: inp.start_col
				end_row:   inp.end_row
				end_col:   inp.end_col
				mode:      inp.mode
			})!
			return json2.encode(TerminalSelectionOutput{
				session_id: inp.session_id
				range:      sel
				text:       text
			})
		}
		'clear' {
			sel := mgr.selection_clear(inp.session_id, win)!
			return json2.encode(TerminalSelectionOutput{
				session_id: inp.session_id
				range:      sel
				text:       ''
			})
		}
		else {
			return error('vulpi.plugins.adapters: unsupported terminal.selection action "${action}"')
		}
	}
}

// handle_terminal_memory_usage handles `terminal.memory_usage`.
pub fn (a Adapters) handle_terminal_memory_usage(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_memory_usage, msg)!
	inp := json2.decode[TerminalSessionIdInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.memory_usage JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.memory_usage requires session_id')
	}
	mut mgr := a.terminal_manager()
	usage := mgr.memory_usage(inp.session_id, a.effective_window(msg))!
	return json2.encode(usage)
}

// handle_terminal_format handles `terminal.format` (`plain`, `vt`, or `html`).
pub fn (a Adapters) handle_terminal_format(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_format, msg)!
	inp := json2.decode[TerminalFormatInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.format JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.format requires session_id')
	}
	mut mgr := a.terminal_manager()
	norm, content := mgr.format(inp.session_id, a.effective_window(msg), term_plugin.FormatOptions{
		format:       inp.format
		unwrap:       inp.unwrap
		trim:         inp.trim
		emit_style:   inp.emit_style
		emit_cursor:  inp.emit_cursor
		emit_palette: inp.emit_palette
	})!
	return json2.encode(TerminalFormatOutput{
		session_id: inp.session_id
		format:     norm
		content:    content
	})
}

// handle_terminal_kitty_graphics handles `terminal.kitty_graphics`.
pub fn (a Adapters) handle_terminal_kitty_graphics(msg ipc.Message) !string {
	a.require_capability_msg(command_terminal_kitty_graphics, msg)!
	inp := json2.decode[TerminalSessionIdInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid terminal.kitty_graphics JSON: ${err.msg()}')
	}
	if inp.session_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: terminal.kitty_graphics requires session_id')
	}
	mut mgr := a.terminal_manager()
	info := mgr.kitty_graphics(inp.session_id, a.effective_window(msg))!
	return json2.encode(info)
}

// terminal_command_specs returns canonical `ipc.CommandSpec` descriptors for
// all `terminal.*` IPC commands.
pub fn terminal_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:          command_terminal_spawn
			description:      'Spawn a capability-gated PTY terminal session with structured VT parsing.'
			capability:       command_terminal_spawn
			payload_format:   'json'
			input_type_name:  'TerminalSpawnInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'command', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'args', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'cwd', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'env', kind: .object_type, required: false },
				ipc.FieldSpec{ name: 'cols', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'rows', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_scrollback', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'term', kind: .string_type, required: false },
			]
			output_type_name: 'TerminalSessionInfo'
		},
		ipc.CommandSpec{
			command:          command_terminal_write
			description:      'Write UTF-8 text or base64 bytes to a terminal session PTY.'
			capability:       command_terminal_write
			payload_format:   'json'
			input_type_name:  'TerminalWriteInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
				ipc.FieldSpec{ name: 'data', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type, required: false },
			]
			output_type_name: 'TerminalWriteOutput'
		},
		ipc.CommandSpec{
			command:          command_terminal_resize
			description:      'Resize a terminal session PTY and VT grid.'
			capability:       command_terminal_resize
			payload_format:   'json'
			input_type_name:  'TerminalResizeInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
				ipc.FieldSpec{ name: 'cols', kind: .int_type },
				ipc.FieldSpec{ name: 'rows', kind: .int_type },
			]
			output_type_name: 'TerminalResizeOutput'
		},
		ipc.CommandSpec{
			command:          command_terminal_snapshot
			description:      'Capture a structured VT screen, cursor, title, alt-screen, and scrollback snapshot.'
			capability:       command_terminal_snapshot
			payload_format:   'json'
			input_type_name:  'TerminalSnapshotInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
				ipc.FieldSpec{ name: 'include_cells', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'scrollback_offset', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'scrollback_limit', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'clear_dirty', kind: .bool_type, required: false },
			]
			output_type_name: 'TerminalSnapshot'
		},
		ipc.CommandSpec{
			command:          command_terminal_kill
			description:      'Signal, kill, and optionally close a terminal session.'
			capability:       command_terminal_kill
			payload_format:   'json'
			input_type_name:  'TerminalKillInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
				ipc.FieldSpec{ name: 'signal', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'close', kind: .bool_type, required: false },
			]
			output_type_name: 'TerminalKillOutput'
		},
		ipc.CommandSpec{
			command:          command_terminal_list
			description:      'List active terminal sessions owned by the calling window.'
			capability:       command_terminal_list
			payload_format:   'empty'
			output_type_name: 'TerminalSessionInfo[]'
		},
		ipc.CommandSpec{
			command:          command_terminal_engine_info
			description:      'Inspect the active VT engine backend (libwitty-vt or builtin-v), ABI version, and capabilities.'
			capability:       command_terminal_engine_info
			payload_format:   'empty'
			output_type_name: 'EngineInfo'
		},
		ipc.CommandSpec{
			command:          command_terminal_search
			description:      'Search scrollback and active viewport rows with literal or regex matching.'
			capability:       command_terminal_search
			payload_format:   'json'
			input_type_name:  'TerminalSearchInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
				ipc.FieldSpec{ name: 'query', kind: .string_type },
				ipc.FieldSpec{ name: 'case_sensitive', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'use_regex', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'wrap', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'max_matches', kind: .int_type, required: false },
			]
			output_type_name: 'SearchResult'
		},
		ipc.CommandSpec{
			command:          command_terminal_selection
			description:      'Get, set, or clear the active terminal selection and extract selected text.'
			capability:       command_terminal_selection
			payload_format:   'json'
			input_type_name:  'TerminalSelectionInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
				ipc.FieldSpec{ name: 'action', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'start_row', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'start_col', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'end_row', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'end_col', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'mode', kind: .string_type, required: false },
			]
			output_type_name: 'TerminalSelectionOutput'
		},
		ipc.CommandSpec{
			command:          command_terminal_memory_usage
			description:      'Query resident, scrollback, cold-page, and graphics memory accounting for a terminal session.'
			capability:       command_terminal_memory_usage
			payload_format:   'json'
			input_type_name:  'TerminalSessionIdInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
			]
			output_type_name: 'TerminalMemoryUsage'
		},
		ipc.CommandSpec{
			command:          command_terminal_format
			description:      'Format the active terminal viewport as plain text, VT sequences, or HTML.'
			capability:       command_terminal_format
			payload_format:   'json'
			input_type_name:  'TerminalFormatInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
				ipc.FieldSpec{ name: 'format', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'unwrap', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'trim', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'emit_style', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'emit_cursor', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'emit_palette', kind: .bool_type, required: false },
			]
			output_type_name: 'TerminalFormatOutput'
		},
		ipc.CommandSpec{
			command:          command_terminal_kitty_graphics
			description:      'Query Kitty and Sixel graphics image metadata and placements for a terminal session.'
			capability:       command_terminal_kitty_graphics
			payload_format:   'json'
			input_type_name:  'TerminalSessionIdInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'session_id', kind: .string_type },
			]
			output_type_name: 'KittyGraphicsInfo'
		},
	]
}
