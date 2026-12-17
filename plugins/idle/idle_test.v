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
