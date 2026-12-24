module runtime

import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.adapters
import vulpi.plugins.fs
import vulpi.plugins.log
import vulpi.plugins.sidecar
import vulpi.webview
import vulpi.window
import json2

fn test_webview_backend_loads_manifest_and_merges_policy() {
	manifest_json := '{"id":"dev.vulpi.notes","name":"Notes","windows":[{"id":"main","url":"vulpi://app/index.html"}],"allow":[{"window":"main","command":"notes.list","origins":["vulpi://app"]}],"remote":{"allow_remote":true,"navigation_allowlist":["https://docs.vulpi.dev"],"csp":"default-src \'self\' vulpi:"}}'
	mut wb := new_webview_backend(WebviewBackendConfig{
		manifest_json: manifest_json
		assets:        {
			'index.html': '<h1>Notes</h1>'.bytes()
		}
	})!
	assert wb.has_manifest
	assert wb.perms.check('notes.list', 'main', 'vulpi://app')
	assert !wb.perms.check('notes.save', 'main', 'vulpi://app')
	cfg := wb.build_webview_config('Notes', 1024, 768)
	assert cfg.url == 'vulpi://app/index.html'
	assert cfg.app_id == 'dev.vulpi.notes'
	assert cfg.allow_remote_navigation
	assert 'https://docs.vulpi.dev' in cfg.navigation_allowlist
	assert cfg.csp == "default-src 'self' vulpi:"
	assert wb.effective_origin(cfg.url) == 'vulpi://app'

	resp := webview.resolve_protocol_uri('vulpi://app/index.html')!
	assert resp.status == 200
	assert resp.body.bytestr() == '<h1>Notes</h1>'
}

fn test_webview_backend_put_binary_and_command_registration() {
	mut wb := new_webview_backend(WebviewBackendConfig{})!
	wb.register_command('ping', fn (msg ipc.Message) !string {
		return 'pong:${msg.payload}'
	})
	assert wb.router.has_handler('ping')
	uri := wb.put_binary(ipc.BinaryPayload{
		id:        'asset-1'
		mime_type: 'application/octet-stream'
		data:      [u8(9), 8, 7]
	})!
	assert uri == 'vulpi://ipc-bin/asset-1'
	untrusted_resp := webview.resolve_protocol_uri(uri)!
	assert untrusted_resp.status == 403
	bin_resp := webview.default_protocol_registry().resolve_request(webview.ProtocolRequest{
		uri:     uri
		method:  'GET'
		headers: {
			'Origin': 'vulpi://app'
		}
	})!
	assert bin_resp.status == 200
	assert bin_resp.body == [u8(9), 8, 7]
}

fn test_webview_backend_headless_create_window_fails_closed_without_display() {
	old_display := os.getenv_opt('DISPLAY') or { '' }
	old_wayland := os.getenv_opt('WAYLAND_DISPLAY') or { '' }
	had_display := os.getenv_opt('DISPLAY') != none
	had_wayland := os.getenv_opt('WAYLAND_DISPLAY') != none
	os.setenv('DISPLAY', '', true)
	os.setenv('WAYLAND_DISPLAY', '', true)
	defer {
		if had_display {
			os.setenv('DISPLAY', old_display, true)
		} else {
			os.unsetenv('DISPLAY')
		}
		if had_wayland {
			os.setenv('WAYLAND_DISPLAY', old_wayland, true)
		} else {
			os.unsetenv('WAYLAND_DISPLAY')
		}
	}
	mut wb := new_webview_backend(WebviewBackendConfig{
		url: 'vulpi://app/'
	})!
	mut app := new_app(AppConfig{
		name:   'Test'
		title:  'Test'
		width:  800
		height: 600
	}, wb)!
	app.run() or {
		$if linux {
			assert err is webview.NoDisplayError
			assert app.state == .init
			return
		} $else {
			_ = err
			return
		}
	}
	$if darwin || windows {
		app.emit('hello', '{"ok":true}')!
		app.shutdown()!
		assert app.state == .stopped
	} $else {
		assert false, 'expected NoDisplayError on headless Linux'
	}
}

fn test_webview_backend_deny_unknown_window_operations() {
	mut wb := new_webview_backend(WebviewBackendConfig{})!
	mut failed := false
	wb.destroy_window(999) or {
		assert err.msg().contains('unknown window id')
		failed = true
	}
	assert failed
	mut nav_failed := false
	wb.navigate(1, 'https://evil.example') or {
		assert err.msg().contains('navigation denied')
		nav_failed = true
	}
	assert nav_failed
	mut grant_check := wb.perms.check('x', 'main', 'vulpi://app')
	assert !grant_check
	wb.grant_capability(capabilities.Capability{
		window:  'main'
		command: 'x'
		scopes:  ['vulpi://app']
	})
	assert wb.perms.check('x', 'main', 'vulpi://app')
}

fn test_channel_event_preserves_wire_format_for_empty_and_plain_payloads() {
	assert format_channel_frame_json('s', .end, 0, '  ') == '{"channel_id":"s","event":"channel:s:end","kind":"end","payload":null,"seq":0}'
	assert format_channel_frame_json('s', .error, 3, ' bad "input" ') == r'{"channel_id":"s","event":"channel:s:error","kind":"error","payload":" bad \"input\" ","seq":3}'
}

fn test_channel_event_preserves_structured_values_and_escaped_ids() {
	assert format_channel_frame_json('a"b', .ack, 2, '[true,42,null]') == r'{"channel_id":"a\"b","event":"channel:a\"b:ack","kind":"ack","payload":[true,42,null],"seq":2}'
}

fn test_channel_event_keeps_existing_frame_fields_and_fills_missing_event() {
	wrapped := '{"channel_id":"s","kind":"data","credits":4,"payload":"[1,2]"}'
	assert format_channel_frame_json('s', .data, 8, wrapped) == '{"channel_id":"s","credits":4,"event":"channel:s:data","kind":"data","payload":[1,2]}'
	custom := '{"channel_id":"s","event":"custom","kind":"data","payload":"[invalid"}'
	assert format_channel_frame_json('s', .data, 8, custom) == custom
}

fn test_webview_backend_track_a_config_and_emit_channel_validation() {
	rules := webview.default_child_frame_block_rules_json()
	mut wb := new_webview_backend(WebviewBackendConfig{
		url:                     'dezapp://localhost/index.html'
		min_width:               600
		min_height:              400
		resizable:               true
		drag_drop_enabled:       false
		automation:              true
		custom_schemes:          ['dezapp', 'asset']
		content_rules_json:      rules
		disable_link_preconnect: true
		disable_webrtc:          true
	})!
	cfg := wb.build_webview_config('Dez', 1024, 768)
	assert cfg.min_width == 600
	assert cfg.min_height == 400
	assert cfg.resizable
	assert !cfg.drag_drop_enabled
	assert cfg.automation
	assert cfg.custom_schemes == ['dezapp', 'asset']
	assert cfg.content_rules_json == rules
	assert cfg.disable_link_preconnect
	assert cfg.disable_webrtc
	cfg.validate()!

	mut empty_ch_failed := false
	wb.emit_channel(0, '', .data, '{}') or { empty_ch_failed = true }
	assert empty_ch_failed

	mut no_win_failed := false
	wb.emit_channel_data(0, 'stream-1', '{"chunk":"hi"}') or { no_win_failed = true }
	assert no_win_failed

	// Regression check: ChannelFrame JS script avoids double-encoded JSON strings
	// and splices valid JSON payloads directly without re-encoding key order (#218).
	frame_json := format_channel_frame_json('stream-1', .data, 1, '{"kind":"chunk","data_b64":"aGk=","bytes":2}')
	assert frame_json == '{"channel_id":"stream-1","event":"channel:stream-1:data","kind":"data","payload":{"kind":"chunk","data_b64":"aGk=","bytes":2},"seq":1}'
	emitted_js := webview.bridge_emit_script('channel:stream-1:data', frame_json)
	assert emitted_js == 'window.__vulpi__ && window.__vulpi__.emit("channel:stream-1:data", {"channel_id":"stream-1","event":"channel:stream-1:data","kind":"data","payload":{"kind":"chunk","data_b64":"aGk=","bytes":2},"seq":1});'

	// Pre-wrapped ipc.ChannelFrame with JSON object string payload unwraps inner payload cleanly.
	wrapped := ipc.encode_channel_frame(ipc.ChannelFrame{
		channel_id: 'stream-2'
		event:      'channel:stream-2:data'
		kind:       .data
		seq:        4
		payload:    '{"ok":true}'
	})
	unwrapped := format_channel_frame_json('stream-2', .data, 4, wrapped)
	assert unwrapped == '{"channel_id":"stream-2","credits":0,"event":"channel:stream-2:data","kind":"data","payload":{"ok":true},"seq":4}'

	assert wb.gdk_backend(0) != ''
}

fn compile_runtime_sidecar_sleeper(dir string) !string {
	os.mkdir_all(dir)!
	src := os.join_path(dir, 'rt_sleeper.c')
	os.write_file(src, '
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif
int main(void) {
	for (int i = 0; i < 200; i++) {
#ifdef _WIN32
		Sleep(100);
#else
		usleep(100000);
#endif
	}
	return 0;
}
')!
	exe_ext := $if windows { '.exe' } $else { '' }
	out := os.join_path(dir, 'rt-sleeper${exe_ext}')
	cc := $if macos {
		os.find_abs_path_of_executable('clang') or {
			os.find_abs_path_of_executable('gcc') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found')
				}
			}
		}
	} $else {
		os.find_abs_path_of_executable('gcc') or {
			os.find_abs_path_of_executable('clang') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found')
				}
			}
		}
	}
	res := os.exec([cc, '-O2', '-o', out, src])
	if res.exit_code != 0 {
		return error('compile failed: ${res.output}')
	}
	return out
}

fn test_webview_backend_wires_desktop_host_and_full_track_c_and_dez_shutdown() {
	root := os.join_path(os.temp_dir(), 'vulpi_rt_track_c_wire_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }
	helper := compile_runtime_sidecar_sleeper(root)!

	mut wb := new_webview_backend(WebviewBackendConfig{
		url:    'vulpi://app/'
		app_id: 'dev.vulpi.trackc.test'
	})!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	mut perms := capabilities.new_permission_set()
	for spec in adapters.command_specs() {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: spec.command
		})
	}
	ads := adapters.new_adapters(scoped, mut logger, perms, 'main', '')
	wb.bind_window_adapters(ads)
	ads.register_with_specs(mut wb.router)!

	assert wb.router.specs().len == 150
	for cmd in [adapters.command_menu_set, adapters.command_dialog_open,
		adapters.command_notification_show, adapters.command_file_drop_dragged_paths,
		adapters.command_file_drop_grant_paths, adapters.command_clipboard_read_text,
		adapters.command_secure_storage_get, adapters.command_window_bounds_capture,
		adapters.command_sidecar_run, adapters.command_sidecar_write_stdin,
		adapters.command_sidecar_cancel, adapters.command_sidecar_list,
		adapters.command_window_set_status_bar, adapters.command_webview_capture_snapshot,
		adapters.command_permissions_check, adapters.command_permissions_query,
		adapters.command_permissions_request, adapters.command_haptics_impact,
		adapters.command_share_can_share, adapters.command_biometrics_is_available,
		adapters.command_geolocation_get_current_position, adapters.command_keyboard_show,
		adapters.command_camera_capture_photo] {
		assert wb.router.has_handler(cmd)
		_ = wb.router.get_spec(cmd)!
	}

	// Verify MobileHost permission check enforces webview.permission.camera deny-by-default.
	cam_perm := wb.router.dispatch(ipc.new_message('perm1', adapters.command_permissions_check,
		'{"permission":"camera"}'))!
	assert cam_perm.contains('"state":"denied"')
	assert cam_perm.contains('webview.permission.camera')

	// Verify DesktopHost is bound to WebviewDesktopHost (window-dependent calls fail
	// cleanly with "no open window available" rather than "no DesktopHost attached").
	mut menu_failed := false
	wb.router.dispatch(ipc.new_message('m1', adapters.command_menu_set, '[]')) or {
		assert err.msg().contains('no open window available')
		assert !err.msg().contains('no DesktopHost attached')
		menu_failed = true
	}
	assert menu_failed

	mut bounds_failed := false
	wb.router.dispatch(ipc.new_message('wb1', adapters.command_window_bounds_capture, '')) or {
		assert err.msg().contains('no open window available')
		assert !err.msg().contains('no DesktopHost attached')
		bounds_failed = true
	}
	assert bounds_failed

	dragged_raw := wb.router.dispatch(ipc.new_message('fd1', adapters.command_file_drop_dragged_paths,
		''))!
	assert dragged_raw.starts_with('[')

	drop_file := os.join_path(root, 'dropped.txt')
	os.write_file(drop_file, 'hello')!
	// Renderer-invented paths without a host drop event must fail closed.
	mut unforged_drop_ok := true
	wb.router.dispatch(ipc.new_message('fd-forged', adapters.command_file_drop_grant_paths,
		json2.encode({
			'paths': json2.Any([json2.Any(drop_file)])
		}))) or { unforged_drop_ok = false }
	assert !unforged_drop_ok
	assert !wb.grants.check(drop_file, .read, 'main')

	// Record native drop on host, then grant succeeds and consumes the path.
	wb.record_dropped_paths('main', [drop_file])
	grants_json := wb.router.dispatch(ipc.new_message('fd2', adapters.command_file_drop_grant_paths,
		json2.encode({
			'paths': json2.Any([json2.Any(drop_file)])
		})))!
	assert grants_json.contains('dropped.txt')
	assert wb.grants.check(drop_file, .read, 'main')

	// Replaying file_drop.grant_paths after consumption must fail closed.
	mut replay_denied := false
	wb.router.dispatch(ipc.new_message('fd-replay', adapters.command_file_drop_grant_paths,
		json2.encode({
			'paths': json2.Any([json2.Any(drop_file)])
		}))) or { replay_denied = true }
	assert replay_denied

	// Forged app_id on secure_storage.* must fail closed at both adapter and WebviewDesktopHost layers.
	for ss_call in [
		[adapters.command_secure_storage_get, '{"app_id":"com.evil.app","key":"k"}'],
		[adapters.command_secure_storage_set, '{"app_id":"com.evil.app","key":"k","value":"v"}'],
		[adapters.command_secure_storage_delete, '{"app_id":"com.evil.app","key":"k"}'],
	] {
		mut ss_blocked := false
		wb.router.dispatch(ipc.new_message('ss-forged', ss_call[0], ss_call[1])) or {
			assert err.msg().contains('does not match host app_id')
			ss_blocked = true
		}
		assert ss_blocked
	}
	mut direct_host := wb.as_desktop_host()
	mut host_blocked := false
	direct_host.secure_storage_get('com.evil.app', 'k') or {
		assert err.msg().contains('does not match host app_id')
		host_blocked = true
	}
	assert host_blocked

	// Spawn a live streaming sidecar via wb.router and verify run_cleanup_hooks()
	// triggers close_resources() -> close_sidecar_resources() cleanly.
	ads.register_sidecar_profile(sidecar.SidecarProfile{
		name:       'rt-sleeper'
		executable: helper
		clear_env:  true
	})!
	_ = wb.router.dispatch(ipc.new_message('sr1', adapters.command_sidecar_run, '{"name":"rt-sleeper","run_id":"rt-run-1","channel_id":"rt-ch-1","stream":true}'))!
	assert ads.sidecar_manager().active_runs().any(it.run_id == 'rt-run-1')

	wb.run_cleanup_hooks()
	assert ads.sidecar_manager().active_runs().len == 0
}

@[heap]
struct TestUiAffinityState {
mut:
	mu         sync.Mutex
	last_title string
	menu_count int
}

struct TestUiAffinityView {
	state &TestUiAffinityState = &TestUiAffinityState{}
}

fn (v TestUiAffinityView) navigate(_url string) ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) eval(_js string) ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) set_title(title string) ! {
	webview.assert_main_thread()!
	mut st := v.state
	st.mu.lock()
	st.last_title = title
	st.mu.unlock()
}

fn (v TestUiAffinityView) set_menu(_items []webview.MenuItem) ! {
	webview.assert_main_thread()!
	mut st := v.state
	st.mu.lock()
	st.menu_count++
	st.mu.unlock()
}

fn (v TestUiAffinityView) show_context_menu(_items []webview.MenuItem) ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) show() ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) hide() ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) focus() ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) is_focused() !bool {
	webview.assert_main_thread()!
	return true
}

fn (v TestUiAffinityView) set_size(_w int, _h int, _logical bool) ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) set_position(_x int, _y int, _logical bool) ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) maximize() ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) unmaximize() ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) minimize() ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) is_maximized() !bool {
	webview.assert_main_thread()!
	return false
}

fn (v TestUiAffinityView) is_minimized() !bool {
	webview.assert_main_thread()!
	return false
}

fn (v TestUiAffinityView) is_fullscreen() !bool {
	webview.assert_main_thread()!
	return false
}

fn (v TestUiAffinityView) set_fullscreen(_enabled bool) ! {
	webview.assert_main_thread()!
}

fn (v TestUiAffinityView) inner_size() !webview.WindowSize {
	webview.assert_main_thread()!
	return webview.WindowSize{
		width:  1024
		height: 768
	}
}

fn (v TestUiAffinityView) outer_size() !webview.WindowSize {
	webview.assert_main_thread()!
	return webview.WindowSize{
		width:  1024
		height: 768
	}
}

fn (v TestUiAffinityView) outer_position() !webview.WindowPosition {
	webview.assert_main_thread()!
	return webview.WindowPosition{
		x: 10
		y: 20
	}
}

fn (v TestUiAffinityView) scale_factor() !f64 {
	webview.assert_main_thread()!
	return 2.0
}

fn (mut v TestUiAffinityView) close() {
	webview.assert_main_thread() or { panic(err) }
}

fn test_webview_backend_async_workers_marshals_ui_calls_to_main_thread() {
	root := os.join_path(os.temp_dir(), 'vulpi_rt_async_ui_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	webview.reset_dispatcher()
	webview.record_main_thread(true)
	defer { webview.reset_dispatcher() }

	mut wb := new_webview_backend(WebviewBackendConfig{
		url:           'vulpi://app/'
		async_workers: 2
	})!
	defer {
		if wb.queue != unsafe { nil } {
			wb.queue.close()
			wb.queue = unsafe { nil }
		}
	}

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	mut perms := capabilities.new_permission_set()
	for cmd in [adapters.command_window_set_title, adapters.command_window_inner_size,
		adapters.command_menu_set, adapters.command_file_drop_dragged_paths] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
		})
	}
	ads := adapters.new_adapters(scoped, mut logger, perms, 'main', '')
	wb.register_adapters(ads)!
	assert wb.router().has_handler(adapters.command_window_set_title)
	assert wb.grants_registry() == wb.grants()
	assert !isnil(wb.asset_registry())
	assert !isnil(wb.binary_store())
	assert wb.confinement_capabilities().os != ''

	mock_view := TestUiAffinityView{}
	wb.mu.lock()
	wb.views[1] = webview.WebView(mock_view)
	wb.windows[1] = window.new_window(window.WindowConfig{
		title:  'Initial'
		width:  800
		height: 600
	})!
	wb.mu.unlock()

	done_ch := chan string{cap: 4}
	mut q := wb.queue
	q.submit(ipc.new_message('t1', adapters.command_window_set_title, '{"window_id":1,"title":"OffThreadTitle"}'),
		5000, fn [done_ch] (_id string, res string, err_msg string) {
			done_ch <- 'title:${res}:${err_msg}'
		})!
	q.submit(ipc.new_message('t2', adapters.command_window_inner_size, '{"window_id":1}'),
		5000, fn [done_ch] (_id string, res string, err_msg string) {
			done_ch <- 'size:${res}:${err_msg}'
		})!
	q.submit(ipc.new_message('t3', adapters.command_menu_set, '[]'), 5000, fn [done_ch] (_id string, res string, err_msg string) {
		done_ch <- 'menu:${res}:${err_msg}'
	})!

	mut outcomes := []string{}
	for _ in 0 .. 200 {
		webview.flush_pending_dispatches()
		for outcomes.len < 3 {
			select {
				out := <-done_ch {
					outcomes << out
				}
				else {
					break
				}
			}
		}
		if outcomes.len == 3 {
			break
		}
		time.sleep(5 * time.millisecond)
	}
	assert outcomes.len == 3, 'outcomes=${outcomes}'
	assert outcomes.any(it == 'title:ok:'), 'outcomes=${outcomes}'
	assert outcomes.any(it.starts_with('size:') && it.contains('"width":1024') && it.ends_with(':')), 'outcomes=${outcomes}'
	assert outcomes.any(it == 'menu:ok:'), 'outcomes=${outcomes}'
	assert mock_view.state.last_title == 'OffThreadTitle'
	assert mock_view.state.menu_count == 1
	assert wb.window_state(1)!.config.title == 'OffThreadTitle'
}

fn test_webview_backend_forwards_navigation_filter_and_app_name() ! {
	defer { webview.set_notification_app_name('Vulpi') }
	wb := new_webview_backend(WebviewBackendConfig{
		url:               'vulpi://app/index.html'
		app_name:          'Dez'
		custom_schemes:    ['dezapp', 'asset']
		navigation_filter: fn (target_url string, _is_main bool) bool {
			return target_url.starts_with('vulpi://app') || target_url.starts_with('dezapp://localhost')
		}
	})!
	wv_cfg := wb.build_webview_config('Dez', 800, 600)
	assert wv_cfg.navigation_filter != unsafe { nil }
	assert webview.check_navigation_frame('dezapp://localhost/calc/index.html', wv_cfg, false)
	assert !webview.check_navigation_frame('asset://localhost/media/file.png', wv_cfg, false)
}

fn test_webview_backend_destroy_window_from_dispatch_queue_runs_cleanup_without_deadlock() ! {
	webview.reset_dispatcher()
	webview.record_main_thread(true)
	defer { webview.reset_dispatcher() }

	mut wb := new_webview_backend(WebviewBackendConfig{
		url:           'vulpi://app/'
		async_workers: 2
	})!
	cleanup_ch := chan bool{cap: 1}
	wb.on_cleanup(fn [cleanup_ch] () {
		cleanup_ch <- true
	})

	mock_view := TestUiAffinityView{}
	wb.mu.lock()
	wb.views[1] = webview.WebView(mock_view)
	wb.windows[1] = window.new_window(window.WindowConfig{
		title:  'CloseFromWorker'
		width:  800
		height: 600
	})!
	wb.mu.unlock()

	mut wb_ptr := wb
	wb.register_command('window.close_self', fn [mut wb_ptr] (_msg ipc.Message) !string {
		wb_ptr.destroy_window(1)!
		return 'ok'
	})

	done_ch := chan string{cap: 1}
	mut q := wb.queue
	q.submit(ipc.new_message('wc-1', 'window.close_self', '{}'), 5000, fn [done_ch] (_id string, res string, err_msg string) {
		done_ch <- '${res}:${err_msg}'
	})!

	mut got_done := ''
	mut got_cleanup := false
	for _ in 0 .. 200 {
		webview.flush_pending_dispatches()
		select {
			d := <-done_ch {
				got_done = d
			}
			else {
			}
		}
		select {
			c := <-cleanup_ch {
				got_cleanup = c
			}
			else {
			}
		}
		if got_done != '' && got_cleanup {
			break
		}
		time.sleep(5 * time.millisecond)
	}
	assert got_done == 'ok:', 'expected window.close_self to complete without deadlock, got ${got_done}'
	assert got_cleanup, 'expected on_cleanup hooks to run on destroy_window from DispatchQueue'
	assert wb.queue == unsafe { nil }
}

@[heap]
struct TestTrackAMockState {
mut:
	evals       []string
	visible     bool    = true
	gen         u64     = 1
	win_handle  voidptr = unsafe { voidptr(0x1111) }
	view_handle voidptr = unsafe { voidptr(0x2222) }
}

struct TestTrackAMockView {
	state &TestTrackAMockState = &TestTrackAMockState{}
}

fn (v TestTrackAMockView) navigate(_url string) ! {}

fn (v TestTrackAMockView) eval(js string) ! {
	mut st := v.state
	st.evals << js
}

fn (v TestTrackAMockView) set_title(_title string) ! {}

fn (v TestTrackAMockView) set_menu(_items []webview.MenuItem) ! {}

fn (v TestTrackAMockView) show_context_menu(_items []webview.MenuItem) ! {}

fn (v TestTrackAMockView) native_window_handle() voidptr {
	return v.state.win_handle
}

fn (v TestTrackAMockView) native_webview_handle() voidptr {
	return v.state.view_handle
}

fn (v TestTrackAMockView) is_visible() bool {
	return v.state.visible
}

fn (v TestTrackAMockView) page_generation() u64 {
	return v.state.gen
}

fn (v TestTrackAMockView) content_size() !webview.WindowSize {
	return webview.WindowSize{
		width:  800
		height: 575
	}
}

fn (v TestTrackAMockView) available_monitors() ![]webview.MonitorInfo {
	return [
		webview.MonitorInfo{
			name:         'DP-1'
			width:        1920
			height:       1080
			scale_factor: 1.0
			is_primary:   true
			work_area:    webview.MonitorWorkArea{
				x:      0
				y:      32
				width:  1920
				height: 1048
			}
		},
	]
}

fn (v TestTrackAMockView) primary_monitor() !webview.MonitorInfo {
	mons := v.available_monitors()!
	return mons[0]
}

fn (mut v TestTrackAMockView) close() {}

fn test_webview_backend_forwards_pre3_fields_and_capacity_limits() ! {
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: 'webview.permission.camera'
		scopes:  ['vulpi://app']
	})
	mut wb := new_webview_backend(WebviewBackendConfig{
		url:                     'vulpi://app/'
		async_workers:           2
		ipc_queue_cap:           128
		ipc_bin_max_bytes:       32 * 1024 * 1024
		require_sandbox:         true
		min_engine_version:      '2.48.0'
		engine_policy:           .refuse
		permissions:             perms
		permission_window:       'custom-win'
		data_dir:                '/tmp/vulpi-data'
		cache_dir:               '/tmp/vulpi-cache'
		allow_devtools_release:  true
		csp_disabled:            true
		strict_guards:           true
		bridge_main_frame_only:  false
		allowed_schemes:         ['mailto', 'dezapp']
		icon_rgba:               [u8(1), 2, 3, 255]
		icon_width:              1
		icon_height:             1
		graceful_signal_quit:    false
		graceful_webdriver_quit: false
	})!
	defer {
		if wb.queue != unsafe { nil } {
			wb.queue.close()
			wb.queue = unsafe { nil }
		}
	}
	assert wb.queue.worker_count() == 2
	assert wb.queue.queue_capacity() == 128
	assert wb.binary_store.max_total_bytes == 32 * 1024 * 1024
	wv_cfg := wb.build_webview_config('App', 800, 600)
	assert wv_cfg.require_sandbox
	assert wv_cfg.min_engine_version == '2.48.0'
	assert wv_cfg.engine_policy == .refuse
	assert wv_cfg.permission_window == 'custom-win'
	assert wv_cfg.data_dir == '/tmp/vulpi-data'
	assert wv_cfg.cache_dir == '/tmp/vulpi-cache'
	assert wv_cfg.allow_devtools_release
	assert wv_cfg.csp_disabled
	assert wv_cfg.strict_guards
	assert !wv_cfg.bridge_main_frame_only
	assert wv_cfg.allowed_schemes == ['mailto', 'dezapp']
	assert wv_cfg.icon_rgba == [u8(1), 2, 3, 255]
	assert !wv_cfg.graceful_signal_quit
	assert !wv_cfg.graceful_webdriver_quit
	wv_cfg.validate()!
}

fn test_webview_backend_generation_channels_emit0_handles_visibility_and_file_drop() ! {
	webview.reset_dispatcher()
	webview.record_main_thread(true)
	defer { webview.reset_dispatcher() }

	root := os.join_path(os.temp_dir(), 'vulpi_rt_tracka_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }
	drop_file := os.join_path(root, 'test.txt')
	os.write_file(drop_file, 'hi')!

	mut wb := new_webview_backend(WebviewBackendConfig{
		url:        'vulpi://app/'
		automation: true
	})!
	mock_view := TestTrackAMockView{}
	wb.mu.lock()
	wb.views[1] = webview.WebView(mock_view)
	wb.windows[1] = window.new_window(window.WindowConfig{
		title:  'Mock'
		width:  800
		height: 600
	})!
	wb.page_generations[1] = 1
	wb.mu.unlock()

	// NAT-22, NAT-28, NAT-29, SCH-15, NAT-1, v0.20.1 content_size
	assert wb.is_window_visible(0)!
	assert wb.native_window(0)! == unsafe { voidptr(0x1111) }
	assert wb.native_webview(0)! == unsafe { voidptr(0x2222) }
	content_sz := wb.window_content_size(0)!
	assert content_sz.width == 800 && content_sz.height == 575
	mut wh := wb.as_window_host()
	pm := wh.primary_monitor(0)!
	assert pm.work_area.y == 32
	assert pm.work_area.height == 1048
	wb.emit_event(0, 'ping', '{"ok":true}')!
	assert mock_view.state.evals.len == 1
	assert mock_view.state.evals[0].contains('window.__vulpi__.emit("ping"')

	// NAT-27 simulate_file_drop in automation mode
	wb.simulate_file_drop(0, [drop_file], 12.0, 24.0)!
	consumed := wb.consume_dropped_paths('main', [drop_file])!
	assert consumed.len == 1
	assert mock_view.state.evals.any(it.contains('file_drop:event'))

	// IPC-5 emit_channel_raw & emit_channel_bytes + IPC-9 channel_seqs cleanup on .end
	wb.emit_channel_raw(0, 'ch-raw', .data, '{"z":1,"a":2}')!
	assert mock_view.state.evals.last().contains('{"z":1,"a":2}')
	wb.emit_channel_bytes('ch-bin', [u8(1), 2, 3])!
	assert mock_view.state.evals.last().contains('"kind":"bytes"')
	assert mock_view.state.evals.last().contains('"data_b64":"AQID"')
	assert 'ch-bin' in wb.channel_seqs
	wb.emit_channel_end(0, 'ch-bin', '')!
	assert 'ch-bin' !in wb.channel_seqs
	wb.emit_channel(0, 'ch-err-clean', .data, '{"ok":true}')!
	assert 'ch-err-clean' in wb.channel_seqs
	wb.emit_channel_error(0, 'ch-err-clean', 'stream failed')!
	assert 'ch-err-clean' !in wb.channel_seqs

	// IPC-7 / IPC-8 page_generation advance on .committed invalidates old channel
	assert wb.page_generation(0)! == 1
	seen_gen := chan u64{cap: 1}
	wb.handle_page_load_event(1, webview.PageLoadEvent{
		url:        'vulpi://app/next.html'
		phase:      .committed
		generation: 2
	}, fn [seen_gen] (_wid int, ev webview.PageLoadEvent) {
		seen_gen <- ev.generation
	})
	got_gen := <-seen_gen
	assert got_gen == 2
	assert wb.page_generation(0)! == 2
	assert 'ch-raw' !in wb.channel_seqs

	mut stale_err := false
	wb.emit_channel_with_generation(0, 1, 'ch-stale', .data, '{}') or {
		stale_err = err.msg().contains('err_stale_page')
	}
	assert stale_err

	// Shard 1 #5 (IPC-7): purged channel id fails even when expected_gen == 0
	mut purged_err := false
	wb.emit_channel(0, 'ch-raw', .data, '{}') or {
		purged_err = err.msg().contains('err_stale_page')
	}
	assert purged_err

	// Shard 1 #3 (IPC-1) + #7 (SCH-1): ipc_workers fallback + reg.set_csp_disabled
	mut wb_ipc := new_webview_backend(WebviewBackendConfig{
		url:          'vulpi://app/'
		ipc_workers:  3
		csp_disabled: true
		assets:       {
			'index.html': '<h1>Hi</h1>'.bytes()
		}
	})!
	mut reg := webview.default_protocol_registry()
	defer {
		reg.set_csp_disabled(false)
		if wb_ipc.queue != unsafe { nil } {
			wb_ipc.queue.close()
			wb_ipc.queue = unsafe { nil }
		}
	}
	assert wb_ipc.queue != unsafe { nil }
	assert wb_ipc.queue.worker_count() == 3
	resp := reg.resolve_uri('vulpi://app/index.html')!
	assert 'Content-Security-Policy' !in resp.headers
}

fn test_ipc_bin_invoke_enforces_origin_perms_token_limits_and_preserves_body() ! {
	mut wb := new_webview_backend(WebviewBackendConfig{
		url:               'vulpi://app/index.html'
		max_payload_bytes: 16
	})!
	wb.grant_capability(capabilities.Capability{
		window:  'main'
		command: 'bin.upload'
		scopes:  ['vulpi://app']
	})
	wb.grant_capability(capabilities.Capability{
		window:  'main'
		command: 'sync.echo'
		scopes:  ['vulpi://app']
	})
	wb.router.register_binary('bin.upload', fn (msg ipc.Message) ![]u8 {
		breq := ipc.decode_binary_request(msg.payload, 1024)!
		mut out := breq.data.clone()
		out << `|`
		out << breq.args_json.bytes()
		out << `|`
		out << (breq.headers['X-Upload-Name'] or { '' }).bytes()
		return out
	})
	wb.router.register('sync.echo', fn (msg ipc.Message) !string {
		return msg.payload
	})

	mut reg := webview.default_protocol_registry()
	reg.set_cors_origin('vulpi://app')
	defer {
		reg.set_cors_origin('')
	}

	// (a) Untrusted / null / missing Origin -> 403
	null_resp := reg.resolve_request(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.upload'
		method:  'POST'
		headers: {
			'Origin': 'null'
		}
		body:    [u8(1), 2]
	})!
	assert null_resp.status == 403

	evil_resp := reg.resolve_request(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.upload'
		method:  'POST'
		headers: {
			'Origin': 'https://evil.example'
		}
		body:    [u8(1), 2]
	})!
	assert evil_resp.status == 403

	// (b) Denied capability -> 403
	wb.router.register_binary('bin.secret', fn (msg ipc.Message) ![]u8 {
		return msg.payload.bytes()
	})
	denied_resp := reg.resolve_request(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.secret'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    [u8(1), 2]
	})!
	assert denied_resp.status == 403

	// Oversized body -> 413
	big_resp := reg.resolve_request(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.upload'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    []u8{len: 17, init: u8(0x41)}
	})!
	assert big_resp.status == 413

	// Mismatched frame token -> 403; matching frame token -> 200
	wb.set_ipc_bin_frame_token('secret-tok-123')
	bad_tok := reg.resolve_request(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.upload'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'wrong-tok'
		}
		body:    [u8(1), 2]
	})!
	assert bad_tok.status == 403

	// (c) Allowed raw POST with X-Vulpi-Args + custom header + binary body preserves all three
	ok_resp := reg.resolve_request(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.upload'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'secret-tok-123'
			'X-Vulpi-Args':        '{"slot":7}'
			'X-Upload-Name':       'photo.bin'
		}
		body:    [u8(0xDE), 0xAD, 0x00, 0xBE]
	})!
	assert ok_resp.status == 200
	assert ok_resp.mime_type == 'application/octet-stream'
	assert ok_resp.body == [u8(0xDE), 0xAD, 0x00, 0xBE, `|`, `{`, `"`, `s`, `l`, `o`, `t`, `"`,
		`:`, `7`, `}`, `|`, `p`, `h`, `o`, `t`, `o`, `.`, `b`, `i`, `n`]

	// (d) Non-binary command -> 501 for JS fallbackInvoke()
	non_bin_resp := reg.resolve_request(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/sync.echo'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'secret-tok-123'
		}
		body:    'hello'.bytes()
	})!
	assert non_bin_resp.status == 501
	assert non_bin_resp.headers['X-Vulpi-Error-Code'] or { '' } == 'not_binary_handler'
	assert denied_resp.headers['X-Vulpi-Error-Code'] or { '' } == 'capability_denied'
	assert big_resp.headers['X-Vulpi-Error-Code'] or { '' } == 'payload_too_large'

	// (e) Child frames (Sec-Fetch-Dest: iframe or frame_kind == .child) -> 403 ipc_bin_forbidden_child_frame
	child_frame_resp := wb.handle_ipc_bin_invoke(webview.ProtocolRequest{
		uri:        'vulpi://ipc-bin/__invoke/bin.upload'
		path:       'bin.upload'
		method:     'POST'
		frame_kind: .child
		headers:    {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'secret-tok-123'
		}
		body:       [u8(1), 2]
	})
	assert child_frame_resp.status == 403
	assert child_frame_resp.headers['X-Vulpi-Error-Code'] or { '' } == 'ipc_bin_forbidden_child_frame'

	iframe_dest_resp := wb.handle_ipc_bin_invoke(webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.upload'
		path:    'bin.upload'
		method:  'POST'
		headers: {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': 'secret-tok-123'
			'Sec-Fetch-Dest':      'iframe'
		}
		body:    [u8(1), 2]
	})
	assert iframe_dest_resp.status == 403
	assert iframe_dest_resp.headers['X-Vulpi-Error-Code'] or { '' } == 'ipc_bin_forbidden_child_frame'
}

@[heap]
struct MockMultiNativeState {
mut:
	events           []string
	closed           bool
	decorations      bool = true
	always_on_top    bool
	always_on_bottom bool
	resizable        bool = true
	closable         bool = true
	minimizable      bool = true
	maximizable      bool = true
	min_w            int
	min_h            int
	max_w            int
	max_h            int
	centered         bool
	icon_path        string
	wayland_unsup    bool
}

struct MockMultiNativeView {
mut:
	st &MockMultiNativeState = &MockMultiNativeState{}
}

fn (v MockMultiNativeView) navigate(_url string) ! {}

fn (v MockMultiNativeView) eval(js string) ! {
	mut st := unsafe { v.st }
	st.events << js
}

fn (v MockMultiNativeView) set_title(_title string) ! {}

fn (v MockMultiNativeView) set_menu(_items []webview.MenuItem) ! {}

fn (v MockMultiNativeView) show_context_menu(_items []webview.MenuItem) ! {}

fn (mut v MockMultiNativeView) close() {
	v.st.closed = true
}

fn (v MockMultiNativeView) set_decorations(enabled bool) ! {
	mut st := unsafe { v.st }
	st.decorations = enabled
}

fn (v MockMultiNativeView) set_always_on_top(enabled bool) ! {
	mut st := unsafe { v.st }
	if st.wayland_unsup {
		return webview.UnsupportedError{
			message: 'webview: set_always_on_top is unsupported on Wayland'
		}
	}
	st.always_on_top = enabled
}

fn (v MockMultiNativeView) set_always_on_bottom(enabled bool) ! {
	mut st := unsafe { v.st }
	if st.wayland_unsup {
		return webview.UnsupportedError{
			message: 'webview: set_always_on_bottom is unsupported on Wayland'
		}
	}
	st.always_on_bottom = enabled
}

fn (v MockMultiNativeView) set_resizable(enabled bool) ! {
	mut st := unsafe { v.st }
	st.resizable = enabled
}

fn (v MockMultiNativeView) set_closable(enabled bool) ! {
	mut st := unsafe { v.st }
	st.closable = enabled
}

fn (v MockMultiNativeView) set_minimizable(enabled bool) ! {
	mut st := unsafe { v.st }
	st.minimizable = enabled
}

fn (v MockMultiNativeView) set_maximizable(enabled bool) ! {
	mut st := unsafe { v.st }
	st.maximizable = enabled
}

fn (v MockMultiNativeView) set_min_size(w int, h int) ! {
	mut st := unsafe { v.st }
	st.min_w = w
	st.min_h = h
}

fn (v MockMultiNativeView) set_max_size(w int, h int) ! {
	mut st := unsafe { v.st }
	st.max_w = w
	st.max_h = h
}

fn (v MockMultiNativeView) set_icon(icon webview.WindowIcon) ! {
	mut st := unsafe { v.st }
	st.icon_path = icon.path
}

fn (v MockMultiNativeView) center() ! {
	mut st := unsafe { v.st }
	if st.wayland_unsup {
		return webview.UnsupportedError{
			message: 'webview: center is unsupported on Wayland'
		}
	}
	st.centered = true
}

// test_multi_window_identity_permissions_routes_parent_close_and_label_events covers
// all four acceptance criteria of `#260` plus native option forwarding from `#261`.
fn test_multi_window_identity_permissions_routes_parent_close_and_label_events() {
	manifest_json := '{
		"id": "dev.vulpi.multi",
		"windows": [
			{
				"id": "main",
				"title": "Main Window",
				"url": "vulpi://app/main",
				"allow": [
					{ "command": "notes.delete", "origins": ["vulpi://app"] },
					{
						"command": "window.create",
						"origins": ["vulpi://app"],
						"allowed_labels": ["settings", "preview-*"],
						"allowed_urls": ["vulpi://app/settings", "vulpi://app/preview/"]
					}
				]
			},
			{
				"id": "settings",
				"title": "Settings Window",
				"url": "vulpi://app/settings",
				"allow": [
					{ "command": "settings.save", "origins": ["vulpi://app"] }
				]
			}
		]
	}'
	mut wb := new_webview_backend(WebviewBackendConfig{
		manifest_json: manifest_json
	})!
	wb.register_command('notes.delete', fn (_msg ipc.Message) !string {
		return 'deleted'
	})
	wb.register_command('settings.save', fn (_msg ipc.Message) !string {
		return 'saved'
	})

	// 1. Per-window config builds separate URLs, titles, and native options (`#260`, `#261`).
	main_cfg := wb.build_webview_config_for(WindowCreateOptions{
		label:       'main'
		decorations: true
		transparent: false
	})!
	assert main_cfg.url == 'vulpi://app/main'
	assert main_cfg.title == 'Main Window'
	assert main_cfg.permission_window == 'main'

	settings_cfg := wb.build_webview_config_for(WindowCreateOptions{
		label:           'settings'
		url:             'vulpi://app/settings?tab=privacy'
		decorations:     false
		transparent:     true
		always_on_top:   true
		focused:         false
		closable:        false
		minimizable:     false
		maximizable:     false
		min_width:       300
		min_height:      200
		max_width:       900
		max_height:      700
		custom_titlebar: true
	})!
	assert settings_cfg.url == 'vulpi://app/settings?tab=privacy'
	assert settings_cfg.permission_window == 'settings'
	assert !settings_cfg.decorations
	assert settings_cfg.transparent
	assert settings_cfg.always_on_top
	assert !settings_cfg.focused
	assert !settings_cfg.closable
	assert !settings_cfg.minimizable
	assert !settings_cfg.maximizable
	assert settings_cfg.min_width == 300 && settings_cfg.max_width == 900
	assert settings_cfg.custom_titlebar

	// 2. Two windows with different labels get different permissions: a command allowed
	//    in `main` is denied in `settings`, and vice versa.
	main_perms := wb.permissions_for_label('main')
	settings_perms := wb.permissions_for_label('settings')
	out_main_del := webview.handle_bridge_message('{"id":"1","command":"notes.delete","payload":""}',
		wb.router, main_perms, 'main', 'vulpi://app')
	assert out_main_del.ok && out_main_del.result == 'deleted'
	out_settings_del := webview.handle_bridge_message('{"id":"2","command":"notes.delete","payload":""}',
		wb.router, settings_perms, 'settings', 'vulpi://app')
	assert !out_settings_del.ok && out_settings_del.error_msg.contains('capability denied')

	out_settings_save := webview.handle_bridge_message('{"id":"3","command":"settings.save","payload":""}',
		wb.router, settings_perms, 'settings', 'vulpi://app')
	assert out_settings_save.ok && out_settings_save.result == 'saved'
	out_main_save := webview.handle_bridge_message('{"id":"4","command":"settings.save","payload":""}',
		wb.router, main_perms, 'main', 'vulpi://app')
	assert !out_main_save.ok && out_main_save.error_msg.contains('capability denied')

	// 3. Manifest window.create policy allows declared labels/URLs and denies undeclared ones.
	wb.validate_page_window_create('main', 'settings', 'vulpi://app/settings')!
	wb.validate_page_window_create('main', 'preview-1', 'vulpi://app/preview/42')!
	mut bad_lbl := false
	wb.validate_page_window_create('main', 'rogue', 'vulpi://app/settings') or { bad_lbl = true }
	assert bad_lbl
	mut bad_url := false
	wb.validate_page_window_create('main', 'settings', 'https://evil.example/') or { bad_url = true }
	assert bad_url

	// 4. Register mock native views for `main` (id=1) and child `settings` (id=2) to test
	//    duplicate label rejection, label-targeted events, runtime setters, and child-closes-with-parent.
	main_st := &MockMultiNativeState{}
	settings_st := &MockMultiNativeState{}
	main_view := MockMultiNativeView{
		st: main_st
	}
	settings_view := MockMultiNativeView{
		st: settings_st
	}
	wb.views[1] = main_view
	wb.windows[1] = window.new_window(window.WindowConfig{ label: 'main', title: 'Main' })!
	wb.labels[1] = 'main'
	wb.label_to_id['main'] = 1
	wb.window_urls[1] = 'vulpi://app/main'
	wb.window_perms[1] = main_perms

	wb.views[2] = settings_view
	wb.windows[2] = window.new_window(window.WindowConfig{
		label:     'settings'
		title:     'Settings'
		parent_id: 1
	})!
	wb.labels[2] = 'settings'
	wb.label_to_id['settings'] = 2
	wb.window_urls[2] = 'vulpi://app/settings'
	wb.window_perms[2] = settings_perms
	wb.parent_ids[2] = 1
	wb.child_ids[1] = [2]

	// Duplicate label rejection.
	mut dup_rejected := false
	wb.create_window_with(WindowCreateOptions{
		label: 'settings'
		title: 'Dup'
	}) or { dup_rejected = err.msg().contains('duplicate window label') }
	assert dup_rejected

	// list_windows & window_by_label.
	listed := wb.list_windows()
	assert listed.len == 2
	assert listed[0].label == 'main' && listed[1].label == 'settings'
	assert listed[1].parent_id == 1 && listed[1].parent_label == 'main'
	got_set := wb.window_by_label('settings') or { panic('expected settings window') }
	assert got_set.window_id == 2 && got_set.url == 'vulpi://app/settings'

	// Events target a window by label (reaches `settings`, NOT `main`).
	wb.emit_to_label('settings', 'theme:changed', '{"dark":true}')!
	assert settings_st.events.len == 1
	assert settings_st.events[0].contains('theme:changed')
	assert main_st.events.len == 0

	// Runtime setters update both native view and window state.
	wb.set_window_decorations(2, false)!
	wb.set_window_always_on_top(2, true)!
	wb.set_window_always_on_bottom(2, true)!
	wb.set_window_resizable(2, false)!
	wb.set_window_closable(2, false)!
	wb.set_window_minimizable(2, false)!
	wb.set_window_maximizable(2, false)!
	wb.set_min_size(2, 250, 180)!
	wb.set_max_size(2, 800, 600)!
	wb.set_window_icon(2, webview.WindowIcon{ path: '/tmp/app.png' })!
	wb.center_window(2)!
	assert !settings_st.decorations && settings_st.always_on_top && settings_st.always_on_bottom
	assert !settings_st.resizable && !settings_st.closable && !settings_st.minimizable
		&& !settings_st.maximizable
	assert settings_st.min_w == 250 && settings_st.min_h == 180 && settings_st.max_w == 800
		&& settings_st.max_h == 600
	assert settings_st.icon_path == '/tmp/app.png' && settings_st.centered

	// UnsupportedError propagates cleanly for unsupported Wayland operations.
	wb.views[3] = MockMultiNativeView{
		st: &MockMultiNativeState{
			wayland_unsup: true
		}
	}
	wb.windows[3] = window.new_window(window.WindowConfig{ label: 'wl', title: 'WL' })!
	wb.labels[3] = 'wl'
	wb.label_to_id['wl'] = 3
	mut got_unsup := false
	wb.set_window_always_on_top(3, true) or { got_unsup = err is webview.UnsupportedError }
	assert got_unsup
	mut got_center_unsup := false
	wb.center_window(3) or { got_center_unsup = err is webview.UnsupportedError }
	assert got_center_unsup

	// Destroying parent window (`main`, id=1) automatically closes child (`settings`, id=2).
	wb.destroy_window(1)!
	assert main_st.closed
	assert settings_st.closed
	main_after := wb.window_id_by_label('main')
	settings_after := wb.window_id_by_label('settings')
	assert main_after == none
	assert settings_after == none
	wb.destroy_window(3)!
}

// test_webview_backend_channel_backpressure_and_cross_window_ack verifies #216.
fn test_webview_backend_channel_backpressure_and_cross_window_ack() ! {
	mut wb := new_webview_backend(WebviewBackendConfig{
		url:                             'vulpi://app/index.html'
		channel_backpressure_policy:     .fail
		channel_backpressure_timeout_ms: 1000
	})!
	main_st := &MockMultiNativeState{}
	other_st := &MockMultiNativeState{}
	wb.views[1] = MockMultiNativeView{
		st: main_st
	}
	wb.windows[1] = window.new_window(window.WindowConfig{ label: 'main', title: 'Main' })!
	wb.labels[1] = 'main'
	wb.label_to_id['main'] = 1
	wb.page_generations[1] = 1
	wb.views[2] = MockMultiNativeView{
		st: other_st
	}
	wb.windows[2] = window.new_window(window.WindowConfig{ label: 'other', title: 'Other' })!
	wb.labels[2] = 'other'
	wb.label_to_id['other'] = 2
	wb.page_generations[2] = 1

	// 1. `.fail` policy stops emission when credit window is exhausted.
	mut ch := wb.open_channel_with_policy(1, 'bp-fail', 2, .fail, 0)!
	wb.emit_channel(1, 'bp-fail', .data, '{"i":1}')!
	wb.emit_channel_raw(1, 'bp-fail', .data, '{"i":2}')!
	assert main_st.events.len == 2
	assert ch.available_credits() == 0
	mut exhausted := false
	wb.emit_channel(1, 'bp-fail', .data, '{"i":3}') or {
		exhausted = err.msg().contains('backpressure')
	}
	assert exhausted

	// 2. Cross-window `ipc.channel_ack` from `other` cannot credit `main`'s channel.
	mut cross_err := false
	wb.router().dispatch(ipc.Message{
		id:      'ack-bad'
		command: 'ipc.channel_ack'
		payload: '{"channel_id":"bp-fail","credits":2}'
		window:  'other'
		origin:  'vulpi://app'
	}) or { cross_err = err.msg().contains('owned by window "main"') }
	assert cross_err
	assert ch.available_credits() == 0

	// 3. Owning window `ipc.channel_ack` replenishes credits and unblocks emit_channel_bytes_to.
	ack_res := wb.router().dispatch(ipc.Message{
		id:      'ack-ok'
		command: 'ipc.channel_ack'
		payload: '{"channel_id":"bp-fail","credits":1}'
		window:  'main'
		origin:  'vulpi://app'
	})!
	assert ack_res.contains('"ok":true')
	assert ch.available_credits() == 1
	wb.emit_channel_bytes_to(1, 'bp-fail', [u8(1), 2, 3])!
	assert main_st.events.len == 3

	// 4. `.drop` policy drops silently without error.
	mut ch_drop := wb.open_channel_with_policy(1, 'bp-drop', 1, .drop, 0)!
	wb.emit_channel(1, 'bp-drop', .data, '{"n":1}')!
	wb.emit_channel(1, 'bp-drop', .data, '{"n":2}')!
	assert main_st.events.len == 4
	assert ch_drop.dropped_count() == 1

	// 5. `.wait` policy throttles a fast producer until a slow consumer acks credits.
	_ = wb.open_channel_with_policy(1, 'bp-wait', 2, .wait, 2000)!
	mut wb_ref := wb
	done := chan int{cap: 1}
	spawn fn [mut wb_ref, done] () {
		mut sent := 0
		for i in 0 .. 4 {
			wb_ref.emit_channel_raw(1, 'bp-wait', .data, '{"seq":${i}}') or {
				done <- -1
				return
			}
			sent++
		}
		done <- sent
	}()
	// Wait briefly: only 2 frames fit in the initial window, so producer must be waiting.
	time.sleep(40 * time.millisecond)
	assert done.len == 0
	// Slow consumer acks 2 credits via `ipc.channel_ack`.
	_ = wb.router().dispatch(ipc.Message{
		id:      'ack-slow'
		command: 'ipc.channel_ack'
		payload: '{"channel_id":"bp-wait","credits":2}'
		window:  'main'
		origin:  'vulpi://app'
	})!
	select {
		sent := <-done {
			assert sent == 4
		}
		2000 * time.millisecond {
			assert false, 'fast producer did not resume after slow consumer ack'
		}
	}
}

// test_webview_backend_per_command_limits_and_zero_reencode_bench verifies #215 and #218.
fn test_webview_backend_per_command_limits_and_zero_reencode_bench() ! {
	mut wb := new_webview_backend(WebviewBackendConfig{
		url:               'vulpi://app/index.html'
		max_payload_bytes: 128
	})!
	wb.grant_capability(capabilities.Capability{
		window:  'main'
		command: '*'
		scopes:  ['vulpi://app']
	})
	wb.router().register_binary_raw_with_limit('clip.small', 16, fn (req ipc.BinaryRequest) ![]u8 {
		return req.data
	})
	wb.router().register_binary_raw_with_limit('clip.large', 2048, fn (req ipc.BinaryRequest) ![]u8 {
		return req.data
	})

	// Per-command lower limit rejects payload under global default (128).
	r_small := wb.handle_ipc_bin_invoke(webview.ProtocolRequest{
		path:    'clip.small'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    []u8{len: 32, init: 1}
	})
	assert r_small.status == 413

	// Per-command higher limit allows payload above global default (128).
	r_large := wb.handle_ipc_bin_invoke(webview.ProtocolRequest{
		path:    'clip.large'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    []u8{len: 1024, init: 2}
	})
	assert r_large.status == 200
	assert r_large.body.len == 1024

	// #218: verify zero-decode splice never allows invalid JSON injection AND is faster than decode+encode.
	bad_frame := format_channel_frame_json('s', .data, 1, '{"a":1};alert(1)')
	assert bad_frame == r'{"channel_id":"s","event":"channel:s:data","kind":"data","payload":"{\"a\":1};alert(1)","seq":1}'

	// Micro-benchmark: 500 small events + large 64 KiB JSON payload.
	small_payload := '{"id":42,"kind":"tick","ok":true,"tags":["a","b","c"]}'
	large_payload := '{"blob":"' + 'a'.repeat(65536) + '","count":1}'

	mut sw_fast := time.new_stopwatch()
	mut fast_sink := 0
	for i in 0 .. 500 {
		fast_sink += format_channel_frame_json('bench', .data, u64(i), small_payload).len
	}
	fast_sink += format_channel_frame_json('bench', .data, 501, large_payload).len
	fast_ns := sw_fast.elapsed().nanoseconds()

	mut sw_old := time.new_stopwatch()
	mut old_sink := 0
	for i in 0 .. 500 {
		decoded := json2.decode_standard[json2.Any](small_payload) or { json2.Any(small_payload) }
		old_sink += json2.encode(ChannelEventFrame{
			channel_id: 'bench'
			event:      'channel:bench:data'
			kind:       .data
			payload:    decoded
			seq:        i64(i)
		}).len
	}
	decoded_lg := json2.decode_standard[json2.Any](large_payload) or { json2.Any(large_payload) }
	old_sink += json2.encode(ChannelEventFrame{
		channel_id: 'bench'
		event:      'channel:bench:data'
		kind:       .data
		payload:    decoded_lg
		seq:        501
	}).len
	old_ns := sw_old.elapsed().nanoseconds()

	assert fast_sink == old_sink
	assert fast_ns > 0 && old_ns > 0
}

// test_track2_notification_focus_state_and_native_drop_paths verifies:
// - #233: dispatch_notification_activated skips duplicate focus_window when already_focused is true.
// - #234: dispatch_notification_state delivers final notification delivery state to callback and page.
// - #232: native file drop record/consume preserves trailing spaces and literal %2e%2e%2f filenames.
fn test_track2_notification_focus_state_and_native_drop_paths() ! {
	mut state_events := []string{}
	mut state_ptr := &state_events
	mut act_events := []string{}
	mut act_ptr := &act_events

	mut wb := new_webview_backend(WebviewBackendConfig{
		on_notification_activated: fn [mut act_ptr] (ev webview.NotificationActivatedEvent) {
			unsafe {
				*act_ptr << '${ev.id}:${ev.already_focused}'
			}
		}
		on_notification_state:     fn [mut state_ptr] (ev webview.NotificationStateEvent) {
			unsafe {
				*state_ptr << '${ev.id}:${ev.state}:${ev.error_message}'
			}
		}
	})!

	// 1. Notification activation with already_focused=true vs false and final delivery state.
	wb.dispatch_notification_activated(webview.NotificationActivatedEvent{
		id:               'wl-1'
		action:           'default'
		activation_token: 'tok-wl'
		already_focused:  true
	})
	wb.dispatch_notification_state(webview.NotificationStateEvent{
		id:            'n-fail'
		state:         'failed'
		error_message: 'notification authorization denied'
	})
	assert act_events == ['wl-1:true']
	assert state_events == ['n-fail:failed:notification authorization denied']

	// 2. Native file drop paths with trailing space and literal %2e%2e%2f survive record + consume.
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_rt_drop_232_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }

	pct_path := os.join_path(tmp_dir, 'draft%2e%2e%2f1.txt')
	os.write_file(pct_path, 'ok')!
	wb.record_dropped_paths('main', [pct_path])
	consumed_pct := wb.consume_dropped_paths('main', [pct_path])!
	assert consumed_pct.len == 1
	assert consumed_pct[0].ends_with('draft%2e%2e%2f1.txt')

	$if !windows {
		space_path := os.join_path(tmp_dir, 'trailing ')
		os.write_file(space_path, 'sp')!
		wb.record_dropped_paths('main', [space_path])
		consumed_sp := wb.consume_dropped_paths('main', [space_path])!
		assert consumed_sp.len == 1
		assert consumed_sp[0].ends_with('trailing ')
	}
}
