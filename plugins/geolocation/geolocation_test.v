module geolocation

import vulpi.plugins

fn test_geolocation_validation_and_fail_closed_desktop() {
	clean := validate_options(PositionOptions{
		enable_high_accuracy: true
		timeout_ms:           5000
		maximum_age_ms:       1000
		min_distance_m:       10.0
	})!
	assert clean.enable_high_accuracy
	assert clean.timeout_ms == 5000
	assert clean.min_distance_m == 10.0

	for bad in [PositionOptions{ timeout_ms: -1 }, PositionOptions{ timeout_ms: 999999 },
		PositionOptions{ maximum_age_ms: -5 }, PositionOptions{ min_distance_m: -1.0 }] {
		mut failed := false
		validate_options(bad) or { failed = err is InvalidRequestError }
		assert failed
	}

	$if !android && !ios {
		mut got_cur := false
		get_current_position(PositionOptions{}) or { got_cur = err is UnsupportedError }
		assert got_cur

		mut got_watch := false
		watch_position(PositionOptions{}, fn (_u WatchUpdate) {}) or {
			got_watch = err is UnsupportedError
		}
		assert got_watch

		mut got_clear := false
		clear_watch('watch-1') or { got_clear = err is UnsupportedError }
		assert got_clear
	}
}

fn test_geolocation_plugin_harness_streaming_and_permissions() ! {
	mut cleared := []string{}
	cleared_ptr := &cleared
	set_driver_for_test(GeoCurrentFn(fn (opts PositionOptions) !Position {
		if !opts.enable_high_accuracy {
			return PermissionDeniedError{
				message: 'geolocation: OS permission denied'
			}
		}
		return Position{
			latitude:     -34.6037
			longitude:    -58.3816
			accuracy:     5.0
			timestamp_ms: 1700000000000
		}
	}), GeoWatchFn(fn (_opts PositionOptions, cb WatchCallback) !string {
		cb(WatchUpdate{
			watch_id: 'w-42'
			position: Position{
				latitude:  37.7749
				longitude: -122.4194
				accuracy:  3.5
			}
		})
		return 'w-42'
	}), GeoClearFn(fn [cleared_ptr] (wid string) !bool {
		unsafe {
			(*cleared_ptr) << wid
		}
		return true
	}))
	defer {
		set_driver_for_test(none, none, none)
	}

	// Denied capabilities fail closed.
	mut denied_h := plugins.new_plugin_test_harness('main', '')
	denied_h.register(new_plugin())!
	denied_h.start()!
	for cmd, arg in {
		'geolocation.get_current_position': '{"enable_high_accuracy":true}'
		'geolocation.watch_position':       '{}'
		'geolocation.clear_watch':          '{"watch_id":"w-42"}'
	} {
		mut blocked := false
		denied_h.invoke(cmd, arg) or { blocked = true }
		assert blocked
	}
	denied_h.stop()!

	// Permission-denied error propagates cleanly.
	mut perm_err := false
	get_current_position(PositionOptions{ enable_high_accuracy: false }) or {
		perm_err = err is PermissionDeniedError
	}
	assert perm_err

	// Allowed capabilities succeed and stream watch updates.
	mut captured := []plugins.PluginEvent{}
	cap_ptr := &captured
	mut harness := plugins.new_plugin_test_harness('main', '')
	harness.emit_fn = plugins.EventEmitter(fn [cap_ptr] (ev plugins.PluginEvent) {
		unsafe {
			(*cap_ptr) << ev
		}
	})
	harness.grant('geolocation.get_current_position')
	harness.grant('geolocation.watch_position')
	harness.grant('geolocation.clear_watch')
	harness.register(new_plugin())!
	harness.start()!

	cur_res := harness.invoke('geolocation.get_current_position', '{"enable_high_accuracy":true}')!
	assert cur_res.contains('-34.6037')

	watch_res := harness.invoke('geolocation.watch_position', '{}')!
	assert watch_res.contains('"w-42"')
	assert captured.any(it.event == 'geolocation:update'
		&& it.payload.contains('37.7749'))

	clear_res := harness.invoke('geolocation.clear_watch', '{"watch_id":"w-42"}')!
	assert clear_res.contains('true')
	assert cleared == ['w-42']
	harness.stop()!
}
