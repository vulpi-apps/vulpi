// iOS UIKit / NSProcessInfo / sandbox directory FFI for `vulpi.plugins.osinfo`.
module osinfo

$if ios {
	#flag ios -framework UIKit -framework Foundation
	#include "@VMODROOT/osinfo/osinfo_ios.h"

	fn C.vulpi_osinfo_ios_props(os_ver &u8, os_ver_cap int, model &u8, model_cap int, mfr &u8, mfr_cap int)
	fn C.vulpi_osinfo_ios_memory(total_out &u64, avail_out &u64)
	fn C.vulpi_osinfo_ios_dirs(app_support_out &u8, app_support_cap int, caches_out &u8, caches_cap int, tmp_out &u8, tmp_cap int)
}
