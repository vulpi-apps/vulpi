module connectivity

// test_info_enumerates_host_interfaces verifies OS interface metadata enumeration.
fn test_info_enumerates_host_interfaces() {
	got := info()
	assert got.status != .unknown
	assert got.interfaces.len >= 1
}

// test_parse_proc_net_route_and_classification covers online/offline classification.
fn test_parse_proc_net_route_and_classification() {
	route_up := 'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\neth0\t00000000\t0102A8C0\t0003\t0\t0\t100\t00000000\n'
	assert parse_proc_net_route(route_up)

	route_lo_only := 'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\nlo\t00000000\t00000000\t0001\t0\t0\t0\t00000000\n'
	assert !parse_proc_net_route(route_lo_only)

	loopback_only := [
		NetworkInterface{ name: 'lo', addrs: ['127.0.0.1'], up: true, is_loopback: true },
	]
	offline := classify_connectivity(loopback_only, false)
	assert offline.status == .offline
	assert !offline.online

	with_lan := [
		NetworkInterface{ name: 'lo', addrs: ['127.0.0.1'], up: true, is_loopback: true },
		NetworkInterface{ name: 'wlan0', addrs: ['192.168.1.42'], up: true, is_loopback: false },
	]
	online := classify_connectivity(with_lan, true)
	assert online.status == .online
	assert online.online
	assert online.has_default_route
	assert transport_name_from_code(0) == 'none'
	assert transport_name_from_code(1) == 'wifi'
	assert transport_name_from_code(2) == 'cellular'
	assert transport_name_from_code(3) == 'ethernet'
	assert transport_name_from_code(4) == 'other'
	assert transport_name_from_code(-1) == ''
}
