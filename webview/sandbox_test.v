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

fn test_release_build_refuses_explicit_sandbox_bypass_env() {
	bypassed := evaluate_sandbox(SandboxProbe{
		disable_env:     '1'
		has_disable_env: true
		bwrap_path:      '/usr/bin/bwrap'
		bwrap_usable:    true
	})
	// Dev build warns without failing when require_sandbox is false.
	enforce_sandbox_policy_for_build(bypassed, false, false)!

	// Release build always fails closed on explicit sandbox bypass env.
	mut refused := false
	enforce_sandbox_policy_for_build(bypassed, false, true) or {
		refused = true
		assert err is SandboxError
		assert err.code() == 5
	}
	assert refused

	// Missing bwrap without explicit bypass still respects require_sandbox in release builds.
	missing_bwrap := evaluate_sandbox(SandboxProbe{})
	enforce_sandbox_policy_for_build(missing_bwrap, false, true)!
	mut refused_required := false
	enforce_sandbox_policy_for_build(missing_bwrap, true, true) or {
		refused_required = true
		assert err is SandboxError
	}
	assert refused_required
}

fn test_hardened_release_defaults_enforces_security_posture() {
	base := Config{
		title:                   'SecureApp'
		width:                   1280
		height:                  800
		url:                     'vulpi://app/index.html'
		debug:                   true
		automation:              true
		allow_remote_navigation: true
		allow_insecure_http:     true
		allow_subframe_origins:  ['https://embed.example.com']
		navigation_allowlist:    ['https://example.com']
		app_id:                  'dev.vulpi.secure'
		min_engine_version:      '2.48.0'
	}
	hard := hardened_release_defaults(base)
	assert hard.title == 'SecureApp'
	assert hard.width == 1280 && hard.height == 800
	assert hard.url == 'vulpi://app/index.html'
	assert hard.app_id == 'dev.vulpi.secure'
	assert hard.min_engine_version == '2.48.0'
	assert !hard.debug
	assert !hard.automation
	assert !hard.allow_remote_navigation
	assert !hard.allow_insecure_http
	assert hard.allow_subframe_origins.len == 0
	assert hard.navigation_allowlist.len == 0
	assert hard.csp == default_csp_header
	assert hard.disable_link_preconnect
	assert hard.disable_webrtc
	assert hard.require_sandbox
	assert hard.engine_policy == .refuse

	// Preserves custom CSP and explicit .block_remote policy.
	custom := hardened_release_defaults(Config{
		csp:           "default-src 'none'"
		engine_policy: .block_remote
	})
	assert custom.csp == "default-src 'none'"
	assert custom.engine_policy == .block_remote
}
