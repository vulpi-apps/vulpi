module bundler

import archive.tar
import compress.gzip
import os

// valid_config returns a well-formed package configuration.
fn valid_config() PackageConfig {
	return PackageConfig{
		name:        'my-app'
		version:     '1.2.3'
		binary:      'build/my-app'
		icon:        'assets/my-app.png'
		description: 'My test application'
	}
}

// test_validate_accepts_valid_config covers the happy path.
fn test_validate_accepts_valid_config() {
	valid_config().validate()!
	PackageConfig{
		name:    'my_app2'
		version: '0.1.0-beta.1+build.5'
		binary:  'my_app2'
	}.validate()!
}

// test_desktop_entry_content covers entry generation.
fn test_desktop_entry_content() {
	entry := valid_config().desktop_entry()!
	assert entry.starts_with('[Desktop Entry]\n')
	assert entry.contains('Type=Application\n')
	assert entry.contains('Name=my-app\n')
	assert entry.contains('Comment=My test application\n')
	assert entry.contains('Exec=my-app\n')
	assert entry.contains('Icon=my-app\n')
	assert entry.contains('Terminal=false\n')
	assert entry.contains('Categories=Utility;\n')
	assert entry.ends_with('\n')
	assert !entry.contains('build/')
}

// test_desktop_entry_without_optional_fields covers icon and
// description omission.
fn test_desktop_entry_without_optional_fields() {
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'tool'
	}
	entry := cfg.desktop_entry()!
	assert !entry.contains('Icon=')
	assert !entry.contains('Comment=')
	assert entry.contains('Exec=tool\n')
}

// test_desktop_entry_rejects_invalid_config covers validation
// being applied before generation.
fn test_desktop_entry_rejects_invalid_config() {
	cfg := PackageConfig{
		name:    'Bad Name'
		version: '1.0.0'
		binary:  'app'
	}
	cfg.desktop_entry() or {
		assert err.msg().contains('name')
		return
	}
	assert false, 'expected invalid name to be denied'
}

// test_validate_rejects_bad_names covers bad-name denial.
fn test_validate_rejects_bad_names() {
	for name in ['', 'MyApp', '1app', '-app', 'my app', 'my/app', 'my.app', 'my..app', '../app'] {
		cfg := PackageConfig{
			name:    name
			version: '1.0.0'
			binary:  'app'
		}
		cfg.validate() or { continue }
		assert false, 'expected name "${name}" to be denied'
	}
}

// test_validate_rejects_bad_versions covers bad-version denial.
fn test_validate_rejects_bad_versions() {
	for version in ['', '1', '1.2', '1.2.3.4', 'v1.2.3', 'one.two.three', '1..3', '1.2.x'] {
		cfg := PackageConfig{
			name:    'app'
			version: version
			binary:  'app'
		}
		cfg.validate() or { continue }
		assert false, 'expected version "${version}" to be denied'
	}
}

// test_validate_rejects_absolute_and_traversal_paths covers path
// denial for both binary and icon.
fn test_validate_rejects_absolute_and_traversal_paths() {
	for binary in ['', '/usr/bin/app', '/app', '../app', 'build/../app', 'build/../../app', '~/app',
		'C:\\app', 'build\\app'] {
		cfg := PackageConfig{
			name:    'app'
			version: '1.0.0'
			binary:  binary
		}
		cfg.validate() or { continue }
		assert false, 'expected binary "${binary}" to be denied'
	}
	for icon in ['/tmp/icon.png', '../icon.png', 'assets/../icon.png', '~/.local/icon.png'] {
		cfg := PackageConfig{
			name:    'app'
			version: '1.0.0'
			binary:  'app'
			icon:    icon
		}
		cfg.validate() or { continue }
		assert false, 'expected icon "${icon}" to be denied'
	}
}

// test_validate_rejects_bad_icon_and_description covers the
// remaining field denials.
fn test_validate_rejects_bad_icon_and_description() {
	PackageConfig{
		name:    'app'
		version: '1.0.0'
		binary:  'app'
		icon:    'assets/icon.gif'
	}.validate() or {
		assert err.msg().contains('icon')
		PackageConfig{
			name:        'app'
			version:     '1.0.0'
			binary:      'app'
			description: 'line one\nline two'
		}.validate() or {
			assert err.msg().contains('description')
			return
		}
		assert false, 'expected multiline description to be denied'
	}
	assert false, 'expected gif icon to be denied'
}

// test_bundle_plan covers the planned file list.
fn test_bundle_plan() {
	plan := valid_config().bundle_plan()!
	assert plan == ['bin/my-app', 'share/applications/my-app.desktop',
		'share/icons/hicolor/256x256/apps/my-app.png']
	for file in plan {
		assert !file.starts_with('/')
		assert !file.contains('..')
	}
}

// test_bundle_plan_without_icon covers the icon-free plan.
fn test_bundle_plan_without_icon() {
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool'
	}
	plan := cfg.bundle_plan()!
	assert plan == ['bin/tool', 'share/applications/tool.desktop']
}

// test_materialize_bundle_writes_files covers the happy path:
// binary copied byte-for-byte and made executable, desktop entry
// written, icon copied.
fn test_materialize_bundle_writes_files() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-happy')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'binary-bytes')!
	os.write_file(os.join_path(src, 'assets', 'my-app.png'), 'icon-bytes')!
	cfg := valid_config()
	written := cfg.materialize_bundle(src, out)!
	assert written == cfg.bundle_plan()!
	bin_out := os.join_path(out, 'bin', 'my-app')
	assert os.read_file(bin_out)! == 'binary-bytes'
	$if !windows {
		assert os.is_executable(bin_out)
	}
	desktop := os.read_file(os.join_path(out, 'share', 'applications', 'my-app.desktop'))!
	assert desktop == cfg.desktop_entry()!
	assert os.read_file(os.join_path(out, 'share', 'icons', 'hicolor', '256x256', 'apps',
		'my-app.png'))! == 'icon-bytes'
}

// test_materialize_bundle_without_icon covers the icon-free path:
// exactly the binary and desktop files are written.
fn test_materialize_bundle_without_icon() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-no-icon')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'dist'))!
	os.write_file(os.join_path(src, 'dist', 'tool'), 'tool-bytes')!
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool'
	}
	written := cfg.materialize_bundle(src, out)!
	assert written == ['bin/tool', 'share/applications/tool.desktop']
	assert os.read_file(os.join_path(out, 'bin', 'tool'))! == 'tool-bytes'
	$if !windows {
		assert os.is_executable(os.join_path(out, 'bin', 'tool'))
	}
	assert os.read_file(os.join_path(out, 'share', 'applications', 'tool.desktop'))! == cfg.desktop_entry()!
}

// test_materialize_bundle_flat_source_dir covers sources found by
// basename directly in `source_dir` (a flat build-output dir).
fn test_materialize_bundle_flat_source_dir() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-flat')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(src)!
	os.write_file(os.join_path(src, 'my-app'), 'flat-binary')!
	os.write_file(os.join_path(src, 'my-app.png'), 'flat-icon')!
	cfg := valid_config()
	written := cfg.materialize_bundle(src, out)!
	assert written == cfg.bundle_plan()!
	assert os.read_file(os.join_path(out, 'bin', 'my-app'))! == 'flat-binary'
	assert os.read_file(os.join_path(out, 'share', 'icons', 'hicolor', '256x256', 'apps',
		'my-app.png'))! == 'flat-icon'
}

// test_materialize_bundle_missing_binary covers the denial path:
// a missing binary source errors and leaves no desktop file.
fn test_materialize_bundle_missing_binary() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-missing')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(src)!
	cfg := valid_config()
	cfg.materialize_bundle(src, out) or {
		assert err.msg().contains('does not exist')
		assert !os.exists(os.join_path(out, 'share', 'applications', 'my-app.desktop'))
		return
	}
	assert false, 'expected missing binary to be denied'
}

// test_materialize_bundle_rejects_invalid_config covers that an
// invalid configuration creates nothing.
fn test_materialize_bundle_rejects_invalid_config() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-invalid')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	out := os.join_path(root, 'out')
	cfg := PackageConfig{
		name:    'app'
		version: '1.0.0'
		binary:  '/usr/bin/app'
	}
	cfg.materialize_bundle(root, out) or {
		assert !os.exists(out)
		return
	}
	assert false, 'expected invalid config to be denied'
}

// windows_config returns a well-formed Windows package configuration.
fn windows_config() PackageConfig {
	return PackageConfig{
		name:            'my-app'
		version:         '1.2.3'
		binary:          'build/my-app'
		webview2_loader: 'assets/WebView2Loader.dll'
	}
}

// test_windows_bundle_plan_with_loader covers the loader plan.
fn test_windows_bundle_plan_with_loader() {
	plan := windows_config().windows_bundle_plan()!
	assert plan == ['my-app.exe', 'WebView2Loader.dll']
	for file in plan {
		assert !file.starts_with('/')
		assert !file.contains('..')
		assert !file.contains('/')
	}
}

// test_windows_bundle_plan_without_loader covers the loader-free plan.
fn test_windows_bundle_plan_without_loader() {
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool.exe'
	}
	plan := cfg.windows_bundle_plan()!
	assert plan == ['tool.exe']
}

// test_validate_rejects_invalid_webview2_loader covers loader path denial.
fn test_validate_rejects_invalid_webview2_loader() {
	for loader in ['/tmp/WebView2Loader.dll', '../WebView2Loader.dll', 'assets/../WebView2Loader.dll',
		'~/WebView2Loader.dll', 'C:\\WebView2Loader.dll', 'assets\\WebView2Loader.dll'] {
		cfg := PackageConfig{
			name:            'app'
			version:         '1.0.0'
			binary:          'app'
			webview2_loader: loader
		}
		cfg.validate() or {
			cfg.windows_bundle_plan() or { continue }
			assert false, 'expected invalid loader "${loader}" to be denied by windows plan'
		}
		assert false, 'expected loader "${loader}" to be denied'
	}
}

// test_materialize_windows_bundle_copies_files covers the happy path:
// exe copied byte-for-byte to the bundle root and the loader copied
// as WebView2Loader.dll beside it.
fn test_materialize_windows_bundle_copies_files() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-windows-happy')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'deps'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'exe-bytes')!
	os.write_file(os.join_path(src, 'deps', 'custom-loader.dll'), 'loader-bytes')!
	cfg := PackageConfig{
		name:            'my-app'
		version:         '1.2.3'
		binary:          'build/my-app'
		webview2_loader: 'deps/custom-loader.dll'
	}
	written := cfg.materialize_windows_bundle(src, out)!
	assert written == ['my-app.exe', 'WebView2Loader.dll']
	assert written == cfg.windows_bundle_plan()!
	exe_out := os.join_path(out, 'my-app.exe')
	assert os.read_file(exe_out)! == 'exe-bytes'
	$if !windows {
		assert os.is_executable(exe_out)
	}
	assert os.read_file(os.join_path(out, 'WebView2Loader.dll'))! == 'loader-bytes'
}

// test_materialize_windows_bundle_without_loader covers the loader-free
// path: exactly the exe is written.
fn test_materialize_windows_bundle_without_loader() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-windows-no-loader')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'dist'))!
	os.write_file(os.join_path(src, 'dist', 'tool.exe'), 'tool-bytes')!
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool.exe'
	}
	written := cfg.materialize_windows_bundle(src, out)!
	assert written == ['tool.exe']
	assert os.read_file(os.join_path(out, 'tool.exe'))! == 'tool-bytes'
	assert !os.exists(os.join_path(out, 'WebView2Loader.dll'))
}

// test_materialize_windows_bundle_missing_loader covers the denial
// path: a missing loader errors and writes nothing.
fn test_materialize_windows_bundle_missing_loader() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-windows-missing-loader')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'exe-bytes')!
	cfg := windows_config()
	cfg.materialize_windows_bundle(src, out) or {
		assert err.msg().contains('does not exist')
		assert !os.exists(os.join_path(out, 'my-app.exe'))
		assert !os.exists(os.join_path(out, 'WebView2Loader.dll'))
		assert !os.exists(out)
		return
	}
	assert false, 'expected missing loader to be denied'
}

// test_macos_bundle_plan_with_icon covers the icon plan shape.
fn test_macos_bundle_plan_with_icon() {
	plan := valid_config().macos_bundle_plan()!
	assert plan == ['My-app.app/Contents/MacOS/my-app', 'My-app.app/Contents/Info.plist',
		'My-app.app/Contents/Resources/my-app.png']
	for file in plan {
		assert !file.starts_with('/')
		assert !file.contains('..')
	}
}

// test_macos_bundle_plan_without_icon covers the icon-free plan.
fn test_macos_bundle_plan_without_icon() {
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool'
	}
	plan := cfg.macos_bundle_plan()!
	assert plan == ['Tool.app/Contents/MacOS/tool', 'Tool.app/Contents/Info.plist']
}

// test_info_plist_contents covers plist generation.
fn test_info_plist_contents() {
	plist := valid_config().info_plist()!
	assert plist.starts_with('<?xml version="1.0" encoding="UTF-8"?>\n')
	assert plist.contains('<plist version="1.0">')
	assert plist.contains('<key>CFBundleName</key>')
	assert plist.contains('<string>My-app</string>')
	assert plist.contains('<key>CFBundleExecutable</key>')
	assert plist.contains('<string>my-app</string>')
	assert plist.contains('<key>CFBundleIdentifier</key>')
	assert plist.contains('<string>dev.vulpi.my-app</string>')
	assert plist.contains('<key>CFBundleShortVersionString</key>')
	assert plist.contains('<string>1.2.3</string>')
	assert plist.contains('<key>CFBundlePackageType</key>')
	assert plist.contains('<string>APPL</string>')
	assert plist.contains('<key>CFBundleIconFile</key>')
	assert plist.contains('<string>my-app.png</string>')
	assert plist.ends_with('</plist>\n')
}

// test_info_plist_without_icon covers icon omission in the plist.
fn test_info_plist_without_icon() {
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool'
	}
	plist := cfg.info_plist()!
	assert !plist.contains('CFBundleIconFile')
	assert plist.contains('<string>Tool</string>')
	assert plist.contains('<string>dev.vulpi.tool</string>')
}

// test_info_plist_escapes_values covers XML escaping: the icon
// basename is the one plist value a valid config can make
// contain markup characters.
fn test_info_plist_escapes_values() {
	cfg := PackageConfig{
		name:    'app'
		version: '1.0.0'
		binary:  'app'
		icon:    'assets/a&<b>.png'
	}
	plist := cfg.info_plist()!
	assert plist.contains('<string>a&amp;&lt;b&gt;.png</string>')
	assert !plist.contains('<string>a&<b>.png</string>')
}

// test_materialize_macos_bundle_writes_files covers the happy
// path: binary copied byte-for-byte into Contents/MacOS and made
// executable, Info.plist written, icon copied into Resources.
fn test_materialize_macos_bundle_writes_files() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-macos-happy')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'binary-bytes')!
	os.write_file(os.join_path(src, 'assets', 'my-app.png'), 'icon-bytes')!
	cfg := valid_config()
	written := cfg.materialize_macos_bundle(src, out)!
	assert written == cfg.macos_bundle_plan()!
	bin_out := os.join_path(out, 'My-app.app', 'Contents', 'MacOS', 'my-app')
	assert os.read_file(bin_out)! == 'binary-bytes'
	$if !windows {
		assert os.is_executable(bin_out)
	}
	plist := os.read_file(os.join_path(out, 'My-app.app', 'Contents', 'Info.plist'))!
	assert plist == cfg.info_plist()!
	assert os.read_file(os.join_path(out, 'My-app.app', 'Contents', 'Resources', 'my-app.png'))! == 'icon-bytes'
}

// test_materialize_macos_bundle_without_icon covers the icon-free
// path: exactly the binary and Info.plist are written.
fn test_materialize_macos_bundle_without_icon() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-macos-no-icon')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'dist'))!
	os.write_file(os.join_path(src, 'dist', 'tool'), 'tool-bytes')!
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool'
	}
	written := cfg.materialize_macos_bundle(src, out)!
	assert written == ['Tool.app/Contents/MacOS/tool', 'Tool.app/Contents/Info.plist']
	assert os.read_file(os.join_path(out, 'Tool.app', 'Contents', 'MacOS', 'tool'))! == 'tool-bytes'
	assert !os.exists(os.join_path(out, 'Tool.app', 'Contents', 'Resources'))
}

// test_materialize_macos_bundle_missing_binary covers the denial
// path: a missing binary errors and writes nothing.
fn test_materialize_macos_bundle_missing_binary() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-macos-missing')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(src)!
	cfg := valid_config()
	cfg.materialize_macos_bundle(src, out) or {
		assert err.msg().contains('does not exist')
		assert !os.exists(os.join_path(out, 'My-app.app', 'Contents', 'Info.plist'))
		assert !os.exists(out)
		return
	}
	assert false, 'expected missing binary to be denied'
}

// test_deb_control_contents covers control rendering with a
// configured architecture, maintainer, and default runtime dependencies.
fn test_deb_control_contents() {
	cfg := PackageConfig{
		name:         'my-app'
		version:      '1.2.3'
		binary:       'build/my-app'
		description:  'My test application'
		architecture: 'arm64'
		maintainer:   'Jane Doe <jane@example.com>'
	}
	control := cfg.deb_control()!
	assert control == 'Package: my-app\nVersion: 1.2.3\nSection: utils\nPriority: optional\nArchitecture: arm64\nMaintainer: Jane Doe <jane@example.com>\nDepends: libwebkit2gtk-4.1-0, libgtk-3-0\nDescription: My test application\n'
}

// test_deb_control_defaults covers the `amd64` default when no
// architecture is set, omission of `Maintainer` when unset, and default Depends.
fn test_deb_control_defaults() {
	control := valid_config().deb_control()!
	assert control == 'Package: my-app\nVersion: 1.2.3\nSection: utils\nPriority: optional\nArchitecture: amd64\nDepends: libwebkit2gtk-4.1-0, libgtk-3-0\nDescription: My test application\n'
	assert !control.contains('Maintainer:')
}

// test_validate_rejects_bad_deb_fields covers architecture and
// maintainer denial.
fn test_validate_rejects_bad_deb_fields() {
	for arch in ['AMD64', 'amd 64', 'amd_64', 'amd/64', 'amd64\n'] {
		cfg := PackageConfig{
			name:         'app'
			version:      '1.0.0'
			binary:       'app'
			architecture: arch
		}
		cfg.validate() or { continue }
		assert false, 'expected architecture "${arch}" to be denied'
	}
	PackageConfig{
		name:       'app'
		version:    '1.0.0'
		binary:     'app'
		maintainer: 'Jane\nDoe'
	}.validate() or {
		assert err.msg().contains('maintainer')
		return
	}
	assert false, 'expected multiline maintainer to be denied'
}

// test_deb_stage_plan_with_icon covers the staged file list.
fn test_deb_stage_plan_with_icon() {
	plan := valid_config().deb_stage_plan()!
	assert plan == ['usr/bin/my-app', 'usr/share/applications/my-app.desktop',
		'usr/share/icons/hicolor/256x256/apps/my-app.png', 'DEBIAN/control']
	for file in plan {
		assert !file.starts_with('/')
		assert !file.contains('..')
	}
}

// test_deb_stage_plan_without_icon covers the icon-free plan.
fn test_deb_stage_plan_without_icon() {
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool'
	}
	plan := cfg.deb_stage_plan()!
	assert plan == ['usr/bin/tool', 'usr/share/applications/tool.desktop', 'DEBIAN/control']
}

// test_materialize_deb_staging_writes_files covers the happy
// path: binary copied byte-for-byte under `usr/bin` and made
// executable, desktop entry and control written, icon copied.
// This stages a layout only; no `.deb` file is produced.
fn test_materialize_deb_staging_writes_files() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-deb-happy')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'binary-bytes')!
	os.write_file(os.join_path(src, 'assets', 'my-app.png'), 'icon-bytes')!
	cfg := PackageConfig{
		name:        'my-app'
		version:     '1.2.3'
		binary:      'build/my-app'
		icon:        'assets/my-app.png'
		description: 'My test application'
		maintainer:  'Jane Doe <jane@example.com>'
	}
	written := cfg.materialize_deb_staging(src, out)!
	assert written == cfg.deb_stage_plan()!
	bin_out := os.join_path(out, 'usr', 'bin', 'my-app')
	assert os.read_file(bin_out)! == 'binary-bytes'
	$if !windows {
		assert os.is_executable(bin_out)
	}
	desktop := os.read_file(os.join_path(out, 'usr', 'share', 'applications', 'my-app.desktop'))!
	assert desktop == cfg.desktop_entry()!
	assert os.read_file(os.join_path(out, 'usr', 'share', 'icons', 'hicolor', '256x256',
		'apps', 'my-app.png'))! == 'icon-bytes'
	control := os.read_file(os.join_path(out, 'DEBIAN', 'control'))!
	assert control == cfg.deb_control()!
	assert control.contains('Maintainer: Jane Doe <jane@example.com>\n')
	assert !os.exists(os.join_path(out, 'my-app.deb'))
}

// test_materialize_deb_staging_without_icon covers the icon-free
// path: exactly the binary, desktop, and control files are written.
fn test_materialize_deb_staging_without_icon() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-deb-no-icon')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'dist'))!
	os.write_file(os.join_path(src, 'dist', 'tool'), 'tool-bytes')!
	cfg := PackageConfig{
		name:    'tool'
		version: '2.0.0'
		binary:  'dist/tool'
	}
	written := cfg.materialize_deb_staging(src, out)!
	assert written == ['usr/bin/tool', 'usr/share/applications/tool.desktop', 'DEBIAN/control']
	assert os.read_file(os.join_path(out, 'usr', 'bin', 'tool'))! == 'tool-bytes'
	assert os.read_file(os.join_path(out, 'DEBIAN', 'control'))! == cfg.deb_control()!
	assert !os.exists(os.join_path(out, 'usr', 'share', 'icons'))
}

// test_materialize_deb_staging_missing_binary covers the denial
// path: a missing binary errors and writes nothing.
fn test_materialize_deb_staging_missing_binary() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-deb-missing')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(src)!
	cfg := valid_config()
	cfg.materialize_deb_staging(src, out) or {
		assert err.msg().contains('does not exist')
		assert !os.exists(os.join_path(out, 'DEBIAN', 'control'))
		assert !os.exists(os.join_path(out, 'usr', 'bin', 'my-app'))
		assert !os.exists(out)
		return
	}
	assert false, 'expected missing binary to be denied'
}

// test_deb_package_file_name covers the conventional name.
fn test_deb_package_file_name() {
	assert valid_config().deb_package_file_name()! == 'my-app_1.2.3_amd64.deb'
	cfg := PackageConfig{
		name:         'tool'
		version:      '2.0.0'
		binary:       'dist/tool'
		architecture: 'arm64'
	}
	assert cfg.deb_package_file_name()! == 'tool_2.0.0_arm64.deb'
	assert DebBuildError{
		message: 'boom'
	}.code() == 1
	assert DebBuildError{
		message: 'boom'
	}.msg() == 'boom'
}

// test_build_deb_package_rejects_invalid_config covers validation
// before any staging or build.
fn test_build_deb_package_rejects_invalid_config() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-deb-build-invalid')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	cfg := PackageConfig{
		name:    'Bad Name'
		version: '1.0.0'
		binary:  'app'
	}
	cfg.build_deb_package(root, os.join_path(root, 'staging')) or {
		assert err.msg().contains('name')
		assert !os.exists(os.join_path(root, 'staging'))
		return
	}
	assert false, 'expected invalid config to be denied'
}

// test_build_deb_package_builds_real_deb builds a fixture `.deb`
// on Linux when `dpkg-deb` is present and validates it with
// `dpkg-deb --info` and `dpkg-deb --contents`. When `dpkg-deb`
// is absent it asserts the typed gate error and that no fake
// `.deb` was produced. When `dpkg-deb` is present, any wrong
// info or contents output fails this test loudly.
fn test_build_deb_package_builds_real_deb() {
	$if !linux {
		cfg := valid_config()
		cfg.build_deb_package('.', os.join_path(os.temp_dir(), 'vulpi-deb-nonlinux')) or {
			assert err is DebBuildError
			return
		}
		assert false, 'expected DebBuildError on non-Linux'
	} $else {
		root := os.join_path(os.temp_dir(), 'vulpi-bundler-test-deb-build')
		os.rmdir_all(root) or {}
		defer {
			os.rmdir_all(root) or {}
		}
		src := os.join_path(root, 'src')
		staging := os.join_path(root, 'staging')
		os.mkdir_all(os.join_path(src, 'build'))!
		os.mkdir_all(os.join_path(src, 'assets'))!
		os.write_file(os.join_path(src, 'build', 'my-app'), 'binary-bytes')!
		os.write_file(os.join_path(src, 'assets', 'my-app.png'), 'icon-bytes')!
		cfg := PackageConfig{
			name:        'my-app'
			version:     '1.2.3'
			binary:      'build/my-app'
			icon:        'assets/my-app.png'
			description: 'My test application'
			maintainer:  'Jane Doe <jane@example.com>'
		}
		dpkg_deb := os.find_abs_path_of_executable('dpkg-deb') or {
			cfg.build_deb_package(src, staging) or {
				assert err is DebBuildError, 'expected DebBuildError without dpkg-deb, got ${err}'
				assert err.msg().contains('dpkg-deb')
				assert !os.exists(os.join_path(root, 'my-app_1.2.3_amd64.deb'))
				return
			}
			assert false, 'expected DebBuildError when dpkg-deb is absent'
			return
		}
		deb_path := cfg.build_deb_package(src, staging)!
		assert deb_path == os.join_path(root, 'my-app_1.2.3_amd64.deb')
		assert os.is_file(deb_path)
		assert os.file_size(deb_path) > 0
		assert os.is_file(os.join_path(staging, 'DEBIAN', 'control'))
		info := os.exec([dpkg_deb, '--info', deb_path])
		assert info.exit_code == 0, 'dpkg-deb --info failed: ${info.output}'
		assert info.output.contains('Package: my-app'), 'unexpected --info: ${info.output}'
		assert info.output.contains('Version: 1.2.3'), 'unexpected --info: ${info.output}'
		contents := os.exec([dpkg_deb, '--contents', deb_path])
		assert contents.exit_code == 0, 'dpkg-deb --contents failed: ${contents.output}'
		assert contents.output.contains('usr/bin/my-app'), 'unexpected --contents: ${contents.output}'
		assert contents.output.contains('usr/share/applications/my-app.desktop'), 'unexpected --contents: ${contents.output}'
	}
}

// test_bundle_plan_rejects_invalid_config covers validation
// being applied before planning.
fn test_bundle_plan_rejects_invalid_config() {
	cfg := PackageConfig{
		name:    'app'
		version: '1.0.0'
		binary:  '/usr/bin/app'
	}
	cfg.bundle_plan() or {
		assert err.msg().contains('binary')
		return
	}
	assert false, 'expected absolute binary to be denied'
}

fn test_configurable_bundle_id_and_desktop_mime_category() {
	cfg := PackageConfig{
		name:         'notes'
		version:      '1.2.3'
		binary:       'target/release/notes'
		icon:         'assets/notes.png'
		description:  'Notes app'
		bundle_id:    'org.acme.notes'
		app_category: 'Office'
		mime_types:   ['text/markdown', 'text/plain']
	}
	plist := cfg.info_plist()!
	assert plist.contains('<string>org.acme.notes</string>')
	assert !plist.contains('dev.vulpi.notes')
	entry := cfg.desktop_entry()!
	assert entry.contains('Categories=Office;\n')
	assert entry.contains('MimeType=text/markdown;text/plain;\n')
}

fn test_appimage_materialize_and_rpm_staging_and_tar_gz() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-linux-extra')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.mkdir_all(os.join_path(src, 'dist'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'bin-data')!
	os.write_file(os.join_path(src, 'assets', 'my-app.png'), 'png-data')!
	os.write_file(os.join_path(src, 'dist', 'index.html'), '<h1>Hi</h1>')!

	cfg := PackageConfig{
		name:          'my-app'
		version:       '1.2.3'
		binary:        'build/my-app'
		icon:          'assets/my-app.png'
		description:   'My test app'
		resources_dir: 'dist'
		license:       'MIT'
	}

	appdir := os.join_path(root, 'AppDir')
	appdir_written := cfg.materialize_appdir(src, appdir)!
	assert appdir_written.contains('AppRun')
	assert appdir_written.contains('.DirIcon')
	assert appdir_written.contains('usr/share/my-app/dist/index.html')
	assert os.is_file(os.join_path(appdir, 'usr', 'bin', 'my-app'))

	rpm_dir := os.join_path(root, 'rpmbuild')
	rpm_written := cfg.materialize_rpm_staging(src, rpm_dir)!
	assert rpm_written.contains('SPECS/my-app.spec')
	spec := os.read_file(os.join_path(rpm_dir, 'SPECS', 'my-app.spec'))!
	assert spec.contains('Name:           my-app')
	assert spec.contains('License:        MIT')

	tar_out := os.join_path(root, 'tar-out')
	tgz := cfg.build_tar_gz(src, tar_out)!
	assert os.is_file(tgz)
	assert os.file_size(tgz) > 0

	// Verify pure-V deterministic .tar.gz decompresses and untars cleanly.
	raw_tar := gzip.decompress(os.read_bytes(tgz)!)!
	mut reader := &TestTarCapture{}
	mut untar := tar.new_untar(reader)
	untar.read_all_blocks(raw_tar)!
	assert 'my-app/bin/my-app' in reader.files
	assert reader.files['my-app/bin/my-app'] == 'bin-data'
	assert 'my-app/share/my-app/dist/index.html' in reader.files
	assert reader.files['my-app/share/my-app/dist/index.html'] == '<h1>Hi</h1>'
}

struct TestTarCapture {
mut:
	dirs  []string
	files map[string]string
	cur   []u8
}

fn (mut r TestTarCapture) dir_block(mut read tar.Read, _size u64) {
	r.dirs << read.get_path()
}

fn (mut r TestTarCapture) file_block(mut _read tar.Read, _size u64) {
	r.cur = []u8{}
}

fn (mut r TestTarCapture) data_block(mut read tar.Read, data []u8, pending int) {
	r.cur << data
	if pending == 0 {
		r.files[read.get_path()] = r.cur.bytestr()
	}
}

fn (mut _r TestTarCapture) other_block(mut _read tar.Read, _details string) {}

fn test_macos_entitlements_and_windows_dpi_nsis_wix_and_sbom() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-cross-meta')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.write_file(os.join_path(src, 'build', 'my-app.exe'), 'exe-data')!
	os.write_file(os.join_path(src, 'assets', 'WebView2Loader.dll'), 'dll-data')!
	os.write_file(os.join_path(src, 'assets', 'app.ico'), 'ico-data')!

	cfg := PackageConfig{
		name:              'my-app'
		version:           '1.2.3'
		binary:            'build/my-app.exe'
		webview2_loader:   'assets/WebView2Loader.dll'
		ico:               'assets/app.ico'
		emit_dpi_manifest: true
		bundle_id:         'com.example.myapp'
		description:       'Cross test'
		license:           'MIT'
	}

	ent := cfg.macos_entitlements_plist()!
	assert ent.contains('com.apple.security.network.client')

	win_out := os.join_path(root, 'win-bundle')
	win_written := cfg.materialize_windows_bundle(src, win_out)!
	assert win_written == ['my-app.exe', 'WebView2Loader.dll', 'app.ico', 'my-app.exe.manifest']
	manifest := os.read_file(os.join_path(win_out, 'my-app.exe.manifest'))!
	assert manifest.contains('PerMonitorV2')

	nsi := cfg.windows_nsis_script('my-app-1.2.3-setup.exe')!
	assert nsi.contains('WebView2Loader.dll')
	assert nsi.contains('my-app.exe.manifest')

	wxs := cfg.windows_wix_manifest('12345678-1234-1234-1234-1234567890AB')!
	assert wxs.contains('UpgradeCode="12345678-1234-1234-1234-1234567890AB"')
	assert wxs.contains('WebView2Loader.dll')

	sums := generate_sha256sums(win_out, ['my-app.exe', 'WebView2Loader.dll'])!
	assert sums.contains('  WebView2Loader.dll\n')
	assert sums.contains('  my-app.exe\n')
	sums_path := write_sha256sums(win_out, ['my-app.exe'], os.join_path(win_out, 'SHA256SUMS'))!
	assert os.is_file(sums_path)

	h_exe := compute_sha256_file(os.join_path(win_out, 'my-app.exe'))!
	cdx := cfg.generate_cyclonedx_sbom({
		'my-app.exe': h_exe
	})!
	assert cdx.contains('"bomFormat": "CycloneDX"')
	assert cdx.contains(h_exe)

	spdx := cfg.generate_spdx_sbom({
		'my-app.exe': h_exe
	})!
	assert spdx.contains('"spdxVersion": "SPDX-2.3"')
	assert spdx.contains(h_exe)
}

fn test_media_framework_assets_car_external_bins_and_dmg_layout() {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-dez-ext')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'bin'))!
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'app-bin')!
	os.write_file(os.join_path(src, 'bin', 'helper-aarch64-apple-darwin'), 'sidecar-bin')!
	os.write_file(os.join_path(src, 'assets', 'Assets.car'), 'car-bytes')!
	os.write_file(os.join_path(src, 'assets', 'AppIcon.icns'), 'icns-bytes')!
	os.write_file(os.join_path(src, 'assets', 'dmg-bg.png'), 'bg-bytes')!

	cfg := PackageConfig{
		name:                   'my-app'
		version:                '2.0.0'
		binary:                 'build/my-app'
		icns:                   'assets/AppIcon.icns'
		assets_car:             'assets/Assets.car'
		external_bins:          ['bin/helper-aarch64-apple-darwin']
		bundle_media_framework: true
		dmg_background:         'assets/dmg-bg.png'
		dmg_window_width:       720
		dmg_window_height:      480
		dmg_icon_size:          128
	}

	apprun := cfg.appimage_apprun()!
	assert apprun.contains('GST_PLUGIN_PATH')
	assert apprun.contains('LD_LIBRARY_PATH')
	assert build_linux_patchelf_args('patchelf', '/tmp/bin', '\$ORIGIN/../lib') == [
		'patchelf',
		'--set-rpath',
		'\$ORIGIN/../lib',
		'/tmp/bin',
	]

	appdir := os.join_path(root, 'AppDir')
	appdir_files := cfg.materialize_appdir(src, appdir)!
	assert appdir_files.contains('usr/bin/helper')
	assert os.is_file(os.join_path(appdir, 'usr', 'bin', 'helper'))

	mac_out := os.join_path(root, 'mac')
	mac_files := cfg.materialize_macos_bundle(src, mac_out)!
	assert mac_files.contains('My-app.app/Contents/Resources/Assets.car')
	assert mac_files.contains('My-app.app/Contents/MacOS/helper')
	assert os.read_file(os.join_path(mac_out, 'My-app.app', 'Contents', 'Resources', 'Assets.car'))! == 'car-bytes'
	assert os.read_file(os.join_path(mac_out, 'My-app.app', 'Contents', 'MacOS', 'helper'))! == 'sidecar-bin'

	layout := cfg.macos_dmg_layout_script('MyApp')!
	assert layout.contains('{100, 100, 820, 580}')
	assert layout.contains('set icon size of viewOptions to 128')
	assert layout.contains('.background:dmg-bg.png')
}

fn test_pkg_1_to_8_appimage_plist_dmg_and_actool() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-pkg-m6-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'tools'))!
	os.mkdir_all(os.join_path(src, 'extras'))!
	os.mkdir_all(os.join_path(src, 'assets', 'MyApp.icon'))!
	os.write_file(os.join_path(src, 'build', 'my-app'), 'app-bin')!
	os.write_file(os.join_path(src, 'extras', 'README.txt'), 'readme')!
	tool_bin := os.join_path(src, 'tools', 'appimagetool')
	rt_bin := os.join_path(src, 'tools', 'runtime-x86_64')
	os.write_file(tool_bin, 'tool-bytes')!
	os.write_file(rt_bin, 'runtime-bytes')!
	tool_sha := compute_sha256_file(tool_bin)!
	rt_sha := compute_sha256_file(rt_bin)!

	// PKG-1, PKG-2, PKG-3: full AppImage mode, pinned tool/runtime SHA-256, VULPI_HOST_* AppRun env.
	ai_cfg := PackageConfig{
		name:                    'my-app'
		version:                 '1.2.3'
		binary:                  'build/my-app'
		appimage_full_bundle:    true
		appimagetool_path:       'tools/appimagetool'
		appimage_runtime_file:   'tools/runtime-x86_64'
		appimagetool_sha256:     tool_sha
		appimage_runtime_sha256: rt_sha
	}
	apprun := ai_cfg.appimage_apprun()!
	assert apprun.contains('VULPI_HOST_LD_LIBRARY_PATH=')
	assert apprun.contains('VULPI_HOST_PATH=')
	assert apprun.contains('VULPI_HOST_XDG_DATA_DIRS=')
	assert apprun.contains('WEBKIT_EXEC_PATH=')
	assert resolve_and_verify_appimage_binary(src, 'appimagetool', ai_cfg.appimagetool_path,
		'', ai_cfg.appimagetool_sha256)! == tool_bin
	assert build_appimagetool_args(tool_bin, '/tmp/AppDir', '/tmp/out.AppImage', rt_bin) == [
		tool_bin,
		'--no-appstream',
		'--runtime-file',
		rt_bin,
		'/tmp/AppDir',
		'/tmp/out.AppImage',
	]
	assert build_linuxdeploy_args('/usr/bin/linuxdeploy', '/tmp/AppDir', '/tmp/app.desktop',
		'/tmp/app.png', ['gtk', 'gstreamer']) == [
		'/usr/bin/linuxdeploy',
		'--appdir',
		'/tmp/AppDir',
		'--desktop-file',
		'/tmp/app.desktop',
		'--icon-file',
		'/tmp/app.png',
		'--plugin',
		'gtk',
		'--plugin',
		'gstreamer',
	]
	mut bad_sha_err := ''
	resolve_and_verify_appimage_binary(src, 'appimage_runtime_file', ai_cfg.appimage_runtime_file,
		'', '0'.repeat(64)) or { bad_sha_err = err.msg() }
	assert bad_sha_err.contains('SHA-256 mismatch')

	// PKG-6, PKG-7, PKG-8: CFBundleVersion/CFBundleDisplayName, dmg_files + headless DS_Store, actool args.
	mac_cfg := PackageConfig{
		name:               'my-app'
		version:            '1.2.3'
		build_version:      '123'
		display_name:       'My Custom App'
		binary:             'build/my-app'
		icon_composer_path: 'assets/MyApp.icon'
		dmg_files:          [
			DmgFileEntry{
				src: 'extras/README.txt'
				dst: 'README.txt'
				x:   320
				y:   310
			},
		]
	}
	plist := mac_cfg.info_plist()!
	assert plist.contains('<key>CFBundleDisplayName</key>\n\t<string>My Custom App</string>')
	assert plist.contains('<key>CFBundleVersion</key>\n\t<string>123</string>')
	// Fallback when build_version / display_name omitted
	fallback_plist := ai_cfg.info_plist()!
	assert fallback_plist.contains('<key>CFBundleDisplayName</key>\n\t<string>My-app</string>')
	assert fallback_plist.contains('<key>CFBundleVersion</key>\n\t<string>1.2.3</string>')

	dmg_stage := os.join_path(root, 'dmg-stage')
	staged_dmg := stage_dmg_files(src, dmg_stage, mac_cfg.dmg_files)!
	assert staged_dmg == ['README.txt']
	assert os.read_file(os.join_path(dmg_stage, 'README.txt'))! == 'readme'
	dmg_layout := mac_cfg.macos_dmg_layout_script('MyApp')!
	assert dmg_layout.contains('set position of item "README.txt" of container window to {320, 310}')
	ds := mac_cfg.build_dmg_ds_store_bytes()!
	assert ds.len == 4 + 4 * 4096
	assert ds[4..8] == [u8(`B`), `u`, `d`, `1`]

	actool_args := build_actool_args('/usr/bin/xcrun', '/proj/assets/MyApp.icon', '/out/Resources',
		'13.0', '/tmp/partial.plist')
	assert actool_args[..3] == ['/usr/bin/xcrun', 'actool', '/proj/assets/MyApp.icon']
	assert '--minimum-deployment-target' in actool_args && '13.0' in actool_args
	assert '--app-icon' in actool_args && 'MyApp' in actool_args
}
