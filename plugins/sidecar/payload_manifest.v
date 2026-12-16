// Whole-payload integrity manifests for `vulpi.plugins.sidecar`.
//
// `SidecarProfile.expected_sha256` only pins the main executable. Sidecars
// that bundle a runtime (scripts, shared libraries, data files) can be
// tampered with through any file next to the executable. A payload manifest
// lists every file of the payload with its SHA-256 digest; the manifest
// itself is pinned by digest in the profile, and verification is strict:
// modified, missing, unlisted, and symlinked files all fail closed.
module sidecar

import os

// max_payload_files bounds the number of manifest entries and walked files.
const max_payload_files = 20000

// max_payload_depth bounds directory nesting while walking a payload.
const max_payload_depth = 32

// PayloadEntry is one manifest line: a relative path and its SHA-256 digest.
pub struct PayloadEntry {
pub:
	// path is a forward-slash path relative to the payload directory.
	path string
	// sha256 is the lowercase 64-hex digest of the file.
	sha256 string
}

// validate_payload_rel_path rejects absolute, traversing, or otherwise
// ambiguous manifest paths.
fn validate_payload_rel_path(rel string) ! {
	if rel == '' || rel.len > 4096 || rel.contains('\0') || rel.contains('\\') || rel.contains('\n')
		|| rel.contains('\r') || rel.starts_with('/') {
		return error('sidecar: invalid payload manifest path')
	}
	if rel.len >= 2 && rel[1] == `:` {
		return error('sidecar: invalid payload manifest path')
	}
	for part in rel.split('/') {
		if part == '' || part == '.' || part == '..' {
			return error('sidecar: invalid payload manifest path')
		}
	}
}

// parse_payload_manifest parses `<sha256-hex>  <relative/path>` lines. Blank
// lines and lines starting with `#` are ignored. Duplicate paths, malformed
// digests, and unsafe paths are rejected.
pub fn parse_payload_manifest(text string) ![]PayloadEntry {
	mut out := []PayloadEntry{}
	mut seen := map[string]bool{}
	for raw in text.split('\n') {
		line := raw.trim_right('\r').trim_space()
		if line == '' || line.starts_with('#') {
			continue
		}
		idx := line.index(' ') or { return error('sidecar: malformed payload manifest line') }
		digest := line[..idx].to_lower()
		mut rel := line[idx..].trim_left(' ')
		rel = rel.trim_left('*')
		if !is_valid_sha256_hex(digest) {
			return error('sidecar: payload manifest digest must be 64 hex characters')
		}
		validate_payload_rel_path(rel)!
		if rel in seen {
			return error('sidecar: duplicate payload manifest path')
		}
		seen[rel] = true
		out << PayloadEntry{
			path:   rel
			sha256: digest
		}
		if out.len > max_payload_files {
			return error('sidecar: payload manifest has too many entries')
		}
	}
	if out.len == 0 {
		return error('sidecar: payload manifest is empty')
	}
	return out
}

// list_payload_files returns the sorted relative paths of every regular file
// under `dir`. Symlinks and special files are rejected.
fn list_payload_files(dir string) ![]string {
	mut out := []string{}
	walk_payload(dir, '', 0, mut out)!
	out.sort()
	return out
}

fn walk_payload(root string, rel string, depth int, mut out []string) ! {
	if depth > max_payload_depth {
		return error('sidecar: payload directory nesting too deep')
	}
	cur := if rel == '' { root } else { os.join_path(root, rel) }
	names := os.ls(cur) or { return error('sidecar: cannot read payload directory') }
	for name in names {
		child_rel := if rel == '' { name } else { '${rel}/${name}' }
		full := os.join_path(root, child_rel)
		if os.is_link(full) {
			return error('sidecar: payload contains a symlink: "${child_rel}"')
		}
		if os.is_dir(full) {
			walk_payload(root, child_rel, depth + 1, mut out)!
		} else if os.is_file(full) {
			out << child_rel
			if out.len > max_payload_files {
				return error('sidecar: payload has too many files')
			}
		} else {
			return error('sidecar: payload contains a special file: "${child_rel}"')
		}
	}
}

// parallel_hash_threshold is the minimum entry count before `verify_payload_manifest`
// fans out file verification across worker threads.
const parallel_hash_threshold = 16

// max_parallel_hash_workers caps concurrent hashing threads for large manifests.
const max_parallel_hash_workers = 4

fn verify_payload_slice(dir string, entries []PayloadEntry, start int, end int) string {
	for i := start; i < end; i++ {
		e := entries[i]
		full := os.join_path(dir, e.path)
		if os.is_link(full) || !os.is_file(full) {
			return 'sidecar: payload file missing: "${e.path}"'
		}
		verify_file_sha256(full, e.sha256) or {
			return 'sidecar: payload integrity verification failed for "${e.path}"'
		}
	}
	return ''
}

// verify_payload_manifest checks that `dir` contains exactly the files listed
// in `entries` with matching digests. `skip_rel` (optional) is a relative path
// excluded from the "unlisted file" check, used for a manifest stored inside
// the payload directory.
pub fn verify_payload_manifest(dir string, entries []PayloadEntry, skip_rel string) ! {
	if !os.is_dir(dir) {
		return error('sidecar: payload directory does not exist')
	}
	actual := list_payload_files(dir)!
	mut listed := map[string]bool{}
	for e in entries {
		listed[e.path] = true
	}
	for rel in actual {
		if rel != skip_rel && rel !in listed {
			return error('sidecar: payload file not in manifest: "${rel}"')
		}
	}
	if entries.len < parallel_hash_threshold {
		err_msg := verify_payload_slice(dir, entries, 0, entries.len)
		if err_msg != '' {
			return error(err_msg)
		}
		return
	}
	workers := if entries.len >= 64 { max_parallel_hash_workers } else { 2 }
	chunk := (entries.len + workers - 1) / workers
	mut threads := []thread string{cap: workers}
	for w in 0 .. workers {
		s := w * chunk
		if s >= entries.len {
			break
		}
		mut e := s + chunk
		if e > entries.len {
			e = entries.len
		}
		threads << spawn verify_payload_slice(dir, entries, s, e)
	}
	results := threads.wait()
	for msg in results {
		if msg != '' {
			return error(msg)
		}
	}
}

// generate_payload_manifest builds manifest text for every regular file under
// `dir`, skipping `skip_rel` (for example the manifest's own relative path).
// Build tooling uses it to emit the manifest; hosts pin the manifest digest.
pub fn generate_payload_manifest(dir string, skip_rel string) !string {
	files := list_payload_files(dir)!
	mut lines := []string{}
	for rel in files {
		if rel == skip_rel {
			continue
		}
		digest := compute_file_sha256(os.join_path(dir, rel))!
		lines << '${digest}  ${rel}'
	}
	return lines.join('\n') + '\n'
}

// check_payload_config validates the payload fields of `profile` and returns
// the canonical payload directory. The executable must live inside it.
fn check_payload_config(profile SidecarProfile, real_exe string) !string {
	if profile.payload_dir.trim_space() == '' || profile.payload_manifest.trim_space() == ''
		|| profile.payload_manifest_sha256.trim_space() == '' {
		return error('sidecar: payload_dir, payload_manifest, and payload_manifest_sha256 must be set together')
	}
	if profile.payload_dir.contains('\0') || profile.payload_manifest.contains('\0')
		|| !os.is_dir(profile.payload_dir) || !os.is_file(profile.payload_manifest) {
		return error('sidecar: payload_dir and payload_manifest must exist')
	}
	dir := os.real_path(profile.payload_dir)
	sep := os.path_separator
	prefix := if dir.ends_with(sep) { dir } else { dir + sep }
	if !real_exe.starts_with(prefix) {
		return error('sidecar: executable must be inside payload_dir')
	}
	return dir
}

// verify_payload verifies the pinned manifest and then the whole payload.
fn verify_payload(profile SidecarProfile, payload_dir string) ! {
	verify_file_sha256(profile.payload_manifest, profile.payload_manifest_sha256) or {
		return error('sidecar: payload manifest digest mismatch')
	}
	text := os.read_file(profile.payload_manifest) or {
		return error('sidecar: cannot read payload manifest')
	}
	entries := parse_payload_manifest(text)!
	mut skip_rel := ''
	real_manifest := os.real_path(profile.payload_manifest)
	sep := os.path_separator
	prefix := if payload_dir.ends_with(sep) { payload_dir } else { payload_dir + sep }
	if real_manifest.starts_with(prefix) {
		skip_rel = real_manifest[prefix.len..].replace('\\', '/')
	}
	verify_payload_manifest(payload_dir, entries, skip_rel)!
}
