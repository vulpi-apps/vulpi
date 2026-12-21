// Module vulpi.plugins.push provides capability-gated native remote push
// notifications across Android (UnifiedPush + optional FCM adapter),
// iOS/macOS (APNs via UNUserNotificationCenter and UIApplicationDelegate),
// and desktop hosts (UnifiedPush / Web Push bridge or fail-closed denial),
// with RFC 8291 (`aes128gcm` / `aesgcm`) encrypted payload validation and
// passthrough.
module push

import encoding.base64
import json2
import os
import sync
import time
import vulpi.ipc
import vulpi.plugins

// cap_register is the deny-by-default capability required to register,
// unregister, query endpoint, or manage push notification permissions.
pub const cap_register = 'push:register'

// cap_receive is the deny-by-default capability required to receive or
// deliver remote push notification payloads and events.
pub const cap_receive = 'push:receive'

// event_received is emitted over origin-gated IPC when a remote push arrives.
pub const event_received = 'push:received'

// event_opened is emitted over origin-gated IPC when a user taps a push notification.
pub const event_opened = 'push:opened'

// event_token_refreshed is emitted over origin-gated IPC when the push endpoint or token rotates.
pub const event_token_refreshed = 'push:token_refreshed'

// Transport identifies the underlying push notification delivery backend.
pub enum Transport {
	// unifiedpush uses a FOSS UnifiedPush distributor (Android/Linux).
	unifiedpush
	// apns uses Apple Push Notification service (iOS/macOS).
	apns
	// fcm uses the optional Firebase Cloud Messaging adapter (Android).
	fcm
	// webpush uses a standard Web Push HTTPS endpoint bridge.
	webpush
}

// str returns the canonical lowercase wire name for `t`.
pub fn (t Transport) str() string {
	return match t {
		.unifiedpush { 'unifiedpush' }
		.apns { 'apns' }
		.fcm { 'fcm' }
		.webpush { 'webpush' }
	}
}

// parse_transport parses a transport name (`unifiedpush`, `apns`, `fcm`, `webpush`).
pub fn parse_transport(raw string) !Transport {
	norm := raw.trim_space().to_lower()
	return match norm {
		'unifiedpush', 'unified_push', 'up' {
			Transport.unifiedpush
		}
		'apns' {
			Transport.apns
		}
		'fcm' {
			Transport.fcm
		}
		'webpush', 'web_push' {
			Transport.webpush
		}
		else {
			InvalidRequestError{
				message: 'push: unsupported transport "${raw}" (want unifiedpush, apns, fcm, or webpush)'
			}
		}
	}
}

// PermissionState represents OS remote push notification authorization state.
pub enum PermissionState {
	// granted means remote push notifications are authorized.
	granted
	// denied means remote push notifications were denied by the user or OS policy.
	denied
	// prompt means the OS has not yet prompted the user for authorization.
	prompt
	// unsupported means the active host does not expose OS push permissions.
	unsupported
}

// str returns the canonical lowercase string for `s`.
pub fn (s PermissionState) str() string {
	return match s {
		.granted { 'granted' }
		.denied { 'denied' }
		.prompt { 'prompt' }
		.unsupported { 'unsupported' }
	}
}

// RegisterOptions configures remote push registration.
pub struct RegisterOptions {
pub:
	// transport selects the preferred backend (`auto`, `unifiedpush`, `apns`, `fcm`, `webpush`).
	transport string = 'auto'
	// distributor optionally pins a UnifiedPush distributor package or D-Bus service name.
	distributor string
	// application_server_key optionally carries a base64url VAPID P-256 public key.
	application_server_key string
	// topics lists optional topic names requested during registration.
	topics []string
}

// Registration describes an active push endpoint or device token registration.
pub struct Registration {
pub:
	// endpoint is the HTTPS push endpoint URL (UnifiedPush/Web Push) or native device token.
	endpoint string
	// token is the opaque device token or distributor registration token.
	token string
	// transport is the active backend (`unifiedpush`, `apns`, `fcm`, `webpush`).
	transport string
	// distributor identifies the UnifiedPush distributor when using `unifiedpush`.
	distributor string
	// p256dh is the optional client ECDH P-256 public key (base64url) for RFC 8291 E2EE.
	p256dh string
	// auth_secret is the optional 16-byte authentication secret (base64url) for RFC 8291 E2EE.
	auth_secret string
	// registered_at_ms is the registration timestamp in Unix milliseconds.
	registered_at_ms i64
}

// EncryptedEnvelope carries RFC 8291 (`aes128gcm` or legacy `aesgcm`) encrypted
// push payload metadata so relays never require plaintext message contents.
pub struct EncryptedEnvelope {
pub:
	// content_encoding must be `aes128gcm` (RFC 8291) or `aesgcm`.
	content_encoding string
	// ciphertext is the base64url-encoded encrypted payload bytes.
	ciphertext string
	// salt is the optional base64url-encoded 16-byte salt (required for `aesgcm`).
	salt string
	// dh is the optional base64url-encoded sender ephemeral P-256 public key (required for `aesgcm`).
	dh string
	// key_id is an optional opaque key identifier for client key lookup.
	key_id string
}

// PushMessage represents an incoming remote push payload or user-opened notification.
pub struct PushMessage {
pub:
	// id is an optional provider or application message identifier.
	id string
	// title is the optional notification title (empty for silent or E2EE-only payloads).
	title string
	// body is the optional notification body (empty for silent or E2EE-only payloads).
	body string
	// data carries arbitrary string key-value payload metadata.
	data map[string]string
	// transport identifies the backend that delivered the message.
	transport string
	// encrypted is true when the payload is carried in `envelope` without relay plaintext.
	encrypted bool
	// envelope holds the validated RFC 8291 encrypted payload metadata when `encrypted` is true.
	envelope EncryptedEnvelope
	// received_at_ms is the arrival timestamp in Unix milliseconds.
	received_at_ms i64
}

// PushTokenRefresh notifies listeners that the active push endpoint or token rotated.
pub struct PushTokenRefresh {
pub:
	// endpoint is the updated push endpoint URL or native device token.
	endpoint string
	// token is the updated device or registration token.
	token string
	// transport identifies the active transport backend.
	transport string
	// distributor identifies the active UnifiedPush distributor if applicable.
	distributor string
}

// PushPermissionResult reports OS notification/push permission state.
pub struct PushPermissionResult {
pub:
	// state is `granted`, `denied`, `prompt`, or `unsupported`.
	state string
	// granted is true only when `state == 'granted'`.
	granted bool
	// can_ask_again reports whether the OS can present a permission prompt.
	can_ask_again bool
	// reason provides diagnostic detail when permission is denied or unsupported.
	reason string
}

// MessageCallback receives incoming or opened push notifications.
pub type MessageCallback = fn (msg PushMessage, opened bool)

// TokenRefreshCallback receives push endpoint/token refresh events.
pub type TokenRefreshCallback = fn (refresh PushTokenRefresh)

// RegisterFn abstracts `register` for deterministic unit tests.
pub type RegisterFn = fn (opts RegisterOptions) !Registration

// UnregisterFn abstracts `unregister` for deterministic unit tests.
pub type UnregisterFn = fn () !bool

// PermissionFn abstracts permission state query or request for unit tests.
pub type PermissionFn = fn () !PushPermissionResult

// UnsupportedError is returned on hosts without a configured native push backend.
pub struct UnsupportedError {
	Error
pub:
	// message describes why native push notifications are unavailable.
	message string
}

// msg returns the error message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidRequestError is returned when push options, endpoints, or RFC 8291 envelopes are invalid.
pub struct InvalidRequestError {
	Error
pub:
	// message describes the validation failure.
	message string
}

// msg returns the error message.
pub fn (e InvalidRequestError) msg() string {
	return e.message
}

// PermissionDeniedError is returned when OS push notification permission is denied.
pub struct PermissionDeniedError {
	Error
pub:
	// message describes the permission denial.
	message string
}

// msg returns the error message.
pub fn (e PermissionDeniedError) msg() string {
	return e.message
}

struct PushHookState {
mut:
	mu               sync.Mutex
	register_fn      ?RegisterFn
	unregister_fn    ?UnregisterFn
	perm_state_fn    ?PermissionFn
	request_perm_fn  ?PermissionFn
	active_reg       ?Registration
	message_cbs      []MessageCallback
	token_refresh_cb ?TokenRefreshCallback
	native_bound     bool
}

const g_push_state = &PushHookState{}

// set_driver_for_test installs or clears mock push callbacks for deterministic unit tests.
pub fn set_driver_for_test(register_fn ?RegisterFn, unregister_fn ?UnregisterFn, perm_state_fn ?PermissionFn, request_perm_fn ?PermissionFn) {
	mut st := unsafe { g_push_state }
	st.mu.lock()
	st.register_fn = register_fn
	st.unregister_fn = unregister_fn
	st.perm_state_fn = perm_state_fn
	st.request_perm_fn = request_perm_fn
	st.active_reg = none
	st.message_cbs = []MessageCallback{}
	st.token_refresh_cb = none
	st.mu.unlock()
}

// on_message registers a callback invoked on incoming or opened push notifications.
pub fn on_message(cb MessageCallback) {
	mut st := unsafe { g_push_state }
	st.mu.lock()
	st.message_cbs << cb
	st.mu.unlock()
}

// on_token_refresh installs a callback invoked when the push endpoint or token rotates.
pub fn on_token_refresh(cb ?TokenRefreshCallback) {
	mut st := unsafe { g_push_state }
	st.mu.lock()
	st.token_refresh_cb = cb
	st.mu.unlock()
}

// default_transport returns the platform's default push transport name.
pub fn default_transport() string {
	$if android {
		return 'unifiedpush'
	} $else $if ios {
		return 'apns'
	} $else $if macos {
		return 'apns'
	} $else $if linux {
		return 'unifiedpush'
	} $else {
		return 'webpush'
	}
}

fn is_valid_base64url(raw string) bool {
	if raw.len == 0 {
		return false
	}
	for ch in raw {
		ok := (ch >= `A` && ch <= `Z`) || (ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`)
			|| ch == `-` || ch == `_` || ch == `=`
		if !ok {
			return false
		}
	}
	return true
}

fn decode_base64url_len(raw string) !int {
	if !is_valid_base64url(raw) {
		return error('invalid base64url characters')
	}
	mut std := raw.replace('-', '+').replace('_', '/')
	for std.len % 4 != 0 {
		std += '='
	}
	decoded := base64.decode(std)
	return decoded.len
}

// validate_register_options validates and normalizes `opts`.
pub fn validate_register_options(opts RegisterOptions) !RegisterOptions {
	raw_t := opts.transport.trim_space().to_lower()
	eff_t := if raw_t == '' || raw_t == 'auto' {
		default_transport()
	} else {
		parse_transport(raw_t)!.str()
	}
	dist := opts.distributor.trim_space()
	if dist.len > 256 || dist.contains('\n') || dist.contains('\r') || dist.contains('\0') {
		return InvalidRequestError{
			message: 'push: invalid distributor identifier'
		}
	}
	vapid := opts.application_server_key.trim_space()
	if vapid != '' {
		if vapid.len > 256 || !is_valid_base64url(vapid) {
			return InvalidRequestError{
				message: 'push: application_server_key must be valid base64url'
			}
		}
	}
	if opts.topics.len > 32 {
		return InvalidRequestError{
			message: 'push: at most 32 topics may be requested at once'
		}
	}
	mut clean_topics := []string{cap: opts.topics.len}
	for topic in opts.topics {
		t := topic.trim_space()
		if t == '' || t.len > 128 || t.contains('\n') || t.contains('\r') || t.contains(' ') {
			return InvalidRequestError{
				message: 'push: invalid topic "${topic}"'
			}
		}
		clean_topics << t
	}
	return RegisterOptions{
		transport:              eff_t
		distributor:            dist
		application_server_key: vapid
		topics:                 clean_topics
	}
}

// validate_endpoint validates a push endpoint URL (for UnifiedPush/Web Push)
// or device token (for APNs/FCM).
pub fn validate_endpoint(endpoint string, transport string) !string {
	trimmed := endpoint.trim_space()
	if trimmed == '' || trimmed.len > 2048 || trimmed.contains('\n') || trimmed.contains('\r')
		|| trimmed.contains('\0') {
		return InvalidRequestError{
			message: 'push: endpoint/token must be non-empty and free of control characters'
		}
	}
	t := parse_transport(transport)!
	if t == .unifiedpush || t == .webpush {
		if !trimmed.starts_with('https://') || trimmed.len <= 'https://'.len {
			return InvalidRequestError{
				message: 'push: ${t.str()} endpoint must be an https:// URL'
			}
		}
		rest := trimmed['https://'.len..]
		if rest.starts_with('/') || rest.starts_with('.') || rest.contains(' ') {
			return InvalidRequestError{
				message: 'push: ${t.str()} endpoint has an invalid host'
			}
		}
	} else {
		if trimmed.contains(' ') {
			return InvalidRequestError{
				message: 'push: ${t.str()} device token must not contain spaces'
			}
		}
	}
	return trimmed
}

// validate_encrypted_envelope validates an RFC 8291 (`aes128gcm`) or legacy
// `aesgcm` encrypted push payload envelope for zero-plaintext relay passthrough.
pub fn validate_encrypted_envelope(env EncryptedEnvelope) !EncryptedEnvelope {
	enc := env.content_encoding.trim_space().to_lower()
	if enc != 'aes128gcm' && enc != 'aesgcm' {
		return InvalidRequestError{
			message: 'push: unsupported content_encoding "${env.content_encoding}" (want aes128gcm or aesgcm)'
		}
	}
	ct := env.ciphertext.trim_space()
	ct_len := decode_base64url_len(ct) or {
		return InvalidRequestError{
			message: 'push: encrypted ciphertext must be valid base64url'
		}
	}
	if ct_len == 0 {
		return InvalidRequestError{
			message: 'push: encrypted ciphertext must not be empty'
		}
	}
	// RFC 8291 aes128gcm header is 16-byte salt + 4-byte rs + 1-byte idlen (>= 21 bytes).
	if enc == 'aes128gcm' && ct_len < 21 {
		return InvalidRequestError{
			message: 'push: aes128gcm payload must include the 21-byte RFC 8291 header'
		}
	}
	salt := env.salt.trim_space()
	dh := env.dh.trim_space()
	if enc == 'aesgcm' {
		salt_len := decode_base64url_len(salt) or {
			return InvalidRequestError{
				message: 'push: aesgcm envelope requires a valid base64url salt'
			}
		}
		if salt_len != 16 {
			return InvalidRequestError{
				message: 'push: aesgcm salt must decode to 16 bytes, got ${salt_len}'
			}
		}
		dh_len := decode_base64url_len(dh) or {
			return InvalidRequestError{
				message: 'push: aesgcm envelope requires a valid base64url dh public key'
			}
		}
		if dh_len < 32 {
			return InvalidRequestError{
				message: 'push: aesgcm dh public key is too short'
			}
		}
	} else {
		if salt != '' {
			decode_base64url_len(salt) or {
				return InvalidRequestError{
					message: 'push: optional salt must be valid base64url'
				}
			}
		}
		if dh != '' {
			decode_base64url_len(dh) or {
				return InvalidRequestError{
					message: 'push: optional dh must be valid base64url'
				}
			}
		}
	}
	return EncryptedEnvelope{
		content_encoding: enc
		ciphertext:       ct
		salt:             salt
		dh:               dh
		key_id:           env.key_id.trim_space()
	}
}

// register registers the application with the selected push transport and returns
// the active endpoint/device token registration.
pub fn register(opts RegisterOptions) !Registration {
	clean := validate_register_options(opts)!
	mut st := unsafe { g_push_state }
	st.mu.lock()
	hook := st.register_fn
	st.mu.unlock()
	if f := hook {
		reg := f(clean)!
		validate_endpoint(reg.endpoint, reg.transport)!
		st.mu.lock()
		st.active_reg = reg
		st.mu.unlock()
		return reg
	}
	$if android {
		bind_android_native_callbacks()
		mut ep_buf := [2048]u8{}
		mut dist_buf := [256]u8{}
		rc := unsafe {
			C.vulpi_push_android_register(&char(clean.transport.str), &char(clean.distributor.str),
				&char(clean.application_server_key.str), &char(&ep_buf[0]), ep_buf.len,
				&char(&dist_buf[0]), dist_buf.len)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'push: Android POST_NOTIFICATIONS permission denied'
			}
		}
		if rc != 1 {
			return UnsupportedError{
				message: 'push: Android push registration unavailable (install a UnifiedPush distributor or enable FCM)'
			}
		}
		ep := unsafe { cstring_to_vstring(&char(&ep_buf[0])) }
		dist := unsafe { cstring_to_vstring(&char(&dist_buf[0])) }
		reg := Registration{
			endpoint:         ep
			token:            ep
			transport:        clean.transport
			distributor:      dist
			registered_at_ms: time.now().unix_milli()
		}
		st.mu.lock()
		st.active_reg = reg
		st.mu.unlock()
		return reg
	} $else $if ios {
		bind_ios_native_callbacks()
		mut tok_buf := [512]u8{}
		rc := unsafe { C.vulpi_push_ios_register(&char(&tok_buf[0]), tok_buf.len) }
		if rc == 2 {
			return PermissionDeniedError{
				message: 'push: iOS APNs notification permission denied'
			}
		}
		if rc != 1 {
			return UnsupportedError{
				message: 'push: iOS APNs registration pending or unavailable (requires Push Notifications entitlement)'
			}
		}
		tok := unsafe { cstring_to_vstring(&char(&tok_buf[0])) }
		reg := Registration{
			endpoint:         tok
			token:            tok
			transport:        'apns'
			registered_at_ms: time.now().unix_milli()
		}
		st.mu.lock()
		st.active_reg = reg
		st.mu.unlock()
		return reg
	} $else $if macos {
		mut tok_buf := [512]u8{}
		rc := unsafe { C.vulpi_push_ios_register(&char(&tok_buf[0]), tok_buf.len) }
		if rc == 2 {
			return PermissionDeniedError{
				message: 'push: macOS APNs notification permission denied'
			}
		}
		if rc == 1 {
			tok := unsafe { cstring_to_vstring(&char(&tok_buf[0])) }
			reg := Registration{
				endpoint:         tok
				token:            tok
				transport:        'apns'
				registered_at_ms: time.now().unix_milli()
			}
			st.mu.lock()
			st.active_reg = reg
			st.mu.unlock()
			return reg
		}
		return UnsupportedError{
			message: 'push: macOS APNs registration unavailable without Push Notifications entitlement'
		}
	} $else $if linux {
		env_ep := os.getenv('VULPI_UNIFIEDPUSH_ENDPOINT').trim_space()
		if env_ep != '' {
			validated := validate_endpoint(env_ep, 'unifiedpush')!
			reg := Registration{
				endpoint:         validated
				token:            validated
				transport:        'unifiedpush'
				distributor:      os.getenv_opt('VULPI_UNIFIEDPUSH_DISTRIBUTOR') or { 'dbus' }
				registered_at_ms: time.now().unix_milli()
			}
			st.mu.lock()
			st.active_reg = reg
			st.mu.unlock()
			return reg
		}
		return UnsupportedError{
			message: 'push: no UnifiedPush D-Bus distributor or VULPI_UNIFIEDPUSH_ENDPOINT configured on Linux'
		}
	} $else {
		return UnsupportedError{
			message: 'push: native remote push is unavailable on this desktop host'
		}
	}
}

// unregister revokes the local push registration and clears cached endpoint state.
pub fn unregister() !bool {
	mut st := unsafe { g_push_state }
	st.mu.lock()
	hook := st.unregister_fn
	st.mu.unlock()
	if f := hook {
		ok := f()!
		if ok {
			st.mu.lock()
			st.active_reg = none
			st.mu.unlock()
		}
		return ok
	}
	$if android {
		rc := unsafe { C.vulpi_push_android_unregister() }
		st.mu.lock()
		st.active_reg = none
		st.mu.unlock()
		return rc == 1
	} $else $if ios {
		rc := unsafe { C.vulpi_push_ios_unregister() }
		st.mu.lock()
		st.active_reg = none
		st.mu.unlock()
		return rc == 1
	} $else $if macos {
		rc := unsafe { C.vulpi_push_ios_unregister() }
		st.mu.lock()
		st.active_reg = none
		st.mu.unlock()
		return rc == 1
	} $else {
		st.mu.lock()
		had := st.active_reg != none
		st.active_reg = none
		st.mu.unlock()
		if had {
			return true
		}
		return UnsupportedError{
			message: 'push: native remote push unregister is unavailable on this host'
		}
	}
}

// get_permission_state queries the OS remote push notification permission state without prompting.
pub fn get_permission_state() !PushPermissionResult {
	mut st := unsafe { g_push_state }
	st.mu.lock()
	hook := st.perm_state_fn
	st.mu.unlock()
	if f := hook {
		return f()!
	}
	$if android {
		rc := unsafe { C.vulpi_push_android_get_permission_state() }
		return permission_result_from_code(rc, 'android')
	} $else $if ios {
		rc := unsafe { C.vulpi_push_ios_get_permission_state() }
		return permission_result_from_code(rc, 'ios')
	} $else $if macos {
		rc := unsafe { C.vulpi_push_ios_get_permission_state() }
		return permission_result_from_code(rc, 'macos')
	} $else {
		return PushPermissionResult{
			state:         PermissionState.unsupported.str()
			granted:       false
			can_ask_again: false
			reason:        'native remote push permissions are only supported on Android, iOS, and macOS'
		}
	}
}

// request_permission prompts the user for OS remote push notification authorization.
pub fn request_permission() !PushPermissionResult {
	mut st := unsafe { g_push_state }
	st.mu.lock()
	hook := st.request_perm_fn
	st.mu.unlock()
	if f := hook {
		return f()!
	}
	$if android {
		rc := unsafe { C.vulpi_push_android_request_permission() }
		return permission_result_from_code(rc, 'android')
	} $else $if ios {
		rc := unsafe { C.vulpi_push_ios_request_permission() }
		return permission_result_from_code(rc, 'ios')
	} $else $if macos {
		rc := unsafe { C.vulpi_push_ios_request_permission() }
		return permission_result_from_code(rc, 'macos')
	} $else {
		return PushPermissionResult{
			state:         PermissionState.unsupported.str()
			granted:       false
			can_ask_again: false
			reason:        'native remote push permissions are only supported on Android, iOS, and macOS'
		}
	}
}

fn permission_result_from_code(rc int, platform string) PushPermissionResult {
	return match rc {
		1 {
			PushPermissionResult{
				state:         PermissionState.granted.str()
				granted:       true
				can_ask_again: false
				reason:        ''
			}
		}
		2 {
			PushPermissionResult{
				state:         PermissionState.denied.str()
				granted:       false
				can_ask_again: false
				reason:        'push notifications denied by ${platform} OS'
			}
		}
		3 {
			PushPermissionResult{
				state:         PermissionState.prompt.str()
				granted:       false
				can_ask_again: true
				reason:        'push notification permission not yet requested'
			}
		}
		else {
			PushPermissionResult{
				state:         PermissionState.unsupported.str()
				granted:       false
				can_ask_again: false
				reason:        'push notification permission bridge unavailable on ${platform}'
			}
		}
	}
}

// get_endpoint returns the currently cached active push registration, or an error if unregistered.
pub fn get_endpoint() !Registration {
	mut st := unsafe { g_push_state }
	st.mu.lock()
	reg := st.active_reg
	st.mu.unlock()
	if r := reg {
		return r
	}
	return error('push: no active registration (call push.register first)')
}

// deliver_incoming validates an incoming or opened push message (including any
// RFC 8291 encrypted envelope) and dispatches it to registered listeners.
pub fn deliver_incoming(msg PushMessage, opened bool) !PushMessage {
	mut clean_env := msg.envelope
	if msg.encrypted {
		clean_env = validate_encrypted_envelope(msg.envelope)!
	}
	transport := if msg.transport.trim_space() != '' {
		parse_transport(msg.transport)!.str()
	} else {
		default_transport()
	}
	ts := if msg.received_at_ms > 0 { msg.received_at_ms } else { time.now().unix_milli() }
	clean_msg := PushMessage{
		id:             msg.id.trim_space()
		title:          msg.title
		body:           msg.body
		data:           msg.data.clone()
		transport:      transport
		encrypted:      msg.encrypted
		envelope:       clean_env
		received_at_ms: ts
	}
	mut st := unsafe { g_push_state }
	st.mu.lock()
	cbs := st.message_cbs.clone()
	st.mu.unlock()
	for cb in cbs {
		cb(clean_msg, opened)
	}
	return clean_msg
}

// notify_token_refreshed updates the cached registration and dispatches a token-refresh event.
pub fn notify_token_refreshed(refresh PushTokenRefresh) ! {
	validated_ep := validate_endpoint(refresh.endpoint, refresh.transport)!
	t := parse_transport(refresh.transport)!.str()
	clean := PushTokenRefresh{
		endpoint:    validated_ep
		token:       if refresh.token.trim_space() != '' {
			refresh.token.trim_space()
		} else {
			validated_ep
		}
		transport:   t
		distributor: refresh.distributor.trim_space()
	}
	mut st := unsafe { g_push_state }
	st.mu.lock()
	st.active_reg = Registration{
		endpoint:         clean.endpoint
		token:            clean.token
		transport:        clean.transport
		distributor:      clean.distributor
		registered_at_ms: time.now().unix_milli()
	}
	cb := st.token_refresh_cb
	st.mu.unlock()
	if f := cb {
		f(clean)
	}
}

fn dispatch_native_token_refresh(endpoint string, token string, transport string, distributor string) {
	notify_token_refreshed(PushTokenRefresh{
		endpoint:    endpoint
		token:       token
		transport:   transport
		distributor: distributor
	}) or {}
}

fn dispatch_native_push_message(id string, title string, body string, transport string, encrypted bool, encoding string, ciphertext string, opened bool) {
	deliver_incoming(PushMessage{
		id:        id
		title:     title
		body:      body
		transport: transport
		encrypted: encrypted
		envelope:  EncryptedEnvelope{
			content_encoding: encoding
			ciphertext:       ciphertext
		}
	}, opened) or {}
}

fn require_any_capability(ctx plugins.PluginContext, caps []string) ! {
	for cap in caps {
		if ctx.has_capability(cap) {
			return
		}
	}
	return error('plugin "push": capability "${caps[0]}" denied by host')
}

// PushPlugin implements `vulpi.plugins.Plugin` for capability-gated remote push notifications.
pub struct PushPlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs a `PushPlugin`.
pub fn new_plugin() PushPlugin {
	return PushPlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.push`.
pub fn (p PushPlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'push'
		version:      '0.1.0'
		capabilities: [
			cap_register,
			cap_receive,
			'push.register',
			'push.unregister',
			'push.get_permission_state',
			'push.request_permission',
			'push.get_endpoint',
			'push.deliver_incoming',
		]
		trusted:      true
		description:  'Native remote push notifications (UnifiedPush, APNs, FCM) with RFC 8291 encrypted payload passthrough'
	}
}

// init initializes `PushPlugin` with its capability-scoped `PluginContext`.
pub fn (mut p PushPlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
	mut c := ctx
	on_token_refresh(TokenRefreshCallback(fn [mut c] (refresh PushTokenRefresh) {
		if c.has_capability(cap_register) || c.has_capability(cap_receive)
			|| c.has_capability('push.register') {
			c.emit(event_token_refreshed, json2.encode(refresh)) or {}
		}
	}))
}

// register_commands registers `push.*` commands on `router`.
pub fn (mut p PushPlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('push: plugin not initialized')
	}
	ctx := p.ctx
	router.register('push.register', fn [ctx] (msg ipc.Message) !string {
		require_any_capability(ctx, [cap_register, 'push.register'])!
		opts := parse_register_options_json(msg.payload)!
		reg := register(opts)!
		return json2.encode(reg)
	})
	router.register('push.unregister', fn [ctx] (_msg ipc.Message) !string {
		require_any_capability(ctx, [cap_register, 'push.unregister'])!
		ok := unregister()!
		return json2.encode({
			'unregistered': ok
		})
	})
	router.register('push.get_permission_state', fn [ctx] (_msg ipc.Message) !string {
		require_any_capability(ctx, [cap_register, 'push.get_permission_state'])!
		res := get_permission_state()!
		return json2.encode(res)
	})
	router.register('push.request_permission', fn [ctx] (_msg ipc.Message) !string {
		require_any_capability(ctx, [cap_register, 'push.request_permission'])!
		res := request_permission()!
		return json2.encode(res)
	})
	router.register('push.get_endpoint', fn [ctx] (_msg ipc.Message) !string {
		require_any_capability(ctx, [cap_register, 'push.get_endpoint'])!
		reg := get_endpoint()!
		return json2.encode(reg)
	})
	router.register('push.deliver_incoming', fn [ctx] (msg ipc.Message) !string {
		require_any_capability(ctx, [cap_receive, 'push.deliver_incoming'])!
		incoming, opened := parse_deliver_incoming_json(msg.payload)!
		clean := deliver_incoming(incoming, opened)!
		mut c := ctx
		ev := if opened { event_opened } else { event_received }
		c.emit(ev, json2.encode(clean)) or {}
		return json2.encode(clean)
	})
}

// shutdown releases `PushPlugin` resources cleanly.
pub fn (mut p PushPlugin) shutdown() ! {
	on_token_refresh(none)
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

// parse_register_options_json parses a JSON payload into `RegisterOptions`.
pub fn parse_register_options_json(raw string) !RegisterOptions {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return RegisterOptions{}
	}
	return json2.decode[RegisterOptions](trimmed) or {
		return InvalidRequestError{
			message: 'push: invalid register options JSON: ${err.msg()}'
		}
	}
}

struct DeliverIncomingPayload {
	id             string
	title          string
	body           string
	data           map[string]string
	transport      string
	encrypted      bool
	envelope       EncryptedEnvelope
	received_at_ms i64
	opened         bool
}

// parse_deliver_incoming_json parses a JSON payload for `push.deliver_incoming`.
pub fn parse_deliver_incoming_json(raw string) !(PushMessage, bool) {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return InvalidRequestError{
			message: 'push: deliver_incoming payload must be a JSON object'
		}
	}
	p := json2.decode[DeliverIncomingPayload](trimmed) or {
		return InvalidRequestError{
			message: 'push: invalid deliver_incoming JSON: ${err.msg()}'
		}
	}
	return PushMessage{
		id:             p.id
		title:          p.title
		body:           p.body
		data:           p.data
		transport:      p.transport
		encrypted:      p.encrypted
		envelope:       p.envelope
		received_at_ms: p.received_at_ms
	}, p.opened
}
