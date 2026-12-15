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
