module adapters

import os
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.hosts
import vulpi.plugins.log

struct MockWave4Host {
mut:
	dragging          int
	resize_dir        string
	title_bar_style   string
	hidden_title      bool
	tl_x              f64
	tl_y              f64
	theme_val         string = 'light'
	close_enabled     bool
	close_timeout     int
	last_close_req    string
	last_close_veto   bool
	progress_status   string
	progress_val      int
	badge_count       ?int
	badge_label       ?string
	overlay_path      string
	attention_kind    string
	skip_taskbar      bool
	effect_name       string
	content_protected bool
	bg_r              u8
	bg_g              u8
	bg_b              u8
	bg_a              u8
	cursor_icon       string
	cursor_visible    bool = true
	cursor_x          f64
	cursor_y          f64
	cursor_grab       bool
	ignore_cursor     bool
	all_workspaces    bool
	shadow            bool = true
	simple_fullscreen bool
	last_preset       string
	saved_states      map[string]hosts.SavedWindowStatePayload
	shortcuts         map[string]hosts.GlobalShortcutSpec
	shortcut_cbs      map[string]hosts.ShortcutTriggerFn
	autostart_states  map[string]string
}

fn (mut h MockWave4Host) start_window_dragging(window_id int) ! {
	_ = window_id
	h.dragging++
}

fn (mut h MockWave4Host) start_window_resize_dragging(window_id int, direction string) ! {
	_ = window_id
	h.resize_dir = direction
}

fn (mut h MockWave4Host) set_window_title_bar_style(window_id int, style string) ! {
	_ = window_id
	h.title_bar_style = style
}

fn (mut h MockWave4Host) set_window_hidden_title(window_id int, hidden bool) ! {
	_ = window_id
	h.hidden_title = hidden
}

fn (mut h MockWave4Host) set_window_traffic_light_position(window_id int, x f64, y f64) ! {
	_ = window_id
	h.tl_x = x
	h.tl_y = y
}

fn (mut h MockWave4Host) window_theme(window_id int) !string {
	_ = window_id
	return h.theme_val
}

fn (mut h MockWave4Host) set_window_theme(window_id int, theme string) ! {
	_ = window_id
	h.theme_val = if theme == '' || theme == 'system' { 'light' } else { theme }
}

fn (mut h MockWave4Host) set_window_close_handler(window_id int, enabled bool, timeout_ms int) ! {
	_ = window_id
	h.close_enabled = enabled
	h.close_timeout = timeout_ms
}

fn (mut h MockWave4Host) respond_window_close_request(window_id int, request_id string, prevent_default bool) ! {
	_ = window_id
	h.last_close_req = request_id
	h.last_close_veto = prevent_default
}

fn (mut h MockWave4Host) set_window_progress_bar(window_id int, status string, progress int, has_progress bool) ! {
	_ = window_id
	_ = has_progress
	h.progress_status = status
	h.progress_val = progress
}

fn (mut h MockWave4Host) set_window_badge_count(window_id int, count ?int) ! {
	_ = window_id
	h.badge_count = count
}

fn (mut h MockWave4Host) set_window_badge_label(window_id int, label ?string) ! {
	_ = window_id
	h.badge_label = label
}

fn (mut h MockWave4Host) set_window_overlay_icon(window_id int, icon ?hosts.WindowIconInput) ! {
	_ = window_id
	h.overlay_path = if ic := icon { ic.path } else { '' }
}

fn (mut h MockWave4Host) request_window_user_attention(window_id int, kind string) ! {
	_ = window_id
	h.attention_kind = kind
}

fn (mut h MockWave4Host) set_window_skip_taskbar(window_id int, skip bool) ! {
	_ = window_id
	h.skip_taskbar = skip
}

fn (mut h MockWave4Host) set_window_effects(window_id int, effect string, radius f64, state string) ! {
	_ = window_id
	_ = radius
	_ = state
	h.effect_name = effect
}

fn (mut h MockWave4Host) set_window_content_protected(window_id int, enabled bool) ! {
	_ = window_id
	h.content_protected = enabled
}

fn (mut h MockWave4Host) set_window_background_color(window_id int, r u8, g u8, b u8, a u8) ! {
	_ = window_id
	h.bg_r = r
	h.bg_g = g
	h.bg_b = b
	h.bg_a = a
}

fn (mut h MockWave4Host) set_window_cursor_icon(window_id int, icon string) ! {
	_ = window_id
	h.cursor_icon = icon
}

fn (mut h MockWave4Host) set_window_cursor_visible(window_id int, visible bool) ! {
	_ = window_id
	h.cursor_visible = visible
}

fn (mut h MockWave4Host) set_window_cursor_position(window_id int, x f64, y f64, logical bool) ! {
	_ = window_id
	_ = logical
	h.cursor_x = x
	h.cursor_y = y
}

fn (mut h MockWave4Host) set_window_cursor_grab(window_id int, grab bool) ! {
	_ = window_id
	h.cursor_grab = grab
}

fn (mut h MockWave4Host) set_window_ignore_cursor_events(window_id int, ignore bool) ! {
	_ = window_id
	h.ignore_cursor = ignore
}

fn (mut h MockWave4Host) set_window_visible_on_all_workspaces(window_id int, visible bool) ! {
	_ = window_id
	h.all_workspaces = visible
}

fn (mut h MockWave4Host) set_window_shadow(window_id int, enabled bool) ! {
	_ = window_id
	h.shadow = enabled
}

fn (mut h MockWave4Host) set_window_simple_fullscreen(window_id int, enabled bool) ! {
	_ = window_id
	h.simple_fullscreen = enabled
}

fn (mut h MockWave4Host) move_window_to_position(window_id int, preset string, tray_rect ?hosts.TrayAnchorRect) !hosts.WindowPositionPayload {
	_ = window_id
	_ = tray_rect
	h.last_preset = preset
	return hosts.WindowPositionPayload{
		x: 100
		y: 200
	}
}

fn (mut h MockWave4Host) save_window_state(window_id int, label string) !hosts.SavedWindowStatePayload {
	_ = window_id
	st := hosts.SavedWindowStatePayload{
		label:        label
		x:            50
		y:            60
		width:        800
		height:       600
		has_position: true
		maximized:    true
	}
	h.saved_states[label] = st
	return st
}

fn (mut h MockWave4Host) restore_window_state(window_id int, label string) !hosts.SavedWindowStatePayload {
	_ = window_id
	return h.saved_states[label] or { return error('no saved state for ${label}') }
}

fn (mut h MockWave4Host) get_window_state(label string) ?hosts.SavedWindowStatePayload {
	if st := h.saved_states[label] {
		return st
	}
	return none
}

fn (mut h MockWave4Host) clear_window_state(label string) ! {
	if label == '' {
		h.saved_states.clear()
	} else {
		h.saved_states.delete(label)
	}
}

fn (mut h MockWave4Host) register_global_shortcut(spec hosts.GlobalShortcutSpec, cb hosts.ShortcutTriggerFn) !string {
	h.shortcuts[spec.id] = spec
	h.shortcut_cbs[spec.id] = cb
	return 'registered'
}

fn (mut h MockWave4Host) unregister_global_shortcut(id string) ! {
	h.shortcuts.delete(id)
	h.shortcut_cbs.delete(id)
}

fn (mut h MockWave4Host) unregister_all_global_shortcuts() ! {
	h.shortcuts.clear()
	h.shortcut_cbs.clear()
}

fn (mut h MockWave4Host) autostart_state(app_id string) !string {
	return h.autostart_states[app_id] or { 'disabled' }
}

fn (mut h MockWave4Host) autostart_set_enabled(app_id string, enabled bool) !string {
	st := if enabled { 'enabled' } else { 'disabled' }
	h.autostart_states[app_id] = st
	return st
}

fn test_wave4_track1_adapters_deny_by_default_and_granted_roundtrip() {
	root := os.join_path(os.temp_dir(), 'vulpi-w4t1-adapters-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// 1. Deny-by-default check across all 40 commands.
	denied := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut denied_rt := ipc.new_router()
	denied.register(mut denied_rt)
	for spec in wave4_track1_command_specs() {
		mut blocked := false
		denied_rt.dispatch(ipc.new_message('d', spec.command, '{}')) or {
			blocked = err.msg().contains('capability denied')
		}
		assert blocked, 'expected capability denied for ${spec.command}'
	}

	// 2. Granted round-trip across all 40 commands.
	mut perms := capabilities.new_permission_set()
	for spec in wave4_track1_command_specs() {
		perms.grant(capabilities.Capability{
			command: spec.command
			window:  'main'
		})
	}
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	ads.set_app_id('dev.vulpi.testapp')
	mut host := &MockWave4Host{}
	ads.set_window_polish_host(host)
	ads.set_positioner_host(host)
	ads.set_window_state_host(host)
	ads.set_global_shortcut_host(host)
	ads.set_autostart_host(host)

	mut router := ipc.new_router()
	ads.register_with_all_specs(mut router)!

	// #262
	_ = router.dispatch(ipc.new_message('1', command_window_start_dragging, '{}'))!
	assert host.dragging == 1
	_ = router.dispatch(ipc.new_message('2', command_window_start_resize_dragging, '{"direction":"SouthEast"}'))!
	assert host.resize_dir == 'SouthEast'
	_ = router.dispatch(ipc.new_message('3', command_window_set_title_bar_style, '{"style":"overlay"}'))!
	assert host.title_bar_style == 'overlay'
	_ = router.dispatch(ipc.new_message('4', command_window_set_hidden_title, '{"hidden":true}'))!
	assert host.hidden_title == true
	_ = router.dispatch(ipc.new_message('5', command_window_set_traffic_light_position, '{"x":12.5,"y":14.0}'))!
	assert host.tl_x == 12.5 && host.tl_y == 14.0

	// #263
	assert router.dispatch(ipc.new_message('6', command_window_theme, '{}'))! == '{"theme":"light"}'
	_ = router.dispatch(ipc.new_message('7', command_window_set_theme, '{"theme":"dark"}'))!
	assert router.dispatch(ipc.new_message('8', command_window_theme, '{}'))! == '{"theme":"dark"}'
	_ = router.dispatch(ipc.new_message('9', command_window_set_close_handler, '{"enabled":true,"timeout_ms":1500}'))!
	assert host.close_enabled && host.close_timeout == 1500
	_ = router.dispatch(ipc.new_message('10', command_window_respond_close_request, '{"request_id":"cr-1","prevent_default":true}'))!
	assert host.last_close_req == 'cr-1' && host.last_close_veto == true

	// #264
	_ = router.dispatch(ipc.new_message('11', command_window_set_progress_bar, '{"status":"normal","progress":42}'))!
	assert host.progress_status == 'normal' && host.progress_val == 42
	_ = router.dispatch(ipc.new_message('12', command_window_set_badge_count, '{"count":7}'))!
	assert (host.badge_count or { 0 }) == 7
	_ = router.dispatch(ipc.new_message('13', command_window_set_badge_label, '{"badge":"NEW"}'))!
	assert (host.badge_label or { '' }) == 'NEW'
	_ = router.dispatch(ipc.new_message('14', command_window_set_overlay_icon, '{"path":"/tmp/ov.ico"}'))!
	assert host.overlay_path == '/tmp/ov.ico'
	_ = router.dispatch(ipc.new_message('15', command_window_request_user_attention, '{"type":"critical"}'))!
	assert host.attention_kind == 'critical'
	_ = router.dispatch(ipc.new_message('16', command_window_set_skip_taskbar, '{"skip":true}'))!
	assert host.skip_taskbar == true

	// #265
	_ = router.dispatch(ipc.new_message('17', command_window_set_effects, '{"effect":"mica"}'))!
	assert host.effect_name == 'mica'
	_ = router.dispatch(ipc.new_message('18', command_window_set_content_protected, '{"protected":true}'))!
	assert host.content_protected == true
	_ = router.dispatch(ipc.new_message('19', command_window_set_background_color, '{"color":"#102030ff"}'))!
	assert host.bg_r == 0x10 && host.bg_g == 0x20 && host.bg_b == 0x30 && host.bg_a == 0xff
	_ = router.dispatch(ipc.new_message('20', command_window_set_cursor_icon, '{"icon":"pointer"}'))!
	assert host.cursor_icon == 'pointer'
	_ = router.dispatch(ipc.new_message('21', command_window_set_cursor_visible, '{"visible":false}'))!
	assert host.cursor_visible == false
	_ = router.dispatch(ipc.new_message('22', command_window_set_cursor_position, '{"x":20,"y":30}'))!
	assert host.cursor_x == 20.0 && host.cursor_y == 30.0
	_ = router.dispatch(ipc.new_message('23', command_window_set_cursor_grab, '{"grab":true}'))!
	assert host.cursor_grab == true
	_ = router.dispatch(ipc.new_message('24', command_window_set_ignore_cursor_events, '{"ignore":true}'))!
	assert host.ignore_cursor == true
	_ = router.dispatch(ipc.new_message('25', command_window_set_visible_on_all_workspaces, '{"visible":true}'))!
	assert host.all_workspaces == true
	_ = router.dispatch(ipc.new_message('26', command_window_set_shadow, '{"shadow":false}'))!
	assert host.shadow == false
	_ = router.dispatch(ipc.new_message('27', command_window_set_simple_fullscreen, '{"fullscreen":true}'))!
	assert host.simple_fullscreen == true

	// #271 Global shortcuts + event forwarding
	mut got_shortcut_ev := ''
	mut ev_ptr := &got_shortcut_ev
	mut bus := ads.event_bus()
	bus.on_event('global_shortcut:triggered', fn [mut ev_ptr] (ev PageEvent) {
		unsafe {
			*ev_ptr = ev.payload
		}
	})
	_ = router.dispatch(ipc.new_message('28', command_global_shortcut_register, '{"shortcut":"Ctrl+Shift+K","id":"palette"}'))!
	assert router.dispatch(ipc.new_message('29', command_global_shortcut_is_registered, '{"id":"palette"}'))! == 'true'
	assert router.dispatch(ipc.new_message('30', command_global_shortcut_list, '{}'))!.contains('palette')
	cb := host.shortcut_cbs['palette'] or { panic('missing palette shortcut callback') }
	cb('palette', 'Ctrl+Shift+K', 'pressed')
	assert got_shortcut_ev.contains('"id":"palette"') && got_shortcut_ev.contains('"state":"pressed"')
	_ = router.dispatch(ipc.new_message('31', command_global_shortcut_unregister, '{"id":"palette"}'))!
	assert router.dispatch(ipc.new_message('32', command_global_shortcut_is_registered, '{"id":"palette"}'))! == 'false'
	_ = router.dispatch(ipc.new_message('33', command_global_shortcut_unregister_all, '{}'))!

	// #271 Autostart
	assert router.dispatch(ipc.new_message('34', command_autostart_is_enabled, '{}'))! == 'false'
	assert router.dispatch(ipc.new_message('35', command_autostart_enable, '{}'))!.contains('"enabled":true')
	assert router.dispatch(ipc.new_message('36', command_autostart_state, '{}'))!.contains('"state":"enabled"')
	assert router.dispatch(ipc.new_message('37', command_autostart_disable, '{}'))!.contains('"enabled":false')

	// #271 Window state & Positioner
	assert router.dispatch(ipc.new_message('38', command_window_state_save, '{"label":"main"}'))!.contains('"maximized":true')
	assert router.dispatch(ipc.new_message('39', command_window_state_get, '{"label":"main"}'))!.contains('"width":800')
	assert router.dispatch(ipc.new_message('40', command_window_state_restore, '{"label":"main"}'))!.contains('"height":600')
	_ = router.dispatch(ipc.new_message('41', command_window_state_clear, '{"label":"main"}'))!
	assert router.dispatch(ipc.new_message('42', command_window_state_get, '{"label":"main"}'))! == 'null'
	assert router.dispatch(ipc.new_message('43', command_positioner_move_window, '{"position":"TopRight"}'))!.contains('"x":100')
	assert host.last_preset == 'TopRight'
}
