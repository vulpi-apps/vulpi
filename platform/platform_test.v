module platform

fn test_detect_is_known_on_this_host() {
	// The test host is Linux, macOS, or Windows in supported CI.
	assert detect() != .unknown
	assert supports(.webview)
}

fn test_supports_on_known_os() {
	for os in [OS.linux, OS.macos, OS.windows] {
		assert supports_on(os, .webview)
		assert supports_on(os, .multi_window)
		assert supports_on(os, .tray)
		require_on(os, .tray)!
	}
}

fn test_unsupported_capability_on_unknown_os() {
	assert !supports_on(.unknown, .webview)
	assert !supports_on(.unknown, .tray)
	require_on(.unknown, .webview) or {
		assert err.msg().contains('unsupported capability')
		return
	}
	assert false, 'require_on should have failed'
}

fn test_require_on_supported_os() {
	require_on(.linux, .webview)!
	require_on(.macos, .multi_window)!
	require_on(.linux, .tray)!
}

fn test_webview_engine_for_each_os() {
	assert webview_engine_for(.linux)! == 'WebKitGTK 4.1'
	assert webview_engine_for(.macos)! == 'WKWebView'
	assert webview_engine_for(.windows)! == 'WebView2'
	assert webview_engine_for(.android)! == 'Android WebView'
	assert webview_engine_for(.ios)! == 'WKWebView'
	webview_engine_for(.unknown) or {
		assert err.msg().contains('no system webview')
		return
	}
	assert false, 'webview_engine_for should have failed'
}

fn test_mobile_os_webview_supported_and_desktop_caps_fail_closed() {
	for os in [OS.android, OS.ios] {
		assert supports_on(os, .webview)
		require_on(os, .webview)!
		assert !supports_on(os, .multi_window)
		assert !supports_on(os, .tray)
		assert !supports_on(os, .notifications)
		assert !supports_on(os, .clipboard)
		assert !supports_on(os, .filesystem)
		assert !supports_on(os, .shell)
		mut failed := false
		require_on(os, .tray) or {
			assert err.msg().contains('unsupported capability')
			failed = true
		}
		assert failed
	}
}

fn test_renderer_capabilities_discovery() {
	host_caps := renderer_capabilities()
	assert host_caps.kind == .system_webview
	assert host_caps.available
	assert host_caps.supports_custom_protocol
	assert host_caps.supports_per_frame_origin
	assert host_caps.supports_devtools

	linux_caps := renderer_capabilities_for(.linux, .system_webview)
	assert linux_caps.engine_name == 'WebKitGTK'
	assert linux_caps.engine_version == '4.1'
	assert linux_caps.available

	darwin_caps := renderer_capabilities_for(.macos, .system_webview)
	assert darwin_caps.engine_name == 'WKWebView'
	assert darwin_caps.available

	win_caps := renderer_capabilities_for(.windows, .system_webview)
	assert win_caps.engine_name == 'WebView2'
	assert win_caps.available

	cef_caps := renderer_capabilities_for(.linux, .cef)
	assert cef_caps.kind == .cef
	assert !cef_caps.available

	mock_caps := renderer_capabilities_for(.unknown, .mock)
	assert mock_caps.kind == .mock
	assert mock_caps.available

	android_caps := renderer_capabilities_for(.android, .system_webview)
	assert android_caps.engine_name == 'Android WebView'
	assert android_caps.available
	assert android_caps.supports_custom_protocol
	assert android_caps.supports_per_frame_origin
	assert android_caps.supports_devtools

	ios_caps := renderer_capabilities_for(.ios, .system_webview)
	assert ios_caps.engine_name == 'WKWebView'
	assert ios_caps.available
	assert ios_caps.supports_custom_protocol
	assert ios_caps.supports_per_frame_origin
	assert ios_caps.supports_devtools
}
