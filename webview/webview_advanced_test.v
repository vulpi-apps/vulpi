module webview

import os
import vulpi.capabilities

fn test_zoom_user_agent_proxy_and_init_script_validation() {
	assert validate_zoom_factor(1.0)! == 1.0
	assert validate_zoom_factor(0.25)! == 0.25
	assert validate_zoom_factor(5.0)! == 5.0

	mut bad_zoom := false
	validate_zoom_factor(0.01) or { bad_zoom = true }
	assert bad_zoom
	bad_zoom = false
	validate_zoom_factor(20.0) or { bad_zoom = true }
	assert bad_zoom

	assert validate_user_agent('VulpiTest/1.0')! == 'VulpiTest/1.0'
	mut bad_ua := false
	validate_user_agent('Bad\r\nHeader: 1') or { bad_ua = true }
	assert bad_ua

	assert validate_proxy_url('')! == ''
	assert validate_proxy_url('http://127.0.0.1:8080')! == 'http://127.0.0.1:8080'
	assert validate_proxy_url('socks5://127.0.0.1:1080')! == 'socks5://127.0.0.1:1080'
	assert validate_proxy_url('https://proxy.example.com:8443')! == 'https://proxy.example.com:8443'

	for bad in ['ftp://proxy.example.com:21', 'http://127.0.0.1:8080 --evil-flag',
		'http://127.0.0.1:8080"quoted', 'http://'] {
		mut rejected := false
		validate_proxy_url(bad) or { rejected = true }
		assert rejected, 'expected proxy URL "${bad}" to be rejected'
	}

	assert validate_data_store_identifier('work-profile_1')! == 'work-profile_1'
	mut bad_ds := false
	validate_data_store_identifier('../escape') or { bad_ds = true }
	assert bad_ds

	validate_init_script(InitScript{
		script:         'window.__ready = true;'
		for_all_frames: false
	})!
	mut bad_init := false
	validate_init_script(InitScript{
		script: '   '
	}) or { bad_init = true }
	assert bad_init
}

fn test_init_script_wrapping_and_bridge_protection() {
	// Bridge defines window.__vulpi__ via Object.defineProperty writable:false, configurable:false
	// so init scripts running after the bridge cannot replace or delete window.__vulpi__.
	assert bridge_script_source.contains('Object.defineProperty(window, "__vulpi__")') == false
	assert bridge_script_source.contains('Object.defineProperty(window, "__vulpi__",')
	assert bridge_script_source.contains('writable: false')
	assert bridge_script_source.contains('configurable: false')

	// WebView2 top-frame guard wraps non-all-frames init scripts.
	wrapped_top := wrap_init_script_for_frame(InitScript{
		script:         'window.__init = 1;'
		for_all_frames: false
	}, false)
	assert wrapped_top.contains('if (window !== window.top) { return; }')
	assert wrapped_top.contains('window.__init = 1;')

	wrapped_all := wrap_init_script_for_frame(InitScript{
		script:         'window.__init = 2;'
		for_all_frames: true
	}, false)
	assert !wrapped_all.contains('window !== window.top')
	assert wrapped_all.contains('window.__init = 2;')
}

fn test_incognito_clears_effective_data_directory_and_min_versions_documented() {
	persistent := Config{
		data_directory:        '/tmp/vulpi-profile'
		data_store_identifier: 'acct-a'
		incognito:             false
	}
	assert effective_data_directory(persistent).ends_with('acct-a')

	ephemeral := Config{
		data_directory:        '/tmp/vulpi-profile'
		data_store_identifier: 'acct-a'
		incognito:             true
	}
	assert effective_data_directory(ephemeral) == ''

	versions := webview_advanced_min_engine_versions()
	assert versions.len >= 10
	for v in versions {
		assert v.feature != ''
		assert v.linux != ''
		assert v.darwin != ''
		assert v.windows != ''
	}
}

fn test_cookie_validation_and_rfc6265_url_matching() {
	c := WebviewCookie{
		name:      'session_id'
		value:     'secret-token'
		domain:    '.example.com'
		path:      '/app'
		http_only: true
		secure:    true
		same_site: 'strict'
		expires:   1900000000
	}
	validate_webview_cookie(c)!
	assert cookie_matches_url(c, 'https://example.com/app')
	assert cookie_matches_url(c, 'https://sub.example.com/app/dashboard')
	assert !cookie_matches_url(c, 'http://sub.example.com/app/dashboard') // secure cookie over http
	assert !cookie_matches_url(c, 'https://example.com/app2') // path boundary
	assert !cookie_matches_url(c, 'https://evil-example.com/app') // domain boundary

	mut bad_cookie := false
	validate_webview_cookie(WebviewCookie{
		name:   'bad;name'
		domain: 'example.com'
	}) or { bad_cookie = true }
	assert bad_cookie
}

fn test_download_filename_sanitization_non_overwrite_and_untrusted_origin_policy() {
	assert sanitize_download_filename('../../etc/passwd') == 'passwd'
	assert sanitize_download_filename('C:\\Windows\\System32\\cmd.exe') == 'cmd.exe'
	assert sanitize_download_filename('..') == 'download'
	assert sanitize_download_filename('   ...   ') == 'download'
	assert sanitize_download_filename('CON.txt') == '_CON.txt'
	assert sanitize_download_filename('report\x00evil.pdf') == 'report_evil.pdf'
	assert sanitize_download_filename('invoice 2026.pdf') == 'invoice 2026.pdf'

	tmp := os.join_path(os.temp_dir(), 'vulpi_dl_test_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }

	first := resolve_non_overwriting_download_path(tmp, 'report.pdf')!
	assert first == os.join_path(tmp, 'report.pdf')
	os.write_file(first, 'existing')!

	// Must never silently overwrite existing file.
	second := resolve_non_overwriting_download_path(tmp, 'report.pdf')!
	assert second == os.join_path(tmp, 'report (1).pdf')
	os.write_file(second, 'second')!

	third := resolve_non_overwriting_download_path(os.join_path(tmp, 'report.pdf'), 'report.pdf')!
	assert third == os.join_path(tmp, 'report (2).pdf')

	// Default policy without handler denies downloads.
	cfg_no_handler := Config{
		url: 'vulpi://app/'
	}
	dec_denied := evaluate_download_request(DownloadRequest{
		id:                 'dl-1'
		url:                'https://untrusted.example.com/file.bin'
		suggested_filename: '../evil.bin'
		source_origin:      'https://untrusted.example.com'
	}, cfg_no_handler)
	assert !dec_denied.allow

	// Trusted vs untrusted origin detection.
	assert is_trusted_download_origin('vulpi://app', cfg_no_handler)
	assert !is_trusted_download_origin('https://untrusted.example.com', cfg_no_handler)
	assert !is_trusted_download_origin('null', cfg_no_handler)

	// Handler receives sanitized filename and gets non-overwriting destination.
	mut saw_sanitized := ''
	mut saw_trusted := true
	saw_s_ptr := &saw_sanitized
	saw_t_ptr := &saw_trusted
	cfg_with_handler := Config{
		url:         'vulpi://app/'
		on_download: fn [tmp, saw_s_ptr, saw_t_ptr] (req DownloadRequest) DownloadDecision {
			unsafe {
				*saw_s_ptr = req.suggested_filename
				*saw_t_ptr = req.is_trusted_origin
			}
			if !req.is_trusted_origin {
				return DownloadDecision{
					allow: false
				}
			}
			return DownloadDecision{
				allow:       true
				destination: os.join_path(tmp, req.suggested_filename)
			}
		}
	}
	untrusted_dec := evaluate_download_request(DownloadRequest{
		id:                 'dl-2'
		url:                'blob:https://evil.example/123'
		suggested_filename: '../../report.pdf'
		source_origin:      'https://evil.example'
	}, cfg_with_handler)
	assert !untrusted_dec.allow
	assert saw_sanitized == 'report.pdf'
	assert !saw_trusted

	trusted_dec := evaluate_download_request(DownloadRequest{
		id:                 'dl-3'
		url:                'blob:vulpi://app/456'
		suggested_filename: '../../report.pdf'
		source_origin:      'vulpi://app'
	}, cfg_with_handler)
	assert trusted_dec.allow
	assert trusted_dec.destination == os.join_path(tmp, 'report (2).pdf')
}

fn test_new_window_policy_defaults_to_zero_capabilities() {
	cfg := Config{
		url:           'vulpi://app/'
		on_new_window: fn (req NewWindowRequest) NewWindowDecision {
			return NewWindowDecision{
				action: .open_managed_window
				label:  'popup-docs'
				title:  'Docs'
				width:  800
				height: 600
			}
		}
	}
	dec := evaluate_new_window_request(NewWindowRequest{
		url:           'https://docs.example.com'
		source_label:  'main'
		source_origin: 'vulpi://app'
	}, cfg)
	assert dec.action == .open_managed_window
	assert dec.label == 'popup-docs'
	// Popup window has zero capabilities unless explicitly granted.
	assert !dec.permissions.check('fs.read', 'popup-docs', 'https://docs.example.com')
	assert !dec.permissions.check('http.get', 'popup-docs', 'https://docs.example.com')
}

fn test_child_webview_bounds_and_auto_resize_math() {
	validate_webview_bounds(WebviewBounds{
		x:      0
		y:      48
		width:  1024
		height: 720
	})!

	mut bad_b := false
	validate_webview_bounds(WebviewBounds{
		x:      -1
		y:      0
		width:  100
		height: 100
	}) or { bad_b = true }
	assert bad_b

	// Toolbar pinned left + right + top: grows width with window, keeps height 48.
	toolbar_init := WebviewBounds{
		x:      0
		y:      0
		width:  800
		height: 48
	}
	toolbar_resized := compute_resized_bounds(toolbar_init, WindowSize{
		width:  800
		height: 600
	}, WindowSize{
		width:  1200
		height: 900
	}, AutoResizeConfig{
		pin_left:  true
		pin_top:   true
		pin_right: true
	})
	assert toolbar_resized.x == 0
	assert toolbar_resized.y == 0
	assert toolbar_resized.width == 1200
	assert toolbar_resized.height == 48

	// Content pane pinned on all 4 edges: grows both width and height.
	content_init := WebviewBounds{
		x:      0
		y:      48
		width:  800
		height: 552
	}
	content_resized := compute_resized_bounds(content_init, WindowSize{
		width:  800
		height: 600
	}, WindowSize{
		width:  1200
		height: 900
	}, AutoResizeConfig{
		pin_left:   true
		pin_top:    true
		pin_right:  true
		pin_bottom: true
	})
	assert content_resized.x == 0
	assert content_resized.y == 48
	assert content_resized.width == 1200
	assert content_resized.height == 852

	// Proportional split panes (50/50 side-by-side).
	right_pane := compute_resized_bounds(WebviewBounds{
		x:      400
		y:      0
		width:  400
		height: 600
	}, WindowSize{
		width:  800
		height: 600
	}, WindowSize{
		width:  1000
		height: 750
	}, AutoResizeConfig{
		proportional: true
	})
	assert right_pane.x == 500
	assert right_pane.width == 500
	assert right_pane.height == 750

	// ChildWebviewConfig defaults to empty (deny-all) capabilities.
	mut perms_toolbar := capabilities.new_permission_set()
	perms_toolbar.grant(capabilities.Capability{
		window:  'toolbar'
		command: 'window.close'
	})
	toolbar_cfg := ChildWebviewConfig{
		label:       'toolbar'
		url:         'vulpi://app/toolbar'
		bounds:      toolbar_init
		permissions: perms_toolbar
	}
	content_cfg := ChildWebviewConfig{
		label:  'content'
		url:    'https://untrusted.example.com'
		bounds: content_init
	}
	validate_child_webview_config(toolbar_cfg)!
	validate_child_webview_config(content_cfg)!
	assert toolbar_cfg.permissions.check('window.close', 'toolbar', '')
	assert !content_cfg.permissions.check('window.close', 'content', '')
}
