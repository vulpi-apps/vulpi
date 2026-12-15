# External Audit Readiness

Vulpi has **not** undergone an independent third-party security audit. This document summarizes
the threat model and proposes a scope so that a future audit can start quickly and be effective.
It is a preparation aid, not a claim of assurance.

## 1. System Summary

Vulpi is a cross-platform desktop app framework written in V. A native host process embeds an
OS-native WebView (WebKitGTK on Linux, WKWebView on macOS, WebView2 on Windows). Web content
talks to the host over an authenticated IPC bridge. Host capabilities (filesystem, HTTP, opener,
sidecars, updater, and so on) are exposed through plugins gated by a deny-by-default capability
manifest. See [ADR-0004](adr/0004-capabilities-ipc.md) and
[`docs/SECURITY_POSTURE.md`](SECURITY_POSTURE.md).

## 2. Assets and Trust Boundaries

| Asset                                   | Why it matters                                           |
|:----------------------------------------|:---------------------------------------------------------|
| User files and OS resources             | Targets of a compromised or malicious web content        |
| Host process privileges                 | Escalation from web content to native code               |
| Update channel and signing keys         | Supply-chain compromise of every installed app           |
| Sidecar executables                     | Arbitrary code execution if path or integrity is bypassed|
| Framework release artifacts             | Supply-chain compromise of developers                    |

Trust boundaries:

1. Web content (untrusted or partially trusted) to host IPC bridge.
2. Host to OS (filesystem, network, process spawn).
3. Host to sidecar processes (confined child processes).
4. Application to update server and update artifacts.
5. Developer machine and CI to released artifacts (build, sign, publish).

## 3. Threat Model Summary

| Threat                                                        | Primary controls                                              |
|:--------------------------------------------------------------|:--------------------------------------------------------------|
| Malicious page or injected frame calls privileged commands    | Capability manifest, per-webview bridge tokens, origin checks, navigation filter |
| Bridge spoofing from iframes or opaque origins                | Token sealing, main-frame enforcement per platform            |
| Path traversal and symlink escape through custom scheme or fs | Scoped roots, traversal rejection, symlink containment        |
| SSRF and DNS rebinding through the HTTP plugin                | Allowlist, HTTPS requirement, address checks                  |
| Sidecar abuse or sandbox escape                               | Registered absolute paths, SHA-256 verification, env clearing, Landlock/seccomp, Seatbelt, Job Objects |
| Malicious or downgraded update                                | Ed25519 manifest signature, anti-downgrade, digest verification, atomic swap |
| Compromised CI or release pipeline                            | Pinned actions, SLSA provenance, SBOM, signed releases, least-privilege workflows |
| Memory-safety bugs in C/ObjC/C++ shims                        | Fuzzing, CodeQL, minimal shim surface                         |

Out of scope threats (documented limits): a fully compromised OS or kernel, vulnerabilities in
the platform WebView engines themselves, and signing-key custody in applications built with
Vulpi.

## 4. Proposed Audit Scope

Priority 1 (security-critical, owned by code owners; see [`.github/CODEOWNERS`](../.github/CODEOWNERS)):

- `webview/`: bridge scripts and token handling, navigation filter, custom scheme handler,
  platform shims (`*_shim.*`, native headers).
- `capabilities/`: manifest parsing, evaluation, grants, TTL and scope checks.
- `ipc/`: envelope parsing, routing, request correlation, bounds checks.
- `updater/`: signature verification, version and channel checks, download, swap and rollback.
- `plugins/sidecar/` and `plugins/confinement/`: spawn path, argument handling, platform
  confinement policies.

Priority 2:

- `plugins/fs/`, `plugins/http/`, `plugins/opener/`, `plugins/oauth/`, `plugins/storage/`.
- Plugin SDK trust boundary (`plugins/plugins.v`, `plugins/adapters/`).
- Release and CI pipeline (`.github/workflows/`, `bin/`), npm package staging in the JS
  distribution repository.

Out of scope for a first audit: examples, documentation site, mobile targets (compile
scaffolding only, see [ADR-0009](adr/0009-mobile-android-ios.md)).

## 5. Materials to Provide Auditors

- Architecture and design: ADRs in [`docs/adr/`](adr/).
- Existing evidence: [`docs/SECURITY_POSTURE.md`](SECURITY_POSTURE.md), test suites,
  fuzz harnesses in [`fuzz/`](../fuzz/), CI workflow definitions.
- Build instructions with the pinned V compiler commit (see `ci.yml`).
- Prior internal review remediation list (section 3 of the posture document).

## 6. Readiness Checklist

- [x] Deny-by-default design documented in ADRs.
- [x] Adversarial and fuzz tests in CI for the priority 1 areas.
- [x] Static analysis (CodeQL, Zizmor) and supply-chain scoring (Scorecard) in CI.
- [x] Coordinated disclosure policy ([`SECURITY.md`](../SECURITY.md)).
- [x] Code owner review path for security-sensitive code.
- [ ] Second active maintainer with review rights on security-sensitive paths.
- [ ] Branch protection requiring code owner review on the default branch.
- [ ] Private vulnerability reporting enabled on every repository.
- [ ] Published security advisory history (none to date).
- [ ] Third-party audit commissioned and findings tracked publicly.
