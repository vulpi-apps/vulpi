// Module vulpi.webview provides system webview bindings for Vulpi.
//
// The system webview is the default: WebKitGTK 4.1 on Linux, WKWebView
// on macOS, and WebView2 on Windows. No browser engine is bundled.
//
// FFI boundary (all backends):
//   - Ownership: V owns the WebView value returned by `create`. Native
//     window and view handles are borrowed by the backend struct and are
//     released only by that backend (Linux: `close` destroys the GTK
//     window, which destroys the contained WebKit view). Callers must
//     never free native handles directly and must not copy a backend
//     value after creation.
//   - Thread affinity: every WebView method and `create` must run on the
//     main thread. GTK and WebKitGTK require all calls on the thread
//     that called `gtk_init_check`; Vulpi therefore never dispatches
//     webview calls from worker threads.
//   - String encoding: all strings crossing the FFI boundary are UTF-8.
//     V `string` values are passed as NUL-terminated UTF-8 via `.str`
//     (`&char`); native code must not retain those pointers after the
//     call returns, so backends copy by passing them only to C functions
//     that copy synchronously (gtk_window_set_title,
//     webkit_web_view_load_uri, webkit_web_view_evaluate_javascript).
//   - Errors: backends never abort on a missing display or a failed
//     native call. They return a typed error (see below) instead.
//
// JS bridge (see bridge_script_source):
//   - Injected at document start, it defines `window.__vulpi__` with
//     `invoke(command, args)`, `listen(event, callback)`, and
//     `emit(event, payload)`. `invoke` posts one JSON message through
//     `window.webkit.messageHandlers.vulpi`, the WebKitGTK script
//     message handler registered by the Linux backend.
//   - Wire format: every message is a JSON object
//     `{"id": "...", "command": "...", "payload": "..."}`. The `id`
//     correlates a response with its request, `command` names the
//     native handler, and `payload` is the string payload. This matches
//     `vulpi.ipc.Message` (`id` / `command` / `payload`).
//   - Native side: on Linux the WebKitUserContentManager signal
//     callback validates the frame envelope and passes the message
//     to `dispatch_bridge_message` in bridge.v. It checks
//     `vulpi.capabilities.PermissionSet.check` for the message
//     `command`, window, and origin, and only then calls
//     `Router.dispatch` in `vulpi.ipc`. A message whose capability
//     check fails is never dispatched; the bridge itself grants no
//     capability. Until `LinuxWebView.attach_bridge` supplies a
//     router, posted messages are dropped by a safe no-op.
//   - Response: WebKitGTK 2.40+ and WKWebView return synchronous replies to
//     postMessage. Queued work and other backends use bridge_response_script
//     to settle the same pending invoke promise.
module webview

import os
import vulpi.capabilities
import vulpi.ipc
import x.json2

// PageLoadPhase identifies the lifecycle phase of a main-frame navigation.
pub enum PageLoadPhase {
	// started means main-frame navigation or load has started.
	started
	// committed means the main-frame navigation committed and the page generation advanced.
	committed
	// finished means main-frame document loading completed.
	finished
}

// PageLoadEvent describes a main-frame navigation phase transition.
pub struct PageLoadEvent {
pub:
	// url is the URL associated with the load transition.
	url string
	// phase is the navigation lifecycle phase (`started`, `committed`, or `finished`).
	phase PageLoadPhase
	// generation is the monotonic per-webview page generation counter.
	generation u64
}

// page_load_failed_event is the bridge event emitted when a main-frame page load fails.
pub const page_load_failed_event = 'webview:load_failed'

// web_process_terminated_event is the bridge event emitted when the native web content process exits unexpectedly.
pub const web_process_terminated_event = 'webview:process_terminated'

// content_rules_status_event is the bridge event emitted when content rules finish compiling.
pub const content_rules_status_event = 'webview:content_rules_status'

// PageLoadErrorEvent describes a failed navigation or provisional load error.
pub struct PageLoadErrorEvent {
pub:
	// url is the failing URL.
	url string
	// error_message is the backend error description.
	error_message string
	// provisional is true if the failure happened before navigation committed.
	provisional bool
}

// WebProcessTerminatedEvent describes an unexpected termination of the web content process.
pub struct WebProcessTerminatedEvent {
pub:
	// reason describes why the web process terminated (e.g. crash, exceeded_memory, killed).
	reason string
}

// ContentRulesStatusEvent describes the asynchronous compilation outcome of content blocker rules.
pub struct ContentRulesStatusEvent {
pub:
	// ok is true when compilation succeeded.
	ok bool
	// error_message holds the failure reason when `ok` is false.
	error_message string
}

// NavigationPhase identifies when a navigation decision callback is invoked.
pub enum NavigationPhase {
	// request is the initial navigation policy check before network/scheme load.
	request
	// response is the response policy check once headers and frame kind are known.
	response
	// new_window is a popup / target=_blank creation check.
	new_window
}

// NavigationDecisionContext carries the URL, lifecycle phase, and frame kind
// to a `NavigationContextFilterFn`.
pub struct NavigationDecisionContext {
pub:
	// target_url is the destination URL being evaluated.
	target_url string
	// phase indicates whether this check is in the request, response, or new_window phase.
	phase NavigationPhase = .request
	// frame_kind reports whether the target frame is known to be main, child, or unknown.
	frame_kind NavFrameKind = .unknown
}

// NavigationContextFilterFn evaluates a `NavigationDecisionContext` and returns
// true to permit or false to deny the navigation.
pub type NavigationContextFilterFn = fn (ctx NavigationDecisionContext) bool

// GuardStatus reports which requested WebView security guards are active on
// the underlying native web engine.
pub struct GuardStatus {
pub:
	// disable_webrtc_active reports whether WebRTC peer connections were disabled.
	disable_webrtc_active bool
	// disable_preconnect_active reports whether speculative link preconnect was disabled.
	disable_preconnect_active bool
	// content_rules_active reports whether content blocker rules were installed.
	content_rules_active bool
}

// CspMode selects how Content-Security-Policy injection is applied.
pub enum CspMode {
	// default_policy injects `default_csp_header` when `Config.csp` is empty.
	default_policy
	// custom injects `Config.csp`.
	custom
	// disabled injects no Content-Security-Policy header or meta tag.
	disabled
}

// MonitorWorkArea describes a monitor's usable desktop work area in physical
// pixels, excluding OS taskbars, docks, or panels.
pub struct MonitorWorkArea {
pub:
	// x is the horizontal work area origin in physical pixels.
	x int
	// y is the vertical work area origin in physical pixels.
	y int
	// width is the usable work area width in physical pixels.
	width int
	// height is the usable work area height in physical pixels.
	height int
}

// NavigationFilterFn decides whether navigating to `target_url` is allowed
// (`is_main_frame` is true for top-level navigation and false for subframes/popups
// when frame target context is known).
pub type NavigationFilterFn = fn (target_url string, is_main_frame bool) bool

// Config configures a WebView created by `create`. Pass it explicitly
// or use V trailing-struct arguments such as `create(title: 'My app')`.
@[params]
pub struct Config {
pub:
	// title is the initial window title. It may be empty.
	title string = 'Vulpi'
	// width is the initial window width in pixels (1 to 16384).
	width int = 1024
	// height is the initial window height in pixels (1 to 16384).
	height int = 768
	// url is the initial URL to load. Empty means no initial navigation.
	url string
	// debug enables developer tooling where the backend supports it.
	debug bool
	// visible controls whether the window is initially visible (default true).
	visible bool = true
	// exit_on_last_window_closed terminates the event loop when the last
	// window closes (default true).
	exit_on_last_window_closed bool = true
	// max_payload_bytes caps incoming bridge message JSON size in bytes
	// before decoding (default 1 MiB).
	max_payload_bytes int = 1024 * 1024
	// allow_subframe_origins opts specific iframe origins into receiving
	// the injected bridge. Empty (default) injects top-frame only.
	allow_subframe_origins []string
	// navigation_allowlist lists explicitly permitted external URLs/origins
	// when `allow_remote_navigation` is enabled.
	navigation_allowlist []string
	// allow_remote_navigation permits top-level navigation to allowlisted
	// remote http(s) URLs. Defaults to false (deny external navigations).
	allow_remote_navigation bool
	// allow_insecure_http permits plain http:// for allowlisted non-loopback
	// hosts when `allow_remote_navigation` is enabled.
	allow_insecure_http bool
	// csp specifies an optional Content-Security-Policy header/meta string.
	csp string
	// user_data_folder overrides the Windows WebView2 user data directory.
	// Empty defaults to `%LOCALAPPDATA%\<app_id>\WebView2`.
	user_data_folder string
	// app_id identifies the application for WebView2 user data storage.
	app_id string = 'vulpi'
	// min_width sets an optional minimum window width in logical pixels (0 = unset).
	min_width int
	// min_height sets an optional minimum window height in logical pixels (0 = unset).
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
	// center centers the window on its monitor at creation when true.
	center bool
	// resizable controls whether the user may resize the window (default true).
	resizable bool = true
	// decorations controls whether OS titlebar and window borders are shown (default true).
	decorations bool = true
	// transparent requests a transparent window and webview surface where supported.
	transparent bool
	// always_on_top keeps the window above normal windows where supported.
	always_on_top bool
	// always_on_bottom keeps the window below normal windows where supported.
	always_on_bottom bool
	// maximized opens the window in maximized state when true.
	maximized bool
	// fullscreen opens the window in fullscreen mode when true.
	fullscreen bool
	// focused controls whether the window takes focus when initially shown (default true).
	focused bool = true
	// closable controls whether the window close button/action is enabled (default true).
	closable bool = true
	// minimizable controls whether the window minimize button/action is enabled (default true).
	minimizable bool = true
	// maximizable controls whether the window maximize button/action is enabled (default true).
	maximizable bool = true
	// custom_titlebar requests full-size client titlebar presentation where supported.
	custom_titlebar bool
	// parent_window optionally holds the native parent window handle (`GtkWindow*`, `NSWindow*`, `HWND`).
	parent_window voidptr = unsafe { nil }
	// drag_drop_enabled controls whether native OS file drag-and-drop interception
	// is active (default true).
	//   - `true`: Vulpi intercepts OS file drops natively on macOS, Linux, and
	//     Windows, delivering `FileDropEvent` with native filesystem paths while
	//     leaving in-page element dragging intact.
	//   - `false`: Vulpi disables its native file-drop interceptor without
	//     removing the web engine's own drag registrations, so standard HTML5
	//     `dragover` / `drop` events with `dataTransfer.files` work directly on
	//     macOS, Linux, and Windows, and in-page element dragging still works.
	drag_drop_enabled bool = true
	// autoplay controls whether audible media may play without a prior user
	// gesture (default false).
	//   - Linux (WebKitGTK): `false` uses `WEBKIT_AUTOPLAY_ALLOW_WITHOUT_SOUND`;
	//     `true` uses `WEBKIT_AUTOPLAY_ALLOW`.
	//   - macOS (WKWebView): `false` uses `WKAudiovisualMediaTypeAudio`;
	//     `true` uses `WKAudiovisualMediaTypeNone`.
	//   - Windows (WebView2): `false` keeps Chromium's default user-gesture
	//     policy for audible media; `true` passes
	//     `--autoplay-policy=no-user-gesture-required`.
	autoplay bool
	// element_fullscreen controls whether DOM `element.requestFullscreen()` is
	// permitted (default true on all desktop platforms).
	//   - Linux (WebKitGTK): maps to `webkit_settings_set_enable_fullscreen`.
	//   - macOS (WKWebView 12.3+): maps to `WKPreferences.elementFullscreenEnabled`.
	//   - Windows (WebView2): handles `ContainsFullScreenElementChanged` to
	//     enter/exit host window fullscreen when true, or exits element
	//     fullscreen when false.
	element_fullscreen bool = true
	// command_payload_limits optionally specifies initial per-command payload
	// byte limits (`command -> max_bytes`) mirrored into the page-side bridge
	// preflight check alongside `max_payload_bytes`.
	command_payload_limits map[string]int
	// automation enables WebDriver automation (`VULPI_WEBVIEW_AUTOMATION=1`).
	automation bool
	// custom_schemes lists additional custom URI schemes (e.g. `dezapp`, `asset`)
	// to register alongside `vulpi://`.
	custom_schemes []string
	// trusted_origins lists app-declared `https://` or loopback `http://`
	// origins (e.g. `http://127.0.0.1:8080`) whose documents the app controls,
	// such as a local sidecar server. For those documents the effective CSP
	// (`Config.csp` or `default_csp_header`) is installed as a meta policy at
	// document start, and `default_child_frame_block_rules_json()` is applied
	// when `content_rules_json` is empty. Empty (default) changes nothing.
	trusted_origins []string
	// content_rules_json optionally installs a WebKit Content Blocker JSON
	// rule list at webview creation time.
	content_rules_json string
	// disable_link_preconnect disables speculative `<link rel="preconnect">`
	// network hints where supported by the webview engine.
	disable_link_preconnect bool
	// disable_webrtc disables WebRTC peer-connection support where supported.
	disable_webrtc bool
	// navigation_filter optionally evaluates every navigation target before
	// built-in custom-scheme or `about:blank` allowances accept it.
	navigation_filter NavigationFilterFn = unsafe { nil }
	// min_engine_version is the oldest acceptable system web engine as a
	// dotted version (WebKitGTK `2.46.0`, WebView2 `130.0.0.0`, macOS OS
	// version `13.0.0`, Android WebView `130.0.0.0`, iOS `16.0.0`). Empty
	// selects the documented per-platform default floor
	// (`default_min_engine_version`); `0` disables the check.
	min_engine_version string
	// engine_policy selects what `create` does when the engine is older than
	// `min_engine_version`: warn (default), block_remote, or refuse.
	engine_policy EnginePolicy
	// permissions is the capability set that answers web content permission
	// requests (geolocation, camera, microphone, screen capture, notifications,
	// and similar). Empty (default) denies every request. A request is granted
	// only by an allow capability whose command is exactly
	// `webview.permission.<kind>` (see `PermissionKind.command`) and whose
	// scopes include the requesting page origin; a blanket `*` command never
	// grants a web permission. Currently enforced by the Linux backend.
	permissions capabilities.PermissionSet
	// permission_window is the window name matched against the `window` of
	// capabilities in `permissions` (default `main`).
	permission_window string = 'main'
	// require_sandbox makes `create` fail with `SandboxError` when the web
	// process sandbox is disabled (for example the
	// `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS` variable is set or `bwrap`
	// cannot create a user namespace). Default false: the condition is only
	// logged. Currently checked on Linux; elsewhere the engine is sandboxed.
	require_sandbox bool
	// status_bar configures initial mobile status-bar styling and edge-to-edge overlay mode.
	status_bar StatusBarConfig
	// url_schemes lists custom deep-link schemes accepted on mobile targets.
	url_schemes []string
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
	// bridge_main_frame_only restricts native bridge handler registration and script injection to the main frame (default true).
	bridge_main_frame_only bool = true
	// allowed_schemes lists additional app-registered URI schemes allowed by navigation policy.
	allowed_schemes []string
	// icon_path specifies an optional local filesystem path to the window icon.
	icon_path string
	// icon_rgba specifies an optional raw RGBA8888 pixel buffer (`icon_width * icon_height * 4` bytes) for the window icon.
	icon_rgba []u8
	// icon_width is the pixel width of `icon_rgba`.
	icon_width int
	// icon_height is the pixel height of `icon_rgba`.
	icon_height int
	// on_page_load receives main-frame navigation phase transitions (`started`, `committed`, `finished`).
	on_page_load ?fn (window_id int, ev PageLoadEvent)
	// on_page_load_error receives main-frame load failures (LIFE-2).
	on_page_load_error ?fn (window_id int, ev PageLoadErrorEvent)
	// on_web_process_terminated receives web content process termination notices (LIFE-2).
	on_web_process_terminated ?fn (window_id int, ev WebProcessTerminatedEvent)
	// show_fallback_timeout_ms optionally auto-shows a hidden (`visible: false`) window
	// after this many milliseconds if the page has not shown it yet (`0` = disabled).
	show_fallback_timeout_ms int
	// exit_on_dbus_close controls whether GLib terminates the process when the
	// Linux session D-Bus connection closes (default true; false keeps running).
	exit_on_dbus_close bool = true
	// on_webview_ready is invoked after native webview construction and bridge/guard
	// setup, strictly before the initial `navigate(cfg.url)` call (LIFE-6).
	on_webview_ready ?fn (window_id int, view voidptr)
	// content_rules_schemes lists schemes gated by `content_rules_json` compilation
	// (empty defaults to `custom_schemes` excluding `vulpi` and `ipc-bin`).
	content_rules_schemes []string
	// content_rules_identifier overrides the persistent content rule list name on macOS.
	content_rules_identifier string
	// content_rules_store_dir overrides the content rule store directory on macOS/Linux.
	content_rules_store_dir string
	// on_content_rules_compiled receives async content rule compilation outcomes.
	on_content_rules_compiled ?fn (window_id int, ok bool, err_msg string)
	// navigation_context_filter optionally evaluates navigation targets with phase and frame_kind context.
	navigation_context_filter NavigationContextFilterFn = unsafe { nil }
	// devtools_shortcut_enabled enables Ctrl+Shift+I / Cmd+Option+I when devtools are allowed (default true).
	devtools_shortcut_enabled bool = true
	// on_close_requested is invoked before closing a window; returning true vetoes the close.
	on_close_requested ?fn (window_id int) bool
	// graceful_signal_quit installs OS signal watchers to quit cleanly on SIGINT/SIGTERM/SIGHUP (default true).
	graceful_signal_quit bool = true
	// graceful_webdriver_quit quits the native main loop when a WebDriver `DELETE /session/:id` completes (default true).
	graceful_webdriver_quit bool = true
	// freeze_prototype freezes core JavaScript prototypes (`Object.prototype`,
	// `Array.prototype`, etc.) at document start to mitigate prototype pollution.
	freeze_prototype bool
	// title_bar_style selects macOS title bar style (`visible`, `transparent`, `overlay`).
	title_bar_style TitleBarStyle = .visible
	// hidden_title hides the native title text while keeping title bar controls (macOS).
	hidden_title bool
	// traffic_light_x sets optional macOS traffic light horizontal offset.
	traffic_light_x f64
	// traffic_light_y sets optional macOS traffic light vertical offset.
	traffic_light_y f64
	// has_traffic_light_position applies `traffic_light_x`/`traffic_light_y` at creation when true.
	has_traffic_light_position bool
	// background_color sets the initial native window and webview background color before first paint.
	background_color RgbaColor
	// content_protected excludes the window from screen capture where supported.
	content_protected bool
	// shadow controls whether OS window drop shadows are enabled (default true).
	shadow bool = true
	// has_shadow indicates whether `shadow` was explicitly configured.
	has_shadow bool
	// skip_taskbar hides the window from the OS taskbar where supported.
	skip_taskbar bool
	// visible_on_all_workspaces pins the window across all workspaces/Spaces where supported.
	visible_on_all_workspaces bool
	// effects configures native backdrop or vibrancy effects at creation time.
	effects WindowEffectsConfig
	// theme selects initial window color scheme (`system`, `light`, or `dark`).
	theme WindowTheme = .system
	// on_focus_changed receives native window focus/blur transitions.
	on_focus_changed ?fn (window_id int, focused bool)
	// on_scale_changed receives native DPI scale factor transitions.
	on_scale_changed ?fn (window_id int, scale f64, width int, height int)
	// on_theme_changed receives native system/window theme changes.
	on_theme_changed ?fn (window_id int, theme WindowTheme)
	// on_window_destroyed is invoked when the native window is destroyed.
	on_window_destroyed ?fn (window_id int)
	// zoom sets the initial webview page zoom scale factor (`0` = default 1.0, valid range 0.1..10.0).
	zoom f64
	// zoom_hotkeys_enabled enables Ctrl/Cmd +/-/0 zoom keyboard shortcuts (default true).
	zoom_hotkeys_enabled bool = true
	// user_agent optionally overrides the webview User-Agent header string.
	user_agent string
	// initialization_scripts lists JavaScript snippets executed at document start on
	// every navigation, strictly after `window.__vulpi__` is installed and frozen.
	initialization_scripts []InitScript
	// incognito creates an ephemeral non-persistent browser session that leaves no
	// cookies or site storage on disk after exit.
	incognito bool
	// data_directory overrides the persistent profile data directory (alias for `data_dir`).
	data_directory string
	// data_store_identifier selects an isolated persistent profile/data store identifier.
	data_store_identifier string
	// proxy_url routes webview page traffic through an HTTP/HTTPS/SOCKS proxy URL.
	proxy_url string
	// on_download intercepts `<a download>`, blob URL, and attachment downloads (#268).
	on_download ?DownloadHandlerFn
	// on_download_event observes download requested, progress, and finished events (#268).
	on_download_event ?DownloadEventFn
	// on_new_window answers `window.open` / `target=_blank` popup requests (#268).
	on_new_window ?NewWindowHandlerFn
}

// bridge_script_source is the JavaScript injected at document start by the
// platform backends. It defines `window.__vulpi__`:
//
//   - `invoke(command, args, options)` builds a message
//     `{"id": "...", "command": "...", "payload": "..."}`, posts its
//     JSON text through `window.webkit.messageHandlers.vulpi`, and
//     returns a Promise for the native result (supporting `timeoutMs`
//     and `AbortSignal`). `_resolve(id, result)` and `_reject(id, message)`
//     settle pending promises.
//   - `cancel(id)` sends `ipc.cancel` for an in-flight request or channel.
//   - `invokeBinary(command, bytes, mimeType, options)` encodes binary
//     payloads into a `BinaryEnvelope` (preserving optional `args` / `meta`
//     / `headers['X-Vulpi-Args']` / JSON `requestId` metadata, or a 3rd-arg
//     metadata object) and invokes `command`.
//   - `listen(event, callback)` registers a listener and returns a cleanup fn.
//   - `listenChannel(id, handlers)` subscribes to `channel:<id>:{data,end,error}`.
//   - `emit(event, payload)` dispatches events to listeners (used by both
//     local JS emitters, native-to-JS `bridge_emit_script`, and native menus).
//
// The script never evaluates arbitrary code: it contains no dynamic
// code execution and only posts the fixed-shape JSON message above.
// Native dispatch (the `Router` in `vulpi.ipc`) must be gated by a
// capability check before any command runs; see the module docs.
pub const bridge_script_source = '(function () {
  "use strict";
  if (window.__vulpi__) {
    return;
  }
  if (window !== window.top && !window.__vulpi_allow_subframe__) {
    return;
  }
  var __orig = typeof window.origin === "string" ? window.origin : "";
  var __proto = window.location && window.location.protocol ? window.location.protocol : "";
  var __href = window.location && window.location.href ? window.location.href : "";
  var __hasAndroid = !!(window.vulpiAndroid && typeof window.vulpiAndroid.postMessage === "function");
  var __isAndroidCustomTop = __hasAndroid && window === window.top && (__proto === "vulpi:" || (__proto !== "" && __proto !== "http:" && __proto !== "https:" && __proto !== "data:" && __proto !== "javascript:" && __proto !== "vbscript:" && __proto !== "blob:"));
  if ((__orig === "" || __orig === "null") && (window !== window.top || (__proto !== "file:" && __href !== "about:blank" && !__isAndroidCustomTop))) {
    return;
  }
  var nextId = 0;
  var listeners = Object.create(null);
  var pending = new Map();
  var maxPayloadBytes = (typeof window.__vulpi_max_payload_bytes__ === "number" && window.__vulpi_max_payload_bytes__ > 0) ? window.__vulpi_max_payload_bytes__ : 1048576;
  var capturedFrameToken = typeof window.__vulpi_frame_token__ === "string" ? window.__vulpi_frame_token__ : "";
  var commandLimits = Object.create(null);
  function applyCommandLimits(raw) {
    var next = Object.create(null);
    if (raw && typeof raw === "object") {
      for (var k in raw) {
        if (Object.prototype.hasOwnProperty.call(raw, k)) {
          var v = raw[k];
          if (typeof v === "number" && v > 0 && isFinite(v)) {
            next[k] = Math.floor(v);
          }
        }
      }
    }
    commandLimits = next;
  }
  applyCommandLimits(window.__vulpi_command_limits__);
  try { delete window.__vulpi_max_payload_bytes__; } catch (_e) {}
  try { delete window.__vulpi_command_limits__; } catch (_e) {}
  function limitForCommand(cmd) {
    if (typeof cmd === "string" && typeof commandLimits[cmd] === "number" && commandLimits[cmd] > 0) {
      return commandLimits[cmd];
    }
    return maxPayloadBytes;
  }
  function utf8ByteLength(str) {
    if (typeof TextEncoder === "function") {
      return new TextEncoder().encode(str).length;
    }
    var bytes = 0;
    for (var i = 0; i < str.length; i += 1) {
      var c = str.charCodeAt(i);
      if (c < 0x80) bytes += 1;
      else if (c < 0x800) bytes += 2;
      else if (c >= 0xd800 && c <= 0xdbff && i + 1 < str.length) {
        bytes += 4;
        i += 1;
      } else bytes += 3;
    }
    return bytes;
  }
  var limits = Object.freeze({
    maxPayloadBytes: maxPayloadBytes,
    forCommand: limitForCommand,
    get commandLimits() {
      return Object.freeze(Object.assign(Object.create(null), commandLimits));
    }
  });
  function takePending(id) {
    var entry = pending.get(id);
    if (!entry) return;
    pending.delete(id);
    if (entry.timer !== null) clearTimeout(entry.timer);
    if (entry.signal && typeof entry.signal.removeEventListener === "function") {
      try {
        entry.signal.removeEventListener("abort", entry.onAbort);
      } catch (_err) {
        // A custom signal must not prevent the promise from settling.
      }
    }
    return entry;
  }
  function resolveBridgeHandler() {
    var handlers = window.webkit && window.webkit.messageHandlers;
    var handler = handlers && handlers.vulpi;
    if (handler && typeof handler.postMessage === "function") {
      return handler;
    }
    if (window.vulpiAndroid && typeof window.vulpiAndroid.postMessage === "function") {
      return window.vulpiAndroid;
    }
    return null;
  }
  function postRaw(message) {
    var handler = resolveBridgeHandler();
    if (!handler) {
      throw new Error("vulpi: vulpi message handler is not available");
    }
    handler.postMessage(JSON.stringify(message));
  }
  function cancel(id) {
    if (typeof id !== "string" || id.length === 0) {
      return false;
    }
    var entry = takePending(id);
    if (entry) {
      entry.reject(new Error("vulpi: request cancelled"));
    }
    try {
      postRaw({ id: "cancel-" + id, command: "ipc.cancel", payload: id });
    } catch (_err) {
      return false;
    }
    return true;
  }
  function invoke(command, args) {
    if (typeof command !== "string" || command.length === 0) {
      throw new TypeError("vulpi: invoke requires a non-empty command string");
    }
    var opts = arguments.length > 2 && arguments[2] ? arguments[2] : {};
    var signal = opts.signal;
    if (signal && signal.aborted) {
      return Promise.reject(new Error("vulpi: request aborted"));
    }
    nextId += 1;
    var id = "vulpi-" + Date.now().toString(36) + "-" + nextId.toString(36);
    var payloadJson = typeof args === "string" ? JSON.stringify(args) : JSON.stringify(args === undefined ? null : args);
    var wire = "{\\"id\\":" + JSON.stringify(id) + ",\\"command\\":" + JSON.stringify(command) + ",\\"payload\\":" + payloadJson + "}";
    var effectiveLimit = limitForCommand(command);
    if (utf8ByteLength(wire) > effectiveLimit) {
      return Promise.reject(new Error("payload_too_large: message of " + utf8ByteLength(wire) + " bytes exceeds max_payload_bytes " + effectiveLimit));
    }
    var handler = resolveBridgeHandler();
    if (!handler) {
      throw new Error("vulpi: vulpi message handler is not available");
    }
    var promise = new Promise(function (resolve, reject) {
      var entry = { resolve: resolve, reject: reject, timer: null, signal: null };
      if (typeof opts.timeoutMs === "number" && opts.timeoutMs > 0) {
        entry.timer = setTimeout(function () {
          if (takePending(id)) {
            cancel(id);
            reject(new Error("vulpi: request timed out"));
          }
        }, opts.timeoutMs);
      }
      if (signal && typeof signal.addEventListener === "function") {
        entry.signal = signal;
        entry.onAbort = function () {
          if (pending.has(id)) cancel(id);
        };
        signal.addEventListener("abort", entry.onAbort, { once: true });
      }
      pending.set(id, entry);
    });
    try {
      var reply = handler.postMessage(wire);
      if (reply && typeof reply.then === "function") {
        reply.then(function (value) {
          // WebKit sends undefined when a worker will reply later.
          if (value === undefined) return;
          if (typeof value === "string" && value[0] === "+") {
            _resolve(id, value.slice(1));
          } else if (typeof value === "string" && value[0] === "-") {
            _reject(id, value.slice(1));
          } else {
            _reject(id, "vulpi: invalid native reply");
          }
        }, function (err) {
          _reject(id, err && err.message || err);
        });
      }
    } catch (err) {
      takePending(id);
      throw err;
    }
    return promise;
  }
  function toBase64(arr) {
    if (typeof Uint8Array.prototype.toBase64 === "function") {
      return Uint8Array.prototype.toBase64.call(arr);
    }
    var chunks = [];
    var i = 0;
    // Encode full triples directly into at most 64 KiB of ASCII scratch space.
    // Keep the final one or two bytes for btoa so only the tail gets padding.
    if (arr.length >= 1024 && typeof TextDecoder === "function") {
      var alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
      var decoder = new TextDecoder();
      var full = arr.length - arr.length % 3;
      var output = new Uint8Array(Math.min(full / 3, 16384) * 4);
      while (i < full) {
        var end = Math.min(full, i + 3 * 16384);
        var pos = 0;
        while (i < end) {
          var bits = (arr[i++] << 16) | (arr[i++] << 8) | arr[i++];
          output[pos++] = alphabet.charCodeAt(bits >>> 18);
          output[pos++] = alphabet.charCodeAt((bits >>> 12) & 63);
          output[pos++] = alphabet.charCodeAt((bits >>> 6) & 63);
          output[pos++] = alphabet.charCodeAt(bits & 63);
        }
        chunks.push(decoder.decode(output.subarray(0, pos)));
      }
    }
    // Keep apply calls small on older engines without TextDecoder.
    var chunkSize = 3 * 4096;
    for (; i < arr.length; i += chunkSize) {
      var chunk = arr.subarray(i, i + chunkSize);
      chunks.push(btoa(String.fromCharCode.apply(null, chunk)));
    }
    return chunks.join("");
  }
  function parseExpectedContentLength(headers) {
    if (!headers || typeof headers.get !== "function") {
      return null;
    }
    var encoding = headers.get("content-encoding");
    if (typeof encoding === "string") {
      var normEnc = encoding.trim().toLowerCase();
      if (normEnc.length > 0 && normEnc !== "identity") {
        return null;
      }
    }
    var raw = headers.get("content-length");
    if (typeof raw !== "string") {
      return null;
    }
    var trimmed = raw.trim();
    if (!/^\\d+$/.test(trimmed)) {
      return null;
    }
    var parsed = Number(trimmed);
    if (!Number.isSafeInteger(parsed) || parsed < 0) {
      return null;
    }
    return parsed;
  }
  function toUint8Chunk(value) {
    if (value instanceof Uint8Array) {
      return value;
    }
    return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  }
  function readResponseBytes(resp, caller) {
    var tag = typeof caller === "string" && caller.length > 0 ? caller : "readResponseBytes";
    var expectedLength = parseExpectedContentLength(resp && resp.headers);
    var body = resp && resp.body;
    if (!body || typeof body.getReader !== "function") {
      return resp.arrayBuffer().then(function (buf) {
        var bytes = new Uint8Array(buf);
        if (expectedLength !== null && bytes.byteLength < expectedLength) {
          throw new Error(tag + ": short binary response (expected " + expectedLength + " bytes, got " + bytes.byteLength + ")");
        }
        return bytes;
      });
    }
    var reader = body.getReader();
    function releaseReader() {
      try {
        reader.releaseLock();
      } catch (_releaseErr) {
        // Ignore lock release errors if stream errored or was already unlocked.
      }
    }
    if (expectedLength !== null) {
      var out = new Uint8Array(expectedLength);
      var offset = 0;
      function pumpFixed() {
        return reader.read().then(function (step) {
          if (step.done) {
            releaseReader();
            if (offset < expectedLength) {
              throw new Error(tag + ": short binary response (expected " + expectedLength + " bytes, got " + offset + ")");
            }
            return offset === out.byteLength ? out : out.subarray(0, offset);
          }
          if (step.value && step.value.byteLength > 0) {
            var chunk = toUint8Chunk(step.value);
            if (offset + chunk.byteLength > out.byteLength) {
              var nextCap = Math.max(out.byteLength * 2, offset + chunk.byteLength, 1);
              var grown = new Uint8Array(nextCap);
              grown.set(out.subarray(0, offset), 0);
              out = grown;
            }
            out.set(chunk, offset);
            offset += chunk.byteLength;
          }
          return pumpFixed();
        });
      }
      return pumpFixed().catch(function (err) {
        releaseReader();
        throw err;
      });
    }
    var chunks = [];
    var totalBytes = 0;
    function pumpDynamic() {
      return reader.read().then(function (step) {
        if (step.done) {
          releaseReader();
          if (chunks.length === 0) {
            return new Uint8Array(0);
          }
          if (chunks.length === 1) {
            return chunks[0];
          }
          var merged = new Uint8Array(totalBytes);
          var pos = 0;
          for (var i = 0; i < chunks.length; i += 1) {
            merged.set(chunks[i], pos);
            pos += chunks[i].byteLength;
          }
          return merged;
        }
        if (step.value && step.value.byteLength > 0) {
          var chunk = toUint8Chunk(step.value);
          chunks.push(chunk);
          totalBytes += chunk.byteLength;
        }
        return pumpDynamic();
      });
    }
    return pumpDynamic().catch(function (err) {
      releaseReader();
      throw err;
    });
  }
  function invokeBinary(command, bytes, mimeType, options) {
    if (typeof command !== "string" || command.length === 0) {
      throw new TypeError("vulpi: invokeBinary requires a non-empty command string");
    }
    var arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
    var effectiveLimit = limitForCommand(command);
    if (arr.length > effectiveLimit) {
      return Promise.reject(new Error("payload_too_large: binary payload of " + arr.length + " bytes exceeds maxPayloadBytes " + effectiveLimit));
    }
    var resolvedMime = "application/octet-stream";
    var opts = options && typeof options === "object" ? options : {};
    var meta = null;
    if (typeof mimeType === "string" && mimeType.length > 0) {
      resolvedMime = mimeType;
    } else if (mimeType && typeof mimeType === "object") {
      if (mimeType.args && typeof mimeType.args === "object") {
        meta = mimeType.args;
        opts = mimeType;
      } else {
        meta = mimeType;
      }
      if (typeof mimeType.mimeType === "string" && mimeType.mimeType.length > 0) {
        resolvedMime = mimeType.mimeType;
      }
    }
    var hdrs = opts.headers && typeof opts.headers === "object" ? opts.headers : {};
    if (!meta && opts.args && typeof opts.args === "object") {
      meta = opts.args;
    } else if (!meta && opts.meta && typeof opts.meta === "object") {
      meta = opts.meta;
    } else if (!meta && typeof hdrs["X-Vulpi-Args"] === "string") {
      try {
        meta = JSON.parse(hdrs["X-Vulpi-Args"]);
      } catch (_e) {
        meta = null;
      }
    } else if (!meta && typeof opts.requestId === "string" && opts.requestId.trim().charAt(0) === "{") {
      try {
        meta = JSON.parse(opts.requestId);
      } catch (_e) {
        meta = null;
      }
    }
    function buildEnvelope() {
      nextId += 1;
      var binId = "bin-" + Date.now().toString(36) + "-" + nextId.toString(36);
      var envelopeObj = {
        id: binId,
        mime_type: resolvedMime,
        total_bytes: arr.length,
        data_b64: toBase64(arr),
        headers: hdrs
      };
      if (meta && typeof meta === "object" && !Array.isArray(meta)) {
        for (var k in meta) {
          if (Object.prototype.hasOwnProperty.call(meta, k) && !(k in envelopeObj)) {
            envelopeObj[k] = meta[k];
          }
        }
        envelopeObj.args = meta;
      } else if (meta !== null) {
        envelopeObj.args = meta;
      }
      return envelopeObj;
    }
    function toAsciiJson(val) {
      return JSON.stringify(val).replace(/[\\u0080-\\uffff]/g, function (ch) {
        return "\\\\u" + ch.charCodeAt(0).toString(16).padStart(4, "0");
      });
    }
    function escapeAsciiHeader(str) {
      return String(str).replace(/[\\u0080-\\uffff]/g, function (ch) {
        return "\\\\u" + ch.charCodeAt(0).toString(16).padStart(4, "0");
      });
    }
    function fallbackInvoke() {
      return invoke(command, JSON.stringify(buildEnvelope()), opts);
    }
    var hasFrameToken = typeof window !== "undefined" && typeof window.__vulpi_frame_token__ === "string" && window.__vulpi_frame_token__.length > 0;
    var proto = (typeof window !== "undefined" && window.location && window.location.protocol) ? window.location.protocol : "";
    var isVulpiOrigin = proto === "vulpi:";
    var isHttpDevOrigin = hasFrameToken && (proto === "http:" || proto === "https:");
    if (typeof fetch === "function" && (isVulpiOrigin || isHttpDevOrigin)) {
      var reqHeaders = {};
      for (var hk in hdrs) {
        if (Object.prototype.hasOwnProperty.call(hdrs, hk)) {
          reqHeaders[hk] = String(hdrs[hk]);
        }
      }
      reqHeaders["Content-Type"] = resolvedMime;
      if (meta !== null && !("X-Vulpi-Args" in reqHeaders) && !("x-vulpi-args" in reqHeaders)) {
        reqHeaders["X-Vulpi-Args"] = toAsciiJson(meta);
      } else if ("X-Vulpi-Args" in reqHeaders) {
        reqHeaders["X-Vulpi-Args"] = escapeAsciiHeader(reqHeaders["X-Vulpi-Args"]);
      } else if ("x-vulpi-args" in reqHeaders) {
        reqHeaders["x-vulpi-args"] = escapeAsciiHeader(reqHeaders["x-vulpi-args"]);
      }
      if (hasFrameToken && !("X-Vulpi-Frame-Token" in reqHeaders) && !("x-vulpi-frame-token" in reqHeaders)) {
        reqHeaders["X-Vulpi-Frame-Token"] = window.__vulpi_frame_token__;
      }
      var fetchInit = {
        method: "POST",
        headers: reqHeaders,
        body: arr
      };
      if (opts.signal) {
        fetchInit.signal = opts.signal;
      }
      return fetch("vulpi://ipc-bin/__invoke/" + encodeURIComponent(command), fetchInit).then(function (resp) {
        var errCode = (resp.headers && resp.headers.get("X-Vulpi-Error-Code")) || "";
        if (resp.status === 501 && errCode === "not_binary_handler") {
          return fallbackInvoke();
        }
        if (resp.status === 404) {
          return resp.text().then(function (msg) {
            throw new Error(msg || "vulpi: unknown binary command");
          });
        }
        if (!resp.ok) {
          return resp.text().then(function (msg) {
            throw new Error(msg || ("vulpi: binary invoke failed (" + resp.status + ")"));
          });
        }
        var ct = (resp.headers && resp.headers.get("Content-Type")) || "";
        if (ct.indexOf("application/json") !== -1 || ct.indexOf("text/") !== -1) {
          return resp.text();
        }
        return readResponseBytes(resp, "invokeBinary(" + command + ")");
      });
    }
    return fallbackInvoke();
  }
  function _resolve(id, result) {
    var entry = takePending(id);
    if (!entry) {
      return false;
    }
    entry.resolve(result);
    return true;
  }
  function _reject(id, message) {
    var entry = takePending(id);
    if (!entry) {
      return false;
    }
    entry.reject(new Error(String(message)));
    return true;
  }
  function listen(event, callback) {
    if (typeof event !== "string" || event.length === 0) {
      throw new TypeError("vulpi: listen requires a non-empty event string");
    }
    if (typeof callback !== "function") {
      throw new TypeError("vulpi: listen requires a callback function");
    }
    if (!listeners[event]) {
      listeners[event] = [];
    }
    listeners[event].push(callback);
    var active = true;
    return function cleanup() {
      if (!active) {
        return;
      }
      active = false;
      var list = listeners[event] || [];
      var index = list.indexOf(callback);
      if (index >= 0) {
        list.splice(index, 1);
      }
      if (list.length === 0) {
        delete listeners[event];
      }
    };
  }
  function listenChannel(id, handlers) {
    var opts = handlers || {};
    var stopOnError = opts.stopOnError === true;
    var closed = false;
    var unsubs = [];
    function closeChannel() {
      if (closed) {
        return;
      }
      closed = true;
      for (var i = 0; i < unsubs.length; i += 1) {
        unsubs[i]();
      }
    }
    function wrapChannelHandler(fn) {
      return function (payload) {
        if (closed) {
          return;
        }
        try {
          return fn(payload);
        } catch (err) {
          if (stopOnError) {
            closeChannel();
            try {
              postRaw({ id: "cancel-" + id, command: "ipc.cancel", payload: id });
            } catch (_cancelErr) {
              // Best-effort native channel cancel notification.
            }
          }
          if (typeof opts.onUnhandledError === "function") {
            try {
              opts.onUnhandledError(err);
            } catch (_cbErr) {
              // Ignore secondary errors in user error callback.
            }
          }
          var thrown = err;
          if (typeof queueMicrotask === "function") {
            queueMicrotask(function () {
              throw thrown;
            });
          } else {
            setTimeout(function () {
              throw thrown;
            }, 0);
          }
        }
      };
    }
    if (typeof opts.onData === "function") {
      unsubs.push(listen("channel:" + id + ":data", wrapChannelHandler(opts.onData)));
    }
    var onEndWrapped = typeof opts.onEnd === "function" ? wrapChannelHandler(opts.onEnd) : null;
    unsubs.push(listen("channel:" + id + ":end", function (payload) {
      if (closed) {
        return;
      }
      if (onEndWrapped) {
        onEndWrapped(payload);
      }
      closeChannel();
    }));
    var onErrorWrapped = typeof opts.onError === "function" ? wrapChannelHandler(opts.onError) : null;
    unsubs.push(listen("channel:" + id + ":error", function (payload) {
      if (closed) {
        return;
      }
      if (onErrorWrapped) {
        onErrorWrapped(payload);
      }
      closeChannel();
    }));
    return closeChannel;
  }
  function emit(event, payload) {
    var current = listeners[event];
    if (!current) return 0;
    var list = current.slice();
    for (var i = 0; i < list.length; i += 1) {
      try {
        list[i](payload);
      } catch (err) {
        var thrown = err;
        if (typeof queueMicrotask === "function") {
          queueMicrotask(function () {
            throw thrown;
          });
        } else {
          setTimeout(function () {
            throw thrown;
          }, 0);
        }
      }
    }
    return list.length;
  }
  function startEventStream() {
    if (typeof window === "undefined" || window.__vulpi_event_stream__ !== true) {
      return;
    }
    if (typeof fetch !== "function" || typeof TextDecoder !== "function") {
      return;
    }
    var hasTok = typeof window.__vulpi_frame_token__ === "string" && window.__vulpi_frame_token__.length > 0;
    var proto = (window.location && window.location.protocol) ? window.location.protocol : "";
    var okOrigin = proto === "vulpi:" || (hasTok && (proto === "http:" || proto === "https:"));
    if (!okOrigin || !hasTok) {
      return;
    }
    var hdrs = { "X-Vulpi-Frame-Token": window.__vulpi_frame_token__ };
    fetch("vulpi://ipc-bin/__events", { method: "GET", headers: hdrs }).then(function (resp) {
      if (!resp.ok || !resp.body || typeof resp.body.getReader !== "function") {
        return;
      }
      var reader = resp.body.getReader();
      var decoder = new TextDecoder();
      var buf = "";
      function dispatchLine(line) {
        if (!line) return;
        try {
          var frame = JSON.parse(line);
          if (frame && typeof frame.e === "string") {
            emit(frame.e, frame.p);
          }
        } catch (_parseErr) {
          // Ignore malformed event stream line.
        }
      }
      function pump() {
        return reader.read().then(function (chunk) {
          if (chunk.value) {
            buf += decoder.decode(chunk.value, { stream: !chunk.done });
            var nl = buf.indexOf("\\n");
            while (nl !== -1) {
              var line = buf.slice(0, nl);
              buf = buf.slice(nl + 1);
              dispatchLine(line);
              nl = buf.indexOf("\\n");
            }
          }
          if (chunk.done) {
            buf += decoder.decode();
            if (buf.length > 0) {
              dispatchLine(buf);
              buf = "";
            }
            return;
          }
          return pump();
        });
      }
      return pump();
    }).catch(function (_streamErr) {
      // Fall back silently to eval-based delivery if the stream closes.
    });
  }
  function installDragRegions() {
    if (typeof document === "undefined" || !document.addEventListener) {
      return;
    }
    var interactiveSelector = "a,button,input,select,textarea,label,summary,option,[role=\\"button\\"],[role=\\"link\\"],[role=\\"textbox\\"],[role=\\"checkbox\\"],[role=\\"radio\\"],[role=\\"switch\\"],[role=\\"slider\\"],[role=\\"tab\\"],[contenteditable=\\"\\"],[contenteditable=\\"true\\"],[data-vulpi-drag-region=\\"false\\"]";
    function findDragRegion(target) {
      if (!target || target.nodeType !== 1) return null;
      var el = target;
      while (el && el.nodeType === 1) {
        if (typeof el.matches === "function" && el.matches(interactiveSelector)) {
          return null;
        }
        if (el.hasAttribute && el.hasAttribute("data-vulpi-drag-region")) {
          if (el.getAttribute("data-vulpi-drag-region") === "false") {
            return null;
          }
          return el;
        }
        el = el.parentElement;
      }
      return null;
    }
    document.addEventListener("mousedown", function (e) {
      if (!e || e.button !== 0 || e.defaultPrevented) return;
      if (!findDragRegion(e.target)) return;
      if (e.detail === 2) {
        invoke("window.is_maximized", {}).then(function (raw) {
          var isMax = raw === true || String(raw).trim().toLowerCase() === "true";
          return invoke(isMax ? "window.unmaximize" : "window.maximize", {});
        }).catch(function () {});
        return;
      }
      if (e.detail === 1) {
        invoke("window.start_dragging", {}).catch(function () {});
      }
    });
  }
  var __bridgeObj = Object.freeze({
    invoke: invoke,
    invokeBinary: invokeBinary,
    readResponseBytes: readResponseBytes,
    cancel: cancel,
    listen: listen,
    listenChannel: listenChannel,
    emit: emit,
    limits: limits,
    frameToken: capturedFrameToken || (typeof window.__vulpi_frame_token__ === "string" ? window.__vulpi_frame_token__ : ""),
    _setCommandLimits: applyCommandLimits,
    _resolve: _resolve,
    _reject: _reject
  });
  try {
    Object.defineProperty(window, "__vulpi__", {
      value: __bridgeObj,
      writable: false,
      configurable: false,
      enumerable: true
    });
  } catch (_defErr) {
    window.__vulpi__ = __bridgeObj;
  }
  installDragRegions();
  startEventStream();
})();
'

// bridge_handler_name is the script message handler name registered
// for the JS bridge. JS posts through
// `window.webkit.messageHandlers.vulpi`, matching this name.
pub const bridge_handler_name = 'vulpi'

// bridge_script returns bridge_script_source, the document-start JS bridge.
// It is the single source for the script the Linux backend injects,
// so tests and backends never carry their own copy of the JS.
pub fn bridge_script() string {
	return bridge_script_source
}

// bridge_script_for_config returns `bridge_script_source` prefixed with the
// configured `maxPayloadBytes` limit and any per-command payload limits for
// `window.__vulpi__.limits`.
pub fn bridge_script_for_config(cfg Config) string {
	return bridge_script_for_config_and_limits(cfg, cfg.command_payload_limits)
}

// bridge_script_for_config_and_limits returns `bridge_script_source` prefixed
// with `maxPayloadBytes` and an optional map of per-command payload limits.
pub fn bridge_script_for_config_and_limits(cfg Config, command_limits map[string]int) string {
	limit := if cfg.max_payload_bytes > 0 {
		cfg.max_payload_bytes
	} else {
		ipc.default_max_message_bytes
	}
	mut prefix := 'window.__vulpi_max_payload_bytes__=${limit};\n'
	if command_limits.len > 0 {
		prefix += 'window.__vulpi_command_limits__=' + encode_command_limits_json(command_limits) +
			';\n'
	}
	if cfg.freeze_prototype {
		return prefix + bridge_script_source + '\n' + freeze_prototype_init_script
	}
	return prefix + bridge_script_source
}

// should_allow_open_panel decides whether an HTML `<input type="file">` open
// panel initiated by a frame should be permitted.
//
// Policy:
//   - Main frame (`is_main_frame == true`): always allowed.
//   - Child frame (`is_main_frame == false`): untrusted child frames (including
//     opaque/sandboxed origins `"null"` or `""`) are denied by default. A child
//     frame is allowed only when its origin is non-opaque and either matches
//     the top-level document origin (`cfg.url`), is listed in
//     `cfg.trusted_origins`, or is explicitly opted in via
//     `cfg.allow_subframe_origins` (when `bridge_main_frame_only` is false).
pub fn should_allow_open_panel(is_main_frame bool, frame_origin string, cfg Config) bool {
	if is_main_frame {
		return true
	}
	orig := frame_origin.trim_space()
	if orig == '' || orig.to_lower() == 'null' {
		return false
	}
	top_origin := extract_origin(cfg.url)
	if top_origin != '' && orig == top_origin {
		return true
	}
	for trusted in cfg.trusted_origins {
		if trusted.trim_space() == orig {
			return true
		}
	}
	if !cfg.bridge_main_frame_only {
		for allowed in cfg.allow_subframe_origins {
			if allowed.trim_space() == orig {
				return true
			}
		}
	}
	return false
}

// csp_mode returns the effective `CspMode` for `cfg`.
pub fn csp_mode(cfg Config) CspMode {
	if cfg.csp_disabled {
		return .disabled
	}
	if cfg.csp.trim_space() != '' {
		return .custom
	}
	return .default_policy
}

// WebView is a system webview instance.
//
// All methods must be called on the main thread (see module docs) and
// return an error instead of panicking on backend failure.
pub interface WebView {
	// navigate loads `url` (UTF-8, http/https/file/about/vulpi schemes only).
	navigate(url string) !
	// eval evaluates `js` (UTF-8, non-empty) in the current page.
	eval(js string) !
	// set_title sets the window title to `title` (UTF-8).
	set_title(title string) !
	// set_menu installs or clears the native application menu.
	set_menu(items []MenuItem) !
	// show_context_menu requests a native popup at the pointer.
	show_context_menu(items []MenuItem) !
}

// BridgeHost is an optional sub-interface implemented by backends that
// support attaching an IPC router and capability set without `$if` casts.
pub interface BridgeHost {
mut:
	// attach_bridge binds `router` and `perms` for `window` at `origin`.
	attach_bridge(mut router ipc.Router, perms capabilities.PermissionSet, window string, origin string)
}

// ClosableWebView is an optional sub-interface implemented by backends that
// support explicit window/view teardown.
pub interface ClosableWebView {
mut:
	// close releases native handles and decrements the window refcount.
	close()
}

// RunnableWebView is an optional sub-interface implemented by backends that
// host a blocking GUI event loop.
pub interface RunnableWebView {
	// run enters the platform event loop until the last window closes.
	run()
}

// HtmlLoader is an optional sub-interface implemented by backends that
// support loading raw HTML documents directly (`load_html`).
pub interface HtmlLoader {
	// load_html loads an in-memory HTML document into the webview.
	load_html(html string) !
}

// EvalResultHost is an optional sub-interface implemented by backends that
// support returning JavaScript evaluation results asynchronously.
pub interface EvalResultHost {
	// eval_result evaluates `js` and delivers the result or error to `cb`.
	eval_result(js string, cb EvalCallback) !
}

// WindowSize holds physical pixel dimensions of a window or viewport.
pub struct WindowSize {
pub:
	// width is the width in pixels.
	width int
	// height is the height in pixels.
	height int
}

// WindowPosition holds screen-space coordinates of a window outer origin.
pub struct WindowPosition {
pub:
	// x is the horizontal screen coordinate in pixels.
	x int
	// y is the vertical screen coordinate in pixels.
	y int
}

// MonitorPrimaryState distinguishes explicit primary/secondary monitor flags
// from OS backends (such as Wayland compositors) that do not report primary status.
pub enum MonitorPrimaryState {
	unknown
	primary
	secondary
}

// MonitorInfo describes an OS display monitor and its DPI scale factor.
pub struct MonitorInfo {
pub:
	// name is the OS display or connector name.
	name string
	// x is the horizontal monitor origin in pixels.
	x int
	// y is the vertical monitor origin in pixels.
	y int
	// width is the monitor width in pixels.
	width int
	// height is the monitor height in pixels.
	height int
	// scale_factor is the monitor DPI scale factor (`>= 1.0`).
	scale_factor f64 = 1.0
	// is_primary reports whether this monitor is the primary desktop display.
	is_primary bool
	// primary_state indicates whether primary status was explicitly reported or unknown.
	primary_state MonitorPrimaryState = .unknown
	// work_area is the usable monitor work area in physical pixels.
	work_area MonitorWorkArea
}

// WebViewUnminimizer is an optional sub-interface implemented by backends
// that support restoring a minimized window (`unminimize`).
pub interface WebViewUnminimizer {
	// unminimize restores a minimized (iconified) window.
	unminimize() !
}

// EventEmitterHost is an optional sub-interface implemented by backends
// that support pushing native events to `window.__vulpi__.emit`.
pub interface EventEmitterHost {
	// emit dispatches an event to JS listeners via `window.__vulpi__.emit`.
	emit(event string, payload_json string) !
}

// WindowControlHost is an optional sub-interface implemented by backends that
// support runtime window visibility, focus, bounds, maximize/minimize,
// fullscreen, and DPI scale control.
pub interface WindowControlHost {
	// set_title sets the native window title.
	set_title(title string) !
	// show displays the window.
	show() !
	// hide hides the window.
	hide() !
	// focus raises and focuses the window.
	focus() !
	// is_focused reports whether the window currently has OS focus.
	is_focused() !bool
	// set_size resizes the window using logical or physical coordinates.
	set_size(w int, h int, logical bool) !
	// set_position moves the window using logical or physical coordinates.
	set_position(x int, y int, logical bool) !
	// maximize maximizes the window.
	maximize() !
	// unmaximize restores a maximized window.
	unmaximize() !
	// minimize minimizes (iconifies) the window.
	minimize() !
	// is_maximized reports whether the window is maximized.
	is_maximized() !bool
	// is_minimized reports whether the window is minimized.
	is_minimized() !bool
	// is_fullscreen reports whether the window is fullscreen.
	is_fullscreen() !bool
	// set_fullscreen toggles fullscreen state.
	set_fullscreen(enabled bool) !
	// inner_size returns the viewport size in physical pixels.
	inner_size() !WindowSize
	// outer_size returns the outer window frame size in physical pixels.
	outer_size() !WindowSize
	// outer_position returns the outer window position in physical pixels.
	outer_position() !WindowPosition
	// scale_factor returns the window DPI scale factor.
	scale_factor() !f64
}

// MonitorHost is an optional sub-interface for querying OS displays.
pub interface MonitorHost {
	// available_monitors enumerates connected OS displays.
	available_monitors() ![]MonitorInfo
	// primary_monitor returns the primary OS display.
	primary_monitor() !MonitorInfo
}

// DevToolsHost is an optional sub-interface for opening WebView DevTools.
pub interface DevToolsHost {
	// open_devtools opens the browser developer inspector window.
	open_devtools() !
}

// DisplayBackendHost is an optional sub-interface reporting the active
// display server / platform backend (`x11`, `wayland`, `macos`, `windows`).
pub interface DisplayBackendHost {
	// gdk_backend returns `'x11'` or `'wayland'` on Linux (`'macos'`/`'windows'` elsewhere).
	gdk_backend() string
}

// ContentRuleHost is an optional sub-interface for installing WebKit Content
// Blocker rules (`WebKitUserContentFilterStore` / `WKContentRuleListStore` / WebView2).
pub interface ContentRuleHost {
	// install_content_rules compiles and activates `rules_json` on the webview.
	install_content_rules(rules_json string) !
}

// SnapshotFormat selects the encoded image output format for `capture_snapshot`.
pub enum SnapshotFormat {
	// png encodes a lossless PNG snapshot.
	png
	// jpeg encodes a JPEG snapshot with configurable quality.
	jpeg
}

// SnapshotOptions configures a native WebView viewport snapshot.
pub struct SnapshotOptions {
pub:
	// format selects PNG (default) or JPEG output encoding.
	format SnapshotFormat = .png
	// quality controls JPEG compression quality (`1..100`, default 90).
	quality int = 90
	// width optionally scales the snapshot width in pixels (`0` = native viewport width).
	width int
	// height optionally scales the snapshot height in pixels (`0` = native viewport height).
	height int
}

// SnapshotHost is an optional sub-interface implemented by backends that
// support capturing native viewport screenshots (`capture_snapshot`).
pub interface SnapshotHost {
	// capture_snapshot renders the live WebView viewport into encoded image bytes.
	capture_snapshot(opts SnapshotOptions) ![]u8
}

// NativeHandleProvider is an optional sub-interface implemented by backends
// that expose underlying OS window and webview handles.
pub interface NativeHandleProvider {
	// native_window_handle returns the borrowed native OS window handle (`GtkWindow*`, `NSWindow*`, `HWND`).
	native_window_handle() voidptr
	// native_webview_handle returns the borrowed native OS webview handle (`WebKitWebView*`, `WKWebView*`, `ICoreWebView2Controller*`).
	native_webview_handle() voidptr
}

// GuardStatusProvider is an optional sub-interface implemented by backends
// that report live webview security guard enforcement status.
pub interface GuardStatusProvider {
	// guard_status returns which security guards are active on this webview.
	guard_status() GuardStatus
}

// VisibilityProvider is an optional sub-interface implemented by backends
// that report live window visibility state.
pub interface VisibilityProvider {
	// is_visible reports whether the window is currently visible.
	is_visible() bool
}

// PageGenerationProvider is an optional sub-interface implemented by backends
// that track a monotonic main-frame page generation counter.
pub interface PageGenerationProvider {
	// page_generation returns the current main-frame navigation generation.
	page_generation() u64
}

// ContentSizeProvider is an optional sub-interface implemented by backends
// that expose the WebView content widget allocation separately from `inner_size()`.
pub interface ContentSizeProvider {
	// content_size returns the WebView content viewport size in physical pixels.
	content_size() !WindowSize
}

// WindowIcon specifies a window icon by local filesystem path or raw RGBA8888 pixels.
pub struct WindowIcon {
pub:
	// path is an optional local filesystem path to an image/icon file.
	path string
	// rgba is an optional raw RGBA8888 pixel buffer (`width * height * 4` bytes).
	rgba []u8
	// width is the pixel width of `rgba`.
	width int
	// height is the pixel height of `rgba`.
	height int
}

// validate checks that `icon` specifies either a valid path or valid RGBA dimensions.
pub fn (icon WindowIcon) validate() ! {
	if icon.path.contains('\0') {
		return InvalidConfigError{
			message: 'webview: window icon path must not contain null bytes'
		}
	}
	if icon.rgba.len > 0 {
		if icon.width <= 0 || icon.height <= 0 || icon.width > 4096 || icon.height > 4096
			|| i64(icon.width) * i64(icon.height) * 4 != i64(icon.rgba.len) {
			return InvalidConfigError{
				message: 'webview: invalid window icon RGBA dimensions'
			}
		}
		return
	}
	if icon.path.trim_space() == '' {
		return InvalidConfigError{
			message: 'webview: window icon requires either path or rgba pixel data'
		}
	}
}

// WindowOptionsHost is an optional sub-interface implemented by desktop backends
// for runtime native window chrome, stacking, constraint, icon, and centering setters.
// Platform or compositor operations that cannot be honored return `UnsupportedError`.
pub interface WindowOptionsHost {
	// set_decorations toggles OS window borders and titlebar.
	set_decorations(enabled bool) !
	// set_always_on_top pins or unpins the window above normal windows.
	set_always_on_top(enabled bool) !
	// set_always_on_bottom pins or unpins the window below normal windows.
	set_always_on_bottom(enabled bool) !
	// set_resizable toggles user window resizability.
	set_resizable(enabled bool) !
	// set_closable toggles whether the user may close the window via OS chrome.
	set_closable(enabled bool) !
	// set_minimizable toggles whether the window may be minimized via OS chrome.
	set_minimizable(enabled bool) !
	// set_maximizable toggles whether the window may be maximized via OS chrome.
	set_maximizable(enabled bool) !
	// set_min_size sets minimum window dimensions in logical pixels (0 clears an axis).
	set_min_size(w int, h int) !
	// set_max_size sets maximum window dimensions in logical pixels (0 clears an axis).
	set_max_size(w int, h int) !
	// set_icon updates the native window or application icon.
	set_icon(icon WindowIcon) !
	// center centers the window on its current or primary monitor work area.
	center() !
}

// UnsupportedError is returned on platforms without a webview backend,
// or when the native backend is unavailable at build time.
pub struct UnsupportedError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the UnsupportedError message (IError).
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// code returns 1 for UnsupportedError (IError).
pub fn (e UnsupportedError) code() int {
	return 1
}

// NoDisplayError is returned by `create` when no display is available,
// so headless processes fail gracefully instead of crashing in GTK.
pub struct NoDisplayError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the NoDisplayError message (IError).
pub fn (e NoDisplayError) msg() string {
	return e.message
}

// code returns 2 for NoDisplayError (IError).
pub fn (e NoDisplayError) code() int {
	return 2
}

// InvalidConfigError is returned when a Config or method argument is invalid.
pub struct InvalidConfigError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the InvalidConfigError message (IError).
pub fn (e InvalidConfigError) msg() string {
	return e.message
}

// code returns 3 for InvalidConfigError (IError).
pub fn (e InvalidConfigError) code() int {
	return 3
}

// BackendError is returned when a native backend call fails.
pub struct BackendError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the BackendError message (IError).
pub fn (e BackendError) msg() string {
	return e.message
}

// code returns 4 for BackendError (IError).
pub fn (e BackendError) code() int {
	return 4
}

// validate checks `cfg` and returns InvalidConfigError on bad input.
pub fn (cfg Config) validate() ! {
	if cfg.width < 1 || cfg.width > 16384 {
		return InvalidConfigError{
			message: 'webview: width must be between 1 and 16384, got ${cfg.width}'
		}
	}
	if cfg.height < 1 || cfg.height > 16384 {
		return InvalidConfigError{
			message: 'webview: height must be between 1 and 16384, got ${cfg.height}'
		}
	}
	if cfg.min_width < 0 || cfg.min_width > 16384 {
		return InvalidConfigError{
			message: 'webview: min_width must be between 0 and 16384, got ${cfg.min_width}'
		}
	}
	if cfg.min_height < 0 || cfg.min_height > 16384 {
		return InvalidConfigError{
			message: 'webview: min_height must be between 0 and 16384, got ${cfg.min_height}'
		}
	}
	if cfg.max_width < 0 || cfg.max_width > 16384 {
		return InvalidConfigError{
			message: 'webview: max_width must be between 0 and 16384, got ${cfg.max_width}'
		}
	}
	if cfg.max_height < 0 || cfg.max_height > 16384 {
		return InvalidConfigError{
			message: 'webview: max_height must be between 0 and 16384, got ${cfg.max_height}'
		}
	}
	if cfg.max_width > 0 && cfg.min_width > cfg.max_width {
		return InvalidConfigError{
			message: 'webview: min_width (${cfg.min_width}) exceeds max_width (${cfg.max_width})'
		}
	}
	if cfg.max_height > 0 && cfg.min_height > cfg.max_height {
		return InvalidConfigError{
			message: 'webview: min_height (${cfg.min_height}) exceeds max_height (${cfg.max_height})'
		}
	}
	if cfg.always_on_top && cfg.always_on_bottom {
		return InvalidConfigError{
			message: 'webview: always_on_top and always_on_bottom cannot both be true'
		}
	}
	if cfg.max_payload_bytes < 0 {
		return InvalidConfigError{
			message: 'webview: max_payload_bytes must be non-negative, got ${cfg.max_payload_bytes}'
		}
	}
	if cfg.show_fallback_timeout_ms < 0 {
		return InvalidConfigError{
			message: 'webview: show_fallback_timeout_ms must be non-negative, got ${cfg.show_fallback_timeout_ms}'
		}
	}
	for s in cfg.custom_schemes {
		if !is_valid_custom_scheme(s) && s.trim_space().to_lower() != 'vulpi' {
			return InvalidConfigError{
				message: 'webview: invalid custom_scheme "${s}"'
			}
		}
	}
	for s in cfg.content_rules_schemes {
		if !is_valid_custom_scheme(s) && s.trim_space().to_lower() != 'vulpi' {
			return InvalidConfigError{
				message: 'webview: invalid content_rules_scheme "${s}"'
			}
		}
	}
	if cfg.content_rules_identifier.contains('\0') || cfg.content_rules_store_dir.contains('\0') {
		return InvalidConfigError{
			message: 'webview: content rules identifier and store dir must not contain null bytes'
		}
	}
	for origin in cfg.trusted_origins {
		normalize_trusted_origin(origin) or {
			return InvalidConfigError{
				message: err.msg()
			}
		}
	}
	if cfg.content_rules_json.trim_space() != '' {
		parse_content_rules(cfg.content_rules_json) or {
			return InvalidConfigError{
				message: err.msg()
			}
		}
	}
	if cfg.min_engine_version.trim_space() != '' {
		parse_engine_version('', cfg.min_engine_version) or {
			return InvalidConfigError{
				message: 'webview: invalid min_engine_version "${cfg.min_engine_version}": ${err.msg()}'
			}
		}
	}
	if cfg.url != '' {
		validate_url_with_schemes(cfg.url, cfg.custom_schemes)!
	}
	validate_status_bar_config(cfg.status_bar)!
	for s in cfg.url_schemes {
		if !is_valid_custom_scheme(s) {
			return InvalidConfigError{
				message: 'webview: invalid url_scheme "${s}"'
			}
		}
	}
	for s in cfg.allowed_schemes {
		if !is_valid_allowed_scheme(s) {
			return InvalidConfigError{
				message: 'webview: invalid allowed_scheme "${s}"'
			}
		}
	}
	if cfg.data_dir.contains('\0') || cfg.cache_dir.contains('\0') || cfg.icon_path.contains('\0')
		|| cfg.data_directory.contains('\0') {
		return InvalidConfigError{
			message: 'webview: paths must not contain null bytes'
		}
	}
	if cfg.zoom != 0 {
		validate_zoom_factor(cfg.zoom)!
	}
	validate_user_agent(cfg.user_agent)!
	validate_proxy_url(cfg.proxy_url)!
	validate_data_store_identifier(cfg.data_store_identifier)!
	for s in cfg.initialization_scripts {
		validate_init_script(s)!
	}
	if cfg.icon_rgba.len > 0 {
		if cfg.icon_width <= 0 || cfg.icon_height <= 0 || cfg.icon_width > 4096
			|| cfg.icon_height > 4096
			|| i64(cfg.icon_width) * i64(cfg.icon_height) * 4 != i64(cfg.icon_rgba.len) {
			return InvalidConfigError{
				message: 'webview: invalid icon_rgba dimensions'
			}
		}
	} else if cfg.icon_width < 0 || cfg.icon_height < 0 {
		return InvalidConfigError{
			message: 'webview: invalid icon dimensions'
		}
	}
}

fn is_valid_allowed_scheme(scheme string) bool {
	s := scheme.trim_space().to_lower()
	if s == '' || s in ['javascript', 'data', 'vbscript', 'blob'] {
		return false
	}
	first := s[0]
	if !(first >= `a` && first <= `z`) {
		return false
	}
	for ch in s {
		ok := (ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `+` || ch == `-`
			|| ch == `.`
		if !ok {
			return false
		}
	}
	return true
}

// validate_url checks that `url` uses an allowed scheme (`http://`,
// `https://`, `file://`, `about:`, `vulpi://`, or a registered custom scheme).
pub fn validate_url(url string) ! {
	return validate_url_with_schemes(url, [])
}

// validate_url_with_schemes validates `url` against built-in safe schemes,
// `default_protocol_registry().registered_schemes()`, and `extra_schemes`.
pub fn validate_url_with_schemes(url string, extra_schemes []string) ! {
	if url.contains('\0') {
		return InvalidConfigError{
			message: 'webview: url must not contain null bytes'
		}
	}
	if url.starts_with('https://') || url.starts_with('http://') || url.starts_with('file://')
		|| url.starts_with('about:') || url.starts_with('vulpi://') {
		return
	}
	for s in extra_schemes {
		norm := s.trim_space().to_lower()
		if norm != '' && url.to_lower().starts_with('${norm}://') {
			return
		}
	}
	for s in default_protocol_registry().registered_schemes() {
		if s != '' && url.to_lower().starts_with('${s}://') {
			return
		}
	}
	return InvalidConfigError{
		message: 'webview: url must use http://, https://, file://, about: or registered custom scheme, got "${url}"'
	}
}

// has_display reports whether a display appears to be available.
// It checks DISPLAY first and then WAYLAND_DISPLAY, without touching GTK.
pub fn has_display() bool {
	if display := os.getenv_opt('DISPLAY') {
		if display.len > 0 {
			return true
		}
	}
	if wayland := os.getenv_opt('WAYLAND_DISPLAY') {
		if wayland.len > 0 {
			return true
		}
	}
	return false
}

// ensure_display returns NoDisplayError when no display is available.
pub fn ensure_display() ! {
	if !has_display() {
		return NoDisplayError{
			message: 'webview: no display available (DISPLAY and WAYLAND_DISPLAY are unset or empty)'
		}
	}
}

// unsupported_error builds an UnsupportedError for `platform`.
pub fn unsupported_error(platform string) UnsupportedError {
	return UnsupportedError{
		message: 'webview: unsupported platform "${platform}": no system webview backend available (Linux uses WebKitGTK 4.1, macOS WKWebView, Windows WebView2)'
	}
}

// create validates `cfg`, checks for a display, and creates a WebView
// using the platform backend. Use `create(title: 'My app', url: 'about:blank')`
// or `create(Config{...})`; omitted fields retain their defaults.
//
// Before any native window is built, `create` compares the system web engine
// version (see `engine_info`) with `cfg.min_engine_version` and applies
// `cfg.engine_policy`; `refuse` returns EngineTooOldError.
//
// On unsupported platforms it returns UnsupportedError. On Linux with
// no display it returns NoDisplayError before any GTK call, so it is
// safe to call from headless processes, CI, and tests.
pub fn create(cfg Config) !WebView {
	cfg.validate()!
	effective, warning := apply_engine_policy(cfg, engine_info())!
	if warning != '' {
		eprintln(warning)
	}
	record_main_thread(false)
	return create_backend(effective)
}

// attach_view_bridge attaches `router`, `perms`, `window`, and `origin`
// to `view` without requiring platform `$if` casting in callers.
pub fn attach_view_bridge(mut view WebView, mut router ipc.Router, perms capabilities.PermissionSet, window string, origin string) ! {
	$if linux {
		if mut view is LinuxWebView {
			view.attach_bridge(mut router, perms, window, origin)
			return
		}
	} $else $if darwin {
		if mut view is DarwinWebView {
			view.attach_bridge(mut router, perms, window, origin)
			return
		}
	} $else $if windows {
		if mut view is WindowsWebView {
			view.attach_bridge(mut router, perms, window, origin)
			return
		}
	} $else $if android {
		if mut view is AndroidWebView {
			view.attach_bridge(mut router, perms, window, origin)
			return
		}
	} $else $if ios {
		if mut view is IosWebView {
			view.attach_bridge(mut router, perms, window, origin)
			return
		}
	}
	return UnsupportedError{
		message: 'webview: backend does not implement BridgeHost'
	}
}

// run_view enters the platform event loop on `view`.
pub fn run_view(view WebView) ! {
	$if linux {
		if view is LinuxWebView {
			view.run()
			return
		}
	} $else $if darwin {
		if view is DarwinWebView {
			view.run()
			return
		}
	} $else $if windows {
		if view is WindowsWebView {
			view.run()
			return
		}
	} $else $if android {
		if view is AndroidWebView {
			view.run()
			return
		}
	} $else $if ios {
		if view is IosWebView {
			view.run()
			return
		}
	}
	return UnsupportedError{
		message: 'webview: backend does not implement RunnableWebView'
	}
}

// close_view closes `view` and releases its native resources.
pub fn close_view(mut view WebView) ! {
	$if linux {
		if mut view is LinuxWebView {
			view.close()
			return
		}
	} $else $if darwin {
		if mut view is DarwinWebView {
			view.close()
			return
		}
	} $else $if windows {
		if mut view is WindowsWebView {
			view.close()
			return
		}
	} $else $if android {
		if mut view is AndroidWebView {
			view.close()
			return
		}
	} $else $if ios {
		if mut view is IosWebView {
			view.close()
			return
		}
	}
	if mut view is ClosableWebView {
		view.close()
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement ClosableWebView'
	}
}

// load_html loads `html` directly into `view`.
pub fn load_html(view WebView, html string) ! {
	$if linux {
		if view is LinuxWebView {
			view.load_html(html)!
			return
		}
	} $else $if darwin {
		if view is DarwinWebView {
			view.load_html(html)!
			return
		}
	} $else $if windows {
		if view is WindowsWebView {
			view.load_html(html)!
			return
		}
	} $else $if android {
		if view is AndroidWebView {
			view.load_html(html)!
			return
		}
	} $else $if ios {
		if view is IosWebView {
			view.load_html(html)!
			return
		}
	}
	return UnsupportedError{
		message: 'webview: backend does not implement HtmlLoader'
	}
}

// eval_result evaluates `js` in `view` and passes the outcome to `cb`.
pub fn eval_result(view WebView, js string, cb EvalCallback) ! {
	$if linux {
		if view is LinuxWebView {
			view.eval_result(js, cb)!
			return
		}
	} $else $if darwin {
		if view is DarwinWebView {
			view.eval_result(js, cb)!
			return
		}
	} $else $if windows {
		if view is WindowsWebView {
			view.eval_result(js, cb)!
			return
		}
	} $else $if android {
		if view is AndroidWebView {
			view.eval_result(js, cb)!
			return
		}
	} $else $if ios {
		if view is IosWebView {
			view.eval_result(js, cb)!
			return
		}
	}
	return UnsupportedError{
		message: 'webview: backend does not implement EvalResultHost'
	}
}

// EventStreamHost is an optional interface implemented by backends that can
// deliver native-to-JS events over a non-script streaming channel (avoiding
// host script execution that consumes transient user activation).
pub interface EventStreamHost {
	// try_emit_stream writes one event frame over the active stream, returning
	// true if delivered and false if the caller should fall back to `eval`.
	try_emit_stream(event string, payload_json string, raw bool) !bool
}

// emit_event pushes a native-to-JS event via `window.__vulpi__.emit` (using
// `EventStreamHost` when connected to preserve transient user activation).
pub fn emit_event(view WebView, event string, payload_json string) ! {
	if event.trim_space() == '' {
		return InvalidConfigError{
			message: 'webview: emit_event requires a non-empty event name'
		}
	}
	if view is EventStreamHost {
		if view.try_emit_stream(event, payload_json, false)! {
			return
		}
	}
	view.eval(bridge_emit_script(event, payload_json))!
}

// emit_event_raw pushes a pre-serialized JSON payload to `window.__vulpi__.emit`
// without a redundant `json2.decode` + `json2.encode` roundtrip.
pub fn emit_event_raw(view WebView, event string, raw_json string) ! {
	if event.trim_space() == '' {
		return InvalidConfigError{
			message: 'webview: emit_event_raw requires a non-empty event name'
		}
	}
	if view is EventStreamHost {
		if view.try_emit_stream(event, raw_json, true)! {
			return
		}
	}
	view.eval(bridge_emit_raw_script(event, raw_json))!
}

// format_event_stream_line encodes one NDJSON event frame (`{"e":...,"p":...}\n`)
// for the `vulpi://ipc-bin/__events` non-script delivery stream.
pub fn format_event_stream_line(event string, payload_json string, raw bool) string {
	safe_event := sanitize_utf8_lossy(event)
	safe_payload := sanitize_utf8_lossy(payload_json)
	ev_json := json2.encode(safe_event)
	mut p_json := 'null'
	if raw {
		trimmed := safe_payload.trim_space()
		if trimmed != '' {
			p_json = trimmed
		}
	} else {
		trimmed := safe_payload.trim_space()
		if trimmed != '' {
			if decoded := json2.decode[json2.Any](trimmed) {
				p_json = json2.encode(decoded)
			} else {
				p_json = json2.encode(safe_payload)
			}
		}
	}
	return '{"e":${ev_json},"p":${p_json}}\n'
}

// enforce_webview_strict_guards verifies that all requested security guards in
// `cfg` are active in `guards` when `cfg.strict_guards` is true.
pub fn enforce_webview_strict_guards(cfg Config, guards GuardStatus, engine string) ! {
	if !cfg.strict_guards {
		return
	}
	if cfg.disable_link_preconnect && !guards.disable_preconnect_active {
		return BackendError{
			message: 'webview: strict_guards enabled but disable_link_preconnect is unsupported by ${engine}'
		}
	}
	if cfg.disable_webrtc && !guards.disable_webrtc_active {
		return BackendError{
			message: 'webview: strict_guards enabled but disable_webrtc is unsupported by ${engine}'
		}
	}
}

// set_view_title updates the native window title for `view`.
pub fn set_view_title(view WebView, title string) ! {
	view.set_title(title)!
}

// show_view displays the native window behind `view`.
pub fn show_view(view WebView) ! {
	if view is WindowControlHost {
		view.show()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// hide_view hides the native window behind `view`.
pub fn hide_view(view WebView) ! {
	if view is WindowControlHost {
		view.hide()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// focus_view focuses and raises the native window behind `view`.
pub fn focus_view(view WebView) ! {
	if view is WindowControlHost {
		view.focus()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// is_view_focused reports whether `view`'s window currently has focus.
pub fn is_view_focused(view WebView) !bool {
	if view is WindowControlHost {
		return view.is_focused()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// set_view_size resizes `view`'s window using logical or physical dimensions.
pub fn set_view_size(view WebView, w int, h int, logical bool) ! {
	if view is WindowControlHost {
		view.set_size(w, h, logical)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// set_view_position moves `view`'s window using logical or physical coordinates.
pub fn set_view_position(view WebView, x int, y int, logical bool) ! {
	if view is WindowControlHost {
		view.set_position(x, y, logical)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// maximize_view maximizes `view`'s window.
pub fn maximize_view(view WebView) ! {
	if view is WindowControlHost {
		view.maximize()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// unmaximize_view restores `view`'s window from maximized state.
pub fn unmaximize_view(view WebView) ! {
	if view is WindowControlHost {
		view.unmaximize()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// minimize_view minimizes (iconifies) `view`'s window.
pub fn minimize_view(view WebView) ! {
	if view is WindowControlHost {
		view.minimize()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// unminimize_view restores `view`'s window from minimized state.
pub fn unminimize_view(view WebView) ! {
	if view is WebViewUnminimizer {
		view.unminimize()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WebViewUnminimizer'
	}
}

// is_view_maximized reports whether `view`'s window is maximized.
pub fn is_view_maximized(view WebView) !bool {
	if view is WindowControlHost {
		return view.is_maximized()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// is_view_minimized reports whether `view`'s window is minimized.
pub fn is_view_minimized(view WebView) !bool {
	if view is WindowControlHost {
		return view.is_minimized()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// is_view_fullscreen reports whether `view`'s window is fullscreen.
pub fn is_view_fullscreen(view WebView) !bool {
	if view is WindowControlHost {
		return view.is_fullscreen()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// set_view_fullscreen toggles fullscreen state on `view`'s window.
pub fn set_view_fullscreen(view WebView, enabled bool) ! {
	if view is WindowControlHost {
		view.set_fullscreen(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// set_view_decorations toggles OS window borders and titlebar on `view`.
pub fn set_view_decorations(view WebView, enabled bool) ! {
	if view is WindowOptionsHost {
		view.set_decorations(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_always_on_top pins or unpins `view`'s window above normal windows.
pub fn set_view_always_on_top(view WebView, enabled bool) ! {
	if view is WindowOptionsHost {
		view.set_always_on_top(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_always_on_bottom pins or unpins `view`'s window below normal windows.
pub fn set_view_always_on_bottom(view WebView, enabled bool) ! {
	if view is WindowOptionsHost {
		view.set_always_on_bottom(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_resizable toggles user resizability on `view`'s window.
pub fn set_view_resizable(view WebView, enabled bool) ! {
	if view is WindowOptionsHost {
		view.set_resizable(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_closable toggles whether the user may close `view`'s window via OS chrome.
pub fn set_view_closable(view WebView, enabled bool) ! {
	if view is WindowOptionsHost {
		view.set_closable(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_minimizable toggles whether `view`'s window may be minimized via OS chrome.
pub fn set_view_minimizable(view WebView, enabled bool) ! {
	if view is WindowOptionsHost {
		view.set_minimizable(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_maximizable toggles whether `view`'s window may be maximized via OS chrome.
pub fn set_view_maximizable(view WebView, enabled bool) ! {
	if view is WindowOptionsHost {
		view.set_maximizable(enabled)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_min_size sets minimum logical dimensions on `view`'s window (0 clears an axis).
pub fn set_view_min_size(view WebView, w int, h int) ! {
	if view is WindowOptionsHost {
		view.set_min_size(w, h)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_max_size sets maximum logical dimensions on `view`'s window (0 clears an axis).
pub fn set_view_max_size(view WebView, w int, h int) ! {
	if view is WindowOptionsHost {
		view.set_max_size(w, h)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// set_view_icon updates the native window/application icon on `view`.
pub fn set_view_icon(view WebView, icon WindowIcon) ! {
	icon.validate()!
	if view is WindowOptionsHost {
		view.set_icon(icon)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// center_view centers `view`'s window on its monitor work area.
pub fn center_view(view WebView) ! {
	if view is WindowOptionsHost {
		view.center()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowOptionsHost'
	}
}

// view_inner_size returns `view`'s client/viewport size in physical pixels.
pub fn view_inner_size(view WebView) !WindowSize {
	if view is WindowControlHost {
		return view.inner_size()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// view_content_size returns `view`'s WebView content viewport size in physical pixels,
// falling back to `view_inner_size` when `ContentSizeProvider` is not implemented.
pub fn view_content_size(view WebView) !WindowSize {
	if view is ContentSizeProvider {
		return view.content_size()
	}
	return view_inner_size(view)
}

// view_outer_size returns `view`'s outer frame size in physical pixels.
pub fn view_outer_size(view WebView) !WindowSize {
	if view is WindowControlHost {
		return view.outer_size()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// view_outer_position returns `view`'s outer position in physical pixels.
pub fn view_outer_position(view WebView) !WindowPosition {
	if view is WindowControlHost {
		return view.outer_position()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// view_scale_factor returns `view`'s DPI scale factor.
pub fn view_scale_factor(view WebView) !f64 {
	if view is WindowControlHost {
		return view.scale_factor()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement WindowControlHost'
	}
}

// available_monitors enumerates connected OS displays through `view`.
pub fn available_monitors(view WebView) ![]MonitorInfo {
	if view is MonitorHost {
		return view.available_monitors()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement MonitorHost'
	}
}

// primary_monitor returns the primary OS display through `view`.
pub fn primary_monitor(view WebView) !MonitorInfo {
	if view is MonitorHost {
		return view.primary_monitor()
	}
	return UnsupportedError{
		message: 'webview: backend does not implement MonitorHost'
	}
}

// resolve_primary_monitor_info selects the primary monitor from `monitors`,
// returning `none` when no monitors exist and handling Wayland compositors
// that omit `is_primary` on a sole monitor by reporting `primary_state: .unknown`.
pub fn resolve_primary_monitor_info(monitors []MonitorInfo, is_wayland bool) ?MonitorInfo {
	if monitors.len == 0 {
		return none
	}
	for m in monitors {
		if m.is_primary || m.primary_state == .primary {
			return MonitorInfo{
				...m
				is_primary:    true
				primary_state: .primary
			}
		}
	}
	if monitors.len == 1 {
		m := monitors[0]
		return MonitorInfo{
			...m
			is_primary:    if is_wayland { true } else { m.is_primary }
			primary_state: .unknown
		}
	}
	return MonitorInfo{
		...monitors[0]
		primary_state: .unknown
	}
}

// primary_monitor_opt returns the primary OS display through `view`, returning
// `none` (not an error) when zero monitors are connected or unavailable.
pub fn primary_monitor_opt(view WebView) ?MonitorInfo {
	is_wl := gdk_backend(view) == 'wayland'
	if view is MonitorHost {
		mons := view.available_monitors() or { return none }
		if mons.len == 0 {
			return none
		}
		return resolve_primary_monitor_info(mons, is_wl)
	}
	return none
}

// open_devtools opens the developer inspector on `view`.
pub fn open_devtools(view WebView) ! {
	if view is DevToolsHost {
		view.open_devtools()!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement DevToolsHost'
	}
}

// gdk_backend reports the active display backend for `view` (`'x11'`,
// `'wayland'`, `'macos'`, or `'windows'`).
pub fn gdk_backend(view WebView) string {
	if view is DisplayBackendHost {
		return view.gdk_backend()
	}
	return platform_gdk_backend()
}

// install_content_rules compiles and installs a WebKit Content Blocker JSON
// rule list on `view`.
pub fn install_content_rules(view WebView, rules_json string) ! {
	if view is ContentRuleHost {
		view.install_content_rules(rules_json)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement ContentRuleHost'
	}
}

// validate_snapshot_options validates `opts` bounds and returns normalized options.
pub fn validate_snapshot_options(opts SnapshotOptions) !SnapshotOptions {
	if opts.quality < 1 || opts.quality > 100 {
		return InvalidConfigError{
			message: 'webview: snapshot quality must be between 1 and 100, got ${opts.quality}'
		}
	}
	if opts.width < 0 || opts.width > 16384 {
		return InvalidConfigError{
			message: 'webview: snapshot width must be between 0 and 16384, got ${opts.width}'
		}
	}
	if opts.height < 0 || opts.height > 16384 {
		return InvalidConfigError{
			message: 'webview: snapshot height must be between 0 and 16384, got ${opts.height}'
		}
	}
	return opts
}

// capture_snapshot captures a native screenshot of `view`'s current viewport
// as encoded PNG or JPEG bytes.
pub fn capture_snapshot(view WebView, opts SnapshotOptions) ![]u8 {
	clean := validate_snapshot_options(opts)!
	if view is SnapshotHost {
		return view.capture_snapshot(clean)
	}
	return UnsupportedError{
		message: 'webview: backend does not implement SnapshotHost'
	}
}

// native_window_handle returns the borrowed native OS window pointer for `view`,
// or `nil` when the backend does not implement `NativeHandleProvider`.
pub fn native_window_handle(view WebView) voidptr {
	if view is NativeHandleProvider {
		return view.native_window_handle()
	}
	return unsafe { nil }
}

// native_webview_handle returns the borrowed native OS webview pointer for `view`,
// or `nil` when the backend does not implement `NativeHandleProvider`.
pub fn native_webview_handle(view WebView) voidptr {
	if view is NativeHandleProvider {
		return view.native_webview_handle()
	}
	return unsafe { nil }
}

// view_guard_status returns the live `GuardStatus` reported by `view`,
// or a zero-value `GuardStatus` when unsupported.
pub fn view_guard_status(view WebView) GuardStatus {
	if view is GuardStatusProvider {
		return view.guard_status()
	}
	return GuardStatus{}
}

// is_view_visible reports whether `view`'s native window is currently visible.
pub fn is_view_visible(view WebView) bool {
	if view is VisibilityProvider {
		return view.is_visible()
	}
	return false
}

// view_page_generation returns the monotonic main-frame page generation counter
// for `view`, or `0` when unsupported.
pub fn view_page_generation(view WebView) u64 {
	if view is PageGenerationProvider {
		return view.page_generation()
	}
	return 0
}

// platform_gdk_backend detects the active display server backend without a
// live view handle (`'wayland'`, `'x11'`, or `'unknown'` on Linux, `'macos'`
// on Darwin, `'windows'` on Windows).
pub fn platform_gdk_backend() string {
	$if linux {
		info := detect_linux_session()
		return match info.backend {
			.wayland { 'wayland' }
			.x11, .xwayland { 'x11' }
			.unknown { 'unknown' }
		}
	} $else $if darwin {
		return 'macos'
	} $else $if windows {
		return 'windows'
	} $else $if android {
		return 'android'
	} $else $if ios {
		return 'ios'
	} $else {
		return 'unknown'
	}
}

// effective_app_id returns the normalized application identifier for `cfg`.
pub fn effective_app_id(cfg Config) string {
	trimmed := cfg.app_id.trim_space()
	return if trimmed != '' { trimmed } else { 'vulpi' }
}

// effective_content_rules_identifier returns the deterministic content blocker
// rule list identifier for `cfg` (`WEB-2`).
pub fn effective_content_rules_identifier(cfg Config) string {
	trimmed := cfg.content_rules_identifier.trim_space()
	if trimmed != '' {
		return trimmed
	}
	return '${effective_app_id(cfg)}-rules'
}

// effective_content_rules_schemes returns the schemes that should be gated by
// `content_rules_json` compilation (`WEB-1`). By default `vulpi` and `ipc-bin`
// are never gated unless explicitly listed in `cfg.content_rules_schemes`.
pub fn effective_content_rules_schemes(cfg Config) []string {
	mut seen := map[string]bool{}
	mut out := []string{}
	if cfg.content_rules_schemes.len > 0 {
		for s in cfg.content_rules_schemes {
			norm := s.trim_space().to_lower()
			if norm != '' && norm !in seen {
				seen[norm] = true
				out << norm
			}
		}
		return out
	}
	for s in cfg.custom_schemes {
		norm := s.trim_space().to_lower()
		if norm != '' && norm != 'vulpi' && norm != 'ipc-bin' && norm !in seen {
			seen[norm] = true
			out << norm
		}
	}
	return out
}

// merge_custom_schemes returns the deduplicated list of custom schemes starting
// with `'vulpi'`, followed by `cfg.custom_schemes` and registered registry schemes.
fn merge_custom_schemes(cfg Config) []string {
	mut seen := {
		'vulpi': true
	}
	mut out := ['vulpi']
	for s in cfg.custom_schemes {
		norm := s.trim_space().to_lower()
		if norm != '' && norm !in seen {
			seen[norm] = true
			out << norm
		}
	}
	for s in default_protocol_registry().registered_schemes() {
		if s != '' && s !in seen {
			seen[s] = true
			out << s
		}
	}
	return out
}

// automation_enabled reports whether WebDriver automation is enabled via
// `cfg.automation` or `VULPI_WEBVIEW_AUTOMATION=1` when `automation_allowed()` is true.
fn automation_enabled(cfg Config) bool {
	return automation_enabled_with_gate(cfg, automation_allowed(), os.getenv('VULPI_WEBVIEW_AUTOMATION'))
}

fn automation_enabled_with_gate(cfg Config, allow_automation bool, env_val string) bool {
	if !allow_automation {
		return false
	}
	if cfg.automation {
		return true
	}
	val := env_val.trim_space().to_lower()
	return val == '1' || val == 'true'
}

// untrusted_frame_navigation_filter blocks `vulpi://` and `asset://` from
// being navigated inside non-main child frames (`DOC-5`).
pub fn untrusted_frame_navigation_filter(target_url string, is_main_frame bool) bool {
	if !is_main_frame {
		lower := target_url.trim_space().to_lower()
		if lower.starts_with('vulpi://') || lower.starts_with('asset://') {
			return false
		}
	}
	return true
}

// untrusted_frame_defaults returns a hardened `Config` baseline for isolating
// untrusted child frames (`DOC-5`): strict CSP, top-frame-only bridge injection,
// empty subframe origin allowlist, WebRTC and link preconnect disabled, child
// frame third-party subresource blocker rules, and child-frame scheme blocking.
pub fn untrusted_frame_defaults() Config {
	return Config{
		csp:                     default_csp_header
		csp_disabled:            false
		bridge_main_frame_only:  true
		allow_subframe_origins:  []string{}
		disable_webrtc:          true
		disable_link_preconnect: true
		strict_guards:           true
		content_rules_json:      default_child_frame_block_rules_json()
		navigation_filter:       untrusted_frame_navigation_filter
	}
}

// with_untrusted_frame_defaults applies `untrusted_frame_defaults` security
// constraints on top of `base` while preserving window/app/URL metadata.
pub fn with_untrusted_frame_defaults(base Config) Config {
	return Config{
		...base
		csp:                     if base.csp.trim_space() != '' && !base.csp_disabled {
			base.csp
		} else {
			default_csp_header
		}
		csp_disabled:            false
		bridge_main_frame_only:  true
		allow_subframe_origins:  []string{}
		disable_webrtc:          true
		disable_link_preconnect: true
		strict_guards:           true
		content_rules_json:      if base.content_rules_json.trim_space() != '' {
			base.content_rules_json
		} else {
			default_child_frame_block_rules_json()
		}
		navigation_filter:       if base.navigation_filter != unsafe { nil } {
			base.navigation_filter
		} else {
			untrusted_frame_navigation_filter
		}
	}
}

// bridge_page_load_error_script builds a `window.__vulpi__.emit` script for `PageLoadErrorEvent`.
pub fn bridge_page_load_error_script(ev PageLoadErrorEvent) string {
	return bridge_emit_script(page_load_failed_event, json2.encode(ev))
}

// bridge_web_process_terminated_script builds a `window.__vulpi__.emit` script for `WebProcessTerminatedEvent`.
pub fn bridge_web_process_terminated_script(ev WebProcessTerminatedEvent) string {
	return bridge_emit_script(web_process_terminated_event, json2.encode(ev))
}

// bridge_content_rules_status_script builds a `window.__vulpi__.emit` script for `ContentRulesStatusEvent`.
pub fn bridge_content_rules_status_script(ev ContentRulesStatusEvent) string {
	return bridge_emit_script(content_rules_status_event, json2.encode(ev))
}

// check_navigation_with_context evaluates `ctx` against `cfg`, honoring
// `cfg.navigation_context_filter` (when set) before delegating to
// `check_navigation_frame`.
pub fn check_navigation_with_context(ctx NavigationDecisionContext, cfg Config) bool {
	if cfg.navigation_context_filter != unsafe { nil } && !cfg.navigation_context_filter(ctx) {
		return false
	}
	return check_navigation_frame(ctx.target_url, cfg, ctx.frame_kind == .main_frame)
}

// navigation_context_decision evaluates `ctx` against `cfg`, consulting
// `cfg.navigation_context_filter` with exact `phase` and `frame_kind` first,
// then applying `navigation_frame_decision`.
pub fn navigation_context_decision(ctx NavigationDecisionContext, cfg Config) NavVerdict {
	if cfg.navigation_context_filter != unsafe { nil } && !cfg.navigation_context_filter(ctx) {
		return .deny
	}
	return navigation_frame_decision(ctx.target_url, cfg, ctx.frame_kind)
}

// emit_window_moved_event formats and emits `window:moved` via `eval_fn`.
fn emit_window_moved_event(ctx &BridgeContext, x int, y int) {
	if ctx == unsafe { nil } || !ctx.enabled || ctx.native_closed || ctx.view == unsafe { nil }
		|| ctx.eval_script_fn == unsafe { nil } {
		return
	}
	script := bridge_emit_script('window:moved', '{"x":${x},"y":${y}}')
	ctx.eval_script_fn(ctx.view, script)
}

// emit_window_resized_event formats and emits `window:resized` via `eval_fn`.
fn emit_window_resized_event(ctx &BridgeContext, width int, height int) {
	if ctx == unsafe { nil } || !ctx.enabled || ctx.native_closed || ctx.view == unsafe { nil }
		|| ctx.eval_script_fn == unsafe { nil } {
		return
	}
	script := bridge_emit_script('window:resized', '{"width":${width},"height":${height}}')
	ctx.eval_script_fn(ctx.view, script)
}
