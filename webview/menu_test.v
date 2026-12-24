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

fn test_menu_punctuation_accelerators_insert_printscreen_and_gdk_keysyms() ! {
	cases := [
		['CmdOrCtrl++', 'CmdOrCtrl+Plus', 'plus'],
		['Ctrl+Plus', 'Ctrl+Plus', 'plus'],
		['Ctrl+Shift+[', 'Ctrl+Shift+[', 'bracketleft'],
		['Ctrl+Shift+]', 'Ctrl+Shift+]', 'bracketright'],
		['Ctrl+;', 'Ctrl+;', 'semicolon'],
		["Ctrl+'", "Ctrl+'", 'apostrophe'],
		['Ctrl+\\', 'Ctrl+\\', 'backslash'],
		['Ctrl+`', 'Ctrl+`', 'grave'],
		['Ctrl+,', 'Ctrl+,', 'comma'],
		['Ctrl+.', 'Ctrl+.', 'period'],
		['Ctrl+/', 'Ctrl+/', 'slash'],
		['Ctrl+-', 'Ctrl+-', 'minus'],
		['Ctrl+=', 'Ctrl+=', 'equal'],
		['Ctrl+Insert', 'Ctrl+Insert', 'Insert'],
		['Ctrl+PrintScreen', 'Ctrl+PrintScreen', 'Print'],
	]
	for row in cases {
		acc := parse_accelerator(row[0])!
		assert acc.canonical == row[1], 'expected canonical "${row[1]}" for "${row[0]}", got "${acc.canonical}"'
		assert accel_gdk_keysym_name(acc.key) == row[2], 'expected GDK keysym "${row[2]}" for "${acc.key}"'
	}
}

fn test_menu_new_roles_suppression_website_label_and_rgba_about() ! {
	assert parse_menu_item_role('minimize')! == .minimize
	assert parse_menu_item_role('maximize')! == .maximize
	assert parse_menu_item_role('zoom')! == .maximize
	assert parse_menu_item_role('undo')! == .undo
	assert parse_menu_item_role('redo')! == .redo
	assert parse_menu_item_role('window_menu')! == .window_menu
	assert parse_menu_item_role('window')! == .window_menu
	assert parse_menu_item_role('help_menu')! == .help_menu
	assert parse_menu_item_role('help')! == .help_menu

	rgba := []u8{len: 16, init: 255}
	items := [
		MenuItem{
			kind:     .submenu
			label:    'App'
			children: [
				MenuItem{
					role:          .about
					about_options: AboutOptions{
						app_name:      'Dez'
						version:       '0.20.0'
						website:       'https://vulpi.dev'
						website_label: 'Visit Vulpi'
						icon_rgba:     rgba
						icon_width:    2
						icon_height:   2
					}
				},
				MenuItem{
					role: .undo
				},
				MenuItem{
					role: .redo
				},
				MenuItem{
					role: .minimize
				},
				MenuItem{
					role: .maximize
				},
			]
		},
		MenuItem{
			kind: .submenu
			role: .window_menu
		},
		MenuItem{
			kind: .submenu
			role: .help_menu
		},
	]
	prepared := prepare_menu_owned(items, true)!
	assert prepared.entries.len == 8
	// Built-in roles must NOT emit menu:action scripts.
	for i, s in prepared.scripts {
		assert s == '', 'expected empty menu:action script for entry ${i}, got "${s}"'
	}
	about_entry := prepared.entries[1]
	assert unsafe { cstring_to_vstring(about_entry.about_website_label) } == 'Visit Vulpi'
	assert about_entry.about_icon_width == 2
	assert about_entry.about_icon_height == 2
	assert about_entry.about_icon_rgba != unsafe { nil }
	assert prepared.entries[6].role == int(MenuItemRole.window_menu)
	assert prepared.entries[7].role == int(MenuItemRole.help_menu)

	// Invalid RGBA dimensions fail closed.
	prepare_menu_owned([
		MenuItem{
			kind:     .submenu
			label:    'App'
			children: [
				MenuItem{
					role:          .about
					about_options: AboutOptions{
						app_name:    'Bad'
						icon_rgba:   [u8(1), 2, 3]
						icon_width:  2
						icon_height: 2
					}
				},
			]
		},
	], true) or {
		assert err is InvalidConfigError
		return
	}
	assert false, 'expected InvalidConfigError for mismatched about_options.icon_rgba length'
}

fn test_menu_popup_options_and_closed_script() {
	opts := PopupMenuOptions{
		x: 42.5
		y: 84.0
	}
	assert opts.x or { 0.0 } == 42.5
	assert opts.y or { 0.0 } == 84.0
	assert menu_closed_event == 'menu:closed'
	assert menu_closed_script() == 'window.__vulpi__ && window.__vulpi__.emit("menu:closed", "");'
}

fn test_menu_batch_accelerators_about_png_cache_and_emit_event_only() ! {
	assert default_linux_role_accelerator(.copy) == 'Ctrl+C'
	assert default_linux_role_accelerator(.cut) == 'Ctrl+X'
	assert default_linux_role_accelerator(.paste) == 'Ctrl+V'
	assert default_linux_role_accelerator(.select_all) == 'Ctrl+A'
	assert default_linux_role_accelerator(.undo) == 'Ctrl+Z'
	assert default_linux_role_accelerator(.redo) == 'Ctrl+Shift+Z'
	assert default_linux_role_accelerator(.quit) == 'Ctrl+Q'

	// DESK-12: PNG bytes & backend icon cache + emit_event_only on Undo/Redo.
	png_bytes := [u8(0x89), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]
	set_about_icon_cache(png_bytes, '')!
	defer { clear_about_icon_cache() }

	items := [
		MenuItem{
			kind:     .submenu
			label:    'Edit'
			children: [
				MenuItem{
					role:          .about
					about_options: AboutOptions{
						app_name: 'Dez'
					}
				},
				MenuItem{
					id:              'custom_undo'
					role:            .undo
					emit_event_only: true
				},
				MenuItem{
					role:            .redo
					emit_event_only: true
				},
				MenuItem{
					id:          'save'
					label:       'Save'
					accelerator: 'CmdOrCtrl+S'
				},
			]
		},
	]
	prepared := prepare_menu_owned(items, true)!
	assert prepared.entries[1].about_icon_png != unsafe { nil }
	assert prepared.entries[1].about_icon_png_len == i32(png_bytes.len)
	assert prepared.entries[2].emit_event_only == 1
	assert prepared.scripts[2].contains('"custom_undo"')
	assert prepared.entries[3].emit_event_only == 1
	assert prepared.scripts[3].contains('"redo"')

	// DESK-11: Batch accelerator update validates atomically and updates multiple items.
	key := u64(554433)
	store_menu_tree(key, items)
	defer { store_menu_tree(key, []MenuItem{}) }
	updated, norm := mutate_stored_menu_accelerators(key, {
		'custom_undo': ''
		'save':        'ctrl + shift + s'
	})!
	assert norm['custom_undo'] == ''
	assert norm['save'] == 'Ctrl+Shift+S'
	assert updated[0].children[1].accelerator == ''
	assert updated[0].children[3].accelerator == 'Ctrl+Shift+S'

	// Unknown ID in batch fails atomically.
	mutate_stored_menu_accelerators(key, {
		'save':    'Ctrl+K'
		'missing': 'Ctrl+M'
	}) or {
		assert err is InvalidConfigError
		return
	}
	assert false, 'expected InvalidConfigError for unknown id in batch'
}

fn test_menu_in_place_mutations_preserve_tree_and_handle_errors() ! {
	key := u64(778899)
	items := [
		MenuItem{
			id:       'file_menu'
			kind:     .submenu
			label:    'File'
			children: [
				MenuItem{
					id:          'save'
					label:       'Save'
					accelerator: 'CmdOrCtrl+S'
					enabled:     false
				},
				MenuItem{
					id:       'autosave'
					label:    'Autosave'
					is_check: true
					checked:  false
					enabled:  true
				},
				MenuItem{
					id:          'close_tab'
					label:       'Close Tab'
					accelerator: 'CmdOrCtrl+W'
					enabled:     true
				},
			]
		},
	]
	store_menu_tree(key, items)
	defer { store_menu_tree(key, []MenuItem{}) }

	// Single-item mutations preserve sibling state.
	t1 := mutate_stored_menu_tree(key, 'save', .set_enabled, '', true)!
	store_menu_tree(key, t1)
	t2 := mutate_stored_menu_tree(key, 'autosave', .set_checked, '', true)!
	store_menu_tree(key, t2)
	t3 := mutate_stored_menu_tree(key, 'close_tab', .set_accelerator, 'Ctrl+Shift+W', false)!
	store_menu_tree(key, t3)
	assert t3[0].children[0].enabled
	assert t3[0].children[0].accelerator == 'CmdOrCtrl+S'
	assert t3[0].children[1].checked
	assert t3[0].children[2].accelerator == 'Ctrl+Shift+W'

	// Missing ID errors across set_enabled, set_checked, set_accelerator.
	for kind in [MenuMutationKind.set_enabled, .set_checked, .set_accelerator] {
		mut missed := false
		mutate_stored_menu_tree(key, 'missing_id', kind, 'Ctrl+K', true) or {
			assert err is InvalidConfigError
			missed = true
		}
		assert missed
	}

	// Closed view errors and native nil-handle safety per platform.
	$if linux {
		closed_wv := LinuxWebView{
			closed:     true
			bridge_ctx: unsafe { nil }
		}
		mut err_count := 0
		closed_wv.set_enabled('save', false) or { err_count++ }
		closed_wv.set_checked('autosave', true) or { err_count++ }
		closed_wv.set_accelerator('save', 'Ctrl+S') or { err_count++ }
		closed_wv.set_accelerators({
			'save': 'Ctrl+K'
		}) or { err_count++ }
		assert err_count == 4

		if has_display() {
			mut wv := new_linux_webview(Config{
				app_id:  'dev.vulpi.desk11test'
				title:   'DESK11'
				url:     'about:blank'
				visible: false
			}) or {
				if err is NoDisplayError {
					return
				}
				return err
			}
			defer { wv.close() }
			wv.set_menu(items)!
			wv.set_enabled('save', true)!
			wv.set_checked('autosave', true)!
			wv.set_accelerator('save', 'Ctrl+Shift+S')!
			wv.set_accelerators({
				'save':      ''
				'close_tab': 'Ctrl+Alt+W'
			})!
			mut mreg := unsafe { g_menu_trees }
			mreg.mu.lock()
			stored := mreg.trees[u64(wv.window)].clone()
			mreg.mu.unlock()
			assert stored.len == 1
			assert stored[0].children[0].enabled
			assert stored[0].children[0].accelerator == ''
			assert stored[0].children[1].checked
			assert stored[0].children[2].accelerator == 'Ctrl+Alt+W'

			mut missing_err := false
			wv.set_enabled('nonexistent', true) or {
				assert err is InvalidConfigError
				missing_err = true
			}
			assert missing_err
		}
	} $else $if darwin {
		unsafe {
			assert C.vulpi_darwin_menu_update_item_enabled(nil, c'save', 1) == 0
			assert C.vulpi_darwin_menu_update_item_checked(nil, c'autosave', 1) == 0
			assert C.vulpi_darwin_menu_update_item_accelerator(nil, c'save', c'Ctrl+S') == 0
			assert C.vulpi_darwin_menu_update_accelerators(nil, nil, nil, 0) == 0
		}
		closed_wv := DarwinWebView{
			closed:     true
			bridge_ctx: unsafe { nil }
		}
		mut err_count := 0
		closed_wv.set_enabled('save', false) or { err_count++ }
		closed_wv.set_checked('autosave', true) or { err_count++ }
		closed_wv.set_accelerator('save', 'Ctrl+S') or { err_count++ }
		closed_wv.set_accelerators({
			'save': 'Ctrl+K'
		}) or { err_count++ }
		assert err_count == 4
	} $else $if windows {
		unsafe {
			assert C.vulpi_wv2_menu_update_item_enabled(nil, c'save', 1) == 0
			assert C.vulpi_wv2_menu_update_item_checked(nil, c'autosave', 1) == 0
			assert C.vulpi_wv2_menu_update_item_accelerator(nil, c'save', c'Ctrl+S') == 0
			assert C.vulpi_wv2_menu_update_accelerators(nil, nil, nil, 0) == 0
		}
		closed_wv := WindowsWebView{
			closed:     true
			bridge_ctx: unsafe { nil }
		}
		mut err_count := 0
		closed_wv.set_enabled('save', false) or { err_count++ }
		closed_wv.set_checked('autosave', true) or { err_count++ }
		closed_wv.set_accelerator('save', 'Ctrl+S') or { err_count++ }
		closed_wv.set_accelerators({
			'save': 'Ctrl+K'
		}) or { err_count++ }
		assert err_count == 4
	}
}

fn test_menu_accelerator_mode_about_icon_scale_and_v_action_handler() ! {
	// #229: AcceleratorMode parsing and MenuItem flattening.
	assert parse_accelerator_mode('')! == .default
	assert parse_accelerator_mode('default')! == .default
	assert parse_accelerator_mode('none')! == .none
	assert parse_accelerator_mode('off')! == .none
	assert parse_accelerator_mode('display_only')! == .display_only
	assert parse_accelerator_mode('display-only')! == .display_only

	mut bad_mode := false
	parse_accelerator_mode('bogus') or {
		assert err is InvalidConfigError
		bad_mode = true
	}
	assert bad_mode

	items := [
		MenuItem{
			kind:     .submenu
			label:    'Edit'
			children: [
				MenuItem{
					id:               'undo_display'
					role:             .undo
					accelerator_mode: .display_only
					emit_event_only:  true
				},
				MenuItem{
					id:               'paste_none'
					role:             .paste
					accelerator:      'CmdOrCtrl+V'
					accelerator_mode: .none
				},
				MenuItem{
					id:               'new_window'
					label:            'New Window'
					accelerator:      'CmdOrCtrl+N'
					accelerator_mode: .default
				},
			]
		},
	]
	prepared := prepare_menu_owned(items, true)!
	assert prepared.entries.len == 4
	assert prepared.entries[1].accelerator_mode == int(AcceleratorMode.display_only)
	assert prepared.entries[2].accelerator_mode == int(AcceleratorMode.none)
	// Mode `.none` clears even an explicitly supplied accelerator.
	assert unsafe { cstring_to_vstring(prepared.entries[2].accelerator) } == ''
	assert prepared.entries[3].accelerator_mode == int(AcceleratorMode.default)
	assert unsafe { cstring_to_vstring(prepared.entries[3].accelerator) } == 'CmdOrCtrl+N'

	// Stored-tree mutations preserve accelerator_mode.
	key := u64(443322)
	store_menu_tree(key, items)
	defer { store_menu_tree(key, []MenuItem{}) }
	updated := mutate_stored_menu_tree(key, 'undo_display', .set_enabled, '', false)!
	assert updated[0].children[0].accelerator_mode == .display_only
	assert updated[0].children[1].accelerator_mode == .none

	// #229: About icon target sizing scales down only above 128 px preserving aspect ratio.
	w1, h1 := compute_about_icon_target_size(64, 32, 128)
	assert w1 == 64 && h1 == 32
	w2, h2 := compute_about_icon_target_size(128, 128, 128)
	assert w2 == 128 && h2 == 128
	w3, h3 := compute_about_icon_target_size(256, 128, 128)
	assert w3 == 128 && h3 == 64
	w4, h4 := compute_about_icon_target_size(100, 400, 128)
	assert w4 == 32 && h4 == 128

	// #230: V-side menu action callback fires without requiring a webview page round trip.
	clear_menu_action_callbacks()
	defer { clear_menu_action_callbacks() }
	mut fired := []string{}
	mut fired_ptr := &fired
	on_menu_action(fn [mut fired_ptr] (id string) {
		unsafe {
			*fired_ptr << id
		}
	})
	dispatch_menu_action('new_window')
	dispatch_menu_action('settings')
	assert fired == ['new_window', 'settings']
}
