module webview

import os

#include <errno.h>
#include <unistd.h>

fn C.pread(fd i32, buf voidptr, size uint, offset i64) int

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
