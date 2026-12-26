module http

import crypto.sha256
import crypto.subtle
import encoding.base64
import encoding.hex
import os
import strconv
import strings
import time
import x.secret

struct ProxyEndpoint {
	enabled    bool
	scheme     string
	host       string
	port       u16
	username   string
	password   secret.Secret
	raw_url    string
	source_env string
}

// resolve_proxy_for_url resolves an optional HTTP/HTTPS/SOCKS5 proxy for `target`
// according to `proxy_override`, `client.proxy_url`, `client.use_system_proxy`
// (env vars + OS settings), `NO_PROXY` rules, and `HttpClient` SSRF validation.
fn resolve_proxy_for_url(client HttpClient, target ParsedHttpUrl, proxy_override string) !ProxyEndpoint {
	explicit := if proxy_override.trim_space() != '' {
		proxy_override.trim_space()
	} else {
		client.proxy_url.trim_space()
	}
	if explicit != '' {
		if client.no_proxy.trim_space() != ''
			&& matches_no_proxy(target.host, target.port, client.no_proxy) {
			return ProxyEndpoint{}
		}
		ep := parse_proxy_url_with_source(explicit, '')!
		validate_proxy_endpoint(client, ep)!
		return ep
	}
	if !client.use_system_proxy {
		return ProxyEndpoint{}
	}

	mut no_proxy_list := client.no_proxy.trim_space()
	if env_np, _ := first_nonempty_env_with_name(['NO_PROXY', 'no_proxy']) {
		no_proxy_list = if no_proxy_list != '' { '${no_proxy_list},${env_np}' } else { env_np }
	}

	mut raw_proxy := ''
	mut source_env := ''
	if target.scheme == 'https' {
		if val, name := first_nonempty_env_with_name(['HTTPS_PROXY', 'https_proxy', 'ALL_PROXY',
			'all_proxy'])
		{
			raw_proxy = val
			source_env = name
		}
	} else {
		if val, name := first_nonempty_env_with_name(['HTTP_PROXY', 'http_proxy', 'ALL_PROXY',
			'all_proxy'])
		{
			raw_proxy = val
			source_env = name
		}
	}

	if raw_proxy == '' {
		os_raw := query_os_proxy_settings()
		if os_raw != '' {
			os_proxy, os_bypass := parse_os_proxy_blob(os_raw, target.scheme)
			if os_bypass != '' {
				no_proxy_list = if no_proxy_list != '' {
					'${no_proxy_list},${os_bypass}'
				} else {
					os_bypass
				}
			}
			raw_proxy = os_proxy
			if raw_proxy != '' {
				source_env = 'OS_PROXY_SETTINGS'
			}
		}
	}

	if no_proxy_list != '' && matches_no_proxy(target.host, target.port, no_proxy_list) {
		return ProxyEndpoint{}
	}
	if raw_proxy.trim_space() == '' {
		return ProxyEndpoint{}
	}
	ep := parse_proxy_url_with_source(raw_proxy, source_env)!
	validate_proxy_endpoint(client, ep)!
	return ep
}

fn first_nonempty_env_with_name(names []string) ?(string, string) {
	for name in names {
		val := os.getenv(name).trim_space()
		if val != '' {
			return val, name
		}
	}
	return none
}

fn parse_os_proxy_blob(blob string, target_scheme string) (string, string) {
	mut http_p := ''
	mut https_p := ''
	mut socks_p := ''
	mut fallback_p := ''
	mut bypass := ''
	for line in blob.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed == '' {
			continue
		}
		if trimmed.starts_with('http=') {
			http_p = trimmed[5..].trim_space()
		} else if trimmed.starts_with('https=') {
			https_p = trimmed[6..].trim_space()
		} else if trimmed.starts_with('socks=') {
			socks_p = trimmed[6..].trim_space()
		} else if trimmed.starts_with('bypass=') {
			bypass = trimmed[7..].trim_space().replace(';', ',')
		} else if trimmed.starts_with('proxy=') {
			raw := trimmed[6..].trim_space()
			if raw.contains('=') {
				for part in raw.split(';') {
					p := part.trim_space()
					if p.starts_with('http=') {
						http_p = normalize_proxy_scheme(p[5..])
					} else if p.starts_with('https=') {
						https_p = normalize_proxy_scheme(p[6..])
					} else if p.starts_with('socks=') {
						socks_p = normalize_proxy_scheme('socks5://' + p[6..].trim_left('/'))
					}
				}
			} else {
				fallback_p = normalize_proxy_scheme(raw)
			}
		}
	}
	chosen := if target_scheme == 'https' {
		if https_p != '' {
			https_p
		} else if http_p != '' {
			http_p
		} else if socks_p != '' {
			socks_p
		} else {
			fallback_p
		}
	} else {
		if http_p != '' {
			http_p
		} else if socks_p != '' {
			socks_p
		} else {
			fallback_p
		}
	}
	return chosen, bypass
}

fn normalize_proxy_scheme(raw string) string {
	t := raw.trim_space()
	if t == '' {
		return ''
	}
	if t.contains('://') {
		return t
	}
	return 'http://${t}'
}

fn sanitize_proxy_for_error(raw string) string {
	t := raw.trim_space()
	if t == '' {
		return '<empty>'
	}
	normalized := normalize_proxy_scheme(t)
	return sanitize_url_for_error(normalized)
}

fn parse_proxy_url(raw string) !ProxyEndpoint {
	return parse_proxy_url_with_source(raw, '')
}

fn parse_proxy_url_with_source(raw string, source_env string) !ProxyEndpoint {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.http: proxy URL must not be empty')
	}
	for ch in trimmed {
		if ch < 0x20 || ch == 0x7f {
			return error('vulpi.plugins.http: proxy URL contains control character')
		}
	}
	normalized := normalize_proxy_scheme(trimmed)
	sep := normalized.index('://') or {
		return error('vulpi.plugins.http: malformed proxy url "${sanitize_proxy_for_error(trimmed)}"')
	}
	scheme := normalized[..sep].to_lower()
	if scheme !in ['http', 'https', 'socks5', 'socks5h'] {
		src_note := if source_env != '' { ' (from ${source_env})' } else { '' }
		return error('vulpi.plugins.http: unsupported proxy scheme "${scheme}"${src_note}')
	}
	mut rest := normalized[sep + 3..]
	if slash := rest.index('/') {
		rest = rest[..slash]
	}
	if rest == '' {
		return error('vulpi.plugins.http: proxy URL missing host')
	}
	mut username := ''
	mut password := ''
	mut hostport := rest
	if at := rest.last_index('@') {
		creds := rest[..at]
		hostport = rest[at + 1..]
		if colon := creds.index(':') {
			username = creds[..colon]
			password = creds[colon + 1..]
		} else {
			username = creds
		}
	}
	if hostport == '' {
		return error('vulpi.plugins.http: proxy URL missing host')
	}
	default_p := match scheme {
		'https' { u16(443) }
		'socks5', 'socks5h' { u16(1080) }
		else { u16(80) }
	}
	host, port := parse_host_and_port(hostport, default_p) or {
		src_note := if source_env != '' { ' (from ${source_env})' } else { '' }
		return error('vulpi.plugins.http: malformed proxy url "${sanitize_proxy_for_error(trimmed)}"${src_note}')
	}
	// Never retain plaintext proxy passwords in `raw_url` or connection-pool keys.
	// When credentials are present, append a truncated SHA-256 tag so distinct
	// credentials never share a pooled tunnel while keeping secrets redacted.
	mut safe_proxy_key := '${scheme}://${hostport}'
	if username != '' || password != '' {
		mut cred_buf := '${username}:${password}'.bytes()
		cred_tag := hex.encode(sha256.sum(cred_buf)[..8])
		subtle.secure_zero(mut cred_buf)
		safe_proxy_key = '${scheme}://${hostport}#auth=${cred_tag}'
	}
	return ProxyEndpoint{
		enabled:    true
		scheme:     scheme
		host:       host
		port:       port
		username:   username
		password:   secret.new(password)
		raw_url:    safe_proxy_key
		source_env: source_env
	}
}

fn validate_proxy_endpoint(client HttpClient, ep ProxyEndpoint) ! {
	if client.allow_private_network || client.allow_private_proxy {
		return
	}
	lower := ep.host.to_lower().trim('[]')
	if is_forbidden_metadata_hostname(lower) {
		return error('vulpi.plugins.http: ssrf proxy metadata host denied: "${ep.host}"')
	}
	explicit_allowed := client.allows_host(ep.host) || client.allows_host('[${lower}]')
	if !explicit_allowed && is_private_or_reserved_ip(lower) {
		return error('vulpi.plugins.http: ssrf private or reserved proxy ip denied: "${ep.host}"')
	}
	if !explicit_allowed && (lower == 'localhost' || lower == '127.0.0.1' || lower == '::1') {
		return error('vulpi.plugins.http: ssrf loopback proxy host denied: "${ep.host}"')
	}
	is_custom_resolver := voidptr(client.resolve_host) != voidptr(default_resolve_host)
	if !is_numeric_ip_literal(lower) && lower != 'localhost' {
		resolved_ips := client.resolve_host(ep.host) or {
			if is_custom_resolver {
				return error('vulpi.plugins.http: proxy dns resolution failed for "${ep.host}": ${err.msg()}')
			}
			return
		}
		for ip in resolved_ips {
			if is_private_or_reserved_ip(ip) {
				return error('vulpi.plugins.http: ssrf proxy dns-rebinding denied: "${ep.host}" resolved to private ip "${ip}"')
			}
		}
	}
}

// matches_no_proxy evaluates `NO_PROXY` patterns (exact, `.suffix`, `:port`,
// wildcard `*`, and IPv4/IPv6 CIDR blocks) against `host:port`.
pub fn matches_no_proxy(host string, port u16, no_proxy string) bool {
	target_host := host.trim_space().trim('[]').to_lower()
	if target_host == '' || no_proxy.trim_space() == '' {
		return false
	}
	for raw_item in no_proxy.split(',') {
		mut item := raw_item.trim_space().to_lower()
		if item == '' {
			continue
		}
		if item == '*' {
			return true
		}
		if item.contains('/') {
			if match_cidr(target_host, item) {
				return true
			}
			continue
		}
		mut pat_host := item
		mut pat_port := u16(0)
		if item.starts_with('[') {
			if end := item.index(']') {
				pat_host = item[1..end]
				if end + 2 < item.len && item[end + 1] == `:` {
					p := strconv.parse_uint(item[end + 2..], 10, 16) or { continue }
					pat_port = u16(p)
				}
			}
		} else if colon := item.last_index(':') {
			// Only treat as host:port when there's a single colon (not bare IPv6).
			if item.index(':') or { -1 } == colon {
				p := strconv.parse_uint(item[colon + 1..], 10, 16) or { continue }
				pat_host = item[..colon]
				pat_port = u16(p)
			}
		}
		if pat_port != 0 && pat_port != port {
			continue
		}
		clean_pat := pat_host.trim_left('.')
		if clean_pat == '' {
			continue
		}
		if target_host == clean_pat {
			return true
		}
		if target_host.ends_with('.${clean_pat}') {
			return true
		}
	}
	return false
}

fn match_cidr(ip_str string, cidr string) bool {
	slash := cidr.index('/') or { return false }
	net_str := cidr[..slash].trim_space().trim('[]')
	prefix_len := strconv.parse_int(cidr[slash + 1..].trim_space(), 10, 16) or { return false }
	if prefix_len < 0 {
		return false
	}
	if !ip_str.contains(':') && !net_str.contains(':') {
		if prefix_len > 32 {
			return false
		}
		ip_u32 := parse_ipv4_u32(ip_str) or { return false }
		net_u32 := parse_ipv4_u32(net_str) or { return false }
		if prefix_len == 0 {
			return true
		}
		mask := u32(0xffffffff) << u32(32 - int(prefix_len))
		return (ip_u32 & mask) == (net_u32 & mask)
	}
	if ip_str.contains(':') && net_str.contains(':') {
		if prefix_len > 128 {
			return false
		}
		ip_bytes := parse_ipv6_bytes(ip_str) or { return false }
		net_bytes := parse_ipv6_bytes(net_str) or { return false }
		full_bytes := int(prefix_len) / 8
		rem_bits := int(prefix_len) % 8
		for i in 0 .. full_bytes {
			if ip_bytes[i] != net_bytes[i] {
				return false
			}
		}
		if rem_bits > 0 && full_bytes < 16 {
			mask := u8(0xff) << u8(8 - rem_bits)
			if (ip_bytes[full_bytes] & mask) != (net_bytes[full_bytes] & mask) {
				return false
			}
		}
		return true
	}
	return false
}

fn parse_ipv4_u32(s string) ?u32 {
	parts := s.split('.')
	if parts.len != 4 {
		return none
	}
	mut val := u32(0)
	for p in parts {
		if p == '' || !is_all_digits(p) {
			return none
		}
		v := p.int()
		if v < 0 || v > 255 {
			return none
		}
		val = (val << 8) | u32(v)
	}
	return val
}

fn parse_ipv6_bytes(raw string) ?[16]u8 {
	mut s := raw.trim_space().trim('[]')
	if pct := s.index('%') {
		s = s[..pct]
	}
	if s == '' {
		return none
	}
	if s.contains('.') {
		last_colon := s.last_index(':') or { return none }
		prefix := s[..last_colon + 1]
		if prefix.contains('.') {
			return none
		}
		v4_str := s[last_colon + 1..]
		v4_u32 := parse_ipv4_u32(v4_str) or { return none }
		hi := u16(v4_u32 >> 16)
		lo := u16(v4_u32 & 0xffff)
		s = '${prefix}${hi:x}:${lo:x}'
	}
	mut out := [16]u8{}
	if s.contains('::') {
		if s.count('::') > 1 {
			return none
		}
		halves := s.split('::')
		left := if halves[0] == '' { []string{} } else { halves[0].split(':') }
		right := if halves[1] == '' { []string{} } else { halves[1].split(':') }
		if left.len + right.len > 8 {
			return none
		}
		mut idx := 0
		for seg in left {
			v := strconv_parse_hex16(seg) or { return none }
			out[idx * 2] = u8(v >> 8)
			out[idx * 2 + 1] = u8(v & 0xff)
			idx++
		}
		zero_groups := 8 - left.len - right.len
		idx += zero_groups
		for seg in right {
			v := strconv_parse_hex16(seg) or { return none }
			out[idx * 2] = u8(v >> 8)
			out[idx * 2 + 1] = u8(v & 0xff)
			idx++
		}
		return out
	}
	groups := s.split(':')
	if groups.len != 8 {
		return none
	}
	for i, seg in groups {
		v := strconv_parse_hex16(seg) or { return none }
		out[i * 2] = u8(v >> 8)
		out[i * 2 + 1] = u8(v & 0xff)
	}
	return out
}

fn establish_proxy_connect_tunnel(mut conn TransportConn, target ParsedHttpUrl, proxy ProxyEndpoint, deadline time.Time, has_deadline bool, max_header_bytes int) ! {
	authority := if target.host.contains(':') {
		'[${target.host}]:${target.port}'
	} else {
		'${target.host}:${target.port}'
	}
	mut sb := strings.new_builder(256)
	sb.write_string('CONNECT ${authority} HTTP/1.1\r\n')
	sb.write_string('Host: ${authority}\r\n')
	proxy_pass := secret.reveal(proxy.password)
	if proxy.username != '' || proxy_pass != '' {
		mut cred_bytes := '${proxy.username}:${proxy_pass}'.bytes()
		defer {
			subtle.secure_zero(mut cred_bytes)
		}
		tok := base64.encode(cred_bytes)
		sb.write_string('Proxy-Authorization: Basic ${tok}\r\n')
	}
	sb.write_string('\r\n')
	conn.write_all(sb.str().bytes(), deadline, has_deadline, 0)!

	mut reader := ConnReader{
		conn: conn
		buf:  []u8{len: 4096}
	}
	head := reader.read_head_bytes(deadline, has_deadline, 0, max_header_bytes)!
	status_code, status_text, _, _ := parse_response_head(head, 128)!
	if status_code < 200 || status_code >= 300 {
		return error('vulpi.plugins.http: proxy CONNECT failed (${status_code} ${status_text})')
	}
}

fn socks5_read_exact(mut conn TransportConn, want int, deadline time.Time, has_deadline bool) ![]u8 {
	mut out := []u8{cap: want}
	mut tmp := []u8{len: if want > 64 { want } else { 64 }}
	for out.len < want {
		rem := want - out.len
		n := conn.read(mut tmp[..rem], deadline, has_deadline, 0)!
		if n == 0 {
			return error('vulpi.plugins.http: unexpected EOF from SOCKS5 proxy')
		}
		out << tmp[..n]
	}
	return out
}

fn socks5_reply_error_text(rep u8) string {
	return match rep {
		0x01 { 'general SOCKS server failure' }
		0x02 { 'connection not allowed by ruleset' }
		0x03 { 'network unreachable' }
		0x04 { 'host unreachable' }
		0x05 { 'connection refused' }
		0x06 { 'TTL expired' }
		0x07 { 'command not supported' }
		0x08 { 'address type not supported' }
		else { 'unknown SOCKS5 error (0x${rep:02x})' }
	}
}

// establish_socks5_tunnel negotiates RFC 1928 (and optional RFC 1929
// username/password authentication) with a `socks5://` or `socks5h://` proxy.
fn establish_socks5_tunnel(mut conn TransportConn, target ParsedHttpUrl, proxy ProxyEndpoint, deadline time.Time, has_deadline bool) ! {
	proxy_pass := secret.reveal(proxy.password)
	has_creds := proxy.username != '' || proxy_pass != ''
	if has_creds {
		if proxy.username.len > 255 || proxy_pass.len > 255 {
			return error('vulpi.plugins.http: SOCKS5 username/password exceeds 255 bytes')
		}
		conn.write_all([u8(0x05), 0x02, 0x00, 0x02], deadline, has_deadline, 0)!
	} else {
		conn.write_all([u8(0x05), 0x01, 0x00], deadline, has_deadline, 0)!
	}

	method_sel := socks5_read_exact(mut conn, 2, deadline, has_deadline)!
	if method_sel[0] != 0x05 {
		return error('vulpi.plugins.http: invalid SOCKS5 version byte ${method_sel[0]}')
	}
	if method_sel[1] == 0xff {
		return error('vulpi.plugins.http: SOCKS5 proxy rejected authentication methods')
	}
	if method_sel[1] == 0x02 {
		if !has_creds {
			return error('vulpi.plugins.http: SOCKS5 proxy requires username/password authentication')
		}
		mut u_bytes := proxy.username.bytes()
		mut p_bytes := proxy_pass.bytes()
		mut auth_pkt := []u8{cap: 3 + u_bytes.len + p_bytes.len}
		defer {
			subtle.secure_zero(mut u_bytes)
			subtle.secure_zero(mut p_bytes)
			subtle.secure_zero(mut auth_pkt)
		}
		auth_pkt << u8(0x01)
		auth_pkt << u8(u_bytes.len)
		auth_pkt << u_bytes
		auth_pkt << u8(p_bytes.len)
		auth_pkt << p_bytes
		conn.write_all(auth_pkt, deadline, has_deadline, 0)!
		auth_resp := socks5_read_exact(mut conn, 2, deadline, has_deadline)!
		if auth_resp[0] != 0x01 || auth_resp[1] != 0x00 {
			return error('vulpi.plugins.http: SOCKS5 RFC 1929 authentication failed (status ${auth_resp[1]})')
		}
	} else if method_sel[1] != 0x00 {
		return error('vulpi.plugins.http: SOCKS5 proxy selected unsupported auth method ${method_sel[1]}')
	}

	mut req := []u8{cap: 16 + target.host.len}
	req << u8(0x05) // VER
	req << u8(0x01) // CMD = CONNECT
	req << u8(0x00) // RSV
	bare_host := target.host.trim('[]')
	if v4 := parse_ipv4_u32(bare_host) {
		req << u8(0x01)
		req << u8((v4 >> 24) & 0xff)
		req << u8((v4 >> 16) & 0xff)
		req << u8((v4 >> 8) & 0xff)
		req << u8(v4 & 0xff)
	} else if v6 := parse_ipv6_bytes(bare_host) {
		req << u8(0x04)
		for b in v6 {
			req << b
		}
	} else {
		if bare_host.len == 0 || bare_host.len > 255 {
			return error('vulpi.plugins.http: SOCKS5 target hostname invalid length')
		}
		req << u8(0x03)
		req << u8(bare_host.len)
		req << bare_host.bytes()
	}
	req << u8((target.port >> 8) & 0xff)
	req << u8(target.port & 0xff)
	conn.write_all(req, deadline, has_deadline, 0)!

	rep_head := socks5_read_exact(mut conn, 4, deadline, has_deadline)!
	if rep_head[0] != 0x05 {
		return error('vulpi.plugins.http: invalid SOCKS5 reply version ${rep_head[0]}')
	}
	// Drain BND.ADDR + BND.PORT cleanly.
	match rep_head[3] {
		0x01 {
			_ = socks5_read_exact(mut conn, 4 + 2, deadline, has_deadline)!
		}
		0x04 {
			_ = socks5_read_exact(mut conn, 16 + 2, deadline, has_deadline)!
		}
		0x03 {
			len_b := socks5_read_exact(mut conn, 1, deadline, has_deadline)!
			_ = socks5_read_exact(mut conn, int(len_b[0]) + 2, deadline, has_deadline)!
		}
		else {
			return error('vulpi.plugins.http: invalid SOCKS5 reply ATYP ${rep_head[3]}')
		}
	}
	if rep_head[1] != 0x00 {
		return error('vulpi.plugins.http: SOCKS5 CONNECT failed: ${socks5_reply_error_text(rep_head[1])}')
	}
}

fn proxy_auth_header_value(proxy ProxyEndpoint) string {
	proxy_pass := secret.reveal(proxy.password)
	if proxy.username == '' && proxy_pass == '' {
		return ''
	}
	mut cred_bytes := '${proxy.username}:${proxy_pass}'.bytes()
	defer {
		subtle.secure_zero(mut cred_bytes)
	}
	return 'Basic ' + base64.encode(cred_bytes)
}
