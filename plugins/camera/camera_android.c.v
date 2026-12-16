// Android JNI camera and barcode scanner FFI for `vulpi.plugins.camera`.
module camera

$if android {
	#include "@VMODROOT/camera/camera_android.h"

	fn C.vulpi_camera_android_capture(quality int, front int, max_w int, max_h int, out_path &char, path_cap int, out_w &int, out_h &int, out_size &i64) int
	fn C.vulpi_camera_android_pick(quality int, multiple int, limit int, out_paths &char, paths_cap int) int
	fn C.vulpi_camera_android_scan_barcode(formats_csv &char, timeout_ms int, front int, out_val &char, val_cap int, out_fmt &char, fmt_cap int) int
}
