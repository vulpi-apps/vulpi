// Build-time embedded `vulpi.config.json` registration and merging for `vulpi.runtime`.
//
// Precedence order (highest to lowest):
//   1. Explicit values passed in V code (`WebviewBackendConfig` / `create_window` args).
//   2. Explicit `manifest_json` / `manifest_path` passed on `WebviewBackendConfig`.
//   3. Build-time embedded config registered via `register_embedded_config_json`
//      (generated automatically by `vulpi build` in `vulpi_config_gen.v`).
//   4. Built-in framework defaults.
module runtime

import json2
import os
import sync
import vulpi.webview

// EmbeddedWindowConfig holds window settings parsed from `vulpi.config.json`.
pub struct EmbeddedWindowConfig {
pub:
	id                     string = 'main'
	title                  string
	width                  int
	height                 int
	min_width              int
	min_height             int
	max_width              int
	max_height             int
	x                      int
	y                      int
	has_position           bool
	center                 bool
	resizable              bool = true
	has_resizable          bool
	visible                bool = true
	has_visible            bool
	decorations            bool = true
	has_decorations        bool
	frameless              bool
	transparent            bool
	always_on_top          bool
	always_on_bottom       bool
	maximized              bool
	fullscreen             bool
	focused                bool = true
	has_focused            bool
	closable               bool = true
	has_closable           bool
	minimizable            bool = true
	has_minimizable        bool
	maximizable            bool = true
	has_maximizable        bool
	custom_titlebar        bool
	parent                 string
	drag_drop_enabled      bool = true
	has_drag_drop_enabled  bool
	devtools               bool
	url                    string
	icon                   string
	user_data_folder       string
	data_dir               string
	cache_dir              string
	allow_devtools_release bool
}

// EmbeddedWebviewConfig holds webview & security settings parsed from `vulpi.config.json`.
pub struct EmbeddedWebviewConfig {
pub:
	devtools                      bool
	origins                       []string
	dev_origins                   []string
	devtools_shortcut_enabled     bool = true
	has_devtools_shortcut_enabled bool
	csp                           string
	csp_disabled                  bool
	disable_webrtc                bool
	disable_link_preconnect       bool
	data_dir                      string
	cache_dir                     string
	user_data_folder              string
	allow_devtools_release        bool
	require_sandbox               bool
	min_engine_version            string
	engine_policy                 string
	strict_guards                 bool
	bridge_main_frame_only        bool = true
	has_bridge_main_frame_only    bool
	allowed_schemes               []string
	autoplay                      bool
	element_fullscreen            bool = true
	has_element_fullscreen        bool
	freeze_prototype              bool
	csp_nonces                    bool
	response_headers              map[string]string
	webview2_fixed_runtime_dir    string
	user_agent                    string
	zoom_hotkeys_enabled          bool = true
	has_zoom_hotkeys_enabled      bool
	background_color              string
	incognito                     bool
	data_store_identifier         string
	proxy_url                     string
}

// EmbeddedUpdaterConfig holds updater settings parsed from `vulpi.config.json`.
pub struct EmbeddedUpdaterConfig {
pub:
	active       bool
	channel      string = 'stable'
	endpoints    []string
	pubkey       string
	trusted_keys map[string]string
	auto_check   bool = true
	dialog       bool
}

// EmbeddedAppConfig holds the resolved runtime-relevant fields from `vulpi.config.json`.
pub struct EmbeddedAppConfig {
pub:
	loaded       bool
	app_id       string
	app_name     string
	dev_url      string
	window       EmbeddedWindowConfig
	windows      []EmbeddedWindowConfig
	webview      EmbeddedWebviewConfig
	updater      EmbeddedUpdaterConfig
	window_state bool
}

struct EmbeddedConfigRegistry {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	raw  string
	cfg  EmbeddedAppConfig
	used bool
}

const embedded_config_registry = &EmbeddedConfigRegistry{}

// register_embedded_config_json parses and stores the build-time embedded
// `vulpi.config.json` payload so `new_webview_backend` applies it automatically.
pub fn register_embedded_config_json(raw_json string) ! {
	parsed := parse_embedded_config_json(raw_json)!
	mut reg := embedded_config_registry
	reg.mu.lock()
	defer { reg.mu.unlock() }
	reg.raw = raw_json
	reg.cfg = parsed
	reg.used = true
}

// clear_embedded_config resets the registered build-time embedded config (primarily for tests).
pub fn clear_embedded_config() {
	mut reg := embedded_config_registry
	reg.mu.lock()
	defer { reg.mu.unlock() }
	reg.raw = ''
	reg.cfg = EmbeddedAppConfig{}
	reg.used = false
}

// embedded_app_config returns the currently registered build-time embedded config.
pub fn embedded_app_config() EmbeddedAppConfig {
	mut reg := embedded_config_registry
	reg.mu.lock()
	defer { reg.mu.unlock() }
	return reg.cfg
}

// embedded_updater_config returns the registered `updater` section from `vulpi.config.json`.
pub fn embedded_updater_config() EmbeddedUpdaterConfig {
	return embedded_app_config().updater
}

// effective_app_config overlays registered embedded `window` settings onto `base`,
// keeping explicit non-default code values at higher precedence.
pub fn effective_app_config(base AppConfig) AppConfig {
	emb := embedded_app_config()
	if !emb.loaded {
		return base
	}
	mut name := base.name
	if (name == '' || name == 'Vulpi App') && emb.app_name != '' {
		name = emb.app_name
	}
	mut title := base.title
	if (title == '' || title == 'Untitled') && emb.window.title != '' {
		title = emb.window.title
	}
	mut width := base.width
	if (width <= 0 || width == 800) && emb.window.width > 0 {
		width = emb.window.width
	}
	mut height := base.height
	if (height <= 0 || height == 600) && emb.window.height > 0 {
		height = emb.window.height
	}
	return AppConfig{
		name:   name
		title:  title
		width:  width
		height: height
	}
}

// parse_embedded_config_json parses `vulpi.config.json` into an `EmbeddedAppConfig`.
pub fn parse_embedded_config_json(raw_json string) !EmbeddedAppConfig {
	trimmed := raw_json.trim_space()
	if trimmed == '' {
		return EmbeddedAppConfig{}
	}
	root_any := json2.decode[json2.Any](trimmed) or {
		return error('vulpi.runtime: invalid embedded config JSON: ${err.msg()}')
	}
	root := root_any.as_map()

	mut app_id := emb_str(root, 'app_id')
	if app_id == '' {
		app_id = emb_str(root, 'id')
	}
	if app_id == '' {
		app_id = emb_str(root, 'identifier')
	}
	mut app_name := emb_str(root, 'name')
	if app_any := root['app'] {
		app_map := app_any.as_map()
		if app_id == '' {
			app_id = emb_first(emb_str(app_map, 'app_id'), emb_str(app_map, 'id'))
		}
		if app_name == '' {
			app_name = emb_str(app_map, 'name')
		}
	}
	mut dev_url := emb_first(emb_str(root, 'devUrl'), emb_str(root, 'dev_url'))
	if build_any := root['build'] {
		bm := build_any.as_map()
		if dev_url == '' {
			dev_url = emb_first(emb_str(bm, 'devUrl'), emb_str(bm, 'dev_url'))
		}
	}

	window_cfg := if w_any := root['window'] {
		parse_embedded_window(w_any.as_map(), 'main')
	} else {
		EmbeddedWindowConfig{}
	}
	mut windows_cfg := []EmbeddedWindowConfig{}
	if ws_any := root['windows'] {
		for item in ws_any.as_array() {
			windows_cfg << parse_embedded_window(item.as_map(), '')
		}
	}

	mut sec_map := map[string]json2.Any{}
	if sec_any := root['security'] {
		sec_map = sec_any.as_map()
	}
	mut wv_map := map[string]json2.Any{}
	if wv_any := root['webview'] {
		wv_map = wv_any.as_map()
	}
	mut remote_map := map[string]json2.Any{}
	if r_any := root['remote'] {
		remote_map = r_any.as_map()
	} else if r_any := root['remote_content'] {
		remote_map = r_any.as_map()
	} else if r_any := sec_map['remote'] {
		remote_map = r_any.as_map()
	}

	root_csp, root_csp_dis := emb_parse_csp(root)
	sec_csp, sec_csp_dis := emb_parse_csp(sec_map)
	wv_csp, wv_csp_dis := emb_parse_csp(wv_map)
	rem_csp, rem_csp_dis := emb_parse_csp(remote_map)

	eff_csp := if wv_csp != '' {
		wv_csp
	} else if sec_csp != '' {
		sec_csp
	} else if rem_csp != '' {
		rem_csp
	} else {
		root_csp
	}
	eff_csp_disabled := wv_csp_dis || sec_csp_dis || rem_csp_dis || root_csp_dis

	eff_engine_policy := emb_first(emb_str(wv_map, 'engine_policy'), emb_str(sec_map,
		'engine_policy'))
	eff_min_ver := emb_first(emb_str(wv_map, 'min_engine_version'), emb_str(sec_map, 'min_engine_version'))

	mut allowed_schemes := emb_str_list(wv_map, 'allowed_schemes')
	for s in emb_str_list(sec_map, 'allowed_schemes') {
		if s !in allowed_schemes {
			allowed_schemes << s
		}
	}

	has_bmfo := 'bridge_main_frame_only' in wv_map || 'bridge_main_frame_only' in sec_map
	bmfo := if 'bridge_main_frame_only' in wv_map {
		emb_bool_default(wv_map, 'bridge_main_frame_only', true)
	} else {
		emb_bool_default(sec_map, 'bridge_main_frame_only', true)
	}

	has_dt_shortcut := 'devtoolsShortcut' in wv_map || 'devtools_shortcut_enabled' in wv_map
		|| 'devtoolsShortcut' in remote_map || 'devtools_shortcut_enabled' in remote_map
	dt_shortcut := if 'devtoolsShortcut' in wv_map {
		emb_bool_default(wv_map, 'devtoolsShortcut', true)
	} else if 'devtools_shortcut_enabled' in wv_map {
		emb_bool_default(wv_map, 'devtools_shortcut_enabled', true)
	} else if 'devtoolsShortcut' in remote_map {
		emb_bool_default(remote_map, 'devtoolsShortcut', true)
	} else {
		emb_bool_default(remote_map, 'devtools_shortcut_enabled', true)
	}

	has_elem_fs := 'element_fullscreen' in wv_map || 'elementFullscreen' in wv_map
	elem_fs := if 'element_fullscreen' in wv_map {
		emb_bool_default(wv_map, 'element_fullscreen', true)
	} else {
		emb_bool_default(wv_map, 'elementFullscreen', true)
	}

	mut sec_headers := emb_str_map(sec_map, 'headers')
	if sec_headers.len == 0 {
		sec_headers = emb_str_map(sec_map, 'response_headers')
	}
	freeze_proto := emb_bool(sec_map, 'freeze_prototype') || emb_bool(sec_map, 'freezePrototype')
		|| emb_bool(wv_map, 'freeze_prototype')
	csp_nonces := emb_bool(sec_map, 'csp_nonces') || emb_bool(sec_map, 'cspNonces')

	mut wv2_fixed_dir := ''
	if b_any := root['bundle'] {
		bm := b_any.as_map()
		if w_any := bm['windows'] {
			wm := w_any.as_map()
			if mode_any := wm['webview_install_mode'] {
				wv2_fixed_dir = parse_emb_wv2_fixed_dir(mode_any)
			} else if mode_any := wm['webviewInstallMode'] {
				wv2_fixed_dir = parse_emb_wv2_fixed_dir(mode_any)
			}
		}
	}

	webview_cfg := EmbeddedWebviewConfig{
		devtools:                      emb_bool(wv_map, 'devtools') || window_cfg.devtools
		origins:                       emb_str_list(wv_map, 'origins')
		dev_origins:                   emb_str_list(wv_map, 'dev_origins')
		devtools_shortcut_enabled:     dt_shortcut
		has_devtools_shortcut_enabled: has_dt_shortcut
		csp:                           eff_csp
		csp_disabled:                  eff_csp_disabled
		disable_webrtc:                emb_bool(wv_map, 'disable_webrtc')
			|| emb_bool(remote_map, 'disable_webrtc')
		disable_link_preconnect:       emb_bool(wv_map, 'disable_link_preconnect')
			|| emb_bool(remote_map, 'disable_link_preconnect')
		data_dir:                      emb_first(emb_str(wv_map, 'data_dir'), window_cfg.data_dir)
		cache_dir:                     emb_first(emb_str(wv_map, 'cache_dir'), window_cfg.cache_dir)
		user_data_folder:              emb_first(emb_str(wv_map, 'user_data_folder'), window_cfg.user_data_folder)
		allow_devtools_release:        emb_bool(wv_map, 'allow_devtools_release')
			|| emb_bool(sec_map, 'allow_devtools_release') || window_cfg.allow_devtools_release
		require_sandbox:               emb_bool(wv_map, 'require_sandbox')
			|| emb_bool(sec_map, 'require_sandbox')
		min_engine_version:            eff_min_ver
		engine_policy:                 eff_engine_policy
		strict_guards:                 emb_bool(wv_map, 'strict_guards')
		bridge_main_frame_only:        bmfo
		has_bridge_main_frame_only:    has_bmfo
		allowed_schemes:               allowed_schemes
		autoplay:                      emb_bool(wv_map, 'autoplay')
		element_fullscreen:            elem_fs
		has_element_fullscreen:        has_elem_fs
		freeze_prototype:              freeze_proto
		csp_nonces:                    csp_nonces
		response_headers:              sec_headers
		webview2_fixed_runtime_dir:    wv2_fixed_dir
		user_agent:                    emb_str(wv_map, 'user_agent')
		zoom_hotkeys_enabled:          emb_bool_default(wv_map, 'zoom_hotkeys', true)
		has_zoom_hotkeys_enabled:      'zoom_hotkeys' in wv_map
		background_color:              emb_str(wv_map, 'background_color')
		incognito:                     emb_bool(wv_map, 'incognito')
		data_store_identifier:         emb_str(wv_map, 'data_store_identifier')
		proxy_url:                     emb_str(wv_map, 'proxy_url')
	}

	mut upd_map := map[string]json2.Any{}
	if u_any := root['updater'] {
		upd_map = u_any.as_map()
	}
	mut upd_channel := emb_str(upd_map, 'channel')
	if upd_channel == '' {
		upd_channel = 'stable'
	}
	updater_cfg := EmbeddedUpdaterConfig{
		active:       emb_bool(upd_map, 'active') || emb_bool(upd_map, 'enabled')
		channel:      upd_channel
		endpoints:    emb_str_list(upd_map, 'endpoints')
		pubkey:       emb_first(emb_str(upd_map, 'pubkey'), emb_str(upd_map, 'public_key'))
		trusted_keys: emb_str_map(upd_map, 'trusted_keys')
		auto_check:   emb_bool_default(upd_map, 'auto_check', true)
		dialog:       emb_bool(upd_map, 'dialog')
	}

	return EmbeddedAppConfig{
		loaded:       true
		app_id:       app_id
		app_name:     app_name
		dev_url:      dev_url
		window:       window_cfg
		windows:      windows_cfg
		webview:      webview_cfg
		updater:      updater_cfg
		window_state: emb_bool(root, 'window_state') || emb_bool(root, 'windowState')
	}
}

// apply_embedded_config overlays `emb` onto `cfg`, preserving explicit code
// values in `cfg` whenever they override the default.
pub fn apply_embedded_config(cfg WebviewBackendConfig, emb EmbeddedAppConfig) WebviewBackendConfig {
	if !emb.loaded {
		return cfg
	}
	win := emb.window_for_name(cfg.window_name)

	app_id := if cfg.app_id.trim_space() != '' && cfg.app_id != 'vulpi' {
		cfg.app_id
	} else if emb.app_id != '' {
		emb.app_id
	} else {
		cfg.app_id
	}
	app_name := if cfg.app_name.trim_space() != '' {
		cfg.app_name
	} else {
		emb.app_name
	}
	url := if cfg.url.trim_space() != '' {
		cfg.url
	} else {
		win.url
	}
	dev_url := if cfg.dev_url.trim_space() != '' {
		cfg.dev_url
	} else {
		emb.dev_url
	}
	csp := if cfg.csp.trim_space() != '' {
		cfg.csp
	} else {
		emb.webview.csp
	}
	csp_disabled := cfg.csp_disabled || (cfg.csp.trim_space() == '' && emb.webview.csp_disabled)
	user_data_folder := if cfg.user_data_folder.trim_space() != '' {
		cfg.user_data_folder
	} else {
		emb_first(win.user_data_folder, emb.webview.user_data_folder)
	}
	data_dir := if cfg.data_dir.trim_space() != '' {
		cfg.data_dir
	} else {
		emb_first(win.data_dir, emb.webview.data_dir)
	}
	cache_dir := if cfg.cache_dir.trim_space() != '' {
		cfg.cache_dir
	} else {
		emb_first(win.cache_dir, emb.webview.cache_dir)
	}
	icon_path := if cfg.icon_path.trim_space() != '' {
		cfg.icon_path
	} else {
		win.icon
	}
	min_width := if cfg.min_width > 0 { cfg.min_width } else { win.min_width }
	min_height := if cfg.min_height > 0 { cfg.min_height } else { win.min_height }
	max_width := if cfg.max_width > 0 { cfg.max_width } else { win.max_width }
	max_height := if cfg.max_height > 0 { cfg.max_height } else { win.max_height }
	has_position := cfg.has_position || win.has_position
	pos_x := if cfg.has_position { cfg.x } else { win.x }
	pos_y := if cfg.has_position { cfg.y } else { win.y }
	center := cfg.center || win.center
	decorations := if !cfg.decorations {
		false
	} else if win.has_decorations {
		win.decorations
	} else {
		cfg.decorations
	}
	frameless := cfg.frameless || win.frameless
	transparent := cfg.transparent || win.transparent
	always_on_top := cfg.always_on_top || win.always_on_top
	always_on_bottom := cfg.always_on_bottom || win.always_on_bottom
	maximized := cfg.maximized || win.maximized
	fullscreen := cfg.fullscreen || win.fullscreen
	focused := if !cfg.focused {
		false
	} else if win.has_focused {
		win.focused
	} else {
		cfg.focused
	}
	closable := if !cfg.closable {
		false
	} else if win.has_closable {
		win.closable
	} else {
		cfg.closable
	}
	minimizable := if !cfg.minimizable {
		false
	} else if win.has_minimizable {
		win.minimizable
	} else {
		cfg.minimizable
	}
	maximizable := if !cfg.maximizable {
		false
	} else if win.has_maximizable {
		win.maximizable
	} else {
		cfg.maximizable
	}
	custom_titlebar := cfg.custom_titlebar || win.custom_titlebar
	min_engine_version := if cfg.min_engine_version.trim_space() != '' {
		cfg.min_engine_version
	} else {
		emb.webview.min_engine_version
	}
	engine_policy := if cfg.engine_policy != .warn {
		cfg.engine_policy
	} else {
		parse_engine_policy(emb.webview.engine_policy)
	}

	visible := if !cfg.visible {
		false
	} else if win.has_visible {
		win.visible
	} else {
		cfg.visible
	}
	resizable := if !cfg.resizable {
		false
	} else if win.has_resizable {
		win.resizable
	} else {
		cfg.resizable
	}
	drag_drop_enabled := if !cfg.drag_drop_enabled {
		false
	} else if win.has_drag_drop_enabled {
		win.drag_drop_enabled
	} else {
		cfg.drag_drop_enabled
	}
	devtools_shortcut_enabled := if !cfg.devtools_shortcut_enabled {
		false
	} else if emb.webview.has_devtools_shortcut_enabled {
		emb.webview.devtools_shortcut_enabled
	} else {
		cfg.devtools_shortcut_enabled
	}
	bridge_main_frame_only := if !cfg.bridge_main_frame_only {
		false
	} else if emb.webview.has_bridge_main_frame_only {
		emb.webview.bridge_main_frame_only
	} else {
		cfg.bridge_main_frame_only
	}

	mut allowed_schemes := cfg.allowed_schemes.clone()
	for s in emb.webview.allowed_schemes {
		if s !in allowed_schemes {
			allowed_schemes << s
		}
	}
	mut trusted_origins := cfg.trusted_origins.clone()
	for o in emb.webview.origins {
		if o !in trusted_origins {
			trusted_origins << o
		}
	}

	element_fullscreen := if !cfg.element_fullscreen {
		false
	} else if emb.webview.has_element_fullscreen {
		emb.webview.element_fullscreen
	} else {
		cfg.element_fullscreen
	}

	mut merged_headers := emb.webview.response_headers.clone()
	for hk, hv in cfg.response_headers {
		merged_headers[hk] = hv
	}
	eff_bg := if cfg.background_color.set {
		cfg.background_color
	} else if emb.webview.background_color.trim_space() != '' {
		webview.parse_rgba_color(emb.webview.background_color) or { cfg.background_color }
	} else {
		cfg.background_color
	}
	eff_ua := if cfg.user_agent.trim_space() != '' {
		cfg.user_agent
	} else {
		emb.webview.user_agent
	}
	eff_zoom_hotkeys := if !cfg.zoom_hotkeys_enabled {
		false
	} else if emb.webview.has_zoom_hotkeys_enabled {
		emb.webview.zoom_hotkeys_enabled
	} else {
		cfg.zoom_hotkeys_enabled
	}
	eff_ds_id := if cfg.data_store_identifier.trim_space() != '' {
		cfg.data_store_identifier
	} else {
		emb.webview.data_store_identifier
	}
	eff_proxy := if cfg.proxy_url.trim_space() != '' {
		cfg.proxy_url
	} else {
		emb.webview.proxy_url
	}

	return WebviewBackendConfig{
		...cfg
		app_id:                    app_id
		app_name:                  app_name
		url:                       url
		dev_url:                   dev_url
		debug:                     cfg.debug || emb.webview.devtools || win.devtools
		visible:                   visible
		resizable:                 resizable
		drag_drop_enabled:         drag_drop_enabled
		autoplay:                  cfg.autoplay || emb.webview.autoplay
		element_fullscreen:        element_fullscreen
		min_width:                 min_width
		min_height:                min_height
		max_width:                 max_width
		max_height:                max_height
		x:                         pos_x
		y:                         pos_y
		has_position:              has_position
		center:                    center
		decorations:               decorations
		frameless:                 frameless
		transparent:               transparent
		always_on_top:             always_on_top
		always_on_bottom:          always_on_bottom
		maximized:                 maximized
		fullscreen:                fullscreen
		focused:                   focused
		closable:                  closable
		minimizable:               minimizable
		maximizable:               maximizable
		custom_titlebar:           custom_titlebar
		csp:                       csp
		csp_disabled:              csp_disabled
		csp_nonces:                cfg.csp_nonces || emb.webview.csp_nonces
		freeze_prototype:          cfg.freeze_prototype || emb.webview.freeze_prototype
		response_headers:          merged_headers
		user_data_folder:          user_data_folder
		data_dir:                  data_dir
		cache_dir:                 cache_dir
		icon_path:                 icon_path
		disable_webrtc:            cfg.disable_webrtc || emb.webview.disable_webrtc
		disable_link_preconnect:   cfg.disable_link_preconnect || emb.webview.disable_link_preconnect
		require_sandbox:           cfg.require_sandbox || emb.webview.require_sandbox
		min_engine_version:        min_engine_version
		engine_policy:             engine_policy
		strict_guards:             cfg.strict_guards || emb.webview.strict_guards
		allow_devtools_release:    cfg.allow_devtools_release || emb.webview.allow_devtools_release
			|| win.allow_devtools_release
		bridge_main_frame_only:    bridge_main_frame_only
		devtools_shortcut_enabled: devtools_shortcut_enabled
		allowed_schemes:           allowed_schemes
		trusted_origins:           trusted_origins
		window_state:              cfg.window_state || emb.window_state
		background_color:          eff_bg
		user_agent:                eff_ua
		zoom_hotkeys_enabled:      eff_zoom_hotkeys
		incognito:                 cfg.incognito || emb.webview.incognito
		data_store_identifier:     eff_ds_id
		proxy_url:                 eff_proxy
	}
}

fn parse_emb_wv2_fixed_dir(mode_any json2.Any) string {
	match mode_any {
		map[string]json2.Any {
			t := emb_first(emb_str(mode_any, 'type'), emb_str(mode_any, 'mode')).trim_space().to_lower()
			if t == 'fixedruntime' || t == 'fixed_runtime' {
				p := emb_str(mode_any, 'path').trim_space()
				return if p != '' { p } else { 'webview2-runtime' }
			}
		}
		string {
			t := mode_any.trim_space().to_lower()
			if t == 'fixedruntime' || t == 'fixed_runtime' {
				return 'webview2-runtime'
			}
		}
		else {}
	}
	return ''
}

// resolve_bundled_webview2_fixed_runtime checks for a bundled WebView2 Fixed
// Version Runtime directory beside `exe_dir` (checking `configured_rel`,
// `webview2-runtime.path`, and `webview2-runtime/`) and returns its path when
// present.
pub fn resolve_bundled_webview2_fixed_runtime(exe_dir string, configured_rel string) string {
	if exe_dir.trim_space() == '' {
		return ''
	}
	mut candidates := []string{}
	marker := os.join_path(exe_dir, 'webview2-runtime.path')
	if os.is_file(marker) {
		rel := (os.read_file(marker) or { '' }).trim_space()
		if rel != '' {
			candidates << if os.is_abs_path(rel) { rel } else { os.join_path(exe_dir, rel) }
		}
	}
	if configured_rel.trim_space() != '' {
		rel := configured_rel.trim_space()
		candidates << if os.is_abs_path(rel) { rel } else { os.join_path(exe_dir, rel) }
	}
	candidates << os.join_path(exe_dir, 'webview2-runtime')
	for cand in candidates {
		if os.is_dir(cand) {
			return cand
		}
	}
	return ''
}

// apply_bundled_webview2_fixed_runtime_env sets
// `WEBVIEW2_BROWSER_EXECUTABLE_FOLDER` (without overwriting an explicit user
// env var) when a bundled Fixed Version WebView2 runtime directory exists
// beside the executable so WebView2Loader.dll uses it at startup.
pub fn apply_bundled_webview2_fixed_runtime_env(exe_dir string, configured_rel string) string {
	if os.getenv('WEBVIEW2_BROWSER_EXECUTABLE_FOLDER').trim_space() != '' {
		return os.getenv('WEBVIEW2_BROWSER_EXECUTABLE_FOLDER').trim_space()
	}
	found := resolve_bundled_webview2_fixed_runtime(exe_dir, configured_rel)
	if found != '' {
		os.setenv('WEBVIEW2_BROWSER_EXECUTABLE_FOLDER', found, false)
	}
	return found
}

// resolve_backend_config_with_embedded resolves the active `EmbeddedAppConfig`
// (preferring explicit `manifest_json`/`manifest_path` over the build-time
// registered config) and overlays it onto `cfg`.
fn resolve_backend_config_with_embedded(cfg WebviewBackendConfig) (WebviewBackendConfig, EmbeddedAppConfig) {
	mut emb := embedded_app_config()
	if cfg.manifest_json.trim_space() != '' {
		if parsed := parse_embedded_config_json(cfg.manifest_json) {
			emb = parsed
		}
	} else if cfg.manifest_path.trim_space() != '' {
		if raw := os.read_file(cfg.manifest_path) {
			if parsed := parse_embedded_config_json(raw) {
				emb = parsed
			}
		}
	}
	if !emb.loaded {
		return cfg, emb
	}
	return apply_embedded_config(cfg, emb), emb
}

// window_for_name returns the matching `windows[]` entry or primary `window`.
pub fn (e EmbeddedAppConfig) window_for_name(name string) EmbeddedWindowConfig {
	target := if name.trim_space() != '' { name.trim_space() } else { 'main' }
	for w in e.windows {
		if w.id == target {
			return EmbeddedWindowConfig{
				id:                     w.id
				title:                  emb_first(w.title, e.window.title)
				width:                  if w.width > 0 { w.width } else { e.window.width }
				height:                 if w.height > 0 { w.height } else { e.window.height }
				min_width:              if w.min_width > 0 {
					w.min_width
				} else {
					e.window.min_width
				}
				min_height:             if w.min_height > 0 {
					w.min_height
				} else {
					e.window.min_height
				}
				max_width:              if w.max_width > 0 {
					w.max_width
				} else {
					e.window.max_width
				}
				max_height:             if w.max_height > 0 {
					w.max_height
				} else {
					e.window.max_height
				}
				x:                      if w.has_position { w.x } else { e.window.x }
				y:                      if w.has_position { w.y } else { e.window.y }
				has_position:           w.has_position || e.window.has_position
				center:                 w.center || e.window.center
				resizable:              if w.has_resizable {
					w.resizable
				} else {
					e.window.resizable
				}
				has_resizable:          w.has_resizable || e.window.has_resizable
				visible:                if w.has_visible { w.visible } else { e.window.visible }
				has_visible:            w.has_visible || e.window.has_visible
				decorations:            if w.has_decorations {
					w.decorations
				} else {
					e.window.decorations
				}
				has_decorations:        w.has_decorations || e.window.has_decorations
				frameless:              w.frameless || e.window.frameless
				transparent:            w.transparent || e.window.transparent
				always_on_top:          w.always_on_top || e.window.always_on_top
				always_on_bottom:       w.always_on_bottom || e.window.always_on_bottom
				maximized:              w.maximized || e.window.maximized
				fullscreen:             w.fullscreen || e.window.fullscreen
				focused:                if w.has_focused { w.focused } else { e.window.focused }
				has_focused:            w.has_focused || e.window.has_focused
				closable:               if w.has_closable {
					w.closable
				} else {
					e.window.closable
				}
				has_closable:           w.has_closable || e.window.has_closable
				minimizable:            if w.has_minimizable {
					w.minimizable
				} else {
					e.window.minimizable
				}
				has_minimizable:        w.has_minimizable || e.window.has_minimizable
				maximizable:            if w.has_maximizable {
					w.maximizable
				} else {
					e.window.maximizable
				}
				has_maximizable:        w.has_maximizable || e.window.has_maximizable
				custom_titlebar:        w.custom_titlebar || e.window.custom_titlebar
				parent:                 emb_first(w.parent, e.window.parent)
				drag_drop_enabled:      if w.has_drag_drop_enabled {
					w.drag_drop_enabled
				} else {
					e.window.drag_drop_enabled
				}
				has_drag_drop_enabled:  w.has_drag_drop_enabled || e.window.has_drag_drop_enabled
				devtools:               w.devtools || e.window.devtools
				url:                    emb_first(w.url, e.window.url)
				icon:                   emb_first(w.icon, e.window.icon)
				user_data_folder:       emb_first(w.user_data_folder, e.window.user_data_folder)
				data_dir:               emb_first(w.data_dir, e.window.data_dir)
				cache_dir:              emb_first(w.cache_dir, e.window.cache_dir)
				allow_devtools_release: w.allow_devtools_release || e.window.allow_devtools_release
			}
		}
	}
	return e.window
}

// resolve_window_params fills empty title or non-positive dimensions from
// `b.embedded_cfg` while keeping explicit non-empty/positive code values.
fn (b &WebviewBackend) resolve_window_params(title string, width int, height int) (string, int, int) {
	if !b.embedded_cfg.loaded {
		return title, width, height
	}
	win := b.embedded_cfg.window_for_name(b.cfg.window_name)
	eff_title := if title.trim_space() != '' && title != 'Untitled' {
		title
	} else if win.title != '' {
		win.title
	} else {
		title
	}
	eff_width := if width > 0 {
		width
	} else if win.width > 0 {
		win.width
	} else {
		width
	}
	eff_height := if height > 0 {
		height
	} else if win.height > 0 {
		win.height
	} else {
		height
	}
	return eff_title, eff_width, eff_height
}

// updater_config returns the resolved `updater` section from `vulpi.config.json`.
pub fn (b &WebviewBackend) updater_config() EmbeddedUpdaterConfig {
	return b.embedded_cfg.updater
}

fn parse_engine_policy(raw string) webview.EnginePolicy {
	return match raw.trim_space().to_lower() {
		'block_remote' { .block_remote }
		'refuse' { .refuse }
		else { .warn }
	}
}

fn parse_embedded_window(m map[string]json2.Any, default_id string) EmbeddedWindowConfig {
	mut id := emb_str(m, 'id')
	if id == '' {
		id = emb_str(m, 'label')
	}
	if id == '' {
		id = default_id
	}
	return EmbeddedWindowConfig{
		id:                     id
		title:                  emb_str(m, 'title')
		width:                  emb_int(m, 'width', 0)
		height:                 emb_int(m, 'height', 0)
		min_width:              emb_int(m, 'min_width', 0)
		min_height:             emb_int(m, 'min_height', 0)
		max_width:              emb_int(m, 'max_width', 0)
		max_height:             emb_int(m, 'max_height', 0)
		x:                      emb_int(m, 'x', 0)
		y:                      emb_int(m, 'y', 0)
		has_position:           'x' in m && 'y' in m
		center:                 emb_bool(m, 'center')
		resizable:              emb_bool_default(m, 'resizable', true)
		has_resizable:          'resizable' in m
		visible:                emb_bool_default(m, 'visible', true)
		has_visible:            'visible' in m
		decorations:            emb_bool_default(m, 'decorations', true)
		has_decorations:        'decorations' in m
		frameless:              emb_bool(m, 'frameless')
		transparent:            emb_bool(m, 'transparent')
		always_on_top:          emb_bool(m, 'always_on_top')
		always_on_bottom:       emb_bool(m, 'always_on_bottom')
		maximized:              emb_bool(m, 'maximized')
		fullscreen:             emb_bool(m, 'fullscreen')
		focused:                emb_bool_default(m, 'focused', true)
		has_focused:            'focused' in m
		closable:               emb_bool_default(m, 'closable', true)
		has_closable:           'closable' in m
		minimizable:            emb_bool_default(m, 'minimizable', true)
		has_minimizable:        'minimizable' in m
		maximizable:            emb_bool_default(m, 'maximizable', true)
		has_maximizable:        'maximizable' in m
		custom_titlebar:        emb_bool(m, 'custom_titlebar')
		parent:                 emb_str(m, 'parent')
		drag_drop_enabled:      emb_bool_default(m, 'drag_drop_enabled', true)
		has_drag_drop_enabled:  'drag_drop_enabled' in m
		devtools:               emb_bool(m, 'devtools')
		url:                    emb_str(m, 'url')
		icon:                   emb_str(m, 'icon')
		user_data_folder:       emb_str(m, 'user_data_folder')
		data_dir:               emb_str(m, 'data_dir')
		cache_dir:              emb_str(m, 'cache_dir')
		allow_devtools_release: emb_bool(m, 'allow_devtools_release')
	}
}

fn emb_first(a string, b string) string {
	return if a.trim_space() != '' { a } else { b }
}

fn emb_parse_csp(m map[string]json2.Any) (string, bool) {
	v := m['csp'] or { return '', false }
	return match v {
		string { v, false }
		bool { '', !v }
		json2.Null { '', true }
		else { '', false }
	}
}

fn emb_str(m map[string]json2.Any, key string) string {
	v := m[key] or { return '' }
	return match v {
		string { v }
		else { '' }
	}
}

fn emb_int(m map[string]json2.Any, key string, fallback int) int {
	v := m[key] or { return fallback }
	return match v {
		int { v }
		i64 { int(v) }
		f64 { int(v) }
		else { fallback }
	}
}

fn emb_bool(m map[string]json2.Any, key string) bool {
	v := m[key] or { return false }
	return match v {
		bool { v }
		else { false }
	}
}

fn emb_bool_default(m map[string]json2.Any, key string, fallback bool) bool {
	v := m[key] or { return fallback }
	return match v {
		bool { v }
		string { v.trim_space().to_lower() == 'true' }
		else { fallback }
	}
}

fn emb_str_list(m map[string]json2.Any, key string) []string {
	v := m[key] or { return []string{} }
	mut out := []string{}
	for item in v.as_array() {
		if item is string {
			out << item
		}
	}
	return out
}

fn emb_str_map(m map[string]json2.Any, key string) map[string]string {
	v := m[key] or { return map[string]string{} }
	mut out := map[string]string{}
	if v is map[string]json2.Any {
		for k, val in v {
			if val is string {
				out[k] = val
			}
		}
	}
	return out
}
