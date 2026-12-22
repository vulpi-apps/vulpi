// Module vulpi.plugins.idle queries OS user input idle time (`idle.user_idle_ms`)
// across macOS (`CGEventSourceSecondsSinceLastEventType`), Linux (Wayland/GNOME
// DBus IdleMonitor + dynamic X11 MIT-SCREEN-SAVER), and Windows (`GetLastInputInfo`).
module idle

// IdleQueryFn queries the OS user idle duration in milliseconds, returning `none`
// when unavailable (e.g. headless CI sessions).
pub type IdleQueryFn = fn () ?u64

// IdleDetector inspects host user inactivity duration.
pub struct IdleDetector {
pub:
	// query performs the platform idle probe (injectable for tests).
	query IdleQueryFn = platform_user_idle_ms
}

// start eagerly initializes platform idle monitoring (such as the Wayland
// `ext_idle_notifier_v1` listener on Linux) so idle duration is tracked from
// application startup rather than lazily on the first query.
pub fn start() {
	platform_start_idle_monitor(1000)
}

// start_with_timeout eagerly initializes platform idle monitoring with an
// explicit probe threshold in milliseconds (clamped to >= 1 ms on Wayland).
pub fn start_with_timeout(timeout_ms u32) {
	eff := if timeout_ms == 0 { u32(1000) } else { timeout_ms }
	platform_start_idle_monitor(eff)
}

// new_idle_detector creates a default `IdleDetector`.
pub fn new_idle_detector() IdleDetector {
	return IdleDetector{}
}

// user_idle_ms returns milliseconds since the last user input event, or `none`
// when running in an unsupported or headless session.
pub fn user_idle_ms() ?u64 {
	return platform_user_idle_ms()
}

// user_idle_ms returns milliseconds since the last user input event via `d.query`.
pub fn (d IdleDetector) user_idle_ms() ?u64 {
	return d.query()
}

// user_idle_json formats `user_idle_ms` for the Track E wire contract (`"1234"` or `"null"`).
pub fn (d IdleDetector) user_idle_json() string {
	if ms := d.user_idle_ms() {
		return ms.str()
	}
	return 'null'
}
