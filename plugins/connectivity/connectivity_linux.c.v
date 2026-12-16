// Linux `net.interfaces()` and `/proc/net/route` enumeration for `vulpi.plugins.connectivity`.
module connectivity

import net
import os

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
	mut has_route := false
	if route_text := os.read_file('/proc/net/route') {
		has_route = parse_proc_net_route(route_text)
	}
	return -1, '', out, has_route, true
}
