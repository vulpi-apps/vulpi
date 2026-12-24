module runtime

import os
import vulpi.capabilities
import vulpi.plugins.hosts
import vulpi.webview

fn test_embedded_config_maps_wave5_webview_fields() {
	raw_json := '{
		"app_id": "com.example.wave5",
		"webview": {
			"user_agent": "VulpiCustom/2.0",
			"zoom_hotkeys": false,
			"background_color": "#112233cc",
			"incognito": true,
			"data_store_identifier": "work-profile",
			"proxy_url": "http://127.0.0.1:8080"
		}
	}'
	emb := parse_embedded_config_json(raw_json)!
	assert emb.webview.user_agent == 'VulpiCustom/2.0'
	assert !emb.webview.zoom_hotkeys_enabled
	assert emb.webview.has_zoom_hotkeys_enabled
	assert emb.webview.background_color == '#112233cc'
	assert emb.webview.incognito
	assert emb.webview.data_store_identifier == 'work-profile'
	assert emb.webview.proxy_url == 'http://127.0.0.1:8080'

	merged := apply_embedded_config(WebviewBackendConfig{}, emb)
	assert merged.user_agent == 'VulpiCustom/2.0'
	assert !merged.zoom_hotkeys_enabled
	assert merged.background_color.set
	assert merged.background_color.r == 0x11
	assert merged.background_color.g == 0x22
	assert merged.background_color.b == 0x33
	assert merged.background_color.a == 0xcc
	assert merged.incognito
	assert merged.data_store_identifier == 'work-profile'
	assert merged.proxy_url == 'http://127.0.0.1:8080'

	mut backend := new_webview_backend(merged)!
	wv_cfg := backend.build_webview_config('Wave5', 800, 600)
	assert wv_cfg.user_agent == 'VulpiCustom/2.0'
	assert !wv_cfg.zoom_hotkeys_enabled
	assert wv_cfg.incognito
	assert wv_cfg.data_store_identifier == 'work-profile'
	assert wv_cfg.proxy_url == 'http://127.0.0.1:8080'
	assert wv_cfg.background_color.set && wv_cfg.background_color.r == 0x11
}

fn test_cookie_access_httponly_and_clear_browsing_data() {
	mut backend := new_webview_backend(WebviewBackendConfig{
		url: 'vulpi://app/'
	})!
	mut w5 := backend.wave5_state()
	w5.mu.lock()
	w5.use_test_cookie_jar = true
	w5.mu.unlock()

	// Set an HttpOnly Secure cookie and a regular cookie.
	backend.webview_set_cookie(1, hosts.WebviewCookiePayload{
		name:      'sid'
		value:     'top-secret'
		domain:    '.auth.example.com'
		path:      '/'
		http_only: true
		secure:    true
		same_site: 'strict'
	})!
	backend.webview_set_cookie(1, hosts.WebviewCookiePayload{
		name:   'prefs'
		value:  'dark'
		domain: 'app.example.com'
		path:   '/ui'
	})!

	all := backend.webview_cookies(1)!
	assert all.len == 2

	auth_https := backend.webview_cookies_for_url(1, 'https://login.auth.example.com/callback')!
	assert auth_https.len == 1
	assert auth_https[0].name == 'sid'
	assert auth_https[0].value == 'top-secret'
	assert auth_https[0].http_only
	assert auth_https[0].secure

	// Secure HttpOnly cookie must not match plain http:// URL.
	auth_http := backend.webview_cookies_for_url(1, 'http://login.auth.example.com/callback')!
	assert auth_http.len == 0

	// Delete one cookie.
	backend.webview_delete_cookie(1, hosts.WebviewCookiePayload{
		name:   'prefs'
		domain: 'app.example.com'
		path:   '/ui'
	})!
	after_del := backend.webview_cookies(1)!
	assert after_del.len == 1
	assert after_del[0].name == 'sid'

	// Clear all browsing data removes remaining cookies.
	backend.webview_clear_browsing_data(1)!
	after_clear := backend.webview_cookies(1)!
	assert after_clear.len == 0
}

fn test_download_interception_and_managed_new_window_zero_capabilities() {
	tmp := os.join_path(os.temp_dir(), 'vulpi_rt_w5_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }

	existing := os.join_path(tmp, 'export.csv')
	os.write_file(existing, 'old-data')!

	mut saw_popup_opts := WindowCreateOptions{}
	popup_ptr := &saw_popup_opts

	mut backend := new_webview_backend(WebviewBackendConfig{
		url:           'vulpi://app/'
		on_download:   fn [tmp] (req webview.DownloadRequest) webview.DownloadDecision {
			if !req.is_trusted_origin {
				return webview.DownloadDecision{
					allow: false
				}
			}
			return webview.DownloadDecision{
				allow:       true
				destination: os.join_path(tmp, req.suggested_filename)
			}
		}
		on_new_window: fn (req webview.NewWindowRequest) webview.NewWindowDecision {
			return webview.NewWindowDecision{
				action: .open_managed_window
				label:  'oauth-popup'
				title:  'Sign In'
				width:  500
				height: 640
			}
		}
	})!
	mut w5 := backend.wave5_state()
	w5.mu.lock()
	w5.on_managed_popup = fn [popup_ptr] (opts WindowCreateOptions) !int {
		unsafe {
			*popup_ptr = opts
		}
		return 42
	}
	w5.mu.unlock()

	// Untrusted origin download is denied.
	untrusted := backend.handle_download_request(1, webview.DownloadRequest{
		id:                 'd1'
		url:                'https://evil.example/a.csv'
		suggested_filename: '../export.csv'
		source_origin:      'https://evil.example'
		is_trusted_origin:  false
	})
	assert !untrusted.allow

	// Trusted origin download sanitizes name and avoids overwriting existing file.
	trusted := backend.handle_download_request(1, webview.DownloadRequest{
		id:                 'd2'
		url:                'blob:vulpi://app/1'
		suggested_filename: '../../export.csv'
		source_origin:      'vulpi://app'
		is_trusted_origin:  true
	})
	assert trusted.allow
	assert trusted.destination == os.join_path(tmp, 'export (1).csv')

	// Managed popup created via window.open has ZERO capabilities unless granted.
	dec := backend.handle_new_window_request(1, 'main', webview.NewWindowRequest{
		url:           'https://accounts.example.com/login'
		source_origin: 'vulpi://app'
	})
	assert dec.action == .open_managed_window
	assert saw_popup_opts.label == 'oauth-popup'
	assert saw_popup_opts.url == 'https://accounts.example.com/login'
	popup_perms := saw_popup_opts.perms or { panic('expected explicit empty PermissionSet on popup') }
	assert !popup_perms.check('fs.read', 'oauth-popup', 'https://accounts.example.com')
	assert !popup_perms.check('webview.cookies', 'oauth-popup', 'https://accounts.example.com')
}

fn test_multi_webview_in_one_window_capabilities_resize_focus_and_close() {
	mut backend := new_webview_backend(WebviewBackendConfig{
		url: 'vulpi://app/'
	})!
	backend.mu.lock()
	backend.labels[1] = 'main'
	backend.label_to_id['main'] = 1
	backend.mu.unlock()
	mut w5 := backend.wave5_state()
	w5.mu.lock()
	w5.host_window_sizes[1] = webview.WindowSize{
		width:  1000
		height: 700
	}
	w5.mu.unlock()

	// View 1 (trusted toolbar) has fs.read; View 2 (untrusted content) has zero capabilities.
	mut toolbar_perms := capabilities.new_permission_set()
	toolbar_perms.grant(capabilities.Capability{
		window:  'toolbar'
		command: 'fs.read'
	})
	s1 := backend.add_child_webview(1, webview.ChildWebviewConfig{
		label:       'toolbar'
		url:         'vulpi://app/toolbar'
		bounds:      webview.WebviewBounds{
			x:      0
			y:      0
			width:  1000
			height: 48
		}
		auto_resize: webview.AutoResizeConfig{
			pin_left:  true
			pin_top:   true
			pin_right: true
		}
		focused:     true
		permissions: toolbar_perms
	})!
	s2 := backend.add_child_webview(1, webview.ChildWebviewConfig{
		label:       'content'
		url:         'https://example.com'
		bounds:      webview.WebviewBounds{
			x:      0
			y:      48
			width:  1000
			height: 652
		}
		auto_resize: webview.AutoResizeConfig{
			pin_left:   true
			pin_top:    true
			pin_right:  true
			pin_bottom: true
		}
	})!
	assert s1.label == 'toolbar'
	assert s2.label == 'content'

	// Distinct capabilities enforced per child webview.
	p1 := backend.child_webview_permissions('toolbar')!
	p2 := backend.child_webview_permissions('content')!
	assert p1.check('fs.read', 'toolbar', '')
	assert !p2.check('fs.read', 'content', '')

	// Host window resize updates both child webviews according to AutoResizeConfig.
	backend.notify_host_window_resized(1, 1400, 900)
	listed := backend.list_child_webviews(1)!
	assert listed.len == 2
	for item in listed {
		if item.label == 'toolbar' {
			assert item.bounds.width == 1400
			assert item.bounds.height == 48
		} else if item.label == 'content' {
			assert item.bounds.y == 48
			assert item.bounds.width == 1400
			assert item.bounds.height == 852
		}
	}

	// Focus moves between sibling views.
	backend.focus_child_webview(1, 'content')!
	after_focus := backend.list_child_webviews(1)!
	for item in after_focus {
		if item.label == 'content' {
			assert item.focused
		} else {
			assert !item.focused
		}
	}

	// Closing one child view leaves the sibling running.
	backend.close_child_webview('toolbar')!
	remaining := backend.list_child_webviews(1)!
	assert remaining.len == 1
	assert remaining[0].label == 'content'
}
