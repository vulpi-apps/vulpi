module window

fn test_new_window_defaults() {
	w := new_window(WindowConfig{})!
	assert w.state == .created
	assert w.config.title == 'Untitled'
	assert w.config.width == 800
	assert w.config.height == 600
	assert w.config.resizable
	assert !w.is_visible()
	assert !w.is_closed()
}

fn test_new_window_rejects_invalid_config() {
	mut title_failed := false
	new_window(WindowConfig{ title: '' }) or {
		assert err.msg().contains('title')
		title_failed = true
	}
	assert title_failed
	mut width_failed := false
	new_window(WindowConfig{ width: 0 }) or {
		assert err.msg().contains('width')
		width_failed = true
	}
	assert width_failed
}

fn test_show_hide_show_close_transitions() {
	mut w := new_window(WindowConfig{ title: 'App' })!
	w.show()!
	assert w.state == .shown
	assert w.is_visible()
	w.hide()!
	assert w.state == .hidden
	assert !w.is_visible()
	w.show()!
	assert w.state == .shown
	w.close()!
	assert w.state == .closed
	assert w.is_closed()
}

fn test_invalid_transitions() {
	mut w := new_window(WindowConfig{})!
	w.hide() or { assert err.msg().contains('hide from created') }
	assert w.state == .created
	w.show()!
	w.show() or { assert err.msg().contains('show from shown') }
	assert w.state == .shown
	w.close()!
	w.close() or { assert err.msg().contains('close from closed') }
	w.show() or { assert err.msg().contains('show from closed') }
	w.hide() or { assert err.msg().contains('hide from closed') }
	assert w.state == .closed
}

fn test_resize_and_set_title() {
	mut w := new_window(WindowConfig{ title: 'Old' })!
	w.resize(1024, 768)!
	assert w.config.width == 1024
	assert w.config.height == 768
	w.set_title('New')!
	assert w.config.title == 'New'
	w.resize(0, 10) or { assert err.msg().contains('width') }
	w.set_title('') or { assert err.msg().contains('title') }
	assert w.config.width == 1024
}

fn test_resize_rejected_when_not_resizable_or_closed() {
	mut w := new_window(WindowConfig{ resizable: false })!
	w.resize(100, 100) or { assert err.msg().contains('not resizable') }
	mut w2 := new_window(WindowConfig{})!
	w2.close()!
	w2.resize(100, 100) or { assert err.msg().contains('resize from closed') }
	w2.set_title('X') or { assert err.msg().contains('set_title from closed') }
}

fn test_window_extended_state_methods() {
	mut w := new_window(WindowConfig{
		title:           'Panel'
		frameless:       true
		custom_titlebar: true
		always_on_top:   true
	})!
	assert w.config.frameless
	assert w.config.custom_titlebar
	assert w.always_on_top
	w.show()!
	w.focus()!
	assert w.focused
	w.minimize()!
	assert w.minimized && !w.focused
	w.maximize()!
	assert w.maximized && !w.minimized
	w.restore()!
	assert !w.minimized && !w.maximized
	w.set_fullscreen(true)!
	assert w.fullscreen
	w.set_always_on_top(false)!
	assert !w.always_on_top
	w.close()!
	mut closed_failed := false
	w.focus() or { closed_failed = true }
	assert closed_failed
}

fn test_window_status_bar_state_and_validation() {
	mut w := new_window(WindowConfig{ title: 'Mobile' })!
	assert w.status_bar.style == .auto
	assert w.status_bar.visible
	assert !w.status_bar.overlay

	assert parse_status_bar_style('')! == .auto
	assert parse_status_bar_style('LIGHT')! == .light
	assert parse_status_bar_style('dark')! == .dark
	mut bad_style := false
	parse_status_bar_style('neon') or { bad_style = true }
	assert bad_style

	w.set_status_bar(StatusBarConfig{
		style:            .dark
		background_color: '#0f172a'
		overlay:          true
		visible:          true
	})!
	assert w.status_bar.style == .dark
	assert w.status_bar.background_color == '#0f172a'
	assert w.status_bar.overlay

	mut bad_color := false
	w.set_status_bar(StatusBarConfig{
		background_color: 'red'
	}) or { bad_color = true }
	assert bad_color

	w.close()!
	mut closed_sb := false
	w.set_status_bar(StatusBarConfig{ style: .light }) or { closed_sb = true }
	assert closed_sb
}
