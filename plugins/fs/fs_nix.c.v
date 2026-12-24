// POSIX descriptor-relative (`openat` + `O_NOFOLLOW` + `readlinkat`)
// implementation for `vulpi.plugins.fs`, closing the check-then-open
// symlink TOCTOU race across Linux and macOS.
module fs

import os

#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/stat.h>
#include <dirent.h>
#include <errno.h>
#include "@VMODROOT/fs/fs_nix_native.h"

fn C.openat(dirfd i32, pathname &char, flags i32, ...int) i32
fn C.mkdirat(dirfd i32, pathname &char, mode u32) i32
fn C.unlinkat(dirfd i32, pathname &char, flags i32) i32
fn C.readlinkat(dirfd i32, pathname &char, buf &char, bufsiz uint) int
fn C.fstatat(dirfd i32, pathname &char, statbuf &C.stat, flags i32) i32
fn C.fstat(fd i32, statbuf &C.stat) i32
fn C.lstat(pathname &char, statbuf &C.stat) i32
fn C.stat(pathname &char, statbuf &C.stat) i32
fn C.fdopendir(fd i32) voidptr
fn C.dup(fd i32) i32
fn C.fsync(fd i32) i32
fn C.renameat(olddirfd i32, oldpath &char, newdirfd i32, newpath &char) i32
fn C.fchmod(fd i32, mode u32) i32
fn C.vulpi_fs_stat_mtime_ms(st &C.stat) i64
fn C.vulpi_fs_stat_ftype(st &C.stat) i32
fn C.vulpi_fs_clear_nonblock(fd i32) i32

fn non_regular_file_error(orig_path string, ftype i32) IError {
	kind, detail := match ftype {
		2 { 'directory', 'is a directory' }
		3 { 'fifo', 'is a named pipe (FIFO), not a regular file' }
		4 { 'socket', 'is a socket, not a regular file' }
		5 { 'char_device', 'is a character device, not a regular file' }
		6 { 'block_device', 'is a block device, not a regular file' }
		else { 'special', 'is not a regular file' }
	}
	return NonRegularFileError{
		path:      orig_path
		file_type: kind
		message:   'vulpi.plugins.fs: "${orig_path}" ${detail}'
	}
}

const max_symlink_hops = 40

// open_root_fd opens the resolved scope root directory with O_DIRECTORY.
fn open_root_fd(root string) !(i32, string) {
	if !os.exists(root) {
		return error('vulpi.plugins.fs: root does not exist: "${root}"')
	}
	resolved_root := normalised_for_compare(os.real_path(root))
	fd := C.open(&char(resolved_root.str), C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)
	if fd < 0 {
		return error('vulpi.plugins.fs: cannot open root "${root}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	return fd, resolved_root
}

// posix_readlink_at reads a symlink relative to `dir_fd`.
fn posix_readlink_at(dir_fd i32, name string) !string {
	mut buf := []u8{len: 4096}
	n := C.readlinkat(dir_fd, &char(name.str), &char(buf.data), uint(buf.len - 1))
	if n < 0 {
		return error('vulpi.plugins.fs: readlinkat failed for "${name}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	return buf[..int(n)].bytestr()
}

// normalize_abs_lexical collapses `.` and `..` segments in an absolute path.
fn normalize_abs_lexical(path string) string {
	mut stack := []string{}
	for seg in path.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		if seg == '..' {
			if stack.len > 0 {
				stack.pop()
			}
			continue
		}
		stack << seg
	}
	return '/' + stack.join('/')
}

// resolve_symlink_in_root resolves a symlink `target` encountered at
// `dir_parts` inside `resolved_root`. Returns the new root-relative
// path segments, or an error if the symlink escapes `resolved_root`.
fn resolve_symlink_in_root(resolved_root string, dir_parts []string, target string, orig_path string) ![]string {
	if target == '' {
		return error('vulpi.plugins.fs: empty symlink target in "${orig_path}"')
	}
	if target.starts_with('/') {
		norm_target := normalize_abs_lexical(target)
		canon := normalize_abs_lexical(resolved_existing(norm_target))
		if resolved_root == '/' {
			if canon == '/' {
				return []string{}
			}
			return canon.trim_left('/').split('/')
		}
		if canon == resolved_root {
			return []string{}
		}
		prefix := resolved_root + '/'
		if !canon.starts_with(prefix) {
			return error('vulpi.plugins.fs: symlink escape denied: "${orig_path}" resolves outside the root')
		}
		rel := canon[prefix.len..]
		if rel == '' {
			return []string{}
		}
		return rel.split('/')
	}
	mut stack := dir_parts.clone()
	for seg in target.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		if seg == '..' {
			if stack.len == 0 {
				return error('vulpi.plugins.fs: symlink escape denied: "${orig_path}" resolves outside the root')
			}
			stack.pop()
			continue
		}
		stack << seg
	}
	return stack
}

// open_parent_dir_fd traverses `parts[..parts.len-1]` from `root_fd`
// using `openat(..., O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)` and
// resolving any in-root symlinks via `readlinkat`.
fn open_parent_dir_fd(root_fd i32, resolved_root string, initial_parts []string, orig_path string, create_missing bool) !(i32, string, []string, bool) {
	mut parts := initial_parts.clone()
	mut hops := 0
	mut saw_link := false
	for {
		if parts.len == 0 {
			return error('vulpi.plugins.fs: symlink escape denied or resolves to root: "${orig_path}"')
		}
		mut cur_fd := C.dup(root_fd)
		if cur_fd < 0 {
			return error('vulpi.plugins.fs: dup failed: ${os.posix_get_error_msg(int(C.errno))}')
		}
		mut restarted := false
		for i := 0; i < parts.len - 1; i++ {
			seg := parts[i]
			mut next_fd := C.openat(cur_fd, &char(seg.str), C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
			if next_fd < 0 {
				mut err_no := int(C.errno)
				if create_missing && err_no == C.ENOENT {
					if C.mkdirat(cur_fd, &char(seg.str), 0o755) != 0 {
						mk_err := int(C.errno)
						if mk_err != C.EEXIST {
							C.close(cur_fd)
							return error('vulpi.plugins.fs: cannot create directory "${seg}": ${os.posix_get_error_msg(mk_err)}')
						}
					}
					next_fd = C.openat(cur_fd, &char(seg.str), C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
					if next_fd < 0 {
						err_no = int(C.errno)
					}
				}
				if next_fd < 0 && (err_no == C.ELOOP || err_no == C.ENOTDIR) {
					if target := posix_readlink_at(cur_fd, seg) {
						C.close(cur_fd)
						saw_link = true
						hops++
						if hops > max_symlink_hops {
							return error('vulpi.plugins.fs: too many symlink hops for "${orig_path}"')
						}
						dir_prefix := parts[..i].clone()
						mut next_parts := resolve_symlink_in_root(resolved_root, dir_prefix,
							target, orig_path)!
						next_parts << parts[i + 1..]
						parts = next_parts.clone()
						restarted = true
						break
					}
				}
				if next_fd < 0 {
					C.close(cur_fd)
					return error('vulpi.plugins.fs: cannot open "${orig_path}": ${os.posix_get_error_msg(err_no)}')
				}
			}
			C.close(cur_fd)
			cur_fd = next_fd
		}
		if restarted {
			continue
		}
		return cur_fd, parts[parts.len - 1], parts[..parts.len - 1].clone(), saw_link
	}
	return error('vulpi.plugins.fs: unreachable')
}

// nix_open_file_for_read opens a regular file inside `root` for reading with
// `O_NOFOLLOW | O_NONBLOCK`, verifies `S_ISREG` via `fstat` so FIFOs, sockets,
// devices, and directories fail immediately with `NonRegularFileError`, and
// clears `O_NONBLOCK` before returning the descriptor.
fn nix_open_file_for_read(root string, cleaned string, orig_path string) !i32 {
	if cleaned == '' {
		return non_regular_file_error(orig_path, 2)
	}
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	mut parts := cleaned.split('/')
	mut hops := 0
	for {
		parent_fd, leaf, parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root,
			parts, orig_path, false)!
		fd := C.openat(parent_fd, &char(leaf.str), C.O_RDONLY | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK)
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

// nix_open_file_for_write opens or creates a regular file inside `root` for
// writing with `O_NOFOLLOW | O_NONBLOCK`, rejecting FIFOs, sockets, devices,
// and directories before truncating and clearing `O_NONBLOCK`.
fn nix_open_file_for_write(root string, cleaned string, orig_path string) !i32 {
	os.mkdir_all(root)!
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	mut parts := cleaned.split('/')
	mut hops := 0
	for {
		parent_fd, leaf, parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root,
			parts, orig_path, true)!
		fd := C.openat(parent_fd, &char(leaf.str), C.O_WRONLY | C.O_CREAT | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK,
			0o644)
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
			if C.ftruncate(fd, 0) != 0 {
				err_no := int(C.errno)
				C.close(fd)
				return error('vulpi.plugins.fs: truncate failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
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
		return error('vulpi.plugins.fs: cannot open "${orig_path}" for write: ${os.posix_get_error_msg(err_no)}')
	}
	return error('vulpi.plugins.fs: unreachable')
}

// write_all_fd writes all bytes of `data` to `fd`.
fn write_all_fd(fd i32, data []u8, orig_path string) ! {
	mut offset := 0
	for offset < data.len {
		n := C.write(fd, unsafe { &u8(data.data) + offset }, uint(data.len - offset))
		if n < 0 {
			err_no := int(C.errno)
			if err_no == C.EINTR {
				continue
			}
			return error('vulpi.plugins.fs: write failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
		}
		if n == 0 {
			return error('vulpi.plugins.fs: short write for "${orig_path}"')
		}
		offset += int(n)
	}
}

// read_all_fd reads all bytes from `fd`.
fn read_all_fd(fd i32, orig_path string) ![]u8 {
	mut out := []u8{}
	mut buf := []u8{len: 16384}
	for {
		n := C.read(fd, buf.data, uint(buf.len))
		if n < 0 {
			err_no := int(C.errno)
			if err_no == C.EINTR {
				continue
			}
			return error('vulpi.plugins.fs: read failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
		}
		if n == 0 {
			break
		}
		out << buf[..int(n)]
	}
	return out
}

// platform_read_bytes reads a file descriptor-relatively on POSIX.
fn platform_read_bytes(root string, cleaned string, orig_path string) ![]u8 {
	fd := nix_open_file_for_read(root, cleaned, orig_path)!
	defer { C.close(fd) }
	return read_all_fd(fd, orig_path)
}

// platform_write_bytes writes bytes descriptor-relatively on POSIX using
// atomic `temp + fsync + renameat` with mode `0600`.
fn platform_write_bytes(root string, cleaned string, orig_path string, data []u8) ! {
	platform_write_bytes_atomic(root, cleaned, orig_path, data, 0o600)!
}

// nix_resolve_write_parent resolves the parent directory fd and final leaf name
// for writing `cleaned` inside `root_fd`, resolving in-root leaf symlinks safely.
fn nix_resolve_write_parent(root_fd i32, resolved_root string, cleaned string, orig_path string) !(i32, string) {
	mut parts := cleaned.split('/')
	mut hops := 0
	for {
		parent_fd, leaf, parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root,
			parts, orig_path, true)!
		mut st := C.stat{}
		if C.fstatat(parent_fd, &char(leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) == 0 {
			ftype := u32(st.st_mode) & u32(C.S_IFMT)
			if ftype == u32(C.S_IFLNK) {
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
			if ftype == u32(C.S_IFDIR) {
				C.close(parent_fd)
				return error('vulpi.plugins.fs: "${orig_path}" is a directory')
			}
		}
		return parent_fd, leaf
	}
	return error('vulpi.plugins.fs: unreachable')
}

// platform_write_bytes_atomic writes `data` via an exclusive temporary file,
// `fchmod(mode)`, `fsync`, and `renameat` inside `parent_fd`.
fn platform_write_bytes_atomic(root string, cleaned string, orig_path string, data []u8, mode u32) ! {
	if cleaned == '' {
		return error('vulpi.plugins.fs: cannot overwrite scope root')
	}
	os.mkdir_all(root)!
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	parent_fd, leaf := nix_resolve_write_parent(root_fd, resolved_root, cleaned, orig_path)!
	defer { C.close(parent_fd) }
	mut tmp_fd := i32(-1)
	mut tmp_name := ''
	pid := os.getpid()
	for attempt := 0; attempt < 32; attempt++ {
		candidate := '.vulpi.tmp.${pid}.${attempt}'
		fd := C.openat(parent_fd, &char(candidate.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC,
			int(mode))
		if fd >= 0 {
			tmp_fd = fd
			tmp_name = candidate
			break
		}
		if int(C.errno) != C.EEXIST {
			return error('vulpi.plugins.fs: cannot create temp file for "${orig_path}": ${os.posix_get_error_msg(int(C.errno))}')
		}
	}
	if tmp_fd < 0 {
		return error('vulpi.plugins.fs: exhausted temporary filenames for "${orig_path}"')
	}
	mut renamed := false
	defer {
		if tmp_fd >= 0 {
			C.close(tmp_fd)
		}
		if !renamed && tmp_name != '' {
			C.unlinkat(parent_fd, &char(tmp_name.str), 0)
		}
	}
	if C.fchmod(tmp_fd, mode) != 0 {
		return error('vulpi.plugins.fs: fchmod failed for "${orig_path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	write_all_fd(tmp_fd, data, orig_path)!
	if C.fsync(tmp_fd) != 0 && int(C.errno) != C.EINVAL {
		return error('vulpi.plugins.fs: fsync failed for "${orig_path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	C.close(tmp_fd)
	tmp_fd = -1
	if C.renameat(parent_fd, &char(tmp_name.str), parent_fd, &char(leaf.str)) != 0 {
		return error('vulpi.plugins.fs: atomic rename failed for "${orig_path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	renamed = true
	C.fsync(parent_fd)
}

// nix_open_dir_fd opens a directory inside `root` with `O_DIRECTORY | O_NOFOLLOW`.
fn nix_open_dir_fd(root string, cleaned string, orig_path string) !i32 {
	root_fd, resolved_root := open_root_fd(root)!
	if cleaned == '' {
		return root_fd
	}
	defer { C.close(root_fd) }
	mut parts := cleaned.split('/')
	mut hops := 0
	for {
		if parts.len == 0 {
			return C.dup(root_fd)
		}
		parent_fd, leaf, parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root,
			parts, orig_path, false)!
		fd := C.openat(parent_fd, &char(leaf.str), C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
		if fd >= 0 {
			C.close(parent_fd)
			return fd
		}
		err_no := int(C.errno)
		if err_no == C.ELOOP || err_no == C.ENOTDIR {
			if target := posix_readlink_at(parent_fd, leaf) {
				C.close(parent_fd)
				hops++
				if hops > max_symlink_hops {
					return error('vulpi.plugins.fs: too many symlink hops for "${orig_path}"')
				}
				parts = resolve_symlink_in_root(resolved_root, parent_parts, target, orig_path)!
				continue
			}
		}
		C.close(parent_fd)
		return error('vulpi.plugins.fs: cannot open directory "${orig_path}": ${os.posix_get_error_msg(err_no)}')
	}
	return error('vulpi.plugins.fs: unreachable')
}

// platform_list_dir lists directory entries descriptor-relatively on POSIX.
fn platform_list_dir(root string, cleaned string, orig_path string) ![]string {
	dir_fd := nix_open_dir_fd(root, cleaned, orig_path)!
	listing := C.fdopendir(dir_fd)
	if isnil(listing) {
		C.close(dir_fd)
		return error('vulpi.plugins.fs: fdopendir failed for "${orig_path}"')
	}
	defer { C.closedir(listing) }
	mut entries := []string{}
	for {
		ent := C.readdir(listing)
		if isnil(ent) {
			break
		}
		unsafe {
			name := &u8(&ent.d_name[0])
			if name[0] == 0 || (name[0] == `.` && name[1] == 0)
				|| (name[0] == `.` && name[1] == `.` && name[2] == 0) {
				continue
			}
			entries << tos(name, vstrlen(name)).clone()
		}
	}
	return entries
}

// platform_stat inspects an entry descriptor-relatively on POSIX.
fn platform_stat(root string, cleaned string, orig_path string) !FileStat {
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	mut st := C.stat{}
	if cleaned == '' {
		if C.fstat(root_fd, &st) != 0 {
			return error('vulpi.plugins.fs: stat failed for root: ${os.posix_get_error_msg(int(C.errno))}')
		}
		return stat_from_c(st, false)
	}
	mut parts := cleaned.split('/')
	mut hops := 0
	mut saw_link := false
	for {
		if parts.len == 0 {
			if C.fstat(root_fd, &st) != 0 {
				return error('vulpi.plugins.fs: stat failed for "${orig_path}"')
			}
			return stat_from_c(st, saw_link)
		}
		parent_fd, leaf, parent_parts, parent_saw_link := open_parent_dir_fd(root_fd,
			resolved_root, parts, orig_path, false)!
		if parent_saw_link {
			saw_link = true
		}
		if C.fstatat(parent_fd, &char(leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) != 0 {
			err_no := int(C.errno)
			C.close(parent_fd)
			return error('vulpi.plugins.fs: stat failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
		}
		mode := u32(st.st_mode)
		if (mode & u32(C.S_IFMT)) == u32(C.S_IFLNK) {
			saw_link = true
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
		C.close(parent_fd)
		return stat_from_c(st, saw_link)
	}
	return error('vulpi.plugins.fs: unreachable')
}

// platform_lstat inspects an entry descriptor-relatively on POSIX without
// following a symlink at the final component.
fn platform_lstat(root string, cleaned string, orig_path string) !FileStat {
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	mut st := C.stat{}
	if cleaned == '' {
		if C.fstat(root_fd, &st) != 0 {
			return error('vulpi.plugins.fs: lstat failed for root: ${os.posix_get_error_msg(int(C.errno))}')
		}
		return stat_from_c(st, false)
	}
	parts := cleaned.split('/')
	parent_fd, leaf, _, _ := open_parent_dir_fd(root_fd, resolved_root, parts, orig_path, false)!
	defer { C.close(parent_fd) }
	if C.fstatat(parent_fd, &char(leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) != 0 {
		err_no := int(C.errno)
		return error('vulpi.plugins.fs: lstat failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
	}
	return stat_from_c(st, false)
}

// platform_stat_path inspects an arbitrary filesystem path on POSIX (following symlinks).
fn platform_stat_path(path string) !FileStat {
	mut lst := C.stat{}
	mut is_lnk := false
	if C.lstat(&char(path.str), &lst) == 0 {
		is_lnk = (u32(lst.st_mode) & u32(C.S_IFMT)) == u32(C.S_IFLNK)
	}
	mut st := C.stat{}
	if C.stat(&char(path.str), &st) != 0 {
		return error('vulpi.plugins.fs: stat failed for "${path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	return stat_from_c(st, is_lnk)
}

// platform_lstat_path inspects an arbitrary filesystem path on POSIX without
// following a symlink at the final component.
fn platform_lstat_path(path string) !FileStat {
	mut st := C.stat{}
	if C.lstat(&char(path.str), &st) != 0 {
		return error('vulpi.plugins.fs: lstat failed for "${path}": ${os.posix_get_error_msg(int(C.errno))}')
	}
	return stat_from_c(st, false)
}

// stat_from_c converts a `C.stat` struct to `FileStat`.
fn stat_from_c(st C.stat, saw_link bool) FileStat {
	mode := u32(st.st_mode)
	ftype := mode & u32(C.S_IFMT)
	return FileStat{
		size:        i64(st.st_size)
		is_dir:      ftype == u32(C.S_IFDIR)
		is_file:     ftype == u32(C.S_IFREG)
		is_link:     saw_link || ftype == u32(C.S_IFLNK)
		modified_at: i64(st.st_mtime)
		modified_ms: C.vulpi_fs_stat_mtime_ms(&st)
		mode:        mode & 0o7777
	}
}

// platform_exists reports whether an entry exists safely inside `root`.
fn platform_exists(root string, cleaned string, orig_path string) bool {
	_ = platform_stat(root, cleaned, orig_path) or { return false }
	return true
}

// platform_mkdir creates directories descriptor-relatively on POSIX.
fn platform_mkdir(root string, cleaned string, orig_path string) ! {
	os.mkdir_all(root)!
	if cleaned == '' {
		return
	}
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	parts := cleaned.split('/')
	parent_fd, leaf, _, _ := open_parent_dir_fd(root_fd, resolved_root, parts, orig_path,
		true)!
	defer { C.close(parent_fd) }
	if C.mkdirat(parent_fd, &char(leaf.str), 0o755) != 0 {
		err_no := int(C.errno)
		if err_no != C.EEXIST {
			return error('vulpi.plugins.fs: mkdir "${orig_path}" failed: ${os.posix_get_error_msg(err_no)}')
		}
		// Ensure existing entry is a directory inside root (not an escaping symlink).
		mut st := C.stat{}
		if C.fstatat(parent_fd, &char(leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) != 0 {
			return error('vulpi.plugins.fs: mkdir "${orig_path}" failed: ${os.posix_get_error_msg(int(C.errno))}')
		}
		if (u32(st.st_mode) & u32(C.S_IFMT)) == u32(C.S_IFLNK) {
			target := posix_readlink_at(parent_fd, leaf)!
			_ = resolve_symlink_in_root(resolved_root, parts[..parts.len - 1], target,
				orig_path)!
		} else if (u32(st.st_mode) & u32(C.S_IFMT)) != u32(C.S_IFDIR) {
			return error('vulpi.plugins.fs: "${orig_path}" exists and is not a directory')
		}
	}
}

// platform_remove removes a file or empty directory descriptor-relatively.
fn platform_remove(root string, cleaned string, orig_path string) ! {
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	parts := cleaned.split('/')
	parent_fd, leaf, parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root, parts,
		orig_path, false)!
	defer { C.close(parent_fd) }
	mut st := C.stat{}
	if C.fstatat(parent_fd, &char(leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) != 0 {
		err_no := int(C.errno)
		return error('vulpi.plugins.fs: remove "${orig_path}" failed: ${os.posix_get_error_msg(err_no)}')
	}
	ftype := u32(st.st_mode) & u32(C.S_IFMT)
	if ftype == u32(C.S_IFLNK) {
		target := posix_readlink_at(parent_fd, leaf)!
		_ = resolve_symlink_in_root(resolved_root, parent_parts, target, orig_path)!
	}
	flags := if ftype == u32(C.S_IFDIR) { C.AT_REMOVEDIR } else { 0 }
	if C.unlinkat(parent_fd, &char(leaf.str), flags) != 0 {
		return error('vulpi.plugins.fs: remove "${orig_path}" failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
}

// platform_copy copies `src` to `dst` descriptor-to-descriptor on POSIX.
fn platform_copy(root string, src_clean string, src_orig string, dst_clean string, dst_orig string) ! {
	src_fd := nix_open_file_for_read(root, src_clean, src_orig)!
	defer { C.close(src_fd) }
	dst_fd := nix_open_file_for_write(root, dst_clean, dst_orig)!
	defer { C.close(dst_fd) }
	mut buf := []u8{len: 32768}
	for {
		n := C.read(src_fd, buf.data, uint(buf.len))
		if n < 0 {
			err_no := int(C.errno)
			if err_no == C.EINTR {
				continue
			}
			return error('vulpi.plugins.fs: copy read failed: ${os.posix_get_error_msg(err_no)}')
		}
		if n == 0 {
			break
		}
		write_all_fd(dst_fd, buf[..int(n)], dst_orig)!
	}
}

// platform_has_link_below checks whether any path segment under `root` along
// `cleaned` is a symbolic link using `fstatat(..., AT_SYMLINK_NOFOLLOW)`.
fn platform_has_link_below(root string, cleaned string, orig_path string) !bool {
	if cleaned == '' {
		return false
	}
	root_fd, _ := open_root_fd(root)!
	mut cur_fd := root_fd
	defer {
		if cur_fd >= 0 {
			C.close(cur_fd)
		}
	}
	parts := cleaned.split('/')
	for i, seg in parts {
		mut st := C.stat{}
		if C.fstatat(cur_fd, &char(seg.str), &st, C.AT_SYMLINK_NOFOLLOW) != 0 {
			err_no := int(C.errno)
			if err_no == C.ENOENT {
				return false
			}
			return error('vulpi.plugins.fs: link inspection failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
		}
		ftype := u32(st.st_mode) & u32(C.S_IFMT)
		if ftype == u32(C.S_IFLNK) {
			return true
		}
		if i < parts.len - 1 {
			if ftype != u32(C.S_IFDIR) {
				return false
			}
			next_fd := C.openat(cur_fd, &char(seg.str), C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
			if next_fd < 0 {
				err_no := int(C.errno)
				if err_no == C.ELOOP || err_no == C.ENOTDIR {
					return err_no == C.ELOOP
				}
				return error('vulpi.plugins.fs: link inspection open failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
			}
			C.close(cur_fd)
			cur_fd = next_fd
		}
	}
	return false
}

// platform_move moves/renames a file or directory descriptor-relatively on POSIX.
fn platform_move(root string, src_clean string, src_orig string, dst_clean string, dst_orig string) ! {
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	src_parts := src_clean.split('/')
	src_parent, src_leaf, src_parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root,
		src_parts, src_orig, false)!
	defer { C.close(src_parent) }
	mut st := C.stat{}
	if C.fstatat(src_parent, &char(src_leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) != 0 {
		return error('vulpi.plugins.fs: move source "${src_orig}" failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
	if (u32(st.st_mode) & u32(C.S_IFMT)) == u32(C.S_IFLNK) {
		target := posix_readlink_at(src_parent, src_leaf)!
		_ = resolve_symlink_in_root(resolved_root, src_parent_parts, target, src_orig)!
	}
	dst_parts := dst_clean.split('/')
	dst_parent, dst_leaf, _, _ := open_parent_dir_fd(root_fd, resolved_root, dst_parts,
		dst_orig, true)!
	defer { C.close(dst_parent) }
	if C.renameat(src_parent, &char(src_leaf.str), dst_parent, &char(dst_leaf.str)) != 0 {
		err_no := int(C.errno)
		if err_no == C.EXDEV {
			platform_copy(root, src_clean, src_orig, dst_clean, dst_orig)!
			platform_remove(root, src_clean, src_orig)!
			return
		}
		return error('vulpi.plugins.fs: move "${src_orig}" -> "${dst_orig}" failed: ${os.posix_get_error_msg(err_no)}')
	}
	C.fsync(dst_parent)
}

// platform_canonical_path resolves `cleaned` safely inside `root` and returns the
// canonical absolute filesystem path verified to remain inside `resolved_root`.
fn platform_canonical_path(root string, cleaned string, orig_path string) !string {
	root_fd, resolved_root := open_root_fd(root)!
	defer { C.close(root_fd) }
	if cleaned == '' {
		return resolved_root
	}
	mut parts := cleaned.split('/')
	mut hops := 0
	for {
		if parts.len == 0 {
			return resolved_root
		}
		parent_fd, leaf, parent_parts, _ := open_parent_dir_fd(root_fd, resolved_root,
			parts, orig_path, false)!
		mut st := C.stat{}
		if C.fstatat(parent_fd, &char(leaf.str), &st, C.AT_SYMLINK_NOFOLLOW) != 0 {
			err_no := int(C.errno)
			C.close(parent_fd)
			return error('vulpi.plugins.fs: canonical_path failed for "${orig_path}": ${os.posix_get_error_msg(err_no)}')
		}
		if (u32(st.st_mode) & u32(C.S_IFMT)) == u32(C.S_IFLNK) {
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
		C.close(parent_fd)
		joined := if resolved_root == '/' {
			'/' + parts.join('/')
		} else {
			resolved_root + '/' + parts.join('/')
		}
		canon := normalised_for_compare(os.real_path(joined))
		if canon != resolved_root && !canon.starts_with(resolved_root + '/') {
			return error('vulpi.plugins.fs: canonical_path escapes scope root: "${orig_path}"')
		}
		return canon
	}
	return error('vulpi.plugins.fs: unreachable')
}
