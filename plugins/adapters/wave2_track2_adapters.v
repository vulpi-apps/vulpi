// Capability-gated IPC adapters for Wave 2 Track 2:
//   - System Tray (`#270`): `tray.create`, `tray.set_icon`, `tray.set_title`,
//     `tray.set_tooltip`, `tray.set_menu`, `tray.set_visible`, `tray.remove`,
//     `tray.host_status`
//   - Deep Link & Single Instance (`#272`): `deep_link.get_current`,
//     `deep_link.schemes`, `single_instance.status`
//   - In-App Updater (`#243`): `updater.check`, `updater.download`,
//     `updater.install`, `updater.cancel`, `updater.confirm_healthy`,
//     `updater.relaunch`
module adapters

import encoding.base64
import json2
import vulpi.ipc
import vulpi.plugins.deep_link
import vulpi.plugins.hosts
import vulpi.plugins.single_instance
import vulpi.plugins.tray
import vulpi.plugins.updater as updater_plugin
import vulpi.updater

// command_tray_create is the IPC command name for creating a system tray icon.
pub const command_tray_create = 'tray.create'

// command_tray_set_icon is the IPC command name for updating a tray icon image.
pub const command_tray_set_icon = 'tray.set_icon'

// command_tray_set_title is the IPC command name for updating a tray icon title.
pub const command_tray_set_title = 'tray.set_title'

// command_tray_set_tooltip is the IPC command name for updating a tray icon tooltip.
pub const command_tray_set_tooltip = 'tray.set_tooltip'

// command_tray_set_menu is the IPC command name for replacing a tray icon's custom menu.
pub const command_tray_set_menu = 'tray.set_menu'

// command_tray_set_visible is the IPC command name for toggling tray icon visibility.
pub const command_tray_set_visible = 'tray.set_visible'

// command_tray_remove is the IPC command name for removing a tray icon.
pub const command_tray_remove = 'tray.remove'

// command_tray_host_status is the IPC command name for probing OS tray host availability.
pub const command_tray_host_status = 'tray.host_status'

// command_deep_link_get_current is the IPC command name for reading current/cold-start deep links.
pub const command_deep_link_get_current = 'deep_link.get_current'

// command_deep_link_schemes is the IPC command name for listing declared deep-link schemes.
pub const command_deep_link_schemes = 'deep_link.schemes'

// command_single_instance_status is the IPC command name for querying single-instance state.
pub const command_single_instance_status = 'single_instance.status'

// command_updater_check is the IPC command name for checking signed updates.
pub const command_updater_check = 'updater.check'

// command_updater_download is the IPC command name for downloading and verifying an update.
pub const command_updater_download = 'updater.download'

// command_updater_install is the IPC command name for applying a staged update.
pub const command_updater_install = 'updater.install'

// command_updater_cancel is the IPC command name for cancelling an active update download.
pub const command_updater_cancel = 'updater.cancel'

// command_updater_confirm_healthy is the IPC command name for confirming a healthy updated boot.
pub const command_updater_confirm_healthy = 'updater.confirm_healthy'

// command_updater_relaunch is the IPC command name for relaunching after installing an update.
pub const command_updater_relaunch = 'updater.relaunch'

// TrayIconPayload describes a tray icon received over JSON IPC.
pub struct TrayIconPayload {
pub:
	// name is an OS theme or stock icon name.
	name string
	// path is a local PNG icon file path.
	path string
	// png_b64 is a base64-encoded PNG image.
	png_b64 string
	// png_bytes is an optional raw PNG byte array.
	png_bytes []u8
	// rgba is an optional raw RGBA8888 pixel array.
	rgba []u8
	// width is the RGBA pixel width.
	width int
	// height is the RGBA pixel height.
	height int
	// is_template marks a monochrome macOS template icon.
	is_template bool
}

// TrayCreateResult is the JSON response returned by `tray.create`.
pub struct TrayCreateResult {
pub:
	// id is the created tray icon identifier.
	id string
	// visible reports initial visibility.
	visible bool
	// host_status reports tray host availability (including missing Linux tray host).
	host_status tray.TrayHostStatus
}

// TrayEventBridgePayload is the JSON payload emitted on `tray:event`.
pub struct TrayEventBridgePayload {
pub:
	// tray_id identifies which tray icon emitted the event.
	tray_id string
	// kind is one of `click`, `double_click`, `enter`, `move`, `leave`, `menu_action`.
	kind string
	// button is `left`, `right`, or `middle`.
	button string
	// position is the pointer coordinates.
	position tray.TrayPosition
	// rect is the tray icon bounding rect.
	rect tray.TrayRect
	// menu_item_id is set for `menu_action` events.
	menu_item_id string
	// checked is the updated check state for checkable menu items.
	checked bool
}

// DeepLinkCurrentPayload is the JSON response returned by `deep_link.get_current`.
pub struct DeepLinkCurrentPayload {
pub:
	// urls contains validated cold-start or most recent deep links.
	urls []string
}

// DeepLinkEventPayload is the JSON payload pushed on `deep-link` bridge events.
pub struct DeepLinkEventPayload {
pub:
	// urls contains the batch of validated deep links.
	urls []string
	// url is the first URL in `urls` for convenience.
	url string
}

// DeepLinkSchemesPayload is the JSON response returned by `deep_link.schemes`.
pub struct DeepLinkSchemesPayload {
pub:
	// routes lists all declared deep-link scheme rules.
	routes []deep_link.SchemeRule
}

// UpdaterCheckPayload is the JSON response returned by `updater.check`.
pub struct UpdaterCheckPayload {
pub:
	// available is true when a verified newer release exists.
	available bool
	// current_version is the running SemVer version.
	current_version string
	// version is the available version string.
	version string
	// channel is the verified release channel.
	channel string
	// notes holds optional release notes.
	notes string
	// pub_date holds optional release publication date.
	pub_date string
	// platform is the verified target OS.
	platform string
	// arch is the verified target CPU architecture.
	arch string
	// format describes the detected installation format and strategy.
	format updater.InstallFormatInfo
}

// UpdaterDownloadPayload is the JSON response returned by `updater.download`.
pub struct UpdaterDownloadPayload {
pub:
	// staged is true when the artifact passed SHA-256 verification and was staged.
	staged bool
	// version is the staged release version.
	version string
	// sha256 is the verified lowercase hex SHA-256 digest.
	sha256 string
	// is_bundle indicates a macOS `.app` bundle artifact.
	is_bundle bool
}

// UpdaterInstallPayload is the JSON response returned by `updater.install`.
pub struct UpdaterInstallPayload {
pub:
	// installed is true when the update was applied or scheduled.
	installed bool
	// version is the target version.
	version string
	// previous_version is the previous running version.
	previous_version string
	// strategy is the update strategy applied.
	strategy string
	// requires_relaunch indicates the app should relaunch.
	requires_relaunch bool
	// managed_by_package_manager indicates OS package manager ownership.
	managed_by_package_manager bool
	// detail describes the outcome or refusal.
	detail string
}

// UpdaterCancelPayload is the JSON response returned by `updater.cancel`.
pub struct UpdaterCancelPayload {
pub:
	// ok is true when the cancel request was processed.
	ok bool
	// cancelled is true when an active updater received the cancel signal.
	cancelled bool
}

// UpdaterRelaunchPayload is the JSON response returned by `updater.relaunch`.
pub struct UpdaterRelaunchPayload {
pub:
	// ok is true when relaunch succeeded.
	ok bool
	// command is the executable argv launched.
	command []string
}

// set_tray_manager attaches a custom `tray.TrayManager` to `a` and wires its
// events onto `a.event_bus()`.
pub fn (a Adapters) set_tray_manager(mgr &tray.TrayManager) {
	mut st := a.state
	st.mu.lock()
	st.tray_mgr = unsafe { mgr }
	st.tray_events_wired = false
	st.mu.unlock()
	a.ensure_tray_wired()
}

// tray_manager returns the active `tray.TrayManager`, initializing it lazily
// and syncing `window_host` and `event_bus` bindings.
pub fn (a Adapters) tray_manager() &tray.TrayManager {
	a.ensure_tray_wired()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.tray_mgr
}

fn (a Adapters) ensure_tray_wired() {
	mut st := a.state
	st.mu.lock()
	if isnil(st.tray_mgr) {
		st.tray_mgr = tray.new_manager()
	}
	mut mgr := st.tray_mgr
	wh := st.window_host
	already_wired := st.tray_events_wired
	st.tray_events_wired = true
	st.mu.unlock()

	if wh !is UnboundWindowHost {
		mgr.attach_window_host(wh)
	}
	if !already_wired {
		mgr.on_event(fn [a] (ev tray.TrayEvent) {
			mut bus := a.event_bus()
			payload := json2.encode(TrayEventBridgePayload{
				tray_id:      ev.tray_id
				kind:         ev.kind.str()
				button:       ev.button.str()
				position:     ev.position
				rect:         ev.rect
				menu_item_id: ev.menu_item_id
				checked:      ev.checked
			})
			bus.dispatch(PageEvent{
				source_window: 'native'
				event:         tray.tray_event_name
				payload:       payload
			})
			if ev.kind == .menu_action {
				bus.dispatch(PageEvent{
					source_window: 'native'
					event:         tray.tray_menu_action_event
					payload:       json2.encode({
						'tray_id': ev.tray_id
						'id':      ev.menu_item_id
						'checked': if ev.checked { 'true' } else { 'false' }
					})
				})
			}
		})
	}
}

// set_deep_link_manager attaches a `deep_link.Manager` to `a` and wires its
// push event sink onto `a.event_bus()`.
pub fn (a Adapters) set_deep_link_manager(mgr &deep_link.Manager) {
	mut st := a.state
	st.mu.lock()
	st.deep_link_mgr = unsafe { mgr }
	st.deep_link_wired = false
	st.mu.unlock()
	a.ensure_deep_link_wired()
}

// deep_link_manager returns the active `deep_link.Manager`.
pub fn (a Adapters) deep_link_manager() &deep_link.Manager {
	a.ensure_deep_link_wired()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.deep_link_mgr
}

fn (a Adapters) ensure_deep_link_wired() {
	mut st := a.state
	st.mu.lock()
	if isnil(st.deep_link_mgr) {
		st.deep_link_mgr = &deep_link.Manager{}
	}
	mut mgr := st.deep_link_mgr
	already_wired := st.deep_link_wired
	st.deep_link_wired = true
	st.mu.unlock()

	if !already_wired {
		mgr.set_page_sink(fn [a] (urls []string) {
			if urls.len == 0 {
				return
			}
			mut bus := a.event_bus()
			bus.dispatch(PageEvent{
				source_window: 'native'
				event:         deep_link.deep_link_event_name
				payload:       json2.encode(DeepLinkEventPayload{
					urls: urls
					url:  urls[0]
				})
			})
		})
	}
}

// set_single_instance_manager attaches a `single_instance.Manager` to `a` and
// wires `single-instance` push events onto `a.event_bus()`.
pub fn (a Adapters) set_single_instance_manager(mgr &single_instance.Manager) {
	mut st := a.state
	st.mu.lock()
	st.single_instance_mgr = unsafe { mgr }
	st.single_instance_wired = false
	st.mu.unlock()
	a.ensure_single_instance_wired()
}

// single_instance_manager returns the active `single_instance.Manager`.
pub fn (a Adapters) single_instance_manager() &single_instance.Manager {
	a.ensure_single_instance_wired()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.single_instance_mgr
}

fn (a Adapters) ensure_single_instance_wired() {
	a.ensure_deep_link_wired()
	mut st := a.state
	st.mu.lock()
	if isnil(st.single_instance_mgr) {
		st.single_instance_mgr = single_instance.new_manager()
	}
	mut mgr := st.single_instance_mgr
	wh := st.window_host
	dl := st.deep_link_mgr
	already_wired := st.single_instance_wired
	st.single_instance_wired = true
	st.mu.unlock()

	if wh !is UnboundWindowHost {
		mgr.attach_window_host(wh)
	}
	if !isnil(dl) {
		mgr.attach_deep_links(dl)
	}
	if !already_wired {
		mgr.on_payload(fn [a] (p single_instance.SecondInstancePayload) {
			mut bus := a.event_bus()
			bus.dispatch(PageEvent{
				source_window: 'native'
				event:         single_instance.single_instance_event_name
				payload:       json2.encode(p)
			})
		})
	}
}

fn (a Adapters) close_single_instance_resources() {
	mut st := a.state
	st.mu.lock()
	mut si := st.single_instance_mgr
	st.mu.unlock()
	if !isnil(si) {
		si.close()
	}
}

// set_updater_manager attaches a build-time-configured `updater_plugin.Manager`
// to `a`. Public keys and endpoints must be provided here or via
// `configure_updater_from_vulpi_json`, never by web pages.
pub fn (a Adapters) set_updater_manager(mgr &updater_plugin.Manager) {
	mut st := a.state
	st.mu.lock()
	st.updater_mgr = unsafe { mgr }
	st.mu.unlock()
	mut m := unsafe { mgr }
	m.set_progress_callback(fn [a] (ev updater.UpdateProgressEvent) {
		mut bus := a.event_bus()
		bus.dispatch(PageEvent{
			source_window: 'native'
			event:         'updater:progress'
			payload:       json2.encode(ev)
		})
	})
}

// configure_updater_from_vulpi_json parses the `updater` section of a
// build-time `vulpi.config.json` document and binds the resulting updater.
pub fn (a Adapters) configure_updater_from_vulpi_json(raw_json string, current_version string) ! {
	mgr := updater_plugin.new_manager_from_vulpi_json(raw_json, current_version)!
	a.set_updater_manager(mgr)
}

// updater_manager returns the attached `updater_plugin.Manager` or nil if unconfigured.
pub fn (a Adapters) updater_manager() &updater_plugin.Manager {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.updater_mgr
}

// register_wave2_track2_adapters registers all `tray.*`, `deep_link.*`,
// `single_instance.*`, and `updater.*` IPC command handlers on `router`.
pub fn register_wave2_track2_adapters(mut router ipc.Router, a Adapters) {
	router.register(command_tray_create, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_create(msg)!
	})
	router.register(command_tray_set_icon, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_set_icon(msg)!
	})
	router.register(command_tray_set_title, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_set_title(msg)!
	})
	router.register(command_tray_set_tooltip, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_set_tooltip(msg)!
	})
	router.register(command_tray_set_menu, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_set_menu(msg)!
	})
	router.register(command_tray_set_visible, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_set_visible(msg)!
	})
	router.register(command_tray_remove, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_remove(msg)!
	})
	router.register(command_tray_host_status, fn [a] (msg ipc.Message) !string {
		return a.handle_tray_host_status(msg)!
	})
	router.register(command_deep_link_get_current, fn [a] (msg ipc.Message) !string {
		return a.handle_deep_link_get_current(msg)!
	})
	router.register(command_deep_link_schemes, fn [a] (msg ipc.Message) !string {
		return a.handle_deep_link_schemes(msg)!
	})
	router.register(command_single_instance_status, fn [a] (msg ipc.Message) !string {
		return a.handle_single_instance_status(msg)!
	})
	router.register(command_updater_check, fn [a] (msg ipc.Message) !string {
		return a.handle_updater_check(msg)!
	})
	router.register(command_updater_download, fn [a] (msg ipc.Message) !string {
		return a.handle_updater_download(msg)!
	})
	router.register(command_updater_install, fn [a] (msg ipc.Message) !string {
		return a.handle_updater_install(msg)!
	})
	router.register(command_updater_cancel, fn [a] (msg ipc.Message) !string {
		return a.handle_updater_cancel(msg)!
	})
	router.register(command_updater_confirm_healthy, fn [a] (msg ipc.Message) !string {
		return a.handle_updater_confirm_healthy(msg)!
	})
	router.register(command_updater_relaunch, fn [a] (msg ipc.Message) !string {
		return a.handle_updater_relaunch(msg)!
	})
}

fn decode_tray_icon_from_map(obj map[string]json2.Any) !tray.TrayIcon {
	mut name := json_str(obj, 'name')
	if name == '' {
		name = json_str(obj, 'icon_name')
	}
	path := json_str(obj, 'path')
	png_b64 := if b := obj['png_b64'] {
		b.str()
	} else if b := obj['pngB64'] {
		b.str()
	} else {
		''
	}
	mut png_bytes := []u8{}
	if png_b64.trim_space() != '' {
		png_bytes = base64.decode_strict(png_b64.trim_space()) or {
			return error('tray: invalid base64 in icon.png_b64')
		}
	} else if arr := obj['png_bytes'] {
		for item in arr.as_array() {
			png_bytes << u8(item.int())
		}
	} else if arr := obj['pngBytes'] {
		for item in arr.as_array() {
			png_bytes << u8(item.int())
		}
	}
	mut rgba := []u8{}
	if arr := obj['rgba'] {
		for item in arr.as_array() {
			rgba << u8(item.int())
		}
	}
	width := json_int(obj, 'width', 0)
	height := json_int(obj, 'height', 0)
	is_template := json_bool(obj, 'is_template', false) || json_bool(obj, 'isTemplate', false)
	if path != '' && png_bytes.len == 0 && rgba.len == 0 && name == '' {
		return tray.load_icon_from_file(path, is_template)
	}
	return tray.TrayIcon{
		name:        name
		path:        path
		png_bytes:   png_bytes
		rgba:        rgba
		width:       width
		height:      height
		is_template: is_template
	}
}

fn decode_tray_menu_items(raw_any json2.Any) ![]hosts.DesktopMenuItem {
	arr := raw_any.as_array()
	mut out := []hosts.DesktopMenuItem{cap: arr.len}
	for item_any in arr {
		m := item_any.as_map()
		mut children := []hosts.DesktopMenuItem{}
		if ch_any := m['children'] {
			children = decode_tray_menu_items(ch_any)!
		}
		mut kind := json_str(m, 'kind')
		if kind == '' {
			kind = if children.len > 0 { 'submenu' } else { 'action' }
		}
		out << hosts.DesktopMenuItem{
			kind:        kind
			id:          json_str(m, 'id')
			label:       json_str(m, 'label')
			enabled:     json_bool(m, 'enabled', true)
			children:    children
			accelerator: json_str(m, 'accelerator')
			role:        if r := m['role'] { r.str() } else { 'none' }
			checked:     json_bool(m, 'checked', false)
			is_check:    json_bool(m, 'is_check', false) || json_bool(m, 'isCheck', false)
			visible:     json_bool(m, 'visible', true)
			icon_path:   if ip := m['icon_path'] {
				ip.str()
			} else {
				json_str(m, 'iconPath')
			}
		}
	}
	return out
}

fn (a Adapters) handle_tray_create(msg ipc.Message) !string {
	a.require_capability(command_tray_create)!
	mut obj := map[string]json2.Any{}
	if msg.payload.trim_space() != '' {
		parsed := json2.decode[json2.Any](msg.payload.trim_space()) or {
			return error('tray.create: invalid JSON payload: ${err.msg()}')
		}
		obj = parsed.as_map()
	}
	mut id := json_str(obj, 'id')
	if id == '' {
		id = 'main'
	}
	mut icon := tray.TrayIcon{
		name: 'application-x-executable'
	}
	if icon_any := obj['icon'] {
		if icon_any is map[string]json2.Any {
			icon = decode_tray_icon_from_map(icon_any.as_map())!
		}
	}
	mut menu := []hosts.DesktopMenuItem{}
	if menu_any := obj['menu'] {
		menu = decode_tray_menu_items(menu_any)!
	}
	mut tooltip := json_str(obj, 'tooltip')
	if tooltip == '' {
		tooltip = 'Vulpi'
	}
	cfg := tray.TrayConfig{
		id:                      id
		icon:                    icon
		title:                   json_str(obj, 'title')
		tooltip:                 tooltip
		menu:                    menu
		visible:                 json_bool(obj, 'visible', true)
		show_menu_on_left_click: json_bool(obj, 'show_menu_on_left_click', true)
			&& json_bool(obj, 'showMenuOnLeftClick', true)
		start_hidden:            json_bool(obj, 'start_hidden', false)
			|| json_bool(obj, 'startHidden', false)
		require_host:            json_bool(obj, 'require_host', false)
			|| json_bool(obj, 'requireHost', false)
	}
	mut mgr := a.tray_manager()
	_ = mgr.create(cfg)!
	return json2.encode(TrayCreateResult{
		id:          cfg.id
		visible:     cfg.visible
		host_status: mgr.host_status()
	})
}

fn (a Adapters) handle_tray_set_icon(msg ipc.Message) !string {
	a.require_capability(command_tray_set_icon)!
	parsed := json2.decode[json2.Any](msg.payload.trim_space()) or {
		return error('tray.set_icon: invalid JSON payload: ${err.msg()}')
	}
	obj := parsed.as_map()
	id := if s := obj['id'] { s.str() } else { 'main' }
	icon_map := if ic := obj['icon'] {
		ic.as_map()
	} else {
		obj
	}
	icon := decode_tray_icon_from_map(icon_map)!
	mut mgr := a.tray_manager()
	mgr.set_icon(id, icon)!
	return a.ok_result()
}

fn (a Adapters) handle_tray_set_title(msg ipc.Message) !string {
	a.require_capability(command_tray_set_title)!
	parsed := json2.decode[json2.Any](msg.payload.trim_space()) or {
		return error('tray.set_title: invalid JSON payload: ${err.msg()}')
	}
	obj := parsed.as_map()
	id := if s := obj['id'] { s.str() } else { 'main' }
	title := json_str(obj, 'title')
	mut mgr := a.tray_manager()
	mgr.set_title(id, title)!
	return a.ok_result()
}

fn (a Adapters) handle_tray_set_tooltip(msg ipc.Message) !string {
	a.require_capability(command_tray_set_tooltip)!
	parsed := json2.decode[json2.Any](msg.payload.trim_space()) or {
		return error('tray.set_tooltip: invalid JSON payload: ${err.msg()}')
	}
	obj := parsed.as_map()
	id := if s := obj['id'] { s.str() } else { 'main' }
	tooltip := json_str(obj, 'tooltip')
	mut mgr := a.tray_manager()
	mgr.set_tooltip(id, tooltip)!
	return a.ok_result()
}

fn (a Adapters) handle_tray_set_menu(msg ipc.Message) !string {
	a.require_capability(command_tray_set_menu)!
	parsed := json2.decode[json2.Any](msg.payload.trim_space()) or {
		return error('tray.set_menu: invalid JSON payload: ${err.msg()}')
	}
	obj := parsed.as_map()
	id := if s := obj['id'] { s.str() } else { 'main' }
	items_any := obj['items'] or {
		obj['menu'] or { return error('tray.set_menu: missing "items" array') }
	}
	items := decode_tray_menu_items(items_any)!
	mut mgr := a.tray_manager()
	mgr.set_menu(id, items)!
	return a.ok_result()
}

fn (a Adapters) handle_tray_set_visible(msg ipc.Message) !string {
	a.require_capability(command_tray_set_visible)!
	parsed := json2.decode[json2.Any](msg.payload.trim_space()) or {
		return error('tray.set_visible: invalid JSON payload: ${err.msg()}')
	}
	obj := parsed.as_map()
	id := if s := obj['id'] { s.str() } else { 'main' }
	visible := json_bool(obj, 'visible', true)
	mut mgr := a.tray_manager()
	mgr.set_visible(id, visible)!
	return a.ok_result()
}

fn (a Adapters) handle_tray_remove(msg ipc.Message) !string {
	a.require_capability(command_tray_remove)!
	mut id := msg.payload.trim_space()
	if id.starts_with('{') {
		parsed := json2.decode[json2.Any](id) or {
			return error('tray.remove: invalid JSON payload: ${err.msg()}')
		}
		id = json_str(parsed.as_map(), 'id')
	}
	if id == '' {
		id = 'main'
	}
	mut mgr := a.tray_manager()
	mgr.remove(id)!
	return a.ok_result()
}

fn (a Adapters) handle_tray_host_status(_msg ipc.Message) !string {
	a.require_capability(command_tray_host_status)!
	mut mgr := a.tray_manager()
	return json2.encode(mgr.host_status())
}

fn (a Adapters) handle_deep_link_get_current(_msg ipc.Message) !string {
	a.require_capability(command_deep_link_get_current)!
	mut mgr := a.deep_link_manager()
	urls := mgr.get_current()
	return json2.encode(DeepLinkCurrentPayload{
		urls: urls
	})
}

fn (a Adapters) handle_deep_link_schemes(_msg ipc.Message) !string {
	a.require_capability(command_deep_link_schemes)!
	mut mgr := a.deep_link_manager()
	return json2.encode(DeepLinkSchemesPayload{
		routes: mgr.rules()
	})
}

fn (a Adapters) handle_single_instance_status(_msg ipc.Message) !string {
	a.require_capability(command_single_instance_status)!
	mut mgr := a.single_instance_manager()
	return json2.encode(mgr.status())
}

fn (a Adapters) handle_updater_check(msg ipc.Message) !string {
	a.require_capability(command_updater_check)!
	mut mgr := a.updater_manager()
	if isnil(mgr) {
		return error('updater.check: updater is not configured with build-time keys and endpoints')
	}
	mut headers := map[string]string{}
	mut proxy_url := ''
	mut timeout_ms := 0
	trimmed := msg.payload.trim_space()
	if trimmed != '' && trimmed != '{}' {
		parsed := json2.decode[json2.Any](trimmed) or {
			return error('updater.check: invalid JSON payload: ${err.msg()}')
		}
		obj := parsed.as_map()
		// Security invariant (#243): public keys and endpoints must NEVER come from the web page.
		for forbidden in ['pubkey', 'public_key', 'publicKey', 'trusted_keys', 'trustedKeys',
			'endpoints', 'target', 'arch'] {
			if forbidden in obj {
				return error('updater.check: "${forbidden}" cannot be supplied by web content; keys and policy must be embedded at build time')
			}
		}
		if hdr_any := obj['headers'] {
			if hdr_any is map[string]json2.Any {
				for k, v in hdr_any {
					if v is string {
						headers[k] = v
					}
				}
			}
		}
		proxy_url = if p := obj['proxy_url'] {
			p.str()
		} else {
			json_str(obj, 'proxy')
		}
		timeout_ms = json_int(obj, 'timeout_ms', json_int(obj, 'timeoutMs', 0))
	}
	avail := mgr.check(
		headers:    headers
		proxy_url:  proxy_url
		timeout_ms: timeout_ms
	)!
	return json2.encode(UpdaterCheckPayload{
		available:       avail.available
		current_version: avail.current_version
		version:         avail.version
		channel:         avail.channel
		notes:           avail.notes
		pub_date:        avail.pub_date
		platform:        avail.platform
		arch:            avail.arch
		format:          avail.format
	})
}

fn (a Adapters) handle_updater_download(msg ipc.Message) !string {
	a.require_capability(command_updater_download)!
	mut mgr := a.updater_manager()
	if isnil(mgr) {
		return error('updater.download: updater is not configured')
	}
	mut channel_id := ''
	trimmed := msg.payload.trim_space()
	if trimmed != '' && trimmed != '{}' {
		if trimmed.starts_with('{') {
			parsed := json2.decode[json2.Any](trimmed) or {
				return error('updater.download: invalid JSON payload: ${err.msg()}')
			}
			obj := parsed.as_map()
			channel_id = if c := obj['channel_id'] {
				c.str()
			} else {
				json_str(obj, 'channelId')
			}
		}
	}
	mut extra_cb := ?updater.UpdateProgressCallback(none)
	if channel_id != '' {
		cid := channel_id
		extra_cb = updater.UpdateProgressCallback(fn [a, cid] (ev updater.UpdateProgressEvent) {
			mut st := a.state
			st.mu.lock()
			emitter := st.channel_emit
			st.mu.unlock()
			kind := match ev.event {
				'finished' { ipc.ChannelEventKind.end }
				'cancelled' { ipc.ChannelEventKind.error }
				else { ipc.ChannelEventKind.data }
			}
			emitter(cid, kind, json2.encode(ev))
		})
	}
	staged := mgr.download(extra_cb)!
	return json2.encode(UpdaterDownloadPayload{
		staged:    true
		version:   staged.version
		sha256:    staged.sha256
		is_bundle: staged.is_bundle
	})
}

fn (a Adapters) handle_updater_install(_msg ipc.Message) !string {
	a.require_capability(command_updater_install)!
	mut mgr := a.updater_manager()
	if isnil(mgr) {
		return error('updater.install: updater is not configured')
	}
	res := mgr.install()!
	return json2.encode(UpdaterInstallPayload{
		installed:                  res.installed
		version:                    res.version
		previous_version:           res.previous_version
		strategy:                   res.strategy
		requires_relaunch:          res.requires_relaunch
		managed_by_package_manager: res.managed_by_package_manager
		detail:                     res.detail
	})
}

fn (a Adapters) handle_updater_cancel(_msg ipc.Message) !string {
	a.require_capability(command_updater_cancel)!
	mut mgr := a.updater_manager()
	if isnil(mgr) {
		return json2.encode(UpdaterCancelPayload{
			ok:        true
			cancelled: false
		})
	}
	return json2.encode(UpdaterCancelPayload{
		ok:        true
		cancelled: mgr.cancel()
	})
}

fn (a Adapters) handle_updater_confirm_healthy(_msg ipc.Message) !string {
	a.require_capability(command_updater_confirm_healthy)!
	mut mgr := a.updater_manager()
	if isnil(mgr) {
		return error('updater.confirm_healthy: updater is not configured')
	}
	mgr.confirm_healthy()!
	return a.ok_result()
}

fn (a Adapters) handle_updater_relaunch(_msg ipc.Message) !string {
	a.require_capability(command_updater_relaunch)!
	mut mgr := a.updater_manager()
	if isnil(mgr) {
		return error('updater.relaunch: updater is not configured')
	}
	cmd := mgr.relaunch()!
	return json2.encode(UpdaterRelaunchPayload{
		ok:      true
		command: cmd
	})
}

fn json_str(m map[string]json2.Any, key string) string {
	v := m[key] or { return '' }
	return match v {
		string { v }
		else { '' }
	}
}

fn json_int(m map[string]json2.Any, key string, fallback int) int {
	v := m[key] or { return fallback }
	return match v {
		int { v }
		i64 { int(v) }
		f64 { int(v) }
		else { fallback }
	}
}

fn json_bool(m map[string]json2.Any, key string, fallback bool) bool {
	v := m[key] or { return fallback }
	return match v {
		bool { v }
		else { fallback }
	}
}

// wave2_track2_command_specs returns `ipc.CommandSpec` descriptors for all
// tray, deep-link, single-instance, and in-app updater IPC commands.
pub fn wave2_track2_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:          command_tray_create
			description:      'Create a system tray icon with optional custom menu, icon image, title, tooltip, and start_hidden.'
			capability:       command_tray_create
			payload_format:   'json'
			input_type_name:  'TrayCreateInput'
			output_type_name: 'TrayCreateResult'
		},
		ipc.CommandSpec{
			command:         command_tray_set_icon
			description:     'Update a tray icon image (theme name, file path, PNG bytes, RGBA pixels, or macOS template flag).'
			capability:      command_tray_set_icon
			payload_format:  'json'
			input_type_name: 'TraySetIconInput'
			output_kind:     .void_type
		},
		ipc.CommandSpec{
			command:         command_tray_set_title
			description:     'Update the text title displayed beside a tray icon.'
			capability:      command_tray_set_title
			payload_format:  'json'
			input_type_name: 'TraySetTitleInput'
			output_kind:     .void_type
		},
		ipc.CommandSpec{
			command:         command_tray_set_tooltip
			description:     'Update the hover tooltip of a tray icon.'
			capability:      command_tray_set_tooltip
			payload_format:  'json'
			input_type_name: 'TraySetTooltipInput'
			output_kind:     .void_type
		},
		ipc.CommandSpec{
			command:         command_tray_set_menu
			description:     'Replace the custom menu hierarchy (submenus, check items, separators) of a tray icon.'
			capability:      command_tray_set_menu
			payload_format:  'json'
			input_type_name: 'TraySetMenuInput'
			output_kind:     .void_type
		},
		ipc.CommandSpec{
			command:         command_tray_set_visible
			description:     'Show or hide a tray icon at runtime.'
			capability:      command_tray_set_visible
			payload_format:  'json'
			input_type_name: 'TraySetVisibleInput'
			output_kind:     .void_type
		},
		ipc.CommandSpec{
			command:         command_tray_remove
			description:     'Destroy a managed tray icon.'
			capability:      command_tray_remove
			payload_format:  'json'
			input_type_name: 'TrayRemoveInput'
			output_kind:     .void_type
		},
		ipc.CommandSpec{
			command:          command_tray_host_status
			description:      'Probe OS tray host availability (reporting missing Linux tray hosts explicitly).'
			capability:       command_tray_host_status
			payload_format:   'empty'
			output_type_name: 'TrayHostStatus'
		},
		ipc.CommandSpec{
			command:          command_deep_link_get_current
			description:      'Return cold-start or current validated deep links and flush any pre-ready queued links.'
			capability:       command_deep_link_get_current
			payload_format:   'empty'
			output_type_name: 'DeepLinkCurrentPayload'
		},
		ipc.CommandSpec{
			command:          command_deep_link_schemes
			description:      'Return the declared allowed deep-link schemes and authorities.'
			capability:       command_deep_link_schemes
			payload_format:   'empty'
			output_type_name: 'DeepLinkSchemesPayload'
		},
		ipc.CommandSpec{
			command:          command_single_instance_status
			description:      'Query active single-instance ownership and forwarding status.'
			capability:       command_single_instance_status
			payload_format:   'empty'
			output_type_name: 'SingleInstanceStatus'
		},
		ipc.CommandSpec{
			command:          command_updater_check
			description:      'Check configured endpoints for a signed update using build-time trusted public keys.'
			capability:       command_updater_check
			payload_format:   'json'
			input_type_name:  'UpdaterCheckInput'
			output_type_name: 'UpdaterCheckPayload'
		},
		ipc.CommandSpec{
			command:          command_updater_download
			description:      'Stream, SHA-256-verify, and stage the available update with progress notifications.'
			capability:       command_updater_download
			payload_format:   'json'
			input_type_name:  'UpdaterDownloadInput'
			output_type_name: 'UpdaterDownloadPayload'
		},
		ipc.CommandSpec{
			command:          command_updater_install
			description:      'Install the staged update according to the detected OS package format.'
			capability:       command_updater_install
			payload_format:   'empty'
			output_type_name: 'UpdaterInstallPayload'
		},
		ipc.CommandSpec{
			command:          command_updater_cancel
			description:      'Cancel an in-flight update download.'
			capability:       command_updater_cancel
			payload_format:   'empty'
			output_type_name: 'UpdaterCancelPayload'
		},
		ipc.CommandSpec{
			command:        command_updater_confirm_healthy
			description:    'Confirm the updated build booted cleanly and remove rollback backup artifacts.'
			capability:     command_updater_confirm_healthy
			payload_format: 'empty'
			output_kind:    .void_type
		},
		ipc.CommandSpec{
			command:          command_updater_relaunch
			description:      'Relaunch the application after installing an update.'
			capability:       command_updater_relaunch
			payload_format:   'empty'
			output_type_name: 'UpdaterRelaunchPayload'
		},
	]
}
