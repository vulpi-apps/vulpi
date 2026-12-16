// Android JNI soft-keyboard FFI for `vulpi.plugins.keyboard`.
module keyboard

$if android {
	#include "@VMODROOT/keyboard/keyboard_android.h"

	fn C.vulpi_keyboard_android_set_callback(cb voidptr)
	fn C.vulpi_keyboard_android_show() int
	fn C.vulpi_keyboard_android_hide() int
	fn C.vulpi_keyboard_android_set_resize_mode(mode_code int) int
}

fn android_keyboard_event_cb(visible int, height_px int, duration_ms int) {
	dispatch_native_keyboard_event(KeyboardEvent{
		visible:     visible != 0
		height_px:   height_px
		duration_ms: duration_ms
	})
}
