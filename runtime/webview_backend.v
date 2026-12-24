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
	// drag_drop_enabled controls whether drag-and-drop on the webview is enabled.
	drag_drop_enabled bool = true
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
	// on_emit_error receives asynchronous `emit_event` / `emit_event_raw` failures
	// marshaled from background worker threads.
	on_emit_error ?fn (window_id int, event string, err_msg string)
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
	next_channel_run_token           u64
	stale_channels                   map[string]bool
	stale_channel_order              []string
	page_generations                 map[int]u64
	views                            map[int]webview.WebView
	view_ids                         map[int]u64
	windows                          map[int]window.Window
	min_widths                       map[int]int
	min_heights                      map[int]int
	dropped_paths                    map[string][]string
	lifecycle_app                    &App = unsafe { nil }
	mobile_paused                    bool
	notification_wired               bool
	notification_focus_window_id     int
	ipc_bin_frame_token              string
	darwin_terminate_hook_registered bool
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
	mut reg := webview.default_protocol_registry()
	ar.install(mut reg, webview.default_asset_scheme) or {}
	reg.set_csp_disabled(cfg.csp_disabled)
	if !cfg.csp_disabled {
		if cfg.csp.trim_space() != '' {
			reg.set_csp(cfg.csp)
		} else if has_manifest && manifest.remote.csp.trim_space() != '' {
			reg.set_csp(manifest.remote.csp)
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
	if req.body.len > max_bytes {
		return ipc_bin_error_response(413, 'Payload Too Large', 'payload_too_large: binary payload of ${req.body.len} bytes exceeds max_payload_bytes ${max_bytes}',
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
	cleaned := capabilities.clean_grant_path(raw)!
	if os.exists(cleaned) {
		real := os.real_path(cleaned)
		if real != '' {
			return capabilities.clean_grant_path(real) or { cleaned }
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
		cleaned := capabilities.clean_grant_path(raw)!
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

// build_webview_config constructs a validated `webview.Config` by merging
// `WebviewBackendConfig` with any loaded `ManifestConfig` window/remote policy.
pub fn (b &WebviewBackend) build_webview_config(title string, width int, height int) webview.Config {
	eff_title, eff_width, eff_height := b.resolve_window_params(title, width, height)
	mut nav_list := b.cfg.navigation_allowlist.clone()
	mut allow_remote := b.cfg.allow_remote_navigation
	mut allow_http := b.cfg.allow_insecure_http
	mut csp := b.cfg.csp
	mut app_id := b.cfg.app_id
	mut target_url := b.cfg.url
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
		for wm in b.manifest_cfg.windows {
			if wm.id == b.cfg.window_name && target_url == '' && wm.url != '' {
				target_url = wm.url
			}
		}
	}
	effective_debug := webview.effective_debug_for_config(webview.Config{
		debug:                  b.cfg.debug
		allow_devtools_release: b.cfg.allow_devtools_release
	})
	return webview.Config{
		title:                      eff_title
		width:                      eff_width
		height:                     eff_height
		url:                        target_url
		debug:                      effective_debug
		visible:                    b.cfg.visible
		exit_on_last_window_closed: b.cfg.exit_on_last_window_closed
		max_payload_bytes:          b.cfg.max_payload_bytes
		allow_subframe_origins:     b.cfg.allow_subframe_origins
		navigation_allowlist:       nav_list
		allow_remote_navigation:    allow_remote
		allow_insecure_http:        allow_http
		csp:                        csp
		user_data_folder:           b.cfg.user_data_folder
		app_id:                     app_id
		min_width:                  b.cfg.min_width
		min_height:                 b.cfg.min_height
		resizable:                  b.cfg.resizable
		drag_drop_enabled:          b.cfg.drag_drop_enabled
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
		permission_window:          if b.cfg.permission_window != '' {
			b.cfg.permission_window
		} else {
			b.cfg.window_name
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
		icon_path:                  b.cfg.icon_path
		icon_rgba:                  b.cfg.icon_rgba.clone()
		icon_width:                 b.cfg.icon_width
		icon_height:                b.cfg.icon_height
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
	}
}

// create_window creates a `window.Window` state machine and a native
// `webview.WebView`, attaches the IPC bridge + permissions, and returns
// the assigned window ID.
pub fn (mut b WebviewBackend) create_window(title string, width int, height int) !int {
	eff_title, eff_width, eff_height := b.resolve_window_params(title, width, height)
	mut win := window.new_window(window.WindowConfig{
		title:     eff_title
		width:     eff_width
		height:    eff_height
		resizable: b.cfg.resizable
	})!
	if b.cfg.visible {
		win.show()!
	}
	b.mu.lock()
	perms := b.perms
	id := b.next_id
	b.next_id++
	b.mu.unlock()
	mut b_ref := b
	user_page_load := b.cfg.on_page_load
	user_ready := b.cfg.on_webview_ready
	window_name := b.cfg.window_name
	base_cfg := b.build_webview_config(eff_title, eff_width, eff_height)
	wv_cfg := webview.Config{
		...base_cfg
		on_webview_ready: fn [mut b_ref, id, user_ready, window_name] (native_id int, native_ptr voidptr) {
			if native_id > 0 {
				b_ref.mu.lock()
				b_ref.view_ids[id] = u64(native_id)
				b_ref.mu.unlock()
				mut preg := webview.default_protocol_registry()
				preg.register_webview_name(u64(native_id), window_name)
			}
			if cb := user_ready {
				cb(id, native_ptr)
			}
		}
		on_page_load:     fn [mut b_ref, id, user_page_load] (_win_id int, ev webview.PageLoadEvent) {
			b_ref.handle_page_load_event(id, ev, user_page_load)
		}
	}
	mut view := webview.create(wv_cfg)!
	origin := b.effective_origin(wv_cfg.url)
	webview.attach_view_bridge(mut view, mut b.router, perms, b.cfg.window_name,
		origin)!
	wv_name := b.cfg.window_name
	webview.set_file_drop_handler(mut view, fn [mut b_ref, wv_name] (ev webview.FileDropEvent) {
		if ev.kind == .drop && ev.paths.len > 0 {
			b_ref.record_dropped_paths(wv_name, ev.paths)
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
		webview.set_mobile_lifecycle_handler(fn [mut b_ref] (ev platform.MobileLifecycleEvent) {
			b_ref.on_mobile_lifecycle_event(ev)
		})
	} $else $if ios {
		if b.queue != unsafe { nil } {
			if mut view is webview.IosWebView {
				view.attach_async_queue(mut b.queue)
			}
		}
		webview.set_mobile_lifecycle_handler(fn [mut b_ref] (ev platform.MobileLifecycleEvent) {
			b_ref.on_mobile_lifecycle_event(ev)
		})
	}
	b.mu.lock()
	b.views[id] = view
	b.windows[id] = win
	b.page_generations[id] = 1
	b.min_widths[id] = b.cfg.min_width
	b.min_heights[id] = b.cfg.min_height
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
	}
	return id
}

// dispatch_notification_activated focuses the window before invoking the
// registered activation callback and emitting the activation event (`DESK-2`).
pub fn (mut b WebviewBackend) dispatch_notification_activated(ev webview.NotificationActivatedEvent) {
	b.focus_window(0) or {}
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

// destroy_window closes both the `window.Window` state and native `WebView`.
pub fn (mut b WebviewBackend) destroy_window(id int) ! {
	b.mu.lock()
	mut view := b.views[id] or {
		b.mu.unlock()
		return error('vulpi.runtime: unknown window id ${id}')
	}
	mut win := b.windows[id] or { window.Window{} }
	native_id := b.view_ids[id] or { u64(0) }
	b.views.delete(id)
	b.view_ids.delete(id)
	b.windows.delete(id)
	b.min_widths.delete(id)
	b.min_heights.delete(id)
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

fn encode_channel_event(channel_id string, event_name string, kind ipc.ChannelEventKind, seq u64, payload_json string) string {
	trimmed := payload_json.trim_space()
	mut payload := if trimmed == '' {
		json2.Any(json2.null)
	} else {
		json2.decode_standard[json2.Any](trimmed) or { json2.Any(payload_json) }
	}
	// A pre-wrapped frame owns its decoded map. Preserve any extra fields.
	if mut payload is map[string]json2.Any {
		if 'channel_id' in payload && 'kind' in payload
			&& ('payload' in payload || 'data' in payload || 'error' in payload) {
			if 'event' !in payload || payload['event'] or { json2.Any('') }.str() == '' {
				payload['event'] = json2.Any(event_name)
			}
			if p := payload['payload'] {
				if p is string {
					nested := p.trim_space()
					if nested.starts_with('{') || nested.starts_with('[') {
						if decoded := json2.decode_standard[json2.Any](nested) {
							payload['payload'] = decoded
						}
					}
				}
			}
			return json2.encode(payload)
		}
	}
	return json2.encode(ChannelEventFrame{
		channel_id: channel_id
		event:      event_name
		kind:       kind
		payload:    payload
		seq:        i64(seq)
	})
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
	b.mu.unlock()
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
// safely onto the UI main thread via `webview.dispatch_main`.
pub fn (mut b WebviewBackend) emit_channel(window_id int, channel_id string, kind ipc.ChannelEventKind, payload_json string) ! {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: emit_channel requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
	next_seq := b.next_channel_seq(target_id, channel_id, kind, 0)!
	event_name := ipc.channel_event_name(channel_id, kind)
	frame_json := encode_channel_event(channel_id, event_name, kind, next_seq, payload_json)
	b.emit_event(target_id, event_name, frame_json)!
}

// emit_channel_with_generation verifies the target page is still at
// `expected_generation` before emitting, failing with `err_stale_page` after navigation.
pub fn (mut b WebviewBackend) emit_channel_with_generation(window_id int, expected_generation u64, channel_id string, kind ipc.ChannelEventKind, payload_json string) ! {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: emit_channel_with_generation requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
	next_seq := b.next_channel_seq(target_id, channel_id, kind, expected_generation)!
	event_name := ipc.channel_event_name(channel_id, kind)
	frame_json := encode_channel_event(channel_id, event_name, kind, next_seq, payload_json)
	b.emit_event(target_id, event_name, frame_json)!
}

// emit_channel_raw pushes a pre-encoded JSON payload on `channel_id` without a
// redundant `json2.decode` + `json2.encode` roundtrip.
pub fn (mut b WebviewBackend) emit_channel_raw(window_id int, channel_id string, kind ipc.ChannelEventKind, raw_payload_json string) ! {
	if channel_id.trim_space() == '' {
		return error('vulpi.runtime: emit_channel_raw requires a non-empty channel_id')
	}
	target_id := b.resolve_window_id(window_id)!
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
	} else if trimmed.starts_with('{') || trimmed.starts_with('[') || trimmed.starts_with('"')
		|| trimmed == 'true' || trimmed == 'false' || trimmed == 'null'
		|| (trimmed[0] >= `0` && trimmed[0] <= `9`) || trimmed[0] == `-` {
		trimmed
	} else {
		json2.encode(raw_payload_json)
	}
	frame_json := '{"channel_id":${json2.encode(channel_id)},"event":${json2.encode(event_name)},"kind":"${kind_str}","payload":${payload_expr},"seq":${next_seq}}'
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
	next_seq := b.next_channel_seq(target_id, channel_id, .data, 0)!
	event_name := ipc.channel_event_name(channel_id, .data)
	b64 := base64.encode(data)
	frame_json := '{"channel_id":${json2.encode(channel_id)},"event":${json2.encode(event_name)},"kind":"bytes","seq":${next_seq},"data_b64":"${b64}"}'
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

// set_min_size updates the minimum allowed window dimensions for `window_id` (`DESK-10`).
pub fn (mut b WebviewBackend) set_min_size(window_id int, width int, height int) ! {
	if width < 0 || height < 0 {
		return error('vulpi.runtime: min_size dimensions must be non-negative')
	}
	target_id := b.resolve_window_id(window_id)!
	b.mu.lock()
	b.min_widths[target_id] = width
	b.min_heights[target_id] = height
	b.mu.unlock()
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
		mut b_ref := unsafe { b }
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
	mut self_ptr := b
	ads.set_channel_emitter(fn [mut self_ptr] (channel_id string, kind ipc.ChannelEventKind, payload_json string) {
		self_ptr.emit_channel(0, channel_id, kind, payload_json) or {}
	})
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
