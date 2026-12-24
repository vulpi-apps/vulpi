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
	// dev_origins holds development-only origins permitted only in non-release
	// builds when matching the active devUrl (`DEV-8`).
	dev_origins []string
	// expires is the Unix expiry timestamp in seconds (0 = no expiry).
	expires i64
	// effect is `allow` (default) or `deny`.
	effect string = 'allow'
	// allowed_roots restricts named filesystem roots for `opener.*` or `fs.*` rules.
	allowed_roots []string
	// allowed_paths restricts path scopes for `opener.open_path` / `opener.reveal_in_dir`.
	allowed_paths []string
	// allowed_url_schemes restricts URL schemes for `opener.open_url`.
	allowed_url_schemes []string
	// allowed_url_hosts restricts exact hostnames for `opener.open_url`.
	allowed_url_hosts []string
	// allowed_labels restricts target window labels for `window.create`.
	allowed_labels []string
	// allowed_urls restricts target window URLs or route prefixes for `window.create`.
	allowed_urls []string
	// require_grant requires an explicit `GrantRegistry` grant for named-root access.
	require_grant bool
	// platforms optionally restricts this rule to specific OS targets
	// (`linux`, `macos`, `windows`, `android`, `ios`, `desktop`, `mobile`).
	platforms []string
	// set references a named permission set or plugin default set (`fs:default`).
	set string
}

// WindowCreatePolicy restricts which window labels and URLs a page may create
// via `window.create`. Empty lists deny by default.
pub struct WindowCreatePolicy {
pub:
	// allowed_labels lists permitted window labels (exact match, `*`, or `prefix*`).
	allowed_labels []string
	// allowed_urls lists permitted URLs or prefixes (exact match, `*`, or `prefix*`).
	allowed_urls []string
}

// is_label_allowed reports whether `label` is permitted by `p.allowed_labels`.
pub fn (p WindowCreatePolicy) is_label_allowed(label string) bool {
	target := label.trim_space()
	if target == '' || target.contains('\0') {
		return false
	}
	for pattern in p.allowed_labels {
		pat := pattern.trim_space()
		if pat == '' {
			continue
		}
		if pat == '*' || pat == target {
			return true
		}
		if pat.ends_with('*') && target.starts_with(pat[..pat.len - 1]) {
			return true
		}
	}
	return false
}

// is_url_allowed reports whether `url` is permitted by `p.allowed_urls`.
// Dangerous schemes (`javascript:`, `data:`, `vbscript:`) and NUL bytes are always denied.
pub fn (p WindowCreatePolicy) is_url_allowed(url string) bool {
	target := url.trim_space()
	if target == '' || target.contains('\0') {
		return false
	}
	lower := target.to_lower()
	if lower.starts_with('javascript:') || lower.starts_with('data:')
		|| lower.starts_with('vbscript:') {
		return false
	}
	for pattern in p.allowed_urls {
		pat := pattern.trim_space()
		if pat == '' {
			continue
		}
		if pat == '*' || pat == target {
			return true
		}
		if pat.ends_with('*') && target.starts_with(pat[..pat.len - 1]) {
			return true
		}
		if pat.ends_with('/') && target.starts_with(pat) {
			return true
		}
		if target.starts_with('${pat}/') || target.starts_with('${pat}?')
			|| target.starts_with('${pat}#') {
			return true
		}
	}
	return false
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
	// dev_origins lists development-only origins permitted for this window only
	// in non-release builds when matching the active devUrl (`DEV-8`).
	dev_origins []string
	// allow holds rules granted for this window.
	allow []PermissionRule
	// deny holds rules revoked for this window.
	deny []PermissionRule
	// platforms optionally restricts this window capability block to specific OS targets.
	platforms []string
	// permission_sets lists named manifest or plugin permission sets applied to this window.
	permission_sets []string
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

// OpenerPolicy configures per-command allowlists for `opener.*` operations
// (`opener.open_url`, `opener.open_path`, `opener.reveal_in_dir`).
pub struct OpenerPolicy {
pub:
	// allowed_roots restricts named filesystem roots permitted for opener paths.
	allowed_roots []string
	// allowed_paths restricts relative or canonical path prefixes permitted for opener paths.
	allowed_paths []string
	// allowed_url_schemes restricts URL schemes permitted for `opener.open_url`.
	allowed_url_schemes []string
	// allowed_url_hosts restricts exact hostnames permitted for `opener.open_url`.
	allowed_url_hosts []string
}

// FsPolicy configures filesystem path scopes and explicit named-root grant
// controls parsed from the `fs` manifest section.
pub struct FsPolicy {
pub:
	// scopes holds declared filesystem path scopes.
	scopes []string
	// paths holds additional declared filesystem path scopes.
	paths []string
	// require_grant_for_named_roots enforces dynamic `GrantRegistry` checks
	// for all named-root operations when true.
	require_grant_for_named_roots bool
	// allow_named_root_writes permits writes inside named roots without a dynamic
	// `GrantRegistry` grant unless overridden by `read_only_roots` or `grant_required_roots`.
	allow_named_root_writes bool
	// writable_roots lists named roots explicitly permitted for writes.
	writable_roots []string
	// read_only_roots lists named roots restricted to read-only access.
	read_only_roots []string
	// grant_required_roots lists named roots that always require a dynamic `GrantRegistry` grant.
	grant_required_roots []string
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
	// dev_origins holds global development-only origins allowed only in
	// non-release builds when matching the active devUrl (`DEV-8`).
	dev_origins []string
	// dev_url holds the configured development server URL (`devUrl` / `build.devUrl`).
	dev_url string
	// http_allowed_hosts holds exact host names permitted for HTTP requests.
	http_allowed_hosts []string
	// path_scopes holds global filesystem path scopes.
	path_scopes []string
	// remote holds the remote-content and navigation policy.
	remote RemoteContentPolicy
	// opener holds global opener scope restrictions.
	opener OpenerPolicy
	// window_create holds global window creation label/URL allowlists.
	window_create WindowCreatePolicy
	// fs holds explicit filesystem scope and named-root grant controls.
	fs FsPolicy
	// platforms optionally restricts the entire capability manifest to specific OS targets.
	platforms []string
	// permission_sets holds named reusable permission sets declared in the manifest.
	permission_sets map[string]NamedPermissionSet
	// use_permission_sets lists top-level named or plugin permission sets applied globally.
	use_permission_sets []string
}

// PermissionSetOptions controls optional manifest compilation behavior (`DEV-8`).
@[params]
pub struct PermissionSetOptions {
pub:
	// include_dev_origins includes `dev_origins` in non-release builds when true.
	include_dev_origins bool
	// active_dev_origin restricts included `dev_origins` to those matching this
	// active dev server origin (e.g. `http://localhost:5173`).
	active_dev_origin string
	// target_platform overrides the resolved target platform (`linux`, `macos`,
	// `windows`, `android`, `ios`). Empty defaults to `current_platform_name()`.
	target_platform string
}

fn is_release_build() bool {
	$if prod || vulpi_release ? {
		return true
	}
	return false
}

fn sanitize_manifest_json_error(_raw_err string) string {
	// Omit raw JSON/secret snippets from x.json2 decode errors (V-6).
	return 'malformed JSON syntax'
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
		return error('capabilities: invalid manifest JSON: ${sanitize_manifest_json_error(err.msg())}')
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

	mut dev_origins := json_str_list(root, 'dev_origins')
	dev_origins << json_str_list(cap_section, 'dev_origins')

	mut dev_url := json_str(root, 'devUrl')
	if dev_url == '' {
		dev_url = json_str(root, 'dev_url')
	}
	if dev_url == '' {
		if build_any := root['build'] {
			build_map := build_any.as_map()
			dev_url = json_str(build_map, 'devUrl')
			if dev_url == '' {
				dev_url = json_str(build_map, 'dev_url')
			}
		}
	}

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
	fs_policy := parse_fs_policy(root, cap_section)
	path_scopes << fs_policy.scopes
	path_scopes << fs_policy.paths

	opener_policy := parse_opener_policy(root, cap_section)
	window_create_policy := parse_window_create_policy(root, cap_section)
	remote := parse_remote_policy(root, cap_section, allowed_origins)

	mut root_platforms := json_str_list(root, 'platforms')
	root_platforms << json_str_list(cap_section, 'platforms')
	mut perm_sets := parse_named_permission_sets(root)!
	for k, v in parse_named_permission_sets(cap_section)! {
		perm_sets[k] = v
	}
	mut use_sets := json_str_list(root, 'sets')
	use_sets << json_str_list(cap_section, 'sets')
	use_sets << json_str_list(cap_section, 'use_permission_sets')
	if root_ps := root['permission_sets'] {
		if root_ps is []json2.Any {
			use_sets << json_str_list(root, 'permission_sets')
		}
	}
	if cap_ps := cap_section['permission_sets'] {
		if cap_ps is []json2.Any {
			use_sets << json_str_list(cap_section, 'permission_sets')
		}
	}

	cfg := ManifestConfig{
		app_id:              app_id
		name:                name
		version:             version
		entry:               entry
		windows:             windows
		allow:               allow_rules
		deny:                deny_rules
		allowed_origins:     dedup_strings(allowed_origins)
		dev_origins:         dedup_strings(dev_origins)
		dev_url:             dev_url.trim_space()
		http_allowed_hosts:  dedup_strings(http_hosts)
		path_scopes:         dedup_strings(path_scopes)
		remote:              remote
		opener:              opener_policy
		window_create:       window_create_policy
		fs:                  fs_policy
		platforms:           dedup_strings(root_platforms)
		permission_sets:     perm_sets
		use_permission_sets: dedup_strings(use_sets)
	}
	cfg.validate()!
	return cfg
}

// validate checks every rule, path scope, HTTP host, platform filter,
// permission set reference, and navigation allowlist entry for structural safety.
pub fn (m ManifestConfig) validate() ! {
	validate_platforms(m.platforms)!
	for set_name, ps in m.permission_sets {
		if set_name.trim_space() == '' {
			return error('capabilities: permission_sets key must not be empty')
		}
		validate_platforms(ps.platforms)!
		for r in ps.allow {
			validate_rule(r)!
			m.validate_rule_set_ref(r)!
		}
		for r in ps.deny {
			validate_rule(r)!
			m.validate_rule_set_ref(r)!
		}
		for ref_name in ps.sets {
			m.validate_permission_set_reference(ref_name)!
		}
		mut visiting := map[string]bool{}
		m.detect_permission_set_cycle(set_name, mut visiting)!
	}
	for ref_name in m.use_permission_sets {
		m.validate_permission_set_reference(ref_name)!
	}
	for w in m.windows {
		if w.id.trim_space() == '' {
			return error('capabilities: window manifest entry must have a non-empty id')
		}
		validate_platforms(w.platforms)!
		for ref_name in w.permission_sets {
			m.validate_permission_set_reference(ref_name)!
		}
		for o in w.dev_origins {
			validate_dev_origin(o)!
		}
		for r in w.allow {
			validate_rule(r)!
			m.validate_rule_set_ref(r)!
		}
		for r in w.deny {
			validate_rule(r)!
			m.validate_rule_set_ref(r)!
		}
	}
	for o in m.dev_origins {
		validate_dev_origin(o)!
	}
	for r in m.allow {
		validate_rule(r)!
		m.validate_rule_set_ref(r)!
	}
	for r in m.deny {
		validate_rule(r)!
		m.validate_rule_set_ref(r)!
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
	validate_opener_policy(m.opener)!
	validate_window_create_policy(m.window_create)!
	validate_fs_policy(m.fs)!
}

// to_permission_set compiles the manifest rules into a deny-by-default
// `PermissionSet`. Deny rules always override allow rules.
// `dev_origins` are ignored unless opted in via `to_permission_set_with_options`
// in a non-release build (`DEV-8`).
pub fn (m ManifestConfig) to_permission_set() PermissionSet {
	return m.to_permission_set_with_options(PermissionSetOptions{})
}

// to_permission_set_with_options compiles the manifest rules into a deny-by-default
// `PermissionSet`. Release builds (`-prod` or `-d vulpi_release`) always ignore
// `dev_origins` regardless of `opts` (`DEV-8`).
pub fn (m ManifestConfig) to_permission_set_with_options(opts PermissionSetOptions) PermissionSet {
	return m.to_permission_set_internal(opts, is_release_build())
}

fn (m ManifestConfig) to_permission_set_internal(opts PermissionSetOptions, release bool) PermissionSet {
	target_platform := if opts.target_platform.trim_space() != '' {
		normalize_platform_name(opts.target_platform) or { return new_permission_set() }
	} else {
		current_platform_name()
	}
	if !platform_matches(m.platforms, target_platform) {
		return new_permission_set()
	}
	allow_dev := !release && (opts.include_dev_origins || opts.active_dev_origin.trim_space() != '')
	active_dev := opts.active_dev_origin.trim_space().trim_right('/')
	mut base_origins := m.allowed_origins.clone()
	if allow_dev {
		base_origins << filter_dev_origins(m.dev_origins, active_dev)
		base_origins = dedup_strings(base_origins)
	}
	mut set := new_permission_set()
	top_allow, top_deny := m.expand_rules_and_sets(m.allow, m.deny, m.use_permission_sets,
		'*', target_platform)
	for r in top_allow {
		if cap := rule_to_capability_opt(r, base_origins, m.path_scopes, allow_dev, active_dev) {
			set.grant(cap)
		}
	}
	for r in top_deny {
		if cap := rule_to_capability_opt(r, base_origins, m.path_scopes, allow_dev, active_dev) {
			set.revoke(cap)
		}
	}
	for w in m.windows {
		if !platform_matches(w.platforms, target_platform) {
			continue
		}
		mut win_origins := base_origins.clone()
		win_origins << w.origins
		if allow_dev {
			win_origins << filter_dev_origins(w.dev_origins, active_dev)
		}
		win_origins = dedup_strings(win_origins)
		win_allow, win_deny := m.expand_rules_and_sets(w.allow, w.deny, w.permission_sets,
			w.id, target_platform)
		for r in win_allow {
			mut bound := bind_rule_to_window(r, w.id)
			if cap := rule_to_capability_opt(bound, win_origins, m.path_scopes, allow_dev,
				active_dev) {
				set.grant(cap)
			}
		}
		for r in win_deny {
			mut bound := bind_rule_to_window(r, w.id)
			if cap := rule_to_capability_opt(bound, win_origins, m.path_scopes, allow_dev,
				active_dev) {
				set.revoke(cap)
			}
		}
	}
	return set
}

// resolve_window_permissions resolves all platform-filtered permission sets and
// rules for each declared window (plus top-level `*` when present) into flat
// `ResolvedWindowPermissions` entries for inspection and `vulpi check`.
pub fn (m ManifestConfig) resolve_window_permissions(opts PermissionSetOptions) ![]ResolvedWindowPermissions {
	m.validate()!
	target_platform := if opts.target_platform.trim_space() != '' {
		normalize_platform_name(opts.target_platform)!
	} else {
		current_platform_name()
	}
	pset := m.to_permission_set_with_options(PermissionSetOptions{
		...opts
		target_platform: target_platform
	})
	mut window_order := []string{}
	for w in m.windows {
		if platform_matches(w.platforms, target_platform) && w.id !in window_order {
			window_order << w.id
		}
	}
	for c in pset.allow {
		if c.window !in window_order {
			window_order << c.window
		}
	}
	for c in pset.deny {
		if c.window !in window_order {
			window_order << c.window
		}
	}
	mut out := []ResolvedWindowPermissions{cap: window_order.len}
	for win in window_order {
		mut allows := []Capability{}
		mut denies := []Capability{}
		for c in pset.allow {
			if c.window == win || (win != '*' && c.window == '*') {
				allows << c
			}
		}
		for c in pset.deny {
			if c.window == win || (win != '*' && c.window == '*') {
				denies << c
			}
		}
		out << ResolvedWindowPermissions{
			window:   win
			platform: target_platform
			allow:    allows
			deny:     denies
		}
	}
	return out
}

// flatten_for_platform resolves all `permission_sets`, plugin default sets, and
// `platforms` filters for `target_platform`, returning a flat `ManifestConfig`
// whose `allow`/`deny` and `windows[].allow`/`deny` contain only concrete rules.
pub fn (m ManifestConfig) flatten_for_platform(target_platform string) !ManifestConfig {
	m.validate()!
	norm_plat := if target_platform.trim_space() != '' {
		normalize_platform_name(target_platform)!
	} else {
		current_platform_name()
	}
	if !platform_matches(m.platforms, norm_plat) {
		return ManifestConfig{
			app_id:             m.app_id
			name:               m.name
			version:            m.version
			entry:              m.entry
			allowed_origins:    m.allowed_origins.clone()
			dev_origins:        m.dev_origins.clone()
			dev_url:            m.dev_url
			http_allowed_hosts: m.http_allowed_hosts.clone()
			path_scopes:        m.path_scopes.clone()
			remote:             m.remote
			opener:             m.opener
			window_create:      m.window_create
			fs:                 m.fs
		}
	}
	top_allow, top_deny := m.expand_rules_and_sets(m.allow, m.deny, m.use_permission_sets,
		'*', norm_plat)
	mut flat_windows := []WindowManifest{}
	for w in m.windows {
		if !platform_matches(w.platforms, norm_plat) {
			continue
		}
		w_allow, w_deny := m.expand_rules_and_sets(w.allow, w.deny, w.permission_sets,
			w.id, norm_plat)
		flat_windows << WindowManifest{
			id:          w.id
			title:       w.title
			width:       w.width
			height:      w.height
			url:         w.url
			origins:     w.origins.clone()
			dev_origins: w.dev_origins.clone()
			allow:       w_allow
			deny:        w_deny
		}
	}
	return ManifestConfig{
		app_id:             m.app_id
		name:               m.name
		version:            m.version
		entry:              m.entry
		windows:            flat_windows
		allow:              top_allow
		deny:               top_deny
		allowed_origins:    m.allowed_origins.clone()
		dev_origins:        m.dev_origins.clone()
		dev_url:            m.dev_url
		http_allowed_hosts: m.http_allowed_hosts.clone()
		path_scopes:        m.path_scopes.clone()
		remote:             m.remote
		opener:             m.opener
		window_create:      m.window_create
		fs:                 m.fs
	}
}

fn bind_rule_to_window(r PermissionRule, win_id string) PermissionRule {
	if r.window != '' && r.window != '*' {
		return r
	}
	return PermissionRule{
		...r
		window: win_id
	}
}

fn (m ManifestConfig) validate_permission_set_reference(raw_name string) ! {
	name := raw_name.trim_space()
	if name == '' {
		return error('capabilities: permission set reference must not be empty')
	}
	lookup_name := if name.starts_with('set:') { name['set:'.len..] } else { name }
	if lookup_name in m.permission_sets || name in m.permission_sets {
		return
	}
	if _ := lookup_plugin_permission_set(name) {
		return
	}
	return error('capabilities: unknown permission set "${raw_name}"')
}

fn (m ManifestConfig) validate_rule_set_ref(r PermissionRule) ! {
	if r.set.trim_space() != '' {
		m.validate_permission_set_reference(r.set)!
		return
	}
	cmd := r.command.trim_space()
	if cmd == '' {
		return
	}
	if cmd in m.permission_sets {
		return
	}
	if _ := lookup_plugin_permission_set(cmd) {
		return
	}
	if is_plugin_set_syntax(cmd) {
		return error('capabilities: unknown permission set "${cmd}"')
	}
}

fn (m ManifestConfig) detect_permission_set_cycle(set_name string, mut visiting map[string]bool) ! {
	if visiting[set_name] {
		return error('capabilities: circular permission_sets reference involving "${set_name}"')
	}
	ps := m.permission_sets[set_name] or { return }
	visiting[set_name] = true
	for child in ps.sets {
		clean := if child.starts_with('set:') { child['set:'.len..] } else { child.trim_space() }
		if clean in m.permission_sets {
			m.detect_permission_set_cycle(clean, mut visiting)!
		}
	}
	visiting.delete(set_name)
}

fn (m ManifestConfig) resolve_single_set_rules(raw_name string, fallback_win string, base_rule PermissionRule, target_platform string, mut seen map[string]bool) ([]PermissionRule, []PermissionRule) {
	mut allows := []PermissionRule{}
	mut denies := []PermissionRule{}
	name := raw_name.trim_space()
	if name == '' || seen[name] {
		return allows, denies
	}
	seen[name] = true
	defer { seen.delete(name) }
	lookup_name := if name.starts_with('set:') { name['set:'.len..] } else { name }
	if ps := m.permission_sets[lookup_name] {
		if !platform_matches(ps.platforms, target_platform) {
			return allows, denies
		}
		for child in ps.sets {
			ca, cd := m.resolve_single_set_rules(child, fallback_win, base_rule, target_platform, mut
				seen)
			allows << ca
			denies << cd
		}
		for r in ps.allow {
			if !platform_matches(r.platforms, target_platform) {
				continue
			}
			ea, ed := m.expand_single_rule(r, fallback_win, target_platform, mut seen)
			allows << ea
			denies << ed
		}
		for r in ps.deny {
			if !platform_matches(r.platforms, target_platform) {
				continue
			}
			ea, ed := m.expand_single_rule(r, fallback_win, target_platform, mut seen)
			for item in ea {
				denies << PermissionRule{
					...item
					effect: 'deny'
				}
			}
			denies << ed
		}
		return allows, denies
	}
	if pset := lookup_plugin_permission_set(name) {
		if !platform_matches(pset.platforms, target_platform) {
			return allows, denies
		}
		eff := if base_rule.effect == 'deny' { 'deny' } else { 'allow' }
		win := if base_rule.window != '' && base_rule.window != '*' {
			base_rule.window
		} else {
			fallback_win
		}
		for cmd in pset.commands {
			expanded := PermissionRule{
				...base_rule
				window:    win
				command:   cmd
				effect:    eff
				set:       ''
				platforms: []string{}
			}
			if eff == 'deny' {
				denies << expanded
			} else {
				allows << expanded
			}
		}
	}
	return allows, denies
}

fn (m ManifestConfig) expand_single_rule(r PermissionRule, fallback_win string, target_platform string, mut seen map[string]bool) ([]PermissionRule, []PermissionRule) {
	if !platform_matches(r.platforms, target_platform) {
		return []PermissionRule{}, []PermissionRule{}
	}
	if r.set.trim_space() != '' {
		return m.resolve_single_set_rules(r.set, fallback_win, r, target_platform, mut seen)
	}
	cmd := r.command.trim_space()
	if cmd != '' {
		lookup_name := if cmd.starts_with('set:') { cmd['set:'.len..] } else { cmd }
		if lookup_name in m.permission_sets || lookup_plugin_permission_set(cmd) != none {
			return m.resolve_single_set_rules(cmd, fallback_win, r, target_platform, mut seen)
		}
	}
	clean_rule := PermissionRule{
		...r
		platforms: []string{}
	}
	if clean_rule.effect == 'deny' {
		return []PermissionRule{}, [clean_rule]
	}
	return [clean_rule], []PermissionRule{}
}

fn (m ManifestConfig) expand_rules_and_sets(allow_rules []PermissionRule, deny_rules []PermissionRule, set_refs []string, fallback_win string, target_platform string) ([]PermissionRule, []PermissionRule) {
	mut out_allow := []PermissionRule{}
	mut out_deny := []PermissionRule{}
	mut seen := map[string]bool{}
	for set_name in set_refs {
		sa, sd := m.resolve_single_set_rules(set_name, fallback_win, PermissionRule{
			window: fallback_win
			effect: 'allow'
		}, target_platform, mut seen)
		out_allow << sa
		out_deny << sd
	}
	for r in allow_rules {
		ea, ed := m.expand_single_rule(r, fallback_win, target_platform, mut seen)
		out_allow << ea
		out_deny << ed
	}
	for r in deny_rules {
		ea, ed := m.expand_single_rule(PermissionRule{
			...r
			effect: 'deny'
		}, fallback_win, target_platform, mut seen)
		for item in ea {
			out_deny << PermissionRule{
				...item
				effect: 'deny'
			}
		}
		out_deny << ed
	}
	return out_allow, out_deny
}

// active_dev_origins_for returns all `dev_origins` declared across the manifest
// matching `active_dev_origin` in non-release builds (`[]` in release builds).
pub fn (m ManifestConfig) active_dev_origins_for(active_dev_origin string) []string {
	if is_release_build() {
		return []string{}
	}
	norm := active_dev_origin.trim_space().trim_right('/')
	if norm == '' {
		return []string{}
	}
	mut all := []string{}
	all << filter_dev_origins(m.dev_origins, norm)
	for r in m.allow {
		all << filter_dev_origins(r.dev_origins, norm)
	}
	for w in m.windows {
		all << filter_dev_origins(w.dev_origins, norm)
		for r in w.allow {
			all << filter_dev_origins(r.dev_origins, norm)
		}
	}
	return dedup_strings(all)
}

fn filter_dev_origins(raw []string, active_dev string) []string {
	mut out := []string{}
	for o in raw {
		t := o.trim_space().trim_right('/')
		if t == '' {
			continue
		}
		if active_dev != '' && t != active_dev {
			continue
		}
		out << t
	}
	return dedup_strings(out)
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

// opener_policy_for resolves the merged `OpenerPolicy` applicable to
// `command` and `window`, combining top-level `m.opener` with matching
// `allow` rules.
pub fn (m ManifestConfig) opener_policy_for(command string, window string) OpenerPolicy {
	mut roots := m.opener.allowed_roots.clone()
	mut paths := m.opener.allowed_paths.clone()
	mut schemes := m.opener.allowed_url_schemes.clone()
	mut hosts := m.opener.allowed_url_hosts.clone()
	for r in m.allow {
		if opener_rule_matches(r, command, window) {
			roots << r.allowed_roots
			paths << r.allowed_paths
			schemes << r.allowed_url_schemes
			hosts << r.allowed_url_hosts
		}
	}
	for w in m.windows {
		if w.id != '*' && window != '' && window != '*' && w.id != window {
			continue
		}
		for r in w.allow {
			mut eff_win := r.window
			if eff_win == '' || eff_win == '*' {
				eff_win = w.id
			}
			if opener_rule_matches_window(r, command, window, eff_win) {
				roots << r.allowed_roots
				paths << r.allowed_paths
				schemes << r.allowed_url_schemes
				hosts << r.allowed_url_hosts
			}
		}
	}
	return OpenerPolicy{
		allowed_roots:       dedup_strings(roots)
		allowed_paths:       dedup_strings(paths)
		allowed_url_schemes: dedup_strings(schemes)
		allowed_url_hosts:   dedup_strings(hosts)
	}
}

// window_create_policy_for resolves the merged `WindowCreatePolicy` applicable
// to `window`, combining top-level `m.window_create` with matching `window.create`
// allow rules across top-level `allow` and per-window `windows[].allow`.
pub fn (m ManifestConfig) window_create_policy_for(window string) WindowCreatePolicy {
	mut labels := m.window_create.allowed_labels.clone()
	mut urls := m.window_create.allowed_urls.clone()
	for r in m.allow {
		if window_create_rule_matches(r, window, r.window) {
			labels << r.allowed_labels
			urls << r.allowed_urls
		}
	}
	for w in m.windows {
		if w.id != '*' && window != '' && window != '*' && w.id != window {
			continue
		}
		for r in w.allow {
			mut eff_win := r.window
			if eff_win == '' || eff_win == '*' {
				eff_win = w.id
			}
			if window_create_rule_matches(r, window, eff_win) {
				labels << r.allowed_labels
				urls << r.allowed_urls
			}
		}
	}
	return WindowCreatePolicy{
		allowed_labels: dedup_strings(labels)
		allowed_urls:   dedup_strings(urls)
	}
}

fn window_create_rule_matches(r PermissionRule, window string, rule_window string) bool {
	if r.effect == 'deny' {
		return false
	}
	w_ok := rule_window == '' || rule_window == '*' || window == '' || window == '*'
		|| rule_window == window
	if !w_ok {
		return false
	}
	return r.command == 'window.create' || r.command == 'window.*' || r.command == '*'
}

// is_fs_root_writable reports whether named root `root_name` allows writes
// according to `m.fs`.
pub fn (m ManifestConfig) is_fs_root_writable(root_name string) bool {
	norm := normalize_root_token(root_name)
	if norm == '' {
		return false
	}
	for ro in m.fs.read_only_roots {
		if normalize_root_token(ro) == norm {
			return false
		}
	}
	for rw in m.fs.writable_roots {
		if normalize_root_token(rw) == norm {
			return true
		}
	}
	return m.fs.allow_named_root_writes
}

// fs_root_requires_grant reports whether `root_name` requires a dynamic
// `GrantRegistry` check under `m.fs` (for read or write access).
pub fn (m ManifestConfig) fs_root_requires_grant(root_name string, is_write bool) bool {
	if m.fs.require_grant_for_named_roots {
		return true
	}
	norm := normalize_root_token(root_name)
	for gr in m.fs.grant_required_roots {
		if normalize_root_token(gr) == norm {
			return true
		}
	}
	if is_write && !m.is_fs_root_writable(root_name) {
		return true
	}
	return false
}

fn opener_rule_matches(r PermissionRule, command string, window string) bool {
	return opener_rule_matches_window(r, command, window, r.window)
}

fn opener_rule_matches_window(r PermissionRule, command string, window string, rule_window string) bool {
	if r.effect == 'deny' {
		return false
	}
	w_ok := rule_window == '' || rule_window == '*' || window == '' || window == '*'
		|| rule_window == window
	if !w_ok {
		return false
	}
	return r.command == command || r.command == 'opener.*' || r.command == '*'
}

fn normalize_root_token(raw string) string {
	return raw.trim_space().to_lower().replace('_', '').replace('-', '')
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

fn rule_to_capability_opt(r PermissionRule, default_origins []string, default_paths []string, allow_dev bool, active_dev string) ?Capability {
	mut dev_scopes := []string{}
	if allow_dev && r.dev_origins.len > 0 {
		dev_scopes = filter_dev_origins(r.dev_origins, active_dev)
	}
	mut scopes := []string{}
	scopes << r.scopes
	scopes << r.origins
	scopes << dev_scopes
	scopes << r.paths
	// If the rule explicitly declared only dev_origins and none matched (e.g. release
	// build or mismatched devUrl), do not fall back to default production origins.
	if r.dev_origins.len > 0 && r.scopes.len == 0 && r.origins.len == 0 && r.paths.len == 0
		&& dev_scopes.len == 0 {
		return none
	}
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

fn validate_dev_origin(origin string) ! {
	trimmed := origin.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return error('capabilities: dev_origins entries must be non-empty and NUL-free')
	}
	if trimmed == '*' {
		return error('capabilities: dev_origins must not contain wildcard "*"')
	}
}

// validate_rule checks one `PermissionRule` for structural validity.
fn validate_rule(r PermissionRule) ! {
	if r.command.trim_space() == '' && r.set.trim_space() == '' {
		return error('capabilities: permission rule command must not be empty')
	}
	if r.effect != '' && r.effect != 'allow' && r.effect != 'deny' {
		return error('capabilities: invalid permission effect "${r.effect}"')
	}
	if r.expires < 0 {
		return error('capabilities: permission expires must be non-negative')
	}
	validate_platforms(r.platforms)!
	for o in r.dev_origins {
		validate_dev_origin(o)!
	}
	for p in r.paths {
		clean_path(p)!
	}
	for p in r.allowed_paths {
		clean_path(p)!
	}
	for rt in r.allowed_roots {
		validate_root_name(rt)!
	}
	for sc in r.allowed_url_schemes {
		validate_url_scheme(sc)!
	}
	for h in r.allowed_url_hosts {
		validate_http_host(h)!
	}
	for lbl in r.allowed_labels {
		validate_window_label_pattern(lbl)!
	}
	for u in r.allowed_urls {
		validate_navigation_entry(u)!
	}
}

fn validate_window_label_pattern(pattern string) ! {
	trimmed := pattern.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return error('capabilities: window label pattern must be non-empty and NUL-free')
	}
}

fn validate_window_create_policy(p WindowCreatePolicy) ! {
	for lbl in p.allowed_labels {
		validate_window_label_pattern(lbl)!
	}
	for u in p.allowed_urls {
		validate_navigation_entry(u)!
	}
}

// validate_root_name checks a named filesystem root entry for structural safety.
fn validate_root_name(root_name string) ! {
	trimmed := root_name.trim_space()
	if trimmed == '' || trimmed.contains('\0') || trimmed.contains('/') || trimmed.contains('\\')
		|| trimmed.contains('..') || trimmed.contains(' ') {
		return error('capabilities: invalid filesystem root name "${root_name}"')
	}
}

// validate_url_scheme checks a URL scheme allowlist entry for structural safety.
fn validate_url_scheme(scheme string) ! {
	trimmed := scheme.trim_space().to_lower()
	if trimmed == '' || trimmed.contains('\0') || trimmed.contains('://') || trimmed.contains(':')
		|| trimmed.contains('/') || trimmed.contains(' ') {
		return error('capabilities: invalid URL scheme "${scheme}"')
	}
	if trimmed in ['javascript', 'data', 'vbscript'] {
		return error('capabilities: dangerous URL scheme "${scheme}" is forbidden')
	}
}

// validate_opener_policy validates an `OpenerPolicy` configuration.
fn validate_opener_policy(p OpenerPolicy) ! {
	for rt in p.allowed_roots {
		validate_root_name(rt)!
	}
	for path in p.allowed_paths {
		clean_path(path)!
	}
	for sc in p.allowed_url_schemes {
		validate_url_scheme(sc)!
	}
	for h in p.allowed_url_hosts {
		validate_http_host(h)!
	}
}

// validate_fs_policy validates an `FsPolicy` configuration.
fn validate_fs_policy(f FsPolicy) ! {
	for p in f.scopes {
		clean_path(p)!
	}
	for p in f.paths {
		clean_path(p)!
	}
	for rt in f.writable_roots {
		validate_root_name(rt)!
	}
	for rt in f.read_only_roots {
		validate_root_name(rt)!
	}
	for rt in f.grant_required_roots {
		validate_root_name(rt)!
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

// parse_named_permission_sets parses an object map of named reusable permission
// sets under `permission_sets`.
fn parse_named_permission_sets(m map[string]json2.Any) !map[string]NamedPermissionSet {
	val := m['permission_sets'] or { return map[string]NamedPermissionSet{} }
	if val !is map[string]json2.Any {
		return map[string]NamedPermissionSet{}
	}
	mut out := map[string]NamedPermissionSet{}
	for name, entry in val.as_map() {
		match entry {
			[]json2.Any {
				mut allow_rules := []PermissionRule{}
				for item in entry {
					if item is string {
						allow_rules << PermissionRule{
							window:  '*'
							command: item
							effect:  'allow'
						}
					} else if item is map[string]json2.Any {
						parsed := parse_rules_field({
							'items': json2.Any([item])
						}, 'items', 'allow', '*')!
						allow_rules << parsed
					} else {
						return error('capabilities: invalid entry in permission_sets."${name}"')
					}
				}
				out[name] = NamedPermissionSet{
					name:  name
					allow: allow_rules
				}
			}
			map[string]json2.Any {
				obj := entry.as_map()
				mut allow_rules := parse_rules_field(obj, 'allow', 'allow', '*')!
				mut deny_rules := parse_rules_field(obj, 'deny', 'deny', '*')!
				for rule in parse_rules_field(obj, 'permissions', 'allow', '*')! {
					if rule.effect == 'deny' {
						deny_rules << rule
					} else {
						allow_rules << rule
					}
				}
				for cmd in json_str_list(obj, 'commands') {
					allow_rules << PermissionRule{
						window:  '*'
						command: cmd
						effect:  'allow'
					}
				}
				mut nested_sets := json_str_list(obj, 'sets')
				nested_sets << json_str_list(obj, 'permission_sets')
				out[name] = NamedPermissionSet{
					name:        name
					description: json_str(obj, 'description')
					platforms:   dedup_strings(json_str_list(obj, 'platforms'))
					allow:       allow_rules
					deny:        deny_rules
					sets:        dedup_strings(nested_sets)
				}
			}
			else {
				return error('capabilities: permission_sets."${name}" must be an object or array')
			}
		}
	}
	return out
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
	mut win_sets := json_str_list(m, 'permission_sets')
	win_sets << json_str_list(m, 'sets')
	return WindowManifest{
		id:              id
		title:           json_str(m, 'title')
		width:           json_int(m, 'width')
		height:          json_int(m, 'height')
		url:             json_str(m, 'url')
		origins:         json_str_list(m, 'origins')
		dev_origins:     dedup_strings(json_str_list(m, 'dev_origins'))
		allow:           allow_rules
		deny:            deny_rules
		platforms:       dedup_strings(json_str_list(m, 'platforms'))
		permission_sets: dedup_strings(win_sets)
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
				dev_origins := json_str_list(obj, 'dev_origins')
				allowed_roots := json_str_list(obj, 'allowed_roots')
				allowed_paths := json_str_list(obj, 'allowed_paths')
				allowed_url_schemes := json_str_list(obj, 'allowed_url_schemes')
				allowed_url_hosts := json_str_list(obj, 'allowed_url_hosts')
				allowed_labels := json_str_list(obj, 'allowed_labels')
				allowed_urls := json_str_list(obj, 'allowed_urls')
				require_grant := json_bool(obj, 'require_grant')
				rule_platforms := dedup_strings(json_str_list(obj, 'platforms'))
				mut rule_set := json_str(obj, 'set')
				if rule_set == '' {
					rule_set = json_str(obj, 'permission_set')
				}
				exp := json_i64(obj, 'expires')
				cmds := json_str_list(obj, 'commands')
				if cmds.len > 0 {
					for c in cmds {
						out << PermissionRule{
							window:              win
							command:             c
							scopes:              scopes
							paths:               paths
							origins:             origins
							dev_origins:         dev_origins
							expires:             exp
							effect:              eff
							allowed_roots:       allowed_roots
							allowed_paths:       allowed_paths
							allowed_url_schemes: allowed_url_schemes
							allowed_url_hosts:   allowed_url_hosts
							allowed_labels:      allowed_labels
							allowed_urls:        allowed_urls
							require_grant:       require_grant
							platforms:           rule_platforms
						}
					}
				} else {
					out << PermissionRule{
						window:              win
						command:             json_str(obj, 'command')
						scopes:              scopes
						paths:               paths
						origins:             origins
						dev_origins:         dev_origins
						expires:             exp
						effect:              eff
						allowed_roots:       allowed_roots
						allowed_paths:       allowed_paths
						allowed_url_schemes: allowed_url_schemes
						allowed_url_hosts:   allowed_url_hosts
						allowed_labels:      allowed_labels
						allowed_urls:        allowed_urls
						require_grant:       require_grant
						platforms:           rule_platforms
						set:                 rule_set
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

// parse_fs_policy extracts filesystem scope and named-root grant controls.
fn parse_fs_policy(root map[string]json2.Any, cap map[string]json2.Any) FsPolicy {
	mut fmap := map[string]json2.Any{}
	if v := cap['fs'] {
		fmap = v.as_map()
	} else if v := root['fs'] {
		fmap = v.as_map()
	}
	if fmap.len == 0 {
		return FsPolicy{}
	}
	return FsPolicy{
		scopes:                        dedup_strings(json_str_list(fmap, 'scopes'))
		paths:                         dedup_strings(json_str_list(fmap, 'paths'))
		require_grant_for_named_roots: json_bool(fmap, 'require_grant_for_named_roots')
		allow_named_root_writes:       json_bool(fmap, 'allow_named_root_writes')
		writable_roots:                dedup_strings(json_str_list(fmap, 'writable_roots'))
		read_only_roots:               dedup_strings(json_str_list(fmap, 'read_only_roots'))
		grant_required_roots:          dedup_strings(json_str_list(fmap, 'grant_required_roots'))
	}
}

// parse_opener_policy extracts global opener scope restrictions.
fn parse_opener_policy(root map[string]json2.Any, cap map[string]json2.Any) OpenerPolicy {
	mut omap := map[string]json2.Any{}
	if v := cap['opener'] {
		omap = v.as_map()
	} else if v := root['opener'] {
		omap = v.as_map()
	}
	if omap.len == 0 {
		return OpenerPolicy{}
	}
	return OpenerPolicy{
		allowed_roots:       dedup_strings(json_str_list(omap, 'allowed_roots'))
		allowed_paths:       dedup_strings(json_str_list(omap, 'allowed_paths'))
		allowed_url_schemes: dedup_strings(json_str_list(omap, 'allowed_url_schemes'))
		allowed_url_hosts:   dedup_strings(json_str_list(omap, 'allowed_url_hosts'))
	}
}

// parse_window_create_policy extracts global window creation label/URL restrictions.
fn parse_window_create_policy(root map[string]json2.Any, cap map[string]json2.Any) WindowCreatePolicy {
	mut wmap := map[string]json2.Any{}
	if v := cap['window_create'] {
		wmap = v.as_map()
	} else if v := root['window_create'] {
		wmap = v.as_map()
	}
	if wmap.len == 0 {
		return WindowCreatePolicy{}
	}
	return WindowCreatePolicy{
		allowed_labels: dedup_strings(json_str_list(wmap, 'allowed_labels'))
		allowed_urls:   dedup_strings(json_str_list(wmap, 'allowed_urls'))
	}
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
