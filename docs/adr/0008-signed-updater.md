# ADR 0008: Signed updater with Ed25519 manifest signing

Status: Signed verification implemented (level 4, unit tested); signing
custody/release step still external.

## Context

The current updater in `updater/updater.v` is unsigned. It is honestly
labelled as such in its module comment and provides three checks only:

- `check(current, manifest)` requires a semver-ish manifest version
  newer than the running version. An older version is rejected with
  `downgrade denied`, which is the anti-rollback check.
- `UpdateManifest.validate()` requires an `https://` download URL and
  a non-empty SHA-256 digest.
- `verify_hash(data, expected)` compares the SHA-256 of a downloaded
  artifact against the digest carried in the manifest.

These checks prove integrity against accidental corruption, not
authenticity. The digest and the download URL arrive in the same
manifest, so an attacker who can replace the manifest on the update
server or a mirror can replace the artifact and its digest together
and every current check passes. HTTPS protects the connection to the
host, but it does not prove that the host still serves what the
publisher intended. The `channel` field is descriptive only and is
not validated, so a manifest produced for one channel is currently
accepted by a build configured for another.

No code signs a manifest today, no verification key exists, and no
release step produces a signature. The bundler work on this branch
(Windows and macOS bundle plans and materializers, Debian staging) is
level 4 (unit tested) only and also ships no signing step.

## Decision

Add Ed25519 signatures over the update manifest, verified before any
artifact is downloaded or installed.

### Key generation and storage

- Generate one Ed25519 release keypair per release lineage on an
  offline or tightly controlled release machine. Never generate or
  store the private key in this repository, in CI checkouts, or
  beside the artifacts it signs.
- Keep the private key in a hardware token or an OS/secret-manager
  keystore with named human custodians. A release is signed by an
  explicit, audited signing step after the artifact digest is known.
- Ship only public keys in the application. Each trusted public key
  is identified by a short `key_id` (for example the first bytes of
  the SHA-256 of the raw public key, encoded in hex). The shipped key
  set is compiled into the updater or read from a trusted file that
  ships with the installed application, never fetched from the update
  server at check time.

### Signed manifest format

The manifest gains two fields beside the existing `version`, `url`,
`sha256`, and `channel`:

- `key_id` names the trusted public key that produced the signature.
- `signature` is the base64 Ed25519 signature over the canonical
  signed payload below.

The signed payload is a canonical UTF-8 byte string, not a JSON
serialization, so no JSON canonicalization rules are needed. It binds
the version, the artifact digest, and the channel:

```text
vulpi-update-manifest-v1
version=<manifest.version>
sha256=<lowercase hex manifest.sha256>
channel=<manifest.channel>
```

The domain-separation first line prevents a signature made for this
format from being replayed as a signature for another Vulpi format.
The URL is deliberately not signed: it is a location, not content.
Any URL that serves bytes matching the signed SHA-256 serves the
signed artifact, and a substituted URL cannot change what installs
because `verify_hash` still runs against the signed digest.

### Verification before install

The update flow fails closed, in this order:

1. Fetch the manifest over HTTPS, as today.
2. Run the existing `validate()` checks (semver version, HTTPS URL,
   non-empty digest) and reject an empty or malformed `key_id` or
   `signature`.
3. Require `manifest.channel` to equal the channel the running build
   is configured for. This turns `channel` from a descriptive field
   into a signed, enforced binding.
4. Look up `key_id` in the shipped trusted key set. An unknown key
   is an error, not a warning.
5. Verify the Ed25519 signature over the canonical payload with that
   public key. Any mismatch is an error and no download starts.
6. Run the existing anti-rollback comparison against the running
   version, then download over HTTPS and run `verify_hash` against
   the signed digest. Only bytes that pass both checks may install.

There is no unsigned fallback in this design. A manifest without a
valid signature is treated exactly like a manifest with a bad digest
today: rejected with an error.

### Anti-rollback interaction

Signing does not replace anti-rollback; the two checks answer
different questions. A signature proves the publisher offered this
version, and `check()` still proves this version is newer than the
running one. A genuine but old signed manifest therefore still fails
with `downgrade denied` once a newer version runs, and a forged
manifest fails signature verification even if its version is newer.
Binding `channel` into the signature also blocks cross-channel
replay: a signed beta manifest cannot be re-labelled as stable,
because changing `channel` invalidates the signature, and step 3
rejects a channel the build does not expect.

### Key rotation and revocation

- Rotate by shipping a new application version whose trusted key set
  contains both the old and the new public key, then switching the
  signing step to the new private key, then shipping a later version
  that drops the old public key. Both-key overlap is what makes the
  switch invisible to users.
- Revoke a compromised key by shipping an application version,
  delivered outside the compromised update path where possible (OS
  package, store, or manual download verified by another key), whose
  trusted key set no longer contains that `key_id`. The updater
  cannot revoke its only key by trusting an update signed with that
  same compromised key, so at least two independent trusted keys, or
  an out-of-band delivery channel, are required before signing ships
  to production. This residual bootstrap risk is accepted and stated,
  not hidden.

## Consequences

- A compromised update server or mirror can no longer invent an
  update. The worst it can do is withhold updates or replay an older
  signed manifest, and anti-rollback plus the channel binding limit
  the replay value.
- Releases gain an operational step and a custody burden: a lost
  private key means rotating keys through a shipped application
  update before further signed updates are possible, and a leaked
  private key is a security incident, not a routine rotation.
- The updater gains a signature-verification dependency. Which
  Ed25519 implementation V can use (standard library, vetted binding,
  or a small audited implementation) is an implementation spike that
  must resolve before any code claims this design. This ADR does not
  pick one, and no code here may claim Ed25519 support until unit
  tests with known test vectors pass.
- Manifest producers (release scripts and any future bundler output)
  must emit `key_id` and `signature` consistently. Until they do, a
  signed-only updater would reject every real manifest, so the
  implementation must land signer and verifier together.

## What remains unimplemented

- Signing custody and the audited release signing step: `sign_manifest`
  takes a private key passed in by offline tooling and never stores it,
  but key generation custody, rotation/revocation shipping, and a
  release pipeline that signs real manifests are still external.
- No shipped trusted key set or production release key exists yet, so
  no real manifest is signed until that external step lands.
- The legacy unsigned `check()` still exists for compatibility; only
  `check_signed`/`verify_signed` fail closed on missing signatures.

## Amendment: manifest format v2 (bound url, target and expiry)

Status: implemented in `updater/` (unit tested).

### Problem

The v1 payload signs only `version`, `sha256` and `channel`. The
"URL is a location, not content" argument above holds only while the
digest is the sole trust anchor. It leaves three gaps:

- `platform` and `arch` are not signed, so a genuine signed manifest
  for one target can be served to another (a cross-target swap).
- There is no freshness field, so a captured genuine manifest can be
  replayed or frozen indefinitely: an attacker who controls the feed
  can pin clients to a stale, vulnerable but validly signed version
  (a freeze attack), as long as that version is not older than the
  running one.
- The `url` is unbound, so a feed operator can redirect clients to a
  different host that serves the same bytes with different headers or
  availability.

### Decision

Add an explicit `format_version` to the manifest. `0` or absent means
v1 and keeps its exact payload; `2` selects the bound payload:

```text
vulpi-update-manifest-v2
version=<version>
sha256=<lowercase hex sha256>
channel=<channel>
platform=<platform>
arch=<arch>
url=<url>
issued_at=<unix seconds>
expires_at=<unix seconds>
```

The domain-separation line differs, so a v1 signature never verifies
as v2 and a v2 signature never verifies as v1, even if `format_version`
is stripped. `channel`, `platform` and `arch` must be non-empty tokens
of letters, digits, `.`, `_` and `-`, and `url` must not contain
whitespace or control characters, so no field can inject another line
of the payload. `expires_at` must be after `issued_at`.

`verify_signed_with(current, manifest, trusted, VerifyPolicy{...})` is
the policy-driven entry point. For a v2 manifest it fails closed, in
this order: well formed, key_id and signature present, channel, then
platform, then arch (all compared with values from the running build,
see `current_platform()` and `current_arch()`), trusted key and
signature, `now < expires_at`, `issued_at <= now + max_clock_skew_sec`
(default 300 s), an optional `max_validity_sec` cap on the signed
window, and finally anti-rollback. Freshness is evaluated only after
the signature so unsigned timestamps are never trusted.

### Backward compatibility

- v1 manifests and `verify_signed` / `check_signed` /
  `verify_manifest_json` keep working unchanged for v1. They reject v2
  manifests outright rather than silently skipping the new checks.
- `verify_signed_with` rejects v1 unless `VerifyPolicy.allow_legacy`
  is set, so applications that adopt the new entry point cannot be
  downgraded to the unbound format by an attacker who strips the v2
  fields. Set `allow_legacy` only for the transition period, then drop
  it once every published manifest is v2.
- `vulpi update verify` still accepts v1 unless `--require-v2` is
  passed. `vulpi update sign --manifest-format 2 --ttl <seconds>`
  produces v2, stamping `issued_at` now and `expires_at` after the TTL
  when the manifest does not already carry them.
- For a multi-target `platforms` table, each `<platform>-<arch>` entry
  is signed as its own artifact (platform and arch come from the key).
  A v2 verifier selects the entry for the running target, or the
  top-level artifact when it matches, and rejects the manifest when
  neither exists.

### Choosing the validity window

Pick a window long enough to survive a missed release cycle but short
enough to bound a freeze: days to a few weeks, re-signed on every
release and by a scheduled job so the live feed never lapses. Clients
should pass `max_validity_sec` so a leaked key cannot mint
manifests that stay valid for years. A client whose clock is badly
wrong will reject manifests (expired or "in the future"); surface that
as an actionable error rather than disabling the check.

### Signing key custody

The signing key is the root of update trust, so avoid long-lived
private key files on developer laptops or in CI secrets.

- Prefer a hardware-backed key: an HSM, a cloud KMS key that supports
  Ed25519, or a hardware token, with the signing operation performed
  inside the device and named custodians for the quorum that can use
  it. `vulpi update sign` accepts a key file today; for an HSM or KMS,
  compute `canonical_payload_v2` bytes, sign them with the device, and
  attach `key_id` and the base64 signature.
- If signing runs in CI, use short-lived workload identity (OIDC
  federation to the cloud KMS or secret manager) instead of a stored
  key: the release workflow gets a token scoped to one repository,
  branch or protected environment, and the key never leaves the KMS.
  Require a protected environment with manual approval for the signing
  job and keep the signing job separate from jobs that run untrusted
  build steps.
- Keep the private key out of the repository, build logs and artifact
  stores, and rotate as described above. A leaked key is an incident:
  ship a new trusted key set out of band rather than trusting an
  update signed by the compromised key.
- Re-signing on a schedule (to refresh `expires_at`) needs the same
  access as releasing, so the scheduled job must use the same
  protections.
