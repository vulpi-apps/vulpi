// iOS LocalAuthentication (LAContext) FFI for `vulpi.plugins.biometrics`.
module biometrics

$if ios {
	#flag ios -framework LocalAuthentication -framework Foundation
	#include "@VMODROOT/biometrics/biometrics_ios.h"

	fn C.vulpi_biometrics_ios_available(biometry_type_out &int) int
	fn C.vulpi_biometrics_ios_authenticate(reason &char, allow_device_credential int) int
}
