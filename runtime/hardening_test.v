module runtime

import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.hosts
import vulpi.webview

struct RequiredMetrics {
	width  int @[required]
	height int @[required]
}

// test_call_on_main_thread_supports_required_fields verifies #247.
fn test_call_on_main_thread_supports_required_fields() ! {
	webview.reset_dispatcher()
	defer { webview.reset_dispatcher() }
	webview.record_main_thread(true)

	// Direct main-thread call with @[required] fields.
	direct := call_on_main_thread[RequiredMetrics](fn () !RequiredMetrics {
		return RequiredMetrics{
			width:  640
			height: 480
		}
	})!
	assert direct.width == 640 && direct.height == 480

	// Worker-thread success path.
	res_ch := chan RequiredMetrics{cap: 1}
	err_ch := chan string{cap: 1}
	t1 := spawn fn [res_ch, err_ch] () {
		got := call_on_main_thread[RequiredMetrics](fn () !RequiredMetrics {
			return RequiredMetrics{
				width:  1280
				height: 720
			}
		}) or {
			err_ch <- err.msg()
			return
		}
		res_ch <- got
	}()
	timer := time.new_stopwatch()
	for res_ch.len == 0 && err_ch.len == 0 && timer.elapsed() < 2 * time.second {
		webview.flush_pending_dispatches()
		time.sleep(time.millisecond)
	}
	t1.wait()
	assert err_ch.len == 0
	assert res_ch.len == 1
	got := <-res_ch
	assert got.width == 1280 && got.height == 720

	// Worker-thread error propagation path (no zero-value RequiredMetrics constructed).
	err_ch2 := chan string{cap: 1}
	t2 := spawn fn [err_ch2] () {
		_ := call_on_main_thread[RequiredMetrics](fn () !RequiredMetrics {
			return error('boom required')
		}) or {
			err_ch2 <- err.msg()
			return
		}
		err_ch2 <- ''
	}()
	timer2 := time.new_stopwatch()
	for err_ch2.len == 0 && timer2.elapsed() < 2 * time.second {
		webview.flush_pending_dispatches()
		time.sleep(time.millisecond)
	}
	t2.wait()
	got_err := <-err_ch2
	assert got_err == 'boom required'
}

@[heap]
struct RecordingEvalState {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	scripts []string
}

struct RecordingEvalView {
	state &RecordingEvalState = &RecordingEvalState{}
}

fn (v RecordingEvalView) navigate(_url string) ! {}

fn (v RecordingEvalView) eval(js string) ! {
	if js.contains('"fail-me"') {
		return error('simulated eval failure')
	}
	mut st := unsafe { v.state }
	st.mu.lock()
	st.scripts << js
	st.mu.unlock()
}

fn (v RecordingEvalView) set_title(_title string) ! {}

fn (v RecordingEvalView) run() ! {}

fn (mut v RecordingEvalView) close() {}

fn (v RecordingEvalView) set_menu(_items []webview.MenuItem) ! {}

fn (v RecordingEvalView) show_context_menu(_items []webview.MenuItem) ! {}

// test_worker_emit_event_order_error_observability_and_no_retention verifies #208.
fn test_worker_emit_event_order_error_observability_and_no_retention() ! {
	webview.reset_dispatcher()
	defer { webview.reset_dispatcher() }
	webview.record_main_thread(true)

	mut wb := new_webview_backend(WebviewBackendConfig{})!
	rec_state := &RecordingEvalState{}
	rec := RecordingEvalView{
		state: rec_state
	}
	wb.mu.lock()
	wb.views[1] = webview.WebView(rec)
	wb.mu.unlock()

	mut err_mu := sync.new_mutex()
	mut err_events := []string{}
	err_mu_ptr := err_mu
	err_events_ptr := &err_events
	wb.set_on_emit_error(fn [err_mu_ptr, err_events_ptr] (_wid int, ev string, msg string) {
		mut m := unsafe { err_mu_ptr }
		m.lock()
		unsafe {
			(*err_events_ptr) << '${ev}:${msg}'
		}
		m.unlock()
	})

	// Emit 100 ordered events + 1 failing async event + 1 failing sync event from a worker thread.
	sync_err_ch := chan string{cap: 1}
	worker_done := chan bool{cap: 1}
	t := spawn fn [mut wb, sync_err_ch, worker_done] () {
		for i in 0 .. 100 {
			wb.emit_event(1, 'tick', '{"i":${i}}') or {}
		}
		wb.emit_event(1, 'fail-me', '{"bad":true}') or {}
		wb.emit_event_sync(1, 'fail-me', '{"sync":true}') or { sync_err_ch <- err.msg() }
		worker_done <- true
	}()

	timer := time.new_stopwatch()
	for worker_done.len == 0 && timer.elapsed() < 3 * time.second {
		webview.flush_pending_dispatches()
		time.sleep(time.millisecond)
	}
	t.wait()
	webview.flush_pending_dispatches()

	assert webview.pending_dispatch_count() == 0
	rec_state.mu.lock()
	scripts := rec_state.scripts.clone()
	rec_state.mu.unlock()
	assert scripts.len == 100
	for i in 0 .. 100 {
		assert scripts[i].contains('"i":${i}'), 'expected ordered event ${i}, got ${scripts[i]}'
	}
	assert sync_err_ch.len == 1
	sync_err := <-sync_err_ch
	assert sync_err.contains('simulated eval failure')
	err_mu.lock()
	assert err_events.len == 1
	assert err_events[0].contains('fail-me:simulated eval failure')
	err_mu.unlock()
}

@[heap]
struct CountingBindingsState {
mut:
	closes int
}

struct CountingBindings {
	state &CountingBindingsState = &CountingBindingsState{}
}

fn (c CountingBindings) set_app_id(_id string) {}

fn (c CountingBindings) set_window_host(_h hosts.WindowHost) {}

fn (c CountingBindings) set_desktop_host(_h hosts.DesktopHost) {}

fn (c CountingBindings) set_asset_host(_h hosts.AssetHost) {}

fn (c CountingBindings) set_mobile_host(_h hosts.MobileHost) {}

fn (c CountingBindings) set_binary_store(mut _s ipc.BinaryStore) {}

fn (c CountingBindings) set_grants(mut _g capabilities.GrantRegistry) {}

fn (c CountingBindings) set_channel_emitter(_cb hosts.ChannelEmitFn) {}

fn (c CountingBindings) close_resources() {
	mut st := unsafe { c.state }
	st.closes++
}

fn (c CountingBindings) register_with_specs(mut _r ipc.Router) ! {}

// test_cleanup_hooks_and_adapters_run_once verifies #231 idempotent cleanup.
fn test_cleanup_hooks_and_adapters_run_once() ! {
	mut wb := new_webview_backend(WebviewBackendConfig{})!
	assert wb.darwin_terminate_hook_registered

	b_state := &CountingBindingsState{}
	bindings := CountingBindings{
		state: b_state
	}
	wb.mu.lock()
	wb.bound_adapters << hosts.Bindings(bindings)
	wb.mu.unlock()

	mut hook_runs := 0
	hook_runs_ptr := &hook_runs
	wb.on_cleanup(fn [hook_runs_ptr] () {
		unsafe {
			*hook_runs_ptr = *hook_runs_ptr + 1
		}
	})

	wb.run_cleanup_hooks()
	wb.run_cleanup_hooks()
	assert hook_runs == 1
	assert b_state.closes == 1
}

// test_router_respects_backend_max_payload_bytes verifies #211 config propagation.
fn test_router_respects_backend_max_payload_bytes() ! {
	mut wb := new_webview_backend(WebviewBackendConfig{
		max_payload_bytes: 256
	})!
	assert wb.router.max_payload_bytes() == 256
	mut called := 0
	called_ptr := &called
	wb.router.register_binary_raw('save', fn [called_ptr] (req ipc.BinaryRequest) ![]u8 {
		unsafe {
			*called_ptr = *called_ptr + 1
		}
		return req.data
	})
	// Oversized envelope (>256 bytes) must fail and never reach handler.
	big := ipc.encode_binary_request(ipc.BinaryRequest{
		id:        'r1'
		mime_type: 'application/octet-stream'
		data:      []u8{len: 512, init: u8(7)}
	})!
	mut rejected := false
	_ := wb.router.dispatch(ipc.new_message('r1', 'save', big)) or {
		rejected = true
		''
	}
	assert rejected
	assert called == 0
}
