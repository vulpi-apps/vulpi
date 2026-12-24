// Windows installer customization structs (NSIS, WiX v3/v4) and WebView2
// runtime delivery mode configuration for vulpi.bundler.
module bundler

import os

// WebView2InstallModeConfig configures how the Windows installer or bundle
// delivers the Microsoft Edge WebView2 Runtime.
pub struct WebView2InstallModeConfig {
pub:
	// mode selects `skip`, `downloadBootstrapper`, `embedBootstrapper`,
	// `offlineInstaller`, or `fixedRuntime` (empty preserves legacy defaults).
	mode string
	// path specifies the relative path to the evergreen bootstrapper executable,
	// offline installer executable, or fixed-version runtime directory.
	path string
	// silent passes `/silent` to bootstrapper or offline installers (default true).
	silent bool = true
}

// WindowsNsisConfig customizes generated NSIS (`.nsi`) Windows installers.
pub struct WindowsNsisConfig {
pub:
	// install_mode selects `currentUser` (default), `perMachine`, or `both`.
	install_mode string
	// languages lists MUI2 installer languages (default `['English']`).
	languages []string
	// display_language_selector shows the MUI2 language picker dialog on startup.
	display_language_selector bool
	// license_file specifies a relative path to a license text/RTF file shown on a license page.
	license_file string
	// header_image specifies a relative path to a `.bmp` banner for the installer header.
	header_image string
	// sidebar_image specifies a relative path to a `.bmp` image for the welcome/finish sidebar.
	sidebar_image string
	// installer_icon specifies a relative path to a custom `.ico` for the installer executable.
	installer_icon string
	// uninstall_icon specifies a relative path to a custom `.ico` for the uninstaller.
	uninstall_icon string
	// installer_hooks specifies a relative path to an `.nsh` include file defining
	// optional `NSIS_HOOK_PREINSTALL`, `NSIS_HOOK_POSTINSTALL`,
	// `NSIS_HOOK_PREUNINSTALL`, or `NSIS_HOOK_POSTUNINSTALL` macros.
	installer_hooks string
	// template specifies a relative path to a custom `.nsi` template replacing
	// the default generated NSIS script.
	template string
	// compression selects `zlib`, `bzip2`, `lzma`, or `none`.
	compression string
	// start_menu_folder sets a custom Start Menu subfolder name for shortcuts.
	start_menu_folder string
	// allow_downgrades permits installing an older version over a newer version when true.
	allow_downgrades bool
}

// WindowsWixConfig customizes generated WiX v3/v4 (`.wxs`) MSI installers.
pub struct WindowsWixConfig {
pub:
	// install_mode selects `currentUser` (default), `perMachine`, or `both`.
	install_mode string
	// language sets the primary WiX culture/LCID (for example `en-US` or `1033`).
	language string
	// languages lists additional WiX cultures/LCIDs.
	languages []string
	// license_file specifies a relative path to an `.rtf` license file (`WixUILicenseRtf`).
	license_file string
	// banner_path specifies a relative path to a `.bmp` top banner (`WixUIBannerBmp`).
	banner_path string
	// dialog_image_path specifies a relative path to a `.bmp` dialog image (`WixUIDialogBmp`).
	dialog_image_path string
	// template specifies a relative path to a custom `.wxs` template replacing
	// the default generated WiX manifest.
	template string
	// fragment_paths lists additional relative `.wxs` fragment files compiled into the MSI.
	fragment_paths []string
	// component_group_refs lists extra `<ComponentGroupRef Id="..."/>` entries in `<Feature>`.
	component_group_refs []string
	// component_refs lists extra `<ComponentRef Id="..."/>` entries in `<Feature>`.
	component_refs []string
	// feature_group_refs lists extra `<FeatureGroupRef Id="..."/>` entries in `<Feature>`.
	feature_group_refs []string
	// start_menu_folder overrides the Start Menu folder name created by the MSI.
	start_menu_folder string
	// allow_downgrades permits installing an older version over a newer one when true.
	allow_downgrades bool
	// upgrade_code optionally sets the deterministic WiX MSI UpgradeCode GUID.
	upgrade_code string
}

// normalize_windows_install_mode normalizes `currentUser`, `perMachine`, or `both`.
pub fn normalize_windows_install_mode(raw string) !string {
	t := raw.trim_space()
	if t == '' {
		return 'currentUser'
	}
	return match t.to_lower() {
		'currentuser', 'current_user', 'peruser', 'per_user', 'user' { 'currentUser' }
		'permachine', 'per_machine', 'machine', 'allusers', 'all_users' { 'perMachine' }
		'both', 'peruserormachine', 'per_user_or_machine' { 'both' }
		else {
			error('bundler.windows: invalid install_mode "${raw}" (want currentUser, perMachine, or both)')
		}
	}
}

// normalize_webview2_install_mode normalizes a WebView2 runtime delivery mode.
pub fn normalize_webview2_install_mode(raw string) !string {
	t := raw.trim_space()
	if t == '' {
		return ''
	}
	return match t.to_lower() {
		'skip' { 'skip' }
		'downloadbootstrapper', 'download_bootstrapper' { 'downloadBootstrapper' }
		'embedbootstrapper', 'embed_bootstrapper' { 'embedBootstrapper' }
		'offlineinstaller', 'offline_installer' { 'offlineInstaller' }
		'fixedruntime', 'fixed_runtime' { 'fixedRuntime' }
		else {
			error('bundler.windows: invalid webview_install_mode "${raw}" (want skip, downloadBootstrapper, embedBootstrapper, offlineInstaller, or fixedRuntime)')
		}
	}
}

// wix_lcid_for_language maps a culture code or numeric LCID to a Windows LCID string.
pub fn wix_lcid_for_language(lang string) string {
	t := lang.trim_space()
	if t == '' {
		return '1033'
	}
	mut all_digits := true
	for ch in t {
		if ch < `0` || ch > `9` {
			all_digits = false
			break
		}
	}
	if all_digits {
		return t
	}
	return match t.to_lower() {
		'en-us', 'en', 'english' { '1033' }
		'en-gb' { '2057' }
		'es-es', 'es', 'spanish' { '3082' }
		'fr-fr', 'fr', 'french' { '1036' }
		'de-de', 'de', 'german' { '1031' }
		'it-it', 'it', 'italian' { '1040' }
		'pt-br', 'portuguesebr' { '1046' }
		'pt-pt', 'portuguese' { '2070' }
		'ja-jp', 'ja', 'japanese' { '1041' }
		'ko-kr', 'ko', 'korean' { '1042' }
		'zh-cn', 'simpchinese' { '2052' }
		'zh-tw', 'tradchinese' { '1028' }
		'nl-nl', 'nl', 'dutch' { '1043' }
		'pl-pl', 'pl', 'polish' { '1045' }
		'ru-ru', 'ru', 'russian' { '1049' }
		else { '1033' }
	}
}

// effective_webview2_mode resolves the effective WebView2 delivery mode,
// honoring legacy `webview2_bootstrapper` when `webview2_install_mode.mode` is unset.
pub fn (c PackageConfig) effective_webview2_mode() string {
	norm := normalize_webview2_install_mode(c.webview2_install_mode.mode) or { '' }
	if norm != '' {
		return norm
	}
	if c.webview2_bootstrapper != '' {
		return 'embedBootstrapper'
	}
	return ''
}

// effective_webview2_payload_path returns the relative path to the configured
// WebView2 bootstrapper, offline installer, or fixed runtime directory.
pub fn (c PackageConfig) effective_webview2_payload_path() string {
	if c.webview2_install_mode.path.trim_space() != '' {
		return c.webview2_install_mode.path.trim_space()
	}
	return c.webview2_bootstrapper.trim_space()
}

// validate_windows_installer_configs validates `windows_nsis`, `windows_wix`,
// and `webview2_install_mode`.
fn (c PackageConfig) validate_windows_installer_configs() ! {
	normalize_windows_install_mode(c.windows_nsis.install_mode)!
	normalize_windows_install_mode(c.windows_wix.install_mode)!
	wv_mode := normalize_webview2_install_mode(c.webview2_install_mode.mode)!
	if c.webview2_install_mode.path.trim_space() != '' {
		validate_relative_path('windows.webview_install_mode.path', c.webview2_install_mode.path)!
	}
	if wv_mode in ['offlineInstaller', 'fixedRuntime']
		&& c.webview2_install_mode.path.trim_space() == '' {
		return error('bundler.windows: webview_install_mode "${wv_mode}" requires a relative "path"')
	}
	if wv_mode == 'embedBootstrapper' && c.effective_webview2_payload_path() == '' {
		return error('bundler.windows: webview_install_mode "embedBootstrapper" requires "path" or "webview2_bootstrapper"')
	}
	if c.windows_nsis.compression.trim_space() != '' {
		comp := c.windows_nsis.compression.trim_space().to_lower()
		if comp !in ['zlib', 'bzip2', 'lzma', 'none'] {
			return error('bundler.windows: invalid nsis.compression "${c.windows_nsis.compression}" (want zlib, bzip2, lzma, or none)')
		}
	}
	for lang in c.windows_nsis.languages {
		if lang.trim_space() == '' || lang.contains('\n') || lang.contains('\r')
			|| lang.contains('"') {
			return error('bundler.windows: invalid nsis language "${lang}"')
		}
	}
	for label, rel in {
		'windows.nsis.license_file':     c.windows_nsis.license_file
		'windows.nsis.header_image':     c.windows_nsis.header_image
		'windows.nsis.sidebar_image':    c.windows_nsis.sidebar_image
		'windows.nsis.installer_icon':   c.windows_nsis.installer_icon
		'windows.nsis.uninstall_icon':   c.windows_nsis.uninstall_icon
		'windows.nsis.installer_hooks':  c.windows_nsis.installer_hooks
		'windows.nsis.template':         c.windows_nsis.template
		'windows.wix.license_file':      c.windows_wix.license_file
		'windows.wix.banner_path':       c.windows_wix.banner_path
		'windows.wix.dialog_image_path': c.windows_wix.dialog_image_path
		'windows.wix.template':          c.windows_wix.template
	} {
		if rel != '' {
			validate_relative_path(label, rel)!
		}
	}
	for fp in c.windows_wix.fragment_paths {
		validate_relative_path('windows.wix.fragment_paths', fp)!
	}
	for label, val in {
		'windows.nsis.start_menu_folder': c.windows_nsis.start_menu_folder
		'windows.wix.start_menu_folder':  c.windows_wix.start_menu_folder
		'windows.wix.language':           c.windows_wix.language
		'windows.wix.upgrade_code':       c.windows_wix.upgrade_code
	} {
		if val.contains('\n') || val.contains('\r') || val.contains('\0') || val.contains('"') {
			return error('bundler.windows: invalid ${label} "${val}"')
		}
	}
	for label, list in {
		'windows.wix.component_group_refs': c.windows_wix.component_group_refs
		'windows.wix.component_refs':       c.windows_wix.component_refs
		'windows.wix.feature_group_refs':   c.windows_wix.feature_group_refs
	} {
		for item in list {
			if item.trim_space() == '' || item.contains('\n') || item.contains('\r')
				|| item.contains('"') || item.contains('<') || item.contains('>') {
				return error('bundler.windows: invalid ${label} entry "${item}"')
			}
		}
	}
}

// render_windows_template substitutes standard `{{...}}` placeholders in a
// user-supplied NSIS or WiX installer template.
pub fn render_windows_template(template_text string, vars map[string]string) string {
	mut out := template_text
	mut keys := vars.keys()
	keys.sort()
	for k in keys {
		out = out.replace('{{${k}}}', vars[k])
	}
	return out
}

// stage_fixed_webview2_runtime copies a fixed-version WebView2 runtime
// directory tree into `<out_dir>/webview2-runtime` and emits a
// `webview2-runtime.path` marker beside the executable.
fn stage_fixed_webview2_runtime(source_dir string, rel_runtime_dir string, out_dir string) ![]string {
	written := copy_resources_tree(source_dir, rel_runtime_dir, os.join_path(out_dir,
		'webview2-runtime'), 'webview2-runtime')!
	marker_path := os.join_path(out_dir, 'webview2-runtime.path')
	os.write_file(marker_path, 'webview2-runtime\n')!
	mut all := written.clone()
	all << 'webview2-runtime.path'
	return all
}
