// Native, opt-in system tray integration for an existing system webview.
module webview

import sync

const max_tray_menu_items = 64

// TrayMenuItemKind classifies an entry in a native system tray menu.
pub enum TrayMenuItemKind {
	// action is a clickable menu entry that dispatches its id to on_action.
	action
	// separator draws a visual divider between menu sections.
	separator
	// label displays read-only status information (non-clickable).
	label
}

// TrayMenuItem describes one item in the native system tray menu.
pub struct TrayMenuItem {
pub:
	id      string
	label   string
	kind    TrayMenuItemKind = .action
	enabled bool             = true
}

// TrayActionFn handles clicks on enabled action items in the native tray menu.
pub type TrayActionFn = fn (id string)

// TrayConfig configures the native status icon. It does not grant any
// capability to web content. Only the native application can opt in.
// It can be supplied as trailing arguments or an explicit TrayConfig.
@[params]
pub struct TrayConfig {
pub:
	// id identifies the tray item (used as StatusNotifierItem Id on Linux).
	id string = 'vulpi'
	// icon_name selects a GTK theme icon, macOS symbol/image, or Windows
	// stock icon. The default selects an application icon on every OS.
	icon_name string = 'application-x-executable'
	// icon_png provides optional PNG bytes for a custom app tray icon.
	// When present, native backends decode it directly and fall back to icon_name.
	icon_png []u8
	// tooltip describes the application when hovering over the icon.
	tooltip string = 'Vulpi'
	// menu overrides the default Show/Quit menu with custom status and action rows.
	menu []TrayMenuItem
	// on_action receives the clicked TrayMenuItem.id when custom menu actions fire.
	on_action TrayActionFn = unsafe { nil }
	// close_to_tray hides the window to the tray on close when a tray host is active.
	close_to_tray bool = true
}

@[heap]
struct TrayCallbackBox {
mut:
	mu sync.Mutex
	cb TrayActionFn = unsafe { nil }
}

fn (mut box TrayCallbackBox) set(cb TrayActionFn) {
	box.mu.lock()
	box.cb = cb
	box.mu.unlock()
}

fn (mut box TrayCallbackBox) clear() {
	box.mu.lock()
	box.cb = unsafe { nil }
	box.mu.unlock()
}

fn (mut box TrayCallbackBox) invoke(id string) {
	box.mu.lock()
	cb := box.cb
	box.mu.unlock()
	if cb != unsafe { nil } {
		cb(id)
	}
}

fn vulpi_tray_action_trampoline(id_ptr &char, ctx voidptr) {
	if ctx == unsafe { nil } || id_ptr == unsafe { nil } {
		return
	}
	id := unsafe { cstring_to_vstring(id_ptr) }
	mut box := unsafe { &TrayCallbackBox(ctx) }
	box.invoke(id)
}

// validate_tray_menu rejects malformed menu items before passing them to native APIs.
pub fn validate_tray_menu(items []TrayMenuItem) ! {
	if items.len > max_tray_menu_items {
		return InvalidConfigError{
			message: 'webview: tray menu supports at most ${max_tray_menu_items} items'
		}
	}
	for item in items {
		if item.id.contains('\x00') || item.label.contains('\x00') {
			return InvalidConfigError{
				message: 'webview: tray menu item cannot contain NUL bytes'
			}
		}
		match item.kind {
			.separator {}
			.label {
				if item.label.trim_space() == '' {
					return InvalidConfigError{
						message: 'webview: tray label item requires non-empty label text'
					}
				}
			}
			.action {
				if item.id.trim_space() == '' || item.label.trim_space() == '' {
					return InvalidConfigError{
						message: 'webview: tray action item requires non-empty id and label'
					}
				}
			}
		}
	}
}

// validate rejects empty icon names, bad tooltips, bad ids, and NUL bytes before calling native APIs.
pub fn (cfg TrayConfig) validate() ! {
	if cfg.id.trim_space() == '' || cfg.id.contains('\x00') || cfg.id.contains('/')
		|| cfg.id.contains('\\') {
		return InvalidConfigError{
			message: 'webview: tray requires a non-empty id without path separators or NUL bytes'
		}
	}
	if cfg.icon_name.trim_space() == '' || cfg.icon_name.contains('\x00')
		|| cfg.icon_name.contains('/') || cfg.icon_name.contains('\\') {
		return InvalidConfigError{
			message: 'webview: tray requires a non-empty icon name, not a path'
		}
	}
	if cfg.tooltip.trim_space() == '' || cfg.tooltip.contains('\x00') {
		return InvalidConfigError{
			message: 'webview: tray requires a non-empty tooltip without NUL bytes'
		}
	}
	if cfg.menu.len > 0 {
		validate_tray_menu(cfg.menu)!
	}
}

fn to_c_tray_items(items []TrayMenuItem) []C.VulpiTrayMenuItem {
	mut out := []C.VulpiTrayMenuItem{cap: items.len}
	for item in items {
		kind_code := match item.kind {
			.action { i32(0) }
			.separator { i32(1) }
			.label { i32(2) }
		}
		out << C.VulpiTrayMenuItem{
			id:      item.id.str
			label:   item.label.str
			kind:    kind_code
			enabled: if item.enabled { i32(1) } else { i32(0) }
		}
	}
	return out
}

// run_with_tray runs an existing webview with an opt-in native tray,
// blocking on the main thread until Quit or normal window close.
// Use `run_with_tray(mut view, tooltip: 'My app')` or pass a TrayConfig.
// Closing hides the window only when close_to_tray is true and a usable tray is available.
// Show restores the window; Quit closes the view. On Linux a missing
// tray host falls back to normal close. On successful return the view
// is closed; on setup failure it remains owned by the caller.
// Unknown backends return UnsupportedError.
pub fn run_with_tray(mut view WebView, cfg TrayConfig) ! {
	cfg.validate()!
	$if linux {
		if mut view is LinuxWebView {
			view.run_tray(cfg)!
			return
		}
	} $else $if darwin {
		if mut view is DarwinWebView {
			view.run_tray(cfg)!
			return
		}
	} $else $if windows {
		if mut view is WindowsWebView {
			view.run_tray(cfg)!
			return
		}
	}
	return UnsupportedError{
		message: 'webview: system tray requires a supported desktop backend'
	}
}

// tray_is_active reports whether a native system tray loop is currently running.
pub fn tray_is_active() bool {
	$if linux {
		return unsafe { C.vulpi_linux_tray_is_active() != 0 }
	} $else $if darwin {
		return unsafe { C.vulpi_darwin_tray_is_active() != 0 }
	} $else $if windows {
		return unsafe { C.vulpi_wv2_tray_is_active() != 0 }
	} $else {
		return false
	}
}

// tray_set_menu dynamically updates the active tray menu from any thread.
// It is a safe no-op when no tray loop is active.
pub fn tray_set_menu(items []TrayMenuItem) ! {
	validate_tray_menu(items)!
	c_items := to_c_tray_items(items)
	ptr := if c_items.len > 0 { voidptr(c_items.data) } else { unsafe { nil } }
	$if linux {
		unsafe { C.vulpi_linux_tray_update_menu(ptr, i32(c_items.len)) }
	} $else $if darwin {
		unsafe { C.vulpi_darwin_tray_update_menu(ptr, i32(c_items.len)) }
	} $else $if windows {
		unsafe { C.vulpi_wv2_tray_update_menu(ptr, i32(c_items.len)) }
	}
}

// tray_set_tooltip updates the active tray hover tooltip from any thread.
// It is a safe no-op when no tray loop is active.
pub fn tray_set_tooltip(tooltip string) ! {
	if tooltip.trim_space() == '' || tooltip.contains('\x00') {
		return InvalidConfigError{
			message: 'webview: tray requires a non-empty tooltip without NUL bytes'
		}
	}
	$if linux {
		unsafe { C.vulpi_linux_tray_update_tooltip(tooltip.str) }
	} $else $if darwin {
		unsafe { C.vulpi_darwin_tray_update_tooltip(tooltip.str) }
	} $else $if windows {
		unsafe { C.vulpi_wv2_tray_update_tooltip(tooltip.str) }
	}
}

// tray_set_close_to_tray updates whether closing the window hides to the tray or quits.
pub fn tray_set_close_to_tray(enabled bool) {
	flag := if enabled { i32(1) } else { i32(0) }
	$if linux {
		unsafe { C.vulpi_linux_tray_set_close_to_tray(flag) }
	} $else $if darwin {
		unsafe { C.vulpi_darwin_tray_set_close_to_tray(flag) }
	} $else $if windows {
		unsafe { C.vulpi_wv2_tray_set_close_to_tray(flag) }
	}
}

// tray_show_window restores and focuses the tray-managed window from any thread.
pub fn tray_show_window() {
	$if linux {
		unsafe { C.vulpi_linux_tray_show() }
	} $else $if darwin {
		unsafe { C.vulpi_darwin_tray_show() }
	} $else $if windows {
		unsafe { C.vulpi_wv2_tray_show() }
	}
}

// tray_hide_window hides the tray-managed window when a tray host is available.
pub fn tray_hide_window() {
	$if linux {
		unsafe { C.vulpi_linux_tray_hide() }
	} $else $if darwin {
		unsafe { C.vulpi_darwin_tray_hide() }
	} $else $if windows {
		unsafe { C.vulpi_wv2_tray_hide() }
	}
}

// tray_toggle_window toggles visibility of the tray-managed window from any thread.
pub fn tray_toggle_window() {
	$if linux {
		unsafe { C.vulpi_linux_tray_toggle() }
	} $else $if darwin {
		unsafe { C.vulpi_darwin_tray_toggle() }
	} $else $if windows {
		unsafe { C.vulpi_wv2_tray_toggle() }
	}
}

// tray_quit terminates the active tray event loop cleanly from any thread.
pub fn tray_quit() {
	$if linux {
		unsafe { C.vulpi_linux_tray_quit() }
	} $else $if darwin {
		unsafe { C.vulpi_darwin_tray_quit() }
	} $else $if windows {
		unsafe { C.vulpi_wv2_tray_quit() }
	}
}
