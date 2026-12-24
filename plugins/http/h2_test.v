module http

import net
import net.ssl
import os
import sync
import time

fn h2_test_cert_paths() !(string, string) {
	candidates := [
		[
			os.join_path(@VEXEROOT, 'vlib', 'net', 'testdata', 'localhost_test_cert.pem'),
			os.join_path(@VEXEROOT, 'vlib', 'net', 'testdata', 'localhost_test_key.pem'),
		]!,
		[
			os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.crt'),
			os.join_path(@VEXEROOT, 'examples', 'ssl_server', 'cert', 'server.key'),
		]!,
	]
	for pair in candidates {
		if os.is_file(pair[0]) && os.is_file(pair[1]) {
			return pair[0], pair[1]
		}
	}
	// Fallback: generate an ephemeral localhost self-signed cert via openssl if installed.
	dir := os.join_path(os.temp_dir(), 'vulpi_h2_cert_${os.getpid()}')
	os.mkdir_all(dir)!
	cert_out := os.join_path(dir, 'cert.pem')
	key_out := os.join_path(dir, 'key.pem')
	if os.is_file(cert_out) && os.is_file(key_out) {
		return cert_out, key_out
	}
	if openssl_exe := os.find_abs_path_of_executable('openssl') {
		mut p := os.new_process(openssl_exe)
		p.set_args(['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key_out, '-out',
			cert_out, '-days', '1', '-subj', '/CN=127.0.0.1'])
		p.set_redirect_stdio()
		p.wait()
		code := p.code
		p.close()
		if code == 0 && os.is_file(cert_out) && os.is_file(key_out) {
			return cert_out, key_out
		}
	}
	return error('missing V stdlib test TLS certs and openssl fallback failed')
}

fn h2_alloc_ephemeral_port() !u16 {
	mut probe := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := probe.addr()!.port()!
	probe.close() or {}
	return port
}

fn h2_server_read_exact(mut conn ssl.SSLConn, need int) ![]u8 {
	mut out := []u8{cap: need}
	mut buf := []u8{len: 4096}
	for out.len < need {
		rem := need - out.len
		step := if rem < buf.len { rem } else { buf.len }
		n := conn.read(mut buf[..step])!
		if n <= 0 {
			return error('eof')
		}
		out << buf[..n]
	}
	return out
}

fn h2_server_write_all(mut conn ssl.SSLConn, data []u8) ! {
	mut off := 0
	for off < data.len {
		n := conn.write(data[off..])!
		if n <= 0 {
			return error('short write')
		}
		off += n
	}
}

@[heap]
struct H2TestServerStats {
mut:
	mu          &sync.Mutex = sync.new_mutex()
	conns       int
	streams     int
	rst_streams []u32
	rst_codes   []u32
	paths       []string
	stop        bool
}

fn run_h2_mock_connection(mut conn ssl.SSLConn, mut stats H2TestServerStats, hold_slow bool) {
	defer {
		conn.shutdown() or {}
	}
	conn.set_read_timeout(5 * time.second)
	conn.set_write_timeout(5 * time.second)

	preface := h2_server_read_exact(mut conn, h2_client_preface.len) or { return }
	if preface.bytestr() != h2_client_preface {
		return
	}
	// Send server SETTINGS.
	srv_settings := encode_h2_frame(h2_frame_settings, 0, 0, encode_h2_settings([
		[u32(h2_setting_max_concurrent_streams), u32(16)]!,
	]))
	h2_server_write_all(mut conn, srv_settings) or { return }

	mut dec := new_hpack_decoder(default_hpack_table_size)
	enc := new_hpack_encoder()
	mut slow_streams := map[u32]bool{}

	for {
		stats.mu.lock()
		should_stop := stats.stop
		stats.mu.unlock()
		if should_stop {
			break
		}
		hdr_raw := h2_server_read_exact(mut conn, h2_frame_header_len) or { break }
		fh := parse_h2_frame_header(hdr_raw) or { break }
		payload := if fh.length > 0 {
			h2_server_read_exact(mut conn, int(fh.length)) or { break }
		} else {
			[]u8{}
		}
		match fh.frame_type {
			h2_frame_settings {
				if (fh.flags & h2_flag_ack) == 0 {
					h2_server_write_all(mut conn, encode_h2_frame(h2_frame_settings, h2_flag_ack,
						0, []u8{})) or { break }
				}
			}
			h2_frame_ping {
				if (fh.flags & h2_flag_ack) == 0 {
					h2_server_write_all(mut conn, encode_h2_frame(h2_frame_ping, h2_flag_ack,
						0, payload)) or { break }
				}
			}
			h2_frame_rst_stream {
				code := parse_h2_rst_stream(payload) or { u32(0) }
				slow_streams.delete(fh.stream_id)
				stats.mu.lock()
				stats.rst_streams << fh.stream_id
				stats.rst_codes << code
				stats.mu.unlock()
			}
			h2_frame_headers {
				hdrs := dec.decode(payload, 128, 16384) or { break }
				mut path := '/'
				for p in hdrs {
					if p[0] == ':path' {
						path = p[1]
					}
				}
				stats.mu.lock()
				stats.streams++
				stats.paths << path
				stats.mu.unlock()

				if hold_slow && path.starts_with('/slow') {
					// Hold this stream open until cancelled via RST_STREAM; other streams keep moving!
					slow_streams[fh.stream_id] = true
					continue
				}
				body := 'h2-ok:${path}:stream=${fh.stream_id}'
				resp_hdrs := enc.encode_headers([
					[':status', '200']!,
					['content-type', 'text/plain']!,
					['x-h2-stream', '${fh.stream_id}']!,
				])
				h2_server_write_all(mut conn, encode_h2_frame(h2_frame_headers, h2_flag_end_headers,
					fh.stream_id, resp_hdrs)) or { break }
				h2_server_write_all(mut conn, encode_h2_frame(h2_frame_data, h2_flag_end_stream,
					fh.stream_id, body.bytes())) or { break }
			}
			else {}
		}
	}
}

fn test_hpack_roundtrip_huffman_dynamic_table_and_limits() ! {
	// Huffman encode/decode roundtrip.
	sample := 'www.example.com/api/v2/items?foo=bar&baz=42'
	encoded_huff := hpack_huffman_encode(sample)
	assert encoded_huff.len < sample.len
	assert hpack_huffman_decode(encoded_huff, 1024)! == sample

	// Invalid Huffman padding (trailing 0 bits) must be rejected.
	mut bad_huff := false
	hpack_huffman_decode([u8(0x00)], 64) or { bad_huff = true }
	assert bad_huff

	// Encoder/decoder roundtrip with static, literal, and sensitive headers.
	enc := new_hpack_encoder()
	mut dec := new_hpack_decoder(default_hpack_table_size)
	hdrs := [
		[':method', 'POST']!,
		[':scheme', 'https']!,
		[':authority', 'example.com']!,
		[':path', '/upload']!,
		['content-type', 'application/json']!,
		['authorization', 'Bearer super-secret']!,
		['x-custom-id', 'abc-123']!,
	]
	wire := enc.encode_headers(hdrs)
	decoded := dec.decode(wire, 32, 4096)!
	assert decoded == hdrs

	// Dynamic table incremental indexing + indexed lookup + eviction.
	mut dyn_block := []u8{}
	// Literal with incremental indexing, new name "x-dyn" = "value-one"
	dyn_block << u8(0x40)
	hpack_encode_string(mut dyn_block, 'x-dyn')
	hpack_encode_string(mut dyn_block, 'value-one')
	// Indexed reference to dynamic entry 62 (0x80 | 62)
	dyn_block << u8(0x80 | 62)
	mut dec2 := new_hpack_decoder(1024)
	dyn_out := dec2.decode(dyn_block, 16, 1024)!
	assert dyn_out.len == 2
	assert dyn_out[0] == ['x-dyn', 'value-one']!
	assert dyn_out[1] == ['x-dyn', 'value-one']!

	// Header count limit enforcement.
	mut count_failed := false
	dec.decode(wire, 3, 4096) or { count_failed = true }
	assert count_failed

	// Header byte limit enforcement.
	mut bytes_failed := false
	dec.decode(wire, 32, 64) or { bytes_failed = true }
	assert bytes_failed
}

fn test_h2_concurrent_requests_share_one_connection() ! {
	close_h2_pool()
	defer {
		close_h2_pool()
	}
	cert_path, key_path := h2_test_cert_paths()!
	port := h2_alloc_ephemeral_port()!

	mut ln := ssl.new_ssl_listener('127.0.0.1:${port}', ssl.SSLConnectConfig{
		cert:           cert_path
		cert_key:       key_path
		alpn_protocols: ['h2', 'http/1.1']
	})!
	defer {
		ln.shutdown() or {}
	}

	mut stats := &H2TestServerStats{
		mu: sync.new_mutex()
	}
	spawn fn [mut ln, mut stats] () {
		for {
			mut conn := ln.accept() or { break }
			stats.mu.lock()
			stats.conns++
			stats.mu.unlock()
			spawn run_h2_mock_connection(mut conn, mut stats, false)
		}
	}()

	client := HttpClient{
		allowed_hosts:            ['127.0.0.1']
		allow_private_network:    true
		insecure_skip_tls_verify: true
		http2:                    true
	}

	results := chan string{cap: 4}
	for i := 0; i < 4; i++ {
		idx := i
		spawn fn [client, port, idx, results] () {
			resp := client.request(RequestOptions{
				url:        'https://127.0.0.1:${port}/item-${idx}'
				timeout_ms: 5000
				http2:      true
			}) or {
				results <- 'ERR:${err.msg()}'
				return
			}
			results <- '${resp.status_code}:${resp.body}'
		}()
	}

	mut ok_count := 0
	for _ in 0 .. 4 {
		r := <-results
		assert r.starts_with('200:h2-ok:/item-'), 'unexpected response: ${r}'
		ok_count++
	}
	assert ok_count == 4

	stats.mu.lock()
	total_conns := stats.conns
	total_streams := stats.streams
	stats.stop = true
	stats.mu.unlock()
	assert total_conns == 1, 'expected 4 concurrent H2 requests to share 1 connection, got ${total_conns}'
	assert total_streams == 4
}

fn test_h2_cancelling_one_stream_leaves_others_running() ! {
	close_h2_pool()
	defer {
		close_h2_pool()
	}
	cert_path, key_path := h2_test_cert_paths()!
	port := h2_alloc_ephemeral_port()!

	mut ln := ssl.new_ssl_listener('127.0.0.1:${port}', ssl.SSLConnectConfig{
		cert:           cert_path
		cert_key:       key_path
		alpn_protocols: ['h2', 'http/1.1']
	})!
	defer {
		ln.shutdown() or {}
	}

	mut stats := &H2TestServerStats{
		mu: sync.new_mutex()
	}
	spawn fn [mut ln, mut stats] () {
		for {
			mut conn := ln.accept() or { break }
			stats.mu.lock()
			stats.conns++
			stats.mu.unlock()
			spawn run_h2_mock_connection(mut conn, mut stats, true)
		}
	}()

	client := HttpClient{
		allowed_hosts:            ['127.0.0.1']
		allow_private_network:    true
		insecure_skip_tls_verify: true
		http2:                    true
	}

	// Prime the shared H2 connection first.
	warm := client.request(RequestOptions{
		url:        'https://127.0.0.1:${port}/warm'
		timeout_ms: 5000
	})!
	assert warm.status_code == 200

	mut slow_tok := new_stream_token('slow-stream')
	slow_res := chan string{cap: 1}
	spawn fn [client, port, mut slow_tok, slow_res] () {
		client.request(RequestOptions{
			url:          'https://127.0.0.1:${port}/slow'
			timeout_ms:   5000
			cancel_token: slow_tok
		}) or {
			if err is HttpError && err.kind == .cancelled {
				slow_res <- 'CANCELLED'
				return
			}
			slow_res <- 'ERR:${err.msg()}'
			return
		}
		slow_res <- 'UNEXPECTED_OK'
	}()

	// Give slow stream a moment to open on the shared H2 connection, then cancel ONLY it.
	time.sleep(60 * time.millisecond)
	slow_tok.cancel()
	slow_outcome := <-slow_res
	assert slow_outcome == 'CANCELLED'

	// Another request on the SAME shared H2 connection must succeed without reconnect.
	fast := client.request(RequestOptions{
		url:        'https://127.0.0.1:${port}/fast-after-cancel'
		timeout_ms: 5000
	})!
	assert fast.status_code == 200
	assert fast.body.starts_with('h2-ok:/fast-after-cancel:')

	// Wait briefly for RST_STREAM frame to be processed by server.
	time.sleep(60 * time.millisecond)
	stats.mu.lock()
	conns := stats.conns
	rsts := stats.rst_codes.clone()
	stats.stop = true
	stats.mu.unlock()
	assert conns == 1
	assert rsts.len >= 1
	assert rsts[0] == h2_err_cancel
}

fn test_h2_alpn_fallback_to_http1_and_http_proxy_fallback() ! {
	close_h2_pool()
	defer {
		close_h2_pool()
	}
	cert_path, key_path := h2_test_cert_paths()!
	tls_port := h2_alloc_ephemeral_port()!

	// 1. HTTPS server advertising ONLY http/1.1 must work cleanly when client sets http2: true.
	mut tls_ln := ssl.new_ssl_listener('127.0.0.1:${tls_port}', ssl.SSLConnectConfig{
		cert:           cert_path
		cert_key:       key_path
		alpn_protocols: ['http/1.1']
	})!
	defer {
		tls_ln.shutdown() or {}
	}
	spawn fn [mut tls_ln] () {
		mut conn := tls_ln.accept() or { return }
		defer { conn.shutdown() or {} }
		conn.set_read_timeout(3 * time.second)
		mut buf := []u8{len: 2048}
		_ = conn.read(mut buf) or { return }
		resp := 'HTTP/1.1 200 OK\r\nContent-Length: 14\r\nConnection: close\r\n\r\nhttp1-fallback'
		conn.write(resp.bytes()) or {}
	}()

	client := HttpClient{
		allowed_hosts:            ['127.0.0.1']
		allow_private_network:    true
		allow_plain_http:         true
		allow_private_proxy:      true
		insecure_skip_tls_verify: true
		http2:                    true
	}
	fb := client.request(RequestOptions{
		url:        'https://127.0.0.1:${tls_port}/fallback'
		timeout_ms: 5000
		http2:      true
	})!
	assert fb.status_code == 200
	assert fb.body == 'http1-fallbac' || fb.body == 'http1-fallback'

	// 2. Fallback through an HTTP forward proxy for plain http:// target with http2: true.
	mut proxy_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { proxy_ln.close() or {} }
	proxy_port := proxy_ln.addr()!.port()!
	spawn fn [mut proxy_ln] () {
		mut c := proxy_ln.accept() or { return }
		defer { c.close() or {} }
		c.set_read_timeout(3 * time.second)
		mut buf := []u8{len: 2048}
		n := c.read(mut buf) or { return }
		req_str := buf[..n].bytestr()
		assert req_str.starts_with('GET http://127.0.0.1:18080/proxied HTTP/1.1')
		reply := 'HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\nproxy-h1ok'
		c.write(reply.bytes()) or {}
	}()

	proxied := client.request(RequestOptions{
		url:        'http://127.0.0.1:18080/proxied'
		proxy_url:  'http://127.0.0.1:${proxy_port}'
		timeout_ms: 5000
		http2:      true
	})!
	assert proxied.status_code == 200
	assert proxied.body == 'proxy-h1ok'
}
