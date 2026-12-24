// Host contracts for Wave 4 Track 1 (`#262`-`#265`, `#271`):
//   - Custom title bars, drag regions, resize dragging
//   - Focus, close-requested (with veto/timeout), destroyed, scale, theme events & API
//   - Taskbar and dock integration
//   - Advanced window attributes
//   - Global shortcuts, autostart, window state, and positioner
module hosts

// TrayAnchorRect holds screen coordinates of a tray icon for tray-relative placement.
pub struct TrayAnchorRect {
pub:
	x      f64
	y      f64
	width  f64
	height f64
}

// SavedWindowStatePayload holds persisted geometry and window flags for one window label.
pub struct SavedWindowStatePayload {
pub:
	label        string
	x            int
	y            int
	width        int
	height       int
	has_position bool
	maximized    bool
	fullscreen   bool
	visible      bool = true
	decorations  bool = true
}

// WindowPolishHost is an optional sub-interface implemented by runtime hosts
// (`runtime.WebviewBackend`) for custom title bars, theme, close-requested
// handshakes, taskbar/dock controls, and advanced window attributes.
pub interface WindowPolishHost {
mut:
	start_window_dragging(window_id int) !
	start_window_resize_dragging(window_id int, direction string) !
	set_window_title_bar_style(window_id int, style string) !
	set_window_hidden_title(window_id int, hidden bool) !
	set_window_traffic_light_position(window_id int, x f64, y f64) !
	window_theme(window_id int) !string
	set_window_theme(window_id int, theme string) !
	set_window_close_handler(window_id int, enabled bool, timeout_ms int) !
	respond_window_close_request(window_id int, request_id string, prevent_default bool) !
	set_window_progress_bar(window_id int, status string, progress int, has_progress bool) !
	set_window_badge_count(window_id int, count ?int) !
	set_window_badge_label(window_id int, label ?string) !
	set_window_overlay_icon(window_id int, icon ?WindowIconInput) !
	request_window_user_attention(window_id int, kind string) !
	set_window_skip_taskbar(window_id int, skip bool) !
	set_window_effects(window_id int, effect string, radius f64, state string) !
	set_window_content_protected(window_id int, enabled bool) !
	set_window_background_color(window_id int, r u8, g u8, b u8, a u8) !
	set_window_cursor_icon(window_id int, icon string) !
	set_window_cursor_visible(window_id int, visible bool) !
	set_window_cursor_position(window_id int, x f64, y f64, logical bool) !
	set_window_cursor_grab(window_id int, grab bool) !
	set_window_ignore_cursor_events(window_id int, ignore bool) !
	set_window_visible_on_all_workspaces(window_id int, visible bool) !
	set_window_shadow(window_id int, enabled bool) !
	set_window_simple_fullscreen(window_id int, enabled bool) !
}

// PositionerHost is an optional sub-interface implemented by runtime hosts
// that support moving windows to named monitor/tray presets (`positioner.move_window`).
pub interface PositionerHost {
mut:
	move_window_to_position(window_id int, preset string, tray_rect ?TrayAnchorRect) !WindowPositionPayload
}

// WindowStateHost is an optional sub-interface implemented by runtime hosts
// for saving, restoring, inspecting, and clearing persisted window state.
pub interface WindowStateHost {
mut:
	save_window_state(window_id int, label string) !SavedWindowStatePayload
	restore_window_state(window_id int, label string) !SavedWindowStatePayload
	get_window_state(label string) ?SavedWindowStatePayload
	clear_window_state(label string) !
}

// ShortcutTriggerFn receives main-thread global shortcut pressed/released events.
pub type ShortcutTriggerFn = fn (id string, shortcut string, state string)

// GlobalShortcutSpec describes a parsed accelerator ready for native registration.
pub struct GlobalShortcutSpec {
pub:
	id          string
	shortcut    string
	description string
	key         string
	ctrl        bool
	alt         bool
	shift       bool
	meta        bool
}

// GlobalShortcutHost is implemented by runtime hosts to register/unregister
// OS-level global shortcuts with callback delivery without polling.
pub interface GlobalShortcutHost {
mut:
	register_global_shortcut(spec GlobalShortcutSpec, cb ShortcutTriggerFn) !string
	unregister_global_shortcut(id string) !
	unregister_all_global_shortcuts() !
}

// AutostartHost is implemented by runtime hosts to read and update OS
// launch-at-login registration for the current app.
pub interface AutostartHost {
mut:
	autostart_state(app_id string) !string
	autostart_set_enabled(app_id string, enabled bool) !string
}

// Wave4Track1Binder is implemented by adapter sets to receive Wave 4 Track 1
// runtime host bindings without importing `vulpi.webview`.
pub interface Wave4Track1Binder {
	set_window_polish_host(host WindowPolishHost)
	set_positioner_host(host PositionerHost)
	set_window_state_host(host WindowStateHost)
	set_global_shortcut_host(host GlobalShortcutHost)
	set_autostart_host(host AutostartHost)
}
