// Android JNI haptics FFI for `vulpi.plugins.haptics`.
module haptics

$if android {
	#include "@VMODROOT/haptics/haptics_android.h"

	fn C.vulpi_haptics_android_trigger(kind int, duration_ms int) int
}
