module webview

import os

// verify_file_identity checks that `path` is a regular, non-link file. The
// portable stat API reports no stable file id on Windows (`inode` is `0`), so
// the identity is only compared when the registered value is non-zero.
fn verify_file_identity(path string, dev u64, inode u64) ! {
	if os.is_link(path) {
		return error('webview.asset: target is a link')
	}
	info := os.stat(path) or { return error('webview.asset: cannot stat target') }
	if info.get_filetype() != .regular {
		return error('webview.asset: target is not a regular file')
	}
	if inode != 0 && (info.inode != inode || info.dev != dev) {
		return error('webview.asset: target identity changed since registration')
	}
}

struct ProtocolFdStat {
	size  u64
	dev   u64
	inode u64
}

fn stat_protocol_fd(fd int) !ProtocolFdStat {
	if fd < 0 {
		return error('webview.protocol: invalid file descriptor ${fd}')
	}
	return error('webview.protocol: descriptor streaming is unsupported on Windows')
}

fn open_protocol_fd_nofollow(path string) !int {
	if os.is_link(path) {
		return error('webview.asset: target is a link')
	}
	return error('webview.protocol: descriptor streaming is unsupported on Windows')
}

fn open_verified_protocol_fd(path string, dev u64, inode u64) !int {
	verify_file_identity(path, dev, inode)!
	return error('webview.protocol: descriptor streaming is unsupported on Windows')
}

fn close_protocol_fd(fd int) {
	if fd >= 0 {
		os.fd_close(fd)
	}
}
