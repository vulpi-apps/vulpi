// Reusable validated TCP/TLS/Proxy tunnel helper for native protocol clients
// such as `vulpi.plugins.websocket` (`#274`).
// Reuses `HttpClient`'s URL scope, SSRF/private-address policy, proxy
// resolution (HTTP/HTTPS CONNECT, SOCKS5/SOCKS5h, NO_PROXY, system proxy),
// Happy Eyeballs dialing, and system-CA TLS / nested TLS verification.
module http

import sync
import time

// TunnelOptions configures `HttpClient.dial_tunnel`.
pub struct TunnelOptions {
pub:
	proxy_url          string
	connect_timeout_ms int
	total_timeout_ms   int
	cancel_token       &StreamToken = unsafe { nil }
}

// RawTransport wraps an established, validated, optionally proxied and TLS-wrapped
// full-duplex transport connection for protocol upgrades (e.g. WebSocket).
@[heap]
pub struct RawTransport {
pub:
	raw_url        string
	sanitized_url  string
	scheme         string
	host_header    string
	request_target string
	is_tls         bool
mut:
	read_mu  sync.Mutex
	write_mu sync.Mutex
	close_mu sync.Mutex
	closed   bool
	conn     TransportConn
	tok      &StreamToken = unsafe { nil }
}

// normalize_ws_scheme_to_http maps `ws://` -> `http://` and `wss://` -> `https://`
// so `HttpClient.validate_url` applies identical scheme, allowlist, and SSRF checks.
fn normalize_ws_scheme_to_http(raw_url string) !(string, string) {
	trimmed := raw_url.trim_space()
	low := trimmed.to_lower()
	if low.starts_with('wss://') {
		return 'https://' + trimmed[6..], 'wss'
	}
	if low.starts_with('ws://') {
		return 'http://' + trimmed[5..], 'ws'
	}
	if low.starts_with('https://') {
		return trimmed, 'https'
	}
	if low.starts_with('http://') {
		return trimmed, 'http'
	}
	return error('vulpi.plugins.http: unsupported tunnel URL scheme in "${sanitize_url_for_error(trimmed)}"')
}

// dial_tunnel validates `raw_url` (supporting `ws://`, `wss://`, `http://`, `https://`)
// against `c`'s URL scope and private-address policy, resolves any configured or
// system proxy, establishes a full-duplex tunnel (HTTP/HTTPS CONNECT or SOCKS5),
// and upgrades TLS for `wss://` / `https://`.
pub fn (c HttpClient) dial_tunnel(raw_url string, opts TunnelOptions) !&RawTransport {
	http_equiv, orig_scheme := normalize_ws_scheme_to_http(raw_url)!
	validated := c.validate_url(http_equiv)!
	target := parse_http_url_with_options(validated, false, c.allow_url_userinfo)!
	proxy := resolve_proxy_for_url(c, target, opts.proxy_url) or {
		return make_http_error('proxy', raw_url, err.msg(), 0, err.code())
	}

	validate_tls := !c.insecure_skip_tls_verify
	ka := KeepaliveTuning{
		idle_s:          c.tcp_keepalive_idle_s
		interval_s:      c.tcp_keepalive_interval_s
		count:           c.tcp_keepalive_count
		user_timeout_ms: c.tcp_user_timeout_ms
	}
	target_dial_pol := DialPolicy{
		check_ssrf:       !c.allow_private_network
		explicit_allowed: c.allows_host(target.bracketed_host)
	}
	proxy_dial_pol := DialPolicy{
		check_ssrf:       !c.allow_private_network && !c.allow_private_proxy
		explicit_allowed: proxy.enabled
			&& (c.allows_host(proxy.host) || c.allows_host('[${proxy.host.trim('[]')}]'))
	}

	mut has_deadline := false
	mut deadline := time.Time{}
	eff_conn_ms := if opts.connect_timeout_ms > 0 {
		opts.connect_timeout_ms
	} else if c.connect_timeout_ms > 0 {
		c.connect_timeout_ms
	} else {
		default_connect_timeout_ms
	}
	if opts.connect_timeout_ms != no_timeout_ms {
		has_deadline = true
		deadline = time.now().add(i64(eff_conn_ms) * time.millisecond)
	}
	if opts.total_timeout_ms > 0 {
		td := time.now().add(i64(opts.total_timeout_ms) * time.millisecond)
		if !has_deadline || td < deadline {
			has_deadline = true
			deadline = td
		}
	}

	mut tok := opts.cancel_token
	if !isnil(tok) && tok.is_cancelled() {
		return make_http_error_kind('connect', .cancelled, raw_url, 'vulpi.plugins.http: connection cancelled',
			0, 0)
	}

	mut conn := TransportConn{}
	max_hdr_bytes := if c.max_header_bytes > 0 {
		c.max_header_bytes
	} else {
		default_max_header_bytes
	}

	if proxy.enabled {
		proxy_addr := if proxy.host.contains(':') {
			'[${proxy.host}]:${proxy.port}'
		} else {
			'${proxy.host}:${proxy.port}'
		}
		mut tcp := dial_tcp_with_deadline_policy(proxy_addr, deadline, has_deadline, tok,
			ka, proxy_dial_pol) or {
			return make_http_error('proxy', raw_url, err.msg(), 0, err.code())
		}
		if !isnil(tok) {
			tok.set_active_fd(tcp.sock.handle)
		}
		if proxy.scheme in ['socks5', 'socks5h'] {
			conn = TransportConn{
				tcp:    tcp
				is_tls: false
				fd:     tcp.sock.handle
				tok:    unsafe { tok }
			}
			establish_socks5_tunnel(mut conn, target, proxy, deadline, has_deadline) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				conn.close_all()
				return make_http_error('proxy', raw_url, err.msg(), 0, err.code())
			}
			if target.scheme == 'https' {
				ssl_t := upgrade_tls_with_deadline(mut conn.tcp, target.host, deadline,
					has_deadline, validate_tls) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('tls', raw_url, err.msg(), 0, err.code())
				}
				conn.ssl = ssl_t
				conn.is_tls = true
			}
		} else if proxy.scheme == 'https' {
			ssl_p := upgrade_tls_with_deadline(mut tcp, proxy.host, deadline, has_deadline,
				validate_tls) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				tcp.close() or {}
				return make_http_error('tls', raw_url, err.msg(), 0, err.code())
			}
			conn = TransportConn{
				tcp:    tcp
				ssl:    ssl_p
				is_tls: true
				fd:     tcp.sock.handle
				tok:    unsafe { tok }
			}
			// Always establish CONNECT tunnel for full-duplex protocol upgrades.
			establish_proxy_connect_tunnel(mut conn, target, proxy, deadline, has_deadline,
				max_hdr_bytes) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				conn.close_all()
				return make_http_error('proxy', raw_url, err.msg(), 0, err.code())
			}
			if target.scheme == 'https' {
				mut outer_ssl := conn.ssl
				inner_ssl := upgrade_nested_tls_with_deadline(mut outer_ssl, target.host,
					deadline, has_deadline, validate_tls) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('tls', raw_url, err.msg(), 0, err.code())
				}
				conn.outer_ssl = outer_ssl
				conn.ssl = inner_ssl
				conn.is_tls = true
				conn.is_nested_tls = true
			}
		} else {
			conn = TransportConn{
				tcp:    tcp
				is_tls: false
				fd:     tcp.sock.handle
				tok:    unsafe { tok }
			}
			// HTTP proxy: always CONNECT tunnel for full-duplex ws:// and wss://.
			establish_proxy_connect_tunnel(mut conn, target, proxy, deadline, has_deadline,
				max_hdr_bytes) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				conn.close_all()
				return make_http_error('proxy', raw_url, err.msg(), 0, err.code())
			}
			if target.scheme == 'https' {
				ssl_t := upgrade_tls_with_deadline(mut conn.tcp, target.host, deadline,
					has_deadline, validate_tls) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('tls', raw_url, err.msg(), 0, err.code())
				}
				conn.ssl = ssl_t
				conn.is_tls = true
			}
		}
	} else {
		mut tcp := dial_tcp_with_deadline_policy(target.dial_address(), deadline, has_deadline,
			tok, ka, target_dial_pol) or {
			return make_http_error('connect', raw_url, err.msg(), 0, err.code())
		}
		if !isnil(tok) {
			tok.set_active_fd(tcp.sock.handle)
		}
		if target.scheme == 'https' {
			ssl_c := upgrade_tls_with_deadline(mut tcp, target.host, deadline, has_deadline,
				validate_tls) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				tcp.close() or {}
				return make_http_error('tls', raw_url, err.msg(), 0, err.code())
			}
			conn = TransportConn{
				tcp:    tcp
				ssl:    ssl_c
				is_tls: true
				fd:     tcp.sock.handle
				tok:    unsafe { tok }
			}
		} else {
			conn = TransportConn{
				tcp:    tcp
				is_tls: false
				fd:     tcp.sock.handle
				tok:    unsafe { tok }
			}
		}
	}

	return &RawTransport{
		raw_url:        raw_url
		sanitized_url:  sanitize_url_for_error(raw_url)
		scheme:         orig_scheme
		host_header:    target.host_header()
		request_target: target.request_target
		is_tls:         conn.is_tls
		conn:           conn
		tok:            unsafe { tok }
	}
}

// read reads up to `buf.len` bytes from the tunnel with an optional timeout in ms.
pub fn (mut t RawTransport) read(mut buf []u8, timeout_ms int) !int {
	t.read_mu.lock()
	defer { t.read_mu.unlock() }
	t.close_mu.lock()
	if t.closed {
		t.close_mu.unlock()
		return error('vulpi.plugins.http: transport closed')
	}
	t.close_mu.unlock()

	has_dl := timeout_ms > 0
	dl := if has_dl { time.now().add(i64(timeout_ms) * time.millisecond) } else { time.Time{} }
	return t.conn.read(mut buf, dl, has_dl, if timeout_ms > 0 { timeout_ms } else { 0 })
}

// write_all writes all bytes of `data` to the tunnel with an optional timeout in ms.
pub fn (mut t RawTransport) write_all(data []u8, timeout_ms int) ! {
	t.write_mu.lock()
	defer { t.write_mu.unlock() }
	t.close_mu.lock()
	if t.closed {
		t.close_mu.unlock()
		return error('vulpi.plugins.http: transport closed')
	}
	t.close_mu.unlock()

	has_dl := timeout_ms > 0
	dl := if has_dl { time.now().add(i64(timeout_ms) * time.millisecond) } else { time.Time{} }
	_ = t.conn.write_all(data, dl, has_dl, if timeout_ms > 0 { timeout_ms } else { 0 })!
}

// close terminates the underlying socket/TLS connection safely.
pub fn (mut t RawTransport) close() {
	t.close_mu.lock()
	if t.closed {
		t.close_mu.unlock()
		return
	}
	t.closed = true
	t.close_mu.unlock()

	if !isnil(t.tok) {
		t.tok.cancel()
		t.tok.clear_active_fd()
	}
	t.conn.close_all()
}

// is_closed reports whether `close()` has been called.
pub fn (mut t RawTransport) is_closed() bool {
	t.close_mu.lock()
	defer { t.close_mu.unlock() }
	return t.closed
}
