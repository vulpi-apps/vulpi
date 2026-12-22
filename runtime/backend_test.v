module runtime

import os
import sync
import time
import vulpi.ipc
import vulpi.plugins.adapters
import vulpi.plugins.hosts
import vulpi.webview
import vulpi.window

@[heap]
struct MockRuntimeViewState {
mut:
	events           []string
	minimized        bool   = true
	backend_name     string = 'x11'
	inner_w          int    = 800
	inner_h          int    = 600
	outer_w          int    = 816
	outer_h          int    = 639
	menu_updates     map[string]string
	guard            webview.GuardStatus
	last_eval_script string
}

struct MockRuntimeWebView {
mut:
	state &MockRuntimeViewState
}

fn (v MockRuntimeWebView) navigate(_url string) ! {}

fn (v MockRuntimeWebView) eval(js string) ! {
	mut st := v.state
	st.last_eval_script = js
	st.events << 'eval:' + js
}

fn (v MockRuntimeWebView) set_title(_title string) ! {}

fn (v MockRuntimeWebView) show() ! {}

fn (v MockRuntimeWebView) hide() ! {}

fn (v MockRuntimeWebView) focus() ! {
	mut st := v.state
	st.events << 'focus'
}

fn (v MockRuntimeWebView) is_focused() !bool {
	return true
}

fn (v MockRuntimeWebView) set_size(_w int, _h int, _logical bool) ! {}

fn (v MockRuntimeWebView) set_position(_x int, _y int, _logical bool) ! {}

fn (v MockRuntimeWebView) maximize() ! {}

fn (v MockRuntimeWebView) unmaximize() ! {}

fn (v MockRuntimeWebView) minimize() ! {
	mut st := v.state
	st.minimized = true
}

fn (v MockRuntimeWebView) unminimize() ! {
	mut st := v.state
	st.minimized = false
	st.events << 'unminimize'
}

fn (v MockRuntimeWebView) is_maximized() !bool {
	return false
}

fn (v MockRuntimeWebView) is_minimized() !bool {
	return v.state.minimized
}

fn (v MockRuntimeWebView) is_fullscreen() !bool {
	return false
}

fn (v MockRuntimeWebView) set_fullscreen(_enabled bool) ! {}

fn (v MockRuntimeWebView) inner_size() !webview.WindowSize {
	return webview.WindowSize{
		width:  v.state.inner_w
		height: v.state.inner_h
	}
}

fn (v MockRuntimeWebView) outer_size() !webview.WindowSize {
	return webview.WindowSize{
		width:  v.state.outer_w
		height: v.state.outer_h
	}
}

fn (v MockRuntimeWebView) outer_position() !webview.WindowPosition {
	return webview.WindowPosition{}
}

fn (v MockRuntimeWebView) scale_factor() !f64 {
	return 1.0
}

fn (v MockRuntimeWebView) set_menu(_items []webview.MenuItem) ! {}

fn (v MockRuntimeWebView) show_context_menu(_items []webview.MenuItem) ! {}

fn (v MockRuntimeWebView) set_accelerators(updates map[string]string) ! {
	mut st := v.state
	st.menu_updates = updates.clone()
	st.events << 'set_accelerators'
}

fn (v MockRuntimeWebView) gdk_backend() string {
	return v.state.backend_name
}

fn (v MockRuntimeWebView) guard_status() webview.GuardStatus {
	return v.state.guard
}

fn attach_mock_window(mut b WebviewBackend, mut st MockRuntimeViewState) !int {
	mut win := window.new_window(window.WindowConfig{
		title:  'Mock'
		width:  800
		height: 600
	})!
	id := 1
	b.mu.lock()
	b.views[id] = MockRuntimeWebView{
		state: st
	}
	b.windows[id] = win
	b.page_generations[id] = 1
	b.min_widths[id] = b.cfg.min_width
	b.min_heights[id] = b.cfg.min_height
	b.mu.unlock()
	return id
}

fn reset_protocol_registry_defaults_for_backend_test() {
	mut reg := webview.default_protocol_registry()
	reg.set_require_ipc_bin_origin(false)
	reg.set_ipc_bin_allowed_origins([]string{})
	reg.set_dev_origins([]string{})
	reg.set_cors_origin('')
	reg.set_ipc_bin_frame_token('')
}

@[heap]
struct BackendCallbackTracker {
mut:
	worker_tid u64
	order      []string
	closed_id  string
	ran        bool
}

fn test_ipc_bin_invoke_async_queue_offloads_off_caller_thread() {
	defer {
		reset_protocol_registry_defaults_for_backend_test()
	}
	mut b := new_webview_backend(WebviewBackendConfig{
		url:           'vulpi://app/'
		async_workers: 2
		manifest_json: '{"id":"com.example.async","allow":[{"window":"main","command":"bin.worker","origins":["vulpi://app"]}]}'
	})!
	caller_tid := sync.thread_id()
	mut tracker := &BackendCallbackTracker{}
	b.router.register_binary('bin.worker', fn [mut tracker] (msg ipc.Message) ![]u8 {
		tracker.worker_tid = sync.thread_id()
		return ('ok:' + msg.payload).bytes()
	})

	req := webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.worker'
		path:    'bin.worker'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    [u8(10), 20, 30]
	}

	// Verify SchemeResponder async completion runs on queue worker thread without blocking caller.
	done_ch := chan webview.ProtocolResponse{cap: 1}
	mut responder := webview.new_scheme_responder(fn [done_ch] (resp webview.ProtocolResponse) {
		done_ch <- resp
	}, fn [done_ch] (reason string) {
		done_ch <- webview.ProtocolResponse{
			status: 500
			body:   reason.bytes()
		}
	})
	b.dispatch_ipc_bin_async(req, mut responder)
	async_resp := <-done_ch
	assert async_resp.status == 200
	assert tracker.worker_tid != 0
	assert tracker.worker_tid != caller_tid

	// ProtocolRegistry.resolve_request_async delegates directly to registered IpcBinInvokeAsyncHandler on queue worker thread.
	tracker.worker_tid = 0
	mut reg := webview.default_protocol_registry()
	done_ch2 := chan webview.ProtocolResponse{cap: 1}
	mut responder2 := webview.new_scheme_responder(fn [done_ch2] (resp webview.ProtocolResponse) {
		done_ch2 <- resp
	}, fn [done_ch2] (reason string) {
		done_ch2 <- webview.ProtocolResponse{
			status: 500
			body:   reason.bytes()
		}
	})
	reg_req := webview.ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/bin.worker'
		method:  'POST'
		headers: {
			'Origin': 'vulpi://app'
		}
		body:    [u8(10), 20, 30]
	}
	reg.resolve_request_async(reg_req, mut responder2)
	async_resp2 := <-done_ch2
	assert async_resp2.status == 200
	assert tracker.worker_tid != 0
	assert tracker.worker_tid != caller_tid

	// Child frames are denied with ipc_bin_forbidden_child_frame even on async path.
	done_ch3 := chan webview.ProtocolResponse{cap: 1}
	mut responder3 := webview.new_scheme_responder(fn [done_ch3] (resp webview.ProtocolResponse) {
		done_ch3 <- resp
	}, fn [done_ch3] (reason string) {
		done_ch3 <- webview.ProtocolResponse{
			status: 500
			body:   reason.bytes()
		}
	})
	b.dispatch_ipc_bin_async(webview.ProtocolRequest{
		...req
		frame_kind: .child
	}, mut responder3)
	child_resp := <-done_ch3
	assert child_resp.status == 403
	assert child_resp.headers['X-Vulpi-Error-Code'] or { '' } == 'ipc_bin_forbidden_child_frame'

	// Per-view bridge frame_token enforcement must remain active when async_workers > 0
	// and b.ipc_bin_frame_token == '' (must not overwrite attach_bridge's handler).
	assert b.ipc_bin_frame_token == ''
	per_view_id := u64(9001)
	per_view_tok := 'view-frame-tok-123'
	reg.register_webview_ipc_bin_invoke_async_handler(per_view_id, fn [mut b, per_view_tok] (r webview.ProtocolRequest, mut responder webview.SchemeResponder) {
		mut resp_ptr := unsafe { &responder }
		if r.header('X-Vulpi-Frame-Token') != per_view_tok {
			resp_ptr.reply(webview.ProtocolResponse{
				status:    403
				reason:    'Forbidden'
				mime_type: 'text/plain; charset=utf-8'
				body:      'webview: missing or invalid frame token for ipc-bin invoke'.bytes()
				headers:   {
					'X-Vulpi-Error-Code': 'capability_denied'
				}
			})
			return
		}
		mut clean_hdrs := r.headers.clone()
		clean_hdrs.delete('X-Vulpi-Frame-Token')
		b.dispatch_ipc_bin_async(webview.ProtocolRequest{
			...r
			headers: clean_hdrs
		}, mut resp_ptr)
	})
	defer {
		reg.register_webview_ipc_bin_invoke_async_handler(per_view_id, unsafe { nil })
	}
	done_ch4 := chan webview.ProtocolResponse{cap: 1}
	mut responder4 := webview.new_scheme_responder(fn [done_ch4] (resp webview.ProtocolResponse) {
		done_ch4 <- resp
	}, fn [done_ch4] (reason string) {
		done_ch4 <- webview.ProtocolResponse{
			status: 500
			body:   reason.bytes()
		}
	})
	reg.resolve_request_async(webview.ProtocolRequest{
		uri:        'vulpi://ipc-bin/__invoke/bin.worker'
		webview_id: per_view_id
		method:     'POST'
		headers:    {
			'Origin':              'vulpi://app'
			'X-Vulpi-Frame-Token': per_view_tok
		}
		body:       [u8(10), 20, 30]
	}, mut responder4)
	per_view_resp := <-done_ch4
	assert per_view_resp.status == 200

	// When a display is present, verify real create_window keeps attach_bridge's frame_token handler.
	if os.getenv('DISPLAY') != '' || os.getenv('WAYLAND_DISPLAY') != '' {
		if real_wid := b.create_window('Async Frame Token Test', 320, 240) {
			defer {
				b.destroy_window(real_wid) or {}
			}
			b.mu.lock()
			native_id := b.view_ids[real_wid] or { u64(0) }
			b.mu.unlock()
			if native_id != 0 {
				done_ch5 := chan webview.ProtocolResponse{cap: 1}
				mut responder5 := webview.new_scheme_responder(fn [done_ch5] (resp webview.ProtocolResponse) {
					done_ch5 <- resp
				}, fn [done_ch5] (reason string) {
					done_ch5 <- webview.ProtocolResponse{
						status: 500
						body:   reason.bytes()
					}
				})
				reg.resolve_request_async(webview.ProtocolRequest{
					uri:        'vulpi://ipc-bin/__invoke/bin.worker'
					webview_id: native_id
					method:     'POST'
					headers:    {
						'Origin': 'vulpi://app'
					}
					body:       [u8(1), 2]
				}, mut responder5)
				missing_tok_resp := <-done_ch5
				// attach_bridge enforces ctx.frame_token (403 on missing token), whereas
				// b.dispatch_ipc_bin_async with empty b.ipc_bin_frame_token would have returned 200.
				assert missing_tok_resp.status == 403
			}
		}
	}
}

fn test_channel_run_token_single_terminal_and_cancel_and_ipc_bin_purge() {
	defer {
		reset_protocol_registry_defaults_for_backend_test()
	}
	mut st := &MockRuntimeViewState{}
	mut b := new_webview_backend(WebviewBackendConfig{
		url:            'vulpi://app/'
		ipc_bin_ttl_ms: 20
	})!
	wid := attach_mock_window(mut b, mut st)!

	// IPC-8: active stream cancel returns true and emits exactly one terminal frame.
	tok := b.begin_channel_run(wid, 'stream-1')!
	b.emit_channel_run_data(wid, 'stream-1', tok, '{"chunk":1}')!
	first_cancel := b.router.cancel('stream-1')
	assert first_cancel == true
	dup_cancel := b.router.cancel('stream-1')
	assert dup_cancel == false
	if _ := b.emit_channel_run_end(wid, 'stream-1', tok, '{}') {
		assert false, 'emit_channel_run_end must fail after cancel already emitted terminal frame'
	}

	// Second run: explicit end claims single terminal frame; duplicate end or error fails.
	tok2 := b.begin_channel_run(wid, 'stream-2')!
	b.emit_channel_run_end(wid, 'stream-2', tok2, '{"done":true}')!
	if _ := b.emit_channel_run_end(wid, 'stream-2', tok2, '{}') {
		assert false, 'duplicate terminal end must fail'
	}
	if _ := b.emit_channel_run_error(wid, 'stream-2', tok2, '{"err":"late"}') {
		assert false, 'terminal error after end must fail'
	}

	// IPC-9 + SEC-9: empty payload id gets CSPRNG hex, tagged with generation, purged on committed.
	uri := b.put_binary_for_window(wid, ipc.BinaryPayload{
		mime_type: 'application/octet-stream'
		data:      [u8(1), 2, 3]
	}, false)!
	bin_id := uri.all_after('vulpi://ipc-bin/')
	assert bin_id.len == 32
	b.handle_page_load_event(wid, webview.PageLoadEvent{
		url:   'vulpi://app/next'
		phase: .committed
	}, none)
	if _ := b.binary_store.get_or_consume(bin_id) {
		assert false, 'previous-generation binary entry must be purged on navigation'
	}

	// TTL expiry purge on .started phase.
	exp_uri := b.put_binary_for_window(wid, ipc.BinaryPayload{
		mime_type: 'application/octet-stream'
		data:      [u8(4), 5]
	}, false)!
	exp_id := exp_uri.all_after('vulpi://ipc-bin/')
	time.sleep(30 * time.millisecond)
	b.handle_page_load_event(wid, webview.PageLoadEvent{
		url:   'vulpi://app/third'
		phase: .started
	}, none)
	if _ := b.binary_store.get_or_consume(exp_id) {
		assert false, 'expired binary entry must be purged on .started navigation'
	}
}

fn test_desk_methods_web4_ipc12_and_notification_focus_order() {
	defer {
		reset_protocol_registry_defaults_for_backend_test()
	}
	mut tracker := &BackendCallbackTracker{}
	mut st := &MockRuntimeViewState{
		guard: webview.GuardStatus{
			disable_webrtc_active:     true
			disable_preconnect_active: true
			content_rules_active:      false
		}
	}
	mut b := new_webview_backend(WebviewBackendConfig{
		url:                       'vulpi://app/'
		min_width:                 320
		min_height:                240
		on_notification_activated: fn [mut st, mut tracker] (ev webview.NotificationActivatedEvent) {
			tracker.order << 'callback:${ev.id}:events=${st.events.len}'
		}
		on_notification_closed:    fn [mut tracker] (ev webview.NotificationClosedEvent) {
			tracker.closed_id = ev.id
		}
	})!
	wid := attach_mock_window(mut b, mut st)!

	// DESK-7: exported main-thread helpers work on main thread.
	val := call_on_main_thread[int](fn () !int {
		return 42
	})!
	assert val == 42
	run_on_main_thread(fn [mut tracker] () ! {
		tracker.ran = true
	})!
	assert tracker.ran

	// DESK-6: unminimize_window calls view.unminimize() and restores state.
	assert st.minimized == true
	b.unminimize_window(wid)!
	assert st.minimized == false

	// DESK-10: min_size, set_min_size, outer_size_with_status.
	mw, mh := b.min_size()!
	assert mw == 320 && mh == 240
	b.set_min_size(wid, 400, 300)!
	min_sz := b.window_min_size(wid)!
	assert min_sz.width == 400 && min_sz.height == 300
	x11_outer := b.outer_size_with_status(wid)!
	assert x11_outer.frame_known == true
	st.backend_name = 'wayland'
	st.outer_w = 800
	st.outer_h = 600
	wl_outer := b.outer_size_with_status(wid)!
	assert wl_outer.frame_known == false

	// DESK-11: batch accelerator updates forward to native view host.
	b.set_menu_accelerators(wid, {
		'save': 'Ctrl+S'
		'quit': 'Ctrl+Q'
	})!
	assert st.menu_updates['save'] == 'Ctrl+S'
	assert st.menu_updates['quit'] == 'Ctrl+Q'

	// WEB-4: guard_status returns view GuardStatus.
	gs := b.guard_status(wid)!
	assert gs.disable_webrtc_active == true
	assert gs.disable_preconnect_active == true

	// DESK-2: focus runs BEFORE notification activation callback; closed event forwards.
	st.events.clear()
	b.dispatch_notification_activated(webview.NotificationActivatedEvent{
		id: 'notif-7'
	})
	assert st.events.len >= 1
	assert st.events[0] == 'focus'
	assert tracker.order.len == 1
	assert tracker.order[0].starts_with('callback:notif-7:')
	b.dispatch_notification_closed(webview.NotificationClosedEvent{
		id: 'notif-7'
	})
	assert tracker.closed_id == 'notif-7'

	// IPC-12: register_adapters_only with missing fs_root/store/logger registers only requested window commands.
	mut ads := adapters.new_adapters_with_options(adapters.AdaptersOptions{
		only: [adapters.command_window_min_size, adapters.command_window_unminimize]
	})
	b.register_adapters_only(ads, [adapters.command_window_min_size,
		adapters.command_window_unminimize])!
	assert b.router.has_handler(adapters.command_window_min_size)
	assert b.router.has_handler(adapters.command_window_unminimize)
	assert !b.router.has_handler('fs.read')

	// DESK-12: desktop_menu_items_to_webview forwards icon_png and emit_event_only.
	wv_items := desktop_menu_items_to_webview([
		hosts.DesktopMenuItem{
			kind:          'action'
			id:            'about'
			role:          'about'
			about_options: hosts.DesktopAboutOptions{
				app_name: 'Demo'
				icon_png: [u8(0x89), `P`, `N`, `G`]
			}
		},
		hosts.DesktopMenuItem{
			kind:            'action'
			id:              'undo'
			role:            'undo'
			emit_event_only: true
		},
	])!
	assert wv_items.len == 2
	if ao := wv_items[0].about_options {
		assert ao.icon_png == [u8(0x89), `P`, `N`, `G`]
	} else {
		assert false, 'missing converted about_options'
	}
	assert wv_items[1].emit_event_only == true
}
