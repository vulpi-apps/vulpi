// Scoped, debounced cross-platform filesystem watcher (`#275`).
// Backed by Linux inotify, macOS FSEvents, and Windows ReadDirectoryChangesW.
// Every emitted event is verified to stay strictly within the scoped root,
// rejecting paths escaping through symlinks.
module fs

import os
import sync
import time

// default_watch_delay_ms is the default debounce delay for `watch`.
pub const default_watch_delay_ms = 100

// default_max_watches_per_window caps active watches owned by one window.
pub const default_max_watches_per_window = 16

// default_max_total_watches caps active watches across all windows.
pub const default_max_total_watches = 64

// WatchEventKind categorizes a filesystem change event.
pub enum WatchEventKind {
	create
	modify
	rename
	delete
}

// watch_event_kind_name returns the canonical lowercase event kind string.
pub fn watch_event_kind_name(k WatchEventKind) string {
	return match k {
		.create { 'create' }
		.modify { 'modify' }
		.rename { 'rename' }
		.delete { 'delete' }
	}
}

// WatchEvent describes a scoped filesystem change event.
pub struct WatchEvent {
pub:
	watch_id     string
	kind         WatchEventKind
	paths        []string
	timestamp_ms i64
}

// WatchOptions configures `ScopedFs.watch` and `WatchManager.watch`.
pub struct WatchOptions {
pub:
	// recursive watches nested non-symlink subdirectories when true.
	recursive bool
	// delay_ms sets debounce duration in milliseconds (0 = immediate).
	delay_ms int = default_watch_delay_ms
	// immediate disables debouncing (equivalent to `watchImmediate`).
	immediate bool
}

// WatchEventFn receives scoped `WatchEvent` notifications.
pub type WatchEventFn = fn (ev WatchEvent)

struct RawWatchEvent {
	kind     WatchEventKind
	abs_path string
}

// Watcher owns one active OS filesystem watch loop.
@[heap]
pub struct Watcher {
pub:
	id        string
	window    string
	root      string
	rel_path  string
	recursive bool
mut:
	mu       sync.Mutex
	stopped  bool
	done_ch  chan bool
	on_event WatchEventFn = noop_watch_event
	native   voidptr
	delay_ms int
}

fn noop_watch_event(_ev WatchEvent) {}

// is_stopped reports whether `stop()` has been called on `w`.
pub fn (mut w Watcher) is_stopped() bool {
	w.mu.lock()
	defer { w.mu.unlock() }
	return w.stopped
}

// stop terminates the watcher and waits briefly for its background worker to exit.
pub fn (mut w Watcher) stop() {
	w.mu.lock()
	if w.stopped {
		w.mu.unlock()
		return
	}
	w.stopped = true
	native := w.native
	w.mu.unlock()

	platform_watch_signal_stop(native)
	select {
		_ := <-w.done_ch {
		}
		2000 * time.millisecond {
		}
	}
}

// sanitize_watch_event_path verifies that `candidate_abs` lies strictly within
// `resolved_root` (including checking symlinks so an event can never report a
// path escaping the scope root) and returns the clean root-relative path.
fn sanitize_watch_event_path(resolved_root string, watch_target_rel string, is_single_file bool, recursive bool, candidate_abs string) ?string {
	if candidate_abs == '' || candidate_abs.contains('\0') {
		return none
	}
	norm_cand := normalised_for_compare(candidate_abs)
	// Reject any lexical path outside resolved_root.
	if !is_inside(norm_cand, resolved_root) {
		return none
	}
	// Resolve existing path components and symlinks; reject anything escaping root.
	resolved := resolved_existing(norm_cand)
	if !is_inside(resolved, resolved_root) {
		return none
	}
	// If the path currently exists as a symlink, explicitly verify its target stays inside root.
	if os.is_link(norm_cand) {
		real_t := normalised_for_compare(os.real_path(norm_cand))
		if !is_inside(real_t, resolved_root) {
			return none
		}
	}
	rel := if norm_cand == resolved_root {
		''
	} else if resolved_root == '/' {
		norm_cand.trim_left('/')
	} else {
		norm_cand[resolved_root.len + 1..]
	}
	if rel.starts_with('.vulpi.tmp.') || rel.contains('/.vulpi.tmp.') {
		return none
	}
	cleaned := clean_relative(rel) or { return none }
	if is_single_file {
		if cleaned != watch_target_rel {
			return none
		}
		return cleaned
	}
	if watch_target_rel != '' {
		if cleaned != watch_target_rel && !cleaned.starts_with('${watch_target_rel}/') {
			return none
		}
		if !recursive && cleaned != watch_target_rel {
			sub := cleaned[watch_target_rel.len + 1..]
			if sub.contains('/') {
				return none
			}
		}
	} else if !recursive && cleaned.contains('/') {
		return none
	}
	return cleaned
}

// watch starts watching `path` (empty string for scope root) inside `s`,
// delivering scoped `WatchEvent`s to `on_event`.
pub fn (s ScopedFs) watch(path string, opts WatchOptions, on_event WatchEventFn) !&Watcher {
	return s.watch_with_id('w-${time.now().unix_milli()}', 'main', path, opts, on_event)
}

fn (s ScopedFs) watch_with_id(id string, window string, path string, opts WatchOptions, on_event WatchEventFn) !&Watcher {
	if s.is_content_uri() {
		return error('vulpi.plugins.fs: watch is not supported on Android content:// URIs')
	}
	cleaned := clean_relative(path)!
	full := s.resolve(cleaned)!
	if !os.exists(full) {
		return error('vulpi.plugins.fs: watch target does not exist: "${path}"')
	}
	resolved_root := resolved_existing(s.root)
	resolved_target := resolved_existing(full)
	if !is_inside(resolved_target, resolved_root) {
		return error('vulpi.plugins.fs: watch target escapes scope root: "${path}"')
	}
	is_file := os.is_file(resolved_target) && !os.is_dir(resolved_target)
	watch_dir := if is_file { os.dir(resolved_target) } else { resolved_target }
	if !is_inside(resolved_existing(watch_dir), resolved_root) {
		return error('vulpi.plugins.fs: watch parent escapes scope root: "${path}"')
	}
	eff_delay := if opts.immediate || opts.delay_ms <= 0 { 0 } else { opts.delay_ms }
	mut w := &Watcher{
		id:        id
		window:    window
		root:      resolved_root
		rel_path:  cleaned
		recursive: opts.recursive && !is_file
		done_ch:   chan bool{cap: 1}
		on_event:  on_event
		delay_ms:  eff_delay
	}
	platform_start_watch(mut w, watch_dir, resolved_root, cleaned, is_file, opts.recursive && !is_file)!
	return w
}

// WatchManager manages per-window active `Watcher` instances so watches are
// automatically cleaned up on window close, page reload, or shutdown.
@[heap]
pub struct WatchManager {
mut:
	mu             sync.Mutex
	watches        map[string]&Watcher
	next_seq       u64 = 1
	max_per_window int = default_max_watches_per_window
	max_total      int = default_max_total_watches
}

// new_watch_manager allocates a `WatchManager` with default resource caps.
pub fn new_watch_manager() &WatchManager {
	return &WatchManager{}
}

// watch creates and registers a scoped watcher owned by `window`.
pub fn (mut m WatchManager) watch(window string, scoped ScopedFs, path string, opts WatchOptions, on_event WatchEventFn) !string {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	if m.watches.len >= m.max_total {
		m.mu.unlock()
		return error('vulpi.plugins.fs: too many active file watches (limit ${m.max_total})')
	}
	mut win_count := 0
	for _, w in m.watches {
		if w.window == win {
			win_count++
		}
	}
	if win_count >= m.max_per_window {
		m.mu.unlock()
		return error('vulpi.plugins.fs: window "${win}" reached file watch limit (${m.max_per_window})')
	}
	seq := m.next_seq
	m.next_seq++
	id := 'fw-${time.now().unix_milli()}-${seq}'
	m.mu.unlock()

	w := scoped.watch_with_id(id, win, path, opts, on_event)!

	m.mu.lock()
	m.watches[id] = w
	m.mu.unlock()
	return id
}

// unwatch stops and removes a watcher owned by `window`.
pub fn (mut m WatchManager) unwatch(window string, watch_id string) ! {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	mut w := m.watches[watch_id] or {
		m.mu.unlock()
		return error('vulpi.plugins.fs: unknown watch "${watch_id}"')
	}
	if w.window != win {
		m.mu.unlock()
		return error('vulpi.plugins.fs: watch "${watch_id}" is owned by another window')
	}
	m.watches.delete(watch_id)
	m.mu.unlock()
	w.stop()
}

// unwatch_window stops all watches owned by `window`.
pub fn (mut m WatchManager) unwatch_window(window string) int {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	mut to_stop := []&Watcher{}
	mut keys := []string{}
	for k, w in m.watches {
		if w.window == win {
			to_stop << w
			keys << k
		}
	}
	for k in keys {
		m.watches.delete(k)
	}
	m.mu.unlock()
	for mut w in to_stop {
		w.stop()
	}
	return to_stop.len
}

// unwatch_all stops every active watcher.
pub fn (mut m WatchManager) unwatch_all() int {
	m.mu.lock()
	mut to_stop := []&Watcher{cap: m.watches.len}
	for _, w in m.watches {
		to_stop << w
	}
	m.watches = map[string]&Watcher{}
	m.mu.unlock()
	for mut w in to_stop {
		w.stop()
	}
	return to_stop.len
}

// count_for_window returns the number of active watches owned by `window`.
pub fn (mut m WatchManager) count_for_window(window string) int {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	defer { m.mu.unlock() }
	mut n := 0
	for _, w in m.watches {
		if w.window == win {
			n++
		}
	}
	return n
}

// Debouncer coalesces rapid watch events within `delay_ms`.
struct WatchDebouncer {
mut:
	pending       map[string]WatchEventKind
	last_event_ms i64
}

fn (mut d WatchDebouncer) push(rel string, kind WatchEventKind, now_ms i64) {
	if existing := d.pending[rel] {
		// Preserve delete/rename/create priority over trailing modify when coalescing.
		if kind == .delete || kind == .rename {
			d.pending[rel] = kind
		} else if existing == .create && kind == .modify {
			d.pending[rel] = .create
		} else {
			d.pending[rel] = kind
		}
	} else {
		d.pending[rel] = kind
	}
	d.last_event_ms = now_ms
}

fn (mut d WatchDebouncer) flush(watch_id string, now_ms i64, on_event WatchEventFn) {
	if d.pending.len == 0 {
		return
	}
	// Group by WatchEventKind to emit clean sorted batches.
	mut by_kind := map[int][]string{}
	for path, k in d.pending {
		ki := int(k)
		if ki !in by_kind {
			by_kind[ki] = []string{}
		}
		by_kind[ki] << path
	}
	d.pending = map[string]WatchEventKind{}
	for k in [WatchEventKind.create, .modify, .rename, .delete] {
		mut paths := by_kind[int(k)] or { continue }
		paths.sort()
		on_event(WatchEvent{
			watch_id:     watch_id
			kind:         k
			paths:        paths
			timestamp_ms: now_ms
		})
	}
}
