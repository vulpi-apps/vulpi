module capabilities

import time

// test_check_allows_granted_capability covers the allow path.
fn test_check_allows_granted_capability() {
	mut set := new_permission_set()
	set.grant(Capability{
		window:  'main'
		command: 'fs.read'
		scopes:  ['https://localhost']
	})
	assert set.check_at('fs.read', 'main', 'https://localhost', 100)
}

// test_check_denies_by_default covers deny-by-default on an empty set.
fn test_check_denies_by_default() {
	set := new_permission_set()
	assert !set.check_at('fs.read', 'main', 'https://localhost', 100)
	assert !set.check('fs.read', 'main', 'https://localhost')
}

// test_check_denies_ungranted_command covers deny-by-default for a
// command that was never granted.
fn test_check_denies_ungranted_command() {
	mut set := new_permission_set()
	set.grant(Capability{
		window:  'main'
		command: 'fs.read'
	})
	assert !set.check_at('fs.write', 'main', '', 100)
	assert !set.check_at('fs.read', 'other', '', 100)
	assert !set.check_at('fs.read', 'main', 'https://evil.example', 100)
}

// test_check_deny_overrides_allow covers deny-overrides.
fn test_check_deny_overrides_allow() {
	mut set := new_permission_set()
	set.grant(Capability{
		window:  '*'
		command: '*'
	})
	set.revoke(Capability{
		window:  'main'
		command: 'fs.read'
	})
	assert !set.check_at('fs.read', 'main', '', 100)
	assert set.check_at('fs.read', 'other', '', 100)
}

// test_check_expired_capability_denies covers expiry.
fn test_check_expired_capability_denies() {
	mut set := new_permission_set()
	set.grant(Capability{
		window:  'main'
		command: 'fs.read'
		expires: 50
	})
	assert set.check_at('fs.read', 'main', '', 49)
	assert !set.check_at('fs.read', 'main', '', 50)
	assert !set.check_at('fs.read', 'main', '', 51)
}

fn test_permission_checks_use_unix_seconds_for_expiry() {
	now := time.now().unix()
	mut set := new_permission_set()
	set.grant(Capability{
		window:  'main'
		command: 'fs.read'
		scopes:  ['data']
		expires: now + 3600
	})
	set.revoke(Capability{
		window:  'main'
		command: 'fs.read'
		scopes:  ['data']
		expires: now - 3600
	})
	assert set.check('fs.read', 'main', 'data')
	assert set.check_path('fs.read', 'main', 'data', 'data/file.txt')
}

// test_is_path_allowed_inside_scope covers an in-scope path.
fn test_is_path_allowed_inside_scope() {
	assert is_path_allowed(['data'], 'data/file.txt')
	assert is_path_allowed(['data', 'cache'], 'cache/a/b.txt')
	assert is_path_allowed(['data'], 'data/./file.txt')
	assert !is_path_allowed(['data'], 'other/file.txt')
	assert !is_path_allowed([], 'data/file.txt')
}

// test_is_path_allowed_denies_traversal covers traversal denial including
// backslashes, null bytes, and URI-encoded / double-encoded traversal.
fn test_is_path_allowed_denies_traversal() {
	assert !is_path_allowed(['data'], '../secret.txt')
	assert !is_path_allowed(['data'], 'data/../secret.txt')
	assert !is_path_allowed(['data'], 'data/../../secret.txt')
	assert !is_path_allowed(['data'], '..\\secret.txt')
	assert !is_path_allowed(['..'], 'data/file.txt')
	assert !is_path_allowed(['data'], 'data/%2e%2e/secret.txt')
	assert !is_path_allowed(['data'], 'data/%2E%2E%5Csecret.txt')
	assert !is_path_allowed(['data'], 'data/..%2fsecret.txt')
	assert !is_path_allowed(['data'], 'data/%252e%252e%252fsecret.txt')
	assert !is_path_allowed(['data'], 'data/file\x00.txt')
	assert !is_path_allowed(['data'], 'data/file%00.txt')
}

// test_check_path_scoped covers the combined command and path check.
fn test_check_path_scoped() {
	mut set := new_permission_set()
	set.grant(Capability{
		window:  'main'
		command: 'fs.read'
		scopes:  ['data']
	})
	assert set.check_path_at('fs.read', 'main', 'data', 'data/file.txt', 100)
	assert !set.check_path_at('fs.read', 'main', 'data', 'data/../secret.txt', 100)
	assert !set.check_path_at('fs.read', 'main', 'data', 'other/file.txt', 100)
	assert !set.check_path_at('fs.write', 'main', 'data', 'data/file.txt', 100)
}

// test_clean_path covers pure string path cleaning and adversarial encodings.
fn test_clean_path() {
	assert clean_path('data//a/./b.txt')! == 'data/a/b.txt'
	assert clean_path('data/hello%20world.txt')! == 'data/hello%20world.txt'
	for bad in ['../secret.txt', '%2e%2e/secret', 'a\\..\\b', 'a\x00b', 'a%00b', '%252e%252e'] {
		mut failed := false
		clean_path(bad) or {
			failed = err.msg().contains('traversal')
		}
		assert failed, 'expected traversal error for ${bad}'
	}
}

// test_load_manifest_json_vulpi_config covers parsing vulpi.config.json
// with per-window, per-origin, path-scope, HTTP host, and navigation rules.
fn test_load_manifest_json_vulpi_config() {
	raw := '{
		"id": "dev.vulpi.notes",
		"name": "Vulpi Notes",
		"version": "1.0.0",
		"entry": "main.v",
		"allowed_origins": ["vulpi://app"],
		"windows": [
			{
				"id": "main",
				"title": "Notes",
				"width": 900,
				"height": 700,
				"allow": [
					{"command": "fs.read", "paths": ["notes", "notes/public"]},
					{"commands": ["storage.get", "storage.set"]}
				],
				"deny": [
					{"command": "fs.write"}
				]
			}
		],
		"capabilities": {
			"allow": [
				{"window": "*", "command": "os.info"}
			],
			"deny": [
				{"window": "secondary", "command": "os.info"}
			],
			"http": {
				"allowed_hosts": ["api.example.com", "localhost"]
			},
			"remote": {
				"allow_remote": true,
				"navigation_allowlist": ["https://docs.example.com"]
			}
		}
	}'
	cfg := load_manifest_json(raw)!
	assert cfg.app_id == 'dev.vulpi.notes'
	assert cfg.name == 'Vulpi Notes'
	assert cfg.entry == 'main.v'
	assert cfg.is_http_host_allowed('API.EXAMPLE.COM:443')
	assert !cfg.is_http_host_allowed('evil.example.com')

	perms := cfg.to_permission_set()
	assert perms.check('os.info', 'main', 'vulpi://app')
	assert !perms.check('os.info', 'secondary', 'vulpi://app')
	assert perms.check('storage.get', 'main', 'vulpi://app')
	assert !perms.check('storage.get', 'other', 'vulpi://app')
	assert !perms.check('fs.write', 'main', 'vulpi://app')
	assert perms.check_path('fs.read', 'main', 'notes', 'notes/a.txt')
	assert !perms.check_path('fs.read', 'main', 'notes', '../secret.txt')

	assert cfg.is_navigation_allowed('vulpi://app/index.html')
	assert cfg.is_navigation_allowed('https://docs.example.com/guide')
	assert !cfg.is_navigation_allowed('https://evil.example.com/')
	assert !cfg.is_navigation_allowed('http://docs.example.com/')
	assert !cfg.is_navigation_allowed('javascript:alert(1)')
	cred_url := 'https://' + 'user:pass@docs.example.com/'
	assert !cfg.is_navigation_allowed(cred_url)
}

// test_load_manifest_json_empty_denies_all covers deny-by-default manifest.
fn test_load_manifest_json_empty_denies_all() {
	cfg := load_manifest_json('{}')!
	perms := cfg.to_permission_set()
	assert !perms.check('os.info', 'main', '')
	assert !cfg.is_http_host_allowed('example.com')
	assert !cfg.is_navigation_allowed('https://example.com/')
	assert cfg.is_navigation_allowed('vulpi://app/')
}

// test_load_manifest_json_rejects_invalid_inputs covers manifest validation errors.
fn test_load_manifest_json_rejects_invalid_inputs() {
	bad := [
		'',
		'[]',
		'{broken',
		'{"allow":[{"command":""}]}',
		'{"allow":[{"command":"fs.read","paths":["../escape"]}]}',
		'{"http_allowed_hosts":["*.example.com"]}',
		'{"navigation_allowlist":["javascript:alert(1)"]}',
	]
	for item in bad {
		mut failed := false
		load_manifest_json(item) or { failed = true }
		assert failed, 'expected invalid manifest to fail: ${item}'
	}
}

// test_load_manifest_json_accepts_dollar_schema verifies that `"$schema"` is
// cleanly ignored/accepted by `load_manifest_json`.
fn test_load_manifest_json_accepts_dollar_schema() {
	raw := '{"\$schema":"https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json","app_id":"dev.vulpi.typed","capabilities":{"allow":[{"window":"main","command":"fs.read","paths":["\$APP_DATA"],"origins":["vulpi://app"]}],"http":{"allowed_hosts":["api.example.com"]}}}'
	cfg := load_manifest_json(raw)!
	assert cfg.app_id == 'dev.vulpi.typed'
	assert cfg.to_permission_set().check('fs.read', 'main', 'vulpi://app')
	assert cfg.is_http_host_allowed('api.example.com')
}

fn test_clean_path_single_component_normalization() {
	assert clean_path('///blob-1')! == 'blob-1'
	assert clean_path('/.hidden')! == '.hidden'
	assert clean_path('name..txt')! == 'name..txt'
	assert clean_path('/file%20name')! == 'file%20name'
	assert clean_path('///')! == ''
	assert clean_path('/.')! == ''
	assert clean_path('/dir\\file')! == 'dir/file'
}

fn test_clean_path_checks_each_encoded_layer_before_returning_name() {
	for path in ['/.%2e', '/%252e%252e%255csecret', '/a%2500b'] {
		mut rejected := false
		clean_path(path) or { rejected = err.msg().contains('traversal') }
		assert rejected, 'expected rejection for ${path}'
	}
}

fn test_dev_origins_manifest_gating_and_release_exclusion() ! {
	raw := '{
		"id": "dev.vulpi.app",
		"devUrl": "http://localhost:5173",
		"allowed_origins": ["vulpi://app"],
		"dev_origins": ["http://localhost:5173"],
		"windows": [
			{
				"id": "main",
				"dev_origins": ["http://localhost:4173"],
				"allow": [
					{ "command": "window.show", "dev_origins": ["http://localhost:5173"] },
					{ "command": "window.hide" }
				]
			}
		],
		"allow": [
			{ "window": "main", "command": "app.ping", "dev_origins": ["http://localhost:5173"] },
			{ "window": "main", "command": "app.prod_only", "origins": ["vulpi://app"] }
		]
	}'
	cfg := load_manifest_json(raw)!
	assert cfg.dev_url == 'http://localhost:5173'
	assert cfg.dev_origins == ['http://localhost:5173']
	assert cfg.windows[0].dev_origins == ['http://localhost:4173']

	// Default to_permission_set() excludes dev_origins.
	default_perms := cfg.to_permission_set()
	assert default_perms.check('app.prod_only', 'main', 'vulpi://app')
	assert !default_perms.check('app.ping', 'main', 'http://localhost:5173')
	assert !default_perms.check('app.ping', 'main', 'vulpi://app')
	assert !default_perms.check('window.show', 'main', 'http://localhost:5173')
	assert !default_perms.check('window.hide', 'main', 'http://localhost:5173')

	// Non-release with matching active_dev_origin grants ONLY matching dev origin.
	dev_perms := cfg.to_permission_set_internal(PermissionSetOptions{
		include_dev_origins: true
		active_dev_origin:   'http://localhost:5173'
	}, false)
	assert dev_perms.check('app.ping', 'main', 'http://localhost:5173')
	assert dev_perms.check('window.show', 'main', 'http://localhost:5173')
	assert dev_perms.check('window.hide', 'main', 'http://localhost:5173')
	assert !dev_perms.check('window.hide', 'main', 'http://localhost:4173')
	assert !dev_perms.check('app.prod_only', 'main', 'http://localhost:5173')

	// Public to_permission_set_with_options honors build release mode (-prod / -d vulpi_release).
	pub_dev_perms := cfg.to_permission_set_with_options(
		include_dev_origins: true
		active_dev_origin:   'http://localhost:5173'
	)
	$if prod || vulpi_release ? {
		assert !pub_dev_perms.check('app.ping', 'main', 'http://localhost:5173')
		assert !pub_dev_perms.check('window.show', 'main', 'http://localhost:5173')
		assert !pub_dev_perms.check('window.hide', 'main', 'http://localhost:5173')
	} $else {
		assert pub_dev_perms.check('app.ping', 'main', 'http://localhost:5173')
		assert pub_dev_perms.check('window.show', 'main', 'http://localhost:5173')
		assert pub_dev_perms.check('window.hide', 'main', 'http://localhost:5173')
	}
	assert !pub_dev_perms.check('window.hide', 'main', 'http://localhost:4173')
	assert !pub_dev_perms.check('app.prod_only', 'main', 'http://localhost:5173')

	// Release builds ignore dev_origins completely even if include_dev_origins is true.
	rel_perms := cfg.to_permission_set_internal(PermissionSetOptions{
		include_dev_origins: true
		active_dev_origin:   'http://localhost:5173'
	}, true)
	assert rel_perms.check('app.prod_only', 'main', 'vulpi://app')
	assert !rel_perms.check('app.ping', 'main', 'http://localhost:5173')
	assert !rel_perms.check('app.ping', 'main', 'vulpi://app')
	assert !rel_perms.check('window.show', 'main', 'http://localhost:5173')
	assert !rel_perms.check('window.hide', 'main', 'http://localhost:5173')
}

fn test_manifest_json_decode_error_omits_secret_snippets() {
	secret_raw := '{"api_secret":"SUPER_SECRET_VALUE_999", broken_token}'
	mut err_msg := ''
	load_manifest_json(secret_raw) or { err_msg = err.msg() }
	assert err_msg != ''
	assert !err_msg.contains('SUPER_SECRET_VALUE_999')
	assert !err_msg.contains('api_secret')
	assert !err_msg.contains('broken_token')
}

fn test_window_create_policy_manifest_parsing_and_matching() {
	raw := '{
		"id": "dev.vulpi.multi",
		"windows": [
			{
				"id": "main",
				"url": "vulpi://app/index.html",
				"allow": [
					{
						"command": "window.create",
						"origins": ["vulpi://app"],
						"allowed_labels": ["settings", "preview-*"],
						"allowed_urls": ["vulpi://app/settings", "vulpi://app/preview/"]
					}
				]
			},
			{
				"id": "settings",
				"url": "vulpi://app/settings",
				"allow": [{ "command": "storage.get", "origins": ["vulpi://app"] }]
			}
		]
	}'
	cfg := load_manifest_json(raw)!
	main_pol := cfg.window_create_policy_for('main')
	assert main_pol.is_label_allowed('settings')
	assert main_pol.is_label_allowed('preview-1')
	assert !main_pol.is_label_allowed('admin')
	assert main_pol.is_url_allowed('vulpi://app/settings')
	assert main_pol.is_url_allowed('vulpi://app/preview/doc-42')
	assert !main_pol.is_url_allowed('https://evil.example/')
	assert !main_pol.is_url_allowed('javascript:alert(1)')

	// Secondary window has no window.create policy (deny by default).
	settings_pol := cfg.window_create_policy_for('settings')
	assert !settings_pol.is_label_allowed('settings')
	assert !settings_pol.is_url_allowed('vulpi://app/settings')

	// Per-window permissions are isolated by label.
	perms := cfg.to_permission_set()
	assert perms.check('window.create', 'main', 'vulpi://app')
	assert !perms.check('window.create', 'settings', 'vulpi://app')
	assert perms.check('storage.get', 'settings', 'vulpi://app')
	assert !perms.check('storage.get', 'main', 'vulpi://app')
}
