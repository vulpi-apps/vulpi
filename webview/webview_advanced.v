// Advanced WebView features for Wave 5 Track 1 (#266-#269):
//   - Zoom, zoom hotkeys, custom User-Agent, initialization scripts (bridge-safe),
//     incognito/ephemeral sessions, separate profile directories/dataStoreIdentifier,
//     network proxy configuration, and background color (#266)
//   - Asynchronous cookie access and clearing browsing data (#267)
//   - Page-initiated download interception (filename sanitization, non-overwriting
//     destinations, progress/finished events, deny-by-default for untrusted origins)
//     and host-answered window.open managed popup windows (#268)
//   - Multiple positioned child webviews in one host window with auto-resize,
//     focus switching, independent closing, and per-view capabilities (#269)
//
// Minimum engine versions for advanced webview features:
//   - Zoom & zoom hotkeys: WebKitGTK 2.0 (4.1), macOS WKWebView 11.0 (pageZoom), WebView2 1.0
//   - Custom User-Agent: WebKitGTK 2.0 (4.1), macOS WKWebView 10.11, WebView2 1.0 (Settings2)
//   - Init scripts: WebKitGTK 2.6 (4.1), macOS WKWebView 10.10, WebView2 1.0
//   - Incognito/ephemeral session: WebKitGTK 2.16 (4.1), macOS WKWebView 10.11, WebView2 1.0.1210.39 (Env10)
//   - Separate profile/dataStoreIdentifier: WebKitGTK 2.10 (4.1), macOS WKWebView 14.0 (dataStoreForIdentifier), WebView2 1.0.1210.39
//   - Network proxy: WebKitGTK 2.32 (4.1), macOS WKWebView 14.0 (proxyConfigurations), WebView2 1.0 (--proxy-server)
//   - Background color: WebKitGTK 2.8 (4.1), macOS WKWebView 10.12, WebView2 1.0.774.44 (Controller2)
//   - Cookie manager & clear browsing data: WebKitGTK 2.16/2.42 (4.1), macOS WKWebView 10.13, WebView2 1.0.1245.22 (Profile2)
//   - Downloads: WebKitGTK 2.0 (4.1), macOS WKWebView 11.3 (WKDownloadDelegate), WebView2 1.0.902.49 (CoreWebView2_4)
//   - Multi-webview in one window: GTK 3 GtkOverlay + WebKitGTK 4.1, macOS AppKit subviews + WKWebView, Win32 HWND + WebView2
module webview

import math
import net.urllib
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import x.json2

// min_zoom_factor is the minimum permitted webview zoom scale (10%).
pub const min_zoom_factor = 0.1

// max_zoom_factor is the maximum permitted webview zoom scale (1000%).
pub const max_zoom_factor = 10.0

// default_zoom_factor is the default 100% zoom scale.
pub const default_zoom_factor = 1.0

// webview_download_requested_event is emitted when a page starts a download and
// a download listener is enabled.
pub const webview_download_requested_event = 'webview:download_requested'

// webview_download_progress_event is emitted as download bytes arrive.
pub const webview_download_progress_event = 'webview:download_progress'

// webview_download_finished_event is emitted when a download completes, fails, or is cancelled.
pub const webview_download_finished_event = 'webview:download_finished'

// webview_new_window_requested_event is emitted when `window.open` / `target=_blank`
// fires and a page new-window handler is enabled.
pub const webview_new_window_requested_event = 'webview:new_window_requested'

// FeatureMinEngineVersion documents the minimum desktop engine versions required
// for each advanced WebView feature (#266-#269).
pub struct FeatureMinEngineVersion {
pub:
	// feature is the short feature identifier.
	feature string
	// linux is the minimum WebKitGTK 4.1 version.
	linux string
	// darwin is the minimum macOS / WKWebView version.
	darwin string
	// windows is the minimum WebView2 Runtime / SDK version.
	windows string
}

// webview_advanced_min_engine_versions returns the documented minimum desktop
// engine versions for every Wave 5 Track 1 WebView capability (#266-#269).
pub fn webview_advanced_min_engine_versions() []FeatureMinEngineVersion {
	return [
		FeatureMinEngineVersion{
			feature: 'zoom'
			linux:   'WebKitGTK 2.0 (4.1)'
			darwin:  'macOS 11.0 (WKWebView.pageZoom)'
			windows: 'WebView2 1.0 (ICoreWebView2Controller.put_ZoomFactor)'
		},
		FeatureMinEngineVersion{
			feature: 'zoom_hotkeys'
			linux:   'GTK 3 + WebKitGTK 2.0 (4.1)'
			darwin:  'macOS 11.0 (WKWebView)'
			windows: 'WebView2 1.0 (ICoreWebView2Settings.put_IsZoomControlEnabled)'
		},
		FeatureMinEngineVersion{
			feature: 'user_agent'
			linux:   'WebKitGTK 2.0 (4.1)'
			darwin:  'macOS 10.11 (WKWebView.customUserAgent)'
			windows: 'WebView2 1.0 (ICoreWebView2Settings2.put_UserAgent)'
		},
		FeatureMinEngineVersion{
			feature: 'initialization_scripts'
			linux:   'WebKitGTK 2.6 (4.1)'
			darwin:  'macOS 10.10 (WKUserScript)'
			windows: 'WebView2 1.0 (AddScriptToExecuteOnDocumentCreated)'
		},
		FeatureMinEngineVersion{
			feature: 'incognito'
			linux:   'WebKitGTK 2.16 (4.1)'
			darwin:  'macOS 10.11 (WKWebsiteDataStore.nonPersistentDataStore)'
			windows: 'WebView2 1.0.1210.39 (ICoreWebView2ControllerOptions.IsInPrivateModeEnabled)'
		},
		FeatureMinEngineVersion{
			feature: 'data_directory'
			linux:   'WebKitGTK 2.10 (4.1)'
			darwin:  'macOS 14.0 (WKWebsiteDataStore.dataStoreForIdentifier:)'
			windows: 'WebView2 1.0.1210.39 (UserDataFolder + ProfileName)'
		},
		FeatureMinEngineVersion{
			feature: 'proxy_url'
			linux:   'WebKitGTK 2.32 (4.1)'
			darwin:  'macOS 14.0 (WKWebsiteDataStore.proxyConfigurations)'
			windows: 'WebView2 1.0 (--proxy-server)'
		},
		FeatureMinEngineVersion{
			feature: 'background_color'
			linux:   'WebKitGTK 2.8 (4.1)'
			darwin:  'macOS 10.12 (NSWindow/WKWebView)'
			windows: 'WebView2 1.0.774.44 (ICoreWebView2Controller2.put_DefaultBackgroundColor)'
		},
		FeatureMinEngineVersion{
			feature: 'cookies_and_browsing_data'
			linux:   'WebKitGTK 2.16 / 2.42 (4.1)'
			darwin:  'macOS 10.13 (WKHTTPCookieStore / WKWebsiteDataStore)'
			windows: 'WebView2 1.0.1245.22 (ICoreWebView2CookieManager / ICoreWebView2Profile2)'
		},
		FeatureMinEngineVersion{
			feature: 'downloads'
			linux:   'WebKitGTK 2.0 (4.1)'
			darwin:  'macOS 11.3 (WKDownloadDelegate)'
			windows: 'WebView2 1.0.902.49 (ICoreWebView2_4.add_DownloadStarting)'
		},
		FeatureMinEngineVersion{
			feature: 'multi_webview'
			linux:   'GTK 3 GtkOverlay + WebKitGTK 4.1'
			darwin:  'macOS 10.11 (NSView subviews + WKWebView)'
			windows: 'WebView2 1.0 (multiple ICoreWebView2Controller on HWND)'
		},
	]
}

// InitScript describes a JavaScript snippet executed at document start on every
// navigation, strictly after Vulpi's frozen `window.__vulpi__` bridge is installed.
pub struct InitScript {
pub:
	// script is the UTF-8 JavaScript source to execute.
	script string
	// for_all_frames injects the script into child iframes in addition to the top frame when true.
	for_all_frames bool
}

// validate_zoom_factor validates that `factor` is finite and in `[min_zoom_factor, max_zoom_factor]`.
pub fn validate_zoom_factor(factor f64) !f64 {
	if math.is_nan(factor) || math.is_inf(factor, 0) {
		return InvalidConfigError{
			message: 'webview: zoom factor must be a finite number'
		}
	}
	if factor < min_zoom_factor || factor > max_zoom_factor {
		return InvalidConfigError{
			message: 'webview: zoom factor ${factor} out of range (${min_zoom_factor}..${max_zoom_factor})'
		}
	}
	return factor
}

// validate_user_agent ensures a custom User-Agent contains no NUL, CR, or LF bytes.
pub fn validate_user_agent(ua string) !string {
	if ua.contains('\0') || ua.contains('\r') || ua.contains('\n') {
		return InvalidConfigError{
			message: 'webview: user_agent must not contain NUL, CR, or LF characters'
		}
	}
	if ua.len > 4096 {
		return InvalidConfigError{
			message: 'webview: user_agent exceeds 4096 bytes'
		}
	}
	return ua
}

// validate_proxy_url validates an optional proxy URL (`http://`, `https://`,
// `socks4://`, `socks5://`, or `socks5h://`) and rejects whitespace, quotes,
// or control characters that could break native flags or URI parsing.
pub fn validate_proxy_url(proxy string) !string {
	trimmed := proxy.trim_space()
	if trimmed == '' {
		return ''
	}
	if trimmed.len > 2048 {
		return InvalidConfigError{
			message: 'webview: proxy_url exceeds 2048 bytes'
		}
	}
	for ch in trimmed {
		if ch <= 0x20 || ch == 0x7f || ch == `"` || ch == `'` || ch == `;` {
			return InvalidConfigError{
				message: 'webview: proxy_url contains disallowed whitespace, quote, or control character'
			}
		}
	}
	parsed := urllib.parse(trimmed) or {
		return InvalidConfigError{
			message: 'webview: invalid proxy_url "${trimmed}": ${err.msg()}'
		}
	}
	scheme := parsed.scheme.to_lower()
	if scheme !in ['http', 'https', 'socks4', 'socks5', 'socks5h'] {
		return InvalidConfigError{
			message: 'webview: proxy_url scheme "${parsed.scheme}" not supported (want http, https, socks4, socks5, or socks5h)'
		}
	}
	if parsed.hostname().trim_space() == '' {
		return InvalidConfigError{
			message: 'webview: proxy_url "${trimmed}" must include a host'
		}
	}
	return trimmed
}

// validate_data_store_identifier checks that a profile/data-store identifier
// contains only safe characters and no NUL bytes or path separators.
pub fn validate_data_store_identifier(id string) !string {
	trimmed := id.trim_space()
	if trimmed == '' {
		return ''
	}
	if trimmed.len > 128 {
		return InvalidConfigError{
			message: 'webview: data_store_identifier exceeds 128 bytes'
		}
	}
	if trimmed.contains('\0') || trimmed.contains('/') || trimmed.contains('\\')
		|| trimmed.contains('..') {
		return InvalidConfigError{
			message: 'webview: data_store_identifier must not contain NUL, path separators, or ".."'
		}
	}
	return trimmed
}

// validate_init_script checks that an initialization script is non-empty and NUL-free.
pub fn validate_init_script(s InitScript) ! {
	if s.script.contains('\0') {
		return InvalidConfigError{
			message: 'webview: initialization script must not contain NUL bytes'
		}
	}
	if s.script.trim_space() == '' {
		return InvalidConfigError{
			message: 'webview: initialization script must not be empty'
		}
	}
}

// wrap_init_script_for_frame prepares an initialization script so that:
//   - it executes in an isolated closure (errors or `var` declarations do not
//     corrupt global scope or block subsequent scripts),
//   - when `engine_filters_top_frame` is false (such as WebView2
//     `AddScriptToExecuteOnDocumentCreated`, which runs in all frames) and
//     `s.for_all_frames` is false, it skips child frames with `window !== window.top`.
pub fn wrap_init_script_for_frame(s InitScript, engine_filters_top_frame bool) string {
	if !s.for_all_frames && !engine_filters_top_frame {
		return '(function(){\n"use strict";\nif (window !== window.top) { return; }\n${s.script}\n})();'
	}
	return '(function(){\n${s.script}\n})();'
}

// effective_data_directory returns the resolved persistent data directory for `cfg`
// (empty when `cfg.incognito` is true so ephemeral sessions never write to disk).
pub fn effective_data_directory(cfg Config) string {
	if cfg.incognito {
		return ''
	}
	base := if cfg.data_directory.trim_space() != '' {
		cfg.data_directory.trim_space()
	} else if cfg.data_dir.trim_space() != '' {
		cfg.data_dir.trim_space()
	} else {
		cfg.user_data_folder.trim_space()
	}
	if cfg.data_store_identifier.trim_space() != '' && base != '' {
		return os.join_path(base, cfg.data_store_identifier.trim_space())
	}
	return base
}

// WebviewAdvancedHost is an optional sub-interface implemented by desktop
// backends for runtime zoom, zoom hotkeys, User-Agent, and init script control (#266).
pub interface WebviewAdvancedHost {
	// set_zoom sets the webview page zoom scale factor (`min_zoom_factor..max_zoom_factor`).
	set_zoom(factor f64) !
	// zoom returns the current webview page zoom scale factor.
	zoom() !f64
	// set_zoom_hotkeys_enabled toggles Ctrl/Cmd +/-/0 zoom shortcuts.
	set_zoom_hotkeys_enabled(enabled bool) !
	// set_user_agent updates the webview custom User-Agent for subsequent requests.
	set_user_agent(user_agent string) !
	// add_initialization_script registers a script to run after the bridge on future navigations.
	add_initialization_script(script InitScript) !
}

// --- #267: Cookies & Browsing Data ---

// WebviewCookie represents an HTTP cookie in the native webview cookie jar,
// including HttpOnly cookies accessible to V host code.
pub struct WebviewCookie {
pub:
	// name is the cookie name.
	name string
	// value is the cookie value.
	value string
	// domain is the cookie host or domain (leading `.` matches subdomains).
	domain string
	// path is the URL path prefix (defaults to `'/'`).
	path string = '/'
	// http_only marks cookies hidden from `document.cookie`.
	http_only bool
	// secure restricts the cookie to HTTPS / secure schemes.
	secure bool
	// same_site is `'strict'`, `'lax'`, or `'none'` (default `'lax'`).
	same_site string = 'lax'
	// expires is a Unix timestamp in seconds (`0` = session cookie).
	expires i64
}

// validate_webview_cookie checks that `c` has a valid name, domain, path, same_site, and no control chars.
pub fn validate_webview_cookie(c WebviewCookie) ! {
	name := c.name.trim_space()
	if name == '' {
		return InvalidConfigError{
			message: 'webview: cookie name must not be empty'
		}
	}
	if name.contains('\0') || name.contains('\r') || name.contains('\n') || name.contains(';')
		|| name.contains('=') {
		return InvalidConfigError{
			message: 'webview: invalid cookie name "${name}"'
		}
	}
	if c.value.contains('\0') || c.value.contains('\r') || c.value.contains('\n') {
		return InvalidConfigError{
			message: 'webview: cookie value must not contain NUL, CR, or LF'
		}
	}
	if c.domain.trim_space() == '' || c.domain.contains('\0') || c.domain.contains('\r')
		|| c.domain.contains('\n') || c.domain.contains('/') {
		return InvalidConfigError{
			message: 'webview: invalid cookie domain "${c.domain}"'
		}
	}
	if c.path.contains('\0') || c.path.contains('\r') || c.path.contains('\n') {
		return InvalidConfigError{
			message: 'webview: invalid cookie path "${c.path}"'
		}
	}
	ss := c.same_site.trim_space().to_lower()
	if ss !in ['', 'lax', 'strict', 'none'] {
		return InvalidConfigError{
			message: 'webview: invalid cookie same_site "${c.same_site}" (want strict, lax, or none)'
		}
	}
}

// normalize_cookie_same_site normalizes `same_site` to `'strict'`, `'lax'`, or `'none'`.
pub fn normalize_cookie_same_site(raw string) string {
	return match raw.trim_space().to_lower() {
		'strict' { 'strict' }
		'none' { 'none' }
		else { 'lax' }
	}
}

// cookie_matches_url implements RFC 6265 domain, path, and secure-scheme matching
// so `cookies_for_url` returns only cookies applicable to `raw_url`.
pub fn cookie_matches_url(c WebviewCookie, raw_url string) bool {
	u := urllib.parse(raw_url.trim_space()) or { return false }
	scheme := u.scheme.to_lower()
	if c.secure && scheme != 'https' && scheme != 'wss' && scheme != 'vulpi' {
		return false
	}
	host := u.hostname().to_lower()
	if host == '' {
		return false
	}
	raw_dom := c.domain.trim_space().to_lower()
	if raw_dom == '' {
		return false
	}
	dom := if raw_dom.starts_with('.') { raw_dom[1..] } else { raw_dom }
	if dom == '' {
		return false
	}
	domain_ok := if raw_dom.starts_with('.') {
		host == dom || host.ends_with('.' + dom)
	} else {
		host == dom || host.ends_with('.' + dom)
	}
	if !domain_ok {
		return false
	}
	cookie_path := if c.path.trim_space() != '' { c.path.trim_space() } else { '/' }
	req_path := if u.path != '' { u.path } else { '/' }
	if req_path == cookie_path {
		return true
	}
	if req_path.starts_with(cookie_path) {
		if cookie_path.ends_with('/') {
			return true
		}
		if req_path.len > cookie_path.len && req_path[cookie_path.len] == `/` {
			return true
		}
	}
	return false
}

// CookiesCallback receives asynchronous cookie query results from native web engines.
pub type CookiesCallback = fn (cookies []WebviewCookie, err_msg string)

// VoidAsyncCallback receives completion or error status from an asynchronous native webview operation.
pub type VoidAsyncCallback = fn (err_msg string)

// CookieStorageHost is an optional sub-interface implemented by desktop backends
// for non-blocking cookie jar inspection/mutation and browsing-data clearing (#267).
pub interface CookieStorageHost {
	// cookies_async retrieves all cookies in the webview's cookie store asynchronously.
	cookies_async(cb CookiesCallback) !
	// cookies_for_url_async retrieves cookies matching `url` (including HttpOnly) asynchronously.
	cookies_for_url_async(url string, cb CookiesCallback) !
	// set_cookie_async adds or updates `cookie` in the webview's cookie store asynchronously.
	set_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) !
	// delete_cookie_async deletes `cookie` from the webview's cookie store asynchronously.
	delete_cookie_async(cookie WebviewCookie, cb VoidAsyncCallback) !
	// clear_all_browsing_data_async removes cookies, cache, localStorage, and IndexedDB asynchronously.
	clear_all_browsing_data_async(cb VoidAsyncCallback) !
}

// --- #268: Downloads & Host-Answered window.open ---

// DownloadEventKind identifies the lifecycle stage of a page-initiated download.
pub enum DownloadEventKind {
	// requested is fired when a download starts before writing any bytes.
	requested
	// progress is fired as bytes are downloaded.
	progress
	// finished is fired when a download completes, fails, or is cancelled.
	finished
}

// DownloadRequest describes a download initiated by `<a download>`, a blob URL,
// or an HTTP attachment response.
pub struct DownloadRequest {
pub:
	// id is a unique monotonic identifier for this download.
	id string
	// url is the download URL (may be `http:`, `https:`, `blob:`, `vulpi:`, etc.).
	url string
	// suggested_filename is the sanitized filename suggested by the page or server.
	suggested_filename string
	// source_origin is the origin of the page that initiated the download.
	source_origin string
	// is_trusted_origin reports whether `source_origin` is a trusted app origin.
	is_trusted_origin bool
}

// DownloadDecision is returned by `Config.on_download` to allow or veto a download
// and choose its destination path.
pub struct DownloadDecision {
pub:
	// allow permits the download when true; false cancels/vetoes it.
	allow bool
	// destination is the desired file path (or directory) where the download should be saved.
	destination string
}

// DownloadEvent carries download requested, progress, and finished notifications.
pub struct DownloadEvent {
pub:
	// id is the unique download identifier matching `DownloadRequest.id`.
	id string
	// kind is the download event stage (`requested`, `progress`, or `finished`).
	kind DownloadEventKind
	// url is the download URL.
	url string
	// suggested_filename is the sanitized suggested filename.
	suggested_filename string
	// destination is the resolved non-overwriting destination path.
	destination string
	// received_bytes is the number of bytes received so far.
	received_bytes u64
	// total_bytes is the expected total byte count (`0` when unknown).
	total_bytes u64
	// success is true when `kind == .finished` and the download succeeded.
	success bool
	// error_message describes the failure or cancellation reason when `success` is false.
	error_message string
}

// DownloadHandlerFn evaluates a `DownloadRequest` and returns a `DownloadDecision`.
pub type DownloadHandlerFn = fn (req DownloadRequest) DownloadDecision

// DownloadEventFn observes download progress and completion events.
pub type DownloadEventFn = fn (ev DownloadEvent)

const windows_reserved_filenames = [
	'CON',
	'PRN',
	'AUX',
	'NUL',
	'COM1',
	'COM2',
	'COM3',
	'COM4',
	'COM5',
	'COM6',
	'COM7',
	'COM8',
	'COM9',
	'LPT1',
	'LPT2',
	'LPT3',
	'LPT4',
	'LPT5',
	'LPT6',
	'LPT7',
	'LPT8',
	'LPT9',
]

// sanitize_download_filename strips path separators, traversal sequences, NUL/control
// bytes, invalid filesystem characters, leading dots/spaces, and Windows reserved
// device names from a page- or server-supplied filename. Always returns a safe,
// non-empty basename (falling back to `'download'`).
pub fn sanitize_download_filename(raw string) string {
	// Take only the last path component across both `/` and `\`.
	mut base := raw.replace('\\', '/')
	if idx := base.last_index('/') {
		base = base[idx + 1..]
	}
	mut clean := []u8{cap: base.len}
	for ch in base {
		if ch < 0x20 || ch == 0x7f || ch in [`/`, `\\`, `:`, `*`, `?`, `"`, `<`, `>`, `|`] {
			clean << `_`
		} else {
			clean << ch
		}
	}
	mut name := clean.bytestr().trim_space()
	for name.starts_with('.') || name.starts_with(' ') {
		name = name[1..].trim_space()
	}
	for name.ends_with('.') || name.ends_with(' ') {
		name = name[..name.len - 1].trim_space()
	}
	name = name.replace('..', '_')
	if name == '' {
		return 'download'
	}
	// Check Windows reserved device names (with or without extension).
	stem := if dot := name.index('.') { name[..dot] } else { name }
	if stem.to_upper() in windows_reserved_filenames {
		name = '_' + name
	}
	if name.len > 200 {
		if dot := name.last_index('.') {
			ext := name[dot..]
			if ext.len <= 24 && dot > 0 {
				name = name[..200 - ext.len] + ext
			} else {
				name = name[..200]
			}
		} else {
			name = name[..200]
		}
	}
	if name == '' || name == '.' || name == '..' {
		return 'download'
	}
	return name
}

// resolve_non_overwriting_download_path validates `dest` and guarantees that an
// existing file on disk is never overwritten silently. If `dest` is an existing
// directory, `sanitize_download_filename(fallback_filename)` is joined into it.
// If the target file already exists, a numeric suffix (`name (1).ext`, `name (2).ext`, ...)
// is appended until a free path is found.
pub fn resolve_non_overwriting_download_path(dest string, fallback_filename string) !string {
	trimmed := dest.trim_space()
	if trimmed == '' {
		return InvalidConfigError{
			message: 'webview: download destination must not be empty'
		}
	}
	if trimmed.contains('\0') {
		return InvalidConfigError{
			message: 'webview: download destination must not contain NUL bytes'
		}
	}
	safe_fallback := sanitize_download_filename(fallback_filename)
	mut candidate := trimmed
	if os.is_dir(candidate) || candidate.ends_with('/') || candidate.ends_with('\\') {
		candidate = os.join_path(candidate, safe_fallback)
	}
	parent := os.dir(candidate)
	if parent != '' && parent != '.' && os.is_link(parent) {
		return InvalidConfigError{
			message: 'webview: refusing symlink download destination directory "${parent}"'
		}
	}
	raw_base := os.base(candidate)
	safe_base := sanitize_download_filename(raw_base)
	candidate = if parent != '' && parent != '.' {
		os.join_path(parent, safe_base)
	} else {
		safe_base
	}
	if !os.exists(candidate) && !os.is_link(candidate) {
		return candidate
	}
	mut stem := safe_base
	mut ext := ''
	if dot := safe_base.last_index('.') {
		if dot > 0 {
			stem = safe_base[..dot]
			ext = safe_base[dot..]
		}
	}
	for idx in 1 .. 10000 {
		alt_name := '${stem} (${idx})${ext}'
		alt := if parent != '' && parent != '.' {
			os.join_path(parent, alt_name)
		} else {
			alt_name
		}
		if !os.exists(alt) && !os.is_link(alt) {
			return alt
		}
	}
	return error('webview: unable to allocate non-overwriting download path for "${candidate}"')
}

// is_trusted_download_origin reports whether `source_origin` is a trusted app
// origin (`vulpi://app`, the view's own local/custom-scheme `cfg.url` origin,
// or an explicit entry in `cfg.trusted_origins`). Empty, opaque (`"null"`), or
// untrusted remote origins return false.
pub fn is_trusted_download_origin(source_origin string, cfg Config) bool {
	orig := source_origin.trim_space()
	if orig == '' || orig.to_lower() == 'null' {
		return false
	}
	if orig == 'vulpi://app' {
		return true
	}
	for trusted in cfg.trusted_origins {
		if trusted.trim_space() == orig {
			return true
		}
	}
	top_orig := extract_origin(cfg.url)
	if top_orig != '' && orig == top_orig {
		if top_orig.starts_with('vulpi://') {
			return true
		}
		for s in cfg.custom_schemes {
			norm := s.trim_space().to_lower()
			if norm != '' && top_orig.starts_with('${norm}://') {
				return true
			}
		}
	}
	return false
}

// evaluate_download_request enforces Vulpi's download policy (#268):
//   - Always sanitizes `req.suggested_filename`.
//   - If no `cfg.on_download` handler is configured, denies by default.
//   - Calls `cfg.on_download` with the sanitized request; if the handler allows
//     and supplies a destination, resolves a non-overwriting path.
//   - If the handler returns `allow: true` with an empty destination, denies
//     rather than falling back to an uncontrolled engine default path.
pub fn evaluate_download_request(req DownloadRequest, cfg Config) DownloadDecision {
	sanitized := DownloadRequest{
		id:                 req.id
		url:                req.url
		suggested_filename: sanitize_download_filename(req.suggested_filename)
		source_origin:      req.source_origin
		is_trusted_origin:  if req.is_trusted_origin {
			true
		} else {
			is_trusted_download_origin(req.source_origin, cfg)
		}
	}
	cb := cfg.on_download or {
		return DownloadDecision{
			allow: false
		}
	}
	dec := cb(sanitized)
	if !dec.allow || dec.destination.trim_space() == '' {
		return DownloadDecision{
			allow: false
		}
	}
	resolved := resolve_non_overwriting_download_path(dec.destination, sanitized.suggested_filename) or {
		return DownloadDecision{
			allow: false
		}
	}
	return DownloadDecision{
		allow:       true
		destination: resolved
	}
}

// NewWindowAction selects how a `window.open` / `target=_blank` request is handled.
pub enum NewWindowAction {
	// deny blocks the popup request completely.
	deny
	// allow_in_current navigates the originating webview to the popup URL.
	allow_in_current
	// open_managed_window opens the URL in a new Vulpi-managed window with its
	// own label and deny-by-default capabilities (`NewWindowDecision.permissions`).
	open_managed_window
}

// NewWindowRequest describes a `window.open` or `target=_blank` popup request.
pub struct NewWindowRequest {
pub:
	// url is the target URL requested by the popup.
	url string
	// source_window_id is the numeric id of the requesting window (0 if unknown).
	source_window_id int
	// source_label is the label of the requesting window.
	source_label string
	// source_origin is the origin of the page that initiated the popup.
	source_origin string
	// features is the optional `window.open` feature string.
	features string
}

// NewWindowDecision is returned by `Config.on_new_window`.
// When `action == .open_managed_window`, `permissions` defaults to an empty
// `capabilities.PermissionSet` so a popup window receives zero capabilities
// unless explicitly granted by the host.
pub struct NewWindowDecision {
pub:
	// action selects whether to deny, load in current view, or open a managed window.
	action NewWindowAction = .deny
	// label is the optional unique label for the managed window (auto-generated if empty).
	label string
	// title is the optional initial title for the managed window.
	title string
	// width is the optional initial width in logical pixels (0 = inherit default).
	width int
	// height is the optional initial height in logical pixels (0 = inherit default).
	height int
	// permissions sets the capability set granted to the managed popup window
	// (defaults to empty deny-all PermissionSet).
	permissions capabilities.PermissionSet
}

// NewWindowHandlerFn answers a `window.open` / `target=_blank` request.
pub type NewWindowHandlerFn = fn (req NewWindowRequest) NewWindowDecision

// evaluate_new_window_request resolves a `.new_window` popup request using
// `cfg.on_new_window` when set, falling back to `navigation_context_decision`.
pub fn evaluate_new_window_request(req NewWindowRequest, cfg Config) NewWindowDecision {
	if cb := cfg.on_new_window {
		return cb(req)
	}
	nav_verdict := navigation_context_decision(NavigationDecisionContext{
		target_url: req.url
		phase:      .new_window
		frame_kind: .main_frame
	}, cfg)
	if nav_verdict == .allow {
		return NewWindowDecision{
			action: .allow_in_current
		}
	}
	return NewWindowDecision{
		action: .deny
	}
}

// --- #269: Multiple Webviews in One Window ---

// WebviewBounds defines logical position and size of a child webview inside its host window.
pub struct WebviewBounds {
pub:
	// x is the horizontal offset from the host window's content left edge (logical pixels).
	x f64
	// y is the vertical offset from the host window's content top edge (logical pixels).
	y f64
	// width is the child webview width in logical pixels (`> 0`).
	width f64
	// height is the child webview height in logical pixels (`> 0`).
	height f64
}

// AutoResizeConfig controls how a child webview's bounds track host window resizes.
pub struct AutoResizeConfig {
pub:
	// proportional scales `(x, y, width, height)` proportionally to the host window size ratio.
	proportional bool
	// pin_left keeps the left inset constant when the host window resizes (default true).
	pin_left bool = true
	// pin_top keeps the top inset constant when the host window resizes (default true).
	pin_top bool = true
	// pin_right keeps the right inset constant (combined with `pin_left`, stretches width).
	pin_right bool
	// pin_bottom keeps the bottom inset constant (combined with `pin_top`, stretches height).
	pin_bottom bool
}

// validate_webview_bounds ensures finite, non-negative coordinates and positive size.
pub fn validate_webview_bounds(b WebviewBounds) ! {
	if math.is_nan(b.x) || math.is_inf(b.x, 0) || math.is_nan(b.y) || math.is_inf(b.y, 0)
		|| math.is_nan(b.width) || math.is_inf(b.width, 0) || math.is_nan(b.height)
		|| math.is_inf(b.height, 0) {
		return InvalidConfigError{
			message: 'webview: child webview bounds must be finite numbers'
		}
	}
	if b.x < 0 || b.y < 0 {
		return InvalidConfigError{
			message: 'webview: child webview bounds x/y must be non-negative'
		}
	}
	if b.width <= 0 || b.height <= 0 || b.width > 16384 || b.height > 16384 {
		return InvalidConfigError{
			message: 'webview: child webview width/height must be in (0, 16384]'
		}
	}
}

// compute_resized_bounds computes a child webview's new logical bounds when its
// host window resizes from `initial_win` to `new_win` under `ar`.
pub fn compute_resized_bounds(initial WebviewBounds, initial_win WindowSize, new_win WindowSize, ar AutoResizeConfig) WebviewBounds {
	if initial_win.width <= 0 || initial_win.height <= 0 || new_win.width <= 0
		|| new_win.height <= 0 {
		return initial
	}
	if ar.proportional {
		sx := f64(new_win.width) / f64(initial_win.width)
		sy := f64(new_win.height) / f64(initial_win.height)
		return WebviewBounds{
			x:      math.max(0.0, initial.x * sx)
			y:      math.max(0.0, initial.y * sy)
			width:  math.max(1.0, initial.width * sx)
			height: math.max(1.0, initial.height * sy)
		}
	}
	mut x := initial.x
	mut y := initial.y
	mut w := initial.width
	mut h := initial.height

	right_inset := f64(initial_win.width) - (initial.x + initial.width)
	bottom_inset := f64(initial_win.height) - (initial.y + initial.height)

	if ar.pin_left && ar.pin_right {
		w = math.max(1.0, f64(new_win.width) - x - right_inset)
	} else if ar.pin_right && !ar.pin_left {
		x = math.max(0.0, f64(new_win.width) - right_inset - w)
	}

	if ar.pin_top && ar.pin_bottom {
		h = math.max(1.0, f64(new_win.height) - y - bottom_inset)
	} else if ar.pin_bottom && !ar.pin_top {
		y = math.max(0.0, f64(new_win.height) - bottom_inset - h)
	}

	return WebviewBounds{
		x:      x
		y:      y
		width:  w
		height: h
	}
}

// ChildWebviewConfig configures a positioned child webview embedded inside an
// existing host window (#269). Each child webview has its own unique `label`
// and isolated deny-by-default `permissions`.
@[params]
pub struct ChildWebviewConfig {
pub:
	// label is the unique child webview identifier used for capability scoping and IPC routing.
	label string
	// url is the initial URL to load inside the child webview.
	url string
	// bounds defines the initial logical position and size inside the host window.
	bounds WebviewBounds = WebviewBounds{
		x:      0
		y:      0
		width:  400
		height: 300
	}
	// auto_resize controls how bounds follow host window resizes.
	auto_resize AutoResizeConfig
	// visible controls initial visibility (default true).
	visible bool = true
	// focused moves focus to the child webview on creation when true.
	focused bool
	// transparent requests a transparent webview surface.
	transparent bool
	// background_color sets the initial background color of the child webview.
	background_color RgbaColor
	// user_agent optionally overrides the child webview User-Agent.
	user_agent string
	// zoom sets the initial zoom factor (`0` = default 1.0).
	zoom f64
	// zoom_hotkeys_enabled enables zoom keyboard shortcuts (default true).
	zoom_hotkeys_enabled bool = true
	// incognito isolates cookies and storage in an ephemeral non-persistent session.
	incognito bool
	// data_directory optionally overrides persistent storage directory for this child.
	data_directory string
	// data_store_identifier optionally selects an isolated data store identifier.
	data_store_identifier string
	// proxy_url optionally configures a proxy for this child webview.
	proxy_url string
	// initialization_scripts lists scripts to run strictly after the bridge on every navigation.
	initialization_scripts []InitScript
	// permissions sets the deny-by-default capability set for this child webview (empty = deny all).
	permissions capabilities.PermissionSet
	// allow_remote_navigation permits top-level navigation to allowlisted remote URLs.
	allow_remote_navigation bool
	// navigation_allowlist lists explicitly permitted external URLs/origins.
	navigation_allowlist []string
	// debug enables developer tools where permitted.
	debug bool
	// max_payload_bytes caps incoming bridge JSON payloads for this child webview.
	max_payload_bytes int = 1024 * 1024
	// custom_schemes lists custom URI schemes permitted for this child webview.
	custom_schemes []string
}

// validate_child_webview_config validates every field of `cfg`.
pub fn validate_child_webview_config(cfg ChildWebviewConfig) ! {
	label := cfg.label.trim_space()
	if label == '' || label.contains('\0') {
		return InvalidConfigError{
			message: 'webview: child webview label must be non-empty and NUL-free'
		}
	}
	validate_webview_bounds(cfg.bounds)!
	if cfg.url != '' {
		validate_url_with_schemes(cfg.url, cfg.custom_schemes)!
	}
	if cfg.zoom != 0 {
		validate_zoom_factor(cfg.zoom)!
	}
	validate_user_agent(cfg.user_agent)!
	validate_proxy_url(cfg.proxy_url)!
	validate_data_store_identifier(cfg.data_store_identifier)!
	if cfg.data_directory.contains('\0') {
		return InvalidConfigError{
			message: 'webview: child data_directory must not contain NUL bytes'
		}
	}
	for s in cfg.initialization_scripts {
		validate_init_script(s)!
	}
	if cfg.max_payload_bytes < 0 {
		return InvalidConfigError{
			message: 'webview: child max_payload_bytes must be non-negative'
		}
	}
}

// ChildWebview is an embedded native webview hosted inside a parent window
// alongside sibling views, with its own bounds, focus, lifecycle, and isolated
// capability-checked bridge (#269).
pub interface ChildWebview {
	// id returns the unique numeric view identifier.
	id() u64
	// label returns the unique child webview label.
	label() string
	// navigate loads `url` in this child webview.
	navigate(url string) !
	// eval evaluates `js` in this child webview.
	eval(js string) !
	// bounds returns this child webview's current logical bounds.
	bounds() WebviewBounds
	// focus moves keyboard focus to this child webview.
	focus() !
	// is_focused reports whether this child webview currently holds keyboard focus.
	is_focused() bool
	// is_visible reports whether this child webview is currently visible.
	is_visible() bool
	// set_zoom updates this child webview's page zoom scale factor.
	set_zoom(factor f64) !
	// zoom returns this child webview's current page zoom scale factor.
	zoom() !f64
	// set_background_color updates this child webview's background color.
	set_background_color(color RgbaColor) !
	// emit dispatches an event to JS listeners inside this child webview.
	emit(event string, payload_json string) !
mut:
	// set_bounds updates this child webview's logical bounds inside the host window.
	set_bounds(bounds WebviewBounds) !
	// set_auto_resize updates how this child webview tracks host window resizes.
	set_auto_resize(auto_resize AutoResizeConfig) !
	// set_visible shows or hides this child webview.
	set_visible(visible bool) !
	// close closes and destroys only this child webview, leaving the host window and siblings running.
	close() !
}

// MultiWebviewHost is an optional sub-interface implemented by desktop WebView
// backends whose host window can embed multiple positioned child webviews (#269).
pub interface MultiWebviewHost {
mut:
	// add_child_webview creates and embeds a positioned child webview inside this host window.
	add_child_webview(cfg ChildWebviewConfig, mut router ipc.Router, origin string) !ChildWebview
	// child_webviews returns all open child webviews attached to this host window.
	child_webviews() []ChildWebview
	// remove_child_webview closes and detaches the child webview identified by `label`.
	remove_child_webview(label string) !
	// focus_child_webview moves focus to `label` (or back to the primary view when `label == ''`).
	focus_child_webview(label string) !
}

// --- Top-level interface dispatchers ---

// set_view_zoom updates the zoom scale factor on `view`.
pub fn set_view_zoom(view WebView, factor f64) ! {
	validated := validate_zoom_factor(factor)!
	if view is WebviewAdvancedHost {
		view.set_zoom(validated)!
		return
	}
	return UnsupportedError{
		message: 'webview: zoom is not supported by this backend'
	}
}

// view_zoom returns the current zoom scale factor of `view`.
pub fn view_zoom(view WebView) !f64 {
	if view is WebviewAdvancedHost {
		return view.zoom()
	}
	return UnsupportedError{
		message: 'webview: zoom is not supported by this backend'
	}
}

// set_view_zoom_hotkeys_enabled toggles zoom keyboard shortcuts on `view`.
pub fn set_view_zoom_hotkeys_enabled(view WebView, enabled bool) ! {
	if view is WebviewAdvancedHost {
		view.set_zoom_hotkeys_enabled(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: zoom_hotkeys_enabled is not supported by this backend'
	}
}

// set_view_user_agent updates the custom User-Agent on `view`.
pub fn set_view_user_agent(view WebView, user_agent string) ! {
	validated := validate_user_agent(user_agent)!
	if view is WebviewAdvancedHost {
		view.set_user_agent(validated)!
		return
	}
	return UnsupportedError{
		message: 'webview: set_user_agent is not supported by this backend'
	}
}

// add_view_init_script registers an additional initialization script on `view`
// to run strictly after the bridge on future navigations.
pub fn add_view_init_script(view WebView, script InitScript) ! {
	validate_init_script(script)!
	if view is WebviewAdvancedHost {
		view.add_initialization_script(script)!
		return
	}
	return UnsupportedError{
		message: 'webview: add_initialization_script is not supported by this backend'
	}
}

// get_view_cookies_async asynchronously lists all cookies in `view`'s cookie jar.
pub fn get_view_cookies_async(view WebView, cb CookiesCallback) ! {
	if view is CookieStorageHost {
		view.cookies_async(cb)!
		return
	}
	return UnsupportedError{
		message: 'webview: cookie access is not supported by this backend'
	}
}

// get_view_cookies_for_url_async asynchronously lists cookies matching `url` in `view`.
pub fn get_view_cookies_for_url_async(view WebView, url string, cb CookiesCallback) ! {
	if url.trim_space() == '' || url.contains('\0') {
		return InvalidConfigError{
			message: 'webview: cookies_for_url requires a non-empty URL'
		}
	}
	if view is CookieStorageHost {
		view.cookies_for_url_async(url, cb)!
		return
	}
	return UnsupportedError{
		message: 'webview: cookie access is not supported by this backend'
	}
}

// set_view_cookie_async asynchronously sets or updates `cookie` in `view`'s cookie jar.
pub fn set_view_cookie_async(view WebView, cookie WebviewCookie, cb VoidAsyncCallback) ! {
	validate_webview_cookie(cookie)!
	if view is CookieStorageHost {
		view.set_cookie_async(cookie, cb)!
		return
	}
	return UnsupportedError{
		message: 'webview: cookie access is not supported by this backend'
	}
}

// delete_view_cookie_async asynchronously deletes `cookie` from `view`'s cookie jar.
pub fn delete_view_cookie_async(view WebView, cookie WebviewCookie, cb VoidAsyncCallback) ! {
	validate_webview_cookie(cookie)!
	if view is CookieStorageHost {
		view.delete_cookie_async(cookie, cb)!
		return
	}
	return UnsupportedError{
		message: 'webview: cookie access is not supported by this backend'
	}
}

// clear_view_browsing_data_async asynchronously clears cookies, cache, localStorage,
// and IndexedDB for `view`.
pub fn clear_view_browsing_data_async(view WebView, cb VoidAsyncCallback) ! {
	if view is CookieStorageHost {
		view.clear_all_browsing_data_async(cb)!
		return
	}
	return UnsupportedError{
		message: 'webview: clearing browsing data is not supported by this backend'
	}
}

// add_view_child_webview embeds a positioned child webview inside `view`'s host window.
pub fn add_view_child_webview(mut view WebView, cfg ChildWebviewConfig, mut router ipc.Router, origin string) !ChildWebview {
	validate_child_webview_config(cfg)!
	if mut view is MultiWebviewHost {
		return view.add_child_webview(cfg, mut router, origin)
	}
	return UnsupportedError{
		message: 'webview: multiple webviews in one window are not supported by this backend'
	}
}

// view_child_webviews returns all open child webviews embedded in `view`'s host window.
pub fn view_child_webviews(mut view WebView) []ChildWebview {
	if mut view is MultiWebviewHost {
		return view.child_webviews()
	}
	return []ChildWebview{}
}

// remove_view_child_webview closes and detaches the child webview identified by `label`.
pub fn remove_view_child_webview(mut view WebView, label string) ! {
	if mut view is MultiWebviewHost {
		view.remove_child_webview(label)!
		return
	}
	return UnsupportedError{
		message: 'webview: multiple webviews in one window are not supported by this backend'
	}
}

// focus_view_child_webview moves keyboard focus to `label` (or primary view if empty).
pub fn focus_view_child_webview(mut view WebView, label string) ! {
	if mut view is MultiWebviewHost {
		view.focus_child_webview(label)!
		return
	}
	return UnsupportedError{
		message: 'webview: multiple webviews in one window are not supported by this backend'
	}
}

// DownloadCallbackRegistry generates monotonic download IDs and stores active
// async cookie/download callback closures safely across C FFI boundaries.
@[heap]
struct AsyncOpRegistry {
mut:
	mu           &sync.Mutex = sync.new_mutex()
	next_id      u64         = 1
	cookie_cbs   map[u64]CookiesCallback
	void_cbs     map[u64]VoidAsyncCallback
	download_seq u64 = 1
}

const g_async_ops = &AsyncOpRegistry{
	mu: sync.new_mutex()
}

fn next_download_id() string {
	mut reg := unsafe { g_async_ops }
	reg.mu.lock()
	seq := reg.download_seq
	reg.download_seq++
	reg.mu.unlock()
	return 'dl-${seq}'
}

fn register_cookies_cb(cb CookiesCallback) u64 {
	mut reg := unsafe { g_async_ops }
	reg.mu.lock()
	id := reg.next_id
	reg.next_id++
	reg.cookie_cbs[id] = cb
	reg.mu.unlock()
	return id
}

fn take_cookies_cb(id u64) ?CookiesCallback {
	mut reg := unsafe { g_async_ops }
	reg.mu.lock()
	defer { reg.mu.unlock() }
	if cb := reg.cookie_cbs[id] {
		reg.cookie_cbs.delete(id)
		return cb
	}
	return none
}

fn register_void_cb(cb VoidAsyncCallback) u64 {
	mut reg := unsafe { g_async_ops }
	reg.mu.lock()
	id := reg.next_id
	reg.next_id++
	reg.void_cbs[id] = cb
	reg.mu.unlock()
	return id
}

fn take_void_cb(id u64) ?VoidAsyncCallback {
	mut reg := unsafe { g_async_ops }
	reg.mu.lock()
	defer { reg.mu.unlock() }
	if cb := reg.void_cbs[id] {
		reg.void_cbs.delete(id)
		return cb
	}
	return none
}

// decode_cookies_json decodes a JSON array of `WebviewCookie` objects returned
// across a native FFI shim boundary.
pub fn decode_cookies_json(raw string) []WebviewCookie {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == '[]' {
		return []WebviewCookie{}
	}
	decoded := json2.decode[[]WebviewCookie](trimmed) or { return []WebviewCookie{} }
	return decoded
}

// encode_download_event_json encodes a `DownloadEvent` for JS/native event emission.
pub fn encode_download_event_json(ev DownloadEvent) string {
	kind_str := match ev.kind {
		.requested { 'requested' }
		.progress { 'progress' }
		.finished { 'finished' }
	}
	return json2.encode({
		'id':                 json2.Any(ev.id)
		'kind':               json2.Any(kind_str)
		'url':                json2.Any(ev.url)
		'suggested_filename': json2.Any(ev.suggested_filename)
		'destination':        json2.Any(ev.destination)
		'received_bytes':     json2.Any(i64(ev.received_bytes))
		'total_bytes':        json2.Any(i64(ev.total_bytes))
		'success':            json2.Any(ev.success)
		'error_message':      json2.Any(ev.error_message)
	})
}

// wait_async_cookies_from_worker invokes `op` on the main thread and awaits its
// callback from a worker thread (returning an error if called on the main thread
// to guarantee the UI event loop is never blocked).
pub fn wait_async_cookies_from_worker(timeout_ms int, start fn (cb CookiesCallback) !) ![]WebviewCookie {
	if is_main_thread() {
		return error('webview: refusing to block main thread for async cookie query; use cookies_async/cookies_for_url_async')
	}
	ch := chan CookieWaitResult{cap: 1}
	dispatch_main(fn [start, ch] () {
		start(fn [ch] (cookies []WebviewCookie, err_msg string) {
			ch <- CookieWaitResult{
				cookies: cookies
				err_msg: err_msg
			}
		}) or {
			ch <- CookieWaitResult{
				err_msg: err.msg()
			}
		}
	})!
	eff_timeout := if timeout_ms > 0 { timeout_ms } else { 5000 }
	select {
		res := <-ch {
			if res.err_msg != '' {
				return error(res.err_msg)
			}
			return res.cookies
		}
		time.Duration(eff_timeout) * time.millisecond {
			return error('webview: cookie query timed out after ${eff_timeout}ms')
		}
	}
	return error('webview: cookie query failed')
}

struct CookieWaitResult {
	cookies []WebviewCookie
	err_msg string
}

// wait_async_void_from_worker invokes an async native void operation on the main
// thread and awaits completion from a worker thread without blocking the main thread.
pub fn wait_async_void_from_worker(timeout_ms int, start fn (cb VoidAsyncCallback) !) ! {
	if is_main_thread() {
		return error('webview: refusing to block main thread for async webview storage operation; use *_async callback API')
	}
	ch := chan string{cap: 1}
	dispatch_main(fn [start, ch] () {
		start(fn [ch] (err_msg string) {
			ch <- err_msg
		}) or {
			ch <- err.msg()
		}
	})!
	eff_timeout := if timeout_ms > 0 { timeout_ms } else { 5000 }
	select {
		err_msg := <-ch {
			if err_msg != '' {
				return error(err_msg)
			}
			return
		}
		time.Duration(eff_timeout) * time.millisecond {
			return error('webview: async webview operation timed out after ${eff_timeout}ms')
		}
	}
}
