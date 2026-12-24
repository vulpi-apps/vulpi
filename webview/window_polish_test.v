module webview

fn test_parse_resize_direction_variants() {
	assert parse_resize_direction('East')! == .east
	assert parse_resize_direction('north_east')! == .north_east
	assert parse_resize_direction('NorthWest')! == .north_west
	assert parse_resize_direction('south-east')! == .south_east
	assert parse_resize_direction('sw')! == .south_west
	assert parse_resize_direction('West')! == .west
	if _ := parse_resize_direction('diagonal') {
		assert false, 'expected invalid resize direction error'
	}
}

fn test_parse_title_bar_style_and_theme() {
	assert parse_title_bar_style('')! == .visible
	assert parse_title_bar_style('transparent')! == .transparent
	assert parse_title_bar_style('Overlay')! == .overlay
	if _ := parse_title_bar_style('floating') {
		assert false, 'expected invalid title bar style error'
	}

	assert parse_window_theme('')! == .system
	assert parse_window_theme('light')! == .light
	assert parse_window_theme('DARK')! == .dark
	assert WindowTheme.dark.theme_name() == 'dark'
	if _ := parse_window_theme('sepia') {
		assert false, 'expected invalid theme error'
	}
}

fn test_parse_progress_attention_effects_and_colors() {
	assert parse_progress_bar_status('normal')! == .normal
	assert parse_progress_bar_status('indeterminate')! == .indeterminate
	assert parse_progress_bar_status('paused')! == .paused
	assert parse_progress_bar_status('error')! == .error
	assert parse_progress_bar_status('none')! == .none

	assert parse_attention_type('critical')! == .critical
	assert parse_attention_type('informational')! == .informational
	assert parse_attention_type('none')! == .none

	assert parse_window_effect('mica')! == .mica
	assert parse_window_effect('acrylic')! == .acrylic
	assert parse_window_effect('hud_window')! == .vibrancy_hud
	assert parse_window_effect('sidebar')! == .vibrancy_sidebar
	assert parse_window_effect('none')! == .none

	c1 := parse_rgba_color('#1a2b3c')!
	assert c1.set && c1.r == 0x1a && c1.g == 0x2b && c1.b == 0x3c && c1.a == 0xff
	c2 := parse_rgba_color('#11223380')!
	assert c2.set && c2.r == 0x11 && c2.g == 0x22 && c2.b == 0x33 && c2.a == 0x80
	c3 := parse_rgba_color('#f0a')!
	assert c3.set && c3.r == 0xff && c3.g == 0x00 && c3.b == 0xaa && c3.a == 0xff
	if _ := parse_rgba_color('123456') {
		assert false, 'expected missing # error'
	}

	assert normalize_cursor_icon('pointer')! == 'pointer'
	assert normalize_cursor_icon('not-allowed')! == 'not_allowed'
	if _ := normalize_cursor_icon('banana') {
		assert false, 'expected unsupported cursor icon error'
	}
}

fn test_bridge_script_includes_drag_region_handling() {
	src := bridge_script()
	assert src.contains('data-vulpi-drag-region')
	assert src.contains('window.start_dragging')
	assert src.contains('window.is_maximized')
	assert src.contains('contenteditable')
	assert src.contains('data-vulpi-drag-region=\\"false\\"')
}

fn test_shortcut_callback_slot_dispatch_and_release() {
	mut got_id := ''
	mut got_state := ShortcutEventState.pressed
	mut got_id_ptr := &got_id
	mut got_state_ptr := &got_state
	slot := retain_shortcut_slot(fn [mut got_id_ptr, mut got_state_ptr] (id string, st ShortcutEventState) {
		unsafe {
			*got_id_ptr = id
			*got_state_ptr = st
		}
	})
	dispatch_shortcut_callback(slot, 'toggle_app', .released)
	assert got_id == 'toggle_app'
	assert got_state == .released
	release_shortcut_slot(slot)
	// Dispatch after release is a safe no-op.
	got_id = ''
	dispatch_shortcut_callback(slot, 'toggle_app', .pressed)
	assert got_id == ''
}
