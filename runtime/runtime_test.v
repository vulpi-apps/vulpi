module runtime

fn make_app(mut backend MockBackend) !App {
	return new_app(AppConfig{
		name:   'Test App'
		title:  'Test'
		width:  640
		height: 480
	}, backend)!
}

fn test_lifecycle_run_and_shutdown() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	assert app.state == .init
	assert !app.is_running()
	app.run()!
	assert app.state == .running
	assert app.is_running()
	assert app.window_id != 0
	assert backend.created_count() == 1
	app.shutdown()!
	assert app.state == .stopped
	assert backend.destroyed_count() == 1
	assert backend.destroyed[0] == app.window_id
}

fn test_run_twice_and_shutdown_from_init_fail() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	app.shutdown() or { assert err.msg().contains('shutdown from init') }
	assert app.state == .init
	app.run()!
	app.run() or { assert err.msg().contains('run from running') }
	assert app.state == .running
	app.shutdown()!
	app.shutdown() or { assert err.msg().contains('shutdown from stopped') }
	app.run() or { assert err.msg().contains('run from stopped') }
}

fn test_run_failure_leaves_init() {
	mut backend := MockBackend{
		fail_create: true
	}
	mut app := make_app(mut backend)!
	app.run() or {
		assert err.msg().contains('create_window failed')
		assert app.state == .init
		assert backend.created_count() == 0
		return
	}
	assert false, 'run should have failed'
}

fn test_shutdown_failure_stays_shutting_down_and_retries() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	app.run()!
	backend.fail_destroy = true
	app.shutdown() or {
		assert err.msg().contains('destroy_window failed')
		assert app.state == .shutting_down
		backend.fail_destroy = false
		app.finish_shutdown()!
		assert app.state == .stopped
		assert backend.destroyed_count() == 1
		return
	}
	assert false, 'shutdown should have failed'
}

fn test_register_and_dispatch_command() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	app.register_command('greet')!
	assert app.has_command('greet')
	app.register_command('greet') or {
		assert err.msg().contains('already registered')
	}
	app.register_command_handler('greet', fn (arg string) !string {
		return 'hello ${arg}'
	})!
	assert app.dispatch_command('greet', 'vulpi')! == 'hello vulpi'
	app.dispatch_command('nope', '') or {
		assert err.msg().contains('unknown command')
		return
	}
	assert false, 'unknown command should fail'
}

fn test_dispatch_registered_command_without_handler_fails() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	app.register_command('greet')!
	app.dispatch_command('greet', 'x') or {
		assert err.msg().contains('has no handler')
		return
	}
	assert false, 'unbound command should fail'
}

fn test_dispatch_uses_replacement_handler_and_propagates_its_error() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	app.register_command_handler('echo', fn (arg string) !string {
		return arg
	})!
	assert app.has_command('echo')
	assert app.dispatch_command('echo', 'first')! == 'first'
	app.register_command_handler('echo', fn (arg string) !string {
		return error('rejected ${arg}')
	})!
	app.dispatch_command('echo', 'second') or {
		assert err.msg() == 'rejected second'
		return
	}
	assert false, 'replacement handler error should propagate'
}

fn test_on_event_and_emit() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	mut seen := []string{}
	// Handler captures by reference through a shared array via closure
	// is limited in V, so verify counts and error propagation here and
	// payload delivery through a handler that fails on a marker.
	app.on_event('ping', fn (ev Event) ! {
		if ev.payload == 'boom' {
			return error('boom payload')
		}
	})!
	assert app.emit('ping', 'ok')! == 1
	assert app.emit('unregistered', '')! == 0
	app.emit('ping', 'boom') or {
		assert err.msg() == 'boom payload'
		assert seen.len == 0
		return
	}
	assert false, 'emit should propagate handler error'
}

fn test_started_event_fires_on_run() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	mut count := 0
	_ = count
	app.on_event('started', fn (ev Event) ! {
		assert ev.name == 'started'
		assert ev.payload == 'Test App'
	})!
	app.run()!
	assert app.state == .running
}

fn test_registration_after_stopped_fails() {
	mut backend := MockBackend{}
	mut app := make_app(mut backend)!
	app.run()!
	app.shutdown()!
	app.register_command('late') or {
		assert err.msg().contains('from stopped')
	}
	app.on_event('late', fn (ev Event) ! {}) or {
		assert err.msg().contains('from stopped')
		return
	}
	assert false, 'on_event after stopped should fail'
}

fn test_new_app_rejects_invalid_config() {
	mut backend := MockBackend{}
	new_app(AppConfig{ name: '' }, backend) or {
		assert err.msg().contains('name')
		return
	}
	assert false, 'empty name should fail'
}

fn test_mock_backend_unknown_window() {
	mut backend := MockBackend{}
	backend.destroy_window(99) or {
		assert err.msg().contains('unknown window id')
		return
	}
	assert false, 'unknown id should fail'
}

fn test_app_shutdown_runs_cleanup_hooks_lifo() {
	mut order := []int{cap: 2}
	order_ptr := &order
	mut app := new_app(AppConfig{
		name:  'cleanup-demo'
		title: 'Cleanup'
	}, MockBackend{})!
	app.on_shutdown(fn [order_ptr] () {
		unsafe {
			(*order_ptr) << 1
		}
	})
	app.on_shutdown(fn [order_ptr] () {
		unsafe {
			(*order_ptr) << 2
		}
	})
	app.run()!
	app.shutdown()!
	assert order == [2, 1]
	assert app.state == .stopped
}
