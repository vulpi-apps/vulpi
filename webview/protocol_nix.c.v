module webview

import os

#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

fn C.open(&char, i32, ...int) i32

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
