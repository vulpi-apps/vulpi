// POSIX implementation of append mode and scoped file handles (`#275`).
module fs

import os

fn C.lseek(fd i32, offset i64, whence i32) i64

// nix_open_handle_fd opens a regular file inside `root` descriptor-relatively
// with the requested `OpenOptions`, rejecting FIFOs/sockets/devices/directories
// and symlink escapes.
fn nix_open_handle_fd(root string, cleaned string, orig_path string, opts OpenOptions) !i32 {
	wants_write := opts.write || opts.append
	if wants_write && opts.create {
		os.mkdir_all(root)!
	}
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }

	mut flags := i32(C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK)
	if opts.read && wants_write {
		flags |= i32(C.O_RDWR)
	} else if wants_write {
		flags |= i32(C.O_WRONLY)
	} else {
		flags |= i32(C.O_RDONLY)
	}
	if opts.append {
		flags |= i32(C.O_APPEND)
	}
	if opts.create && wants_write {
		flags |= i32(C.O_CREAT)
	}

	mut parts := cleaned.split('/')
	mut hops := 0
	for {
		parent_fd, leaf, parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root,
			parts, orig_path, wants_write && opts.create)!
		fd := C.openat(parent_fd, &char(leaf.str), flags, 0o600)
		if fd >= 0 {
			C.close(parent_fd)
			mut st := C.stat{}
			if C.fstat(fd, &st) != 0 {
				err_no := int(C.errno)
				C.close(fd)
				return error('vulpi.plugins.fs: fstat failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
			}
			ft := C.vulpi_fs_stat_ftype(&st)
			if ft != 1 {
				C.close(fd)
				return non_regular_file_error(orig_path, ft)
			}
			if opts.truncate && wants_write {
				if C.ftruncate(fd, 0) != 0 {
					err_no := int(C.errno)
					C.close(fd)
					return error('vulpi.plugins.fs: truncate failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
				}
			}
			if C.vulpi_fs_clear_nonblock(fd) != 0 {
				err_no := int(C.errno)
				C.close(fd)
				return error('vulpi.plugins.fs: fcntl failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
			}
			return fd
		}
		err_no := int(C.errno)
		if err_no == C.ELOOP {
			target := posix_readlink_at(parent_fd, leaf) or {
				C.close(parent_fd)
				return err
			}
			C.close(parent_fd)
			hops++
			if hops > max_symlink_hops {
				return error('vulpi.plugins.fs: too many symlink hops for "${orig_path}"')
			}
			parts = resolve_symlink_in_root(resolved_root, parent_parts, target, orig_path)!
			continue
		}
		mut st := C.stat{}
		if C.fstatat(parent_fd, &char(leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) == 0 {
			ft := C.vulpi_fs_stat_ftype(&st)
			if ft != 1 && ft != 7 {
				C.close(parent_fd)
				return non_regular_file_error(orig_path, ft)
			}
		}
		C.close(parent_fd)
		return error('vulpi.plugins.fs: cannot open "${orig_path}": ${os.posix_get_error_msg(err_no)}')
	}
	return error('vulpi.plugins.fs: unreachable')
}

fn platform_append_bytes(root string, cleaned string, orig_path string, data []u8) ! {
	fd := nix_open_handle_fd(root, cleaned, orig_path, OpenOptions{
		read:   false
		write:  true
		append: true
		create: true
	})!
	defer { C.close(fd) }
	write_all_fd(fd, data, orig_path)!
}

fn platform_open_handle(root string, cleaned string, orig_path string, opts OpenOptions) !&FileHandle {
	fd := nix_open_handle_fd(root, cleaned, orig_path, opts)!
	return &FileHandle{
		path:     orig_path
		fd:       fd
		readable: opts.read
		writable: opts.write || opts.append
		append:   opts.append
		open:     true
	}
}

fn platform_handle_read(mut h FileHandle, max_bytes int) ![]u8 {
	mut buf := []u8{len: max_bytes}
	for {
		n := C.read(h.fd, buf.data, uint(max_bytes))
		if n < 0 {
			err_no := int(C.errno)
			if err_no == C.EINTR {
				continue
			}
			return error('vulpi.plugins.fs: handle read failed for "${h.path}": ${os.posix_get_error_msg(err_no)}')
		}
		return buf[..int(n)].clone()
	}
	return []u8{}
}

fn platform_handle_write(mut h FileHandle, data []u8) !int {
	if data.len == 0 {
		return 0
	}
	write_all_fd(h.fd, data, h.path)!
	return data.len
}

fn platform_handle_seek(mut h FileHandle, offset i64, whence SeekWhence) !i64 {
	c_whence := match whence {
		.start { i32(C.SEEK_SET) }
		.current { i32(C.SEEK_CUR) }
		.end { i32(C.SEEK_END) }
	}
	pos := C.lseek(h.fd, offset, c_whence)
	if pos < 0 {
		return error('vulpi.plugins.fs: handle seek failed for "${h.path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	return pos
}

fn platform_handle_stat(mut h FileHandle) !FileStat {
	mut st := C.stat{}
	if C.fstat(h.fd, &st) != 0 {
		return error('vulpi.plugins.fs: handle fstat failed for "${h.path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	ft := C.vulpi_fs_stat_ftype(&st)
	mod_ms := C.vulpi_fs_stat_mtime_ms(&st)
	return FileStat{
		size:        i64(st.st_size)
		is_dir:      ft == 2
		is_file:     ft == 1
		is_link:     ft == 7
		modified_at: mod_ms / 1000
		modified_ms: mod_ms
		mode:        u32(st.st_mode) & 0o7777
	}
}

fn platform_handle_truncate(mut h FileHandle, size u64) ! {
	if size > u64(0x7fff_ffff_ffff_ffff) {
		return error('vulpi.plugins.fs: truncate size out of range')
	}
	if C.ftruncate(h.fd, size) != 0 {
		return error('vulpi.plugins.fs: handle truncate failed for "${h.path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
}

fn platform_handle_sync(mut h FileHandle) ! {
	if C.fsync(h.fd) != 0 {
		return error('vulpi.plugins.fs: handle sync failed for "${h.path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
}

fn platform_handle_close(mut h FileHandle) ! {
	if h.fd >= 0 {
		rc := C.close(h.fd)
		h.fd = -1
		if rc != 0 {
			return error('vulpi.plugins.fs: handle close failed for "${h.path}": ${os.posix_get_error_msg(int(C.errno))}')
		}
	}
}
