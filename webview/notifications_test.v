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

fn test_notification_closed_dispatch_script_and_error_message() {
	clear_notification_callbacks()
	defer { clear_notification_callbacks() }
	mut closed := []string{}
	mut closed_ptr := &closed
	on_notification_closed(fn [mut closed_ptr] (ev NotificationClosedEvent) {
		unsafe {
			*closed_ptr << '${ev.id}:${ev.reason}'
		}
	})
	cev := NotificationClosedEvent{
		id:     'export-done'
		reason: 2
	}
	dispatch_notification_closed(cev)
	assert closed == ['export-done:2']
	script := bridge_notification_closed_script(cev)
	assert script.contains('window.__vulpi__.emit("notification:closed"')
	assert script.contains('"reason":2')
	closed_ticket := NotificationTicket{}
	assert closed_ticket.error_message() == ''
}

fn test_notification_already_focused_and_final_state_event() {
	clear_notification_callbacks()
	defer { clear_notification_callbacks() }

	// #233: NotificationActivatedEvent carries already_focused so Wayland does not focus twice.
	mut focused_seen := []bool{}
	mut focused_ptr := &focused_seen
	on_notification_activated(fn [mut focused_ptr] (ev NotificationActivatedEvent) {
		unsafe {
			*focused_ptr << ev.already_focused
		}
	})
	dispatch_notification_activated(NotificationActivatedEvent{
		id:               'n-wl'
		action:           'default'
		activation_token: 'tok-abc'
		already_focused:  true
	})
	assert focused_seen == [true]

	// #234: Final delivery state event reports submitted / failed + reason once per notification.
	mut states := []string{}
	mut states_ptr := &states
	on_notification_state(fn [mut states_ptr] (ev NotificationStateEvent) {
		unsafe {
			*states_ptr << '${ev.id}:${ev.state}:${ev.error_message}'
		}
	})
	sev_fail := NotificationStateEvent{
		id:            'n-denied'
		state:         'failed'
		error_message: 'notification authorization denied'
	}
	sev_ok := NotificationStateEvent{
		id:            'n-ok'
		state:         'submitted'
		error_message: ''
	}
	dispatch_notification_state(sev_fail)
	dispatch_notification_state(sev_ok)
	assert states == [
		'n-denied:failed:notification authorization denied',
		'n-ok:submitted:',
	]
	assert notification_state_event == 'notification:state'
	state_js := bridge_notification_state_script(sev_fail)
	assert state_js.contains('window.__vulpi__.emit("notification:state"')
	assert state_js.contains('notification authorization denied')
}

fn test_notification_rich_options_unsupported_fields_and_reply_event() ! {
	clear_notification_callbacks()
	defer { clear_notification_callbacks() }

	opts := NotificationOptions{
		id:             'rich-1'
		title:          'New Message'
		body:           'See attached screenshot'
		subtitle:       'Direct Message'
		sound:          'message-new-instant'
		image:          '/tmp/preview.png'
		group:          'chat-42'
		silent:         false
		ongoing:        true
		channel_id:     'chat_high'
		action_type_id: 'reply_cat'
	}
	opts.validate()!

	// Unsupported fields are reported explicitly per platform rather than silently dropped.
	linux_unsup := notification_unsupported_fields(opts, 'linux')
	assert 'channel_id' in linux_unsup
	assert 'subtitle' in linux_unsup
	assert 'action_type_id' in linux_unsup
	assert 'sound' !in linux_unsup
	assert 'image' !in linux_unsup
	assert 'group' !in linux_unsup
	assert 'ongoing' !in linux_unsup

	macos_unsup := notification_unsupported_fields(opts, 'macos')
	assert 'channel_id' in macos_unsup
	assert 'ongoing' in macos_unsup
	assert 'sound' !in macos_unsup
	assert 'image' !in macos_unsup
	assert 'group' !in macos_unsup
	assert 'subtitle' !in macos_unsup

	win_unsup := notification_unsupported_fields(opts, 'windows')
	assert 'channel_id' in win_unsup
	assert 'group' in win_unsup
	assert 'ongoing' in win_unsup
	assert 'sound' !in win_unsup
	assert 'image' !in win_unsup

	android_unsup := notification_unsupported_fields(opts, 'android')
	assert 'subtitle' in android_unsup
	assert 'channel_id' !in android_unsup
	assert 'ongoing' !in android_unsup

	// NUL in rich options rejected.
	mut bad_rich := false
	NotificationOptions{
		title: 'Bad'
		image: '/tmp/a\x00.png'
	}.validate() or { bad_rich = err is InvalidConfigError }
	assert bad_rich

	// Inline text reply dispatch & bridge script.
	mut replies := []string{}
	mut replies_ptr := &replies
	on_notification_reply(fn [mut replies_ptr] (ev NotificationReplyEvent) {
		unsafe {
			*replies_ptr << '${ev.id}:${ev.action}:${ev.input_value}'
		}
	})
	rev := NotificationReplyEvent{
		id:          'rich-1'
		action:      'quick_reply'
		input_value: 'On my way!'
	}
	dispatch_notification_reply(rev)
	assert replies == ['rich-1:quick_reply:On my way!']
	assert notification_reply_event == 'notification:reply'
	rjs := bridge_notification_reply_script(rev)
	assert rjs.contains('window.__vulpi__.emit("notification:reply"')
	assert rjs.contains('On my way!')
}
