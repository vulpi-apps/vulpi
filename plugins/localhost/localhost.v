// Module vulpi.plugins.localhost provides an explicitly loopback-bound,
// capability-gated local HTTP asset and OAuth callback server for Vulpi.
//
// Security guarantees:
//   - Only loopback bind addresses (`127.0.0.1`, `::1`, `localhost`) are accepted.
//   - Ephemeral port `0` (`127.0.0.1:0`) is used by default to avoid port collisions.
//   - All asset paths are strictly canonicalized (rejecting null bytes,
//     `..` segments, URI-encoded traversal, and symlinks escaping `root_dir`).
//   - Responses include `X-Content-Type-Options: nosniff` and `Cache-Control: no-store`.
module localhost

import crypto.rand
import net
import net.http.mime
import net.urllib
import os
import strconv
import sync
import time

// max_request_bytes_default caps an incoming HTTP request header/line read.
pub const max_request_bytes_default = 65536

// hard_max_request_bytes caps `ServerConfig.max_request_bytes` to prevent OOM allocations.
pub const hard_max_request_bytes = 16 * 1024 * 1024

// default_max_asset_bytes caps a single served asset read (256 MiB).
pub const default_max_asset_bytes = u64(256 * 1024 * 1024)

// CallbackCapture records one HTTP request received on an OAuth callback path.
pub struct CallbackCapture {
pub:
	// path is the request path without query string (for example `/callback`).
	path string
	// raw_query is the raw query string without leading `?`.
	raw_query string
	// params holds URL-decoded query key/value pairs.
	params map[string]string
}

// ServerConfig configures a loopback `Server`.
pub struct ServerConfig {
pub:
	// root_dir is the optional filesystem root for serving static assets.
	root_dir string
	// index_file is the fallback index filename when requesting `/`.
	index_file string = 'index.html'
	// host is the bind host (loopback only: `127.0.0.1`, `::1`, or `localhost`).
	host string = '127.0.0.1'
	// port is the TCP port (`0` selects an OS-assigned ephemeral port).
	port u16
	// callback_path is the URL path that captures OAuth loopback callbacks.
	callback_path string = '/callback'
	// read_timeout_ms bounds client socket reads in milliseconds.
	read_timeout_ms int = 5000
	// max_request_bytes bounds the maximum accepted request header size.
	max_request_bytes int = max_request_bytes_default
	// access_token optionally gates static asset requests to callers presenting
	// this secret via `?token=`, `X-Vulpi-Token`, or `Authorization: Bearer`.
	access_token string
	// require_token auto-generates a 128-bit CSPRNG token when `access_token` is empty.
	require_token bool
	// enable_ranges enables HTTP `Accept-Ranges: bytes` and `Range` 206 responses
	// (required for loopback media playback via `<video>`/`<audio>`).
	enable_ranges bool = true
	// max_asset_bytes bounds the maximum single response allocation in bytes.
	max_asset_bytes u64 = default_max_asset_bytes
}

// HttpResponseData represents an HTTP response produced by `handle_http_request`.
pub struct HttpResponseData {
pub:
	// status_code is the HTTP status code (e.g. 200, 206, 403, 404, 405, 416).
	status_code int
	// status_text is the HTTP reason phrase.
	status_text string
	// content_type is the MIME Content-Type header value.
	content_type string
	// headers holds extra response headers (for example `Accept-Ranges`, `Content-Range`).
	headers map[string]string
	// body holds the response payload bytes.
	body []u8
}

// Server is a loopback-bound local HTTP server for assets and OAuth callbacks.
pub struct Server {
pub:
	// config is the validated server configuration.
	config ServerConfig
mut:
	mu           sync.Mutex
	listener     &net.TcpListener = unsafe { nil }
	bound        u16
	running      bool
	stopping     bool
	worker       thread
	callbacks    []CallbackCapture
	root_real    string
	access_token string
}

// validate_loopback_host verifies that `host` resolves strictly to loopback.
pub fn validate_loopback_host(host string) !string {
	trimmed := host.trim_space().to_lower()
	if trimmed == '127.0.0.1' || trimmed == 'localhost' {
		return '127.0.0.1'
	}
	if trimmed == '::1' || trimmed == '[::1]' {
		return '::1'
	}
	return error('vulpi.plugins.localhost: non-loopback bind host "${host}" is denied')
}

// new_server validates `cfg` and constructs a stopped loopback `Server`.
pub fn new_server(cfg ServerConfig) !&Server {
	bind_host := validate_loopback_host(if cfg.host == '' { '127.0.0.1' } else { cfg.host })!
	mut root_real := ''
	if cfg.root_dir.trim_space() != '' {
		if !os.is_dir(cfg.root_dir) {
			return error('vulpi.plugins.localhost: root_dir "${cfg.root_dir}" does not exist or is not a directory')
		}
		root_real = os.real_path(cfg.root_dir)
	}
	norm_cb := if cfg.callback_path == '' {
		'/callback'
	} else if cfg.callback_path.starts_with('/') {
		cfg.callback_path
	} else {
		'/${cfg.callback_path}'
	}
	mut req_cap := if cfg.max_request_bytes > 0 {
		cfg.max_request_bytes
	} else {
		max_request_bytes_default
	}
	if req_cap > hard_max_request_bytes {
		req_cap = hard_max_request_bytes
	}
	mut tok := cfg.access_token.trim_space()
	if cfg.require_token && tok == '' {
		rnd := rand.bytes(16) or {
			return error('vulpi.plugins.localhost: failed to generate access token: ${err.msg()}')
		}
		tok = rnd.hex()
	}
	max_asset := if cfg.max_asset_bytes > 0 && cfg.max_asset_bytes <= u64(0x7fff_ffff) {
		cfg.max_asset_bytes
	} else {
		default_max_asset_bytes
	}
	return &Server{
		config:       ServerConfig{
			root_dir:          cfg.root_dir
			index_file:        if cfg.index_file == '' { 'index.html' } else { cfg.index_file }
			host:              bind_host
			port:              cfg.port
			callback_path:     norm_cb
			read_timeout_ms:   if cfg.read_timeout_ms > 0 { cfg.read_timeout_ms } else { 5000 }
			max_request_bytes: req_cap
			access_token:      tok
			require_token:     cfg.require_token || tok != ''
			enable_ranges:     cfg.enable_ranges
			max_asset_bytes:   max_asset
		}
		root_real:    root_real
		access_token: tok
	}
}

// start binds the loopback listener (using an ephemeral port when `port == 0`)
// and starts the background accept loop.
pub fn (mut s Server) start() !u16 {
	s.mu.lock()
	if s.running {
		p := s.bound
		s.mu.unlock()
		return p
	}
	family := if s.config.host == '::1' { net.AddrFamily.ip6 } else { net.AddrFamily.ip }
	bind_addr := if s.config.host == '::1' {
		'[::1]:${s.config.port}'
	} else {
		'${s.config.host}:${s.config.port}'
	}
	mut ln := net.listen_tcp(family, bind_addr)!
	ln.set_accept_timeout(50 * time.millisecond)
	addr := ln.addr()!
	bound_port := addr.port()!
	s.listener = ln
	s.bound = bound_port
	s.running = true
	s.stopping = false
	s.mu.unlock()
	s.worker = spawn s.serve_loop()
	return bound_port
}

// stop signals the server to stop, closes the listener, and waits for shutdown.
pub fn (mut s Server) stop() ! {
	s.mu.lock()
	if !s.running {
		s.mu.unlock()
		return
	}
	s.stopping = true
	mut ln := s.listener
	s.mu.unlock()
	if !isnil(ln) {
		ln.close() or {}
	}
	s.worker.wait()
	s.mu.lock()
	s.running = false
	s.listener = unsafe { nil }
	s.mu.unlock()
}

// is_running reports whether the loopback server is actively listening.
pub fn (mut s Server) is_running() bool {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.running
}

// port returns the bound TCP port (`0` before `start()`).
pub fn (mut s Server) port() u16 {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.bound
}

// base_url returns the loopback `http://127.0.0.1:<port>` base URL.
pub fn (mut s Server) base_url() string {
	p := s.port()
	host := if s.config.host == '::1' { '[::1]' } else { s.config.host }
	return 'http://${host}:${p}' // DevSkim: ignore DS137138 (loopback-only local server)
}

// token returns the server's configured or generated access token (empty when disabled).
pub fn (s &Server) token() string {
	return s.access_token
}

// asset_url returns a loopback URL for `rel_path`, appending `?token=...` when
// token-gating is active.
pub fn (mut s Server) asset_url(rel_path string) string {
	clean := rel_path.trim_left('/')
	base := '${s.base_url()}/${clean}'
	if s.access_token != '' {
		return '${base}?token=${s.access_token}'
	}
	return base
}

// callbacks returns a snapshot of captured OAuth callback requests.
pub fn (mut s Server) captured_callbacks() []CallbackCapture {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.callbacks.clone()
}

// wait_for_callback waits up to `timeout_ms` for an OAuth callback request.
pub fn (mut s Server) wait_for_callback(timeout_ms int) !CallbackCapture {
	deadline := time.now().add(time.Duration(timeout_ms) * time.millisecond)
	for {
		s.mu.lock()
		if s.callbacks.len > 0 {
			cap := s.callbacks[0]
			s.callbacks.delete(0)
			s.mu.unlock()
			return cap
		}
		running := s.running
		s.mu.unlock()
		if !running {
			return error('vulpi.plugins.localhost: server stopped before callback arrived')
		}
		if time.now() >= deadline {
			return error('vulpi.plugins.localhost: timed out waiting for OAuth callback')
		}
		time.sleep(10 * time.millisecond)
	}
}

// serve_loop accepts and handles incoming loopback connections until stopped.
fn (mut s Server) serve_loop() {
	for {
		s.mu.lock()
		stopping := s.stopping
		mut ln := s.listener
		s.mu.unlock()
		if stopping || isnil(ln) {
			break
		}
		mut conn := ln.accept() or { continue }
		s.handle_connection(mut conn)
	}
}

// handle_connection reads one HTTP request from `conn` and writes the response.
fn (mut s Server) handle_connection(mut conn net.TcpConn) {
	defer { conn.close() or {} }
	conn.set_read_timeout(time.Duration(s.config.read_timeout_ms) * time.millisecond)
	conn.set_write_timeout(time.Duration(s.config.read_timeout_ms) * time.millisecond)
	mut buf := []u8{len: s.config.max_request_bytes}
	n := conn.read(mut buf) or { return }
	if n <= 0 {
		return
	}
	raw := buf[..n].bytestr()
	resp := s.handle_http_request(raw)
	content_len := resp.headers['Content-Length'] or { '${resp.body.len}' }
	mut header := 'HTTP/1.1 ${resp.status_code} ${resp.status_text}\r\n' +
		'Content-Type: ${resp.content_type}\r\n' +
		'Content-Length: ${content_len}\r\n' +
		'X-Content-Type-Options: nosniff\r\n' +
		'Cache-Control: no-store\r\n'
	for k, v in resp.headers {
		low := k.to_lower()
		if low in ['content-type', 'content-length', 'x-content-type-options', 'cache-control',
			'connection'] {
			continue
		}
		header += '${k}: ${v}\r\n'
	}
	header += 'Connection: close\r\n\r\n'
	if resp.body.len > 0 && !raw.starts_with('HEAD ') {
		mut full := []u8{cap: header.len + resp.body.len}
		full << header.bytes()
		full << resp.body
		conn.write(full) or {}
		return
	}
	conn.write_string(header) or {}
}

// handle_http_request routes a raw HTTP/1.1 request string cleanly.
pub fn (mut s Server) handle_http_request(raw string) HttpResponseData {
	norm_raw := raw.replace('\r\n', '\n')
	head_block := norm_raw.all_before('\n\n')
	lines := head_block.split('\n')
	if lines.len == 0 {
		return text_response(400, 'Bad Request', 'bad request')
	}
	first_line := lines[0].trim_space()
	parts := first_line.split(' ')
	if parts.len < 2 {
		return text_response(400, 'Bad Request', 'bad request')
	}
	method := parts[0].to_upper()
	target := parts[1]
	if method != 'GET' && method != 'HEAD' {
		return text_response(405, 'Method Not Allowed', 'method not allowed')
	}
	mut req_headers := map[string]string{}
	for i := 1; i < lines.len; i++ {
		line := lines[i]
		if line.trim_space() == '' {
			continue
		}
		if colon := line.index(':') {
			k := line[..colon].trim_space().to_lower()
			v := line[colon + 1..].trim_space()
			if k != '' {
				req_headers[k] = v
			}
		}
	}
	path_part, raw_query := split_target(target)
	if path_part == s.config.callback_path {
		params := parse_query_params(raw_query)
		s.mu.lock()
		s.callbacks << CallbackCapture{
			path:      path_part
			raw_query: raw_query
			params:    params
		}
		s.mu.unlock()
		html := '<!doctype html><html><body><h1>Authentication complete</h1><p>You may close this window.</p></body></html>'
		return HttpResponseData{
			status_code:  200
			status_text:  'OK'
			content_type: 'text/html; charset=utf-8'
			body:         html.bytes()
		}
	}
	if s.access_token != '' {
		if !s.authorize_request(req_headers, raw_query) {
			return text_response(403, 'Forbidden', 'forbidden')
		}
	}
	if s.root_real == '' {
		return text_response(404, 'Not Found', 'not found')
	}
	resolved := s.resolve_asset_path(path_part) or {
		msg := err.msg()
		if msg.contains('traversal') || msg.contains('escapes') {
			return text_response(403, 'Forbidden', 'forbidden')
		}
		return text_response(404, 'Not Found', 'not found')
	}
	file_size := os.file_size(resolved)
	ct := mime_type_for(resolved)
	if s.config.enable_ranges {
		if range_hdr := req_headers['range'] {
			return s.serve_ranged_asset(resolved, file_size, ct, range_hdr, method == 'HEAD')
		}
	}
	if file_size > s.config.max_asset_bytes || file_size > u64(0x7fff_ffff) {
		return text_response(413, 'Payload Too Large', 'payload too large')
	}
	mut hdrs := map[string]string{}
	if s.config.enable_ranges {
		hdrs['Accept-Ranges'] = 'bytes'
	}
	hdrs['Content-Length'] = '${file_size}'
	if method == 'HEAD' {
		return HttpResponseData{
			status_code:  200
			status_text:  'OK'
			content_type: ct
			headers:      hdrs
			body:         []u8{}
		}
	}
	data := os.read_bytes(resolved) or {
		return text_response(404, 'Not Found', 'not found')
	}
	return HttpResponseData{
		status_code:  200
		status_text:  'OK'
		content_type: ct
		headers:      hdrs
		body:         data
	}
}

fn (s &Server) authorize_request(req_headers map[string]string, raw_query string) bool {
	if tok := req_headers['x-vulpi-token'] {
		if constant_time_eq(tok.trim_space(), s.access_token) {
			return true
		}
	}
	if auth := req_headers['authorization'] {
		trimmed := auth.trim_space()
		if trimmed.len > 7 && trimmed[..7].to_lower() == 'bearer ' {
			if constant_time_eq(trimmed[7..].trim_space(), s.access_token) {
				return true
			}
		}
	}
	if raw_query != '' {
		params := parse_query_params(raw_query)
		if qtok := params['token'] {
			if constant_time_eq(qtok.trim_space(), s.access_token) {
				return true
			}
		}
	}
	return false
}

fn constant_time_eq(a string, b string) bool {
	if a.len != b.len {
		return false
	}
	mut diff := u8(0)
	for i := 0; i < a.len; i++ {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}

fn (s &Server) serve_ranged_asset(resolved string, file_size u64, ct string, range_hdr string, is_head bool) HttpResponseData {
	if file_size == 0 {
		return HttpResponseData{
			status_code:  416
			status_text:  'Range Not Satisfiable'
			content_type: 'text/plain; charset=utf-8'
			headers:      {
				'Accept-Ranges': 'bytes'
				'Content-Range': 'bytes */0'
			}
			body:         'range not satisfiable'.bytes()
		}
	}
	start, end, ok := parse_byte_range(range_hdr, file_size)
	if !ok {
		return HttpResponseData{
			status_code:  416
			status_text:  'Range Not Satisfiable'
			content_type: 'text/plain; charset=utf-8'
			headers:      {
				'Accept-Ranges': 'bytes'
				'Content-Range': 'bytes */${file_size}'
			}
			body:         'range not satisfiable'.bytes()
		}
	}
	slice_len := end - start + 1
	if slice_len > s.config.max_asset_bytes || slice_len > u64(0x7fff_ffff) {
		return text_response(413, 'Payload Too Large', 'payload too large')
	}
	hdrs := {
		'Accept-Ranges':  'bytes'
		'Content-Range':  'bytes ${start}-${end}/${file_size}'
		'Content-Length': '${slice_len}'
	}
	if is_head {
		return HttpResponseData{
			status_code:  206
			status_text:  'Partial Content'
			content_type: ct
			headers:      hdrs
			body:         []u8{}
		}
	}
	mut f := os.open(resolved) or {
		return text_response(404, 'Not Found', 'not found')
	}
	defer { f.close() }
	f.seek(i64(start), .start) or {
		return text_response(500, 'Internal Server Error', 'seek failed')
	}
	mut buf := []u8{len: int(slice_len)}
	mut total := 0
	for total < int(slice_len) {
		n := f.read(mut buf[total..]) or { break }
		if n <= 0 {
			break
		}
		total += n
	}
	return HttpResponseData{
		status_code:  206
		status_text:  'Partial Content'
		content_type: ct
		headers:      {
			'Accept-Ranges':  'bytes'
			'Content-Range':  'bytes ${start}-${end}/${file_size}'
			'Content-Length': '${total}'
		}
		body:         buf[..total].clone()
	}
}

fn parse_byte_range(hdr string, total u64) (u64, u64, bool) {
	trimmed := hdr.trim_space()
	if trimmed.len < 6 || trimmed[..6].to_lower() != 'bytes=' {
		return 0, 0, false
	}
	spec := trimmed[6..].trim_space()
	// Reject multi-range specs for simplicity & safety.
	if spec == '' || spec.contains(',') {
		return 0, 0, false
	}
	dash := spec.index('-') or { return 0, 0, false }
	left := spec[..dash].trim_space()
	right := spec[dash + 1..].trim_space()
	if left == '' && right == '' {
		return 0, 0, false
	}
	if left == '' {
		suffix := strconv.parse_uint(right, 10, 64) or { return 0, 0, false }
		if suffix == 0 {
			return 0, 0, false
		}
		if suffix >= total {
			return 0, total - 1, true
		}
		return total - suffix, total - 1, true
	}
	start := strconv.parse_uint(left, 10, 64) or { return 0, 0, false }
	if start >= total {
		return 0, 0, false
	}
	if right == '' {
		return start, total - 1, true
	}
	mut end := strconv.parse_uint(right, 10, 64) or { return 0, 0, false }
	if end < start {
		return 0, 0, false
	}
	if end >= total {
		end = total - 1
	}
	return start, end, true
}

// resolve_asset_path strictly canonicalizes `req_path` within `root_dir`,
// blocking null bytes, `..` traversal, percent-encoded traversal, and
// symlinks escaping `root_dir`.
pub fn (s Server) resolve_asset_path(req_path string) !string {
	if s.root_real == '' {
		return error('vulpi.plugins.localhost: no root_dir configured')
	}
	decoded := decode_path_layers(req_path)!
	if decoded.contains('\0') {
		return error('vulpi.plugins.localhost: traversal denied (null byte)')
	}
	norm := decoded.replace('\\', '/')
	mut segments := []string{}
	for seg in norm.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		if seg == '..' {
			return error('vulpi.plugins.localhost: traversal denied (.. segment)')
		}
		segments << seg
	}
	rel := if segments.len == 0 { s.config.index_file } else { segments.join('/') }
	candidate := os.join_path(s.root_real, rel)
	if os.is_dir(candidate) {
		index_candidate := os.join_path(candidate, s.config.index_file)
		return verify_within_root(s.root_real, index_candidate)
	}
	return verify_within_root(s.root_real, candidate)
}

// verify_within_root resolves `candidate` and verifies containment inside `root_real`.
fn verify_within_root(root_real string, candidate string) !string {
	if !os.exists(candidate) {
		return error('vulpi.plugins.localhost: asset not found')
	}
	real_target := os.real_path(candidate)
	norm_root := root_real.replace('\\', '/').trim_right('/')
	norm_target := real_target.replace('\\', '/')
	if norm_target != norm_root && !norm_target.starts_with(norm_root + '/') {
		return error('vulpi.plugins.localhost: symlink escapes root_dir')
	}
	if !os.is_file(real_target) {
		return error('vulpi.plugins.localhost: target is not a regular file')
	}
	return real_target
}

// mime_type_for returns a safe Content-Type header value for `path`.
pub fn mime_type_for(path string) string {
	ext := os.file_ext(path).trim_left('.').to_lower()
	match ext {
		'html', 'htm' { return 'text/html; charset=utf-8' }
		'js', 'mjs' { return 'application/javascript; charset=utf-8' }
		'css' { return 'text/css; charset=utf-8' }
		'json' { return 'application/json; charset=utf-8' }
		'ico' { return 'image/x-icon' }
		'txt' { return 'text/plain; charset=utf-8' }
		'mp4', 'm4v' { return 'video/mp4' }
		'webm' { return 'video/webm' }
		'ogv', 'ogg' { return 'video/ogg' }
		'mp3' { return 'audio/mpeg' }
		'wav' { return 'audio/wav' }
		'm4a' { return 'audio/mp4' }
		'aac' { return 'audio/aac' }
		'flac' { return 'audio/flac' }
		else {}
	}
	mt := mime.get_mime_type(ext)
	if mt == '' {
		return 'application/octet-stream'
	}
	if mt.starts_with('text/') {
		return '${mt}; charset=utf-8'
	}
	return mt
}

// parse_query_params parses a URL query string into decoded key/value pairs.
pub fn parse_query_params(raw_query string) map[string]string {
	mut out := map[string]string{}
	if raw_query.trim_space() == '' {
		return out
	}
	vals := urllib.parse_query(raw_query) or { return out }
	for k, v_list in vals.to_map() {
		out[k] = if v_list.len > 0 { v_list[0] } else { '' }
	}
	return out
}

fn text_response(code int, status string, msg string) HttpResponseData {
	return HttpResponseData{
		status_code:  code
		status_text:  status
		content_type: 'text/plain; charset=utf-8'
		body:         msg.bytes()
	}
}

fn split_target(target string) (string, string) {
	if q := target.index('?') {
		return target[..q], target[q + 1..]
	}
	return target, ''
}

fn decode_path_layers(input string) !string {
	mut cur := input
	for _ in 0 .. 4 {
		if cur.contains('\0') {
			return error('vulpi.plugins.localhost: traversal denied (null byte)')
		}
		norm := cur.replace('\\', '/')
		for seg in norm.split('/') {
			if seg == '..' {
				return error('vulpi.plugins.localhost: traversal denied (.. segment)')
			}
		}
		next := urllib.path_unescape(cur) or {
			return error('vulpi.plugins.localhost: malformed percent-encoded path')
		}
		if next == cur {
			break
		}
		cur = next
	}
	return cur
}
