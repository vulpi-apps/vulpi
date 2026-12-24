// Linux packaging builders for vulpi.bundler: Debian maintainer scripts,
// shlibdeps/metadata, multi-size icon staging, AppImage (AppDir + linuxdeploy
// + appimagetool with fail-closed verification), RPM (.spec + rpmbuild), and
// deterministic portable `.tar.gz` archives.
module bundler

import compress.gzip
import os

// default_deterministic_epoch is used for reproducible archive timestamps
// when `PackageConfig.deterministic_epoch` and `SOURCE_DATE_EPOCH` are unset.
pub const default_deterministic_epoch = i64(1700000000)

// default_deb_depends lists the baseline GTK 3 and WebKitGTK 4.1 runtime
// packages required by Vulpi Linux desktop applications on Debian/Ubuntu.
pub const default_deb_depends = ['libwebkit2gtk-4.1-0', 'libgtk-3-0']

// DebConfig holds Debian `.deb`-specific relationships, metadata, extra files,
// and custom maintainer script hooks.
pub struct DebConfig {
pub:
	// depends appends extra Debian `Depends:` package constraints.
	depends []string
	// recommends sets Debian `Recommends:` entries.
	recommends []string
	// provides sets Debian `Provides:` entries.
	provides []string
	// conflicts sets Debian `Conflicts:` entries.
	conflicts []string
	// replaces sets Debian `Replaces:` entries.
	replaces []string
	// files maps package destination paths (e.g. `/usr/share/doc/app/README.md`)
	// to relative source paths inside the project.
	files map[string]string
	// section overrides Debian `Section:` (default `utils`).
	section string
	// priority overrides Debian `Priority:` (default `optional`).
	priority string
	// changelog specifies a relative path to a Debian changelog file compressed
	// to `usr/share/doc/<pkg>/changelog.Debian.gz`.
	changelog string
	// pre_install_script specifies a relative path to a custom `DEBIAN/preinst` script.
	pre_install_script string
	// post_install_script specifies a relative path to commands appended to `DEBIAN/postinst`.
	post_install_script string
	// pre_remove_script specifies a relative path to commands appended to `DEBIAN/prerm`.
	pre_remove_script string
	// post_remove_script specifies a relative path to a custom `DEBIAN/postrm` script.
	post_remove_script string
	// disable_default_depends omits the automatic WebKitGTK/GTK default dependencies.
	disable_default_depends bool
}

// RpmConfig holds RPM `.rpm`-specific relationships, metadata, extra files,
// and custom scriptlet hooks.
pub struct RpmConfig {
pub:
	// depends sets additional RPM `Requires:` entries.
	depends []string
	// recommends sets RPM `Recommends:` entries.
	recommends []string
	// provides sets RPM `Provides:` entries.
	provides []string
	// conflicts sets RPM `Conflicts:` entries.
	conflicts []string
	// replaces sets RPM `Obsoletes:` entries.
	replaces []string
	// files maps package destination paths to relative source paths inside the project.
	files map[string]string
	// release overrides the RPM `Release:` tag (default `1`).
	release string
	// pre_install_script specifies a relative path to a `%pre` scriptlet body.
	pre_install_script string
	// post_install_script specifies a relative path to a `%post` scriptlet body.
	post_install_script string
	// pre_remove_script specifies a relative path to a `%preun` scriptlet body.
	pre_remove_script string
	// post_remove_script specifies a relative path to a `%postun` scriptlet body.
	post_remove_script string
}

// WindowsSignConfig holds Windows Authenticode code-signing options.
pub struct WindowsSignConfig {
pub:
	// sign_command specifies an external signing command template with `{file}` or `%1`
	// placeholder (e.g. `osslsigncode sign ... {file}` or Azure Trusted Signing CLI).
	sign_command string
	// digest_algorithm specifies the signing hash algorithm (default `SHA256`).
	digest_algorithm string
	// timestamp_url specifies the Authenticode / RFC 3161 timestamp server URL.
	timestamp_url string
	// tsp selects RFC 3161 `/tr` timestamping when true (default true) or legacy `/t` when false.
	tsp bool = true
	// certificate_thumbprint overrides `PackageConfig.codesign_identity` for `signtool /sha1`.
	certificate_thumbprint string
}

// validate_linux_and_windows_pkg_configs validates `deb`, `rpm`, and `windows_sign` fields.
fn (c PackageConfig) validate_linux_and_windows_pkg_configs() ! {
	for label, list in {
		'deb.depends':    c.deb.depends
		'deb.recommends': c.deb.recommends
		'deb.provides':   c.deb.provides
		'deb.conflicts':  c.deb.conflicts
		'deb.replaces':   c.deb.replaces
		'rpm.depends':    c.rpm.depends
		'rpm.recommends': c.rpm.recommends
		'rpm.provides':   c.rpm.provides
		'rpm.conflicts':  c.rpm.conflicts
		'rpm.replaces':   c.rpm.replaces
	} {
		for item in list {
			if item.trim_space() == '' || item.contains('\n') || item.contains('\r') {
				return error('package ${label} entry "${item}" must be a non-empty single line')
			}
		}
	}
	for label, val in {
		'deb.section':           c.deb.section
		'deb.priority':          c.deb.priority
		'rpm.release':           c.rpm.release
		'windows.sign_command':  c.windows_sign.sign_command
		'windows.timestamp_url': c.windows_sign.timestamp_url
	} {
		if val.contains('\n') || val.contains('\r') || val.contains('\0') {
			return error('package ${label} must be a single line without NUL characters')
		}
	}
	if c.windows_sign.digest_algorithm.trim_space() != '' {
		alg := c.windows_sign.digest_algorithm.trim_space().to_upper()
		if alg !in ['SHA256', 'SHA384', 'SHA512'] {
			return error('package windows.digest_algorithm "${c.windows_sign.digest_algorithm}" must be SHA256, SHA384, or SHA512')
		}
	}
	for label, rel in {
		'deb.changelog':           c.deb.changelog
		'deb.pre_install_script':  c.deb.pre_install_script
		'deb.post_install_script': c.deb.post_install_script
		'deb.pre_remove_script':   c.deb.pre_remove_script
		'deb.post_remove_script':  c.deb.post_remove_script
		'rpm.pre_install_script':  c.rpm.pre_install_script
		'rpm.post_install_script': c.rpm.post_install_script
		'rpm.pre_remove_script':   c.rpm.pre_remove_script
		'rpm.post_remove_script':  c.rpm.post_remove_script
	} {
		if rel != '' {
			validate_relative_path(label, rel)!
		}
	}
	for dst, src in c.deb.files {
		validate_pkg_dest_path('deb.files', dst)!
		validate_relative_path('deb.files[${dst}]', src)!
	}
	for dst, src in c.rpm.files {
		validate_pkg_dest_path('rpm.files', dst)!
		validate_relative_path('rpm.files[${dst}]', src)!
	}
}

fn validate_pkg_dest_path(field string, dst string) ! {
	trimmed := dst.trim_space().trim_left('/')
	if trimmed == '' || trimmed.contains('..') || trimmed.contains('\\') || trimmed.contains('\n')
		|| trimmed.contains('\r') || trimmed.contains('\0') {
		return error('package ${field} destination "${dst}" is invalid')
	}
}

// AppImageBuildError is returned when an `.AppImage` cannot be built
// (non-Linux host, missing `appimagetool` / `linuxdeploy` / plugins, or build failure).
pub struct AppImageBuildError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the AppImageBuildError message (IError).
pub fn (e AppImageBuildError) msg() string {
	return e.message
}

// code returns 1 for AppImageBuildError (IError).
pub fn (e AppImageBuildError) code() int {
	return 1
}

// RpmBuildError is returned when an `.rpm` cannot be built (non-Linux host,
// missing `rpmbuild`, or build failure).
pub struct RpmBuildError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the RpmBuildError message (IError).
pub fn (e RpmBuildError) msg() string {
	return e.message
}

// code returns 1 for RpmBuildError (IError).
pub fn (e RpmBuildError) code() int {
	return 1
}

// deb_postinst_script returns the Debian `DEBIAN/postinst` maintainer script
// updating desktop and icon caches when available.
pub fn (c PackageConfig) deb_postinst_script() string {
	return c.deb_postinst_script_with_extra('')
}

// deb_postinst_script_with_extra returns `DEBIAN/postinst` combined with an
// optional custom post-install shell body.
pub fn (c PackageConfig) deb_postinst_script_with_extra(extra_body string) string {
	mime_line := if c.has_xdg_mime_package() {
		'  command -v update-mime-database >/dev/null 2>&1 && update-mime-database /usr/share/mime >/dev/null 2>&1 || true\n'
	} else {
		''
	}
	mut body := '#!/bin/sh\nset -e\nif [ "\$1" = "configure" ]; then\n  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q /usr/share/applications || true\n  command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true\n${mime_line}fi\n'
	trimmed := strip_shebang(extra_body)
	if trimmed != '' {
		body += trimmed + '\n'
	}
	return body + 'exit 0\n'
}

// deb_prerm_script returns the Debian `DEBIAN/prerm` maintainer script
// refreshing desktop/icon caches on package removal.
pub fn (c PackageConfig) deb_prerm_script() string {
	return c.deb_prerm_script_with_extra('')
}

// deb_prerm_script_with_extra returns `DEBIAN/prerm` combined with an
// optional custom pre-remove shell body.
pub fn (c PackageConfig) deb_prerm_script_with_extra(extra_body string) string {
	mime_line := if c.has_xdg_mime_package() {
		'  command -v update-mime-database >/dev/null 2>&1 && update-mime-database /usr/share/mime >/dev/null 2>&1 || true\n'
	} else {
		''
	}
	mut body := '#!/bin/sh\nset -e\nif [ "\$1" = "remove" ] || [ "\$1" = "purge" ]; then\n  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q /usr/share/applications || true\n${mime_line}fi\n'
	trimmed := strip_shebang(extra_body)
	if trimmed != '' {
		body += trimmed + '\n'
	}
	return body + 'exit 0\n'
}

fn strip_shebang(raw string) string {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return ''
	}
	if trimmed.starts_with('#!') {
		if nl := trimmed.index('\n') {
			return trimmed[nl + 1..].trim_space()
		}
		return ''
	}
	return trimmed
}

fn normalize_maintainer_script(raw string) string {
	trimmed := raw.trim_space()
	if trimmed.starts_with('#!') {
		return trimmed + '\n'
	}
	return '#!/bin/sh\nset -e\n${trimmed}\nexit 0\n'
}

// compute_dir_size_kb computes the total file size in KiB under `root_dir`,
// excluding `DEBIAN/` metadata files, matching Debian `Installed-Size`.
pub fn compute_dir_size_kb(root_dir string) i64 {
	total := walk_dir_bytes(root_dir, '')
	if total == 0 {
		return 0
	}
	return i64((total + 1023) / 1024)
}

fn walk_dir_bytes(base string, sub string) u64 {
	cur := if sub == '' { base } else { os.join_path(base, sub) }
	entries := os.ls(cur) or { return 0 }
	mut total := u64(0)
	for entry in entries {
		if sub == '' && entry == 'DEBIAN' {
			continue
		}
		rel := if sub == '' { entry } else { '${sub}/${entry}' }
		full := os.join_path(base, rel)
		if os.is_link(full) {
			continue
		}
		if os.is_dir(full) {
			total += walk_dir_bytes(base, rel)
		} else if os.is_file(full) {
			total += os.file_size(full)
		}
	}
	return total
}

// detect_deb_shlibdeps inspects `bin_path` using `dpkg-shlibdeps` (when available)
// and `ldd` to discover linked Debian runtime packages (including tray/notification
// libraries such as `libayatana-appindicator3-1`, `libappindicator3-1`, `libnotify4`).
pub fn detect_deb_shlibdeps(staging_root string, bin_path string) []string {
	mut out := []string{}
	if !os.is_file(bin_path) {
		return out
	}
	// 1. Try `dpkg-shlibdeps -O` inside a temporary debian/ directory when available
	if shlibdeps := os.find_abs_path_of_executable('dpkg-shlibdeps') {
		probe_dir := os.join_path(os.temp_dir(), 'vulpi-shlibdeps-${os.getpid()}')
		deb_dir := os.join_path(probe_dir, 'debian')
		os.mkdir_all(deb_dir) or {}
		defer {
			os.rmdir_all(probe_dir) or {}
		}
		os.write_file(os.join_path(deb_dir, 'control'),
			'Source: probe\n\nPackage: probe\nArchitecture: any\n') or {}
		mut p := os.new_process(shlibdeps)
		p.set_args(['-O', os.abs_path(bin_path)])
		p.set_work_folder(probe_dir)
		p.set_redirect_stdio_merged()
		p.run()
		if p.status != .aborted {
			text := p.stdout_slurp()
			p.wait()
			code := p.code
			p.close()
			if code == 0 {
				for dep in parse_shlibdeps_output(text) {
					if dep !in out {
						out << dep
					}
				}
			}
		} else {
			p.close()
		}
	}
	// 2. Complement with `ldd` scan for linked tray/notification libraries
	if ldd_bin := os.find_abs_path_of_executable('ldd') {
		res := os.exec([ldd_bin, bin_path])
		if res.exit_code == 0 {
			for dep in infer_deb_deps_from_ldd(res.output) {
				if dep !in out {
					out << dep
				}
			}
		}
	}
	_ = staging_root
	return out
}

// parse_shlibdeps_output extracts package names from `shlibs:Depends=...` output.
pub fn parse_shlibdeps_output(raw string) []string {
	mut deps := []string{}
	for line in raw.split('\n') {
		trimmed := line.trim_space()
		if !trimmed.starts_with('shlibs:Depends=') {
			continue
		}
		rest := trimmed['shlibs:Depends='.len..]
		for item in rest.split(',') {
			dep := item.trim_space()
			if dep != '' && dep !in deps {
				deps << dep
			}
		}
	}
	return deps
}

// infer_deb_deps_from_ldd maps known shared library SONAMEs from `ldd` output
// to their Debian runtime package names.
pub fn infer_deb_deps_from_ldd(ldd_output string) []string {
	known := {
		'libwebkit2gtk-4.1.so':        'libwebkit2gtk-4.1-0'
		'libgtk-3.so':                 'libgtk-3-0'
		'libayatana-appindicator3.so': 'libayatana-appindicator3-1'
		'libappindicator3.so':         'libappindicator3-1'
		'libnotify.so':                'libnotify4'
	}
	mut deps := []string{}
	for line in ldd_output.split('\n') {
		trimmed := line.trim_space()
		for soname, pkg in known {
			if trimmed.contains(soname) && pkg !in deps {
				deps << pkg
			}
		}
	}
	deps.sort()
	return deps
}

// write_deb_extras writes `DEBIAN/postinst`, `DEBIAN/prerm`, optional custom
// `preinst`/`postrm`, multi-size icon entries, optional `deb.files`,
// `deb.changelog`, and `resources_dir` assets into a Debian staging tree.
fn (c PackageConfig) write_deb_extras(source_dir string, staging_root string) ! {
	debian_dir := os.join_path(staging_root, 'DEBIAN')
	os.mkdir_all(debian_dir)!

	mut extra_postinst := ''
	if c.deb.post_install_script != '' {
		p := resolve_bundle_source(source_dir, 'deb.post_install_script', c.deb.post_install_script)!
		extra_postinst = os.read_file(p)!
	}
	mut extra_prerm := ''
	if c.deb.pre_remove_script != '' {
		p := resolve_bundle_source(source_dir, 'deb.pre_remove_script', c.deb.pre_remove_script)!
		extra_prerm = os.read_file(p)!
	}
	postinst := os.join_path(debian_dir, 'postinst')
	prerm := os.join_path(debian_dir, 'prerm')
	os.write_file(postinst, c.deb_postinst_script_with_extra(extra_postinst))!
	os.write_file(prerm, c.deb_prerm_script_with_extra(extra_prerm))!
	$if !windows {
		os.chmod(postinst, 0o755)!
		os.chmod(prerm, 0o755)!
		os.chmod(os.join_path(debian_dir, 'control'), 0o644) or {}
		os.chmod(os.join_path(staging_root, 'usr', 'share', 'applications', '${c.name}.desktop'),
			0o644) or {}
	}
	if c.deb.pre_install_script != '' {
		p := resolve_bundle_source(source_dir, 'deb.pre_install_script', c.deb.pre_install_script)!
		preinst := os.join_path(debian_dir, 'preinst')
		os.write_file(preinst, normalize_maintainer_script(os.read_file(p)!))!
		$if !windows {
			os.chmod(preinst, 0o755)!
		}
	}
	if c.deb.post_remove_script != '' {
		p := resolve_bundle_source(source_dir, 'deb.post_remove_script', c.deb.post_remove_script)!
		postrm := os.join_path(debian_dir, 'postrm')
		os.write_file(postrm, normalize_maintainer_script(os.read_file(p)!))!
		$if !windows {
			os.chmod(postrm, 0o755)!
		}
	}
	if c.deb.changelog != '' {
		cl_src := resolve_bundle_source(source_dir, 'deb.changelog', c.deb.changelog)!
		cl_bytes := os.read_bytes(cl_src)!
		gz := gzip.compress(cl_bytes)!
		cl_dst := os.join_path(staging_root, 'usr', 'share', 'doc', c.deb_package_name(),
			'changelog.Debian.gz')
		os.mkdir_all(os.dir(cl_dst))!
		os.write_file_array(cl_dst, gz)!
		$if !windows {
			os.chmod(cl_dst, 0o644) or {}
		}
	}
	mut file_keys := c.deb.files.keys()
	file_keys.sort()
	for dst_raw in file_keys {
		src_rel := c.deb.files[dst_raw] or { continue }
		src_abs := resolve_bundle_source(source_dir, 'deb.files', src_rel)!
		rel_dst := dst_raw.trim_space().trim_left('/')
		full_dst := os.join_path(staging_root, rel_dst)
		os.mkdir_all(os.dir(full_dst))!
		os.cp(src_abs, full_dst)!
		$if !windows {
			os.chmod(full_dst, 0o644) or {}
		}
	}
	if c.icon != '' {
		icon_src := resolve_bundle_source(source_dir, 'icon', c.icon)!
		icon_base := base_name(c.icon)
		sizes := if icon_base.to_lower().ends_with('.svg') {
			['scalable']
		} else {
			['48x48', '128x128', '256x256']
		}
		for sz in sizes {
			dst := os.join_path(staging_root, 'usr', 'share', 'icons', 'hicolor', sz,
				'apps', icon_base)
			os.mkdir_all(os.dir(dst))!
			os.cp(icon_src, dst)!
			$if !windows {
				os.chmod(dst, 0o644) or {}
			}
		}
	}
	if c.resources_dir != '' {
		copy_resources_tree(source_dir, c.resources_dir, os.join_path(staging_root, 'usr',
			'share', c.name, 'dist'), 'usr/share/${c.name}/dist')!
	}
}

// appimage_apprun returns the deterministic `AppRun` wrapper script for AppDir,
// saving original host environment variables (`VULPI_HOST_*`) before mutating
// AppDir paths so external host child programs can restore a clean environment.
pub fn (c PackageConfig) appimage_apprun() !string {
	c.validate()!
	mut media_exports := ''
	if c.bundle_media_framework || c.appimage_full_bundle {
		media_exports = 'export LD_LIBRARY_PATH="\$HERE/usr/lib:\${LD_LIBRARY_PATH:-}"\nexport GST_PLUGIN_PATH="\$HERE/usr/lib/gstreamer-1.0"\nexport GST_PLUGIN_SYSTEM_PATH_1_0="\$HERE/usr/lib/gstreamer-1.0"\n'
	}
	mut full_exports := ''
	if c.appimage_full_bundle {
		full_exports = 'export XDG_DATA_DIRS="\$HERE/usr/share:\${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"\nexport GI_TYPELIB_PATH="\$HERE/usr/lib/girepository-1.0:\${GI_TYPELIB_PATH:-}"\nexport WEBKIT_EXEC_PATH="\$HERE/usr/libexec/webkit2gtk-4.1"\n'
	}
	res_dir := if c.effective_resources().len > 0 && c.resources_dir == '' {
		'\$HERE/usr/lib/${c.name}/resources'
	} else {
		'\$HERE/usr/share/${c.name}/dist'
	}
	host_save := 'if [ -z "\${VULPI_HOST_ENV_SAVED:-}" ]; then\n  export VULPI_HOST_ENV_SAVED=1\n  export VULPI_HOST_PATH="\${PATH:-}"\n  export VULPI_HOST_LD_LIBRARY_PATH="\${LD_LIBRARY_PATH:-}"\n  export VULPI_HOST_XDG_DATA_DIRS="\${XDG_DATA_DIRS:-}"\n  export VULPI_HOST_GI_TYPELIB_PATH="\${GI_TYPELIB_PATH:-}"\n  export VULPI_HOST_GST_PLUGIN_PATH="\${GST_PLUGIN_PATH:-}"\nfi\n'
	return '#!/bin/sh\nset -e\nHERE="\$(dirname "\$(readlink -f "\$0")")"\n${host_save}export PATH="\$HERE/usr/bin:\$PATH"\nexport VULPI_RESOURCES_DIR="${res_dir}"\n${media_exports}${full_exports}exec "\$HERE/usr/bin/${c.name}" "\$@"\n'
}

// build_linuxdeploy_args constructs the `linuxdeploy` argv for full self-contained
// AppImage dependency bundling (GTK/GStreamer plugins).
pub fn build_linuxdeploy_args(linuxdeploy_bin string, appdir_root string, desktop_file string, icon_file string, plugins []string) []string {
	mut args := [linuxdeploy_bin, '--appdir', appdir_root]
	if desktop_file != '' {
		args << '--desktop-file'
		args << desktop_file
	}
	if icon_file != '' {
		args << '--icon-file'
		args << icon_file
	}
	for p in plugins {
		if p.trim_space() != '' {
			args << '--plugin'
			args << p.trim_space()
		}
	}
	return args
}

// build_appimagetool_args constructs the `appimagetool` argv, passing
// `--runtime-file <path>` whenever a pinned runtime file is configured.
pub fn build_appimagetool_args(tool string, appdir_root string, out_path string, runtime_file string) []string {
	mut args := [tool, '--no-appstream']
	if runtime_file.trim_space() != '' {
		args << '--runtime-file'
		args << runtime_file.trim_space()
	}
	args << appdir_root
	args << out_path
	return args
}

// resolve_and_verify_appimage_binary resolves `explicit_path` (relative to `source_dir`
// or absolute) or falls back to `fallback_cmd` on `PATH`, and verifies SHA-256
// when `expected_sha256` is non-empty.
pub fn resolve_and_verify_appimage_binary(source_dir string, label string, explicit_path string, fallback_cmd string, expected_sha256 string) !string {
	mut resolved := ''
	if explicit_path.trim_space() != '' {
		raw := explicit_path.trim_space()
		resolved = if os.is_abs_path(raw) { raw } else { os.join_path(source_dir, raw) }
		if !os.is_file(resolved) {
			return AppImageBuildError{
				message: '${label} not found at "${resolved}"'
			}
		}
	} else if fallback_cmd != '' {
		resolved = os.find_abs_path_of_executable(fallback_cmd) or {
			return AppImageBuildError{
				message: '${fallback_cmd} not found on PATH; cannot build .AppImage (use materialize_appdir for AppDir staging)'
			}
		}
	}
	if resolved != '' && expected_sha256.trim_space() != '' {
		actual := compute_sha256_file(resolved) or {
			return AppImageBuildError{
				message: 'failed computing SHA-256 of ${label} "${resolved}": ${err.msg()}'
			}
		}
		want := expected_sha256.trim_space().to_lower()
		if actual.to_lower() != want {
			return AppImageBuildError{
				message: '${label} SHA-256 mismatch for "${resolved}": got ${actual}, want ${want}'
			}
		}
	}
	return resolved
}

fn pkg_config_variable(pkg string, var_name string) string {
	pc := os.find_abs_path_of_executable('pkg-config') or { return '' }
	res := os.exec([pc, '--variable=${var_name}', pkg])
	if res.exit_code != 0 {
		return ''
	}
	return res.output.trim_space()
}

// discover_linux_webkit_helper_dirs returns candidate directories containing
// WebKitGTK helper binaries, querying `pkg-config` first and falling back to
// standard multiarch system directories.
pub fn discover_linux_webkit_helper_dirs() []string {
	mut dirs := []string{}
	for var_name in ['libexecdir', 'libdir'] {
		base := pkg_config_variable('webkit2gtk-4.1', var_name)
		if base != '' {
			sub := os.join_path(base, 'webkit2gtk-4.1')
			if sub !in dirs {
				dirs << sub
			}
			if base !in dirs {
				dirs << base
			}
		}
	}
	for fallback in [
		'/usr/lib/x86_64-linux-gnu/webkit2gtk-4.1',
		'/usr/lib/aarch64-linux-gnu/webkit2gtk-4.1',
		'/usr/libexec/webkit2gtk-4.1',
		'/usr/lib/webkit2gtk-4.1',
		'/usr/lib64/webkit2gtk-4.1',
	] {
		if fallback !in dirs {
			dirs << fallback
		}
	}
	return dirs
}

// discover_linux_gstreamer_plugin_dirs returns candidate directories containing
// GStreamer 1.0 `.so` plugins, querying `pkg-config --variable=pluginsdir` first.
pub fn discover_linux_gstreamer_plugin_dirs() []string {
	mut dirs := []string{}
	pc_dir := pkg_config_variable('gstreamer-1.0', 'pluginsdir')
	if pc_dir != '' {
		dirs << pc_dir
	}
	for fallback in [
		'/usr/lib/x86_64-linux-gnu/gstreamer-1.0',
		'/usr/lib/aarch64-linux-gnu/gstreamer-1.0',
		'/usr/lib/gstreamer-1.0',
		'/usr/lib64/gstreamer-1.0',
	] {
		if fallback !in dirs {
			dirs << fallback
		}
	}
	return dirs
}

// stage_linux_webkit_helpers_from_dirs copies WebKitGTK helper binaries
// (`WebKitWebProcess`, `WebKitNetworkProcess`, optional `WebKitGPUProcess`) from
// `search_dirs` into `out_dir/usr/libexec/webkit2gtk-4.1/`, failing on copy errors
// or when required WebKitGTK helpers cannot be located.
pub fn stage_linux_webkit_helpers_from_dirs(out_dir string, search_dirs []string) ![]string {
	required_helpers := ['WebKitWebProcess', 'WebKitNetworkProcess']
	optional_helpers := ['WebKitGPUProcess']
	dest_dir := os.join_path(out_dir, 'usr', 'libexec', 'webkit2gtk-4.1')
	mut staged := []string{}
	mut found_dir := ''
	for dir in search_dirs {
		if !os.is_dir(dir) {
			continue
		}
		if os.is_file(os.join_path(dir, 'WebKitWebProcess')) {
			found_dir = dir
			break
		}
	}
	if found_dir == '' {
		return AppImageBuildError{
			message: 'WebKitGTK helper binaries (WebKitWebProcess, WebKitNetworkProcess) not found in any searched directory: ${search_dirs.join(', ')}'
		}
	}
	os.mkdir_all(dest_dir) or {
		return AppImageBuildError{
			message: 'failed creating WebKitGTK helper directory "${dest_dir}": ${err.msg()}'
		}
	}
	for h in required_helpers {
		src := os.join_path(found_dir, h)
		if !os.is_file(src) {
			return AppImageBuildError{
				message: 'required WebKitGTK helper "${h}" missing from "${found_dir}"'
			}
		}
		dst := os.join_path(dest_dir, h)
		os.cp(src, dst) or {
			return AppImageBuildError{
				message: 'failed copying WebKitGTK helper "${src}" to "${dst}": ${err.msg()}'
			}
		}
		$if !windows {
			os.chmod(dst, 0o755) or {
				return AppImageBuildError{
					message: 'failed setting permissions on WebKitGTK helper "${dst}": ${err.msg()}'
				}
			}
		}
		staged << 'usr/libexec/webkit2gtk-4.1/${h}'
	}
	for h in optional_helpers {
		src := os.join_path(found_dir, h)
		if !os.is_file(src) {
			continue
		}
		dst := os.join_path(dest_dir, h)
		os.cp(src, dst) or {
			return AppImageBuildError{
				message: 'failed copying WebKitGTK helper "${src}" to "${dst}": ${err.msg()}'
			}
		}
		$if !windows {
			os.chmod(dst, 0o755) or {}
		}
		staged << 'usr/libexec/webkit2gtk-4.1/${h}'
	}
	return staged
}

// stage_linux_webkit_helpers_strict discovers and stages WebKitGTK helpers,
// returning an error if required helpers are missing or copying fails.
pub fn stage_linux_webkit_helpers_strict(out_dir string) ![]string {
	return stage_linux_webkit_helpers_from_dirs(out_dir, discover_linux_webkit_helper_dirs())
}

// stage_linux_webkit_helpers copies WebKitGTK helper binaries into
// `out_dir/usr/libexec/webkit2gtk-4.1/` when present on the host.
pub fn stage_linux_webkit_helpers(out_dir string) []string {
	return stage_linux_webkit_helpers_strict(out_dir) or { []string{} }
}

// appimage_plan returns the relative paths inside an AppImage AppDir tree.
pub fn (c PackageConfig) appimage_plan() ![]string {
	c.validate()!
	mut plan := []string{}
	plan << 'AppRun'
	plan << '${c.name}.desktop'
	plan << 'usr/bin/${c.name}'
	plan << 'usr/share/applications/${c.name}.desktop'
	if c.has_xdg_mime_package() {
		plan << 'usr/share/mime/packages/${c.name}.xml'
	}
	for eb in c.external_bins {
		plan << 'usr/bin/${canonical_external_bin_name(eb, 'linux')}'
	}
	if c.icon != '' {
		icon_base := base_name(c.icon)
		plan << icon_base
		plan << '.DirIcon'
		plan << 'usr/share/icons/hicolor/256x256/apps/${icon_base}'
	}
	return plan
}

// build_linux_patchelf_args constructs the `patchelf` invocation used to rewrite
// `$ORIGIN/../lib` RPATHs inside bundled AppImage binaries.
pub fn build_linux_patchelf_args(patchelf_bin string, target_bin string, rpath string) []string {
	return [patchelf_bin, '--set-rpath', rpath, target_bin]
}

fn is_linux_base_system_lib(soname string) bool {
	base_prefixes := [
		'libc.so',
		'libm.so',
		'libdl.so',
		'libpthread.so',
		'librt.so',
		'libresolv.so',
		'ld-linux',
		'linux-vdso',
		'libgcc_s.so',
		'libstdc++.so',
		'libdrm.so',
		'libGL.so',
		'libGLX.so',
		'libGLdispatch.so',
		'libEGL.so',
		'libX11.so',
		'libxcb.so',
	]
	for p in base_prefixes {
		if soname.starts_with(p) {
			return true
		}
	}
	return false
}

// parse_ldd_shared_libs extracts resolved absolute `.so` paths from `ldd` output,
// skipping core glibc/graphics base system libraries that must stay host-provided.
pub fn parse_ldd_shared_libs(ldd_output string) []string {
	mut libs := []string{}
	for line in ldd_output.split('\n') {
		trimmed := line.trim_space()
		arrow := trimmed.index('=>') or { continue }
		soname := trimmed[..arrow].trim_space()
		if is_linux_base_system_lib(soname) {
			continue
		}
		rest := trimmed[arrow + 2..].trim_space()
		if !rest.starts_with('/') {
			continue
		}
		parts := rest.split_any(' \t')
		if parts.len > 0 && parts[0].starts_with('/') && parts[0] !in libs {
			libs << parts[0]
		}
	}
	return libs
}

fn stage_elf_dependencies(elf_path string, usr_lib_dir string, mut staged_libs map[string]bool) ![]string {
	ldd_bin := os.find_abs_path_of_executable('ldd') or { return []string{} }
	res := os.exec([ldd_bin, elf_path])
	if res.exit_code != 0 {
		return []string{}
	}
	mut added := []string{}
	for lib_src in parse_ldd_shared_libs(res.output) {
		if !os.is_file(lib_src) {
			continue
		}
		lib_name := os.base(lib_src)
		if lib_name in staged_libs {
			continue
		}
		os.mkdir_all(usr_lib_dir) or {
			return AppImageBuildError{
				message: 'failed creating AppDir library directory "${usr_lib_dir}": ${err.msg()}'
			}
		}
		dst := os.join_path(usr_lib_dir, lib_name)
		if !os.is_file(dst) {
			os.cp(lib_src, dst) or {
				return AppImageBuildError{
					message: 'failed staging shared library dependency "${lib_src}" -> "${dst}": ${err.msg()}'
				}
			}
		}
		staged_libs[lib_name] = true
		added << 'usr/lib/${lib_name}'
	}
	return added
}

// stage_linux_media_framework_from_dirs stages GStreamer 1.0 plugins from
// `plugin_dirs` into `out_dir/usr/lib/gstreamer-1.0`, stages non-base shared
// library dependencies into `out_dir/usr/lib/`, and rewrites ELF RPATHs via
// `patchelf`. Fails clearly if plugins are missing, copying fails, or `patchelf`
// is missing or exits non-zero.
pub fn stage_linux_media_framework_from_dirs(app_bin string, out_dir string, plugin_dirs []string, patchelf_bin string) ![]string {
	mut chosen_dir := ''
	mut so_entries := []string{}
	for cand in plugin_dirs {
		if !os.is_dir(cand) {
			continue
		}
		entries := os.ls(cand) or {
			return AppImageBuildError{
				message: 'failed listing GStreamer plugin directory "${cand}": ${err.msg()}'
			}
		}
		mut found := []string{}
		for entry in entries {
			if entry.ends_with('.so') && os.is_file(os.join_path(cand, entry)) {
				found << entry
			}
		}
		if found.len > 0 {
			found.sort()
			chosen_dir = cand
			so_entries = found.clone()
			break
		}
	}
	if chosen_dir == '' || so_entries.len == 0 {
		return AppImageBuildError{
			message: 'bundle_media_framework is enabled, but no GStreamer 1.0 (.so) plugins were found in: ${plugin_dirs.join(', ')}'
		}
	}
	gst_lib_dir := os.join_path(out_dir, 'usr', 'lib', 'gstreamer-1.0')
	usr_lib_dir := os.join_path(out_dir, 'usr', 'lib')
	os.mkdir_all(gst_lib_dir) or {
		return AppImageBuildError{
			message: 'failed creating GStreamer plugin directory "${gst_lib_dir}": ${err.msg()}'
		}
	}
	mut staged := []string{}
	mut staged_libs := map[string]bool{}
	for entry in so_entries {
		src := os.join_path(chosen_dir, entry)
		dst := os.join_path(gst_lib_dir, entry)
		os.cp(src, dst) or {
			return AppImageBuildError{
				message: 'failed copying GStreamer plugin "${src}" to "${dst}": ${err.msg()}'
			}
		}
		staged << 'usr/lib/gstreamer-1.0/${entry}'
		staged << stage_elf_dependencies(dst, usr_lib_dir, mut staged_libs)!
	}

	resolved_patchelf := if patchelf_bin.trim_space() != '' {
		patchelf_bin.trim_space()
	} else {
		os.find_abs_path_of_executable('patchelf') or {
			return AppImageBuildError{
				message: 'patchelf not found on PATH; required when bundle_media_framework is enabled to rewrite AppImage RPATHs'
			}
		}
	}
	pe_res := os.exec(build_linux_patchelf_args(resolved_patchelf, app_bin, '\$ORIGIN/../lib'))
	if pe_res.exit_code != 0 {
		return AppImageBuildError{
			message: 'patchelf failed on "${app_bin}" (exit ${pe_res.exit_code}): ${pe_res.output.trim_space()}'
		}
	}
	return staged
}

// stage_linux_media_framework_strict discovers GStreamer plugins via `pkg-config`
// and stages plugins, dependencies, and RPATHs strictly (failing on any missing tool/file).
pub fn stage_linux_media_framework_strict(app_bin string, out_dir string) ![]string {
	return stage_linux_media_framework_from_dirs(app_bin, out_dir, discover_linux_gstreamer_plugin_dirs(),
		'')
}

// verify_appdir_before_pack validates that a finished AppDir contains the required
// entrypoints and, when `appimage_full_bundle` or `bundle_media_framework` is enabled,
// the expected bundled WebKitGTK helpers, shared libraries, and GStreamer plugins.
pub fn (c PackageConfig) verify_appdir_before_pack(appdir_root string) ! {
	apprun := os.join_path(appdir_root, 'AppRun')
	if !os.is_file(apprun) {
		return AppImageBuildError{
			message: 'AppDir verification failed: missing AppRun at "${apprun}"'
		}
	}
	desktop := os.join_path(appdir_root, '${c.name}.desktop')
	if !os.is_file(desktop) {
		return AppImageBuildError{
			message: 'AppDir verification failed: missing desktop file "${desktop}"'
		}
	}
	app_bin := os.join_path(appdir_root, 'usr', 'bin', c.name)
	if !os.is_file(app_bin) {
		return AppImageBuildError{
			message: 'AppDir verification failed: missing application binary "${app_bin}"'
		}
	}
	if c.appimage_full_bundle {
		for helper in ['WebKitWebProcess', 'WebKitNetworkProcess'] {
			hp := os.join_path(appdir_root, 'usr', 'libexec', 'webkit2gtk-4.1', helper)
			if !os.is_file(hp) {
				return AppImageBuildError{
					message: 'full AppImage verification failed: missing WebKitGTK helper "${hp}"'
				}
			}
		}
		lib_dir := os.join_path(appdir_root, 'usr', 'lib')
		mut has_so := false
		if os.is_dir(lib_dir) {
			for entry in os.ls(lib_dir) or { []string{} } {
				if entry.contains('.so') {
					has_so = true
					break
				}
			}
		}
		if !has_so {
			return AppImageBuildError{
				message: 'full AppImage verification failed: no bundled shared libraries found under "${lib_dir}"'
			}
		}
	}
	if c.bundle_media_framework {
		gst_dir := os.join_path(appdir_root, 'usr', 'lib', 'gstreamer-1.0')
		mut has_gst := false
		if os.is_dir(gst_dir) {
			for entry in os.ls(gst_dir) or { []string{} } {
				if entry.ends_with('.so') {
					has_gst = true
					break
				}
			}
		}
		if !has_gst {
			return AppImageBuildError{
				message: 'AppImage media verification failed: bundle_media_framework is set but no GStreamer plugins exist under "${gst_dir}"'
			}
		}
	}
}

// resolve_full_appimage_linuxdeploy resolves `linuxdeploy` and all required
// `linuxdeploy-plugin-*.sh` plugins for a full AppImage build, failing loudly
// if any required tool or plugin is missing from `PATH`.
pub fn (c PackageConfig) resolve_full_appimage_linuxdeploy() !(string, []string) {
	ldeploy := os.find_abs_path_of_executable('linuxdeploy') or {
		return AppImageBuildError{
			message: 'appimage_full_bundle requires linuxdeploy on PATH, but linuxdeploy was not found'
		}
	}
	mut plugins := []string{}
	_ := os.find_abs_path_of_executable('linuxdeploy-plugin-gtk.sh') or {
		return AppImageBuildError{
			message: 'appimage_full_bundle requires linuxdeploy-plugin-gtk.sh on PATH, but it was not found'
		}
	}
	plugins << 'gtk'
	if c.bundle_media_framework {
		_ := os.find_abs_path_of_executable('linuxdeploy-plugin-gstreamer.sh') or {
			return AppImageBuildError{
				message: 'appimage_full_bundle with bundle_media_framework requires linuxdeploy-plugin-gstreamer.sh on PATH, but it was not found'
			}
		}
		plugins << 'gstreamer'
	} else if _ := os.find_abs_path_of_executable('linuxdeploy-plugin-gstreamer.sh') {
		plugins << 'gstreamer'
	}
	return ldeploy, plugins
}

fn (c PackageConfig) materialize_appdir_base(source_dir string, out_dir string) ![]string {
	plan := c.appimage_plan()!
	bin_src := resolve_bundle_source(source_dir, 'binary', c.binary)!
	mut icon_src := ''
	if c.icon != '' {
		icon_src = resolve_bundle_source(source_dir, 'icon', c.icon)!
	}
	resolved_bins := resolve_external_bins_for_target(source_dir, c.external_bins, c.name, 'linux',
		c.architecture)!
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'linux', c.architecture)!
	}
	apprun := c.appimage_apprun()!
	entry := c.desktop_entry()!
	mut mime_xml := ''
	if c.has_xdg_mime_package() {
		mime_xml = c.xdg_mime_package_xml()!
	}
	mut written := []string{}
	for rel in plan {
		dest := os.join_path(out_dir, rel)
		os.mkdir_all(os.dir(dest))!
		if rel == 'AppRun' {
			os.write_file(dest, apprun)!
			$if !windows {
				os.chmod(dest, 0o755)!
			}
		} else if rel.ends_with('.desktop') {
			os.write_file(dest, entry)!
			$if !windows {
				os.chmod(dest, 0o644) or {}
			}
		} else if rel == 'usr/share/mime/packages/${c.name}.xml' {
			os.write_file(dest, mime_xml)!
			$if !windows {
				os.chmod(dest, 0o644) or {}
			}
		} else if rel == 'usr/bin/${c.name}' {
			os.cp(bin_src, dest)!
			$if !windows {
				os.chmod(dest, 0o755)!
			}
		} else if rel.starts_with('usr/bin/') {
			eb_name := base_name(rel)
			for rb in resolved_bins {
				if rb.canonical_name == eb_name {
					os.cp(rb.src_abs, dest)!
					$if !windows {
						os.chmod(dest, 0o755)!
					}
					break
				}
			}
		} else {
			os.cp(icon_src, dest)!
			$if !windows {
				os.chmod(dest, 0o644) or {}
			}
		}
		written << rel
	}
	if c.resources_dir != '' {
		written << copy_resources_tree(source_dir, c.resources_dir, os.join_path(out_dir, 'usr',
			'share', c.name, 'dist'), 'usr/share/${c.name}/dist')!
	}
	if res_entries.len > 0 {
		written << stage_resources(source_dir, res_entries, os.join_path(out_dir, 'usr', 'lib',
			c.name, 'resources'), 'usr/lib/${c.name}/resources', 'linux', c.architecture)!
	}
	return written
}

// materialize_appdir writes a valid AppImage `AppDir` tree into `out_dir`.
pub fn (c PackageConfig) materialize_appdir(source_dir string, out_dir string) ![]string {
	return c.materialize_appdir_base(source_dir, out_dir)
}

// appimage_file_name returns the conventional `.AppImage` filename.
pub fn (c PackageConfig) appimage_file_name() !string {
	c.validate()!
	arch := if c.architecture != '' { c.architecture } else { 'x86_64' }
	return '${c.name}-${c.version}-${arch}.AppImage'
}

// build_appimage materializes an `AppDir` under `appdir_root` and builds a real
// `.AppImage` beside it using `appimagetool`. Supports pinned `appimagetool_path`,
// `--runtime-file` via `appimage_runtime_file`, SHA-256 verification, and
// fail-closed `appimage_full_bundle` / `bundle_media_framework` staging + verification.
pub fn (c PackageConfig) build_appimage(source_dir string, appdir_root string) !string {
	c.validate()!
	$if !linux {
		return AppImageBuildError{
			message: 'building an AppImage requires Linux with appimagetool; this platform is not Linux'
		}
	}
	tool := resolve_and_verify_appimage_binary(source_dir, 'appimagetool', c.appimagetool_path,
		'appimagetool', c.appimagetool_sha256)!
	runtime_file := if c.appimage_runtime_file.trim_space() != '' {
		resolve_and_verify_appimage_binary(source_dir, 'appimage_runtime_file', c.appimage_runtime_file,
			'', c.appimage_runtime_sha256)!
	} else {
		''
	}
	mut ldeploy := ''
	mut ld_plugins := []string{}
	if c.appimage_full_bundle {
		ldeploy, ld_plugins = c.resolve_full_appimage_linuxdeploy()!
	}

	c.materialize_appdir_base(source_dir, appdir_root)!
	app_bin := os.join_path(appdir_root, 'usr', 'bin', c.name)
	if c.bundle_media_framework {
		stage_linux_media_framework_strict(app_bin, appdir_root)!
	}
	if c.appimage_full_bundle {
		stage_linux_webkit_helpers_strict(appdir_root)!
		desktop_p := os.join_path(appdir_root, '${c.name}.desktop')
		icon_p := if c.icon != '' {
			os.join_path(appdir_root, base_name(c.icon))
		} else {
			''
		}
		ld_res := os.exec(build_linuxdeploy_args(ldeploy, appdir_root, desktop_p, icon_p,
			ld_plugins))
		if ld_res.exit_code != 0 {
			return AppImageBuildError{
				message: 'linuxdeploy failed (exit ${ld_res.exit_code}): ${ld_res.output.trim_space()}'
			}
		}
	}
	c.verify_appdir_before_pack(appdir_root)!

	file_name := c.appimage_file_name()!
	parent := os.dir(appdir_root.trim_right('/'))
	os.mkdir_all(parent)!
	out_path := os.join_path(parent, file_name)
	if os.exists(out_path) {
		os.rm(out_path)!
	}
	args := build_appimagetool_args(tool, appdir_root, out_path, runtime_file)
	result := os.exec(args)
	if result.exit_code != 0 {
		if os.exists(out_path) {
			os.rm(out_path) or {}
		}
		return AppImageBuildError{
			message: 'appimagetool failed (exit ${result.exit_code}): ${result.output.trim_space()}'
		}
	}
	if !os.is_file(out_path) || os.file_size(out_path) == 0 {
		return AppImageBuildError{
			message: 'appimagetool reported success but produced no AppImage at ${out_path}'
		}
	}
	return out_path
}

// rpm_arch returns the RPM architecture corresponding to `PackageConfig.architecture`.
pub fn (c PackageConfig) rpm_arch() string {
	return match c.architecture {
		'', 'amd64' { 'x86_64' }
		'arm64' { 'aarch64' }
		else { c.architecture }
	}
}

// rpm_package_file_name returns `<name>-<version>-<release>.<arch>.rpm`.
pub fn (c PackageConfig) rpm_package_file_name() !string {
	c.validate()!
	rel := if c.rpm.release.trim_space() != '' { c.rpm.release.trim_space() } else { '1' }
	return '${c.name}-${c.version}-${rel}.${c.rpm_arch()}.rpm'
}

// rpm_spec renders a valid RPM `.spec` file for `PackageConfig`.
pub fn (c PackageConfig) rpm_spec() !string {
	return c.rpm_spec_with_scripts('', '', '', '')
}

// rpm_spec_with_scripts renders a valid RPM `.spec` file including configured
// relationships, extra files, and optional `%pre`/`%post`/`%preun`/`%postun` bodies.
pub fn (c PackageConfig) rpm_spec_with_scripts(pre_body string, post_body string, preun_body string, postun_body string) !string {
	c.validate()!
	lic := if c.license.trim_space() != '' { c.license.trim_space() } else { 'MIT' }
	summary := if c.description.trim_space() != '' {
		c.description.trim_space()
	} else {
		'${c.name} desktop application'
	}
	rpm_ver := c.version.replace('-', '~')
	rpm_rel := if c.rpm.release.trim_space() != '' { c.rpm.release.trim_space() } else { '1' }
	mut lines := []string{}
	lines << 'Name:           ${c.name}'
	lines << 'Version:        ${rpm_ver}'
	lines << 'Release:        ${rpm_rel}'
	lines << 'Summary:        ${summary}'
	lines << 'License:        ${lic}'
	if c.homepage.trim_space() != '' {
		lines << 'URL:            ${c.homepage.trim_space()}'
	}
	for dep in c.rpm.depends {
		lines << 'Requires:       ${dep}'
	}
	for rec in c.rpm.recommends {
		lines << 'Recommends:     ${rec}'
	}
	for prov in c.rpm.provides {
		lines << 'Provides:       ${prov}'
	}
	for conf in c.rpm.conflicts {
		lines << 'Conflicts:      ${conf}'
	}
	for repl in c.rpm.replaces {
		lines << 'Obsoletes:      ${repl}'
	}
	lines << ''
	lines << '%description'
	lines << summary
	lines << ''
	lines << '%install'
	lines << 'mkdir -p %{buildroot}/usr/bin %{buildroot}/usr/share/applications'
	lines << 'cp -a %{_sourcedir}/${c.name} %{buildroot}/usr/bin/${c.name}'
	for eb in c.external_bins {
		eb_name := canonical_external_bin_name(eb, 'linux')
		lines << 'cp -a %{_sourcedir}/${eb_name} %{buildroot}/usr/bin/${eb_name}'
	}
	lines << 'cp -a %{_sourcedir}/${c.name}.desktop %{buildroot}/usr/share/applications/${c.name}.desktop'
	if c.has_xdg_mime_package() {
		lines << 'mkdir -p %{buildroot}/usr/share/mime/packages'
		lines << 'cp -a %{_sourcedir}/${c.name}.xml %{buildroot}/usr/share/mime/packages/${c.name}.xml'
	}
	if c.icon != '' {
		icon_base := base_name(c.icon)
		lines << 'mkdir -p %{buildroot}/usr/share/icons/hicolor/256x256/apps'
		lines << 'cp -a %{_sourcedir}/${icon_base} %{buildroot}/usr/share/icons/hicolor/256x256/apps/${icon_base}'
	}
	if c.effective_resources().len > 0 {
		lines << 'mkdir -p %{buildroot}/usr/lib/${c.name}/resources'
		lines << 'cp -a %{_sourcedir}/resources/. %{buildroot}/usr/lib/${c.name}/resources/'
	}
	if c.resources_dir != '' {
		lines << 'mkdir -p %{buildroot}/usr/share/${c.name}/dist'
		lines << 'cp -a %{_sourcedir}/dist/. %{buildroot}/usr/share/${c.name}/dist/'
	}
	mut extra_file_keys := c.rpm.files.keys()
	extra_file_keys.sort()
	for idx, dst_raw in extra_file_keys {
		dst_clean := '/' + dst_raw.trim_space().trim_left('/')
		dst_dir := os.dir(dst_clean)
		lines << 'mkdir -p %{buildroot}${dst_dir}'
		lines << 'cp -a %{_sourcedir}/extra_file_${idx} %{buildroot}${dst_clean}'
	}
	if strip_shebang(pre_body) != '' {
		lines << ''
		lines << '%pre'
		lines << strip_shebang(pre_body)
	}
	if strip_shebang(post_body) != '' {
		lines << ''
		lines << '%post'
		lines << strip_shebang(post_body)
	}
	if strip_shebang(preun_body) != '' {
		lines << ''
		lines << '%preun'
		lines << strip_shebang(preun_body)
	}
	if strip_shebang(postun_body) != '' {
		lines << ''
		lines << '%postun'
		lines << strip_shebang(postun_body)
	}
	lines << ''
	lines << '%files'
	lines << '/usr/bin/${c.name}'
	for eb in c.external_bins {
		lines << '/usr/bin/${canonical_external_bin_name(eb, 'linux')}'
	}
	lines << '/usr/share/applications/${c.name}.desktop'
	if c.has_xdg_mime_package() {
		lines << '/usr/share/mime/packages/${c.name}.xml'
	}
	if c.icon != '' {
		lines << '/usr/share/icons/hicolor/256x256/apps/${base_name(c.icon)}'
	}
	if c.effective_resources().len > 0 {
		lines << '/usr/lib/${c.name}/resources'
	}
	if c.resources_dir != '' {
		lines << '/usr/share/${c.name}/dist'
	}
	for dst_raw in extra_file_keys {
		lines << '/' + dst_raw.trim_space().trim_left('/')
	}
	return lines.join('\n') + '\n'
}

// rpm_stage_plan returns the staged source files prepared before `rpmbuild`.
pub fn (c PackageConfig) rpm_stage_plan() ![]string {
	c.validate()!
	mut plan := ['SPECS/${c.name}.spec', 'SOURCES/${c.name}', 'SOURCES/${c.name}.desktop']
	if c.has_xdg_mime_package() {
		plan << 'SOURCES/${c.name}.xml'
	}
	for eb in c.external_bins {
		plan << 'SOURCES/${canonical_external_bin_name(eb, 'linux')}'
	}
	if c.icon != '' {
		plan << 'SOURCES/${base_name(c.icon)}'
	}
	return plan
}

// materialize_rpm_staging writes an `rpmbuild` topdir tree under `out_dir`.
pub fn (c PackageConfig) materialize_rpm_staging(source_dir string, out_dir string) ![]string {
	mut plan := c.rpm_stage_plan()!
	bin_src := resolve_bundle_source(source_dir, 'binary', c.binary)!
	mut icon_src := ''
	if c.icon != '' {
		icon_src = resolve_bundle_source(source_dir, 'icon', c.icon)!
	}
	resolved_bins := resolve_external_bins_for_target(source_dir, c.external_bins, c.name, 'linux',
		c.architecture)!
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'linux', c.architecture)!
	}
	mut pre_body := ''
	if c.rpm.pre_install_script != '' {
		pre_body = os.read_file(resolve_bundle_source(source_dir, 'rpm.pre_install_script',
			c.rpm.pre_install_script)!)!
	}
	mut post_body := ''
	if c.rpm.post_install_script != '' {
		post_body = os.read_file(resolve_bundle_source(source_dir, 'rpm.post_install_script',
			c.rpm.post_install_script)!)!
	}
	mut preun_body := ''
	if c.rpm.pre_remove_script != '' {
		preun_body = os.read_file(resolve_bundle_source(source_dir, 'rpm.pre_remove_script',
			c.rpm.pre_remove_script)!)!
	}
	mut postun_body := ''
	if c.rpm.post_remove_script != '' {
		postun_body = os.read_file(resolve_bundle_source(source_dir, 'rpm.post_remove_script',
			c.rpm.post_remove_script)!)!
	}
	spec := c.rpm_spec_with_scripts(pre_body, post_body, preun_body, postun_body)!
	entry := c.desktop_entry()!
	for sub in ['BUILD', 'RPMS', 'SOURCES', 'SPECS', 'SRPMS'] {
		os.mkdir_all(os.join_path(out_dir, sub))!
	}
	os.write_file(os.join_path(out_dir, 'SPECS', '${c.name}.spec'), spec)!
	bin_dst := os.join_path(out_dir, 'SOURCES', c.name)
	os.cp(bin_src, bin_dst)!
	$if !windows {
		os.chmod(bin_dst, 0o755)!
	}
	for rb in resolved_bins {
		eb_dst := os.join_path(out_dir, 'SOURCES', rb.canonical_name)
		os.cp(rb.src_abs, eb_dst)!
		$if !windows {
			os.chmod(eb_dst, 0o755)!
		}
	}
	os.write_file(os.join_path(out_dir, 'SOURCES', '${c.name}.desktop'), entry)!
	if c.has_xdg_mime_package() {
		os.write_file(os.join_path(out_dir, 'SOURCES', '${c.name}.xml'), c.xdg_mime_package_xml()!)!
	}
	if c.icon != '' {
		os.cp(icon_src, os.join_path(out_dir, 'SOURCES', base_name(c.icon)))!
	}
	mut extra_file_keys := c.rpm.files.keys()
	extra_file_keys.sort()
	for idx, dst_raw in extra_file_keys {
		src_rel := c.rpm.files[dst_raw] or { continue }
		src_abs := resolve_bundle_source(source_dir, 'rpm.files', src_rel)!
		os.cp(src_abs, os.join_path(out_dir, 'SOURCES', 'extra_file_${idx}'))!
		plan << 'SOURCES/extra_file_${idx}'
	}
	if res_entries.len > 0 {
		plan << stage_resources(source_dir, res_entries, os.join_path(out_dir, 'SOURCES',
			'resources'), 'SOURCES/resources', 'linux', c.architecture)!
	}
	if c.resources_dir != '' {
		plan << copy_resources_tree(source_dir, c.resources_dir, os.join_path(out_dir, 'SOURCES',
			'dist'), 'SOURCES/dist')!
	}
	return plan
}

// build_rpm_package stages an RPM topdir and invokes `rpmbuild -bb` on Linux.
pub fn (c PackageConfig) build_rpm_package(source_dir string, topdir string) !string {
	c.validate()!
	$if !linux {
		return RpmBuildError{
			message: 'building an .rpm requires Linux with rpmbuild; this platform is not Linux'
		}
	}
	tool := os.find_abs_path_of_executable('rpmbuild') or {
		return RpmBuildError{
			message: 'rpmbuild not found on PATH; cannot build .rpm (use materialize_rpm_staging for staging only)'
		}
	}
	c.materialize_rpm_staging(source_dir, topdir)!
	spec_path := os.join_path(topdir, 'SPECS', '${c.name}.spec')
	res := os.exec([tool, '--define', '_topdir ${os.abs_path(topdir)}', '--target', c.rpm_arch(),
		'-bb', spec_path])
	if res.exit_code != 0 {
		return RpmBuildError{
			message: 'rpmbuild failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
	arch_dir := os.join_path(topdir, 'RPMS', c.rpm_arch())
	entries := os.ls(arch_dir) or { []string{} }
	for e in entries {
		if e.ends_with('.rpm') {
			return os.join_path(arch_dir, e)
		}
	}
	return RpmBuildError{
		message: 'rpmbuild completed but no .rpm was found under ${arch_dir}'
	}
}

// tar_gz_file_name returns the portable `.tar.gz` filename for `PackageConfig`.
pub fn (c PackageConfig) tar_gz_file_name() !string {
	c.validate()!
	arch := if c.architecture != '' { c.architecture } else { 'linux-x64' }
	return '${c.name}-${c.version}-${arch}.tar.gz'
}

// effective_epoch returns `deterministic_epoch`, `SOURCE_DATE_EPOCH`, or `default_deterministic_epoch`.
pub fn (c PackageConfig) effective_epoch() i64 {
	if c.deterministic_epoch > 0 {
		return c.deterministic_epoch
	}
	env_epoch := os.getenv('SOURCE_DATE_EPOCH').trim_space()
	if env_epoch != '' {
		parsed := env_epoch.i64()
		if parsed > 0 {
			return parsed
		}
	}
	return default_deterministic_epoch
}

// TarArchiveEntry represents one deterministic POSIX ustar entry.
struct TarArchiveEntry {
	archive_path string
	src_path     string
	is_dir       bool
	mode         u32
	size         u64
}

fn tar_write_octal(mut hdr []u8, offset int, width int, val u64) {
	// Format `width - 1` zero-padded octal digits followed by NUL.
	digits := width - 1
	mut v := val
	for i := digits - 1; i >= 0; i-- {
		hdr[offset + i] = u8(`0` + (v & 7))
		v >>= 3
	}
	hdr[offset + digits] = 0
}

fn tar_write_str(mut hdr []u8, offset int, max_len int, s string) {
	n := if s.len < max_len { s.len } else { max_len }
	for i in 0 .. n {
		hdr[offset + i] = s[i]
	}
}

fn tar_split_ustar_path(path string) !(string, string) {
	if path.len <= 100 {
		return '', path
	}
	if path.len > 256 {
		return error('tar entry path exceeds POSIX ustar 256-byte limit: "${path}"')
	}
	mut split_at := -1
	for i in 0 .. path.len {
		if path[i] == `/` && i > 0 && i <= 155 && (path.len - i - 1) <= 100 {
			split_at = i
		}
	}
	if split_at < 0 {
		return error('tar entry path cannot be split into ustar prefix+name: "${path}"')
	}
	return path[..split_at], path[split_at + 1..]
}

fn append_ustar_header(mut out []u8, entry TarArchiveEntry, epoch i64) ! {
	prefix, name := tar_split_ustar_path(entry.archive_path)!
	mut hdr := []u8{len: 512, init: 0}
	tar_write_str(mut hdr, 0, 100, name)
	tar_write_octal(mut hdr, 100, 8, u64(entry.mode))
	tar_write_octal(mut hdr, 108, 8, 0)
	tar_write_octal(mut hdr, 116, 8, 0)
	tar_write_octal(mut hdr, 124, 12, if entry.is_dir { u64(0) } else { entry.size })
	tar_write_octal(mut hdr, 136, 12, if epoch > 0 { u64(epoch) } else { u64(0) })
	for i in 148 .. 156 {
		hdr[i] = ` `
	}
	hdr[156] = if entry.is_dir { u8(`5`) } else { u8(`0`) }
	tar_write_str(mut hdr, 257, 6, 'ustar')
	hdr[262] = 0
	hdr[263] = `0`
	hdr[264] = `0`
	tar_write_str(mut hdr, 265, 32, 'root')
	tar_write_str(mut hdr, 297, 32, 'root')
	tar_write_octal(mut hdr, 329, 8, 0)
	tar_write_octal(mut hdr, 337, 8, 0)
	if prefix != '' {
		tar_write_str(mut hdr, 345, 155, prefix)
	}
	mut sum := u64(0)
	for b in hdr {
		sum += u64(b)
	}
	tar_write_octal(mut hdr, 148, 7, sum)
	hdr[155] = ` `
	out << hdr
}

fn collect_tar_entries(abs_dir string, arc_prefix string, mut entries []TarArchiveEntry) ! {
	entries << TarArchiveEntry{
		archive_path: '${arc_prefix}/'
		src_path:     abs_dir
		is_dir:       true
		mode:         0o755
		size:         0
	}
	mut children := os.ls(abs_dir)!
	children.sort()
	for child in children {
		full := os.join_path(abs_dir, child)
		arc := '${arc_prefix}/${child}'
		if os.is_dir(full) {
			collect_tar_entries(full, arc, mut entries)!
		} else if os.is_file(full) {
			mut mode := u32(0o644)
			$if !windows {
				if os.is_executable(full) {
					mode = u32(0o755)
				}
			} $else {
				if arc.contains('/bin/') {
					mode = u32(0o755)
				}
			}
			entries << TarArchiveEntry{
				archive_path: arc
				src_path:     full
				is_dir:       false
				mode:         mode
				size:         os.file_size(full)
			}
		}
	}
}

// build_tar_gz materializes a deterministic bundle and packages it as a
// reproducible pure-V `.tar.gz` archive inside `out_dir` without spawning
// an external `tar` binary or mutating process working directory.
pub fn (c PackageConfig) build_tar_gz(source_dir string, out_dir string) !string {
	c.validate()!
	stage_root := os.join_path(out_dir, 'tar-stage')
	bundle_dir := os.join_path(stage_root, c.name)
	if os.exists(stage_root) {
		os.rmdir_all(stage_root)!
	}
	c.materialize_bundle(source_dir, bundle_dir)!
	if c.resources_dir != '' {
		copy_resources_tree(source_dir, c.resources_dir, os.join_path(bundle_dir, 'share',
			c.name, 'dist'), 'share/${c.name}/dist')!
	}
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		stage_resources(source_dir, res_entries, os.join_path(bundle_dir, 'resources'),
			'resources', 'linux', c.architecture)!
	}
	os.mkdir_all(out_dir)!
	file_name := c.tar_gz_file_name()!
	abs_out_dir := os.abs_path(out_dir)
	archive_path := os.join_path(abs_out_dir, file_name)
	if os.exists(archive_path) {
		os.rm(archive_path)!
	}

	mut entries := []TarArchiveEntry{}
	collect_tar_entries(bundle_dir, c.name, mut entries)!
	entries.sort(a.archive_path < b.archive_path)

	epoch := c.effective_epoch()
	mut tar_buf := []u8{}
	mut chunk_buf := []u8{len: 65536}
	for entry in entries {
		append_ustar_header(mut tar_buf, entry, epoch)!
		if entry.is_dir || entry.size == 0 {
			continue
		}
		mut f := os.open(entry.src_path)!
		mut copied := u64(0)
		for {
			n := f.read(mut chunk_buf) or { break }
			if n <= 0 {
				break
			}
			tar_buf << chunk_buf[..n]
			copied += u64(n)
		}
		f.close()
		if copied != entry.size {
			return error('tar entry "${entry.src_path}" size changed while archiving')
		}
		rem := int(copied % 512)
		if rem != 0 {
			pad := 512 - rem
			for _ in 0 .. pad {
				tar_buf << 0
			}
		}
	}
	// Two 512-byte zero blocks terminate a POSIX tar archive.
	for _ in 0 .. 1024 {
		tar_buf << 0
	}
	gz_bytes := gzip.compress(tar_buf)!
	os.write_file_array(archive_path, gz_bytes)!
	if !os.is_file(archive_path) || os.file_size(archive_path) == 0 {
		return error('tar.gz builder produced an empty archive at ${archive_path}')
	}
	return archive_path
}
