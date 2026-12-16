// POSIX `O_NOFOLLOW` + `fstat` file identity and fd-based SHA-256 helpers for
// `vulpi.plugins.sidecar`.
module sidecar

import crypto.sha256

$if linux || macos {
	#include "@VMODROOT/sidecar/payload_hash_nix_native.h"

	@[typedef]
	struct C.VulpiSidecarFileStat {
	mut:
		dev      u64
		inode    u64
		size     u64
		mtime_ns i64
		ctime_ns i64
		is_reg   int
	}

	fn C.vulpi_sidecar_payload_open_nofollow(path &char, out &C.VulpiSidecarFileStat) int
	fn C.vulpi_sidecar_payload_read_fd(fd int, buf voidptr, len u64) i64
	fn C.vulpi_sidecar_payload_close_fd(fd int)

	fn verify_file_sha256_platform(path string, expected string) ! {
		mut st := C.VulpiSidecarFileStat{}
		fd := C.vulpi_sidecar_payload_open_nofollow(path.str, &st)
		if fd < 0 {
			return error('sidecar: cannot open regular file without following symlinks: "${path}"')
		}
		defer { C.vulpi_sidecar_payload_close_fd(fd) }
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
		mut h := sha256.new()
		mut buf := []u8{len: 65536}
		for {
			n := C.vulpi_sidecar_payload_read_fd(fd, voidptr(buf.data), u64(buf.len))
			if n < 0 {
				return error('sidecar: error reading file for SHA-256 check: "${path}"')
			}
			if n == 0 {
				break
			}
			h.write(buf[..int(n)])!
		}
		actual := h.sum([]u8{}).hex()
		if !constant_time_eq(actual, expected) {
			verified_digest_cache_delete(path)
			return error('sidecar: SHA-256 integrity verification failed for "${path}"')
		}
		verified_digest_cache_store(path, ident, expected)
	}
}
