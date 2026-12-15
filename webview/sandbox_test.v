module webview

fn test_sandbox_enabled_when_bwrap_usable_and_env_unset() {
	st := evaluate_sandbox(SandboxProbe{
		bwrap_path:   '/usr/bin/bwrap'
		bwrap_usable: true
	})
	assert st.state == .enabled
	assert st.is_enabled()
	assert st.reasons.len == 0
}

fn test_sandbox_disabled_by_danger_env() {
	st := evaluate_sandbox(SandboxProbe{
		disable_env:     '1'
		has_disable_env: true
		bwrap_path:      '/usr/bin/bwrap'
		bwrap_usable:    true
	})
	assert st.state == .disabled
	assert !st.is_enabled()
	assert st.reasons.len == 1
	assert st.reasons[0].contains(sandbox_disable_env)
}

fn test_sandbox_env_set_to_zero_does_not_disable() {
	st := evaluate_sandbox(SandboxProbe{
		disable_env:     '0'
		has_disable_env: true
		bwrap_path:      '/usr/bin/bwrap'
		bwrap_usable:    true
	})
	assert st.state == .enabled
}

fn test_sandbox_env_set_but_empty_disables() {
	st := evaluate_sandbox(SandboxProbe{
		has_disable_env: true
		bwrap_path:      '/usr/bin/bwrap'
		bwrap_usable:    true
	})
	assert st.state == .disabled
}

fn test_sandbox_disabled_when_bwrap_missing() {
	st := evaluate_sandbox(SandboxProbe{})
	assert st.state == .disabled
	assert st.reasons.len == 1
	assert st.reasons[0].contains('bwrap was not found')
}

fn test_sandbox_disabled_when_bwrap_cannot_unshare() {
	st := evaluate_sandbox(SandboxProbe{
		bwrap_path:   '/usr/bin/bwrap'
		bwrap_usable: false
	})
	assert st.state == .disabled
	assert st.reasons[0].contains('user namespace')
}

fn test_sandbox_reports_every_reason() {
	st := evaluate_sandbox(SandboxProbe{
		disable_env:     '1'
		has_disable_env: true
	})
	assert st.reasons.len == 2
	assert st.summary().contains('disabled')
	assert st.summary().contains(sandbox_disable_env)
}

fn test_enforce_sandbox_policy_refuses_only_when_required() {
	disabled := SandboxStatus{
		state:   .disabled
		reasons: ['bwrap was not found in PATH']
	}
	enforce_sandbox_policy(disabled, false)!
	mut refused := false
	enforce_sandbox_policy(disabled, true) or {
		refused = true
		assert err is SandboxError
		assert err.code() == 5
	}
	assert refused
	enforce_sandbox_policy(SandboxStatus{ state: .enabled }, true)!
	enforce_sandbox_policy(SandboxStatus{ state: .not_applicable }, true)!
}

fn test_sandbox_state_str() {
	assert SandboxState.enabled.str() == 'enabled'
	assert SandboxState.disabled.str() == 'disabled'
	assert SandboxState.not_applicable.str() == 'not_applicable'
}
