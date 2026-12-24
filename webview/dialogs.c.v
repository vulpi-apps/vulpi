module webview

$if linux {
	#pkgconfig gtk+-3.0
	#include "@VMODROOT/dialogs_native.h"
} $else $if darwin {
	#flag darwin -framework Cocoa
	#include "@VMODROOT/dialogs_native.h"
} $else $if windows {
	#flag windows -lole32 -luuid -luser32 -lshell32
	#include "@VMODROOT/dialogs_native.h"
} $else $if android {
	#include "@VMODROOT/dialogs_android.h"
} $else $if ios {
	#flag ios -framework UIKit -framework Foundation -framework UniformTypeIdentifiers
	#include "@VMODROOT/dialogs_ios_shim.m"
}

$if linux || darwin || windows || android || ios {
	fn C.vulpi_dialog_pick(kind int, title &char, status &i32) &char
	fn C.vulpi_dialog_pick_ex(kind int, title &char, default_path &char, default_name &char, filters_spec &char, multiple int, confirm_overwrite int, status &i32) &char
	fn C.vulpi_dialog_free(text &char)
	fn C.vulpi_message_dialog(kind int, buttons int, title &char, message &char, ok_label &char, cancel_label &char, out_confirmed &i32) int

	fn native_pick_path(opts DialogOptions) !DialogResult {
		filter_spec := encode_dialog_filters(opts.filters)!
		mut status := i32(-1)
		unsafe {
			text := C.vulpi_dialog_pick_ex(int(opts.kind), opts.title.str, opts.default_path.str,
				opts.default_name.str, filter_spec.str, if opts.multiple { 1 } else { 0 },
				if opts.confirm_overwrite { 1 } else { 0 }, &status)
			if text != nil {
				defer { C.vulpi_dialog_free(text) }
				raw := text.vstring().clone()
				parts := raw.split('\x1e').filter(it != '')
				return DialogResult{
					path:  if parts.len > 0 { parts[0] } else { raw }
					paths: parts
				}
			}
		}
		if status == 0 {
			return DialogResult{
				cancelled: true
			}
		}
		return BackendError{
			message: 'webview: native file dialog failed'
		}
	}

	fn native_show_message_dialog(opts MessageDialogOptions) !MessageDialogResult {
		mut confirmed := i32(0)
		ok := C.vulpi_message_dialog(int(opts.kind), int(opts.buttons), opts.title.str,
			opts.message.str, opts.ok_label.str, opts.cancel_label.str, &confirmed)
		if ok == 0 {
			return BackendError{
				message: 'webview: native message dialog failed'
			}
		}
		is_confirmed := confirmed != 0
		btn := if opts.buttons == .ok {
			if opts.ok_label != '' { opts.ok_label } else { 'ok' }
		} else if opts.buttons == .yes_no {
			if is_confirmed {
				if opts.ok_label != '' { opts.ok_label } else { 'yes' }
			} else {
				if opts.cancel_label != '' { opts.cancel_label } else { 'no' }
			}
		} else {
			if is_confirmed {
				if opts.ok_label != '' { opts.ok_label } else { 'ok' }
			} else {
				if opts.cancel_label != '' { opts.cancel_label } else { 'cancel' }
			}
		}
		return MessageDialogResult{
			confirmed: is_confirmed
			button:    btn
		}
	}
}
