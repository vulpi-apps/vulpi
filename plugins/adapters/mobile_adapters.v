// Mobile runtime permissions, haptics, share, biometrics, geolocation, keyboard,
// and camera IPC adapters for `vulpi.plugins.adapters`.
module adapters

import json2
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.biometrics
import vulpi.plugins.camera
import vulpi.plugins.geolocation
import vulpi.plugins.haptics
import vulpi.plugins.hosts
import vulpi.plugins.keyboard
import vulpi.plugins.push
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

// command_geolocation_get_current_position is the capability and IPC command name for a single geolocation fix.
pub const command_geolocation_get_current_position = 'geolocation.get_current_position'

// command_geolocation_watch_position is the capability and IPC command name for starting a geolocation watch.
pub const command_geolocation_watch_position = 'geolocation.watch_position'

// command_geolocation_clear_watch is the capability and IPC command name for stopping a geolocation watch.
pub const command_geolocation_clear_watch = 'geolocation.clear_watch'

// command_keyboard_show is the capability and IPC command name for showing the mobile soft keyboard.
pub const command_keyboard_show = 'keyboard.show'

// command_keyboard_hide is the capability and IPC command name for hiding the mobile soft keyboard.
pub const command_keyboard_hide = 'keyboard.hide'

// command_keyboard_set_resize_mode is the capability and IPC command name for configuring soft-keyboard viewport resizing.
pub const command_keyboard_set_resize_mode = 'keyboard.set_resize_mode'

// command_camera_capture_photo is the capability and IPC command name for capturing a photo with the mobile camera.
pub const command_camera_capture_photo = 'camera.capture_photo'

// command_camera_pick_image is the capability and IPC command name for picking image(s) from the mobile library.
pub const command_camera_pick_image = 'camera.pick_image'

// command_camera_scan_barcode is the capability and IPC command name for scanning a QR/barcode with the mobile camera.
pub const command_camera_scan_barcode = 'camera.scan_barcode'

// command_push_register is the IPC command name for registering a remote push endpoint or token.
pub const command_push_register = 'push.register'

// command_push_unregister is the IPC command name for revoking a remote push registration.
pub const command_push_unregister = 'push.unregister'

// command_push_get_permission_state is the IPC command name for querying OS push notification permission state.
pub const command_push_get_permission_state = 'push.get_permission_state'

// command_push_request_permission is the IPC command name for requesting OS push notification permission.
pub const command_push_request_permission = 'push.request_permission'

// command_push_get_endpoint is the IPC command name for reading the active push registration endpoint.
pub const command_push_get_endpoint = 'push.get_endpoint'

// command_push_deliver_incoming is the IPC command name for delivering or testing an incoming push notification.
pub const command_push_deliver_incoming = 'push.deliver_incoming'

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

struct GeoWatchInput {
	channel_id           string
	enable_high_accuracy bool
	timeout_ms           int = 10000
	maximum_age_ms       int
	min_distance_m       f64
}

struct GeoClearWatchInput {
	watch_id string
}

struct KeyboardResizeInput {
	mode string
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

// register_mobile_plugins registers `permissions.*`, `haptics.*`, `share.*`,
// `biometrics.*`, `geolocation.*`, `keyboard.*`, and `camera.*` commands.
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
	router.register(command_geolocation_get_current_position, fn [a] (msg ipc.Message) !string {
		return a.handle_geolocation_get_current_position(msg)!
	})
	router.register(command_geolocation_watch_position, fn [a] (msg ipc.Message) !string {
		return a.handle_geolocation_watch_position(msg)!
	})
	router.register(command_geolocation_clear_watch, fn [a] (msg ipc.Message) !string {
		return a.handle_geolocation_clear_watch(msg)!
	})
	router.register(command_keyboard_show, fn [a] (msg ipc.Message) !string {
		return a.handle_keyboard_show(msg)!
	})
	router.register(command_keyboard_hide, fn [a] (msg ipc.Message) !string {
		return a.handle_keyboard_hide(msg)!
	})
	router.register(command_keyboard_set_resize_mode, fn [a] (msg ipc.Message) !string {
		return a.handle_keyboard_set_resize_mode(msg)!
	})
	router.register(command_camera_capture_photo, fn [a] (msg ipc.Message) !string {
		return a.handle_camera_capture_photo(msg)!
	})
	router.register(command_camera_pick_image, fn [a] (msg ipc.Message) !string {
		return a.handle_camera_pick_image(msg)!
	})
	router.register(command_camera_scan_barcode, fn [a] (msg ipc.Message) !string {
		return a.handle_camera_scan_barcode(msg)!
	})
	router.register(command_push_register, fn [a] (msg ipc.Message) !string {
		return a.handle_push_register(msg)!
	})
	router.register(command_push_unregister, fn [a] (msg ipc.Message) !string {
		return a.handle_push_unregister(msg)!
	})
	router.register(command_push_get_permission_state, fn [a] (msg ipc.Message) !string {
		return a.handle_push_get_permission_state(msg)!
	})
	router.register(command_push_request_permission, fn [a] (msg ipc.Message) !string {
		return a.handle_push_request_permission(msg)!
	})
	router.register(command_push_get_endpoint, fn [a] (msg ipc.Message) !string {
		return a.handle_push_get_endpoint(msg)!
	})
	router.register(command_push_deliver_incoming, fn [a] (msg ipc.Message) !string {
		return a.handle_push_deliver_incoming(msg)!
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

// handle_geolocation_get_current_position handles `geolocation.get_current_position`.
pub fn (a Adapters) handle_geolocation_get_current_position(msg ipc.Message) !string {
	a.require_capability(command_geolocation_get_current_position)!
	opts := geolocation.parse_position_options_json(msg.payload)!
	pos := geolocation.get_current_position(opts)!
	return json2.encode(pos)
}

// handle_geolocation_watch_position handles `geolocation.watch_position`.
// When `channel_id` is provided in the JSON payload, streaming updates are
// forwarded onto that IPC channel.
pub fn (a Adapters) handle_geolocation_watch_position(msg ipc.Message) !string {
	a.require_capability(command_geolocation_watch_position)!
	trimmed := msg.payload.trim_space()
	mut opts := geolocation.PositionOptions{}
	mut channel_id := ''
	if trimmed != '' && trimmed != 'null' {
		inp := json2.decode[GeoWatchInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid geolocation.watch_position JSON: ${err.msg()}')
		}
		channel_id = inp.channel_id.trim_space()
		opts = geolocation.PositionOptions{
			enable_high_accuracy: inp.enable_high_accuracy
			timeout_ms:           inp.timeout_ms
			maximum_age_ms:       inp.maximum_age_ms
			min_distance_m:       inp.min_distance_m
		}
	}
	mut st := a.state
	st.mu.lock()
	emitter := st.channel_emit
	st.mu.unlock()
	watch_id := geolocation.watch_position(opts, fn [emitter, channel_id] (upd geolocation.WatchUpdate) {
		if channel_id == '' {
			return
		}
		encoded := json2.encode(upd)
		if upd.error != '' {
			emitter(channel_id, .error, encoded)
		} else {
			emitter(channel_id, .data, encoded)
		}
	})!
	if channel_id != '' {
		st.mu.lock()
		st.geo_watch_channels[watch_id] = channel_id
		st.mu.unlock()
	}
	return json2.encode({
		'watch_id': watch_id
	})
}

// handle_geolocation_clear_watch handles `geolocation.clear_watch`.
pub fn (a Adapters) handle_geolocation_clear_watch(msg ipc.Message) !string {
	a.require_capability(command_geolocation_clear_watch)!
	trimmed := msg.payload.trim_space()
	watch_id := if trimmed.starts_with('{') {
		inp := json2.decode[GeoClearWatchInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid geolocation.clear_watch JSON: ${err.msg()}')
		}
		inp.watch_id
	} else {
		trimmed
	}
	cleared := geolocation.clear_watch(watch_id)!
	mut st := a.state
	st.mu.lock()
	ch_id := st.geo_watch_channels[watch_id.trim_space()] or { '' }
	if ch_id != '' {
		st.geo_watch_channels.delete(watch_id.trim_space())
	}
	emitter := st.channel_emit
	st.mu.unlock()
	if cleared && ch_id != '' {
		emitter(ch_id, .end, '')
	}
	return json2.encode({
		'cleared': cleared
	})
}

// handle_keyboard_show handles `keyboard.show`.
pub fn (a Adapters) handle_keyboard_show(_msg ipc.Message) !string {
	a.require_capability(command_keyboard_show)!
	keyboard.show()!
	return '{"ok":true}'
}

// handle_keyboard_hide handles `keyboard.hide`.
pub fn (a Adapters) handle_keyboard_hide(_msg ipc.Message) !string {
	a.require_capability(command_keyboard_hide)!
	keyboard.hide()!
	return '{"ok":true}'
}

// handle_keyboard_set_resize_mode handles `keyboard.set_resize_mode`.
pub fn (a Adapters) handle_keyboard_set_resize_mode(msg ipc.Message) !string {
	a.require_capability(command_keyboard_set_resize_mode)!
	trimmed := msg.payload.trim_space()
	mode_str := if trimmed.starts_with('{') {
		inp := json2.decode[KeyboardResizeInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid keyboard.set_resize_mode JSON: ${err.msg()}')
		}
		inp.mode
	} else {
		trimmed
	}
	mode := keyboard.parse_resize_mode(mode_str)!
	keyboard.set_resize_mode(mode)!
	return json2.encode({
		'mode': keyboard.resize_mode_name(mode)
	})
}

// handle_camera_capture_photo handles `camera.capture_photo`.
pub fn (a Adapters) handle_camera_capture_photo(msg ipc.Message) !string {
	a.require_capability(command_camera_capture_photo)!
	opts := camera.parse_capture_options_json(msg.payload)!
	res := camera.capture_photo(opts)!
	return json2.encode(res)
}

// handle_camera_pick_image handles `camera.pick_image`.
pub fn (a Adapters) handle_camera_pick_image(msg ipc.Message) !string {
	a.require_capability(command_camera_pick_image)!
	opts := camera.parse_pick_options_json(msg.payload)!
	res := camera.pick_image(opts)!
	return json2.encode(res)
}

// handle_camera_scan_barcode handles `camera.scan_barcode`.
pub fn (a Adapters) handle_camera_scan_barcode(msg ipc.Message) !string {
	a.require_capability(command_camera_scan_barcode)!
	opts := camera.parse_barcode_options_json(msg.payload)!
	res := camera.scan_barcode(opts)!
	return json2.encode(res)
}

fn (a Adapters) require_push_capability(primary string, fallback string) ! {
	if a.perms.check(primary, a.window, a.origin) || a.perms.check(fallback, a.window, a.origin) {
		return
	}
	a.require_capability(primary)!
}

// handle_push_register handles `push.register`.
pub fn (a Adapters) handle_push_register(msg ipc.Message) !string {
	a.require_push_capability(push.cap_register, command_push_register)!
	opts := push.parse_register_options_json(msg.payload)!
	reg := push.register(opts)!
	return json2.encode(reg)
}

// handle_push_unregister handles `push.unregister`.
pub fn (a Adapters) handle_push_unregister(_msg ipc.Message) !string {
	a.require_push_capability(push.cap_register, command_push_unregister)!
	ok := push.unregister()!
	return json2.encode({
		'unregistered': ok
	})
}

// handle_push_get_permission_state handles `push.get_permission_state`.
pub fn (a Adapters) handle_push_get_permission_state(_msg ipc.Message) !string {
	a.require_push_capability(push.cap_register, command_push_get_permission_state)!
	res := push.get_permission_state()!
	return json2.encode(res)
}

// handle_push_request_permission handles `push.request_permission`.
pub fn (a Adapters) handle_push_request_permission(_msg ipc.Message) !string {
	a.require_push_capability(push.cap_register, command_push_request_permission)!
	res := push.request_permission()!
	return json2.encode(res)
}

// handle_push_get_endpoint handles `push.get_endpoint`.
pub fn (a Adapters) handle_push_get_endpoint(_msg ipc.Message) !string {
	a.require_push_capability(push.cap_register, command_push_get_endpoint)!
	reg := push.get_endpoint()!
	return json2.encode(reg)
}

// handle_push_deliver_incoming handles `push.deliver_incoming`.
pub fn (a Adapters) handle_push_deliver_incoming(msg ipc.Message) !string {
	a.require_push_capability(push.cap_receive, command_push_deliver_incoming)!
	incoming, opened := push.parse_deliver_incoming_json(msg.payload)!
	clean := push.deliver_incoming(incoming, opened)!
	return json2.encode(clean)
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
		ipc.CommandSpec{
			command:        command_geolocation_get_current_position
			description:    'Acquire a single geographic coordinate fix from mobile GPS/network location.'
			capability:     command_geolocation_get_current_position
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'enable_high_accuracy', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'maximum_age_ms', kind: .int_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'latitude', kind: .float_type },
				ipc.FieldSpec{ name: 'longitude', kind: .float_type },
				ipc.FieldSpec{ name: 'accuracy', kind: .float_type },
				ipc.FieldSpec{ name: 'altitude', kind: .float_type },
				ipc.FieldSpec{ name: 'altitude_accuracy', kind: .float_type },
				ipc.FieldSpec{ name: 'heading', kind: .float_type },
				ipc.FieldSpec{ name: 'speed', kind: .float_type },
				ipc.FieldSpec{ name: 'timestamp_ms', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_geolocation_watch_position
			description:    'Subscribe to streaming mobile geolocation updates pushed onto an optional IPC channel.'
			capability:     command_geolocation_watch_position
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'enable_high_accuracy', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'maximum_age_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'min_distance_m', kind: .float_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'watch_id', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_geolocation_clear_watch
			description:    'Stop an active mobile geolocation watch subscription by watch_id.'
			capability:     command_geolocation_clear_watch
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'watch_id', kind: .string_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cleared', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        command_keyboard_show
			description:    'Present the mobile soft keyboard.'
			capability:     command_keyboard_show
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_keyboard_hide
			description:    'Dismiss the mobile soft keyboard.'
			capability:     command_keyboard_hide
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_keyboard_set_resize_mode
			description:    'Configure soft-keyboard viewport resize mode (native, body, ionic, none).'
			capability:     command_keyboard_set_resize_mode
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'mode', kind: .string_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'mode', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_camera_capture_photo
			description:    'Capture a photo via the native mobile camera (fail-closed on desktop or permission denial).'
			capability:     command_camera_capture_photo
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'quality', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_height', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'facing', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'allow_editing', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'assets', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:        command_camera_pick_image
			description:    'Select one or more images from the mobile photo library.'
			capability:     command_camera_pick_image
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'quality', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_height', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'allow_multiple', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'limit', kind: .int_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'assets', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:        command_camera_scan_barcode
			description:    'Scan a QR or barcode using native Android/iOS camera APIs without external CocoaPods.'
			capability:     command_camera_scan_barcode
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'formats', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'facing', kind: .string_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'value', kind: .string_type },
				ipc.FieldSpec{ name: 'format', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_push_register
			description:    'Register with the native remote push backend (UnifiedPush, APNs, FCM, or Web Push).'
			capability:     push.cap_register
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'transport', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'distributor', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'application_server_key', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'topics', kind: .array_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'endpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'token', kind: .string_type },
				ipc.FieldSpec{ name: 'transport', kind: .string_type },
				ipc.FieldSpec{ name: 'distributor', kind: .string_type },
				ipc.FieldSpec{ name: 'registered_at_ms', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_push_unregister
			description:    'Revoke the local remote push registration cleanly.'
			capability:     push.cap_register
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'unregistered', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        command_push_get_permission_state
			description:    'Query OS remote push notification permission state without prompting.'
			capability:     push.cap_register
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'granted', kind: .bool_type },
				ipc.FieldSpec{ name: 'can_ask_again', kind: .bool_type },
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_push_request_permission
			description:    'Request OS remote push notification permission.'
			capability:     push.cap_register
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'granted', kind: .bool_type },
				ipc.FieldSpec{ name: 'can_ask_again', kind: .bool_type },
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_push_get_endpoint
			description:    'Return the currently active remote push endpoint or device token.'
			capability:     push.cap_register
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'endpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'token', kind: .string_type },
				ipc.FieldSpec{ name: 'transport', kind: .string_type },
				ipc.FieldSpec{ name: 'distributor', kind: .string_type },
				ipc.FieldSpec{ name: 'registered_at_ms', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_push_deliver_incoming
			description:    'Validate and dispatch an incoming or opened remote push payload (including RFC 8291 encrypted envelopes).'
			capability:     push.cap_receive
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'body', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'transport', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'encrypted', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'opened', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'transport', kind: .string_type },
				ipc.FieldSpec{ name: 'encrypted', kind: .bool_type },
				ipc.FieldSpec{ name: 'received_at_ms', kind: .int_type },
			]
		},
	]
}
