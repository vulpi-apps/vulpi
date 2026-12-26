module http

import compress.deflate
import crypto.subtle
import encoding.base64
import io
import math.bits
import net
import net.ssl
import os
import simd
import strconv
import strings
import sync
import time
import x.secret

#include "@VMODROOT/http/http_socket_native.h"

fn C.vulpi_http_set_nodelay(fd i32)
fn C.vulpi_http_set_keepalive(fd i32, idle_sec i32, intvl_sec i32, cnt i32, user_timeout_ms i32) i32
fn C.vulpi_http_get_keepalive_enabled(fd i32) i32
fn C.vulpi_http_connect_fd(fd i32, addr voidptr, addrlen u32, timeout_ms i32, out_errno &i32) i32
fn C.vulpi_http_connect_start(fd i32, addr voidptr, addrlen u32, out_errno &i32) i32
fn C.vulpi_http_connect_poll(fd i32, timeout_ms i32, out_errno &i32) i32
fn C.vulpi_http_connect_poll_many(fds &i32, count i32, timeout_ms i32, out_states &i32, out_errnos &i32) i32
fn C.vulpi_http_wait_readable(fd i32, timeout_ms i32) i32
fn C.vulpi_http_has_readable_bytes(fd i32) i32
fn C.vulpi_http_socket_is_idle_alive(fd i32) i32

$if !use_openssl ? {
	#include "@VMODROOT/http/http_tls_nested_native.h"

	fn C.vulpi_http_nested_tls_setup(ssl voidptr, host &char, outer_ctx voidptr, f_send voidptr, f_recv voidptr, f_recv_timeout voidptr) i32
	fn C.vulpi_http_nested_tls_handshake(ssl voidptr) i32
	fn C.vulpi_http_nested_tls_read(ssl voidptr, buf &u8, len u32) i32
	fn C.vulpi_http_nested_tls_write(ssl voidptr, buf &u8, len u32) i32
	fn C.vulpi_http_tls_close_notify(ssl voidptr) i32
}

const default_connect_timeout_ms = 10_000
const default_pool_idle_timeout_ms = 90_000
const default_max_response_headers = 512
const default_max_header_bytes = 64 * 1024
const hard_max_header_bytes = 16 * 1024 * 1024
const default_max_redirects = 10
const pool_max_per_key = 4
const pool_max_total = 32
const write_chunk_bytes = 65536
const default_write_inactivity_ms = 30_000
const happy_eyeballs_delay_ms = 250
const early_response_read_ms = 500
const err_code_early_response = -29999

const mbedtls_err_ssl_want_read = i32(-0x6900)
const mbedtls_err_ssl_want_write = i32(-0x6880)
const mbedtls_err_ssl_timeout = i32(-0x6800)
const mbedtls_err_ssl_peer_close_notify = i32(-0x7880)
const mbedtls_err_ssl_new_session_ticket = i32(-0x7680)
const mbedtls_err_net_recv_failed = i32(-0x004c)
const mbedtls_err_net_send_failed = i32(-0x004e)

struct ParsedHttpUrl {
	scheme         string
	host           string
	bracketed_host string
	port           u16
	default_port   bool
	request_target string
	raw_url        string
	basic_auth     secret.Secret
}

struct TransportConn {
mut:
	tcp              &net.TcpConn = unsafe { nil }
	ssl              &ssl.SSLConn = unsafe { nil }
	outer_ssl        &ssl.SSLConn = unsafe { nil }
	is_tls           bool
	is_nested_tls    bool
	negotiated_alpn  string
	tls_unclean_eof  bool
	total_write_sent int
	fd               int          = -1
	tok              &StreamToken = unsafe { nil }
}

fn (mut c TransportConn) set_io_timeout(dur time.Duration) {
	d := if dur <= 0 { time.millisecond } else { dur }
	if c.is_nested_tls && !isnil(c.outer_ssl) {
		c.outer_ssl.set_read_timeout(d)
		c.outer_ssl.set_write_timeout(d)
		if !isnil(c.ssl) {
			c.ssl.set_read_timeout(d)
			c.ssl.set_write_timeout(d)
		}
	} else if c.is_tls && !isnil(c.ssl) {
		c.ssl.set_read_timeout(d)
		c.ssl.set_write_timeout(d)
	} else if !isnil(c.tcp) {
		c.tcp.set_read_timeout(d)
		c.tcp.set_write_timeout(d)
	}
}

fn (mut c TransportConn) read(mut buf []u8, deadline time.Time, has_deadline bool, idle_timeout_ms int) !int {
	idle_deadline := if idle_timeout_ms > 0 {
		time.now().add(i64(idle_timeout_ms) * time.millisecond)
	} else {
		time.Time{}
	}
	for {
		if !isnil(c.tok) {
			mut mt := unsafe { c.tok }
			if mt.is_cancelled() {
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		now := time.now()
		if has_deadline && now >= deadline {
			return error_with_code('vulpi.plugins.http: request timed out', -26624)
		}
		if idle_timeout_ms > 0 && now >= idle_deadline {
			return error_with_code('vulpi.plugins.http: read idle timed out', -26624)
		}
		mut rem := 30 * time.second
		mut has_limit := false
		if has_deadline {
			rem = deadline - now
			has_limit = true
		}
		if idle_timeout_ms > 0 {
			idle_rem := idle_deadline - now
			if !has_limit || idle_rem < rem {
				rem = idle_rem
				has_limit = true
			}
		}
		if c.is_nested_tls && !isnil(c.ssl) && !isnil(c.outer_ssl) {
			$if !use_openssl ? {
				slice := time.Duration(if has_limit {
					rem
				} else if !isnil(c.tok) {
					200 * time.millisecond
				} else {
					30 * time.second
				})
				c.set_io_timeout(slice)
				res := unsafe {
					C.vulpi_http_nested_tls_read(voidptr(&c.ssl.ssl), &u8(buf.data), u32(buf.len))
				}
				if res > 0 {
					return int(res)
				}
				if res == mbedtls_err_ssl_peer_close_notify {
					return 0
				}
				if res == 0 || res == err_code_tls_truncated {
					c.tls_unclean_eof = true
					return error_with_code('vulpi.plugins.http: TLS connection closed without close_notify (possible truncation)',
						err_code_tls_truncated)
				}
				if res == mbedtls_err_ssl_new_session_ticket || res == mbedtls_err_ssl_want_read
					|| res == mbedtls_err_ssl_want_write {
					continue
				}
				if res == mbedtls_err_ssl_timeout {
					if !has_limit || time.now() < (if has_deadline {
						deadline
					} else {
						idle_deadline
					}) {
						if has_deadline && time.now() >= deadline {
							return error_with_code('vulpi.plugins.http: request timed out',
								-26624)
						}
						if idle_timeout_ms > 0 && time.now() >= idle_deadline {
							return error_with_code('vulpi.plugins.http: read idle timed out',
								-26624)
						}
						continue
					}
					return error_with_code('vulpi.plugins.http: request timed out', -26624)
				}
				return error(format_tls_error(error_with_code('nested TLS read failed',
					int(res))))
			}
		}
		$if windows {
			if !isnil(c.tok) {
				slice := time.Duration(if has_limit && rem < 50 * time.millisecond {
					rem
				} else {
					50 * time.millisecond
				})
				if c.is_tls && !isnil(c.ssl) {
					c.set_io_timeout(slice)
					n := c.ssl.read(mut buf) or {
						mut mt := unsafe { c.tok }
						if mt.is_cancelled() {
							return error('vulpi.plugins.http: stream cancelled')
						}
						if err is io.Eof || err.code() == err_code_tls_truncated {
							c.tls_unclean_eof = true
							return error_with_code('vulpi.plugins.http: TLS connection closed without close_notify (possible truncation)',
								err_code_tls_truncated)
						}
						if err.code() == -26624 || err.msg().contains('timed out')
							|| err.msg().contains('MBEDTLS_ERR_SSL_TIMEOUT') {
							if has_deadline && time.now() >= deadline {
								return error_with_code('vulpi.plugins.http: request timed out',
									-26624)
							}
							if idle_timeout_ms > 0 && time.now() >= idle_deadline {
								return error_with_code('vulpi.plugins.http: read idle timed out',
									-26624)
							}
							if !has_limit || (has_deadline && time.now() < deadline)
								|| (idle_timeout_ms > 0 && time.now() < idle_deadline) {
								continue
							}
						}
						return error(format_tls_error(err))
					}
					return n
				}
				if c.fd >= 0 {
					slice_ms := int(slice.milliseconds())
					ready := C.vulpi_http_wait_readable(i32(c.fd), i32(if slice_ms > 0 {
						slice_ms
					} else {
						1
					}))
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
				c.set_io_timeout(if has_limit { rem } else { 30 * time.second })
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
		if !has_limit {
			c.set_io_timeout(if !isnil(c.tok) { 500 * time.millisecond } else { 3600 * time.second })
		} else {
			c.set_io_timeout(rem)
		}
		if c.is_tls && !isnil(c.ssl) {
			n := c.ssl.read(mut buf) or {
				if !isnil(c.tok) {
					mut mt := unsafe { c.tok }
					if mt.is_cancelled() {
						return error('vulpi.plugins.http: stream cancelled')
					}
				}
				if err is io.Eof || err.code() == err_code_tls_truncated {
					c.tls_unclean_eof = true
					return error_with_code('vulpi.plugins.http: TLS connection closed without close_notify (possible truncation)',
						err_code_tls_truncated)
				}
				if !has_limit && (err.code() == -26624 || err.msg().contains('timed out')
					|| err.msg().contains('MBEDTLS_ERR_SSL_TIMEOUT')) {
					continue
				}
				return error(format_tls_error(err))
			}
			return n
		}
		n := c.tcp.read(mut buf) or {
			if err is io.Eof {
				return 0
			}
			if !has_limit && err.msg().contains('timed out') {
				continue
			}
			return err
		}
		return n
	}
	return error('vulpi.plugins.http: read loop exited unexpectedly')
}

fn (mut c TransportConn) write_all(data []u8, deadline time.Time, has_deadline bool, idle_timeout_ms int) !int {
	c.total_write_sent = 0
	if data.len == 0 {
		return 0
	}
	inactivity := if idle_timeout_ms > 0 {
		time.Duration(i64(idle_timeout_ms) * time.millisecond)
	} else {
		time.Duration(i64(default_write_inactivity_ms) * time.millisecond)
	}
	mut total := 0
	for total < data.len {
		if !isnil(c.tok) {
			mut mt := unsafe { c.tok }
			if mt.is_cancelled() {
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		// Watch for an early server response (such as 413 or 401) between chunks
		// on plain HTTP/1.1 connections using MSG_PEEK so we only stop when
		// actual response bytes are queued (ignoring bare EOF/RST).
		if !c.is_tls && total > 0 && c.fd >= 0 && C.vulpi_http_has_readable_bytes(i32(c.fd)) == 1 {
			return error_with_code('vulpi.plugins.http: early server response readable during write',
				err_code_early_response)
		}
		mut chunk_timeout := inactivity
		if has_deadline {
			rem := deadline - time.now()
			if rem <= 0 {
				return error_with_code('vulpi.plugins.http: request timed out', -26624)
			}
			if rem < chunk_timeout {
				chunk_timeout = rem
			}
		}
		// Renew the per-chunk inactivity timeout on every 64 KiB slice so slow
		// steady uploads never hit a single fixed 30s deadline while stalled
		// uploads still time out.
		c.set_io_timeout(chunk_timeout)
		step := if data.len - total > write_chunk_bytes {
			write_chunk_bytes
		} else {
			data.len - total
		}
		if c.is_nested_tls && !isnil(c.ssl) && !isnil(c.outer_ssl) {
			$if !use_openssl ? {
				res := unsafe {
					C.vulpi_http_nested_tls_write(voidptr(&c.ssl.ssl), &u8(data.data) + total,
						u32(step))
				}
				if res > 0 {
					total += int(res)
					c.total_write_sent = total
					continue
				}
				if res == mbedtls_err_ssl_want_read || res == mbedtls_err_ssl_want_write {
					continue
				}
				if total == 0 {
					c.total_write_sent = -1
				}
				return error(format_tls_error(error_with_code('nested TLS write failed',
					int(res))))
			}
		}
		if c.is_tls && !isnil(c.ssl) {
			n := c.ssl.write(data[total..total + step]) or {
				if total == 0 {
					c.total_write_sent = c.ssl.last_write_sent
				}
				if err.code() == -26624 || err.msg().contains('timed out')
					|| err.msg().contains('MBEDTLS_ERR_SSL_TIMEOUT') {
					return error_with_code('vulpi.plugins.http: write timed out', -26624)
				}
				return error(format_tls_error(err))
			}
			if n <= 0 {
				if total == 0 {
					c.total_write_sent = -1
				}
				return error('vulpi.plugins.http: TLS write returned ${n}')
			}
			total += n
			c.total_write_sent = total
		} else {
			n := c.tcp.write(data[total..total + step]) or {
				if total == 0 {
					c.total_write_sent = c.tcp.last_write_sent
				}
				return err
			}
			if n <= 0 {
				if total == 0 {
					c.total_write_sent = -1
				}
				return error('vulpi.plugins.http: TCP write returned ${n}')
			}
			total += n
			c.total_write_sent = total
		}
	}
	return total
}

fn (mut c TransportConn) last_write_sent() int {
	if c.total_write_sent != 0 {
		return c.total_write_sent
	}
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
	if !isnil(c.outer_ssl) {
		c.outer_ssl.shutdown() or {}
		c.outer_ssl = unsafe { nil }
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
	idle_ttl  time.Duration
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

fn effective_pool_ttl(pool_idle_timeout_ms int) time.Duration {
	if pool_idle_timeout_ms < 0 {
		return time.Duration(0)
	}
	if pool_idle_timeout_ms == 0 {
		return time.Duration(i64(default_pool_idle_timeout_ms) * time.millisecond)
	}
	return time.Duration(i64(pool_idle_timeout_ms) * time.millisecond)
}

fn pool_take(key string, pool_idle_timeout_ms int) ?TransportConn {
	max_ttl := effective_pool_ttl(pool_idle_timeout_ms)
	if max_ttl <= 0 {
		return none
	}
	mut pool := unsafe { g_http_pool }
	now := time.now()
	mut stale := []TransportConn{}
	mut picked := ?TransportConn(none)

	pool.mu.lock()
	if mut list := pool.buckets[key] {
		mut kept := []PooledEntry{}
		for i := list.len - 1; i >= 0; i-- {
			entry := list[i]
			eff := if entry.idle_ttl > 0 && entry.idle_ttl < max_ttl {
				entry.idle_ttl
			} else {
				max_ttl
			}
			if (now - entry.last_used) <= eff
				&& C.vulpi_http_socket_is_idle_alive(i32(entry.conn.fd)) == 1 {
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

fn pool_put(key string, mut conn TransportConn, pool_idle_timeout_ms int) {
	idle_ttl := effective_pool_ttl(pool_idle_timeout_ms)
	if idle_ttl <= 0 || conn.fd < 0 || C.vulpi_http_socket_is_idle_alive(i32(conn.fd)) != 1 {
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
			item_ttl := if item.idle_ttl > 0 {
				item.idle_ttl
			} else {
				time.Duration(i64(default_pool_idle_timeout_ms) * time.millisecond)
			}
			if (now - item.last_used) <= item_ttl {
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
		idle_ttl:  idle_ttl
	}
	pool.buckets[key] = bucket
	pool.mu.unlock()

	for mut ec in evicted {
		ec.close_all()
	}
}

fn parse_http_url(raw_url string, strip_fragment bool) !ParsedHttpUrl {
	return parse_http_url_with_options(raw_url, strip_fragment, false)
}

// parse_http_url_with_options parses an HTTP/HTTPS URL while preserving the raw
// path and raw `?query` verbatim (never re-encoding query bytes) and supporting
// bracketed IPv6 literals and optional `allow_userinfo` Basic-auth extraction.
fn parse_http_url_with_options(raw_url string, strip_fragment bool, allow_userinfo bool) !ParsedHttpUrl {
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
			return error('vulpi.plugins.http: url fragment denied: "${sanitize_url_for_error(raw_url)}"')
		}
		trimmed = trimmed[..hash_idx]
	}
	sep := trimmed.index('://') or {
		return error('vulpi.plugins.http: invalid url "${sanitize_url_for_error(raw_url)}": missing scheme')
	}
	scheme := trimmed[..sep].to_lower()
	if scheme != 'http' && scheme != 'https' {
		return error('vulpi.plugins.http: url scheme denied: "${trimmed[..sep]}"')
	}
	after_scheme := trimmed[sep + 3..]
	if after_scheme == '' {
		return error('vulpi.plugins.http: url host must not be empty: "${sanitize_url_for_error(raw_url)}"')
	}
	mut auth_end := after_scheme.len
	for i, ch in after_scheme {
		if ch == `/` || ch == `?` {
			auth_end = i
			break
		}
	}
	mut authority := after_scheme[..auth_end]
	mut basic_auth := secret.new('')
	mut clean_raw_url := trimmed
	if at := authority.last_index('@') {
		if !allow_userinfo {
			return error('vulpi.plugins.http: url credentials denied: "${sanitize_url_for_error(raw_url)}"')
		}
		creds := authority[..at]
		authority = authority[at + 1..]
		mut user := creds
		mut pass := ''
		if colon := creds.index(':') {
			user = creds[..colon]
			pass = creds[colon + 1..]
		}
		mut creds_bytes := '${user}:${pass}'.bytes()
		defer {
			subtle.secure_zero(mut creds_bytes)
		}
		basic_auth = secret.new('Basic ' + base64.encode(creds_bytes))
		clean_raw_url = '${scheme}://${authority}${after_scheme[auth_end..]}'
	}
	if authority == '' {
		return error('vulpi.plugins.http: url host must not be empty: "${sanitize_url_for_error(raw_url)}"')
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
		raw_url:        clean_raw_url
		basic_auth:     basic_auth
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

fn parse_ret_code_from_text(msg string) int {
	if idx := msg.last_index('ret: ') {
		tail := msg[idx + 5..].trim_space()
		if tail == '' {
			return 0
		}
		mut sign := 1
		mut s := tail
		if s.starts_with('-') {
			sign = -1
			s = s[1..]
		} else if s.starts_with('+') {
			s = s[1..]
		}
		if s.starts_with('0x') || s.starts_with('0X') {
			mut end := 2
			for end < s.len {
				ch := s[end]
				if (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`)
					|| (ch >= `A` && ch <= `F`) {
					end++
				} else {
					break
				}
			}
			if end > 2 {
				v := strconv.parse_int(s[2..end], 16, 32) or { return 0 }
				return int(v) * sign
			}
		} else {
			mut end := 0
			for end < s.len && s[end] >= `0` && s[end] <= `9` {
				end++
			}
			if end > 0 {
				v := strconv.parse_int(s[..end], 10, 32) or { return 0 }
				return int(v) * sign
			}
		}
	}
	return 0
}

fn format_tls_error(err IError) string {
	msg := err.msg()
	// Parse any explicit `ret: <code_num>` in the error text FIRST, because
	// V's mbedtls wrapper can attach a non-zero wrapper code (e.g. 11) while
	// placing the real mbedTLS code (`-9984`) only in the error string.
	mut code := parse_ret_code_from_text(msg)
	if code == 0 {
		code = err.code()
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

struct KeepaliveTuning {
	idle_s          int
	interval_s      int
	count           int
	user_timeout_ms int
}

struct DialPolicy {
	check_ssrf       bool
	explicit_allowed bool
}

struct DnsResolveResult {
	addrs []net.Addr
	err   string
}

struct PendingDialAttempt {
mut:
	sock net.TcpSocket
	fd   int
}

fn addr_ip_literal(addr net.Addr) string {
	s := addr.str()
	if s.starts_with('[') {
		if end := s.index(']') {
			return s[1..end]
		}
	}
	if colon := s.last_index(':') {
		return s[..colon]
	}
	return s
}

fn check_dial_candidate_ip(ip string, policy DialPolicy) ! {
	if !policy.check_ssrf {
		return
	}
	lower := ip.trim_space().trim('[]').to_lower()
	if lower == '127.0.0.1' || lower == '::1' {
		if !policy.explicit_allowed {
			return error('vulpi.plugins.http: ssrf loopback address denied: "${ip}"')
		}
		return
	}
	if is_private_or_reserved_ip(lower) {
		return error('vulpi.plugins.http: ssrf private or reserved address denied: "${ip}"')
	}
}

// interleave_addrs_happy_eyeballs implements RFC 8305 §4 address-family
// interleaving, alternating between IPv6 and IPv4 while preserving relative
// order within each family.
fn interleave_addrs_happy_eyeballs(addrs []net.Addr) []net.Addr {
	if addrs.len <= 1 {
		return addrs.clone()
	}
	mut v6 := []net.Addr{}
	mut v4 := []net.Addr{}
	for a in addrs {
		if a.family() == .ip6 {
			v6 << a
		} else {
			v4 << a
		}
	}
	if v6.len == 0 || v4.len == 0 {
		return addrs.clone()
	}
	mut out := []net.Addr{cap: addrs.len}
	first_v6 := addrs[0].family() == .ip6
	mut i6 := 0
	mut i4 := 0
	for i6 < v6.len || i4 < v4.len {
		if first_v6 {
			if i6 < v6.len {
				out << v6[i6]
				i6++
			}
			if i4 < v4.len {
				out << v4[i4]
				i4++
			}
		} else {
			if i4 < v4.len {
				out << v4[i4]
				i4++
			}
			if i6 < v6.len {
				out << v6[i6]
				i6++
			}
		}
	}
	return out
}

fn is_ip_literal_dial_addr(dial_addr string) bool {
	if dial_addr.starts_with('[') {
		return true
	}
	if colon := dial_addr.last_index(':') {
		host := dial_addr[..colon]
		return parse_ipv4_u32(host) != none
	}
	return false
}

fn resolve_addrs_with_deadline(dial_addr string, connect_deadline time.Time, has_connect_deadline bool, tok &StreamToken) ![]net.Addr {
	if !isnil(tok) {
		mut mt := unsafe { tok }
		if mt.is_cancelled() {
			return error('vulpi.plugins.http: stream cancelled')
		}
	}
	if has_connect_deadline && time.now() >= connect_deadline {
		return error_with_code('vulpi.plugins.http: DNS resolution timed out', -26624)
	}
	if is_ip_literal_dial_addr(dial_addr) {
		return net.resolve_ipaddrs(dial_addr, .unspec, .tcp) or {
			return error('vulpi.plugins.http: DNS resolution failed for "${dial_addr}": ${err.msg()}')
		}
	}
	// Run blocking OS DNS resolution off-thread so connect timeouts and
	// cancellation can interrupt promptly.
	res_ch := chan DnsResolveResult{cap: 1}
	spawn fn (addr_str string, out chan DnsResolveResult) {
		resolved := net.resolve_ipaddrs(addr_str, .unspec, .tcp) or {
			out <- DnsResolveResult{
				err: err.msg()
			}
			return
		}
		out <- DnsResolveResult{
			addrs: resolved
		}
	}(dial_addr, res_ch)

	for {
		if !isnil(tok) {
			mut mt := unsafe { tok }
			if mt.is_cancelled() {
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		mut wait_dur := 50 * time.millisecond
		if has_connect_deadline {
			rem := connect_deadline - time.now()
			if rem <= 0 {
				return error_with_code('vulpi.plugins.http: DNS resolution timed out', -26624)
			}
			if rem < wait_dur {
				wait_dur = rem
			}
		}
		select {
			res := <-res_ch {
				if res.err != '' {
					return error('vulpi.plugins.http: DNS resolution failed for "${dial_addr}": ${res.err}')
				}
				return res.addrs
			}
			wait_dur {
				continue
			}
		}
	}
	return error_with_code('vulpi.plugins.http: DNS resolution timed out', -26624)
}

fn close_pending_attempts(mut attempts []PendingDialAttempt, keep_idx int) {
	for i, att in attempts {
		if i == keep_idx {
			continue
		}
		net.shutdown(att.fd)
		net.close(att.fd) or {}
	}
}

fn finalize_connected_tcp(mut s net.TcpSocket, connect_deadline time.Time, has_connect_deadline bool, ka KeepaliveTuning) !&net.TcpConn {
	net.set_blocking(s.handle, true)!
	C.vulpi_http_set_nodelay(i32(s.handle))
	if ka.idle_s > 0 || ka.user_timeout_ms > 0 {
		_ = C.vulpi_http_set_keepalive(i32(s.handle), i32(ka.idle_s), i32(ka.interval_s),
			i32(ka.count), i32(ka.user_timeout_ms))
	}
	io_dur := if has_connect_deadline {
		d := connect_deadline - time.now()
		if d > 0 { d } else { time.millisecond }
	} else {
		30 * time.second
	}
	mut conn := &net.TcpConn{
		sock:          s
		read_timeout:  io_dur
		write_timeout: io_dur
		is_blocking:   true
	}
	conn.set_read_timeout(io_dur)
	return conn
}

fn dial_addrs_happy_eyeballs(addrs []net.Addr, dial_label string, connect_deadline time.Time, has_connect_deadline bool, tok &StreamToken, ka KeepaliveTuning, policy DialPolicy) !&net.TcpConn {
	if addrs.len == 0 {
		return error('vulpi.plugins.http: no addresses resolved for "${dial_label}"')
	}
	// Apply SSRF private-address policy to EVERY candidate address before dialing.
	for addr in addrs {
		check_dial_candidate_ip(addr_ip_literal(addr), policy)!
	}
	ordered := interleave_addrs_happy_eyeballs(addrs)

	mut pending := []PendingDialAttempt{}
	mut next_idx := 0
	mut next_start := time.now()
	mut last_err := ''
	mut any_timed_out := false

	for next_idx < ordered.len || pending.len > 0 {
		if !isnil(tok) {
			mut mt := unsafe { tok }
			if mt.is_cancelled() {
				close_pending_attempts(mut pending, -1)
				return error('vulpi.plugins.http: stream cancelled')
			}
		}
		now := time.now()
		if has_connect_deadline && now >= connect_deadline {
			close_pending_attempts(mut pending, -1)
			return error_with_code('vulpi.plugins.http: TCP connect timed out', -26624)
		}

		// Launch the next staggered Happy Eyeballs attempt when no attempts are
		// active or once the 250ms connection-attempt delay has elapsed.
		if next_idx < ordered.len && (pending.len == 0 || now >= next_start) {
			addr := ordered[next_idx]
			next_idx++
			mut s := net.new_tcp_socket(addr.family()) or {
				last_err = err.msg()
				next_start = time.now()
				continue
			}
			net.set_blocking(s.handle, false) or {
				net.shutdown(s.handle)
				net.close(s.handle) or {}
				last_err = err.msg()
				next_start = time.now()
				continue
			}
			mut err_no := i32(0)
			rc := unsafe {
				C.vulpi_http_connect_start(i32(s.handle), voidptr(&addr), addr.len(), &err_no)
			}
			if rc == 0 {
				close_pending_attempts(mut pending, -1)
				conn := finalize_connected_tcp(mut s, connect_deadline, has_connect_deadline,
					ka) or {
					net.shutdown(s.handle)
					net.close(s.handle) or {}
					last_err = err.msg()
					next_start = time.now()
					continue
				}
				return conn
			}
			if rc < 0 {
				net.shutdown(s.handle)
				net.close(s.handle) or {}
				last_err = $if windows {
					'connect failed (wsa=${err_no})'
				} $else {
					os.posix_get_error_msg(int(err_no))
				}
				next_start = time.now()
				continue
			}
			pending << PendingDialAttempt{
				sock: s
				fd:   s.handle
			}
			next_start = time.now().add(i64(happy_eyeballs_delay_ms) * time.millisecond)
		}

		if pending.len == 0 {
			continue
		}

		mut poll_ms := if !isnil(tok) { 50 } else { 250 }
		if next_idx < ordered.len {
			until_next := int((next_start - time.now()).milliseconds())
			if until_next <= 0 {
				poll_ms = 1
			} else if until_next < poll_ms {
				poll_ms = until_next
			}
		}
		if has_connect_deadline {
			rem_ms := int((connect_deadline - time.now()).milliseconds())
			if rem_ms <= 0 {
				any_timed_out = true
				close_pending_attempts(mut pending, -1)
				return error_with_code('vulpi.plugins.http: TCP connect timed out', -26624)
			}
			if rem_ms < poll_ms {
				poll_ms = rem_ms
			}
		}
		if poll_ms < 1 {
			poll_ms = 1
		}

		mut fds := []i32{len: pending.len}
		mut states := []i32{len: pending.len}
		mut errnos := []i32{len: pending.len}
		for i, att in pending {
			fds[i] = i32(att.fd)
		}
		pr := unsafe {
			C.vulpi_http_connect_poll_many(&fds[0], i32(pending.len), i32(poll_ms),
				&states[0], &errnos[0])
		}
		if pr <= 0 {
			continue
		}
		// Check for a winning connected socket first.
		for i, st in states {
			if st == 1 {
				mut win_sock := pending[i].sock
				close_pending_attempts(mut pending, i)
				conn := finalize_connected_tcp(mut win_sock, connect_deadline,
					has_connect_deadline, ka) or {
					net.shutdown(win_sock.handle)
					net.close(win_sock.handle) or {}
					return error('vulpi.plugins.http: connect finalize failed for "${dial_label}": ${err.msg()}')
				}
				return conn
			}
		}
		// Close and remove failed attempts; if none remain, advance immediately.
		mut still_pending := []PendingDialAttempt{cap: pending.len}
		for i, att in pending {
			if states[i] == -1 {
				net.shutdown(att.fd)
				net.close(att.fd) or {}
				e_no := errnos[i]
				last_err = $if windows {
					'connect failed (wsa=${e_no})'
				} $else {
					os.posix_get_error_msg(int(e_no))
				}
			} else {
				still_pending << att
			}
		}
		pending = still_pending.clone()
		if pending.len == 0 && next_idx < ordered.len {
			next_start = time.now()
		}
	}
	if any_timed_out {
		return error_with_code('vulpi.plugins.http: TCP connect timed out', -26624)
	}
	return error('vulpi.plugins.http: connect failed for "${dial_label}": ${last_err}')
}

fn dial_tcp_with_deadline(dial_addr string, connect_deadline time.Time, has_connect_deadline bool, tok &StreamToken, ka KeepaliveTuning) !&net.TcpConn {
	return dial_tcp_with_deadline_policy(dial_addr, connect_deadline, has_connect_deadline,
		tok, ka, DialPolicy{})
}

fn dial_tcp_with_deadline_policy(dial_addr string, connect_deadline time.Time, has_connect_deadline bool, tok &StreamToken, ka KeepaliveTuning, policy DialPolicy) !&net.TcpConn {
	addrs := resolve_addrs_with_deadline(dial_addr, connect_deadline, has_connect_deadline,
		tok)!
	return dial_addrs_happy_eyeballs(addrs, dial_addr, connect_deadline, has_connect_deadline,
		tok, ka, policy)
}

fn upgrade_tls_with_deadline(mut tcp net.TcpConn, sni_host string, connect_deadline time.Time, has_connect_deadline bool, validate bool) !&ssl.SSLConn {
	return upgrade_tls_with_deadline_alpn(mut tcp, sni_host, connect_deadline, has_connect_deadline,
		validate, ['http/1.1'])
}

fn upgrade_tls_with_deadline_alpn(mut tcp net.TcpConn, sni_host string, connect_deadline time.Time, has_connect_deadline bool, validate bool, alpn_protocols []string) !&ssl.SSLConn {
	rem := if has_connect_deadline {
		d := connect_deadline - time.now()
		if d <= 0 {
			return error('vulpi.plugins.http: TLS connect timed out')
		}
		d
	} else {
		30 * time.second
	}
	tcp.set_read_timeout(rem)
	tcp.set_write_timeout(rem)

	mut verify_val := ''
	mut in_mem := false
	if validate {
		verify_val, in_mem = resolve_system_ca_bundle()!
	}
	protos := if alpn_protocols.len > 0 { alpn_protocols } else { ['http/1.1'] }
	mut ssl_conn := ssl.new_ssl_conn(
		validate:               validate
		verify:                 verify_val
		in_memory_verification: in_mem
		read_timeout:           rem
		write_timeout:          rem
		alpn_protocols:         protos
	) or { return error(format_tls_error(err)) }

	ssl_conn.connect(mut tcp, sni_host) or {
		return error(format_tls_error(err))
	}
	return ssl_conn
}

fn nested_tls_send_cb(ctx voidptr, buf &u8, len uint) i32 {
	if ctx == unsafe { nil } {
		return mbedtls_err_net_send_failed
	}
	mut outer := unsafe { &ssl.SSLConn(ctx) }
	n := outer.write_ptr(buf, int(len)) or { return mbedtls_err_net_send_failed }
	return i32(n)
}

fn nested_tls_recv_cb(ctx voidptr, buf &u8, len uint) i32 {
	if ctx == unsafe { nil } {
		return mbedtls_err_net_recv_failed
	}
	mut outer := unsafe { &ssl.SSLConn(ctx) }
	n := outer.socket_read_into_ptr(buf, int(len)) or {
		if err is io.Eof {
			return 0
		}
		if err.code() == -26624 || err.msg().contains('timed out')
			|| err.msg().contains('MBEDTLS_ERR_SSL_TIMEOUT') {
			return mbedtls_err_ssl_timeout
		}
		return mbedtls_err_net_recv_failed
	}
	return i32(n)
}

fn nested_tls_recv_timeout_cb(ctx voidptr, buf &u8, len uint, timeout u32) i32 {
	if ctx == unsafe { nil } {
		return mbedtls_err_net_recv_failed
	}
	mut outer := unsafe { &ssl.SSLConn(ctx) }
	if timeout > 0 {
		outer.set_read_timeout(time.Duration(i64(timeout) * time.millisecond))
	}
	return nested_tls_recv_cb(ctx, buf, len)
}

fn upgrade_nested_tls_with_deadline(mut outer_ssl ssl.SSLConn, sni_host string, connect_deadline time.Time, has_connect_deadline bool, validate bool) !&ssl.SSLConn {
	return upgrade_nested_tls_with_deadline_alpn(mut outer_ssl, sni_host, connect_deadline,
		has_connect_deadline, validate, ['http/1.1'])
}

fn upgrade_nested_tls_with_deadline_alpn(mut outer_ssl ssl.SSLConn, sni_host string, connect_deadline time.Time, has_connect_deadline bool, validate bool, alpn_protocols []string) !&ssl.SSLConn {
	$if use_openssl ? {
		return error('vulpi.plugins.http: nested TLS over HTTPS proxy requires mbedtls backend')
	} $else {
		rem := if has_connect_deadline {
			d := connect_deadline - time.now()
			if d <= 0 {
				return error('vulpi.plugins.http: TLS connect timed out')
			}
			d
		} else {
			30 * time.second
		}
		outer_ssl.set_read_timeout(rem)
		outer_ssl.set_write_timeout(rem)

		mut verify_val := ''
		mut in_mem := false
		if validate {
			verify_val, in_mem = resolve_system_ca_bundle()!
		}
		protos := if alpn_protocols.len > 0 { alpn_protocols } else { ['http/1.1'] }
		mut inner := ssl.new_ssl_conn(
			validate:               validate
			verify:                 verify_val
			in_memory_verification: in_mem
			read_timeout:           rem
			write_timeout:          rem
			alpn_protocols:         protos
		) or { return error(format_tls_error(err)) }

		inner.handle = outer_ssl.handle
		inner.set_read_timeout(rem)
		inner.set_write_timeout(rem)
		ret_setup := unsafe {
			C.vulpi_http_nested_tls_setup(voidptr(&inner.ssl), &char(sni_host.str),
				voidptr(outer_ssl), voidptr(nested_tls_send_cb), voidptr(nested_tls_recv_cb),
				voidptr(nested_tls_recv_timeout_cb))
		}
		if ret_setup != 0 {
			inner.shutdown() or {}
			return error(format_tls_error(error_with_code('vulpi_http_nested_tls_setup failed',
				int(ret_setup))))
		}
		for {
			if has_connect_deadline && time.now() >= connect_deadline {
				inner.shutdown() or {}
				return error('vulpi.plugins.http: TLS connect timed out')
			}
			ret := unsafe { C.vulpi_http_nested_tls_handshake(voidptr(&inner.ssl)) }
			if ret == 0 {
				break
			}
			if ret == mbedtls_err_ssl_want_read || ret == mbedtls_err_ssl_want_write {
				continue
			}
			inner.shutdown() or {}
			return error(format_tls_error(error_with_code('nested TLS handshake failed',
				int(ret))))
		}
		inner.opened = true
		return inner
	}
}

struct ConnReader {
mut:
	conn    TransportConn
	buf     []u8
	pending []u8
}

fn (mut r ConnReader) read_more(deadline time.Time, has_deadline bool, idle_timeout_ms int) !int {
	n := r.conn.read(mut r.buf, deadline, has_deadline, idle_timeout_ms)!
	if n > 0 {
		r.pending << r.buf[..n]
	}
	return n
}

fn (mut r ConnReader) read_head_bytes(deadline time.Time, has_deadline bool, idle_timeout_ms int, max_header_bytes int) ![]u8 {
	cap_hdr := if max_header_bytes > hard_max_header_bytes {
		hard_max_header_bytes
	} else {
		max_header_bytes
	}
	for {
		if r.pending.len >= 4 {
			if idx := find_header_end(r.pending) {
				head := r.pending[..idx].clone()
				r.pending = r.pending[idx + 4..].clone()
				return head
			}
		}
		if r.pending.len > cap_hdr {
			return error('vulpi.plugins.http: response headers exceed ${cap_hdr} bytes')
		}
		n := r.read_more(deadline, has_deadline, idle_timeout_ms)!
		if n == 0 {
			if r.pending.len == 0 {
				return error('vulpi.plugins.http: connection closed before response headers')
			}
			return error('vulpi.plugins.http: incomplete response headers before EOF')
		}
	}
	return error('vulpi.plugins.http: failed reading response headers')
}

fn (mut r ConnReader) read_line_crlf(deadline time.Time, has_deadline bool, idle_timeout_ms int, max_len int) !string {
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
		n := r.read_more(deadline, has_deadline, idle_timeout_ms)!
		if n == 0 {
			return error('vulpi.plugins.http: unexpected EOF in chunked stream')
		}
	}
	return error('vulpi.plugins.http: failed reading chunk line')
}

fn (mut r ConnReader) read_exact_chunk(want int, deadline time.Time, has_deadline bool, idle_timeout_ms int) ![]u8 {
	if want == 0 {
		return []u8{}
	}
	for r.pending.len < want {
		n := r.read_more(deadline, has_deadline, idle_timeout_ms)!
		if n == 0 {
			return error('vulpi.plugins.http: unexpected EOF while reading chunk')
		}
	}
	out := r.pending[..want].clone()
	r.pending = r.pending[want..].clone()
	return out
}

fn (mut r ConnReader) read_any(deadline time.Time, has_deadline bool, idle_timeout_ms int) ![]u8 {
	if r.pending.len > 0 {
		out := r.pending.clone()
		r.pending.clear()
		return out
	}
	n := r.conn.read(mut r.buf, deadline, has_deadline, idle_timeout_ms)!
	if n == 0 {
		return []u8{}
	}
	return r.buf[..n].clone()
}

fn find_header_end(buf []u8) ?int {
	if buf.len < 4 {
		return none
	}
	limit := buf.len - 3
	cr := simd.splat_u8x16(`\r`)
	mut i := 0
	for i + 16 <= limit {
		v := simd.load_u8x16_at(buf, i)
		mut mask := v.eq(cr).bitmask()
		for mask != 0 {
			off := bits.trailing_zeros_16(mask)
			pos := i + off
			if buf[pos + 1] == `\n` && buf[pos + 2] == `\r` && buf[pos + 3] == `\n` {
				return pos
			}
			mask &= mask - 1
		}
		i += 16
	}
	for ; i < limit; i++ {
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
		if !is_valid_http_token(name) {
			return error('vulpi.plugins.http: invalid response header name "${name}"')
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

fn build_http1_request_bytes(method HttpMethod, custom_method string, target ParsedHttpUrl, proxy ProxyEndpoint, headers map[string]string, raw_headers [][2]string, body string, disable_keep_alive bool, advertise_encoding bool) []u8 {
	method_str := if method == .custom && custom_method != '' {
		custom_method
	} else {
		method_to_wire(method)
	}
	is_http_proxy := proxy.enabled && proxy.scheme in ['http', 'https']
	req_target := if is_http_proxy && target.scheme == 'http' {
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
	if is_http_proxy && target.scheme == 'http' && !has_proxy_auth {
		pa := proxy_auth_header_value(proxy)
		if pa != '' {
			sb.write_string('Proxy-Authorization: ${pa}\r\n')
		}
	}
	if !has_cl && !has_te {
		if body != '' || method in [.post, .put, .patch] {
			sb.write_string('Content-Length: ${body.len}\r\n')
		}
	}
	sb.write_string('\r\n')
	if body != '' {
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
		.custom { 'GET' }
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

const hard_max_decompressed_body_bytes = 256 * 1024 * 1024

fn decompress_body_bytes(encoding string, raw []u8, limit u64) ![]u8 {
	enc := encoding.trim_space().to_lower()
	if raw.len == 0 {
		return raw
	}
	bound := if limit > 0 {
		if limit > u64(max_int) {
			max_int
		} else {
			int(limit)
		}
	} else {
		hard_max_decompressed_body_bytes
	}
	decoded := if enc == 'gzip' || enc == 'x-gzip' {
		if raw.len < 18 {
			return error('vulpi.plugins.http: truncated gzip response body')
		}
		deflate.decompress_gzip_bounded(raw, bound) or {
			if err is deflate.OutputLimitExceeded {
				return error('vulpi.plugins.http: decompressed response body exceeds max_bytes ${limit}')
			}
			return error('vulpi.plugins.http: gzip decompression failed: ${err.msg()}')
		}
	} else if enc == 'deflate' {
		if raw.len < 2 {
			return error('vulpi.plugins.http: truncated deflate response body')
		}
		deflate.decompress_bounded(raw, bound) or {
			if err is deflate.OutputLimitExceeded {
				return error('vulpi.plugins.http: decompressed response body exceeds max_bytes ${limit}')
			}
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

fn read_response_body_stream(mut reader ConnReader, method HttpMethod, status_code int, raw_headers [][2]string, limit u64, deadline time.Time, has_deadline bool, idle_timeout_ms int, allow_unclean_tls_eof bool, tok &StreamToken, on_chunk fn ([]u8) !) !(bool, u64, bool) {
	if method == .head || status_code in [204, 304] || (status_code >= 100 && status_code < 200) {
		return !server_wants_close(raw_headers), u64(0), false
	}
	chunked := is_chunked_encoding(raw_headers)
	has_cl, cl_val := parse_content_length_strict(raw_headers)!
	if has_cl && !chunked {
		if cl_val > u64(0x7fff_ffff) || (limit > 0 && cl_val > limit) {
			return error('vulpi.plugins.http: response body of ${cl_val} bytes exceeds max_bytes ${limit}')
		}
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
			size_line := reader.read_line_crlf(deadline, has_deadline, idle_timeout_ms,
				4096)!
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
					tr := reader.read_line_crlf(deadline, has_deadline, idle_timeout_ms,
						8192)!
					if tr == '' {
						break
					}
				}
				return !server_wants_close(raw_headers), total, false
			}
			if chunk_len_u64 > u64(0x7fff_ffff)
				|| (limit > 0 && (chunk_len_u64 > limit || total + chunk_len_u64 > limit)) {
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
				part := reader.read_exact_chunk(step, deadline, has_deadline, idle_timeout_ms)!
				total += u64(part.len)
				on_chunk(part)!
				rem -= u64(part.len)
			}
			crlf := reader.read_exact_chunk(2, deadline, has_deadline, idle_timeout_ms)!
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
			piece := reader.read_any(deadline, has_deadline, idle_timeout_ms)!
			if !isnil(tok) {
				mut mt := unsafe { tok }
				if mt.is_cancelled() {
					return error('vulpi.plugins.http: stream cancelled')
				}
			}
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
		return !server_wants_close(raw_headers), total, false
	} else {
		// Close-delimited body (no Content-Length and not chunked): read until
		// authenticated TLS close_notify (for HTTPS) or TCP EOF (for plain HTTP).
		mut unverified_eof := false
		for {
			if !isnil(tok) {
				mut mt := unsafe { tok }
				if mt.is_cancelled() {
					return error('vulpi.plugins.http: stream cancelled')
				}
			}
			piece := reader.read_any(deadline, has_deadline, idle_timeout_ms) or {
				if err.code() == err_code_tls_truncated || reader.conn.tls_unclean_eof {
					if allow_unclean_tls_eof {
						unverified_eof = true
						break
					}
					return err
				}
				return err
			}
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
		return false, total, unverified_eof
	}
	return false, total, false
}

struct HopResponse {
	status_code        int
	status_text        string
	headers            map[string]string
	raw_headers        [][2]string
	body               []u8
	unverified_tls_eof bool
}

fn (c HttpClient) execute_single_hop(target ParsedHttpUrl, method HttpMethod, custom_method string, headers map[string]string, raw_headers [][2]string, body string, limit u64, deadline time.Time, has_deadline bool, connect_timeout_ms int, idle_timeout_ms int, max_hdrs int, max_hdr_bytes int, raw_compressed bool, proxy_override string, eff_redir RedirectPolicy, allow_unclean_tls_eof bool, mut tok StreamToken, on_head ?fn (int, string, map[string]string, [][2]string) !, on_chunk ?fn ([]u8) !) !HopResponse {
	return c.execute_single_hop_with_h2(target, method, custom_method, headers, raw_headers,
		body, limit, deadline, has_deadline, connect_timeout_ms, idle_timeout_ms, max_hdrs,
		max_hdr_bytes, raw_compressed, proxy_override, eff_redir, allow_unclean_tls_eof,
		c.http2, mut tok, on_head, on_chunk)
}

fn (c HttpClient) execute_single_hop_with_h2(target ParsedHttpUrl, method HttpMethod, custom_method string, headers map[string]string, raw_headers [][2]string, body string, limit u64, deadline time.Time, has_deadline bool, connect_timeout_ms int, idle_timeout_ms int, max_hdrs int, max_hdr_bytes int, raw_compressed bool, proxy_override string, eff_redir RedirectPolicy, allow_unclean_tls_eof bool, use_h2 bool, mut tok StreamToken, on_head ?fn (int, string, map[string]string, [][2]string) !, on_chunk ?fn ([]u8) !) !HopResponse {
	proxy := resolve_proxy_for_url(c, target, proxy_override) or {
		return make_http_error('proxy', target.raw_url, err.msg(), 0, err.code())
	}
	proxy_key := if proxy.enabled { proxy.raw_url } else { '' }
	validate_tls := !c.insecure_skip_tls_verify
	pkey := pool_key(target.scheme, target.host, target.port, proxy_key, validate_tls)
	can_pool := !c.disable_keep_alive
	pool_ttl_ms := c.pool_idle_timeout_ms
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

	advertise_enc := c.auto_decompress && !raw_compressed
	want_h2 := use_h2 && target.scheme == 'https'
	target_alpn := if want_h2 { ['h2', 'http/1.1'] } else { ['http/1.1'] }

	if want_h2 && can_pool {
		if mut h2_existing := h2_pool_get(pkey) {
			return h2_existing.execute_request(target, method, custom_method, headers,
				raw_headers, body, limit, deadline, has_deadline, idle_timeout_ms,
				advertise_enc, c.auto_decompress, raw_compressed, eff_redir, mut tok,
				on_head, on_chunk)
		}
	}

	wire_req := build_http1_request_bytes(method, custom_method, target, proxy, headers,
		raw_headers, body, c.disable_keep_alive, advertise_enc)

	for attempt := 0; attempt < 2; attempt++ {
		if !isnil(tok) && tok.is_cancelled() {
			return make_http_error_kind('connect', .cancelled, target.raw_url, 'vulpi.plugins.http: stream cancelled',
				0, 0)
		}
		mut reused := false
		mut conn := TransportConn{}
		mut h2_dial_locked := false
		mut h2_dial_mu := &sync.Mutex(unsafe { nil })
		if attempt == 0 && want_h2 && can_pool {
			h2_dial_mu = h2_pool_dial_mutex(pkey)
			h2_dial_mu.lock()
			h2_dial_locked = true
			if mut h2_existing := h2_pool_get(pkey) {
				h2_dial_mu.unlock()
				h2_dial_locked = false
				return h2_existing.execute_request(target, method, custom_method, headers,
					raw_headers, body, limit, deadline, has_deadline, idle_timeout_ms,
					advertise_enc, c.auto_decompress, raw_compressed, eff_redir, mut tok,
					on_head, on_chunk)
			}
		}
		if attempt == 0 && can_pool && !want_h2 {
			if pooled := pool_take(pkey, pool_ttl_ms) {
				conn = pooled
				reused = true
			}
		}
		if !reused {
			mut has_conn_deadline := false
			mut conn_deadline := time.Time{}
			if connect_timeout_ms > 0 {
				has_conn_deadline = true
				conn_deadline = time.now().add(i64(connect_timeout_ms) * time.millisecond)
			}
			if has_deadline {
				if time.now() >= deadline {
					if h2_dial_locked {
						h2_dial_mu.unlock()
					}
					return make_http_error('connect', target.raw_url, 'vulpi.plugins.http: request timed out',
						0, -26624)
				}
				if !has_conn_deadline || deadline < conn_deadline {
					has_conn_deadline = true
					conn_deadline = deadline
				}
			}

			if proxy.enabled {
				proxy_addr := if proxy.host.contains(':') {
					'[${proxy.host}]:${proxy.port}'
				} else {
					'${proxy.host}:${proxy.port}'
				}
				mut tcp := dial_tcp_with_deadline_policy(proxy_addr, conn_deadline,
					has_conn_deadline, tok, ka, proxy_dial_pol) or {
					if h2_dial_locked {
						h2_dial_mu.unlock()
					}
					return make_http_error('proxy', target.raw_url, err.msg(), 0, err.code())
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
					establish_socks5_tunnel(mut conn, target, proxy, conn_deadline,
						has_conn_deadline) or {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						conn.close_all()
						if h2_dial_locked {
							h2_dial_mu.unlock()
						}
						return make_http_error('proxy', target.raw_url, err.msg(), 0, err.code())
					}
					if target.scheme == 'https' {
						ssl_t := upgrade_tls_with_deadline_alpn(mut conn.tcp, target.host,
							conn_deadline, has_conn_deadline, validate_tls, target_alpn) or {
							if !isnil(tok) {
								tok.clear_active_fd()
							}
							conn.close_all()
							if h2_dial_locked {
								h2_dial_mu.unlock()
							}
							return make_http_error('tls', target.raw_url, err.msg(), 0,
								err.code())
						}
						conn.ssl = ssl_t
						conn.is_tls = true
						conn.negotiated_alpn = ssl_t.negotiated_alpn()
					}
				} else if proxy.scheme == 'https' {
					ssl_p := upgrade_tls_with_deadline(mut tcp, proxy.host, conn_deadline,
						has_conn_deadline, validate_tls) or {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						tcp.close() or {}
						if h2_dial_locked {
							h2_dial_mu.unlock()
						}
						return make_http_error('tls', target.raw_url, err.msg(), 0, err.code())
					}
					conn = TransportConn{
						tcp:    tcp
						ssl:    ssl_p
						is_tls: true
						fd:     tcp.sock.handle
						tok:    unsafe { tok }
					}
					if target.scheme == 'https' {
						establish_proxy_connect_tunnel(mut conn, target, proxy, conn_deadline,
							has_conn_deadline, max_hdr_bytes) or {
							if !isnil(tok) {
								tok.clear_active_fd()
							}
							conn.close_all()
							if h2_dial_locked {
								h2_dial_mu.unlock()
							}
							return make_http_error('proxy', target.raw_url, err.msg(), 0,
								err.code())
						}
						mut outer_ssl := conn.ssl
						inner_ssl := upgrade_nested_tls_with_deadline_alpn(mut outer_ssl,
							target.host, conn_deadline, has_conn_deadline, validate_tls,
							target_alpn) or {
							if !isnil(tok) {
								tok.clear_active_fd()
							}
							conn.close_all()
							if h2_dial_locked {
								h2_dial_mu.unlock()
							}
							return make_http_error('tls', target.raw_url, err.msg(), 0,
								err.code())
						}
						conn.outer_ssl = outer_ssl
						conn.ssl = inner_ssl
						conn.is_tls = true
						conn.is_nested_tls = true
						conn.negotiated_alpn = inner_ssl.negotiated_alpn()
					}
				} else {
					conn = TransportConn{
						tcp:    tcp
						is_tls: false
						fd:     tcp.sock.handle
						tok:    unsafe { tok }
					}
					if target.scheme == 'https' {
						establish_proxy_connect_tunnel(mut conn, target, proxy, conn_deadline,
							has_conn_deadline, max_hdr_bytes) or {
							if !isnil(tok) {
								tok.clear_active_fd()
							}
							conn.close_all()
							if h2_dial_locked {
								h2_dial_mu.unlock()
							}
							return make_http_error('proxy', target.raw_url, err.msg(), 0,
								err.code())
						}
						ssl_t := upgrade_tls_with_deadline_alpn(mut conn.tcp, target.host,
							conn_deadline, has_conn_deadline, validate_tls, target_alpn) or {
							if !isnil(tok) {
								tok.clear_active_fd()
							}
							conn.close_all()
							if h2_dial_locked {
								h2_dial_mu.unlock()
							}
							return make_http_error('tls', target.raw_url, err.msg(), 0,
								err.code())
						}
						conn.ssl = ssl_t
						conn.is_tls = true
						conn.negotiated_alpn = ssl_t.negotiated_alpn()
					}
				}
			} else {
				mut tcp := dial_tcp_with_deadline_policy(target.dial_address(), conn_deadline,
					has_conn_deadline, tok, ka, target_dial_pol) or {
					if h2_dial_locked {
						h2_dial_mu.unlock()
					}
					return make_http_error('connect', target.raw_url, err.msg(), 0, err.code())
				}
				if !isnil(tok) {
					tok.set_active_fd(tcp.sock.handle)
				}
				if target.scheme == 'https' {
					ssl_c := upgrade_tls_with_deadline_alpn(mut tcp, target.host, conn_deadline,
						has_conn_deadline, validate_tls, target_alpn) or {
						if !isnil(tok) {
							tok.clear_active_fd()
						}
						tcp.close() or {}
						if h2_dial_locked {
							h2_dial_mu.unlock()
						}
						return make_http_error('tls', target.raw_url, err.msg(), 0, err.code())
					}
					conn = TransportConn{
						tcp:             tcp
						ssl:             ssl_c
						is_tls:          true
						negotiated_alpn: ssl_c.negotiated_alpn()
						fd:              tcp.sock.handle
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

		if want_h2 && conn.negotiated_alpn == 'h2' {
			// Detach single-request socket fd before handing connection to multiplexed H2 loop.
			if !isnil(tok) {
				tok.clear_active_fd()
			}
			conn.tok = unsafe { nil }
			mut h2_conn := new_h2_client_conn(pkey, conn, max_hdrs, max_hdr_bytes) or {
				conn.close_all()
				if h2_dial_locked {
					h2_dial_mu.unlock()
				}
				return make_http_error('connect', target.raw_url, err.msg(), 0, err.code())
			}
			if can_pool {
				h2_pool_put(pkey, h2_conn)
			}
			if h2_dial_locked {
				h2_dial_mu.unlock()
				h2_dial_locked = false
			}
			res := h2_conn.execute_request(target, method, custom_method, headers, raw_headers,
				body, limit, deadline, has_deadline, idle_timeout_ms, advertise_enc,
				c.auto_decompress, raw_compressed, eff_redir, mut tok, on_head, on_chunk) or {
				if !can_pool {
					h2_conn.fail_all('vulpi.plugins.http: unpooled HTTP/2 request finished')
				}
				return err
			}
			if !can_pool {
				h2_conn.fail_all('vulpi.plugins.http: unpooled HTTP/2 request finished')
			}
			return res
		}
		if h2_dial_locked {
			h2_dial_mu.unlock()
			h2_dial_locked = false
		}
		if !isnil(tok) {
			conn.tok = unsafe { tok }
		}

		mut keep_for_pool := false
		mut early_response := false
		mut write_failed := false
		mut write_err_msg := ''
		mut write_err_code := 0
		conn.write_all(wire_req, deadline, has_deadline, idle_timeout_ms) or {
			write_failed = true
			write_err_msg = err.msg()
			write_err_code = err.code()
			0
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

		if write_failed {
			sent := conn.last_write_sent()
			cancelled := !isnil(tok) && tok.is_cancelled()
			is_write_timeout := write_err_code == -26624 || write_err_msg.contains('timed out')
			// If a server replied early (e.g. 413/401) and closed before reading the
			// whole body, or became readable mid-upload, try briefly to read that
			// response before failing with `send`.
			mut try_early := !cancelled && (write_err_code == err_code_early_response
				|| !is_write_timeout
				|| (conn.fd >= 0 && C.vulpi_http_has_readable_bytes(i32(conn.fd)) == 1))
			if try_early {
				mut early_dl := time.now().add(i64(early_response_read_ms) * time.millisecond)
				if has_deadline && deadline < early_dl {
					early_dl = deadline
				}
				if early_head := reader.read_head_bytes(early_dl, true, early_response_read_ms,
					max_hdr_bytes)
				{
					if sc, st, rh, hm := parse_response_head(early_head, max_hdrs) {
						status_code = sc
						status_text = st
						resp_raw = rh.clone()
						resp_map = hm.clone()
						early_response = true
					}
				}
			}
			if !early_response {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				conn.close_all()
				if reused && attempt == 0 && (is_idempotent_method(method) || sent == 0)
					&& !cancelled {
					continue
				}
				return make_http_error('send', target.raw_url, write_err_msg, 0, write_err_code)
			}
		}

		if !early_response {
			for {
				head_bytes := reader.read_head_bytes(deadline, has_deadline, idle_timeout_ms,
					max_hdr_bytes) or {
					if reused && attempt == 0 && is_idempotent_method(method)
						&& (isnil(tok) || !tok.is_cancelled()) {
						head_retry = true
						break
					}
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('read', target.raw_url, err.msg(), 0, err.code())
				}
				sc, st, rh, hm := parse_response_head(head_bytes, max_hdrs) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('read', target.raw_url, err.msg(), 0, err.code())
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
		}

		ce := header_value_ci(resp_map, 'content-encoding').to_lower()
		is_redirect := is_redirect_status(status_code)
		has_location := header_value_ci(resp_map, 'location') != ''
		will_follow_redirect := is_redirect && has_location && eff_redir == .follow
		will_reject_redirect := is_redirect && (eff_redir == .error || eff_redir == .inherit)
		should_decompress := !raw_compressed && c.auto_decompress && !is_redirect
			&& ce in ['gzip', 'x-gzip', 'deflate']
		mut emit_raw := resp_raw.clone()
		mut emit_map := resp_map.clone()
		if should_decompress {
			emit_raw, emit_map = strip_compression_headers(resp_raw)
		}

		// Decide whether to follow/reject a redirect when the head arrives; if
		// returning the response to the caller (including 3xx without Location
		// or `.manual` policy), emit `.headers` immediately BEFORE any `.chunk`.
		if !will_follow_redirect && !will_reject_redirect {
			if head_cb := on_head {
				head_cb(status_code, status_text, emit_map, emit_raw) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('read', target.raw_url, err.msg(), status_code,
						err.code())
				}
			}
		}

		mut body_buf := []u8{}
		body_ptr := &body_buf
		skip_redirect_body := will_follow_redirect || will_reject_redirect
		can_reuse, _, unverified_eof := read_response_body_stream(mut reader, method, status_code,
			resp_raw, limit, deadline, has_deadline, idle_timeout_ms, allow_unclean_tls_eof,
			tok, fn [should_decompress, skip_redirect_body, on_chunk, body_ptr] (piece []u8) ! {
				if skip_redirect_body {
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
				if tok.is_cancelled() {
					conn.close_all()
					return make_http_error_kind('read', .cancelled, target.raw_url,
						'vulpi.plugins.http: stream cancelled', status_code, 0)
				}
			}
			conn.close_all()
			return make_http_error('read', target.raw_url, err.msg(), status_code, err.code())
		}

		if !isnil(tok) {
			tok.clear_active_fd()
			if tok.is_cancelled() {
				conn.close_all()
				return make_http_error_kind('read', .cancelled, target.raw_url, 'vulpi.plugins.http: stream cancelled',
					status_code, 0)
			}
		}
		if can_pool && can_reuse && !early_response && reader.pending.len == 0
			&& !conn.is_nested_tls {
			keep_for_pool = true
		}
		if keep_for_pool {
			conn.tok = unsafe { nil }
			pool_put(pkey, mut conn, pool_ttl_ms)
		} else {
			conn.close_all()
		}

		if should_decompress {
			decoded := decompress_body_bytes(ce, body_buf, limit) or {
				return make_http_error('read', target.raw_url, err.msg(), status_code,
					err.code())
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
			status_code:        status_code
			status_text:        status_text
			headers:            emit_map
			raw_headers:        emit_raw
			body:               body_buf
			unverified_tls_eof: unverified_eof
		}
	}
	return make_http_error('connect', target.raw_url, 'vulpi.plugins.http: connection retry exhausted',
		0, 0)
}

fn (c HttpClient) transport_request(opts RequestOptions, limit int) !HttpResponse {
	mut current_url, basic_auth := c.validate_url_with_userinfo(opts.url)!
	validate_headers(opts.headers) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	validate_raw_headers(opts.raw_headers) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	timeout_ms := c.effective_total_timeout_ms(opts)
	connect_ms := c.effective_connect_timeout_ms(opts.connect_timeout_ms)
	idle_ms := c.effective_idle_timeout_ms(opts.idle_timeout_ms)
	max_hdrs := if opts.max_response_headers > 0 {
		opts.max_response_headers
	} else if c.max_response_headers > 0 {
		c.max_response_headers
	} else {
		default_max_response_headers
	}
	mut max_hdr_bytes := if opts.max_header_bytes > 0 {
		opts.max_header_bytes
	} else if c.max_header_bytes > 0 {
		c.max_header_bytes
	} else {
		default_max_header_bytes
	}
	if max_hdr_bytes > hard_max_header_bytes {
		max_hdr_bytes = hard_max_header_bytes
	}
	has_deadline := timeout_ms > 0
	deadline := if has_deadline {
		time.now().add(i64(timeout_ms) * time.millisecond)
	} else {
		time.Time{}
	}

	mut cur_method, mut cur_custom_method := resolve_effective_method(opts) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	mut cur_headers := opts.headers.clone()
	mut cur_raw_headers := opts.raw_headers.clone()
	if basic_auth != '' && !has_header_ci(cur_headers, 'authorization')
		&& !has_pair_ci(cur_raw_headers, 'authorization') {
		cur_headers['Authorization'] = basic_auth
	}
	encoded_body, extra_ct := encode_request_body(opts.body, opts.body_v2) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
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
	mut tok := if !isnil(opts.cancel_token) {
		unsafe { opts.cancel_token }
	} else {
		&StreamToken{
			mu: sync.new_mutex()
		}
	}
	allow_unclean_eof := c.allow_unclean_tls_eof || opts.allow_unclean_tls_eof

	eff_redir := c.effective_redirect_policy(opts.redirect_policy)
	cross_body_pol := c.effective_cross_origin_body_redirect_policy(opts)
	for hop := 0; hop <= max_hops; hop++ {
		parsed := parse_http_url_with_options(current_url, c.strip_url_fragment, c.allow_url_userinfo) or {
			return make_http_error('validate', current_url, err.msg(), 0, err.code())
		}
		hop_resp := c.execute_single_hop_with_h2(parsed, cur_method, cur_custom_method,
			cur_headers, cur_raw_headers, cur_body, u64(limit), deadline, has_deadline,
			connect_ms, idle_ms, max_hdrs, max_hdr_bytes, opts.raw_compressed, opts.proxy_url,
			eff_redir, allow_unclean_eof, c.http2 || opts.http2, mut tok, none, none)!

		if is_redirect_status(hop_resp.status_code) {
			match eff_redir {
				.manual {
					return HttpResponse{
						status_code:        hop_resp.status_code
						status_text:        hop_resp.status_text
						headers:            hop_resp.headers
						raw_headers:        hop_resp.raw_headers
						body:               hop_resp.body.bytestr()
						final_url:          current_url
						unverified_tls_eof: hop_resp.unverified_tls_eof
					}
				}
				.error, .inherit {
					return make_http_error('redirect', current_url, 'vulpi.plugins.http: redirect denied (${hop_resp.status_code}) from "${sanitize_url_for_error(current_url)}"',
						hop_resp.status_code, 0)
				}
				.follow {
					loc := header_value_ci(hop_resp.headers, 'location')
					if loc == '' {
						// HTTP-8: 3xx without Location returns response as-is.
						return HttpResponse{
							status_code:        hop_resp.status_code
							status_text:        hop_resp.status_text
							headers:            hop_resp.headers
							raw_headers:        hop_resp.raw_headers
							body:               hop_resp.body.bytestr()
							final_url:          current_url
							unverified_tls_eof: hop_resp.unverified_tls_eof
						}
					}
					if hop >= max_hops {
						return make_http_error('redirect', current_url, 'vulpi.plugins.http: exceeded max_redirects (${max_hops})',
							hop_resp.status_code, 0)
					}
					next_raw := resolve_redirect_url(current_url, loc) or {
						return make_http_error('redirect', current_url, err.msg(), hop_resp.status_code,
							err.code())
					}
					next_url := c.validate_url(next_raw)!
					cross_origin := !same_origin(current_url, next_url)
					if cross_origin {
						strip_sensitive_cross_origin_headers(mut cur_headers)
						strip_sensitive_cross_origin_raw_headers(mut cur_raw_headers)
					}
					if cross_origin && cur_body.len > 0
						&& (hop_resp.status_code in [307, 308] || cur_method in [.put, .patch,
							.delete]) {
						match cross_body_pol {
							.refuse {
								return make_http_error('redirect', next_url, 'redirect_denied: cross-origin redirect with body refused (${hop_resp.status_code})',
									hop_resp.status_code, 0)
							}
							.strip_body_to_get {
								cur_method = .get
								cur_custom_method = 'GET'
								cur_body = ''
								strip_body_headers(mut cur_headers, mut cur_raw_headers)
							}
							.allow {}
						}
					}
					if hop_resp.status_code == 303 {
						if cur_method != .head {
							cur_method = .get
							cur_custom_method = 'GET'
						}
						cur_body = ''
						strip_body_headers(mut cur_headers, mut cur_raw_headers)
					} else if (hop_resp.status_code == 301 || hop_resp.status_code == 302)
						&& cur_method == .post {
						cur_method = .get
						cur_custom_method = 'GET'
						cur_body = ''
						strip_body_headers(mut cur_headers, mut cur_raw_headers)
					}
					current_url = next_url
					continue
				}
			}
		}

		return HttpResponse{
			status_code:        hop_resp.status_code
			status_text:        hop_resp.status_text
			headers:            hop_resp.headers
			raw_headers:        hop_resp.raw_headers
			body:               hop_resp.body.bytestr()
			final_url:          current_url
			unverified_tls_eof: hop_resp.unverified_tls_eof
		}
	}
	return make_http_error('redirect', current_url, 'vulpi.plugins.http: exceeded max_redirects (${max_hops})',
		0, 0)
}
