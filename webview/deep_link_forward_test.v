module webview

import os

const test_app_id = 'com.example.deeplink_forward'

fn sample_route() DeepLinkRoute {
	return DeepLinkRoute{
		scheme:    'myapp'
		authority: 'callback'
	}
}

// private_runtime_dir creates a 0700 stand-in for XDG_RUNTIME_DIR.
fn private_runtime_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'vulpi_dl_${tag}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, mode: 0o700) or { panic(err) }
	os.chmod(dir, 0o700) or { panic(err) }
	os.setenv('XDG_RUNTIME_DIR', dir, true)
	return dir
}

fn test_parse_payload_delivers_valid_and_rejects_forged() {
	events := parse_forward_payload(sample_route(), 'myapp://callback/ok?code=1\nhttps://evil.example/\nmyapp://callback/two\n',
		false)
	assert events.len == 3
	assert events[0].kind == .received
	assert events[0].url == 'myapp://callback/ok?code=1'
	assert events[1].kind == .rejected
	assert events[1].reason == 'invalid_url'
	assert events[1].url == ''
	assert events[2].kind == .received
}

fn test_parse_payload_rejects_unterminated_and_truncated() {
	events := parse_forward_payload(sample_route(), 'myapp://callback/a\nmyapp://callback/b', false)
	assert events.len == 2
	assert events[0].kind == .received
	assert events[1].reason == 'incomplete'
	trunc := parse_forward_payload(sample_route(), 'myapp://callback/a\n', true)
	assert trunc.last().reason == 'oversize'
}

fn test_parse_payload_limits() {
	mut payload := ''
	for i in 0 .. 40 {
		payload += 'myapp://callback/${i}\n'
	}
	events := parse_forward_payload(sample_route(), payload, false)
	assert events.len == max_forwarded_urls + 1
	assert events.last().reason == 'too_many'
	big := 'myapp://callback/' + 'a'.repeat(9000) + '\n'
	assert parse_forward_payload(sample_route(), big, false)[0].reason == 'oversize'
	assert parse_forward_payload(sample_route(), '', false).len == 0
}

fn test_encode_payload_rejects_framing_breaks() {
	assert encode_forward_payload(['myapp://callback/a'])! == 'myapp://callback/a\n'
	cases := [][]string{}
	mut bad_cases := cases.clone()
	bad_cases << []string{}
	bad_cases << ['myapp://callback/a\nmyapp://callback/b']
	bad_cases << ['myapp://callback/a b']
	bad_cases << ['']
	bad_cases << ['myapp://callback/\0']
	for bad in bad_cases {
		encode_forward_payload(bad) or { continue }
		assert false, 'payload should be rejected'
	}
}

fn test_channel_name_is_fixed_length_and_stable() {
	a := deep_link_channel_name('com.example.app')
	assert a == deep_link_channel_name('com.example.app')
	assert a != deep_link_channel_name('com.example.other')
	assert a.len == 35
	assert deep_link_channel_name('a.' + 'b'.repeat(120)).len == 35
}

fn test_forward_validates_app_id() {
	forward_deep_links('bad', ['myapp://callback/a']) or {
		assert err.msg().contains('reverse-domain')
		return
	}
	assert false
}

fn test_inbox_take_event_is_none_when_closed() {
	inbox := DeepLinkInbox{}
	assert inbox.take_event(sample_route()) == none
}

$if linux {
	fn test_forward_without_listener_fails() {
		dir := private_runtime_dir('nolistener')
		defer { os.rmdir_all(dir) or {} }
		forward_deep_links(test_app_id, ['myapp://callback/a']) or {
			assert err.msg().contains('no trusted running instance')
			return
		}
		assert false
	}

	fn test_forward_roundtrip_with_private_permissions() {
		dir := private_runtime_dir('roundtrip')
		defer { os.rmdir_all(dir) or {} }
		mut listener := open_deep_link_listener(test_app_id, sample_route())!
		defer { listener.close() }
		assert listener.take() == none

		channel := os.join_path(dir, 'vulpi')
		sock := os.join_path(channel, deep_link_channel_name(test_app_id))
		assert os.stat(channel)!.get_mode().bitmask() & 0o777 == 0o700
		assert os.stat(sock)!.get_mode().bitmask() & 0o777 == 0o600

		forward_deep_links(test_app_id, ['myapp://callback/oauth?code=abc', 'myapp://callback/two'])!
		first := listener.take() or { panic('expected a forwarded URL') }
		assert first.kind == .received
		assert first.url == 'myapp://callback/oauth?code=abc'
		second := listener.take() or { panic('expected a second forwarded URL') }
		assert second.url == 'myapp://callback/two'
		assert listener.take() == none
	}

	// A forged URL is reported as an event and never consumes or cancels the
	// application's pending flow, and the real callback is still delivered.
	struct PendingFlow {
	mut:
		state     string
		completed bool
		cancelled bool
	}

	fn (mut f PendingFlow) handle(event DeepLinkEvent) {
		if event.kind != .received {
			return
		}
		if event.url.contains('state=${f.state}') {
			f.completed = true
		}
	}

	fn test_forged_url_does_not_consume_pending_flow() {
		dir := private_runtime_dir('forged')
		defer { os.rmdir_all(dir) or {} }
		mut listener := open_deep_link_listener(test_app_id, sample_route())!
		defer { listener.close() }
		mut flow := PendingFlow{
			state: 'expected'
		}
		forward_deep_links(test_app_id, ['myapp://callback/oauth?code=x&state=forged'])!
		mut rejected := 0
		mut seen := 0
		for _ in 0 .. 3 {
			event := listener.take() or { break }
			seen++
			if event.kind == .rejected {
				rejected++
			}
			flow.handle(event)
		}
		// The forged callback was observed (received with wrong state) but did
		// not complete the flow.
		assert seen == 1
		assert !flow.completed && !flow.cancelled
		forward_deep_links(test_app_id, ['myapp://callback/oauth?code=y&state=expected'])!
		flow.handle(listener.take() or { panic('expected the genuine callback') })
		assert flow.completed
	}

	fn test_invalid_urls_are_rejected_events_and_later_urls_still_arrive() {
		dir := private_runtime_dir('invalid')
		defer { os.rmdir_all(dir) or {} }
		mut listener := open_deep_link_listener(test_app_id, sample_route())!
		defer { listener.close() }
		// Bypass client-side framing validation with a raw hostile payload.
		native_deep_link_send(deep_link_channel_dir(), deep_link_channel_name(test_app_id),
			'https://evil.example/\nmyapp://other/x\nmyapp://callback/ok\n')!
		kinds := [listener.take() or { panic('1') }, listener.take() or { panic('2') },
			listener.take() or { panic('3') }]
		assert kinds[0].kind == .rejected
		assert kinds[0].reason == 'invalid_url'
		assert kinds[1].kind == .rejected
		assert kinds[2].kind == .received
		assert kinds[2].url == 'myapp://callback/ok'
		assert listener.take() == none
	}

	fn test_second_listener_is_refused_and_close_removes_socket() {
		dir := private_runtime_dir('second')
		defer { os.rmdir_all(dir) or {} }
		mut listener := open_deep_link_listener(test_app_id, sample_route())!
		open_deep_link_listener(test_app_id, sample_route()) or {
			assert err.msg().contains('already listening')
			listener.close()
			listener.close()
			sock := os.join_path(dir, 'vulpi', deep_link_channel_name(test_app_id))
			assert !os.exists(sock)
			// After close a new instance can take over.
			mut again := open_deep_link_listener(test_app_id, sample_route())!
			again.close()
			return
		}
		assert false
	}

	fn test_stale_socket_is_replaced() {
		dir := private_runtime_dir('stale')
		defer { os.rmdir_all(dir) or {} }
		mut first := open_deep_link_listener(test_app_id, sample_route())!
		first.close()
		// Simulate a crash: a socket file owned by this user that nobody
		// listens on. python3 binds it without unlinking on exit.
		sock := os.join_path(deep_link_channel_dir(), deep_link_channel_name(test_app_id))
		res := os.exec(['python3', '-c',
			'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])', sock])
		if res.exit_code != 0 {
			eprintln('skipping stale socket test: python3 unavailable')
			return
		}
		assert os.exists(sock)
		mut second := open_deep_link_listener(test_app_id, sample_route())!
		defer { second.close() }
		forward_deep_links(test_app_id, ['myapp://callback/ok'])!
		assert (second.take() or { panic('expected URL') }).url == 'myapp://callback/ok'
	}

	fn test_unsafe_channel_directory_is_refused() {
		dir := private_runtime_dir('unsafe')
		defer { os.rmdir_all(dir) or {} }
		channel := os.join_path(dir, 'vulpi')
		os.mkdir(channel, mode: 0o777) or { panic(err) }
		os.chmod(channel, 0o777) or { panic(err) }
		open_deep_link_listener(test_app_id, sample_route()) or {
			assert err.msg().contains('private forwarding endpoint')
			return
		}
		assert false
	}
}
