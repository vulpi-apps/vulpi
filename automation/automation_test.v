module automation

import json2
import net
import time

@[heap]
struct FakeBridgeTarget {
mut:
	title_val   string = 'Vulpi macOS Test'
	url_val     string = 'vulpi://app/index.html'
	click_count int
}

fn (mut t FakeBridgeTarget) current_title() string {
	return t.title_val
}

fn (mut t FakeBridgeTarget) navigate(url string) ! {
	t.url_val = url
}

fn (mut t FakeBridgeTarget) eval_sync(script string, args_json string) !string {
	if script == 'return window.location.href' {
		return json2.encode(t.url_val)
	}
	return json2.encode('sync:${script}:${args_json}')
}

fn (mut t FakeBridgeTarget) eval_async(script string, args_json string) !string {
	return json2.encode({
		'ok':    json2.Any(true)
		'value': json2.Any('async:${script}:${args_json}')
	})
}

fn (mut t FakeBridgeTarget) find_element(selector string) !string {
	if selector == '#btn' {
		return 'el-btn'
	}
	return error('not found: ${selector}')
}

fn (mut t FakeBridgeTarget) element_text(element_id string) !string {
	if element_id == 'el-btn' {
		return 'Clicks: ${t.click_count}'
	}
	return error('unknown element: ${element_id}')
}

fn (mut t FakeBridgeTarget) click_element(element_id string) ! {
	if element_id == 'el-btn' {
		t.click_count++
		return
	}
	return error('unknown element: ${element_id}')
}

fn raw_http_call(port u16, method string, route string, body string) !(int, string) {
	mut conn := net.dial_tcp('127.0.0.1:${port}')!
	defer { conn.close() or {} }
	conn.set_read_timeout(3 * time.second)
	conn.set_write_timeout(3 * time.second)
	req := '${method} ${route} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nContent-Type: application/json\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}'
	conn.write(req.bytes())!
	mut out := []u8{}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		out << buf[..n]
	}
	text := out.bytestr()
	head := text.all_before('\r\n\r\n')
	resp_body := text.all_after('\r\n\r\n')
	status_line := head.all_before('\r\n')
	parts := status_line.split(' ')
	status := if parts.len >= 2 { parts[1].int() } else { 0 }
	return status, resp_body
}

fn test_windows_driver_runtime_version_matching_and_clear_mismatch_message() ! {
	assert parse_major_version('Microsoft Edge WebDriver 134.0.3124.51 (abcdef)')! == 134
	assert parse_major_version('134.0.3124.85')! == 134

	ok := check_driver_runtime_compatibility('Microsoft Edge WebDriver 134.0.3124.51',
		'134.0.3124.85')
	assert ok.compatible
	assert ok.driver_major == 134
	assert ok.runtime_major == 134
	assert ok.message == ''

	mismatch := check_driver_runtime_compatibility('132.0.2957.140', '134.0.3124.85')
	assert !mismatch.compatible
	assert mismatch.driver_major == 132
	assert mismatch.runtime_major == 134
	assert mismatch.message.contains('132.0.2957.140')
	assert mismatch.message.contains('134.0.3124.85')
	assert mismatch.message.contains('major 132')
	assert mismatch.message.contains('major 134')
	assert mismatch.message.contains('MSEDGEDRIVER_PATH')

	caps := build_webview2_capabilities_json(WindowsWebView2Config{
		app_binary: 'C:\\app\\vulpi-demo.exe'
		app_args:   ['--test']
	})
	assert caps.contains('"browserName":"webview2"')
	assert caps.contains('"ms:edgeOptions"')
	assert caps.contains('vulpi-demo.exe')
}

fn test_release_build_strips_automation_entry_point() {
	assert !automation_allowed_for_build(true, false)
	assert automation_allowed_for_build(true, true)
	assert automation_allowed_for_build(false, false)
	$if prod && !vulpi_allow_automation ? {
		assert !is_automation_compiled()
	} $else {
		assert is_automation_compiled()
	}
}

fn test_bridge_driver_webdriver_protocol_end_to_end() ! {
	$if prod && !vulpi_allow_automation ? {
		mut target := &FakeBridgeTarget{}
		mut failed := false
		start_test_bridge_driver(TestBridgeDriverConfig{}, target) or {
			failed = err.msg().contains('disabled in release builds')
		}
		assert failed
		return
	}
	mut target := &FakeBridgeTarget{}
	mut drv := start_test_bridge_driver(TestBridgeDriverConfig{
		app_name: 'macos-e2e'
	}, target)!
	defer {
		drv.stop()
	}

	// GET /status
	st_code, st_body := raw_http_call(drv.port, 'GET', '/status', '')!
	assert st_code == 200
	assert st_body.contains('"ready":true')

	// POST /session
	s_code, s_body := raw_http_call(drv.port, 'POST', '/session', '{"capabilities":{}}')!
	assert s_code == 200
	s_parsed := json2.decode[json2.Any](s_body)!
	sid := s_parsed.as_map()['value']!.as_map()['sessionId']!.str()
	assert sid != ''
	active_after_open := drv.active_session_count()
	assert active_after_open == 1

	// GET /session/{id}/title
	t_code, t_body := raw_http_call(drv.port, 'GET', '/session/${sid}/title', '')!
	assert t_code == 200
	assert t_body.contains('Vulpi macOS Test')

	// POST /session/{id}/url + /execute/sync
	u_code, _ := raw_http_call(drv.port, 'POST', '/session/${sid}/url', '{"url":"vulpi://app/next"}')!
	assert u_code == 200
	e_code, e_body := raw_http_call(drv.port, 'POST', '/session/${sid}/execute/sync',
		'{"script":"return window.location.href","args":[]}')!
	assert e_code == 200
	assert e_body.contains('vulpi://app/next')

	// POST /element, click, and read text
	el_code, el_body := raw_http_call(drv.port, 'POST', '/session/${sid}/element',
		'{"using":"css selector","value":"#btn"}')!
	assert el_code == 200
	assert el_body.contains('el-btn')

	c_code, _ := raw_http_call(drv.port, 'POST', '/session/${sid}/element/el-btn/click', '{}')!
	assert c_code == 200
	tx_code, tx_body := raw_http_call(drv.port, 'GET', '/session/${sid}/element/el-btn/text', '')!
	assert tx_code == 200
	assert tx_body.contains('Clicks: 1')

	// DELETE /session/{id}
	d_code, _ := raw_http_call(drv.port, 'DELETE', '/session/${sid}', '')!
	assert d_code == 200
	active_after_close := drv.active_session_count()
	assert active_after_close == 0
}
