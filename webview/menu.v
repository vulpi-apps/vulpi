// Shared native application and context menu model.
module webview

import sync
import x.json2

// AcceleratorMode controls whether a menu item's keyboard shortcut is actively
// captured by the OS menu bar, omitted, or shown as display-only hint text.
pub enum AcceleratorMode {
	// default binds the explicit `accelerator` or the OS default for predefined roles.
	default
	// none suppresses both explicit and OS default role accelerators.
	none
	// display_only shows the shortcut text in the menu item without binding an
	// active OS accelerator grab, allowing the webview/editor to handle keydown.
	display_only
}

// MenuItemKind identifies the native representation of a menu item.
pub enum MenuItemKind {
	action
	submenu
	separator
}

// MenuItemRole identifies standard OS predefined roles for menu items.
pub enum MenuItemRole {
	none
	separator
	about
	cut
	copy
	paste
	select_all
	hide
	hide_others
	show_all
	services
	quit
	minimize
	maximize
	undo
	redo
	window_menu
	help_menu
}

// AboutOptions configures the native About dialog/panel when `role == .about`.
pub struct AboutOptions {
pub:
	// app_name is the displayed application name.
	app_name string
	// version is the displayed application version string.
	version string
	// copyright is the displayed copyright notice.
	copyright string
	// website is an optional URL shown or linked inside the About panel.
	website string
	// icon_path is an optional local filesystem path to an application icon.
	icon_path string
	// website_label is an optional clickable link label for `website`.
	website_label string
	// icon_rgba is an optional raw RGBA8888 pixel buffer (`icon_width * icon_height * 4` bytes).
	icon_rgba []u8
	// icon_width is the pixel width of `icon_rgba`.
	icon_width int
	// icon_height is the pixel height of `icon_rgba`.
	icon_height int
	// icon_png is an optional PNG-encoded icon byte slice (`DESK-12`).
	icon_png []u8
}

// PopupMenuOptions configures optional coordinates for displaying a native
// context popup menu (`show_context_menu_at`).
@[params]
pub struct PopupMenuOptions {
pub:
	// x is the optional horizontal position in logical pixels relative to the view.
	x ?f64
	// y is the optional vertical position in logical pixels relative to the view.
	y ?f64
}

// MenuItem describes an action, submenu, separator, check item, or OS role.
pub struct MenuItem {
pub:
	// kind selects the native representation.
	kind MenuItemKind
	// id is the unique action identifier delivered to the page.
	id string
	// label is the literal visible UTF-8 text.
	label string
	// enabled controls whether the item can be selected.
	enabled bool = true
	// children contains the items in a submenu.
	children []MenuItem
	// accelerator is an optional keyboard shortcut (e.g. `CmdOrCtrl+S`).
	accelerator string
	// role selects an optional OS predefined role (`about`, `cut`, `quit`, etc.).
	role MenuItemRole = .none
	// checked sets the active state when `is_check` is true.
	checked bool
	// is_check renders the item as a checkable/toggle menu item.
	is_check bool
	// visible controls whether the item is shown (default true).
	visible bool = true
	// icon_path is an optional local icon path for the menu item.
	icon_path string
	// about_options supplies metadata when `role == .about`.
	about_options ?AboutOptions
	// emit_event_only emits `menu:action` instead of executing native WebKit
	// editing commands on predefined roles such as `undo`/`redo` (`DESK-12`).
	emit_event_only bool
	// accelerator_mode selects whether the accelerator is actively captured
	// (`.default`), omitted (`.none`), or shown as hint text without grabbing
	// keyboard input (`.display_only`).
	accelerator_mode AcceleratorMode = .default
}

// NormalizedAccelerator holds a validated, cross-platform keyboard accelerator.
pub struct NormalizedAccelerator {
pub:
	// ctrl is true when Control was explicitly specified.
	ctrl bool
	// alt is true when Alt/Option was specified.
	alt bool
	// shift is true when Shift was specified.
	shift bool
	// meta is true when Super/Cmd/Meta was explicitly specified.
	meta bool
	// cmd_or_ctrl is true when `CmdOrCtrl` / `CommandOrControl` was specified.
	cmd_or_ctrl bool
	// key is the normalized trailing key token (e.g. `S`, `F11`, `Comma`).
	key string
	// canonical is the normalized `+`-delimited accelerator string.
	canonical string
}

// MenuUpdateHost is an optional sub-interface implemented by webviews that
// support runtime menu item mutation (`set_accelerator`, `set_checked`, `set_enabled`).
pub interface MenuUpdateHost {
	// set_accelerator updates the keyboard shortcut of item `id`.
	set_accelerator(id string, accel string) !
	// set_checked updates the check state of item `id`.
	set_checked(id string, checked bool) !
	// set_enabled updates the enabled state of item `id`.
	set_enabled(id string, enabled bool) !
}

// MenuBatchUpdateHost is an optional sub-interface implemented by webviews that
// support atomically updating multiple menu item accelerators (`DESK-11`).
pub interface MenuBatchUpdateHost {
	// set_accelerators updates multiple menu item accelerators by ID in one call.
	set_accelerators(updates map[string]string) !
}

// PopupMenuPositionHost is an optional sub-interface implemented by webviews
// that support positioning a native context popup menu at explicit coordinates.
pub interface PopupMenuPositionHost {
	// show_context_menu_at displays a native context popup at optional `(x, y)` coordinates.
	show_context_menu_at(items []MenuItem, opts PopupMenuOptions) !
}

// MenuActionCallback receives native menu item activations directly in V
// host code without requiring a JS page round trip.
pub type MenuActionCallback = fn (id string)

@[heap]
struct MenuActionHub {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	callbacks []MenuActionCallback
}

const g_menu_action_hub = &MenuActionHub{
	mu: sync.new_mutex()
}

// on_menu_action registers a V-side callback invoked whenever a custom or
// `emit_event_only` native menu item is activated, even when the window is
// hidden or minimized and no page round trip is possible.
pub fn on_menu_action(cb MenuActionCallback) {
	if cb == unsafe { nil } {
		return
	}
	mut hub := g_menu_action_hub
	hub.mu.lock()
	defer { hub.mu.unlock() }
	hub.callbacks << cb
}

// clear_menu_action_callbacks removes all registered V-side menu action callbacks.
pub fn clear_menu_action_callbacks() {
	mut hub := g_menu_action_hub
	hub.mu.lock()
	defer { hub.mu.unlock() }
	hub.callbacks.clear()
}

fn dispatch_menu_action(id string) {
	if id == '' {
		return
	}
	mut hub := g_menu_action_hub
	hub.mu.lock()
	cbs := hub.callbacks.clone()
	hub.mu.unlock()
	for cb in cbs {
		if cb != unsafe { nil } {
			cb(id)
		}
	}
}

// parse_accelerator_mode parses a case-insensitive `AcceleratorMode` string.
pub fn parse_accelerator_mode(raw string) !AcceleratorMode {
	return match raw.trim_space().to_lower() {
		'', 'default' { AcceleratorMode.default }
		'none', 'off', 'disabled' { AcceleratorMode.none }
		'display_only', 'display-only', 'display' { AcceleratorMode.display_only }
		else {
			return InvalidConfigError{
				message: 'webview: unknown accelerator mode "${raw}"'
			}
		}
	}
}

// compute_about_icon_target_size computes the target dimensions for an About
// dialog icon, scaling down only when either dimension exceeds `max_dim`
// (default 128 px) while preserving aspect ratio.
pub fn compute_about_icon_target_size(width int, height int, max_dim int) (int, int) {
	if width <= 0 || height <= 0 {
		return 0, 0
	}
	limit := if max_dim > 0 { max_dim } else { 128 }
	if width <= limit && height <= limit {
		return width, height
	}
	if width >= height {
		mut nh := int(f64(height) * f64(limit) / f64(width) + 0.5)
		if nh < 1 {
			nh = 1
		}
		return limit, nh
	}
	mut nw := int(f64(width) * f64(limit) / f64(height) + 0.5)
	if nw < 1 {
		nw = 1
	}
	return nw, limit
}

// menu_action_event is the bridge event emitted for a native selection.
pub const menu_action_event = 'menu:action'

// menu_closed_event is the bridge event emitted when a native popup menu closes.
pub const menu_closed_event = 'menu:closed'

// show_context_menu_at displays a native context menu on `view` at optional
// `opts` coordinates, falling back to `view.show_context_menu(items)` when
// explicit positioning is unavailable.
pub fn show_context_menu_at(view WebView, items []MenuItem, opts PopupMenuOptions) ! {
	if view is PopupMenuPositionHost {
		view.show_context_menu_at(items, opts)!
		return
	}
	view.show_context_menu(items)!
}

// set_menu_accelerator updates the keyboard shortcut of menu item `id` on `view`.
pub fn set_menu_accelerator(view WebView, id string, accel string) ! {
	if view is MenuUpdateHost {
		view.set_accelerator(id, accel)!
		return
	}
	return unsupported_error('menu update')
}

// set_menu_accelerators atomically updates multiple menu item accelerators on `view` (`DESK-11`).
pub fn set_menu_accelerators(view WebView, updates map[string]string) ! {
	if view is MenuBatchUpdateHost {
		view.set_accelerators(updates)!
		return
	}
	if view is MenuUpdateHost {
		for id, accel in updates {
			view.set_accelerator(id, accel)!
		}
		return
	}
	return unsupported_error('menu batch update')
}

// set_menu_checked updates the checked state of menu item `id` on `view`.
pub fn set_menu_checked(view WebView, id string, checked bool) ! {
	if view is MenuUpdateHost {
		view.set_checked(id, checked)!
		return
	}
	return unsupported_error('menu update')
}

// set_menu_enabled updates the enabled state of menu item `id` on `view`.
pub fn set_menu_enabled(view WebView, id string, enabled bool) ! {
	if view is MenuUpdateHost {
		view.set_enabled(id, enabled)!
		return
	}
	return unsupported_error('menu update')
}

// parse_accelerator validates and normalizes a shortcut string such as
// `'CmdOrCtrl+Shift+S'` or `'Alt+F4'`.
pub fn parse_accelerator(raw string) !NormalizedAccelerator {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return NormalizedAccelerator{}
	}
	if trimmed.contains('\x00') || trimmed.len > 128 {
		return InvalidConfigError{
			message: 'webview: invalid menu accelerator'
		}
	}
	mut parts := []string{}
	if trimmed == '+' {
		parts = ['+']
	} else if trimmed.ends_with('++') {
		head := trimmed[..trimmed.len - 2]
		if head == '' || head.ends_with('+') {
			return InvalidConfigError{
				message: 'webview: empty segment in accelerator "${raw}"'
			}
		}
		parts = head.split('+')
		parts << '+'
	} else {
		parts = trimmed.split('+')
	}
	mut ctrl := false
	mut alt := false
	mut shift := false
	mut meta := false
	mut cmd_or_ctrl := false
	mut key := ''
	for i, part in parts {
		tok := part.trim_space()
		if tok == '' {
			return InvalidConfigError{
				message: 'webview: empty segment in accelerator "${raw}"'
			}
		}
		is_last := i == parts.len - 1
		if !is_last {
			match tok.to_lower() {
				'cmdorctrl', 'commandorcontrol' {
					cmd_or_ctrl = true
				}
				'ctrl', 'control' {
					ctrl = true
				}
				'alt', 'option' {
					alt = true
				}
				'shift' {
					shift = true
				}
				'cmd', 'command', 'super', 'meta', 'win' {
					meta = true
				}
				else {
					return InvalidConfigError{
						message: 'webview: unknown modifier "${tok}" in accelerator "${raw}"'
					}
				}
			}
		} else {
			key = normalize_accel_key(tok)!
		}
	}
	if key == '' {
		return InvalidConfigError{
			message: 'webview: accelerator "${raw}" is missing a key'
		}
	}
	mut canon := []string{}
	if cmd_or_ctrl {
		canon << 'CmdOrCtrl'
	}
	if ctrl {
		canon << 'Ctrl'
	}
	if alt {
		canon << 'Alt'
	}
	if shift {
		canon << 'Shift'
	}
	if meta {
		canon << 'Meta'
	}
	canon << key
	return NormalizedAccelerator{
		ctrl:        ctrl
		alt:         alt
		shift:       shift
		meta:        meta
		cmd_or_ctrl: cmd_or_ctrl
		key:         key
		canonical:   canon.join('+')
	}
}

fn normalize_accel_key(tok string) !string {
	if tok.len == 1 {
		ch := tok[0]
		if ch >= `a` && ch <= `z` {
			return tok.to_upper()
		}
		if (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`) {
			return tok
		}
		if ch in [u8(`,`), `.`, `/`, `-`, `=`, `[`, `]`, `;`, `'`, `\\`, 96] {
			return tok
		}
		if ch == `+` {
			return 'Plus'
		}
		return InvalidConfigError{
			message: 'webview: unsupported accelerator key "${tok}"'
		}
	}
	low := tok.to_lower()
	if low.starts_with('f') && low.len >= 2 && low.len <= 3 {
		num := low[1..].int()
		if num >= 1 && num <= 24 {
			return 'F${num}'
		}
	}
	return match low {
		'space' { 'Space' }
		'enter', 'return' { 'Return' }
		'tab' { 'Tab' }
		'esc', 'escape' { 'Escape' }
		'backspace' { 'Backspace' }
		'del', 'delete' { 'Delete' }
		'ins', 'insert' { 'Insert' }
		'print', 'printscreen', 'prtsc' { 'PrintScreen' }
		'up', 'arrowup' { 'Up' }
		'down', 'arrowdown' { 'Down' }
		'left', 'arrowleft' { 'Left' }
		'right', 'arrowright' { 'Right' }
		'home' { 'Home' }
		'end' { 'End' }
		'pageup' { 'PageUp' }
		'pagedown' { 'PageDown' }
		'plus' { 'Plus' }
		'comma' { ',' }
		'period' { '.' }
		'slash' { '/' }
		'minus' { '-' }
		'equal', 'equals' { '=' }
		'bracketleft', 'leftbracket' { '[' }
		'bracketright', 'rightbracket' { ']' }
		'semicolon' { ';' }
		'apostrophe', 'quote', 'singlequote' { "'" }
		'backslash' { '\\' }
		'grave', 'backquote', 'backtick' { '`' }
		else {
			return InvalidConfigError{
				message: 'webview: unsupported accelerator key "${tok}"'
			}
		}
	}
}

// accel_gdk_keysym_name returns the canonical GDK keysym name for a normalized
// accelerator `key` token (for example `'['` -> `'bracketleft'`).
pub fn accel_gdk_keysym_name(key string) string {
	return match key {
		'Space' { 'space' }
		'Backspace' { 'BackSpace' }
		'PageUp' { 'Page_Up' }
		'PageDown' { 'Page_Down' }
		'PrintScreen' { 'Print' }
		'Plus' { 'plus' }
		',' { 'comma' }
		'.' { 'period' }
		'/' { 'slash' }
		'-' { 'minus' }
		'=' { 'equal' }
		'[' { 'bracketleft' }
		']' { 'bracketright' }
		';' { 'semicolon' }
		"'" { 'apostrophe' }
		'\\' { 'backslash' }
		'`' { 'grave' }
		else {
			if key.len == 1 && key[0] >= `A` && key[0] <= `Z` {
				key.to_lower()
			} else {
				key
			}
		}
	}
}

// parse_menu_item_role parses a case-insensitive `MenuItemRole` string name.
pub fn parse_menu_item_role(raw string) !MenuItemRole {
	return match raw.trim_space().to_lower() {
		'', 'none' { MenuItemRole.none }
		'separator' { MenuItemRole.separator }
		'about' { MenuItemRole.about }
		'cut' { MenuItemRole.cut }
		'copy' { MenuItemRole.copy }
		'paste' { MenuItemRole.paste }
		'select_all', 'selectall' { MenuItemRole.select_all }
		'hide' { MenuItemRole.hide }
		'hide_others', 'hideothers' { MenuItemRole.hide_others }
		'show_all', 'showall' { MenuItemRole.show_all }
		'services' { MenuItemRole.services }
		'quit' { MenuItemRole.quit }
		'minimize' { MenuItemRole.minimize }
		'maximize', 'zoom' { MenuItemRole.maximize }
		'undo' { MenuItemRole.undo }
		'redo' { MenuItemRole.redo }
		'window_menu', 'windows_menu', 'window' { MenuItemRole.window_menu }
		'help_menu', 'help' { MenuItemRole.help_menu }
		else {
			return InvalidConfigError{
				message: 'webview: unknown menu item role "${raw}"'
			}
		}
	}
}

// default_role_label returns the canonical English display label for a `MenuItemRole`.
pub fn default_role_label(role MenuItemRole) string {
	return match role {
		.none { '' }
		.separator { '' }
		.about { 'About' }
		.cut { 'Cut' }
		.copy { 'Copy' }
		.paste { 'Paste' }
		.select_all { 'Select All' }
		.hide { 'Hide' }
		.hide_others { 'Hide Others' }
		.show_all { 'Show All' }
		.services { 'Services' }
		.quit { 'Quit' }
		.minimize { 'Minimize' }
		.maximize { 'Maximize' }
		.undo { 'Undo' }
		.redo { 'Redo' }
		.window_menu { 'Window' }
		.help_menu { 'Help' }
	}
}

// default_role_id returns a canonical lowercase ID for predefined roles when
// `emit_event_only` is enabled without an explicit `id` (`DESK-12`).
pub fn default_role_id(role MenuItemRole) string {
	return match role {
		.none { '' }
		.separator { '' }
		.about { 'about' }
		.cut { 'cut' }
		.copy { 'copy' }
		.paste { 'paste' }
		.select_all { 'select_all' }
		.hide { 'hide' }
		.hide_others { 'hide_others' }
		.show_all { 'show_all' }
		.services { 'services' }
		.quit { 'quit' }
		.minimize { 'minimize' }
		.maximize { 'maximize' }
		.undo { 'undo' }
		.redo { 'redo' }
		.window_menu { 'window_menu' }
		.help_menu { 'help_menu' }
	}
}

// default_linux_role_accelerator returns the default Linux/GTK accelerator
// for predefined editing/app menu roles when no explicit accelerator is set (`DESK-12`).
pub fn default_linux_role_accelerator(role MenuItemRole) string {
	return match role {
		.cut { 'Ctrl+X' }
		.copy { 'Ctrl+C' }
		.paste { 'Ctrl+V' }
		.select_all { 'Ctrl+A' }
		.quit { 'Ctrl+Q' }
		.undo { 'Ctrl+Z' }
		.redo { 'Ctrl+Shift+Z' }
		else { '' }
	}
}

@[heap]
struct AboutIconCache {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	icon_png  []u8
	icon_path string
}

const g_about_icon_cache = &AboutIconCache{
	mu: sync.new_mutex()
}

fn is_valid_png_bytes(data []u8) bool {
	return data.len >= 8 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E
		&& data[3] == 0x47 && data[4] == 0x0D && data[5] == 0x0A && data[6] == 0x1A
		&& data[7] == 0x0A
}

// set_about_icon_cache stores a backend-cached About icon (`png_bytes` and/or
// `icon_path`) so callers do not need to resend large icon payloads on every
// `set_menu` call (`DESK-12`).
pub fn set_about_icon_cache(png_bytes []u8, icon_path string) ! {
	if png_bytes.len > 16 * 1024 * 1024 {
		return InvalidConfigError{
			message: 'webview: about icon PNG exceeds 16 MiB limit'
		}
	}
	if png_bytes.len > 0 && !is_valid_png_bytes(png_bytes) {
		return InvalidConfigError{
			message: 'webview: invalid about icon PNG signature'
		}
	}
	check_menu_text(icon_path, 'about_icon_cache.icon_path')!
	mut cache := g_about_icon_cache
	cache.mu.lock()
	defer { cache.mu.unlock() }
	cache.icon_png = png_bytes.clone()
	cache.icon_path = icon_path
}

// clear_about_icon_cache removes any cached About icon.
pub fn clear_about_icon_cache() {
	mut cache := g_about_icon_cache
	cache.mu.lock()
	defer { cache.mu.unlock() }
	cache.icon_png = []u8{}
	cache.icon_path = ''
}

fn cached_about_icon() ([]u8, string) {
	mut cache := g_about_icon_cache
	cache.mu.lock()
	defer { cache.mu.unlock() }
	return cache.icon_png.clone(), cache.icon_path
}

enum MenuMutationKind {
	set_accelerator
	set_checked
	set_enabled
}

@[heap]
struct MenuTreeRegistry {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	trees map[u64][]MenuItem
}

const g_menu_trees = &MenuTreeRegistry{
	mu: sync.new_mutex()
}

fn store_menu_tree(key u64, items []MenuItem) {
	if key == 0 {
		return
	}
	mut reg := g_menu_trees
	reg.mu.lock()
	defer { reg.mu.unlock() }
	if items.len == 0 {
		reg.trees.delete(key)
	} else {
		reg.trees[key] = items.clone()
	}
}

fn mutate_stored_menu_tree(key u64, id string, op MenuMutationKind, str_val string, bool_val bool) ![]MenuItem {
	if id.trim_space() == '' {
		return InvalidConfigError{
			message: 'webview: menu item id must not be empty'
		}
	}
	mut reg := g_menu_trees
	reg.mu.lock()
	current := reg.trees[key] or {
		reg.mu.unlock()
		return BackendError{
			message: 'webview: no application menu is currently installed'
		}
	}
	reg.mu.unlock()
	updated, found := update_menu_item_in_tree(current, id, op, str_val, bool_val)
	if !found {
		return InvalidConfigError{
			message: 'webview: unknown menu item id "${id}"'
		}
	}
	return updated
}

// mutate_stored_menu_accelerators validates and applies a batch of `(id -> accel)`
// updates to the stored menu tree for `key`, returning normalized `(id -> canonical)`
// pairs alongside the updated tree (`DESK-11`).
fn mutate_stored_menu_accelerators(key u64, updates map[string]string) !([]MenuItem, map[string]string) {
	mut normalized := map[string]string{}
	for id, accel in updates {
		if id.trim_space() == '' {
			return InvalidConfigError{
				message: 'webview: menu item id must not be empty'
			}
		}
		if accel.trim_space() == '' {
			normalized[id] = ''
		} else {
			normalized[id] = parse_accelerator(accel)!.canonical
		}
	}
	mut reg := g_menu_trees
	reg.mu.lock()
	current := reg.trees[key] or {
		reg.mu.unlock()
		return BackendError{
			message: 'webview: no application menu is currently installed'
		}
	}
	reg.mu.unlock()
	mut seen := map[string]bool{}
	updated := update_menu_accelerators_in_tree(current, normalized, mut seen)
	for id, _ in normalized {
		if !seen[id] {
			return InvalidConfigError{
				message: 'webview: unknown menu item id "${id}"'
			}
		}
	}
	return updated, normalized
}

fn update_menu_accelerators_in_tree(items []MenuItem, updates map[string]string, mut seen map[string]bool) []MenuItem {
	mut out := []MenuItem{cap: items.len}
	for item in items {
		mut next_children := item.children.clone()
		if item.children.len > 0 {
			next_children = update_menu_accelerators_in_tree(item.children, updates, mut
				seen)
		}
		mut next_accel := item.accelerator
		if item.id != '' && item.id in updates {
			seen[item.id] = true
			next_accel = updates[item.id]
		}
		out << MenuItem{
			kind:             item.kind
			id:               item.id
			label:            item.label
			enabled:          item.enabled
			children:         next_children
			accelerator:      next_accel
			role:             item.role
			checked:          item.checked
			is_check:         item.is_check
			visible:          item.visible
			icon_path:        item.icon_path
			about_options:    item.about_options
			emit_event_only:  item.emit_event_only
			accelerator_mode: item.accelerator_mode
		}
	}
	return out
}

// update_menu_item_in_tree returns a copy of `items` with the matching item `id`
// updated according to `op`.
fn update_menu_item_in_tree(items []MenuItem, id string, op MenuMutationKind, str_val string, bool_val bool) ([]MenuItem, bool) {
	mut out := []MenuItem{cap: items.len}
	mut found := false
	for item in items {
		mut next_children := item.children.clone()
		if item.children.len > 0 {
			updated_children, child_found := update_menu_item_in_tree(item.children, id,
				op, str_val, bool_val)
			next_children = updated_children.clone()
			if child_found {
				found = true
			}
		}
		if item.id == id {
			found = true
			out << MenuItem{
				kind:             item.kind
				id:               item.id
				label:            item.label
				enabled:          if op == .set_enabled { bool_val } else { item.enabled }
				children:         next_children
				accelerator:      if op == .set_accelerator { str_val } else { item.accelerator }
				role:             item.role
				checked:          if op == .set_checked { bool_val } else { item.checked }
				is_check:         if op == .set_checked { true } else { item.is_check }
				visible:          item.visible
				icon_path:        item.icon_path
				about_options:    item.about_options
				emit_event_only:  item.emit_event_only
				accelerator_mode: item.accelerator_mode
			}
		} else {
			out << MenuItem{
				kind:             item.kind
				id:               item.id
				label:            item.label
				enabled:          item.enabled
				children:         next_children
				accelerator:      item.accelerator
				role:             item.role
				checked:          item.checked
				is_check:         item.is_check
				visible:          item.visible
				icon_path:        item.icon_path
				about_options:    item.about_options
				emit_event_only:  item.emit_event_only
				accelerator_mode: item.accelerator_mode
			}
		}
	}
	return out, found
}

// menu_action_script encodes the id as data, not executable input.
fn menu_action_script(id string) string {
	return 'window.__vulpi__ && window.__vulpi__.emit(${json2.encode(menu_action_event)}, ${json2.encode(id)});'
}

// menu_closed_script returns the JS snippet that notifies listeners that a popup closed.
pub fn menu_closed_script() string {
	return 'window.__vulpi__ && window.__vulpi__.emit(${json2.encode(menu_closed_event)}, "");'
}

// PreparedMenu retains generated strings alongside the flattened
// `C.VulpiMenuEntry` array so V's GC cannot reclaim string pointers before
// the synchronous native C call copies them.
struct PreparedMenu {
	entries   []C.VulpiMenuEntry
	scripts   []string
	strings   []string
	rgba_bufs [][]u8
	png_bufs  [][]u8
}

// prepare_menu_owned validates and flattens `items` while retaining backing
// `scripts` and string buffers for the caller's FFI call lifetime.
fn prepare_menu_owned(items []MenuItem, application bool) !PreparedMenu {
	if !application && items.len == 0 {
		return InvalidConfigError{
			message: 'webview: context menu must not be empty'
		}
	}
	mut entries := []C.VulpiMenuEntry{}
	mut scripts := []string{}
	mut strings := []string{}
	mut rgba_bufs := [][]u8{}
	mut png_bufs := [][]u8{}
	mut ids := map[string]bool{}
	flatten_menu(items, -1, 0, application, mut entries, mut scripts, mut strings, mut rgba_bufs, mut
		png_bufs, mut ids)!
	return PreparedMenu{
		entries:   entries
		scripts:   scripts
		strings:   strings
		rgba_bufs: rgba_bufs
		png_bufs:  png_bufs
	}
}

fn check_menu_text(val string, field string) ! {
	if val.contains('\x00') || val.len > 1024 {
		return InvalidConfigError{
			message: 'webview: invalid menu ${field}'
		}
	}
}

fn flatten_menu(items []MenuItem, parent int, depth int, application bool, mut entries []C.VulpiMenuEntry, mut scripts []string, mut strings []string, mut rgba_bufs [][]u8, mut png_bufs [][]u8, mut ids map[string]bool) ! {
	if depth >= 16 {
		return InvalidConfigError{
			message: 'webview: menu nesting exceeds 16 levels'
		}
	}
	for item in items {
		if entries.len >= 4096 {
			return InvalidConfigError{
				message: 'webview: menu exceeds 4096 entries'
			}
		}
		is_sep := item.kind == .separator || item.role == .separator
		if application && parent == -1 && item.kind != .submenu {
			return InvalidConfigError{
				message: 'webview: application menu roots must be submenus'
			}
		}
		check_menu_text(item.label, 'label')!
		check_menu_text(item.id, 'id')!
		check_menu_text(item.icon_path, 'icon_path')!
		mut about_app := ''
		mut about_ver := ''
		mut about_copy := ''
		mut about_web := ''
		mut about_icon := ''
		mut about_web_label := ''
		mut about_rgba := []u8{}
		mut about_rgba_w := 0
		mut about_rgba_h := 0
		mut about_png := []u8{}
		if ab := item.about_options {
			check_menu_text(ab.app_name, 'about_options.app_name')!
			check_menu_text(ab.version, 'about_options.version')!
			check_menu_text(ab.copyright, 'about_options.copyright')!
			check_menu_text(ab.website, 'about_options.website')!
			check_menu_text(ab.icon_path, 'about_options.icon_path')!
			check_menu_text(ab.website_label, 'about_options.website_label')!
			if ab.icon_rgba.len > 0 {
				if ab.icon_width <= 0 || ab.icon_height <= 0 || ab.icon_width > 4096
					|| ab.icon_height > 4096
					|| i64(ab.icon_width) * i64(ab.icon_height) * 4 != i64(ab.icon_rgba.len) {
					return InvalidConfigError{
						message: 'webview: invalid about_options icon_rgba dimensions'
					}
				}
				about_rgba = ab.icon_rgba.clone()
				about_rgba_w = ab.icon_width
				about_rgba_h = ab.icon_height
			} else if ab.icon_width < 0 || ab.icon_height < 0 {
				return InvalidConfigError{
					message: 'webview: invalid about_options icon dimensions'
				}
			}
			if ab.icon_png.len > 0 {
				if ab.icon_png.len > 16 * 1024 * 1024 || !is_valid_png_bytes(ab.icon_png) {
					return InvalidConfigError{
						message: 'webview: invalid about_options icon_png'
					}
				}
				about_png = ab.icon_png.clone()
			}
			about_app = ab.app_name
			about_ver = ab.version
			about_copy = ab.copyright
			about_web = ab.website
			about_icon = ab.icon_path
			about_web_label = ab.website_label
			if about_png.len == 0 && about_icon == '' && about_rgba.len == 0 {
				cached_png, cached_path := cached_about_icon()
				if cached_png.len > 0 {
					about_png = cached_png.clone()
				} else if cached_path != '' {
					about_icon = cached_path
				}
			}
		}
		mut accel := ''
		if item.accelerator_mode != .none && item.accelerator.trim_space() != '' {
			parsed := parse_accelerator(item.accelerator)!
			accel = parsed.canonical
		}
		mut eff_kind := item.kind
		mut eff_label := item.label
		mut eff_id := item.id
		mut script := ''
		if is_sep {
			if item.id != '' || item.label != '' || item.children.len != 0 {
				return InvalidConfigError{
					message: 'webview: separator cannot have an id, label or children'
				}
			}
			eff_kind = .separator
		} else if eff_kind == .submenu {
			if eff_label.trim_space() == ''
				&& item.role in [.services, .window_menu, .help_menu] {
				eff_label = default_role_label(item.role)
			}
			if eff_label.trim_space() == ''
				|| (item.children.len == 0 && item.role !in [.services, .window_menu, .help_menu]) {
				return InvalidConfigError{
					message: 'webview: submenu needs a label and children (unless role is services, window_menu, or help_menu)'
				}
			}
			if eff_id != '' {
				if eff_id.trim_space() == '' {
					return InvalidConfigError{
						message: 'webview: menu id must not be whitespace-only'
					}
				}
				if eff_id in ids {
					return InvalidConfigError{
						message: 'webview: duplicate menu id "${eff_id}"'
					}
				}
				ids[eff_id] = true
			}
		} else {
			if item.children.len != 0 {
				return InvalidConfigError{
					message: 'webview: action cannot have children'
				}
			}
			if item.role != .none {
				if eff_label.trim_space() == '' {
					eff_label = default_role_label(item.role)
				}
				if item.emit_event_only && eff_id.trim_space() == '' {
					eff_id = default_role_id(item.role)
				}
				if eff_id != '' {
					if eff_id in ids {
						return InvalidConfigError{
							message: 'webview: duplicate menu id "${eff_id}"'
						}
					}
					ids[eff_id] = true
				}
				if item.emit_event_only && eff_id != '' {
					script = menu_action_script(eff_id)
				}
			} else {
				if eff_id.trim_space() == '' || eff_label.trim_space() == '' || eff_id in ids {
					return InvalidConfigError{
						message: 'webview: action needs a unique id, a label and no children'
					}
				}
				ids[eff_id] = true
				script = menu_action_script(eff_id)
			}
		}
		index := entries.len
		scripts << script
		strings << eff_label
		strings << eff_id
		strings << accel
		strings << item.icon_path
		strings << about_app
		strings << about_ver
		strings << about_copy
		strings << about_web
		strings << about_icon
		strings << about_web_label
		mut rgba_ptr := unsafe { &u8(nil) }
		if about_rgba.len > 0 {
			rgba_bufs << about_rgba
			rgba_ptr = unsafe { &u8(rgba_bufs[rgba_bufs.len - 1].data) }
		}
		mut png_ptr := unsafe { &u8(nil) }
		if about_png.len > 0 {
			png_bufs << about_png
			png_ptr = unsafe { &u8(png_bufs[png_bufs.len - 1].data) }
		}
		entries << C.VulpiMenuEntry{
			parent:              i32(parent)
			kind:                i32(eff_kind)
			enabled:             if item.enabled { i32(1) } else { i32(0) }
			label:               eff_label.str
			script:              script.str
			id:                  eff_id.str
			accelerator:         accel.str
			role:                i32(item.role)
			checked:             if item.checked { i32(1) } else { i32(0) }
			is_check:            if item.is_check || item.checked { i32(1) } else { i32(0) }
			visible:             if item.visible { i32(1) } else { i32(0) }
			icon_path:           item.icon_path.str
			about_app_name:      about_app.str
			about_version:       about_ver.str
			about_copyright:     about_copy.str
			about_website:       about_web.str
			about_icon_path:     about_icon.str
			about_website_label: about_web_label.str
			about_icon_rgba:     rgba_ptr
			about_icon_width:    i32(about_rgba_w)
			about_icon_height:   i32(about_rgba_h)
			about_icon_png:      png_ptr
			about_icon_png_len:  i32(about_png.len)
			emit_event_only:     if item.emit_event_only { i32(1) } else { i32(0) }
			accelerator_mode:    i32(item.accelerator_mode)
		}
		if eff_kind == .submenu {
			flatten_menu(item.children, index, depth + 1, application, mut entries, mut
				scripts, mut strings, mut rgba_bufs, mut png_bufs, mut ids)!
		}
	}
}
