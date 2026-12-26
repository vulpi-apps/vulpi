// Module vulpi.capabilities provides the deny-by-default capability
// model for Vulpi. An application receives no native capability unless
// it explicitly declares and is granted one.
module capabilities

import time

// Capability is a single granted (or denied) permission.
// A capability matches a request when its `window` and `command` equal
// the requested values (or are the wildcard `*`), the request origin is
// allowed by `scopes`, and the capability has not expired.
pub struct Capability {
pub:
	// window is the window name the capability applies to, or `*`.
	window string
	// command is the command name the capability applies to, or `*`.
	command string
	// scopes holds allowed origins for `check` and allowed path
	// prefixes for `check_path`. An empty list allows only an empty
	// origin for `check`; path checks still deny by default.
	scopes []string
	// expires is the Unix expiry time in seconds. Zero means the
	// capability never expires.
	expires i64
}

// PermissionSet is a deny-by-default set of allow and deny capabilities.
// A request is allowed only when at least one allow capability matches
// and no deny capability matches. Deny always overrides allow.
pub struct PermissionSet {
pub mut:
	// allow holds the granted capabilities.
	allow []Capability
	// deny holds the denied capabilities. Deny overrides allow.
	deny []Capability
}

// new_permission_set returns an empty PermissionSet.
// An empty set denies every request.
pub fn new_permission_set() PermissionSet {
	return PermissionSet{}
}

// grant adds a capability to the allow list of the set.
pub fn (mut s PermissionSet) grant(cap Capability) {
	s.allow << cap
}

// revoke adds a capability to the deny list of the set.
// A matching deny entry overrides any matching allow entry.
pub fn (mut s PermissionSet) revoke(cap Capability) {
	s.deny << cap
}

// check reports whether `command` from `window` and `origin` is allowed
// at the current time. It is deny-by-default: it returns false when no
// allow capability matches or when any deny capability matches.
pub fn (s PermissionSet) check(command string, window string, origin string) bool {
	return s.check_at(command, window, origin, time.unix_now())
}

// check_at reports whether `command` from `window` and `origin` is
// allowed at Unix time `now`. It is deny-by-default and deny overrides
// allow. Expired capabilities never match.
pub fn (s PermissionSet) check_at(command string, window string, origin string, now i64) bool {
	for cap in s.deny {
		if capability_matches(cap, command, window, origin, now) {
			return false
		}
	}
	for cap in s.allow {
		if capability_matches(cap, command, window, origin, now) {
			return true
		}
	}
	return false
}

// check_path reports whether `path` is allowed for `command` from
// `window` and `origin` at the current time. The request must first pass
// `check`, and the path must then lie inside one of the path scopes of a
// matching allow capability without using `..` traversal.
pub fn (s PermissionSet) check_path(command string, window string, origin string, path string) bool {
	return s.check_path_at(command, window, origin, path, time.unix_now())
}

// check_path_at reports whether `path` is allowed for `command` from
// `window` and `origin` at Unix time `now`. It combines `check_at` with
// the scoped path rule in `is_path_allowed`.
pub fn (s PermissionSet) check_path_at(command string, window string, origin string, path string, now i64) bool {
	if !s.check_at(command, window, origin, now) {
		return false
	}
	for cap in s.deny {
		if capability_matches(cap, command, window, origin, now)
			&& is_path_allowed(cap.scopes, path) {
			return false
		}
	}
	for cap in s.allow {
		if capability_matches(cap, command, window, origin, now)
			&& is_path_allowed(cap.scopes, path) {
			return true
		}
	}
	return false
}

// is_path_allowed reports whether `path` lies inside one of the path
// `scopes` using pure string logic. Any `..` segment, null byte, or
// URI-encoded traversal in the path or in a scope denies the path.
// Both `/` and `\` count as separators, empty and `.` segments are
// ignored, and an empty scope list denies.
pub fn is_path_allowed(scopes []string, path string) bool {
	cleaned := clean_path(path) or { return false }
	if cleaned == '' {
		return false
	}
	for scope in scopes {
		cleaned_scope := clean_path(scope) or { continue }
		if cleaned_scope == '' {
			continue
		}
		if cleaned == cleaned_scope || cleaned.starts_with(cleaned_scope + '/') {
			return true
		}
	}
	return false
}

// hex_val returns the numeric value of an ASCII hex digit, or -1.
@[noalloc]
fn hex_val(ch u8) int {
	if ch >= `0` && ch <= `9` {
		return int(ch - `0`)
	}
	if ch >= `a` && ch <= `f` {
		return int(ch - `a`) + 10
	}
	if ch >= `A` && ch <= `F` {
		return int(ch - `A`) + 10
	}
	return -1
}

// percent_decode_once decodes valid `%XX` escapes in `s`.
fn percent_decode_once(s string) string {
	if !s.contains('%') {
		return s
	}
	mut out := []u8{cap: s.len}
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len {
			hi := hex_val(s[i + 1])
			lo := hex_val(s[i + 2])
			if hi >= 0 && lo >= 0 {
				out << u8((hi << 4) | lo)
				i += 3
				continue
			}
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

// check_decoded_traversal inspects `candidate` and up to 3 percent-decoded
// layers for null bytes or `..` traversal segments.
fn check_decoded_traversal(original string) ! {
	mut cur := original
	for _ in 0 .. 4 {
		if cur.contains('\0') {
			return error('path traversal denied: null byte in "${original}"')
		}
		// Only split a layer when it could contain a traversal segment.
		if cur.contains('..') {
			norm := cur.replace('\\', '/')
			for seg in norm.split('/') {
				if seg == '..' {
					return error('path traversal denied: .. segment in "${original}"')
				}
			}
		}
		next := percent_decode_once(cur)
		if next == cur {
			break
		}
		cur = next
	}
}

// clean_path returns `path` with empty and `.` segments removed and
// separators normalised to `/`. It returns an error when the path
// contains a null byte, a `..` segment, or URI-encoded traversal, so
// traversal can never be cleaned into an allowed path.
pub fn clean_path(path string) !string {
	check_decoded_traversal(path)!
	// Single-component asset paths and BinaryStore IDs need no split/join.
	if !path.contains('\\') {
		name := path.trim_left('/')
		if name != '.' && !name.contains('/') {
			return name
		}
	}
	normalised := path.replace('\\', '/')
	mut parts := []string{}
	for part in normalised.split('/') {
		if part == '' || part == '.' {
			continue
		}
		if part == '..' {
			return error('path traversal denied: .. segment in "${path}"')
		}
		parts << part
	}
	return parts.join('/')
}

// capability_matches reports whether `cap` matches a request at `now`.
// Wildcards `*` match any window, command, or origin. An empty scope
// list allows only an empty origin; otherwise the origin must equal a
// scope or a scope must be `*`.
fn capability_matches(cap Capability, command string, window string, origin string, now i64) bool {
	if cap.expires != 0 && now >= cap.expires {
		return false
	}
	if cap.window != '*' && cap.window != window {
		return false
	}
	if cap.command != '*' && cap.command != command {
		return false
	}
	if cap.scopes.len == 0 {
		return origin == ''
	}
	for scope in cap.scopes {
		if scope == '*' || scope == origin {
			return true
		}
	}
	return false
}
