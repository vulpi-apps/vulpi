// Windows packaging builders for vulpi.bundler: PerMonitorV2 DPI-aware
// Win32 manifest, staged-file-driven NSIS (`.nsi` + `makensis`) with full
// Uninstall registry data, WiX v3 and v4+ MSI (`.wxs` + `wix`/`candle`/`light`)
// with deterministic per-app UpgradeCode and Start menu shortcuts, and
// Authenticode code signing (`signtool` or custom `windows.sign_command`).
module bundler

import crypto.sha256
import encoding.hex
import os

// WixSchemaVersion selects the WiX XML namespace and element schema.
pub enum WixSchemaVersion {
	v3
	v4
}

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

// derive_wix_upgrade_code derives a deterministic RFC 4122 UUID (version 5 layout)
// from `bundle_id` so every distinct Vulpi application gets its own stable MSI
// UpgradeCode and can be installed side by side without uninstalling other apps.
pub fn derive_wix_upgrade_code(bundle_id string) string {
	input := 'vulpi.msi.upgrade_code:' + bundle_id.trim_space().to_lower()
	digest := sha256.sum(input.bytes())
	mut b := digest[..16].clone()
	b[6] = (b[6] & 0x0f) | 0x50 // version 5
	b[8] = (b[8] & 0x3f) | 0x80 // RFC 4122 variant
	h := hex.encode(b).to_upper()
	return '${h[0..8]}-${h[8..12]}-${h[12..16]}-${h[16..20]}-${h[20..32]}'
}

// effective_wix_upgrade_code returns `explicit_upgrade_code` when provided, or
// deterministically derives one from `c.effective_bundle_id()`.
pub fn (c PackageConfig) effective_wix_upgrade_code(explicit_upgrade_code string) string {
	if explicit_upgrade_code.trim_space() != '' {
		return explicit_upgrade_code.trim_space()
	}
	return derive_wix_upgrade_code(c.effective_bundle_id())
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

// merge_windows_staged_files combines `c.windows_bundle_plan()` with any extra
// materialized relative file paths (such as `resources/...`), deduplicating in order.
fn (c PackageConfig) merge_windows_staged_files(extra_rel_files []string) ![]string {
	plan := c.windows_bundle_plan()!
	mut seen := map[string]bool{}
	mut out := []string{}
	for rel in plan {
		norm := rel.replace('\\', '/')
		if norm != '' && norm !in seen {
			seen[norm] = true
			out << norm
		}
	}
	for rel in extra_rel_files {
		norm := rel.replace('\\', '/')
		if norm != '' && norm !in seen {
			seen[norm] = true
			out << norm
		}
	}
	return out
}

// windows_nsis_script renders an NSIS `.nsi` script packaging the planned
// Windows bundle (including external_bins, icon, DPI manifest, bootstrapper,
// resources, and Add/Remove Programs uninstall registry entries) into `out_installer`.
pub fn (c PackageConfig) windows_nsis_script(out_installer string) !string {
	return c.windows_nsis_script_for_files(out_installer, []string{})
}

// windows_nsis_script_for_files renders an NSIS `.nsi` script generated directly
// from the materialized staged file list so install and uninstall sections match
// every staged file with zero leftovers.
pub fn (c PackageConfig) windows_nsis_script_for_files(out_installer string, staged_rel_files []string) !string {
	c.validate()!
	all_files := c.merge_windows_staged_files(staged_rel_files)!
	exe := windows_exe_name(c.binary)
	id := c.effective_bundle_id()
	disp_name := if c.display_name.trim_space() != '' {
		c.display_name.trim_space()
	} else {
		c.name
	}
	pub_str := if c.maintainer.trim_space() != '' {
		c.maintainer.trim_space()
	} else {
		'Vulpi Developer'
	}
	boot := if c.webview2_bootstrapper != '' { base_name(c.webview2_bootstrapper) } else { '' }
	ico_base := if c.ico != '' { base_name(c.ico) } else { '' }
	uninstall_reg_key := 'Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\${id}'

	mut root_files := []string{}
	mut has_resources := c.effective_resources().len > 0 || c.resources_dir != ''
	for rel in all_files {
		if rel.starts_with('resources/') {
			has_resources = true
			continue
		}
		root_files << rel
	}

	mut lines := []string{}
	lines << '!include "MUI2.nsh"'
	lines << 'Name "${disp_name} ${c.version}"'
	lines << 'OutFile "${out_installer}"'
	lines << 'InstallDir "\$LOCALAPPDATA\\Programs\\${c.name}"'
	lines << 'RequestExecutionLevel user'
	if ico_base != '' {
		lines << 'Icon "${ico_base}"'
		lines << 'UninstallIcon "${ico_base}"'
	}
	lines << '!insertmacro MUI_PAGE_DIRECTORY'
	lines << '!insertmacro MUI_PAGE_INSTFILES'
	lines << '!insertmacro MUI_UNPAGE_CONFIRM'
	lines << '!insertmacro MUI_UNPAGE_INSTFILES'
	lines << '!insertmacro MUI_LANGUAGE "English"'
	lines << 'Section "Install"'
	lines << '  SetOutPath "\$INSTDIR"'
	for rel in root_files {
		win_rel := rel.replace('/', '\\')
		lines << '  File "${win_rel}"'
	}
	if boot != '' {
		lines << '  ExecWait \'"\$INSTDIR\\${boot}" /silent /install\''
	}
	if has_resources {
		lines << '  SetOutPath "\$INSTDIR\\resources"'
		lines << '  File /r "resources\\*.*"'
		lines << '  SetOutPath "\$INSTDIR"'
	}
	lines << '  WriteUninstaller "\$INSTDIR\\Uninstall.exe"'
	if ico_base != '' {
		lines << '  CreateShortcut "\$SMPROGRAMS\\${c.name}.lnk" "\$INSTDIR\\${exe}" "" "\$INSTDIR\\${ico_base}"'
	} else {
		lines << '  CreateShortcut "\$SMPROGRAMS\\${c.name}.lnk" "\$INSTDIR\\${exe}"'
	}
	lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "DisplayName" "${disp_name}"'
	lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "DisplayVersion" "${c.version}"'
	lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "Publisher" "${pub_str}"'
	lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "InstallLocation" "\$INSTDIR"'
	lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "UninstallString" \'"\$INSTDIR\\Uninstall.exe"\''
	lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "QuietUninstallString" \'"\$INSTDIR\\Uninstall.exe" /S\''
	if ico_base != '' {
		lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "DisplayIcon" "\$INSTDIR\\${ico_base}"'
	} else {
		lines << '  WriteRegStr HKCU "${uninstall_reg_key}" "DisplayIcon" "\$INSTDIR\\${exe}"'
	}
	lines << '  WriteRegDWORD HKCU "${uninstall_reg_key}" "NoModify" 1'
	lines << '  WriteRegDWORD HKCU "${uninstall_reg_key}" "NoRepair" 1'
	for scheme in c.url_schemes {
		key := 'Software\\Classes\\${scheme}'
		lines << '  WriteRegStr HKCU "${key}" "" "URL:${c.name}"'
		lines << '  WriteRegStr HKCU "${key}" "URL Protocol" ""'
		lines << '  WriteRegStr HKCU "${key}\\shell\\open\\command" "" \'"\$INSTDIR\\${exe}" "%1"\''
	}
	lines << 'SectionEnd'
	lines << 'Section "Uninstall"'
	lines << '  Delete "\$SMPROGRAMS\\${c.name}.lnk"'
	for rel in root_files {
		win_rel := rel.replace('/', '\\')
		lines << '  Delete "\$INSTDIR\\${win_rel}"'
	}
	if has_resources {
		lines << '  RMDir /r "\$INSTDIR\\resources"'
	}
	for scheme in c.url_schemes {
		lines << '  DeleteRegKey HKCU "Software\\Classes\\${scheme}"'
	}
	lines << '  DeleteRegKey HKCU "${uninstall_reg_key}"'
	lines << '  Delete "\$INSTDIR\\Uninstall.exe"'
	lines << '  RMDir "\$INSTDIR"'
	lines << 'SectionEnd'
	return lines.join('\n') + '\n'
}

// windows_wix_manifest renders a WiX v3 `.wxs` installer XML definition.
pub fn (c PackageConfig) windows_wix_manifest(upgrade_code string) !string {
	return c.windows_wix_manifest_for_files(upgrade_code, []string{})
}

// windows_wix_manifest_for_files renders a WiX v3 `.wxs` installer XML definition
// covering all staged Windows bundle files (executable, sidecars, WebView2 loader
// and bootstrapper, icon, DPI manifest, resources) plus a Start menu shortcut.
pub fn (c PackageConfig) windows_wix_manifest_for_files(upgrade_code string, resource_rel_files []string) !string {
	return c.render_wix_manifest(upgrade_code, resource_rel_files, .v3)
}

// windows_wix_manifest_v4_for_files renders a WiX v4+ `.wxs` installer XML
// definition (`http://wixtoolset.org/schemas/v4/wxs`) for `wix build`.
pub fn (c PackageConfig) windows_wix_manifest_v4_for_files(upgrade_code string, staged_rel_files []string) !string {
	return c.render_wix_manifest(upgrade_code, staged_rel_files, .v4)
}

struct WixDirNode {
	id   string
	name string
mut:
	files    []string
	children map[string]&WixDirNode
}

struct WixCounter {
mut:
	n int
}

fn wix_insert_resource_file(mut root WixDirNode, rel string, mut counter WixCounter) {
	trimmed := rel.trim_left('/')
	rest := if trimmed.starts_with('resources/') {
		trimmed['resources/'.len..]
	} else {
		trimmed
	}
	parts := rest.split('/')
	mut cur := unsafe { &root }
	for i in 0 .. parts.len - 1 {
		seg := parts[i]
		if seg == '' {
			continue
		}
		if seg !in cur.children {
			counter.n++
			cur.children[seg] = &WixDirNode{
				id:   'RESDIR_${counter.n}'
				name: seg
			}
		}
		cur = cur.children[seg] or { break }
	}
	cur.files << rel
}

fn emit_wix_dir_node(node &WixDirNode, indent string, mut lines []string, mut comp_ids []string, mut counter WixCounter) {
	lines << '${indent}<Directory Id="${node.id}" Name="${xml_escape(node.name)}">'
	for rel in node.files {
		cid := 'ResComp_${counter.n}'
		fid := 'ResFile_${counter.n}'
		counter.n++
		comp_ids << cid
		lines << '${indent}  <Component Id="${cid}" Guid="*">'
		lines << '${indent}    <File Id="${fid}" Source="${xml_escape(rel.replace('/', '\\'))}" KeyPath="yes"/>'
		lines << '${indent}  </Component>'
	}
	mut child_keys := node.children.keys()
	child_keys.sort()
	for ck in child_keys {
		if child := node.children[ck] {
			emit_wix_dir_node(child, indent + '  ', mut lines, mut comp_ids, mut counter)
		}
	}
	lines << '${indent}</Directory>'
}

fn (c PackageConfig) render_wix_manifest(upgrade_code string, extra_rel_files []string, schema_ver WixSchemaVersion) !string {
	c.validate()!
	eff_upgrade := if upgrade_code.trim_space() != '' {
		upgrade_code.trim_space()
	} else {
		return error('bundler.windows: WiX upgrade_code must not be empty')
	}
	all_files := c.merge_windows_staged_files(extra_rel_files)!
	exe := windows_exe_name(c.binary)
	id := c.effective_bundle_id()
	disp_name := if c.display_name.trim_space() != '' {
		c.display_name.trim_space()
	} else {
		c.name
	}
	win_ver := numeric_win_version(c.version)
	pub_str := if c.maintainer.trim_space() != '' {
		c.maintainer.trim_space()
	} else {
		'Vulpi Developer'
	}
	boot := if c.webview2_bootstrapper != '' { base_name(c.webview2_bootstrapper) } else { '' }
	ico_base := if c.ico != '' { base_name(c.ico) } else { '' }

	mut extra_root_files := []string{}
	mut resource_files := []string{}
	for rel in all_files {
		if rel == exe {
			continue
		}
		if rel.starts_with('resources/') {
			resource_files << rel
		} else {
			extra_root_files << rel
		}
	}

	mut comp_ids := ['MainExecutable']
	mut lines := []string{}
	lines << '<?xml version="1.0" encoding="UTF-8"?>'
	if schema_ver == .v4 {
		lines << '<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs">'
		lines << '  <Package Name="${xml_escape(disp_name)}" Language="1033" Version="${xml_escape(win_ver)}" Manufacturer="${xml_escape(pub_str)}" UpgradeCode="${xml_escape(eff_upgrade)}" InstallerVersion="500" Compressed="yes" Scope="perUser">'
	} else {
		lines << '<Wix xmlns="http://schemas.microsoft.com/wix/2006/wi">'
		lines << '  <Product Id="*" Name="${xml_escape(disp_name)}" Language="1033" Version="${xml_escape(win_ver)}" Manufacturer="${xml_escape(pub_str)}" UpgradeCode="${xml_escape(eff_upgrade)}">'
		lines << '    <Package InstallerVersion="500" Compressed="yes" InstallScope="perUser"/>'
	}
	lines << '    <MajorUpgrade DowngradeErrorMessage="A newer version of ${xml_escape(disp_name)} is already installed."/>'
	lines << '    <MediaTemplate EmbedCab="yes"/>'
	if ico_base != '' {
		lines << '    <Icon Id="AppIcon" SourceFile="${xml_escape(ico_base)}"/>'
		lines << '    <Property Id="ARPPRODUCTICON" Value="AppIcon"/>'
	}

	if schema_ver == .v4 {
		lines << '    <StandardDirectory Id="LocalAppDataFolder">'
		lines << '      <Directory Id="INSTALLFOLDER" Name="${xml_escape(c.name)}">'
	} else {
		lines << '    <Directory Id="TARGETDIR" Name="SourceDir">'
		lines << '      <Directory Id="LocalAppDataFolder">'
		lines << '        <Directory Id="INSTALLFOLDER" Name="${xml_escape(c.name)}">'
	}
	inner_indent := if schema_ver == .v4 { '        ' } else { '          ' }
	lines << '${inner_indent}<Component Id="MainExecutable" Guid="*">'
	lines << '${inner_indent}  <File Id="AppExe" Source="${xml_escape(exe)}" KeyPath="yes"/>'
	for scheme in c.url_schemes {
		lines << '${inner_indent}  <RegistryKey Root="HKCU" Key="Software\\Classes\\${xml_escape(scheme)}">'
		lines << '${inner_indent}    <RegistryValue Type="string" Value="URL:${xml_escape(c.name)}"/>'
		lines << '${inner_indent}    <RegistryValue Name="URL Protocol" Type="string" Value=""/>'
		lines << '${inner_indent}    <RegistryKey Key="shell\\open\\command">'
		lines << '${inner_indent}      <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]${xml_escape(exe)}&quot; &quot;%1&quot;"/>'
		lines << '${inner_indent}    </RegistryKey>'
		lines << '${inner_indent}  </RegistryKey>'
	}
	lines << '${inner_indent}</Component>'

	mut has_boot_file := false
	for idx, rel in extra_root_files {
		cid := 'StagedComp_${idx}'
		fid := if boot != '' && rel == boot {
			has_boot_file = true
			'WebView2Bootstrapper'
		} else if rel == 'WebView2Loader.dll' {
			'WebView2LoaderDll'
		} else {
			'StagedFile_${idx}'
		}
		comp_ids << cid
		lines << '${inner_indent}<Component Id="${cid}" Guid="*">'
		lines << '${inner_indent}  <File Id="${fid}" Source="${xml_escape(rel.replace('/', '\\'))}" KeyPath="yes"/>'
		lines << '${inner_indent}</Component>'
	}

	if resource_files.len > 0 {
		mut res_tree := WixDirNode{
			id:   'RESOURCESDIR'
			name: 'resources'
		}
		mut dir_counter := WixCounter{}
		for rel in resource_files {
			wix_insert_resource_file(mut res_tree, rel, mut dir_counter)
		}
		mut file_counter := WixCounter{}
		emit_wix_dir_node(&res_tree, inner_indent, mut lines, mut comp_ids, mut file_counter)
	} else if c.effective_resources().len > 0 || c.resources_dir != '' {
		lines << '${inner_indent}<Directory Id="RESOURCESDIR" Name="resources"/>'
	}

	if schema_ver == .v4 {
		lines << '      </Directory>'
		lines << '    </StandardDirectory>'
		lines << '    <StandardDirectory Id="ProgramMenuFolder">'
		lines << '      <Directory Id="AppProgramMenuDir" Name="${xml_escape(disp_name)}">'
		lines << '        <Component Id="ApplicationShortcut" Guid="*">'
		if ico_base != '' {
			lines << '          <Shortcut Id="AppStartMenuShortcut" Name="${xml_escape(disp_name)}" Target="[INSTALLFOLDER]${xml_escape(exe)}" WorkingDirectory="INSTALLFOLDER" Icon="AppIcon"/>'
		} else {
			lines << '          <Shortcut Id="AppStartMenuShortcut" Name="${xml_escape(disp_name)}" Target="[INSTALLFOLDER]${xml_escape(exe)}" WorkingDirectory="INSTALLFOLDER"/>'
		}
		lines << '          <RemoveFolder Id="RemoveAppProgramMenuDir" On="uninstall"/>'
		lines << '          <RegistryValue Root="HKCU" Key="Software\\${xml_escape(id)}" Name="installed" Type="integer" Value="1" KeyPath="yes"/>'
		lines << '        </Component>'
		lines << '      </Directory>'
		lines << '    </StandardDirectory>'
	} else {
		lines << '        </Directory>'
		lines << '      </Directory>'
		lines << '      <Directory Id="ProgramMenuFolder">'
		lines << '        <Directory Id="AppProgramMenuDir" Name="${xml_escape(disp_name)}">'
		lines << '          <Component Id="ApplicationShortcut" Guid="*">'
		if ico_base != '' {
			lines << '            <Shortcut Id="AppStartMenuShortcut" Name="${xml_escape(disp_name)}" Target="[INSTALLFOLDER]${xml_escape(exe)}" WorkingDirectory="INSTALLFOLDER" Icon="AppIcon"/>'
		} else {
			lines << '            <Shortcut Id="AppStartMenuShortcut" Name="${xml_escape(disp_name)}" Target="[INSTALLFOLDER]${xml_escape(exe)}" WorkingDirectory="INSTALLFOLDER"/>'
		}
		lines << '            <RemoveFolder Id="RemoveAppProgramMenuDir" On="uninstall"/>'
		lines << '            <RegistryValue Root="HKCU" Key="Software\\${xml_escape(id)}" Name="installed" Type="integer" Value="1" KeyPath="yes"/>'
		lines << '          </Component>'
		lines << '        </Directory>'
		lines << '      </Directory>'
		lines << '    </Directory>'
	}
	comp_ids << 'ApplicationShortcut'

	if has_boot_file {
		if schema_ver == .v4 {
			lines << '    <CustomAction Id="InstallWebView2" FileRef="WebView2Bootstrapper" ExeCommand="/silent /install" Execute="deferred" Impersonate="yes" Return="ignore"/>'
			lines << '    <InstallExecuteSequence>'
			lines << '      <Custom Action="InstallWebView2" Before="InstallFinalize" Condition="NOT Installed"/>'
			lines << '    </InstallExecuteSequence>'
		} else {
			lines << '    <CustomAction Id="InstallWebView2" FileKey="WebView2Bootstrapper" ExeCommand="/silent /install" Execute="deferred" Impersonate="yes" Return="ignore"/>'
			lines << '    <InstallExecuteSequence>'
			lines << '      <Custom Action="InstallWebView2" Before="InstallFinalize">NOT Installed</Custom>'
			lines << '    </InstallExecuteSequence>'
		}
	}

	lines << '    <Feature Id="ProductFeature" Title="${xml_escape(disp_name)}" Level="1">'
	for cid in comp_ids {
		lines << '      <ComponentRef Id="${cid}"/>'
	}
	lines << '    </Feature>'
	if schema_ver == .v4 {
		lines << '  </Package>'
	} else {
		lines << '  </Product>'
	}
	lines << '</Wix>'
	return lines.join('\n') + '\n'
}

// build_windows_nsis stages the Windows bundle, signs inner binaries when
// configured, generates `installer.nsi`, runs `makensis`, and signs the output setup.exe.
pub fn (c PackageConfig) build_windows_nsis(source_dir string, out_dir string) !string {
	return c.build_windows_nsis_with_options(source_dir, out_dir, false)
}

// build_windows_nsis_with_options is `build_windows_nsis` with explicit `no_sign` control.
pub fn (c PackageConfig) build_windows_nsis_with_options(source_dir string, out_dir string, no_sign bool) !string {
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
	written := c.materialize_windows_bundle(source_dir, stage_dir)!
	c.sign_windows_bundle_dir(stage_dir, written, no_sign)!
	out_exe := os.join_path(os.abs_path(out_dir), c.windows_nsis_file_name()!)
	nsi_path := os.join_path(stage_dir, 'installer.nsi')
	os.write_file(nsi_path, c.windows_nsis_script_for_files(out_exe, written)!)!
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
	c.sign_windows_file(out_exe, no_sign)!
	return out_exe
}

// build_windows_msi stages the Windows bundle, signs inner binaries when
// configured, generates matching WiX v4+ or v3 `installer.wxs`, builds the `.msi`,
// and signs the resulting `.msi`.
pub fn (c PackageConfig) build_windows_msi(source_dir string, out_dir string, upgrade_code string) !string {
	return c.build_windows_msi_with_options(source_dir, out_dir, upgrade_code, false)
}

// build_windows_msi_with_options is `build_windows_msi` with explicit `no_sign` control.
pub fn (c PackageConfig) build_windows_msi_with_options(source_dir string, out_dir string, upgrade_code string, no_sign bool) !string {
	c.validate()!
	eff_upgrade := c.effective_wix_upgrade_code(upgrade_code)
	stage_dir := os.join_path(out_dir, 'msi-stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	written := c.materialize_windows_bundle(source_dir, stage_dir)!
	c.sign_windows_bundle_dir(stage_dir, written, no_sign)!
	wxs_path := os.join_path(stage_dir, 'installer.wxs')
	msi_path := os.join_path(os.abs_path(out_dir), c.windows_msi_file_name()!)
	if wix_bin := os.find_abs_path_of_executable('wix') {
		wxs_text := c.windows_wix_manifest_v4_for_files(eff_upgrade, written)!
		os.write_file(wxs_path, wxs_text)!
		res := os.exec([wix_bin, 'build', '-o', msi_path, wxs_path])
		if res.exit_code != 0 {
			return WindowsBuildError{
				message: 'wix build failed (exit ${res.exit_code}): ${res.output.trim_space()}'
			}
		}
		c.sign_windows_file(msi_path, no_sign)!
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
	wxs_text := c.windows_wix_manifest_for_files(eff_upgrade, written)!
	os.write_file(wxs_path, wxs_text)!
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
	c.sign_windows_file(msi_path, no_sign)!
	return msi_path
}

// windows_signing_configured reports whether Authenticode signing is configured
// via `windows_sign.sign_command`, `windows_sign.certificate_thumbprint`, or `codesign_identity`.
pub fn (c PackageConfig) windows_signing_configured() bool {
	return c.windows_sign.sign_command.trim_space() != ''
		|| c.windows_sign.certificate_thumbprint.trim_space() != ''
		|| c.codesign_identity.trim_space() != ''
}

// build_windows_sign_command_args splits a custom `sign_command` template into
// an argv array (respecting single/double quotes) and replaces `{file}` or `%1`
// placeholders with `artifact_path` (appending `artifact_path` if neither placeholder
// appears). Never invokes a shell.
pub fn build_windows_sign_command_args(template string, artifact_path string) ![]string {
	trimmed := template.trim_space()
	if trimmed == '' {
		return WindowsBuildError{
			message: 'windows.sign_command must not be empty'
		}
	}
	mut tokens := []string{}
	mut cur := ''
	mut in_single := false
	mut in_double := false
	mut has_tok := false
	for ch in trimmed.bytes() {
		if ch == `'` && !in_double {
			in_single = !in_single
			has_tok = true
			continue
		}
		if ch == `"` && !in_single {
			in_double = !in_double
			has_tok = true
			continue
		}
		if !in_single && !in_double && (ch == ` ` || ch == `\t`) {
			if has_tok {
				tokens << cur
				cur = ''
				has_tok = false
			}
			continue
		}
		cur += ch.ascii_str()
		has_tok = true
	}
	if in_single || in_double {
		return WindowsBuildError{
			message: 'windows.sign_command has an unclosed quote'
		}
	}
	if has_tok {
		tokens << cur
	}
	if tokens.len == 0 {
		return WindowsBuildError{
			message: 'windows.sign_command parsed to empty argv'
		}
	}
	mut replaced := false
	mut out := []string{cap: tokens.len + 1}
	for tok in tokens {
		if tok.contains('{file}') || tok.contains('%1') {
			replaced = true
			out << tok.replace('{file}', artifact_path).replace('%1', artifact_path)
		} else {
			out << tok
		}
	}
	if !replaced {
		out << artifact_path
	}
	return out
}

// sign_windows_file signs `artifact_path` according to `c.windows_sign` and
// `c.codesign_identity`, honoring `no_sign`. Returns true when signing ran.
pub fn (c PackageConfig) sign_windows_file(artifact_path string, no_sign bool) !bool {
	if no_sign || !c.windows_signing_configured() {
		return false
	}
	if !os.is_file(artifact_path) {
		return WindowsBuildError{
			message: 'cannot sign missing Windows artifact "${artifact_path}"'
		}
	}
	if c.windows_sign.sign_command.trim_space() != '' {
		args := build_windows_sign_command_args(c.windows_sign.sign_command, artifact_path)!
		exe := if os.is_abs_path(args[0]) || args[0].contains('/') || args[0].contains('\\') {
			args[0]
		} else {
			os.find_abs_path_of_executable(args[0]) or {
				return WindowsBuildError{
					message: 'windows.sign_command executable "${args[0]}" not found on PATH'
				}
			}
		}
		mut argv := [exe]
		if args.len > 1 {
			argv << args[1..]
		}
		res := os.exec(argv)
		if res.exit_code != 0 {
			return WindowsBuildError{
				message: 'windows.sign_command failed for "${artifact_path}" (exit ${res.exit_code}): ${res.output.trim_space()}'
			}
		}
		return true
	}
	thumb := if c.windows_sign.certificate_thumbprint.trim_space() != '' {
		c.windows_sign.certificate_thumbprint.trim_space()
	} else {
		c.codesign_identity.trim_space()
	}
	sign_windows_artifact_with_options(artifact_path, thumb, c.windows_sign.digest_algorithm,
		c.windows_sign.timestamp_url, c.windows_sign.tsp)!
	return true
}

// sign_windows_bundle_dir signs the main application executable and all staged
// `external_bins` sidecars inside `stage_dir` before installer packing.
pub fn (c PackageConfig) sign_windows_bundle_dir(stage_dir string, staged_rel_files []string, no_sign bool) ![]string {
	if no_sign || !c.windows_signing_configured() {
		return []string{}
	}
	exe := windows_exe_name(c.binary)
	mut sign_targets := [exe]
	for eb in c.external_bins {
		name := canonical_external_bin_name(eb, 'windows')
		if name !in sign_targets {
			sign_targets << name
		}
	}
	mut signed := []string{}
	for rel in sign_targets {
		if staged_rel_files.len > 0 && rel !in staged_rel_files {
			continue
		}
		full := os.join_path(stage_dir, rel)
		if c.sign_windows_file(full, no_sign)! {
			signed << rel
		}
	}
	return signed
}

// build_signtool_args constructs the `signtool.exe sign` argv array.
pub fn build_signtool_args(tool string, artifact_path string, cert_thumbprint string, digest_algorithm string, timestamp_url string, tsp bool) []string {
	alg := if digest_algorithm.trim_space() != '' {
		digest_algorithm.trim_space().to_upper()
	} else {
		'SHA256'
	}
	ts := if timestamp_url.trim_space() != '' {
		timestamp_url.trim_space()
	} else {
		'http://timestamp.digicert.com'
	}
	mut args := [tool, 'sign', '/sha1', cert_thumbprint, '/fd', alg]
	if tsp {
		args << '/tr'
		args << ts
		args << '/td'
		args << alg
	} else {
		args << '/t'
		args << ts
	}
	args << artifact_path
	return args
}

// sign_windows_artifact signs `artifact_path` using `signtool.exe` with SHA256
// and RFC 3161 timestamping when available on Windows.
pub fn sign_windows_artifact(artifact_path string, cert_thumbprint string, timestamp_url string) ! {
	sign_windows_artifact_with_options(artifact_path, cert_thumbprint, 'SHA256', timestamp_url,
		true)!
}

// sign_windows_artifact_with_options signs `artifact_path` using `signtool.exe`
// with configurable digest algorithm, timestamp URL, and TSP mode.
pub fn sign_windows_artifact_with_options(artifact_path string, cert_thumbprint string, digest_algorithm string, timestamp_url string, tsp bool) ! {
	$if !windows {
		return WindowsBuildError{
			message: 'signtool requires Windows (configure bundle.windows.sign_command for cross-platform signing)'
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
	res := os.exec(build_signtool_args(tool, artifact_path, cert_thumbprint, digest_algorithm,
		timestamp_url, tsp))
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
