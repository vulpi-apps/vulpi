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
	// method is the uppercase HTTP verb (`GET`, `HEAD`, `OPTIONS`, `POST`, etc.).
	method string = 'GET'
	// headers carries incoming request headers (keys normalized or raw).
	headers map[string]string
	// raw_headers preserves all incoming `[name, value]` header pairs in wire order.
	raw_headers [][2]string
	// body holds the raw incoming request body bytes (for `POST`/`PUT`/etc.).
	body []u8
	// range is the raw HTTP `Range` header value if supplied.
	range string
	// webview_id identifies the originating native webview instance (0 when unspecified).
	webview_id u64
}

// header looks up `name` case-insensitively in `r.headers` and `r.raw_headers`.
pub fn (r ProtocolRequest) header(name string) string {
	if r.headers.len == 0 && r.raw_headers.len == 0 {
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
	for pair in r.raw_headers {
		k := pair[0]
		if ascii && k.is_pure_ascii() {
			if strings.equal_fold(k, name) {
				return pair[1]
			}
			continue
		}
		if lower_name == '' {
			lower_name = name.to_lower()
		}
		if k.to_lower() == lower_name {
			return pair[1]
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

// AsyncSchemeHandler handles custom URI scheme requests asynchronously and completes
// the request later via `responder.reply(...)` or `responder.fail(...)`.
pub type AsyncSchemeHandler = fn (ProtocolRequest, mut SchemeResponder)

// SchemeResponder completes an asynchronous custom URI scheme request once
// deferred or background work finishes.
@[heap]
pub struct SchemeResponder {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	done      bool
	method    string = 'GET'
	range_hdr string
	cors      string = '*'
	has_resp  bool
	resp      ProtocolResponse
	err_msg   string
	done_ch   chan bool = chan bool{}
	on_reply  ?fn (ProtocolResponse)
	on_fail   ?fn (string)
}

// new_scheme_responder allocates a `SchemeResponder` that invokes `on_reply`
// or `on_fail` once the handler produces a response or error.
pub fn new_scheme_responder(on_reply fn (ProtocolResponse), on_fail fn (string)) &SchemeResponder {
	return &SchemeResponder{
		mu:       sync.new_mutex()
		done_ch:  chan bool{}
		on_reply: on_reply
		on_fail:  on_fail
	}
}

fn new_internal_scheme_responder(method string, range_hdr string, cors string, on_reply ?fn (ProtocolResponse), on_fail ?fn (string)) &SchemeResponder {
	return &SchemeResponder{
		mu:        sync.new_mutex()
		method:    method
		range_hdr: range_hdr
		cors:      cors
		done_ch:   chan bool{}
		on_reply:  on_reply
		on_fail:   on_fail
	}
}

// reply finalizes `resp` and delivers it to the waiting native request or caller.
// Calling `reply` or `fail` more than once is a safe no-op.
pub fn (mut sr SchemeResponder) reply(resp ProtocolResponse) {
	sr.mu.lock()
	if sr.done {
		sr.mu.unlock()
		return
	}
	sr.done = true
	method := sr.method
	range_hdr := sr.range_hdr
	cors := sr.cors
	on_reply := sr.on_reply
	on_fail := sr.on_fail
	sr.mu.unlock()

	finalized := finalize_protocol_response(resp, method, range_hdr, cors) or {
		sr.mu.lock()
		sr.has_resp = false
		sr.err_msg = err.msg()
		sr.done_ch.close()
		sr.mu.unlock()
		if cb := on_fail {
			cb(err.msg())
		}
		return
	}

	sr.mu.lock()
	sr.has_resp = true
	sr.resp = finalized
	sr.done_ch.close()
	sr.mu.unlock()

	if cb := on_reply {
		cb(finalized)
	}
}

// fail completes the pending scheme request with an error reason.
// Calling `reply` or `fail` more than once is a safe no-op.
pub fn (mut sr SchemeResponder) fail(reason string) {
	msg := if reason.trim_space() != '' { reason.trim_space() } else { 'scheme request failed' }
	sr.mu.lock()
	if sr.done {
		sr.mu.unlock()
		return
	}
	sr.done = true
	sr.has_resp = false
	sr.err_msg = msg
	on_fail := sr.on_fail
	sr.done_ch.close()
	sr.mu.unlock()

	if cb := on_fail {
		cb(msg)
	}
}

fn (mut sr SchemeResponder) wait_result() !ProtocolResponse {
	_ := <-sr.done_ch
	sr.mu.lock()
	defer { sr.mu.unlock() }
	if sr.has_resp {
		return sr.resp
	}
	return error(if sr.err_msg != '' { sr.err_msg } else { 'scheme request failed' })
}

// CustomSchemeOptions configures routing behavior for a registered custom URI
// scheme handler.
pub struct CustomSchemeOptions {
pub:
	// allow_raw_uri delegates requests with traversal-shaped or non-canonical
	// paths to the handler (with `req.path == ''` and intact `req.uri`) instead
	// of returning HTTP `400` fail-closed before calling the handler.
	allow_raw_uri bool
	// pass_options_to_handler forwards HTTP `OPTIONS` requests directly to the
	// registered handler instead of returning Vulpi's built-in `204` preflight.
	pass_options_to_handler bool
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

// default_scheme_gate_timeout_ms is the bounded wait duration while content
// rules compile for a webview before failing closed with HTTP `503`.
pub const default_scheme_gate_timeout_ms = 5000

const default_exposed_cors_headers = 'Content-Range, Accept-Ranges, Content-Length, Content-Type'

// SchemeGate holds a thread-safe fail-closed readiness lock for a custom scheme
// so requests queue briefly while content rule lists compile and return
// `503 Service Unavailable` if guards fail or time out.
@[heap]
pub struct SchemeGate {
mut:
	mu                 &sync.Mutex = sync.new_mutex()
	ready              bool
	compiling          bool
	compile_timeout_ms int = default_scheme_gate_timeout_ms
	error_msg          string
	ready_ch           chan bool = chan bool{}
	waiters            []fn (bool, string)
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

// is_compiling reports whether rule compilation is actively in progress for this gate.
pub fn (g &SchemeGate) is_compiling() bool {
	mut gate := unsafe { g }
	gate.mu.lock()
	defer { gate.mu.unlock() }
	return gate.compiling && !gate.ready
}

// timeout_ms returns the bounded wait duration in milliseconds while compiling.
pub fn (g &SchemeGate) timeout_ms() int {
	mut gate := unsafe { g }
	gate.mu.lock()
	defer { gate.mu.unlock() }
	return if gate.compile_timeout_ms > 0 {
		gate.compile_timeout_ms
	} else {
		default_scheme_gate_timeout_ms
	}
}

// error_message returns the failure reason recorded by `set_failed`, if any.
pub fn (g &SchemeGate) error_message() string {
	mut gate := unsafe { g }
	gate.mu.lock()
	defer { gate.mu.unlock() }
	return gate.error_msg
}

// set_compiling marks the gate as actively compiling rules for up to `timeout_ms`
// milliseconds so incoming scheme requests hold until completion rather than
// returning an immediate `503`.
pub fn (mut g SchemeGate) set_compiling(timeout_ms int) {
	g.mu.lock()
	if g.ready {
		g.ready_ch = chan bool{}
	}
	g.ready = false
	g.compiling = true
	g.compile_timeout_ms = if timeout_ms > 0 {
		timeout_ms
	} else {
		default_scheme_gate_timeout_ms
	}
	g.error_msg = ''
	g.mu.unlock()
}

// set_ready opens the gate so requests on the associated scheme may proceed.
pub fn (mut g SchemeGate) set_ready() {
	g.mu.lock()
	was_ready := g.ready
	g.ready = true
	g.compiling = false
	g.error_msg = ''
	if !was_ready {
		g.ready_ch.close()
	}
	waiters := g.waiters.clone()
	g.waiters.clear()
	g.mu.unlock()
	for cb in waiters {
		cb(true, '')
	}
}

// set_failed marks the gate failed closed with `reason`.
pub fn (mut g SchemeGate) set_failed(reason string) {
	g.mu.lock()
	if g.ready {
		g.ready_ch = chan bool{}
	}
	g.ready = false
	g.compiling = false
	g.error_msg = reason
	waiters := g.waiters.clone()
	g.waiters.clear()
	g.ready_ch.close()
	g.ready_ch = chan bool{}
	g.mu.unlock()
	for cb in waiters {
		cb(false, reason)
	}
}

// reset closes the gate back to the unready state.
pub fn (mut g SchemeGate) reset() {
	g.mu.lock()
	if g.ready {
		g.ready_ch = chan bool{}
	}
	g.ready = false
	g.compiling = false
	g.error_msg = ''
	waiters := g.waiters.clone()
	g.waiters.clear()
	g.mu.unlock()
	for cb in waiters {
		cb(false, 'scheme gate reset')
	}
}

// on_complete registers `cb` to run when this gate leaves the compiling state.
// If the gate is already ready or not compiling, `cb` is invoked immediately.
pub fn (g &SchemeGate) on_complete(cb fn (bool, string)) {
	mut gate := unsafe { g }
	gate.mu.lock()
	if gate.ready {
		gate.mu.unlock()
		cb(true, '')
		return
	}
	if !gate.compiling {
		reason := gate.error_msg
		gate.mu.unlock()
		cb(false, reason)
		return
	}
	gate.waiters << cb
	gate.mu.unlock()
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
// custom URI scheme handlers, per-webview and global readiness gates, and an
// optional `ipc.BinaryStore`.
@[heap]
pub struct ProtocolRegistry {
mut:
	mu                       &sync.RwMutex = sync.new_rwmutex()
	assets                   map[string]AssetEntry
	spa_fallback             bool = true
	csp                      string
	csp_disabled             bool
	binary_store             &ipc.BinaryStore = unsafe { nil }
	schemes                  map[string]CustomProtocolHandler
	async_schemes            map[string]AsyncSchemeHandler
	scheme_opts              map[string]CustomSchemeOptions
	view_schemes             map[string]CustomProtocolHandler
	view_async_schemes       map[string]AsyncSchemeHandler
	view_scheme_opts         map[string]CustomSchemeOptions
	gates                    map[string]&SchemeGate
	view_gates               map[string]&SchemeGate
	cors_origin              string = '*'
	ipc_bin_consume_on_fetch bool
	ipc_bin_oneshot          map[string]bool
	ipc_bin_refcounts        map[string]int
	ipc_router               &ipc.Router         = unsafe { nil }
	ipc_invoke_handler       IpcBinInvokeHandler = unsafe { nil }
}

// IpcBinInvokeHandler handles direct binary command invocations sent via
// `POST`/`PUT` to `vulpi://ipc-bin/__invoke/<cmd>`.
pub type IpcBinInvokeHandler = fn (cmd string, req ProtocolRequest) !ProtocolResponse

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
		headers['Access-Control-Expose-Headers'] = default_exposed_cors_headers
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
// responses. Passing an empty string restores `default_csp_header` unless
// `set_csp_disabled(true)` has been explicitly set.
pub fn (mut r ProtocolRegistry) set_csp(csp string) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.csp_disabled = false
	r.csp = if csp.trim_space() != '' { csp.trim_space() } else { default_csp_header }
}

// set_csp_disabled explicitly disables injecting any `Content-Security-Policy`
// header on built-in `vulpi://app/` responses when `disabled` is true.
pub fn (mut r ProtocolRegistry) set_csp_disabled(disabled bool) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.csp_disabled = disabled
	if !disabled && r.csp.trim_space() == '' {
		r.csp = default_csp_header
	}
}

// set_ipc_bin_consume_on_fetch configures whether `vulpi://ipc-bin/<id>` `GET`
// fetches immediately evict entries from the attached `BinaryStore`.
pub fn (mut r ProtocolRegistry) set_ipc_bin_consume_on_fetch(enabled bool) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.ipc_bin_consume_on_fetch = enabled
}

// mark_ipc_bin_oneshot marks `id` as a one-shot entry so it is evicted on its
// next complete `GET` fetch even when global `consume_on_fetch` is false.
pub fn (mut r ProtocolRegistry) mark_ipc_bin_oneshot(id string) {
	clean := id.trim_space()
	if clean == '' {
		return
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	r.ipc_bin_oneshot[clean] = true
}

// set_ipc_bin_refcount sets the remaining `GET` fetch count for `id` before
// automatic eviction (`remaining <= 0` clears any refcount tracking).
pub fn (mut r ProtocolRegistry) set_ipc_bin_refcount(id string, remaining int) {
	clean := id.trim_space()
	if clean == '' {
		return
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	if remaining <= 0 {
		r.ipc_bin_refcounts.delete(clean)
	} else {
		r.ipc_bin_refcounts[clean] = remaining
	}
}

// new_ipc_binary_store constructs a bounded `ipc.BinaryStore` with `max_bytes`
// capacity (defaulting to `ipc.default_max_binary_bytes` when `<= 0`).
pub fn new_ipc_binary_store(max_bytes int) ipc.BinaryStore {
	return ipc.new_binary_store(max_bytes)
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

// attach_ipc_router binds `router` to serve direct `POST`/`PUT` invocations
// on `vulpi://ipc-bin/__invoke/<cmd>` without base64 JSON envelope wrapping.
pub fn (mut r ProtocolRegistry) attach_ipc_router(router &ipc.Router) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.ipc_router = unsafe { router }
}

// register_ipc_bin_invoke_handler registers a custom handler for direct
// `POST`/`PUT` requests to `vulpi://ipc-bin/__invoke/<cmd>`.
pub fn (mut r ProtocolRegistry) register_ipc_bin_invoke_handler(handler IpcBinInvokeHandler) {
	r.mu.lock()
	defer { r.mu.unlock() }
	r.ipc_invoke_handler = handler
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
	r.async_schemes.delete(norm)
	r.scheme_opts[norm] = opts
}

// register_scheme_handler_async registers an asynchronous `AsyncSchemeHandler`
// for `scheme` so requests can be fulfilled off-thread via `SchemeResponder`.
pub fn (mut r ProtocolRegistry) register_scheme_handler_async(scheme string, handler AsyncSchemeHandler) ! {
	r.register_scheme_handler_async_with_options(scheme, handler, CustomSchemeOptions{})!
}

// register_scheme_handler_async_with_options registers an `AsyncSchemeHandler`
// for `scheme` with explicit `CustomSchemeOptions`.
pub fn (mut r ProtocolRegistry) register_scheme_handler_async_with_options(scheme string, handler AsyncSchemeHandler, opts CustomSchemeOptions) ! {
	norm := scheme.trim_space().to_lower()
	if !is_valid_custom_scheme(norm) || norm == 'vulpi' {
		return error('webview.protocol: invalid or reserved custom scheme "${scheme}"')
	}
	if handler == unsafe { nil } {
		return error('webview.protocol: handler must not be nil')
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	r.async_schemes[norm] = handler
	r.schemes.delete(norm)
	r.scheme_opts[norm] = opts
}

fn webview_scheme_key(webview_id u64, scheme string) string {
	return '${webview_id}:${scheme}'
}

// register_webview_scheme_handler registers a `CustomProtocolHandler` scoped to
// `webview_id` so subsequent views never overwrite earlier webviews' handlers.
pub fn (mut r ProtocolRegistry) register_webview_scheme_handler(webview_id u64, scheme string, handler CustomProtocolHandler, opts CustomSchemeOptions) ! {
	if webview_id == 0 {
		r.register_scheme_handler_with_options(scheme, handler, opts)!
		return
	}
	norm := scheme.trim_space().to_lower()
	if !is_valid_custom_scheme(norm) || norm == 'vulpi' {
		return error('webview.protocol: invalid or reserved custom scheme "${scheme}"')
	}
	if handler == unsafe { nil } {
		return error('webview.protocol: handler must not be nil')
	}
	key := webview_scheme_key(webview_id, norm)
	r.mu.lock()
	defer { r.mu.unlock() }
	r.view_schemes[key] = handler
	r.view_async_schemes.delete(key)
	r.view_scheme_opts[key] = opts
}

// register_webview_scheme_handler_async registers an `AsyncSchemeHandler`
// scoped to `webview_id`.
pub fn (mut r ProtocolRegistry) register_webview_scheme_handler_async(webview_id u64, scheme string, handler AsyncSchemeHandler, opts CustomSchemeOptions) ! {
	if webview_id == 0 {
		r.register_scheme_handler_async_with_options(scheme, handler, opts)!
		return
	}
	norm := scheme.trim_space().to_lower()
	if !is_valid_custom_scheme(norm) || norm == 'vulpi' {
		return error('webview.protocol: invalid or reserved custom scheme "${scheme}"')
	}
	if handler == unsafe { nil } {
		return error('webview.protocol: handler must not be nil')
	}
	key := webview_scheme_key(webview_id, norm)
	r.mu.lock()
	defer { r.mu.unlock() }
	r.view_async_schemes[key] = handler
	r.view_schemes.delete(key)
	r.view_scheme_opts[key] = opts
}

// unregister_webview_schemes removes all scheme handlers and gates associated
// with `webview_id` when that webview closes.
pub fn (mut r ProtocolRegistry) unregister_webview_schemes(webview_id u64) {
	if webview_id == 0 {
		return
	}
	prefix := '${webview_id}:'
	r.mu.lock()
	mut keys := []string{}
	for k, _ in r.view_schemes {
		if k.starts_with(prefix) {
			keys << k
		}
	}
	for k in keys {
		r.view_schemes.delete(k)
		r.view_scheme_opts.delete(k)
	}
	keys.clear()
	for k, _ in r.view_async_schemes {
		if k.starts_with(prefix) {
			keys << k
		}
	}
	for k in keys {
		r.view_async_schemes.delete(k)
		r.view_scheme_opts.delete(k)
	}
	mut closed_gates := []&SchemeGate{}
	keys.clear()
	for k, g in r.view_gates {
		if k.starts_with(prefix) {
			keys << k
			closed_gates << g
		}
	}
	for k in keys {
		r.view_gates.delete(k)
	}
	r.mu.unlock()
	for mut g in closed_gates {
		g.set_failed('webview closed')
	}
}

// unregister_scheme_handler removes a previously registered custom scheme handler.
pub fn (mut r ProtocolRegistry) unregister_scheme_handler(scheme string) {
	norm := scheme.trim_space().to_lower()
	r.mu.lock()
	defer { r.mu.unlock() }
	r.schemes.delete(norm)
	r.async_schemes.delete(norm)
	r.scheme_opts.delete(norm)
	r.gates.delete(norm)
}

// registered_schemes returns all custom schemes currently registered on `r`.
pub fn (r &ProtocolRegistry) registered_schemes() []string {
	mut reg := unsafe { r }
	reg.mu.rlock()
	defer { reg.mu.runlock() }
	mut seen := map[string]bool{}
	mut out := []string{cap: reg.schemes.len + reg.async_schemes.len}
	for s, _ in reg.schemes {
		seen[s] = true
		out << s
	}
	for s, _ in reg.async_schemes {
		if !seen[s] {
			seen[s] = true
			out << s
		}
	}
	return out
}

// set_webview_scheme_gate configures a per-webview `SchemeGate` scoped strictly
// to `webview_id` and `scheme`, leaving global and other webviews' gates intact.
pub fn (mut r ProtocolRegistry) set_webview_scheme_gate(webview_id u64, scheme string, gated bool) &SchemeGate {
	if webview_id == 0 {
		return r.set_scheme_gate(scheme, gated)
	}
	norm := scheme.trim_space().to_lower()
	key := webview_scheme_key(webview_id, norm)
	r.mu.lock()
	defer { r.mu.unlock() }
	if !gated {
		r.view_gates.delete(key)
		mut open_gate := new_scheme_gate()
		open_gate.set_ready()
		return open_gate
	}
	if existing := r.view_gates[key] {
		existing.reset()
		return existing
	}
	gate := new_scheme_gate()
	r.view_gates[key] = gate
	return gate
}

// mark_webview_scheme_ready opens the per-webview `SchemeGate` for `(webview_id, scheme)`.
pub fn (mut r ProtocolRegistry) mark_webview_scheme_ready(webview_id u64, scheme string) {
	if webview_id == 0 {
		r.mark_scheme_ready(scheme)
		return
	}
	norm := scheme.trim_space().to_lower()
	key := webview_scheme_key(webview_id, norm)
	r.mu.rlock()
	mut gate := r.view_gates[key] or {
		r.mu.runlock()
		return
	}
	r.mu.runlock()
	gate.set_ready()
}

// mark_webview_scheme_failed fails closed the per-webview `SchemeGate` for `(webview_id, scheme)`.
pub fn (mut r ProtocolRegistry) mark_webview_scheme_failed(webview_id u64, scheme string, reason string) {
	if webview_id == 0 {
		norm := scheme.trim_space().to_lower()
		r.mu.rlock()
		mut g := r.gates[norm] or {
			r.mu.runlock()
			return
		}
		r.mu.runlock()
		g.set_failed(reason)
		return
	}
	norm := scheme.trim_space().to_lower()
	key := webview_scheme_key(webview_id, norm)
	r.mu.rlock()
	mut gate := r.view_gates[key] or {
		r.mu.runlock()
		return
	}
	r.mu.runlock()
	gate.set_failed(reason)
}

// clear_webview_scheme_gates removes all per-webview `SchemeGate`s for `webview_id`.
pub fn (mut r ProtocolRegistry) clear_webview_scheme_gates(webview_id u64) {
	if webview_id == 0 {
		return
	}
	prefix := '${webview_id}:'
	r.mu.lock()
	mut keys := []string{}
	mut list := []&SchemeGate{}
	for k, g in r.view_gates {
		if k.starts_with(prefix) {
			keys << k
			list << g
		}
	}
	for k in keys {
		r.view_gates.delete(k)
	}
	r.mu.unlock()
	for mut g in list {
		g.set_failed('webview gate cleared')
	}
}

// webview_scheme_gate returns the per-webview `SchemeGate` for `(webview_id, scheme)` if present.
pub fn (r &ProtocolRegistry) webview_scheme_gate(webview_id u64, scheme string) ?&SchemeGate {
	if webview_id == 0 {
		return r.scheme_gate(scheme)
	}
	norm := scheme.trim_space().to_lower()
	key := webview_scheme_key(webview_id, norm)
	mut reg := unsafe { r }
	reg.mu.rlock()
	defer { reg.mu.runlock() }
	if g := reg.view_gates[key] {
		return g
	}
	return none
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
	r.async_schemes.clear()
	r.scheme_opts.clear()
	r.view_schemes.clear()
	r.view_async_schemes.clear()
	r.view_scheme_opts.clear()
	r.gates.clear()
	r.view_gates.clear()
	r.spa_fallback = true
	r.csp = default_csp_header
	r.csp_disabled = false
	r.cors_origin = '*'
	r.binary_store = unsafe { nil }
	r.ipc_bin_consume_on_fetch = false
	r.ipc_bin_oneshot.clear()
	r.ipc_bin_refcounts.clear()
	r.ipc_router = unsafe { nil }
	r.ipc_invoke_handler = unsafe { nil }
}

struct ProtocolTarget {
	scheme string
	host   string
	path   string
	query  string
}

fn parse_general_protocol_uri(uri string) !ProtocolTarget {
	parsed := urllib.parse(uri)!
	return ProtocolTarget{
		scheme: parsed.scheme
		host:   parsed.host
		path:   parsed.path
		query:  parsed.raw_query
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

// resolve_native_protocol_request_async resolves `req` on the default global
// registry without blocking the calling UI thread while per-webview rules
// compile or async scheme handlers run.
fn resolve_native_protocol_request_async(req ProtocolRequest, on_reply fn (ProtocolResponse), on_fail fn (string)) {
	mut reg := default_protocol_registry()
	reg.resolve_with_responder_mode(req, .native_copy, on_reply, on_fail)
}

// resolve_request_async resolves `req` asynchronously (supporting both
// `AsyncSchemeHandler` and compiling `SchemeGate` holds) and invokes
// `responder.reply(...)` or `responder.fail(...)` upon completion.
pub fn (mut r ProtocolRegistry) resolve_request_async(req ProtocolRequest, mut responder SchemeResponder) {
	r.resolve_with_responder_mode(req, .snapshot, fn [mut responder] (resp ProtocolResponse) {
		responder.reply(resp)
	}, fn [mut responder] (reason string) {
		responder.fail(reason)
	})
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

fn scheme_unavailable_response(cors_origin string) ProtocolResponse {
	mut headers := {
		'X-Content-Type-Options': 'nosniff'
		'Cache-Control':          'no-store'
	}
	if cors_origin != '' {
		headers['Access-Control-Allow-Origin'] = cors_origin
		headers['Access-Control-Expose-Headers'] = default_exposed_cors_headers
	}
	return ProtocolResponse{
		status:    503
		reason:    'Service Unavailable'
		mime_type: 'text/plain; charset=utf-8'
		body:      'Scheme security rules initializing'.bytes()
		headers:   headers
	}
}

fn (mut r ProtocolRegistry) resolve_with_responder_mode(req ProtocolRequest, mode ResponseBodyMode, on_reply fn (ProtocolResponse), on_fail fn (string)) {
	trimmed := req.uri.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		on_fail('webview.protocol: empty or null URI')
		return
	}
	parsed := parse_protocol_uri(trimmed) or {
		on_fail('webview.protocol: invalid URI "${req.uri}"')
		return
	}
	scheme := protocol_component(req.scheme, parsed.scheme)
	r.mu.rlock()
	gate := r.gates[scheme] or { unsafe { nil } }
	view_gate := if req.webview_id != 0 {
		r.view_gates[webview_scheme_key(req.webview_id, scheme)] or { unsafe { nil } }
	} else {
		unsafe { nil }
	}
	cors_origin := r.cors_origin
	r.mu.runlock()

	active_gate := if view_gate != unsafe { nil } { view_gate } else { gate }
	if active_gate != unsafe { nil } && !active_gate.is_ready() {
		if active_gate.is_compiling() {
			timeout := active_gate.timeout_ms()
			mut completed := sync.new_mutex()
			mut done_flag := false
			done_ptr := &done_flag
			active_gate.on_complete(fn [mut r, req, mode, on_reply, on_fail, mut completed, done_ptr, cors_origin] (ok bool, _reason string) {
				completed.lock()
				already := unsafe { *done_ptr }
				if already {
					completed.unlock()
					return
				}
				unsafe {
					*done_ptr = true
				}
				completed.unlock()
				if !ok {
					on_reply(scheme_unavailable_response(cors_origin))
					return
				}
				r.dispatch_resolved_async(req, mode, on_reply, on_fail)
			})
			spawn fn [timeout, active_gate, mut completed, done_ptr, on_reply, cors_origin] () {
				time.sleep(i64(timeout) * time.millisecond)
				if active_gate.is_ready() {
					return
				}
				completed.lock()
				already := unsafe { *done_ptr }
				if already {
					completed.unlock()
					return
				}
				unsafe {
					*done_ptr = true
				}
				completed.unlock()
				on_reply(scheme_unavailable_response(cors_origin))
			}()
			return
		}
		on_reply(scheme_unavailable_response(cors_origin))
		return
	}
	r.dispatch_resolved_async(req, mode, on_reply, on_fail)
}

fn (mut r ProtocolRegistry) dispatch_resolved_async(req ProtocolRequest, mode ResponseBodyMode, on_reply fn (ProtocolResponse), on_fail fn (string)) {
	trimmed := req.uri.trim_space()
	parsed := parse_protocol_uri(trimmed) or {
		on_fail('webview.protocol: invalid URI "${req.uri}"')
		return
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
	vkey := if req.webview_id != 0 { webview_scheme_key(req.webview_id, scheme) } else { '' }

	r.mu.rlock()
	mut async_handler := if vkey != '' {
		r.view_async_schemes[vkey] or { r.async_schemes[scheme] or { unsafe { nil } } }
	} else {
		r.async_schemes[scheme] or { unsafe { nil } }
	}
	custom_opts := if vkey != '' {
		r.view_scheme_opts[vkey] or { r.scheme_opts[scheme] or { CustomSchemeOptions{} } }
	} else {
		r.scheme_opts[scheme] or { CustomSchemeOptions{} }
	}
	cors_origin := r.cors_origin
	r.mu.runlock()

	if async_handler != unsafe { nil } {
		if method == 'OPTIONS' && !custom_opts.pass_options_to_handler {
			on_reply(default_options_response(cors_origin, false))
			return
		}
		mut custom_path := ''
		if cleaned_custom := clean_protocol_path(raw_path) {
			custom_path = cleaned_custom
		} else if !custom_opts.allow_raw_uri {
			resp400 := finalize_protocol_response(ProtocolResponse{
				status:    400
				reason:    'Bad Request'
				mime_type: 'text/plain; charset=utf-8'
				body:      'Invalid path'.bytes()
			}, method, '', cors_origin) or {
				on_fail(err.msg())
				return
			}
			on_reply(resp400)
			return
		}
		norm_req := ProtocolRequest{
			uri:         trimmed
			scheme:      scheme
			host:        host
			path:        custom_path
			method:      method
			headers:     req.headers
			raw_headers: req.raw_headers
			body:        req.body
			range:       range_hdr
			webview_id:  req.webview_id
		}
		mut responder := new_internal_scheme_responder(method, range_hdr, cors_origin,
			on_reply, on_fail)
		async_handler(norm_req, mut responder)
		return
	}

	resp := r.resolve_with_body_mode_parsed(req, parsed, scheme, host, raw_path, method,
		range_hdr, mode, false) or {
		on_fail(err.msg())
		return
	}
	on_reply(resp)
}

fn default_options_response(cors_origin string, include_write_methods bool) ProtocolResponse {
	mut opts_headers := {
		'X-Content-Type-Options': 'nosniff'
		'Cache-Control':          'no-store'
		'Accept-Ranges':          'bytes'
	}
	if cors_origin != '' {
		opts_headers['Access-Control-Allow-Origin'] = cors_origin
		opts_headers['Access-Control-Expose-Headers'] = default_exposed_cors_headers
		opts_headers['Access-Control-Allow-Methods'] = if include_write_methods {
			'GET, HEAD, POST, PUT, DELETE, PATCH, OPTIONS'
		} else {
			'GET, HEAD, OPTIONS'
		}
		opts_headers['Access-Control-Allow-Headers'] = 'Range, Content-Type, X-Vulpi-Consume, X-Vulpi-Payload, X-Vulpi-Args, X-Vulpi-Command, X-Vulpi-Request-Id'
	}
	return ProtocolResponse{
		status:    204
		reason:    'No Content'
		mime_type: 'text/plain; charset=utf-8'
		headers:   opts_headers
	}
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
	return r.resolve_with_body_mode_parsed(req, parsed, scheme, host, raw_path, method,
		range_hdr, mode, true)
}

fn (mut r ProtocolRegistry) resolve_with_body_mode_parsed(req ProtocolRequest, parsed ProtocolTarget, scheme string, host string, raw_path string, method string, range_hdr string, mode ResponseBodyMode, check_gate bool) !ProtocolResponse {
	trimmed := req.uri.trim_space()
	vkey := if req.webview_id != 0 { webview_scheme_key(req.webview_id, scheme) } else { '' }

	r.mu.rlock()
	gate := r.gates[scheme] or { unsafe { nil } }
	view_gate := if vkey != '' { r.view_gates[vkey] or { unsafe { nil } } } else { unsafe { nil } }
	custom_handler := if vkey != '' {
		r.view_schemes[vkey] or { r.schemes[scheme] or { unsafe { nil } } }
	} else {
		r.schemes[scheme] or { unsafe { nil } }
	}
	async_handler := if vkey != '' {
		r.view_async_schemes[vkey] or { r.async_schemes[scheme] or { unsafe { nil } } }
	} else {
		r.async_schemes[scheme] or { unsafe { nil } }
	}
	custom_opts := if vkey != '' {
		r.view_scheme_opts[vkey] or { r.scheme_opts[scheme] or { CustomSchemeOptions{} } }
	} else {
		r.scheme_opts[scheme] or { CustomSchemeOptions{} }
	}
	mut store := r.binary_store
	cors_origin := r.cors_origin
	csp := r.csp
	csp_disabled := r.csp_disabled
	spa := r.spa_fallback
	r.mu.runlock()

	if check_gate {
		active_gate := if view_gate != unsafe { nil } { view_gate } else { gate }
		if active_gate != unsafe { nil } && !active_gate.is_ready() {
			if !active_gate.is_compiling() || !active_gate.wait_ready(active_gate.timeout_ms()) {
				return scheme_unavailable_response(cors_origin)
			}
		}
	}

	has_custom := custom_handler != unsafe { nil } || async_handler != unsafe { nil }
	if method == 'OPTIONS' && (!has_custom || !custom_opts.pass_options_to_handler)
		&& (has_custom || scheme == 'vulpi') {
		return default_options_response(cors_origin, scheme == 'vulpi')
	}

	if async_handler != unsafe { nil } {
		mut custom_path := ''
		if cleaned_custom := clean_protocol_path(raw_path) {
			custom_path = cleaned_custom
		} else if !custom_opts.allow_raw_uri {
			return finalize_protocol_response(ProtocolResponse{
				status:    400
				reason:    'Bad Request'
				mime_type: 'text/plain; charset=utf-8'
				body:      'Invalid path'.bytes()
			}, method, '', cors_origin)
		}
		norm_req := ProtocolRequest{
			uri:         trimmed
			scheme:      scheme
			host:        host
			path:        custom_path
			method:      method
			headers:     req.headers
			raw_headers: req.raw_headers
			body:        req.body
			range:       range_hdr
			webview_id:  req.webview_id
		}
		mut responder := new_internal_scheme_responder(method, range_hdr, cors_origin,
			none, none)
		async_handler(norm_req, mut responder)
		return responder.wait_result()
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
			uri:         trimmed
			scheme:      scheme
			host:        host
			path:        custom_path
			method:      method
			headers:     req.headers
			raw_headers: req.raw_headers
			body:        req.body
			range:       range_hdr
			webview_id:  req.webview_id
		}
		resp := custom_handler(norm_req)!
		return finalize_protocol_response(resp, method, range_hdr, cors_origin)
	}

	cleaned := clean_protocol_path(raw_path)!

	if scheme != 'vulpi' {
		return error('webview.protocol: unsupported scheme "${scheme}"')
	}

	if host == 'ipc-bin' {
		return r.resolve_ipc_bin(mut store, req, parsed.query, cleaned, method, range_hdr,
			cors_origin, mode)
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
			'X-Content-Type-Options': 'nosniff'
			'Cache-Control':          'no-store'
		}
		if !csp_disabled && csp != '' {
			headers404['Content-Security-Policy'] = csp
		}
		if cors_origin != '' {
			headers404['Access-Control-Allow-Origin'] = cors_origin
			headers404['Access-Control-Expose-Headers'] = default_exposed_cors_headers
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
	if csp_disabled {
		headers.delete('Content-Security-Policy')
	} else if csp != default_csp_header {
		headers['Content-Security-Policy'] = csp
	}
	if entry.file_path != '' {
		return finish_file_response_with_policy(entry.file_path, entry.mime_type, method == 'HEAD',
			range_hdr, mut headers, true)
	}
	return finish_bytes_response_with_policy(entry.data, entry.mime_type, method, range_hdr, mut
		headers, mode, true)
}

fn query_wants_consume(query string) bool {
	if query == '' {
		return false
	}
	for part in query.split('&') {
		if part == 'oneshot=1' || part == 'oneshot=true' || part == 'consume=1'
			|| part == 'consume=true' {
			return true
		}
	}
	return false
}

// resolve_ipc_bin_invoke handles direct `POST`/`PUT` binary command dispatch on
// `vulpi://ipc-bin/__invoke/<cmd>`, bypassing base64/JSON envelope wrapping.
fn (mut r ProtocolRegistry) resolve_ipc_bin_invoke(req ProtocolRequest, cmd_raw string, method string, cors_origin string) !ProtocolResponse {
	cmd := cmd_raw.trim_space()
	if cmd == '' || cmd.contains('..') || cmd.contains('\0') || cmd.contains('\\') {
		return error('webview.protocol: invalid ipc-bin invoke command "${cmd_raw}"')
	}
	r.mu.rlock()
	invoke_handler := r.ipc_invoke_handler
	router_ptr := r.ipc_router
	r.mu.runlock()

	if invoke_handler != unsafe { nil } {
		invoke_req := ProtocolRequest{
			uri:         req.uri
			scheme:      if req.scheme != '' { req.scheme } else { 'vulpi' }
			host:        if req.host != '' { req.host } else { 'ipc-bin' }
			path:        cmd
			method:      method
			headers:     req.headers
			raw_headers: req.raw_headers
			body:        req.body
			range:       req.range
			webview_id:  req.webview_id
		}
		resp := invoke_handler(cmd, invoke_req) or {
			mut err_hdrs := {
				'X-Content-Type-Options': 'nosniff'
				'Cache-Control':          'no-store'
			}
			if cors_origin != '' {
				err_hdrs['Access-Control-Allow-Origin'] = cors_origin
				err_hdrs['Access-Control-Expose-Headers'] = default_exposed_cors_headers
			}
			return ProtocolResponse{
				status:    500
				reason:    'Internal Server Error'
				mime_type: 'text/plain; charset=utf-8'
				body:      err.msg().bytes()
				headers:   err_hdrs
			}
		}
		return finalize_protocol_response(resp, method, '', cors_origin)
	}
	if router_ptr != unsafe { nil } {
		router := unsafe { router_ptr }
		if !router.has_handler(cmd) {
			mut not_found_hdrs := {
				'X-Content-Type-Options': 'nosniff'
				'Cache-Control':          'no-store'
			}
			if cors_origin != '' {
				not_found_hdrs['Access-Control-Allow-Origin'] = cors_origin
				not_found_hdrs['Access-Control-Expose-Headers'] = default_exposed_cors_headers
			}
			return ProtocolResponse{
				status:    404
				reason:    'Not Found'
				mime_type: 'text/plain; charset=utf-8'
				body:      'ipc: unknown command "${cmd}"'.bytes()
				headers:   not_found_hdrs
			}
		}
		mut msg_id := req.header('X-Vulpi-Request-Id').trim_space()
		if msg_id == '' {
			msg_id = 'ipc-bin-invoke'
		}
		hdr_p := req.header('X-Vulpi-Payload')
		hdr_a := req.header('X-Vulpi-Args')
		payload_str := if hdr_p != '' {
			hdr_p
		} else if hdr_a != '' {
			hdr_a
		} else {
			req.body.bytestr()
		}
		msg := ipc.Message{
			id:      msg_id
			command: cmd
			payload: payload_str
		}
		mut ok_hdrs := response_headers_with_origin(binary_response_headers, binary_headers_without_cors, cors_origin)
		if router.has_binary_handler(cmd) {
			raw_bytes := router.dispatch_binary(msg) or {
				return ProtocolResponse{
					status:    500
					reason:    'Internal Server Error'
					mime_type: 'text/plain; charset=utf-8'
					body:      err.msg().bytes()
					headers:   ok_hdrs
				}
			}
			ok_hdrs['Content-Type'] = 'application/octet-stream'
			ok_hdrs['Content-Length'] = '${raw_bytes.len}'
			return ProtocolResponse{
				status:     200
				reason:     'OK'
				mime_type:  'application/octet-stream'
				body:       raw_bytes
				headers:    ok_hdrs
				total_size: u64(raw_bytes.len)
			}
		}
		res_str := router.dispatch(msg) or {
			return ProtocolResponse{
				status:    500
				reason:    'Internal Server Error'
				mime_type: 'text/plain; charset=utf-8'
				body:      err.msg().bytes()
				headers:   ok_hdrs
			}
		}
		out_bytes := res_str.bytes()
		ok_hdrs['Content-Type'] = 'application/json; charset=utf-8'
		ok_hdrs['Content-Length'] = '${out_bytes.len}'
		return ProtocolResponse{
			status:     200
			reason:     'OK'
			mime_type:  'application/json; charset=utf-8'
			body:       out_bytes
			headers:    ok_hdrs
			total_size: u64(out_bytes.len)
		}
	}
	mut missing_hdrs := {
		'X-Content-Type-Options': 'nosniff'
		'Cache-Control':          'no-store'
	}
	if cors_origin != '' {
		missing_hdrs['Access-Control-Allow-Origin'] = cors_origin
		missing_hdrs['Access-Control-Expose-Headers'] = default_exposed_cors_headers
	}
	return ProtocolResponse{
		status:    404
		reason:    'Not Found'
		mime_type: 'text/plain; charset=utf-8'
		body:      'Binary invoke router not attached'.bytes()
		headers:   missing_hdrs
	}
}

// resolve_ipc_bin serves a binary payload from the attached `ipc.BinaryStore`
// and dispatches raw `POST`/`PUT` calls to `vulpi://ipc-bin/__invoke/<cmd>`.
fn (mut r ProtocolRegistry) resolve_ipc_bin(mut store ipc.BinaryStore, req ProtocolRequest, query string, id string, method string, range_hdr string, cors_origin string, mode ResponseBodyMode) !ProtocolResponse {
	if id.starts_with('__invoke/') && method in ['POST', 'PUT'] {
		return r.resolve_ipc_bin_invoke(req, id['__invoke/'.len..], method, cors_origin)
	}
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
	if method == 'DELETE' {
		r.mu.lock()
		r.ipc_bin_oneshot.delete(id)
		r.ipc_bin_refcounts.delete(id)
		r.mu.unlock()
		store.delete(id)
		mut del_headers := {
			'X-Content-Type-Options': 'nosniff'
			'Cache-Control':          'no-store'
		}
		if cors_origin != '' {
			del_headers['Access-Control-Allow-Origin'] = cors_origin
			del_headers['Access-Control-Expose-Headers'] = default_exposed_cors_headers
		}
		return ProtocolResponse{
			status:    204
			reason:    'No Content'
			mime_type: 'text/plain; charset=utf-8'
			headers:   del_headers
		}
	}
	payload := if method == 'HEAD' {
		store.get(id)
	} else {
		store.get_or_consume(id)
	} or {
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
	resp := finish_bytes_response_with_policy(payload.data, payload.mime_type, method, range_hdr, mut
		headers, mode, true)

	if method == 'GET' && (resp.status == 200 || (resp.status == 206 && resp.range_end + 1 >= resp.total_size)) {
		consume_hdr := req.header('X-Vulpi-Consume').trim_space().to_lower()
		req_consume := consume_hdr in ['1', 'true', 'yes'] || query_wants_consume(query)
		mut should_evict := false
		r.mu.lock()
		if ref := r.ipc_bin_refcounts[id] {
			if ref <= 1 {
				r.ipc_bin_refcounts.delete(id)
				r.ipc_bin_oneshot.delete(id)
				should_evict = true
			} else {
				r.ipc_bin_refcounts[id] = ref - 1
			}
		} else if req_consume || id in r.ipc_bin_oneshot || (r.ipc_bin_consume_on_fetch && range_hdr.trim_space() == '') {
			r.ipc_bin_oneshot.delete(id)
			should_evict = true
		}
		r.mu.unlock()
		if should_evict {
			store.delete(id)
		}
	}
	return resp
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
	if 'Access-Control-Allow-Origin' in headers && 'Access-Control-Expose-Headers' !in headers {
		headers['Access-Control-Expose-Headers'] = default_exposed_cors_headers
	}
	if resp.file_path != '' && resp.status == 200 && !resp.is_partial {
		mime := if resp.mime_type != '' {
			resp.mime_type
		} else {
			sniff_mime_type_for_file(resp.file_path)
		}
		return file_response_with_policy(resp.file_path, mime, method == 'HEAD', range_hdr, mut
			headers, true)
	}
	if !resp.is_partial && range_hdr != '' && resp.status == 200 && resp.file_path == '' {
		mime := if resp.mime_type != '' {
			resp.mime_type
		} else {
			sniff_mime_type(resp.body, '')
		}
		return ranged_bytes_with_headers_policy(resp.body, mime, method, range_hdr, mut headers,
			true)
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
	return ranged_bytes_with_headers_policy(data, mime_type, method, range_hdr, mut headers,
		false)
}

fn ranged_bytes_with_headers_policy(data []u8, mime_type string, method string, range_hdr string, mut headers map[string]string, ignore_malformed_range bool) ProtocolResponse {
	headers['Content-Type'] = mime_type
	if 'X-Content-Type-Options' !in headers {
		headers['X-Content-Type-Options'] = 'nosniff'
	}
	if 'Accept-Ranges' !in headers {
		headers['Accept-Ranges'] = 'bytes'
	}
	if 'Access-Control-Expose-Headers' !in headers && 'Access-Control-Allow-Origin' in headers {
		headers['Access-Control-Expose-Headers'] = default_exposed_cors_headers
	}
	return finish_bytes_response_with_policy(data, mime_type, method, range_hdr, mut headers,
		.snapshot, ignore_malformed_range)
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
	return finish_bytes_response_with_policy(data, mime_type, method, range_hdr, mut headers,
		mode, false)
}

fn finish_bytes_response_with_policy(data []u8, mime_type string, method string, range_hdr string, mut headers map[string]string, mode ResponseBodyMode, ignore_malformed_range bool) ProtocolResponse {
	total := u64(data.len)
	if range_hdr.trim_space() != '' {
		if ignore_malformed_range {
			rr := parse_http_range(range_hdr, total)
			match rr.disposition {
				.satisfiable {
					slice_len := rr.end - rr.start + 1
					headers['Content-Range'] = 'bytes ${rr.start}-${rr.end}/${total}'
					headers['Content-Length'] = '${slice_len}'
					body := response_body(data[int(rr.start)..int(rr.end + 1)], method,
						mode)
					return ProtocolResponse{
						status:      206
						reason:      'Partial Content'
						mime_type:   mime_type
						body:        body
						headers:     headers
						total_size:  total
						range_start: rr.start
						range_end:   rr.end
						is_partial:  true
					}
				}
				.unsatisfiable {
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
				.none, .ignore {}
			}
		} else {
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

// HttpRangeDisposition classifies an HTTP `Range` header per RFC 9110.
pub enum HttpRangeDisposition {
	none
	ignore
	satisfiable
	unsatisfiable
}

// HttpRangeResult describes the parsed RFC 9110 byte range outcome against a
// resource of `total_size` bytes.
pub struct HttpRangeResult {
pub:
	// disposition indicates whether to ignore (`200`), satisfy (`206`), or reject (`416`).
	disposition HttpRangeDisposition
	// start is the inclusive start byte offset when `disposition == .satisfiable`.
	start u64
	// end is the inclusive end byte offset when `disposition == .satisfiable`.
	end u64
}

// parse_http_range classifies an HTTP `Range` header against `total_size`
// according to RFC 9110: unsupported units, malformed syntax (`bytes=abc`),
// inverted ranges (`bytes=5-2`), and multi-range lists (`bytes=0-1,3-4`) return
// `.ignore` (serve `200` full body), whereas syntactically valid single byte
// ranges that fall beyond `total_size` (or target an empty resource) return
// `.unsatisfiable` (`416` with `bytes */size`).
pub fn parse_http_range(header string, total_size u64) HttpRangeResult {
	trimmed := header.trim_space()
	if trimmed == '' {
		return HttpRangeResult{
			disposition: .none
		}
	}
	mut raw := trimmed
	if !raw.starts_with('bytes=') {
		if !raw.to_lower().starts_with('bytes=') {
			return HttpRangeResult{
				disposition: .ignore
			}
		}
	}
	if raw.index_u8(`,`) >= 0 {
		return HttpRangeResult{
			disposition: .ignore
		}
	}
	dash := raw.index_u8(`-`)
	if dash < 0 {
		return HttpRangeResult{
			disposition: .ignore
		}
	}
	first, left_end := trim_range_bound(raw, 'bytes='.len, dash)
	right_start, last := trim_range_bound(raw, dash + 1, raw.len)
	if first == left_end && right_start == last {
		return HttpRangeResult{
			disposition: .ignore
		}
	}
	if first == left_end {
		suffix := parse_strict_u64(raw, right_start, last) or {
			return HttpRangeResult{
				disposition: .ignore
			}
		}
		if suffix == 0 || total_size == 0 {
			return HttpRangeResult{
				disposition: .unsatisfiable
			}
		}
		start := if suffix >= total_size { u64(0) } else { total_size - suffix }
		return HttpRangeResult{
			disposition: .satisfiable
			start:       start
			end:         total_size - 1
		}
	}
	start := parse_strict_u64(raw, first, left_end) or {
		return HttpRangeResult{
			disposition: .ignore
		}
	}
	if right_start == last {
		if total_size == 0 || start >= total_size {
			return HttpRangeResult{
				disposition: .unsatisfiable
			}
		}
		return HttpRangeResult{
			disposition: .satisfiable
			start:       start
			end:         total_size - 1
		}
	}
	mut end := parse_strict_u64(raw, right_start, last) or {
		return HttpRangeResult{
			disposition: .ignore
		}
	}
	if end < start {
		return HttpRangeResult{
			disposition: .ignore
		}
	}
	if total_size == 0 || start >= total_size {
		return HttpRangeResult{
			disposition: .unsatisfiable
		}
	}
	if end >= total_size {
		end = total_size - 1
	}
	return HttpRangeResult{
		disposition: .satisfiable
		start:       start
		end:         end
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
	return file_response_with_policy(file_path, mime_type, head, range_header, mut headers,
		false)
}

fn file_response_with_policy(file_path string, mime_type string, head bool, range_header string, mut headers map[string]string, ignore_malformed_range bool) ProtocolResponse {
	resolved_mime := if mime_type.trim_space() != '' {
		mime_type.trim_space()
	} else {
		sniff_mime_type_for_file(file_path)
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
		headers['Access-Control-Expose-Headers'] = default_exposed_cors_headers
	}
	return finish_file_response_with_policy(file_path, resolved_mime, head, range_header, mut
		headers, ignore_malformed_range)
}

// Registered assets already have a normalized MIME type and default headers.
fn finish_file_response(file_path string, mime_type string, head bool, range_header string, mut headers map[string]string) ProtocolResponse {
	return finish_file_response_with_policy(file_path, mime_type, head, range_header, mut
		headers, false)
}

fn finish_file_response_with_policy(file_path string, mime_type string, head bool, range_header string, mut headers map[string]string, ignore_malformed_range bool) ProtocolResponse {
	// Read type and size from the same snapshot on every request. A registered
	// file can be resized, removed or replaced between range requests.
	info := os.stat(file_path) or { return missing_protocol_file(head) }
	if info.get_filetype() == .directory {
		return missing_protocol_file(head)
	}
	size := info.size
	if range_header.trim_space() != '' {
		if ignore_malformed_range {
			rr := parse_http_range(range_header, size)
			match rr.disposition {
				.satisfiable {
					slice_len := rr.end - rr.start + 1
					headers['Content-Range'] = 'bytes ${rr.start}-${rr.end}/${size}'
					headers['Content-Length'] = '${slice_len}'
					return ProtocolResponse{
						status:      206
						reason:      'Partial Content'
						mime_type:   mime_type
						headers:     headers
						file_path:   if head { '' } else { file_path }
						total_size:  size
						range_start: rr.start
						range_end:   rr.end
						is_partial:  true
					}
				}
				.unsatisfiable {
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
				.none, .ignore {}
			}
		} else {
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

// register_protocol_scheme_async registers an asynchronous custom URI scheme
// handler on the default global registry.
pub fn register_protocol_scheme_async(scheme string, handler AsyncSchemeHandler) ! {
	mut reg := default_protocol_registry()
	reg.register_scheme_handler_async(scheme, handler)!
}

// attach_protocol_binary_store binds `store` on the default global registry.
pub fn attach_protocol_binary_store(store &ipc.BinaryStore) {
	mut reg := default_protocol_registry()
	reg.attach_binary_store(store)
}

// attach_protocol_ipc_router binds `router` on the default global registry for
// direct `POST`/`PUT` calls to `vulpi://ipc-bin/__invoke/<cmd>`.
pub fn attach_protocol_ipc_router(router &ipc.Router) {
	mut reg := default_protocol_registry()
	reg.attach_ipc_router(router)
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

// sniff_mime_type_for_file returns the extension MIME type when known, or reads
// up to the first 512 bytes of `file_path` for magic-byte MIME sniffing.
pub fn sniff_mime_type_for_file(file_path string) string {
	ext_mime := mime_type_for_path(file_path)
	if ext_mime != 'application/octet-stream' {
		return ext_mime
	}
	mut f := os.open(file_path) or { return ext_mime }
	defer { f.close() }
	mut head := []u8{len: 512}
	n := f.read(mut head) or { return ext_mime }
	if n <= 0 {
		return ext_mime
	}
	return sniff_mime_type(head[..n], file_path)
}

// sniff_mime_type inspects `path`'s extension and `head` magic bytes to infer
// a `Content-Type` header when extension detection alone returns
// `application/octet-stream`.
pub fn sniff_mime_type(head []u8, path string) string {
	if path.trim_space() != '' {
		ext_mime := mime_type_for_path(path)
		if ext_mime != 'application/octet-stream' {
			return ext_mime
		}
	}
	if head.len == 0 {
		return 'application/octet-stream'
	}
	if head.len >= 8 && head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E && head[3] == 0x47
		&& head[4] == 0x0D && head[5] == 0x0A && head[6] == 0x1A && head[7] == 0x0A {
		return 'image/png'
	}
	if head.len >= 3 && head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF {
		return 'image/jpeg'
	}
	if head.len >= 6 && head[0] == `G` && head[1] == `I` && head[2] == `F` && head[3] == `8`
		&& (head[4] == `7` || head[4] == `9`) && head[5] == `a` {
		return 'image/gif'
	}
	if head.len >= 12 && head[0] == `R` && head[1] == `I` && head[2] == `F` && head[3] == `F` {
		if head[8] == `W` && head[9] == `E` && head[10] == `B` && head[11] == `P` {
			return 'image/webp'
		}
		if head[8] == `W` && head[9] == `A` && head[10] == `V` && head[11] == `E` {
			return 'audio/wav'
		}
		if head[8] == `A` && head[9] == `V` && head[10] == `I` && head[11] == ` ` {
			return 'video/x-msvideo'
		}
	}
	if head.len >= 5 && head[0] == `%` && head[1] == `P` && head[2] == `D` && head[3] == `F`
		&& head[4] == `-` {
		return 'application/pdf'
	}
	if head.len >= 4 && head[0] == 0x00 && head[1] == `a` && head[2] == `s` && head[3] == `m` {
		return 'application/wasm'
	}
	if head.len >= 4 && head[0] == `O` && head[1] == `g` && head[2] == `g` && head[3] == `S` {
		return 'audio/ogg'
	}
	if head.len >= 4 && head[0] == `f` && head[1] == `L` && head[2] == `a` && head[3] == `C` {
		return 'audio/flac'
	}
	if head.len >= 4 && head[0] == `P` && head[1] == `K`
		&& ((head[2] == 0x03 && head[3] == 0x04) || (head[2] == 0x05 && head[3] == 0x06)
			|| (head[2] == 0x07 && head[3] == 0x08)) {
		return 'application/zip'
	}
	if head.len >= 2 && head[0] == 0x1F && head[1] == 0x8B {
		return 'application/gzip'
	}
	if (head.len >= 3 && head[0] == `I` && head[1] == `D` && head[2] == `3`)
		|| (head.len >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0 && (head[1] & 0x06) != 0) {
		return 'audio/mpeg'
	}
	if head.len >= 12 && head[4] == `f` && head[5] == `t` && head[6] == `y` && head[7] == `p` {
		brand := head[8..12].bytestr()
		if brand == 'avif' || brand == 'avis' {
			return 'image/avif'
		}
		if brand == 'M4A ' {
			return 'audio/mp4'
		}
		if brand == 'qt  ' {
			return 'video/quicktime'
		}
		return 'video/mp4'
	}
	if head.len >= 4 && head[0] == 0x1A && head[1] == 0x45 && head[2] == 0xDF && head[3] == 0xA3 {
		hdr_str := head.bytestr().to_lower()
		if hdr_str.contains('webm') {
			return 'video/webm'
		}
		return 'video/x-matroska'
	}
	if head.len >= 14 && head[0] == `B` && head[1] == `M` {
		return 'image/bmp'
	}
	if head.len >= 4 && head[0] == 0x00 && head[1] == 0x00 && head[2] == 0x01 && head[3] == 0x00 {
		return 'image/x-icon'
	}
	if head.len >= 4 && head[0] == `w` && head[1] == `O` && head[2] == `F` && head[3] == `F` {
		return 'font/woff'
	}
	if head.len >= 4 && head[0] == `w` && head[1] == `O` && head[2] == `F` && head[3] == `2` {
		return 'font/woff2'
	}
	mut offset := 0
	if head.len >= 3 && head[0] == 0xEF && head[1] == 0xBB && head[2] == 0xBF {
		offset = 3
	}
	for offset < head.len && head[offset] in [` `, `\t`, `\r`, `\n`] {
		offset++
	}
	if offset < head.len {
		prefix_len := if head.len - offset > 64 { 64 } else { head.len - offset }
		lower := head[offset..offset + prefix_len].bytestr().to_lower()
		if lower.starts_with('<svg') {
			return 'image/svg+xml'
		}
		if lower.starts_with('<!doctype html') || lower.starts_with('<html') {
			return 'text/html; charset=utf-8'
		}
		if lower.starts_with('<?xml') {
			return 'application/xml; charset=utf-8'
		}
	}
	return 'application/octet-stream'
}
