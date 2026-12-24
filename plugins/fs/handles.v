// Scoped open file handles and per-window handle registry (`#275`).
module fs

import sync
import time

// default_max_handle_read_bytes caps a single `FileHandle.read` call (16 MiB).
pub const default_max_handle_read_bytes = 16 * 1024 * 1024

// default_max_handles_per_window caps open handles owned by a single window.
pub const default_max_handles_per_window = 32

// default_max_total_handles caps total open handles across all windows.
pub const default_max_total_handles = 128

// SeekWhence specifies the reference point for `FileHandle.seek`.
pub enum SeekWhence {
	start
	current
	end
}

// OpenOptions controls mode flags for `ScopedFs.open_handle`.
pub struct OpenOptions {
pub:
	read     bool = true
	write    bool
	append   bool
	create   bool
	truncate bool
}

// FileHandle represents an open regular file confined to a `ScopedFs`.
@[heap]
pub struct FileHandle {
pub:
	path   string
	window string
mut:
	mu        sync.Mutex
	fd        i32 = -1
	win_h     voidptr
	readable  bool
	writable  bool
	append    bool
	open      bool
}

// open_handle opens a scoped regular file descriptor inside `s` according to `opts`.
// Rejects directories, FIFOs, sockets, device nodes, and symlink escapes.
pub fn (s ScopedFs) open_handle(path string, opts OpenOptions) !&FileHandle {
	cleaned := clean_relative(path)!
	if cleaned == '' {
		return error('vulpi.plugins.fs: cannot open scope root as a file handle')
	}
	if s.is_content_uri() {
		return error('vulpi.plugins.fs: open_handle is not supported on Android content:// URIs')
	}
	if !opts.read && !opts.write && !opts.append {
		return error('vulpi.plugins.fs: open_handle requires read, write, or append')
	}
	return platform_open_handle(s.root, cleaned, path, opts)
}

// is_open reports whether the file handle has not yet been closed.
pub fn (mut h FileHandle) is_open() bool {
	h.mu.lock()
	defer { h.mu.unlock() }
	return h.open
}

// read reads up to `max_bytes` bytes from the current handle position.
pub fn (mut h FileHandle) read(max_bytes int) ![]u8 {
	if max_bytes <= 0 {
		return error('vulpi.plugins.fs: handle read max_bytes must be > 0')
	}
	capped := if max_bytes > default_max_handle_read_bytes {
		default_max_handle_read_bytes
	} else {
		max_bytes
	}
	h.mu.lock()
	defer { h.mu.unlock() }
	if !h.open {
		return error('vulpi.plugins.fs: file handle is closed')
	}
	if !h.readable {
		return error('vulpi.plugins.fs: file handle is not open for reading')
	}
	return platform_handle_read(mut h, capped)
}

// write writes `data` to the file handle and returns bytes written.
pub fn (mut h FileHandle) write(data []u8) !int {
	h.mu.lock()
	defer { h.mu.unlock() }
	if !h.open {
		return error('vulpi.plugins.fs: file handle is closed')
	}
	if !h.writable {
		return error('vulpi.plugins.fs: file handle is not open for writing')
	}
	return platform_handle_write(mut h, data)
}

// seek moves the handle cursor to `offset` relative to `whence` and returns the new position.
pub fn (mut h FileHandle) seek(offset i64, whence SeekWhence) !i64 {
	h.mu.lock()
	defer { h.mu.unlock() }
	if !h.open {
		return error('vulpi.plugins.fs: file handle is closed')
	}
	return platform_handle_seek(mut h, offset, whence)
}

// stat inspects metadata of the open file handle without re-resolving its path.
pub fn (mut h FileHandle) stat() !FileStat {
	h.mu.lock()
	defer { h.mu.unlock() }
	if !h.open {
		return error('vulpi.plugins.fs: file handle is closed')
	}
	return platform_handle_stat(mut h)
}

// truncate resizes the open file to `size` bytes.
pub fn (mut h FileHandle) truncate(size u64) ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	if !h.open {
		return error('vulpi.plugins.fs: file handle is closed')
	}
	if !h.writable {
		return error('vulpi.plugins.fs: file handle is not open for writing')
	}
	platform_handle_truncate(mut h, size)!
}

// sync flushes buffered OS writes for this handle to storage.
pub fn (mut h FileHandle) sync() ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	if !h.open {
		return error('vulpi.plugins.fs: file handle is closed')
	}
	platform_handle_sync(mut h)!
}

// close closes the underlying OS descriptor. Subsequent calls are no-ops.
pub fn (mut h FileHandle) close() ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	if !h.open {
		return
	}
	h.open = false
	platform_handle_close(mut h)!
}

struct TrackedHandle {
	window string
	handle &FileHandle
}

// HandleRegistry manages per-window open `FileHandle` resources with bounded
// per-window and total limits so handles are always closed on reload or window close.
@[heap]
pub struct HandleRegistry {
mut:
	mu                 sync.Mutex
	handles            map[string]TrackedHandle
	next_seq           u64 = 1
	max_per_window     int = default_max_handles_per_window
	max_total          int = default_max_total_handles
}

// new_handle_registry allocates a `HandleRegistry` with default resource limits.
pub fn new_handle_registry() &HandleRegistry {
	return &HandleRegistry{}
}

// set_limits configures per-window and total open handle caps.
pub fn (mut r HandleRegistry) set_limits(max_per_window int, max_total int) {
	r.mu.lock()
	defer { r.mu.unlock() }
	if max_per_window > 0 {
		r.max_per_window = max_per_window
	}
	if max_total > 0 {
		r.max_total = max_total
	}
}

// open opens a file handle owned by `window` and returns its opaque handle ID.
pub fn (mut r HandleRegistry) open(window string, scoped ScopedFs, path string, opts OpenOptions) !string {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	r.mu.lock()
	if r.handles.len >= r.max_total {
		r.mu.unlock()
		return error('vulpi.plugins.fs: too many open file handles (limit ${r.max_total})')
	}
	mut win_count := 0
	for _, entry in r.handles {
		if entry.window == win {
			win_count++
		}
	}
	if win_count >= r.max_per_window {
		r.mu.unlock()
		return error('vulpi.plugins.fs: window "${win}" reached open file handle limit (${r.max_per_window})')
	}
	r.mu.unlock()

	mut handle := scoped.open_handle(path, opts)!

	r.mu.lock()
	defer { r.mu.unlock() }
	// Re-check under lock to avoid race on concurrent opens.
	if r.handles.len >= r.max_total {
		handle.close() or {}
		return error('vulpi.plugins.fs: too many open file handles (limit ${r.max_total})')
	}
	mut win_count_after := 0
	for _, entry in r.handles {
		if entry.window == win {
			win_count_after++
		}
	}
	if win_count_after >= r.max_per_window {
		handle.close() or {}
		return error('vulpi.plugins.fs: window "${win}" reached open file handle limit (${r.max_per_window})')
	}
	seq := r.next_seq
	r.next_seq++
	id := 'fh-${time.now().unix_milli()}-${seq}'
	r.handles[id] = TrackedHandle{
		window: win
		handle: handle
	}
	return id
}

// get looks up an open handle owned by `window`, rejecting cross-window access.
pub fn (mut r HandleRegistry) get(window string, handle_id string) !&FileHandle {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	r.mu.lock()
	defer { r.mu.unlock() }
	entry := r.handles[handle_id] or {
		return error('vulpi.plugins.fs: unknown or closed file handle "${handle_id}"')
	}
	if entry.window != win {
		return error('vulpi.plugins.fs: file handle "${handle_id}" is owned by another window')
	}
	return entry.handle
}

// close removes and closes a handle owned by `window`.
pub fn (mut r HandleRegistry) close(window string, handle_id string) ! {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	r.mu.lock()
	entry := r.handles[handle_id] or {
		r.mu.unlock()
		return error('vulpi.plugins.fs: unknown or closed file handle "${handle_id}"')
	}
	if entry.window != win {
		r.mu.unlock()
		return error('vulpi.plugins.fs: file handle "${handle_id}" is owned by another window')
	}
	r.handles.delete(handle_id)
	r.mu.unlock()
	mut h := unsafe { entry.handle }
	h.close()!
}

// close_window closes all file handles owned by `window` (e.g. on reload or window close).
pub fn (mut r HandleRegistry) close_window(window string) int {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	r.mu.lock()
	mut to_close := []&FileHandle{}
	mut keys := []string{}
	for k, entry in r.handles {
		if entry.window == win {
			to_close << entry.handle
			keys << k
		}
	}
	for k in keys {
		r.handles.delete(k)
	}
	r.mu.unlock()
	for mut h in to_close {
		h.close() or {}
	}
	return to_close.len
}

// close_all closes every open handle in the registry.
pub fn (mut r HandleRegistry) close_all() int {
	r.mu.lock()
	mut to_close := []&FileHandle{cap: r.handles.len}
	for _, entry in r.handles {
		to_close << entry.handle
	}
	r.handles = map[string]TrackedHandle{}
	r.mu.unlock()
	for mut h in to_close {
		h.close() or {}
	}
	return to_close.len
}

// count_for_window returns the number of active handles owned by `window`.
pub fn (mut r HandleRegistry) count_for_window(window string) int {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	r.mu.lock()
	defer { r.mu.unlock() }
	mut n := 0
	for _, entry in r.handles {
		if entry.window == win {
			n++
		}
	}
	return n
}
