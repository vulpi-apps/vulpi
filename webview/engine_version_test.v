module webview

fn info_for(engine string, raw string) EngineInfo {
	return EngineInfo{
		detected: true
		version:  parse_engine_version(engine, raw) or { panic(err) }
	}
}

// test_parse_engine_version_components checks 1 to 4 component parsing.
fn test_parse_engine_version_components() {
	v := parse_engine_version('webkitgtk', '2.54.3')!
	assert v.major == 2 && v.minor == 54 && v.micro == 3 && v.patch == 0
	w := parse_engine_version('webview2', '131.0.2903.51')!
	assert w.major == 131 && w.patch == 51
	assert parse_engine_version('x', '12')!.major == 12
}

// test_parse_engine_version_ignores_channel_suffix checks trailing text.
fn test_parse_engine_version_ignores_channel_suffix() {
	v := parse_engine_version('webview2', ' 131.0.2903.51 beta ')!
	assert v.patch == 51
}

// test_parse_engine_version_rejects_garbage checks invalid input errors.
fn test_parse_engine_version_rejects_garbage() {
	for bad in ['', 'abc', '.1.2', '9999999999.0'] {
		parse_engine_version('x', bad) or { continue }
		assert false, 'expected error for "${bad}"'
	}
}

// test_engine_version_compare_orders_numerically checks 2.9 < 2.10.
fn test_engine_version_compare_orders_numerically() {
	a := parse_engine_version('webkitgtk', '2.9.0')!
	b := parse_engine_version('webkitgtk', '2.10.0')!
	assert a.compare(b) == -1
	assert b.compare(a) == 1
	assert a.compare(a) == 0
	assert b.at_least(a)
	assert !a.at_least(b)
}

// test_default_floor_is_defined_for_every_engine checks the documented floors.
fn test_default_floor_is_defined_for_every_engine() {
	for e in ['webkitgtk', 'webview2', 'wkwebview', 'android_webview', 'ios_wkwebview'] {
		assert default_min_engine_version(e) != ''
		parse_engine_version(e, default_min_engine_version(e))!
	}
	assert default_min_engine_version('nope') == ''
}

// test_default_floors_reject_eol_engines verifies that outdated desktop and
// mobile engines are rejected under the default floors when policy is refuse.
fn test_default_floors_reject_eol_engines() {
	cfg := Config{
		engine_policy: .refuse
	}
	old_cases := [
		info_for('webkitgtk', '2.44.0'),
		info_for('webview2', '120.0.0.0'),
		info_for('wkwebview', '12.7.6'),
		info_for('android_webview', '120.0.6099.144'),
		info_for('ios_wkwebview', '15.8.2'),
	]
	for old in old_cases {
		mut refused := false
		apply_engine_policy(cfg, old) or {
			refused = true
			assert err is EngineTooOldError
		}
		assert refused, 'expected EngineTooOldError for ${old.version.engine} ${old.version.raw}'
	}

	modern_cases := [
		info_for('webkitgtk', '2.46.0'),
		info_for('webview2', '130.0.2849.46'),
		info_for('wkwebview', '13.0.0'),
		info_for('android_webview', '130.0.6723.58'),
		info_for('ios_wkwebview', '16.0.0'),
	]
	for ok in modern_cases {
		_, warning := apply_engine_policy(cfg, ok)!
		assert warning == '', 'unexpected warning for ${ok.version.engine} ${ok.version.raw}'
	}
}

// test_policy_passes_when_engine_is_new_enough checks no change or warning.
fn test_policy_passes_when_engine_is_new_enough() {
	cfg := Config{
		allow_remote_navigation: true
		engine_policy:           .refuse
	}
	out, warning := apply_engine_policy(cfg, info_for('webkitgtk', '2.54.3'))!
	assert warning == ''
	assert out.allow_remote_navigation
}

// test_policy_warn_continues_with_warning checks the default policy.
fn test_policy_warn_continues_with_warning() {
	cfg := Config{
		allow_remote_navigation: true
	}
	out, warning := apply_engine_policy(cfg, info_for('webkitgtk', '2.30.1'))!
	assert warning.contains('2.30.1')
	assert out.allow_remote_navigation
}

// test_policy_refuse_returns_error checks refuse fails closed.
fn test_policy_refuse_returns_error() {
	cfg := Config{
		min_engine_version: '2.54.3'
		engine_policy:      .refuse
	}
	apply_engine_policy(cfg, info_for('webkitgtk', '2.54.0')) or {
		assert err is EngineTooOldError
		assert err.code() == 5
		return
	}
	assert false, 'expected EngineTooOldError'
}

// test_policy_block_remote_disables_remote_navigation checks the downgrade.
fn test_policy_block_remote_disables_remote_navigation() {
	cfg := Config{
		allow_remote_navigation: true
		navigation_allowlist:    ['https://example.com']
		engine_policy:           .block_remote
	}
	out, warning := apply_engine_policy(cfg, info_for('webkitgtk', '2.30.1'))!
	assert warning != ''
	assert !out.allow_remote_navigation
	assert out.navigation_allowlist.len == 0
	assert !should_allow_popup('https://example.com/x', out)
	assert !check_navigation('https://example.com/x', out)
}

// test_policy_block_remote_rejects_remote_initial_url checks remote url.
fn test_policy_block_remote_rejects_remote_initial_url() {
	cfg := Config{
		url:           'https://example.com/app'
		engine_policy: .block_remote
	}
	apply_engine_policy(cfg, info_for('webkitgtk', '2.30.1')) or {
		assert err is EngineTooOldError
		return
	}
	assert false, 'expected EngineTooOldError'
}

// test_policy_block_remote_allows_local_content checks loopback and vulpi://.
fn test_policy_block_remote_allows_local_content() {
	for url in ['vulpi://app/index.html', 'http://localhost:5173/', 'http://127.0.0.1:8080/'] {
		cfg := Config{
			url:           url
			engine_policy: .block_remote
		}
		out, _ := apply_engine_policy(cfg, info_for('webkitgtk', '2.30.1'))!
		assert out.url == url
	}
}

// test_policy_zero_disables_check checks the opt-out value.
fn test_policy_zero_disables_check() {
	cfg := Config{
		min_engine_version: '0'
		engine_policy:      .refuse
	}
	_, warning := apply_engine_policy(cfg, info_for('webkitgtk', '2.1.0'))!
	assert warning == ''
}

// test_policy_unknown_version_does_not_block checks undetected engines.
fn test_policy_unknown_version_does_not_block() {
	cfg := Config{
		engine_policy: .refuse
	}
	out, warning := apply_engine_policy(cfg, EngineInfo{})!
	assert warning == ''
	assert out.engine_policy == .refuse
}

// test_validate_rejects_bad_min_engine_version checks config validation.
fn test_validate_rejects_bad_min_engine_version() {
	Config{
		min_engine_version: 'latest'
	}.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false, 'expected InvalidConfigError'
}

// test_validate_accepts_min_engine_version checks valid specs.
fn test_validate_accepts_min_engine_version() {
	Config{
		min_engine_version: '2.54.3'
	}.validate()!
	Config{
		min_engine_version: '0'
	}.validate()!
}

// test_engine_info_matches_platform checks the live probe on this host.
fn test_engine_info_matches_platform() {
	info := engine_info()
	$if linux {
		assert info.detected
		assert info.version.engine == 'webkitgtk'
		assert info.version.major >= 2
	}
	if info.detected {
		assert info.version.str().count('.') == 3
	}
}
