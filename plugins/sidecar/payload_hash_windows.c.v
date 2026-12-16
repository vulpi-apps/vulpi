// Windows `FILE_FLAG_OPEN_REPARSE_POINT` + `GetFileInformationByHandle` file
// identity and handle-based SHA-256 helpers for `vulpi.plugins.sidecar`.
module sidecar

import crypto.sha256

$if windows {
	#include "@VMODROOT/sidecar/payload_hash_windows_native.h"

	@[typedef]
	struct C.VulpiSidecarWinFileStat {
	mut:
		dev      u64
		inode    u64
		size     u64
		mtime_ns i64
		ctime_ns i64
		is_reg   int
	}

	fn C.vulpi_sidecar_win_open_nofollow(path &u16, out &C.VulpiSidecarWinFileStat) voidptr
	fn C.vulpi_sidecar_win_read_file(h voidptr, buf voidptr, len u32) i64
	fn C.vulpi_sidecar_win_close_file(h voidptr)

	fn verify_file_sha256_platform(path string, expected string) ! {
		mut st := C.VulpiSidecarWinFileStat{}
		h := unsafe { C.vulpi_sidecar_win_open_nofollow(path.to_wide(), &st) }
		if h == unsafe { nil } {
			return error('sidecar: cannot open regular file without following reparse points: "${path}"')
		}
		defer { C.vulpi_sidecar_win_close_file(h) }
		ident := FileIdentity{
			dev:      st.dev
			inode:    st.inode
			size:     st.size
			mtime_ns: st.mtime_ns
			ctime_ns: st.ctime_ns
		}
		if verified_digest_cache_hit(path, ident, expected) {
			return
		}
		mut hasher := sha256.new()
		mut buf := []u8{len: 65536}
		for {
			n := C.vulpi_sidecar_win_read_file(h, voidptr(buf.data), u32(buf.len))
			if n < 0 {
				return error('sidecar: error reading file for SHA-256 check: "${path}"')
			}
			if n == 0 {
				break
			}
			hasher.write(buf[..int(n)])!
		}
		actual := hasher.sum([]u8{}).hex()
		if !constant_time_eq(actual, expected) {
			verified_digest_cache_delete(path)
			return error('sidecar: SHA-256 integrity verification failed for "${path}"')
		}
		verified_digest_cache_store(path, ident, expected)
	}
}
