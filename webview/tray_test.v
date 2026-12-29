module webview

import vulpi.ipc

fn test_tray_defaults_are_valid() {
	TrayConfig{}.validate()!
}

fn test_tray_rejects_bad_icon_names() {
	for name in ['', ' ', '/tmp/icon.png', 'icons\\icon.png', 'bad\x00name'] {
		TrayConfig{ icon_name: name }.validate() or {
			assert err is InvalidConfigError
			continue
		}
		assert false, 'expected InvalidConfigError for bad icon name'
	}
}

fn test_tray_rejects_bad_tooltips() {
	for tooltip in ['', ' ', 'bad\x00tooltip'] {
		TrayConfig{ tooltip: tooltip }.validate() or {
			assert err is InvalidConfigError
			continue
		}
		assert false, 'expected InvalidConfigError for bad tooltip'
	}
}

fn closed_tray_test_view() WebView {
	$if linux {
		return WebView(LinuxWebView{
			bridge_ctx: &BridgeContext{
				router: &ipc.Router{}
			}
			closed:     true
		})
	} $else $if darwin {
		return WebView(DarwinWebView{
			bridge_ctx: &BridgeContext{
				router: &ipc.Router{}
			}
			closed:     true
		})
	} $else $if windows {
		return WebView(WindowsWebView{
			bridge_ctx: &BridgeContext{
				router: &ipc.Router{}
			}
			closed:     true
		})
	} $else {
		panic('tray test requires a desktop target')
	}
}

fn test_tray_closed_view_fails_without_native_calls() {
	$if linux || darwin || windows {
		mut view := closed_tray_test_view()
		run_with_tray(mut view) or {
			assert err is BackendError
			return
		}
		assert false, 'expected BackendError on a closed view'
	}
}

fn test_tray_validates_before_native_calls() {
	$if linux || darwin || windows {
		mut view := closed_tray_test_view()
		run_with_tray(mut view, icon_name: '') or {
			assert err is InvalidConfigError
			return
		}
		assert false, 'expected InvalidConfigError before backend access'
	}
}

// test_tray_explicit_config_is_still_accepted covers existing callers.
fn test_tray_explicit_config_is_still_accepted() {
	$if linux || darwin || windows {
		mut view := closed_tray_test_view()
		cfg := TrayConfig{
			tooltip: 'Explicit config'
		}
		run_with_tray(mut view, cfg) or {
			assert err is BackendError
			return
		}
		assert false, 'expected BackendError on a closed view'
	}
}

fn test_tray_rejects_bad_ids() {
	for id in ['', ' ', 'bad/id', 'bad\\id', 'bad\x00id'] {
		TrayConfig{ id: id }.validate() or {
			assert err is InvalidConfigError
			continue
		}
		assert false, 'expected InvalidConfigError for bad tray id'
	}
}

fn test_tray_validates_custom_menu_items() {
	valid_items := [
		TrayMenuItem{
			kind:  .label
			label: 'Backend: Online'
		},
		TrayMenuItem{
			kind: .separator
		},
		TrayMenuItem{
			id:    'show'
			label: 'Show App'
		},
		TrayMenuItem{
			id:    'quit'
			label: 'Quit App'
		},
	]
	validate_tray_menu(valid_items)!
	TrayConfig{
		id:            'veasel-desktop'
		icon_name:     'veasel-desktop'
		tooltip:       'Veasel Desktop'
		menu:          valid_items
		close_to_tray: true
	}.validate()!
}

fn test_tray_rejects_malformed_menu_items() {
	bad_cases := [
		[TrayMenuItem{
			id:    ''
			label: 'Missing ID'
		}],
		[TrayMenuItem{
			id:    'show'
			label: '   '
		}],
		[TrayMenuItem{
			kind:  .label
			label: ''
		}],
		[TrayMenuItem{
			id:    'bad\x00id'
			label: 'NUL ID'
		}],
		[TrayMenuItem{
			id:    'ok'
			label: 'bad\x00label'
		}],
	]
	for items in bad_cases {
		validate_tray_menu(items) or {
			assert err is InvalidConfigError
			continue
		}
		assert false, 'expected InvalidConfigError for malformed tray menu'
	}
}

fn test_tray_rejects_oversized_menu() {
	mut items := []TrayMenuItem{}
	for i in 0 .. (max_tray_menu_items + 1) {
		items << TrayMenuItem{
			id:    'item_${i}'
			label: 'Item ${i}'
		}
	}
	validate_tray_menu(items) or {
		assert err is InvalidConfigError
		return
	}
	assert false, 'expected InvalidConfigError for oversized tray menu'
}

fn test_tray_live_controls_are_safe_when_inactive() {
	assert !tray_is_active()
	tray_set_menu([
		TrayMenuItem{
			kind:  .label
			label: 'Status: Ready'
		},
		TrayMenuItem{
			id:    'quit'
			label: 'Quit'
		},
	])!
	tray_set_tooltip('Veasel Desktop - Online')!
	tray_set_close_to_tray(false)
	tray_show_window()
	tray_hide_window()
	tray_toggle_window()
	tray_quit()
}

fn test_tray_set_tooltip_validates_input() {
	for bad in ['', '  ', 'bad\x00tip'] {
		tray_set_tooltip(bad) or {
			assert err is InvalidConfigError
			continue
		}
		assert false, 'expected InvalidConfigError for bad tooltip'
	}
}
