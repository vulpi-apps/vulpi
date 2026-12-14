// Target-aware external binary / sidecar resolution for `vulpi.bundler`.
// Resolves target-triple-suffixed or plain auxiliary executables for Linux,
// macOS, and Windows targets, strips target triples into canonical bundle
// executable names, rejects unresolved Git LFS pointers, and detects name
// collisions before writing any bundle files.
module bundler

import os

// known_target_triple_suffixes lists canonical Rust/Tauri/Vulpi target-triple
// suffixes stripped when staging external binaries into a bundle.
pub const known_target_triple_suffixes = [
	'-x86_64-unknown-linux-gnu',
	'-aarch64-unknown-linux-gnu',
	'-x86_64-unknown-linux-musl',
	'-aarch64-unknown-linux-musl',
	'-aarch64-apple-darwin',
	'-x86_64-apple-darwin',
	'-universal-apple-darwin',
	'-x86_64-pc-windows-msvc',
	'-aarch64-pc-windows-msvc',
	'-x86_64-pc-windows-gnu',
	'-aarch64-pc-windows-gnu',
]

// ResolvedExternalBin represents a single verified external/sidecar binary
// ready to be copied into a bundle's executable directory.
pub struct ResolvedExternalBin {
pub:
	// declared is the original relative path declared in `PackageConfig.external_bins`.
	declared string
	// src_abs is the verified absolute source file path inside `source_dir`.
	src_abs string
	// canonical_name is the executable filename inside the bundle (target triple stripped).
	canonical_name string
	// target_triple is the canonical target triple used for resolution.
	target_triple string
}

// canonical_target_triple returns the primary target triple for `(target_os, target_arch)`.
pub fn canonical_target_triple(target_os string, target_arch string) string {
	norm_os := normalize_target_os(target_os)
	norm_arch := if target_arch.trim_space() != '' {
		normalize_target_arch(target_arch)
	} else {
		host_normalized_arch()
	}
	return match norm_os {
		'macos' {
			if norm_arch == 'universal' {
				'universal-apple-darwin'
			} else if norm_arch == 'aarch64' {
				'aarch64-apple-darwin'
			} else {
				'x86_64-apple-darwin'
			}
		}
		'windows' {
			if norm_arch == 'aarch64' {
				'aarch64-pc-windows-msvc'
			} else {
				'x86_64-pc-windows-msvc'
			}
		}
		else {
			if norm_arch == 'aarch64' {
				'aarch64-unknown-linux-gnu'
			} else {
				'x86_64-unknown-linux-gnu'
			}
		}
	}
}

// strip_target_triple strips a known target-triple suffix (and optional `.exe`
// suffix before matching) from `name`, returning the bare executable stem.
pub fn strip_target_triple(name string) string {
	base := base_name(name)
	mut stem := base
	mut had_exe := false
	if stem.to_lower().ends_with('.exe') && stem.len > 4 {
		stem = stem[..stem.len - 4]
		had_exe = true
	}
	for suffix in known_target_triple_suffixes {
		if stem.ends_with(suffix) && stem.len > suffix.len {
			return stem[..stem.len - suffix.len]
		}
	}
	if had_exe {
		return stem
	}
	return base
}

// canonical_external_bin_name returns the canonical executable filename for
// `rel` on `target_os` (target triple stripped; `.exe` appended on Windows).
pub fn canonical_external_bin_name(rel string, target_os string) string {
	stem := strip_target_triple(rel)
	if normalize_target_os(target_os) == 'windows' {
		if stem.to_lower().ends_with('.exe') {
			return stem
		}
		return '${stem}.exe'
	}
	return stem
}

// has_explicit_target_triple reports whether `rel` already ends with a known
// target-triple suffix (with or without `.exe`).
fn has_explicit_target_triple(rel string) bool {
	base := base_name(rel)
	mut stem := base
	if stem.to_lower().ends_with('.exe') && stem.len > 4 {
		stem = stem[..stem.len - 4]
	}
	for suffix in known_target_triple_suffixes {
		if stem.ends_with(suffix) && stem.len > suffix.len {
			return true
		}
	}
	return false
}

// candidate_triples_for_target returns the prioritized list of target-triple
// suffixes to probe for `(target_os, target_arch)`.
fn candidate_triples_for_target(target_os string, target_arch string) []string {
	norm_os := normalize_target_os(target_os)
	norm_arch := if target_arch.trim_space() != '' {
		normalize_target_arch(target_arch)
	} else {
		host_normalized_arch()
	}
	return match norm_os {
		'macos' {
			if norm_arch == 'universal' {
				['universal-apple-darwin']
			} else if norm_arch == 'aarch64' {
				['aarch64-apple-darwin', 'universal-apple-darwin']
			} else {
				['x86_64-apple-darwin', 'universal-apple-darwin']
			}
		}
		'windows' {
			if norm_arch == 'aarch64' {
				['aarch64-pc-windows-msvc', 'aarch64-pc-windows-gnu']
			} else {
				['x86_64-pc-windows-msvc', 'x86_64-pc-windows-gnu']
			}
		}
		else {
			if norm_arch == 'aarch64' {
				['aarch64-unknown-linux-gnu', 'aarch64-unknown-linux-musl']
			} else {
				['x86_64-unknown-linux-gnu', 'x86_64-unknown-linux-musl']
			}
		}
	}
}

// resolve_external_bin_for_target resolves a single declared external binary
// (`declared`) inside `source_dir` for `(target_os, target_arch)`. It supports
// both target-triple-suffixed files and plain names, fails closed on missing,
// ambiguous, or unresolved Git LFS pointer files.
pub fn resolve_external_bin_for_target(source_dir string, declared string, target_os string, target_arch string) !ResolvedExternalBin {
	validate_relative_path('external_bins', declared)!
	norm_os := normalize_target_os(target_os)
	triple := canonical_target_triple(norm_os, target_arch)
	canon_name := canonical_external_bin_name(declared, norm_os)
	ext := if norm_os == 'windows' { '.exe' } else { '' }

	// Case 1: Caller explicitly declared a triple-suffixed path (e.g. `bin/ffmpeg-aarch64-apple-darwin`).
	if has_explicit_target_triple(declared) {
		src := resolve_bundle_source(source_dir, 'external_bin', declared)!
		assert_not_lfs_pointer(src, 'external_bin')!
		return ResolvedExternalBin{
			declared:       declared
			src_abs:        src
			canonical_name: canon_name
			target_triple:  triple
		}
	}

	// Case 2: Canonical/plain declaration (e.g. `binaries/ffmpeg`).
	// Strip any trailing `.exe` on the declared stem before appending target triples.
	mut declared_stem := declared
	if declared_stem.to_lower().ends_with('.exe') && declared_stem.len > 4 {
		declared_stem = declared_stem[..declared_stem.len - 4]
	}

	triples := candidate_triples_for_target(norm_os, target_arch)
	mut matched_triples := []string{}
	mut matched_paths := []string{}
	for cand_triple in triples {
		cand_rel := '${declared_stem}-${cand_triple}${ext}'
		if src := resolve_bundle_source(source_dir, 'external_bin', cand_rel) {
			matched_triples << cand_triple
			matched_paths << src
		}
	}

	// On Linux/Windows, having both `-gnu` and `-musl` (or `-msvc` and `-gnu`)
	// simultaneously for the same arch is ambiguous unless one is explicitly specified.
	if matched_paths.len > 1 && norm_os != 'macos' {
		return error('bundler: ambiguous external_bin "${declared}" for ${norm_os}/${target_arch}: multiple matching binaries found (${matched_triples.join(', ')})')
	}
	if matched_paths.len >= 1 {
		assert_not_lfs_pointer(matched_paths[0], 'external_bin')!
		return ResolvedExternalBin{
			declared:       declared
			src_abs:        matched_paths[0]
			canonical_name: canon_name
			target_triple:  matched_triples[0]
		}
	}

	// Fallback to plain binary name (`<declared><ext>` or `<declared>`).
	mut plain_candidates := []string{}
	if ext != '' && !declared.to_lower().ends_with(ext) {
		plain_candidates << '${declared}${ext}'
	}
	plain_candidates << declared
	for cand_rel in plain_candidates {
		if src := resolve_bundle_source(source_dir, 'external_bin', cand_rel) {
			assert_not_lfs_pointer(src, 'external_bin')!
			return ResolvedExternalBin{
				declared:       declared
				src_abs:        src
				canonical_name: canon_name
				target_triple:  triple
			}
		}
	}

	return error('bundler: external_bin "${declared}" not found for target ${triple} in "${source_dir}"')
}

// resolve_external_bins_for_target resolves all declared `external_bins` for
// `(target_os, target_arch)`, failing closed on missing files, LFS pointers,
// ambiguity, or canonical name collisions (including against `main_bin_name`).
pub fn resolve_external_bins_for_target(source_dir string, declared_bins []string, main_bin_name string, target_os string, target_arch string) ![]ResolvedExternalBin {
	mut resolved := []ResolvedExternalBin{cap: declared_bins.len}
	mut seen := map[string]string{}
	if main_bin_name != '' {
		seen[main_bin_name] = '<main binary>'
	}
	for eb in declared_bins {
		item := resolve_external_bin_for_target(source_dir, eb, target_os, target_arch)!
		if prev := seen[item.canonical_name] {
			return error('bundler: external_bin collision for canonical executable "${item.canonical_name}" (between "${prev}" and "${eb}")')
		}
		seen[item.canonical_name] = eb
		resolved << item
	}
	return resolved
}
