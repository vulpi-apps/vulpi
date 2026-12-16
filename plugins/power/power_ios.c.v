// iOS UIDevice / NSProcessInfo thermalState FFI for `vulpi.plugins.power`.
module power

$if ios {
	#flag ios -framework UIKit -framework Foundation
	#include "@VMODROOT/power/power_ios.h"

	fn C.vulpi_power_ios_query(pct_out &int, charging_out &int, has_bat_out &int, thermal_out &int)
}
