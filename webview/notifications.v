// Native desktop notification submission and click activation for trusted host code.
module webview

import sync
import x.json2

// notification_activated_event is the bridge event emitted when a user activates a notification.
pub const notification_activated_event = 'notification:activated'

// notification_closed_event is the bridge event emitted when a desktop notification closes (`DESK-2`).
pub const notification_closed_event = 'notification:closed'

// notification_state_event is the bridge event emitted once an asynchronous
// notification reaches its final OS delivery state (`submitted` or `failed`).
pub const notification_state_event = 'notification:state'

$if linux || darwin || windows || android || ios {
	fn C.vulpi_notification_set_click_actions(actions_csv &char)
}

// NotificationOptions contains the plain-text notification content.
// `title` must be non-empty (not whitespace-only) and NUL-free, while `body`
// may be empty and must be NUL-free; oversized fields are UTF-8 truncated.
pub struct NotificationOptions {
pub:
	// title is the visible heading (must be non-empty, NUL-free; truncated at 256 UTF-8 bytes).
	title string
	// body is the visible message (may be empty, NUL-free; truncated at 4096 UTF-8 bytes).
	body string
	// id is an optional stable application identifier echoed on click activation.
	id string
	// action_label is an optional action button label (e.g. `Open`).
	action_label string
	// app_name optionally overrides the OS notification application name for this call.
	app_name string
	// click_actions optionally lists native action keys that trigger activation
	// (defaults to `['default']` when empty; `['*']` accepts any action).
	click_actions []string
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
	// already_focused is true when the native notification handler already
	// focused or activated the target window (for example via Wayland
	// `xdg-activation`), so runtime callers must not issue a second focus call.
	already_focused bool
}

// NotificationActivatedCallback receives desktop notification click/activation events.
pub type NotificationActivatedCallback = fn (ev NotificationActivatedEvent)

// NotificationClosedEvent describes a desktop notification close event (`DESK-2`).
pub struct NotificationClosedEvent {
pub:
	// id is the notification identifier (`NotificationOptions.id` or native ID).
	id string
	// reason is the D-Bus close reason (1=expired, 2=dismissed, 3=closed, 4=undefined).
	reason u32
}

// NotificationClosedCallback receives desktop notification close events.
pub type NotificationClosedCallback = fn (ev NotificationClosedEvent)

// NotificationStateEvent reports the final asynchronous delivery outcome
// (`submitted` or `failed`) for a notification submission.
pub struct NotificationStateEvent {
pub:
	// id is the resolved notification identifier.
	id string
	// state is `'submitted'` or `'failed'`.
	state string
	// error_message contains the native failure reason when `state == 'failed'`.
	error_message string
}

// NotificationStateCallback receives final notification delivery state updates.
pub type NotificationStateCallback = fn (ev NotificationStateEvent)

@[heap]
struct NotificationHub {
mut:
	mu               &sync.Mutex = sync.new_mutex()
	callbacks        []NotificationActivatedCallback
	closed_callbacks []NotificationClosedCallback
	state_callbacks  []NotificationStateCallback
	next_id          u64 = 1
}

const g_notif_hub = &NotificationHub{
	mu: sync.new_mutex()
}

// truncate_utf8 truncates `s` to at most `max_bytes` bytes without splitting a
// multi-byte UTF-8 codepoint.
pub fn truncate_utf8(s string, max_bytes int) string {
	if max_bytes <= 0 {
		return ''
	}
	if s.len <= max_bytes {
		return s
	}
	mut cut := max_bytes
	for cut > 0 && (s[cut] & 0xc0) == 0x80 {
		cut--
	}
	if cut == 0 {
		return ''
	}
	lead := s[cut]
	rune_len := if (lead & 0x80) == 0 {
		1
	} else if (lead & 0xe0) == 0xc0 {
		2
	} else if (lead & 0xf0) == 0xe0 {
		3
	} else if (lead & 0xf8) == 0xf0 {
		4
	} else {
		1
	}
	if cut + rune_len > max_bytes {
		return s[..cut]
	}
	return s[..cut + rune_len]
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

// on_notification_closed registers a callback invoked when a notification closes (`DESK-2`).
pub fn on_notification_closed(cb NotificationClosedCallback) {
	if cb == unsafe { nil } {
		return
	}
	mut hub := g_notif_hub
	hub.mu.lock()
	defer { hub.mu.unlock() }
	hub.closed_callbacks << cb
}

// on_notification_state registers a callback invoked once per notification when
// its asynchronous OS submission reaches a final state (`submitted` or `failed`).
pub fn on_notification_state(cb NotificationStateCallback) {
	if cb == unsafe { nil } {
		return
	}
	mut hub := g_notif_hub
	hub.mu.lock()
	defer { hub.mu.unlock() }
	hub.state_callbacks << cb
}

// clear_notification_callbacks removes all registered activation, close, and state callbacks.
pub fn clear_notification_callbacks() {
	mut hub := g_notif_hub
	hub.mu.lock()
	defer { hub.mu.unlock() }
	hub.callbacks.clear()
	hub.closed_callbacks.clear()
	hub.state_callbacks.clear()
}

// set_notification_focus_window registers the native window handle raised on
// notification activation (used on Wayland with `xdg-activation` startup IDs).
pub fn set_notification_focus_window(window_handle voidptr) {
	$if linux || darwin || windows || android || ios {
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
	$if linux || darwin || windows || android || ios {
		native_notification_set_app_name(if trimmed != '' { trimmed } else { 'Vulpi' })
	}
}

fn notification_app_name() string {
	$if linux || darwin || windows || android || ios {
		return native_notification_get_app_name()
	} $else {
		return 'Vulpi'
	}
}

// bridge_notification_activated_script builds a `window.__vulpi__.emit` call for `ev`.
pub fn bridge_notification_activated_script(ev NotificationActivatedEvent) string {
	return bridge_emit_script(notification_activated_event, json2.encode(ev))
}

// bridge_notification_closed_script builds a `window.__vulpi__.emit` call for `ev` (`DESK-2`).
pub fn bridge_notification_closed_script(ev NotificationClosedEvent) string {
	return bridge_emit_script(notification_closed_event, json2.encode(ev))
}

// bridge_notification_state_script builds a `window.__vulpi__.emit` call for `ev`.
pub fn bridge_notification_state_script(ev NotificationStateEvent) string {
	return bridge_emit_script(notification_state_event, json2.encode(ev))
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

fn dispatch_notification_closed(ev NotificationClosedEvent) {
	mut hub := g_notif_hub
	hub.mu.lock()
	cbs := hub.closed_callbacks.clone()
	hub.mu.unlock()
	for cb in cbs {
		if cb != unsafe { nil } {
			cb(ev)
		}
	}
}

fn dispatch_notification_state(ev NotificationStateEvent) {
	mut hub := g_notif_hub
	hub.mu.lock()
	cbs := hub.state_callbacks.clone()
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
	if opts.title.trim_space() == '' || opts.title.contains('\x00')
		|| opts.body.contains('\x00') || opts.id.contains('\x00') || opts.id.len > 255
		|| opts.action_label.contains('\x00') || opts.action_label.len > 128
		|| opts.app_name.contains('\x00') || opts.app_name.len > 127 {
		return InvalidConfigError{
			message: 'webview: invalid notification title or body'
		}
	}
	for act in opts.click_actions {
		if act.contains('\x00') || act.contains(',') || act.len > 128 {
			return InvalidConfigError{
				message: 'webview: invalid notification click action "${act}"'
			}
		}
	}
}

fn (opts NotificationOptions) normalized() NotificationOptions {
	return NotificationOptions{
		title:         truncate_utf8(opts.title, 256)
		body:          truncate_utf8(opts.body, 4096)
		id:            opts.id
		action_label:  opts.action_label
		app_name:      opts.app_name
		click_actions: opts.click_actions
	}
}

fn encode_click_actions_csv(actions []string) string {
	mut filtered := []string{}
	for act in actions {
		t := act.trim_space()
		if t != '' {
			filtered << t
		}
	}
	if filtered.len == 0 {
		return 'default'
	}
	return filtered.join(',')
}

// show_notification submits a plain-text local notification to the OS.
// On Linux, macOS, and iOS it submits asynchronously without blocking the UI loop.
// On Android it creates a notification channel and checks/requests POST_NOTIFICATIONS on API 33+.
// No page permission is granted by this host API.
pub fn show_notification(opts NotificationOptions) !NotificationTicket {
	opts.validate()!
	norm := opts.normalized()
	$if linux || darwin || windows || android || ios {
		actions_csv := encode_click_actions_csv(norm.click_actions)
		C.vulpi_notification_set_click_actions(actions_csv.str)
		return native_notification_show(norm)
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
	$if linux || darwin || windows || android || ios {
		return native_notification_state(ticket.handle)
	} $else {
		return UnsupportedError{
			message: 'webview: native notifications are unsupported on this platform'
		}
	}
}

// error_message returns the native submission failure reason if `state()` is
// `.failed`, or `''` otherwise (`DESK-2`).
pub fn (ticket NotificationTicket) error_message() string {
	if ticket.handle == unsafe { nil } {
		return ''
	}
	$if linux || darwin || windows || android || ios {
		return native_notification_error(ticket.handle)
	} $else {
		return ''
	}
}

// close releases the ticket. Idempotent. Closing does not retract a
// previously submitted Linux, macOS, Android, or iOS notification. Windows removes
// the temporary notification icon and may dismiss its balloon.
pub fn (mut ticket NotificationTicket) close() {
	if ticket.handle == unsafe { nil } {
		return
	}
	$if linux || darwin || windows || android || ios {
		native_notification_close(ticket.handle)
	}
	ticket.handle = unsafe { nil }
}
