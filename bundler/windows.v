// Windows packaging builders for vulpi.bundler: PerMonitorV2 DPI-aware
// Win32 manifest, NSIS (`.nsi` + `makensis`), WiX MSI (`.wxs` + `wix`/
// `candle`/`light`), and `signtool` Authenticode hook.
module bundler

import os

// WindowsBuildError is returned when a Windows installer or signing step fails
// or requires Windows tooling that is absent.
pub struct WindowsBuildError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the WindowsBuildError message (IError).
pub fn (e WindowsBuildError) msg() string {
	return e.message
}

// code returns 1 for WindowsBuildError (IError).
pub fn (e WindowsBuildError) code() int {
	return 1
}

// windows_dpi_manifest returns a Win32 application manifest declaring
// `PerMonitorV2` DPI awareness and Windows 10/11 compatibility.
pub fn (c PackageConfig) windows_dpi_manifest() !string {
	c.validate()!
	id := c.effective_bundle_id()
	return [
		'<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
		'<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">',
		'  <assemblyIdentity version="${xml_escape(numeric_win_version(c.version))}" processorArchitecture="*" name="${xml_escape(id)}" type="win32"/>',
		'  <description>${xml_escape(c.description)}</description>',
		'  <application xmlns="urn:schemas-microsoft-com:asm.v3">',
		'    <windowsSettings>',
		'      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>',
		'      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2, PerMonitor</dpiAwareness>',
		'    </windowsSettings>',
		'  </application>',
		'  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">',
		'    <application>',
		'      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>',
		'    </application>',
		'  </compatibility>',
		'</assembly>',
	].join('\n') + '\n'
}

// windows_nsis_file_name returns `<name>-<version>-setup.exe`.
pub fn (c PackageConfig) windows_nsis_file_name() !string {
	c.validate()!
	return '${c.name}-${c.version}-setup.exe'
}

// windows_msi_file_name returns `<name>-<version>.msi`.
pub fn (c PackageConfig) windows_msi_file_name() !string {
	c.validate()!
	return '${c.name}-${c.version}.msi'
}

// windows_nsis_script renders an NSIS `.nsi` script packaging the materialized
// Windows bundle into `out_installer`.
pub fn (c PackageConfig) windows_nsis_script(out_installer string) !string {
	c.validate()!
	exe := windows_exe_name(c.binary)
	mut lines := []string{}
	lines << '!include "MUI2.nsh"'
	lines << 'Name "${c.name} ${c.version}"'
	lines << 'OutFile "${out_installer}"'
	lines << 'InstallDir "\$LOCALAPPDATA\\Programs\\${c.name}"'
	lines << 'RequestExecutionLevel user'
	if c.ico != '' {
		lines << 'Icon "${base_name(c.ico)}"'
	}
	lines << '!insertmacro MUI_PAGE_DIRECTORY'
	lines << '!insertmacro MUI_PAGE_INSTFILES'
	lines << '!insertmacro MUI_UNPAGE_CONFIRM'
	lines << '!insertmacro MUI_UNPAGE_INSTFILES'
	lines << '!insertmacro MUI_LANGUAGE "English"'
	lines << 'Section "Install"'
	lines << '  SetOutPath "\$INSTDIR"'
	lines << '  File "${exe}"'
	if c.webview2_loader != '' {
		lines << '  File "WebView2Loader.dll"'
	}
	if c.webview2_bootstrapper != '' {
		boot := base_name(c.webview2_bootstrapper)
		lines << '  File "${boot}"'
		lines << '  ExecWait \'"\$INSTDIR\\${boot}" /silent /install\''
	}
	if c.emit_dpi_manifest {
		lines << '  File "${exe}.manifest"'
	}
	if c.effective_resources().len > 0 || c.resources_dir != '' {
		lines << '  SetOutPath "\$INSTDIR\\resources"'
		lines << '  File /r "resources\\*.*"'
		lines << '  SetOutPath "\$INSTDIR"'
	}
	lines << '  WriteUninstaller "\$INSTDIR\\Uninstall.exe"'
	lines << '  CreateShortcut "\$SMPROGRAMS\\${c.name}.lnk" "\$INSTDIR\\${exe}"'
	for scheme in c.url_schemes {
		key := 'Software\\Classes\\${scheme}'
		lines << '  WriteRegStr HKCU "${key}" "" "URL:${c.name}"'
		lines << '  WriteRegStr HKCU "${key}" "URL Protocol" ""'
		lines << '  WriteRegStr HKCU "${key}\\shell\\open\\command" "" \'"\$INSTDIR\\${exe}" "%1"\''
	}
	lines << 'SectionEnd'
	lines << 'Section "Uninstall"'
	lines << '  Delete "\$SMPROGRAMS\\${c.name}.lnk"'
	lines << '  Delete "\$INSTDIR\\${exe}"'
	if c.webview2_loader != '' {
		lines << '  Delete "\$INSTDIR\\WebView2Loader.dll"'
	}
	if c.effective_resources().len > 0 || c.resources_dir != '' {
		lines << '  RMDir /r "\$INSTDIR\\resources"'
	}
	for scheme in c.url_schemes {
		lines << '  DeleteRegKey HKCU "Software\\Classes\\${scheme}"'
	}
	lines << '  Delete "\$INSTDIR\\Uninstall.exe"'
	lines << '  RMDir "\$INSTDIR"'
	lines << 'SectionEnd'
	return lines.join('\n') + '\n'
}

// windows_wix_manifest renders a WiX `.wxs` installer XML definition.
pub fn (c PackageConfig) windows_wix_manifest(upgrade_code string) !string {
	return c.windows_wix_manifest_for_files(upgrade_code, []string{})
}

// windows_wix_manifest_for_files renders a WiX `.wxs` installer XML definition
// including staged resource relative file paths (under `resources/...`).
pub fn (c PackageConfig) windows_wix_manifest_for_files(upgrade_code string, resource_rel_files []string) !string {
	c.validate()!
	if upgrade_code.trim_space() == '' {
		return error('bundler.windows: WiX upgrade_code must not be empty')
	}
	exe := windows_exe_name(c.binary)
	win_ver := numeric_win_version(c.version)
	pub_str := if c.maintainer.trim_space() != '' {
		c.maintainer.trim_space()
	} else {
		'Vulpi Developer'
	}
	mut lines := []string{}
	lines << '<?xml version="1.0" encoding="UTF-8"?>'
	lines << '<Wix xmlns="http://schemas.microsoft.com/wix/2006/wi">'
	lines << '  <Product Id="*" Name="${xml_escape(c.name)}" Language="1033" Version="${xml_escape(win_ver)}" Manufacturer="${xml_escape(pub_str)}" UpgradeCode="${xml_escape(upgrade_code)}">'
	lines << '    <Package InstallerVersion="500" Compressed="yes" InstallScope="perUser"/>'
	lines << '    <MajorUpgrade DowngradeErrorMessage="A newer version of ${xml_escape(c.name)} is already installed."/>'
	lines << '    <MediaTemplate EmbedCab="yes"/>'
	lines << '    <Directory Id="TARGETDIR" Name="SourceDir">'
	lines << '      <Directory Id="LocalAppDataFolder">'
	lines << '        <Directory Id="INSTALLFOLDER" Name="${xml_escape(c.name)}">'
	lines << '          <Component Id="MainExecutable" Guid="*">'
	lines << '            <File Id="AppExe" Source="${xml_escape(exe)}" KeyPath="yes"/>'
	if c.webview2_loader != '' {
		lines << '            <File Id="WebView2LoaderDll" Source="WebView2Loader.dll"/>'
	}
	for scheme in c.url_schemes {
		lines << '            <RegistryKey Root="HKCU" Key="Software\\Classes\\${xml_escape(scheme)}">'
		lines << '              <RegistryValue Type="string" Value="URL:${xml_escape(c.name)}"/>'
		lines << '              <RegistryValue Name="URL Protocol" Type="string" Value=""/>'
		lines << '              <RegistryKey Key="shell\\open\\command">'
		lines << '                <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]${xml_escape(exe)}&quot; &quot;%1&quot;"/>'
		lines << '              </RegistryKey>'
		lines << '            </RegistryKey>'
	}
	lines << '          </Component>'
	mut res_comp_ids := []string{}
	if resource_rel_files.len > 0 {
		lines << '          <Directory Id="RESOURCESDIR" Name="resources">'
		for idx, rel in resource_rel_files {
			cid := 'ResComp_${idx}'
			fid := 'ResFile_${idx}'
			res_comp_ids << cid
			lines << '            <Component Id="${cid}" Guid="*">'
			lines << '              <File Id="${fid}" Source="${xml_escape(rel.replace('/', '\\'))}" KeyPath="yes"/>'
			lines << '            </Component>'
		}
		lines << '          </Directory>'
	} else if c.effective_resources().len > 0 || c.resources_dir != '' {
		lines << '          <Directory Id="RESOURCESDIR" Name="resources"/>'
	}
	lines << '        </Directory>'
	lines << '      </Directory>'
	lines << '    </Directory>'
	lines << '    <Feature Id="ProductFeature" Title="${xml_escape(c.name)}" Level="1">'
	lines << '      <ComponentRef Id="MainExecutable"/>'
	for cid in res_comp_ids {
		lines << '      <ComponentRef Id="${cid}"/>'
	}
	lines << '    </Feature>'
	lines << '  </Product>'
	lines << '</Wix>'
	return lines.join('\n') + '\n'
}

// build_windows_nsis stages the Windows bundle, generates `installer.nsi`, and
// runs `makensis` when available.
pub fn (c PackageConfig) build_windows_nsis(source_dir string, out_dir string) !string {
	c.validate()!
	makensis := os.find_abs_path_of_executable('makensis') or {
		return WindowsBuildError{
			message: 'makensis not found on PATH; cannot build NSIS installer'
		}
	}
	stage_dir := os.join_path(out_dir, 'nsis-stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	c.materialize_windows_bundle(source_dir, stage_dir)!
	out_exe := os.join_path(os.abs_path(out_dir), c.windows_nsis_file_name()!)
	nsi_path := os.join_path(stage_dir, 'installer.nsi')
	os.write_file(nsi_path, c.windows_nsis_script(out_exe)!)!
	res := os.exec([makensis, nsi_path])
	if res.exit_code != 0 {
		return WindowsBuildError{
			message: 'makensis failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
	if !os.is_file(out_exe) || os.file_size(out_exe) == 0 {
		return WindowsBuildError{
			message: 'makensis reported success but produced no installer at ${out_exe}'
		}
	}
	return out_exe
}

// build_windows_msi stages the Windows bundle, generates `installer.wxs`, and
// runs `wix build` (WiX v4+) or `candle`/`light` (WiX v3) when available.
pub fn (c PackageConfig) build_windows_msi(source_dir string, out_dir string, upgrade_code string) !string {
	c.validate()!
	stage_dir := os.join_path(out_dir, 'msi-stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	written := c.materialize_windows_bundle(source_dir, stage_dir)!
	res_files := written.filter(it.starts_with('resources/'))
	wxs_text := c.windows_wix_manifest_for_files(upgrade_code, res_files)!
	wxs_path := os.join_path(stage_dir, 'installer.wxs')
	os.write_file(wxs_path, wxs_text)!
	msi_path := os.join_path(os.abs_path(out_dir), c.windows_msi_file_name()!)
	if wix_bin := os.find_abs_path_of_executable('wix') {
		res := os.exec([wix_bin, 'build', '-o', msi_path, wxs_path])
		if res.exit_code != 0 {
			return WindowsBuildError{
				message: 'wix build failed (exit ${res.exit_code}): ${res.output.trim_space()}'
			}
		}
		return msi_path
	}
	candle := os.find_abs_path_of_executable('candle') or {
		return WindowsBuildError{
			message: 'neither wix nor candle/light found on PATH; cannot build .msi'
		}
	}
	light := os.find_abs_path_of_executable('light') or {
		return WindowsBuildError{
			message: 'light not found on PATH; cannot link .msi'
		}
	}
	wixobj := os.join_path(stage_dir, 'installer.wixobj')
	r1 := os.exec([candle, '-out', wixobj, wxs_path])
	if r1.exit_code != 0 {
		return WindowsBuildError{
			message: 'candle failed (exit ${r1.exit_code}): ${r1.output.trim_space()}'
		}
	}
	r2 := os.exec([light, '-out', msi_path, wixobj])
	if r2.exit_code != 0 {
		return WindowsBuildError{
			message: 'light failed (exit ${r2.exit_code}): ${r2.output.trim_space()}'
		}
	}
	return msi_path
}

// sign_windows_artifact signs `artifact_path` using `signtool.exe` when
// available on Windows.
pub fn sign_windows_artifact(artifact_path string, cert_thumbprint string, timestamp_url string) ! {
	$if !windows {
		return WindowsBuildError{
			message: 'signtool requires Windows'
		}
	}
	if cert_thumbprint.trim_space() == '' {
		return WindowsBuildError{
			message: 'signtool cert_thumbprint must not be empty'
		}
	}
	tool := os.find_abs_path_of_executable('signtool') or {
		return WindowsBuildError{
			message: 'signtool not found on PATH'
		}
	}
	ts := if timestamp_url.trim_space() != '' {
		timestamp_url
	} else {
		'http://timestamp.digicert.com'
	}
	res := os.exec([tool, 'sign', '/sha1', cert_thumbprint, '/fd', 'SHA256', '/tr', ts, '/td',
		'SHA256', artifact_path])
	if res.exit_code != 0 {
		return WindowsBuildError{
			message: 'signtool failed (exit ${res.exit_code}): ${res.output.trim_space()}'
		}
	}
}

// numeric_win_version extracts a 4-part `MAJOR.MINOR.PATCH.0` string for Win32/WiX.
fn numeric_win_version(version string) string {
	core := parse_core(version) or { return '0.1.0.0' }
	return '${core[0]}.${core[1]}.${core[2]}.0'
}
