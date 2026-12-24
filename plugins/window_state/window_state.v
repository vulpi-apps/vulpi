// Module vulpi.plugins.window_state persists and restores per-window size,
// position, maximized, fullscreen, visibility, and decorations across app
// restarts, validating restored bounds against currently connected monitors.
module window_state

import json2
import os
import sync
import vulpi.plugins.hosts

// SavedWindowState is a persisted snapshot of one window's geometry and flags.
// Intentionally not named `WindowState` to avoid V `x.json2` enum collisions (`V-10`).
pub struct SavedWindowState {
pub:
	label        string
	x            int
	y            int
	width        int
	height       int
	has_position bool
	maximized    bool
	fullscreen   bool
	visible      bool = true
	decorations  bool = true
}

// to_host_payload converts a `SavedWindowState` to `hosts.SavedWindowStatePayload`.
pub fn (s SavedWindowState) to_host_payload() hosts.SavedWindowStatePayload {
	return hosts.SavedWindowStatePayload{
		label:        s.label
		x:            s.x
		y:            s.y
		width:        s.width
		height:       s.height
		has_position: s.has_position
		maximized:    s.maximized
		fullscreen:   s.fullscreen
		visible:      s.visible
		decorations:  s.decorations
	}
}

// from_host_payload builds a `SavedWindowState` from `hosts.SavedWindowStatePayload`.
pub fn from_host_payload(p hosts.SavedWindowStatePayload) SavedWindowState {
	return SavedWindowState{
		label:        p.label
		x:            p.x
		y:            p.y
		width:        p.width
		height:       p.height
		has_position: p.has_position
		maximized:    p.maximized
		fullscreen:   p.fullscreen
		visible:      p.visible
		decorations:  p.decorations
	}
}

// validate rejects out-of-range dimensions or coordinates.
pub fn (s SavedWindowState) validate() ! {
	if s.label.trim_space() == '' {
		return error('window_state: window label must not be empty')
	}
	if s.width < 1 || s.width > 16384 || s.height < 1 || s.height > 16384 {
		return error('window_state: invalid dimensions (${s.width}x${s.height})')
	}
	if s.x < -100000 || s.x > 100000 || s.y < -100000 || s.y > 100000 {
		return error('window_state: invalid coordinates (${s.x},${s.y})')
	}
}

fn effective_work_area(m hosts.WindowMonitorPayload) hosts.MonitorWorkArea {
	if m.work_area.width > 0 && m.work_area.height > 0 {
		return m.work_area
	}
	return hosts.MonitorWorkArea{
		x:      m.x
		y:      m.y
		width:  m.width
		height: m.height
	}
}

fn overlap_area(ax int, ay int, aw int, ah int, bx int, by int, bw int, bh int) i64 {
	x1 := if ax > bx { ax } else { bx }
	y1 := if ay > by { ay } else { by }
	x2 := if ax + aw < bx + bw { ax + aw } else { bx + bw }
	y2 := if ay + ah < by + bh { ay + ah } else { by + bh }
	if x2 <= x1 || y2 <= y1 {
		return 0
	}
	return i64(x2 - x1) * i64(y2 - y1)
}

// clamp_to_monitors validates `state` against the currently connected `monitors`.
// If the saved position lies on a disconnected monitor (no meaningful overlap),
// it relocates and clamps the window into the primary (or first) monitor's work area.
pub fn clamp_to_monitors(state SavedWindowState, monitors []hosts.WindowMonitorPayload) SavedWindowState {
	if monitors.len == 0 {
		return state
	}
	mut primary := monitors[0]
	for m in monitors {
		if m.is_primary {
			primary = m
			break
		}
	}
	mut target := primary
	mut best_overlap := i64(0)
	if state.has_position {
		for m in monitors {
			wa := effective_work_area(m)
			ov := overlap_area(state.x, state.y, state.width, state.height, wa.x, wa.y, wa.width,
				wa.height)
			if ov > best_overlap {
				best_overlap = ov
				target = m
			}
		}
	}
	wa := effective_work_area(target)
	if wa.width <= 0 || wa.height <= 0 {
		return state
	}
	mut w := state.width
	mut h := state.height
	if w > wa.width {
		w = wa.width
	}
	if h > wa.height {
		h = wa.height
	}
	if w < 1 {
		w = 1
	}
	if h < 1 {
		h = 1
	}
	if !state.has_position {
		return SavedWindowState{
			...state
			width:  w
			height: h
		}
	}
	// Require at least 48x48 visible pixels on some connected monitor; otherwise re-center on primary.
	min_visible := i64(48 * 48)
	mut x := state.x
	mut y := state.y
	if best_overlap < min_visible {
		x = wa.x + (wa.width - w) / 2
		y = wa.y + (wa.height - h) / 2
	}
	if x < wa.x {
		x = wa.x
	}
	if y < wa.y {
		y = wa.y
	}
	if x + w > wa.x + wa.width {
		x = wa.x + wa.width - w
	}
	if y + h > wa.y + wa.height {
		y = wa.y + wa.height - h
	}
	return SavedWindowState{
		...state
		x:            x
		y:            y
		width:        w
		height:       h
		has_position: true
	}
}

// default_state_file_path returns the OS-standard per-app path for `window-state.json`.
pub fn default_state_file_path(app_id string) string {
	clean := if app_id.trim_space() != '' { app_id.trim_space() } else { 'vulpi' }
	mut safe := []u8{cap: clean.len}
	for ch in clean.bytes() {
		if (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
			|| (ch >= `0` && ch <= `9`) || ch in [`.`, `-`, `_`] {
			safe << ch
		} else {
			safe << `_`
		}
	}
	id_dir := safe.bytestr().trim('.')
	dir_name := if id_dir != '' { id_dir } else { 'vulpi' }
	$if windows {
		base := os.getenv_opt('LOCALAPPDATA') or { os.config_dir() or { os.temp_dir() } }
		return os.join_path(base, dir_name, 'window-state.json')
	} $else $if darwin {
		home := os.home_dir()
		return os.join_path(home, 'Library', 'Application Support', dir_name, 'window-state.json')
	} $else {
		xdg := os.getenv_opt('XDG_CONFIG_HOME') or { '' }
		base := if xdg != '' { xdg } else { os.join_path(os.home_dir(), '.config') }
		return os.join_path(base, dir_name, 'window-state.json')
	}
}

// Store persists per-label `SavedWindowState` snapshots in memory and on disk.
@[heap]
pub struct Store {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	path    string
	entries map[string]SavedWindowState
}

// new_store creates a `Store` backed by `file_path` (empty = in-memory only)
// and loads any existing snapshots from disk.
pub fn new_store(file_path string) &Store {
	mut s := &Store{
		mu:   sync.new_mutex()
		path: file_path.trim_space()
	}
	s.load_from_disk() or {}
	return s
}

// load_from_disk reloads saved window states from `s.path`.
pub fn (mut s Store) load_from_disk() ! {
	s.mu.lock()
	path := s.path
	s.mu.unlock()
	if path == '' || !os.exists(path) {
		return
	}
	raw := os.read_file(path)!
	trimmed := raw.trim_space()
	if trimmed == '' {
		return
	}
	root := json2.decode[json2.Any](trimmed)!
	m := root.as_map()
	mut loaded := map[string]SavedWindowState{}
	for label, val in m {
		vm := val.as_map()
		st := SavedWindowState{
			label:        label
			x:            as_int_or(vm, 'x', 0)
			y:            as_int_or(vm, 'y', 0)
			width:        as_int_or(vm, 'width', 800)
			height:       as_int_or(vm, 'height', 600)
			has_position: as_bool_or(vm, 'has_position', false)
			maximized:    as_bool_or(vm, 'maximized', false)
			fullscreen:   as_bool_or(vm, 'fullscreen', false)
			visible:      as_bool_or(vm, 'visible', true)
			decorations:  as_bool_or(vm, 'decorations', true)
		}
		st.validate() or { continue }
		loaded[label] = st
	}
	s.mu.lock()
	s.entries = loaded.move()
	s.mu.unlock()
}

// save_to_disk atomically writes all stored window states to `s.path`.
pub fn (mut s Store) save_to_disk() ! {
	s.mu.lock()
	path := s.path
	snapshot := s.entries.clone()
	s.mu.unlock()
	if path == '' {
		return
	}
	parent := os.dir(path)
	if parent != '' && parent != '.' {
		os.mkdir_all(parent)!
	}
	mut out_map := map[string]json2.Any{}
	for label, st in snapshot {
		mut entry := map[string]json2.Any{}
		entry['label'] = json2.Any(st.label)
		entry['x'] = json2.Any(st.x)
		entry['y'] = json2.Any(st.y)
		entry['width'] = json2.Any(st.width)
		entry['height'] = json2.Any(st.height)
		entry['has_position'] = json2.Any(st.has_position)
		entry['maximized'] = json2.Any(st.maximized)
		entry['fullscreen'] = json2.Any(st.fullscreen)
		entry['visible'] = json2.Any(st.visible)
		entry['decorations'] = json2.Any(st.decorations)
		out_map[label] = json2.Any(entry)
	}
	encoded := json2.Any(out_map).json_str()
	tmp := '${path}.tmp.${os.getpid()}'
	os.write_file(tmp, encoded)!
	os.mv(tmp, path) or {
		os.rm(tmp) or {}
		return err
	}
}

// put validates and stores `state` under `state.label`, then flushes to disk.
pub fn (mut s Store) put(state SavedWindowState) ! {
	state.validate()!
	s.mu.lock()
	s.entries[state.label] = state
	s.mu.unlock()
	s.save_to_disk()!
}

// get returns the saved state for `label`, or `none`.
pub fn (mut s Store) get(label string) ?SavedWindowState {
	s.mu.lock()
	defer { s.mu.unlock() }
	if st := s.entries[label] {
		return st
	}
	return none
}

// clear removes the saved state for `label` (or all labels when `label == ''`),
// then flushes to disk.
pub fn (mut s Store) clear(label string) ! {
	s.mu.lock()
	if label.trim_space() == '' {
		s.entries.clear()
	} else {
		s.entries.delete(label.trim_space())
	}
	s.mu.unlock()
	s.save_to_disk()!
}

fn as_int_or(m map[string]json2.Any, key string, fallback int) int {
	if v := m[key] {
		return match v {
			int { v }
			i64 { int(v) }
			u64 { int(v) }
			f64 { int(v) }
			else { fallback }
		}
	}
	return fallback
}

fn as_bool_or(m map[string]json2.Any, key string, fallback bool) bool {
	if v := m[key] {
		if v is bool {
			return v
		}
	}
	return fallback
}
