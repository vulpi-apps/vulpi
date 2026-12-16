// Android JNI ConnectivityManager/NetworkCapabilities FFI for `vulpi.plugins.connectivity`.
module connectivity

import net

$if android {
	#include "@VMODROOT/connectivity/connectivity_android.h"

	fn C.vulpi_connectivity_android_query() int
}

fn host_connectivity_probe() (int, string, []NetworkInterface, bool, bool) {
	code := unsafe { C.vulpi_connectivity_android_query() }
	transport := if code >= 0 { transport_name_from_code(code) } else { '' }
	raw_ifaces := net.interfaces() or {
		return code, transport, []NetworkInterface{}, false, false
	}
	mut out := []NetworkInterface{cap: raw_ifaces.len}
	for iface in raw_ifaces {
		out << NetworkInterface{
			name:        iface.name
			addrs:       iface.addrs.clone()
			up:          iface.up
			is_loopback: is_loopback_interface(iface.name, iface.addrs)
		}
	}
	return code, transport, out, code > 0, true
}
