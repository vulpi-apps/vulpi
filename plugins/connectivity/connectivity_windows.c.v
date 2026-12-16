// Windows `net.interfaces()` enumeration for `vulpi.plugins.connectivity`.
module connectivity

import net

fn host_connectivity_probe() (int, string, []NetworkInterface, bool, bool) {
	raw_ifaces := net.interfaces() or {
		return -1, '', []NetworkInterface{}, false, false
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
	return -1, '', out, false, true
}
