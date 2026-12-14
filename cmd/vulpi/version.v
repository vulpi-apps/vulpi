// Single-source version constants for the native `vulpi` CLI,
// derived directly at compile time from the root `v.mod`.
module main

// vulpi_version is the canonical single-source Vulpi version read from root v.mod.
pub const vulpi_version = parse_vmod_field($embed_file('../../v.mod').to_string(),
	'version')

// cli_version is the CLI version constant matching `vulpi_version`.
pub const cli_version = vulpi_version
