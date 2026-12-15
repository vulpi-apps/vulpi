# Security Policy

Vulpi is a young project with a small maintainer team and no external security audit yet. This
policy states what you can expect from us, without overstating it. See
[`docs/SECURITY_POSTURE.md`](docs/SECURITY_POSTURE.md) for the current, evidence-linked security
posture.

## Supported Versions

Vulpi is pre-1.0 (see [`v.mod`](v.mod) and
[GitHub Releases](https://github.com/vulpi-apps/vulpi/releases)). Only the latest minor release
line receives security fixes.

| Version                       | Security fixes |
|:------------------------------|:---------------|
| Latest minor line (`v0.16.x`) | Yes            |
| Any older minor line          | No             |
| Unreleased `main`             | Fixed first    |

When a new minor line is released, the previous line is supported for security fixes for 30 days
after that release, then moves to unsupported. Details are in
[`docs/SECURITY_RELEASE_POLICY.md`](docs/SECURITY_RELEASE_POLICY.md).

## Reporting a Vulnerability

Please report security vulnerabilities **privately** via
[GitHub Security Advisories](https://github.com/vulpi-apps/vulpi/security/advisories/new) on
`vulpi-apps/vulpi` (or per the organization policy in
[`vulpi-apps/.github/SECURITY.md`](https://github.com/vulpi-apps/.github/blob/main/SECURITY.md)).

- Do **not** open public GitHub issues, pull requests, or discussions for unpatched security
  vulnerabilities.
- Include reproduction steps, affected version, affected platform/backend (Linux WebKitGTK,
  macOS WKWebView, or Windows WebView2), and impact assessment where possible.
- Reports about the framework's own code are in scope. Vulnerabilities in a platform WebView
  engine, the V compiler, or an application built with Vulpi should go to their respective
  maintainers; we will help triage if Vulpi's behavior makes them worse.

## Response and Fix Targets

These are targets, not contractual guarantees. The project is maintained by a small team.

| Stage                                  | Target                                            |
|:---------------------------------------|:--------------------------------------------------|
| Acknowledge the report                 | Within 2 business days                            |
| Initial triage and severity assessment | Within 7 days                                     |
| Fix for critical/high severity         | Within 30 days of triage                          |
| Fix for medium/low severity            | Within 90 days of triage, or next regular release |
| Status updates to the reporter         | At least every 14 days until resolved             |

If we cannot meet a target, we will tell the reporter why and agree on a new date.

## Disclosure Timeline

We follow coordinated disclosure:

1. The report is received and acknowledged privately.
2. We confirm the issue, assess severity (CVSS), and develop a fix in a private advisory
   fork where needed.
3. We agree a disclosure date with the reporter. Default: when a fixed release is available,
   and no later than **90 days** after the report. We may disclose earlier if the issue is
   being actively exploited, and will extend only by mutual agreement.
4. We publish the fixed release and the advisory together, crediting the reporter unless they
   prefer to stay anonymous.

## How Fixes Are Announced

- A published [GitHub Security Advisory](https://github.com/vulpi-apps/vulpi/security/advisories)
  with affected versions, fixed versions, severity, and a CVE where applicable.
- A [GitHub Release](https://github.com/vulpi-apps/vulpi/releases) whose notes link the advisory.
- Security fixes affecting supported versions are not shipped without an advisory.

## Safe Harbor

Good-faith research that follows this policy (no data destruction, no privacy violations, no
service disruption, private reporting) will not be pursued legally by the maintainers.

## Security Architecture & Verification

Vulpi enforces a deny-by-default capability model and OS-level confinement across native desktop
runtimes:

- [`docs/SECURITY_POSTURE.md`](docs/SECURITY_POSTURE.md) — enforced runtime controls, CI/SAST
  gates (CodeQL, OpenSSF Scorecard, Zizmor, MegaLinter, SLSA provenance, CycloneDX SBOM), and
  adversarial audit remediation status.
- [`docs/SECURITY_RELEASE_POLICY.md`](docs/SECURITY_RELEASE_POLICY.md) — security release,
  backport, and stability/versioning policy.
- [`docs/AUDIT_READINESS.md`](docs/AUDIT_READINESS.md) — threat model summary and scope for an
  external audit.
- [`docs/adr/0004-capabilities-ipc.md`](docs/adr/0004-capabilities-ipc.md) — deny-by-default
  capability manifest, bridge origin verification, and IPC authorization design.
- [`docs/adr/0011-process-confinement.md`](docs/adr/0011-process-confinement.md) — Linux
  Landlock + seccomp-bpf, macOS Seatbelt SBPL, and Windows Job Object / restricted token process
  confinement.
