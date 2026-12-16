// Native OS runtime permission dispatch for Android and iOS (`vulpi.webview`).
module webview

// native_probe_os_permission queries or requests an OS runtime permission on mobile targets.
// On desktop targets it returns `.unsupported` without prompting.
fn native_probe_os_permission(kind PermissionKind, ask bool) PermissionState {
	code := permission_kind_code(kind)
	if code <= 0 {
		return .unsupported
	}
	$if android {
		raw := if ask {
			unsafe { C.vulpi_android_request_permission(code) }
		} else {
			unsafe { C.vulpi_android_check_permission(code) }
		}
		return permission_state_from_code(raw)
	} $else $if ios {
		raw := if ask {
			int(unsafe { C.vulpi_ios_request_permission(i64(code)) })
		} else {
			int(unsafe { C.vulpi_ios_check_permission(i64(code)) })
		}
		return permission_state_from_code(raw)
	} $else {
		_ = ask
		return .unsupported
	}
}
