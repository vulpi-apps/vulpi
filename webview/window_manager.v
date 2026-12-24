// Multi-window lifecycle refcounting and explicit GC-pinning registry for
// `BridgeContext` pointers shared across native C/ObjC/C++ FFI boundaries.
module webview

import sync

// WindowRecord tracks open-window lifecycle state for one native WebView.
struct WindowRecord {
	id                         u64
	exit_on_last_window_closed bool
mut:
	closed bool
}

// WindowManager holds the process-wide open-window refcount and pins
// `BridgeContext` pointers so V's GC cannot reclaim them while native
// signal/message handlers hold raw `voidptr` references.
@[heap]
struct WindowManager {
mut:
	mu           &sync.Mutex = sync.new_mutex()
	next_id      u64         = 1
	open_windows map[u64]WindowRecord
	bridge_ctxs  map[u64]&BridgeContext
}

// g_window_manager is the singleton window/bridge registry.
const g_window_manager = &WindowManager{
	mu: sync.new_mutex()
}

// register_window allocates a unique view ID, increments the active
// window count, and records its `exit_on_last_window_closed` policy.
pub fn register_window(exit_on_last_window_closed bool) u64 {
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	id := mgr.next_id
	mgr.next_id++
	mgr.open_windows[id] = WindowRecord{
		id:                         id
		exit_on_last_window_closed: exit_on_last_window_closed
	}
	return id
}

// mark_window_closed idempotently removes `view_id` from the open
// window table and reports whether the native event loop should quit
// (true only when the open-window count reaches 0 and
// `exit_on_last_window_closed` was enabled for the closing window).
pub fn mark_window_closed(view_id u64) bool {
	if view_id == 0 {
		return false
	}
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	rec := mgr.open_windows[view_id] or { return false }
	mgr.open_windows.delete(view_id)
	return mgr.open_windows.len == 0 && rec.exit_on_last_window_closed
}

// open_window_count returns the number of currently open native windows.
pub fn open_window_count() int {
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	return mgr.open_windows.len
}

// retain_bridge_context pins `ctx` in the global registry under `view_id`
// so V's GC cannot collect it while native callbacks hold `voidptr(ctx)`.
fn retain_bridge_context(view_id u64, ctx &BridgeContext) {
	if view_id == 0 || ctx == unsafe { nil } {
		return
	}
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	mgr.bridge_ctxs[view_id] = ctx
}

// release_bridge_context removes the pinned `BridgeContext` for `view_id`
// after native callbacks have been disconnected/disabled.
fn release_bridge_context(view_id u64) {
	if view_id == 0 {
		return
	}
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	mgr.bridge_ctxs.delete(view_id)
}

// lookup_bridge_context returns the pinned `BridgeContext` for `view_id`, or nil.
fn lookup_bridge_context(view_id u64) &BridgeContext {
	if view_id == 0 {
		return unsafe { nil }
	}
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	return mgr.bridge_ctxs[view_id] or { unsafe { nil } }
}

// retained_bridge_count returns the number of currently pinned BridgeContexts.
pub fn retained_bridge_count() int {
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	return mgr.bridge_ctxs.len
}

// reset_window_manager clears open window and bridge registries (tests only).
pub fn reset_window_manager() {
	mut mgr := unsafe { g_window_manager }
	mgr.mu.lock()
	defer { mgr.mu.unlock() }
	mgr.open_windows.clear()
	mgr.bridge_ctxs.clear()
	mgr.next_id = 1
}
