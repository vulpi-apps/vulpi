// Windows implementation of append mode and scoped file handles (`#275`).
module fs

import os

#include "@VMODROOT/fs/handles_windows_native.h"

const generic_write = u32(0x40000000)
const file_append_data = u32(0x0004)
const open_always = u32(4)
const create_always = u32(2)
const truncate_existing = u32(5)
const win_file_begin = u32(0)
const win_file_current = u32(1)
const win_file_end = u32(2)

struct Win32ByHandleFileInfo {
	dw_file_attributes      u32
	ft_creation_low         u32
	ft_creation_high        u32
	ft_access_low           u32
	ft_access_high          u32
	ft_write_low            u32
	ft_write_high           u32
	dw_volume_serial_number u32
	n_file_size_high        u32
	n_file_size_low         u32
	n_number_of_links       u32
	n_file_index_high       u32
	n_file_index_low        u32
}

fn C.WriteFile(voidptr, voidptr, u32, &u32, voidptr) int
fn C.vulpi_win_seek(voidptr, i64, u32, &i64) int
fn C.SetEndOfFile(voidptr) int
fn C.GetFileInformationByHandle(voidptr, voidptr) int

fn win_is_invalid_handle(h voidptr) bool {
	return h == unsafe { nil } || h == unsafe { voidptr(-1) }
}

fn platform_open_handle(root string, _cleaned string, orig_path string, opts OpenOptions) !&FileHandle {
	wants_write := opts.write || opts.append
	s := ScopedFs{
		root: root
	}
	resolved := s.resolve(orig_path)!
	if wants_write && opts.create {
		parent := os.dir(resolved)
		if parent != '' {
			os.mkdir_all(parent)!
		}
	}
	if os.exists(resolved) || is_windows_reparse_point(resolved) {
		_ = resolve_safe_windows(root, orig_path)!
	}

	mut access := u32(0)
	if opts.read {
		access |= generic_read
	}
	if opts.append {
		access |= file_append_data
		if opts.write {
			access |= generic_write
		}
	} else if opts.write {
		access |= generic_write
	}

	disposition := if wants_write && opts.create && opts.truncate {
		create_always
	} else if wants_write && opts.create {
		open_always
	} else if wants_write && opts.truncate {
		truncate_existing
	} else {
		open_existing
	}

	h := C.CreateFileW(resolved.to_wide(), access, file_share_read | file_share_write | file_share_delete,
		unsafe { nil }, disposition, file_attribute_normal, unsafe { nil })
	if win_is_invalid_handle(h) {
		return error('vulpi.plugins.fs: CreateFileW failed for "${orig_path}" (win32 error ${C.GetLastError()})')
	}
	ftype := C.GetFileType(h)
	if ftype != file_type_disk {
		C.CloseHandle(h)
		return NonRegularFileError{
			path:      orig_path
			file_type: if ftype == file_type_pipe { 'pipe' } else { 'device' }
			message:   'vulpi.plugins.fs: "${orig_path}" is not a regular file'
		}
	}
	return &FileHandle{
		path:     orig_path
		win_h:    h
		readable: opts.read
		writable: wants_write
		append:   opts.append
		open:     true
	}
}

fn platform_append_bytes(root string, cleaned string, orig_path string, data []u8) ! {
	mut h := platform_open_handle(root, cleaned, orig_path, OpenOptions{
		read:   false
		write:  true
		append: true
		create: true
	})!
	defer { h.close() or {} }
	_ = h.write(data)!
}

fn platform_handle_read(mut h FileHandle, max_bytes int) ![]u8 {
	mut buf := []u8{len: max_bytes}
	mut got := u32(0)
	if C.ReadFile(h.win_h, buf.data, u32(max_bytes), &got, unsafe { nil }) == 0 {
		return error('vulpi.plugins.fs: ReadFile failed for "${h.path}" (win32 error ${C.GetLastError()})')
	}
	return buf[..int(got)].clone()
}

fn platform_handle_write(mut h FileHandle, data []u8) !int {
	if data.len == 0 {
		return 0
	}
	if h.append {
		mut pos := i64(0)
		_ = C.vulpi_win_seek(h.win_h, 0, win_file_end, &pos)
	}
	mut offset := 0
	for offset < data.len {
		mut written := u32(0)
		rem := data.len - offset
		step := if rem > 0x7fff_0000 { u32(0x7fff_0000) } else { u32(rem) }
		if C.WriteFile(h.win_h, unsafe { &u8(data.data) + offset }, step, &written,
			unsafe { nil }) == 0 {
			return error('vulpi.plugins.fs: WriteFile failed for "${h.path}" (win32 error ${C.GetLastError()})')
		}
		if written == 0 {
			return error('vulpi.plugins.fs: short write for "${h.path}"')
		}
		offset += int(written)
	}
	return offset
}

fn platform_handle_seek(mut h FileHandle, offset i64, whence SeekWhence) !i64 {
	method := match whence {
		.start { win_file_begin }
		.current { win_file_current }
		.end { win_file_end }
	}
	mut new_pos := i64(0)
	if C.vulpi_win_seek(h.win_h, offset, method, &new_pos) == 0 {
		return error('vulpi.plugins.fs: SetFilePointerEx failed for "${h.path}" (win32 error ${C.GetLastError()})')
	}
	return new_pos
}

fn platform_handle_stat(mut h FileHandle) !FileStat {
	mut info := Win32ByHandleFileInfo{}
	if C.GetFileInformationByHandle(h.win_h, voidptr(&info)) == 0 {
		return error('vulpi.plugins.fs: GetFileInformationByHandle failed for "${h.path}" (win32 error ${C.GetLastError()})')
	}
	is_dir := (info.dw_file_attributes & file_attribute_directory) != 0
	is_link := (info.dw_file_attributes & file_attribute_reparse_point) != 0
	is_ro := (info.dw_file_attributes & file_attribute_readonly) != 0
	size := (i64(info.n_file_size_high) << 32) | i64(info.n_file_size_low)
	mod_ms := win_filetime_to_unix_ms(info.ft_write_low, info.ft_write_high)
	return FileStat{
		size:        size
		is_dir:      is_dir && !is_link
		is_file:     !is_dir && !is_link
		is_link:     is_link
		modified_at: mod_ms / 1000
		modified_ms: mod_ms
		mode:        if is_ro { u32(0o444) } else { u32(0o644) }
	}
}

fn platform_handle_truncate(mut h FileHandle, size u64) ! {
	if size > u64(0x7fff_ffff_ffff_ffff) {
		return error('vulpi.plugins.fs: truncate size out of range')
	}
	mut cur := i64(0)
	_ = C.vulpi_win_seek(h.win_h, 0, win_file_current, &cur)
	mut target := i64(0)
	if C.vulpi_win_seek(h.win_h, i64(size), win_file_begin, &target) == 0 {
		return error('vulpi.plugins.fs: SetFilePointerEx failed during truncate (win32 error ${C.GetLastError()})')
	}
	if C.SetEndOfFile(h.win_h) == 0 {
		return error('vulpi.plugins.fs: SetEndOfFile failed (win32 error ${C.GetLastError()})')
	}
	mut restore := i64(0)
	_ = C.vulpi_win_seek(h.win_h, cur, win_file_begin, &restore)
}

fn platform_handle_sync(mut h FileHandle) ! {
	if !C.FlushFileBuffers(h.win_h) {
		return error('vulpi.plugins.fs: FlushFileBuffers failed (win32 error ${C.GetLastError()})')
	}
}

fn platform_handle_close(mut h FileHandle) ! {
	if !win_is_invalid_handle(h.win_h) {
		C.CloseHandle(h.win_h)
		h.win_h = unsafe { nil }
	}
}
