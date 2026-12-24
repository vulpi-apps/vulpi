module http

import encoding.base64
import net
import os
import sync
import time
import vulpi.plugins.fs

$if !windows {
	#include <sys/stat.h>

	fn C.fchmod(fd i32, mode u32) i32
}

// default_download_max_bytes caps streamed direct-to-disk downloads by default (64 MiB).
pub const default_download_max_bytes = u64(64 * 1024 * 1024)

// inline_download_max_bytes caps inline (non-file) download responses (64 KiB).
pub const inline_download_max_bytes = u64(64 * 1024)

// max_download_error_body_bytes caps the response body prefix captured on non-2xx downloads (64 KiB).
pub const max_download_error_body_bytes = 64 * 1024

// max_stream_cancel_tombstones bounds queued pre-registration cancellation IDs.
pub const max_stream_cancel_tombstones = 64

// HttpStreamEventKind identifies the type of event delivered by `HttpClient.stream`.
pub enum HttpStreamEventKind {
	// headers signals response headers/status availability.
	headers
	// chunk delivers a slice of streamed response bytes.
	chunk
	// done signals clean end-of-stream with total byte count.
	done
	// error signals stream failure or cancellation.
	error
}

// HttpStreamEvent carries one streaming HTTP/SSE event.
pub struct HttpStreamEvent {
pub:
	// kind identifies whether this event is `headers`, `chunk`, `done`, or `error`.
	kind HttpStreamEventKind
	// stream_id identifies the originating stream.
	stream_id string
	// status_code carries the HTTP status code when known.
	status_code int
	// status_text carries the HTTP reason phrase when known.
	status_text string
	// headers carries lowercased response headers for `.headers` events.
	headers map[string]string
	// raw_headers preserves ordered `(lowercased_name, value)` response headers.
	raw_headers [][2]string
	// final_url carries the resolved URL after validated redirects.
	final_url string
	// chunk holds raw payload bytes for `.chunk` events.
	chunk []u8
	// total_bytes holds the cumulative byte count at `.done` time.
	total_bytes u64
	// message carries the redacted error description for `.error` events.
	message string
	// code carries a machine-readable error code for `.error` events.
	code string
	// stage carries the HTTP lifecycle stage (`validate`, `proxy`, `connect`,
	// `tls`, `send`, `read`, `redirect`) when known.
	stage string
	// url carries the sanitized origin-only URL associated with the failure when known.
	url string
	// unverified_tls_eof is true on `.done` when `allow_unclean_tls_eof` accepted
	// a close-delimited TLS body that ended without a peer `close_notify` alert.
	unverified_tls_eof bool
}

// StreamEmitFn receives streaming HTTP events from `HttpClient.stream`.
pub type StreamEmitFn = fn (ev HttpStreamEvent)

// StreamToken tracks cancellation state and active socket fd or HTTP/2
// stream cancel callback for one HTTP stream.
@[heap]
pub struct StreamToken {
	// stream_id uniquely identifies the stream.
	stream_id string
mut:
	mu        &sync.Mutex = sync.new_mutex()
	cancelled bool
	active_fd int = -1
	cancel_fn ?fn ()
}

// new_stream_token constructs a caller-owned `StreamToken` that can be passed
// via `RequestOptions.cancel_token` or `DownloadOptions.cancel_token`.
pub fn new_stream_token(stream_id string) &StreamToken {
	return &StreamToken{
		stream_id: stream_id.trim_space()
		mu:        sync.new_mutex()
	}
}

// set_active_fd binds the current socket descriptor to this token so
// `cancel()` can immediately shut down a stalled socket read/handshake.
// Calling `net.shutdown(fd)` while holding `t.mu` prevents racing with socket
// close and fd reuse.
fn (mut t StreamToken) set_active_fd(fd int) {
	t.mu.lock()
	defer { t.mu.unlock() }
	if t.cancelled {
		if fd >= 0 {
			net.shutdown(fd)
		}
		t.active_fd = -1
		return
	}
	t.active_fd = fd
}

// clear_active_fd unbinds the socket descriptor before closing the socket so
// a concurrent `cancel()` can never shut down a reused file descriptor.
fn (mut t StreamToken) clear_active_fd() {
	t.mu.lock()
	defer { t.mu.unlock() }
	t.active_fd = -1
}

// set_cancel_fn binds a per-stream cancel callback (used by HTTP/2 streams so
// cancelling one stream sends RST_STREAM without closing the shared socket).
fn (mut t StreamToken) set_cancel_fn(cb fn ()) {
	t.mu.lock()
	if t.cancelled {
		t.mu.unlock()
		cb()
		return
	}
	t.cancel_fn = cb
	t.mu.unlock()
}

// clear_cancel_fn unbinds the per-stream cancel callback once the stream ends.
fn (mut t StreamToken) clear_cancel_fn() {
	t.mu.lock()
	defer { t.mu.unlock() }
	t.cancel_fn = none
}

// cancel marks the stream token as cancelled and shuts down any active
// socket descriptor or invokes the bound per-stream cancel callback.
pub fn (mut t StreamToken) cancel() {
	t.mu.lock()
	t.cancelled = true
	if t.active_fd >= 0 {
		net.shutdown(t.active_fd)
		t.active_fd = -1
	}
	cb := t.cancel_fn
	t.cancel_fn = none
	t.mu.unlock()
	if f := cb {
		f()
	}
}

// is_cancelled reports whether cancellation was requested.
pub fn (mut t StreamToken) is_cancelled() bool {
	t.mu.lock()
	defer { t.mu.unlock() }
	return t.cancelled
}

// StreamManager tracks active `http.stream` and `http.download` handles for
// cancellation (including bounded pre-registration tombstones) and shutdown cleanup.
@[heap]
pub struct StreamManager {
mut:
	mu                &sync.Mutex = sync.new_mutex()
	active            map[string]&StreamToken
	cancel_tombstones []string
}

// new_stream_manager allocates an empty `StreamManager`.
pub fn new_stream_manager() &StreamManager {
	return &StreamManager{
		mu:     sync.new_mutex()
		active: map[string]&StreamToken{}
	}
}

fn (mut m StreamManager) push_tombstone_locked(id string) {
	if id in m.cancel_tombstones {
		return
	}
	m.cancel_tombstones << id
	for m.cancel_tombstones.len > max_stream_cancel_tombstones {
		m.cancel_tombstones.delete(0)
	}
}

fn (mut m StreamManager) consume_tombstone_locked(id string) bool {
	for idx, item in m.cancel_tombstones {
		if item == id {
			m.cancel_tombstones.delete(idx)
			return true
		}
	}
	return false
}

// cancel_tombstone_count returns the number of queued pre-registration cancellations.
pub fn (mut m StreamManager) cancel_tombstone_count() int {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.cancel_tombstones.len
}

// register creates and tracks a new `StreamToken` for `stream_id`. If `cancel`
// was already called for `stream_id` before registration, the returned token is
// already marked cancelled so no network bytes are sent.
pub fn (mut m StreamManager) register(stream_id string) !&StreamToken {
	return m.register_token(stream_id, unsafe { nil })
}

fn (mut m StreamManager) register_token(stream_id string, external &StreamToken) !&StreamToken {
	id := stream_id.trim_space()
	if id == '' {
		return error('vulpi.plugins.http: stream_id must not be empty')
	}
	m.mu.lock()
	defer { m.mu.unlock() }
	if id in m.active {
		return error('vulpi.plugins.http: stream_id already active: "${id}"')
	}
	pre_cancelled := m.consume_tombstone_locked(id)
	mut tok := if !isnil(external) {
		unsafe { external }
	} else {
		&StreamToken{
			stream_id: id
			mu:        sync.new_mutex()
		}
	}
	if pre_cancelled {
		tok.cancel()
	}
	m.active[id] = tok
	return tok
}

// cancel marks `stream_id` cancelled if active and returns true. When `stream_id`
// is not yet active, it records a bounded tombstone so a subsequent `register`
// cancels immediately before sending any bytes, and returns false.
pub fn (mut m StreamManager) cancel(stream_id string) bool {
	id := stream_id.trim_space()
	if id == '' {
		return false
	}
	m.mu.lock()
	if mut tok := m.active[id] {
		m.mu.unlock()
		tok.cancel()
		return true
	}
	m.push_tombstone_locked(id)
	m.mu.unlock()
	return false
}

// cancel_all cancels every currently active HTTP stream.
pub fn (mut m StreamManager) cancel_all() {
	m.mu.lock()
	mut list := []&StreamToken{cap: m.active.len}
	for _, mut tok in m.active {
		list << tok
	}
	m.mu.unlock()
	for mut tok in list {
		tok.cancel()
	}
}

// is_cancelled reports whether `stream_id` is currently marked cancelled.
pub fn (mut m StreamManager) is_cancelled(stream_id string) bool {
	m.mu.lock()
	mut tok := m.active[stream_id] or {
		m.mu.unlock()
		return false
	}
	m.mu.unlock()
	return tok.is_cancelled()
}

// remove deletes `stream_id` from the active stream table.
pub fn (mut m StreamManager) remove(stream_id string) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.active.delete(stream_id)
}

// active_count returns the number of active tracked streams.
pub fn (mut m StreamManager) active_count() int {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.active.len
}

// DownloadOptions configures direct-to-disk or bounded inline `HttpClient.download`.
pub struct DownloadOptions {
pub:
	// method selects the HTTP verb (default `.get`).
	method HttpMethod = .get
	// url is the validated download source URL.
	url string
	// headers holds optional custom request headers.
	headers map[string]string
	// redirect_policy controls HTTP redirect handling (default `.follow`).
	redirect_policy RedirectPolicy = .follow
	// max_redirects caps redirect hops when `redirect_policy == .follow`.
	max_redirects int = 5
	// timeout_ms overrides the client timeout when positive (`no_timeout_ms` disables).
	timeout_ms int
	// total_timeout_ms overrides the whole-request deadline (`no_timeout_ms` disables).
	total_timeout_ms int
	// idle_timeout_ms caps silence between chunks (`no_timeout_ms` disables).
	idle_timeout_ms int
	// max_bytes caps the download size (<= 0 uses `default_download_max_bytes`
	// for disk downloads or `inline_download_max_bytes` for inline mode).
	max_bytes u64
	// content_types optionally restricts the response Content-Type to one of
	// these case-insensitive prefixes (for example `application/pdf`, `image/`).
	content_types []string
	// proxy_url optionally overrides `HttpClient.proxy_url` for this download.
	proxy_url string
	// connect_timeout_ms overrides the TCP+TLS connect deadline in milliseconds
	// when positive (`no_timeout_ms` disables).
	connect_timeout_ms int
	// auto_decompress overrides transparent gzip/deflate decoding when specified.
	auto_decompress ?bool
	// cancel_token optionally binds a caller-owned `StreamToken` for cancelling
	// an in-flight download (removing any temporary file).
	cancel_token &StreamToken = unsafe { nil }
	// stream_manager optionally registers this download under `download_id` so
	// callers can cancel via `stream_manager.cancel(download_id)`.
	stream_manager &StreamManager = unsafe { nil }
	// download_id identifies this download inside `stream_manager` when both are set.
	download_id string
	// allow_unclean_tls_eof opts out of failing closed on close-delimited TLS
	// downloads that end without a peer `close_notify` alert.
	allow_unclean_tls_eof bool
	// http2 enables HTTP/2 (`h2`) ALPN negotiation with HTTP/1.1 fallback.
	http2 bool
}

// DownloadResult describes the completed outcome of `HttpClient.download`.
pub struct DownloadResult {
pub:
	// path is the canonical written path when saved to disk, else empty.
	path string
	// size is the total number of downloaded bytes.
	size u64
	// content_type is the lowercased response Content-Type header value.
	content_type string
	// status_code is the final HTTP response status code.
	status_code int
	// final_url is the resolved URL after validated redirects.
	final_url string
	// data_b64 contains Base64 bytes when downloaded inline without a target file.
	data_b64 string
	// unverified_tls_eof is true when `allow_unclean_tls_eof` accepted a
	// close-delimited TLS download without a peer `close_notify` alert.
	unverified_tls_eof bool
}

// DownloadProgressFn receives `(bytes_downloaded, expected_total_bytes)`.
pub type DownloadProgressFn = fn (received u64, expected u64)

@[heap]
struct StreamRunState {
mut:
	headers_emitted bool
	total_read      u64
	first_status    int
}

@[heap]
struct DownloadRunState {
mut:
	tmp_file        os.File
	tmp_open        bool
	inline_buf      []u8
	written         u64
	write_err       string
	is_error_status bool
	error_status    int
	error_headers   map[string]string
	error_body_buf  []u8
}

fn emit_stream_error_event(emit StreamEmitFn, stream_id string, status_code int, message string, code string, stage string, raw_url string) {
	if emit == unsafe { nil } {
		return
	}
	emit(HttpStreamEvent{
		kind:        .error
		stream_id:   stream_id
		status_code: status_code
		message:     redact_secrets(message)
		code:        code
		stage:       stage
		url:         if raw_url != '' { sanitize_url_for_error(raw_url) } else { '' }
	})
}

// stream executes a streaming/SSE HTTP request tracked under `mgr` and
// delivers `HttpStreamEvent` items incrementally via `emit`. Every call is
// guaranteed to emit `.headers` before any `.chunk` and exactly one terminal
// `.done` or `.error` event on all exit paths.
pub fn (c HttpClient) stream(mut mgr StreamManager, stream_id string, opts RequestOptions, emit StreamEmitFn) ! {
	mut current_url, basic_auth := c.validate_url_with_userinfo(opts.url) or {
		emit_stream_error_event(emit, stream_id, 0, err.msg(), 'invalid_request', 'validate',
			opts.url)
		return err
	}
	validate_headers(opts.headers) or {
		http_err := make_http_error('validate', current_url, err.msg(), 0, err.code())
		emit_stream_error_event(emit, stream_id, 0, http_err.msg(), 'invalid_request',
			'validate', current_url)
		return http_err
	}
	validate_raw_headers(opts.raw_headers) or {
		http_err := make_http_error('validate', current_url, err.msg(), 0, err.code())
		emit_stream_error_event(emit, stream_id, 0, http_err.msg(), 'invalid_request',
			'validate', current_url)
		return http_err
	}
	mut tok := mgr.register_token(stream_id, opts.cancel_token) or {
		http_err := make_http_error('validate', current_url, err.msg(), 0, err.code())
		emit_stream_error_event(emit, stream_id, 0, http_err.msg(), 'invalid_request',
			'validate', current_url)
		return http_err
	}
	defer { mgr.remove(stream_id) }

	limit := if opts.max_bytes > 0 {
		u64(opts.max_bytes)
	} else if c.max_bytes > 0 {
		u64(c.max_bytes)
	} else {
		default_download_max_bytes
	}
	timeout_ms := c.effective_total_timeout_ms(opts)
	connect_ms := c.effective_connect_timeout_ms(opts.connect_timeout_ms)
	idle_ms := c.effective_idle_timeout_ms(opts.idle_timeout_ms)
	allow_unclean_eof := c.allow_unclean_tls_eof || opts.allow_unclean_tls_eof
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
		http_err := make_http_error('validate', current_url, err.msg(), 0, err.code())
		emit_stream_error_event(emit, stream_id, 0, http_err.msg(), 'invalid_request',
			'validate', current_url)
		return http_err
	}
	mut cur_headers := opts.headers.clone()
	mut cur_raw_headers := opts.raw_headers.clone()
	if basic_auth != '' && !has_header_ci(cur_headers, 'authorization')
		&& !has_pair_ci(cur_raw_headers, 'authorization') {
		cur_headers['Authorization'] = basic_auth
	}
	encoded_body, extra_ct := encode_request_body(opts.body, opts.body_v2) or {
		http_err := make_http_error('validate', current_url, err.msg(), 0, err.code())
		emit_stream_error_event(emit, stream_id, 0, http_err.msg(), 'invalid_request',
			'validate', current_url)
		return http_err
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

	eff_redir := c.effective_redirect_policy(opts.redirect_policy)
	cross_body_pol := c.effective_cross_origin_body_redirect_policy(opts)
	for hop := 0; hop <= max_hops; hop++ {
		if tok.is_cancelled() {
			emit_stream_error_event(emit, stream_id, 0, 'stream cancelled', 'cancelled',
				'read', current_url)
			return make_http_error_kind('read', .cancelled, current_url, 'vulpi.plugins.http: stream "${stream_id}" cancelled',
				0, 0)
		}
		parsed := parse_http_url_with_options(current_url, c.strip_url_fragment, c.allow_url_userinfo) or {
			http_err := make_http_error('validate', current_url, err.msg(), 0, err.code())
			emit_stream_error_event(emit, stream_id, 0, http_err.msg(), 'invalid_request',
				'validate', current_url)
			return http_err
		}
		mut st := &StreamRunState{}

		hop_resp := c.execute_single_hop_with_h2(parsed, cur_method, cur_custom_method,
			cur_headers, cur_raw_headers, cur_body, limit, deadline, has_deadline, connect_ms,
			idle_ms, max_hdrs, max_hdr_bytes, opts.raw_compressed, opts.proxy_url,
			eff_redir, allow_unclean_eof, c.http2 || opts.http2, mut tok, fn [stream_id, current_url, emit, mut st] (sc int, stxt string, hdrs map[string]string, rhdrs [][2]string) ! {
				st.first_status = sc
				if !st.headers_emitted {
					st.headers_emitted = true
					if emit != unsafe { nil } {
						emit(HttpStreamEvent{
							kind:        .headers
							stream_id:   stream_id
							status_code: sc
							status_text: stxt
							headers:     hdrs
							raw_headers: rhdrs
							final_url:   current_url
						})
					}
				}
			}, fn [mut tok, stream_id, limit, emit, mut st] (chunk []u8) ! {
				if tok.is_cancelled() {
					return error('vulpi.plugins.http: stream cancelled')
				}
				if chunk.len > 0 {
					next_total := st.total_read + u64(chunk.len)
					if next_total > limit {
						return error('vulpi.plugins.http: stream exceeded max_bytes ${limit}')
					}
					st.total_read = next_total
					if emit != unsafe { nil } {
						emit(HttpStreamEvent{
							kind:      .chunk
							stream_id: stream_id
							chunk:     chunk.clone()
						})
					}
				}
			}) or {
			msg := redact_secrets(err.msg())
			mut err_stage := 'read'
			mut err_url := sanitize_url_for_error(current_url)
			mut err_status := 0
			mut err_kind := HttpErrorKind.unknown
			if err is HttpError {
				err_stage = err.stage
				if err.url != '' {
					err_url = err.url
				}
				err_status = err.status_code
				err_kind = err.kind
			}
			code := if tok.is_cancelled() || err_kind == .cancelled {
				'cancelled'
			} else if err_kind == .tls_truncated || err.code() == err_code_tls_truncated {
				'tls_truncated'
			} else if err_kind == .timeout || msg.contains('timed out') {
				'timeout'
			} else {
				'transport_error'
			}
			if emit != unsafe { nil } {
				emit(HttpStreamEvent{
					kind:        .error
					stream_id:   stream_id
					status_code: err_status
					message:     msg
					code:        code
					stage:       err_stage
					url:         err_url
				})
			}
			return err
		}

		if is_redirect_status(hop_resp.status_code) {
			match eff_redir {
				.manual {
					if !st.headers_emitted && emit != unsafe { nil } {
						st.headers_emitted = true
						emit(HttpStreamEvent{
							kind:        .headers
							stream_id:   stream_id
							status_code: hop_resp.status_code
							status_text: hop_resp.status_text
							headers:     hop_resp.headers
							raw_headers: hop_resp.raw_headers
							final_url:   current_url
						})
					}
					if emit != unsafe { nil } {
						emit(HttpStreamEvent{
							kind:               .done
							stream_id:          stream_id
							status_code:        hop_resp.status_code
							status_text:        hop_resp.status_text
							headers:            hop_resp.headers
							raw_headers:        hop_resp.raw_headers
							final_url:          current_url
							total_bytes:        st.total_read
							unverified_tls_eof: hop_resp.unverified_tls_eof
						})
					}
					return
				}
				.error, .inherit {
					msg := 'redirect denied (${hop_resp.status_code}) from "${sanitize_url_for_error(current_url)}"'
					emit_stream_error_event(emit, stream_id, hop_resp.status_code, msg,
						'redirect_denied', 'redirect', current_url)
					return make_http_error('redirect', current_url, 'vulpi.plugins.http: ${msg}',
						hop_resp.status_code, 0)
				}
				.follow {
					loc := header_value_ci(hop_resp.headers, 'location')
					if loc == '' {
						// HTTP-8: 3xx without Location returns response as-is.
						if !st.headers_emitted && emit != unsafe { nil } {
							st.headers_emitted = true
							emit(HttpStreamEvent{
								kind:        .headers
								stream_id:   stream_id
								status_code: hop_resp.status_code
								status_text: hop_resp.status_text
								headers:     hop_resp.headers
								raw_headers: hop_resp.raw_headers
								final_url:   current_url
							})
						}
						if emit != unsafe { nil } {
							emit(HttpStreamEvent{
								kind:               .done
								stream_id:          stream_id
								status_code:        hop_resp.status_code
								status_text:        hop_resp.status_text
								headers:            hop_resp.headers
								raw_headers:        hop_resp.raw_headers
								final_url:          current_url
								total_bytes:        st.total_read
								unverified_tls_eof: hop_resp.unverified_tls_eof
							})
						}
						return
					}
					if hop >= max_hops {
						msg := 'exceeded max_redirects (${max_hops})'
						emit_stream_error_event(emit, stream_id, hop_resp.status_code,
							msg, 'too_many_redirects', 'redirect', current_url)
						return make_http_error('redirect', current_url, 'vulpi.plugins.http: ${msg}',
							hop_resp.status_code, 0)
					}
					next_raw := resolve_redirect_url(current_url, loc) or {
						http_err := make_http_error('redirect', current_url, err.msg(),
							hop_resp.status_code, err.code())
						emit_stream_error_event(emit, stream_id, hop_resp.status_code,
							http_err.msg(), 'invalid_redirect', 'redirect', current_url)
						return http_err
					}
					next_url := c.validate_url(next_raw) or {
						emit_stream_error_event(emit, stream_id, 0, err.msg(), 'ssrf_denied',
							'redirect', next_raw)
						return err
					}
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
								msg := 'redirect_denied: cross-origin redirect with body refused (${hop_resp.status_code})'
								emit_stream_error_event(emit, stream_id, hop_resp.status_code,
									msg, 'redirect_denied', 'redirect', next_url)
								return make_http_error('redirect', next_url, msg, hop_resp.status_code,
									0)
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

		if !st.headers_emitted && emit != unsafe { nil } {
			st.headers_emitted = true
			emit(HttpStreamEvent{
				kind:        .headers
				stream_id:   stream_id
				status_code: hop_resp.status_code
				status_text: hop_resp.status_text
				headers:     hop_resp.headers
				raw_headers: hop_resp.raw_headers
				final_url:   current_url
			})
		}
		if emit != unsafe { nil } {
			emit(HttpStreamEvent{
				kind:               .done
				stream_id:          stream_id
				status_code:        hop_resp.status_code
				status_text:        hop_resp.status_text
				headers:            hop_resp.headers
				raw_headers:        hop_resp.raw_headers
				final_url:          current_url
				total_bytes:        st.total_read
				unverified_tls_eof: hop_resp.unverified_tls_eof
			})
		}
		return
	}
	msg := 'exceeded max_redirects (${max_hops})'
	emit_stream_error_event(emit, stream_id, 0, msg, 'too_many_redirects', 'redirect',
		current_url)
	return make_http_error('redirect', current_url, 'vulpi.plugins.http: ${msg}', 0, 0)
}

// download streams an HTTP response directly to `rel_path` inside `target_fs`
// using an exclusive `0600` temporary file and atomic rename, or falls back to
// a bounded inline Base64 response (`<= 64 KiB`) when `target_fs` is `none`.
// Supports cancellation via `DownloadOptions.cancel_token` or
// `DownloadOptions.stream_manager` + `DownloadOptions.download_id`, and returns
// a typed `HttpError` carrying status, headers, and a bounded body prefix on non-2xx.
pub fn (c HttpClient) download(opts DownloadOptions, target_fs ?fs.ScopedFs, rel_path string, on_progress ?DownloadProgressFn) !DownloadResult {
	mut current_url, basic_auth := c.validate_url_with_userinfo(opts.url)!
	validate_headers(opts.headers) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	is_disk := target_fs != none
	limit := if opts.max_bytes > 0 {
		opts.max_bytes
	} else if is_disk {
		default_download_max_bytes
	} else {
		inline_download_max_bytes
	}
	if !is_disk && limit > inline_download_max_bytes {
		return make_http_error_kind('validate', .body_limit, current_url, 'vulpi.plugins.http: inline download without target path cannot exceed ${inline_download_max_bytes} bytes',
			0, 0)
	}

	mut managed_dl := false
	dl_id := opts.download_id.trim_space()
	mut tok := &StreamToken{
		mu: sync.new_mutex()
	}
	if !isnil(opts.stream_manager) && dl_id != '' {
		mut mgr := unsafe { opts.stream_manager }
		tok = mgr.register_token(dl_id, opts.cancel_token)!
		managed_dl = true
	} else if !isnil(opts.cancel_token) {
		tok = unsafe { opts.cancel_token }
	}
	defer {
		if managed_dl && !isnil(opts.stream_manager) {
			mut mgr := unsafe { opts.stream_manager }
			mgr.remove(dl_id)
		}
	}

	if tok.is_cancelled() {
		return make_http_error_kind('read', .cancelled, current_url, 'vulpi.plugins.http: download cancelled',
			0, 0)
	}

	mut dest_final := ''
	mut tmp_path := ''
	mut dest_scoped := fs.ScopedFs{}
	if target := target_fs {
		dest_scoped = target
		cleaned := fs.clean_relative(rel_path)!
		if cleaned == '' {
			return error('vulpi.plugins.http: download target path must be a file')
		}
		os.mkdir_all(target.root)!
		if target.has_link_below(cleaned)! {
			return error('vulpi.plugins.fs: download target must not traverse symlinks: "${rel_path}"')
		}
		dest_final = target.resolve(cleaned)!
		parent := os.dir(dest_final)
		os.mkdir_all(parent)!
		if target.has_link_below(cleaned)! {
			return error('vulpi.plugins.fs: download target contains symlink after mkdir: "${rel_path}"')
		}
		tmp_path = os.join_path(parent, '.vulpi.dl.${os.getpid()}.${time.now().unix_nano()}')
	}

	timeout_ms := if opts.total_timeout_ms < 0 || opts.timeout_ms < 0 {
		no_timeout_ms
	} else if opts.total_timeout_ms > 0 {
		opts.total_timeout_ms
	} else if opts.timeout_ms > 0 {
		opts.timeout_ms
	} else {
		c.effective_timeout(0)
	}
	connect_ms := c.effective_connect_timeout_ms(opts.connect_timeout_ms)
	idle_ms := c.effective_idle_timeout_ms(opts.idle_timeout_ms)
	allow_unclean_eof := c.allow_unclean_tls_eof || opts.allow_unclean_tls_eof
	dl_raw_compressed := if ad := opts.auto_decompress { !ad } else { true }
	eff_redir := c.effective_redirect_policy(opts.redirect_policy)
	max_hdrs := if c.max_response_headers > 0 {
		c.max_response_headers
	} else {
		default_max_response_headers
	}
	mut max_hdr_bytes := if c.max_header_bytes > 0 {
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

	mut cur_method := opts.method
	mut cur_headers := opts.headers.clone()
	mut cur_raw_headers := [][2]string{}
	if basic_auth != '' && !has_header_ci(cur_headers, 'authorization') {
		cur_headers['Authorization'] = basic_auth
	}
	max_hops := if opts.max_redirects > 0 {
		opts.max_redirects
	} else if c.max_redirects > 0 {
		c.max_redirects
	} else {
		default_max_redirects
	}

	for hop := 0; hop <= max_hops; hop++ {
		if tok.is_cancelled() {
			if is_disk && tmp_path != '' {
				os.rm(tmp_path) or {}
			}
			return make_http_error_kind('read', .cancelled, current_url, 'vulpi.plugins.http: download cancelled',
				0, 0)
		}
		parsed := parse_http_url_with_options(current_url, c.strip_url_fragment, c.allow_url_userinfo) or {
			return make_http_error('validate', current_url, err.msg(), 0, err.code())
		}
		mut st := &DownloadRunState{}
		if is_disk {
			st.tmp_file = os.open_file(tmp_path, 'wbx', 0o600)!
			$if !windows {
				if C.fchmod(i32(st.tmp_file.fd), 0o600) != 0 {
					st.tmp_file.close()
					os.rm(tmp_path) or {}
					return error('vulpi.plugins.http: fchmod failed for "${tmp_path}"')
				}
			}
			st.tmp_open = true
		}

		mut expected_total := u64(0)
		expected_ptr := &expected_total
		hop_resp := c.execute_single_hop_with_h2(parsed, cur_method, '', cur_headers,
			cur_raw_headers, '', limit, deadline, has_deadline, connect_ms, idle_ms, max_hdrs,
			max_hdr_bytes, dl_raw_compressed, opts.proxy_url, eff_redir, allow_unclean_eof,
			c.http2 || opts.http2, mut tok,
			fn [limit, opts, expected_ptr, is_disk, tmp_path, mut st] (sc int, _stxt string, hdrs map[string]string, _rhdrs [][2]string) ! {
				if sc < 200 || sc >= 300 {
					st.is_error_status = true
					st.error_status = sc
					st.error_headers = hdrs.clone()
					if st.tmp_open {
						st.tmp_file.close()
						st.tmp_open = false
						if is_disk && tmp_path != '' {
							os.rm(tmp_path) or {}
						}
					}
					return
				}
				cl_str := header_value_ci(hdrs, 'content-length')
				if cl_str != '' && is_all_digits(cl_str) {
					cl_val := cl_str.u64()
					unsafe {
						*expected_ptr = cl_val
					}
					if cl_val > limit {
						return error('vulpi.plugins.http: download expected size ${cl_val} exceeds limit ${limit}')
					}
				}
				ct := header_value_ci(hdrs, 'content-type').to_lower()
				if opts.content_types.len > 0 {
					media_type := ct.all_before(';').trim_space()
					mut allowed_ct := false
					for prefix in opts.content_types {
						p := prefix.trim_space().to_lower()
						if p != '' && (media_type == p || media_type.starts_with(p)) {
							allowed_ct = true
							break
						}
					}
					if !allowed_ct {
						return error('vulpi.plugins.http: content-type "${media_type}" is not allowed')
					}
				}
			}, fn [is_disk, limit, on_progress, expected_ptr, mut tok, mut st] (chunk []u8) ! {
				if tok.is_cancelled() {
					return error('vulpi.plugins.http: download cancelled')
				}
				if st.is_error_status {
					if chunk.len > 0 && st.error_body_buf.len < max_download_error_body_bytes {
						rem := max_download_error_body_bytes - st.error_body_buf.len
						take := if chunk.len > rem { chunk[..rem] } else { chunk }
						st.error_body_buf << take
					}
					return
				}
				if chunk.len > 0 {
					next_total := st.written + u64(chunk.len)
					if next_total > limit {
						return error('vulpi.plugins.http: download size exceeds limit ${limit}')
					}
					if is_disk {
						if st.tmp_open {
							st.tmp_file.write(chunk) or {
								st.write_err = err.msg()
								return error('vulpi.plugins.http: disk write failed: ${err.msg()}')
							}
						}
					} else {
						st.inline_buf << chunk
					}
					st.written = next_total
					if cb := on_progress {
						exp := unsafe { *expected_ptr }
						cb(st.written, exp)
					}
				}
			}) or {
			if st.tmp_open {
				st.tmp_file.close()
				st.tmp_open = false
			}
			if is_disk && tmp_path != '' {
				os.rm(tmp_path) or {}
			}
			if err is HttpError {
				return err
			}
			return make_http_error('read', current_url, 'vulpi.plugins.http: download failed: ${err.msg()}',
				0, err.code())
		}

		if st.tmp_open {
			st.tmp_file.flush()
			st.tmp_file.close()
			st.tmp_open = false
		}
		if st.write_err != '' {
			if is_disk {
				os.rm(tmp_path) or {}
			}
			return make_http_error('read', current_url, 'vulpi.plugins.http: download disk write failed: ${st.write_err}',
				hop_resp.status_code, 0)
		}

		if is_redirect_status(hop_resp.status_code) {
			if is_disk {
				os.rm(tmp_path) or {}
			}
			match eff_redir {
				.manual {
					return IError(HttpError{
						stage:            'redirect'
						kind:             .http_status
						url:              sanitize_url_for_error(current_url)
						sensitive_url:    current_url
						os_error:         'vulpi.plugins.http: unexpected redirect (${hop_resp.status_code}) during download'
						status_code:      hop_resp.status_code
						response_headers: hop_resp.headers.clone()
						response_body:    st.error_body_buf.bytestr()
					})
				}
				.error, .inherit {
					return make_http_error('redirect', current_url, 'vulpi.plugins.http: redirect denied (${hop_resp.status_code}) from "${sanitize_url_for_error(current_url)}"',
						hop_resp.status_code, 0)
				}
				.follow {
					if hop >= max_hops {
						return error('vulpi.plugins.http: exceeded max_redirects (${max_hops})')
					}
					loc := header_value_ci(hop_resp.headers, 'location')
					if loc == '' {
						return error('vulpi.plugins.http: redirect response missing Location header')
					}
					next_raw := resolve_redirect_url(current_url, loc)!
					next_url := c.validate_url(next_raw)!
					if !same_origin(current_url, next_url) {
						strip_sensitive_cross_origin_headers(mut cur_headers)
						strip_sensitive_cross_origin_raw_headers(mut cur_raw_headers)
					}
					if hop_resp.status_code == 303 {
						if cur_method != .head {
							cur_method = .get
						}
					} else if (hop_resp.status_code == 301 || hop_resp.status_code == 302)
						&& cur_method == .post {
						cur_method = .get
					}
					current_url = next_url
					continue
				}
			}
		}

		if hop_resp.status_code < 200 || hop_resp.status_code >= 300 {
			if is_disk {
				os.rm(tmp_path) or {}
			}
			return IError(HttpError{
				stage:            'read'
				kind:             .http_status
				url:              sanitize_url_for_error(current_url)
				sensitive_url:    current_url
				os_error:         'vulpi.plugins.http: download returned status ${hop_resp.status_code}'
				status_code:      hop_resp.status_code
				response_headers: hop_resp.headers.clone()
				response_body:    st.error_body_buf.bytestr()
			})
		}

		ct := header_value_ci(hop_resp.headers, 'content-type').to_lower()
		if opts.content_types.len > 0 {
			media_type := ct.all_before(';').trim_space()
			mut allowed_ct := false
			for prefix in opts.content_types {
				p := prefix.trim_space().to_lower()
				if p != '' && (media_type == p || media_type.starts_with(p)) {
					allowed_ct = true
					break
				}
			}
			if !allowed_ct {
				if is_disk {
					os.rm(tmp_path) or {}
				}
				return error('vulpi.plugins.http: content-type "${media_type}" is not allowed')
			}
		}

		if is_disk {
			if dest_scoped.has_link_below(rel_path)! {
				os.rm(tmp_path) or {}
				return error('vulpi.plugins.fs: download target contains symlink before finalize: "${rel_path}"')
			}
			os.mv(tmp_path, dest_final) or {
				os.rm(tmp_path) or {}
				return error('vulpi.plugins.http: failed to finalize download "${dest_final}": ${err.msg()}')
			}
			canon := dest_scoped.canonical_path(rel_path) or { dest_final }
			return DownloadResult{
				path:               canon
				size:               st.written
				content_type:       ct
				status_code:        hop_resp.status_code
				final_url:          current_url
				unverified_tls_eof: hop_resp.unverified_tls_eof
			}
		}

		return DownloadResult{
			size:               st.written
			content_type:       ct
			status_code:        hop_resp.status_code
			final_url:          current_url
			data_b64:           base64.encode(st.inline_buf)
			unverified_tls_eof: hop_resp.unverified_tls_eof
		}
	}
	if is_disk {
		os.rm(tmp_path) or {}
	}
	return error('vulpi.plugins.http: exceeded max_redirects (${max_hops})')
}
