// Module websocket provides a native RFC 6455 WebSocket client built directly
// on `vulpi.plugins.http`'s URL scope, SSRF/private-address policy, proxy
// tunnel (HTTP/HTTPS CONNECT, SOCKS5/SOCKS5h), and TLS verification (`#274`).
module websocket

import crypto.rand
import crypto.sha1
import encoding.base64
import encoding.binary
import strconv
import strings
import sync
import time
import vulpi.plugins.http

// ws_magic_guid is the RFC 6455 Sec-WebSocket-Accept handshake GUID.
const ws_magic_guid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'

// default_max_message_bytes caps assembled WebSocket message size (16 MiB).
pub const default_max_message_bytes = 16 * 1024 * 1024

// default_max_buffered_messages bounds queued incoming messages for backpressure.
pub const default_max_buffered_messages = 64

// default_max_connections caps concurrent connections in a `WsManager`.
pub const default_max_connections = 32

const max_handshake_header_bytes = 64 * 1024
const max_control_payload_bytes = 125

const opcode_continuation = u8(0x0)
const opcode_text = u8(0x1)
const opcode_binary = u8(0x2)
const opcode_close = u8(0x8)
const opcode_ping = u8(0x9)
const opcode_pong = u8(0xA)

// MessageKind identifies a received or sent WebSocket frame/message kind.
pub enum MessageKind {
	text
	binary
	ping
	pong
	close
}

// message_kind_name returns the canonical lowercase name for `k`.
pub fn message_kind_name(k MessageKind) string {
	return match k {
		.text { 'text' }
		.binary { 'binary' }
		.ping { 'ping' }
		.pong { 'pong' }
		.close { 'close' }
	}
}

// Message represents one received WebSocket message or control frame.
pub struct Message {
pub:
	kind         MessageKind
	text         string
	data         []u8
	close_code   u16
	close_reason string
}

// ConnectOptions configures `connect` and `WsManager.connect`.
pub struct ConnectOptions {
pub:
	// headers adds custom HTTP handshake headers (e.g. `Authorization`).
	headers map[string]string
	// raw_headers adds ordered `(name, value)` handshake headers.
	raw_headers [][2]string
	// protocols sets `Sec-WebSocket-Protocol` subprotocols.
	protocols []string
	// proxy_url overrides proxy selection for this connection.
	proxy_url string
	// connect_timeout_ms sets TCP/proxy/TLS/handshake timeout in ms.
	connect_timeout_ms int = 10_000
	// max_message_bytes caps any incoming message payload BEFORE allocation.
	max_message_bytes int = default_max_message_bytes
	// max_buffered_messages bounds incoming queue depth for backpressure.
	max_buffered_messages int = default_max_buffered_messages
}

// MessageHandler receives incoming WebSocket messages on a background reader.
pub type MessageHandler = fn (msg Message)

// ErrorHandler receives connection read/protocol errors.
pub type ErrorHandler = fn (err_msg string)

// Client is a live RFC 6455 WebSocket connection.
@[heap]
pub struct Client {
pub:
	id               string
	window           string
	url              string
	protocol         string
	response_headers map[string]string
mut:
	transport         &http.RawTransport
	pending           []u8
	max_message_bytes int
	mu                sync.Mutex
	closed            bool
	close_sent        bool
	inbox             chan Message
	done_ch           chan bool
	on_message        ?MessageHandler
	on_error          ?ErrorHandler
}

// compute_accept_key computes the RFC 6455 `Sec-WebSocket-Accept` value for `key`.
pub fn compute_accept_key(key string) string {
	digest := sha1.sum('${key}${ws_magic_guid}'.bytes())
	return base64.encode(digest)
}

fn build_handshake_request(host_header string, request_target string, ws_key string, opts ConnectOptions) []u8 {
	mut sb := strings.new_builder(512)
	sb.write_string('GET ${request_target} HTTP/1.1\r\n')

	mut has_host := false
	mut has_origin_proto := false
	for pair in opts.raw_headers {
		low := pair[0].to_lower()
		if low in ['upgrade', 'connection', 'sec-websocket-key', 'sec-websocket-version'] {
			continue
		}
		if low == 'host' {
			has_host = true
		} else if low == 'sec-websocket-protocol' {
			has_origin_proto = true
		}
		sb.write_string('${pair[0]}: ${pair[1]}\r\n')
	}
	for k, v in opts.headers {
		low := k.to_lower()
		if low in ['upgrade', 'connection', 'sec-websocket-key', 'sec-websocket-version'] {
			continue
		}
		if low == 'host' {
			has_host = true
		} else if low == 'sec-websocket-protocol' {
			has_origin_proto = true
		}
		sb.write_string('${k}: ${v}\r\n')
	}
	if !has_host {
		sb.write_string('Host: ${host_header}\r\n')
	}
	sb.write_string('Upgrade: websocket\r\n')
	sb.write_string('Connection: Upgrade\r\n')
	sb.write_string('Sec-WebSocket-Key: ${ws_key}\r\n')
	sb.write_string('Sec-WebSocket-Version: 13\r\n')
	if opts.protocols.len > 0 && !has_origin_proto {
		sb.write_string('Sec-WebSocket-Protocol: ${opts.protocols.join(', ')}\r\n')
	}
	sb.write_string('\r\n')
	return sb.str().bytes()
}

fn find_crlf_crlf(buf []u8) ?int {
	if buf.len < 4 {
		return none
	}
	for i := 0; i <= buf.len - 4; i++ {
		if buf[i] == `\r` && buf[i + 1] == `\n` && buf[i + 2] == `\r` && buf[i + 3] == `\n` {
			return i
		}
	}
	return none
}

fn parse_handshake_response(head []u8, expected_accept string) !(string, map[string]string) {
	lines := head.bytestr().split('\r\n')
	if lines.len == 0 {
		return error('vulpi.plugins.websocket: empty handshake response')
	}
	status_line := lines[0]
	if !status_line.starts_with('HTTP/1.1 101') && !status_line.starts_with('HTTP/1.0 101') {
		return error('vulpi.plugins.websocket: expected HTTP 101 Switching Protocols, got "${status_line}"')
	}
	mut hdrs := map[string]string{}
	for i := 1; i < lines.len; i++ {
		line := lines[i]
		if line == '' {
			continue
		}
		colon := line.index(':') or { continue }
		k := line[..colon].trim_space().to_lower()
		v := line[colon + 1..].trim(' \t')
		hdrs[k] = v
	}
	if (hdrs['upgrade'] or { '' }).to_lower() != 'websocket' {
		return error('vulpi.plugins.websocket: missing or invalid Upgrade header')
	}
	if !(hdrs['connection'] or { '' }).to_lower().contains('upgrade') {
		return error('vulpi.plugins.websocket: missing or invalid Connection header')
	}
	got_accept := hdrs['sec-websocket-accept'] or { '' }
	if got_accept != expected_accept {
		return error('vulpi.plugins.websocket: Sec-WebSocket-Accept mismatch')
	}
	return hdrs['sec-websocket-protocol'] or { '' }, hdrs
}

// connect opens a native WebSocket connection using `http_client`'s URL scope,
// SSRF policy, proxy configuration, and TLS roots.
pub fn connect(http_client http.HttpClient, raw_url string, opts ConnectOptions) !&Client {
	return connect_with_meta(http_client, 'ws-${time.now().unix_milli()}', 'main', raw_url,
		opts, none, none)
}

fn connect_with_meta(http_client http.HttpClient, id string, window string, raw_url string, opts ConnectOptions, on_msg ?MessageHandler, on_err ?ErrorHandler) !&Client {
	http.validate_headers(opts.headers)!
	http.validate_raw_headers(opts.raw_headers)!
	for p in opts.protocols {
		if p.trim_space() == '' || p.contains('\r') || p.contains('\n') || p.contains('\0') {
			return error('vulpi.plugins.websocket: invalid subprotocol "${p}"')
		}
	}

	low := raw_url.trim_space().to_lower()
	if !low.starts_with('ws://') && !low.starts_with('wss://') {
		return error('vulpi.plugins.websocket: URL must use ws:// or wss:// scheme')
	}

	mut tr := http_client.dial_tunnel(raw_url, http.TunnelOptions{
		proxy_url:          opts.proxy_url
		connect_timeout_ms: opts.connect_timeout_ms
	})!

	key_bytes := rand.bytes(16) or {
		tr.close()
		return error('vulpi.plugins.websocket: random key generation failed')
	}
	ws_key := base64.encode(key_bytes)
	expected_accept := compute_accept_key(ws_key)

	req_bytes := build_handshake_request(tr.host_header, tr.request_target, ws_key, opts)
	hs_timeout := if opts.connect_timeout_ms > 0 { opts.connect_timeout_ms } else { 10_000 }
	tr.write_all(req_bytes, hs_timeout) or {
		tr.close()
		return error('vulpi.plugins.websocket: handshake write failed: ${err.msg()}')
	}

	mut pending := []u8{}
	mut tmp := []u8{len: 4096}
	mut head_end := -1
	for {
		if idx := find_crlf_crlf(pending) {
			head_end = idx
			break
		}
		if pending.len > max_handshake_header_bytes {
			tr.close()
			return error('vulpi.plugins.websocket: handshake response headers too large')
		}
		n := tr.read(mut tmp, hs_timeout) or {
			tr.close()
			return error('vulpi.plugins.websocket: handshake read failed: ${err.msg()}')
		}
		if n == 0 {
			tr.close()
			return error('vulpi.plugins.websocket: EOF during handshake')
		}
		pending << tmp[..n]
	}

	head_bytes := pending[..head_end].clone()
	leftover := pending[head_end + 4..].clone()
	proto, resp_hdrs := parse_handshake_response(head_bytes, expected_accept) or {
		tr.close()
		return err
	}

	max_msg := if opts.max_message_bytes > 0 {
		opts.max_message_bytes
	} else {
		default_max_message_bytes
	}
	buf_cap := if opts.max_buffered_messages > 0 {
		opts.max_buffered_messages
	} else {
		default_max_buffered_messages
	}

	mut client := &Client{
		id:                id
		window:            window
		url:               raw_url
		protocol:          proto
		response_headers:  resp_hdrs
		transport:         tr
		pending:           leftover
		max_message_bytes: max_msg
		inbox:             chan Message{cap: buf_cap}
		done_ch:           chan bool{cap: 1}
		on_message:        on_msg
		on_error:          on_err
	}
	client.start_reader_loop()
	return client
}

fn (mut c Client) read_exact(want int) ![]u8 {
	if want == 0 {
		return []u8{}
	}
	mut tmp := []u8{len: 16384}
	for c.pending.len < want {
		if c.is_closed() {
			return error('vulpi.plugins.websocket: connection closed')
		}
		n := c.transport.read(mut tmp, 1000) or {
			if err.code() == -26624 || err.msg().contains('timed out') {
				if c.is_closed() {
					return error('vulpi.plugins.websocket: connection closed')
				}
				continue
			}
			return err
		}
		if n == 0 {
			return error('vulpi.plugins.websocket: EOF')
		}
		c.pending << tmp[..n]
	}
	out := c.pending[..want].clone()
	c.pending = c.pending[want..].clone()
	return out
}

fn (mut c Client) read_one_frame() !(bool, u8, []u8) {
	hdr := c.read_exact(2)!
	fin := (hdr[0] & 0x80) != 0
	rsv := hdr[0] & 0x70
	if rsv != 0 {
		return error('vulpi.plugins.websocket: non-zero RSV bits (${rsv})')
	}
	opcode := hdr[0] & 0x0f
	masked := (hdr[1] & 0x80) != 0
	if masked {
		return error('vulpi.plugins.websocket: server frame must not be masked')
	}
	mut payload_len := u64(hdr[1] & 0x7f)
	if payload_len == 126 {
		ext := c.read_exact(2)!
		payload_len = u64(binary.big_endian_u16(ext))
	} else if payload_len == 127 {
		ext := c.read_exact(8)!
		payload_len = binary.big_endian_u64(ext)
		if (payload_len & (u64(1) << 63)) != 0 {
			return error('vulpi.plugins.websocket: invalid 64-bit frame length MSB')
		}
	}
	is_control := (opcode & 0x08) != 0
	if is_control {
		if !fin {
			return error('vulpi.plugins.websocket: fragmented control frame')
		}
		if payload_len > u64(max_control_payload_bytes) {
			return error('vulpi.plugins.websocket: control frame exceeds 125 bytes')
		}
	}
	if payload_len > u64(c.max_message_bytes) {
		return error('vulpi.plugins.websocket: frame payload (${payload_len} bytes) exceeds max_message_bytes (${c.max_message_bytes})')
	}
	payload := c.read_exact(int(payload_len))!
	return fin, opcode, payload
}

fn (mut c Client) start_reader_loop() {
	spawn fn [mut c] () {
		defer {
			c.inbox.close()
			c.done_ch <- true
		}
		mut assembling := false
		mut frag_opcode := u8(0)
		mut frag_buf := []u8{}
		for !c.is_closed() {
			fin, opcode, payload := c.read_one_frame() or {
				if !c.is_closed() {
					if err_cb := c.on_error {
						err_cb(err.msg())
					}
					c.mark_closed_internal()
				}
				break
			}
			match opcode {
				opcode_ping {
					// RFC 6455 §5.5.2: automatically reply with pong carrying identical payload.
					c.write_frame(opcode_pong, payload) or {}
					c.deliver_message(Message{
						kind: .ping
						data: payload
					})
				}
				opcode_pong {
					c.deliver_message(Message{
						kind: .pong
						data: payload
					})
				}
				opcode_close {
					mut code := u16(1005)
					mut reason := ''
					if payload.len >= 2 {
						code = binary.big_endian_u16(payload[..2])
						if payload.len > 2 {
							reason = payload[2..].bytestr()
						}
					}
					c.mu.lock()
					need_reply := !c.close_sent
					c.close_sent = true
					c.mu.unlock()
					if need_reply {
						c.write_frame(opcode_close, payload) or {}
					}
					c.deliver_message(Message{
						kind:         .close
						close_code:   code
						close_reason: reason
					})
					c.mark_closed_internal()
					break
				}
				opcode_text, opcode_binary {
					if assembling {
						if err_cb := c.on_error {
							err_cb('vulpi.plugins.websocket: unexpected data frame during fragmented message')
						}
						c.mark_closed_internal()
						break
					}
					if fin {
						c.deliver_message(if opcode == opcode_text {
							Message{
								kind: .text
								text: payload.bytestr()
							}
						} else {
							Message{
								kind: .binary
								data: payload
							}
						})
					} else {
						assembling = true
						frag_opcode = opcode
						frag_buf = payload.clone()
					}
				}
				opcode_continuation {
					if !assembling {
						if err_cb := c.on_error {
							err_cb('vulpi.plugins.websocket: unexpected continuation frame')
						}
						c.mark_closed_internal()
						break
					}
					if frag_buf.len + payload.len > c.max_message_bytes {
						if err_cb := c.on_error {
							err_cb('vulpi.plugins.websocket: assembled message exceeds max_message_bytes (${c.max_message_bytes})')
						}
						c.mark_closed_internal()
						break
					}
					frag_buf << payload
					if fin {
						full := frag_buf.clone()
						frag_buf.clear()
						assembling = false
						c.deliver_message(if frag_opcode == opcode_text {
							Message{
								kind: .text
								text: full.bytestr()
							}
						} else {
							Message{
								kind: .binary
								data: full
							}
						})
					}
				}
				else {
					if err_cb := c.on_error {
						err_cb('vulpi.plugins.websocket: unsupported opcode 0x${strconv.format_int(i64(opcode), 16)}')
					}
					c.mark_closed_internal()
					break
				}
			}
		}
	}()
}

fn (mut c Client) deliver_message(msg Message) {
	if cb := c.on_message {
		cb(msg)
		return
	}
	// Backpressure: bounded inbox blocks reader loop if consumer falls behind,
	// naturally propagating TCP flow control to the remote peer.
	select {
		c.inbox <- msg {
		}
		5000 * time.millisecond {
		}
	}
}

fn (mut c Client) mark_closed_internal() {
	c.mu.lock()
	c.closed = true
	c.mu.unlock()
	c.transport.close()
}

// is_closed reports whether the WebSocket connection is closed.
pub fn (mut c Client) is_closed() bool {
	c.mu.lock()
	defer { c.mu.unlock() }
	return c.closed
}

// receive blocks until the next incoming message arrives or `timeout_ms` expires
// (when no `MessageHandler` callback was attached).
pub fn (mut c Client) receive(timeout_ms int) !Message {
	if timeout_ms <= 0 {
		msg := <-c.inbox or { return error('vulpi.plugins.websocket: connection closed') }
		return msg
	}
	select {
		msg := <-c.inbox {
			return msg
		}
		i64(timeout_ms) * time.millisecond {
			return error('vulpi.plugins.websocket: receive timed out')
		}
	}
	return error('vulpi.plugins.websocket: connection closed')
}

fn (mut c Client) write_frame(opcode u8, payload []u8) ! {
	if c.is_closed() && opcode != opcode_close {
		return error('vulpi.plugins.websocket: connection is closed')
	}
	mask := rand.bytes(4) or {
		return error('vulpi.plugins.websocket: random mask generation failed')
	}
	mut frame := []u8{cap: 14 + payload.len}
	frame << u8(0x80 | (opcode & 0x0f))
	plen := u64(payload.len)
	if plen < 126 {
		frame << u8(0x80 | u8(plen))
	} else if plen <= 65535 {
		frame << u8(0x80 | 126)
		mut b2 := []u8{len: 2}
		binary.big_endian_put_u16(mut b2, u16(plen))
		frame << b2
	} else {
		frame << u8(0x80 | 127)
		mut b8 := []u8{len: 8}
		binary.big_endian_put_u64(mut b8, plen)
		frame << b8
	}
	frame << mask[0]
	frame << mask[1]
	frame << mask[2]
	frame << mask[3]
	for i, b in payload {
		frame << b ^ mask[i & 3]
	}
	c.transport.write_all(frame, 10_000)!
}

// send_text sends a UTF-8 text message frame.
pub fn (mut c Client) send_text(text string) ! {
	c.write_frame(opcode_text, text.bytes())!
}

// send_binary sends a binary message frame.
pub fn (mut c Client) send_binary(data []u8) ! {
	c.write_frame(opcode_binary, data)!
}

// ping sends a WebSocket ping control frame (payload <= 125 bytes).
pub fn (mut c Client) ping(payload []u8) ! {
	if payload.len > max_control_payload_bytes {
		return error('vulpi.plugins.websocket: ping payload exceeds 125 bytes')
	}
	c.write_frame(opcode_ping, payload)!
}

// pong sends an unsolicited WebSocket pong control frame (payload <= 125 bytes).
pub fn (mut c Client) pong(payload []u8) ! {
	if payload.len > max_control_payload_bytes {
		return error('vulpi.plugins.websocket: pong payload exceeds 125 bytes')
	}
	c.write_frame(opcode_pong, payload)!
}

// close sends a WebSocket close frame with `code` (default 1000) and optional
// UTF-8 `reason`, and closes the underlying transport.
pub fn (mut c Client) close(code u16, reason string) ! {
	c.mu.lock()
	if c.closed {
		c.mu.unlock()
		return
	}
	already_sent := c.close_sent
	c.close_sent = true
	c.mu.unlock()

	if !already_sent {
		eff_code := if code == 0 { u16(1000) } else { code }
		mut payload := []u8{len: 2}
		binary.big_endian_put_u16(mut payload, eff_code)
		if reason != '' {
			rbytes := reason.bytes()
			max_r := max_control_payload_bytes - 2
			if rbytes.len > max_r {
				payload << rbytes[..max_r]
			} else {
				payload << rbytes
			}
		}
		c.write_frame(opcode_close, payload) or {}
	}
	c.mark_closed_internal()
}

// WsManager owns active per-window WebSocket connections for IPC adapters.
@[heap]
pub struct WsManager {
mut:
	mu        sync.Mutex
	conns     map[string]&Client
	next_seq  u64 = 1
	max_conns int = default_max_connections
}

// new_manager allocates a `WsManager` with default connection cap.
pub fn new_manager() &WsManager {
	return &WsManager{}
}

// connect opens a WebSocket connection owned by `window` and registers it.
pub fn (mut m WsManager) connect(window string, http_client http.HttpClient, raw_url string, opts ConnectOptions, on_msg MessageHandler, on_err ErrorHandler) !&Client {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	if m.conns.len >= m.max_conns {
		m.mu.unlock()
		return error('vulpi.plugins.websocket: too many open WebSocket connections (limit ${m.max_conns})')
	}
	seq := m.next_seq
	m.next_seq++
	id := 'ws-${time.now().unix_milli()}-${seq}'
	m.mu.unlock()

	client := connect_with_meta(http_client, id, win, raw_url, opts, on_msg, on_err)!

	m.mu.lock()
	m.conns[id] = client
	m.mu.unlock()
	return client
}

// get retrieves a connection owned by `window`.
pub fn (mut m WsManager) get(window string, id string) !&Client {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	defer { m.mu.unlock() }
	c := m.conns[id] or {
		return error('vulpi.plugins.websocket: unknown WebSocket connection "${id}"')
	}
	if c.window != win {
		return error('vulpi.plugins.websocket: connection "${id}" is owned by another window')
	}
	return c
}

// close removes and closes connection `id` owned by `window`.
pub fn (mut m WsManager) close(window string, id string, code u16, reason string) ! {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	mut c := m.conns[id] or {
		m.mu.unlock()
		return error('vulpi.plugins.websocket: unknown WebSocket connection "${id}"')
	}
	if c.window != win {
		m.mu.unlock()
		return error('vulpi.plugins.websocket: connection "${id}" is owned by another window')
	}
	m.conns.delete(id)
	m.mu.unlock()
	c.close(code, reason)!
}

// close_window closes all WebSocket connections owned by `window`.
pub fn (mut m WsManager) close_window(window string) int {
	win := if window.trim_space() != '' { window.trim_space() } else { 'main' }
	m.mu.lock()
	mut to_close := []&Client{}
	mut keys := []string{}
	for k, c in m.conns {
		if c.window == win {
			to_close << c
			keys << k
		}
	}
	for k in keys {
		m.conns.delete(k)
	}
	m.mu.unlock()
	for mut c in to_close {
		c.close(1001, 'window closed') or {}
	}
	return to_close.len
}

// close_all closes every active WebSocket connection.
pub fn (mut m WsManager) close_all() int {
	m.mu.lock()
	mut to_close := []&Client{cap: m.conns.len}
	for _, c in m.conns {
		to_close << c
	}
	m.conns = map[string]&Client{}
	m.mu.unlock()
	for mut c in to_close {
		c.close(1001, 'shutdown') or {}
	}
	return to_close.len
}
