// Single-source version and toolchain constants for the native `vulpi` CLI,
// derived directly at compile time from the root `v.mod` and canonical framework files.
module main

import crypto.sha256

// vulpi_version is the canonical single-source Vulpi version read from root v.mod.
pub const vulpi_version = parse_vmod_field($embed_file('../../v.mod').to_string(),
	'version')

// cli_version is the CLI version constant matching `vulpi_version`.
pub const cli_version = vulpi_version

// tested_v_version is the tested V compiler version pinned in CI.
pub const tested_v_version = '0.5.3'

// tested_v_commit is the full 40-char V compiler commit SHA pinned in CI.
pub const tested_v_commit = '4446856e74ef128041009d756a0edbf8967a7130'

// tested_v_short_commit is the short V compiler commit prefix printed by `v version`.
pub const tested_v_short_commit = '4446856'

// vulpi_fingerprint_files lists canonical framework files hashed to detect
// same-version Vulpi module drift across commits.
pub const vulpi_fingerprint_files = [
	'v.mod',
	'plugins/adapters/commands.manifest',
	'capabilities/capabilities.v',
	'ipc/ipc.v',
]

// cli_module_fingerprint returns the deterministic SHA-256 hex digest of the
// canonical Vulpi framework files embedded at CLI build time.
pub fn cli_module_fingerprint() string {
	return compute_fingerprint_from_contents([
		$embed_file('../../v.mod').to_string(),
		$embed_file('../../plugins/adapters/commands.manifest').to_string(),
		$embed_file('../../capabilities/capabilities.v').to_string(),
		$embed_file('../../ipc/ipc.v').to_string(),
	])
}

// compute_fingerprint_from_contents hashes canonical file contents in order.
fn compute_fingerprint_from_contents(contents []string) string {
	mut h := sha256.new()
	for i, name in vulpi_fingerprint_files {
		body := if i < contents.len { contents[i] } else { '' }
		// Normalize CRLF to LF so Windows and POSIX checkouts produce identical fingerprints.
		norm := body.replace('\r\n', '\n')
		h.write('${name}:${norm.len}\n'.bytes()) or {}
		h.write(norm.bytes()) or {}
		h.write([u8(`\n`)]) or {}
	}
	return h.sum([]).hex()
}
