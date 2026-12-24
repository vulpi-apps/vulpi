// Window, monitor, fullscreen, display-backend, and DevTools IPC adapters
// for `vulpi.plugins.adapters`.
module adapters

import encoding.base64
import json2
import vulpi.ipc
import vulpi.plugins.hosts
import vulpi.plugins.osinfo

// command_window_set_title is the capability and IPC command name for setting window title.
pub const command_window_set_title = 'window.set_title'

// command_window_show is the capability and IPC command name for showing a window.
pub const command_window_show = 'window.show'

// command_window_hide is the capability and IPC command name for hiding a window.
pub const command_window_hide = 'window.hide'

// command_window_focus is the capability and IPC command name for focusing a window.
pub const command_window_focus = 'window.focus'

// command_window_is_focused is the capability and IPC command name for focus queries.
pub const command_window_is_focused = 'window.is_focused'

// command_window_is_visible is the capability and IPC command name for visibility queries.
pub const command_window_is_visible = 'window.is_visible'

// command_window_set_size is the capability and IPC command name for resizing a window.
pub const command_window_set_size = 'window.set_size'

// command_window_set_position is the capability and IPC command name for moving a window.
pub const command_window_set_position = 'window.set_position'

// command_window_maximize is the capability and IPC command name for maximizing a window.
pub const command_window_maximize = 'window.maximize'

// command_window_unmaximize is the capability and IPC command name for unmaximizing a window.
pub const command_window_unmaximize = 'window.unmaximize'

// command_window_minimize is the capability and IPC command name for minimizing a window.
pub const command_window_minimize = 'window.minimize'

// command_window_unminimize is the capability and IPC command name for unminimizing a window.
pub const command_window_unminimize = 'window.unminimize'

// command_window_is_maximized is the capability and IPC command name for maximized queries.
pub const command_window_is_maximized = 'window.is_maximized'

// command_window_is_minimized is the capability and IPC command name for minimized queries.
pub const command_window_is_minimized = 'window.is_minimized'

// command_window_is_fullscreen is the capability and IPC command name for fullscreen queries.
pub const command_window_is_fullscreen = 'window.is_fullscreen'

// command_window_set_fullscreen is the capability and IPC command name for toggling fullscreen.
pub const command_window_set_fullscreen = 'window.set_fullscreen'

// command_window_inner_size is the capability and IPC command name for viewport dimensions.
pub const command_window_inner_size = 'window.inner_size'

// command_window_outer_size is the capability and IPC command name for outer frame dimensions.
pub const command_window_outer_size = 'window.outer_size'

// command_window_min_size is the capability and IPC command name for minimum window dimensions.
pub const command_window_min_size = 'window.min_size'

// command_window_outer_position is the capability and IPC command name for outer screen position.
pub const command_window_outer_position = 'window.outer_position'

// command_window_scale_factor is the capability and IPC command name for DPI scale factor.
pub const command_window_scale_factor = 'window.scale_factor'

// command_window_available_monitors is the capability and IPC command name for monitor enumeration.
pub const command_window_available_monitors = 'window.available_monitors'

// command_window_primary_monitor is the capability and IPC command name for primary monitor info.
pub const command_window_primary_monitor = 'window.primary_monitor'

// command_window_open_devtools is the capability and IPC command name for opening DevTools.
pub const command_window_open_devtools = 'window.open_devtools'

// command_window_gdk_backend is the capability and IPC command name for display server backend detection.
pub const command_window_gdk_backend = 'window.gdk_backend'

// command_window_close is the capability and IPC command name for closing a window.
pub const command_window_close = 'window.close'

// command_window_set_status_bar is the capability and IPC command name for mobile status-bar styling.
pub const command_window_set_status_bar = 'window.set_status_bar'

// command_window_create is the capability and IPC command name for creating a new window.
pub const command_window_create = 'window.create'

// command_window_list is the capability and IPC command name for listing open windows.
pub const command_window_list = 'window.list'

// command_window_get_by_label is the capability and IPC command name for looking up a window by label.
pub const command_window_get_by_label = 'window.get_by_label'

// command_window_set_decorations is the capability and IPC command name for toggling window chrome.
pub const command_window_set_decorations = 'window.set_decorations'

// command_window_set_always_on_top is the capability and IPC command name for always-on-top stacking.
pub const command_window_set_always_on_top = 'window.set_always_on_top'

// command_window_set_always_on_bottom is the capability and IPC command name for always-on-bottom stacking.
pub const command_window_set_always_on_bottom = 'window.set_always_on_bottom'

// command_window_set_resizable is the capability and IPC command name for toggling user resizability.
pub const command_window_set_resizable = 'window.set_resizable'

// command_window_set_closable is the capability and IPC command name for toggling user close chrome.
pub const command_window_set_closable = 'window.set_closable'

// command_window_set_minimizable is the capability and IPC command name for toggling user minimize chrome.
pub const command_window_set_minimizable = 'window.set_minimizable'

// command_window_set_maximizable is the capability and IPC command name for toggling user maximize chrome.
pub const command_window_set_maximizable = 'window.set_maximizable'

// command_window_set_min_size is the capability and IPC command name for setting minimum window size.
pub const command_window_set_min_size = 'window.set_min_size'

// command_window_set_max_size is the capability and IPC command name for setting maximum window size.
pub const command_window_set_max_size = 'window.set_max_size'

// command_window_set_icon is the capability and IPC command name for updating the window icon.
pub const command_window_set_icon = 'window.set_icon'

// command_window_center is the capability and IPC command name for centering a window on screen.
pub const command_window_center = 'window.center'

// command_webview_capture_snapshot is the capability and IPC command name for capturing a native viewport screenshot.
pub const command_webview_capture_snapshot = 'webview.capture_snapshot'

// WindowSizePayload is the JSON-serializable dimensions payload (`inner_size` / `outer_size`).
pub type WindowSizePayload = hosts.WindowSizePayload

// WindowPositionPayload is the JSON-serializable coordinate payload (`outer_position`).
pub type WindowPositionPayload = hosts.WindowPositionPayload

// WindowMonitorPayload is the JSON-serializable monitor metadata payload.
pub type WindowMonitorPayload = hosts.WindowMonitorPayload

// WindowIdInput selects an optional target window ID (`0` = primary/current window) or label.
pub struct WindowIdInput {
pub:
	// window_id selects a specific window, or `0` for the primary/current window.
	window_id int
	// label optionally selects a target window by unique label.
	label string
}

// WindowTitleInput parses JSON arguments for `window.set_title`.
pub struct WindowTitleInput {
pub:
	// window_id selects a specific window, or `0` for the primary/current window.
	window_id int
	// label optionally selects a target window by unique label.
	label string
	// title is the requested non-empty UTF-8 window title.
	title string
}

// WindowSizeInput parses JSON arguments for `window.set_size`.
pub struct WindowSizeInput {
pub:
	// window_id selects a specific window, or `0` for the primary/current window.
	window_id int
	// label optionally selects a target window by unique label.
	label string
	// width is the requested width.
	width int
	// height is the requested height.
	height int
	// logical treats `width`/`height` as logical DIPs when true (default true).
	logical bool = true
}

// WindowPositionInput parses JSON arguments for `window.set_position`.
pub struct WindowPositionInput {
pub:
	// window_id selects a specific window, or `0` for the primary/current window.
	window_id int
	// label optionally selects a target window by unique label.
	label string
	// x is the requested horizontal coordinate.
	x int
	// y is the requested vertical coordinate.
	y int
	// logical treats `x`/`y` as logical DIPs when true (default true).
	logical bool = true
}

// WindowFullscreenInput parses JSON arguments for `window.set_fullscreen`.
pub struct WindowFullscreenInput {
pub:
	// window_id selects a specific window, or `0` for the primary/current window.
	window_id int
	// label optionally selects a target window by unique label.
	label string
	// fullscreen enables or disables fullscreen mode.
	fullscreen bool
}

// WindowConstraintSizeInput parses JSON arguments for `window.set_min_size` and `window.set_max_size`.
pub struct WindowConstraintSizeInput {
pub:
	// window_id selects a specific window, or `0` for the primary/current window.
	window_id int
	// label optionally selects a target window by unique label.
	label string
	// width is the constraint width in logical pixels (0 clears this axis).
	width int
	// height is the constraint height in logical pixels (0 clears this axis).
	height int
}

// WindowIconPayloadInput parses JSON arguments for `window.set_icon`.
pub struct WindowIconPayloadInput {
pub:
	// window_id selects a specific window, or `0` for the primary/current window.
	window_id int
	// label optionally selects a target window by unique label.
	label string
	// path is an optional local filesystem path to an image/icon file.
	path string
	// rgba_b64 is an optional base64-encoded RGBA8888 pixel buffer.
	rgba_b64 string
	// width is the pixel width of `rgba_b64`.
	width int
	// height is the pixel height of `rgba_b64`.
	height int
}

// WindowSummaryPayload is the JSON-serializable window descriptor returned by
// `window.create`, `window.list`, and `window.get_by_label`.
pub type WindowSummaryPayload = hosts.WindowSummaryPayload

// WindowHost is implemented by runtime hosts (such as `runtime.WebviewBackend`)
// to serve `window.*` IPC commands without cyclic imports into `vulpi.webview`.
pub type WindowHost = hosts.WindowHost

// WindowVisibilityHost is implemented by runtime hosts that support querying
// native window visibility without modifying the base `WindowHost` interface.
pub type WindowVisibilityHost = hosts.WindowVisibilityHost

// UnboundWindowHost is the default WindowHost when no runtime backend is bound.
struct UnboundWindowHost {}

fn (mut _h UnboundWindowHost) set_window_title(_id int, _title string) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) show_window(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) hide_window(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) focus_window(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) is_window_focused(_id int) !bool {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) set_window_size(_id int, _w int, _h2 int, _l bool) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) set_window_position(_id int, _x int, _y int, _l bool) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) maximize_window(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) unmaximize_window(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) minimize_window(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) is_window_maximized(_id int) !bool {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) is_window_minimized(_id int) !bool {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) is_window_fullscreen(_id int) !bool {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) set_window_fullscreen(_id int, _e bool) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) window_inner_size(_id int) !hosts.WindowSizePayload {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) window_outer_size(_id int) !hosts.WindowSizePayload {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) window_outer_position(_id int) !hosts.WindowPositionPayload {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) window_scale_factor(_id int) !f64 {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) available_monitors(_id int) ![]hosts.WindowMonitorPayload {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) primary_monitor(_id int) !hosts.WindowMonitorPayload {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) open_devtools(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

fn (mut _h UnboundWindowHost) gdk_backend(_id int) string {
	return osinfo.gdk_backend()
}

fn (mut _h UnboundWindowHost) close_window(_id int) ! {
	return error('vulpi.plugins.adapters: no WindowHost attached')
}

// set_window_host attaches a runtime `WindowHost` to serve `window.*` commands.
pub fn (a Adapters) set_window_host(host hosts.WindowHost) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.window_host = host
}

// set_window_visibility_host attaches a `WindowVisibilityHost` to serve `window.is_visible`.
pub fn (a Adapters) set_window_visibility_host(host hosts.WindowVisibilityHost) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.window_visibility_host = host
}

fn (a Adapters) window_visibility_host() ?hosts.WindowVisibilityHost {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.window_visibility_host
}

// set_snapshot_host attaches a runtime `SnapshotHost` to serve `webview.capture_snapshot`.
pub fn (a Adapters) set_snapshot_host(host hosts.SnapshotHost) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.snapshot_host = host
}

fn (a Adapters) snapshot_host() ?hosts.SnapshotHost {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.snapshot_host
}

// window_host returns a copy of the bound `WindowHost` handle.
fn (a Adapters) window_host() hosts.WindowHost {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.window_host
}

// parse_window_id decodes an optional `{"window_id": N}` payload (default 0).
fn parse_window_id(payload string) !int {
	trimmed := payload.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return 0
	}
	inp := json2.decode[WindowIdInput](trimmed) or {
		return error('vulpi.plugins.adapters: invalid window payload JSON: ${err.msg()}')
	}
	return inp.window_id
}

fn (a Adapters) resolve_target_window_id(explicit_id int, explicit_label string, msg ipc.Message) !int {
	if explicit_id > 0 {
		return explicit_id
	}
	lbl := explicit_label.trim_space()
	if lbl != '' {
		mut host := a.window_host()
		if mut host is hosts.WindowMultiHost {
			return host.resolve_window_id_by_label(lbl)!
		}
		return error('vulpi.plugins.adapters: WindowHost does not implement WindowMultiHost for label "${lbl}"')
	}
	if msg.window.trim_space() != '' {
		mut host := a.window_host()
		if mut host is hosts.WindowMultiHost {
			if wid := host.resolve_window_id_by_label(msg.window.trim_space()) {
				return wid
			}
		}
	}
	return 0
}

fn (a Adapters) parse_window_target(msg ipc.Message) !int {
	trimmed := msg.payload.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return a.resolve_target_window_id(0, '', msg)
	}
	inp := json2.decode[WindowIdInput](trimmed) or {
		return error('vulpi.plugins.adapters: invalid window payload JSON: ${err.msg()}')
	}
	return a.resolve_target_window_id(inp.window_id, inp.label, msg)
}

fn parse_window_bool_toggle(msg ipc.Message, keys []string, cmd string) !(int, string, bool) {
	val := json2.decode[json2.Any](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid ${cmd} JSON: ${err.msg()}')
	}
	if val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: ${cmd} expects a JSON object')
	}
	obj := val.as_map()
	wid := pick_json_int(obj, ['window_id', 'windowId'], 0)
	lbl := pick_json_string(obj, ['label'])
	for k in keys {
		if raw := obj[k] {
			if raw is bool {
				return wid, lbl, raw
			}
		}
	}
	return error('vulpi.plugins.adapters: ${cmd} requires a boolean field (${keys.join('/')})')
}

fn decode_window_create_input(raw string) !hosts.WindowCreateInput {
	val := json2.decode[json2.Any](raw) or {
		return error('vulpi.plugins.adapters: invalid window.create JSON: ${err.msg()}')
	}
	if val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: window.create expects a JSON object')
	}
	obj := val.as_map()
	label := pick_json_string(obj, ['label', 'id']).trim_space()
	if label == '' {
		return error('vulpi.plugins.adapters: window.create requires a non-empty label')
	}
	title := pick_json_string(obj, ['title'])
	url := pick_json_string(obj, ['url'])
	width := pick_json_int(obj, ['width'], 0)
	height := pick_json_int(obj, ['height'], 0)
	has_pos := 'x' in obj && 'y' in obj
	x := pick_json_int(obj, ['x'], 0)
	y := pick_json_int(obj, ['y'], 0)
	min_w := pick_json_int(obj, ['min_width', 'minWidth'], 0)
	min_h := pick_json_int(obj, ['min_height', 'minHeight'], 0)
	max_w := pick_json_int(obj, ['max_width', 'maxWidth'], 0)
	max_h := pick_json_int(obj, ['max_height', 'maxHeight'], 0)
	has_res, res := pick_json_bool_opt(obj, ['resizable'], true)
	has_vis, vis := pick_json_bool_opt(obj, ['visible'], true)
	has_dec, dec := pick_json_bool_opt(obj, ['decorations'], true)
	_, frameless := pick_json_bool_opt(obj, ['frameless'], false)
	_, transparent := pick_json_bool_opt(obj, ['transparent'], false)
	_, aot := pick_json_bool_opt(obj, ['always_on_top', 'alwaysOnTop'], false)
	_, aob := pick_json_bool_opt(obj, ['always_on_bottom', 'alwaysOnBottom'], false)
	_, maximized := pick_json_bool_opt(obj, ['maximized'], false)
	_, fullscreen := pick_json_bool_opt(obj, ['fullscreen'], false)
	has_foc, focused := pick_json_bool_opt(obj, ['focused'], true)
	has_cls, closable := pick_json_bool_opt(obj, ['closable'], true)
	has_min, minimizable := pick_json_bool_opt(obj, ['minimizable'], true)
	has_max, maximizable := pick_json_bool_opt(obj, ['maximizable'], true)
	_, custom_tb := pick_json_bool_opt(obj, ['custom_titlebar', 'customTitlebar'], false)
	_, center := pick_json_bool_opt(obj, ['center'], false)
	parent := pick_json_string(obj, ['parent', 'parent_label', 'parentLabel']).trim_space()
	parent_id := pick_json_int(obj, ['parent_id', 'parentId'], 0)
	return hosts.WindowCreateInput{
		label:            label
		title:            title
		url:              url
		width:            width
		height:           height
		x:                x
		y:                y
		has_position:     has_pos
		center:           center
		min_width:        min_w
		min_height:       min_h
		max_width:        max_w
		max_height:       max_h
		resizable:        res
		has_resizable:    has_res
		visible:          vis
		has_visible:      has_vis
		decorations:      dec
		has_decorations:  has_dec
		frameless:        frameless
		transparent:      transparent
		always_on_top:    aot
		always_on_bottom: aob
		maximized:        maximized
		fullscreen:       fullscreen
		focused:          focused
		has_focused:      has_foc
		closable:         closable
		has_closable:     has_cls
		minimizable:      minimizable
		has_minimizable:  has_min
		maximizable:      maximizable
		has_maximizable:  has_max
		custom_titlebar:  custom_tb
		parent:           parent
		parent_id:        parent_id
	}
}

fn pick_json_bool_opt(obj map[string]json2.Any, keys []string, fallback bool) (bool, bool) {
	for k in keys {
		if v := obj[k] {
			if v is bool {
				return true, v
			}
		}
	}
	return false, fallback
}

// register_window registers all `window.*` IPC commands on `router`.
pub fn register_window(mut router ipc.Router, a Adapters) {
	router.register(command_window_set_title, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_title(msg)!
	})
	router.register(command_window_show, fn [a] (msg ipc.Message) !string {
		return a.handle_window_show(msg)!
	})
	router.register(command_window_hide, fn [a] (msg ipc.Message) !string {
		return a.handle_window_hide(msg)!
	})
	router.register(command_window_focus, fn [a] (msg ipc.Message) !string {
		return a.handle_window_focus(msg)!
	})
	router.register(command_window_is_focused, fn [a] (msg ipc.Message) !string {
		return a.handle_window_is_focused(msg)!
	})
	router.register(command_window_is_visible, fn [a] (msg ipc.Message) !string {
		return a.handle_window_is_visible(msg)!
	})
	router.register(command_window_set_size, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_size(msg)!
	})
	router.register(command_window_set_position, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_position(msg)!
	})
	router.register(command_window_maximize, fn [a] (msg ipc.Message) !string {
		return a.handle_window_maximize(msg)!
	})
	router.register(command_window_unmaximize, fn [a] (msg ipc.Message) !string {
		return a.handle_window_unmaximize(msg)!
	})
	router.register(command_window_minimize, fn [a] (msg ipc.Message) !string {
		return a.handle_window_minimize(msg)!
	})
	router.register(command_window_unminimize, fn [a] (msg ipc.Message) !string {
		return a.handle_window_unminimize(msg)!
	})
	router.register(command_window_is_maximized, fn [a] (msg ipc.Message) !string {
		return a.handle_window_is_maximized(msg)!
	})
	router.register(command_window_is_minimized, fn [a] (msg ipc.Message) !string {
		return a.handle_window_is_minimized(msg)!
	})
	router.register(command_window_is_fullscreen, fn [a] (msg ipc.Message) !string {
		return a.handle_window_is_fullscreen(msg)!
	})
	router.register(command_window_set_fullscreen, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_fullscreen(msg)!
	})
	router.register(command_window_inner_size, fn [a] (msg ipc.Message) !string {
		return a.handle_window_inner_size(msg)!
	})
	router.register(command_window_outer_size, fn [a] (msg ipc.Message) !string {
		return a.handle_window_outer_size(msg)!
	})
	router.register(command_window_min_size, fn [a] (msg ipc.Message) !string {
		return a.handle_window_min_size(msg)!
	})
	router.register(command_window_outer_position, fn [a] (msg ipc.Message) !string {
		return a.handle_window_outer_position(msg)!
	})
	router.register(command_window_scale_factor, fn [a] (msg ipc.Message) !string {
		return a.handle_window_scale_factor(msg)!
	})
	router.register(command_window_available_monitors, fn [a] (msg ipc.Message) !string {
		return a.handle_window_available_monitors(msg)!
	})
	router.register(command_window_primary_monitor, fn [a] (msg ipc.Message) !string {
		return a.handle_window_primary_monitor(msg)!
	})
	router.register(command_window_open_devtools, fn [a] (msg ipc.Message) !string {
		return a.handle_window_open_devtools(msg)!
	})
	router.register(command_window_gdk_backend, fn [a] (msg ipc.Message) !string {
		return a.handle_window_gdk_backend(msg)!
	})
	router.register(command_window_close, fn [a] (msg ipc.Message) !string {
		return a.handle_window_close(msg)!
	})
	router.register(command_window_set_status_bar, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_status_bar(msg)!
	})
	router.register(command_window_create, fn [a] (msg ipc.Message) !string {
		return a.handle_window_create(msg)!
	})
	router.register(command_window_list, fn [a] (msg ipc.Message) !string {
		return a.handle_window_list(msg)!
	})
	router.register(command_window_get_by_label, fn [a] (msg ipc.Message) !string {
		return a.handle_window_get_by_label(msg)!
	})
	router.register(command_window_set_decorations, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_decorations(msg)!
	})
	router.register(command_window_set_always_on_top, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_always_on_top(msg)!
	})
	router.register(command_window_set_always_on_bottom, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_always_on_bottom(msg)!
	})
	router.register(command_window_set_resizable, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_resizable(msg)!
	})
	router.register(command_window_set_closable, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_closable(msg)!
	})
	router.register(command_window_set_minimizable, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_minimizable(msg)!
	})
	router.register(command_window_set_maximizable, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_maximizable(msg)!
	})
	router.register(command_window_set_min_size, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_min_size(msg)!
	})
	router.register(command_window_set_max_size, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_max_size(msg)!
	})
	router.register(command_window_set_icon, fn [a] (msg ipc.Message) !string {
		return a.handle_window_set_icon(msg)!
	})
	router.register(command_window_center, fn [a] (msg ipc.Message) !string {
		return a.handle_window_center(msg)!
	})
	router.register(command_webview_capture_snapshot, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_capture_snapshot(msg)!
	})
}

// handle_window_set_title handles `window.set_title`.
pub fn (a Adapters) handle_window_set_title(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_title, msg)!
	inp := json2.decode[WindowTitleInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid window.set_title JSON: ${err.msg()}')
	}
	if inp.title.len == 0 {
		return error('vulpi.plugins.adapters: window.set_title requires non-empty title')
	}
	id := a.resolve_target_window_id(inp.window_id, inp.label, msg)!
	mut host := a.window_host()
	host.set_window_title(id, inp.title)!
	return a.ok_result()
}

// handle_window_show handles `window.show`.
pub fn (a Adapters) handle_window_show(msg ipc.Message) !string {
	a.require_capability_msg(command_window_show, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.show_window(id)!
	return a.ok_result()
}

// handle_window_hide handles `window.hide`.
pub fn (a Adapters) handle_window_hide(msg ipc.Message) !string {
	a.require_capability_msg(command_window_hide, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.hide_window(id)!
	return a.ok_result()
}

// handle_window_focus handles `window.focus`.
pub fn (a Adapters) handle_window_focus(msg ipc.Message) !string {
	a.require_capability_msg(command_window_focus, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.focus_window(id)!
	return a.ok_result()
}

// handle_window_is_focused handles `window.is_focused`.
pub fn (a Adapters) handle_window_is_focused(msg ipc.Message) !string {
	a.require_capability_msg(command_window_is_focused, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	focused := host.is_window_focused(id)!
	return if focused { 'true' } else { 'false' }
}

// handle_window_is_visible handles `window.is_visible`.
pub fn (a Adapters) handle_window_is_visible(msg ipc.Message) !string {
	a.require_capability_msg(command_window_is_visible, msg)!
	id := a.parse_window_target(msg)!
	if mut vh := a.window_visibility_host() {
		vis := vh.is_window_visible(id)!
		return if vis { 'true' } else { 'false' }
	}
	mut host := a.window_host()
	if mut host is hosts.WindowVisibilityHost {
		vis := host.is_window_visible(id)!
		return if vis { 'true' } else { 'false' }
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowVisibilityHost')
}

// handle_window_set_size handles `window.set_size`.
pub fn (a Adapters) handle_window_set_size(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_size, msg)!
	inp := json2.decode[WindowSizeInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid window.set_size JSON: ${err.msg()}')
	}
	if inp.width <= 0 || inp.height <= 0 {
		return error('vulpi.plugins.adapters: window.set_size requires positive width and height')
	}
	id := a.resolve_target_window_id(inp.window_id, inp.label, msg)!
	mut host := a.window_host()
	host.set_window_size(id, inp.width, inp.height, inp.logical)!
	return a.ok_result()
}

// handle_window_set_position handles `window.set_position`.
pub fn (a Adapters) handle_window_set_position(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_position, msg)!
	inp := json2.decode[WindowPositionInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid window.set_position JSON: ${err.msg()}')
	}
	id := a.resolve_target_window_id(inp.window_id, inp.label, msg)!
	mut host := a.window_host()
	host.set_window_position(id, inp.x, inp.y, inp.logical)!
	return a.ok_result()
}

// handle_window_maximize handles `window.maximize`.
pub fn (a Adapters) handle_window_maximize(msg ipc.Message) !string {
	a.require_capability_msg(command_window_maximize, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.maximize_window(id)!
	return a.ok_result()
}

// handle_window_unmaximize handles `window.unmaximize`.
pub fn (a Adapters) handle_window_unmaximize(msg ipc.Message) !string {
	a.require_capability_msg(command_window_unmaximize, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.unmaximize_window(id)!
	return a.ok_result()
}

// handle_window_minimize handles `window.minimize`.
pub fn (a Adapters) handle_window_minimize(msg ipc.Message) !string {
	a.require_capability_msg(command_window_minimize, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.minimize_window(id)!
	return a.ok_result()
}

// handle_window_unminimize handles `window.unminimize` (`DESK-6`).
pub fn (a Adapters) handle_window_unminimize(msg ipc.Message) !string {
	a.require_capability_msg(command_window_unminimize, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowUnminimizeHost {
		host.unminimize_window(id)!
		return '{"ok":true}'
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowUnminimizeHost')
}

// handle_window_is_maximized handles `window.is_maximized`.
pub fn (a Adapters) handle_window_is_maximized(msg ipc.Message) !string {
	a.require_capability_msg(command_window_is_maximized, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	res := host.is_window_maximized(id)!
	return if res { 'true' } else { 'false' }
}

// handle_window_is_minimized handles `window.is_minimized`.
pub fn (a Adapters) handle_window_is_minimized(msg ipc.Message) !string {
	a.require_capability_msg(command_window_is_minimized, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	res := host.is_window_minimized(id)!
	return if res { 'true' } else { 'false' }
}

// handle_window_is_fullscreen handles `window.is_fullscreen`.
pub fn (a Adapters) handle_window_is_fullscreen(msg ipc.Message) !string {
	a.require_capability_msg(command_window_is_fullscreen, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	res := host.is_window_fullscreen(id)!
	return if res { 'true' } else { 'false' }
}

// handle_window_set_fullscreen handles `window.set_fullscreen`.
pub fn (a Adapters) handle_window_set_fullscreen(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_fullscreen, msg)!
	inp := json2.decode[WindowFullscreenInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid window.set_fullscreen JSON: ${err.msg()}')
	}
	id := a.resolve_target_window_id(inp.window_id, inp.label, msg)!
	mut host := a.window_host()
	host.set_window_fullscreen(id, inp.fullscreen)!
	return a.ok_result()
}

// handle_window_inner_size handles `window.inner_size`.
pub fn (a Adapters) handle_window_inner_size(msg ipc.Message) !string {
	a.require_capability_msg(command_window_inner_size, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	sz := host.window_inner_size(id)!
	return json2.encode(sz)
}

// handle_window_outer_size handles `window.outer_size`.
pub fn (a Adapters) handle_window_outer_size(msg ipc.Message) !string {
	a.require_capability_msg(command_window_outer_size, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOuterSizeStatusHost {
		sz := host.window_outer_size_with_status(id)!
		return json2.encode(sz)
	}
	sz := host.window_outer_size(id)!
	return json2.encode(sz)
}

// handle_window_min_size handles `window.min_size` (`DESK-10`).
pub fn (a Adapters) handle_window_min_size(msg ipc.Message) !string {
	a.require_capability_msg(command_window_min_size, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowMinSizeHost {
		sz := host.window_min_size(id)!
		return json2.encode(sz)
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowMinSizeHost')
}

// handle_window_outer_position handles `window.outer_position`.
pub fn (a Adapters) handle_window_outer_position(msg ipc.Message) !string {
	a.require_capability_msg(command_window_outer_position, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	pos := host.window_outer_position(id)!
	return json2.encode(pos)
}

// handle_window_scale_factor handles `window.scale_factor`.
pub fn (a Adapters) handle_window_scale_factor(msg ipc.Message) !string {
	a.require_capability_msg(command_window_scale_factor, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	sf := host.window_scale_factor(id)!
	return '${sf}'
}

// handle_window_available_monitors handles `window.available_monitors`.
pub fn (a Adapters) handle_window_available_monitors(msg ipc.Message) !string {
	a.require_capability_msg(command_window_available_monitors, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	mons := host.available_monitors(id)!
	return json2.encode(mons)
}

// handle_window_primary_monitor handles `window.primary_monitor`.
pub fn (a Adapters) handle_window_primary_monitor(msg ipc.Message) !string {
	a.require_capability_msg(command_window_primary_monitor, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	mon := host.primary_monitor(id)!
	return json2.encode(mon)
}

// handle_window_open_devtools handles `window.open_devtools`.
pub fn (a Adapters) handle_window_open_devtools(msg ipc.Message) !string {
	a.require_capability_msg(command_window_open_devtools, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.open_devtools(id)!
	return a.ok_result()
}

// handle_window_gdk_backend handles `window.gdk_backend`.
pub fn (a Adapters) handle_window_gdk_backend(msg ipc.Message) !string {
	a.require_capability_msg(command_window_gdk_backend, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	return host.gdk_backend(id)
}

// handle_window_close handles `window.close`.
pub fn (a Adapters) handle_window_close(msg ipc.Message) !string {
	a.require_capability_msg(command_window_close, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	host.close_window(id)!
	return a.ok_result()
}

// handle_window_create handles `window.create` (`#260`).
pub fn (a Adapters) handle_window_create(msg ipc.Message) !string {
	a.require_capability_msg(command_window_create, msg)!
	inp := decode_window_create_input(msg.payload)!
	caller := if msg.window != '' { msg.window } else { a.window }
	mut host := a.window_host()
	if mut host is hosts.WindowMultiHost {
		summary := host.create_window_from_page(caller, inp)!
		return json2.encode(summary)
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowMultiHost')
}

// handle_window_list handles `window.list` (`#260`).
pub fn (a Adapters) handle_window_list(msg ipc.Message) !string {
	a.require_capability_msg(command_window_list, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowMultiHost {
		list := host.list_windows()!
		return json2.encode(list)
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowMultiHost')
}

// handle_window_get_by_label handles `window.get_by_label` (`#260`).
pub fn (a Adapters) handle_window_get_by_label(msg ipc.Message) !string {
	a.require_capability_msg(command_window_get_by_label, msg)!
	trimmed := msg.payload.trim_space()
	mut label := ''
	if trimmed.starts_with('{') {
		val := json2.decode[json2.Any](trimmed) or {
			return error('vulpi.plugins.adapters: invalid window.get_by_label JSON: ${err.msg()}')
		}
		if val is map[string]json2.Any {
			label = pick_json_string(val.as_map(), ['label', 'id']).trim_space()
		}
	} else {
		label = trimmed.trim('"').trim_space()
	}
	if label == '' {
		return error('vulpi.plugins.adapters: window.get_by_label requires a non-empty label')
	}
	mut host := a.window_host()
	if mut host is hosts.WindowMultiHost {
		if summary := host.window_by_label(label) {
			return json2.encode(summary)
		}
		return 'null'
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowMultiHost')
}

// handle_window_set_decorations handles `window.set_decorations` (`#261`).
pub fn (a Adapters) handle_window_set_decorations(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_decorations, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['decorations', 'enabled'],
		command_window_set_decorations)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_decorations(id, enabled)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_always_on_top handles `window.set_always_on_top` (`#261`).
pub fn (a Adapters) handle_window_set_always_on_top(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_always_on_top, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['always_on_top', 'alwaysOnTop', 'enabled'],
		command_window_set_always_on_top)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_always_on_top(id, enabled)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_always_on_bottom handles `window.set_always_on_bottom` (`#261`).
pub fn (a Adapters) handle_window_set_always_on_bottom(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_always_on_bottom, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['always_on_bottom', 'alwaysOnBottom', 'enabled'], command_window_set_always_on_bottom)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_always_on_bottom(id, enabled)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_resizable handles `window.set_resizable` (`#261`).
pub fn (a Adapters) handle_window_set_resizable(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_resizable, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['resizable', 'enabled'],
		command_window_set_resizable)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_resizable(id, enabled)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_closable handles `window.set_closable` (`#261`).
pub fn (a Adapters) handle_window_set_closable(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_closable, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['closable', 'enabled'],
		command_window_set_closable)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_closable(id, enabled)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_minimizable handles `window.set_minimizable` (`#261`).
pub fn (a Adapters) handle_window_set_minimizable(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_minimizable, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['minimizable', 'enabled'],
		command_window_set_minimizable)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_minimizable(id, enabled)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_maximizable handles `window.set_maximizable` (`#261`).
pub fn (a Adapters) handle_window_set_maximizable(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_maximizable, msg)!
	wid, lbl, enabled := parse_window_bool_toggle(msg, ['maximizable', 'enabled'],
		command_window_set_maximizable)!
	id := a.resolve_target_window_id(wid, lbl, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_maximizable(id, enabled)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_min_size handles `window.set_min_size` (`#261`).
pub fn (a Adapters) handle_window_set_min_size(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_min_size, msg)!
	inp := json2.decode[WindowConstraintSizeInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid window.set_min_size JSON: ${err.msg()}')
	}
	if inp.width < 0 || inp.height < 0 {
		return error('vulpi.plugins.adapters: window.set_min_size requires non-negative width and height')
	}
	id := a.resolve_target_window_id(inp.window_id, inp.label, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_min_size(id, inp.width, inp.height)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_max_size handles `window.set_max_size` (`#261`).
pub fn (a Adapters) handle_window_set_max_size(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_max_size, msg)!
	inp := json2.decode[WindowConstraintSizeInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid window.set_max_size JSON: ${err.msg()}')
	}
	if inp.width < 0 || inp.height < 0 {
		return error('vulpi.plugins.adapters: window.set_max_size requires non-negative width and height')
	}
	id := a.resolve_target_window_id(inp.window_id, inp.label, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_max_size(id, inp.width, inp.height)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_icon handles `window.set_icon` (`#261`).
pub fn (a Adapters) handle_window_set_icon(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_icon, msg)!
	inp := json2.decode[WindowIconPayloadInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid window.set_icon JSON: ${err.msg()}')
	}
	mut rgba := []u8{}
	if inp.rgba_b64.trim_space() != '' {
		rgba = base64.decode(inp.rgba_b64.trim_space())
	}
	if rgba.len == 0 && inp.path.trim_space() == '' {
		return error('vulpi.plugins.adapters: window.set_icon requires path or rgba_b64')
	}
	if rgba.len > 0 && (inp.width <= 0 || inp.height <= 0
		|| i64(inp.width) * i64(inp.height) * 4 != i64(rgba.len)) {
		return error('vulpi.plugins.adapters: window.set_icon RGBA dimensions do not match decoded byte length')
	}
	id := a.resolve_target_window_id(inp.window_id, inp.label, msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.set_window_icon(id, hosts.WindowIconInput{
			path:   inp.path.trim_space()
			rgba:   rgba
			width:  inp.width
			height: inp.height
		})!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_center handles `window.center` (`#261`).
pub fn (a Adapters) handle_window_center(msg ipc.Message) !string {
	a.require_capability_msg(command_window_center, msg)!
	id := a.parse_window_target(msg)!
	mut host := a.window_host()
	if mut host is hosts.WindowOptionsHost {
		host.center_window(id)!
		return a.ok_result()
	}
	return error('vulpi.plugins.adapters: WindowHost does not implement WindowOptionsHost')
}

// handle_window_set_status_bar handles `window.set_status_bar`.
pub fn (a Adapters) handle_window_set_status_bar(msg ipc.Message) !string {
	a.require_capability_msg(command_window_set_status_bar, msg)!
	inp := if msg.payload.trim_space() == '' {
		hosts.MobileStatusBarInput{}
	} else {
		json2.decode[hosts.MobileStatusBarInput](msg.payload) or {
			return error('vulpi.plugins.adapters: invalid window.set_status_bar JSON: ${err.msg()}')
		}
	}
	mut host := a.mobile_host()
	host.set_status_bar(inp)!
	return a.ok_result()
}

// handle_webview_capture_snapshot handles `webview.capture_snapshot`.
pub fn (a Adapters) handle_webview_capture_snapshot(msg ipc.Message) !string {
	a.require_capability(command_webview_capture_snapshot)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed == '' || trimmed == 'null' {
		hosts.SnapshotInput{}
	} else {
		json2.decode[hosts.SnapshotInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid webview.capture_snapshot JSON: ${err.msg()}')
		}
	}
	fmt := inp.format.trim_space().to_lower()
	if fmt !in ['', 'png', 'jpeg', 'jpg'] {
		return error('vulpi.plugins.adapters: unsupported snapshot format "${inp.format}" (want png or jpeg)')
	}
	if inp.quality < 1 || inp.quality > 100 {
		return error('vulpi.plugins.adapters: snapshot quality must be between 1 and 100, got ${inp.quality}')
	}
	if mut host := a.snapshot_host() {
		res := host.capture_snapshot(inp.window_id, inp)!
		return json2.encode(res)
	}
	return error('vulpi.plugins.adapters: no SnapshotHost attached')
}

// window_command_specs returns canonical `ipc.CommandSpec` entries for all
// `window.*` core commands.
pub fn window_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:         command_window_set_title
			description:     'Set the title of the current or specified native window.'
			capability:      command_window_set_title
			payload_format:  'json'
			input_type_name: 'WindowTitleInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        command_window_show
			description:    'Show the current or specified native window.'
			capability:     command_window_show
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_hide
			description:    'Hide the current or specified native window.'
			capability:     command_window_hide
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_focus
			description:    'Focus and raise the current or specified native window.'
			capability:     command_window_focus
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_is_focused
			description:    'Report whether the native window currently holds focus.'
			capability:     command_window_is_focused
			payload_format: 'json'
			output_kind:    .bool_type
		},
		ipc.CommandSpec{
			command:        command_window_is_visible
			description:    'Report whether the native window is currently visible.'
			capability:     command_window_is_visible
			payload_format: 'json'
			output_kind:    .bool_type
		},
		ipc.CommandSpec{
			command:         command_window_set_size
			description:     'Resize the native window in logical or physical pixels.'
			capability:      command_window_set_size
			payload_format:  'json'
			input_type_name: 'WindowSizeInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'logical', kind: .bool_type, required: false },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_window_set_position
			description:     'Move the native window to logical or physical screen coordinates.'
			capability:      command_window_set_position
			payload_format:  'json'
			input_type_name: 'WindowPositionInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'logical', kind: .bool_type, required: false },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        command_window_maximize
			description:    'Maximize the native window.'
			capability:     command_window_maximize
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_unmaximize
			description:    'Unmaximize (restore) the native window.'
			capability:     command_window_unmaximize
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_minimize
			description:    'Minimize (iconify) the native window.'
			capability:     command_window_minimize
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_unminimize
			description:    'Unminimize (deiconify/restore) the native window.'
			capability:     command_window_unminimize
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_is_maximized
			description:    'Report whether the native window is maximized.'
			capability:     command_window_is_maximized
			payload_format: 'json'
			output_kind:    .bool_type
		},
		ipc.CommandSpec{
			command:        command_window_is_minimized
			description:    'Report whether the native window is minimized.'
			capability:     command_window_is_minimized
			payload_format: 'json'
			output_kind:    .bool_type
		},
		ipc.CommandSpec{
			command:        command_window_is_fullscreen
			description:    'Report whether the native window is in fullscreen mode.'
			capability:     command_window_is_fullscreen
			payload_format: 'json'
			output_kind:    .bool_type
		},
		ipc.CommandSpec{
			command:         command_window_set_fullscreen
			description:     'Enter or exit native window fullscreen mode.'
			capability:      command_window_set_fullscreen
			payload_format:  'json'
			input_type_name: 'WindowFullscreenInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'fullscreen', kind: .bool_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          command_window_inner_size
			description:      'Query the inner viewport size in physical pixels.'
			capability:       command_window_inner_size
			payload_format:   'json'
			output_type_name: 'WindowSize'
			output_fields:    [
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:          command_window_outer_size
			description:      'Query the outer window frame size in physical pixels.'
			capability:       command_window_outer_size
			payload_format:   'json'
			output_type_name: 'WindowOuterSize'
			output_fields:    [
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'frame_known', kind: .bool_type, required: false },
			]
		},
		ipc.CommandSpec{
			command:          command_window_min_size
			description:      'Query the minimum allowed window size in physical pixels.'
			capability:       command_window_min_size
			payload_format:   'json'
			output_type_name: 'WindowSize'
			output_fields:    [
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:          command_window_outer_position
			description:      'Query the outer window position in physical pixels.'
			capability:       command_window_outer_position
			payload_format:   'json'
			output_type_name: 'WindowPosition'
			output_fields:    [
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_window_scale_factor
			description:    'Query the window DPI scale factor.'
			capability:     command_window_scale_factor
			payload_format: 'json'
			output_kind:    .float_type
		},
		ipc.CommandSpec{
			command:        command_window_available_monitors
			description:    'Enumerate connected display monitors and their geometry/scale.'
			capability:     command_window_available_monitors
			payload_format: 'json'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:          command_window_primary_monitor
			description:      'Query geometry and DPI scale for the primary display monitor.'
			capability:       command_window_primary_monitor
			payload_format:   'json'
			output_type_name: 'MonitorInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'scale_factor', kind: .float_type },
				ipc.FieldSpec{ name: 'is_primary', kind: .bool_type },
				ipc.FieldSpec{ name: 'work_area', kind: .object_type },
			]
		},
		ipc.CommandSpec{
			command:        command_window_open_devtools
			description:    'Open the WebView developer tools inspector.'
			capability:     command_window_open_devtools
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_gdk_backend
			description:    'Report the active display server backend (`x11`, `wayland`, `macos`, `windows`).'
			capability:     command_window_gdk_backend
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_close
			description:    'Close and destroy the current or specified native window.'
			capability:     command_window_close
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_set_status_bar
			description:    'Configure mobile status-bar appearance, overlay mode, and visibility.'
			capability:     command_window_set_status_bar
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'style', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'background', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'overlay', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'visible', kind: .bool_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          command_window_create
			description:      'Create a new window with unique label, URL, options, and optional parent.'
			capability:       command_window_create
			payload_format:   'json'
			input_type_name:  'WindowCreateInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'label', kind: .string_type },
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'url', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'height', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'parent', kind: .string_type, required: false },
			]
			output_type_name: 'WindowSummary'
			output_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type },
				ipc.FieldSpec{ name: 'label', kind: .string_type },
				ipc.FieldSpec{ name: 'title', kind: .string_type },
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'visible', kind: .bool_type },
				ipc.FieldSpec{ name: 'parent_id', kind: .int_type },
				ipc.FieldSpec{ name: 'parent_label', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_window_list
			description:    'List all currently open windows and their labels.'
			capability:     command_window_list
			payload_format: 'empty'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:        command_window_get_by_label
			description:    'Look up an open window by its unique label.'
			capability:     command_window_get_by_label
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'label', kind: .string_type },
			]
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_window_set_decorations
			description:    'Toggle native OS window titlebar and borders.'
			capability:     command_window_set_decorations
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'decorations', kind: .bool_type },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_set_always_on_top
			description:    'Pin or unpin the native window above standard windows.'
			capability:     command_window_set_always_on_top
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'always_on_top', kind: .bool_type },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_set_always_on_bottom
			description:    'Pin or unpin the native window below standard windows.'
			capability:     command_window_set_always_on_bottom
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'always_on_bottom', kind: .bool_type },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_set_resizable
			description:    'Toggle whether the user may resize the native window.'
			capability:     command_window_set_resizable
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'resizable', kind: .bool_type },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_set_closable
			description:    'Toggle whether the user may close the native window via OS chrome.'
			capability:     command_window_set_closable
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'closable', kind: .bool_type },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_set_minimizable
			description:    'Toggle whether the native window may be minimized via OS chrome.'
			capability:     command_window_set_minimizable
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'minimizable', kind: .bool_type },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_window_set_maximizable
			description:    'Toggle whether the native window may be maximized via OS chrome.'
			capability:     command_window_set_maximizable
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'maximizable', kind: .bool_type },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:         command_window_set_min_size
			description:     'Set the minimum allowed window dimensions in logical pixels.'
			capability:      command_window_set_min_size
			payload_format:  'json'
			input_type_name: 'WindowConstraintSizeInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_window_set_max_size
			description:     'Set the maximum allowed window dimensions in logical pixels.'
			capability:      command_window_set_max_size
			payload_format:  'json'
			input_type_name: 'WindowConstraintSizeInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         command_window_set_icon
			description:     'Set the native window or application icon from a file path or RGBA buffer.'
			capability:      command_window_set_icon
			payload_format:  'json'
			input_type_name: 'WindowIconPayloadInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'label', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'rgba_b64', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'height', kind: .int_type, required: false },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        command_window_center
			description:    'Center the native window on its current or primary monitor work area.'
			capability:     command_window_center
			payload_format: 'json'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_webview_capture_snapshot
			description:    'Capture a native PNG or JPEG screenshot of the live WebView viewport.'
			capability:     command_webview_capture_snapshot
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'format', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'quality', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'height', kind: .int_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'format', kind: .string_type },
				ipc.FieldSpec{ name: 'mime_type', kind: .string_type },
				ipc.FieldSpec{ name: 'bytes_len', kind: .int_type },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type },
			]
		},
	]
}
