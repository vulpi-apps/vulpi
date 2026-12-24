// Streaming file-backed HTTP upload with bounded memory and progress events (`#274`).
// Streams directly from a `fs.ScopedFs` file handle in fixed-size chunks (64 KiB
// default) so multi-gigabyte uploads run with constant RAM while enforcing
// `HttpClient` URL scope, SSRF, proxy, TLS, and granted-path policies.
module http

import os
import strings
import time
import vulpi.plugins.fs

// default_upload_chunk_bytes is the streaming chunk size (64 KiB).
pub const default_upload_chunk_bytes = 64 * 1024

// min_upload_chunk_bytes is the minimum streaming chunk size (4 KiB).
const min_upload_chunk_bytes = 4 * 1024

// max_upload_chunk_bytes is the maximum streaming chunk size (1 MiB).
const max_upload_chunk_bytes = 1024 * 1024

// UploadProgressFn receives `(bytes_sent, total_bytes)` progress notifications.
pub type UploadProgressFn = fn (sent u64, total u64)

// UploadOptions configures `HttpClient.upload`.
pub struct UploadOptions {
pub:
	url                string
	method             HttpMethod = .put
	custom_method      string
	headers            map[string]string
	raw_headers        [][2]string
	file_path          string
	content_type       string
	multipart          bool
	field_name         string = 'file'
	filename           string
	form_fields        map[string]string
	chunk_size         int = default_upload_chunk_bytes
	max_response_bytes u64 = default_max_bytes
	connect_timeout_ms int
	idle_timeout_ms    int
	total_timeout_ms   int
	timeout_ms         int
	proxy_url          string
	cancel_token       &StreamToken = unsafe { nil }
	on_progress        ?UploadProgressFn
}

// UploadResult summarizes the server response and bytes streamed by `HttpClient.upload`.
pub struct UploadResult {
pub:
	status_code int
	headers     map[string]string
	raw_headers [][2]string
	body        string
	bytes_sent  u64
	total_bytes u64
	final_url   string
}

fn sanitize_multipart_quoted(s string) string {
	return s.replace('\\', '_').replace('"', '_').replace('\r', '').replace('\n', '')
}

fn build_upload_multipart_framing(boundary string, field_name string, filename string, content_type string, form_fields map[string]string) ([]u8, []u8) {
	mut pre := strings.new_builder(512)
	mut fkeys := form_fields.keys()
	fkeys.sort()
	for k in fkeys {
		pre.write_string('--${boundary}\r\n')
		pre.write_string('Content-Disposition: form-data; name="${sanitize_multipart_quoted(k)}"\r\n\r\n')
		pre.write_string(form_fields[k])
		pre.write_string('\r\n')
	}
	safe_field := if field_name.trim_space() != '' {
		sanitize_multipart_quoted(field_name)
	} else {
		'file'
	}
	safe_file := sanitize_multipart_quoted(filename)
	ct := if content_type.trim_space() != '' {
		content_type.trim_space()
	} else {
		'application/octet-stream'
	}
	pre.write_string('--${boundary}\r\n')
	pre.write_string('Content-Disposition: form-data; name="${safe_field}"; filename="${safe_file}"\r\n')
	pre.write_string('Content-Type: ${ct}\r\n\r\n')
	suf := '\r\n--${boundary}--\r\n'
	return pre.str().bytes(), suf.bytes()
}

fn build_upload_request_head(method HttpMethod, custom_method string, target ParsedHttpUrl, proxy ProxyEndpoint, headers map[string]string, raw_headers [][2]string, content_type string, content_length u64) []u8 {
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

	mut sb := strings.new_builder(512)
	sb.write_string('${method_str} ${req_target} HTTP/1.1\r\n')

	mut has_host := false
	mut has_conn := false
	mut has_ct := false
	mut has_proxy_auth := false

	mut emit_pairs := [][2]string{}
	if raw_headers.len > 0 {
		for pair in raw_headers {
			low := pair[0].to_lower()
			if low == 'content-length' || low == 'transfer-encoding' {
				continue
			}
			emit_pairs << pair
		}
		for k, v in headers {
			low := k.to_lower()
			if low == 'content-length' || low == 'transfer-encoding' {
				continue
			}
			if !has_pair_ci(emit_pairs, k) {
				emit_pairs << [k, v]!
			}
		}
	} else {
		for k, v in headers {
			low := k.to_lower()
			if low == 'content-length' || low == 'transfer-encoding' {
				continue
			}
			emit_pairs << [k, v]!
		}
	}

	for pair in emit_pairs {
		low := pair[0].to_lower()
		if low == 'host' {
			has_host = true
		} else if low == 'connection' {
			has_conn = true
		} else if low == 'content-type' {
			has_ct = true
		} else if low == 'proxy-authorization' {
			has_proxy_auth = true
		}
		sb.write_string('${pair[0]}: ${pair[1]}\r\n')
	}
	if !has_host {
		sb.write_string('Host: ${target.host_header()}\r\n')
	}
	if !has_conn {
		sb.write_string('Connection: close\r\n')
	}
	if !has_ct && content_type != '' {
		sb.write_string('Content-Type: ${content_type}\r\n')
	}
	if is_http_proxy && target.scheme == 'http' && !has_proxy_auth {
		pa := proxy_auth_header_value(proxy)
		if pa != '' {
			sb.write_string('Proxy-Authorization: ${pa}\r\n')
		}
	}
	sb.write_string('Content-Length: ${content_length}\r\n\r\n')
	return sb.str().bytes()
}

// upload streams a regular file inside `scoped` to `opts.url` with bounded
// memory (default 64 KiB chunks), reporting upload progress via `opts.on_progress`.
pub fn (c HttpClient) upload(scoped fs.ScopedFs, opts UploadOptions) !UploadResult {
	validated_url := c.validate_url(opts.url)!
	validate_headers(opts.headers)!
	validate_raw_headers(opts.raw_headers)!
	if opts.file_path.trim_space() == '' {
		return error('vulpi.plugins.http: upload file_path must not be empty')
	}

	mut handle := scoped.open_handle(opts.file_path, fs.OpenOptions{
		read: true
	})!
	defer { handle.close() or {} }
	st := handle.stat()!
	if !st.is_file || st.size < 0 {
		return error('vulpi.plugins.http: upload target is not a regular file: "${opts.file_path}"')
	}
	file_size := u64(st.size)

	mut chunk_size := if opts.chunk_size > 0 { opts.chunk_size } else { default_upload_chunk_bytes }
	if chunk_size < min_upload_chunk_bytes {
		chunk_size = min_upload_chunk_bytes
	}
	if chunk_size > max_upload_chunk_bytes {
		chunk_size = max_upload_chunk_bytes
	}

	mut eff_ct := if opts.content_type.trim_space() != '' {
		opts.content_type.trim_space()
	} else {
		'application/octet-stream'
	}
	mut mp_prefix := []u8{}
	mut mp_suffix := []u8{}
	if opts.multipart {
		boundary := '----VulpiUpload${time.now().unix_nano()}'
		fname := if opts.filename.trim_space() != '' {
			opts.filename.trim_space()
		} else {
			os.file_name(opts.file_path)
		}
		mp_prefix, mp_suffix = build_upload_multipart_framing(boundary, opts.field_name,
			fname, eff_ct, opts.form_fields)
		eff_ct = 'multipart/form-data; boundary=${boundary}'
	}

	total_wire_bytes := u64(mp_prefix.len) + file_size + u64(mp_suffix.len)

	target := parse_http_url_with_options(validated_url, false, c.allow_url_userinfo)!
	proxy := resolve_proxy_for_url(c, target, opts.proxy_url) or {
		return make_http_error('proxy', validated_url, err.msg(), 0, err.code())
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

	eff_total_ms := if opts.total_timeout_ms != 0 {
		opts.total_timeout_ms
	} else if opts.timeout_ms != 0 {
		opts.timeout_ms
	} else {
		no_timeout_ms
	}
	has_deadline := eff_total_ms > 0
	deadline := if has_deadline {
		time.now().add(i64(eff_total_ms) * time.millisecond)
	} else {
		time.Time{}
	}
	eff_idle_ms := if opts.idle_timeout_ms > 0 {
		opts.idle_timeout_ms
	} else if opts.idle_timeout_ms == no_timeout_ms {
		0
	} else if c.idle_timeout_ms > 0 {
		c.idle_timeout_ms
	} else {
		default_write_inactivity_ms
	}
	eff_conn_ms := if opts.connect_timeout_ms > 0 {
		opts.connect_timeout_ms
	} else if c.connect_timeout_ms > 0 {
		c.connect_timeout_ms
	} else {
		default_connect_timeout_ms
	}
	mut has_conn_dl := opts.connect_timeout_ms != no_timeout_ms
	mut conn_dl := if has_conn_dl {
		time.now().add(i64(eff_conn_ms) * time.millisecond)
	} else {
		time.Time{}
	}
	if has_deadline && (!has_conn_dl || deadline < conn_dl) {
		has_conn_dl = true
		conn_dl = deadline
	}

	mut tok := opts.cancel_token
	if !isnil(tok) && tok.is_cancelled() {
		return make_http_error_kind('connect', .cancelled, validated_url, 'vulpi.plugins.http: upload cancelled',
			0, 0)
	}

	max_hdr_bytes := if c.max_header_bytes > 0 {
		c.max_header_bytes
	} else {
		default_max_header_bytes
	}
	max_hdrs := if c.max_response_headers > 0 {
		c.max_response_headers
	} else {
		default_max_response_headers
	}

	mut conn := TransportConn{}
	if proxy.enabled {
		proxy_addr := if proxy.host.contains(':') {
			'[${proxy.host}]:${proxy.port}'
		} else {
			'${proxy.host}:${proxy.port}'
		}
		mut tcp := dial_tcp_with_deadline_policy(proxy_addr, conn_dl, has_conn_dl, tok,
			ka, proxy_dial_pol) or {
			return make_http_error('proxy', validated_url, err.msg(), 0, err.code())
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
			establish_socks5_tunnel(mut conn, target, proxy, conn_dl, has_conn_dl) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				conn.close_all()
				return make_http_error('proxy', validated_url, err.msg(), 0, err.code())
			}
			if target.scheme == 'https' {
				ssl_t := upgrade_tls_with_deadline(mut conn.tcp, target.host, conn_dl,
					has_conn_dl, validate_tls) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('tls', validated_url, err.msg(), 0, err.code())
				}
				conn.ssl = ssl_t
				conn.is_tls = true
			}
		} else if proxy.scheme == 'https' {
			ssl_p := upgrade_tls_with_deadline(mut tcp, proxy.host, conn_dl, has_conn_dl,
				validate_tls) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				tcp.close() or {}
				return make_http_error('tls', validated_url, err.msg(), 0, err.code())
			}
			conn = TransportConn{
				tcp:    tcp
				ssl:    ssl_p
				is_tls: true
				fd:     tcp.sock.handle
				tok:    unsafe { tok }
			}
			if target.scheme == 'https' {
				establish_proxy_connect_tunnel(mut conn, target, proxy, conn_dl, has_conn_dl,
					max_hdr_bytes) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('proxy', validated_url, err.msg(), 0, err.code())
				}
				mut outer_ssl := conn.ssl
				inner_ssl := upgrade_nested_tls_with_deadline(mut outer_ssl, target.host,
					conn_dl, has_conn_dl, validate_tls) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('tls', validated_url, err.msg(), 0, err.code())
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
			if target.scheme == 'https' {
				establish_proxy_connect_tunnel(mut conn, target, proxy, conn_dl, has_conn_dl,
					max_hdr_bytes) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('proxy', validated_url, err.msg(), 0, err.code())
				}
				ssl_t := upgrade_tls_with_deadline(mut conn.tcp, target.host, conn_dl,
					has_conn_dl, validate_tls) or {
					if !isnil(tok) {
						tok.clear_active_fd()
					}
					conn.close_all()
					return make_http_error('tls', validated_url, err.msg(), 0, err.code())
				}
				conn.ssl = ssl_t
				conn.is_tls = true
			}
		}
	} else {
		mut tcp := dial_tcp_with_deadline_policy(target.dial_address(), conn_dl, has_conn_dl,
			tok, ka, target_dial_pol) or {
			return make_http_error('connect', validated_url, err.msg(), 0, err.code())
		}
		if !isnil(tok) {
			tok.set_active_fd(tcp.sock.handle)
		}
		if target.scheme == 'https' {
			ssl_c := upgrade_tls_with_deadline(mut tcp, target.host, conn_dl, has_conn_dl,
				validate_tls) or {
				if !isnil(tok) {
					tok.clear_active_fd()
				}
				tcp.close() or {}
				return make_http_error('tls', validated_url, err.msg(), 0, err.code())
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
	defer {
		if !isnil(tok) {
			tok.clear_active_fd()
		}
		conn.close_all()
	}

	// Write HTTP request headers.
	head_bytes := build_upload_request_head(opts.method, opts.custom_method, target, proxy,
		opts.headers, opts.raw_headers, eff_ct, total_wire_bytes)
	_ = conn.write_all(head_bytes, deadline, has_deadline, eff_idle_ms) or {
		return make_http_error('send', validated_url, err.msg(), 0, err.code())
	}

	// Write multipart prefix if enabled.
	if mp_prefix.len > 0 {
		_ = conn.write_all(mp_prefix, deadline, has_deadline, eff_idle_ms) or {
			return make_http_error('send', validated_url, err.msg(), 0, err.code())
		}
	}

	// Stream file contents in bounded chunks directly from the open FileHandle.
	mut file_sent := u64(0)
	for file_sent < file_size {
		if !isnil(tok) && tok.is_cancelled() {
			return make_http_error_kind('send', .cancelled, validated_url, 'vulpi.plugins.http: upload cancelled',
				0, 0)
		}
		rem := file_size - file_sent
		want := if rem > u64(chunk_size) { chunk_size } else { int(rem) }
		chunk := handle.read(want)!
		if chunk.len == 0 {
			return make_http_error('send', validated_url, 'vulpi.plugins.http: unexpected EOF while streaming upload file',
				0, 0)
		}
		_ = conn.write_all(chunk, deadline, has_deadline, eff_idle_ms) or {
			return make_http_error('send', validated_url, err.msg(), 0, err.code())
		}
		file_sent += u64(chunk.len)
		if cb := opts.on_progress {
			cb(file_sent, file_size)
		}
	}
	if file_size == 0 {
		if cb := opts.on_progress {
			cb(0, 0)
		}
	}

	// Write multipart suffix if enabled.
	if mp_suffix.len > 0 {
		_ = conn.write_all(mp_suffix, deadline, has_deadline, eff_idle_ms) or {
			return make_http_error('send', validated_url, err.msg(), 0, err.code())
		}
	}

	// Read bounded HTTP response.
	mut reader := ConnReader{
		conn: conn
		buf:  []u8{len: 16384}
	}
	resp_head := reader.read_head_bytes(deadline, has_deadline, eff_idle_ms, max_hdr_bytes) or {
		return make_http_error('read', validated_url, err.msg(), 0, err.code())
	}
	status_code, _status_text, raw_hdrs, hdr_map := parse_response_head(resp_head, max_hdrs) or {
		return make_http_error('read', validated_url, err.msg(), 0, err.code())
	}
	resp_limit := if opts.max_response_bytes > 0 {
		opts.max_response_bytes
	} else {
		u64(default_max_bytes)
	}
	mut resp_body := []u8{}
	resp_ptr := &resp_body
	_, _, _ = read_response_body_stream(mut reader, opts.method, status_code, raw_hdrs,
		resp_limit, deadline, has_deadline, eff_idle_ms, c.allow_unclean_tls_eof, tok,
		fn [resp_ptr] (chunk []u8) ! {
			unsafe {
				(*resp_ptr) << chunk
			}
		}) or { return make_http_error('read', validated_url, err.msg(), status_code, err.code()) }

	return UploadResult{
		status_code: status_code
		headers:     hdr_map
		raw_headers: raw_hdrs
		body:        resp_body.bytestr()
		bytes_sent:  file_sent
		total_bytes: file_size
		final_url:   validated_url
	}
}
