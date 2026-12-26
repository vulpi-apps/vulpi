// Ed25519 key generation and JSON manifest signing/verification helpers
// for release tooling (`vulpi update keygen/sign/verify`) per ADR 0008.
// Private keys remain strictly external to the repository.
module updater

import crypto.ed25519
import crypto.rand
import crypto.subtle
import encoding.hex
import json2
import time

// KeyPair represents a generated Ed25519 release signing keypair.
pub struct KeyPair {
pub:
	// key_id is the first 8 bytes of SHA-256(public_key) in hex.
	key_id string
	// public_key_hex is the 32-byte raw Ed25519 public key in hex.
	public_key_hex string
	// seed_hex is the 32-byte Ed25519 private seed in hex (keep external!).
	seed_hex string
	// private_key_hex is the 64-byte Ed25519 private key in hex (keep external!).
	private_key_hex string
}

// generate_keypair generates a fresh Ed25519 signing keypair using
// cryptographic randomness (`crypto.rand`).
pub fn generate_keypair() !KeyPair {
	mut seed := rand.bytes(ed25519.seed_size)!
	defer {
		subtle.secure_zero(mut seed)
	}
	mut priv := ed25519.new_key_from_seed(seed)
	defer {
		mut priv_bytes := []u8(priv)
		subtle.secure_zero(mut priv_bytes)
	}
	pub_key := priv.public_key()
	pub_hex := hex.encode(pub_key)
	kid := key_id_for_public_key(pub_hex)!
	return KeyPair{
		key_id:          kid
		public_key_hex:  pub_hex
		seed_hex:        hex.encode(seed)
		private_key_hex: hex.encode(priv)
	}
}

// SignOptions tunes `sign_manifest_json_with`. The zero value signs the
// manifest exactly as written, like `sign_manifest_json`.
pub struct SignOptions {
pub:
	// format_version, when non-zero, overrides the manifest's own
	// `format_version` (use 2 to produce a bound v2 manifest).
	format_version int
	// now is the signing time in Unix seconds, used to fill a missing
	// `issued_at` in v2. Zero means the system clock.
	now i64
	// ttl_sec, when positive, fills a missing `expires_at` in v2 as
	// `issued_at + ttl_sec`.
	ttl_sec i64
}

// sign_manifest_json parses an `UpdateManifest` JSON document, signs its
// canonical payload with `private_key_hex`, and returns prettified JSON.
// The payload format follows the manifest's `format_version` (absent or 1
// is legacy v1, 2 is the bound v2 format). Top-level `$schema` and optional
// release metadata fields (`pub_date`, `notes`, `platforms`) are preserved
// and any `platforms` entries are signed too.
pub fn sign_manifest_json(manifest_json string, private_key_hex string) !string {
	return sign_manifest_json_with(manifest_json, private_key_hex, SignOptions{})
}

// sign_manifest_json_with is `sign_manifest_json` with `SignOptions`, which
// lets release tooling force the v2 format and stamp `issued_at` and
// `expires_at`. For v2, each `platforms` entry is signed as its own artifact:
// its `platform` and `arch` come from the entry key (`<platform>-<arch>`, for
// example `linux-x86_64`) and its validity window defaults to the top-level
// one.
pub fn sign_manifest_json_with(manifest_json string, private_key_hex string, opts SignOptions) !string {
	parsed := json2.decode[UpdateManifest](manifest_json) or {
		return error('updater.keys: invalid manifest JSON: ${err.msg()}')
	}
	format := if opts.format_version != 0 { opts.format_version } else { parsed.format_version }
	mut issued_at := parsed.issued_at
	mut expires_at := parsed.expires_at
	if format == manifest_format_v2 {
		now := if opts.now != 0 { opts.now } else { time.now().unix() }
		if issued_at == 0 {
			issued_at = now
		}
		if expires_at == 0 && opts.ttl_sec > 0 {
			expires_at = issued_at + opts.ttl_sec
		}
	}
	m := UpdateManifest{
		...parsed
		format_version: format
		issued_at:      issued_at
		expires_at:     expires_at
	}
	signed := sign_manifest(m, private_key_hex)!
	root_any := json2.decode[json2.Any](manifest_json.trim_space()) or {
		return json2.encode(signed, prettify: true, indent_string: '  ')
	}
	mut obj := root_any.as_map().clone()
	obj['version'] = json2.Any(signed.version)
	obj['url'] = json2.Any(signed.url)
	obj['sha256'] = json2.Any(signed.sha256)
	obj['channel'] = json2.Any(signed.channel)
	obj['key_id'] = json2.Any(signed.key_id)
	obj['signature'] = json2.Any(signed.signature)
	if signed.format_version == manifest_format_v2 {
		obj['format_version'] = json2.Any(signed.format_version)
		obj['platform'] = json2.Any(signed.platform)
		obj['arch'] = json2.Any(signed.arch)
		obj['issued_at'] = json2.Any(signed.issued_at)
		obj['expires_at'] = json2.Any(signed.expires_at)
	}
	if plats_any := obj['platforms'] {
		if plats_any is map[string]json2.Any {
			mut signed_plats := map[string]json2.Any{}
			for plat_name, plat_val in plats_any.as_map() {
				if plat_val !is map[string]json2.Any {
					return error('updater.keys: platform "${plat_name}" must be a JSON object')
				}
				mut pm_obj := plat_val.as_map().clone()
				plat_ch := if ch := pm_obj['channel'] {
					if ch is string && ch.trim_space() != '' { ch } else { signed.channel }
				} else {
					signed.channel
				}
				plat_manifest := platform_entry_manifest(signed, plat_name, pm_obj, plat_ch)!
				signed_p := sign_manifest(plat_manifest, private_key_hex)!
				pm_obj['channel'] = json2.Any(signed_p.channel)
				pm_obj['key_id'] = json2.Any(signed_p.key_id)
				pm_obj['signature'] = json2.Any(signed_p.signature)
				if signed_p.format_version == manifest_format_v2 {
					pm_obj['platform'] = json2.Any(signed_p.platform)
					pm_obj['arch'] = json2.Any(signed_p.arch)
					pm_obj['issued_at'] = json2.Any(signed_p.issued_at)
					pm_obj['expires_at'] = json2.Any(signed_p.expires_at)
				}
				signed_plats[plat_name] = json2.Any(pm_obj)
			}
			obj['platforms'] = json2.Any(signed_plats)
		}
	}
	return json2.encode(obj, prettify: true, indent_string: '  ')
}

// split_platform_key splits a `platforms` map key such as `linux-x86_64`
// into its platform (`linux`) and arch (`x86_64`).
fn split_platform_key(key string) !(string, string) {
	idx := key.index('-') or {
		return error('updater.keys: platform key "${key}" must look like <platform>-<arch>')
	}
	plat := key[..idx]
	arch := key[idx + 1..]
	if plat == '' || arch == '' {
		return error('updater.keys: platform key "${key}" must look like <platform>-<arch>')
	}
	return plat, arch
}

// platform_entry_manifest builds the manifest a `platforms` entry signs or
// verifies, inheriting the version (and for v2 the validity window and
// format) of the top-level manifest `top`.
fn platform_entry_manifest(top UpdateManifest, plat_name string, pm_obj map[string]json2.Any, channel string) !UpdateManifest {
	mut m := UpdateManifest{
		version:        top.version
		url:            if u := pm_obj['url'] { u.str() } else { '' }
		sha256:         if s := pm_obj['sha256'] { s.str() } else { '' }
		channel:        channel
		key_id:         if k := pm_obj['key_id'] { k.str() } else { '' }
		signature:      if sig := pm_obj['signature'] { sig.str() } else { '' }
		format_version: top.format_version
	}
	if top.format_version == manifest_format_v2 {
		plat, arch := split_platform_key(plat_name)!
		m = UpdateManifest{
			...m
			platform:   plat
			arch:       arch
			issued_at:  if v := pm_obj['issued_at'] { v.i64() } else { top.issued_at }
			expires_at: if v := pm_obj['expires_at'] { v.i64() } else { top.expires_at }
		}
	}
	return m
}

// verify_manifest_json parses a signed `UpdateManifest` JSON document and
// runs `verify_signed` against `current`, `trusted`, and `expected_channel`,
// also verifying every entry in `platforms` when present. It only accepts
// legacy v1 manifests; use `verify_manifest_json_with` for v2.
pub fn verify_manifest_json(current string, manifest_json string, trusted map[string]string, expected_channel string) !bool {
	peek := json2.decode[UpdateManifest](manifest_json) or {
		return error('updater.keys: invalid manifest JSON: ${err.msg()}')
	}
	if peek.format_version == manifest_format_v2 {
		return error('updater.keys: manifest format v2 requires verify_manifest_json_with (platform, arch and freshness are enforced there)')
	}
	return verify_manifest_json_with(current, manifest_json, trusted, VerifyPolicy{
		channel:      expected_channel
		allow_legacy: true
	})
}

// verify_manifest_json_with parses a signed `UpdateManifest` JSON document
// and verifies it under `policy`. A v1 manifest requires
// `policy.allow_legacy`. For a v2 manifest the artifact for the running
// platform is selected (the top-level manifest if its platform and arch
// match the policy, otherwise the `<platform>-<arch>` entry of `platforms`)
// and verified, so a manifest that has no artifact for this platform and
// arch is rejected. v1 manifests verify every `platforms` entry.
pub fn verify_manifest_json_with(current string, manifest_json string, trusted map[string]string, policy VerifyPolicy) !bool {
	m := json2.decode[UpdateManifest](manifest_json) or {
		return error('updater.keys: invalid manifest JSON: ${err.msg()}')
	}
	root_any := json2.decode[json2.Any](manifest_json.trim_space()) or {
		return error('updater.keys: invalid manifest JSON: ${err.msg()}')
	}
	root := root_any.as_map()
	if m.format_version == manifest_format_v2 {
		if m.platform == policy.platform && m.arch == policy.arch {
			return verify_signed_with(current, m, trusted, policy)
		}
		if plats_any := root['platforms'] {
			if plats_any !is map[string]json2.Any {
				return error('updater.keys: platforms must be a JSON object')
			}
			key := '${policy.platform}-${policy.arch}'
			entries := plats_any.as_map()
			if entry := entries[key] {
				if entry !is map[string]json2.Any {
					return error('updater.keys: platform "${key}" must be a JSON object')
				}
				pm_obj := entry.as_map()
				plat_ch := if ch := pm_obj['channel'] {
					if ch is string && ch.trim_space() != '' { ch } else { m.channel }
				} else {
					m.channel
				}
				plat_manifest := platform_entry_manifest(m, key, pm_obj, plat_ch)!
				return verify_signed_with(current, plat_manifest, trusted, policy) or {
					return error('updater.keys: platform "${key}" verification failed: ${err.msg()}')
				}
			}
		}
		return error('updater.keys: manifest has no artifact for platform "${policy.platform}" arch "${policy.arch}"')
	}
	ok := verify_signed_with(current, m, trusted, policy)!
	if plats_any := root['platforms'] {
		if plats_any !is map[string]json2.Any {
			return error('updater.keys: platforms must be a JSON object')
		}
		for plat_name, plat_val in plats_any.as_map() {
			if plat_val !is map[string]json2.Any {
				return error('updater.keys: platform "${plat_name}" must be a JSON object')
			}
			pm_obj := plat_val.as_map()
			plat_ch := if ch := pm_obj['channel'] {
				if ch is string && ch.trim_space() != '' { ch } else { m.channel }
			} else {
				m.channel
			}
			plat_manifest := platform_entry_manifest(m, plat_name, pm_obj, plat_ch)!
			_ = verify_signed_with(current, plat_manifest, trusted, policy) or {
				return error('updater.keys: platform "${plat_name}" verification failed: ${err.msg()}')
			}
		}
	}
	return ok
}

// trusted_keys_from_json decodes a `{"<key_id>": "<public_key_hex>"}` JSON map,
// ignoring an optional `"$schema"` key.
pub fn trusted_keys_from_json(raw string) !map[string]string {
	decoded := json2.decode[map[string]string](raw) or {
		return error('updater.keys: invalid trusted keys JSON: ${err.msg()}')
	}
	mut trusted := map[string]string{}
	for kid, pub_hex in decoded {
		if kid == r'$schema' {
			continue
		}
		derived := key_id_for_public_key(pub_hex)!
		if derived != kid {
			return error('updater.keys: key_id "${kid}" does not match public key "${derived}"')
		}
		trusted[kid] = pub_hex
	}
	if trusted.len == 0 {
		return error('updater.keys: trusted keys map must not be empty')
	}
	return trusted
}
