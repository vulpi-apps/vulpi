module adapters

import json2
import net
import net.urllib
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.hosts
import vulpi.plugins.http
import vulpi.plugins.log
import vulpi.plugins.oauth

struct CommandManifest {
	builtin_commands []string
	adapter_commands []string
}

fn parse_command_manifest(raw string) !CommandManifest {
	mut builtin_cmds := []string{}
	mut adapter_cmds := []string{}
	for line in raw.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed == '' || trimmed.starts_with('#') {
			continue
		}
		if trimmed.starts_with('builtin:') {
			builtin_cmds << trimmed.all_after('builtin:').trim_space()
		} else if trimmed.starts_with('adapter:') {
			adapter_cmds << trimmed.all_after('adapter:').trim_space()
		} else {
			return error('unexpected manifest line: "${trimmed}"')
		}
	}
	return CommandManifest{
		builtin_commands: builtin_cmds
		adapter_commands: adapter_cmds
	}
}

fn make_contract_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_contract_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	return root
}

// grant_all_parity returns a permission set granting every command in `all_command_specs()`.
fn grant_all_parity(window string) capabilities.PermissionSet {
	mut perms := capabilities.new_permission_set()
	for spec in all_command_specs() {
		perms.grant(capabilities.Capability{
			window:  window
			command: spec.command
		})
	}
	return perms
}

// test_command_manifest_matches_registered_handlers_and_specs fails CI whenever
// a V command is renamed, added, or removed without updating `commands.manifest`.
fn test_command_manifest_matches_registered_handlers_and_specs() {
	manifest_path := os.join_path(@DIR, 'commands.manifest')
	raw := os.read_file(manifest_path)!
	manifest := parse_command_manifest(raw)!
	assert ipc.command_ipc_cancel in manifest.builtin_commands

	root := make_contract_test_root('contract_manifest')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, grant_all_parity('main'), 'main', '')
	mut router := ipc.new_router()
	ads.register_with_all_specs(mut router)!

	spec_names := registered_command_names()
	assert spec_names.len == manifest.adapter_commands.len
	assert spec_names == manifest.adapter_commands

	mut seen := map[string]bool{}
	for cmd in manifest.adapter_commands {
		assert !seen[cmd], 'duplicate command "${cmd}" in commands.manifest'
		seen[cmd] = true
		assert router.has_handler(cmd), 'command "${cmd}" in commands.manifest is not registered on router'
		_ = router.get_spec(cmd)!
	}

	// Verify command_specs() (150) plus parity_command_specs() (11) plus wave2_track2_command_specs() (17) plus wave3_track3_command_specs() (3) plus wave4_track2_command_specs() (37) plus wave4_track1_command_specs() (40) plus wave5_track3_command_specs() (16) plus wave5_track1_command_specs() (22) plus terminal_command_specs() (12) equals all_command_specs() (308).
	assert command_specs().len == 150
	assert parity_command_specs().len == 11
	assert wave2_track2_command_specs().len == 17
	assert wave3_track3_command_specs().len == 3
	assert wave4_track2_command_specs().len == 37
	assert wave4_track1_command_specs().len == 40
	assert wave5_track3_command_specs().len == 16
	assert wave5_track1_command_specs().len == 22
	assert terminal_command_specs().len == 12
	assert all_command_specs().len == 308
}

// test_app_info_capabilities_and_renderer_capabilities covers `app.info`,
// `app.capabilities` (backing JS `hasCapability()`), and `app.renderer_capabilities`.
fn test_app_info_capabilities_and_renderer_capabilities() {
	root := make_contract_test_root('app_parity')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// Deny-by-default check.
	denied_ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut denied_rt := ipc.new_router()
	denied_ads.register(mut denied_rt)
	for cmd in [command_app_info, command_app_capabilities, command_app_renderer_capabilities] {
		mut blocked := false
		denied_rt.dispatch(ipc.new_message('d', cmd, '')) or {
			blocked = err.msg().contains('capability denied')
		}
		assert blocked, 'expected capability denied for ${cmd}'
	}

	// Granted path with allow + deny rules (deny overrides allow).
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_app_info
	})
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_app_capabilities
	})
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_app_renderer_capabilities
	})
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_fs_read
		scopes:  ['vulpi://app']
	})
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_fs_write
		scopes:  ['*']
	})
	perms.revoke(capabilities.Capability{
		window:  'main'
		command: command_fs_write
		scopes:  ['*']
	})

	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	ads.set_app_info('vulpi-notes', '0.22.3', 'WebKitGTK')
	ads.set_renderer_capabilities(RendererCapabilitiesPayload{
		kind:                      'system_webview'
		engine_name:               'WebKitGTK'
		engine_version:            '4.1'
		supports_custom_protocol:  true
		supports_per_frame_origin: true
		supports_devtools:         true
		available:                 true
	})
	mut router := ipc.new_router()
	ads.register(mut router)

	info := json2.decode[AppInfoPayload](router.dispatch(ipc.new_message('a1', command_app_info, ''))!)!
	assert info.name == 'vulpi-notes'
	assert info.version == '0.22.3'
	assert info.webview_engine == 'WebKitGTK'
	assert info.platform != ''
	assert info.arch != ''

	caps := json2.decode[AppCapabilitiesPayload](router.dispatch(ipc.new_message('a2',
		command_app_capabilities, ''))!)!
	assert caps.policy == 'deny-by-default'
	assert caps.allow.any(it.command == command_fs_read && it.window == 'main')
	assert caps.deny.any(it.command == command_fs_write && it.window == 'main')

	rcaps := json2.decode[RendererCapabilitiesPayload](router.dispatch(ipc.new_message('a3',
		command_app_renderer_capabilities, ''))!)!
	assert rcaps.engine_name == 'WebKitGTK'
	assert rcaps.engine_version == '4.1'
	assert rcaps.supports_custom_protocol
}

// test_localhost_url_power_status_and_connectivity_status covers the missing alias commands.
fn test_localhost_url_power_status_and_connectivity_status() {
	root := make_contract_test_root('aliases_parity')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, grant_all_parity('main'), 'main', '')
	defer { ads.close_resources() }
	mut router := ipc.new_router()
	ads.register(mut router)

	// localhost.url fails when server is stopped.
	mut failed_when_stopped := false
	router.dispatch(ipc.new_message('l0', command_localhost_url, 'default')) or {
		failed_when_stopped = err.msg().contains('not running')
	}
	assert failed_when_stopped

	// localhost.start accepts camelCase options and populates id/url/base_url.
	st := json2.decode[LocalhostStatusPayload](router.dispatch(ipc.new_message('l1',
		command_localhost_start, '{"port":0,"rootDir":""}'))!)!
	assert st.running
	assert st.port > 0
	assert st.id == 'default'
	assert st.url == st.base_url
	assert st.url.contains('127.0.0.1:${st.port}')

	got_url := router.dispatch(ipc.new_message('l2', command_localhost_url, 'default'))!
	assert got_url == st.base_url

	_ = router.dispatch(ipc.new_message('l3', command_localhost_stop, 'default'))!

	// power.status
	pwr := json2.decode[PowerStatusPayload](router.dispatch(ipc.new_message('p1', command_power_status,
		''))!)!
	assert pwr.platform_supported
	assert pwr.on_ac || pwr.on_battery || pwr.source == 'unknown'

	// connectivity.status
	conn := json2.decode[ConnectivityPayload](router.dispatch(ipc.new_message('c1',
		command_connectivity_status, ''))!)!
	assert conn.interfaces.len >= 1
}

// test_oauth_pkce_end_to_end_against_loopback_provider verifies the full
// `oauth.start_pkce` -> loopback callback -> `oauth.await_callback` -> `oauth.exchange_code`
// flow against a local test OAuth provider verifying the S256 PKCE challenge.
fn test_oauth_pkce_end_to_end_against_loopback_provider() {
	root := make_contract_test_root('oauth_pkce_e2e')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	// Start a local test OAuth token provider verifying PKCE verifier -> S256 challenge.
	mut provider_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { provider_ln.close() or {} }
	provider_port := provider_ln.addr()!.port()!

	mut expected_challenge := ''
	challenge_ptr := &expected_challenge

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts: ['127.0.0.1']
	}, mut logger, grant_all_parity('main'), 'main', '')
	defer { ads.close_resources() }
	mut router := ipc.new_router()
	ads.register(mut router)

	// 1. Start PKCE flow with camelCase config matching `@vulpi-apps/plugin-oauth`.
	start_payload := json2.encode({
		'authorizationEndpoint': 'http://127.0.0.1:${provider_port}/authorize'
		'clientId':              'vulpi-test-client'
	})
	sess_raw := router.dispatch(ipc.new_message('o1', command_oauth_start_pkce, start_payload))!
	sess := json2.decode[OAuthPkceSessionPayload](sess_raw)!
	assert sess.authorization_url.contains('code_challenge_method=S256')
	assert sess.authorization_url.contains('client_id=vulpi-test-client')
	assert sess.redirect_uri.starts_with('http://127.0.0.1:')
	assert sess.state.len > 0
	assert sess.code_verifier.len >= 43
	assert sess.code_challenge == oauth.compute_s256_challenge(sess.code_verifier)
	expected_challenge = sess.code_challenge

	// Start token endpoint responder now that we know expected_challenge.
	token_worker := spawn fn (mut ln net.TcpListener, exp_ch string) {
		mut conn := ln.accept() or { return }
		defer { conn.close() or {} }
		conn.set_read_timeout(3 * time.second)
		mut buf := []u8{len: 8192}
		n := conn.read(mut buf) or { return }
		raw := buf[..n].bytestr()
		body := raw.all_after('\r\n\r\n')
		vals := urllib.parse_query(body) or { return }
		got_grant := vals.get('grant_type') or { '' }
		got_code := vals.get('code') or { '' }
		got_verifier := vals.get('code_verifier') or { '' }
		got_client := vals.get('client_id') or { '' }
		if got_grant == 'authorization_code' && got_code == 'auth-code-99'
			&& got_client == 'vulpi-test-client'
			&& oauth.compute_s256_challenge(got_verifier) == exp_ch {
			resp_body := '{"access_token":"pkce-access-token-ok","token_type":"Bearer","expires_in":3600,"scope":"openid"}'
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${resp_body.len}\r\nConnection: close\r\n\r\n${resp_body}') or {}
		} else {
			err_body := '{"error":"invalid_grant"}'
			conn.write_string('HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: ${err_body.len}\r\nConnection: close\r\n\r\n${err_body}') or {}
		}
	}(mut provider_ln, expected_challenge)

	// 2. Simulate the system browser completing authorization and hitting the loopback redirect_uri.
	redir_u := urllib.parse(sess.redirect_uri)!
	cb_host_port := redir_u.host
	cb_path := redir_u.path
	cb_state := sess.state
	cb_sender := spawn fn (host_port string, path string, state string) {
		time.sleep(25 * time.millisecond)
		mut c := net.dial_tcp(host_port) or { return }
		defer { c.close() or {} }
		c.write_string('GET ${path}?code=auth-code-99&state=${state} HTTP/1.1\r\nHost: ${host_port}\r\nConnection: close\r\n\r\n') or {}
		mut rbuf := []u8{len: 1024}
		_ = c.read(mut rbuf) or { 0 }
	}(cb_host_port, cb_path, cb_state)

	// 3. Await callback via `oauth.await_callback`.
	cb_raw := router.dispatch(ipc.new_message('o2', command_oauth_await_callback, sess.state))!
	cb := json2.decode[oauth.CallbackResult](cb_raw)!
	assert cb.code == 'auth-code-99'
	assert cb.state == sess.state
	cb_sender.wait()

	// 4. Exchange authorization code for tokens via `oauth.exchange_code`.
	exch_payload := json2.encode({
		'tokenEndpoint': 'http://127.0.0.1:${provider_port}/token'
		'clientId':      'vulpi-test-client'
		'code':          cb.code
		'redirectUri':   sess.redirect_uri
		'codeVerifier':  sess.code_verifier
		'state':         sess.state
	})
	tok_raw := router.dispatch(ipc.new_message('o3', command_oauth_exchange_code, exch_payload))!
	token_worker.wait()
	assert tok_raw.contains('"access_token":"pkce-access-token-ok"')
	assert tok_raw.contains('"token_type":"Bearer"')

	// 5. Reject non-HTTPS non-loopback endpoints.
	mut insecure_rejected := false
	router.dispatch(ipc.new_message('o4', command_oauth_start_pkce, '{"authorizationEndpoint":"http://evil.example.com/auth","clientId":"cid"}')) or {
		insecure_rejected = true
	}
	assert insecure_rejected
	_ = challenge_ptr
}

// test_channel_ack_backpressure_and_window_isolation covers `#216`:
//   - fast producer is limited by a slow consumer until JS sends `ipc.channel_ack`
//   - `.fail` and `.drop` policies engage when window credits reach 0
//   - acks from another window cannot credit this window's channel
fn test_channel_ack_backpressure_and_window_isolation() {
	root := make_contract_test_root('channel_ack_bp')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	ads_main := new_adapters(scoped, mut logger, grant_all_parity('main'), 'main', '')
	mut router := ipc.new_router()
	ads_main.register(mut router)

	// Share state with a second window adapter (`secondary`) on a separate router to test isolation.
	mut ads_other := Adapters{
		scoped:      ads_main.scoped
		store:       ads_main.store
		http_client: ads_main.http_client
		perms:       grant_all_parity('secondary')
		window:      'secondary'
		origin:      ''
		state:       ads_main.state
		logger:      ads_main.logger
	}
	mut emitted_mu := sync.new_mutex()
	mut emitted := []string{}
	emitted_ptr := &emitted
	ads_main.set_channel_emitter(fn [mut emitted_mu, emitted_ptr] (ch_id string, _kind ipc.ChannelEventKind, payload string) {
		emitted_mu.lock()
		defer { emitted_mu.unlock() }
		unsafe {
			(*emitted_ptr) << '${ch_id}:${payload}'
		}
	})

	// Open a channel with window_size = 2 owned by `main`.
	ch := ads_main.open_channel(mut router, 'bp-stream', 2)!
	assert ch.available_credits() == 2

	// Emit 2 frames, exhausting the credit window.
	assert ads_main.emit_channel_data_backpressured(mut router, 'bp-stream', '{"i":1}', .fail, 100)!
	assert ads_main.emit_channel_data_backpressured(mut router, 'bp-stream', '{"i":2}', .fail, 100)!
	assert ch.available_credits() == 0

	// 3rd frame fails under `.fail` and is dropped under `.drop`.
	mut failed_bp := false
	ads_main.emit_channel_data_backpressured(mut router, 'bp-stream', '{"i":3}', .fail, 50) or {
		failed_bp = err.msg().contains('backpressure')
	}
	assert failed_bp
	assert !ads_main.emit_channel_data_backpressured(mut router, 'bp-stream', '{"i":3}', .drop, 50)!

	// Cross-window ack from `secondary` MUST be rejected and MUST NOT credit `bp-stream`.
	mut cross_win_denied := false
	ads_other.handle_ipc_channel_ack(mut router, ipc.new_message('x1', command_ipc_channel_ack,
		'{"channel_id":"bp-stream","credits":2}')) or {
		cross_win_denied = err.msg().contains('owned by window "main"')
	}
	assert cross_win_denied
	assert ch.available_credits() == 0

	// Fast producer waiting for slow consumer ack across threads.
	mut producer_done := false
	done_ptr := &producer_done
	mut rt_copy := router
	producer := spawn fn [ads_main, mut rt_copy, done_ptr] () {
		ads_main.emit_channel_data_backpressured(mut rt_copy, 'bp-stream', '{"i":3}', .wait,
			2000) or { return }
		ads_main.emit_channel_data_backpressured(mut rt_copy, 'bp-stream', '{"i":4}', .wait,
			2000) or { return }
		unsafe {
			*done_ptr = true
		}
	}()

	// Before ack, producer is blocked on frame 3.
	time.sleep(30 * time.millisecond)
	assert !producer_done

	// Consumer sends `ipc.channel_ack` through the router for 2 credits.
	ack_raw := router.dispatch(ipc.new_message('ack1', command_ipc_channel_ack, '{"channel_id":"bp-stream","credits":2}'))!
	ack := json2.decode[ChannelAckResult](ack_raw)!
	assert ack.ok
	assert ack.channel_id == 'bp-stream'
	assert ack.credits == 2

	producer.wait()
	assert producer_done
	emitted_mu.lock()
	assert emitted.len == 4
	emitted_mu.unlock()
}

// test_event_emit_reaches_v_listener_and_second_window covers `#216` page-to-native
// and cross-window event dispatch with deny-by-default capability gating.
fn test_event_emit_reaches_v_listener_and_second_window() {
	root := make_contract_test_root('event_emit_bus')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// Deny-by-default check.
	denied := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut denied_rt := ipc.new_router()
	denied.register(mut denied_rt)
	mut blocked := false
	denied_rt.dispatch(ipc.new_message('e0', command_event_emit, '{"event":"note:saved","payload":{"id":1}}')) or {
		blocked = err.msg().contains('capability denied')
	}
	assert blocked

	// Granted path: both a V listener and a second window observe the page event.
	bus := new_page_event_bus()
	mut v_events := []PageEvent{}
	mut win2_events := []PageEvent{}
	mut win1_events := []PageEvent{}
	v_ptr := &v_events
	w2_ptr := &win2_events
	w1_ptr := &win1_events
	mut mu := sync.new_mutex()

	mut mbus := unsafe { bus }
	mbus.on_event('note:saved', fn [mut mu, v_ptr] (ev PageEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*v_ptr) << ev
		}
	})
	mbus.register_window_sink('main', fn [mut mu, w1_ptr] (ev PageEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*w1_ptr) << ev
		}
	})
	mbus.register_window_sink('inspector', fn [mut mu, w2_ptr] (ev PageEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*w2_ptr) << ev
		}
	})

	ads := new_adapters(scoped, mut logger, grant_all_parity('main'), 'main', '')
	ads.set_event_bus(bus)
	mut router := ipc.new_router()
	ads.register(mut router)

	// Broadcast from `main` reaches V listener and `inspector`, not back to `main`.
	res1 := json2.decode[EventEmitResult](router.dispatch(ipc.new_message('e1', command_event_emit,
		'{"event":"note:saved","payload":{"id":42}}'))!)!
	assert res1.ok
	assert res1.delivered == 2

	// Targeted emit to `inspector`.
	res2 := json2.decode[EventEmitResult](router.dispatch(ipc.new_message('e2', command_event_emit,
		'{"event":"note:saved","target_window":"inspector","payload":{"id":99}}'))!)!
	assert res2.ok
	assert res2.delivered == 2

	mu.lock()
	assert v_events.len == 2
	assert v_events[0].source_window == 'main'
	assert v_events[0].payload.contains('42')
	assert win2_events.len == 2
	assert win2_events[1].payload.contains('99')
	assert win1_events.len == 0
	mu.unlock()
}

struct MockMultiWindowHost {
mut:
	windows           map[int]hosts.WindowSummaryPayload
	label_to_id       map[string]int
	next_id           int = 1
	decorations       map[int]bool
	always_on_top     map[int]bool
	always_on_bottom  map[int]bool
	resizable         map[int]bool
	closable          map[int]bool
	minimizable       map[int]bool
	maximizable       map[int]bool
	min_sizes         map[int]hosts.WindowSizePayload
	max_sizes         map[int]hosts.WindowSizePayload
	centered_ids      []int
	last_icon_path    string
	last_caller       string
	last_title_target int
}

fn (mut h MockMultiWindowHost) set_window_title(id int, _title string) ! {
	h.last_title_target = id
}

fn (mut h MockMultiWindowHost) show_window(_id int) ! {}

fn (mut h MockMultiWindowHost) hide_window(_id int) ! {}

fn (mut h MockMultiWindowHost) focus_window(_id int) ! {}

fn (mut h MockMultiWindowHost) is_window_focused(_id int) !bool {
	return true
}

fn (mut h MockMultiWindowHost) set_window_size(_id int, _w int, _ht int, _l bool) ! {}

fn (mut h MockMultiWindowHost) set_window_position(_id int, _x int, _y int, _l bool) ! {}

fn (mut h MockMultiWindowHost) maximize_window(_id int) ! {}

fn (mut h MockMultiWindowHost) unmaximize_window(_id int) ! {}

fn (mut h MockMultiWindowHost) minimize_window(_id int) ! {}

fn (mut h MockMultiWindowHost) is_window_maximized(_id int) !bool {
	return false
}

fn (mut h MockMultiWindowHost) is_window_minimized(_id int) !bool {
	return false
}

fn (mut h MockMultiWindowHost) is_window_fullscreen(_id int) !bool {
	return false
}

fn (mut h MockMultiWindowHost) set_window_fullscreen(_id int, _e bool) ! {}

fn (mut h MockMultiWindowHost) window_inner_size(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: 800, height: 600 }
}

fn (mut h MockMultiWindowHost) window_outer_size(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: 800, height: 600 }
}

fn (mut h MockMultiWindowHost) window_outer_position(_id int) !hosts.WindowPositionPayload {
	return hosts.WindowPositionPayload{ x: 0, y: 0 }
}

fn (mut h MockMultiWindowHost) window_scale_factor(_id int) !f64 {
	return 1.0
}

fn (mut h MockMultiWindowHost) available_monitors(_id int) ![]hosts.WindowMonitorPayload {
	return []
}

fn (mut h MockMultiWindowHost) primary_monitor(_id int) !hosts.WindowMonitorPayload {
	return hosts.WindowMonitorPayload{}
}

fn (mut h MockMultiWindowHost) open_devtools(_id int) ! {}

fn (mut h MockMultiWindowHost) gdk_backend(_id int) string {
	return 'x11'
}

fn (mut h MockMultiWindowHost) close_window(id int) ! {
	if s := h.windows[id] {
		h.label_to_id.delete(s.label)
	}
	h.windows.delete(id)
}

fn (mut h MockMultiWindowHost) set_window_decorations(id int, enabled bool) ! {
	h.decorations[id] = enabled
}

fn (mut h MockMultiWindowHost) set_window_always_on_top(id int, enabled bool) ! {
	h.always_on_top[id] = enabled
}

fn (mut h MockMultiWindowHost) set_window_always_on_bottom(id int, enabled bool) ! {
	h.always_on_bottom[id] = enabled
}

fn (mut h MockMultiWindowHost) set_window_resizable(id int, enabled bool) ! {
	h.resizable[id] = enabled
}

fn (mut h MockMultiWindowHost) set_window_closable(id int, enabled bool) ! {
	h.closable[id] = enabled
}

fn (mut h MockMultiWindowHost) set_window_minimizable(id int, enabled bool) ! {
	h.minimizable[id] = enabled
}

fn (mut h MockMultiWindowHost) set_window_maximizable(id int, enabled bool) ! {
	h.maximizable[id] = enabled
}

fn (mut h MockMultiWindowHost) set_window_min_size(id int, width int, height int) ! {
	h.min_sizes[id] = hosts.WindowSizePayload{ width: width, height: height }
}

fn (mut h MockMultiWindowHost) set_window_max_size(id int, width int, height int) ! {
	h.max_sizes[id] = hosts.WindowSizePayload{ width: width, height: height }
}

fn (mut h MockMultiWindowHost) set_window_icon(_id int, icon hosts.WindowIconInput) ! {
	h.last_icon_path = icon.path
}

fn (mut h MockMultiWindowHost) center_window(id int) ! {
	h.centered_ids << id
}

fn (mut h MockMultiWindowHost) create_window_from_page(caller string, inp hosts.WindowCreateInput) !hosts.WindowSummaryPayload {
	h.last_caller = caller
	if inp.label in h.label_to_id {
		return error('duplicate label "${inp.label}"')
	}
	id := h.next_id
	h.next_id++
	summary := hosts.WindowSummaryPayload{
		window_id:    id
		label:        inp.label
		title:        if inp.title != '' { inp.title } else { inp.label }
		url:          inp.url
		visible:      inp.visible
		parent_id:    inp.parent_id
		parent_label: inp.parent
	}
	h.windows[id] = summary
	h.label_to_id[inp.label] = id
	return summary
}

fn (mut h MockMultiWindowHost) list_windows() ![]hosts.WindowSummaryPayload {
	mut out := []hosts.WindowSummaryPayload{}
	for _, w in h.windows {
		out << w
	}
	return out
}

fn (mut h MockMultiWindowHost) window_by_label(label string) ?hosts.WindowSummaryPayload {
	id := h.label_to_id[label] or { return none }
	return h.windows[id] or { return none }
}

fn (mut h MockMultiWindowHost) resolve_window_id_by_label(label string) !int {
	return h.label_to_id[label] or { return error('unknown label "${label}"') }
}

// test_window_multi_and_options_commands_capability_and_dispatch covers `#260` & `#261`
// IPC adapters: deny-by-default gating per command, multi-window create/list/get_by_label,
// per-label caller targeting, and all 11 native option setters.
fn test_window_multi_and_options_commands_capability_and_dispatch() {
	root := make_contract_test_root('window_multi_opts')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// 1. Deny-by-default for every new window command.
	denied := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut denied_rt := ipc.new_router()
	denied.register(mut denied_rt)
	for cmd in [command_window_create, command_window_list, command_window_get_by_label,
		command_window_set_decorations, command_window_set_always_on_top,
		command_window_set_always_on_bottom, command_window_set_resizable, command_window_set_closable,
		command_window_set_minimizable, command_window_set_maximizable, command_window_set_min_size,
		command_window_set_max_size, command_window_set_icon, command_window_center] {
		mut blocked := false
		denied_rt.dispatch(ipc.new_message('d', cmd, '{}')) or {
			blocked = err.msg().contains('capability denied')
		}
		assert blocked, 'expected capability denied for ${cmd}'
	}

	// 2. Per-window capability isolation: `main` has all grants, `settings` only has `window.set_title`.
	mut perms := grant_all_parity('main')
	perms.grant(capabilities.Capability{
		window:  'settings'
		command: command_window_set_title
	})
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	mut host := &MockMultiWindowHost{}
	ads.set_window_host(host)
	mut router := ipc.new_router()
	ads.register(mut router)

	// Create `main` and `settings`.
	main_s := json2.decode[WindowSummaryPayload](router.dispatch(ipc.new_message('c1',
		command_window_create, '{"label":"main","title":"Main","url":"vulpi://app/"}'))!)!
	assert main_s.window_id == 1 && main_s.label == 'main'

	set_s := json2.decode[WindowSummaryPayload](router.dispatch(ipc.new_message('c2',
		command_window_create, '{"label":"settings","title":"Settings","url":"vulpi://app/settings","parent":"main"}'))!)!
	assert set_s.window_id == 2 && set_s.label == 'settings' && set_s.parent_label == 'main'
	assert set_s.url == 'vulpi://app/settings'

	// Duplicate label rejected.
	mut dup_failed := false
	router.dispatch(ipc.new_message('c3', command_window_create, '{"label":"settings"}')) or {
		dup_failed = true
	}
	assert dup_failed

	// List & get_by_label.
	listed := json2.decode[[]WindowSummaryPayload](router.dispatch(ipc.new_message('l1',
		command_window_list, ''))!)!
	assert listed.len == 2
	found := json2.decode[WindowSummaryPayload](router.dispatch(ipc.new_message('g1',
		command_window_get_by_label, '{"label":"settings"}'))!)!
	assert found.window_id == 2 && found.url == 'vulpi://app/settings'
	missing := router.dispatch(ipc.new_message('g2', command_window_get_by_label,
		'{"label":"nope"}'))!
	assert missing == 'null'

	// Authenticated caller `settings` can call `window.set_title` (targets window 2!)
	// but is DENIED `window.set_decorations`.
	_ = router.dispatch(ipc.Message{
		id:      't1'
		command: command_window_set_title
		payload: '{"title":"Prefs"}'
		window:  'settings'
	})!
	assert host.last_title_target == 2
	mut settings_denied := false
	router.dispatch(ipc.Message{
		id:      't2'
		command: command_window_set_decorations
		payload: '{"decorations":false}'
		window:  'settings'
	}) or { settings_denied = err.msg().contains('capability denied') }
	assert settings_denied

	// All 11 runtime option setters target `settings` via label from `main`.
	_ = router.dispatch(ipc.new_message('s1', command_window_set_decorations, '{"label":"settings","decorations":false}'))!
	_ = router.dispatch(ipc.new_message('s2', command_window_set_always_on_top, '{"label":"settings","always_on_top":true}'))!
	_ = router.dispatch(ipc.new_message('s3', command_window_set_always_on_bottom, '{"label":"settings","always_on_bottom":true}'))!
	_ = router.dispatch(ipc.new_message('s4', command_window_set_resizable, '{"label":"settings","resizable":false}'))!
	_ = router.dispatch(ipc.new_message('s5', command_window_set_closable, '{"label":"settings","closable":false}'))!
	_ = router.dispatch(ipc.new_message('s6', command_window_set_minimizable, '{"label":"settings","minimizable":false}'))!
	_ = router.dispatch(ipc.new_message('s7', command_window_set_maximizable, '{"label":"settings","maximizable":false}'))!
	_ = router.dispatch(ipc.new_message('s8', command_window_set_min_size, '{"label":"settings","width":320,"height":240}'))!
	_ = router.dispatch(ipc.new_message('s9', command_window_set_max_size, '{"label":"settings","width":900,"height":700}'))!
	_ = router.dispatch(ipc.new_message('s10', command_window_set_icon, '{"label":"settings","path":"/tmp/icon.png"}'))!
	_ = router.dispatch(ipc.new_message('s11', command_window_center, '{"label":"settings"}'))!

	assert host.decorations[2] == false
	assert host.always_on_top[2] == true
	assert host.always_on_bottom[2] == true
	assert host.resizable[2] == false
	assert host.closable[2] == false
	assert host.minimizable[2] == false
	assert host.maximizable[2] == false
	assert host.min_sizes[2].width == 320 && host.min_sizes[2].height == 240
	assert host.max_sizes[2].width == 900 && host.max_sizes[2].height == 700
	assert host.last_icon_path == '/tmp/icon.png'
	assert 2 in host.centered_ids
}
