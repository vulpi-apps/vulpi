// Wave 4 Track 1 runtime integration (`#262`-`#265`, `#271`):
//   - Custom title bar, drag, resize drag, theme, taskbar/dock, and advanced window attributes
//   - Close-requested page handshake with timeout veto/allow
//   - Window destroyed broadcast to peer windows
//   - Native global shortcuts with main-thread callback delivery (no polling)
//   - Native autostart wiring
//   - Automatic persistent window state restore/save and monitor clamping
//   - Positioner presets and tray-relative placement
module runtime

import json2
import sync
import time
import vulpi.plugins.hosts
import vulpi.plugins.window_state
import vulpi.webview

const default_close_request_timeout_ms = 2000
const min_close_request_timeout_ms = 100
const max_close_request_timeout_ms = 10000

struct CloseHandlerEntry {
mut:
	enabled    bool
	timeout_ms int = default_close_request_timeout_ms
}

struct PendingCloseRequest {
	request_id string
	window_id  int
	label      string
mut:
	settled bool
}

// Wave4RuntimeState holds per-backend state for Wave 4 Track 1 runtime wiring.
@[heap]
struct Wave4RuntimeState {
mut:
	mu             &sync.Mutex = sync.new_mutex()
	close_handlers map[int]CloseHandlerEntry
	pending_closes map[string]PendingCloseRequest
	force_closing  map[int]bool
	next_close_seq u64 = 1
	shortcuts      map[string]webview.GlobalShortcut
	state_store    &window_state.Store = unsafe { nil }
	// Optional test hook invoked instead of native `destroy_window` when a
	// close request is allowed or times out.
	on_force_close ?fn (window_id int)
}

fn (mut b WebviewBackend) wave4_state() &Wave4RuntimeState {
	b.mu.lock()
	if isnil(b.w4) {
		b.w4 = &Wave4RuntimeState{
			mu: sync.new_mutex()
		}
	}
	w4 := b.w4
	b.mu.unlock()
	return w4
}

fn (mut b WebviewBackend) ensure_window_state_store() &window_state.Store {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	if isnil(w4.state_store) {
		path := if b.cfg.window_state_path.trim_space() != '' {
			b.cfg.window_state_path.trim_space()
		} else {
			window_state.default_state_file_path(b.effective_app_id())
		}
		w4.state_store = window_state.new_store(path)
	}
	store := w4.state_store
	w4.mu.unlock()
	return store
}

// set_window_state_store attaches a custom `window_state.Store` (e.g. in-memory for tests).
pub fn (mut b WebviewBackend) set_window_state_store(store &window_state.Store) {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	w4.state_store = unsafe { store }
	w4.mu.unlock()
}

// apply_saved_window_state_to_config overlays persisted window state for `label`
// onto `cfg` before window creation/show when `b.cfg.window_state` is enabled.
fn (mut b WebviewBackend) apply_saved_window_state_to_config(label string, cfg webview.Config) webview.Config {
	if !b.cfg.window_state {
		return cfg
	}
	mut store := b.ensure_window_state_store()
	saved := store.get(label) or { return cfg }
	monitors := b.available_monitors_for_clamping()
	clamped := window_state.clamp_to_monitors(saved, monitors)
	return webview.Config{
		...cfg
		width:        clamped.width
		height:       clamped.height
		x:            clamped.x
		y:            clamped.y
		has_position: clamped.has_position
		center:       if clamped.has_position { false } else { cfg.center }
		maximized:    clamped.maximized
		fullscreen:   clamped.fullscreen
		visible:      clamped.visible
		decorations:  clamped.decorations
	}
}

fn (mut b WebviewBackend) available_monitors_for_clamping() []hosts.WindowMonitorPayload {
	mons := b.available_monitors(0) or { return []hosts.WindowMonitorPayload{} }
	mut out := []hosts.WindowMonitorPayload{cap: mons.len}
	for m in mons {
		out << hosts.WindowMonitorPayload{
			name:         m.name
			x:            m.x
			y:            m.y
			width:        m.width
			height:       m.height
			scale_factor: m.scale_factor
			is_primary:   m.is_primary
			work_area:    hosts.MonitorWorkArea{
				x:      m.work_area.x
				y:      m.work_area.y
				width:  m.work_area.width
				height: m.work_area.height
			}
		}
	}
	return out
}

// handle_window_close_requested evaluates V hooks and page close-requested
// listeners (with timeout). Returns true to veto the immediate OS close.
pub fn (mut b WebviewBackend) handle_window_close_requested(id int, label string) bool {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	if w4.force_closing[id] {
		w4.force_closing.delete(id)
		w4.mu.unlock()
		return false
	}
	entry := w4.close_handlers[id] or { CloseHandlerEntry{} }
	w4.mu.unlock()

	if cb := b.cfg.on_close_requested {
		if cb(id) {
			return true
		}
	}
	if !entry.enabled {
		return false
	}

	timeout_ms := clamp_close_timeout(entry.timeout_ms)
	w4.mu.lock()
	seq := w4.next_close_seq
	w4.next_close_seq++
	req_id := 'close-${id}-${seq}'
	w4.pending_closes[req_id] = PendingCloseRequest{
		request_id: req_id
		window_id:  id
		label:      label
	}
	w4.mu.unlock()

	payload := json2.encode(webview.WindowCloseRequestedEvent{
		request_id: req_id
		window_id:  id
		label:      label
	})
	b.emit_event(id, webview.window_close_requested_event, payload) or {}

	mut b_ref := &b
	spawn fn [mut b_ref, req_id, id, timeout_ms] () {
		time.sleep(time.Duration(timeout_ms) * time.millisecond)
		b_ref.expire_close_request(req_id, id)
	}()
	return true
}

fn clamp_close_timeout(ms int) int {
	if ms <= 0 {
		return default_close_request_timeout_ms
	}
	if ms < min_close_request_timeout_ms {
		return min_close_request_timeout_ms
	}
	if ms > max_close_request_timeout_ms {
		return max_close_request_timeout_ms
	}
	return ms
}

fn (mut b WebviewBackend) expire_close_request(req_id string, window_id int) {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	req := w4.pending_closes[req_id] or {
		w4.mu.unlock()
		return
	}
	if req.settled {
		w4.mu.unlock()
		return
	}
	w4.pending_closes.delete(req_id)
	w4.force_closing[window_id] = true
	hook := w4.on_force_close
	w4.mu.unlock()

	if cb := hook {
		cb(window_id)
		return
	}
	mut b_ref := &b
	webview.dispatch_main(fn [mut b_ref, window_id] () {
		b_ref.destroy_window(window_id) or {}
	}) or {
		b.destroy_window(window_id) or {}
	}
}

// set_window_close_handler enables or disables page close-requested interception
// with a bounded timeout so hung pages cannot prevent window closure.
pub fn (mut b WebviewBackend) set_window_close_handler(window_id int, enabled bool, timeout_ms int) ! {
	resolved := b.resolve_window_id(window_id) or { window_id }
	mut w4 := b.wave4_state()
	w4.mu.lock()
	defer { w4.mu.unlock() }
	if !enabled {
		w4.close_handlers.delete(resolved)
		return
	}
	w4.close_handlers[resolved] = CloseHandlerEntry{
		enabled:    true
		timeout_ms: clamp_close_timeout(timeout_ms)
	}
}

// respond_window_close_request settles a pending `window:close_requested` handshake.
pub fn (mut b WebviewBackend) respond_window_close_request(window_id int, request_id string, prevent_default bool) ! {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	req := w4.pending_closes[request_id] or {
		w4.mu.unlock()
		return error('vulpi.runtime: unknown or expired close request "${request_id}"')
	}
	w4.pending_closes.delete(request_id)
	target_id := if req.window_id > 0 { req.window_id } else { window_id }
	hook := w4.on_force_close
	if !prevent_default {
		w4.force_closing[target_id] = true
	}
	w4.mu.unlock()

	if prevent_default {
		return
	}
	if cb := hook {
		cb(target_id)
		return
	}
	mut b_ref := &b
	webview.dispatch_main(fn [mut b_ref, target_id] () {
		b_ref.destroy_window(target_id) or {}
	}) or {
		b.destroy_window(target_id) or {}
	}
}

// broadcast_window_destroyed emits `window:destroyed` to all other open windows.
fn (mut b WebviewBackend) broadcast_window_destroyed(closed_id int, label string) {
	payload := json2.encode(webview.WindowDestroyedEvent{
		window_id: closed_id
		label:     label
	})
	infos := b.list_windows()
	for info in infos {
		if info.window_id != closed_id {
			b.emit_event(info.window_id, webview.window_destroyed_event, payload) or {}
		}
	}
	b.mu.lock()
	app_ptr := b.lifecycle_app
	b.mu.unlock()
	if app_ptr != unsafe { nil } {
		mut app := unsafe { app_ptr }
		app.emit(webview.window_destroyed_event, payload) or {}
	}
}

fn (mut b WebviewBackend) cleanup_wave4_window_state(id int) {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	w4.close_handlers.delete(id)
	w4.force_closing.delete(id)
	mut to_drop := []string{}
	for k, req in w4.pending_closes {
		if req.window_id == id {
			to_drop << k
		}
	}
	for k in to_drop {
		w4.pending_closes.delete(k)
	}
	w4.mu.unlock()
}

fn (mut b WebviewBackend) cleanup_wave4_shutdown() {
	b.unregister_all_global_shortcuts() or {}
}

// --- WindowPolishHost methods on WebviewBackend ---

fn (mut b WebviewBackend) get_polish_view(window_id int) !webview.WindowPolishHost {
	resolved := b.resolve_window_id(window_id)!
	b.mu.lock()
	view := b.views[resolved] or {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${resolved}')
	}
	b.mu.unlock()
	if view is webview.WindowPolishHost {
		return view
	}
	return error('vulpi.runtime: active webview backend does not implement WindowPolishHost')
}

// start_window_dragging forwards `start_window_dragging` through `WebviewBackend`.
pub fn (mut b WebviewBackend) start_window_dragging(window_id int) ! {
	view := b.get_polish_view(window_id)!
	view.start_dragging()!
}

// start_window_resize_dragging forwards `start_window_resize_dragging` through `WebviewBackend`.
pub fn (mut b WebviewBackend) start_window_resize_dragging(window_id int, direction string) ! {
	dir := webview.parse_resize_direction(direction)!
	view := b.get_polish_view(window_id)!
	view.start_resize_dragging(dir)!
}

// set_window_title_bar_style forwards `set_window_title_bar_style` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_title_bar_style(window_id int, style string) ! {
	parsed := webview.parse_title_bar_style(style)!
	view := b.get_polish_view(window_id)!
	view.set_title_bar_style(parsed)!
}

// set_window_hidden_title forwards `set_window_hidden_title` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_hidden_title(window_id int, hidden bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_hidden_title(hidden)!
}

// set_window_traffic_light_position forwards `set_window_traffic_light_position` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_traffic_light_position(window_id int, x f64, y f64) ! {
	view := b.get_polish_view(window_id)!
	view.set_traffic_light_position(x, y)!
}

// window_theme forwards `window_theme` through `WebviewBackend`.
pub fn (mut b WebviewBackend) window_theme(window_id int) !string {
	view := b.get_polish_view(window_id)!
	t := view.theme()!
	return t.theme_name()
}

// set_window_theme forwards `set_window_theme` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_theme(window_id int, theme string) ! {
	parsed := webview.parse_window_theme(theme)!
	view := b.get_polish_view(window_id)!
	view.set_theme(parsed)!
}

// set_window_progress_bar forwards `set_window_progress_bar` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_progress_bar(window_id int, status string, progress int, has_progress bool) ! {
	st := webview.parse_progress_bar_status(status)!
	view := b.get_polish_view(window_id)!
	view.set_progress_bar(webview.ProgressBarState{
		status:       st
		progress:     progress
		has_progress: has_progress
	})!
}

// set_window_badge_count forwards `set_window_badge_count` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_badge_count(window_id int, count ?int) ! {
	view := b.get_polish_view(window_id)!
	view.set_badge_count(count)!
}

// set_window_badge_label forwards `set_window_badge_label` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_badge_label(window_id int, label ?string) ! {
	view := b.get_polish_view(window_id)!
	view.set_badge_label(label)!
}

// set_window_overlay_icon forwards `set_window_overlay_icon` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_overlay_icon(window_id int, icon ?hosts.WindowIconInput) ! {
	view := b.get_polish_view(window_id)!
	mut wv_icon := ?webview.WindowIcon(none)
	if ic := icon {
		wv_icon = webview.WindowIcon{
			path:   ic.path
			rgba:   ic.rgba
			width:  ic.width
			height: ic.height
		}
	}
	view.set_overlay_icon(wv_icon)!
}

// request_window_user_attention forwards `request_window_user_attention` through `WebviewBackend`.
pub fn (mut b WebviewBackend) request_window_user_attention(window_id int, kind string) ! {
	parsed := webview.parse_attention_type(kind)!
	view := b.get_polish_view(window_id)!
	view.request_user_attention(parsed)!
}

// set_window_skip_taskbar forwards `set_window_skip_taskbar` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_skip_taskbar(window_id int, skip bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_skip_taskbar(skip)!
}

// set_window_effects forwards `set_window_effects` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_effects(window_id int, effect string, radius f64, state string) ! {
	eff := webview.parse_window_effect(effect)!
	view := b.get_polish_view(window_id)!
	view.set_effects(webview.WindowEffectsConfig{
		effect: eff
		radius: radius
		state:  if state != '' { state } else { 'follows_window_active_state' }
	})!
}

// set_window_content_protected forwards `set_window_content_protected` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_content_protected(window_id int, enabled bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_content_protected(enabled)!
}

// set_window_background_color forwards `set_window_background_color` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_background_color(window_id int, r u8, g u8, b_ch u8, a u8) ! {
	view := b.get_polish_view(window_id)!
	view.set_background_color(webview.RgbaColor{
		r:   r
		g:   g
		b:   b_ch
		a:   a
		set: true
	})!
}

// set_window_cursor_icon forwards `set_window_cursor_icon` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_cursor_icon(window_id int, icon string) ! {
	view := b.get_polish_view(window_id)!
	view.set_cursor_icon(icon)!
}

// set_window_cursor_visible forwards `set_window_cursor_visible` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_cursor_visible(window_id int, visible bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_cursor_visible(visible)!
}

// set_window_cursor_position forwards `set_window_cursor_position` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_cursor_position(window_id int, x f64, y f64, logical bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_cursor_position(x, y, logical)!
}

// set_window_cursor_grab forwards `set_window_cursor_grab` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_cursor_grab(window_id int, grab bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_cursor_grab(grab)!
}

// set_window_ignore_cursor_events forwards `set_window_ignore_cursor_events` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_ignore_cursor_events(window_id int, ignore bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_ignore_cursor_events(ignore)!
}

// set_window_visible_on_all_workspaces forwards `set_window_visible_on_all_workspaces` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_visible_on_all_workspaces(window_id int, visible bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_visible_on_all_workspaces(visible)!
}

// set_window_shadow forwards `set_window_shadow` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_shadow(window_id int, enabled bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_shadow(enabled)!
}

// set_window_simple_fullscreen forwards `set_window_simple_fullscreen` through `WebviewBackend`.
pub fn (mut b WebviewBackend) set_window_simple_fullscreen(window_id int, enabled bool) ! {
	view := b.get_polish_view(window_id)!
	view.set_simple_fullscreen(enabled)!
}

// --- PositionerHost on WebviewBackend ---

// move_window_to_position forwards `move_window_to_position` through `WebviewBackend`.
pub fn (mut b WebviewBackend) move_window_to_position(window_id int, preset_str string, tray_rect ?hosts.TrayAnchorRect) !hosts.WindowPositionPayload {
	preset := window_state.parse_position_preset(preset_str)!
	sz := b.window_outer_size(window_id)!
	mon := b.primary_monitor(window_id)!
	mon_payload := hosts.WindowMonitorPayload{
		name:         mon.name
		x:            mon.x
		y:            mon.y
		width:        mon.width
		height:       mon.height
		scale_factor: mon.scale_factor
		is_primary:   mon.is_primary
		work_area:    hosts.MonitorWorkArea{
			x:      mon.work_area.x
			y:      mon.work_area.y
			width:  mon.work_area.width
			height: mon.work_area.height
		}
	}
	pos := window_state.compute_window_position(preset, sz.width, sz.height, mon_payload,
		tray_rect)!
	b.set_window_position(window_id, pos.x, pos.y, false)!
	return pos
}

// --- WindowStateHost on WebviewBackend ---

// save_window_state forwards `save_window_state` through `WebviewBackend`.
pub fn (mut b WebviewBackend) save_window_state(window_id int, label string) !hosts.SavedWindowStatePayload {
	resolved := b.resolve_window_id(window_id) or { 0 }
	eff_label := if label.trim_space() != '' {
		label.trim_space()
	} else {
		b.mu.lock()
		l := b.labels[resolved] or { 'main' }
		b.mu.unlock()
		l
	}
	mut width := b.cfg.min_width
	mut height := b.cfg.min_height
	mut x := 0
	mut y := 0
	mut has_pos := false
	mut maximized := false
	mut fullscreen := false
	mut visible := true
	mut decorations := true

	if resolved > 0 {
		if sz := b.window_outer_size(resolved) {
			if sz.width > 0 && sz.height > 0 {
				width = sz.width
				height = sz.height
			}
		}
		if pos := b.window_outer_position(resolved) {
			x = pos.x
			y = pos.y
			has_pos = true
		}
		maximized = b.is_window_maximized(resolved) or { false }
		fullscreen = b.is_window_fullscreen(resolved) or { false }
		visible = b.is_window_visible(resolved) or { true }
		b.mu.lock()
		if w := b.windows[resolved] {
			decorations = w.decorations
			if width <= 0 {
				width = w.config.width
			}
			if height <= 0 {
				height = w.config.height
			}
		}
		b.mu.unlock()
	}
	if width <= 0 {
		width = 800
	}
	if height <= 0 {
		height = 600
	}
	st := window_state.SavedWindowState{
		label:        eff_label
		x:            x
		y:            y
		width:        width
		height:       height
		has_position: has_pos
		maximized:    maximized
		fullscreen:   fullscreen
		visible:      visible
		decorations:  decorations
	}
	mut store := b.ensure_window_state_store()
	store.put(st)!
	return st.to_host_payload()
}

// restore_window_state forwards `restore_window_state` through `WebviewBackend`.
pub fn (mut b WebviewBackend) restore_window_state(window_id int, label string) !hosts.SavedWindowStatePayload {
	resolved := b.resolve_window_id(window_id) or { 0 }
	eff_label := if label.trim_space() != '' {
		label.trim_space()
	} else {
		b.mu.lock()
		l := b.labels[resolved] or { 'main' }
		b.mu.unlock()
		l
	}
	mut store := b.ensure_window_state_store()
	saved := store.get(eff_label) or {
		return error('vulpi.runtime: no saved window state for "${eff_label}"')
	}
	clamped := window_state.clamp_to_monitors(saved, b.available_monitors_for_clamping())
	if resolved > 0 {
		b.set_window_decorations(resolved, clamped.decorations) or {}
		b.set_window_size(resolved, clamped.width, clamped.height, false) or {}
		if clamped.has_position {
			b.set_window_position(resolved, clamped.x, clamped.y, false) or {}
		}
		if clamped.maximized {
			b.maximize_window(resolved) or {}
		} else {
			b.unmaximize_window(resolved) or {}
		}
		if clamped.fullscreen {
			b.set_window_fullscreen(resolved, true) or {}
		}
		if clamped.visible {
			b.show_window(resolved) or {}
		} else {
			b.hide_window(resolved) or {}
		}
	}
	return clamped.to_host_payload()
}

// get_window_state forwards `get_window_state` through `WebviewBackend`.
pub fn (mut b WebviewBackend) get_window_state(label string) ?hosts.SavedWindowStatePayload {
	mut store := b.ensure_window_state_store()
	if st := store.get(label) {
		return st.to_host_payload()
	}
	return none
}

// clear_window_state forwards `clear_window_state` through `WebviewBackend`.
pub fn (mut b WebviewBackend) clear_window_state(label string) ! {
	mut store := b.ensure_window_state_store()
	store.clear(label)!
}

// --- GlobalShortcutHost on WebviewBackend ---

// register_global_shortcut forwards `register_global_shortcut` through `WebviewBackend`.
pub fn (mut b WebviewBackend) register_global_shortcut(spec hosts.GlobalShortcutSpec, cb hosts.ShortcutTriggerFn) !string {
	mut w4 := b.wave4_state()
	shortcut_str := spec.shortcut
	sc := webview.register_global_shortcut_with_callback(webview.ShortcutOptions{
		id:          spec.id
		description: spec.description
		key:         spec.key
		ctrl:        spec.ctrl
		alt:         spec.alt
		shift:       spec.shift
		meta:        spec.meta
	}, fn [cb, shortcut_str] (id string, state webview.ShortcutEventState) {
		st := if state == .released { 'released' } else { 'pressed' }
		cb(id, shortcut_str, st)
	})!
	st := sc.state() or { webview.ShortcutState.pending }
	w4.mu.lock()
	w4.shortcuts[spec.id] = sc
	w4.mu.unlock()
	return match st {
		.registered { 'registered' }
		.pending { 'pending' }
		.failed { 'failed' }
	}
}

// unregister_global_shortcut forwards `unregister_global_shortcut` through `WebviewBackend`.
pub fn (mut b WebviewBackend) unregister_global_shortcut(id string) ! {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	mut sc := w4.shortcuts[id] or {
		w4.mu.unlock()
		return
	}
	w4.shortcuts.delete(id)
	w4.mu.unlock()
	sc.close()
}

// unregister_all_global_shortcuts forwards `unregister_all_global_shortcuts` through `WebviewBackend`.
pub fn (mut b WebviewBackend) unregister_all_global_shortcuts() ! {
	mut w4 := b.wave4_state()
	w4.mu.lock()
	mut list := []webview.GlobalShortcut{}
	for _, sc in w4.shortcuts {
		list << sc
	}
	w4.shortcuts.clear()
	w4.mu.unlock()
	for mut sc in list {
		sc.close()
	}
}

// --- AutostartHost on WebviewBackend ---

// autostart_state forwards `autostart_state` through `WebviewBackend`.
pub fn (mut b WebviewBackend) autostart_state(app_id string) !string {
	a := webview.Autostart{
		app_id: app_id
	}
	st := a.state()!
	return match st {
		.enabled { 'enabled' }
		.disabled { 'disabled' }
		.requires_approval { 'requires_approval' }
	}
}

// autostart_set_enabled forwards `autostart_set_enabled` through `WebviewBackend`.
pub fn (mut b WebviewBackend) autostart_set_enabled(app_id string, enabled bool) !string {
	a := webview.Autostart{
		app_id: app_id
	}
	st := a.set_enabled(enabled)!
	return match st {
		.enabled { 'enabled' }
		.disabled { 'disabled' }
		.requires_approval { 'requires_approval' }
	}
}

// WebviewWave4Host adapts `&WebviewBackend` to all Wave 4 Track 1 host interfaces.
pub struct WebviewWave4Host {
mut:
	backend &WebviewBackend
}

// start_window_dragging forwards `start_window_dragging` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) start_window_dragging(window_id int) ! {
	h.backend.start_window_dragging(window_id)!
}

// start_window_resize_dragging forwards `start_window_resize_dragging` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) start_window_resize_dragging(window_id int, direction string) ! {
	h.backend.start_window_resize_dragging(window_id, direction)!
}

// set_window_title_bar_style forwards `set_window_title_bar_style` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_title_bar_style(window_id int, style string) ! {
	h.backend.set_window_title_bar_style(window_id, style)!
}

// set_window_hidden_title forwards `set_window_hidden_title` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_hidden_title(window_id int, hidden bool) ! {
	h.backend.set_window_hidden_title(window_id, hidden)!
}

// set_window_traffic_light_position forwards `set_window_traffic_light_position` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_traffic_light_position(window_id int, x f64, y f64) ! {
	h.backend.set_window_traffic_light_position(window_id, x, y)!
}

// window_theme forwards `window_theme` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) window_theme(window_id int) !string {
	return h.backend.window_theme(window_id)!
}

// set_window_theme forwards `set_window_theme` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_theme(window_id int, theme string) ! {
	h.backend.set_window_theme(window_id, theme)!
}

// set_window_close_handler forwards `set_window_close_handler` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_close_handler(window_id int, enabled bool, timeout_ms int) ! {
	h.backend.set_window_close_handler(window_id, enabled, timeout_ms)!
}

// respond_window_close_request forwards `respond_window_close_request` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) respond_window_close_request(window_id int, request_id string, prevent_default bool) ! {
	h.backend.respond_window_close_request(window_id, request_id, prevent_default)!
}

// set_window_progress_bar forwards `set_window_progress_bar` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_progress_bar(window_id int, status string, progress int, has_progress bool) ! {
	h.backend.set_window_progress_bar(window_id, status, progress, has_progress)!
}

// set_window_badge_count forwards `set_window_badge_count` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_badge_count(window_id int, count ?int) ! {
	h.backend.set_window_badge_count(window_id, count)!
}

// set_window_badge_label forwards `set_window_badge_label` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_badge_label(window_id int, label ?string) ! {
	h.backend.set_window_badge_label(window_id, label)!
}

// set_window_overlay_icon forwards `set_window_overlay_icon` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_overlay_icon(window_id int, icon ?hosts.WindowIconInput) ! {
	h.backend.set_window_overlay_icon(window_id, icon)!
}

// request_window_user_attention forwards `request_window_user_attention` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) request_window_user_attention(window_id int, kind string) ! {
	h.backend.request_window_user_attention(window_id, kind)!
}

// set_window_skip_taskbar forwards `set_window_skip_taskbar` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_skip_taskbar(window_id int, skip bool) ! {
	h.backend.set_window_skip_taskbar(window_id, skip)!
}

// set_window_effects forwards `set_window_effects` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_effects(window_id int, effect string, radius f64, state string) ! {
	h.backend.set_window_effects(window_id, effect, radius, state)!
}

// set_window_content_protected forwards `set_window_content_protected` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_content_protected(window_id int, enabled bool) ! {
	h.backend.set_window_content_protected(window_id, enabled)!
}

// set_window_background_color forwards `set_window_background_color` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_background_color(window_id int, r u8, g u8, b_ch u8, a u8) ! {
	h.backend.set_window_background_color(window_id, r, g, b_ch, a)!
}

// set_window_cursor_icon forwards `set_window_cursor_icon` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_cursor_icon(window_id int, icon string) ! {
	h.backend.set_window_cursor_icon(window_id, icon)!
}

// set_window_cursor_visible forwards `set_window_cursor_visible` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_cursor_visible(window_id int, visible bool) ! {
	h.backend.set_window_cursor_visible(window_id, visible)!
}

// set_window_cursor_position forwards `set_window_cursor_position` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_cursor_position(window_id int, x f64, y f64, logical bool) ! {
	h.backend.set_window_cursor_position(window_id, x, y, logical)!
}

// set_window_cursor_grab forwards `set_window_cursor_grab` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_cursor_grab(window_id int, grab bool) ! {
	h.backend.set_window_cursor_grab(window_id, grab)!
}

// set_window_ignore_cursor_events forwards `set_window_ignore_cursor_events` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_ignore_cursor_events(window_id int, ignore bool) ! {
	h.backend.set_window_ignore_cursor_events(window_id, ignore)!
}

// set_window_visible_on_all_workspaces forwards `set_window_visible_on_all_workspaces` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_visible_on_all_workspaces(window_id int, visible bool) ! {
	h.backend.set_window_visible_on_all_workspaces(window_id, visible)!
}

// set_window_shadow forwards `set_window_shadow` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_shadow(window_id int, enabled bool) ! {
	h.backend.set_window_shadow(window_id, enabled)!
}

// set_window_simple_fullscreen forwards `set_window_simple_fullscreen` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) set_window_simple_fullscreen(window_id int, enabled bool) ! {
	h.backend.set_window_simple_fullscreen(window_id, enabled)!
}

// move_window_to_position forwards `move_window_to_position` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) move_window_to_position(window_id int, preset string, tray_rect ?hosts.TrayAnchorRect) !hosts.WindowPositionPayload {
	return h.backend.move_window_to_position(window_id, preset, tray_rect)!
}

// save_window_state forwards `save_window_state` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) save_window_state(window_id int, label string) !hosts.SavedWindowStatePayload {
	return h.backend.save_window_state(window_id, label)!
}

// restore_window_state forwards `restore_window_state` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) restore_window_state(window_id int, label string) !hosts.SavedWindowStatePayload {
	return h.backend.restore_window_state(window_id, label)!
}

// get_window_state forwards `get_window_state` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) get_window_state(label string) ?hosts.SavedWindowStatePayload {
	return h.backend.get_window_state(label)
}

// clear_window_state forwards `clear_window_state` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) clear_window_state(label string) ! {
	h.backend.clear_window_state(label)!
}

// register_global_shortcut forwards `register_global_shortcut` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) register_global_shortcut(spec hosts.GlobalShortcutSpec, cb hosts.ShortcutTriggerFn) !string {
	return h.backend.register_global_shortcut(spec, cb)!
}

// unregister_global_shortcut forwards `unregister_global_shortcut` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) unregister_global_shortcut(id string) ! {
	h.backend.unregister_global_shortcut(id)!
}

// unregister_all_global_shortcuts forwards `unregister_all_global_shortcuts` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) unregister_all_global_shortcuts() ! {
	h.backend.unregister_all_global_shortcuts()!
}

// autostart_state forwards `autostart_state` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) autostart_state(app_id string) !string {
	return h.backend.autostart_state(app_id)!
}

// autostart_set_enabled forwards `autostart_set_enabled` through `WebviewWave4Host`.
pub fn (mut h WebviewWave4Host) autostart_set_enabled(app_id string, enabled bool) !string {
	return h.backend.autostart_set_enabled(app_id, enabled)!
}
