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

// OpenerConfig configures URL scheme validation, file scoping, and dispatch.
pub struct OpenerConfig {
pub mut:
	// root_config provides named filesystem roots for scoped paths.
	root_config fs.RootConfig = fs.default_root_config('vulpi')
	// grants provides optional dynamic path grant verification.
	grants &capabilities.GrantRegistry = unsafe { nil }
	// allowed_open_with is the explicit host-configured allowlist of approved
	// viewer IDs or absolute binary paths permitted in `open_with`. An empty
	// allowlist fails closed for any non-empty `open_with`.
	allowed_open_with []string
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

// validate_external_url validates `raw_url` strictly for `https://`, `http://`,
// or `mailto:` schemes and rejects control characters and embedded credentials.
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
	if scheme !in ['https', 'http', 'mailto'] {
		return error('vulpi.plugins.opener: url scheme "${scheme}" is not permitted (only https, http, mailto)')
	}
	if scheme != 'mailto' {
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

// open_url opens `raw_url` in the system browser/mail client using an
// arg-array process invocation (or Win32 ShellExecuteW), never via shell.
pub fn (o Opener) open_url(raw_url string, open_with string) ! {
	url := validate_external_url(raw_url)!
	app := validate_open_with(open_with, o.config.allowed_open_with)!
	o.config.dispatch(.open_url, url, app)!
}

// resolve_scoped_target resolves `(root_name, path)` inside `MultiRootFs` +
// `GrantRegistry` and returns its canonical path.
fn (o Opener) resolve_scoped_target(root_name string, path string, webview_id string) !string {
	if path.trim_space() == '' || path.contains('\0') {
		return error('vulpi.plugins.opener: path must not be empty or contain NUL')
	}
	mut mr := fs.new_multi_root_fs(o.config.root_config)
	if !isnil(o.config.grants) {
		mr.attach_grants(o.config.grants)
	}
	scoped, rel := mr.resolve_access(root_name, path, .read, webview_id)!
	return scoped.canonical_path(rel)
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
	o.config.dispatch(.reveal_in_dir, target, '')!
	return target
}

// run_command_no_shell spawns `exe` with `args` cleanly without invoking a shell.
fn run_command_no_shell(exe string, args []string) ! {
	resolved := os.find_abs_path_of_executable(exe) or { exe }
	mut proc := os.new_process(resolved)
	proc.set_args(args)
	proc.run()
	proc.wait()
	if proc.code != 0 {
		return error('vulpi.plugins.opener: "${exe}" exited with code ${proc.code}')
	}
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
				run_command_no_shell('/usr/bin/open', args)!
			}
			.reveal_in_dir {
				run_command_no_shell('/usr/bin/open', ['-R', target])!
			}
		}
		return
	} $else {
		match action {
			.open_url, .open_path {
				cmd := if open_with != '' { open_with } else { 'xdg-open' }
				run_command_no_shell(cmd, [target])!
			}
			.reveal_in_dir {
				// Prefer freedesktop FileManager1 ShowItems DBus interface when available,
				// falling back to opening the parent directory with xdg-open.
				if dbus := os.find_abs_path_of_executable('dbus-send') {
					uri := 'file://${target}'
					run_command_no_shell(dbus, [
						'--session',
						'--dest=org.freedesktop.FileManager1',
						'--type=method_call',
						'/org/freedesktop/FileManager1',
						'org.freedesktop.FileManager1.ShowItems',
						'array:string:${uri}',
						'string:',
					]) or {
						parent := if os.is_dir(target) { target } else { os.dir(target) }
						run_command_no_shell('xdg-open', [parent])!
					}
					return
				}
				parent := if os.is_dir(target) { target } else { os.dir(target) }
				run_command_no_shell('xdg-open', [parent])!
			}
		}
	}
}
