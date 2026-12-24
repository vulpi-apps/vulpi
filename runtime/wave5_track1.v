// Wave 5 Track 1 runtime integration (`#266`-`#269`):
//   - Runtime zoom, background color, custom User-Agent, and post-bridge init scripts (`#266`)
//   - Non-blocking cookie access and browsing-data clearing (`#267`)
//   - Download interception with filename sanitization, non-overwriting paths,
//     progress/finished events, and untrusted-origin deny-by-default (`#268`)
//   - Host-answered `window.open` / `target=_blank` managed popup windows with
//     zero capabilities unless explicitly granted (`#268`)
//   - Multiple positioned child webviews inside one host window with auto-resize,
//     independent focus, independent closing, and isolated per-view capabilities (`#269`)
module runtime

import json2
import sync
import time
import vulpi.capabilities
import vulpi.plugins.hosts
import vulpi.webview

const default_w5_handshake_timeout_ms = 5000
const min_w5_handshake_timeout_ms = 100
const max_w5_handshake_timeout_ms = 30000

struct W5HandlerEntry {
mut:
	enabled    bool
	timeout_ms int = default_w5_handshake_timeout_ms
}

struct PendingDownloadRequest {
	request_id string
	window_id  int
	req        webview.DownloadRequest
	ch         chan webview.DownloadDecision
mut:
	settled bool
}

struct PendingNewWindowRequest {
	request_id string
	window_id  int
	req        webview.NewWindowRequest
	ch         chan webview.NewWindowDecision
mut:
	settled bool
}

// ChildWebviewRecord tracks one embedded child webview inside a host window.
struct ChildWebviewRecord {
mut:
	label          string
	host_window_id int
	host_label     string
	url            string
	bounds         webview.WebviewBounds
	initial_bounds webview.WebviewBounds
	initial_win    webview.WindowSize
	auto_resize    webview.AutoResizeConfig
	visible        bool = true
	focused        bool
	perms          capabilities.PermissionSet
	origin         string
	native         ?webview.ChildWebview
}

// Wave5RuntimeState holds per-backend state for Wave 5 Track 1 orchestration.
@[heap]
struct Wave5RuntimeState {
mut:
	mu                  &sync.Mutex = sync.new_mutex()
	zoom_levels         map[int]f64
	user_agents         map[int]string
	init_scripts        map[int][]webview.InitScript
	download_handlers   map[int]W5HandlerEntry
	pending_downloads   map[string]PendingDownloadRequest
	new_window_handlers map[int]W5HandlerEntry
	pending_new_windows map[string]PendingNewWindowRequest
	next_req_seq        u64 = 1
	next_popup_seq      u64 = 1
	children            map[string]ChildWebviewRecord
	host_window_sizes   map[int]webview.WindowSize
	// Optional in-memory cookie store fallback for headless unit tests.
	test_cookies        map[int][]webview.WebviewCookie
	use_test_cookie_jar bool
	// Optional test hook invoked when `open_managed_window` creates a popup in headless tests.
	on_managed_popup ?fn (opts WindowCreateOptions) !int
}

fn (mut b WebviewBackend) wave5_state() &Wave5RuntimeState {
	b.mu.lock()
	if isnil(b.w5) {
		b.w5 = &Wave5RuntimeState{
			mu: sync.new_mutex()
		}
	}
	w5 := b.w5
	b.mu.unlock()
	return w5
}

fn clamp_w5_timeout(ms int) int {
	if ms <= 0 {
		return default_w5_handshake_timeout_ms
	}
	if ms < min_w5_handshake_timeout_ms {
		return min_w5_handshake_timeout_ms
	}
	if ms > max_w5_handshake_timeout_ms {
		return max_w5_handshake_timeout_ms
	}
	return ms
}

// --- #266: Runtime Zoom, Background Color, User-Agent, Init Scripts ---

// set_webview_zoom updates the zoom scale factor on `window_id`.
pub fn (mut b WebviewBackend) set_webview_zoom(window_id int, factor f64) ! {
	validated := webview.validate_zoom_factor(factor)!
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, validated] () ! {
		webview.set_view_zoom(view, validated)!
	})!
	mut w5 := b.wave5_state()
	w5.mu.lock()
	w5.zoom_levels[id] = validated
	w5.mu.unlock()
}

// webview_zoom returns the current zoom scale factor on `window_id`.
pub fn (mut b WebviewBackend) webview_zoom(window_id int) !f64 {
	id, view := b.get_view(window_id)!
	if z := call_on_main_thread[f64](fn [view] () !f64 {
		return webview.view_zoom(view)
	}) {
		return z
	}
	w5 := b.wave5_state()
	w5.mu.lock()
	defer { w5.mu.unlock() }
	return w5.zoom_levels[id] or { webview.default_zoom_factor }
}

// set_webview_background_color updates the native webview and window background RGBA color.
pub fn (mut b WebviewBackend) set_webview_background_color(window_id int, r u8, g u8, b_ch u8, a u8) ! {
	b.set_window_background_color(window_id, r, g, b_ch, a)!
}

// set_webview_user_agent updates the custom User-Agent string on `window_id`.
pub fn (mut b WebviewBackend) set_webview_user_agent(window_id int, user_agent string) ! {
	validated := webview.validate_user_agent(user_agent)!
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, validated] () ! {
		webview.set_view_user_agent(view, validated)!
	})!
	mut w5 := b.wave5_state()
	w5.mu.lock()
	w5.user_agents[id] = validated
	w5.mu.unlock()
}

// add_webview_init_script registers a post-bridge initialization script on `window_id`.
pub fn (mut b WebviewBackend) add_webview_init_script(window_id int, script string, for_all_frames bool) ! {
	s := webview.InitScript{
		script:         script
		for_all_frames: for_all_frames
	}
	webview.validate_init_script(s)!
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, s] () ! {
		webview.add_view_init_script(view, s)!
	})!
	mut w5 := b.wave5_state()
	w5.mu.lock()
	mut list := w5.init_scripts[id] or { []webview.InitScript{} }
	list << s
	w5.init_scripts[id] = list
	w5.mu.unlock()
}

// --- #267: Asynchronous Cookie Access & Clearing Browsing Data ---

// cookies_async retrieves all cookies for `window_id` asynchronously without blocking the main thread.
pub fn (mut b WebviewBackend) cookies_async(window_id int, cb webview.CookiesCallback) ! {
	id, view := b.get_view(window_id)!
	w5 := b.wave5_state()
	w5.mu.lock()
	use_jar := w5.use_test_cookie_jar
	test_list := (w5.test_cookies[id] or { []webview.WebviewCookie{} }).clone()
	w5.mu.unlock()
	if use_jar {
		cb(test_list, '')
		return
	}
	webview.dispatch_main(fn [view, cb] () {
		webview.get_view_cookies_async(view, cb) or { cb([]webview.WebviewCookie{}, err.msg()) }
	})!
}

// cookies_for_url_async retrieves cookies matching `url` for `window_id` asynchronously.
pub fn (mut b WebviewBackend) cookies_for_url_async(window_id int, url string, cb webview.CookiesCallback) ! {
	if url.trim_space() == '' || url.contains('\0') {
		return error('vulpi.runtime: cookies_for_url requires a non-empty URL')
	}
	id, view := b.get_view(window_id)!
	w5 := b.wave5_state()
	w5.mu.lock()
	use_jar := w5.use_test_cookie_jar
	test_list := (w5.test_cookies[id] or { []webview.WebviewCookie{} }).clone()
	w5.mu.unlock()
	if use_jar {
		mut matched := []webview.WebviewCookie{}
		for c in test_list {
			if webview.cookie_matches_url(c, url) {
				matched << c
			}
		}
		cb(matched, '')
		return
	}
	webview.dispatch_main(fn [view, url, cb] () {
		webview.get_view_cookies_for_url_async(view, url, cb) or {
			cb([]webview.WebviewCookie{}, err.msg())
		}
	})!
}

// set_cookie_async adds or updates `cookie` on `window_id` asynchronously.
pub fn (mut b WebviewBackend) set_cookie_async(window_id int, cookie webview.WebviewCookie, cb webview.VoidAsyncCallback) ! {
	webview.validate_webview_cookie(cookie)!
	id, view := b.get_view(window_id)!
	mut w5 := b.wave5_state()
	w5.mu.lock()
	use_jar := w5.use_test_cookie_jar
	if use_jar {
		mut list := w5.test_cookies[id] or { []webview.WebviewCookie{} }
		mut replaced := false
		for i in 0 .. list.len {
			if list[i].name == cookie.name && list[i].domain == cookie.domain
				&& list[i].path == cookie.path {
				list[i] = cookie
				replaced = true
				break
			}
		}
		if !replaced {
			list << cookie
		}
		w5.test_cookies[id] = list
		w5.mu.unlock()
		cb('')
		return
	}
	w5.mu.unlock()
	webview.dispatch_main(fn [view, cookie, cb] () {
		webview.set_view_cookie_async(view, cookie, cb) or { cb(err.msg()) }
	})!
}

// delete_cookie_async removes `cookie` on `window_id` asynchronously.
pub fn (mut b WebviewBackend) delete_cookie_async(window_id int, cookie webview.WebviewCookie, cb webview.VoidAsyncCallback) ! {
	webview.validate_webview_cookie(cookie)!
	id, view := b.get_view(window_id)!
	mut w5 := b.wave5_state()
	w5.mu.lock()
	use_jar := w5.use_test_cookie_jar
	if use_jar {
		list := w5.test_cookies[id] or { []webview.WebviewCookie{} }
		mut kept := []webview.WebviewCookie{cap: list.len}
		for c in list {
			if !(c.name == cookie.name && c.domain == cookie.domain && c.path == cookie.path) {
				kept << c
			}
		}
		w5.test_cookies[id] = kept
		w5.mu.unlock()
		cb('')
		return
	}
	w5.mu.unlock()
	webview.dispatch_main(fn [view, cookie, cb] () {
		webview.delete_view_cookie_async(view, cookie, cb) or { cb(err.msg()) }
	})!
}

// clear_all_browsing_data_async removes cookies, cache, localStorage, and IndexedDB asynchronously.
pub fn (mut b WebviewBackend) clear_all_browsing_data_async(window_id int, cb webview.VoidAsyncCallback) ! {
	id, view := b.get_view(window_id)!
	mut w5 := b.wave5_state()
	w5.mu.lock()
	use_jar := w5.use_test_cookie_jar
	if use_jar {
		w5.test_cookies.delete(id)
		w5.mu.unlock()
		cb('')
		return
	}
	w5.mu.unlock()
	webview.dispatch_main(fn [view, cb] () {
		webview.clear_view_browsing_data_async(view, cb) or { cb(err.msg()) }
	})!
}

fn cookie_to_host_payload(c webview.WebviewCookie) hosts.WebviewCookiePayload {
	return hosts.WebviewCookiePayload{
		name:      c.name
		value:     c.value
		domain:    c.domain
		path:      c.path
		http_only: c.http_only
		secure:    c.secure
		same_site: c.same_site
		expires:   c.expires
	}
}

fn host_payload_to_cookie(p hosts.WebviewCookiePayload) webview.WebviewCookie {
	return webview.WebviewCookie{
		name:      p.name
		value:     p.value
		domain:    p.domain
		path:      if p.path.trim_space() != '' { p.path.trim_space() } else { '/' }
		http_only: p.http_only
		secure:    p.secure
		same_site: webview.normalize_cookie_same_site(p.same_site)
		expires:   p.expires
	}
}

// webview_cookies retrieves all cookies for `window_id` from a worker thread
// without blocking the main UI thread.
pub fn (mut b WebviewBackend) webview_cookies(window_id int) ![]hosts.WebviewCookiePayload {
	id := b.resolve_window_id(window_id) or { window_id }
	w5 := b.wave5_state()
	w5.mu.lock()
	use_jar := w5.use_test_cookie_jar
	test_list := (w5.test_cookies[id] or { []webview.WebviewCookie{} }).clone()
	w5.mu.unlock()
	if use_jar {
		return test_list.map(cookie_to_host_payload(it))
	}
	_, view := b.get_view(window_id)!
	list := webview.wait_async_cookies_from_worker(5000, fn [view] (cb webview.CookiesCallback) ! {
		webview.get_view_cookies_async(view, cb)!
	})!
	return list.map(cookie_to_host_payload(it))
}

// webview_cookies_for_url retrieves cookies matching `url` for `window_id`.
pub fn (mut b WebviewBackend) webview_cookies_for_url(window_id int, url string) ![]hosts.WebviewCookiePayload {
	if url.trim_space() == '' || url.contains('\0') {
		return error('vulpi.runtime: cookies_for_url requires a non-empty URL')
	}
	id := b.resolve_window_id(window_id) or { window_id }
	w5 := b.wave5_state()
	w5.mu.lock()
	use_jar := w5.use_test_cookie_jar
	test_list := (w5.test_cookies[id] or { []webview.WebviewCookie{} }).clone()
	w5.mu.unlock()
	if use_jar {
		mut out := []hosts.WebviewCookiePayload{}
		for c in test_list {
			if webview.cookie_matches_url(c, url) {
				out << cookie_to_host_payload(c)
			}
		}
		return out
	}
	_, view := b.get_view(window_id)!
	list := webview.wait_async_cookies_from_worker(5000, fn [view, url] (cb webview.CookiesCallback) ! {
		webview.get_view_cookies_for_url_async(view, url, cb)!
	})!
	return list.map(cookie_to_host_payload(it))
}

// webview_set_cookie adds or updates `cookie` on `window_id`.
pub fn (mut b WebviewBackend) webview_set_cookie(window_id int, cookie hosts.WebviewCookiePayload) ! {
	c := host_payload_to_cookie(cookie)
	webview.validate_webview_cookie(c)!
	id := b.resolve_window_id(window_id) or { window_id }
	mut w5 := b.wave5_state()
	w5.mu.lock()
	if w5.use_test_cookie_jar {
		mut list := w5.test_cookies[id] or { []webview.WebviewCookie{} }
		mut replaced := false
		for i in 0 .. list.len {
			if list[i].name == c.name && list[i].domain == c.domain && list[i].path == c.path {
				list[i] = c
				replaced = true
				break
			}
		}
		if !replaced {
			list << c
		}
		w5.test_cookies[id] = list
		w5.mu.unlock()
		return
	}
	w5.mu.unlock()
	_, view := b.get_view(window_id)!
	webview.wait_async_void_from_worker(5000, fn [view, c] (cb webview.VoidAsyncCallback) ! {
		webview.set_view_cookie_async(view, c, cb)!
	})!
}

// webview_delete_cookie removes `cookie` on `window_id`.
pub fn (mut b WebviewBackend) webview_delete_cookie(window_id int, cookie hosts.WebviewCookiePayload) ! {
	c := host_payload_to_cookie(cookie)
	webview.validate_webview_cookie(c)!
	id := b.resolve_window_id(window_id) or { window_id }
	mut w5 := b.wave5_state()
	w5.mu.lock()
	if w5.use_test_cookie_jar {
		list := w5.test_cookies[id] or { []webview.WebviewCookie{} }
		mut kept := []webview.WebviewCookie{cap: list.len}
		for cur in list {
			if !(cur.name == c.name && cur.domain == c.domain && cur.path == c.path) {
				kept << cur
			}
		}
		w5.test_cookies[id] = kept
		w5.mu.unlock()
		return
	}
	w5.mu.unlock()
	_, view := b.get_view(window_id)!
	webview.wait_async_void_from_worker(5000, fn [view, c] (cb webview.VoidAsyncCallback) ! {
		webview.delete_view_cookie_async(view, c, cb)!
	})!
}

// webview_clear_browsing_data removes cookies, cache, localStorage, and IndexedDB on `window_id`.
pub fn (mut b WebviewBackend) webview_clear_browsing_data(window_id int) ! {
	id := b.resolve_window_id(window_id) or { window_id }
	mut w5 := b.wave5_state()
	w5.mu.lock()
	if w5.use_test_cookie_jar {
		w5.test_cookies.delete(id)
		w5.mu.unlock()
		return
	}
	w5.mu.unlock()
	_, view := b.get_view(window_id)!
	webview.wait_async_void_from_worker(5000, fn [view] (cb webview.VoidAsyncCallback) ! {
		webview.clear_view_browsing_data_async(view, cb)!
	})!
}

// --- #268: Downloads & Host-Answered window.open ---

// handle_download_request evaluates V `cfg.on_download` first, and denies untrusted
// origins by default when no explicit V handler accepts the download.
pub fn (mut b WebviewBackend) handle_download_request(window_id int, req webview.DownloadRequest) webview.DownloadDecision {
	sanitized := webview.DownloadRequest{
		id:                 req.id
		url:                req.url
		suggested_filename: webview.sanitize_download_filename(req.suggested_filename)
		source_origin:      req.source_origin
		is_trusted_origin:  req.is_trusted_origin
	}
	if cb := b.cfg.on_download {
		dec := cb(sanitized)
		if !dec.allow || dec.destination.trim_space() == '' {
			return webview.DownloadDecision{
				allow: false
			}
		}
		resolved := webview.resolve_non_overwriting_download_path(dec.destination,
			sanitized.suggested_filename) or {
			return webview.DownloadDecision{
				allow: false
			}
		}
		return webview.DownloadDecision{
			allow:       true
			destination: resolved
		}
	}
	// Deny untrusted origins by default even when a page listener is enabled.
	if !sanitized.is_trusted_origin {
		return webview.DownloadDecision{
			allow: false
		}
	}
	mut w5 := b.wave5_state()
	w5.mu.lock()
	entry := w5.download_handlers[window_id] or { W5HandlerEntry{} }
	if !entry.enabled {
		w5.mu.unlock()
		return webview.DownloadDecision{
			allow: false
		}
	}
	seq := w5.next_req_seq
	w5.next_req_seq++
	req_id := if sanitized.id != '' { sanitized.id } else { 'dl-req-${window_id}-${seq}' }
	ch := chan webview.DownloadDecision{cap: 1}
	w5.pending_downloads[req_id] = PendingDownloadRequest{
		request_id: req_id
		window_id:  window_id
		req:        sanitized
		ch:         ch
	}
	w5.mu.unlock()

	payload := json2.encode({
		'request_id':         json2.Any(req_id)
		'window_id':          json2.Any(window_id)
		'url':                json2.Any(sanitized.url)
		'suggested_filename': json2.Any(sanitized.suggested_filename)
		'source_origin':      json2.Any(sanitized.source_origin)
		'is_trusted_origin':  json2.Any(sanitized.is_trusted_origin)
	})
	b.emit_event(window_id, webview.webview_download_requested_event, payload) or {}
	// Avoid blocking the UI thread if called synchronously on the main thread.
	if webview.is_main_thread() {
		return webview.DownloadDecision{
			allow: false
		}
	}
	timeout_ms := clamp_w5_timeout(entry.timeout_ms)
	select {
		dec := <-ch {
			if !dec.allow || dec.destination.trim_space() == '' {
				return webview.DownloadDecision{
					allow: false
				}
			}
			resolved := webview.resolve_non_overwriting_download_path(dec.destination,
				sanitized.suggested_filename) or {
				return webview.DownloadDecision{
					allow: false
				}
			}
			return webview.DownloadDecision{
				allow:       true
				destination: resolved
			}
		}
		time.Duration(timeout_ms) * time.millisecond {
			w5.mu.lock()
			w5.pending_downloads.delete(req_id)
			w5.mu.unlock()
			return webview.DownloadDecision{
				allow: false
			}
		}
	}
	return webview.DownloadDecision{
		allow: false
	}
}

// handle_download_event forwards download requested/progress/finished notifications
// to both V `cfg.on_download_event` and page JS listeners.
pub fn (mut b WebviewBackend) handle_download_event(window_id int, ev webview.DownloadEvent) {
	if cb := b.cfg.on_download_event {
		cb(ev)
	}
	ev_name := match ev.kind {
		.requested { webview.webview_download_requested_event }
		.progress { webview.webview_download_progress_event }
		.finished { webview.webview_download_finished_event }
	}
	b.emit_event(window_id, ev_name, webview.encode_download_event_json(ev)) or {}
}

// set_webview_download_handler enables or disables page download request interception.
pub fn (mut b WebviewBackend) set_webview_download_handler(window_id int, enabled bool, timeout_ms int) ! {
	resolved := b.resolve_window_id(window_id) or { window_id }
	mut w5 := b.wave5_state()
	w5.mu.lock()
	defer { w5.mu.unlock() }
	if !enabled {
		w5.download_handlers.delete(resolved)
		return
	}
	w5.download_handlers[resolved] = W5HandlerEntry{
		enabled:    true
		timeout_ms: clamp_w5_timeout(timeout_ms)
	}
}

// respond_webview_download settles a pending `webview:download_requested` handshake.
pub fn (mut b WebviewBackend) respond_webview_download(window_id int, request_id string, allow bool, destination string) ! {
	_ = window_id
	mut w5 := b.wave5_state()
	w5.mu.lock()
	pending := w5.pending_downloads[request_id] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown or expired download request "${request_id}"')
	}
	w5.pending_downloads.delete(request_id)
	w5.mu.unlock()
	mut final_dest := ''
	mut final_allow := allow
	if allow {
		if destination.trim_space() == '' {
			final_allow = false
		} else {
			final_dest = webview.resolve_non_overwriting_download_path(destination,
				pending.req.suggested_filename) or {
				final_allow = false
				''
			}
		}
	}
	pending.ch <- webview.DownloadDecision{
		allow:       final_allow
		destination: final_dest
	}
}

// handle_new_window_request evaluates `cfg.on_new_window` and spawns a managed
// popup window with zero capabilities unless explicitly granted when `.open_managed_window` is returned.
pub fn (mut b WebviewBackend) handle_new_window_request(window_id int, source_label string, req webview.NewWindowRequest) webview.NewWindowDecision {
	full_req := webview.NewWindowRequest{
		url:              req.url
		source_window_id: window_id
		source_label:     source_label
		source_origin:    req.source_origin
		features:         req.features
	}
	if cb := b.cfg.on_new_window {
		dec := cb(full_req)
		if dec.action == .open_managed_window {
			b.spawn_managed_popup_window(window_id, full_req.url, dec) or {}
		}
		return dec
	}
	mut w5 := b.wave5_state()
	w5.mu.lock()
	entry := w5.new_window_handlers[window_id] or { W5HandlerEntry{} }
	if entry.enabled {
		seq := w5.next_req_seq
		w5.next_req_seq++
		req_id := 'newwin-${window_id}-${seq}'
		ch := chan webview.NewWindowDecision{cap: 1}
		w5.pending_new_windows[req_id] = PendingNewWindowRequest{
			request_id: req_id
			window_id:  window_id
			req:        full_req
			ch:         ch
		}
		w5.mu.unlock()
		payload := json2.encode({
			'request_id':    json2.Any(req_id)
			'window_id':     json2.Any(window_id)
			'source_label':  json2.Any(source_label)
			'url':           json2.Any(full_req.url)
			'source_origin': json2.Any(full_req.source_origin)
			'features':      json2.Any(full_req.features)
		})
		b.emit_event(window_id, webview.webview_new_window_requested_event, payload) or {}
		return webview.NewWindowDecision{
			action: .deny
		}
	}
	w5.mu.unlock()
	return webview.NewWindowDecision{
		action: .deny
	}
}

fn (mut b WebviewBackend) spawn_managed_popup_window(parent_id int, url string, dec webview.NewWindowDecision) !int {
	mut w5 := b.wave5_state()
	w5.mu.lock()
	seq := w5.next_popup_seq
	w5.next_popup_seq++
	hook := w5.on_managed_popup
	w5.mu.unlock()
	lbl := if dec.label.trim_space() != '' {
		dec.label.trim_space()
	} else {
		'popup-${seq}'
	}
	title := if dec.title.trim_space() != '' { dec.title.trim_space() } else { lbl }
	// Security invariant (#268): popup opened as a managed window gets ONLY the
	// explicit `dec.permissions` (empty deny-all PermissionSet by default).
	opts := WindowCreateOptions{
		label:     lbl
		title:     title
		url:       url
		width:     dec.width
		height:    dec.height
		parent_id: parent_id
		perms:     dec.permissions
	}
	if cb := hook {
		return cb(opts)
	}
	if webview.is_main_thread() {
		return b.create_window_with(opts)
	}
	mut b_ref := &b
	return call_on_main_thread[int](fn [mut b_ref, opts] () !int {
		return b_ref.create_window_with(opts)
	})
}

// set_webview_new_window_handler enables or disables page `window.open` interception.
pub fn (mut b WebviewBackend) set_webview_new_window_handler(window_id int, enabled bool, timeout_ms int) ! {
	resolved := b.resolve_window_id(window_id) or { window_id }
	mut w5 := b.wave5_state()
	w5.mu.lock()
	defer { w5.mu.unlock() }
	if !enabled {
		w5.new_window_handlers.delete(resolved)
		return
	}
	w5.new_window_handlers[resolved] = W5HandlerEntry{
		enabled:    true
		timeout_ms: clamp_w5_timeout(timeout_ms)
	}
}

// respond_webview_new_window settles a pending `webview:new_window_requested` handshake.
pub fn (mut b WebviewBackend) respond_webview_new_window(window_id int, request_id string, action string, label string, title string, width int, height int) ! {
	mut w5 := b.wave5_state()
	w5.mu.lock()
	pending := w5.pending_new_windows[request_id] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown or expired new-window request "${request_id}"')
	}
	w5.pending_new_windows.delete(request_id)
	w5.mu.unlock()
	norm := action.trim_space().to_lower()
	target_win := if pending.window_id > 0 { pending.window_id } else { window_id }
	match norm {
		'', 'deny' {
			return
		}
		'allow_in_current', 'current' {
			if pending.req.url != '' {
				b.navigate(target_win, pending.req.url)!
			}
			return
		}
		'open_managed_window', 'managed', 'window' {
			// Always starts with empty deny-all PermissionSet (#268 AC).
			_ = b.spawn_managed_popup_window(target_win, pending.req.url, webview.NewWindowDecision{
				action:      .open_managed_window
				label:       label
				title:       title
				width:       width
				height:      height
				permissions: capabilities.new_permission_set()
			})!
			return
		}
		else {
			return error('vulpi.runtime: invalid new-window action "${action}" (want deny, allow_in_current, or open_managed_window)')
		}
	}
}

// --- #269: Multiple Positioned Child Webviews in One Window ---

fn bounds_from_host(p hosts.WebviewBoundsPayload) webview.WebviewBounds {
	return webview.WebviewBounds{
		x:      p.x
		y:      p.y
		width:  p.width
		height: p.height
	}
}

fn bounds_to_host(b webview.WebviewBounds) hosts.WebviewBoundsPayload {
	return hosts.WebviewBoundsPayload{
		x:      b.x
		y:      b.y
		width:  b.width
		height: b.height
	}
}

fn auto_resize_from_host(p hosts.WebviewAutoResizePayload) webview.AutoResizeConfig {
	return webview.AutoResizeConfig{
		proportional: p.proportional
		pin_left:     p.pin_left
		pin_top:      p.pin_top
		pin_right:    p.pin_right
		pin_bottom:   p.pin_bottom
	}
}

fn auto_resize_to_host(a webview.AutoResizeConfig) hosts.WebviewAutoResizePayload {
	return hosts.WebviewAutoResizePayload{
		proportional: a.proportional
		pin_left:     a.pin_left
		pin_top:      a.pin_top
		pin_right:    a.pin_right
		pin_bottom:   a.pin_bottom
	}
}

fn child_record_to_summary(rec ChildWebviewRecord) hosts.ChildWebviewSummaryPayload {
	return hosts.ChildWebviewSummaryPayload{
		label:          rec.label
		host_window_id: rec.host_window_id
		host_label:     rec.host_label
		url:            rec.url
		bounds:         bounds_to_host(rec.bounds)
		auto_resize:    auto_resize_to_host(rec.auto_resize)
		visible:        rec.visible
		focused:        rec.focused
	}
}

// add_child_webview embeds a positioned child webview inside `host_window_id`
// with its own unique `label`, `bounds`, `auto_resize`, and isolated `permissions`.
pub fn (mut b WebviewBackend) add_child_webview(host_window_id int, cfg webview.ChildWebviewConfig) !hosts.ChildWebviewSummaryPayload {
	webview.validate_child_webview_config(cfg)!
	lbl := cfg.label.trim_space()

	b.mu.lock()
	if lbl in b.label_to_id {
		b.mu.unlock()
		return error('vulpi.runtime: label "${lbl}" is already used by an open window')
	}
	b.mu.unlock()

	resolved_host := b.resolve_window_id(host_window_id) or {
		if host_window_id > 0 {
			host_window_id
		} else {
			return error('vulpi.runtime: unknown host window for child webview "${lbl}"')
		}
	}
	b.mu.lock()
	host_lbl := b.labels[resolved_host] or { b.cfg.window_name }
	has_native_view := resolved_host in b.views
	b.mu.unlock()

	mut w5 := b.wave5_state()
	w5.mu.lock()
	if lbl in w5.children {
		w5.mu.unlock()
		return error('vulpi.runtime: duplicate child webview label "${lbl}"')
	}
	win_sz := w5.host_window_sizes[resolved_host] or {
		webview.WindowSize{
			width:  1024
			height: 768
		}
	}
	w5.mu.unlock()

	origin := b.effective_origin_for(cfg.url, '')
	mut native_child := ?webview.ChildWebview(none)
	if has_native_view {
		_, mut host_view := b.get_view(resolved_host)!
		mut b_ref := &b
		ch := call_on_main_thread[webview.ChildWebview](fn [mut host_view, cfg, mut b_ref, origin] () !webview.ChildWebview {
			return webview.add_view_child_webview(mut host_view, cfg, mut b_ref.router,
				origin)
		}) or {
			// When a host backend does not implement MultiWebviewHost (e.g. MockBackend
			// or mobile), allow unsupported error to surface unless running on a test double.
			if err is webview.UnsupportedError {
				return err
			}
			return err
		}
		native_child = ch
	}

	rec := ChildWebviewRecord{
		label:          lbl
		host_window_id: resolved_host
		host_label:     host_lbl
		url:            cfg.url
		bounds:         cfg.bounds
		initial_bounds: cfg.bounds
		initial_win:    win_sz
		auto_resize:    cfg.auto_resize
		visible:        cfg.visible
		focused:        cfg.focused
		perms:          cfg.permissions
		origin:         origin
		native:         native_child
	}
	w5.mu.lock()
	if cfg.focused {
		for k, mut existing in w5.children {
			if existing.host_window_id == resolved_host {
				existing.focused = false
				w5.children[k] = existing
			}
		}
	}
	w5.children[lbl] = rec
	w5.mu.unlock()
	return child_record_to_summary(rec)
}

// child_webview_permissions returns the isolated `PermissionSet` for child webview `label`.
pub fn (mut b WebviewBackend) child_webview_permissions(label string) !capabilities.PermissionSet {
	w5 := b.wave5_state()
	w5.mu.lock()
	defer { w5.mu.unlock() }
	rec := w5.children[label.trim_space()] or {
		return error('vulpi.runtime: unknown child webview "${label}"')
	}
	return rec.perms
}

// notify_host_window_resized updates all child webviews embedded inside `host_window_id`
// according to their `AutoResizeConfig`.
pub fn (mut b WebviewBackend) notify_host_window_resized(host_window_id int, width int, height int) {
	if width <= 0 || height <= 0 {
		return
	}
	new_win := webview.WindowSize{
		width:  width
		height: height
	}
	mut w5 := b.wave5_state()
	w5.mu.lock()
	w5.host_window_sizes[host_window_id] = new_win
	mut updated := []ChildWebviewRecord{}
	for k, mut rec in w5.children {
		if rec.host_window_id == host_window_id {
			rec.bounds = webview.compute_resized_bounds(rec.initial_bounds, rec.initial_win,
				new_win, rec.auto_resize)
			w5.children[k] = rec
			updated << rec
		}
	}
	w5.mu.unlock()
	for rec in updated {
		if mut ch := rec.native {
			nb := rec.bounds
			run_on_main_thread(fn [mut ch, nb] () ! {
				ch.set_bounds(nb)!
			}) or {}
		}
	}
}

// create_child_webview creates a positioned child webview from an IPC request.
pub fn (mut b WebviewBackend) create_child_webview(caller_window string, inp hosts.ChildWebviewCreateInput) !hosts.ChildWebviewSummaryPayload {
	mut host_id := inp.host_window_id
	if host_id <= 0 {
		host_lbl := if inp.host_label.trim_space() != '' {
			inp.host_label.trim_space()
		} else {
			caller_window.trim_space()
		}
		if host_lbl != '' {
			b.mu.lock()
			host_id = b.label_to_id[host_lbl] or { 0 }
			b.mu.unlock()
		}
	}
	// Resolve label-scoped capabilities from manifest if declared; otherwise deny-all empty set!
	perms := b.permissions_for_label(inp.label.trim_space())
	cfg := webview.ChildWebviewConfig{
		label:                 inp.label
		url:                   inp.url
		bounds:                bounds_from_host(inp.bounds)
		auto_resize:           auto_resize_from_host(inp.auto_resize)
		visible:               inp.visible
		focused:               inp.focused
		transparent:           inp.transparent
		background_color:      webview.RgbaColor{
			r:   inp.bg_r
			g:   inp.bg_g
			b:   inp.bg_b
			a:   inp.bg_a
			set: inp.has_background_color
		}
		user_agent:            inp.user_agent
		zoom:                  inp.zoom
		zoom_hotkeys_enabled:  inp.zoom_hotkeys_enabled
		incognito:             inp.incognito
		data_directory:        inp.data_directory
		data_store_identifier: inp.data_store_identifier
		proxy_url:             inp.proxy_url
		permissions:           perms
		custom_schemes:        b.cfg.custom_schemes.clone()
	}
	return b.add_child_webview(host_id, cfg)
}

// list_child_webviews returns open child webviews (all if `host_window_id <= 0`, or filtered by host).
pub fn (mut b WebviewBackend) list_child_webviews(host_window_id int) ![]hosts.ChildWebviewSummaryPayload {
	w5 := b.wave5_state()
	w5.mu.lock()
	defer { w5.mu.unlock() }
	mut out := []hosts.ChildWebviewSummaryPayload{cap: w5.children.len}
	for _, rec in w5.children {
		if host_window_id <= 0 || rec.host_window_id == host_window_id {
			out << child_record_to_summary(rec)
		}
	}
	return out
}

// set_child_webview_bounds updates a child webview's logical bounds inside its host window.
pub fn (mut b WebviewBackend) set_child_webview_bounds(label string, bounds hosts.WebviewBoundsPayload) ! {
	nb := bounds_from_host(bounds)
	webview.validate_webview_bounds(nb)!
	lbl := label.trim_space()
	mut w5 := b.wave5_state()
	w5.mu.lock()
	mut rec := w5.children[lbl] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown child webview "${lbl}"')
	}
	win_sz := w5.host_window_sizes[rec.host_window_id] or { rec.initial_win }
	rec.bounds = nb
	rec.initial_bounds = nb
	rec.initial_win = win_sz
	native_opt := rec.native
	w5.children[lbl] = rec
	w5.mu.unlock()
	if mut ch := native_opt {
		run_on_main_thread(fn [mut ch, nb] () ! {
			ch.set_bounds(nb)!
		})!
	}
}

// set_child_webview_auto_resize updates a child webview's auto-resize configuration.
pub fn (mut b WebviewBackend) set_child_webview_auto_resize(label string, ar hosts.WebviewAutoResizePayload) ! {
	cfg := auto_resize_from_host(ar)
	lbl := label.trim_space()
	mut w5 := b.wave5_state()
	w5.mu.lock()
	mut rec := w5.children[lbl] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown child webview "${lbl}"')
	}
	rec.auto_resize = cfg
	native_opt := rec.native
	w5.children[lbl] = rec
	w5.mu.unlock()
	if mut ch := native_opt {
		run_on_main_thread(fn [mut ch, cfg] () ! {
			ch.set_auto_resize(cfg)!
		})!
	}
}

// focus_child_webview moves focus to `label` (or back to the host window's primary view when empty).
pub fn (mut b WebviewBackend) focus_child_webview(host_window_id int, label string) ! {
	lbl := label.trim_space()
	mut w5 := b.wave5_state()
	if lbl == '' {
		resolved := b.resolve_window_id(host_window_id) or { host_window_id }
		w5.mu.lock()
		for k, mut rec in w5.children {
			if rec.host_window_id == resolved {
				rec.focused = false
				w5.children[k] = rec
			}
		}
		w5.mu.unlock()
		if _, mut view := b.get_view(resolved) {
			run_on_main_thread(fn [mut view] () ! {
				webview.focus_view_child_webview(mut view, '')!
			})!
		}
		return
	}
	w5.mu.lock()
	target := w5.children[lbl] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown child webview "${lbl}"')
	}
	host_id := target.host_window_id
	for k, mut rec in w5.children {
		if rec.host_window_id == host_id {
			rec.focused = (k == lbl)
			w5.children[k] = rec
		}
	}
	native_opt := target.native
	w5.mu.unlock()
	if ch := native_opt {
		run_on_main_thread(fn [ch] () ! {
			ch.focus()!
		})!
	}
}

// set_child_webview_visible shows or hides a child webview.
pub fn (mut b WebviewBackend) set_child_webview_visible(label string, visible bool) ! {
	lbl := label.trim_space()
	mut w5 := b.wave5_state()
	w5.mu.lock()
	mut rec := w5.children[lbl] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown child webview "${lbl}"')
	}
	rec.visible = visible
	native_opt := rec.native
	w5.children[lbl] = rec
	w5.mu.unlock()
	if mut ch := native_opt {
		run_on_main_thread(fn [mut ch, visible] () ! {
			ch.set_visible(visible)!
		})!
	}
}

// navigate_child_webview loads `url` inside a child webview.
pub fn (mut b WebviewBackend) navigate_child_webview(label string, url string) ! {
	webview.validate_url_with_schemes(url, b.cfg.custom_schemes)!
	lbl := label.trim_space()
	mut w5 := b.wave5_state()
	w5.mu.lock()
	mut rec := w5.children[lbl] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown child webview "${lbl}"')
	}
	rec.url = url
	native_opt := rec.native
	w5.children[lbl] = rec
	w5.mu.unlock()
	if ch := native_opt {
		run_on_main_thread(fn [ch, url] () ! {
			ch.navigate(url)!
		})!
	}
}

// close_child_webview closes one child webview while leaving the host window
// and all sibling child webviews running.
pub fn (mut b WebviewBackend) close_child_webview(label string) ! {
	lbl := label.trim_space()
	mut w5 := b.wave5_state()
	w5.mu.lock()
	rec := w5.children[lbl] or {
		w5.mu.unlock()
		return error('vulpi.runtime: unknown child webview "${lbl}"')
	}
	w5.children.delete(lbl)
	native_opt := rec.native
	w5.mu.unlock()
	if mut ch := native_opt {
		run_on_main_thread(fn [mut ch] () ! {
			ch.close()!
		})!
	}
}

fn (mut b WebviewBackend) cleanup_wave5_window_state(window_id int) {
	mut w5 := b.wave5_state()
	w5.mu.lock()
	w5.zoom_levels.delete(window_id)
	w5.user_agents.delete(window_id)
	w5.init_scripts.delete(window_id)
	w5.download_handlers.delete(window_id)
	w5.new_window_handlers.delete(window_id)
	w5.host_window_sizes.delete(window_id)
	mut drop_children := []string{}
	for lbl, rec in w5.children {
		if rec.host_window_id == window_id {
			drop_children << lbl
		}
	}
	for lbl in drop_children {
		w5.children.delete(lbl)
	}
	w5.mu.unlock()
}

// WebviewWave5Host adapts `WebviewBackend` to `hosts.Wave5WebviewHost`.
struct WebviewWave5Host {
mut:
	backend &WebviewBackend
}

fn (mut h WebviewWave5Host) set_webview_zoom(window_id int, factor f64) ! {
	h.backend.set_webview_zoom(window_id, factor)!
}

fn (mut h WebviewWave5Host) webview_zoom(window_id int) !f64 {
	return h.backend.webview_zoom(window_id)
}

fn (mut h WebviewWave5Host) set_webview_background_color(window_id int, r u8, g u8, b_ch u8, a u8) ! {
	h.backend.set_webview_background_color(window_id, r, g, b_ch, a)!
}

fn (mut h WebviewWave5Host) set_webview_user_agent(window_id int, user_agent string) ! {
	h.backend.set_webview_user_agent(window_id, user_agent)!
}

fn (mut h WebviewWave5Host) add_webview_init_script(window_id int, script string, for_all_frames bool) ! {
	h.backend.add_webview_init_script(window_id, script, for_all_frames)!
}

fn (mut h WebviewWave5Host) webview_cookies(window_id int) ![]hosts.WebviewCookiePayload {
	return h.backend.webview_cookies(window_id)
}

fn (mut h WebviewWave5Host) webview_cookies_for_url(window_id int, url string) ![]hosts.WebviewCookiePayload {
	return h.backend.webview_cookies_for_url(window_id, url)
}

fn (mut h WebviewWave5Host) webview_set_cookie(window_id int, cookie hosts.WebviewCookiePayload) ! {
	h.backend.webview_set_cookie(window_id, cookie)!
}

fn (mut h WebviewWave5Host) webview_delete_cookie(window_id int, cookie hosts.WebviewCookiePayload) ! {
	h.backend.webview_delete_cookie(window_id, cookie)!
}

fn (mut h WebviewWave5Host) webview_clear_browsing_data(window_id int) ! {
	h.backend.webview_clear_browsing_data(window_id)!
}

fn (mut h WebviewWave5Host) set_webview_download_handler(window_id int, enabled bool, timeout_ms int) ! {
	h.backend.set_webview_download_handler(window_id, enabled, timeout_ms)!
}

fn (mut h WebviewWave5Host) respond_webview_download(window_id int, request_id string, allow bool, destination string) ! {
	h.backend.respond_webview_download(window_id, request_id, allow, destination)!
}

fn (mut h WebviewWave5Host) set_webview_new_window_handler(window_id int, enabled bool, timeout_ms int) ! {
	h.backend.set_webview_new_window_handler(window_id, enabled, timeout_ms)!
}

fn (mut h WebviewWave5Host) respond_webview_new_window(window_id int, request_id string, action string, label string, title string, width int, height int) ! {
	h.backend.respond_webview_new_window(window_id, request_id, action, label, title,
		width, height)!
}

fn (mut h WebviewWave5Host) create_child_webview(caller_window string, inp hosts.ChildWebviewCreateInput) !hosts.ChildWebviewSummaryPayload {
	return h.backend.create_child_webview(caller_window, inp)
}

fn (mut h WebviewWave5Host) list_child_webviews(host_window_id int) ![]hosts.ChildWebviewSummaryPayload {
	return h.backend.list_child_webviews(host_window_id)
}

fn (mut h WebviewWave5Host) set_child_webview_bounds(label string, bounds hosts.WebviewBoundsPayload) ! {
	h.backend.set_child_webview_bounds(label, bounds)!
}

fn (mut h WebviewWave5Host) set_child_webview_auto_resize(label string, ar hosts.WebviewAutoResizePayload) ! {
	h.backend.set_child_webview_auto_resize(label, ar)!
}

fn (mut h WebviewWave5Host) focus_child_webview(host_window_id int, label string) ! {
	h.backend.focus_child_webview(host_window_id, label)!
}

fn (mut h WebviewWave5Host) set_child_webview_visible(label string, visible bool) ! {
	h.backend.set_child_webview_visible(label, visible)!
}

fn (mut h WebviewWave5Host) navigate_child_webview(label string, url string) ! {
	h.backend.navigate_child_webview(label, url)!
}

fn (mut h WebviewWave5Host) close_child_webview(label string) ! {
	h.backend.close_child_webview(label)!
}
