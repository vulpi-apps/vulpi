module window_state

import os
import vulpi.plugins.hosts

fn test_window_state_persistence_and_disconnected_monitor_clamping() {
	tmp := os.join_path(os.temp_dir(), 'vulpi-window-state-test-${os.getpid()}.json')
	defer { os.rm(tmp) or {} }

	mut store := new_store(tmp)
	saved := SavedWindowState{
		label:        'main'
		x:            2600
		y:            200
		width:        900
		height:       700
		has_position: true
		maximized:    true
		fullscreen:   false
		visible:      true
		decorations:  true
	}
	store.put(saved)!

	// Reload from disk in a fresh store instance (simulates app restart).
	mut reloaded := new_store(tmp)
	got := reloaded.get('main') or {
		assert false, 'expected saved main window state'
		return
	}
	assert got.x == 2600 && got.y == 200 && got.width == 900 && got.height == 700
	assert got.maximized == true && got.visible == true && got.decorations == true

	// Simulate secondary monitor disconnected: only primary 1920x1080 remains.
	monitors := [
		hosts.WindowMonitorPayload{
			name:       'Primary'
			x:          0
			y:          0
			width:      1920
			height:     1080
			is_primary: true
			work_area:  hosts.MonitorWorkArea{
				x:      0
				y:      32
				width:  1920
				height: 1008
			}
		},
	]
	clamped := clamp_to_monitors(got, monitors)
	assert clamped.x >= 0 && clamped.x + clamped.width <= 1920
	assert clamped.y >= 32 && clamped.y + clamped.height <= 1040
	assert clamped.maximized == true

	reloaded.clear('main')!
	assert reloaded.get('main') == none
}

fn test_positioner_monitor_and_tray_presets() {
	mon := hosts.WindowMonitorPayload{
		name:       'Primary'
		x:          0
		y:          0
		width:      1920
		height:     1080
		is_primary: true
		work_area:  hosts.MonitorWorkArea{
			x:      0
			y:      40
			width:  1920
			height: 1000
		}
	}

	tl := compute_window_position(parse_position_preset('TopLeft')!, 400, 300, mon, none)!
	assert tl.x == 0 && tl.y == 40

	tr := compute_window_position(parse_position_preset('TopRight')!, 400, 300, mon, none)!
	assert tr.x == 1520 && tr.y == 40

	br := compute_window_position(parse_position_preset('bottom_right')!, 400, 300, mon, none)!
	assert br.x == 1520 && br.y == 740

	ctr := compute_window_position(parse_position_preset('Center')!, 400, 300, mon, none)!
	assert ctr.x == 760 && ctr.y == 390

	// Tray icon near bottom-right taskbar: TrayCenter places popover above tray and clamps right edge.
	tray := hosts.TrayAnchorRect{
		x:      1860
		y:      1040
		width:  24
		height: 24
	}
	tp := compute_window_position(parse_position_preset('TrayCenter')!, 300, 200, mon, tray)!
	assert tp.x == 1620
	assert tp.y == 840

	// Tray preset without tray_rect fails cleanly.
	if _ := compute_window_position(.tray_center, 300, 200, mon, none) {
		assert false, 'expected tray_rect requirement error'
	}
}
