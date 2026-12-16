// Android JNI BatteryManager/PowerManager FFI for `vulpi.plugins.power`.
module power

$if android {
	#include "@VMODROOT/power/power_android.h"

	fn C.vulpi_power_android_query(pct_out &int, charging_out &int, low_power_out &int) int
}
