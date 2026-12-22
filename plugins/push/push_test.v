module push

import encoding.base64
import vulpi.plugins

fn test_push_validation_and_rfc8291_envelopes() ! {
	sample_vapid := base64.url_encode([]u8{len: 65, init: if index == 0 {
		u8(0x04)
	} else {
		u8(index)
	}}).trim_right('=')
	clean := validate_register_options(RegisterOptions{
		transport:              'unifiedpush'
		distributor:            'io.heckel.ntfy'
		application_server_key: sample_vapid
		topics:                 ['alerts', 'updates']
	})!
	assert clean.transport == 'unifiedpush'
	assert clean.distributor == 'io.heckel.ntfy'
	assert clean.topics == ['alerts', 'updates']

	// Invalid transport fails closed.
	mut bad_transport := false
	validate_register_options(RegisterOptions{ transport: 'unknown-relay' }) or {
		bad_transport = err is InvalidRequestError
	}
	assert bad_transport

	// Endpoint validation enforces https:// for UnifiedPush/WebPush and rejects whitespace for APNs/FCM.
	assert validate_endpoint('https://ntfy.sh/up_abc123', 'unifiedpush')! == 'https://ntfy.sh/up_abc123'
	assert validate_endpoint('deadbeef0123456789abcdef', 'apns')! == 'deadbeef0123456789abcdef'

	mut bad_http_ep := false
	validate_endpoint('http://insecure.example/up', 'unifiedpush') or {
		bad_http_ep = err is InvalidRequestError
	}
	assert bad_http_ep

	mut bad_apns_tok := false
	validate_endpoint('bad token with spaces', 'apns') or {
		bad_apns_tok = err is InvalidRequestError
	}
	assert bad_apns_tok

	// Valid RFC 8291 aes128gcm envelope (>= 21 bytes header + ciphertext).
	raw_payload := []u8{len: 32, init: u8(index + 1)}
	b64_payload := base64.url_encode(raw_payload)
	env := validate_encrypted_envelope(EncryptedEnvelope{
		content_encoding: 'aes128gcm'
		ciphertext:       b64_payload
		key_id:           'key-1'
	})!
	assert env.content_encoding == 'aes128gcm'
	assert env.ciphertext == b64_payload
	assert env.key_id == 'key-1'

	// Too-short aes128gcm envelope (< 21-byte header) fails closed.
	short_ct := base64.url_encode([u8(1), 2, 3, 4])
	mut short_failed := false
	validate_encrypted_envelope(EncryptedEnvelope{
		content_encoding: 'aes128gcm'
		ciphertext:       short_ct
	}) or { short_failed = err is InvalidRequestError }
	assert short_failed

	// Valid legacy aesgcm envelope requires 16-byte salt and >= 32-byte dh key.
	salt_b64 := base64.url_encode([]u8{len: 16, init: u8(7)})
	dh_b64 := base64.url_encode([]u8{len: 65, init: u8(4)})
	aesgcm_env := validate_encrypted_envelope(EncryptedEnvelope{
		content_encoding: 'aesgcm'
		ciphertext:       b64_payload
		salt:             salt_b64
		dh:               dh_b64
	})!
	assert aesgcm_env.content_encoding == 'aesgcm'

	// Desktop host without UnifiedPush env fails closed.
	$if !android && !ios && !macos {
		mut got_unsup := false
		register(RegisterOptions{ transport: 'unifiedpush' }) or {
			got_unsup = err is UnsupportedError
		}
		assert got_unsup
	}
}

fn test_push_plugin_capabilities_events_and_encrypted_delivery() ! {
	mut unregistered_count := 0
	unreg_ptr := &unregistered_count
	set_driver_for_test(RegisterFn(fn (opts RegisterOptions) !Registration {
		if opts.distributor == 'denied' {
			return PermissionDeniedError{
				message: 'push: OS permission denied'
			}
		}
		return Registration{
			endpoint:         'https://ntfy.sh/up_vulpi_test_1'
			token:            'up_vulpi_test_1'
			transport:        opts.transport
			distributor:      if opts.distributor != '' {
				opts.distributor
			} else {
				'io.heckel.ntfy'
			}
			registered_at_ms: 1700000000000
		}
	}), UnregisterFn(fn [unreg_ptr] () !bool {
		unsafe {
			(*unreg_ptr)++
		}
		return true
	}), PermissionFn(fn () !PushPermissionResult {
		return PushPermissionResult{
			state:         'prompt'
			granted:       false
			can_ask_again: true
		}
	}), PermissionFn(fn () !PushPermissionResult {
		return PushPermissionResult{
			state:         'granted'
			granted:       true
			can_ask_again: false
		}
	}))
	defer {
		set_driver_for_test(none, none, none, none)
	}

	// 1. Deny-by-default: all commands fail when neither push:register nor push:receive is granted.
	mut denied_h := plugins.new_plugin_test_harness('main', 'vulpi://app')
	denied_h.register(new_plugin())!
	denied_h.start()!
	for cmd, arg in {
		'push.register':             '{"transport":"unifiedpush"}'
		'push.unregister':           '{}'
		'push.get_permission_state': '{}'
		'push.request_permission':   '{}'
		'push.get_endpoint':         '{}'
		'push.deliver_incoming':     '{"id":"m1","title":"Hi","body":"Hello","transport":"unifiedpush"}'
	} {
		mut blocked := false
		denied_h.invoke(cmd, arg) or { blocked = true }
		assert blocked, 'expected ${cmd} to fail closed without capability'
	}
	denied_h.stop()!

	// 2. Grant push:register only: register/permission/endpoint succeed, deliver_incoming still denied.
	mut captured := []plugins.PluginEvent{}
	cap_ptr := &captured
	mut reg_h := plugins.new_plugin_test_harness('main', 'vulpi://app')
	reg_h.emit_fn = plugins.EventEmitter(fn [cap_ptr] (ev plugins.PluginEvent) {
		unsafe {
			(*cap_ptr) << ev
		}
	})
	reg_h.grant(cap_register)
	reg_h.register(new_plugin())!
	reg_h.start()!

	perm_before := reg_h.invoke('push.get_permission_state', '{}')!
	assert perm_before.contains('"prompt"')

	perm_after := reg_h.invoke('push.request_permission', '{}')!
	assert perm_after.contains('"granted"')

	reg_res := reg_h.invoke('push.register', '{"transport":"unifiedpush","distributor":"io.heckel.ntfy"}')!
	assert reg_res.contains('https://ntfy.sh/up_vulpi_test_1')
	assert reg_res.contains('"unifiedpush"')

	ep_res := reg_h.invoke('push.get_endpoint', '{}')!
	assert ep_res.contains('https://ntfy.sh/up_vulpi_test_1')

	// Token refresh emits push:token_refreshed.
	notify_token_refreshed(PushTokenRefresh{
		endpoint:    'https://ntfy.sh/up_vulpi_rotated_2'
		token:       'up_vulpi_rotated_2'
		transport:   'unifiedpush'
		distributor: 'io.heckel.ntfy'
	})!
	assert captured.any(it.event == event_token_refreshed
		&& it.payload.contains('up_vulpi_rotated_2'))

	ep_after_refresh := reg_h.invoke('push.get_endpoint', '{}')!
	assert ep_after_refresh.contains('up_vulpi_rotated_2')

	// deliver_incoming is still blocked because push:receive is not granted.
	mut deliver_blocked := false
	reg_h.invoke('push.deliver_incoming', '{"id":"m1","transport":"unifiedpush"}') or {
		deliver_blocked = true
	}
	assert deliver_blocked

	unreg_res := reg_h.invoke('push.unregister', '{}')!
	assert unreg_res.contains('true')
	assert unregistered_count == 1
	reg_h.stop()!

	// 3. Grant push:receive: RFC 8291 encrypted push delivery emits push:received and push:opened.
	mut recv_events := []plugins.PluginEvent{}
	recv_ptr := &recv_events
	mut recv_h := plugins.new_plugin_test_harness('main', 'vulpi://app')
	recv_h.emit_fn = plugins.EventEmitter(fn [recv_ptr] (ev plugins.PluginEvent) {
		unsafe {
			(*recv_ptr) << ev
		}
	})
	recv_h.grant(cap_receive)
	recv_h.register(new_plugin())!
	recv_h.start()!

	ct := base64.url_encode([]u8{len: 28, init: u8(index + 10)})
	enc_payload := '{"id":"enc-1","transport":"unifiedpush","encrypted":true,"envelope":{"content_encoding":"aes128gcm","ciphertext":"${ct}","key_id":"k1"}}'
	recv_res := recv_h.invoke('push.deliver_incoming', enc_payload)!
	assert recv_res.contains('"encrypted":true')
	assert recv_res.contains('"aes128gcm"')
	assert recv_events.any(it.event == event_received && it.payload.contains('enc-1'))

	opened_payload := '{"id":"open-2","title":"Alert","body":"Tap","transport":"apns","opened":true}'
	open_res := recv_h.invoke('push.deliver_incoming', opened_payload)!
	assert open_res.contains('open-2')
	assert recv_events.any(it.event == event_opened && it.payload.contains('open-2'))
	recv_h.stop()!
}
