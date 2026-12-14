// Custom URI scheme handler (`vulpi://` static/embedded assets, `vulpi://ipc-bin/`
// zero-port binary IPC transfers, and host-registered schemes such as `dezapp://`
// or `asset://`) with strict path canonicalization (`../` rejection), HTTP `Range`
// (`206 Partial Content`) disk streaming, `SchemeGate` readiness locking (`503`),
// CORS/security headers, MIME type mapping, SPA fallback, and Content-Security-Policy.
module webview

import net.http.mime as http_mime
import net.urllib
import os
import strings
import sync
import time
import vulpi.capabilities
import vulpi.ipc

// protocol_stream_chunk_bytes caps the default single-chunk slice size (2 MiB)
// when an open-ended `Range: bytes=start-` request is materialized in memory;
// native streaming shims read incrementally from `file_path` using O(1) RAM.
pub const protocol_stream_chunk_bytes = u64(2 * 1024 * 1024)

// AssetEntry holds one registered static, embedded, or disk-backed web asset.
pub struct AssetEntry {
pub:
	// data holds the raw asset bytes when buffered in memory.
	data []u8
	// mime_type is the HTTP Content-Type (e.g. `text/html; charset=utf-8`).
	mime_type string
	// file_path optionally points to an on-disk file for zero-copy/ranged streaming.
	file_path string
}

// ProtocolRequest represents an incoming custom URI scheme request forwarded
// by a platform backend (Linux WebKitGTK, macOS WKURLSchemeHandler, Windows WebView2).
pub struct ProtocolRequest {
pub:
	// uri is the full requested URI (e.g. `dezapp://localhost/index.html`).
	uri string
	// scheme is the lowercase URI scheme (e.g. `vulpi`, `dezapp`, `asset`).
	scheme string
	// host is the lowercase authority host (e.g. `app`, `localhost`).
	host string
	// path is the raw URI path component before cleaning.
	path string
	// method is the uppercase HTTP verb (`GET`, `HEAD`, `OPTIONS`, etc.).
	method string = 'GET'
	// headers carries incoming request headers (keys normalized or raw).
	headers map[string]string
	// range is the raw HTTP `Range` header value if supplied.
	range string
}

// header looks up `name` case-insensitively in `r.headers`.
pub fn (r ProtocolRequest) header(name string) string {
	if r.headers.len == 0 {
		return ''
	}
	// HTTP field names are ASCII. Compare them without allocating lowercase
	// strings, keeping the original Unicode behavior for custom headers.
	ascii := name.is_pure_ascii()
	mut lower_name := ''
	for k, v in r.headers {
		if ascii && k.is_pure_ascii() {
			if strings.equal_fold(k, name) {
				return v
			}
			continue
		}
		if lower_name == '' {
			lower_name = name.to_lower()
		}
		if k.to_lower() == lower_name {
			return v
		}
	}
	return ''
}

// effective_range returns the `Range` header value from `r.range` or `r.headers`.
pub fn (r ProtocolRequest) effective_range() string {
	value := r.range.trim_space()
	if value != '' {
		return value
	}
	return r.header('Range').trim_space()
}

// CustomProtocolHandler handles custom URI scheme requests registered by host apps.
pub type CustomProtocolHandler = fn (ProtocolRequest) !ProtocolResponse

// CustomSchemeOptions configures routing behavior for a registered custom URI
// scheme handler.
pub struct CustomSchemeOptions {
pub:
	// allow_raw_uri delegates requests with traversal-shaped or non-canonical
	// paths to the handler (with `req.path == ''` and intact `req.uri`) instead
	// of returning HTTP `400` fail-closed before calling the handler.
	allow_raw_uri bool
}

// ProtocolResponse represents a resolved custom URI response.
pub struct ProtocolResponse {
pub:
	// status is the HTTP status code (200, 204, 206, 400, 403, 404, 416, 503).
	status int
	// reason is the HTTP reason phrase.
	reason string
	// mime_type is the response Content-Type.
	mime_type string
	// body holds the buffered response payload bytes (empty when `file_path` streams).
	body []u8
	// headers holds security, caching, CORS, and range response headers.
	headers map[string]string
	// file_path optionally points to a disk file to stream directly `[range_start..range_end]`.
	file_path string
	// total_size records the full resource byte size for ranged/streamed responses.
	total_size u64
	// range_start is the inclusive starting byte offset when `is_partial` or streaming.
	range_start u64
	// range_end is the inclusive ending byte offset when `is_partial` or streaming.
	range_end u64
	// is_partial marks a `206 Partial Content` ranged slice response.
	is_partial bool
}

// SchemeGate holds a thread-safe fail-closed readiness lock for a custom scheme
// so requests return `503 Service Unavailable` until content rule lists or
// security guards finish installing.
@[heap]
pub struct SchemeGate {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	ready     bool
	error_msg string
	ready_ch  chan bool = chan bool{}
}

// new_scheme_gate allocates a new unready `SchemeGate`.
pub fn new_scheme_gate() &SchemeGate {
	return &SchemeGate{
		mu:       sync.new_mutex()
		ready_ch: chan bool{}
	}
}

// is_ready reports whether the gate has been opened.
pub fn (g &SchemeGate) is_ready() bool {
	mut gate := unsafe { g }
	gate.mu.lock()
	defer { gate.mu.unlock() }
	return gate.ready
}

// set_ready opens the gate so requests on the associated scheme may proceed.
pub fn (mut g SchemeGate) set_ready() {
	g.mu.lock()
	was_ready := g.ready
	g.ready = true
	g.error_msg = ''
	if !was_ready {
		g.ready_ch.close()
	}
	g.mu.unlock()
}

// set_failed marks the gate failed closed with `reason`.
pub fn (mut g SchemeGate) set_failed(reason string) {
	g.mu.lock()
	if g.ready {
		g.ready_ch = chan bool{}
	}
	g.ready = false
	g.error_msg = reason
	g.mu.unlock()
}

// reset closes the gate back to the unready state.
pub fn (mut g SchemeGate) reset() {
	g.mu.lock()
	if g.ready {
		g.ready_ch = chan bool{}
	}
	g.ready = false
	g.error_msg = ''
	g.mu.unlock()
}

// wait_ready blocks up to `timeout_ms` waiting for `is_ready()` to become true.
pub fn (g &SchemeGate) wait_ready(timeout_ms int) bool {
	mut gate := unsafe { g }
	gate.mu.lock()
	if gate.ready {
		gate.mu.unlock()
		return true
	}
	if timeout_ms <= 0 {
		gate.mu.unlock()
		return false
	}
	ch := gate.ready_ch
	gate.mu.unlock()
	timeout := i64(timeout_ms) * time.millisecond
	select {
		_ := <-ch {
			return g.is_ready()
		}
		timeout {
			return g.is_ready()
		}
	}
	return false
}

// ProtocolRegistry stores registered static, embedded, and disk-backed assets,
// custom URI scheme handlers, readiness gates, and an optional `ipc.BinaryStore`.
@[heap]
pub struct ProtocolRegistry {
mut:
	mu           &sync.RwMutex = sync.new_rwmutex()
	assets       map[string]AssetEntry
	spa_fallback bool = true
	csp          string
	binary_store &ipc.BinaryStore = unsafe { nil }
	schemes      map[string]CustomProtocolHandler
	scheme_opts  map[string]CustomSchemeOptions
	gates        map[string]&SchemeGate
	cors_origin  string = '*'
}

// Clone the common header maps per request so range and policy changes
// never affect another response. Only app assets receive the registry CSP.
const asset_response_headers = response_header_defaults(true, true)
const asset_headers_without_cors = response_header_defaults(true, false)
const binary_response_headers = response_header_defaults(false, true)
const binary_headers_without_cors = response_header_defaults(false, false)

fn response_header_defaults(asset bool, cors bool) map[string]string {
	mut headers := {
		'Content-Type': ''
	}
	if asset {
		headers['Content-Security-Policy'] = default_csp_header
	}
	headers['X-Content-Type-Options'] = 'nosniff'
	headers['Cache-Control'] = 'no-store'
	headers['Accept-Ranges'] = 'bytes'
	if cors {
		headers['Access-Control-Allow-Origin'] = '*'
		headers['Access-Control-Expose-Headers'] = 'Content-Range, Content-Length, Accept-Ranges'
	}
	return headers
}

fn response_headers_with_origin(defaults map[string]string, without_cors map[string]string, origin string) map[string]string {
	if origin == '' {
		return without_cors.clone()
	}
	mut headers := defaults.clone()
	if origin != '*' {
		headers['Access-Control-Allow-Origin'] = origin
	}
	return headers
}

// g_default_protocol_registry is the shared registry used by native
// custom URI scheme handlers (`webkit_web_context_register_uri_scheme`,
// `WKURLSchemeHandler`, and `WebResourceRequested`).
const g_default_protocol_registry = new_protocol_registry()

// default_protocol_registry returns the process-wide `ProtocolRegistry`.
pub fn default_protocol_registry() &ProtocolRegistry {
	return g_default_protocol_registry
}

// new_protocol_registry allocates a fresh, thread-safe `ProtocolRegistry`.
pub fn new_protocol_registry() &ProtocolRegistry {
	return &ProtocolRegistry{
		mu:           sync.new_rwmutex()
		spa_fallback: true
		csp:          default_csp_header
		cors_origin:  '*'
	}
}

// set_csp sets the Content-Security-Policy header emitted on `vulpi://app/`
// responses. Passing an empty string restores `default_csp_header`.
pub fn (mut r ProtocolRegistry) set_csp(csp string) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.csp = if csp.trim_space() != '' { csp.trim_space() } else { default_csp_header }
}

// set_cors_origin sets the default `Access-Control-Allow-Origin` header value
// emitted on custom scheme responses (empty disables default CORS header).
pub fn (mut r ProtocolRegistry) set_cors_origin(origin string) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.cors_origin = origin.trim_space()
}

// set_spa_fallback enables or disables `/index.html` fallback for extensionless paths.
pub fn (mut r ProtocolRegistry) set_spa_fallback(enabled bool) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.spa_fallback = enabled
}

// attach_binary_store binds `store` to serve `vulpi://ipc-bin/<id>` requests.
pub fn (mut r ProtocolRegistry) attach_binary_store(store &ipc.BinaryStore) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.binary_store = unsafe { store }
}

// is_valid_custom_scheme reports whether `scheme` is a valid non-reserved
// custom URI scheme identifier (RFC 3986 ASCII scheme syntax).
pub fn is_valid_custom_scheme(scheme string) bool {
	s := scheme.trim_space().to_lower()
	if s == '' {
		return false
	}
	if s in ['http', 'https', 'file', 'about', 'javascript', 'data', 'vbscript', 'blob', 'ws',
		'wss', 'ftp'] {
		return false
	}
	first := s[0]
	if !(first >= `a` && first <= `z`) {
		return false
	}
	for ch in s {
		ok := (ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `+` || ch == `-`
			|| ch == `.`
		if !ok {
			return false
		}
	}
	return true
}

// register_scheme_handler registers a dynamic `CustomProtocolHandler` for `scheme`
// (for example `dezapp` or `asset`). By default, traversal-shaped paths fail
// closed with HTTP `400` before invoking the handler.
pub fn (mut r ProtocolRegistry) register_scheme_handler(scheme string, handler CustomProtocolHandler) ! {
	r.register_scheme_handler_with_options(scheme, handler, CustomSchemeOptions{})!
}

// register_scheme_handler_with_options registers a dynamic `CustomProtocolHandler`
// for `scheme` with explicit `CustomSchemeOptions` (for example `allow_raw_uri`).
pub fn (mut r ProtocolRegistry) register_scheme_handler_with_options(scheme string, handler CustomProtocolHandler, opts CustomSchemeOptions) ! {
	norm := scheme.trim_space().to_lower()
	if !is_valid_custom_scheme(norm) || norm == 'vulpi' {
		return error('webview.protocol: invalid or reserved custom scheme "${scheme}"')
	}
	if handler == unsafe { nil } {
		return error('webview.protocol: handler must not be nil')
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	r.schemes[norm] = handler
	r.scheme_opts[norm] = opts
}

// unregister_scheme_handler removes a previously registered custom scheme handler.
pub fn (mut r ProtocolRegistry) unregister_scheme_handler(scheme string) {
	norm := scheme.trim_space().to_lower()
	r.mu.lock()
	defer { r.mu.unlock() }
	r.schemes.delete(norm)
	r.scheme_opts.delete(norm)
	r.gates.delete(norm)
}

// registered_schemes returns all custom schemes currently registered on `r`.
pub fn (r &ProtocolRegistry) registered_schemes() []string {
	mut reg := unsafe { r }
	reg.mu.rlock()
	defer { reg.mu.runlock() }
	mut out := []string{cap: reg.schemes.len}
	for s, _ in reg.schemes {
		out << s
	}
	return out
}

// set_scheme_gate enables or disables a fail-closed `SchemeGate` for `scheme`.
// When `gated` is true, requests on `scheme` fail closed with `503` until
// `mark_scheme_ready(scheme)` is called.
pub fn (mut r ProtocolRegistry) set_scheme_gate(scheme string, gated bool) &SchemeGate {
	norm := scheme.trim_space().to_lower()
	r.mu.lock()
	defer { r.mu.unlock() }
	if !gated {
		r.gates.delete(norm)
		mut open_gate := new_scheme_gate()
		open_gate.set_ready()
		return open_gate
	}
	if existing := r.gates[norm] {
		existing.reset()
		return existing
	}
	gate := new_scheme_gate()
	r.gates[norm] = gate
	return gate
}

// mark_scheme_ready opens the `SchemeGate` for `scheme` so requests can proceed.
pub fn (mut r ProtocolRegistry) mark_scheme_ready(scheme string) {
	norm := scheme.trim_space().to_lower()
	r.mu.rlock()
	mut gate := r.gates[norm] or {
		r.mu.runlock()
		return
	}
	r.mu.runlock()
	gate.set_ready()
}

// mark_all_gates_ready opens every active `SchemeGate` on `r`.
pub fn (mut r ProtocolRegistry) mark_all_gates_ready() {
	r.mu.rlock()
	mut list := []&SchemeGate{cap: r.gates.len}
	for _, g in r.gates {
		list << g
	}
	r.mu.runlock()
	for mut g in list {
		g.set_ready()
	}
}

// scheme_gate returns the `SchemeGate` for `scheme` if gated, or `none`.
pub fn (r &ProtocolRegistry) scheme_gate(scheme string) ?&SchemeGate {
	norm := scheme.trim_space().to_lower()
	mut reg := unsafe { r }
	reg.mu.rlock()
	defer { reg.mu.runlock() }
	if g := reg.gates[norm] {
		return g
	}
	return none
}

// register_asset registers binary bytes under `path` for `vulpi://app/<path>`.
// Traversal segments (`..`, `%2e%2e`, null bytes) are rejected.
pub fn (mut r ProtocolRegistry) register_asset(path string, data []u8, mime_type string) ! {
	cleaned := clean_protocol_path(path)!
	resolved_path := if cleaned == '' { 'index.html' } else { cleaned }
	resolved_mime := if mime_type.trim_space() != '' {
		mime_type.trim_space()
	} else {
		mime_type_for_path(resolved_path)
	}
	// Finish the potentially large copy before blocking registry readers.
	entry := AssetEntry{
		data:      snapshot_bytes(data)
		mime_type: resolved_mime
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	r.assets[resolved_path] = entry
}

// register_file_asset registers a disk-backed asset under `path` for `vulpi://app/<path>`
// so large media can stream via HTTP `206 Range` without pre-loading into RAM.
pub fn (mut r ProtocolRegistry) register_file_asset(path string, file_path string, mime_type string) ! {
	cleaned := clean_protocol_path(path)!
	resolved_path := if cleaned == '' { 'index.html' } else { cleaned }
	fp := file_path.trim_space()
	if fp == '' || fp.contains('\0') {
		return error('webview.protocol: invalid file_path "${file_path}"')
	}
	if !os.is_file(fp) {
		return error('webview.protocol: file asset does not exist "${fp}"')
	}
	resolved_mime := if mime_type.trim_space() != '' {
		mime_type.trim_space()
	} else {
		mime_type_for_path(resolved_path)
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	r.assets[resolved_path] = AssetEntry{
		mime_type: resolved_mime
		file_path: fp
	}
}

// register_text_asset registers UTF-8 text under `path` for `vulpi://app/<path>`.
pub fn (mut r ProtocolRegistry) register_text_asset(path string, text string, mime_type string) ! {
	r.register_asset(path, text.bytes(), mime_type)!
}

// register_assets_map registers a map of relative path -> bytes with
// automatic MIME type inference.
pub fn (mut r ProtocolRegistry) register_assets_map(assets map[string][]u8) ! {
	for path, data in assets {
		r.register_asset(path, data, '')!
	}
}

// clear removes all registered assets, custom schemes, gates, and resets defaults.
pub fn (mut r ProtocolRegistry) clear() {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.assets.clear()
	r.schemes.clear()
	r.scheme_opts.clear()
	r.gates.clear()
	r.spa_fallback = true
	r.csp = default_csp_header
	r.cors_origin = '*'
	r.binary_store = unsafe { nil }
}

struct ProtocolTarget {
	scheme string
	host   string
	path   string
}

fn parse_general_protocol_uri(uri string) !ProtocolTarget {
	parsed := urllib.parse(uri)!
	return ProtocolTarget{
		scheme: parsed.scheme
		host:   parsed.host
		path:   parsed.path
	}
}

// Only literal built-in authorities and unreserved ASCII path bytes need
// no URL decoding. Leave all other syntax to urllib. The resolver still
// applies clean_protocol_path to the selected path before asset lookup.
fn parse_protocol_uri(uri string) !ProtocolTarget {
	host := if uri.starts_with('vulpi://app/') {
		'app'
	} else if uri.starts_with('vulpi://ipc-bin/') {
		'ipc-bin'
	} else if uri.starts_with('vulpi://localhost/') {
		'localhost'
	} else {
		return parse_general_protocol_uri(uri)
	}
	start := 'vulpi://'.len + host.len
	for i in start .. uri.len {
		c := uri[i]
		if !c.is_alnum() && c !in [`/`, `-`, `.`, `_`, `~`] {
			return parse_general_protocol_uri(uri)
		}
	}
	return ProtocolTarget{
		scheme: 'vulpi'
		host:   host
		path:   uri[start..]
	}
}

// resolve_uri resolves a `GET` request for `raw_uri` into a `ProtocolResponse`.
pub fn (mut r ProtocolRegistry) resolve_uri(raw_uri string) !ProtocolResponse {
	return r.resolve_request(ProtocolRequest{
		uri:    raw_uri
		method: 'GET'
	})
}

// resolve_request resolves `req` (including HTTP `HEAD`, `Range`, CORS/security headers,
// `SchemeGate` `503` checks, disk-backed assets, `vulpi://`, and custom schemes).
pub fn (mut r ProtocolRegistry) resolve_request(req ProtocolRequest) !ProtocolResponse {
	return r.resolve_with_body_mode(req, .snapshot)
}

enum ResponseBodyMode {
	snapshot
	native_copy
}

// Native backends synchronously copy buffered data into their own streams.
// Keep this path private so public responses remain independent snapshots.
fn resolve_native_protocol_request(req ProtocolRequest) !ProtocolResponse {
	mut reg := default_protocol_registry()
	return reg.resolve_with_body_mode(req, .native_copy)
}

// Preserve explicit request overrides. Most schemes and hosts arrive as
// lowercase ASCII, so only mixed-case or Unicode inputs need a new string.
fn protocol_component(override_value string, parsed string) string {
	trimmed := override_value.trim_space()
	value := if trimmed == '' { parsed } else { trimmed }
	for b in value {
		if b >= 0x80 || (b >= `A` && b <= `Z`) {
			return value.to_lower()
		}
	}
	return value
}

fn (mut r ProtocolRegistry) resolve_with_body_mode(req ProtocolRequest, mode ResponseBodyMode) !ProtocolResponse {
	trimmed := req.uri.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return error('webview.protocol: empty or null URI')
	}
	parsed := parse_protocol_uri(trimmed) or {
		return error('webview.protocol: invalid URI "${req.uri}"')
	}
	scheme := protocol_component(req.scheme, parsed.scheme)
	host := protocol_component(req.host, parsed.host)
	raw_path := if req.path != '' { req.path } else { parsed.path }
	method := if req.method == 'GET' || req.method.trim_space() == '' {
		'GET'
	} else {
		req.method.trim_space().to_upper()
	}
	range_hdr := req.effective_range()

	r.mu.rlock()
	gate := r.gates[scheme] or { unsafe { nil } }
	custom_handler := r.schemes[scheme] or { unsafe { nil } }
	custom_opts := r.scheme_opts[scheme] or { CustomSchemeOptions{} }
	mut store := r.binary_store
	cors_origin := r.cors_origin
	csp := r.csp
	spa := r.spa_fallback
	r.mu.runlock()

	if gate != unsafe { nil } && !gate.is_ready() {
		mut headers := {
			'X-Content-Type-Options': 'nosniff'
			'Cache-Control':          'no-store'
		}
		if cors_origin != '' {
			headers['Access-Control-Allow-Origin'] = cors_origin
		}
		return ProtocolResponse{
			status:    503
			reason:    'Service Unavailable'
			mime_type: 'text/plain; charset=utf-8'
			body:      'Scheme security rules initializing'.bytes()
			headers:   headers
		}
	}

	if method == 'OPTIONS' && (custom_handler != unsafe { nil } || scheme == 'vulpi') {
		mut opts_headers := {
			'X-Content-Type-Options': 'nosniff'
			'Cache-Control':          'no-store'
			'Accept-Ranges':          'bytes'
		}
		if cors_origin != '' {
			opts_headers['Access-Control-Allow-Origin'] = cors_origin
			opts_headers['Access-Control-Allow-Methods'] = 'GET, HEAD, OPTIONS'
			opts_headers['Access-Control-Allow-Headers'] = 'Range, Content-Type'
		}
		return ProtocolResponse{
			status:    204
			reason:    'No Content'
			mime_type: 'text/plain; charset=utf-8'
			headers:   opts_headers
		}
	}

	if custom_handler != unsafe { nil } {
		mut custom_path := ''
		if cleaned_custom := clean_protocol_path(raw_path) {
			custom_path = cleaned_custom
		} else if !custom_opts.allow_raw_uri {
			// Fail closed on traversal (`..`, `%2e%2e`, NUL bytes) before delegating
			// to custom protocol handlers (H-4) unless explicitly opted in.
			return finalize_protocol_response(ProtocolResponse{
				status:    400
				reason:    'Bad Request'
				mime_type: 'text/plain; charset=utf-8'
				body:      'Invalid path'.bytes()
			}, method, '', cors_origin)
		}
		norm_req := ProtocolRequest{
			uri:     trimmed
			scheme:  scheme
			host:    host
			path:    custom_path
			method:  method
			headers: req.headers
			range:   range_hdr
		}
		resp := custom_handler(norm_req)!
		return finalize_protocol_response(resp, method, range_hdr, cors_origin)
	}

	cleaned := clean_protocol_path(raw_path)!

	if scheme != 'vulpi' {
		return error('webview.protocol: unsupported scheme "${scheme}"')
	}

	if host == 'ipc-bin' {
		return resolve_ipc_bin(mut store, cleaned, method, range_hdr, cors_origin, mode)
	}
	if host != 'app' && host != 'localhost' {
		return ProtocolResponse{
			status:    404
			reason:    'Not Found'
			mime_type: 'text/plain; charset=utf-8'
			body:      'Unknown vulpi host'.bytes()
			headers:   {
				'X-Content-Type-Options': 'nosniff'
				'Cache-Control':          'no-store'
			}
		}
	}

	req_path := if cleaned == '' { 'index.html' } else { cleaned }
	r.mu.rlock()
	mut found := true
	mut entry := r.assets[req_path] or {
		found = false
		AssetEntry{}
	}
	if !found && spa && !has_file_extension(req_path) {
		if fallback := r.assets['index.html'] {
			entry = fallback
			found = true
		}
	}
	r.mu.runlock()
	if !found {
		mut headers404 := {
			'X-Content-Type-Options':  'nosniff'
			'Content-Security-Policy': csp
			'Cache-Control':           'no-store'
		}
		if cors_origin != '' {
			headers404['Access-Control-Allow-Origin'] = cors_origin
		}
		return ProtocolResponse{
			status:    404
			reason:    'Not Found'
			mime_type: 'text/plain; charset=utf-8'
			body:      if method == 'HEAD' {
				[]u8{}
			} else {
				'Asset not found: ${req_path}'.bytes()
			}
			headers:   headers404
		}
	}
	mut headers := response_headers_with_origin(asset_response_headers, asset_headers_without_cors, cors_origin)
	headers['Content-Type'] = entry.mime_type
	if csp != default_csp_header {
		headers['Content-Security-Policy'] = csp
	}
	if entry.file_path != '' {
		return finish_file_response(entry.file_path, entry.mime_type, method == 'HEAD',
			range_hdr, mut headers)
	}
	return finish_bytes_response(entry.data, entry.mime_type, method, range_hdr, mut headers, mode)
}

// resolve_ipc_bin serves a binary payload from the attached `ipc.BinaryStore`.
fn resolve_ipc_bin(mut store ipc.BinaryStore, id string, method string, range_hdr string, cors_origin string, mode ResponseBodyMode) !ProtocolResponse {
	if id == '' || id.contains('/') {
		return error('webview.protocol: invalid ipc-bin id "${id}"')
	}
	if store == unsafe { nil } {
		return ProtocolResponse{
			status:    404
			reason:    'Not Found'
			mime_type: 'text/plain; charset=utf-8'
			body:      'BinaryStore not attached'.bytes()
			headers:   {
				'X-Content-Type-Options': 'nosniff'
				'Cache-Control':          'no-store'
			}
		}
	}
	payload := store.get(id) or {
		return ProtocolResponse{
			status:    404
			reason:    'Not Found'
			mime_type: 'text/plain; charset=utf-8'
			body:      'Binary payload not found'.bytes()
			headers:   {
				'X-Content-Type-Options': 'nosniff'
				'Cache-Control':          'no-store'
			}
		}
	}
	mut headers := response_headers_with_origin(binary_response_headers, binary_headers_without_cors, cors_origin)
	headers['Content-Type'] = payload.mime_type
	return finish_bytes_response(payload.data, payload.mime_type, method, range_hdr, mut headers, mode)
}

// finalize_protocol_response normalizes headers, applies `Range` slicing if a
// custom handler returned a full `file_path` or `body` without handling ranges itself,
// and strips the body for `HEAD` requests.
fn finalize_protocol_response(resp ProtocolResponse, method string, range_hdr string, default_cors string) !ProtocolResponse {
	mut headers := resp.headers.clone()
	if 'X-Content-Type-Options' !in headers {
		headers['X-Content-Type-Options'] = 'nosniff'
	}
	if 'Cache-Control' !in headers {
		headers['Cache-Control'] = 'no-store'
	}
	if default_cors != '' && 'Access-Control-Allow-Origin' !in headers {
		headers['Access-Control-Allow-Origin'] = default_cors
	}
	if resp.file_path != '' && resp.status == 200 && !resp.is_partial {
		mime := if resp.mime_type != '' {
			resp.mime_type
		} else {
			mime_type_for_path(resp.file_path)
		}
		return file_response(resp.file_path, mime, method == 'HEAD', range_hdr, mut headers)
	}
	if !resp.is_partial && range_hdr != '' && resp.status == 200 && resp.file_path == '' {
		mime := if resp.mime_type != '' {
			resp.mime_type
		} else {
			'application/octet-stream'
		}
		return ranged_bytes_with_headers(resp.body, mime, method, range_hdr, mut headers)
	}
	if method == 'HEAD' && resp.body.len > 0 {
		if 'Content-Length' !in headers {
			headers['Content-Length'] = '${resp.body.len}'
		}
		return ProtocolResponse{
			...resp
			body:    []u8{}
			headers: headers
		}
	}
	return ProtocolResponse{
		...resp
		headers: headers
	}
}

// build_ranged_bytes_response builds a `200` or `206` (or `416`) response from `data`.
pub fn build_ranged_bytes_response(data []u8, mime_type string, method string, range_hdr string, base_headers map[string]string) ProtocolResponse {
	mut headers := base_headers.clone()
	return ranged_bytes_with_headers(data, mime_type, method, range_hdr, mut headers)
}

// Both callers already cloned the source headers for this response.
fn ranged_bytes_with_headers(data []u8, mime_type string, method string, range_hdr string, mut headers map[string]string) ProtocolResponse {
	headers['Content-Type'] = mime_type
	if 'X-Content-Type-Options' !in headers {
		headers['X-Content-Type-Options'] = 'nosniff'
	}
	if 'Accept-Ranges' !in headers {
		headers['Accept-Ranges'] = 'bytes'
	}
	return finish_bytes_response(data, mime_type, method, range_hdr, mut headers, .snapshot)
}

@[inline]
fn response_body(data []u8, method string, mode ResponseBodyMode) []u8 {
	if method == 'HEAD' {
		return []u8{}
	}
	if mode == .native_copy {
		return data
	}
	return snapshot_bytes(data)
}

// V's array clone copies capacity, including spare space in a reused buffer.
// A bounded slice limits both the allocation and the copy to the payload.
fn snapshot_bytes(data []u8) []u8 {
	if data.len == data.cap {
		return data.clone()
	}
	return data[..data.len].clone()
}

// All callers supply fresh headers with MIME and range defaults.
fn finish_bytes_response(data []u8, mime_type string, method string, range_hdr string, mut headers map[string]string, mode ResponseBodyMode) ProtocolResponse {
	total := u64(data.len)
	if range_hdr.trim_space() != '' {
		start, end := parse_byte_range(range_hdr, total) or {
			headers['Content-Range'] = 'bytes */${total}'
			headers['Content-Length'] = '0'
			return ProtocolResponse{
				status:     416
				reason:     'Range Not Satisfiable'
				mime_type:  'text/plain; charset=utf-8'
				headers:    headers
				total_size: total
			}
		}
		slice_len := end - start + 1
		headers['Content-Range'] = 'bytes ${start}-${end}/${total}'
		headers['Content-Length'] = '${slice_len}'
		body := response_body(data[int(start)..int(end + 1)], method, mode)
		return ProtocolResponse{
			status:      206
			reason:      'Partial Content'
			mime_type:   mime_type
			body:        body
			headers:     headers
			total_size:  total
			range_start: start
			range_end:   end
			is_partial:  true
		}
	}
	headers['Content-Length'] = '${total}'
	return ProtocolResponse{
		status:     200
		reason:     'OK'
		mime_type:  mime_type
		body:       response_body(data, method, mode)
		headers:    headers
		total_size: total
	}
}

// parse_byte_range parses an HTTP `Range: bytes=...` header against `total_size`.
// Supports `bytes=start-end`, `bytes=start-`, and `bytes=-suffix`. Multi-range
// lists and out-of-bounds or inverted ranges return an error (`416`).
pub fn parse_byte_range(header string, total_size u64) !(u64, u64) {
	if total_size == 0 {
		return error('webview.protocol: range requested on empty resource')
	}
	// Keep the common lowercase form allocation-free. Normalize only
	// when the unit has leading whitespace or mixed case.
	mut raw := header
	if !raw.starts_with('bytes=') {
		raw = header.trim_space()
		if !raw.to_lower().starts_with('bytes=') {
			return error('webview.protocol: unsupported Range unit in "${header}"')
		}
	}
	if raw.index_u8(`,`) >= 0 {
		return error('webview.protocol: invalid or multi-range spec "${header}"')
	}
	dash := raw.index_u8(`-`)
	if dash < 0 {
		first, last := trim_range_bound(raw, 'bytes='.len, raw.len)
		if first == last {
			return error('webview.protocol: invalid or multi-range spec "${header}"')
		}
		return error('webview.protocol: malformed Range spec "${header}"')
	}
	first, left_end := trim_range_bound(raw, 'bytes='.len, dash)
	right_start, last := trim_range_bound(raw, dash + 1, raw.len)
	if first == left_end && right_start == last {
		return error('webview.protocol: empty Range bounds')
	}
	if first == left_end {
		// Suffix range: bytes=-<suffix>
		suffix := parse_strict_u64(raw, right_start, last)!
		if suffix == 0 {
			return error('webview.protocol: zero-byte suffix range')
		}
		if suffix >= total_size {
			return u64(0), total_size - 1
		}
		return total_size - suffix, total_size - 1
	}
	start := parse_strict_u64(raw, first, left_end)!
	if start >= total_size {
		return error('webview.protocol: range start ${start} >= total ${total_size}')
	}
	if right_start == last {
		return start, total_size - 1
	}
	mut end := parse_strict_u64(raw, right_start, last)!
	if end < start {
		return error('webview.protocol: range end ${end} < start ${start}')
	}
	if end >= total_size {
		end = total_size - 1
	}
	return start, end
}

// Match trim_space on a half-open interval without copying the digits.
fn trim_range_bound(raw string, start int, end int) (int, int) {
	mut lo := start
	mut hi := end
	for lo < hi && raw[lo] in [` `, `\t`, `\n`, `\v`, `\f`, `\r`] {
		lo++
	}
	for hi > lo && raw[hi - 1] in [` `, `\t`, `\n`, `\v`, `\f`, `\r`] {
		hi--
	}
	return lo, hi
}

// parse_strict_u64 parses a nonempty unsigned decimal interval.
fn parse_strict_u64(raw string, start int, end int) !u64 {
	// Every decimal with at most 19 digits fits in u64.
	check_overflow := end - start > 19
	mut value := u64(0)
	for i in start .. end {
		ch := raw[i]
		if ch < `0` || ch > `9` {
			return error('webview.protocol: invalid digit in "${raw[start..end]}"')
		}
		digit := u64(ch - `0`)
		if check_overflow && value > (max_u64 - digit) / 10 {
			return error('webview.protocol: range integer overflow')
		}
		value = value * 10 + digit
	}
	return value
}

// stream_protocol_file prepares a streaming `ProtocolResponse` (either `200`, `206`,
// or `416`) for `file_path` without buffering the file contents in memory.
pub fn stream_protocol_file(file_path string, mime_type string, range_header string, extra_headers map[string]string) !ProtocolResponse {
	return stream_protocol_file_with_method(file_path, mime_type, 'GET', range_header,
		extra_headers)
}

fn missing_protocol_file(head bool) ProtocolResponse {
	return ProtocolResponse{
		status:    404
		reason:    'Not Found'
		mime_type: 'text/plain; charset=utf-8'
		body:      if head { []u8{} } else { 'File not found'.bytes() }
		headers:   {
			'X-Content-Type-Options': 'nosniff'
			'Cache-Control':          'no-store'
		}
	}
}

// stream_protocol_file_with_method prepares a streaming `ProtocolResponse` for
// `file_path` honoring HTTP `method` (`HEAD` omits body streaming) and `Range`.
pub fn stream_protocol_file_with_method(file_path string, mime_type string, method string, range_header string, extra_headers map[string]string) !ProtocolResponse {
	mut headers := extra_headers.clone()
	return file_response(file_path, mime_type, method.trim_space().to_upper() == 'HEAD',
		range_header, mut headers)
}

// Internal callers already own a fresh response header map for each request.
fn file_response(file_path string, mime_type string, head bool, range_header string, mut headers map[string]string) ProtocolResponse {
	resolved_mime := if mime_type.trim_space() != '' {
		mime_type.trim_space()
	} else {
		mime_type_for_path(file_path)
	}
	headers['Content-Type'] = resolved_mime
	if 'X-Content-Type-Options' !in headers {
		headers['X-Content-Type-Options'] = 'nosniff'
	}
	if 'Cache-Control' !in headers {
		headers['Cache-Control'] = 'no-store'
	}
	if 'Accept-Ranges' !in headers {
		headers['Accept-Ranges'] = 'bytes'
	}
	if 'Access-Control-Expose-Headers' !in headers && 'Access-Control-Allow-Origin' in headers {
		headers['Access-Control-Expose-Headers'] = 'Content-Range, Content-Length, Accept-Ranges'
	}
	return finish_file_response(file_path, resolved_mime, head, range_header, mut headers)
}

// Registered assets already have a normalized MIME type and default headers.
fn finish_file_response(file_path string, mime_type string, head bool, range_header string, mut headers map[string]string) ProtocolResponse {
	// Read type and size from the same snapshot on every request. A registered
	// file can be resized, removed or replaced between range requests.
	info := os.stat(file_path) or { return missing_protocol_file(head) }
	if info.get_filetype() == .directory {
		return missing_protocol_file(head)
	}
	size := info.size
	if range_header.trim_space() != '' {
		start, end := parse_byte_range(range_header, size) or {
			headers['Content-Range'] = 'bytes */${size}'
			headers['Content-Length'] = '0'
			return ProtocolResponse{
				status:     416
				reason:     'Range Not Satisfiable'
				mime_type:  'text/plain; charset=utf-8'
				headers:    headers
				total_size: size
			}
		}
		slice_len := end - start + 1
		headers['Content-Range'] = 'bytes ${start}-${end}/${size}'
		headers['Content-Length'] = '${slice_len}'
		return ProtocolResponse{
			status:      206
			reason:      'Partial Content'
			mime_type:   mime_type
			headers:     headers
			file_path:   if head { '' } else { file_path }
			total_size:  size
			range_start: start
			range_end:   end
			is_partial:  true
		}
	}
	headers['Content-Length'] = '${size}'
	end_off := if size > 0 { size - 1 } else { u64(0) }
	return ProtocolResponse{
		status:      200
		reason:      'OK'
		mime_type:   mime_type
		headers:     headers
		file_path:   if head || size == 0 { '' } else { file_path }
		total_size:  size
		range_start: 0
		range_end:   end_off
	}
}

// read_protocol_file_slice reads the inclusive range into an independent byte
// array. A file truncated after resolution returns just the bytes still present.
pub fn read_protocol_file_slice(file_path string, start u64, end u64) ![]u8 {
	count := protocol_slice_length(start, end)!
	if count == 0 {
		return []u8{}
	}
	mut f := open_protocol_slice_file(file_path)!
	defer { f.close() }
	// The file overwrites the buffer, so skip zeroing it. Only the initialized
	// prefix may escape, including through the returned array's capacity.
	data := unsafe { malloc_noscan(count) }
	mut buf := unsafe { data.vbytes(count) }
	n := f.read_at(start, mut buf) or {
		unsafe { free(data) }
		return err
	}
	return unsafe { data.vbytes(n) }
}

// read_protocol_file_slice_into reads the inclusive range into a reusable buffer.
// The buffer must fit the requested range. Only buffer[..n] contains the current
// slice when the returned byte count n is short due to EOF.
pub fn read_protocol_file_slice_into(file_path string, start u64, end u64, mut buffer []u8) !int {
	count := protocol_slice_length(start, end)!
	if count == 0 {
		return 0
	}
	if count > buffer.len {
		return error('webview.protocol: slice requires ${count} bytes, buffer has ${buffer.len}')
	}
	mut f := open_protocol_slice_file(file_path)!
	defer { f.close() }
	return f.read_at(start, mut buffer[..count])
}

fn protocol_slice_length(start u64, end u64) !int {
	if end < start {
		return 0
	}
	// Check the inclusive length before adding one to avoid u64 wraparound.
	if end - start >= protocol_stream_chunk_bytes * 64 {
		return error('webview.protocol: slice exceeds bounded read limit')
	}
	if end > u64(max_i64) {
		return error('webview.protocol: file offset exceeds signed seek limit')
	}
	return int(end - start + 1)
}

// Open a fresh handle for each range so replacement and truncation remain visible.
struct ProtocolSliceFile {
	fd int
mut:
	file os.File
}

fn open_protocol_slice_file(path string) !ProtocolSliceFile {
	$if linux || macos {
		return ProtocolSliceFile{ fd: open_protocol_fd(path)! }
	} $else {
		return ProtocolSliceFile{ file: os.open_file(path, 'rb')! }
	}
}

fn (mut f ProtocolSliceFile) close() {
	$if linux || macos {
		os.fd_close(f.fd)
	} $else {
		f.file.close()
	}
}

fn (mut f ProtocolSliceFile) read_at(start u64, mut buf []u8) !int {
	$if linux || macos {
		return read_protocol_at(f.fd, buf.data, buf.len, start)
	} $else {
		f.file.seek(i64(start), .start)!
		return f.file.read(mut buf) or {
			if err is os.Eof {
				return 0
			}
			return err
		}
	}
}

// Most response fields are already clean. Keep the original bytes in that
// case and reserve replacements and trimming for custom, padded fields.
fn clean_header_field(field string) string {
	if field.len == 0 {
		return ''
	}
	if field.contains_u8(`\r`) || field.contains_u8(`\n`) {
		return field.replace('\r', '').replace('\n', '').trim_space()
	}
	if field[0].is_space() || field[field.len - 1].is_space() {
		return field.trim_space()
	}
	return field
}

// format_http_headers_block encodes headers as CRLF-delimited lines for
// WKWebView and WebView2.
pub fn format_http_headers_block(headers map[string]string) string {
	if headers.len == 0 {
		return ''
	}
	// Allow for a policy and CORS fields on full asset responses without
	// scanning the map twice. Larger blocks grow as needed.
	initial_size := if headers.len <= 128 { headers.len * 72 } else { 128 * 72 }
	mut block := strings.new_builder(initial_size)
	for k, v in headers {
		name := clean_header_field(k)
		if name == '' {
			continue
		}
		if block.len > 0 {
			block.write_string('\r\n')
		}
		block.write_string(name)
		block.write_string(': ')
		block.write_string(clean_header_field(v))
	}
	return block.str()
}

// register_protocol_asset registers an asset on the default global registry.
pub fn register_protocol_asset(path string, data []u8, mime_type string) ! {
	mut reg := default_protocol_registry()
	reg.register_asset(path, data, mime_type)!
}

// register_protocol_file_asset registers a disk-backed asset on the default global registry.
pub fn register_protocol_file_asset(path string, file_path string, mime_type string) ! {
	mut reg := default_protocol_registry()
	reg.register_file_asset(path, file_path, mime_type)!
}

// register_protocol_text_asset registers a text asset on the default global registry.
pub fn register_protocol_text_asset(path string, text string, mime_type string) ! {
	mut reg := default_protocol_registry()
	reg.register_text_asset(path, text, mime_type)!
}

// register_protocol_scheme registers a custom URI scheme handler on the default global registry.
pub fn register_protocol_scheme(scheme string, handler CustomProtocolHandler) ! {
	mut reg := default_protocol_registry()
	reg.register_scheme_handler(scheme, handler)!
}

// attach_protocol_binary_store binds `store` on the default global registry.
pub fn attach_protocol_binary_store(store &ipc.BinaryStore) {
	mut reg := default_protocol_registry()
	reg.attach_binary_store(store)
}

// resolve_protocol_uri resolves `raw_uri` against the default global registry.
pub fn resolve_protocol_uri(raw_uri string) !ProtocolResponse {
	mut reg := default_protocol_registry()
	return reg.resolve_uri(raw_uri)
}

// resolve_protocol_request resolves `req` against the default global registry.
pub fn resolve_protocol_request(req ProtocolRequest) !ProtocolResponse {
	mut reg := default_protocol_registry()
	return reg.resolve_request(req)
}

// clean_protocol_path canonicalizes a custom scheme asset path and rejects
// `..`, encoded `%2e%2e`, backslashes, and null bytes.
pub fn clean_protocol_path(path string) !string {
	if path.contains('\\') || path.contains('\0') {
		return error('webview.protocol: unsafe character in path "${path}"')
	}
	return capabilities.clean_path(path)
}

// has_file_extension reports whether the final path segment contains `.`.
fn has_file_extension(path string) bool {
	last := path.all_after_last('/')
	return last.contains('.') && !last.starts_with('.')
}

// mime_type_for_path infers a safe Content-Type header from `path`'s extension.
pub fn mime_type_for_path(path string) string {
	ext := os.file_ext(path).trim_left('.').to_lower()
	match ext {
		'html', 'htm' { return 'text/html; charset=utf-8' }
		'js', 'mjs' { return 'application/javascript; charset=utf-8' }
		'css' { return 'text/css; charset=utf-8' }
		'json', 'map' { return 'application/json; charset=utf-8' }
		'ico' { return 'image/x-icon' }
		'bmp' { return 'image/bmp' }
		'opus' { return 'audio/opus' }
		'm4a' { return 'audio/mp4' }
		'wav' { return 'audio/wav' }
		'aac' { return 'audio/aac' }
		'flac' { return 'audio/flac' }
		'm4v' { return 'video/mp4' }
		'txt' { return 'text/plain; charset=utf-8' }
		'csv' { return 'text/csv; charset=utf-8' }
		'md' { return 'text/markdown; charset=utf-8' }
		'xml' { return 'application/xml; charset=utf-8' }
		else {}
	}
	mt := http_mime.get_mime_type(ext)
	if mt == '' {
		return 'application/octet-stream'
	}
	if mt.starts_with('text/') {
		return '${mt}; charset=utf-8'
	}
	return mt
}
