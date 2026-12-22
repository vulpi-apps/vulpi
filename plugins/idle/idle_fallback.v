// Fallback idle probe for non-desktop platforms (Android, iOS, unknown).
module idle

$if !linux && !macos && !windows {
	fn platform_start_idle_monitor(_timeout_ms u32) {}

	// platform_user_idle_ms returns `none` on mobile/unsupported hosts where
	// desktop input idle counters are unavailable.
	fn platform_user_idle_ms() ?u64 {
		return none
	}
}
