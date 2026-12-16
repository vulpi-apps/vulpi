module capabilities

// Property-based and corpus-driven fuzz tests. Seeds live in
// fuzz/corpus/<target>/ and are mutated with a deterministic PRNG. Set
// VULPI_FUZZ_ITERS to raise the mutation count and VULPI_FUZZ_SEED to
// explore a different deterministic stream.
import os

struct FuzzRng {
mut:
	state u64
}

fn new_fuzz_rng(salt u64) FuzzRng {
	seed := os.getenv('VULPI_FUZZ_SEED').u64()
	mut r := FuzzRng{
		state: 0x9e3779b97f4a7c15 ^ (salt * 0x100000001b3) ^ seed
	}
	if r.state == 0 {
		r.state = 1
	}
	return r
}

fn (mut r FuzzRng) next() u64 {
	r.state ^= r.state << 13
	r.state ^= r.state >> 7
	r.state ^= r.state << 17
	return r.state
}

fn (mut r FuzzRng) below(n int) int {
	if n <= 1 {
		return 0
	}
	return int(r.next() % u64(n))
}

fn fuzz_iters() int {
	n := os.getenv('VULPI_FUZZ_ITERS').int()
	if n > 0 {
		return n
	}
	return 3000
}

// fuzz_corpus loads every seed file for `target`. A missing or empty corpus
// fails the test so a deleted seed directory cannot silently disable it.
fn fuzz_corpus(target string) []string {
	dir := os.join_path(os.dir(@FILE), '..', 'fuzz', 'corpus', target)
	files := os.ls(dir) or { panic('missing fuzz corpus ${dir}') }
	mut out := []string{}
	for f in files {
		out << os.read_file(os.join_path(dir, f)) or { panic('unreadable seed ${f}') }
	}
	assert out.len > 0, 'empty fuzz corpus for ${target}'
	return out
}

const fuzz_dictionary = ['..', '/', '\\', '%2e', '%2E', '%00', '%252e', '%5c', '\0', '"', '{',
	'}', ':', ',', '-', '=', 'bytes=', '://', '@', '?', '#', '\n', ' ', '\t', '0', '9',
	'18446744073709551615', '18446744073709551616']

fn (mut r FuzzRng) mutate(seed string) string {
	mut b := seed.bytes()
	rounds := 1 + r.below(4)
	for _ in 0 .. rounds {
		match r.below(6) {
			0 {
				if b.len > 0 {
					b[r.below(b.len)] ^= u8(1 << r.below(8))
				}
			}
			1 {
				if b.len > 0 {
					b.delete(r.below(b.len))
				}
			}
			2 {
				pos := r.below(b.len + 1)
				b.insert(pos, u8(r.next() & 0xff))
			}
			3 {
				tok := fuzz_dictionary[r.below(fuzz_dictionary.len)]
				pos := r.below(b.len + 1)
				b.insert(pos, tok.bytes())
			}
			4 {
				if b.len > 1 {
					cut := r.below(b.len)
					b = b[..cut].clone()
				}
			}
			else {
				if b.len > 0 && b.len < 1024 {
					b << b.clone()
				}
			}
		}
	}
	return b.bytestr()
}

fn (mut r FuzzRng) random_string(max_len int) string {
	n := r.below(max_len + 1)
	mut b := []u8{len: n}
	for i in 0 .. n {
		b[i] = u8(r.next() & 0xff)
	}
	return b.bytestr()
}

fn norm_segments_have_dotdot(path string) bool {
	for seg in path.replace('\\', '/').split('/') {
		if seg == '..' {
			return true
		}
	}
	return false
}

fn decode_once(s string) string {
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		if i + 2 < s.len + 0 && s[i] == `%` && s[i + 1].is_hex_digit() && s[i + 2].is_hex_digit() {
			out << u8(('0x' + s[i + 1..i + 3]).int())
			i += 3
			continue
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

fn test_property_clean_path_and_scopes() {
	mut rng := new_fuzz_rng(21)
	seeds := fuzz_corpus('capability_path')
	for _ in 0 .. fuzz_iters() {
		raw := rng.mutate(seeds[rng.below(seeds.len)])
		if cleaned := clean_path(raw) {
			assert !cleaned.contains_u8(0), 'NUL survived ${raw.bytes()}'
			assert !cleaned.contains('\\')
			assert !cleaned.starts_with('/')
			assert !norm_segments_have_dotdot(cleaned), 'dot-dot survived ${raw.bytes()}'
			mut cur := cleaned
			for _ in 0 .. 3 {
				cur = decode_once(cur)
				assert !norm_segments_have_dotdot(cur), 'encoded dot-dot survived ${raw.bytes()}'
				assert !cur.contains_u8(0), 'encoded NUL survived ${raw.bytes()}'
			}
			again := clean_path(cleaned) or {
				assert false, 'clean_path not stable for ${raw.bytes()}'
				return
			}
			assert again == cleaned
		}
		// Scoped access: allowed implies the cleaned path is inside the scope.
		scope := rng.mutate(seeds[rng.below(seeds.len)])
		if is_path_allowed([scope], raw) {
			cp := clean_path(raw) or {
				assert false, 'allowed path failed clean_path ${raw.bytes()}'
				return
			}
			cs := clean_path(scope) or {
				assert false, 'allowed with unclean scope ${scope.bytes()}'
				return
			}
			assert cs != ''
			assert cp == cs || cp.starts_with(cs + '/')
		}
	}
}

fn random_cap(mut rng FuzzRng, seeds []string) Capability {
	pick := fn [mut rng] (opts []string) string {
		return opts[rng.below(opts.len)]
	}
	mut scopes := []string{}
	for _ in 0 .. rng.below(3) {
		scopes << seeds[rng.below(seeds.len)]
	}
	return Capability{
		window:  pick(['*', 'main', 'aux', ''])
		command: pick(['*', 'fs.read', 'fs.write', 'http.fetch', ''])
		scopes:  scopes
		expires: [i64(0), 50, 150, 1000][rng.below(4)]
	}
}

fn cap_matches_reference(cap Capability, command string, window string, origin string, now i64) bool {
	if cap.expires != 0 && now >= cap.expires {
		return false
	}
	if cap.window != '*' && cap.window != window {
		return false
	}
	if cap.command != '*' && cap.command != command {
		return false
	}
	if cap.scopes.len == 0 {
		return origin == ''
	}
	return '*' in cap.scopes || origin in cap.scopes
}

fn test_property_permission_set_is_deny_by_default() {
	mut rng := new_fuzz_rng(22)
	origins := fuzz_corpus('capability_check')
	commands := ['fs.read', 'fs.write', 'http.fetch', 'shell.exec', '', '*']
	windows := ['main', 'aux', '', '*']
	// An empty set denies every request.
	empty := new_permission_set()
	for _ in 0 .. 200 {
		assert !empty.check_at(commands[rng.below(commands.len)], windows[rng.below(windows.len)],
			origins[rng.below(origins.len)], 100)
	}
	for _ in 0 .. fuzz_iters() {
		mut set := new_permission_set()
		for _ in 0 .. rng.below(4) {
			set.grant(random_cap(mut rng, origins))
		}
		for _ in 0 .. rng.below(3) {
			set.revoke(random_cap(mut rng, origins))
		}
		command := commands[rng.below(commands.len)]
		window := windows[rng.below(windows.len)]
		origin := rng.mutate(origins[rng.below(origins.len)])
		now := [i64(10), 100, 500, 5000][rng.below(4)]
		mut want_allow := false
		mut want_deny := false
		for c in set.allow {
			if cap_matches_reference(c, command, window, origin, now) {
				want_allow = true
			}
		}
		for c in set.deny {
			if cap_matches_reference(c, command, window, origin, now) {
				want_deny = true
			}
		}
		got := set.check_at(command, window, origin, now)
		assert got == (want_allow && !want_deny), 'check_at mismatch command=${command} window=${window} origin=${origin.bytes()}'
		// A denied request must also be denied for every path.
		path := rng.mutate(origins[rng.below(origins.len)])
		if !got {
			assert !set.check_path_at(command, window, origin, path, now)
		}
		// Traversal must never be allowed through the path check.
		if set.check_path_at(command, window, origin, path, now) {
			assert !norm_segments_have_dotdot(path)
			assert !path.contains_u8(0)
		}
	}
}
