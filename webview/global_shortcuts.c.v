module webview

$if linux {
	#pkgconfig gio-2.0
	#include "@VMODROOT/global_shortcuts_native.h"
} $else $if darwin {
	#flag darwin -framework Cocoa -framework Carbon
	#include "@VMODROOT/global_shortcuts_native.h"
} $else $if windows {
	#flag windows -luser32
	#include "@VMODROOT/global_shortcuts_native.h"
}

$if linux || darwin || windows {
	fn C.vulpi_shortcut_register(key &char, mask i32, id &char, description &char) voidptr
	fn C.vulpi_shortcut_register_ex(key &char, mask i32, id &char, description &char, cb voidptr, cb_ctx voidptr) voidptr
	fn C.vulpi_shortcut_state(handle voidptr) i32
	fn C.vulpi_shortcut_take(handle voidptr) i32
	fn C.vulpi_shortcut_close(handle voidptr)

	fn on_native_shortcut_event(user_data voidptr, raw_id &char, state_code i32) {
		id := if raw_id != unsafe { nil } {
			unsafe { cstring_to_vstring(raw_id) }
		} else {
			''
		}
		st := if state_code == 1 {
			ShortcutEventState.released
		} else {
			ShortcutEventState.pressed
		}
		dispatch_shortcut_callback(user_data, id, st)
	}

	fn native_shortcut_register(opts ShortcutOptions) !GlobalShortcut {
		handle := C.vulpi_shortcut_register(opts.key.str, i32(opts.modifier_mask()), opts.id.str,
			opts.description.str)
		if handle == unsafe { nil } {
			return BackendError{
				message: 'webview: global shortcut registration failed or unavailable'
			}
		}
		return GlobalShortcut{
			handle: handle
		}
	}

	fn native_shortcut_register_with_callback(opts ShortcutOptions, cb_slot voidptr) !GlobalShortcut {
		handle := C.vulpi_shortcut_register_ex(opts.key.str, i32(opts.modifier_mask()), opts.id.str,
			opts.description.str, voidptr(on_native_shortcut_event), cb_slot)
		if handle == unsafe { nil } {
			return BackendError{
				message: 'webview: global shortcut registration failed or unavailable'
			}
		}
		return GlobalShortcut{
			handle:  handle
			cb_slot: cb_slot
		}
	}

	fn native_shortcut_state(handle voidptr) ShortcutState {
		return match C.vulpi_shortcut_state(handle) {
			0 { ShortcutState.pending }
			1 { ShortcutState.registered }
			else { ShortcutState.failed }
		}
	}

	fn native_shortcut_take(handle voidptr) bool {
		return C.vulpi_shortcut_take(handle) == 1
	}

	fn native_shortcut_close(handle voidptr) {
		C.vulpi_shortcut_close(handle)
	}
}
