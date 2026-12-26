// Module vulpi.updater provides update-manifest checks for Vulpi.
// An update is offered only when its manifest is well formed, its
// download URL uses HTTPS, it carries a SHA-256 digest, and its
// version is newer than the running version, so a downgrade can
// never be installed by accident or by a hostile manifest.
// `check` is the legacy unsigned path. `check_signed` (backed by
// `verify_signed`) is the fail-closed signed path from ADR 0008: it
// additionally requires a known `key_id`, a valid Ed25519 signature
// over `canonical_payload`, and an exact channel match, in that
// order, before the anti-rollback comparison. Private keys are
// never stored here; `sign_manifest` takes one in, for offline
// release tooling and tests only.
// Manifest format v2 (`format_version: 2`) widens the signed payload
// to also cover `url`, `platform`, `arch`, `issued_at` and
// `expires_at`. `verify_signed_with` enforces a `VerifyPolicy`
// (channel, platform, arch, freshness) and rejects legacy v1
// manifests unless the caller opts in with `allow_legacy`.
module updater

import crypto.ed25519
import crypto.sha256
import crypto.subtle
import encoding.base64
import encoding.hex
import semver
import time

// manifest_format_v1 is the legacy signed format: version, sha256 and
// channel only. It is also the meaning of an absent `format_version`.
pub const manifest_format_v1 = 1

// manifest_format_v2 is the bound format: it additionally signs url,
// platform, arch, issued_at and expires_at.
pub const manifest_format_v2 = 2

// default_max_clock_skew_sec is the default tolerance for an
// `issued_at` slightly ahead of the verifier clock.
pub const default_max_clock_skew_sec = i64(300)

// UpdateManifest describes one available update.
pub struct UpdateManifest {
pub:
	// version is the version the update installs, in semver-ish
	// `MAJOR.MINOR.PATCH` form.
	version string
	// url is the download URL of the update artifact. It must use
	// the `https` scheme; plain HTTP is rejected.
	url string
	// sha256 is the expected hex SHA-256 digest of the artifact.
	// It must not be empty, and `verify_hash` checks artifacts
	// against it before installation.
	sha256 string
	// channel names the release channel, for example `stable` or
	// `beta`. The unsigned `check` does not validate it; the signed
	// path requires it to equal the expected channel and binds it
	// into the signed payload.
	channel string
	// key_id names the trusted public key that signed this
	// manifest: hex of the first 8 bytes of the SHA-256 of the raw
	// public key. Empty on unsigned manifests.
	key_id string
	// signature is the base64 Ed25519 signature over
	// `canonical_payload(manifest)`. Empty on unsigned manifests.
	signature string
	// format_version selects the signed payload layout: 0 or 1 is
	// the legacy v1 payload, 2 is the bound v2 payload. Any other
	// value is rejected.
	format_version int
	// platform is the target OS (for example `linux`, `darwin`,
	// `windows`). Required and signed in v2; ignored in v1.
	platform string
	// arch is the target CPU architecture (for example `x86_64`,
	// `aarch64`). Required and signed in v2; ignored in v1.
	arch string
	// issued_at is the signing time in Unix seconds (UTC). Required
	// and signed in v2; ignored in v1.
	issued_at i64
	// expires_at is the Unix seconds (UTC) after which the manifest
	// must be rejected, which bounds freeze and replay attacks.
	// Required and signed in v2; ignored in v1.
	expires_at i64
}

// VerifyPolicy carries the verifier-side expectations that
// `verify_signed_with` enforces. The values must come from the
// running build, never from the update server.
pub struct VerifyPolicy {
pub:
	// channel is the release channel the running build expects.
	channel string
	// platform is the running OS, see `current_platform`. Required
	// for v2 manifests.
	platform string
	// arch is the running CPU architecture, see `current_arch`.
	// Required for v2 manifests.
	arch string
	// now is the verifier clock in Unix seconds. Zero means the
	// system clock; tests set it for determinism.
	now i64
	// max_clock_skew_sec is how far `issued_at` may be ahead of
	// `now`.
	max_clock_skew_sec i64 = default_max_clock_skew_sec
	// max_validity_sec caps `expires_at - issued_at`; zero disables
	// the cap. A cap stops a leaked signing key from minting
	// manifests that stay valid for years.
	max_validity_sec i64
	// allow_legacy accepts unbound v1 manifests. It is off by
	// default so a v2 deployment cannot be downgraded to v1.
	allow_legacy bool
}

// current_platform returns the platform name of the running build in
// the manifest vocabulary: `linux`, `darwin`, `windows`, or `unknown`.
pub fn current_platform() string {
	$if linux {
		return 'linux'
	} $else $if macos {
		return 'darwin'
	} $else $if windows {
		return 'windows'
	} $else {
		return 'unknown'
	}
}

// current_arch returns the CPU architecture of the running build in
// the manifest vocabulary: `x86_64`, `aarch64`, or `unknown`.
pub fn current_arch() string {
	$if amd64 {
		return 'x86_64'
	} $else $if arm64 {
		return 'aarch64'
	} $else {
		return 'unknown'
	}
}

// check reports whether `manifest` offers an update over `current`.
// It returns true when the manifest version is newer than `current`,
// and false when both versions are equal. It returns an error when
// either version is not semver-ish, when the manifest version is
// older than `current` (downgrade, rejected for anti-rollback), when
// the URL does not use HTTPS, or when the SHA-256 digest is empty.
pub fn check(current string, manifest UpdateManifest) !bool {
	if !is_semver(current) {
		return error('current version "${current}" is not semver-ish (want MAJOR.MINOR.PATCH)')
	}
	manifest.validate()!
	cmp := compare_versions(manifest.version, current)!
	if cmp < 0 {
		return error('downgrade denied: update version ${manifest.version} is older than current version ${current}')
	}
	return cmp > 0
}

// canonical_payload returns the exact ADR 0008 signed byte string
// for `manifest`, as UTF-8 text with a trailing newline. The digest
// is lowercased so manifest casing cannot split the signed form.
pub fn canonical_payload(manifest UpdateManifest) string {
	if manifest.format_version == manifest_format_v2 {
		return canonical_payload_v2(manifest)
	}
	return 'vulpi-update-manifest-v1\nversion=${manifest.version}\nsha256=${manifest.sha256.trim_space().to_lower()}\nchannel=${manifest.channel}\n'
}

// canonical_payload_v2 returns the v2 signed byte string. Unlike v1
// it binds the artifact location and target (`url`, `platform`,
// `arch`) and the validity window (`issued_at`, `expires_at`), so a
// signature cannot be replayed for another platform, redirected to
// another URL, or used after it expires. Fields are newline
// delimited; `validate` rejects control characters so no field can
// inject another line.
pub fn canonical_payload_v2(manifest UpdateManifest) string {
	return 'vulpi-update-manifest-v2\nversion=${manifest.version}\nsha256=${manifest.sha256.trim_space().to_lower()}\nchannel=${manifest.channel}\nplatform=${manifest.platform}\narch=${manifest.arch}\nurl=${manifest.url}\nissued_at=${manifest.issued_at}\nexpires_at=${manifest.expires_at}\n'
}

// key_id_for_public_key derives the `key_id` for a hex-encoded raw
// Ed25519 public key: hex of the first 8 bytes of its SHA-256.
pub fn key_id_for_public_key(public_key_hex string) !string {
	raw := hex.decode(public_key_hex.trim_space()) or {
		return error('public key is not valid hex')
	}
	if raw.len != ed25519.public_key_size {
		return error('public key must be ${ed25519.public_key_size} bytes, got ${raw.len}')
	}
	digest := sha256.sum(raw)
	return hex.encode(digest[..8])
}

// sign_manifest returns a copy of `manifest` with `key_id` and
// `signature` set, signed with `private_key_hex`. The key is a hex
// 32-byte Ed25519 seed or a hex 64-byte private key, passed in by
// offline release tooling; it is never stored by this module.
pub fn sign_manifest(manifest UpdateManifest, private_key_hex string) !UpdateManifest {
	manifest.validate()!
	mut raw := hex.decode(private_key_hex.trim_space()) or {
		return error('private key is not valid hex')
	}
	defer {
		subtle.secure_zero(mut raw)
	}
	mut priv := if raw.len == ed25519.seed_size {
		ed25519.new_key_from_seed(raw)
	} else if raw.len == ed25519.private_key_size {
		ed25519.PrivateKey(raw.clone())
	} else {
		return error('private key must be a ${ed25519.seed_size}-byte seed or ${ed25519.private_key_size}-byte key, got ${raw.len} bytes')
	}
	defer {
		mut priv_bytes := []u8(priv)
		subtle.secure_zero(mut priv_bytes)
	}
	public_key_hex := hex.encode(priv.public_key())
	sig := ed25519.sign(priv, canonical_payload(manifest).bytes())!
	return UpdateManifest{
		version:        manifest.version
		url:            manifest.url
		sha256:         manifest.sha256
		channel:        manifest.channel
		key_id:         key_id_for_public_key(public_key_hex)!
		signature:      base64.encode(sig)
		format_version: manifest.format_version
		platform:       manifest.platform
		arch:           manifest.arch
		issued_at:      manifest.issued_at
		expires_at:     manifest.expires_at
	}
}

// verify_signed is the fail-closed signed check from ADR 0008, in
// ADR order: validate, non-empty key_id/signature, channel equality,
// known key, Ed25519 verification, then anti-rollback. It returns
// true for a newer version and false for an equal version, like
// `check`. `trusted` maps key_id to hex-encoded raw public keys and
// must come from the shipped app, never from the update server.
pub fn verify_signed(current string, manifest UpdateManifest, trusted map[string]string, expected_channel string) !bool {
	if !is_semver(current) {
		return error('current version "${current}" is not semver-ish (want MAJOR.MINOR.PATCH)')
	}
	if manifest.format_version == manifest_format_v2 {
		return error('manifest format v2 requires verify_signed_with (platform, arch and freshness are enforced there)')
	}
	manifest.validate()!
	if manifest.key_id.trim_space() == '' {
		return error('update key_id must not be empty')
	}
	if manifest.signature.trim_space() == '' {
		return error('update signature must not be empty')
	}
	if manifest.channel != expected_channel {
		return error('update channel "${manifest.channel}" does not match expected channel "${expected_channel}"')
	}
	verify_signature(manifest, trusted)!
	return anti_rollback(current, manifest)
}

// verify_signed_with is the policy-driven signed check. It accepts a
// v2 manifest only when, in order: it is well formed, carries a
// key_id and signature, matches the policy channel, platform and
// arch, is signed by a trusted key over the v2 payload, is not
// expired, not issued in the future and within the optional validity
// cap, and is not a downgrade. A legacy v1 manifest is rejected
// unless `policy.allow_legacy` is set, in which case it is verified
// exactly like `verify_signed`. Freshness is checked after the
// signature so unsigned timestamps are never trusted.
pub fn verify_signed_with(current string, manifest UpdateManifest, trusted map[string]string, policy VerifyPolicy) !bool {
	if !is_semver(current) {
		return error('current version "${current}" is not semver-ish (want MAJOR.MINOR.PATCH)')
	}
	if manifest.format_version != manifest_format_v2 {
		if manifest.format_version != 0 && manifest.format_version != manifest_format_v1 {
			return error('unsupported manifest format_version ${manifest.format_version}')
		}
		if !policy.allow_legacy {
			return error('legacy v1 manifest rejected: it does not bind url, platform, arch or expiry (set allow_legacy to accept it)')
		}
		return verify_signed(current, manifest, trusted, policy.channel)
	}
	if policy.platform == '' || policy.arch == '' {
		return error('verify policy must set platform and arch to verify a v2 manifest')
	}
	manifest.validate()!
	if manifest.key_id.trim_space() == '' {
		return error('update key_id must not be empty')
	}
	if manifest.signature.trim_space() == '' {
		return error('update signature must not be empty')
	}
	if manifest.channel != policy.channel {
		return error('update channel "${manifest.channel}" does not match expected channel "${policy.channel}"')
	}
	if manifest.platform != policy.platform {
		return error('update platform "${manifest.platform}" does not match running platform "${policy.platform}"')
	}
	if manifest.arch != policy.arch {
		return error('update arch "${manifest.arch}" does not match running arch "${policy.arch}"')
	}
	verify_signature(manifest, trusted)!
	now := if policy.now != 0 { policy.now } else { time.now().unix() }
	if now >= manifest.expires_at {
		return error('update manifest expired at ${manifest.expires_at} (now ${now})')
	}
	if manifest.issued_at > now + policy.max_clock_skew_sec {
		return error('update manifest issued_at ${manifest.issued_at} is in the future (now ${now})')
	}
	if policy.max_validity_sec > 0 && manifest.expires_at - manifest.issued_at > policy.max_validity_sec {
		return error('update manifest validity window exceeds the allowed ${policy.max_validity_sec} seconds')
	}
	return anti_rollback(current, manifest)
}

// verify_signature looks up `manifest.key_id` in `trusted` and checks
// the Ed25519 signature over `canonical_payload(manifest)`.
fn verify_signature(manifest UpdateManifest, trusted map[string]string) ! {
	public_key_hex := trusted[manifest.key_id] or {
		return error('unknown key_id "${manifest.key_id}"')
	}
	derived := key_id_for_public_key(public_key_hex) or {
		return error('trusted public key for key_id "${manifest.key_id}" is invalid: ${err.msg()}')
	}
	if derived != manifest.key_id {
		return error('unknown key_id "${manifest.key_id}": trusted key derives "${derived}"')
	}
	public_raw := hex.decode(public_key_hex.trim_space()) or {
		return error('trusted public key for key_id "${manifest.key_id}" is not valid hex')
	}
	sig := base64.decode_strict(manifest.signature.trim_space()) or {
		return error('update signature is not valid base64')
	}
	ok := ed25519.verify(ed25519.PublicKey(public_raw), canonical_payload(manifest).bytes(),
		sig) or { return error('signature verification failed: ${err.msg()}') }
	if !ok {
		return error('signature verification failed for key_id "${manifest.key_id}"')
	}
}

// anti_rollback returns true for a newer manifest version, false for
// an equal one, and an error for a downgrade.
fn anti_rollback(current string, manifest UpdateManifest) !bool {
	cmp := compare_versions(manifest.version, current)!
	if cmp < 0 {
		return error('downgrade denied: update version ${manifest.version} is older than current version ${current}')
	}
	return cmp > 0
}

// check_signed is the fail-closed signed entry point: an alias of
// `verify_signed`, kept so call sites read as signed-vs-unsigned
// against the legacy unsigned `check`. Prefer this for releases.
pub fn check_signed(current string, manifest UpdateManifest, trusted map[string]string, expected_channel string) !bool {
	return verify_signed(current, manifest, trusted, expected_channel)
}

// validate reports whether the manifest itself is well formed.
// It denies a version that is not semver-ish, a URL that does not
// use HTTPS, and an empty SHA-256 digest.
pub fn (m UpdateManifest) validate() ! {
	if !is_semver(m.version) {
		return error('update version "${m.version}" is not semver-ish (want MAJOR.MINOR.PATCH)')
	}
	if !m.url.starts_with('https://') || m.url.len == 'https://'.len {
		return error('update url "${m.url}" must use https')
	}
	if m.sha256.trim_space() == '' {
		return error('update sha256 must not be empty')
	}
	if m.format_version != 0 && m.format_version != manifest_format_v1
		&& m.format_version != manifest_format_v2 {
		return error('unsupported manifest format_version ${m.format_version} (want 1 or 2)')
	}
	if m.format_version == manifest_format_v2 {
		m.validate_v2()!
	}
}

// validate_v2 checks the extra v2 requirements: well-formed target
// fields free of control characters (so the newline-delimited signed
// payload is unambiguous) and a positive, ordered validity window.
fn (m UpdateManifest) validate_v2() ! {
	for name, value in {
		'channel':  m.channel
		'platform': m.platform
		'arch':     m.arch
	} {
		if value == '' {
			return error('update ${name} must not be empty in a v2 manifest')
		}
		if !is_token(value) {
			return error('update ${name} "${value}" must only contain letters, digits, ".", "_" and "-"')
		}
	}
	for ch in m.url {
		if ch <= ` ` || ch == 0x7f {
			return error('update url must not contain whitespace or control characters')
		}
	}
	if m.issued_at <= 0 {
		return error('update issued_at must be a positive Unix timestamp in a v2 manifest')
	}
	if m.expires_at <= m.issued_at {
		return error('update expires_at must be after issued_at')
	}
}

// is_token reports whether `value` is non-empty and only contains
// ASCII letters, digits, `.`, `_` or `-`.
fn is_token(value string) bool {
	if value == '' {
		return false
	}
	for ch in value {
		is_digit := ch >= `0` && ch <= `9`
		is_lower := ch >= `a` && ch <= `z`
		is_upper := ch >= `A` && ch <= `Z`
		if !is_digit && !is_lower && !is_upper && ch != `.` && ch != `_` && ch != `-` {
			return false
		}
	}
	return true
}

// verify_hash reports whether the SHA-256 digest of `data` equals
// `expected` as a hex string. The comparison ignores case and
// surrounding whitespace in `expected`; an empty or non-hex expected
// value never matches.
pub fn verify_hash(data []u8, expected string) bool {
	want := expected.trim_space().to_lower()
	if want == '' {
		return false
	}
	digest := sha256.sum(data)
	return hex.encode(digest) == want
}

// compare_versions compares two semver-ish versions according to SemVer 2.0.0
// precedence and returns -1, 0, or 1. Numeric `MAJOR.MINOR.PATCH` cores
// are compared first, prerelease versions sort before their corresponding
// normal version (`1.0.0-alpha.1 < 1.0.0-beta.1 < 1.0.0-rc.1 < 1.0.0`),
// and `+build` metadata is ignored for ordering. It returns an error when
// either version is not semver-ish.
pub fn compare_versions(a string, b string) !int {
	va := parse_strict_semver(a) or { return error('version "${a}" is not semver-ish') }
	vb := parse_strict_semver(b) or { return error('version "${b}" is not semver-ish') }
	if va < vb {
		return -1
	}
	if va > vb {
		return 1
	}
	return 0
}

// is_semver reports whether `version` is semver-ish: three numeric
// dot-separated components, with an optional `-prerelease` suffix of
// dot-separated alphanumeric or hyphen parts and an optional `+build`
// suffix of the same form.
pub fn is_semver(version string) bool {
	return parse_strict_semver(version) != none
}

fn parse_strict_semver(version string) ?semver.Version {
	if version == '' || version.contains(' ') {
		return none
	}
	mut core := version
	if plus := core.index('+') {
		if !is_dot_parts(core[plus + 1..]) {
			return none
		}
		core = core[..plus]
	}
	if dash := core.index('-') {
		if !is_dot_parts(core[dash + 1..]) {
			return none
		}
		core = core[..dash]
	}
	parts := core.split('.')
	if parts.len != 3 {
		return none
	}
	for part in parts {
		if part == '' {
			return none
		}
		for ch in part {
			if ch < `0` || ch > `9` {
				return none
			}
		}
	}
	return semver.from(version) or { return none }
}

// is_dot_parts reports whether `value` is a non-empty dot-separated
// list of non-empty alphanumeric or hyphen parts.
fn is_dot_parts(value string) bool {
	if value == '' {
		return false
	}
	for part in value.split('.') {
		if part == '' {
			return false
		}
		for ch in part {
			is_digit := ch >= `0` && ch <= `9`
			is_lower := ch >= `a` && ch <= `z`
			is_upper := ch >= `A` && ch <= `Z`
			if !is_digit && !is_lower && !is_upper && ch != `-` {
				return false
			}
		}
	}
	return true
}
