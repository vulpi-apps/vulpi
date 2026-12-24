module idle

// test_idle_detector_and_wire_formatting verifies idle reporting and null fallback.
fn test_idle_detector_and_wire_formatting() {
	det_some := IdleDetector{
		query: fn () ?u64 {
			return u64(4250)
		}
	}
	assert det_some.user_idle_ms()? == 4250
	assert det_some.user_idle_json() == '4250'

	det_none := IdleDetector{
		query: fn () ?u64 {
			return none
		}
	}
	assert det_none.user_idle_ms() == none
	assert det_none.user_idle_json() == 'null'

	// Host probe must never crash even in headless CI containers.
	_ = user_idle_ms()
}

// test_xscreensaver_info_struct_layout verifies X11 XScreenSaverInfo matches the C ABI.
fn test_xscreensaver_info_struct_layout() {
	$if linux {
		assert sizeof(XScreenSaverInfo) == sizeof(voidptr) * 4 + sizeof(i32) * 2
		$if amd64 || arm64 || riscv64 || loongarch64 || ppc64le || s390x {
			assert sizeof(XScreenSaverInfo) == 40
			assert __offsetof(XScreenSaverInfo, state) == 8
			assert __offsetof(XScreenSaverInfo, kind) == 12
			assert __offsetof(XScreenSaverInfo, til_or_since) == 16
			assert __offsetof(XScreenSaverInfo, idle) == 24
			assert __offsetof(XScreenSaverInfo, event_mask) == 32
		}
	}
}

// test_idle_start_and_linux_wayland_logic verifies DESK-1: start() API,
// Wayland vs X11 session detection, and tracked timeout + elapsed idle calculation.
fn test_idle_start_and_linux_wayland_logic() {
	start()
	start_with_timeout(500)

	$if linux {
		assert is_wayland_session_env('wayland', '')
		assert is_wayland_session_env('Wayland', '')
		assert is_wayland_session_env('', 'wayland-0')
		assert !is_wayland_session_env('x11', '')
		assert !is_wayland_session_env('', '')

		assert compute_wayland_idle_ms(false, false, 0, 5000, 1000) == none
		assert compute_wayland_idle_ms(true, false, 0, 5000, 1000)? == 0
		assert compute_wayland_idle_ms(true, true, 4000, 6500, 1000)? == 3500
		assert compute_wayland_idle_ms(true, true, 5000, 4500, 1000)? == 1000
	}
}

// test_linux_sync_layout_screensaver_units_and_diagnostics verifies #248:
// XSync struct layout, unit classification for ScreenSaver owners,
// Wayland socket resolution without WAYLAND_SOCKET hijacking, and diagnostic reporting.
fn test_linux_sync_layout_screensaver_units_and_diagnostics() {
	res := probe_user_idle()
	if res.idle_ms == none {
		assert res.reason != '', 'unavailable idle probe must report a diagnostic reason'
	} else {
		assert res.source != '', 'available idle probe must report its source'
	}

	$if linux {
		// Verify XSyncValue and XSyncSystemCounter match C ABI layout.
		assert sizeof(XSyncValue) == 8
		assert sizeof(XSyncSystemCounter) == sizeof(voidptr) * 2 + 8
		$if amd64 || arm64 || riscv64 || loongarch64 || ppc64le || s390x {
			assert sizeof(XSyncSystemCounter) == 24
			assert __offsetof(XSyncSystemCounter, counter) == 8
			assert __offsetof(XSyncSystemCounter, resolution) == 16
		}

		// XSyncValue conversion (64-bit signed ms).
		assert xsync_value_to_ms(XSyncValue{ hi: 0, lo: 12345 })? == u64(12345)
		assert xsync_value_to_ms(XSyncValue{ hi: 1, lo: 5 })? == (u64(1) << 32) | u64(5)
		assert xsync_value_to_ms(XSyncValue{ hi: -1, lo: 0 }) == none

		// ScreenSaver unit classification: KDE uses ms, light-locker/xfce/mate/cinnamon use s, unknown is rejected.
		assert classify_screensaver_unit('ksmserver', '') == .milliseconds
		assert classify_screensaver_unit('kded6', 'XFCE') == .milliseconds
		assert classify_screensaver_unit('org_kde_powerdevil', '') == .milliseconds
		assert classify_screensaver_unit('light-locker', 'XFCE') == .seconds
		assert classify_screensaver_unit('xfce4-screensaver', '') == .seconds
		assert classify_screensaver_unit('mate-screensaver', '') == .seconds
		assert classify_screensaver_unit('custom-locker', '') == .unknown
		assert classify_screensaver_unit('', 'KDE') == .milliseconds
		assert classify_screensaver_unit('', 'XFCE') == .seconds
		assert classify_screensaver_unit('', '') == .unknown

		assert scale_screensaver_idle_value(5000, .milliseconds)? == u64(5000)
		assert scale_screensaver_idle_value(5, .seconds)? == u64(5000)
		assert scale_screensaver_idle_value(5, .unknown) == none

		// Wayland socket path resolution for direct connect_to_fd (preserves WAYLAND_SOCKET).
		assert resolve_wayland_socket_path('wayland-0', '/run/user/1000') == '/run/user/1000/wayland-0'
		assert resolve_wayland_socket_path('wayland-1', '/run/user/1000/') == '/run/user/1000/wayland-1'
		assert resolve_wayland_socket_path('/tmp/custom-wl', '') == '/tmp/custom-wl'
		assert resolve_wayland_socket_path('wayland-0', '') == ''
	}
}
