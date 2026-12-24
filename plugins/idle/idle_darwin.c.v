module idle

#include <CoreGraphics/CoreGraphics.h>
#flag darwin -framework CoreGraphics

fn C.CGEventSourceSecondsSinceLastEventType(stateID i32, eventType u32) f64

fn platform_start_idle_monitor(_timeout_ms u32) {}

fn platform_last_unavailable_reason() string {
	return ''
}

fn platform_probe_user_idle() IdleProbeResult {
	if ms := platform_user_idle_ms() {
		return IdleProbeResult{
			idle_ms: ms
			source:  'macos_coregraphics'
		}
	}
	return IdleProbeResult{
		reason: 'CoreGraphics CGEventSourceSecondsSinceLastEventType unavailable'
	}
}

// platform_user_idle_ms returns macOS combined-session user idle milliseconds.
fn platform_user_idle_ms() ?u64 {
	// kCGEventSourceStateCombinedSessionState = 0, kCGAnyInputEventType = ~0U
	secs := C.CGEventSourceSecondsSinceLastEventType(0, ~u32(0))
	if secs < 0.0 {
		return none
	}
	return u64(secs * 1000.0)
}
