module websocket

import encoding.binary
import net
import time
import vulpi.plugins.http

fn ws_server_read_exact(mut conn net.TcpConn, n int) ![]u8 {
	mut out := []u8{}
	mut buf := []u8{len: 4096}
	for out.len < n {
		want := if n - out.len < buf.len { n - out.len } else { buf.len }
		mut slice := []u8{len: want}
		got := conn.read(mut slice)!
		if got <= 0 {
			return error('eof')
		}
		out << slice[..got]
	}
	return out
}

fn ws_server_write_frame(mut conn net.TcpConn, opcode u8, payload []u8) ! {
	mut frame := []u8{cap: 10 + payload.len}
	frame << u8(0x80 | (opcode & 0x0f))
	if payload.len < 126 {
		frame << u8(payload.len)
	} else if payload.len <= 65535 {
		frame << u8(126)
		mut b2 := []u8{len: 2}
		binary.big_endian_put_u16(mut b2, u16(payload.len))
		frame << b2
	} else {
		frame << u8(127)
		mut b8 := []u8{len: 8}
		binary.big_endian_put_u64(mut b8, u64(payload.len))
		frame << b8
	}
	frame << payload
	conn.write(frame)!
}

fn ws_server_read_client_frame(mut conn net.TcpConn) !(u8, []u8) {
	hdr := ws_server_read_exact(mut conn, 2)!
	opcode := hdr[0] & 0x0f
	masked := (hdr[1] & 0x80) != 0
	assert masked, 'RFC 6455 requires client frames to be masked'
	mut plen := u64(hdr[1] & 0x7f)
	if plen == 126 {
		ext := ws_server_read_exact(mut conn, 2)!
		plen = u64(binary.big_endian_u16(ext))
	} else if plen == 127 {
		ext := ws_server_read_exact(mut conn, 8)!
		plen = binary.big_endian_u64(ext)
	}
	mask := ws_server_read_exact(mut conn, 4)!
	mut payload := ws_server_read_exact(mut conn, int(plen))!
	for i in 0 .. payload.len {
		payload[i] ^= mask[i & 3]
	}
	return opcode, payload
}

fn serve_one_ws_echo(mut conn net.TcpConn, expected_auth string) {
	defer { conn.close() or {} }
	conn.set_read_timeout(5 * time.second)
	mut buf := []u8{len: 4096}
	n := conn.read(mut buf) or { return }
	raw := buf[..n].bytestr()
	mut ws_key := ''
	mut auth_val := ''
	for line in raw.split('\r\n') {
		low := line.to_lower()
		if low.starts_with('sec-websocket-key:') {
			ws_key = line.all_after(':').trim_space()
		} else if low.starts_with('authorization:') {
			auth_val = line.all_after(':').trim_space()
		}
	}
	if expected_auth != '' && auth_val != expected_auth {
		conn.write_string('HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n') or {}
		return
	}
	accept := compute_accept_key(ws_key)
	conn.write_string('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\nSec-WebSocket-Protocol: vulpi.v1\r\n\r\n') or {
		return
	}

	for {
		opcode, payload := ws_server_read_client_frame(mut conn) or { break }
		match opcode {
			opcode_text {
				ws_server_write_frame(mut conn, opcode_text, payload) or { break }
			}
			opcode_binary {
				ws_server_write_frame(mut conn, opcode_binary, payload) or { break }
			}
			opcode_ping {
				ws_server_write_frame(mut conn, opcode_pong, payload) or { break }
			}
			opcode_close {
				ws_server_write_frame(mut conn, opcode_close, payload) or {}
				break
			}
			else {}
		}
	}
}

fn test_websocket_custom_headers_text_binary_ping_close_direct_and_via_http_proxy() {
	// Start echo WebSocket server on 127.0.0.1.
	mut ws_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ws_ln.close() or {} }
	ws_port := ws_ln.addr()!.port()!

	ws_worker := spawn fn (mut ln net.TcpListener) {
		for _ in 0 .. 2 {
			mut c := ln.accept() or { return }
			spawn serve_one_ws_echo(mut c, 'Bearer ws-token-42')
		}
	}(mut ws_ln)

	// 1. Direct connection with custom Authorization header + subprotocol.
	client_cfg := http.HttpClient{
		allowed_hosts: ['127.0.0.1']
	}
	mut ws := connect(client_cfg, 'ws://127.0.0.1:${ws_port}/chat', ConnectOptions{
		headers:   {
			'Authorization': 'Bearer ws-token-42'
		}
		protocols: ['vulpi.v1']
	})!
	assert ws.protocol == 'vulpi.v1'

	ws.send_text('hello native ws')!
	m1 := ws.receive(3000)!
	assert m1.kind == .text
	assert m1.text == 'hello native ws'

	bin := [u8(0x00), 0xde, 0xad, 0xbe, 0xef, 0xff]
	ws.send_binary(bin)!
	m2 := ws.receive(3000)!
	assert m2.kind == .binary
	assert m2.data == bin

	ws.ping('hb'.bytes())!
	m3 := ws.receive(3000)!
	assert m3.kind == .pong
	assert m3.data == 'hb'.bytes()

	ws.close(1000, 'bye')!

	// 2. Connection through a local HTTP CONNECT proxy!
	mut proxy_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { proxy_ln.close() or {} }
	proxy_port := proxy_ln.addr()!.port()!
	proxy_worker := spawn fn (mut pln net.TcpListener) {
		mut client_c := pln.accept() or { return }
		defer { client_c.close() or {} }
		mut buf := []u8{len: 2048}
		n := client_c.read(mut buf) or { return }
		req := buf[..n].bytestr()
		first := req.all_before('\r\n')
		parts := first.split(' ')
		if parts.len < 2 || parts[0] != 'CONNECT' {
			client_c.write_string('HTTP/1.1 405 Method Not Allowed\r\n\r\n') or {}
			return
		}
		mut upstream := net.dial_tcp(parts[1]) or {
			client_c.write_string('HTTP/1.1 502 Bad Gateway\r\n\r\n') or {}
			return
		}
		defer { upstream.close() or {} }
		client_c.write_string('HTTP/1.1 200 Connection Established\r\n\r\n') or { return }

		// Relay bidirectionally until either side closes.
		t1 := spawn fn (mut src net.TcpConn, mut dst net.TcpConn) {
			mut b := []u8{len: 4096}
			for {
				r := src.read(mut b) or { break }
				if r <= 0 {
					break
				}
				dst.write(b[..r]) or { break }
			}
		}(mut client_c, mut upstream)
		mut b2 := []u8{len: 4096}
		for {
			r := upstream.read(mut b2) or { break }
			if r <= 0 {
				break
			}
			client_c.write(b2[..r]) or { break }
		}
		t1.wait()
	}(mut proxy_ln)

	proxy_cfg := http.HttpClient{
		allowed_hosts:       ['127.0.0.1']
		allow_private_proxy: true
	}
	mut pws := connect(proxy_cfg, 'ws://127.0.0.1:${ws_port}/proxied', ConnectOptions{
		headers:   {
			'Authorization': 'Bearer ws-token-42'
		}
		proxy_url: 'http://127.0.0.1:${proxy_port}'
	})!
	pws.send_text('via-connect-proxy')!
	pm := pws.receive(3000)!
	assert pm.kind == .text
	assert pm.text == 'via-connect-proxy'
	pws.close(1000, 'done')!

	ws_worker.wait()
	proxy_worker.wait()
}

fn test_websocket_url_scope_and_private_address_policy() {
	// URL outside allowed_hosts is refused at handshake.
	restricted := http.HttpClient{
		allowed_hosts: ['api.example.com']
	}
	mut denied_scope := false
	connect(restricted, 'wss://evil.example.net/ws', ConnectOptions{}) or { denied_scope = true }
	assert denied_scope

	// Private IPv4 address refused even when allow_public_hosts is true.
	public_only := http.HttpClient{
		allow_public_hosts: true
		allow_plain_http:   true
	}
	mut denied_private := false
	connect(public_only, 'ws://169.254.169.254/latest', ConnectOptions{}) or {
		denied_private = true
	}
	assert denied_private

	// Plain ws:// to non-loopback host refused unless allow_plain_http is set.
	tls_only := http.HttpClient{
		allowed_hosts: ['echo.example.com']
	}
	mut denied_plain := false
	connect(tls_only, 'ws://echo.example.com/ws', ConnectOptions{}) or { denied_plain = true }
	assert denied_plain
}
