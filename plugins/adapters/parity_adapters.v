// JS/V command parity adapters (`#259`) and channel ack / page event adapters (`#216`).
//
// Registers:
//   - `app.info`, `app.capabilities`, `app.renderer_capabilities`
//   - `localhost.url`
//   - `power.status`
//   - `connectivity.status`
//   - `oauth.start_pkce`, `oauth.await_callback`, `oauth.exchange_code`
//   - `ipc.channel_ack`, `event.emit`
module adapters

import json2
import net.urllib
import sync
import time
import vulpi.ipc
import vulpi.plugins.connectivity
import vulpi.plugins.http
import vulpi.plugins.localhost
import vulpi.plugins.oauth
import vulpi.plugins.osinfo
import vulpi.plugins.power

// command_app_info is the IPC command name for querying app metadata.
pub const command_app_info = 'app.info'

// command_app_capabilities is the IPC command name for capability discovery (`hasCapability()`).
pub const command_app_capabilities = 'app.capabilities'

// command_app_renderer_capabilities is the IPC command name for webview renderer capabilities.
pub const command_app_renderer_capabilities = 'app.renderer_capabilities'

// command_localhost_url is the IPC command name for querying the running loopback server URL.
pub const command_localhost_url = 'localhost.url'

// command_power_status is the IPC command name for querying normalized power/battery status.
pub const command_power_status = 'power.status'

// command_connectivity_status is the IPC command name for querying connectivity status.
pub const command_connectivity_status = 'connectivity.status'

// command_oauth_start_pkce is the IPC command name for starting an OAuth 2.0 PKCE session.
pub const command_oauth_start_pkce = 'oauth.start_pkce'

// command_oauth_await_callback is the IPC command name for awaiting a loopback OAuth callback.
pub const command_oauth_await_callback = 'oauth.await_callback'

// command_oauth_exchange_code is the IPC command name for exchanging an OAuth authorization code.
pub const command_oauth_exchange_code = 'oauth.exchange_code'

// command_ipc_channel_ack is the IPC command name for replenishing channel backpressure credits.
pub const command_ipc_channel_ack = 'ipc.channel_ack'

// command_event_emit is the IPC command name for capability-gated page-to-native and cross-window events.
pub const command_event_emit = 'event.emit'

// default_oauth_callback_timeout_ms is the default wait timeout for `oauth.await_callback`.
const default_oauth_callback_timeout_ms = 30000

// max_oauth_callback_timeout_ms bounds `oauth.await_callback` timeout requests.
const max_oauth_callback_timeout_ms = 300000

// AppInfoPayload is the JSON-serializable response for `app.info`.
pub struct AppInfoPayload {
pub:
	name           string
	version        string
	platform       string
	arch           string
	webview_engine string
}

// AppCapabilityEntry is a serialized capability rule returned by `app.capabilities`.
pub struct AppCapabilityEntry {
pub:
	window  string
	command string
	scopes  []string
	expires i64
}

// AppCapabilitiesPayload is the JSON-serializable response for `app.capabilities`.
pub struct AppCapabilitiesPayload {
pub:
	policy string = 'deny-by-default'
	allow  []AppCapabilityEntry
	deny   []AppCapabilityEntry
}

// RendererCapabilitiesPayload is the JSON-serializable response for `app.renderer_capabilities`.
pub struct RendererCapabilitiesPayload {
pub:
	kind                      string = 'system_webview'
	engine_name               string
	engine_version            string
	supports_custom_protocol  bool = true
	supports_per_frame_origin bool = true
	supports_devtools         bool = true
	available                 bool = true
}

// PowerStatusPayload is the JSON-serializable response for `power.status`.
pub struct PowerStatusPayload {
pub:
	source             string
	on_ac              bool
	on_battery         bool
	has_battery        bool
	battery_percent    int
	charging           bool
	thermal            string
	platform_supported bool
}

// OAuthPkceSessionPayload is the JSON-serializable response for `oauth.start_pkce`.
pub struct OAuthPkceSessionPayload {
pub:
	authorization_url     string
	url                   string
	redirect_uri          string
	state                 string
	code_verifier         string
	code_challenge        string
	code_challenge_method string
}

// ChannelAckInput parses JSON arguments for `ipc.channel_ack`.
pub struct ChannelAckInput {
pub:
	channel_id string
	id         string
	credits    int
	window     string
}

// ChannelAckResult is the JSON-serializable response for `ipc.channel_ack`.
pub struct ChannelAckResult {
pub:
	ok                bool
	channel_id        string
	credits           int
	available_credits int
	seq               u64
}

// BackpressurePolicy controls how `emit_channel_data_backpressured` reacts when credits reach 0.
pub enum BackpressurePolicy {
	fail
	drop
	wait
}

// PageEvent records an event emitted by a webview page via `event.emit`.
pub struct PageEvent {
pub:
	source_window string
	target_window string
	event         string
	payload       string
}

// PageEventListener observes page events delivered to V or another window.
pub type PageEventListener = fn (ev PageEvent)

// PageEventBus delivers capability-gated page events to V listeners and target windows.
@[heap]
pub struct PageEventBus {
mut:
	mu           sync.Mutex
	listeners    map[string][]PageEventListener
	window_sinks map[string]PageEventListener
}

// new_page_event_bus constructs an empty thread-safe `PageEventBus`.
pub fn new_page_event_bus() &PageEventBus {
	return &PageEventBus{}
}

// on_event registers a V listener for `event` (or `'*'` for all events).
pub fn (mut b PageEventBus) on_event(event string, cb PageEventListener) {
	b.mu.lock()
	defer { b.mu.unlock() }
	mut list := b.listeners[event] or { []PageEventListener{} }
	list << cb
	b.listeners[event] = list
}

// register_window_sink registers a delivery callback for events targeting `window`.
pub fn (mut b PageEventBus) register_window_sink(window string, cb PageEventListener) {
	b.mu.lock()
	defer { b.mu.unlock() }
	b.window_sinks[window] = cb
}

// dispatch delivers `ev` to matching V listeners and window sinks, returning delivery count.
pub fn (mut b PageEventBus) dispatch(ev PageEvent) int {
	b.mu.lock()
	mut targets := []PageEventListener{}
	if exact := b.listeners[ev.event] {
		targets << exact
	}
	if wild := b.listeners['*'] {
		targets << wild
	}
	if ev.target_window == '' || ev.target_window == '*' {
		for win, sink in b.window_sinks {
			if win != ev.source_window {
				targets << sink
			}
		}
	} else if sink := b.window_sinks[ev.target_window] {
		targets << sink
	}
	b.mu.unlock()

	for cb in targets {
		cb(ev)
	}
	return targets.len
}

// EventEmitResult is the JSON-serializable response for `event.emit`.
pub struct EventEmitResult {
pub:
	ok        bool
	delivered int
}

// set_app_info configures the metadata returned by `app.info`.
pub fn (a Adapters) set_app_info(name string, version string, webview_engine string) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if name.trim_space() != '' {
		st.app_name = name.trim_space()
	}
	if version.trim_space() != '' {
		st.app_version = version.trim_space()
	}
	if webview_engine.trim_space() != '' {
		st.webview_engine = webview_engine.trim_space()
	}
}

// set_renderer_capabilities overrides the descriptor returned by `app.renderer_capabilities`.
pub fn (a Adapters) set_renderer_capabilities(caps RendererCapabilitiesPayload) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.renderer_caps = caps
}

// set_event_bus binds a shared `PageEventBus` across windows and V listeners.
pub fn (a Adapters) set_event_bus(bus &PageEventBus) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.event_bus = unsafe { bus }
}

// event_bus returns the active `PageEventBus` attached to `a`.
pub fn (a Adapters) event_bus() &PageEventBus {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if isnil(st.event_bus) {
		st.event_bus = new_page_event_bus()
	}
	return st.event_bus
}

// bind_channel_owner records that `channel_id` belongs to `owner_window` so acks
// from other windows are rejected.
pub fn (a Adapters) bind_channel_owner(channel_id string, owner_window string) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.channel_owners[channel_id] = owner_window
}

// unbind_channel_owner removes ownership tracking for `channel_id`.
pub fn (a Adapters) unbind_channel_owner(channel_id string) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.channel_owners.delete(channel_id)
}

// open_channel opens a backpressure-tracked streaming channel on `router` owned by `a.window`.
pub fn (a Adapters) open_channel(mut router ipc.Router, channel_id string, window_size int) !&ipc.Channel {
	ch := router.open_channel(channel_id, window_size)!
	a.bind_channel_owner(channel_id, a.window)
	return ch
}

// emit_channel_data_backpressured consumes one credit from `router`'s channel
// and emits the data frame via `channel_emit`, enforcing `policy` when credits
// are exhausted (`.fail`, `.drop`, or `.wait` up to `timeout_ms`).
pub fn (a Adapters) emit_channel_data_backpressured(mut router ipc.Router, channel_id string, payload_json string, policy BackpressurePolicy, timeout_ms int) !bool {
	mut ch := router.get_channel(channel_id)!
	deadline := if timeout_ms > 0 {
		time.now().add(time.Duration(timeout_ms) * time.millisecond)
	} else {
		time.now().add(5000 * time.millisecond)
	}
	for {
		if _ := ch.send_data(payload_json) {
			mut st := a.state
			st.mu.lock()
			emitter := st.channel_emit
			st.mu.unlock()
			emitter(channel_id, .data, payload_json)
			return true
		} else {
			if ch.is_cancelled() || ch.is_closed() {
				return err
			}
			match policy {
				.fail {
					return err
				}
				.drop {
					return false
				}
				.wait {
					if time.now() >= deadline {
						return error('vulpi.plugins.adapters: channel "${channel_id}" backpressure wait timed out')
					}
					time.sleep(2 * time.millisecond)
				}
			}
		}
	}
	return false
}

// register_parity_adapters registers all JS/V parity and channel ack commands on `router`.
pub fn register_parity_adapters(mut router ipc.Router, a Adapters) {
	router.register(command_app_info, fn [a] (msg ipc.Message) !string {
		return a.handle_app_info(msg)!
	})
	router.register(command_app_capabilities, fn [a] (msg ipc.Message) !string {
		return a.handle_app_capabilities(msg)!
	})
	router.register(command_app_renderer_capabilities, fn [a] (msg ipc.Message) !string {
		return a.handle_app_renderer_capabilities(msg)!
	})
	router.register(command_localhost_url, fn [a] (msg ipc.Message) !string {
		return a.handle_localhost_url(msg)!
	})
	router.register(command_power_status, fn [a] (msg ipc.Message) !string {
		return a.handle_power_status(msg)!
	})
	router.register(command_connectivity_status, fn [a] (msg ipc.Message) !string {
		return a.handle_connectivity_status(msg)!
	})
	router.register(command_oauth_start_pkce, fn [a] (msg ipc.Message) !string {
		return a.handle_oauth_start_pkce(msg)!
	})
	router.register(command_oauth_await_callback, fn [a] (msg ipc.Message) !string {
		return a.handle_oauth_await_callback(msg)!
	})
	router.register(command_oauth_exchange_code, fn [a] (msg ipc.Message) !string {
		return a.handle_oauth_exchange_code(msg)!
	})
	mut rt := router
	router.register(command_ipc_channel_ack, fn [a, mut rt] (msg ipc.Message) !string {
		return a.handle_ipc_channel_ack(mut rt, msg)!
	})
	router.register(command_event_emit, fn [a] (msg ipc.Message) !string {
		return a.handle_event_emit(msg)!
	})
}

fn default_webview_engine_for_os(os_name string) string {
	return match os_name.to_lower() {
		'linux' { 'WebKitGTK' }
		'macos', 'darwin', 'ios' { 'WKWebView' }
		'windows' { 'WebView2' }
		'android' { 'Android WebView' }
		else { 'WebKitGTK' }
	}
}

// handle_app_info handles `app.info`.
pub fn (a Adapters) handle_app_info(_msg ipc.Message) !string {
	a.require_capability(command_app_info)!
	mut st := a.state
	st.mu.lock()
	name := if st.app_name != '' { st.app_name } else { st.app_id }
	version := if st.app_version != '' { st.app_version } else { '0.0.0' }
	engine := st.webview_engine
	st.mu.unlock()
	host_info := osinfo.info()
	resolved_engine := if engine != '' {
		engine
	} else {
		default_webview_engine_for_os(host_info.os_name)
	}
	return json2.encode(AppInfoPayload{
		name:           name
		version:        version
		platform:       host_info.os_name
		arch:           host_info.arch
		webview_engine: resolved_engine
	})
}

// handle_app_capabilities handles `app.capabilities`, returning the active
// deny-by-default allow and deny capability descriptors for `hasCapability()`.
pub fn (a Adapters) handle_app_capabilities(_msg ipc.Message) !string {
	a.require_capability(command_app_capabilities)!
	mut allow := []AppCapabilityEntry{cap: a.perms.allow.len}
	for cap in a.perms.allow {
		allow << AppCapabilityEntry{
			window:  cap.window
			command: cap.command
			scopes:  cap.scopes.clone()
			expires: cap.expires
		}
	}
	mut deny := []AppCapabilityEntry{cap: a.perms.deny.len}
	for cap in a.perms.deny {
		deny << AppCapabilityEntry{
			window:  cap.window
			command: cap.command
			scopes:  cap.scopes.clone()
			expires: cap.expires
		}
	}
	return json2.encode(AppCapabilitiesPayload{
		policy: 'deny-by-default'
		allow:  allow
		deny:   deny
	})
}

// handle_app_renderer_capabilities handles `app.renderer_capabilities`.
pub fn (a Adapters) handle_app_renderer_capabilities(_msg ipc.Message) !string {
	a.require_capability(command_app_renderer_capabilities)!
	mut st := a.state
	st.mu.lock()
	override := st.renderer_caps
	engine := st.webview_engine
	st.mu.unlock()
	if caps := override {
		return json2.encode(caps)
	}
	host_info := osinfo.info()
	resolved_engine := if engine != '' {
		engine
	} else {
		default_webview_engine_for_os(host_info.os_name)
	}
	return json2.encode(RendererCapabilitiesPayload{
		kind:                      'system_webview'
		engine_name:               resolved_engine
		engine_version:            'system'
		supports_custom_protocol:  true
		supports_per_frame_origin: true
		supports_devtools:         true
		available:                 true
	})
}

// handle_localhost_url handles `localhost.url`: returns the active loopback server URL.
pub fn (a Adapters) handle_localhost_url(_msg ipc.Message) !string {
	a.require_capability(command_localhost_url)!
	mut st := a.state
	st.mu.lock()
	mut srv := st.localhost_server
	st.mu.unlock()
	if isnil(srv) || !srv.is_running() {
		return error('vulpi.plugins.adapters: localhost server is not running')
	}
	return srv.base_url()
}

// handle_power_status handles `power.status`: returns normalized AC/battery status.
pub fn (a Adapters) handle_power_status(_msg ipc.Message) !string {
	a.require_capability(command_power_status)!
	got := power.info()
	on_ac := got.source == .ac || (!got.on_battery && got.platform_supported)
	charging := got.has_battery && !got.on_battery && got.battery_percent >= 0
		&& got.battery_percent < 100
	return json2.encode(PowerStatusPayload{
		source:             power.power_source_name(got.source)
		on_ac:              on_ac
		on_battery:         got.on_battery
		has_battery:        got.has_battery
		battery_percent:    got.battery_percent
		charging:           charging
		thermal:            power.thermal_state_name(got.thermal)
		platform_supported: got.platform_supported
	})
}

// handle_connectivity_status handles `connectivity.status`: returns online and interface state.
pub fn (a Adapters) handle_connectivity_status(_msg ipc.Message) !string {
	a.require_capability(command_connectivity_status)!
	got := connectivity.info()
	return json2.encode(ConnectivityPayload{
		status:            connectivity.online_status_name(got.status)
		online:            got.online
		has_default_route: got.has_default_route
		interfaces:        got.interfaces
		transport:         got.transport
	})
}

fn decode_localhost_start_input(raw string) !LocalhostStartInput {
	val := json2.decode[json2.Any](raw) or {
		return error('vulpi.plugins.adapters: invalid localhost.start JSON: ${err.msg()}')
	}
	if val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: localhost.start expects a JSON object')
	}
	obj := val.as_map()
	root_dir := pick_json_string(obj, ['root_dir', 'rootDir'])
	index_file_raw := pick_json_string(obj, ['index_file', 'indexFile'])
	callback_path_raw := pick_json_string(obj, ['callback_path', 'callbackPath'])
	port := pick_json_int(obj, ['port'], 0)
	return LocalhostStartInput{
		root_dir:      root_dir
		index_file:    if index_file_raw != '' { index_file_raw } else { 'index.html' }
		callback_path: if callback_path_raw != '' { callback_path_raw } else { '/callback' }
		port:          port
	}
}

fn pick_json_string(obj map[string]json2.Any, keys []string) string {
	for k in keys {
		if v := obj[k] {
			if v is string {
				return v
			}
		}
	}
	return ''
}

fn pick_json_int(obj map[string]json2.Any, keys []string, fallback int) int {
	for k in keys {
		if v := obj[k] {
			if v is int {
				return v
			}
			if v is i64 {
				return int(v)
			}
			if v is u64 {
				return int(v)
			}
			if v is f64 {
				return int(v)
			}
		}
	}
	return fallback
}

fn pick_json_string_array(obj map[string]json2.Any, keys []string) []string {
	for k in keys {
		if v := obj[k] {
			if v is []json2.Any {
				mut out := []string{cap: v.len}
				for item in v {
					s := item.str()
					if s != '' {
						out << s
					}
				}
				return out
			}
		}
	}
	return []string{}
}

// handle_oauth_start_pkce handles `oauth.start_pkce`: starts a PKCE S256 OAuth
// session and binds a loopback callback listener when no `redirect_uri` is provided.
pub fn (a Adapters) handle_oauth_start_pkce(msg ipc.Message) !string {
	a.require_capability(command_oauth_start_pkce)!
	val := json2.decode[json2.Any](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid oauth.start_pkce JSON: ${err.msg()}')
	}
	if val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: oauth.start_pkce expects a JSON object')
	}
	obj := val.as_map()
	client_id := pick_json_string(obj, ['client_id', 'clientId'])
	auth_endpoint := pick_json_string(obj, ['auth_endpoint', 'authorizationEndpoint',
		'authorization_endpoint'])
	token_endpoint_raw := pick_json_string(obj, ['token_endpoint', 'tokenEndpoint'])
	token_endpoint := if token_endpoint_raw != '' { token_endpoint_raw } else { auth_endpoint }
	scopes := pick_json_string_array(obj, ['scopes'])
	custom_state := pick_json_string(obj, ['state'])
	redirect_port := pick_json_int(obj, ['redirect_port', 'redirectPort'], 0)
	if redirect_port < 0 || redirect_port > 65535 {
		return error('vulpi.plugins.adapters: oauth.start_pkce redirectPort must be 0..65535')
	}
	cb_path_raw := pick_json_string(obj, ['callback_path', 'callbackPath'])
	cb_path := if cb_path_raw == '' {
		'/callback'
	} else if cb_path_raw.starts_with('/') {
		cb_path_raw
	} else {
		'/${cb_path_raw}'
	}
	mut redirect_uri := pick_json_string(obj, ['redirect_uri', 'redirectUri'])

	mut st := a.state
	st.mu.lock()
	pending_count := st.oauth_flows.len
	st.mu.unlock()
	if pending_count >= max_pending_oauth_flows {
		return error('vulpi.plugins.adapters: too many pending OAuth flows')
	}

	mut cb_srv := &localhost.Server(unsafe { nil })
	if redirect_uri == '' {
		mut srv := localhost.new_server(localhost.ServerConfig{
			host:          '127.0.0.1'
			port:          u16(redirect_port)
			callback_path: cb_path
		})!
		srv.start()!
		redirect_uri = '${srv.base_url()}${cb_path}'
		cb_srv = srv
	}

	mut flow := oauth.new_flow(oauth.ProviderConfig{
		client_id:      client_id
		auth_endpoint:  auth_endpoint
		token_endpoint: token_endpoint
		redirect_uri:   redirect_uri
		scopes:         scopes
	}) or {
		if !isnil(cb_srv) {
			cb_srv.stop() or {}
		}
		return err
	}

	req := if custom_state.trim_space() != '' {
		verifier := oauth.generate_code_verifier() or {
			if !isnil(cb_srv) {
				cb_srv.stop() or {}
			}
			return err
		}
		flow.start_authorization_with(verifier, custom_state.trim_space()) or {
			if !isnil(cb_srv) {
				cb_srv.stop() or {}
			}
			return err
		}
	} else {
		flow.start_authorization() or {
			if !isnil(cb_srv) {
				cb_srv.stop() or {}
			}
			return err
		}
	}

	st.mu.lock()
	if st.oauth_flows.len >= max_pending_oauth_flows {
		st.mu.unlock()
		if !isnil(cb_srv) {
			cb_srv.stop() or {}
		}
		return error('vulpi.plugins.adapters: too many pending OAuth flows')
	}
	st.oauth_flows[req.state] = flow
	if !isnil(cb_srv) {
		st.oauth_callback_servers[req.state] = cb_srv
	}
	st.mu.unlock()

	return json2.encode(OAuthPkceSessionPayload{
		authorization_url:     req.url
		url:                   req.url
		redirect_uri:          redirect_uri
		state:                 req.state
		code_verifier:         req.code_verifier
		code_challenge:        req.code_challenge
		code_challenge_method: req.code_challenge_method
	})
}

// handle_oauth_await_callback handles `oauth.await_callback`: waits for the
// loopback OAuth callback matching `state`, verifies CSRF state, and returns `{code, state}`.
pub fn (a Adapters) handle_oauth_await_callback(msg ipc.Message) !string {
	a.require_capability(command_oauth_await_callback)!
	trimmed := msg.payload.trim_space()
	mut state := trimmed
	mut timeout_ms := default_oauth_callback_timeout_ms
	if trimmed.starts_with('{') {
		val := json2.decode[json2.Any](trimmed) or {
			return error('vulpi.plugins.adapters: invalid oauth.await_callback JSON: ${err.msg()}')
		}
		if val !is map[string]json2.Any {
			return error('vulpi.plugins.adapters: oauth.await_callback expects a string or JSON object')
		}
		obj := val.as_map()
		state = pick_json_string(obj, ['state'])
		timeout_ms = pick_json_int(obj, ['timeout_ms', 'timeoutMs'], default_oauth_callback_timeout_ms)
	}
	if state == '' {
		return error('vulpi.plugins.adapters: oauth.await_callback state must not be empty')
	}
	if timeout_ms <= 0 {
		timeout_ms = default_oauth_callback_timeout_ms
	}
	if timeout_ms > max_oauth_callback_timeout_ms {
		timeout_ms = max_oauth_callback_timeout_ms
	}

	mut st := a.state
	st.mu.lock()
	mut flow := st.oauth_flows[state] or {
		st.mu.unlock()
		return error('vulpi.plugins.adapters: unknown OAuth flow state')
	}
	mut per_flow_srv := st.oauth_callback_servers[state] or { &localhost.Server(unsafe { nil }) }
	mut srv := per_flow_srv
	is_per_flow := !isnil(per_flow_srv)
	if isnil(srv) {
		srv = st.localhost_server
	}
	st.mu.unlock()

	if isnil(srv) || !srv.is_running() {
		return error('vulpi.plugins.adapters: no loopback callback server running for OAuth state')
	}

	cap := srv.wait_for_callback(timeout_ms) or {
		if is_per_flow {
			st.mu.lock()
			st.oauth_callback_servers.delete(state)
			st.oauth_flows.delete(state)
			st.mu.unlock()
			per_flow_srv.stop() or {}
		}
		return err
	}

	if is_per_flow {
		st.mu.lock()
		st.oauth_callback_servers.delete(state)
		st.mu.unlock()
		per_flow_srv.stop() or {}
	}

	res := flow.handle_callback(cap.params) or {
		st.mu.lock()
		st.oauth_flows.delete(state)
		st.mu.unlock()
		return err
	}

	st.mu.lock()
	st.oauth_flows[state] = flow
	st.mu.unlock()
	return json2.encode(res)
}

// handle_oauth_exchange_code handles `oauth.exchange_code`: exchanges an OAuth
// authorization code and PKCE verifier at `token_endpoint` using `a.http_client`.
pub fn (a Adapters) handle_oauth_exchange_code(msg ipc.Message) !string {
	a.require_capability(command_oauth_exchange_code)!
	val := json2.decode[json2.Any](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid oauth.exchange_code JSON: ${err.msg()}')
	}
	if val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: oauth.exchange_code expects a JSON object')
	}
	obj := val.as_map()
	token_endpoint := pick_json_string(obj, ['token_endpoint', 'tokenEndpoint'])
	client_id := pick_json_string(obj, ['client_id', 'clientId'])
	code := pick_json_string(obj, ['code'])
	redirect_uri := pick_json_string(obj, ['redirect_uri', 'redirectUri'])
	code_verifier := pick_json_string(obj, ['code_verifier', 'codeVerifier'])
	state := pick_json_string(obj, ['state'])

	if client_id == '' || code == '' || token_endpoint == '' || redirect_uri == ''
		|| code_verifier == '' {
		return error('vulpi.plugins.adapters: oauth.exchange_code requires tokenEndpoint, clientId, code, redirectUri, and codeVerifier')
	}
	oauth.validate_provider_config(oauth.ProviderConfig{
		client_id:      client_id
		auth_endpoint:  token_endpoint
		token_endpoint: token_endpoint
		redirect_uri:   redirect_uri
	})!

	form_parts := [
		'grant_type=authorization_code',
		'client_id=${urllib.query_escape(client_id)}',
		'code=${urllib.query_escape(code)}',
		'redirect_uri=${urllib.query_escape(redirect_uri)}',
		'code_verifier=${urllib.query_escape(code_verifier)}',
	]
	resp := a.http_client.request(http.RequestOptions{
		method:  .post
		url:     token_endpoint
		headers: {
			'Content-Type': 'application/x-www-form-urlencoded'
			'Accept':       'application/json'
		}
		body:    form_parts.join('&')
	})!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('vulpi.plugins.adapters: oauth.exchange_code failed with HTTP ${resp.status_code}: ${resp.body}')
	}
	parsed := json2.decode[json2.Any](resp.body) or {
		return error('vulpi.plugins.adapters: oauth.exchange_code received invalid JSON from token endpoint: ${err.msg()}')
	}
	if parsed !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: oauth.exchange_code token response must be a JSON object')
	}
	resp_obj := parsed.as_map()
	if tok := resp_obj['access_token'] {
		if tok.str().trim_space() == '' {
			return error('vulpi.plugins.adapters: oauth.exchange_code token response missing access_token')
		}
	} else {
		return error('vulpi.plugins.adapters: oauth.exchange_code token response missing access_token')
	}

	if state != '' {
		mut st := a.state
		st.mu.lock()
		if mut flow := st.oauth_flows[state] {
			flow.mark_exchanged() or {}
			st.oauth_flows.delete(state)
		}
		st.mu.unlock()
	}
	return resp.body
}

// handle_ipc_channel_ack handles `ipc.channel_ack`: verifies window ownership
// and credits the matching `ipc.Channel` on `router` so backpressure works.
pub fn (a Adapters) handle_ipc_channel_ack(mut router ipc.Router, msg ipc.Message) !string {
	a.require_capability(command_ipc_channel_ack)!
	inp := json2.decode[ChannelAckInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid ipc.channel_ack JSON: ${err.msg()}')
	}
	ch_id := if inp.channel_id.trim_space() != '' {
		inp.channel_id.trim_space()
	} else {
		inp.id.trim_space()
	}
	if ch_id == '' {
		return error('vulpi.plugins.adapters: ipc.channel_ack requires channel_id')
	}
	if inp.credits <= 0 {
		return error('vulpi.plugins.adapters: ipc.channel_ack credits must be positive')
	}
	if inp.window.trim_space() != '' && inp.window.trim_space() != a.window {
		return error('vulpi.plugins.adapters: ipc.channel_ack window "${inp.window}" does not match caller window "${a.window}"')
	}
	mut st := a.state
	st.mu.lock()
	owner := st.channel_owners[ch_id] or { '' }
	st.mu.unlock()
	if owner != '' && owner != a.window {
		return error('vulpi.plugins.adapters: channel "${ch_id}" is owned by window "${owner}", ack from "${a.window}" denied')
	}
	frame := router.ack_channel(ch_id, inp.credits)!
	ch := router.get_channel(ch_id)!
	return json2.encode(ChannelAckResult{
		ok:                true
		channel_id:        ch_id
		credits:           inp.credits
		available_credits: ch.available_credits()
		seq:               frame.seq
	})
}

// handle_event_emit handles `event.emit`: dispatches a capability-gated page
// event to V listeners and optionally to a target window (or all other windows).
pub fn (a Adapters) handle_event_emit(msg ipc.Message) !string {
	a.require_capability_msg(command_event_emit, msg)!
	val := json2.decode[json2.Any](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid event.emit JSON: ${err.msg()}')
	}
	if val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: event.emit expects a JSON object')
	}
	obj := val.as_map()
	event_name := pick_json_string(obj, ['event']).trim_space()
	if event_name == '' {
		return error('vulpi.plugins.adapters: event.emit requires a non-empty event name')
	}
	target_window := pick_json_string(obj, ['target_window', 'targetWindow', 'window', 'label']).trim_space()
	payload_json := if p := obj['payload'] {
		p.json_str()
	} else {
		'null'
	}
	src_window := if msg.window != '' { msg.window } else { a.window }
	mut bus := a.event_bus()
	mut delivered := bus.dispatch(PageEvent{
		source_window: src_window
		target_window: target_window
		event:         event_name
		payload:       payload_json
	})
	if fwd := a.window_event_forwarder() {
		delivered += fwd(src_window, target_window, event_name, payload_json)
	}
	return json2.encode(EventEmitResult{
		ok:        true
		delivered: delivered
	})
}

// parity_command_specs returns `ipc.CommandSpec` descriptors for all JS/V
// parity and channel control commands added alongside `command_specs()`.
pub fn parity_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:          command_app_info
			description:      'Query application name, version, platform, architecture, and webview engine.'
			capability:       command_app_info
			payload_format:   'empty'
			output_type_name: 'AppInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'version', kind: .string_type },
				ipc.FieldSpec{ name: 'platform', kind: .string_type },
				ipc.FieldSpec{ name: 'arch', kind: .string_type },
				ipc.FieldSpec{ name: 'webview_engine', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_app_capabilities
			description:      'Discover active deny-by-default allow and deny capabilities for hasCapability().'
			capability:       command_app_capabilities
			payload_format:   'empty'
			output_type_name: 'CapabilityDiscovery'
			output_fields:    [
				ipc.FieldSpec{ name: 'policy', kind: .string_type },
				ipc.FieldSpec{ name: 'allow', kind: .array_type },
				ipc.FieldSpec{ name: 'deny', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:          command_app_renderer_capabilities
			description:      'Query active webview renderer engine capabilities.'
			capability:       command_app_renderer_capabilities
			payload_format:   'empty'
			output_type_name: 'RendererCapabilities'
			output_fields:    [
				ipc.FieldSpec{ name: 'kind', kind: .string_type },
				ipc.FieldSpec{ name: 'engine_name', kind: .string_type },
				ipc.FieldSpec{ name: 'engine_version', kind: .string_type },
				ipc.FieldSpec{ name: 'supports_custom_protocol', kind: .bool_type },
				ipc.FieldSpec{ name: 'supports_per_frame_origin', kind: .bool_type },
				ipc.FieldSpec{ name: 'supports_devtools', kind: .bool_type },
				ipc.FieldSpec{ name: 'available', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        command_localhost_url
			description:    'Return the active loopback server base URL.'
			capability:     command_localhost_url
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          command_power_status
			description:      'Query normalized AC, battery, and charging power status.'
			capability:       command_power_status
			payload_format:   'empty'
			output_type_name: 'PowerStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'on_ac', kind: .bool_type },
				ipc.FieldSpec{ name: 'on_battery', kind: .bool_type },
				ipc.FieldSpec{ name: 'battery_percent', kind: .int_type },
				ipc.FieldSpec{ name: 'charging', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_connectivity_status
			description:      'Query online connectivity status and network interfaces.'
			capability:       command_connectivity_status
			payload_format:   'empty'
			output_type_name: 'ConnectivityStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'online', kind: .bool_type },
				ipc.FieldSpec{ name: 'interfaces', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:          command_oauth_start_pkce
			description:      'Start an OAuth 2.0 PKCE (S256) flow with optional loopback callback listener.'
			capability:       command_oauth_start_pkce
			payload_format:   'json'
			input_type_name:  'OAuthPkceConfig'
			input_fields:     [
				ipc.FieldSpec{ name: 'authorizationEndpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'clientId', kind: .string_type },
				ipc.FieldSpec{ name: 'scopes', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'redirectPort', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'state', kind: .string_type, required: false },
			]
			output_type_name: 'OAuthPkceSession'
			output_fields:    [
				ipc.FieldSpec{ name: 'authorization_url', kind: .string_type },
				ipc.FieldSpec{ name: 'redirect_uri', kind: .string_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'code_verifier', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_oauth_await_callback
			description:      'Await and verify the loopback OAuth callback for a pending PKCE state.'
			capability:       command_oauth_await_callback
			payload_format:   'text'
			output_type_name: 'OAuthCallbackResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'code', kind: .string_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_oauth_exchange_code
			description:      'Exchange an OAuth 2.0 authorization code and PKCE verifier for tokens.'
			capability:       command_oauth_exchange_code
			payload_format:   'json'
			input_type_name:  'OAuthTokenRequest'
			input_fields:     [
				ipc.FieldSpec{ name: 'tokenEndpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'clientId', kind: .string_type },
				ipc.FieldSpec{ name: 'code', kind: .string_type },
				ipc.FieldSpec{ name: 'redirectUri', kind: .string_type },
				ipc.FieldSpec{ name: 'codeVerifier', kind: .string_type },
			]
			output_type_name: 'OAuthTokenResponse'
			output_fields:    [
				ipc.FieldSpec{ name: 'access_token', kind: .string_type },
				ipc.FieldSpec{ name: 'token_type', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_ipc_channel_ack
			description:      'Replenish backpressure credits on a window-owned streaming IPC channel.'
			capability:       command_ipc_channel_ack
			payload_format:   'json'
			input_type_name:  'ChannelAckInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type },
				ipc.FieldSpec{ name: 'credits', kind: .int_type },
			]
			output_type_name: 'ChannelAckResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'ok', kind: .bool_type },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type },
				ipc.FieldSpec{ name: 'credits', kind: .int_type },
				ipc.FieldSpec{ name: 'available_credits', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:          command_event_emit
			description:      'Emit a capability-gated page event to native V listeners and target windows.'
			capability:       command_event_emit
			payload_format:   'json'
			input_type_name:  'EventEmitInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'event', kind: .string_type },
				ipc.FieldSpec{ name: 'payload', kind: .object_type, required: false },
				ipc.FieldSpec{ name: 'target_window', kind: .string_type, required: false },
			]
			output_type_name: 'EventEmitResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'ok', kind: .bool_type },
				ipc.FieldSpec{ name: 'delivered', kind: .int_type },
			]
		},
	]
}

// all_command_specs returns the complete canonical list of all adapter `ipc.CommandSpec`s
// (core `command_specs()`, `parity_command_specs()`, `wave2_track2_command_specs()`,
// `wave3_track3_command_specs()`, `wave4_track2_command_specs()`, `wave4_track1_command_specs()`,
// `wave5_track3_command_specs()`, `wave5_track1_command_specs()`, and `terminal_command_specs()`).
pub fn all_command_specs() []ipc.CommandSpec {
	mut specs := command_specs()
	specs << parity_command_specs()
	specs << wave2_track2_command_specs()
	specs << wave3_track3_command_specs()
	specs << wave4_track2_command_specs()
	specs << wave4_track1_command_specs()
	specs << wave5_track3_command_specs()
	specs << wave5_track1_command_specs()
	specs << terminal_command_specs()
	return specs
}

// register_with_all_specs registers all adapter commands and every spec in `all_command_specs()`.
pub fn (a Adapters) register_with_all_specs(mut router ipc.Router) ! {
	a.register_all(mut router)
	for spec in all_command_specs() {
		router.register_spec(spec)!
	}
}

// registered_command_names returns the sorted list of all adapter command names.
pub fn registered_command_names() []string {
	specs := all_command_specs()
	mut names := []string{cap: specs.len}
	for spec in specs {
		names << spec.command
	}
	names.sort()
	return names
}
