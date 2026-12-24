module http

import crypto.sha256
import net
import os
import sync
import time
import vulpi.plugins.fs

fn start_upload_capture_server() !(&net.TcpListener, u16) {
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := ln.addr()!.port()!
	return ln, port
}

fn read_http_upload_on_server(mut conn net.TcpConn) !(string, u64, string) {
	conn.set_read_timeout(10 * time.second)
	mut buf := []u8{len: 65536}
	mut pending := []u8{}
	mut header_end := -1
	for header_end < 0 {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		pending << buf[..n]
		for i := 0; i + 3 < pending.len; i++ {
			if pending[i] == `\r` && pending[i + 1] == `\n` && pending[i + 2] == `\r`
				&& pending[i + 3] == `\n` {
				header_end = i
				break
			}
		}
	}
	head := pending[..header_end].bytestr()
	mut cl := u64(0)
	for line in head.split('\r\n') {
		low := line.to_lower()
		if low.starts_with('content-length:') {
			cl = line.all_after(':').trim_space().u64()
		}
	}
	mut hasher := sha256.new()
	mut received := u64(0)
	body_start := pending[header_end + 4..].clone()
	if body_start.len > 0 {
		hasher.write(body_start) or {}
		received += u64(body_start.len)
	}
	for received < cl {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		rem := cl - received
		take := if u64(n) > rem { int(rem) } else { n }
		hasher.write(buf[..take]) or {}
		received += u64(take)
	}
	digest := hasher.sum([]).hex()
	resp_body := '{"bytes":${received},"sha256":"${digest}"}'
	conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${resp_body.len}\r\nConnection: close\r\n\r\n${resp_body}')!
	return head, received, digest
}

fn test_http_streaming_file_upload_with_progress_and_bounded_chunks() {
	root := os.join_path(os.temp_dir(), 'vulpi_http_upload_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	// Create a 2 MiB file to verify multi-chunk streaming with small 16 KiB chunks.
	mut payload := []u8{len: 2 * 1024 * 1024}
	for i in 0 .. payload.len {
		payload[i] = u8((i * 31 + 7) & 0xff)
	}
	expected_sha := sha256.hexhash(payload.bytestr())
	scoped := fs.new_scoped_fs(root)!
	scoped.write_bytes('big.bin', payload)!

	mut ln, port := start_upload_capture_server()!
	defer { ln.close() or {} }

	worker := spawn fn (mut l net.TcpListener) {
		mut c := l.accept() or { return }
		defer { c.close() or {} }
		_, _, _ = read_http_upload_on_server(mut c) or { return }
	}(mut ln)

	mut mu := sync.new_mutex()
	mut progress_events := []u64{}
	ev_ptr := &progress_events

	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
	}
	res := client.upload(scoped, UploadOptions{
		url:         'http://127.0.0.1:${port}/upload'
		method:      .put
		file_path:   'big.bin'
		chunk_size:  16 * 1024
		headers:     {
			'Authorization': 'Bearer upload-secret'
		}
		on_progress: fn [mut mu, ev_ptr] (sent u64, _total u64) {
			mu.lock()
			defer { mu.unlock() }
			unsafe {
				(*ev_ptr) << sent
			}
		}
	})!
	worker.wait()

	assert res.status_code == 200
	assert res.bytes_sent == u64(payload.len)
	assert res.total_bytes == u64(payload.len)
	assert res.body.contains(expected_sha)

	mu.lock()
	assert progress_events.len >= 128 // 2 MiB / 16 KiB = 128 progress callbacks
	assert progress_events.last() == u64(payload.len)
	mu.unlock()
}

fn test_http_multipart_upload_and_scope_denial() {
	root := os.join_path(os.temp_dir(), 'vulpi_http_mp_upload_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	scoped.write('doc.txt', 'hello multipart upload')!

	// Deny URL outside allowed_hosts before opening connection.
	deny_client := HttpClient{
		allowed_hosts: ['allowed.example']
	}
	mut url_denied := false
	deny_client.upload(scoped, UploadOptions{
		url:       'http://127.0.0.1:9999/upload'
		file_path: 'doc.txt'
	}) or { url_denied = true }
	assert url_denied

	// Deny path traversal outside scoped root.
	mut path_denied := false
	client := HttpClient{
		allowed_hosts: ['127.0.0.1']
	}
	client.upload(scoped, UploadOptions{
		url:       'http://127.0.0.1:9999/upload'
		file_path: '../etc/passwd'
	}) or { path_denied = true }
	assert path_denied

	// Real multipart upload.
	mut ln, port := start_upload_capture_server()!
	defer { ln.close() or {} }
	worker := spawn fn (mut l net.TcpListener) {
		mut c := l.accept() or { return }
		defer { c.close() or {} }
		_, _, _ = read_http_upload_on_server(mut c) or { return }
	}(mut ln)

	res := client.upload(scoped, UploadOptions{
		url:         'http://127.0.0.1:${port}/mp'
		method:      .post
		file_path:   'doc.txt'
		multipart:   true
		field_name:  'attachment'
		filename:    'doc.txt'
		form_fields: {
			'note': 'v0.24'
		}
	})!
	worker.wait()
	assert res.status_code == 200
	assert res.bytes_sent == u64('hello multipart upload'.len)
}
