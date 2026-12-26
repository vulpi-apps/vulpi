// Module vulpi.plugins.http provides allowlisted HTTP access for Vulpi
// plugins. Naming: this directory is `vulpi/plugins/http/`, so following
// the sibling rule (`vulpi/plugins` is `vulpi.plugins`), the manifest
// name and import path are `vulpi.plugins.http`; the V module
// declaration is the last segment, `http`.
//
// Protocol support: `vulpi.plugins.http` speaks HTTP/1.1 and HTTP/2 (`h2`
// via TLS ALPN with automatic fallback to HTTP/1.1), connection pooling and
// stream multiplexing, `http://`, `https://`, and `socks5://` / `socks5h://`
// proxy tunnels. Set `http2: true` on `HttpClient` or `RequestOptions` to
// negotiate `h2` over TLS ALPN.
//
// A URL is fetched only when its scheme is `https` (plain `http` is
// allowed only for `localhost` and `127.0.0.1` unless `allow_plain_http`
// is set), its host matches an entry in the client allowlist (or
// `allow_public_hosts` is enabled, still blocking SSRF private/metadata
// addresses by default), and it carries no fragments or control characters
// (URL userinfo is rejected unless `allow_url_userinfo` is opted in).
//
// `max_bytes` is enforced during streaming/chunked reading at the socket
// layer before buffering an unbounded body into RAM.
module http

import encoding.base64
import net
import net.urllib
import strconv
import strings
import time
import x.secret

// default_max_bytes is the default response body size cap: 1 MiB.
pub const default_max_bytes = 1024 * 1024

// max_safe_alloc_bytes caps single-buffer allocations below 2 GiB (V-2).
pub const max_safe_alloc_bytes = u64(256 * 1024 * 1024)

// default_timeout_ms is the default request timeout: 30 seconds.
pub const default_timeout_ms = 30_000

// no_timeout_ms disables a timeout when passed as `timeout_ms`,
// `connect_timeout_ms`, `idle_timeout_ms`, or `total_timeout_ms`.
pub const no_timeout_ms = -1

// err_code_tls_truncated is the numeric error code returned when a close-delimited
// TLS body ends without a peer `close_notify` alert.
pub const err_code_tls_truncated = -29184

// HttpErrorKind classifies structured `HttpError` failures.
pub enum HttpErrorKind {
	unknown
	validate
	proxy
	connect
	tls
	tls_truncated
	send
	read
	redirect
	timeout
	cancelled
	http_status
	body_limit
}

// HttpError represents a structured HTTP client/transport failure with
// lifecycle `stage` (`validate`, `proxy`, `connect`, `tls`, `send`, `read`,
// `redirect`), origin-only sanitized `url` (scheme and host only), optional
// `sensitive_url` (full raw URL; never included in `msg()`), OS/transport
// error text, optional `status_code`, and optional non-2xx response context.
pub struct HttpError {
	Error
pub:
	stage            string
	kind             HttpErrorKind
	url              string
	sensitive_url    string
	os_error         string
	status_code      int
	code_num         int
	response_headers map[string]string
	response_body    string
}

// msg formats `[stage] <scheme://host>: <os_error>` using only the sanitized
// scheme and host (never leaking path secrets, query parameters, or credentials).
pub fn (e HttpError) msg() string {
	target := if e.url != '' { e.url } else { '<unknown>' }
	if e.status_code > 0 {
		return '[${e.stage}] ${target} (status ${e.status_code}): ${e.os_error}'
	}
	return '[${e.stage}] ${target}: ${e.os_error}'
}

// code returns the underlying numeric error code when present.
pub fn (e HttpError) code() int {
	return e.code_num
}

fn infer_http_error_kind(stage string, os_err string, code_num int) HttpErrorKind {
	if stage == 'read'
		&& (code_num == err_code_tls_truncated || os_err.contains('without close_notify')) {
		return .tls_truncated
	}
	if os_err.contains('cancelled') {
		return .cancelled
	}
	if code_num == -26624 || os_err.contains('timed out') {
		return .timeout
	}
	if os_err.contains('exceeds max_bytes') || os_err.contains('exceeded max_bytes')
		|| os_err.contains('exceeds limit') {
		return .body_limit
	}
	return match stage {
		'validate' { HttpErrorKind.validate }
		'proxy' { HttpErrorKind.proxy }
		'connect' { HttpErrorKind.connect }
		'tls' { HttpErrorKind.tls }
		'send' { HttpErrorKind.send }
		'read' { HttpErrorKind.read }
		'redirect' { HttpErrorKind.redirect }
		else { HttpErrorKind.unknown }
	}
}

fn make_http_error_kind(stage string, kind HttpErrorKind, raw_url string, os_err string, status_code int, code_num int) IError {
	resolved_kind := if kind == .unknown {
		infer_http_error_kind(stage, os_err, code_num)
	} else {
		kind
	}
	return IError(HttpError{
		stage:         stage
		kind:          resolved_kind
		url:           if raw_url != '' { sanitize_url_for_error(raw_url) } else { '' }
		sensitive_url: raw_url
		os_error:      redact_secrets(os_err)
		status_code:   status_code
		code_num:      code_num
	})
}

fn make_http_error(stage string, raw_url string, os_err string, status_code int, code_num int) IError {
	return make_http_error_kind(stage, .unknown, raw_url, os_err, status_code, code_num)
}

// HttpMethod enumerates supported HTTP methods for `HttpClient.request`.
pub enum HttpMethod {
	// get issues an HTTP GET request.
	get
	// post issues an HTTP POST request.
	post
	// put issues an HTTP PUT request.
	put
	// delete issues an HTTP DELETE request.
	delete
	// patch issues an HTTP PATCH request.
	patch
	// head issues an HTTP HEAD request.
	head
	// options issues an HTTP OPTIONS request.
	options
	// custom issues an arbitrary RFC 9110 token method from `RequestOptions.custom_method`.
	custom
}

// RedirectPolicy controls how HTTP 3xx responses are handled.
pub enum RedirectPolicy {
	// inherit delegates to `HttpClient.default_redirect_policy` (`.error` by default).
	inherit
	// error rejects any HTTP 3xx redirect response.
	error
	// manual returns the HTTP 3xx response directly to the caller.
	manual
	// follow validates each redirect target and follows up to `max_redirects`.
	follow
}

// CrossOriginBodyRedirectPolicy controls how 301/302/307/308 redirects with a
// request body targeting a different origin are handled (SEC-12).
pub enum CrossOriginBodyRedirectPolicy {
	// allow preserves existing behavior (resend body on 307/308 or non-POST 301/302).
	allow
	// strip_body_to_get converts the redirected request to GET with an empty body.
	strip_body_to_get
	// refuse denies cross-origin redirects carrying a request body with `redirect_denied`.
	refuse
}

// BodyKind selects the wire representation of a `RequestBody`.
pub enum BodyKind {
	// none uses the legacy `RequestOptions.body` string field.
	none
	// text sends a UTF-8 text payload.
	text
	// base64 decodes `text` as Base64 into raw request body bytes.
	base64
	// bytes sends `data` directly as raw request body bytes.
	bytes
	// multipart encodes `parts` as `multipart/form-data`.
	multipart
}

// MultipartPart represents one field or file upload in a multipart request.
pub struct MultipartPart {
pub:
	// name is the form field name.
	name string
	// filename is the optional upload filename.
	filename string
	// content_type is the optional part Content-Type header.
	content_type string
	// data holds the raw bytes of the part.
	data []u8
}

// RequestBody represents structured v2 request body payloads (Text, Base64,
// raw bytes, or multipart form data).
pub struct RequestBody {
pub:
	// kind chooses which payload field is encoded.
	kind BodyKind = .none
	// text holds UTF-8 or Base64 string payloads.
	text string
	// data holds raw binary payloads.
	data []u8
	// parts holds multipart form parts when `kind == .multipart`.
	parts []MultipartPart
	// boundary optionally overrides the generated multipart boundary.
	boundary string
}

// RequestOptions configures a single HTTP request passed to `HttpClient.request`.
pub struct RequestOptions {
pub:
	// method selects the HTTP verb (default `.get`).
	method HttpMethod = .get
	// custom_method specifies an arbitrary RFC 9110 token method (for example
	// `PROPFIND`, `MKCOL`, `PURGE`), used when `custom_method != ''` or `method == .custom`.
	custom_method string
	// url is the target URL, validated against the client allowlist.
	url string
	// headers holds optional custom request headers.
	headers map[string]string
	// raw_headers holds ordered `(name, value)` request header pairs,
	// preserving repeated header names across the wire.
	raw_headers [][2]string
	// body holds the optional request body (used by POST/PUT/PATCH/DELETE).
	body string
	// body_v2 provides structured Text/Base64/Bytes/Multipart payloads.
	body_v2 RequestBody
	// redirect_policy controls redirect handling (`.inherit` uses `HttpClient.default_redirect_policy`).
	redirect_policy RedirectPolicy = .inherit
	// cross_origin_body_redirect_policy optionally overrides `HttpClient.cross_origin_body_redirect_policy`.
	cross_origin_body_redirect_policy ?CrossOriginBodyRedirectPolicy
	// no_cross_origin_body_redirect is an opt-in shorthand for `.refuse` on
	// cross-origin 301/302/307/308 redirects carrying a body.
	no_cross_origin_body_redirect bool
	// max_redirects caps redirect hops when `redirect_policy == .follow`.
	max_redirects int = 10
	// timeout_ms overrides the client whole-request deadline in milliseconds
	// when positive (`no_timeout_ms` / `< 0` disables the timeout).
	timeout_ms int
	// total_timeout_ms overrides the whole-request deadline in milliseconds
	// (`no_timeout_ms` / `< 0` disables the total timeout).
	total_timeout_ms int
	// idle_timeout_ms caps silence between consecutive read chunks in
	// milliseconds (`no_timeout_ms` / `< 0` disables idle timeout).
	idle_timeout_ms int
	// connect_timeout_ms overrides the TCP+TLS connect deadline in milliseconds
	// when positive (`no_timeout_ms` / `< 0` disables the connect timeout).
	connect_timeout_ms int
	// max_bytes overrides the client response body cap when positive.
	max_bytes int
	// raw_compressed disables transparent gzip/deflate decompression and
	// preserves `Content-Encoding` and raw wire bytes verbatim.
	raw_compressed bool
	// max_response_headers overrides `HttpClient.max_response_headers` when positive.
	max_response_headers int
	// max_header_bytes overrides `HttpClient.max_header_bytes` when positive.
	max_header_bytes int
	// proxy_url optionally overrides `HttpClient.proxy_url` for this request.
	proxy_url string
	// http2 enables HTTP/2 (`h2`) ALPN negotiation and stream multiplexing
	// over TLS with automatic fallback to HTTP/1.1 when unsupported.
	http2 bool
	// cancel_token optionally binds a caller-owned `StreamToken` so in-flight
	// `request` or `stream` operations can be cancelled before or during I/O.
	cancel_token &StreamToken = unsafe { nil }
	// allow_unclean_tls_eof opts out of failing closed when a close-delimited
	// TLS response closes without a peer `close_notify` alert. Responses that
	// rely on this opt-out are marked `unverified_tls_eof: true`.
	allow_unclean_tls_eof bool
}

// HttpResponse holds the status, headers, and body returned by `request`.
pub struct HttpResponse {
pub:
	// status_code is the HTTP response status code.
	status_code int
	// status_text is the HTTP reason phrase returned on the status line.
	status_text string
	// headers holds lowercased response header key/value pairs.
	headers map[string]string
	// raw_headers preserves ordered `(lowercased_name, value)` pairs including
	// repeated headers such as multiple `Set-Cookie` entries.
	raw_headers [][2]string
	// body holds the response body bytes as a string.
	body string
	// final_url records the effective URL after any validated redirects.
	final_url string
	// unverified_tls_eof is true when `allow_unclean_tls_eof` accepted a
	// close-delimited TLS body that ended without a peer `close_notify` alert.
	unverified_tls_eof bool
}

// ResolveHostFn resolves `host` into literal IP strings for SSRF inspection.
pub type ResolveHostFn = fn (host string) ![]string

// FetchFn fetches `url` and returns its response body. Tests inject a
// fake FetchFn so they never touch the network.
pub type FetchFn = fn (url string) !string

// RequestFn executes a validated `RequestOptions` bounded by `limit` bytes.
// Tests can inject a fake RequestFn to verify methods, headers, and timeouts.
pub type RequestFn = fn (opts RequestOptions, limit int) !HttpResponse

// default_fetch is the legacy single-URL GET helper retained for struct
// defaults; `get` routes through `default_request` (streaming cap)
// whenever `fetch` has not been overridden by a caller.
fn default_fetch(url string) !string {
	resp := default_request(RequestOptions{
		method:     .get
		url:        url
		timeout_ms: default_timeout_ms
		max_bytes:  default_max_bytes
	}, default_max_bytes)!
	return resp.body
}

// parse_method parses a standard HTTP method string (case-insensitive).
// For arbitrary RFC 9110 extension tokens, use `parse_method_token`.
pub fn parse_method(name string) !HttpMethod {
	return match name.trim_space().to_upper() {
		'GET' { HttpMethod.get }
		'POST' { HttpMethod.post }
		'PUT' { HttpMethod.put }
		'DELETE' { HttpMethod.delete }
		'PATCH' { HttpMethod.patch }
		'HEAD' { HttpMethod.head }
		'OPTIONS' { HttpMethod.options }
		else { error('vulpi.plugins.http: unsupported HTTP method "${name}"') }
	}
}

// parse_method_token parses any valid RFC 9110 token method, returning
// `(HttpMethod, wire_method_name)`.
pub fn parse_method_token(name string) !(HttpMethod, string) {
	trimmed := name.trim_space()
	if !is_valid_http_token(trimmed) {
		return error('vulpi.plugins.http: invalid HTTP method token "${name}"')
	}
	upper := trimmed.to_upper()
	match upper {
		'GET' { return HttpMethod.get, 'GET' }
		'POST' { return HttpMethod.post, 'POST' }
		'PUT' { return HttpMethod.put, 'PUT' }
		'DELETE' { return HttpMethod.delete, 'DELETE' }
		'PATCH' { return HttpMethod.patch, 'PATCH' }
		'HEAD' { return HttpMethod.head, 'HEAD' }
		'OPTIONS' { return HttpMethod.options, 'OPTIONS' }
		else { return HttpMethod.custom, trimmed }
	}
}

fn resolve_effective_method(opts RequestOptions) !(HttpMethod, string) {
	cm := opts.custom_method.trim_space()
	if cm != '' {
		return parse_method_token(cm)
	}
	if opts.method == .custom {
		return error('vulpi.plugins.http: custom_method must not be empty when method is .custom')
	}
	return opts.method, method_to_wire(opts.method)
}

// default_resolve_host resolves `host` via the OS resolver for SSRF validation.
fn default_resolve_host(host string) ![]string {
	clean := host.trim_space().trim('[]')
	if clean == '' {
		return error('vulpi.plugins.http: empty host')
	}
	addrs := net.resolve_ipaddrs('${clean}:80', .unspec, .tcp)!
	mut out := []string{cap: addrs.len}
	for a in addrs {
		s := a.str()
		if s.starts_with('[') {
			if end := s.index(']') {
				out << s[1..end]
				continue
			}
		}
		if colon := s.last_index(':') {
			out << s[..colon]
		} else {
			out << s
		}
	}
	return out
}

// default_request executes `opts` through the pure-V HTTP/1.1 transport with
// redirects disabled, timeouts applied, custom headers validated, and `limit`
// enforced mid-stream.
fn default_request(opts RequestOptions, limit int) !HttpResponse {
	client := HttpClient{
		allow_public_hosts:    true
		allow_private_network: true
		allow_plain_http:      true
	}
	return client.transport_request(opts, limit)
}

// HttpClient is an allowlisted HTTP client. The zero value denies
// every URL, because its allowlist is empty.
pub struct HttpClient {
pub:
	// allowed_hosts holds the exact host names that may be fetched,
	// matched case-insensitively with no wildcards. An empty list
	// denies every URL unless `allow_public_hosts` is enabled.
	allowed_hosts []string
	// allow_public_hosts permits public non-private HTTPS destinations when
	// `allowed_hosts` is empty, while still blocking SSRF targets by default.
	allow_public_hosts bool
	// allow_private_network disables deny-by-default SSRF blocking of
	// RFC1918/loopback/link-local/metadata IP ranges and private DNS results.
	allow_private_network bool
	// allow_plain_http permits non-localhost `http://` destinations when opted in.
	allow_plain_http bool
	// allow_url_userinfo permits `user:pass@host` URLs when opted in, stripping
	// credentials from the wire URL and sending `Authorization: Basic ...`.
	allow_url_userinfo bool
	// strip_url_fragment strips `#fragment` suffixes instead of rejecting them.
	strip_url_fragment bool
	// use_system_proxy enables `HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY`/`NO_PROXY`
	// and OS proxy lookup when opted in.
	use_system_proxy bool
	// proxy_url optionally configures an explicit HTTP/HTTPS/SOCKS5 proxy URL.
	proxy_url string
	// no_proxy optionally configures comma-separated proxy bypass patterns.
	no_proxy string
	// allow_private_proxy permits proxies hosted on private/loopback addresses.
	allow_private_proxy bool
	// connect_timeout_ms caps TCP + TLS connect/handshake time in milliseconds
	// (`no_timeout_ms` / `< 0` disables connect timeout).
	connect_timeout_ms int = 10_000
	// request_timeout_ms caps total request wall-clock time in milliseconds
	// (`no_timeout_ms` / `< 0` disables request timeout).
	request_timeout_ms int = default_timeout_ms
	// total_timeout_ms overrides the total request timeout in milliseconds when
	// non-zero (`no_timeout_ms` / `< 0` disables total timeout).
	total_timeout_ms int
	// idle_timeout_ms caps silence between response read chunks in milliseconds
	// (`no_timeout_ms` / `< 0` disables idle timeout).
	idle_timeout_ms int
	// pool_idle_timeout_ms sets the idle TTL for pooled connections in milliseconds.
	pool_idle_timeout_ms int = 90_000
	// tcp_keepalive_idle_s sets TCP keepalive idle probe delay in seconds (0 disables).
	tcp_keepalive_idle_s int = 15
	// tcp_keepalive_interval_s sets TCP keepalive probe interval in seconds.
	tcp_keepalive_interval_s int = 5
	// tcp_keepalive_count sets TCP keepalive unacknowledged probe count.
	tcp_keepalive_count int = 3
	// tcp_user_timeout_ms sets Linux `TCP_USER_TIMEOUT` in milliseconds (0 disables).
	tcp_user_timeout_ms int = 30_000
	// default_redirect_policy configures the default redirect handling policy.
	default_redirect_policy RedirectPolicy = .error
	// cross_origin_body_redirect_policy configures cross-origin body redirect handling.
	cross_origin_body_redirect_policy CrossOriginBodyRedirectPolicy = .allow
	// no_cross_origin_body_redirect is an opt-in shorthand for `.refuse`.
	no_cross_origin_body_redirect bool
	// max_redirects caps redirect hops when following redirects.
	max_redirects int = 10
	// max_response_headers caps the maximum number of parsed response headers.
	max_response_headers int = 512
	// max_header_bytes caps the total response header block size in bytes.
	max_header_bytes int = 64 * 1024
	// auto_decompress transparently decodes gzip/deflate response bodies and
	// strips `content-encoding` / stale `content-length` headers (default true).
	auto_decompress bool = true
	// disable_keep_alive disables persistent HTTP/1.1 connection pooling.
	disable_keep_alive bool
	// insecure_skip_tls_verify disables TLS certificate verification (tests only).
	insecure_skip_tls_verify bool
	// allow_unclean_tls_eof opts out of failing closed on close-delimited TLS
	// responses terminated without `close_notify` (marks response unverified).
	allow_unclean_tls_eof bool
	// http2 enables HTTP/2 (`h2`) ALPN negotiation and stream multiplexing
	// over TLS with automatic fallback to HTTP/1.1 when unsupported.
	http2 bool
	// max_bytes caps the response body size in bytes. A value at or
	// below zero uses `default_max_bytes`.
	max_bytes int = default_max_bytes
	// timeout_ms caps request read/write duration in milliseconds.
	// A value of zero uses `default_timeout_ms`; `no_timeout_ms` (`< 0`) disables timeout.
	timeout_ms int = default_timeout_ms
	// fetch performs GET when overridden by tests.
	fetch FetchFn = default_fetch
	// request_fn performs general HTTP requests when overridden by tests.
	request_fn RequestFn = default_request
	// resolve_host resolves hostnames to IP literals for DNS-rebinding checks.
	resolve_host ResolveHostFn = default_resolve_host
}

// new_client returns an HttpClient that may fetch `allowed_hosts` with
// the default size cap, default timeout, and the real `net.http` engine.
pub fn new_client(allowed_hosts []string) HttpClient {
	return HttpClient{
		allowed_hosts: allowed_hosts
	}
}

// allows_host reports whether `host` exactly matches an allowlist
// entry, case-insensitively and with no wildcards. The port, when
// present, is not part of the match.
pub fn (c HttpClient) allows_host(host string) bool {
	name := host_name(host).to_lower()
	if name == '' {
		return false
	}
	for allowed in c.allowed_hosts {
		a := allowed.trim_space().to_lower()
		if a == name {
			return true
		}
		if a.contains(':') && !a.starts_with('[') && '[${a}]' == name {
			return true
		}
	}
	return false
}

// validate_url checks `url` against scheme, credential, fragment,
// control-character, SSRF private-network, and host-allowlist rules,
// returning the normalized URL (with `#fragment` stripped if `strip_url_fragment`
// is enabled and userinfo stripped when `allow_url_userinfo` is enabled).
pub fn (c HttpClient) validate_url(url string) !string {
	clean_url, _ := c.validate_url_with_userinfo(url)!
	return clean_url
}

fn (c HttpClient) validate_url_with_userinfo(url string) !(string, string) {
	parsed := parse_http_url_with_options(url, c.strip_url_fragment, c.allow_url_userinfo) or {
		return make_http_error('validate', url, err.msg(), 0, err.code())
	}
	host_for_match := parsed.bracketed_host
	host_bare := parsed.host.to_lower()
	is_local := host_bare == 'localhost' || host_bare == '127.0.0.1' || host_bare == '::1'
	if parsed.scheme == 'http' {
		if !is_local && !c.allow_plain_http {
			return make_http_error('validate', parsed.raw_url, 'vulpi.plugins.http: plain http denied for non-localhost host "${host_for_match}"',
				0, 0)
		}
	}
	explicit_allowed := c.allows_host(host_for_match)
	if !c.allow_public_hosts && !explicit_allowed {
		return make_http_error('validate', parsed.raw_url, 'vulpi.plugins.http: host not allowed: "${host_for_match}"',
			0, 0)
	}
	c.validate_ssrf_host(host_for_match, explicit_allowed) or {
		return make_http_error('validate', parsed.raw_url, err.msg(), 0, err.code())
	}
	return parsed.raw_url, secret.reveal(parsed.basic_auth)
}

// validate_ssrf_host rejects private/loopback/link-local/metadata IP literals
// and DNS-rebound targets unless explicitly permitted.
fn (c HttpClient) validate_ssrf_host(host string, explicit_allowed bool) ! {
	if c.allow_private_network {
		return
	}
	lower := host.to_lower().trim('[]')
	if is_forbidden_metadata_hostname(lower) {
		return error('vulpi.plugins.http: ssrf metadata/internal host denied: "${host}"')
	}
	if lower == 'localhost' || lower == '127.0.0.1' || lower == '::1' {
		if !explicit_allowed {
			return error('vulpi.plugins.http: ssrf loopback host denied: "${host}"')
		}
	} else if is_private_or_reserved_ip(lower) {
		return error('vulpi.plugins.http: ssrf private or reserved ip denied: "${host}"')
	}
	// Run DNS resolution check when custom resolver is injected OR when using real transport
	// (avoiding network DNS lookups in offline fake-fetch unit tests on non-IP hosts).
	is_custom_resolver := voidptr(c.resolve_host) != voidptr(default_resolve_host)
	using_real_transport := voidptr(c.fetch) == voidptr(default_fetch)
		&& voidptr(c.request_fn) == voidptr(default_request)
	if (is_custom_resolver || using_real_transport) && lower != 'localhost' && lower != '127.0.0.1'
		&& !is_numeric_ip_literal(lower) {
		resolved_ips := c.resolve_host(host) or {
			if is_custom_resolver {
				return error('vulpi.plugins.http: dns resolution failed for "${host}": ${err.msg()}')
			}
			// Let real transport fail normally if OS resolver returns offline error,
			// unless an IP was actually returned.
			return
		}
		for ip in resolved_ips {
			if is_private_or_reserved_ip(ip) {
				return error('vulpi.plugins.http: ssrf dns-rebinding denied: "${host}" resolved to private ip "${ip}"')
			}
		}
	}
}

// validate_headers checks every custom header name and value against
// CRLF/NUL injection and invalid token characters.
pub fn validate_headers(headers map[string]string) ! {
	for k, v in headers {
		validate_header_pair(k, v)!
	}
}

// validate_raw_headers checks every ordered `(name, value)` header pair against
// CRLF/NUL injection and invalid token characters.
pub fn validate_raw_headers(headers [][2]string) ! {
	for pair in headers {
		validate_header_pair(pair[0], pair[1])!
	}
}

// is_valid_http_token reports whether `s` is a non-empty RFC 9110 §5.6.2 token:
// `tchar = "!" / "#" / "$" / "%" / "&" / "'" / "*" / "+" / "-" / "." / "^" / "_" / "`" / "|" / "~" / DIGIT / ALPHA`.
@[noalloc]
pub fn is_valid_http_token(s string) bool {
	if s.len == 0 {
		return false
	}
	for ch in s {
		is_alpha := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
		is_digit := ch >= `0` && ch <= `9`
		if is_alpha || is_digit {
			continue
		}
		match ch {
			`!`, `#`, `$`, `%`, `&`, `'`, `*`, `+`, `-`, `.`, `^`, `_`, 0x60, `|`, `~` {
				continue
			}
			else {
				return false
			}
		}
	}
	return true
}

fn validate_header_pair(k string, v string) ! {
	if !is_valid_http_token(k) {
		return error('vulpi.plugins.http: invalid header name "${k}"')
	}
	for ch in v {
		if ch == `\r` || ch == `\n` || ch == 0 {
			return error('vulpi.plugins.http: header value contains forbidden control character for "${k}"')
		}
	}
}

// effective_limit resolves the active body size cap in bytes (clamped to `max_safe_alloc_bytes`).
fn (c HttpClient) effective_limit(override int) int {
	raw := if override > 0 {
		override
	} else if c.max_bytes > 0 {
		c.max_bytes
	} else {
		default_max_bytes
	}
	if u64(raw) > max_safe_alloc_bytes {
		return int(max_safe_alloc_bytes)
	}
	return raw
}

// effective_timeout resolves the active request timeout in milliseconds.
// Negative values (`no_timeout_ms`) disable the timeout; 0 falls back to client/default.
fn (c HttpClient) effective_timeout(override int) int {
	if override < 0 {
		return no_timeout_ms
	}
	if override > 0 {
		return override
	}
	if c.total_timeout_ms < 0 || c.timeout_ms < 0 || c.request_timeout_ms < 0 {
		return no_timeout_ms
	}
	if c.total_timeout_ms > 0 {
		return c.total_timeout_ms
	}
	if c.request_timeout_ms > 0 && c.request_timeout_ms != default_timeout_ms
		&& c.timeout_ms == default_timeout_ms {
		return c.request_timeout_ms
	}
	if c.timeout_ms > 0 {
		return c.timeout_ms
	}
	return default_timeout_ms
}

fn (c HttpClient) effective_total_timeout_ms(opts RequestOptions) int {
	if opts.total_timeout_ms < 0 || opts.timeout_ms < 0 {
		return no_timeout_ms
	}
	if opts.total_timeout_ms > 0 {
		return opts.total_timeout_ms
	}
	return c.effective_timeout(opts.timeout_ms)
}

fn (c HttpClient) effective_connect_timeout_ms(override int) int {
	if override < 0 {
		return no_timeout_ms
	}
	if override > 0 {
		return override
	}
	if c.connect_timeout_ms < 0 {
		return no_timeout_ms
	}
	if c.connect_timeout_ms > 0 {
		return c.connect_timeout_ms
	}
	return default_connect_timeout_ms
}

fn (c HttpClient) effective_idle_timeout_ms(override int) int {
	if override < 0 {
		return no_timeout_ms
	}
	if override > 0 {
		return override
	}
	if c.idle_timeout_ms < 0 {
		return no_timeout_ms
	}
	if c.idle_timeout_ms > 0 {
		return c.idle_timeout_ms
	}
	return 0
}

fn (c HttpClient) effective_cross_origin_body_redirect_policy(opts RequestOptions) CrossOriginBodyRedirectPolicy {
	if opts.no_cross_origin_body_redirect {
		return .refuse
	}
	if p := opts.cross_origin_body_redirect_policy {
		return p
	}
	if c.no_cross_origin_body_redirect {
		return .refuse
	}
	return c.cross_origin_body_redirect_policy
}

// effective_redirect_policy resolves the effective redirect policy for a request.
fn (c HttpClient) effective_redirect_policy(override RedirectPolicy) RedirectPolicy {
	if override != .inherit {
		return override
	}
	if c.default_redirect_policy != .inherit {
		return c.default_redirect_policy
	}
	return .error
}

// get fetches `url` and returns its response body as a string, enforcing
// `max_bytes` during streaming/chunked reading when using the default
// transport.
pub fn (c HttpClient) get(url string) !string {
	trimmed := c.validate_url(url)!
	limit := c.effective_limit(0)
	if voidptr(c.fetch) != voidptr(default_fetch) {
		body := c.fetch(trimmed)!
		if body.len > limit {
			return error('vulpi.plugins.http: response body of ${body.len} bytes exceeds max_bytes ${limit}')
		}
		return body
	}
	resp := c.request(RequestOptions{
		method:     .get
		url:        trimmed
		timeout_ms: c.effective_timeout(0)
		max_bytes:  limit
	})!
	return resp.body
}

// request executes an allowlisted HTTP request supporting GET, POST, PUT,
// DELETE, PATCH, and HEAD with custom headers, timeouts, and streaming
// body size enforcement.
pub fn (c HttpClient) request(opts RequestOptions) !HttpResponse {
	return c.request_v2(opts)
}

// request_v2 executes an HTTP request with structured body encoding
// (`Text`, `Base64`, `Bytes`, `Multipart`), configurable redirect validation,
// SSRF protection, and secret redaction.
pub fn (c HttpClient) request_v2(opts RequestOptions) !HttpResponse {
	limit := c.effective_limit(opts.max_bytes)
	if voidptr(c.request_fn) == voidptr(default_request) {
		return c.transport_request(opts, limit)
	}
	mut current_url, basic_auth := c.validate_url_with_userinfo(opts.url)!
	validate_headers(opts.headers) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	validate_raw_headers(opts.raw_headers) or {
		return make_http_error('validate', current_url, err.msg(), 0, err.code())
	}
	timeout_ms := c.effective_total_timeout_ms(opts)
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
		10
	}
	eff_redir := c.effective_redirect_policy(opts.redirect_policy)
	cross_body_pol := c.effective_cross_origin_body_redirect_policy(opts)
	for hop := 0; hop <= max_hops; hop++ {
		resolved := RequestOptions{
			method:                            cur_method
			custom_method:                     if cur_method == .custom {
				cur_custom_method
			} else {
				''
			}
			url:                               current_url
			headers:                           cur_headers.clone()
			raw_headers:                       cur_raw_headers.clone()
			body:                              cur_body
			redirect_policy:                   eff_redir
			cross_origin_body_redirect_policy: cross_body_pol
			max_redirects:                     max_hops
			timeout_ms:                        timeout_ms
			total_timeout_ms:                  opts.total_timeout_ms
			idle_timeout_ms:                   opts.idle_timeout_ms
			connect_timeout_ms:                opts.connect_timeout_ms
			max_bytes:                         limit
			raw_compressed:                    opts.raw_compressed
			max_response_headers:              opts.max_response_headers
			max_header_bytes:                  opts.max_header_bytes
			proxy_url:                         opts.proxy_url
			http2:                             opts.http2
		}
		resp := c.request_fn(resolved, limit)!
		if resp.body.len > limit {
			return make_http_error('read', current_url, 'vulpi.plugins.http: response body of ${resp.body.len} bytes exceeds max_bytes ${limit}',
				resp.status_code, 0)
		}
		if is_redirect_status(resp.status_code) {
			match eff_redir {
				.manual {
					return HttpResponse{
						status_code: resp.status_code
						status_text: resp.status_text
						headers:     resp.headers
						raw_headers: resp.raw_headers
						body:        resp.body
						final_url:   current_url
					}
				}
				.error, .inherit {
					return make_http_error('redirect', current_url, 'vulpi.plugins.http: redirect denied (${resp.status_code}) from "${sanitize_url_for_error(current_url)}"',
						resp.status_code, 0)
				}
				.follow {
					loc := header_value_ci(resp.headers, 'location')
					if loc == '' {
						// HTTP-8: 3xx without Location returns response as-is.
						return HttpResponse{
							status_code: resp.status_code
							status_text: resp.status_text
							headers:     resp.headers
							raw_headers: resp.raw_headers
							body:        resp.body
							final_url:   current_url
						}
					}
					if hop >= max_hops {
						return make_http_error('redirect', current_url, 'vulpi.plugins.http: exceeded max_redirects (${max_hops})',
							resp.status_code, 0)
					}
					next_raw := resolve_redirect_url(current_url, loc) or {
						return make_http_error('redirect', current_url, err.msg(), resp.status_code,
							err.code())
					}
					next_url := c.validate_url(next_raw)!
					cross_origin := !same_origin(current_url, next_url)
					if cross_origin {
						strip_sensitive_cross_origin_headers(mut cur_headers)
						strip_sensitive_cross_origin_raw_headers(mut cur_raw_headers)
					}
					if cross_origin && cur_body.len > 0
						&& (resp.status_code in [307, 308] || cur_method in [.put, .patch, .delete]) {
						match cross_body_pol {
							.refuse {
								return make_http_error('redirect', next_url, 'redirect_denied: cross-origin redirect with body refused (${resp.status_code})',
									resp.status_code, 0)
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
					if resp.status_code == 303 {
						if cur_method != .head {
							cur_method = .get
							cur_custom_method = 'GET'
						}
						cur_body = ''
						strip_body_headers(mut cur_headers, mut cur_raw_headers)
					} else if (resp.status_code == 301 || resp.status_code == 302)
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
			status_code: resp.status_code
			status_text: resp.status_text
			headers:     resp.headers
			raw_headers: resp.raw_headers
			body:        resp.body
			final_url:   current_url
		}
	}
	return make_http_error('redirect', current_url, 'vulpi.plugins.http: exceeded max_redirects (${max_hops})',
		0, 0)
}

// sanitize_url_for_error strips credentials, path, query string, and fragment,
// returning only `scheme://host[:port]` so error messages, stream error events,
// and logs never leak signed-URL query credentials or webhook path secrets.
pub fn sanitize_url_for_error(raw_url string) string {
	trimmed := raw_url.trim_space()
	if trimmed == '' {
		return ''
	}
	mut clean := strings.new_builder(trimmed.len)
	for ch in trimmed {
		if ch >= 0x20 && ch != 0x7f {
			clean.write_u8(ch)
		}
	}
	s := clean.str()
	if sep := s.index('://') {
		scheme := s[..sep].to_lower()
		rest := s[sep + 3..]
		mut auth_end := rest.len
		for i, ch in rest {
			if ch == `/` || ch == `?` || ch == `#` {
				auth_end = i
				break
			}
		}
		mut authority := rest[..auth_end]
		if at := authority.last_index('@') {
			authority = authority[at + 1..]
		}
		if authority == '' {
			return if scheme != '' { '${scheme}://<unknown>' } else { '<redacted-url>' }
		}
		return if scheme != '' { '${scheme}://${authority}' } else { authority }
	}
	// No scheme present: strip any userinfo, path, query, or fragment.
	mut end := s.len
	for i, ch in s {
		if ch == `/` || ch == `?` || ch == `#` {
			end = i
			break
		}
	}
	mut host_part := s[..end]
	if at := host_part.last_index('@') {
		host_part = host_part[at + 1..]
	}
	if host_part == '' {
		return '<redacted-url>'
	}
	return host_part
}

// redact_url removes embedded credentials and fragments and redacts every query
// parameter value with `[REDACTED]`.
pub fn redact_url(raw_url string) string {
	mut trimmed := raw_url.trim_space()
	if hash_idx := trimmed.index('#') {
		trimmed = trimmed[..hash_idx]
	}
	parsed := urllib.parse(trimmed) or {
		mut cleaned := trimmed
		if sep := cleaned.index('://') {
			rest := cleaned[sep + 3..]
			mut auth_end := rest.len
			for i, ch in rest {
				if ch == `/` || ch == `?` || ch == `#` {
					auth_end = i
					break
				}
			}
			auth := rest[..auth_end]
			if at := auth.last_index('@') {
				cleaned = cleaned[..sep + 3] + '[REDACTED]@' + rest[at + 1..]
			}
		}
		if q_idx := cleaned.index('?') {
			return cleaned[..q_idx] + '?' + redact_query_string(cleaned[q_idx + 1..])
		}
		return redact_secrets(cleaned)
	}
	mut out := if parsed.scheme != '' { '${parsed.scheme}://' } else { '' }
	if parsed.host != '' {
		out += parsed.host
	}
	out += parsed.path
	if parsed.raw_query != '' {
		out += '?' + redact_query_string(parsed.raw_query)
	}
	return out
}

fn redact_query_string(raw_query string) string {
	if raw_query == '' {
		return ''
	}
	mut qparts := []string{}
	for pair in raw_query.split('&') {
		if eq := pair.index('=') {
			key := pair[..eq]
			qparts << '${key}=[REDACTED]'
		} else if pair != '' {
			qparts << '[REDACTED]'
		}
	}
	return qparts.join('&')
}

// redact_headers returns a copy of `headers` with sensitive credential headers
// (`Authorization`, `Proxy-Authorization`, `Cookie`, `Set-Cookie`, `X-Api-Key`) redacted.
pub fn redact_headers(headers map[string]string) map[string]string {
	mut out := map[string]string{}
	for k, v in headers {
		if is_sensitive_header(k) {
			out[k] = '[REDACTED]'
		} else {
			out[k] = v
		}
	}
	return out
}

// redact_secrets redacts embedded URL credentials/query values, bearer tokens,
// cloud signed-URL signatures (AWS/GCP/Azure SAS), and key=value credentials
// from free-form text/error strings.
pub fn redact_secrets(text string) string {
	mut out := redact_embedded_urls(text)
	for key in ['x-amz-signature', 'x-amz-credential', 'x-amz-security-token', 'x-goog-signature',
		'x-goog-credential', 'access_token', 'refresh_token', 'client_secret', 'api_key', 'apikey',
		'password', 'secret', 'signature', 'credential', 'token', 'auth', 'sig', 'skoid', 'sktid',
		'skt', 'ske', 'sks', 'skv'] {
		out = redact_kv_pattern(out, '${key}=')
	}
	for prefix in ['Bearer ', 'bearer '] {
		out = redact_bearer_prefix(out, prefix)
	}
	return out
}

fn redact_embedded_urls(src string) string {
	mut out := strings.new_builder(src.len)
	mut pos := 0
	for pos < src.len {
		idx := src.index_after('://', pos) or {
			out.write_string(src[pos..])
			break
		}
		// Walk backward to find the start of the scheme.
		mut start := idx
		for start > pos {
			ch := src[start - 1]
			is_scheme_ch := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
				|| (ch >= `0` && ch <= `9`) || ch == `+` || ch == `-` || ch == `.`
			if !is_scheme_ch {
				break
			}
			start--
		}
		// Walk forward to find the end of the URL token.
		mut end := idx + 3
		for end < src.len {
			ch := src[end]
			if ch == ` ` || ch == `\t` || ch == `\r` || ch == `\n` || ch == `"` || ch == `'`
				|| ch == `)` || ch == `>` || ch == `,` {
				break
			}
			end++
		}
		out.write_string(src[pos..start])
		token := src[start..end]
		if token.contains('?') || token.contains('@') || token.contains('#') {
			out.write_string(sanitize_url_for_error(token))
		} else {
			out.write_string(token)
		}
		pos = end
	}
	return out.str()
}

// is_private_or_reserved_ip reports whether `raw_ip` denotes a loopback,
// RFC1918 private, link-local, CGNAT, metadata, unspecified, multicast, or
// obfuscated IP address.
pub fn is_private_or_reserved_ip(raw_ip string) bool {
	mut clean := raw_ip.trim_space().trim('[]').to_lower()
	if pct := clean.index('%') {
		clean = clean[..pct]
	}
	if clean == '' {
		return true
	}
	// Handle IPv6 first.
	if clean.contains(':') {
		b := parse_ipv6_bytes(clean) or { return true }
		mut prefix10_zero := true
		for i in 0 .. 10 {
			if b[i] != 0 {
				prefix10_zero = false
				break
			}
		}
		// ::/128 (unspecified) and ::1/128 (loopback) and ::/96 (IPv4-compatible)
		if prefix10_zero && b[10] == 0 && b[11] == 0 {
			mut p12_14_zero := b[12] == 0 && b[13] == 0 && b[14] == 0
			if p12_14_zero && (b[15] == 0 || b[15] == 1) {
				return true
			}
			return is_private_v4_octets(b[12], b[13], b[14], b[15])
		}
		// ::ffff:0:0/96 (IPv4-mapped IPv6)
		if prefix10_zero && b[10] == 0xff && b[11] == 0xff {
			return is_private_v4_octets(b[12], b[13], b[14], b[15])
		}
		// fc00::/7 (Unique Local Addresses)
		if (b[0] & 0xfe) == 0xfc {
			return true
		}
		// fe80::/10 (Link-Local Unicast)
		if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 {
			return true
		}
		// ff00::/8 (Multicast)
		if b[0] == 0xff {
			return true
		}
		return false
	}
	if clean.starts_with('0x') || is_all_digits(clean) {
		return true
	}
	if clean.contains('.') {
		return is_private_or_reserved_ipv4(clean)
	}
	return false
}

fn is_numeric_ip_literal(lower string) bool {
	if lower.contains(':') || lower.starts_with('0x') || is_all_digits(lower) {
		return true
	}
	segs := lower.split('.')
	if segs.len >= 2 && segs.len <= 4 {
		mut all_num := true
		for s in segs {
			if s == '' || !is_ip_part_numeric(s) {
				all_num = false
				break
			}
		}
		return all_num
	}
	return false
}

fn is_ip_part_numeric(s string) bool {
	if s.starts_with('0x') {
		return s.len > 2
	}
	return is_all_digits(s)
}

fn is_all_digits(s string) bool {
	if s.len == 0 {
		return false
	}
	for ch in s {
		if ch < `0` || ch > `9` {
			return false
		}
	}
	return true
}

fn is_private_or_reserved_ipv4(ip string) bool {
	parts := ip.split('.')
	if parts.len != 4 {
		// Reject shorthand dotted forms like `127.1` or `0177.0.0.1` as unsafe literals
		return is_numeric_ip_literal(ip)
	}
	mut oct := [4]u8{}
	for i, p in parts {
		if p.len == 0 || !is_all_digits(p) {
			return true
		}
		if p.len > 1 && p.starts_with('0') {
			// Octal IPv4 obfuscation like 0177.0.0.1
			return true
		}
		v := p.int()
		if v < 0 || v > 255 {
			return true
		}
		oct[i] = u8(v)
	}
	return is_private_v4_octets(oct[0], oct[1], oct[2], oct[3])
}

fn is_private_v4_octets(a u8, b u8, c u8, _d u8) bool {
	if a == 0 || a == 10 || a == 127 || a >= 224 {
		return true
	}
	if a == 100 && b >= 64 && b <= 127 {
		return true
	}
	if a == 169 && b == 254 {
		return true
	}
	if a == 172 && b >= 16 && b <= 31 {
		return true
	}
	if a == 192 && b == 168 {
		return true
	}
	if a == 192 && b == 0 && (c == 0 || c == 2) {
		return true
	}
	if a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100)) {
		return true
	}
	if a == 203 && b == 0 && c == 113 {
		return true
	}
	return false
}

fn strconv_parse_hex16(s string) ?u16 {
	if s.len == 0 || s.len > 4 {
		return none
	}
	v := strconv.parse_uint(s, 16, 16) or { return none }
	return u16(v)
}

fn is_forbidden_metadata_hostname(lower string) bool {
	return lower == 'metadata' || lower == 'metadata.google.internal'
		|| lower == 'instance-data' || lower.ends_with('.internal')
		|| lower.ends_with('.local') || lower == 'localhost.localdomain'
}

fn is_sensitive_param(k string) bool {
	low := k.to_lower()
	return low in ['token', 'access_token', 'refresh_token', 'id_token', 'code', 'secret',
		'client_secret', 'password', 'api_key', 'apikey', 'key', 'auth', 'sig', 'signature']
}

fn is_sensitive_header(k string) bool {
	low := k.to_lower()
	return low in ['authorization', 'proxy-authorization', 'cookie', 'set-cookie', 'x-api-key',
		'x-auth-token']
}

fn redact_kv_pattern(src string, needle string) string {
	lower := src.to_lower()
	mut out := strings.new_builder(src.len)
	mut pos := 0
	for pos < src.len {
		idx := lower.index_after(needle, pos) or {
			out.write_string(src[pos..])
			break
		}
		out.write_string(src[pos..idx + needle.len])
		out.write_string('[REDACTED]')
		mut end := idx + needle.len
		for end < src.len {
			ch := src[end]
			if ch == `&` || ch == ` ` || ch == `\t` || ch == `\r` || ch == `\n` || ch == `"`
				|| ch == `'` {
				break
			}
			end++
		}
		pos = end
	}
	return out.str()
}

fn redact_bearer_prefix(src string, prefix string) string {
	mut out := strings.new_builder(src.len)
	mut pos := 0
	for pos < src.len {
		idx := src.index_after(prefix, pos) or {
			out.write_string(src[pos..])
			break
		}
		out.write_string(src[pos..idx + prefix.len])
		out.write_string('[REDACTED]')
		mut end := idx + prefix.len
		for end < src.len {
			ch := src[end]
			if ch == ` ` || ch == `\t` || ch == `\r` || ch == `\n` || ch == `"` || ch == `'`
				|| ch == `,` {
				break
			}
			end++
		}
		pos = end
	}
	return out.str()
}

// encode_request_body encodes `body_v2` (falling back to `legacy_body`),
// returning `(payload_string, auto_content_type)`.
fn encode_request_body(legacy_body string, body_v2 RequestBody) !(string, string) {
	match body_v2.kind {
		.none {
			return legacy_body, ''
		}
		.text {
			return body_v2.text, ''
		}
		.base64 {
			decoded := base64.decode(body_v2.text)
			return decoded.bytestr(), ''
		}
		.bytes {
			return body_v2.data.bytestr(), ''
		}
		.multipart {
			return encode_multipart(body_v2.parts, body_v2.boundary)
		}
	}
}

// encode_multipart serializes `parts` into a `multipart/form-data` payload and
// returns `(body, content_type_header)`.
fn encode_multipart(parts []MultipartPart, custom_boundary string) !(string, string) {
	mut boundary := custom_boundary.trim_space()
	if boundary == '' {
		boundary = 'vulpiBoundary${time.now().unix_nano()}'
	}
	if boundary.contains('\r') || boundary.contains('\n') || boundary.contains('"') {
		return error('vulpi.plugins.http: invalid multipart boundary')
	}
	mut buf := []u8{cap: 1024}
	for part in parts {
		if part.name.contains('\r') || part.name.contains('\n') || part.name.contains('"') {
			return error('vulpi.plugins.http: invalid multipart field name')
		}
		if part.filename.contains('\r') || part.filename.contains('\n') || part.filename.contains('"') {
			return error('vulpi.plugins.http: invalid multipart filename')
		}
		if part.content_type.contains('\r') || part.content_type.contains('\n') {
			return error('vulpi.plugins.http: invalid multipart content-type')
		}
		buf << '--${boundary}\r\n'.bytes()
		if part.filename != '' {
			buf << 'Content-Disposition: form-data; name="${part.name}"; filename="${part.filename}"\r\n'.bytes()
		} else {
			buf << 'Content-Disposition: form-data; name="${part.name}"\r\n'.bytes()
		}
		if part.content_type != '' {
			buf << 'Content-Type: ${part.content_type}\r\n'.bytes()
		}
		buf << '\r\n'.bytes()
		buf << part.data
		buf << '\r\n'.bytes()
	}
	buf << '--${boundary}--\r\n'.bytes()
	return buf.bytestr(), 'multipart/form-data; boundary=${boundary}'
}

fn is_redirect_status(code int) bool {
	return code in [301, 302, 303, 307, 308]
}

fn has_header_ci(headers map[string]string, name string) bool {
	low := name.to_lower()
	for k, _ in headers {
		if k.to_lower() == low {
			return true
		}
	}
	return false
}

fn header_value_ci(headers map[string]string, name string) string {
	low := name.to_lower()
	for k, v in headers {
		if k.to_lower() == low {
			return v
		}
	}
	return ''
}

// remove_dot_segments_raw implements RFC 3986 §5.2.4 directly on raw
// percent-encoded path strings without decoding `%XX` sequences.
fn remove_dot_segments_raw(input string) string {
	mut buf := input
	mut out := []string{}
	for buf.len > 0 {
		if buf.starts_with('../') {
			buf = buf[3..]
		} else if buf.starts_with('./') {
			buf = buf[2..]
		} else if buf.starts_with('/./') {
			buf = '/' + buf[3..]
		} else if buf == '/.' {
			buf = '/'
		} else if buf.starts_with('/../') {
			buf = '/' + buf[4..]
			if out.len > 0 {
				out.pop()
			}
		} else if buf == '/..' {
			buf = '/'
			if out.len > 0 {
				out.pop()
			}
		} else if buf == '.' || buf == '..' {
			buf = ''
		} else {
			mut end := buf.len
			start_search := if buf.starts_with('/') { 1 } else { 0 }
			if next_slash := buf.index_after('/', start_search) {
				end = next_slash
			}
			out << buf[..end]
			buf = buf[end..]
		}
	}
	return out.join('')
}

fn resolve_redirect_url(base_url string, location string) !string {
	loc := location.trim_space()
	if loc == '' {
		return error('vulpi.plugins.http: empty redirect location')
	}
	for ch in loc {
		if ch < 0x20 || ch == 0x7f {
			return error('vulpi.plugins.http: redirect location contains control character')
		}
	}
	loc_lower := loc.to_lower()
	if loc_lower.starts_with('http://') || loc_lower.starts_with('https://') {
		sep := loc.index('://') or { return loc }
		return loc[..sep].to_lower() + loc[sep..]
	}
	base := parse_http_url(base_url, true)!
	if loc.starts_with('//') {
		return '${base.scheme}:${loc}'
	}
	origin_prefix := if base.default_port {
		'${base.scheme}://${base.bracketed_host}'
	} else {
		'${base.scheme}://${base.bracketed_host}:${base.port}'
	}
	if loc.starts_with('/') {
		rel_path := loc.all_before('?')
		rel_query := if loc.contains('?') { '?' + loc.all_after('?') } else { '' }
		return '${origin_prefix}${remove_dot_segments_raw(rel_path)}${rel_query}'
	}
	base_path := base.request_target.all_before('?')
	if loc.starts_with('?') {
		return '${origin_prefix}${base_path}${loc}'
	}
	mut dir := '/'
	if slash := base_path.last_index('/') {
		dir = base_path[..slash + 1]
	}
	// Join raw paths and normalize dot-segments without decoding percent-encoding.
	rel_path := loc.all_before('?')
	rel_query := if loc.contains('?') { '?' + loc.all_after('?') } else { '' }
	resolved_path := remove_dot_segments_raw('${dir}${rel_path}')
	norm_path := if resolved_path.starts_with('/') { resolved_path } else { '/${resolved_path}' }
	return '${origin_prefix}${norm_path}${rel_query}'
}

fn same_origin(a string, b string) bool {
	pa := parse_http_url(a, true) or { return false }
	pb := parse_http_url(b, true) or { return false }
	return pa.origin_key() == pb.origin_key()
}

fn strip_sensitive_cross_origin_headers(mut headers map[string]string) {
	mut to_del := []string{}
	for k, _ in headers {
		if is_sensitive_header(k) {
			to_del << k
		}
	}
	for k in to_del {
		headers.delete(k)
	}
}

fn strip_sensitive_cross_origin_raw_headers(mut raw [][2]string) {
	mut kept := [][2]string{cap: raw.len}
	for pair in raw {
		if !is_sensitive_header(pair[0]) {
			kept << pair
		}
	}
	raw = kept.clone()
}

fn strip_body_headers(mut headers map[string]string, mut raw [][2]string) {
	mut del_keys := []string{}
	for k, _ in headers {
		low := k.to_lower()
		if low == 'content-length' || low == 'content-type' || low == 'transfer-encoding' {
			del_keys << k
		}
	}
	for k in del_keys {
		headers.delete(k)
	}
	mut kept := [][2]string{cap: raw.len}
	for pair in raw {
		low := pair[0].to_lower()
		if low != 'content-length' && low != 'content-type' && low != 'transfer-encoding' {
			kept << pair
		}
	}
	raw = kept.clone()
}

// has_credentials reports whether `url` carries userinfo: an `@` in
// the authority segment between `://` and the next `/` or `?`.
fn has_credentials(url string) bool {
	scheme_end := url.index('://') or { return false }
	rest := url[scheme_end + 3..]
	mut end := rest.len
	for i, ch in rest {
		if ch == `/` || ch == `?` {
			end = i
			break
		}
	}
	return rest[..end].contains('@')
}

// host_name returns `host` without a port. Bracketed IPv6 hosts keep
// their brackets, so they never compare equal to a plain host name.
fn host_name(host string) string {
	trimmed := host.trim_space()
	if trimmed.starts_with('[') {
		if end := trimmed.index(']') {
			return trimmed[..end + 1]
		}
		return trimmed
	}
	if colon := trimmed.last_index(':') {
		return trimmed[..colon]
	}
	return trimmed
}
