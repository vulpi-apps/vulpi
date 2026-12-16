// Module vulpi.plugins.keyboard provides soft-keyboard visibility control,
// viewport resize mode configuration, and height/visibility event hooks
// (`keyboard:will_show` / `keyboard:will_hide`) backed by Android
// `WindowInsets.Type.ime()` / `InputMethodManager` and iOS
// `UIKeyboardWillShowNotification`, failing closed on desktop hosts.
module keyboard

import json2
import sync
import vulpi.ipc
import vulpi.plugins

// ResizeMode controls how the mobile WebView container responds to the soft keyboard.
pub enum ResizeMode {
	// native lets the OS resize the native window/activity (`adjustResize`).
	native
	// body adjusts document body CSS height/padding.
	body
	// ionic adjusts viewport container height for hybrid frameworks.
	ionic
	// none leaves layout untouched and relies on JS `keyboard:will_show` events.
	none
}

// KeyboardEvent describes a soft-keyboard visibility/height transition.
pub struct KeyboardEvent {
pub:
	// visible is true for `keyboard:will_show` and false for `keyboard:will_hide`.
	visible bool
	// height_px is the soft keyboard height in logical pixels (`0` when hidden).
	height_px int
	// duration_ms is the OS keyboard animation duration in milliseconds.
	duration_ms int
}

// KeyboardEventCallback receives soft-keyboard transition events.
pub type KeyboardEventCallback = fn (ev KeyboardEvent)

// KeyboardActionFn abstracts `show` and `hide` for deterministic unit tests.
pub type KeyboardActionFn = fn () !

// KeyboardResizeFn abstracts `set_resize_mode` for deterministic unit tests.
pub type KeyboardResizeFn = fn (mode ResizeMode) !

// UnsupportedError is returned on hosts without a mobile soft-keyboard API.
pub struct UnsupportedError {
	Error
pub:
	// message describes why soft-keyboard control is unavailable.
	message string
}

// msg returns the error message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidRequestError is returned when a resize mode or JSON payload is invalid.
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

struct KeyboardHookState {
mut:
	mu           sync.Mutex
	show_fn      ?KeyboardActionFn
	hide_fn      ?KeyboardActionFn
	resize_fn    ?KeyboardResizeFn
	event_cb     ?KeyboardEventCallback
	native_bound bool
}

const g_keyboard_state = &KeyboardHookState{}

// set_driver_for_test installs or clears mock keyboard callbacks (pass `none` to restore defaults).
pub fn set_driver_for_test(show_fn ?KeyboardActionFn, hide_fn ?KeyboardActionFn, resize_fn ?KeyboardResizeFn) {
	mut st := unsafe { g_keyboard_state }
	st.mu.lock()
	st.show_fn = show_fn
	st.hide_fn = hide_fn
	st.resize_fn = resize_fn
	st.mu.unlock()
}

// set_event_callback registers or clears a listener for native soft-keyboard transitions.
pub fn set_event_callback(cb ?KeyboardEventCallback) {
	mut st := unsafe { g_keyboard_state }
	st.mu.lock()
	st.event_cb = cb
	if cb != none && !st.native_bound {
		$if android {
			unsafe { C.vulpi_keyboard_android_set_callback(voidptr(android_keyboard_event_cb)) }
		} $else $if ios {
			unsafe { C.vulpi_keyboard_ios_set_callback(voidptr(ios_keyboard_event_cb)) }
		}
		st.native_bound = true
	}
	st.mu.unlock()
}

// emit_keyboard_event_for_test triggers the registered keyboard event callback in tests.
pub fn emit_keyboard_event_for_test(ev KeyboardEvent) {
	dispatch_native_keyboard_event(ev)
}

fn dispatch_native_keyboard_event(ev KeyboardEvent) {
	mut st := unsafe { g_keyboard_state }
	st.mu.lock()
	cb := st.event_cb
	st.mu.unlock()
	if f := cb {
		f(ev)
	}
}

// parse_resize_mode parses a string into `ResizeMode`.
pub fn parse_resize_mode(raw string) !ResizeMode {
	return match raw.trim_space().to_lower() {
		'native' { ResizeMode.native }
		'body' { ResizeMode.body }
		'ionic' { ResizeMode.ionic }
		'none' { ResizeMode.none }
		else {
			InvalidRequestError{
				message: 'keyboard: unknown resize mode "${raw}" (want native, body, ionic, or none)'
			}
		}
	}
}

// resize_mode_name returns the canonical string name for `mode`.
pub fn resize_mode_name(mode ResizeMode) string {
	return match mode {
		.native { 'native' }
		.body { 'body' }
		.ionic { 'ionic' }
		.none { 'none' }
	}
}

// show displays the soft keyboard on mobile devices.
pub fn show() ! {
	mut st := unsafe { g_keyboard_state }
	st.mu.lock()
	hook := st.show_fn
	st.mu.unlock()
	if f := hook {
		f()!
		return
	}
	$if android {
		rc := unsafe { C.vulpi_keyboard_android_show() }
		if rc != 1 {
			return error('keyboard: failed to show Android soft keyboard')
		}
	} $else $if ios {
		rc := unsafe { C.vulpi_keyboard_ios_show() }
		if rc != 1 {
			return error('keyboard: failed to show iOS soft keyboard')
		}
	} $else {
		return UnsupportedError{
			message: 'keyboard: soft keyboard control is only supported on Android and iOS'
		}
	}
}

// hide dismisses the soft keyboard on mobile devices.
pub fn hide() ! {
	mut st := unsafe { g_keyboard_state }
	st.mu.lock()
	hook := st.hide_fn
	st.mu.unlock()
	if f := hook {
		f()!
		return
	}
	$if android {
		rc := unsafe { C.vulpi_keyboard_android_hide() }
		if rc != 1 {
			return error('keyboard: failed to hide Android soft keyboard')
		}
	} $else $if ios {
		rc := unsafe { C.vulpi_keyboard_ios_hide() }
		if rc != 1 {
			return error('keyboard: failed to hide iOS soft keyboard')
		}
	} $else {
		return UnsupportedError{
			message: 'keyboard: soft keyboard control is only supported on Android and iOS'
		}
	}
}

// set_resize_mode configures how the mobile viewport reacts to keyboard presentation.
pub fn set_resize_mode(mode ResizeMode) ! {
	mut st := unsafe { g_keyboard_state }
	st.mu.lock()
	hook := st.resize_fn
	st.mu.unlock()
	if f := hook {
		f(mode)!
		return
	}
	code := match mode {
		.native { 0 }
		.body { 1 }
		.ionic { 2 }
		.none { 3 }
	}
	$if android {
		rc := unsafe { C.vulpi_keyboard_android_set_resize_mode(code) }
		if rc != 1 {
			return error('keyboard: failed to set Android resize mode')
		}
	} $else $if ios {
		rc := unsafe { C.vulpi_keyboard_ios_set_resize_mode(code) }
		if rc != 1 {
			return error('keyboard: failed to set iOS resize mode')
		}
	} $else {
		return UnsupportedError{
			message: 'keyboard: soft keyboard resize mode is only supported on Android and iOS'
		}
	}
}

// KeyboardPlugin implements `vulpi.plugins.Plugin` for mobile soft keyboard control.
pub struct KeyboardPlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs a `KeyboardPlugin`.
pub fn new_plugin() KeyboardPlugin {
	return KeyboardPlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.keyboard`.
pub fn (p KeyboardPlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'keyboard'
		version:      '0.1.0'
		capabilities: ['keyboard.show', 'keyboard.hide', 'keyboard.set_resize_mode']
		trusted:      true
		description:  'Mobile soft-keyboard visibility, resize mode, and height events'
	}
}

// init initializes `KeyboardPlugin` with its capability-scoped `PluginContext`.
pub fn (mut p KeyboardPlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
	mut c := ctx
	set_event_callback(KeyboardEventCallback(fn [mut c] (ev KeyboardEvent) {
		ev_name := if ev.visible { 'keyboard:will_show' } else { 'keyboard:will_hide' }
		c.emit(ev_name, json2.encode(ev)) or {}
	}))
}

// register_commands registers `keyboard.show`, `keyboard.hide`, and `keyboard.set_resize_mode`.
pub fn (mut p KeyboardPlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('keyboard: plugin not initialized')
	}
	ctx := p.ctx
	router.register('keyboard.show', fn [ctx] (_msg ipc.Message) !string {
		ctx.require('keyboard.show')!
		show()!
		return '{"ok":true}'
	})
	router.register('keyboard.hide', fn [ctx] (_msg ipc.Message) !string {
		ctx.require('keyboard.hide')!
		hide()!
		return '{"ok":true}'
	})
	router.register('keyboard.set_resize_mode', fn [ctx] (msg ipc.Message) !string {
		ctx.require('keyboard.set_resize_mode')!
		mode_str := parse_resize_mode_payload(msg.payload)
		mode := parse_resize_mode(mode_str)!
		set_resize_mode(mode)!
		return json2.encode({
			'mode': resize_mode_name(mode)
		})
	})
}

// shutdown releases `KeyboardPlugin` resources cleanly.
pub fn (mut p KeyboardPlugin) shutdown() ! {
	set_event_callback(none)
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

fn parse_resize_mode_payload(raw string) string {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return ''
	}
	if !trimmed.starts_with('{') {
		return trimmed
	}
	any := json2.decode[json2.Any](trimmed) or { return '' }
	m := any.as_map()
	if v := m['mode'] {
		if v is string {
			return v
		}
	}
	return ''
}
