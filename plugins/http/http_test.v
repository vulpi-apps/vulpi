module http

import compress.gzip
import encoding.base64
import net
import net.ssl
import os
import sync
import time
import vulpi.plugins.fs
import x.secret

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
	assert redact_url('https://api.example.com/cb?code=secret123&state=ok&access_token=tok') == 'https://api.example.com/cb?code=[REDACTED]&state=[REDACTED]&access_token=[REDACTED]'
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

fn test_http_1_through_14_pure_v_transport_and_proxy() {
	// HTTP-1: Generic-bridge opt-ins (allow_plain_http, strip_url_fragment, OPTIONS)
	// while preserving zero-value deny-by-default HttpClient{}.
	mut default_denied := false
	HttpClient{
		allowed_hosts: ['example.com']
		fetch:         fake_ok
	}.get('http://example.com/x') or { default_denied = true }
	assert default_denied

	// HTTP-1, HTTP-5, HTTP-6, HTTP-11, HTTP-12: Real loopback HTTP/1.1 server
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ln.close() or {} }
	port := ln.addr()!.port()!

	gz_payload := gzip.compress('hello-compressed-world'.bytes())!
	req_records := chan string{cap: 16}

	spawn fn (mut l net.TcpListener, gz []u8, recs chan string) {
		for {
			mut conn := l.accept() or { return }
			conn.set_read_timeout(2 * time.second)
			conn.set_write_timeout(2 * time.second)
			mut raw_req := []u8{cap: 4096}
			mut tmp := []u8{len: 2048}
			for {
				n := conn.read(mut tmp) or { break }
				if n <= 0 {
					break
				}
				raw_req << tmp[..n]
				if raw_req.len >= 4 && find_header_end(raw_req) != none {
					break
				}
			}
			head_str := raw_req.bytestr()
			if head_str == '' {
				conn.close() or {}
				continue
			}
			recs <- head_str
			first_line := head_str.all_before('\r\n')
			if first_line.contains('/many-headers') {
				mut sb := 'HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n'
				for i in 0 .. 120 {
					sb += 'X-Custom-${i}: val-${i}\r\n'
				}
				sb += '\r\nok'
				conn.write_string(sb) or {}
			} else if first_line.contains('/gzip') {
				mut hdr := 'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: ${gz.len}\r\nConnection: close\r\n\r\n'
				conn.write_string(hdr) or {}
				conn.write(gz) or {}
			} else if first_line.contains('/multi-cookie') {
				conn.write_string('HTTP/1.1 200 OK\r\nSet-Cookie: a=1\r\nSet-Cookie: b=2\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok') or {}
			} else if first_line.contains('/stale-post') {
				// Read any body briefly then close immediately so next pooled POST sees stale EOF.
				conn.write_string('HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: keep-alive\r\n\r\npong') or {}
				conn.close() or {}
				continue
			} else if first_line.contains('/keepalive') {
				conn.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nka') or {}
				// Keep open for second request on same connection!
				mut tmp2 := []u8{len: 2048}
				n2 := conn.read(mut tmp2) or { 0 }
				if n2 > 0 {
					recs <- tmp2[..n2].bytestr()
					conn.write_string('HTTP/1.1 200 OK\r\nContent-Length: 3\r\nConnection: close\r\n\r\nka2') or {}
				}
			} else if first_line.contains('/head-delay') {
				conn.write_string('HTTP/1.1 200 OK\r\nX-Before-Body: early\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n') or {}
				time.sleep(70 * time.millisecond)
				conn.write_string('5\r\nchunk\r\n0\r\n\r\n') or {}
			} else if first_line.contains('/stall') {
				conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n') or {}
				time.sleep(3 * time.second)
			} else if first_line.contains('/trickle') {
				conn.write_string('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n') or {}
				for _ in 0 .. 20 {
					conn.write_string('1\r\nx\r\n') or { break }
					time.sleep(40 * time.millisecond)
				}
				conn.write_string('0\r\n\r\n') or {}
			} else {
				conn.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok') or {}
			}
			conn.close() or {}
		}
	}(mut ln, gz_payload, req_records)

	client := HttpClient{
		allow_plain_http:   true
		allow_public_hosts: true
		allowed_hosts:      ['127.0.0.1']
		strip_url_fragment: true
		timeout_ms:         3000
	}

	// HTTP-1 & HTTP-6 & HTTP-12: Verbatim query, fragment stripped, no forced User-Agent / Content-Length: 0 on GET.
	r_ver := client.request(RequestOptions{
		method:      .get
		url:         'http://127.0.0.1:${port}/a%2Fb/c%20d?c=x%20y&e=&r=%7E&q=a%2bb&flag#dropme'
		raw_headers: [
			['X-Multi', 'one']!,
			['X-Multi', 'two']!,
		]
	})!
	assert r_ver.status_code == 200
	wire1 := <-req_records
	assert wire1.starts_with('GET /a%2Fb/c%20d?c=x%20y&e=&r=%7E&q=a%2bb&flag HTTP/1.1\r\n')
	assert !wire1.contains('#dropme')
	assert !wire1.to_lower().contains('user-agent:')
	assert !wire1.to_lower().contains('content-length:')
	assert wire1.contains('X-Multi: one\r\n') && wire1.contains('X-Multi: two\r\n')

	// OPTIONS method supported
	r_opt := client.request(RequestOptions{
		method: parse_method('OPTIONS')!
		url:    'http://127.0.0.1:${port}/opt'
	})!
	assert r_opt.status_code == 200
	wire_opt := <-req_records
	assert wire_opt.starts_with('OPTIONS /opt HTTP/1.1\r\n')

	// HTTP-5: >50 headers (120 headers) succeed by default, fail when capped at 60.
	r_many := client.request(RequestOptions{
		url: 'http://127.0.0.1:${port}/many-headers'
	})!
	assert r_many.headers['x-custom-119'] == 'val-119'
	_ = <-req_records

	mut hdr_cap_failed := false
	client.request(RequestOptions{
		url:                  'http://127.0.0.1:${port}/many-headers'
		max_response_headers: 60
	}) or { hdr_cap_failed = err.msg().contains('max_response_headers') }
	assert hdr_cap_failed
	_ = <-req_records

	// HTTP-11: auto_decompress strips content-encoding & content-length; raw_compressed keeps both.
	r_gz := client.request(RequestOptions{
		url: 'http://127.0.0.1:${port}/gzip'
	})!
	assert r_gz.body == 'hello-compressed-world'
	assert 'content-encoding' !in r_gz.headers
	assert 'content-length' !in r_gz.headers
	_ = <-req_records

	r_raw_gz := client.request(RequestOptions{
		url:            'http://127.0.0.1:${port}/gzip'
		raw_compressed: true
	})!
	assert r_raw_gz.body.bytes() == gz_payload
	assert r_raw_gz.headers['content-encoding'] == 'gzip'
	_ = <-req_records

	// HTTP-12: multi-value response Set-Cookie preserved in raw_headers.
	r_mc := client.request(RequestOptions{
		url: 'http://127.0.0.1:${port}/multi-cookie'
	})!
	set_cookies := r_mc.raw_headers.filter(it[0] == 'set-cookie')
	assert set_cookies.len == 2
	assert set_cookies[0][1] == 'a=1' && set_cookies[1][1] == 'b=2'
	_ = <-req_records

	// HTTP-7: Pool reuse + stale half-closed pooled connection discard before POST.
	ka1 := client.request(RequestOptions{
		url: 'http://127.0.0.1:${port}/keepalive'
	})!
	assert ka1.body == 'ka'
	ka2 := client.request(RequestOptions{
		url: 'http://127.0.0.1:${port}/keepalive'
	})!
	assert ka2.body == 'ka2'
	_ = <-req_records
	_ = <-req_records

	p1 := client.request(RequestOptions{
		method: .post
		url:    'http://127.0.0.1:${port}/stale-post'
		body:   'one'
	})!
	assert p1.body == 'pong'
	_ = <-req_records
	time.sleep(20 * time.millisecond)
	p2 := client.request(RequestOptions{
		method: .post
		url:    'http://127.0.0.1:${port}/stale-post'
		body:   'two'
	})!
	assert p2.body == 'pong'
	_ = <-req_records

	// HTTP-9: Stream delivers populated headers BEFORE body chunks arrive.
	mut mgr := new_stream_manager()
	mut head_t := i64(0)
	mut chunk_t := i64(0)
	mut saw_early_hdr := false
	head_t_ptr := &head_t
	chunk_t_ptr := &chunk_t
	early_ptr := &saw_early_hdr
	client.stream(mut mgr, 's-head', RequestOptions{
		url: 'http://127.0.0.1:${port}/head-delay'
	}, fn [head_t_ptr, chunk_t_ptr, early_ptr] (ev HttpStreamEvent) {
		now_ms := time.now().unix_milli()
		unsafe {
			if ev.kind == .headers {
				*head_t_ptr = now_ms
				if ev.headers['x-before-body'] == 'early' {
					*early_ptr = true
				}
			} else if ev.kind == .chunk && *chunk_t_ptr == 0 {
				*chunk_t_ptr = now_ms
			}
		}
	})!
	assert saw_early_hdr
	assert chunk_t - head_t >= 45
	_ = <-req_records

	// HTTP-2: Stalled stream cancel shuts down active socket immediately.
	t_cancel_start := time.now()
	spawn fn (mut m StreamManager) {
		time.sleep(70 * time.millisecond)
		m.cancel('s-stall')
	}(mut mgr)
	mut stall_cancelled := false
	client.stream(mut mgr, 's-stall', RequestOptions{
		url:        'http://127.0.0.1:${port}/stall'
		timeout_ms: 8000
	}, fn (_ev HttpStreamEvent) {}) or { stall_cancelled = true }
	cancel_elapsed := (time.now() - t_cancel_start).milliseconds()
	assert stall_cancelled
	assert cancel_elapsed < 1000, 'stalled cancel took ${cancel_elapsed}ms'
	_ = <-req_records

	// HTTP-3: Whole-request timeout ends slow trickle response at deadline.
	t_trickle := time.now()
	mut trickle_timed_out := false
	client.request(RequestOptions{
		url:        'http://127.0.0.1:${port}/trickle'
		timeout_ms: 150
	}) or { trickle_timed_out = err.msg().contains('timed out') }
	trickle_elapsed := (time.now() - t_trickle).milliseconds()
	assert trickle_timed_out
	assert trickle_elapsed < 1000
	_ = <-req_records
}

fn test_http_4_10_13_14_15_proxy_redirects_ipv6_and_tls_errors() {
	// HTTP-14 & HTTP-15: TLS error mapping and system CA bundle loader.
	assert format_tls_error(error_with_code('failed', -9984)).contains('TLS certificate verification failed')
	assert format_tls_error(error_with_code('failed', -29184)).contains('EOF')
	_, _ = resolve_system_ca_bundle()!

	// HTTP-4: NO_PROXY CIDR/domain/port matching & local HTTP proxy absolute-form request.
	assert matches_no_proxy('10.20.30.40', 443, '10.0.0.0/8')
	assert matches_no_proxy('api.internal.corp', 8080, '.internal.corp:8080')
	assert !matches_no_proxy('api.internal.corp', 443, '.internal.corp:8080')
	assert matches_no_proxy('::1', 11434, '::1/128')

	mut proxy_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { proxy_ln.close() or {} }
	proxy_port := proxy_ln.addr()!.port()!
	proxy_hits := chan string{cap: 4}
	spawn fn (mut l net.TcpListener, hits chan string) {
		mut conn := l.accept() or { return }
		defer { conn.close() or {} }
		mut buf := []u8{len: 2048}
		n := conn.read(mut buf) or { 0 }
		if n > 0 {
			hits <- buf[..n].bytestr()
		}
		conn.write_string('HTTP/1.1 200 OK\r\nContent-Length: 9\r\nConnection: close\r\n\r\nvia-proxy') or {}
	}(mut proxy_ln, proxy_hits)

	old_http_proxy := os.getenv('HTTP_PROXY')
	old_no_proxy := os.getenv('NO_PROXY')
	defer {
		if old_http_proxy == '' {
			os.unsetenv('HTTP_PROXY')
		} else {
			os.setenv('HTTP_PROXY', old_http_proxy, true)
		}
		if old_no_proxy == '' {
			os.unsetenv('NO_PROXY')
		} else {
			os.setenv('NO_PROXY', old_no_proxy, true)
		}
	}
	os.setenv('HTTP_PROXY', 'http://127.0.0.1:${proxy_port}', true)
	os.unsetenv('NO_PROXY')

	proxy_client := HttpClient{
		allow_plain_http:    true
		allow_public_hosts:  true
		use_system_proxy:    true
		allow_private_proxy: true
		allowed_hosts:       ['example.com']
		disable_keep_alive:  true
		resolve_host:        fn (_h string) ![]string {
			return ['93.184.216.34']
		}
	}
	pr_resp := proxy_client.request(RequestOptions{
		url: 'http://example.com/hello?a=1%202'
	})!
	assert pr_resp.body == 'via-proxy'
	proxy_wire := <-proxy_hits
	assert proxy_wire.starts_with('GET http://example.com/hello?a=1%202 HTTP/1.1\r\n')

	// HTTP-10: Redirect rules (cross-origin strips Authorization/Cookie/Proxy-Authorization,
	// 302 POST->GET, 307 preserves POST, max_redirects=10).
	mut seen_hdrs := []map[string]string{cap: 4}
	mut seen_methods := []HttpMethod{cap: 4}
	hdrs_ptr := &seen_hdrs
	methods_ptr := &seen_methods
	redir_c := HttpClient{
		allowed_hosts: ['a.example.com', 'b.example.com']
		request_fn:    fn [hdrs_ptr, methods_ptr] (opts RequestOptions, _limit int) !HttpResponse {
			unsafe {
				(*hdrs_ptr) << opts.headers.clone()
				(*methods_ptr) << opts.method
			}
			if opts.url.starts_with('https://a.example.com') {
				return HttpResponse{
					status_code: 302
					headers:     {
						'location': 'https://b.example.com/next'
					}
				}
			}
			return HttpResponse{
				status_code: 200
				body:        'ok:${opts.body}'
			}
		}
	}
	r_red := redir_c.request_v2(RequestOptions{
		method:          .post
		url:             'https://a.example.com/start'
		headers:         {
			'Authorization':       'Bearer tok'
			'Cookie':              'sid=secret'
			'Proxy-Authorization': 'Basic xyz'
			'X-Trace':             'keep-me'
		}
		body:            'post-body'
		redirect_policy: .follow
	})!
	assert r_red.body == 'ok:'
	assert seen_methods == [HttpMethod.post, HttpMethod.get]
	assert 'Cookie' !in seen_hdrs[1]
	assert 'Proxy-Authorization' !in seen_hdrs[1]
	assert 'Authorization' !in seen_hdrs[1]
	assert seen_hdrs[1]['X-Trace'] == 'keep-me'

	// HTTP-13: Bracketed IPv6 literal URL over real IPv6 loopback listener (when available).
	if mut v6_ln := net.listen_tcp(.ip6, '[::1]:0') {
		defer { v6_ln.close() or {} }
		v6_port := v6_ln.addr()!.port()!
		v6_wire := chan string{cap: 1}
		spawn fn (mut l net.TcpListener, out chan string) {
			mut c := l.accept() or { return }
			defer { c.close() or {} }
			mut b := []u8{len: 2048}
			n := c.read(mut b) or { 0 }
			if n > 0 {
				out <- b[..n].bytestr()
			}
			c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nipv6') or {}
		}(mut v6_ln, v6_wire)

		v6_client := HttpClient{
			allowed_hosts: ['[::1]']
		}
		v6_resp := v6_client.get('http://[::1]:${v6_port}/v6?k=1%202')!
		assert v6_resp == 'ipv6'
		w6 := <-v6_wire
		assert w6.contains('Host: [::1]:${v6_port}\r\n')
		assert w6.starts_with('GET /v6?k=1%202 HTTP/1.1\r\n')
	}
}

fn test_http_user_agent_override_and_no_proxy_boundaries() ! {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { listener.close() or {} }
	port := listener.addr()!.port()!
	wires := chan string{cap: 2}
	spawn fn (mut l net.TcpListener, out chan string) {
		for _ in 0 .. 2 {
			mut c := l.accept() or { break }
			mut b := []u8{len: 2048}
			n := c.read(mut b) or { 0 }
			if n > 0 {
				out <- b[..n].bytestr()
			}
			c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok') or {}
			c.close() or {}
		}
	}(mut listener, wires)

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
	}
	r_empty := client.request(RequestOptions{
		url:     'http://127.0.0.1:${port}/ua-empty'
		headers: {
			'User-Agent': ''
		}
	})!
	assert r_empty.status_code == 200
	w_empty := <-wires
	assert w_empty.contains('User-Agent: \r\n')
	assert !w_empty.contains('v.http')
	assert !w_empty.to_lower().contains('content-length:')

	r_custom := client.request(RequestOptions{
		url:     'http://127.0.0.1:${port}/ua-custom'
		headers: {
			'User-Agent': 'DezProbe/1.0'
		}
	})!
	assert r_custom.status_code == 200
	w_custom := <-wires
	assert w_custom.contains('User-Agent: DezProbe/1.0\r\n')
	assert !w_custom.contains('v.http')

	assert matches_no_proxy('127.0.0.1', 8080, '127.0.0.0/8')
	assert matches_no_proxy('[::1]', 443, '[::1]:443')
	assert !matches_no_proxy('[::1]', 8443, '[::1]:443')
}

fn test_repair_batch_ipv6_ssrf_cidr_redirect_case_and_policies() ! {
	// Shard 2 #1: Full IPv6 byte-mask decoding (eliminates 0:0:0:0:0:ffff:7f00:1 bypass and fc::1 false positive).
	assert is_private_or_reserved_ip('0:0:0:0:0:ffff:7f00:1')
	assert is_private_or_reserved_ip('0:0:0:0:0:ffff:127.0.0.1')
	assert is_private_or_reserved_ip('::ffff:127.0.0.1')
	assert is_private_or_reserved_ip('::ffff:7f00:1')
	assert is_private_or_reserved_ip('::127.0.0.1')
	assert !is_private_or_reserved_ip('fc::1')
	assert is_private_or_reserved_ip('fc00::1')
	assert is_private_or_reserved_ip('fd12::1')
	assert is_private_or_reserved_ip('fe80::1')
	assert is_private_or_reserved_ip('febf::1')
	assert !is_private_or_reserved_ip('fe00::1')
	assert is_private_or_reserved_ip('ff02::1')
	assert !is_private_or_reserved_ip('::ffff:8.8.8.8')
	assert !is_private_or_reserved_ip('0:0:0:0:0:ffff:8.8.8.8')

	// EDGE-6.1: IPv6-mapped IPv4 in NO_PROXY CIDR matching.
	assert matches_no_proxy('::ffff:127.0.0.1', 80, '::ffff:127.0.0.0/104')
	assert !matches_no_proxy('::ffff:8.8.8.8', 80, '::ffff:127.0.0.0/104')

	// BUG-2: Uppercase scheme redirects resolve cross-origin and strip sensitive headers.
	mut ln_src := net.listen_tcp(.ip, '127.0.0.1:0')!
	port_src := ln_src.addr()!.port()!
	mut ln_dst := net.listen_tcp(.ip, '127.0.0.1:0')!
	port_dst := ln_dst.addr()!.port()!

	spawn fn (mut l1 net.TcpListener, p2 int) {
		for _ in 0 .. 3 {
			mut c1 := l1.accept() or { break }
			mut b := []u8{len: 2048}
			_ = c1.read(mut b) or { 0 }
			c1.write_string('HTTP/1.1 302 Found\r\nLocation: HTTP://127.0.0.1:${p2}/landing\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
			c1.close() or {}
		}
		l1.close() or {}
	}(mut ln_src, port_dst)
	spawn fn (mut l2 net.TcpListener) {
		for _ in 0 .. 1 {
			mut c2 := l2.accept() or { break }
			mut b := []u8{len: 2048}
			n := c2.read(mut b) or { 0 }
			req := if n > 0 { b[..n].clone().bytestr() } else { '' }
			has_secret := req.to_lower().contains('authorization:')
				|| req.to_lower().contains('cookie:')
			body := if has_secret { 'leaked' } else { 'clean' }
			c2.write_string('HTTP/1.1 200 OK\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}') or {}
			c2.close() or {}
		}
		l2.close() or {}
	}(mut ln_dst)

	// BUG-4: HttpClient.default_redirect_policy = .follow applies when RequestOptions.redirect_policy is left as .inherit.
	follow_client := HttpClient{
		allowed_hosts:           ['127.0.0.1']
		default_redirect_policy: .follow
	}
	r_follow := follow_client.request(RequestOptions{
		url:     'http://127.0.0.1:${port_src}/start'
		headers: {
			'Authorization': 'Bearer supersecret'
			'Cookie':        'sid=abc'
		}
	})!
	assert r_follow.status_code == 200
	assert r_follow.body == 'clean'
	assert r_follow.final_url == 'http://127.0.0.1:${port_dst}/landing'

	// BUG-4: Zero-value HttpClient defaults to .error, and explicit RequestOptions.redirect_policy overrides client default.
	mut zero_denied := false
	zero_client := HttpClient{
		allowed_hosts: ['127.0.0.1']
	}
	zero_client.request(RequestOptions{
		url: 'http://127.0.0.1:${port_src}/start'
	}) or { zero_denied = true }
	assert zero_denied

	mut override_denied := false
	follow_client.request(RequestOptions{
		url:             'http://127.0.0.1:${port_src}/start'
		redirect_policy: .error
	}) or { override_denied = true }
	assert override_denied

	// HTTP-3: HTTPS proxy URL parsing and TLS CONNECT over HTTPS proxy.
	ep_https := parse_proxy_url('https://proxy.example.com:8443')!
	assert ep_https.scheme == 'https'
	assert ep_https.port == 8443
	assert ep_https.host == 'proxy.example.com'

	// Test HTTPS proxy TLS CONNECT -> plain HTTP target and nested HTTPS target over real TLS loopback proxy.
	cert_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.crt')
	key_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.key')
	if os.is_file(cert_path) && os.is_file(key_path) {
		mut probe_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
		ssl_port := probe_ln.addr()!.port()!
		probe_ln.close() or {}

		mut ssl_ln := ssl.new_ssl_listener('127.0.0.1:${ssl_port}', ssl.SSLConnectConfig{
			cert:     cert_path
			cert_key: key_path
		})!
		defer { ssl_ln.shutdown() or {} }

		mut probe_tgt := net.listen_tcp(.ip, '127.0.0.1:0')!
		tgt_tls_port := probe_tgt.addr()!.port()!
		probe_tgt.close() or {}

		mut tgt_ssl_ln := ssl.new_ssl_listener('127.0.0.1:${tgt_tls_port}', ssl.SSLConnectConfig{
			cert:     cert_path
			cert_key: key_path
		})!
		defer { tgt_ssl_ln.shutdown() or {} }

		spawn fn (mut l ssl.SSLListener) {
			mut c := l.accept() or { return }
			defer { c.shutdown() or {} }
			mut buf := []u8{len: 2048}
			_ = c.read(mut buf) or { 0 }
			c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\nnested-tls') or {}
		}(mut tgt_ssl_ln)

		https_proxy_wire := chan string{cap: 1}
		spawn fn (mut l ssl.SSLListener, out chan string) {
			// Connection 1: plain HTTP over HTTPS proxy.
			if mut c := l.accept() {
				mut buf := []u8{len: 2048}
				n := c.read(mut buf) or { 0 }
				if n > 0 {
					out <- buf[..n].bytestr()
				}
				c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\nhttps-proxy') or {}
				c.shutdown() or {}
			}
			// Connection 2: CONNECT tunnel to HTTPS target (TLS inside TLS).
			if mut c2 := l.accept() {
				defer { c2.shutdown() or {} }
				mut buf2 := []u8{len: 2048}
				n2 := c2.read(mut buf2) or { 0 }
				if n2 <= 0 {
					return
				}
				req2 := buf2[..n2].bytestr()
				first2 := req2.all_before('\r\n')
				if first2.starts_with('CONNECT ') {
					dest := first2.split(' ')[1]
					mut up := net.dial_tcp(dest) or { return }
					defer { up.close() or {} }
					up.set_read_timeout(15 * time.millisecond)
					up.set_write_timeout(2 * time.second)
					c2.set_read_timeout(15 * time.millisecond)
					c2.set_write_timeout(2 * time.second)
					c2.write_string('HTTP/1.1 200 Connection Established\r\n\r\n') or { return }
					// Single-threaded tunnel relay: mbedTLS SSLConn is not safe for concurrent read + write.
					mut pbuf := []u8{len: 4096}
					mut ubuf := []u8{len: 4096}
					mut closed := false
					for _ in 0 .. 400 {
						if closed {
							break
						}
						for {
							pn := c2.read(mut pbuf) or {
								if err.msg().contains('timed out') || err.code() == -26624 {
									break
								}
								closed = true
								break
							}
							if pn <= 0 {
								closed = true
								break
							}
							up.write(pbuf[..pn]) or {
								closed = true
								break
							}
						}
						if closed {
							break
						}
						for {
							un := up.read(mut ubuf) or {
								if err.msg().contains('timed out') {
									break
								}
								closed = true
								break
							}
							if un <= 0 {
								closed = true
								break
							}
							c2.write(ubuf[..un]) or {
								closed = true
								break
							}
						}
					}
				}
			}
		}(mut ssl_ln, https_proxy_wire)

		https_proxy_client := HttpClient{
			allowed_hosts:            ['example.com', '127.0.0.1']
			allow_plain_http:         true
			allow_private_proxy:      true
			allow_private_network:    true
			insecure_skip_tls_verify: true
			disable_keep_alive:       true
			proxy_url:                'https://127.0.0.1:${ssl_port}'
			resolve_host:             fn (_h string) ![]string {
				return ['93.184.216.34']
			}
		}
		hp_resp := https_proxy_client.request(RequestOptions{
			url: 'http://example.com/via-https-proxy'
		})!
		assert hp_resp.body == 'https-proxy'
		hp_wire := <-https_proxy_wire
		assert hp_wire.starts_with('GET http://example.com/via-https-proxy HTTP/1.1\r\n')

		nested_resp := https_proxy_client.request(RequestOptions{
			url: 'https://127.0.0.1:${tgt_tls_port}/nested'
		})!
		assert nested_resp.body == 'nested-tls'
	}
}

// test_http1_keepalive_and_http9_pool_idle_timeout verifies HTTP-1 & HTTP-9.
fn test_http1_keepalive_and_http9_pool_idle_timeout() ! {
	assert HttpClient{}.pool_idle_timeout_ms == 90_000

	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ln.close() or {} }
	port := ln.addr()!.port()!
	conn_count := chan int{cap: 4}
	spawn fn (mut l net.TcpListener, counts chan int) {
		mut seq := 0
		for {
			mut c := l.accept() or { return }
			c.set_read_timeout(2 * time.second)
			c.set_write_timeout(2 * time.second)
			seq++
			counts <- seq
			mut buf := []u8{len: 1024}
			n := c.read(mut buf) or { 0 }
			if n > 0 {
				c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nok') or {}
			}
			c.close() or {}
		}
	}(mut ln, conn_count)

	// Verify TCP keepalive socket option is enabled on dialed TCP sockets (HTTP-1).
	mut ka_tok := &StreamToken{}
	mut probe_tcp := dial_tcp_with_deadline('127.0.0.1:${port}', time.now().add(2 * time.second),
		true, ka_tok, KeepaliveTuning{
			idle_s:          15
			interval_s:      5
			count:           3
			user_timeout_ms: 30_000
		})!
	assert C.vulpi_http_get_keepalive_enabled(i32(probe_tcp.sock.handle)) == 1
	probe_tcp.close() or {}
	_ = <-conn_count

	// Short custom pool_idle_timeout_ms expires pooled connection so 2nd request dials anew.
	client := HttpClient{
		allowed_hosts:        ['127.0.0.1']
		pool_idle_timeout_ms: 25
	}
	assert client.request(RequestOptions{ url: 'http://127.0.0.1:${port}/p1' })!.body == 'ok'
	c1 := <-conn_count
	time.sleep(60 * time.millisecond)
	assert client.request(RequestOptions{ url: 'http://127.0.0.1:${port}/p2' })!.body == 'ok'
	c2 := <-conn_count
	assert c2 == c1 + 1
}

// test_http2_socks5_and_env_var_error verifies HTTP-2 (RFC 1928 + RFC 1929 auth)
// and unsupported proxy env var reporting.
fn test_http2_socks5_and_env_var_error() ! {
	// Unsupported proxy scheme must include env var name.
	old_all := os.getenv('ALL_PROXY')
	old_http := os.getenv('HTTP_PROXY')
	old_https := os.getenv('HTTPS_PROXY')
	defer {
		if old_all == '' {
			os.unsetenv('ALL_PROXY')
		} else {
			os.setenv('ALL_PROXY', old_all, true)
		}
		if old_http == '' {
			os.unsetenv('HTTP_PROXY')
		} else {
			os.setenv('HTTP_PROXY', old_http, true)
		}
		if old_https == '' {
			os.unsetenv('HTTPS_PROXY')
		} else {
			os.setenv('HTTPS_PROXY', old_https, true)
		}
	}
	os.unsetenv('HTTP_PROXY')
	os.unsetenv('HTTPS_PROXY')
	os.setenv('ALL_PROXY', 'socks4://127.0.0.1:1080', true)
	sys_c := HttpClient{
		allowed_hosts:       ['example.com']
		allow_plain_http:    true
		use_system_proxy:    true
		allow_private_proxy: true
	}
	mut bad_proxy_err := ''
	sys_c.request(RequestOptions{ url: 'http://example.com/' }) or { bad_proxy_err = err.msg() }
	assert bad_proxy_err.contains('ALL_PROXY')
	assert bad_proxy_err.contains('socks4')
	os.unsetenv('ALL_PROXY')

	// Mock SOCKS5 server testing both no-auth (socks5://) and RFC 1929 user/pass (socks5h://).
	mut s5_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { s5_ln.close() or {} }
	s5_port := s5_ln.addr()!.port()!
	s5_targets := chan string{cap: 2}

	spawn fn (mut l net.TcpListener, out chan string) {
		for idx in 0 .. 2 {
			mut c := l.accept() or { return }
			mut gbuf := []u8{len: 16}
			gn := c.read(mut gbuf) or {
				c.close() or {}
				continue
			}
			if gn < 3 || gbuf[0] != 0x05 {
				c.close() or {}
				continue
			}
			if idx == 1 {
				// Require RFC 1929 user/pass auth on second connection.
				c.write([u8(0x05), 0x02]) or {}
				mut abuf := []u8{len: 64}
				an := c.read(mut abuf) or { 0 }
				if an < 5 || abuf[0] != 0x01 {
					c.write([u8(0x01), 0x01]) or {}
					c.close() or {}
					continue
				}
				ulen := int(abuf[1])
				user := abuf[2..2 + ulen].bytestr()
				plen := int(abuf[2 + ulen])
				pass := abuf[3 + ulen..3 + ulen + plen].bytestr()
				if user != 'alice' || pass != 'secret' {
					c.write([u8(0x01), 0x01]) or {}
					c.close() or {}
					continue
				}
				c.write([u8(0x01), 0x00]) or {}
			} else {
				c.write([u8(0x05), 0x00]) or {}
			}

			mut cbuf := []u8{len: 256}
			cn := c.read(mut cbuf) or { 0 }
			mut dest := ''
			if cn >= 7 && cbuf[0] == 0x05 && cbuf[1] == 0x01 {
				atyp := cbuf[3]
				if atyp == 0x03 {
					dlen := int(cbuf[4])
					dest = cbuf[5..5 + dlen].bytestr()
				}
			}
			out <- dest
			c.write([u8(0x05), 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 80]) or {}
			mut hbuf := []u8{len: 2048}
			_ = c.read(mut hbuf) or { 0 }
			c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\nsocks5') or {}
			c.close() or {}
		}
	}(mut s5_ln, s5_targets)

	c_noauth := HttpClient{
		allowed_hosts:       ['remote.example']
		allow_plain_http:    true
		allow_private_proxy: true
		disable_keep_alive:  true
		proxy_url:           'socks5://127.0.0.1:${s5_port}'
		resolve_host:        fn (_h string) ![]string {
			return ['93.184.216.34']
		}
	}
	r1 := c_noauth.request(RequestOptions{ url: 'http://remote.example/a' })!
	assert r1.body == 'socks5'
	s5_t1 := <-s5_targets
	assert s5_t1 == 'remote.example'

	c_auth := HttpClient{
		allowed_hosts:       ['onion.example']
		allow_plain_http:    true
		allow_private_proxy: true
		disable_keep_alive:  true
		proxy_url:           'socks5h://alice:secret@127.0.0.1:${s5_port}'
		resolve_host:        fn (_h string) ![]string {
			return ['93.184.216.34']
		}
	}
	r2 := c_auth.request(RequestOptions{ url: 'http://onion.example/b' })!
	assert r2.body == 'socks5'
	s5_t2 := <-s5_targets
	assert s5_t2 == 'onion.example'

	// Test socks= OS proxy blob parsing (HTTP-3).
	chosen, bypass := parse_os_proxy_blob('socks=socks5://127.0.0.1:9050\nbypass=localhost',
		'https')
	assert chosen == 'socks5://127.0.0.1:9050'
	assert bypass == 'localhost'
}

// test_http4_5_6_7_8_and_sec12 verifies HTTP-4, HTTP-5, HTTP-6, HTTP-7, HTTP-8, and SEC-12.
fn test_http4_5_6_7_8_and_sec12() ! {
	// HTTP-4: forward-compatible http2 boolean option.
	h2_client := HttpClient{
		allowed_hosts: ['example.com']
		http2:         true
		fetch:         fake_ok
	}
	assert h2_client.http2
	assert h2_client.get('https://example.com/h2')! == 'body:https://example.com/h2'

	// HTTP-7: RFC 9110 tchar header validation.
	assert is_valid_http_token("X-Custom.Name+1!#$%&'*^_`|~")
	assert !is_valid_http_token('Bad Header')
	assert !is_valid_http_token('Bad:Header')
	assert !is_valid_http_token('')
	validate_headers({
		"X-Custom.Name+1!#$%&'*^_`|~": 'ok'
	})!

	// HTTP-6: Typed HttpError with stage, origin-only sanitized url, os_error.
	err_client := HttpClient{
		allowed_hosts: ['127.0.0.1']
		timeout_ms:    500
	}
	mut got_http_err := false
	_ = err_client.request(RequestOptions{
		url: 'http://127.0.0.1:1/cb?access_token=secret123&ok=1'
	}) or {
		if err is HttpError {
			got_http_err = true
			assert err.stage == 'connect'
			assert err.url == 'http://127.0.0.1:1'
			assert err.sensitive_url == 'http://127.0.0.1:1/cb?access_token=secret123&ok=1'
			assert !err.msg().contains('secret123')
			assert !err.msg().contains('/cb')
			assert err.os_error != ''
		}
		HttpResponse{}
	}
	assert got_http_err

	// Loopback server for HTTP-5, HTTP-7, HTTP-8, SEC-12.
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ln.close() or {} }
	port := ln.addr()!.port()!
	spawn fn (mut l net.TcpListener) {
		for {
			mut c := l.accept() or { return }
			mut buf := []u8{len: 4096}
			n := c.read(mut buf) or { 0 }
			if n <= 0 {
				c.close() or {}
				continue
			}
			req := buf[..n].bytestr()
			first := req.all_before('\r\n')
			if first.starts_with('PROPFIND ') {
				c.write_string('HTTP/1.1 207 Multi-Status\r\nX-Weird.Header+1!: yes\r\nContent-Length: 4\r\nConnection: close\r\n\r\nprop') or {}
			} else if first.contains('/userinfo') {
				has_basic := req.contains('Authorization: Basic dXNlcjpwYXNz\r\n')
				body := if has_basic { 'auth-ok' } else { 'no-auth' }
				c.write_string('HTTP/1.1 200 OK\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}') or {}
			} else if first.contains('/303-head') {
				c.write_string('HTTP/1.1 303 See Other\r\nLocation: /303-target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
			} else if first.contains('/303-target') {
				body := if first.starts_with('HEAD ') { '' } else { 'not-head' }
				hdr := if first.starts_with('HEAD ') { 'ok-head' } else { 'was-get' }
				c.write_string('HTTP/1.1 200 OK\r\nX-Seen-Method: ${hdr}\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}') or {}
			} else if first.contains('/302-no-loc') {
				c.write_string('HTTP/1.1 302 Found\r\nContent-Length: 6\r\nConnection: close\r\n\r\nno-loc') or {}
			} else if first.contains('/idle-stall') {
				c.write_string('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n') or {}
				c.write_string('2\r\nhi\r\n') or {}
				time.sleep(150 * time.millisecond)
				c.close() or {}
				return
			} else {
				c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok') or {}
			}
			c.close() or {}
		}
	}(mut ln)

	// HTTP-8: Arbitrary RFC 9110 token method + HTTP-7 response header preserved.
	c8 := HttpClient{
		allowed_hosts:           ['127.0.0.1']
		allow_url_userinfo:      true
		default_redirect_policy: .follow
	}
	r_prop := c8.request(RequestOptions{
		custom_method: 'PROPFIND'
		url:           'http://127.0.0.1:${port}/dav'
		headers:       {
			'X-Req.Token+1': 'v'
		}
	})!
	assert r_prop.status_code == 207
	assert r_prop.body == 'prop'
	assert r_prop.headers['x-weird.header+1!'] == 'yes'

	// HTTP-8: allow_url_userinfo sends Basic auth and strips credentials from final_url.
	r_ui := c8.request(RequestOptions{
		url: 'http://user:pass@127.0.0.1:${port}/userinfo'
	})!
	assert r_ui.body == 'auth-ok'
	assert !r_ui.final_url.contains('user:pass')
	assert !r_ui.final_url.contains('@')
	assert !r_ui.final_url.contains('pass')

	// HTTP-8: 303 preserves HEAD.
	r_303 := c8.request(RequestOptions{
		method: .head
		url:    'http://127.0.0.1:${port}/303-head'
	})!
	assert r_303.status_code == 200
	assert r_303.headers['x-seen-method'] == 'ok-head'

	// HTTP-8: 3xx without Location returns response as-is.
	r_noloc := c8.request(RequestOptions{
		url: 'http://127.0.0.1:${port}/302-no-loc'
	})!
	assert r_noloc.status_code == 302
	assert r_noloc.body == 'no-loc'

	// HTTP-5: no_timeout_ms (-1) and idle_timeout_ms triggers read timeout before total_timeout_ms.
	assert no_timeout_ms == -1
	assert c8.effective_total_timeout_ms(RequestOptions{ timeout_ms: no_timeout_ms }) == no_timeout_ms
	mut idle_timed_out := false
	_ = c8.request(RequestOptions{
		url:              'http://127.0.0.1:${port}/idle-stall'
		total_timeout_ms: no_timeout_ms
		idle_timeout_ms:  75
	}) or {
		if err is HttpError {
			idle_timed_out = err.stage == 'read' && err.os_error.contains('timed out')
		}
		HttpResponse{}
	}
	assert idle_timed_out

	// SEC-12: CrossOriginBodyRedirectPolicy (.refuse / no_cross_origin_body_redirect / .strip_body_to_get).
	sec12_client := HttpClient{
		allowed_hosts: ['a.example.com', 'b.example.com']
		request_fn:    fn (opts RequestOptions, _limit int) !HttpResponse {
			if opts.url.starts_with('https://a.example.com') {
				return HttpResponse{
					status_code: 302
					headers:     {
						'location': 'https://b.example.com/target'
					}
				}
			}
			return HttpResponse{
				status_code: 200
				body:        '${opts.method}:${opts.body}'
			}
		}
	}
	for m in [HttpMethod.put, HttpMethod.patch, HttpMethod.delete] {
		mut refused := false
		_ = sec12_client.request(RequestOptions{
			method:                        m
			url:                           'https://a.example.com/upload'
			body:                          'sensitive-payload'
			redirect_policy:               .follow
			no_cross_origin_body_redirect: true
		}) or {
			if err is HttpError {
				if err.stage == 'redirect' && err.os_error.contains('redirect_denied') {
					refused = true
				}
			}
			HttpResponse{}
		}
		assert refused, 'expected SEC-12 redirect_denied for ${m}'

		stripped := sec12_client.request(RequestOptions{
			method:                            m
			url:                               'https://a.example.com/upload'
			body:                              'sensitive-payload'
			redirect_policy:                   .follow
			cross_origin_body_redirect_policy: .strip_body_to_get
		})!
		assert stripped.body == 'get:'
	}
}

@[heap]
struct StreamEventRecorder {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	events []HttpStreamEvent
}

fn (mut r StreamEventRecorder) push(ev HttpStreamEvent) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.events << ev
}

fn (mut r StreamEventRecorder) snapshot() []HttpStreamEvent {
	r.mu.lock()
	defer { r.mu.unlock() }
	return r.events.clone()
}

fn test_http_error_url_sanitization_and_property_redaction() {
	// 1. AWS, GCP, Azure SAS signed URLs and webhook path secrets must never leak
	// into HttpError.msg(), HttpError.url, stream error events, or redact_url().
	samples := [
		'https://s3.example.com/bucket/key?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIASECRETCRED&X-Amz-Signature=AWSSECRET999&X-Amz-Security-Token=AWSTOKEN888',
		'https://storage.example.com/obj?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=GCPCRED777&X-Goog-Signature=GCPSIG666',
		'https://acct.blob.example.com/container/blob?sv=2024-05-04&se=2099-01-01&sr=b&sp=r&sig=AZURESASSECRET555',
		'https://hooks.example.com/services/T00000000/B00000000/WEBHOOKPATHSECRET444',
	]
	secrets := [
		'AKIASECRETCRED',
		'AWSSECRET999',
		'AWSTOKEN888',
		'GCPCRED777',
		'GCPSIG666',
		'AZURESASSECRET555',
		'WEBHOOKPATHSECRET444',
		'/services/T00000000',
	]

	deny_client := HttpClient{
		allowed_hosts: []
	}
	mut mgr := new_stream_manager()
	for idx, raw in samples {
		mut msg := ''
		mut err_url := ''
		mut sens_url := ''
		deny_client.request(RequestOptions{ url: raw }) or {
			msg = err.msg()
			if err is HttpError {
				err_url = err.url
				sens_url = err.sensitive_url
			}
			HttpResponse{}
		}
		assert msg != ''
		assert err_url.starts_with('https://')
		assert !err_url.contains('?')
		assert !err_url.contains('/services')
		assert !err_url.contains('/bucket')
		assert sens_url == raw
		for sec in secrets {
			assert !msg.contains(sec), 'HttpError.msg() leaked secret "${sec}": ${msg}'
			assert !err_url.contains(sec), 'HttpError.url leaked secret "${sec}": ${err_url}'
		}

		// Stream error event must also contain only scheme+host and zero secrets.
		mut rec := &StreamEventRecorder{}
		deny_client.stream(mut mgr, 'san-${idx}', RequestOptions{ url: raw }, fn [mut rec] (ev HttpStreamEvent) {
			rec.push(ev)
		}) or {}
		evs := rec.snapshot()
		assert evs.len == 1 && evs[0].kind == .error
		for sec in secrets {
			assert !evs[0].message.contains(sec), 'stream error message leaked "${sec}"'
			assert !evs[0].url.contains(sec), 'stream error url leaked "${sec}"'
		}

		// Direct redact_url redacts ALL query values.
		red := redact_url(raw)
		for sec in ['AKIASECRETCRED', 'AWSSECRET999', 'AWSTOKEN888', 'GCPCRED777', 'GCPSIG666',
			'AZURESASSECRET555'] {
			assert !red.contains(sec), 'redact_url leaked "${sec}": ${red}'
		}
	}

	// 2. Property test across 200 arbitrary query keys, arbitrary values, and path secrets.
	mut seed := u64(0x9e3779b97f4a7c15)
	for i in 0 .. 200 {
		seed = seed * 6364136223846793005 + 1442695040888963407
		k1 := 'param_${(seed >> 16) % 997}'
		v1 := 'VAL_${i}_${seed & 0xffff_ffff:x}'
		seed = seed * 6364136223846793005 + 1442695040888963407
		k2 := 'custom_${(seed >> 24) % 997}'
		v2 := 'QSEC_${i}_${(seed >> 8) & 0xffff_ffff:x}'
		path_sec := 'PSEC_${i}_${(seed >> 20) & 0xffff_ffff:x}'
		u := 'https://prop.example.com:8443/hook/${path_sec}?${k1}=${v1}&${k2}=${v2}#FRAG_${i}'

		red := redact_url(u)
		assert !red.contains(v1), 'redact_url leaked arbitrary value ${v1}'
		assert !red.contains(v2), 'redact_url leaked arbitrary value ${v2}'
		assert !red.contains('FRAG_${i}'), 'redact_url leaked fragment'
		assert red.contains('${k1}=[REDACTED]') && red.contains('${k2}=[REDACTED]')

		e := make_http_error('read', u, 'failed reading ${u}', 0, 0)
		em := e.msg()
		assert em.contains('https://prop.example.com:8443')
		assert !em.contains(v1), 'HttpError.msg leaked ${v1}: ${em}'
		assert !em.contains(v2), 'HttpError.msg leaked ${v2}: ${em}'
		assert !em.contains(path_sec), 'HttpError.msg leaked path secret ${path_sec}: ${em}'
		assert !em.contains('FRAG_${i}')
	}
}

fn test_tls_close_delimited_truncation_detection_and_close_notify() ! {
	$if use_openssl ? {
		return
	}
	cert_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.crt')
	key_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.key')
	if !os.is_file(cert_path) || !os.is_file(key_path) {
		return
	}

	mut probe_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	ssl_port := probe_ln.addr()!.port()!
	probe_ln.close() or {}

	mut ssl_ln := ssl.new_ssl_listener('127.0.0.1:${ssl_port}', ssl.SSLConnectConfig{
		cert:          cert_path
		cert_key:      key_path
		read_timeout:  5 * time.second
		write_timeout: 5 * time.second
	})!
	defer { ssl_ln.shutdown() or {} }

	// Server handles requests based on path:
	//   /truncated -> close-delimited body WITHOUT close_notify (bare TCP close)
	//   /clean     -> close-delimited body WITH genuine mbedtls_ssl_close_notify
	spawn fn (mut l ssl.SSLListener) {
		mut served := 0
		for served < 7 {
			mut c := l.accept_with_timeouts(5 * time.second, 5 * time.second) or {
				if err.code() == -74 {
					continue
				}
				return
			}
			served++
			mut buf := []u8{len: 2048}
			n := c.read(mut buf) or {
				c.shutdown() or {}
				continue
			}
			req := if n > 0 { buf[..n].bytestr() } else { '' }
			first := req.all_before('\r\n')
			c.write_string('HTTP/1.1 200 OK\r\nConnection: close\r\n\r\npartial-tls-payload') or {
				c.shutdown() or {}
				continue
			}
			if first.contains('/clean') {
				// Genuine TLS close_notify before socket shutdown.
				unsafe { C.vulpi_http_tls_close_notify(voidptr(&c.ssl)) }
			}
			c.shutdown() or {}
		}
	}(mut ssl_ln)

	client := HttpClient{
		allowed_hosts:            ['127.0.0.1']
		insecure_skip_tls_verify: true
		disable_keep_alive:       true
		timeout_ms:               5000
	}
	root := os.join_path(os.temp_dir(), 'vulpi_http_tls_trunc_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!

	// 1. Truncated close-delimited TLS fails with typed .tls_truncated in request().
	mut req_trunc := false
	client.request(RequestOptions{
		url: 'https://127.0.0.1:${ssl_port}/truncated'
	}) or {
		if err is HttpError {
			req_trunc = err.kind == .tls_truncated && err.code() == err_code_tls_truncated
		}
		HttpResponse{}
	}
	assert req_trunc, 'expected typed .tls_truncated error from request()'

	// 2. Truncated close-delimited TLS fails with .error(code='tls_truncated') in stream().
	mut mgr := new_stream_manager()
	mut rec := &StreamEventRecorder{}
	mut stream_trunc := false
	client.stream(mut mgr, 'tls-trunc-1', RequestOptions{
		url: 'https://127.0.0.1:${ssl_port}/truncated'
	}, fn [mut rec] (ev HttpStreamEvent) {
		rec.push(ev)
	}) or {
		if err is HttpError {
			stream_trunc = err.kind == .tls_truncated
		}
	}
	assert stream_trunc, 'expected typed .tls_truncated error from stream()'
	sevs := rec.snapshot()
	assert sevs.len >= 1 && sevs[sevs.len - 1].kind == .error
	assert sevs[sevs.len - 1].code == 'tls_truncated'

	// 3. Truncated close-delimited TLS fails in download() and NEVER moves temp file into place.
	mut dl_trunc := false
	client.download(DownloadOptions{
		url: 'https://127.0.0.1:${ssl_port}/truncated'
	}, scoped, 'truncated.bin', none) or {
		if err is HttpError {
			dl_trunc = err.kind == .tls_truncated
		}
		DownloadResult{}
	}
	assert dl_trunc, 'expected typed .tls_truncated error from download()'
	assert !scoped.exists('truncated.bin'), 'download moved truncated file into destination!'
	entries := os.ls(root) or { []string{} }
	for e in entries {
		assert !e.starts_with('.vulpi.dl.'), 'leaked temp download file: ${e}'
	}

	// 4. Proper TLS close_notify succeeds in request(), stream(), and download().
	clean_req := client.request(RequestOptions{
		url: 'https://127.0.0.1:${ssl_port}/clean'
	})!
	assert clean_req.body == 'partial-tls-payload'
	assert !clean_req.unverified_tls_eof

	mut clean_rec := &StreamEventRecorder{}
	client.stream(mut mgr, 'tls-clean-1', RequestOptions{
		url: 'https://127.0.0.1:${ssl_port}/clean'
	}, fn [mut clean_rec] (ev HttpStreamEvent) {
		clean_rec.push(ev)
	})!
	cevs := clean_rec.snapshot()
	assert cevs.len >= 2 && cevs[cevs.len - 1].kind == .done
	assert !cevs[cevs.len - 1].unverified_tls_eof

	clean_dl := client.download(DownloadOptions{
		url: 'https://127.0.0.1:${ssl_port}/clean'
	}, scoped, 'clean.bin', none)!
	assert clean_dl.size == u64('partial-tls-payload'.len)
	assert !clean_dl.unverified_tls_eof
	assert scoped.read('clean.bin')! == 'partial-tls-payload'

	// 5. Explicit opt-out allow_unclean_tls_eof accepts bare EOF and marks unverified_tls_eof.
	opt_out := client.request(RequestOptions{
		url:                   'https://127.0.0.1:${ssl_port}/truncated'
		allow_unclean_tls_eof: true
	})!
	assert opt_out.body == 'partial-tls-payload'
	assert opt_out.unverified_tls_eof
}

fn test_issue_249_happy_eyeballs_dns_timeout_and_ssrf_per_address() ! {
	// 1. Interleaving alternates IPv6 and IPv4 while preserving family order.
	a_v6_1 := net.resolve_ipaddrs('[::1]:80', .ip6, .tcp)![0]
	a_v6_2 := net.resolve_ipaddrs('[::1]:81', .ip6, .tcp)![0]
	a_v4_1 := net.resolve_ipaddrs('127.0.0.1:80', .ip, .tcp)![0]
	a_v4_2 := net.resolve_ipaddrs('127.0.0.1:81', .ip, .tcp)![0]
	inter := interleave_addrs_happy_eyeballs([a_v6_1, a_v6_2, a_v4_1, a_v4_2])
	assert inter.len == 4
	assert inter[0].family() == .ip6
	assert inter[1].family() == .ip
	assert inter[2].family() == .ip6
	assert inter[3].family() == .ip

	// 2. Unresponsive / blackholed first address + working second address connects in < 1s.
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ln.close() or {} }
	port := ln.addr()!.port()!
	spawn fn (mut l net.TcpListener) {
		mut c := l.accept() or { return }
		c.close() or {}
	}(mut ln)

	blackhole := net.resolve_ipaddrs('192.0.2.1:81', .ip, .tcp)![0]
	working := net.resolve_ipaddrs('127.0.0.1:${port}', .ip, .tcp)![0]
	t0 := time.now()
	mut tok := new_stream_token('he-1')
	mut conn := dial_addrs_happy_eyeballs([blackhole, working], 'dual.example',
		time.now().add(3 * time.second), true, tok, KeepaliveTuning{}, DialPolicy{
			check_ssrf: false
		})!
	elapsed_ms := (time.now() - t0).milliseconds()
	conn.close() or {}
	assert elapsed_ms < 1000, 'Happy Eyeballs took too long: ${elapsed_ms}ms'

	// 3. Cancellation stops every in-flight attempt promptly.
	mut cancel_tok := new_stream_token('he-cancel')
	spawn fn [mut cancel_tok] () {
		time.sleep(60 * time.millisecond)
		cancel_tok.cancel()
	}()
	tc0 := time.now()
	mut was_cancelled := false
	_ = dial_addrs_happy_eyeballs([blackhole], 'blackhole.example',
		time.now().add(5 * time.second), true, cancel_tok, KeepaliveTuning{}, DialPolicy{
			check_ssrf: false
		}) or {
		was_cancelled = err.msg().contains('cancelled') || err.msg().contains('connect failed')
		&net.TcpConn{}
	}
	assert was_cancelled
	assert (time.now() - tc0).milliseconds() < 1000

	// 4. SSRF private-address policy applies to every candidate address.
	priv_addr := net.resolve_ipaddrs('169.254.169.254:80', .ip, .tcp)![0]
	pub_addr := net.resolve_ipaddrs('93.184.216.34:80', .ip, .tcp)![0]
	mut ssrf_denied := false
	_ = dial_addrs_happy_eyeballs([pub_addr, priv_addr], 'mixed.example',
		time.now().add(1 * time.second), true, tok, KeepaliveTuning{}, DialPolicy{
			check_ssrf:       true
			explicit_allowed: false
		}) or {
		ssrf_denied = err.msg().contains('ssrf')
		&net.TcpConn{}
	}
	assert ssrf_denied, 'private candidate address must be rejected by SSRF dial policy'

	// 5. DNS resolution respects connect deadline / pre-expired deadline.
	mut dns_timed_out := false
	_ = resolve_addrs_with_deadline('example.com:80', time.now().add(-10 * time.millisecond),
		true, tok) or {
		dns_timed_out = err.msg().contains('timed out')
		[]net.Addr{}
	}
	assert dns_timed_out
}

fn test_issue_250_chunked_tls_upload_early_413_and_non_idempotent() ! {
	// 1. Plain TCP early 413 response before full body is read reaches caller with status, headers, body.
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ln.close() or {} }
	port := ln.addr()!.port()!
	post_hits := chan int{cap: 4}
	spawn fn (mut l net.TcpListener, hits chan int) {
		mut count := 0
		for _ in 0 .. 2 {
			mut c := l.accept() or { return }
			c.set_read_timeout(2 * time.second)
			mut hdr := []u8{len: 512}
			n := c.read(mut hdr) or { 0 }
			if n <= 0 {
				c.close() or {}
				continue
			}
			first := hdr[..n].bytestr().all_before('\r\n')
			if first.contains('/early-413') {
				// Reply 413 immediately without waiting for the entire large body,
				// draining briefly until client closes (RFC 7230 §6.6 lingering close)
				// so Winsock does not emit a TCP RST that discards the 413 in flight.
				c.write_string('HTTP/1.1 413 Payload Too Large\r\nX-Limit: 1024\r\nContent-Length: 16\r\nConnection: close\r\n\r\nbody too massive') or {}
				c.set_read_timeout(150 * time.millisecond)
				linger_end := time.now().add(200 * time.millisecond)
				mut drain := []u8{len: 16384}
				for time.now() < linger_end {
					dn := c.read(mut drain) or { break }
					if dn <= 0 {
						break
					}
				}
				c.close() or {}
			} else if first.contains('/post-once') {
				count++
				hits <- count
				// First request succeeds with keep-alive, then on 2nd request close mid-upload.
				if count == 1 {
					c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nok') or {}
					// Wait for 2nd POST on pooled socket and drop immediately after reading header bytes.
					mut hdr2 := []u8{len: 256}
					n2 := c.read(mut hdr2) or { 0 }
					if n2 > 0 {
						count++
						hits <- count
					}
					c.close() or {}
				} else {
					c.close() or {}
				}
			}
		}
	}(mut ln, post_hits)

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
		timeout_ms:    5000
	}
	big_body := 'X'.repeat(512 * 1024)
	r413 := client.request(RequestOptions{
		method: .post
		url:    'http://127.0.0.1:${port}/early-413'
		body:   big_body
	})!
	assert r413.status_code == 413
	assert r413.headers['x-limit'] == '1024'
	assert r413.body == 'body too massive'

	// Non-idempotent POST that fails after sending bytes on a pooled connection is NEVER resent.
	ok1 := client.request(RequestOptions{
		method: .post
		url:    'http://127.0.0.1:${port}/post-once'
		body:   'first'
	})!
	assert ok1.status_code == 200
	hit1 := <-post_hits
	assert hit1 == 1

	mut post2_failed := false
	client.request(RequestOptions{
		method: .post
		url:    'http://127.0.0.1:${port}/post-once'
		body:   big_body
	}) or {
		post2_failed = true
		HttpResponse{}
	}
	assert post2_failed
	// Wait briefly to confirm no 3rd hit (no resend!).
	hit2 := <-post_hits
	assert hit2 == 2
	mut resent := false
	select {
		_ := <-post_hits {
			resent = true
		}
		100 * time.millisecond {
		}
	}
	assert !resent, 'non-idempotent POST must never be resent after partial send'

	// 2. Slow steady TLS upload (> per-chunk inactivity timeout) succeeds; stalled TLS upload times out;
	//    and TLS early 413 reaches caller with status, headers, and body.
	$if !use_openssl ? {
		cert_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.crt')
		key_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.key')
		if os.is_file(cert_path) && os.is_file(key_path) {
			mut p_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
			tls_port := p_ln.addr()!.port()!
			p_ln.close() or {}
			mut tls_ln := ssl.new_ssl_listener('127.0.0.1:${tls_port}', ssl.SSLConnectConfig{
				cert:          cert_path
				cert_key:      key_path
				read_timeout:  5 * time.second
				write_timeout: 5 * time.second
			})!
			defer { tls_ln.shutdown() or {} }

			spawn fn (mut l ssl.SSLListener) {
				mut served := 0
				for served < 3 {
					mut c := l.accept_with_timeouts(5 * time.second, 5 * time.second) or {
						if err.code() == -74 {
							continue
						}
						return
					}
					served++
					c.set_read_timeout(5 * time.second)
					mut req_buf := []u8{len: 16384}
					n := c.read(mut req_buf) or {
						c.shutdown() or {}
						continue
					}
					head := req_buf[..n].bytestr()
					first := head.all_before('\r\n')
					if first.contains('/tls-early-413') {
						c.write_string('HTTP/1.1 413 Payload Too Large\r\nX-Reason: quota\r\nContent-Length: 9\r\nConnection: close\r\n\r\ntoo-large') or {}
						unsafe { C.vulpi_http_tls_close_notify(voidptr(&c.ssl)) }
						c.set_read_timeout(150 * time.millisecond)
						linger_end := time.now().add(400 * time.millisecond)
						mut drain := []u8{len: 16384}
						for time.now() < linger_end {
							dn := c.read(mut drain) or { break }
							if dn <= 0 {
								break
							}
						}
						c.shutdown() or {}
					} else if first.contains('/tls-slow-upload') {
						// Pace the first 3 MiB across ~700ms using wall-clock target time so total
						// upload exceeds idle_timeout_ms (600ms) across Linux, macOS, and Windows
						// regardless of OS sleep timer quantum, then drain the remaining 3 MiB at
						// full speed so the response arrives well before the read idle timeout.
						t_srv0 := time.now()
						mut total_got := 0
						if hdr_end := head.index('\r\n\r\n') {
							total_got = n - (hdr_end + 4)
						}
						mut want := 6 * 1024 * 1024
						pace_bytes := 3 * 1024 * 1024
						mut tmp := []u8{len: 65536}
						for total_got < want {
							rn := c.read(mut tmp) or { break }
							if rn <= 0 {
								break
							}
							total_got += rn
							if total_got < pace_bytes {
								target_ms := (i64(total_got) * 700) / i64(pace_bytes)
								elapsed_ms := (time.now() - t_srv0).milliseconds()
								if target_ms > elapsed_ms + 20 {
									time.sleep(20 * time.millisecond)
								}
							}
						}
						resp_body := 'got=${total_got}'
						c.write_string('HTTP/1.1 200 OK\r\nContent-Length: ${resp_body.len}\r\nConnection: close\r\n\r\n${resp_body}') or {}
						unsafe { C.vulpi_http_tls_close_notify(voidptr(&c.ssl)) }
						c.shutdown() or {}
					} else if first.contains('/tls-stall-upload') {
						// Stop reading completely so client write stalls and times out.
						time.sleep(2 * time.second)
						c.shutdown() or {}
					}
				}
			}(mut tls_ln)

			tls_client := HttpClient{
				allowed_hosts:            ['127.0.0.1']
				insecure_skip_tls_verify: true
				disable_keep_alive:       true
			}
			// 2a) TLS early 413
			tls_413 := tls_client.request(RequestOptions{
				method: .post
				url:    'https://127.0.0.1:${tls_port}/tls-early-413'
				body:   big_body
			})!
			assert tls_413.status_code == 413
			assert tls_413.headers['x-reason'] == 'quota'
			assert tls_413.body == 'too-large'

			// 2b) Slow steady TLS upload with total_timeout_ms = no_timeout_ms and idle_timeout_ms = 600ms.
			//     Total upload duration exceeds 600ms, yet succeeds because each 64 KiB chunk renews inactivity timeout.
			slow_payload := 'S'.repeat(6 * 1024 * 1024)
			t_slow0 := time.now()
			slow_resp := tls_client.request(RequestOptions{
				method:           .post
				url:              'https://127.0.0.1:${tls_port}/tls-slow-upload'
				body:             slow_payload
				total_timeout_ms: no_timeout_ms
				idle_timeout_ms:  600
			})!
			assert slow_resp.status_code == 200
			assert slow_resp.body == 'got=6291456'
			assert (time.now() - t_slow0).milliseconds() >= 600

			// 2c) Stalled TLS upload (server stops reading) times out cleanly.
			mut stalled_err := false
			huge_stall := 'Z'.repeat(8 * 1024 * 1024)
			tls_client.request(RequestOptions{
				method:           .post
				url:              'https://127.0.0.1:${tls_port}/tls-stall-upload'
				body:             huge_stall
				total_timeout_ms: no_timeout_ms
				idle_timeout_ms:  150
			}) or {
				if err is HttpError {
					stalled_err = err.os_error.contains('timed out') || err.kind == .timeout
				}
				HttpResponse{}
			}
			assert stalled_err, 'stalled TLS upload should time out'
		}
	}
}

fn test_issue_251_cancellation_tombstones_fd_safety_and_download() ! {
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ln.close() or {} }
	port := ln.addr()!.port()!
	accepted_ch := chan string{cap: 8}
	spawn fn (mut l net.TcpListener, acc chan string) {
		for {
			mut c := l.accept() or { return }
			mut buf := []u8{len: 2048}
			n := c.read(mut buf) or {
				c.close() or {}
				continue
			}
			first := if n > 0 { buf[..n].bytestr().all_before('\r\n') } else { '' }
			acc <- first
			if first.contains('/slow-dl') {
				c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 1048576\r\nContent-Type: application/octet-stream\r\n\r\n') or {}
				chunk := 'D'.repeat(4096)
				for _ in 0 .. 256 {
					c.write_string(chunk) or { break }
					time.sleep(30 * time.millisecond)
				}
			} else if first.contains('/refused-403') {
				body := '{"error":"forbidden","detail":"token expired"}'
				c.write_string('HTTP/1.1 403 Forbidden\r\nX-Deny-Reason: expired\r\nContent-Type: application/json\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}') or {}
			} else {
				c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok') or {}
			}
			c.close() or {}
		}
	}(mut ln, accepted_ch)

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
		timeout_ms:    5000
	}

	// 1. Cancel BEFORE registration prevents ANY bytes from being sent to server.
	mut mgr := new_stream_manager()
	assert !mgr.cancel('pre-cancel-stream')
	assert mgr.cancel_tombstone_count() == 1
	mut rec := &StreamEventRecorder{}
	mut pre_err := false
	client.stream(mut mgr, 'pre-cancel-stream', RequestOptions{
		url: 'http://127.0.0.1:${port}/never-sent'
	}, fn [mut rec] (ev HttpStreamEvent) {
		rec.push(ev)
	}) or { pre_err = true }
	assert pre_err
	assert mgr.cancel_tombstone_count() == 0
	evs := rec.snapshot()
	assert evs.len == 1 && evs[0].kind == .error && evs[0].code == 'cancelled'
	// Confirm server received zero connections.
	mut server_saw_pre := false
	select {
		_ := <-accepted_ch {
			server_saw_pre = true
		}
		60 * time.millisecond {
		}
	}
	assert !server_saw_pre, 'cancelled-before-registration stream sent bytes to server!'

	// 2. Stress test: concurrent cancel() + clear_active_fd() + socket close never shuts down an unrelated socket.
	mut bystander_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { bystander_ln.close() or {} }
	b_port := bystander_ln.addr()!.port()!
	spawn fn (mut l net.TcpListener) {
		for _ in 0 .. 40 {
			mut c := l.accept() or { return }
			mut b := []u8{len: 16}
			n := c.read(mut b) or { 0 }
			if n > 0 {
				c.write(b[..n]) or {}
			}
			c.close() or {}
		}
	}(mut bystander_ln)
	for _ in 0 .. 40 {
		mut s := net.new_tcp_socket(.ip)!
		mut tok := new_stream_token('stress')
		tok.set_active_fd(s.handle)
		done_c := chan bool{cap: 1}
		spawn fn [mut tok, done_c] () {
			tok.cancel()
			done_c <- true
		}()
		tok.clear_active_fd()
		net.close(s.handle) or {}
		// Immediately open an unrelated connection (may reuse the exact same fd number!).
		mut unrelated := net.dial_tcp('127.0.0.1:${b_port}')!
		_ = <-done_c
		unrelated.write_string('ping')!
		mut resp := []u8{len: 4}
		rn := unrelated.read(mut resp)!
		assert rn == 4 && resp.bytestr() == 'ping', 'unrelated socket was shut down by StreamToken.cancel!'
		unrelated.close() or {}
	}

	// 3. Download can be cancelled mid-transfer via stream_manager + download_id, and temp file is removed.
	root := os.join_path(os.temp_dir(), 'vulpi_http_251_dl_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!

	spawn fn [mut mgr] () {
		time.sleep(80 * time.millisecond)
		mgr.cancel('dl-cancel-1')
	}()
	mut dl_cancelled := false
	client.download(DownloadOptions{
		url:            'http://127.0.0.1:${port}/slow-dl'
		stream_manager: mgr
		download_id:    'dl-cancel-1'
	}, scoped, 'cancelled.bin', none) or {
		if err is HttpError {
			dl_cancelled = err.kind == .cancelled || err.msg().contains('cancelled')
		}
		DownloadResult{}
	}
	assert dl_cancelled
	assert !scoped.exists('cancelled.bin')
	for entry in os.ls(root) or { []string{} } {
		assert !entry.starts_with('.vulpi.dl.'), 'temp file leaked after cancelled download: ${entry}'
	}

	// 4. Refused download (non-2xx) exposes status, headers, and body prefix to caller.
	mut got_refused := false
	client.download(DownloadOptions{
		url: 'http://127.0.0.1:${port}/refused-403'
	}, scoped, 'refused.bin', none) or {
		if err is HttpError {
			got_refused = err.status_code == 403 && err.response_headers['x-deny-reason'] == 'expired'
				&& err.response_body.contains('token expired')
		}
		DownloadResult{}
	}
	assert got_refused, 'refused download must expose status, headers, and body in HttpError'
	assert !scoped.exists('refused.bin')
}

fn test_issue_252_proxy_without_scheme_and_credential_free_errors() ! {
	// 1. Direct parse_proxy_url accepts host:port, [::1]:8080, and user:pass@host:port without scheme.
	ep1 := parse_proxy_url('proxy.example:8080')!
	assert ep1.scheme == 'http' && ep1.host == 'proxy.example' && ep1.port == 8080

	ep2 := parse_proxy_url('[::1]:8080')!
	assert ep2.scheme == 'http' && ep2.host == '::1' && ep2.port == 8080

	ep3 := parse_proxy_url('alice:s3cr3t@proxy.example:8080')!
	assert ep3.scheme == 'http' && ep3.host == 'proxy.example' && ep3.port == 8080
	assert ep3.username == 'alice' && secret.reveal(ep3.password) == 's3cr3t'

	// 2. Works from HTTP_PROXY, HTTPS_PROXY, ALL_PROXY in both upper and lower case.
	env_vars := ['HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy']
	mut saved := map[string]string{}
	for name in env_vars {
		saved[name] = os.getenv(name)
		os.unsetenv(name)
	}
	defer {
		for name, val in saved {
			if val == '' {
				os.unsetenv(name)
			} else {
				os.setenv(name, val, true)
			}
		}
	}

	c := HttpClient{
		allowed_hosts:         ['target.example']
		allow_private_network: true
		allow_private_proxy:   true
		use_system_proxy:      true
	}
	https_tgt := parse_http_url('https://target.example/', false)!
	http_tgt := parse_http_url('http://target.example/', false)!

	for case_pair in [
		['HTTPS_PROXY', 'proxy.example:8080', 'https'],
		['https_proxy', '[::1]:8080', 'https'],
		['HTTP_PROXY', 'u1:p1@proxy.example:8080', 'http'],
		['http_proxy', 'proxy.example:8080', 'http'],
		['ALL_PROXY', '[::1]:8080', 'https'],
		['all_proxy', 'u2:p2@proxy.example:8080', 'http'],
	] {
		for name in env_vars {
			os.unsetenv(name)
		}
		os.setenv(case_pair[0], case_pair[1], true)
		tgt := if case_pair[2] == 'https' { https_tgt } else { http_tgt }
		ep := resolve_proxy_for_url(c, tgt, '')!
		assert ep.enabled && ep.scheme == 'http' && ep.port == 8080
	}

	// 3. Error text NEVER contains proxy credentials.
	for bad in [
		'ftp://secretuser:superpass123@proxy.example:21',
		'secretuser:superpass123@proxy.example:99999',
		'http://secretuser:superpass123@bad:host:extra',
		'secretuser:superpass123@',
	] {
		mut err_txt := ''
		parse_proxy_url(bad) or { err_txt = err.msg() }
		assert err_txt != ''
		assert !err_txt.contains('secretuser'), 'proxy error leaked username: ${err_txt}'
		assert !err_txt.contains('superpass123'), 'proxy error leaked password: ${err_txt}'
	}
}

fn test_issue_253_redirect_order_percent_encoding_stream_events_and_tls_msg() ! {
	// 1. Relative redirect preserves percent-encoding (%2F, %20) verbatim.
	r_enc1 := resolve_redirect_url('https://example.com/api/v1/item', 'files/a%2Fb')!
	assert r_enc1 == 'https://example.com/api/v1/files/a%2Fb'
	r_enc2 := resolve_redirect_url('https://example.com/api/v1/item', '../files/hello%20world%2F1?k=a%2Fb')!
	assert r_enc2 == 'https://example.com/api/files/hello%20world%2F1?k=a%2Fb'

	// 2. format_tls_error parses ret: -9984 even when wrapper err.code() is non-zero (e.g. 11).
	wrapped := error_with_code('net.mbedtls SSLConn.connect, mbedtls_ssl_handshake failed 2; ret: -9984',
		11)
	assert format_tls_error(wrapped).contains('TLS certificate verification failed: untrusted')

	// 3. Loopback tests: .headers strictly precedes .chunk for 3xx without Location and .manual,
	//    and encoded redirect target reaches server unchanged.
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ln.close() or {} }
	port := ln.addr()!.port()!
	seen_target := chan string{cap: 4}
	spawn fn (mut l net.TcpListener, targets chan string) {
		for _ in 0 .. 4 {
			mut c := l.accept() or { return }
			mut buf := []u8{len: 2048}
			n := c.read(mut buf) or {
				c.close() or {}
				continue
			}
			first := if n > 0 { buf[..n].bytestr().all_before('\r\n') } else { '' }
			req_path := first.all_after(' ').all_before(' ')
			if req_path == '/302-noloc' {
				c.write_string('HTTP/1.1 302 Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nbody-302!') or {}
			} else if req_path == '/302-manual' {
				c.write_string('HTTP/1.1 302 Found\r\nLocation: /elsewhere\r\nContent-Length: 10\r\nConnection: close\r\n\r\nmanual-302') or {}
			} else if req_path == '/redir/start' {
				c.write_string('HTTP/1.1 302 Found\r\nLocation: files/a%2Fb%20c\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
			} else {
				targets <- req_path
				c.write_string('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok') or {}
			}
			c.close() or {}
		}
	}(mut ln, seen_target)

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
		timeout_ms:    5000
	}
	mut mgr := new_stream_manager()

	// 3a) 3xx without Location under .follow: .headers MUST precede .chunk and end with single .done.
	mut rec_noloc := &StreamEventRecorder{}
	client.stream(mut mgr, 's-noloc', RequestOptions{
		url:             'http://127.0.0.1:${port}/302-noloc'
		redirect_policy: .follow
	}, fn [mut rec_noloc] (ev HttpStreamEvent) {
		rec_noloc.push(ev)
	})!
	evs_nl := rec_noloc.snapshot()
	assert evs_nl.len >= 3
	assert evs_nl[0].kind == .headers && evs_nl[0].status_code == 302
	assert evs_nl[1].kind == .chunk && evs_nl[1].chunk.bytestr() == 'body-302!'
	assert evs_nl[evs_nl.len - 1].kind == .done
	assert evs_nl.filter(it.kind == .headers).len == 1
	assert evs_nl.filter(it.kind == .done || it.kind == .error).len == 1

	// 3b) 3xx under .manual: .headers MUST precede .chunk and end with single .done.
	mut rec_man := &StreamEventRecorder{}
	client.stream(mut mgr, 's-man', RequestOptions{
		url:             'http://127.0.0.1:${port}/302-manual'
		redirect_policy: .manual
	}, fn [mut rec_man] (ev HttpStreamEvent) {
		rec_man.push(ev)
	})!
	evs_m := rec_man.snapshot()
	assert evs_m.len >= 3
	assert evs_m[0].kind == .headers && evs_m[0].status_code == 302
	assert evs_m[1].kind == .chunk && evs_m[1].chunk.bytestr() == 'manual-302'
	assert evs_m[evs_m.len - 1].kind == .done
	assert evs_m.filter(it.kind == .headers).len == 1
	assert evs_m.filter(it.kind == .done || it.kind == .error).len == 1

	// 3c) Relative encoded redirect target arrives at server with %2F and %20 intact.
	r_rel := client.request(RequestOptions{
		url:             'http://127.0.0.1:${port}/redir/start'
		redirect_policy: .follow
	})!
	assert r_rel.status_code == 200
	rel_target := <-seen_target
	assert rel_target == '/redir/files/a%2Fb%20c'

	// 4. Every invalid stream() call yields EXACTLY ONE .error event.
	bad_cases := [
		RequestOptions{ url: 'not-a-valid-url' },
		RequestOptions{
			url:     'http://127.0.0.1:${port}/ok'
			headers: {
				'Bad Header': 'val'
			}
		},
		RequestOptions{
			url:         'http://127.0.0.1:${port}/ok'
			raw_headers: [['X-Ok', 'bad\r\nval']!]
		},
		RequestOptions{
			url:           'http://127.0.0.1:${port}/ok'
			method:        .custom
			custom_method: ''
		},
	]
	for idx, bad_opt in bad_cases {
		mut bad_rec := &StreamEventRecorder{}
		mut failed := false
		client.stream(mut mgr, 'bad-stream-${idx}', bad_opt, fn [mut bad_rec] (ev HttpStreamEvent) {
			bad_rec.push(ev)
		}) or { failed = true }
		assert failed
		bevs := bad_rec.snapshot()
		assert bevs.len == 1 && bevs[0].kind == .error, 'bad stream case ${idx} emitted ${bevs.len} events instead of 1 .error'
	}

	// 5. Real self-signed TLS server produces the friendly untrusted certificate message.
	$if !use_openssl ? {
		cert_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.crt')
		key_path := os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.key')
		if os.is_file(cert_path) && os.is_file(key_path) {
			mut p_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
			self_port := p_ln.addr()!.port()!
			p_ln.close() or {}
			mut self_ln := ssl.new_ssl_listener('127.0.0.1:${self_port}', ssl.SSLConnectConfig{
				cert:     cert_path
				cert_key: key_path
			})!
			defer { self_ln.shutdown() or {} }
			spawn fn (mut l ssl.SSLListener) {
				for _ in 0 .. 4 {
					mut c := l.accept_with_timeouts(5 * time.second, 5 * time.second) or {
						if err.code() == -74 {
							continue
						}
						return
					}
					c.shutdown() or {}
					return
				}
			}(mut self_ln)

			strict_tls := HttpClient{
				allowed_hosts:            ['127.0.0.1']
				insecure_skip_tls_verify: false
				timeout_ms:               3000
			}
			mut cert_err_msg := ''
			strict_tls.request(RequestOptions{
				url: 'https://127.0.0.1:${self_port}/'
			}) or {
				cert_err_msg = err.msg()
				HttpResponse{}
			}
			assert cert_err_msg.contains('TLS certificate verification failed: untrusted'), 'expected friendly TLS cert message, got: ${cert_err_msg}'
		}
	}
}
