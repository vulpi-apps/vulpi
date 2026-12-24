// Module vulpi.plugins.tray provides a multi-icon, thread-safe system tray
// controller with custom menus (submenus, check items, separators), click /
// double-click / hover events, icon sources (theme name, file path, PNG bytes,
// RGBA pixels, macOS template icons), runtime updates from worker threads,
// start-hidden integration with `hosts.WindowHost`, and explicit Linux tray
// host availability reporting.
module tray

import os
import sync
import vulpi.plugins.hosts

// max_tray_icon_bytes caps raw PNG/RGBA icon payloads at 4 MiB.
pub const max_tray_icon_bytes = 4 * 1024 * 1024

// max_tray_menu_depth bounds submenu nesting depth to prevent pathological trees.
pub const max_tray_menu_depth = 8

// max_tray_icons caps simultaneous tray icons managed by one application.
pub const max_tray_icons = 16

// tray_event_name is the bridge event emitted for tray icon pointer/click/menu events.
pub const tray_event_name = 'tray:event'

// tray_menu_action_event is the bridge event emitted when a tray menu item is activated.
pub const tray_menu_action_event = 'tray:menu_action'

// TrayMouseButton identifies the pointer button involved in a tray click event.
pub enum TrayMouseButton {
	left
	right
	middle
}

// TrayEventKind classifies native tray interaction events.
pub enum TrayEventKind {
	click
	double_click
	enter
	move
	leave
	menu_action
}

// TrayPosition holds logical coordinates for a tray pointer event.
pub struct TrayPosition {
pub:
	// x is the horizontal screen coordinate.
	x f64
	// y is the vertical screen coordinate.
	y f64
}

// TrayRect holds the screen bounding box of a tray icon when reported by the OS.
pub struct TrayRect {
pub:
	// x is the left edge in screen coordinates.
	x f64
	// y is the top edge in screen coordinates.
	y f64
	// width is the icon width.
	width f64
	// height is the icon height.
	height f64
}

// TrayEvent describes a click, double-click, hover, or custom menu action event.
pub struct TrayEvent {
pub:
	// tray_id identifies which tray icon emitted this event.
	tray_id string
	// kind classifies the event (`click`, `double_click`, `enter`, `move`, `leave`, `menu_action`).
	kind TrayEventKind
	// button is the mouse button for click/double-click events.
	button TrayMouseButton
	// position is the pointer location for mouse events.
	position TrayPosition
	// rect is the icon bounds when available.
	rect TrayRect
	// menu_item_id is set when `kind == .menu_action`.
	menu_item_id string
	// checked carries the updated check state for checkable menu items.
	checked bool
}

// TrayIcon describes an icon supplied by theme name, file path, PNG bytes, or RGBA pixels.
pub struct TrayIcon {
pub:
	// name selects a platform theme or stock icon name (e.g. `application-x-executable`).
	name string
	// path loads an icon image from a local file path.
	path string
	// png_bytes supplies PNG-encoded image bytes directly.
	png_bytes []u8
	// rgba supplies raw RGBA8888 pixels (`width * height * 4` bytes).
	rgba []u8
	// width is the pixel width of `rgba`.
	width int
	// height is the pixel height of `rgba`.
	height int
	// is_template marks a monochrome template icon on macOS (`NSImage.setTemplate(true)`).
	is_template bool
}

// is_empty reports whether no icon source was specified.
pub fn (icon TrayIcon) is_empty() bool {
	return icon.name.trim_space() == '' && icon.path.trim_space() == ''
		&& icon.png_bytes.len == 0 && icon.rgba.len == 0
}

// validate verifies icon dimensions, PNG magic header, size caps, and NUL-byte hygiene.
pub fn (icon TrayIcon) validate() ! {
	if icon.name.contains('\x00') || icon.name.contains('/') || icon.name.contains('\\') {
		return error('tray: icon name must not contain path separators or NUL bytes')
	}
	if icon.path.contains('\x00') {
		return error('tray: icon path must not contain NUL bytes')
	}
	if icon.png_bytes.len > 0 {
		if icon.png_bytes.len > max_tray_icon_bytes {
			return error('tray: icon PNG exceeds ${max_tray_icon_bytes} bytes')
		}
		if icon.png_bytes.len < 8 || icon.png_bytes[0] != 0x89 || icon.png_bytes[1] != `P`
			|| icon.png_bytes[2] != `N` || icon.png_bytes[3] != `G` {
			return error('tray: icon png_bytes does not start with a valid PNG signature')
		}
	}
	if icon.rgba.len > 0 {
		if icon.rgba.len > max_tray_icon_bytes {
			return error('tray: icon RGBA exceeds ${max_tray_icon_bytes} bytes')
		}
		if icon.width <= 0 || icon.height <= 0 {
			return error('tray: icon RGBA requires positive width and height')
		}
		expected := i64(icon.width) * i64(icon.height) * 4
		if i64(icon.rgba.len) != expected {
			return error('tray: icon RGBA length ${icon.rgba.len} does not match ${icon.width}x${icon.height}x4 (${expected})')
		}
	}
}

// load_icon_from_file reads a PNG icon file from `path` into a validated `TrayIcon`.
pub fn load_icon_from_file(path string, is_template bool) !TrayIcon {
	trimmed := path.trim_space()
	if trimmed == '' || trimmed.contains('\x00') {
		return error('tray: invalid icon file path')
	}
	if !os.is_file(trimmed) {
		return error('tray: icon file not found: ${trimmed}')
	}
	data := os.read_bytes(trimmed)!
	icon := TrayIcon{
		path:        trimmed
		png_bytes:   data
		is_template: is_template
	}
	icon.validate()!
	return icon
}

// TrayHostStatus reports whether the current OS session provides a working tray host.
pub struct TrayHostStatus {
pub:
	// available is true when a tray host is reachable (e.g. Linux SNI watcher, macOS menu bar, Windows Shell).
	available bool
	// backend identifies the active backend (`sni`, `xembed`, `ns_status_item`, `shell_notify_icon`, `memory`, `unavailable`).
	backend string
	// reason explains why a tray host is unavailable (for example, missing SNI host on Linux).
	reason string
}

// TrayConfig configures a managed tray icon.
@[params]
pub struct TrayConfig {
pub:
	// id uniquely identifies the tray icon so an app can own multiple tray icons.
	id string = 'main'
	// icon configures the tray icon source (name, file path, PNG bytes, or RGBA pixels).
	icon TrayIcon = TrayIcon{
		name: 'application-x-executable'
	}
	// title sets optional text displayed next to the tray icon (macOS menu bar / Linux SNI label).
	title string
	// tooltip sets the hover tooltip text.
	tooltip string = 'Vulpi'
	// menu defines the custom menu hierarchy (action items, check items, submenus, separators).
	menu []hosts.DesktopMenuItem
	// visible controls whether the tray icon is initially shown.
	visible bool = true
	// show_menu_on_left_click toggles whether left-clicking opens the custom menu.
	show_menu_on_left_click bool = true
	// start_hidden hides the primary window on creation so the app runs tray-only until restored.
	start_hidden bool
	// require_host fails `create()` when no native tray host is available on Linux.
	require_host bool
}

// validate checks tray ID, icon, text fields, and custom menu hierarchy.
pub fn (cfg TrayConfig) validate() ! {
	validate_tray_id(cfg.id)!
	if cfg.tooltip.contains('\x00') {
		return error('tray: tooltip must not contain NUL bytes')
	}
	if cfg.title.contains('\x00') {
		return error('tray: title must not contain NUL bytes')
	}
	cfg.icon.validate()!
	validate_tray_menu(cfg.menu)!
}

// validate_tray_id rejects empty, overlong, or control-character tray identifiers.
pub fn validate_tray_id(id string) ! {
	trimmed := id.trim_space()
	if trimmed == '' || trimmed.len > 64 {
		return error('tray: id must be 1..64 characters')
	}
	for ch in trimmed {
		is_ok := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
			|| ch == `-` || ch == `_` || ch == `.`
		if !is_ok {
			return error('tray: id "${trimmed}" contains invalid character')
		}
	}
}

// validate_tray_menu validates a custom menu tree (depth, duplicate IDs, NUL bytes).
pub fn validate_tray_menu(items []hosts.DesktopMenuItem) ! {
	mut seen := map[string]bool{}
	validate_tray_menu_depth(items, 0, mut seen)!
}

fn validate_tray_menu_depth(items []hosts.DesktopMenuItem, depth int, mut seen map[string]bool) ! {
	if depth > max_tray_menu_depth {
		return error('tray: menu nesting exceeds maximum depth (${max_tray_menu_depth})')
	}
	for item in items {
		if item.id.contains('\x00') || item.label.contains('\x00') || item.accelerator.contains('\x00') {
			return error('tray: menu item fields must not contain NUL bytes')
		}
		if item.kind == 'separator' || item.role == 'separator' {
			continue
		}
		if item.id.trim_space() != '' {
			if seen[item.id] {
				return error('tray: duplicate menu item id "${item.id}"')
			}
			seen[item.id] = true
		}
		if item.children.len > 0 {
			validate_tray_menu_depth(item.children, depth + 1, mut seen)!
		}
	}
}

// TrayUpdateOp represents a single thread-safe mutation queued for the UI main thread.
pub struct TrayUpdateOp {
pub:
	// tray_id identifies the target tray icon.
	tray_id string
	// kind names the update (`create`, `icon`, `title`, `tooltip`, `menu`, `visible`, `destroy`).
	kind string
}

// TrayBackend abstracts platform-specific tray rendering (Linux SNI/dbusmenu,
// macOS NSStatusItem, Windows Shell_NotifyIcon, or in-memory test backends).
pub interface TrayBackend {
mut:
	// probe_host checks whether a tray host is available in the current session.
	probe_host() TrayHostStatus
	// create_tray creates a native tray icon with `cfg`.
	create_tray(cfg TrayConfig) !
	// set_icon updates the icon for `id`.
	set_icon(id string, icon TrayIcon) !
	// set_title updates the text label beside the icon for `id`.
	set_title(id string, title string) !
	// set_tooltip updates the hover tooltip for `id`.
	set_tooltip(id string, tooltip string) !
	// set_menu replaces the custom menu for `id`.
	set_menu(id string, items []hosts.DesktopMenuItem) !
	// set_visible shows or hides tray icon `id`.
	set_visible(id string, visible bool) !
	// destroy_tray destroys tray icon `id`.
	destroy_tray(id string) !
}

// TrayEventCallback handles native tray click, hover, and menu action events.
pub type TrayEventCallback = fn (ev TrayEvent)

// TraySnapshot captures the immutable state of one managed tray icon.
pub struct TraySnapshot {
pub:
	// id is the tray icon identifier.
	id string
	// icon is the active icon source.
	icon TrayIcon
	// title is the active text title beside the icon.
	title string
	// tooltip is the active hover tooltip.
	tooltip string
	// menu is the active custom menu tree.
	menu []hosts.DesktopMenuItem
	// visible is whether the icon is currently shown.
	visible bool
	// show_menu_on_left_click controls left-click menu popup behavior.
	show_menu_on_left_click bool
	// start_hidden records whether the app started hidden with this tray icon.
	start_hidden bool
}

// DbusMenuNode represents a flattened `com.canonical.dbusmenu` layout node for Linux SNI.
pub struct DbusMenuNode {
pub:
	// numeric_id is the unique positive dbusmenu item ID (0 is root).
	numeric_id int
	// item_id is the Vulpi menu item string identifier.
	item_id string
	// label is the visible UTF-8 menu label.
	label string
	// item_type is `'standard'` or `'separator'`.
	item_type string
	// enabled is whether the item is sensitive.
	enabled bool
	// visible is whether the item is shown.
	visible bool
	// toggle_type is `'checkmark'` for check items or `''` otherwise.
	toggle_type string
	// toggle_state is `1` when checked, `0` when unchecked, `-1` when not checkable.
	toggle_state int
	// children holds submenu child nodes.
	children []DbusMenuNode
}

// build_dbusmenu_layout converts Vulpi `DesktopMenuItem` trees into a
// `com.canonical.dbusmenu` node hierarchy used by Linux SNI hosts.
pub fn build_dbusmenu_layout(items []hosts.DesktopMenuItem) DbusMenuNode {
	children, _ := build_dbusmenu_children(items, 1)
	return DbusMenuNode{
		numeric_id:   0
		item_id:      'root'
		item_type:    'standard'
		enabled:      true
		visible:      true
		toggle_state: -1
		children:     children
	}
}

fn build_dbusmenu_children(items []hosts.DesktopMenuItem, start_id int) ([]DbusMenuNode, int) {
	mut next_id := start_id
	mut out := []DbusMenuNode{cap: items.len}
	for item in items {
		nid := next_id
		next_id++
		is_sep := item.kind == 'separator' || item.role == 'separator'
		mut children := []DbusMenuNode{}
		if item.children.len > 0 {
			children, next_id = build_dbusmenu_children(item.children, next_id)
		}
		out << DbusMenuNode{
			numeric_id:   nid
			item_id:      item.id
			label:        item.label
			item_type:    if is_sep { 'separator' } else { 'standard' }
			enabled:      item.enabled
			visible:      item.visible
			toggle_type:  if item.is_check { 'checkmark' } else { '' }
			toggle_state: if item.is_check {
				if item.checked { 1 } else { 0 }
			} else {
				-1
			}
			children:     children
		}
	}
	return out, next_id
}

// probe_host_environment probes OS environment signals to determine whether a
// native tray host is available. On Linux, it explicitly reports when no
// session D-Bus / StatusNotifierWatcher or X11 display tray host is present.
pub fn probe_host_environment(env map[string]string, has_sni_watcher bool) TrayHostStatus {
	$if darwin {
		return TrayHostStatus{
			available: true
			backend:   'ns_status_item'
			reason:    'macOS NSStatusItem status bar available'
		}
	} $else $if windows {
		return TrayHostStatus{
			available: true
			backend:   'shell_notify_icon'
			reason:    'Windows Shell_NotifyIcon taskbar notification area available'
		}
	} $else {
		dbus_addr := env['DBUS_SESSION_BUS_ADDRESS'] or { '' }
		wayland := env['WAYLAND_DISPLAY'] or { '' }
		x11 := env['DISPLAY'] or { '' }
		if dbus_addr.trim_space() != '' && has_sni_watcher {
			return TrayHostStatus{
				available: true
				backend:   'sni'
				reason:    'Linux StatusNotifierItem (org.kde.StatusNotifierWatcher) available'
			}
		}
		if wayland.trim_space() != '' {
			return TrayHostStatus{
				available: false
				backend:   'unavailable'
				reason:    'missing tray host on Linux Wayland session: org.kde.StatusNotifierWatcher is not registered on D-Bus'
			}
		}
		if x11.trim_space() != '' {
			return TrayHostStatus{
				available: false
				backend:   'unavailable'
				reason:    'missing tray host on Linux X11 session: neither StatusNotifierWatcher nor an XEmbed tray manager was detected'
			}
		}
		return TrayHostStatus{
			available: false
			backend:   'unavailable'
			reason:    'missing tray host on Linux: headless session without DISPLAY, WAYLAND_DISPLAY, or DBUS_SESSION_BUS_ADDRESS'
		}
	}
}

// probe_current_host inspects the current process environment for a tray host.
pub fn probe_current_host() TrayHostStatus {
	mut env := map[string]string{}
	for key in ['DBUS_SESSION_BUS_ADDRESS', 'WAYLAND_DISPLAY', 'DISPLAY', 'XDG_SESSION_TYPE'] {
		val := os.getenv(key)
		if val != '' {
			env[key] = val
		}
	}
	mut has_sni := false
	$if linux {
		if env['DBUS_SESSION_BUS_ADDRESS'] != '' {
			if gdbus := os.find_abs_path_of_executable('gdbus') {
				mut p := os.new_process(gdbus)
				p.set_args(['call', '--session', '--dest', 'org.freedesktop.DBus', '--object-path',
					'/org/freedesktop/DBus', '--method', 'org.freedesktop.DBus.NameHasOwner',
					'org.kde.StatusNotifierWatcher'])
				p.set_redirect_stdio()
				p.wait()
				out := p.stdout_slurp()
				code := p.code
				p.close()
				if code == 0 && out.contains('true') {
					has_sni = true
				}
			}
		}
	}
	return probe_host_environment(env, has_sni)
}

// MemoryTrayBackend is a thread-safe in-memory `TrayBackend` used as the
// default headless/adapter backend and in cross-platform unit tests.
@[heap]
pub struct MemoryTrayBackend {
mut:
	mu          sync.Mutex
	host_status TrayHostStatus = probe_current_host()
	trays       map[string]TrayConfig
	ops         []TrayUpdateOp
}

// new_memory_backend creates a `MemoryTrayBackend` with an optional custom `status`.
pub fn new_memory_backend(status ?TrayHostStatus) &MemoryTrayBackend {
	return &MemoryTrayBackend{
		host_status: status or { probe_current_host() }
	}
}

// set_host_status overrides the simulated tray host status (for tests).
pub fn (mut b MemoryTrayBackend) set_host_status(status TrayHostStatus) {
	b.mu.lock()
	defer { b.mu.unlock() }
	b.host_status = status
}

// probe_host returns the configured host availability status.
pub fn (mut b MemoryTrayBackend) probe_host() TrayHostStatus {
	b.mu.lock()
	defer { b.mu.unlock() }
	return b.host_status
}

// create_tray stores a tray configuration in memory.
pub fn (mut b MemoryTrayBackend) create_tray(cfg TrayConfig) ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	b.trays[cfg.id] = cfg
	b.ops << TrayUpdateOp{
		tray_id: cfg.id
		kind:    'create'
	}
}

// set_icon updates the stored icon.
pub fn (mut b MemoryTrayBackend) set_icon(id string, icon TrayIcon) ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	cur := b.trays[id] or { return error('tray: unknown tray id "${id}"') }
	b.trays[id] = TrayConfig{
		...cur
		icon: icon
	}
	b.ops << TrayUpdateOp{
		tray_id: id
		kind:    'icon'
	}
}

// set_title updates the stored title.
pub fn (mut b MemoryTrayBackend) set_title(id string, title string) ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	cur := b.trays[id] or { return error('tray: unknown tray id "${id}"') }
	b.trays[id] = TrayConfig{
		...cur
		title: title
	}
	b.ops << TrayUpdateOp{
		tray_id: id
		kind:    'title'
	}
}

// set_tooltip updates the stored tooltip.
pub fn (mut b MemoryTrayBackend) set_tooltip(id string, tooltip string) ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	cur := b.trays[id] or { return error('tray: unknown tray id "${id}"') }
	b.trays[id] = TrayConfig{
		...cur
		tooltip: tooltip
	}
	b.ops << TrayUpdateOp{
		tray_id: id
		kind:    'tooltip'
	}
}

// set_menu updates the stored menu items.
pub fn (mut b MemoryTrayBackend) set_menu(id string, items []hosts.DesktopMenuItem) ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	cur := b.trays[id] or { return error('tray: unknown tray id "${id}"') }
	b.trays[id] = TrayConfig{
		...cur
		menu: items.clone()
	}
	b.ops << TrayUpdateOp{
		tray_id: id
		kind:    'menu'
	}
}

// set_visible updates the stored visibility flag.
pub fn (mut b MemoryTrayBackend) set_visible(id string, visible bool) ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	cur := b.trays[id] or { return error('tray: unknown tray id "${id}"') }
	b.trays[id] = TrayConfig{
		...cur
		visible: visible
	}
	b.ops << TrayUpdateOp{
		tray_id: id
		kind:    'visible'
	}
}

// destroy_tray removes the tray entry.
pub fn (mut b MemoryTrayBackend) destroy_tray(id string) ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	if id !in b.trays {
		return error('tray: unknown tray id "${id}"')
	}
	b.trays.delete(id)
	b.ops << TrayUpdateOp{
		tray_id: id
		kind:    'destroy'
	}
}

// recorded_ops returns the history of applied backend operations.
pub fn (mut b MemoryTrayBackend) recorded_ops() []TrayUpdateOp {
	b.mu.lock()
	defer { b.mu.unlock() }
	return b.ops.clone()
}

// Tray is a handle to a single managed system tray icon. All setter methods
// are safe to call from any worker thread.
pub struct Tray {
pub:
	// id is the unique identifier of this tray icon.
	id string
mut:
	mgr &TrayManager
}

// set_icon updates the tray icon from any thread.
pub fn (mut t Tray) set_icon(icon TrayIcon) ! {
	t.mgr.set_icon(t.id, icon)!
}

// set_title updates the text label displayed next to the tray icon from any thread.
pub fn (mut t Tray) set_title(title string) ! {
	t.mgr.set_title(t.id, title)!
}

// set_tooltip updates the hover tooltip from any thread.
pub fn (mut t Tray) set_tooltip(tooltip string) ! {
	t.mgr.set_tooltip(t.id, tooltip)!
}

// set_menu replaces the custom menu tree from any thread.
pub fn (mut t Tray) set_menu(items []hosts.DesktopMenuItem) ! {
	t.mgr.set_menu(t.id, items)!
}

// set_visible shows or hides the tray icon from any thread.
pub fn (mut t Tray) set_visible(visible bool) ! {
	t.mgr.set_visible(t.id, visible)!
}

// remove destroys this tray icon.
pub fn (mut t Tray) remove() ! {
	t.mgr.remove(t.id)!
}

// snapshot returns the current immutable state of this tray icon.
pub fn (mut t Tray) snapshot() !TraySnapshot {
	return t.mgr.get(t.id)
}

// TrayManager owns one or more `Tray` icons, integrates with `hosts.WindowHost`
// (for `start_hidden` and restore-from-tray), supports worker-thread updates
// with an optional main-thread dispatcher, and fans out click/hover/menu events.
@[heap]
pub struct TrayManager {
mut:
	mu           sync.Mutex
	backend      TrayBackend = new_memory_backend(none)
	window_host  ?hosts.WindowHost
	trays        map[string]TraySnapshot
	listeners    []TrayEventCallback
	deferred     bool
	pending_work []fn ()
}

// new_manager creates a `TrayManager` using the default backend.
pub fn new_manager() &TrayManager {
	return &TrayManager{
		backend: new_memory_backend(none)
	}
}

// new_manager_with_backend creates a `TrayManager` bound to an explicit `TrayBackend`.
pub fn new_manager_with_backend(backend TrayBackend) &TrayManager {
	return &TrayManager{
		backend: backend
	}
}

// set_backend replaces the underlying `TrayBackend`.
pub fn (mut m TrayManager) set_backend(backend TrayBackend) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.backend = backend
}

// attach_window_host binds a `hosts.WindowHost` (such as `runtime.WebviewBackend`)
// so `start_hidden` can hide the initial window and tray events can restore it.
pub fn (mut m TrayManager) attach_window_host(host hosts.WindowHost) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.window_host = host
}

// set_deferred_main_thread_dispatch enables queueing backend mutations onto an
// explicit main-thread queue drained via `drain_main_thread_updates()`.
pub fn (mut m TrayManager) set_deferred_main_thread_dispatch(enabled bool) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.deferred = enabled
}

// drain_main_thread_updates executes all queued worker-thread backend updates
// on the calling (UI main) thread and returns the number of executed ops.
pub fn (mut m TrayManager) drain_main_thread_updates() int {
	m.mu.lock()
	work := m.pending_work.clone()
	m.pending_work.clear()
	m.mu.unlock()
	for task in work {
		task()
	}
	return work.len
}

// on_event registers a callback invoked for click, double-click, hover, and menu events.
pub fn (mut m TrayManager) on_event(cb TrayEventCallback) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.listeners << cb
}

// host_status queries whether the host OS session provides a working tray host.
pub fn (mut m TrayManager) host_status() TrayHostStatus {
	m.mu.lock()
	mut be := m.backend
	m.mu.unlock()
	return be.probe_host()
}

// create creates and registers a new tray icon (supporting multiple icons by `cfg.id`).
// When `cfg.start_hidden` is true and a `WindowHost` is attached, the primary window
// is hidden so the application can run tray-only until restored.
pub fn (mut m TrayManager) create(cfg TrayConfig) !Tray {
	cfg.validate()!
	status := m.host_status()
	if cfg.require_host && !status.available {
		return error('tray: ${status.reason}')
	}
	m.mu.lock()
	if cfg.id in m.trays {
		m.mu.unlock()
		return error('tray: tray id "${cfg.id}" already exists')
	}
	if m.trays.len >= max_tray_icons {
		m.mu.unlock()
		return error('tray: maximum tray icon limit (${max_tray_icons}) reached')
	}
	snap := TraySnapshot{
		id:                      cfg.id
		icon:                    cfg.icon
		title:                   cfg.title
		tooltip:                 cfg.tooltip
		menu:                    cfg.menu.clone()
		visible:                 cfg.visible
		show_menu_on_left_click: cfg.show_menu_on_left_click
		start_hidden:            cfg.start_hidden
	}
	m.trays[cfg.id] = snap
	deferred := m.deferred
	wh_opt := m.window_host
	if deferred {
		mut be := m.backend
		m.pending_work << fn [mut be, cfg] () {
			be.create_tray(cfg) or {}
		}
		m.mu.unlock()
	} else {
		mut be := m.backend
		m.mu.unlock()
		be.create_tray(cfg) or {
			m.mu.lock()
			m.trays.delete(cfg.id)
			m.mu.unlock()
			return err
		}
	}

	if cfg.start_hidden {
		if mut wh := wh_opt {
			wh.hide_window(0) or {}
		}
	}
	return Tray{
		id:  cfg.id
		mgr: m
	}
}

// set_icon updates the icon for tray `id` (safe to call from worker threads).
pub fn (mut m TrayManager) set_icon(id string, icon TrayIcon) ! {
	icon.validate()!
	m.mu.lock()
	cur := m.trays[id] or {
		m.mu.unlock()
		return error('tray: unknown tray id "${id}"')
	}
	m.trays[id] = TraySnapshot{
		...cur
		icon: icon
	}
	deferred := m.deferred
	mut be := m.backend
	if deferred {
		m.pending_work << fn [mut be, id, icon] () {
			be.set_icon(id, icon) or {}
		}
		m.mu.unlock()
		return
	}
	m.mu.unlock()
	be.set_icon(id, icon)!
}

// set_title updates the text label beside tray `id` (safe from worker threads).
pub fn (mut m TrayManager) set_title(id string, title string) ! {
	if title.contains('\x00') {
		return error('tray: title must not contain NUL bytes')
	}
	m.mu.lock()
	cur := m.trays[id] or {
		m.mu.unlock()
		return error('tray: unknown tray id "${id}"')
	}
	m.trays[id] = TraySnapshot{
		...cur
		title: title
	}
	deferred := m.deferred
	mut be := m.backend
	if deferred {
		m.pending_work << fn [mut be, id, title] () {
			be.set_title(id, title) or {}
		}
		m.mu.unlock()
		return
	}
	m.mu.unlock()
	be.set_title(id, title)!
}

// set_tooltip updates the hover tooltip for tray `id` (safe from worker threads).
pub fn (mut m TrayManager) set_tooltip(id string, tooltip string) ! {
	if tooltip.contains('\x00') {
		return error('tray: tooltip must not contain NUL bytes')
	}
	m.mu.lock()
	cur := m.trays[id] or {
		m.mu.unlock()
		return error('tray: unknown tray id "${id}"')
	}
	m.trays[id] = TraySnapshot{
		...cur
		tooltip: tooltip
	}
	deferred := m.deferred
	mut be := m.backend
	if deferred {
		m.pending_work << fn [mut be, id, tooltip] () {
			be.set_tooltip(id, tooltip) or {}
		}
		m.mu.unlock()
		return
	}
	m.mu.unlock()
	be.set_tooltip(id, tooltip)!
}

// set_menu replaces the custom menu for tray `id` (safe from worker threads).
pub fn (mut m TrayManager) set_menu(id string, items []hosts.DesktopMenuItem) ! {
	validate_tray_menu(items)!
	m.mu.lock()
	cur := m.trays[id] or {
		m.mu.unlock()
		return error('tray: unknown tray id "${id}"')
	}
	cloned := items.clone()
	m.trays[id] = TraySnapshot{
		...cur
		menu: cloned
	}
	deferred := m.deferred
	mut be := m.backend
	if deferred {
		m.pending_work << fn [mut be, id, cloned] () {
			be.set_menu(id, cloned) or {}
		}
		m.mu.unlock()
		return
	}
	m.mu.unlock()
	be.set_menu(id, cloned)!
}

// set_visible shows or hides tray `id` (safe from worker threads).
pub fn (mut m TrayManager) set_visible(id string, visible bool) ! {
	m.mu.lock()
	cur := m.trays[id] or {
		m.mu.unlock()
		return error('tray: unknown tray id "${id}"')
	}
	m.trays[id] = TraySnapshot{
		...cur
		visible: visible
	}
	deferred := m.deferred
	mut be := m.backend
	if deferred {
		m.pending_work << fn [mut be, id, visible] () {
			be.set_visible(id, visible) or {}
		}
		m.mu.unlock()
		return
	}
	m.mu.unlock()
	be.set_visible(id, visible)!
}

// remove destroys tray `id`.
pub fn (mut m TrayManager) remove(id string) ! {
	m.mu.lock()
	if id !in m.trays {
		m.mu.unlock()
		return error('tray: unknown tray id "${id}"')
	}
	m.trays.delete(id)
	deferred := m.deferred
	mut be := m.backend
	if deferred {
		m.pending_work << fn [mut be, id] () {
			be.destroy_tray(id) or {}
		}
		m.mu.unlock()
		return
	}
	m.mu.unlock()
	be.destroy_tray(id)!
}

// get returns the current immutable snapshot for tray `id`.
pub fn (mut m TrayManager) get(id string) !TraySnapshot {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.trays[id] or { return error('tray: unknown tray id "${id}"') }
}

// list_ids returns all active tray icon identifiers sorted lexicographically.
pub fn (mut m TrayManager) list_ids() []string {
	m.mu.lock()
	defer { m.mu.unlock() }
	mut ids := m.trays.keys()
	ids.sort()
	return ids
}

// dispatch_event delivers a native tray click, double-click, hover, or menu
// action event. For checkable menu items, it toggles the stored checked state
// before invoking registered listeners.
pub fn (mut m TrayManager) dispatch_event(ev TrayEvent) ! {
	m.mu.lock()
	mut snap := m.trays[ev.tray_id] or {
		m.mu.unlock()
		return error('tray: unknown tray id "${ev.tray_id}"')
	}
	mut effective := ev
	if ev.kind == .menu_action && ev.menu_item_id != '' {
		mut updated_menu, toggled, is_check := toggle_menu_item_checked(snap.menu, ev.menu_item_id)
		if is_check {
			snap = TraySnapshot{
				...snap
				menu: updated_menu
			}
			m.trays[ev.tray_id] = snap
			effective = TrayEvent{
				...ev
				checked: toggled
			}
		}
	}
	cbs := m.listeners.clone()
	m.mu.unlock()
	for cb in cbs {
		cb(effective)
	}
}

fn toggle_menu_item_checked(items []hosts.DesktopMenuItem, target_id string) ([]hosts.DesktopMenuItem, bool, bool) {
	mut out := []hosts.DesktopMenuItem{cap: items.len}
	mut toggled_val := false
	mut found_check := false
	for item in items {
		if item.id == target_id && item.is_check {
			next_checked := !item.checked
			toggled_val = next_checked
			found_check = true
			out << hosts.DesktopMenuItem{
				...item
				checked: next_checked
			}
		} else if item.children.len > 0 {
			sub, sub_toggled, sub_found := toggle_menu_item_checked(item.children, target_id)
			if sub_found {
				toggled_val = sub_toggled
				found_check = true
			}
			out << hosts.DesktopMenuItem{
				...item
				children: sub
			}
		} else {
			out << item
		}
	}
	return out, toggled_val, found_check
}
