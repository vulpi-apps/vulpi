// Thin, capability-gated IPC adapters and canonical `ipc.CommandSpec`
// descriptors for Track C-1 native desktop capabilities (`menu.*`,
// `dialog.*`, `notification.*`, `file_drop.*`, `clipboard.*`,
// `secure_storage.*`, `window_bounds.*`) without introducing GUI link
// dependencies into `vulpi.plugins.adapters`.
module adapters

import json2
import vulpi.capabilities
import vulpi.ipc

// command_menu_set is the capability and IPC command name for installing an application menu.
pub const command_menu_set = 'menu.set'

// command_menu_popup is the capability and IPC command name for showing a context popup menu.
pub const command_menu_popup = 'menu.popup'

// command_menu_set_accelerator is the capability and IPC command name for updating a shortcut.
pub const command_menu_set_accelerator = 'menu.set_accelerator'

// command_menu_set_checked is the capability and IPC command name for updating a check state.
pub const command_menu_set_checked = 'menu.set_checked'

// command_menu_set_enabled is the capability and IPC command name for toggling item sensitivity.
pub const command_menu_set_enabled = 'menu.set_enabled'

// command_dialog_open is the capability and IPC command name for native open/folder dialogs.
pub const command_dialog_open = 'dialog.open'

// command_dialog_save is the capability and IPC command name for native save dialogs.
pub const command_dialog_save = 'dialog.save'

// command_dialog_message is the capability and IPC command name for native message/confirm dialogs.
pub const command_dialog_message = 'dialog.message'

// command_notification_show is the capability and IPC command name for submitting a desktop notification.
pub const command_notification_show = 'notification.show'

// command_file_drop_dragged_paths is the capability and IPC command name for reading OS drag pasteboard paths.
pub const command_file_drop_dragged_paths = 'file_drop.dragged_paths'

// command_file_drop_grant_paths is the capability and IPC command name for issuing grants for dropped paths.
pub const command_file_drop_grant_paths = 'file_drop.grant_paths'

// command_clipboard_read_text is the capability and IPC command name for reading clipboard plain text.
pub const command_clipboard_read_text = 'clipboard.read_text'

// command_clipboard_write_text is the capability and IPC command name for writing clipboard plain text.
pub const command_clipboard_write_text = 'clipboard.write_text'

// command_secure_storage_get is the capability and IPC command name for reading an OS vault credential.
pub const command_secure_storage_get = 'secure_storage.get'

// command_secure_storage_set is the capability and IPC command name for storing an OS vault credential.
pub const command_secure_storage_set = 'secure_storage.set'

// command_secure_storage_delete is the capability and IPC command name for deleting an OS vault credential.
pub const command_secure_storage_delete = 'secure_storage.delete'

// command_window_bounds_capture is the capability and IPC command name for capturing normal window bounds.
pub const command_window_bounds_capture = 'window_bounds.capture'

// command_window_bounds_restore is the capability and IPC command name for restoring normal window bounds.
pub const command_window_bounds_restore = 'window_bounds.restore'

// DesktopAboutOptions configures the native About dialog metadata over IPC.
pub struct DesktopAboutOptions {
pub:
	// app_name is the displayed application name.
	app_name string
	// version is the displayed application version.
	version string
	// copyright is the displayed copyright notice.
	copyright string
	// website is an optional application website URL.
	website string
	// icon_path is an optional local icon filesystem path.
	icon_path string
}

// DesktopMenuItem is the JSON-serializable menu entry descriptor for `menu.*`.
pub struct DesktopMenuItem {
pub:
	// kind is `action`, `submenu`, or `separator`.
	kind string = 'action'
	// id is the unique action identifier.
	id string
	// label is the visible UTF-8 item text.
	label string
	// enabled controls whether the item can be activated.
	enabled bool = true
	// children holds submenu child entries.
	children []DesktopMenuItem
	// accelerator is an optional keyboard shortcut (e.g. `CmdOrCtrl+S`).
	accelerator string
	// role selects an optional OS predefined role (`about`, `cut`, `quit`, etc.).
	role string = 'none'
	// checked marks check item active state.
	checked bool
	// is_check selects checkable item presentation.
	is_check bool
	// visible controls item visibility.
	visible bool = true
	// icon_path specifies an optional item icon path.
	icon_path string
	// about_options holds metadata for `role == 'about'`.
	about_options ?DesktopAboutOptions
}

// DesktopMenuItemsInput parses JSON arguments for `menu.set` and `menu.popup`.
pub struct DesktopMenuItemsInput {
pub:
	// items is the menu item hierarchy to install or popup.
	items []DesktopMenuItem
}

// DesktopMenuAccelInput parses JSON arguments for `menu.set_accelerator`.
pub struct DesktopMenuAccelInput {
pub:
	// id is the target menu item identifier.
	id string
	// accelerator is the new keyboard shortcut (empty clears it).
	accelerator string
}

// DesktopMenuCheckedInput parses JSON arguments for `menu.set_checked`.
pub struct DesktopMenuCheckedInput {
pub:
	// id is the target menu item identifier.
	id string
	// checked is the new checked state.
	checked bool
}

// DesktopMenuEnabledInput parses JSON arguments for `menu.set_enabled`.
pub struct DesktopMenuEnabledInput {
pub:
	// id is the target menu item identifier.
	id string
	// enabled is the new sensitivity state.
	enabled bool
}

// DesktopDialogFilter represents a file extension filter in `dialog.open` / `dialog.save`.
pub struct DesktopDialogFilter {
pub:
	// name is the human-readable filter label.
	name string
	// extensions lists allowed extensions without dots.
	extensions []string
}

// DesktopDialogInput parses JSON arguments for `dialog.open` and `dialog.save`.
pub struct DesktopDialogInput {
pub:
	// title is an optional dialog caption.
	title string
	// directory opens a folder chooser when true (`dialog.open`).
	directory bool
	// multiple allows selecting multiple files (`dialog.open`).
	multiple bool
	// default_path sets the initial directory or preselected path.
	default_path string
	// default_name sets the suggested filename (`dialog.save`).
	default_name string
	// filters restricts selectable file extensions.
	filters []DesktopDialogFilter
	// confirm_overwrite enables overwrite confirmation (`dialog.save`).
	confirm_overwrite bool = true
	// grant automatically issues dynamic `GrantRegistry` grants for chosen paths (default true).
	grant bool = true
	// grant_persistent marks issued grants persistent when true.
	grant_persistent bool
	// webview_id scopes issued grants to a webview identifier (default `a.window`).
	webview_id string
}

// DesktopDialogPayload is the JSON-serializable response for `dialog.open` and `dialog.save`.
pub struct DesktopDialogPayload {
pub:
	// cancelled is true when the user dismissed the dialog.
	cancelled bool
	// path is the primary chosen path, or empty when cancelled.
	path string
	// paths lists all chosen paths (for single or multi-select).
	paths []string
	// granted_ids lists dynamic grant IDs issued for the chosen paths.
	granted_ids []string
}

// DesktopMessageInput parses JSON arguments for `dialog.message`.
pub struct DesktopMessageInput {
pub:
	// kind is `info`, `warning`, `error`, or `confirm`.
	kind string = 'info'
	// buttons is `ok`, `ok_cancel`, or `yes_no`.
	buttons string = 'ok'
	// title is the dialog heading.
	title string
	// message is the dialog body text.
	message string
	// ok_label overrides the primary confirm button label.
	ok_label string
	// cancel_label overrides the secondary cancel/no button label.
	cancel_label string
}

// DesktopMessagePayload is the JSON-serializable response for `dialog.message`.
pub struct DesktopMessagePayload {
pub:
	// confirmed is true when the user confirmed (OK/Yes).
	confirmed bool
	// button is the chosen button label.
	button string
}

// DesktopNotificationInput parses JSON arguments for `notification.show`.
pub struct DesktopNotificationInput {
pub:
	// id is an optional notification identifier.
	id string
	// title is the visible notification heading.
	title string
	// body is the visible notification message.
	body string
	// action_label is an optional action button label.
	action_label string
}

// DesktopNotificationPayload is the JSON-serializable response for `notification.show`.
pub struct DesktopNotificationPayload {
pub:
	// id is the resolved notification identifier.
	id string
	// state is `pending`, `submitted`, or `failed`.
	state string
}

// DesktopFileDropGrantInput parses JSON arguments for `file_drop.grant_paths`.
pub struct DesktopFileDropGrantInput {
pub:
	// paths lists local dropped paths to authorize.
	paths []string
	// persistent marks the issued grants persistent when true.
	persistent bool
	// webview_id scopes the grants (`a.window` by default).
	webview_id string
}

// DesktopClipboardTextPayload is the JSON-serializable output for `clipboard.read_text`.
pub struct DesktopClipboardTextPayload {
pub:
	// has_text reports whether clipboard plain text was available.
	has_text bool
	// text is the UTF-8 plain text read from the clipboard.
	text string
}

// DesktopClipboardWriteInput parses JSON arguments for `clipboard.write_text`.
pub struct DesktopClipboardWriteInput {
pub:
	// text is the UTF-8 plain text to store in the clipboard.
	text string
}

// DesktopSecretGetInput parses JSON arguments for `secure_storage.get`.
pub struct DesktopSecretGetInput {
pub:
	// app_id must be empty or match the host application identifier.
	app_id string
	// key is the credential identifier.
	key string
}

// DesktopSecretValuePayload is the JSON-serializable response for `secure_storage.get`.
pub struct DesktopSecretValuePayload {
pub:
	// found reports whether the credential exists.
	found bool
	// value is the UTF-8 credential secret when found.
	value string
}

// DesktopSecretSetInput parses JSON arguments for `secure_storage.set`.
pub struct DesktopSecretSetInput {
pub:
	// app_id must be empty or match the host application identifier.
	app_id string
	// key is the credential identifier.
	key string
	// value is the UTF-8 secret value.
	value string
}

// DesktopSecretDeleteInput parses JSON arguments for `secure_storage.delete`.
pub struct DesktopSecretDeleteInput {
pub:
	// app_id must be empty or match the host application identifier.
	app_id string
	// key is the credential identifier.
	key string
}

// DesktopWindowBoundsPayload is the JSON-serializable response/input for `window_bounds.*`.
pub struct DesktopWindowBoundsPayload {
pub:
	// x is the horizontal window coordinate.
	x int
	// y is the vertical window coordinate.
	y int
	// width is the window width.
	width int
	// height is the window height.
	height int
	// has_position reports whether `x` and `y` are valid on the display server.
	has_position bool
}

// DesktopWindowBoundsRestoreInput parses JSON arguments for `window_bounds.restore`.
pub struct DesktopWindowBoundsRestoreInput {
pub:
	// window_id selects the target window (`0` = primary window).
	window_id int
	// x is the target horizontal position.
	x int
	// y is the target vertical position.
	y int
	// width is the target width.
	width int
	// height is the target height.
	height int
	// has_position indicates whether `x` and `y` should be applied.
	has_position bool = true
}

// DesktopHost is implemented by runtime hosts (`vulpi.runtime` / native hosts)
// to serve Track C-1 native capabilities (`menu.*`, `dialog.*`, `notification.*`,
// `file_drop.*`, `clipboard.*`, `secure_storage.*`, `window_bounds.*`).
pub interface DesktopHost {
mut:
	// menu_set installs or clears the application menu.
	menu_set(items []DesktopMenuItem) !
	// menu_popup displays a native popup context menu.
	menu_popup(items []DesktopMenuItem) !
	// menu_set_accelerator updates item `id`'s keyboard shortcut.
	menu_set_accelerator(id string, accelerator string) !
	// menu_set_checked updates item `id`'s check state.
	menu_set_checked(id string, checked bool) !
	// menu_set_enabled updates item `id`'s enabled state.
	menu_set_enabled(id string, enabled bool) !
	// dialog_open opens a native open-file or folder picker.
	dialog_open(inp DesktopDialogInput) !DesktopDialogPayload
	// dialog_save opens a native save-file picker.
	dialog_save(inp DesktopDialogInput) !DesktopDialogPayload
	// dialog_message opens a native message/confirm/error dialog.
	dialog_message(inp DesktopMessageInput) !DesktopMessagePayload
	// notification_show submits a native desktop notification.
	notification_show(inp DesktopNotificationInput) !DesktopNotificationPayload
	// file_drop_dragged_paths inspects active OS drag pasteboard file paths.
	file_drop_dragged_paths() []string
	// file_drop_consume_paths verifies and consumes host-recorded dropped paths for `webview_id`.
	file_drop_consume_paths(webview_id string, requested []string) ![]string
	// clipboard_read_text reads UTF-8 plain text from the OS clipboard.
	clipboard_read_text() !DesktopClipboardTextPayload
	// clipboard_write_text replaces the OS clipboard with UTF-8 plain text.
	clipboard_write_text(text string) !
	// secure_storage_get retrieves an OS keychain/vault credential.
	secure_storage_get(app_id string, key string) !DesktopSecretValuePayload
	// secure_storage_set writes an OS keychain/vault credential.
	secure_storage_set(app_id string, key string, value string) !
	// secure_storage_delete removes an OS keychain/vault credential.
	secure_storage_delete(app_id string, key string) !
	// window_bounds_capture captures normal window geometry.
	window_bounds_capture(window_id int) !DesktopWindowBoundsPayload
	// window_bounds_restore restores saved normal window geometry.
	window_bounds_restore(window_id int, bounds DesktopWindowBoundsPayload) !
}

struct UnboundDesktopHost {}

fn (mut _h UnboundDesktopHost) menu_set(_items []DesktopMenuItem) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) menu_popup(_items []DesktopMenuItem) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) menu_set_accelerator(_id string, _accel string) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) menu_set_checked(_id string, _checked bool) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) menu_set_enabled(_id string, _enabled bool) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) dialog_open(_inp DesktopDialogInput) !DesktopDialogPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) dialog_save(_inp DesktopDialogInput) !DesktopDialogPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) dialog_message(_inp DesktopMessageInput) !DesktopMessagePayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) notification_show(_inp DesktopNotificationInput) !DesktopNotificationPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) file_drop_dragged_paths() []string {
	return []string{}
}

fn (mut _h UnboundDesktopHost) file_drop_consume_paths(_webview_id string, _requested []string) ![]string {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) clipboard_read_text() !DesktopClipboardTextPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) clipboard_write_text(_text string) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) secure_storage_get(_app_id string, _key string) !DesktopSecretValuePayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) secure_storage_set(_app_id string, _key string, _value string) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) secure_storage_delete(_app_id string, _key string) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) window_bounds_capture(_window_id int) !DesktopWindowBoundsPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) window_bounds_restore(_window_id int, _bounds DesktopWindowBoundsPayload) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

// set_desktop_host attaches a runtime `DesktopHost` to serve Track C-1 commands.
pub fn (a Adapters) set_desktop_host(host DesktopHost) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.desktop_host = host
}

fn (a Adapters) desktop_host() DesktopHost {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.desktop_host
}

// register_track_c registers Track C-1 capability-gated commands (`menu.*`,
// `dialog.*`, `notification.*`, `file_drop.*`, `clipboard.*`,
// `secure_storage.*`, `window_bounds.*`) on `router`.
pub fn register_track_c(mut router ipc.Router, a Adapters) {
	router.register(command_menu_set, fn [a] (msg ipc.Message) !string {
		return a.handle_menu_set(msg)!
	})
	router.register(command_menu_popup, fn [a] (msg ipc.Message) !string {
		return a.handle_menu_popup(msg)!
	})
	router.register(command_menu_set_accelerator, fn [a] (msg ipc.Message) !string {
		return a.handle_menu_set_accelerator(msg)!
	})
	router.register(command_menu_set_checked, fn [a] (msg ipc.Message) !string {
		return a.handle_menu_set_checked(msg)!
	})
	router.register(command_menu_set_enabled, fn [a] (msg ipc.Message) !string {
		return a.handle_menu_set_enabled(msg)!
	})
	router.register(command_dialog_open, fn [a] (msg ipc.Message) !string {
		return a.handle_dialog_open(msg)!
	})
	router.register(command_dialog_save, fn [a] (msg ipc.Message) !string {
		return a.handle_dialog_save(msg)!
	})
	router.register(command_dialog_message, fn [a] (msg ipc.Message) !string {
		return a.handle_dialog_message(msg)!
	})
	router.register(command_notification_show, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_show(msg)!
	})
	router.register(command_file_drop_dragged_paths, fn [a] (msg ipc.Message) !string {
		return a.handle_file_drop_dragged_paths(msg)!
	})
	router.register(command_file_drop_grant_paths, fn [a] (msg ipc.Message) !string {
		return a.handle_file_drop_grant_paths(msg)!
	})
	router.register(command_clipboard_read_text, fn [a] (msg ipc.Message) !string {
		return a.handle_clipboard_read_text(msg)!
	})
	router.register(command_clipboard_write_text, fn [a] (msg ipc.Message) !string {
		return a.handle_clipboard_write_text(msg)!
	})
	router.register(command_secure_storage_get, fn [a] (msg ipc.Message) !string {
		return a.handle_secure_storage_get(msg)!
	})
	router.register(command_secure_storage_set, fn [a] (msg ipc.Message) !string {
		return a.handle_secure_storage_set(msg)!
	})
	router.register(command_secure_storage_delete, fn [a] (msg ipc.Message) !string {
		return a.handle_secure_storage_delete(msg)!
	})
	router.register(command_window_bounds_capture, fn [a] (msg ipc.Message) !string {
		return a.handle_window_bounds_capture(msg)!
	})
	router.register(command_window_bounds_restore, fn [a] (msg ipc.Message) !string {
		return a.handle_window_bounds_restore(msg)!
	})
}

fn decode_menu_items_payload(raw string) ![]DesktopMenuItem {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return []DesktopMenuItem{}
	}
	if trimmed.starts_with('[') {
		return json2.decode[[]DesktopMenuItem](trimmed) or {
			return error('vulpi.plugins.adapters: invalid menu JSON array: ${err.msg()}')
		}
	}
	inp := json2.decode[DesktopMenuItemsInput](trimmed) or {
		return error('vulpi.plugins.adapters: invalid menu JSON object: ${err.msg()}')
	}
	return inp.items
}

// handle_menu_set handles `menu.set`.
pub fn (a Adapters) handle_menu_set(msg ipc.Message) !string {
	a.require_capability(command_menu_set)!
	items := decode_menu_items_payload(msg.payload)!
	mut host := a.desktop_host()
	host.menu_set(items)!
	return 'ok'
}

// handle_menu_popup handles `menu.popup`.
pub fn (a Adapters) handle_menu_popup(msg ipc.Message) !string {
	a.require_capability(command_menu_popup)!
	items := decode_menu_items_payload(msg.payload)!
	mut host := a.desktop_host()
	host.menu_popup(items)!
	return 'ok'
}

// handle_menu_set_accelerator handles `menu.set_accelerator`.
pub fn (a Adapters) handle_menu_set_accelerator(msg ipc.Message) !string {
	a.require_capability(command_menu_set_accelerator)!
	inp := json2.decode[DesktopMenuAccelInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid menu.set_accelerator JSON: ${err.msg()}')
	}
	mut host := a.desktop_host()
	host.menu_set_accelerator(inp.id, inp.accelerator)!
	return 'ok'
}

// handle_menu_set_checked handles `menu.set_checked`.
pub fn (a Adapters) handle_menu_set_checked(msg ipc.Message) !string {
	a.require_capability(command_menu_set_checked)!
	inp := json2.decode[DesktopMenuCheckedInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid menu.set_checked JSON: ${err.msg()}')
	}
	mut host := a.desktop_host()
	host.menu_set_checked(inp.id, inp.checked)!
	return 'ok'
}

// handle_menu_set_enabled handles `menu.set_enabled`.
pub fn (a Adapters) handle_menu_set_enabled(msg ipc.Message) !string {
	a.require_capability(command_menu_set_enabled)!
	inp := json2.decode[DesktopMenuEnabledInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid menu.set_enabled JSON: ${err.msg()}')
	}
	mut host := a.desktop_host()
	host.menu_set_enabled(inp.id, inp.enabled)!
	return 'ok'
}

fn (a Adapters) issue_dialog_grants(res DesktopDialogPayload, inp DesktopDialogInput, mode capabilities.GrantMode) !DesktopDialogPayload {
	wv := a.resolve_webview_id(inp.webview_id)!
	if res.cancelled || !inp.grant {
		return res
	}
	mut targets := res.paths.clone()
	if targets.len == 0 && res.path != '' {
		targets << res.path
	}
	if targets.len == 0 {
		return res
	}
	mut gr := a.grants()
	issued := gr.grant_dialog_paths(targets, mode, wv, inp.grant_persistent)!
	mut ids := res.granted_ids.clone()
	for g in issued {
		ids << g.id
	}
	return DesktopDialogPayload{
		cancelled:   res.cancelled
		path:        res.path
		paths:       res.paths
		granted_ids: ids
	}
}

// handle_dialog_open handles `dialog.open`.
pub fn (a Adapters) handle_dialog_open(msg ipc.Message) !string {
	a.require_capability(command_dialog_open)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed == '' || trimmed == 'null' {
		DesktopDialogInput{}
	} else {
		json2.decode[DesktopDialogInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid dialog.open JSON: ${err.msg()}')
		}
	}
	_ = a.resolve_webview_id(inp.webview_id)!
	mut host := a.desktop_host()
	res := host.dialog_open(inp)!
	mode := if inp.directory { capabilities.GrantMode.dir } else { capabilities.GrantMode.read }
	enriched := a.issue_dialog_grants(res, inp, mode)!
	return json2.encode(enriched)
}

// handle_dialog_save handles `dialog.save`.
pub fn (a Adapters) handle_dialog_save(msg ipc.Message) !string {
	a.require_capability(command_dialog_save)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed == '' || trimmed == 'null' {
		DesktopDialogInput{}
	} else {
		json2.decode[DesktopDialogInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid dialog.save JSON: ${err.msg()}')
		}
	}
	_ = a.resolve_webview_id(inp.webview_id)!
	mut host := a.desktop_host()
	res := host.dialog_save(inp)!
	enriched := a.issue_dialog_grants(res, inp, .read_write)!
	return json2.encode(enriched)
}

// handle_dialog_message handles `dialog.message`.
pub fn (a Adapters) handle_dialog_message(msg ipc.Message) !string {
	a.require_capability(command_dialog_message)!
	inp := json2.decode[DesktopMessageInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid dialog.message JSON: ${err.msg()}')
	}
	mut host := a.desktop_host()
	res := host.dialog_message(inp)!
	return json2.encode(res)
}

// handle_notification_show handles `notification.show`.
pub fn (a Adapters) handle_notification_show(msg ipc.Message) !string {
	a.require_capability(command_notification_show)!
	inp := json2.decode[DesktopNotificationInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid notification.show JSON: ${err.msg()}')
	}
	mut host := a.desktop_host()
	res := host.notification_show(inp)!
	return json2.encode(res)
}

// handle_file_drop_dragged_paths handles `file_drop.dragged_paths`.
pub fn (a Adapters) handle_file_drop_dragged_paths(_msg ipc.Message) !string {
	a.require_capability(command_file_drop_dragged_paths)!
	mut host := a.desktop_host()
	return json2.encode(host.file_drop_dragged_paths())
}

// handle_file_drop_grant_paths handles `file_drop.grant_paths`.
pub fn (a Adapters) handle_file_drop_grant_paths(msg ipc.Message) !string {
	a.require_capability(command_file_drop_grant_paths)!
	inp := json2.decode[DesktopFileDropGrantInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid file_drop.grant_paths JSON: ${err.msg()}')
	}
	wv := a.resolve_webview_id(inp.webview_id)!
	mut host := a.desktop_host()
	verified_paths := host.file_drop_consume_paths(wv, inp.paths)!
	mut gr := a.grants()
	issued := gr.grant_dropped_paths(verified_paths, wv, inp.persistent)!
	return json2.encode(issued)
}

// handle_clipboard_read_text handles `clipboard.read_text`.
pub fn (a Adapters) handle_clipboard_read_text(_msg ipc.Message) !string {
	a.require_capability(command_clipboard_read_text)!
	mut host := a.desktop_host()
	res := host.clipboard_read_text()!
	return json2.encode(res)
}

// handle_clipboard_write_text handles `clipboard.write_text`.
pub fn (a Adapters) handle_clipboard_write_text(msg ipc.Message) !string {
	a.require_capability(command_clipboard_write_text)!
	trimmed := msg.payload.trim_space()
	text := if trimmed.starts_with('{') {
		inp := json2.decode[DesktopClipboardWriteInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid clipboard.write_text JSON: ${err.msg()}')
		}
		inp.text
	} else {
		msg.payload
	}
	mut host := a.desktop_host()
	host.clipboard_write_text(text)!
	return 'ok'
}

// handle_secure_storage_get handles `secure_storage.get`.
pub fn (a Adapters) handle_secure_storage_get(msg ipc.Message) !string {
	a.require_capability(command_secure_storage_get)!
	inp := json2.decode[DesktopSecretGetInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid secure_storage.get JSON: ${err.msg()}')
	}
	app_id := a.resolve_secure_storage_app_id(inp.app_id)!
	mut host := a.desktop_host()
	res := host.secure_storage_get(app_id, inp.key)!
	return json2.encode(res)
}

// handle_secure_storage_set handles `secure_storage.set`.
pub fn (a Adapters) handle_secure_storage_set(msg ipc.Message) !string {
	a.require_capability(command_secure_storage_set)!
	inp := json2.decode[DesktopSecretSetInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid secure_storage.set JSON: ${err.msg()}')
	}
	app_id := a.resolve_secure_storage_app_id(inp.app_id)!
	mut host := a.desktop_host()
	host.secure_storage_set(app_id, inp.key, inp.value)!
	return 'ok'
}

// handle_secure_storage_delete handles `secure_storage.delete`.
pub fn (a Adapters) handle_secure_storage_delete(msg ipc.Message) !string {
	a.require_capability(command_secure_storage_delete)!
	inp := json2.decode[DesktopSecretDeleteInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid secure_storage.delete JSON: ${err.msg()}')
	}
	app_id := a.resolve_secure_storage_app_id(inp.app_id)!
	mut host := a.desktop_host()
	host.secure_storage_delete(app_id, inp.key)!
	return 'ok'
}

// handle_window_bounds_capture handles `window_bounds.capture`.
pub fn (a Adapters) handle_window_bounds_capture(msg ipc.Message) !string {
	a.require_capability(command_window_bounds_capture)!
	id := parse_window_id(msg.payload)!
	mut host := a.desktop_host()
	res := host.window_bounds_capture(id)!
	return json2.encode(res)
}

// handle_window_bounds_restore handles `window_bounds.restore`.
pub fn (a Adapters) handle_window_bounds_restore(msg ipc.Message) !string {
	a.require_capability(command_window_bounds_restore)!
	inp := json2.decode[DesktopWindowBoundsRestoreInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid window_bounds.restore JSON: ${err.msg()}')
	}
	mut host := a.desktop_host()
	host.window_bounds_restore(inp.window_id, DesktopWindowBoundsPayload{
		x:            inp.x
		y:            inp.y
		width:        inp.width
		height:       inp.height
		has_position: inp.has_position
	})!
	return 'ok'
}

// track_c_command_specs returns canonical `ipc.CommandSpec` descriptors for
// Track C-1 native desktop capability commands.
pub fn track_c_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:         command_menu_set
			description:     'Install or clear the native application menu bar.'
			capability:      command_menu_set
			payload_format:  'json'
			input_type_name: 'MenuItemsInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'items', kind: .array_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_menu_popup
			description:     'Display a native context menu at the current pointer location.'
			capability:      command_menu_popup
			payload_format:  'json'
			input_type_name: 'MenuItemsInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'items', kind: .array_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_menu_set_accelerator
			description:     'Update the keyboard accelerator for a native menu item by id.'
			capability:      command_menu_set_accelerator
			payload_format:  'json'
			input_type_name: 'MenuSetAcceleratorInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'accelerator', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_menu_set_checked
			description:     'Update the checked state of a check menu item by id.'
			capability:      command_menu_set_checked
			payload_format:  'json'
			input_type_name: 'MenuSetCheckedInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'checked', kind: .bool_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_menu_set_enabled
			description:     'Enable or disable a native menu item by id.'
			capability:      command_menu_set_enabled
			payload_format:  'json'
			input_type_name: 'MenuSetEnabledInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'enabled', kind: .bool_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          command_dialog_open
			description:      'Open a native single/multi-file or folder picker and issue dynamic grants.'
			capability:       command_dialog_open
			payload_format:   'json'
			input_type_name:  'DialogOpenInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'directory', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'multiple', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'default_path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'filters', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'grant', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'grant_persistent', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'webview_id', kind: .string_type, required: false },
			]
			output_type_name: 'DialogResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'paths', kind: .array_type },
				ipc.FieldSpec{ name: 'granted_ids', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:          command_dialog_save
			description:      'Open a native save-file picker with filters and optional dynamic write grant.'
			capability:       command_dialog_save
			payload_format:   'json'
			input_type_name:  'DialogSaveInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'default_path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'default_name', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'filters', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'confirm_overwrite', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'grant', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'grant_persistent', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'webview_id', kind: .string_type, required: false },
			]
			output_type_name: 'DialogResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'paths', kind: .array_type },
				ipc.FieldSpec{ name: 'granted_ids', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:          command_dialog_message
			description:      'Show a native modal message, warning, error, or confirmation dialog.'
			capability:       command_dialog_message
			payload_format:   'json'
			input_type_name:  'MessageDialogInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'kind', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'buttons', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'message', kind: .string_type },
				ipc.FieldSpec{ name: 'ok_label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'cancel_label', kind: .string_type, required: false },
			]
			output_type_name: 'MessageDialogResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'confirmed', kind: .bool_type },
				ipc.FieldSpec{ name: 'button', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_notification_show
			description:      'Submit a native desktop notification with click-activation support.'
			capability:       command_notification_show
			payload_format:   'json'
			input_type_name:  'NotificationShowInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type },
				ipc.FieldSpec{ name: 'body', kind: .string_type },
				ipc.FieldSpec{ name: 'action_label', kind: .string_type, required: false },
			]
			output_type_name: 'NotificationResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_file_drop_dragged_paths
			description:    'Query currently dragged OS local file paths (macOS drag pasteboard).'
			capability:     command_file_drop_dragged_paths
			payload_format: 'empty'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:          command_file_drop_grant_paths
			description:      'Issue scoped dynamic grants for user-dropped filesystem paths.'
			capability:       command_file_drop_grant_paths
			payload_format:   'json'
			input_type_name:  'FileDropGrantInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'paths', kind: .array_type },
				ipc.FieldSpec{ name: 'persistent', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'webview_id', kind: .string_type, required: false },
			]
			output_type_name: 'DynamicGrant[]'
		},
		ipc.CommandSpec{
			command:          command_clipboard_read_text
			description:      'Read UTF-8 plain text from the OS clipboard.'
			capability:       command_clipboard_read_text
			payload_format:   'empty'
			output_type_name: 'ClipboardText'
			output_fields:    [
				ipc.FieldSpec{ name: 'has_text', kind: .bool_type },
				ipc.FieldSpec{ name: 'text', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:         command_clipboard_write_text
			description:     'Write UTF-8 plain text to the OS clipboard.'
			capability:      command_clipboard_write_text
			payload_format:  'json'
			input_type_name: 'ClipboardWriteInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'text', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          command_secure_storage_get
			description:      'Retrieve an app-scoped credential from the OS secure vault.'
			capability:       command_secure_storage_get
			payload_format:   'json'
			input_type_name:  'SecureStorageGetInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'key', kind: .string_type },
			]
			output_type_name: 'CredentialValue'
			output_fields:    [
				ipc.FieldSpec{ name: 'found', kind: .bool_type },
				ipc.FieldSpec{ name: 'value', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:         command_secure_storage_set
			description:     'Store an app-scoped UTF-8 credential in the OS secure vault.'
			capability:      command_secure_storage_set
			payload_format:  'json'
			input_type_name: 'SecureStorageSetInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'key', kind: .string_type },
				ipc.FieldSpec{ name: 'value', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_secure_storage_delete
			description:     'Delete an app-scoped credential from the OS secure vault.'
			capability:      command_secure_storage_delete
			payload_format:  'json'
			input_type_name: 'SecureStorageDeleteInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'app_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'key', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          command_window_bounds_capture
			description:      'Capture normal window geometry bounds for persistence.'
			capability:       command_window_bounds_capture
			payload_format:   'json'
			input_type_name:  'WindowIdInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
			]
			output_type_name: 'WindowBounds'
			output_fields:    [
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'has_position', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:         command_window_bounds_restore
			description:     'Restore previously captured normal window geometry bounds.'
			capability:      command_window_bounds_restore
			payload_format:  'json'
			input_type_name: 'WindowBoundsRestoreInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'has_position', kind: .bool_type, required: false },
			]
			output_kind:     .string_type
		},
	]
}
