// Native desktop notification submission and click activation for trusted host code.
module webview

import sync
import x.json2

// notification_activated_event is the bridge event emitted when a user activates a notification.
pub const notification_activated_event = 'notification:activated'

// NotificationOptions contains the plain-text notification content.
pub struct NotificationOptions {
pub:
	// title is the visible heading.
	title string
	// body is the visible message.
	body string
	// id is an optional stable application identifier echoed on click activation.
	id string
	// action_label is an optional action button label (e.g. `Open`).
	action_label string
	// app_name optionally overrides the OS notification application name for this call.
	app_name string
}

// NotificationActivatedEvent describes a user click/activation of a desktop notification.
pub struct NotificationActivatedEvent {
pub:
	// id is the notification identifier (`NotificationOptions.id` or native ID).
	id string
	// action is the invoked action identifier (`default` for primary click).
	action string
	// activation_token is the Linux/Wayland `xdg-activation` token when supplied.
	activation_token string
}

// NotificationActivatedCallback receives desktop notification click/activation events.
pub type NotificationActivatedCallback = fn (ev NotificationActivatedEvent)

@[heap]
struct NotificationHub {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	callbacks []NotificationActivatedCallback
	next_id   u64 = 1
}

const g_notif_hub = &NotificationHub{
	mu: sync.new_mutex()
}

// on_notification_activated registers a callback invoked when a notification is clicked.
pub fn on_notification_activated(cb NotificationActivatedCallback) {
	if cb == unsafe { nil } {
		return
	}
	mut hub := g_notif_hub
	hub.mu.lock()
	defer { hub.mu.unlock() }
	hub.callbacks << cb
}

// clear_notification_callbacks removes all registered activation callbacks.
pub fn clear_notification_callbacks() {
	mut hub := g_notif_hub
	hub.mu.lock()
	defer { hub.mu.unlock() }
	hub.callbacks.clear()
}

// set_notification_focus_window registers the native window handle raised on
// notification activation (used on Wayland with `xdg-activation` startup IDs).
pub fn set_notification_focus_window(window_handle voidptr) {
	$if linux || darwin || windows {
		native_notification_set_focus_window(window_handle)
	}
}

// set_notification_app_name sets the desktop notification application name
// reported to the OS notification daemon (defaults to `'Vulpi'`).
pub fn set_notification_app_name(name string) {
	trimmed := name.trim_space()
	if trimmed.contains('\x00') || trimmed.len > 127 {
		return
	}
	$if linux || darwin || windows {
		native_notification_set_app_name(if trimmed != '' { trimmed } else { 'Vulpi' })
	}
}

fn notification_app_name() string {
	$if linux || darwin || windows {
		return native_notification_get_app_name()
	} $else {
		return 'Vulpi'
	}
}

// bridge_notification_activated_script builds a `window.__vulpi__.emit` call for `ev`.
pub fn bridge_notification_activated_script(ev NotificationActivatedEvent) string {
	return bridge_emit_script(notification_activated_event, json2.encode(ev))
}

fn dispatch_notification_activated(ev NotificationActivatedEvent) {
	mut hub := g_notif_hub
	hub.mu.lock()
	cbs := hub.callbacks.clone()
	hub.mu.unlock()
	for cb in cbs {
		if cb != unsafe { nil } {
			cb(ev)
		}
	}
}

fn next_notification_id(requested string) string {
	trimmed := requested.trim_space()
	if trimmed != '' {
		return trimmed
	}
	mut hub := g_notif_hub
	hub.mu.lock()
	id := hub.next_id
	hub.next_id++
	hub.mu.unlock()
	return 'notif-${id}'
}

// NotificationState describes submission, not whether the user saw it.
pub enum NotificationState {
	pending
	submitted
	failed
}

// NotificationTicket owns the native submission state. Do not copy it.
// Keep it alive until submission completes; on Windows keep it alive
// while the balloon is visible. All methods are main-thread-only.
pub struct NotificationTicket {
mut:
	handle voidptr
	// id is the resolved notification identifier for this ticket.
	id string
}

// notification_id returns the resolved identifier associated with this ticket.
pub fn (ticket NotificationTicket) notification_id() string {
	return ticket.id
}

fn (opts NotificationOptions) validate() ! {
	if opts.title.trim_space() == '' || opts.body.trim_space() == ''
		|| opts.title.len > 256 || opts.body.len > 4096 || opts.title.contains('\x00')
		|| opts.body.contains('\x00') || opts.id.contains('\x00') || opts.id.len > 255
		|| opts.action_label.contains('\x00') || opts.action_label.len > 128
		|| opts.app_name.contains('\x00') || opts.app_name.len > 127 {
		return InvalidConfigError{
			message: 'webview: invalid notification title or body'
		}
	}
}

// show_notification submits a plain-text notification to the desktop.
// On macOS it requests authorization asynchronously. Keep the UI event
// loop running. No page permission is granted by this host API.
pub fn show_notification(opts NotificationOptions) !NotificationTicket {
	opts.validate()!
	$if linux || darwin || windows {
		return native_notification_show(opts)
	} $else {
		return UnsupportedError{
			message: 'webview: native notifications are unsupported on this platform'
		}
	}
}

// state reports whether the OS accepted the request or it failed.
// A closed ticket has no submission state and returns an error.
pub fn (ticket NotificationTicket) state() !NotificationState {
	if ticket.handle == unsafe { nil } {
		return BackendError{
			message: 'webview: notification ticket is closed'
		}
	}
	$if linux || darwin || windows {
		return native_notification_state(ticket.handle)
	} $else {
		return UnsupportedError{
			message: 'webview: native notifications are unsupported on this platform'
		}
	}
}

// close releases the ticket. Idempotent. Closing does not retract a
// previously submitted Linux or macOS notification. Windows removes the
// temporary notification icon and may dismiss its balloon.
pub fn (mut ticket NotificationTicket) close() {
	if ticket.handle == unsafe { nil } {
		return
	}
	$if linux || darwin || windows {
		native_notification_close(ticket.handle)
	}
	ticket.handle = unsafe { nil }
}
