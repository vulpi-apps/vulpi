# ADR-0012: Mobile Packaging (APK, iOS Simulator .app, .ipa) and QR Dev Server

- **Status:** Accepted (Architecture & Packaging Design for `v0.17.0`)
- **Date:** 2026-12-15
- **Supersedes / Extends:** [ADR-0009](0009-mobile-android-ios.md) § 6

## Context

ADR-0009 established the core mobile runtime and WebView bridge contracts (`AndroidJniContract`,
`IosWkWebViewContract`, unchanged `vulpi.runtime` / `vulpi.capabilities` / `vulpi.ipc` layers)
and deferred bundler packaging design until the toolchain and runtime spikes were specified.

Research across the V `0.5.3` compiler, `vlib/`, and `vpm` (recorded in
[docs/MOBILE_RESEARCH_AND_ARCHITECTURE.md](../MOBILE_RESEARCH_AND_ARCHITECTURE.md)) surfaced
four packaging and developer-experience constraints:

1. `v -os android -o <file>` and `v -os ios -o <file>` refuse direct cross-linking
   (`vlib/v/driver/driver.v`), requiring `-o <file>.c` followed by explicit compilation of
   V's runtime C/Objective-C sources (`gc.c`, `gc_boehm_helpers.c`, `android_print.c`,
   `ios.m`, `mbedtls`, etc.) against the target SDK/NDK.
2. `vlib/sokol/sapp` and `os.read_apk_asset` assume `android.app.NativeActivity`, which
   conflicts with `android.webkit.WebView` inside a standard `android.app.Activity`.
3. `vlib/encoding/` contains no QR code encoder, and `vpm` QR packages (`carlosqsilva/vqrcode`,
   `watzon/qrv`) introduce native C dependencies (`librsvg` + `cairo`, `libqrencode`)
   incompatible with Vulpi's zero-dependency portable CLI release binaries.
4. CI and local development must produce and verify real mobile artifacts (debug-signed `.apk`,
   iOS Simulator `.app`, unsigned/ad-hoc `.ipa`) and QR-code dev installation without private
   Play Store or Apple Developer signing custody (ADR-0008 / ADR-0009).

## Decision

### 1. Direct Android SDK/NDK Orchestration (`bundler/android.v`)

Rather than taking a runtime `vpm` dependency on `vlang/vab`, `bundler/android.v` directly
orchestrates standard Android SDK/NDK tools:

- **Deterministic Project Generation:** Emits `AndroidManifest.xml` (reverse-DNS `bundle_id`,
  `minSdkVersion`, `targetSdkVersion`, orientation, `usesCleartextTraffic="false"` in release
  and enabled only when LAN dev HMR is active), `VulpiActivity.java`, `VulpiBridge.java`
  (single `@JavascriptInterface public void postMessage(String)`), layout resources, and
  launcher icons.
- **Native Shared Library (`lib/<abi>/libvulpi_app.so`):**
  1. Emits C via `v -os android [-prod] -o <stage>/vulpi_android.c <entry>`.
  2. Compiles `vulpi_android.c`, `webview/webview_android_jni.c`, and V's runtime C sources
     (`thirdparty/libgc/gc.c`, `vlib/builtin/gc_boehm_helpers.c`,
     `vlib/builtin/android_print.c`, `vlib/builtin/segfault_handler_nix.c`,
     `vlib/os/execute_capture_nix.c`, `vlib/os/posix_spawn_nix.c`,
     `vlib/sync/thread_helper.c`, plus `thirdparty/mbedtls/` when TLS/HTTP is used) using
     NDK `clang -shared -fPIC -Dmain=vulpi_v_main -llog -landroid` (`-DNO_GETCONTEXT=1`).
- **DEX & APK Assembly:** Compiles Java with `javac` (`-source 11 -target 11`), dexes with
  `d8`, compiles/links resources with `aapt2`, aligns with `zipalign -p 4`, and signs via
  `apksigner`.
- **Keystore Policy:** Release builds read an external keystore path from
  `VULPI_ANDROID_KEYSTORE` (never stored in the repo). Development/CI builds auto-generate an
  ephemeral debug keystore via `keytool -genkeypair` under
  `target/mobile/android/debug.keystore` (gitignored).
- **`--format aab`:** Invokes external `bundletool` when present on `PATH`, or fails closed
  with `AndroidBuildError`.

### 2. iOS Simulator `.app` & Unsigned/Ad-Hoc `.ipa` Packaging (`bundler/ios.v`)

On macOS hosts with Xcode (`macos-15` CI), `bundler/ios.v` handles both `ios-sim` (`ios-app`)
and `ios` (`ipa`):

- **Compiler Mode Split:** Because `v -os ios -o <stage>/vulpi_ios.c` textually `#include`s
  `webview/webview_ios_shim.m`:
  - Compile `vulpi_ios.c` and `@VEXEROOT/thirdparty/ios/ios.m` with **`-x objective-c`**
    (manual retain/release, without `-fobjc-arc`).
  - Compile `thirdparty/libgc/gc.c` and V's C runtime units with **`-x c`** and Boehm GC
    flags.
  - Link with `xcrun --sdk <iphonesimulator|iphoneos> clang -framework UIKit -framework
    WebKit -framework Foundation`.
- **iOS Simulator (`ios-app`):** Generates `Info.plist`
  (`CFBundleSupportedPlatforms=iPhoneSimulator`), stages `<Name>.app/` with executable and
  `resources/dist/`, and applies ad-hoc `codesign --force --sign -`.
- **Device Package (`ipa`):** Compiles against `iphoneos` (`arm64`), stages
  `Payload/<Name>.app/`, applies optional ad-hoc signing (`-`), and writes
  `<name>-<version>.ipa` using pure-V `vlib/compress/szip` (zero external `zip` binary).
- **Non-macOS Fail-Closed:** Invoking iOS builds on Linux/Windows returns an explicit
  `IosBuildError`.

### 3. Pure-V ISO/IEC 18004 QR Code Encoder (`cmd/vulpi/qr.v`)

Implement a zero-dependency pure-V QR encoder inside `cmd/vulpi/qr.v`:

- Supports Byte mode across Versions 1–20 with ECC Levels L and M, GF(256) Reed-Solomon
  error-correction coding, and all 8 mask pattern penalty evaluations.
- Returns an explicit typed error on payload overflow instead of truncating.
- Provides Unicode half-block terminal rendering (`▀▄█ `), pure-ASCII (`#`/` `) fallback, and
  deterministic SVG output.

### 4. Token-Gated Mobile Dev Server (`cmd/vulpi/dev_mobile.v`)

`vulpi dev --target <android|ios|ios-sim> [--port <n>] [--host <ip>] [--no-qr] [--json]`:

- **LAN IPv4 Resolution:** Uses a non-sending UDP socket `connect` to `192.0.2.1:9` +
  `getsockname()` when `--host` is omitted, falling back to `127.0.0.1` offline (never
  emitting `0.0.0.0` in QR payloads).
- **HTTP Distribution (`vlib/net/http.Server`):** Serves token-gated `/install?token=<t>`,
  `/app.apk`, `/app.ipa`, `/manifest.plist`, and `/status.json` (`build_seq`, `sha256`,
  `app_id`, `version`), plus automatic `adb` / `xcrun simctl` installation when a connected
  device/simulator is present.
- **Apple OTA Honesty:** Apple's `itms-services://` OTA installer requires trusted HTTPS. On
  local LAN HTTP, `/install` presents direct `.ipa` sideload guidance alongside
  `/manifest.plist` (usable behind an HTTPS tunnel).
- **Plan-Only `--json`:** Outputs `install_url`, `qr_payload`, and `qr_ascii`
  deterministically without binding sockets or requiring NDK/Xcode.

### 5. Schema & Doctor Extensions

- Extend `schemas/v1/vulpi.config.schema.json` (`build.target`: `android`, `ios`, `ios-sim`;
  `bundleConfig.formats`: `apk`, `aab`, `ios-app`, `ipa`; `resourceEntry.os`: `android`,
  `ios`; `mobile.android.abis` & `permissions`) and parse `VulpiMobileConfig` in
  `cmd/vulpi/config.v`.
- Add `optional: true` SDK/NDK/Xcode checks to `vulpi doctor` (`cmd/vulpi/doctor.v`) so
  desktop `vulpi doctor` exit status remains `0` when mobile toolchains are absent.

## Consequences

- **Positive:** Portable zero-dependency `vulpi` CLI binaries gain full QR-driven mobile
  development and CI-verifiable `.apk` / `.app` / `.ipa` packaging without `vpm` C-library
  dependencies or private store credentials.
- **Negative / Trade-offs:** Pure-V QR encoding and direct SDK/NDK orchestration live inside
  `vulpi` and must track future Android SDK build-tool CLI changes (`aapt2`, `d8`,
  `apksigner`).
- **Non-Claims:** Play Store upload keys, Apple Distribution certificates, and App Store
  provisioning profiles remain strictly external human-custodied steps (ADR-0008 / ADR-0009).
