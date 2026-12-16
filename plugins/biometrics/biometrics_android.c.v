// Android JNI BiometricPrompt FFI for `vulpi.plugins.biometrics`.
module biometrics

$if android {
	#include "@VMODROOT/biometrics/biometrics_android.h"

	fn C.vulpi_biometrics_android_available() int
	fn C.vulpi_biometrics_android_authenticate(reason &char, allow_device_credential int) int
}
