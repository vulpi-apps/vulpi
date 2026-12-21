// Android JNI remote push FFI (UnifiedPush + optional FCM) for `vulpi.plugins.push`.
module push

$if android {
	#include "@VMODROOT/push/push_android.h"

	fn C.vulpi_push_android_set_callbacks(token_cb voidptr, msg_cb voidptr)
	fn C.vulpi_push_android_register(transport &char, distributor &char, vapid_key &char, out_ep &char, out_ep_cap int, out_dist &char, out_dist_cap int) int
	fn C.vulpi_push_android_unregister() int
	fn C.vulpi_push_android_get_permission_state() int
	fn C.vulpi_push_android_request_permission() int
}

fn bind_android_native_callbacks() {
	$if android {
		mut st := unsafe { g_push_state }
		st.mu.lock()
		if !st.native_bound {
			unsafe {
				C.vulpi_push_android_set_callbacks(voidptr(android_push_token_cb),
					voidptr(android_push_msg_cb))
			}
			st.native_bound = true
		}
		st.mu.unlock()
	}
}

fn android_push_token_cb(endpoint &char, token &char, transport &char, distributor &char) {
	ep := if endpoint != unsafe { nil } { unsafe { cstring_to_vstring(endpoint) } } else { '' }
	tok := if token != unsafe { nil } { unsafe { cstring_to_vstring(token) } } else { ep }
	tr := if transport != unsafe { nil } {
		unsafe { cstring_to_vstring(transport) }
	} else {
		'unifiedpush'
	}
	dist := if distributor != unsafe { nil } {
		unsafe { cstring_to_vstring(distributor) }
	} else {
		''
	}
	dispatch_native_token_refresh(ep, tok, tr, dist)
}

fn android_push_msg_cb(id &char, title &char, body &char, transport &char, encrypted int, encoding &char, ciphertext &char, opened int) {
	msg_id := if id != unsafe { nil } { unsafe { cstring_to_vstring(id) } } else { '' }
	msg_title := if title != unsafe { nil } { unsafe { cstring_to_vstring(title) } } else { '' }
	msg_body := if body != unsafe { nil } { unsafe { cstring_to_vstring(body) } } else { '' }
	tr := if transport != unsafe { nil } {
		unsafe { cstring_to_vstring(transport) }
	} else {
		'unifiedpush'
	}
	enc := if encoding != unsafe { nil } { unsafe { cstring_to_vstring(encoding) } } else { '' }
	ct := if ciphertext != unsafe { nil } { unsafe { cstring_to_vstring(ciphertext) } } else { '' }
	dispatch_native_push_message(msg_id, msg_title, msg_body, tr, encrypted != 0, enc, ct,
		opened != 0)
}
