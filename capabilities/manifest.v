// Declarative capability manifest parser for `vulpi.config.json` and
// `vulpi.capabilities.json`, mapping per-window, per-origin,
// per-command, path-scope, HTTP host allowlist, and remote-content /
// navigation policies into `PermissionSet` with fail-closed validation.
module capabilities

import json2
import net.urllib

// max_manifest_bytes caps the raw JSON manifest size: 1 MiB.
pub const max_manifest_bytes = 1024 * 1024

// PermissionRule is a single declarative allow or deny entry in a
// capability manifest.
pub struct PermissionRule {
pub:
	// window names the target window or `*` for any window.
	window string = '*'
	// command names the IPC command or `*`.
	command string
	// scopes holds allowed origins or path scopes for this rule.
	scopes []string
	// paths holds explicit filesystem path scopes checked for traversal.
	paths []string
	// origins holds explicit allowed webview origins merged with scopes.
	origins []string
	// expires is the Unix expiry timestamp in seconds (0 = no expiry).
	expires i64
	// effect is `allow` (default) or `deny`.
	effect string = 'allow'
}

// WindowManifest describes a window entry and its window-scoped rules.
pub struct WindowManifest {
pub:
	// id is the unique window identifier (for example `main`).
	id string
	// title is the optional display title.
	title string
	// width is the optional window width.
	width int
	// height is the optional window height.
	height int
	// url is the optional initial URL.
	url string
	// origins lists origins allowed for this window.
	origins []string
	// allow holds rules granted for this window.
	allow []PermissionRule
	// deny holds rules revoked for this window.
	deny []PermissionRule
}

// RemoteContentPolicy configures remote origin, navigation, and CSP
// restrictions. All fields fail closed by default.
pub struct RemoteContentPolicy {
pub:
	// allow_remote permits navigating to allowlisted remote HTTP(S) URLs.
	allow_remote bool
	// allow_insecure_http permits plain `http://` only for explicitly
	// allowlisted origins or loopback hosts.
	allow_insecure_http bool
	// allowed_origins holds explicit allowed origins (`https://app.example`).
	allowed_origins []string
	// navigation_allowlist holds explicit URL prefixes or origins allowed
	// for top-level navigation.
	navigation_allowlist []string
	// csp holds the Content-Security-Policy string when configured.
	csp string
}

// ManifestConfig represents a parsed `vulpi.config.json` or
// `vulpi.capabilities.json` capability manifest.
pub struct ManifestConfig {
pub:
	// app_id is the reverse-DNS application identifier.
	app_id string
	// name is the human-readable application name.
	name string
	// version is the application version string.
	version string
	// entry is the optional V entrypoint file path.
	entry string
	// windows holds per-window configuration and capability overrides.
	windows []WindowManifest
	// allow holds top-level allow rules.
	allow []PermissionRule
	// deny holds top-level deny rules.
	deny []PermissionRule
	// allowed_origins holds global allowed origins.
	allowed_origins []string
	// http_allowed_hosts holds exact host names permitted for HTTP requests.
	http_allowed_hosts []string
	// path_scopes holds global filesystem path scopes.
	path_scopes []string
	// remote holds the remote-content and navigation policy.
	remote RemoteContentPolicy
}

// load_manifest_json parses `raw` JSON (`vulpi.config.json` or
// `vulpi.capabilities.json`) into a validated `ManifestConfig`.
// Unknown/missing capability sections produce a deny-all manifest.
pub fn load_manifest_json(raw string) !ManifestConfig {
	if raw.len > max_manifest_bytes {
		return error('capabilities: manifest of ${raw.len} bytes exceeds max_manifest_bytes ${max_manifest_bytes}')
	}
	trimmed := raw.trim_space()
	if trimmed == '' || !trimmed.starts_with('{') {
		return error('capabilities: manifest must be a JSON object')
	}
	root_any := json2.decode_standard[json2.Any](trimmed) or {
		return error('capabilities: invalid manifest JSON: ${err.msg()}')
	}
	root := root_any.as_map()

	mut app_id := json_str(root, 'id')
	if app_id == '' {
		app_id = json_str(root, 'app_id')
	}
	if app_id == '' {
		app_id = json_str(root, 'identifier')
	}
	mut name := json_str(root, 'name')
	mut version := json_str(root, 'version')
	mut entry := json_str(root, 'entry')

	if app_any := root['app'] {
		app_map := app_any.as_map()
		if app_id == '' {
			app_id = json_str(app_map, 'id')
		}
		if name == '' {
			name = json_str(app_map, 'name')
		}
		if version == '' {
			version = json_str(app_map, 'version')
		}
		if entry == '' {
			entry = json_str(app_map, 'entry')
		}
	}

	mut cap_section := map[string]json2.Any{}
	if cap_any := root['capabilities'] {
		cap_section = cap_any.as_map()
	}

	mut allow_rules := parse_rules_field(root, 'allow', 'allow', '*')!
	mut deny_rules := parse_rules_field(root, 'deny', 'deny', '*')!
	if cap_section.len > 0 {
		allow_rules << parse_rules_field(cap_section, 'allow', 'allow', '*')!
		deny_rules << parse_rules_field(cap_section, 'deny', 'deny', '*')!
		for rule in parse_rules_field(cap_section, 'permissions', 'allow', '*')! {
			if rule.effect == 'deny' {
				deny_rules << rule
			} else {
				allow_rules << rule
			}
		}
	}
	for rule in parse_rules_field(root, 'permissions', 'allow', '*')! {
		if rule.effect == 'deny' {
			deny_rules << rule
		} else {
			allow_rules << rule
		}
	}

	mut windows := []WindowManifest{}
	if win_any := root['windows'] {
		for w_any in win_any.as_array() {
			wm := parse_window_manifest(w_any.as_map())!
			windows << wm
		}
	}

	mut allowed_origins := json_str_list(root, 'allowed_origins')
	allowed_origins << json_str_list(cap_section, 'allowed_origins')
	allowed_origins << json_str_list(cap_section, 'origins')

	mut http_hosts := json_str_list(root, 'http_allowed_hosts')
	http_hosts << json_str_list(cap_section, 'http_allowed_hosts')
	if http_any := cap_section['http'] {
		http_map := http_any.as_map()
		http_hosts << json_str_list(http_map, 'allowed_hosts')
		http_hosts << json_str_list(http_map, 'hosts')
	} else if http_root_any := root['http'] {
		http_map := http_root_any.as_map()
		http_hosts << json_str_list(http_map, 'allowed_hosts')
		http_hosts << json_str_list(http_map, 'hosts')
	}

	mut path_scopes := json_str_list(root, 'path_scopes')
	path_scopes << json_str_list(cap_section, 'path_scopes')
	if fs_any := cap_section['fs'] {
		fs_map := fs_any.as_map()
		path_scopes << json_str_list(fs_map, 'scopes')
		path_scopes << json_str_list(fs_map, 'paths')
	} else if fs_root_any := root['fs'] {
		fs_map := fs_root_any.as_map()
		path_scopes << json_str_list(fs_map, 'scopes')
		path_scopes << json_str_list(fs_map, 'paths')
	}

	remote := parse_remote_policy(root, cap_section, allowed_origins)

	cfg := ManifestConfig{
		app_id:             app_id
		name:               name
		version:            version
		entry:              entry
		windows:            windows
		allow:              allow_rules
		deny:               deny_rules
		allowed_origins:    dedup_strings(allowed_origins)
		http_allowed_hosts: dedup_strings(http_hosts)
		path_scopes:        dedup_strings(path_scopes)
		remote:             remote
	}
	cfg.validate()!
	return cfg
}

// validate checks every rule, path scope, HTTP host, and navigation
// allowlist entry for structural safety.
pub fn (m ManifestConfig) validate() ! {
	for w in m.windows {
		if w.id.trim_space() == '' {
			return error('capabilities: window manifest entry must have a non-empty id')
		}
		for r in w.allow {
			validate_rule(r)!
		}
		for r in w.deny {
			validate_rule(r)!
		}
	}
	for r in m.allow {
		validate_rule(r)!
	}
	for r in m.deny {
		validate_rule(r)!
	}
	for p in m.path_scopes {
		clean_path(p)!
	}
	for host in m.http_allowed_hosts {
		validate_http_host(host)!
	}
	for nav in m.remote.navigation_allowlist {
		validate_navigation_entry(nav)!
	}
}

// to_permission_set compiles the manifest rules into a deny-by-default
// `PermissionSet`. Deny rules always override allow rules.
pub fn (m ManifestConfig) to_permission_set() PermissionSet {
	mut set := new_permission_set()
	for r in m.allow {
		set.grant(rule_to_capability(r, m.allowed_origins, m.path_scopes))
	}
	for r in m.deny {
		set.revoke(rule_to_capability(r, m.allowed_origins, m.path_scopes))
	}
	for w in m.windows {
		mut win_origins := m.allowed_origins.clone()
		win_origins << w.origins
		win_origins = dedup_strings(win_origins)
		for r in w.allow {
			mut bound := r
			if bound.window == '' || bound.window == '*' {
				bound = PermissionRule{
					window:  w.id
					command: r.command
					scopes:  r.scopes
					paths:   r.paths
					origins: r.origins
					expires: r.expires
					effect:  r.effect
				}
			}
			set.grant(rule_to_capability(bound, win_origins, m.path_scopes))
		}
		for r in w.deny {
			mut bound := r
			if bound.window == '' || bound.window == '*' {
				bound = PermissionRule{
					window:  w.id
					command: r.command
					scopes:  r.scopes
					paths:   r.paths
					origins: r.origins
					expires: r.expires
					effect:  r.effect
				}
			}
			set.revoke(rule_to_capability(bound, win_origins, m.path_scopes))
		}
	}
	return set
}

// is_http_host_allowed reports whether `host` exactly matches the
// manifest HTTP host allowlist (case-insensitive, port ignored).
pub fn (m ManifestConfig) is_http_host_allowed(host string) bool {
	target := strip_port(host).to_lower()
	if target == '' {
		return false
	}
	for allowed in m.http_allowed_hosts {
		if strip_port(allowed).to_lower() == target {
			return true
		}
	}
	return false
}

// is_origin_allowed reports whether `origin` is permitted by the
// manifest's `allowed_origins` or `remote.allowed_origins`.
pub fn (m ManifestConfig) is_origin_allowed(origin string) bool {
	trimmed := origin.trim_space()
	if trimmed == '' {
		return false
	}
	for allowed in m.allowed_origins {
		if allowed == '*' || allowed == trimmed {
			return true
		}
	}
	for allowed in m.remote.allowed_origins {
		if allowed == '*' || allowed == trimmed {
			return true
		}
	}
	return false
}

// is_navigation_allowed reports whether a top-level navigation to `url`
// is allowed under the manifest's remote-content and navigation policy.
// `javascript:`, `data:`, `vbscript:`, null bytes, and embedded
// credentials are always denied. `vulpi://` local app URLs are allowed.
pub fn (m ManifestConfig) is_navigation_allowed(url string) bool {
	trimmed := url.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return false
	}
	lower := trimmed.to_lower()
	if lower.starts_with('javascript:') || lower.starts_with('data:')
		|| lower.starts_with('vbscript:') {
		return false
	}
	parsed := urllib.parse(trimmed) or { return false }
	if has_url_credentials(trimmed) {
		return false
	}
	scheme := parsed.scheme.to_lower()
	if scheme == 'vulpi' {
		return true
	}
	if scheme == 'file' {
		return matches_navigation_allowlist(trimmed, m.remote.navigation_allowlist)
			|| m.is_origin_allowed('file://')
	}
	if scheme == 'http' || scheme == 'https' {
		if !m.remote.allow_remote {
			return false
		}
		host := strip_port(parsed.host).to_lower()
		is_loopback := host == 'localhost' || host == '127.0.0.1'
		if scheme == 'http' && !m.remote.allow_insecure_http && !is_loopback {
			return false
		}
		if matches_navigation_allowlist(trimmed, m.remote.navigation_allowlist) {
			return true
		}
		origin := '${scheme}://${parsed.host}'
		return m.is_origin_allowed(origin)
	}
	return false
}

// rule_to_capability converts a `PermissionRule` into a `Capability`.
fn rule_to_capability(r PermissionRule, default_origins []string, default_paths []string) Capability {
	mut scopes := []string{}
	scopes << r.scopes
	scopes << r.origins
	scopes << r.paths
	if scopes.len == 0 {
		scopes << default_origins
		scopes << default_paths
	}
	return Capability{
		window:  if r.window == '' { '*' } else { r.window }
		command: r.command
		scopes:  dedup_strings(scopes)
		expires: r.expires
	}
}

// validate_rule checks one `PermissionRule` for structural validity.
fn validate_rule(r PermissionRule) ! {
	if r.command.trim_space() == '' {
		return error('capabilities: permission rule command must not be empty')
	}
	if r.effect != '' && r.effect != 'allow' && r.effect != 'deny' {
		return error('capabilities: invalid permission effect "${r.effect}"')
	}
	if r.expires < 0 {
		return error('capabilities: permission expires must be non-negative')
	}
	for p in r.paths {
		clean_path(p)!
	}
}

// validate_http_host ensures an HTTP allowlist entry is a clean host name.
fn validate_http_host(host string) ! {
	trimmed := host.trim_space()
	if trimmed == '' {
		return error('capabilities: http allowed host must not be empty')
	}
	if trimmed.contains('://') || trimmed.contains('/') || trimmed.contains('*')
		|| trimmed.contains('@') || trimmed.contains(' ') || trimmed.contains('\0') {
		return error('capabilities: invalid http allowed host "${host}"')
	}
}

// validate_navigation_entry ensures a navigation allowlist entry is safe.
fn validate_navigation_entry(nav string) ! {
	trimmed := nav.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return error('capabilities: navigation allowlist entry must not be empty')
	}
	lower := trimmed.to_lower()
	if lower.starts_with('javascript:') || lower.starts_with('data:')
		|| lower.starts_with('vbscript:') {
		return error('capabilities: dangerous scheme in navigation allowlist "${nav}"')
	}
}

// parse_window_manifest parses one element of `windows`.
fn parse_window_manifest(m map[string]json2.Any) !WindowManifest {
	mut id := json_str(m, 'id')
	if id == '' {
		id = json_str(m, 'label')
	}
	default_win := if id == '' { '*' } else { id }
	mut allow_rules := parse_rules_field(m, 'allow', 'allow', default_win)!
	mut deny_rules := parse_rules_field(m, 'deny', 'deny', default_win)!
	for rule in parse_rules_field(m, 'permissions', 'allow', default_win)! {
		if rule.effect == 'deny' {
			deny_rules << rule
		} else {
			allow_rules << rule
		}
	}
	return WindowManifest{
		id:      id
		title:   json_str(m, 'title')
		width:   json_int(m, 'width')
		height:  json_int(m, 'height')
		url:     json_str(m, 'url')
		origins: json_str_list(m, 'origins')
		allow:   allow_rules
		deny:    deny_rules
	}
}

// parse_rules_field parses an array of rule objects (or command strings)
// under `key` in `m`.
fn parse_rules_field(m map[string]json2.Any, key string, default_effect string, default_window string) ![]PermissionRule {
	val := m[key] or { return []PermissionRule{} }
	mut out := []PermissionRule{}
	for item in val.as_array() {
		match item {
			string {
				out << PermissionRule{
					window:  default_window
					command: item
					effect:  default_effect
				}
			}
			map[string]json2.Any {
				obj := item.as_map()
				mut win := json_str(obj, 'window')
				if win == '' {
					win = default_window
				}
				mut eff := json_str(obj, 'effect')
				if eff == '' {
					eff = default_effect
				}
				scopes := json_str_list(obj, 'scopes')
				paths := json_str_list(obj, 'paths')
				origins := json_str_list(obj, 'origins')
				exp := json_i64(obj, 'expires')
				cmds := json_str_list(obj, 'commands')
				if cmds.len > 0 {
					for c in cmds {
						out << PermissionRule{
							window:  win
							command: c
							scopes:  scopes
							paths:   paths
							origins: origins
							expires: exp
							effect:  eff
						}
					}
				} else {
					out << PermissionRule{
						window:  win
						command: json_str(obj, 'command')
						scopes:  scopes
						paths:   paths
						origins: origins
						expires: exp
						effect:  eff
					}
				}
			}
			else {
				return error('capabilities: invalid permission rule entry in "${key}"')
			}
		}
	}
	return out
}

// parse_remote_policy extracts remote-content & navigation rules.
fn parse_remote_policy(root map[string]json2.Any, cap map[string]json2.Any, base_origins []string) RemoteContentPolicy {
	mut rmap := map[string]json2.Any{}
	if v := cap['remote'] {
		rmap = v.as_map()
	} else if v := cap['remote_content'] {
		rmap = v.as_map()
	} else if v := root['remote'] {
		rmap = v.as_map()
	} else if v := root['remote_content'] {
		rmap = v.as_map()
	} else if v := root['security'] {
		sec := v.as_map()
		if rv := sec['remote'] {
			rmap = rv.as_map()
		}
	}
	mut nav := json_str_list(root, 'navigation_allowlist')
	nav << json_str_list(cap, 'navigation_allowlist')
	nav << json_str_list(cap, 'navigation')
	nav << json_str_list(rmap, 'navigation_allowlist')
	mut origins := base_origins.clone()
	origins << json_str_list(rmap, 'allowed_origins')
	mut csp := json_str(rmap, 'csp')
	if csp == '' {
		csp = json_str(root, 'csp')
	}
	if csp == '' {
		if sec_any := root['security'] {
			csp = json_str(sec_any.as_map(), 'csp')
		}
	}
	return RemoteContentPolicy{
		allow_remote:         json_bool(rmap, 'allow_remote')
		allow_insecure_http:  json_bool(rmap, 'allow_insecure_http')
		allowed_origins:      dedup_strings(origins)
		navigation_allowlist: dedup_strings(nav)
		csp:                  csp
	}
}

// matches_navigation_allowlist checks if `url` equals or shares a clean
// origin/path prefix with an entry in `allowlist`.
fn matches_navigation_allowlist(url string, allowlist []string) bool {
	for entry in allowlist {
		t := entry.trim_space()
		if t == '' {
			continue
		}
		if url == t {
			return true
		}
		if t.ends_with('/') && url.starts_with(t) {
			return true
		}
		if url.starts_with('${t}/') || url.starts_with('${t}?') {
			return true
		}
	}
	return false
}

// has_url_credentials reports whether `url` embeds `@` inside authority.
fn has_url_credentials(url string) bool {
	idx := url.index('://') or { return false }
	rest := url[idx + 3..]
	mut end := rest.len
	for i, ch in rest {
		if ch == `/` || ch == `?` || ch == `#` {
			end = i
			break
		}
	}
	return rest[..end].contains('@')
}

// strip_port removes `:port` from a host string, keeping IPv6 brackets.
fn strip_port(host string) string {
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

// json_str safely reads a string value from a `json2.Any` map.
fn json_str(m map[string]json2.Any, key string) string {
	v := m[key] or { return '' }
	return match v {
		string { v }
		else { '' }
	}
}

// json_int safely reads an int value from a `json2.Any` map.
fn json_int(m map[string]json2.Any, key string) int {
	v := m[key] or { return 0 }
	return v.int()
}

// json_i64 safely reads an i64 value from a `json2.Any` map.
fn json_i64(m map[string]json2.Any, key string) i64 {
	v := m[key] or { return 0 }
	return v.i64()
}

// json_bool safely reads a bool value from a `json2.Any` map.
fn json_bool(m map[string]json2.Any, key string) bool {
	v := m[key] or { return false }
	return match v {
		bool { v }
		else { false }
	}
}

// json_str_list safely reads a string array from a `json2.Any` map.
fn json_str_list(m map[string]json2.Any, key string) []string {
	v := m[key] or { return []string{} }
	mut out := []string{}
	for item in v.as_array() {
		if item is string {
			out << item
		}
	}
	return out
}

// dedup_strings returns non-empty strings preserving first-seen order.
fn dedup_strings(items []string) []string {
	mut seen := map[string]bool{}
	mut out := []string{}
	for item in items {
		if item == '' || item in seen {
			continue
		}
		seen[item] = true
		out << item
	}
	return out
}
