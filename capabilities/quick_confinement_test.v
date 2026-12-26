module capabilities

import quick

fn test_quick_clean_path_rejects_traversal_and_nul() {
	mut g := quick.StringGenerator{
		max_len: 48
	}
	quick.check(mut g, fn (s string) bool {
		// Injecting a raw `..` segment, percent-encoded traversal, or NUL byte
		// must always be rejected by both clean_path and is_path_allowed.
		for hostile in ['app/${s}/../secret', 'app/%2e%2e/${s}', 'app/${s}\0/tail'] {
			if _ := clean_path(hostile) {
				return false
			}
			if is_path_allowed(['app'], hostile) {
				return false
			}
		}
		return true
	}, quick.Config{
		seed:      42
		max_count: 250
	}) or { panic(err.msg()) }
}

fn test_quick_clean_path_idempotent_and_confined() {
	mut g := quick.StringGenerator{
		max_len: 48
	}
	quick.check(mut g, fn (s string) bool {
		if cleaned := clean_path(s) {
			// Cleaned paths never retain backslashes, NUL bytes, or `..` segments.
			if cleaned.contains('\\') || cleaned.contains('\0') {
				return false
			}
			for seg in cleaned.split('/') {
				if seg == '..' {
					return false
				}
			}
			// Idempotence: cleaning an already cleaned path yields the same result.
			again := clean_path(cleaned) or { return false }
			if again != cleaned {
				return false
			}
		}
		// Confinement: if a path is allowed under `/safe/root`, its cleaned form
		// must equal `safe/root` or start with `safe/root/`.
		candidate := '/safe/root/' + s
		if is_path_allowed(['/safe/root'], candidate) {
			c := clean_path(candidate) or { return false }
			if c != 'safe/root' && !c.starts_with('safe/root/') {
				return false
			}
		}
		return true
	}, quick.Config{
		seed:      1337
		max_count: 300
	}) or { panic(err.msg()) }
}
