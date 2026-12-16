// Module vulpi.window provides pure window logic for Vulpi.
//
// It models window configuration and the window state machine with no
// FFI and no native handle. A native backend (see vulpi.runtime) is
// expected to mirror these transitions on a real window.
module window

// StatusBarStyle selects the mobile status bar foreground icon/text contrast.
pub enum StatusBarStyle {
	auto
	light
	dark
}

// StatusBarConfig configures mobile status bar theming and edge-to-edge overlay mode.
pub struct StatusBarConfig {
pub:
	// style selects `auto`, `light`, or `dark` status bar content contrast.
	style StatusBarStyle = .auto
	// background_color sets an optional `#RRGGBB` or `#RRGGBBAA` hex color.
	background_color string
	// overlay renders WebView content edge-to-edge behind system bars when true.
	overlay bool
	// visible controls whether the status bar is shown (default true).
	visible bool = true
}

// parse_status_bar_style parses `'auto'`, `'light'`, or `'dark'` (empty -> `.auto`).
pub fn parse_status_bar_style(raw string) !StatusBarStyle {
	match raw.trim_space().to_lower() {
		'', 'auto' { return .auto }
		'light' { return .light }
		'dark' { return .dark }
		else {
			return error('vulpi.window: invalid status_bar style "${raw}" (want auto, light, or dark)')
		}
	}
}

// validate_status_bar_config validates `cfg.background_color` (`#RRGGBB` or `#RRGGBBAA` when non-empty).
pub fn validate_status_bar_config(cfg StatusBarConfig) ! {
	bg := cfg.background_color.trim_space()
	if bg == '' {
		return
	}
	if !bg.starts_with('#') || (bg.len != 7 && bg.len != 9) {
		return error('vulpi.window: status_bar background_color "${cfg.background_color}" must be #RRGGBB or #RRGGBBAA')
	}
	for ch in bg[1..] {
		is_hex := (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`) || (ch >= `A` && ch <= `F`)
		if !is_hex {
			return error('vulpi.window: status_bar background_color "${cfg.background_color}" contains non-hex characters')
		}
	}
}

// WindowState identifies the state of a window in its lifecycle.
pub enum WindowState {
	created
	shown
	hidden
	closed
}

// WindowConfig describes a window before it is created.
pub struct WindowConfig {
pub:
	// title is the window title; it must not be empty.
	title string = 'Untitled'
	// width is the window width in pixels; it must be positive.
	width int = 800
	// height is the window height in pixels; it must be positive.
	height int = 600
	// resizable reports whether the user may resize the window.
	resizable bool = true
	// frameless requests a borderless window without OS chrome.
	frameless bool
	// transparent requests a transparent window surface where supported.
	transparent bool
	// always_on_top keeps the window above standard windows.
	always_on_top bool
	// fullscreen opens the window in fullscreen mode.
	fullscreen bool
	// custom_titlebar indicates the frontend renders its own titlebar.
	custom_titlebar bool
	// parent_id optionally links this window to a modal parent window id.
	parent_id int
}

// validate returns an error when the configuration is unusable.
pub fn (c WindowConfig) validate() ! {
	if c.title.len == 0 {
		return error('vulpi.window: title must not be empty')
	}
	if c.width <= 0 {
		return error('vulpi.window: width must be positive, got ${c.width}')
	}
	if c.height <= 0 {
		return error('vulpi.window: height must be positive, got ${c.height}')
	}
	if c.parent_id < 0 {
		return error('vulpi.window: parent_id must be non-negative, got ${c.parent_id}')
	}
}

// Window is a pure-logic window. Its state changes only through the
// transition methods `show`, `hide`, and `close`; `.closed` is terminal.
pub struct Window {
pub mut:
	// config is the configuration the window was created with. Its
	// width and height change through `resize`.
	config WindowConfig
	// state is the current state of the window.
	state WindowState = .created
	// minimized reports whether the window is minimized.
	minimized bool
	// maximized reports whether the window is maximized.
	maximized bool
	// focused reports whether the window currently has focus.
	focused bool
	// fullscreen reports whether the window is in fullscreen mode.
	fullscreen bool
	// always_on_top reports whether the window is pinned above others.
	always_on_top bool
	// status_bar holds the current mobile status bar configuration.
	status_bar StatusBarConfig
}

// new_window creates a window in the `.created` state from `config`.
// It returns an error when `config` is invalid; see `validate`.
pub fn new_window(config WindowConfig) !Window {
	config.validate()!
	return Window{
		config:        config
		state:         .created
		fullscreen:    config.fullscreen
		always_on_top: config.always_on_top
	}
}

// is_visible reports whether the window is in the `.shown` state.
pub fn (w Window) is_visible() bool {
	return w.state == .shown
}

// is_closed reports whether the window is in the terminal `.closed` state.
pub fn (w Window) is_closed() bool {
	return w.state == .closed
}

// show moves `.created` or `.hidden` to `.shown`. It returns an error
// when the window is already shown or is closed.
pub fn (mut w Window) show() ! {
	match w.state {
		.created, .hidden { w.state = .shown }
		.shown { return error('vulpi.window: show from shown is invalid') }
		.closed { return error('vulpi.window: show from closed is invalid') }
	}
}

// hide moves `.shown` to `.hidden`. It returns an error from any other
// state.
pub fn (mut w Window) hide() ! {
	match w.state {
		.shown { w.state = .hidden }
		.created { return error('vulpi.window: hide from created is invalid') }
		.hidden { return error('vulpi.window: hide from hidden is invalid') }
		.closed { return error('vulpi.window: hide from closed is invalid') }
	}
}

// close moves any non-closed state to the terminal `.closed` state.
// It returns an error when the window is already closed.
pub fn (mut w Window) close() ! {
	if w.state == .closed {
		return error('vulpi.window: close from closed is invalid')
	}
	w.state = .closed
}

// resize changes the window size. It returns an error when either
// dimension is not positive, when the window is not resizable, or when
// the window is closed.
pub fn (mut w Window) resize(width int, height int) ! {
	if w.state == .closed {
		return error('vulpi.window: resize from closed is invalid')
	}
	if !w.config.resizable {
		return error('vulpi.window: window is not resizable')
	}
	if width <= 0 {
		return error('vulpi.window: width must be positive, got ${width}')
	}
	if height <= 0 {
		return error('vulpi.window: height must be positive, got ${height}')
	}
	w.config = WindowConfig{
		...w.config
		width:  width
		height: height
	}
}

// set_title changes the window title. It returns an error when the
// title is empty or the window is closed.
pub fn (mut w Window) set_title(title string) ! {
	if w.state == .closed {
		return error('vulpi.window: set_title from closed is invalid')
	}
	if title.len == 0 {
		return error('vulpi.window: title must not be empty')
	}
	w.config = WindowConfig{
		...w.config
		title: title
	}
}

// minimize marks a non-closed window as minimized and unfocused.
pub fn (mut w Window) minimize() ! {
	if w.state == .closed {
		return error('vulpi.window: minimize from closed is invalid')
	}
	w.minimized = true
	w.maximized = false
	w.focused = false
}

// maximize marks a non-closed window as maximized.
pub fn (mut w Window) maximize() ! {
	if w.state == .closed {
		return error('vulpi.window: maximize from closed is invalid')
	}
	w.maximized = true
	w.minimized = false
}

// restore clears minimized and maximized flags on a non-closed window.
pub fn (mut w Window) restore() ! {
	if w.state == .closed {
		return error('vulpi.window: restore from closed is invalid')
	}
	w.minimized = false
	w.maximized = false
}

// focus marks a non-closed window as focused and restores it if minimized.
pub fn (mut w Window) focus() ! {
	if w.state == .closed {
		return error('vulpi.window: focus from closed is invalid')
	}
	w.minimized = false
	w.focused = true
}

// set_fullscreen toggles fullscreen state on a non-closed window.
pub fn (mut w Window) set_fullscreen(enabled bool) ! {
	if w.state == .closed {
		return error('vulpi.window: set_fullscreen from closed is invalid')
	}
	w.fullscreen = enabled
}

// set_always_on_top toggles always-on-top pinning on a non-closed window.
pub fn (mut w Window) set_always_on_top(enabled bool) ! {
	if w.state == .closed {
		return error('vulpi.window: set_always_on_top from closed is invalid')
	}
	w.always_on_top = enabled
}

// set_status_bar updates mobile status bar styling, background color, and overlay state.
pub fn (mut w Window) set_status_bar(cfg StatusBarConfig) ! {
	if w.state == .closed {
		return error('vulpi.window: set_status_bar from closed is invalid')
	}
	validate_status_bar_config(cfg)!
	w.status_bar = cfg
}
