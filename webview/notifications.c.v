module webview

$if linux {
	#pkgconfig gio-2.0
	#flag linux -ldl
	#include "@VMODROOT/notifications_native.h"
} $else $if darwin {
	#flag darwin -framework Cocoa -framework UserNotifications
	#include "@VMODROOT/notifications_darwin_shim.m"
} $else $if windows {
	#flag windows -lshell32 -luser32
	#include "@VMODROOT/notifications_native.h"
} $else $if android {
	#include "@VMODROOT/notifications_android.h"
} $else $if ios {
	#flag ios -framework UIKit -framework Foundation -framework UserNotifications
	#include "@VMODROOT/notifications_ios_shim.m"
}

$if linux || darwin || windows || android || ios {
	fn C.vulpi_notification_show(title &char, body &char) voidptr
	fn C.vulpi_notification_show_ex(id &char, title &char, body &char, action_label &char) voidptr
	fn C.vulpi_notification_show_with_app(id &char, title &char, body &char, action_label &char, app_name &char) voidptr
	fn C.vulpi_notification_show_rich(id &char, title &char, body &char, subtitle &char, action_label &char, app_name &char, sound &char, image &char, group &char, channel_id &char, action_type_id &char, silent i32, ongoing i32) voidptr
	fn C.vulpi_notification_close_id(id &char) i32
	fn C.vulpi_notification_set_activated_cb(cb voidptr)
	fn C.vulpi_notification_set_closed_cb(cb voidptr)
	fn C.vulpi_notification_set_state_cb(cb voidptr)
	fn C.vulpi_notification_set_reply_cb(cb voidptr)
	fn C.vulpi_notification_set_focus_window(win voidptr)
	fn C.vulpi_notification_set_app_name(app_name &char)
	fn C.vulpi_notification_get_app_name(buf &char, cap i32)
	fn C.vulpi_notification_state(handle voidptr) i32
	fn C.vulpi_notification_error(handle voidptr) &char
	fn C.vulpi_notification_close(handle voidptr)

	fn on_native_notification_activated(c_id &char, c_action &char, c_token &char, already_focused i32) {
		unsafe {
			id := if c_id != nil { c_id.vstring().clone() } else { '' }
			action := if c_action != nil { c_action.vstring().clone() } else { 'default' }
			token := if c_token != nil { c_token.vstring().clone() } else { '' }
			dispatch_notification_activated(NotificationActivatedEvent{
				id:               id
				action:           action
				activation_token: token
				already_focused:  already_focused != 0
			})
		}
	}

	fn on_native_notification_closed(c_id &char, reason u32) {
		unsafe {
			id := if c_id != nil { c_id.vstring().clone() } else { '' }
			dispatch_notification_closed(NotificationClosedEvent{
				id:     id
				reason: reason
			})
		}
	}

	fn on_native_notification_state(c_id &char, state_code i32, c_err &char) {
		unsafe {
			id := if c_id != nil { c_id.vstring().clone() } else { '' }
			err_msg := if c_err != nil { c_err.vstring().clone() } else { '' }
			state_name := if state_code == 1 { 'submitted' } else { 'failed' }
			dispatch_notification_state(NotificationStateEvent{
				id:            id
				state:         state_name
				error_message: err_msg
			})
		}
	}

	fn on_native_notification_reply(c_id &char, c_action &char, c_input &char) {
		unsafe {
			id := if c_id != nil { c_id.vstring().clone() } else { '' }
			action := if c_action != nil { c_action.vstring().clone() } else { 'reply' }
			input_val := if c_input != nil { c_input.vstring().clone() } else { '' }
			dispatch_notification_reply(NotificationReplyEvent{
				id:          id
				action:      action
				input_value: input_val
			})
		}
	}

	fn native_notification_set_focus_window(window_handle voidptr) {
		C.vulpi_notification_set_focus_window(window_handle)
	}

	fn native_notification_set_app_name(name string) {
		C.vulpi_notification_set_app_name(name.str)
	}

	fn native_notification_get_app_name() string {
		mut buf := []u8{len: 128}
		unsafe {
			C.vulpi_notification_get_app_name(&char(buf.data), i32(buf.len))
			return cstring_to_vstring(&char(buf.data)).clone()
		}
	}

	fn native_notification_show(opts NotificationOptions) !NotificationTicket {
		C.vulpi_notification_set_activated_cb(voidptr(on_native_notification_activated))
		C.vulpi_notification_set_closed_cb(voidptr(on_native_notification_closed))
		C.vulpi_notification_set_state_cb(voidptr(on_native_notification_state))
		C.vulpi_notification_set_reply_cb(voidptr(on_native_notification_reply))
		id := next_notification_id(opts.id)
		app := opts.app_name.trim_space()
		unsup := notification_unsupported_fields(opts, current_notification_platform())
		has_rich := opts.sound != '' || opts.image != '' || opts.group != '' || opts.silent
			|| opts.ongoing || opts.channel_id != '' || opts.subtitle != ''
			|| opts.action_type_id != ''
		handle := if has_rich {
			C.vulpi_notification_show_rich(id.str, opts.title.str, opts.body.str,
				opts.subtitle.str, opts.action_label.str, app.str, opts.sound.str,
				opts.image.str, opts.group.str, opts.channel_id.str, opts.action_type_id.str,
				if opts.silent { i32(1) } else { i32(0) },
				if opts.ongoing { i32(1) } else { i32(0) })
		} else {
			C.vulpi_notification_show_with_app(id.str, opts.title.str, opts.body.str,
				opts.action_label.str, app.str)
		}
		if handle == unsafe { nil } {
			return BackendError{
				message: 'webview: native notification submission failed'
			}
		}
		return NotificationTicket{
			handle:      handle
			id:          id
			unsupported: unsup
		}
	}

	fn native_notification_dismiss(id string) bool {
		return C.vulpi_notification_close_id(id.str) != 0
	}

	fn native_notification_state(handle voidptr) NotificationState {
		return match C.vulpi_notification_state(handle) {
			0 { NotificationState.pending }
			1 { NotificationState.submitted }
			else { NotificationState.failed }
		}
	}

	fn native_notification_error(handle voidptr) string {
		unsafe {
			c_msg := C.vulpi_notification_error(handle)
			if c_msg == nil {
				return ''
			}
			return c_msg.vstring().clone()
		}
	}

	fn native_notification_close(handle voidptr) {
		C.vulpi_notification_close(handle)
	}
}
