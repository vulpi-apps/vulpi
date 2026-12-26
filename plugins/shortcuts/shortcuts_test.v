module shortcuts

import vulpi.plugins.hosts

struct MockShortcutHost {
mut:
	registered map[string]hosts.GlobalShortcutSpec
	callbacks  map[string]hosts.ShortcutTriggerFn
	unreg_all  int
}

fn (mut h MockShortcutHost) register_global_shortcut(spec hosts.GlobalShortcutSpec, cb hosts.ShortcutTriggerFn) !string {
	h.registered[spec.id] = spec
	h.callbacks[spec.id] = cb
	return 'registered'
}

fn (mut h MockShortcutHost) unregister_global_shortcut(id string) ! {
	h.registered.delete(id)
	h.callbacks.delete(id)
}

fn (mut h MockShortcutHost) unregister_all_global_shortcuts() ! {
	h.registered.clear()
	h.callbacks.clear()
	h.unreg_all++
}

fn test_parse_accelerator_valid_and_invalid() {
	s1 := parse_accelerator('Ctrl+Shift+K', '', 'Show command palette')!
	assert s1.ctrl && s1.shift && !s1.alt && !s1.meta
	assert s1.key == 'K'
	assert s1.shortcut == 'Ctrl+Shift+K'
	assert s1.id == 'ctrl_shift_k'

	s2 := parse_accelerator('CmdOrCtrl+F5', 'reload_app', '')!
	assert s2.key == 'F5'
	assert s2.id == 'reload_app'
	assert s2.ctrl || s2.meta

	if _ := parse_accelerator('K', '', '') {
		assert false, 'expected modifier requirement error'
	}
	if _ := parse_accelerator('Shift+K', '', '') {
		assert false, 'expected non-shift modifier error'
	}
	if _ := parse_accelerator('Ctrl+Space', '', '') {
		assert false, 'expected unsupported key error'
	}
}

fn test_manager_callback_dispatch_and_lifecycle() {
	mut host := &MockShortcutHost{}
	mut mgr := new_manager()
	mgr.set_host(host)

	mut events := []ShortcutEvent{}
	mut events_ptr := &events
	mgr.on_trigger(fn [mut events_ptr] (ev ShortcutEvent) {
		unsafe {
			(*events_ptr) << ev
		}
	})

	rec := mgr.register('Ctrl+Alt+P', 'open_panel', 'Open panel')!
	assert rec.id == 'open_panel'
	assert rec.shortcut == 'Ctrl+Alt+P'
	assert mgr.is_registered('open_panel')
	assert mgr.is_registered('Ctrl+Alt+P')
	assert mgr.list().len == 1

	// Duplicate registration fails cleanly.
	if _ := mgr.register('Ctrl+Alt+P', 'dup', '') {
		assert false, 'expected duplicate accelerator error'
	}

	// Simulate native OS trigger callback (pressed + released) without polling.
	cb := host.callbacks['open_panel'] or { panic('missing open_panel shortcut callback') }
	cb('open_panel', 'Ctrl+Alt+P', 'pressed')
	cb('open_panel', 'Ctrl+Alt+P', 'released')
	assert events.len == 2
	assert events[0].id == 'open_panel' && events[0].state == 'pressed'
	assert events[1].id == 'open_panel' && events[1].state == 'released'

	assert mgr.unregister('Ctrl+Alt+P')! == true
	assert !mgr.is_registered('open_panel')
	assert mgr.list().len == 0

	_ = mgr.register('Ctrl+1', 's1', '')!
	_ = mgr.register('Ctrl+2', 's2', '')!
	assert mgr.unregister_all()! == 2
	assert host.unreg_all == 1
}
