// Android `content://` URI and security-scoped URL support for `vulpi.plugins.fs`.
module fs

import sync
import vulpi.capabilities

// ContentUriTestHandler intercepts `content://` URI operations during unit tests.
pub interface ContentUriTestHandler {
mut:
	read_bytes(uri string) ![]u8
	write_bytes(uri string, data []u8) !
	stat(uri string) !FileStat
	list(uri string) ![]string
	exists(uri string) bool
	remove(uri string) !
}

@[heap]
struct ContentUriTestState {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	handler ?ContentUriTestHandler
}

const g_content_uri_test_state = &ContentUriTestState{
	mu: sync.new_mutex()
}

// set_content_uri_test_handler registers or clears a test-only `content://`
// handler (honored only in test/debug builds).
pub fn set_content_uri_test_handler(h ?ContentUriTestHandler) {
	mut is_allowed := false
	$if test || debug {
		is_allowed = true
	}
	if !is_allowed {
		return
	}
	mut st := g_content_uri_test_state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.handler = h
}

fn active_content_uri_test_handler() ?ContentUriTestHandler {
	mut is_allowed := false
	$if test || debug {
		is_allowed = true
	}
	if !is_allowed {
		return none
	}
	mut st := g_content_uri_test_state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.handler
}

// is_content_uri reports whether `path` is an Android `content://` URI.
pub fn is_content_uri(path string) bool {
	return capabilities.is_content_uri(path)
}

// is_file_uri reports whether `path` is a local `file://` URL.
pub fn is_file_uri(path string) bool {
	return capabilities.is_file_uri(path)
}

fn file_uri_to_local_path(raw string) !string {
	return capabilities.file_uri_to_path(raw)
}

// new_content_uri_fs constructs a `ScopedFs` backed by a validated Android
// Storage Access Framework `content://` URI.
pub fn new_content_uri_fs(uri string) !ScopedFs {
	cleaned := capabilities.clean_content_uri(uri)!
	return ScopedFs{
		root: cleaned
	}
}

// is_content_uri reports whether `s` is backed by an Android `content://` URI.
pub fn (s ScopedFs) is_content_uri() bool {
	return capabilities.is_content_uri(s.root)
}

fn encode_saf_segment(seg string) string {
	mut out := []u8{cap: seg.len}
	for ch in seg {
		if (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
			|| ch == `-` || ch == `_` || ch == `.` || ch == `~` {
			out << ch
		} else {
			hex_digits := '0123456789ABCDEF'
			out << `%`
			out << hex_digits[(ch >> 4) & 0x0f]
			out << hex_digits[ch & 0x0f]
		}
	}
	return out.bytestr()
}

fn resolve_content_uri_child(base_uri string, cleaned_rel string) !string {
	norm_base := capabilities.clean_content_uri(base_uri)!
	if cleaned_rel == '' {
		return norm_base
	}
	encoded := cleaned_rel.split('/').map(encode_saf_segment(it)).join('%2F')
	if norm_base.contains('/tree/') && !norm_base.contains('/document/') {
		tree_id := norm_base.all_after('/tree/')
		return '${norm_base}/document/${tree_id}%2F${encoded}'
	}
	if norm_base.contains('/document/') {
		return '${norm_base}%2F${encoded}'
	}
	return '${norm_base}/${cleaned_rel}'
}

fn content_uri_read_bytes(uri string) ![]u8 {
	if mut h := active_content_uri_test_handler() {
		return h.read_bytes(uri)
	}
	$if android {
		mut out_ptr := unsafe { nil }
		mut out_len := i64(0)
		rc := C.vulpi_fs_android_content_read(uri.str, &out_ptr, &out_len)
		if rc != 1 {
			return error('vulpi.plugins.fs: failed to read content URI "${uri}"')
		}
		if out_ptr == unsafe { nil } || out_len <= 0 {
			return []u8{}
		}
		defer { C.vulpi_fs_android_content_free(out_ptr) }
		mut data := []u8{len: int(out_len)}
		unsafe {
			vmemcpy(data.data, out_ptr, int(out_len))
		}
		return data
	} $else {
		return error('vulpi.plugins.fs: content:// URI access is only supported on Android')
	}
}

fn content_uri_write_bytes(uri string, data []u8) ! {
	if mut h := active_content_uri_test_handler() {
		h.write_bytes(uri, data)!
		return
	}
	$if android {
		ptr := if data.len > 0 { voidptr(data.data) } else { unsafe { nil } }
		rc := C.vulpi_fs_android_content_write(uri.str, ptr, i64(data.len))
		if rc != 1 {
			return error('vulpi.plugins.fs: failed to write content URI "${uri}"')
		}
	} $else {
		return error('vulpi.plugins.fs: content:// URI access is only supported on Android')
	}
}

fn content_uri_stat(uri string) !FileStat {
	if mut h := active_content_uri_test_handler() {
		return h.stat(uri)
	}
	$if android {
		mut size := i64(0)
		mut is_dir := i32(0)
		mut mod_sec := i64(0)
		rc := C.vulpi_fs_android_content_stat(uri.str, &size, &is_dir, &mod_sec)
		if rc != 1 {
			return error('vulpi.plugins.fs: failed to stat content URI "${uri}"')
		}
		return FileStat{
			size:        size
			is_dir:      is_dir != 0
			is_file:     is_dir == 0
			is_link:     false
			modified_at: mod_sec
			modified_ms: mod_sec * 1000
			mode:        if is_dir != 0 { u32(0o700) } else { u32(0o600) }
		}
	} $else {
		return error('vulpi.plugins.fs: content:// URI access is only supported on Android')
	}
}

fn content_uri_list(uri string) ![]string {
	if mut h := active_content_uri_test_handler() {
		return h.list(uri)
	}
	$if android {
		unsafe {
			c_str := C.vulpi_fs_android_content_list(uri.str)
			if c_str == nil {
				return error('vulpi.plugins.fs: failed to list content URI "${uri}"')
			}
			defer { C.vulpi_fs_android_content_free(voidptr(c_str)) }
			raw := c_str.vstring().clone()
			if raw == '' {
				return []string{}
			}
			return raw.split('\n').filter(it != '')
		}
	} $else {
		return error('vulpi.plugins.fs: content:// URI access is only supported on Android')
	}
}

fn content_uri_exists(uri string) bool {
	if mut h := active_content_uri_test_handler() {
		return h.exists(uri)
	}
	$if android {
		return C.vulpi_fs_android_content_exists(uri.str) == 1
	} $else {
		return false
	}
}

fn content_uri_remove(uri string) ! {
	if mut h := active_content_uri_test_handler() {
		h.remove(uri)!
		return
	}
	$if android {
		if C.vulpi_fs_android_content_delete(uri.str) != 1 {
			return error('vulpi.plugins.fs: failed to delete content URI "${uri}"')
		}
	} $else {
		return error('vulpi.plugins.fs: content:// URI access is only supported on Android')
	}
}
