// Window positioning presets and tray-relative placement helpers (`#271`).
module window_state

import vulpi.plugins.hosts

// WindowPositionPreset identifies a well-known monitor or tray-relative placement.
pub enum WindowPositionPreset {
	top_left
	top_right
	bottom_left
	bottom_right
	top_center
	bottom_center
	left_center
	right_center
	center
	tray_left
	tray_bottom_left
	tray_right
	tray_bottom_right
	tray_center
	tray_bottom_center
}

// parse_position_preset parses camelCase, PascalCase, or snake_case preset names.
pub fn parse_position_preset(raw string) !WindowPositionPreset {
	norm := raw.trim_space().to_lower().replace('_', '').replace('-', '')
	return match norm {
		'topleft' { WindowPositionPreset.top_left }
		'topright' { WindowPositionPreset.top_right }
		'bottomleft' { WindowPositionPreset.bottom_left }
		'bottomright' { WindowPositionPreset.bottom_right }
		'topcenter' { WindowPositionPreset.top_center }
		'bottomcenter' { WindowPositionPreset.bottom_center }
		'leftcenter' { WindowPositionPreset.left_center }
		'rightcenter' { WindowPositionPreset.right_center }
		'center' { WindowPositionPreset.center }
		'trayleft' { WindowPositionPreset.tray_left }
		'traybottomleft' { WindowPositionPreset.tray_bottom_left }
		'trayright' { WindowPositionPreset.tray_right }
		'traybottomright' { WindowPositionPreset.tray_bottom_right }
		'traycenter' { WindowPositionPreset.tray_center }
		'traybottomcenter' { WindowPositionPreset.tray_bottom_center }
		else { error('positioner: invalid window position preset "${raw}"') }
	}
}

// compute_window_position computes the clamped `(x, y)` outer coordinates for
// placing a `win_w x win_h` window at `preset` within `monitor`'s work area,
// optionally anchored to `tray_rect` for tray-relative presets.
pub fn compute_window_position(preset WindowPositionPreset, win_w int, win_h int, monitor hosts.WindowMonitorPayload, tray_rect ?hosts.TrayAnchorRect) !hosts.WindowPositionPayload {
	wa := effective_work_area(monitor)
	if wa.width <= 0 || wa.height <= 0 {
		return error('positioner: monitor has empty work area')
	}
	w := if win_w > 0 { win_w } else { 1 }
	h := if win_h > 0 { win_h } else { 1 }
	mut x := wa.x
	mut y := wa.y
	match preset {
		.top_left {
			x = wa.x
			y = wa.y
		}
		.top_right {
			x = wa.x + wa.width - w
			y = wa.y
		}
		.bottom_left {
			x = wa.x
			y = wa.y + wa.height - h
		}
		.bottom_right {
			x = wa.x + wa.width - w
			y = wa.y + wa.height - h
		}
		.top_center {
			x = wa.x + (wa.width - w) / 2
			y = wa.y
		}
		.bottom_center {
			x = wa.x + (wa.width - w) / 2
			y = wa.y + wa.height - h
		}
		.left_center {
			x = wa.x
			y = wa.y + (wa.height - h) / 2
		}
		.right_center {
			x = wa.x + wa.width - w
			y = wa.y + (wa.height - h) / 2
		}
		.center {
			x = wa.x + (wa.width - w) / 2
			y = wa.y + (wa.height - h) / 2
		}
		.tray_left, .tray_bottom_left, .tray_right, .tray_bottom_right, .tray_center,
		.tray_bottom_center {
			tr := tray_rect or {
				return error('positioner: tray-relative preset requires tray_rect coordinates')
			}
			is_bottom := preset in [.tray_bottom_left, .tray_bottom_right, .tray_bottom_center]
			// Place below tray icon when tray is near top of screen, above when near bottom.
			tray_center_y := tr.y + tr.height / 2.0
			screen_mid_y := f64(wa.y) + f64(wa.height) / 2.0
			if is_bottom {
				y = int(tr.y + tr.height)
			} else if tray_center_y > screen_mid_y {
				y = int(tr.y) - h
			} else {
				y = int(tr.y + tr.height)
			}
			match preset {
				.tray_left, .tray_bottom_left {
					x = int(tr.x)
				}
				.tray_right, .tray_bottom_right {
					x = int(tr.x + tr.width) - w
				}
				else {
					x = int(tr.x + tr.width / 2.0) - w / 2
				}
			}
		}
	}
	// Clamp inside monitor work area so the window never goes off screen.
	if x + w > wa.x + wa.width {
		x = wa.x + wa.width - w
	}
	if y + h > wa.y + wa.height {
		y = wa.y + wa.height - h
	}
	if x < wa.x {
		x = wa.x
	}
	if y < wa.y {
		y = wa.y
	}
	return hosts.WindowPositionPayload{
		x: x
		y: y
	}
}
