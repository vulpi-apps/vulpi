---
name: vulpi-security
description: >-
  Security review and hardening checklist for Vulpi desktop apps — auditing
  vulpi.capabilities.json least-privilege scopes, IPC origin/frame-token and
  navigation_filter plus CSP, symlink-safe FS operations, sidecar confinement
  (Landlock/Seccomp/Seatbelt/Win32), open_with allowlists, and Ed25519 updater
  manifests.
---

# Vulpi Security Review & Hardening Checklist

Use this skill to audit a Vulpi desktop application before release, during PR
review, or at the end of a framework migration. Report every finding with file
path, line number, severity, and concrete remediation.

## 1. Capability Manifest (`vulpi.capabilities.json`)

- **Least privilege**: every entry must bind specific `command`, `window`, and
  `origin` values. Flag wildcard commands (`*`) or overly broad origins.
- **Dev-origin leakage**: ensure `http://localhost:*` dev origins are excluded
  from production capability sets.
- **Schema compliance**: verify `$schema` points to
  `https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json` and
  `npx vulpi check .` passes with zero warnings.
- **Path scopes**: check that `check_path` / `check_path_at` rules restrict reads
  and writes to app data or explicitly user-selected directories.

## 2. IPC Origin, Frame Tokens, Navigation & CSP

- **Origin & frame boundary**: confirm `webview.attach_view_bridge` binds the
  exact expected `window` and `origin`, and that untrusted subframes or external
  pages cannot invoke privileged commands.
- **Navigation filter**: verify `webview.Config.navigation_filter` is configured
  when the app loads external links or custom schemes, denying unexpected
  top-level navigations, `blob:`, `data:`, `javascript:`, and `vbscript:` targets.
- **Content Security Policy**: enforce a strict CSP on bundled HTML and custom
  protocol responses (the default no longer allows inline scripts; avoid `unsafe-inline` / `unsafe-eval`, including `webview.legacy_inline_csp_header`, in production; declare app-controlled http(s) origins in `Config.trusted_origins`).
- **Raw URI custom schemes**: if `CustomSchemeOptions{ allow_raw_uri: true }` is
  used, audit the handler for path traversal (`..`), null bytes, percent-encoding
  bypasses, and strict host/path validation.

## 3. Symlink-Safe Filesystem & Media Grants

- **Use `vulpi.plugins.fs`**: flag raw `os.read_file` / `os.write_file` calls on
  user-supplied paths that bypass Vulpi's path-containment and symlink checks.
- **Canonicalization & TOCTOU**: verify paths are resolved against an allowed
  root directory and reject symlinks escaping the boundary.
- **Media streaming (`asset://`)**: ensure `webview.AssetRegistry` only serves
  explicitly granted paths via `GrantRegistry` rather than arbitrary disk paths.

## 4. Sidecar Confinement (OS Sandboxing)

For any bundled executable launched through `vulpi.plugins.sidecar`:

- Confirm `vulpi.plugins.confinement.ConfinementPolicy` is enabled and tuned to
  the minimum filesystem, network, and resource limits required:
  - **Linux**: Landlock filesystem rules + Seccomp syscall filter + `rlimit`.
  - **macOS**: Seatbelt (SBPL) sandbox profile.
  - **Windows**: Job Object limits / restricted token / AppContainer.
- Never pass unsanitized user strings to a shell (`sh -c`, `cmd /c`, PowerShell);
  always pass explicit argument arrays (`[]string`).
- Verify sidecar binaries are resolved from trusted bundle paths and checked
  against expected target triples (no PATH hijacking).

## 5. External Opener (`open_with`) Allowlists

- Audit all uses of `vulpi.plugins.opener` (`open_url`, `open_path`).
- Confirm `allowed_open_with` is explicitly configured when `open_with` is used;
  the default empty list must fail closed so untrusted inputs cannot launch
  arbitrary executables.
- Validate URL schemes before calling `open_url` (allow `https:` / `mailto:` as
  needed; reject `file:`, `ms-msdt:`, or executable extensions on Windows).

## 6. Ed25519 Auto-Updater & Supply Chain

- **Signature verification**: confirm updates are validated with
  `updater.verify_signed_with` / `updater.verify_manifest_json_with` using pinned
  Ed25519 public keys and a `VerifyPolicy` (channel, `current_platform()`,
  `current_arch()`, optional `max_validity_sec`), on v2 manifests that sign the
  url, platform, arch and expiry. Flag `allow_legacy: true` and the unbound v1
  `verify_manifest_json` path as findings.
- **HTTPS-only endpoints**: reject plaintext HTTP update feeds and verify
  manifest JSON against
  `https://vulpi-apps.github.io/schemas/v1/updater.schema.json`.
- **Release provenance**: ship `SHA256SUMS` and avoid `postinstall` scripts in
  frontend dependencies (`@vulpi-apps/*` ships zero `postinstall` hooks).

## Verification Commands

Run these checks before signing off (`@vulpi-apps/cli` ships the prebuilt native
binary with zero `postinstall` scripts, so these commands work immediately
without V installed; Homebrew/AUR users can omit `npx`, or run a one-shot
`npx @vulpi-apps/cli check .`):

```bash
npx vulpi doctor
npx vulpi check .
npx vulpi capabilities
```

And ensure unit tests cover denied capability checks, rejected navigation URLs,
and symlink-escape attempts using `runtime.MockBackend`.
