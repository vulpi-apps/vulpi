// V toolchain and Vulpi module verification before build, dev, run, bundle,
// package, check, and doctor (`#222`).
module main

import os

// toolchain_override_env_var is the environment variable that framework
// developers can set to `1` or `true` to bypass toolchain/module enforcement.
pub const toolchain_override_env_var = 'VULPI_ALLOW_TOOLCHAIN_MISMATCH'

// ParsedVVersion holds the parsed version and commit hash from `v version`.
pub struct ParsedVVersion {
pub:
	// raw is the trimmed first line returned by `v version`.
	raw string
	// version is the semantic version token (e.g. `0.5.3`).
	version string
	// commit is the short or full git commit hash reported by `v version`.
	commit string
	// valid is true when `raw` matched `V <version> [<commit>]`.
	valid bool
}

// ToolchainCheckOptions configures `verify_toolchain_and_module`.
@[params]
pub struct ToolchainCheckOptions {
pub:
	// locked refuses builds when the V compiler or Vulpi module content hash differs (`--locked`).
	locked bool
	// allow_mismatch bypasses V compiler and Vulpi module mismatches (`--allow-version-mismatch`).
	allow_mismatch bool
	// v_version_override overrides `v version` output (primarily for deterministic tests).
	v_version_override ?string
	// module_root_override overrides `find_vulpi_module_root` (primarily for deterministic tests).
	module_root_override ?string
}

// ToolchainVerificationReport captures the structured result of verifying both
// the active V compiler and the installed `vulpi` V module.
pub struct ToolchainVerificationReport {
pub:
	// ok is true when no blocking errors were recorded.
	ok bool
	// overridden is true when `--allow-version-mismatch` or `VULPI_ALLOW_TOOLCHAIN_MISMATCH=1` was active.
	overridden bool
	// v_parsed holds the parsed `v version` result.
	v_parsed ParsedVVersion
	// v_matches_tested is true when `v` matches `tested_v_version` and `tested_v_short_commit`.
	v_matches_tested bool
	// module_root is the resolved active `vulpi` module directory (empty when missing).
	module_root string
	// module_version is the `version` parsed from the active module's `v.mod`.
	module_version string
	// module_commit is the git HEAD commit of `module_root`, when a `.git` directory is present.
	module_commit string
	// module_fingerprint is the SHA-256 content hash of canonical files in `module_root`.
	module_fingerprint string
	// expected_fingerprint is the compile-time `cli_module_fingerprint()`.
	expected_fingerprint string
	// module_missing is true when no `vulpi` module was found.
	module_missing bool
	// module_version_mismatch is true when `module_version != cli_version`.
	module_version_mismatch bool
	// module_fingerprint_mismatch is true when the module content hash differs from the CLI build.
	module_fingerprint_mismatch bool
	// warnings lists non-fatal actionable diagnostics.
	warnings []string
	// errors lists blocking actionable diagnostics.
	errors []string
}

// env_allows_toolchain_mismatch reports whether `VULPI_ALLOW_TOOLCHAIN_MISMATCH`
// is set to a truthy override (`1`, `true`, `yes`).
pub fn env_allows_toolchain_mismatch() bool {
	val := os.getenv(toolchain_override_env_var).trim_space().to_lower()
	return val in ['1', 'true', 'yes']
}

// parse_v_version_output parses the first line of `v version` (e.g. `V 0.5.3 4446856`).
pub fn parse_v_version_output(raw string) ParsedVVersion {
	line := raw.trim_space().split('\n')[0].trim_space()
	if line == '' {
		return ParsedVVersion{}
	}
	parts := line.split(' ').filter(it.trim_space() != '')
	if parts.len < 2 || parts[0].to_lower() != 'v' {
		return ParsedVVersion{
			raw: line
		}
	}
	ver := parts[1].trim_space()
	commit := if parts.len >= 3 { parts[2].trim_space().to_lower() } else { '' }
	return ParsedVVersion{
		raw:     line
		version: ver
		commit:  commit
		valid:   ver != ''
	}
}

// v_version_matches_tested reports whether `parsed` matches the CLI's pinned
// `tested_v_version` and `tested_v_commit`.
pub fn v_version_matches_tested(parsed ParsedVVersion) bool {
	if !parsed.valid || parsed.version != tested_v_version {
		return false
	}
	if parsed.commit == '' {
		return false
	}
	return parsed.commit == tested_v_short_commit
		|| (parsed.commit.len >= 7 && tested_v_commit.starts_with(parsed.commit))
}

// compute_vulpi_module_fingerprint computes the canonical SHA-256 content hash
// of `vulpi_fingerprint_files` inside `vulpi_root`. Returns `('', false)` if any
// canonical file is absent (for example in a partial test fixture).
pub fn compute_vulpi_module_fingerprint(vulpi_root string) (string, bool) {
	if vulpi_root.trim_space() == '' {
		return '', false
	}
	mut contents := []string{cap: vulpi_fingerprint_files.len}
	for rel in vulpi_fingerprint_files {
		full := os.join_path(vulpi_root, rel)
		if !os.is_file(full) {
			return '', false
		}
		data := os.read_file(full) or { return '', false }
		contents << data
	}
	return compute_fingerprint_from_contents(contents), true
}

// read_git_head_commit reads `.git/HEAD` from `dir` without spawning `git`.
pub fn read_git_head_commit(dir string) string {
	if dir.trim_space() == '' {
		return ''
	}
	git_path := os.join_path(dir, '.git')
	mut git_dir := git_path
	if os.is_file(git_path) {
		raw_ptr := os.read_file(git_path) or { return '' }
		if raw_ptr.trim_space().starts_with('gitdir:') {
			rel := raw_ptr.trim_space()['gitdir:'.len..].trim_space()
			git_dir = if os.is_abs_path(rel) { rel } else { os.join_path(dir, rel) }
		}
	}
	head_file := os.join_path(git_dir, 'HEAD')
	head := os.read_file(head_file) or { return '' }
	trimmed := head.trim_space()
	if trimmed.starts_with('ref:') {
		ref_name := trimmed['ref:'.len..].trim_space()
		ref_path := os.join_path(git_dir, ref_name)
		if ref_val := os.read_file(ref_path) {
			return ref_val.trim_space()
		}
		packed := os.read_file(os.join_path(git_dir, 'packed-refs')) or { return '' }
		for line in packed.split_into_lines() {
			t := line.trim_space()
			if t == '' || t.starts_with('#') || t.starts_with('^') {
				continue
			}
			fields := t.split(' ')
			if fields.len >= 2 && fields[1] == ref_name {
				return fields[0]
			}
		}
		return ''
	}
	return trimmed
}

fn short_hash(s string) string {
	return if s.len > 12 { s[..12] } else { s }
}

// verify_toolchain_and_module checks both the active `v` compiler on `PATH`
// and the installed `vulpi` V module (presence, version, and content hash/commit).
pub fn verify_toolchain_and_module(project_dir string, opts ToolchainCheckOptions) ToolchainVerificationReport {
	overridden := opts.allow_mismatch || env_allows_toolchain_mismatch()
	expected_fp := cli_module_fingerprint()
	mut warnings := []string{}
	mut errors := []string{}

	// 1. Verify active V compiler against tested_v_version + tested_v_short_commit.
	v_raw := if ov := opts.v_version_override {
		ov
	} else {
		ok, line := run_command(['v', 'version'])
		if ok { line } else { '' }
	}
	v_parsed := parse_v_version_output(v_raw)
	v_matches := v_version_matches_tested(v_parsed)
	if !v_parsed.valid {
		msg := 'V compiler not found or returned invalid version output ("${v_raw.trim_space()}"). Install tested V ${tested_v_version} (${tested_v_short_commit}) or pass --allow-version-mismatch (or set ${toolchain_override_env_var}=1).'
		if !overridden {
			errors << msg
		} else {
			warnings << msg
		}
	} else if !v_matches {
		msg := 'V compiler mismatch: found "${v_parsed.raw}", tested compiler is V ${tested_v_version} ${tested_v_short_commit} (${tested_v_commit}). Switch to the tested V commit, or pass --allow-version-mismatch (or set ${toolchain_override_env_var}=1).'
		if !overridden {
			if opts.locked {
				errors << msg
			} else {
				warnings << msg
			}
		}
	}

	// 2. Verify active `vulpi` module presence, version, and content hash/commit.
	vulpi_root := if ov := opts.module_root_override {
		ov
	} else {
		find_vulpi_module_root(project_dir)
	}
	if vulpi_root == '' {
		msg := 'vulpi module not found in VMODULES or ~/.vmodules/vulpi (CLI ${cli_version}). Install with `v install --git https://github.com/vulpi-apps/vulpi` or pass --allow-version-mismatch (or set ${toolchain_override_env_var}=1).'
		if !overridden {
			errors << msg
		} else {
			warnings << msg
		}
		return ToolchainVerificationReport{
			ok:                   errors.len == 0
			overridden:           overridden
			v_parsed:             v_parsed
			v_matches_tested:     v_matches
			expected_fingerprint: expected_fp
			module_missing:       true
			warnings:             warnings
			errors:               errors
		}
	}

	vmod := os.read_file(os.join_path(vulpi_root, 'v.mod')) or { '' }
	mod_ver := parse_vmod_field(vmod, 'version')
	mod_commit := read_git_head_commit(vulpi_root)
	mod_fp, has_fp := compute_vulpi_module_fingerprint(vulpi_root)

	mut ver_mismatch := false
	if mod_ver == '' {
		msg := 'vulpi module at "${vulpi_root}" has no version field in v.mod (CLI ${cli_version}). Reinstall with `v install --git https://github.com/vulpi-apps/vulpi` or pass --allow-version-mismatch.'
		if !overridden {
			errors << msg
		} else {
			warnings << msg
		}
	} else if cli_version != '' && mod_ver != cli_version {
		ver_mismatch = true
		msg := 'vulpi module version mismatch: CLI is ${cli_version}, active V module at "${vulpi_root}" is ${mod_ver}. Update with `v install --git https://github.com/vulpi-apps/vulpi` or pass --allow-version-mismatch (or set ${toolchain_override_env_var}=1).'
		if !overridden {
			errors << msg
		} else {
			warnings << msg
		}
	}

	mut fp_mismatch := false
	if has_fp {
		if mod_fp != expected_fp {
			fp_mismatch = true
			commit_note := if mod_commit != '' { ', commit ${short_hash(mod_commit)}' } else { '' }
			msg := 'vulpi module content mismatch: active V module at "${vulpi_root}" (${mod_ver}${commit_note}, hash ${short_hash(mod_fp)}) differs from CLI ${cli_version} (expected hash ${short_hash(expected_fp)}). Reinstall with `v install --git https://github.com/vulpi-apps/vulpi` or pass --allow-version-mismatch (or set ${toolchain_override_env_var}=1).'
			if !overridden {
				if opts.locked {
					errors << msg
				} else {
					warnings << msg
				}
			}
		}
	} else if opts.locked && !overridden {
		fp_mismatch = true
		errors << 'vulpi module at "${vulpi_root}" is missing canonical framework files required to verify content hash under --locked. Reinstall with `v install --git https://github.com/vulpi-apps/vulpi` or pass --allow-version-mismatch.'
	}

	return ToolchainVerificationReport{
		ok:                          errors.len == 0
		overridden:                  overridden
		v_parsed:                    v_parsed
		v_matches_tested:            v_matches
		module_root:                 vulpi_root
		module_version:              mod_ver
		module_commit:               mod_commit
		module_fingerprint:          mod_fp
		expected_fingerprint:        expected_fp
		module_missing:              false
		module_version_mismatch:     ver_mismatch
		module_fingerprint_mismatch: fp_mismatch
		warnings:                    warnings
		errors:                      errors
	}
}

// enforce_toolchain_and_module verifies the V compiler and active Vulpi module,
// emitting non-fatal warnings to stderr and returning an actionable error on failure.
pub fn enforce_toolchain_and_module(project_dir string, locked bool, allow_mismatch bool) ! {
	rep := verify_toolchain_and_module(project_dir,
		locked:         locked
		allow_mismatch: allow_mismatch
	)
	for w in rep.warnings {
		eprintln('warning: ${w}')
	}
	if rep.errors.len > 0 {
		return error(rep.errors.join('\n'))
	}
}
