module adapters

import json2
import os
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.hosts
import vulpi.plugins.log

struct FakeWave5Host {
mut:
	zoom          f64 = 1.0
	bg_r          u8
	bg_g          u8
	bg_b          u8
	bg_a          u8 = 255
	user_agent    string
	init_scripts  []string
	cookies       []hosts.WebviewCookiePayload
	cleared       bool
	dl_enabled    bool
	dl_responses  map[string]string
	nw_enabled    bool
	nw_responses  map[string]string
	children      map[string]hosts.ChildWebviewSummaryPayload
	focused_child string
}

fn (mut h FakeWave5Host) set_webview_zoom(_wid int, factor f64) ! {
	h.zoom = factor
}

fn (mut h FakeWave5Host) webview_zoom(_wid int) !f64 {
	return h.zoom
}

fn (mut h FakeWave5Host) set_webview_background_color(_wid int, r u8, g u8, b u8, a u8) ! {
	h.bg_r = r
	h.bg_g = g
	h.bg_b = b
	h.bg_a = a
}

fn (mut h FakeWave5Host) set_webview_user_agent(_wid int, ua string) ! {
	h.user_agent = ua
}

fn (mut h FakeWave5Host) add_webview_init_script(_wid int, script string, _for_all bool) ! {
	h.init_scripts << script
}

fn (mut h FakeWave5Host) webview_cookies(_wid int) ![]hosts.WebviewCookiePayload {
	return h.cookies.clone()
}

fn (mut h FakeWave5Host) webview_cookies_for_url(_wid int, url string) ![]hosts.WebviewCookiePayload {
	return h.cookies.filter(url.contains(it.domain))
}

fn (mut h FakeWave5Host) webview_set_cookie(_wid int, cookie hosts.WebviewCookiePayload) ! {
	h.cookies << cookie
}

fn (mut h FakeWave5Host) webview_delete_cookie(_wid int, cookie hosts.WebviewCookiePayload) ! {
	h.cookies = h.cookies.filter(it.name != cookie.name || it.domain != cookie.domain)
}

fn (mut h FakeWave5Host) webview_clear_browsing_data(_wid int) ! {
	h.cookies.clear()
	h.cleared = true
}

fn (mut h FakeWave5Host) set_webview_download_handler(_wid int, enabled bool, _timeout int) ! {
	h.dl_enabled = enabled
}

fn (mut h FakeWave5Host) respond_webview_download(_wid int, req_id string, allow bool, dest string) ! {
	h.dl_responses[req_id] = '${allow}:${dest}'
}

fn (mut h FakeWave5Host) set_webview_new_window_handler(_wid int, enabled bool, _timeout int) ! {
	h.nw_enabled = enabled
}

fn (mut h FakeWave5Host) respond_webview_new_window(_wid int, req_id string, action string, label string, _title string, _w int, _h int) ! {
	h.nw_responses[req_id] = '${action}:${label}'
}

fn (mut h FakeWave5Host) create_child_webview(_caller string, inp hosts.ChildWebviewCreateInput) !hosts.ChildWebviewSummaryPayload {
	summary := hosts.ChildWebviewSummaryPayload{
		label:          inp.label
		host_window_id: if inp.host_window_id > 0 { inp.host_window_id } else { 1 }
		host_label:     if inp.host_label != '' { inp.host_label } else { 'main' }
		url:            inp.url
		bounds:         inp.bounds
		auto_resize:    inp.auto_resize
		visible:        inp.visible
		focused:        inp.focused
	}
	h.children[inp.label] = summary
	return summary
}

fn (mut h FakeWave5Host) list_child_webviews(_wid int) ![]hosts.ChildWebviewSummaryPayload {
	return h.children.values()
}

fn (mut h FakeWave5Host) set_child_webview_bounds(label string, bounds hosts.WebviewBoundsPayload) ! {
	mut cur := h.children[label] or { return error('missing child') }
	h.children[label] = hosts.ChildWebviewSummaryPayload{
		...cur
		bounds: bounds
	}
}

fn (mut h FakeWave5Host) set_child_webview_auto_resize(label string, ar hosts.WebviewAutoResizePayload) ! {
	mut cur := h.children[label] or { return error('missing child') }
	h.children[label] = hosts.ChildWebviewSummaryPayload{
		...cur
		auto_resize: ar
	}
}

fn (mut h FakeWave5Host) focus_child_webview(_wid int, label string) ! {
	h.focused_child = label
}

fn (mut h FakeWave5Host) set_child_webview_visible(label string, visible bool) ! {
	mut cur := h.children[label] or { return error('missing child') }
	h.children[label] = hosts.ChildWebviewSummaryPayload{
		...cur
		visible: visible
	}
}

fn (mut h FakeWave5Host) navigate_child_webview(label string, url string) ! {
	mut cur := h.children[label] or { return error('missing child') }
	h.children[label] = hosts.ChildWebviewSummaryPayload{
		...cur
		url: url
	}
}

fn (mut h FakeWave5Host) close_child_webview(label string) ! {
	h.children.delete(label)
}

fn test_wave5_track1_deny_by_default_and_wildcard_rejected_for_cookies() {
	root := os.join_path(os.temp_dir(), 'vulpi_w5_t1_deny_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut host := &FakeWave5Host{}

	// 1. Empty permission set denies every Wave 5 Track 1 command.
	denied_ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	denied_ads.set_wave5_webview_host(host)
	mut denied_rt := ipc.new_router()
	denied_ads.register(mut denied_rt)
	for spec in wave5_track1_command_specs() {
		mut blocked := false
		denied_rt.dispatch(ipc.new_message('d', spec.command, '{}')) or {
			blocked = err.msg().contains('capability denied')
		}
		assert blocked, 'expected capability denied for ${spec.command}'
	}

	// 2. Wildcard `*` capability MUST NOT unlock cookie/browsing-data commands (#267).
	mut wildcard_perms := capabilities.new_permission_set()
	wildcard_perms.grant(capabilities.Capability{
		window:  'main'
		command: '*'
	})
	wc_ads := new_adapters(scoped, mut logger, wildcard_perms, 'main', '')
	wc_ads.set_wave5_webview_host(host)
	mut wc_rt := ipc.new_router()
	wc_ads.register(mut wc_rt)
	for cmd in [command_webview_cookies, command_webview_cookies_for_url, command_webview_set_cookie,
		command_webview_delete_cookie, command_webview_clear_browsing_data] {
		mut blocked := false
		wc_rt.dispatch(ipc.new_message('wc', cmd, '{}')) or {
			blocked = err.msg().contains('explicit non-wildcard capability')
		}
		assert blocked, 'expected wildcard capability rejection for ${cmd}'
	}
}

fn test_wave5_track1_all_22_commands_round_trip() {
	root := os.join_path(os.temp_dir(), 'vulpi_w5_t1_ok_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut perms := capabilities.new_permission_set()
	for spec in wave5_track1_command_specs() {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: spec.command
		})
	}
	mut host := &FakeWave5Host{}
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	ads.set_wave5_webview_host(host)
	mut router := ipc.new_router()
	ads.register(mut router)

	// #266: zoom, background color, UA, init script.
	_ = router.dispatch(ipc.new_message('1', command_webview_set_zoom, '{"factor":1.5}'))!
	z_raw := router.dispatch(ipc.new_message('2', command_webview_get_zoom, '{}'))!
	assert z_raw.contains('1.5')
	_ = router.dispatch(ipc.new_message('3', command_webview_set_background_color, '{"color":"#102030ff"}'))!
	assert host.bg_r == 0x10 && host.bg_g == 0x20 && host.bg_b == 0x30
	_ = router.dispatch(ipc.new_message('4', command_webview_set_user_agent, '{"userAgent":"VulpiUA/1"}'))!
	assert host.user_agent == 'VulpiUA/1'
	_ = router.dispatch(ipc.new_message('5', command_webview_add_init_script, '{"script":"window.__x=1;"}'))!
	assert host.init_scripts.len == 1

	// #267: cookies & clear browsing data.
	_ = router.dispatch(ipc.new_message('6', command_webview_set_cookie, '{"name":"tok","value":"v1","domain":"example.com","httpOnly":true,"secure":true}'))!
	c_all := json2.decode[[]hosts.WebviewCookiePayload](router.dispatch(ipc.new_message('7',
		command_webview_cookies, '{}'))!)!
	assert c_all.len == 1 && c_all[0].http_only
	c_url := json2.decode[[]hosts.WebviewCookiePayload](router.dispatch(ipc.new_message('8',
		command_webview_cookies_for_url, '{"url":"https://example.com/app"}'))!)!
	assert c_url.len == 1
	_ = router.dispatch(ipc.new_message('9', command_webview_delete_cookie, '{"name":"tok","domain":"example.com"}'))!
	assert host.cookies.len == 0
	_ = router.dispatch(ipc.new_message('10', command_webview_clear_browsing_data, '{}'))!
	assert host.cleared

	// #268: downloads & new window.
	_ = router.dispatch(ipc.new_message('11', command_webview_set_download_handler, '{"enabled":true,"timeoutMs":2000}'))!
	assert host.dl_enabled
	_ = router.dispatch(ipc.new_message('12', command_webview_respond_download, '{"requestId":"dl-1","allow":true,"destination":"/tmp/a.txt"}'))!
	assert host.dl_responses['dl-1'] == 'true:/tmp/a.txt'
	_ = router.dispatch(ipc.new_message('13', command_webview_set_new_window_handler, '{"enabled":true}'))!
	assert host.nw_enabled
	_ = router.dispatch(ipc.new_message('14', command_webview_respond_new_window, '{"requestId":"nw-1","action":"open_managed_window","label":"pop-1"}'))!
	assert host.nw_responses['nw-1'] == 'open_managed_window:pop-1'

	// #269: multi-webview in one window.
	created := json2.decode[hosts.ChildWebviewSummaryPayload](router.dispatch(ipc.new_message('15',
		command_webview_create_child, '{"label":"pane-a","url":"vulpi://app/a","bounds":{"x":0,"y":0,"width":400,"height":600},"autoResize":{"pinLeft":true,"pinTop":true,"pinBottom":true}}'))!)!
	assert created.label == 'pane-a'
	listed := json2.decode[[]hosts.ChildWebviewSummaryPayload](router.dispatch(ipc.new_message('16',
		command_webview_list_children, '{}'))!)!
	assert listed.len == 1
	_ = router.dispatch(ipc.new_message('17', command_webview_set_child_bounds, '{"label":"pane-a","bounds":{"x":10,"y":20,"width":500,"height":700}}'))!
	assert host.children['pane-a'].bounds.width == 500
	_ = router.dispatch(ipc.new_message('18', command_webview_set_child_auto_resize, '{"label":"pane-a","autoResize":{"proportional":true}}'))!
	assert host.children['pane-a'].auto_resize.proportional
	_ = router.dispatch(ipc.new_message('19', command_webview_focus_child, '{"label":"pane-a"}'))!
	assert host.focused_child == 'pane-a'
	_ = router.dispatch(ipc.new_message('20', command_webview_set_child_visible, '{"label":"pane-a","visible":false}'))!
	assert !host.children['pane-a'].visible
	_ = router.dispatch(ipc.new_message('21', command_webview_navigate_child, '{"label":"pane-a","url":"vulpi://app/b"}'))!
	assert host.children['pane-a'].url == 'vulpi://app/b'
	_ = router.dispatch(ipc.new_message('22', command_webview_close_child, '{"label":"pane-a"}'))!
	assert host.children.len == 0
}
