# Security Release, Backport, and Stability Policy

This document defines how Vulpi ships security fixes and what compatibility guarantees apply to
each kind of release. It complements [`SECURITY.md`](../SECURITY.md) (reporting and disclosure)
and [organization governance](https://github.com/vulpi-apps/.github/blob/main/GOVERNANCE.md).

## 1. Versioning

Vulpi uses [Semantic Versioning](https://semver.org/) with the pre-1.0 convention. The version
source of truth is [`v.mod`](../v.mod).

| Release type          | Example  | Allowed changes                                                              |
|:----------------------|:---------|:-----------------------------------------------------------------------------|
| Patch (`0.16.x`)      | `0.16.12`| Bug fixes and security fixes only. **No breaking changes** to public APIs, manifest/capability schemas, IPC wire format, or CLI flags. |
| Minor (`0.x.0`)       | `0.17.0` | New features and, while pre-1.0, breaking changes. Each breaking change needs an ADR and a migration note in `docs/migrations/`. |
| Major (`x.0.0`)       | `1.0.0`  | Breaking changes per SemVer.                                                 |

Rules for patch releases:

- A patch release must not remove or rename public symbols, change defaults in a way that
  loosens or silently tightens an existing configuration, or change serialized formats.
- Security hardening that rejects previously accepted input (fail-closed changes) is allowed in a
  patch release **only** when the previous behavior was a vulnerability. Such changes must be
  called out in the advisory and the release notes, with the opt-out or migration path if one is
  safe.

## 2. Supported Lines

- The latest minor line receives security and critical bug fixes.
- The previous minor line receives security fixes for 30 days after a new minor line is
  released, then becomes unsupported.
- Unsupported lines get no fixes; users are asked to upgrade.

Because the project is pre-1.0 and maintained by a small team, we do not promise long-term
support lines.

## 3. Security Release Process

1. **Triage** in a private GitHub Security Advisory. Assign severity (CVSS v3.1/v4.0).
2. **Fix on `main` first** (privately, via the advisory's temporary fork when the issue is
   unpatched and exploitable). Every fix includes a regression test (see
   [`docs/SECURITY_POSTURE.md`](SECURITY_POSTURE.md) for existing patterns).
3. **Backport** the fix to each supported line as a cherry-pick onto a `release/0.x` branch.
   A backport must be the minimal change and must pass the full CI suite in default and
   `--prod` modes.
4. **Review**: security fixes require review from a code owner of the touched paths (see
   [`.github/CODEOWNERS`](../.github/CODEOWNERS)).
5. **Release**: cut a patch release per supported line through
   [`.github/workflows/release.yml`](../.github/workflows/release.yml), producing signed,
   attested artifacts, `SHA256SUMS`, and an SBOM.
6. **Announce**: publish the advisory and release together as described in `SECURITY.md`.
   Include affected and fixed versions, severity, impact, workarounds, and credit.
7. **Follow up**: revisit both [`docs/SECURITY_POSTURE.md`](SECURITY_POSTURE.md) and
   [`docs/AUDIT_READINESS.md`](AUDIT_READINESS.md) whenever a security advisory is published
   or a privileged plugin/runtime surface (for example `plugins/terminal`, WebView isolation,
   or IPC streaming) ships or expands. Add or update the advisory reconciliation table (keeping
   independent audit status clearly separate from advisory publication) and update the proposed
   audit scope and threat model before cutting the release.

## 4. Emergency Releases

For actively exploited vulnerabilities we may skip the normal release cadence and ship a patch
release as soon as the fix is verified, with the advisory published at the same time.

## 5. Known Limits

- With a small maintainer team, response and fix targets in `SECURITY.md` are best-effort.
- Application authors who ship an updater remain responsible for their own signing key custody
  and release pipeline (see [ADR-0008](adr/0008-signed-updater.md)).
- Platform WebView engine fixes depend on the end user's OS updates.
