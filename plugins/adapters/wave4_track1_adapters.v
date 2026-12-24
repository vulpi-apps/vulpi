// Capability-gated IPC adapters for Wave 4 Track 1 (`#262`-`#265`, `#271`):
//   - Custom title bars & dragging (`#262`): `window.start_dragging`,
//     `window.start_resize_dragging`, `window.set_title_bar_style`,
//     `window.set_hidden_title`, `window.set_traffic_light_position`
//   - Window events & theme API (`#263`): `window.theme`, `window.set_theme`,
//     `window.set_close_handler`, `window.respond_close_request`
//   - Taskbar & dock integration (`#264`): `window.set_progress_bar`,
//     `window.set_badge_count`, `window.set_badge_label`,
//     `window.set_overlay_icon`, `window.request_user_attention`,
//     `window.set_skip_taskbar`
//   - Advanced window attributes (`#265`): `window.set_effects`,
//     `window.set_content_protected`, `window.set_background_color`,
//     `window.set_cursor_icon`, `window.set_cursor_visible`,
//     `window.set_cursor_position`, `window.set_cursor_grab`,
//     `window.set_ignore_cursor_events`, `window.set_visible_on_all_workspaces`,
//     `window.set_shadow`, `window.set_simple_fullscreen`
//   - Runtime wiring (`#271`): `global_shortcut.register`,
//     `global_shortcut.unregister`, `global_shortcut.unregister_all`,
//     `global_shortcut.is_registered`, `global_shortcut.list`,
//     `autostart.is_enabled`, `autostart.state`, `autostart.enable`,
//     `autostart.disable`, `window_state.save`, `window_state.restore`,
//     `window_state.get`, `window_state.clear`, `positioner.move_window`
module adapters

import encoding.base64
import json2
import vulpi.ipc
import vulpi.plugins.autostart
import vulpi.plugins.hosts
import vulpi.plugins.shortcuts
import vulpi.plugins.window_state

// #262: custom title bars & dragging commands.
pub const command_window_start_dragging = 'window.start_dragging'
// command_window_start_resize_dragging is the capability and IPC command name for `window.start_resize_dragging`.
pub const command_window_start_resize_dragging = 'window.start_resize_dragging'
// command_window_set_title_bar_style is the capability and IPC command name for `window.set_title_bar_style`.
pub const command_window_set_title_bar_style = 'window.set_title_bar_style'
// command_window_set_hidden_title is the capability and IPC command name for `window.set_hidden_title`.
pub const command_window_set_hidden_title = 'window.set_hidden_title'
// command_window_set_traffic_light_position is the capability and IPC command name for `window.set_traffic_light_position`.
pub const command_window_set_traffic_light_position = 'window.set_traffic_light_position'

// #263: theme API & close-requested veto handshake commands.
pub const command_window_theme = 'window.theme'
// command_window_set_theme is the capability and IPC command name for `window.set_theme`.
pub const command_window_set_theme = 'window.set_theme'
// command_window_set_close_handler is the capability and IPC command name for `window.set_close_handler`.
pub const command_window_set_close_handler = 'window.set_close_handler'
// command_window_respond_close_request is the capability and IPC command name for `window.respond_close_request`.
pub const command_window_respond_close_request = 'window.respond_close_request'

// #264: taskbar and dock integration commands.
pub const command_window_set_progress_bar = 'window.set_progress_bar'
// command_window_set_badge_count is the capability and IPC command name for `window.set_badge_count`.
pub const command_window_set_badge_count = 'window.set_badge_count'
// command_window_set_badge_label is the capability and IPC command name for `window.set_badge_label`.
pub const command_window_set_badge_label = 'window.set_badge_label'
// command_window_set_overlay_icon is the capability and IPC command name for `window.set_overlay_icon`.
pub const command_window_set_overlay_icon = 'window.set_overlay_icon'
// command_window_request_user_attention is the capability and IPC command name for `window.request_user_attention`.
pub const command_window_request_user_attention = 'window.request_user_attention'
// command_window_set_skip_taskbar is the capability and IPC command name for `window.set_skip_taskbar`.
pub const command_window_set_skip_taskbar = 'window.set_skip_taskbar'

// #265: advanced window attributes commands.
pub const command_window_set_effects = 'window.set_effects'
// command_window_set_content_protected is the capability and IPC command name for `window.set_content_protected`.
pub const command_window_set_content_protected = 'window.set_content_protected'
// command_window_set_background_color is the capability and IPC command name for `window.set_background_color`.
pub const command_window_set_background_color = 'window.set_background_color'
// command_window_set_cursor_icon is the capability and IPC command name for `window.set_cursor_icon`.
pub const command_window_set_cursor_icon = 'window.set_cursor_icon'
// command_window_set_cursor_visible is the capability and IPC command name for `window.set_cursor_visible`.
pub const command_window_set_cursor_visible = 'window.set_cursor_visible'
// command_window_set_cursor_position is the capability and IPC command name for `window.set_cursor_position`.
pub const command_window_set_cursor_position = 'window.set_cursor_position'
// command_window_set_cursor_grab is the capability and IPC command name for `window.set_cursor_grab`.
pub const command_window_set_cursor_grab = 'window.set_cursor_grab'
// command_window_set_ignore_cursor_events is the capability and IPC command name for `window.set_ignore_cursor_events`.
pub const command_window_set_ignore_cursor_events = 'window.set_ignore_cursor_events'
// command_window_set_visible_on_all_workspaces is the capability and IPC command name for `window.set_visible_on_all_workspaces`.
pub const command_window_set_visible_on_all_workspaces = 'window.set_visible_on_all_workspaces'
// command_window_set_shadow is the capability and IPC command name for `window.set_shadow`.
pub const command_window_set_shadow = 'window.set_shadow'
// command_window_set_simple_fullscreen is the capability and IPC command name for `window.set_simple_fullscreen`.
pub const command_window_set_simple_fullscreen = 'window.set_simple_fullscreen'

// #271: global shortcuts, autostart, window state, and positioner commands.
pub const command_global_shortcut_register = 'global_shortcut.register'
// command_global_shortcut_unregister is the capability and IPC command name for `global_shortcut.unregister`.
pub const command_global_shortcut_unregister = 'global_shortcut.unregister'
// command_global_shortcut_unregister_all is the capability and IPC command name for `global_shortcut.unregister_all`.
pub const command_global_shortcut_unregister_all = 'global_shortcut.unregister_all'
// command_global_shortcut_is_registered is the capability and IPC command name for `global_shortcut.is_registered`.
pub const command_global_shortcut_is_registered = 'global_shortcut.is_registered'
// command_global_shortcut_list is the capability and IPC command name for `global_shortcut.list`.
pub const command_global_shortcut_list = 'global_shortcut.list'
// command_autostart_is_enabled is the capability and IPC command name for `autostart.is_enabled`.
pub const command_autostart_is_enabled = 'autostart.is_enabled'
// command_autostart_state is the capability and IPC command name for `autostart.state`.
pub const command_autostart_state = 'autostart.state'
// command_autostart_enable is the capability and IPC command name for `autostart.enable`.
pub const command_autostart_enable = 'autostart.enable'
// command_autostart_disable is the capability and IPC command name for `autostart.disable`.
pub const command_autostart_disable = 'autostart.disable'
// command_window_state_save is the capability and IPC command name for `window_state.save`.
pub const command_window_state_save = 'window_state.save'
// command_window_state_restore is the capability and IPC command name for `window_state.restore`.
pub const command_window_state_restore = 'window_state.restore'
// command_window_state_get is the capability and IPC command name for `window_state.get`.
pub const command_window_state_get = 'window_state.get'
// command_window_state_clear is the capability and IPC command name for `window_state.clear`.
pub const command_window_state_clear = 'window_state.clear'
// command_positioner_move_window is the capability and IPC command name for `positioner.move_window`.
pub const command_positioner_move_window = 'positioner.move_window'

// Wave4Track1State holds optional runtime hosts and plugin managers for Wave 4 Track 1.
@[heap]
pub struct Wave4Track1State {
mut:
	polish_host      ?hosts.WindowPolishHost
	positioner_host  ?hosts.PositionerHost
	state_host       ?hosts.WindowStateHost
	shortcut_host    ?hosts.GlobalShortcutHost
	autostart_host   ?hosts.AutostartHost
	shortcuts_mgr    &shortcuts.Manager = unsafe { nil }
	shortcuts_wired  bool
	autostart_mgr    &autostart.Manager  = unsafe { nil }
	window_state_mgr &window_state.Store = unsafe { nil }
}

fn (a Adapters) w4_state() &Wave4Track1State {
	mut st := a.state
	st.mu.lock()
	if isnil(st.wave4_t1) {
		st.wave4_t1 = &Wave4Track1State{}
	}
	w4 := st.wave4_t1
	st.mu.unlock()
	return w4
}

// set_window_polish_host attaches a runtime `hosts.WindowPolishHost`.
pub fn (a Adapters) set_window_polish_host(host hosts.WindowPolishHost) {
	mut w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	w4.polish_host = host
	st.mu.unlock()
}

// set_positioner_host attaches a runtime `hosts.PositionerHost`.
pub fn (a Adapters) set_positioner_host(host hosts.PositionerHost) {
	mut w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	w4.positioner_host = host
	st.mu.unlock()
}

// set_window_state_host attaches a runtime `hosts.WindowStateHost`.
pub fn (a Adapters) set_window_state_host(host hosts.WindowStateHost) {
	mut w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	w4.state_host = host
	st.mu.unlock()
}

// set_global_shortcut_host attaches a runtime `hosts.GlobalShortcutHost`.
pub fn (a Adapters) set_global_shortcut_host(host hosts.GlobalShortcutHost) {
	mut w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	w4.shortcut_host = host
	if !isnil(w4.shortcuts_mgr) {
		w4.shortcuts_mgr.set_host(host)
	}
	st.mu.unlock()
}

// set_autostart_host attaches a runtime `hosts.AutostartHost`.
pub fn (a Adapters) set_autostart_host(host hosts.AutostartHost) {
	mut w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	w4.autostart_host = host
	if !isnil(w4.autostart_mgr) {
		w4.autostart_mgr.set_host(host)
	}
	st.mu.unlock()
}

// shortcuts_manager returns the active `shortcuts.Manager`, lazily initialized
// and wired to emit `global_shortcut:triggered` events onto the page event bus
// and native window forwarder.
pub fn (a Adapters) shortcuts_manager() &shortcuts.Manager {
	mut w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	if isnil(w4.shortcuts_mgr) {
		w4.shortcuts_mgr = shortcuts.new_manager()
		if h := w4.shortcut_host {
			w4.shortcuts_mgr.set_host(h)
		}
	}
	mut mgr := w4.shortcuts_mgr
	already_wired := w4.shortcuts_wired
	w4.shortcuts_wired = true
	st.mu.unlock()

	if !already_wired {
		mgr.on_trigger(fn [a] (ev shortcuts.ShortcutEvent) {
			payload := json2.encode(ev)
			mut bus := a.event_bus()
			bus.dispatch(PageEvent{
				event:         shortcuts.shortcut_triggered_event
				payload:       payload
				source_window: ''
				target_window: '*'
			})
			mut st := a.state
			st.mu.lock()
			fwd_opt := st.window_event_forwarder
			st.mu.unlock()
			if fwd := fwd_opt {
				fwd('', '', shortcuts.shortcut_triggered_event, payload)
			}
		})
	}
	return mgr
}

// autostart_manager returns the active `autostart.Manager`, lazily initialized.
pub fn (a Adapters) autostart_manager() &autostart.Manager {
	mut w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	if isnil(w4.autostart_mgr) {
		w4.autostart_mgr = autostart.new_manager(st.app_id)
		if h := w4.autostart_host {
			w4.autostart_mgr.set_host(h)
		}
	} else if st.app_id != '' {
		w4.autostart_mgr.set_app_id(st.app_id)
	}
	mgr := w4.autostart_mgr
	st.mu.unlock()
	return mgr
}

fn (a Adapters) close_wave4_track1_resources() {
	mut st := a.state
	st.mu.lock()
	w4 := st.wave4_t1
	mut sc_mgr := if !isnil(w4) { w4.shortcuts_mgr } else { unsafe { nil } }
	st.mu.unlock()
	if !isnil(sc_mgr) {
		sc_mgr.unregister_all() or {}
	}
}

fn (a Adapters) require_window_polish_host() !hosts.WindowPolishHost {
	w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if h := w4.polish_host {
		return h
	}
	wh := st.window_host
	if wh is hosts.WindowPolishHost {
		return wh
	}
	return error('vulpi.plugins.adapters: WindowPolishHost is not attached')
}

fn (a Adapters) require_positioner_host() !hosts.PositionerHost {
	w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if h := w4.positioner_host {
		return h
	}
	wh := st.window_host
	if wh is hosts.PositionerHost {
		return wh
	}
	return error('vulpi.plugins.adapters: PositionerHost is not attached')
}

fn (a Adapters) require_window_state_host() !hosts.WindowStateHost {
	w4 := a.w4_state()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if h := w4.state_host {
		return h
	}
	wh := st.window_host
	if wh is hosts.WindowStateHost {
		return wh
	}
	return error('vulpi.plugins.adapters: WindowStateHost is not attached')
}

fn decode_w4_map(payload string, caller string) !map[string]json2.Any {
	trimmed := payload.trim_space()
	if trimmed == '' || trimmed == '{}' || trimmed == 'null' {
		return map[string]json2.Any{}
	}
	if !trimmed.starts_with('{') {
		return error('${caller}: expected JSON object payload')
	}
	root := json2.decode[json2.Any](trimmed) or {
		return error('${caller}: invalid JSON payload: ${err.msg()}')
	}
	if root is map[string]json2.Any {
		return root.as_map()
	}
	return error('${caller}: expected JSON object payload')
}

fn pick_w4_f64(m map[string]json2.Any, keys []string, fallback f64) f64 {
	for k in keys {
		if v := m[k] {
			return match v {
				f64 { v }
				f32 { f64(v) }
				int { f64(v) }
				i64 { f64(v) }
				u64 { f64(v) }
				else { fallback }
			}
		}
	}
	return fallback
}

fn pick_w4_window_target(m map[string]json2.Any) (int, string) {
	wid := pick_json_int(m, ['window_id', 'windowId'], 0)
	lbl := pick_json_string(m, ['label', 'window']).trim_space()
	return wid, lbl
}

fn parse_w4_color_hex_byte(hi u8, lo u8) !u8 {
	hn := parse_w4_hex_nibble(hi)!
	ln := parse_w4_hex_nibble(lo)!
	return (hn << 4) | ln
}

fn parse_w4_hex_nibble(ch u8) !u8 {
	if ch >= `0` && ch <= `9` {
		return ch - `0`
	}
	if ch >= `a` && ch <= `f` {
		return ch - `a` + 10
	}
	if ch >= `A` && ch <= `F` {
		return ch - `A` + 10
	}
	return error('invalid hex digit')
}

fn parse_w4_rgba(m map[string]json2.Any, caller string) !(u8, u8, u8, u8) {
	hex_raw := pick_json_string(m, ['color', 'hex']).trim_space()
	if hex_raw != '' {
		if !hex_raw.starts_with('#') {
			return error('${caller}: hex color must start with #')
		}
		h := hex_raw[1..]
		match h.len {
			3 {
				r := parse_w4_hex_nibble(h[0])!
				g := parse_w4_hex_nibble(h[1])!
				b := parse_w4_hex_nibble(h[2])!
				return (r << 4) | r, (g << 4) | g, (b << 4) | b, u8(255)
			}
			6 {
				return parse_w4_color_hex_byte(h[0], h[1])!, parse_w4_color_hex_byte(h[2],
					h[3])!, parse_w4_color_hex_byte(h[4], h[5])!, u8(255)
			}
			8 {
				return parse_w4_color_hex_byte(h[0], h[1])!, parse_w4_color_hex_byte(h[2],
					h[3])!, parse_w4_color_hex_byte(h[4], h[5])!, parse_w4_color_hex_byte(h[6],
					h[7])!
			}
			else {
				return error('${caller}: invalid hex color "${hex_raw}"')
			}
		}
	}
	r := pick_json_int(m, ['r', 'red'], -1)
	g := pick_json_int(m, ['g', 'green'], -1)
	b := pick_json_int(m, ['b', 'blue'], -1)
	a := pick_json_int(m, ['a', 'alpha'], 255)
	if r < 0 || r > 255 || g < 0 || g > 255 || b < 0 || b > 255 || a < 0 || a > 255 {
		return error('${caller}: expected hex "color" or r/g/b (0..255) channels')
	}
	return u8(r), u8(g), u8(b), u8(a)
}

// register_wave4_track1_adapters registers all 40 Wave 4 Track 1 commands on `router`.
pub fn register_wave4_track1_adapters(mut router ipc.Router, a Adapters) {
	// #262
	router.register(command_window_start_dragging, fn [a] (msg ipc.Message) !string {
		return a.handle_window_start_dragging(msg)!
	})
	router.register(command_window_start_resize_dragging, fn [a] (msg ipc.Message) !string {
		return a.handle_window_start_resize_dragging(msg)!
	})
	router.register(command_window_set_title_bar_style, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_title_bar_style(msg)!
	})
	router.register(command_window_set_hidden_title, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_hidden_title(msg)!
	})
	router.register(command_window_set_traffic_light_position, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_traffic_light_position(msg)!
	})
	// #263
	router.register(command_window_theme, fn [a] (msg ipc.Message) !string {
		return a.handle_window_theme(msg)!
	})
	router.register(command_window_set_theme, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_theme(msg)!
	})
	router.register(command_window_set_close_handler, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_close_handler(msg)!
	})
	router.register(command_window_respond_close_request, fn [a] (msg ipc.Message) !string {
		return a.handle_window_respond_close_request(msg)!
	})
	// #264
	router.register(command_window_set_progress_bar, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_progress_bar(msg)!
	})
	router.register(command_window_set_badge_count, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_badge_count(msg)!
	})
	router.register(command_window_set_badge_label, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_badge_label(msg)!
	})
	router.register(command_window_set_overlay_icon, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_overlay_icon(msg)!
	})
	router.register(command_window_request_user_attention, fn [a] (msg ipc.Message) !string {
		return a.handle_window_request_user_attention(msg)!
	})
	router.register(command_window_set_skip_taskbar, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_skip_taskbar(msg)!
	})
	// #265
	router.register(command_window_set_effects, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_effects(msg)!
	})
	router.register(command_window_set_content_protected, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_content_protected(msg)!
	})
	router.register(command_window_set_background_color, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_background_color(msg)!
	})
	router.register(command_window_set_cursor_icon, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_cursor_icon(msg)!
	})
	router.register(command_window_set_cursor_visible, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_cursor_visible(msg)!
	})
	router.register(command_window_set_cursor_position, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_cursor_position(msg)!
	})
	router.register(command_window_set_cursor_grab, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_cursor_grab(msg)!
	})
	router.register(command_window_set_ignore_cursor_events, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_ignore_cursor_events(msg)!
	})
	router.register(command_window_set_visible_on_all_workspaces, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_visible_on_all_workspaces(msg)!
	})
	router.register(command_window_set_shadow, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_shadow(msg)!
	})
	router.register(command_window_set_simple_fullscreen, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_simple_fullscreen(msg)!
	})
	// #271
	router.register(command_global_shortcut_register, fn [a] (msg ipc.Message) !string {
		return a.handle_global_shortcut_register(msg)!
	})
	router.register(command_global_shortcut_unregister, fn [a] (msg ipc.Message) !string {
		return a.handle_global_shortcut_unregister(msg)!
	})
	router.register(command_global_shortcut_unregister_all, fn [a] (msg ipc.Message) !string {
		return a.handle_global_shortcut_unregister_all(msg)!
	})
	router.register(command_global_shortcut_is_registered, fn [a] (msg ipc.Message) !string {
		return a.handle_global_shortcut_is_registered(msg)!
	})
	router.register(command_global_shortcut_list, fn [a] (msg ipc.Message) !string {
		return a.handle_global_shortcut_list(msg)!
	})
	router.register(command_autostart_is_enabled, fn [a] (msg ipc.Message) !string {
		return a.handle_autostart_is_enabled(msg)!
	})
	router.register(command_autostart_state, fn [a] (msg ipc.Message) !string {
		return a.handle_autostart_state(msg)!
	})
	router.register(command_autostart_enable, fn [a] (msg ipc.Message) !string {
		return a.handle_autostart_enable(msg)!
	})
	router.register(command_autostart_disable, fn [a] (msg ipc.Message) !string {
		return a.handle_autostart_disable(msg)!
	})
	router.register(command_window_state_save, fn [a] (msg ipc.Message) !string {
		return a.handle_window_state_save(msg)!
	})
	router.register(command_window_state_restore, fn [a] (msg ipc.Message) !string {
		return a.handle_window_state_restore(msg)!
	})
	router.register(command_window_state_get, fn [a] (msg ipc.Message) !string {
		return a.handle_window_state_get(msg)!
	})
	router.register(command_window_state_clear, fn [a] (msg ipc.Message) !string {
		return a.handle_window_state_clear(msg)!
	})
	router.register(command_positioner_move_window, fn [a] (msg ipc.Message) !string {
		return a.handle_positioner_move_window(msg)!
	})
}

// --- #262 Handlers ---

fn (a Adapters) handle_window_start_dragging(msg ipc.Message) !string {
	a.require_capability_msg(command_window_start_dragging, msg)!
	m := decode_w4_map(msg.payload, command_window_start_dragging)!
	wid, lbl := pick_w4_window_target(m)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.start_window_dragging(id)!
	return a.ok_result()
}

fn (a Adapters) handle_window_start_resize_dragging(msg ipc.Message) !string {
	a.require_capability_msg(command_window_start_resize_dragging, msg)!
	m := decode_w4_map(msg.payload, command_window_start_resize_dragging)!
	wid, lbl := pick_w4_window_target(m)
	dir := pick_json_string(m, ['direction', 'edge']).trim_space()
	if dir == '' {
		return error('window.start_resize_dragging: "direction" is required')
	}
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.start_window_resize_dragging(id, dir)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_title_bar_style(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_title_bar_style, msg)!
	m := decode_w4_map(msg.payload, command_window_set_title_bar_style)!
	wid, lbl := pick_w4_window_target(m)
	style := pick_json_string(m, ['style', 'title_bar_style', 'titleBarStyle']).trim_space()
	if style == '' {
		return error('window.set_title_bar_style: "style" is required')
	}
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_title_bar_style(id, style)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_hidden_title(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_hidden_title, msg)!
	wid, lbl, hidden := parse_window_bool_toggle(msg, ['hidden', 'hidden_title', 'hiddenTitle',
		'enabled'],
		command_window_set_hidden_title)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_hidden_title(id, hidden)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_traffic_light_position(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_traffic_light_position, msg)!
	m := decode_w4_map(msg.payload, command_window_set_traffic_light_position)!
	wid, lbl := pick_w4_window_target(m)
	if 'x' !in m || 'y' !in m {
		return error('window.set_traffic_light_position: "x" and "y" are required')
	}
	x := pick_w4_f64(m, ['x'], 0.0)
	y := pick_w4_f64(m, ['y'], 0.0)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_traffic_light_position(id, x, y)!
	return a.ok_result()
}

// --- #263 Handlers ---

fn (a Adapters) handle_window_theme(msg ipc.Message) !string {
	a.require_capability_msg(command_window_theme, msg)!
	m := decode_w4_map(msg.payload, command_window_theme)!
	wid, lbl := pick_w4_window_target(m)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	theme := host.window_theme(id)!
	return '{"theme":${json2.encode(theme)}}'
}

fn (a Adapters) handle_window_set_theme(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_theme, msg)!
	m := decode_w4_map(msg.payload, command_window_set_theme)!
	wid, lbl := pick_w4_window_target(m)
	theme := pick_json_string(m, ['theme']).trim_space()
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_theme(id, theme)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_close_handler(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_close_handler, msg)!
	m := decode_w4_map(msg.payload, command_window_set_close_handler)!
	wid, lbl := pick_w4_window_target(m)
	_, enabled := pick_json_bool_opt(m, ['enabled'], true)
	timeout_ms := pick_json_int(m, ['timeout_ms', 'timeoutMs'], 2000)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_close_handler(id, enabled, timeout_ms)!
	return a.ok_result()
}

fn (a Adapters) handle_window_respond_close_request(msg ipc.Message) !string {
	a.require_capability_msg(command_window_respond_close_request, msg)!
	m := decode_w4_map(msg.payload, command_window_respond_close_request)!
	wid, lbl := pick_w4_window_target(m)
	req_id := pick_json_string(m, ['request_id', 'requestId']).trim_space()
	if req_id == '' {
		return error('window.respond_close_request: "request_id" is required')
	}
	_, prevent := pick_json_bool_opt(m, ['prevent_default', 'preventDefault', 'veto'], false)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.respond_window_close_request(id, req_id, prevent)!
	return a.ok_result()
}

// --- #264 Handlers ---

fn (a Adapters) handle_window_set_progress_bar(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_progress_bar, msg)!
	m := decode_w4_map(msg.payload, command_window_set_progress_bar)!
	wid, lbl := pick_w4_window_target(m)
	status := pick_json_string(m, ['status']).trim_space()
	has_progress := 'progress' in m
	progress := pick_json_int(m, ['progress'], 0)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_progress_bar(id, status, progress, has_progress)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_badge_count(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_badge_count, msg)!
	m := decode_w4_map(msg.payload, command_window_set_badge_count)!
	wid, lbl := pick_w4_window_target(m)
	mut count := ?int(none)
	if v := m['count'] {
		match v {
			int { count = v }
			i64 { count = int(v) }
			u64 { count = int(v) }
			f64 { count = int(v) }
			json2.Null { count = none }
			else { return error('window.set_badge_count: "count" must be an integer or null') }
		}
	}
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_badge_count(id, count)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_badge_label(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_badge_label, msg)!
	m := decode_w4_map(msg.payload, command_window_set_badge_label)!
	wid, lbl := pick_w4_window_target(m)
	mut badge := ?string(none)
	if v := m['badge'] {
		if v is string {
			badge = v
		}
	} else if v := m['badge_label'] {
		if v is string {
			badge = v
		}
	} else if v := m['badgeLabel'] {
		if v is string {
			badge = v
		}
	} else if v := m['text'] {
		if v is string {
			badge = v
		}
	}
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_badge_label(id, badge)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_overlay_icon(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_overlay_icon, msg)!
	m := decode_w4_map(msg.payload, command_window_set_overlay_icon)!
	wid, lbl := pick_w4_window_target(m)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	path := pick_json_string(m, ['path']).trim_space()
	rgba_b64 := pick_json_string(m, ['rgba_b64', 'rgbaBase64']).trim_space()
	width := pick_json_int(m, ['width'], 0)
	height := pick_json_int(m, ['height'], 0)
	mut icon := ?hosts.WindowIconInput(none)
	if path != '' {
		icon = hosts.WindowIconInput{
			path: path
		}
	} else if rgba_b64 != '' {
		decoded := base64.decode(rgba_b64)
		icon = hosts.WindowIconInput{
			rgba:   decoded
			width:  width
			height: height
		}
	} else if rgba_any := m['rgba'] {
		arr := rgba_any.as_array()
		mut bytes := []u8{cap: arr.len}
		for item in arr {
			bytes << u8(item.int())
		}
		if bytes.len > 0 {
			icon = hosts.WindowIconInput{
				rgba:   bytes
				width:  width
				height: height
			}
		}
	}
	mut host := a.require_window_polish_host()!
	host.set_window_overlay_icon(id, icon)!
	return a.ok_result()
}

fn (a Adapters) handle_window_request_user_attention(msg ipc.Message) !string {
	a.require_capability_msg(command_window_request_user_attention, msg)!
	m := decode_w4_map(msg.payload, command_window_request_user_attention)!
	wid, lbl := pick_w4_window_target(m)
	kind := pick_json_string(m, ['type', 'kind', 'attention']).trim_space()
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.request_window_user_attention(id, kind)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_skip_taskbar(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_skip_taskbar, msg)!
	wid, lbl, skip := parse_window_bool_toggle(msg, ['skip', 'skip_taskbar', 'skipTaskbar', 'enabled'],
		command_window_set_skip_taskbar)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_skip_taskbar(id, skip)!
	return a.ok_result()
}

// --- #265 Handlers ---

fn (a Adapters) handle_window_set_effects(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_effects, msg)!
	m := decode_w4_map(msg.payload, command_window_set_effects)!
	wid, lbl := pick_w4_window_target(m)
	effect := pick_json_string(m, ['effect']).trim_space()
	radius := pick_w4_f64(m, ['radius'], 0.0)
	state := pick_json_string(m, ['state']).trim_space()
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_effects(id, effect, radius, state)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_content_protected(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_content_protected, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['protected', 'content_protected',
		'contentProtected', 'enabled'], command_window_set_content_protected)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_content_protected(id, enabled)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_background_color(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_background_color, msg)!
	m := decode_w4_map(msg.payload, command_window_set_background_color)!
	wid, lbl := pick_w4_window_target(m)
	r, g, b, alpha := parse_w4_rgba(m, command_window_set_background_color)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_background_color(id, r, g, b, alpha)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_cursor_icon(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_cursor_icon, msg)!
	m := decode_w4_map(msg.payload, command_window_set_cursor_icon)!
	wid, lbl := pick_w4_window_target(m)
	icon := pick_json_string(m, ['icon', 'cursor']).trim_space()
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_cursor_icon(id, icon)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_cursor_visible(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_cursor_visible, msg)!
	wid, lbl, visible := parse_window_bool_toggle(msg, ['visible', 'enabled'],
		command_window_set_cursor_visible)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_cursor_visible(id, visible)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_cursor_position(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_cursor_position, msg)!
	m := decode_w4_map(msg.payload, command_window_set_cursor_position)!
	wid, lbl := pick_w4_window_target(m)
	if 'x' !in m || 'y' !in m {
		return error('window.set_cursor_position: "x" and "y" are required')
	}
	x := pick_w4_f64(m, ['x'], 0.0)
	y := pick_w4_f64(m, ['y'], 0.0)
	_, logical := pick_json_bool_opt(m, ['logical'], true)
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_cursor_position(id, x, y, logical)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_cursor_grab(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_cursor_grab, msg)!
	wid, lbl, grab := parse_window_bool_toggle(msg, ['grab', 'enabled'], command_window_set_cursor_grab)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_cursor_grab(id, grab)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_ignore_cursor_events(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_ignore_cursor_events, msg)!
	wid, lbl, ignore := parse_window_bool_toggle(msg, ['ignore', 'ignore_cursor_events',
		'ignoreCursorEvents', 'enabled'], command_window_set_ignore_cursor_events)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_ignore_cursor_events(id, ignore)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_visible_on_all_workspaces(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_visible_on_all_workspaces, msg)!
	wid, lbl, visible := parse_window_bool_toggle(msg, ['visible', 'enabled'],
		command_window_set_visible_on_all_workspaces)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_visible_on_all_workspaces(id, visible)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_shadow(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_shadow, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['shadow', 'enabled'], command_window_set_shadow)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_shadow(id, enabled)!
	return a.ok_result()
}

fn (a Adapters) handle_window_set_simple_fullscreen(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_simple_fullscreen, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['fullscreen', 'simple_fullscreen',
		'simpleFullscreen', 'enabled'], command_window_set_simple_fullscreen)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_window_polish_host()!
	host.set_window_simple_fullscreen(id, enabled)!
	return a.ok_result()
}

// --- #271 Handlers ---

fn (a Adapters) handle_global_shortcut_register(msg ipc.Message) !string {
	a.require_capability_msg(command_global_shortcut_register, msg)!
	m := decode_w4_map(msg.payload, command_global_shortcut_register)!
	shortcut := pick_json_string(m, ['shortcut', 'accelerator']).trim_space()
	id_override := pick_json_string(m, ['id']).trim_space()
	desc := pick_json_string(m, ['description']).trim_space()
	mut mgr := a.shortcuts_manager()
	rec := mgr.register(shortcut, id_override, desc)!
	return json2.encode(rec)
}

fn (a Adapters) handle_global_shortcut_unregister(msg ipc.Message) !string {
	a.require_capability_msg(command_global_shortcut_unregister, msg)!
	trimmed := msg.payload.trim_space()
	mut target := ''
	if trimmed.starts_with('{') {
		m := decode_w4_map(trimmed, command_global_shortcut_unregister)!
		target = pick_json_string(m, ['shortcut', 'accelerator', 'id']).trim_space()
	} else {
		target = trimmed.trim('"').trim_space()
	}
	mut mgr := a.shortcuts_manager()
	removed := mgr.unregister(target)!
	return '{"ok":true,"removed":${if removed { 'true' } else { 'false' }}}'
}

fn (a Adapters) handle_global_shortcut_unregister_all(msg ipc.Message) !string {
	a.require_capability_msg(command_global_shortcut_unregister_all, msg)!
	mut mgr := a.shortcuts_manager()
	removed := mgr.unregister_all()!
	return '{"ok":true,"removed":${removed}}'
}

fn (a Adapters) handle_global_shortcut_is_registered(msg ipc.Message) !string {
	a.require_capability_msg(command_global_shortcut_is_registered, msg)!
	trimmed := msg.payload.trim_space()
	mut target := ''
	if trimmed.starts_with('{') {
		m := decode_w4_map(trimmed, command_global_shortcut_is_registered)!
		target = pick_json_string(m, ['shortcut', 'accelerator', 'id']).trim_space()
	} else {
		target = trimmed.trim('"').trim_space()
	}
	mut mgr := a.shortcuts_manager()
	return if mgr.is_registered(target) { 'true' } else { 'false' }
}

fn (a Adapters) handle_global_shortcut_list(msg ipc.Message) !string {
	a.require_capability_msg(command_global_shortcut_list, msg)!
	mut mgr := a.shortcuts_manager()
	return json2.encode(mgr.list())
}

fn (a Adapters) handle_autostart_is_enabled(msg ipc.Message) !string {
	a.require_capability_msg(command_autostart_is_enabled, msg)!
	m := decode_w4_map(msg.payload, command_autostart_is_enabled)!
	app_id := pick_json_string(m, ['app_id', 'appId']).trim_space()
	mut mgr := a.autostart_manager()
	enabled := mgr.is_enabled(app_id)!
	return if enabled { 'true' } else { 'false' }
}

fn (a Adapters) handle_autostart_state(msg ipc.Message) !string {
	a.require_capability_msg(command_autostart_state, msg)!
	m := decode_w4_map(msg.payload, command_autostart_state)!
	app_id := pick_json_string(m, ['app_id', 'appId']).trim_space()
	mut mgr := a.autostart_manager()
	st := mgr.state(app_id)!
	return json2.encode(st)
}

fn (a Adapters) handle_autostart_enable(msg ipc.Message) !string {
	a.require_capability_msg(command_autostart_enable, msg)!
	m := decode_w4_map(msg.payload, command_autostart_enable)!
	app_id := pick_json_string(m, ['app_id', 'appId']).trim_space()
	mut mgr := a.autostart_manager()
	st := mgr.enable(app_id)!
	return json2.encode(st)
}

fn (a Adapters) handle_autostart_disable(msg ipc.Message) !string {
	a.require_capability_msg(command_autostart_disable, msg)!
	m := decode_w4_map(msg.payload, command_autostart_disable)!
	app_id := pick_json_string(m, ['app_id', 'appId']).trim_space()
	mut mgr := a.autostart_manager()
	st := mgr.disable(app_id)!
	return json2.encode(st)
}

fn (a Adapters) resolve_state_window_id(wid int, lbl string, msg ipc.Message) !int {
	if wid > 0 {
		return wid
	}
	if lbl != '' && lbl != a.window {
		return a.resolve_target_window_id(wid, lbl, msg)!
	}
	return 0
}

fn (a Adapters) handle_window_state_save(msg ipc.Message) !string {
	a.require_capability_msg(command_window_state_save, msg)!
	m := decode_w4_map(msg.payload, command_window_state_save)!
	wid, lbl := pick_w4_window_target(m)
	id := a.resolve_state_window_id(wid, lbl, msg)!
	eff_label := if lbl != '' {
		lbl
	} else if msg.window != '' {
		msg.window
	} else {
		a.window
	}
	mut host := a.require_window_state_host()!
	saved := host.save_window_state(id, eff_label)!
	return json2.encode(saved)
}

fn (a Adapters) handle_window_state_restore(msg ipc.Message) !string {
	a.require_capability_msg(command_window_state_restore, msg)!
	m := decode_w4_map(msg.payload, command_window_state_restore)!
	wid, lbl := pick_w4_window_target(m)
	id := a.resolve_state_window_id(wid, lbl, msg)!
	eff_label := if lbl != '' {
		lbl
	} else if msg.window != '' {
		msg.window
	} else {
		a.window
	}
	mut host := a.require_window_state_host()!
	restored := host.restore_window_state(id, eff_label)!
	return json2.encode(restored)
}

fn (a Adapters) handle_window_state_get(msg ipc.Message) !string {
	a.require_capability_msg(command_window_state_get, msg)!
	m := decode_w4_map(msg.payload, command_window_state_get)!
	_, lbl := pick_w4_window_target(m)
	eff_label := if lbl != '' {
		lbl
	} else if msg.window != '' {
		msg.window
	} else {
		a.window
	}
	mut host := a.require_window_state_host()!
	if st := host.get_window_state(eff_label) {
		return json2.encode(st)
	}
	return 'null'
}

fn (a Adapters) handle_window_state_clear(msg ipc.Message) !string {
	a.require_capability_msg(command_window_state_clear, msg)!
	m := decode_w4_map(msg.payload, command_window_state_clear)!
	_, lbl := pick_w4_window_target(m)
	mut host := a.require_window_state_host()!
	host.clear_window_state(lbl)!
	return a.ok_result()
}

fn (a Adapters) handle_positioner_move_window(msg ipc.Message) !string {
	a.require_capability_msg(command_positioner_move_window, msg)!
	m := decode_w4_map(msg.payload, command_positioner_move_window)!
	wid, lbl := pick_w4_window_target(m)
	preset := pick_json_string(m, ['position', 'preset']).trim_space()
	if preset == '' {
		return error('positioner.move_window: "position" preset is required')
	}
	mut tray_rect := ?hosts.TrayAnchorRect(none)
	if tr_any := m['tray_rect'] {
		if tr_any is map[string]json2.Any {
			trm := tr_any.as_map()
			tray_rect = hosts.TrayAnchorRect{
				x:      pick_w4_f64(trm, ['x'], 0.0)
				y:      pick_w4_f64(trm, ['y'], 0.0)
				width:  pick_w4_f64(trm, ['width'], 0.0)
				height: pick_w4_f64(trm, ['height'], 0.0)
			}
		}
	} else if tr_any := m['trayRect'] {
		if tr_any is map[string]json2.Any {
			trm := tr_any.as_map()
			tray_rect = hosts.TrayAnchorRect{
				x:      pick_w4_f64(trm, ['x'], 0.0)
				y:      pick_w4_f64(trm, ['y'], 0.0)
				width:  pick_w4_f64(trm, ['width'], 0.0)
				height: pick_w4_f64(trm, ['height'], 0.0)
			}
		}
	}
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.require_positioner_host()!
	pos := host.move_window_to_position(id, preset, tray_rect)!
	return json2.encode(pos)
}

fn w4_ok_spec(cmd string, desc string, input_name string, input_fields []ipc.FieldSpec) ipc.CommandSpec {
	return ipc.CommandSpec{
		command:          cmd
		description:      desc
		capability:       cmd
		payload_format:   'json'
		input_type_name:  input_name
		input_fields:     input_fields
		output_type_name: 'UnitResult'
		output_fields:    [
			ipc.FieldSpec{
				name: 'ok'
				kind: .bool_type
			},
		]
	}
}

// wave4_track1_command_specs returns `ipc.CommandSpec` descriptors for all 40
// Wave 4 Track 1 IPC commands.
pub fn wave4_track1_command_specs() []ipc.CommandSpec {
	win_id_fields := [
		ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
		ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
	]
	return [
		// #262
		w4_ok_spec(command_window_start_dragging, 'Start native window move dragging.',
			'WindowIdInput', win_id_fields),
		w4_ok_spec(command_window_start_resize_dragging, 'Start native window resize dragging from an edge or corner.',
			'WindowResizeDragInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'direction', kind: .string_type },
			]),
		w4_ok_spec(command_window_set_title_bar_style, 'Set macOS title bar style (visible, transparent, overlay).',
			'WindowTitleBarStyleInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'style', kind: .string_type },
			]),
		w4_ok_spec(command_window_set_hidden_title, 'Toggle hidden title text on macOS title bars.',
			'WindowHiddenTitleInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'hidden', kind: .bool_type },
			]),
		w4_ok_spec(command_window_set_traffic_light_position, 'Set macOS traffic light button position.',
			'WindowTrafficLightInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'x', kind: .float_type },
				ipc.FieldSpec{ name: 'y', kind: .float_type },
			]),
		// #263
		ipc.CommandSpec{
			command:          command_window_theme
			description:      'Return the resolved window theme (light or dark).'
			capability:       command_window_theme
			payload_format:   'json'
			input_type_name:  'WindowIdInput'
			input_fields:     win_id_fields
			output_type_name: 'WindowThemeResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'theme', kind: .string_type },
			]
		},
		w4_ok_spec(command_window_set_theme, 'Force light/dark window theme or revert to system.',
			'WindowSetThemeInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'theme', kind: .string_type, required: false },
			]),
		w4_ok_spec(command_window_set_close_handler, 'Enable or disable page close-requested interception with timeout.',
			'WindowCloseHandlerInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'enabled', kind: .bool_type },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
			]),
		w4_ok_spec(command_window_respond_close_request, 'Allow or veto a pending window:close_requested event.',
			'WindowCloseResponseInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'request_id', kind: .string_type },
				ipc.FieldSpec{ name: 'prevent_default', kind: .bool_type },
			]),
		// #264
		w4_ok_spec(command_window_set_progress_bar, 'Set taskbar or dock progress indicator state.',
			'WindowProgressBarInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'status', kind: .string_type },
				ipc.FieldSpec{ name: 'progress', kind: .int_type, required: false },
			]),
		w4_ok_spec(command_window_set_badge_count, 'Set or clear numeric taskbar/dock badge count.',
			'WindowBadgeCountInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'count', kind: .int_type, required: false },
			]),
		w4_ok_spec(command_window_set_badge_label, 'Set or clear dock badge text label (macOS).',
			'WindowBadgeLabelInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'badge', kind: .string_type, required: false },
			]),
		w4_ok_spec(command_window_set_overlay_icon, 'Set or clear Windows taskbar overlay icon.',
			'WindowOverlayIconInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'rgba_b64', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'height', kind: .int_type, required: false },
			]),
		w4_ok_spec(command_window_request_user_attention, 'Request or cancel OS taskbar/dock user attention.',
			'WindowAttentionInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'type', kind: .string_type, required: false },
			]),
		w4_ok_spec(command_window_set_skip_taskbar, 'Hide or show the window in the OS taskbar.',
			'WindowSkipTaskbarInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'skip', kind: .bool_type },
			]),
		// #265
		w4_ok_spec(command_window_set_effects, 'Apply or clear native window backdrop/vibrancy effects.',
			'WindowEffectsInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'effect', kind: .string_type },
				ipc.FieldSpec{ name: 'radius', kind: .float_type, required: false },
				ipc.FieldSpec{ name: 'state', kind: .string_type, required: false },
			]),
		w4_ok_spec(command_window_set_content_protected, 'Exclude or include the window in OS screen capture.',
			'WindowContentProtectedInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'protected', kind: .bool_type },
			]),
		w4_ok_spec(command_window_set_background_color, 'Set native window and webview background color.',
			'WindowBackgroundColorInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'color', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'r', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'g', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'b', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'a', kind: .int_type, required: false },
			]),
		w4_ok_spec(command_window_set_cursor_icon, 'Set native window cursor icon.',
			'WindowCursorIconInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'icon', kind: .string_type },
			]),
		w4_ok_spec(command_window_set_cursor_visible, 'Hide or show the cursor over the window.',
			'WindowCursorVisibleInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'visible', kind: .bool_type },
			]),
		w4_ok_spec(command_window_set_cursor_position, 'Warp cursor position relative to the window.',
			'WindowCursorPositionInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'x', kind: .float_type },
				ipc.FieldSpec{ name: 'y', kind: .float_type },
				ipc.FieldSpec{ name: 'logical', kind: .bool_type, required: false },
			]),
		w4_ok_spec(command_window_set_cursor_grab, 'Confine or release cursor movement within the window.',
			'WindowCursorGrabInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'grab', kind: .bool_type },
			]),
		w4_ok_spec(command_window_set_ignore_cursor_events, 'Toggle click-through pointer passthrough on the window.',
			'WindowIgnoreCursorEventsInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'ignore', kind: .bool_type },
			]),
		w4_ok_spec(command_window_set_visible_on_all_workspaces, 'Pin or unpin the window across all OS workspaces.',
			'WindowAllWorkspacesInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'visible', kind: .bool_type },
			]),
		w4_ok_spec(command_window_set_shadow, 'Toggle native OS window drop shadow.',
			'WindowShadowInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'shadow', kind: .bool_type },
			]),
		w4_ok_spec(command_window_set_simple_fullscreen, 'Toggle macOS borderless simple fullscreen without creating a Space.',
			'WindowSimpleFullscreenInput', [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'fullscreen', kind: .bool_type },
			]),
		// #271
		ipc.CommandSpec{
			command:          command_global_shortcut_register
			description:      'Register a global system keyboard shortcut with callback/event delivery.'
			capability:       command_global_shortcut_register
			payload_format:   'json'
			input_type_name:  'GlobalShortcutRegisterInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'shortcut', kind: .string_type },
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'description', kind: .string_type, required: false },
			]
			output_type_name: 'GlobalShortcutRecord'
			output_fields:    [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'shortcut', kind: .string_type },
				ipc.FieldSpec{ name: 'description', kind: .string_type },
				ipc.FieldSpec{ name: 'status', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_global_shortcut_unregister
			description:      'Unregister one global keyboard shortcut by id or accelerator.'
			capability:       command_global_shortcut_unregister
			payload_format:   'json'
			input_type_name:  'GlobalShortcutTargetInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'shortcut', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
			]
			output_type_name: 'GlobalShortcutUnregisterResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'ok', kind: .bool_type },
				ipc.FieldSpec{ name: 'removed', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_global_shortcut_unregister_all
			description:      'Unregister all global keyboard shortcuts.'
			capability:       command_global_shortcut_unregister_all
			payload_format:   'json'
			input_type_name:  'EmptyInput'
			output_type_name: 'GlobalShortcutUnregisterAllResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'ok', kind: .bool_type },
				ipc.FieldSpec{ name: 'removed', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:          command_global_shortcut_is_registered
			description:      'Check whether a global keyboard shortcut is currently registered.'
			capability:       command_global_shortcut_is_registered
			payload_format:   'json'
			input_type_name:  'GlobalShortcutTargetInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'shortcut', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
			]
			output_type_name: 'BoolResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'value', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_global_shortcut_list
			description:      'List all currently registered global keyboard shortcuts.'
			capability:       command_global_shortcut_list
			payload_format:   'json'
			input_type_name:  'EmptyInput'
			output_type_name: 'GlobalShortcutRecordList'
			output_fields:    [
				ipc.FieldSpec{ name: 'items', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:          command_autostart_is_enabled
			description:      'Report whether launch-at-login autostart is currently enabled.'
			capability:       command_autostart_is_enabled
			payload_format:   'json'
			input_type_name:  'AutostartInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type, required: false },
			]
			output_type_name: 'BoolResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'value', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_autostart_state
			description:      'Query launch-at-login autostart registration state.'
			capability:       command_autostart_state
			payload_format:   'json'
			input_type_name:  'AutostartInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type, required: false },
			]
			output_type_name: 'AutostartStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type },
				ipc.FieldSpec{ name: 'enabled', kind: .bool_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_autostart_enable
			description:      'Enable launch-at-login autostart for this application.'
			capability:       command_autostart_enable
			payload_format:   'json'
			input_type_name:  'AutostartInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type, required: false },
			]
			output_type_name: 'AutostartStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type },
				ipc.FieldSpec{ name: 'enabled', kind: .bool_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_autostart_disable
			description:      'Disable launch-at-login autostart for this application.'
			capability:       command_autostart_disable
			payload_format:   'json'
			input_type_name:  'AutostartInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type, required: false },
			]
			output_type_name: 'AutostartStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type },
				ipc.FieldSpec{ name: 'enabled', kind: .bool_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_window_state_save
			description:      'Capture and persist current window bounds and flags.'
			capability:       command_window_state_save
			payload_format:   'json'
			input_type_name:  'WindowIdInput'
			input_fields:     win_id_fields
			output_type_name: 'SavedWindowStatePayload'
			output_fields:    [
				ipc.FieldSpec{ name: 'label', kind: .string_type },
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'maximized', kind: .bool_type },
				ipc.FieldSpec{ name: 'fullscreen', kind: .bool_type },
				ipc.FieldSpec{ name: 'visible', kind: .bool_type },
				ipc.FieldSpec{ name: 'decorations', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_window_state_restore
			description:      'Restore persisted window bounds and flags validated against current monitors.'
			capability:       command_window_state_restore
			payload_format:   'json'
			input_type_name:  'WindowIdInput'
			input_fields:     win_id_fields
			output_type_name: 'SavedWindowStatePayload'
			output_fields:    [
				ipc.FieldSpec{ name: 'label', kind: .string_type },
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'maximized', kind: .bool_type },
				ipc.FieldSpec{ name: 'fullscreen', kind: .bool_type },
				ipc.FieldSpec{ name: 'visible', kind: .bool_type },
				ipc.FieldSpec{ name: 'decorations', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_window_state_get
			description:      'Read persisted window state snapshot for a window label.'
			capability:       command_window_state_get
			payload_format:   'json'
			input_type_name:  'WindowIdInput'
			input_fields:     win_id_fields
			output_type_name: 'SavedWindowStatePayload'
			output_fields:    [
				ipc.FieldSpec{ name: 'label', kind: .string_type },
			]
		},
		w4_ok_spec(command_window_state_clear, 'Clear persisted window state for one or all windows.',
			'WindowIdInput', win_id_fields),
		ipc.CommandSpec{
			command:          command_positioner_move_window
			description:      'Move a window to a named monitor or tray-relative preset.'
			capability:       command_positioner_move_window
			payload_format:   'json'
			input_type_name:  'PositionerMoveWindowInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'position', kind: .string_type },
				ipc.FieldSpec{ name: 'tray_rect', kind: .object_type, required: false },
			]
			output_type_name: 'WindowPositionPayload'
			output_fields:    [
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
			]
		},
	]
}
