module runtime

fn test_embedded_config_roundtrip_reaches_webview_config_and_updater() ! {
	defer { clear_embedded_config() }
	raw := '{
		"app_id": "com.example.secureapp",
		"name": "SecureApp",
		"window": {
			"id": "main",
			"title": "Secure Title",
			"width": 1280,
			"height": 720,
			"min_width": 640,
			"min_height": 480,
			"resizable": false,
			"visible": false,
			"drag_drop_enabled": false,
			"url": "vulpi://app/main.html",
			"icon": "assets/app.png"
		},
		"webview": {
			"strict_guards": true,
			"disable_webrtc": true,
			"disable_link_preconnect": true,
			"require_sandbox": true,
			"min_engine_version": "2.44.0",
			"engine_policy": "refuse",
			"csp": "default-src \'self\'",
			"bridge_main_frame_only": false,
			"devtools_shortcut_enabled": false,
			"allow_devtools_release": true,
			"allowed_schemes": ["myapp"],
			"origins": ["https://app.example.com"],
			"data_dir": "custom/data",
			"cache_dir": "custom/cache",
			"user_data_folder": "custom/udf"
		},
		"updater": {
			"active": true,
			"channel": "beta",
			"endpoints": ["https://updates.example.com/latest.json"],
			"pubkey": "abcdef0123456789",
			"trusted_keys": {"0123456789abcdef": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
			"auto_check": false,
			"dialog": true
		}
	}'
	register_embedded_config_json(raw)!

	b := new_webview_backend(WebviewBackendConfig{})!
	wv := b.build_webview_config('', 0, 0)

	assert wv.app_id == 'com.example.secureapp'
	assert wv.title == 'Secure Title'
	assert wv.width == 1280
	assert wv.height == 720
	assert wv.min_width == 640
	assert wv.min_height == 480
	assert wv.resizable == false
	assert wv.visible == false
	assert wv.drag_drop_enabled == false
	assert wv.url == 'vulpi://app/main.html'
	assert wv.icon_path == 'assets/app.png'

	// Security and webview settings from vulpi.config.json reach webview.Config
	assert wv.strict_guards == true
	assert wv.disable_webrtc == true
	assert wv.disable_link_preconnect == true
	assert wv.require_sandbox == true
	assert wv.min_engine_version == '2.44.0'
	assert wv.engine_policy == .refuse
	assert wv.csp == "default-src 'self'"
	assert wv.bridge_main_frame_only == false
	assert wv.devtools_shortcut_enabled == false
	assert wv.allow_devtools_release == true
	assert wv.allowed_schemes == ['myapp']
	assert wv.trusted_origins == ['https://app.example.com']
	assert wv.data_dir == 'custom/data'
	assert wv.cache_dir == 'custom/cache'
	assert wv.user_data_folder == 'custom/udf'

	// Updater settings are accessible on backend and globally
	upd := b.updater_config()
	assert upd.active == true
	assert upd.channel == 'beta'
	assert upd.endpoints == ['https://updates.example.com/latest.json']
	assert upd.pubkey == 'abcdef0123456789'
	assert upd.trusted_keys['0123456789abcdef'] == 'a'.repeat(64)
	assert upd.auto_check == false
	assert upd.dialog == true
	assert embedded_updater_config().channel == 'beta'

	// effective_app_config applies embedded window title/size onto default AppConfig
	eff_app := effective_app_config(AppConfig{})
	assert eff_app.name == 'SecureApp'
	assert eff_app.title == 'Secure Title'
	assert eff_app.width == 1280
	assert eff_app.height == 720
}

fn test_code_precedence_overrides_embedded_config_values() ! {
	defer { clear_embedded_config() }
	raw := '{
		"app_id": "com.example.fromfile",
		"window": {
			"title": "File Title",
			"width": 1000,
			"height": 700,
			"min_width": 500,
			"url": "vulpi://app/from-file.html"
		},
		"webview": {
			"csp": "default-src \'none\'",
			"engine_policy": "block_remote",
			"allowed_schemes": ["file-scheme"],
			"strict_guards": true
		}
	}'
	register_embedded_config_json(raw)!

	b := new_webview_backend(WebviewBackendConfig{
		app_id:          'com.example.fromcode'
		url:             'vulpi://app/from-code.html'
		min_width:       320
		csp:             "default-src 'self'"
		engine_policy:   .refuse
		allowed_schemes: ['code-scheme']
	})!
	wv := b.build_webview_config('Code Title', 1440, 900)

	// Explicit code values take precedence over embedded file values
	assert wv.app_id == 'com.example.fromcode'
	assert wv.title == 'Code Title'
	assert wv.width == 1440
	assert wv.height == 900
	assert wv.min_width == 320
	assert wv.url == 'vulpi://app/from-code.html'
	assert wv.csp == "default-src 'self'"
	assert wv.engine_policy == .refuse
	// Security guards enabled in file remain active when code leaves default false
	assert wv.strict_guards == true
	// Slices merge without losing either source
	assert 'code-scheme' in wv.allowed_schemes
	assert 'file-scheme' in wv.allowed_schemes

	// Explicit AppConfig values take precedence over embedded window defaults
	eff_app := effective_app_config(AppConfig{
		name:   'CodeApp'
		title:  'Code Title'
		width:  1440
		height: 900
	})
	assert eff_app.name == 'CodeApp'
	assert eff_app.title == 'Code Title'
	assert eff_app.width == 1440
	assert eff_app.height == 900
}

fn test_embedded_config_autoplay_and_element_fullscreen() ! {
	defer { clear_embedded_config() }
	raw := '{
		"webview": {
			"autoplay": true,
			"element_fullscreen": false
		}
	}'
	register_embedded_config_json(raw)!
	b := new_webview_backend(WebviewBackendConfig{})!
	wv := b.build_webview_config('Media App', 1024, 768)
	assert wv.autoplay
	assert !wv.element_fullscreen

	// Explicit per-window overrides win over embedded defaults.
	wv_over := b.build_webview_config_for(WindowCreateOptions{
		label:              'player'
		title:              'Player'
		autoplay:           false
		element_fullscreen: true
	})!
	assert !wv_over.autoplay
	assert wv_over.element_fullscreen
}
