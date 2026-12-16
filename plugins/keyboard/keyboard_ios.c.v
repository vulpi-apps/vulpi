// iOS UIKit keyboard FFI for `vulpi.plugins.keyboard`.
module keyboard

$if ios {
	#flag ios -framework UIKit -framework Foundation
	#include "@VMODROOT/keyboard/keyboard_ios.h"

	fn C.vulpi_keyboard_ios_set_callback(cb voidptr)
	fn C.vulpi_keyboard_ios_show() int
	fn C.vulpi_keyboard_ios_hide() int
	fn C.vulpi_keyboard_ios_set_resize_mode(mode_code int) int
}

fn ios_keyboard_event_cb(visible int, height_px int, duration_ms int) {
	dispatch_native_keyboard_event(KeyboardEvent{
		visible:     visible != 0
		height_px:   height_px
		duration_ms: duration_ms
	})
}
