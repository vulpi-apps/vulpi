module webview

fn test_notification_accepts_plain_unicode() {
	NotificationOptions{
		title: 'Vulpi 🦊'
		body:  'Saved <document>'
	}.validate()!
}

fn test_notification_rejects_empty_title() {
	NotificationOptions{ body: 'message' }.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_notification_allows_empty_body() {
	NotificationOptions{ title: 'title', body: '' }.validate()!
	NotificationOptions{ title: 'title', body: '   ' }.validate()!
}

fn test_notification_rejects_nul() {
	NotificationOptions{
		title: 'Vulpi'
		body:  'bad\x00text'
	}.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_notification_truncates_oversized_utf8_title_and_body() {
	// 4-byte emoji repeated so truncation falls near multi-byte boundaries.
	long_title := '🦊'.repeat(80) // 320 bytes > 256
	long_body := 'café 🦊 '.repeat(600) // > 4096 bytes
	opts := NotificationOptions{
		title: long_title
		body:  long_body
	}
	opts.validate()!
	norm := opts.normalized()
	assert norm.title.len <= 256
	assert norm.title.len % 4 == 0
	assert norm.body.len <= 4096
	assert truncate_utf8('abc🦊', 5) == 'abc'
	assert truncate_utf8('éé', 3) == 'é'
	assert truncate_utf8('hello', 10) == 'hello'
	assert encode_click_actions_csv([]) == 'default'
	assert encode_click_actions_csv(['default', 'Open']) == 'default,Open'
}

fn test_notification_closed_ticket_has_no_state() {
	mut ticket := NotificationTicket{}
	ticket.close()
	ticket.close()
	ticket.state() or {
		assert err is BackendError
		return
	}
	assert false
}

fn test_notification_activation_dispatch_and_script() {
	clear_notification_callbacks()
	defer { clear_notification_callbacks() }
	mut seen := []string{}
	mut seen_ptr := &seen
	on_notification_activated(fn [mut seen_ptr] (ev NotificationActivatedEvent) {
		unsafe {
			*seen_ptr << '${ev.id}:${ev.action}:${ev.activation_token}'
		}
	})
	ev := NotificationActivatedEvent{
		id:               'export-done'
		action:           'default'
		activation_token: 'wayland-tok-123'
	}
	dispatch_notification_activated(ev)
	assert seen == ['export-done:default:wayland-tok-123']
	script := bridge_notification_activated_script(ev)
	assert script.contains('window.__vulpi__.emit("notification:activated"')
	assert script.contains('wayland-tok-123')
}

fn test_notification_app_name_configuration() ! {
	defer { set_notification_app_name('Vulpi') }
	assert notification_app_name() == 'Vulpi'
	set_notification_app_name('Dez')
	assert notification_app_name() == 'Dez'
	set_notification_app_name('')
	assert notification_app_name() == 'Vulpi'
	NotificationOptions{
		title:    'Export Complete'
		body:     'Finished cleanly.'
		app_name: 'Dez'
	}.validate()!
	NotificationOptions{
		title:    'Bad'
		body:     'Nul'
		app_name: 'Dez\x00'
	}.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false
}
