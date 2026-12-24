// Main-thread dispatch queue, thread-affinity assertions, and async
// `eval_result` callback registry for vulpi.webview.
module webview

import json2
import sync
import vulpi.platform

// DispatchFn is a zero-argument callback executed on the GUI main thread.
pub type DispatchFn = fn ()

// DispatchDataFn is a non-capturing callback executed on the GUI main thread
// with an explicit opaque `data` pointer (avoiding V capturing-closure retention).
pub type DispatchDataFn = fn (data voidptr)

// EvalCallback receives the result (or error message) of `eval_result`.
pub type EvalCallback = fn (result string, err_msg string)

// DispatchTask wraps a queued main-thread callback pinned until it runs.
@[heap]
struct DispatchTask {
mut:
	cb      DispatchFn     = unsafe { nil }
	data_cb DispatchDataFn = unsafe { nil }
	data    voidptr        = unsafe { nil }
}

// EvalTask wraps a queued `EvalCallback` pinned in the registry until it completes.
@[heap]
struct EvalTask {
	cb EvalCallback = unsafe { nil }
}

// DispatcherState tracks the main thread ID and pins pending tasks across FFI.
@[heap]
struct DispatcherState {
mut:
	mu           &sync.Mutex = sync.new_mutex()
	main_tid_set bool
	main_tid     u64
	next_task_id u64 = 1
	tasks        map[u64]&DispatchTask
	next_eval_id u64 = 1
	evals        map[u64]&EvalTask
}

// g_dispatcher is the singleton dispatcher state.
const g_dispatcher = &DispatcherState{
	mu: sync.new_mutex()
}

// current_thread_id returns an opaque numeric identifier for the calling OS thread.
fn current_thread_id() u64 {
	return sync.thread_id()
}

// record_main_thread records the calling thread as the GUI main thread if
// not already recorded (or updates it when `force` is true).
pub fn record_main_thread(force bool) {
	mut st := unsafe { g_dispatcher }
	tid := current_thread_id()
	st.mu.lock()
	defer { st.mu.unlock() }
	if !st.main_tid_set || force {
		st.main_tid = tid
		st.main_tid_set = true
	}
}

// is_main_thread reports whether the calling thread matches the recorded
// main thread (returns true before `record_main_thread` has been called).
pub fn is_main_thread() bool {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	set := st.main_tid_set
	expected := st.main_tid
	st.mu.unlock()
	if !set {
		return true
	}
	return current_thread_id() == expected
}

// assert_main_thread returns an error if called from a background worker thread
// after the GUI main thread has been established.
pub fn assert_main_thread() ! {
	if !is_main_thread() {
		return BackendError{
			message: 'webview: native UI call must run on the main thread'
		}
	}
}

// enqueue_dispatch_task pins `cb` and returns its task ID.
fn enqueue_dispatch_task(cb DispatchFn) u64 {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	defer { st.mu.unlock() }
	id := st.next_task_id
	st.next_task_id++
	st.tasks[id] = &DispatchTask{
		cb: cb
	}
	return id
}

// enqueue_dispatch_data_task pins `(cb, data)` and returns its task ID.
fn enqueue_dispatch_data_task(cb DispatchDataFn, data voidptr) u64 {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	defer { st.mu.unlock() }
	id := st.next_task_id
	st.next_task_id++
	st.tasks[id] = &DispatchTask{
		data_cb: cb
		data:    data
	}
	return id
}

// run_dispatched_task pops and invokes the queued task for `task_id`.
fn run_dispatched_task(task_id u64) {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	mut task := st.tasks[task_id] or {
		st.mu.unlock()
		return
	}
	st.tasks.delete(task_id)
	st.mu.unlock()
	data_cb := task.data_cb
	data := task.data
	cb := task.cb
	task.cb = unsafe { nil }
	task.data_cb = unsafe { nil }
	task.data = unsafe { nil }
	if data_cb != unsafe { nil } {
		data_cb(data)
		return
	}
	if cb != unsafe { nil } {
		cb()
	}
}

// enqueue_eval_task pins `cb` and returns its eval correlation ID.
fn enqueue_eval_task(cb EvalCallback) u64 {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	defer { st.mu.unlock() }
	id := st.next_eval_id
	st.next_eval_id++
	st.evals[id] = &EvalTask{
		cb: cb
	}
	return id
}

// complete_eval_task pops and invokes the `EvalCallback` for `eval_id`.
fn complete_eval_task(eval_id u64, result string, err_msg string) {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	task := st.evals[eval_id] or {
		st.mu.unlock()
		return
	}
	st.evals.delete(eval_id)
	st.mu.unlock()
	if task.cb != unsafe { nil } {
		task.cb(result, err_msg)
	}
}

// pending_dispatch_count returns the number of queued main-thread dispatch tasks.
pub fn pending_dispatch_count() int {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.tasks.len
}

// flush_pending_dispatches executes queued `dispatch_main` tasks on the UI
// main thread and returns the number of executed tasks (primarily for tests).
pub fn flush_pending_dispatches() int {
	if !is_main_thread() {
		return 0
	}
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	mut ids := st.tasks.keys()
	st.mu.unlock()
	ids.sort()
	mut ran := 0
	for id in ids {
		run_dispatched_task(id)
		ran++
	}
	return ran
}

fn schedule_dispatched_task(task_id u64) {
	$if linux {
		unsafe {
			C.g_idle_add(voidptr(on_linux_idle_dispatch), voidptr(task_id))
		}
		return
	} $else $if darwin {
		unsafe {
			C.vulpi_darwin_dispatch_main(voidptr(on_darwin_main_dispatch),
				voidptr(task_id))
		}
		return
	} $else $if windows {
		unsafe {
			C.vulpi_wv2_dispatch_main(voidptr(on_windows_main_dispatch),
				voidptr(task_id))
		}
		return
	} $else $if android {
		unsafe {
			C.vulpi_android_dispatch_main(voidptr(on_android_main_dispatch),
				voidptr(task_id))
		}
		return
	} $else $if ios {
		unsafe {
			C.vulpi_ios_dispatch_main(voidptr(on_ios_main_dispatch),
				voidptr(task_id))
		}
		return
	} $else {
		run_dispatched_task(task_id)
	}
}

// dispatch_main schedules `cb` to run asynchronously on the GUI main thread
// (`g_idle_add` on Linux, `dispatch_async_f(dispatch_get_main_queue())` on
// Darwin, `PostMessageW` on Windows). Returns `InvalidConfigError` if `cb` is nil.
pub fn dispatch_main(cb DispatchFn) ! {
	if cb == unsafe { nil } {
		return InvalidConfigError{
			message: 'webview: dispatch_main requires a non-nil callback'
		}
	}
	task_id := enqueue_dispatch_task(cb)
	schedule_dispatched_task(task_id)
}

// dispatch_main_with_data schedules non-capturing `cb(data)` to run
// asynchronously on the GUI main thread without allocating a capturing closure.
// Returns `InvalidConfigError` if `cb` is nil.
pub fn dispatch_main_with_data(cb DispatchDataFn, data voidptr) ! {
	if cb == unsafe { nil } {
		return InvalidConfigError{
			message: 'webview: dispatch_main_with_data requires a non-nil callback'
		}
	}
	task_id := enqueue_dispatch_data_task(cb, data)
	schedule_dispatched_task(task_id)
}

// reset_dispatcher clears recorded main thread and queued tasks (tests only).
pub fn reset_dispatcher() {
	mut st := unsafe { g_dispatcher }
	st.mu.lock()
	defer { st.mu.unlock() }
	st.main_tid_set = false
	st.main_tid = 0
	st.tasks.clear()
	st.evals.clear()
	st.next_task_id = 1
	st.next_eval_id = 1
}

// AndroidBridgeEnvelope wraps outgoing Android `vulpiAndroid.postMessage`
// payloads with a per-view non-exportable frame token and frame metadata.
struct AndroidBridgeEnvelope {
	token     string @[json: '__vulpi_t']
	is_top    bool   @[json: '__vulpi_top']
	url       string @[json: '__vulpi_u']
	js_origin string @[json: '__vulpi_o']
	msg       string @[json: '__vulpi_m']
}

// wrap_android_bridge_script seals outgoing `window.vulpiAndroid.postMessage`
// calls with an IIFE-private per-view token and frame metadata so untrusted
// child frames cannot spoof top-level IPC messages.
pub fn wrap_android_bridge_script(source string, token string, allow_subframes bool) string {
	if token.trim_space() == '' {
		if allow_subframes {
			return 'window.__vulpi_allow_subframe__=true;\n' + source
		}
		return source
	}
	tok_json := json2.encode(token)
	allow_flag := if allow_subframes { 'true' } else { 'false' }
	prelude := '(function () {
  "use strict";
  if (window.__vulpi__) {
    return;
  }
  var __tok = ' + tok_json + ';
  var __allowSub = ' + allow_flag + ';
  var __isTop = (window === window.top);
  if (!__isTop && !__allowSub) {
    return;
  }
  var __str = String;
  var __frameUrl = __str((window.location && window.location.href) || "");
  var __proto = __str((window.location && window.location.protocol) || "");
  var __jsOrigin = (typeof window.origin === "string") ? window.origin : "";
  var __isOpaque = (__jsOrigin === "" || __jsOrigin === "null");
  var __isCustomTop = __isTop && (__proto === "vulpi:" || (__proto !== "" && __proto !== "http:" && __proto !== "https:" && __proto !== "data:" && __proto !== "javascript:" && __proto !== "vbscript:" && __proto !== "blob:"));
  var __isLocalTop = __isTop && (__proto === "file:" || __frameUrl === "about:blank");
  if (__isOpaque && !__isLocalTop && !__isCustomTop) {
    return;
  }
  var __json = JSON.stringify;
  var __topStr = __isTop ? "true" : "false";
  var __iface = window.vulpiAndroid;
  if (__iface && typeof __iface.postMessage === "function") {
    var __origPost = __iface.postMessage;
    var __prefix = "{\\"__vulpi_t\\":" + __json(__str(__tok)) + ",\\"__vulpi_top\\":" + __topStr + ",\\"__vulpi_u\\":" + __json(__str(__frameUrl)) + ",\\"__vulpi_o\\":" + __json(__str(__jsOrigin)) + ",\\"__vulpi_m\\":";
    var __sealed = function (payload) {
      var wrapped = __prefix + __json(__str(payload)) + "}";
      return __origPost.call(__iface, wrapped);
    };
    try {
      Object.defineProperty(window, "vulpiAndroid", {
        value: Object.freeze({ postMessage: __sealed }),
        writable: false,
        configurable: false
      });
    } catch (_e) {
      window.vulpiAndroid = { postMessage: __sealed };
    }
  }
})();
'
	if allow_subframes {
		return prelude + 'window.__vulpi_allow_subframe__=true;\n' + source
	}
	return prelude + source
}

// unwrap_android_bridge_message validates the per-view `expected_token` on
// Android, rejects unsealed messages and unauthorized subframes, and permits
// top-level opaque (`"null"`) JS origins only for `vulpi://`, `file://`,
// `about:blank`, or custom schemes when verified against `native_origin`.
pub fn unwrap_android_bridge_message(raw string, expected_token string, native_origin string, is_main_frame bool, allow_subframe_origins []string) !(string, string) {
	if expected_token.trim_space() == '' {
		return error('webview.android: missing Android bridge frame token')
	}
	env := json2.decode_standard[AndroidBridgeEnvelope](raw) or {
		return error('webview.android: missing Android bridge frame envelope')
	}
	if env.token == '' || env.token != expected_token {
		return error('webview.android: invalid or forged frame token')
	}
	js_orig := env.js_origin.trim_space().to_lower()
	native_orig := native_origin.trim_space().to_lower()
	if env.is_top && is_main_frame {
		resolved_top := if native_orig != '' {
			native_orig
		} else {
			extract_origin(env.url)
		}
		if resolved_top == '' {
			return error('webview.android: top frame has empty/unsafe origin')
		}
		if js_orig == '' || js_orig == 'null' || is_host_less_custom_origin(js_orig, resolved_top) {
			// For custom schemes like vulpi://, Android WebView reports
			// window.origin as "null" (older versions) or as the bare
			// "vulpi://" without a host (newer versions). Neither carries the
			// host, so the native origin is authoritative.
			if resolved_top.starts_with('http://') || resolved_top.starts_with('https://') {
				return error('webview.android: opaque top-frame origin denied for ${resolved_top}')
			}
		} else if js_orig != resolved_top {
			return error('webview.android: top-frame JS origin "${js_orig}" does not match "${resolved_top}"')
		}
		return env.msg, resolved_top
	}
	if allow_subframe_origins.len == 0 {
		return error('webview.android: subframe bridge call denied')
	}
	if js_orig == '' || js_orig == 'null' {
		return error('webview.android: opaque subframe origin denied')
	}
	sub_origin := extract_origin(env.url)
	if sub_origin == '' || sub_origin == 'about:blank' {
		return error('webview.android: subframe has empty/unsafe origin')
	}
	if js_orig != sub_origin {
		return error('webview.android: subframe JS origin "${js_orig}" does not match "${sub_origin}"')
	}
	return env.msg, sub_origin
}

// is_host_less_custom_origin reports whether `js_origin` is the bare
// `<scheme>://` serialization of `native_origin`'s custom (non-HTTP) scheme.
fn is_host_less_custom_origin(js_origin string, native_origin string) bool {
	if !js_origin.ends_with('://') {
		return false
	}
	scheme := js_origin.all_before('://')
	if scheme == '' || scheme in ['http', 'https', 'file', 'data', 'blob', 'javascript', 'vbscript'] {
		return false
	}
	return native_origin.starts_with(js_origin)
}

// MobileLifecycleCallback receives native Android/iOS lifecycle transitions.
pub type MobileLifecycleCallback = fn (event platform.MobileLifecycleEvent)

@[heap]
struct MobileLifecycleHub {
mut:
	mu &sync.Mutex             = sync.new_mutex()
	cb MobileLifecycleCallback = unsafe { nil }
}

const g_mobile_lifecycle_hub = &MobileLifecycleHub{
	mu: sync.new_mutex()
}

// set_mobile_lifecycle_handler registers a callback to receive native mobile
// lifecycle events (`on_pause`, `on_resume`, `on_destroy`, `on_low_memory`, etc.).
pub fn set_mobile_lifecycle_handler(cb MobileLifecycleCallback) {
	mut hub := unsafe { g_mobile_lifecycle_hub }
	hub.mu.lock()
	hub.cb = cb
	hub.mu.unlock()
}

fn dispatch_mobile_lifecycle_code(code int) {
	ev := platform.mobile_lifecycle_event_from_code(code) or { return }
	mut hub := unsafe { g_mobile_lifecycle_hub }
	hub.mu.lock()
	cb := hub.cb
	hub.mu.unlock()
	if cb != unsafe { nil } {
		cb(ev)
	}
}
