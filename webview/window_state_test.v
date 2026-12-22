module webview

import os

struct MockUnminimizableView {
mut:
	unminimized_count &int = unsafe { nil }
}

fn (m MockUnminimizableView) navigate(_url string) ! {}

fn (m MockUnminimizableView) eval(_js string) ! {}

fn (m MockUnminimizableView) set_title(_title string) ! {}

fn (m MockUnminimizableView) set_menu(_items []MenuItem) ! {}

fn (m MockUnminimizableView) show_context_menu(_items []MenuItem) ! {}

fn (m MockUnminimizableView) unminimize() ! {
	unsafe {
		if m.unminimized_count != nil {
			(*m.unminimized_count)++
		}
	}
}

struct MockNoMonitorView {
	monitors []MonitorInfo
}

fn (m MockNoMonitorView) navigate(_url string) ! {}

fn (m MockNoMonitorView) eval(_js string) ! {}

fn (m MockNoMonitorView) set_title(_title string) ! {}

fn (m MockNoMonitorView) set_menu(_items []MenuItem) ! {}

fn (m MockNoMonitorView) show_context_menu(_items []MenuItem) ! {}

fn (m MockNoMonitorView) available_monitors() ![]MonitorInfo {
	return m.monitors
}

fn (m MockNoMonitorView) primary_monitor() !MonitorInfo {
	if m.monitors.len == 0 {
		return error('no monitors')
	}
	return m.monitors[0]
}

fn (m MockNoMonitorView) gdk_backend() string {
	return 'wayland'
}

fn test_desk6_unminimize_view_dispatches_to_backend() ! {
	mut calls := 0
	view := MockUnminimizableView{
		unminimized_count: &calls
	}
	unminimize_view(view)!
	assert calls == 1
}

fn test_desk8_platform_gdk_backend_returns_unknown_without_display() {
	$if linux {
		old_disp := os.getenv('DISPLAY')
		old_wl := os.getenv('WAYLAND_DISPLAY')
		old_st := os.getenv('XDG_SESSION_TYPE')
		old_gdk := os.getenv('GDK_BACKEND')
		defer {
			if old_disp == '' {
				os.unsetenv('DISPLAY')
			} else {
				os.setenv('DISPLAY', old_disp, true)
			}
			if old_wl == '' {
				os.unsetenv('WAYLAND_DISPLAY')
			} else {
				os.setenv('WAYLAND_DISPLAY', old_wl, true)
			}
			if old_st == '' {
				os.unsetenv('XDG_SESSION_TYPE')
			} else {
				os.setenv('XDG_SESSION_TYPE', old_st, true)
			}
			if old_gdk == '' {
				os.unsetenv('GDK_BACKEND')
			} else {
				os.setenv('GDK_BACKEND', old_gdk, true)
			}
		}
		os.unsetenv('DISPLAY')
		os.unsetenv('WAYLAND_DISPLAY')
		os.unsetenv('XDG_SESSION_TYPE')
		os.unsetenv('GDK_BACKEND')
		assert platform_gdk_backend() == 'unknown'

		os.setenv('WAYLAND_DISPLAY', 'wayland-0', true)
		assert platform_gdk_backend() == 'wayland'

		os.unsetenv('WAYLAND_DISPLAY')
		os.setenv('DISPLAY', ':0', true)
		assert platform_gdk_backend() == 'x11'
	}
}

fn test_desk9_primary_monitor_opt_handles_zero_and_single_wayland_monitor() {
	// Zero monitors yields none instead of an error.
	empty_view := MockNoMonitorView{
		monitors: []MonitorInfo{}
	}
	assert primary_monitor_opt(empty_view) == none

	// Single Wayland monitor without explicit is_primary resolves cleanly with primary_state: .unknown.
	wl_single := MockNoMonitorView{
		monitors: [
			MonitorInfo{
				name:       'DP-1'
				width:      1920
				height:     1080
				is_primary: false
			},
		]
	}
	pm := primary_monitor_opt(wl_single) or {
		assert false, 'expected sole Wayland monitor to resolve'
		return
	}
	assert pm.name == 'DP-1'
	assert pm.is_primary
	assert pm.primary_state == .unknown

	// Explicit primary monitor returns .primary.
	explicit := resolve_primary_monitor_info([
		MonitorInfo{ name: 'HDMI-1', is_primary: false },
		MonitorInfo{ name: 'eDP-1', is_primary: true },
	], false) or {
		assert false
		return
	}
	assert explicit.name == 'eDP-1'
	assert explicit.primary_state == .primary
}

fn test_desk13_devtools_shortcut_config_default_and_toggle() ! {
	cfg := Config{}
	cfg.validate()!
	assert cfg.devtools_shortcut_enabled
	disabled := Config{
		devtools_shortcut_enabled: false
	}
	disabled.validate()!
	assert !disabled.devtools_shortcut_enabled
}
