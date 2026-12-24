// Window polish types, events, parsers, and host interfaces for Wave 4 Track 1:
//   - Custom title bars, drag regions, and resize dragging (#262)
//   - Focus, close-requested, destroyed, scale, and theme events + theme API (#263)
//   - Taskbar and dock integration (#264)
//   - Advanced window attributes (#265)
module webview

import x.json2

// window_focus_changed_event is emitted when native window focus changes.
pub const window_focus_changed_event = 'window:focus_changed'

// window_close_requested_event is emitted when a close-request listener is active.
pub const window_close_requested_event = 'window:close_requested'

// window_destroyed_event is emitted when a native window is destroyed.
pub const window_destroyed_event = 'window:destroyed'

// window_scale_changed_event is emitted when a window's DPI scale factor changes.
pub const window_scale_changed_event = 'window:scale_changed'

// window_theme_changed_event is emitted when the window or system theme changes.
pub const window_theme_changed_event = 'window:theme_changed'

// ResizeDirection identifies the edge or corner for native resize dragging.
pub enum ResizeDirection {
	east       = 0
	north      = 1
	north_east = 2
	north_west = 3
	south      = 4
	south_east = 5
	south_west = 6
	west       = 7
}

// parse_resize_direction parses a resize direction string (case-insensitive, camelCase or snake_case).
pub fn parse_resize_direction(raw string) !ResizeDirection {
	norm := raw.trim_space().to_lower().replace('_', '').replace('-', '')
	return match norm {
		'east', 'e' { ResizeDirection.east }
		'north', 'n' { ResizeDirection.north }
		'northeast', 'ne' { ResizeDirection.north_east }
		'northwest', 'nw' { ResizeDirection.north_west }
		'south', 's' { ResizeDirection.south }
		'southeast', 'se' { ResizeDirection.south_east }
		'southwest', 'sw' { ResizeDirection.south_west }
		'west', 'w' { ResizeDirection.west }
		else { error('webview: invalid resize direction "${raw}"') }
	}
}

// TitleBarStyle selects the macOS native title bar style.
pub enum TitleBarStyle {
	visible     = 0
	transparent = 1
	overlay     = 2
}

// parse_title_bar_style parses `'visible'`, `'transparent'`, or `'overlay'`.
pub fn parse_title_bar_style(raw string) !TitleBarStyle {
	norm := raw.trim_space().to_lower()
	return match norm {
		'', 'visible' { TitleBarStyle.visible }
		'transparent' { TitleBarStyle.transparent }
		'overlay' { TitleBarStyle.overlay }
		else {
			error('webview: invalid title bar style "${raw}" (want visible, transparent, or overlay)')
		}
	}
}

// WindowTheme identifies the effective or requested window color scheme.
pub enum WindowTheme {
	system = 0
	light  = 1
	dark   = 2
}

// theme_name returns the canonical lowercase string (`'light'`, `'dark'`, or `'system'`).
pub fn (t WindowTheme) theme_name() string {
	return match t {
		.system { 'system' }
		.light { 'light' }
		.dark { 'dark' }
	}
}

// parse_window_theme parses `'light'`, `'dark'`, `'system'`, or `''` (system).
pub fn parse_window_theme(raw string) !WindowTheme {
	norm := raw.trim_space().to_lower()
	return match norm {
		'', 'system', 'auto', 'null' { WindowTheme.system }
		'light' { WindowTheme.light }
		'dark' { WindowTheme.dark }
		else { error('webview: invalid theme "${raw}" (want light, dark, or system)') }
	}
}

// ProgressBarStatus identifies a taskbar or dock progress indicator state.
pub enum ProgressBarStatus {
	none          = 0
	normal        = 1
	indeterminate = 2
	paused        = 3
	error         = 4
}

// parse_progress_bar_status parses a taskbar progress status string.
pub fn parse_progress_bar_status(raw string) !ProgressBarStatus {
	norm := raw.trim_space().to_lower()
	return match norm {
		'', 'none' { ProgressBarStatus.none }
		'normal' { ProgressBarStatus.normal }
		'indeterminate' { ProgressBarStatus.indeterminate }
		'paused' { ProgressBarStatus.paused }
		'error' { ProgressBarStatus.error }
		else { error('webview: invalid progress bar status "${raw}"') }
	}
}

// ProgressBarState describes a taskbar/dock progress bar update.
pub struct ProgressBarState {
pub:
	// status selects the progress indicator mode.
	status ProgressBarStatus = .none
	// progress is a percentage in `0..100` (clamped when applicable).
	progress int
	// has_progress indicates whether `progress` was explicitly supplied.
	has_progress bool
}

// AttentionType identifies a user attention request urgency level.
pub enum AttentionType {
	none          = 0
	critical      = 1
	informational = 2
}

// parse_attention_type parses `'none'`, `'critical'`, or `'informational'`.
pub fn parse_attention_type(raw string) !AttentionType {
	norm := raw.trim_space().to_lower()
	return match norm {
		'', 'none', 'null' { AttentionType.none }
		'critical' { AttentionType.critical }
		'informational' { AttentionType.informational }
		else {
			error('webview: invalid attention type "${raw}" (want none, critical, or informational)')
		}
	}
}

// WindowEffect identifies a native window backdrop or vibrancy effect.
pub enum WindowEffect {
	none                  = 0
	mica                  = 1
	mica_dark             = 2
	mica_light            = 3
	tabbed                = 4
	acrylic               = 5
	blur                  = 6
	vibrancy_sidebar      = 7
	vibrancy_hud          = 8
	vibrancy_popover      = 9
	vibrancy_sheet        = 10
	vibrancy_under_window = 11
	vibrancy_header       = 12
	vibrancy_menu         = 13
	vibrancy_titlebar     = 14
}

// parse_window_effect parses a native window effect name.
pub fn parse_window_effect(raw string) !WindowEffect {
	norm := raw.trim_space().to_lower().replace('-', '_')
	return match norm {
		'', 'none', 'clear' { WindowEffect.none }
		'mica' { WindowEffect.mica }
		'mica_dark', 'micadark' { WindowEffect.mica_dark }
		'mica_light', 'micalight' { WindowEffect.mica_light }
		'tabbed' { WindowEffect.tabbed }
		'acrylic' { WindowEffect.acrylic }
		'blur' { WindowEffect.blur }
		'sidebar', 'vibrancy_sidebar' { WindowEffect.vibrancy_sidebar }
		'hud', 'hud_window', 'hudwindow', 'vibrancy_hud' { WindowEffect.vibrancy_hud }
		'popover', 'vibrancy_popover' { WindowEffect.vibrancy_popover }
		'sheet', 'vibrancy_sheet' { WindowEffect.vibrancy_sheet }
		'under_window', 'under_window_background', 'underwindowbackground', 'vibrancy_under_window' {
			WindowEffect.vibrancy_under_window
		}
		'header', 'header_view', 'headerview', 'vibrancy_header' { WindowEffect.vibrancy_header }
		'menu', 'vibrancy_menu' { WindowEffect.vibrancy_menu }
		'titlebar', 'vibrancy_titlebar' { WindowEffect.vibrancy_titlebar }
		else { error('webview: invalid window effect "${raw}"') }
	}
}

// WindowEffectsConfig configures native backdrop or vibrancy effects.
pub struct WindowEffectsConfig {
pub:
	// effect selects the native backdrop or vibrancy material.
	effect WindowEffect = .none
	// radius sets an optional corner radius (macOS vibrancy views).
	radius f64
	// state controls macOS NSVisualEffectState (`'active'`, `'inactive'`, `'follows_window_active_state'`).
	state string = 'follows_window_active_state'
}

// RgbaColor holds an sRGB + alpha window background color.
pub struct RgbaColor {
pub:
	r   u8
	g   u8
	b   u8
	a   u8 = 255
	set bool
}

fn hex_nibble(ch u8) !u8 {
	if ch >= `0` && ch <= `9` {
		return ch - `0`
	}
	if ch >= `a` && ch <= `f` {
		return ch - `a` + 10
	}
	if ch >= `A` && ch <= `F` {
		return ch - `A` + 10
	}
	return error('webview: invalid hex color digit')
}

fn hex_byte(hi u8, lo u8) !u8 {
	h := hex_nibble(hi)!
	l := hex_nibble(lo)!
	return (h << 4) | l
}

// parse_rgba_color parses `#RGB`, `#RGBA`, `#RRGGBB`, or `#RRGGBBAA` into an `RgbaColor`.
pub fn parse_rgba_color(raw string) !RgbaColor {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return RgbaColor{
			set: false
		}
	}
	if !trimmed.starts_with('#') {
		return error('webview: invalid hex color "${raw}" (must start with #)')
	}
	hex := trimmed[1..]
	match hex.len {
		3 {
			r := hex_nibble(hex[0])!
			g := hex_nibble(hex[1])!
			b := hex_nibble(hex[2])!
			return RgbaColor{
				r:   (r << 4) | r
				g:   (g << 4) | g
				b:   (b << 4) | b
				a:   255
				set: true
			}
		}
		4 {
			r := hex_nibble(hex[0])!
			g := hex_nibble(hex[1])!
			b := hex_nibble(hex[2])!
			a := hex_nibble(hex[3])!
			return RgbaColor{
				r:   (r << 4) | r
				g:   (g << 4) | g
				b:   (b << 4) | b
				a:   (a << 4) | a
				set: true
			}
		}
		6 {
			return RgbaColor{
				r:   hex_byte(hex[0], hex[1])!
				g:   hex_byte(hex[2], hex[3])!
				b:   hex_byte(hex[4], hex[5])!
				a:   255
				set: true
			}
		}
		8 {
			return RgbaColor{
				r:   hex_byte(hex[0], hex[1])!
				g:   hex_byte(hex[2], hex[3])!
				b:   hex_byte(hex[4], hex[5])!
				a:   hex_byte(hex[6], hex[7])!
				set: true
			}
		}
		else {
			return error('webview: invalid hex color "${raw}" (want #RGB, #RGBA, #RRGGBB, or #RRGGBBAA)')
		}
	}
}

// normalize_cursor_icon validates and normalizes a cursor icon name.
pub fn normalize_cursor_icon(raw string) !string {
	norm := raw.trim_space().to_lower().replace('-', '_')
	valid := [
		'default',
		'crosshair',
		'hand',
		'pointer',
		'arrow',
		'move',
		'text',
		'wait',
		'help',
		'progress',
		'not_allowed',
		'context_menu',
		'cell',
		'vertical_text',
		'alias',
		'copy',
		'no_drop',
		'grab',
		'grabbing',
		'all_scroll',
		'zoom_in',
		'zoom_out',
		'e_resize',
		'n_resize',
		'ne_resize',
		'nw_resize',
		's_resize',
		'se_resize',
		'sw_resize',
		'w_resize',
		'ew_resize',
		'ns_resize',
		'nesw_resize',
		'nwse_resize',
		'col_resize',
		'row_resize',
	]
	if norm == '' {
		return 'default'
	}
	if norm in valid {
		return norm
	}
	return error('webview: unsupported cursor icon "${raw}"')
}

// WindowFocusChangedEvent is the JSON payload for `window:focus_changed`.
pub struct WindowFocusChangedEvent {
pub:
	focused bool
}

// WindowScaleChangedEvent is the JSON payload for `window:scale_changed`.
pub struct WindowScaleChangedEvent {
pub:
	scale_factor f64
	width        int
	height       int
}

// WindowThemeChangedEvent is the JSON payload for `window:theme_changed`.
pub struct WindowThemeChangedEvent {
pub:
	theme string
}

// WindowDestroyedEvent is the JSON payload for `window:destroyed`.
pub struct WindowDestroyedEvent {
pub:
	window_id int
	label     string
}

// WindowCloseRequestedEvent is the JSON payload for `window:close_requested`.
pub struct WindowCloseRequestedEvent {
pub:
	request_id string
	window_id  int
	label      string
}

// WindowPolishHost is an optional sub-interface implemented by desktop WebView
// backends for custom title bars, theme control, taskbar/dock integration,
// and advanced window attributes (#262-#265).
pub interface WindowPolishHost {
	// start_dragging initiates a native window move drag.
	start_dragging() !
	// start_resize_dragging initiates a native window resize drag on `dir`.
	start_resize_dragging(dir ResizeDirection) !
	// set_title_bar_style updates the macOS title bar presentation style.
	set_title_bar_style(style TitleBarStyle) !
	// set_hidden_title hides or shows the native title text (macOS).
	set_hidden_title(hidden bool) !
	// set_traffic_light_position repositions macOS window control buttons.
	set_traffic_light_position(x f64, y f64) !
	// theme returns the resolved window color scheme (`light` or `dark`).
	theme() !WindowTheme
	// set_theme forces light/dark or reverts to system color scheme.
	set_theme(t WindowTheme) !
	// set_progress_bar updates taskbar or dock progress indicator state.
	set_progress_bar(state ProgressBarState) !
	// set_badge_count sets or clears the numeric dock/launcher badge.
	set_badge_count(count ?int) !
	// set_badge_label sets or clears the text dock badge label.
	set_badge_label(label ?string) !
	// set_overlay_icon sets or clears the Windows taskbar overlay icon.
	set_overlay_icon(icon ?WindowIcon) !
	// request_user_attention requests or cancels OS taskbar/dock attention.
	request_user_attention(kind AttentionType) !
	// set_skip_taskbar hides or shows the window in the OS taskbar.
	set_skip_taskbar(skip bool) !
	// set_effects applies or clears native backdrop/vibrancy effects.
	set_effects(cfg WindowEffectsConfig) !
	// set_content_protected toggles screen-capture exclusion.
	set_content_protected(enabled bool) !
	// set_background_color updates the native window and webview background color.
	set_background_color(color RgbaColor) !
	// set_cursor_icon sets the window cursor icon.
	set_cursor_icon(icon string) !
	// set_cursor_visible hides or shows the cursor over the window.
	set_cursor_visible(visible bool) !
	// set_cursor_position warps the cursor to `(x, y)` inside the window.
	set_cursor_position(x f64, y f64, logical bool) !
	// set_cursor_grab confines or releases the cursor within the window.
	set_cursor_grab(grab bool) !
	// set_ignore_cursor_events enables or disables click-through input passthrough.
	set_ignore_cursor_events(ignore bool) !
	// set_visible_on_all_workspaces pins or unpins the window across virtual desktops.
	set_visible_on_all_workspaces(visible bool) !
	// set_shadow toggles native OS window drop shadow.
	set_shadow(enabled bool) !
	// set_simple_fullscreen toggles macOS borderless simple fullscreen without a new Space.
	set_simple_fullscreen(enabled bool) !
}

// emit_window_focus_changed_event formats and emits `window:focus_changed`.
fn emit_window_focus_changed_event(ctx &BridgeContext, focused bool) {
	if ctx == unsafe { nil } || !ctx.enabled || ctx.native_closed || ctx.view == unsafe { nil }
		|| ctx.eval_script_fn == unsafe { nil } {
		return
	}
	payload := json2.encode(WindowFocusChangedEvent{
		focused: focused
	})
	script := bridge_emit_script(window_focus_changed_event, payload)
	ctx.eval_script_fn(ctx.view, script)
}

// emit_window_scale_changed_event formats and emits `window:scale_changed`.
fn emit_window_scale_changed_event(ctx &BridgeContext, scale f64, width int, height int) {
	if ctx == unsafe { nil } || !ctx.enabled || ctx.native_closed || ctx.view == unsafe { nil }
		|| ctx.eval_script_fn == unsafe { nil } {
		return
	}
	payload := json2.encode(WindowScaleChangedEvent{
		scale_factor: scale
		width:        width
		height:       height
	})
	script := bridge_emit_script(window_scale_changed_event, payload)
	ctx.eval_script_fn(ctx.view, script)
}

// emit_window_theme_changed_event formats and emits `window:theme_changed`.
fn emit_window_theme_changed_event(ctx &BridgeContext, theme WindowTheme) {
	if ctx == unsafe { nil } || !ctx.enabled || ctx.native_closed || ctx.view == unsafe { nil }
		|| ctx.eval_script_fn == unsafe { nil } {
		return
	}
	payload := json2.encode(WindowThemeChangedEvent{
		theme: theme.theme_name()
	})
	script := bridge_emit_script(window_theme_changed_event, payload)
	ctx.eval_script_fn(ctx.view, script)
}

// window_start_dragging initiates a native window drag on `view`.
pub fn window_start_dragging(view WebView) ! {
	if view is WindowPolishHost {
		view.start_dragging()!
		return
	}
	return unsupported_error('window start_dragging')
}

// window_start_resize_dragging initiates a native window resize drag on `view`.
pub fn window_start_resize_dragging(view WebView, dir ResizeDirection) ! {
	if view is WindowPolishHost {
		view.start_resize_dragging(dir)!
		return
	}
	return unsupported_error('window start_resize_dragging')
}

// window_theme returns the resolved theme (`light` or `dark`) of `view`.
pub fn window_theme(view WebView) !WindowTheme {
	if view is WindowPolishHost {
		return view.theme()
	}
	return unsupported_error('window theme')
}

// window_set_theme updates the window color scheme of `view`.
pub fn window_set_theme(view WebView, t WindowTheme) ! {
	if view is WindowPolishHost {
		view.set_theme(t)!
		return
	}
	return unsupported_error('window set_theme')
}
