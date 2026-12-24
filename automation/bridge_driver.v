// Test-only W3C-WebDriver-compatible loopback bridge driver for platforms
// without a native WebDriver (such as macOS WKWebView) (#283).
//
// Security guarantee: when compiled in release mode (`-prod`) without
// `-d vulpi_allow_automation`, NO automation server or listener entry point
// is compiled into the binary (`is_automation_compiled() == false`).
module automation

import crypto.rand
import encoding.hex
import json2
import net
import strconv
import sync
import time

// is_automation_compiled reports whether the test automation bridge driver
// entry point is compiled into this binary. Always `false` in release builds
// (`-prod`) unless explicitly opted in with `-d vulpi_allow_automation`.
pub fn is_automation_compiled() bool {
	$if prod && !vulpi_allow_automation ? {
		return false
	}
	return true
}

// automation_allowed_for_build evaluates the compile-time release build gate:
// release builds (`is_prod == true`) strip automation unless `allow_flag` is set.
pub fn automation_allowed_for_build(is_prod bool, allow_flag bool) bool {
	if is_prod && !allow_flag {
		return false
	}
	return true
}

// BridgeEvalTarget abstracts the live WebView/bridge surface driven by
// `TestBridgeDriver` (for example macOS `WKWebView` evaluateJavaScript + IPC).
pub interface BridgeEvalTarget {
mut:
	current_title() string
	navigate(url string) !
	eval_sync(script string, args_json string) !string
	eval_async(script string, args_json string) !string
	find_element(selector string) !string
	element_text(element_id string) !string
	click_element(element_id string) !
}

// TestBridgeDriverConfig configures the loopback test-only bridge driver.
pub struct TestBridgeDriverConfig {
pub:
	// host is restricted to loopback (`127.0.0.1` by default).
	host string = '127.0.0.1'
	// port is the TCP port to bind (`0` allocates an ephemeral free port).
	port u16
	// app_name identifies the test application reported by `GET /status`.
	app_name string = 'vulpi-test'
}

// TestBridgeDriver exposes a W3C-WebDriver-compatible loopback HTTP surface
// over a `BridgeEvalTarget` so the exact same JS E2E test suite runs on macOS
// (where WKWebView has no WebDriver) as on Linux and Windows.
@[heap]
pub struct TestBridgeDriver {
pub:
	// endpoint_url is the loopback base URL (`http://127.0.0.1:<port>`).
	endpoint_url string
	// port is the bound TCP port.
	port u16
mut:
	mu       &sync.Mutex      = sync.new_mutex()
	listener &net.TcpListener = unsafe { nil }
	target   ?BridgeEvalTarget
	sessions map[string]bool
	stopped  bool
	app_name string
}

// start_test_bridge_driver starts the loopback test bridge driver on `cfg`.
// In release builds (`-prod` without `-d vulpi_allow_automation`), no listener
// is compiled or started and an error is always returned.
pub fn start_test_bridge_driver(cfg TestBridgeDriverConfig, target BridgeEvalTarget) !&TestBridgeDriver {
	$if prod && !vulpi_allow_automation ? {
		return error('vulpi.automation: automation entry points are disabled in release builds')
	} $else {
		host := if cfg.host.trim_space() != '' { cfg.host.trim_space() } else { '127.0.0.1' }
		if host !in ['127.0.0.1', 'localhost', '::1'] {
			return error('vulpi.automation: test bridge driver must bind to loopback only, got "${host}"')
		}
		mut ln := net.listen_tcp(.ip, '${host}:${cfg.port}') or {
			return error('vulpi.automation: failed to bind ${host}:${cfg.port}: ${err.msg()}')
		}
		bound_port := ln.addr()!.port()!
		mut drv := &TestBridgeDriver{
			endpoint_url: 'http://${host}:${bound_port}'
			port:         bound_port
			mu:           sync.new_mutex()
			listener:     ln
			target:       target
			sessions:     map[string]bool{}
			app_name:     if cfg.app_name != '' { cfg.app_name } else { 'vulpi-test' }
		}
		spawn drv.accept_loop()
		return drv
	}
}

// stop shuts down the loopback listener and closes active sessions.
pub fn (mut d TestBridgeDriver) stop() {
	d.mu.lock()
	if d.stopped {
		d.mu.unlock()
		return
	}
	d.stopped = true
	d.sessions.clear()
	mut ln := d.listener
	d.listener = unsafe { nil }
	d.mu.unlock()
	if !isnil(ln) {
		ln.close() or {}
	}
}

// active_session_count returns the number of currently open WebDriver sessions.
pub fn (mut d TestBridgeDriver) active_session_count() int {
	d.mu.lock()
	defer { d.mu.unlock() }
	return d.sessions.len
}

fn (mut d TestBridgeDriver) accept_loop() {
	for {
		d.mu.lock()
		if d.stopped || isnil(d.listener) {
			d.mu.unlock()
			return
		}
		mut ln := d.listener
		d.mu.unlock()

		mut conn := ln.accept() or {
			d.mu.lock()
			is_stopped := d.stopped
			d.mu.unlock()
			if is_stopped {
				return
			}
			continue
		}
		spawn d.handle_conn(mut conn)
	}
}

fn (mut d TestBridgeDriver) handle_conn(mut conn net.TcpConn) {
	defer {
		conn.close() or {}
	}
	conn.set_read_timeout(5 * time.second)
	conn.set_write_timeout(5 * time.second)

	method, route, body := read_http_request(mut conn) or { return }
	status, json_body := d.dispatch_route(method, route, body)
	reason := match status {
		200 { 'OK' }
		400 { 'Bad Request' }
		404 { 'Not Found' }
		500 { 'Internal Server Error' }
		else { 'Error' }
	}
	resp := 'HTTP/1.1 ${status} ${reason}\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ${json_body.len}\r\nConnection: close\r\n\r\n${json_body}'
	conn.write(resp.bytes()) or {}
}

fn read_http_request(mut conn net.TcpConn) !(string, string, string) {
	mut raw := []u8{}
	mut buf := []u8{len: 4096}
	mut header_end := -1
	mut content_len := 0
	for raw.len < 1024 * 1024 {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		raw << buf[..n]
		if header_end < 0 {
			text := raw.bytestr()
			if idx := text.index('\r\n\r\n') {
				header_end = idx + 4
				head := text[..idx]
				for line in head.split('\r\n') {
					lower := line.to_lower()
					if lower.starts_with('content-length:') {
						cl := line.all_after(':').trim_space()
						content_len = strconv.atoi(cl) or { 0 }
					}
				}
			}
		}
		if header_end >= 0 && raw.len >= header_end + content_len {
			break
		}
	}
	if header_end < 0 {
		return error('incomplete HTTP request')
	}
	head_str := raw[..header_end - 4].bytestr()
	first_line := head_str.all_before('\r\n')
	parts := first_line.split(' ')
	if parts.len < 2 {
		return error('malformed request line')
	}
	body_end := if header_end + content_len <= raw.len {
		header_end + content_len
	} else {
		raw.len
	}
	return parts[0].to_upper(), parts[1].all_before('?'), raw[header_end..body_end].bytestr()
}

fn wd_ok_value(val json2.Any) (int, string) {
	return 200, json2.encode({
		'value': val
	})
}

fn wd_error(status int, code string, msg string) (int, string) {
	return status, json2.encode({
		'value': json2.Any({
			'error':   json2.Any(code)
			'message': json2.Any(msg)
		})
	})
}

fn new_session_id() string {
	b := rand.bytes(16) or { return 'session-${time.now().unix_nano()}' }
	return hex.encode(b)
}

fn (mut d TestBridgeDriver) dispatch_route(method string, route string, body string) (int, string) {
	if method == 'GET' && route == '/status' {
		return wd_ok_value(json2.Any({
			'ready':   json2.Any(true)
			'message': json2.Any('vulpi test bridge driver ready (${d.app_name})')
		}))
	}
	if method == 'POST' && route == '/session' {
		sid := new_session_id()
		d.mu.lock()
		d.sessions[sid] = true
		d.mu.unlock()
		return wd_ok_value(json2.Any({
			'sessionId':    json2.Any(sid)
			'capabilities': json2.Any({
				'browserName':  json2.Any('vulpi-bridge')
				'platformName': json2.Any('darwin')
			})
		}))
	}
	if !route.starts_with('/session/') {
		return wd_error(404, 'unknown command', 'unknown route: ${method} ${route}')
	}
	rest := route['/session/'.len..]
	sid := rest.all_before('/')
	sub := if rest.contains('/') { '/' + rest.all_after('/') } else { '' }

	d.mu.lock()
	valid := sid in d.sessions
	d.mu.unlock()
	if !valid {
		return wd_error(404, 'invalid session id', 'unknown session "${sid}"')
	}

	if method == 'DELETE' && sub == '' {
		d.mu.lock()
		d.sessions.delete(sid)
		d.mu.unlock()
		return wd_ok_value(json2.Any(json2.Null{}))
	}

	d.mu.lock()
	mut tgt := d.target or {
		d.mu.unlock()
		return wd_error(500, 'unknown error', 'bridge target unavailable')
	}
	d.mu.unlock()

	if method == 'GET' && sub == '/title' {
		return wd_ok_value(json2.Any(tgt.current_title()))
	}
	if method == 'POST' && sub == '/url' {
		parsed := json2.decode[json2.Any](body) or {
			return wd_error(400, 'invalid argument', 'invalid JSON body')
		}
		url := parsed.as_map()['url'] or { json2.Any('') }.str()
		tgt.navigate(url) or { return wd_error(500, 'unknown error', err.msg()) }
		return wd_ok_value(json2.Any(json2.Null{}))
	}
	if method == 'POST' && (sub == '/execute/sync' || sub == '/execute/async') {
		parsed := json2.decode[json2.Any](body) or {
			return wd_error(400, 'invalid argument', 'invalid JSON body')
		}
		obj := parsed.as_map()
		script := obj['script'] or { json2.Any('') }.str()
		args_any := obj['args'] or { json2.Any([]json2.Any{}) }
		args_json := json2.encode(args_any)
		raw_res := if sub == '/execute/sync' {
			tgt.eval_sync(script, args_json) or {
				return wd_error(500, 'javascript error', err.msg())
			}
		} else {
			tgt.eval_async(script, args_json) or {
				return wd_error(500, 'javascript error', err.msg())
			}
		}
		if decoded_val := json2.decode[json2.Any](raw_res) {
			return wd_ok_value(decoded_val)
		}
		return wd_ok_value(json2.Any(raw_res))
	}
	if method == 'POST' && sub == '/element' {
		parsed := json2.decode[json2.Any](body) or {
			return wd_error(400, 'invalid argument', 'invalid JSON body')
		}
		selector := parsed.as_map()['value'] or { json2.Any('') }.str()
		elem_id := tgt.find_element(selector) or {
			return wd_error(404, 'no such element', err.msg())
		}
		return wd_ok_value(json2.Any({
			'element-6066-11e4-a52e-4f735466cecf': json2.Any(elem_id)
		}))
	}
	if sub.starts_with('/element/') {
		elem_rest := sub['/element/'.len..]
		elem_id := elem_rest.all_before('/')
		action := '/' + elem_rest.all_after('/')
		if method == 'GET' && action == '/text' {
			txt := tgt.element_text(elem_id) or {
				return wd_error(404, 'no such element', err.msg())
			}
			return wd_ok_value(json2.Any(txt))
		}
		if method == 'POST' && action == '/click' {
			tgt.click_element(elem_id) or {
				return wd_error(404, 'no such element', err.msg())
			}
			return wd_ok_value(json2.Any(json2.Null{}))
		}
	}
	return wd_error(404, 'unknown command', 'unsupported route: ${method} ${route}')
}
