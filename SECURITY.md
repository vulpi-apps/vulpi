# Security Policy

## Supported Versions

Security fixes are backported to the active `v0.16.x` release line (see [`v.mod`](v.mod) and
[GitHub Releases](https://github.com/vulpi-apps/vulpi/releases)).

## Reporting a Vulnerability

Please report security vulnerabilities **privately** via
[GitHub Security Advisories](https://github.com/vulpi-apps/vulpi/security/advisories/new) on
`vulpi-apps/vulpi` (or per the organization policy in `vulpi-apps/.github/SECURITY.md`).

- Do **not** open public GitHub issues, pull requests, or discussions for unpatched security
  vulnerabilities.
- Include reproduction steps, affected platform/backend (Linux WebKitGTK, macOS WKWebView, or
  Windows WebView2), and impact assessment where possible.
- Maintainers aim to acknowledge private reports within 48 hours and coordinate a fix and advisory
  disclosure with reporters before public release.

## Security Architecture & Verification

Vulpi enforces a deny-by-default capability model and OS-level confinement across native desktop
runtimes:

- [`docs/SECURITY_POSTURE.md`](docs/SECURITY_POSTURE.md) — enforced runtime controls, CI/SAST
  gates (CodeQL, OpenSSF Scorecard, Zizmor, MegaLinter, SLSA provenance, CycloneDX SBOM), and
  adversarial audit remediation status.
- [`docs/adr/0004-capabilities-ipc.md`](docs/adr/0004-capabilities-ipc.md) — deny-by-default
  capability manifest, bridge origin verification, and IPC authorization design.
- [`docs/adr/0011-process-confinement.md`](docs/adr/0011-process-confinement.md) — Linux
  Landlock + seccomp-bpf, macOS Seatbelt SBPL, and Windows Job Object / restricted token process
  confinement.
