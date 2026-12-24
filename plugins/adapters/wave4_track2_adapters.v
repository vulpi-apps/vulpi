// Capability-gated IPC adapters for Wave 4 Track 2:
//   - SQL (`#273`): `sql.query`, `sql.execute`, `sql.list_statements`, `sql.migrations`
//   - WebSocket & Upload (`#274`): `websocket.connect`, `websocket.send`, `websocket.close`, `http.upload`
//   - FS (`#275`): `fs.append`, `fs.watch`, `fs.unwatch`, `fs.open`, `fs.handle_read`,
//     `fs.handle_write`, `fs.handle_seek`, `fs.handle_stat`, `fs.handle_truncate`,
//     `fs.handle_close`, `fs.read_lines`
//   - JSON Store (`#276`): `store.load`, `store.get`, `store.set`, `store.delete`,
//     `store.has`, `store.keys`, `store.values`, `store.entries`, `store.length`,
//     `store.clear`, `store.reset`, `store.save`, `store.reload`
//   - Clipboard (`#279`): `clipboard.read_html`, `clipboard.write_html`,
//     `clipboard.read_image`, `clipboard.write_image`, `clipboard.clear`
module adapters

import encoding.base64
import json2
import os
import strings
import vulpi.ipc
import vulpi.plugins.clipboard as clipboard_plugin
import vulpi.plugins.fs
import vulpi.plugins.http
import vulpi.plugins.storage
import vulpi.plugins.websocket as ws_plugin

// command_sql_query is the IPC command and capability name for named SQL read queries.
pub const command_sql_query = 'sql.query'

// command_sql_execute is the IPC command and capability name for named SQL write statements.
pub const command_sql_execute = 'sql.execute'

// command_sql_list_statements is the IPC command and capability name for listing allowed SQL statements.
pub const command_sql_list_statements = 'sql.list_statements'

// command_sql_migrations is the IPC command and capability name for listing applied SQL migrations.
pub const command_sql_migrations = 'sql.migrations'

// command_websocket_connect is the IPC command and capability name for opening a native WebSocket.
pub const command_websocket_connect = 'websocket.connect'

// command_websocket_send is the IPC command and capability name for sending WebSocket frames.
pub const command_websocket_send = 'websocket.send'

// command_websocket_close is the IPC command and capability name for closing a native WebSocket.
pub const command_websocket_close = 'websocket.close'

// command_http_upload is the IPC command and capability name for streaming file-backed HTTP uploads.
pub const command_http_upload = 'http.upload'

// command_fs_append is the IPC command and capability name for appending to a scoped file.
pub const command_fs_append = 'fs.append'

// command_fs_watch is the IPC command and capability name for watching scoped paths.
pub const command_fs_watch = 'fs.watch'

// command_fs_unwatch is the IPC command and capability name for stopping a filesystem watch.
pub const command_fs_unwatch = 'fs.unwatch'

// command_fs_open is the IPC command and capability name for opening a scoped file handle.
pub const command_fs_open = 'fs.open'

// command_fs_handle_read is the IPC command and capability name for reading from a file handle.
pub const command_fs_handle_read = 'fs.handle_read'

// command_fs_handle_write is the IPC command and capability name for writing to a file handle.
pub const command_fs_handle_write = 'fs.handle_write'

// command_fs_handle_seek is the IPC command and capability name for seeking a file handle.
pub const command_fs_handle_seek = 'fs.handle_seek'

// command_fs_handle_stat is the IPC command and capability name for inspecting file handle metadata.
pub const command_fs_handle_stat = 'fs.handle_stat'

// command_fs_handle_truncate is the IPC command and capability name for truncating a file handle.
pub const command_fs_handle_truncate = 'fs.handle_truncate'

// command_fs_handle_close is the IPC command and capability name for closing a file handle.
pub const command_fs_handle_close = 'fs.handle_close'

// command_fs_read_lines is the IPC command and capability name for streaming lines from a scoped file.
pub const command_fs_read_lines = 'fs.read_lines'

// command_store_load is the IPC command and capability name for loading a named JSON store.
pub const command_store_load = 'store.load'

// command_store_get is the IPC command and capability name for reading a JSON store key.
pub const command_store_get = 'store.get'

// command_store_set is the IPC command and capability name for setting a JSON store key.
pub const command_store_set = 'store.set'

// command_store_delete is the IPC command and capability name for deleting a JSON store key.
pub const command_store_delete = 'store.delete'

// command_store_has is the IPC command and capability name for checking key existence in a JSON store.
pub const command_store_has = 'store.has'

// command_store_keys is the IPC command and capability name for listing keys in a JSON store.
pub const command_store_keys = 'store.keys'

// command_store_values is the IPC command and capability name for listing values in a JSON store.
pub const command_store_values = 'store.values'

// command_store_entries is the IPC command and capability name for listing entries in a JSON store.
pub const command_store_entries = 'store.entries'

// command_store_length is the IPC command and capability name for querying JSON store entry count.
pub const command_store_length = 'store.length'

// command_store_clear is the IPC command and capability name for clearing all keys in a JSON store.
pub const command_store_clear = 'store.clear'

// command_store_reset is the IPC command and capability name for resetting a JSON store to defaults.
pub const command_store_reset = 'store.reset'

// command_store_save is the IPC command and capability name for saving a JSON store immediately.
pub const command_store_save = 'store.save'

// command_store_reload is the IPC command and capability name for reloading a JSON store from disk.
pub const command_store_reload = 'store.reload'

// command_clipboard_read_html is the IPC command and capability name for reading clipboard HTML.
pub const command_clipboard_read_html = 'clipboard.read_html'

// command_clipboard_write_html is the IPC command and capability name for writing clipboard HTML with text fallback.
pub const command_clipboard_write_html = 'clipboard.write_html'

// command_clipboard_read_image is the IPC command and capability name for reading clipboard images.
pub const command_clipboard_read_image = 'clipboard.read_image'

// command_clipboard_write_image is the IPC command and capability name for writing clipboard images.
pub const command_clipboard_write_image = 'clipboard.write_image'

// command_clipboard_clear is the IPC command and capability name for clearing the clipboard.
pub const command_clipboard_clear = 'clipboard.clear'

// SqlProvider decouples `vulpi.plugins.adapters` from C `db.sqlite` linkage so
// pure-V and Windows WebView builds do not require `sqlite3.o` unless the host
// explicitly imports `vulpi.plugins.sql`. `sql.SqlManager` implements this
// interface structurally.
pub interface SqlProvider {
mut:
	run_named_query_json(db_alias string, stmt_name string, window string, params_json string) !string
	run_named_execute_json(db_alias string, stmt_name string, window string, params_json string) !string
	list_allowed_statements_json(db_alias string, window string) string
	applied_migrations_json(db_alias string, window string) !string
	close_all()
}

// set_sql_provider attaches a host `SqlProvider` (such as `sql.SqlManager`) to `a`.
pub fn (a Adapters) set_sql_provider(provider SqlProvider) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.sql_provider = provider
}

fn (a Adapters) require_sql_provider() !SqlProvider {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.sql_provider or {
		return error('vulpi.plugins.adapters: no SQL provider attached (opt-in host sql.SqlManager required)')
	}
}

// ws_manager returns the active `ws_plugin.WsManager`, initializing it lazily.
pub fn (a Adapters) ws_manager() &ws_plugin.WsManager {
	mut st := a.state
	st.mu.lock()
	if isnil(st.ws_mgr) {
		st.ws_mgr = ws_plugin.new_manager()
	}
	mgr := st.ws_mgr
	st.mu.unlock()
	return mgr
}

// fs_handle_registry returns the active `fs.HandleRegistry`, initializing it lazily.
pub fn (a Adapters) fs_handle_registry() &fs.HandleRegistry {
	mut st := a.state
	st.mu.lock()
	if isnil(st.fs_handle_reg) {
		st.fs_handle_reg = fs.new_handle_registry()
	}
	reg := st.fs_handle_reg
	st.mu.unlock()
	return reg
}

// fs_watch_manager returns the active `fs.WatchManager`, initializing it lazily.
pub fn (a Adapters) fs_watch_manager() &fs.WatchManager {
	mut st := a.state
	st.mu.lock()
	if isnil(st.fs_watch_mgr) {
		st.fs_watch_mgr = fs.new_watch_manager()
	}
	mgr := st.fs_watch_mgr
	st.mu.unlock()
	return mgr
}

// set_clipboard_manager attaches a `clipboard_plugin.ClipboardManager` to `a`.
pub fn (a Adapters) set_clipboard_manager(mgr &clipboard_plugin.ClipboardManager) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.clipboard_mgr = unsafe { mgr }
}

// clipboard_manager returns the active `clipboard_plugin.ClipboardManager`,
// initializing an in-memory fallback backend when none has been attached.
pub fn (a Adapters) clipboard_manager() &clipboard_plugin.ClipboardManager {
	mut st := a.state
	st.mu.lock()
	if isnil(st.clipboard_mgr) {
		st.clipboard_mgr = clipboard_plugin.new_manager(clipboard_plugin.new_memory_backend())
	}
	mgr := st.clipboard_mgr
	st.mu.unlock()
	return mgr
}

// set_json_store_manager attaches a custom `storage.JsonStoreManager` to `a`.
pub fn (a Adapters) set_json_store_manager(mgr &storage.JsonStoreManager) {
	mut st := a.state
	st.mu.lock()
	st.json_store_mgr = unsafe { mgr }
	st.json_store_wired = false
	st.mu.unlock()
	a.ensure_json_store_wired()
}

// json_store_manager returns the active `storage.JsonStoreManager`, initializing
// it lazily under `a.store.root` (or `${a.scoped.root}/storage`) and wiring
// cross-window change delivery and normal-exit flush hooks.
pub fn (a Adapters) json_store_manager() !&storage.JsonStoreManager {
	a.ensure_json_store_wired()
	mut st := a.state
	st.mu.lock()
	mgr := st.json_store_mgr
	st.mu.unlock()
	if isnil(mgr) {
		return error('vulpi.plugins.adapters: storage root is not configured for JsonStore')
	}
	return mgr
}

fn (a Adapters) ensure_json_store_wired() {
	mut st := a.state
	st.mu.lock()
	if isnil(st.json_store_mgr) {
		root := if a.store.root != '' {
			a.store.root
		} else if a.scoped.root != '' {
			os.join_path(a.scoped.root, 'storage')
		} else {
			''
		}
		if root != '' {
			if mgr := storage.new_json_store_manager(root) {
				st.json_store_mgr = mgr
			}
		}
	}
	mut mgr := st.json_store_mgr
	already_wired := st.json_store_wired
	if !isnil(mgr) {
		st.json_store_wired = true
	}
	st.mu.unlock()

	if !isnil(mgr) && !already_wired {
		mgr.on_change(fn [a] (ev storage.StoreChangeEvent) {
			a.broadcast_store_change(ev)
		})
		mut pm := a.process_manager()
		pm.register_cleanup_hook('wave4_json_store_flush', fn [a] () {
			a.flush_json_stores()
		})
	}
}

fn (a Adapters) broadcast_store_change(ev storage.StoreChangeEvent) {
	payload := '{"store":${json2.encode(ev.store)},"key":${json2.encode(ev.key)},"value":${ev.value_json},"exists":${if ev.exists {
		'true'
	} else {
		'false'
	}},"source_window":${json2.encode(ev.source_window)}}'

	mut bus := a.event_bus()
	// Collect candidate window sinks and forward ONLY to windows holding `store.get` capability.
	bus.mu.lock()
	mut sink_windows := bus.window_sinks.keys()
	bus.mu.unlock()

	mut notified_any_window := false
	for win in sink_windows {
		if win == ev.source_window {
			continue
		}
		if !a.window_holds_store_read(win) {
			continue
		}
		notified_any_window = true
		bus.dispatch(PageEvent{
			source_window: ev.source_window
			target_window: win
			event:         'storage:change'
			payload:       payload
		})
	}
	// Still notify V-side listeners even if no other window sink was registered.
	if !notified_any_window {
		bus.mu.lock()
		mut v_listeners := []PageEventListener{}
		if exact := bus.listeners['storage:change'] {
			v_listeners << exact
		}
		if wild := bus.listeners['*'] {
			v_listeners << wild
		}
		bus.mu.unlock()
		pe := PageEvent{
			source_window: ev.source_window
			target_window: '*'
			event:         'storage:change'
			payload:       payload
		}
		for cb in v_listeners {
			cb(pe)
		}
	}

	// Forward via runtime window event forwarder to permitted windows when bound.
	if fwd := a.window_event_forwarder() {
		mut allowed_windows := map[string]bool{}
		for cap in a.perms.allow {
			if cap.command == command_store_get || cap.command == '*' {
				if cap.window != '' && cap.window != '*' && cap.window != ev.source_window {
					if a.window_holds_store_read(cap.window) {
						allowed_windows[cap.window] = true
					}
				}
			}
		}
		if allowed_windows.len > 0 {
			for win, _ in allowed_windows {
				_ = fwd(ev.source_window, win, 'storage:change', payload)
			}
		} else if a.window_holds_store_read('*') {
			_ = fwd(ev.source_window, '*', 'storage:change', payload)
		}
	}
}

fn (a Adapters) window_holds_store_read(win string) bool {
	if a.perms.check(command_store_get, win, a.origin) {
		return true
	}
	if a.origin != '' && a.perms.check(command_store_get, win, '') {
		return true
	}
	return false
}

// flush_json_stores synchronously flushes every dirty JSON store to disk.
pub fn (a Adapters) flush_json_stores() {
	mut st := a.state
	st.mu.lock()
	mut mgr := st.json_store_mgr
	st.mu.unlock()
	if !isnil(mgr) {
		mgr.flush_all() or {}
	}
}

// close_window_resources closes all per-window file handles, file watches, and
// WebSocket connections owned by `window` (call on page reload or window close).
pub fn (a Adapters) close_window_resources(window string) {
	mut st := a.state
	st.mu.lock()
	mut reg := st.fs_handle_reg
	mut wm := st.fs_watch_mgr
	mut ws := st.ws_mgr
	st.mu.unlock()
	if !isnil(reg) {
		reg.close_window(window)
	}
	if !isnil(wm) {
		wm.unwatch_window(window)
	}
	if !isnil(ws) {
		ws.close_window(window)
	}
}

// close_wave4_track2_resources flushes and tears down all Wave 4 Track 2 resources.
pub fn (a Adapters) close_wave4_track2_resources() {
	mut st := a.state
	st.mu.lock()
	mut js_mgr := st.json_store_mgr
	mut reg := st.fs_handle_reg
	mut wm := st.fs_watch_mgr
	mut ws := st.ws_mgr
	sql_p := st.sql_provider
	st.sql_provider = none
	st.mu.unlock()
	if !isnil(js_mgr) {
		js_mgr.close_all()
	}
	if !isnil(reg) {
		reg.close_all()
	}
	if !isnil(wm) {
		wm.unwatch_all()
	}
	if !isnil(ws) {
		ws.close_all()
	}
	if sp := sql_p {
		mut msp := sp
		msp.close_all()
	}
}

fn (a Adapters) caller_window(msg ipc.Message) string {
	return if msg.window != '' { msg.window } else { a.window }
}

fn (a Adapters) emit_channel_event(ch_id string, kind ipc.ChannelEventKind, payload_json string) {
	mut st := a.state
	st.mu.lock()
	emitter := st.channel_emit
	st.mu.unlock()
	emitter(ch_id, kind, payload_json)
}

// register_wave4_track2_adapters registers all 37 Wave 4 Track 2 IPC handlers on `router`.
pub fn register_wave4_track2_adapters(mut router ipc.Router, a Adapters) {
	// SQL (#273)
	router.register(command_sql_query, fn [a] (msg ipc.Message) !string {
		return a.handle_sql_query(msg)!
	})
	router.register(command_sql_execute, fn [a] (msg ipc.Message) !string {
		return a.handle_sql_execute(msg)!
	})
	router.register(command_sql_list_statements, fn [a] (msg ipc.Message) !string {
		return a.handle_sql_list_statements(msg)!
	})
	router.register(command_sql_migrations, fn [a] (msg ipc.Message) !string {
		return a.handle_sql_migrations(msg)!
	})

	// WebSocket & Upload (#274)
	router.register(command_websocket_connect, fn [a] (msg ipc.Message) !string {
		return a.handle_websocket_connect(msg)!
	})
	router.register(command_websocket_send, fn [a] (msg ipc.Message) !string {
		return a.handle_websocket_send(msg)!
	})
	router.register(command_websocket_close, fn [a] (msg ipc.Message) !string {
		return a.handle_websocket_close(msg)!
	})
	router.register(command_http_upload, fn [a] (msg ipc.Message) !string {
		return a.handle_http_upload(msg)!
	})

	// FS (#275)
	router.register(command_fs_append, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_append(msg)!
	})
	router.register(command_fs_watch, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_watch(msg)!
	})
	router.register(command_fs_unwatch, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_unwatch(msg)!
	})
	router.register(command_fs_open, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_open(msg)!
	})
	router.register(command_fs_handle_read, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_handle_read(msg)!
	})
	router.register(command_fs_handle_write, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_handle_write(msg)!
	})
	router.register(command_fs_handle_seek, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_handle_seek(msg)!
	})
	router.register(command_fs_handle_stat, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_handle_stat(msg)!
	})
	router.register(command_fs_handle_truncate, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_handle_truncate(msg)!
	})
	router.register(command_fs_handle_close, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_handle_close(msg)!
	})
	router.register(command_fs_read_lines, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_read_lines(msg)!
	})

	// JSON Store (#276)
	router.register(command_store_load, fn [a] (msg ipc.Message) !string {
		return a.handle_store_load(msg)!
	})
	router.register(command_store_get, fn [a] (msg ipc.Message) !string {
		return a.handle_store_get(msg)!
	})
	router.register(command_store_set, fn [a] (msg ipc.Message) !string {
		return a.handle_store_set(msg)!
	})
	router.register(command_store_delete, fn [a] (msg ipc.Message) !string {
		return a.handle_store_delete(msg)!
	})
	router.register(command_store_has, fn [a] (msg ipc.Message) !string {
		return a.handle_store_has(msg)!
	})
	router.register(command_store_keys, fn [a] (msg ipc.Message) !string {
		return a.handle_store_keys(msg)!
	})
	router.register(command_store_values, fn [a] (msg ipc.Message) !string {
		return a.handle_store_values(msg)!
	})
	router.register(command_store_entries, fn [a] (msg ipc.Message) !string {
		return a.handle_store_entries(msg)!
	})
	router.register(command_store_length, fn [a] (msg ipc.Message) !string {
		return a.handle_store_length(msg)!
	})
	router.register(command_store_clear, fn [a] (msg ipc.Message) !string {
		return a.handle_store_clear(msg)!
	})
	router.register(command_store_reset, fn [a] (msg ipc.Message) !string {
		return a.handle_store_reset(msg)!
	})
	router.register(command_store_save, fn [a] (msg ipc.Message) !string {
		return a.handle_store_save(msg)!
	})
	router.register(command_store_reload, fn [a] (msg ipc.Message) !string {
		return a.handle_store_reload(msg)!
	})

	// Clipboard (#279)
	router.register(command_clipboard_read_html, fn [a] (msg ipc.Message) !string {
		return a.handle_clipboard_read_html(msg)!
	})
	router.register(command_clipboard_write_html, fn [a] (msg ipc.Message) !string {
		return a.handle_clipboard_write_html(msg)!
	})
	router.register(command_clipboard_read_image, fn [a] (msg ipc.Message) !string {
		return a.handle_clipboard_read_image(msg)!
	})
	router.register(command_clipboard_write_image, fn [a] (msg ipc.Message) !string {
		return a.handle_clipboard_write_image(msg)!
	})
	router.register(command_clipboard_clear, fn [a] (msg ipc.Message) !string {
		return a.handle_clipboard_clear(msg)!
	})
}

fn decode_json_object(payload string, caller string) !map[string]json2.Any {
	trimmed := payload.trim_space()
	if trimmed == '' {
		return map[string]json2.Any{}
	}
	val := json2.decode[json2.Any](trimmed) or {
		return error('vulpi.plugins.adapters: invalid ${caller} JSON: ${err.msg()}')
	}
	if val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: ${caller} expects a JSON object')
	}
	return val.as_map()
}

fn pick_json_bool(obj map[string]json2.Any, keys []string, fallback bool) bool {
	for k in keys {
		if v := obj[k] {
			if v is bool {
				return v
			}
		}
	}
	return fallback
}

fn pick_json_i64(obj map[string]json2.Any, keys []string, fallback i64) i64 {
	for k in keys {
		if v := obj[k] {
			match v {
				i64 { return v }
				int { return i64(v) }
				u64 { return i64(v) }
				f64 { return i64(v) }
				else {}
			}
		}
	}
	return fallback
}

fn encode_sql_params_json(obj map[string]json2.Any) !string {
	if p_any := obj['params'] {
		if p_any !is []json2.Any {
			return error('vulpi.plugins.adapters: sql "params" must be an array')
		}
		return storage.encode_any_canonical(p_any)
	}
	return '[]'
}

// --- SQL handlers (#273) ---

fn (a Adapters) handle_sql_query(msg ipc.Message) !string {
	a.require_capability_msg(command_sql_query, msg)!
	obj := decode_json_object(msg.payload, command_sql_query)!
	db_alias := pick_json_string(obj, ['db', 'database'])
	stmt_name := pick_json_string(obj, ['statement', 'name'])
	if db_alias == '' || stmt_name == '' {
		return error('vulpi.plugins.adapters: sql.query requires "db" and "statement"')
	}
	params_json := encode_sql_params_json(obj)!
	mut provider := a.require_sql_provider()!
	return provider.run_named_query_json(db_alias, stmt_name, a.caller_window(msg), params_json)
}

fn (a Adapters) handle_sql_execute(msg ipc.Message) !string {
	a.require_capability_msg(command_sql_execute, msg)!
	obj := decode_json_object(msg.payload, command_sql_execute)!
	db_alias := pick_json_string(obj, ['db', 'database'])
	stmt_name := pick_json_string(obj, ['statement', 'name'])
	if db_alias == '' || stmt_name == '' {
		return error('vulpi.plugins.adapters: sql.execute requires "db" and "statement"')
	}
	params_json := encode_sql_params_json(obj)!
	mut provider := a.require_sql_provider()!
	return provider.run_named_execute_json(db_alias, stmt_name, a.caller_window(msg), params_json)
}

fn (a Adapters) handle_sql_list_statements(msg ipc.Message) !string {
	a.require_capability_msg(command_sql_list_statements, msg)!
	obj := decode_json_object(msg.payload, command_sql_list_statements)!
	db_alias := pick_json_string(obj, ['db', 'database'])
	mut st := a.state
	st.mu.lock()
	sp_opt := st.sql_provider
	st.mu.unlock()
	if sp := sp_opt {
		mut provider := sp
		return provider.list_allowed_statements_json(db_alias, a.caller_window(msg))
	}
	return '[]'
}

fn (a Adapters) handle_sql_migrations(msg ipc.Message) !string {
	a.require_capability_msg(command_sql_migrations, msg)!
	obj := decode_json_object(msg.payload, command_sql_migrations)!
	db_alias := pick_json_string(obj, ['db', 'database'])
	if db_alias == '' {
		return error('vulpi.plugins.adapters: sql.migrations requires "db"')
	}
	mut provider := a.require_sql_provider()!
	return provider.applied_migrations_json(db_alias, a.caller_window(msg))
}

// --- WebSocket & Upload handlers (#274) ---

fn (a Adapters) handle_websocket_connect(msg ipc.Message) !string {
	a.require_capability_msg(command_websocket_connect, msg)!
	obj := decode_json_object(msg.payload, command_websocket_connect)!
	url := pick_json_string(obj, ['url'])
	if url == '' {
		return error('vulpi.plugins.adapters: websocket.connect requires "url"')
	}
	channel_id := pick_json_string(obj, ['channel_id', 'channelId'])
	proxy_url := pick_json_string(obj, ['proxy_url', 'proxyUrl'])
	protocols := pick_json_string_array(obj, ['protocols'])
	max_msg := pick_json_int(obj, ['max_message_bytes', 'maxMessageBytes'], ws_plugin.default_max_message_bytes)
	conn_ms := pick_json_int(obj, ['connect_timeout_ms', 'connectTimeoutMs'], 10_000)

	mut hdrs := map[string]string{}
	mut raw_hdrs := [][2]string{}
	if h := obj['headers'] {
		if h is []json2.Any {
			parse_http_header_pairs(h, mut raw_hdrs)
		} else if h is map[string]json2.Any {
			for k, v in h.as_map() {
				hdrs[k] = v.str()
			}
		}
	}
	if rh := obj['raw_headers'] {
		if rh is []json2.Any {
			parse_http_header_pairs(rh, mut raw_hdrs)
		}
	}

	win := a.caller_window(msg)
	mut mgr := a.ws_manager()
	client := mgr.connect(win, a.http_client, url, ws_plugin.ConnectOptions{
		headers:            hdrs
		raw_headers:        raw_hdrs
		protocols:          protocols
		proxy_url:          proxy_url
		connect_timeout_ms: conn_ms
		max_message_bytes:  max_msg
	}, fn [a, channel_id] (wmsg ws_plugin.Message) {
		if channel_id == '' {
			return
		}
		match wmsg.kind {
			.text {
				a.emit_channel_event(channel_id, .data, '{"kind":"text","text":${json2.encode(wmsg.text)}}')
			}
			.binary {
				a.emit_channel_event(channel_id, .data, '{"kind":"binary","data_b64":${json2.encode(base64.encode(wmsg.data))}}')
			}
			.ping {
				a.emit_channel_event(channel_id, .data, '{"kind":"ping","data_b64":${json2.encode(base64.encode(wmsg.data))}}')
			}
			.pong {
				a.emit_channel_event(channel_id, .data, '{"kind":"pong","data_b64":${json2.encode(base64.encode(wmsg.data))}}')
			}
			.close {
				a.emit_channel_event(channel_id, .end, '{"kind":"close","code":${wmsg.close_code},"reason":${json2.encode(wmsg.close_reason)}}')
			}
		}
	}, fn [a, channel_id] (err_msg string) {
		if channel_id == '' {
			return
		}
		a.emit_channel_event(channel_id, .error, '{"kind":"error","message":${json2.encode(err_msg)}}')
	})!

	return '{"id":${json2.encode(client.id)},"url":${json2.encode(client.url)},"protocol":${json2.encode(client.protocol)},"headers":${json2.encode(client.response_headers)},"channel_id":${json2.encode(channel_id)}}'
}

fn (a Adapters) handle_websocket_send(msg ipc.Message) !string {
	a.require_capability_msg(command_websocket_send, msg)!
	obj := decode_json_object(msg.payload, command_websocket_send)!
	id := pick_json_string(obj, ['id'])
	kind := pick_json_string(obj, ['kind', 'type']).to_lower()
	if id == '' {
		return error('vulpi.plugins.adapters: websocket.send requires "id"')
	}
	mut mgr := a.ws_manager()
	mut client := mgr.get(a.caller_window(msg), id)!
	match kind {
		'', 'text' {
			text := pick_json_string(obj, ['text', 'data'])
			client.send_text(text)!
		}
		'binary' {
			b64 := pick_json_string(obj, ['data_b64', 'dataB64'])
			raw := base64.decode_strict(b64) or {
				return error('vulpi.plugins.adapters: invalid base64 in websocket.send: ${err.msg()}')
			}
			client.send_binary(raw)!
		}
		'ping' {
			b64 := pick_json_string(obj, ['data_b64', 'dataB64'])
			raw := if b64 != '' {
				base64.decode_strict(b64) or {
					return error('vulpi.plugins.adapters: invalid base64 in websocket ping')
				}
			} else {
				pick_json_string(obj, ['text']).bytes()
			}
			client.ping(raw)!
		}
		'pong' {
			b64 := pick_json_string(obj, ['data_b64', 'dataB64'])
			raw := if b64 != '' {
				base64.decode_strict(b64) or {
					return error('vulpi.plugins.adapters: invalid base64 in websocket pong')
				}
			} else {
				pick_json_string(obj, ['text']).bytes()
			}
			client.pong(raw)!
		}
		else {
			return error('vulpi.plugins.adapters: unsupported websocket.send kind "${kind}"')
		}
	}
	return '{"ok":true}'
}

fn (a Adapters) handle_websocket_close(msg ipc.Message) !string {
	a.require_capability_msg(command_websocket_close, msg)!
	obj := decode_json_object(msg.payload, command_websocket_close)!
	id := pick_json_string(obj, ['id'])
	if id == '' {
		return error('vulpi.plugins.adapters: websocket.close requires "id"')
	}
	code := pick_json_int(obj, ['code'], 1000)
	reason := pick_json_string(obj, ['reason'])
	mut mgr := a.ws_manager()
	mgr.close(a.caller_window(msg), id, u16(code), reason)!
	return '{"ok":true}'
}

fn (a Adapters) handle_http_upload(msg ipc.Message) !string {
	a.require_capability_msg(command_http_upload, msg)!
	obj := decode_json_object(msg.payload, command_http_upload)!
	url := pick_json_string(obj, ['url'])
	if url == '' {
		return error('vulpi.plugins.adapters: http.upload requires "url"')
	}
	root_name := pick_json_string(obj, ['root'])
	raw_path := pick_json_string(obj, ['path', 'file_path', 'filePath'])
	token := pick_json_string(obj, ['token'])
	if raw_path == '' && token == '' {
		return error('vulpi.plugins.adapters: http.upload requires "path" or "token"')
	}
	scoped, rel := if token != '' {
		a.resolve_fs_token_scope(root_name, raw_path, token, .read)!
	} else {
		a.resolve_fs_scope(root_name, raw_path, .read)!
	}

	method_raw := pick_json_string(obj, ['method'])
	method, custom_method := http.parse_method_token(if method_raw == '' {
		'PUT'
	} else {
		method_raw
	})!

	mut hdrs := map[string]string{}
	mut raw_hdrs := [][2]string{}
	if h := obj['headers'] {
		if h is []json2.Any {
			parse_http_header_pairs(h, mut raw_hdrs)
		} else if h is map[string]json2.Any {
			for k, v in h.as_map() {
				hdrs[k] = v.str()
			}
		}
	}
	if rh := obj['raw_headers'] {
		if rh is []json2.Any {
			parse_http_header_pairs(rh, mut raw_hdrs)
		}
	}
	mut form_fields := map[string]string{}
	if ff := obj['form_fields'] {
		if ff is map[string]json2.Any {
			for k, v in ff.as_map() {
				form_fields[k] = v.str()
			}
		}
	} else if ff2 := obj['formFields'] {
		if ff2 is map[string]json2.Any {
			for k, v in ff2.as_map() {
				form_fields[k] = v.str()
			}
		}
	}

	stream_id := pick_json_string(obj, ['stream_id', 'streamId'])
	channel_id := pick_json_string(obj, ['channel_id', 'channelId'])
	mut tok := &http.StreamToken(unsafe { nil })
	if stream_id != '' {
		mut st := a.state
		st.mu.lock()
		mut sm := st.stream_mgr
		st.mu.unlock()
		if !isnil(sm) {
			tok = sm.register(stream_id)!
		}
	}
	defer {
		if stream_id != '' {
			mut st := a.state
			st.mu.lock()
			mut sm := st.stream_mgr
			st.mu.unlock()
			if !isnil(sm) {
				sm.remove(stream_id)
			}
		}
	}

	res := a.http_client.upload(scoped, http.UploadOptions{
		url:                url
		method:             method
		custom_method:      custom_method
		headers:            hdrs
		raw_headers:        raw_hdrs
		file_path:          rel
		content_type:       pick_json_string(obj, ['content_type', 'contentType'])
		multipart:          pick_json_bool(obj, ['multipart'], false)
		field_name:         pick_json_string(obj, ['field_name', 'fieldName'])
		filename:           pick_json_string(obj, ['filename'])
		form_fields:        form_fields
		chunk_size:         pick_json_int(obj, ['chunk_size', 'chunkSize'], http.default_upload_chunk_bytes)
		max_response_bytes: u64(pick_json_int(obj, ['max_bytes', 'maxBytes'], http.default_max_bytes))
		connect_timeout_ms: pick_json_int(obj, ['connect_timeout_ms', 'connectTimeoutMs'],
			0)
		idle_timeout_ms:    pick_json_int(obj, ['idle_timeout_ms', 'idleTimeoutMs'], 0)
		total_timeout_ms:   pick_json_int(obj, ['total_timeout_ms', 'totalTimeoutMs'], 0)
		timeout_ms:         pick_json_int(obj, ['timeout_ms', 'timeoutMs'], 0)
		proxy_url:          pick_json_string(obj, ['proxy_url', 'proxyUrl'])
		cancel_token:       tok
		on_progress:        if channel_id != '' {
			http.UploadProgressFn(fn [a, channel_id] (sent u64, total u64) {
				pct := if total > 0 { f64(sent) * 100.0 / f64(total) } else { 100.0 }
				a.emit_channel_event(channel_id, .data, '{"kind":"progress","sent":${sent},"total":${total},"percent":${pct}}')
			})
		} else {
			none
		}
	})!

	if channel_id != '' {
		a.emit_channel_event(channel_id, .end, '{"kind":"done","status_code":${res.status_code},"bytes_sent":${res.bytes_sent},"total_bytes":${res.total_bytes}}')
	}

	return '{"status_code":${res.status_code},"headers":${json2.encode(res.headers)},"body":${json2.encode(res.body)},"bytes_sent":${res.bytes_sent},"total_bytes":${res.total_bytes},"final_url":${json2.encode(res.final_url)}}'
}

// --- FS handlers (#275) ---

fn (a Adapters) handle_fs_append(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_append, msg)!
	obj := decode_json_object(msg.payload, command_fs_append)!
	root_name := pick_json_string(obj, ['root'])
	raw_path := pick_json_string(obj, ['path'])
	token := pick_json_string(obj, ['token'])
	if raw_path == '' && token == '' {
		return error('vulpi.plugins.adapters: fs.append requires "path" or "token"')
	}
	scoped, rel := if token != '' {
		a.resolve_fs_token_scope(root_name, raw_path, token, .write)!
	} else {
		a.resolve_fs_scope(root_name, raw_path, .write)!
	}
	b64 := pick_json_string(obj, ['data_b64', 'dataB64'])
	if b64 != '' {
		raw := base64.decode_strict(b64) or {
			return error('vulpi.plugins.adapters: invalid base64 in fs.append: ${err.msg()}')
		}
		scoped.append_bytes(rel, raw)!
	} else {
		content := pick_json_string(obj, ['content', 'text'])
		scoped.append(rel, content)!
	}
	return a.ok_result()
}

fn (a Adapters) handle_fs_watch(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_watch, msg)!
	obj := decode_json_object(msg.payload, command_fs_watch)!
	root_name := pick_json_string(obj, ['root'])
	raw_path := pick_json_string(obj, ['path'])
	channel_id := pick_json_string(obj, ['channel_id', 'channelId'])
	recursive := pick_json_bool(obj, ['recursive'], false)
	immediate := pick_json_bool(obj, ['immediate'], false)
	delay_ms := pick_json_int(obj, ['delay_ms', 'delayMs'], fs.default_watch_delay_ms)

	scoped, rel := a.resolve_fs_scope(root_name, raw_path, .read)!
	mut wm := a.fs_watch_manager()
	win := a.caller_window(msg)
	watch_id := wm.watch(win, scoped, rel, fs.WatchOptions{
		recursive: recursive
		immediate: immediate
		delay_ms:  delay_ms
	}, fn [a, channel_id] (ev fs.WatchEvent) {
		if channel_id == '' {
			return
		}
		payload := '{"watch_id":${json2.encode(ev.watch_id)},"kind":${json2.encode(fs.watch_event_kind_name(ev.kind))},"paths":${json2.encode(ev.paths)},"timestamp_ms":${ev.timestamp_ms}}'
		a.emit_channel_event(channel_id, .data, payload)
	})!
	return '{"watch_id":${json2.encode(watch_id)},"channel_id":${json2.encode(channel_id)}}'
}

fn (a Adapters) handle_fs_unwatch(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_unwatch, msg)!
	obj := decode_json_object(msg.payload, command_fs_unwatch)!
	watch_id := pick_json_string(obj, ['watch_id', 'watchId', 'id'])
	if watch_id == '' {
		return error('vulpi.plugins.adapters: fs.unwatch requires "watch_id"')
	}
	mut wm := a.fs_watch_manager()
	wm.unwatch(a.caller_window(msg), watch_id)!
	return '{"ok":true}'
}

fn (a Adapters) handle_fs_open(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_open, msg)!
	obj := decode_json_object(msg.payload, command_fs_open)!
	root_name := pick_json_string(obj, ['root'])
	raw_path := pick_json_string(obj, ['path'])
	token := pick_json_string(obj, ['token'])
	if raw_path == '' && token == '' {
		return error('vulpi.plugins.adapters: fs.open requires "path" or "token"')
	}
	opts := fs.OpenOptions{
		read:     pick_json_bool(obj, ['read'], true)
		write:    pick_json_bool(obj, ['write'], false)
		append:   pick_json_bool(obj, ['append'], false)
		create:   pick_json_bool(obj, ['create'], false)
		truncate: pick_json_bool(obj, ['truncate'], false)
	}
	wants_write := opts.write || opts.append
	scoped, rel := if token != '' {
		a.resolve_fs_token_scope(root_name, raw_path, token, if wants_write {
			.write
		} else {
			.read
		})!
	} else {
		a.resolve_fs_scope(root_name, raw_path, if wants_write { .write } else { .read })!
	}
	mut reg := a.fs_handle_registry()
	handle_id := reg.open(a.caller_window(msg), scoped, rel, opts)!
	return '{"handle_id":${json2.encode(handle_id)}}'
}

fn (a Adapters) handle_fs_handle_read(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_handle_read, msg)!
	obj := decode_json_object(msg.payload, command_fs_handle_read)!
	handle_id := pick_json_string(obj, ['handle_id', 'handleId', 'id'])
	max_bytes := pick_json_int(obj, ['max_bytes', 'maxBytes', 'length'], 65536)
	mut reg := a.fs_handle_registry()
	mut h := reg.get(a.caller_window(msg), handle_id)!
	data := h.read(max_bytes)!
	return '{"data_b64":${json2.encode(base64.encode(data))},"bytes_read":${data.len},"eof":${if data.len == 0 {
		'true'
	} else {
		'false'
	}}}'
}

fn (a Adapters) handle_fs_handle_write(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_handle_write, msg)!
	obj := decode_json_object(msg.payload, command_fs_handle_write)!
	handle_id := pick_json_string(obj, ['handle_id', 'handleId', 'id'])
	b64 := pick_json_string(obj, ['data_b64', 'dataB64'])
	raw := if b64 != '' {
		base64.decode_strict(b64) or {
			return error('vulpi.plugins.adapters: invalid base64 in fs.handle_write: ${err.msg()}')
		}
	} else {
		pick_json_string(obj, ['text', 'content']).bytes()
	}
	mut reg := a.fs_handle_registry()
	mut h := reg.get(a.caller_window(msg), handle_id)!
	written := h.write(raw)!
	return '{"bytes_written":${written}}'
}

fn (a Adapters) handle_fs_handle_seek(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_handle_seek, msg)!
	obj := decode_json_object(msg.payload, command_fs_handle_seek)!
	handle_id := pick_json_string(obj, ['handle_id', 'handleId', 'id'])
	offset := pick_json_i64(obj, ['offset'], 0)
	whence_str := pick_json_string(obj, ['whence', 'mode']).to_lower()
	whence := match whence_str {
		'', 'start', 'set' { fs.SeekWhence.start }
		'current', 'cur' { fs.SeekWhence.current }
		'end' { fs.SeekWhence.end }
		else { return error('vulpi.plugins.adapters: invalid seek whence "${whence_str}"') }
	}
	mut reg := a.fs_handle_registry()
	mut h := reg.get(a.caller_window(msg), handle_id)!
	pos := h.seek(offset, whence)!
	return '{"position":${pos}}'
}

fn (a Adapters) handle_fs_handle_stat(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_handle_stat, msg)!
	obj := decode_json_object(msg.payload, command_fs_handle_stat)!
	handle_id := pick_json_string(obj, ['handle_id', 'handleId', 'id'])
	mut reg := a.fs_handle_registry()
	mut h := reg.get(a.caller_window(msg), handle_id)!
	st := h.stat()!
	return json2.encode(st)
}

fn (a Adapters) handle_fs_handle_truncate(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_handle_truncate, msg)!
	obj := decode_json_object(msg.payload, command_fs_handle_truncate)!
	handle_id := pick_json_string(obj, ['handle_id', 'handleId', 'id'])
	size := pick_json_i64(obj, ['size', 'len'], 0)
	if size < 0 {
		return error('vulpi.plugins.adapters: fs.handle_truncate size must be >= 0')
	}
	mut reg := a.fs_handle_registry()
	mut h := reg.get(a.caller_window(msg), handle_id)!
	h.truncate(u64(size))!
	return '{"ok":true}'
}

fn (a Adapters) handle_fs_handle_close(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_handle_close, msg)!
	obj := decode_json_object(msg.payload, command_fs_handle_close)!
	handle_id := pick_json_string(obj, ['handle_id', 'handleId', 'id'])
	mut reg := a.fs_handle_registry()
	reg.close(a.caller_window(msg), handle_id)!
	return '{"ok":true}'
}

fn (a Adapters) handle_fs_read_lines(msg ipc.Message) !string {
	a.require_capability_msg(command_fs_read_lines, msg)!
	obj := decode_json_object(msg.payload, command_fs_read_lines)!
	root_name := pick_json_string(obj, ['root'])
	raw_path := pick_json_string(obj, ['path'])
	token := pick_json_string(obj, ['token'])
	if raw_path == '' && token == '' {
		return error('vulpi.plugins.adapters: fs.read_lines requires "path" or "token"')
	}
	scoped, rel := if token != '' {
		a.resolve_fs_token_scope(root_name, raw_path, token, .read)!
	} else {
		a.resolve_fs_scope(root_name, raw_path, .read)!
	}
	max_line_bytes := pick_json_int(obj, ['max_line_bytes', 'maxLineBytes'], fs.default_max_line_bytes)
	max_lines := pick_json_int(obj, ['max_lines', 'maxLines'], 0)
	channel_id := pick_json_string(obj, ['channel_id', 'channelId'])

	if channel_id != '' {
		mut idx := u64(0)
		idx_ptr := &idx
		total := scoped.read_lines_stream(rel, max_line_bytes, fn [a, channel_id, max_lines, idx_ptr] (line string) !bool {
			cur := unsafe { *idx_ptr }
			if max_lines > 0 && cur >= u64(max_lines) {
				return false
			}
			a.emit_channel_event(channel_id, .data, '{"kind":"line","index":${cur},"line":${json2.encode(line)}}')
			unsafe {
				*idx_ptr = cur + 1
			}
			return true
		})!
		a.emit_channel_event(channel_id, .end, '{"kind":"done","total_lines":${total}}')
		return '{"total_lines":${total},"channel_id":${json2.encode(channel_id)}}'
	}

	eff_cap := if max_lines > 0 { max_lines } else { 10000 }
	mut lines := []string{}
	mut truncated := false
	lines_ptr := &lines
	trunc_ptr := &truncated
	_ = scoped.read_lines_stream(rel, max_line_bytes, fn [eff_cap, lines_ptr, trunc_ptr] (line string) !bool {
		unsafe {
			if (*lines_ptr).len >= eff_cap {
				*trunc_ptr = true
				return false
			}
			(*lines_ptr) << line
		}
		return true
	})!
	return '{"lines":${json2.encode(lines)},"truncated":${if truncated { 'true' } else { 'false' }}}'
}

// --- JSON Store handlers (#276) ---

fn (a Adapters) require_store_name(obj map[string]json2.Any, caller string) !string {
	name := pick_json_string(obj, ['name', 'store'])
	if name == '' {
		return error('vulpi.plugins.adapters: ${caller} requires "name"')
	}
	return name
}

fn (a Adapters) handle_store_load(msg ipc.Message) !string {
	a.require_capability_msg(command_store_load, msg)!
	obj := decode_json_object(msg.payload, command_store_load)!
	name := a.require_store_name(obj, command_store_load)!
	auto_save := pick_json_bool(obj, ['auto_save', 'autoSave'], true)
	delay_ms := pick_json_int(obj, ['auto_save_delay_ms', 'autoSaveDelayMs'], storage.default_autosave_delay_ms)
	corrupt_str := pick_json_string(obj, ['corrupt_policy', 'corruptPolicy']).to_lower()
	corrupt_policy := match corrupt_str {
		'', 'error', 'error_out' { storage.CorruptPolicy.error_out }
		'defaults', 'use_defaults' { storage.CorruptPolicy.use_defaults }
		else { return error('vulpi.plugins.adapters: invalid corrupt_policy "${corrupt_str}"') }
	}
	mut defs := map[string]json2.Any{}
	if d_any := obj['defaults'] {
		if d_any !is map[string]json2.Any {
			return error('vulpi.plugins.adapters: store.load "defaults" must be a JSON object')
		}
		defs = d_any.as_map()
	}
	mut mgr := a.json_store_manager()!
	mut st := mgr.load(name, storage.JsonStoreOptions{
		defaults:           defs
		auto_save:          auto_save
		auto_save_delay_ms: delay_ms
		corrupt_policy:     corrupt_policy
	})!
	return '{"name":${json2.encode(st.name)},"length":${st.length()},"loaded":true,"corrupt_recovered":${if st.was_corrupt_recovered() {
		'true'
	} else {
		'false'
	}}}'
}

fn (a Adapters) handle_store_get(msg ipc.Message) !string {
	a.require_capability_msg(command_store_get, msg)!
	obj := decode_json_object(msg.payload, command_store_get)!
	name := a.require_store_name(obj, command_store_get)!
	key := pick_json_string(obj, ['key'])
	if key == '' {
		return error('vulpi.plugins.adapters: store.get requires "key"')
	}
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	if raw := st.get_json(key) {
		return '{"found":true,"value":${raw}}'
	}
	return '{"found":false,"value":null}'
}

fn (a Adapters) handle_store_set(msg ipc.Message) !string {
	a.require_capability_msg(command_store_set, msg)!
	obj := decode_json_object(msg.payload, command_store_set)!
	name := a.require_store_name(obj, command_store_set)!
	key := pick_json_string(obj, ['key'])
	if key == '' {
		return error('vulpi.plugins.adapters: store.set requires "key"')
	}
	val := obj['value'] or {
		return error('vulpi.plugins.adapters: store.set requires "value"')
	}
	raw_val := storage.encode_any_canonical(val)
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	st.set_json(key, raw_val, a.caller_window(msg))!
	return '{"ok":true}'
}

fn (a Adapters) handle_store_delete(msg ipc.Message) !string {
	a.require_capability_msg(command_store_delete, msg)!
	obj := decode_json_object(msg.payload, command_store_delete)!
	name := a.require_store_name(obj, command_store_delete)!
	key := pick_json_string(obj, ['key'])
	if key == '' {
		return error('vulpi.plugins.adapters: store.delete requires "key"')
	}
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	deleted := st.delete_with_source(key, a.caller_window(msg))!
	return '{"deleted":${if deleted { 'true' } else { 'false' }}}'
}

fn (a Adapters) handle_store_has(msg ipc.Message) !string {
	a.require_capability_msg(command_store_has, msg)!
	obj := decode_json_object(msg.payload, command_store_has)!
	name := a.require_store_name(obj, command_store_has)!
	key := pick_json_string(obj, ['key'])
	if key == '' {
		return error('vulpi.plugins.adapters: store.has requires "key"')
	}
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	return '{"has":${if st.has(key) { 'true' } else { 'false' }}}'
}

fn (a Adapters) handle_store_keys(msg ipc.Message) !string {
	a.require_capability_msg(command_store_keys, msg)!
	obj := decode_json_object(msg.payload, command_store_keys)!
	name := a.require_store_name(obj, command_store_keys)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	return json2.encode(st.keys())
}

fn (a Adapters) handle_store_values(msg ipc.Message) !string {
	a.require_capability_msg(command_store_values, msg)!
	obj := decode_json_object(msg.payload, command_store_values)!
	name := a.require_store_name(obj, command_store_values)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	vals := st.values_json()
	return '[${vals.join(',')}]'
}

fn (a Adapters) handle_store_entries(msg ipc.Message) !string {
	a.require_capability_msg(command_store_entries, msg)!
	obj := decode_json_object(msg.payload, command_store_entries)!
	name := a.require_store_name(obj, command_store_entries)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	entries := st.entries_json()
	mut sb := strings.new_builder(entries.len * 32 + 4)
	sb.write_u8(`[`)
	for i, e in entries {
		if i > 0 {
			sb.write_u8(`,`)
		}
		sb.write_string('[${json2.encode(e.key)},${e.value_json}]')
	}
	sb.write_u8(`]`)
	return sb.str()
}

fn (a Adapters) handle_store_length(msg ipc.Message) !string {
	a.require_capability_msg(command_store_length, msg)!
	obj := decode_json_object(msg.payload, command_store_length)!
	name := a.require_store_name(obj, command_store_length)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	return '{"length":${st.length()}}'
}

fn (a Adapters) handle_store_clear(msg ipc.Message) !string {
	a.require_capability_msg(command_store_clear, msg)!
	obj := decode_json_object(msg.payload, command_store_clear)!
	name := a.require_store_name(obj, command_store_clear)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	st.clear_with_source(a.caller_window(msg))!
	return '{"ok":true}'
}

fn (a Adapters) handle_store_reset(msg ipc.Message) !string {
	a.require_capability_msg(command_store_reset, msg)!
	obj := decode_json_object(msg.payload, command_store_reset)!
	name := a.require_store_name(obj, command_store_reset)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	st.reset_with_source(a.caller_window(msg))!
	return '{"ok":true}'
}

fn (a Adapters) handle_store_save(msg ipc.Message) !string {
	a.require_capability_msg(command_store_save, msg)!
	obj := decode_json_object(msg.payload, command_store_save)!
	name := a.require_store_name(obj, command_store_save)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	st.save()!
	return '{"ok":true}'
}

fn (a Adapters) handle_store_reload(msg ipc.Message) !string {
	a.require_capability_msg(command_store_reload, msg)!
	obj := decode_json_object(msg.payload, command_store_reload)!
	name := a.require_store_name(obj, command_store_reload)!
	mut mgr := a.json_store_manager()!
	mut st := mgr.get_store(name)!
	st.reload()!
	return '{"ok":true,"length":${st.length()}}'
}

// --- Clipboard handlers (#279) ---

fn (a Adapters) handle_clipboard_read_html(msg ipc.Message) !string {
	a.require_capability_msg(command_clipboard_read_html, msg)!
	mut mgr := a.clipboard_manager()
	got := mgr.read_html()!
	return '{"has_html":${if got.has_html { 'true' } else { 'false' }},"html":${json2.encode(got.html)}}'
}

fn (a Adapters) handle_clipboard_write_html(msg ipc.Message) !string {
	a.require_capability_msg(command_clipboard_write_html, msg)!
	obj := decode_json_object(msg.payload, command_clipboard_write_html)!
	html := pick_json_string(obj, ['html'])
	if 'html' !in obj {
		return error('vulpi.plugins.adapters: clipboard.write_html requires "html"')
	}
	alt_text := pick_json_string(obj, ['alt_text', 'altText', 'text'])
	mut mgr := a.clipboard_manager()
	mgr.write_html(html, alt_text)!
	return '{"ok":true}'
}

fn (a Adapters) handle_clipboard_read_image(msg ipc.Message) !string {
	a.require_capability_msg(command_clipboard_read_image, msg)!
	mut mgr := a.clipboard_manager()
	img := mgr.read_image()!
	if !img.has_image {
		return '{"has_image":false,"width":0,"height":0,"png_b64":"","size":0}'
	}
	return '{"has_image":true,"width":${img.width},"height":${img.height},"png_b64":${json2.encode(base64.encode(img.png))},"size":${img.png.len}}'
}

fn (a Adapters) handle_clipboard_write_image(msg ipc.Message) !string {
	a.require_capability_msg(command_clipboard_write_image, msg)!
	obj := decode_json_object(msg.payload, command_clipboard_write_image)!
	png_b64 := pick_json_string(obj, ['png_b64', 'pngB64'])
	rgba_b64 := pick_json_string(obj, ['rgba_b64', 'rgbaB64'])
	width := pick_json_int(obj, ['width'], 0)
	height := pick_json_int(obj, ['height'], 0)

	mut mgr := a.clipboard_manager()
	if png_b64 != '' {
		png := base64.decode_strict(png_b64) or {
			return error('vulpi.plugins.adapters: invalid png_b64 in clipboard.write_image')
		}
		mgr.write_image(clipboard_plugin.ClipboardImage{
			has_image: true
			png:       png
		})!
		return '{"ok":true}'
	}
	if rgba_b64 != '' {
		// Check dimensions BEFORE decoding base64 pixel payload!
		clipboard_plugin.validate_image_dimensions(width, height)!
		rgba := base64.decode_strict(rgba_b64) or {
			return error('vulpi.plugins.adapters: invalid rgba_b64 in clipboard.write_image')
		}
		mgr.write_image(clipboard_plugin.ClipboardImage{
			has_image: true
			width:     width
			height:    height
			rgba:      rgba
		})!
		return '{"ok":true}'
	}
	return error('vulpi.plugins.adapters: clipboard.write_image requires "png_b64" or "rgba_b64"')
}

fn (a Adapters) handle_clipboard_clear(msg ipc.Message) !string {
	a.require_capability_msg(command_clipboard_clear, msg)!
	mut mgr := a.clipboard_manager()
	mgr.clear()!
	return '{"ok":true}'
}

// wave4_track2_command_specs returns canonical `ipc.CommandSpec` descriptors
// for all 37 Wave 4 Track 2 commands.
pub fn wave4_track2_command_specs() []ipc.CommandSpec {
	return [
		// SQL (#273)
		ipc.CommandSpec{
			command:          command_sql_query
			description:      'Execute a host-declared named SQL read query with typed parameters and return typed rows.'
			capability:       command_sql_query
			payload_format:   'json'
			input_type_name:  'SqlQueryInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'db', kind: .string_type },
				ipc.FieldSpec{ name: 'statement', kind: .string_type },
				ipc.FieldSpec{ name: 'params', kind: .array_type, required: false },
			]
			output_type_name: 'SqlQueryResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'columns', kind: .array_type },
				ipc.FieldSpec{ name: 'rows', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:          command_sql_execute
			description:      'Execute a host-declared named SQL write statement with typed parameters.'
			capability:       command_sql_execute
			payload_format:   'json'
			input_type_name:  'SqlExecuteInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'db', kind: .string_type },
				ipc.FieldSpec{ name: 'statement', kind: .string_type },
				ipc.FieldSpec{ name: 'params', kind: .array_type, required: false },
			]
			output_type_name: 'SqlExecuteResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'rows_affected', kind: .int_type },
				ipc.FieldSpec{ name: 'last_insert_rowid', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:         command_sql_list_statements
			description:     'List named SQL statements permitted for the calling window.'
			capability:      command_sql_list_statements
			payload_format:  'json'
			input_type_name: 'SqlListStatementsInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'db', kind: .string_type, required: false },
			]
			output_kind:     .array_type
		},
		ipc.CommandSpec{
			command:         command_sql_migrations
			description:     'Return applied schema migration records for a permitted SQL database.'
			capability:      command_sql_migrations
			payload_format:  'json'
			input_type_name: 'SqlMigrationsInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'db', kind: .string_type },
			]
			output_kind:     .array_type
		},
		// WebSocket & Upload (#274)
		ipc.CommandSpec{
			command:          command_websocket_connect
			description:      'Connect a native WebSocket client reusing HTTP URL scope, SSRF, proxy, and TLS rules.'
			capability:       command_websocket_connect
			payload_format:   'json'
			input_type_name:  'WebSocketConnectInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'headers', kind: .object_type, required: false },
				ipc.FieldSpec{ name: 'protocols', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'proxy_url', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
			]
			output_type_name: 'WebSocketConnectResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'protocol', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_websocket_send
			description:      'Send a text, binary, ping, or pong frame over an active native WebSocket connection.'
			capability:       command_websocket_send
			payload_format:   'json'
			input_type_name:  'WebSocketSendInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'kind', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'text', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type, required: false },
			]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_websocket_close
			description:      'Close an active native WebSocket connection.'
			capability:       command_websocket_close
			payload_format:   'json'
			input_type_name:  'WebSocketCloseInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'code', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'reason', kind: .string_type, required: false },
			]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_http_upload
			description:      'Stream a granted local file directly to an allowlisted HTTP endpoint with bounded memory and progress events.'
			capability:       command_http_upload
			payload_format:   'json'
			input_type_name:  'HttpUploadInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'token', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'method', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
			]
			output_type_name: 'HttpUploadResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'status_code', kind: .int_type },
				ipc.FieldSpec{ name: 'bytes_sent', kind: .int_type },
				ipc.FieldSpec{ name: 'total_bytes', kind: .int_type },
				ipc.FieldSpec{ name: 'body', kind: .string_type },
			]
		},
		// FS (#275)
		ipc.CommandSpec{
			command:         command_fs_append
			description:     'Append UTF-8 text or base64 bytes to a scoped file.'
			capability:      command_fs_append
			payload_format:  'json'
			input_type_name: 'FsAppendInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'token', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'content', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type, required: false },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          command_fs_watch
			description:      'Watch a scoped file or directory for create, modify, rename, and delete events.'
			capability:       command_fs_watch
			payload_format:   'json'
			input_type_name:  'FsWatchInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'recursive', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'delay_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'immediate', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
			]
			output_type_name: 'FsWatchResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'watch_id', kind: .string_type },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_fs_unwatch
			description:      'Stop an active filesystem watch owned by the calling window.'
			capability:       command_fs_unwatch
			payload_format:   'json'
			input_type_name:  'FsUnwatchInput'
			input_fields:     [ipc.FieldSpec{ name: 'watch_id', kind: .string_type }]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_fs_open
			description:      'Open a per-window scoped file handle for incremental read/write/seek/stat/truncate.'
			capability:       command_fs_open
			payload_format:   'json'
			input_type_name:  'FsOpenInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'token', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'read', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'write', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'append', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'create', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'truncate', kind: .bool_type, required: false },
			]
			output_type_name: 'FsOpenResult'
			output_fields:    [ipc.FieldSpec{ name: 'handle_id', kind: .string_type }]
		},
		ipc.CommandSpec{
			command:          command_fs_handle_read
			description:      'Read up to max_bytes from an open per-window file handle.'
			capability:       command_fs_handle_read
			payload_format:   'json'
			input_type_name:  'FsHandleReadInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'handle_id', kind: .string_type },
				ipc.FieldSpec{ name: 'max_bytes', kind: .int_type, required: false },
			]
			output_type_name: 'FsHandleReadResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type },
				ipc.FieldSpec{ name: 'bytes_read', kind: .int_type },
				ipc.FieldSpec{ name: 'eof', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_fs_handle_write
			description:      'Write bytes or text to an open per-window file handle.'
			capability:       command_fs_handle_write
			payload_format:   'json'
			input_type_name:  'FsHandleWriteInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'handle_id', kind: .string_type },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'text', kind: .string_type, required: false },
			]
			output_type_name: 'FsHandleWriteResult'
			output_fields:    [ipc.FieldSpec{ name: 'bytes_written', kind: .int_type }]
		},
		ipc.CommandSpec{
			command:          command_fs_handle_seek
			description:      'Seek an open per-window file handle and return the new byte offset.'
			capability:       command_fs_handle_seek
			payload_format:   'json'
			input_type_name:  'FsHandleSeekInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'handle_id', kind: .string_type },
				ipc.FieldSpec{ name: 'offset', kind: .int_type },
				ipc.FieldSpec{ name: 'whence', kind: .string_type, required: false },
			]
			output_type_name: 'FsHandleSeekResult'
			output_fields:    [ipc.FieldSpec{ name: 'position', kind: .int_type }]
		},
		ipc.CommandSpec{
			command:         command_fs_handle_stat
			description:     'Inspect metadata for an open per-window file handle.'
			capability:      command_fs_handle_stat
			payload_format:  'json'
			input_type_name: 'FsHandleIdInput'
			input_fields:    [ipc.FieldSpec{ name: 'handle_id', kind: .string_type }]
			output_kind:     .object_type
		},
		ipc.CommandSpec{
			command:          command_fs_handle_truncate
			description:      'Truncate or extend an open per-window writable file handle to size bytes.'
			capability:       command_fs_handle_truncate
			payload_format:   'json'
			input_type_name:  'FsHandleTruncateInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'handle_id', kind: .string_type },
				ipc.FieldSpec{ name: 'size', kind: .int_type },
			]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_fs_handle_close
			description:      'Close an open per-window file handle.'
			capability:       command_fs_handle_close
			payload_format:   'json'
			input_type_name:  'FsHandleIdInput'
			input_fields:     [ipc.FieldSpec{ name: 'handle_id', kind: .string_type }]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:         command_fs_read_lines
			description:     'Stream UTF-8 lines from a scoped text file over an IPC channel or bounded response.'
			capability:      command_fs_read_lines
			payload_format:  'json'
			input_type_name: 'FsReadLinesInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'token', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'max_line_bytes', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_lines', kind: .int_type, required: false },
			]
			output_kind:     .object_type
		},
		// JSON Store (#276)
		ipc.CommandSpec{
			command:         command_store_load
			description:     'Load or initialize a named typed JSON store with defaults, debounced autosave, and corruption policy.'
			capability:      command_store_load
			payload_format:  'json'
			input_type_name: 'StoreLoadInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'defaults', kind: .object_type, required: false },
				ipc.FieldSpec{ name: 'auto_save', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'auto_save_delay_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'corrupt_policy', kind: .string_type, required: false },
			]
			output_kind:     .object_type
		},
		ipc.CommandSpec{
			command:         command_store_get
			description:     'Read a typed JSON value from a named store.'
			capability:      command_store_get
			payload_format:  'json'
			input_type_name: 'StoreKeyInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'key', kind: .string_type },
			]
			output_kind:     .object_type
		},
		ipc.CommandSpec{
			command:          command_store_set
			description:      'Set a typed JSON value in a named store and emit cross-window change events.'
			capability:       command_store_set
			payload_format:   'json'
			input_type_name:  'StoreSetInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'key', kind: .string_type },
				ipc.FieldSpec{ name: 'value', kind: .object_type },
			]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_store_delete
			description:      'Delete a key from a named JSON store.'
			capability:       command_store_delete
			payload_format:   'json'
			input_type_name:  'StoreKeyInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'key', kind: .string_type },
			]
			output_type_name: 'StoreDeleteResult'
			output_fields:    [ipc.FieldSpec{ name: 'deleted', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_store_has
			description:      'Check whether a key exists in a named JSON store.'
			capability:       command_store_has
			payload_format:   'json'
			input_type_name:  'StoreKeyInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'key', kind: .string_type },
			]
			output_type_name: 'StoreHasResult'
			output_fields:    [ipc.FieldSpec{ name: 'has', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:         command_store_keys
			description:     'Return sorted keys of a named JSON store.'
			capability:      command_store_keys
			payload_format:  'json'
			input_type_name: 'StoreNameInput'
			input_fields:    [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_kind:     .array_type
		},
		ipc.CommandSpec{
			command:         command_store_values
			description:     'Return typed values of a named JSON store.'
			capability:      command_store_values
			payload_format:  'json'
			input_type_name: 'StoreNameInput'
			input_fields:    [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_kind:     .array_type
		},
		ipc.CommandSpec{
			command:         command_store_entries
			description:     'Return [key, value] entries of a named JSON store.'
			capability:      command_store_entries
			payload_format:  'json'
			input_type_name: 'StoreNameInput'
			input_fields:    [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_kind:     .array_type
		},
		ipc.CommandSpec{
			command:          command_store_length
			description:      'Return the number of entries in a named JSON store.'
			capability:       command_store_length
			payload_format:   'json'
			input_type_name:  'StoreNameInput'
			input_fields:     [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_type_name: 'StoreLengthResult'
			output_fields:    [ipc.FieldSpec{ name: 'length', kind: .int_type }]
		},
		ipc.CommandSpec{
			command:          command_store_clear
			description:      'Remove all entries from a named JSON store.'
			capability:       command_store_clear
			payload_format:   'json'
			input_type_name:  'StoreNameInput'
			input_fields:     [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_store_reset
			description:      'Reset a named JSON store back to its declared defaults.'
			capability:       command_store_reset
			payload_format:   'json'
			input_type_name:  'StoreNameInput'
			input_fields:     [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_store_save
			description:      'Immediately persist a named JSON store atomically to disk.'
			capability:       command_store_save
			payload_format:   'json'
			input_type_name:  'StoreNameInput'
			input_fields:     [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_store_reload
			description:      'Reload a named JSON store from disk.'
			capability:       command_store_reload
			payload_format:   'json'
			input_type_name:  'StoreNameInput'
			input_fields:     [ipc.FieldSpec{ name: 'name', kind: .string_type }]
			output_type_name: 'StoreReloadResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'ok', kind: .bool_type },
				ipc.FieldSpec{ name: 'length', kind: .int_type },
			]
		},
		// Clipboard (#279)
		ipc.CommandSpec{
			command:          command_clipboard_read_html
			description:      'Read HTML content from the OS clipboard (separate read capability).'
			capability:       command_clipboard_read_html
			payload_format:   'empty'
			output_type_name: 'ClipboardHtmlPayload'
			output_fields:    [
				ipc.FieldSpec{ name: 'has_html', kind: .bool_type },
				ipc.FieldSpec{ name: 'html', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_clipboard_write_html
			description:      'Write HTML content together with a plain-text fallback to the OS clipboard.'
			capability:       command_clipboard_write_html
			payload_format:   'json'
			input_type_name:  'ClipboardWriteHtmlInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'html', kind: .string_type },
				ipc.FieldSpec{ name: 'alt_text', kind: .string_type, required: false },
			]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_clipboard_read_image
			description:      'Read a bounds-checked PNG image from the OS clipboard.'
			capability:       command_clipboard_read_image
			payload_format:   'empty'
			output_type_name: 'ClipboardImagePayload'
			output_fields:    [
				ipc.FieldSpec{ name: 'has_image', kind: .bool_type },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'png_b64', kind: .string_type },
				ipc.FieldSpec{ name: 'size', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:          command_clipboard_write_image
			description:      'Write a bounds-checked PNG or RGBA image to the OS clipboard.'
			capability:       command_clipboard_write_image
			payload_format:   'json'
			input_type_name:  'ClipboardWriteImageInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'png_b64', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'rgba_b64', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'height', kind: .int_type, required: false },
			]
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
		ipc.CommandSpec{
			command:          command_clipboard_clear
			description:      'Clear all contents from the OS clipboard.'
			capability:       command_clipboard_clear
			payload_format:   'empty'
			output_type_name: 'OkResult'
			output_fields:    [ipc.FieldSpec{ name: 'ok', kind: .bool_type }]
		},
	]
}
