module webview

import x.json2

fn test_menu_tree_flattens_in_parent_order() {
	items := [MenuItem{
		kind:     .submenu
		label:    'File'
		children: [
			MenuItem{
				id:    'open'
				label: 'Open'
			},
			MenuItem{
				kind: .separator
			},
			MenuItem{
				kind:     .submenu
				label:    'Recent'
				children: [
					MenuItem{
						id:      'recent'
						label:   'Récents'
						enabled: false
					},
				]
			},
		]
	}]
	entries := prepare_menu_owned(items, true)!.entries
	assert entries.len == 5
	assert entries[0].parent == -1
	assert entries[1].parent == 0
	assert entries[2].kind == int(MenuItemKind.separator)
	assert entries[4].parent == 3
	assert entries[4].enabled == 0
}

fn test_menu_rejects_duplicate_ids() {
	action := MenuItem{
		id:    'open'
		label: 'Open'
	}
	prepare_menu_owned([action, action], false) or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_menu_rejects_root_actions_in_application_menu() {
	prepare_menu_owned([MenuItem{ id: 'open', label: 'Open' }], true) or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_menu_rejects_empty_popup() {
	prepare_menu_owned([]MenuItem{}, false) or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_menu_rejects_invalid_item_shapes() {
	for item in [
		MenuItem{
			label: 'Missing id'
		},
		MenuItem{
			kind:  .submenu
			label: 'Empty'
		},
		MenuItem{
			kind:  .separator
			label: 'Not a separator'
		},
	] {
		prepare_menu_owned([item], false) or {
			assert err is InvalidConfigError
			continue
		}
		assert false
	}
}

fn test_menu_clear_and_action_encoding() {
	entries := prepare_menu_owned([]MenuItem{}, true)!.entries
	assert entries.len == 0
	id := 'open"\\\n); alert(1); //'
	assert menu_action_script(id) == 'window.__vulpi__ && window.__vulpi__.emit(${json2.encode(menu_action_event)}, ${json2.encode(id)});'
	prepared := prepare_menu_owned([
		MenuItem{
			kind:     .submenu
			label:    'File'
			children: [MenuItem{
				id:    'open'
				label: 'Open'
			}]
		},
	], true)!
	assert prepared.entries.len == 2
	assert prepared.scripts.len == 2
	assert prepared.scripts[1].contains('open')
}

fn test_menu_accelerator_parsing_and_validation() {
	acc := parse_accelerator('cmdorctrl + shift + s')!
	assert acc.cmd_or_ctrl
	assert acc.shift
	assert acc.key == 'S'
	assert acc.canonical == 'CmdOrCtrl+Shift+S'

	f11 := parse_accelerator('Alt+F11')!
	assert f11.alt
	assert f11.key == 'F11'
	assert f11.canonical == 'Alt+F11'

	for bad in ['Ctrl+', '+S', 'BogusMod+A', 'Ctrl+InvalidKeyName'] {
		parse_accelerator(bad) or {
			assert err is InvalidConfigError
			continue
		}
		assert false
	}
}

fn test_menu_roles_checks_visibility_and_mutation() {
	items := [
		MenuItem{
			kind:     .submenu
			label:    'App'
			children: [
				MenuItem{
					role:          .about
					about_options: AboutOptions{
						app_name:  'Vulpi Studio'
						version:   '1.0.0'
						copyright: '2026 Vulpi'
						website:   'https://vulpi.example'
					}
				},
				MenuItem{
					role: .separator
				},
				MenuItem{
					id:          'sidebar'
					label:       'Show Sidebar'
					is_check:    true
					checked:     true
					accelerator: 'CmdOrCtrl+B'
				},
				MenuItem{
					id:      'hidden_item'
					label:   'Hidden'
					visible: false
				},
				MenuItem{
					role:        .quit
					accelerator: 'CmdOrCtrl+Q'
				},
			]
		},
	]
	prepared := prepare_menu_owned(items, true)!
	assert prepared.entries.len == 6
	assert prepared.entries[1].role == int(MenuItemRole.about)
	assert prepared.entries[2].kind == int(MenuItemKind.separator)
	assert prepared.entries[3].is_check == 1
	assert prepared.entries[3].checked == 1
	assert prepared.entries[4].visible == 0
	assert prepared.entries[5].role == int(MenuItemRole.quit)

	key := u64(987654)
	store_menu_tree(key, items)
	defer { store_menu_tree(key, []MenuItem{}) }
	updated1 := mutate_stored_menu_tree(key, 'sidebar', .set_checked, '', false)!
	store_menu_tree(key, updated1)
	updated2 := mutate_stored_menu_tree(key, 'sidebar', .set_accelerator, 'Ctrl+Shift+B',
		false)!
	store_menu_tree(key, updated2)
	updated3 := mutate_stored_menu_tree(key, 'sidebar', .set_enabled, '', false)!
	assert !updated3[0].children[2].checked
	assert updated3[0].children[2].accelerator == 'Ctrl+Shift+B'
	assert !updated3[0].children[2].enabled
}

fn test_menu_submenu_id_and_services_role_validation() {
	// PredefinedMenuItem.Services() emits kind=.submenu, role=.services, id='services', children=[]
	app_menu := [
		MenuItem{
			kind:     .submenu
			id:       'app_menu'
			label:    'Dez'
			children: [
				MenuItem{
					kind:  .submenu
					role:  .services
					id:    'services'
					label: 'Services'
				},
				MenuItem{
					kind: .submenu
					role: .services
				},
				MenuItem{
					role: .quit
				},
			]
		},
		MenuItem{
			kind:     .submenu
			id:       'file_menu'
			label:    'File'
			children: [
				MenuItem{
					id:    'open'
					label: 'Open'
				},
			]
		},
	]
	prepared := prepare_menu_owned(app_menu, true)!
	assert prepared.entries.len == 6
	assert prepared.entries[1].kind == int(MenuItemKind.submenu)
	assert prepared.entries[1].role == int(MenuItemRole.services)
	assert prepared.entries[2].role == int(MenuItemRole.services)
	assert unsafe { cstring_to_vstring(prepared.entries[2].label) } == 'Services'

	// Duplicate submenu id (across submenus or with action) must still be rejected.
	for bad_menu in [
		[
			MenuItem{
				kind:     .submenu
				id:       'dup'
				label:    'First'
				children: [MenuItem{ id: 'a1', label: 'A1' }]
			},
			MenuItem{
				kind:     .submenu
				id:       'dup'
				label:    'Second'
				children: [MenuItem{ id: 'a2', label: 'A2' }]
			},
		],
		[
			MenuItem{
				kind:     .submenu
				id:       'shared_id'
				label:    'Sub'
				children: [MenuItem{ id: 'shared_id', label: 'Action' }]
			},
		],
		[
			MenuItem{
				kind:     .submenu
				id:       '  '
				label:    'BlankId'
				children: [MenuItem{ id: 'a3', label: 'A3' }]
			},
		],
	] {
		prepare_menu_owned(bad_menu, true) or {
			assert err is InvalidConfigError
			continue
		}
		assert false, 'expected InvalidConfigError for invalid submenu id'
	}
}
