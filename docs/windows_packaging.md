# Windows Packaging, Installer Customization, WebView2 Modes, and ARM64

Vulpi supports both NSIS (`.exe`) and WiX v3/v4 (`.msi`) Windows installers
under `bundle.windows` in `vulpi.config.json`, as well as Windows `x86_64` and
`arm64` targets.

## NSIS Customization (`bundle.windows.nsis`)

```json
{
  "bundle": {
    "windows": {
      "nsis": {
        "install_mode": "both",
        "languages": ["English", "Spanish", "German"],
        "display_language_selector": true,
        "license_file": "assets/LICENSE.txt",
        "header_image": "assets/header.bmp",
        "sidebar_image": "assets/sidebar.bmp",
        "installer_icon": "assets/installer.ico",
        "uninstall_icon": "assets/uninstall.ico",
        "installer_hooks": "windows/hooks.nsh",
        "compression": "lzma",
        "start_menu_folder": "Acme Apps",
        "allow_downgrades": false
      }
    }
  }
}
```

- `install_mode`: `"currentUser"` (default, `HKCU`), `"perMachine"` (`HKLM`,
  `ProgramFiles64Folder`, admin elevation), or `"both"` (`MultiUser.nsh` user
  selectable).
- `installer_hooks`: `.nsh` include file that may define `NSIS_HOOK_PREINSTALL`,
  `NSIS_HOOK_POSTINSTALL`, `NSIS_HOOK_PREUNINSTALL`, and `NSIS_HOOK_POSTUNINSTALL`.
- `template`: relative path to a custom `.nsi` template overriding the default
  generated script. Placeholders `{{name}}`, `{{display_name}}`, `{{version}}`,
  `{{out_file}}`, `{{exe_name}}`, `{{bundle_id}}`, `{{install_mode}}`, and
  `{{start_menu_folder}}` are substituted automatically.

## WiX MSI Customization (`bundle.windows.wix`)

```json
{
  "bundle": {
    "windows": {
      "wix": {
        "install_mode": "perMachine",
        "language": "en-US",
        "license_file": "assets/license.rtf",
        "banner_path": "assets/banner.bmp",
        "dialog_image_path": "assets/dialog.bmp",
        "start_menu_folder": "Acme Apps",
        "allow_downgrades": false,
        "fragment_paths": ["windows/extra.wxs"],
        "component_group_refs": ["ExtraComponents"]
      }
    }
  }
}
```

- Supports both WiX v4 (`wix build`) and WiX v3 (`candle` + `light`).
- `template`: relative path to a custom `.wxs` template with `{{name}}`,
  `{{display_name}}`, `{{version}}`, `{{win_version}}`, `{{upgrade_code}}`,
  `{{exe_name}}`, `{{bundle_id}}`, `{{install_mode}}`, `{{lcid}}`, and
  `{{start_menu_folder}}` substitution.

## WebView2 Runtime Delivery (`bundle.windows.webview_install_mode`)

| Mode | Behavior | Network Required |
| --- | --- | --- |
| `skip` | Do not bundle or install WebView2 Runtime | No |
| `downloadBootstrapper` | Download and run Evergreen Bootstrapper if runtime is missing | Yes |
| `embedBootstrapper` | Bundle `MicrosoftEdgeWebview2Setup.exe` (`path`) and run `/silent /install` | Yes |
| `offlineInstaller` | Bundle Evergreen Standalone Installer (`path`) and run `/silent /install` | No |
| `fixedRuntime` | Stage Fixed Version Runtime directory (`path`) into `webview2-runtime/` and write `webview2-runtime.path` | No |

When `fixedRuntime` is used, Vulpi stages the runtime tree into
`webview2-runtime/` beside the executable and automatically sets
`WEBVIEW2_BROWSER_EXECUTABLE_FOLDER` at startup when unset so `WebView2Loader.dll`
launches the bundled fixed runtime with no system install or network access.

## File Associations (`bundle.file_associations`)

File associations on Windows register an application-owned ProgID
(`Software\Classes\<bundle_id>.<ext>`) and add a named value under
`Software\Classes\.<ext>\OpenWithProgids`. On uninstall, only the app's own
ProgID and `OpenWithProgids` value are deleted so other applications' file
associations remain intact.

## Windows ARM64 (`--target windows-arm64`)

- Prebuilt `vulpi` CLI binaries are published for both `windows-x86_64` and
  `windows-arm64` (`@vulpi-apps/cli-win32-arm64` on npm).
- Building with `vulpi build --target windows-arm64` selects
  `build/native/arm64/WebView2Loader.dll` from the verified WebView2 SDK cache
  and copies it beside the built executable.
