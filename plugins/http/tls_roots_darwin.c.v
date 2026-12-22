module http

$if macos && !ios {
	#flag macos -framework Security -framework CoreFoundation -framework SystemConfiguration
	#include "@VMODROOT/http/tls_roots_darwin.h"

	fn C.vulpi_http_darwin_export_roots_pem(out_len &i32) &char
	fn C.vulpi_http_darwin_system_proxy() &char

	fn darwin_export_system_roots_pem() string {
		mut len := i32(0)
		ptr := unsafe { C.vulpi_http_darwin_export_roots_pem(&len) }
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

	fn darwin_query_system_proxy() string {
		ptr := unsafe { C.vulpi_http_darwin_system_proxy() }
		if isnil(ptr) {
			return ''
		}
		defer {
			unsafe { C.free(ptr) }
		}
		return unsafe { cstring_to_vstring(ptr) }.clone()
	}
}
