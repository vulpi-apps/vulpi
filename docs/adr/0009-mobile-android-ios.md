# ADR 0009: Mobile (Android and iOS) design

Status: Architecture & Packaging Specified (`v0.17.0` in implementation); see
[docs/MOBILE_RESEARCH_AND_ARCHITECTURE.md](../MOBILE_RESEARCH_AND_ARCHITECTURE.md) and
[ADR-0012](0012-mobile-packaging-and-qr-dev.md)

## Context

Vulpi today ships desktop only. `vulpi.platform` (`platform/platform.v`)
knows only `linux`, `macos`, and `windows` in its `OS` enum; any other
target is `.unknown`, which supports no capability and has no webview
engine. `vulpi.webview.create` returns `UnsupportedError` from
`webview/webview_unsupported.v` on every non-desktop target, and no file
in this repo mentions Android or iOS. The maturity ceiling for this
stage is therefore a design, not an implementation.

### Toolchain probe (2026-12-12, this workstation)

All V invocations below were run one at a time under the workstation
rules (`pgrep -a -x v` empty before each run, `systemd-run --user
--scope -p MemoryMax=2G -p MemorySwapMax=0 env VJOBS=1`, V 0.5.3),
with a hello-world scratch file kept in `/tmp/vulpi-mobile-probe/`,
never in this repo. No SDK or NDK was installed.

- `v help build-c` lists `ios`, `android`, and `termux` among the
  less-regularly-tested `-os` targets. That is a code-generation
  target list, not evidence that this host can link a mobile binary.
- Host inventory: `ANDROID_HOME` and `ANDROID_SDK_ROOT` are unset,
  no `~/Android` or `/opt/android*` exists, and `sdkmanager`, `adb`,
  and `xcodebuild` are not on `PATH` (only host `clang` is).
- `v -os android -o /tmp/vulpi-mobile-probe/hello_android hello.v`
  failed (exit 1) with: `linking target android/amd64 from host
  linux/amd64 is not supported by the default C compiler; use -o
  file.c and compile it with a target toolchain`.
- `v -os ios -o /tmp/vulpi-mobile-probe/hello_ios hello.v` failed
  (exit 1) with the same message for `ios/amd64`.
- `v -os android -o hello_android.c hello.v` and `v -os ios -o
  hello_ios.c hello.v` both succeeded (exit 0). So V can emit C for
  both targets on this host, but the emitted C already calls
  platform runtime entry points (`__android_log_print` on Android,
  `WrappedNSLog` on iOS) that only a target toolchain/SDK can link.

Conclusion from the probe: the compiler front end is not the blocker;
the Android NDK and the Apple SDK/Xcode toolchain are, and both are
external to this repo and to this workstation today.

## Decision

Design Android and iOS as two new webview backends behind the
existing, already-frozen desktop contracts. No mobile-specific fork
of the runtime, capability, or IPC layers is created.

### Shared contracts to freeze now (backend-agnostic)

These surfaces are already platform-neutral in code and are frozen as
the mobile contract. A mobile backend implements them; it does not
redefine them.

- Runtime lifecycle: `vulpi.runtime` (`runtime/runtime.v`), covering the
  `Backend` interface (`create_window`/`destroy_window`), the
  `LifecycleState` machine (`.init` → `.running` → `.shutting_down`
  → `.stopped`), `App.run`/`shutdown`/`finish_shutdown`, command
  registration and `dispatch_command`, and `on_event`/`emit`. Mobile
  activity/view-controller lifecycle events must be mapped onto this
  state machine (for example pause/resume are events, not new states)
  rather than adding a parallel mobile lifecycle.
- Capability checks: `vulpi.capabilities` (`capabilities/capabilities.v`),
  enforcing deny-by-default `PermissionSet.check`/`check_at`/`check_path`,
  deny-overrides-allow, expiry, and the window/command/origin match.
  Mobile grants must use the same `Capability` struct; OS runtime
  permissions (for example Android runtime permissions or iOS usage
  prompts) are an additional platform gate, never a replacement for
  the capability check.
- IPC dispatch: `vulpi.ipc` (`ipc/ipc.v`), defining `Message{id, command,
  payload}`, `Router.dispatch` failing closed on empty or unknown
  commands, and `track`/`complete` id correlation. The bridge wire
  format `{"id": "...", "command": "...", "payload": "..."}` and the
  rule in `webview/bridge.v` that `handle_bridge_message` checks
  `PermissionSet.check` before `Router.dispatch` apply unchanged.
- WebView surface: `vulpi.webview` (`webview/webview.v`), defining `Config`
  and its `validate()`/URL scheme rules, the `WebView` interface
  (`navigate`, `eval`, `set_title`), the typed errors
  (`UnsupportedError`, `NoDisplayError`, `InvalidConfigError`,
  `BackendError`), the document-start `bridge_script_source`, the
  handler name `vulpi`, and the FFI boundary: V owns the value,
  main-thread-only calls, UTF-8 NUL-terminated strings that native
  code must not retain, and typed errors instead of aborts. A mobile
  "no display" case maps to the equivalent typed error (no attached
  activity/view), not a crash.
- Platform detection: `vulpi.platform.detect`/`supports_on`/
  `webview_engine_for` must grow `android`/`ios` cases explicitly.
  Until they do, mobile stays `.unknown` and deny-by-default, which
  is the correct fail-closed default for this design stage.

### Android path

- Rendering: the system Android WebView (Chromium-based) hosted in a
  single Activity, reached through JNI. V code stays on the C ABI
  side; a small JNI shim (C, with a Java/Kotlin Activity shell owned
  by the app template, not by the webview module) creates the
  `WebView`, registers the JS bridge, and forwards messages.
- JS bridge: Android has no `window.webkit.messageHandlers`. The
  injected `bridge_script_source` therefore needs one reviewed
  transport adaptation: post through the Android JavascriptInterface
  (for example `window.vulpiAndroid.postMessage(text)`) behind the
  same `window.__vulpi__.invoke/listen/emit` shape, with the same
  fixed JSON wire format. The native side must accept string bodies
  only, copy them synchronously, and hand them to the unchanged
  `handle_bridge_message`. Exposing a JavascriptInterface widens the
  page attack surface, so the interface object must expose exactly
  one post method and nothing else; that review is part of the spike,
  not assumed safe here.
- Toolchain (external): building anything linkable requires the
  Android NDK (target clang, sysroot, `__android_log_print` and the
  rest of the Android runtime) and the Android SDK (Activity shell,
  manifest, packaging). Neither is in this repo, neither is installed
  on the probe workstation, and installing them is out of scope.
- Packaging/signing (external): APK/AAB assembly, keystore custody,
  and Play signing are release-machine steps, analogous to the
  external signing custody in ADR 0008. This repo would at most emit
  the unsigned build inputs; it never holds a keystore.

### iOS path

- Rendering: `WKWebView` in a `UIViewController`, reusing the Darwin
  Objective-C shim pattern from ADR 0006: `webview/webview_darwin_shim.m`
  already creates a `WKWebView` with a `WKUserContentController`,
  registers `addScriptMessageHandler:name:@"vulpi"`, injects a
  `WKUserScript` at document start, drops non-string bodies, and
  `strdup`s string bodies for the V callback. The iOS shim reuses
  that handler/bridge code as-is; it replaces only the window half
  (`NSWindow`/`NSApplication` run loop) with `UIWindow`/
  `UIViewController`/`UIApplication` lifecycle glue.
- JS bridge: no change. WKWebView exposes the same
  `window.webkit.messageHandlers.vulpi` transport as macOS, so
  `bridge_script()` is injected unchanged, exactly as on Darwin.
- Toolchain (external): compiling and linking requires Xcode, the
  iOS SDK, and a macOS host. The probe host is Linux with no
  `xcodebuild`; per ADR 0006 the only Darwin compilation evidence in
  this project comes from macos CI runners. iOS work inherits that
  constraint: no local iOS build is claimed or possible here.
- Packaging/signing (external): provisioning profiles, code signing,
  `.app`/`.ipa` assembly, and App Store submission are external
  release steps under a human-owned Apple developer identity. This
  repo never holds a signing identity or profile.

## What is explicitly NOT claimed

- No APK, AAB, IPA, or `.app` has been produced, signed, or installed.
- No Android or iOS device, emulator, or simulator verification has
  run; no mobile backend file (`webview_android*`, `webview_ios*`)
  exists in this repo.
- No mobile lifecycle, rotation, safe-area, keyboard, deep-link, or
  background/resume behavior has been exercised or promised beyond
  the mapping rule stated above.
- The successful `-os android`/`-os ios` C generation in the probe
  is not an implementation claim: the generated C does not link on
  this host and calls target runtime symbols that were not resolved.
- Platform `supports_on` still returns false for mobile (via
  `.unknown`); no capability, webview engine, or `create` behavior
  changes in this stage.

## First implementation spike sequence

Each step is gated by the previous one; do not skip to packaging.

1. Platform enum spike: add `android`/`ios` to `platform.OS`,
   `detect()` (`$if android`/`$if ios`), `supports_on`, and
   `webview_engine_for` (`Android WebView` / `WKWebView`), with unit
   tests through the existing `supports_on`-style testable core.
   Desktop behavior must stay byte-identical.
2. iOS bridge-reuse spike (cheapest first proof): on a macos CI
   runner, textually include the Darwin shim's handler half in an
   iOS `.c.v` unit and prove `v -os ios -o file.c` plus an Xcode-side
   compile of a hello WKWebView shell. This validates shim reuse
   before any Android JNI work starts.
3. Android codegen spike: with an externally provided NDK, prove
   `v -os android` links a hello-world against the NDK clang, then
   decide the JNI shim ABI (create/destroy/navigate/eval/run/close,
   mirroring the Darwin `vulpi_darwin_*` names).
4. Bridge parity spike (both targets): one granted command returns
   real data and one ungranted command is denied through the
   unchanged `handle_bridge_message` path, mirroring the desktop
   bridge-probe evidence standard in STATUS.md.
5. Lifecycle spike: map Activity/view-controller pause, resume, and
   destroy onto `runtime` events and the existing state machine,
   including the teardown rule from ADR 0006 (remove the script
   message handler before releasing native state).
6. Only after steps 1–5: bundler packaging design for APK/AAB and
   `.app` inputs, with signing left external per this ADR and
   ADR 0008. A separate ADR records that decision.

## Current Scaffolding & Implementation Transition (`v0.17.0`)

- **Phase 1 (Landed on `main`):**
  - `platform/platform.v` includes `.android` and `.ios` in `platform.OS`, `$if android` /
    `$if ios` in `detect()`, and `webview_engine_for` (`Android WebView` / `WKWebView`).
  - `platform/mobile.v` freezes `AndroidJniContract` (single-method
    `vulpiAndroid.postMessage` `JavascriptInterface`, synchronous UTF-8 copy into
    `handle_bridge_message`) and `IosWkWebViewContract` (`WKUserContentController` handler
    `vulpi`, `for_main_frame_only`, Darwin shim reuse).
  - CI runs `v -os android -o ...c` and `v -os ios -o ...c` C-codegen checks.
- **Phase 2 (`v0.17.0` Target Architecture & Packaging):**
  - Comprehensive V `0.5.3` compiler, `vlib/`, and `vpm` research and the full Android JNI +
    iOS `WKWebView` architecture are recorded in
    [docs/MOBILE_RESEARCH_AND_ARCHITECTURE.md](../MOBILE_RESEARCH_AND_ARCHITECTURE.md).
  - Direct Android SDK/NDK APK packaging, iOS Simulator `.app` / `.ipa` packaging, pure-V
    ISO/IEC 18004 QR encoding, and the `vulpi dev` LAN QR distribution server are specified
    in [ADR-0012](0012-mobile-packaging-and-qr-dev.md) (fulfilling § 6 above).
  - Note on V `0.5.3` `$if` semantics: `$if darwin` evaluates to `false` on `-os ios`, and
    `*_darwin.*` files are excluded on iOS (`vlib/v/pref/pref.v`), so iOS uses dedicated
    `webview/webview_ios.v`, `webview/webview_ios.c.v`, and `webview/webview_ios_shim.m`
    while leaving `webview/webview_darwin_shim.m` untouched.
- **Explicit signing custody non-claim (preserved):** Private Play Store upload keystores
  and Apple Developer Distribution certificates/provisioning profiles remain strictly
  external human-custodied steps; CI verifies debug-signed `.apk`, iOS Simulator `.app`, and
  unsigned/ad-hoc `.ipa` artifacts without store credentials.

## Consequences

- App, JS SDK, and plugin code written against `runtime`,
  `capabilities`, `ipc`, and the `window.__vulpi__` bridge need no
  mobile fork, so desktop fixes keep applying to mobile by default.
- The first real mobile cost is toolchains and lifecycle glue, not
  Vulpi core code; scheduling must treat NDK/Xcode access and signing
  custody as external dependencies with human owners.
- Android's JavascriptInterface transport is the one deliberate
  bridge deviation and carries a security review obligation that
  iOS (identical WKWebView transport) does not.
- Until spike step 1 lands, mobile remains honestly level 2 here and
  `.unknown`/deny-by-default in code; nothing may advertise Android
  or iOS support in releases before device-level evidence exists.
