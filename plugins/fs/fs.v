// Module vulpi.plugins.fs provides scoped filesystem access for Vulpi
// plugins. Naming: this directory is `vulpi/plugins/fs/`, so following
// the sibling rule (`vulpi/plugins` is `vulpi.plugins`), the manifest
// name and import path are `vulpi.plugins.fs`; the V module
// declaration is the last segment, `fs`.
//
// Every operation is confined to one root directory: relative paths
// are cleaned with pure string logic (no cross-module import) and any
// `..` segment, null byte, or absolute path is denied. On POSIX
// systems (`_nix.c.v`), `read`, `read_bytes`, `write`, `write_bytes`,
// `list`, `exists`, `stat`, `mkdir`, `remove`, and `copy` traverse
// components descriptor-by-descriptor using `openat` + `O_NOFOLLOW` +
// `readlinkat` from an open root directory descriptor, closing the
// check-then-open symlink TOCTOU race while still permitting symlinks
// that remain inside the root.
module fs

import os

// NonRegularFileError is returned when a file read or copy encounters a
// directory, FIFO (named pipe), Unix socket, or device node instead of a
// regular file.
pub struct NonRegularFileError {
	Error
pub:
	path      string
	file_type string
	message   string
}

// msg returns the human-readable non-regular file error message.
pub fn (e NonRegularFileError) msg() string {
	return e.message
}

// FileStat describes metadata for an entry inside a `ScopedFs`.
pub struct FileStat {
pub:
	// size is the file size in bytes (0 for directories).
	size i64
	// is_dir reports whether the entry is a directory.
	is_dir bool
	// is_file reports whether the entry is a regular file.
	is_file bool
	// is_link reports whether the entry (or traversed leaf) is a symlink.
	is_link bool
	// modified_at is the last modification Unix timestamp in seconds.
	modified_at i64
	// modified_ms is the last modification Unix timestamp in milliseconds.
	modified_ms i64
	// mode is the POSIX permission/mode bits.
	mode u32
}

// FileTreeNode describes a single node returned by `ScopedFs.tree`.
pub struct FileTreeNode {
pub:
	// path is the root-relative normalized path of the entry.
	path string
	// name is the base filename of the entry.
	name string
	// is_dir reports whether the entry is a directory.
	is_dir bool
	// size is the byte size for files (0 for directories).
	size u64
	// modified_ms is the last modification time in Unix milliseconds.
	modified_ms i64
}

// TreeOptions configures recursive directory traversal in `ScopedFs.tree`.
pub struct TreeOptions {
pub:
	// depth caps recursion depth (<= 0 uses default depth 8).
	depth int = 8
	// max_entries caps total emitted nodes (<= 0 uses default 10000).
	max_entries int = 10000
}

// ExportOptions configures `ScopedFs.export_file`.
pub struct ExportOptions {
pub:
	// overwrite permits replacing an existing destination file.
	overwrite bool
}

// ScopedFs is a filesystem handle confined to a single root directory.
// All paths passed to its methods are relative to `root`.
pub struct ScopedFs {
pub:
	// root is the absolute or relative directory every operation is
	// confined to. It is stored without a trailing separator.
	root string
}

// new_scoped_fs returns a ScopedFs confined to `root`.
// It returns an error when `root` is empty or contains a null byte.
// The root does not need to exist yet; `write` and `mkdir` create
// missing directories inside it.
pub fn new_scoped_fs(root string) !ScopedFs {
	trimmed := root.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.fs: root must not be empty')
	}
	if trimmed.contains('\0') {
		return error('vulpi.plugins.fs: root must not contain null bytes')
	}
	return ScopedFs{
		root: trimmed.trim_right('/\\')
	}
}

// clean_relative returns `path` with empty and `.` segments removed
// and separators normalised to `/`, using pure string logic. It
// returns an error for null bytes, absolute paths, and any `..`
// segment, so a cleaned path can never escape the scope root.
pub fn clean_relative(path string) !string {
	if path.contains('\0') {
		return error('vulpi.plugins.fs: null byte denied in path')
	}
	normalised := path.replace('\\', '/')
	if normalised.starts_with('/') {
		return error('vulpi.plugins.fs: absolute path denied: "${path}"')
	}
	if normalised.len >= 2 && normalised[1] == `:` {
		return error('vulpi.plugins.fs: absolute path denied: "${path}"')
	}
	mut parts := []string{}
	for part in normalised.split('/') {
		if part == '' || part == '.' {
			continue
		}
		if part == '..' {
			return error('vulpi.plugins.fs: path traversal denied: .. segment in "${path}"')
		}
		parts << part
	}
	return parts.join('/')
}

// normalised_for_compare returns `path` with separators normalised
// to `/` and no trailing separator, for containment comparison.
fn normalised_for_compare(path string) string {
	normalised := path.replace('\\', '/')
	if normalised.len > 1 {
		return normalised.trim_right('/')
	}
	return normalised
}

// resolved_existing returns `path` with its deepest existing prefix
// (a dangling symlink counts as existing) resolved via `os.real_path`
// and any not-yet-created tail segments appended unchanged.
fn resolved_existing(path string) string {
	mut cur := os.abs_path(path)
	mut tail := []string{}
	for cur != '' && !os.exists(cur) && !os.is_link(cur) {
		name := os.file_name(cur)
		if name == '' || name == '.' {
			break
		}
		tail.insert(0, name)
		parent := os.dir(cur)
		if parent == cur {
			break
		}
		cur = parent
	}
	mut resolved := normalised_for_compare(os.real_path(cur))
	if resolved == '' {
		resolved = '/'
	}
	for segment in tail {
		if resolved == '/' {
			resolved = '/${segment}'
		} else {
			resolved = '${resolved}/${segment}'
		}
	}
	return resolved
}

// is_inside reports whether resolved `candidate` is `root` or under it.
// Both paths must already be normalised for comparison.
fn is_inside(candidate string, root string) bool {
	if root == '/' {
		return candidate.starts_with('/')
	}
	return candidate == root || candidate.starts_with('${root}/')
}

// check_contained returns an error when the on-disk path `lexical`
// resolves outside the resolved root. The deepest existing ancestor
// is resolved, so escapes through symlinked parents of files that do
// not exist yet are rejected too.
fn (s ScopedFs) check_contained(lexical string, path string) ! {
	resolved_root := resolved_existing(s.root)
	resolved := resolved_existing(lexical)
	if !is_inside(resolved, resolved_root) {
		return error('vulpi.plugins.fs: symlink escape denied: "${path}" resolves outside the root')
	}
}

// resolve returns the on-disk path for the relative `path` inside the
// root. An empty (or `.`) path resolves to the root itself. It returns
// an error when `path` would escape the root lexically or, once
// symlinks in its existing prefix are resolved, on disk.
pub fn (s ScopedFs) resolve(path string) !string {
	cleaned := clean_relative(path)!
	lexical := if cleaned == '' { s.root } else { '${s.root}/${cleaned}' }
	s.check_contained(lexical, path)!
	return lexical
}

// read returns the UTF-8/text contents of the file at the relative `path`.
// It uses descriptor-relative `openat` + `O_NOFOLLOW` on POSIX and returns
// an error when the path escapes the root or the file cannot be read.
pub fn (s ScopedFs) read(path string) !string {
	bytes := s.read_bytes(path)!
	return bytes.bytestr()
}

// read_bytes returns the raw bytes of the file at the relative `path`.
// It uses descriptor-relative `openat` + `O_NOFOLLOW` on POSIX, or Android
// `ContentResolver` for `content://` URIs.
pub fn (s ScopedFs) read_bytes(path string) ![]u8 {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned)!
		return content_uri_read_bytes(target)
	}
	return platform_read_bytes(s.root, cleaned, path)
}

// write writes `content` to the file at the relative `path`, creating
// missing parent directories inside the root via descriptor-relative
// traversal.
pub fn (s ScopedFs) write(path string, content string) ! {
	s.write_bytes(path, content.bytes())!
}

// write_bytes writes raw `data` to the file at the relative `path`,
// creating missing parent directories inside the root via
// descriptor-relative traversal (`openat` + `O_NOFOLLOW` + `mkdirat`),
// or Android `ContentResolver` for `content://` URIs.
pub fn (s ScopedFs) write_bytes(path string, data []u8) ! {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned)!
		content_uri_write_bytes(target, data)!
		return
	}
	if cleaned == '' {
		return error('vulpi.plugins.fs: cannot write to root directory')
	}
	platform_write_bytes(s.root, cleaned, path, data)!
}

// append appends UTF-8 `content` to the file at the relative `path`, creating
// missing parent directories and the file if it does not exist.
pub fn (s ScopedFs) append(path string, content string) ! {
	s.append_bytes(path, content.bytes())!
}

// append_bytes appends raw `data` to the file at the relative `path`, creating
// missing parent directories and the file if needed, while enforcing symlink
// containment and rejecting non-regular files.
pub fn (s ScopedFs) append_bytes(path string, data []u8) ! {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		mut existing := []u8{}
		if s.exists(path) {
			existing = s.read_bytes(path)!
		}
		existing << data
		s.write_bytes(path, existing)!
		return
	}
	if cleaned == '' {
		return error('vulpi.plugins.fs: cannot append to root directory')
	}
	platform_append_bytes(s.root, cleaned, path, data)!
}

// list returns the sorted entry names inside the directory at the
// relative `path`. An empty path lists the root itself. It returns an
// error when the path escapes the root or cannot be listed.
pub fn (s ScopedFs) list(path string) ![]string {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned)!
		mut entries := content_uri_list(target)!
		entries.sort()
		return entries
	}
	mut entries := platform_list_dir(s.root, cleaned, path)!
	entries.sort()
	return entries
}

// exists reports whether the relative `path` exists inside the root.
// A path that escapes the root never exists for this handle.
pub fn (s ScopedFs) exists(path string) bool {
	cleaned := clean_relative(path) or { return false }
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned) or { return false }
		return content_uri_exists(target)
	}
	return platform_exists(s.root, cleaned, path)
}

// stat returns metadata for `path` inside the root, following in-root
// symlinks while rejecting symlink escapes outside the root.
pub fn (s ScopedFs) stat(path string) !FileStat {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned)!
		return content_uri_stat(target)
	}
	return platform_stat(s.root, cleaned, path)
}

// lstat returns metadata for `path` inside the root without following a
// symlink or Windows reparse point at the final path component. Parent
// directory symlinks are still verified to remain inside the root.
pub fn (s ScopedFs) lstat(path string) !FileStat {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned)!
		return content_uri_stat(target)
	}
	return platform_lstat(s.root, cleaned, path)
}

// stat_path returns cross-platform filesystem metadata for `path` (following
// symlinks / Windows reparse points), supporting Unicode paths on Linux,
// macOS, and Windows.
pub fn stat_path(path string) !FileStat {
	if path.trim_space() == '' || path.contains('\0') {
		return error('vulpi.plugins.fs: invalid path')
	}
	return platform_stat_path(path)
}

// lstat_path returns cross-platform filesystem metadata for `path` without
// following a symlink or Windows reparse point at the final component,
// supporting Unicode paths on Linux, macOS, and Windows.
pub fn lstat_path(path string) !FileStat {
	if path.trim_space() == '' || path.contains('\0') {
		return error('vulpi.plugins.fs: invalid path')
	}
	return platform_lstat_path(path)
}

// mkdir creates the directory at `path` (including missing parents)
// inside the root using descriptor-relative `mkdirat` + `O_NOFOLLOW`.
pub fn (s ScopedFs) mkdir(path string) ! {
	cleaned := clean_relative(path)!
	platform_mkdir(s.root, cleaned, path)!
}

// remove deletes a file or empty directory at `path` inside the root
// without following symlinks outside the root. Refuses removing root.
pub fn (s ScopedFs) remove(path string) ! {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned)!
		content_uri_remove(target)!
		return
	}
	if cleaned == '' {
		return error('vulpi.plugins.fs: cannot remove scope root')
	}
	platform_remove(s.root, cleaned, path)!
}

// copy copies a regular file from `src` to `dst` inside the root using
// descriptor-relative opens for both source and destination.
pub fn (s ScopedFs) copy(src string, dst string) ! {
	src_clean := clean_relative(src)!
	dst_clean := clean_relative(dst)!
	if src_clean == '' || dst_clean == '' {
		return error('vulpi.plugins.fs: copy source and destination must be file paths')
	}
	platform_copy(s.root, src_clean, src, dst_clean, dst)!
}

// has_link_below reports whether any path component along `path` under the
// scope root is a symbolic link or Windows reparse point.
pub fn (s ScopedFs) has_link_below(path string) !bool {
	cleaned := clean_relative(path)!
	return platform_has_link_below(s.root, cleaned, path)
}

// write_bytes_atomic writes `data` atomically using an exclusive temporary
// file, `fchmod(mode)`, `fsync`, and `renameat` inside the scope root, or via
// Android `ContentResolver` for `content://` URIs.
pub fn (s ScopedFs) write_bytes_atomic(path string, data []u8, mode u32) ! {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		target := resolve_content_uri_child(s.root, cleaned)!
		content_uri_write_bytes(target, data)!
		return
	}
	if cleaned == '' {
		return error('vulpi.plugins.fs: cannot overwrite scope root')
	}
	actual_mode := if mode == 0 { u32(0o600) } else { mode }
	platform_write_bytes_atomic(s.root, cleaned, path, data, actual_mode)!
}

// move moves or renames a file or directory from `src` to `dst` inside root.
pub fn (s ScopedFs) move(src string, dst string) ! {
	src_clean := clean_relative(src)!
	dst_clean := clean_relative(dst)!
	if src_clean == '' || dst_clean == '' {
		return error('vulpi.plugins.fs: move source and destination must be non-empty paths')
	}
	platform_move(s.root, src_clean, src, dst_clean, dst)!
}

// canonical_path resolves `path` inside the scope root and returns its canonical
// absolute path verified not to escape the scope root.
pub fn (s ScopedFs) canonical_path(path string) !string {
	cleaned := clean_relative(path)!
	if s.is_content_uri() {
		return resolve_content_uri_child(s.root, cleaned)
	}
	return platform_canonical_path(s.root, cleaned, path)
}

// tree traverses `path` recursively inside the scope root, bounded by
// `opts.depth` and `opts.max_entries`, skipping escaping symlinks.
pub fn (s ScopedFs) tree(path string, opts TreeOptions) ![]FileTreeNode {
	cleaned := clean_relative(path)!
	max_depth := if opts.depth <= 0 { 8 } else { opts.depth }
	max_entries := if opts.max_entries <= 0 { 10000 } else { opts.max_entries }
	root_stat := s.stat(cleaned)!
	if !root_stat.is_dir {
		return error('vulpi.plugins.fs: tree path is not a directory: "${path}"')
	}
	mut nodes := []FileTreeNode{cap: 64}
	s.walk_tree(cleaned, 1, max_depth, max_entries, mut nodes)!
	return nodes
}

// walk_tree appends sorted descendants under `dir_rel` up to `max_depth` and `max_entries`.
fn (s ScopedFs) walk_tree(dir_rel string, cur_depth int, max_depth int, max_entries int, mut nodes []FileTreeNode) ! {
	if cur_depth > max_depth || nodes.len >= max_entries {
		return
	}
	mut entries := s.list(dir_rel)!
	entries.sort()
	for name in entries {
		if nodes.len >= max_entries {
			return
		}
		if name.starts_with('.vulpi.tmp.') {
			continue
		}
		child_rel := if dir_rel == '' { name } else { '${dir_rel}/${name}' }
		st := s.stat(child_rel) or { continue }
		if st.is_link {
			// Skip symlinks during recursive tree enumeration to prevent cycles/escapes.
			continue
		}
		size_u64 := if st.is_dir || st.size <= 0 { u64(0) } else { u64(st.size) }
		mod_ms := if st.modified_ms != 0 { st.modified_ms } else { st.modified_at * 1000 }
		nodes << FileTreeNode{
			path:        child_rel
			name:        name
			is_dir:      st.is_dir
			size:        size_u64
			modified_ms: mod_ms
		}
		if st.is_dir && cur_depth < max_depth && nodes.len < max_entries {
			s.walk_tree(child_rel, cur_depth + 1, max_depth, max_entries, mut nodes)!
		}
	}
}

// export_file copies a scoped file at `src` to an external destination path
// `dst_abs` (or Android `content://` URI) atomically with mode `0600`,
// respecting `opts.overwrite`.
pub fn (s ScopedFs) export_file(src string, dst_abs string, opts ExportOptions) !string {
	if dst_abs.trim_space() == '' || dst_abs.contains('\0') {
		return error('vulpi.plugins.fs: invalid export destination path')
	}
	if is_content_uri(dst_abs) {
		data := s.read_bytes(src)!
		dst_scope := new_content_uri_fs(dst_abs)!
		if !opts.overwrite && dst_scope.exists('') {
			return error('vulpi.plugins.fs: export destination already exists: "${dst_abs}"')
		}
		dst_scope.write_bytes('', data)!
		return dst_scope.root
	}
	mut effective_dst := dst_abs
	if is_file_uri(dst_abs) {
		effective_dst = file_uri_to_local_path(dst_abs)!
	}
	if !os.is_abs_path(effective_dst) {
		return error('vulpi.plugins.fs: export destination must be an absolute path: "${dst_abs}"')
	}
	if !opts.overwrite && os.exists(effective_dst) {
		return error('vulpi.plugins.fs: export destination already exists: "${dst_abs}"')
	}
	data := s.read_bytes(src)!
	parent := os.dir(effective_dst)
	leaf := os.file_name(effective_dst)
	if leaf == '' || leaf == '.' || leaf == '..' {
		return error('vulpi.plugins.fs: invalid export destination filename: "${dst_abs}"')
	}
	os.mkdir_all(parent)!
	dst_scope := new_scoped_fs(parent)!
	dst_scope.write_bytes_atomic(leaf, data, 0o600)!
	return dst_scope.canonical_path(leaf) or { effective_dst }
}
