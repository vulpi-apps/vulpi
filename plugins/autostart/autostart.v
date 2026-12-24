// Module vulpi.plugins.autostart exposes capability-gated launch-at-login
// state queries and toggles wired through `hosts.AutostartHost`.
module autostart

import sync
import vulpi.plugins.hosts

// AutostartStatus is the JSON response returned by autostart IPC commands.
pub struct AutostartStatus {
pub:
	// app_id is the reverse-domain application identifier.
	app_id string
	// enabled is true when launch-at-login is active (`state == 'enabled'`).
	enabled bool
	// state is `'disabled'`, `'enabled'`, or `'requires_approval'`.
	state string
}

// validate_app_id validates a reverse-domain application identifier.
pub fn validate_app_id(app_id string) !string {
	clean := app_id.trim_space()
	if clean.len < 3 || clean.len > 96 || !clean.contains('.') {
		return error('autostart: expected a reverse-domain application identifier')
	}
	for part in clean.split('.') {
		if part == '' {
			return error('autostart: empty application identifier segment')
		}
		for ch in part {
			if !((ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `_` || ch == `-`) {
				return error('autostart: invalid application identifier "${clean}"')
			}
		}
	}
	return clean
}

// Manager coordinates autostart state queries and updates for one app.
@[heap]
pub struct Manager {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	app_id string
	host   ?hosts.AutostartHost
}

// new_manager creates a new autostart `Manager` with optional default `app_id`.
pub fn new_manager(app_id string) &Manager {
	return &Manager{
		mu:     sync.new_mutex()
		app_id: app_id.trim_space()
	}
}

// set_app_id updates the reverse-domain app identifier used for autostart operations.
pub fn (mut m Manager) set_app_id(app_id string) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.app_id = app_id.trim_space()
}

// set_host attaches the native runtime `AutostartHost`.
pub fn (mut m Manager) set_host(host hosts.AutostartHost) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.host = host
}

fn (mut m Manager) resolve_host_and_id(override_app_id string) !(hosts.AutostartHost, string) {
	m.mu.lock()
	app_id := if override_app_id.trim_space() != '' {
		override_app_id.trim_space()
	} else {
		m.app_id
	}
	host := m.host or {
		m.mu.unlock()
		return error('autostart: native autostart host is not attached')
	}
	m.mu.unlock()
	valid_id := validate_app_id(app_id)!
	return host, valid_id
}

// state returns the current autostart registration status.
pub fn (mut m Manager) state(override_app_id string) !AutostartStatus {
	mut host, app_id := m.resolve_host_and_id(override_app_id)!
	st := host.autostart_state(app_id)!
	return AutostartStatus{
		app_id:  app_id
		enabled: st == 'enabled'
		state:   st
	}
}

// is_enabled reports whether launch-at-login is currently enabled.
pub fn (mut m Manager) is_enabled(override_app_id string) !bool {
	st := m.state(override_app_id)!
	return st.enabled
}

// enable registers this application for launch at login.
pub fn (mut m Manager) enable(override_app_id string) !AutostartStatus {
	mut host, app_id := m.resolve_host_and_id(override_app_id)!
	st := host.autostart_set_enabled(app_id, true)!
	return AutostartStatus{
		app_id:  app_id
		enabled: st == 'enabled'
		state:   st
	}
}

// disable removes this application's launch-at-login registration.
pub fn (mut m Manager) disable(override_app_id string) !AutostartStatus {
	mut host, app_id := m.resolve_host_and_id(override_app_id)!
	st := host.autostart_set_enabled(app_id, false)!
	return AutostartStatus{
		app_id:  app_id
		enabled: st == 'enabled'
		state:   st
	}
}
