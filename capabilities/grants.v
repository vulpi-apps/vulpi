// Dynamic filesystem grants (`GrantRegistry`) supporting temporary and
// persistent read/write/dir grants, expiration, revocation, and
// per-webview ownership. Integrated with `AssetRegistry`, dialogs,
// file drops, HTTP downloads, and scoped filesystem access.
module capabilities

import crypto.rand
import encoding.hex
import json2
import os
import sync
import time

// GrantMode enumerates the access modes permitted by a `DynamicGrant`.
pub enum GrantMode {
	read
	write
	read_write
	dir
	dir_read
	dir_read_write
}

// grant_mode_name returns the canonical wire string (`read`, `write`, `read_write`, `dir`, `dir_read`, `dir_read_write`).
pub fn grant_mode_name(mode GrantMode) string {
	return match mode {
		.read { 'read' }
		.write { 'write' }
		.read_write { 'read_write' }
		.dir { 'dir' }
		.dir_read { 'dir_read' }
		.dir_read_write { 'dir_read_write' }
	}
}

// parse_grant_mode parses a case-insensitive grant mode string.
pub fn parse_grant_mode(raw string) !GrantMode {
	return match raw.trim_space().to_lower() {
		'read' { GrantMode.read }
		'write' { GrantMode.write }
		'read_write', 'readwrite', 'rw' { GrantMode.read_write }
		'dir', 'directory' { GrantMode.dir }
		'dir_read', 'dir-read' { GrantMode.dir_read }
		'dir_read_write', 'dir-read-write', 'dir_rw' { GrantMode.dir_read_write }
		else { error('capabilities.grants: invalid grant mode "${raw}"') }
	}
}

// GrantRequest configures a new dynamic filesystem grant.
pub struct GrantRequest {
pub:
	// path is the target file or directory path to grant.
	path string
	// mode specifies the requested access level.
	mode GrantMode = .read
	// persistent marks whether the grant should survive across restarts.
	persistent bool
	// webview_id scopes the grant to one webview when non-empty (`*` or `''` = any).
	webview_id string
	// expires_at is the Unix expiry timestamp in seconds (`0` = never expires).
	expires_at i64
	// native_path marks that `path` originated from a native OS dialog or file
	// drop rather than page-supplied input, so trailing whitespace and literal
	// `%2e` filename bytes are preserved instead of trimmed or percent-decoded.
	native_path bool
}

// DynamicGrant represents an active dynamic filesystem grant.
pub struct DynamicGrant {
pub:
	// id is the unique grant identifier.
	id string
	// path is the canonicalized granted file or directory path.
	path string
	// mode is the canonical mode name (`read`, `write`, `read_write`, `dir`).
	mode string
	// persistent reports whether this grant is persisted across restarts.
	persistent bool
	// webview_id is the owning webview identifier (`''` = any webview).
	webview_id string
	// expires_at is the Unix expiry timestamp in seconds (`0` = no expiry).
	expires_at i64
	// created_at is the Unix creation timestamp in seconds.
	created_at i64
	// native_path records whether this grant came from a native picker or drop.
	native_path bool
}

// PickedTargetToken represents a one-time opaque capability token bound to the
// exact raw path string chosen by a user in a native file dialog (`SEC-6`).
pub struct PickedTargetToken {
pub:
	// token is the opaque 128-bit hex token returned to the caller.
	token string
	// raw_path is the exact un-normalized dialog-selected path string.
	raw_path string
	// mode specifies the authorized access mode (`read`, `write`, `read_write`).
	mode GrantMode = .write
	// webview_id scopes the token to one webview (`''` or `'*'` = any).
	webview_id string
	// expires_at is the Unix expiry timestamp in seconds (`0` = no expiry).
	expires_at i64
	// created_at is the Unix creation timestamp in seconds.
	created_at i64
}

// is_content_uri reports whether `raw` is an Android Storage Access Framework
// `content://` URI.
pub fn is_content_uri(raw string) bool {
	trimmed := raw.trim_space()
	return trimmed.len >= 10 && trimmed[..10].to_lower() == 'content://'
}

// is_file_uri reports whether `raw` is a `file://` URL (such as an iOS
// security-scoped document URL).
pub fn is_file_uri(raw string) bool {
	trimmed := raw.trim_space()
	return trimmed.len >= 7 && trimmed[..7].to_lower() == 'file://'
}

// clean_content_uri validates and normalizes an Android `content://` URI while
// preserving percent-encoded SAF document identifiers and rejecting traversal,
// control characters, and missing authorities.
pub fn clean_content_uri(raw string) !string {
	trimmed := raw.trim_space()
	if !is_content_uri(trimmed) {
		return error('capabilities.grants: expected content:// URI')
	}
	check_decoded_traversal(trimmed)!
	for ch in trimmed {
		if ch < 0x20 || ch == ` ` || ch == `\t` || ch == `\r` || ch == `\n` {
			return error('capabilities.grants: invalid whitespace or control character in content:// URI')
		}
	}
	rest := trimmed[10..]
	slash_idx := rest.index('/') or { -1 }
	authority := if slash_idx >= 0 { rest[..slash_idx] } else { rest }
	if authority == '' || authority.contains('?') || authority.contains('#')
		|| authority.contains('@') || authority.contains(':') {
		return error('capabilities.grants: invalid authority in content:// URI "${raw}"')
	}
	if slash_idx < 0 {
		return 'content://${authority}'
	}
	raw_path := rest[slash_idx + 1..]
	mut parts := []string{}
	for seg in raw_path.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		if seg == '..' {
			return error('capabilities.grants: path traversal denied in "${raw}"')
		}
		parts << seg
	}
	if parts.len == 0 {
		return 'content://${authority}'
	}
	return 'content://${authority}/${parts.join('/')}'
}

// file_uri_to_path converts a local `file://` URL (`file:///...` or
// `file://localhost/...`) into a normalized local filesystem path, rejecting
// remote hosts, NUL bytes, and traversal segments.
pub fn file_uri_to_path(raw string) !string {
	trimmed := raw.trim_space()
	if !is_file_uri(trimmed) {
		return error('capabilities.grants: expected file:// URL')
	}
	check_decoded_traversal(trimmed)!
	rest := trimmed[7..]
	mut path_part := ''
	if rest.starts_with('/') {
		path_part = rest
	} else if rest.len >= 10 && rest[..10].to_lower() == 'localhost/' {
		path_part = rest[9..]
	} else {
		return error('capabilities.grants: remote host denied in file:// URL "${raw}"')
	}
	if q := path_part.index('?') {
		path_part = path_part[..q]
	}
	if h := path_part.index('#') {
		path_part = path_part[..h]
	}
	decoded := percent_decode_once(path_part)
	check_decoded_traversal(decoded)!
	$if windows {
		if decoded.len >= 3 && decoded[0] == `/`
			&& ((decoded[1] >= `a` && decoded[1] <= `z`) || (decoded[1] >= `A` && decoded[1] <= `Z`))
			&& decoded[2] == `:` {
			return decoded[1..]
		}
	}
	return decoded
}

// clean_native_grant_path normalizes a filesystem path originating from a
// native OS dialog or file drop without trimming whitespace or percent-decoding
// literal `%2e` filename characters. NUL bytes and literal `..` segments are
// still rejected; `content://` and `file://` URIs use their URL handlers.
pub fn clean_native_grant_path(raw string) !string {
	if raw == '' {
		return error('capabilities.grants: grant path must not be empty')
	}
	if raw.contains('\0') {
		return error('capabilities.grants: null byte denied in grant path')
	}
	if is_content_uri(raw) {
		return clean_content_uri(raw)
	}
	mut effective := raw
	if is_file_uri(raw) {
		effective = file_uri_to_path(raw)!
	}
	return normalize_grant_segments(effective, raw)
}

fn normalize_grant_segments(effective string, orig_raw string) !string {
	mut norm := effective
	$if windows {
		norm = effective.replace('\\', '/')
	}
	is_abs_posix := norm.starts_with('/')
	mut drive := ''
	mut rest := norm
	$if windows {
		if norm.len >= 2 && ((norm[0] >= `a` && norm[0] <= `z`) || (norm[0] >= `A` && norm[0] <= `Z`))
			&& norm[1] == `:` {
			drive = norm[..2].to_upper()
			rest = norm[2..]
		}
	}
	mut parts := []string{}
	for seg in rest.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		if seg == '..' {
			return error('capabilities.grants: path traversal denied in "${orig_raw}"')
		}
		parts << seg
	}
	if drive != '' {
		if parts.len == 0 {
			return '${drive}/'
		}
		return '${drive}/${parts.join('/')}'
	}
	if is_abs_posix {
		return '/${parts.join('/')}'
	}
	if parts.len == 0 {
		return error('capabilities.grants: grant path must not be empty')
	}
	return parts.join('/')
}

// clean_grant_path removes redundant `/` and `.` segments, preserves leading `/`
// (and Windows drive letter + `/` separator normalization on Windows only),
// supports Android `content://` URIs and local `file://` security-scoped URLs,
// and rejects `\0`, `..` traversal, and percent-encoded traversal. Backslashes
// are treated as literal filename bytes on POSIX (`!windows`).
pub fn clean_grant_path(raw string) !string {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return error('capabilities.grants: grant path must not be empty')
	}
	if is_content_uri(trimmed) {
		return clean_content_uri(trimmed)
	}
	mut effective := trimmed
	if is_file_uri(trimmed) {
		effective = file_uri_to_path(trimmed)!
	}
	check_decoded_traversal(effective)!
	return normalize_grant_segments(effective, raw)
}

// GrantRegistry manages dynamic filesystem grants with thread-safe lookup,
// expiration, revocation, per-webview scoping, and optional persistence.
@[heap]
pub struct GrantRegistry {
mut:
	mu            &sync.RwMutex = sync.new_rwmutex()
	grants        []DynamicGrant
	picked_tokens map[string]PickedTargetToken
	next_id       u64 = 1
}

// new_grant_registry allocates an empty `GrantRegistry`.
pub fn new_grant_registry() &GrantRegistry {
	return &GrantRegistry{
		mu: sync.new_rwmutex()
	}
}

// grant validates `req`, records a `DynamicGrant`, and returns it.
pub fn (mut r GrantRegistry) grant(req GrantRequest) !DynamicGrant {
	return r.grant_at(req, time.unix_now())
}

// grant_at validates `req` and records a `DynamicGrant` at Unix time `now_unix`.
pub fn (mut r GrantRegistry) grant_at(req GrantRequest, now_unix i64) !DynamicGrant {
	cleaned := if req.native_path {
		canonicalize_native_grant_path(clean_native_grant_path(req.path)!)
	} else {
		canonicalize_grant_path(clean_grant_path(req.path)!)
	}
	mode_str := grant_mode_name(req.mode)
	r.mu.lock()
	defer { r.mu.unlock() }
	id := 'grant-${r.next_id}'
	r.next_id++
	entry := DynamicGrant{
		id:          id
		path:        cleaned
		mode:        mode_str
		persistent:  req.persistent
		webview_id:  req.webview_id.trim_space()
		expires_at:  req.expires_at
		created_at:  now_unix
		native_path: req.native_path
	}
	r.grants << entry
	return entry
}

// check reports whether `path` is covered by an active grant for `mode` and `webview_id`.
pub fn (mut r GrantRegistry) check(path string, mode GrantMode, webview_id string) bool {
	return r.check_at(path, mode, webview_id, time.unix_now())
}

// check_at reports whether `path` is covered at Unix time `now_unix`.
pub fn (mut r GrantRegistry) check_at(path string, mode GrantMode, webview_id string, now_unix i64) bool {
	strict_raw := clean_grant_path(path) or { '' }
	strict_cleaned := if strict_raw != '' { canonicalize_grant_path(strict_raw) } else { '' }
	native_raw := clean_native_grant_path(path) or { '' }
	native_cleaned := if native_raw != '' { canonicalize_native_grant_path(native_raw) } else { '' }
	if strict_cleaned == '' && native_cleaned == '' {
		return false
	}
	wv := webview_id.trim_space()
	r.mu.rlock()
	defer { r.mu.runlock() }
	for g in r.grants {
		if g.expires_at > 0 && now_unix >= g.expires_at {
			continue
		}
		if g.webview_id != '' && g.webview_id != '*' && wv != '' && g.webview_id != wv {
			continue
		}
		if g.webview_id != '' && g.webview_id != '*' && wv == '' {
			continue
		}
		g_mode := parse_grant_mode(g.mode) or { continue }
		if !grant_mode_satisfies(g_mode, mode) {
			continue
		}
		if g_mode in [.dir, .dir_read, .dir_read_write] {
			if strict_cleaned != '' && grant_path_within_dir(strict_cleaned, g.path) {
				return true
			}
			// For native directory grants whose own name contains trailing spaces
			// or literal `%2e`, allow descendants only if the relative tail under
			// the granted directory passes strict traversal checks.
			if g.native_path && native_cleaned != '' && grant_path_within_dir(native_cleaned, g.path) {
				norm_dir := g.path.trim_right('/')
				if native_cleaned == norm_dir {
					return true
				}
				rel_tail := native_cleaned[norm_dir.len + 1..]
				mut tail_ok := true
				check_decoded_traversal(rel_tail) or { tail_ok = false }
				if tail_ok {
					return true
				}
			}
		} else {
			if g.native_path {
				if native_cleaned != '' && native_cleaned == g.path {
					return true
				}
			} else if strict_cleaned != '' && strict_cleaned == g.path {
				return true
			}
		}
	}
	return false
}

// list returns all currently registered grants (including unexpired entries).
pub fn (mut r GrantRegistry) list() []DynamicGrant {
	r.mu.rlock()
	defer { r.mu.runlock() }
	return r.grants.clone()
}

// list_active returns all grants not expired at `now_unix`.
pub fn (mut r GrantRegistry) list_active(now_unix i64) []DynamicGrant {
	r.mu.rlock()
	defer { r.mu.runlock() }
	mut out := []DynamicGrant{}
	for g in r.grants {
		if g.expires_at > 0 && now_unix >= g.expires_at {
			continue
		}
		out << g
	}
	return out
}

// revoke removes any grant matching `id_or_path` (by grant ID or cleaned path)
// and reports whether at least one grant was removed.
pub fn (mut r GrantRegistry) revoke(id_or_path string) bool {
	if id_or_path == '' {
		return false
	}
	target := id_or_path.trim_space()
	raw_cleaned := clean_grant_path(target) or { '' }
	cleaned := if raw_cleaned != '' { canonicalize_grant_path(raw_cleaned) } else { '' }
	native_raw := clean_native_grant_path(id_or_path) or { '' }
	native_cleaned := if native_raw != '' { canonicalize_native_grant_path(native_raw) } else { '' }
	r.mu.lock()
	defer { r.mu.unlock() }
	mut kept := []DynamicGrant{cap: r.grants.len}
	mut removed := false
	for g in r.grants {
		if (target != '' && g.id == target)
			|| (cleaned != '' && g.path == cleaned)
			|| (raw_cleaned != '' && g.path == raw_cleaned)
			|| (native_cleaned != '' && g.path == native_cleaned)
			|| (native_raw != '' && g.path == native_raw) {
			removed = true
			continue
		}
		kept << g
	}
	r.grants = kept
	return removed
}

// grant_exact_picked_target issues a one-time opaque token bound to the exact
// `raw_path` string without path normalization or directory-prefix expansion (`SEC-6`).
pub fn (mut r GrantRegistry) grant_exact_picked_target(raw_path string, mode GrantMode, webview_id string, expires_at i64) !PickedTargetToken {
	return r.grant_exact_picked_target_at(raw_path, mode, webview_id, expires_at, time.unix_now())
}

// grant_exact_picked_target_at issues an exact picked-target token at `now_unix`.
pub fn (mut r GrantRegistry) grant_exact_picked_target_at(raw_path string, mode GrantMode, webview_id string, expires_at i64, now_unix i64) !PickedTargetToken {
	if raw_path == '' || raw_path.contains('\0') {
		return error('capabilities.grants: picked target path must be non-empty and NUL-free')
	}
	if mode in [.dir, .dir_read, .dir_read_write] {
		return error('capabilities.grants: exact picked target token does not allow directory-prefix modes')
	}
	tok_bytes := rand.bytes(16) or {
		return error('capabilities.grants: failed to generate picked target token: ${err.msg()}')
	}
	token := hex.encode(tok_bytes)
	entry := PickedTargetToken{
		token:      token
		raw_path:   raw_path
		mode:       mode
		webview_id: webview_id.trim_space()
		expires_at: expires_at
		created_at: now_unix
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	r.picked_tokens[token] = entry
	return entry
}

// consume_picked_target_token validates and atomically consumes a one-time
// `PickedTargetToken` iff `raw_path` matches the exact original path string (`SEC-6`).
pub fn (mut r GrantRegistry) consume_picked_target_token(token string, raw_path string) !PickedTargetToken {
	return r.consume_picked_target_token_at(token, raw_path, time.unix_now())
}

// consume_picked_target_token_at validates and consumes `token` at `now_unix`.
pub fn (mut r GrantRegistry) consume_picked_target_token_at(token string, raw_path string, now_unix i64) !PickedTargetToken {
	clean_tok := token.trim_space()
	if clean_tok == '' {
		return error('capabilities.grants: picked target token must not be empty')
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	entry := r.picked_tokens[clean_tok] or {
		return error('capabilities.grants: unknown or already consumed picked target token')
	}
	if entry.expires_at > 0 && now_unix >= entry.expires_at {
		r.picked_tokens.delete(clean_tok)
		return error('capabilities.grants: picked target token expired')
	}
	if entry.raw_path != raw_path {
		return error('capabilities.grants: picked target path mismatch')
	}
	r.picked_tokens.delete(clean_tok)
	return entry
}

// consume_picked_target_token_scoped validates mode, webview_id, expiry, and exact
// `raw_path` equality before consuming the one-time token (`SEC-6`).
pub fn (mut r GrantRegistry) consume_picked_target_token_scoped(token string, raw_path string, mode GrantMode, webview_id string, now_unix i64) !PickedTargetToken {
	if raw_path == '' {
		return error('capabilities.grants: picked target path mismatch')
	}
	return r.consume_picked_target_token_by_id_at(token, raw_path, mode, webview_id,
		now_unix)
}

// consume_picked_target_token_by_id validates mode, webview_id, expiry, and
// optional exact `expected_raw_path` (when non-empty) before atomically consuming
// the one-time token and returning its `PickedTargetToken` (`SEC-6`).
pub fn (mut r GrantRegistry) consume_picked_target_token_by_id(token string, expected_raw_path string, mode GrantMode, webview_id string) !PickedTargetToken {
	return r.consume_picked_target_token_by_id_at(token, expected_raw_path, mode, webview_id,
		time.unix_now())
}

// consume_picked_target_token_by_id_at validates and consumes a token by ID at `now_unix`.
pub fn (mut r GrantRegistry) consume_picked_target_token_by_id_at(token string, expected_raw_path string, mode GrantMode, webview_id string, now_unix i64) !PickedTargetToken {
	clean_tok := token.trim_space()
	if clean_tok == '' {
		return error('capabilities.grants: picked target token must not be empty')
	}
	wv := webview_id.trim_space()
	r.mu.lock()
	defer { r.mu.unlock() }
	entry := r.picked_tokens[clean_tok] or {
		return error('capabilities.grants: unknown or already consumed picked target token')
	}
	if entry.expires_at > 0 && now_unix >= entry.expires_at {
		r.picked_tokens.delete(clean_tok)
		return error('capabilities.grants: picked target token expired')
	}
	if entry.webview_id != '' && entry.webview_id != '*' && entry.webview_id != wv {
		return error('capabilities.grants: picked target token webview mismatch')
	}
	if !grant_mode_satisfies(entry.mode, mode) {
		return error('capabilities.grants: picked target token mode denied')
	}
	if expected_raw_path != '' && entry.raw_path != expected_raw_path {
		return error('capabilities.grants: picked target path mismatch')
	}
	r.picked_tokens.delete(clean_tok)
	return entry
}

// revoke_webview removes all grants owned by `webview_id` and returns how many
// grants were revoked.
pub fn (mut r GrantRegistry) revoke_webview(webview_id string) int {
	wv := webview_id.trim_space()
	if wv == '' {
		return 0
	}
	r.mu.lock()
	defer { r.mu.unlock() }
	mut kept := []DynamicGrant{cap: r.grants.len}
	mut count := 0
	for g in r.grants {
		if g.webview_id == wv {
			count++
			continue
		}
		kept << g
	}
	r.grants = kept
	mut tok_keys := []string{}
	for tok, pt in r.picked_tokens {
		if pt.webview_id == wv {
			tok_keys << tok
		}
	}
	for tok in tok_keys {
		r.picked_tokens.delete(tok)
	}
	return count
}

// prune_expired removes grants expired at `now_unix` and returns the count removed.
pub fn (mut r GrantRegistry) prune_expired(now_unix i64) int {
	r.mu.lock()
	defer { r.mu.unlock() }
	mut kept := []DynamicGrant{cap: r.grants.len}
	mut count := 0
	for g in r.grants {
		if g.expires_at > 0 && now_unix >= g.expires_at {
			count++
			continue
		}
		kept << g
	}
	r.grants = kept
	mut exp_toks := []string{}
	for tok, pt in r.picked_tokens {
		if pt.expires_at > 0 && now_unix >= pt.expires_at {
			exp_toks << tok
		}
	}
	for tok in exp_toks {
		r.picked_tokens.delete(tok)
	}
	return count
}

// save_persistent serializes persistent unexpired grants to `file_path` atomically.
pub fn (mut r GrantRegistry) save_persistent(file_path string) ! {
	now := time.unix_now()
	r.mu.rlock()
	mut persist := []DynamicGrant{}
	for g in r.grants {
		if !g.persistent {
			continue
		}
		if g.expires_at > 0 && now >= g.expires_at {
			continue
		}
		persist << g
	}
	r.mu.runlock()
	parent := os.dir(file_path)
	if parent != '' && parent != '.' && !os.is_dir(parent) {
		os.mkdir_all(parent)!
	}
	tmp := '${file_path}.tmp.${os.getpid()}'
	os.write_file(tmp, json2.encode(persist))!
	$if !windows {
		os.chmod(tmp, 0o600) or {}
	}
	os.mv(tmp, file_path)!
}

// load_persistent loads persistent grants from `file_path`, skipping expired entries.
pub fn (mut r GrantRegistry) load_persistent(file_path string) !int {
	if !os.is_file(file_path) {
		return 0
	}
	raw := os.read_file(file_path)!
	if raw.trim_space() == '' {
		return 0
	}
	entries := json2.decode[[]DynamicGrant](raw) or {
		return error('capabilities.grants: invalid persistent grants JSON (malformed syntax)')
	}
	now := time.unix_now()
	r.mu.lock()
	defer { r.mu.unlock() }
	mut loaded := 0
	for g in entries {
		if !g.persistent {
			continue
		}
		if g.expires_at > 0 && now >= g.expires_at {
			continue
		}
		cleaned := if g.native_path {
			canonicalize_native_grant_path(clean_native_grant_path(g.path) or { continue })
		} else {
			canonicalize_grant_path(clean_grant_path(g.path) or { continue })
		}
		_ := parse_grant_mode(g.mode) or { continue }
		r.grants << DynamicGrant{
			id:          if g.id != '' { g.id } else { 'grant-${r.next_id}' }
			path:        cleaned
			mode:        g.mode
			persistent:  true
			webview_id:  g.webview_id
			expires_at:  g.expires_at
			created_at:  g.created_at
			native_path: g.native_path
		}
		r.next_id++
		loaded++
	}
	return loaded
}

fn grant_mode_satisfies(held GrantMode, requested GrantMode) bool {
	return match held {
		.read { requested == .read }
		.write { requested == .write }
		.read_write { requested == .read || requested == .write || requested == .read_write }
		.dir_read { requested == .read || requested == .dir_read }
		.dir_read_write, .dir { true }
	}
}

fn grant_path_within_dir(candidate string, dir_path string) bool {
	if is_content_uri(dir_path) {
		if !is_content_uri(candidate) {
			return false
		}
		norm_dir := dir_path.trim_right('/')
		if candidate == norm_dir || candidate.starts_with('${norm_dir}/') {
			return true
		}
		if norm_dir.contains('/tree/') && norm_dir.contains('/document/') {
			return candidate.starts_with('${norm_dir}%2F')
				|| candidate.starts_with('${norm_dir}%2f')
		}
		return false
	}
	if is_content_uri(candidate) {
		return false
	}
	norm_dir := dir_path.trim_right('/')
	if norm_dir == '' {
		return candidate.starts_with('/')
	}
	return candidate == norm_dir || candidate.starts_with('${norm_dir}/')
}

// grant_dropped_paths validates and records dynamic read-only grants for
// user-dropped local paths (`.dir_read` for directories, `.read` for files)
// scoped to `webview_id` so drops never escalate to write access (H-5).
// Native OS paths are preserved without trimming spaces or percent-decoding.
pub fn (mut r GrantRegistry) grant_dropped_paths(paths []string, webview_id string, persistent bool) ![]DynamicGrant {
	mut out := []DynamicGrant{cap: paths.len}
	for raw in paths {
		if raw == '' {
			continue
		}
		mode := if os.is_dir(raw) { GrantMode.dir_read } else { GrantMode.read }
		out << r.grant(GrantRequest{
			path:        raw
			mode:        mode
			persistent:  persistent
			webview_id:  webview_id
			native_path: true
		})!
	}
	return out
}

// grant_dialog_paths validates and records dynamic grants for user-chosen
// dialog paths scoped to `webview_id`. Read-only directory selections grant
// `.dir_read` (never `.write` / `.read_write`), while write/read_write
// directory selections grant `.dir_read_write` (H-5).
// Native OS paths are preserved without trimming spaces or percent-decoding.
pub fn (mut r GrantRegistry) grant_dialog_paths(paths []string, mode GrantMode, webview_id string, persistent bool) ![]DynamicGrant {
	mut out := []DynamicGrant{cap: paths.len}
	for raw in paths {
		if raw == '' {
			continue
		}
		eff_mode := if mode in [.dir, .dir_read, .dir_read_write] {
			mode
		} else if is_content_uri(raw) {
			if raw.contains('/tree/') && !raw.contains('/document/') {
				if mode == .read {
					GrantMode.dir_read
				} else {
					GrantMode.dir_read_write
				}
			} else {
				mode
			}
		} else {
			local_check := if is_file_uri(raw) {
				file_uri_to_path(raw) or { raw }
			} else {
				raw
			}
			if os.is_dir(local_check) {
				if mode == .read {
					GrantMode.dir_read
				} else {
					GrantMode.dir_read_write
				}
			} else {
				mode
			}
		}
		out << r.grant(GrantRequest{
			path:        raw
			mode:        eff_mode
			persistent:  persistent
			webview_id:  webview_id
			native_path: true
		})!
	}
	return out
}

fn canonicalize_grant_path_impl(cleaned string, native bool) string {
	if is_content_uri(cleaned) {
		return cleaned
	}
	if os.exists(cleaned) {
		real := os.real_path(cleaned)
		if real != '' {
			return if native {
				clean_native_grant_path(real) or { cleaned }
			} else {
				clean_grant_path(real) or { cleaned }
			}
		}
	}
	mut cur := cleaned
	mut suffix := []string{}
	for {
		mut parent := os.dir(cur)
		$if windows {
			parent = parent.replace('\\', '/')
		}
		leaf := os.file_name(cur)
		if parent == '' || parent == '.' || parent == '/' || parent == cur || leaf == ''
			|| (parent.len <= 3 && parent.contains(':')) {
			break
		}
		suffix << leaf
		if os.exists(parent) {
			real_parent := os.real_path(parent)
			if real_parent != '' {
				mut rev := []string{cap: suffix.len}
				for i := suffix.len - 1; i >= 0; i-- {
					rev << suffix[i]
				}
				mut trailing_sep := real_parent.ends_with('/')
				$if windows {
					if real_parent.ends_with('\\') {
						trailing_sep = true
					}
				}
				joined := if trailing_sep {
					real_parent + rev.join('/')
				} else {
					real_parent + '/' + rev.join('/')
				}
				return if native {
					clean_native_grant_path(joined) or { cleaned }
				} else {
					clean_grant_path(joined) or { cleaned }
				}
			}
			break
		}
		cur = parent
	}
	return cleaned
}

// canonicalize_grant_path resolves existing ancestor symlinks (e.g. macOS
// `/tmp` -> `/private/tmp`) while keeping non-existent suffixes normalized and
// preserving Android `content://` URIs verbatim.
fn canonicalize_grant_path(cleaned string) string {
	return canonicalize_grant_path_impl(cleaned, false)
}

fn canonicalize_native_grant_path(cleaned string) string {
	return canonicalize_grant_path_impl(cleaned, true)
}
