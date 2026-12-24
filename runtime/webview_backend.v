// `WebviewBackend` unifies `vulpi.runtime`, `vulpi.window`, `vulpi.webview`,
// `vulpi.ipc`, and `vulpi.capabilities` behind `runtime.Backend` so
// desktop applications do not need `$if darwin / windows / linux` casts.
module runtime

import encoding.base64
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.platform
import vulpi.plugins.confinement
import vulpi.plugins.hosts
import vulpi.webview
import vulpi.window
import json2

@[heap]
struct UiCallResult[T] {
mut:
	val ?T
	err string
	ok  bool
}

@[heap]
struct ViewCloseBox {
mut:
	view webview.WebView
}

// call_on_main_thread runs `op` synchronously on the native UI main thread and returns its result (`DESK-7`).
pub fn call_on_main_thread[T](op fn () !T) !T {
	if webview.is_main_thread() {
		return op()
	}
	ch := chan &UiCallResult[T]{cap: 1}
	webview.dispatch_main(fn [op, ch] [T]() {
		if res := op() {
			ch <- &UiCallResult[T]{
				val: res
				ok:  true
			}
		} else {
			ch <- &UiCallResult[T]{
				err: err.msg()
				ok:  false
			}
		}
	})!
	got := <-ch
	if !got.ok {
		return error(got.err)
	}
	if v := got.val {
		return v
	}
	return error('vulpi.runtime: main-thread call produced no value')
}

// run_on_main_thread runs `op` synchronously on the native UI main thread (`DESK-7`).
pub fn run_on_main_thread(op fn () !) ! {
	_ = call_on_main_thread[bool](fn [op] () !bool {
		op()!
		return true
	})!
}

const max_stale_channels = 4096

// default_ipc_bin_ttl_ms is the default TTL in milliseconds for `vulpi://ipc-bin/` entries purged on navigation (`IPC-9`).
pub const default_ipc_bin_ttl_ms = i64(60000)

// OuterSizeStatus reports `window.outer_size` pixel dimensions alongside `frame_known` (`DESK-10`).
pub struct OuterSizeStatus {
pub:
	width       int
	height      int
	frame_known bool = true
}

struct ChannelRun {
	run_token  u64
	window_id  int
	generation u64
mut:
	terminated bool
}

// WebviewBackendConfig configures a `WebviewBackend` runtime host.
pub struct WebviewBackendConfig {
pub:
	// window_name is the capability window identifier (default `'main'`).
	window_name string = 'main'
	// url is the initial URL loaded by created windows (e.g. `vulpi://app/`).
	url string
	// debug enables webview developer tools when true.
	debug bool
	// visible controls whether created windows are initially visible.
	visible bool = true
	// exit_on_last_window_closed exits the native event loop when the last
	// window closes (default true).
	exit_on_last_window_closed bool = true
	// resizable controls whether created windows may be resized.
	resizable bool = true
	// origin overrides the expected IPC origin (defaults to `extract_origin(url)`).
	origin string
	// perms sets the explicit deny-by-default capability set when no manifest is given.
	perms capabilities.PermissionSet
	// manifest_path optionally loads `vulpi.config.json` / `vulpi.capabilities.json`.
	manifest_path string
	// manifest_json optionally parses raw JSON manifest content directly.
	manifest_json string
	// async_workers starts a bounded `ipc.DispatchQueue` worker pool when `> 0`.
	async_workers int
	// max_payload_bytes caps incoming bridge JSON payloads (default 1 MiB).
	max_payload_bytes int = ipc.default_max_message_bytes
	// allow_subframe_origins opts specific iframe origins into the JS bridge.
	allow_subframe_origins []string
	// navigation_allowlist lists explicitly permitted external navigation URLs.
	navigation_allowlist []string
	// allow_remote_navigation permits top-level remote http(s) navigation.
	allow_remote_navigation bool
	// allow_insecure_http permits plain http:// for allowlisted remote hosts.
	allow_insecure_http bool
	// csp specifies an optional Content-Security-Policy header.
	csp string
	// user_data_folder overrides the Windows WebView2 user data directory.
	user_data_folder string
	// app_id identifies the application (default `'vulpi'`).
	app_id string = 'vulpi'
	// app_name optionally sets the desktop notification display name (defaults to `'Vulpi'`).
	app_name string
	// assets registers static/embedded `vulpi://app/` web assets.
	assets map[string][]u8
	// min_width sets an optional minimum window width in logical pixels.
	min_width int
	// min_height sets an optional minimum window height in logical pixels.
	min_height int
	// max_width sets an optional maximum window width in logical pixels (0 = unset).
	max_width int
	// max_height sets an optional maximum window height in logical pixels (0 = unset).
	max_height int
	// x sets an optional initial horizontal window position in logical pixels.
	x int
	// y sets an optional initial vertical window position in logical pixels.
	y int
	// has_position applies `x` and `y` at window creation when true.
	has_position bool
	// center centers created windows on their monitor when true.
	center bool
	// decorations controls whether OS titlebar and window borders are shown (default true).
	decorations bool = true
	// frameless requests an undecorated window without OS chrome.
	frameless bool
	// transparent requests a transparent window and webview surface where supported.
	transparent bool
	// always_on_top keeps created windows above standard windows where supported.
	always_on_top bool
	// always_on_bottom keeps created windows below standard windows where supported.
	always_on_bottom bool
	// maximized opens created windows maximized when true.
	maximized bool
	// fullscreen opens created windows fullscreen when true.
	fullscreen bool
	// focused controls whether created windows take focus when shown (default true).
	focused bool = true
	// closable controls whether OS close chrome is enabled (default true).
	closable bool = true
	// minimizable controls whether OS minimize chrome is enabled (default true).
	minimizable bool = true
	// maximizable controls whether OS maximize chrome is enabled (default true).
	maximizable bool = true
	// custom_titlebar requests full-size client titlebar presentation where supported.
	custom_titlebar bool
	// drag_drop_enabled controls whether native OS file drag-and-drop interception is active.
	drag_drop_enabled bool = true
	// autoplay permits audible media playback without a prior user gesture (default false).
	autoplay bool
	// element_fullscreen permits DOM `element.requestFullscreen()` (default true).
	element_fullscreen bool = true
	// channel_backpressure_policy selects how `emit_channel*` reacts when an
	// `ipc.Channel`'s credit window is exhausted (`.wait`, `.fail`, or `.drop`).
	channel_backpressure_policy ipc.BackpressurePolicy = .wait
	// channel_backpressure_timeout_ms sets the wait timeout in milliseconds when
	// `channel_backpressure_policy` is `.wait`.
	channel_backpressure_timeout_ms i64 = ipc.default_backpressure_wait_ms
	// automation enables WebDriver automation (`VULPI_WEBVIEW_AUTOMATION=1`).
	automation bool
	// custom_schemes lists additional custom URI schemes to register alongside `vulpi://`.
	custom_schemes []string
	// trusted_origins lists app-declared https:// or loopback http:// origins
	// that receive the effective CSP and default child-frame block rules.
	trusted_origins []string
	// content_rules_json optionally installs WebKit Content Blocker rules at startup.
	content_rules_json string
	// disable_link_preconnect disables speculative `<link rel="preconnect">` hints.
	disable_link_preconnect bool
	// disable_webrtc disables WebRTC peer connections where supported.
	disable_webrtc bool
	// navigation_filter optionally installs a custom navigation predicate on `webview.Config`.
	navigation_filter webview.NavigationFilterFn = unsafe { nil }
	// status_bar configures initial mobile status-bar styling and edge-to-edge overlay mode.
	status_bar webview.StatusBarConfig
	// url_schemes lists custom deep-link URL schemes accepted on mobile targets.
	url_schemes []string
	// require_sandbox makes `create` fail when OS web process sandboxing is unavailable.
	require_sandbox bool
	// min_engine_version overrides the minimum acceptable web engine dotted version.
	min_engine_version string
	// engine_policy selects what happens when the detected web engine is older than `min_engine_version`.
	engine_policy webview.EnginePolicy = .warn
	// permissions sets web content permission rules (`webview.permission.<kind>`).
	permissions capabilities.PermissionSet
	// permission_window is the window name matched against `permissions` (default `'main'`).
	permission_window string = 'main'
	// data_dir overrides the persistent WebView data directory.
	data_dir string
	// cache_dir overrides the WebView cache directory.
	cache_dir string
	// allow_devtools_release permits developer tools when built with `-d vulpi_allow_devtools`.
	allow_devtools_release bool
	// csp_disabled disables Vulpi's default Content-Security-Policy injection when true.
	csp_disabled bool
	// csp_nonces stamps fresh per-response cryptographic CSP nonces onto `vulpi://app/` HTML documents.
	csp_nonces bool
	// freeze_prototype freezes core JS built-in prototypes at document start (`security.freeze_prototype`).
	freeze_prototype bool
	// response_headers holds additional validated HTTP response headers for `vulpi://app/` responses
	// (such as `Cross-Origin-Opener-Policy` and `Cross-Origin-Embedder-Policy`).
	response_headers map[string]string
	// strict_guards fails WebView creation when requested security guards cannot be enforced.
	strict_guards bool
	// bridge_main_frame_only restricts native bridge registration and script injection to the main frame (default true).
	bridge_main_frame_only bool = true
	// allowed_schemes lists additional app-registered URI schemes allowed by navigation policy.
	allowed_schemes []string
	// icon_path specifies an optional local filesystem path to the window icon.
	icon_path string
	// icon_rgba specifies an optional raw RGBA8888 pixel buffer (`icon_width * icon_height * 4` bytes).
	icon_rgba []u8
	// icon_width is the pixel width of `icon_rgba`.
	icon_width int
	// icon_height is the pixel height of `icon_rgba`.
	icon_height int
	// ipc_workers configures the `ipc.DispatchQueue` worker count (`0` = inherit `async_workers` / sync dispatch).
	ipc_workers int
	// ipc_queue_cap configures the `ipc.DispatchQueue` buffer capacity (default 512).
	ipc_queue_cap int = 512
	// ipc_bin_max_bytes configures the `ipc.BinaryStore` total capacity in bytes (default 64 MiB).
	ipc_bin_max_bytes uint = 67108864
	// graceful_signal_quit installs OS signal watchers to quit cleanly on SIGINT/SIGTERM/SIGHUP (default true).
	graceful_signal_quit bool = true
	// graceful_webdriver_quit quits the native main loop when a WebDriver `DELETE /session/:id` completes (default true).
	graceful_webdriver_quit bool = true
	// dev_url specifies the active dev server URL matched against manifest `dev_origins` in non-release builds (`DEV-8`).
	dev_url string
	// ipc_bin_ttl_ms sets an expiration TTL in milliseconds for `vulpi://ipc-bin/` entries purged on navigation (`IPC-9`).
	ipc_bin_ttl_ms i64 = default_ipc_bin_ttl_ms
	// on_page_load receives main-frame navigation phase transitions (`started`, `committed`, `finished`).
	on_page_load ?fn (window_id int, ev webview.PageLoadEvent)
	// on_close_requested is invoked before closing a window; returning true vetoes the close.
	on_close_requested ?fn (window_id int) bool
	// on_webview_ready is invoked after native webview construction and bridge/guard setup (`LIFE-6`).
	on_webview_ready ?fn (window_id int, view voidptr)
	// on_page_load_error receives main-frame load failures (`LIFE-2`).
	on_page_load_error ?fn (window_id int, ev webview.PageLoadErrorEvent)
	// on_web_process_terminated receives web content process termination notices (`LIFE-2`).
	on_web_process_terminated ?fn (window_id int, ev webview.WebProcessTerminatedEvent)
	// show_fallback_timeout_ms optionally auto-shows a hidden (`visible: false`) window (`LIFE-2`).
	show_fallback_timeout_ms int
	// exit_on_dbus_close controls whether GLib terminates when session D-Bus closes (`LIFE-5`, default true).
	exit_on_dbus_close bool = true
	// content_rules_schemes lists schemes gated by `content_rules_json` compilation (`WEB-1`).
	content_rules_schemes []string
	// content_rules_identifier overrides the persistent content rule list name (`WEB-2`).
	content_rules_identifier string
	// content_rules_store_dir overrides the content rule store directory (`WEB-2`).
	content_rules_store_dir string
	// on_content_rules_compiled receives async content rule compilation outcomes (`WEB-1`).
	on_content_rules_compiled ?fn (window_id int, ok bool, err_msg string)
	// devtools_shortcut_enabled enables Ctrl+Shift+I / Cmd+Option+I when devtools are allowed (`DESK-13`, default true).
	devtools_shortcut_enabled bool = true
	// on_notification_activated is invoked after focusing the window on notification activation (`DESK-2`).
	on_notification_activated ?fn (ev webview.NotificationActivatedEvent)
	// on_notification_closed receives desktop notification close events (`DESK-2`).
	on_notification_closed ?fn (ev webview.NotificationClosedEvent)
	// on_notification_state receives final asynchronous notification delivery states (`submitted` or `failed`).
	on_notification_state ?fn (ev webview.NotificationStateEvent)
	// on_emit_error receives asynchronous `emit_event` / `emit_event_raw` failures
	// marshaled from background worker threads.
	on_emit_error ?fn (window_id int, event string, err_msg string)
	// window_state automatically restores saved window bounds/flags before show
	// and persists them on close and quit (`#271`).
	window_state bool
	// window_state_path optionally overrides the JSON persistence path for `window_state`.
	window_state_path string
	// title_bar_style selects macOS title bar style (`visible`, `transparent`, `overlay`).
	title_bar_style webview.TitleBarStyle = .visible
	// hidden_title hides native title text on macOS title bars.
	hidden_title bool
	// traffic_light_x sets optional macOS traffic light horizontal offset.
	traffic_light_x f64
	// traffic_light_y sets optional macOS traffic light vertical offset.
	traffic_light_y f64
	// has_traffic_light_position applies `traffic_light_x`/`traffic_light_y` at creation.
	has_traffic_light_position bool
	// background_color sets the initial native window and webview background color before paint.
	background_color webview.RgbaColor
	// content_protected excludes created windows from screen capture where supported.
	content_protected bool
	// shadow controls OS drop shadows on created windows (default true).
	shadow bool = true
	// has_shadow indicates whether `shadow` was explicitly configured.
	has_shadow bool
	// skip_taskbar hides created windows from the OS taskbar where supported.
	skip_taskbar bool
	// visible_on_all_workspaces pins created windows across all workspaces where supported.
	visible_on_all_workspaces bool
	// effects configures initial native backdrop or vibrancy effects.
	effects webview.WindowEffectsConfig
	// theme selects initial window color scheme (`system`, `light`, or `dark`).
	theme webview.WindowTheme = .system
	// on_focus_changed receives native window focus/blur transitions.
	on_focus_changed ?fn (window_id int, focused bool)
	// on_scale_changed receives native DPI scale factor transitions.
	on_scale_changed ?fn (window_id int, scale f64, width int, height int)
	// on_theme_changed receives native system/window theme changes.
	on_theme_changed ?fn (window_id int, theme webview.WindowTheme)
	// on_window_destroyed is invoked when a native window is destroyed.
	on_window_destroyed ?fn (window_id int)
	// zoom sets the initial webview page zoom factor (`0` = default 1.0).
	zoom f64
	// zoom_hotkeys_enabled enables Ctrl/Cmd +/-/0 zoom shortcuts (default true).
	zoom_hotkeys_enabled bool = true
	// user_agent optionally overrides the webview User-Agent header string.
	user_agent string
	// initialization_scripts lists scripts executed strictly after the bridge on every navigation.
	initialization_scripts []webview.InitScript
	// incognito isolates webview cookies and storage in an ephemeral non-persistent session.
	incognito bool
	// data_directory overrides the persistent profile data directory.
	data_directory string
	// data_store_identifier selects an isolated persistent profile/data store identifier.
	data_store_identifier string
	// proxy_url configures an HTTP/HTTPS/SOCKS proxy for webview page traffic.
	proxy_url string
	// on_download intercepts page-initiated downloads with filename sanitization and destination veto.
	on_download ?webview.DownloadHandlerFn
	// on_download_event observes download requested, progress, and finished events.
	on_download_event ?webview.DownloadEventFn
	// on_new_window answers `window.open` / `target=_blank` requests (including opening a managed window).
	on_new_window ?webview.NewWindowHandlerFn
}

// WindowCreateOptions configures a single window created via `create_window_with`.
@[params]
pub struct WindowCreateOptions {
pub:
	// label is the unique window identifier (defaults to `cfg.window_name`).
	label string
	// title is the initial window title.
	title string
	// url is the per-window initial URL or route (e.g. `vulpi://app/settings`).
	url string
	// width is the initial logical width in pixels (0 = manifest/default).
	width int
	// height is the initial logical height in pixels (0 = manifest/default).
	height int
	// x is the optional initial horizontal position in logical pixels.
	x int
	// y is the optional initial vertical position in logical pixels.
	y int
	// has_position applies `x` and `y` at creation when true.
	has_position bool
	// center centers the window on its monitor at creation when true.
	center bool
	// min_width sets minimum width in logical pixels (0 = inherit/unset).
	min_width int
	// min_height sets minimum height in logical pixels (0 = inherit/unset).
	min_height int
	// max_width sets maximum width in logical pixels (0 = inherit/unset).
	max_width int
	// max_height sets maximum height in logical pixels (0 = inherit/unset).
	max_height int
	// resizable optionally overrides user resizability for this window.
	resizable ?bool
	// visible optionally overrides initial visibility for this window.
	visible ?bool
	// decorations optionally overrides OS chrome borders and titlebar.
	decorations ?bool
	// frameless requests an undecorated window without OS chrome.
	frameless bool
	// transparent optionally requests a transparent window surface.
	transparent ?bool
	// always_on_top optionally pins the window above standard windows.
	always_on_top ?bool
	// always_on_bottom optionally pins the window below standard windows.
	always_on_bottom ?bool
	// maximized optionally starts the window maximized.
	maximized ?bool
	// fullscreen optionally starts the window fullscreen.
	fullscreen ?bool
	// focused optionally controls whether the window takes focus when shown.
	focused ?bool
	// closable optionally controls whether OS close chrome is enabled.
	closable ?bool
	// minimizable optionally controls whether OS minimize chrome is enabled.
	minimizable ?bool
	// maximizable optionally controls whether OS maximize chrome is enabled.
	maximizable ?bool
	// custom_titlebar optionally requests full-size client titlebar presentation.
	custom_titlebar ?bool
	// parent optionally links this window as a child of the open window with this label.
	parent string
	// parent_id optionally links this window as a child of the open window with this id.
	parent_id int
	// icon_path optionally overrides the window icon file path.
	icon_path string
	// icon_rgba optionally overrides the window icon RGBA8888 pixels.
	icon_rgba []u8
	// icon_width is the pixel width of `icon_rgba`.
	icon_width int
	// icon_height is the pixel height of `icon_rgba`.
	icon_height int
	// origin optionally overrides the expected IPC bridge origin for this window.
	origin string
	// perms optionally overrides the capability PermissionSet for this window.
	perms ?capabilities.PermissionSet
	// debug optionally overrides developer tools enablement for this window.
	debug ?bool
	// drag_drop_enabled optionally overrides drag-and-drop acceptance for this window.
	drag_drop_enabled ?bool
	// autoplay optionally overrides media autoplay policy for this window.
	autoplay ?bool
	// element_fullscreen optionally overrides DOM element fullscreen permission for this window.
	element_fullscreen ?bool
}

// WindowInfo describes an open window registered with `WebviewBackend`.
pub struct WindowInfo {
pub:
	// window_id is the numeric backend window id.
	window_id int
	// label is the unique window label.
	label string
	// title is the current window title.
	title string
	// url is the window's configured initial URL/route.
	url string
	// visible reports whether the window is currently visible.
	visible bool
	// parent_id is the parent window id, or 0 for top-level windows.
	parent_id int
	// parent_label is the parent window label, or empty for top-level windows.
	parent_label string
}

// WebviewBackend implements `runtime.Backend` on top of real native
// `webview.WebView` instances, `window.Window` state tracking,
// `ipc.Router`, `ipc.DispatchQueue`, `ipc.BinaryStore`, and
// `capabilities.PermissionSet` / `capabilities.ManifestConfig`.
@[heap]
pub struct WebviewBackend {
mut:
	mu                               &sync.Mutex = sync.new_mutex()
	cfg                              WebviewBackendConfig
	embedded_cfg                     EmbeddedAppConfig
	manifest_cfg                     capabilities.ManifestConfig
	has_manifest                     bool
	perms                            capabilities.PermissionSet
	router                           ipc.Router
	queue                            &ipc.DispatchQueue = unsafe { nil }
	binary_store                     ipc.BinaryStore
	grants                           &capabilities.GrantRegistry = capabilities.new_grant_registry()
	asset_registry                   &webview.AssetRegistry      = webview.new_asset_registry()
	bound_adapters                   []hosts.Bindings
	cleanup_hooks                    []CleanupHook
	notification_tickets             []webview.NotificationTicket
	next_id                          int = 1
	channel_seqs                     map[string]u64
	channel_windows                  map[string]int
	channel_generations              map[string]u64
	channel_runs                     map[string]ChannelRun
	channel_policies                 map[string]ipc.BackpressurePolicy
	channel_timeouts                 map[string]i64
	next_channel_run_token           u64
	stale_channels                   map[string]bool
	stale_channel_order              []string
	page_generations                 map[int]u64
	views                            map[int]webview.WebView
	view_ids                         map[int]u64
	windows                          map[int]window.Window
	labels                           map[int]string
	label_to_id                      map[string]int
	window_urls                      map[int]string
	window_origins                   map[int]string
	window_perms                     map[int]capabilities.PermissionSet
	parent_ids                       map[int]int
	child_ids                        map[int][]int
	min_widths                       map[int]int
	min_heights                      map[int]int
	max_widths                       map[int]int
	max_heights                      map[int]int
	dropped_paths                    map[string][]string
	lifecycle_app                    &App = unsafe { nil }
	mobile_paused                    bool
	notification_wired               bool
	notification_focus_window_id     int
	ipc_bin_frame_token              string
	darwin_terminate_hook_registered bool
	w4                               &Wave4RuntimeState = unsafe { nil }
	w5                               &Wave5RuntimeState = unsafe { nil }
}

// new_webview_backend creates a configured `WebviewBackend`, loading any
// `vulpi.config.json` / `vulpi.capabilities.json` manifest, registering
// `vulpi://app/` assets + `vulpi://ipc-bin/` binary store, and starting
// an optional async IPC worker pool.
pub fn new_webview_backend(raw_cfg WebviewBackendConfig) !&WebviewBackend {
	cfg, embedded_cfg := resolve_backend_config_with_embedded(raw_cfg)
	mut has_manifest := false
	mut manifest := capabilities.ManifestConfig{}
	if cfg.manifest_json.trim_space() != '' {
		manifest = capabilities.load_manifest_json(cfg.manifest_json)!
		has_manifest = true
	} else if cfg.manifest_path.trim_space() != '' {
		raw := os.read_file(cfg.manifest_path) or {
			return error('vulpi.runtime: failed to read manifest "${cfg.manifest_path}": ${err.msg()}')
		}
		manifest = capabilities.load_manifest_json(raw)!
		has_manifest = true
	}
	mut perms := cfg.perms
	mut configured_dev_url := cfg.dev_url.trim_space()
	if configured_dev_url == '' {
		configured_dev_url = os.getenv('VULPI_DEV_URL').trim_space()
	}
	if configured_dev_url == '' && has_manifest {
		configured_dev_url = manifest.dev_url.trim_space()
	}
	mut include_dev_origins := false
	mut active_dev_origin := ''
	if !webview.release_build() && configured_dev_url != '' {
		dev_orig := webview.extract_origin(configured_dev_url)
		url_orig := if cfg.url.trim_space() != '' {
			webview.extract_origin(cfg.url.trim_space())
		} else {
			''
		}
		if dev_orig != '' && (url_orig == '' || url_orig == dev_orig) {
			include_dev_origins = true
			active_dev_origin = dev_orig
		}
	}
	mut active_dev_origins := []string{}
	if has_manifest {
		manifest_perms := manifest.to_permission_set_with_options(capabilities.PermissionSetOptions{
			include_dev_origins: include_dev_origins
			active_dev_origin:   active_dev_origin
		})
		for cap in manifest_perms.allow {
			perms.grant(cap)
		}
		for cap in manifest_perms.deny {
			perms.revoke(cap)
		}
		if include_dev_origins {
			active_dev_origins = manifest.active_dev_origins_for(active_dev_origin)
		}
	}
	router := ipc.new_router()
	mut gr := capabilities.new_grant_registry()
	mut ar := webview.new_asset_registry()
	ar.attach_grants(gr, true)
	if cfg.app_name.trim_space() != '' {
		webview.set_notification_app_name(cfg.app_name.trim_space())
	}
	bin_limit := if cfg.ipc_bin_max_bytes > 0 {
		if cfg.ipc_bin_max_bytes > uint(max_int) {
			max_int
		} else {
			int(cfg.ipc_bin_max_bytes)
		}
	} else {
		ipc.default_max_binary_store_bytes
	}
	mut b := &WebviewBackend{
		cfg:            cfg
		embedded_cfg:   embedded_cfg
		manifest_cfg:   manifest
		has_manifest:   has_manifest
		perms:          perms
		router:         router
		binary_store:   ipc.new_binary_store(bin_limit)
		grants:         gr
		asset_registry: ar
	}
	b.router.attach_binary_store(mut b.binary_store)
	mut b_ref := b
	b.router.on_cancel(fn [mut b_ref] (target_id string) bool {
		return b_ref.cancel_channel(target_id)
	})
	b.router.register('ipc.channel_ack', fn [mut b_ref] (msg ipc.Message) !string {
		return b_ref.handle_builtin_channel_ack(msg)!
	})
	mut reg := webview.default_protocol_registry()
	ar.install(mut reg, webview.default_asset_scheme) or {}
	reg.set_csp_disabled(cfg.csp_disabled)
	reg.set_csp_nonce_enabled(cfg.csp_nonces)
	if !cfg.csp_disabled {
		if cfg.csp.trim_space() != '' {
			reg.set_csp(cfg.csp)
		} else if has_manifest && manifest.remote.csp.trim_space() != '' {
			reg.set_csp(manifest.remote.csp)
		}
	}
	if cfg.response_headers.len > 0 {
		reg.set_response_headers(cfg.response_headers)!
	}
	$if windows {
		exe := os.executable()
		if exe != '' {
			apply_bundled_webview2_fixed_runtime_env(os.dir(exe), embedded_cfg.webview.webview2_fixed_runtime_dir)
		}
	}
	expected_origin := b.effective_origin(cfg.url)
	mut allowed_ipc_bin_origins := []string{}
	if expected_origin != '' {
		reg.set_cors_origin(expected_origin)
		allowed_ipc_bin_origins << expected_origin
	} else {
		reg.set_cors_origin('vulpi://app')
		allowed_ipc_bin_origins << 'vulpi://app'
	}
	for sub in cfg.allow_subframe_origins {
		s := sub.trim_space()
		if s != '' && s !in allowed_ipc_bin_origins {
			allowed_ipc_bin_origins << s
		}
	}
	if !webview.release_build() && active_dev_origins.len > 0 {
		reg.set_dev_origins(active_dev_origins)
		for dev_o in active_dev_origins {
			if dev_o !in allowed_ipc_bin_origins {
				allowed_ipc_bin_origins << dev_o
			}
		}
	} else {
		reg.set_dev_origins([]string{})
	}
	reg.set_require_ipc_bin_origin(true)
	reg.set_ipc_bin_allowed_origins(allowed_ipc_bin_origins)
	if cfg.assets.len > 0 {
		reg.register_assets_map(cfg.assets)!
	}
	reg.attach_binary_store(&b.binary_store)
	reg.set_ipc_bin_consume_on_fetch(true)
	b.router.set_max_payload_bytes(cfg.max_payload_bytes)
	workers := if cfg.async_workers > 0 {
		cfg.async_workers
	} else {
		cfg.ipc_workers
	}
	if workers > 0 {
		q_cap := if cfg.ipc_queue_cap > 0 { cfg.ipc_queue_cap } else { 512 }
		b.queue = ipc.new_dispatch_queue(b.router, workers, q_cap)!
		reg.register_ipc_bin_invoke_handler(unsafe { nil })
		reg.register_ipc_bin_invoke_async_handler(fn [mut b_ref] (req webview.ProtocolRequest, mut responder webview.SchemeResponder) {
			mut resp_ptr := unsafe { &responder }
			b_ref.dispatch_ipc_bin_async(req, mut resp_ptr)
		})
	} else {
		reg.register_ipc_bin_invoke_async_handler(unsafe { nil })
		reg.register_ipc_bin_invoke_handler(fn [mut b_ref] (req webview.ProtocolRequest) webview.ProtocolResponse {
			return b_ref.handle_ipc_bin_invoke(req)
		})
	}
	b.ensure_darwin_terminate_hook()
	return b
}

// load_manifest_from_dir loads `vulpi.config.json` (or fallback
// `vulpi.capabilities.json`) from `dir` when present.
pub fn load_manifest_from_dir(dir string) !capabilities.ManifestConfig {
	for name in ['vulpi.config.json', 'vulpi.capabilities.json'] {
		p := os.join_path(dir, name)
		if os.is_file(p) {
			raw := os.read_file(p)!
			return capabilities.load_manifest_json(raw)!
		}
	}
	return error('vulpi.runtime: no vulpi.config.json or vulpi.capabilities.json in "${dir}"')
}

// register_command registers a command handler on the backend's IPC router.
pub fn (mut b WebviewBackend) register_command(command string, handler ipc.Handler) {
	b.router.register(command, handler)
}

// register_command_with_limit registers a command handler with a per-command
// payload byte ceiling (`<= 0` inherits the global `max_payload_bytes`).
pub fn (mut b WebviewBackend) register_command_with_limit(command string, max_payload_bytes int, handler ipc.Handler) {
	b.router.register_with_limit(command, max_payload_bytes, handler)
}

// set_command_max_payload_bytes configures a per-command payload byte ceiling
// on the backend's IPC router (`<= 0` clears the override).
pub fn (mut b WebviewBackend) set_command_max_payload_bytes(command string, max_bytes int) {
	b.router.set_command_max_payload_bytes(command, max_bytes)
}

// grant_capability grants a capability on the backend's permission set.
pub fn (mut b WebviewBackend) grant_capability(cap capabilities.Capability) {
	b.mu.lock()
	defer { b.mu.unlock() }
	b.perms.grant(cap)
}

// set_ipc_bin_frame_token configures an expected `X-Vulpi-Frame-Token` secret
// required on `vulpi://ipc-bin/__invoke/` requests when non-empty.
pub fn (mut b WebviewBackend) set_ipc_bin_frame_token(token string) {
	trimmed := token.trim_space()
	b.mu.lock()
	b.ipc_bin_frame_token = trimmed
	b.mu.unlock()
	mut reg := webview.default_protocol_registry()
	reg.set_ipc_bin_frame_token(trimmed)
}

fn constant_time_token_match(a string, b string) bool {
	if a.len == 0 || a.len != b.len {
		return false
	}
	mut diff := u8(0)
	for i in 0 .. a.len {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}

fn ipc_bin_error_response(status int, reason string, msg string, err_code string) webview.ProtocolResponse {
	mut hdrs := map[string]string{}
	if err_code != '' {
		hdrs['X-Vulpi-Error-Code'] = err_code
	}
	return webview.ProtocolResponse{
		status:    status
		reason:    reason
		mime_type: 'text/plain; charset=utf-8'
		body:      msg.bytes()
		headers:   hdrs
	}
}

fn is_ipc_bin_child_frame_request(req webview.ProtocolRequest) bool {
	if req.frame_kind == .child {
		return true
	}
	dest := req.header('Sec-Fetch-Dest').trim_space().to_lower()
	return dest in ['iframe', 'frame', 'embed', 'object']
}

fn (mut b WebviewBackend) validate_ipc_bin_invoke(req webview.ProtocolRequest) ?webview.ProtocolResponse {
	b.mu.lock()
	expected_origin := b.effective_origin(b.cfg.url)
	subframes := b.cfg.allow_subframe_origins.clone()
	window_name := b.cfg.window_name
	perms := b.perms
	max_bytes := if b.cfg.max_payload_bytes > 0 {
		b.cfg.max_payload_bytes
	} else {
		ipc.default_max_message_bytes
	}
	expected_token := b.ipc_bin_frame_token
	main_frame_only := b.cfg.bridge_main_frame_only
	b.mu.unlock()

	if main_frame_only && is_ipc_bin_child_frame_request(req) {
		return ipc_bin_error_response(403, 'Forbidden', 'Forbidden: child frames cannot access ipc-bin',
			'ipc_bin_forbidden_child_frame')
	}
	cmd := req.path.trim_space()
	if cmd == '' || cmd.contains('..') || cmd.contains('\0') || cmd.contains('\\')
		|| cmd.contains('/') {
		return ipc_bin_error_response(400, 'Bad Request', 'webview: invalid ipc-bin invoke command "${req.path}"',
			'bad_request')
	}
	req_origin := req.header('Origin').trim_space()
	if req_origin == '' || req_origin.to_lower() == 'null'
		|| !webview.is_bridge_origin_allowed(req_origin, expected_origin, subframes) {
		return ipc_bin_error_response(403, 'Forbidden', 'webview: origin "${req_origin}" denied for ipc-bin invoke',
			'capability_denied')
	}
	req_tok := req.header('X-Vulpi-Frame-Token').trim_space()
	if expected_token != '' {
		if req_tok == '' || !constant_time_token_match(req_tok, expected_token) {
			return ipc_bin_error_response(403, 'Forbidden', 'webview: invalid frame token for ipc-bin invoke',
				'capability_denied')
		}
	} else if req_tok != '' {
		return ipc_bin_error_response(403, 'Forbidden', 'webview: unexpected frame token for ipc-bin invoke',
			'capability_denied')
	}
	eff_max_bytes := b.router.effective_max_payload_bytes(cmd, max_bytes)
	if req.body.len > eff_max_bytes {
		return ipc_bin_error_response(413, 'Payload Too Large', 'payload_too_large: binary payload of ${req.body.len} bytes exceeds max_payload_bytes ${eff_max_bytes}',
			'payload_too_large')
	}
	if !perms.check(cmd, window_name, req_origin) {
		return ipc_bin_error_response(403, 'Forbidden', 'webview: capability denied for command "${cmd}"',
			'capability_denied')
	}
	if !b.router.has_binary_handler(cmd) {
		if b.router.has_handler(cmd) {
			return ipc_bin_error_response(501, 'Not Implemented', 'webview: command "${cmd}" is not a binary handler',
				'not_binary_handler')
		}
		err_code := if webview.devtools_allowed() { 'unknown_command' } else { '' }
		return ipc_bin_error_response(404, 'Not Found', 'ipc: unknown command "${cmd}"',
			err_code)
	}
	return none
}

fn ipc_bin_ok_response(raw_bytes []u8) webview.ProtocolResponse {
	return webview.ProtocolResponse{
		status:     200
		reason:     'OK'
		mime_type:  'application/octet-stream'
		body:       raw_bytes
		headers:    {
			'Content-Length': '${raw_bytes.len}'
		}
		total_size: u64(raw_bytes.len)
	}
}

fn on_backend_ipc_bin_reply(user_data voidptr, raw_bytes []u8, err_msg string) {
	if user_data == unsafe { nil } {
		return
	}
	mut responder := &webview.SchemeResponder(user_data)
	if err_msg != '' {
		responder.reply(ipc_bin_error_response(500, 'Internal Server Error', err_msg,
			'handler_error'))
		return
	}
	responder.reply(ipc_bin_ok_response(raw_bytes))
}

// dispatch_ipc_bin_async handles `vulpi://ipc-bin/__invoke/<cmd>` asynchronously
// using `b.queue` when `async_workers > 0` so native scheme callbacks never
// block the UI thread (`IPC-3`).
pub fn (mut b WebviewBackend) dispatch_ipc_bin_async(req webview.ProtocolRequest, mut responder &webview.SchemeResponder) {
	if err_resp := b.validate_ipc_bin_invoke(req) {
		responder.reply(err_resp)
		return
	}
	cmd := req.path.trim_space()
	mut msg_id := req.header('X-Vulpi-Request-Id').trim_space()
	if msg_id == '' {
		msg_id = 'ipc-bin-invoke'
	}
	args_json := req.header('X-Vulpi-Args')
	if b.queue != unsafe { nil } {
		b.queue.submit_binary_with_data(cmd, msg_id, req.body, req.headers, args_json,
			voidptr(responder), on_backend_ipc_bin_reply) or {
			responder.reply(ipc_bin_error_response(503, 'Service Unavailable', err.msg(),
				'queue_full'))
		}
		return
	}
	raw_bytes := b.router.dispatch_binary_raw(cmd, msg_id, req.body, req.headers, args_json) or {
		responder.reply(ipc_bin_error_response(500, 'Internal Server Error', err.msg(),
			'handler_error'))
		return
	}
	responder.reply(ipc_bin_ok_response(raw_bytes))
}

// handle_ipc_bin_invoke enforces Origin, child-frame, optional `X-Vulpi-Frame-Token`,
// `max_payload_bytes`, and `PermissionSet` checks before synchronously dispatching
// `POST`/`PUT` `vulpi://ipc-bin/__invoke/<cmd>` requests when `async_workers == 0`.
pub fn (mut b WebviewBackend) handle_ipc_bin_invoke(req webview.ProtocolRequest) webview.ProtocolResponse {
	if err_resp := b.validate_ipc_bin_invoke(req) {
		return err_resp
	}
	cmd := req.path.trim_space()
	mut msg_id := req.header('X-Vulpi-Request-Id').trim_space()
	if msg_id == '' {
		msg_id = 'ipc-bin-invoke'
	}
	args_json := req.header('X-Vulpi-Args')
	raw_bytes := b.router.dispatch_binary_raw(cmd, msg_id, req.body, req.headers, args_json) or {
		return ipc_bin_error_response(500, 'Internal Server Error', err.msg(), 'handler_error')
	}
	return ipc_bin_ok_response(raw_bytes)
}

// effective_app_id returns the authoritative host application identifier.
pub fn (b &WebviewBackend) effective_app_id() string {
	if b.has_manifest && b.manifest_cfg.app_id.trim_space() != '' {
		return b.manifest_cfg.app_id.trim_space()
	}
	trimmed := b.cfg.app_id.trim_space()
	return if trimmed != '' { trimmed } else { 'vulpi' }
}

fn canonicalize_drop_path(raw string) !string {
	cleaned := capabilities.clean_native_grant_path(raw)!
	if os.exists(cleaned) {
		real := os.real_path(cleaned)
		if real != '' {
			return capabilities.clean_native_grant_path(real) or { cleaned }
		}
	}
	return cleaned
}

// record_dropped_paths records host-delivered OS file-drop paths for `webview_id`.
pub fn (mut b WebviewBackend) record_dropped_paths(webview_id string, paths []string) {
	wv := if webview_id.trim_space() != '' { webview_id.trim_space() } else { b.cfg.window_name }
	mut normalized := []string{cap: paths.len}
	for raw in paths {
		canon := canonicalize_drop_path(raw) or { continue }
		if canon !in normalized {
			normalized << canon
		}
	}
	if normalized.len == 0 {
		return
	}
	b.mu.lock()
	defer { b.mu.unlock() }
	mut cur := b.dropped_paths[wv] or { []string{} }
	for p in normalized {
		if p !in cur {
			if cur.len >= 256 {
				cur.delete(0)
			}
			cur << p
		}
	}
	b.dropped_paths[wv] = cur
}

// consume_dropped_paths verifies that every path in `requested` was natively
// dropped onto `webview_id`, consumes those entries so they cannot be replayed,
// and returns the host-verified paths.
pub fn (mut b WebviewBackend) consume_dropped_paths(webview_id string, requested []string) ![]string {
	wv := if webview_id.trim_space() != '' { webview_id.trim_space() } else { b.cfg.window_name }
	b.mu.lock()
	defer { b.mu.unlock() }
	recorded := b.dropped_paths[wv] or { []string{} }
	if recorded.len == 0 {
		return error('vulpi.runtime: no host-recorded dropped paths for webview "${wv}"')
	}
	if requested.len == 0 {
		b.dropped_paths.delete(wv)
		return recorded.clone()
	}
	mut remaining := recorded.clone()
	mut consumed := []string{cap: requested.len}
	for raw in requested {
		cleaned := capabilities.clean_native_grant_path(raw)!
		canon := canonicalize_drop_path(raw) or { cleaned }
		mut idx := -1
		for i, entry in remaining {
			if entry == canon || entry == cleaned {
				idx = i
				break
			}
		}
		if idx < 0 {
			return error('vulpi.runtime: path "${raw}" was not dropped onto webview "${wv}"')
		}
		consumed << remaining[idx]
		remaining.delete(idx)
	}
	if remaining.len == 0 {
		b.dropped_paths.delete(wv)
	} else {
		b.dropped_paths[wv] = remaining
	}
	return consumed
}

// permissions_for_label extracts the subset of `b.perms` applicable to `label`
// (entries whose `window` equals `label` or `'*'`), enforcing per-window capability isolation.
pub fn (b &WebviewBackend) permissions_for_label(label string) capabilities.PermissionSet {
	mut mb := unsafe { b }
	mb.mu.lock()
	base := mb.perms
	mb.mu.unlock()
	mut scoped := capabilities.new_permission_set()
	for cap in base.allow {
		if cap.window == '*' || cap.window == label {
			scoped.grant(cap)
		}
	}
	for cap in base.deny {
		if cap.window == '*' || cap.window == label {
			scoped.revoke(cap)
		}
	}
	return scoped
}

// effective_origin returns the expected bridge origin for `url`.
pub fn (b &WebviewBackend) effective_origin(url string) string {
	if b.cfg.origin.trim_space() != '' {
		return b.cfg.origin.trim_space()
	}
	if url.trim_space() != '' {
		return webview.extract_origin(url)
	}
	return ''
}

fn (b &WebviewBackend) effective_origin_for(url string, override_origin string) string {
	if override_origin.trim_space() != '' {
		return override_origin.trim_space()
	}
	if url.trim_space() != '' {
		orig := webview.extract_origin(url)
		if orig != '' {
			return orig
		}
	}
	return b.effective_origin(url)
}

fn (b &WebviewBackend) resolve_window_params_for_label(label string, title string, width int, height int) (string, int, int) {
	mut eff_title := title
	mut eff_width := width
	mut eff_height := height
	if b.embedded_cfg.loaded {
		win := b.embedded_cfg.window_for_name(label)
		if (eff_title.trim_space() == '' || eff_title == 'Untitled') && win.title != '' {
			eff_title = win.title
		}
		if eff_width <= 0 && win.width > 0 {
			eff_width = win.width
		}
		if eff_height <= 0 && win.height > 0 {
			eff_height = win.height
		}
	}
	if b.has_manifest {
		for wm in b.manifest_cfg.windows {
			if wm.id == label {
				if (eff_title.trim_space() == '' || eff_title == 'Untitled') && wm.title != '' {
					eff_title = wm.title
				}
				if eff_width <= 0 && wm.width > 0 {
					eff_width = wm.width
				}
				if eff_height <= 0 && wm.height > 0 {
					eff_height = wm.height
				}
				break
			}
		}
	}
	if eff_title.trim_space() == '' {
		eff_title = if label != '' { label } else { 'Vulpi' }
	}
	if eff_width <= 0 {
		eff_width = 800
	}
	if eff_height <= 0 {
		eff_height = 600
	}
	return eff_title, eff_width, eff_height
}

// build_webview_config_for constructs a validated `webview.Config` for a
// specific window label and `WindowCreateOptions`, merging manifest/embedded
// per-window policy, backend defaults, and explicit per-window overrides.
pub fn (b &WebviewBackend) build_webview_config_for(opts WindowCreateOptions) !webview.Config {
	label := if opts.label.trim_space() != '' {
		opts.label.trim_space()
	} else if b.cfg.window_name.trim_space() != '' {
		b.cfg.window_name.trim_space()
	} else {
		'main'
	}
	eff_title, eff_width, eff_height := b.resolve_window_params_for_label(label, opts.title,
		opts.width, opts.height)
	emb_win := if b.embedded_cfg.loaded {
		b.embedded_cfg.window_for_name(label)
	} else {
		EmbeddedWindowConfig{}
	}
	mut nav_list := b.cfg.navigation_allowlist.clone()
	mut allow_remote := b.cfg.allow_remote_navigation
	mut allow_http := b.cfg.allow_insecure_http
	mut csp := b.cfg.csp
	mut app_id := b.cfg.app_id
	is_default_label := label == b.cfg.window_name
	mut target_url := opts.url.trim_space()
	if target_url == '' && !is_default_label && b.has_manifest {
		for wm in b.manifest_cfg.windows {
			if wm.id == label && wm.url.trim_space() != '' {
				target_url = wm.url.trim_space()
				break
			}
		}
	}
	if target_url == '' && !is_default_label && emb_win.url.trim_space() != '' {
		target_url = emb_win.url.trim_space()
	}
	if target_url == '' {
		target_url = b.cfg.url
	}
	if target_url == '' && b.has_manifest {
		for wm in b.manifest_cfg.windows {
			if wm.id == label && wm.url.trim_space() != '' {
				target_url = wm.url.trim_space()
				break
			}
		}
	}
	if target_url == '' && emb_win.url.trim_space() != '' {
		target_url = emb_win.url.trim_space()
	}
	if b.has_manifest {
		for entry in b.manifest_cfg.remote.navigation_allowlist {
			if entry !in nav_list {
				nav_list << entry
			}
		}
		allow_remote = allow_remote || b.manifest_cfg.remote.allow_remote
		allow_http = allow_http || b.manifest_cfg.remote.allow_insecure_http
		if csp == '' {
			csp = b.manifest_cfg.remote.csp
		}
		if b.manifest_cfg.app_id != '' {
			app_id = b.manifest_cfg.app_id
		}
	}
	eff_resizable := opts.resizable or {
		if !is_default_label && emb_win.has_resizable { emb_win.resizable } else { b.cfg.resizable }
	}
	eff_visible := opts.visible or {
		if !is_default_label && emb_win.has_visible { emb_win.visible } else { b.cfg.visible }
	}
	base_decorations := if !is_default_label && emb_win.has_decorations {
		emb_win.decorations
	} else {
		b.cfg.decorations
	}
	eff_decorations := (opts.decorations or { base_decorations }) && !opts.frameless
		&& !b.cfg.frameless && (!(!is_default_label) || !emb_win.frameless)
	eff_transparent := opts.transparent or {
		if !is_default_label { emb_win.transparent || b.cfg.transparent } else { b.cfg.transparent }
	}
	eff_aot := opts.always_on_top or {
		if !is_default_label {
			emb_win.always_on_top || b.cfg.always_on_top
		} else {
			b.cfg.always_on_top
		}
	}
	eff_aob := opts.always_on_bottom or {
		if !is_default_label {
			emb_win.always_on_bottom || b.cfg.always_on_bottom
		} else {
			b.cfg.always_on_bottom
		}
	}
	eff_maximized := opts.maximized or {
		if !is_default_label { emb_win.maximized || b.cfg.maximized } else { b.cfg.maximized }
	}
	eff_fullscreen := opts.fullscreen or {
		if !is_default_label { emb_win.fullscreen || b.cfg.fullscreen } else { b.cfg.fullscreen }
	}
	eff_focused := opts.focused or {
		if !is_default_label && emb_win.has_focused { emb_win.focused } else { b.cfg.focused }
	}
	eff_closable := opts.closable or {
		if !is_default_label && emb_win.has_closable { emb_win.closable } else { b.cfg.closable }
	}
	eff_minimizable := opts.minimizable or {
		if !is_default_label && emb_win.has_minimizable {
			emb_win.minimizable
		} else {
			b.cfg.minimizable
		}
	}
	eff_maximizable := opts.maximizable or {
		if !is_default_label && emb_win.has_maximizable {
			emb_win.maximizable
		} else {
			b.cfg.maximizable
		}
	}
	eff_custom_tb := opts.custom_titlebar or {
		if !is_default_label {
			emb_win.custom_titlebar || b.cfg.custom_titlebar
		} else {
			b.cfg.custom_titlebar
		}
	}
	eff_min_w := if opts.min_width > 0 {
		opts.min_width
	} else if !is_default_label && emb_win.min_width > 0 {
		emb_win.min_width
	} else if b.cfg.min_width > 0 {
		b.cfg.min_width
	} else {
		emb_win.min_width
	}
	eff_min_h := if opts.min_height > 0 {
		opts.min_height
	} else if !is_default_label && emb_win.min_height > 0 {
		emb_win.min_height
	} else if b.cfg.min_height > 0 {
		b.cfg.min_height
	} else {
		emb_win.min_height
	}
	eff_max_w := if opts.max_width > 0 {
		opts.max_width
	} else if !is_default_label && emb_win.max_width > 0 {
		emb_win.max_width
	} else if b.cfg.max_width > 0 {
		b.cfg.max_width
	} else {
		emb_win.max_width
	}
	eff_max_h := if opts.max_height > 0 {
		opts.max_height
	} else if !is_default_label && emb_win.max_height > 0 {
		emb_win.max_height
	} else if b.cfg.max_height > 0 {
		b.cfg.max_height
	} else {
		emb_win.max_height
	}
	eff_has_pos := opts.has_position || b.cfg.has_position
		|| (!is_default_label && emb_win.has_position)
	eff_x := if opts.has_position {
		opts.x
	} else if !is_default_label && emb_win.has_position {
		emb_win.x
	} else {
		b.cfg.x
	}
	eff_y := if opts.has_position {
		opts.y
	} else if !is_default_label && emb_win.has_position {
		emb_win.y
	} else {
		b.cfg.y
	}
	eff_center := opts.center || b.cfg.center || (!is_default_label && emb_win.center)
	eff_dnd := opts.drag_drop_enabled or {
		if !is_default_label && emb_win.has_drag_drop_enabled {
			emb_win.drag_drop_enabled
		} else {
			b.cfg.drag_drop_enabled
		}
	}
	eff_autoplay := opts.autoplay or { b.cfg.autoplay }
	eff_element_fullscreen := opts.element_fullscreen or { b.cfg.element_fullscreen }
	eff_debug := webview.effective_debug_for_config(webview.Config{
		debug:                  opts.debug or {
			if !is_default_label { b.cfg.debug || emb_win.devtools } else { b.cfg.debug }
		}
		allow_devtools_release: b.cfg.allow_devtools_release
	})
	eff_icon_path := if opts.icon_path.trim_space() != '' {
		opts.icon_path.trim_space()
	} else if !is_default_label && emb_win.icon.trim_space() != '' {
		emb_win.icon.trim_space()
	} else if b.cfg.icon_path.trim_space() != '' {
		b.cfg.icon_path.trim_space()
	} else {
		emb_win.icon.trim_space()
	}
	eff_icon_rgba := if opts.icon_rgba.len > 0 {
		opts.icon_rgba.clone()
	} else {
		b.cfg.icon_rgba.clone()
	}
	eff_icon_w := if opts.icon_rgba.len > 0 { opts.icon_width } else { b.cfg.icon_width }
	eff_icon_h := if opts.icon_rgba.len > 0 { opts.icon_height } else { b.cfg.icon_height }
	mut parent_ptr := unsafe { nil }
	parent_lbl := if opts.parent.trim_space() != '' {
		opts.parent.trim_space()
	} else {
		emb_win.parent.trim_space()
	}
	if opts.parent_id > 0 || parent_lbl != '' {
		mut mb := unsafe { b }
		mb.mu.lock()
		mut pid := opts.parent_id
		if pid <= 0 && parent_lbl != '' {
			pid = mb.label_to_id[parent_lbl] or { 0 }
		}
		if pid <= 0 || pid !in mb.views {
			mb.mu.unlock()
			return error('vulpi.runtime: unknown parent window (id=${opts.parent_id}, label="${parent_lbl}")')
		}
		parent_view := mb.views[pid] or {
			mb.mu.unlock()
			return error('vulpi.runtime: parent window ${pid} is not open')
		}
		mb.mu.unlock()
		parent_ptr = webview.native_window_handle(parent_view)
	}
	wv_cfg := webview.Config{
		title:                      eff_title
		width:                      eff_width
		height:                     eff_height
		url:                        target_url
		debug:                      eff_debug
		visible:                    eff_visible
		exit_on_last_window_closed: b.cfg.exit_on_last_window_closed
		max_payload_bytes:          b.cfg.max_payload_bytes
		allow_subframe_origins:     b.cfg.allow_subframe_origins
		navigation_allowlist:       nav_list
		allow_remote_navigation:    allow_remote
		allow_insecure_http:        allow_http
		csp:                        csp
		user_data_folder:           b.cfg.user_data_folder
		app_id:                     app_id
		min_width:                  eff_min_w
		min_height:                 eff_min_h
		max_width:                  eff_max_w
		max_height:                 eff_max_h
		x:                          eff_x
		y:                          eff_y
		has_position:               eff_has_pos
		center:                     eff_center
		resizable:                  eff_resizable
		decorations:                eff_decorations
		transparent:                eff_transparent
		always_on_top:              eff_aot
		always_on_bottom:           eff_aob
		maximized:                  eff_maximized
		fullscreen:                 eff_fullscreen
		focused:                    eff_focused
		closable:                   eff_closable
		minimizable:                eff_minimizable
		maximizable:                eff_maximizable
		custom_titlebar:            eff_custom_tb
		parent_window:              parent_ptr
		drag_drop_enabled:          eff_dnd
		autoplay:                   eff_autoplay
		element_fullscreen:         eff_element_fullscreen
		command_payload_limits:     b.router.command_payload_limits()
		automation:                 b.cfg.automation
		custom_schemes:             b.cfg.custom_schemes.clone()
		trusted_origins:            b.cfg.trusted_origins.clone()
		content_rules_json:         b.cfg.content_rules_json
		content_rules_schemes:      b.cfg.content_rules_schemes.clone()
		content_rules_identifier:   b.cfg.content_rules_identifier
		content_rules_store_dir:    b.cfg.content_rules_store_dir
		on_content_rules_compiled:  b.cfg.on_content_rules_compiled
		disable_link_preconnect:    b.cfg.disable_link_preconnect
		disable_webrtc:             b.cfg.disable_webrtc
		navigation_filter:          b.cfg.navigation_filter
		min_engine_version:         b.cfg.min_engine_version
		engine_policy:              b.cfg.engine_policy
		permissions:                b.cfg.permissions
		permission_window:          if !is_default_label {
			label
		} else if b.cfg.permission_window != '' {
			b.cfg.permission_window
		} else {
			label
		}
		require_sandbox:            b.cfg.require_sandbox
		status_bar:                 b.cfg.status_bar
		url_schemes:                b.cfg.url_schemes.clone()
		data_dir:                   b.cfg.data_dir
		cache_dir:                  b.cfg.cache_dir
		allow_devtools_release:     b.cfg.allow_devtools_release
		csp_disabled:               b.cfg.csp_disabled
		strict_guards:              b.cfg.strict_guards
		bridge_main_frame_only:     b.cfg.bridge_main_frame_only
		allowed_schemes:            b.cfg.allowed_schemes.clone()
		icon_path:                  eff_icon_path
		icon_rgba:                  eff_icon_rgba
		icon_width:                 eff_icon_w
		icon_height:                eff_icon_h
		on_page_load:               b.cfg.on_page_load
		on_page_load_error:         b.cfg.on_page_load_error
		on_web_process_terminated:  b.cfg.on_web_process_terminated
		show_fallback_timeout_ms:   b.cfg.show_fallback_timeout_ms
		exit_on_dbus_close:         b.cfg.exit_on_dbus_close
		on_webview_ready:           b.cfg.on_webview_ready
		devtools_shortcut_enabled:  b.cfg.devtools_shortcut_enabled
		on_close_requested:         b.cfg.on_close_requested
		graceful_signal_quit:       b.cfg.graceful_signal_quit
		graceful_webdriver_quit:    b.cfg.graceful_webdriver_quit
		freeze_prototype:           b.cfg.freeze_prototype
		title_bar_style:            b.cfg.title_bar_style
		hidden_title:               b.cfg.hidden_title
		traffic_light_x:            b.cfg.traffic_light_x
		traffic_light_y:            b.cfg.traffic_light_y
		has_traffic_light_position: b.cfg.has_traffic_light_position
		background_color:           b.cfg.background_color
		content_protected:          b.cfg.content_protected
		shadow:                     b.cfg.shadow
		has_shadow:                 b.cfg.has_shadow
		skip_taskbar:               b.cfg.skip_taskbar
		visible_on_all_workspaces:  b.cfg.visible_on_all_workspaces
		effects:                    b.cfg.effects
		theme:                      b.cfg.theme
		on_focus_changed:           b.cfg.on_focus_changed
		on_scale_changed:           b.cfg.on_scale_changed
		on_theme_changed:           b.cfg.on_theme_changed
		on_window_destroyed:        b.cfg.on_window_destroyed
		zoom:                       b.cfg.zoom
		zoom_hotkeys_enabled:       b.cfg.zoom_hotkeys_enabled
		user_agent:                 b.cfg.user_agent
		initialization_scripts:     b.cfg.initialization_scripts.clone()
		incognito:                  b.cfg.incognito
		data_directory:             b.cfg.data_directory
		data_store_identifier:      b.cfg.data_store_identifier
		proxy_url:                  b.cfg.proxy_url
		on_download:                b.cfg.on_download
		on_download_event:          b.cfg.on_download_event
		on_new_window:              b.cfg.on_new_window
	}
	return wv_cfg
}

// build_webview_config constructs a validated `webview.Config` by merging
// `WebviewBackendConfig` with any loaded `ManifestConfig` window/remote policy.
pub fn (b &WebviewBackend) build_webview_config(title string, width int, height int) webview.Config {
	return b.build_webview_config_for(WindowCreateOptions{
		label:  b.cfg.window_name
		title:  title
		width:  width
		height: height
	}) or {
		eff_title, eff_width, eff_height := b.resolve_window_params(title, width, height)
		webview.Config{
			title:  eff_title
			width:  eff_width
			height: eff_height
			url:    b.cfg.url
			app_id: b.cfg.app_id
		}
	}
}

// create_window creates a `window.Window` state machine and a native
// `webview.WebView` using the backend's default `window_name` and config.
// For multi-window apps with per-window labels, URLs, options, parents, and
// capabilities, prefer `create_window_with`.
pub fn (mut b WebviewBackend) create_window(title string, width int, height int) !int {
	return b.create_window_with(WindowCreateOptions{
		label:  b.cfg.window_name
		title:  title
		width:  width
		height: height
	})
}

// create_window_with creates a new window with its own unique `label`, `url`,
// native window options, optional parent relationship, and label-scoped
// capabilities (`#260`, `#261`). Rejects duplicate labels.
pub fn (mut b WebviewBackend) create_window_with(opts WindowCreateOptions) !int {
	label := if opts.label.trim_space() != '' {
		opts.label.trim_space()
	} else if b.cfg.window_name.trim_space() != '' {
		b.cfg.window_name.trim_space()
	} else {
		'main'
	}
	if label == '' || label.contains('\0') {
		return error('vulpi.runtime: window label must be non-empty and NUL-free')
	}
	mut parent_id := opts.parent_id
	parent_lbl := opts.parent.trim_space()
	b.mu.lock()
	if label in b.label_to_id {
		b.mu.unlock()
		return error('vulpi.runtime: duplicate window label "${label}"')
	}
	if parent_id <= 0 && parent_lbl != '' {
		parent_id = b.label_to_id[parent_lbl] or {
			b.mu.unlock()
			return error('vulpi.runtime: unknown parent window label "${parent_lbl}"')
		}
	} else if parent_id > 0 && parent_id !in b.views {
		b.mu.unlock()
		return error('vulpi.runtime: unknown parent window id ${parent_id}')
	}
	b.mu.unlock()

	raw_base_cfg := b.build_webview_config_for(WindowCreateOptions{
		...opts
		label:     label
		parent_id: parent_id
	})!
	base_cfg := b.apply_saved_window_state_to_config(label, raw_base_cfg)
	mut win := window.new_window(window.WindowConfig{
		label:            label
		url:              base_cfg.url
		title:            base_cfg.title
		width:            base_cfg.width
		height:           base_cfg.height
		min_width:        base_cfg.min_width
		min_height:       base_cfg.min_height
		max_width:        base_cfg.max_width
		max_height:       base_cfg.max_height
		x:                base_cfg.x
		y:                base_cfg.y
		has_position:     base_cfg.has_position
		center:           base_cfg.center
		resizable:        base_cfg.resizable
		decorations:      base_cfg.decorations
		frameless:        !base_cfg.decorations
		transparent:      base_cfg.transparent
		always_on_top:    base_cfg.always_on_top
		always_on_bottom: base_cfg.always_on_bottom
		maximized:        base_cfg.maximized
		fullscreen:       base_cfg.fullscreen
		focused:          base_cfg.focused
		closable:         base_cfg.closable
		minimizable:      base_cfg.minimizable
		maximizable:      base_cfg.maximizable
		custom_titlebar:  base_cfg.custom_titlebar
		parent_id:        parent_id
	})!
	if base_cfg.visible {
		win.show()!
	}

	win_perms := opts.perms or { b.permissions_for_label(label) }

	b.mu.lock()
	if label in b.label_to_id {
		b.mu.unlock()
		return error('vulpi.runtime: duplicate window label "${label}"')
	}
	id := b.next_id
	b.next_id++
	b.mu.unlock()

	// `b` is a `mut` receiver: `mut b_ref := b` would capture a copy of the
	// backend in the closures below (view ids, page loads, dropped paths,
	// notifications, and mobile lifecycle state would be recorded on the copy).
	mut b_ref := &b
	user_page_load := b.cfg.on_page_load
	user_ready := b.cfg.on_webview_ready
	user_destroyed := b.cfg.on_window_destroyed
	wv_cfg := webview.Config{
		...base_cfg
		on_webview_ready:    fn [mut b_ref, id, user_ready, label] (native_id int, native_ptr voidptr) {
			if native_id > 0 {
				b_ref.mu.lock()
				b_ref.view_ids[id] = u64(native_id)
				b_ref.mu.unlock()
				mut preg := webview.default_protocol_registry()
				preg.register_webview_name(u64(native_id), label)
			}
			if cb := user_ready {
				cb(id, native_ptr)
			}
		}
		on_page_load:        fn [mut b_ref, id, user_page_load] (_win_id int, ev webview.PageLoadEvent) {
			b_ref.handle_page_load_event(id, ev, user_page_load)
		}
		on_close_requested:  fn [mut b_ref, id, label] (_win_id int) bool {
			return b_ref.handle_window_close_requested(id, label)
		}
		on_window_destroyed: fn [mut b_ref, id, label, user_destroyed] (_win_id int) {
			b_ref.cleanup_wave5_window_state(id)
			b_ref.broadcast_window_destroyed(id, label)
			if cb := user_destroyed {
				cb(id)
			}
		}
		on_download:         fn [mut b_ref, id] (req webview.DownloadRequest) webview.DownloadDecision {
			return b_ref.handle_download_request(id, req)
		}
		on_download_event:   fn [mut b_ref, id] (ev webview.DownloadEvent) {
			b_ref.handle_download_event(id, ev)
		}
		on_new_window:       fn [mut b_ref, id, label] (req webview.NewWindowRequest) webview.NewWindowDecision {
			return b_ref.handle_new_window_request(id, label, req)
		}
	}
	mut view := webview.create(wv_cfg)!
	origin := b.effective_origin_for(wv_cfg.url, opts.origin)
	webview.attach_view_bridge(mut view, mut b.router, win_perms, label, origin)!
	webview.set_file_drop_handler(mut view, fn [mut b_ref, label] (ev webview.FileDropEvent) {
		if ev.kind == .drop && ev.paths.len > 0 {
			b_ref.record_dropped_paths(label, ev.paths)
		}
	}) or {}
	$if linux {
		if b.queue != unsafe { nil } {
			if mut view is webview.LinuxWebView {
				view.attach_async_queue(mut b.queue)
			}
		}
	} $else $if darwin {
		if b.queue != unsafe { nil } {
			if mut view is webview.DarwinWebView {
				view.attach_async_queue(mut b.queue)
			}
		}
	} $else $if windows {
		if b.queue != unsafe { nil } {
			if mut view is webview.WindowsWebView {
				view.attach_async_queue(mut b.queue)
			}
		}
	} $else $if android {
		if b.queue != unsafe { nil } {
			if mut view is webview.AndroidWebView {
				view.attach_async_queue(mut b.queue)
			}
		}
		webview.set_mobile_lifecycle_handler(b.mobile_lifecycle_handler())
	} $else $if ios {
		if b.queue != unsafe { nil } {
			if mut view is webview.IosWebView {
				view.attach_async_queue(mut b.queue)
			}
		}
		webview.set_mobile_lifecycle_handler(b.mobile_lifecycle_handler())
	}
	b.mu.lock()
	b.views[id] = view
	b.windows[id] = win
	b.labels[id] = label
	b.label_to_id[label] = id
	b.window_urls[id] = wv_cfg.url
	b.window_origins[id] = origin
	b.window_perms[id] = win_perms
	if parent_id > 0 {
		b.parent_ids[id] = parent_id
		mut kids := b.child_ids[parent_id] or { []int{} }
		kids << id
		b.child_ids[parent_id] = kids
	}
	b.page_generations[id] = 1
	b.min_widths[id] = wv_cfg.min_width
	b.min_heights[id] = wv_cfg.min_height
	b.max_widths[id] = wv_cfg.max_width
	b.max_heights[id] = wv_cfg.max_height
	is_primary := b.views.len == 1
	if is_primary {
		b.notification_focus_window_id = id
	}
	already_wired := b.notification_wired
	if !already_wired {
		b.notification_wired = true
	}
	b.mu.unlock()
	if is_primary {
		win_handle := webview.native_window_handle(view)
		if win_handle != unsafe { nil } {
			webview.set_notification_focus_window(win_handle)
		}
	}
	if !already_wired {
		webview.on_notification_activated(fn [mut b_ref] (ev webview.NotificationActivatedEvent) {
			b_ref.dispatch_notification_activated(ev)
		})
		webview.on_notification_closed(fn [mut b_ref] (ev webview.NotificationClosedEvent) {
			b_ref.dispatch_notification_closed(ev)
		})
		webview.on_notification_state(fn [mut b_ref] (ev webview.NotificationStateEvent) {
			b_ref.dispatch_notification_state(ev)
		})
	}
	return id
}

// window_id_by_label returns the open window id registered for `label`, or `none`.
pub fn (mut b WebviewBackend) window_id_by_label(label string) ?int {
	target := label.trim_space()
	if target == '' {
		return none
	}
	b.mu.lock()
	defer { b.mu.unlock() }
	if id := b.label_to_id[target] {
		return id
	}
	return none
}

// window_label returns the unique label of open window `window_id`, or `none`.
pub fn (mut b WebviewBackend) window_label(window_id int) ?string {
	b.mu.lock()
	defer { b.mu.unlock() }
	if lbl := b.labels[window_id] {
		return lbl
	}
	return none
}

// window_url returns the configured initial URL/route of open window `window_id`.
pub fn (mut b WebviewBackend) window_url(window_id int) ?string {
	b.mu.lock()
	defer { b.mu.unlock() }
	if u := b.window_urls[window_id] {
		return u
	}
	return none
}

// window_permissions returns the resolved capability PermissionSet for `window_id`.
pub fn (mut b WebviewBackend) window_permissions(window_id int) ?capabilities.PermissionSet {
	b.mu.lock()
	defer { b.mu.unlock() }
	if p := b.window_perms[window_id] {
		return p
	}
	return none
}

// window_parent_id returns the parent window id for `window_id`, or `0` for top-level windows.
pub fn (mut b WebviewBackend) window_parent_id(window_id int) int {
	b.mu.lock()
	defer { b.mu.unlock() }
	return b.parent_ids[window_id] or { 0 }
}

// window_children returns the currently open child window ids owned by `window_id`.
pub fn (mut b WebviewBackend) window_children(window_id int) []int {
	b.mu.lock()
	defer { b.mu.unlock() }
	return (b.child_ids[window_id] or { []int{} }).clone()
}

// list_windows returns metadata for all currently open windows ordered by window_id.
pub fn (mut b WebviewBackend) list_windows() []WindowInfo {
	b.mu.lock()
	defer { b.mu.unlock() }
	mut ids := b.windows.keys()
	ids.sort()
	mut out := []WindowInfo{cap: ids.len}
	for id in ids {
		win := b.windows[id] or { continue }
		lbl := b.labels[id] or { b.cfg.window_name }
		pid := b.parent_ids[id] or { 0 }
		plbl := if pid > 0 { b.labels[pid] or { '' } } else { '' }
		out << WindowInfo{
			window_id:    id
			label:        lbl
			title:        win.config.title
			url:          b.window_urls[id] or { '' }
			visible:      win.is_visible()
			parent_id:    pid
			parent_label: plbl
		}
	}
	return out
}

// window_by_label returns the `WindowInfo` for the open window with `label`, or `none`.
pub fn (mut b WebviewBackend) window_by_label(label string) ?WindowInfo {
	id := b.window_id_by_label(label) or { return none }
	b.mu.lock()
	defer { b.mu.unlock() }
	win := b.windows[id] or { return none }
	pid := b.parent_ids[id] or { 0 }
	plbl := if pid > 0 { b.labels[pid] or { '' } } else { '' }
	return WindowInfo{
		window_id:    id
		label:        b.labels[id] or { label }
		title:        win.config.title
		url:          b.window_urls[id] or { '' }
		visible:      win.is_visible()
		parent_id:    pid
		parent_label: plbl
	}
}

// validate_page_window_create verifies that `caller_window` is permitted by
// the loaded manifest's `window_create` / `window.create` policy to create a
// window with `label` and `url`. Fails closed when no manifest policy allows it.
pub fn (b &WebviewBackend) validate_page_window_create(caller_window string, label string, url string) ! {
	if !b.has_manifest {
		return error('vulpi.runtime: window.create denied (no manifest window_create policy loaded)')
	}
	policy := b.manifest_cfg.window_create_policy_for(caller_window)
	if !policy.is_label_allowed(label) {
		return error('vulpi.runtime: window.create denied for label "${label}" from window "${caller_window}"')
	}
	mut eff_url := url.trim_space()
	if eff_url == '' {
		for wm in b.manifest_cfg.windows {
			if wm.id == label && wm.url.trim_space() != '' {
				eff_url = wm.url.trim_space()
				break
			}
		}
	}
	if eff_url == '' {
		eff_url = b.cfg.url.trim_space()
	}
	if !policy.is_url_allowed(eff_url) {
		return error('vulpi.runtime: window.create denied for url "${eff_url}" from window "${caller_window}"')
	}
}

// emit_to_label pushes a native-to-JS event directly to the window with `label`.
pub fn (mut b WebviewBackend) emit_to_label(label string, event string, payload_json string) ! {
	id := b.window_id_by_label(label) or {
		return error('vulpi.runtime: unknown window label "${label}"')
	}
	b.emit_event(id, event, payload_json)!
}

// emit_to_label_sync pushes a native-to-JS event to the window with `label` and
// waits for main-thread delivery.
pub fn (mut b WebviewBackend) emit_to_label_sync(label string, event string, payload_json string) ! {
	id := b.window_id_by_label(label) or {
		return error('vulpi.runtime: unknown window label "${label}"')
	}
	b.emit_event_sync(id, event, payload_json)!
}

// dispatch_notification_activated focuses the window (unless the native handler
// already focused or activated it, e.g. via Wayland xdg-activation) before
// invoking the registered activation callback and emitting the event (`DESK-2`).
pub fn (mut b WebviewBackend) dispatch_notification_activated(ev webview.NotificationActivatedEvent) {
	if !ev.already_focused {
		b.focus_window(0) or {}
	}
	b.mu.lock()
	act_cb := b.cfg.on_notification_activated
	b.mu.unlock()
	if cb := act_cb {
		cb(ev)
	}
	b.emit_event(0, webview.notification_activated_event, json2.encode(ev)) or {}
}

// dispatch_notification_closed invokes the registered notification close
// callback and emits the closed event (`DESK-2`).
pub fn (mut b WebviewBackend) dispatch_notification_closed(ev webview.NotificationClosedEvent) {
	b.mu.lock()
	close_cb := b.cfg.on_notification_closed
	b.mu.unlock()
	if cb := close_cb {
		cb(ev)
	}
	b.emit_event(0, webview.notification_closed_event, json2.encode(ev)) or {}
}

// dispatch_notification_state invokes the registered notification state callback
// and emits the final delivery state (`submitted` or `failed`) to the page (#234).
pub fn (mut b WebviewBackend) dispatch_notification_state(ev webview.NotificationStateEvent) {
	b.mu.lock()
	state_cb := b.cfg.on_notification_state
	b.mu.unlock()
	if cb := state_cb {
		cb(ev)
	}
	b.emit_event(0, webview.notification_state_event, json2.encode(ev)) or {}
}

// destroy_window closes both the `window.Window` state and native `WebView`,
// closing any attached child windows first.
pub fn (mut b WebviewBackend) destroy_window(id int) ! {
	b.mu.lock()
	if id !in b.views {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${id}')
	}
	children := (b.child_ids[id] or { []int{} }).clone()
	b.mu.unlock()
	for child_id in children {
		b.destroy_window(child_id) or {}
	}
	if b.cfg.window_state {
		b.save_window_state(id, '') or {}
	}
	b.cleanup_wave4_window_state(id)

	b.mu.lock()
	mut view := b.views[id] or {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${id}')
	}
	mut win := b.windows[id] or { window.Window{} }
	native_id := b.view_ids[id] or { u64(0) }
	label := b.labels[id] or { '' }
	pid := b.parent_ids[id] or { 0 }
	b.views.delete(id)
	b.view_ids.delete(id)
	b.windows.delete(id)
	b.labels.delete(id)
	if label != '' && b.label_to_id[label] == id {
		b.label_to_id.delete(label)
	}
	b.window_urls.delete(id)
	b.window_origins.delete(id)
	b.window_perms.delete(id)
	b.parent_ids.delete(id)
	b.child_ids.delete(id)
	if pid > 0 {
		if mut siblings := b.child_ids[pid] {
			mut remaining := []int{cap: siblings.len}
			for s in siblings {
				if s != id {
					remaining << s
				}
			}
			if remaining.len == 0 {
				b.child_ids.delete(pid)
			} else {
				b.child_ids[pid] = remaining
			}
		}
	}
	b.min_widths.delete(id)
	b.min_heights.delete(id)
	b.max_widths.delete(id)
	b.max_heights.delete(id)
	b.page_generations.delete(id)
	b.purge_window_channels_locked(id)
	no_more := b.views.len == 0
	clear_notif_focus := id == b.notification_focus_window_id || no_more
	if clear_notif_focus {
		b.notification_focus_window_id = 0
	}
	b.mu.unlock()
	if native_id != 0 {
		mut preg := webview.default_protocol_registry()
		preg.register_webview_ipc_bin_invoke_async_handler(native_id, unsafe { nil })
		preg.register_webview_ipc_bin_invoke_handler(native_id, unsafe { nil })
		preg.unregister_webview_name(native_id)
	}
	if clear_notif_focus {
		webview.set_notification_focus_window(unsafe { nil })
	}
	b.broadcast_window_destroyed(id, label)
	if no_more {
		b.cleanup_wave4_shutdown()
	}
	if !win.is_closed() {
		win.close() or {}
	}
	if webview.is_main_thread() {
		webview.close_view(mut view)!
	} else {
		mut box := &ViewCloseBox{
			view: view
		}
		run_on_main_thread(fn [mut box] () ! {
			webview.close_view(mut box.view)!
		})!
	}
	if no_more {
		b.run_cleanup_hooks()
		b.mu.lock()
		mut q := unsafe { b.queue }
		b.queue = unsafe { nil }
		b.mu.unlock()
		if q != unsafe { nil } {
			q.close()
		}
	}
}

@[heap]
struct EmitDispatchData {
mut:
	backend   &WebviewBackend = unsafe { nil }
	window_id int
	view      webview.WebView
	event     string
	payload   string
	raw       bool
	wait      bool
	done_ch   chan string
}

fn run_dispatched_emit(ptr voidptr) {
	if ptr == unsafe { nil } {
		return
	}
	mut d := &EmitDispatchData(ptr)
	backend := d.backend
	window_id := d.window_id
	view := d.view
	event := d.event
	payload := d.payload
	raw := d.raw
	wait := d.wait
	done_ch := d.done_ch
	// Clear references immediately so payload strings cannot remain pinned.
	d.backend = unsafe { nil }
	d.event = ''
	d.payload = ''
	mut err_msg := ''
	if raw {
		webview.emit_event_raw(view, event, payload) or { err_msg = err.msg() }
	} else {
		webview.emit_event(view, event, payload) or { err_msg = err.msg() }
	}
	if wait {
		done_ch <- err_msg
		return
	}
	if err_msg != '' && backend != unsafe { nil } {
		mut b := unsafe { backend }
		b.mu.lock()
		cb := b.cfg.on_emit_error
		b.mu.unlock()
		if on_err := cb {
			on_err(window_id, event, err_msg)
		}
	}
}

// set_on_emit_error registers a callback notified when an off-thread
// `emit_event` or `emit_event_raw` call fails on the main thread.
pub fn (mut b WebviewBackend) set_on_emit_error(cb fn (window_id int, event string, err_msg string)) {
	b.mu.lock()
	defer { b.mu.unlock() }
	b.cfg = WebviewBackendConfig{
		...b.cfg
		on_emit_error: cb
	}
}

// emit_event pushes a native-to-JS event to `window_id` (`0` = primary window)
// via `window.__vulpi__.emit`, marshaling through `webview.dispatch_main_with_data`
// if called from a worker thread without allocating a capturing closure.
pub fn (mut b WebviewBackend) emit_event(window_id int, event string, payload_json string) ! {
	resolved_id, view := b.get_view(window_id)!
	if webview.is_main_thread() {
		webview.emit_event(view, event, payload_json)!
		return
	}
	data := &EmitDispatchData{
		backend:   b
		window_id: resolved_id
		view:      view
		event:     event
		payload:   payload_json
		raw:       false
	}
	webview.dispatch_main_with_data(run_dispatched_emit, voidptr(data))!
}

// emit_event_sync pushes a native-to-JS event to `window_id` (`0` = primary window)
// and waits for the main-thread delivery result when called from a worker thread.
pub fn (mut b WebviewBackend) emit_event_sync(window_id int, event string, payload_json string) ! {
	resolved_id, view := b.get_view(window_id)!
	if webview.is_main_thread() {
		webview.emit_event(view, event, payload_json)!
		return
	}
	ch := chan string{cap: 1}
	data := &EmitDispatchData{
		backend:   b
		window_id: resolved_id
		view:      view
		event:     event
		payload:   payload_json
		raw:       false
		wait:      true
		done_ch:   ch
	}
	webview.dispatch_main_with_data(run_dispatched_emit, voidptr(data))!
	err_msg := <-ch
	if err_msg != '' {
		return error(err_msg)
	}
}

fn (mut b WebviewBackend) emit_event_raw(window_id int, event string, raw_json string) ! {
	resolved_id, view := b.get_view(window_id)!
	if webview.is_main_thread() {
		webview.emit_event_raw(view, event, raw_json)!
		return
	}
	data := &EmitDispatchData{
		backend:   b
		window_id: resolved_id
		view:      view
		event:     event
		payload:   raw_json
		raw:       true
	}
	webview.dispatch_main_with_data(run_dispatched_emit, voidptr(data))!
}

// emit_all pushes a native-to-JS event to every currently open window.
pub fn (mut b WebviewBackend) emit_all(event string, payload_json string) ! {
	b.mu.lock()
	ids := b.views.keys()
	b.mu.unlock()
	for id in ids {
		b.emit_event(id, event, payload_json)!
	}
}

// Keep the field order of the sorted JSON map used on the wire. Unlike
// ipc.ChannelFrame, the JS event carries a structured payload.
struct ChannelEventFrame {
	channel_id string
	event      string
	kind       ipc.ChannelEventKind
	payload    json2.Any
	seq        i64
}

// format_channel_frame_json builds a structured JSON `ChannelFrame` object
// (`{ channel_id, event, kind, seq, payload }`) whose `payload` preserves
// structured JSON values directly (objects/arrays/booleans/numbers/null)
// instead of double-encoding JSON into a nested string.
pub fn format_channel_frame_json(channel_id string, kind ipc.ChannelEventKind, seq u64, payload_json string) string {
	return encode_channel_event(channel_id, ipc.channel_event_name(channel_id, kind), kind, seq,
		payload_json)
}

// encode_channel_event constructs the structured JSON `ChannelFrame` wire
// payload (`{ channel_id, event, kind, payload, seq }`) without a redundant
// `json2.decode` + `json2.encode` roundtrip on normal payloads (#218).
// Valid JSON payloads are validated with the allocation-free
// `webview.is_valid_json_syntax` check and spliced directly; non-JSON strings
// are safely JSON-encoded as strings so invalid JSON can never be injected.
// Pre-wrapped frames (`{"channel_id":...,"kind":...,"payload":...}`) keep
// their existing merge/unwrap behavior.
fn encode_channel_event(channel_id string, event_name string, kind ipc.ChannelEventKind, seq u64, payload_json string) string {
	trimmed := payload_json.trim_space()
	if trimmed.starts_with('{') && trimmed.contains('"channel_id"') && trimmed.contains('"kind"')
		&& (trimmed.contains('"payload"') || trimmed.contains('"data"')
			|| trimmed.contains('"error"')) {
		if decoded := json2.decode_standard[json2.Any](trimmed) {
			if decoded is map[string]json2.Any {
				mut frame_map := decoded.as_map().clone()
				if 'channel_id' in frame_map && 'kind' in frame_map
					&& ('payload' in frame_map || 'data' in frame_map || 'error' in frame_map) {
					if 'event' !in frame_map
						|| frame_map['event'] or { json2.Any('') }.str() == '' {
						frame_map['event'] = json2.Any(event_name)
					}
					if p := frame_map['payload'] {
						if p is string {
							nested := p.trim_space()
							if nested.starts_with('{') || nested.starts_with('[') {
								if inner := json2.decode_standard[json2.Any](nested) {
									frame_map['payload'] = inner
								}
							}
						}
					}
					return json2.encode(frame_map)
				}
			}
		}
	}
	kind_str := match kind {
		.data { 'data' }
		.end { 'end' }
		.error { 'error' }
		.ack { 'ack' }
	}
	payload_expr := if trimmed == '' {
		'null'
	} else if webview.is_valid_json_syntax(trimmed) {
		trimmed
	} else {
		webview.json_string_literal(payload_json)
	}
	cid_lit := webview.json_string_literal(channel_id)
	ev_lit := webview.json_string_literal(event_name)
	return '{"channel_id":${cid_lit},"event":${ev_lit},"kind":"${kind_str}","payload":${payload_expr},"seq":${seq}}'
}

fn (mut b WebviewBackend) record_stale_channel_locked(cid string) {
	if cid == '' || cid in b.stale_channels {
		return
	}
	for b.stale_channel_order.len >= max_stale_channels {
		evicted := b.stale_channel_order[0]
		b.stale_channel_order.delete(0)
		b.stale_channels.delete(evicted)
	}
	b.stale_channels[cid] = true
	b.stale_channel_order << cid
}

fn (mut b WebviewBackend) purge_window_channels_locked(window_id int) {
	mut to_delete := []string{}
	for cid, wid in b.channel_windows {
		if wid == window_id {
			to_delete << cid
		}
	}
	for cid in to_delete {
		b.channel_windows.delete(cid)
		b.channel_seqs.delete(cid)
		b.channel_generations.delete(cid)
		b.channel_runs.delete(cid)
		b.channel_policies.delete(cid)
		b.channel_timeouts.delete(cid)
		b.router.cancel_channel(cid)
		b.record_stale_channel_locked(cid)
	}
}

fn (mut b WebviewBackend) handle_page_load_event(window_id int, ev webview.PageLoadEvent, user_cb ?fn (window_id int, ev webview.PageLoadEvent)) {
	mut gen := u64(0)
	mut min_open_gen := u64(0)
	mut should_purge_binaries := false
	b.mu.lock()
	ttl_ms := if b.cfg.ipc_bin_ttl_ms > 0 {
		b.cfg.ipc_bin_ttl_ms
	} else {
		default_ipc_bin_ttl_ms
	}
	if window_id in b.views {
		cur := b.page_generations[window_id] or { u64(1) }
		if ev.phase == .committed {
			gen = if ev.generation > cur { ev.generation } else { cur + 1 }
			b.page_generations[window_id] = gen
			b.purge_window_channels_locked(window_id)
			should_purge_binaries = true
		} else if ev.phase == .started {
			gen = if ev.generation > cur { ev.generation } else { cur }
			b.page_generations[window_id] = gen
			b.purge_window_channels_locked(window_id)
			should_purge_binaries = true
		} else {
			gen = if ev.generation > cur { ev.generation } else { cur }
			b.page_generations[window_id] = gen
		}
		for _, g in b.page_generations {
			if g > 0 && (min_open_gen == 0 || g < min_open_gen) {
				min_open_gen = g
			}
		}
	} else {
		gen = ev.generation
	}
	b.mu.unlock()
	if should_purge_binaries {
		if min_open_gen > 1 {
			b.binary_store.purge_before_generation(min_open_gen)
		}
		b.binary_store.purge_expired(ttl_ms)
	}
	if cb := user_cb {
		cb(window_id, webview.PageLoadEvent{
			url:        ev.url
			phase:      ev.phase
			generation: gen
		})
	}
}

// page_generation returns the current monotonic main-frame page generation
// for `window_id` (`0` = primary window).
pub fn (b &WebviewBackend) page_generation(window_id int) !u64 {
	mut mb := unsafe { b }
	id, view := mb.get_view(window_id)!
	mb.mu.lock()
	mut gen := mb.page_generations[id] or { u64(1) }
	mb.mu.unlock()
	view_gen := webview.view_page_generation(view)
	if view_gen > gen {
		gen = view_gen
	}
	return gen
}

// begin_channel_run starts a tracked streaming run for `channel_id`, returning a
// unique internal run instance token (`IPC-8`).
pub fn (mut b WebviewBackend) begin_channel_run(window_id int, channel_id string) !u64 {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: begin_channel_run requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
	tok := b.router.begin_stream(channel_id)!
	b.mu.lock()
	cur_gen := b.page_generations[target_id] or { u64(1) }
	b.channel_windows[channel_id] = target_id
	b.channel_generations[channel_id] = cur_gen
	b.channel_seqs.delete(channel_id)
	b.channel_runs[channel_id] = ChannelRun{
		run_token:  tok
		window_id:  target_id
		generation: cur_gen
		terminated: false
	}
	b.mu.unlock()
	return tok
}

// emit_channel_run_data emits one data chunk iff `run_token` matches the active run (`IPC-8`).
pub fn (mut b WebviewBackend) emit_channel_run_data(window_id int, channel_id string, run_token u64, payload_json string) ! {
	if channel_id.trim_space() == '' || run_token == 0 {
		return error('vulpi.runtime: emit_channel_run_data requires non-empty channel_id and run_token')
	}
	b.mu.lock()
	run := b.channel_runs[channel_id] or {
		b.mu.unlock()
		return error('vulpi.runtime: channel "${channel_id}" has no active run')
	}
	if run.terminated || run.run_token != run_token {
		b.mu.unlock()
		return error('vulpi.runtime: stale or terminated channel run for "${channel_id}"')
	}
	expected_gen := run.generation
	b.mu.unlock()
	b.emit_channel_with_generation(window_id, expected_gen, channel_id, .data, payload_json)!
}

// emit_channel_run_end atomically claims and emits the single terminal `.end` frame (`IPC-8`).
pub fn (mut b WebviewBackend) emit_channel_run_end(window_id int, channel_id string, run_token u64, payload_json string) ! {
	b.finish_channel_run(window_id, channel_id, run_token, .end, .end, payload_json)!
}

// emit_channel_run_error atomically claims and emits the single terminal `.error` frame (`IPC-8`).
pub fn (mut b WebviewBackend) emit_channel_run_error(window_id int, channel_id string, run_token u64, payload_json string) ! {
	b.finish_channel_run(window_id, channel_id, run_token, .error, .error, payload_json)!
}

fn (mut b WebviewBackend) finish_channel_run(window_id int, channel_id string, run_token u64, event_kind ipc.ChannelEventKind, term_kind ipc.StreamTerminalKind, payload_json string) ! {
	if channel_id.trim_space() == '' || run_token == 0 {
		return error('vulpi.runtime: finish_channel_run requires non-empty channel_id and run_token')
	}
	b.mu.lock()
	mut run := b.channel_runs[channel_id] or {
		b.mu.unlock()
		return error('vulpi.runtime: channel "${channel_id}" has no active run')
	}
	if run.terminated || run.run_token != run_token {
		b.mu.unlock()
		return error('vulpi.runtime: terminal frame already emitted or superseded for "${channel_id}"')
	}
	if !b.router.finish_stream(channel_id, run_token, term_kind) {
		b.mu.unlock()
		return error('vulpi.runtime: terminal frame already claimed for "${channel_id}"')
	}
	run.terminated = true
	b.channel_runs[channel_id] = run
	expected_gen := run.generation
	b.mu.unlock()
	b.emit_channel_with_generation(window_id, expected_gen, channel_id, event_kind,
		payload_json)!
}

// cancel_channel cancels an active channel stream, guaranteeing at most one
// terminal frame and returning true whenever an active stream was cancelled (`IPC-8`).
pub fn (mut b WebviewBackend) cancel_channel(channel_id string) bool {
	if channel_id.trim_space() == '' {
		return false
	}
	b.mu.lock()
	mut win_id := 0
	mut tok := u64(0)
	mut had_active := false
	if mut run := b.channel_runs[channel_id] {
		if !run.terminated {
			run.terminated = true
			b.channel_runs[channel_id] = run
			win_id = run.window_id
			tok = run.run_token
			had_active = true
		}
	} else if wid := b.channel_windows[channel_id] {
		win_id = wid
		had_active = true
	}
	b.mu.unlock()
	if !had_active {
		return false
	}
	if tok != 0 {
		_ = b.router.finish_stream(channel_id, tok, .cancelled)
	}
	b.router.cancel_channel(channel_id)
	if win_id > 0 {
		b.emit_channel(win_id, channel_id, .end, '{"cancelled":true}') or {}
	} else {
		b.close_channel(channel_id)
	}
	return true
}

// close_channel forgets tracked sequence and generation metadata for `channel_id`.
pub fn (mut b WebviewBackend) close_channel(channel_id string) {
	b.mu.lock()
	b.channel_seqs.delete(channel_id)
	b.channel_windows.delete(channel_id)
	b.channel_generations.delete(channel_id)
	b.channel_runs.delete(channel_id)
	b.channel_policies.delete(channel_id)
	b.channel_timeouts.delete(channel_id)
	b.mu.unlock()
	_ = b.router.close_channel(channel_id) or { ipc.ChannelFrame{} }
}

// open_channel opens a credit-controlled `ipc.Channel` bound to `window_id`
// (`0` = primary window) using the backend's configured backpressure policy.
pub fn (mut b WebviewBackend) open_channel(window_id int, channel_id string, window_size int) !&ipc.Channel {
	return b.open_channel_with_policy(window_id, channel_id, window_size, b.cfg.channel_backpressure_policy,
		b.cfg.channel_backpressure_timeout_ms)
}

// open_channel_with_policy opens a credit-controlled `ipc.Channel` bound to
// `window_id` with explicit backpressure `policy` and `timeout_ms`.
pub fn (mut b WebviewBackend) open_channel_with_policy(window_id int, channel_id string, window_size int, policy ipc.BackpressurePolicy, timeout_ms i64) !&ipc.Channel {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: open_channel requires a non-empty channel_id')
	}
	mut owner_label := b.cfg.window_name
	mut target_id := 0
	if id := b.resolve_window_id(window_id) {
		target_id = id
		b.mu.lock()
		if lbl := b.labels[id] {
			if lbl != '' {
				owner_label = lbl
			}
		}
		b.mu.unlock()
	}
	ch := b.router.open_channel_for_window(channel_id, window_size, owner_label)!
	b.mu.lock()
	if target_id > 0 {
		b.channel_windows[channel_id] = target_id
		b.channel_generations[channel_id] = b.page_generations[target_id] or { u64(1) }
	}
	b.channel_policies[channel_id] = policy
	b.channel_timeouts[channel_id] = timeout_ms
	b.mu.unlock()
	return ch
}

// set_channel_backpressure_policy configures the per-channel backpressure
// policy and wait timeout (`timeout_ms <= 0` uses default wait timeout).
pub fn (mut b WebviewBackend) set_channel_backpressure_policy(channel_id string, policy ipc.BackpressurePolicy, timeout_ms i64) {
	if channel_id.trim_space() == '' {
		return
	}
	b.mu.lock()
	b.channel_policies[channel_id] = policy
	b.channel_timeouts[channel_id] = timeout_ms
	b.mu.unlock()
}

// ack_channel replenishes backpressure credits for `channel_id`, enforcing that
// `caller_window` owns the channel when ownership is recorded.
pub fn (mut b WebviewBackend) ack_channel(caller_window string, channel_id string, credits int) !ipc.ChannelFrame {
	return b.router.ack_channel_for_window(channel_id, credits, caller_window)
}

struct BuiltinChannelAckInput {
	channel_id string
	id         string
	credits    int
	window     string
}

struct BuiltinChannelAckResult {
	ok                bool
	channel_id        string
	credits           int
	available_credits int
	seq               u64
}

fn (mut b WebviewBackend) handle_builtin_channel_ack(msg ipc.Message) !string {
	inp := json2.decode[BuiltinChannelAckInput](msg.payload) or {
		return error('vulpi.runtime: invalid ipc.channel_ack JSON: ${err.msg()}')
	}
	ch_id := if inp.channel_id.trim_space() != '' {
		inp.channel_id.trim_space()
	} else {
		inp.id.trim_space()
	}
	if ch_id == '' {
		return error('vulpi.runtime: ipc.channel_ack requires channel_id')
	}
	if inp.credits <= 0 {
		return error('vulpi.runtime: ipc.channel_ack credits must be positive')
	}
	msg_win := msg.window.trim_space()
	req_win := inp.window.trim_space()
	if msg_win != '' && req_win != '' && msg_win != req_win {
		return error('vulpi.runtime: ipc.channel_ack window "${req_win}" does not match caller window "${msg_win}"')
	}
	caller := if msg_win != '' { msg_win } else { req_win }
	// Enforce ownership against `channel_windows` if the channel was associated with a window.
	b.mu.lock()
	wid := b.channel_windows[ch_id] or { 0 }
	owner_lbl := if wid > 0 { b.labels[wid] or { '' } } else { '' }
	b.mu.unlock()
	if owner_lbl != '' && caller != '' && owner_lbl != caller {
		return error('vulpi.runtime: channel "${ch_id}" is owned by window "${owner_lbl}", ack from "${caller}" denied')
	}
	frame := b.router.ack_channel_for_window(ch_id, inp.credits, caller)!
	ch := b.router.get_channel(ch_id)!
	return json2.encode(BuiltinChannelAckResult{
		ok:                true
		channel_id:        ch_id
		credits:           inp.credits
		available_credits: ch.available_credits()
		seq:               frame.seq
	})
}

// acquire_channel_credit enforces `ipc.Channel` credit backpressure whenever
// `channel_id` is registered on `b.router` (#216). Returns `false` when a
// `.data` frame is dropped under `.drop`, `true` when emission should proceed,
// or an error on `.fail`, `.wait` timeout, or closed/cancelled channel.
fn (mut b WebviewBackend) acquire_channel_credit(target_id int, channel_id string, kind ipc.ChannelEventKind) !bool {
	mut ch := b.router.get_channel(channel_id) or { return true }
	b.mu.lock()
	owner_lbl := b.labels[target_id] or { b.cfg.window_name }
	policy := b.channel_policies[channel_id] or { b.cfg.channel_backpressure_policy }
	timeout_ms := b.channel_timeouts[channel_id] or { b.cfg.channel_backpressure_timeout_ms }
	b.mu.unlock()
	if owner_lbl != '' {
		ch.set_owner_window(owner_lbl)
	}
	match kind {
		.data {
			return ch.consume_credit(policy, timeout_ms)!
		}
		.end {
			_ = b.router.close_channel(channel_id) or { ipc.ChannelFrame{} }
			b.mu.lock()
			b.channel_policies.delete(channel_id)
			b.channel_timeouts.delete(channel_id)
			b.mu.unlock()
			return true
		}
		.error {
			_ = b.router.fail_channel(channel_id, 'channel error') or { ipc.ChannelFrame{} }
			b.mu.lock()
			b.channel_policies.delete(channel_id)
			b.channel_timeouts.delete(channel_id)
			b.mu.unlock()
			return true
		}
		.ack {
			return true
		}
	}
}

fn (mut b WebviewBackend) next_channel_seq(target_id int, channel_id string, kind ipc.ChannelEventKind, expected_gen u64) !u64 {
	b.mu.lock()
	defer { b.mu.unlock() }
	cur_gen := b.page_generations[target_id] or { u64(1) }
	if channel_id in b.stale_channels {
		b.channel_seqs.delete(channel_id)
		b.channel_windows.delete(channel_id)
		b.channel_generations.delete(channel_id)
		return error('vulpi.runtime: err_stale_page: channel "${channel_id}" belongs to a closed or navigated page')
	}
	if expected_gen != 0 && cur_gen != expected_gen {
		b.channel_seqs.delete(channel_id)
		b.channel_windows.delete(channel_id)
		b.channel_generations.delete(channel_id)
		return error('vulpi.runtime: err_stale_page: channel "${channel_id}" generation ${expected_gen} != ${cur_gen}')
	}
	if prev_gen := b.channel_generations[channel_id] {
		prev_win := b.channel_windows[channel_id] or { target_id }
		if prev_gen != cur_gen || prev_win != target_id {
			b.channel_seqs.delete(channel_id)
			b.channel_windows.delete(channel_id)
			b.channel_generations.delete(channel_id)
			return error('vulpi.runtime: err_stale_page: channel "${channel_id}" belongs to a closed or navigated page')
		}
	} else {
		b.channel_windows[channel_id] = target_id
		b.channel_generations[channel_id] = cur_gen
	}
	next_seq := (b.channel_seqs[channel_id] or { u64(0) }) + 1
	if kind == .end || kind == .error {
		b.channel_seqs.delete(channel_id)
		b.channel_windows.delete(channel_id)
		b.channel_generations.delete(channel_id)
	} else {
		b.channel_seqs[channel_id] = next_seq
	}
	return next_seq
}

// emit_channel pushes a streaming `ipc.Channel` event (`channel:<id>:<kind>`)
// carrying a structured `ChannelFrame` object to `window_id` (`0` = primary window)
// safely onto the UI main thread via `webview.dispatch_main`, honoring any
// registered `ipc.Channel` credit window and backpressure policy.
pub fn (mut b WebviewBackend) emit_channel(window_id int, channel_id string, kind ipc.ChannelEventKind, payload_json string) ! {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: emit_channel requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
	if !b.acquire_channel_credit(target_id, channel_id, kind)! {
		return
	}
	next_seq := b.next_channel_seq(target_id, channel_id, kind, 0)!
	event_name := ipc.channel_event_name(channel_id, kind)
	frame_json := encode_channel_event(channel_id, event_name, kind, next_seq, payload_json)
	b.emit_event_raw(target_id, event_name, frame_json)!
}

// emit_channel_with_generation verifies the target page is still at
// `expected_generation` before emitting, failing with `err_stale_page` after navigation.
pub fn (mut b WebviewBackend) emit_channel_with_generation(window_id int, expected_generation u64, channel_id string, kind ipc.ChannelEventKind, payload_json string) ! {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: emit_channel_with_generation requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
	if !b.acquire_channel_credit(target_id, channel_id, kind)! {
		return
	}
	next_seq := b.next_channel_seq(target_id, channel_id, kind, expected_generation)!
	event_name := ipc.channel_event_name(channel_id, kind)
	frame_json := encode_channel_event(channel_id, event_name, kind, next_seq, payload_json)
	b.emit_event_raw(target_id, event_name, frame_json)!
}

// emit_channel_raw pushes a pre-encoded JSON payload on `channel_id` without a
// redundant `json2.decode` + `json2.encode` roundtrip.
pub fn (mut b WebviewBackend) emit_channel_raw(window_id int, channel_id string, kind ipc.ChannelEventKind, raw_payload_json string) ! {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: emit_channel_raw requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
	if !b.acquire_channel_credit(target_id, channel_id, kind)! {
		return
	}
	next_seq := b.next_channel_seq(target_id, channel_id, kind, 0)!
	event_name := ipc.channel_event_name(channel_id, kind)
	trimmed := raw_payload_json.trim_space()
	kind_str := match kind {
		.data { 'data' }
		.end { 'end' }
		.error { 'error' }
		.ack { 'ack' }
	}
	payload_expr := if trimmed == '' {
		'null'
	} else if webview.is_valid_json_syntax(trimmed) {
		trimmed
	} else {
		webview.json_string_literal(raw_payload_json)
	}
	frame_json := '{"channel_id":${webview.json_string_literal(channel_id)},"event":${webview.json_string_literal(event_name)},"kind":"${kind_str}","payload":${payload_expr},"seq":${next_seq}}'
	b.emit_event_raw(target_id, event_name, frame_json)!
}

// emit_channel_bytes pushes raw binary bytes on `channel_id` for the primary
// window using compact base64 `kind: "bytes"` framing without JSON number arrays.
pub fn (mut b WebviewBackend) emit_channel_bytes(channel_id string, data []u8) ! {
	b.emit_channel_bytes_to(0, channel_id, data)!
}

// emit_channel_bytes_to pushes raw binary bytes on `channel_id` to `window_id`
// (`0` = primary window) using compact base64 `kind: "bytes"` framing.
pub fn (mut b WebviewBackend) emit_channel_bytes_to(window_id int, channel_id string, data []u8) ! {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: emit_channel_bytes_to requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
	if !b.acquire_channel_credit(target_id, channel_id, .data)! {
		return
	}
	next_seq := b.next_channel_seq(target_id, channel_id, .data, 0)!
	event_name := ipc.channel_event_name(channel_id, .data)
	b64 := base64.encode(data)
	frame_json := '{"channel_id":${webview.json_string_literal(channel_id)},"event":${webview.json_string_literal(event_name)},"kind":"bytes","seq":${next_seq},"data_b64":"${b64}"}'
	b.emit_event_raw(target_id, event_name, frame_json)!
}

// emit_channel_data pushes a `channel:<id>:data` payload to `window_id` on the UI thread.
pub fn (mut b WebviewBackend) emit_channel_data(window_id int, channel_id string, payload_json string) ! {
	b.emit_channel(window_id, channel_id, .data, payload_json)!
}

// emit_channel_end pushes a `channel:<id>:end` completion event to `window_id` on the UI thread.
pub fn (mut b WebviewBackend) emit_channel_end(window_id int, channel_id string, payload_json string) ! {
	b.emit_channel(window_id, channel_id, .end, payload_json)!
}

// emit_channel_error pushes a `channel:<id>:error` failure event to `window_id` on the UI thread.
pub fn (mut b WebviewBackend) emit_channel_error(window_id int, channel_id string, payload_json string) ! {
	b.emit_channel(window_id, channel_id, .error, payload_json)!
}

// resolve_window_id returns `window_id` if positive or the primary open window ID.
fn (mut b WebviewBackend) resolve_window_id(window_id int) !int {
	b.mu.lock()
	defer { b.mu.unlock() }
	if window_id > 0 {
		if window_id in b.views {
			return window_id
		}
		return error('vulpi.runtime: unknown window id ${window_id}')
	}
	ids := b.views.keys()
	if ids.len == 0 {
		return error('vulpi.runtime: no open window available')
	}
	mut primary := ids[0]
	for wid in ids {
		if wid < primary {
			primary = wid
		}
	}
	return primary
}

// get_view looks up a `webview.WebView` by `window_id` (`0` = primary window).
fn (mut b WebviewBackend) get_view(window_id int) !(int, webview.WebView) {
	id := b.resolve_window_id(window_id)!
	b.mu.lock()
	defer { b.mu.unlock() }
	view := b.views[id] or {
		return error('vulpi.runtime: unknown window id ${id}')
	}
	return id, view
}

// show_window shows `window_id` (`0` = primary) and updates window state.
pub fn (mut b WebviewBackend) show_window(window_id int) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.show_view(view)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		if !win.is_visible() && !win.is_closed() {
			win.show() or {}
			b.windows[id] = win
		}
	}
	b.mu.unlock()
}

// hide_window hides `window_id` (`0` = primary) and updates window state.
pub fn (mut b WebviewBackend) hide_window(window_id int) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.hide_view(view)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		if win.is_visible() {
			win.hide() or {}
			b.windows[id] = win
		}
	}
	b.mu.unlock()
}

// focus_window focuses `window_id` (`0` = primary) and updates window state.
pub fn (mut b WebviewBackend) focus_window(window_id int) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.focus_view(view)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.focus() or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// is_window_focused reports whether `window_id` currently has focus.
pub fn (mut b WebviewBackend) is_window_focused(window_id int) !bool {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[bool](fn [view] () !bool {
		return webview.is_view_focused(view)
	})
}

// is_window_visible reports whether `window_id` (`0` = primary window) is currently visible.
pub fn (mut b WebviewBackend) is_window_visible(window_id int) !bool {
	id, view := b.get_view(window_id)!
	if view is webview.VisibilityProvider {
		return call_on_main_thread[bool](fn [view] () !bool {
			return view.is_visible()
		})
	}
	b.mu.lock()
	defer { b.mu.unlock() }
	if win := b.windows[id] {
		return win.is_visible()
	}
	return false
}

// native_window returns the borrowed OS window handle (`GtkWindow*`, `NSWindow*`,
// `HWND`) for `window_id` (`0` = primary window).
pub fn (mut b WebviewBackend) native_window(window_id int) !voidptr {
	_, view := b.get_view(window_id)!
	return webview.native_window_handle(view)
}

// native_webview returns the borrowed OS webview handle (`WebKitWebView*`,
// `WKWebView*`, `ICoreWebView2Controller*`) for `window_id` (`0` = primary window).
pub fn (mut b WebviewBackend) native_webview(window_id int) !voidptr {
	_, view := b.get_view(window_id)!
	return webview.native_webview_handle(view)
}

// capabilities returns a snapshot of the backend's active `PermissionSet`.
pub fn (mut b WebviewBackend) capabilities() capabilities.PermissionSet {
	b.mu.lock()
	defer { b.mu.unlock() }
	return b.perms
}

// simulate_file_drop simulates an OS file drop onto `window_id` (`0` = primary window)
// when automation mode is active, recording host drop paths and emitting `file_drop:event`.
pub fn (mut b WebviewBackend) simulate_file_drop(window_id int, paths []string, x f64, y f64) ! {
	auto_env := os.getenv('VULPI_WEBVIEW_AUTOMATION').trim_space().to_lower()
	if !b.cfg.automation && auto_env !in ['1', 'true'] {
		return error('vulpi.runtime: simulate_file_drop requires automation mode')
	}
	if paths.len == 0 {
		return error('vulpi.runtime: simulate_file_drop requires at least one path')
	}
	target_id := b.resolve_window_id(window_id)!
	b.record_dropped_paths(b.cfg.window_name, paths)
	ev_json := webview.file_drop_event_json(webview.FileDropEvent{
		kind:  .drop
		paths: paths
		x:     x
		y:     y
	})
	b.emit_event(target_id, webview.file_drop_event, ev_json)!
}

// set_window_size resizes `window_id` in logical or physical coordinates.
pub fn (mut b WebviewBackend) set_window_size(window_id int, w int, h int, logical bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, w, h, logical] () ! {
		webview.set_view_size(view, w, h, logical)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.resize(w, h) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_position moves `window_id` in logical or physical coordinates.
pub fn (mut b WebviewBackend) set_window_position(window_id int, x int, y int, logical bool) ! {
	_, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, x, y, logical] () ! {
		webview.set_view_position(view, x, y, logical)!
	})!
}

// maximize_window maximizes `window_id` and updates window state.
pub fn (mut b WebviewBackend) maximize_window(window_id int) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.maximize_view(view)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.maximize() or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// unmaximize_window restores `window_id` from maximized state.
pub fn (mut b WebviewBackend) unmaximize_window(window_id int) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.unmaximize_view(view)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.restore() or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// minimize_window minimizes `window_id` and updates window state.
pub fn (mut b WebviewBackend) minimize_window(window_id int) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.minimize_view(view)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.minimize() or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// unminimize_window restores `window_id` from minimized state (`DESK-6`).
pub fn (mut b WebviewBackend) unminimize_window(window_id int) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.unminimize_view(view)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.restore() or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// min_size returns the configured minimum dimensions `(width, height)` (`DESK-10`).
pub fn (b &WebviewBackend) min_size() !(int, int) {
	if b.cfg.min_width < 0 || b.cfg.min_height < 0 {
		return error('vulpi.runtime: invalid negative min_size')
	}
	return b.cfg.min_width, b.cfg.min_height
}

// set_min_size updates the minimum allowed window dimensions for `window_id` (`DESK-10`, `#261`).
pub fn (mut b WebviewBackend) set_min_size(window_id int, width int, height int) ! {
	if width < 0 || height < 0 {
		return error('vulpi.runtime: min_size dimensions must be non-negative')
	}
	target_id, view := b.get_view(window_id)!
	b.mu.lock()
	max_w := b.max_widths[target_id] or { 0 }
	max_h := b.max_heights[target_id] or { 0 }
	b.mu.unlock()
	if (max_w > 0 && width > max_w) || (max_h > 0 && height > max_h) {
		return error('vulpi.runtime: min_size (${width}x${height}) exceeds max_size (${max_w}x${max_h})')
	}
	if view is webview.WindowOptionsHost {
		opts_view := view
		run_on_main_thread(fn [opts_view, width, height] () ! {
			opts_view.set_min_size(width, height)!
		})!
	}
	b.mu.lock()
	b.min_widths[target_id] = width
	b.min_heights[target_id] = height
	if mut win := b.windows[target_id] {
		win.set_min_size(width, height) or {}
		b.windows[target_id] = win
	}
	b.mu.unlock()
}

// set_max_size updates the maximum allowed window dimensions for `window_id` (`#261`).
pub fn (mut b WebviewBackend) set_max_size(window_id int, width int, height int) ! {
	if width < 0 || height < 0 {
		return error('vulpi.runtime: max_size dimensions must be non-negative')
	}
	target_id, view := b.get_view(window_id)!
	b.mu.lock()
	min_w := b.min_widths[target_id] or { 0 }
	min_h := b.min_heights[target_id] or { 0 }
	b.mu.unlock()
	if (width > 0 && min_w > width) || (height > 0 && min_h > height) {
		return error('vulpi.runtime: max_size (${width}x${height}) is smaller than min_size (${min_w}x${min_h})')
	}
	run_on_main_thread(fn [view, width, height] () ! {
		webview.set_view_max_size(view, width, height)!
	})!
	b.mu.lock()
	b.max_widths[target_id] = width
	b.max_heights[target_id] = height
	if mut win := b.windows[target_id] {
		win.set_max_size(width, height) or {}
		b.windows[target_id] = win
	}
	b.mu.unlock()
}

// set_window_decorations toggles native OS window titlebar and borders on `window_id`.
pub fn (mut b WebviewBackend) set_window_decorations(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_decorations(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_decorations(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_always_on_top pins or unpins `window_id` above standard windows.
pub fn (mut b WebviewBackend) set_window_always_on_top(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_always_on_top(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_always_on_top(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_always_on_bottom pins or unpins `window_id` below standard windows.
pub fn (mut b WebviewBackend) set_window_always_on_bottom(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_always_on_bottom(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_always_on_bottom(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_resizable toggles user resizability on `window_id`.
pub fn (mut b WebviewBackend) set_window_resizable(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_resizable(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_resizable(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_closable toggles whether the user may close `window_id` via OS chrome.
pub fn (mut b WebviewBackend) set_window_closable(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_closable(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_closable(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_minimizable toggles whether `window_id` may be minimized via OS chrome.
pub fn (mut b WebviewBackend) set_window_minimizable(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_minimizable(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_minimizable(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_maximizable toggles whether `window_id` may be maximized via OS chrome.
pub fn (mut b WebviewBackend) set_window_maximizable(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_maximizable(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_maximizable(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// set_window_icon updates the native window or application icon for `window_id`.
pub fn (mut b WebviewBackend) set_window_icon(window_id int, icon webview.WindowIcon) ! {
	icon.validate()!
	_, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, icon] () ! {
		webview.set_view_icon(view, icon)!
	})!
}

// center_window centers `window_id` on its current or primary monitor work area.
pub fn (mut b WebviewBackend) center_window(window_id int) ! {
	_, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.center_view(view)!
	})!
}

// window_min_size returns `window_id`'s minimum allowed dimensions in physical pixels (`DESK-10`).
pub fn (mut b WebviewBackend) window_min_size(window_id int) !webview.WindowSize {
	target_id := b.resolve_window_id(window_id)!
	b.mu.lock()
	mw := b.min_widths[target_id] or { b.cfg.min_width }
	mh := b.min_heights[target_id] or { b.cfg.min_height }
	b.mu.unlock()
	return webview.WindowSize{
		width:  mw
		height: mh
	}
}

// outer_size_with_status returns outer window dimensions plus whether final WM
// decoration frame extents are known (`DESK-10`).
pub fn (mut b WebviewBackend) outer_size_with_status(window_id int) !OuterSizeStatus {
	outer := b.window_outer_size(window_id)!
	if outer.width <= 0 || outer.height <= 0 {
		return OuterSizeStatus{
			width:       outer.width
			height:      outer.height
			frame_known: false
		}
	}
	backend := b.gdk_backend(window_id)
	if backend == 'wayland' {
		if inner := b.window_inner_size(window_id) {
			if inner.width > 0 && inner.height > 0 && outer.width == inner.width
				&& outer.height == inner.height {
				return OuterSizeStatus{
					width:       outer.width
					height:      outer.height
					frame_known: false
				}
			}
		}
	}
	return OuterSizeStatus{
		width:       outer.width
		height:      outer.height
		frame_known: true
	}
}

// set_menu_accelerators batch-updates native menu item shortcuts on `window_id` (`DESK-11`).
pub fn (mut b WebviewBackend) set_menu_accelerators(window_id int, updates map[string]string) ! {
	_, view := b.get_view(window_id)!
	cloned := updates.clone()
	run_on_main_thread(fn [view, cloned] () ! {
		webview.set_menu_accelerators(view, cloned)!
	})!
}

// guard_status returns the live WebView security guard status for `window_id` (`WEB-4`).
pub fn (mut b WebviewBackend) guard_status(window_id int) !webview.GuardStatus {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[webview.GuardStatus](fn [view] () !webview.GuardStatus {
		return webview.view_guard_status(view)
	})
}

// is_window_maximized reports whether `window_id` is maximized.
pub fn (mut b WebviewBackend) is_window_maximized(window_id int) !bool {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[bool](fn [view] () !bool {
		return webview.is_view_maximized(view)
	})
}

// is_window_minimized reports whether `window_id` is minimized.
pub fn (mut b WebviewBackend) is_window_minimized(window_id int) !bool {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[bool](fn [view] () !bool {
		return webview.is_view_minimized(view)
	})
}

// is_window_fullscreen reports whether `window_id` is fullscreen.
pub fn (mut b WebviewBackend) is_window_fullscreen(window_id int) !bool {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[bool](fn [view] () !bool {
		return webview.is_view_fullscreen(view)
	})
}

// set_window_fullscreen toggles fullscreen on `window_id`.
pub fn (mut b WebviewBackend) set_window_fullscreen(window_id int, enabled bool) ! {
	id, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, enabled] () ! {
		webview.set_view_fullscreen(view, enabled)!
	})!
	b.mu.lock()
	if mut win := b.windows[id] {
		win.set_fullscreen(enabled) or {}
		b.windows[id] = win
	}
	b.mu.unlock()
}

// window_inner_size returns `window_id`'s viewport size in physical pixels.
pub fn (mut b WebviewBackend) window_inner_size(window_id int) !webview.WindowSize {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[webview.WindowSize](fn [view] () !webview.WindowSize {
		return webview.view_inner_size(view)
	})
}

// window_content_size returns `window_id`'s WebView content viewport size in
// physical pixels (which may differ from `window_inner_size` when a native menu bar is active).
pub fn (mut b WebviewBackend) window_content_size(window_id int) !webview.WindowSize {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[webview.WindowSize](fn [view] () !webview.WindowSize {
		return webview.view_content_size(view)
	})
}

// window_outer_size returns `window_id`'s outer frame size in physical pixels.
pub fn (mut b WebviewBackend) window_outer_size(window_id int) !webview.WindowSize {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[webview.WindowSize](fn [view] () !webview.WindowSize {
		return webview.view_outer_size(view)
	})
}

// window_outer_position returns `window_id`'s outer position in physical pixels.
pub fn (mut b WebviewBackend) window_outer_position(window_id int) !webview.WindowPosition {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[webview.WindowPosition](fn [view] () !webview.WindowPosition {
		return webview.view_outer_position(view)
	})
}

// window_scale_factor returns `window_id`'s DPI scale factor.
pub fn (mut b WebviewBackend) window_scale_factor(window_id int) !f64 {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[f64](fn [view] () !f64 {
		return webview.view_scale_factor(view)
	})
}

// available_monitors returns connected OS displays via `window_id`.
pub fn (mut b WebviewBackend) available_monitors(window_id int) ![]webview.MonitorInfo {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[[]webview.MonitorInfo](fn [view] () ![]webview.MonitorInfo {
		return webview.available_monitors(view)
	})
}

// primary_monitor returns the primary OS display via `window_id`.
pub fn (mut b WebviewBackend) primary_monitor(window_id int) !webview.MonitorInfo {
	_, view := b.get_view(window_id)!
	return call_on_main_thread[webview.MonitorInfo](fn [view] () !webview.MonitorInfo {
		return webview.primary_monitor(view)
	})
}

// open_devtools opens developer tools for `window_id`.
pub fn (mut b WebviewBackend) open_devtools(window_id int) ! {
	_, view := b.get_view(window_id)!
	run_on_main_thread(fn [view] () ! {
		webview.open_devtools(view)!
	})!
}

// gdk_backend reports the active display server backend (`'x11'`, `'wayland'`,
// `'macos'`, `'windows'`).
pub fn (mut b WebviewBackend) gdk_backend(window_id int) string {
	_, view := b.get_view(window_id) or { return webview.platform_gdk_backend() }
	return webview.gdk_backend(view)
}

// install_content_rules compiles and installs WebKit Content Blocker rules on `window_id`.
pub fn (mut b WebviewBackend) install_content_rules(window_id int, rules_json string) ! {
	_, view := b.get_view(window_id)!
	run_on_main_thread(fn [view, rules_json] () ! {
		webview.install_content_rules(view, rules_json)!
	})!
}

// WebviewWindowHost adapts a `WebviewBackend` to `hosts.WindowHost` so
// core `window.*` IPC commands dispatch cleanly to native windows.
struct WebviewWindowHost {
mut:
	backend &WebviewBackend
}

fn (mut h WebviewWindowHost) set_window_title(id int, title string) ! {
	target_id := h.backend.resolve_window_id(id)!
	h.backend.set_title(target_id, title)!
}

fn (mut h WebviewWindowHost) show_window(id int) ! {
	h.backend.show_window(id)!
}

fn (mut h WebviewWindowHost) hide_window(id int) ! {
	h.backend.hide_window(id)!
}

fn (mut h WebviewWindowHost) focus_window(id int) ! {
	h.backend.focus_window(id)!
}

fn (mut h WebviewWindowHost) is_window_focused(id int) !bool {
	return h.backend.is_window_focused(id)
}

fn (mut h WebviewWindowHost) set_window_size(id int, w int, ht int, logical bool) ! {
	h.backend.set_window_size(id, w, ht, logical)!
}

fn (mut h WebviewWindowHost) set_window_position(id int, x int, y int, logical bool) ! {
	h.backend.set_window_position(id, x, y, logical)!
}

fn (mut h WebviewWindowHost) maximize_window(id int) ! {
	h.backend.maximize_window(id)!
}

fn (mut h WebviewWindowHost) unmaximize_window(id int) ! {
	h.backend.unmaximize_window(id)!
}

fn (mut h WebviewWindowHost) minimize_window(id int) ! {
	h.backend.minimize_window(id)!
}

fn (mut h WebviewWindowHost) is_window_maximized(id int) !bool {
	return h.backend.is_window_maximized(id)
}

fn (mut h WebviewWindowHost) is_window_minimized(id int) !bool {
	return h.backend.is_window_minimized(id)
}

fn (mut h WebviewWindowHost) is_window_fullscreen(id int) !bool {
	return h.backend.is_window_fullscreen(id)
}

fn (mut h WebviewWindowHost) set_window_fullscreen(id int, enabled bool) ! {
	h.backend.set_window_fullscreen(id, enabled)!
}

fn (mut h WebviewWindowHost) window_inner_size(id int) !hosts.WindowSizePayload {
	sz := h.backend.window_inner_size(id)!
	return hosts.WindowSizePayload{
		width:  sz.width
		height: sz.height
	}
}

fn (mut h WebviewWindowHost) window_outer_size(id int) !hosts.WindowSizePayload {
	st := h.backend.outer_size_with_status(id)!
	return hosts.WindowSizePayload{
		width:       st.width
		height:      st.height
		frame_known: st.frame_known
	}
}

fn (mut h WebviewWindowHost) window_outer_size_with_status(id int) !hosts.WindowSizePayload {
	st := h.backend.outer_size_with_status(id)!
	return hosts.WindowSizePayload{
		width:       st.width
		height:      st.height
		frame_known: st.frame_known
	}
}

fn (mut h WebviewWindowHost) window_min_size(id int) !hosts.WindowSizePayload {
	sz := h.backend.window_min_size(id)!
	return hosts.WindowSizePayload{
		width:       sz.width
		height:      sz.height
		frame_known: true
	}
}

fn (mut h WebviewWindowHost) unminimize_window(id int) ! {
	h.backend.unminimize_window(id)!
}

fn (mut h WebviewWindowHost) window_outer_position(id int) !hosts.WindowPositionPayload {
	pos := h.backend.window_outer_position(id)!
	return hosts.WindowPositionPayload{
		x: pos.x
		y: pos.y
	}
}

fn (mut h WebviewWindowHost) window_scale_factor(id int) !f64 {
	return h.backend.window_scale_factor(id)
}

fn (mut h WebviewWindowHost) available_monitors(id int) ![]hosts.WindowMonitorPayload {
	mons := h.backend.available_monitors(id)!
	mut out := []hosts.WindowMonitorPayload{cap: mons.len}
	for m in mons {
		out << hosts.WindowMonitorPayload{
			name:         m.name
			x:            m.x
			y:            m.y
			width:        m.width
			height:       m.height
			scale_factor: m.scale_factor
			is_primary:   m.is_primary
			work_area:    hosts.MonitorWorkArea{
				x:      m.work_area.x
				y:      m.work_area.y
				width:  m.work_area.width
				height: m.work_area.height
			}
		}
	}
	return out
}

fn (mut h WebviewWindowHost) primary_monitor(id int) !hosts.WindowMonitorPayload {
	m := h.backend.primary_monitor(id)!
	return hosts.WindowMonitorPayload{
		name:         m.name
		x:            m.x
		y:            m.y
		width:        m.width
		height:       m.height
		scale_factor: m.scale_factor
		is_primary:   m.is_primary
		work_area:    hosts.MonitorWorkArea{
			x:      m.work_area.x
			y:      m.work_area.y
			width:  m.work_area.width
			height: m.work_area.height
		}
	}
}

fn (mut h WebviewWindowHost) is_window_visible(id int) !bool {
	return h.backend.is_window_visible(id)
}

fn (mut h WebviewWindowHost) open_devtools(id int) ! {
	h.backend.open_devtools(id)!
}

fn (mut h WebviewWindowHost) gdk_backend(id int) string {
	return h.backend.gdk_backend(id)
}

fn (mut h WebviewWindowHost) close_window(id int) ! {
	target_id := h.backend.resolve_window_id(id)!
	h.backend.destroy_window(target_id)!
}

fn (mut h WebviewWindowHost) set_window_decorations(id int, enabled bool) ! {
	h.backend.set_window_decorations(id, enabled)!
}

fn (mut h WebviewWindowHost) set_window_always_on_top(id int, enabled bool) ! {
	h.backend.set_window_always_on_top(id, enabled)!
}

fn (mut h WebviewWindowHost) set_window_always_on_bottom(id int, enabled bool) ! {
	h.backend.set_window_always_on_bottom(id, enabled)!
}

fn (mut h WebviewWindowHost) set_window_resizable(id int, enabled bool) ! {
	h.backend.set_window_resizable(id, enabled)!
}

fn (mut h WebviewWindowHost) set_window_closable(id int, enabled bool) ! {
	h.backend.set_window_closable(id, enabled)!
}

fn (mut h WebviewWindowHost) set_window_minimizable(id int, enabled bool) ! {
	h.backend.set_window_minimizable(id, enabled)!
}

fn (mut h WebviewWindowHost) set_window_maximizable(id int, enabled bool) ! {
	h.backend.set_window_maximizable(id, enabled)!
}

fn (mut h WebviewWindowHost) set_window_min_size(id int, width int, height int) ! {
	h.backend.set_min_size(id, width, height)!
}

fn (mut h WebviewWindowHost) set_window_max_size(id int, width int, height int) ! {
	h.backend.set_max_size(id, width, height)!
}

fn (mut h WebviewWindowHost) set_window_icon(id int, icon hosts.WindowIconInput) ! {
	h.backend.set_window_icon(id, webview.WindowIcon{
		path:   icon.path
		rgba:   icon.rgba
		width:  icon.width
		height: icon.height
	})!
}

fn (mut h WebviewWindowHost) center_window(id int) ! {
	h.backend.center_window(id)!
}

fn window_info_to_summary(info WindowInfo) hosts.WindowSummaryPayload {
	return hosts.WindowSummaryPayload{
		window_id:    info.window_id
		label:        info.label
		title:        info.title
		url:          info.url
		visible:      info.visible
		parent_id:    info.parent_id
		parent_label: info.parent_label
	}
}

fn (mut h WebviewWindowHost) create_window_from_page(caller_window string, inp hosts.WindowCreateInput) !hosts.WindowSummaryPayload {
	h.backend.validate_page_window_create(caller_window, inp.label, inp.url)!
	opts := WindowCreateOptions{
		label:            inp.label
		title:            inp.title
		url:              inp.url
		width:            inp.width
		height:           inp.height
		x:                inp.x
		y:                inp.y
		has_position:     inp.has_position
		center:           inp.center
		min_width:        inp.min_width
		min_height:       inp.min_height
		max_width:        inp.max_width
		max_height:       inp.max_height
		resizable:        if inp.has_resizable { ?bool(inp.resizable) } else { none }
		visible:          if inp.has_visible { ?bool(inp.visible) } else { none }
		decorations:      if inp.has_decorations { ?bool(inp.decorations) } else { none }
		frameless:        inp.frameless
		transparent:      if inp.transparent { ?bool(true) } else { none }
		always_on_top:    if inp.always_on_top { ?bool(true) } else { none }
		always_on_bottom: if inp.always_on_bottom { ?bool(true) } else { none }
		maximized:        if inp.maximized { ?bool(true) } else { none }
		fullscreen:       if inp.fullscreen { ?bool(true) } else { none }
		focused:          if inp.has_focused { ?bool(inp.focused) } else { none }
		closable:         if inp.has_closable { ?bool(inp.closable) } else { none }
		minimizable:      if inp.has_minimizable { ?bool(inp.minimizable) } else { none }
		maximizable:      if inp.has_maximizable { ?bool(inp.maximizable) } else { none }
		custom_titlebar:  if inp.custom_titlebar { ?bool(true) } else { none }
		parent:           inp.parent
		parent_id:        inp.parent_id
	}
	id := call_on_main_thread[int](fn [mut h, opts] () !int {
		return h.backend.create_window_with(opts)
	})!
	if info := h.backend.window_by_label(inp.label) {
		return window_info_to_summary(info)
	}
	return hosts.WindowSummaryPayload{
		window_id: id
		label:     inp.label
		title:     inp.title
		url:       inp.url
		visible:   inp.visible
	}
}

fn (mut h WebviewWindowHost) list_windows() ![]hosts.WindowSummaryPayload {
	infos := h.backend.list_windows()
	mut out := []hosts.WindowSummaryPayload{cap: infos.len}
	for info in infos {
		out << window_info_to_summary(info)
	}
	return out
}

fn (mut h WebviewWindowHost) window_by_label(label string) ?hosts.WindowSummaryPayload {
	if info := h.backend.window_by_label(label) {
		return window_info_to_summary(info)
	}
	return none
}

fn (mut h WebviewWindowHost) resolve_window_id_by_label(label string) !int {
	if id := h.backend.window_id_by_label(label) {
		return id
	}
	return error('vulpi.runtime: unknown window label "${label}"')
}

// as_window_host returns a `hosts.WindowHost` backed by this `WebviewBackend`.
pub fn (mut b WebviewBackend) as_window_host() hosts.WindowHost {
	return WebviewWindowHost{
		backend: b
	}
}

struct WebviewMobileHost {
mut:
	backend &WebviewBackend
}

fn (mut h WebviewMobileHost) set_status_bar(inp hosts.MobileStatusBarInput) ! {
	wv_style := webview.parse_status_bar_style(inp.style)!
	wv_cfg := webview.StatusBarConfig{
		style:      wv_style
		background: inp.background
		overlay:    inp.overlay
		visible:    inp.visible
	}
	webview.validate_status_bar_config(wv_cfg)!

	win_style := window.parse_status_bar_style(inp.style)!
	win_cfg := window.StatusBarConfig{
		style:            win_style
		background_color: inp.background
		overlay:          inp.overlay
		visible:          inp.visible
	}

	if id, view := h.backend.get_view(inp.window_id) {
		h.backend.mu.lock()
		if mut win := h.backend.windows[id] {
			win.set_status_bar(win_cfg)!
			h.backend.windows[id] = win
		}
		h.backend.mu.unlock()
		if view is webview.StatusBarHost {
			sb_host := view
			run_on_main_thread(fn [sb_host, wv_cfg] () ! {
				sb_host.set_status_bar(wv_cfg)!
			})!
		}
		return
	}
	return error('vulpi.runtime: no open window matching window_id ${inp.window_id}')
}

fn (mut h WebviewMobileHost) check_os_permission(kind_raw string) !hosts.MobilePermissionStatus {
	kind := webview.parse_permission_kind(kind_raw)!
	h.backend.mu.lock()
	perms := h.backend.perms
	origin := h.backend.effective_origin(h.backend.cfg.url)
	win_name := h.backend.cfg.window_name
	h.backend.mu.unlock()
	st := webview.check_os_permission(perms, win_name, kind, origin)
	return hosts.MobilePermissionStatus{
		permission:    st.permission
		state:         webview.permission_state_name(st.state)
		granted:       st.granted
		can_ask_again: st.can_ask_again
		reason:        st.reason
	}
}

fn (mut h WebviewMobileHost) request_os_permission(kind_raw string) !hosts.MobilePermissionStatus {
	kind := webview.parse_permission_kind(kind_raw)!
	h.backend.mu.lock()
	perms := h.backend.perms
	origin := h.backend.effective_origin(h.backend.cfg.url)
	win_name := h.backend.cfg.window_name
	h.backend.mu.unlock()
	st := webview.request_os_permission(perms, win_name, kind, origin)
	return hosts.MobilePermissionStatus{
		permission:    st.permission
		state:         webview.permission_state_name(st.state)
		granted:       st.granted
		can_ask_again: st.can_ask_again
		reason:        st.reason
	}
}

// as_mobile_host returns a `hosts.MobileHost` backed by this `WebviewBackend`.
pub fn (mut b WebviewBackend) as_mobile_host() hosts.MobileHost {
	return WebviewMobileHost{
		backend: b
	}
}

// WebviewDesktopHost adapts a `WebviewBackend` to `hosts.DesktopHost` so
// Track C-1 native capabilities (`menu.*`, `dialog.*`, `notification.*`,
// `file_drop.*`, `clipboard.*`, `secure_storage.*`, `window_bounds.*`)
// dispatch directly to the host OS and open windows.
struct WebviewDesktopHost {
mut:
	backend &WebviewBackend
}

fn desktop_menu_role_from_name(raw string) !webview.MenuItemRole {
	return match raw.trim_space().to_lower() {
		'', 'none' { webview.MenuItemRole.none }
		'separator' { webview.MenuItemRole.separator }
		'about' { webview.MenuItemRole.about }
		'cut' { webview.MenuItemRole.cut }
		'copy' { webview.MenuItemRole.copy }
		'paste' { webview.MenuItemRole.paste }
		'select_all' { webview.MenuItemRole.select_all }
		'hide' { webview.MenuItemRole.hide }
		'hide_others' { webview.MenuItemRole.hide_others }
		'show_all' { webview.MenuItemRole.show_all }
		'services' { webview.MenuItemRole.services }
		'quit' { webview.MenuItemRole.quit }
		'minimize' { webview.MenuItemRole.minimize }
		'maximize' { webview.MenuItemRole.maximize }
		'undo' { webview.MenuItemRole.undo }
		'redo' { webview.MenuItemRole.redo }
		'window_menu', 'window' { webview.MenuItemRole.window_menu }
		'help_menu', 'help' { webview.MenuItemRole.help_menu }
		else { return error('vulpi.runtime: unknown menu item role "${raw}"') }
	}
}

fn desktop_menu_items_to_webview(items []hosts.DesktopMenuItem) ![]webview.MenuItem {
	mut out := []webview.MenuItem{cap: items.len}
	for item in items {
		kind := match item.kind.trim_space().to_lower() {
			'', 'action' { webview.MenuItemKind.action }
			'submenu' { webview.MenuItemKind.submenu }
			'separator' { webview.MenuItemKind.separator }
			else { return error('vulpi.runtime: unknown menu item kind "${item.kind}"') }
		}
		role := desktop_menu_role_from_name(item.role)!
		children := if item.children.len > 0 {
			desktop_menu_items_to_webview(item.children)!
		} else {
			[]webview.MenuItem{}
		}
		about_opts := if opts := item.about_options {
			?webview.AboutOptions(webview.AboutOptions{
				app_name:      opts.app_name
				version:       opts.version
				copyright:     opts.copyright
				website:       opts.website
				icon_path:     opts.icon_path
				website_label: opts.website_label
				icon_rgba:     opts.icon_rgba.clone()
				icon_width:    opts.icon_width
				icon_height:   opts.icon_height
				icon_png:      opts.icon_png.clone()
			})
		} else {
			none
		}
		out << webview.MenuItem{
			kind:            kind
			id:              item.id
			label:           item.label
			enabled:         item.enabled
			children:        children
			accelerator:     item.accelerator
			role:            role
			checked:         item.checked
			is_check:        item.is_check
			visible:         item.visible
			icon_path:       item.icon_path
			about_options:   about_opts
			emit_event_only: item.emit_event_only
		}
	}
	return out
}

fn desktop_filters_to_webview(filters []hosts.DesktopDialogFilter) []webview.FileFilter {
	mut out := []webview.FileFilter{cap: filters.len}
	for flt in filters {
		out << webview.FileFilter{
			name:       flt.name
			extensions: flt.extensions.clone()
		}
	}
	return out
}

fn (mut h WebviewDesktopHost) menu_set(items []hosts.DesktopMenuItem) ! {
	wv_items := desktop_menu_items_to_webview(items)!
	_, view := h.backend.get_view(0)!
	run_on_main_thread(fn [view, wv_items] () ! {
		view.set_menu(wv_items)!
	})!
}

fn (mut h WebviewDesktopHost) menu_popup(items []hosts.DesktopMenuItem) ! {
	wv_items := desktop_menu_items_to_webview(items)!
	_, view := h.backend.get_view(0)!
	run_on_main_thread(fn [view, wv_items] () ! {
		view.show_context_menu(wv_items)!
	})!
}

fn (mut h WebviewDesktopHost) menu_popup_at(items []hosts.DesktopMenuItem, x ?f64, y ?f64) ! {
	wv_items := desktop_menu_items_to_webview(items)!
	_, view := h.backend.get_view(0)!
	opts := webview.PopupMenuOptions{
		x: x
		y: y
	}
	run_on_main_thread(fn [view, wv_items, opts] () ! {
		webview.show_context_menu_at(view, wv_items, opts)!
	})!
}

fn (mut h WebviewDesktopHost) menu_set_accelerator(id string, accelerator string) ! {
	_, view := h.backend.get_view(0)!
	run_on_main_thread(fn [view, id, accelerator] () ! {
		webview.set_menu_accelerator(view, id, accelerator)!
	})!
}

fn (mut h WebviewDesktopHost) menu_set_accelerators(updates map[string]string) ! {
	h.backend.set_menu_accelerators(0, updates)!
}

fn (mut h WebviewDesktopHost) menu_set_checked(id string, checked bool) ! {
	_, view := h.backend.get_view(0)!
	run_on_main_thread(fn [view, id, checked] () ! {
		webview.set_menu_checked(view, id, checked)!
	})!
}

fn (mut h WebviewDesktopHost) menu_set_enabled(id string, enabled bool) ! {
	_, view := h.backend.get_view(0)!
	run_on_main_thread(fn [view, id, enabled] () ! {
		webview.set_menu_enabled(view, id, enabled)!
	})!
}

fn (mut h WebviewDesktopHost) dialog_open(inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	kind := if inp.directory { webview.DialogKind.folder } else { webview.DialogKind.open_file }
	opts := webview.DialogOptions{
		kind:         kind
		title:        inp.title
		default_path: inp.default_path
		filters:      desktop_filters_to_webview(inp.filters)
		multiple:     inp.multiple
	}
	res := call_on_main_thread[webview.DialogResult](fn [opts] () !webview.DialogResult {
		return webview.pick_path(opts)
	})!
	return hosts.DesktopDialogPayload{
		cancelled: res.cancelled
		path:      res.path
		paths:     res.paths
	}
}

fn (mut h WebviewDesktopHost) dialog_save(inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	opts := webview.DialogOptions{
		kind:              .save_file
		title:             inp.title
		default_path:      inp.default_path
		default_name:      inp.default_name
		filters:           desktop_filters_to_webview(inp.filters)
		confirm_overwrite: inp.confirm_overwrite
	}
	res := call_on_main_thread[webview.DialogResult](fn [opts] () !webview.DialogResult {
		return webview.pick_path(opts)
	})!
	return hosts.DesktopDialogPayload{
		cancelled: res.cancelled
		path:      res.path
		paths:     res.paths
	}
}

fn (mut h WebviewDesktopHost) dialog_message(inp hosts.DesktopMessageInput) !hosts.DesktopMessagePayload {
	kind := match inp.kind.trim_space().to_lower() {
		'', 'info' { webview.MessageDialogKind.info }
		'warning' { webview.MessageDialogKind.warning }
		'error' { webview.MessageDialogKind.error }
		'confirm' { webview.MessageDialogKind.confirm }
		else { return error('vulpi.runtime: unknown message dialog kind "${inp.kind}"') }
	}
	buttons := match inp.buttons.trim_space().to_lower() {
		'', 'ok' { webview.MessageDialogButtons.ok }
		'ok_cancel' { webview.MessageDialogButtons.ok_cancel }
		'yes_no' { webview.MessageDialogButtons.yes_no }
		else { return error('vulpi.runtime: unknown message dialog buttons "${inp.buttons}"') }
	}
	opts := webview.MessageDialogOptions{
		kind:         kind
		buttons:      buttons
		title:        inp.title
		message:      inp.message
		ok_label:     inp.ok_label
		cancel_label: inp.cancel_label
	}
	res := call_on_main_thread[webview.MessageDialogResult](fn [opts] () !webview.MessageDialogResult {
		return webview.show_message_dialog(opts)
	})!
	return hosts.DesktopMessagePayload{
		confirmed: res.confirmed
		button:    res.button
	}
}

fn (mut h WebviewDesktopHost) notification_show(inp hosts.DesktopNotificationInput) !hosts.DesktopNotificationPayload {
	opts := webview.NotificationOptions{
		id:           inp.id
		title:        inp.title
		body:         inp.body
		action_label: inp.action_label
	}
	ticket := call_on_main_thread[webview.NotificationTicket](fn [opts] () !webview.NotificationTicket {
		return webview.show_notification(opts)
	})!
	state := call_on_main_thread[webview.NotificationState](fn [ticket] () !webview.NotificationState {
		return ticket.state()
	}) or { webview.NotificationState.submitted }
	state_str := match state {
		.pending { 'pending' }
		.submitted { 'submitted' }
		.failed { 'failed' }
	}
	h.backend.mu.lock()
	if h.backend.notification_tickets.len >= 64 {
		mut oldest := h.backend.notification_tickets[0]
		h.backend.notification_tickets.delete(0)
		oldest.close()
	}
	h.backend.notification_tickets << ticket
	h.backend.mu.unlock()
	return hosts.DesktopNotificationPayload{
		id:            ticket.notification_id()
		state:         state_str
		error_message: ticket.error_message()
	}
}

fn (mut h WebviewDesktopHost) file_drop_dragged_paths() []string {
	return call_on_main_thread[[]string](fn () ![]string {
		return webview.dragged_file_paths()
	}) or { []string{} }
}

fn (mut h WebviewDesktopHost) file_drop_consume_paths(webview_id string, requested []string) ![]string {
	return h.backend.consume_dropped_paths(webview_id, requested)
}

fn (mut h WebviewDesktopHost) clipboard_read_text() !hosts.DesktopClipboardTextPayload {
	res := call_on_main_thread[webview.ClipboardText](fn () !webview.ClipboardText {
		return webview.read_clipboard_text()
	})!
	return hosts.DesktopClipboardTextPayload{
		has_text: res.has_text
		text:     res.text
	}
}

fn (mut h WebviewDesktopHost) clipboard_write_text(text string) ! {
	run_on_main_thread(fn [text] () ! {
		webview.write_clipboard_text(text)!
	})!
}

fn (h &WebviewDesktopHost) resolve_app_id(requested string) !string {
	host_app_id := h.backend.effective_app_id()
	req := requested.trim_space()
	if req != '' && req != host_app_id {
		return error('vulpi.runtime: secure_storage app_id "${req}" does not match host app_id "${host_app_id}"')
	}
	return host_app_id
}

fn (mut h WebviewDesktopHost) secure_storage_get(app_id string, key string) !hosts.DesktopSecretValuePayload {
	ns := h.resolve_app_id(app_id)!
	store := webview.CredentialStore{
		app_id: ns
	}
	res := store.get(key)!
	return hosts.DesktopSecretValuePayload{
		found: res.found
		value: res.value
	}
}

fn (mut h WebviewDesktopHost) secure_storage_set(app_id string, key string, value string) ! {
	ns := h.resolve_app_id(app_id)!
	store := webview.CredentialStore{
		app_id: ns
	}
	store.set(key, value)!
}

fn (mut h WebviewDesktopHost) secure_storage_delete(app_id string, key string) ! {
	ns := h.resolve_app_id(app_id)!
	store := webview.CredentialStore{
		app_id: ns
	}
	store.delete(key)!
}

fn (mut h WebviewDesktopHost) window_bounds_capture(window_id int) !hosts.DesktopWindowBoundsPayload {
	_, view := h.backend.get_view(window_id)!
	bounds := call_on_main_thread[webview.WindowBounds](fn [view] () !webview.WindowBounds {
		return webview.capture_window_bounds(view)
	})!
	return hosts.DesktopWindowBoundsPayload{
		x:            bounds.x
		y:            bounds.y
		width:        bounds.width
		height:       bounds.height
		has_position: bounds.has_position
	}
}

fn (mut h WebviewDesktopHost) window_bounds_restore(window_id int, bounds hosts.DesktopWindowBoundsPayload) ! {
	_, view := h.backend.get_view(window_id)!
	wv_bounds := webview.WindowBounds{
		x:            bounds.x
		y:            bounds.y
		width:        bounds.width
		height:       bounds.height
		has_position: bounds.has_position
	}
	run_on_main_thread(fn [view, wv_bounds] () ! {
		webview.restore_window_bounds(view, wv_bounds)!
	})!
}

// as_desktop_host returns a `hosts.DesktopHost` backed by this `WebviewBackend`.
pub fn (mut b WebviewBackend) as_desktop_host() hosts.DesktopHost {
	return WebviewDesktopHost{
		backend: b
	}
}

// on_cleanup registers a cleanup hook executed when the backend closes its last window.
pub fn (mut b WebviewBackend) on_cleanup(hook CleanupHook) {
	b.mu.lock()
	defer { b.mu.unlock() }
	b.cleanup_hooks << hook
}

// ensure_darwin_terminate_hook registers `b.run_cleanup_hooks` with macOS
// `NSApplicationWillTerminateNotification` once so Cmd+Q, Dock > Quit, and
// logout execute cleanup hooks and stop running sidecars cleanly.
fn (mut b WebviewBackend) ensure_darwin_terminate_hook() {
	b.mu.lock()
	if b.darwin_terminate_hook_registered {
		b.mu.unlock()
		return
	}
	b.darwin_terminate_hook_registered = true
	b.mu.unlock()
	$if darwin {
		mut b_ref := &b
		webview.register_darwin_terminate_hook(fn [mut b_ref] () {
			b_ref.run_cleanup_hooks()
		})
	}
}

// run_cleanup_hooks stops bound adapter background services, prunes grants,
// revokes scoped assets, and executes registered cleanup callbacks once.
pub fn (mut b WebviewBackend) run_cleanup_hooks() {
	b.mu.lock()
	ads_list := b.bound_adapters.clone()
	hooks := b.cleanup_hooks.clone()
	mut tickets := b.notification_tickets.clone()
	b.bound_adapters.clear()
	b.cleanup_hooks.clear()
	b.notification_tickets.clear()
	mut gr := b.grants
	mut ar := b.asset_registry
	b.mu.unlock()
	for ads in ads_list {
		ads.close_resources()
	}
	for mut ticket in tickets {
		ticket.close()
	}
	if !isnil(ar) {
		ar.revoke_all()
	}
	if !isnil(gr) {
		gr.prune_expired(time.now().unix())
	}
	for i := hooks.len - 1; i >= 0; i-- {
		h := hooks[i]
		h()
	}
}

struct WebviewAssetHost {
mut:
	registry &webview.AssetRegistry
}

fn (mut h WebviewAssetHost) register_scoped_asset(path string, mime_type string, webview_id string, max_age_seconds int) !hosts.AssetRegisterResult {
	entry := h.registry.register_asset(webview.RegisterAssetOptions{
		path:            path
		mime_type:       mime_type
		webview_id:      webview_id
		max_age_seconds: max_age_seconds
	})!
	return hosts.AssetRegisterResult{
		url: entry.url
		id:  entry.id
	}
}

fn (mut h WebviewAssetHost) revoke_scoped_asset(target string) bool {
	return h.registry.revoke(target)
}

// bind_window_adapters wires `b` into `ads` so `window.*`, `DesktopHost`
// (`menu.*`, `dialog.*`, `notification.*`, `file_drop.*`, `clipboard.*`,
// `secure_storage.*`, `window_bounds.*`), `binary_store`, `channel_emit`,
// `GrantRegistry`, and `AssetRegistry` are connected cleanly.
pub fn (mut b WebviewBackend) bind_window_adapters(ads hosts.Bindings) {
	ads.set_app_id(b.effective_app_id())
	ads.set_window_host(b.as_window_host())
	ads.set_desktop_host(b.as_desktop_host())
	ads.set_mobile_host(b.as_mobile_host())
	if ads is hosts.WindowVisibilityHostBinder {
		ads.set_window_visibility_host(WebviewWindowHost{
			backend: b
		})
	}
	if ads is hosts.SnapshotHostBinder {
		ads.set_snapshot_host(b.as_snapshot_host())
	}
	if ads is hosts.Wave4Track1Binder {
		w4_host := WebviewWave4Host{
			backend: b
		}
		ads.set_window_polish_host(w4_host)
		ads.set_positioner_host(w4_host)
		ads.set_window_state_host(w4_host)
		ads.set_global_shortcut_host(w4_host)
		ads.set_autostart_host(w4_host)
	}
	if ads is hosts.Wave5Track1Binder {
		ads.set_wave5_webview_host(WebviewWave5Host{
			backend: b
		})
	}
	ads.set_binary_store(mut b.binary_store)
	if !isnil(b.grants) {
		mut gr := b.grants
		ads.set_grants(mut gr)
	}
	if !isnil(b.asset_registry) {
		ads.set_asset_host(WebviewAssetHost{
			registry: b.asset_registry
		})
	}
	mut self_ptr := &b
	ads.set_channel_emitter(fn [mut self_ptr] (channel_id string, kind ipc.ChannelEventKind, payload_json string) {
		self_ptr.emit_channel(0, channel_id, kind, payload_json) or {}
	})
	if ads is hosts.WindowEventForwarderBinder {
		ads.set_window_event_forwarder(fn [mut self_ptr] (source_window string, target_window string, event string, payload_json string) int {
			if target_window != '' && target_window != '*' {
				self_ptr.emit_to_label(target_window, event, payload_json) or { return 0 }
				return 1
			}
			infos := self_ptr.list_windows()
			mut delivered := 0
			for info in infos {
				if info.label != source_window {
					self_ptr.emit_event(info.window_id, event, payload_json) or { continue }
					delivered++
				}
			}
			return delivered
		})
	}
	b.mu.lock()
	b.bound_adapters << ads
	b.mu.unlock()
}

// register_adapters binds `b`'s window/desktop hosts, grants, assets, binary store,
// channels, and shutdown cleanup into `ads`, and registers all adapter commands and
// canonical `CommandSpec`s onto `b`'s `ipc.Router` in one call.
pub fn (mut b WebviewBackend) register_adapters(ads hosts.Bindings) ! {
	b.bind_window_adapters(ads)
	ads.register_with_specs(mut b.router)!
}

// register_adapters_only binds `b`'s hosts into `ads` and registers only the
// commands listed in `only` (`IPC-12`).
pub fn (mut b WebviewBackend) register_adapters_only(ads hosts.Bindings, only []string) ! {
	b.bind_window_adapters(ads)
	if ads is hosts.SelectiveBindings {
		ads.register_only_with_specs(mut b.router, only)!
		return
	}
	ads.register_with_specs(mut b.router)!
}

// permission_set returns a snapshot of the backend's active `capabilities.PermissionSet` (`IPC-12`).
pub fn (b &WebviewBackend) permission_set() capabilities.PermissionSet {
	mut mb := unsafe { b }
	mb.mu.lock()
	defer { mb.mu.unlock() }
	return mb.perms
}

// router returns a mutable reference to `b`'s underlying `ipc.Router`.
pub fn (mut b WebviewBackend) router() &ipc.Router {
	return &b.router
}

// grants returns the `capabilities.GrantRegistry` owned by `b`.
pub fn (mut b WebviewBackend) grants() &capabilities.GrantRegistry {
	return b.grants
}

// grants_registry returns the `capabilities.GrantRegistry` owned by `b`
// (alias for `grants()`).
pub fn (mut b WebviewBackend) grants_registry() &capabilities.GrantRegistry {
	return b.grants
}

// asset_registry returns the `webview.AssetRegistry` owned by `b`.
pub fn (mut b WebviewBackend) asset_registry() &webview.AssetRegistry {
	return b.asset_registry
}

// binary_store returns a mutable reference to `b`'s `ipc.BinaryStore`.
pub fn (mut b WebviewBackend) binary_store() &ipc.BinaryStore {
	return &b.binary_store
}

// confinement_capabilities probes the host OS/kernel confinement primitives.
pub fn (b &WebviewBackend) confinement_capabilities() confinement.ConfinementCapabilities {
	return confinement.capabilities()
}

// set_title updates both `window.Window` state and the native window title.
pub fn (mut b WebviewBackend) set_title(window_id int, title string) ! {
	b.mu.lock()
	view := b.views[window_id] or {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${window_id}')
	}
	mut win := b.windows[window_id] or {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${window_id}')
	}
	win.set_title(title) or {
		b.mu.unlock()
		return err
	}
	b.windows[window_id] = win
	b.mu.unlock()
	run_on_main_thread(fn [view, title] () ! {
		view.set_title(title)!
	})!
}

// capture_snapshot captures a native screenshot of window `window_id` using
// the active WebView backend.
pub fn (mut b WebviewBackend) capture_snapshot(window_id int, opts webview.SnapshotOptions) ![]u8 {
	_, view := b.get_view(window_id)!
	clean := webview.validate_snapshot_options(opts)!
	return call_on_main_thread[[]u8](fn [view, clean] () ![]u8 {
		return webview.capture_snapshot(view, clean)
	})
}

struct WebviewSnapshotHost {
mut:
	backend &WebviewBackend
}

fn (mut h WebviewSnapshotHost) capture_snapshot(window_id int, inp hosts.SnapshotInput) !hosts.SnapshotPayload {
	fmt_norm := inp.format.trim_space().to_lower()
	fmt := if fmt_norm in ['jpeg', 'jpg'] {
		webview.SnapshotFormat.jpeg
	} else {
		webview.SnapshotFormat.png
	}
	bytes := h.backend.capture_snapshot(window_id, webview.SnapshotOptions{
		format:  fmt
		quality: inp.quality
		width:   inp.width
		height:  inp.height
	})!
	fmt_name := if fmt == .jpeg { 'jpeg' } else { 'png' }
	mime := if fmt == .jpeg { 'image/jpeg' } else { 'image/png' }
	return hosts.SnapshotPayload{
		format:    fmt_name
		mime_type: mime
		bytes_len: bytes.len
		data_b64:  base64.encode(bytes)
	}
}

// as_snapshot_host returns a `hosts.SnapshotHost` backed by this `WebviewBackend`.
pub fn (mut b WebviewBackend) as_snapshot_host() hosts.SnapshotHost {
	return WebviewSnapshotHost{
		backend: b
	}
}

// navigate validates against manifest/remote policy and navigates `window_id`.
pub fn (mut b WebviewBackend) navigate(window_id int, url string) ! {
	wv_cfg := b.build_webview_config(b.cfg.window_name, 800, 600)
	if !webview.check_navigation(url, wv_cfg) {
		return error('vulpi.runtime: navigation denied by policy for "${url}"')
	}
	b.mu.lock()
	view := b.views[window_id] or {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${window_id}')
	}
	b.mu.unlock()
	run_on_main_thread(fn [view, url] () ! {
		view.navigate(url)!
	})!
}

// load_html loads raw HTML into `window_id`.
pub fn (mut b WebviewBackend) load_html(window_id int, html string) ! {
	b.mu.lock()
	view := b.views[window_id] or {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${window_id}')
	}
	b.mu.unlock()
	run_on_main_thread(fn [view, html] () ! {
		webview.load_html(view, html)!
	})!
}

// window_state returns a snapshot of the `window.Window` state for `window_id`.
pub fn (mut b WebviewBackend) window_state(window_id int) !window.Window {
	b.mu.lock()
	defer { b.mu.unlock() }
	return b.windows[window_id] or {
		return error('vulpi.runtime: unknown window id ${window_id}')
	}
}

// open_count returns the number of currently open windows managed by this backend.
pub fn (mut b WebviewBackend) open_count() int {
	b.mu.lock()
	defer { b.mu.unlock() }
	return b.views.len
}

// register_asset registers a `vulpi://app/<path>` static or embedded asset.
pub fn (mut b WebviewBackend) register_asset(path string, data []u8, mime_type string) ! {
	webview.register_protocol_asset(path, data, mime_type)!
}

// put_binary stores a binary payload in the `vulpi://ipc-bin/` store tagged with
// the current active page generation (`IPC-9`). If `payload.id` is empty, a
// 128-bit CSPRNG hex identifier is generated (`SEC-9`).
pub fn (mut b WebviewBackend) put_binary(payload ipc.BinaryPayload) !string {
	mut id := payload.id.trim_space()
	if id == '' {
		id = ipc.generate_binary_id()!
	}
	b.mu.lock()
	mut min_gen := u64(0)
	for _, g in b.page_generations {
		if g > 0 && (min_gen == 0 || g < min_gen) {
			min_gen = g
		}
	}
	b.mu.unlock()
	if min_gen > 0 {
		return b.binary_store.put_for_generation(ipc.BinaryPayload{
			id:        id
			mime_type: payload.mime_type
			data:      payload.data
			headers:   payload.headers
		}, min_gen, false)
	}
	return b.binary_store.put(ipc.BinaryPayload{
		id:        id
		mime_type: payload.mime_type
		data:      payload.data
		headers:   payload.headers
	})
}

// put_binary_for_window stores a binary payload scoped to `window_id`'s current
// page generation for automatic cleanup on navigation (`IPC-9`).
pub fn (mut b WebviewBackend) put_binary_for_window(window_id int, payload ipc.BinaryPayload, one_shot bool) !string {
	target_id := b.resolve_window_id(window_id)!
	mut id := payload.id.trim_space()
	if id == '' {
		id = ipc.generate_binary_id()!
	}
	b.mu.lock()
	gen := b.page_generations[target_id] or { u64(1) }
	b.mu.unlock()
	return b.binary_store.put_for_generation(ipc.BinaryPayload{
		id:        id
		mime_type: payload.mime_type
		data:      payload.data
		headers:   payload.headers
	}, gen, one_shot)
}

// attach_lifecycle_app binds `app` so mobile lifecycle transitions (`on_pause`,
// `on_resume`, `on_low_memory`, `on_destroy`) emit `runtime.App` events and
// trigger `App.shutdown` without introducing extra `LifecycleState` variants.
pub fn (mut b WebviewBackend) attach_lifecycle_app(mut app App) {
	b.mu.lock()
	b.lifecycle_app = unsafe { &app }
	b.mu.unlock()
}

// is_mobile_paused reports whether the backend is currently in a mobile
// background/paused state from `on_mobile_lifecycle_event`.
pub fn (mut b WebviewBackend) is_mobile_paused() bool {
	b.mu.lock()
	defer { b.mu.unlock() }
	return b.mobile_paused
}

// mobile_lifecycle_handler returns the native lifecycle callback registered by
// `create_window_with` on Android and iOS; it updates this backend, not a copy.
pub fn (mut b WebviewBackend) mobile_lifecycle_handler() webview.MobileLifecycleCallback {
	mut b_ref := &b
	return fn [mut b_ref] (ev platform.MobileLifecycleEvent) {
		b_ref.on_mobile_lifecycle_event(ev)
	}
}

// on_mobile_lifecycle_event maps Android Activity and iOS UIApplication
// lifecycle transitions onto `App.emit` (`mobile:pause`, `mobile:resume`,
// `mobile:low_memory`, etc.) and `App.shutdown` on `.on_destroy`.
pub fn (mut b WebviewBackend) on_mobile_lifecycle_event(event platform.MobileLifecycleEvent) {
	b.mu.lock()
	match event {
		.on_pause, .on_stop { b.mobile_paused = true }
		.on_resume, .on_start { b.mobile_paused = false }
		else {}
	}
	mut app := unsafe { b.lifecycle_app }
	has_views := b.views.len > 0
	b.mu.unlock()

	event_name := platform.mobile_lifecycle_event_name(event)
	if has_views {
		b.emit_all(event_name, '{"event":"${event}"}') or {}
	}
	if app != unsafe { nil } {
		app.emit(event_name, '${event}') or {}
		if platform.mobile_lifecycle_should_shutdown(event) && app.is_running() {
			app.shutdown() or {}
		}
		return
	}
	if platform.mobile_lifecycle_should_shutdown(event) {
		b.mu.lock()
		ids := b.views.keys()
		b.mu.unlock()
		for id in ids {
			b.destroy_window(id) or {}
		}
	}
}

// run enters the native GUI event loop on the first open window and blocks
// until the last window closes (`exit_on_last_window_closed`).
pub fn (mut b WebviewBackend) run() ! {
	b.mu.lock()
	ids := b.views.keys()
	if ids.len == 0 {
		b.mu.unlock()
		return error('vulpi.runtime: no open window to run')
	}
	view := b.views[ids[0]] or {
		b.mu.unlock()
		return error('vulpi.runtime: missing primary view')
	}
	b.mu.unlock()
	b.ensure_darwin_terminate_hook()
	defer {
		b.run_cleanup_hooks()
	}
	webview.run_view(view)!
}
