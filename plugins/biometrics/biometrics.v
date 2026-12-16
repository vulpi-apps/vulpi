// Module vulpi.plugins.biometrics provides native biometric authentication
// (`is_available`, `authenticate`) backed by Android `BiometricPrompt` and
// iOS `LocalAuthentication` (`LAContext`), failing closed on desktop hosts.
module biometrics

import json2
import sync
import vulpi.ipc
import vulpi.plugins

// BiometricAvailability reports device biometric capability and enrollment state.
pub struct BiometricAvailability {
pub:
	// available is true when biometrics can currently authenticate the user.
	available bool
	// enrolled is true when biometric credentials are enrolled on the device.
	enrolled bool
	// biometry_type identifies the sensor (`none`, `fingerprint`, `face_id`, `touch_id`, `optic_id`, `biometric`).
	biometry_type string = 'none'
	// reason explains unavailability when `available` is false.
	reason string
}

// AuthRequest configures a native biometric authentication prompt.
pub struct AuthRequest {
pub:
	// reason is the user-visible prompt justification displayed by the OS dialog.
	reason string
	// allow_device_credential optionally permits PIN/passcode fallback when allowed by OS policy.
	allow_device_credential bool
}

// AuthResult describes the outcome of a biometric authentication prompt.
pub struct AuthResult {
pub:
	// authenticated is true iff the OS confirmed biometric or credential verification.
	authenticated bool
	// cancelled is true when the user or system dismissed the prompt.
	cancelled bool
	// error_code holds a machine-readable failure code when `authenticated` is false.
	error_code string
	// message holds a diagnostic message when authentication fails.
	message string
}

// UnsupportedError is returned on hosts without biometric authentication hardware/APIs.
pub struct UnsupportedError {
	Error
pub:
	// message describes why biometrics are unavailable.
	message string
}

// msg returns the error message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidRequestError is returned when `AuthRequest` parameters are invalid.
pub struct InvalidRequestError {
	Error
pub:
	// message describes the invalid request.
	message string
}

// msg returns the error message.
pub fn (e InvalidRequestError) msg() string {
	return e.message
}

// BiometricsDriver abstracts native biometric queries and prompts for deterministic tests.
pub type BiometricsAvailFn = fn () BiometricAvailability

// BiometricsAuthFn abstracts native biometric prompt execution for deterministic tests.
pub type BiometricsAuthFn = fn (req AuthRequest) !AuthResult

struct BiometricsHookState {
mut:
	mu       sync.Mutex
	avail_fn ?BiometricsAvailFn
	auth_fn  ?BiometricsAuthFn
}

const g_biometrics_state = &BiometricsHookState{}

// set_driver_for_test installs or clears mock biometric callbacks (pass `none` to restore defaults).
pub fn set_driver_for_test(avail_fn ?BiometricsAvailFn, auth_fn ?BiometricsAuthFn) {
	mut st := unsafe { g_biometrics_state }
	st.mu.lock()
	st.avail_fn = avail_fn
	st.auth_fn = auth_fn
	st.mu.unlock()
}

// validate_auth_request validates `req`, requiring a non-empty prompt `reason`.
pub fn validate_auth_request(req AuthRequest) !AuthRequest {
	reason := req.reason.trim_space()
	if reason == '' {
		return InvalidRequestError{
			message: 'biometrics: reason must not be empty'
		}
	}
	if reason.len > 256 || reason.contains('\0') || reason.contains('\r') || reason.contains('\n') {
		return InvalidRequestError{
			message: 'biometrics: reason contains invalid characters or exceeds 256 bytes'
		}
	}
	return AuthRequest{
		reason:                  reason
		allow_device_credential: req.allow_device_credential
	}
}

// is_available queries whether device biometric authentication is available and enrolled.
pub fn is_available() BiometricAvailability {
	mut st := unsafe { g_biometrics_state }
	st.mu.lock()
	hook := st.avail_fn
	st.mu.unlock()
	if f := hook {
		return f()
	}
	$if android {
		rc := unsafe { C.vulpi_biometrics_android_available() }
		return match rc {
			1 {
				BiometricAvailability{
					available:     true
					enrolled:      true
					biometry_type: 'biometric'
				}
			}
			2 {
				BiometricAvailability{
					available:     false
					enrolled:      false
					biometry_type: 'biometric'
					reason:        'no biometric credentials enrolled'
				}
			}
			else {
				BiometricAvailability{
					available:     false
					enrolled:      false
					biometry_type: 'none'
					reason:        'biometrics unavailable on this device'
				}
			}
		}
	} $else $if ios {
		mut bt := 0
		rc := unsafe { C.vulpi_biometrics_ios_available(&bt) }
		btype := match bt {
			1 { 'touch_id' }
			2 { 'face_id' }
			3 { 'optic_id' }
			else { 'none' }
		}
		return match rc {
			1 {
				BiometricAvailability{
					available:     true
					enrolled:      true
					biometry_type: btype
				}
			}
			2 {
				BiometricAvailability{
					available:     false
					enrolled:      false
					biometry_type: btype
					reason:        'no biometric credentials enrolled'
				}
			}
			else {
				BiometricAvailability{
					available:     false
					enrolled:      false
					biometry_type: btype
					reason:        'biometrics unavailable on this device'
				}
			}
		}
	} $else {
		return BiometricAvailability{
			available:     false
			enrolled:      false
			biometry_type: 'none'
			reason:        'biometrics are only supported on Android and iOS'
		}
	}
}

// authenticate prompts the user for native biometric verification, failing closed on desktop.
pub fn authenticate(req AuthRequest) !AuthResult {
	clean := validate_auth_request(req)!
	mut st := unsafe { g_biometrics_state }
	st.mu.lock()
	hook := st.auth_fn
	st.mu.unlock()
	if f := hook {
		return f(clean)!
	}
	$if android {
		rc := unsafe {
			C.vulpi_biometrics_android_authenticate(&char(clean.reason.str),
				if clean.allow_device_credential { 1 } else { 0 })
		}
		return match rc {
			1 {
				AuthResult{
					authenticated: true
				}
			}
			2 {
				AuthResult{
					authenticated: false
					cancelled:     true
					error_code:    'user_cancelled'
					message:       'biometric prompt cancelled'
				}
			}
			else {
				AuthResult{
					authenticated: false
					error_code:    'auth_failed'
					message:       'biometric authentication failed or unavailable'
				}
			}
		}
	} $else $if ios {
		rc := unsafe {
			C.vulpi_biometrics_ios_authenticate(&char(clean.reason.str),
				if clean.allow_device_credential { 1 } else { 0 })
		}
		return match rc {
			1 {
				AuthResult{
					authenticated: true
				}
			}
			2 {
				AuthResult{
					authenticated: false
					cancelled:     true
					error_code:    'user_cancelled'
					message:       'biometric prompt cancelled'
				}
			}
			else {
				AuthResult{
					authenticated: false
					error_code:    'auth_failed'
					message:       'biometric authentication failed or unavailable'
				}
			}
		}
	} $else {
		return UnsupportedError{
			message: 'biometrics: native biometric authentication is only supported on Android and iOS'
		}
	}
}

// BiometricsPlugin implements `vulpi.plugins.Plugin` for mobile biometric authentication.
pub struct BiometricsPlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs a `BiometricsPlugin`.
pub fn new_plugin() BiometricsPlugin {
	return BiometricsPlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.biometrics`.
pub fn (p BiometricsPlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'biometrics'
		version:      '0.1.0'
		capabilities: ['biometrics.is_available', 'biometrics.authenticate']
		trusted:      true
		description:  'Mobile biometric hardware availability and OS authentication prompt'
	}
}

// init initializes `BiometricsPlugin` with its capability-scoped `PluginContext`.
pub fn (mut p BiometricsPlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
}

// register_commands registers `biometrics.is_available` and `biometrics.authenticate` on `router`.
pub fn (mut p BiometricsPlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('biometrics: plugin not initialized')
	}
	ctx := p.ctx
	router.register('biometrics.is_available', fn [ctx] (_msg ipc.Message) !string {
		ctx.require('biometrics.is_available')!
		return json2.encode(is_available())
	})
	router.register('biometrics.authenticate', fn [ctx] (msg ipc.Message) !string {
		ctx.require('biometrics.authenticate')!
		parsed := parse_auth_payload(msg.payload)
		res := authenticate(parsed)!
		return json2.encode(res)
	})
}

// shutdown releases `BiometricsPlugin` resources cleanly.
pub fn (mut p BiometricsPlugin) shutdown() ! {
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

fn parse_auth_payload(raw string) AuthRequest {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return AuthRequest{}
	}
	any := json2.decode[json2.Any](trimmed) or { return AuthRequest{} }
	m := any.as_map()
	reason := if v := m['reason'] {
		if v is string { v } else { '' }
	} else {
		''
	}
	allow_cred := if v := m['allow_device_credential'] {
		match v {
			bool { v }
			else { false }
		}
	} else {
		false
	}
	return AuthRequest{
		reason:                  reason
		allow_device_credential: allow_cred
	}
}
