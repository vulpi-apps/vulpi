// Filesystem-backed `AssetRegistry`, `ScopedAsset`, `AssetHandle`, and
// `convert_file_src` (`asset://localhost/...`) integrated with
// `capabilities.GrantRegistry` and `webview.ProtocolRegistry`.
//
// Supports HTTP GET/HEAD/206 Range streaming for >1 GiB media without
// full-file RAM buffering, Unicode and Windows drive paths, per-webview
// scoping, TTL expiration, explicit allowlisting, and TOCTOU/symlink
// swap protection.
module webview

import net.urllib
import os
import sync
import time
import vulpi.capabilities

// default_asset_scheme is the default custom URI scheme for filesystem assets.
pub const default_asset_scheme = 'asset'

// RegisterAssetOptions configures registering a local file on `AssetRegistry`.
pub struct RegisterAssetOptions {
pub:
	// path is the local filesystem path to expose via `asset://localhost/...`.
	path string
	// mime_type optionally overrides MIME inference from extension.
	mime_type string
	// webview_id scopes the asset to one webview when non-empty.
	webview_id string
	// max_age_seconds sets an optional TTL from registration (`0` = no expiry).
	max_age_seconds i64
	// scheme overrides `default_asset_scheme` (`'asset'`).
	scheme string = default_asset_scheme
}

// ScopedAsset represents one explicitly allowlisted local file asset.
pub struct ScopedAsset {
pub:
	// id is the unique asset handle identifier.
	id string
	// url is the canonical custom-scheme URL (`asset://localhost/...`).
	url string
	// file_path is the canonicalized on-disk path captured at registration.
	file_path string
	// mime_type is the resolved HTTP Content-Type.
	mime_type string
	// webview_id is the owning webview identifier (`''` = any).
	webview_id string
	// expires_at is the Unix expiry timestamp in seconds (`0` = no expiry).
	expires_at i64
	// size is the byte size recorded at registration.
	size u64
	// dev is the device id of the file recorded at registration.
	dev u64
	// inode is the inode (or file id) recorded at registration.
	inode u64
}

// convert_file_src converts a local filesystem path into a custom-scheme URL
// (`<protocol>://localhost/<encoded-segments>`) matching `@vulpi-apps/api`.
fn is_windows_asset_path(p string) bool {
	$if windows {
		return true
	}
	if p.len >= 2 && p[1] == `:` && p[0].is_letter() {
		return true
	}
	return p.starts_with('\\\\')
}

// convert_file_src converts a local filesystem path into a canonical
// `asset://localhost/...` (or custom `protocol://localhost/...`) URL,
// encoding each segment with `encodeURIComponent` semantics and rejecting `..`.
pub fn convert_file_src(file_path string, protocol string) !string {
	if file_path.trim_space() == '' {
		return error('webview.asset: file_path must not be empty')
	}
	trimmed := file_path.trim(' \t')
	if trimmed.contains('\0') {
		return error('webview.asset: file_path contains null byte')
	}
	scheme := if protocol.trim_space() == '' {
		default_asset_scheme
	} else {
		protocol.trim_space().to_lower()
	}
	if !is_valid_custom_scheme(scheme) || scheme == 'vulpi' {
		return error('webview.asset: invalid or forbidden asset protocol "${protocol}"')
	}
	norm := if is_windows_asset_path(trimmed) { trimmed.replace('\\', '/') } else { trimmed }
	mut encoded := []string{}
	for seg in norm.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		if seg == '..' {
			return error('webview.asset: path traversal denied in "${file_path}"')
		}
		encoded << encode_uri_component(seg)
	}
	if encoded.len == 0 {
		return error('webview.asset: file_path has no path segments')
	}
	return '${scheme}://localhost/${encoded.join('/')}'
}

// encode_uri_component matches JavaScript `encodeURIComponent` (`%20` for space,
// `%XX` uppercase hex for non-unreserved bytes).
fn encode_uri_component(s string) string {
	hex := '0123456789ABCDEF'
	mut out := []u8{cap: s.len * 3}
	for b in s.bytes() {
		unreserved := (b >= `A` && b <= `Z`) || (b >= `a` && b <= `z`)
			|| (b >= `0` && b <= `9`) || b == `-` || b == `_` || b == `.` || b == `!`
			|| b == `~` || b == `*` || b == `'` || b == `(` || b == `)`
		if unreserved {
			out << b
		} else {
			out << `%`
			out << hex[(b >> 4) & 0x0f]
			out << hex[b & 0x0f]
		}
	}
	return out.bytestr()
}

// AssetRegistryConfig parameterizes `AssetRegistry` directory-grant policy.
pub struct AssetRegistryConfig {
pub:
	// allow_dotfiles permits serving dotfiles (filenames starting with `.`)
	// when resolved through a directory grant.
	allow_dotfiles bool
	// follow_symlinks allows resolving symlinked files inside granted folders
	// as long as their canonical target also satisfies the grant.
	follow_symlinks bool
	// missing_status sets the HTTP status returned when a file inside a granted
	// folder does not exist (default `404`).
	missing_status int = 404
	// sniff_mime enables magic-byte MIME sniffing fallback when the path
	// extension yields `application/octet-stream`.
	sniff_mime bool = true
	// allow_child_frame_assets permits non-main child frames to fetch `asset://`
	// resources (default false; SEC-10).
	allow_child_frame_assets bool
	// allowed_origins optionally restricts `Origin`/`request_origin` callers.
	allowed_origins []string
}

// AssetRegistry manages explicitly registered local file assets (`asset://`)
// with optional `GrantRegistry` backing, expiration, and TOCTOU checks.
@[heap]
pub struct AssetRegistry {
mut:
	mu            &sync.RwMutex = sync.new_rwmutex()
	assets        map[string]ScopedAsset // keyed by canonical URL
	by_id         map[string]string      // asset id -> canonical URL
	grants        &capabilities.GrantRegistry = unsafe { nil }
	require_grant bool
	next_id       u64 = 1
	cfg           AssetRegistryConfig
}

// new_asset_registry_with_config allocates an `AssetRegistry` using `cfg`.
pub fn new_asset_registry_with_config(cfg AssetRegistryConfig) &AssetRegistry {
	return &AssetRegistry{
		mu:  sync.new_rwmutex()
		cfg: cfg
	}
}

// set_config updates the directory-grant policy configuration on `a`.
pub fn (mut a AssetRegistry) set_config(cfg AssetRegistryConfig) {
	a.mu.lock()
	defer { a.mu.unlock() }
	a.cfg = cfg
}

// new_asset_registry allocates an empty `AssetRegistry`.
pub fn new_asset_registry() &AssetRegistry {
	return &AssetRegistry{
		mu: sync.new_rwmutex()
	}
}

// attach_grants binds a `capabilities.GrantRegistry` to `a`. When
// `require_grant` is true, `register_asset` fails closed unless `grants`
// covers `.read` on the canonical path for the owning webview.
pub fn (mut a AssetRegistry) attach_grants(grants &capabilities.GrantRegistry, require_grant bool) {
	a.mu.lock()
	defer { a.mu.unlock() }
	a.grants = unsafe { grants }
	a.require_grant = require_grant
}

// register_asset validates `opts`, resolves canonical path (preventing symlink
// escapes), optionally checks `GrantRegistry`, and registers a `ScopedAsset`.
pub fn (mut a AssetRegistry) register_asset(opts RegisterAssetOptions) !ScopedAsset {
	return a.register_asset_at(opts, time.unix_now())
}

// register_asset_at registers an asset using explicit Unix time `now_unix`.
pub fn (mut a AssetRegistry) register_asset_at(opts RegisterAssetOptions, now_unix i64) !ScopedAsset {
	cleaned := capabilities.clean_grant_path(opts.path)!
	if !os.exists(cleaned) {
		return error('webview.asset: file does not exist: "${opts.path}"')
	}
	real_fp := os.real_path(cleaned)
	if !os.is_file(real_fp) {
		return error('webview.asset: path is not a regular file: "${opts.path}"')
	}
	// Reject symlink swap between lexical clean path and real path when strict.
	a.mu.rlock()
	grants := a.grants
	req_grant := a.require_grant
	a.mu.runlock()
	if grants != unsafe { nil } && req_grant {
		mut g_ref := unsafe { grants }
		if !g_ref.check_at(real_fp, .read, opts.webview_id, now_unix) {
			return error('webview.asset: capability grant denied for "${real_fp}"')
		}
	}
	scheme := if opts.scheme.trim_space() == '' {
		default_asset_scheme
	} else {
		opts.scheme.trim_space().to_lower()
	}
	url := convert_file_src(real_fp, scheme)!
	mime := if opts.mime_type.trim_space() != '' {
		opts.mime_type.trim_space()
	} else {
		mime_type_for_path(real_fp)
	}
	expires_at := if opts.max_age_seconds > 0 { now_unix + opts.max_age_seconds } else { i64(0) }
	info := os.stat(real_fp) or { return error('webview.asset: cannot stat file: "${opts.path}"') }
	size := info.size

	a.mu.lock()
	defer { a.mu.unlock() }
	id := 'asset-${a.next_id}'
	a.next_id++
	entry := ScopedAsset{
		id:         id
		url:        url
		file_path:  real_fp
		mime_type:  mime
		webview_id: opts.webview_id.trim_space()
		expires_at: expires_at
		size:       size
		dev:        info.dev
		inode:      info.inode
	}
	a.assets[url] = entry
	a.by_id[id] = url
	return entry
}

// revoke removes an asset matching `target` (asset ID, URL, or file path).
pub fn (mut a AssetRegistry) revoke(target string) bool {
	t := target.trim_space()
	if t == '' {
		return false
	}
	a.mu.lock()
	defer { a.mu.unlock() }
	if url := a.by_id[t] {
		a.by_id.delete(t)
		a.assets.delete(url)
		return true
	}
	if entry := a.assets[t] {
		a.by_id.delete(entry.id)
		a.assets.delete(t)
		return true
	}
	canon := os.real_path(t)
	mut removed := false
	for url, entry in a.assets.clone() {
		if entry.file_path == t || (canon != '' && entry.file_path == canon) {
			a.by_id.delete(entry.id)
			a.assets.delete(url)
			removed = true
		}
	}
	return removed
}

// revoke_webview removes every registered asset owned by `webview_id`.
pub fn (mut a AssetRegistry) revoke_webview(webview_id string) int {
	wv := webview_id.trim_space()
	if wv == '' {
		return 0
	}
	a.mu.lock()
	defer { a.mu.unlock() }
	mut count := 0
	for url, entry in a.assets.clone() {
		if entry.webview_id == wv {
			a.by_id.delete(entry.id)
			a.assets.delete(url)
			count++
		}
	}
	return count
}

// list returns all registered `ScopedAsset` entries.
pub fn (mut a AssetRegistry) list() []ScopedAsset {
	a.mu.rlock()
	defer { a.mu.runlock() }
	mut out := []ScopedAsset{cap: a.assets.len}
	for _, entry in a.assets {
		out << entry
	}
	return out
}

// resolve_request resolves an `asset://localhost/...` request cleanly,
// enforcing explicit registration (or active `GrantRegistry`), expiry,
// TOCTOU canonical verification, and O(1) disk streaming with `206 Range`.
pub fn (mut a AssetRegistry) resolve_request(req ProtocolRequest) !ProtocolResponse {
	return a.resolve_request_at(req, time.unix_now())
}

fn is_allowed_asset_caller_origin(origin string, extra []string) bool {
	if origin == '' {
		return true
	}
	low := origin.trim_space().to_lower()
	if low == 'null' {
		return false
	}
	for o in extra {
		if o.trim_space().to_lower() == low {
			return true
		}
	}
	if low == 'vulpi://app' || low == 'vulpi://localhost' || low == 'asset://localhost' {
		return true
	}
	if !release_build() && (low.starts_with('http://localhost:') || low == 'http://localhost'
		|| low.starts_with('http://127.0.0.1:') || low == 'http://127.0.0.1') {
		return true
	}
	return false
}

// resolve_request_at resolves `req` at Unix time `now_unix`.
pub fn (mut a AssetRegistry) resolve_request_at(req ProtocolRequest, now_unix i64) !ProtocolResponse {
	if req.host != '' && req.host != 'localhost' {
		return asset_error_response(403, 'Forbidden', 'Forbidden asset host')
	}
	a.mu.rlock()
	cfg_guard := a.cfg
	a.mu.runlock()
	if !cfg_guard.allow_child_frame_assets {
		if req.frame_kind == .child
			|| req.header('Sec-Fetch-Dest').trim_space().to_lower() == 'iframe' {
			return asset_error_response(403, 'Forbidden', 'Child frame asset access denied')
		}
	}
	req_orig := if req.request_origin.trim_space() != '' {
		req.request_origin.trim_space()
	} else {
		req.header('Origin').trim_space()
	}
	if !is_allowed_asset_caller_origin(req_orig, cfg_guard.allowed_origins) {
		return asset_error_response(403, 'Forbidden', 'Untrusted origin asset access denied')
	}
	scheme := if req.scheme.trim_space() != '' {
		req.scheme.trim_space().to_lower()
	} else {
		default_asset_scheme
	}
	raw_target_path := if req.uri.trim_space() != '' {
		extract_raw_asset_uri_path(req.uri) or { req.path }
	} else {
		req.path
	}
	decoded_path := decode_asset_uri_path(raw_target_path) or {
		return asset_error_response(403, 'Forbidden', 'Unsafe asset path')
	}
	lookup_url := convert_file_src(decoded_path, scheme) or {
		return asset_error_response(403, 'Forbidden', 'Invalid asset path')
	}
	a.mu.rlock()
	entry_opt := if e := a.assets[lookup_url] { ?ScopedAsset(e) } else { none }
	grants := a.grants
	cfg := a.cfg
	a.mu.runlock()

	if entry := entry_opt {
		if entry.expires_at > 0 && now_unix >= entry.expires_at {
			return asset_error_response(403, 'Forbidden', 'Asset grant expired')
		}
		if grants != unsafe { nil } {
			mut g_ref := unsafe { grants }
			a.mu.rlock()
			req_grant := a.require_grant
			a.mu.runlock()
			if req_grant && !g_ref.check_at(entry.file_path, .read, entry.webview_id, now_unix) {
				return asset_error_response(403, 'Forbidden', 'Asset grant revoked')
			}
		}
		// Re-verify canonical real path against TOCTOU symlink swaps.
		if !os.is_file(entry.file_path) || os.real_path(entry.file_path) != entry.file_path {
			return asset_error_response(403, 'Forbidden', 'Asset target modified or symlink swapped')
		}
		// Open without following links and compare the opened file's identity
		// with the one recorded at registration; fail closed on mismatch.
		verify_file_identity(entry.file_path, entry.dev, entry.inode) or {
			return asset_error_response(403, 'Forbidden',
				'Asset target modified or symlink swapped')
		}
		mut hdrs := {
			'Access-Control-Allow-Origin': '*'
		}
		mime := if entry.mime_type != '' {
			entry.mime_type
		} else if cfg.sniff_mime {
			sniff_mime_type_for_file(entry.file_path)
		} else {
			mime_type_for_path(entry.file_path)
		}
		return file_response_with_identity(entry.file_path, mime,
			req.method.trim_space().to_upper() == 'HEAD', req.effective_range(), mut hdrs, true,
			true, entry.dev, entry.inode)
	}

	// Fallback: check dynamic directory/file grant when GrantRegistry is attached.
	// Grant check precedes existence check so missing files inside a granted
	// folder yield `cfg.missing_status` (`404`) rather than `403`.
	if grants != unsafe { nil } {
		mut g_ref := unsafe { grants }
		cleaned := capabilities.clean_grant_path(decoded_path) or {
			return asset_error_response(403, 'Forbidden', 'Denied')
		}
		if g_ref.check_at(cleaned, .read, '', now_unix) {
			if !cfg.allow_dotfiles && os.base(decoded_path).starts_with('.') {
				return asset_error_response(403, 'Forbidden', 'Dotfile access denied')
			}
			if !os.exists(decoded_path) {
				status := if cfg.missing_status > 0 { cfg.missing_status } else { 404 }
				reason := if status == 404 { 'Not Found' } else { 'Forbidden' }
				return asset_error_response(status, reason, 'Asset not found')
			}
			if !cfg.follow_symlinks && os.is_link(decoded_path) {
				return asset_error_response(403, 'Forbidden', 'Symlink access denied')
			}
			real_fp := os.real_path(decoded_path)
			if real_fp == '' {
				status := if cfg.missing_status > 0 { cfg.missing_status } else { 404 }
				return asset_error_response(status, 'Not Found', 'Asset not found')
			}
			if os.is_dir(real_fp) {
				return asset_error_response(403, 'Forbidden', 'Directory access denied')
			}
			if os.is_file(real_fp) && g_ref.check_at(real_fp, .read, '', now_unix) {
				// Same-path identity: the opened file must be the one just resolved.
				info := os.stat(real_fp) or {
					return asset_error_response(403, 'Forbidden', 'Denied')
				}
				verify_file_identity(real_fp, info.dev, info.inode) or {
					return asset_error_response(403, 'Forbidden',
						'Asset target modified or symlink swapped')
				}
				mut hdrs := {
					'Access-Control-Allow-Origin': '*'
				}
				mime := if cfg.sniff_mime {
					sniff_mime_type_for_file(real_fp)
				} else {
					mime_type_for_path(real_fp)
				}
				return file_response_with_identity(real_fp, mime,
					req.method.trim_space().to_upper() == 'HEAD', req.effective_range(), mut hdrs,
					true, true, info.dev, info.inode)
			}
		}
	}

	return asset_error_response(403, 'Forbidden', 'Asset not allowlisted')
}

// install registers `a` as the custom scheme handler for `scheme` (default `'asset'`)
// on `ProtocolRegistry`.
pub fn (mut a AssetRegistry) install(mut reg ProtocolRegistry, scheme string) ! {
	target_scheme := if scheme.trim_space() == '' {
		default_asset_scheme
	} else {
		scheme.trim_space().to_lower()
	}
	reg.register_scheme_handler_with_options(target_scheme, fn [mut a] (req ProtocolRequest) !ProtocolResponse {
		return a.resolve_request(req)
	}, CustomSchemeOptions{
		allow_raw_uri: true
	})!
}

fn extract_raw_asset_uri_path(uri string) ?string {
	trimmed := uri.trim_space()
	idx := trimmed.index('://') or { return none }
	rest := trimmed[idx + 3..]
	mut slash := rest.index_u8(`/`)
	if slash < 0 {
		return none
	}
	mut path := rest[slash..]
	q := path.index_u8(`?`)
	if q >= 0 {
		path = path[..q]
	}
	h := path.index_u8(`#`)
	if h >= 0 {
		path = path[..h]
	}
	return path
}

// revoke_all clears every registered asset from `a`.
pub fn (mut a AssetRegistry) revoke_all() {
	a.mu.lock()
	defer { a.mu.unlock() }
	a.assets.clear()
	a.by_id.clear()
}

fn asset_error_response(status int, reason string, msg string) ProtocolResponse {
	return ProtocolResponse{
		status:    status
		reason:    reason
		mime_type: 'text/plain; charset=utf-8'
		body:      msg.bytes()
		headers:   {
			'X-Content-Type-Options': 'nosniff'
			'Cache-Control':          'no-store'
		}
	}
}

fn decode_asset_uri_path(raw_path string) !string {
	if raw_path.trim_space() == '' || raw_path.contains('\0') {
		return error('empty or null asset path')
	}
	trimmed := raw_path.trim(' \t')
	$if windows {
		mut segs := []string{}
		for raw_seg in trimmed.replace('\\', '/').split('/') {
			if raw_seg == '' || raw_seg == '.' {
				continue
			}
			un := urllib.path_unescape(raw_seg) or { raw_seg }
			if un == '..' || un.contains('/') || un.contains('\\') || un.contains('\0') {
				return error('traversal in asset path')
			}
			segs << un
		}
		if segs.len == 0 {
			return error('empty asset path')
		}
		if segs[0].len == 2 && segs[0][1] == `:` {
			return segs.join('/')
		}
		return '/${segs.join('/')}'
	}
	mut segs := []string{}
	for raw_seg in trimmed.split('/') {
		if raw_seg == '' || raw_seg == '.' {
			continue
		}
		un := urllib.path_unescape(raw_seg) or { raw_seg }
		// On POSIX, `%5C` (`\`) is a valid literal filename byte, never a separator.
		if un == '..' || un.contains('/') || un.contains('\0') {
			return error('traversal in asset path')
		}
		segs << un
	}
	if segs.len == 0 {
		return error('empty asset path')
	}
	if segs[0].len == 2 && segs[0][1] == `:` {
		return segs.join('/')
	}
	return '/${segs.join('/')}'
}
