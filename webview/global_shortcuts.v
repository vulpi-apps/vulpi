// Explicitly registered system-wide keyboard shortcuts.
module webview

import sync

// ShortcutOptions identifies one user-facing keyboard shortcut.
pub struct ShortcutOptions {
pub:
	// id is a stable, nonempty ASCII identifier for the action.
	id string
	// description explains the action in desktop permission dialogs.
	description string
	// key is A-Z, 0-9 or F1-F11 (uppercase).
	key string
	// ctrl requires Control.
	ctrl bool
	// alt requires Alt/Option.
	alt bool
	// shift requires Shift.
	shift bool
	// meta requires Super/Command/Windows.
	meta bool
}

// ShortcutState describes the native registration state.
pub enum ShortcutState {
	pending
	registered
	failed
}

// ShortcutEventState distinguishes key press from key release for callbacks.
pub enum ShortcutEventState {
	pressed
	released
}

// ShortcutCallback receives main-thread global shortcut activation events.
pub type ShortcutCallback = fn (id string, state ShortcutEventState)

@[heap]
struct ShortcutCallbackSlot {
	cb ShortcutCallback = unsafe { nil }
}

@[heap]
struct ShortcutSlotRegistry {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	slots map[u64]&ShortcutCallbackSlot
}

const g_shortcut_slots = &ShortcutSlotRegistry{
	mu: sync.new_mutex()
}

fn retain_shortcut_slot(cb ShortcutCallback) voidptr {
	slot := &ShortcutCallbackSlot{
		cb: cb
	}
	key := u64(voidptr(slot))
	mut reg := unsafe { g_shortcut_slots }
	reg.mu.lock()
	reg.slots[key] = slot
	reg.mu.unlock()
	return voidptr(slot)
}

fn release_shortcut_slot(slot_ptr voidptr) {
	if slot_ptr == unsafe { nil } {
		return
	}
	key := u64(slot_ptr)
	mut reg := unsafe { g_shortcut_slots }
	reg.mu.lock()
	reg.slots.delete(key)
	reg.mu.unlock()
}

fn dispatch_shortcut_callback(slot_ptr voidptr, id string, state ShortcutEventState) {
	if slot_ptr == unsafe { nil } {
		return
	}
	key := u64(slot_ptr)
	mut reg := unsafe { g_shortcut_slots }
	reg.mu.lock()
	slot := reg.slots[key] or {
		reg.mu.unlock()
		return
	}
	cb := slot.cb
	reg.mu.unlock()
	if cb != unsafe { nil } {
		cb(id, state)
	}
}

// GlobalShortcut owns one registration. Do not copy it. Call all
// methods and close on the UI thread that registered the shortcut.
pub struct GlobalShortcut {
mut:
	handle  voidptr
	cb_slot voidptr
}

fn (opts ShortcutOptions) modifier_mask() int {
	mut mask := 0
	if opts.ctrl {
		mask |= 1
	}
	if opts.alt {
		mask |= 2
	}
	if opts.shift {
		mask |= 4
	}
	if opts.meta {
		mask |= 8
	}
	return mask
}

fn (opts ShortcutOptions) validate() ! {
	if opts.id == '' || opts.id.len > 64 {
		return InvalidConfigError{
			message: 'webview: shortcut id must contain 1 to 64 ASCII identifier characters'
		}
	}
	for ch in opts.id {
		if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
			|| (ch >= `0` && ch <= `9`) || ch == `_` || ch == `-`) {
			return InvalidConfigError{
				message: 'webview: invalid shortcut id'
			}
		}
	}
	if opts.description.trim_space() == '' || opts.description.len > 256
		|| opts.description.contains('\x00') {
		return InvalidConfigError{
			message: 'webview: invalid shortcut description'
		}
	}
	if !opts.ctrl && !opts.alt && !opts.meta {
		return InvalidConfigError{
			message: 'webview: shortcut needs Control, Alt or Meta'
		}
	}
	if opts.key.len == 1 {
		ch := opts.key[0]
		if (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`) {
			return
		}
	}
	if opts.key in ['F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11'] {
		return
	}
	return InvalidConfigError{
		message: 'webview: unsupported shortcut key'
	}
}

// register_global_shortcut requests one explicit native hotkey.
// Linux uses the consent-based GlobalShortcuts portal, which may return
// pending until the user decides. No general keyboard events are exposed.
pub fn register_global_shortcut(opts ShortcutOptions) !GlobalShortcut {
	opts.validate()!
	$if linux || darwin || windows {
		return native_shortcut_register(opts)
	} $else {
		return UnsupportedError{
			message: 'webview: global shortcuts are unsupported on this platform'
		}
	}
}

// register_global_shortcut_with_callback requests one explicit native hotkey
// and invokes `cb` directly on the main UI thread when pressed or released,
// without requiring polling.
pub fn register_global_shortcut_with_callback(opts ShortcutOptions, cb ShortcutCallback) !GlobalShortcut {
	opts.validate()!
	$if linux || darwin || windows {
		slot := retain_shortcut_slot(cb)
		return native_shortcut_register_with_callback(opts, slot) or {
			release_shortcut_slot(slot)
			return err
		}
	} $else {
		return UnsupportedError{
			message: 'webview: global shortcuts are unsupported on this platform'
		}
	}
}

// state reports pending, registered or failed. A failed registration
// may mean denial, revocation, an unavailable desktop or a key conflict.
pub fn (shortcut GlobalShortcut) state() !ShortcutState {
	if shortcut.handle == unsafe { nil } {
		return BackendError{
			message: 'webview: global shortcut is closed'
		}
	}
	$if linux || darwin || windows {
		return native_shortcut_state(shortcut.handle)
	} $else {
		return UnsupportedError{
			message: 'webview: global shortcuts are unsupported on this platform'
		}
	}
}

// take_activation consumes a pending activation of this registered hotkey.
// The host should call it from a UI timer; repeated activations coalesce.
// It never returns unrelated keyboard events or keypress contents.
pub fn (shortcut GlobalShortcut) take_activation() !bool {
	if shortcut.state()! != .registered {
		return false
	}
	$if linux || darwin || windows {
		return native_shortcut_take(shortcut.handle)
	} $else {
		return false
	}
}

// close unregisters the hotkey, cancels a pending portal request and
// releases the native handle. It is idempotent.
pub fn (mut shortcut GlobalShortcut) close() {
	if shortcut.handle == unsafe { nil } {
		release_shortcut_slot(shortcut.cb_slot)
		shortcut.cb_slot = unsafe { nil }
		return
	}
	$if linux || darwin || windows {
		native_shortcut_close(shortcut.handle)
	}
	release_shortcut_slot(shortcut.cb_slot)
	shortcut.cb_slot = unsafe { nil }
	shortcut.handle = unsafe { nil }
}
