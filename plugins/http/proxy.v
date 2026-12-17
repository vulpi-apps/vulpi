module http

import encoding.base64
import os
import strconv
import strings
import time

struct ProxyEndpoint {
	enabled  bool
	scheme   string
	host     string
	port     u16
	username string
	password string
	raw_url  string
}

// resolve_proxy_for_url resolves an optional HTTP/HTTPS proxy for `target`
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
		ep := parse_proxy_url(explicit)!
		validate_proxy_endpoint(client, ep)!
		return ep
	}
	if !client.use_system_proxy {
		return ProxyEndpoint{}
	}

	mut no_proxy_list := client.no_proxy.trim_space()
	if env_np := first_nonempty_env(['NO_PROXY', 'no_proxy']) {
		no_proxy_list = if no_proxy_list != '' { '${no_proxy_list},${env_np}' } else { env_np }
	}

	mut raw_proxy := ''
	if target.scheme == 'https' {
		raw_proxy = first_nonempty_env(['HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy']) or {
			''
		}
	} else {
		raw_proxy = first_nonempty_env(['HTTP_PROXY', 'http_proxy', 'ALL_PROXY', 'all_proxy']) or {
			''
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
		}
	}

	if no_proxy_list != '' && matches_no_proxy(target.host, target.port, no_proxy_list) {
		return ProxyEndpoint{}
	}
	if raw_proxy.trim_space() == '' {
		return ProxyEndpoint{}
	}
	ep := parse_proxy_url(raw_proxy)!
	validate_proxy_endpoint(client, ep)!
	return ep
}

fn first_nonempty_env(names []string) ?string {
	for name in names {
		val := os.getenv(name).trim_space()
		if val != '' {
			return val
		}
	}
	return none
}

fn parse_os_proxy_blob(blob string, target_scheme string) (string, string) {
	mut http_p := ''
	mut https_p := ''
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
		} else {
			fallback_p
		}
	} else {
		if http_p != '' { http_p } else { fallback_p }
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

fn parse_proxy_url(raw string) !ProxyEndpoint {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.http: proxy URL must not be empty')
	}
	for ch in trimmed {
		if ch < 0x20 || ch == 0x7f {
			return error('vulpi.plugins.http: proxy URL contains control character')
		}
	}
	sep := trimmed.index('://') or {
		return error('vulpi.plugins.http: malformed proxy url "${redact_secrets(trimmed)}"')
	}
	scheme := trimmed[..sep].to_lower()
	if scheme !in ['http', 'https'] {
		return error('vulpi.plugins.http: unsupported proxy scheme "${scheme}"')
	}
	mut rest := trimmed[sep + 3..]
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
	host, port := parse_host_and_port(hostport, if scheme == 'https' { u16(443) } else { u16(80) })!
	return ProxyEndpoint{
		enabled:  true
		scheme:   scheme
		host:     host
		port:     port
		username: username
		password: password
		raw_url:  trimmed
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

fn establish_proxy_connect_tunnel(mut conn TransportConn, target ParsedHttpUrl, proxy ProxyEndpoint, deadline time.Time, max_header_bytes int) ! {
	authority := if target.host.contains(':') {
		'[${target.host}]:${target.port}'
	} else {
		'${target.host}:${target.port}'
	}
	mut sb := strings.new_builder(256)
	sb.write_string('CONNECT ${authority} HTTP/1.1\r\n')
	sb.write_string('Host: ${authority}\r\n')
	if proxy.username != '' || proxy.password != '' {
		tok := base64.encode('${proxy.username}:${proxy.password}'.bytes())
		sb.write_string('Proxy-Authorization: Basic ${tok}\r\n')
	}
	sb.write_string('\r\n')
	conn.write_all(sb.str().bytes(), deadline)!

	mut reader := ConnReader{
		conn: conn
		buf:  []u8{len: 4096}
	}
	head := reader.read_head_bytes(deadline, max_header_bytes)!
	status_code, status_text, _, _ := parse_response_head(head, 128)!
	if status_code < 200 || status_code >= 300 {
		return error('vulpi.plugins.http: proxy CONNECT failed (${status_code} ${status_text})')
	}
}

fn proxy_auth_header_value(proxy ProxyEndpoint) string {
	if proxy.username == '' && proxy.password == '' {
		return ''
	}
	return 'Basic ' + base64.encode('${proxy.username}:${proxy.password}'.bytes())
}
