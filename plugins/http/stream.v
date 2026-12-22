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
	// url carries the redacted URL associated with the failure when known.
	url string
}

// StreamEmitFn receives streaming HTTP events from `HttpClient.stream`.
pub type StreamEmitFn = fn (ev HttpStreamEvent)

// StreamToken tracks cancellation state and active socket fd for one HTTP stream.
@[heap]
pub struct StreamToken {
	// stream_id uniquely identifies the stream.
	stream_id string
mut:
	mu        &sync.Mutex = sync.new_mutex()
	cancelled bool
	active_fd int = -1
}

// set_active_fd binds the current socket descriptor to this token so
// `cancel()` can immediately shut down a stalled socket read/handshake.
fn (mut t StreamToken) set_active_fd(fd int) {
	t.mu.lock()
	already_cancelled := t.cancelled
	if !already_cancelled {
		t.active_fd = fd
	}
	t.mu.unlock()
	if already_cancelled && fd >= 0 {
		net.shutdown(fd)
	}
}

// clear_active_fd unbinds the socket descriptor when an operation finishes.
fn (mut t StreamToken) clear_active_fd() {
	t.mu.lock()
	t.active_fd = -1
	t.mu.unlock()
}

// cancel marks the stream token as cancelled and shuts down any active
// socket descriptor immediately so stalled reads wake without waiting for timeout.
pub fn (mut t StreamToken) cancel() {
	t.mu.lock()
	t.cancelled = true
	fd := t.active_fd
	t.mu.unlock()
	if fd >= 0 {
		net.shutdown(fd)
	}
}

// is_cancelled reports whether cancellation was requested.
pub fn (mut t StreamToken) is_cancelled() bool {
	t.mu.lock()
	defer { t.mu.unlock() }
	return t.cancelled
}

// StreamManager tracks active `http.stream` handles for cancellation and
// unified shutdown cleanup.
@[heap]
pub struct StreamManager {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	active map[string]&StreamToken
}

// new_stream_manager allocates an empty `StreamManager`.
pub fn new_stream_manager() &StreamManager {
	return &StreamManager{
		mu:     sync.new_mutex()
		active: map[string]&StreamToken{}
	}
}

// register creates and tracks a new `StreamToken` for `stream_id`.
pub fn (mut m StreamManager) register(stream_id string) !&StreamToken {
	id := stream_id.trim_space()
	if id == '' {
		return error('vulpi.plugins.http: stream_id must not be empty')
	}
	m.mu.lock()
	defer { m.mu.unlock() }
	if id in m.active {
		return error('vulpi.plugins.http: stream_id already active: "${id}"')
	}
	tok := &StreamToken{
		stream_id: id
		mu:        sync.new_mutex()
	}
	m.active[id] = tok
	return tok
}

// cancel marks `stream_id` cancelled if active and returns true.
pub fn (mut m StreamManager) cancel(stream_id string) bool {
	id := stream_id.trim_space()
	m.mu.lock()
	mut tok := m.active[id] or {
		m.mu.unlock()
		return false
	}
	m.mu.unlock()
	tok.cancel()
	return true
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
	tmp_file   os.File
	tmp_open   bool
	inline_buf []u8
	written    u64
	write_err  string
}

// stream executes a streaming/SSE HTTP request tracked under `mgr` and
// delivers `HttpStreamEvent` items incrementally via `emit`.
pub fn (c HttpClient) stream(mut mgr StreamManager, stream_id string, opts RequestOptions, emit StreamEmitFn) ! {
	mut current_url, basic_auth := c.validate_url_with_userinfo(opts.url)!
	validate_headers(opts.headers) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	validate_raw_headers(opts.raw_headers) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	mut tok := mgr.register(stream_id)!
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

	eff_redir := c.effective_redirect_policy(opts.redirect_policy)
	cross_body_pol := c.effective_cross_origin_body_redirect_policy(opts)
	for hop := 0; hop <= max_hops; hop++ {
		if tok.is_cancelled() {
			emit(HttpStreamEvent{
				kind:      .error
				stream_id: stream_id
				message:   'stream cancelled'
				code:      'cancelled'
				stage:     'read'
				url:       redact_url(current_url)
			})
			return make_http_error('read', current_url, 'vulpi.plugins.http: stream "${stream_id}" cancelled',
				0, 0)
		}
		parsed := parse_http_url_with_options(current_url, c.strip_url_fragment, c.allow_url_userinfo) or {
			return make_http_error('validate', current_url, err.msg(), 0, err.code())
		}
		mut st := &StreamRunState{}

		hop_resp := c.execute_single_hop(parsed, cur_method, cur_custom_method, cur_headers,
			cur_raw_headers, cur_body, limit, deadline, has_deadline, connect_ms,
			idle_ms, max_hdrs, max_hdr_bytes, opts.raw_compressed, opts.proxy_url,
			eff_redir, mut tok, fn [stream_id, current_url, emit, mut st] (sc int, stxt string, hdrs map[string]string, rhdrs [][2]string) ! {
				st.first_status = sc
				if !st.headers_emitted {
					st.headers_emitted = true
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
					emit(HttpStreamEvent{
						kind:      .chunk
						stream_id: stream_id
						chunk:     chunk.clone()
					})
				}
			}) or {
			msg := redact_secrets(err.msg())
			mut err_stage := 'read'
			mut err_url := redact_url(current_url)
			mut err_status := 0
			if err is HttpError {
				err_stage = err.stage
				if err.url != '' {
					err_url = err.url
				}
				err_status = err.status_code
			}
			code := if tok.is_cancelled() {
				'cancelled'
			} else if msg.contains('timed out') {
				'timeout'
			} else {
				'transport_error'
			}
			emit(HttpStreamEvent{
				kind:        .error
				stream_id:   stream_id
				status_code: err_status
				message:     msg
				code:        code
				stage:       err_stage
				url:         err_url
			})
			return err
		}

		if is_redirect_status(hop_resp.status_code) {
			match eff_redir {
				.manual {
					emit(HttpStreamEvent{
						kind:        .headers
						stream_id:   stream_id
						status_code: hop_resp.status_code
						status_text: hop_resp.status_text
						headers:     hop_resp.headers
						raw_headers: hop_resp.raw_headers
						final_url:   current_url
					})
					emit(HttpStreamEvent{
						kind:        .done
						stream_id:   stream_id
						status_code: hop_resp.status_code
						status_text: hop_resp.status_text
						headers:     hop_resp.headers
						raw_headers: hop_resp.raw_headers
						final_url:   current_url
						total_bytes: st.total_read
					})
					return
				}
				.error, .inherit {
					msg := 'redirect denied (${hop_resp.status_code}) from "${redact_url(current_url)}"'
					emit(HttpStreamEvent{
						kind:        .error
						stream_id:   stream_id
						status_code: hop_resp.status_code
						message:     msg
						code:        'redirect_denied'
						stage:       'redirect'
						url:         redact_url(current_url)
					})
					return make_http_error('redirect', current_url, 'vulpi.plugins.http: ${msg}',
						hop_resp.status_code, 0)
				}
				.follow {
					loc := header_value_ci(hop_resp.headers, 'location')
					if loc == '' {
						// HTTP-8: 3xx without Location returns response as-is.
						emit(HttpStreamEvent{
							kind:        .headers
							stream_id:   stream_id
							status_code: hop_resp.status_code
							status_text: hop_resp.status_text
							headers:     hop_resp.headers
							raw_headers: hop_resp.raw_headers
							final_url:   current_url
						})
						emit(HttpStreamEvent{
							kind:        .done
							stream_id:   stream_id
							status_code: hop_resp.status_code
							status_text: hop_resp.status_text
							headers:     hop_resp.headers
							raw_headers: hop_resp.raw_headers
							final_url:   current_url
							total_bytes: st.total_read
						})
						return
					}
					if hop >= max_hops {
						msg := 'exceeded max_redirects (${max_hops})'
						emit(HttpStreamEvent{
							kind:        .error
							stream_id:   stream_id
							status_code: hop_resp.status_code
							message:     msg
							code:        'too_many_redirects'
							stage:       'redirect'
							url:         redact_url(current_url)
						})
						return make_http_error('redirect', current_url, 'vulpi.plugins.http: ${msg}',
							hop_resp.status_code, 0)
					}
					next_raw := resolve_redirect_url(current_url, loc) or {
						return make_http_error('redirect', current_url, err.msg(), hop_resp.status_code,
							err.code())
					}
					next_url := c.validate_url(next_raw) or {
						emit(HttpStreamEvent{
							kind:      .error
							stream_id: stream_id
							message:   redact_secrets(err.msg())
							code:      'ssrf_denied'
							stage:     'redirect'
							url:       redact_url(next_raw)
						})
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
								emit(HttpStreamEvent{
									kind:        .error
									stream_id:   stream_id
									status_code: hop_resp.status_code
									message:     msg
									code:        'redirect_denied'
									stage:       'redirect'
									url:         redact_url(next_url)
								})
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

		if !st.headers_emitted {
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
		emit(HttpStreamEvent{
			kind:        .done
			stream_id:   stream_id
			status_code: hop_resp.status_code
			status_text: hop_resp.status_text
			headers:     hop_resp.headers
			raw_headers: hop_resp.raw_headers
			final_url:   current_url
			total_bytes: st.total_read
		})
		return
	}
	return error('vulpi.plugins.http: exceeded max_redirects (${max_hops})')
}

// download streams an HTTP response directly to `rel_path` inside `target_fs`
// using an exclusive `0600` temporary file and atomic rename, or falls back to
// a bounded inline Base64 response (`<= 64 KiB`) when `target_fs` is `none`.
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
		return error('vulpi.plugins.http: inline download without target path cannot exceed ${inline_download_max_bytes} bytes')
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
	mut tok := &StreamToken{
		mu: sync.new_mutex()
	}

	for hop := 0; hop <= max_hops; hop++ {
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
		hop_resp := c.execute_single_hop(parsed, cur_method, '', cur_headers, cur_raw_headers,
			'', limit, deadline, has_deadline, connect_ms, idle_ms, max_hdrs, max_hdr_bytes,
			dl_raw_compressed, opts.proxy_url, eff_redir, mut tok,
			fn [limit, opts, expected_ptr] (sc int, _stxt string, hdrs map[string]string, _rhdrs [][2]string) ! {
				if sc < 200 || sc >= 300 {
					return error('vulpi.plugins.http: download returned status ${sc}')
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
			}, fn [is_disk, limit, on_progress, expected_ptr, mut st] (chunk []u8) ! {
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
				os.rm(tmp_path) or {}
			}
			return error('vulpi.plugins.http: download failed: ${redact_secrets(err.msg())}')
		}

		if st.tmp_open {
			st.tmp_file.flush()
			st.tmp_file.close()
		}
		if st.write_err != '' {
			if is_disk {
				os.rm(tmp_path) or {}
			}
			return error('vulpi.plugins.http: download disk write failed: ${st.write_err}')
		}

		if is_redirect_status(hop_resp.status_code) {
			if is_disk {
				os.rm(tmp_path) or {}
			}
			match eff_redir {
				.manual {
					return error('vulpi.plugins.http: unexpected redirect (${hop_resp.status_code}) during download')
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
			return error('vulpi.plugins.http: download returned status ${hop_resp.status_code}')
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
				path:         canon
				size:         st.written
				content_type: ct
				status_code:  hop_resp.status_code
				final_url:    current_url
			}
		}

		return DownloadResult{
			size:         st.written
			content_type: ct
			status_code:  hop_resp.status_code
			final_url:    current_url
			data_b64:     base64.encode(st.inline_buf)
		}
	}
	if is_disk {
		os.rm(tmp_path) or {}
	}
	return error('vulpi.plugins.http: exceeded max_redirects (${max_hops})')
}
