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
