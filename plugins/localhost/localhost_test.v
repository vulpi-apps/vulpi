module localhost

import net
import os

// test_rejects_non_loopback_hosts ensures 0.0.0.0 and external hosts are denied.
fn test_rejects_non_loopback_hosts() {
	for bad in ['0.0.0.0', '::', '192.168.1.50', 'example.com'] {
		validate_loopback_host(bad) or {
			assert err.msg().contains('non-loopback')
			continue
		}
		assert false, 'expected non-loopback host ${bad} to be denied'
	}
	assert validate_loopback_host('127.0.0.1')! == '127.0.0.1'
	assert validate_loopback_host('localhost')! == '127.0.0.1'
	assert validate_loopback_host('::1')! == '::1'
}

// test_path_canonicalization_and_symlink_escape verifies strict containment.
fn test_path_canonicalization_and_symlink_escape() {
	base := os.join_path(os.temp_dir(), 'vulpi_localhost_test_${os.getpid()}')
	root := os.join_path(base, 'www')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	os.mkdir_all(root)!
	os.write_file(os.join_path(root, 'index.html'), '<h1>hello</h1>')!
	os.write_file(os.join_path(root, 'app.js'), 'console.log(1);')!
	outside := os.join_path(base, 'secret.txt')
	os.write_file(outside, 'secret')!
	$if !windows {
		os.symlink(outside, os.join_path(root, 'leak.txt'))!
	}

	mut srv := new_server(ServerConfig{ root_dir: root })!
	assert srv.resolve_asset_path('/')! == os.real_path(os.join_path(root, 'index.html'))
	assert mime_type_for('app.js') == 'application/javascript; charset=utf-8'

	for bad in ['/../secret.txt', '/%2e%2e/secret.txt', '/%252e%252e/secret.txt'] {
		resp := srv.handle_http_request('GET ${bad} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')
		assert resp.status_code == 403, 'expected 403 for ${bad}, got ${resp.status_code}'
	}
	$if !windows {
		leak_resp := srv.handle_http_request('GET /leak.txt HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')
		assert leak_resp.status_code == 403
	}
}

// read_all_response reads until socket EOF.
fn read_all_response(mut conn net.TcpConn) string {
	mut out := []u8{}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		out << buf[..n]
	}
	return out.bytestr()
}

// test_ephemeral_server_assets_and_oauth_callback exercises real loopback TCP serving.
fn test_ephemeral_server_assets_and_oauth_callback() {
	root := os.join_path(os.temp_dir(), 'vulpi_localhost_live_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	os.write_file(os.join_path(root, 'index.html'), '<html>ok</html>')!

	mut srv := new_server(ServerConfig{
		root_dir:      root
		callback_path: '/oauth/cb'
	})!
	port := srv.start()!
	defer { srv.stop() or {} }
	assert port > 0
	running_now := srv.is_running()
	assert running_now
	base_url_now := srv.base_url()
	assert base_url_now.contains('127.0.0.1:${port}')

	// Fetch static index over real TCP loopback.
	mut conn1 := net.dial_tcp('127.0.0.1:${port}')!
	conn1.write_string('GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')!
	resp1 := read_all_response(mut conn1)
	conn1.close() or {}
	assert resp1.contains('200 OK')
	assert resp1.contains('X-Content-Type-Options: nosniff')
	assert resp1.contains('<html>ok</html>')

	// Deliver OAuth callback over real TCP loopback.
	mut conn2 := net.dial_tcp('127.0.0.1:${port}')!
	conn2.write_string('GET /oauth/cb?code=auth123&state=csrf999 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')!
	resp2 := read_all_response(mut conn2)
	conn2.close() or {}
	assert resp2.contains('200 OK')
	assert resp2.contains('Authentication complete')

	cb := srv.wait_for_callback(1000)!
	assert cb.path == '/oauth/cb'
	assert cb.params['code'] == 'auth123'
	assert cb.params['state'] == 'csrf999'
}

// test_token_gated_media_and_range_serving verifies WEB-8 & V-2:
// secret-token authentication, byte-range 206/416 serving, media MIME types,
// and bounded reads.
fn test_token_gated_media_and_range_serving() ! {
	root := os.join_path(os.temp_dir(), 'vulpi_localhost_media_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	media_bytes := '0123456789ABCDEF'.bytes()
	os.write_file_array(os.join_path(root, 'clip.mp4'), media_bytes)!

	mut srv := new_server(ServerConfig{
		root_dir:      root
		require_token: true
		enable_ranges: true
	})!
	tok := srv.token()
	assert tok.len >= 32
	assert mime_type_for('clip.mp4') == 'video/mp4'
	assert mime_type_for('audio.aac') == 'audio/aac'

	// Missing or invalid token must return 403 Forbidden.
	unauth := srv.handle_http_request('GET /clip.mp4 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')
	assert unauth.status_code == 403
	bad_tok := srv.handle_http_request('GET /clip.mp4?token=wrong HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')
	assert bad_tok.status_code == 403

	// Valid token via query param, header, and Bearer.
	ok_q := srv.handle_http_request('GET /clip.mp4?token=${tok} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')
	assert ok_q.status_code == 200
	assert ok_q.content_type == 'video/mp4'
	assert ok_q.headers['Accept-Ranges'] == 'bytes'
	assert ok_q.body == media_bytes

	// Range request with X-Vulpi-Token header.
	r1 := srv.handle_http_request('GET /clip.mp4 HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Vulpi-Token: ${tok}\r\nRange: bytes=4-7\r\n\r\n')
	assert r1.status_code == 206
	assert r1.headers['Content-Range'] == 'bytes 4-7/16'
	assert r1.body.bytestr() == '4567'

	// Open-ended and suffix ranges with Bearer token.
	r2 := srv.handle_http_request('GET /clip.mp4 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer ${tok}\r\nRange: bytes=12-\r\n\r\n')
	assert r2.status_code == 206
	assert r2.body.bytestr() == 'CDEF'

	r3 := srv.handle_http_request('GET /clip.mp4 HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Vulpi-Token: ${tok}\r\nRange: bytes=-3\r\n\r\n')
	assert r3.status_code == 206
	assert r3.headers['Content-Range'] == 'bytes 13-15/16'
	assert r3.body.bytestr() == 'DEF'

	// Out-of-bounds range returns 416.
	r416 := srv.handle_http_request('GET /clip.mp4 HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Vulpi-Token: ${tok}\r\nRange: bytes=99-100\r\n\r\n')
	assert r416.status_code == 416
	assert r416.headers['Content-Range'] == 'bytes */16'

	// Real TCP loopback check with asset_url() and Range header.
	port := srv.start()!
	defer { srv.stop() or {} }
	media_url := srv.asset_url('clip.mp4')
	assert media_url.contains('http://127.0.0.1:${port}/clip.mp4?token=${tok}')

	mut conn := net.dial_tcp('127.0.0.1:${port}')!
	conn.write_string('GET /clip.mp4?token=${tok} HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=0-3\r\n\r\n')!
	raw_resp := read_all_response(mut conn)
	conn.close() or {}
	assert raw_resp.contains('206 Partial Content')
	assert raw_resp.contains('Content-Range: bytes 0-3/16')
	assert raw_resp.ends_with('0123')
}
