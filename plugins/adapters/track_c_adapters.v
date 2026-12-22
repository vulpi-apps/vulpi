// Thin, capability-gated IPC adapters and canonical `ipc.CommandSpec`
// descriptors for Track C-1 native desktop capabilities (`menu.*`,
// `dialog.*`, `notification.*`, `file_drop.*`, `clipboard.*`,
// `secure_storage.*`, `window_bounds.*`) without introducing GUI link
// dependencies into `vulpi.plugins.adapters`.
module adapters

import encoding.base64
import json2
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.hosts
import vulpi.plugins.opener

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
pub type DesktopAboutOptions = hosts.DesktopAboutOptions

// DesktopMenuItem is the JSON-serializable menu entry descriptor for `menu.*`.
pub type DesktopMenuItem = hosts.DesktopMenuItem

// DesktopMenuItemsInput parses JSON arguments for `menu.set` and `menu.popup`.
pub struct DesktopMenuItemsInput {
pub:
	// items is the menu item hierarchy to install or popup.
	items []hosts.DesktopMenuItem
	// x is an optional horizontal anchor coordinate for `menu.popup`.
	x ?f64
	// y is an optional vertical anchor coordinate for `menu.popup`.
	y ?f64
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
pub type DesktopDialogFilter = hosts.DesktopDialogFilter

// DesktopDialogInput parses JSON arguments for `dialog.open` and `dialog.save`.
pub type DesktopDialogInput = hosts.DesktopDialogInput

// DesktopDialogPayload is the JSON-serializable response for `dialog.open` and `dialog.save`.
pub type DesktopDialogPayload = hosts.DesktopDialogPayload

// DesktopMessageInput parses JSON arguments for `dialog.message`.
pub type DesktopMessageInput = hosts.DesktopMessageInput

// DesktopMessagePayload is the JSON-serializable response for `dialog.message`.
pub type DesktopMessagePayload = hosts.DesktopMessagePayload

// DesktopNotificationInput parses JSON arguments for `notification.show`.
pub type DesktopNotificationInput = hosts.DesktopNotificationInput

// DesktopNotificationPayload is the JSON-serializable response for `notification.show`.
pub type DesktopNotificationPayload = hosts.DesktopNotificationPayload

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
pub type DesktopClipboardTextPayload = hosts.DesktopClipboardTextPayload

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
pub type DesktopSecretValuePayload = hosts.DesktopSecretValuePayload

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
pub type DesktopWindowBoundsPayload = hosts.DesktopWindowBoundsPayload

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
pub type DesktopHost = hosts.DesktopHost

struct UnboundDesktopHost {}

fn (mut _h UnboundDesktopHost) menu_set(_items []hosts.DesktopMenuItem) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) menu_popup(_items []hosts.DesktopMenuItem) ! {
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

fn (mut _h UnboundDesktopHost) dialog_open(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) dialog_save(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) dialog_message(_inp hosts.DesktopMessageInput) !hosts.DesktopMessagePayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) notification_show(_inp hosts.DesktopNotificationInput) !hosts.DesktopNotificationPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) file_drop_dragged_paths() []string {
	return []string{}
}

fn (mut _h UnboundDesktopHost) file_drop_consume_paths(_webview_id string, _requested []string) ![]string {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) clipboard_read_text() !hosts.DesktopClipboardTextPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) clipboard_write_text(_text string) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) secure_storage_get(_app_id string, _key string) !hosts.DesktopSecretValuePayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) secure_storage_set(_app_id string, _key string, _value string) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) secure_storage_delete(_app_id string, _key string) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) window_bounds_capture(_window_id int) !hosts.DesktopWindowBoundsPayload {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

fn (mut _h UnboundDesktopHost) window_bounds_restore(_window_id int, _bounds hosts.DesktopWindowBoundsPayload) ! {
	return error('vulpi.plugins.adapters: no DesktopHost attached')
}

// set_desktop_host attaches a runtime `DesktopHost` to serve Track C-1 commands.
pub fn (a Adapters) set_desktop_host(host hosts.DesktopHost) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.desktop_host = host
}

fn (a Adapters) desktop_host() hosts.DesktopHost {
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
	router.register(command_opener_open_url, fn [a] (msg ipc.Message) !string {
		return a.handle_opener_open_url_with_policy(msg)!
	})
	router.register(command_opener_open_path, fn [a] (msg ipc.Message) !string {
		return a.handle_opener_open_path_with_policy(msg)!
	})
	router.register(command_opener_reveal_in_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_opener_reveal_in_dir_with_policy(msg)!
	})
}

fn (a Adapters) make_opener_for_command(cmd string) opener.Opener {
	mut st := a.state
	st.mu.lock()
	rc := st.root_config
	gr := st.grants
	disp := st.opener_dispatch
	allowed := st.opener_allowed_open_with.clone()
	explicit_pol := st.opener_policy
	has_manifest := st.has_manifest
	mcfg := st.manifest_cfg
	st.mu.unlock()
	mut pol := capabilities.OpenerPolicy{}
	if p := explicit_pol {
		pol = p
	} else if has_manifest {
		pol = mcfg.opener_policy_for(cmd, a.window)
	}
	mut cfg := opener.OpenerConfig{
		root_config:       rc
		grants:            gr
		policy:            pol
		allowed_open_with: allowed
	}
	if d := disp {
		cfg.dispatch = d
	}
	return opener.new_opener(cfg)
}

fn (a Adapters) handle_opener_open_url_with_policy(msg ipc.Message) !string {
	return a.handle_opener_open_url_impl(msg, command_opener_open_url)
}

fn (a Adapters) handle_opener_open_path_with_policy(msg ipc.Message) !string {
	return a.handle_opener_open_path_impl(msg, command_opener_open_path)
}

fn (a Adapters) handle_opener_reveal_in_dir_with_policy(msg ipc.Message) !string {
	return a.handle_opener_reveal_in_dir_impl(msg, command_opener_reveal_in_dir)
}

fn menu_json_str(m map[string]json2.Any, snake string, camel string) string {
	if v := m[snake] {
		if v !is json2.Null {
			return v.str()
		}
	}
	if camel != '' {
		if v := m[camel] {
			if v !is json2.Null {
				return v.str()
			}
		}
	}
	return ''
}

fn menu_json_bool(m map[string]json2.Any, snake string, camel string, def bool) bool {
	if v := m[snake] {
		if v is bool {
			return v
		}
	}
	if camel != '' {
		if v := m[camel] {
			if v is bool {
				return v
			}
		}
	}
	return def
}

fn menu_json_int(m map[string]json2.Any, snake string, camel string, def int) int {
	if v := m[snake] {
		if v !is json2.Null {
			return v.int()
		}
	}
	if camel != '' {
		if v := m[camel] {
			if v !is json2.Null {
				return v.int()
			}
		}
	}
	return def
}

fn menu_json_bytes(m map[string]json2.Any, snake string, camel string) ![]u8 {
	raw_val := if v := m[snake] {
		v
	} else if camel != '' {
		if v2 := m[camel] {
			v2
		} else {
			return []u8{}
		}
	} else {
		return []u8{}
	}
	if raw_val is json2.Null {
		return []u8{}
	}
	if raw_val is string {
		if raw_val == '' {
			return []u8{}
		}
		return base64.decode_strict(raw_val) or {
			return error('vulpi.plugins.adapters: invalid base64 in menu icon: ${err.msg()}')
		}
	}
	if raw_val is []json2.Any {
		mut out := []u8{cap: raw_val.len}
		for elem in raw_val {
			b := elem.int()
			if b < 0 || b > 255 {
				return error('vulpi.plugins.adapters: menu icon byte value ${b} out of range')
			}
			out << u8(b)
		}
		return out
	}
	return error('vulpi.plugins.adapters: invalid menu icon byte payload')
}

fn parse_desktop_about_options_any(raw json2.Any) !hosts.DesktopAboutOptions {
	if raw !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: menu about_options must be a JSON object')
	}
	m := raw.as_map()
	icon_rgba := menu_json_bytes(m, 'icon_rgba', 'iconRgba')!
	mut icon_png := menu_json_bytes(m, 'icon_png', 'iconPng')!
	if icon_png.len == 0 {
		b64 := menu_json_str(m, 'icon_png_b64', 'iconPngB64').trim_space()
		if b64 != '' {
			icon_png = base64.decode_strict(b64) or {
				return error('vulpi.plugins.adapters: invalid icon_png_b64 in menu about_options: ${err.msg()}')
			}
		}
	}
	return hosts.DesktopAboutOptions{
		app_name:      menu_json_str(m, 'app_name', 'appName')
		version:       menu_json_str(m, 'version', '')
		copyright:     menu_json_str(m, 'copyright', '')
		website:       menu_json_str(m, 'website', '')
		icon_path:     menu_json_str(m, 'icon_path', 'iconPath')
		website_label: menu_json_str(m, 'website_label', 'websiteLabel')
		icon_rgba:     icon_rgba
		icon_width:    menu_json_int(m, 'icon_width', 'iconWidth', 0)
		icon_height:   menu_json_int(m, 'icon_height', 'iconHeight', 0)
		icon_png:      icon_png
	}
}

fn parse_desktop_menu_items_any(raw_arr []json2.Any) ![]hosts.DesktopMenuItem {
	mut out := []hosts.DesktopMenuItem{cap: raw_arr.len}
	for elem in raw_arr {
		if elem !is map[string]json2.Any {
			return error('vulpi.plugins.adapters: menu item must be a JSON object')
		}
		m := elem.as_map()
		mut children := []hosts.DesktopMenuItem{}
		if ch_any := m['children'] {
			if ch_any is []json2.Any {
				children = parse_desktop_menu_items_any(ch_any)!
			}
		}
		mut about_opts := ?hosts.DesktopAboutOptions(none)
		if ao := m['about_options'] {
			if ao !is json2.Null {
				about_opts = parse_desktop_about_options_any(ao)!
			}
		} else if ao2 := m['aboutOptions'] {
			if ao2 !is json2.Null {
				about_opts = parse_desktop_about_options_any(ao2)!
			}
		}
		kind_raw := menu_json_str(m, 'kind', '')
		role_raw := menu_json_str(m, 'role', '')
		out << hosts.DesktopMenuItem{
			kind:            if kind_raw != '' { kind_raw } else { 'action' }
			id:              menu_json_str(m, 'id', '')
			label:           menu_json_str(m, 'label', '')
			enabled:         menu_json_bool(m, 'enabled', '', true)
			children:        children
			accelerator:     menu_json_str(m, 'accelerator', '')
			role:            if role_raw != '' { role_raw } else { 'none' }
			checked:         menu_json_bool(m, 'checked', '', false)
			is_check:        menu_json_bool(m, 'is_check', 'isCheck', false)
			visible:         menu_json_bool(m, 'visible', '', true)
			icon_path:       menu_json_str(m, 'icon_path', 'iconPath')
			about_options:   about_opts
			emit_event_only: menu_json_bool(m, 'emit_event_only', 'emitEventOnly', false)
		}
	}
	return out
}

fn decode_menu_items_payload(raw string) ![]hosts.DesktopMenuItem {
	items, _, _, _ := decode_menu_popup_payload(raw)!
	return items
}

fn decode_menu_popup_payload(raw string) !([]hosts.DesktopMenuItem, bool, ?f64, ?f64) {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return []hosts.DesktopMenuItem{}, false, none, none
	}
	decoded := json2.decode[json2.Any](trimmed) or {
		return error('vulpi.plugins.adapters: invalid menu JSON: ${err.msg()}')
	}
	if decoded is []json2.Any {
		items := parse_desktop_menu_items_any(decoded)!
		return items, false, none, none
	}
	if decoded !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: invalid menu JSON object')
	}
	obj := decoded.as_map()
	mut items := []hosts.DesktopMenuItem{}
	if items_any := obj['items'] {
		if items_any is []json2.Any {
			items = parse_desktop_menu_items_any(items_any)!
		} else if items_any !is json2.Null {
			return error('vulpi.plugins.adapters: menu items must be a JSON array')
		}
	}
	mut has_coords := false
	mut x_opt := ?f64(none)
	mut y_opt := ?f64(none)
	if xv := obj['x'] {
		if xv !is json2.Null {
			x_opt = xv.f64()
			has_coords = true
		}
	}
	if yv := obj['y'] {
		if yv !is json2.Null {
			y_opt = yv.f64()
			has_coords = true
		}
	}
	return items, has_coords, x_opt, y_opt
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
	items, has_coords, x, y := decode_menu_popup_payload(msg.payload)!
	mut host := a.desktop_host()
	if has_coords {
		if mut host is hosts.DesktopMenuPopupHost {
			host.menu_popup_at(items, x, y)!
			return 'ok'
		}
	}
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

fn (a Adapters) issue_dialog_grants(res hosts.DesktopDialogPayload, inp hosts.DesktopDialogInput, mode capabilities.GrantMode) !hosts.DesktopDialogPayload {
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
	if inp.exact {
		if inp.directory {
			return error('vulpi.plugins.adapters: exact picked target mode does not support directory selection')
		}
		if isnil(gr) {
			return error('vulpi.plugins.adapters: GrantRegistry unavailable for exact picked target issuance')
		}
		mut toks := []string{cap: targets.len}
		for raw_p in targets {
			trimmed_p := raw_p.trim_space()
			if trimmed_p == '' {
				continue
			}
			pt := gr.grant_exact_picked_target(trimmed_p, mode, wv, 0)!
			toks << pt.token
		}
		primary_tok := if toks.len > 0 { toks[0] } else { '' }
		return hosts.DesktopDialogPayload{
			cancelled: res.cancelled
			path:      res.path
			paths:     res.paths
			token:     primary_tok
			tokens:    toks
		}
	}
	issued := gr.grant_dialog_paths(targets, mode, wv, inp.grant_persistent)!
	mut ids := res.granted_ids.clone()
	for g in issued {
		ids << g.id
	}
	return hosts.DesktopDialogPayload{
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
		hosts.DesktopDialogInput{}
	} else {
		json2.decode[hosts.DesktopDialogInput](trimmed) or {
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
		hosts.DesktopDialogInput{}
	} else {
		json2.decode[hosts.DesktopDialogInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid dialog.save JSON: ${err.msg()}')
		}
	}
	_ = a.resolve_webview_id(inp.webview_id)!
	mut host := a.desktop_host()
	res := host.dialog_save(inp)!
	mode := if inp.exact { capabilities.GrantMode.write } else { capabilities.GrantMode.read_write }
	enriched := a.issue_dialog_grants(res, inp, mode)!
	return json2.encode(enriched)
}

// handle_dialog_message handles `dialog.message`.
pub fn (a Adapters) handle_dialog_message(msg ipc.Message) !string {
	a.require_capability(command_dialog_message)!
	inp := json2.decode[hosts.DesktopMessageInput](msg.payload.trim_space()) or {
		return error('vulpi.plugins.adapters: invalid dialog.message JSON: ${err.msg()}')
	}
	mut host := a.desktop_host()
	res := host.dialog_message(inp)!
	return json2.encode(res)
}

// handle_notification_show handles `notification.show`.
pub fn (a Adapters) handle_notification_show(msg ipc.Message) !string {
	a.require_capability(command_notification_show)!
	inp := json2.decode[hosts.DesktopNotificationInput](msg.payload.trim_space()) or {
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
	host.window_bounds_restore(inp.window_id, hosts.DesktopWindowBoundsPayload{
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
			description:     'Display a native context menu at an optional `(x, y)` or current pointer location.'
			capability:      command_menu_popup
			payload_format:  'json'
			input_type_name: 'MenuItemsInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'items', kind: .array_type },
				ipc.FieldSpec{ name: 'x', kind: .float_type, required: false },
				ipc.FieldSpec{ name: 'y', kind: .float_type, required: false },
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
				ipc.FieldSpec{ name: 'exact', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'webview_id', kind: .string_type, required: false },
			]
			output_type_name: 'DialogResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'paths', kind: .array_type },
				ipc.FieldSpec{ name: 'granted_ids', kind: .array_type },
				ipc.FieldSpec{ name: 'token', kind: .string_type },
				ipc.FieldSpec{ name: 'tokens', kind: .array_type },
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
				ipc.FieldSpec{ name: 'exact', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'webview_id', kind: .string_type, required: false },
			]
			output_type_name: 'DialogResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'paths', kind: .array_type },
				ipc.FieldSpec{ name: 'granted_ids', kind: .array_type },
				ipc.FieldSpec{ name: 'token', kind: .string_type },
				ipc.FieldSpec{ name: 'tokens', kind: .array_type },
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
