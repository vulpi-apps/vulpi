module bundler

import os

fn test_linux_full_appimage_fails_closed_on_missing_tools_helpers_and_media() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-appimage-strict-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!

	// 1. Missing WebKitGTK helpers must return an error, never silently succeed
	empty_helpers := os.join_path(root, 'empty-helpers')
	os.mkdir_all(empty_helpers)!
	mut wk_err := ''
	stage_linux_webkit_helpers_from_dirs(os.join_path(root, 'ad1'), [empty_helpers]) or {
		wk_err = err.msg()
	}
	assert wk_err.contains('WebKitWebProcess')

	// Partial helpers (missing WebKitNetworkProcess) must also fail
	partial_helpers := os.join_path(root, 'partial-helpers')
	os.mkdir_all(partial_helpers)!
	os.write_file(os.join_path(partial_helpers, 'WebKitWebProcess'), 'wk-web')!
	wk_err = ''
	stage_linux_webkit_helpers_from_dirs(os.join_path(root, 'ad2'), [partial_helpers]) or {
		wk_err = err.msg()
	}
	assert wk_err.contains('WebKitNetworkProcess')

	// Complete helpers succeed
	os.write_file(os.join_path(partial_helpers, 'WebKitNetworkProcess'), 'wk-net')!
	staged_wk := stage_linux_webkit_helpers_from_dirs(os.join_path(root, 'ad3'), [partial_helpers])!
	assert 'usr/libexec/webkit2gtk-4.1/WebKitWebProcess' in staged_wk
	assert 'usr/libexec/webkit2gtk-4.1/WebKitNetworkProcess' in staged_wk

	// 2. Missing GStreamer plugins must fail clearly when bundle_media_framework is enabled
	empty_gst := os.join_path(root, 'empty-gst')
	os.mkdir_all(empty_gst)!
	mut gst_err := ''
	stage_linux_media_framework_from_dirs(os.join_path(root, 'app'), os.join_path(root, 'ad4'),
		[empty_gst], '') or { gst_err = err.msg() }
	assert gst_err.contains('no GStreamer 1.0')

	// 3. Failing patchelf exit code must fail clearly (never ignored)
	$if !windows {
		gst_dir := os.join_path(root, 'gst-plugins')
		os.mkdir_all(gst_dir)!
		os.write_file(os.join_path(gst_dir, 'libgstcoreelements.so'), 'fake-so')!
		fake_patchelf := os.join_path(root, 'fail-patchelf.sh')
		os.write_file(fake_patchelf, '#!/bin/sh\necho "patchelf boom" >&2\nexit 7\n')!
		os.chmod(fake_patchelf, 0o755)!
		app_bin := os.join_path(root, 'fake-app')
		os.write_file(app_bin, 'bin')!
		mut pe_err := ''
		stage_linux_media_framework_from_dirs(app_bin, os.join_path(root, 'ad5'), [gst_dir],
			fake_patchelf) or { pe_err = err.msg() }
		assert pe_err.contains('patchelf failed') && pe_err.contains('exit 7')
	}

	// 4. ldd parser skips core glibc libs and keeps app/plugin shared libs
	ldd_sample := '\tlinux-vdso.so.1 (0x00007fff)\n\tlibgstreamer-1.0.so.0 => /usr/lib/x86_64-linux-gnu/libgstreamer-1.0.so.0 (0x7f01)\n\tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x7f02)\n\tlibglib-2.0.so.0 => /usr/lib/x86_64-linux-gnu/libglib-2.0.so.0 (0x7f03)\n'
	parsed_libs := parse_ldd_shared_libs(ldd_sample)
	assert '/usr/lib/x86_64-linux-gnu/libgstreamer-1.0.so.0' in parsed_libs
	assert '/usr/lib/x86_64-linux-gnu/libglib-2.0.so.0' in parsed_libs
	assert !parsed_libs.any(it.contains('libc.so'))

	// 5. verify_appdir_before_pack rejects incomplete full AppDir and accepts complete one
	cfg := PackageConfig{
		name:                   'demo'
		version:                '1.0.0'
		binary:                 'bin/demo'
		appimage_full_bundle:   true
		bundle_media_framework: true
	}
	appdir := os.join_path(root, 'verify-appdir')
	os.mkdir_all(os.join_path(appdir, 'usr', 'bin'))!
	os.write_file(os.join_path(appdir, 'AppRun'), '#!/bin/sh\n')!
	os.write_file(os.join_path(appdir, 'demo.desktop'), '[Desktop Entry]\n')!
	os.write_file(os.join_path(appdir, 'usr', 'bin', 'demo'), 'bin')!

	mut ver_err := ''
	cfg.verify_appdir_before_pack(appdir) or { ver_err = err.msg() }
	assert ver_err.contains('WebKitWebProcess')

	os.mkdir_all(os.join_path(appdir, 'usr', 'libexec', 'webkit2gtk-4.1'))!
	os.write_file(os.join_path(appdir, 'usr', 'libexec', 'webkit2gtk-4.1', 'WebKitWebProcess'),
		'wk')!
	os.write_file(os.join_path(appdir, 'usr', 'libexec', 'webkit2gtk-4.1', 'WebKitNetworkProcess'),
		'wk')!
	ver_err = ''
	cfg.verify_appdir_before_pack(appdir) or { ver_err = err.msg() }
	assert ver_err.contains('no bundled shared libraries')

	os.mkdir_all(os.join_path(appdir, 'usr', 'lib', 'gstreamer-1.0'))!
	os.write_file(os.join_path(appdir, 'usr', 'lib', 'libwebkit2gtk-4.1.so.0'), 'so')!
	ver_err = ''
	cfg.verify_appdir_before_pack(appdir) or { ver_err = err.msg() }
	assert ver_err.contains('no GStreamer plugins')

	os.write_file(os.join_path(appdir, 'usr', 'lib', 'gstreamer-1.0', 'libgstcoreelements.so'),
		'so')!
	cfg.verify_appdir_before_pack(appdir)!

	// 6. Full bundle without linuxdeploy on PATH fails clearly
	$if linux {
		orig_path := os.getenv('PATH')
		os.setenv('PATH', os.join_path(root, 'empty-path'), true)
		defer { os.setenv('PATH', orig_path, true) }
		mut ld_err := ''
		cfg.resolve_full_appimage_linuxdeploy() or { ld_err = err.msg() }
		assert ld_err.contains('linuxdeploy')
	}
}

fn test_deb_and_rpm_dependencies_metadata_files_and_scripts() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-deb-rpm-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'scripts'))!
	os.mkdir_all(os.join_path(src, 'docs'))!
	os.write_file(os.join_path(src, 'build', 'demo'), 'binary-data')!
	os.write_file(os.join_path(src, 'docs', 'README.txt'), 'readme-content')!
	os.write_file(os.join_path(src, 'docs', 'changelog'), 'demo (1.0.0) unstable; urgency=low\n\n  * Initial.\n')!
	os.write_file(os.join_path(src, 'scripts', 'preinst.sh'), '#!/bin/sh\necho preinst\n')!
	os.write_file(os.join_path(src, 'scripts', 'postinst.sh'), '#!/bin/sh\necho custom-postinst\n')!
	os.write_file(os.join_path(src, 'scripts', 'prerm.sh'), '#!/bin/sh\necho custom-prerm\n')!
	os.write_file(os.join_path(src, 'scripts', 'postrm.sh'), '#!/bin/sh\necho postrm\n')!

	cfg := PackageConfig{
		name:        'demo'
		version:     '1.0.0'
		binary:      'build/demo'
		description: 'Demo desktop app'
		maintainer:  'Demo Team <team@example.com>'
		homepage:    'https://example.com/demo'
		deb:         DebConfig{
			depends:             ['libsqlite3-0']
			recommends:          ['xdg-utils']
			provides:            ['demo-viewer']
			conflicts:           ['demo-legacy']
			replaces:            ['demo-legacy']
			section:             'graphics'
			priority:            'extra'
			changelog:           'docs/changelog'
			files:               {
				'/usr/share/doc/demo/README.txt': 'docs/README.txt'
			}
			pre_install_script:  'scripts/preinst.sh'
			post_install_script: 'scripts/postinst.sh'
			pre_remove_script:   'scripts/prerm.sh'
			post_remove_script:  'scripts/postrm.sh'
		}
		rpm:         RpmConfig{
			depends:             ['webkit2gtk4.1', 'gtk3']
			recommends:          ['xdg-utils']
			provides:            ['demo-viewer']
			conflicts:           ['demo-legacy']
			replaces:            ['demo-legacy']
			release:             '2'
			files:               {
				'/usr/share/doc/demo/README.txt': 'docs/README.txt'
			}
			pre_install_script:  'scripts/preinst.sh'
			post_install_script: 'scripts/postinst.sh'
			pre_remove_script:   'scripts/prerm.sh'
			post_remove_script:  'scripts/postrm.sh'
		}
	}

	// Debian control includes default WebKitGTK/GTK deps, detected deps, user deps, and metadata
	ctrl := cfg.deb_control_with_metadata(42, ['libnotify4', 'libgtk-3-0'])!
	assert ctrl.contains('Section: graphics\n')
	assert ctrl.contains('Priority: extra\n')
	assert ctrl.contains('Homepage: https://example.com/demo\n')
	assert ctrl.contains('Installed-Size: 42\n')
	assert ctrl.contains('Depends: libwebkit2gtk-4.1-0, libgtk-3-0, libnotify4, libsqlite3-0\n')
	assert ctrl.contains('Recommends: xdg-utils\n')
	assert ctrl.contains('Provides: demo-viewer\n')
	assert ctrl.contains('Conflicts: demo-legacy\n')
	assert ctrl.contains('Replaces: demo-legacy\n')

	// shlibdeps + ldd parsers
	assert parse_shlibdeps_output('shlibs:Depends=libc6 (>= 2.34), libgtk-3-0 (>= 3.21.5)\n') == [
		'libc6 (>= 2.34)',
		'libgtk-3-0 (>= 3.21.5)',
	]
	ldd_deps := infer_deb_deps_from_ldd('\tlibayatana-appindicator3.so.1 => /usr/lib/libayatana-appindicator3.so.1\n\tlibnotify.so.4 => /usr/lib/libnotify.so.4\n')
	assert 'libayatana-appindicator3-1' in ldd_deps
	assert 'libnotify4' in ldd_deps

	// Debian staging extras write combined maintainer scripts, extra files, and gzipped changelog
	deb_stage := os.join_path(root, 'deb-stage')
	cfg.materialize_deb_staging(src, deb_stage)!
	cfg.write_deb_extras(src, deb_stage)!
	assert os.read_file(os.join_path(deb_stage, 'DEBIAN', 'postinst'))!.contains('custom-postinst')
	assert os.read_file(os.join_path(deb_stage, 'DEBIAN', 'postinst'))!.contains('update-desktop-database')
	assert os.read_file(os.join_path(deb_stage, 'DEBIAN', 'prerm'))!.contains('custom-prerm')
	assert os.is_file(os.join_path(deb_stage, 'DEBIAN', 'preinst'))
	assert os.is_file(os.join_path(deb_stage, 'DEBIAN', 'postrm'))
	assert os.read_file(os.join_path(deb_stage, 'usr', 'share', 'doc', 'demo', 'README.txt'))! == 'readme-content'
	assert os.file_size(os.join_path(deb_stage, 'usr', 'share', 'doc', 'demo', 'changelog.Debian.gz')) > 0
	assert compute_dir_size_kb(deb_stage) > 0

	// RPM staging renders relationships, extra files, and scriptlets
	rpm_stage := os.join_path(root, 'rpm-stage')
	cfg.materialize_rpm_staging(src, rpm_stage)!
	spec := os.read_file(os.join_path(rpm_stage, 'SPECS', 'demo.spec'))!
	assert spec.contains('Release:        2\n')
	assert spec.contains('Requires:       webkit2gtk4.1\n')
	assert spec.contains('Recommends:     xdg-utils\n')
	assert spec.contains('Provides:       demo-viewer\n')
	assert spec.contains('Conflicts:      demo-legacy\n')
	assert spec.contains('Obsoletes:      demo-legacy\n')
	assert spec.contains('/usr/share/doc/demo/README.txt\n')
	assert spec.contains('%pre\necho preinst\n')
	assert spec.contains('%post\necho custom-postinst\n')
	assert spec.contains('%preun\necho custom-prerm\n')
	assert spec.contains('%postun\necho postrm\n')
}

fn test_windows_installers_match_all_staged_files_uninstall_data_wix_v4_and_upgrade_codes() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-win-parity-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'target', 'release'))!
	os.mkdir_all(os.join_path(src, 'bin'))!
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.mkdir_all(os.join_path(src, 'vendor'))!
	os.mkdir_all(os.join_path(src, 'dist', 'nested'))!
	os.write_file(os.join_path(src, 'target', 'release', 'my-app.exe'), 'app-exe')!
	os.write_file(os.join_path(src, 'bin', 'ffmpeg-x86_64-pc-windows-msvc.exe'), 'ffmpeg-bin')!
	os.write_file(os.join_path(src, 'vendor', 'WebView2Loader.dll'), 'loader-dll')!
	os.write_file(os.join_path(src, 'vendor', 'MicrosoftEdgeWebview2Setup.exe'), 'boot-exe')!
	os.write_file(os.join_path(src, 'assets', 'app.ico'), 'ico-bytes')!
	os.write_file(os.join_path(src, 'dist', 'nested', 'index.html'), '<h1>hi</h1>')!

	cfg := PackageConfig{
		name:                  'my-app'
		display_name:          'My App'
		bundle_id:             'com.example.myapp'
		version:               '1.4.0'
		binary:                'target/release/my-app.exe'
		maintainer:            'Example Corp'
		ico:                   'assets/app.ico'
		webview2_loader:       'vendor/WebView2Loader.dll'
		webview2_bootstrapper: 'vendor/MicrosoftEdgeWebview2Setup.exe'
		external_bins:         ['bin/ffmpeg-x86_64-pc-windows-msvc.exe']
		emit_dpi_manifest:     true
		resources_dir:         'dist'
	}

	stage := os.join_path(root, 'stage')
	staged := cfg.materialize_windows_bundle(src, stage)!
	assert 'my-app.exe' in staged
	assert 'ffmpeg.exe' in staged
	assert 'WebView2Loader.dll' in staged
	assert 'MicrosoftEdgeWebview2Setup.exe' in staged
	assert 'app.ico' in staged
	assert 'my-app.exe.manifest' in staged
	assert 'resources/dist/nested/index.html' in staged

	// 1. NSIS script installs AND uninstalls every single staged root file + Uninstall registry key
	nsi := cfg.windows_nsis_script_for_files('my-app-1.4.0-setup.exe', staged)!
	for rel in ['my-app.exe', 'ffmpeg.exe', 'WebView2Loader.dll', 'MicrosoftEdgeWebview2Setup.exe',
		'app.ico', 'my-app.exe.manifest'] {
		assert nsi.contains('File "${rel}"'), 'NSIS install missing ${rel}'
		assert nsi.contains('Delete "\$INSTDIR\\${rel}"'), 'NSIS uninstall missing ${rel}'
	}
	assert nsi.contains('File /r "resources\\*.*"')
	assert nsi.contains('RMDir /r "\$INSTDIR\\resources"')
	assert nsi.contains('Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\com.example.myapp')
	assert nsi.contains('"DisplayName" "My App"')
	assert nsi.contains('"DisplayVersion" "1.4.0"')
	assert nsi.contains('"Publisher" "Example Corp"')
	assert nsi.contains('"DisplayIcon" "\$INSTDIR\\app.ico"')
	assert nsi.contains('DeleteRegKey HKCU "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\com.example.myapp"')

	// 2. Deterministic per-app UpgradeCode differs across different bundle IDs
	code_a := derive_wix_upgrade_code('com.example.alpha')
	code_b := derive_wix_upgrade_code('com.example.beta')
	assert code_a == derive_wix_upgrade_code('com.example.alpha')
	assert code_a != code_b
	assert code_a.len == 36 && code_a != '00000000-0000-4000-8000-000000000001'

	// 3. WiX v3 and v4 manifests both contain EVERY staged file, Start menu shortcut, ARP icon, and WebView2 CustomAction
	wxs_v3 := cfg.windows_wix_manifest_for_files(code_a, staged)!
	assert wxs_v3.contains('xmlns="http://schemas.microsoft.com/wix/2006/wi"')
	assert wxs_v3.contains('<Product ')
	assert wxs_v3.contains('FileKey="WebView2Bootstrapper"')

	wxs_v4 := cfg.windows_wix_manifest_v4_for_files(code_a, staged)!
	assert wxs_v4.contains('xmlns="http://wixtoolset.org/schemas/v4/wxs"')
	assert wxs_v4.contains('<Package Name="My App"')
	assert wxs_v4.contains('Scope="perUser"')
	assert wxs_v4.contains('<StandardDirectory Id="ProgramMenuFolder">')
	assert wxs_v4.contains('FileRef="WebView2Bootstrapper"')

	for wxs in [wxs_v3, wxs_v4] {
		for rel in ['my-app.exe', 'ffmpeg.exe', 'WebView2Loader.dll', 'MicrosoftEdgeWebview2Setup.exe',
			'app.ico', 'my-app.exe.manifest', 'resources\\dist\\nested\\index.html'] {
			assert wxs.contains('Source="${rel}"'), 'WiX manifest missing staged file ${rel}'
		}
		assert wxs.contains('Id="AppStartMenuShortcut"')
		assert wxs.contains('Id="ARPPRODUCTICON"')
		assert wxs.contains('Id="InstallWebView2"')
		assert wxs.contains('<ComponentRef Id="ApplicationShortcut"/>')
	}
}

fn test_windows_authenticode_signing_hook_custom_command_failure_and_no_sign() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-win-sign-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'target', 'release'))!
	os.mkdir_all(os.join_path(src, 'bin'))!
	os.write_file(os.join_path(src, 'target', 'release', 'signed-app.exe'), 'exe-bytes')!
	os.write_file(os.join_path(src, 'bin', 'helper-x86_64-pc-windows-msvc.exe'), 'helper-bytes')!

	// 1. Argv template parsing ({file}, %1, quoted args, signtool args)
	assert build_windows_sign_command_args('osslsigncode sign -in "{file}" -out "{file}"',
		'/tmp/my app.exe')! == ['osslsigncode', 'sign', '-in', '/tmp/my app.exe', '-out',
		'/tmp/my app.exe']
	assert build_windows_sign_command_args('custom-signer --target %1', 'C:\\app.exe')! == [
		'custom-signer',
		'--target',
		'C:\\app.exe',
	]
	assert build_signtool_args('signtool.exe', 'app.exe', 'AABBCC', 'SHA384',
		'http://ts.example.com', true) == ['signtool.exe', 'sign', '/sha1', 'AABBCC', '/fd', 'SHA384',
		'/tr', 'http://ts.example.com', '/td', 'SHA384', 'app.exe']
	assert build_signtool_args('signtool.exe', 'app.exe', 'AABBCC', 'SHA256',
		'http://ts.example.com', false) == ['signtool.exe', 'sign', '/sha1', 'AABBCC', '/fd', 'SHA256',
		'/t', 'http://ts.example.com', 'app.exe']

	// 2. Custom sign_command signs BOTH app executable and sidecar binary, and respects --no-sign
	$if !windows {
		log_file := os.join_path(root, 'signed.log')
		signer_script := os.join_path(root, 'mock-signer.sh')
		os.write_file(signer_script, '#!/bin/sh\necho "\$1" >> "${log_file}"\n')!
		os.chmod(signer_script, 0o755)!

		cfg := PackageConfig{
			name:          'signed-app'
			version:       '1.0.0'
			binary:        'target/release/signed-app.exe'
			external_bins: ['bin/helper-x86_64-pc-windows-msvc.exe']
			windows_sign:  WindowsSignConfig{
				sign_command: '${signer_script} {file}'
			}
		}
		stage := os.join_path(root, 'stage')
		written := cfg.materialize_windows_bundle(src, stage)!

		// --no-sign skips signing completely
		skipped := cfg.sign_windows_bundle_dir(stage, written, true)!
		assert skipped.len == 0
		assert !os.exists(log_file)

		// Active signing signs both exe and sidecar
		signed := cfg.sign_windows_bundle_dir(stage, written, false)!
		assert 'signed-app.exe' in signed
		assert 'helper.exe' in signed
		logged := os.read_file(log_file)!
		assert logged.contains('signed-app.exe')
		assert logged.contains('helper.exe')

		// 3. Signing failure fails the build loudly
		fail_script := os.join_path(root, 'fail-signer.sh')
		os.write_file(fail_script, '#!/bin/sh\necho "bad cert" >&2\nexit 1\n')!
		os.chmod(fail_script, 0o755)!
		fail_cfg := PackageConfig{
			...cfg
			windows_sign: WindowsSignConfig{
				sign_command: '${fail_script} {file}'
			}
		}
		mut sign_err := ''
		fail_cfg.sign_windows_bundle_dir(stage, written, false) or { sign_err = err.msg() }
		assert sign_err.contains('windows.sign_command failed')
	}
}
