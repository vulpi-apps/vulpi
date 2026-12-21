# V Ecosystem Mobile Research & Vulpi Android/iOS Architecture

> **Status:** Authoritative Research & Architecture Reference (`v0.17.0`)
> **Compiler Baseline:** `vlang/v` `0.5.3` (`4446856e74ef128041009d756a0edbf8967a7130`)
> **Related ADRs:**
> - [ADR-0009 (Mobile Design)](adr/0009-mobile-android-ios.md)
> - [ADR-0012 (Mobile Packaging & QR Dev)](adr/0012-mobile-packaging-and-qr-dev.md)
> - [Ownership Matrix](OWNERSHIP_MATRIX.md)

---

## 1. Executive Summary

This document records grounded technical research across the V `0.5.3` compiler, `vlib/`,
`thirdparty/`, and the `vpm` ecosystem that shapes Android and iOS support in Vulpi. The
design achieves full mobile WebView parity behind Vulpi's frozen desktop contracts
(`runtime`, `capabilities`, `ipc`, `webview`, `platform`) while preserving:

1. **Pure-V Core & Zero Heavy Runtimes:** No Electron, Tauri, Rust, Go, or Bun in Vulpi's
   runtime or CLI.
2. **Zero Private Store Credentials:** Android builds use standard Android SDK/NDK tools
   with an ephemeral debug keystore; iOS Simulator `.app` and unsigned/ad-hoc `.ipa` builds
   run on `macos-15` CI without paid Apple Developer certificates or provisioning profiles.
3. **Top-Tier QR Dev UX:** A self-contained pure-V ISO/IEC 18004 QR code encoder paired with
   a pure-V `net.http.Server` LAN distribution server (`vulpi dev --target <target>`).
4. **Strict Ownership Boundaries:** Zero interference with `@medvednikov`'s 14 reserved
   desktop native capabilities and draft PRs.

---

## 2. V Compiler Mobile Target Behavior (`V 0.5.3`)

Inspection of `vlib/v/pref/pref.v`, `vlib/v/driver/driver.v`, `vlib/v/gen/c/`,
`vlib/builtin/`, and `thirdparty/` establishes exact compiler invariants for mobile.

### 2.1 Compile-Time `$if` Flags (`$if darwin` != `$if ios`)

In `vlib/v/pref/pref.v` (`comptime_flag_value`), target OS flags are mutually exclusive:

| V `$if` Flag | `true` for `-os` | `false` for `-os` |
|---|---|---|
| `$if macos` / `$if darwin` / `$if mac` | `macos` | `ios`, `linux`, `android`, `windows` |
| `$if ios` | `ios` | `macos`, `linux`, `android`, `windows` |
| `$if android` | `android` | `termux`, `linux`, `ios`, `macos` |
| `$if linux` | `linux` | `android`, `termux`, `ios`, `macos` |
| `$if posix` / `$if unix` | non-`windows` targets | `windows` |
| `$if bsd` | `macos`, `*bsd`, `dragonfly` | `ios`, `linux`, `android`, `windows` |

**Critical Consequence for Vulpi:**

- `$if darwin` is **false** on `-os ios`. Code guarded by `$if darwin` or placed in
  `*_darwin.v` / `*_darwin.c.v` is excluded from iOS builds.
- `webview/webview_unsupported.v` previously used `$if !linux && !darwin && !windows`.
  That guard matched both Android and iOS, returning `UnsupportedError`. It must be updated
  to `$if !linux && !darwin && !windows && !android && !ios`.

### 2.2 OS-Specific File Suffix Resolution

In `vlib/v/pref/pref.v` (`os_specific_suffixes` and `should_skip_file`), V resolves
platform-specific `.v` and `.c.v` files as follows:

- **`-os macos`:** includes `*_macos.v`, `*_darwin.v`, `*_nix.v` (excludes `*_ios.v`).
- **`-os ios`:** includes `*_ios.v`, `*_nix.v` (excludes `*_darwin.*` and `*_macos.*`).
- **`-os android`:** includes `*_android_outside_termux.v`, `*_android.v`, `*_nix.v`
  (excludes `*_linux.v` and `*_termux.v`).

Because `*_darwin.*` files are skipped on iOS and `*_linux.*` files are skipped on
Android, iOS requires dedicated `webview/webview_ios.v`, `webview/webview_ios.c.v`, and
`webview/webview_ios_shim.m`, while Android requires `webview/webview_android.v`,
`webview/webview_android.c.v`, and `webview/webview_android_jni.c`.

### 2.3 C Preprocessor Guards (`cross_target_c_condition`)

For portable C emission, `vlib/v/pref/pref.v` defines `cross_target_c_condition`:

- **`android`:** `(defined(__ANDROID__) && !defined(__TERMUX__))`
- **`ios`:** `defined(__ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__)` (Clang defines this
  macro from `-miphoneos-version-min` / `-mios-simulator-version-min` for both `iphoneos`
  and `iphonesimulator`).
- **`macos` / `darwin`:**
  `(defined(__APPLE__) && !defined(__ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__))`
- **`linux`:** `(defined(__linux__) && !defined(__ANDROID__))`

### 2.4 C Codegen & Cross-Compilation Behavior

1. **Direct Binary Linking Fails Cross-Host:** Calling `v -os android -o app hello.v` or
   `v -os ios -o app hello.v` from a Linux (or non-SDK) host fails in
   `vlib/v/driver/driver.v` with:
   `linking target <os>/<arch> from host <host_os>/<host_arch> is not supported by the
   default C compiler; use -o file.c and compile it with a target toolchain`.
2. **Emitting Target C Works Everywhere:** Calling `v -os android -o app.c ...` or
   `v -os ios -o app.c ...` succeeds on any host OS (`linux`, `macos`, `windows`) and
   exercises full V semantic checking, `$if` resolution, and C code generation.
3. **Emitted C Does Not Inline V Runtime Objects:** When emitting `.c` with `-o file.c`,
   V's precompiled host runtime objects (`gc.o`, `gc_boehm_helpers.o`, `ios.o`, etc.) are
   not bundled into the single `.c` file. The target linker stage (`bundler/android.v` and
   `bundler/ios.v`) must compile and link the required V runtime C/Objective-C sources
   directly against the target sysroot.
4. **Target Entry-Point & Logging Symbols:**
   - **Android (`vlib/v/gen/c/literal_output.v`, `vlib/builtin/android_print.c`):** Emitted
     C calls `__android_log_print` / `__android_log_vprint` (requiring `-llog`).
     `vlib/v/gen/c/fn.v` emits `int main(int argc, char** argv)` which assigns
     `g_main_argv = argv;` and guards `_vno_main_init_caller` on
     `if (g_main_argv == 0) { return; }`.
   - **iOS (`vlib/builtin/builtin_ios.c.v`, `thirdparty/ios/ios.m`):** `builtin_ios.c.v`
     declares `#flag ios @VEXEROOT/thirdparty/ios/ios.o` and `#flag ios -framework
     Foundation`, and emitted C calls `WrappedNSLog`. Importantly, `thirdparty/ios/ios.o` is
     **not** prebuilt in `vlang/v`; `thirdparty/ios/ios.m` must be compiled for the
     target iOS architecture/SDK (`iphoneos` or `iphonesimulator`).

### 2.5 Required V Runtime C/Objective-C Units

When compiling `vulpi_android.c` or `vulpi_ios.c` with target `clang`, the bundler must
compile and link these `@VEXEROOT` sources alongside the generated V C file:

| Source (`@VEXEROOT/...`) | Targets | Purpose |
|---|---|---|
| `thirdparty/libgc/gc.c` | Android, iOS | Boehm conservative garbage collector |
| `vlib/builtin/gc_boehm_helpers.c` | Android, iOS | V allocator wrappers (`v_gc_malloc`, etc.) |
| `vlib/builtin/android_print.c` | Android | `android_print` -> `__android_log_vprint` |
| `vlib/builtin/segfault_handler_nix.c` | Android, iOS | POSIX crash/backtrace signal handling |
| `vlib/os/execute_capture_nix.c` | Android, iOS | POSIX subprocess pipe capture helper |
| `vlib/os/posix_spawn_nix.c` | Android, iOS | POSIX `posix_spawn` process helper |
| `vlib/sync/thread_helper.c` | Android, iOS | `pthread` helpers for V `sync` / `spawn` |
| `thirdparty/ios/ios.m` | iOS | `WrappedNSLog` (`Foundation`) |
| `thirdparty/mbedtls/library/*.c` + `everest` | Android, iOS (TLS) | Pure-C TLS (`net.http`, `net.ssl`) |

When TLS/HTTP is imported, include `thirdparty/mbedtls/3rdparty/everest/library/` sources
(`everest.c`, `x25519.c`, `Hacl_Curve25519_joined.c`) with the corresponding `include` and
`library` search paths.

**Mandatory Boehm GC Preprocessor Flags:**

```text
-I@VEXEROOT/thirdparty/libgc/include
-I@VEXEROOT/thirdparty/stdatomic/nix
-DGC_THREADS=1 -DTHREAD_LOCAL_ALLOC=1 -DALL_INTERIOR_POINTERS=1
-DGC_BUILTIN_ATOMIC=1 -DUSE_MMAP=1 -DUSE_MUNMAP=1 -DHANDLE_FORK=1
-DV_GCBOEHM_NATIVE
```

On Android, add `-DNO_GETCONTEXT=1` (Bionic libc lacks `<ucontext.h>` `getcontext` across
older NDK API levels). On iOS, **split the compiler mode**:

- Compile `vulpi_ios.c` (which textually `#include`s `webview/webview_ios_shim.m`) and
  `thirdparty/ios/ios.m` with **`-x objective-c`** (manual retain/release, no `-fobjc-arc`).
- Compile `gc.c` and all `.c` V runtime units with **`-x c`** so Clang does not treat C
  runtime sources as Objective-C.

---

## 3. `vlib/` & `vpm` Ecosystem Audit

### 3.1 `vlib/sokol/sapp` & `os.read_apk_asset` (`NativeActivity` Conflict)

- `vlib/sokol/sapp/sokol_main_android.c` intercepts Android startup via
  `sokol_main(int argc, char *argv[])` for `android.app.NativeActivity` (`ANativeActivity`),
  and `vlib/os/os_android_outside_termux.c.v` (`os.read_apk_asset`) calls
  `C.sapp_android_get_native_activity()`.
- **Why Vulpi Rejects `sokol` / `NativeActivity`:** `android.webkit.WebView` is a Java View
  widget requiring a standard `android.app.Activity` (`Looper` on UI thread, `ViewGroup`
  layout, `WebViewClient`, `@JavascriptInterface`). `NativeActivity` provides no Java
  `WebView` host without an EGL/View-root workaround and collides with `sokol_main`.
- **Vulpi Solution:** Vulpi never imports `sokol` and avoids `os.read_apk_asset`. Instead,
  `bundler/android.v` compiles `vulpi_android.c` as a JNI shared library (`libvulpi_app.so`)
  with `-shared -fPIC -Dmain=vulpi_v_main`. Java `VulpiActivity.onCreate()` calls
  `nativeInit()`, which invokes `vulpi_v_main(1, argv)` with a non-null
  `char *argv[] = {"vulpi", NULL}` so `g_main_argv` and `os.args` initialize safely.

### 3.2 `vlib/net/http/server.v` (LAN Dev Server)

- Pure-V HTTP/1.1 server (`http.Server`) supporting a custom `http.Handler` interface
  (`handle(Request) Response`), ephemeral port binding (`:0`), non-blocking background
  `spawn`, and clean shutdown via `stop()` / `close()`.
- Ideal for `vulpi dev --target ...` without introducing Node, Go, or Python sidecars.

### 3.3 `vlib/compress/szip/szip.v` (Pure-V ZIP Packaging)

- Pure-V ZIP reader/writer built on `compress.deflate` and `hash.crc32` (replacing the
  legacy C `miniz` wrapper, with built-in zip-bomb `Limits`).
- Ideal for packaging iOS `.ipa` archives (`Payload/<Name>.app/...`) in `bundler/ios.v` and
  inspecting `.apk`/`.ipa` contents in tests without relying on an external `zip` binary.

### 3.4 QR Code Generation Gap (`vlib/` & `vpm`)

- `vlib/encoding/` contains `ascii85`, `base32`, `base58`, `base64`, `binary`, `cbor`,
  `cose`, `csv`, `cwt`, `elf`, `hex`, `html`, `iconv`, `ini`, `leb128`, `protobuf`,
  `punycode`, `txtar`, `utf16`, `utf32`, `utf8`, `vorbis`, and `xml`. **There is no QR
  encoder in `vlib`**.
- Existing `vpm` packages (`carlosqsilva/vqrcode`, linking `librsvg` + `cairo`; `watzon/qrv`,
  wrapping C `libqrencode`) pull native C shared libraries that break Vulpi's portable CLI
  release binaries (`linux-musl`, `darwin`, `windows`).
- **Decision:** Implement a self-contained **pure-V ISO/IEC 18004 QR Code encoder** in
  `cmd/vulpi/qr.v` (Byte mode, Versions 1–20, ECC Levels L/M, GF(256) Reed-Solomon error
  correction, all 8 mask penalty evaluations, explicit error on payload overflow, Unicode
  half-block terminal art `▀▄█ `, pure-ASCII fallback, and SVG output).

### 3.5 Android Packaging Tooling (`vab` vs Direct SDK/NDK Orchestration)

- `vlang/vab` proves the end-to-end `-os android` + NDK `clang` + `aapt2` + `d8` +
  `apksigner` flow.
- However, taking a runtime `vpm` dependency on `vab` would couple `vulpi` CLI release
  binaries to `vab` internals and require `v install vab` on user machines.
- **Decision:** `bundler/android.v` directly orchestrates standard Android SDK/NDK CLI tools
  (`clang`, `javac`, `aapt2`, `d8`, `zipalign`, `apksigner`, `keytool`, `adb`) using
  deterministic in-process manifests and Java sources. `vulpi doctor` checks these SDK/NDK
  tools as `optional: true`.

---

## 4. Android WebView + JNI Architecture

### 4.1 Component Layout

- `webview/webview_android.v`: Implements `WebView`, `BridgeHost`, `ClosableWebView`,
  `RunnableWebView`, `HtmlLoader`, `EvalResultHost`, `EventEmitterHost`, and
  `DisplayBackendHost` (`'android'`).
- `webview/webview_android.c.v`: Declares `fn C.vulpi_android_*` and
  `#flag android -llog -landroid`, including `webview_android_jni.c`.
- `webview/webview_android_jni.c`: JNI exports under `Java_dev_vulpi_runtime_VulpiBridge_`
  (`nativeInit`, `nativePostMessage`, `nativeSchemeRequest`, `nativeShouldOverrideUrl`,
  `nativeOnLifecycle`, `nativeDispatchMain`) and C-to-Java UI marshaling
  (`vulpi_android_eval`, `vulpi_android_navigate`, `vulpi_android_dispatch_main`).
- Generated Java shell (`bundler/android.v`): `VulpiActivity.java` + `VulpiBridge.java`.

### 4.2 Single-Method `@JavascriptInterface` & ES5 Bridge

Per ADR-0009 and `platform/mobile.v` (`AndroidJniContract`), `VulpiBridge.java` exposes
**exactly one** `@JavascriptInterface` method:

```java
@JavascriptInterface
public void postMessage(String raw) {
    if (raw == null || raw.isEmpty()) {
        return;
    }
    final String origin = this.currentOrigin;
    nativePostMessage(this.nativeHandle, raw, origin, true);
}
```

In `webview/webview.v`, `bridge_script_source` remains strictly ES5-compatible (supporting
Android API 24+ WebViews without `?.` or `eval`):

1. Primary transport uses `window.webkit.messageHandlers.vulpi.postMessage(...)` (Linux,
   macOS, iOS).
2. Fallback transport checks
   `window.vulpiAndroid && typeof window.vulpiAndroid.postMessage === "function"` and calls
   `window.vulpiAndroid.postMessage(JSON.stringify(message))`.
3. **Opaque Origin Handling for `vulpi://`:** Android `WebViewClient.shouldInterceptRequest`
   treats custom `vulpi://` URLs as non-standard schemes where `window.origin === "null"`.
   The ES5 origin guard in `bridge_script_source` permits installation when
   `window.vulpiAndroid` is present, `window === window.top`, and
   `window.location.protocol === "vulpi:"` (or a registered custom scheme), while still
   blocking `"null"` origins on subframes or untrusted documents.
4. Native responses settle pending JS `Promise` entries via
   `webview.eval(bridge_response_script(outcome))`, posted to the Android UI thread via
   `Activity.runOnUiThread` / `Handler(Looper.getMainLooper())`.

### 4.3 Security & Threading Invariants on Android

1. **Never Call `webView.getUrl()` from `JavaBridge`:** `JavaBridge` runs on Chromium's
   private background thread; calling `webView.getUrl()` from a non-UI thread throws
   `RuntimeException` or deadlocks. Instead, `VulpiWebViewClient.onPageStarted` and
   `doUpdateVisitedHistory` update `volatile String currentTopOrigin` / `currentTopUrl` on
   the UI thread, and `JavaBridge` reads the `volatile` snapshot lock-free.
2. **Frame Isolation (`frame_token` + CSP):** Because `addJavascriptInterface` binds
   `vulpiAndroid` globally across all frames without a native `WKFrameInfo`, Vulpi enforces:
   - Default `Content-Security-Policy` including `frame-ancestors 'none'` on `vulpi://app/`
     responses unless `allow_subframe_origins` is configured.
   - Top-frame-only `evaluateJavascript` bridge injection in `onPageStarted` carrying a
     per-view secret `frame_token` (`BridgeContext.frame_token`).
   - `shouldOverrideUrlLoading` rejecting untrusted subframe navigation when
     `!cfg.allow_remote_navigation && cfg.allow_subframe_origins.len == 0`.
3. **Boehm GC Thread Registration (`webview_android_jni.c`):** Threads spawned by Android
   (`JavaBridge`, WebView IO `shouldInterceptRequest` thread) are **not** created via
   `GC_pthread_create`. Any JNI function entering V GC-managed memory must either:
   - Guard entry with `!GC_thread_is_registered()` -> `GC_get_stack_base(&sb)` +
     `GC_register_my_thread(&sb)` and matching `GC_unregister_my_thread()` on exit, **or**
   - Copy UTF-8 bytes synchronously in pure C (`GetStringUTFChars` / `ReleaseStringUTFChars`)
     and marshal onto the UI/GC-registered thread before allocating V strings.
4. **Non-Blocking `run()`:** Because `VulpiActivity` runs Android's `Looper` on the UI
   thread, `AndroidWebView.run()` is a non-blocking no-op so `vulpi_v_main` returns cleanly
   to `VulpiActivity.onCreate()`.

### 4.4 Custom URI Schemes & Navigation Guard

- `shouldInterceptRequest(WebView, WebResourceRequest)` forwards `(uri, method, range)` to
  `C.vulpi_android_scheme_request` -> `resolve_native_protocol_request`, returning a
  `WebResourceResponse` with status (`200`, `206`, `400`, `404`, `416`, `503`), reason
  phrase, MIME type, security/CORS/CSP headers, and byte/file `InputStream`.
- `shouldOverrideUrlLoading` delegates to `C.vulpi_android_nav_policy` ->
  `check_navigation_frame(...)`, failing closed on external URLs when
  `allow_remote_navigation == false`.

---

## 5. iOS `WKWebView` + `UIViewController` Architecture

### 5.1 Component Layout

- `webview/webview_ios.v`: Implements `WebView`, `BridgeHost`, `ClosableWebView`,
  `RunnableWebView`, `HtmlLoader`, `EvalResultHost`, `EventEmitterHost`,
  `DisplayBackendHost` (`'ios'`), and `ContentRuleHost`.
- `webview/webview_ios.c.v`: Gated strictly on `$if ios`,
  `#flag ios -framework UIKit -framework WebKit -framework Foundation`, textually including
  `webview_ios_shim.m`.
- `webview/webview_ios_shim.m`: Dedicated iOS Objective-C shim (manual retain/release, no
  ARC), leaving `webview/webview_darwin_shim.m` untouched so macOS CI cannot regress.

### 5.2 Bridge, Scheme Handler, and UIKit Run Loop Seam

- **JS Bridge:** `WKWebViewConfiguration` configures `WKUserContentController` with
  `addScriptMessageHandlerWithReply:handler contentWorld:[WKContentWorld pageWorld]
  name:@"vulpi"` and `WKUserScript` (`WKUserScriptInjectionTimeAtDocumentStart`,
  `forMainFrameOnly`). Synchronous `+result` / `-error` replies and async `DispatchQueue`
  completion match macOS Darwin semantics identically.
- **Custom URI Schemes:** `WKURLSchemeHandler` serves `vulpi://` and `cfg.custom_schemes`,
  including `vulpi_ios_stream_range` via `pread` for `O(1)`-RAM `206 Partial Content`
  streaming.
- **Navigation & Inspector:** `WKNavigationDelegate` + `WKUIDelegate` enforce
  `check_navigation_frame` and popup denial; `debug` / `automation` sets
  `webView.inspectable = YES` on iOS 16.4+ (`respondsToSelector:@selector(setInspectable:)`).
- **Run Loop Seam (`UIApplicationMain`):** On iOS,
  `UIApplicationMain(0, NULL, nil, @"VulpiIosAppDelegate")` never returns until termination.
  To keep user `main()` identical across desktop and mobile:
  1. `vulpi_ios_create(...)` stages the pending WebView configuration/callbacks in static
     shim state (or attaches immediately if `UIWindow` is already live).
  2. `vulpi_ios_run(...)` starts `UIApplicationMain`, whose
     `application:didFinishLaunchingWithOptions:` creates `UIWindow` +
     `VulpiIosViewController` + `WKWebView`, loads the initial `url` / HTML, and signals
     ready.
  3. On iOS Simulator CI (`xcrun simctl`), probe mode (`VULPI_IOS_HEADLESS_EXIT_MS` or
     automation marker) allows automated launch verification without human interaction.
- **Teardown (ADR-0006 Rule):** `close()` calls `removeScriptMessageHandlerForName:` and
  clears delegates/context pointers before releasing `WKWebView` / `UIViewController`.

---

## 6. Platform Capabilities, Lifecycle Mapping & QR-Code Dev UX

### 6.1 `platform/` & `runtime/` Integration

- **`platform/platform.v`:** Once mobile backends land, `supports_on(os, .webview)` returns
  `true` and `renderer_capabilities_for(os, .system_webview)` reports `available: true`,
  `supports_custom_protocol: true`, `supports_per_frame_origin: true`, and
  `supports_devtools: true` for `.android` and `.ios`. Desktop-only capabilities
  (`.multi_window`, `.tray`, `.shell`, `.filesystem`, `.clipboard`, `.notifications`) remain
  `false` on `platform.supports_on` (mobile API gating remains governed by
  `capabilities.PermissionSet`).
- **`platform/mobile.v` & `runtime/webview_backend.v`:** `MobileLifecycleEvent`
  (`.on_create`, `.on_start`, `.on_resume`, `.on_pause`, `.on_stop`, `.on_destroy`,
  `.on_low_memory`) maps onto `App.emit` (`mobile:pause`, `mobile:resume`,
  `mobile:low_memory`) and `App.shutdown` without altering `runtime.LifecycleState`.
- **Desktop-Only Plugin Fallbacks:** `plugins/confinement/confinement_fallback.v`,
  `plugins/idle/idle_fallback.v`, and `plugins/osinfo/osinfo.v` ensure `-os android` and
  `-os ios` compile cleanly with fail-closed mobile behavior.

### 6.2 QR-Code Dev Installation (`vulpi dev --target <android|ios|ios-sim>`)

1. **LAN IPv4 Detection:** Resolves the host's outbound LAN IPv4 address by opening an
   unconnected UDP socket `connect` to `192.0.2.1:9` (TEST-NET-1; sends zero packets) and
   reading `getsockname()`, falling back to `127.0.0.1` in offline CI sandboxes. Never
   emits `0.0.0.0` in a QR payload.
2. **Token-Gated `http.Server` (`cmd/vulpi/dev_mobile.v`):**
   - `GET /` and `GET /install?token=<t>`: responsive HTML install page with artifact
     download and SHA-256 checksum.
   - `GET /app.apk`: streams the debug-signed APK
     (`application/vnd.android.package-archive`, `Content-Length`, `Content-Disposition`).
   - `GET /app.ipa` & `GET /manifest.plist`: serves the `.ipa` and Apple OTA manifest
     (`text/xml`).
   - `GET /status.json`: returns `app_id`, `version`, `target`, `build_seq`, and `sha256` for
     live-reload polling.
3. **Apple `itms-services://` HTTPS Constraint:** Apple iOS OTA installation via
   `itms-services://?action=download-manifest&url=...` strictly rejects plain `http://` URLs
   and untrusted self-signed certificates. For local LAN HTTP (`http://<lan-ip>:<port>`), the
   iOS install page presents direct `.ipa` sideload instructions (AltStore / Apple
   Configurator / Xcode Devices) and automatic `xcrun simctl` installation for
   `--target ios-sim`, while still serving `/manifest.plist` when fronted by a trusted HTTPS
   tunnel.
4. **Plan-Only JSON Mode (`--json`):** Computes deterministic host, port, `install_url`,
   `qr_payload`, and `qr_ascii` without binding sockets or requiring NDK/Xcode, enabling
   fast host-only CI verification.

---

## 7. Security Invariants & `@medvednikov` Ownership Boundaries

1. **Ownership Matrix Preserved:** No files or APIs are added to compete with
   `@medvednikov`'s 14 reserved desktop capabilities (`tray`, `menu`, `dialogs`,
   `clipboard`, `notifications`, `shortcuts`, `sidecar`, `sql`, `secure_storage`,
   `deep_links`, `autostart`, `single_instance`, `window_bounds`, `file_drop`).
2. **Existing Public Interfaces Unchanged:** `webview.Config` field order, `@[params]`
   defaults, `webview.WebView` methods, and `window.__vulpi__.emit(event, payload)` wire
   semantics remain intact.
3. **Fail-Closed Capability Gate:** Every mobile bridge message still passes through
   `handle_bridge_message` -> `PermissionSet.check` -> `ipc.Router.dispatch`.
4. **External Release Signing Custody (ADR-0008 / ADR-0009):** Neither Play Store upload
   keys nor Apple Distribution certificates are ever stored in the repository or CI; CI
   verifies real debug-signed `.apk`, iOS Simulator `.app`, and unsigned/ad-hoc `.ipa`
   artifacts without private credentials.

---

## 8. Store Signing, F-Droid Reproducible Builds & Physical-Device Matrix

### 8.1 Android Release Signing & F-Droid Reproducible FOSS Path

Configure Android release signing and F-Droid reproducibility in `vulpi.config.json`:

```json
{
  "mobile": {
    "android": {
      "application_id": "dev.vulpi.myapp",
      "abis": ["arm64-v8a", "x86_64"],
      "keystore_env": "VULPI_ANDROID_KEYSTORE",
      "key_alias": "upload",
      "play_app_signing": true,
      "reproducible_foss": true
    }
  }
}
```

- **Google Play Store (Play App Signing):** Set `play_app_signing: true`, supply your upload
  keystore via `keystore_path` or `keystore_env` (`VULPI_ANDROID_KEYSTORE`,
  `VULPI_ANDROID_KEYSTORE_PASS`, `VULPI_ANDROID_KEY_ALIAS`, `VULPI_ANDROID_KEY_PASS`), and build
  with `vulpi bundle --format aab` or `vulpi build --target android --release`.
- **F-Droid / FOSS Reproducible Builds:** Set `reproducible_foss: true`. Vulpi validates that zero
  proprietary Google/Firebase permissions are declared and normalizes all ZIP Local File Header
  and Central Directory timestamps (`normalize_zip_timestamps`) to DOS epoch
  (`1980-01-01 00:00:00`) before `zipalign` and `apksigner`.

### 8.2 iOS Release Signing & TestFlight / App Store Distribution

Configure iOS release signing in `vulpi.config.json`:

```json
{
  "mobile": {
    "ios": {
      "bundle_id": "dev.vulpi.myapp",
      "team_id": "TEAM123456",
      "signing_identity": "Apple Distribution: Example Org (TEAM123456)",
      "provisioning_profile": "profiles/appstore.mobileprovision",
      "export_method": "app-store",
      "upload_testflight": true
    }
  }
}
```

- `provisioning_profile` is automatically staged into `<Name>.app/embedded.mobileprovision`.
- `validate_ios_release_signing()` enforces `team_id` for `app-store` / `upload_testflight`
  exports and produces deterministic `codesign`, `xcrun altool --upload-app`, and
  `xcrun notarytool submit` command plans without storing Apple credentials in the repo.

### 8.3 Physical-Device Verification Checklist

#### Android (ARM64 + x86_64)

- [x] Cold launch on physical ARM64 Android device with `-arch arm64` V codegen and GC thread
  registration (`#186`).
- [x] WebView IPC bridge round-trip and custom-scheme asset loading on physical ARM64 hardware
  (`#186`).
- [x] Activity destroy and clean process exit preventing relaunch crash (`#187`).
- [ ] Physical device verification across Android System WebView versions (110+, 125+, 135+).
- [ ] Custom URL scheme deep-link launch (`onNewIntent`) and cold-start intent payload delivery.
- [ ] Runtime permission prompts (`camera`, `geolocation`, `notifications`) and denial/re-request
  flows.
- [ ] UnifiedPush distributor registration (`ntfy` / `NextPush`) and RFC 8291 encrypted push
  receipt.

#### iOS (Physical iPhone / iPad)

- [x] iOS Simulator (`macos-26` `simctl`) live bridge, `osinfo`/`power`/`connectivity`/`haptics`/
  `share`/`biometrics`/`permissions`, safe-area CSS, and `openURL` deep links (`ci.yml`).
- [ ] Signed `.ipa` sideload / TestFlight install on physical iPhone and iPad (`arm64`).
- [ ] Physical WKWebView safe-area insets (Dynamic Island / notch / home indicator) and
  orientation changes.
- [ ] Universal / custom URL scheme deep links from Safari and Messages.
- [ ] Runtime permission prompts (`camera`, `geolocation`, `notifications`, `biometrics`) on
  physical device.
- [ ] APNs device token registration and background/foreground remote push notification delivery.

