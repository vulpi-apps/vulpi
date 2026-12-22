// Module vulpi.plugins.opener provides capability-scoped system browser,
// file, and directory reveal operations (`opener.open_url`,
// `opener.open_path`, `opener.reveal_in_dir`) without shell interpolation.
module opener

import net.urllib
import os
import vulpi.capabilities
import vulpi.plugins.fs

// OpenerAction enumerates the underlying OS launch primitive requested.
pub enum OpenerAction {
	open_url
	open_path
	reveal_in_dir
}

// OpenerDispatchFn intercepts OS launch calls for deterministic unit testing.
pub type OpenerDispatchFn = fn (action OpenerAction, target string, open_with string) !

// LaunchOptions configures environment, working directory, and host environment
// restoration when launching external processes via `spawn_detached_with_options`.
pub struct LaunchOptions {
pub:
	// env holds extra environment variables applied on top of the child environment.
	env map[string]string
	// cwd optionally sets the child process working directory.
	cwd string
	// restore_host_env restores original host environment variables saved in
	// `VULPI_HOST_*` / `VULPI_HOST_ENV` (or strips `APPDIR` prefixes) when
	// running inside an AppImage bundle.
	restore_host_env bool
}

// OpenerConfig configures URL scheme validation, file scoping, and dispatch.
pub struct OpenerConfig {
pub mut:
	// root_config provides named filesystem roots for scoped paths.
	root_config fs.RootConfig = fs.default_root_config('vulpi')
	// grants provides optional dynamic path grant verification.
	grants &capabilities.GrantRegistry = unsafe { nil }
	// policy restricts allowed roots, paths, URL schemes, and URL hosts.
	policy capabilities.OpenerPolicy
	// exact_paths lists canonical paths allowed only by exact match (no descendant prefix).
	exact_paths []string
	// allow_exact_paths switches `policy.allowed_paths` matching to exact match only.
	allow_exact_paths bool
	// allowed_open_with is the explicit host-configured allowlist of approved
	// viewer IDs or absolute binary paths permitted in `open_with`. An empty
	// allowlist fails closed for any non-empty `open_with`.
	allowed_open_with []string
	// reveal_fallback_to_dir falls back to opening the parent directory when
	// org.freedesktop.FileManager1 is unavailable on Linux.
	reveal_fallback_to_dir bool = true
	// dispatch overrides actual OS launch execution when provided by tests.
	dispatch OpenerDispatchFn = default_dispatch
}

// Opener executes validated URL, file, and file-manager reveal operations.
pub struct Opener {
pub mut:
	// config holds root resolution, dynamic grants, and dispatcher hook.
	config OpenerConfig
}

// new_opener creates an `Opener` instance from `cfg`.
pub fn new_opener(cfg OpenerConfig) Opener {
	return Opener{
		config: cfg
	}
}

fn has_credentials_in_authority(url string) bool {
	scheme_end := url.index('://') or { return false }
	rest := url[scheme_end + 3..]
	mut end := rest.len
	for i, ch in rest {
		if ch == `/` || ch == `?` || ch == `#` {
			end = i
			break
		}
	}
	return rest[..end].contains('@')
}

fn validate_tel_uri(trimmed string) ! {
	if trimmed.contains('://') {
		return error('vulpi.plugins.opener: tel url must not contain authority')
	}
	colon := trimmed.index(':') or {
		return error('vulpi.plugins.opener: invalid tel url')
	}
	rest := trimmed[colon + 1..]
	if rest == '' {
		return error('vulpi.plugins.opener: tel url must include a phone number')
	}
	mut has_digit := false
	for i, ch in rest {
		if ch >= `0` && ch <= `9` {
			has_digit = true
			continue
		}
		if ch == `+` && i == 0 {
			continue
		}
		if ch in [`-`, `.`, `*`, `#`, `,`] {
			continue
		}
		return error('vulpi.plugins.opener: invalid character in tel url')
	}
	if !has_digit {
		return error('vulpi.plugins.opener: tel url must contain at least one digit')
	}
}

// validate_external_url validates `raw_url` strictly for `https://`, `http://`,
// `mailto:`, or `tel:` schemes and rejects control characters and embedded credentials.
pub fn validate_external_url(raw_url string) !string {
	for ch in raw_url {
		if ch < 0x20 || ch == 0x7f {
			return error('vulpi.plugins.opener: url contains forbidden control character')
		}
	}
	trimmed := raw_url.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.opener: url must not be empty')
	}
	parsed := urllib.parse(trimmed) or {
		return error('vulpi.plugins.opener: invalid url "${trimmed}": ${err.msg()}')
	}
	scheme := parsed.scheme.to_lower()
	if scheme !in ['https', 'http', 'mailto', 'tel'] {
		return error('vulpi.plugins.opener: url scheme "${scheme}" is not permitted (only https, http, mailto, tel)')
	}
	if scheme == 'tel' {
		validate_tel_uri(trimmed)!
	} else if scheme != 'mailto' {
		if parsed.host.trim_space() == '' {
			return error('vulpi.plugins.opener: url must include a valid host')
		}
		mut has_user := has_credentials_in_authority(trimmed)
		if u := parsed.user {
			if u.username != '' || u.password != '' {
				has_user = true
			}
		}
		if has_user {
			return error('vulpi.plugins.opener: url must not contain embedded credentials')
		}
	} else if trimmed.contains('://') {
		return error('vulpi.plugins.opener: mailto url must not contain authority')
	}
	return trimmed
}

// windows_forbidden_open_extensions enumerates executable and script file
// extensions rejected by `open_path` on Windows to prevent arbitrary code
// execution via `ShellExecuteW`.
const windows_forbidden_open_extensions = [
	'.exe',
	'.bat',
	'.cmd',
	'.com',
	'.ps1',
	'.vbs',
	'.js',
	'.msi',
	'.hta',
	'.scr',
	'.lnk',
	'.pif',
	'.cpl',
]

// validate_windows_open_path rejects Windows executable and script extensions
// that `ShellExecuteW` would execute instead of opening in a viewer.
pub fn validate_windows_open_path(target string) ! {
	lower := target.trim_space().to_lower().trim_right(' .')
	for ext in windows_forbidden_open_extensions {
		if lower.ends_with(ext) {
			return error('vulpi.plugins.opener: opening executable/script "${ext}" is denied on Windows')
		}
	}
}

// validate_open_with ensures `open_with` contains no control/shell characters
// and matches the host-configured `allowed` allowlist (default empty = fail closed).
fn validate_open_with(open_with string, allowed []string) !string {
	trimmed := open_with.trim_space()
	if trimmed == '' {
		return ''
	}
	for ch in trimmed {
		if ch < 0x20 || ch == 0x7f || ch == `;` || ch == `|` || ch == `&` || ch == `$`
			|| ch == 0x60 {
			return error('vulpi.plugins.opener: invalid character in open_with')
		}
	}
	if allowed.len == 0 {
		return error('vulpi.plugins.opener: open_with "${trimmed}" denied (no allowed_open_with allowlist configured)')
	}
	for entry in allowed {
		if entry.trim_space() != '' && entry.trim_space() == trimmed {
			return trimmed
		}
	}
	return error('vulpi.plugins.opener: open_with "${trimmed}" is not in allowed_open_with allowlist')
}

fn opener_url_host_matches(pattern string, host_with_port string, host_only string) bool {
	pat := pattern.trim_space().to_lower()
	if pat == '' {
		return false
	}
	if pat == '*' {
		return true
	}
	hw := host_with_port.to_lower()
	ho := host_only.to_lower()
	if pat.starts_with('*.') {
		suffix := pat[1..] // '.example.com'
		return ho.ends_with(suffix) && ho.len > suffix.len
	}
	return pat == hw || pat == ho
}

fn validate_opener_url_policy(raw_url string, policy capabilities.OpenerPolicy) ! {
	if policy.allowed_url_schemes.len == 0 && policy.allowed_url_hosts.len == 0 {
		return
	}
	parsed := urllib.parse(raw_url) or {
		return error('vulpi.plugins.opener: invalid url "${raw_url}": ${err.msg()}')
	}
	scheme := parsed.scheme.to_lower()
	if policy.allowed_url_schemes.len > 0 {
		mut scheme_ok := false
		for s in policy.allowed_url_schemes {
			if s.trim_space().to_lower() == scheme {
				scheme_ok = true
				break
			}
		}
		if !scheme_ok {
			return error('vulpi.plugins.opener: url scheme "${scheme}" is not allowed by opener policy')
		}
	}
	if policy.allowed_url_hosts.len > 0 && scheme !in ['mailto', 'tel'] {
		mut host_only := parsed.hostname()
		if host_only == '' {
			host_only = parsed.host
		}
		mut host_ok := false
		for allowed_host in policy.allowed_url_hosts {
			if opener_url_host_matches(allowed_host, parsed.host, host_only) {
				host_ok = true
				break
			}
		}
		if !host_ok {
			return error('vulpi.plugins.opener: url host "${parsed.host}" is not allowed by opener policy')
		}
	}
}

fn opener_root_allowed(root_name string, allowed_roots []string) bool {
	requested := fs.parse_fs_root(root_name) or { return false }
	for entry in allowed_roots {
		trimmed := entry.trim_space()
		if trimmed == '*' {
			return true
		}
		if parsed := fs.parse_fs_root(trimmed) {
			if parsed == requested {
				return true
			}
		}
	}
	return false
}

fn canonicalize_policy_path(raw string) string {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return ''
	}
	mut cur := os.abs_path(trimmed)
	mut tail := []string{}
	for cur != '' && !os.exists(cur) && !os.is_link(cur) {
		name := os.file_name(cur)
		if name == '' || name == '.' {
			break
		}
		tail.insert(0, name)
		parent := os.dir(cur)
		if parent == cur {
			break
		}
		cur = parent
	}
	real_base := os.real_path(cur)
	mut resolved := if real_base != '' { real_base } else { cur }
	for seg in tail {
		resolved = os.join_path(resolved, seg)
	}
	return capabilities.clean_grant_path(resolved) or { resolved.replace('\\', '/') }
}

fn opener_exact_path_allowed(target string, exact_paths []string) bool {
	norm_target := canonicalize_policy_path(target)
	if norm_target == '' {
		return false
	}
	for raw in exact_paths {
		trimmed := raw.trim_space()
		if trimmed == '' {
			continue
		}
		norm_allow := canonicalize_policy_path(trimmed)
		if norm_allow != '' && norm_target == norm_allow {
			return true
		}
	}
	return false
}

fn opener_path_allowed_mode(target string, allowed_paths []string, exact_only bool) bool {
	norm_target := canonicalize_policy_path(target)
	if norm_target == '' {
		return false
	}
	for raw in allowed_paths {
		trimmed := raw.trim_space()
		if trimmed == '' {
			continue
		}
		if trimmed == '*' && !exact_only {
			return true
		}
		norm_allow := canonicalize_policy_path(trimmed)
		if norm_allow == '' {
			continue
		}
		if norm_target == norm_allow {
			return true
		}
		if !exact_only {
			prefix := if norm_allow.ends_with('/') { norm_allow } else { '${norm_allow}/' }
			if norm_target.starts_with(prefix) {
				return true
			}
		}
	}
	return false
}

fn opener_path_allowed(target string, allowed_paths []string) bool {
	return opener_path_allowed_mode(target, allowed_paths, false)
}

// open_url_with_policy validates and opens `raw_url` under an explicit `OpenerConfig` policy.
pub fn open_url_with_policy(raw_url string, open_with string, cfg OpenerConfig) ! {
	new_opener(cfg).open_url(raw_url, open_with)!
}

// open_path_with_policy validates and opens `path` under an explicit `OpenerConfig` policy.
pub fn open_path_with_policy(root_name string, path string, open_with string, webview_id string, cfg OpenerConfig) !string {
	return new_opener(cfg).open_path(root_name, path, open_with, webview_id)
}

// reveal_in_dir_with_policy validates and reveals `path` under an explicit `OpenerConfig` policy.
pub fn reveal_in_dir_with_policy(root_name string, path string, webview_id string, cfg OpenerConfig) !string {
	return new_opener(cfg).reveal_in_dir(root_name, path, webview_id)
}

// open_url opens `raw_url` in the system browser/mail client using an
// arg-array process invocation (or Win32 ShellExecuteW), never via shell.
pub fn (o Opener) open_url(raw_url string, open_with string) ! {
	url := validate_external_url(raw_url)!
	validate_opener_url_policy(url, o.config.policy)!
	app := validate_open_with(open_with, o.config.allowed_open_with)!
	o.config.dispatch(.open_url, url, app)!
}

fn resolve_existing_canonical_path(path string) !string {
	abs := os.abs_path(path)
	if abs == '' {
		return error('vulpi.plugins.opener: invalid empty path')
	}
	if !os.exists(abs) {
		return error('vulpi.plugins.opener: path "${path}" does not exist')
	}
	real := os.real_path(abs)
	return if real != '' { real } else { abs }
}

// resolve_scoped_target resolves `(root_name, path)` inside `MultiRootFs` +
// `GrantRegistry` + `OpenerConfig` policy (`exact_paths` / `allowed_paths`)
// and returns its canonical path.
fn (o Opener) resolve_scoped_target(root_name string, path string, webview_id string) !string {
	if path.trim_space() == '' || path.contains('\0') {
		return error('vulpi.plugins.opener: path must not be empty or contain NUL')
	}
	trimmed_root := root_name.trim_space()
	if trimmed_root != '' && o.config.policy.allowed_roots.len > 0 {
		if !opener_root_allowed(trimmed_root, o.config.policy.allowed_roots) {
			return error('vulpi.plugins.opener: root "${trimmed_root}" is not allowed by opener policy')
		}
	}
	// Support undeclared absolute paths (for example app-owned data/cache folders)
	// when explicitly permitted by `exact_paths` or `policy.allowed_paths`.
	if trimmed_root == '' && os.is_abs_path(path)
		&& (o.config.exact_paths.len > 0 || o.config.policy.allowed_paths.len > 0) {
		canon := resolve_existing_canonical_path(path)!
		mut granted := false
		if !isnil(o.config.grants) {
			granted = o.config.grants.check(path, .read, webview_id)
				|| o.config.grants.check(canon, .read, webview_id)
		}
		exact_ok := o.config.exact_paths.len > 0
			&& opener_exact_path_allowed(canon, o.config.exact_paths)
		policy_ok := o.config.policy.allowed_paths.len > 0
			&& opener_path_allowed_mode(canon, o.config.policy.allowed_paths, o.config.allow_exact_paths)
		if granted || exact_ok || policy_ok {
			return canon
		}
		return error('vulpi.plugins.opener: path "${canon}" is not allowed by opener policy')
	}

	mut mr := fs.new_multi_root_fs(o.config.root_config)
	if !isnil(o.config.grants) {
		mr.attach_grants(o.config.grants)
	}
	scoped, rel := mr.resolve_access(root_name, path, .read, webview_id)!
	target := scoped.canonical_path(rel)!
	if o.config.exact_paths.len > 0 || o.config.policy.allowed_paths.len > 0 {
		mut granted := false
		if trimmed_root == '' && os.is_abs_path(path) && !isnil(o.config.grants) {
			granted = o.config.grants.check(path, .read, webview_id)
				|| o.config.grants.check(target, .read, webview_id)
		}
		exact_ok := o.config.exact_paths.len > 0
			&& opener_exact_path_allowed(target, o.config.exact_paths)
		policy_ok := o.config.policy.allowed_paths.len > 0
			&& opener_path_allowed_mode(target, o.config.policy.allowed_paths, o.config.allow_exact_paths)
		if !granted && !exact_ok && !policy_ok {
			return error('vulpi.plugins.opener: path "${target}" is not allowed by opener policy')
		}
	}
	return target
}

// open_path opens a scoped/granted file or directory with the OS default handler.
pub fn (o Opener) open_path(root_name string, path string, open_with string, webview_id string) !string {
	target := o.resolve_scoped_target(root_name, path, webview_id)!
	$if windows {
		validate_windows_open_path(target)!
	}
	app := validate_open_with(open_with, o.config.allowed_open_with)!
	o.config.dispatch(.open_path, target, app)!
	return target
}

// reveal_in_dir reveals a scoped/granted path inside the OS file manager.
pub fn (o Opener) reveal_in_dir(root_name string, path string, webview_id string) !string {
	target := o.resolve_scoped_target(root_name, path, webview_id)!
	$if linux {
		if !o.config.reveal_fallback_to_dir && o.config.dispatch == default_dispatch {
			linux_reveal_in_dir(target, false)!
			return target
		}
	}
	o.config.dispatch(.reveal_in_dir, target, '')!
	return target
}

// file_uri_for_path encodes an absolute filesystem path into a RFC 3986
// percent-encoded `file://` URI, escaping commas, hashes, spaces, percent
// signs, and non-ASCII bytes so D-Bus ShowItems parsers cannot split or fail.
pub fn file_uri_for_path(abs_path string) string {
	mut normalized := abs_path
	$if windows {
		normalized = abs_path.replace('\\', '/')
	}
	mut out := []u8{cap: normalized.len + 16}
	out << 'file://'.bytes()
	if !normalized.starts_with('/') {
		out << `/`
	}
	hex := '0123456789ABCDEF'
	for b in normalized.bytes() {
		is_unreserved := (b >= `A` && b <= `Z`) || (b >= `a` && b <= `z`)
			|| (b >= `0` && b <= `9`) || b == `-` || b == `.` || b == `_` || b == `~` || b == `/`
		if is_unreserved {
			out << b
		} else {
			out << `%`
			out << hex[b >> 4]
			out << hex[b & 0x0f]
		}
	}
	return out.bytestr()
}

// build_reveal_gdbus_args constructs the argument vector for calling
// `org.freedesktop.FileManager1.ShowItems` via `gdbus call`.
pub fn build_reveal_gdbus_args(target string) []string {
	uri := file_uri_for_path(target)
	return [
		'call',
		'--session',
		'--timeout',
		'3',
		'--dest',
		'org.freedesktop.FileManager1',
		'--object-path',
		'/org/freedesktop/FileManager1',
		'--method',
		'org.freedesktop.FileManager1.ShowItems',
		'["${uri}"]',
		'""',
	]
}

fn resolve_opener_executable(exe string) !string {
	if os.is_abs_path(exe) {
		if !os.exists(exe) {
			return error('vulpi.plugins.opener: executable "${exe}" not found')
		}
		return exe
	}
	resolved := os.find_abs_path_of_executable(exe) or {
		return error('vulpi.plugins.opener: executable "${exe}" not found in PATH')
	}
	return resolved
}

const appimage_host_env_keys = [
	'LD_LIBRARY_PATH',
	'PATH',
	'XDG_DATA_DIRS',
	'GI_TYPELIB_PATH',
	'GST_PLUGIN_PATH',
	'LD_PRELOAD',
	'GTK_PATH',
	'GDK_PIXBUF_MODULE_FILE',
	'GIO_MODULE_DIR',
	'QT_PLUGIN_PATH',
	'QML2_IMPORT_PATH',
]

fn strip_appdir_entries(val string, appdir string) string {
	norm_appdir := appdir.trim_right('/')
	if norm_appdir == '' {
		return val
	}
	mut kept := []string{}
	for item in val.split(':') {
		if item == '' {
			continue
		}
		if item == norm_appdir || item.starts_with(norm_appdir + '/') {
			continue
		}
		kept << item
	}
	return kept.join(':')
}

// build_child_env_map constructs the environment map for an opener-launched
// child process, restoring host values saved in `VULPI_HOST_*` / `VULPI_HOST_ENV`
// (or removing `APPDIR` entries) when `opts.restore_host_env` is enabled, then
// applying `opts.env` overrides.
pub fn build_child_env_map(base_env map[string]string, opts LaunchOptions) map[string]string {
	mut out := base_env.clone()
	if opts.restore_host_env {
		appdir := (out['APPDIR'] or { '' }).trim_space()
		raw_host_env := out['VULPI_HOST_ENV'] or { '' }
		mut has_host_vars := appdir != '' || raw_host_env != ''
		if !has_host_vars {
			for k, _ in out {
				if k.starts_with('VULPI_HOST_') {
					has_host_vars = true
					break
				}
			}
		}
		if has_host_vars {
			if raw_host_env.contains('=') {
				for line in raw_host_env.split_into_lines() {
					trimmed := line.trim_space()
					if trimmed == '' {
						continue
					}
					if eq := trimmed.index('=') {
						k := trimmed[..eq].trim_space()
						v := trimmed[eq + 1..]
						if k != '' {
							out[k] = v
						}
					}
				}
			}
			for key in appimage_host_env_keys {
				host_key := 'VULPI_HOST_${key}'
				set_flag := out['VULPI_HOST_${key}_SET'] or { '' }
				if host_key in out {
					host_val := out[host_key]
					if host_val != '' || set_flag == '1' {
						out[key] = host_val
					} else {
						out.delete(key)
					}
				} else if appdir != '' && key in out {
					cleaned := strip_appdir_entries(out[key], appdir)
					if cleaned != '' {
						out[key] = cleaned
					} else {
						out.delete(key)
					}
				}
			}
		}
	}
	for k, v in opts.env {
		out[k] = v
	}
	return out
}

fn wait_detached_process(mut proc os.Process) {
	proc.wait()
}

// spawn_detached_no_shell spawns `exe` with `args` detached in its own process
// group without invoking a shell or blocking the caller thread.
pub fn spawn_detached_no_shell(exe string, args []string) ! {
	spawn_detached_with_options(exe, args, LaunchOptions{})!
}

// spawn_detached_with_options spawns `exe` with `args` and `LaunchOptions`
// detached in its own process group, closing inherited non-CLOEXEC FDs and
// resetting SIGINT/SIGTERM to SIG_DFL on POSIX.
pub fn spawn_detached_with_options(exe string, args []string, opts LaunchOptions) ! {
	resolved := resolve_opener_executable(exe)!
	$if windows {
		mut proc := os.new_process(resolved)
		proc.set_args(args)
		if opts.cwd.trim_space() != '' {
			proc.set_work_folder(opts.cwd)
		}
		if opts.env.len > 0 || opts.restore_host_env {
			proc.set_environment(build_child_env_map(os.environ(), opts))
		}
		proc.use_pgroup = true
		proc.run()
		if proc.err != '' {
			return error('vulpi.plugins.opener: failed to launch "${exe}": ${proc.err}')
		}
		spawn wait_detached_process(mut proc)
	} $else {
		pid := posix_spawn_process(resolved, args, opts, true)!
		spawn reap_detached_pid(pid)
	}
}

// run_command_with_options spawns `exe` with `args` and `LaunchOptions`, waits
// for exit, and returns its exit code without invoking a shell.
pub fn run_command_with_options(exe string, args []string, opts LaunchOptions) !int {
	resolved := resolve_opener_executable(exe)!
	$if windows {
		mut proc := os.new_process(resolved)
		proc.set_args(args)
		if opts.cwd.trim_space() != '' {
			proc.set_work_folder(opts.cwd)
		}
		if opts.env.len > 0 || opts.restore_host_env {
			proc.set_environment(build_child_env_map(os.environ(), opts))
		}
		proc.run()
		proc.wait()
		return proc.code
	} $else {
		pid := posix_spawn_process(resolved, args, opts, false)!
		return posix_wait_pid(pid)
	}
}

// run_command_no_shell spawns `exe` with `args` cleanly without invoking a shell.
fn run_command_no_shell(exe string, args []string) ! {
	code := run_command_with_options(exe, args, LaunchOptions{})!
	if code != 0 {
		return error('vulpi.plugins.opener: "${exe}" exited with code ${code}')
	}
}

// linux_reveal_in_dir reveals `target` via freedesktop FileManager1 directly
// over libgio D-Bus (falling back to `gdbus` CLI only if libgio is unavailable),
// and falls back to `xdg-open` on the parent directory only when
// `fallback_to_dir` is true.
pub fn linux_reveal_in_dir(target string, fallback_to_dir bool) ! {
	$if !windows {
		uri := file_uri_for_path(target)
		if gio_ok := linux_reveal_via_libgio(uri) {
			if gio_ok {
				return
			}
			if !fallback_to_dir {
				return error('vulpi.plugins.opener: org.freedesktop.FileManager1.ShowItems failed via libgio')
			}
			parent := if os.is_dir(target) { target } else { os.dir(target) }
			spawn_detached_with_options('xdg-open', [parent], LaunchOptions{
				restore_host_env: true
			})!
			return
		}
	}
	if gdbus := os.find_abs_path_of_executable('gdbus') {
		run_command_no_shell(gdbus, build_reveal_gdbus_args(target)) or {
			if !fallback_to_dir {
				return err
			}
			parent := if os.is_dir(target) { target } else { os.dir(target) }
			spawn_detached_with_options('xdg-open', [parent], LaunchOptions{
				restore_host_env: true
			})!
			return
		}
		return
	}
	if !fallback_to_dir {
		return error('vulpi.plugins.opener: org.freedesktop.FileManager1 unavailable (libgio/gdbus unavailable)')
	}
	parent := if os.is_dir(target) { target } else { os.dir(target) }
	spawn_detached_with_options('xdg-open', [parent], LaunchOptions{
		restore_host_env: true
	})!
}

// default_dispatch executes the real OS opener action for Linux, macOS, and Windows.
fn default_dispatch(action OpenerAction, target string, open_with string) ! {
	$if windows {
		platform_windows_open(action, target, open_with)!
		return
	} $else $if macos {
		match action {
			.open_url, .open_path {
				mut args := []string{}
				if open_with != '' {
					args << '-a'
					args << open_with
				}
				args << target
				spawn_detached_with_options('/usr/bin/open', args, LaunchOptions{
					restore_host_env: true
				})!
			}
			.reveal_in_dir {
				spawn_detached_with_options('/usr/bin/open', ['-R', target], LaunchOptions{
					restore_host_env: true
				})!
			}
		}
		return
	} $else {
		match action {
			.open_url, .open_path {
				cmd := if open_with != '' { open_with } else { 'xdg-open' }
				spawn_detached_with_options(cmd, [target], LaunchOptions{
					restore_host_env: true
				})!
			}
			.reveal_in_dir {
				linux_reveal_in_dir(target, true)!
			}
		}
	}
}
