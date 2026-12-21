// iOS and macOS APNs FFI (`UNUserNotificationCenter` + `UIApplicationDelegate`)
// for `vulpi.plugins.push`.
module push

$if ios {
	#flag ios -framework UserNotifications -framework UIKit -framework Foundation
	#include "@VMODROOT/push/push_ios.h"

	fn C.vulpi_push_ios_set_callbacks(token_cb voidptr, msg_cb voidptr)
	fn C.vulpi_push_ios_register(out_token &char, out_token_cap int) int
	fn C.vulpi_push_ios_unregister() int
	fn C.vulpi_push_ios_get_permission_state() int
	fn C.vulpi_push_ios_request_permission() int
} $else $if macos {
	#flag darwin -framework UserNotifications -framework Foundation
	#include "@VMODROOT/push/push_ios.h"

	fn C.vulpi_push_ios_set_callbacks(token_cb voidptr, msg_cb voidptr)
	fn C.vulpi_push_ios_register(out_token &char, out_token_cap int) int
	fn C.vulpi_push_ios_unregister() int
	fn C.vulpi_push_ios_get_permission_state() int
	fn C.vulpi_push_ios_request_permission() int
}

fn bind_ios_native_callbacks() {
	$if ios || macos {
		mut st := unsafe { g_push_state }
		st.mu.lock()
		if !st.native_bound {
			unsafe {
				C.vulpi_push_ios_set_callbacks(voidptr(ios_push_token_cb),
					voidptr(ios_push_msg_cb))
			}
			st.native_bound = true
		}
		st.mu.unlock()
	}
}

fn ios_push_token_cb(token &char) {
	tok := if token != unsafe { nil } { unsafe { cstring_to_vstring(token) } } else { '' }
	if tok != '' {
		dispatch_native_token_refresh(tok, tok, 'apns', '')
	}
}

fn ios_push_msg_cb(id &char, title &char, body &char, encrypted int, encoding &char, ciphertext &char, opened int) {
	msg_id := if id != unsafe { nil } { unsafe { cstring_to_vstring(id) } } else { '' }
	msg_title := if title != unsafe { nil } { unsafe { cstring_to_vstring(title) } } else { '' }
	msg_body := if body != unsafe { nil } { unsafe { cstring_to_vstring(body) } } else { '' }
	enc := if encoding != unsafe { nil } { unsafe { cstring_to_vstring(encoding) } } else { '' }
	ct := if ciphertext != unsafe { nil } { unsafe { cstring_to_vstring(ciphertext) } } else { '' }
	dispatch_native_push_message(msg_id, msg_title, msg_body, 'apns', encrypted != 0, enc, ct,
		opened != 0)
}
