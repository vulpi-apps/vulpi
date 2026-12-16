// Android JNI share sheet FFI for `vulpi.plugins.share`.
module share

$if android {
	#include "@VMODROOT/share/share_android.h"

	fn C.vulpi_share_android_can_share() int
	fn C.vulpi_share_android_invoke(title &char, text &char, url &char, files &&char, file_count int) int
}
