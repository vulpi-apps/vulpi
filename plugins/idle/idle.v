// Module vulpi.plugins.idle queries OS user input idle time (`idle.user_idle_ms`)
// across macOS (`CGEventSourceSecondsSinceLastEventType`), Linux (X11 SYNC
// IDLETIME / MIT-SCREEN-SAVER, Wayland `ext-idle-notifier-v1`, GNOME Mutter
// IdleMonitor, and unit-aware FreeDesktop ScreenSaver), and Windows
// (`GetLastInputInfo`).
module idle

// IdleQueryFn queries the OS user idle duration in milliseconds, returning `none`
// when unavailable (e.g. headless CI sessions).
pub type IdleQueryFn = fn () ?u64

// IdleProbeResult describes the outcome of probing OS user idle time, including
// which backend answered (`source`) or why no backend succeeded (`reason`).
pub struct IdleProbeResult {
pub:
	// idle_ms is the user idle duration in milliseconds when available.
	idle_ms ?u64
	// source identifies the platform backend that produced `idle_ms` (e.g. `x11_sync`, `wayland_ext_idle`).
	source string
	// reason explains why idle time is unavailable when `idle_ms` is `none`.
	reason string
}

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

// probe_user_idle queries the host idle time and returns both the value (if
// available) and a diagnostic source or unavailability reason.
pub fn probe_user_idle() IdleProbeResult {
	return platform_probe_user_idle()
}

// last_unavailable_reason returns the most recent unavailability diagnostic
// recorded by the platform idle probe, or `''` if the last probe succeeded.
pub fn last_unavailable_reason() string {
	return platform_last_unavailable_reason()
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

// probe_user_idle probes idle time using `d.query` when customized or the
// platform probe with full diagnostics when using the default query.
pub fn (d IdleDetector) probe_user_idle() IdleProbeResult {
	if voidptr(d.query) == voidptr(platform_user_idle_ms) {
		return platform_probe_user_idle()
	}
	if ms := d.query() {
		return IdleProbeResult{
			idle_ms: ms
			source:  'custom'
		}
	}
	return IdleProbeResult{
		reason: 'custom idle query returned none'
	}
}

// user_idle_json formats `user_idle_ms` for the Track E wire contract (`"1234"` or `"null"`).
pub fn (d IdleDetector) user_idle_json() string {
	if ms := d.user_idle_ms() {
		return ms.str()
	}
	return 'null'
}
