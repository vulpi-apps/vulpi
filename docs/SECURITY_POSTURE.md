# Vulpi Security Posture

This document describes Vulpi's security architecture, what is **enforced and verified in CI
today**, why Vulpi's footprint and performance characteristics do not come at the expense of
security boundaries, and the honest status of external security audits.

Every claim below links directly to the enforcing implementation, test suite, or GitHub Actions
workflow so security-conscious developers can inspect the evidence directly.

---

## 1. Enforced and CI-Tested Security Controls

### Runtime & Framework Controls (`vulpi-apps/vulpi`)

All unit, adversarial, and fuzz tests below execute on every pull request and push to `main`
via [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) (in both default and `--prod`
modes on Linux, plus cross-platform suites on macOS and Windows) through
[`bin/test`](../bin/test).

| Control Area                                | Enforcement Model                                                                                                                                                                                                                                                                                                    | Design Reference                                                                     | Automated Test Coverage                                                                                                                                                                                                       |
|:--------------------------------------------|:---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|:-------------------------------------------------------------------------------------|:------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **Deny-by-default capabilities**            | Per-window/command/origin permission checks; explicit `deny` overrides `allow`; TTL expiry; scoped path checks; dynamic grants scoped per webview                                                                                                                                                                    | [ADR-0004](adr/0004-capabilities-ipc.md)                                             | [`capabilities/capabilities_test.v`](../capabilities/capabilities_test.v), [`capabilities/grants_test.v`](../capabilities/grants_test.v), [`capabilities/capabilities_fuzz_test.v`](../capabilities/capabilities_fuzz_test.v), [`capabilities/capabilities_property_test.v`](../capabilities/capabilities_property_test.v) |
| **IPC routing & bridge anti-spoofing**      | Unknown commands fail closed; request/response correlation by ID; per-webview bridge token verification rejecting forged tokens and nested iframe spoofing; binary envelope bounds & fuzzing                                                                                                                         | [ADR-0004](adr/0004-capabilities-ipc.md)                                             | [`ipc/ipc_test.v`](../ipc/ipc_test.v), [`ipc/ipc_fuzz_test.v`](../ipc/ipc_fuzz_test.v), [`ipc/ipc_property_test.v`](../ipc/ipc_property_test.v), [`webview/isolation_adversarial_test.v`](../webview/isolation_adversarial_test.v)                                                     |
| **WebView navigation, CSP & custom scheme** | Navigation filter blocks unauthorized custom schemes, `blob:`, `data:`, `srcdoc`, subframes, and popups; on Linux, WebKitGTK does not report the target frame of a navigation action, so unproven frames are evaluated as both main-frame and sub-frame and any difference is enforced in the response phase with WebKit's reliable `is_main_frame_main_resource` (requests to such URLs may still be issued, but the response is never rendered); `vulpi://` scheme fails closed (`503`) until ready; encoded path traversal rejected; Range DoS bounds; WebSocket/WebRTC/DNS-prefetch/content rules tested                                                   | [ADR-0002](adr/0002-renderer-strategy.md), [ADR-0003](adr/0003-linux-webview-ffi.md) | [`webview/isolation_adversarial_test.v`](../webview/isolation_adversarial_test.v), [`webview/subframe_test.v`](../webview/subframe_test.v), [`webview/protocol_test.v`](../webview/protocol_test.v), [`webview/webview_fuzz_test.v`](../webview/webview_fuzz_test.v), [`webview/webview_property_test.v`](../webview/webview_property_test.v)                   |
| **Scoped filesystem & symlink containment** | Root-scoped filesystem access; rejects empty roots, `..` traversal, and symlink escapes outside allowed roots                                                                                                                                                                                                        | [ADR-0004](adr/0004-capabilities-ipc.md)                                             | [`plugins/fs/fs_test.v`](../plugins/fs/fs_test.v), [`plugins/fs/fs_fuzz_test.v`](../plugins/fs/fs_fuzz_test.v)                                                                                                                |
| **HTTP SSRF & allowlist enforcement**       | Empty allowlist denies all; HTTPS required outside localhost; rejects embedded credentials and URL fragments; SSRF and DNS-rebinding protection; streaming byte caps; header redaction                                                                                                                               | [ADR-0004](adr/0004-capabilities-ipc.md)                                             | [`plugins/http/http_test.v`](../plugins/http/http_test.v), [`plugins/http/http_fuzz_test.v`](../plugins/http/http_fuzz_test.v)                                                                                                |
| **OS-level process confinement & sidecars** | Fail-closed confinement policy using Landlock LSM + seccomp-bpf (Linux `x86_64` and `aarch64`; fails closed on unsupported architectures) + process groups + `close_range` + `setrlimit` on Linux, Seatbelt SBPL profiles on macOS, and Win32 Job Objects / restricted tokens on Windows; sidecars require registered absolute paths, reject NUL args, verify SHA-256, and clear inherited env | [ADR-0011](adr/0011-process-confinement.md)                                          | [`plugins/confinement/confinement_test.v`](../plugins/confinement/confinement_test.v), [`plugins/sidecar/sidecar_test.v`](../plugins/sidecar/sidecar_test.v)                                                                  |
| **Interactive PTY terminal (`plugins/terminal`)** | Deny-by-default command allowlist (`allow_default_shells: false`), shell metacharacter rejection, resolved `allowed_cwd_roots` containment, blocked loader/shell env keys (`LD_*`, `DYLD_*`, `BASH_ENV`, `ENV`, `IFS`, `PROMPT_COMMAND`), bounded session/write/scrollback/chunk limits, per-window session ownership, process-group SIGTERM/SIGKILL teardown, and `RTLD_NOW` + absolute-path-only `VULPI_WITTY_VT_LIB` dynamic loading for `libwitty-vt` (with built-in pure-V fallback). 12 capability-gated `terminal.*` IPC commands (`#312`, `#321`, `#322`) | [`plugins/terminal/terminal.v`](../plugins/terminal/terminal.v), [`plugins/adapters/terminal_adapters.v`](../plugins/adapters/terminal_adapters.v) | [`plugins/terminal/terminal_test.v`](../plugins/terminal/terminal_test.v), [`plugins/adapters/terminal_adapters_test.v`](../plugins/adapters/terminal_adapters_test.v), [`plugins/adapters/command_contract_test.v`](../plugins/adapters/command_contract_test.v) |
| **Plugin SDK trust boundary**               | `PluginHost` strips undeclared capabilities from `PluginContext`, preserves all `deny` rules, and fails closed on `trusted: false` plugins under default `TrustPolicy.strict_trusted`                                                                                                                                | [ADR-0010](adr/0010-plugin-sdk-trust-boundary.md)                                    | [`plugins/plugins_test.v`](../plugins/plugins_test.v), [`plugins/adapters/adapters_fuzz_test.v`](../plugins/adapters/adapters_fuzz_test.v)                                                                                    |
| **Signed updater verification**             | Ed25519 manifest signature verification (RFC 8032 known-answer tested) over version, SHA-256 digest and channel (platform, architecture, URL and expiry are not signed; see Known limitations), anti-downgrade version check, HTTPS-only URLs, SHA-256 artifact digest verification, max-bytes cap, and atomic swap with crash rollback                                                                                     | [ADR-0008](adr/0008-signed-updater.md)                                               | [`updater/updater_test.v`](../updater/updater_test.v)                                                                                                                                                                         |

**Linux WebView sandbox and permissions:** `webview.sandbox_status()` reports when the WebKitGTK
web process sandbox is disabled (`WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS`, missing or unusable
`bwrap`), `Config.require_sandbox` refuses to start in that state, and every web permission request
(camera, microphone, geolocation, and so on) is denied unless an explicit
`webview.permission.<kind>` capability grants it for the requesting origin. See
[`WEBVIEW_SANDBOX_AND_PERMISSIONS.md`](WEBVIEW_SANDBOX_AND_PERMISSIONS.md); tests live in
[`webview/permissions_test.v`](../webview/permissions_test.v) and
[`webview/sandbox_test.v`](../webview/sandbox_test.v).

### CI, Static Analysis, and Supply-Chain Controls

| Control                                           | Scope                                                                                                                                                                                                                                                                       | Implementation                                                                                                                      |
|:--------------------------------------------------|:----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|:------------------------------------------------------------------------------------------------------------------------------------|
| **CodeQL SAST**                                   | C/C++ FFI targets (traced via V + GCC), JavaScript/TypeScript, and GitHub Actions                                                                                                                                                                                           | [`.github/workflows/codeql.yml`](../.github/workflows/codeql.yml) (and matching workflow in `vulpi-apps/js`)                        |
| **OpenSSF Scorecard**                             | Continuous supply-chain hygiene scoring with SARIF upload to GitHub Code Scanning                                                                                                                                                                                           | [`.github/workflows/scorecard.yml`](../.github/workflows/scorecard.yml) (and matching workflow in `vulpi-apps/js`)                  |
| **Workflow & repo linting (Zizmor + MegaLinter)** | Detects workflow injection, excessive permissions, unpinned actions, and secret/config issues                                                                                                                                                                               | [`.github/workflows/mega-linter.yml`](../.github/workflows/mega-linter.yml), [`.github/zizmor.yml`](../.github/zizmor.yml)          |
| **40-character Action SHA pinning**               | All GitHub Actions are pinned to immutable 40-char commit SHAs and audited across the org                                                                                                                                                                                   | Enforced by `vulpi-apps/conformance` (`check_repo_standards.py`)                                                                    |
| **SLSA Build Provenance & CycloneDX SBOM**        | Release binaries ship with `SHA256SUMS`, CycloneDX 1.5 SBOM, and GitHub Artifact Attestations (`actions/attest-build-provenance`); `@vulpi-apps/*` npm packages publish via OIDC Trusted Publishing with `--provenance` and are tested under `npm install --ignore-scripts` | [`.github/workflows/release.yml`](../.github/workflows/release.yml) and `vulpi-apps/js` `.github/workflows/release-npm.yml`         |
| **Pinned external binary & compiler hashes**      | V compiler commit SHA is pinned in CI and release workflows; Windows WebView2 SDK `.nupkg` is SHA-256 verified before extraction                                                                                                                                            | [`.github/workflows/ci.yml`](../.github/workflows/ci.yml), [`.github/workflows/release.yml`](../.github/workflows/release.yml)      |
| **Verified downstream packaging**                 | Homebrew tap and AUR packages take checksums only from the signed `SHA256SUMS` and re-verify every archive (Sigstore bundle + SLSA provenance via `cosign` / `gh attestation verify`) before opening an update PR; the AUR source package builds with the same pinned V commit (`V_PIN`) as releases. The release job dispatches `new-release` to the packaging repos| [`.github/workflows/release.yml`](../.github/workflows/release.yml), `vulpi-apps/homebrew-tap`, `vulpi-apps/aur-package`            |
| **GitHub Repository Security**                    | Secret Scanning, Push Protection, Dependabot Alerts, Dependabot Security Updates, and weekly Dependabot version updates                                                                                                                                                     | Enabled on `vulpi-apps/vulpi`, `vulpi-apps/js`, and `vulpi-apps/conformance`; [`.github/dependabot.yml`](../.github/dependabot.yml) |

---

## 2. Why Vulpi's Size, Disk, and Speed Optimizations Do NOT Weaken Security

A common and healthy skepticism when evaluating lightweight desktop frameworks is: *"If the
binary is ~20–50x smaller than Electron and starts faster, what security checks were removed?"*

Vulpi's size and speed come from **architecture and compilation choices**, not from removing
runtime security checks:

1. **OS-native WebViews instead of a bundled Chromium binary:**
   - Vulpi delegates rendering to the operating system's native WebView (WebKitGTK 4.1 on
     Linux, WKWebView on macOS, Edge WebView2 on Windows) rather than shipping a ~150+ MB copy
     of Chromium and Node.js inside every application.
   - This reduces bundle size and disk footprint dramatically while keeping browser-engine
     security updates aligned with the host OS security update channel (Linux distro security
     updates, macOS Software Update, Windows Update) rather than requiring every app to
     rebuild and redistribute a patched browser engine. The flip side is that Vulpi does not
     currently enforce a minimum engine version, so the effective patch level is whatever the
     host provides (see Known limitations).
2. **Ahead-of-time native host code via the V compiler:**
   - The host process compiles directly to native machine code without a bundled JavaScript
     server runtime in the host process.
   - None of Vulpi's security enforcement is compiled out in `--prod` builds:
     [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs the full test suite,
     including capability, IPC, adversarial WebView isolation, filesystem symlink, HTTP SSRF,
     confinement, and Ed25519 updater tests, in **both** default and `--prod` modes.
3. **Zero Node.js host exposure & `--ignore-scripts` JS packaging:**
   - Web content runs inside the WebView with deny-by-default IPC capabilities; it does not
     have ambient Node.js or OS filesystem access.
   - In `vulpi-apps/js`, native CLI binaries are staged and SHA-256 verified at build time and
     verified in CI under `npm/pnpm/yarn/bun` with `--ignore-scripts` so no postinstall
     scripts execute on developer machines.

---

## 3. Recent Internal Adversarial Hardening (`v0.16.8+`)

Prior to any external firm audit, an internal adversarial security review identified and
remediated the following issues, each paired with automated CI regression tests:

| Finding                                                                                             | Remediation                                                                                                                                                                                                                                         | Merged PR / Commit                                                    | Regression Tests                                                                                                         |
|:----------------------------------------------------------------------------------------------------|:----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|:----------------------------------------------------------------------|:-------------------------------------------------------------------------------------------------------------------------|
| **Opener `open_with` & Windows exec launch (C-1)**                                                  | Fail-closed host allowlist (`OpenerConfig.allowed_open_with`, default empty); rejects executable/script extensions (`.exe`, `.bat`, `.cmd`, `.ps1`, `.vbs`, `.js`, `.msi`, `.hta`, `.scr`, `.lnk`, `.pif`, `.cpl`) in `opener.open_path` on Windows | [`vulpi#63`](https://github.com/vulpi-apps/vulpi/pull/63) (`fc6d113`) | [`plugins/opener/opener_test.v`](../plugins/opener/opener_test.v)                                                        |
| **Bridge `Object.prototype.toJSON` hijacking (H-1)**                                                | Linux and Windows bridge wrappers serialize sealed envelopes via primitive-only `__json(__str(...))` concatenation instead of passing an object literal containing `__tok`                                                                          | [`vulpi#63`](https://github.com/vulpi-apps/vulpi/pull/63) (`fc6d113`) | [`webview/bridge_test.v`](../webview/bridge_test.v)                                                                      |
| **Linux opaque-origin sandboxed iframe bypass (H-2)**                                               | `wrap_linux_bridge_script` refuses to seal opaque-origin frames (`window.origin === "null"`) and `unwrap_linux_bridge_message` validates `__vulpi_o`                                                                                                | [`vulpi#63`](https://github.com/vulpi-apps/vulpi/pull/63) (`fc6d113`) | [`webview/bridge_test.v`](../webview/bridge_test.v)                                                                      |
| **Windows WebView2 subframe navigation filter (H-3)**                                               | Hooks `ICoreWebView2::add_FrameNavigationStarting` (`is_main_frame = 0`) into `check_navigation_frame`                                                                                                                                              | [`vulpi#63`](https://github.com/vulpi-apps/vulpi/pull/63) (`fc6d113`) | [`webview/webview_windows_shim.cpp`](../webview/webview_windows_shim.cpp)                                                |
| **Custom protocol traversal fail-closed (H-4)**                                                     | Rejects `..`, `%2e%2e`, and NUL bytes with HTTP `400` before invoking custom protocol handlers                                                                                                                                                      | [`vulpi#63`](https://github.com/vulpi-apps/vulpi/pull/63) (`fc6d113`) | [`webview/protocol_test.v`](../webview/protocol_test.v)                                                                  |
| **Directory grant write escalation (H-5)**                                                          | Splits `.dir_read` from `.dir_read_write` so dropped folders and read-only dialogs never grant `.write`                                                                                                                                             | [`vulpi#63`](https://github.com/vulpi-apps/vulpi/pull/63) (`fc6d113`) | [`capabilities/grants_test.v`](../capabilities/grants_test.v), [`webview/file_drop_test.v`](../webview/file_drop_test.v) |
| **Darwin subframe IPC, Linux pre-clone cap, CSPRNG fail-closed & PS1 hygiene (M-2, M-4, L-2, L-4)** | Enforces `frameInfo.isMainFrame` on macOS, `vstrlen` cap before clone on Linux, CSPRNG fail-closed token generation, and CR/LF/NUL rejection in Windows swap plans                                                                                  | [`vulpi#63`](https://github.com/vulpi-apps/vulpi/pull/63) (`fc6d113`) | [`webview/webview_test.v`](../webview/webview_test.v), [`updater/updater_test.v`](../updater/updater_test.v)             |
| **Windows `.cmd`/`.bat` CLI launcher override (M-6)**                                               | Rejects `.cmd`/`.bat` in `VULPI_CLI_BINARY` on Windows and removes `shell: true` spawn fallback                                                                                                                                                     | [`js#24`](https://github.com/vulpi-apps/js/pull/24)                   | `vulpi-apps/js` `test/cli.test.mjs`                                                                                      |

---

### Published GitHub Security Advisories (`v0.22.3`)

Vulpi has **6 published GitHub Security Advisories** (all disclosed on 2026-12-25, affecting
versions through `0.22.2` and fixed in [`v0.22.3`](../CHANGELOG.md#0223---2026-12-24)).
Advisory publication reflects transparent vulnerability tracking and does **not** constitute an
independent third-party security audit (see section 5).

| Advisory | Severity | Affected Range | Summary | Remediation PR / Release |
|:---------|:---------|:---------------|:--------|:-------------------------|
| [`GHSA-m47c-4h64-9fqv`](https://github.com/vulpi-apps/vulpi/security/advisories/GHSA-m47c-4h64-9fqv) | medium | `>= 0.15.0, <= 0.22.2` | HTTP error messages can leak signed-URL credentials | [`vulpi#290`](https://github.com/vulpi-apps/vulpi/pull/290) (`fd2b364`), `v0.22.3` |
| [`GHSA-9cc6-384h-mh9p`](https://github.com/vulpi-apps/vulpi/security/advisories/GHSA-9cc6-384h-mh9p) | medium | `>= 0.20.0, <= 0.22.2` | A TLS response cut without `close_notify` is reported as complete | [`vulpi#290`](https://github.com/vulpi-apps/vulpi/pull/290) (`fd2b364`), `v0.22.3` |
| [`GHSA-hwxq-jvp9-xrgc`](https://github.com/vulpi-apps/vulpi/security/advisories/GHSA-hwxq-jvp9-xrgc) | medium | `>= 0.20.0, <= 0.22.2` | Security settings in `vulpi.config.json` are accepted but not applied | [`vulpi#289`](https://github.com/vulpi-apps/vulpi/pull/289), `v0.22.3` |
| [`GHSA-g6px-gcp9-8vv6`](https://github.com/vulpi-apps/vulpi/security/advisories/GHSA-g6px-gcp9-8vv6) | medium | `>= 0.20.0, <= 0.22.2` | WebView security guards can be reported active without proof | [`vulpi#291`](https://github.com/vulpi-apps/vulpi/pull/291) (`2f343df`), `v0.22.3` |
| [`GHSA-2h25-6q33-48w8`](https://github.com/vulpi-apps/vulpi/security/advisories/GHSA-2h25-6q33-48w8) | low | `>= 0.15.0, <= 0.22.2` | Symlink race between validation and open when serving files from scheme handlers | [`vulpi#291`](https://github.com/vulpi-apps/vulpi/pull/291) (`2f343df`), `v0.22.3` |
| [`GHSA-xcv9-4vm8-vwx5`](https://github.com/vulpi-apps/vulpi/security/advisories/GHSA-xcv9-4vm8-vwx5) | low | `>= 0.15.0, <= 0.22.2` | Seccomp filter omits the architecture check on unsupported machines | [`vulpi#290`](https://github.com/vulpi-apps/vulpi/pull/290) (`fd2b364`), `v0.22.3` |

Note: As of this reconciliation, the GitHub advisory metadata records `first_patched_version`
as unset on the entries above even though the fixes landed in `v0.22.3` (see
[`CHANGELOG.md`](../CHANGELOG.md#0223---2026-12-24)).

### Recent Scope Additions for Audit Review (`v0.25.0+`)

- **`plugins/terminal` (introduced in [`#312`](https://github.com/vulpi-apps/vulpi/pull/312),
  Witty `0.0.17` C11 ABI upgrade in [`#321`](https://github.com/vulpi-apps/vulpi/pull/321) and
  [`#322`](https://github.com/vulpi-apps/vulpi/pull/322)):** adds cross-platform PTY spawning,
  dynamic `libwitty-vt` loading (`VULPI_WITTY_VT_LIB`), and 12 capability-gated `terminal.*` IPC
  commands (`spawn`, `write`, `resize`, `snapshot`, `kill`, `list`, `engine_info`, `search`,
  `selection`, `memory_usage`, `format`, `kitty_graphics`).
- **Streaming binary IPC, HTTP/2 ALPN, and automation test bridge
  ([`#306`](https://github.com/vulpi-apps/vulpi/pull/306)):** adds `ipc/binary_stream.v`,
  `webview/binary_stream.v` (bounded channels, temp-file spooling, off-UI-thread pump with cancel
  cleanup), HTTP/2 HPACK/ALPN framing in `plugins/http`, and loopback macOS `WKWebView` test
  bridge `automation/bridge_driver.v` (stripped in `-prod` builds unless
  `-d vulpi_allow_automation` is set).
- **Advanced WebView options, cookies, downloads, `window.open`, and multi-webview
  ([`#308`](https://github.com/vulpi-apps/vulpi/pull/308)):** adds `initialization_scripts`,
  `proxy_url`, `incognito`, non-writable `window.__vulpi__` hardening, explicit non-wildcard
  cookie capabilities (`require_explicit_cookie_capability`), download filename sanitization and
  deny-by-default untrusted origins, host-answered `on_new_window`, and `ChildWebview` /
  `MultiWebviewHost` with isolated per-child capabilities.

---

### Default CSP and trusted origins

- `webview.default_csp_header` uses `script-src 'self' vulpi:` (no `'unsafe-inline'`). Styles
  still allow `'unsafe-inline'` because UI toolkits commonly set `style` attributes at runtime.
  The framework itself does not inject inline `<script>` into app documents; the bridge is
  installed as a user script, which is not subject to page CSP.
- Opt-out: set `Config.csp` to `webview.legacy_inline_csp_header` (weaker; inline scripts run) or
  to a custom policy with nonces/hashes. Prefer moving inline scripts into same-origin files.
- Apps that load a document from an origin they control (for example `http://127.0.0.1:<port>`)
  declare it in `Config.trusted_origins`. Only `https://` and loopback `http://` origins without
  credentials, path, query or fragment are accepted. For those documents the effective CSP is
  installed as `<meta http-equiv="Content-Security-Policy">` at document start (top frame only;
  `frame-ancestors` is dropped because meta policies ignore it) and, if `content_rules_json` is
  empty, `default_child_frame_block_rules_json()` is installed. A server that can send a real CSP
  header should still do so; the meta policy applies to content parsed after it is inserted.

---

## 4. Known Limitations (being addressed)

The items below are gaps between the controls described above and a stronger guarantee. Each
is tracked in a public issue and is being addressed; entries are removed as the fixes land.

| Limitation | Current behavior | Tracking |
|:-----------|:-----------------|:---------|
| **No external audit** | No third-party security audit has been performed (see section 5). | [#142](https://github.com/vulpi-apps/vulpi/issues/142) |

---

## 5. Honest Status of External Audits & Known Boundaries

- **Third-party audit status (pre-1.0):** Vulpi has **not yet undergone a paid third-party
  security firm audit**. Current security assurance rests on open-source inspection, the
  automated unit/adversarial/fuzz test suites listed above, CodeQL, OpenSSF Scorecard, Zizmor,
  and SLSA OIDC build provenance.
- **Project maturity:** Vulpi is a young, pre-1.0 project with a small maintainer team (two
  effective maintainers at the time of writing). Six public GitHub Security Advisories have been
  published (see section 3); advisory publication is separate from independent third-party
  audit assurance. Treat the controls above as evidence of engineering intent and test coverage,
  not as a substitute for an independent audit. The scope we propose for one is in
  [`AUDIT_READINESS.md`](AUDIT_READINESS.md).
- **Governance and process:** Reporting, response targets, and disclosure are defined in
  [`SECURITY.md`](../SECURITY.md); security release, backport, and patch-release stability rules
  are in [`SECURITY_RELEASE_POLICY.md`](SECURITY_RELEASE_POLICY.md). Security-sensitive paths
  are listed in [`.github/CODEOWNERS`](../.github/CODEOWNERS); the review requirement is only
  enforced when branch protection requires code owner review.
- **Known boundaries and maturity notes:**
  - **Updater key custody:** Ed25519 signature verification is implemented and unit-tested
    (`updater/updater_test.v`), while offline signing key custody and release-time manifest
    signing remain the responsibility of the consuming application's release pipeline (see
    [ADR-0008](adr/0008-signed-updater.md)). Manifest format v2 additionally signs `url`,
    `platform`, `arch`, `issued_at` and `expires_at` and is verified with `verify_signed_with`
    (rejects expired, future-dated and wrong-target manifests; legacy v1 only when
    `allow_legacy` is set); see the ADR amendment for key custody guidance (HSM/KMS or CI OIDC).
  - **Mobile targets:** Android and iOS targets are currently C-codegen compile-scaffolding
    only and are not device-verified (see [ADR-0009](adr/0009-mobile-android-ios.md)).
  - **WebView engine patches:** Because Vulpi uses OS-native WebViews, WebView CVE remediation
    depends on the end user's OS keeping WebKitGTK / WKWebView / WebView2 up to date.
- **Independent review & responsible disclosure:**
  - We welcome independent security reviews, bug reports, and hardening PRs.
  - Please report security vulnerabilities privately via **GitHub Security Advisories** on the
    affected repository, following the organization's security policy at
    [`vulpi-apps/.github/SECURITY.md`](https://github.com/vulpi-apps/.github/blob/main/SECURITY.md).
