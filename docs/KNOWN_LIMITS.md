# Known Limits and Platform Caveats

This document summarizes framework limits, OS WebView caveats, and V compiler constraints
that affect desktop Vulpi applications.

## 1. Scheme Request Body Size Limit (`IPC-2`)

- By default, `vulpi://ipc-bin/__invoke/<cmd>` (raw `invokeBinary()` bodies) and custom
  scheme request bodies cap incoming payloads at `max_payload_bytes` (default: 1 MiB,
  `1024 * 1024` bytes).
- Requests exceeding the configured `max_payload_bytes` limit fail fast with HTTP
  `413 Payload Too Large` instead of truncating the payload.
- Raise `max_payload_bytes` in `webview.Config` / `runtime.WebviewBackendConfig` if your
  application accepts larger binary IPC uploads, or stream large files in chunks.

## 2. Binary Command Execution Model (`IPC-3`)

- When `async_workers > 0` on `runtime.WebviewBackendConfig`, both JSON `invoke` commands and
  `vulpi://ipc-bin/__invoke/<cmd>` binary commands execute off the UI thread on the
  configured worker queue (`DispatchQueue`), finishing via async responders.
- When `async_workers == 0` (the single-threaded default), handlers run synchronously on the
  UI thread; keep handlers short or enable `async_workers` for blocking I/O.

## 3. Custom Scheme `Content-Type` Header (`WEB-5`)

- WebKitGTK ignores the out-of-band `mime_type` argument once custom response headers are
  attached, and Vulpi always emits `X-Content-Type-Options: nosniff`.
- `finalize_protocol_response` automatically populates `Content-Type` from `resp.mime_type`
  when not already set by the handler. If you construct raw responses outside
  `finalize_protocol_response`, always include an explicit `Content-Type` header.

## 4. Range Requests and `range_handled` / `is_partial` (`WEB-6`, `WEB-7`, `WEB-15`)

- `finalize_protocol_response` applies incoming HTTP `Range` slicing to `200 OK` responses
  unless `range_handled: true` or `is_partial: true` is set on `ProtocolResponse`.
- Set `range_handled: true` when your custom scheme handler already handled byte ranges or
  intentionally returns a complete `200 OK` payload despite a client `Range` header.
- `finalize_protocol_response` automatically sets `Content-Length` (when absent, excluding
  `204`/`304`), preserves handler-supplied `Access-Control-Expose-Headers`, and strips bodies
  from `HEAD` responses.

## 5. Registration Order Before `create_window`

- Register all `ipc.Router` commands, `capabilities.PermissionSet` grants, `ProtocolRegistry`
  custom schemes, `AssetRegistry` mounts, and `Config.navigation_filter` hooks before
  calling `create_window`.
- Schemes registered after WebKitGTK / WKWebView / WebView2 context initialization cannot
  be attached retroactively to an already-created WebView instance.

## 6. Hidden Startup (`visible: false`), `load-failed`, and Fallback Timeout (`LIFE-2`)

- Launching with `visible: false` relies on the frontend page calling `window.show()` once
  rendered.
- If the page fails to load (bad URL, down dev server, web content process crash) or hangs,
  the process would remain running with no visible window unless handled.
- Subscribe to `on_page_load_error` / `webview:load_failed` / `webview:process_terminated`
  events and optionally set `show_fallback_timeout_ms > 0` in `webview.Config` /
  `WebviewBackendConfig` so the window is shown automatically with an error log if the
  deadline expires.

## 7. Default 1 MiB IPC Payload Limit

- JSON `invoke` payloads default to `ipc.default_max_message_bytes` (1 MiB), raw
  `invokeBinary()` (`vulpi://ipc-bin/__invoke/<cmd>`) request bodies default to
  `max_payload_bytes` (1 MiB), and capability manifests default to
  `capabilities.max_manifest_bytes` (1 MiB).
- To avoid base64 overhead on binary data, use `invokeBinary()` (`vulpi://ipc-bin/`) and
  raise `max_payload_bytes` if single uploads exceed 1 MiB, stream large uploads in chunks,
  or serve read-only local files via `asset://` (`AssetRegistry` + `GrantRegistry`).

## 8. Testing Packaged Release Apps with WebDriver & Automation (`SEC-2`)

- Release builds (`-prod` or `-d vulpi_release`) compile out `VULPI_TEST_DIALOG_RESPONSE`,
  `VULPI_AUTOMATION`, and `VULPI_WEBVIEW_AUTOMATION` by default.
- To run WebDriver or dialog automation tests against a release-optimized build, compile
  explicitly with `-d vulpi_allow_automation` (for example via `build.vFlags` in a test
  profile). Similarly, `-d vulpi_allow_devtools` permits developer tools in release builds
  when opted in by config.

## 9. Wayland Window Positioning, Primary Monitor, and `<video src>` (`DESK-9`, `WEB-8`)

- Wayland compositors do not expose global screen coordinates to clients; `set_position`
  and `outer_position` are compositor-managed no-ops/zeros under native Wayland.
- On Wayland, GTK may report no monitor as primary (`is_primary` unknown); `primary_monitor`
  reports the sole monitor or `'unknown'` state cleanly without failing when zero monitors
  are present.
- `<video src="myscheme://...">` fails on Linux (`MEDIA_ERR_SRC_NOT_SUPPORTED`) due to
  WebKitGTK/GStreamer custom URI scheme limitations. Because `asset://` is registered through
  the same `webkit_web_context_register_uri_scheme` mechanism (`webview/webview_linux.v`),
  `asset://` is subject to the same Linux `<video>` limitation and should not be used as a
  workaround for video playback on Linux. Serve local media via `plugins/localhost`
  (token-gated loopback HTTP server with `Range` support) or `Blob` / `URL.createObjectURL`
  URLs on Linux instead.
- On Linux, `webview.Config.navigation_filter` is invoked twice per top-level navigation by
  WebKitGTK (first during the request phase with `.unknown` frame kind, then during the
  response phase with `.main` or `.child`); inspect `NavigationDecisionContext.phase` and
  `frame_kind`.

## 10. Child Frame Security and `frame-ancestors 'none'` (`SEC-10`, `DOC-5`)

- WebKit does not enforce HTTP CSP `frame-ancestors 'none'` on custom URI schemes such as
  `vulpi://app/` or `asset://`.
- Vulpi therefore enforces frame-kind and `Origin` checks in native scheme handlers and
  `ProtocolRegistry` / `AssetRegistry` (`allow_child_frame_app: false` and
  `allow_child_frame_assets: false` by default). Use `webview.untrusted_frame_defaults()`
  when embedding untrusted content in subframes.

## 11. HTTP/1.1 Protocol and macOS Child Signal Dispositions (`HTTP-4`, `LIFE-4`, `PKG-1`)

- `vulpi.plugins.http` speaks HTTP/1.1 over mbedtls/TCP (with connection pooling, keepalive,
  and SOCKS5/HTTPS proxy support). HTTP/2 multiplexing is not yet implemented.
- On macOS, `WKWebView`/AppKit signal handling sets `SIGINT` and `SIGTERM` to `SIG_IGN` in
  the main process (`dispatch_source` handles them). Vulpi's own child launchers (`sidecar`,
  `opener`) reset `SIGINT` and `SIGTERM` to `SIG_DFL` before `exec`; custom C/V child
  spawn code in applications must do the same.
- AppImage packaging (`vulpi bundle --format appimage`) defaults to thin AppDirs relying on
  host GTK/WebKitGTK unless `bundle.appimage.full_bundle` is enabled.
- When `bundle.appimage.full_bundle` is enabled, `vulpi bundle` fails closed if `linuxdeploy`,
  `linuxdeploy-plugin-gtk.sh`, required WebKitGTK helper binaries (`WebKitWebProcess`,
  `WebKitNetworkProcess`), or bundled shared libraries are missing; when
  `bundle.bundle_media_framework` is enabled, it additionally requires GStreamer 1.0 plugins,
  `patchelf` (checking its exit status), and `linuxdeploy-plugin-gstreamer.sh` in full-bundle mode.

## 12. Adapter Response Formatting (`IPC-11`)

- `plugins/adapters` supports `AdaptersOptions.json_responses` (default: `false`) so legacy
  V handlers that expect plain `'ok'` responses remain backward compatible without breaking
  existing tests or custom V callers.
- Setting `json_responses: true` in `AdaptersOptions` (or `AdaptersConfig`) standardizes
  built-in unit adapters (`window.*`, `menu.*`, `dialog.*`, `notification.*`, etc.) to emit
  uniform JSON `'{"ok":true}'` payloads instead of raw `'ok'`.
- On the JS side, `@vulpi-apps/api` decodes both JSON (`{"ok":true}`) and legacy `'ok'`
  strings transparently so frontends work seamlessly under either setting.
- In dev builds, IPC authorization/lookup errors distinguish unregistered commands (`not
  registered`) from denied capability grants (`not granted`), whereas release builds coalesce
  unknown and denied error detail to avoid exposing internal command topology.

## 13. Taskbar, Dock, and Advanced Window Attributes Support Matrix (`#262`-`#265`)

Unsupported platform/feature combinations fail with typed `UnsupportedError` rather than
silently succeeding:

- **macOS-only chrome & presentation**: `set_title_bar_style` (`visible`, `transparent`,
  `overlay`), `set_hidden_title`, `set_traffic_light_position`, `set_badge_label`, and
  `set_simple_fullscreen` are implemented on macOS and return `UnsupportedError` on Linux
  and Windows.
- **Taskbar & dock progress (`set_progress_bar`)**:
  - Windows (`ITaskbarList3`): supports `none`, `normal`, `indeterminate`, `paused`, `error`.
  - macOS (`NSDockTile`): supports `none`, `normal`, `indeterminate`; `paused` and `error`
    return `UnsupportedError`.
  - Linux (`com.canonical.Unity.LauncherEntry` D-Bus signal): supports `none` and `normal`;
    `indeterminate`, `paused`, and `error` return `UnsupportedError`.
- **Badges & overlay icons**:
  - `set_badge_count`: supported on macOS (`NSDockTile`) and Linux (Unity LauncherEntry);
    returns `UnsupportedError` on Windows (use `set_overlay_icon`).
  - `set_overlay_icon`: supported on Windows (`ITaskbarList3`); returns `UnsupportedError`
    on macOS and Linux.
  - `set_skip_taskbar`: supported on Linux (GTK) and Windows (`ITaskbarList3`); returns
    `UnsupportedError` on macOS (Dock visibility is application-wide).
  - All progress, badge, overlay icon, and user-attention states are cleared automatically
    when the window closes.
- **Advanced window attributes (`#265`)**:
  - `set_background_color`: supported on Linux, macOS, and Windows (applied before initial
    show to eliminate white flash before first paint).
  - `set_content_protected`: supported on macOS (`NSWindowSharingNone`) and Windows
    (`SetWindowDisplayAffinity` with `WDA_EXCLUDEFROMCAPTURE`); returns `UnsupportedError`
    on Linux where X11/Wayland compositors do not enforce client screen-capture exclusion.
  - `set_effects`: macOS supports `vibrancy_*` materials (`NSVisualEffectView`); Windows 11
    22H2+ supports `mica`, `mica_dark`, `mica_light`, `tabbed`, `acrylic`, `blur`
    (`DWMWA_SYSTEMBACKDROP_TYPE`). Cross-OS effects and Linux backdrop effects return
    `UnsupportedError`.
  - `set_visible_on_all_workspaces`: supported on Linux (`gtk_window_stick`) and macOS
    (`NSWindowCollectionBehaviorCanJoinAllSpaces`); returns `UnsupportedError` on Windows
    (virtual desktop pinning requires undocumented COM interfaces).
  - `set_shadow`: supported on macOS (`setHasShadow:`) and Windows (DWM frame margins);
    returns `UnsupportedError` on Linux where shadows are compositor-managed.
  - `set_cursor_position`: supported on X11, macOS, and Windows; returns `UnsupportedError`
    on Linux Wayland where compositors disallow arbitrary pointer warping.

---

## V Compiler and Stdlib Guidance (`V-1` .. `V-10`)

1. **`spawn` thread creation failure (`V-1`)**: V's `spawn` calls `abort()` if OS thread
   creation fails. Use bounded worker pools (`webview.SchemeWorkerPool`, `ipc.DispatchQueue`)
   rather than spawning unbounded threads per request.
2. **Allocation OOM aborts (`V-2`)**: Failed allocations abort the V process. Always validate
   byte counts from files, IPC messages, or HTTP headers against explicit caps
   (`max_read_bytes`, `max_payload_bytes`) before allocating buffers.
3. **64-bit `int` vs C `int` (`V-3`)**: In V 0.5.3+, `int` is 64-bit on 64-bit platforms
   while C `int` is 32-bit. Always declare C `int` and `int *` interop parameters/fields as
   `i32` / `&i32` in `fn C.` declarations.
4. **`FD_CLOEXEC` on V `os`/`net` descriptors (`V-4`)**: V stdlib `os` and `net` open file
   descriptors without `FD_CLOEXEC`. Use `vulpi.plugins.opener` / `vulpi.plugins.confinement`
   which sanitize inherited FDs (`CLOSE_RANGE_CLOEXEC` / `POSIX_SPAWN_CLOEXEC_DEFAULT`) in
   spawned children.
5. **V built without `tcc` (`V-5`)**: Non-`-prod` builds (`vulpi dev`, `v test`) require
   `-d use_bundled_libgc` when V was built without `tcc`. Run `vulpi doctor` to check
   `v_tcc_libgc` and configure `build.vFlags` if needed.
6. **`json2` error snippet leakage (`V-6`)**: `json2.decode` error messages can include
   snippets of raw input. Avoid passing raw `json2` error strings containing API keys or
   secrets directly to logs or UI; use sanitized loader errors.
7. **Shared helpers across `*_test.v` files (`V-7`)**: V compiles each `*_test.v` file
   separately. Place shared test helpers in regular `.v` module files guarded with
   `$if test { ... }` rather than inside another `*_test.v` file.
8. **Incremental compilation (`V-8`)**: V recompiles the module graph per build. Use
   `vulpi dev` with `devUrl` (`DEV-2`) to skip redundant frontend builds and keep backend
   iteration fast.
9. **Capturing closure lifetime (`V-9`)**: V capturing closures (`fn [x] (...)`) allocate
   their captured environment on the heap and are never freed while the process runs.
   Creating a new capturing closure inside a per-event or per-IPC-request handler leaks
   every captured value for the lifetime of the app. Recommended pattern: register one
   long-lived closure once during initialization capturing a shared `@[heap]` state pointer
   or bounded table, and pass per-event values as callback arguments instead of allocating
   fresh capturing closures per event.
10. **`x.json2` struct/enum name collisions (`V-10`)**: In pinned V `0.5.3`, `$if T is $struct`
    misclassifies an enum as a struct whenever any imported module defines a struct sharing
    the same unqualified name (tracked upstream in
    [vlang/v#33291](https://github.com/vlang/v/issues/33291)), which causes `x.json2`
    encoding/decoding errors or invalid generated C. For example, declaring an app
    `struct WindowState` collides with `vulpi.window.WindowState`. Workaround: give
    application structs distinct names (e.g. `AppWindowState`) that do not collide with
    enums in imported Vulpi modules.
