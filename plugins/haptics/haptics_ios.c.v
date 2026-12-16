// iOS UIFeedbackGenerator FFI for `vulpi.plugins.haptics`.
module haptics

$if ios {
	#flag ios -framework UIKit
	#include "@VMODROOT/haptics/haptics_ios.h"

	fn C.vulpi_haptics_ios_trigger(kind int, duration_ms int) int
}
