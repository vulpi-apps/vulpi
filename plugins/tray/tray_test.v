module tray

import os
import sync
import vulpi.plugins.hosts

struct MockTrayWindowHost {
mut:
	mu      sync.Mutex
	hidden  bool
	shown   bool
	focused bool
}

fn (mut h MockTrayWindowHost) set_window_title(_window_id int, _title string) ! {}

fn (mut h MockTrayWindowHost) show_window(_window_id int) ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	h.shown = true
	h.hidden = false
}

fn (mut h MockTrayWindowHost) hide_window(_window_id int) ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	h.hidden = true
}

fn (mut h MockTrayWindowHost) focus_window(_window_id int) ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	h.focused = true
}

fn (mut h MockTrayWindowHost) is_window_focused(_window_id int) !bool {
	return h.focused
}

fn (mut h MockTrayWindowHost) set_window_size(_window_id int, _w int, _h int, _logical bool) ! {}

fn (mut h MockTrayWindowHost) set_window_position(_window_id int, _x int, _y int, _logical bool) ! {}

fn (mut h MockTrayWindowHost) maximize_window(_window_id int) ! {}

fn (mut h MockTrayWindowHost) unmaximize_window(_window_id int) ! {}

fn (mut h MockTrayWindowHost) minimize_window(_window_id int) ! {}

fn (mut h MockTrayWindowHost) is_window_maximized(_window_id int) !bool {
	return false
}

fn (mut h MockTrayWindowHost) is_window_minimized(_window_id int) !bool {
	return false
}

fn (mut h MockTrayWindowHost) is_window_fullscreen(_window_id int) !bool {
	return false
}

fn (mut h MockTrayWindowHost) set_window_fullscreen(_window_id int, _enabled bool) ! {}

fn (mut h MockTrayWindowHost) window_inner_size(_window_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{}
}

fn (mut h MockTrayWindowHost) window_outer_size(_window_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{}
}

fn (mut h MockTrayWindowHost) window_outer_position(_window_id int) !hosts.WindowPositionPayload {
	return hosts.WindowPositionPayload{}
}

fn (mut h MockTrayWindowHost) window_scale_factor(_window_id int) !f64 {
	return 1.0
}

fn (mut h MockTrayWindowHost) available_monitors(_window_id int) ![]hosts.WindowMonitorPayload {
	return []hosts.WindowMonitorPayload{}
}

fn (mut h MockTrayWindowHost) primary_monitor(_window_id int) !hosts.WindowMonitorPayload {
	return hosts.WindowMonitorPayload{}
}

fn (mut h MockTrayWindowHost) open_devtools(_window_id int) ! {}

fn (mut h MockTrayWindowHost) gdk_backend(_window_id int) string {
	return 'wayland'
}

fn (mut h MockTrayWindowHost) close_window(_window_id int) ! {}

fn sample_png_bytes() []u8 {
	return [u8(0x89), `P`, `N`, `G`, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d]
}

fn test_tray_custom_menu_events_multiple_icons_and_start_hidden() ! {
	mut be := new_memory_backend(TrayHostStatus{
		available: true
		backend:   'sni'
		reason:    'SNI available'
	})
	mut mgr := new_manager_with_backend(be)
	mut wh := &MockTrayWindowHost{}
	mgr.attach_window_host(wh)

	mut seen_events := []TrayEvent{}
	events_ptr := &seen_events
	mut mu := sync.new_mutex()
	mgr.on_event(fn [mut mu, events_ptr] (ev TrayEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*events_ptr) << ev
		}
	})

	menu := [
		hosts.DesktopMenuItem{
			kind:  'action'
			id:    'show'
			label: 'Show Window'
		},
		hosts.DesktopMenuItem{
			kind:     'action'
			id:       'auto_sync'
			label:    'Auto Sync'
			is_check: true
			checked:  false
		},
		hosts.DesktopMenuItem{
			kind: 'separator'
		},
		hosts.DesktopMenuItem{
			kind:     'submenu'
			id:       'status'
			label:    'Status'
			children: [
				hosts.DesktopMenuItem{
					kind:  'action'
					id:    'status.online'
					label: 'Online'
				},
			]
		},
	]

	mut t1 := mgr.create(
		id:           'main'
		icon:         TrayIcon{
			png_bytes:   sample_png_bytes()
			is_template: true
		}
		title:        'Online'
		tooltip:      'Vulpi Tray'
		menu:         menu
		start_hidden: true
	)!
	assert wh.hidden, 'start_hidden must hide the primary window on tray creation'

	// Second simultaneous tray icon.
	mut t2 := mgr.create(
		id:      'sync-badge'
		icon:    TrayIcon{
			rgba:   []u8{len: 4 * 4 * 4, init: 255}
			width:  4
			height: 4
		}
		tooltip: 'Sync Status'
	)!
	assert mgr.list_ids() == ['main', 'sync-badge']

	// Build Linux SNI dbusmenu layout from custom menu.
	layout := build_dbusmenu_layout(menu)
	assert layout.children.len == 4
	assert layout.children[1].toggle_type == 'checkmark'
	assert layout.children[1].toggle_state == 0
	assert layout.children[2].item_type == 'separator'
	assert layout.children[3].children.len == 1

	// Dispatch click, double-click, hover, and checkable menu action events.
	mgr.dispatch_event(TrayEvent{
		tray_id:  'main'
		kind:     .click
		button:   .left
		position: TrayPosition{ x: 100.0, y: 12.0 }
	})!
	mgr.dispatch_event(TrayEvent{
		tray_id: 'main'
		kind:    .double_click
		button:  .left
	})!
	mgr.dispatch_event(TrayEvent{
		tray_id: 'main'
		kind:    .enter
	})!
	mgr.dispatch_event(TrayEvent{
		tray_id:      'main'
		kind:         .menu_action
		menu_item_id: 'auto_sync'
	})!

	mu.lock()
	assert seen_events.len == 4
	assert seen_events[0].kind == .click
	assert seen_events[1].kind == .double_click
	assert seen_events[2].kind == .enter
	assert seen_events[3].kind == .menu_action
	assert seen_events[3].menu_item_id == 'auto_sync'
	assert seen_events[3].checked == true
	mu.unlock()

	// Runtime visibility/title/tooltip updates.
	t1.set_title('Syncing...')!
	t1.set_tooltip('Vulpi - Syncing')!
	t1.set_visible(false)!
	snap := t1.snapshot()!
	assert snap.title == 'Syncing...'
	assert snap.tooltip == 'Vulpi - Syncing'
	assert !snap.visible

	t2.remove()!
	assert mgr.list_ids() == ['main']
}

fn test_tray_worker_thread_updates_icon_and_menu_safely() ! {
	mut be := new_memory_backend(TrayHostStatus{
		available: true
		backend:   'sni'
	})
	mut mgr := new_manager_with_backend(be)
	mgr.set_deferred_main_thread_dispatch(true)
	mut t := mgr.create(id: 'worker-tray', tooltip: 'Initial')!
	assert mgr.drain_main_thread_updates() == 1

	// Update icon, menu, title, tooltip from a background worker thread.
	worker := spawn fn [mut t] () ! {
		t.set_icon(TrayIcon{
			png_bytes:   sample_png_bytes()
			is_template: true
		})!
		t.set_menu([
			hosts.DesktopMenuItem{
				kind:  'action'
				id:    'updated'
				label: 'Updated from worker'
			},
		])!
		t.set_tooltip('Worker updated')!
		t.set_title('2 alerts')!
	}()
	worker.wait()!

	// Main thread drains queued UI updates cleanly.
	drained := mgr.drain_main_thread_updates()
	assert drained == 4

	snap := t.snapshot()!
	assert snap.tooltip == 'Worker updated'
	assert snap.title == '2 alerts'
	assert snap.menu.len == 1
	assert snap.menu[0].id == 'updated'
	assert snap.icon.is_template
}

fn test_tray_reports_missing_linux_tray_host_and_validates_icons() ! {
	$if linux {
		wayland_missing := probe_host_environment({
			'WAYLAND_DISPLAY': 'wayland-0'
		}, false)
		assert !wayland_missing.available
		assert wayland_missing.backend == 'unavailable'
		assert wayland_missing.reason.contains('missing tray host')

		sni_ok := probe_host_environment({
			'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/run/user/1000/bus'
		}, true)
		assert sni_ok.available
		assert sni_ok.backend == 'sni'
	}

	// require_host fails cleanly when no tray host is available.
	mut be := new_memory_backend(TrayHostStatus{
		available: false
		backend:   'unavailable'
		reason:    'missing tray host on Linux'
	})
	mut mgr := new_manager_with_backend(be)
	mut failed := false
	mgr.create(id: 'strict', require_host: true) or {
		failed = err.msg().contains('missing tray host')
	}
	assert failed

	// Invalid PNG bytes and mismatched RGBA dimensions are rejected.
	mut bad_png := false
	TrayIcon{
		png_bytes: [u8(1), 2, 3, 4]
	}.validate() or { bad_png = true }
	assert bad_png

	mut bad_rgba := false
	TrayIcon{
		rgba:   [u8(0), 0, 0]
		width:  2
		height: 2
	}.validate() or { bad_rgba = true }
	assert bad_rgba

	// File loading works for valid PNG files.
	tmp_png := os.join_path(os.temp_dir(), 'vulpi-tray-icon-${os.getpid()}.png')
	os.write_file_array(tmp_png, sample_png_bytes())!
	defer { os.rm(tmp_png) or {} }
	loaded := load_icon_from_file(tmp_png, true)!
	assert loaded.is_template
	assert loaded.png_bytes == sample_png_bytes()
}
