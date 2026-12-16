// Module vulpi.plugins.haptics provides cross-platform mobile haptic feedback
// (`impact`, `notification`, `selection`, `vibrate`) with typed fail-closed
// `UnsupportedError` on desktop targets.
module haptics

import json2
import sync
import vulpi.ipc
import vulpi.plugins

// ImpactStyle selects the tactile collision strength for `impact`.
pub enum ImpactStyle {
	light
	medium
	heavy
	soft
	rigid
}

// NotificationType selects the semantic haptic feedback pattern for `notification`.
pub enum NotificationType {
	success
	warning
	error
}

// UnsupportedError is returned on hosts without haptic hardware/support.
pub struct UnsupportedError {
	Error
pub:
	// message describes why haptic feedback is unavailable.
	message string
}

// msg returns the error message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidArgumentError is returned when haptic inputs are invalid.
pub struct InvalidArgumentError {
	Error
pub:
	// message describes the invalid argument.
	message string
}

// msg returns the error message.
pub fn (e InvalidArgumentError) msg() string {
	return e.message
}

// HapticDriver abstracts native haptic dispatch for deterministic testing.
pub type HapticDriver = fn (kind int, duration_ms int) !

struct HapticsHookState {
mut:
	mu     sync.Mutex
	driver ?HapticDriver
}

const g_haptics_state = &HapticsHookState{}

// set_driver_for_test installs or clears a custom `HapticDriver` (pass `none` to restore default).
pub fn set_driver_for_test(driver ?HapticDriver) {
	mut st := unsafe { g_haptics_state }
	st.mu.lock()
	st.driver = driver
	st.mu.unlock()
}

// parse_impact_style parses `'light'`, `'medium'`, `'heavy'`, `'soft'`, or `'rigid'`.
pub fn parse_impact_style(raw string) !ImpactStyle {
	norm := raw.trim_space().to_lower()
	return match norm {
		'', 'medium' { ImpactStyle.medium }
		'light' { ImpactStyle.light }
		'heavy' { ImpactStyle.heavy }
		'soft' { ImpactStyle.soft }
		'rigid' { ImpactStyle.rigid }
		else {
			InvalidArgumentError{
				message: 'haptics: unknown impact style "${raw}"'
			}
		}
	}
}

// parse_notification_type parses `'success'`, `'warning'`, or `'error'`.
pub fn parse_notification_type(raw string) !NotificationType {
	norm := raw.trim_space().to_lower()
	return match norm {
		'', 'success' { NotificationType.success }
		'warning' { NotificationType.warning }
		'error' { NotificationType.error }
		else {
			InvalidArgumentError{
				message: 'haptics: unknown notification type "${raw}"'
			}
		}
	}
}

fn dispatch_haptic(kind int, duration_ms int) ! {
	mut st := unsafe { g_haptics_state }
	st.mu.lock()
	driver := st.driver
	st.mu.unlock()
	if fn_driver := driver {
		fn_driver(kind, duration_ms)!
		return
	}
	$if android {
		if unsafe { C.vulpi_haptics_android_trigger(kind, duration_ms) } != 0 {
			return
		}
		return UnsupportedError{
			message: 'haptics: Android Activity bridge is not attached'
		}
	} $else $if ios {
		if unsafe { C.vulpi_haptics_ios_trigger(kind, duration_ms) } != 0 {
			return
		}
		return UnsupportedError{
			message: 'haptics: iOS feedback generator unavailable'
		}
	} $else {
		return UnsupportedError{
			message: 'haptics: tactile feedback is only supported on Android and iOS'
		}
	}
}

// impact triggers an impact haptic pulse of `style`.
pub fn impact(style ImpactStyle) ! {
	code := match style {
		.light { 0 }
		.medium { 1 }
		.heavy { 2 }
		.soft { 3 }
		.rigid { 4 }
	}
	dispatch_haptic(code, 0)!
}

// notification triggers a semantic notification haptic (`success`, `warning`, `error`).
pub fn notification(kind NotificationType) ! {
	code := match kind {
		.success { 10 }
		.warning { 11 }
		.error { 12 }
	}
	dispatch_haptic(code, 0)!
}

// selection triggers a subtle selection-change tick haptic.
pub fn selection() ! {
	dispatch_haptic(20, 0)!
}

// vibrate vibrates the device for `duration_ms` milliseconds (`1..5000`).
pub fn vibrate(duration_ms int) ! {
	if duration_ms <= 0 || duration_ms > 5000 {
		return InvalidArgumentError{
			message: 'haptics: duration_ms must be between 1 and 5000, got ${duration_ms}'
		}
	}
	dispatch_haptic(30, duration_ms)!
}

// HapticsPlugin implements `vulpi.plugins.Plugin` for mobile haptic feedback.
pub struct HapticsPlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs a `HapticsPlugin`.
pub fn new_plugin() HapticsPlugin {
	return HapticsPlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.haptics`.
pub fn (p HapticsPlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'haptics'
		version:      '0.1.0'
		capabilities: ['haptics.impact', 'haptics.notification', 'haptics.selection', 'haptics.vibrate']
		trusted:      true
		description:  'Mobile tactile impact, notification, selection, and vibration haptics'
	}
}

// init initializes `HapticsPlugin` with its capability-scoped `PluginContext`.
pub fn (mut p HapticsPlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
}

// register_commands registers `haptics.*` handlers on `router`.
pub fn (mut p HapticsPlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('haptics: plugin not initialized')
	}
	ctx := p.ctx
	router.register('haptics.impact', fn [ctx] (msg ipc.Message) !string {
		ctx.require('haptics.impact')!
		style_raw := json_field_str(msg.payload, 'style')
		st := parse_impact_style(style_raw)!
		impact(st)!
		return '{"ok":true}'
	})
	router.register('haptics.notification', fn [ctx] (msg ipc.Message) !string {
		ctx.require('haptics.notification')!
		type_raw := json_field_str(msg.payload, 'type')
		nt := parse_notification_type(type_raw)!
		notification(nt)!
		return '{"ok":true}'
	})
	router.register('haptics.selection', fn [ctx] (_msg ipc.Message) !string {
		ctx.require('haptics.selection')!
		selection()!
		return '{"ok":true}'
	})
	router.register('haptics.vibrate', fn [ctx] (msg ipc.Message) !string {
		ctx.require('haptics.vibrate')!
		dur := json_field_int(msg.payload, 'duration_ms', 40)
		vibrate(dur)!
		return '{"ok":true}'
	})
}

// shutdown releases `HapticsPlugin` resources cleanly.
pub fn (mut p HapticsPlugin) shutdown() ! {
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

fn json_field_str(raw string, key string) string {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return ''
	}
	any := json2.decode[json2.Any](trimmed) or { return '' }
	m := any.as_map()
	v := m[key] or { return '' }
	return if v is string { v } else { '' }
}

fn json_field_int(raw string, key string, fallback int) int {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return fallback
	}
	any := json2.decode[json2.Any](trimmed) or { return fallback }
	m := any.as_map()
	v := m[key] or { return fallback }
	match v {
		int { return v }
		i64 { return int(v) }
		f64 { return int(v) }
		else { return fallback }
	}
}
