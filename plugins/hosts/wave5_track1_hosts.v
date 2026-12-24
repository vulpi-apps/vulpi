// Host contracts for Wave 5 Track 1 (`#266`-`#269`):
//   - Zoom, User-Agent, initialization scripts, and background color (`#266`)
//   - Cookie access and clearing browsing data (`#267`)
//   - Page-initiated downloads and host-answered `window.open` (`#268`)
//   - Multiple positioned child webviews inside one host window (`#269`)
module hosts

// WebviewCookiePayload is the JSON-serializable HTTP cookie record shared
// between the runtime host and capability-gated IPC adapters (`#267`).
pub struct WebviewCookiePayload {
pub:
	// name is the cookie name.
	name string
	// value is the cookie value.
	value string
	// domain is the cookie domain.
	domain string
	// path is the cookie path prefix (default `'/'`).
	path string = '/'
	// http_only indicates whether the cookie is hidden from `document.cookie`.
	http_only bool
	// secure indicates whether the cookie is restricted to secure schemes.
	secure bool
	// same_site is `'strict'`, `'lax'`, or `'none'`.
	same_site string = 'lax'
	// expires is a Unix timestamp in seconds (`0` = session cookie).
	expires i64
}

// WebviewBoundsPayload defines a child webview's logical rectangle inside its host window (`#269`).
pub struct WebviewBoundsPayload {
pub:
	// x is the horizontal offset from the host window content left edge.
	x f64
	// y is the vertical offset from the host window content top edge.
	y f64
	// width is the child webview width in logical pixels.
	width f64
	// height is the child webview height in logical pixels.
	height f64
}

// WebviewAutoResizePayload configures how a child webview tracks host window resizes (`#269`).
pub struct WebviewAutoResizePayload {
pub:
	// proportional scales bounds proportionally to host window resize ratios.
	proportional bool
	// pin_left keeps the left inset constant (default true).
	pin_left bool = true
	// pin_top keeps the top inset constant (default true).
	pin_top bool = true
	// pin_right keeps the right inset constant.
	pin_right bool
	// pin_bottom keeps the bottom inset constant.
	pin_bottom bool
}

// ChildWebviewCreateInput carries normalized options for `webview.create_child` (`#269`).
pub struct ChildWebviewCreateInput {
pub:
	// host_window_id is the numeric id of the host window (0 = active/caller window).
	host_window_id int
	// host_label is the label of the host window (optional).
	host_label string
	// label is the unique child webview label.
	label string
	// url is the initial URL to load inside the child webview.
	url string
	// bounds is the initial position and size inside the host window.
	bounds WebviewBoundsPayload
	// auto_resize configures how bounds follow host window resizes.
	auto_resize WebviewAutoResizePayload
	// visible controls initial visibility (default true).
	visible bool = true
	// focused moves focus to the child webview on creation when true.
	focused bool
	// transparent requests a transparent background surface.
	transparent bool
	// has_background_color indicates whether `bg_r/g/b/a` were supplied.
	has_background_color bool
	// bg_r is the background red channel (`0..255`).
	bg_r u8
	// bg_g is the background green channel (`0..255`).
	bg_g u8
	// bg_b is the background blue channel (`0..255`).
	bg_b u8
	// bg_a is the background alpha channel (`0..255`).
	bg_a u8 = 255
	// user_agent optionally overrides the child webview User-Agent.
	user_agent string
	// zoom optionally sets initial zoom factor (`0` = default 1.0).
	zoom f64
	// zoom_hotkeys_enabled enables zoom shortcuts (default true).
	zoom_hotkeys_enabled bool = true
	// incognito isolates cookies and storage in an ephemeral session.
	incognito bool
	// data_directory optionally overrides persistent storage directory.
	data_directory string
	// data_store_identifier optionally selects an isolated profile store.
	data_store_identifier string
	// proxy_url optionally routes child webview traffic through a proxy.
	proxy_url string
}

// ChildWebviewSummaryPayload describes an open child webview (`#269`).
pub struct ChildWebviewSummaryPayload {
pub:
	// label is the unique child webview label.
	label string
	// host_window_id is the numeric id of the containing host window.
	host_window_id int
	// host_label is the label of the containing host window.
	host_label string
	// url is the child webview's current or initial URL.
	url string
	// bounds is the child webview's current logical rectangle inside its host window.
	bounds WebviewBoundsPayload
	// auto_resize is the child webview's resize tracking configuration.
	auto_resize WebviewAutoResizePayload
	// visible reports whether the child webview is currently visible.
	visible bool
	// focused reports whether the child webview currently holds focus.
	focused bool
}

// Wave5WebviewHost is an optional sub-interface implemented by runtime hosts
// (`runtime.WebviewBackend`) for Wave 5 Track 1 advanced WebView features (`#266`-`#269`).
pub interface Wave5WebviewHost {
mut:
	// set_webview_zoom sets the page zoom scale factor on `window_id`.
	set_webview_zoom(window_id int, factor f64) !
	// webview_zoom returns the current page zoom scale factor on `window_id`.
	webview_zoom(window_id int) !f64
	// set_webview_background_color updates the native webview background RGBA color.
	set_webview_background_color(window_id int, r u8, g u8, b u8, a u8) !
	// set_webview_user_agent updates the custom User-Agent string on `window_id`.
	set_webview_user_agent(window_id int, user_agent string) !
	// add_webview_init_script adds a post-bridge initialization script on `window_id`.
	add_webview_init_script(window_id int, script string, for_all_frames bool) !
	// webview_cookies returns all cookies in `window_id`'s cookie store.
	webview_cookies(window_id int) ![]WebviewCookiePayload
	// webview_cookies_for_url returns cookies matching `url` in `window_id`'s cookie store.
	webview_cookies_for_url(window_id int, url string) ![]WebviewCookiePayload
	// webview_set_cookie adds or updates `cookie` in `window_id`'s cookie store.
	webview_set_cookie(window_id int, cookie WebviewCookiePayload) !
	// webview_delete_cookie deletes `cookie` from `window_id`'s cookie store.
	webview_delete_cookie(window_id int, cookie WebviewCookiePayload) !
	// webview_clear_browsing_data clears cookies, cache, localStorage, and IndexedDB.
	webview_clear_browsing_data(window_id int) !
	// set_webview_download_handler enables or disables page download interception on `window_id`.
	set_webview_download_handler(window_id int, enabled bool, timeout_ms int) !
	// respond_webview_download settles a pending `webview:download_requested` handshake.
	respond_webview_download(window_id int, request_id string, allow bool, destination string) !
	// set_webview_new_window_handler enables or disables page `window.open` interception on `window_id`.
	set_webview_new_window_handler(window_id int, enabled bool, timeout_ms int) !
	// respond_webview_new_window settles a pending `webview:new_window_requested` handshake.
	respond_webview_new_window(window_id int, request_id string, action string, label string, title string, width int, height int) !
	// create_child_webview embeds a positioned child webview inside a host window.
	create_child_webview(caller_window string, inp ChildWebviewCreateInput) !ChildWebviewSummaryPayload
	// list_child_webviews lists open child webviews (all or filtered by `host_window_id`).
	list_child_webviews(host_window_id int) ![]ChildWebviewSummaryPayload
	// set_child_webview_bounds updates a child webview's logical bounds.
	set_child_webview_bounds(label string, bounds WebviewBoundsPayload) !
	// set_child_webview_auto_resize updates a child webview's resize tracking configuration.
	set_child_webview_auto_resize(label string, ar WebviewAutoResizePayload) !
	// focus_child_webview moves focus to `label` (or back to the primary view on `host_window_id` when empty).
	focus_child_webview(host_window_id int, label string) !
	// set_child_webview_visible shows or hides a child webview.
	set_child_webview_visible(label string, visible bool) !
	// navigate_child_webview loads `url` inside a child webview.
	navigate_child_webview(label string, url string) !
	// close_child_webview closes one child webview leaving the host window and siblings running.
	close_child_webview(label string) !
}

// Wave5Track1Binder is implemented by adapter sets to receive a `Wave5WebviewHost`
// binding without cyclic imports into `vulpi.webview`.
pub interface Wave5Track1Binder {
	// set_wave5_webview_host attaches a runtime `Wave5WebviewHost`.
	set_wave5_webview_host(host Wave5WebviewHost)
}
