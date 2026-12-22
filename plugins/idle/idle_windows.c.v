module idle

#include <windows.h>
#flag windows -luser32

@[typedef]
struct C.LASTINPUTINFO {
mut:
	cbSize u32
	dwTime u32
}

fn C.GetLastInputInfo(plii &C.LASTINPUTINFO) bool
fn C.GetTickCount() u32

fn platform_start_idle_monitor(_timeout_ms u32) {}

// platform_user_idle_ms returns Windows user idle milliseconds via `GetLastInputInfo`.
fn platform_user_idle_ms() ?u64 {
	mut lii := C.LASTINPUTINFO{
		cbSize: u32(sizeof(C.LASTINPUTINFO))
	}
	if !C.GetLastInputInfo(&lii) {
		return none
	}
	now_ticks := C.GetTickCount()
	// Unsigned 32-bit subtraction safely handles 49.7-day wraparound.
	elapsed := now_ticks - lii.dwTime
	return u64(elapsed)
}
