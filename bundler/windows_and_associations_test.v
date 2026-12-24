module bundler

import os

fn test_windows_nsis_customization_install_modes_and_hooks() ! {
	base := PackageConfig{
		name:         'acme-app'
		display_name: 'Acme App'
		version:      '2.0.0'
		binary:       'target/release/acme-app.exe'
		bundle_id:    'com.acme.app'
		windows_nsis: WindowsNsisConfig{
			install_mode:              'perMachine'
			languages:                 ['English', 'Spanish', 'German']
			display_language_selector: true
			license_file:              'assets/LICENSE.txt'
			header_image:              'assets/header.bmp'
			sidebar_image:             'assets/sidebar.bmp'
			installer_icon:            'assets/inst.ico'
			uninstall_icon:            'assets/uninst.ico'
			installer_hooks:           'windows/hooks.nsh'
			compression:               'lzma'
			start_menu_folder:         'Acme Suite'
			allow_downgrades:          true
		}
	}
	script := base.windows_nsis_script('acme-setup.exe')!
	assert script.contains('InstallDir "\$PROGRAMFILES64\\acme-app"')
	assert script.contains('RequestExecutionLevel admin')
	assert script.contains('SetShellVarContext all')
	assert script.contains('WriteRegStr HKLM ')
	assert script.contains('SetCompressor /SOLID lzma')
	assert script.contains('!insertmacro MUI_PAGE_LICENSE "LICENSE.txt"')
	assert script.contains('!define MUI_HEADERIMAGE_BITMAP "header.bmp"')
	assert script.contains('!define MUI_WELCOMEFINISHPAGE_BITMAP "sidebar.bmp"')
	assert script.contains('Icon "inst.ico"')
	assert script.contains('UninstallIcon "uninst.ico"')
	assert script.contains('!include "hooks.nsh"')
	assert script.contains('!insertmacro NSIS_HOOK_PREINSTALL')
	assert script.contains('!insertmacro NSIS_HOOK_POSTUNINSTALL')
	assert script.contains('!insertmacro MUI_LANGUAGE "English"')
	assert script.contains('!insertmacro MUI_LANGUAGE "Spanish"')
	assert script.contains('!insertmacro MUI_LANGUAGE "German"')
	assert script.contains('!insertmacro MUI_LANGDLL_DISPLAY')
	assert script.contains('CreateDirectory "\$SMPROGRAMS\\Acme Suite"')
	assert script.contains('CreateShortcut "\$SMPROGRAMS\\Acme Suite\\acme-app.lnk"')
	assert script.contains('RMDir "\$SMPROGRAMS\\Acme Suite"')

	both_cfg := PackageConfig{
		...base
		windows_nsis: WindowsNsisConfig{
			install_mode: 'both'
		}
	}
	both_script := both_cfg.windows_nsis_script('acme-both.exe')!
	assert both_script.contains('!include "MultiUser.nsh"')
	assert both_script.contains('!insertmacro MULTIUSER_PAGE_INSTALLMODE')
	assert both_script.contains('WriteRegStr SHCTX ')

	tpl := base.windows_nsis_script_from_template('Name "{{display_name}} {{version}}"\nOutFile "{{out_file}}"\n; {{bundle_id}} {{install_mode}}',
		'custom.exe')!
	assert tpl.contains('Name "Acme App 2.0.0"')
	assert tpl.contains('OutFile "custom.exe"')
	assert tpl.contains('com.acme.app perMachine')
}

fn test_windows_wix_customization_per_machine_both_and_downgrades() ! {
	cfg := PackageConfig{
		name:        'acme-app'
		version:     '2.0.0'
		binary:      'target/release/acme-app.exe'
		bundle_id:   'com.acme.app'
		windows_wix: WindowsWixConfig{
			install_mode:         'perMachine'
			language:             'es-ES'
			license_file:         'assets/license.rtf'
			banner_path:          'assets/banner.bmp'
			dialog_image_path:    'assets/dialog.bmp'
			start_menu_folder:    'Acme Tools'
			allow_downgrades:     true
			component_group_refs: ['ExtraCompGroup']
			component_refs:       ['ExtraComp']
			feature_group_refs:   ['ExtraFeatureGroup']
		}
	}
	upgrade := derive_wix_upgrade_code('com.acme.app')
	v4 := cfg.windows_wix_manifest_v4_for_files(upgrade, [])!
	assert v4.contains('Scope="perMachine"')
	assert v4.contains('Language="3082"')
	assert v4.contains('<StandardDirectory Id="ProgramFiles64Folder">')
	assert v4.contains('<MajorUpgrade AllowDowngrades="yes"/>')
	assert v4.contains('Id="WixUILicenseRtf" Value="license.rtf"')
	assert v4.contains('Id="WixUIBannerBmp" Value="banner.bmp"')
	assert v4.contains('Id="WixUIDialogBmp" Value="dialog.bmp"')
	assert v4.contains('Name="Acme Tools"')
	assert v4.contains('<ComponentGroupRef Id="ExtraCompGroup"/>')
	assert v4.contains('<ComponentRef Id="ExtraComp"/>')
	assert v4.contains('<FeatureGroupRef Id="ExtraFeatureGroup"/>')
	assert v4.contains('Root="HKLM"')

	both_cfg := PackageConfig{
		...cfg
		windows_wix: WindowsWixConfig{
			install_mode: 'both'
		}
	}
	v3_both := both_cfg.windows_wix_manifest(upgrade)!
	assert v3_both.contains('<Property Id="ALLUSERS" Value="2"/>')
	assert v3_both.contains('<Property Id="MSIINSTALLPERUSER" Value="1"/>')
	assert v3_both.contains('Root="HKMU"')
}

fn test_windows_webview2_install_modes_offline_fixed_and_skip() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_wv2_modes_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }
	os.mkdir_all(os.join_path(tmp, 'src', 'bin'))!
	os.mkdir_all(os.join_path(tmp, 'src', 'wv2-fixed', 'locales'))!
	os.write_file(os.join_path(tmp, 'src', 'bin', 'app.exe'), 'MZ')!
	os.write_file(os.join_path(tmp, 'src', 'bin', 'WebView2Offline.exe'), 'OFFLINE')!
	os.write_file(os.join_path(tmp, 'src', 'wv2-fixed', 'msedgewebview2.exe'), 'EDGE')!
	os.write_file(os.join_path(tmp, 'src', 'wv2-fixed', 'locales', 'en-US.pak'), 'PAK')!

	// 1. Offline installer: no network download, bundles offline exe & runs /silent /install.
	offline_cfg := PackageConfig{
		name:                  'app'
		version:               '1.0.0'
		binary:                'bin/app.exe'
		webview2_install_mode: WebView2InstallModeConfig{
			mode:   'offlineInstaller'
			path:   'bin/WebView2Offline.exe'
			silent: true
		}
	}
	offline_written := offline_cfg.materialize_windows_bundle(os.join_path(tmp, 'src'),
		os.join_path(tmp, 'out-offline'))!
	assert 'WebView2Offline.exe' in offline_written
	offline_nsi := offline_cfg.windows_nsis_script_for_files('setup.exe', offline_written)!
	assert offline_nsi.contains('File "WebView2Offline.exe"')
	assert offline_nsi.contains('ExecWait \'"\$INSTDIR\\WebView2Offline.exe" /silent /install\'')
	assert !offline_nsi.contains('NSISdl::download')
	offline_wxs := offline_cfg.windows_wix_manifest_v4_for_files(derive_wix_upgrade_code('dev.vulpi.app'),
		offline_written)!
	assert offline_wxs.contains('Id="InstallWebView2"')
	assert offline_wxs.contains('Source="WebView2Offline.exe"')

	// 2. Fixed runtime: stages full runtime tree + webview2-runtime.path marker.
	fixed_cfg := PackageConfig{
		name:                  'app'
		version:               '1.0.0'
		binary:                'bin/app.exe'
		webview2_install_mode: WebView2InstallModeConfig{
			mode: 'fixedRuntime'
			path: 'wv2-fixed'
		}
	}
	fixed_written := fixed_cfg.materialize_windows_bundle(os.join_path(tmp, 'src'),
		os.join_path(tmp, 'out-fixed'))!
	assert 'webview2-runtime/msedgewebview2.exe' in fixed_written
	assert 'webview2-runtime/locales/en-US.pak' in fixed_written
	assert 'webview2-runtime.path' in fixed_written
	assert os.read_file(os.join_path(tmp, 'out-fixed', 'webview2-runtime.path'))!.trim_space() == 'webview2-runtime'
	fixed_nsi := fixed_cfg.windows_nsis_script_for_files('setup.exe', fixed_written)!
	assert fixed_nsi.contains('File /r "webview2-runtime\\*.*"')
	assert fixed_nsi.contains('RMDir /r "\$INSTDIR\\webview2-runtime"')
	fixed_wxs := fixed_cfg.windows_wix_manifest_v4_for_files(derive_wix_upgrade_code('dev.vulpi.app'),
		fixed_written)!
	assert fixed_wxs.contains('Id="WEBVIEW2RUNTIMEDIR" Name="webview2-runtime"')
	assert fixed_wxs.contains('webview2-runtime\\msedgewebview2.exe')

	// 3. Skip mode: emits neither download nor embedded installer.
	skip_cfg := PackageConfig{
		name:                  'app'
		version:               '1.0.0'
		binary:                'bin/app.exe'
		webview2_bootstrapper: 'bin/WebView2Offline.exe'
		webview2_install_mode: WebView2InstallModeConfig{
			mode: 'skip'
		}
	}
	skip_nsi := skip_cfg.windows_nsis_script('setup.exe')!
	assert !skip_nsi.contains('WebView2Offline.exe')
	assert !skip_nsi.contains('NSISdl::download')
	skip_wxs := skip_cfg.windows_wix_manifest_v4_for_files(derive_wix_upgrade_code('dev.vulpi.app'),
		[])!
	assert !skip_wxs.contains('InstallWebView2')
}

fn test_file_associations_all_platforms_and_safe_windows_uninstall() ! {
	cfg := PackageConfig{
		name:              'vnotes'
		display_name:      'VNotes'
		version:           '1.0.0'
		binary:            'target/release/vnotes'
		bundle_id:         'dev.vulpi.vnotes'
		file_associations: [
			FileAssociation{
				ext:           ['md', '.vnote']
				name:          'VNotes Document'
				description:   'VNotes Markdown Document'
				mime_type:     'text/x-vnote'
				content_types: ['net.daringfireball.markdown']
				role:          'Editor'
				rank:          'Owner'
				exported_type: ExportedTypeConfig{
					identifier:  'dev.vulpi.vnotes.document'
					conforms_to: ['public.plain-text']
					description: 'VNotes Note File'
				}
			},
		]
	}

	// Linux .desktop + XDG shared-mime-info XML + deb/rpm/AppImage plans
	desktop := cfg.desktop_entry()!
	assert desktop.contains('Exec=vnotes %U\n')
	assert desktop.contains('MimeType=text/x-vnote;\n')
	mime_xml := cfg.xdg_mime_package_xml()!
	assert mime_xml.contains('<mime-type type="text/x-vnote">')
	assert mime_xml.contains('<glob pattern="*.md"/>')
	assert mime_xml.contains('<glob pattern="*.vnote"/>')
	assert 'usr/share/mime/packages/vnotes.xml' in cfg.deb_stage_plan()!
	assert 'usr/share/mime/packages/vnotes.xml' in cfg.appimage_plan()!
	assert 'SOURCES/vnotes.xml' in cfg.rpm_stage_plan()!
	assert cfg.rpm_spec()!.contains('/usr/share/mime/packages/vnotes.xml')
	assert cfg.deb_postinst_script().contains('update-mime-database')

	// macOS Info.plist: CFBundleDocumentTypes + UTExportedTypeDeclarations
	plist := cfg.info_plist()!
	assert plist.contains('<key>CFBundleDocumentTypes</key>')
	assert plist.contains('<string>VNotes Document</string>')
	assert plist.contains('<string>md</string>')
	assert plist.contains('<string>vnote</string>')
	assert plist.contains('<string>text/x-vnote</string>')
	assert plist.contains('<string>dev.vulpi.vnotes.document</string>')
	assert plist.contains('<key>UTExportedTypeDeclarations</key>')
	assert plist.contains('<key>public.filename-extension</key>')

	// Windows NSIS: registers app-owned ProgID + OpenWithProgids and NEVER deletes Software\Classes\.md
	nsi := cfg.windows_nsis_script('vnotes-setup.exe')!
	assert nsi.contains('WriteRegStr HKCU "Software\\Classes\\dev.vulpi.vnotes.md"')
	assert nsi.contains('WriteRegStr HKCU "Software\\Classes\\.md\\OpenWithProgids" "dev.vulpi.vnotes.md" ""')
	assert nsi.contains('DeleteRegValue HKCU "Software\\Classes\\.md\\OpenWithProgids" "dev.vulpi.vnotes.md"')
	assert nsi.contains('DeleteRegKey HKCU "Software\\Classes\\dev.vulpi.vnotes.md"')
	assert !nsi.contains('DeleteRegKey HKCU "Software\\Classes\\.md"')
	assert !nsi.contains('DeleteRegKey HKCU "Software\\Classes\\.vnote"')

	// Windows WiX: app-owned ProgID + OpenWithProgids
	wxs := cfg.windows_wix_manifest_v4_for_files(derive_wix_upgrade_code('dev.vulpi.vnotes'),
		[])!
	assert wxs.contains('Key="Software\\Classes\\dev.vulpi.vnotes.md"')
	assert wxs.contains('Key="Software\\Classes\\.md\\OpenWithProgids" Name="dev.vulpi.vnotes.md"')

	// Android: intent-filter with content/file schemes, mimeType, and pathPattern
	manifest := cfg.android_manifest_xml()!
	assert manifest.contains('<data android:scheme="content" />')
	assert manifest.contains('<data android:mimeType="text/x-vnote" />')
	assert manifest.contains('android:pathPattern=".*\\.md"')
	assert manifest.contains('android:pathPattern=".*\\.vnote"')
}
