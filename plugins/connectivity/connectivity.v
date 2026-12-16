// Module vulpi.plugins.connectivity provides online/offline status
// and OS-safe local network interface metadata enumeration.
module connectivity

// OnlineStatus summarizes host network reachability based on interface
// state and default-route metadata.
pub enum OnlineStatus {
	offline
	online
	unknown
}

// NetworkInterface describes one OS network interface with its addresses.
pub struct NetworkInterface {
pub:
	// name is the OS interface name (for example `eth0`, `wlan0`, `lo`).
	name string
	// addrs holds assigned IPv4/IPv6 addresses for this interface.
	addrs []string
	// up reports whether the interface administrative/operational flag is up.
	up bool
	// is_loopback reports whether this interface is loopback-only.
	is_loopback bool
}

// ConnectivityInfo combines overall online status with enumerated interfaces.
pub struct ConnectivityInfo {
pub:
	// status is `.online`, `.offline`, or `.unknown`.
	status OnlineStatus
	// online is true when `status == .online`.
	online bool
	// has_default_route reports whether a non-loopback default route was detected.
	has_default_route bool
	// interfaces lists enumerated local network interfaces.
	interfaces []NetworkInterface
	// transport identifies the active mobile/host transport (`wifi`, `cellular`, `ethernet`, `other`, `none`, or empty).
	transport string
}

// online_status_name returns the canonical string label for `status`.
pub fn online_status_name(status OnlineStatus) string {
	return match status {
		.offline { 'offline' }
		.online { 'online' }
		.unknown { 'unknown' }
	}
}

// is_loopback_interface reports whether `name` and `addrs` represent a loopback interface.
pub fn is_loopback_interface(name string, addrs []string) bool {
	lower := name.trim_space().to_lower()
	if lower == 'lo' || lower.starts_with('lo0') || lower.contains('loopback') {
		return true
	}
	if addrs.len == 0 {
		return false
	}
	for addr in addrs {
		if !addr.starts_with('127.') && addr != '::1' {
			return false
		}
	}
	return true
}

// parse_proc_net_route inspects Linux `/proc/net/route` text for an active
// default route (`Destination == 00000000` and `Flags` up + gateway).
pub fn parse_proc_net_route(content string) bool {
	lines := content.split_into_lines()
	for idx, raw in lines {
		if idx == 0 {
			continue
		}
		mut cols := []string{}
		for tok in raw.split('\t') {
			t := tok.trim_space()
			if t != '' {
				cols << t
			}
		}
		if cols.len < 4 {
			cols = []string{}
			for tok in raw.split(' ') {
				t := tok.trim_space()
				if t != '' {
					cols << t
				}
			}
		}
		if cols.len >= 4 && cols[1] == '00000000' {
			iface := cols[0].to_lower()
			if iface != 'lo' && !iface.starts_with('lo') {
				flags := ('0x' + cols[3]).int()
				if (flags & 0x1) != 0 {
					return true
				}
			}
		}
	}
	return false
}

// classify_connectivity computes `ConnectivityInfo` from `ifaces` and `has_route`.
pub fn classify_connectivity(ifaces []NetworkInterface, has_route bool) ConnectivityInfo {
	mut has_non_loopback_up := false
	for iface in ifaces {
		if !iface.is_loopback && iface.up && iface.addrs.len > 0 {
			has_non_loopback_up = true
			break
		}
	}
	is_online := has_non_loopback_up || has_route
	status := if is_online { OnlineStatus.online } else { OnlineStatus.offline }
	return ConnectivityInfo{
		status:            status
		online:            is_online
		has_default_route: has_route || has_non_loopback_up
		interfaces:        ifaces
	}
}

// transport_name_from_code maps native mobile transport codes (`0=none`, `1=wifi`,
// `2=cellular`, `3=ethernet`, `4=other`) to canonical transport strings.
pub fn transport_name_from_code(code int) string {
	return match code {
		0 { 'none' }
		1 { 'wifi' }
		2 { 'cellular' }
		3 { 'ethernet' }
		4 { 'other' }
		else { '' }
	}
}

// info enumerates host network interfaces and derives online/offline state
// without opening raw sockets.
pub fn info() ConnectivityInfo {
	mobile_code, transport, out, has_route, have_ifaces := host_connectivity_probe()
	if !have_ifaces {
		if mobile_code > 0 {
			return ConnectivityInfo{
				status:            .online
				online:            true
				has_default_route: true
				transport:         transport
			}
		} else if mobile_code == 0 {
			return ConnectivityInfo{
				status:    .offline
				transport: 'none'
			}
		}
		return ConnectivityInfo{
			status: .unknown
		}
	}
	base := classify_connectivity(out, has_route)
	if mobile_code > 0 {
		return ConnectivityInfo{
			status:            .online
			online:            true
			has_default_route: true
			interfaces:        base.interfaces
			transport:         transport
		}
	} else if mobile_code == 0 {
		return ConnectivityInfo{
			status:            .offline
			online:            false
			has_default_route: false
			interfaces:        base.interfaces
			transport:         'none'
		}
	}
	return base
}
