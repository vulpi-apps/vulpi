module autostart

struct MockAutostartHost {
mut:
	states map[string]string
}

fn (mut h MockAutostartHost) autostart_state(app_id string) !string {
	return h.states[app_id] or { 'disabled' }
}

fn (mut h MockAutostartHost) autostart_set_enabled(app_id string, enabled bool) !string {
	st := if enabled { 'enabled' } else { 'disabled' }
	h.states[app_id] = st
	return st
}

fn test_autostart_manager_toggle_and_validation() {
	mut host := &MockAutostartHost{}
	mut mgr := new_manager('dev.vulpi.demo')
	mgr.set_host(host)

	assert mgr.is_enabled('')! == false
	st1 := mgr.enable('')!
	assert st1.enabled && st1.state == 'enabled' && st1.app_id == 'dev.vulpi.demo'
	assert mgr.is_enabled('')! == true

	st2 := mgr.disable('')!
	assert !st2.enabled && st2.state == 'disabled'

	if _ := mgr.enable('invalid_app_id') {
		assert false, 'expected reverse-domain validation error'
	}
}
