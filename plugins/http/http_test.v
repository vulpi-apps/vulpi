module http

import encoding.base64
import net
import os
import time
import vulpi.plugins.fs

// fake_ok returns a small body that names the fetched URL.
fn fake_ok(url string) !string {
	return 'body:${url}'
}

// fake_big returns a five-byte body for size-cap tests.
fn fake_big(_url string) !string {
	return '12345'
}

// fake_fail always fails, like a network error would.
fn fake_fail(_url string) !string {
	return error('fake fetch failed')
}

// test_https_success_via_fake_fetcher covers the happy path.
fn test_https_success_via_fake_fetcher() {
	client := HttpClient{
		allowed_hosts: ['example.com']
		fetch:         fake_ok
	}
	assert client.get('https://example.com/path?q=1')! == 'body:https://example.com/path?q=1'
	assert client.get('https://EXAMPLE.com/')! == 'body:https://EXAMPLE.com/'
	assert client.get('https://example.com:8443/')! == 'body:https://example.com:8443/'
	assert client.allows_host('Example.COM')
	assert !client.allows_host('sub.example.com')
	assert !client.allows_host('*.example.com')
}

// test_http_localhost_allowed covers the plain-http localhost exception.
fn test_http_localhost_allowed() {
	client := HttpClient{
		allowed_hosts: ['localhost', '127.0.0.1']
		fetch:         fake_ok
	}
	assert client.get('http://localhost:8080/x')! == 'body:http://localhost:8080/x'
	assert client.get('http://127.0.0.1/x')! == 'body:http://127.0.0.1/x'
}

// test_rejects_http_non_localhost covers scheme denial.
fn test_rejects_http_non_localhost() {
	client := HttpClient{
		allowed_hosts: ['example.com']
		fetch:         fake_ok
	}
	client.get('http://example.com/') or {
		assert err.msg().contains('plain http denied')
		client.get('ftp://example.com/') or {
			assert err.msg().contains('scheme denied')
			return
		}
		assert false, 'expected scheme to be denied'
	}
	assert false, 'expected plain http to be denied'
}

// test_rejects_host_not_allowed covers allowlist denial.
fn test_rejects_host_not_allowed() {
	client := HttpClient{
		allowed_hosts: ['example.com']
		fetch:         fake_ok
	}
	client.get('https://other.com/') or {
		assert err.msg().contains('host not allowed')
		return
	}
	assert false, 'expected host to be denied'
}

// test_empty_allowlist_denies_all covers deny-by-default.
fn test_empty_allowlist_denies_all() {
	client := HttpClient{
		fetch: fake_ok
	}
	client.get('https://example.com/') or {
		assert err.msg().contains('host not allowed')
		no_fetch := new_client([])
		no_fetch.get('https://localhost/') or {
			assert err.msg().contains('host not allowed')
			return
		}
		assert false, 'expected empty allowlist to deny localhost too'
	}
	assert false, 'expected empty allowlist to deny all'
}

// test_rejects_credentials_and_fragments covers URL hygiene denial.
fn test_rejects_credentials_and_fragments() {
	client := HttpClient{
		allowed_hosts: ['example.com']
		fetch:         fake_ok
	}
	client.get('https://' + 'user:pass@example.com/') or {
		assert err.msg().contains('credentials denied')
		client.get('https://example.com/#frag') or {
			assert err.msg().contains('fragment denied')
			client.get('https://example.com/#') or {
				assert err.msg().contains('fragment denied')
				return
			}
			assert false, 'expected empty fragment to be denied'
		}
		assert false, 'expected fragment to be denied'
	}
	assert false, 'expected credentials to be denied'
}

// test_size_cap covers the response body size limit.
fn test_size_cap() {
	client := HttpClient{
		allowed_hosts: ['example.com']
		max_bytes:     4
		fetch:         fake_big
	}
	client.get('https://example.com/') or {
		assert err.msg().contains('exceeds max_bytes')
		exact := HttpClient{
			allowed_hosts: ['example.com']
			max_bytes:     5
			fetch:         fake_big
		}
		assert exact.get('https://example.com/')! == '12345'
		assert default_max_bytes >= 1024 * 1024
		return
	}
	assert false, 'expected oversize body to be denied'
}

// test_fetch_error_propagates covers fetcher failure.
fn test_fetch_error_propagates() {
	client := HttpClient{
		allowed_hosts: ['example.com']
		fetch:         fake_fail
	}
	client.get('https://example.com/') or {
		assert err.msg().contains('fake fetch failed')
		return
	}
	assert false, 'expected fetch error to propagate'
}

// test_request_methods_headers_and_caps covers POST/PUT/DELETE/PATCH,
// custom headers, header-injection denial, timeouts, and size caps.
fn test_request_methods_headers_and_caps() {
	client := HttpClient{
		allowed_hosts: ['api.example.com']
		max_bytes:     100
		timeout_ms:    2500
		request_fn:    fn (opts RequestOptions, limit int) !HttpResponse {
			return HttpResponse{
				status_code: 201
				headers:     {
					'x-method': '${opts.method}'
					'x-limit':  '${limit}'
					'x-to':     '${opts.timeout_ms}'
				}
				body:        '${opts.method}:${opts.body}:${opts.headers['X-Token']}'
			}
		}
	}
	for m in [HttpMethod.post, HttpMethod.put, HttpMethod.delete, HttpMethod.patch] {
		resp := client.request(RequestOptions{
			method:  m
			url:     'https://api.example.com/items'
			headers: {
				'X-Token': 'abc'
			}
			body:    'payload'
		})!
		assert resp.status_code == 201
		assert resp.headers['x-limit'] == '100'
		assert resp.headers['x-to'] == '2500'
		assert resp.body == '${m}:payload:abc'
	}

	// Header injection must be rejected.
	mut bad_hdr := false
	client.request(RequestOptions{
		method:  .post
		url:     'https://api.example.com/items'
		headers: {
			'X-Test': 'ok\r\nX-Evil: 1'
		}
	}) or { bad_hdr = err.msg().contains('forbidden control character') }
	assert bad_hdr
}

// test_streaming_chunked_max_bytes_aborts_before_buffering spins up a
// local loopback TCP server sending chunked HTTP data and verifies that
// `get` aborts mid-stream once `max_bytes` is exceeded.
fn test_streaming_chunked_max_bytes_aborts_before_buffering() {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { listener.close() or {} }
	addr := listener.addr()!
	port := addr.port()!
	server_done := chan int{cap: 1}
	spawn fn (mut l net.TcpListener, done chan int) {
		mut conn := l.accept() or {
			done <- -1
			return
		}
		defer { conn.close() or {} }
		conn.set_read_timeout(2 * time.second)
		conn.set_write_timeout(2 * time.second)
		mut req_buf := []u8{len: 2048}
		_ = conn.read(mut req_buf) or { 0 }
		conn.write_string('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n') or {
			done <- -2
			return
		}
		mut chunks_sent := 0
		chunk_data := 'a'.repeat(32)
		frame := '20\r\n${chunk_data}\r\n'
		for _ in 0 .. 16 {
			conn.write_string(frame) or { break }
			chunks_sent++
			time.sleep(5 * time.millisecond)
		}
		conn.write_string('0\r\n\r\n') or {}
		done <- chunks_sent
	}(mut listener, server_done)

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
		max_bytes:     50
		timeout_ms:    2000
	}
	mut aborted := false
	client.get('http://127.0.0.1:${port}/stream') or {
		aborted = err.msg().contains('exceeds max_bytes')
	}
	assert aborted
	sent := <-server_done
	assert sent >= 1
}

// test_ssrf_and_dns_rebinding_protection verifies deny-by-default SSRF and DNS checks.
fn test_ssrf_and_dns_rebinding_protection() {
	pub_client := HttpClient{
		allow_public_hosts: true
		fetch:              fake_ok
	}
	for blocked in [
		'https://169.254.169.254/latest/meta-data/',
		'https://10.0.0.1/admin',
		'https://192.168.1.10/api',
		'https://172.16.0.5/secret',
		'https://[::1]/secret',
		'https://[fe80::1]/secret',
		'https://[::ffff:127.0.0.1]/secret',
		'https://metadata.google.internal/computeMetadata/v1/',
		'https://2130706433/secret',
		'http://127.0.0.1:8080/local-without-allowlist',
	] {
		mut denied := false
		pub_client.get(blocked) or { denied = true }
		assert denied, 'expected SSRF denial for ${blocked}'
	}

	// DNS rebinding: hostname resolves to private IP -> denied even when allowlisted.
	rebind_client := HttpClient{
		allowed_hosts: ['rebind.example.com']
		fetch:         fake_ok
		resolve_host:  fn (_host string) ![]string {
			return ['10.20.30.40']
		}
	}
	mut rebind_denied := false
	rebind_client.get('https://rebind.example.com/data') or {
		rebind_denied = err.msg().contains('dns-rebinding')
	}
	assert rebind_denied

	// Explicit allow_private_network opt-in permits private targets when allowlisted.
	opt_in := HttpClient{
		allowed_hosts:         ['10.0.0.1']
		allow_private_network: true
		fetch:                 fake_ok
	}
	assert opt_in.get('https://10.0.0.1/status')! == 'body:https://10.0.0.1/status'
}

// test_request_v2_body_modes_redirects_and_redaction covers multipart/base64,
// redirect hop SSRF/header stripping, and URL/secret redaction.
fn test_request_v2_body_modes_redirects_and_redaction() {
	assert redact_url('https://api.example.com/cb?code=secret123&state=ok&access_token=tok') == 'https://api.example.com/cb?code=[REDACTED]&state=ok&access_token=[REDACTED]'
	red_hdr := redact_headers({
		'Authorization': 'Bearer supersecret'
		'Accept':        'application/json'
	})
	assert red_hdr['Authorization'] == '[REDACTED]'
	assert red_hdr['Accept'] == 'application/json'
	assert redact_secrets('Bearer abc123 access_token=xyz') == 'Bearer [REDACTED] access_token=[REDACTED]'

	// Cross-origin redirect strips Authorization and follows safely.
	mut seen_auth := []string{cap: 4}
	seen_ptr := &seen_auth
	redir_client := HttpClient{
		allowed_hosts: ['a.example.com', 'b.example.com']
		request_fn:    fn [seen_ptr] (opts RequestOptions, _limit int) !HttpResponse {
			unsafe {
				(*seen_ptr) << (opts.headers['Authorization'] or { '' })
			}
			if opts.url.starts_with('https://a.example.com') {
				return HttpResponse{
					status_code: 302
					headers:     {
						'location': 'https://b.example.com/final'
					}
				}
			}
			return HttpResponse{
				status_code: 200
				body:        'ok:${opts.method}:${opts.body}'
			}
		}
	}
	r_follow := redir_client.request_v2(RequestOptions{
		method:          .post
		url:             'https://a.example.com/login'
		headers:         {
			'Authorization': 'Bearer top-secret'
		}
		redirect_policy: .follow
		body_v2:         RequestBody{
			kind:     .multipart
			parts:    [
				MultipartPart{
					name:         'file'
					filename:     'hello.txt'
					content_type: 'text/plain'
					data:         'hi!'.bytes()
				},
			]
			boundary: 'testBoundary123'
		}
	})!
	assert r_follow.status_code == 200
	assert r_follow.final_url == 'https://b.example.com/final'
	assert seen_auth == ['Bearer top-secret', '']

	// Base64 body decoding
	b64_client := HttpClient{
		allowed_hosts: ['a.example.com']
		request_fn:    fn (opts RequestOptions, _limit int) !HttpResponse {
			return HttpResponse{
				status_code: 200
				body:        opts.body
			}
		}
	}
	b64_resp := b64_client.request_v2(RequestOptions{
		method:  .post
		url:     'https://a.example.com/bin'
		body_v2: RequestBody{
			kind: .base64
			text: base64.encode('raw-payload'.bytes())
		}
	})!
	assert b64_resp.body == 'raw-payload'
}

// test_stream_and_cancel_real_loopback exercises SSE/chunk streaming and abort.
fn test_stream_and_cancel_real_loopback() {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { listener.close() or {} }
	port := listener.addr()!.port()!

	spawn fn (mut l net.TcpListener) {
		for _ in 0 .. 2 {
			mut conn := l.accept() or { return }
			mut req_buf := []u8{len: 2048}
			n := conn.read(mut req_buf) or { 0 }
			req_head := if n > 0 { req_buf[..n].bytestr() } else { '' }
			if req_head.contains('/cancel-me') {
				conn.write_string('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n') or {}
				for i := 0; i < 40; i++ {
					conn.write_string('5\r\nhello\r\n') or { break }
					time.sleep(15 * time.millisecond)
				}
				conn.write_string('0\r\n\r\n') or {}
			} else {
				conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n') or {}
				conn.write_string('e\r\ndata: ping-1\n\n\r\n') or {}
				time.sleep(10 * time.millisecond)
				conn.write_string('e\r\ndata: ping-2\n\n\r\n') or {}
				conn.write_string('0\r\n\r\n') or {}
			}
			conn.close() or {}
		}
	}(mut listener)

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
		timeout_ms:    3000
	}
	mut mgr := new_stream_manager()
	mut events := []HttpStreamEvent{cap: 16}
	events_ptr := &events
	client.stream(mut mgr, 's-1', RequestOptions{
		method: .get
		url:    'http://127.0.0.1:${port}/sse'
	}, fn [events_ptr] (ev HttpStreamEvent) {
		unsafe {
			(*events_ptr) << ev
		}
	})!
	assert mgr.active_count() == 0
	assert events.any(it.kind == .headers && it.status_code == 200)
	assert events.any(it.kind == .done && it.total_bytes == 28)

	// Cancel mid-stream
	mut cancelled_events := []HttpStreamEvent{cap: 16}
	cancel_ptr := &cancelled_events
	mut cancel_err := false
	client.stream(mut mgr, 's-2', RequestOptions{
		method: .get
		url:    'http://127.0.0.1:${port}/cancel-me'
	}, fn [mut mgr, cancel_ptr] (ev HttpStreamEvent) {
		unsafe {
			(*cancel_ptr) << ev
		}
		if ev.kind == .chunk {
			mgr.cancel('s-2')
		}
	}) or { cancel_err = true }
	assert cancel_err
	assert cancelled_events.any(it.kind == .error && it.code == 'cancelled')
}

// test_download_direct_to_disk_and_inline covers streaming atomic downloads.
fn test_download_direct_to_disk_and_inline() {
	tmp_root := os.join_path(os.temp_dir(), 'vulpi_http_dl_${os.getpid()}')
	os.rmdir_all(tmp_root) or {}
	defer { os.rmdir_all(tmp_root) or {} }
	scoped := fs.new_scoped_fs(tmp_root)!

	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { listener.close() or {} }
	port := listener.addr()!.port()!

	spawn fn (mut l net.TcpListener) {
		for _ in 0 .. 3 {
			mut conn := l.accept() or { return }
			mut req_buf := []u8{len: 2048}
			_ = conn.read(mut req_buf) or { 0 }
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 11\r\nConnection: close\r\n\r\nhello-world') or {}
			conn.close() or {}
		}
	}(mut listener)

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
		timeout_ms:    3000
	}
	res := client.download(DownloadOptions{
		url:           'http://127.0.0.1:${port}/file.bin'
		content_types: ['application/octet-stream']
	}, scoped, 'sub/file.bin', none)!
	assert res.size == 11
	assert res.status_code == 200
	assert scoped.read('sub/file.bin')! == 'hello-world'
	$if !windows {
		st_mode := os.stat(res.path)!.get_mode()
		assert (u32(st_mode.bitmask()) & 0o777) == 0o600
	}

	// Inline <= 64 KiB fallback
	inline_res := client.download(DownloadOptions{
		url: 'http://127.0.0.1:${port}/inline.bin'
	}, none, '', none)!
	assert base64.decode(inline_res.data_b64).bytestr() == 'hello-world'

	// Disallowed content-type must reject and leave no output file
	mut bad_ct := false
	client.download(DownloadOptions{
		url:           'http://127.0.0.1:${port}/bad.bin'
		content_types: ['image/png']
	}, scoped, 'sub/should_not_exist.bin', none) or { bad_ct = true }
	assert bad_ct
	assert !scoped.exists('sub/should_not_exist.bin')
}
