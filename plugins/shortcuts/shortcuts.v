// Module vulpi.plugins.shortcuts provides a runtime-integrated global
// shortcut manager with accelerator parsing, main-thread callback dispatch,
// page event emission (`global_shortcut:triggered`), and deduplicated
// registration tracking.
module shortcuts

import sync
import vulpi.plugins.hosts

// shortcut_triggered_event is the bridge event emitted on global shortcut press/release.
pub const shortcut_triggered_event = 'global_shortcut:triggered'

// max_registered_shortcuts caps simultaneous global shortcuts per app.
pub const max_registered_shortcuts = 64

// ShortcutEvent is the JSON payload emitted on `global_shortcut:triggered`.
pub struct ShortcutEvent {
pub:
	// id is the stable shortcut identifier.
	id string
	// shortcut is the normalized accelerator string (e.g. `CmdOrCtrl+Shift+K`).
	shortcut string
	// state is `'pressed'` or `'released'`.
	state string
}

// ShortcutRecord describes one registered global shortcut.
pub struct ShortcutRecord {
pub:
	id          string
	shortcut    string
	description string
	status      string = 'registered'
}

// EventEmitFn delivers shortcut events to page listeners or runtime subscribers.
pub type EventEmitFn = fn (ev ShortcutEvent)

// parse_accelerator parses an accelerator string such as `'CmdOrCtrl+Shift+K'`,
// `'Ctrl+Alt+F5'`, or `'Super+1'` into a validated `hosts.GlobalShortcutSpec`.
pub fn parse_accelerator(shortcut string, id_override string, description_override string) !hosts.GlobalShortcutSpec {
	raw := shortcut.trim_space()
	if raw == '' {
		return error('shortcuts: accelerator string must not be empty')
	}
	parts := raw.split('+')
	if parts.len < 2 {
		return error('shortcuts: accelerator "${shortcut}" must include at least one modifier and a key')
	}
	mut ctrl := false
	mut alt := false
	mut shift := false
	mut meta := false
	mut key := ''
	for p in parts {
		tok := p.trim_space()
		if tok == '' {
			return error('shortcuts: empty token in accelerator "${shortcut}"')
		}
		lower := tok.to_lower()
		match lower {
			'ctrl', 'control' {
				ctrl = true
			}
			'alt', 'option', 'opt' {
				alt = true
			}
			'shift' {
				shift = true
			}
			'meta', 'super', 'cmd', 'command', 'win', 'logo' {
				meta = true
			}
			'cmdorctrl', 'commandorcontrol', 'cmdorcontrol', 'commandorctrl' {
				$if darwin {
					meta = true
				} $else {
					ctrl = true
				}
			}
			else {
				if key != '' {
					return error('shortcuts: multiple keys in accelerator "${shortcut}"')
				}
				key = normalize_key_token(tok)!
			}
		}
	}
	if key == '' {
		return error('shortcuts: accelerator "${shortcut}" is missing a key')
	}
	if !ctrl && !alt && !meta {
		return error('shortcuts: accelerator "${shortcut}" requires Control, Alt, or Meta/Command')
	}
	canonical := format_canonical(ctrl, alt, shift, meta, key)
	id := if id_override.trim_space() != '' {
		sanitize_id(id_override.trim_space())!
	} else {
		sanitize_id(canonical.to_lower().replace('+', '_'))!
	}
	desc := if description_override.trim_space() != '' {
		description_override.trim_space()
	} else {
		'Global shortcut ${canonical}'
	}
	if desc.len > 256 || desc.contains('\x00') {
		return error('shortcuts: invalid shortcut description')
	}
	return hosts.GlobalShortcutSpec{
		id:          id
		shortcut:    canonical
		description: desc
		key:         key
		ctrl:        ctrl
		alt:         alt
		shift:       shift
		meta:        meta
	}
}

fn normalize_key_token(tok string) !string {
	upper := tok.trim_space().to_upper()
	if upper.starts_with('KEY') && upper.len == 4 {
		ch := upper[3]
		if ch >= `A` && ch <= `Z` {
			return upper[3..4]
		}
	}
	if upper.starts_with('DIGIT') && upper.len == 6 {
		ch := upper[5]
		if ch >= `0` && ch <= `9` {
			return upper[5..6]
		}
	}
	if upper.len == 1 {
		ch := upper[0]
		if (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`) {
			return upper
		}
	}
	if upper in ['F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11'] {
		return upper
	}
	return error('shortcuts: unsupported key "${tok}" (expected A-Z, 0-9, or F1-F11)')
}

fn format_canonical(ctrl bool, alt bool, shift bool, meta bool, key string) string {
	mut parts := []string{}
	if ctrl {
		parts << 'Ctrl'
	}
	if alt {
		parts << 'Alt'
	}
	if shift {
		parts << 'Shift'
	}
	if meta {
		parts << 'Meta'
	}
	parts << key
	return parts.join('+')
}

fn sanitize_id(raw string) !string {
	if raw == '' || raw.len > 64 {
		return error('shortcuts: shortcut id must be 1..64 ASCII identifier characters')
	}
	for ch in raw {
		if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
			|| (ch >= `0` && ch <= `9`) || ch == `_` || ch == `-`) {
			return error('shortcuts: invalid character in shortcut id "${raw}"')
		}
	}
	return raw
}

// Manager coordinates registered global shortcuts and delivers trigger events
// to both V callbacks and bridge listeners without polling.
@[heap]
pub struct Manager {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	host      ?hosts.GlobalShortcutHost
	records   map[string]ShortcutRecord
	by_accel  map[string]string
	listeners []EventEmitFn
}

// new_manager creates a new `Manager`.
pub fn new_manager() &Manager {
	return &Manager{
		mu: sync.new_mutex()
	}
}

// set_host attaches the native runtime `GlobalShortcutHost`.
pub fn (mut m Manager) set_host(host hosts.GlobalShortcutHost) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.host = host
}

// on_trigger registers a listener invoked whenever any registered shortcut fires.
pub fn (mut m Manager) on_trigger(cb EventEmitFn) {
	if cb == unsafe { nil } {
		return
	}
	m.mu.lock()
	defer { m.mu.unlock() }
	m.listeners << cb
}

// emit_trigger dispatches a shortcut activation event to all listeners.
pub fn (mut m Manager) emit_trigger(id string, shortcut string, state string) {
	norm_state := if state.trim_space().to_lower() == 'released' {
		'released'
	} else {
		'pressed'
	}
	m.mu.lock()
	mut resolved_shortcut := shortcut
	if resolved_shortcut == '' {
		if rec := m.records[id] {
			resolved_shortcut = rec.shortcut
		}
	}
	listeners := m.listeners.clone()
	m.mu.unlock()
	ev := ShortcutEvent{
		id:       id
		shortcut: resolved_shortcut
		state:    norm_state
	}
	for cb in listeners {
		cb(ev)
	}
}

// register parses `shortcut`, registers it with the native host (when attached),
// and records its registration status.
pub fn (mut m Manager) register(shortcut string, id_override string, description string) !ShortcutRecord {
	spec := parse_accelerator(shortcut, id_override, description)!
	m.mu.lock()
	if m.records.len >= max_registered_shortcuts {
		m.mu.unlock()
		return error('shortcuts: maximum registered shortcuts (${max_registered_shortcuts}) reached')
	}
	if spec.id in m.records || spec.shortcut in m.by_accel {
		m.mu.unlock()
		return error('shortcuts: shortcut "${spec.shortcut}" (id "${spec.id}") is already registered')
	}
	mut host_opt := m.host
	m.mu.unlock()

	mut status := 'registered'
	if mut h := host_opt {
		mgr_ptr := voidptr(m)
		status = h.register_global_shortcut(spec, fn [mgr_ptr] (id string, sc string, st string) {
			mut self := unsafe { &Manager(mgr_ptr) }
			self.emit_trigger(id, sc, st)
		})!
	}
	rec := ShortcutRecord{
		id:          spec.id
		shortcut:    spec.shortcut
		description: spec.description
		status:      if status != '' { status } else { 'registered' }
	}
	m.mu.lock()
	m.records[spec.id] = rec
	m.by_accel[spec.shortcut] = spec.id
	m.mu.unlock()
	return rec
}

// unregister removes a registered shortcut by ID or accelerator string.
pub fn (mut m Manager) unregister(target string) !bool {
	trimmed := target.trim_space()
	if trimmed == '' {
		return error('shortcuts: unregister requires a non-empty shortcut or id')
	}
	m.mu.lock()
	mut target_id := ''
	if trimmed in m.records {
		target_id = trimmed
	} else if mapped := m.by_accel[trimmed] {
		target_id = mapped
	} else {
		if parsed := parse_accelerator(trimmed, '', '') {
			if mapped := m.by_accel[parsed.shortcut] {
				target_id = mapped
			}
		}
	}
	if target_id == '' {
		m.mu.unlock()
		return false
	}
	rec := m.records[target_id]
	m.records.delete(target_id)
	m.by_accel.delete(rec.shortcut)
	mut host_opt := m.host
	m.mu.unlock()

	if mut h := host_opt {
		h.unregister_global_shortcut(target_id)!
	}
	return true
}

// unregister_all unregisters every active global shortcut.
pub fn (mut m Manager) unregister_all() !int {
	m.mu.lock()
	count := m.records.len
	m.records.clear()
	m.by_accel.clear()
	mut host_opt := m.host
	m.mu.unlock()

	if mut h := host_opt {
		h.unregister_all_global_shortcuts()!
	}
	return count
}

// is_registered reports whether `target` (by id or accelerator) is currently registered.
pub fn (mut m Manager) is_registered(target string) bool {
	trimmed := target.trim_space()
	if trimmed == '' {
		return false
	}
	m.mu.lock()
	defer { m.mu.unlock() }
	if trimmed in m.records || trimmed in m.by_accel {
		return true
	}
	if parsed := parse_accelerator(trimmed, '', '') {
		return parsed.shortcut in m.by_accel || parsed.id in m.records
	}
	return false
}

// list returns all currently registered global shortcuts sorted by id.
pub fn (mut m Manager) list() []ShortcutRecord {
	m.mu.lock()
	defer { m.mu.unlock() }
	mut keys := m.records.keys()
	keys.sort()
	mut out := []ShortcutRecord{cap: keys.len}
	for k in keys {
		out << m.records[k]
	}
	return out
}
