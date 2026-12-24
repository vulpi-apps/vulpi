// Install format detection and per-format update strategy resolution for vulpi.updater.
// Detects standalone binaries, macOS .app bundles, Linux AppImages, Windows NSIS/MSI
// installs, and system package manager installations (.deb, .rpm, Flatpak, Snap).
module updater

import os

// InstallFormat classifies how the running application was installed on the host OS.
pub enum InstallFormat {
	standalone_binary
	macos_app_bundle
	linux_appimage
	linux_deb
	linux_rpm
	linux_flatpak
	linux_snap
	windows_nsis
	windows_msi
	portable
}

// InstallFormatInfo describes the detected installation format and update strategy.
pub struct InstallFormatInfo {
pub:
	// format is the classified installation format.
	format InstallFormat
	// strategy names the update strategy (`atomic_swap`, `app_bundle_swap`,
	// `appimage_replace`, `windows_helper_swap`, `installer_exec`, or `system_package_manager`).
	strategy string
	// self_updatable reports whether the in-app updater can replace the installation directly.
	self_updatable bool
	// managed_by_package_manager is true when updates should be performed by the OS package manager.
	managed_by_package_manager bool
	// package_manager names the owning package manager (`dpkg`, `rpm`, `flatpak`, `snap`), if any.
	package_manager string
	// install_root is the resolved target binary, bundle, or installation directory.
	install_root string
	// reason provides a human-readable explanation of the strategy or refusal.
	reason string
}

// PackageManagerProbe reports whether `exe_path` is owned by a Linux package manager
// (`'dpkg'`, `'rpm'`, or empty string when unmanaged).
pub type PackageManagerProbe = fn (exe_path string) string

// InstallerPlan describes a package-format installer invocation (NSIS or MSI on Windows).
pub struct InstallerPlan {
pub:
	// format is the target installer format (`windows_nsis` or `windows_msi`).
	format InstallFormat
	// command is the argv command to launch the installer silently.
	command []string
	// artifact_path is the verified installer file path.
	artifact_path string
}

// detect_install_format inspects `exe_path` and the current process environment to
// classify the installation format and select an appropriate update strategy.
pub fn detect_install_format(exe_path string) InstallFormatInfo {
	mut env := map[string]string{}
	for key in ['APPIMAGE', 'FLATPAK_ID', 'SNAP', 'SNAP_NAME'] {
		val := os.getenv(key)
		if val != '' {
			env[key] = val
		}
	}
	return detect_install_format_with_env(exe_path, env, probe_linux_package_manager)
}

// detect_install_format_with_env classifies `exe_path` using explicit `env` values
// and an optional `pkg_probe`, allowing deterministic cross-platform testing.
pub fn detect_install_format_with_env(exe_path string, env map[string]string, pkg_probe ?PackageManagerProbe) InstallFormatInfo {
	clean_exe := exe_path.trim_space()
	lower_exe := clean_exe.to_lower()

	// Flatpak sandboxed install.
	if env['FLATPAK_ID'] != '' || clean_exe.starts_with('/app/') {
		return InstallFormatInfo{
			format:                     .linux_flatpak
			strategy:                   'system_package_manager'
			self_updatable:             false
			managed_by_package_manager: true
			package_manager:            'flatpak'
			install_root:               clean_exe
			reason:                     'managed by the system package manager (flatpak)'
		}
	}

	// Snap package install.
	if env['SNAP'] != '' || env['SNAP_NAME'] != '' || clean_exe.starts_with('/snap/') {
		return InstallFormatInfo{
			format:                     .linux_snap
			strategy:                   'system_package_manager'
			self_updatable:             false
			managed_by_package_manager: true
			package_manager:            'snap'
			install_root:               clean_exe
			reason:                     'managed by the system package manager (snap)'
		}
	}

	// Linux AppImage install.
	if appimage := env['APPIMAGE'] {
		if appimage.trim_space() != '' {
			return InstallFormatInfo{
				format:                     .linux_appimage
				strategy:                   'appimage_replace'
				self_updatable:             true
				managed_by_package_manager: false
				install_root:               appimage.trim_space()
				reason:                     'AppImage can be replaced atomically at APPIMAGE path'
			}
		}
	}
	if lower_exe.ends_with('.appimage') {
		return InstallFormatInfo{
			format:                     .linux_appimage
			strategy:                   'appimage_replace'
			self_updatable:             true
			managed_by_package_manager: false
			install_root:               clean_exe
			reason:                     'AppImage can be replaced atomically'
		}
	}

	// macOS .app bundle install (`.../MyApp.app/Contents/MacOS/MyApp` or `.../MyApp.app`).
	if bundle_root := find_macos_app_bundle_root(clean_exe) {
		return InstallFormatInfo{
			format:                     .macos_app_bundle
			strategy:                   'app_bundle_swap'
			self_updatable:             true
			managed_by_package_manager: false
			install_root:               bundle_root
			reason:                     'macOS .app bundle can be swapped atomically'
		}
	}

	// Windows NSIS / MSI / standalone .exe detection.
	if lower_exe.ends_with('.exe') || clean_exe.contains(':\\') {
		dir := os.dir(clean_exe)
		if dir != '' && (os.is_file(os.join_path(dir, 'uninstall.exe'))
			|| os.is_file(os.join_path(dir, 'Uninstall.exe'))
			|| os.is_file(os.join_path(dir, 'unins000.exe'))) {
			return InstallFormatInfo{
				format:                     .windows_nsis
				strategy:                   'installer_exec'
				self_updatable:             true
				managed_by_package_manager: false
				install_root:               dir
				reason:                     'Windows NSIS installation detected; supports silent NSIS installer or helper swap'
			}
		}
		if dir != '' && os.is_file(os.join_path(dir, '.vulpi-msi-install')) {
			return InstallFormatInfo{
				format:                     .windows_msi
				strategy:                   'installer_exec'
				self_updatable:             true
				managed_by_package_manager: false
				install_root:               dir
				reason:                     'Windows MSI installation detected; supports msiexec silent upgrade'
			}
		}
		return InstallFormatInfo{
			format:                     .standalone_binary
			strategy:                   'windows_helper_swap'
			self_updatable:             true
			managed_by_package_manager: false
			install_root:               clean_exe
			reason:                     'standalone Windows executable updated via detached helper swap'
		}
	}

	// Linux .deb / .rpm ownership probe.
	if probe := pkg_probe {
		if clean_exe != '' {
			owner := probe(clean_exe).trim_space().to_lower()
			if owner == 'dpkg' || owner == 'deb' {
				return InstallFormatInfo{
					format:                     .linux_deb
					strategy:                   'system_package_manager'
					self_updatable:             false
					managed_by_package_manager: true
					package_manager:            'dpkg'
					install_root:               clean_exe
					reason:                     'managed by the system package manager (dpkg/.deb)'
				}
			}
			if owner == 'rpm' {
				return InstallFormatInfo{
					format:                     .linux_rpm
					strategy:                   'system_package_manager'
					self_updatable:             false
					managed_by_package_manager: true
					package_manager:            'rpm'
					install_root:               clean_exe
					reason:                     'managed by the system package manager (rpm/.rpm)'
				}
			}
		}
	}

	return InstallFormatInfo{
		format:                     .standalone_binary
		strategy:                   'atomic_swap'
		self_updatable:             true
		managed_by_package_manager: false
		install_root:               clean_exe
		reason:                     'standalone executable updated via atomic swap'
	}
}

// build_installer_plan constructs the silent installer argv for a verified
// Windows NSIS `.exe` or `.msi` update artifact.
pub fn build_installer_plan(artifact_path string) !InstallerPlan {
	trimmed := artifact_path.trim_space()
	if trimmed == '' {
		return error('updater.format: artifact_path must not be empty')
	}
	if trimmed.contains('\r') || trimmed.contains('\n') || trimmed.contains('\0') {
		return error('updater.format: artifact_path contains forbidden control characters')
	}
	lower := trimmed.to_lower()
	if lower.ends_with('.msi') {
		return InstallerPlan{
			format:        .windows_msi
			command:       ['msiexec', '/i', trimmed, '/qn', '/norestart']
			artifact_path: trimmed
		}
	}
	if lower.ends_with('.exe') {
		return InstallerPlan{
			format:        .windows_nsis
			command:       [trimmed, '/S']
			artifact_path: trimmed
		}
	}
	return error('updater.format: unsupported installer artifact "${trimmed}" (expected .msi or .exe)')
}

// find_macos_app_bundle_root returns the enclosing `.app` directory path when
// `exe_path` points to a `.app` bundle or an executable inside `Contents/MacOS/`.
fn find_macos_app_bundle_root(exe_path string) ?string {
	if exe_path == '' {
		return none
	}
	norm := exe_path.replace('\\', '/')
	if norm.to_lower().ends_with('.app') {
		return exe_path
	}
	idx := norm.to_lower().index('.app/contents/') or { return none }
	return exe_path[..idx + 4]
}

// probe_linux_package_manager checks whether a system-installed Linux executable
// belongs to dpkg (.deb) or rpm (.rpm). User-local paths return empty quickly.
fn probe_linux_package_manager(exe_path string) string {
	$if !linux {
		return ''
	}
	if !exe_path.starts_with('/usr/') && !exe_path.starts_with('/opt/')
		&& !exe_path.starts_with('/bin/') && !exe_path.starts_with('/sbin/') {
		return ''
	}
	if bin := os.find_abs_path_of_executable('dpkg-query') {
		out, code := run_probe_cmd(bin, ['-S', exe_path])
		if code == 0 && out.trim_space() != '' {
			return 'dpkg'
		}
	}
	if bin := os.find_abs_path_of_executable('rpm') {
		out, code := run_probe_cmd(bin, ['-qf', exe_path])
		if code == 0 && out.trim_space() != '' {
			return 'rpm'
		}
	}
	return ''
}

fn run_probe_cmd(bin string, args []string) (string, int) {
	mut p := os.new_process(bin)
	p.set_args(args)
	p.set_redirect_stdio()
	p.wait()
	out := p.stdout_slurp()
	code := p.code
	p.close()
	return out, code
}
