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
