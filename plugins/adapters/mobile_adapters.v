// Mobile runtime permissions, haptics, share, and biometrics IPC adapters
// for `vulpi.plugins.adapters`.
module adapters

import json2
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.biometrics
import vulpi.plugins.haptics
import vulpi.plugins.hosts
import vulpi.plugins.share

// command_permissions_check is the capability and IPC command name for querying OS permission state.
pub const command_permissions_check = 'permissions.check'

// command_permissions_query is an alias IPC command for querying OS permission state.
pub const command_permissions_query = 'permissions.query'

// command_permissions_request is the capability and IPC command name for requesting OS permissions.
pub const command_permissions_request = 'permissions.request'

// command_haptics_impact is the capability and IPC command name for impact haptic feedback.
pub const command_haptics_impact = 'haptics.impact'

// command_haptics_notification is the capability and IPC command name for notification haptics.
pub const command_haptics_notification = 'haptics.notification'

// command_haptics_selection is the capability and IPC command name for selection haptics.
pub const command_haptics_selection = 'haptics.selection'

// command_haptics_vibrate is the capability and IPC command name for timed vibration.
pub const command_haptics_vibrate = 'haptics.vibrate'

// command_share_share is the capability and IPC command name for presenting a native share sheet.
pub const command_share_share = 'share.share'

// command_share_can_share is the capability and IPC command name for querying share-sheet availability.
pub const command_share_can_share = 'share.can_share'

// command_biometrics_is_available is the capability and IPC command name for biometric availability checks.
pub const command_biometrics_is_available = 'biometrics.is_available'

// command_biometrics_authenticate is the capability and IPC command name for native biometric authentication.
pub const command_biometrics_authenticate = 'biometrics.authenticate'

struct UnboundMobileHost {}

fn (mut h UnboundMobileHost) set_status_bar(_inp hosts.MobileStatusBarInput) ! {
	_ = h
	return error('vulpi.plugins.adapters: no MobileHost bound for window.set_status_bar')
}

fn (mut h UnboundMobileHost) check_os_permission(kind string) !hosts.MobilePermissionStatus {
	_ = h
	$if android {
		return hosts.MobilePermissionStatus{
			permission:    kind
			state:         'unsupported'
			granted:       false
			can_ask_again: false
			reason:        'mobile host not attached'
		}
	} $else $if ios {
		return hosts.MobilePermissionStatus{
			permission:    kind
			state:         'unsupported'
			granted:       false
			can_ask_again: false
			reason:        'mobile host not attached'
		}
	} $else {
		return hosts.MobilePermissionStatus{
			permission:    kind
			state:         'unsupported'
			granted:       false
			can_ask_again: false
			reason:        'runtime OS permission bridge is mobile-only'
		}
	}
}

fn (mut h UnboundMobileHost) request_os_permission(kind string) !hosts.MobilePermissionStatus {
	return h.check_os_permission(kind)
}

struct PermissionRequestInput {
	permission string
	kind       string
}

struct HapticsImpactInput {
	style string = 'medium'
}

struct HapticsNotificationInput {
	@type string = 'success'
}

struct HapticsVibrateInput {
	duration_ms int = 40
}

struct ShareInputPayload {
	title string
	text  string
	url   string
	files []string
}

struct BiometricsAuthInput {
	reason                  string
	allow_device_credential bool
}

// set_mobile_host attaches a runtime `hosts.MobileHost` to `a` (for
// `window.set_status_bar`, `permissions.*`).
pub fn (a Adapters) set_mobile_host(host hosts.MobileHost) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.mobile_host = host
}

fn (a Adapters) mobile_host() hosts.MobileHost {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.mobile_host
}

// register_mobile_plugins registers `permissions.*`, `haptics.*`, `share.*`, and `biometrics.*` commands.
pub fn register_mobile_plugins(mut router ipc.Router, a Adapters) {
	router.register(command_permissions_check, fn [a] (msg ipc.Message) !string {
		return a.handle_permissions_check(msg)!
	})
	router.register(command_permissions_query, fn [a] (msg ipc.Message) !string {
		return a.handle_permissions_query(msg)!
	})
	router.register(command_permissions_request, fn [a] (msg ipc.Message) !string {
		return a.handle_permissions_request(msg)!
	})
	router.register(command_haptics_impact, fn [a] (msg ipc.Message) !string {
		return a.handle_haptics_impact(msg)!
	})
	router.register(command_haptics_notification, fn [a] (msg ipc.Message) !string {
		return a.handle_haptics_notification(msg)!
	})
	router.register(command_haptics_selection, fn [a] (msg ipc.Message) !string {
		return a.handle_haptics_selection(msg)!
	})
	router.register(command_haptics_vibrate, fn [a] (msg ipc.Message) !string {
		return a.handle_haptics_vibrate(msg)!
	})
	router.register(command_share_can_share, fn [a] (msg ipc.Message) !string {
		return a.handle_share_can_share(msg)!
	})
	router.register(command_share_share, fn [a] (msg ipc.Message) !string {
		return a.handle_share_share(msg)!
	})
	router.register(command_biometrics_is_available, fn [a] (msg ipc.Message) !string {
		return a.handle_biometrics_is_available(msg)!
	})
	router.register(command_biometrics_authenticate, fn [a] (msg ipc.Message) !string {
		return a.handle_biometrics_authenticate(msg)!
	})
}

fn parse_permission_kind_arg(payload string) !string {
	trimmed := payload.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.adapters: permission name must not be empty')
	}
	mut raw := trimmed
	if trimmed.starts_with('{') {
		inp := json2.decode[PermissionRequestInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid permissions JSON: ${err.msg()}')
		}
		raw = if inp.permission.trim_space() != '' {
			inp.permission
		} else {
			inp.kind
		}
	}
	norm := raw.trim_space().to_lower()
	canonical := match norm {
		'camera' { 'camera' }
		'microphone', 'audio' { 'microphone' }
		'geolocation', 'location' { 'geolocation' }
		'notifications', 'notification' { 'notifications' }
		'photos', 'photo_library', 'media_library' { 'photos' }
		'biometrics', 'biometric' { 'biometrics' }
		else { '' }
	}
	if canonical == '' {
		return error('vulpi.plugins.adapters: unknown mobile permission "${raw}"')
	}
	return canonical
}

fn (a Adapters) check_webview_permission_cap(kind string) bool {
	if a.origin == '' {
		return false
	}
	cap_cmd := 'webview.permission.${kind}'
	explicit := capabilities.PermissionSet{
		allow: a.perms.allow.filter(it.command == cap_cmd)
		deny:  a.perms.deny
	}
	return explicit.check(cap_cmd, a.window, a.origin)
}

fn (a Adapters) evaluate_permission_command(cmd string, payload string, ask bool) !string {
	a.require_capability(cmd)!
	kind := parse_permission_kind_arg(payload)!
	if !a.check_webview_permission_cap(kind) {
		return json2.encode(hosts.MobilePermissionStatus{
			permission:    kind
			state:         'denied'
			granted:       false
			can_ask_again: false
			reason:        'denied by capability policy (webview.permission.${kind})'
		})
	}
	mut host := a.mobile_host()
	st := if ask {
		host.request_os_permission(kind)!
	} else {
		host.check_os_permission(kind)!
	}
	return json2.encode(st)
}

// handle_permissions_check handles `permissions.check`.
pub fn (a Adapters) handle_permissions_check(msg ipc.Message) !string {
	return a.evaluate_permission_command(command_permissions_check, msg.payload, false)
}

// handle_permissions_query handles `permissions.query`.
pub fn (a Adapters) handle_permissions_query(msg ipc.Message) !string {
	return a.evaluate_permission_command(command_permissions_query, msg.payload, false)
}

// handle_permissions_request handles `permissions.request`.
pub fn (a Adapters) handle_permissions_request(msg ipc.Message) !string {
	return a.evaluate_permission_command(command_permissions_request, msg.payload, true)
}

// handle_haptics_impact handles `haptics.impact`.
pub fn (a Adapters) handle_haptics_impact(msg ipc.Message) !string {
	a.require_capability(command_haptics_impact)!
	trimmed := msg.payload.trim_space()
	style_str := if trimmed == '' {
		'medium'
	} else if trimmed.starts_with('{') {
		inp := json2.decode[HapticsImpactInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid haptics.impact JSON: ${err.msg()}')
		}
		inp.style
	} else {
		trimmed
	}
	st := haptics.parse_impact_style(style_str)!
	haptics.impact(st)!
	return '{"ok":true}'
}

// handle_haptics_notification handles `haptics.notification`.
pub fn (a Adapters) handle_haptics_notification(msg ipc.Message) !string {
	a.require_capability(command_haptics_notification)!
	trimmed := msg.payload.trim_space()
	type_str := if trimmed == '' {
		'success'
	} else if trimmed.starts_with('{') {
		inp := json2.decode[HapticsNotificationInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid haptics.notification JSON: ${err.msg()}')
		}
		inp.@type
	} else {
		trimmed
	}
	nt := haptics.parse_notification_type(type_str)!
	haptics.notification(nt)!
	return '{"ok":true}'
}

// handle_haptics_selection handles `haptics.selection`.
pub fn (a Adapters) handle_haptics_selection(_msg ipc.Message) !string {
	a.require_capability(command_haptics_selection)!
	haptics.selection()!
	return '{"ok":true}'
}

// handle_haptics_vibrate handles `haptics.vibrate`.
pub fn (a Adapters) handle_haptics_vibrate(msg ipc.Message) !string {
	a.require_capability(command_haptics_vibrate)!
	trimmed := msg.payload.trim_space()
	dur := if trimmed == '' {
		40
	} else {
		inp := json2.decode[HapticsVibrateInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid haptics.vibrate JSON: ${err.msg()}')
		}
		inp.duration_ms
	}
	haptics.vibrate(dur)!
	return '{"ok":true}'
}

// handle_share_can_share handles `share.can_share`.
pub fn (a Adapters) handle_share_can_share(_msg ipc.Message) !string {
	a.require_capability(command_share_can_share)!
	return json2.encode({
		'supported': share.can_share()
	})
}

// handle_share_share handles `share.share`.
pub fn (a Adapters) handle_share_share(msg ipc.Message) !string {
	a.require_capability(command_share_share)!
	inp := json2.decode[ShareInputPayload](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid share.share JSON: ${err.msg()}')
	}
	res := share.share(share.ShareRequest{
		title: inp.title
		text:  inp.text
		url:   inp.url
		files: inp.files
	})!
	return json2.encode(res)
}

// handle_biometrics_is_available handles `biometrics.is_available`.
pub fn (a Adapters) handle_biometrics_is_available(_msg ipc.Message) !string {
	a.require_capability(command_biometrics_is_available)!
	return json2.encode(biometrics.is_available())
}

// handle_biometrics_authenticate handles `biometrics.authenticate`.
pub fn (a Adapters) handle_biometrics_authenticate(msg ipc.Message) !string {
	a.require_capability(command_biometrics_authenticate)!
	inp := json2.decode[BiometricsAuthInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid biometrics.authenticate JSON: ${err.msg()}')
	}
	res := biometrics.authenticate(biometrics.AuthRequest{
		reason:                  inp.reason
		allow_device_credential: inp.allow_device_credential
	})!
	return json2.encode(res)
}

// mobile_command_specs returns canonical `ipc.CommandSpec` descriptors for
// `permissions.*`, `haptics.*`, `share.*`, and `biometrics.*`.
pub fn mobile_command_specs() []ipc.CommandSpec {
	perm_fields := [
		ipc.FieldSpec{ name: 'permission', kind: .string_type },
		ipc.FieldSpec{ name: 'state', kind: .string_type },
		ipc.FieldSpec{ name: 'granted', kind: .bool_type },
		ipc.FieldSpec{ name: 'can_ask_again', kind: .bool_type },
		ipc.FieldSpec{ name: 'reason', kind: .string_type },
	]
	return [
		ipc.CommandSpec{
			command:        command_permissions_check
			description:    'Query capability and OS runtime authorization state for a mobile permission without prompting.'
			capability:     command_permissions_check
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'permission', kind: .string_type },
			]
			output_fields:  perm_fields
		},
		ipc.CommandSpec{
			command:        command_permissions_query
			description:    'Alias for permissions.check querying mobile permission authorization state.'
			capability:     command_permissions_query
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'permission', kind: .string_type },
			]
			output_fields:  perm_fields
		},
		ipc.CommandSpec{
			command:        command_permissions_request
			description:    'Enforce capability policy and request OS runtime authorization for a mobile permission.'
			capability:     command_permissions_request
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'permission', kind: .string_type },
			]
			output_fields:  perm_fields
		},
		ipc.CommandSpec{
			command:        command_haptics_impact
			description:    'Trigger a mobile impact haptic pulse (`light`, `medium`, `heavy`, `soft`, `rigid`).'
			capability:     command_haptics_impact
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'style', kind: .string_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_haptics_notification
			description:    'Trigger a mobile semantic notification haptic (`success`, `warning`, `error`).'
			capability:     command_haptics_notification
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'type', kind: .string_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_haptics_selection
			description:    'Trigger a subtle selection-change haptic tick.'
			capability:     command_haptics_selection
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_haptics_vibrate
			description:    'Vibrate the mobile device for a bounded duration in milliseconds.'
			capability:     command_haptics_vibrate
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'duration_ms', kind: .int_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_share_can_share
			description:    'Report whether native OS share sheets are supported on the active host.'
			capability:     command_share_can_share
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'supported', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        command_share_share
			description:    'Present the native OS share sheet for text, URLs, or app-sandbox files.'
			capability:     command_share_share
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'text', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'url', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'files', kind: .array_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'shared', kind: .bool_type },
				ipc.FieldSpec{ name: 'platform', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_biometrics_is_available
			description:    'Query device biometric hardware availability and enrollment status.'
			capability:     command_biometrics_is_available
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'available', kind: .bool_type },
				ipc.FieldSpec{ name: 'enrolled', kind: .bool_type },
				ipc.FieldSpec{ name: 'biometry_type', kind: .string_type },
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_biometrics_authenticate
			description:    'Prompt for native OS biometric authentication (fail-closed on desktop).'
			capability:     command_biometrics_authenticate
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
				ipc.FieldSpec{ name: 'allow_device_credential', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'authenticated', kind: .bool_type },
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'error_code', kind: .string_type },
				ipc.FieldSpec{ name: 'message', kind: .string_type },
			]
		},
	]
}
