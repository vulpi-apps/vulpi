module webview

import os

#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

fn C.open(&char, i32, ...int) i32

fn C.fstat(fd i32, buf &C.stat) i32

fn C.pread(fd i32, buf voidptr, size uint, offset i64) int

// pread only needs the descriptor. Avoid setting up a stdio stream per slice.
fn open_protocol_fd(path string) !int {
	fd := C.open(&char(path.str), C.O_RDONLY | C.O_CLOEXEC)
	if fd < 0 {
		return os.error_posix()
	}
	return int(fd)
}

// Read at the requested offset without seeking through stdio's buffer.
fn read_protocol_at(fd int, data &u8, count int, start u64) !int {
	mut done := 0
	for done < count {
		n := unsafe { C.pread(i32(fd), data + done, uint(count - done), i64(start) + done) }
		if n < 0 {
			code := int(C.errno)
			if code == C.EINTR {
				continue
			}
			return error(os.posix_get_error_msg(code))
		}
		if n == 0 {
			break
		}
		done += int(n)
	}
	return done
}

// open_protocol_fd_nofollow opens `path` read-only and refuses to follow a
// symlink in the final path component (`O_NOFOLLOW`).
fn open_protocol_fd_nofollow(path string) !int {
	fd := C.open(&char(path.str), C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW)
	if fd < 0 {
		return os.error_posix()
	}
	return int(fd)
}

// verify_file_identity opens `path` without following symlinks and checks, on
// the descriptor it actually opened, that it is a regular file whose device and
// inode equal `dev` and `inode`. Fails closed on any mismatch or error.
fn verify_file_identity(path string, dev u64, inode u64) ! {
	fd := open_verified_protocol_fd(path, dev, inode)!
	os.fd_close(fd)
}

struct ProtocolFdStat {
	size  u64
	dev   u64
	inode u64
}

// stat_protocol_fd verifies `fd` refers to a regular file and returns its size,
// device, and inode without touching the filesystem path.
fn stat_protocol_fd(fd int) !ProtocolFdStat {
	if fd < 0 {
		return error('webview.protocol: invalid file descriptor ${fd}')
	}
	mut st := C.stat{}
	if C.fstat(i32(fd), &st) != 0 {
		return os.error_posix()
	}
	if (u32(st.st_mode) & u32(C.S_IFMT)) != u32(C.S_IFREG) {
		return error('webview.protocol: file descriptor is not a regular file')
	}
	return ProtocolFdStat{
		size:  u64(st.st_size)
		dev:   u64(st.st_dev)
		inode: u64(st.st_ino)
	}
}

// open_verified_protocol_fd opens `path` read-only with `O_NOFOLLOW | O_CLOEXEC`,
// verifies it is a regular file, and when `dev` or `inode` is non-zero checks
// that the opened descriptor matches the expected device and inode.
fn open_verified_protocol_fd(path string, dev u64, inode u64) !int {
	fd := open_protocol_fd_nofollow(path) or {
		return error('webview.asset: cannot open target without following links')
	}
	info := stat_protocol_fd(fd) or {
		os.fd_close(fd)
		return error('webview.asset: opened target is not a regular file')
	}
	if (dev != 0 || inode != 0) && (info.dev != dev || info.inode != inode) {
		os.fd_close(fd)
		return error('webview.asset: opened target identity changed since registration')
	}
	return fd
}

// close_protocol_fd closes `fd` when valid (`>= 0`).
fn close_protocol_fd(fd int) {
	if fd >= 0 {
		os.fd_close(fd)
	}
}
