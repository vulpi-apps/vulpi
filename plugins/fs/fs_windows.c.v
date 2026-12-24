// Windows implementation for `vulpi.plugins.fs`, enforcing lexical
// cleaning, resolved-path containment, Win32 `GetFileAttributesExW`
// metadata / reparse-point checks, and `MoveFileExW` atomic writes.
module fs

import os

const file_attribute_readonly = u32(0x1)
const file_attribute_directory = u32(0x10)
const file_attribute_reparse_point = u32(0x400)
const invalid_file_attributes = u32(0xffffffff)
const get_file_ex_info_standard = i32(0)
const movefile_replace_existing = u32(0x1)
const movefile_write_through = u32(0x8)
const windows_to_unix_epoch_100ns = u64(116444736000000000)
const generic_read = u32(0x80000000)
const file_share_read = u32(0x1)
const file_share_write = u32(0x2)
const file_share_delete = u32(0x4)
const open_existing = u32(3)
const file_attribute_normal = u32(0x80)
const file_type_disk = u32(0x0001)
const file_type_char = u32(0x0002)
const file_type_pipe = u32(0x0003)

// Win32FileAttributeData mirrors Win32 `WIN32_FILE_ATTRIBUTE_DATA` (36 bytes,
// nine 32-bit fields, identical ABI on MSVC and MinGW x86_64/arm64).
struct Win32FileAttributeData {
	dw_file_attributes u32
	ft_creation_low    u32
	ft_creation_high   u32
	ft_access_low      u32
	ft_access_high     u32
	ft_write_low       u32
	ft_write_high      u32
	file_size_high     u32
	file_size_low      u32
}

fn C.GetFileAttributesW(&u16) u32
fn C.GetFileAttributesExW(&u16, i32, voidptr) int
fn C.MoveFileExW(&u16, &u16, u32) int
fn C.CreateFileW(&u16, u32, u32, voidptr, u32, u32, voidptr) voidptr
fn C.GetFileType(voidptr) u32
fn C.ReadFile(voidptr, voidptr, u32, &u32, voidptr) int
fn C.CloseHandle(voidptr) bool
fn C.GetLastError() u32

// win_filetime_to_unix_ms converts a Win32 `FILETIME` pair to Unix epoch milliseconds.
fn win_filetime_to_unix_ms(low u32, high u32) i64 {
	ticks := (u64(high) << 32) | u64(low)
	if ticks <= windows_to_unix_epoch_100ns {
		return 0
	}
	return i64((ticks - windows_to_unix_epoch_100ns) / u64(10000))
}

// win_filetime_to_unix converts a Win32 `FILETIME` pair to Unix epoch seconds.
fn win_filetime_to_unix(low u32, high u32) i64 {
	return win_filetime_to_unix_ms(low, high) / 1000
}

// win32_lstat_raw queries `GetFileAttributesExW` directly (without following
// reparse points / symlinks), supporting full UTF-16 Unicode paths.
fn win32_lstat_raw(path string) !FileStat {
	mut data := Win32FileAttributeData{}
	if C.GetFileAttributesExW(path.to_wide(), get_file_ex_info_standard, voidptr(&data)) == 0 {
		code := C.GetLastError()
		return error('vulpi.plugins.fs: GetFileAttributesExW failed for "${path}" (win32 error ${code})')
	}
	attrs := data.dw_file_attributes
	is_reparse := (attrs & file_attribute_reparse_point) != 0
	is_dir_attr := (attrs & file_attribute_directory) != 0
	is_readonly := (attrs & file_attribute_readonly) != 0
	size := if is_dir_attr || is_reparse {
		i64(0)
	} else {
		(i64(data.file_size_high) << 32) | i64(data.file_size_low)
	}
	mode := if is_dir_attr {
		if is_readonly { u32(0o555) } else { u32(0o755) }
	} else {
		if is_readonly { u32(0o444) } else { u32(0o644) }
	}
	mod_ms := win_filetime_to_unix_ms(data.ft_write_low, data.ft_write_high)
	return FileStat{
		size:        size
		is_dir:      is_dir_attr && !is_reparse
		is_file:     !is_dir_attr && !is_reparse
		is_link:     is_reparse
		modified_at: mod_ms / 1000
		modified_ms: mod_ms
		mode:        mode
	}
}

// is_windows_reparse_point reports whether `path` is a Windows junction or symlink.
fn is_windows_reparse_point(path string) bool {
	attrs := C.GetFileAttributesW(path.to_wide())
	if attrs == invalid_file_attributes {
		return false
	}
	return (attrs & file_attribute_reparse_point) != 0
}

// resolve_safe_windows resolves `orig_path` under `root` and rejects
// reparse points escaping the root.
fn resolve_safe_windows(root string, orig_path string) !string {
	s := ScopedFs{
		root: root
	}
	resolved := s.resolve(orig_path)!
	if is_windows_reparse_point(resolved) {
		s.check_contained(resolved, orig_path)!
	}
	return resolved
}

// platform_read_bytes reads bytes from a regular disk file on Windows,
// rejecting directories, pipes, and character devices with NonRegularFileError.
fn platform_read_bytes(root string, _cleaned string, orig_path string) ![]u8 {
	resolved := resolve_safe_windows(root, orig_path)!
	attrs := C.GetFileAttributesW(resolved.to_wide())
	if attrs != invalid_file_attributes && (attrs & file_attribute_directory) != 0 {
		return NonRegularFileError{
			path:      orig_path
			file_type: 'directory'
			message:   'vulpi.plugins.fs: "${orig_path}" is a directory'
		}
	}
	h := C.CreateFileW(resolved.to_wide(), generic_read, file_share_read | file_share_write | file_share_delete,
		unsafe { nil }, open_existing, file_attribute_normal, unsafe { nil })
	invalid_handle := unsafe { voidptr(-1) }
	if h == unsafe { nil } || h == invalid_handle {
		code := C.GetLastError()
		return error('vulpi.plugins.fs: cannot open "${orig_path}" (win32 error ${code})')
	}
	defer { C.CloseHandle(h) }
	ft := C.GetFileType(h)
	if ft != file_type_disk {
		kind, detail := match ft {
			file_type_pipe { 'fifo', 'is a pipe, not a regular file' }
			file_type_char { 'char_device', 'is a character device, not a regular file' }
			else { 'special', 'is not a regular file' }
		}
		return NonRegularFileError{
			path:      orig_path
			file_type: kind
			message:   'vulpi.plugins.fs: "${orig_path}" ${detail}'
		}
	}
	mut out := []u8{}
	mut buf := []u8{len: 16384}
	for {
		mut got := u32(0)
		if C.ReadFile(h, buf.data, u32(buf.len), &got, unsafe { nil }) == 0 {
			code := C.GetLastError()
			return error('vulpi.plugins.fs: read failed for "${orig_path}" (win32 error ${code})')
		}
		if got == 0 {
			break
		}
		out << buf[..int(got)]
	}
	return out
}

// platform_write_bytes writes bytes to `orig_path` on Windows.
fn platform_write_bytes(root string, cleaned string, orig_path string, data []u8) ! {
	platform_write_bytes_atomic(root, cleaned, orig_path, data, 0o600)!
}

// platform_write_bytes_atomic writes bytes atomically via a temporary file
// and `os.mv` on Windows after checking parent segments for reparse points.
fn platform_write_bytes_atomic(root string, cleaned string, orig_path string, data []u8, _mode u32) ! {
	if cleaned == '' {
		return error('vulpi.plugins.fs: cannot overwrite scope root')
	}
	s := ScopedFs{
		root: root
	}
	resolved := s.resolve(orig_path)!
	parent := os.dir(resolved)
	if parent != '' && parent != resolved {
		os.mkdir_all(parent)!
	}
	if platform_has_link_below(root, cleaned, orig_path)! {
		s.check_contained(resolved, orig_path)!
	}
	tmp := os.join_path(parent, '.vulpi.tmp.${os.getpid()}')
	os.write_file_array(tmp, data) or {
		os.rm(tmp) or {}
		return err
	}
	if C.MoveFileExW(tmp.to_wide(), resolved.to_wide(), movefile_replace_existing | movefile_write_through) == 0 {
		code := C.GetLastError()
		os.rm(tmp) or {}
		return error('vulpi.plugins.fs: atomic replace failed for "${orig_path}" (win32 error ${code})')
	}
}

// platform_list_dir lists directory entries on Windows.
fn platform_list_dir(root string, _cleaned string, orig_path string) ![]string {
	resolved := resolve_safe_windows(root, orig_path)!
	return os.ls(resolved)!
}

// platform_stat inspects file metadata on Windows using `GetFileAttributesExW`
// (following in-root reparse points while reporting `is_link: true` when traversed).
fn platform_stat(root string, _cleaned string, orig_path string) !FileStat {
	resolved := resolve_safe_windows(root, orig_path)!
	raw := win32_lstat_raw(resolved)!
	if raw.is_link {
		target := os.real_path(resolved)
		s := ScopedFs{
			root: root
		}
		s.check_contained(target, orig_path)!
		target_stat := win32_lstat_raw(target)!
		return FileStat{
			size:        target_stat.size
			is_dir:      target_stat.is_dir
			is_file:     target_stat.is_file
			is_link:     true
			modified_at: target_stat.modified_at
			modified_ms: target_stat.modified_ms
			mode:        target_stat.mode
		}
	}
	return raw
}

// platform_lstat inspects file metadata on Windows without following a reparse
// point / symlink at the final component.
fn platform_lstat(root string, _cleaned string, orig_path string) !FileStat {
	s := ScopedFs{
		root: root
	}
	cleaned := clean_relative(orig_path)!
	lexical := if cleaned == '' { s.root } else { '${s.root}/${cleaned}' }
	// Verify parent directory containment without resolving the leaf symlink itself.
	parent := os.dir(lexical)
	if parent != '' && parent != lexical {
		s.check_contained(parent, orig_path)!
	}
	return win32_lstat_raw(lexical)
}

// platform_stat_path inspects an arbitrary filesystem path on Windows via
// `GetFileAttributesExW` (following reparse points).
fn platform_stat_path(path string) !FileStat {
	raw := win32_lstat_raw(path)!
	if raw.is_link {
		target := os.real_path(path)
		target_stat := win32_lstat_raw(target)!
		return FileStat{
			size:        target_stat.size
			is_dir:      target_stat.is_dir
			is_file:     target_stat.is_file
			is_link:     true
			modified_at: target_stat.modified_at
			modified_ms: target_stat.modified_ms
			mode:        target_stat.mode
		}
	}
	return raw
}

// platform_lstat_path inspects an arbitrary filesystem path on Windows via
// `GetFileAttributesExW` without following reparse points.
fn platform_lstat_path(path string) !FileStat {
	return win32_lstat_raw(path)
}

// platform_exists reports whether `orig_path` exists safely on Windows.
fn platform_exists(root string, _cleaned string, orig_path string) bool {
	resolved := resolve_safe_windows(root, orig_path) or { return false }
	return os.exists(resolved)
}

// platform_mkdir creates directories safely on Windows.
fn platform_mkdir(root string, _cleaned string, orig_path string) ! {
	s := ScopedFs{
		root: root
	}
	resolved := s.resolve(orig_path)!
	os.mkdir_all(resolved)!
	_ = resolve_safe_windows(root, orig_path)!
}

// platform_remove removes a file or empty directory on Windows.
fn platform_remove(root string, _cleaned string, orig_path string) ! {
	resolved := resolve_safe_windows(root, orig_path)!
	if os.is_dir(resolved) {
		os.rmdir(resolved)!
	} else {
		os.rm(resolved)!
	}
}

// platform_copy copies a file safely on Windows.
fn platform_copy(root string, src_clean string, src_orig string, dst_clean string, dst_orig string) ! {
	data := platform_read_bytes(root, src_clean, src_orig)!
	platform_write_bytes(root, dst_clean, dst_orig, data)!
}

// platform_has_link_below checks whether any path component under `root` is a
// Windows reparse point or symlink.
fn platform_has_link_below(root string, cleaned string, orig_path string) !bool {
	if cleaned == '' {
		return false
	}
	mut cur := root
	for seg in cleaned.split('/') {
		cur = os.join_path(cur, seg)
		if !os.exists(cur) && !os.is_link(cur) {
			return false
		}
		if os.is_link(cur) || is_windows_reparse_point(cur) {
			return true
		}
	}
	_ = orig_path
	return false
}

// platform_move moves a file or directory safely within `root` on Windows.
fn platform_move(root string, _src_clean string, src_orig string, _dst_clean string, dst_orig string) ! {
	s := ScopedFs{
		root: root
	}
	src_resolved := resolve_safe_windows(root, src_orig)!
	dst_resolved := s.resolve(dst_orig)!
	parent := os.dir(dst_resolved)
	if parent != '' && parent != dst_resolved {
		os.mkdir_all(parent)!
	}
	_ = resolve_safe_windows(root, dst_orig)!
	os.mv(src_resolved, dst_resolved)!
}

// platform_canonical_path resolves the canonical path inside `root` on Windows.
fn platform_canonical_path(root string, _cleaned string, orig_path string) !string {
	s := ScopedFs{
		root: root
	}
	resolved := resolve_safe_windows(root, orig_path)!
	if !os.exists(resolved) {
		return error('vulpi.plugins.fs: canonical_path target does not exist: "${orig_path}"')
	}
	canon := os.real_path(resolved)
	s.check_contained(canon, orig_path)!
	return canon
}
