// HTTP/2 framing, flow control, stream multiplexing, and per-stream
// cancellation (RFC 9113) over TLS+ALPN `h2` (#254).
//
// A single background I/O loop owns all reads and writes on each multiplexed
// `TransportConn` so mbedTLS / OpenSSL contexts are never accessed concurrently
// by multiple threads while concurrent HTTP requests share one TCP+TLS socket.
module http

import encoding.binary
import strconv
import sync
import time

// h2_client_preface is the RFC 9113 §3.4 HTTP/2 client connection preface.
pub const h2_client_preface = 'PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n'

// h2_frame_header_len is the fixed 9-byte HTTP/2 frame header size.
pub const h2_frame_header_len = 9

// h2_default_window_size is the RFC 9113 default initial flow-control window (65535 bytes).
pub const h2_default_window_size = i64(65535)

// h2_max_window_size is the RFC 9113 maximum 31-bit flow-control window (2^31 - 1).
pub const h2_max_window_size = i64(0x7fffffff)

// h2_default_max_frame_size is the RFC 9113 default maximum frame payload (16384 bytes).
pub const h2_default_max_frame_size = u32(16384)

// h2_hard_max_frame_size is the RFC 9113 absolute maximum frame payload (2^24 - 1).
pub const h2_hard_max_frame_size = u32(16777215)

// h2_client_recv_window_size is the initial per-stream receive window advertised by Vulpi (1 MiB).
pub const h2_client_recv_window_size = u32(1024 * 1024)

// h2_client_conn_window_size is the target connection-level receive window (4 MiB).
pub const h2_client_conn_window_size = i64(4 * 1024 * 1024)

// h2_frame_data is the RFC 9113 DATA frame type (`0x0`).
pub const h2_frame_data = u8(0x0)

// h2_frame_headers is the RFC 9113 HEADERS frame type (`0x1`).
pub const h2_frame_headers = u8(0x1)

// h2_frame_priority is the RFC 9113 PRIORITY frame type (`0x2`).
pub const h2_frame_priority = u8(0x2)

// h2_frame_rst_stream is the RFC 9113 RST_STREAM frame type (`0x3`).
pub const h2_frame_rst_stream = u8(0x3)

// h2_frame_settings is the RFC 9113 SETTINGS frame type (`0x4`).
pub const h2_frame_settings = u8(0x4)

// h2_frame_push_promise is the RFC 9113 PUSH_PROMISE frame type (`0x5`).
pub const h2_frame_push_promise = u8(0x5)

// h2_frame_ping is the RFC 9113 PING frame type (`0x6`).
pub const h2_frame_ping = u8(0x6)

// h2_frame_goaway is the RFC 9113 GOAWAY frame type (`0x7`).
pub const h2_frame_goaway = u8(0x7)

// h2_frame_window_update is the RFC 9113 WINDOW_UPDATE frame type (`0x8`).
pub const h2_frame_window_update = u8(0x8)

// h2_frame_continuation is the RFC 9113 CONTINUATION frame type (`0x9`).
pub const h2_frame_continuation = u8(0x9)

// h2_flag_ack is the RFC 9113 ACK flag for SETTINGS and PING frames (`0x1`).
pub const h2_flag_ack = u8(0x1)

// h2_flag_end_stream is the RFC 9113 END_STREAM flag (`0x1`).
pub const h2_flag_end_stream = u8(0x1)

// h2_flag_end_headers is the RFC 9113 END_HEADERS flag (`0x4`).
pub const h2_flag_end_headers = u8(0x4)

// h2_flag_padded is the RFC 9113 PADDED flag (`0x8`).
pub const h2_flag_padded = u8(0x8)

// h2_flag_priority is the RFC 9113 PRIORITY flag on HEADERS frames (`0x20`).
pub const h2_flag_priority = u8(0x20)

// h2_setting_header_table_size is SETTINGS_HEADER_TABLE_SIZE (`0x1`).
pub const h2_setting_header_table_size = u16(0x1)

// h2_setting_enable_push is SETTINGS_ENABLE_PUSH (`0x2`).
pub const h2_setting_enable_push = u16(0x2)

// h2_setting_max_concurrent_streams is SETTINGS_MAX_CONCURRENT_STREAMS (`0x3`).
pub const h2_setting_max_concurrent_streams = u16(0x3)

// h2_setting_initial_window_size is SETTINGS_INITIAL_WINDOW_SIZE (`0x4`).
pub const h2_setting_initial_window_size = u16(0x4)

// h2_setting_max_frame_size is SETTINGS_MAX_FRAME_SIZE (`0x5`).
pub const h2_setting_max_frame_size = u16(0x5)

// h2_setting_max_header_list_size is SETTINGS_MAX_HEADER_LIST_SIZE (`0x6`).
pub const h2_setting_max_header_list_size = u16(0x6)

// h2_err_no_error is RFC 9113 NO_ERROR (`0x0`).
pub const h2_err_no_error = u32(0x0)

// h2_err_protocol_error is RFC 9113 PROTOCOL_ERROR (`0x1`).
pub const h2_err_protocol_error = u32(0x1)

// h2_err_internal_error is RFC 9113 INTERNAL_ERROR (`0x2`).
pub const h2_err_internal_error = u32(0x2)

// h2_err_flow_control_error is RFC 9113 FLOW_CONTROL_ERROR (`0x3`).
pub const h2_err_flow_control_error = u32(0x3)

// h2_err_frame_size_error is RFC 9113 FRAME_SIZE_ERROR (`0x6`).
pub const h2_err_frame_size_error = u32(0x6)

// h2_err_refused_stream is RFC 9113 REFUSED_STREAM (`0x7`).
pub const h2_err_refused_stream = u32(0x7)

// h2_err_cancel is RFC 9113 CANCEL (`0x8`).
pub const h2_err_cancel = u32(0x8)

// h2_err_compression_error is RFC 9113 COMPRESSION_ERROR (`0x9`).
pub const h2_err_compression_error = u32(0x9)

// H2FrameHeader holds a parsed 9-byte HTTP/2 frame header.
pub struct H2FrameHeader {
pub:
	// length is the 24-bit frame payload byte length.
	length u32
	// frame_type is the 8-bit RFC 9113 frame type.
	frame_type u8
	// flags is the 8-bit frame flags bitfield.
	flags u8
	// stream_id is the 31-bit stream identifier (0 for connection-level frames).
	stream_id u32
}

// parse_h2_frame_header decodes a 9-byte HTTP/2 frame header.
pub fn parse_h2_frame_header(raw []u8) !H2FrameHeader {
	if raw.len < h2_frame_header_len {
		return error('vulpi.plugins.http: truncated HTTP/2 frame header (${raw.len} bytes)')
	}
	length := (u32(raw[0]) << 16) | (u32(raw[1]) << 8) | u32(raw[2])
	frame_type := raw[3]
	flags := raw[4]
	stream_id := binary.big_endian_u32(raw[5..9]) & u32(0x7fffffff)
	return H2FrameHeader{
		length:     length
		frame_type: frame_type
		flags:      flags
		stream_id:  stream_id
	}
}

// encode_h2_frame builds a complete HTTP/2 wire frame (9-byte header + payload).
pub fn encode_h2_frame(frame_type u8, flags u8, stream_id u32, payload []u8) []u8 {
	mut out := []u8{len: h2_frame_header_len + payload.len}
	plen := u32(payload.len)
	out[0] = u8((plen >> 16) & 0xff)
	out[1] = u8((plen >> 8) & 0xff)
	out[2] = u8(plen & 0xff)
	out[3] = frame_type
	out[4] = flags
	sid := stream_id & u32(0x7fffffff)
	out[5] = u8((sid >> 24) & 0xff)
	out[6] = u8((sid >> 16) & 0xff)
	out[7] = u8((sid >> 8) & 0xff)
	out[8] = u8(sid & 0xff)
	if payload.len > 0 {
		unsafe {
			vmemcpy(&u8(out.data) + h2_frame_header_len, payload.data, payload.len)
		}
	}
	return out
}

// parse_h2_settings parses and validates an RFC 9113 SETTINGS frame payload.
pub fn parse_h2_settings(payload []u8) !map[u16]u32 {
	if payload.len % 6 != 0 {
		return error('vulpi.plugins.http: invalid HTTP/2 SETTINGS payload length ${payload.len}')
	}
	mut settings := map[u16]u32{}
	for i := 0; i < payload.len; i += 6 {
		id := binary.big_endian_u16(payload[i..i + 2])
		val := binary.big_endian_u32(payload[i + 2..i + 6])
		match id {
			h2_setting_enable_push {
				if val > 1 {
					return error('vulpi.plugins.http: invalid HTTP/2 SETTINGS_ENABLE_PUSH value ${val}')
				}
			}
			h2_setting_initial_window_size {
				if val > u32(h2_max_window_size) {
					return error('vulpi.plugins.http: HTTP/2 SETTINGS_INITIAL_WINDOW_SIZE ${val} exceeds 2^31-1')
				}
			}
			h2_setting_max_frame_size {
				if val < h2_default_max_frame_size || val > h2_hard_max_frame_size {
					return error('vulpi.plugins.http: HTTP/2 SETTINGS_MAX_FRAME_SIZE ${val} out of range')
				}
			}
			else {}
		}
		settings[id] = val
	}
	return settings
}

// encode_h2_settings encodes `(id, value)` setting pairs into a SETTINGS payload.
pub fn encode_h2_settings(pairs [][2]u32) []u8 {
	mut out := []u8{len: pairs.len * 6}
	for i, p in pairs {
		off := i * 6
		out[off] = u8((p[0] >> 8) & 0xff)
		out[off + 1] = u8(p[0] & 0xff)
		out[off + 2] = u8((p[1] >> 24) & 0xff)
		out[off + 3] = u8((p[1] >> 16) & 0xff)
		out[off + 4] = u8((p[1] >> 8) & 0xff)
		out[off + 5] = u8(p[1] & 0xff)
	}
	return out
}

// parse_h2_window_update decodes and validates a 4-byte WINDOW_UPDATE payload.
pub fn parse_h2_window_update(payload []u8) !u32 {
	if payload.len != 4 {
		return error('vulpi.plugins.http: invalid HTTP/2 WINDOW_UPDATE payload length ${payload.len}')
	}
	inc := binary.big_endian_u32(payload[0..4]) & u32(0x7fffffff)
	if inc == 0 {
		return error('vulpi.plugins.http: HTTP/2 WINDOW_UPDATE increment must be non-zero')
	}
	return inc
}

// apply_h2_window_update increments a flow-control window while rejecting
// zero increments and 31-bit signed overflow (`FLOW_CONTROL_ERROR`).
pub fn apply_h2_window_update(current i64, increment u32) !i64 {
	if increment == 0 {
		return error('vulpi.plugins.http: HTTP/2 flow-control increment must be positive')
	}
	next := current + i64(increment)
	if next > h2_max_window_size {
		return error('vulpi.plugins.http: HTTP/2 flow-control window overflow (${next})')
	}
	return next
}

// encode_h2_window_update encodes a 4-byte WINDOW_UPDATE frame payload.
pub fn encode_h2_window_update(increment u32) []u8 {
	inc := increment & u32(0x7fffffff)
	return [u8((inc >> 24) & 0xff), u8((inc >> 16) & 0xff), u8((inc >> 8) & 0xff), u8(inc & 0xff)]
}

// parse_h2_rst_stream decodes a 4-byte RST_STREAM error code.
pub fn parse_h2_rst_stream(payload []u8) !u32 {
	if payload.len != 4 {
		return error('vulpi.plugins.http: invalid HTTP/2 RST_STREAM payload length ${payload.len}')
	}
	return binary.big_endian_u32(payload[0..4])
}

// encode_h2_rst_stream encodes a 4-byte RST_STREAM payload.
pub fn encode_h2_rst_stream(err_code u32) []u8 {
	return [u8((err_code >> 24) & 0xff), u8((err_code >> 16) & 0xff), u8((err_code >> 8) & 0xff),
		u8(err_code & 0xff)]
}

// parse_h2_goaway decodes `(last_stream_id, error_code)` from a GOAWAY payload.
pub fn parse_h2_goaway(payload []u8) !(u32, u32) {
	if payload.len < 8 {
		return error('vulpi.plugins.http: invalid HTTP/2 GOAWAY payload length ${payload.len}')
	}
	last_id := binary.big_endian_u32(payload[0..4]) & u32(0x7fffffff)
	err_code := binary.big_endian_u32(payload[4..8])
	return last_id, err_code
}

// strip_h2_padding strips optional RFC 9113 padding from a DATA or HEADERS payload.
pub fn strip_h2_padding(payload []u8, padded bool) ![]u8 {
	if !padded {
		return payload
	}
	if payload.len < 1 {
		return error('vulpi.plugins.http: padded HTTP/2 frame missing pad length byte')
	}
	pad_len := int(payload[0])
	if pad_len >= payload.len {
		return error('vulpi.plugins.http: HTTP/2 pad length ${pad_len} >= payload length ${payload.len}')
	}
	return payload[1..payload.len - pad_len]
}

fn is_forbidden_h2_request_header(lower_name string) bool {
	return lower_name in ['connection', 'keep-alive', 'proxy-connection', 'transfer-encoding',
		'upgrade', 'host']
}

fn build_h2_request_headers(method HttpMethod, custom_method string, target ParsedHttpUrl, headers map[string]string, raw_headers [][2]string, body_len int, advertise_enc bool) [][2]string {
	wire_method := if method == .custom && custom_method.trim_space() != '' {
		custom_method.trim_space()
	} else {
		method_to_wire(method)
	}
	authority := if target.default_port {
		target.bracketed_host
	} else {
		'${target.bracketed_host}:${target.port}'
	}
	path := if target.request_target != '' { target.request_target } else { '/' }
	mut out := [
		[':method', wire_method]!,
		[':scheme', target.scheme]!,
		[':authority', authority]!,
		[':path', path]!,
	]
	mut has_ua := false
	mut has_ae := false
	mut has_cl := false
	if raw_headers.len > 0 {
		for pair in raw_headers {
			lname := pair[0].trim_space().to_lower()
			if lname == '' || lname.starts_with(':') || is_forbidden_h2_request_header(lname) {
				continue
			}
			if lname == 'te' && pair[1].trim_space().to_lower() != 'trailers' {
				continue
			}
			if lname == 'user-agent' {
				has_ua = true
			} else if lname == 'accept-encoding' {
				has_ae = true
			} else if lname == 'content-length' {
				has_cl = true
			}
			out << [lname, pair[1]]!
		}
	} else {
		for k, v in headers {
			lname := k.trim_space().to_lower()
			if lname == '' || lname.starts_with(':') || is_forbidden_h2_request_header(lname) {
				continue
			}
			if lname == 'te' && v.trim_space().to_lower() != 'trailers' {
				continue
			}
			if lname == 'user-agent' {
				has_ua = true
			} else if lname == 'accept-encoding' {
				has_ae = true
			} else if lname == 'content-length' {
				has_cl = true
			}
			out << [lname, v]!
		}
	}
	if !has_ua {
		out << ['user-agent', 'vulpi-http/1.0']!
	}
	if advertise_enc && !has_ae {
		out << ['accept-encoding', 'gzip, deflate']!
	}
	if body_len > 0 && !has_cl {
		out << ['content-length', '${body_len}']!
	}
	return out
}

@[heap]
struct H2StreamState {
	stream_id u32
mut:
	mu               &sync.Mutex = sync.new_mutex()
	event_sig        chan bool   = chan bool{cap: 1}
	send_window      i64
	recv_window      i64
	recv_consumed    i64
	status_code      int
	headers_map      map[string]string
	raw_headers      [][2]string
	headers_received bool
	chunks           [][]u8
	end_stream       bool
	closed           bool
	cancelled        bool
	err_msg          string
	err_kind         HttpErrorKind = .unknown
}

fn (mut s H2StreamState) signal() {
	select {
		s.event_sig <- true {
		}
		else {
		}
	}
}

@[heap]
struct H2ClientConn {
	pool_key string
mut:
	mu                   &sync.Mutex = sync.new_mutex()
	conn                 TransportConn
	next_stream_id       u32 = 1
	streams              map[u32]&H2StreamState
	outgoing             [][]u8
	send_win_sig         chan bool = chan bool{cap: 1}
	conn_send_window     i64       = h2_default_window_size
	conn_recv_window     i64       = h2_client_conn_window_size
	conn_recv_consumed   i64
	peer_initial_window  i64 = h2_default_window_size
	peer_max_frame_size  u32 = h2_default_max_frame_size
	peer_max_concurrent  u32 = 100
	goaway_received      bool
	goaway_last_stream   u32 = 0x7fffffff
	closed               bool
	fatal_err            string
	max_response_headers int       = default_max_response_headers
	max_header_bytes     int       = default_max_header_bytes
	last_activity        time.Time = time.now()
	hpack_enc            HpackEncoder
	hpack_dec            HpackDecoder
}

fn new_h2_client_conn(pool_key string, conn TransportConn, max_hdrs int, max_hdr_bytes int) !&H2ClientConn {
	mut h2 := &H2ClientConn{
		pool_key:             pool_key
		mu:                   sync.new_mutex()
		conn:                 conn
		next_stream_id:       1
		streams:              map[u32]&H2StreamState{}
		outgoing:             [][]u8{}
		send_win_sig:         chan bool{cap: 1}
		conn_send_window:     h2_default_window_size
		conn_recv_window:     h2_client_conn_window_size
		peer_initial_window:  h2_default_window_size
		peer_max_frame_size:  h2_default_max_frame_size
		peer_max_concurrent:  100
		max_response_headers: if max_hdrs > 0 { max_hdrs } else { default_max_response_headers }
		max_header_bytes:     if max_hdr_bytes > 0 {
			max_hdr_bytes
		} else {
			default_max_header_bytes
		}
		last_activity:        time.now()
		hpack_enc:            new_hpack_encoder()
		hpack_dec:            new_hpack_decoder(default_hpack_table_size)
	}
	// Enqueue connection preface + initial SETTINGS + connection WINDOW_UPDATE.
	settings_payload := encode_h2_settings([
		[u32(h2_setting_enable_push), u32(0)]!,
		[u32(h2_setting_initial_window_size), h2_client_recv_window_size]!,
		[u32(h2_setting_max_frame_size), h2_default_max_frame_size]!,
	])
	settings_frame := encode_h2_frame(h2_frame_settings, 0, 0, settings_payload)
	conn_delta := u32(h2_client_conn_window_size - h2_default_window_size)
	win_frame := encode_h2_frame(h2_frame_window_update, 0, 0, encode_h2_window_update(conn_delta))
	mut init_bytes := []u8{cap: h2_client_preface.len + settings_frame.len + win_frame.len}
	init_bytes << h2_client_preface.bytes()
	init_bytes << settings_frame
	init_bytes << win_frame
	h2.queue_raw(init_bytes)
	spawn h2.io_loop()
	return h2
}

fn (mut c H2ClientConn) queue_raw(frame []u8) {
	c.mu.lock()
	if !c.closed {
		c.outgoing << frame
	}
	c.mu.unlock()
}

fn (mut c H2ClientConn) signal_send_window() {
	select {
		c.send_win_sig <- true {
		}
		else {
		}
	}
}

fn (mut c H2ClientConn) can_open_stream() bool {
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.closed || c.goaway_received {
		return false
	}
	if u32(c.streams.len) >= c.peer_max_concurrent {
		return false
	}
	if c.next_stream_id >= u32(0x7ffffff0) {
		return false
	}
	return true
}

fn (mut c H2ClientConn) open_stream() !&H2StreamState {
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.closed {
		return error('vulpi.plugins.http: HTTP/2 connection closed: ${c.fatal_err}')
	}
	if c.goaway_received {
		return error('vulpi.plugins.http: HTTP/2 connection draining (GOAWAY)')
	}
	if u32(c.streams.len) >= c.peer_max_concurrent {
		return error('vulpi.plugins.http: HTTP/2 peer max concurrent streams reached')
	}
	sid := c.next_stream_id
	c.next_stream_id += 2
	st := &H2StreamState{
		stream_id:   sid
		mu:          sync.new_mutex()
		event_sig:   chan bool{cap: 1}
		send_window: c.peer_initial_window
		recv_window: i64(h2_client_recv_window_size)
	}
	c.streams[sid] = st
	c.last_activity = time.now()
	return st
}

fn (mut c H2ClientConn) cancel_stream(stream_id u32) {
	c.mu.lock()
	mut maybe_st := c.streams[stream_id] or {
		c.mu.unlock()
		return
	}
	c.streams.delete(stream_id)
	was_closed := c.closed
	if !was_closed {
		c.outgoing << encode_h2_frame(h2_frame_rst_stream, 0, stream_id, encode_h2_rst_stream(h2_err_cancel))
	}
	c.mu.unlock()

	maybe_st.mu.lock()
	maybe_st.cancelled = true
	maybe_st.closed = true
	if maybe_st.err_msg == '' {
		maybe_st.err_msg = 'vulpi.plugins.http: stream cancelled'
		maybe_st.err_kind = .cancelled
	}
	maybe_st.mu.unlock()
	maybe_st.signal()
}

fn (mut c H2ClientConn) fail_all(reason string) {
	c.mu.lock()
	if c.closed {
		c.mu.unlock()
		return
	}
	c.closed = true
	c.fatal_err = reason
	mut active := []&H2StreamState{cap: c.streams.len}
	for _, st in c.streams {
		active << st
	}
	c.streams.clear()
	c.outgoing.clear()
	c.mu.unlock()

	h2_pool_remove(c.pool_key, c)
	c.signal_send_window()
	for mut st in active {
		st.mu.lock()
		if !st.end_stream && !st.closed {
			st.closed = true
			if st.err_msg == '' {
				st.err_msg = reason
				st.err_kind = .read
			}
		}
		st.mu.unlock()
		st.signal()
	}
	c.conn.close_all()
}

fn (mut c H2ClientConn) flush_outgoing_once() ! {
	c.mu.lock()
	if c.outgoing.len == 0 {
		c.mu.unlock()
		return
	}
	batch := c.outgoing.clone()
	c.outgoing.clear()
	c.mu.unlock()

	mut combined := []u8{}
	for item in batch {
		combined << item
	}
	dl := time.now().add(30 * time.second)
	c.conn.write_all(combined, dl, true, 10_000)!
	c.mu.lock()
	c.last_activity = time.now()
	c.mu.unlock()
}

fn (mut c H2ClientConn) read_exact_with_flush(mut pending []u8, need int, mut scratch []u8) ![]u8 {
	for pending.len < need {
		c.flush_outgoing_once()!
		c.mu.lock()
		is_closed := c.closed
		c.mu.unlock()
		if is_closed {
			return error('vulpi.plugins.http: HTTP/2 connection closed')
		}
		dl := time.now().add(10 * time.millisecond)
		n := c.conn.read(mut scratch, dl, true, 10) or {
			if err.code() == -26624 || err.msg().contains('timed out')
				|| err.msg().contains('MBEDTLS_ERR_SSL_TIMEOUT') {
				continue
			}
			return err
		}
		if n == 0 {
			return error('vulpi.plugins.http: HTTP/2 peer closed connection')
		}
		pending << scratch[..n]
	}
	out := pending[..need].clone()
	if need == pending.len {
		pending.clear()
	} else {
		pending = pending[need..].clone()
	}
	return out
}

fn (mut c H2ClientConn) io_loop() {
	mut pending := []u8{}
	mut scratch := []u8{len: 16384}
	mut cont_stream := u32(0)
	mut cont_end_stream := false
	mut cont_block := []u8{}

	for {
		c.flush_outgoing_once() or {
			c.fail_all('vulpi.plugins.http: HTTP/2 write error: ${err.msg()}')
			return
		}
		c.mu.lock()
		is_closed := c.closed
		active_count := c.streams.len
		idle_for := time.now() - c.last_activity
		draining := c.goaway_received
		c.mu.unlock()
		if is_closed {
			return
		}
		if draining && active_count == 0 {
			c.fail_all('vulpi.plugins.http: HTTP/2 connection drained after GOAWAY')
			return
		}
		if active_count == 0 && idle_for > 60 * time.second {
			c.fail_all('vulpi.plugins.http: HTTP/2 idle connection closed')
			return
		}

		hdr_bytes := c.read_exact_with_flush(mut pending, h2_frame_header_len, mut scratch) or {
			c.fail_all(err.msg())
			return
		}
		fh := parse_h2_frame_header(hdr_bytes) or {
			c.fail_all(err.msg())
			return
		}
		if fh.length > h2_default_max_frame_size && fh.length > u32(c.max_header_bytes)
			&& fh.length > h2_hard_max_frame_size {
			c.fail_all('vulpi.plugins.http: HTTP/2 frame length ${fh.length} exceeds limit')
			return
		}
		payload := if fh.length > 0 {
			c.read_exact_with_flush(mut pending, int(fh.length), mut scratch) or {
				c.fail_all(err.msg())
				return
			}
		} else {
			[]u8{}
		}

		c.mu.lock()
		c.last_activity = time.now()
		c.mu.unlock()

		if cont_stream != 0 && (fh.frame_type != h2_frame_continuation || fh.stream_id != cont_stream) {
			c.fail_all('vulpi.plugins.http: expected HTTP/2 CONTINUATION frame for stream ${cont_stream}')
			return
		}

		match fh.frame_type {
			h2_frame_settings {
				if fh.stream_id != 0 {
					c.fail_all('vulpi.plugins.http: HTTP/2 SETTINGS received on non-zero stream')
					return
				}
				if (fh.flags & h2_flag_ack) != 0 {
					if payload.len != 0 {
						c.fail_all('vulpi.plugins.http: HTTP/2 SETTINGS ACK must be empty')
						return
					}
					continue
				}
				parsed_settings := parse_h2_settings(payload) or {
					c.fail_all(err.msg())
					return
				}
				c.mu.lock()
				for k, v in parsed_settings {
					match k {
						h2_setting_header_table_size {
							// Keep decoder cap within hard limit.
							cap_val := if int(v) > hard_max_hpack_table_size {
								hard_max_hpack_table_size
							} else {
								int(v)
							}
							c.hpack_dec.set_max_table_size(cap_val) or {}
						}
						h2_setting_max_concurrent_streams {
							c.peer_max_concurrent = if v == 0 { u32(1) } else { v }
						}
						h2_setting_initial_window_size {
							delta := i64(v) - c.peer_initial_window
							c.peer_initial_window = i64(v)
							for _, mut st in c.streams {
								st.mu.lock()
								st.send_window += delta
								st.mu.unlock()
							}
						}
						h2_setting_max_frame_size {
							c.peer_max_frame_size = v
						}
						else {}
					}
				}
				c.outgoing << encode_h2_frame(h2_frame_settings, h2_flag_ack, 0, []u8{})
				c.mu.unlock()
				c.signal_send_window()
			}
			h2_frame_ping {
				if fh.stream_id != 0 || payload.len != 8 {
					c.fail_all('vulpi.plugins.http: invalid HTTP/2 PING frame')
					return
				}
				if (fh.flags & h2_flag_ack) == 0 {
					c.queue_raw(encode_h2_frame(h2_frame_ping, h2_flag_ack, 0, payload))
				}
			}
			h2_frame_window_update {
				inc := parse_h2_window_update(payload) or {
					c.fail_all(err.msg())
					return
				}
				if fh.stream_id == 0 {
					c.mu.lock()
					next := apply_h2_window_update(c.conn_send_window, inc) or {
						c.mu.unlock()
						c.fail_all(err.msg())
						return
					}
					c.conn_send_window = next
					c.mu.unlock()
					c.signal_send_window()
				} else {
					c.mu.lock()
					mut st := c.streams[fh.stream_id] or {
						c.mu.unlock()
						continue
					}
					c.mu.unlock()
					st.mu.lock()
					next := apply_h2_window_update(st.send_window, inc) or {
						st.mu.unlock()
						c.cancel_stream(fh.stream_id)
						continue
					}
					st.send_window = next
					st.mu.unlock()
					c.signal_send_window()
				}
			}
			h2_frame_headers {
				if fh.stream_id == 0 {
					c.fail_all('vulpi.plugins.http: HTTP/2 HEADERS on stream 0')
					return
				}
				mut body_slice := strip_h2_padding(payload, (fh.flags & h2_flag_padded) != 0) or {
					c.fail_all(err.msg())
					return
				}
				if (fh.flags & h2_flag_priority) != 0 {
					if body_slice.len < 5 {
						c.fail_all('vulpi.plugins.http: truncated HTTP/2 HEADERS priority fields')
						return
					}
					body_slice = body_slice[5..]
				}
				if body_slice.len > c.max_header_bytes {
					c.fail_all('vulpi.plugins.http: HTTP/2 header block exceeds max_header_bytes ${c.max_header_bytes}')
					return
				}
				if (fh.flags & h2_flag_end_headers) == 0 {
					cont_stream = fh.stream_id
					cont_end_stream = (fh.flags & h2_flag_end_stream) != 0
					cont_block = body_slice.clone()
					continue
				}
				c.deliver_header_block(fh.stream_id, body_slice, (fh.flags & h2_flag_end_stream) != 0) or {
					c.fail_all(err.msg())
					return
				}
			}
			h2_frame_continuation {
				if cont_stream == 0 || fh.stream_id != cont_stream {
					c.fail_all('vulpi.plugins.http: unexpected HTTP/2 CONTINUATION frame')
					return
				}
				if cont_block.len + payload.len > c.max_header_bytes {
					c.fail_all('vulpi.plugins.http: HTTP/2 CONTINUATION block exceeds max_header_bytes ${c.max_header_bytes}')
					return
				}
				cont_block << payload
				if (fh.flags & h2_flag_end_headers) != 0 {
					sid := cont_stream
					end_s := cont_end_stream
					blk := cont_block.clone()
					cont_stream = 0
					cont_end_stream = false
					cont_block.clear()
					c.deliver_header_block(sid, blk, end_s) or {
						c.fail_all(err.msg())
						return
					}
				}
			}
			h2_frame_data {
				if fh.stream_id == 0 {
					c.fail_all('vulpi.plugins.http: HTTP/2 DATA on stream 0')
					return
				}
				data_slice := strip_h2_padding(payload, (fh.flags & h2_flag_padded) != 0) or {
					c.fail_all(err.msg())
					return
				}
				flow_len := i64(payload.len)
				mut send_conn_wu := u32(0)
				c.mu.lock()
				c.conn_recv_window -= flow_len
				c.conn_recv_consumed += flow_len
				if c.conn_recv_window < 0 {
					c.mu.unlock()
					c.fail_all('vulpi.plugins.http: HTTP/2 connection receive flow-control window violated')
					return
				}
				if c.conn_recv_consumed >= h2_client_conn_window_size / 2 {
					send_conn_wu = u32(c.conn_recv_consumed)
					c.conn_recv_window += c.conn_recv_consumed
					c.conn_recv_consumed = 0
				}
				mut st := c.streams[fh.stream_id] or {
					if send_conn_wu > 0 {
						c.outgoing << encode_h2_frame(h2_frame_window_update, 0, 0,
							encode_h2_window_update(send_conn_wu))
					}
					c.mu.unlock()
					continue
				}
				if send_conn_wu > 0 {
					c.outgoing << encode_h2_frame(h2_frame_window_update, 0, 0,
						encode_h2_window_update(send_conn_wu))
				}
				c.mu.unlock()

				mut send_stream_wu := u32(0)
				st.mu.lock()
				st.recv_window -= flow_len
				st.recv_consumed += flow_len
				if st.recv_window < 0 {
					st.mu.unlock()
					c.cancel_stream(fh.stream_id)
					continue
				}
				if data_slice.len > 0 {
					st.chunks << data_slice.clone()
				}
				if (fh.flags & h2_flag_end_stream) != 0 {
					st.end_stream = true
				} else if st.recv_consumed >= i64(h2_client_recv_window_size) / 2 {
					send_stream_wu = u32(st.recv_consumed)
					st.recv_window += st.recv_consumed
					st.recv_consumed = 0
				}
				st.mu.unlock()
				if send_stream_wu > 0 {
					c.queue_raw(encode_h2_frame(h2_frame_window_update, 0, fh.stream_id,
						encode_h2_window_update(send_stream_wu)))
				}
				if (fh.flags & h2_flag_end_stream) != 0 {
					c.mu.lock()
					c.streams.delete(fh.stream_id)
					c.mu.unlock()
				}
				st.signal()
			}
			h2_frame_rst_stream {
				if fh.stream_id == 0 {
					c.fail_all('vulpi.plugins.http: HTTP/2 RST_STREAM on stream 0')
					return
				}
				err_code := parse_h2_rst_stream(payload) or {
					c.fail_all(err.msg())
					return
				}
				c.mu.lock()
				mut st := c.streams[fh.stream_id] or {
					c.mu.unlock()
					continue
				}
				c.streams.delete(fh.stream_id)
				c.mu.unlock()
				st.mu.lock()
				st.closed = true
				st.err_msg = 'vulpi.plugins.http: HTTP/2 stream ${fh.stream_id} reset by peer (code ${err_code})'
				st.err_kind = if err_code == h2_err_cancel {
					HttpErrorKind.cancelled
				} else {
					HttpErrorKind.read
				}
				st.mu.unlock()
				st.signal()
			}
			h2_frame_goaway {
				if fh.stream_id != 0 {
					c.fail_all('vulpi.plugins.http: HTTP/2 GOAWAY on non-zero stream')
					return
				}
				last_sid, err_code := parse_h2_goaway(payload) or {
					c.fail_all(err.msg())
					return
				}
				c.mu.lock()
				c.goaway_received = true
				if last_sid < c.goaway_last_stream {
					c.goaway_last_stream = last_sid
				}
				mut failed_streams := []&H2StreamState{}
				mut to_del := []u32{}
				for sid, st in c.streams {
					if sid > last_sid {
						to_del << sid
						failed_streams << st
					}
				}
				for sid in to_del {
					c.streams.delete(sid)
				}
				c.mu.unlock()
				h2_pool_remove(c.pool_key, c)
				for mut st in failed_streams {
					st.mu.lock()
					st.closed = true
					st.err_msg = 'vulpi.plugins.http: HTTP/2 GOAWAY (last_stream=${last_sid}, code=${err_code})'
					st.err_kind = .read
					st.mu.unlock()
					st.signal()
				}
			}
			h2_frame_push_promise {
				// We advertise SETTINGS_ENABLE_PUSH=0; reject pushed streams cleanly.
				if payload.len >= 4 {
					promised := binary.big_endian_u32(payload[0..4]) & u32(0x7fffffff)
					if promised != 0 {
						c.queue_raw(encode_h2_frame(h2_frame_rst_stream, 0, promised,
							encode_h2_rst_stream(h2_err_refused_stream)))
					}
				}
			}
			else {
				// Ignore unknown/PRIORITY extension frames per RFC 9113 §4.1.
			}
		}
	}
}

fn (mut c H2ClientConn) deliver_header_block(stream_id u32, block []u8, end_stream bool) ! {
	decoded := c.hpack_dec.decode(block, c.max_response_headers, c.max_header_bytes)!
	c.mu.lock()
	mut st := c.streams[stream_id] or {
		c.mu.unlock()
		return
	}
	if end_stream {
		c.streams.delete(stream_id)
	}
	c.mu.unlock()

	mut status_code := 0
	mut hmap := map[string]string{}
	mut hraw := [][2]string{}
	for pair in decoded {
		name := pair[0].to_lower()
		val := pair[1]
		if name == ':status' {
			status_code = strconv.atoi(val) or { 0 }
			continue
		}
		if name.starts_with(':') {
			continue
		}
		hraw << [name, val]!
		if name in hmap {
			hmap[name] = '${hmap[name]}, ${val}'
		} else {
			hmap[name] = val
		}
	}

	// Skip 1xx informational header blocks (except 101).
	if status_code >= 100 && status_code < 200 && status_code != 101 {
		return
	}

	st.mu.lock()
	if !st.headers_received {
		if status_code <= 0 {
			st.closed = true
			st.err_msg = 'vulpi.plugins.http: HTTP/2 response missing valid :status header'
			st.err_kind = .read
			st.mu.unlock()
			st.signal()
			return
		}
		st.status_code = status_code
		st.headers_map = hmap
		st.raw_headers = hraw
		st.headers_received = true
	}
	if end_stream {
		st.end_stream = true
	}
	st.mu.unlock()
	st.signal()
}

fn (mut c H2ClientConn) send_request_headers(stream_id u32, hdrs [][2]string, end_stream bool) {
	encoded := c.hpack_enc.encode_headers(hdrs)
	c.mu.lock()
	max_frame := int(c.peer_max_frame_size)
	if encoded.len <= max_frame {
		mut flags := h2_flag_end_headers
		if end_stream {
			flags |= h2_flag_end_stream
		}
		c.outgoing << encode_h2_frame(h2_frame_headers, flags, stream_id, encoded)
		c.mu.unlock()
		return
	}
	mut off := 0
	mut first := true
	for off < encoded.len {
		mut end := off + max_frame
		if end > encoded.len {
			end = encoded.len
		}
		is_last := end == encoded.len
		if first {
			mut flags := u8(0)
			if end_stream {
				flags |= h2_flag_end_stream
			}
			if is_last {
				flags |= h2_flag_end_headers
			}
			c.outgoing << encode_h2_frame(h2_frame_headers, flags, stream_id, encoded[off..end])
			first = false
		} else {
			flags := if is_last { h2_flag_end_headers } else { u8(0) }
			c.outgoing << encode_h2_frame(h2_frame_continuation, flags, stream_id,
				encoded[off..end])
		}
		off = end
	}
	c.mu.unlock()
}

fn (mut c H2ClientConn) send_request_body(mut st H2StreamState, body []u8, deadline time.Time, has_deadline bool, mut tok StreamToken) ! {
	mut off := 0
	for off < body.len {
		if !isnil(tok) && tok.is_cancelled() {
			c.cancel_stream(st.stream_id)
			return error('vulpi.plugins.http: stream cancelled')
		}
		if has_deadline && time.now() >= deadline {
			c.cancel_stream(st.stream_id)
			return error_with_code('vulpi.plugins.http: request timed out', -26624)
		}
		c.mu.lock()
		if c.closed {
			msg := c.fatal_err
			c.mu.unlock()
			return error('vulpi.plugins.http: HTTP/2 connection closed: ${msg}')
		}
		conn_win := c.conn_send_window
		max_frame := int(c.peer_max_frame_size)
		c.mu.unlock()

		st.mu.lock()
		if st.cancelled || st.closed {
			msg := if st.err_msg != '' { st.err_msg } else { 'vulpi.plugins.http: stream closed' }
			st.mu.unlock()
			return error(msg)
		}
		stream_win := st.send_window
		st.mu.unlock()

		avail := if conn_win < stream_win { conn_win } else { stream_win }
		if avail <= 0 {
			select {
				_ := <-c.send_win_sig {
				}
				20 * time.millisecond {
				}
			}
			continue
		}
		mut step := body.len - off
		if step > max_frame {
			step = max_frame
		}
		if i64(step) > avail {
			step = int(avail)
		}
		is_last := off + step >= body.len
		flags := if is_last { h2_flag_end_stream } else { u8(0) }
		frame := encode_h2_frame(h2_frame_data, flags, st.stream_id, body[off..off + step])

		c.mu.lock()
		c.conn_send_window -= i64(step)
		c.outgoing << frame
		c.mu.unlock()

		st.mu.lock()
		st.send_window -= i64(step)
		st.mu.unlock()
		off += step
	}
}

fn (mut c H2ClientConn) execute_request(target ParsedHttpUrl, method HttpMethod, custom_method string, headers map[string]string, raw_headers [][2]string, body string, limit u64, deadline time.Time, has_deadline bool, idle_timeout_ms int, advertise_enc bool, auto_decompress bool, raw_compressed bool, eff_redir RedirectPolicy, mut tok StreamToken, on_head ?fn (int, string, map[string]string, [][2]string) !, on_chunk ?fn ([]u8) !) !HopResponse {
	mut st := c.open_stream() or {
		return make_http_error('connect', target.raw_url, err.msg(), 0, err.code())
	}
	sid := st.stream_id
	mut h2_ref := unsafe { &c }
	if !isnil(tok) {
		tok.set_cancel_fn(fn [mut h2_ref, sid] () {
			h2_ref.cancel_stream(sid)
		})
	}
	defer {
		if !isnil(tok) {
			tok.clear_cancel_fn()
		}
	}

	req_hdrs := build_h2_request_headers(method, custom_method, target, headers, raw_headers,
		body.len, advertise_enc)
	c.send_request_headers(sid, req_hdrs, body.len == 0)
	if body.len > 0 {
		c.send_request_body(mut st, body.bytes(), deadline, has_deadline, mut tok) or {
			if !isnil(tok) && tok.is_cancelled() {
				return make_http_error_kind('send', .cancelled, target.raw_url, 'vulpi.plugins.http: stream cancelled',
					0, 0)
			}
			return make_http_error('send', target.raw_url, err.msg(), 0, err.code())
		}
	}

	mut head_emitted := false
	mut status_code := 0
	mut emit_map := map[string]string{}
	mut emit_raw := [][2]string{}
	mut ce := ''
	mut should_decompress := false
	mut body_buf := []u8{}
	mut total_received := u64(0)
	mut last_progress := time.now()

	for {
		if !isnil(tok) && tok.is_cancelled() {
			c.cancel_stream(sid)
			return make_http_error_kind('read', .cancelled, target.raw_url, 'vulpi.plugins.http: stream cancelled',
				status_code, 0)
		}
		now := time.now()
		if has_deadline && now >= deadline {
			c.cancel_stream(sid)
			return make_http_error_kind('read', .timeout, target.raw_url, 'vulpi.plugins.http: request timed out',
				status_code, -26624)
		}
		if idle_timeout_ms > 0
			&& (now - last_progress) >= time.Duration(i64(idle_timeout_ms) * time.millisecond) {
			c.cancel_stream(sid)
			return make_http_error_kind('read', .timeout, target.raw_url, 'vulpi.plugins.http: read idle timed out',
				status_code, -26624)
		}

		st.mu.lock()
		got_headers := st.headers_received
		sc := st.status_code
		hmap := if got_headers && !head_emitted {
			st.headers_map.clone()
		} else {
			map[string]string{}
		}
		hraw := if got_headers && !head_emitted { st.raw_headers.clone() } else { [][2]string{} }
		mut drained := [][]u8{}
		if st.chunks.len > 0 {
			drained = st.chunks.clone()
			st.chunks.clear()
		}
		is_end := st.end_stream
		is_closed := st.closed
		is_cancelled := st.cancelled
		err_msg := st.err_msg
		err_kind := st.err_kind
		st.mu.unlock()

		if got_headers && !head_emitted {
			head_emitted = true
			last_progress = time.now()
			status_code = sc
			ce = header_value_ci(hmap, 'content-encoding').trim_space().to_lower()
			should_decompress = auto_decompress && !raw_compressed
				&& ce in ['gzip', 'x-gzip', 'deflate'] && method != .head
			if should_decompress {
				emit_raw, emit_map = strip_compression_headers(hraw)
			} else {
				emit_raw = hraw.clone()
				emit_map = hmap.clone()
			}
			is_redir := is_redirect_status(status_code)
			emit_head_now := !is_redir || eff_redir == .manual
				|| (eff_redir == .follow && header_value_ci(hmap, 'location') == '')
			if emit_head_now {
				if cb := on_head {
					cb(status_code, '', emit_map, emit_raw) or {
						c.cancel_stream(sid)
						return make_http_error('read', target.raw_url, err.msg(), status_code,
							err.code())
					}
				}
			}
		}

		if drained.len > 0 {
			last_progress = time.now()
			for chunk in drained {
				if total_received + u64(chunk.len) > limit {
					c.cancel_stream(sid)
					return make_http_error_kind('read', .body_limit, target.raw_url,
						'vulpi.plugins.http: response body exceeds max_bytes ${limit}',
						status_code, 0)
				}
				total_received += u64(chunk.len)
				if !should_decompress {
					if cb := on_chunk {
						cb(chunk) or {
							c.cancel_stream(sid)
							return make_http_error('read', target.raw_url, err.msg(),
								status_code, err.code())
						}
						continue
					}
				}
				body_buf << chunk
			}
		}

		if is_cancelled {
			return make_http_error_kind('read', .cancelled, target.raw_url, if err_msg != '' {
				err_msg
			} else {
				'vulpi.plugins.http: stream cancelled'
			}, status_code, 0)
		}
		if is_end {
			break
		}
		if is_closed {
			return make_http_error_kind('read', err_kind, target.raw_url, if err_msg != '' {
				err_msg
			} else {
				'vulpi.plugins.http: HTTP/2 stream closed before END_STREAM'
			}, status_code, 0)
		}

		select {
			_ := <-st.event_sig {
			}
			20 * time.millisecond {
			}
		}
	}

	if should_decompress {
		decoded := decompress_body_bytes(ce, body_buf, limit) or {
			return make_http_error('read', target.raw_url, err.msg(), status_code, err.code())
		}
		if cb := on_chunk {
			if decoded.len > 0 {
				cb(decoded) or {
					return make_http_error('read', target.raw_url, err.msg(), status_code,
						err.code())
				}
			}
			body_buf.clear()
		} else {
			body_buf = decoded.clone()
		}
	}

	return HopResponse{
		status_code: status_code
		status_text: ''
		headers:     emit_map
		raw_headers: emit_raw
		body:        body_buf
	}
}

@[heap]
struct H2ConnPool {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	conns      map[string][]&H2ClientConn
	dial_locks map[string]&sync.Mutex
}

const g_h2_pool = &H2ConnPool{
	mu:         sync.new_mutex()
	conns:      map[string][]&H2ClientConn{}
	dial_locks: map[string]&sync.Mutex{}
}

fn h2_pool_dial_mutex(key string) &sync.Mutex {
	mut pool := unsafe { g_h2_pool }
	pool.mu.lock()
	defer { pool.mu.unlock() }
	if mu := pool.dial_locks[key] {
		return mu
	}
	mu := sync.new_mutex()
	pool.dial_locks[key] = mu
	return mu
}

fn h2_pool_get(key string) ?&H2ClientConn {
	mut pool := unsafe { g_h2_pool }
	pool.mu.lock()
	defer { pool.mu.unlock() }
	if list := pool.conns[key] {
		for item in list {
			mut c := unsafe { item }
			if c.can_open_stream() {
				return c
			}
		}
	}
	return none
}

fn h2_pool_put(key string, conn &H2ClientConn) {
	mut pool := unsafe { g_h2_pool }
	pool.mu.lock()
	defer { pool.mu.unlock() }
	mut list := pool.conns[key] or { []&H2ClientConn{} }
	list << unsafe { conn }
	pool.conns[key] = list
}

fn h2_pool_remove(key string, target &H2ClientConn) {
	mut pool := unsafe { g_h2_pool }
	pool.mu.lock()
	defer { pool.mu.unlock() }
	if list := pool.conns[key] {
		mut kept := []&H2ClientConn{}
		for item in list {
			if voidptr(item) != voidptr(target) {
				kept << item
			}
		}
		if kept.len == 0 {
			pool.conns.delete(key)
		} else {
			pool.conns[key] = kept
		}
	}
}

// close_h2_pool closes all pooled HTTP/2 multiplexed connections (used in tests/shutdown).
pub fn close_h2_pool() {
	mut pool := unsafe { g_h2_pool }
	pool.mu.lock()
	mut all := []&H2ClientConn{}
	for _, list in pool.conns {
		for c in list {
			all << c
		}
	}
	pool.conns.clear()
	pool.mu.unlock()
	for mut c in all {
		c.fail_all('vulpi.plugins.http: HTTP/2 pool closed')
	}
}
