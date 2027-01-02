# Changelog

All notable changes to `vulpi-apps/vulpi` are documented in this file.

## [0.26.0] - 2027-01-02

Reaches `309` total canonical IPC commands (`308` adapter + `1` builtin), adds the first-party
cross-platform PTY terminal plugin with Witty `0.0.17` `libwitty-vt` C11 ABI support, adds dynamic
system tray menus and PNG icons, upgrades the pinned V `0.5.3` toolchain, improves IPC/CLI
performance, and reconciles security advisory history and PTY audit scope.

### Added

- **First-party PTY terminal plugin (`#312`):** added `vulpi.plugins.terminal` with
  deny-by-default command/cwd/env policies, POSIX PTY and Windows ConPTY lifecycle management,
  bounded output chunk backpressure, pure-V `BuiltinVtEngine`, and initial `libwitty-vt` adapter.
- **Witty `0.0.17` `libwitty-vt` C11 ABI binding (`#321`, `#322`):** added versioned/underscore
  library probes (`libwitty-vt.so.0.1.0`, `libwitty-vt.0.1.0.dylib`, `libwitty_vt.*`), packed
  SemVer ABI formatting, Tier 2 auto-promoted `WittyVtEngine` (`witty_vt_terminal_*`,
  `witty_vt_render_state_*`, `witty_vt_formatter_*`, `witty_vt_memory_usage`), optional Tier 3
  `dlsym` probes (`search`, `selection`, `grid_ref`, `kitty_graphics`,
  `render_state_{begin,end}_update`), and 5 new deny-by-default IPC commands (`terminal.search`,
  `terminal.selection`, `terminal.memory_usage`, `terminal.format`, `terminal.kitty_graphics`),
  bringing `terminal.*` from 7 to 12 commands (`309` total canonical commands).
- **Dynamic system tray menus and PNG icons (`#319`):** added dynamic tray menu updates, custom
  PNG icons, and live controls across `webview`.

### Changed

- **Unified V `0.5.3` (`d339825c96`) and `vlang/vc` (`0e2608dd51`) toolchain pin (`#313`):**
  updated all GitHub Actions workflows, `cmd/vulpi/version.v` (`tested_v_commit` /
  `tested_v_short_commit`), and `AGENTS.md`, and migrated remaining non-reserved `x.json2` imports
  to top-level `json2`.
- **IPC and HTTP serialization/scanning hot paths (`#313`):** adopted `json2.decode_standard[T]`
  and `json2.encode_append` in `ipc`, added `simd.U8x16` + `Mask8x16.bitmask()` HTTP header-end
  scanning in `plugins/http`, and annotated zero-allocation parsers in `capabilities`, `ipc`,
  `webview`, and `plugins/http` with `@[noalloc]`.
- **OAuth 2.0 PKCE stdlib integration (`#313`):** delegated RFC 7636 `S256` verifier/challenge
  generation in `plugins/oauth` to `vlib/x/oauth2`.

### Performance

- **IPC dispatch, `BinaryStore`, and binary size (`#314`):** reduced IPC dispatch overhead and
  `BinaryStore` lock contention, and shrank Linux release binary size.

### Security

- **Security advisory history and PTY audit scope (`#315`, `#323`):** linked and reconciled all 6
  published GitHub Security Advisories (`v0.22.3` fixes in `#289`, `#290`, `#291`) across
  `docs/SECURITY_POSTURE.md`, `docs/AUDIT_READINESS.md`, and `docs/SECURITY_RELEASE_POLICY.md`,
  added `plugins/terminal` and `#306`/`#308` changes to proposed audit scope, and kept external
  audit status separate from advisory publication.
- **DevSkim-clean C11 ABI helpers (`#322`):** used overflow-checked `calloc` and bounded copy
  loops in `plugins/terminal/vt_witty_native.h`.
- **Secret hygiene (`x.secret` and `crypto.subtle.secure_zero`, `#313`):** guarded proxy
  passwords, URL Basic-auth credentials, and `ProtocolRegistry` IPC binary frame tokens with
  `secret.Secret` so formatting and JSON serialization emit `[REDACTED]`, hashed proxy pool keys
  so plaintext passwords never enter connection-pool keys, and wiped Ed25519 private-key/seed and
  credential byte buffers via `crypto.subtle.secure_zero`.
- **Bounded decompression (bomb protection, `#313`):** enforced
  `compress.deflate.decompress_gzip_bounded` / `decompress_bounded` in `plugins/http`,
  `compress.zlib.decompress_bounded` in `cmd/vulpi` PNG decoding, and
  `compress.szip.open_with_limits` with `szip.untrusted_limits()` in `cmd/vulpi` WebView2
  extraction and `bundler/android.v`.
- **Formal model checking and property testing (`#313`):** added `vlib/x/verify` finite
  model-checking proofs (safety, deadlock-freedom, liveness, and mutation gates) for
  `capabilities.PermissionSet` and multi-window IPC lifecycle invariants, plus `vlib/quick`
  shrinking property tests for path confinement and IPC wire codec round-trips.

### Fixed

- **`ipc` builds again with current V 0.5.3 (`#311`):** the binary dispatch read function values
  from maps without an `or {}` block, which recent V compilers reject (`accessing a function map
  value requires an or {} block outside unsafe`).
- **Additional V 0.5.3 function-map `or {}` and `v vet -u` hygiene (`#313`):** updated shortcut
  callback map reads in `plugins/adapters` and `plugins/shortcuts` tests and removed 4 unnecessary
  `unsafe` blocks flagged by `v vet -u` in `runtime/crash_hook.v`.
- **Windows `osinfo` collision (`#317`):** used `runtime.nr_cpus` instead of private
  `C.SYSTEM_INFO` redeclaration.

## [0.25.0] - 2026-12-25

Completes Wave 5 and closes tracking roadmap `#287` (79/79 issues from `#208` through `#286`),
reaching `297` total canonical IPC commands (`296` adapter + `1` builtin).

### Added

- **Advanced WebView options, cookies, downloads, `window.open`, and multi-webview
  (`#308`, `#266`, `#267`, `#268`, `#269`):**
  - Extended `webview.Config`, `runtime.WebviewBackendConfig`, `runtime.config_embed.v`, and
    `VulpiWindowOptions` across Linux (WebKitGTK 4.1), macOS (`WKWebView`), and Windows
    (WebView2) with `zoom`, `zoom_hotkeys_enabled`, `user_agent`, `initialization_scripts`
    (top-frame or all-frames), `incognito`, `data_directory`, `data_store_identifier`,
    `proxy_url`, and `background_color`, with hardened non-writable `window.__vulpi__` bridge
    protection (`#266`).
  - Wrapped `WebKitCookieManager` / `WebKitWebsiteDataManager`, `WKHTTPCookieStore` /
    `WKWebsiteDataStore`, and `ICoreWebView2CookieManager` /
    `ICoreWebView2Profile2::ClearBrowsingDataAll` with explicit non-wildcard capability
    authorization (`require_explicit_cookie_capability`) so HttpOnly cookies are never exposed
    by default or via `*` wildcards (`#267`).
  - Wired native download handling (`download-started`, `WKDownloadDelegate`,
    `ICoreWebView2_4::add_DownloadStarting`) with `on_download`, `on_download_event`, filename
    sanitization, non-overwriting path resolution, and deny-by-default untrusted origins, plus
    host-answered `on_new_window` (`#268`).
  - Added `ChildWebview` and `MultiWebviewHost` across GTK 3 `GtkOverlay`, AppKit `NSView`
    subviews, and multi-controller Win32/WebView2 `HWND` with logical bounds, `AutoResizeConfig`,
    focus switching, independent child closing, isolated per-child capabilities, and 22 canonical
    `webview.*` IPC commands (`#269`).
- **Streaming binary IPC, HTTP/2 ALPN, and cross-platform WebDriver (`#306`, `#213`, `#254`,
  `#283`):**
  - Added bounded-memory streaming binary IPC (`ipc/binary_stream.v` and
    `webview/binary_stream.v`) with `BinaryStreamReader`, `MemoryBinaryReader`,
    `FileBinaryReader`, bounded `BinaryByteChannel`, temp-file spooling, off-UI-thread
    `BinaryStreamPump` with cancel cleanup, and zero-copy file-backed `ProtocolResponse`
    (`#213`).
  - Added RFC 7541 HPACK with Huffman coding and RFC 9113 HTTP/2 framing, flow control, stream
    multiplexing, `RST_STREAM(CANCEL)`, per-host connection pooling with dial coalescing, and
    TLS ALPN `['h2', 'http/1.1']` negotiation with automatic HTTP/1.1 fallback (`#254`).
  - Added Windows WebView2 `msedgedriver` compatibility checking (`automation/webview2_driver.v`),
    loopback W3C-WebDriver-compatible macOS `WKWebView` test bridge driver
    (`automation/bridge_driver.v`, stripped in `-prod` release builds unless
    `-d vulpi_allow_automation` is passed), and `.github/workflows/automation-smoke.yml` (`#283`).
- **Mobile NFC, rich notifications, and mobile native dependencies/IDE projects
  (`#307`, `#278`, `#281`, `#282`):**
  - Added `vulpi.plugins.nfc` with NDEF text/URI/MIME binary encoder/decoder, Android
    `NfcAdapter` JNI bridge, iOS `CoreNFC` Objective-C shim, fail-closed `unavailable` desktop
    reporting, and strictly opt-in Android/iOS permissions and entitlements (`#278`).
  - Extended `webview/notifications*` and added `vulpi.plugins.notification` with OS-persistent
    scheduling (`at`, `interval_ms`, `every`, `repeats`), notification channels with importance,
    attachments/sounds/groups, action types with inline text replies, pending/delivered
    management, and explicit `unsupported_fields` reporting (`#281`).
  - Added optional pinned Gradle/Maven (with SHA-256 `gradle/verification-metadata.xml`),
    SwiftPM, CocoaPods, and plugin native dependency declarations in `vulpi.config.json` + JSON
    Schema while keeping the fast Gradle-free Android and direct clang iOS defaults, plus
    non-destructive `vulpi android init|open` and `vulpi ios init|open` (`#282`).
  - Added 16 deny-by-default `nfc.*` and `notification.*` commands in
    `plugins/adapters/wave5_track3_adapters.v`, bringing `commands.manifest` to `297` total
    commands (`296` adapter + `1` builtin).

## [0.24.0] - 2026-12-24

### Added

- **Custom title bars, window events/theme, taskbar, attributes, and desktop runtime plugins
  (`#302`, `#262`, `#263`, `#264`, `#265`, `#271`):**
  - Added custom title bars with `data-vulpi-drag-region` bridge handling (double-click maximize
    and interactive child exclusion), native move/resize dragging across Linux (X11/Wayland),
    macOS, and Windows, plus macOS `title_bar_style`, `hidden_title`, and
    `traffic_light_position` (`#262`).
  - Added native window events (`window:focus_changed`, `window:close_requested` with bounded
    timeout veto handshake, `window:destroyed`, `window:scale_changed`, `window:theme_changed`)
    and `window.theme` / `window.set_theme` updating native title bars and
    `prefers-color-scheme` (`#263`).
  - Added taskbar and dock integration (`set_progress_bar`, `set_badge_count`, `set_badge_label`,
    `set_overlay_icon`, `request_user_attention`, `set_skip_taskbar`) with automatic cleanup on
    window close and documented unsupported platform combinations in `docs/KNOWN_LIMITS.md`
    (`#264`).
  - Added advanced window attributes (`set_effects`, `set_content_protected`,
    `set_background_color` before first paint, cursor icon/visibility/position/grab,
    `set_ignore_cursor_events`, `set_visible_on_all_workspaces`, `set_shadow`,
    `set_simple_fullscreen`) returning typed `UnsupportedError` where unsupported (`#265`).
  - Wired `plugins/global_shortcut` (main-thread callback + `global_shortcut:triggered` event
    without polling), `plugins/autostart`, persistent `plugins/window_state` (with disconnected
    monitor clamping), and monitor/tray-relative `plugins/positioner` presets alongside 40
    capability-gated IPC adapters (`#271`).
- **Core data and productivity plugins: SQL, native WebSocket, file uploads, FS watch/handles/lines,
  JSON store, and rich clipboard (`#303`, `#273`, `#274`, `#275`, `#276`, `#279`):**
  - Added `plugins/sql` with typed `Value` (null, exact 64-bit integer, real, text, blob)
    distinguishing `NULL` from empty text, atomic ordered transactional migrations
    (`_vulpi_migrations`), and opt-in host-declared named statements (`sql.query`, `sql.execute`,
    `sql.list_statements`, `sql.migrations`) (`#273`).
  - Added RFC 6455 `plugins/websocket` reusing `plugins/http` URL scope, SSRF/private-address
    policy, HTTP/HTTPS CONNECT and SOCKS5 proxy tunnels, and OS TLS roots (`websocket.connect`,
    `websocket.send`, `websocket.close`), plus streaming file-backed `http.upload` with bounded
    64 KiB chunks, multipart support, granted-path enforcement, and progress channel events
    (`#274`).
  - Added descriptor-relative `fs.append` / `fs.append_bytes`, native cross-platform watchers
    (Linux inotify, macOS FSEvents, Windows `ReadDirectoryChangesW`) with debounce and strict
    symlink/scope containment (`fs.watch`, `fs.unwatch`), per-window bounded `FileHandle`
    operations (`fs.open`, `fs.handle_read`, `fs.handle_write`, `fs.handle_seek`,
    `fs.handle_stat`, `fs.handle_truncate`, `fs.handle_close`), and bounded line streaming
    (`fs.read_lines`) (`#275`).
  - Added `JsonStore` and `JsonStoreManager` in `plugins/storage` with named stores, nested JSON
    round-trip, defaults and `reset`, debounced atomic autosave flushed on normal exit,
    corruption policies, and capability-gated cross-window `storage:change` events (`store.*`)
    (`#276`).
  - Added `plugins/clipboard` and native HTML (with plain-text fallback), bounded PNG/RGBA image,
    and clear support across GTK3, `NSPasteboard`, and Win32 (`clipboard.read_html`,
    `clipboard.write_html`, `clipboard.read_image`, `clipboard.write_image`, `clipboard.clear`),
    reaching `259` total commands (`258` adapter + `1` builtin) (`#279`).
- **Per-platform capabilities, CSP hashing/headers, Windows installers, file associations,
  universal macOS, and Windows arm64 CLI (`#301`, `#285`, `#284`, `#239`, `#240`, `#241`):**
  - Added per-platform capability filtering (`platforms`), reusable named `permission_sets`,
    curated non-destructive plugin defaults (`fs:default`, `dialog:allow-open`, etc.), build-time
    validation on unknown set names, and resolved per-window permission reporting in `vulpi check`
    (`#285`).
  - Added build-time SHA-256 CSP hashing for bundled inline `<script>` / `<style>` blocks without
    `'unsafe-inline'`, optional per-response cryptographic CSP nonces, `security.freeze_prototype`,
    validated configurable response headers (`security.headers`, COOP/COEP for
    `crossOriginIsolated`), and ADR 0013 (`docs/adr/0013-ipc-isolation-pattern.md`) (`#284`).
  - Added `bundle.windows.nsis`, `bundle.windows.wix`, and `bundle.windows.webview_install_mode`
    (`skip`, `downloadBootstrapper`, `embedBootstrapper`, `offlineInstaller`, `fixedRuntime` with
    startup `WEBVIEW2_BROWSER_EXECUTABLE_FOLDER` wiring), custom templates, WiX fragments, schema
    updates, `docs/windows_packaging.md`, and `vulpi migrate` coverage (`#239`).
  - Added `bundle.file_associations` across Linux (`.desktop` + shared-mime-info XML), macOS
    (`CFBundleDocumentTypes` + `UTExportedTypeDeclarations`), Windows (app-owned ProgID +
    `OpenWithProgids`), and Android (`AndroidManifest.xml` intent filters), plus unified open-file
    host delivery (`webview/open_file.v`, `runtime/open_file.v`) with second-instance forwarding
    and automatic scoped read-grant minting (`#240`).
  - Added `--target macos-universal` (and `darwin-universal` / `universal-apple-darwin`) merging
    both slices and sidecars via `lipo` before signing, `--target windows-arm64` selecting
    `arm64/WebView2Loader.dll`, and `windows-arm64` release artifacts in
    `.github/workflows/release.yml` (`#241`).

### Fixed

- **`webview` builds again with current V 0.5.3 (`#300`):** `lookup_bridge_context` returned a
  null `&BridgeContext` from a function that is not `@[unsafe]`, which recent V compilers reject
  (`a function that is not @[unsafe] cannot return a null &webview.BridgeContext`); every app
  importing `vulpi` failed to compile since 0.22.3. It now returns `?&BridgeContext`; the two
  Linux callers keep their nil checks.
- **Closures in `WebviewBackend` `mut`-receiver methods captured a copy of the backend (`#205`):**
  `create_window_with` (called by `create_window`), `ensure_darwin_terminate_hook`, and
  `bind_window_adapters` have `mut` receivers, so `mut b_ref := b` / `mut b_ref := unsafe { b }` /
  `mut self_ptr := b` copied the struct, causing the `on_webview_ready`, `on_page_load`,
  file-drop, notification, mobile lifecycle, macOS terminate cleanup, channel emitter, and window
  event forwarder closures to update a stale copy. On Android and iOS, `is_mobile_paused()` never
  changed for the app, whatever the activity state. All three now capture `&b`, and the mobile
  lifecycle callback comes from the new `WebviewBackend.mobile_lifecycle_handler()`, covered by
  `test_mobile_lifecycle_handler_updates_this_backend` and
  `test_bind_window_adapters_closures_capture_backend_ref`.

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.23.1`
  to `0.24.0`.

## [0.23.1] - 2026-12-24

### Added

- **CLI toolchain verification, icon generator, process lifecycle, and declarative CLI args
  (`#297`, `#222`, `#242`, `#258`, `#286`, `#277`):**
  - Embedded tested V version/commit (`0.5.3` / `4446856`) and canonical Vulpi module content
    fingerprint in `cmd/vulpi/version.v` and `cmd/vulpi/toolchain.v`, warning on V compiler or
    same-version content-hash drift, failing clearly when Vulpi is missing or under `--locked`,
    providing `--allow-version-mismatch` / `--allow-toolchain-mismatch` /
    `VULPI_ALLOW_TOOLCHAIN_MISMATCH=1` overrides, enforcing checks in `vulpi run`, and reporting
    toolchain/module hash status in `vulpi doctor` (`#222`).
  - Added pure-V `vulpi icon <source> [--output dir] [--update-config] [--json]`
    (`cmd/vulpi/icon.v`) generating desktop PNGs, Windows Store logos, multi-resolution `.ico`,
    Apple `.icns`, Android mipmaps + adaptive icon layers, and iOS `AppIcon.appiconset` +
    `Contents.json` with zero platform-only external tools (`#242`).
  - Added `vulpi.plugins.process` (`plugins/process/`) with once-only cleanup hooks, sidecar
    shutdown, single-instance lock release before relaunch, and cross-platform target resolution
    (plain binaries, Linux AppImages via `$APPIMAGE`, macOS `.app` bundles, installed Windows
    apps), exposed via separate deny-by-default `process.exit` and `process.relaunch` IPC adapters
    (`#286`).
  - Added `vulpi.plugins.cli` (`plugins/cli/`) for declarative flags, values, multi-values,
    positionals, subcommands, `--help` / `--version` (with Windows `AttachConsole`), second-launch
    parsing, `vulpi.config.json` `cli` schema validation, and the deny-by-default `cli.matches`
    IPC adapter (`182` total commands: `181` adapter + `1` builtin, `#277`).
  - Audited and aligned `docs/KNOWN_LIMITS.md` (`max_payload_bytes` default, Linux `<video>`
    custom scheme guidance, `V-9` and `V-10`), `docs/native_sidecars.md`, `SECURITY.md`,
    `docs/SECURITY_POSTURE.md`, and `docs/COMPETITOR_MATRIX.csv` (`#258`).

### Fixed

- **WebView, IPC backpressure, per-command limits, and JSON fast paths (`#298`, `#226`, `#227`,
  `#228`, `#225`, `#214`, `#216`, `#215`, `#218`):**
  - Implemented macOS `<input type="file">` via `NSOpenPanel` in `VulpiDarwinNavDelegate` with
    single completion-handler guarantees and untrusted/opaque child-frame denial (`#226`).
  - Offloaded macOS file-backed custom-scheme streaming onto a background GCD queue in 256 KiB
    chunks with main-queue callback marshaling and cancellation checks (`#227`).
  - Preserved standard HTML5 file drag-and-drop across Linux, macOS, and Windows when
    `drag_drop_enabled: false` without stripping engine drag registrations (`#228`).
  - Added `autoplay` (default `false`) and `element_fullscreen` (default `true`) across WebView,
    runtime, embedded `vulpi.config.json`, and `VulpiWindowOptions` on WebKitGTK, WKWebView, and
    WebView2 (`#225`).
  - Mirrored streaming binary `readResponseBytes` in the inline `webview/webview.v` JS bridge for
    `invokeBinary` (`#214`).
  - Wired `ipc.BackpressurePolicy` (`.wait`, `.fail`, `.drop`), window-scoped channel ownership,
    and window-enforced `ipc.channel_ack` into `WebviewBackend.emit_channel*` (`#216`).
  - Added per-command `max_payload_bytes` on `ipc.Router` and `ipc.CommandSpec` (with JSON Schema
    and TypeScript `VULPI_COMMAND_LIMITS` codegen), enforced before body buffering across JSON and
    binary transports (`#215`).
  - Eliminated redundant JSON decode/re-encode and double-stringification on event and invoke
    paths via `webview.is_valid_json_syntax` and single-pass `webview.json_string_literal` (`#218`).
- **Desktop menus, save dialogs, grants, notifications, scoped fs, idle, and sidecar stdin
  (`#299`, `#229`, `#230`, `#232`, `#233`, `#234`, `#245`, `#248`, `#257`):**
  - Added `AcceleratorMode` (`default`, `none`, `display_only`) across Linux, macOS, and Windows
    menus and fixed Linux About dialog icon aspect-ratio scaling (`#229`).
  - Removed the macOS `isVisible` gate on custom menu actions and wired cross-platform V-side
    `on_menu_action` dispatch across Linux, macOS, and Windows (`#230`).
  - Split `default_path` into directory + suggested filename for save dialogs and added
    `clean_native_grant_path` so native picker and drop paths preserve trailing spaces and literal
    `%2e` sequences (`#232`).
  - Made Linux `GetCapabilities` asynchronous and avoided duplicate Wayland `focus_window(0)`
    activation on notification click (`#233`).
  - Added `NotificationStateEvent` (`notification:state`) across all five platforms, macOS
    notification dismiss dispatch, and explicit unbundled `.app` failure status (`#234`).
  - Opened POSIX files with `O_NONBLOCK` + `S_ISREG` (and Win32 `FILE_TYPE_DISK`) rejecting
    non-regular files with `NonRegularFileError`, and wired millisecond `modified_ms` precision on
    `FileStat` and `FileTreeNode` (`#245`).
  - Prioritized X11 SYNC `IDLETIME` ahead of `libXss`/D-Bus, made `ScreenSaver` D-Bus unit-aware,
    connected Wayland idle monitoring via `wl_display_connect_to_fd`, and added `probe_user_idle`
    diagnostics (`#248`).
  - Replaced blocking sidecar `write_stdin` with a bounded per-run FIFO queue
    (`max_stdin_queue_bytes`, `StdinQueueFullError`, `write_stdin_with_timeout`,
    `close_stdin_immediate`) backed by non-blocking POSIX and overlapped Windows writers (`#257`).

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.23.0`
  to `0.23.1`.

## [0.23.0] - 2026-12-24

### Added

- **Multi-window identity, per-window capabilities, and native window options (`#295`, `#260`,
  `#261`):**
  - Added `runtime.WindowCreateOptions`, `runtime.WindowInfo`, and
    `WebviewBackend.create_window_with(opts)` with unique window labels, per-window URL/origin
    routing, per-label capability isolation (`permissions_for_label`, trusted
    `ipc.Message.window`/`origin`), manifest `window_create` / `allowed_labels` / `allowed_urls`
    policy checks, native parent-child stacking and teardown on Linux/macOS/Windows,
    label-targeted event delivery (`emit_to_label`, `emit_to_window`), and capability-gated
    `window.create`, `window.list`, and `window.get_by_label` commands.
  - Added shared native `VulpiWindowOptions` (`webview/window_options_native.h`) for frameless,
    transparent, always-on-top/bottom, custom-titlebar, size-constraint, and parent-owned windows
    across Linux, macOS, and Windows, plus `webview.WindowOptionsHost` and all 11 runtime option
    setters (`window.set_decorations`, `window.set_always_on_top`, `window.set_always_on_bottom`,
    `window.set_resizable`, `window.set_closable`, `window.set_minimizable`,
    `window.set_maximizable`, `window.set_min_size`, `window.set_max_size`, `window.set_icon`,
    and `window.center`).
- **Mobile dialogs, clipboard, local notifications, and document URI grants (`#293`, `#280`):**
  - Implemented native dialogs (Android Storage Access Framework `ACTION_OPEN_DOCUMENT` /
    `ACTION_CREATE_DOCUMENT` / `ACTION_OPEN_DOCUMENT_TREE` and `AlertDialog.Builder`; iOS
    `UIDocumentPickerViewController` with security-scoped URLs and `UIAlertController`),
    UI-thread-safe clipboard (`ClipboardManager` / `UIPasteboard`), and local notifications
    (`NotificationChannel`, API 33+ `POST_NOTIFICATIONS`, `UNUserNotificationCenter`, click
    activation callbacks) on Android and iOS.
  - Extended `GrantRegistry`, `MultiRootFs`, `ScopedFs`, and `Adapters` to grant and access
    Android `content://` URIs via `ContentResolver` and iOS security-scoped `file://` URLs while
    rejecting traversal and remote hosts.
- **Custom system tray, single-instance push deep links, and in-app updater (`#294`, `#270`,
  `#272`, `#243`):**
  - Added multi-icon, worker-thread-safe `plugins/tray` with custom menus (submenus, check items,
    separators), Linux SNI dbusmenu layout builder, PNG/RGBA/file/template icons, tray events,
    `start_hidden` integration, explicit missing tray host reporting, and `tray.*` IPC adapters.
  - Added peer-authenticated per-user forwarding (`SO_PEERCRED`, `getpeereid`, SID-protected DACL
    named pipe) in `plugins/single_instance` with payload caps, background push listener thread,
    main-window focus (including Wayland `XDG_ACTIVATION_TOKEN`), and scheme-validated cold-start /
    pre-ready deep-link queuing in `plugins/deep_link` pushing `deep-link` events without polling.
  - Added end-to-end `updater.Updater` runtime layer (`updater/client.v`, `updater/format.v`,
    `plugins/updater`) with `vulpi.config.json` endpoint templates, build-time Ed25519
    `VerifyPolicy`, streaming downloads with progress/cancel, install format detection, relaunch,
    rollback health confirmation, real HTTPS E2E tests, and capability-gated `updater.*` IPC
    adapters refusing web-supplied keys or endpoints (`179` total commands: `178` adapter + `1`
    builtin).

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.22.3`
  to `0.23.0`.

## [0.22.3] - 2026-12-24

### Security

- **Runtime, WebView, and IPC hardening (`#291`):** Hardened custom-scheme file serving with
  no-follow descriptor validation and safe range/cancellation lifecycle handling, tightened
  WebView security guard verification (`disable_link_preconnect`, `disable_webrtc`, and
  `content_rules_json` reporting across Linux and macOS), and hardened IPC/async dispatch
  memory lifecycle.
- **HTTP transport, error sanitization, confinement, and sidecar hardening (`#290`):**
  Sanitized HTTP error messages to avoid including sensitive URL paths or query values by
  default, enforced TLS close-delimiter truncation checks across request, stream, and download
  paths, enforced fail-closed architecture verification in Linux seccomp confinement policies,
  and fixed sidecar process lifecycle and cleanup edge cases.
- **Embedded `vulpi.config.json` security wiring (`#289`):** Wired parsed `vulpi.config.json`
  security and runtime settings (`strict_guards`, `disable_webrtc`, `disable_link_preconnect`,
  `require_sandbox`, `engine_policy`, `webview.csp`) into generated runtime config embedding,
  and hardened Linux and Windows bundler staging, signing, and packaging checks.

### Fixed

- **JS SDK command parity and streaming channels (`#288`):** Registered missing adapter
  commands (`app.info`, plugin parity commands, and `channel.ack` / `channel.cancel` / event
  adapters) aligned with `@vulpi-apps/*` `0.22.3`.
- **CLI dev workflow, asset generation, and updater conformance (`#289`):** Fixed `vulpi dev`
  crash and asset staging edge cases, ensured generated config files are emitted only for
  projects importing `vulpi.runtime`, and added ADR-0008 v2 updater conformance tests.
- **Android camera/gallery permission never requested (`#204`, thanks `@Gako91`):**
  `VulpiBridge.capturePhoto`, `pickImages` and `scanBarcode` (plus the pre-call JNI guard in
  `plugins/camera/camera_android.h`) only called `checkPermission`, so on a fresh install
  `camera.capture_photo`, `camera.pick_image` and `camera.scan_barcode` returned
  `PermissionDeniedError` without ever showing the system dialog, even with `camera` / `photos`
  declared. They now call `requestPermission` (they already run off the UI thread), which prompts
  when the permission is undecided and returns the current state otherwise. Covered by
  `test_android_media_requests_runtime_permission` and
  `test_android_camera_header_requests_runtime_permission`.

### Changed

- Rewrote `tools/audit_public_docs` in V (`.vsh`) using vlib `flag` parsing (`#206`, `#207`)
  and resolved static analysis findings in Windows shim and CI configs (`#202`, `#203`).
- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.22.2`
  to `0.22.3`.

## [0.22.2] - 2026-12-23

### Added

- **Android secure storage (`#195`, thanks `@Gako91`):** `webview.CredentialStore` now works on
  Android. Secrets are encrypted with AES-256-GCM under a non-exportable Android Keystore key
  (`vulpi.credential.<app_id>`) and only the IV and ciphertext are written to private
  `SharedPreferences` (`VulpiBridge.credentialSet/Get/Delete`, `webview/secure_storage_android.h`,
  with `i32` JNI ABI parity in `webview/secure_storage.c.v`).

### Fixed

- **Android action bar above the WebView (`#196`, thanks `@Gako91`):** `VulpiActivity` had no
  theme in the generated `AndroidManifest.xml`, so Android drew its default title/action bar (with
  the app label) above the full-window WebView. The activity now declares
  `@android:style/Theme.DeviceDefault.Light.NoActionBar` (`android_activity_theme`), covered by
  `test_android_activity_has_no_action_bar`.

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.22.1`
  to `0.22.2`.

## [0.22.1] - 2026-12-22

### Added

- **Security, Native Menus, Docs & macOS Linker Flags (`SEC-6`, `DESK-11`, `IPC-11`, `PKG-9`):**
  - Enforced exact-token capability matching across `plugins/adapters`, including
    `fs.export_file` `token` support and `dialog.open`/`dialog.save` `CommandSpec` updates
    (`SEC-6`).
  - Added in-place `NSMenuItem` (macOS) and `HMENU` (Windows) menu item mutation and atomic
    `menu.set_accelerators` parity (`DESK-11`).
  - Documented `AdaptersOptions.json_responses` (default `false` backward compatibility vs
    uniform `'{"ok":true}'` JSON opt-in, `@vulpi-apps/api` dual decoding, and dev vs release
    `'not registered'` / `'not granted'` distinction) in `docs/KNOWN_LIMITS.md` (`IPC-11`).
  - Propagated `-mmacosx-version-min` onto `macos_ldflags` alongside `macos_cflags` in
    `cmd/vulpi/project.v` (`PKG-9`).

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.22.0`
  to `0.22.1`.

## [0.22.0] - 2026-12-22

### Added

- **`vulpi dev` Hardening & Developer Ergonomics (`DEV-1` .. `DEV-9`):** Added numbered `[1/4]`
  to `[4/4]` dev progress logs with elapsed timings (`DEV-1`), automatic frontend build skipping
  with empty `vulpi_assets_gen.v` stub when `devUrl` is set (`DEV-2`), `SIGINT`/`SIGTERM`/`SIGHUP`
  signal cleanup for the child app, `beforeDevCommand` process group, and `.vulpi/dev-url`
  (`DEV-3`), configurable `build.devStopTimeoutMs` (default 3000 ms polling every 50 ms, `DEV-4`),
  native `.h`/`.c`/`.m`/`.mm`/`.cpp` + `build.watchPaths`/`watchIgnore` + symlink-safe Linux
  `inotify` watching (`DEV-5`), initial-build-failure retry loop unless `--once` (`DEV-6`),
  `dev_origins` manifest/schema support (`DEV-8`), and dev staging of `bundle.resources` and
  `bundle.external_bins` (`DEV-9`).
- **CLI, Packaging, Schemas & Docs (`CLI-1` .. `CLI-11`, `PKG-1` .. `PKG-9`, `SEC-5`, `SEC-11`,
  `DOC-1`, `DOC-2`, `DOC-4`):**
  - Added `build.vFlags` per-profile support (`CLI-1`), unified shell/list `beforeBuildCommand`
    and `beforeDevCommand` execution (`CLI-2`), active `vulpi` module version alignment checks
    (`CLI-3`, `--allow-version-mismatch`), glibc 2.35 Linux CLI release builds + required
    `linux-arm64-musl` (`CLI-4`), `--target <os>-<arch>` desktop triples (`CLI-5`), deprecated
    top-level `resources` fallback with warning (`CLI-6`), filtered `vulpi check` targets (`CLI-7`),
    automatic empty `vulpi_assets_gen.v` stub on `check`/`test` (`CLI-8`), project-aware `vulpi
    capabilities` (`CLI-9`), desktop-aware `vulpi doctor` with `tcc`/`use_bundled_libgc` checks
    (`CLI-10`, `V-5`), and comprehensive Tauri migration findings (`CLI-11`, `SEC-11`).
  - Enforced Draft 2020-12 JSON Schema validation first in `vulpi permissions validate` (`SEC-5`).
  - Extended `cmd/vulpi/codegen_specs.v` with `window.unminimize` (`DESK-6`), `window.min_size`
    and `window.outer_size.frame_known` (`DESK-10`), `menu.set_accelerators` (`DESK-11`), and
    `webview.devtoolsShortcut` schema support (`DESK-13`).
  - Added full AppImage bundling (`linuxdeploy` + WebKit helper staging), pinned
    `appimagetool`/`--runtime-file` SHA-256 verification, and `VULPI_HOST_*` `AppRun` preservation
    (`PKG-1`..`PKG-3`); signed `--format app` with inside-out codesigning without `--deep`,
    per-binary `external_bin_entitlements`, and `--options runtime` (`PKG-4`, `PKG-5`); emitted
    `CFBundleVersion` and `CFBundleDisplayName` (`PKG-6`); added `bundle.dmg.files`, background,
    and headless `.DS_Store` layout (`PKG-7`); added `xcrun actool` `.icon` compilation (`PKG-8`);
    and propagated `bundle.minimum_system_version` to `-mmacosx-version-min` (`PKG-9`).
  - Fixed `skills/` manifests and `vulpi://app` origin usage (`DOC-1`, `DOC-2`), added
    [`docs/KNOWN_LIMITS.md`](docs/KNOWN_LIMITS.md) (`DOC-4`, `V-1`..`V-8`), and added CI probes
    for `IPC-1`, `LIFE-1`, `LIFE-7`, and `DOC-1`.

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.21.0`
  to `0.22.0`.

## [0.21.0] - 2026-12-21

### Added

- **Native Remote Push Notifications (`plugins/push`, `#189`, `#191`):** Added capability-gated
  `vulpi.plugins.push` (`push:register`, `push:receive`) with `push.register`, `push.unregister`,
  `push.get_permission_state`, `push.request_permission`, `push.get_endpoint`, and
  `push.deliver_incoming` commands plus origin-gated IPC events (`push:received`, `push:opened`,
  `push:token_refreshed`). Supports Android UnifiedPush distributor discovery and registration
  (zero Play Services dependency) with optional FCM reflection hook, iOS/macOS APNs via
  `UNUserNotificationCenter` and `UIApplicationDelegate`, desktop fail-closed handling, and
  RFC 8291 (`aes128gcm` / `aesgcm`) encrypted payload envelope validation. Wired across
  `plugins/adapters` (132 total commands), `cmd/vulpi/commands.v`, `cmd/vulpi/codegen_specs.v`,
  `schemas/v1/capabilities.schema.json`, `schemas/v1/vulpi.config.schema.json`, and
  [`docs/native_push.md`](docs/native_push.md).
- **Mobile Store Signing, F-Droid Reproducible Builds & Device Matrix (`#190`, `#192`):** Extended
  `schemas/v1/vulpi.config.schema.json`, `cmd/vulpi/`, `bundler/android.v`, and `bundler/ios.v`
  with structured Android release signing (`keystore_path`, `keystore_env`, `key_alias`,
  `play_app_signing`, `reproducible_foss` with pure-V `normalize_zip_timestamps`) and iOS store
  distribution (`signing_identity`, `provisioning_profile` staged to `embedded.mobileprovision`,
  `export_method`, `upload_testflight`, `notarize`). Published the physical-device verification
  matrix in `STATUS.md` and `docs/MOBILE_RESEARCH_AND_ARCHITECTURE.md`.

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.20.2`
  to `0.21.0`.

## [0.20.2] - 2026-12-21

### Added

- **Development Page Reload for Embedded Front Ends (`#184`):** Added `webview.dev_serve_dir` and
  `webview.dev_watch_dir` (with `ProtocolRegistry.serve_dir_from_disk` /
  `watch_dir_from_disk`, `DevReloadOptions`, and a stoppable `DevReloadWatcher`), which serve
  `vulpi://app/` from the front end's source folder and report file changes so the app can
  reload the page without a rebuild. Both are refused in release builds. See
  [`docs/dev_reload.md`](docs/dev_reload.md).

### Fixed

- **Android: Crash at Launch From Host-Architecture Closure Trampolines (`#186`):**
  `vulpi build --target android` ran `v -os android` without `-arch`, so V emitted the *host* CPU's
  closure trampolines (x86-64 on most workstations) into `libvulpi_app.so`. Any V closure,
  including the runtime's own lifecycle handler, then crashed the app on the device with `SIGILL`.
  The bundler now generates one C unit per ABI (`vulpi_android_<abi>.c`) with the matching `-arch`
  (`arm64`, `arm32`, `amd64`, `i386`).
- **Android: Boehm GC Abort on First JNI Callback (`#186`):** `webview_android_jni.c` registers JNI
  threads with `GC_register_my_thread`, which aborts with "Threads explicit registering is not
  previously enabled" unless `GC_allow_register_threads` was called first. The JNI glue now
  initializes the collector and enables explicit thread registration before `vulpi_v_main`.
- **Android: IPC Silently Dropped on Newer WebView Versions (`#186`):** For a `vulpi://app` page,
  newer Android WebView versions report `window.origin` as the bare `"vulpi://"` instead of
  `"null"`. `unwrap_android_bridge_message` treated it as an origin mismatch and dropped every
  `invoke`, so promises never settled. A host-less origin matching the native origin's custom
  scheme is now handled like `"null"`; http(s) origins and subframes still fail closed.
- **Android: Crash When Relaunching a Closed App (`#187`):** Closing the app destroys
  `VulpiActivity` but Android keeps the process alive. On the next launch `nativeInit` found no
  open window and ran the V `main` again in that process; V's second `_vinit` resets the closure
  state without rebuilding it, so the first closure call crashed with `SIGSEGV`. `onDestroy` now
  ends the process after the native teardown, and the activity declares the common configuration
  changes (`uiMode`, `locale`, `fontScale`, `density`, ...) so it is not recreated in place.

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.20.1`
  to `0.20.2`.

## [0.20.1] - 2026-12-17

### Fixed

- **Linux `inner_size`/`set_size` Menu Bar Round-Trip Symmetry:** Restored
  `vulpi_gtk_get_geometry` `iw`/`ih` to `gtk_window_get_size` on Linux WebKitGTK while keeping
  `gdk_window_get_frame_extents` for `outer_size`/`outer_position`, eliminating the `-25px`
  menubars asymmetry when resizing windows with an active `GtkMenuBar`.

### Added

- **WebView `content_size` Provider & Backend Helper:** Added `webview.ContentSizeProvider`
  (`content_size() !WindowSize`), `webview.view_content_size`, `vulpi_gtk_get_content_size`,
  platform `content_size()` methods on Linux/macOS/Windows WebViews, and
  `WebviewBackend.window_content_size(window_id)`.

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` to `0.20.1`.

## [0.20.0] - 2026-12-17

### Added

- **Pre-Probe, CLI & Configuration (`#181`):**
  - Preserved parent `os.environ()` in `vulpi dev` with `build.beforeDevCommand` process-group
    spawning, dev URL readiness polling, and signal/WebDriver graceful shutdown hooks.
  - Expanded `vulpi.config.json` and `schemas/v1/vulpi.config.schema.json` with `data_dir`,
    `cache_dir`, `icon`, `csp: false` (`csp_disabled`), `allow_devtools_release`,
    `require_sandbox`, `min_engine_version`, `engine_policy`, `bridge_main_frame_only`,
    `allowed_schemes`, and `visible`, plus `window.is_visible` and `MonitorInfo.work_area` (`126`
    `CommandSpec` entries).
- **IPC, Streaming Channels & Binary Transfers (`#181`):**
  - Added configurable `DispatchQueue` workers/capacity, non-blocking `AsyncHandler`
    (`register_async`), worker `defer` slot safety, `maxPayloadBytes` bridge limits, and
    compile-time `-d vulpi_allow_devtools` DevTools opt-in (`effective_debug_for_config`).
  - Added one-shot `BinaryStore` consumption (`put_one_shot`, `get_or_consume`), raw
    `POST`/`PUT` `vulpi://ipc-bin/__invoke/<cmd>` gated by `Origin`, `PermissionSet`, optional
    `X-Vulpi-Frame-Token`, and `max_payload_bytes` (`413`) with `501` envelope fallback, plus
    `emit_channel_raw`, binary channel frames, JS throw isolation, and bounded `stale_channels`
    generation checks (`err_stale_page`).
- **Schemes, Assets & Security Guards (`#181`):**
  - Added explicit `set_csp_disabled`, RFC 9110 `206` byte-range streaming across `vulpi://` and
    `asset://`, main-frame-only bridge injection, `GuardStatus` probes (`disable_webrtc`,
    `disable_link_preconnect`, content rules), `on_page_load`, and `on_close_requested` veto
    callbacks across Linux, macOS, Windows, Android, and iOS.
- **Native Desktop, HTTP/1.1 Transport & Confinement (`#181`):**
  - Added `MonitorInfo.work_area` across desktop platforms, `window.is_visible`, native handle
    accessors (`native_window`, `native_webview`), expanded menu roles, `AboutOptions`, coordinate
    `menu.popup`, notification activation events, `simulate_file_drop`, POSIX backslash safety in
    `GrantRegistry` (`clean_grant_path`), and multi-root `fs`/`opener` enforcement.
  - Added pure-V HTTP/1.1 connection pooling, `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY` + `CONNECT`,
    cookie jar, redirects, gzip/deflate, multipart, streaming downloads with SSRF guards, and OS
    native TLS root store verification (`plugins/http`), alongside expanded `plugins/confinement`
    and `plugins/sidecar` runtime controls.

### Changed

- Bumped root module version (`v.mod`) and `examples/mobile-probe/vulpi.config.json` from `0.19.0`
  to `0.20.0`.

## [0.19.0] - 2026-12-16

### Added

- **P1 Mobile Plugins & Mobile Dev DX (`#176`, `#163`):**
  - Added `plugins/geolocation` (`get_current_position`, streaming `watch_position`,
    `clear_watch`), `plugins/keyboard` (`show`, `hide`, `set_resize_mode`, `keyboard:will_show`/
    `keyboard:will_hide`), and zero-CocoaPods `plugins/camera` (`capture_photo`, `pick_image`,
    `scan_barcode`) with Android JNI/Java and iOS ObjC/C backends, `PluginTestHarness` suites,
    and adapter/codegen wiring (`plugins/adapters`, `cmd/vulpi/codegen_specs.v`).
  - Upgraded `cmd/vulpi/dev_mobile.v` with SSE live asset reload signaling (`/events`, `asset_seq`,
    optional `adb reverse`) and `cmd/vulpi/doctor.v` with `vulpi doctor --target <android|ios>
    --json` readiness checks.
- **Cross-Platform `capture_snapshot()` (`#176`, `#166`):** Added native `capture_snapshot()`
  across Linux WebKitGTK, macOS `WKWebView`, iOS `WKWebView`, Windows WebView2, and Android
  `android.webkit.WebView`, plus capability-gated `webview.capture_snapshot` host/adapter specs
  (`125` total commands).
- **Release Engineering (`#176`, `#167`):**
  - Added declarative `bundle.resource_dirs` directory-tree payload staging across Linux, macOS,
    Windows, Android, and iOS bundlers plus `schemas/v1/vulpi.config.schema.json`.
  - Added `runtime/crash_hook.v` (`on_crash`, `CrashReport`, sanitized panic/fatal-signal hooks)
    and `updater/e2e_v2_test.v` loopback HTTP Ed25519 v2 manifest/rollback E2E suite.

### Changed

- **Standards & Documentation Sync (`#176`, `#164`):** Refreshed `README.md` with synced `v0.17.1`
  benchmark metrics from `vulpi-apps/benchmarks` and updated M1–M4 security and mobile
  capabilities.
- Bumped root module version (`v.mod`) from `0.18.0` to `0.19.0`.

## [0.18.0] - 2026-12-16

### Added

- **Mobile Core Parity (`#174`, `#157`–`#162`):**
  - Safe-area CSS variables (`--vulpi-safe-area-{top,right,bottom,left}`), `viewport-fit=cover`
    injection, `mobile.status_bar` schema (`schemas/v1/vulpi.config.schema.json`), and
    `window.set_status_bar` adapter command across Android/iOS/window/bundler.
  - Deny-by-default mobile OS runtime permissions bridge (`webview/permissions.{v,c.v}`,
    `permissions.check`/`query`/`request`), Android `AndroidManifest.xml` permissions, and iOS
    `Info.plist` `NS*UsageDescription` generation.
  - Native Android JNI and iOS UIKit/Foundation/Network backends for `plugins/osinfo`,
    `plugins/power`, and `plugins/connectivity`.
  - Mobile deep-link intents (`deep-link://new-url` via `onNewIntent` and
    `UIWindowSceneDelegate`/`openURL`), Android hardware back button (`mobile:back_pressed` with
    WebView `goBack()` fallback), and `asset://` HTTP 206 `Range` + `BinaryStore` parity tests.
  - P0 cross-platform mobile plugins `plugins/haptics`, `plugins/share`, and `plugins/biometrics`
    wired into `plugins/adapters` and `cmd/vulpi/codegen_specs.v` with `PluginTestHarness` tests.
  - Expanded `examples/mobile-probe` and `mobile-android` (`ubuntu-24.04` APK/JNI/manifest/signer)
    and `mobile-ios` (`macos-26` `simctl` E2E bridge + deep-link launch) CI verification.

### Security

- **Modernized WebView Engine Floors & Hardened Release Profile (`#173`):** Updated per-platform
  default minimum engine floors (`webview/engine_version.v`), added `webview/release_build.v`
  hardened release security profile, and extended `sandbox.v` and mobile engine checks.

### Performance

- **Sidecar Manifest Digest Caching & TOCTOU Hardening (`#172`):** Cached verified payload manifest
  digests (`plugins/sidecar/payload_manifest.v`, `profile.v`) to avoid redundant spawn re-hashing
  and hardened file descriptor/handle checks on POSIX and Windows (`FILE_FLAG_OPEN_REPARSE_POINT`).

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version (`cmd/vulpi/version.v`) from
  `0.17.1` to `0.18.0`.

## [0.17.1] - 2026-12-16

### Security

- **`asset://` file identity verification (`#145`):** `AssetRegistry` and native protocol handlers
  verify the opened file descriptor/handle identity (`dev`/`ino` on POSIX, file index on Windows)
  to prevent TOCTOU swap attacks when serving `asset://` files.
- **Sidecar whole-payload manifest & release resources-dir guard (`#146`):** `sidecar` added
  optional whole-payload integrity manifests (`payload_dir`, `payload_manifest`,
  `payload_manifest_sha256`) verified at registration and before every spawn; in release builds
  `VULPI_RESOURCES_DIR` is only honored when it resolves inside the executable's installation root.
- **Default CSP hardening & trusted origins (`#147`):** `webview.default_csp_header` no longer
  allows `'unsafe-inline'` in `script-src` (explicit opt-out via `legacy_inline_csp_header`);
  added `webview.Config.trusted_origins` (and `runtime.WebviewBackendConfig.trusted_origins`) for
  document-start meta CSP and `default_child_frame_block_rules_json()`; updated
  `examples/mobile-probe` to load `/probe.js` as a same-origin asset.
- **Linux sub-frame navigation classification (`#148`):** WebKitGTK unproven frame navigations are
  evaluated as both main-frame and sub-frame and enforced in the response phase via
  `is_main_frame_main_resource`, with unit tests and live WebKitGTK coverage
  (`webview/subframe_test.v`).
- **WebView permissions deny-by-default & WebKit sandbox detection (`#149`):** Linux WebKitGTK
  denies all `permission-request` prompts by default unless granted via explicit
  `webview.permission.<kind>` capabilities; added `sandbox_status()` and `Config.require_sandbox`
  (`docs/WEBVIEW_SANDBOX_AND_PERMISSIONS.md`).
- **Signed updater manifest v2 (`#151`):** Added `format_version: 2` binding `url`, `platform`,
  `arch`, `issued_at`, and `expires_at` under the Ed25519 signature (`verify_signed_with`,
  `VerifyPolicy`, `vulpi update sign --manifest-format 2 --ttl`,
  `vulpi update verify --platform --arch --max-validity --require-v2`, `ADR-0008` key custody).
- **Compile-time DevTools strip in release builds (`#153`):** `-prod` or `-d vulpi_release` forces
  WebView developer tools off regardless of `Config.debug`, makes `open_devtools()` return an
  error, and compiles native shims with `VULPI_RELEASE`; `vulpi build` (release profile) passes
  `-d vulpi_release` (`docs/release_builds.md`).

### Added

- **Security governance & posture documentation (`#143`, `#144`):** Added Known Limitations and
  qualified claims in `docs/SECURITY_POSTURE.md`, expanded `SECURITY.md` disclosure policy, and
  added `docs/SECURITY_RELEASE_POLICY.md`, `docs/AUDIT_READINESS.md`, and `.github/CODEOWNERS`.
- **Packaging dispatch automation (`#150`):** `.github/workflows/release.yml` notifies downstream
  packaging repositories (`homebrew-vulpi`, `scoop-vulpi`, `vulpi-aur`) on new releases.
- **Deep link registration & single-instance forwarding (`#152`):** `PackageConfig.url_schemes`
  emits `x-scheme-handler` `.desktop` entries, `CFBundleURLTypes`, and per-user Windows protocol
  registration (NSIS/WiX); `webview.open_deep_link_listener`, `forward_deep_links`,
  `forward_startup_links`, and `DeepLinkInbox.take_event` forward URLs over per-user channels
  (`0600` unix socket with `SO_PEERCRED` on Linux, current-user DACL named pipe on Windows).
- **WebView engine version gate (`#154`):** `webview.engine_info()` reports system web engine
  versions (WebKitGTK, WebView2, macOS WKWebView) and `Config.min_engine_version` /
  `Config.engine_policy` (`warn`, `block_remote`, `refuse`) enforce per-platform default floors
  (`docs/WEBVIEW_ENGINE_VERSION.md`).
- **Corpus-seeded parser property fuzzers (`#155`):** Added corpus-seeded property/fuzz tests for
  IPC envelopes, `DeepLinkRoute.accepts`, `clean_protocol_path`, `parse_byte_range`, origin
  matching, and capability checks, plus a time-boxed `fuzz-properties` CI workflow.

### Fixed

- **Origin parser percent-decoded authority hardening (`#155`):** `extract_origin` rejects
  percent-decoded authorities containing NUL, whitespace, or URL delimiters (for example
  `https://host%00.test/`), failing closed.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version (`cmd/vulpi/version.v`) from
  `0.17.0` to `0.17.1`.

## [0.17.0] - 2026-12-15

### Added

- **Android & iOS WebView Backends (`ADR-0009`):**
  - Added Android `android.webkit.WebView` JNI backend (`webview/webview_android.v`,
    `webview/webview_android.c.v`, `webview/webview_android_jni.c`) with a single
    `@JavascriptInterface public void postMessage(String)` bridge, Boehm GC thread registration,
    per-view `frame_token` sealing, `shouldInterceptRequest` (`vulpi://`), and
    `shouldOverrideUrlLoading` navigation filtering.
  - Added iOS `UIKit` + `WKWebView` backend (`webview/webview_ios.v`, `webview/webview_ios.c.v`,
    `webview/webview_ios_shim.m`) with `WKScriptMessageHandlerWithReply`, `WKURLSchemeHandler`,
    `WKNavigationDelegate`, and headless simulator exit hook (`VULPI_IOS_HEADLESS_EXIT_MS`).
  - Added ES5 `window.vulpiAndroid` transport fallback and top-level `vulpi://` opaque-origin
    handling in `webview/webview.v` (`bridge_script_source`), `dispatch_main` mobile marshaling
    (`webview/dispatch.v`), `runtime.WebviewBackend.on_mobile_lifecycle_event`, and mobile
    fallbacks across `plugins/confinement`, `plugins/idle`, and `plugins/osinfo`.
- **Android & iOS Packagers (`ADR-0012`):**
  - Added `bundler/android.v` (`build_android_apk`, `build_android_aab`) generating
    `AndroidManifest.xml`, `VulpiActivity.java`, and `VulpiBridge.java`, compiling `libvulpi_app.so`
    via NDK `clang`, dexing with `d8`, linking via `aapt2`, aligning with `zipalign`, and signing
    with `apksigner` (ephemeral debug keystore or `VULPI_ANDROID_KEYSTORE`).
  - Added `bundler/ios.v` (`build_ios_app`, `package_ios_ipa`) compiling `-os ios` Objective-C/C
    units against Xcode `iphonesimulator` / `iphoneos` SDKs, generating `Info.plist`, and packaging
    `.ipa` archives in pure V via `compress.szip`.
- **Pure-V QR Encoder & Mobile Dev Server (`cmd/vulpi`):**
  - Added self-contained ISO/IEC 18004 QR code encoder (`cmd/vulpi/qr.v`) with GF(256)
    Reed-Solomon ECC, Versions 1–20, Unicode half-block terminal art, ASCII fallback, and SVG.
  - Added `vulpi dev --target <android|ios|ios-sim>` LAN HTTP server (`cmd/vulpi/dev_mobile.v`)
    serving token-gated `/install?token=<t>`, `/app.apk`, `/app.ipa`, `/manifest.plist`, and
    `/status.json`, plus `vulpi build --target`, `vulpi bundle --format <apk|aab|ios-app|ipa>`,
    optional SDK probes in `vulpi doctor`, shell completions, and
    `schemas/v1/vulpi.config.schema.json` mobile target/format extensions.
- **Mobile Probe Fixture, Research Docs, & CI:**
  - Added `examples/mobile-probe` (`WebviewBackend` bridge probe) and `mobile-android` /
    `mobile-ios` verification jobs in `.github/workflows/ci.yml`.
  - Documented V `0.5.3` mobile research findings and packaging architecture in
    `docs/MOBILE_RESEARCH_AND_ARCHITECTURE.md` and `docs/adr/0012-mobile-packaging-and-qr-dev.md`.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version (`cmd/vulpi/version.v`) from
  `0.16.11` to `0.17.0`.

## [0.16.11] - 2026-12-15

### Security

- Added ClusterFuzzLite continuous fuzzing (`.clusterfuzzlite/`, `.github/workflows/cflite.yml`)
  and a C/libFuzzer harness (`fuzz/fuzz_uri_origin.c`) for URI origin, traversal, `Range`, and
  IPC envelopes.
- Added keyless Sigstore Cosign signing (`*.sigstore.json`) and attached SLSA build provenance
  (`vulpi-<tag>-provenance.intoto.jsonl`) alongside `SHA256SUMS` and SBOMs in
  `.github/workflows/release.yml`.
- Added `.github/CODEOWNERS` and updated the OpenSSF Scorecard badge in `README.md`.

## [0.16.10] - 2026-12-14

### Added

- `webview`: added opt-in `CustomSchemeOptions{ allow_raw_uri: bool }` and
  `register_scheme_handler_with_options(...)` for self-validating custom scheme handlers to
  inspect `req.uri` while keeping `req.path` safe and preserving strict `400 'Invalid path'` on
  built-in `vulpi://` and default `register_scheme_handler(...)` calls (`#124`).

### Performance

- **CLI Release Builds**: tuned Linux release optimization flags to `-O1` (`#70`) and enabled
  ThinLTO for native macOS release builds (`#81`).
- **Native WebView Bridges & Synchronous Replies**: added synchronous native IPC replies via
  WebKitGTK (`#72`, `#98`, `#101`), `WKWebView` (`#82`, `#97`, `#102`), and WebView2 (`#91`,
  `#99`); fast-path JSON literal reuse (`#78`, `#100`, `#103`), compact UTF-8 request decoding
  (`#123`), listener snapshot skipping (`#118`), and native/bounded Base64 binary encoding (`#83`,
  `#117`).
- **Protocol & HTTP Range Streaming**: accelerated disk-backed HTTP range streaming (`#73`, `#85`,
  `#92`, `#108`, `#110`, `#111`), single-buffer protocol response headers (`#86`, `#109`, `#120`),
  asset/binary URL routing and response snapshots (`#74`, `#80`, `#87`, `#90`, `#93`, `#107`,
  `#115`, `#119`), and case-insensitive ASCII header comparison without copies (`#116`).
- **IPC, Capabilities & Runtime Dispatch**: single-lookup command dispatch (`#75`), direct Unix
  timestamp expiry (`#77`), Base64 lookup validation and zero-copy decoding (`#76`, `#88`, `#96`,
  `#112`, `#113`, `#122`), single-chunk fast path and bounded cancellation history (`#84`, `#89`,
  `#94`, `#95`, `#105`, `#106`, `#114`, `#121`), and compact channel event encoding (`#104`).

### Changed

- Updated `actions/attest-build-provenance` GitHub Action dependency (`#65`).

## [0.16.9] - 2026-12-14

- Drop unused symbols (`-Wl,--gc-sections`) in Linux release builds from `cmd/vulpi/project.v` to shrink released binary sizes ([#64](https://github.com/vulpi-apps/vulpi/pull/64)).
- Decouple WebView host contracts into `vulpi.plugins.hosts` (`plugins/hosts/hosts.v`) so minimal WebView workspaces skip unused plugin implementations at compile time ([#66](https://github.com/vulpi-apps/vulpi/pull/66)).
- Reduce WebKitGTK compositing memory on X11 hosts without GPU render nodes (`/dev/dri/renderD128`) in `webview/webview_linux.{v,c.v}` by defaulting `WEBKIT_DISABLE_COMPOSITING_MODE=1` when not explicitly configured ([#62](https://github.com/vulpi-apps/vulpi/pull/62)).
- Add pure-V screen placement helpers in `window/positioner.v` (`Point`, `Size`, `Rect`, `center`, `center_in`, `clamp`, `clamp_in`) supporting multi-monitor work areas with negative origins and normalized dimensions ([#46](https://github.com/vulpi-apps/vulpi/pull/46)).
- Remediate adversarial audit findings C-1 and H-1..H-5 across `capabilities`, `plugins/opener`, `plugins/adapters`, `updater`, and `webview` ([#63](https://github.com/vulpi-apps/vulpi/pull/63)), and document remediations in `docs/SECURITY_POSTURE.md` alongside CodeQL, OpenSSF Scorecard, and npm Dependabot workflows ([#61](https://github.com/vulpi-apps/vulpi/pull/61), [#68](https://github.com/vulpi-apps/vulpi/pull/68)).
- Clear the pending read buffer chunk in `plugins/sidecar/manager.v` (`read_sidecar_pipe`) when `used >= run.max_output`, preventing an extra chunk past `max_output_bytes` on exact boundary reads ([#69](https://github.com/vulpi-apps/vulpi/pull/69)).

## [0.16.8] - 2026-12-14

- Iterate `WebKitFeatureList` via `webkit_feature_list_get_length` / `webkit_feature_list_get` / `webkit_feature_get_identifier` (WebKitGTK 2.42+) instead of `webkit_feature_list_find` (2.54+) in `webview/webview_linux_native.h` so `LinkPreconnect`, `LinkPreconnectEarlyHints`, and `PeerConnectionEnabled` are disabled on Ubuntu 24.04 (`libwebkit2gtk-4.1-0` 2.52.6), and disable DNS prefetching via `webkit_settings_set_enable_dns_prefetching` ([#59](https://github.com/vulpi-apps/vulpi/pull/59)).
- Delegate custom-scheme handlers (`has_custom && custom_handler != nil`) in `webview/protocol.v` before strict `clean_protocol_path(raw_path)!` so handlers like `dezapp://` can return HTTP `404`/`400` on encoded traversal (`..%2f`) paths while keeping built-in `vulpi://` strict rejection intact ([#59](https://github.com/vulpi-apps/vulpi/pull/59)).

## [0.16.7] - 2026-12-14

- Fix Linux WebKitGTK settings hardening in `webview/webview_linux_native.h` (`vulpi_gtk_settings_harden`) so `dlopen("libwebkit2gtk-4.1.so.0", ...)` runs when `dlopen(NULL, ...)` lacks WebKit symbols, and disable `"LinkPreconnect"`, `"LinkPreconnectEarlyHints"`, and `"LinkPreconnectEarlyHintsEnabled"` plus WebRTC ([#57](https://github.com/vulpi-apps/vulpi/pull/57)).
- Fix Linux `vulpi_gtk_get_geometry` (`webview/webview_linux_native.h`) to derive `inner_size` from `gtk_window_get_size` (`tao`-compatible), avoiding `1x1` sizes on hidden unallocated windows and keeping `inner_size` aligned with `set_size` when a `GtkMenuBar` is attached ([#57](https://github.com/vulpi-apps/vulpi/pull/57)).
- Fix Linux `vulpi_gtk_menu_set` (`webview/menu_linux.h`) use-after-free SIGSEGV when replacing/removing menu accelerators by destroying the old `GtkMenuBar` before releasing the old `GtkAccelGroup` ([#57](https://github.com/vulpi-apps/vulpi/pull/57)).
- Allow `/bin/bash` POSIX variant execution in macOS Seatbelt when `exec_paths` contains `/bin/sh` (`plugins/sidecar/runner_nix.c.v`, `plugins/confinement/confinement.v`) without loosening binary-only profiles ([#57](https://github.com/vulpi-apps/vulpi/pull/57)).
- Fix `window.close` `DispatchQueue.close()` self-deadlock (`ipc/ipc.v`, `runtime/webview_backend.v`, `webview/webview.v`), run `run_cleanup_hooks()` before queue teardown, and support `ClosableWebView` fallback in `close_view` ([#57](https://github.com/vulpi-apps/vulpi/pull/57)).

## [0.16.6] - 2026-12-14

- Add configurable desktop notification `app_name` (`webview.set_notification_app_name`, `NotificationOptions.app_name`, and `WebviewBackendConfig.app_name`), replacing the hardcoded `"Vulpi"` in Linux `org.freedesktop.Notifications` calls ([#55](https://github.com/vulpi-apps/vulpi/pull/55)).
- Extend `SidecarRunOptions` in `plugins/sidecar/manager.v` with `confinement_override`, `env_override`, and `close_stdin_on_spawn` so callers can bind per-run dynamic work/asset confinement and clean env vars while enforcing profile mandatory/network guarantees ([#55](https://github.com/vulpi-apps/vulpi/pull/55)).
- Add host `NavigationFilterFn` (`navigation_filter`) on `webview.Config` and `runtime.WebviewBackendConfig`, enforced in `check_navigation_frame` / `should_allow_popup` / Linux, Darwin, and Windows policy handlers before permissive `about:blank` / `custom_schemes` checks ([#55](https://github.com/vulpi-apps/vulpi/pull/55)).

## [0.16.5] - 2026-12-13

- Fix Linux WebKitGTK 4.1 `WebKitWebDriver` automation session binding: construct `WebKitWebView` with `"is-controlled-by-automation"` and `"web-context"`, wire `"automation-started"` on `WebKitWebContext` and `"create-web-view"` on `WebKitAutomationSession`, and clean up the registered view on `"destroy"` ([#53](https://github.com/vulpi-apps/vulpi/pull/53)).
- Add WebKitGTK automation property/callback tests in `webview/webview_test.v` and a live `WebKitWebDriver` `POST /session` probe in `.github/workflows/ci.yml` ([#53](https://github.com/vulpi-apps/vulpi/pull/53)).
- Single-source `v.mod` version across `cmd/vulpi/version.v`, workflows, and documentation ([#52](https://github.com/vulpi-apps/vulpi/pull/52)).

## [0.16.4] - 2026-12-13

### Fixed

- **CLI Multi-File Package Entry Target (`#50`):** Added
  `v_compile_target(resolved_entry)` in `cmd/vulpi/project.v` so custom entry
  paths ending in `/main.v` or `\main.v` (such as `"entry": "src-vulpi/main.v"`)
  pass the package directory (`src-vulpi`) to `v`, compiling sibling `.v` files
  while preserving `BuildPlan.entry` for `vulpi_assets_gen.v` asset codegen.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version constant
  (`cmd/vulpi/version.v`) from `0.16.3` to `0.16.4`.

## [0.16.3] - 2026-12-13

### Fixed

- **CLI Release Build Flags, `norm_profile`, & Post-Build `strip` (`#48`):**
  Fixed `make_build_plan_with_options` checking `profile == 'release'` instead of
  `norm_profile == 'release'` so `vulpi build` with no `--profile` flag emits
  `-prod`, wired cross-OS gated size-optimization flags (`-Os -ffunction-sections
  -fdata-sections -fno-lto` with `-Wl,--gc-sections` on Linux/Windows-GCC and
  `-Wl,-dead_strip` on macOS, preserving `-prod` only on Windows MSVC/TCC by
  default), and added post-build `strip` (`-x` on macOS, `--strip-all` on
  Linux/Windows-MinGW) with graceful skip if `strip` is absent from `PATH`.
- **Menu `.submenu` & `Services` Validation (`#48`):** Allowed optional unique
  `id` values on `.submenu` items and empty `children` when `role == .services`
  (`webview/menu.v`), while preserving rejection of empty non-Services submenus.

### Added

- **Confinement & Sidecar Hardening Parity (`#48`):** Added `max_data_bytes`
  (`RLIMIT_DATA` on Linux), `deny_symlinks`, `owned_write_paths`,
  `append_create_paths`, and `strict_seccomp` (`AF_UNIX`, `SYS_io_uring_setup`
  -> `ENOSYS`, metadata/xattr/SysV IPC/POSIX MQ/keyrings/pgid/prlimit64 guards)
  across `plugins/confinement/` and `plugins/sidecar/`.
- **Schema (`#48`):** Added optional `drag_drop_enabled` (`boolean`, default
  `true`) to `$defs.windowOptions.properties` in
  `schemas/v1/vulpi.config.schema.json`.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version constant
  (`cmd/vulpi/version.v`) from `0.16.2` to `0.16.3`.

## [0.16.2] - 2026-12-13

### Fixed

- **Linux WebKitGTK Bridge JSC GC Root (`#45`, fixes `#44`):** Rooted the
  `[window.webkit, window.webkit.messageHandlers, window.webkit.messageHandlers.vulpi]`
  wrapper chain in a non-enumerable, non-writable, non-configurable frozen
  `window.__vulpi_handler_root__` inside `wrap_linux_bridge_script`
  (`webview/origin.v`), preventing JavaScriptCore from garbage-collecting the
  patched `WebKitUserMessageHandler` wrapper under GC pressure and causing
  subsequent `window.__vulpi__.invoke(...)` calls to hang.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version constant
  (`cmd/vulpi/version.v`) from `0.16.1` to `0.16.2`.

## [0.16.1] - 2026-12-13

### Security

- **Gate 2 Security & Confinement Hardening (`#41`):**
  - Enforced strict `app_id` isolation in `secure_storage` and blocked unauthorized
    `file_drop.grant_paths`/`webview_id` overrides.
  - Hardened Windows process confinement with `CreateRestrictedToken` and Job
    Object tree management (`plugins/confinement/confinement_windows.c.v`), and
    fixed macOS `u64` rlimit typing (`confinement_darwin.c.v`).
  - Blocked `postMessage` bridge bypasses from `"null"`-origin subframes in
    WebView2 (`webview/webview_windows.v`, `webview/webview_windows_shim.cpp`).
  - Escaped `</`, `\u2028`, and `\u2029` in `bridge_emit_script`
    (`webview/bridge.v`), hardened `http.download` permissions (`0o600`), and
    pinned `DarwinFilterCtx` against GC collection on macOS.
  - Synced `schemas/v1/vulpi.config.schema.json` and `updater.schema.json` with
    runtime fields (`window.visible`, `webview.disable_webrtc`,
    `disable_link_preconnect`) and `updater` signature verification.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version constant
  (`cmd/vulpi/version.v`) from `0.16.0` to `0.16.1`.

## [0.16.0] - 2026-12-13

### Added

- **Track C-2 Sidecar Confinement (`#34`):** Added `plugins/sidecar`
  `Manager`, `Profile`, and native Linux/macOS/Windows process-confined
  runners wired through `plugins/adapters/sidecar_adapters.v`.
- **Track C-1 Desktop WebView & Native Capability Parity (`#35`):** Extended
  desktop `dialogs`, `file_drop`, `menu`, and `notifications` across
  Linux/macOS/Windows shims alongside `plugins/adapters/track_c_adapters.v`.
- **103-CommandSpec Wiring & `WebviewDesktopHost` (`#36`):** Wired all 103
  command specifications across `runtime.WebviewBackend`, `plugins/adapters`,
  and `cmd/vulpi/codegen_specs.v`.
- **Public Draft 2020-12 JSON Schemas (`#37`):** Published versioned schemas
  under `schemas/v1/` (`vulpi.config.schema.json`, `capabilities.schema.json`,
  `resource-manifest.schema.json`, `updater.schema.json`), documented in
  `docs/SCHEMAS.md`, with `vulpi schema` and `vulpi check` validation.
- **vlib Modernization & Ergonomics (`#38`):** Documented `docs/VLIB_AUDIT.md`,
  modernized stdlib usage across core modules/plugins/updater/bundler, fixed
  `async_workers` `dispatch_main` marshaling, improved public `WebviewBackend`
  ergonomics, and updated pinned V compiler commit to `4446856e74`.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version constants
  (`cmd/vulpi/version.v`) from `0.15.0` to `0.16.0`.
- Updated `STATUS.md`, `README.md`, `AGENTS.md`, and `ci.yml` deb-smoke fixture
  for `v0.16.0`.

## [0.15.0] - 2026-12-12

### Fixed

- **P0 `v run` crash on Linux (`#30`):** Fixed the Linux TCC + Boehm `libgc`
  crash when running WebKitGTK applications via `v run main.v`
  (`webview/boehm_fork_linux.h`, `webview_linux.v`, and menu lifecycle updates),
  plus replaced deprecated `usize` with `uint` for `-prod` builds.
- **IPC Binary, Channel & Window Title Fixes (`#33`):** Preserved `invokeBinary`
  metadata in `fs.write_bytes`, fixed structured `ChannelFrame` JSON payload
  encoding, added `window.set_title` to `plugins/adapters/window_host.v`, and
  expanded adapter/codegen coverage to 81 `CommandSpecs`.

### Added

- **Runtime, Protocol & Multi-Window Parity (`#29`):** Extended
  `runtime.WebviewBackend`, `webview.protocol`, `webview.origin`, and native
  Linux/macOS/Windows webview shims alongside `plugins/adapters/window_host.v`
  and expanded `osinfo` helpers.
- **Dez-Closure Capabilities, Plugins & Confinement (`#31`):**
  - `capabilities.GrantRegistry` (`capabilities/grants.v`) and
    `webview.AssetRegistry` (`asset://` protocol + adversarial isolation tests).
  - Multi-root `plugins.fs` + `BinaryStore` (`vulpi://ipc-bin/`) with atomic
    `0600` writes.
  - Streaming `plugins.http` (`stream`/`cancel`/`download`, multipart, SSRF and
    DNS-rebinding protections).
  - Process confinement (`plugins/confinement`, `ADR-0011`: Linux Landlock +
    Seccomp-BPF, macOS Seatbelt, Windows Job Objects).
  - New official non-reserved plugins (`opener`, `idle`, `paths`), 81-command
    adapter/TS codegen coverage (`plugins/adapters/dez_adapters.v`), bundler
    enhancements, `vulpi migrate` updates, and migration guides
    (`docs/migrations/dez-to-vulpi.md`, `docs/migrations/tauri-to-vulpi.md`).

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version constants
  (`cmd/vulpi/version.v`) from `0.14.0` to `0.15.0`.
- Updated `STATUS.md`, `README.md`, `AGENTS.md`, and `ci.yml` deb-smoke fixture
  for `v0.15.0`.

## [0.14.0] - 2026-12-12

### Added

- Cross-platform `vulpi` CLI release pipeline (`.github/workflows/release.yml`)
  producing live-smoked release archives across Linux (`x86_64` and `arm64`
  glibc + Alpine musl), macOS (`arm64` and `x86_64`), and Windows (`x86_64`),
  with bundled `licenses/LICENSE`, `SHA256SUMS`, CycloneDX 1.5 SBOM
  (`vulpi-v0.14.0-sbom.cdx.json`), and GitHub build provenance attestations.
- Plugin SDK (`plugins.Plugin`, `PluginContext`, `PluginHost`, `ADR-0010` trust
  enforcement) and six official non-reserved plugins (`localhost`, `oauth`,
  `power`, `connectivity`, `printing`, `process_info`) with `CommandSpec`
  TypeScript codegen.
- Expanded `vulpi` CLI subcommands (`run`, `test`, `package`, `lint`, `plugin`,
  `permissions`, `update`, `migrate`, `benchmark`, `clean`, `codegen`, `init`,
  and `fish`/`pwsh` completions) plus SHA-256-verified WebView2 SDK caching.
- Cross-OS bundler formats (AppImage, `.rpm`, `.tar.gz`, `.dmg`, `.pkg`, NSIS,
  WiX MSI, `SHA256SUMS`, CycloneDX/SPDX SBOMs) and signed updater (`ADR-0008`
  Ed25519 verification, HTTPS streaming downloader, staging/atomic swap, and
  crash-recovery rollback markers).
- Mobile (`platform.OS` `.android`/`.ios`, `ADR-0009` JNI/WKWebView transport
  contracts) and opt-in CEF (`ADR-0002` `RendererKind.cef` / `_d_cef.v`
  scaffolding).
- Integrated desktop native capability PRs (`#6`, `#8`, `#12`–`#15`, `#17`–`#24`)
  and `runtime.WebviewBackend` / `vulpi://` custom protocol / per-frame origin
  verification / `Channel` streaming IPC.

### Changed

- Bumped root module version (`v.mod`) and single-source CLI version constants
  (`cmd/vulpi/version.v`) from `0.13.0` to `0.14.0`.
- Updated `STATUS.md` and `README.md` to reflect `v0.14.0` cross-platform CLI
  releases and M2 capabilities.

## [0.13.0] - 2026-12-12

- Added `vulpi bundle --format deb`, `vulpi completion <bash|zsh>`, and
  `vulpi inspect --json`; Linux CLI tarball release.
