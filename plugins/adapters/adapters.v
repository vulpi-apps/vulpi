// Module vulpi.plugins.adapters provides IPC command adapters that make
// the official non-reserved plugins callable through the vulpi.ipc
// bridge, alongside canonical `ipc.CommandSpec` descriptors for
// TypeScript and JSON Schema codegen.
//
// Every handler is deny-by-default: it first checks the adapter
// `PermissionSet` for its command, the adapter window, and the adapter
// origin, and it returns an error without touching the plugin when the
// check fails. Registering a handler grants nothing.
//
// All structured JSON responses are serialized via `x.json2` so quotes,
// backslashes, control characters, and Unicode are always escaped into
// valid JSON.
module adapters

import encoding.base64
import json2
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.cli as cli_plugin
import vulpi.plugins.clipboard as clipboard_plugin
import vulpi.plugins.confinement
import vulpi.plugins.connectivity
import vulpi.plugins.deep_link
import vulpi.plugins.fs
import vulpi.plugins.hosts
import vulpi.plugins.http
import vulpi.plugins.i18n
import vulpi.plugins.idle
import vulpi.plugins.localhost
import vulpi.plugins.log
import vulpi.plugins.notification as notif_plugin
import vulpi.plugins.oauth
import vulpi.plugins.opener
import vulpi.plugins.osinfo
import vulpi.plugins.paths
import vulpi.plugins.power
import vulpi.plugins.printing
import vulpi.plugins.process as process_plugin
import vulpi.plugins.process_info
import vulpi.plugins.single_instance
import vulpi.plugins.storage
import vulpi.plugins.tray
import vulpi.plugins.updater as updater_plugin
import vulpi.plugins.websocket as ws_plugin

// command_fs_read is the capability and IPC command name for reading a file.
pub const command_fs_read = 'fs.read'

// command_fs_write is the capability and IPC command name for writing a file.
pub const command_fs_write = 'fs.write'

// command_fs_list is the capability and IPC command name for listing a directory.
pub const command_fs_list = 'fs.list'

// command_fs_stat is the capability and IPC command name for inspecting file metadata.
pub const command_fs_stat = 'fs.stat'

// command_fs_mkdir is the capability and IPC command name for creating directories.
pub const command_fs_mkdir = 'fs.mkdir'

// command_fs_remove is the capability and IPC command name for deleting a file or empty directory.
pub const command_fs_remove = 'fs.remove'

// command_fs_copy is the capability and IPC command name for copying a scoped file.
pub const command_fs_copy = 'fs.copy'

// command_fs_read_bytes is the capability and IPC command name for reading binary file bytes.
pub const command_fs_read_bytes = 'fs.read_bytes'

// command_fs_write_bytes is the capability and IPC command name for writing binary file bytes.
pub const command_fs_write_bytes = 'fs.write_bytes'

// command_log_write is the capability and IPC command name for writing a log entry.
pub const command_log_write = 'log.write'

// command_os_info is the capability and IPC command name for host information.
pub const command_os_info = 'os.info'

// command_storage_get is the capability and IPC command name for reading a storage value.
pub const command_storage_get = 'storage.get'

// command_storage_set is the capability and IPC command name for writing a storage value.
pub const command_storage_set = 'storage.set'

// command_storage_delete is the capability and IPC command name for deleting a storage value.
pub const command_storage_delete = 'storage.delete'

// command_storage_has is the capability and IPC command name for checking key existence.
pub const command_storage_has = 'storage.has'

// command_storage_list is the capability and IPC command name for listing stored keys.
pub const command_storage_list = 'storage.list'

// command_i18n_locale is the capability and IPC command name for env-based locale information.
pub const command_i18n_locale = 'i18n.locale'

// command_i18n_native is the capability and IPC command name for native OS locale/timezone detection.
pub const command_i18n_native = 'i18n.native'

// command_http_get is the capability and IPC command name for an allowlisted HTTP GET.
pub const command_http_get = 'http.get'

// command_http_request is the capability and IPC command name for an allowlisted HTTP request.
pub const command_http_request = 'http.request'

// command_localhost_status is the capability and IPC command name for querying the loopback server.
pub const command_localhost_status = 'localhost.status'

// command_localhost_start is the capability and IPC command name for starting the loopback server.
pub const command_localhost_start = 'localhost.start'

// command_localhost_stop is the capability and IPC command name for stopping the loopback server.
pub const command_localhost_stop = 'localhost.stop'

// command_oauth_start is the capability and IPC command name for starting a PKCE OAuth flow.
pub const command_oauth_start = 'oauth.start'

// command_oauth_callback is the capability and IPC command name for handling an OAuth callback.
pub const command_oauth_callback = 'oauth.callback'

// command_power_info is the capability and IPC command name for battery, AC, and thermal state.
pub const command_power_info = 'power.info'

// command_connectivity_info is the capability and IPC command name for online/interface status.
pub const command_connectivity_info = 'connectivity.info'

// command_printing_print is the capability and IPC command name for webview printing.
pub const command_printing_print = 'printing.print'

// command_printing_export_pdf is the capability and IPC command name for webview PDF export.
pub const command_printing_export_pdf = 'printing.export_pdf'

// command_process_info is the capability and IPC command name for current process metadata.
pub const command_process_info = 'process.info'

// command_menu_set_accelerators is the capability and IPC command name for batch shortcut updates (`DESK-11`).
pub const command_menu_set_accelerators = 'menu.set_accelerators'

// max_pending_oauth_flows caps concurrent pending OAuth states held in memory.
const max_pending_oauth_flows = 64

// OsInfoPayload is the JSON-serializable response for `os.info`.
struct OsInfoPayload {
	os_name                string
	arch                   string
	hostname               string
	home_dir               string
	temp_dir               string
	cpu_cores              int
	total_memory_bytes     u64
	available_memory_bytes u64
	config_dir             string
	data_dir               string
	cache_dir              string
	os_version             string
	device_model           string
	manufacturer           string
}

// LocalePayload is the JSON-serializable response for `i18n.locale` and `i18n.native`.
struct LocalePayload {
	locale   string
	language string
	region   string
	encoding string
	timezone string
}

// BinaryReadPayload is the JSON-serializable response for `fs.read_bytes`.
struct BinaryReadPayload {
	data_b64 string
	size     int
}

// BinaryWriteInput is the JSON-serializable input for `fs.write_bytes`.
struct BinaryWriteInput {
	path     string
	data_b64 string
}

// FsCopyInput is the JSON-serializable input for `fs.copy`.
struct FsCopyInput {
	src string
	dst string
}

// HttpRequestInput is the JSON-serializable input for `http.request`.
struct HttpRequestInput {
	method     string = 'GET'
	url        string
	headers    map[string]string
	body       string
	timeout_ms int
	max_bytes  int
}

// LocalhostStartInput is the JSON-serializable input for `localhost.start`.
struct LocalhostStartInput {
	root_dir      string
	index_file    string = 'index.html'
	callback_path string = '/callback'
	port          int
}

// LocalhostStatusPayload is the JSON-serializable output for `localhost.*`.
struct LocalhostStatusPayload {
	id       string
	running  bool
	port     int
	base_url string
	url      string
}

// OAuthCallbackInput is the JSON-serializable input for `oauth.callback`.
struct OAuthCallbackInput {
	state             string
	code              string
	error             string
	error_description string
}

// PowerInfoPayload is the JSON-serializable output for `power.info`.
struct PowerInfoPayload {
	source             string
	on_battery         bool
	has_battery        bool
	battery_percent    int
	thermal            string
	platform_supported bool
}

// ConnectivityPayload is the JSON-serializable output for `connectivity.info`.
struct ConnectivityPayload {
	status            string
	online            bool
	has_default_route bool
	interfaces        []connectivity.NetworkInterface
	transport         string
}

// PrintInput is the JSON-serializable input for `printing.print`.
struct PrintInput {
	window           string = 'main'
	silent           bool
	copies           int    = 1
	orientation      string = 'portrait'
	page_size        string = 'a4'
	print_background bool   = true
}

// PdfExportInput is the JSON-serializable input for `printing.export_pdf`.
struct PdfExportInput {
	window           string = 'main'
	output_path      string
	orientation      string = 'portrait'
	page_size        string = 'a4'
	print_background bool   = true
	scale            f64    = 1.0
}

// AdaptersState stores mutable runtime state shared across adapter clones.
pub struct AdaptersState {
mut:
	mu                       sync.Mutex
	localhost_server         &localhost.Server = unsafe { nil }
	oauth_flows              map[string]oauth.OAuthFlow
	oauth_callback_servers   map[string]&localhost.Server
	print_manager            printing.PrintManager
	process_tracker          process_info.Tracker = process_info.new_tracker()
	window_host              hosts.WindowHost     = UnboundWindowHost{}
	desktop_host             hosts.DesktopHost    = UnboundDesktopHost{}
	mobile_host              hosts.MobileHost     = UnboundMobileHost{}
	snapshot_host            ?hosts.SnapshotHost
	grants                   &capabilities.GrantRegistry = capabilities.new_grant_registry()
	asset_host               hosts.AssetHost             = new_default_asset_host()
	root_config              fs.RootConfig
	stream_mgr               &http.StreamManager = http.new_stream_manager()
	binary_store             &ipc.BinaryStore    = unsafe { nil }
	channel_emit             hosts.ChannelEmitFn = noop_channel_emit
	channel_owners           map[string]string
	event_bus                &PageEventBus = new_page_event_bus()
	opener_dispatch          ?opener.OpenerDispatchFn
	opener_allowed_open_with []string
	opener_policy            ?capabilities.OpenerPolicy
	manifest_cfg             capabilities.ManifestConfig
	has_manifest             bool
	window_visibility_host   ?hosts.WindowVisibilityHost
	window_event_forwarder   ?hosts.WindowEventForwardFn
	resource_dir_overridden  bool
	idle_query               ?idle.IdleQueryFn
	executable_dir           string
	app_id                   string = 'vulpi'
	app_name                 string
	app_version              string = '0.0.0'
	webview_engine           string
	renderer_caps            ?RendererCapabilitiesPayload
	next_bin_seq             u64 = 1
	geo_watch_channels       map[string]string
	has_scoped_fs            bool = true
	has_store                bool = true
	has_logger               bool = true
	opener_allow_env         bool
	opener_allow_cwd         bool
	only_commands            []string
	json_responses           bool
	tray_mgr                 &tray.TrayManager = unsafe { nil }
	tray_events_wired        bool
	deep_link_mgr            &deep_link.Manager = unsafe { nil }
	deep_link_wired          bool
	single_instance_mgr      &single_instance.Manager = unsafe { nil }
	single_instance_wired    bool
	updater_mgr              &updater_plugin.Manager        = unsafe { nil }
	process_mgr              &process_plugin.ProcessManager = unsafe { nil }
	process_mgr_wired        bool
	cli_mgr                  &cli_plugin.CliManager = unsafe { nil }
	sql_provider             ?SqlProvider
	ws_mgr                   &ws_plugin.WsManager      = unsafe { nil }
	fs_handle_reg            &fs.HandleRegistry        = unsafe { nil }
	fs_watch_mgr             &fs.WatchManager          = unsafe { nil }
	json_store_mgr           &storage.JsonStoreManager = unsafe { nil }
	json_store_wired         bool
	clipboard_mgr            &clipboard_plugin.ClipboardManager = unsafe { nil }
	wave4_t1                 &Wave4Track1State                  = unsafe { nil }
	notif_mgr                &notif_plugin.NotificationManager  = unsafe { nil }
	wave5_t1                 &Wave5Track1State                  = unsafe { nil }
}

// AdaptersOptions configures selective or partial `Adapters` construction (`IPC-12`, `IPC-11`).
@[params]
pub struct AdaptersOptions {
pub:
	// only optionally restricts registration to the listed IPC command names.
	only []string
	// fs_root optionally supplies the scoped filesystem for `fs.*` commands.
	fs_root ?fs.ScopedFs
	// store optionally supplies the KV store for `storage.*` commands.
	store ?storage.Store
	// logger optionally supplies the logger for `log.write`.
	logger ?log.Logger
	// http_client supplies the HTTP client for `http.*` commands (deny-all zero client by default).
	http_client http.HttpClient
	// perms sets the deny-by-default capability set.
	perms capabilities.PermissionSet
	// window names the target window for capability checks (default `'main'`).
	window string = 'main'
	// origin names the expected webview origin for capability checks.
	origin string
	// json_responses standardizes `'ok'` status responses to `'{"ok":true}'` (`IPC-11`).
	json_responses bool
	// opener_allow_env opts IPC callers into passing `env` overrides to opener commands (`DESK-3`).
	opener_allow_env bool
	// opener_allow_cwd opts IPC callers into passing `cwd` overrides to opener commands (`DESK-3`).
	opener_allow_cwd bool
}

// DesktopMenuAcceleratorsInput parses JSON arguments for `menu.set_accelerators` (`DESK-11`).
pub struct DesktopMenuAcceleratorsInput {
pub:
	// updates maps menu item IDs to accelerator strings.
	updates map[string]string
}

// Adapters holds the plugin handles and the capability gate shared by
// every IPC handler. The logger is held by reference, so entries written
// through the adapter are visible in the caller's logger sink.
pub struct Adapters {
pub:
	// scoped is the scoped filesystem the fs commands are confined to.
	scoped fs.ScopedFs
	// store is the file-backed key-value store storage commands use.
	store storage.Store
	// http_client is the allowlisted HTTP client `http.*` uses. The
	// zero client denies every URL, because its allowlist is empty.
	http_client http.HttpClient
	// perms is the deny-by-default permission set checked per command.
	perms capabilities.PermissionSet
	// window is the window name requests are checked for.
	window string
	// origin is the origin requests are checked for.
	origin string
	// state holds shared runtime state for stateful plugin adapters.
	state &AdaptersState = &AdaptersState{}
pub mut:
	// logger is the logger the log command writes to, by reference.
	logger &log.Logger
}

// new_adapters returns Adapters for `scoped`, `logger`, and `perms`,
// checked for window `window` and origin `origin`. An empty permission
// set denies every command.
pub fn new_adapters(scoped fs.ScopedFs, mut logger log.Logger, perms capabilities.PermissionSet, window string, origin string) Adapters {
	store := storage.new_store('${scoped.root}/storage') or { storage.Store{} }
	return new_adapters_with_store(scoped, store, mut logger, perms, window, origin)
}

// new_adapters_with_store returns Adapters like `new_adapters`, but with
// an explicit storage `store` instead of one derived from `scoped`.
pub fn new_adapters_with_store(scoped fs.ScopedFs, store storage.Store, mut logger log.Logger, perms capabilities.PermissionSet, window string, origin string) Adapters {
	mut st := new_adapters_state(scoped.root)
	st.root_config.resource_dir = paths.discover_resource_dir(os.executable(), st.app_id,
		os.getenv('VULPI_RESOURCES_DIR'))
	return Adapters{
		scoped:      scoped
		store:       store
		http_client: http.HttpClient{}
		logger:      &logger
		perms:       perms
		window:      window
		origin:      origin
		state:       st
	}
}

// new_adapters_with_http returns Adapters like `new_adapters`, but with
// an explicit HTTP `client` for `http.*` instead of the deny-all zero
// client. Tests pass a client with a fake fetcher here.
pub fn new_adapters_with_http(scoped fs.ScopedFs, client http.HttpClient, mut logger log.Logger, perms capabilities.PermissionSet, window string, origin string) Adapters {
	store := storage.new_store('${scoped.root}/storage') or { storage.Store{} }
	mut st := new_adapters_state(scoped.root)
	st.root_config.resource_dir = paths.discover_resource_dir(os.executable(), st.app_id,
		os.getenv('VULPI_RESOURCES_DIR'))
	return Adapters{
		scoped:      scoped
		store:       store
		http_client: client
		logger:      &logger
		perms:       perms
		window:      window
		origin:      origin
		state:       st
	}
}

// new_adapters_with_options constructs `Adapters` with optional `fs_root`,
// `store`, and `logger`, plus optional `only` command filtering (`IPC-12`).
// Unconfigured dependencies only fail if an enabled command requires them.
pub fn new_adapters_with_options(opts AdaptersOptions) Adapters {
	scoped := opts.fs_root or { fs.ScopedFs{} }
	store := opts.store or { storage.Store{} }
	mut st := new_adapters_state(scoped.root)
	st.has_scoped_fs = opts.fs_root != none
	st.has_store = opts.store != none
	st.has_logger = opts.logger != none
	st.opener_allow_env = opts.opener_allow_env
	st.opener_allow_cwd = opts.opener_allow_cwd
	st.only_commands = opts.only.clone()
	st.json_responses = opts.json_responses
	st.root_config.resource_dir = paths.discover_resource_dir(os.executable(), st.app_id,
		os.getenv('VULPI_RESOURCES_DIR'))
	mut logger_ptr := &log.Logger(unsafe { nil })
	if l := opts.logger {
		mut boxed := &log.Logger{
			min_level: l.min_level
			lines:     l.lines.clone()
		}
		logger_ptr = boxed
	}
	return Adapters{
		scoped:      scoped
		store:       store
		http_client: opts.http_client
		logger:      logger_ptr
		perms:       opts.perms
		window:      if opts.window != '' { opts.window } else { 'main' }
		origin:      opts.origin
		state:       st
	}
}

fn (a Adapters) ok_result() string {
	if a.state != unsafe { nil } && a.state.json_responses {
		return '{"ok":true}'
	}
	return 'ok'
}

// set_resource_dir explicitly sets the `paths.resource_dir` root directory.
pub fn (a Adapters) set_resource_dir(dir string) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.root_config.resource_dir = dir
	st.resource_dir_overridden = true
}

// set_manifest_config binds manifest-level `fs` and `opener` security policies
// onto `a` without breaking explicit `set_opener_policy` / `set_fs_policy` overrides.
pub fn (a Adapters) set_manifest_config(cfg capabilities.ManifestConfig) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.manifest_cfg = cfg
	st.has_manifest = true
	st.root_config.fs_policy = cfg.fs
	st.root_config.enforce_fs_policy = true
	if cfg.app_id.trim_space() != '' {
		st.app_id = cfg.app_id.trim_space()
		st.root_config.app_id = st.app_id
		if !st.resource_dir_overridden {
			exe_path := if st.executable_dir != '' {
				os.join_path(st.executable_dir, st.app_id)
			} else {
				os.executable()
			}
			st.root_config.resource_dir = paths.discover_resource_dir(exe_path, st.app_id,
				os.getenv('VULPI_RESOURCES_DIR'))
		}
	}
}

// set_fs_policy attaches a `capabilities.FsPolicy` to enforce named-root
// writability and grant checks in `MultiRootFs`.
pub fn (a Adapters) set_fs_policy(policy capabilities.FsPolicy) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.root_config.fs_policy = policy
	st.root_config.enforce_fs_policy = true
}

// set_opener_policy configures an explicit `capabilities.OpenerPolicy` for
// `opener.open_url`, `opener.open_path`, and `opener.reveal_in_dir`.
pub fn (a Adapters) set_opener_policy(policy capabilities.OpenerPolicy) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.opener_policy = policy
}

// set_print_manager attaches a `printing.PrintManager` to `a`.
pub fn (a Adapters) set_print_manager(pm printing.PrintManager) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.print_manager = pm
}

// close_resources stops any active adapter background servers, cancels
// streaming HTTP requests, and prunes expired grants.
pub fn (a Adapters) close_resources() {
	mut st := a.state
	st.mu.lock()
	mut srv := st.localhost_server
	st.localhost_server = unsafe { nil }
	mut oauth_srvs := []&localhost.Server{}
	for _, s in st.oauth_callback_servers {
		if !isnil(s) {
			oauth_srvs << s
		}
	}
	st.oauth_callback_servers = map[string]&localhost.Server{}
	mut sm := st.stream_mgr
	mut gr := st.grants
	st.mu.unlock()
	if !isnil(srv) {
		srv.stop() or {}
	}
	for mut osrv in oauth_srvs {
		osrv.stop() or {}
	}
	if !isnil(sm) {
		sm.cancel_all()
	}
	if !isnil(gr) {
		gr.prune_expired(time.now().unix())
	}
	a.close_sidecar_resources()
	a.close_terminal_resources()
	a.close_single_instance_resources()
	a.close_wave4_track2_resources()
	a.close_wave4_track1_resources()
}

// require_capability returns an error unless the permission set allows
// `command` for the adapter window and origin.
pub fn (a Adapters) require_capability(command string) ! {
	if !a.perms.check(command, a.window, a.origin) {
		return error('vulpi.plugins.adapters: capability denied for command "${command}"')
	}
}

// require_capability_msg checks `a.perms` for `command` using the authenticated
// caller window/origin stamped on `msg` when present, falling back to `a.window`
// and `a.origin`.
pub fn (a Adapters) require_capability_msg(command string, msg ipc.Message) ! {
	eff_window := if msg.window != '' { msg.window } else { a.window }
	eff_origin := if msg.origin != '' { msg.origin } else { a.origin }
	if !a.perms.check(command, eff_window, eff_origin) {
		return error('vulpi.plugins.adapters: capability denied for command "${command}"')
	}
}

// set_window_event_forwarder attaches a runtime callback that delivers page
// `event.emit` messages to native windows by label.
pub fn (a Adapters) set_window_event_forwarder(cb hosts.WindowEventForwardFn) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.window_event_forwarder = cb
}

fn (a Adapters) window_event_forwarder() ?hosts.WindowEventForwardFn {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.window_event_forwarder
}

// encode_os_info_json serializes an `osinfo.Info` struct into properly
// escaped JSON via `x.json2`.
pub fn encode_os_info_json(info osinfo.Info) string {
	return json2.encode(OsInfoPayload{
		os_name:                info.os_name
		arch:                   info.arch
		hostname:               info.hostname
		home_dir:               info.home_dir
		temp_dir:               info.temp_dir
		cpu_cores:              info.cpu_cores
		total_memory_bytes:     info.total_memory_bytes
		available_memory_bytes: info.available_memory_bytes
		config_dir:             info.config_dir
		data_dir:               info.data_dir
		cache_dir:              info.cache_dir
		os_version:             info.os_version
		device_model:           info.device_model
		manufacturer:           info.manufacturer
	})
}

// encode_i18n_locale_json serializes an `i18n.Info` struct into
// properly escaped JSON via `x.json2`.
pub fn encode_i18n_locale_json(got i18n.Info) string {
	locale := got.locale
	return json2.encode(LocalePayload{
		locale:   locale.locale_name()
		language: locale.language
		region:   locale.region
		encoding: locale.encoding
		timezone: got.timezone
	})
}

// register registers every non-reserved plugin command on `router`,
// or only `only_commands` when configured via `new_adapters_with_options`.
pub fn (a Adapters) register(mut router ipc.Router) {
	if a.state != unsafe { nil } && a.state.only_commands.len > 0 {
		a.register_only(mut router, a.state.only_commands) or {}
		return
	}
	a.register_all(mut router)
}

fn (a Adapters) register_all(mut router ipc.Router) {
	register_fs(mut router, a)
	register_log(mut router, a)
	register_osinfo(mut router, a)
	register_storage(mut router, a)
	register_i18n(mut router, a)
	register_http(mut router, a)
	register_localhost(mut router, a)
	register_oauth(mut router, a)
	register_power(mut router, a)
	register_connectivity(mut router, a)
	register_printing(mut router, a)
	register_process_info(mut router, a)
	register_window(mut router, a)
	register_extended_plugins(mut router, a)
	register_track_c(mut router, a)
	router.register(command_menu_set_accelerators, fn [a] (msg ipc.Message) !string {
		return a.handle_menu_set_accelerators(msg)!
	})
	register_mobile_plugins(mut router, a)
	register_parity_adapters(mut router, a)
	register_wave2_track2_adapters(mut router, a)
	register_wave3_track3_adapters(mut router, a)
	register_wave4_track2_adapters(mut router, a)
	register_wave4_track1_adapters(mut router, a)
	register_wave5_track3_adapters(mut router, a)
	register_wave5_track1_adapters(mut router, a)
	register_terminal_commands(mut router, a)
}

fn command_requires_scoped_fs(cmd string) bool {
	return cmd in [command_fs_read, command_fs_write, command_fs_list, command_fs_stat,
		command_fs_mkdir, command_fs_remove, command_fs_copy, command_fs_read_bytes,
		command_fs_write_bytes, command_fs_move, command_fs_tree, command_fs_canonical_path,
		command_fs_export_file]
}

fn command_requires_store(cmd string) bool {
	return cmd in [command_storage_get, command_storage_set, command_storage_delete,
		command_storage_has, command_storage_list]
}

fn command_requires_logger(cmd string) bool {
	return cmd == command_log_write
}

fn (a Adapters) validate_enabled_command_deps(commands []string) ! {
	has_fs := a.state == unsafe { nil } || a.state.has_scoped_fs
	has_store := a.state == unsafe { nil } || a.state.has_store
	has_logger := (a.state == unsafe { nil } || a.state.has_logger) && a.logger != unsafe { nil }
	for cmd in commands {
		if command_requires_scoped_fs(cmd) && !has_fs {
			return error('vulpi.plugins.adapters: command "${cmd}" requires fs_root')
		}
		if command_requires_store(cmd) && !has_store {
			return error('vulpi.plugins.adapters: command "${cmd}" requires store')
		}
		if command_requires_logger(cmd) && !has_logger {
			return error('vulpi.plugins.adapters: command "${cmd}" requires logger')
		}
	}
}

// register_only registers only the listed `only` commands on `router`, failing
// only if an unknown command is listed or an enabled command lacks a required
// dependency (`IPC-12`).
pub fn (a Adapters) register_only(mut router ipc.Router, only []string) ! {
	if only.len == 0 {
		return error('vulpi.plugins.adapters: register_only requires at least one command')
	}
	a.validate_enabled_command_deps(only)!
	mut tmp := ipc.new_router()
	a.register_all(mut tmp)
	tmp.copy_handlers(only, mut router)!
}

// register_only_with_specs registers only the listed `only` commands and their
// canonical `ipc.CommandSpec` descriptors on `router` (`IPC-12`).
pub fn (a Adapters) register_only_with_specs(mut router ipc.Router, only []string) ! {
	a.register_only(mut router, only)!
	mut wanted := map[string]bool{}
	for cmd in only {
		wanted[cmd] = true
	}
	for spec in all_command_specs() {
		if wanted[spec.command] {
			router.register_spec(spec)!
		}
	}
}

// register_with_specs registers every non-reserved plugin command (or `only_commands`
// when configured via `new_adapters_with_options`) and its canonical
// `ipc.CommandSpec` descriptor on `router`.
pub fn (a Adapters) register_with_specs(mut router ipc.Router) ! {
	if a.state != unsafe { nil } && a.state.only_commands.len > 0 {
		a.register_only_with_specs(mut router, a.state.only_commands)!
		return
	}
	a.register_all(mut router)
	for spec in command_specs() {
		router.register_spec(spec)!
	}
}

// register_fs registers all `fs.*` commands on `router`.
pub fn register_fs(mut router ipc.Router, a Adapters) {
	router.register(command_fs_read, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_read(msg)!
	})
	router.register(command_fs_write, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_write(msg)!
	})
	router.register(command_fs_list, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_list(msg)!
	})
	router.register(command_fs_stat, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_stat(msg)!
	})
	router.register(command_fs_mkdir, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_mkdir(msg)!
	})
	router.register(command_fs_remove, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_remove(msg)!
	})
	router.register(command_fs_copy, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_copy(msg)!
	})
	router.register(command_fs_read_bytes, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_read_bytes(msg)!
	})
	router.register(command_fs_write_bytes, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_write_bytes(msg)!
	})
}

// register_log registers `log.write` on `router`.
pub fn register_log(mut router ipc.Router, a Adapters) {
	router.register(command_log_write, fn [a] (msg ipc.Message) !string {
		return a.handle_log_write(msg)!
	})
}

// register_osinfo registers `os.info` on `router`.
pub fn register_osinfo(mut router ipc.Router, a Adapters) {
	router.register(command_os_info, fn [a] (msg ipc.Message) !string {
		return a.handle_os_info(msg)!
	})
}

// register_localhost registers `localhost.*` commands on `router`.
pub fn register_localhost(mut router ipc.Router, a Adapters) {
	router.register(command_localhost_status, fn [a] (msg ipc.Message) !string {
		return a.handle_localhost_status(msg)!
	})
	router.register(command_localhost_start, fn [a] (msg ipc.Message) !string {
		return a.handle_localhost_start(msg)!
	})
	router.register(command_localhost_stop, fn [a] (msg ipc.Message) !string {
		return a.handle_localhost_stop(msg)!
	})
}

// register_oauth registers `oauth.*` commands on `router`.
pub fn register_oauth(mut router ipc.Router, a Adapters) {
	router.register(command_oauth_start, fn [a] (msg ipc.Message) !string {
		return a.handle_oauth_start(msg)!
	})
	router.register(command_oauth_callback, fn [a] (msg ipc.Message) !string {
		return a.handle_oauth_callback(msg)!
	})
}

// register_power registers `power.info` on `router`.
pub fn register_power(mut router ipc.Router, a Adapters) {
	router.register(command_power_info, fn [a] (msg ipc.Message) !string {
		return a.handle_power_info(msg)!
	})
}

// register_connectivity registers `connectivity.info` on `router`.
pub fn register_connectivity(mut router ipc.Router, a Adapters) {
	router.register(command_connectivity_info, fn [a] (msg ipc.Message) !string {
		return a.handle_connectivity_info(msg)!
	})
}

// register_printing registers `printing.*` commands on `router`.
pub fn register_printing(mut router ipc.Router, a Adapters) {
	router.register(command_printing_print, fn [a] (msg ipc.Message) !string {
		return a.handle_printing_print(msg)!
	})
	router.register(command_printing_export_pdf, fn [a] (msg ipc.Message) !string {
		return a.handle_printing_export_pdf(msg)!
	})
}

// register_process_info registers `process.info` on `router`.
pub fn register_process_info(mut router ipc.Router, a Adapters) {
	router.register(command_process_info, fn [a] (msg ipc.Message) !string {
		return a.handle_process_info(msg)!
	})
}

// handle_fs_read handles `fs.read`: accepts a relative path or JSON `{"root","path","token"}`.
pub fn (a Adapters) handle_fs_read(msg ipc.Message) !string {
	a.require_capability(command_fs_read)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.read JSON: ${err.msg()}')
		}
		scoped, rel := if inp.token.trim_space() != '' {
			a.resolve_fs_token_scope(inp.root, inp.path, inp.token, .read)!
		} else {
			a.resolve_fs_scope(inp.root, inp.path, .read)!
		}
		return scoped.read(rel)!
	}
	scoped, rel := a.resolve_fs_scope('', trimmed, .read)!
	return scoped.read(rel)!
}

// handle_fs_write handles `fs.write`: accepts `<path>\n<content>` or JSON
// `{"root","path","token","content"}` and writes atomically with `0600`.
pub fn (a Adapters) handle_fs_write(msg ipc.Message) !string {
	a.require_capability(command_fs_write)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootWriteInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.write JSON: ${err.msg()}')
		}
		scoped, rel := if inp.token.trim_space() != '' {
			a.resolve_fs_token_scope(inp.root, inp.path, inp.token, .write)!
		} else {
			a.resolve_fs_scope(inp.root, inp.path, .write)!
		}
		scoped.write_bytes_atomic(rel, inp.content.bytes(), 0o600)!
		return a.ok_result()
	}
	path, content := split_write_payload(msg.payload)!
	scoped, rel := a.resolve_fs_scope('', path, .write)!
	scoped.write(rel, content)!
	return a.ok_result()
}

// handle_fs_list handles `fs.list`: accepts a path or JSON `{"root","path"}`.
pub fn (a Adapters) handle_fs_list(msg ipc.Message) !string {
	a.require_capability(command_fs_list)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.list JSON: ${err.msg()}')
		}
		scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .read)!
		entries := scoped.list(rel)!
		return entries.join('\n')
	}
	scoped, rel := a.resolve_fs_scope('', trimmed, .read)!
	entries := scoped.list(rel)!
	return entries.join('\n')
}

// handle_fs_stat handles `fs.stat`: returns JSON-encoded `fs.FileStat`.
pub fn (a Adapters) handle_fs_stat(msg ipc.Message) !string {
	a.require_capability(command_fs_stat)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.stat JSON: ${err.msg()}')
		}
		scoped, rel := if inp.token.trim_space() != '' {
			a.resolve_fs_token_scope(inp.root, inp.path, inp.token, .read)!
		} else {
			a.resolve_fs_scope(inp.root, inp.path, .read)!
		}
		return json2.encode(scoped.stat(rel)!)
	}
	scoped, rel := a.resolve_fs_scope('', trimmed, .read)!
	return json2.encode(scoped.stat(rel)!)
}

// handle_fs_mkdir handles `fs.mkdir`: creates a scoped directory and returns `ok`.
pub fn (a Adapters) handle_fs_mkdir(msg ipc.Message) !string {
	a.require_capability(command_fs_mkdir)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.mkdir JSON: ${err.msg()}')
		}
		scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .write)!
		scoped.mkdir(rel)!
		return 'ok'
	}
	scoped, rel := a.resolve_fs_scope('', trimmed, .write)!
	scoped.mkdir(rel)!
	return 'ok'
}

// handle_fs_remove handles `fs.remove`: deletes a scoped file or empty dir.
pub fn (a Adapters) handle_fs_remove(msg ipc.Message) !string {
	a.require_capability(command_fs_remove)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.remove JSON: ${err.msg()}')
		}
		scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .write)!
		scoped.remove(rel)!
		return 'ok'
	}
	scoped, rel := a.resolve_fs_scope('', trimmed, .write)!
	scoped.remove(rel)!
	return 'ok'
}

// handle_fs_copy handles `fs.copy`: copies `<src>\n<dst>` or JSON
// `{"root"?,"dst_root"?,"src":"...","dst":"..."}` and returns `ok`.
pub fn (a Adapters) handle_fs_copy(msg ipc.Message) !string {
	a.require_capability(command_fs_copy)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		return a.handle_fs_copy_json(trimmed)
	}
	src, dst := split_write_payload(msg.payload)!
	a.scoped.copy(src, dst.trim_space())!
	return 'ok'
}

// handle_fs_read_bytes handles `fs.read_bytes`: returns base64 JSON or
// `vulpi://ipc-bin/<id>` when `binary:true` and a `BinaryStore` is attached.
pub fn (a Adapters) handle_fs_read_bytes(msg ipc.Message) !string {
	a.require_capability(command_fs_read_bytes)!
	return a.handle_fs_read_bytes_v2(msg)
}

// handle_fs_write_bytes handles `fs.write_bytes`: writes base64 bytes or
// consumes a `vulpi://ipc-bin/<id>` payload from the attached `BinaryStore`.
pub fn (a Adapters) handle_fs_write_bytes(msg ipc.Message) !string {
	a.require_capability(command_fs_write_bytes)!
	return a.handle_fs_write_bytes_v2(msg)
}

// handle_log_write handles `log.write`: the payload is the message with
// an optional level prefix, and the result is the rendered log line.
pub fn (a Adapters) handle_log_write(msg ipc.Message) !string {
	a.require_capability(command_log_write)!
	if (a.state != unsafe { nil } && !a.state.has_logger) || a.logger == unsafe { nil } {
		return error('vulpi.plugins.adapters: logger is not configured')
	}
	level, message := parse_log_payload(msg.payload)
	mut logger := a.logger
	accepted := match level {
		.debug { logger.debug(message, []) }
		.info { logger.info(message, []) }
		.warn { logger.warn(message, []) }
		.error { logger.error(message, []) }
	}
	if !accepted {
		return error('vulpi.plugins.adapters: log entry below minimum level "${log.level_name(level)}"')
	}
	return a.logger.lines.last()
}

// handle_os_info handles `os.info`: returns properly JSON-escaped host
// information via `x.json2`.
pub fn (a Adapters) handle_os_info(_msg ipc.Message) !string {
	a.require_capability(command_os_info)!
	return encode_os_info_json(osinfo.info())
}

// register_storage registers `storage.*` commands on `router`.
pub fn register_storage(mut router ipc.Router, a Adapters) {
	router.register(command_storage_get, fn [a] (msg ipc.Message) !string {
		return a.handle_storage_get(msg)!
	})
	router.register(command_storage_set, fn [a] (msg ipc.Message) !string {
		return a.handle_storage_set(msg)!
	})
	router.register(command_storage_delete, fn [a] (msg ipc.Message) !string {
		return a.handle_storage_delete(msg)!
	})
	router.register(command_storage_has, fn [a] (msg ipc.Message) !string {
		return a.handle_storage_has(msg)!
	})
	router.register(command_storage_list, fn [a] (msg ipc.Message) !string {
		return a.handle_storage_list(msg)!
	})
}

// register_i18n registers `i18n.locale` and `i18n.native` on `router`.
pub fn register_i18n(mut router ipc.Router, a Adapters) {
	router.register(command_i18n_locale, fn [a] (msg ipc.Message) !string {
		return a.handle_i18n_locale(msg)!
	})
	router.register(command_i18n_native, fn [a] (msg ipc.Message) !string {
		return a.handle_i18n_native(msg)!
	})
}

// handle_storage_get handles `storage.get`: the payload is the key and
// the result is the stored value.
pub fn (a Adapters) handle_storage_get(msg ipc.Message) !string {
	a.require_capability(command_storage_get)!
	if a.state != unsafe { nil } && !a.state.has_store {
		return error('vulpi.plugins.adapters: store is not configured')
	}
	return a.store.get(msg.payload.trim_space())!
}

// handle_storage_set handles `storage.set`: the payload is
// `<key>\n<value>` and the result is `ok`.
pub fn (a Adapters) handle_storage_set(msg ipc.Message) !string {
	a.require_capability(command_storage_set)!
	if a.state != unsafe { nil } && !a.state.has_store {
		return error('vulpi.plugins.adapters: store is not configured')
	}
	key, value := split_storage_payload(msg.payload)!
	a.store.set(key, value)!
	return a.ok_result()
}

// handle_storage_delete handles `storage.delete`: the payload is the
// key and the result is `ok`.
pub fn (a Adapters) handle_storage_delete(msg ipc.Message) !string {
	a.require_capability(command_storage_delete)!
	if a.state != unsafe { nil } && !a.state.has_store {
		return error('vulpi.plugins.adapters: store is not configured')
	}
	a.store.delete(msg.payload.trim_space())!
	return a.ok_result()
}

// handle_storage_has handles `storage.has`: validates the key and
// returns `'true'` or `'false'`.
pub fn (a Adapters) handle_storage_has(msg ipc.Message) !string {
	a.require_capability(command_storage_has)!
	if a.state != unsafe { nil } && !a.state.has_store {
		return error('vulpi.plugins.adapters: store is not configured')
	}
	key := msg.payload.trim_space()
	storage.validate_key(key)!
	return if a.store.has(key) { 'true' } else { 'false' }
}

// handle_storage_list handles `storage.list`: returns JSON-encoded list
// of stored keys.
pub fn (a Adapters) handle_storage_list(_msg ipc.Message) !string {
	a.require_capability(command_storage_list)!
	if a.state != unsafe { nil } && !a.state.has_store {
		return error('vulpi.plugins.adapters: store is not configured')
	}
	keys := a.store.list()!
	return json2.encode(keys)
}

// register_http registers `http.get` and `http.request` on `router`.
pub fn register_http(mut router ipc.Router, a Adapters) {
	router.register(command_http_get, fn [a] (msg ipc.Message) !string {
		return a.handle_http_get(msg)!
	})
	router.register(command_http_request, fn [a] (msg ipc.Message) !string {
		return a.handle_http_request(msg)!
	})
}

// handle_http_get handles `http.get`: the payload is the URL and the
// result is the fetched body.
pub fn (a Adapters) handle_http_get(msg ipc.Message) !string {
	a.require_capability(command_http_get)!
	return a.http_client.get(msg.payload.trim_space())!
}

// handle_http_request handles `http.request`: decodes JSON options (v1 or v2)
// and returns a JSON-serialized `http.HttpResponse`.
pub fn (a Adapters) handle_http_request(msg ipc.Message) !string {
	a.require_capability(command_http_request)!
	return a.execute_http_request_json(msg.payload)
}

// handle_i18n_locale handles `i18n.locale`: returns properly JSON-escaped
// locale and timezone information via `x.json2`.
pub fn (a Adapters) handle_i18n_locale(_msg ipc.Message) !string {
	a.require_capability(command_i18n_locale)!
	return encode_i18n_locale_json(i18n.info())
}

// handle_i18n_native handles `i18n.native`: returns native OS locale and
// timezone information via `x.json2`.
pub fn (a Adapters) handle_i18n_native(_msg ipc.Message) !string {
	a.require_capability(command_i18n_native)!
	return encode_i18n_locale_json(i18n.native_info())
}

// handle_localhost_status handles `localhost.status`: reports whether the
// loopback server is running, its ephemeral port, and its base URL.
pub fn (a Adapters) handle_localhost_status(_msg ipc.Message) !string {
	a.require_capability(command_localhost_status)!
	mut st := a.state
	st.mu.lock()
	mut srv := st.localhost_server
	st.mu.unlock()
	if isnil(srv) || !srv.is_running() {
		return json2.encode(LocalhostStatusPayload{})
	}
	base := srv.base_url()
	return json2.encode(LocalhostStatusPayload{
		id:       'default'
		running:  true
		port:     int(srv.port())
		base_url: base
		url:      base
	})
}

// handle_localhost_start handles `localhost.start`: starts an explicitly
// loopback-bound (`127.0.0.1:0`) asset and OAuth callback server scoped
// within `a.scoped.root`.
pub fn (a Adapters) handle_localhost_start(msg ipc.Message) !string {
	a.require_capability(command_localhost_start)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed == '' {
		LocalhostStartInput{}
	} else {
		decode_localhost_start_input(trimmed)!
	}
	if inp.port < 0 || inp.port > 65535 {
		return error('vulpi.plugins.adapters: localhost.start port must be 0..65535')
	}
	mut serve_root := ''
	if inp.root_dir.trim_space() != '' {
		serve_root = a.scoped.resolve(inp.root_dir.trim_space())!
	} else if os.is_dir(a.scoped.root) {
		serve_root = a.scoped.root
	}
	mut st := a.state
	st.mu.lock()
	if !isnil(st.localhost_server) && st.localhost_server.is_running() {
		mut existing := st.localhost_server
		st.mu.unlock()
		base := existing.base_url()
		return json2.encode(LocalhostStatusPayload{
			id:       'default'
			running:  true
			port:     int(existing.port())
			base_url: base
			url:      base
		})
	}
	st.mu.unlock()

	mut srv := localhost.new_server(localhost.ServerConfig{
		root_dir:      serve_root
		index_file:    inp.index_file
		host:          '127.0.0.1'
		port:          u16(inp.port)
		callback_path: inp.callback_path
	})!
	port := srv.start()!
	st.mu.lock()
	st.localhost_server = srv
	st.mu.unlock()
	base := srv.base_url()
	return json2.encode(LocalhostStatusPayload{
		id:       'default'
		running:  true
		port:     int(port)
		base_url: base
		url:      base
	})
}

// handle_localhost_stop handles `localhost.stop`: stops the active loopback server.
pub fn (a Adapters) handle_localhost_stop(_msg ipc.Message) !string {
	a.require_capability(command_localhost_stop)!
	a.close_resources()
	return json2.encode(LocalhostStatusPayload{})
}

// handle_oauth_start handles `oauth.start`: creates and starts an OAuth PKCE flow.
pub fn (a Adapters) handle_oauth_start(msg ipc.Message) !string {
	a.require_capability(command_oauth_start)!
	cfg := json2.decode[oauth.ProviderConfig](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid oauth.start JSON: ${err.msg()}')
	}
	mut flow := oauth.new_flow(cfg)!
	req := flow.start_authorization()!
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if st.oauth_flows.len >= max_pending_oauth_flows {
		return error('vulpi.plugins.adapters: too many pending OAuth flows')
	}
	st.oauth_flows[req.state] = flow
	return json2.encode(req)
}

// handle_oauth_callback handles `oauth.callback`: verifies CSRF state and returns token exchange params.
pub fn (a Adapters) handle_oauth_callback(msg ipc.Message) !string {
	a.require_capability(command_oauth_callback)!
	inp := json2.decode[OAuthCallbackInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid oauth.callback JSON: ${err.msg()}')
	}
	mut st := a.state
	st.mu.lock()
	mut flow := st.oauth_flows[inp.state] or {
		st.mu.unlock()
		return error('vulpi.plugins.adapters: unknown OAuth flow state')
	}
	st.oauth_flows.delete(inp.state)
	st.mu.unlock()

	mut params := map[string]string{}
	params['state'] = inp.state
	if inp.code != '' {
		params['code'] = inp.code
	}
	if inp.error != '' {
		params['error'] = inp.error
	}
	if inp.error_description != '' {
		params['error_description'] = inp.error_description
	}
	_ = flow.handle_callback(params)!
	exch := flow.build_token_exchange()!
	return json2.encode(exch)
}

// handle_power_info handles `power.info`: returns battery, AC, and thermal state.
pub fn (a Adapters) handle_power_info(_msg ipc.Message) !string {
	a.require_capability(command_power_info)!
	got := power.info()
	return json2.encode(PowerInfoPayload{
		source:             power.power_source_name(got.source)
		on_battery:         got.on_battery
		has_battery:        got.has_battery
		battery_percent:    got.battery_percent
		thermal:            power.thermal_state_name(got.thermal)
		platform_supported: got.platform_supported
	})
}

// handle_connectivity_info handles `connectivity.info`: returns online/interface metadata.
pub fn (a Adapters) handle_connectivity_info(_msg ipc.Message) !string {
	a.require_capability(command_connectivity_info)!
	got := connectivity.info()
	return json2.encode(ConnectivityPayload{
		status:            connectivity.online_status_name(got.status)
		online:            got.online
		has_default_route: got.has_default_route
		interfaces:        got.interfaces
		transport:         got.transport
	})
}

// handle_printing_print handles `printing.print`: validates options and invokes the print hook.
pub fn (a Adapters) handle_printing_print(msg ipc.Message) !string {
	a.require_capability(command_printing_print)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed == '' {
		PrintInput{}
	} else {
		json2.decode[PrintInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid printing.print JSON: ${err.msg()}')
		}
	}
	opts := printing.PrintOptions{
		window:           inp.window
		silent:           inp.silent
		copies:           inp.copies
		orientation:      printing.parse_orientation(inp.orientation)!
		page_size:        printing.parse_page_size(inp.page_size)!
		print_background: inp.print_background
	}
	mut st := a.state
	st.mu.lock()
	pm := st.print_manager
	st.mu.unlock()
	res := pm.print(opts)!
	return json2.encode(res)
}

// handle_printing_export_pdf handles `printing.export_pdf`: validates options and invokes the PDF hook.
pub fn (a Adapters) handle_printing_export_pdf(msg ipc.Message) !string {
	a.require_capability(command_printing_export_pdf)!
	inp := json2.decode[PdfExportInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid printing.export_pdf JSON: ${err.msg()}')
	}
	opts := printing.PdfExportOptions{
		window:           inp.window
		output_path:      inp.output_path
		orientation:      printing.parse_orientation(inp.orientation)!
		page_size:        printing.parse_page_size(inp.page_size)!
		print_background: inp.print_background
		scale:            inp.scale
	}
	mut st := a.state
	st.mu.lock()
	pm := st.print_manager
	st.mu.unlock()
	res := pm.export_pdf(opts)!
	return json2.encode(res)
}

// handle_process_info handles `process.info`: returns current app PID, uptime, exe, and RSS.
pub fn (a Adapters) handle_process_info(_msg ipc.Message) !string {
	a.require_capability(command_process_info)!
	mut st := a.state
	st.mu.lock()
	tracker := st.process_tracker
	st.mu.unlock()
	snap := tracker.snapshot()
	return json2.encode(snap)
}

// handle_menu_set_accelerators handles `menu.set_accelerators` (`DESK-11`).
pub fn (a Adapters) handle_menu_set_accelerators(msg ipc.Message) !string {
	a.require_capability(command_menu_set_accelerators)!
	trimmed := msg.payload.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.adapters: invalid menu.set_accelerators JSON: empty payload')
	}
	any_val := json2.decode[json2.Any](trimmed) or {
		return error('vulpi.plugins.adapters: invalid menu.set_accelerators JSON: ${err.msg()}')
	}
	if any_val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: menu.set_accelerators expects a JSON object')
	}
	obj := any_val.as_map()
	mut updates := map[string]string{}
	if acc_any := obj['accelerators'] {
		if acc_any !is map[string]json2.Any {
			return error('vulpi.plugins.adapters: menu.set_accelerators accelerators must be an object')
		}
		for k, v in acc_any.as_map() {
			updates[k] = v.str()
		}
	} else if upd_any := obj['updates'] {
		if upd_any !is map[string]json2.Any {
			return error('vulpi.plugins.adapters: menu.set_accelerators updates must be an object')
		}
		for k, v in upd_any.as_map() {
			updates[k] = v.str()
		}
	} else {
		for k, v in obj {
			updates[k] = v.str()
		}
	}
	mut host := a.desktop_host()
	if mut host is hosts.DesktopMenuBatchHost {
		host.menu_set_accelerators(updates)!
		return '{"ok":true}'
	}
	for id, accel in updates {
		host.menu_set_accelerator(id, accel)!
	}
	return '{"ok":true}'
}

// command_specs returns canonical `ipc.CommandSpec` descriptors for
// every non-reserved core adapter command for JSON Schema export and
// TypeScript codegen.
pub fn command_specs() []ipc.CommandSpec {
	mut specs := [
		ipc.CommandSpec{
			command:        command_fs_read
			description:    'Read a UTF-8 text file inside the scoped filesystem root.'
			capability:     command_fs_read
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:         command_fs_write
			description:     'Write a UTF-8 text file inside the scoped filesystem root.'
			capability:      command_fs_write
			payload_format:  'text'
			input_type_name: 'FsWriteInput'
			input_fields:    [
				ipc.FieldSpec{
					name:        'path'
					kind:        .string_type
					description: 'Relative destination path inside the scope root.'
				},
				ipc.FieldSpec{
					name:        'content'
					kind:        .string_type
					description: 'Text content to write.'
				},
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        command_fs_list
			description:    'List entries inside a scoped directory.'
			capability:     command_fs_list
			payload_format: 'text'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:          command_fs_stat
			description:      'Return metadata for a scoped file or directory.'
			capability:       command_fs_stat
			payload_format:   'text'
			output_type_name: 'FsStat'
			output_fields:    [
				ipc.FieldSpec{ name: 'size', kind: .int_type },
				ipc.FieldSpec{ name: 'is_dir', kind: .bool_type },
				ipc.FieldSpec{ name: 'is_file', kind: .bool_type },
				ipc.FieldSpec{ name: 'is_link', kind: .bool_type },
				ipc.FieldSpec{ name: 'modified_at', kind: .int_type },
				ipc.FieldSpec{ name: 'mode', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_fs_mkdir
			description:    'Create a directory (and missing parents) inside the scope root.'
			capability:     command_fs_mkdir
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_fs_remove
			description:    'Remove a file or empty directory inside the scope root.'
			capability:     command_fs_remove
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:         command_fs_copy
			description:     'Copy a regular file inside the scope root.'
			capability:      command_fs_copy
			payload_format:  'json'
			input_type_name: 'FsCopyInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'src', kind: .string_type },
				ipc.FieldSpec{ name: 'dst', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          command_fs_read_bytes
			description:      'Read a binary file as base64 inside the scope root.'
			capability:       command_fs_read_bytes
			payload_format:   'text'
			output_type_name: 'FsReadBytesOutput'
			output_fields:    [
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type },
				ipc.FieldSpec{ name: 'size', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:         command_fs_write_bytes
			description:     'Write a base64-encoded binary file inside the scope root.'
			capability:      command_fs_write_bytes
			payload_format:  'json'
			input_type_name: 'FsWriteBytesInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        command_log_write
			description:    'Write a structured log entry with optional level prefix.'
			capability:     command_log_write
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          command_os_info
			description:      'Query host OS, architecture, CPU cores, memory stats, hostname, and standard directories.'
			capability:       command_os_info
			payload_format:   'empty'
			output_type_name: 'OsInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'os_name', kind: .string_type },
				ipc.FieldSpec{ name: 'arch', kind: .string_type },
				ipc.FieldSpec{ name: 'hostname', kind: .string_type },
				ipc.FieldSpec{ name: 'home_dir', kind: .string_type },
				ipc.FieldSpec{ name: 'temp_dir', kind: .string_type },
				ipc.FieldSpec{ name: 'cpu_cores', kind: .int_type },
				ipc.FieldSpec{ name: 'total_memory_bytes', kind: .int_type },
				ipc.FieldSpec{ name: 'available_memory_bytes', kind: .int_type },
				ipc.FieldSpec{ name: 'config_dir', kind: .string_type },
				ipc.FieldSpec{ name: 'data_dir', kind: .string_type },
				ipc.FieldSpec{ name: 'cache_dir', kind: .string_type },
				ipc.FieldSpec{ name: 'os_version', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'device_model', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'manufacturer', kind: .string_type, required: false },
			]
		},
		ipc.CommandSpec{
			command:        command_storage_get
			description:    'Read a plain JSON KV entry by key.'
			capability:     command_storage_get
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:         command_storage_set
			description:     'Write a plain JSON KV entry by key.'
			capability:      command_storage_set
			payload_format:  'text'
			input_type_name: 'StorageSetInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'key', kind: .string_type },
				ipc.FieldSpec{ name: 'value', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        command_storage_delete
			description:    'Delete a plain JSON KV entry by key.'
			capability:     command_storage_delete
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        command_storage_has
			description:    'Check whether a plain JSON KV entry exists.'
			capability:     command_storage_has
			payload_format: 'text'
			output_kind:    .bool_type
		},
		ipc.CommandSpec{
			command:        command_storage_list
			description:    'List all stored KV keys.'
			capability:     command_storage_list
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          command_i18n_locale
			description:      'Detect host locale and timezone settings from environment.'
			capability:       command_i18n_locale
			payload_format:   'empty'
			output_type_name: 'LocaleInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'locale', kind: .string_type },
				ipc.FieldSpec{ name: 'language', kind: .string_type },
				ipc.FieldSpec{ name: 'region', kind: .string_type },
				ipc.FieldSpec{ name: 'encoding', kind: .string_type },
				ipc.FieldSpec{ name: 'timezone', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_i18n_native
			description:      'Detect native OS locale and timezone settings.'
			capability:       command_i18n_native
			payload_format:   'empty'
			output_type_name: 'NativeLocaleInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'locale', kind: .string_type },
				ipc.FieldSpec{ name: 'language', kind: .string_type },
				ipc.FieldSpec{ name: 'region', kind: .string_type },
				ipc.FieldSpec{ name: 'encoding', kind: .string_type },
				ipc.FieldSpec{ name: 'timezone', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_http_get
			description:    'Execute an allowlisted HTTP(S) GET request with streaming size limits.'
			capability:     command_http_get
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          command_http_request
			description:      'Execute an allowlisted HTTP(S) request supporting methods, headers, timeouts, and size caps.'
			capability:       command_http_request
			payload_format:   'json'
			input_type_name:  'HttpRequestInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'method', kind: .string_type },
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'headers', kind: .object_type, required: false },
				ipc.FieldSpec{ name: 'body', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_bytes', kind: .int_type, required: false },
			]
			output_type_name: 'HttpResponse'
			output_fields:    [
				ipc.FieldSpec{ name: 'status_code', kind: .int_type },
				ipc.FieldSpec{ name: 'headers', kind: .object_type },
				ipc.FieldSpec{ name: 'body', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_localhost_status
			description:      'Query loopback local asset and OAuth callback server status.'
			capability:       command_localhost_status
			payload_format:   'empty'
			output_type_name: 'LocalhostStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'running', kind: .bool_type },
				ipc.FieldSpec{ name: 'port', kind: .int_type },
				ipc.FieldSpec{ name: 'base_url', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_localhost_start
			description:      'Start an explicitly loopback-bound (127.0.0.1:0) asset and OAuth callback server.'
			capability:       command_localhost_start
			payload_format:   'json'
			input_type_name:  'LocalhostStartInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root_dir', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'index_file', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'callback_path', kind: .string_type, required: false },
			]
			output_type_name: 'LocalhostStartStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'running', kind: .bool_type },
				ipc.FieldSpec{ name: 'port', kind: .int_type },
				ipc.FieldSpec{ name: 'base_url', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_localhost_stop
			description:      'Stop the loopback local asset and OAuth callback server.'
			capability:       command_localhost_stop
			payload_format:   'empty'
			output_type_name: 'LocalhostStopStatus'
			output_fields:    [
				ipc.FieldSpec{ name: 'running', kind: .bool_type },
				ipc.FieldSpec{ name: 'port', kind: .int_type },
				ipc.FieldSpec{ name: 'base_url', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_oauth_start
			description:      'Initialize a system-browser OAuth 2.0 PKCE (S256) authorization flow.'
			capability:       command_oauth_start
			payload_format:   'json'
			input_type_name:  'OAuthProviderConfig'
			input_fields:     [
				ipc.FieldSpec{ name: 'client_id', kind: .string_type },
				ipc.FieldSpec{ name: 'auth_endpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'token_endpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'redirect_uri', kind: .string_type },
				ipc.FieldSpec{ name: 'scopes', kind: .array_type, required: false },
			]
			output_type_name: 'OAuthAuthorizationRequest'
			output_fields:    [
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'code_verifier', kind: .string_type },
				ipc.FieldSpec{ name: 'code_challenge', kind: .string_type },
				ipc.FieldSpec{ name: 'code_challenge_method', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_oauth_callback
			description:      'Verify an OAuth PKCE callback state and produce token exchange parameters.'
			capability:       command_oauth_callback
			payload_format:   'json'
			input_type_name:  'OAuthCallbackInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'code', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'error', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'error_description', kind: .string_type, required: false },
			]
			output_type_name: 'OAuthTokenExchangeRequest'
			output_fields:    [
				ipc.FieldSpec{ name: 'grant_type', kind: .string_type },
				ipc.FieldSpec{ name: 'client_id', kind: .string_type },
				ipc.FieldSpec{ name: 'code', kind: .string_type },
				ipc.FieldSpec{ name: 'redirect_uri', kind: .string_type },
				ipc.FieldSpec{ name: 'code_verifier', kind: .string_type },
				ipc.FieldSpec{ name: 'token_endpoint', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_power_info
			description:      'Query host battery level, AC power status, and thermal state.'
			capability:       command_power_info
			payload_format:   'empty'
			output_type_name: 'PowerInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'source', kind: .string_type },
				ipc.FieldSpec{ name: 'on_battery', kind: .bool_type },
				ipc.FieldSpec{ name: 'has_battery', kind: .bool_type },
				ipc.FieldSpec{ name: 'battery_percent', kind: .int_type },
				ipc.FieldSpec{ name: 'thermal', kind: .string_type },
				ipc.FieldSpec{ name: 'platform_supported', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:          command_connectivity_info
			description:      'Query host online/offline status and local network interface metadata.'
			capability:       command_connectivity_info
			payload_format:   'empty'
			output_type_name: 'ConnectivityInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'status', kind: .string_type },
				ipc.FieldSpec{ name: 'online', kind: .bool_type },
				ipc.FieldSpec{ name: 'has_default_route', kind: .bool_type },
				ipc.FieldSpec{ name: 'interfaces', kind: .array_type },
				ipc.FieldSpec{ name: 'transport', kind: .string_type, required: false },
			]
		},
		ipc.CommandSpec{
			command:          command_printing_print
			description:      'Invoke webview print through an attached native print hook.'
			capability:       command_printing_print
			payload_format:   'json'
			input_type_name:  'PrintOptionsInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'window', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'silent', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'copies', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'orientation', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'page_size', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'print_background', kind: .bool_type, required: false },
			]
			output_type_name: 'PrintResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'ok', kind: .bool_type },
				ipc.FieldSpec{ name: 'output_path', kind: .string_type },
				ipc.FieldSpec{ name: 'bytes_written', kind: .int_type },
				ipc.FieldSpec{ name: 'detail', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_printing_export_pdf
			description:      'Export the webview document to a PDF file through an attached native PDF hook.'
			capability:       command_printing_export_pdf
			payload_format:   'json'
			input_type_name:  'PdfExportOptionsInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'window', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'output_path', kind: .string_type },
				ipc.FieldSpec{ name: 'orientation', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'page_size', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'print_background', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'scale', kind: .float_type, required: false },
			]
			output_type_name: 'PdfExportResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'ok', kind: .bool_type },
				ipc.FieldSpec{ name: 'output_path', kind: .string_type },
				ipc.FieldSpec{ name: 'bytes_written', kind: .int_type },
				ipc.FieldSpec{ name: 'detail', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_process_info
			description:      'Inspect current process PID, parent PID, executable path, uptime, and RSS memory.'
			capability:       command_process_info
			payload_format:   'empty'
			output_type_name: 'ProcessInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'pid', kind: .int_type },
				ipc.FieldSpec{ name: 'ppid', kind: .int_type },
				ipc.FieldSpec{ name: 'executable', kind: .string_type },
				ipc.FieldSpec{ name: 'cwd', kind: .string_type },
				ipc.FieldSpec{ name: 'uptime_ms', kind: .int_type },
				ipc.FieldSpec{ name: 'rss_bytes', kind: .int_type },
			]
		},
	]
	specs << window_command_specs()
	specs << extended_command_specs()
	specs << track_c_command_specs()
	specs << ipc.CommandSpec{
		command:         command_menu_set_accelerators
		description:     'Batch-update keyboard accelerators for multiple native menu items atomically.'
		capability:      command_menu_set_accelerators
		payload_format:  'json'
		input_type_name: 'MenuSetAcceleratorsInput'
		input_fields:    [
			ipc.FieldSpec{ name: 'updates', kind: .object_type },
		]
		output_kind:     .string_type
	}
	specs << sidecar_command_specs()
	specs << mobile_command_specs()
	return specs
}

// split_storage_payload splits a `storage.set` payload at its first newline.
fn split_storage_payload(payload string) !(string, string) {
	nl := payload.index('\n') or {
		return error('vulpi.plugins.adapters: storage.set payload must be "<key>\\n<value>"')
	}
	key := payload[..nl].trim_space()
	if key == '' {
		return error('vulpi.plugins.adapters: storage.set payload key must not be empty')
	}
	return key, payload[nl + 1..]
}

// split_write_payload splits an `fs.write` payload at its first newline.
fn split_write_payload(payload string) !(string, string) {
	nl := payload.index('\n') or {
		return error('vulpi.plugins.adapters: fs.write payload must be "<path>\\n<content>"')
	}
	path := payload[..nl].trim_space()
	if path == '' {
		return error('vulpi.plugins.adapters: fs.write payload path must not be empty')
	}
	return path, payload[nl + 1..]
}

// parse_log_payload splits an optional level prefix from a log message.
fn parse_log_payload(payload string) (log.Level, string) {
	if payload.starts_with('debug:') {
		return log.Level.debug, payload['debug:'.len..].trim_space()
	}
	if payload.starts_with('info:') {
		return log.Level.info, payload['info:'.len..].trim_space()
	}
	if payload.starts_with('warn:') {
		return log.Level.warn, payload['warn:'.len..].trim_space()
	}
	if payload.starts_with('error:') {
		return log.Level.error, payload['error:'.len..].trim_space()
	}
	return log.Level.info, payload
}

// command_grant_check is the IPC command for verifying dynamic path grants.
pub const command_grant_check = 'grant.check'

// command_grant_list is the IPC command for listing active dynamic path grants.
pub const command_grant_list = 'grant.list'

// command_grant_revoke is the IPC command for revoking a dynamic path grant.
pub const command_grant_revoke = 'grant.revoke'

// command_asset_register is the IPC command for registering an `asset://` file handle.
pub const command_asset_register = 'asset.register'

// command_asset_revoke is the IPC command for revoking a registered `asset://` handle.
pub const command_asset_revoke = 'asset.revoke'

// command_fs_move is the IPC command for moving/renaming scoped or cross-root files.
pub const command_fs_move = 'fs.move'

// command_fs_tree is the IPC command for enumerating a bounded directory tree.
pub const command_fs_tree = 'fs.tree'

// command_fs_canonical_path is the IPC command for resolving canonical scoped paths.
pub const command_fs_canonical_path = 'fs.canonical_path'

// command_fs_temp_folders is the IPC command for listing app temporary directories.
pub const command_fs_temp_folders = 'fs.temp_folders'

// command_fs_export_file is the IPC command for exporting a scoped file atomically.
pub const command_fs_export_file = 'fs.export_file'

// command_http_request_v2 is the v2 IPC command for HTTP requests with structured bodies and redirects.
pub const command_http_request_v2 = 'http.request_v2'

// command_http_stream is the IPC command for streaming HTTP/SSE responses onto a channel.
pub const command_http_stream = 'http.stream'

// command_http_cancel is the IPC command for cancelling an active HTTP stream.
pub const command_http_cancel = 'http.cancel'

// command_http_download is the IPC command for direct-to-disk streaming HTTP downloads.
pub const command_http_download = 'http.download'

// command_confinement_capabilities is the IPC command for probing OS confinement primitives.
pub const command_confinement_capabilities = 'confinement.capabilities'

// command_opener_open_url is the IPC command for opening an external https/http/mailto URL.
pub const command_opener_open_url = 'opener.open_url'

// command_opener_open_path is the IPC command for opening a scoped/granted local path.
pub const command_opener_open_path = 'opener.open_path'

// command_opener_reveal_in_dir is the IPC command for revealing a scoped/granted path in the file manager.
pub const command_opener_reveal_in_dir = 'opener.reveal_in_dir'

// command_idle_start is the IPC command for eagerly initializing OS user idle monitoring (`DESK-1`).
pub const command_idle_start = 'idle.start'

// command_idle_user_idle_ms is the IPC command for querying OS user inactivity in milliseconds.
pub const command_idle_user_idle_ms = 'idle.user_idle_ms'

// command_paths_resolve_resource is the IPC command for resolving a bundled resource path.
pub const command_paths_resolve_resource = 'paths.resolve_resource'

// command_paths_resource_dir is the IPC command for querying the application resource directory.
pub const command_paths_resource_dir = 'paths.resource_dir'

// command_paths_executable_dir is the IPC command for querying the executable directory.
pub const command_paths_executable_dir = 'paths.executable_dir'

// command_paths_app_data_dir is the IPC command for querying the app data directory.
pub const command_paths_app_data_dir = 'paths.app_data_dir'

// command_paths_app_config_dir is the IPC command for querying the app config directory.
pub const command_paths_app_config_dir = 'paths.app_config_dir'

// command_paths_app_cache_dir is the IPC command for querying the app cache directory.
pub const command_paths_app_cache_dir = 'paths.app_cache_dir'

// command_paths_app_log_dir is the IPC command for querying the app log directory.
pub const command_paths_app_log_dir = 'paths.app_log_dir'

// command_paths_home_dir is the IPC command for querying the user home directory.
pub const command_paths_home_dir = 'paths.home_dir'

// command_paths_temp_dir is the IPC command for querying the OS temporary directory.
pub const command_paths_temp_dir = 'paths.temp_dir'

// ChannelEmitFn delivers channel streaming events (`channel:<id>:<kind>`) to a webview.
pub type ChannelEmitFn = fn (channel_id string, kind ipc.ChannelEventKind, payload_json string)

// AssetRegisterResult holds the canonical `asset://` URL and ID for a registered file.
pub type AssetRegisterResult = hosts.AssetRegisterResult

// AssetHost decouples `vulpi.plugins.adapters` from `vulpi.webview` native GUI
// headers so pure-V builds compile without GTK/WebKit/WebView2 dependencies.
pub type AssetHost = hosts.AssetHost

// DefaultAssetHost provides a pure-V `AssetHost` backed by `GrantRegistry`.
struct DefaultAssetHost {
mut:
	grants  &capabilities.GrantRegistry = unsafe { nil }
	assets  map[string]string // url -> id
	paths   map[string]string // url -> real_fp
	by_id   map[string]string // id -> url
	next_id u64 = 1
}

fn new_default_asset_host() hosts.AssetHost {
	return &DefaultAssetHost{}
}

fn (mut d DefaultAssetHost) register_scoped_asset(path string, _mime_type string, webview_id string, _max_age_seconds int) !hosts.AssetRegisterResult {
	cleaned := capabilities.clean_grant_path(path)!
	if !os.is_file(cleaned) {
		return error('vulpi.plugins.adapters: asset file does not exist: "${path}"')
	}
	real_fp := os.real_path(cleaned)
	if !isnil(d.grants) {
		mut gr := unsafe { d.grants }
		if !gr.check(real_fp, .read, webview_id) {
			return error('vulpi.plugins.adapters: asset grant denied for "${real_fp}"')
		}
	}
	url := 'asset://localhost/' + encode_asset_uri_part(real_fp)
	id := 'asset-${d.next_id}'
	d.next_id++
	d.assets[url] = id
	d.paths[url] = real_fp
	d.by_id[id] = url
	return hosts.AssetRegisterResult{
		url: url
		id:  id
	}
}

fn (mut d DefaultAssetHost) revoke_scoped_asset(target string) bool {
	t := target.trim_space()
	if t == '' {
		return false
	}
	if url := d.by_id[t] {
		d.by_id.delete(t)
		d.assets.delete(url)
		d.paths.delete(url)
		return true
	}
	if id := d.assets[t] {
		d.assets.delete(t)
		d.by_id.delete(id)
		d.paths.delete(t)
		return true
	}
	return false
}

fn encode_asset_uri_part(raw string) string {
	norm := raw.replace('\\', '/')
	mut out := []u8{cap: norm.len * 2}
	for ch in norm.bytes() {
		is_unreserved := (ch >= `A` && ch <= `Z`) || (ch >= `a` && ch <= `z`)
			|| (ch >= `0` && ch <= `9`) || ch == `-` || ch == `_` || ch == `.` || ch == `~`
			|| ch == `/`
		if is_unreserved {
			out << ch
		} else {
			out << `%`
			hex := '0123456789ABCDEF'
			out << hex[ch >> 4]
			out << hex[ch & 0x0f]
		}
	}
	return out.bytestr()
}

// noop_channel_emit is the default no-op channel emitter until a runtime binds a view.
fn noop_channel_emit(_channel_id string, _kind ipc.ChannelEventKind, _payload_json string) {}

// new_adapters_state initializes shared Track B+D+F runtime state for `scoped_root`.
fn new_adapters_state(scoped_root string) &AdaptersState {
	mut rc := fs.default_root_config('vulpi')
	rc.resource_dir = paths.discover_resource_dir(os.executable(), rc.app_id, os.getenv('VULPI_RESOURCES_DIR'))
	if scoped_root.trim_space() != '' {
		rc.app_dir = scoped_root.trim_right('/\\')
	}
	mut gr := capabilities.new_grant_registry()
	mut host := &DefaultAssetHost{
		grants: gr
	}
	return &AdaptersState{
		grants:         gr
		asset_host:     host
		root_config:    rc
		stream_mgr:     http.new_stream_manager()
		channel_emit:   noop_channel_emit
		executable_dir: os.dir(os.executable())
	}
}

// set_grants attaches an external `GrantRegistry` to `a`.
pub fn (a Adapters) set_grants(mut gr capabilities.GrantRegistry) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.grants = &gr
	if mut st.asset_host is DefaultAssetHost {
		st.asset_host.grants = &gr
	}
}

// grants returns the active `GrantRegistry` bound to `a`.
pub fn (a Adapters) grants() &capabilities.GrantRegistry {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.grants
}

// set_asset_host attaches a runtime `AssetHost` (for example `webview.AssetRegistry`).
pub fn (a Adapters) set_asset_host(host hosts.AssetHost) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.asset_host = host
}

// set_root_config overrides the multi-root directory configuration on `a`.
pub fn (a Adapters) set_root_config(cfg fs.RootConfig) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.root_config = cfg
	if cfg.resource_dir.trim_space() != '' {
		st.resource_dir_overridden = true
	}
}

// set_binary_store attaches a `BinaryStore` (`vulpi://ipc-bin/`) for binary FS IPC.
pub fn (a Adapters) set_binary_store(mut bs ipc.BinaryStore) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.binary_store = &bs
}

// set_channel_emitter attaches a callback delivering `channel:<id>:<kind>` events.
pub fn (a Adapters) set_channel_emitter(cb hosts.ChannelEmitFn) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.channel_emit = cb
}

// set_opener_dispatch overrides the `opener` OS dispatcher (used by tests).
pub fn (a Adapters) set_opener_dispatch(dispatch opener.OpenerDispatchFn) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.opener_dispatch = dispatch
}

// set_opener_allowed_open_with configures the explicit host allowlist of
// approved viewer IDs/paths permitted in `opener.open_url` / `opener.open_path`.
pub fn (a Adapters) set_opener_allowed_open_with(allowed []string) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.opener_allowed_open_with = allowed.clone()
}

// set_idle_query overrides the `idle.user_idle_ms` probe (used by tests).
pub fn (a Adapters) set_idle_query(query idle.IdleQueryFn) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.idle_query = query
}

// set_executable_dir overrides `paths.executable_dir` (used by tests).
pub fn (a Adapters) set_executable_dir(dir string) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.executable_dir = dir
	if !st.resource_dir_overridden && dir.trim_space() != '' {
		exe_path := os.join_path(dir, st.app_id)
		st.root_config.resource_dir = paths.discover_resource_dir(exe_path, st.app_id,
			os.getenv('VULPI_RESOURCES_DIR'))
	}
}

// set_app_id binds the host application identifier enforced by `secure_storage.*`.
pub fn (a Adapters) set_app_id(app_id string) {
	trimmed := app_id.trim_space()
	if trimmed == '' {
		return
	}
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.app_id = trimmed
	st.root_config.app_id = trimmed
	if !st.resource_dir_overridden {
		exe_path := if st.executable_dir != '' {
			os.join_path(st.executable_dir, trimmed)
		} else {
			os.executable()
		}
		st.root_config.resource_dir = paths.discover_resource_dir(exe_path, trimmed,
			os.getenv('VULPI_RESOURCES_DIR'))
	}
}

fn (a Adapters) host_app_id() string {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	if st.app_id.trim_space() != '' {
		return st.app_id.trim_space()
	}
	if st.root_config.app_id.trim_space() != '' {
		return st.root_config.app_id.trim_space()
	}
	return 'vulpi'
}

fn (a Adapters) resolve_webview_id(requested string) !string {
	req := requested.trim_space()
	if req != '' && req != a.window {
		return error('vulpi.plugins.adapters: webview_id "${req}" does not match caller window "${a.window}"')
	}
	return a.window
}

fn (a Adapters) resolve_secure_storage_app_id(requested string) !string {
	host_id := a.host_app_id()
	req := requested.trim_space()
	if req != '' && req != host_id {
		return error('vulpi.plugins.adapters: secure_storage app_id "${req}" does not match host app_id "${host_id}"')
	}
	return host_id
}

struct FsRootPathInput {
	root  string
	path  string
	token string
}

struct FsRootWriteInput {
	root    string
	path    string
	token   string
	content string
}

struct FsRootCopyInput {
	root     string
	dst_root string
	src      string
	dst      string
}

struct FsTreeInput {
	root        string
	path        string
	depth       int = 8
	max_entries int = 10000
}

struct FsExportInput {
	root      string
	src       string
	dst       string
	token     string
	overwrite bool
}

struct FsReadBytesInput {
	root   string
	path   string
	token  string
	binary bool
}

struct FsWriteBytesV2Input {
mut:
	root        string
	path        string
	token       string
	data_b64    string
	binary_url  string
	binary_id   string
	total_bytes int = -1
}

struct BinaryUrlPayload {
	binary_url string
	size       int
}

struct GrantCheckInput {
	path       string
	mode       string = 'read'
	webview_id string
}

struct GrantRevokeInput {
	id string
}

struct AssetRegisterInput {
	path            string
	mime_type       string
	webview_id      string
	max_age_seconds int
}

struct AssetRegisterOutput {
	url string
	id  string
}

struct AssetRevokeInput {
	target string
}

struct HttpCancelInput {
	stream_id string
}

struct HttpDownloadInput {
	url                               string
	root                              string
	path                              string
	method                            string = 'GET'
	headers                           map[string]string
	redirects                         string
	redirect_policy                   string
	max_redirects                     int = 10
	max_bytes                         u64
	content_types                     []string
	timeout_ms                        int
	request_timeout_ms                int
	total_timeout_ms                  int
	idle_timeout_ms                   int
	connect_timeout_ms                int
	no_timeout                        bool
	no_cross_origin_body_redirect     bool
	cross_origin_body_redirect_policy string
	proxy_url                         string
	auto_decompress                   ?bool
}

struct OpenerUrlInput {
	url              string
	open_with        string
	restore_host_env ?bool
	env              map[string]string
	cwd              string
}

struct OpenerPathInput {
	root             string
	path             string
	open_with        string
	exact            bool
	restore_host_env ?bool
	env              map[string]string
	cwd              string
}

struct PathsResolveInput {
	path string
}

// multi_root builds a `fs.MultiRootFs` bound to current adapter config and grants.
fn (a Adapters) multi_root() fs.MultiRootFs {
	mut st := a.state
	st.mu.lock()
	rc := st.root_config
	gr := st.grants
	st.mu.unlock()
	mut mr := fs.new_multi_root_fs(rc)
	if !isnil(gr) {
		mr.attach_grants(gr)
	}
	return mr
}

// path_resolver builds a `paths.PathResolver` from current adapter state.
fn (a Adapters) path_resolver() paths.PathResolver {
	mut st := a.state
	st.mu.lock()
	rc := st.root_config
	exe := st.executable_dir
	st.mu.unlock()
	return paths.PathResolver{
		root_config:    rc
		executable_dir: if exe != '' { exe } else { os.dir(os.executable()) }
	}
}

// resolve_fs_scope resolves `(root_name, path)` using `a.scoped` for standard
// relative default-root requests and `MultiRootFs` + `GrantRegistry` for named
// roots, dynamic-granted absolute paths, Android `content://` URIs, or
// `file://` security-scoped URLs.
fn (a Adapters) resolve_fs_scope(root_name string, path string, mode capabilities.GrantMode) !(fs.ScopedFs, string) {
	trimmed_root := root_name.trim_space()
	if trimmed_root == '' && !os.is_abs_path(path) && !capabilities.is_content_uri(path)
		&& !capabilities.is_file_uri(path) {
		if a.state != unsafe { nil } && !a.state.has_scoped_fs {
			return error('vulpi.plugins.adapters: fs_root is not configured')
		}
		return a.scoped, path
	}
	mr := a.multi_root()
	return mr.resolve_access(trimmed_root, path, mode, a.window)
}

// resolve_fs_token_scope validates and consumes a one-time `PickedTargetToken`
// (`SEC-6`) and resolves a `ScopedFs` + relative filename confined exclusively
// to that exact target path.
fn (a Adapters) resolve_fs_token_scope(root_name string, raw_path string, token string, mode capabilities.GrantMode) !(fs.ScopedFs, string) {
	if root_name.trim_space() != '' {
		return error('vulpi.plugins.adapters: exact picked target token cannot be combined with a named root')
	}
	mut gr := a.grants()
	if isnil(gr) {
		return error('vulpi.plugins.adapters: GrantRegistry unavailable for picked target token validation')
	}
	consumed := gr.consume_picked_target_token_by_id(token, raw_path, mode, a.window)!
	if capabilities.is_content_uri(consumed.raw_path) {
		return fs.new_content_uri_fs(consumed.raw_path)!, ''
	}
	resolved_raw := if capabilities.is_file_uri(consumed.raw_path) {
		capabilities.clean_grant_path(consumed.raw_path)!
	} else {
		consumed.raw_path
	}
	if os.is_dir(resolved_raw) {
		return error('vulpi.plugins.adapters: exact picked target token path must not be a directory')
	}
	if !os.is_abs_path(resolved_raw) {
		if a.state != unsafe { nil } && !a.state.has_scoped_fs {
			return error('vulpi.plugins.adapters: fs_root is not configured')
		}
		return a.scoped, resolved_raw
	}
	parent := os.dir(resolved_raw)
	leaf := os.file_name(resolved_raw)
	if leaf == '' || leaf == '.' || leaf == '..' {
		return error('vulpi.plugins.adapters: invalid exact picked target filename "${consumed.raw_path}"')
	}
	return fs.new_scoped_fs(parent)!, leaf
}

// register_extended_plugins registers all Track B+D+F IPC commands on `router`.
pub fn register_extended_plugins(mut router ipc.Router, a Adapters) {
	// Dynamic Grants
	router.register(command_grant_check, fn [a] (msg ipc.Message) !string {
		return a.handle_grant_check(msg)!
	})
	router.register(command_grant_list, fn [a] (msg ipc.Message) !string {
		return a.handle_grant_list(msg)!
	})
	router.register(command_grant_revoke, fn [a] (msg ipc.Message) !string {
		return a.handle_grant_revoke(msg)!
	})
	// AssetRegistry (`asset://`)
	router.register(command_asset_register, fn [a] (msg ipc.Message) !string {
		return a.handle_asset_register(msg)!
	})
	router.register(command_asset_revoke, fn [a] (msg ipc.Message) !string {
		return a.handle_asset_revoke(msg)!
	})
	// Hardened Multi-Root FS
	router.register(command_fs_move, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_move(msg)!
	})
	router.register(command_fs_tree, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_tree(msg)!
	})
	router.register(command_fs_canonical_path, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_canonical_path(msg)!
	})
	router.register(command_fs_temp_folders, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_temp_folders(msg)!
	})
	router.register(command_fs_export_file, fn [a] (msg ipc.Message) !string {
		return a.handle_fs_export_file(msg)!
	})
	// HTTP v2 + Streaming + Download
	router.register(command_http_request_v2, fn [a] (msg ipc.Message) !string {
		return a.handle_http_request_v2(msg)!
	})
	router.register(command_http_stream, fn [a] (msg ipc.Message) !string {
		return a.handle_http_stream(msg)!
	})
	router.register(command_http_cancel, fn [a] (msg ipc.Message) !string {
		return a.handle_http_cancel(msg)!
	})
	router.register(command_http_download, fn [a] (msg ipc.Message) !string {
		return a.handle_http_download(msg)!
	})
	// Confinement
	router.register(command_confinement_capabilities, fn [a] (msg ipc.Message) !string {
		return a.handle_confinement_capabilities(msg)!
	})
	// Opener
	router.register(command_opener_open_url, fn [a] (msg ipc.Message) !string {
		return a.handle_opener_open_url(msg)!
	})
	router.register(command_opener_open_path, fn [a] (msg ipc.Message) !string {
		return a.handle_opener_open_path(msg)!
	})
	router.register(command_opener_reveal_in_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_opener_reveal_in_dir(msg)!
	})
	// Idle
	router.register(command_idle_start, fn [a] (msg ipc.Message) !string {
		return a.handle_idle_start(msg)!
	})
	router.register(command_idle_user_idle_ms, fn [a] (msg ipc.Message) !string {
		return a.handle_idle_user_idle_ms(msg)!
	})
	// Paths
	router.register(command_paths_resolve_resource, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_resolve_resource(msg)!
	})
	router.register(command_paths_resource_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_resource_dir(msg)!
	})
	router.register(command_paths_executable_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_executable_dir(msg)!
	})
	router.register(command_paths_app_data_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_app_data_dir(msg)!
	})
	router.register(command_paths_app_config_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_app_config_dir(msg)!
	})
	router.register(command_paths_app_cache_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_app_cache_dir(msg)!
	})
	router.register(command_paths_app_log_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_app_log_dir(msg)!
	})
	router.register(command_paths_home_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_home_dir(msg)!
	})
	router.register(command_paths_temp_dir, fn [a] (msg ipc.Message) !string {
		return a.handle_paths_temp_dir(msg)!
	})
	register_sidecar_commands(mut router, a)
}

// register_extended_plugins_with_specs registers all Track B+D+F and Track C-2
// `sidecar.*` IPC handlers and canonical `ipc.CommandSpec` descriptors on `router`.
pub fn register_extended_plugins_with_specs(mut router ipc.Router, a Adapters) ! {
	register_extended_plugins(mut router, a)
	for spec in extended_command_specs() {
		router.register_spec(spec)!
	}
	register_sidecar_commands_with_specs(mut router, a)!
}

// handle_grant_check handles `grant.check`.
pub fn (a Adapters) handle_grant_check(msg ipc.Message) !string {
	a.require_capability(command_grant_check)!
	inp := json2.decode[GrantCheckInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid grant.check JSON: ${err.msg()}')
	}
	mode := capabilities.parse_grant_mode(if inp.mode == '' { 'read' } else { inp.mode })!
	wv := a.resolve_webview_id(inp.webview_id)!
	mut gr := a.grants()
	if isnil(gr) {
		return 'false'
	}
	return if gr.check(inp.path, mode, wv) { 'true' } else { 'false' }
}

// handle_grant_list handles `grant.list`.
pub fn (a Adapters) handle_grant_list(_msg ipc.Message) !string {
	a.require_capability(command_grant_list)!
	mut gr := a.grants()
	if isnil(gr) {
		return '[]'
	}
	return json2.encode(gr.list_active(time.now().unix()))
}

// handle_grant_revoke handles `grant.revoke`.
pub fn (a Adapters) handle_grant_revoke(msg ipc.Message) !string {
	a.require_capability(command_grant_revoke)!
	trimmed := msg.payload.trim_space()
	id := if trimmed.starts_with('{') {
		inp := json2.decode[GrantRevokeInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid grant.revoke JSON: ${err.msg()}')
		}
		inp.id
	} else {
		trimmed
	}
	mut gr := a.grants()
	if isnil(gr) {
		return 'false'
	}
	return if gr.revoke(id) { 'true' } else { 'false' }
}

// handle_asset_register handles `asset.register`.
pub fn (a Adapters) handle_asset_register(msg ipc.Message) !string {
	a.require_capability(command_asset_register)!
	inp := json2.decode[AssetRegisterInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid asset.register JSON: ${err.msg()}')
	}
	wv := a.resolve_webview_id(inp.webview_id)!
	mut st := a.state
	st.mu.lock()
	mut host := st.asset_host
	st.mu.unlock()
	entry := host.register_scoped_asset(inp.path, inp.mime_type, wv, inp.max_age_seconds)!
	return json2.encode(AssetRegisterOutput{
		url: entry.url
		id:  entry.id
	})
}

// handle_asset_revoke handles `asset.revoke`.
pub fn (a Adapters) handle_asset_revoke(msg ipc.Message) !string {
	a.require_capability(command_asset_revoke)!
	trimmed := msg.payload.trim_space()
	target := if trimmed.starts_with('{') {
		inp := json2.decode[AssetRevokeInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid asset.revoke JSON: ${err.msg()}')
		}
		inp.target
	} else {
		trimmed
	}
	mut st := a.state
	st.mu.lock()
	mut host := st.asset_host
	st.mu.unlock()
	return if host.revoke_scoped_asset(target) { 'true' } else { 'false' }
}

// handle_fs_copy_json executes multi-root-aware `fs.copy` JSON payloads.
fn (a Adapters) handle_fs_copy_json(trimmed string) !string {
	inp := json2.decode[FsRootCopyInput](trimmed) or {
		return error('vulpi.plugins.adapters: invalid fs.copy JSON: ${err.msg()}')
	}
	if inp.root.trim_space() == '' && inp.dst_root.trim_space() == ''
		&& !os.is_abs_path(inp.src) && !os.is_abs_path(inp.dst)
		&& !capabilities.is_content_uri(inp.src) && !capabilities.is_content_uri(inp.dst)
		&& !capabilities.is_file_uri(inp.src) && !capabilities.is_file_uri(inp.dst) {
		a.scoped.copy(inp.src, inp.dst)!
		return 'ok'
	}
	dst_r := if inp.dst_root != '' { inp.dst_root } else { inp.root }
	a.multi_root().copy_between(inp.root, inp.src, dst_r, inp.dst, a.window)!
	return 'ok'
}

// handle_fs_move handles `fs.move`: moves files within or across allowed roots.
pub fn (a Adapters) handle_fs_move(msg ipc.Message) !string {
	a.require_capability(command_fs_move)!
	inp := json2.decode[FsRootCopyInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid fs.move JSON: ${err.msg()}')
	}
	if inp.root.trim_space() == '' && inp.dst_root.trim_space() == ''
		&& !os.is_abs_path(inp.src) && !os.is_abs_path(inp.dst)
		&& !capabilities.is_content_uri(inp.src) && !capabilities.is_content_uri(inp.dst)
		&& !capabilities.is_file_uri(inp.src) && !capabilities.is_file_uri(inp.dst) {
		a.scoped.move(inp.src, inp.dst)!
		return 'ok'
	}
	dst_r := if inp.dst_root != '' { inp.dst_root } else { inp.root }
	a.multi_root().move_between(inp.root, inp.src, dst_r, inp.dst, a.window)!
	return 'ok'
}

// handle_fs_tree handles `fs.tree`: returns JSON `[]fs.FileTreeNode`.
pub fn (a Adapters) handle_fs_tree(msg ipc.Message) !string {
	a.require_capability(command_fs_tree)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed == '' {
		FsTreeInput{}
	} else if trimmed.starts_with('{') {
		json2.decode[FsTreeInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.tree JSON: ${err.msg()}')
		}
	} else {
		FsTreeInput{
			path: trimmed
		}
	}
	scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .read)!
	nodes := scoped.tree(rel, fs.TreeOptions{
		depth:       inp.depth
		max_entries: inp.max_entries
	})!
	return json2.encode(nodes)
}

// handle_fs_canonical_path handles `fs.canonical_path`.
pub fn (a Adapters) handle_fs_canonical_path(msg ipc.Message) !string {
	a.require_capability(command_fs_canonical_path)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed.starts_with('{') {
		json2.decode[FsRootPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.canonical_path JSON: ${err.msg()}')
		}
	} else {
		FsRootPathInput{
			path: trimmed
		}
	}
	scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .read)!
	return scoped.canonical_path(rel)
}

// handle_fs_temp_folders handles `fs.temp_folders`.
pub fn (a Adapters) handle_fs_temp_folders(_msg ipc.Message) !string {
	a.require_capability(command_fs_temp_folders)!
	return json2.encode(a.multi_root().temp_folders())
}

// handle_fs_export_file handles `fs.export_file`.
pub fn (a Adapters) handle_fs_export_file(msg ipc.Message) !string {
	a.require_capability(command_fs_export_file)!
	inp := json2.decode[FsExportInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid fs.export_file JSON: ${err.msg()}')
	}
	if inp.token.trim_space() != '' {
		src_fs, src_rel := a.resolve_fs_scope(inp.root, inp.src, .read)!
		data := src_fs.read_bytes(src_rel)!
		dst_scope, dst_leaf := a.resolve_fs_token_scope('', inp.dst, inp.token, .write)!
		if !inp.overwrite && dst_scope.exists(dst_leaf) {
			return error('vulpi.plugins.fs: export destination already exists: "${dst_leaf}"')
		}
		dst_scope.write_bytes_atomic(dst_leaf, data, 0o600)!
		return dst_scope.canonical_path(dst_leaf)
	}
	if inp.root.trim_space() == '' && !os.is_abs_path(inp.src)
		&& !capabilities.is_content_uri(inp.src) && !capabilities.is_file_uri(inp.src) {
		mr := a.multi_root()
		if !isnil(a.grants()) && !a.grants().check(inp.dst, .write, a.window) {
			return error('vulpi.plugins.fs: export destination denied by grant registry: "${inp.dst}"')
		}
		_ = mr
		return a.scoped.export_file(inp.src, inp.dst, fs.ExportOptions{
			overwrite: inp.overwrite
		})
	}
	return a.multi_root().export_file(inp.root, inp.src, inp.dst, fs.ExportOptions{
		overwrite: inp.overwrite
	}, a.window)
}

// handle_fs_read_bytes_v2 supports legacy string paths, multi-root JSON, one-time tokens, and `BinaryStore`.
fn (a Adapters) handle_fs_read_bytes_v2(msg ipc.Message) !string {
	trimmed := msg.payload.trim_space()
	inp := if trimmed.starts_with('{') {
		json2.decode[FsReadBytesInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.read_bytes JSON: ${err.msg()}')
		}
	} else {
		FsReadBytesInput{
			path: trimmed
		}
	}
	scoped, rel := if inp.token.trim_space() != '' {
		a.resolve_fs_token_scope(inp.root, inp.path, inp.token, .read)!
	} else {
		a.resolve_fs_scope(inp.root, inp.path, .read)!
	}
	data := scoped.read_bytes(rel)!
	if inp.binary {
		mut st := a.state
		st.mu.lock()
		mut bs := st.binary_store
		seq := st.next_bin_seq
		st.next_bin_seq++
		st.mu.unlock()
		if !isnil(bs) {
			uri := bs.put(ipc.BinaryPayload{
				id:        'fs-${seq}'
				mime_type: 'application/octet-stream'
				data:      data
			})!
			return json2.encode(BinaryUrlPayload{
				binary_url: uri
				size:       data.len
			})
		}
	}
	return json2.encode(BinaryReadPayload{
		data_b64: base64.encode(data)
		size:     data.len
	})
}

// merge_fs_write_meta_map merges optional metadata fields (`root`, `path`,
// `data_b64`, `binary_url`, `binary_id`) from a map into `inp` without
// overwriting already-populated values.
fn merge_fs_write_meta_map(mut inp FsWriteBytesV2Input, m map[string]json2.Any) {
	if inp.root == '' {
		if v := m['root'] {
			if v is string {
				inp.root = v
			}
		}
	}
	if inp.path == '' {
		if v := m['path'] {
			if v is string {
				inp.path = v
			}
		}
	}
	if inp.token == '' {
		if v := m['token'] {
			if v is string {
				inp.token = v
			}
		}
	}
	if inp.data_b64 == '' {
		if v := m['data_b64'] {
			if v is string {
				inp.data_b64 = v
			}
		}
	}
	if inp.binary_url == '' {
		if v := m['binary_url'] {
			if v is string {
				inp.binary_url = v
			}
		}
	}
	if inp.binary_id == '' {
		if v := m['binary_id'] {
			if v is string {
				inp.binary_id = v
			}
		}
	}
}

// decode_fs_write_bytes_v2_input decodes both flat `fs.write_bytes` JSON payloads
// (`{ root, path, data_b64 | binary_url }`) and `invokeBinary` `BinaryEnvelope`
// payloads carrying metadata in top-level fields or nested `args` / `meta` / `metadata`.
fn decode_fs_write_bytes_v2_input(payload string) !FsWriteBytesV2Input {
	any_val := json2.decode[json2.Any](payload) or {
		return error('vulpi.plugins.adapters: invalid fs.write_bytes JSON: ${err.msg()}')
	}
	if any_val !is map[string]json2.Any {
		return error('vulpi.plugins.adapters: invalid fs.write_bytes JSON: expected object')
	}
	obj := any_val.as_map()
	mut inp := FsWriteBytesV2Input{}
	merge_fs_write_meta_map(mut inp, obj)
	if tb := obj['total_bytes'] {
		if tb is int {
			inp.total_bytes = tb
		} else if tb is i64 {
			inp.total_bytes = int(tb)
		}
	}
	for meta_key in ['args', 'meta', 'metadata'] {
		if meta_val := obj[meta_key] {
			if meta_val is map[string]json2.Any {
				merge_fs_write_meta_map(mut inp, meta_val.as_map())
			} else if meta_val is string {
				trimmed := meta_val.trim_space()
				if trimmed.starts_with('{') {
					nested := json2.decode[json2.Any](trimmed) or { continue }
					if nested is map[string]json2.Any {
						merge_fs_write_meta_map(mut inp, nested.as_map())
					}
				}
			}
		}
	}
	return inp
}

// handle_fs_write_bytes_v2 supports multi-root JSON, one-time tokens, `invokeBinary` metadata
// (`args` / `meta` / top-level `BinaryEnvelope`), Base64, and `BinaryStore` (`vulpi://ipc-bin/`).
fn (a Adapters) handle_fs_write_bytes_v2(msg ipc.Message) !string {
	inp := decode_fs_write_bytes_v2_input(msg.payload)!
	if inp.token.trim_space() == '' && inp.path.trim_space() == '' {
		return error('vulpi.plugins.adapters: fs.write_bytes path or token must not be empty')
	}
	mut raw := []u8{}
	mut has_raw := false
	if inp.binary_url == '' && inp.binary_id == '' && inp.data_b64 != '' {
		raw = base64.decode_strict(inp.data_b64) or {
			return error('vulpi.plugins.adapters: invalid base64 in fs.write_bytes: ${err.msg()}')
		}
		if inp.total_bytes >= 0 && raw.len != inp.total_bytes {
			return error('vulpi.plugins.adapters: fs.write_bytes byte length mismatch (${raw.len} != ${inp.total_bytes})')
		}
		has_raw = true
	}
	scoped, rel := if inp.token.trim_space() != '' {
		a.resolve_fs_token_scope(inp.root, inp.path, inp.token, .write)!
	} else {
		a.resolve_fs_scope(inp.root, inp.path, .write)!
	}
	if !has_raw && (inp.binary_url != '' || inp.binary_id != '') {
		mut bin_id := inp.binary_id.trim_space()
		if bin_id == '' && inp.binary_url.starts_with(ipc.ipc_bin_prefix) {
			bin_id = inp.binary_url[ipc.ipc_bin_prefix.len..]
		}
		mut st := a.state
		st.mu.lock()
		mut bs := st.binary_store
		st.mu.unlock()
		if isnil(bs) {
			return error('vulpi.plugins.adapters: BinaryStore unavailable for binary_url write')
		}
		payload := bs.take(bin_id)!
		raw = payload.data
	}
	scoped.write_bytes_atomic(rel, raw, 0o600)!
	return a.ok_result()
}

// parse_redirect_policy parses Track E redirect policy values (`follow`, `manual`, `error`, `inherit`, bool, int).
fn parse_redirect_policy(raw json2.Any) http.RedirectPolicy {
	if raw is string {
		match raw.trim_space().to_lower() {
			'inherit' { return .inherit }
			'follow' { return .follow }
			'manual' { return .manual }
			'error' { return .error }
			else {}
		}
	} else if raw is bool {
		return if raw { http.RedirectPolicy.follow } else { http.RedirectPolicy.error }
	} else if raw is int {
		return if raw > 0 { http.RedirectPolicy.follow } else { http.RedirectPolicy.error }
	} else if raw is i64 {
		return if raw > 0 { http.RedirectPolicy.follow } else { http.RedirectPolicy.error }
	}
	return .error
}

// parse_http_header_pairs appends ordered `[name, value]` pairs from JSON array values.
fn parse_http_header_pairs(arr []json2.Any, mut out [][2]string) {
	for entry in arr {
		if entry is []json2.Any {
			if entry.len >= 2 {
				out << [entry[0].str(), entry[1].str()]!
			}
		} else {
			m := entry.as_map()
			name := if n := m['name'] {
				n.str()
			} else if k := m['key'] {
				k.str()
			} else {
				''
			}
			val := if v := m['value'] { v.str() } else { '' }
			if name != '' {
				out << [name, val]!
			}
		}
	}
}

// parse_http_request_options parses Track E flexible JSON into `http.RequestOptions`.
fn parse_http_request_options(payload string) !(http.RequestOptions, string, string) {
	return parse_http_request_options_with_client(payload, http.HttpClient{})
}

// parse_http_request_options_with_client parses Track E flexible JSON using `client` defaults.
fn parse_http_request_options_with_client(payload string, client http.HttpClient) !(http.RequestOptions, string, string) {
	any_val := json2.decode[json2.Any](payload) or {
		return error('vulpi.plugins.adapters: invalid http JSON: ${err.msg()}')
	}
	obj := any_val.as_map()
	method_raw := if m := obj['method'] { m.str() } else { 'GET' }
	method, custom_method := http.parse_method_token(if method_raw == '' {
		'GET'
	} else {
		method_raw
	})!
	url := if u := obj['url'] { u.str() } else { '' }
	mut hdrs := map[string]string{}
	mut raw_hdrs := [][2]string{}
	if h := obj['headers'] {
		if h is []json2.Any {
			parse_http_header_pairs(h, mut raw_hdrs)
		} else {
			for k, v in h.as_map() {
				hdrs[k] = v.str()
			}
		}
	}
	if rh := obj['raw_headers'] {
		if rh is []json2.Any {
			parse_http_header_pairs(rh, mut raw_hdrs)
		}
	}
	mut legacy_body := ''
	mut body_v2 := http.RequestBody{}
	if b := obj['body'] {
		if b is string {
			legacy_body = b
		} else {
			bm := b.as_map()
			btype := if t := bm['type'] { t.str().to_lower() } else { '' }
			bdata := if d := bm['data'] { d.str() } else { '' }
			match btype {
				'text' {
					body_v2 = http.RequestBody{
						kind: .text
						text: bdata
					}
				}
				'base64' {
					body_v2 = http.RequestBody{
						kind: .base64
						text: bdata
					}
				}
				'bytes' {
					mut raw_bytes := []u8{}
					if d_any := bm['data'] {
						if d_any is []json2.Any {
							for elem in d_any {
								v := elem.int()
								if v < 0 || v > 255 {
									return error('vulpi.plugins.adapters: byte value out of range in http body')
								}
								raw_bytes << u8(v)
							}
						} else if d_any is string {
							raw_bytes = d_any.bytes()
						}
					}
					body_v2 = http.RequestBody{
						kind: .bytes
						data: raw_bytes
					}
				}
				'multipart' {
					mut parts := []http.MultipartPart{}
					if p_any := bm['parts'] {
						if p_any is []json2.Any {
							for p_item in p_any {
								pm := p_item.as_map()
								pname := if pn := pm['name'] { pn.str() } else { '' }
								pfile := if pf := pm['filename'] { pf.str() } else { '' }
								pct := if pc := pm['content_type'] { pc.str() } else { '' }
								mut pdata := []u8{}
								if pd := pm['data_b64'] {
									pdata = base64.decode_strict(pd.str()) or {
										return error('vulpi.plugins.adapters: invalid multipart part base64: ${err.msg()}')
									}
								} else if pd := pm['data'] {
									if pd is []json2.Any {
										for elem in pd {
											pdata << u8(elem.int())
										}
									} else {
										pdata = pd.str().bytes()
									}
								}
								parts << http.MultipartPart{
									name:         pname
									filename:     pfile
									content_type: pct
									data:         pdata
								}
							}
						}
					}
					pbound := if pb := bm['boundary'] { pb.str() } else { '' }
					body_v2 = http.RequestBody{
						kind:     .multipart
						parts:    parts
						boundary: pbound
					}
				}
				else {
					return error('vulpi.plugins.adapters: unsupported http body type "${btype}"')
				}
			}
		}
	}
	mut redir_policy := http.RedirectPolicy.inherit
	if client.default_redirect_policy != .inherit {
		redir_policy = client.default_redirect_policy
	}
	mut max_redir := if client.max_redirects > 0 { client.max_redirects } else { 10 }
	if rp := obj['redirect_policy'] {
		redir_policy = parse_redirect_policy(rp)
	} else if r := obj['redirects'] {
		redir_policy = parse_redirect_policy(r)
		if r is int && r > 0 {
			max_redir = r
		} else if r is i64 && r > 0 {
			max_redir = int(r)
		}
	}
	if mr := obj['max_redirects'] {
		v := mr.int()
		if v > 0 {
			max_redir = v
		}
	}
	no_timeout := if nt := obj['no_timeout'] { nt is bool && nt } else { false }
	mut timeout_ms := if no_timeout { http.no_timeout_ms } else { 0 }
	if t := obj['timeout_ms'] {
		v := t.int()
		if v != 0 {
			timeout_ms = v
		} else if rt := obj['request_timeout_ms'] {
			rv := rt.int()
			if rv != 0 {
				timeout_ms = rv
			}
		}
	} else if rt := obj['request_timeout_ms'] {
		rv := rt.int()
		if rv != 0 {
			timeout_ms = rv
		}
	}
	mut total_timeout_ms := if no_timeout { http.no_timeout_ms } else { 0 }
	if tt := obj['total_timeout_ms'] {
		v := tt.int()
		if v != 0 {
			total_timeout_ms = v
		}
	}
	mut idle_timeout_ms := if no_timeout { http.no_timeout_ms } else { 0 }
	if it := obj['idle_timeout_ms'] {
		v := it.int()
		if v != 0 {
			idle_timeout_ms = v
		}
	}
	mut no_cross_redir := false
	if ncr := obj['no_cross_origin_body_redirect'] {
		if ncr is bool {
			no_cross_redir = ncr
		}
	}
	mut cross_pol := ?http.CrossOriginBodyRedirectPolicy(none)
	if cp := obj['cross_origin_body_redirect_policy'] {
		if cp !is json2.Null && cp.str().trim_space() != '' {
			cross_pol = parse_cross_origin_body_redirect_policy_str(cp.str())!
		}
	}
	connect_timeout_ms := if ct := obj['connect_timeout_ms'] { ct.int() } else { 0 }
	max_bytes := if mb := obj['max_bytes'] { mb.int() } else { 0 }
	mut raw_compressed := false
	if rc := obj['raw_compressed'] {
		if rc is bool {
			raw_compressed = rc
		}
	} else if ad := obj['auto_decompress'] {
		if ad is bool && !ad {
			raw_compressed = true
		}
	}
	max_response_headers := if mrh := obj['max_response_headers'] { mrh.int() } else { 0 }
	max_header_bytes := if mhb := obj['max_header_bytes'] { mhb.int() } else { 0 }
	proxy_url := if pu := obj['proxy_url'] { pu.str().trim_space() } else { '' }
	channel_id := if ch := obj['channel_id'] { ch.str() } else { '' }
	stream_id := if sid := obj['stream_id'] { sid.str() } else { '' }
	return http.RequestOptions{
		method:                            method
		custom_method:                     custom_method
		url:                               url
		headers:                           hdrs
		raw_headers:                       raw_hdrs
		body:                              legacy_body
		body_v2:                           body_v2
		redirect_policy:                   redir_policy
		cross_origin_body_redirect_policy: cross_pol
		no_cross_origin_body_redirect:     no_cross_redir
		max_redirects:                     max_redir
		timeout_ms:                        timeout_ms
		total_timeout_ms:                  total_timeout_ms
		idle_timeout_ms:                   idle_timeout_ms
		connect_timeout_ms:                connect_timeout_ms
		max_bytes:                         max_bytes
		raw_compressed:                    raw_compressed
		max_response_headers:              max_response_headers
		max_header_bytes:                  max_header_bytes
		proxy_url:                         proxy_url
	}, channel_id, stream_id
}

fn parse_cross_origin_body_redirect_policy_str(raw string) !http.CrossOriginBodyRedirectPolicy {
	return match raw.trim_space().to_lower() {
		'allow' { http.CrossOriginBodyRedirectPolicy.allow }
		'strip_body_to_get', 'strip' { http.CrossOriginBodyRedirectPolicy.strip_body_to_get }
		'refuse', 'deny', 'error' { http.CrossOriginBodyRedirectPolicy.refuse }
		else { error('vulpi.plugins.adapters: unknown cross_origin_body_redirect_policy "${raw}"') }
	}
}

// execute_http_request_json executes a v1 or v2 `http.request` / `http.request_v2` payload.
fn (a Adapters) execute_http_request_json(payload string) !string {
	opts, _, _ := parse_http_request_options_with_client(payload, a.http_client)!
	resp := a.http_client.request_v2(opts)!
	return json2.encode(resp)
}

// handle_http_request_v2 handles `http.request_v2`.
pub fn (a Adapters) handle_http_request_v2(msg ipc.Message) !string {
	a.require_capability(command_http_request_v2)!
	return a.execute_http_request_json(msg.payload)
}

// handle_http_stream handles `http.stream`: streams chunks onto `channel_id`.
pub fn (a Adapters) handle_http_stream(msg ipc.Message) !string {
	a.require_capability(command_http_stream)!
	opts, channel_id, raw_stream_id := parse_http_request_options_with_client(msg.payload,
		a.http_client)!
	if channel_id.trim_space() == '' {
		return error('vulpi.plugins.adapters: http.stream requires channel_id')
	}
	stream_id := if raw_stream_id.trim_space() != '' {
		raw_stream_id
	} else {
		'stream-${msg.id}'
	}
	mut st := a.state
	st.mu.lock()
	mut mgr := st.stream_mgr
	emitter := st.channel_emit
	st.mu.unlock()
	a.http_client.stream(mut mgr, stream_id, opts, fn [emitter, channel_id] (ev http.HttpStreamEvent) {
		match ev.kind {
			.headers {
				ev_map := {
					'kind':        json2.Any('headers')
					'status_code': json2.Any(ev.status_code)
					'status_text': json2.Any(ev.status_text)
					'headers':     json2.Any(map_to_any(ev.headers))
					'raw_headers': json2.Any(raw_headers_to_any(ev.raw_headers))
					'url':         json2.Any(ev.final_url)
					'final_url':   json2.Any(ev.final_url)
				}
				emitter(channel_id, .data, json2.encode(ev_map))
			}
			.chunk {
				ev_map := {
					'kind':     json2.Any('chunk')
					'data_b64': json2.Any(base64.encode(ev.chunk))
					'bytes':    json2.Any(ev.chunk.len)
				}
				emitter(channel_id, .data, json2.encode(ev_map))
			}
			.done {
				ev_map := {
					'kind':        json2.Any('done')
					'total_bytes': json2.Any(i64(ev.total_bytes))
					'status_code': json2.Any(ev.status_code)
					'status_text': json2.Any(ev.status_text)
					'headers':     json2.Any(map_to_any(ev.headers))
					'raw_headers': json2.Any(raw_headers_to_any(ev.raw_headers))
					'url':         json2.Any(ev.final_url)
					'final_url':   json2.Any(ev.final_url)
				}
				emitter(channel_id, .data, json2.encode(ev_map))
				emitter(channel_id, .end, '')
			}
			.error {
				ev_map := {
					'kind':        json2.Any('error')
					'message':     json2.Any(ev.message)
					'code':        json2.Any(ev.code)
					'stage':       json2.Any(ev.stage)
					'url':         json2.Any(ev.url)
					'status_code': json2.Any(ev.status_code)
				}
				emitter(channel_id, .data, json2.encode(ev_map))
				emitter(channel_id, .error, json2.encode(ev_map))
			}
		}
	})!
	return 'ok'
}

fn map_to_any(m map[string]string) map[string]json2.Any {
	mut out := map[string]json2.Any{}
	for k, v in m {
		out[k] = json2.Any(v)
	}
	return out
}

fn raw_headers_to_any(pairs [][2]string) []json2.Any {
	mut out := []json2.Any{cap: pairs.len}
	for pair in pairs {
		out << json2.Any([json2.Any(pair[0]), json2.Any(pair[1])])
	}
	return out
}

// handle_http_cancel handles `http.cancel`.
pub fn (a Adapters) handle_http_cancel(msg ipc.Message) !string {
	a.require_capability(command_http_cancel)!
	trimmed := msg.payload.trim_space()
	stream_id := if trimmed.starts_with('{') {
		inp := json2.decode[HttpCancelInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid http.cancel JSON: ${err.msg()}')
		}
		inp.stream_id
	} else {
		trimmed
	}
	mut st := a.state
	st.mu.lock()
	mut mgr := st.stream_mgr
	st.mu.unlock()
	if isnil(mgr) {
		return 'false'
	}
	return if mgr.cancel(stream_id) { 'true' } else { 'false' }
}

// handle_http_download handles `http.download`.
pub fn (a Adapters) handle_http_download(msg ipc.Message) !string {
	a.require_capability(command_http_download)!
	inp := json2.decode[HttpDownloadInput](msg.payload) or {
		return error('vulpi.plugins.adapters: invalid http.download JSON: ${err.msg()}')
	}
	method, _ := http.parse_method_token(if inp.method == '' { 'GET' } else { inp.method })!
	mut target_fs := ?fs.ScopedFs(none)
	mut rel_path := ''
	if inp.path.trim_space() != '' {
		scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .write)!
		target_fs = scoped
		rel_path = rel
	}
	redir_raw := if inp.redirect_policy.trim_space() != '' {
		inp.redirect_policy
	} else {
		inp.redirects
	}
	redir := match redir_raw.trim_space().to_lower() {
		'follow' { http.RedirectPolicy.follow }
		'manual' { http.RedirectPolicy.manual }
		'error' { http.RedirectPolicy.error }
		else { http.RedirectPolicy.inherit }
	}
	max_redir := if inp.max_redirects > 0 {
		inp.max_redirects
	} else if a.http_client.max_redirects > 0 {
		a.http_client.max_redirects
	} else {
		10
	}
	mut timeout := if inp.no_timeout { http.no_timeout_ms } else { 0 }
	if inp.timeout_ms != 0 {
		timeout = inp.timeout_ms
	} else if inp.request_timeout_ms != 0 {
		timeout = inp.request_timeout_ms
	}
	mut total_timeout := if inp.no_timeout { http.no_timeout_ms } else { 0 }
	if inp.total_timeout_ms != 0 {
		total_timeout = inp.total_timeout_ms
	}
	mut idle_timeout := if inp.no_timeout { http.no_timeout_ms } else { 0 }
	if inp.idle_timeout_ms != 0 {
		idle_timeout = inp.idle_timeout_ms
	}
	mut cross_policy := a.http_client.cross_origin_body_redirect_policy
	if inp.cross_origin_body_redirect_policy.trim_space() != '' {
		cross_policy = parse_cross_origin_body_redirect_policy_str(inp.cross_origin_body_redirect_policy)!
	} else if inp.no_cross_origin_body_redirect {
		cross_policy = .refuse
	}
	client := http.HttpClient{
		...a.http_client
		cross_origin_body_redirect_policy: cross_policy
		no_cross_origin_body_redirect:     a.http_client.no_cross_origin_body_redirect
			|| inp.no_cross_origin_body_redirect
	}
	res := client.download(http.DownloadOptions{
		method:             method
		url:                inp.url
		headers:            inp.headers
		redirect_policy:    redir
		max_redirects:      max_redir
		timeout_ms:         timeout
		total_timeout_ms:   total_timeout
		idle_timeout_ms:    idle_timeout
		max_bytes:          inp.max_bytes
		content_types:      inp.content_types
		proxy_url:          inp.proxy_url.trim_space()
		connect_timeout_ms: inp.connect_timeout_ms
		auto_decompress:    inp.auto_decompress
	}, target_fs, rel_path, none)!
	return json2.encode(res)
}

// handle_confinement_capabilities handles `confinement.capabilities`.
pub fn (a Adapters) handle_confinement_capabilities(_msg ipc.Message) !string {
	a.require_capability(command_confinement_capabilities)!
	return json2.encode(confinement.capabilities())
}

// make_opener constructs an `opener.Opener` wired to current roots, grants, policy, and dispatch.
fn (a Adapters) make_opener() opener.Opener {
	return a.make_opener_for('')
}

// make_opener_for constructs an `opener.Opener` wired to current roots, grants, policy for `cmd`, and dispatch.
fn (a Adapters) make_opener_for(cmd string) opener.Opener {
	return a.make_opener_for_opts(cmd, false)
}

fn (a Adapters) make_opener_for_opts(cmd string, exact bool) opener.Opener {
	mut st := a.state
	st.mu.lock()
	rc := st.root_config
	gr := st.grants
	disp := st.opener_dispatch
	allowed := st.opener_allowed_open_with.clone()
	explicit_pol := st.opener_policy
	has_manifest := st.has_manifest
	mcfg := st.manifest_cfg
	st.mu.unlock()
	mut pol := capabilities.OpenerPolicy{}
	if p := explicit_pol {
		pol = p
	} else if has_manifest {
		pol = if cmd != '' { mcfg.opener_policy_for(cmd, a.window) } else { mcfg.opener }
	}
	mut cfg := opener.OpenerConfig{
		root_config:       rc
		grants:            gr
		policy:            pol
		allow_exact_paths: exact
		allowed_open_with: allowed
	}
	if d := disp {
		cfg.dispatch = d
	}
	return opener.new_opener(cfg)
}

fn (a Adapters) validate_opener_launch_overrides(env map[string]string, cwd string) ! {
	mut st := a.state
	mut allow_env := false
	mut allow_cwd := false
	if st != unsafe { nil } {
		st.mu.lock()
		allow_env = st.opener_allow_env
		allow_cwd = st.opener_allow_cwd
		st.mu.unlock()
	}
	if env.len > 0 && !allow_env {
		return error('vulpi.plugins.adapters: opener env overrides are forbidden by opener policy')
	}
	if cwd.trim_space() != '' && !allow_cwd {
		return error('vulpi.plugins.adapters: opener cwd overrides are forbidden by opener policy')
	}
}

fn (a Adapters) handle_opener_open_url_impl(msg ipc.Message, cmd string) !string {
	a.require_capability(cmd)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed.starts_with('{') {
		json2.decode[OpenerUrlInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid opener.open_url JSON: ${err.msg()}')
		}
	} else {
		OpenerUrlInput{
			url: trimmed
		}
	}
	a.validate_opener_launch_overrides(inp.env, inp.cwd)!
	a.make_opener_for_opts(cmd, false).open_url(inp.url, inp.open_with)!
	return 'ok'
}

fn (a Adapters) handle_opener_open_path_impl(msg ipc.Message, cmd string) !string {
	a.require_capability(cmd)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed.starts_with('{') {
		json2.decode[OpenerPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid opener.open_path JSON: ${err.msg()}')
		}
	} else {
		OpenerPathInput{
			path: trimmed
		}
	}
	a.validate_opener_launch_overrides(inp.env, inp.cwd)!
	return a.make_opener_for_opts(cmd, inp.exact).open_path(inp.root, inp.path, inp.open_with,
		a.window)
}

fn (a Adapters) handle_opener_reveal_in_dir_impl(msg ipc.Message, cmd string) !string {
	a.require_capability(cmd)!
	trimmed := msg.payload.trim_space()
	inp := if trimmed.starts_with('{') {
		json2.decode[OpenerPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid opener.reveal_in_dir JSON: ${err.msg()}')
		}
	} else {
		OpenerPathInput{
			path: trimmed
		}
	}
	a.validate_opener_launch_overrides(inp.env, inp.cwd)!
	return a.make_opener_for_opts(cmd, inp.exact).reveal_in_dir(inp.root, inp.path,
		a.window)
}

// handle_opener_open_url handles `opener.open_url`.
pub fn (a Adapters) handle_opener_open_url(msg ipc.Message) !string {
	return a.handle_opener_open_url_impl(msg, command_opener_open_url)
}

// handle_opener_open_path handles `opener.open_path`.
pub fn (a Adapters) handle_opener_open_path(msg ipc.Message) !string {
	return a.handle_opener_open_path_impl(msg, command_opener_open_path)
}

// handle_opener_reveal_in_dir handles `opener.reveal_in_dir`.
pub fn (a Adapters) handle_opener_reveal_in_dir(msg ipc.Message) !string {
	return a.handle_opener_reveal_in_dir_impl(msg, command_opener_reveal_in_dir)
}

// handle_idle_start handles `idle.start` (`DESK-1`).
pub fn (a Adapters) handle_idle_start(_msg ipc.Message) !string {
	a.require_capability(command_idle_start)!
	idle.start()
	return '{"ok":true}'
}

// handle_idle_user_idle_ms handles `idle.user_idle_ms`.
pub fn (a Adapters) handle_idle_user_idle_ms(_msg ipc.Message) !string {
	a.require_capability(command_idle_user_idle_ms)!
	mut st := a.state
	st.mu.lock()
	custom := st.idle_query
	st.mu.unlock()
	det := if q := custom {
		idle.IdleDetector{
			query: q
		}
	} else {
		idle.new_idle_detector()
	}
	return det.user_idle_json()
}

// handle_paths_resolve_resource handles `paths.resolve_resource`.
pub fn (a Adapters) handle_paths_resolve_resource(msg ipc.Message) !string {
	a.require_capability(command_paths_resolve_resource)!
	trimmed := msg.payload.trim_space()
	rel := if trimmed.starts_with('{') {
		inp := json2.decode[PathsResolveInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid paths.resolve_resource JSON: ${err.msg()}')
		}
		inp.path
	} else {
		trimmed
	}
	return a.path_resolver().resolve_resource(rel)
}

// handle_paths_resource_dir handles `paths.resource_dir`.
pub fn (a Adapters) handle_paths_resource_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_resource_dir)!
	return a.path_resolver().resource_dir()
}

// handle_paths_executable_dir handles `paths.executable_dir`.
pub fn (a Adapters) handle_paths_executable_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_executable_dir)!
	return a.path_resolver().executable_dir()
}

// handle_paths_app_data_dir handles `paths.app_data_dir`.
pub fn (a Adapters) handle_paths_app_data_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_app_data_dir)!
	return a.path_resolver().app_data_dir()
}

// handle_paths_app_config_dir handles `paths.app_config_dir`.
pub fn (a Adapters) handle_paths_app_config_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_app_config_dir)!
	return a.path_resolver().app_config_dir()
}

// handle_paths_app_cache_dir handles `paths.app_cache_dir`.
pub fn (a Adapters) handle_paths_app_cache_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_app_cache_dir)!
	return a.path_resolver().app_cache_dir()
}

// handle_paths_app_log_dir handles `paths.app_log_dir`.
pub fn (a Adapters) handle_paths_app_log_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_app_log_dir)!
	return a.path_resolver().app_log_dir()
}

// handle_paths_home_dir handles `paths.home_dir`.
pub fn (a Adapters) handle_paths_home_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_home_dir)!
	return a.path_resolver().home_dir()
}

// handle_paths_temp_dir handles `paths.temp_dir`.
pub fn (a Adapters) handle_paths_temp_dir(_msg ipc.Message) !string {
	a.require_capability(command_paths_temp_dir)!
	return a.path_resolver().temp_dir()
}

// extended_command_specs returns `ipc.CommandSpec` descriptors for all Track B+D+F commands.
pub fn extended_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:          command_grant_check
			description:      'Check whether a dynamic grant permits access to a path.'
			capability:       command_grant_check
			payload_format:   'json'
			input_type_name:  'GrantCheckInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'mode', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'webview_id', kind: .string_type, required: false },
			]
			output_type_name: 'bool'
		},
		ipc.CommandSpec{
			command:          command_grant_list
			description:      'List active dynamic filesystem grants.'
			capability:       command_grant_list
			payload_format:   'empty'
			output_type_name: 'DynamicGrant[]'
		},
		ipc.CommandSpec{
			command:          command_grant_revoke
			description:      'Revoke a dynamic filesystem grant by id or path.'
			capability:       command_grant_revoke
			payload_format:   'json'
			input_type_name:  'GrantRevokeInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
			]
			output_type_name: 'bool'
		},
		ipc.CommandSpec{
			command:          command_asset_register
			description:      'Register a local file in AssetRegistry and return an asset:// URL.'
			capability:       command_asset_register
			payload_format:   'json'
			input_type_name:  'AssetRegisterInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'mime_type', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'webview_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'max_age_seconds', kind: .int_type, required: false },
			]
			output_type_name: 'AssetRegisterResult'
			output_fields:    [
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'id', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:          command_asset_revoke
			description:      'Revoke a registered asset:// URL, id, or path.'
			capability:       command_asset_revoke
			payload_format:   'json'
			input_type_name:  'AssetRevokeInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'target', kind: .string_type },
			]
			output_type_name: 'bool'
		},
		ipc.CommandSpec{
			command:          command_fs_move
			description:      'Move a file within or across capability-scoped roots.'
			capability:       command_fs_move
			payload_format:   'json'
			input_type_name:  'FsMoveInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'dst_root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'src', kind: .string_type },
				ipc.FieldSpec{ name: 'dst', kind: .string_type },
			]
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_fs_tree
			description:      'Traverse a bounded directory tree inside a scoped root.'
			capability:       command_fs_tree
			payload_format:   'json'
			input_type_name:  'FsTreeInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'depth', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_entries', kind: .int_type, required: false },
			]
			output_type_name: 'FileTreeNode[]'
		},
		ipc.CommandSpec{
			command:          command_fs_canonical_path
			description:      'Resolve the canonical OS path for a scoped entry.'
			capability:       command_fs_canonical_path
			payload_format:   'json'
			input_type_name:  'FsRootPathInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'path', kind: .string_type },
			]
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_fs_temp_folders
			description:      'List available temporary/cache folders.'
			capability:       command_fs_temp_folders
			payload_format:   'empty'
			output_type_name: 'string[]'
		},
		ipc.CommandSpec{
			command:          command_fs_export_file
			description:      'Atomically export a scoped file to an approved destination path or exact picked target token.'
			capability:       command_fs_export_file
			payload_format:   'json'
			input_type_name:  'FsExportInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'src', kind: .string_type },
				ipc.FieldSpec{ name: 'dst', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'token', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'overwrite', kind: .bool_type, required: false },
			]
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_http_request_v2
			description:      'Execute a v2 HTTP request with structured bodies, redirect policies, and SSRF protection.'
			capability:       command_http_request_v2
			payload_format:   'json'
			input_type_name:  'HttpRequestV2Input'
			input_fields:     [
				ipc.FieldSpec{ name: 'method', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'redirect_policy', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'max_redirects', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'request_timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'connect_timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_bytes', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'raw_compressed', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'auto_decompress', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'max_response_headers', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_header_bytes', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'proxy_url', kind: .string_type, required: false },
			]
			output_type_name: 'HttpResponse'
		},
		ipc.CommandSpec{
			command:          command_http_stream
			description:      'Stream an HTTP/SSE response incrementally over a Channel.'
			capability:       command_http_stream
			payload_format:   'json'
			input_type_name:  'HttpStreamInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type },
				ipc.FieldSpec{ name: 'stream_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'method', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'redirect_policy', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'max_redirects', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'request_timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'connect_timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'raw_compressed', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'auto_decompress', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'proxy_url', kind: .string_type, required: false },
			]
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_http_cancel
			description:      'Cancel an active streaming HTTP request by stream_id.'
			capability:       command_http_cancel
			payload_format:   'json'
			input_type_name:  'HttpCancelInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'stream_id', kind: .string_type },
			]
			output_type_name: 'bool'
		},
		ipc.CommandSpec{
			command:          command_http_download
			description:      'Stream an HTTP download directly to disk or bounded inline Base64.'
			capability:       command_http_download
			payload_format:   'json'
			input_type_name:  'HttpDownloadInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'path', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'max_bytes', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'connect_timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'proxy_url', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'auto_decompress', kind: .bool_type, required: false },
			]
			output_type_name: 'DownloadResult'
		},
		ipc.CommandSpec{
			command:          command_confinement_capabilities
			description:      'Probe kernel and OS process confinement capabilities.'
			capability:       command_confinement_capabilities
			payload_format:   'empty'
			output_type_name: 'ConfinementCapabilities'
		},
		ipc.CommandSpec{
			command:          command_opener_open_url
			description:      'Open an external https/http/mailto URL in the OS default handler.'
			capability:       command_opener_open_url
			payload_format:   'json'
			input_type_name:  'OpenerUrlInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'url', kind: .string_type },
				ipc.FieldSpec{ name: 'open_with', kind: .string_type, required: false },
			]
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_opener_open_path
			description:      'Open a scoped or dynamically granted file/directory in the OS handler.'
			capability:       command_opener_open_path
			payload_format:   'json'
			input_type_name:  'OpenerPathInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'path', kind: .string_type },
				ipc.FieldSpec{ name: 'open_with', kind: .string_type, required: false },
			]
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_opener_reveal_in_dir
			description:      'Reveal a scoped or dynamically granted path inside the OS file manager.'
			capability:       command_opener_reveal_in_dir
			payload_format:   'json'
			input_type_name:  'OpenerPathInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'path', kind: .string_type },
			]
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:        command_idle_start
			description:    'Eagerly initialize OS user idle monitoring.'
			capability:     command_idle_start
			payload_format: 'empty'
			output_kind:    .void_type
		},
		ipc.CommandSpec{
			command:          command_idle_user_idle_ms
			description:      'Return user inactivity duration in milliseconds, or null when unavailable.'
			capability:       command_idle_user_idle_ms
			payload_format:   'empty'
			output_type_name: 'number | null'
		},
		ipc.CommandSpec{
			command:          command_paths_resolve_resource
			description:      'Resolve a relative resource path under the application resource directory.'
			capability:       command_paths_resolve_resource
			payload_format:   'string'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_resource_dir
			description:      'Return the application resource directory.'
			capability:       command_paths_resource_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_executable_dir
			description:      'Return the directory containing the running executable.'
			capability:       command_paths_executable_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_app_data_dir
			description:      'Return the per-application persistent data directory.'
			capability:       command_paths_app_data_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_app_config_dir
			description:      'Return the per-application configuration directory.'
			capability:       command_paths_app_config_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_app_cache_dir
			description:      'Return the per-application cache directory.'
			capability:       command_paths_app_cache_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_app_log_dir
			description:      'Return the per-application log directory.'
			capability:       command_paths_app_log_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_home_dir
			description:      'Return the current user home directory.'
			capability:       command_paths_home_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
		ipc.CommandSpec{
			command:          command_paths_temp_dir
			description:      'Return the OS temporary directory.'
			capability:       command_paths_temp_dir
			payload_format:   'empty'
			output_type_name: 'string'
		},
	]
}
