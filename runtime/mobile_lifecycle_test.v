module runtime

import vulpi.platform

// test_mobile_lifecycle_maps_events_and_shutdown verifies that pause, resume,
// low_memory, and destroy map onto `App.emit` and `App.shutdown` without adding
// extra `LifecycleState` variants.
fn test_mobile_lifecycle_maps_events_and_shutdown() {
	mut mock := MockBackend{}
	mut app := new_app(AppConfig{
		name:   'MobileApp'
		title:  'MobileApp'
		width:  390
		height: 844
	}, mock)!
	mut seen := []string{}
	mut seen_ref := &seen
	for ev_name in ['mobile:create', 'mobile:start', 'mobile:resume', 'mobile:pause', 'mobile:stop',
		'mobile:low_memory', 'mobile:destroy'] {
		app.on_event(ev_name, fn [mut seen_ref] (ev Event) ! {
			unsafe {
				(*seen_ref) << ev.name
			}
		})!
	}
	app.run()!
	assert app.state == .running

	mut backend := new_webview_backend(WebviewBackendConfig{
		url: 'vulpi://app/'
	})!
	backend.attach_lifecycle_app(mut app)

	backend.on_mobile_lifecycle_event(.on_create)
	backend.on_mobile_lifecycle_event(.on_start)
	backend.on_mobile_lifecycle_event(.on_resume)
	assert !backend.is_mobile_paused()
	assert app.state == .running

	backend.on_mobile_lifecycle_event(.on_pause)
	assert backend.is_mobile_paused()
	assert app.state == .running

	backend.on_mobile_lifecycle_event(.on_low_memory)
	assert app.state == .running

	backend.on_mobile_lifecycle_event(.on_resume)
	assert !backend.is_mobile_paused()
	assert app.state == .running

	backend.on_mobile_lifecycle_event(.on_destroy)
	assert app.state == .stopped
	assert seen == [
		'mobile:create',
		'mobile:start',
		'mobile:resume',
		'mobile:pause',
		'mobile:low_memory',
		'mobile:resume',
		'mobile:destroy',
	]
	assert platform.mobile_lifecycle_should_shutdown(.on_destroy)
}

// test_mobile_lifecycle_without_bound_app_is_safe verifies empty-view destroy
// does not fail or panic when no `App` is attached.
fn test_mobile_lifecycle_without_bound_app_is_safe() {
	mut backend := new_webview_backend(WebviewBackendConfig{})!
	backend.on_mobile_lifecycle_event(.on_pause)
	assert backend.is_mobile_paused()
	backend.on_mobile_lifecycle_event(.on_resume)
	assert !backend.is_mobile_paused()
	backend.on_mobile_lifecycle_event(.on_destroy)
}
