module keyboard

import vulpi.plugins

fn test_keyboard_validation_and_fail_closed_desktop() {
	assert parse_resize_mode('native')! == .native
	assert parse_resize_mode('body')! == .body
	assert parse_resize_mode('ionic')! == .ionic
	assert parse_resize_mode('none')! == .none

	mut bad_mode := false
	parse_resize_mode('invalid') or { bad_mode = err is InvalidRequestError }
	assert bad_mode

	$if !android && !ios {
		mut got_show := false
		show() or { got_show = err is UnsupportedError }
		assert got_show

		mut got_hide := false
		hide() or { got_hide = err is UnsupportedError }
		assert got_hide

		mut got_resize := false
		set_resize_mode(.body) or { got_resize = err is UnsupportedError }
		assert got_resize
	}
}

fn test_keyboard_plugin_harness_events_and_permissions() ! {
	mut shown := 0
	mut hidden := 0
	mut modes := []ResizeMode{}
	shown_ptr := &shown
	hidden_ptr := &hidden
	modes_ptr := &modes
	set_driver_for_test(KeyboardActionFn(fn [shown_ptr] () ! {
		unsafe {
			(*shown_ptr)++
		}
	}), KeyboardActionFn(fn [hidden_ptr] () ! {
		unsafe {
			(*hidden_ptr)++
		}
	}), KeyboardResizeFn(fn [modes_ptr] (m ResizeMode) ! {
		unsafe {
			(*modes_ptr) << m
		}
	}))
	defer {
		set_driver_for_test(none, none, none)
	}

	// Denied capabilities fail closed.
	mut denied_h := plugins.new_plugin_test_harness('main', '')
	denied_h.register(new_plugin())!
	denied_h.start()!
	for cmd, arg in {
		'keyboard.show':            '{}'
		'keyboard.hide':            '{}'
		'keyboard.set_resize_mode': '{"mode":"ionic"}'
	} {
		mut blocked := false
		denied_h.invoke(cmd, arg) or { blocked = true }
		assert blocked
	}
	denied_h.stop()!

	// Allowed capabilities succeed and emit keyboard:will_show / will_hide.
	mut events := []plugins.PluginEvent{}
	ev_ptr := &events
	mut harness := plugins.new_plugin_test_harness('main', '')
	harness.emit_fn = plugins.EventEmitter(fn [ev_ptr] (ev plugins.PluginEvent) {
		unsafe {
			(*ev_ptr) << ev
		}
	})
	harness.grant('keyboard.show')
	harness.grant('keyboard.hide')
	harness.grant('keyboard.set_resize_mode')
	harness.register(new_plugin())!
	harness.start()!

	assert harness.invoke('keyboard.show', '{}')!.contains('"ok":true')
	assert harness.invoke('keyboard.hide', '{}')!.contains('"ok":true')
	assert harness.invoke('keyboard.set_resize_mode', '{"mode":"ionic"}')!.contains('"ionic"')
	assert shown == 1
	assert hidden == 1
	assert modes == [.ionic]

	emit_keyboard_event_for_test(KeyboardEvent{
		visible:     true
		height_px:   312
		duration_ms: 250
	})
	emit_keyboard_event_for_test(KeyboardEvent{
		visible:     false
		height_px:   0
		duration_ms: 200
	})
	assert events.any(it.event == 'keyboard:will_show' && it.payload.contains('312'))
	assert events.any(it.event == 'keyboard:will_hide' && it.payload.contains('"visible":false'))
	harness.stop()!
}
