// Fallback idle probe for non-desktop platforms (Android, iOS, unknown).
module idle

$if !linux && !macos && !windows {
	fn platform_start_idle_monitor(_timeout_ms u32) {}

	fn platform_last_unavailable_reason() string {
		return 'desktop idle detection is unsupported on this platform'
	}

	fn platform_probe_user_idle() IdleProbeResult {
		return IdleProbeResult{
			reason: 'desktop idle detection is unsupported on this platform'
		}
	}

	// platform_user_idle_ms returns `none` on mobile/unsupported hosts where
	// desktop input idle counters are unavailable.
	fn platform_user_idle_ms() ?u64 {
		return none
	}
}
