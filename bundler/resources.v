// Production resource packaging for `vulpi.bundler`: declarative file and
// directory mappings (`ResourceEntry`), platform/architecture filtering,
// executable permission preservation, safe symlink containment, destination
// collision detection, and fail-closed Git LFS pointer rejection.
module bundler

import os

// git_lfs_pointer_prefix is the standard header line of an unresolved Git LFS pointer file.
pub const git_lfs_pointer_prefix = 'version https://git-lfs.github.com/spec/v1'

// ResourceEntry declares a file or directory staged into the application's
// platform-native resources directory at bundle time.
pub struct ResourceEntry {
pub:
	// src is the relative source file or directory path inside the project.
	src string
	// dst is the optional relative destination path inside the bundle's
	// resources directory. When empty, defaults to the normalized `src` path.
	dst string
	// os optionally restricts staging to matching target OSes (`linux`, `macos`, `darwin`, `windows`).
	os []string
	// arch optionally restricts staging to matching target architectures (`x86_64`, `amd64`, `aarch64`, `arm64`, `universal`).
	arch []string
	// executable forces `0755` permissions on POSIX when true (in addition to
	// preserving existing executable bits on source files).
	executable bool
}

// StagedResource describes a single resolved file ready to be staged into a bundle.
pub struct StagedResource {
pub:
	// src_abs is the verified absolute source file path.
	src_abs string
	// dst_rel is the normalized destination path relative to the bundle resources root.
	dst_rel string
	// preserve_exec indicates whether the staged file should be marked executable (`0755`) on POSIX.
	preserve_exec bool
}

// is_git_lfs_pointer reports whether `path` is an unresolved Git LFS pointer file
// rather than real binary/asset content.
pub fn is_git_lfs_pointer(path string) !bool {
	if !os.is_file(path) {
		return error('bundler: file not found: "${path}"')
	}
	sz := os.file_size(path)
	if sz == 0 || sz > 1024 {
		return false
	}
	mut f := os.open_file(path, 'rb')!
	defer { f.close() }
	mut buf := []u8{len: int(sz)}
	n := f.read(mut buf) or { return false }
	if n <= 0 {
		return false
	}
	text := buf[..n].bytestr()
	first_line := text.all_before('\n').trim_right('\r')
	return first_line == git_lfs_pointer_prefix && text.contains('oid sha256:')
}

// assert_not_lfs_pointer fails closed when `path` is an unresolved Git LFS pointer.
pub fn assert_not_lfs_pointer(path string, label string) ! {
	if is_git_lfs_pointer(path)! {
		return error('bundler: ${label} "${path}" is an unresolved Git LFS pointer (run `git lfs pull` before bundling)')
	}
}

// normalize_target_os normalizes OS aliases into canonical lowercase names
// (`linux`, `macos`, `windows`).
pub fn normalize_target_os(raw string) string {
	match raw.trim_space().to_lower() {
		'linux' { return 'linux' }
		'macos', 'darwin', 'osx' { return 'macos' }
		'windows', 'win32', 'win' { return 'windows' }
		else { return raw.trim_space().to_lower() }
	}
}

// normalize_target_arch normalizes architecture aliases into canonical names
// (`x86_64`, `aarch64`, `universal`).
pub fn normalize_target_arch(raw string) string {
	match raw.trim_space().to_lower() {
		'x86_64', 'amd64', 'x64' { return 'x86_64' }
		'aarch64', 'arm64' { return 'aarch64' }
		'universal' { return 'universal' }
		else { return raw.trim_space().to_lower() }
	}
}

// host_normalized_arch returns the normalized host CPU architecture.
pub fn host_normalized_arch() string {
	$if arm64 {
		return 'aarch64'
	} $else {
		return 'x86_64'
	}
}

// resource_matches_target reports whether `entry` applies to `(target_os, target_arch)`.
pub fn resource_matches_target(entry ResourceEntry, target_os string, target_arch string) bool {
	if entry.os.len > 0 && target_os.trim_space() != '' {
		want_os := normalize_target_os(target_os)
		mut os_ok := false
		for o in entry.os {
			if normalize_target_os(o) == want_os {
				os_ok = true
				break
			}
		}
		if !os_ok {
			return false
		}
	}
	if entry.arch.len > 0 && target_arch.trim_space() != '' {
		want_arch := normalize_target_arch(target_arch)
		mut arch_ok := false
		for a in entry.arch {
			norm_a := normalize_target_arch(a)
			if norm_a == want_arch || (want_arch == 'universal' && (norm_a == 'aarch64'
				|| norm_a == 'x86_64')) {
				arch_ok = true
				break
			}
		}
		if !arch_ok {
			return false
		}
	}
	return true
}

// validate_resource_entries validates all declarative `ResourceEntry` items
// without touching the filesystem.
pub fn validate_resource_entries(entries []ResourceEntry) ! {
	for entry in entries {
		validate_relative_path('resources.src', entry.src)!
		if entry.dst != '' {
			validate_relative_path('resources.dst', entry.dst)!
		}
		for o in entry.os {
			norm := normalize_target_os(o)
			if norm !in ['linux', 'macos', 'windows'] {
				return error('package resources.os "${o}" is invalid (want linux, macos/darwin, or windows)')
			}
		}
		for a in entry.arch {
			norm := normalize_target_arch(a)
			if norm !in ['x86_64', 'aarch64', 'universal'] {
				return error('package resources.arch "${a}" is invalid (want x86_64/amd64, aarch64/arm64, or universal)')
			}
		}
	}
}

// clean_resource_rel normalizes a validated relative resource path (trimming `./`).
fn clean_resource_rel(rel string) string {
	mut parts := []string{}
	for seg in rel.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		parts << seg
	}
	return parts.join('/')
}

// is_path_within_root reports whether canonical `candidate` is equal to or under `root`.
fn is_path_within_root(candidate string, root string) bool {
	c := candidate.replace('\\', '/').trim_right('/')
	r := root.replace('\\', '/').trim_right('/')
	if r == '' {
		return false
	}
	return c == r || c.starts_with('${r}/')
}

// verify_safe_resource_path ensures `full_path` exists and, if it is or traverses
// a symlink, resolves strictly inside `canonical_source_dir`.
fn verify_safe_resource_path(canonical_source_dir string, full_path string, label string) !string {
	if os.is_link(full_path) {
		if !os.exists(full_path) {
			return error('bundler: resource symlink "${label}" is broken')
		}
		real := os.real_path(full_path)
		if !is_path_within_root(real, canonical_source_dir) {
			return error('bundler: resource symlink "${label}" escapes source directory')
		}
		return real
	}
	if !os.exists(full_path) {
		return error('bundler: resource "${label}" does not exist at "${full_path}"')
	}
	real := os.real_path(full_path)
	if !is_path_within_root(real, canonical_source_dir) {
		return error('bundler: resource "${label}" resolves outside source directory')
	}
	return real
}

// collect_resource_dir_files recursively walks `dir_abs` verifying symlink safety
// and appending relative file paths.
fn collect_resource_dir_files(canonical_source_dir string, dir_abs string, sub string, mut out []string) ! {
	cur := if sub == '' { dir_abs } else { os.join_path(dir_abs, sub) }
	mut entries := os.ls(cur)!
	entries.sort()
	for name in entries {
		rel := if sub == '' { name } else { '${sub}/${name}' }
		full := os.join_path(dir_abs, rel)
		real := verify_safe_resource_path(canonical_source_dir, full, rel)!
		if os.is_dir(real) {
			collect_resource_dir_files(canonical_source_dir, dir_abs, rel, mut out)!
		} else if os.is_file(real) {
			out << rel
		}
	}
}

// resolve_resources resolves all `ResourceEntry` items matching `(target_os, target_arch)`
// inside `source_dir`, checking existence, symlink safety, Git LFS pointers, executable
// mode preservation, and destination collisions before any file is written.
pub fn resolve_resources(source_dir string, entries []ResourceEntry, target_os string, target_arch string) ![]StagedResource {
	validate_resource_entries(entries)!
	if entries.len == 0 {
		return []StagedResource{}
	}
	if !os.is_dir(source_dir) {
		return error('bundler: resource source directory "${source_dir}" does not exist')
	}
	canonical_root := os.real_path(source_dir)
	mut seen_dst := map[string]string{}
	mut out := []StagedResource{}

	for entry in entries {
		if !resource_matches_target(entry, target_os, target_arch) {
			continue
		}
		src_clean := clean_resource_rel(entry.src)
		dst_base := if entry.dst != '' {
			clean_resource_rel(entry.dst)
		} else {
			src_clean
		}
		src_full := os.join_path(source_dir, src_clean)
		real_src := verify_safe_resource_path(canonical_root, src_full, entry.src)!

		if os.is_dir(real_src) {
			mut rels := []string{}
			collect_resource_dir_files(canonical_root, real_src, '', mut rels)!
			rels.sort()
			for rel in rels {
				file_abs := os.join_path(real_src, rel)
				real_file := verify_safe_resource_path(canonical_root, file_abs, '${entry.src}/${rel}')!
				assert_not_lfs_pointer(real_file, 'resource')!
				dst_rel := if dst_base == '' { rel } else { '${dst_base}/${rel}' }
				if prev := seen_dst[dst_rel] {
					return error('bundler: resource destination collision at "${dst_rel}" (from "${prev}" and "${entry.src}/${rel}")')
				}
				seen_dst[dst_rel] = '${entry.src}/${rel}'
				mut is_exec := entry.executable
				$if !windows {
					if !is_exec && os.is_executable(real_file) {
						is_exec = true
					}
				}
				out << StagedResource{
					src_abs:       real_file
					dst_rel:       dst_rel
					preserve_exec: is_exec
				}
			}
		} else if os.is_file(real_src) {
			assert_not_lfs_pointer(real_src, 'resource')!
			if prev := seen_dst[dst_base] {
				return error('bundler: resource destination collision at "${dst_base}" (from "${prev}" and "${entry.src}")')
			}
			seen_dst[dst_base] = entry.src
			mut is_exec := entry.executable
			$if !windows {
				if !is_exec && os.is_executable(real_src) {
					is_exec = true
				}
			}
			out << StagedResource{
				src_abs:       real_src
				dst_rel:       dst_base
				preserve_exec: is_exec
			}
		} else {
			return error('bundler: resource "${entry.src}" is neither a regular file nor a directory')
		}
	}
	out.sort(a.dst_rel < b.dst_rel)
	return out
}

// stage_resources validates and copies all matching `ResourceEntry` files into
// `dest_resources_root`, preserving executable permissions and returning written
// relative paths prefixed with `rel_prefix`.
pub fn stage_resources(source_dir string, entries []ResourceEntry, dest_resources_root string, rel_prefix string, target_os string, target_arch string) ![]string {
	staged := resolve_resources(source_dir, entries, target_os, target_arch)!
	mut written := []string{cap: staged.len}
	clean_prefix := rel_prefix.trim_right('/')
	for item in staged {
		dst_abs := os.join_path(dest_resources_root, item.dst_rel)
		os.mkdir_all(os.dir(dst_abs))!
		os.cp(item.src_abs, dst_abs)!
		$if !windows {
			if item.preserve_exec {
				os.chmod(dst_abs, 0o755)!
			} else {
				os.chmod(dst_abs, 0o644) or {}
			}
		}
		written << if clean_prefix == '' {
			item.dst_rel
		} else {
			'${clean_prefix}/${item.dst_rel}'
		}
	}
	return written
}
