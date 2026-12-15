# Vulpi API Migration Mapping Reference

Verified side-by-side mappings from Tauri v2, Electron, Wails v2, and
Neutralinojs to Vulpi (`v0.16.10+`) and `@vulpi-apps/api`. CLI commands below
use `npx vulpi ...` via `@vulpi-apps/cli` (zero `postinstall`, no global install
required; Homebrew/AUR users can omit `npx`).

## Tauri v2 to Vulpi

| Concept | Tauri v2 | Vulpi (`v0.16.10+`) |
|---|---|---|
| Project config | `src-tauri/tauri.conf.json` | `vulpi.config.json` |
| Capabilities / ACL | `src-tauri/capabilities/*.json` | `vulpi.capabilities.json` + `capabilities.PermissionSet` |
| Backend command | `#[tauri::command]` | `ipc.Router.register('cmd', handler)` |
| Frontend RPC | `@tauri-apps/api/core` `invoke()` | `@vulpi-apps/api` `invoke()` |
| Events | `app.emit()` / `listen()` | `webview.emit_event()` / `@vulpi-apps/api` `listen()` |
| Binary IPC | `ipc::Response` / `ArrayBuffer` | `ipc.BinaryStore` (`vulpi://ipc-bin/<id>`) / `invokeBinary()` |
| Custom protocol | `register_uri_scheme_protocol` | `ProtocolRegistry.register_scheme_handler[_with_options]` |
| Local media (`asset://`) | `convertFileSrc` + `assetProtocol` | `webview.new_asset_registry()` (HTTP 206 Range + `GrantRegistry`) |
| Filesystem plugin | `tauri-plugin-fs` | `vulpi.plugins.fs` (symlink-safe path containment) |
| External opener | `tauri-plugin-opener` | `vulpi.plugins.opener` (`allowed_open_with` allowlist) |
| Sidecar processes | `tauri-plugin-shell` | `vulpi.plugins.sidecar` + `vulpi.plugins.confinement` |
| System tray | `TrayIconBuilder` | `webview.run_with_tray(...)` |
| Auto-updater | `tauri-plugin-updater` | `vulpi.updater` (`verify_manifest_json` + Ed25519) |
| CLI workflow | `tauri dev / build` | `npx vulpi dev / build / check / bundle` |

## Electron to Vulpi

| Concept | Electron | Vulpi (`v0.16.10+`) |
|---|---|---|
| Runtime engine | Bundled Chromium + Node.js | OS WebView (WebKitGTK / WKWebView / WebView2) + compiled V |
| Main IPC handler | `ipcMain.handle('ch', fn)` | `ipc.Router.register('ch', handler)` |
| Preload bridge | `contextBridge.exposeInMainWorld` | Built-in `window.__vulpi__` bridge via `attach_view_bridge` |
| Renderer invoke | `ipcRenderer.invoke('ch', args)` | `@vulpi-apps/api` `invoke('ch', args)` |
| Main-to-renderer events | `webContents.send('ev', data)` | `webview.emit_event(view, 'ev', payload_json)` |
| Custom protocol | `protocol.handle('app', fn)` | `ProtocolRegistry.register_scheme_handler('app', fn)` |
| Navigation guard | `will-navigate` / `setWindowOpenHandler` | `webview.Config.navigation_filter` + origin allowlist |
| Child process | `child_process.spawn()` | `vulpi.plugins.sidecar` + `ConfinementPolicy` |
| Shell open | `shell.openExternal` / `openPath` | `vulpi.plugins.opener` |
| Packaging | `electron-builder` / Forge | `npx vulpi bundle` (`.deb`, AppImage, `.dmg`, NSIS, MSI) |

## Wails v2 to Vulpi

| Concept | Wails v2 | Vulpi (`v0.16.10+`) |
|---|---|---|
| Backend bindings | Exported Go struct methods | Explicit `ipc.Router.register(...)` handlers |
| Permissions | Implicit to bound Go methods | Deny-by-default `capabilities.PermissionSet` per window/origin |
| Type generation | Auto-generated JS/TS bindings | `npx vulpi codegen` typed TS bindings |
| Events | `runtime.EventsEmit` / `EventsOn` | `webview.emit_event()` / `@vulpi-apps/api` `listen()` |
| Window controls | `runtime.WindowSetTitle`, etc. | `webview.set_view_title`, `set_view_size`, `maximize_view` |
| Build & dev | `wails dev / build` | `npx vulpi dev / build / bundle` |

## Neutralinojs to Vulpi

| Concept | Neutralinojs | Vulpi (`v0.16.10+`) |
|---|---|---|
| Architecture | Local WebSocket daemon + JS SDK | Compiled native V binary + typed in-process bridge |
| Config | `neutralino.config.json` | `vulpi.config.json` + `vulpi.capabilities.json` |
| Filesystem | `Neutralino.filesystem.*` | `vulpi.plugins.fs` (scoped & symlink-safe) |
| Key-value storage | `Neutralino.storage.*` | `vulpi.plugins.storage` |
| OS commands | `Neutralino.os.execCommand` | `vulpi.plugins.sidecar` + OS confinement |
| Native extensions | External WebSocket processes | Direct V modules compiled into the app binary |
