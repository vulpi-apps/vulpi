module http

$if windows {
	#flag windows -lcrypt32 -lwinhttp
	#include "@VMODROOT/http/tls_roots_windows.h"

	fn C.vulpi_http_windows_system_proxy() &char

	$if use_openssl ? {
		fn C.vulpi_http_windows_export_roots_pem(out_len &i32) &char

		fn windows_export_system_roots_pem() string {
			mut len := i32(0)
			ptr := unsafe { C.vulpi_http_windows_export_roots_pem(&len) }
			if isnil(ptr) || len <= 0 {
				if !isnil(ptr) {
					unsafe { C.free(ptr) }
				}
				return ''
			}
			defer {
				unsafe { C.free(ptr) }
			}
			return unsafe { ptr.vstring_with_len(int(len)) }.clone()
		}
	}

	fn windows_query_system_proxy() string {
		ptr := unsafe { C.vulpi_http_windows_system_proxy() }
		if isnil(ptr) {
			return ''
		}
		defer {
			unsafe { C.free(ptr) }
		}
		return unsafe { cstring_to_vstring(ptr) }.clone()
	}
}
