module haptics

import vulpi.plugins

fn test_haptics_style_and_duration_validation() {
	assert parse_impact_style('light')! == .light
	assert parse_impact_style('MEDIUM')! == .medium
	assert parse_impact_style('heavy')! == .heavy
	assert parse_impact_style('soft')! == .soft
	assert parse_impact_style('rigid')! == .rigid
	assert parse_notification_type('success')! == .success
	assert parse_notification_type('warning')! == .warning
	assert parse_notification_type('error')! == .error

	mut failed := false
	parse_impact_style('ultra') or { failed = err is InvalidArgumentError }
	assert failed

	failed = false
	vibrate(0) or { failed = err is InvalidArgumentError }
	assert failed

	failed = false
	vibrate(10000) or { failed = err is InvalidArgumentError }
	assert failed
}

fn test_haptics_desktop_unsupported_and_plugin_harness() ! {
	$if !android && !ios {
		mut got_unsupported := false
		impact(.medium) or { got_unsupported = err is UnsupportedError }
		assert got_unsupported
	}

	mut calls := []string{}
	mut calls_ref := &calls
	set_driver_for_test(HapticDriver(fn [mut calls_ref] (kind int, dur int) ! {
		unsafe {
			(*calls_ref) << '${kind}:${dur}'
		}
	}))
	defer {
		set_driver_for_test(none)
	}

	// Denied capability test.
	mut denied_h := plugins.new_plugin_test_harness('main', '')
	denied_h.register(new_plugin())!
	denied_h.start()!
	mut denied := false
	denied_h.invoke('haptics.impact', '{"style":"heavy"}') or { denied = true }
	assert denied
	denied_h.stop()!

	// Allowed capability test.
	mut harness := plugins.new_plugin_test_harness('main', '')
	for cmd in ['haptics.impact', 'haptics.notification', 'haptics.selection', 'haptics.vibrate'] {
		harness.grant(cmd)
	}
	harness.register(new_plugin())!
	harness.start()!
	assert harness.invoke('haptics.impact', '{"style":"light"}')!.contains('"ok":true')
	assert harness.invoke('haptics.notification', '{"type":"warning"}')!.contains('"ok":true')
	assert harness.invoke('haptics.selection', '{}')!.contains('"ok":true')
	assert harness.invoke('haptics.vibrate', '{"duration_ms":120}')!.contains('"ok":true')
	assert calls == ['0:0', '11:0', '20:0', '30:120']
	harness.stop()!
}
