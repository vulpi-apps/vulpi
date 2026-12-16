// iOS NWPathMonitor FFI for `vulpi.plugins.connectivity` (avoids vlib/net on -os ios).
module connectivity

$if ios {
	#flag ios -framework Network
	#include "@VMODROOT/connectivity/connectivity_ios.h"

	fn C.vulpi_connectivity_ios_query() int
}

fn host_connectivity_probe() (int, string, []NetworkInterface, bool, bool) {
	code := unsafe { C.vulpi_connectivity_ios_query() }
	transport := if code >= 0 { transport_name_from_code(code) } else { '' }
	return code, transport, []NetworkInterface{}, code > 0, false
}
