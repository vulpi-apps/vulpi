module capabilities

fn test_platform_filtering_android_capability_absent_on_desktop() ! {
	raw := '{
  "app_id": "com.example.plat",
  "allowed_origins": ["vulpi://app"],
  "windows": [
    {
      "id": "main",
      "allow": [
        { "command": "fs.read" },
        { "command": "haptics.impact", "platforms": ["android"] },
        { "command": "menu.set", "platforms": ["desktop"] },
        { "command": "camera.capture", "platforms": ["mobile"] }
      ]
    },
    {
      "id": "mobile_overlay",
      "platforms": ["android", "ios"],
      "allow": ["share.text"]
    }
  ]
}'
	manifest := load_manifest_json(raw)!

	for desktop_plat in ['linux', 'macos', 'windows'] {
		pset := manifest.to_permission_set_with_options(target_platform: desktop_plat)
		assert pset.check('fs.read', 'main', 'vulpi://app')
		assert pset.check('menu.set', 'main', 'vulpi://app')
		assert !pset.check('haptics.impact', 'main', 'vulpi://app')
		assert !pset.check('camera.capture', 'main', 'vulpi://app')
		assert !pset.check('share.text', 'mobile_overlay', 'vulpi://app')
	}

	android_pset := manifest.to_permission_set_with_options(target_platform: 'android')
	assert android_pset.check('fs.read', 'main', 'vulpi://app')
	assert android_pset.check('haptics.impact', 'main', 'vulpi://app')
	assert android_pset.check('camera.capture', 'main', 'vulpi://app')
	assert android_pset.check('share.text', 'mobile_overlay', 'vulpi://app')
	assert !android_pset.check('menu.set', 'main', 'vulpi://app')

	ios_pset := manifest.to_permission_set_with_options(target_platform: 'ios')
	assert !ios_pset.check('haptics.impact', 'main', 'vulpi://app')
	assert ios_pset.check('camera.capture', 'main', 'vulpi://app')
	assert ios_pset.check('share.text', 'mobile_overlay', 'vulpi://app')
}

fn test_reusable_permission_sets_and_plugin_defaults() ! {
	raw := '{
  "app_id": "com.example.sets",
  "allowed_origins": ["vulpi://app"],
  "permission_sets": {
    "reader": {
      "description": "Read files and open dialogs",
      "sets": ["fs:default", "dialog:allow-open"]
    },
    "mobile_extras": {
      "platforms": ["android"],
      "allow": ["haptics:default"]
    },
    "editor": {
      "sets": ["reader", "mobile_extras"],
      "allow": ["dialog:allow-save"],
      "deny": ["fs.list"]
    }
  },
  "windows": [
    {
      "id": "main",
      "permission_sets": ["editor"]
    },
    {
      "id": "preview",
      "permission_sets": ["reader"]
    }
  ]
}'
	manifest := load_manifest_json(raw)!

	linux_pset := manifest.to_permission_set_with_options(target_platform: 'linux')
	assert linux_pset.check('fs.read', 'main', 'vulpi://app')
	assert linux_pset.check('fs.stat', 'main', 'vulpi://app')
	assert !linux_pset.check('fs.list', 'main', 'vulpi://app') // denied in editor
	assert !linux_pset.check('fs.write', 'main', 'vulpi://app') // never in fs:default
	assert linux_pset.check('dialog.open', 'main', 'vulpi://app')
	assert linux_pset.check('dialog.save', 'main', 'vulpi://app')
	assert !linux_pset.check('haptics.impact', 'main', 'vulpi://app') // android-only

	assert linux_pset.check('fs.read', 'preview', 'vulpi://app')
	assert linux_pset.check('fs.list', 'preview', 'vulpi://app')
	assert linux_pset.check('dialog.open', 'preview', 'vulpi://app')
	assert !linux_pset.check('dialog.save', 'preview', 'vulpi://app')

	android_pset := manifest.to_permission_set_with_options(target_platform: 'android')
	assert android_pset.check('haptics.impact', 'main', 'vulpi://app')

	flat := manifest.flatten_for_platform('linux')!
	assert flat.permission_sets.len == 0
	assert flat.windows.len == 2
	assert flat.to_permission_set_with_options(target_platform: 'linux').check('dialog.open',
		'preview', 'vulpi://app')

	resolved := manifest.resolve_window_permissions(target_platform: 'linux')!
	assert resolved.len == 2
	report := format_resolved_permissions_report(resolved)
	assert report.contains('window "main" (linux)')
	assert report.contains('window "preview" (linux)')
	assert report.contains('dialog.open')
}

fn test_unknown_permission_set_fails_validation() {
	bad_win_ref := '{"app_id":"com.example.bad","windows":[{"id":"main","permission_sets":["nonexistent_set"]}]}'
	if _ := load_manifest_json(bad_win_ref) {
		assert false, 'unknown window permission_sets entry must fail'
	}

	bad_plugin_ref := '{"app_id":"com.example.bad","allow":["fs:not-a-real-set"]}'
	if _ := load_manifest_json(bad_plugin_ref) {
		assert false, 'unknown plugin permission set must fail'
	}

	bad_rule_set := '{"app_id":"com.example.bad","allow":[{"set":"missing_set"}]}'
	if _ := load_manifest_json(bad_rule_set) {
		assert false, 'unknown rule set must fail'
	}

	bad_platform := '{"app_id":"com.example.bad","allow":[{"command":"fs.read","platforms":["plan9"]}]}'
	if _ := load_manifest_json(bad_platform) {
		assert false, 'unknown platform token must fail'
	}

	cycle_raw := '{"app_id":"com.example.cycle","permission_sets":{"a":{"sets":["b"]},"b":{"sets":["a"]}},"windows":[{"id":"main","permission_sets":["a"]}]}'
	if _ := load_manifest_json(cycle_raw) {
		assert false, 'circular permission_sets reference must fail'
	}
}

fn test_all_builtin_plugin_defaults_contain_no_destructive_commands() {
	sets := all_plugin_permission_sets()
	assert sets.len >= 20
	mut default_count := 0
	for s in sets {
		assert s.description.trim_space() != '', 'set ${s.id} missing description'
		assert s.commands.len > 0, 'set ${s.id} has no commands'
		if s.id.ends_with(':default') {
			default_count++
			for cmd in s.commands {
				assert !is_destructive_command(cmd), 'plugin default set "${s.id}" contains destructive command "${cmd}"'
			}
		}
	}
	assert default_count >= 15

	// Registering a destructive command into a :default set is rejected.
	if _ := register_plugin_permission_set(PluginPermissionSet{
		id:          'custom_test:default'
		description: 'Bad default'
		commands:    ['custom_test.remove']
	}) {
		assert false, 'destructive command in :default set must be rejected'
	}
}

fn test_existing_manifests_with_colon_commands_keep_working_unchanged() ! {
	raw := '{
  "app_id": "com.example.legacy",
  "allowed_origins": ["vulpi://app"],
  "windows": [
    {
      "id": "main",
      "allow": [
        "fs.read",
        "push:register",
        "push:receive",
        { "command": "app:ping" }
      ]
    }
  ]
}'
	m := load_manifest_json(raw)!
	pset := m.to_permission_set()
	assert pset.check('fs.read', 'main', 'vulpi://app')
	assert pset.check('push:register', 'main', 'vulpi://app')
	assert pset.check('push:receive', 'main', 'vulpi://app')
	assert pset.check('app:ping', 'main', 'vulpi://app')
}
