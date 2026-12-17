module http

import compress.deflate
import io
import net
import net.ssl
import os
import strconv
import strings
import sync
import time

#include "@VMODROOT/http/http_socket_native.h"

fn C.vulpi_http_set_nodelay(fd int)
fn C.vulpi_http_connect_fd(fd int, addr voidptr, addrlen u32, timeout_ms int, out_errno &int) int
fn C.vulpi_http_connect_start(fd int, addr voidptr, addrlen u32, out_errno &int) int
fn C.vulpi_http_connect_poll(fd int, timeout_ms int, out_errno &int) int
fn C.vulpi_http_wait_readable(fd int, timeout_ms int) int
fn C.vulpi_http_socket_is_idle_alive(fd int) int

const default_connect_timeout_ms = 10_000
const default_max_response_headers = 512
const default_max_header_bytes = 64 * 1024
const default_max_redirects = 10
const pool_idle_ttl = 15 * time.second
const pool_max_per_key = 4
const pool_max_total = 32

struct ParsedHttpUrl {
	scheme         string
	host           string
	bracketed_host string
	port           u16
	default_port   bool
	request_target string
	raw_url        string
}

struct TransportConn {
mut:
	tcp    &net.TcpConn = unsafe { nil }
	ssl    &ssl.SSLConn = unsafe { nil }
	is_tls bool
	fd     int          = -1
	tok    &StreamToken = unsafe { nil }
}

fn (mut c TransportConn) set_io_timeout(dur time.Duration) {
	d := if dur <= 0 { time.millisecond } else { dur }
	if c.is_tls && !isnil(c.ssl) {
		c.ssl.set_read_timeout(d)
		c.ssl.set_write_timeout(d)
	} else if !isnil(c.tcp) {
		c.tcp.set_read_timeout(d)
		c.tcp.set_write_timeout(d)
	}
}

fn (mut c TransportConn) read(mut buf []u8, deadline time.Time) !int {
	for {
		if !isnil(c.tok) {
			mut mt := unsafe { c.tok }
			if mt.is_cancelled() {
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		rem := deadline - time.now()
		if rem <= 0 {
			return error_with_code('vulpi.plugins.http: request timed out', -26624)
		}
		$if windows {
			if !isnil(c.tok) {
				slice := if rem > 50 * time.millisecond {
					50 * time.millisecond
				} else {
					rem
				}
				if c.is_tls && !isnil(c.ssl) {
					c.set_io_timeout(slice)
					n := c.ssl.read(mut buf) or {
						if err is io.Eof {
							mut mt := unsafe { c.tok }
							if mt.is_cancelled() {
								return error('vulpi.plugins.http: stream cancelled')
							}
							return 0
						}
						mut mt := unsafe { c.tok }
						if mt.is_cancelled() {
							return error('vulpi.plugins.http: stream cancelled')
						}
						if err.code() == -26624 || err.msg().contains('timed out')
							|| err.msg().contains('MBEDTLS_ERR_SSL_TIMEOUT') {
							if time.now() < deadline {
								continue
							}
						}
						return error(format_tls_error(err))
					}
					return n
				}
				if c.fd >= 0 {
					slice_ms := int(slice.milliseconds())
					ready := C.vulpi_http_wait_readable(c.fd, if slice_ms > 0 {
						slice_ms
					} else {
						1
					})
					if ready == 0 {
						continue
					}
					if ready < 0 {
						mut mt := unsafe { c.tok }
						if mt.is_cancelled() {
							return error('vulpi.plugins.http: stream cancelled')
						}
						return error('vulpi.plugins.http: socket wait failed')
					}
					mut mt := unsafe { c.tok }
					if mt.is_cancelled() {
						return error('vulpi.plugins.http: stream cancelled')
					}
				}
				c.set_io_timeout(rem)
				n := c.tcp.read(mut buf) or {
					if err is io.Eof {
						mut mt := unsafe { c.tok }
						if mt.is_cancelled() {
							return error('vulpi.plugins.http: stream cancelled')
						}
						return 0
					}
					mut mt := unsafe { c.tok }
					if mt.is_cancelled() {
						return error('vulpi.plugins.http: stream cancelled')
					}
					return err
				}
				return n
			}
		}
		c.set_io_timeout(rem)
		if c.is_tls && !isnil(c.ssl) {
			n := c.ssl.read(mut buf) or {
				if err is io.Eof {
					return 0
				}
				return error(format_tls_error(err))
			}
			return n
		}
		n := c.tcp.read(mut buf) or {
			if err is io.Eof {
				return 0
			}
			return err
		}
		return n
	}
	return error('vulpi.plugins.http: read loop exited unexpectedly')
}

fn (mut c TransportConn) write_all(data []u8, deadline time.Time) !int {
	if data.len == 0 {
		return 0
	}
	mut total := 0
	for total < data.len {
		rem := deadline - time.now()
		if rem <= 0 {
			return error_with_code('vulpi.plugins.http: request timed out', -26624)
		}
		c.set_io_timeout(rem)
		if c.is_tls && !isnil(c.ssl) {
			n := c.ssl.write(data[total..]) or { return error(format_tls_error(err)) }
			if n <= 0 {
				return error('vulpi.plugins.http: TLS write returned ${n}')
			}
			total += n
		} else {
			n := c.tcp.write(data[total..])!
			if n <= 0 {
				return error('vulpi.plugins.http: TCP write returned ${n}')
			}
			total += n
		}
	}
	return total
}

fn (mut c TransportConn) last_write_sent() int {
	if c.is_tls && !isnil(c.ssl) {
		return c.ssl.last_write_sent
	}
	if !isnil(c.tcp) {
		return c.tcp.last_write_sent
	}
	return -1
}

fn (mut c TransportConn) close_all() {
	if c.is_tls && !isnil(c.ssl) {
		c.ssl.shutdown() or {}
		c.ssl = unsafe { nil }
	}
	if !isnil(c.tcp) {
		c.tcp.close() or {}
		c.tcp = unsafe { nil }
	}
	c.fd = -1
}

struct PooledEntry {
mut:
	conn      TransportConn
	last_used time.Time
}

@[heap]
struct HttpConnPool {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	buckets map[string][]PooledEntry
}

const g_http_pool = &HttpConnPool{
	mu: sync.new_mutex()
}

fn pool_key(scheme string, host string, port u16, proxy_key string, validate_tls bool) string {
	return '${scheme}|${host.to_lower()}|${port}|${proxy_key}|${validate_tls}'
}

fn pool_total_count(buckets map[string][]PooledEntry) int {
	mut total := 0
	for _, list in buckets {
		total += list.len
	}
	return total
}

fn pool_take(key string) ?TransportConn {
	mut pool := unsafe { g_http_pool }
	now := time.now()
	mut stale := []TransportConn{}
	mut picked := ?TransportConn(none)

	pool.mu.lock()
	if mut list := pool.buckets[key] {
		mut kept := []PooledEntry{}
		for i := list.len - 1; i >= 0; i-- {
			entry := list[i]
			if (now - entry.last_used) <= pool_idle_ttl
				&& C.vulpi_http_socket_is_idle_alive(entry.conn.fd) == 1 {
				if picked == none {
					picked = entry.conn
				} else {
					kept << entry
				}
			} else {
				stale << entry.conn
			}
		}
		if kept.len == 0 {
			pool.buckets.delete(key)
		} else {
			kept.reverse_in_place()
			pool.buckets[key] = kept
		}
	}
	pool.mu.unlock()

	for mut sc in stale {
		sc.close_all()
	}
	return picked
}

fn pool_put(key string, mut conn TransportConn) {
	if conn.fd < 0 || C.vulpi_http_socket_is_idle_alive(conn.fd) != 1 {
		conn.close_all()
		return
	}
	mut pool := unsafe { g_http_pool }
	now := time.now()
	mut evicted := []TransportConn{}

	pool.mu.lock()
	// Purge expired entries across all buckets.
	mut del_keys := []string{}
	for k, list in pool.buckets {
		mut fresh := []PooledEntry{}
		for item in list {
			if (now - item.last_used) <= pool_idle_ttl {
				fresh << item
			} else {
				evicted << item.conn
			}
		}
		if fresh.len == 0 {
			del_keys << k
		} else {
			pool.buckets[k] = fresh
		}
	}
	for dk in del_keys {
		pool.buckets.delete(dk)
	}

	mut bucket := pool.buckets[key] or { []PooledEntry{} }
	if bucket.len >= pool_max_per_key {
		evicted << bucket[0].conn
		bucket.delete(0)
	}
	if pool_total_count(pool.buckets) >= pool_max_total {
		pool.mu.unlock()
		for mut ec in evicted {
			ec.close_all()
		}
		conn.close_all()
		return
	}
	bucket << PooledEntry{
		conn:      conn
		last_used: now
	}
	pool.buckets[key] = bucket
	pool.mu.unlock()

	for mut ec in evicted {
		ec.close_all()
	}
}

// parse_http_url parses an HTTP/HTTPS URL while preserving the raw path and
// raw `?query` verbatim (never re-encoding query bytes) and supporting
// bracketed IPv6 literals such as `http://[::1]:11434/path?a=1`.
fn parse_http_url(raw_url string, strip_fragment bool) !ParsedHttpUrl {
	mut trimmed := raw_url.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.http: url must not be empty')
	}
	for ch in trimmed {
		if ch < 0x20 || ch == 0x7f {
			return error('vulpi.plugins.http: url contains control character')
		}
	}
	if hash_idx := trimmed.index('#') {
		if !strip_fragment {
			return error('vulpi.plugins.http: url fragment denied: "${redact_url(raw_url)}"')
		}
		trimmed = trimmed[..hash_idx]
	}
	sep := trimmed.index('://') or {
		return error('vulpi.plugins.http: invalid url "${redact_url(raw_url)}": missing scheme')
	}
	scheme := trimmed[..sep].to_lower()
	if scheme != 'http' && scheme != 'https' {
		return error('vulpi.plugins.http: url scheme denied: "${trimmed[..sep]}"')
	}
	after_scheme := trimmed[sep + 3..]
	if after_scheme == '' {
		return error('vulpi.plugins.http: url host must not be empty: "${redact_url(raw_url)}"')
	}
	mut auth_end := after_scheme.len
	for i, ch in after_scheme {
		if ch == `/` || ch == `?` {
			auth_end = i
			break
		}
	}
	authority := after_scheme[..auth_end]
	if authority.contains('@') {
		return error('vulpi.plugins.http: url credentials denied: "${redact_url(raw_url)}"')
	}
	if authority == '' {
		return error('vulpi.plugins.http: url host must not be empty: "${redact_url(raw_url)}"')
	}
	def_port := if scheme == 'https' { u16(443) } else { u16(80) }
	host, port := parse_host_and_port(authority, def_port)!
	bracketed := if host.contains(':') { '[${host}]' } else { host }

	mut req_target := after_scheme[auth_end..]
	if req_target == '' {
		req_target = '/'
	} else if req_target.starts_with('?') {
		req_target = '/' + req_target
	}
	return ParsedHttpUrl{
		scheme:         scheme
		host:           host
		bracketed_host: bracketed
		port:           port
		default_port:   port == def_port
		request_target: req_target
		raw_url:        trimmed
	}
}

fn parse_host_and_port(authority string, default_port u16) !(string, u16) {
	if authority.starts_with('[') {
		close_idx := authority.index(']') or {
			return error('vulpi.plugins.http: invalid IPv6 host authority "${authority}"')
		}
		host := authority[1..close_idx].trim_space()
		if host == '' || !host.contains(':') {
			return error('vulpi.plugins.http: invalid IPv6 literal "${authority}"')
		}
		rest := authority[close_idx + 1..]
		if rest == '' {
			return host, default_port
		}
		if !rest.starts_with(':') {
			return error('vulpi.plugins.http: invalid authority suffix "${authority}"')
		}
		port_str := rest[1..]
		port_num := strconv.parse_uint(port_str, 10, 16) or {
			return error('vulpi.plugins.http: invalid port "${port_str}"')
		}
		if port_num == 0 {
			return error('vulpi.plugins.http: port must be > 0')
		}
		return host, u16(port_num)
	}
	if colon := authority.last_index(':') {
		if authority.index(':') or { -1 } != colon {
			return error('vulpi.plugins.http: unbracketed IPv6 literal must use brackets: "${authority}"')
		}
		host := authority[..colon].trim_space()
		if host == '' {
			return error('vulpi.plugins.http: url host must not be empty')
		}
		port_str := authority[colon + 1..]
		port_num := strconv.parse_uint(port_str, 10, 16) or {
			return error('vulpi.plugins.http: invalid port "${port_str}"')
		}
		if port_num == 0 {
			return error('vulpi.plugins.http: port must be > 0')
		}
		return host, u16(port_num)
	}
	return authority.trim_space(), default_port
}

fn (u ParsedHttpUrl) host_header() string {
	if u.default_port {
		return u.bracketed_host
	}
	return '${u.bracketed_host}:${u.port}'
}

fn (u ParsedHttpUrl) dial_address() string {
	return '${u.bracketed_host}:${u.port}'
}

fn (u ParsedHttpUrl) absolute_uri() string {
	if u.default_port {
		return '${u.scheme}://${u.bracketed_host}${u.request_target}'
	}
	return '${u.scheme}://${u.bracketed_host}:${u.port}${u.request_target}'
}

fn (u ParsedHttpUrl) origin_key() string {
	return '${u.scheme}://${u.bracketed_host.to_lower()}:${u.port}'
}

fn format_tls_error(err IError) string {
	mut code := err.code()
	msg := err.msg()
	if code == 0 {
		if idx := msg.last_index('ret: ') {
			parsed := msg[idx + 5..].trim_space().int()
			if parsed != 0 {
				code = parsed
			}
		}
	}
	match code {
		-9984 { // -0x2700 MBEDTLS_ERR_X509_CERT_VERIFY_FAILED
			return 'TLS certificate verification failed: untrusted, expired, or hostname mismatch (ret: -9984)'
		}
		-28288, -30592 { // BAD_PROTOCOL_VERSION / FATAL_ALERT_MESSAGE
			return 'TLS handshake failed: protocol version or alert rejected by peer (ret: ${code})'
		}
		-29184 { // MBEDTLS_ERR_SSL_CONN_EOF
			return 'TLS connection closed unexpectedly (EOF, ret: -29184)'
		}
		-26624 { // MBEDTLS_ERR_SSL_TIMEOUT
			return 'TLS operation timed out (ret: -26624)'
		}
		-80 { // MBEDTLS_ERR_NET_CONN_RESET
			return 'TLS connection reset by peer (ret: -80)'
		}
		-76, -78 { // MBEDTLS_ERR_NET_RECV_FAILED / SEND_FAILED
			return 'TLS socket I/O failed (ret: ${code})'
		}
		else {
			if code != 0 {
				return 'TLS error (ret: ${code}): ${msg}'
			}
			return msg
		}
	}
}

fn dial_tcp_with_deadline(dial_addr string, connect_deadline time.Time, tok &StreamToken) !&net.TcpConn {
	addrs := net.resolve_ipaddrs(dial_addr, .unspec, .tcp) or {
		return error('vulpi.plugins.http: DNS resolution failed for "${dial_addr}": ${err.msg()}')
	}
	if addrs.len == 0 {
		return error('vulpi.plugins.http: no addresses resolved for "${dial_addr}"')
	}
	mut last_err := ''
	for addr in addrs {
		if !isnil(tok) {
			mut mt := unsafe { tok }
			if mt.is_cancelled() {
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		rem_ms := int((connect_deadline - time.now()).milliseconds())
		if rem_ms <= 0 {
			return error('vulpi.plugins.http: TCP connect timed out')
		}
		mut s := net.new_tcp_socket(addr.family()) or {
			last_err = err.msg()
			continue
		}
		if !isnil(tok) {
			mut mt := unsafe { tok }
			mt.set_active_fd(s.handle)
			if mt.is_cancelled() {
				mt.clear_active_fd()
				net.shutdown(s.handle)
				net.close(s.handle) or {}
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		net.set_blocking(s.handle, false) or {
			if !isnil(tok) {
				mut mt := unsafe { tok }
				mt.clear_active_fd()
			}
			net.shutdown(s.handle)
			net.close(s.handle) or {}
			last_err = err.msg()
			continue
		}
		mut err_no := 0
		mut rc := 0
		$if windows {
			if !isnil(tok) {
				rc = unsafe { C.vulpi_http_connect_start(s.handle, voidptr(&addr), addr.len(), &err_no) }
				if rc > 0 {
					for {
						mut mt := unsafe { tok }
						if mt.is_cancelled() {
							rc = -3
							break
						}
						cur_rem := int((connect_deadline - time.now()).milliseconds())
						if cur_rem <= 0 {
							rc = -2
							break
						}
						slice_ms := if cur_rem > 50 { 50 } else { cur_rem }
						rc = unsafe { C.vulpi_http_connect_poll(s.handle, slice_ms, &err_no) }
						if rc != -2 {
							break
						}
					}
				}
			} else {
				rc = unsafe { C.vulpi_http_connect_fd(s.handle, voidptr(&addr), addr.len(), rem_ms, &err_no) }
			}
		} $else {
			rc = unsafe { C.vulpi_http_connect_fd(s.handle, voidptr(&addr), addr.len(), rem_ms, &err_no) }
		}
		if rc != 0 {
			if !isnil(tok) {
				mut mt := unsafe { tok }
				mt.clear_active_fd()
			}
			net.shutdown(s.handle)
			net.close(s.handle) or {}
			if !isnil(tok) && tok.is_cancelled() {
				return error('vulpi.plugins.http: stream cancelled')
			}
			if rc == -2 {
				return error('vulpi.plugins.http: TCP connect timed out')
			}
			last_err = $if windows {
				'connect failed (wsa=${err_no})'
			} $else {
				os.posix_get_error_msg(err_no)
			}
			continue
		}
		net.set_blocking(s.handle, true) or {
			if !isnil(tok) {
				mut mt := unsafe { tok }
				mt.clear_active_fd()
			}
			net.shutdown(s.handle)
			net.close(s.handle) or {}
			last_err = err.msg()
			continue
		}
		C.vulpi_http_set_nodelay(s.handle)
		mut conn := &net.TcpConn{
			sock:          s
			read_timeout:  time.Duration(rem_ms) * time.millisecond
			write_timeout: time.Duration(rem_ms) * time.millisecond
			is_blocking:   true
		}
		conn.set_read_timeout(time.Duration(rem_ms) * time.millisecond)
		return conn
	}
	return error('vulpi.plugins.http: connect failed for "${dial_addr}": ${last_err}')
}

fn upgrade_tls_with_deadline(mut tcp net.TcpConn, sni_host string, connect_deadline time.Time, validate bool) !&ssl.SSLConn {
	rem := connect_deadline - time.now()
	if rem <= 0 {
		return error('vulpi.plugins.http: TLS connect timed out')
	}
	tcp.set_read_timeout(rem)
	tcp.set_write_timeout(rem)

	mut verify_val := ''
	mut in_mem := false
	if validate {
		verify_val, in_mem = resolve_system_ca_bundle()!
	}
	mut ssl_conn := ssl.new_ssl_conn(
		validate:               validate
		verify:                 verify_val
		in_memory_verification: in_mem
		read_timeout:           rem
		write_timeout:          rem
		alpn_protocols:         ['http/1.1']
	) or { return error(format_tls_error(err)) }

	ssl_conn.connect(mut tcp, sni_host) or {
		return error(format_tls_error(err))
	}
	return ssl_conn
}

struct ConnReader {
mut:
	conn    TransportConn
	buf     []u8
	pending []u8
}

fn (mut r ConnReader) read_more(deadline time.Time) !int {
	n := r.conn.read(mut r.buf, deadline)!
	if n > 0 {
		r.pending << r.buf[..n]
	}
	return n
}

fn (mut r ConnReader) read_head_bytes(deadline time.Time, max_header_bytes int) ![]u8 {
	for {
		if r.pending.len >= 4 {
			if idx := find_header_end(r.pending) {
				head := r.pending[..idx].clone()
				r.pending = r.pending[idx + 4..].clone()
				return head
			}
		}
		if r.pending.len > max_header_bytes {
			return error('vulpi.plugins.http: response headers exceed ${max_header_bytes} bytes')
		}
		n := r.read_more(deadline)!
		if n == 0 {
			if r.pending.len == 0 {
				return error('vulpi.plugins.http: connection closed before response headers')
			}
			return error('vulpi.plugins.http: incomplete response headers before EOF')
		}
	}
	return error('vulpi.plugins.http: failed reading response headers')
}

fn (mut r ConnReader) read_line_crlf(deadline time.Time, max_len int) !string {
	for {
		for i := 0; i + 1 < r.pending.len; i++ {
			if r.pending[i] == `\r` && r.pending[i + 1] == `\n` {
				line := r.pending[..i].bytestr()
				r.pending = r.pending[i + 2..].clone()
				return line
			}
		}
		if r.pending.len > max_len {
			return error('vulpi.plugins.http: chunk header line exceeds limit')
		}
		n := r.read_more(deadline)!
		if n == 0 {
			return error('vulpi.plugins.http: unexpected EOF in chunked stream')
		}
	}
	return error('vulpi.plugins.http: failed reading chunk line')
}

fn (mut r ConnReader) read_exact_chunk(want int, deadline time.Time) ![]u8 {
	if want == 0 {
		return []u8{}
	}
	for r.pending.len < want {
		n := r.read_more(deadline)!
		if n == 0 {
			return error('vulpi.plugins.http: unexpected EOF while reading chunk')
		}
	}
	out := r.pending[..want].clone()
	r.pending = r.pending[want..].clone()
	return out
}

fn (mut r ConnReader) read_any(deadline time.Time) ![]u8 {
	if r.pending.len > 0 {
		out := r.pending.clone()
		r.pending.clear()
		return out
	}
	n := r.conn.read(mut r.buf, deadline)!
	if n == 0 {
		return []u8{}
	}
	return r.buf[..n].clone()
}

fn find_header_end(buf []u8) ?int {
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

fn parse_response_head(head_bytes []u8, max_headers int) !(int, string, [][2]string, map[string]string) {
	raw := head_bytes.bytestr()
	lines := raw.split('\r\n')
	if lines.len == 0 {
		return error('vulpi.plugins.http: empty HTTP response')
	}
	status_line := lines[0]
	if !status_line.starts_with('HTTP/1.') {
		return error('vulpi.plugins.http: response does not start with HTTP/1.x: "${redact_secrets(status_line)}"')
	}
	sp1 := status_line.index(' ') or {
		return error('vulpi.plugins.http: malformed status line')
	}
	after_ver := status_line[sp1 + 1..].trim_left(' ')
	mut sp2 := after_ver.index(' ') or { after_ver.len }
	code_str := after_ver[..sp2]
	if code_str.len != 3 || !is_all_digits(code_str) {
		return error('vulpi.plugins.http: invalid HTTP status code "${code_str}"')
	}
	status_code := code_str.int()
	status_text := if sp2 < after_ver.len {
		after_ver[sp2 + 1..].trim_space()
	} else {
		''
	}

	mut raw_headers := [][2]string{cap: lines.len}
	mut hdr_map := map[string]string{}
	for i := 1; i < lines.len; i++ {
		line := lines[i]
		if line == '' {
			continue
		}
		if raw_headers.len >= max_headers {
			return error('vulpi.plugins.http: response exceeded max_response_headers (${max_headers})')
		}
		colon := line.index(':') or {
			return error('vulpi.plugins.http: malformed response header line')
		}
		name := line[..colon].trim_space().to_lower()
		val := line[colon + 1..].trim(' \t')
		if name == '' {
			return error('vulpi.plugins.http: empty response header name')
		}
		raw_headers << [name, val]!
		if existing := hdr_map[name] {
			hdr_map[name] = '${existing}, ${val}'
		} else {
			hdr_map[name] = val
		}
	}
	return status_code, status_text, raw_headers, hdr_map
}

fn strip_compression_headers(raw_in [][2]string) ([][2]string, map[string]string) {
	mut raw_out := [][2]string{cap: raw_in.len}
	mut map_out := map[string]string{}
	for pair in raw_in {
		k := pair[0].to_lower()
		if k == 'content-encoding' || k == 'content-length' {
			continue
		}
		raw_out << pair
		if existing := map_out[k] {
			map_out[k] = '${existing}, ${pair[1]}'
		} else {
			map_out[k] = pair[1]
		}
	}
	return raw_out, map_out
}

fn build_http1_request_bytes(method HttpMethod, target ParsedHttpUrl, proxy ProxyEndpoint, headers map[string]string, raw_headers [][2]string, body string, disable_keep_alive bool, advertise_encoding bool) []u8 {
	method_str := method_to_wire(method)
	req_target := if proxy.enabled && target.scheme == 'http' {
		target.absolute_uri()
	} else {
		target.request_target
	}

	mut sb := strings.new_builder(512 + body.len)
	sb.write_string('${method_str} ${req_target} HTTP/1.1\r\n')

	mut has_host := false
	mut has_conn := false
	mut has_cl := false
	mut has_te := false
	mut has_ae := false
	mut has_proxy_auth := false

	mut emit_pairs := [][2]string{}
	if raw_headers.len > 0 {
		for pair in raw_headers {
			emit_pairs << pair
		}
		for k, v in headers {
			if !has_pair_ci(emit_pairs, k) {
				emit_pairs << [k, v]!
			}
		}
	} else {
		for k, v in headers {
			emit_pairs << [k, v]!
		}
	}

	for pair in emit_pairs {
		low := pair[0].to_lower()
		if low == 'host' {
			has_host = true
		} else if low == 'connection' {
			has_conn = true
		} else if low == 'content-length' {
			has_cl = true
		} else if low == 'transfer-encoding' {
			has_te = true
		} else if low == 'accept-encoding' {
			has_ae = true
		} else if low == 'proxy-authorization' {
			has_proxy_auth = true
		}
		sb.write_string('${pair[0]}: ${pair[1]}\r\n')
	}

	if !has_host {
		sb.write_string('Host: ${target.host_header()}\r\n')
	}
	if !has_conn {
		conn_val := if disable_keep_alive { 'close' } else { 'keep-alive' }
		sb.write_string('Connection: ${conn_val}\r\n')
	}
	if advertise_encoding && !has_ae {
		sb.write_string('Accept-Encoding: gzip, deflate\r\n')
	}
	if proxy.enabled && target.scheme == 'http' && !has_proxy_auth {
		pa := proxy_auth_header_value(proxy)
		if pa != '' {
			sb.write_string('Proxy-Authorization: ${pa}\r\n')
		}
	}
	if !has_cl && !has_te {
		if body.len > 0 || method in [.post, .put, .patch] {
			sb.write_string('Content-Length: ${body.len}\r\n')
		}
	}
	sb.write_string('\r\n')
	if body.len > 0 {
		sb.write_string(body)
	}
	return sb.str().bytes()
}

fn has_pair_ci(pairs [][2]string, key string) bool {
	low := key.to_lower()
	for p in pairs {
		if p[0].to_lower() == low {
			return true
		}
	}
	return false
}

fn method_to_wire(m HttpMethod) string {
	return match m {
		.get { 'GET' }
		.post { 'POST' }
		.put { 'PUT' }
		.delete { 'DELETE' }
		.patch { 'PATCH' }
		.head { 'HEAD' }
		.options { 'OPTIONS' }
	}
}

fn is_idempotent_method(m HttpMethod) bool {
	return m in [.get, .head, .put, .delete, .options]
}

fn parse_content_length_strict(raw_headers [][2]string) !(bool, u64) {
	mut found := false
	mut val := u64(0)
	for pair in raw_headers {
		if pair[0] == 'content-length' {
			s := pair[1].trim_space()
			if s == '' || !is_all_digits(s) {
				return error('vulpi.plugins.http: invalid Content-Length header "${s}"')
			}
			parsed := strconv.parse_uint(s, 10, 64) or {
				return error('vulpi.plugins.http: Content-Length out of range "${s}"')
			}
			if found && parsed != val {
				return error('vulpi.plugins.http: conflicting Content-Length headers')
			}
			found = true
			val = parsed
		}
	}
	return found, val
}

fn is_chunked_encoding(raw_headers [][2]string) bool {
	for pair in raw_headers {
		if pair[0] == 'transfer-encoding' && pair[1].to_lower().contains('chunked') {
			return true
		}
	}
	return false
}

fn server_wants_close(raw_headers [][2]string) bool {
	for pair in raw_headers {
		if pair[0] == 'connection' && pair[1].to_lower().contains('close') {
			return true
		}
	}
	return false
}

fn decompress_body_bytes(encoding string, raw []u8, limit u64) ![]u8 {
	enc := encoding.trim_space().to_lower()
	if raw.len == 0 {
		return raw
	}
	decoded := if enc == 'gzip' || enc == 'x-gzip' {
		if raw.len < 18 {
			return error('vulpi.plugins.http: truncated gzip response body')
		}
		deflate.decompress_gzip(raw) or {
			return error('vulpi.plugins.http: gzip decompression failed: ${err.msg()}')
		}
	} else if enc == 'deflate' {
		if raw.len < 2 {
			return error('vulpi.plugins.http: truncated deflate response body')
		}
		deflate.decompress(raw) or {
			return error('vulpi.plugins.http: deflate decompression failed: ${err.msg()}')
		}
	} else {
		raw
	}
	if limit > 0 && u64(decoded.len) > limit {
		return error('vulpi.plugins.http: decompressed response body of ${decoded.len} bytes exceeds max_bytes ${limit}')
	}
	return decoded
}

fn read_response_body_stream(mut reader ConnReader, method HttpMethod, status_code int, raw_headers [][2]string, limit u64, deadline time.Time, tok &StreamToken, on_chunk fn ([]u8) !) !(bool, u64) {
	if method == .head || status_code in [204, 304] || (status_code >= 100 && status_code < 200) {
		return !server_wants_close(raw_headers), u64(0)
	}
	chunked := is_chunked_encoding(raw_headers)
	has_cl, cl_val := parse_content_length_strict(raw_headers)!
	if has_cl && !chunked && limit > 0 && cl_val > limit {
		return error('vulpi.plugins.http: response body of ${cl_val} bytes exceeds max_bytes ${limit}')
	}

	mut total := u64(0)
	if chunked {
		for {
			if !isnil(tok) {
				mut mt := unsafe { tok }
				if mt.is_cancelled() {
					return error('vulpi.plugins.http: stream cancelled')
				}
			}
			size_line := reader.read_line_crlf(deadline, 4096)!
			size_hex := size_line.all_before(';').trim_space()
			if size_hex == '' {
				return error('vulpi.plugins.http: empty chunk size')
			}
			chunk_len_u64 := strconv.parse_uint(size_hex, 16, 64) or {
				return error('vulpi.plugins.http: invalid chunk size "${size_hex}"')
			}
			if chunk_len_u64 == 0 {
				// Consume optional trailers up to empty line.
				for {
					tr := reader.read_line_crlf(deadline, 8192)!
					if tr == '' {
						break
					}
				}
				return !server_wants_close(raw_headers), total
			}
			if limit > 0 && (chunk_len_u64 > limit || total + chunk_len_u64 > limit) {
				return error('vulpi.plugins.http: response body exceeds max_bytes ${limit}')
			}
			mut rem := chunk_len_u64
			for rem > 0 {
				if !isnil(tok) {
					mut mt := unsafe { tok }
					if mt.is_cancelled() {
						return error('vulpi.plugins.http: stream cancelled')
					}
				}
				step := if rem > 65536 { 65536 } else { int(rem) }
				part := reader.read_exact_chunk(step, deadline)!
				total += u64(part.len)
				on_chunk(part)!
				rem -= u64(part.len)
			}
			crlf := reader.read_exact_chunk(2, deadline)!
			if crlf.len != 2 || crlf[0] != `\r` || crlf[1] != `\n` {
				return error('vulpi.plugins.http: missing CRLF after chunk payload')
			}
		}
	} else if has_cl {
		mut rem := cl_val
		for rem > 0 {
			if !isnil(tok) {
				mut mt := unsafe { tok }
				if mt.is_cancelled() {
					return error('vulpi.plugins.http: stream cancelled')
				}
			}
			piece := reader.read_any(deadline)!
			if piece.len == 0 {
				return error('vulpi.plugins.http: unexpected EOF before Content-Length satisfied')
			}
			mut take := piece.clone()
			if u64(piece.len) > rem {
				take = piece[..int(rem)].clone()
			}
			total += u64(take.len)
			if limit > 0 && total > limit {
				return error('vulpi.plugins.http: response body of ${total} bytes exceeds max_bytes ${limit}')
			}
			on_chunk(take)!
			rem -= u64(take.len)
		}
		return !server_wants_close(raw_headers), total
	} else {
		// Read until EOF.
		for {
			if !isnil(tok) {
				mut mt := unsafe { tok }
				if mt.is_cancelled() {
					return error('vulpi.plugins.http: stream cancelled')
				}
			}
			piece := reader.read_any(deadline)!
			if !isnil(tok) {
				mut mt := unsafe { tok }
				if mt.is_cancelled() {
					return error('vulpi.plugins.http: stream cancelled')
				}
			}
			if piece.len == 0 {
				break
			}
			total += u64(piece.len)
			if limit > 0 && total > limit {
				return error('vulpi.plugins.http: response body of ${total} bytes exceeds max_bytes ${limit}')
			}
			on_chunk(piece)!
		}
		return false, total
	}
	return false, total
}

struct HopResponse {
	status_code int
	status_text string
	headers     map[string]string
	raw_headers [][2]string
	body        []u8
}

fn (c HttpClient) execute_single_hop(target ParsedHttpUrl, method HttpMethod, headers map[string]string, raw_headers [][2]string, body string, limit u64, deadline time.Time, connect_timeout_ms int, max_hdrs int, max_hdr_bytes int, raw_compressed bool, proxy_override string, mut tok StreamToken, on_head ?fn (int, string, map[string]string, [][2]string) !, on_chunk ?fn ([]u8) !) !HopResponse {
	proxy := resolve_proxy_for_url(c, target, proxy_override)!
	if proxy.enabled && proxy.scheme == 'https' && target.scheme == 'https' {
		return error('vulpi.plugins.http: HTTPS target over HTTPS proxy (nested TLS CONNECT tunnel) is not supported')
	}
	proxy_key := if proxy.enabled { proxy.raw_url } else { '' }
	validate_tls := !c.insecure_skip_tls_verify
	pkey := pool_key(target.scheme, target.host, target.port, proxy_key, validate_tls)
	can_pool := !c.disable_keep_alive

	advertise_enc := c.auto_decompress && !raw_compressed
	wire_req := build_http1_request_bytes(method, target, proxy, headers, raw_headers,
		body, c.disable_keep_alive, advertise_enc)

	for attempt := 0; attempt < 2; attempt++ {
		if !isnil(tok) && tok.is_cancelled() {
			return error('vulpi.plugins.http: stream cancelled')
		}
		mut reused := false
		mut conn := TransportConn{}
		if attempt == 0 && can_pool {
			if pooled := pool_take(pkey) {
				conn = pooled
				reused = true
			}
		}
		if !reused {
			conn_budget_ms := if connect_timeout_ms > 0 {
				connect_timeout_ms
			} else {
				default_connect_timeout_ms
			}
			rem_req_ms := int((deadline - time.now()).milliseconds())
			if rem_req_ms <= 0 {
				return error('vulpi.plugins.http: request timed out')
			}
			eff_conn_ms := if rem_req_ms < conn_budget_ms { rem_req_ms } else { conn_budget_ms }
			conn_deadline := time.now().add(i64(eff_conn_ms) * time.millisecond)

			if proxy.enabled {
				proxy_addr := if proxy.host.contains(':') {
					'[${proxy.host}]:${proxy.port}'
				} else {
					'${proxy.host}:${proxy.port}'
				}
				mut tcp := dial_tcp_with_deadline(proxy_addr, conn_deadline, tok)!
				if !isnil(tok) {
					tok.set_active_fd(tcp.sock.handle)
				}
				if proxy.scheme == 'https' {
					ssl_p := upgrade_tls_with_deadline(mut tcp, proxy.host, conn_deadline,
						validate_tls) or {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						tcp.close() or {}
						return err
					}
					conn = TransportConn{
						tcp:    tcp
						ssl:    ssl_p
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
				if target.scheme == 'https' {
					if conn.is_tls {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						conn.close_all()
						return error('vulpi.plugins.http: HTTPS target over HTTPS proxy (nested TLS CONNECT tunnel) is not supported')
					}
					establish_proxy_connect_tunnel(mut conn, target, proxy, conn_deadline,
						max_hdr_bytes) or {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						conn.close_all()
						return err
					}
					ssl_t := upgrade_tls_with_deadline(mut conn.tcp, target.host, conn_deadline,
						validate_tls) or {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						conn.close_all()
						return err
					}
					conn.ssl = ssl_t
					conn.is_tls = true
				}
			} else {
				mut tcp := dial_tcp_with_deadline(target.dial_address(), conn_deadline,
					tok)!
				if !isnil(tok) {
					tok.set_active_fd(tcp.sock.handle)
				}
				if target.scheme == 'https' {
					ssl_c := upgrade_tls_with_deadline(mut tcp, target.host, conn_deadline,
						validate_tls) or {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						tcp.close() or {}
						return err
					}
					conn = TransportConn{
						tcp:    tcp
						ssl:    ssl_c
						is_tls: true
						fd:     tcp.sock.handle
					}
				} else {
					conn = TransportConn{
						tcp:    tcp
						is_tls: false
						fd:     tcp.sock.handle
					}
				}
			}
		} else if !isnil(tok) {
			tok.set_active_fd(conn.fd)
		}
		if !isnil(tok) {
			conn.tok = unsafe { tok }
		}

		mut keep_for_pool := false
		conn.write_all(wire_req, deadline) or {
			sent := conn.last_write_sent()
			if !isnil(tok) {
				tok.clear_active_fd()
			}
			conn.close_all()
			if reused && attempt == 0 && (is_idempotent_method(method) || sent == 0)
				&& (isnil(tok) || !tok.is_cancelled()) {
				continue
			}
			return err
		}

		mut reader := ConnReader{
			conn: conn
			buf:  []u8{len: 16384}
		}
		mut status_code := 0
		mut status_text := ''
		mut resp_raw := [][2]string{}
		mut resp_map := map[string]string{}
		mut head_retry := false
		for {
			head_bytes := reader.read_head_bytes(deadline, max_hdr_bytes) or {
				if reused && attempt == 0 && is_idempotent_method(method)
					&& (isnil(tok) || !tok.is_cancelled()) {
					head_retry = true
					break
				}
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				conn.close_all()
				return err
			}
			sc, st, rh, hm := parse_response_head(head_bytes, max_hdrs) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				conn.close_all()
				return err
			}
			if sc >= 100 && sc < 200 && sc != 101 {
				continue
			}
			status_code = sc
			status_text = st
			resp_raw = rh.clone()
			resp_map = hm.clone()
			break
		}
		if head_retry {
			if !isnil(tok) {
				tok.clear_active_fd()
			}
			conn.close_all()
			continue
		}

		ce := header_value_ci(resp_map, 'content-encoding').to_lower()
		should_decompress := !raw_compressed && c.auto_decompress && !is_redirect_status(status_code)
			&& ce in ['gzip', 'x-gzip', 'deflate']
		mut emit_raw := resp_raw.clone()
		mut emit_map := resp_map.clone()
		if should_decompress {
			emit_raw, emit_map = strip_compression_headers(resp_raw)
		}

		if !is_redirect_status(status_code) {
			if head_cb := on_head {
				head_cb(status_code, status_text, emit_map, emit_raw) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return err
				}
			}
		}

		mut body_buf := []u8{}
		body_ptr := &body_buf
		is_redirect := is_redirect_status(status_code)
		can_reuse, _ := read_response_body_stream(mut reader, method, status_code, resp_raw,
			limit, deadline, tok, fn [should_decompress, is_redirect, on_chunk, body_ptr] (piece []u8) ! {
				if is_redirect {
					return
				}
				if should_decompress || on_chunk == none {
					unsafe {
						(*body_ptr) << piece
					}
					return
				}
				if cb := on_chunk {
					cb(piece)!
				}
			}) or {
			if !isnil(tok) {
				tok.clear_active_fd()
			}
			conn.close_all()
			return err
		}

		if !isnil(tok) {
			tok.clear_active_fd()
			if tok.is_cancelled() {
				conn.close_all()
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		if can_pool && can_reuse && reader.pending.len == 0 {
			keep_for_pool = true
		}
		if keep_for_pool {
			conn.tok = unsafe { nil }
			pool_put(pkey, mut conn)
		} else {
			conn.close_all()
		}

		if should_decompress {
			decoded := decompress_body_bytes(ce, body_buf, limit)!
			if cb := on_chunk {
				if decoded.len > 0 {
					cb(decoded)!
				}
				body_buf.clear()
			} else {
				body_buf = decoded.clone()
			}
		}

		return HopResponse{
			status_code: status_code
			status_text: status_text
			headers:     emit_map
			raw_headers: emit_raw
			body:        body_buf
		}
	}
	return error('vulpi.plugins.http: connection retry exhausted')
}

fn (c HttpClient) transport_request(opts RequestOptions, limit int) !HttpResponse {
	mut current_url := c.validate_url(opts.url)!
	validate_headers(opts.headers)!
	validate_raw_headers(opts.raw_headers)!
	// Check for `request_timeout_ms` vs `timeout_ms` on client.
	eff_req_timeout_ms := if opts.timeout_ms > 0 {
		opts.timeout_ms
	} else if c.request_timeout_ms > 0 && c.request_timeout_ms != default_timeout_ms
		&& c.timeout_ms == default_timeout_ms {
		c.request_timeout_ms
	} else {
		c.effective_timeout(0)
	}
	timeout_ms := eff_req_timeout_ms
	connect_ms := if opts.connect_timeout_ms > 0 {
		opts.connect_timeout_ms
	} else if c.connect_timeout_ms > 0 {
		c.connect_timeout_ms
	} else {
		default_connect_timeout_ms
	}
	max_hdrs := if opts.max_response_headers > 0 {
		opts.max_response_headers
	} else if c.max_response_headers > 0 {
		c.max_response_headers
	} else {
		default_max_response_headers
	}
	max_hdr_bytes := if opts.max_header_bytes > 0 {
		opts.max_header_bytes
	} else if c.max_header_bytes > 0 {
		c.max_header_bytes
	} else {
		default_max_header_bytes
	}
	deadline := time.now().add(i64(timeout_ms) * time.millisecond)

	mut cur_method := opts.method
	mut cur_headers := opts.headers.clone()
	mut cur_raw_headers := opts.raw_headers.clone()
	encoded_body, extra_ct := encode_request_body(opts.body, opts.body_v2)!
	if extra_ct != '' && !has_header_ci(cur_headers, 'content-type')
		&& !has_pair_ci(cur_raw_headers, 'content-type') {
		cur_headers['Content-Type'] = extra_ct
	}
	mut cur_body := encoded_body
	max_hops := if opts.max_redirects > 0 {
		opts.max_redirects
	} else if c.max_redirects > 0 {
		c.max_redirects
	} else {
		default_max_redirects
	}
	mut tok := &StreamToken{
		mu: sync.new_mutex()
	}

	eff_redir := c.effective_redirect_policy(opts.redirect_policy)
	for hop := 0; hop <= max_hops; hop++ {
		parsed := parse_http_url(current_url, c.strip_url_fragment)!
		hop_resp := c.execute_single_hop(parsed, cur_method, cur_headers, cur_raw_headers,
			cur_body, u64(limit), deadline, connect_ms, max_hdrs, max_hdr_bytes,
			opts.raw_compressed, opts.proxy_url, mut tok, none, none)!

		if is_redirect_status(hop_resp.status_code) {
			match eff_redir {
				.manual {
					return HttpResponse{
						status_code: hop_resp.status_code
						status_text: hop_resp.status_text
						headers:     hop_resp.headers
						raw_headers: hop_resp.raw_headers
						body:        hop_resp.body.bytestr()
						final_url:   current_url
					}
				}
				.error, .inherit {
					return error('vulpi.plugins.http: redirect denied (${hop_resp.status_code}) from "${redact_url(current_url)}"')
				}
				.follow {
					if hop >= max_hops {
						return error('vulpi.plugins.http: exceeded max_redirects (${max_hops})')
					}
					loc := header_value_ci(hop_resp.headers, 'location')
					if loc == '' {
						return error('vulpi.plugins.http: redirect response (${hop_resp.status_code}) missing Location header')
					}
					next_raw := resolve_redirect_url(current_url, loc)!
					next_url := c.validate_url(next_raw)!
					if !same_origin(current_url, next_url) {
						strip_sensitive_cross_origin_headers(mut cur_headers)
						strip_sensitive_cross_origin_raw_headers(mut cur_raw_headers)
					}
					if hop_resp.status_code == 303
						|| ((hop_resp.status_code == 301 || hop_resp.status_code == 302) && cur_method == .post) {
						cur_method = .get
						cur_body = ''
						strip_body_headers(mut cur_headers, mut cur_raw_headers)
					}
					current_url = next_url
					continue
				}
			}
		}

		return HttpResponse{
			status_code: hop_resp.status_code
			status_text: hop_resp.status_text
			headers:     hop_resp.headers
			raw_headers: hop_resp.raw_headers
			body:        hop_resp.body.bytestr()
			final_url:   current_url
		}
	}
	return error('vulpi.plugins.http: exceeded max_redirects (${max_hops})')
}
