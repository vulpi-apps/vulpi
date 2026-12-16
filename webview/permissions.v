// Web content permission policy for vulpi.webview.
//
// Web engines can ask the host to grant powerful features to a page:
// geolocation, camera, microphone, screen capture, notifications and so
// on. Vulpi answers every such request from a `capabilities.PermissionSet`
// and denies by default. A feature is granted only when the application
// opts in with an explicit allow capability for that permission type and
// for the requesting origin. This file holds the portable policy logic so
// it can be unit-tested without a display; the Linux backend wires it to
// the WebKitGTK `permission-request` signal.
module webview

import time
import vulpi.capabilities

// PermissionKind identifies a class of web content permission request.
pub enum PermissionKind {
	// unknown is any request type Vulpi does not recognise. It is always denied.
	unknown
	// geolocation is a request for the device location.
	geolocation
	// notifications is a request to show web notifications.
	notifications
	// microphone is a request to capture audio input.
	microphone
	// camera is a request to capture video input.
	camera
	// screen_capture is a request to capture a display or window.
	screen_capture
	// pointer_lock is a request to lock the pointer to the page.
	pointer_lock
	// device_info is a request to enumerate media devices.
	device_info
	// media_key_system is a request to use a DRM key system.
	media_key_system
	// website_data_access is a third-party storage access request.
	website_data_access
	// photos is a request to read/write the device photo library.
	photos
	// biometrics is a request to use device biometric authentication.
	biometrics
}

// permission_command_prefix is the capability command namespace for web
// content permissions.
pub const permission_command_prefix = 'webview.permission.'

// command returns the capability command name for `kind`, for example
// `webview.permission.camera`. Unknown kinds return an empty string,
// which can never be granted.
pub fn (kind PermissionKind) command() string {
	name := match kind {
		.unknown { '' }
		.geolocation { 'geolocation' }
		.notifications { 'notifications' }
		.microphone { 'microphone' }
		.camera { 'camera' }
		.screen_capture { 'screen_capture' }
		.pointer_lock { 'pointer_lock' }
		.device_info { 'device_info' }
		.media_key_system { 'media_key_system' }
		.website_data_access { 'website_data_access' }
		.photos { 'photos' }
		.biometrics { 'biometrics' }
	}
	if name == '' {
		return ''
	}
	return permission_command_prefix + name
}

// PermissionDecision is the outcome of evaluating one permission request.
pub struct PermissionDecision {
pub:
	// allowed is true only when every requested kind was granted.
	allowed bool
	// kinds lists the permission kinds that were requested.
	kinds []PermissionKind
	// origin is the normalised requesting origin (empty when unknown).
	origin string
	// reason explains the decision for logging.
	reason string
}

// decide_permission reports whether `kind` is granted to `origin` for
// `window`. It is deny-by-default:
//
//   - unknown kinds and empty or opaque origins are denied;
//   - only an allow capability whose command is exactly the permission
//     command counts, so a blanket `command: '*'` IPC grant never turns on
//     camera, microphone, location or any other web permission;
//   - deny capabilities always override allow capabilities.
pub fn decide_permission(perms capabilities.PermissionSet, window string, kind PermissionKind, origin string) bool {
	return decide_permission_at(perms, window, kind, origin, time.unix_now())
}

// decide_permission_at is `decide_permission` evaluated at Unix time `now`.
pub fn decide_permission_at(perms capabilities.PermissionSet, window string, kind PermissionKind, origin string, now i64) bool {
	command := kind.command()
	if command == '' || origin == '' {
		return false
	}
	explicit := capabilities.PermissionSet{
		allow: perms.allow.filter(it.command == command)
		deny:  perms.deny
	}
	return explicit.check_at(command, window, origin, now)
}

// decide_permission_request evaluates a request that needs every kind in
// `kinds` (for example a page asking for camera and microphone together)
// and returns the decision. An empty `kinds` list is denied.
pub fn decide_permission_request(perms capabilities.PermissionSet, window string, kinds []PermissionKind, page_uri string) PermissionDecision {
	origin := extract_origin(page_uri)
	if kinds.len == 0 {
		return PermissionDecision{
			origin: origin
			reason: 'no recognised permission kind'
		}
	}
	if origin == '' {
		return PermissionDecision{
			kinds:  kinds
			reason: 'requesting origin is empty or not allowed'
		}
	}
	for kind in kinds {
		if !decide_permission(perms, window, kind, origin) {
			return PermissionDecision{
				kinds:  kinds
				origin: origin
				reason: if kind == .unknown {
					'unrecognised permission type'
				} else {
					'permission ${kind.command()} not granted'
				}
			}
		}
	}
	return PermissionDecision{
		allowed: true
		kinds:   kinds
		origin:  origin
		reason:  'granted by capability'
	}
}

// permission_kinds_from_native_code decodes the integer produced by the
// native WebKitGTK shim into permission kinds. Codes 1..8 map to a single
// kind; codes of 100 and above encode user media as `100 + bitmask` with
// bit 1 audio, bit 2 video and bit 4 display capture. Anything else is
// `.unknown`, which is always denied.
pub fn permission_kinds_from_native_code(code int) []PermissionKind {
	match code {
		1 {
			return [PermissionKind.geolocation]
		}
		2 {
			return [PermissionKind.notifications]
		}
		3 {
			return [PermissionKind.pointer_lock]
		}
		4 {
			return [PermissionKind.device_info]
		}
		5 {
			return [PermissionKind.media_key_system]
		}
		6 {
			return [PermissionKind.website_data_access]
		}
		else {}
	}
	if code > 100 && code < 108 {
		mask := code - 100
		mut kinds := []PermissionKind{}
		if mask & 1 != 0 {
			kinds << PermissionKind.microphone
		}
		if mask & 2 != 0 {
			kinds << PermissionKind.camera
		}
		if mask & 4 != 0 {
			kinds << PermissionKind.screen_capture
		}
		return kinds
	}
	return [PermissionKind.unknown]
}

// PermissionState describes the OS runtime authorization status for a permission.
pub enum PermissionState {
	granted
	denied
	prompt
	restricted
	unsupported
}

// PermissionStatus is the structured result returned by `permissions.check` and `permissions.request`.
pub struct PermissionStatus {
pub:
	// permission is the canonical permission name (e.g. `'camera'`, `'microphone'`).
	permission string
	// state is the authorization state (`granted`, `denied`, `prompt`, `restricted`, `unsupported`).
	state PermissionState
	// granted is true iff `state == .granted`.
	granted bool
	// can_ask_again is true when the OS allows prompting the user (`state == .prompt`).
	can_ask_again bool
	// reason provides a human-readable diagnostic explanation.
	reason string
}

// permission_kind_name returns the canonical string name for `kind`.
pub fn permission_kind_name(kind PermissionKind) string {
	return match kind {
		.unknown { 'unknown' }
		.geolocation { 'geolocation' }
		.notifications { 'notifications' }
		.microphone { 'microphone' }
		.camera { 'camera' }
		.screen_capture { 'screen_capture' }
		.pointer_lock { 'pointer_lock' }
		.device_info { 'device_info' }
		.media_key_system { 'media_key_system' }
		.website_data_access { 'website_data_access' }
		.photos { 'photos' }
		.biometrics { 'biometrics' }
	}
}

// parse_permission_kind parses a logical permission name (`camera`, `microphone`,
// `geolocation`, `notifications`, `photos`, `biometrics`, etc.).
pub fn parse_permission_kind(raw string) !PermissionKind {
	norm := raw.trim_space().to_lower()
	return match norm {
		'camera' { PermissionKind.camera }
		'microphone', 'audio' { PermissionKind.microphone }
		'geolocation', 'location' { PermissionKind.geolocation }
		'notifications', 'notification' { PermissionKind.notifications }
		'photos', 'photo_library', 'media_library' { PermissionKind.photos }
		'biometrics', 'biometric' { PermissionKind.biometrics }
		'screen_capture', 'display' { PermissionKind.screen_capture }
		'pointer_lock' { PermissionKind.pointer_lock }
		'device_info' { PermissionKind.device_info }
		'media_key_system' { PermissionKind.media_key_system }
		'website_data_access' { PermissionKind.website_data_access }
		else { error('webview: unknown permission "${raw}"') }
	}
}

// permission_state_name returns the lowercase wire representation of `state`.
pub fn permission_state_name(state PermissionState) string {
	return match state {
		.granted { 'granted' }
		.denied { 'denied' }
		.prompt { 'prompt' }
		.restricted { 'restricted' }
		.unsupported { 'unsupported' }
	}
}

// permission_state_from_code decodes a native shim status integer
// (`0=denied`, `1=granted`, `2=prompt`, `3=restricted`, `4=unsupported`).
pub fn permission_state_from_code(code int) PermissionState {
	return match code {
		0 { PermissionState.denied }
		1 { PermissionState.granted }
		2 { PermissionState.prompt }
		3 { PermissionState.restricted }
		else { PermissionState.unsupported }
	}
}

// permission_kind_code encodes `kind` into a stable integer for the native mobile shims.
// Codes: 1=camera, 2=microphone, 3=geolocation, 4=notifications, 5=photos, 6=biometrics.
pub fn permission_kind_code(kind PermissionKind) int {
	return match kind {
		.camera { 1 }
		.microphone { 2 }
		.geolocation { 3 }
		.notifications { 4 }
		.photos { 5 }
		.biometrics { 6 }
		else { 0 }
	}
}

// PermissionOsProbeFn abstracts native OS runtime permission check/request calls for testing.
pub type PermissionOsProbeFn = fn (kind PermissionKind, ask bool) PermissionState

// check_os_permission evaluates capability authorization first and, only when allowed,
// queries the active OS runtime permission status.
pub fn check_os_permission(perms capabilities.PermissionSet, window string, kind PermissionKind, origin string) PermissionStatus {
	return evaluate_os_permission(perms, window, kind, origin, false, native_probe_os_permission)
}

// request_os_permission evaluates capability authorization first and, only when allowed,
// prompts the OS runtime permission dialog (or queries when already decided).
pub fn request_os_permission(perms capabilities.PermissionSet, window string, kind PermissionKind, origin string) PermissionStatus {
	return evaluate_os_permission(perms, window, kind, origin, true, native_probe_os_permission)
}

// evaluate_os_permission evaluates capability policy BEFORE calling `probe` so denied
// capabilities never trigger native OS permission APIs or prompts.
pub fn evaluate_os_permission(perms capabilities.PermissionSet, window string, kind PermissionKind, origin string, ask bool, probe PermissionOsProbeFn) PermissionStatus {
	name := permission_kind_name(kind)
	if !decide_permission(perms, window, kind, origin) {
		return PermissionStatus{
			permission:    name
			state:         .denied
			granted:       false
			can_ask_again: false
			reason:        'denied by capability policy (${kind.command()})'
		}
	}
	if permission_kind_code(kind) == 0 {
		return PermissionStatus{
			permission:    name
			state:         .unsupported
			granted:       false
			can_ask_again: false
			reason:        'OS runtime permission is unsupported for ${name}'
		}
	}
	state := probe(kind, ask)
	return PermissionStatus{
		permission:    name
		state:         state
		granted:       state == .granted
		can_ask_again: state == .prompt
		reason:        if state == .granted {
			'granted'
		} else {
			'os permission state: ${permission_state_name(state)}'
		}
	}
}
