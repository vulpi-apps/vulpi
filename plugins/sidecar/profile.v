// Sidecar profile definitions, per-OS/arch externalBin resolution,
// SHA-256 binary integrity checks, strict argument schema validation, and
// clean environment sanitization for `vulpi.plugins.sidecar`.
module sidecar

import crypto.sha256
import os
import regex
import sync
import vulpi.capabilities
import vulpi.plugins.confinement
import vulpi.plugins.paths

// max_sidecar_args caps the default maximum number of dynamic + fixed arguments.
pub const max_sidecar_args = 128

// max_sidecar_arg_len caps the default byte length of a single sidecar argument.
pub const max_sidecar_arg_len = 8192

// hard_max_sidecar_args is the upper OS-safe bound for `SidecarProfile.max_args`.
pub const hard_max_sidecar_args = 4096

// hard_max_sidecar_arg_len is the upper OS-safe bound for `SidecarProfile.max_arg_len`
// (Linux `MAX_ARG_STRLEN` is 128 KiB including the terminating NUL).
pub const hard_max_sidecar_arg_len = 131071

// windows_max_command_line_chars is the Win32 `CreateProcessW` UTF-16 command line
// limit including the terminating NUL character.
pub const windows_max_command_line_chars = 32767

// ArgRuleKind specifies how a dynamic sidecar argument is validated.
pub enum ArgRuleKind {
	// literal matches an exact fixed argument string or boolean flag.
	literal
	// regex matches an argument against a full-string regular expression.
	regex
	// enum_value restricts an argument to an explicit set of allowed strings.
	enum_value
	// path_arg validates a filesystem path and optional `GrantRegistry` access.
	path_arg
}

// ArgRule declares a validation rule for one positional or flagged argument
// accepted by a `SidecarProfile`.
pub struct ArgRule {
pub:
	// name is an optional descriptive label for diagnostics and schemas.
	name string
	// kind chooses the argument validation strategy.
	kind ArgRuleKind = .literal
	// flag optionally specifies a leading flag token (`-i`, `--format`, etc.).
	// When non-empty and `kind == .literal` with `value == ''`, it acts as a
	// standalone flag; otherwise it expects `<flag> <val>` or `<flag>=<val>`.
	flag string
	// value holds the exact allowed string when `kind == .literal`.
	value string
	// pattern holds the regex pattern when `kind == .regex`.
	pattern string
	// allowed_values holds the permitted strings when `kind == .enum_value`.
	allowed_values []string
	// grant_mode sets the required `GrantRegistry` mode when `require_grant` is true.
	grant_mode capabilities.GrantMode = .read
	// require_grant verifies `.path_arg` paths against an attached `GrantRegistry`.
	require_grant bool
	// allow_nonexistent allows `.path_arg` targets that do not yet exist (for outputs).
	allow_nonexistent bool
	// required fails validation if the argument is omitted.
	required bool = true
	// repeatable permits this rule to match multiple arguments up to `max_repeat`.
	repeatable bool
	// max_repeat bounds repeated matches when `repeatable` is true (default 16).
	max_repeat int = 16
	// allow_newlines permits `\n` and `\r` characters in dynamic values matched by
	// this rule (NUL bytes remain strictly forbidden; ignored for `.path_arg`).
	allow_newlines bool
}

// SidecarProfile configures a named, integrity-checked, confined sidecar
// supporting validated dynamic arguments, clean environment isolation,
// streaming I/O, and process-tree containment.
pub struct SidecarProfile {
pub:
	// name is the unique sidecar identifier (`[A-Za-z0-9_-]+`).
	name string
	// executable is the absolute path to the native executable (optional when
	// `external_bin` is supplied).
	executable string
	// external_bin is a bundled external binary base name resolved per OS/arch.
	external_bin string
	// external_bin_dir sets the directory searched for `external_bin`.
	external_bin_dir string
	// expected_sha256 optionally enforces lowercase 64-hex SHA-256 verification
	// of the executable before registration and before every spawn.
	expected_sha256 string
	// payload_dir optionally names the directory holding the whole sidecar
	// payload (scripts, libraries, runtime files). When set together with
	// `payload_manifest_sha256`, every file under it is verified against the
	// manifest before registration and before every spawn. The executable
	// must live inside this directory.
	payload_dir string
	// payload_manifest is the path of the payload manifest file (one
	// `<sha256-hex>  <relative/path>` entry per line). Required with `payload_dir`.
	payload_manifest string
	// payload_manifest_sha256 pins the manifest file itself (64-hex SHA-256),
	// typically compiled into the host. Required with `payload_dir` so the
	// manifest cannot be swapped together with the payload.
	payload_manifest_sha256 string
	// fixed_args lists literal arguments always prepended before dynamic args.
	fixed_args []string
	// arg_rules defines the fail-closed schema for `dynamic_args`.
	arg_rules []ArgRule
	// allow_dynamic_args must be true (with non-empty `arg_rules`) to accept
	// dynamic caller arguments.
	allow_dynamic_args bool
	// max_args optionally overrides `max_sidecar_args` (default 128) up to
	// `hard_max_sidecar_args` (4096). Zero keeps the default.
	max_args int
	// max_arg_len optionally overrides `max_sidecar_arg_len` (default 8192) up to
	// `hard_max_sidecar_arg_len` (131071 bytes). Zero keeps the default.
	max_arg_len int
	// clear_env clears the inherited host environment before applying
	// `allowed_env` and `fixed_env` (default true).
	clear_env bool = true
	// allowed_env lists host environment variable names permitted through.
	allowed_env []string
	// fixed_env holds explicit key/value environment entries set for the child.
	fixed_env map[string]string
	// sanitize_path strips relative/empty/untrusted entries from `PATH` (default true).
	sanitize_path bool = true
	// allowed_path_dirs optionally overrides `PATH` with explicit absolute dirs.
	allowed_path_dirs []string
	// working_dir optionally sets an explicit working directory for the child.
	working_dir string
	// confinement holds the OS-level process containment policy.
	confinement confinement.ConfinementPolicy = confinement.ConfinementPolicy{
		mandatory: false
	}
	// mandatory_confinement requires OS confinement to succeed (fail closed
	// before `exec` if unsupported or rejected).
	mandatory_confinement bool
	// allow_system_runtime allows Linux Landlock read/exec access to standard
	// dynamic-linker runtime paths (`/lib`, `/usr/lib`, `/dev/null`, etc.).
	allow_system_runtime bool = true
	// default_timeout_ms applies a deadline in milliseconds when caller omits it.
	default_timeout_ms int
	// max_output_bytes caps cumulative streamed stdout+stderr bytes (default 16 MiB).
	max_output_bytes u64 = 16 * 1024 * 1024
}

// SidecarProfileSummary exposes safe, non-secret profile metadata via `sidecar.list`.
pub struct SidecarProfileSummary {
pub:
	// name is the registered sidecar command name.
	name string
	// has_arg_rules reports whether dynamic argument rules are configured.
	has_arg_rules bool
	// allow_dynamic_args reports whether validated dynamic arguments are accepted.
	allow_dynamic_args bool
	// mandatory_confinement reports whether OS confinement is mandatory.
	mandatory_confinement bool
	// clear_env reports whether ambient environment clearing is enabled.
	clear_env bool
	// sha256_pinned reports whether the executable has a pinned SHA-256 digest.
	sha256_pinned bool
	// payload_verified reports whether the whole payload is covered by a pinned manifest.
	payload_verified bool
}

// ArgValidationOptions supplies runtime context for dynamic argument checks.
pub struct ArgValidationOptions {
pub:
	// grants optionally validates `.path_arg` rules with `require_grant: true`.
	grants &capabilities.GrantRegistry = unsafe { nil }
	// window_id identifies the requesting window when querying `grants`.
	window_id string = 'main'
}

// host_target_triple returns the Tauri/Bundler canonical target triple for the
// active OS and CPU architecture (`<arch>-<vendor>-<os>`).
pub fn host_target_triple() string {
	arch_str := $if arm64 {
		'aarch64'
	} $else $if amd64 || x64 {
		'x86_64'
	} $else {
		'x86_64'
	}
	$if windows {
		return '${arch_str}-pc-windows-msvc'
	} $else $if macos {
		return '${arch_str}-apple-darwin'
	} $else {
		return '${arch_str}-unknown-linux-gnu'
	}
}

// resolve_bundled_binary locates a bundled external/sidecar executable named
// `name` strictly inside the running application's bundle directories without
// consulting ambient `$PATH`. It checks canonical stripped names first (for
// installed macOS `.app`, Linux `.deb`/AppImage/portable, and Windows bundles)
// and falls back to target-triple-suffixed names for local development builds.
pub fn resolve_bundled_binary(name string) !string {
	exe := os.executable()
	override := paths.trusted_resource_override(exe, os.getenv('VULPI_RESOURCES_DIR'))
	return resolve_bundled_binary_from(exe, name, override)
}

// resolve_bundled_binary_from locates a bundled external/sidecar executable
// named `name` relative to `exe_path` and optional `resource_dir`, never
// consulting `$PATH`.
pub fn resolve_bundled_binary_from(exe_path string, name string, resource_dir string) !string {
	clean_name := name.trim_space()
	if clean_name == '' || clean_name.contains('\0') || clean_name.contains('\n')
		|| clean_name.contains('\r') || clean_name.contains('..') || clean_name.starts_with('/')
		|| clean_name.starts_with('\\') {
		return error('sidecar: invalid bundled binary name "${name}"')
	}
	if clean_name.len >= 2 && clean_name[1] == `:` {
		return error('sidecar: invalid bundled binary name "${name}"')
	}
	exe_ext := $if windows { '.exe' } $else { '' }
	triple := host_target_triple()
	os_tag := $if windows {
		'windows'
	} $else $if macos {
		'darwin'
	} $else {
		'linux'
	}
	arch_tag := $if arm64 { 'arm64' } $else { 'x64' }

	exe_dir := os.dir(exe_path)
	exe_base := os.file_name(exe_path).trim_string_right('.exe')
	parent_dir := os.dir(exe_dir)

	mut search_roots := []string{}
	if exe_dir != '' {
		search_roots << exe_dir
		search_roots << os.join_path(exe_dir, 'bin')
		search_roots << os.join_path(exe_dir, 'resources')
		search_roots << os.join_path(exe_dir, 'resources', 'bin')
	}
	if parent_dir != '' && parent_dir != exe_dir {
		// macOS `<App>.app/Contents/Resources`
		search_roots << os.join_path(parent_dir, 'Resources')
		// Linux `.deb` / AppImage `usr/lib/<app>/resources` and `usr/lib/<app>/bin`
		if exe_base != '' {
			search_roots << os.join_path(parent_dir, 'lib', exe_base, 'bin')
			search_roots << os.join_path(parent_dir, 'lib', exe_base, 'resources')
		}
		// Portable Unix `../resources`
		search_roots << os.join_path(parent_dir, 'resources')
	}
	if resource_dir.trim_space() != '' {
		res_abs := os.abs_path(resource_dir.trim_space())
		if res_abs !in search_roots {
			search_roots << res_abs
			search_roots << os.join_path(res_abs, 'bin')
		}
	}

	norm_name := clean_name.replace('\\', '/')
	leaf := os.file_name(norm_name)
	mut sub_rel_dir := ''
	if slash := norm_name.last_index('/') {
		sub_rel_dir = norm_name[..slash]
	}

	mut candidates := []string{}
	if exe_ext != '' && leaf.to_lower().ends_with(exe_ext) {
		candidates << leaf
	} else {
		candidates << '${leaf}${exe_ext}'
	}
	candidates << '${leaf}-${triple}${exe_ext}'
	$if macos {
		candidates << '${leaf}-universal-apple-darwin'
	}
	candidates << '${leaf}-${os_tag}-${arch_tag}${exe_ext}'

	for root in search_roots {
		dir := if sub_rel_dir != '' { os.join_path(root, sub_rel_dir) } else { root }
		for cand in candidates {
			if cand == '' {
				continue
			}
			full := os.join_path(dir, cand)
			if os.is_file(full) {
				return os.real_path(full)
			}
		}
	}
	return error('sidecar: bundled binary "${name}" (${triple}) not found in application bundle')
}

// resolve_external_bin locates a bundled `externalBin` binary inside `base_dir`
// (or the executable's directory / `bin` / `Resources` subdirectories) using
// target-triple, OS-arch, and plain basename conventions.
pub fn resolve_external_bin(base_dir string, bin_name string) !string {
	clean_name := bin_name.trim_space()
	if clean_name == '' || clean_name.contains('\0') || clean_name.contains('\n')
		|| clean_name.contains('\r') || clean_name.contains('..') {
		return error('sidecar: invalid external_bin "${bin_name}"')
	}
	exe_ext := $if windows { '.exe' } $else { '' }
	triple := host_target_triple()
	os_tag := $if windows {
		'windows'
	} $else $if macos {
		'darwin'
	} $else {
		'linux'
	}
	arch_tag := $if arm64 { 'arm64' } $else { 'x64' }

	mut search_roots := []string{}
	if base_dir.trim_space() != '' {
		resolved_base := os.abs_path(base_dir.trim_space())
		search_roots << resolved_base
		search_roots << os.join_path(resolved_base, 'bin')
		search_roots << os.join_path(resolved_base, 'Resources')
	}
	exe_dir := os.dir(os.executable())
	if exe_dir != '' && exe_dir !in search_roots {
		search_roots << exe_dir
		search_roots << os.join_path(exe_dir, 'bin')
	}

	leaf := os.file_name(clean_name.replace('\\', '/'))
	mut sub_rel_dir := ''
	if slash := clean_name.replace('\\', '/').last_index('/') {
		sub_rel_dir = clean_name.replace('\\', '/')[..slash]
	}

	candidates := [
		'${leaf}-${triple}${exe_ext}',
		'${leaf}-${os_tag}-${arch_tag}${exe_ext}',
		'${leaf}${exe_ext}',
		if exe_ext != '' && leaf.to_lower().ends_with(exe_ext) {
			leaf
		} else {
			''
		},
	]
	for root in search_roots {
		dir := if sub_rel_dir != '' { os.join_path(root, sub_rel_dir) } else { root }
		for cand in candidates {
			if cand == '' {
				continue
			}
			full := os.join_path(dir, cand)
			if os.is_file(full) {
				return os.real_path(full)
			}
		}
	}
	return error('sidecar: external_bin "${bin_name}" (${triple}) not found')
}

// is_valid_sha256_hex reports whether `raw` is a 64-character hex SHA-256 string.
fn is_valid_sha256_hex(raw string) bool {
	if raw.len != 64 {
		return false
	}
	for ch in raw {
		ok := (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`) || (ch >= `A` && ch <= `F`)
		if !ok {
			return false
		}
	}
	return true
}

// compute_file_sha256 streams `path` in 64 KiB chunks and returns its lowercase
// hexadecimal SHA-256 digest without loading the entire file into memory.
pub fn compute_file_sha256(path string) !string {
	if !os.is_file(path) {
		return error('sidecar: executable file not found for SHA-256 check: "${path}"')
	}
	mut f := os.open_file(path, 'rb')!
	defer { f.close() }
	mut h := sha256.new()
	mut buf := []u8{len: 65536}
	for {
		n := f.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		h.write(buf[..n])!
	}
	digest := h.sum([]u8{})
	return digest.hex()
}

// max_verified_digest_cache_entries bounds the in-process verified file digest
// cache so long-running apps cannot accumulate unbounded metadata.
const max_verified_digest_cache_entries = 32768

// FileIdentity captures OS file identity metadata used to key cached SHA-256
// verification results. Any change to device, inode, size, mtime, or ctime
// invalidates the cache entry and forces a full re-hash.
struct FileIdentity {
	dev      u64
	inode    u64
	size     u64
	mtime_ns i64
	ctime_ns i64
}

struct VerifiedDigestEntry {
	identity FileIdentity
	sha256   string
}

@[heap]
struct VerifiedDigestCache {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	entries map[string]VerifiedDigestEntry
	hits    u64
	misses  u64
}

const g_verified_digest_cache = &VerifiedDigestCache{
	mu: sync.new_mutex()
}

// clear_verified_digest_cache removes all cached file verification results so
// subsequent `verify_file_sha256` and `verify_payload_manifest` calls re-hash
// files from disk.
pub fn clear_verified_digest_cache() {
	mut c := unsafe { g_verified_digest_cache }
	c.mu.lock()
	defer { c.mu.unlock() }
	c.entries.clear()
	c.hits = 0
	c.misses = 0
}

fn verified_digest_cache_stats() (u64, u64, int) {
	mut c := unsafe { g_verified_digest_cache }
	c.mu.lock()
	defer { c.mu.unlock() }
	return c.hits, c.misses, c.entries.len
}

fn verified_digest_cache_hit(path string, ident FileIdentity, expected string) bool {
	mut c := unsafe { g_verified_digest_cache }
	c.mu.lock()
	defer { c.mu.unlock() }
	if entry := c.entries[path] {
		if entry.identity == ident && constant_time_eq(entry.sha256, expected) {
			c.hits++
			return true
		}
	}
	c.misses++
	return false
}

fn verified_digest_cache_store(path string, ident FileIdentity, digest string) {
	mut c := unsafe { g_verified_digest_cache }
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.entries.len >= max_verified_digest_cache_entries {
		c.entries.clear()
	}
	c.entries[path] = VerifiedDigestEntry{
		identity: ident
		sha256:   digest
	}
}

fn verified_digest_cache_delete(path string) {
	mut c := unsafe { g_verified_digest_cache }
	c.mu.lock()
	defer { c.mu.unlock() }
	c.entries.delete(path)
}

$if !linux && !macos && !windows {
	fn verify_file_sha256_platform(path string, expected string) ! {
		if os.is_link(path) || !os.is_file(path) {
			return error('sidecar: executable file not found for SHA-256 check: "${path}"')
		}
		st := os.stat(path) or {
			return error('sidecar: cannot stat file for SHA-256 check: "${path}"')
		}
		ident := FileIdentity{
			dev:      st.dev
			inode:    st.inode
			size:     st.size
			mtime_ns: st.mtime
			ctime_ns: st.ctime
		}
		if verified_digest_cache_hit(path, ident, expected) {
			return
		}
		actual := compute_file_sha256(path)!
		if !constant_time_eq(actual, expected) {
			verified_digest_cache_delete(path)
			return error('sidecar: SHA-256 integrity verification failed for "${path}"')
		}
		verified_digest_cache_store(path, ident, expected)
	}
}

// verify_file_sha256 verifies `path` against `expected_hex`, failing closed on
// mismatch, symlinks, or unreadable binaries. Verified digests are cached in
// memory keyed by `(path, dev, inode, size, mtime, ctime)` to avoid redundant
// re-hashing of unchanged files between registration and spawn.
pub fn verify_file_sha256(path string, expected_hex string) ! {
	expected := expected_hex.trim_space().to_lower()
	if !is_valid_sha256_hex(expected) {
		return error('sidecar: expected_sha256 must be a 64-character hex digest')
	}
	verify_file_sha256_platform(path, expected)!
}

fn constant_time_eq(a string, b string) bool {
	if a.len != b.len {
		return false
	}
	mut diff := u8(0)
	for i in 0 .. a.len {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}

// validate_arg_rules verifies every `ArgRule` definition at registration time.
pub fn validate_arg_rules(rules []ArgRule) ! {
	for rule in rules {
		if rule.flag.contains('\0') || rule.flag.contains('\n') || rule.flag.contains('\r') {
			return error('sidecar: ArgRule flag contains invalid control characters')
		}
		if rule.kind == .regex {
			if rule.pattern == '' {
				return error('sidecar: regex ArgRule requires a non-empty pattern')
			}
			_ = regex.regex_opt(rule.pattern) or {
				return error('sidecar: invalid regex pattern "${rule.pattern}": ${err.msg()}')
			}
		} else if rule.kind == .enum_value {
			if rule.allowed_values.len == 0 {
				return error('sidecar: enum_value ArgRule requires non-empty allowed_values')
			}
		}
	}
}

// effective_max_args resolves the active maximum argument count for `profile`.
pub fn effective_max_args(profile SidecarProfile) int {
	if profile.max_args > 0 {
		return profile.max_args
	}
	return max_sidecar_args
}

// effective_max_arg_len resolves the active maximum byte length per argument for `profile`.
pub fn effective_max_arg_len(profile SidecarProfile) int {
	if profile.max_arg_len > 0 {
		return profile.max_arg_len
	}
	return max_sidecar_arg_len
}

// quote_windows_arg quotes a Windows `CreateProcessW` argument token cleanly.
fn quote_windows_arg(arg string) string {
	if arg == '' {
		return '""'
	}
	needs_quote := arg.contains_any(' \t\n\r\v"')
	if !needs_quote {
		return arg
	}
	mut out := []u8{cap: arg.len + 8}
	out << `"`
	mut backslashes := 0
	for ch in arg.bytes() {
		if ch == `\\` {
			backslashes++
		} else if ch == `"` {
			for _ in 0 .. (backslashes * 2 + 1) {
				out << `\\`
			}
			out << `"`
			backslashes = 0
		} else {
			for _ in 0 .. backslashes {
				out << `\\`
			}
			backslashes = 0
			out << ch
		}
	}
	for _ in 0 .. (backslashes * 2) {
		out << `\\`
	}
	out << `"`
	return out.bytestr()
}

// utf16_code_unit_len returns the exact UTF-16 code-unit length of UTF-8 string `s`
// (excluding the terminating NUL).
fn utf16_code_unit_len(s string) int {
	mut units := 0
	for r in s.runes() {
		if u32(r) > 0xffff {
			units += 2
		} else {
			units++
		}
	}
	return units
}

// validate_windows_command_line builds the quoted Win32 `CreateProcessW` command line
// for `executable` and `args` and returns a clear error when it exceeds the 32,767
// UTF-16 character limit (including terminating NUL).
pub fn validate_windows_command_line(executable string, args []string) !string {
	mut quoted_args := []string{cap: args.len + 1}
	quoted_args << quote_windows_arg(executable)
	for a in args {
		quoted_args << quote_windows_arg(a)
	}
	cmd_str := quoted_args.join(' ')
	utf16_len := utf16_code_unit_len(cmd_str)
	if utf16_len + 1 > windows_max_command_line_chars {
		return error('vulpi.plugins.sidecar: Windows command line exceeds CreateProcessW limit (${utf16_len} > ${windows_max_command_line_chars - 1} UTF-16 characters); pass large payloads via stdin or an argument file')
	}
	return cmd_str
}

// validate_dynamic_args prepends `profile.fixed_args` and strictly validates
// every dynamic argument against `profile.arg_rules` (failing closed on unknown
// flags, disallowed values, regex mismatches, path traversals, or ungranted paths).
pub fn validate_dynamic_args(profile SidecarProfile, dynamic_args []string, opts ArgValidationOptions) ![]string {
	mut out := profile.fixed_args.clone()
	if dynamic_args.len == 0 {
		if profile.allow_dynamic_args && profile.arg_rules.len > 0 {
			for r in profile.arg_rules {
				if r.required {
					return error('sidecar: missing required argument for "${profile.name}"')
				}
			}
		}
		return out
	}
	if !profile.allow_dynamic_args || profile.arg_rules.len == 0 {
		return error('sidecar: command "${profile.name}" does not allow dynamic arguments')
	}
	limit_args := effective_max_args(profile)
	limit_arg_len := effective_max_arg_len(profile)
	if out.len + dynamic_args.len > limit_args {
		return error('sidecar: too many arguments (${out.len + dynamic_args.len} > ${limit_args})')
	}
	for raw_arg in dynamic_args {
		if raw_arg.contains('\0') {
			return error('sidecar: dynamic argument contains forbidden NUL byte')
		}
		if raw_arg.len > limit_arg_len {
			return error('sidecar: dynamic argument exceeds ${limit_arg_len} bytes')
		}
	}

	mut flag_indices := []int{}
	mut pos_indices := []int{}
	for idx, r in profile.arg_rules {
		if r.flag != '' {
			flag_indices << idx
		} else {
			pos_indices << idx
		}
	}
	mut used := []int{len: profile.arg_rules.len, init: 0}
	mut pos_cursor := 0
	mut i := 0
	for i < dynamic_args.len {
		tok := dynamic_args[i]
		mut matched_flag := false
		for rule_idx in flag_indices {
			r := profile.arg_rules[rule_idx]
			max_rep := if r.repeatable {
				if r.max_repeat > 0 { r.max_repeat } else { limit_args }
			} else {
				1
			}
			// Standalone flag (`flag: '-y', kind: .literal, value: ''`)
			if tok == r.flag && r.kind == .literal && r.value == '' {
				if used[rule_idx] >= max_rep {
					return error('sidecar: flag "${r.flag}" exceeds allowed count (${max_rep})')
				}
				used[rule_idx]++
				out << tok
				i++
				matched_flag = true
				break
			}
			// Combined `--flag=val`
			if tok.starts_with('${r.flag}=') {
				if used[rule_idx] >= max_rep {
					return error('sidecar: flag "${r.flag}" exceeds allowed count (${max_rep})')
				}
				val := tok[r.flag.len + 1..]
				validated_val := validate_single_rule_value(r, val, opts)!
				used[rule_idx]++
				out << '${r.flag}=${validated_val}'
				i++
				matched_flag = true
				break
			}
			// Separate `-flag <val>`
			if tok == r.flag {
				if used[rule_idx] >= max_rep {
					return error('sidecar: flag "${r.flag}" exceeds allowed count (${max_rep})')
				}
				if i + 1 >= dynamic_args.len {
					return error('sidecar: flag "${r.flag}" requires a value')
				}
				val := dynamic_args[i + 1]
				validated_val := validate_single_rule_value(r, val, opts)!
				used[rule_idx]++
				out << tok
				out << validated_val
				i += 2
				matched_flag = true
				break
			}
		}
		if matched_flag {
			continue
		}
		// Match positional rule(s).
		mut matched_pos := false
		for pos_cursor < pos_indices.len {
			rule_idx := pos_indices[pos_cursor]
			r := profile.arg_rules[rule_idx]
			max_rep := if r.repeatable {
				if r.max_repeat > 0 { r.max_repeat } else { limit_args }
			} else {
				1
			}
			if used[rule_idx] >= max_rep {
				pos_cursor++
				continue
			}
			validated_val := validate_single_rule_value(r, tok, opts) or {
				if !r.required {
					pos_cursor++
					continue
				}
				return err
			}
			used[rule_idx]++
			out << validated_val
			if !r.repeatable || used[rule_idx] >= max_rep {
				pos_cursor++
			}
			i++
			matched_pos = true
			break
		}
		if !matched_pos {
			return error('sidecar: unexpected or disallowed argument "${tok}" for "${profile.name}"')
		}
	}
	for rule_idx, r in profile.arg_rules {
		if r.required && used[rule_idx] == 0 {
			return error('sidecar: missing required argument (${if r.flag != '' {
				r.flag
			} else if r.name != '' {
				r.name
			} else {
				'arg#${rule_idx}'
			}}) for "${profile.name}"')
		}
	}
	return out
}

// validate_single_rule_value validates one dynamic token `val` against `rule`.
fn validate_single_rule_value(rule ArgRule, val string, opts ArgValidationOptions) !string {
	if val.contains('\0') {
		return error('sidecar: argument contains forbidden NUL byte')
	}
	if (!rule.allow_newlines || rule.kind == .path_arg)
		&& (val.contains('\n') || val.contains('\r')) {
		return error('sidecar: argument contains forbidden control character')
	}
	match rule.kind {
		.literal {
			if val != rule.value {
				return error('sidecar: argument "${val}" does not match expected literal "${rule.value}"')
			}
			return val
		}
		.regex {
			mut re := regex.regex_opt(rule.pattern) or {
				return error('sidecar: invalid regex pattern "${rule.pattern}": ${err.msg()}')
			}
			start, end := re.match_string(val)
			if start != 0 || end != val.len {
				return error('sidecar: argument "${val}" rejected by pattern "${rule.pattern}"')
			}
			return val
		}
		.enum_value {
			if val !in rule.allowed_values {
				return error('sidecar: argument "${val}" is not in allowed enum values')
			}
			return val
		}
		.path_arg {
			trimmed := val.trim_space()
			if trimmed == '' {
				return error('sidecar: path argument must not be empty')
			}
			cleaned := capabilities.clean_grant_path(trimmed) or {
				return error('sidecar: invalid path argument "${val}": ${err.msg()}')
			}
			if !rule.allow_nonexistent && !os.exists(cleaned) {
				return error('sidecar: path argument does not exist: "${cleaned}"')
			}
			if rule.require_grant {
				if isnil(opts.grants) {
					return error('sidecar: GrantRegistry required to validate path "${cleaned}"')
				}
				mut gr := unsafe { opts.grants }
				if !gr.check(cleaned, rule.grant_mode, opts.window_id) {
					return error('sidecar: dynamic grant denied (${rule.grant_mode}) for "${cleaned}"')
				}
			}
			return cleaned
		}
	}
}

// sanitize_path_env returns a clean `PATH` containing only canonical, existing,
// non-relative directories (ignoring `.`, empty entries, or relative entries).
pub fn sanitize_path_env(raw_path string, explicit_dirs []string) string {
	sep := $if windows { ';' } $else { ':' }
	src := if explicit_dirs.len > 0 { explicit_dirs } else { raw_path.split(sep) }
	mut clean := []string{}
	mut seen := map[string]bool{}
	for entry in src {
		trimmed := entry.trim_space()
		if trimmed == '' || trimmed == '.' || trimmed.contains('\0') || trimmed.contains('..')
			|| !os.is_abs_path(trimmed) || !os.is_dir(trimmed) {
			continue
		}
		canon := os.real_path(trimmed)
		if canon !in seen {
			seen[canon] = true
			clean << canon
		}
	}
	return clean.join(sep)
}

// build_clean_env constructs a child process environment map list (`KEY=VALUE`)
// honoring `clear_env` (`env_clear()`), `allowed_env`, `fixed_env`, and
// `sanitize_path`. Ambient secrets are never leaked when `clear_env` is true.
pub fn build_clean_env(profile SidecarProfile) []string {
	mut env_map := map[string]string{}
	host_env := os.environ()
	if !profile.clear_env {
		for k, v in host_env {
			env_map[k] = v
		}
	} else {
		for name in profile.allowed_env {
			if name.trim_space() == '' || name.contains('=') || name.contains('\0') {
				continue
			}
			if val := host_env[name] {
				env_map[name] = val
			}
		}
	}
	for k, v in profile.fixed_env {
		if k.trim_space() == '' || k.contains('=') || k.contains('\0') || v.contains('\0') {
			continue
		}
		env_map[k] = v
	}
	if profile.sanitize_path {
		if profile.allowed_path_dirs.len > 0 {
			sanitized := sanitize_path_env('', profile.allowed_path_dirs)
			if sanitized != '' {
				env_map['PATH'] = sanitized
			}
		} else if raw_path := env_map['PATH'] {
			sanitized := sanitize_path_env(raw_path, [])
			if sanitized != '' {
				env_map['PATH'] = sanitized
			} else {
				env_map.delete('PATH')
			}
		}
	}
	mut keys := env_map.keys()
	keys.sort()
	mut out := []string{cap: keys.len}
	for k in keys {
		out << '${k}=${env_map[k]}'
	}
	return out
}
