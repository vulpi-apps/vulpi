// Host contracts shared by the runtime and optional IPC adapters.
// Keep this module independent of plugin implementations and native GUI headers.
module hosts

import vulpi.capabilities
import vulpi.ipc

// WindowSizePayload is the JSON-serializable dimensions payload (`inner_size` / `outer_size`).
pub struct WindowSizePayload {
pub:
	// width is the width in physical pixels.
	width int
	// height is the height in pixels.
	height int
	// frame_known indicates whether outer window frame extents are known (`DESK-10`).
	frame_known bool = true
}

// WindowPositionPayload is the JSON-serializable coordinate payload (`outer_position`).
pub struct WindowPositionPayload {
pub:
	// x is the horizontal position in physical pixels.
	x int
	// y is the vertical position in physical pixels.
	y int
}

// MonitorWorkArea describes a monitor's usable desktop work area in physical
// pixels, excluding OS taskbars, docks, or panels.
pub struct MonitorWorkArea {
pub:
	// x is the horizontal work area origin in physical pixels.
	x int
	// y is the vertical work area origin in physical pixels.
	y int
	// width is the usable work area width in physical pixels.
	width int
	// height is the usable work area height in physical pixels.
	height int
}

// WindowMonitorPayload is the JSON-serializable monitor metadata payload.
pub struct WindowMonitorPayload {
pub:
	// name is the monitor display or connector name.
	name string
	// x is the horizontal monitor origin in pixels.
	x int
	// y is the vertical monitor origin in pixels.
	y int
	// width is the monitor width in pixels.
	width int
	// height is the monitor height in pixels.
	height int
	// scale_factor is the monitor DPI scale factor.
	scale_factor f64 = 1.0
	// is_primary reports whether this monitor is the primary display.
	is_primary bool
	// work_area is the usable monitor work area in physical pixels.
	work_area MonitorWorkArea
}

// WindowHost is implemented by runtime hosts (such as `runtime.WebviewBackend`)
// to serve `window.*` IPC commands without cyclic imports into `vulpi.webview`.
pub interface WindowHost {
mut:
	// set_window_title sets the native window title.
	set_window_title(window_id int, title string) !
	// show_window displays the window.
	show_window(window_id int) !
	// hide_window hides the window.
	hide_window(window_id int) !
	// focus_window focuses and raises the window.
	focus_window(window_id int) !
	// is_window_focused reports whether the window holds focus.
	is_window_focused(window_id int) !bool
	// set_window_size resizes the window.
	set_window_size(window_id int, width int, height int, logical bool) !
	// set_window_position moves the window.
	set_window_position(window_id int, x int, y int, logical bool) !
	// maximize_window maximizes the window.
	maximize_window(window_id int) !
	// unmaximize_window restores a maximized window.
	unmaximize_window(window_id int) !
	// minimize_window minimizes the window.
	minimize_window(window_id int) !
	// is_window_maximized reports whether the window is maximized.
	is_window_maximized(window_id int) !bool
	// is_window_minimized reports whether the window is minimized.
	is_window_minimized(window_id int) !bool
	// is_window_fullscreen reports whether the window is fullscreen.
	is_window_fullscreen(window_id int) !bool
	// set_window_fullscreen toggles fullscreen mode.
	set_window_fullscreen(window_id int, enabled bool) !
	// window_inner_size returns the viewport dimensions in physical pixels.
	window_inner_size(window_id int) !WindowSizePayload
	// window_outer_size returns the outer window dimensions in physical pixels.
	window_outer_size(window_id int) !WindowSizePayload
	// window_outer_position returns the outer window position in physical pixels.
	window_outer_position(window_id int) !WindowPositionPayload
	// window_scale_factor returns the window DPI scale factor.
	window_scale_factor(window_id int) !f64
	// available_monitors returns all connected monitors.
	available_monitors(window_id int) ![]WindowMonitorPayload
	// primary_monitor returns the primary display monitor.
	primary_monitor(window_id int) !WindowMonitorPayload
	// open_devtools opens the developer tools inspector.
	open_devtools(window_id int) !
	// gdk_backend reports `'x11'`, `'wayland'`, `'macos'`, or `'windows'`.
	gdk_backend(window_id int) string
	// close_window closes and destroys the target window.
	close_window(window_id int) !
}

// WindowVisibilityHost is an optional sub-interface implemented by runtime hosts
// that support querying whether a window is currently visible (`window.is_visible`).
pub interface WindowVisibilityHost {
mut:
	// is_window_visible reports whether the target window is currently visible.
	is_window_visible(window_id int) !bool
}

// WindowVisibilityHostBinder is implemented by adapter sets that accept a
// `WindowVisibilityHost`.
pub interface WindowVisibilityHostBinder {
	// set_window_visibility_host attaches a runtime `WindowVisibilityHost`.
	set_window_visibility_host(host WindowVisibilityHost)
}

// WindowUnminimizeHost is an optional sub-interface implemented by runtime hosts
// that support restoring a minimized window (`window.unminimize`, `DESK-6`).
pub interface WindowUnminimizeHost {
mut:
	// unminimize_window restores a minimized window.
	unminimize_window(window_id int) !
}

// WindowMinSizeHost is an optional sub-interface implemented by runtime hosts
// that expose the configured minimum window dimensions (`window.min_size`, `DESK-10`).
pub interface WindowMinSizeHost {
mut:
	// window_min_size returns the minimum allowed window dimensions in physical pixels.
	window_min_size(window_id int) !WindowSizePayload
}

// WindowOuterSizeStatusHost is an optional sub-interface implemented by runtime hosts
// that report `frame_known` alongside `window.outer_size` (`DESK-10`).
pub interface WindowOuterSizeStatusHost {
mut:
	// window_outer_size_with_status returns outer window dimensions with `frame_known`.
	window_outer_size_with_status(window_id int) !WindowSizePayload
}

// WindowCreateInput holds normalized options for `window.create` requests from a page.
pub struct WindowCreateInput {
pub:
	// label is the unique window identifier.
	label string
	// title is the window title.
	title string
	// url is the initial URL or route to load in the new window.
	url string
	// width is the initial logical width (0 = runtime default).
	width int
	// height is the initial logical height (0 = runtime default).
	height int
	// x is the optional initial horizontal position.
	x int
	// y is the optional initial vertical position.
	y int
	// has_position reports whether `x` and `y` were explicitly supplied.
	has_position bool
	// center centers the new window on its monitor when true.
	center bool
	// min_width sets minimum width in logical pixels (0 = unset).
	min_width int
	// min_height sets minimum height in logical pixels (0 = unset).
	min_height int
	// max_width sets maximum width in logical pixels (0 = unset).
	max_width int
	// max_height sets maximum height in logical pixels (0 = unset).
	max_height int
	// resizable controls user resizability (default true).
	resizable bool = true
	// has_resizable reports whether `resizable` was explicitly supplied.
	has_resizable bool
	// visible controls initial visibility (default true).
	visible bool = true
	// has_visible reports whether `visible` was explicitly supplied.
	has_visible bool
	// decorations controls native OS titlebar and borders (default true).
	decorations bool = true
	// has_decorations reports whether `decorations` was explicitly supplied.
	has_decorations bool
	// frameless requests an undecorated window when true.
	frameless bool
	// transparent requests a transparent window surface when true.
	transparent bool
	// always_on_top pins the window above standard windows when true.
	always_on_top bool
	// always_on_bottom pins the window below standard windows when true.
	always_on_bottom bool
	// maximized starts the window maximized when true.
	maximized bool
	// fullscreen starts the window fullscreen when true.
	fullscreen bool
	// focused controls whether the window takes focus when shown (default true).
	focused bool = true
	// has_focused reports whether `focused` was explicitly supplied.
	has_focused bool
	// closable controls whether OS close chrome is enabled (default true).
	closable bool = true
	// has_closable reports whether `closable` was explicitly supplied.
	has_closable bool
	// minimizable controls whether OS minimize chrome is enabled (default true).
	minimizable bool = true
	// has_minimizable reports whether `minimizable` was explicitly supplied.
	has_minimizable bool
	// maximizable controls whether OS maximize chrome is enabled (default true).
	maximizable bool = true
	// has_maximizable reports whether `maximizable` was explicitly supplied.
	has_maximizable bool
	// custom_titlebar requests full-size client titlebar presentation.
	custom_titlebar bool
	// parent optionally names a parent window label.
	parent string
	// parent_id optionally names a parent window numeric id.
	parent_id int
}

// WindowSummaryPayload is the JSON-serializable window descriptor returned by
// `window.create`, `window.list`, and `window.get_by_label`.
pub struct WindowSummaryPayload {
pub:
	// window_id is the numeric backend window id.
	window_id int
	// label is the unique window label.
	label string
	// title is the current window title.
	title string
	// url is the window's configured initial URL/route.
	url string
	// visible reports whether the window is currently visible.
	visible bool
	// parent_id is the parent window id, or 0 for top-level windows.
	parent_id int
	// parent_label is the parent window label, or empty for top-level windows.
	parent_label string
}

// WindowIconInput carries a window icon file path or raw RGBA8888 pixel buffer.
pub struct WindowIconInput {
pub:
	// path is an optional local filesystem path to an image/icon file.
	path string
	// rgba is an optional raw RGBA8888 pixel buffer (`width * height * 4` bytes).
	rgba []u8
	// width is the pixel width of `rgba`.
	width int
	// height is the pixel height of `rgba`.
	height int
}

// WindowOptionsHost is an optional sub-interface implemented by runtime hosts
// that support native window chrome, stacking, constraints, icon, and centering setters.
pub interface WindowOptionsHost {
mut:
	// set_window_decorations toggles OS window borders and titlebar.
	set_window_decorations(window_id int, enabled bool) !
	// set_window_always_on_top pins or unpins the window above normal windows.
	set_window_always_on_top(window_id int, enabled bool) !
	// set_window_always_on_bottom pins or unpins the window below normal windows.
	set_window_always_on_bottom(window_id int, enabled bool) !
	// set_window_resizable toggles user resizability on the window.
	set_window_resizable(window_id int, enabled bool) !
	// set_window_closable toggles whether the user may close the window via OS chrome.
	set_window_closable(window_id int, enabled bool) !
	// set_window_minimizable toggles whether the window may be minimized via OS chrome.
	set_window_minimizable(window_id int, enabled bool) !
	// set_window_maximizable toggles whether the window may be maximized via OS chrome.
	set_window_maximizable(window_id int, enabled bool) !
	// set_window_min_size sets minimum logical dimensions on the window (0 clears an axis).
	set_window_min_size(window_id int, width int, height int) !
	// set_window_max_size sets maximum logical dimensions on the window (0 clears an axis).
	set_window_max_size(window_id int, width int, height int) !
	// set_window_icon updates the native window or application icon.
	set_window_icon(window_id int, icon WindowIconInput) !
	// center_window centers the window on its current or primary monitor work area.
	center_window(window_id int) !
}

// WindowMultiHost is an optional sub-interface implemented by runtime hosts
// that support multi-window creation, enumeration, and label lookup.
pub interface WindowMultiHost {
mut:
	// create_window_from_page creates a new window enforcing manifest policy for `caller_window`.
	create_window_from_page(caller_window string, inp WindowCreateInput) !WindowSummaryPayload
	// list_windows returns descriptors for all currently open windows.
	list_windows() ![]WindowSummaryPayload
	// window_by_label returns the open window descriptor matching `label`, or `none`.
	window_by_label(label string) ?WindowSummaryPayload
	// resolve_window_id_by_label resolves an open window's numeric id from its `label`.
	resolve_window_id_by_label(label string) !int
}

// WindowEventForwardFn delivers a page event to native windows (by `target_window`
// label or broadcast to all windows other than `source_window`), returning how many
// native windows received the event.
pub type WindowEventForwardFn = fn (source_window string, target_window string, event string, payload_json string) int

// WindowEventForwarderBinder is implemented by adapter sets that accept a
// runtime native window event forwarder for `event.emit`.
pub interface WindowEventForwarderBinder {
	// set_window_event_forwarder attaches a native window event forwarder callback.
	set_window_event_forwarder(cb WindowEventForwardFn)
}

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
	// website_label is an optional clickable label text for `website`.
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
	// emit_event_only emits `menu:action` instead of executing native editing
	// commands on predefined roles such as `undo`/`redo` (`DESK-12`).
	emit_event_only bool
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
	// exact issues one-time `PickedTargetToken`s bound to exact chosen paths (`SEC-6`).
	exact bool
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
	// token is the primary one-time `PickedTargetToken` when `exact: true` (`SEC-6`).
	token string
	// tokens lists one-time `PickedTargetToken`s for each chosen path when `exact: true` (`SEC-6`).
	tokens []string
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
	// error_message holds the failure reason when `state == 'failed'` (`DESK-2`).
	error_message string
}

// DesktopClipboardTextPayload is the JSON-serializable output for `clipboard.read_text`.
pub struct DesktopClipboardTextPayload {
pub:
	// has_text reports whether clipboard plain text was available.
	has_text bool
	// text is the UTF-8 plain text read from the clipboard.
	text string
}

// DesktopSecretValuePayload is the JSON-serializable response for `secure_storage.get`.
pub struct DesktopSecretValuePayload {
pub:
	// found reports whether the credential exists.
	found bool
	// value is the UTF-8 credential secret when found.
	value string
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

// DesktopMenuPopupHost is an optional sub-interface implemented by runtime hosts
// that support displaying a native popup context menu at optional `(x, y)` coordinates.
pub interface DesktopMenuPopupHost {
mut:
	// menu_popup_at displays a native popup context menu at optional `(x, y)` coordinates.
	menu_popup_at(items []DesktopMenuItem, x ?f64, y ?f64) !
}

// DesktopMenuBatchHost is an optional sub-interface implemented by runtime hosts
// that support atomically updating multiple menu accelerators (`menu.set_accelerators`, `DESK-11`).
pub interface DesktopMenuBatchHost {
mut:
	// menu_set_accelerators updates multiple menu item accelerators by ID.
	menu_set_accelerators(updates map[string]string) !
}

// AssetRegisterResult holds the canonical `asset://` URL and ID for a registered file.
pub struct AssetRegisterResult {
pub:
	// url is the canonical `asset://localhost/...` URL.
	url string
	// id is the unique registered asset identifier.
	id string
}

// AssetHost decouples `vulpi.plugins.adapters` from `vulpi.webview` native GUI
// headers so pure-V builds compile without GTK/WebKit/WebView2 dependencies.
pub interface AssetHost {
mut:
	// register_scoped_asset registers `path` scoped to `webview_id`.
	register_scoped_asset(path string, mime_type string, webview_id string, max_age_seconds int) !AssetRegisterResult
	// revoke_scoped_asset revokes a registered asset by id, URL, or path.
	revoke_scoped_asset(target string) bool
}

// ChannelEmitFn delivers channel streaming events (`channel:<id>:<kind>`) to a webview.
pub type ChannelEmitFn = fn (channel_id string, kind ipc.ChannelEventKind, payload_json string)

// MobileStatusBarInput configures mobile status-bar styling via `window.set_status_bar`.
pub struct MobileStatusBarInput {
pub:
	// window_id optionally targets a specific window (`0` selects default).
	window_id int
	// style selects `'auto'`, `'light'`, or `'dark'`.
	style string = 'auto'
	// background sets an optional hex color (`#RGB`, `#RRGGBB`, or `#AARRGGBB`).
	background string
	// overlay keeps web content behind the translucent status bar with safe-area insets.
	overlay bool = true
	// visible controls whether the status bar is shown.
	visible bool = true
}

// MobilePermissionStatus represents the runtime OS authorization status of a mobile permission.
pub struct MobilePermissionStatus {
pub:
	// permission is the canonical permission name (`camera`, `microphone`, etc.).
	permission string
	// state is `'granted'`, `'denied'`, `'prompt'`, `'restricted'`, or `'unsupported'`.
	state string
	// granted is true iff `state == 'granted'`.
	granted bool
	// can_ask_again is true iff `state == 'prompt'`.
	can_ask_again bool
	// reason provides a diagnostic explanation.
	reason string
}

// MobileHost is implemented by runtime hosts (`vulpi.runtime`) to serve
// mobile status-bar styling and OS runtime permission queries/prompts.
pub interface MobileHost {
mut:
	// set_status_bar applies status-bar styling to the active window/view.
	set_status_bar(inp MobileStatusBarInput) !
	// check_os_permission queries OS runtime authorization status for `kind`.
	check_os_permission(kind string) !MobilePermissionStatus
	// request_os_permission requests OS runtime authorization for `kind`.
	request_os_permission(kind string) !MobilePermissionStatus
}

// SnapshotInput parses JSON arguments for `webview.capture_snapshot`.
pub struct SnapshotInput {
pub:
	// window_id selects a target window (`0` selects the primary window).
	window_id int
	// format selects `'png'` (default) or `'jpeg'`.
	format string = 'png'
	// quality controls JPEG compression quality (`1..100`, default 90).
	quality int = 90
	// width optionally scales snapshot width in pixels (`0` = native width).
	width int
	// height optionally scales snapshot height in pixels (`0` = native height).
	height int
}

// SnapshotPayload holds the base64-encoded image returned by `webview.capture_snapshot`.
pub struct SnapshotPayload {
pub:
	// format is `'png'` or `'jpeg'`.
	format string
	// mime_type is `'image/png'` or `'image/jpeg'`.
	mime_type string
	// bytes_len is the unencoded image byte length.
	bytes_len int
	// data_b64 is the base64-encoded PNG or JPEG image payload.
	data_b64 string
}

// SnapshotHost is an optional sub-interface implemented by runtime hosts that
// support capturing native WebView screenshots (`webview.capture_snapshot`).
pub interface SnapshotHost {
mut:
	// capture_snapshot captures a native screenshot of `window_id`.
	capture_snapshot(window_id int, inp SnapshotInput) !SnapshotPayload
}

// SnapshotHostBinder is implemented by adapter sets that accept a `SnapshotHost`.
pub interface SnapshotHostBinder {
	// set_snapshot_host attaches a runtime `SnapshotHost`.
	set_snapshot_host(host SnapshotHost)
}

// Bindings connects an adapter set to a runtime without importing its implementations.
pub interface Bindings {
	set_app_id(app_id string)
	set_window_host(host WindowHost)
	set_desktop_host(host DesktopHost)
	set_asset_host(host AssetHost)
	set_mobile_host(host MobileHost)
	set_binary_store(mut store ipc.BinaryStore)
	set_grants(mut registry capabilities.GrantRegistry)
	set_channel_emitter(cb ChannelEmitFn)
	close_resources()
	register_with_specs(mut router ipc.Router) !
}

// SelectiveBindings is an optional sub-interface implemented by adapter sets
// that support registering only a specific list of IPC commands (`IPC-12`).
pub interface SelectiveBindings {
	register_only_with_specs(mut router ipc.Router, only []string) !
}
