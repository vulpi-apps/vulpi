module webview

import vulpi.capabilities

fn allow_cap(command string, origin string) capabilities.Capability {
	return capabilities.Capability{
		window:  'main'
		command: command
		scopes:  [origin]
	}
}

fn test_permission_command_names() {
	assert PermissionKind.camera.command() == 'webview.permission.camera'
	assert PermissionKind.geolocation.command() == 'webview.permission.geolocation'
	assert PermissionKind.unknown.command() == ''
}

fn test_permission_denied_by_default() {
	perms := capabilities.new_permission_set()
	assert !decide_permission(perms, 'main', .geolocation, 'https://example.com')
	assert !decide_permission(perms, 'main', .camera, 'https://example.com')
}

fn test_permission_granted_per_kind_and_origin() {
	mut perms := capabilities.new_permission_set()
	perms.grant(allow_cap('webview.permission.camera', 'https://example.com'))
	assert decide_permission(perms, 'main', .camera, 'https://example.com')
	assert !decide_permission(perms, 'main', .microphone, 'https://example.com')
	assert !decide_permission(perms, 'main', .camera, 'https://other.example.com')
	assert !decide_permission(perms, 'other', .camera, 'https://example.com')
}

fn test_permission_blanket_wildcard_never_grants() {
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  '*'
		command: '*'
		scopes:  ['*']
	})
	assert !decide_permission(perms, 'main', .camera, 'https://example.com')
	assert !decide_permission(perms, 'main', .geolocation, 'https://example.com')
}

fn test_permission_deny_overrides_allow() {
	mut perms := capabilities.new_permission_set()
	perms.grant(allow_cap('webview.permission.camera', 'https://example.com'))
	perms.revoke(allow_cap('webview.permission.camera', 'https://example.com'))
	assert !decide_permission(perms, 'main', .camera, 'https://example.com')
}

fn test_permission_expired_grant_is_denied() {
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: 'webview.permission.camera'
		scopes:  ['https://example.com']
		expires: 100
	})
	assert decide_permission_at(perms, 'main', .camera, 'https://example.com', 99)
	assert !decide_permission_at(perms, 'main', .camera, 'https://example.com', 100)
}

fn test_permission_empty_origin_and_unknown_kind_denied() {
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: 'webview.permission.camera'
	})
	assert !decide_permission(perms, 'main', .camera, '')
	assert !decide_permission(perms, 'main', .unknown, 'https://example.com')
}

fn test_permission_request_requires_every_kind() {
	mut perms := capabilities.new_permission_set()
	perms.grant(allow_cap('webview.permission.camera', 'https://example.com'))
	kinds := [PermissionKind.camera, PermissionKind.microphone]
	denied := decide_permission_request(perms, 'main', kinds, 'https://example.com/app')
	assert !denied.allowed
	assert denied.origin == 'https://example.com'
	assert denied.reason.contains('microphone')
	perms.grant(allow_cap('webview.permission.microphone', 'https://example.com'))
	granted := decide_permission_request(perms, 'main', kinds, 'https://example.com/app')
	assert granted.allowed
}

fn test_permission_request_rejects_empty_kinds_and_bad_uri() {
	mut perms := capabilities.new_permission_set()
	perms.grant(allow_cap('webview.permission.camera', 'https://example.com'))
	assert !decide_permission_request(perms, 'main', [], 'https://example.com').allowed
	assert !decide_permission_request(perms, 'main', [PermissionKind.camera], '').allowed
	assert !decide_permission_request(perms, 'main', [PermissionKind.camera], 'data:text/html,x').allowed
	assert !decide_permission_request(perms, 'main', [PermissionKind.camera],
		'https://user:pw@example.com/').allowed
}

fn test_permission_kinds_from_native_code() {
	assert permission_kinds_from_native_code(1) == [PermissionKind.geolocation]
	assert permission_kinds_from_native_code(2) == [PermissionKind.notifications]
	assert permission_kinds_from_native_code(3) == [PermissionKind.pointer_lock]
	assert permission_kinds_from_native_code(4) == [PermissionKind.device_info]
	assert permission_kinds_from_native_code(5) == [PermissionKind.media_key_system]
	assert permission_kinds_from_native_code(6) == [
		PermissionKind.website_data_access,
	]
	assert permission_kinds_from_native_code(101) == [PermissionKind.microphone]
	assert permission_kinds_from_native_code(103) == [PermissionKind.microphone, .camera]
	assert permission_kinds_from_native_code(104) == [PermissionKind.screen_capture]
	assert permission_kinds_from_native_code(0) == [PermissionKind.unknown]
	assert permission_kinds_from_native_code(100) == [PermissionKind.unknown]
	assert permission_kinds_from_native_code(999) == [PermissionKind.unknown]
	assert permission_kinds_from_native_code(-1) == [PermissionKind.unknown]
}

fn test_unknown_native_request_is_denied_even_with_grants() {
	mut perms := capabilities.new_permission_set()
	perms.grant(allow_cap('webview.permission.camera', 'https://example.com'))
	kinds := permission_kinds_from_native_code(0)
	assert !decide_permission_request(perms, 'main', kinds, 'https://example.com').allowed
}

fn test_native_permission_shim_denies_nil_request() {
	$if linux {
		unsafe {
			assert C.vulpi_gtk_permission_kind(nil) == 0
			// A nil request must be a safe no-op for both answers.
			C.vulpi_gtk_permission_respond(nil, 0)
			C.vulpi_gtk_permission_respond(nil, 1)
		}
	}
}

fn test_os_permission_bridge_enforces_capability_before_native_probe() {
	mut perms := capabilities.new_permission_set()
	mut probe_called := false
	mut probe_ref := &probe_called
	deny_probe := fn [mut probe_ref] (_kind PermissionKind, _ask bool) PermissionState {
		unsafe {
			*probe_ref = true
		}
		return .granted
	}
	// Denied capability must return .denied WITHOUT invoking native probe.
	denied := evaluate_os_permission(perms, 'main', .camera, 'vulpi://app', true, deny_probe)
	assert denied.state == .denied
	assert !denied.granted
	assert !probe_called
	assert denied.reason.contains('webview.permission.camera')

	// Blanket wildcard command:'*' must never enable camera/photos/biometrics.
	perms.grant(capabilities.Capability{
		window:  '*'
		command: '*'
		scopes:  ['*']
	})
	wildcard_denied := evaluate_os_permission(perms, 'main', .photos, 'vulpi://app',
		false, deny_probe)
	assert wildcard_denied.state == .denied
	assert !probe_called

	// Explicit grant invokes native probe and maps state cleanly.
	perms.grant(allow_cap('webview.permission.camera', 'vulpi://app'))
	granted := evaluate_os_permission(perms, 'main', .camera, 'vulpi://app', false,
		deny_probe)
	assert probe_called
	assert granted.state == .granted
	assert granted.granted
	assert !granted.can_ask_again

	// Prompt state sets can_ask_again=true.
	prompt_probe := fn (_kind PermissionKind, _ask bool) PermissionState {
		return .prompt
	}
	prompted := evaluate_os_permission(perms, 'main', .camera, 'vulpi://app', false,
		prompt_probe)
	assert prompted.state == .prompt
	assert !prompted.granted
	assert prompted.can_ask_again

	// Desktop runtime check_os_permission returns .unsupported when capability is allowed.
	$if !android && !ios {
		st := check_os_permission(perms, 'main', .camera, 'vulpi://app')
		assert st.state == .unsupported
		assert !st.granted
	}
}
