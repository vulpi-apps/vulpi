# ADR 0007: Windows WebView2 backend plan

Status: Implemented in code (Windows backend + C++ shim + windows-2022 CI
build/test job); pending Windows CI platform verification (no local Windows
host). SDK pinned 1.0.4370.26, nupkg SHA-256
`1c0dacac84b70109b3fd42f90c53a0ba942abc3a87590d7a4e0ccd86e4a06cf4`, fetched in
CI (never vendored).

Step 0 spike resolved on 2026-12-12: the manual `windows-spike.yml`
workflow (run 48925800358, windows-2022, V 0.5.3) reported
`cpp: PASS` and `sdk: PASS`. The working C++ pattern is the one from
V's own `project_with_cpp_code` test: precompile the shim with a C++
compiler, link it via `#flag @VMODROOT/<shim>.o`, force `-cc gcc`
(implicit `tcc` and a plain C compile of the generated file both fail
to provide the shim symbols), and add `#flag -lstdc++`. Runner
toolchain: mingw64 gcc/g++ and LLVM clang present, `cl` absent.
Pin `Microsoft.Web.WebView2` **1.0.4370.26** (latest stable on
2026-12-12; record the nupkg SHA-256 at vendor time).

## Context

The Linux backend (`vulpi/webview/webview_linux.v`) owns its GtkWindow,
keeps a heap `BridgeContext` as native callback `user_data`, injects
`bridge_script()` at document start, and adapts native messages through
the pure `handle_bridge_message` in `bridge.v`. `vulpi/window` is pure
logic with no native handle, and `vulpi/platform` already reports
`WebView2` for Windows. A Windows backend must therefore create its own
Win32 window, exactly as Linux creates its own GtkWindow.

## Decision (planned)

Use a small C++ shim, not direct COM vtable declarations from V. The
shim exposes flat `extern "C"` functions (`vulpi_wv2_create`, `navigate`,
`eval`, `set_title`, `close`, `run`) declared in a `.c.v` file like
`webview_linux.c.v`. Inside the shim, C++ uses WRL callbacks and
`ComPtr`-style refcounting plus UTF-16 to UTF-8 conversion.

Rejected alternative: hand-built vtables in V. `ICoreWebView2` vtable
indices are SDK-version sensitive, JS-to-native callbacks need COM
objects with correct `QueryInterface` and `AddRef`, and one ABI slip is
a crash instead of a typed `BackendError`.

Key APIs: `CreateCoreWebView2EnvironmentWithOptions`,
`CreateCoreWebView2Controller`, `AddScriptToExecuteOnDocumentCreated`,
`add_WebMessageReceived` (its args also give a real per-message origin,
fixing the Linux `TODO(bridge-origin)`), `ExecuteScript` for bridge
responses, `PostWebMessageAsJson` for future events, and
`ICoreWebView2Controller::put_Bounds` on `WM_SIZE`.

WebView2 creation is two chained async callbacks while Vulpi `create()`
is synchronous. The shim create function runs a nested message pump
until the controller callback fires or a timeout returns a typed
`BackendError` carrying the `HRESULT`. No public API break.

The shared bridge script hardcodes
`window.webkit.messageHandlers.vulpi.postMessage`. On WebView2, inject a
two-line adapter first (`window.webkit={messageHandlers:{vulpi:
{postMessage:s=>window.chrome.webview.postMessage(s)}}}`) ahead of the
unchanged bridge script. `bridge.v` and the wire format stay untouched.

## SDK and licensing

Fetch the pinned official `Microsoft.Web.WebView2` NuGet package in a
setup or CI step (exact version plus SHA-256), extract under
`vulpi/webview/thirdparty/webview2/<version>/`. Revision after the
first windows-2022 CI run: `WebView2LoaderStatic.lib` is MSVC-ABI only
(MSVC-mangled STL symbols, duplicate IID definitions) and cannot link
under mingw, so the shim loads `CreateCoreWebView2EnvironmentWithOptions`
dynamically from `WebView2Loader.dll`, which applications must ship
beside the executable. The
SDK is redistributable under Microsoft's WebView2 SDK license, not MIT;
keep Microsoft's license file with any vendored copy and never relicense
it under Vulpi's MIT license.

## File layout

- `vulpi/webview/webview_windows.c.v`: `$if windows` flags, shim header, `fn C.vulpi_wv2_*`
- `vulpi/webview/webview_windows_shim.h` and `.cpp`: all COM, WRL, Win32
  window proc, nested pump, UTF conversion; the only C++ in the repo
- `vulpi/webview/webview_windows.v`: `WindowsWebView` with `create_backend`,
  `attach_bridge`, and the same methods as `LinuxWebView`
- `vulpi/webview/webview_unsupported.v`: guard becomes `$if !linux && !windows`
- `examples/bridge-probe/main.v`: accept `WindowsWebView` too

## CI (windows-2022, headless)

1. Compile gate: add `vulpi/webview` to the Windows matrix after extracting the
   pinned NuGet package.
2. Unit tests: `v test vulpi/webview/` (pure tests already pass headless).
3. Runtime smoke: hidden HWND, `about:blank`, one bridge round-trip, exit 0
   under a 60 second timeout. Fail loudly; never silently skip.

## Top risks

1. Async creation deadlock against the synchronous contract: nested pump plus
   timeout and a CI smoke probe.
2. V's Windows C++ support excludes `tinyc` and `msvc` in its own cpp test:
   standardize on one compiler, forbid `tcc` here, spike this first.
3. Evergreen Runtime missing on older Windows: typed `BackendError` with the
   `HRESULT`; bootstrapper is an installer follow-up.
4. UTF-16 ownership bugs (the Windows twin of the Linux `g_free` clone bug):
   the shim converts to owning UTF-8, V clones before the shim frees; one
   documented owner per buffer.
5. STA threading and bounds/DPI: V entry points stay main-thread-only; the
   shim maps `WM_SIZE` to `put_Bounds` and `WM_DESTROY` to `PostQuitMessage`.

## Order

Compiler spike, shim skeleton (create and navigate), bridge round-trip,
`attach_bridge` parity, then CI tiers 1-3.
