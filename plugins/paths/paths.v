// Module vulpi.plugins.paths resolves standard OS application and user
// directories plus scoped resource resolution (`paths.resolve_resource`,
// `paths.resource_dir`, `paths.executable_dir`, `paths.app_data_dir`,
// `paths.app_config_dir`, `paths.app_cache_dir`, `paths.app_log_dir`,
// `paths.home_dir`, `paths.temp_dir`).
module paths

import os
import vulpi.plugins.fs

// PathResolver computes canonical application, OS standard, and resource paths.
pub struct PathResolver {
pub mut:
	// root_config holds the underlying directory layout for `app_id`.
	root_config fs.RootConfig
	// executable_dir overrides `os.dir(os.executable())` when set.
	executable_dir string
}

// debug_build reports whether the binary was compiled with debug info (`-g`).
fn debug_build() bool {
	$if debug {
		return true
	}
	return false
}

// is_within reports whether `child` is `root` or located beneath it. Both
// paths must already be absolute and symlink-resolved.
fn is_within(root string, child string) bool {
	if root == '' || child == '' {
		return false
	}
	sep := os.path_separator
	norm_root := if root.ends_with(sep) { root } else { root + sep }
	return child == root || child.starts_with(norm_root)
}

// trusted_resource_override filters an environment-supplied resource
// directory override (`VULPI_RESOURCES_DIR`). Debug builds accept any
// override so tests and local development keep working. Release builds only
// honor an override that resolves inside the installation root of the
// running executable (the parent of the directory holding `exe_path`), so
// that an attacker-controlled environment cannot redirect bundled payloads
// to an arbitrary location. It returns an empty string when the override is
// not trusted.
pub fn trusted_resource_override(exe_path string, env_override string) string {
	return trusted_resource_override_with(exe_path, env_override, debug_build())
}

// trusted_resource_override_with is `trusted_resource_override` with an
// explicit `allow_any` switch, exported for deterministic testing.
pub fn trusted_resource_override_with(exe_path string, env_override string, allow_any bool) string {
	trimmed := env_override.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return ''
	}
	if allow_any {
		return trimmed
	}
	if exe_path == '' || !os.is_dir(trimmed) {
		return ''
	}
	install_root := os.real_path(os.dir(os.dir(exe_path)))
	if install_root == '' || install_root == os.path_separator {
		return ''
	}
	real_override := os.real_path(trimmed)
	if is_within(install_root, real_override) {
		return trimmed
	}
	return ''
}

// resolve_exe_symlinks resolves symlinks on `exe_path` when the path exists or
// is a symlink, avoiding altering synthetic non-existent test paths.
fn resolve_exe_symlinks(exe_path string) string {
	trimmed := exe_path.trim_space()
	if trimmed == '' {
		return ''
	}
	if os.is_link(trimmed) || os.exists(trimmed) {
		real := os.real_path(trimmed)
		if real != '' {
			return real
		}
	}
	return trimmed
}

// discover_resource_dir_checked resolves the application's bundled resource
// directory from `exe_path`, `app_id`, and an optional `env_override`,
// rejecting an empty `exe_path` with an explicit error and resolving symlinks
// via `os.real_path`.
pub fn discover_resource_dir_checked(exe_path string, app_id string, env_override string) !string {
	if exe_path.trim_space() == '' {
		return error('vulpi.plugins.paths: executable path must not be empty')
	}
	return discover_resource_dir(exe_path, app_id, env_override)
}

// discover_resource_dir resolves the application's bundled resource directory
// from `exe_path`, `app_id`, and an optional `env_override` (such as
// `VULPI_RESOURCES_DIR`). It resolves executable symlinks first and never falls
// back to `.` on an empty `exe_path` (returning `''` instead; use
// `discover_resource_dir_checked` when an error result is desired). It checks
// platform-native bundle layouts first (macOS `Contents/Resources`, Linux
// `../lib/<app>/resources`, portable `../resources`, adjacent `resources/`, and
// legacy `../share/<app>/dist`) before falling back to `os.dir(resolved_exe)`.
// In release builds the override is only honored when it lies inside the
// executable's installation root (see `trusted_resource_override`).
pub fn discover_resource_dir(exe_path string, app_id string, env_override string) string {
	if exe_path.trim_space() == '' {
		return ''
	}
	resolved_exe := resolve_exe_symlinks(exe_path)
	trimmed_env := trusted_resource_override(resolved_exe, env_override)
	if trimmed_env != '' && os.is_dir(trimmed_env) {
		return trimmed_env
	}
	norm_exe := resolved_exe.replace('\\', '/')
	exe_dir := os.dir(resolved_exe)
	exe_base := os.file_name(resolved_exe)
	app_dir_name := if exe_base != '' {
		exe_base.trim_string_right('.exe')
	} else {
		app_id.trim_space()
	}

	// macOS `.app/Contents/MacOS/<bin>` -> `.app/Contents/Resources`.
	if norm_exe.contains('.app/Contents/MacOS/') {
		bundle_res := os.join_path(os.dir(exe_dir), 'Resources')
		if os.is_dir(bundle_res) {
			return bundle_res
		}
	}

	// Linux `.deb` (`/usr/bin/<app>` -> `/usr/lib/<app>/resources`) and
	// AppImage (`$HERE/usr/bin/<app>` -> `$HERE/usr/lib/<app>/resources`).
	parent_dir := os.dir(exe_dir)
	mut candidates := []string{}
	if app_dir_name != '' && parent_dir != '' && parent_dir != exe_dir {
		candidates << os.join_path(parent_dir, 'lib', app_dir_name, 'resources')
	}
	if app_id.trim_space() != '' && app_id.trim_space() != app_dir_name && parent_dir != ''
		&& parent_dir != exe_dir {
		candidates << os.join_path(parent_dir, 'lib', app_id.trim_space(), 'resources')
	}
	// Adjacent `resources/` (Windows bundle and dev builds).
	candidates << os.join_path(exe_dir, 'resources')
	// Portable Unix bundle (`bin/<app>` -> `resources/`).
	if parent_dir != '' && parent_dir != exe_dir {
		candidates << os.join_path(parent_dir, 'resources')
	}
	// Legacy Linux dist layout (`usr/share/<app>/dist`).
	if app_dir_name != '' && parent_dir != '' && parent_dir != exe_dir {
		candidates << os.join_path(parent_dir, 'share', app_dir_name, 'dist')
	}
	for cand in candidates {
		if os.is_dir(cand) {
			return cand
		}
	}
	return exe_dir
}

// new_path_resolver creates a `PathResolver` with OS defaults for `app_id`.
pub fn new_path_resolver(app_id string) PathResolver {
	mut cfg := fs.default_root_config(app_id)
	exe := os.executable()
	cfg.resource_dir = discover_resource_dir(exe, app_id, os.getenv('VULPI_RESOURCES_DIR'))
	return PathResolver{
		root_config:    cfg
		executable_dir: os.dir(exe)
	}
}

// resolve_resource safely resolves a relative resource path inside `resource_dir`,
// rejecting `..` traversal, null bytes, and absolute paths.
pub fn (p PathResolver) resolve_resource(rel string) !string {
	cleaned := fs.clean_relative(rel)!
	res_root := p.resource_dir()
	if res_root == '' {
		return error('vulpi.plugins.paths: resource_dir is not configured')
	}
	if cleaned == '' {
		return res_root
	}
	return os.join_path(res_root, cleaned)
}

// resource_dir returns the application bundled resource directory.
pub fn (p PathResolver) resource_dir() string {
	if p.root_config.resource_dir != '' {
		return p.root_config.resource_dir
	}
	exe_path := if p.executable_dir != '' {
		exe_name := os.file_name(os.executable())
		name := if exe_name != '' { exe_name } else { p.root_config.app_id }
		os.join_path(p.executable_dir, name)
	} else {
		os.executable()
	}
	return discover_resource_dir(exe_path, p.root_config.app_id, os.getenv('VULPI_RESOURCES_DIR'))
}

// executable_dir returns the directory containing the running executable.
pub fn (p PathResolver) executable_dir() string {
	if p.executable_dir != '' {
		return p.executable_dir
	}
	return os.dir(os.executable())
}

// app_data_dir returns the per-app persistent data directory.
pub fn (p PathResolver) app_data_dir() string {
	return p.root_config.app_data_dir
}

// app_config_dir returns the per-app configuration directory.
pub fn (p PathResolver) app_config_dir() string {
	return p.root_config.app_config_dir
}

// app_cache_dir returns the per-app cache directory.
pub fn (p PathResolver) app_cache_dir() string {
	return p.root_config.app_cache_dir
}

// app_log_dir returns the per-app log directory.
pub fn (p PathResolver) app_log_dir() string {
	return p.root_config.app_log_dir
}

// home_dir returns the current user's home directory.
pub fn (p PathResolver) home_dir() string {
	if p.root_config.home_dir != '' {
		return p.root_config.home_dir
	}
	return os.home_dir()
}

// temp_dir returns the OS temporary directory.
pub fn (p PathResolver) temp_dir() string {
	if p.root_config.temp_dir != '' {
		return p.root_config.temp_dir
	}
	return os.temp_dir().trim_right('/\\')
}
