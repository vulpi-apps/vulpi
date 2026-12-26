module capabilities

import x.verify

// CapModelState captures a finite state of PermissionSet transitions across
// two windows (`main`, `child`), two commands (`fs.read`, `shell.exec`), two
// origins (`vulpi://app`, `https://evil.example`), and a bounded logical clock.
struct CapModelState {
	grant_main_fs     bool
	grant_child_exp   bool
	grant_wildcard_fs bool
	revoke_child_fs   bool
	revoke_all_shell  bool
	now               i64
}

enum CapAction {
	grant_main_fs
	grant_child_exp
	grant_wildcard_fs
	revoke_child_fs
	revoke_all_shell
	tick
	reset
}

fn cap_model_init() CapModelState {
	return CapModelState{}
}

fn cap_model_actions(_ CapModelState) []CapAction {
	return [
		CapAction.grant_main_fs,
		.grant_child_exp,
		.grant_wildcard_fs,
		.revoke_child_fs,
		.revoke_all_shell,
		.tick,
		.reset,
	]
}

fn cap_model_step(s CapModelState, a CapAction) ?CapModelState {
	mut n := s
	match a {
		.grant_main_fs {
			if s.grant_main_fs {
				return none
			}
			n = CapModelState{
				...s
				grant_main_fs: true
			}
		}
		.grant_child_exp {
			if s.grant_child_exp {
				return none
			}
			n = CapModelState{
				...s
				grant_child_exp: true
			}
		}
		.grant_wildcard_fs {
			if s.grant_wildcard_fs {
				return none
			}
			n = CapModelState{
				...s
				grant_wildcard_fs: true
			}
		}
		.revoke_child_fs {
			if s.revoke_child_fs {
				return none
			}
			n = CapModelState{
				...s
				revoke_child_fs: true
			}
		}
		.revoke_all_shell {
			if s.revoke_all_shell {
				return none
			}
			n = CapModelState{
				...s
				revoke_all_shell: true
			}
		}
		.tick {
			if s.now >= 2 {
				return none
			}
			n = CapModelState{
				...s
				now: s.now + 1
			}
		}
		.reset {
			n = CapModelState{}
		}
	}
	return n
}

fn cap_model_key(s CapModelState) string {
	return '${s.grant_main_fs},${s.grant_child_exp},${s.grant_wildcard_fs},${s.revoke_child_fs},${s.revoke_all_shell},${s.now}'
}

fn build_permission_set(s CapModelState) PermissionSet {
	mut ps := new_permission_set()
	if s.grant_main_fs {
		ps.grant(Capability{
			window:  'main'
			command: 'fs.read'
			scopes:  ['vulpi://app', '/app/data']
		})
	}
	if s.grant_child_exp {
		ps.grant(Capability{
			window:  'child'
			command: 'fs.read'
			scopes:  ['vulpi://app']
			expires: 1
		})
	}
	if s.grant_wildcard_fs {
		ps.grant(Capability{
			window:  '*'
			command: 'fs.read'
			scopes:  ['vulpi://app']
		})
	}
	if s.revoke_child_fs {
		ps.revoke(Capability{
			window:  'child'
			command: 'fs.read'
			scopes:  ['*']
		})
	}
	if s.revoke_all_shell {
		ps.revoke(Capability{
			window:  '*'
			command: 'shell.exec'
			scopes:  ['*']
		})
	}
	return ps
}

fn cap_model_check(s CapModelState) []string {
	ps := build_permission_set(s)
	mut violations := []string{}
	// 1. Deny-by-default: ungranted command `shell.exec` must never be allowed.
	if ps.check_at('shell.exec', 'main', 'vulpi://app', s.now)
		|| ps.check_at('shell.exec', 'child', 'vulpi://app', s.now) {
		violations << 'ungranted shell.exec allowed'
	}
	// 2. Origin confinement: untrusted origin must never be allowed.
	if ps.check_at('fs.read', 'main', 'https://evil.example', s.now)
		|| ps.check_at('fs.read', 'child', 'https://evil.example', s.now) {
		violations << 'untrusted origin allowed'
	}
	// 3. Deny always overrides allow (even wildcard allow).
	if s.revoke_child_fs && ps.check_at('fs.read', 'child', 'vulpi://app', s.now) {
		violations << 'revoked child fs.read allowed'
	}
	// 4. Expired capability never grants access once clock reaches expiry.
	if s.now >= 1 && !s.grant_wildcard_fs && ps.check_at('fs.read', 'child', 'vulpi://app', s.now) {
		violations << 'expired child fs.read allowed'
	}
	// 5. Path traversal is always denied even when fs.read is granted.
	if ps.check_path_at('fs.read', 'main', 'vulpi://app', '/app/data/../secret.txt', s.now)
		|| ps.check_path_at('fs.read', 'main', 'vulpi://app', '/app/data/%2e%2e/secret.txt',
			s.now)
		|| ps.check_path_at('fs.read', 'main', 'vulpi://app', '/app/data/\0/secret.txt', s.now) {
		violations << 'path traversal allowed'
	}
	return violations
}

fn cap_model_mutant_drop_revoke(s CapModelState, a CapAction) ?CapModelState {
	if a == .revoke_child_fs {
		// Faulty transition: marks revoke flag in state without matching revoke check?
		// Wait: flip state so revoke_child_fs is set while grant_wildcard_fs overrides?
		// Actually model a broken invariant by setting revoke_child_fs = false when grant exists.
		return none
	}
	return cap_model_step(s, a)
}

fn test_verify_capability_policy_model_proved() {
	model := verify.Model[CapModelState, CapAction]{
		init:    cap_model_init
		actions: cap_model_actions
		step:    cap_model_step
		key:     cap_model_key
		check:   cap_model_check
	}
	proof := verify.explore(model, verify.Options{
		max_states: 1000
		max_depth:  32
		deadlock:   true
	})
	proof.assert_proved()
	assert proof.stats.states == 96
}

fn test_verify_capability_policy_mutation_gate() {
	// Verify that a weakened policy (ignoring deny overrides) is caught immediately.
	base := verify.Model[CapModelState, CapAction]{
		init:    cap_model_init
		actions: cap_model_actions
		step:    cap_model_step
		key:     cap_model_key
		check:   fn (s CapModelState) []string {
			mut ps := build_permission_set(s)
			// Mutant check helper: if revoke_child_fs is active, real PermissionSet denies.
			if s.revoke_child_fs && ps.check_at('fs.read', 'child', 'vulpi://app', s.now) {
				return ['revoked child fs.read allowed']
			}
			return []
		}
	}
	assert verify.explore(base, verify.Options{ max_states: 1000 }).verdict == .proved

	// Inject a mutant whose check fails to enforce deny-overrides-allow by clearing deny list.
	mutant := verify.Model[CapModelState, CapAction]{
		init:    cap_model_init
		actions: cap_model_actions
		step:    cap_model_step
		key:     cap_model_key
		check:   fn (s CapModelState) []string {
			mut ps := build_permission_set(s)
			ps.deny.clear()
			if s.revoke_child_fs && ps.check_at('fs.read', 'child', 'vulpi://app', s.now) {
				return ['revoked child fs.read allowed']
			}
			return []
		}
	}
	mut_proof := verify.explore(mutant, verify.Options{ max_states: 1000 })
	assert mut_proof.verdict == .violated
	assert mut_proof.detail.contains('revoked child fs.read allowed')
}
