module adapters

import json2
import net
import os
import compress.gzip
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.http
import vulpi.plugins.log
import vulpi.plugins.opener

fn dez_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_dez_adapters_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	return root
}

fn dez_grant_all() capabilities.PermissionSet {
	mut perms := capabilities.new_permission_set()
	for command in [command_http_get, command_http_request, command_http_request_v2,
		command_http_stream, command_http_cancel, command_http_download, command_opener_open_url,
		command_opener_open_path, command_opener_reveal_in_dir, command_idle_user_idle_ms,
		command_paths_resolve_resource, command_paths_resource_dir, command_paths_executable_dir,
		command_paths_app_data_dir, command_paths_app_config_dir, command_paths_app_cache_dir,
		command_paths_app_log_dir, command_paths_home_dir, command_paths_temp_dir] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: command
		})
	}
	return perms
}

fn serve_dez_http_test(mut l net.TcpListener, port int, gz_payload []u8) {
	for _ in 0 .. 5 {
		mut conn := l.accept() or { break }
		mut buf := []u8{len: 8192}
		n := conn.read(mut buf) or {
			conn.close() or {}
			continue
		}
		req := buf[..n].clone().bytestr()
		if req.starts_with('OPTIONS ') {
			conn.write_string('HTTP/1.1 204 No Content\r\nAllow: GET, OPTIONS\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		} else if req.starts_with('GET /redirect ') {
			conn.write_string('HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:${port}/final\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		} else if req.starts_with('GET /final ') {
			has_dup := req.contains('X-Multi: one') && req.contains('X-Multi: two')
			body := if has_dup { 'dup-ok' } else { 'missing-dup' }
			conn.write_string('HTTP/1.1 200 OK\r\nSet-Cookie: a=1\r\nSet-Cookie: b=2\r\nX-Echo: yes\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}') or {}
		} else if req.starts_with('GET /raw-gz ') {
			mut hdr := 'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: ${gz_payload.len}\r\nConnection: close\r\n\r\n'.bytes()
			hdr << gz_payload
			conn.write(hdr) or {}
		} else if req.starts_with('GET /stream ') {
			conn.write_string('HTTP/1.1 200 Stream OK\r\nX-Stream: alpha\r\nSet-Cookie: s=1\r\nContent-Length: 10\r\nConnection: close\r\n\r\nchunk12345') or {}
		}
		conn.close() or {}
	}
	l.close() or {}
}

fn test_dez_http_v2_stream_and_raw_headers_wire_e2e() ! {
	root := dez_test_root('http-e2e')
	defer { os.rmdir_all(root) or {} }

	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := listener.addr()!.port()!
	gz_payload := gzip.compress('hello-gz'.bytes())!

	spawn serve_dez_http_test(mut listener, port, gz_payload)

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	ads := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts: ['127.0.0.1']
		max_redirects: 10
	}, mut logger, dez_grant_all(), 'main', '')

	mut events := []string{}
	ev_ptr := &events
	ads.set_channel_emitter(fn [ev_ptr] (ch_id string, kind ipc.ChannelEventKind, payload string) {
		unsafe {
			(*ev_ptr) << '${ch_id}:${kind}:${payload}'
		}
	})

	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// 1. OPTIONS method support
	opt_raw := router.dispatch(ipc.new_message('opt1', command_http_request_v2, json2.encode({
		'method': 'OPTIONS'
		'url':    'http://127.0.0.1:${port}/final'
	})))!
	assert opt_raw.contains('"status_code":204')

	// 2. redirect_policy + raw_headers array input + response raw_headers / status_text / final_url
	req_payload := '{"method":"GET","url":"http://127.0.0.1:${port}/redirect","redirect_policy":"follow","max_redirects":10,"connect_timeout_ms":2000,"request_timeout_ms":5000,"raw_headers":[["X-Multi","one"],["X-Multi","two"]]}'
	resp_raw := router.dispatch(ipc.new_message('req1', command_http_request_v2, req_payload))!
	resp_any := json2.decode[json2.Any](resp_raw)!
	resp_map := resp_any.as_map()
	assert resp_map['status_code']!.int() == 200
	assert resp_map['status_text']!.str() == 'OK'
	assert resp_map['body']!.str() == 'dup-ok'
	assert resp_map['final_url']!.str() == 'http://127.0.0.1:${port}/final'
	raw_hdrs := resp_map['raw_headers']!.as_array()
	mut cookie_count := 0
	for pair_any in raw_hdrs {
		pair := pair_any.as_array()
		if pair.len == 2 && pair[0].str() == 'set-cookie' {
			cookie_count++
		}
	}
	assert cookie_count == 2

	// 3. auto_decompress: false bridges to raw_compressed: true
	gz_raw := router.dispatch(ipc.new_message('gz1', command_http_request_v2, '{"method":"GET","url":"http://127.0.0.1:${port}/raw-gz","auto_decompress":false}'))!
	gz_map := json2.decode[json2.Any](gz_raw)!.as_map()
	assert gz_map['body']!.str().bytes() == gz_payload

	// 4. http.stream emits headers with status_text/raw_headers/final_url before chunks
	assert router.dispatch(ipc.new_message('st1', command_http_stream, json2.encode({
		'channel_id': 'ch-head'
		'stream_id':  's-head'
		'url':        'http://127.0.0.1:${port}/stream'
	})))! == 'ok'
	mut header_idx := -1
	mut chunk_idx := -1
	mut done_idx := -1
	for idx, ev in events {
		if ev.contains('"kind":"headers"') {
			header_idx = idx
			assert ev.contains('"status_text":"Stream OK"')
			assert ev.contains('"x-stream":"alpha"')
			assert ev.contains('"raw_headers"')
			assert ev.contains('"final_url":"http://127.0.0.1:${port}/stream"')
		} else if ev.contains('"kind":"chunk"') && chunk_idx < 0 {
			chunk_idx = idx
		} else if ev.contains('"kind":"done"') {
			done_idx = idx
			assert ev.contains('"total_bytes":10')
			assert ev.contains('"final_url":"http://127.0.0.1:${port}/stream"')
		}
	}
	assert header_idx >= 0
	assert chunk_idx > header_idx
	assert done_idx > chunk_idx
}

fn test_dez_adapters_opener_policy_manifest_and_resource_dir_parity() ! {
	root := dez_test_root('c2-parity')
	defer { os.rmdir_all(root) or {} }
	bin_dir := os.join_path(root, 'opt', 'bin')
	res_dir := os.join_path(root, 'opt', 'resources')
	os.mkdir_all(bin_dir)!
	os.mkdir_all(res_dir)!
	os.write_file(os.join_path(res_dir, 'logo.svg'), '<svg/>')!

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	ads := new_adapters(scoped, mut logger, dez_grant_all(), 'main', '')
	ads.set_executable_dir(bin_dir)
	ads.set_app_id('dev.vulpi.testapp')
	ads.set_opener_dispatch(fn (_act opener.OpenerAction, _target string, _with string) ! {})
	ads.set_manifest_config(capabilities.ManifestConfig{
		app_id: 'dev.vulpi.testapp'
		opener: capabilities.OpenerPolicy{
			allowed_url_schemes: ['https']
			allowed_url_hosts:   ['allowed.example']
		}
	})

	// Register only dez plugins directly (without register_track_c) to ensure dez_adapters enforces manifest/policy.
	mut router := ipc.new_router()
	register_dez_plugins_with_specs(mut router, ads)!

	assert router.dispatch(ipc.new_message('p1', command_paths_resource_dir, ''))! == res_dir
	assert router.dispatch(ipc.new_message('p2', command_paths_resolve_resource, 'logo.svg'))! == os.join_path(res_dir,
		'logo.svg')

	assert router.dispatch(ipc.new_message('o1', command_opener_open_url, '{"url":"https://allowed.example/docs"}'))! == 'ok'
	mut blocked := false
	router.dispatch(ipc.new_message('o2', command_opener_open_url, '{"url":"https://denied.example/"}')) or {
		blocked = true
	}
	assert blocked

	// idle.user_idle_ms returns valid JSON ('null' or non-negative integer) cleanly.
	idle_out := router.dispatch(ipc.new_message('i1', command_idle_user_idle_ms, ''))!
	assert idle_out == 'null' || idle_out.i64() >= 0
}

fn serve_dez_proxy_test(mut l net.TcpListener, port int) {
	for _ in 0 .. 5 {
		mut conn := l.accept() or { break }
		mut buf := []u8{len: 4096}
		n := conn.read(mut buf) or {
			conn.close() or {}
			continue
		}
		req := buf[..n].clone().bytestr()
		if req.starts_with('GET http://example.com/proxied ') {
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\nvia-prox') or {}
		} else if req.starts_with('GET http://example.com/dl ') {
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 6\r\nConnection: close\r\n\r\ndl-ok!') or {}
		} else if req.starts_with('GET /dl-redir ') {
			conn.write_string('HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:${port}/dl-target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		} else if req.starts_with('GET /dl-target ') {
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\ninh!') or {}
		} else {
			conn.write_string('HTTP/1.1 400 Bad Proxy Req\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		}
		conn.close() or {}
	}
	l.close() or {}
}

fn test_dez_http_proxy_url_per_request_and_download() ! {
	root := dez_test_root('http-proxy-bug1')
	defer { os.rmdir_all(root) or {} }

	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := listener.addr()!.port()!
	spawn serve_dez_proxy_test(mut listener, port)

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	ads := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts:       ['example.com', '127.0.0.1']
		allow_plain_http:    true
		allow_private_proxy: true
	}, mut logger, dez_grant_all(), 'main', '')
	mut router := ipc.new_router()
	register_dez_plugins_with_specs(mut router, ads)!

	proxy_url := 'http://127.0.0.1:${port}'
	raw_resp := router.dispatch(ipc.new_message('px1', command_http_request_v2, json2.encode({
		'method':    'GET'
		'url':       'http://example.com/proxied'
		'proxy_url': proxy_url
	})))!
	assert raw_resp.contains('"status_code":200')
	assert raw_resp.contains('"body":"via-prox"')

	dl_resp := router.dispatch(ipc.new_message('px2', command_http_download, '{"url":"http://example.com/dl","proxy_url":"${proxy_url}","connect_timeout_ms":2000,"auto_decompress":false}'))!
	assert dl_resp.contains('"status_code":200')
	assert dl_resp.contains('"size":6')

	// Omitting redirect_policy/redirects inherits HttpClient.default_redirect_policy (.error here, .follow if configured).
	mut denied_dl := false
	router.dispatch(ipc.new_message('px3', command_http_download, '{"url":"http://127.0.0.1:${port}/dl-redir"}')) or {
		denied_dl = true
	}
	assert denied_dl

	ads_follow := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts:           ['127.0.0.1']
		default_redirect_policy: .follow
	}, mut logger, dez_grant_all(), 'main', '')
	mut r_follow := ipc.new_router()
	register_dez_plugins_with_specs(mut r_follow, ads_follow)!
	inh_resp := r_follow.dispatch(ipc.new_message('px4', command_http_download, '{"url":"http://127.0.0.1:${port}/dl-redir"}'))!
	assert inh_resp.contains('"status_code":200')
	assert inh_resp.contains('"size":4')
}
