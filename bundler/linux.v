// Linux packaging builders for vulpi.bundler: Debian maintainer scripts
// and multi-size icon staging, AppImage (AppDir + appimagetool), RPM
// (.spec + rpmbuild), and deterministic portable `.tar.gz` archives.
module bundler

import compress.gzip
import os

// default_deterministic_epoch is used for reproducible archive timestamps
// when `PackageConfig.deterministic_epoch` and `SOURCE_DATE_EPOCH` are unset.
pub const default_deterministic_epoch = i64(1700000000)

// AppImageBuildError is returned when an `.AppImage` cannot be built
// (non-Linux host, missing `appimagetool`, or build failure).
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
	return '#!/bin/sh\nset -e\nif [ "\$1" = "configure" ]; then\n  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q /usr/share/applications || true\n  command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true\nfi\nexit 0\n'
}

// deb_prerm_script returns the Debian `DEBIAN/prerm` maintainer script
// refreshing desktop/icon caches on package removal.
pub fn (c PackageConfig) deb_prerm_script() string {
	return '#!/bin/sh\nset -e\nif [ "\$1" = "remove" ] || [ "\$1" = "purge" ]; then\n  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q /usr/share/applications || true\nfi\nexit 0\n'
}

// write_deb_extras writes `DEBIAN/postinst`, `DEBIAN/prerm`, multi-size
// icon entries, and optional `resources_dir` assets into a Debian staging tree.
fn (c PackageConfig) write_deb_extras(source_dir string, staging_root string) ! {
	debian_dir := os.join_path(staging_root, 'DEBIAN')
	os.mkdir_all(debian_dir)!
	postinst := os.join_path(debian_dir, 'postinst')
	prerm := os.join_path(debian_dir, 'prerm')
	os.write_file(postinst, c.deb_postinst_script())!
	os.write_file(prerm, c.deb_prerm_script())!
	$if !windows {
		os.chmod(postinst, 0o755)!
		os.chmod(prerm, 0o755)!
		os.chmod(os.join_path(debian_dir, 'control'), 0o644) or {}
		os.chmod(os.join_path(staging_root, 'usr', 'share', 'applications', '${c.name}.desktop'),
			0o644) or {}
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

// stage_linux_webkit_helpers copies WebKitGTK helper binaries
// (`WebKitWebProcess`, `WebKitNetworkProcess`, `WebKitGPUProcess`) into
// `out_dir/usr/libexec/webkit2gtk-4.1/` when present on the host.
pub fn stage_linux_webkit_helpers(out_dir string) []string {
	mut staged := []string{}
	helper_names := ['WebKitWebProcess', 'WebKitNetworkProcess', 'WebKitGPUProcess']
	search_dirs := [
		'/usr/lib/x86_64-linux-gnu/webkit2gtk-4.1',
		'/usr/lib/aarch64-linux-gnu/webkit2gtk-4.1',
		'/usr/libexec/webkit2gtk-4.1',
		'/usr/lib/webkit2gtk-4.1',
		'/usr/lib64/webkit2gtk-4.1',
	]
	dest_dir := os.join_path(out_dir, 'usr', 'libexec', 'webkit2gtk-4.1')
	for dir in search_dirs {
		if !os.is_dir(dir) {
			continue
		}
		mut found_any := false
		for h in helper_names {
			src := os.join_path(dir, h)
			if os.is_file(src) {
				os.mkdir_all(dest_dir) or { continue }
				dst := os.join_path(dest_dir, h)
				os.cp(src, dst) or { continue }
				$if !windows {
					os.chmod(dst, 0o755) or {}
				}
				staged << 'usr/libexec/webkit2gtk-4.1/${h}'
				found_any = true
			}
		}
		if found_any {
			break
		}
	}
	return staged
}

// appimage_plan returns the relative paths inside an AppImage AppDir tree.
pub fn (c PackageConfig) appimage_plan() ![]string {
	c.validate()!
	mut plan := []string{}
	plan << 'AppRun'
	plan << '${c.name}.desktop'
	plan << 'usr/bin/${c.name}'
	plan << 'usr/share/applications/${c.name}.desktop'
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

// stage_linux_media_framework stages available GStreamer 1.0 plugins into
// `out_dir/usr/lib/gstreamer-1.0` and updates ELF RPATHs via `patchelf` when available.
fn stage_linux_media_framework(app_bin string, out_dir string) []string {
	mut staged := []string{}
	gst_lib_dir := os.join_path(out_dir, 'usr', 'lib', 'gstreamer-1.0')
	os.mkdir_all(gst_lib_dir) or { return staged }
	for cand in ['/usr/lib/x86_64-linux-gnu/gstreamer-1.0', '/usr/lib/aarch64-linux-gnu/gstreamer-1.0',
		'/usr/lib/gstreamer-1.0', '/usr/lib64/gstreamer-1.0'] {
		if !os.is_dir(cand) {
			continue
		}
		entries := os.ls(cand) or { continue }
		for entry in entries {
			if !entry.ends_with('.so') {
				continue
			}
			src := os.join_path(cand, entry)
			dst := os.join_path(gst_lib_dir, entry)
			if os.is_file(src) {
				os.cp(src, dst) or { continue }
				staged << 'usr/lib/gstreamer-1.0/${entry}'
			}
		}
		break
	}
	if patchelf := os.find_abs_path_of_executable('patchelf') {
		_ = os.exec(build_linux_patchelf_args(patchelf, app_bin, '\$ORIGIN/../lib'))
	}
	return staged
}

// materialize_appdir writes a valid AppImage `AppDir` tree into `out_dir`.
pub fn (c PackageConfig) materialize_appdir(source_dir string, out_dir string) ![]string {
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
	if c.bundle_media_framework || c.appimage_full_bundle {
		written << stage_linux_media_framework(os.join_path(out_dir, 'usr', 'bin', c.name),
			out_dir)
	}
	if c.appimage_full_bundle {
		written << stage_linux_webkit_helpers(out_dir)
	}
	return written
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
// optional `appimage_full_bundle` (`linuxdeploy` + GTK/GStreamer/WebKit helpers).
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
	c.materialize_appdir(source_dir, appdir_root)!
	if c.appimage_full_bundle {
		if ldeploy := os.find_abs_path_of_executable('linuxdeploy') {
			desktop_p := os.join_path(appdir_root, '${c.name}.desktop')
			icon_p := if c.icon != '' {
				os.join_path(appdir_root, base_name(c.icon))
			} else {
				''
			}
			mut plugins := []string{}
			if _ := os.find_abs_path_of_executable('linuxdeploy-plugin-gtk.sh') {
				plugins << 'gtk'
			}
			if _ := os.find_abs_path_of_executable('linuxdeploy-plugin-gstreamer.sh') {
				plugins << 'gstreamer'
			}
			ld_res := os.exec(build_linuxdeploy_args(ldeploy, appdir_root, desktop_p,
				icon_p, plugins))
			if ld_res.exit_code != 0 {
				return AppImageBuildError{
					message: 'linuxdeploy failed (exit ${ld_res.exit_code}): ${ld_res.output.trim_space()}'
				}
			}
		}
	}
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

// rpm_package_file_name returns `<name>-<version>-1.<arch>.rpm`.
pub fn (c PackageConfig) rpm_package_file_name() !string {
	c.validate()!
	return '${c.name}-${c.version}-1.${c.rpm_arch()}.rpm'
}

// rpm_spec renders a valid RPM `.spec` file for `PackageConfig`.
pub fn (c PackageConfig) rpm_spec() !string {
	c.validate()!
	lic := if c.license.trim_space() != '' { c.license.trim_space() } else { 'MIT' }
	summary := if c.description.trim_space() != '' {
		c.description.trim_space()
	} else {
		'${c.name} desktop application'
	}
	rpm_ver := c.version.replace('-', '~')
	mut lines := []string{}
	lines << 'Name:           ${c.name}'
	lines << 'Version:        ${rpm_ver}'
	lines << 'Release:        1'
	lines << 'Summary:        ${summary}'
	lines << 'License:        ${lic}'
	if c.homepage.trim_space() != '' {
		lines << 'URL:            ${c.homepage.trim_space()}'
	}
	lines << ''
	lines << '%description'
	lines << summary
	lines << ''
	lines << '%install'
	lines << 'mkdir -p %{buildroot}/usr/bin %{buildroot}/usr/share/applications'
	lines << 'cp -a %{_sourcedir}/${c.name} %{buildroot}/usr/bin/${c.name}'
	lines << 'cp -a %{_sourcedir}/${c.name}.desktop %{buildroot}/usr/share/applications/${c.name}.desktop'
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
	lines << ''
	lines << '%files'
	lines << '/usr/bin/${c.name}'
	lines << '/usr/share/applications/${c.name}.desktop'
	if c.icon != '' {
		lines << '/usr/share/icons/hicolor/256x256/apps/${base_name(c.icon)}'
	}
	if c.effective_resources().len > 0 {
		lines << '/usr/lib/${c.name}/resources'
	}
	if c.resources_dir != '' {
		lines << '/usr/share/${c.name}/dist'
	}
	return lines.join('\n') + '\n'
}

// rpm_stage_plan returns the staged source files prepared before `rpmbuild`.
pub fn (c PackageConfig) rpm_stage_plan() ![]string {
	c.validate()!
	mut plan := ['SPECS/${c.name}.spec', 'SOURCES/${c.name}', 'SOURCES/${c.name}.desktop']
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
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		resolve_resources(source_dir, res_entries, 'linux', c.architecture)!
	}
	spec := c.rpm_spec()!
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
	os.write_file(os.join_path(out_dir, 'SOURCES', '${c.name}.desktop'), entry)!
	if c.icon != '' {
		os.cp(icon_src, os.join_path(out_dir, 'SOURCES', base_name(c.icon)))!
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
	for i := 0; i < path.len; i++ {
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
