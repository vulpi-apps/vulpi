// Capability-gated IPC adapters for Wave 5 Track 1 (`#266`-`#269`):
//   - Zoom, background color, User-Agent, and init scripts (`#266`):
//     `webview.set_zoom`, `webview.get_zoom`, `webview.set_background_color`,
//     `webview.set_user_agent`, `webview.add_init_script`
//   - Cookie access & clearing browsing data (`#267`, explicit non-wildcard capability required):
//     `webview.cookies`, `webview.cookies_for_url`, `webview.set_cookie`,
//     `webview.delete_cookie`, `webview.clear_browsing_data`
//   - Downloads & host-answered `window.open` (`#268`):
//     `webview.set_download_handler`, `webview.respond_download`,
//     `webview.set_new_window_handler`, `webview.respond_new_window`
//   - Multiple positioned child webviews in one window (`#269`):
//     `webview.create_child`, `webview.list_children`, `webview.set_child_bounds`,
//     `webview.set_child_auto_resize`, `webview.focus_child`,
//     `webview.set_child_visible`, `webview.navigate_child`, `webview.close_child`
module adapters

import json2
import vulpi.ipc
import vulpi.plugins.hosts

// command_webview_set_zoom is the capability and IPC command name for `webview.set_zoom`.
pub const command_webview_set_zoom = 'webview.set_zoom'

// command_webview_get_zoom is the capability and IPC command name for `webview.get_zoom`.
pub const command_webview_get_zoom = 'webview.get_zoom'

// command_webview_set_background_color is the capability and IPC command name for `webview.set_background_color`.
pub const command_webview_set_background_color = 'webview.set_background_color'

// command_webview_set_user_agent is the capability and IPC command name for `webview.set_user_agent`.
pub const command_webview_set_user_agent = 'webview.set_user_agent'

// command_webview_add_init_script is the capability and IPC command name for `webview.add_init_script`.
pub const command_webview_add_init_script = 'webview.add_init_script'

// command_webview_cookies is the capability and IPC command name for `webview.cookies`.
pub const command_webview_cookies = 'webview.cookies'

// command_webview_cookies_for_url is the capability and IPC command name for `webview.cookies_for_url`.
pub const command_webview_cookies_for_url = 'webview.cookies_for_url'

// command_webview_set_cookie is the capability and IPC command name for `webview.set_cookie`.
pub const command_webview_set_cookie = 'webview.set_cookie'

// command_webview_delete_cookie is the capability and IPC command name for `webview.delete_cookie`.
pub const command_webview_delete_cookie = 'webview.delete_cookie'

// command_webview_clear_browsing_data is the capability and IPC command name for `webview.clear_browsing_data`.
pub const command_webview_clear_browsing_data = 'webview.clear_browsing_data'

// command_webview_set_download_handler is the capability and IPC command name for `webview.set_download_handler`.
pub const command_webview_set_download_handler = 'webview.set_download_handler'

// command_webview_respond_download is the capability and IPC command name for `webview.respond_download`.
pub const command_webview_respond_download = 'webview.respond_download'

// command_webview_set_new_window_handler is the capability and IPC command name for `webview.set_new_window_handler`.
pub const command_webview_set_new_window_handler = 'webview.set_new_window_handler'

// command_webview_respond_new_window is the capability and IPC command name for `webview.respond_new_window`.
pub const command_webview_respond_new_window = 'webview.respond_new_window'

// command_webview_create_child is the capability and IPC command name for `webview.create_child`.
pub const command_webview_create_child = 'webview.create_child'

// command_webview_list_children is the capability and IPC command name for `webview.list_children`.
pub const command_webview_list_children = 'webview.list_children'

// command_webview_set_child_bounds is the capability and IPC command name for `webview.set_child_bounds`.
pub const command_webview_set_child_bounds = 'webview.set_child_bounds'

// command_webview_set_child_auto_resize is the capability and IPC command name for `webview.set_child_auto_resize`.
pub const command_webview_set_child_auto_resize = 'webview.set_child_auto_resize'

// command_webview_focus_child is the capability and IPC command name for `webview.focus_child`.
pub const command_webview_focus_child = 'webview.focus_child'

// command_webview_set_child_visible is the capability and IPC command name for `webview.set_child_visible`.
pub const command_webview_set_child_visible = 'webview.set_child_visible'

// command_webview_navigate_child is the capability and IPC command name for `webview.navigate_child`.
pub const command_webview_navigate_child = 'webview.navigate_child'

// command_webview_close_child is the capability and IPC command name for `webview.close_child`.
pub const command_webview_close_child = 'webview.close_child'

// Wave5Track1State holds the optional runtime `hosts.Wave5WebviewHost`.
@[heap]
pub struct Wave5Track1State {
mut:
	webview_host ?hosts.Wave5WebviewHost
}

fn (a Adapters) w5_state() &Wave5Track1State {
	mut st := a.state
	st.mu.lock()
	if isnil(st.wave5_t1) {
		st.wave5_t1 = &Wave5Track1State{}
	}
	w5 := st.wave5_t1
	st.mu.unlock()
	return w5
}

// set_wave5_webview_host attaches a runtime `hosts.Wave5WebviewHost`.
pub fn (a Adapters) set_wave5_webview_host(host hosts.Wave5WebviewHost) {
	mut w5 := a.w5_state()
	mut st := a.state
	st.mu.lock()
	w5.webview_host = host
	st.mu.unlock()
}

fn (a Adapters) require_wave5_webview_host() !hosts.Wave5WebviewHost {
	w5 := a.w5_state()
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if h := w5.webview_host {
		return h
	}
	wh := st.window_host
	if wh is hosts.Wave5WebviewHost {
		return wh
	}
	return error('vulpi.plugins.adapters: Wave5WebviewHost is not attached')
}

// require_explicit_cookie_capability checks both normal capability authorization
// AND requires an explicit non-wildcard capability entry matching `cmd` so that
// a blanket `*` capability never accidentally exposes HttpOnly cookies to the page (#267).
fn (a Adapters) require_explicit_cookie_capability(cmd string) ! {
	a.require_capability(cmd)!
	mut has_explicit := false
	for cap in a.perms.allow {
		if cap.command == cmd {
			has_explicit = true
			break
		}
	}
	if !has_explicit {
		return error('capability denied: "${cmd}" requires an explicit non-wildcard capability grant')
	}
}

fn (a Adapters) resolve_w5_window_id(m map[string]json2.Any) !int {
	wid, lbl := pick_w4_window_target(m)
	if wid > 0 {
		return wid
	}
	if lbl != '' {
		mut st := a.state
		st.mu.lock()
		wh := st.window_host
		st.mu.unlock()
		if wh is hosts.WindowMultiHost {
			mut host := wh
			if found := host.window_by_label(lbl) {
				return found.window_id
			}
			return error('vulpi.plugins.adapters: unknown window label "${lbl}"')
		}
	}
	return 0
}

fn pick_sub_map(m map[string]json2.Any, keys []string) map[string]json2.Any {
	for k in keys {
		if sub := m[k] {
			if sub is map[string]json2.Any {
				return sub.as_map()
			}
		}
	}
	return m.clone()
}

fn parse_w5_cookie(m map[string]json2.Any, caller string) !hosts.WebviewCookiePayload {
	cm := pick_sub_map(m, ['cookie'])
	name := pick_json_string(cm, ['name']).trim_space()
	domain := pick_json_string(cm, ['domain']).trim_space()
	if name == '' || domain == '' {
		return error('${caller}: cookie requires non-empty "name" and "domain"')
	}
	path_raw := pick_json_string(cm, ['path']).trim_space()
	same_site := pick_json_string(cm, ['same_site', 'sameSite']).trim_space()
	exp_f := pick_w4_f64(cm, ['expires'], 0.0)
	return hosts.WebviewCookiePayload{
		name:      name
		value:     pick_json_string(cm, ['value'])
		domain:    domain
		path:      if path_raw != '' { path_raw } else { '/' }
		http_only: pick_json_bool(cm, ['http_only', 'httpOnly'], false)
		secure:    pick_json_bool(cm, ['secure'], false)
		same_site: if same_site != '' { same_site } else { 'lax' }
		expires:   i64(exp_f)
	}
}

fn parse_w5_bounds(m map[string]json2.Any, caller string) !hosts.WebviewBoundsPayload {
	bm := pick_sub_map(m, ['bounds'])
	x := pick_w4_f64(bm, ['x'], 0.0)
	y := pick_w4_f64(bm, ['y'], 0.0)
	w := pick_w4_f64(bm, ['width', 'w'], 0.0)
	h := pick_w4_f64(bm, ['height', 'h'], 0.0)
	if x < 0 || y < 0 || w <= 0 || h <= 0 || w > 16384 || h > 16384 {
		return error('${caller}: bounds require non-negative x/y and positive width/height (<= 16384)')
	}
	return hosts.WebviewBoundsPayload{
		x:      x
		y:      y
		width:  w
		height: h
	}
}

fn parse_w5_auto_resize(m map[string]json2.Any) hosts.WebviewAutoResizePayload {
	am := pick_sub_map(m, ['auto_resize', 'autoResize'])
	return hosts.WebviewAutoResizePayload{
		proportional: pick_json_bool(am, ['proportional'], false)
		pin_left:     pick_json_bool(am, ['pin_left', 'pinLeft'], true)
		pin_top:      pick_json_bool(am, ['pin_top', 'pinTop'], true)
		pin_right:    pick_json_bool(am, ['pin_right', 'pinRight'], false)
		pin_bottom:   pick_json_bool(am, ['pin_bottom', 'pinBottom'], false)
	}
}

// handle_webview_set_zoom handles `webview.set_zoom`.
pub fn (a Adapters) handle_webview_set_zoom(msg ipc.Message) !string {
	a.require_capability(command_webview_set_zoom)!
	m := decode_w4_map(msg.payload, command_webview_set_zoom)!
	factor := pick_w4_f64(m, ['factor', 'zoom', 'scaleFactor', 'scale_factor'], -1.0)
	if factor < 0.1 || factor > 10.0 {
		return error('${command_webview_set_zoom}: factor must be in 0.1..10.0')
	}
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.set_webview_zoom(wid, factor)!
	return json2.encode({
		'ok':     json2.Any(true)
		'factor': json2.Any(factor)
	})
}

// handle_webview_get_zoom handles `webview.get_zoom`.
pub fn (a Adapters) handle_webview_get_zoom(msg ipc.Message) !string {
	a.require_capability(command_webview_get_zoom)!
	m := decode_w4_map(msg.payload, command_webview_get_zoom)!
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	factor := host.webview_zoom(wid)!
	return json2.encode({
		'factor': json2.Any(factor)
	})
}

// handle_webview_set_background_color handles `webview.set_background_color`.
pub fn (a Adapters) handle_webview_set_background_color(msg ipc.Message) !string {
	a.require_capability(command_webview_set_background_color)!
	m := decode_w4_map(msg.payload, command_webview_set_background_color)!
	r, g, b, alpha := parse_w4_rgba(m, command_webview_set_background_color)!
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.set_webview_background_color(wid, r, g, b, alpha)!
	return '{"ok":true}'
}

// handle_webview_set_user_agent handles `webview.set_user_agent`.
pub fn (a Adapters) handle_webview_set_user_agent(msg ipc.Message) !string {
	a.require_capability(command_webview_set_user_agent)!
	m := decode_w4_map(msg.payload, command_webview_set_user_agent)!
	ua := pick_json_string(m, ['user_agent', 'userAgent'])
	if ua.contains('\0') || ua.contains('\r') || ua.contains('\n') {
		return error('${command_webview_set_user_agent}: user_agent must not contain control characters')
	}
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.set_webview_user_agent(wid, ua)!
	return '{"ok":true}'
}

// handle_webview_add_init_script handles `webview.add_init_script`.
pub fn (a Adapters) handle_webview_add_init_script(msg ipc.Message) !string {
	a.require_capability(command_webview_add_init_script)!
	m := decode_w4_map(msg.payload, command_webview_add_init_script)!
	script := pick_json_string(m, ['script'])
	if script.trim_space() == '' || script.contains('\0') {
		return error('${command_webview_add_init_script}: requires non-empty NUL-free "script"')
	}
	for_all := pick_json_bool(m, ['for_all_frames', 'forAllFrames'], false)
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.add_webview_init_script(wid, script, for_all)!
	return '{"ok":true}'
}

// handle_webview_cookies handles `webview.cookies` (requires explicit non-wildcard capability).
pub fn (a Adapters) handle_webview_cookies(msg ipc.Message) !string {
	a.require_explicit_cookie_capability(command_webview_cookies)!
	m := decode_w4_map(msg.payload, command_webview_cookies)!
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	cookies := host.webview_cookies(wid)!
	return json2.encode(cookies)
}

// handle_webview_cookies_for_url handles `webview.cookies_for_url` (requires explicit non-wildcard capability).
pub fn (a Adapters) handle_webview_cookies_for_url(msg ipc.Message) !string {
	a.require_explicit_cookie_capability(command_webview_cookies_for_url)!
	m := decode_w4_map(msg.payload, command_webview_cookies_for_url)!
	url := pick_json_string(m, ['url']).trim_space()
	if url == '' || url.contains('\0') {
		return error('${command_webview_cookies_for_url}: requires non-empty "url"')
	}
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	cookies := host.webview_cookies_for_url(wid, url)!
	return json2.encode(cookies)
}

// handle_webview_set_cookie handles `webview.set_cookie` (requires explicit non-wildcard capability).
pub fn (a Adapters) handle_webview_set_cookie(msg ipc.Message) !string {
	a.require_explicit_cookie_capability(command_webview_set_cookie)!
	m := decode_w4_map(msg.payload, command_webview_set_cookie)!
	cookie := parse_w5_cookie(m, command_webview_set_cookie)!
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.webview_set_cookie(wid, cookie)!
	return '{"ok":true}'
}

// handle_webview_delete_cookie handles `webview.delete_cookie` (requires explicit non-wildcard capability).
pub fn (a Adapters) handle_webview_delete_cookie(msg ipc.Message) !string {
	a.require_explicit_cookie_capability(command_webview_delete_cookie)!
	m := decode_w4_map(msg.payload, command_webview_delete_cookie)!
	cookie := parse_w5_cookie(m, command_webview_delete_cookie)!
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.webview_delete_cookie(wid, cookie)!
	return '{"ok":true}'
}

// handle_webview_clear_browsing_data handles `webview.clear_browsing_data`.
pub fn (a Adapters) handle_webview_clear_browsing_data(msg ipc.Message) !string {
	a.require_explicit_cookie_capability(command_webview_clear_browsing_data)!
	m := decode_w4_map(msg.payload, command_webview_clear_browsing_data)!
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.webview_clear_browsing_data(wid)!
	return '{"ok":true}'
}

// handle_webview_set_download_handler handles `webview.set_download_handler`.
pub fn (a Adapters) handle_webview_set_download_handler(msg ipc.Message) !string {
	a.require_capability(command_webview_set_download_handler)!
	m := decode_w4_map(msg.payload, command_webview_set_download_handler)!
	enabled := pick_json_bool(m, ['enabled'], true)
	timeout_ms := pick_json_int(m, ['timeout_ms', 'timeoutMs'], 5000)
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.set_webview_download_handler(wid, enabled, timeout_ms)!
	return '{"ok":true}'
}

// handle_webview_respond_download handles `webview.respond_download`.
pub fn (a Adapters) handle_webview_respond_download(msg ipc.Message) !string {
	a.require_capability(command_webview_respond_download)!
	m := decode_w4_map(msg.payload, command_webview_respond_download)!
	req_id := pick_json_string(m, ['request_id', 'requestId']).trim_space()
	if req_id == '' {
		return error('${command_webview_respond_download}: requires non-empty "request_id"')
	}
	allow := pick_json_bool(m, ['allow'], false)
	dest := pick_json_string(m, ['destination', 'path'])
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.respond_webview_download(wid, req_id, allow, dest)!
	return '{"ok":true}'
}

// handle_webview_set_new_window_handler handles `webview.set_new_window_handler`.
pub fn (a Adapters) handle_webview_set_new_window_handler(msg ipc.Message) !string {
	a.require_capability(command_webview_set_new_window_handler)!
	m := decode_w4_map(msg.payload, command_webview_set_new_window_handler)!
	enabled := pick_json_bool(m, ['enabled'], true)
	timeout_ms := pick_json_int(m, ['timeout_ms', 'timeoutMs'], 5000)
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.set_webview_new_window_handler(wid, enabled, timeout_ms)!
	return '{"ok":true}'
}

// handle_webview_respond_new_window handles `webview.respond_new_window`.
pub fn (a Adapters) handle_webview_respond_new_window(msg ipc.Message) !string {
	a.require_capability(command_webview_respond_new_window)!
	m := decode_w4_map(msg.payload, command_webview_respond_new_window)!
	req_id := pick_json_string(m, ['request_id', 'requestId']).trim_space()
	if req_id == '' {
		return error('${command_webview_respond_new_window}: requires non-empty "request_id"')
	}
	action := pick_json_string(m, ['action']).trim_space()
	label := pick_json_string(m, ['label']).trim_space()
	title := pick_json_string(m, ['title']).trim_space()
	width := pick_json_int(m, ['width'], 0)
	height := pick_json_int(m, ['height'], 0)
	wid := a.resolve_w5_window_id(m)!
	mut host := a.require_wave5_webview_host()!
	host.respond_webview_new_window(wid, req_id, action, label, title, width, height)!
	return '{"ok":true}'
}

// handle_webview_create_child handles `webview.create_child`.
pub fn (a Adapters) handle_webview_create_child(msg ipc.Message) !string {
	a.require_capability(command_webview_create_child)!
	m := decode_w4_map(msg.payload, command_webview_create_child)!
	label := pick_json_string(m, ['label']).trim_space()
	if label == '' || label.contains('\0') {
		return error('${command_webview_create_child}: requires non-empty "label"')
	}
	bounds := parse_w5_bounds(m, command_webview_create_child)!
	ar := parse_w5_auto_resize(m)
	mut has_bg := false
	mut bg_r := u8(0)
	mut bg_g := u8(0)
	mut bg_b := u8(0)
	mut bg_a := u8(255)
	if bg_any := m['background_color'] {
		if bg_any is map[string]json2.Any {
			r, g, b, al := parse_w4_rgba(bg_any.as_map(), command_webview_create_child)!
			has_bg = true
			bg_r = r
			bg_g = g
			bg_b = b
			bg_a = al
		} else if bg_any is string && bg_any.trim_space() != '' {
			r, g, b, al := parse_w4_rgba({
				'color': bg_any
			}, command_webview_create_child)!
			has_bg = true
			bg_r = r
			bg_g = g
			bg_b = b
			bg_a = al
		}
	} else if bg_any := m['backgroundColor'] {
		if bg_any is map[string]json2.Any {
			r, g, b, al := parse_w4_rgba(bg_any.as_map(), command_webview_create_child)!
			has_bg = true
			bg_r = r
			bg_g = g
			bg_b = b
			bg_a = al
		} else if bg_any is string && bg_any.trim_space() != '' {
			r, g, b, al := parse_w4_rgba({
				'color': bg_any
			}, command_webview_create_child)!
			has_bg = true
			bg_r = r
			bg_g = g
			bg_b = b
			bg_a = al
		}
	}
	inp := hosts.ChildWebviewCreateInput{
		host_window_id:        pick_json_int(m, ['host_window_id', 'hostWindowId', 'window_id',
			'windowId'],
			0)
		host_label:            pick_json_string(m, ['host_label', 'hostLabel', 'window']).trim_space()
		label:                 label
		url:                   pick_json_string(m, ['url']).trim_space()
		bounds:                bounds
		auto_resize:           ar
		visible:               pick_json_bool(m, ['visible'], true)
		focused:               pick_json_bool(m, ['focused'], false)
		transparent:           pick_json_bool(m, ['transparent'], false)
		has_background_color:  has_bg
		bg_r:                  bg_r
		bg_g:                  bg_g
		bg_b:                  bg_b
		bg_a:                  bg_a
		user_agent:            pick_json_string(m, ['user_agent', 'userAgent'])
		zoom:                  pick_w4_f64(m, ['zoom'], 0.0)
		zoom_hotkeys_enabled:  pick_json_bool(m, ['zoom_hotkeys_enabled', 'zoomHotkeysEnabled'],
			true)
		incognito:             pick_json_bool(m, ['incognito'], false)
		data_directory:        pick_json_string(m, ['data_directory', 'dataDirectory'])
		data_store_identifier: pick_json_string(m, ['data_store_identifier', 'dataStoreIdentifier'])
		proxy_url:             pick_json_string(m, ['proxy_url', 'proxyUrl'])
	}
	mut host := a.require_wave5_webview_host()!
	summary := host.create_child_webview(a.window, inp)!
	return json2.encode(summary)
}

// handle_webview_list_children handles `webview.list_children`.
pub fn (a Adapters) handle_webview_list_children(msg ipc.Message) !string {
	a.require_capability(command_webview_list_children)!
	m := decode_w4_map(msg.payload, command_webview_list_children)!
	host_wid := pick_json_int(m, ['host_window_id', 'hostWindowId', 'window_id', 'windowId'], 0)
	mut host := a.require_wave5_webview_host()!
	items := host.list_child_webviews(host_wid)!
	return json2.encode(items)
}

// handle_webview_set_child_bounds handles `webview.set_child_bounds`.
pub fn (a Adapters) handle_webview_set_child_bounds(msg ipc.Message) !string {
	a.require_capability(command_webview_set_child_bounds)!
	m := decode_w4_map(msg.payload, command_webview_set_child_bounds)!
	label := pick_json_string(m, ['label']).trim_space()
	if label == '' {
		return error('${command_webview_set_child_bounds}: requires non-empty "label"')
	}
	bounds := parse_w5_bounds(m, command_webview_set_child_bounds)!
	mut host := a.require_wave5_webview_host()!
	host.set_child_webview_bounds(label, bounds)!
	return '{"ok":true}'
}

// handle_webview_set_child_auto_resize handles `webview.set_child_auto_resize`.
pub fn (a Adapters) handle_webview_set_child_auto_resize(msg ipc.Message) !string {
	a.require_capability(command_webview_set_child_auto_resize)!
	m := decode_w4_map(msg.payload, command_webview_set_child_auto_resize)!
	label := pick_json_string(m, ['label']).trim_space()
	if label == '' {
		return error('${command_webview_set_child_auto_resize}: requires non-empty "label"')
	}
	ar := parse_w5_auto_resize(m)
	mut host := a.require_wave5_webview_host()!
	host.set_child_webview_auto_resize(label, ar)!
	return '{"ok":true}'
}

// handle_webview_focus_child handles `webview.focus_child`.
pub fn (a Adapters) handle_webview_focus_child(msg ipc.Message) !string {
	a.require_capability(command_webview_focus_child)!
	m := decode_w4_map(msg.payload, command_webview_focus_child)!
	label := pick_json_string(m, ['label']).trim_space()
	wid := pick_json_int(m, ['host_window_id', 'hostWindowId', 'window_id', 'windowId'], 0)
	mut host := a.require_wave5_webview_host()!
	host.focus_child_webview(wid, label)!
	return '{"ok":true}'
}

// handle_webview_set_child_visible handles `webview.set_child_visible`.
pub fn (a Adapters) handle_webview_set_child_visible(msg ipc.Message) !string {
	a.require_capability(command_webview_set_child_visible)!
	m := decode_w4_map(msg.payload, command_webview_set_child_visible)!
	label := pick_json_string(m, ['label']).trim_space()
	if label == '' {
		return error('${command_webview_set_child_visible}: requires non-empty "label"')
	}
	visible := pick_json_bool(m, ['visible'], true)
	mut host := a.require_wave5_webview_host()!
	host.set_child_webview_visible(label, visible)!
	return '{"ok":true}'
}

// handle_webview_navigate_child handles `webview.navigate_child`.
pub fn (a Adapters) handle_webview_navigate_child(msg ipc.Message) !string {
	a.require_capability(command_webview_navigate_child)!
	m := decode_w4_map(msg.payload, command_webview_navigate_child)!
	label := pick_json_string(m, ['label']).trim_space()
	url := pick_json_string(m, ['url']).trim_space()
	if label == '' || url == '' {
		return error('${command_webview_navigate_child}: requires non-empty "label" and "url"')
	}
	mut host := a.require_wave5_webview_host()!
	host.navigate_child_webview(label, url)!
	return '{"ok":true}'
}

// handle_webview_close_child handles `webview.close_child`.
pub fn (a Adapters) handle_webview_close_child(msg ipc.Message) !string {
	a.require_capability(command_webview_close_child)!
	m := decode_w4_map(msg.payload, command_webview_close_child)!
	label := pick_json_string(m, ['label']).trim_space()
	if label == '' {
		return error('${command_webview_close_child}: requires non-empty "label"')
	}
	mut host := a.require_wave5_webview_host()!
	host.close_child_webview(label)!
	return '{"ok":true}'
}

// register_wave5_track1_adapters registers all 22 Wave 5 Track 1 IPC commands.
pub fn register_wave5_track1_adapters(mut router ipc.Router, a Adapters) {
	router.register(command_webview_set_zoom, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_zoom(msg)!
	})
	router.register(command_webview_get_zoom, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_get_zoom(msg)!
	})
	router.register(command_webview_set_background_color, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_background_color(msg)!
	})
	router.register(command_webview_set_user_agent, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_user_agent(msg)!
	})
	router.register(command_webview_add_init_script, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_add_init_script(msg)!
	})
	router.register(command_webview_cookies, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_cookies(msg)!
	})
	router.register(command_webview_cookies_for_url, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_cookies_for_url(msg)!
	})
	router.register(command_webview_set_cookie, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_cookie(msg)!
	})
	router.register(command_webview_delete_cookie, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_delete_cookie(msg)!
	})
	router.register(command_webview_clear_browsing_data, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_clear_browsing_data(msg)!
	})
	router.register(command_webview_set_download_handler, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_download_handler(msg)!
	})
	router.register(command_webview_respond_download, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_respond_download(msg)!
	})
	router.register(command_webview_set_new_window_handler, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_new_window_handler(msg)!
	})
	router.register(command_webview_respond_new_window, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_respond_new_window(msg)!
	})
	router.register(command_webview_create_child, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_create_child(msg)!
	})
	router.register(command_webview_list_children, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_list_children(msg)!
	})
	router.register(command_webview_set_child_bounds, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_child_bounds(msg)!
	})
	router.register(command_webview_set_child_auto_resize, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_child_auto_resize(msg)!
	})
	router.register(command_webview_focus_child, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_focus_child(msg)!
	})
	router.register(command_webview_set_child_visible, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_set_child_visible(msg)!
	})
	router.register(command_webview_navigate_child, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_navigate_child(msg)!
	})
	router.register(command_webview_close_child, fn [a] (msg ipc.Message) !string {
		return a.handle_webview_close_child(msg)!
	})
}

// wave5_track1_command_specs returns canonical `ipc.CommandSpec` descriptors
// for all 22 Wave 5 Track 1 commands (`#266`-`#269`).
pub fn wave5_track1_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:        command_webview_set_zoom
			description:    'Set the webview page zoom factor (0.1..10.0).'
			capability:     command_webview_set_zoom
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_get_zoom
			description:    'Get the current webview page zoom factor.'
			capability:     command_webview_get_zoom
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_background_color
			description:    'Set the native webview background RGBA color.'
			capability:     command_webview_set_background_color
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_user_agent
			description:    'Override the webview User-Agent string.'
			capability:     command_webview_set_user_agent
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_add_init_script
			description:    'Register an initialization script to run strictly after the bridge on future navigations.'
			capability:     command_webview_add_init_script
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_cookies
			description:    'List all cookies in the webview cookie jar (explicit non-wildcard capability required).'
			capability:     command_webview_cookies
			payload_format: 'json'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:        command_webview_cookies_for_url
			description:    'List cookies matching a URL in the webview cookie jar (explicit non-wildcard capability required).'
			capability:     command_webview_cookies_for_url
			payload_format: 'json'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_cookie
			description:    'Add or update a cookie in the webview cookie jar (explicit non-wildcard capability required).'
			capability:     command_webview_set_cookie
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_delete_cookie
			description:    'Delete a cookie from the webview cookie jar (explicit non-wildcard capability required).'
			capability:     command_webview_delete_cookie
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_clear_browsing_data
			description:    'Clear cookies, cache, localStorage, and IndexedDB (explicit non-wildcard capability required).'
			capability:     command_webview_clear_browsing_data
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_download_handler
			description:    'Enable or disable page download request notifications with bounded timeout.'
			capability:     command_webview_set_download_handler
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_respond_download
			description:    'Allow (with destination) or veto a pending webview:download_requested event.'
			capability:     command_webview_respond_download
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_new_window_handler
			description:    'Enable or disable page window.open / target=_blank notifications.'
			capability:     command_webview_set_new_window_handler
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_respond_new_window
			description:    'Answer a pending webview:new_window_requested event (deny, allow_in_current, or open_managed_window).'
			capability:     command_webview_respond_new_window
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_create_child
			description:    'Create and embed a positioned child webview inside a host window.'
			capability:     command_webview_create_child
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_list_children
			description:    'List open child webviews attached to a host window or across all windows.'
			capability:     command_webview_list_children
			payload_format: 'json'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_child_bounds
			description:    'Update the logical bounds (x, y, width, height) of a child webview.'
			capability:     command_webview_set_child_bounds
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_child_auto_resize
			description:    'Update the auto-resize pin/proportional rules of a child webview.'
			capability:     command_webview_set_child_auto_resize
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_focus_child
			description:    'Move keyboard focus to a child webview (or back to the primary view).'
			capability:     command_webview_focus_child
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_set_child_visible
			description:    'Show or hide a child webview.'
			capability:     command_webview_set_child_visible
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_navigate_child
			description:    'Navigate a child webview to a new URL.'
			capability:     command_webview_navigate_child
			payload_format: 'json'
			output_kind:    .object_type
		},
		ipc.CommandSpec{
			command:        command_webview_close_child
			description:    'Close a child webview without closing the host window or sibling views.'
			capability:     command_webview_close_child
			payload_format: 'json'
			output_kind:    .object_type
		},
	]
}
