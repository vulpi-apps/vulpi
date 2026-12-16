// Android system-property and Activity directory FFI for `vulpi.plugins.osinfo`.
module osinfo

$if android {
	#include "@VMODROOT/osinfo/osinfo_android.h"

	fn C.vulpi_osinfo_android_props(os_ver &u8, os_ver_cap int, model &u8, model_cap int, mfr &u8, mfr_cap int)
	fn C.vulpi_osinfo_android_dirs(files_out &u8, files_cap int, cache_out &u8, cache_cap int) int
}
