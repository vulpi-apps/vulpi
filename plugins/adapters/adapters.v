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

import json2
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.connectivity
import vulpi.plugins.fs
import vulpi.plugins.hosts
import vulpi.plugins.http
import vulpi.plugins.i18n
import vulpi.plugins.idle
import vulpi.plugins.localhost
import vulpi.plugins.log
import vulpi.plugins.oauth
import vulpi.plugins.opener
import vulpi.plugins.osinfo
import vulpi.plugins.paths
import vulpi.plugins.power
import vulpi.plugins.printing
import vulpi.plugins.process_info
import vulpi.plugins.storage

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
}

// LocalhostStatusPayload is the JSON-serializable output for `localhost.*`.
struct LocalhostStatusPayload {
	running  bool
	port     int
	base_url string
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
	opener_dispatch          ?opener.OpenerDispatchFn
	opener_allowed_open_with []string
	opener_policy            ?capabilities.OpenerPolicy
	manifest_cfg             capabilities.ManifestConfig
	has_manifest             bool
	window_visibility_host   ?hosts.WindowVisibilityHost
	resource_dir_overridden  bool
	idle_query               ?idle.IdleQueryFn
	executable_dir           string
	app_id                   string = 'vulpi'
	next_bin_seq             u64    = 1
	geo_watch_channels       map[string]string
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
	mut sm := st.stream_mgr
	mut gr := st.grants
	st.mu.unlock()
	if !isnil(srv) {
		srv.stop() or {}
	}
	if !isnil(sm) {
		sm.cancel_all()
	}
	if !isnil(gr) {
		gr.prune_expired(time.now().unix())
	}
	a.close_sidecar_resources()
}

// require_capability returns an error unless the permission set allows
// `command` for the adapter window and origin.
pub fn (a Adapters) require_capability(command string) ! {
	if !a.perms.check(command, a.window, a.origin) {
		return error('vulpi.plugins.adapters: capability denied for command "${command}"')
	}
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

// register registers every non-reserved plugin command on `router`.
pub fn (a Adapters) register(mut router ipc.Router) {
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
	register_dez_plugins(mut router, a)
	register_track_c(mut router, a)
	register_mobile_plugins(mut router, a)
}

// register_with_specs registers every non-reserved plugin command and its
// canonical `ipc.CommandSpec` descriptor on `router`.
pub fn (a Adapters) register_with_specs(mut router ipc.Router) ! {
	a.register(mut router)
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

// handle_fs_read handles `fs.read`: accepts a relative path or JSON `{"root","path"}`.
pub fn (a Adapters) handle_fs_read(msg ipc.Message) !string {
	a.require_capability(command_fs_read)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootPathInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.read JSON: ${err.msg()}')
		}
		scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .read)!
		return scoped.read(rel)!
	}
	scoped, rel := a.resolve_fs_scope('', trimmed, .read)!
	return scoped.read(rel)!
}

// handle_fs_write handles `fs.write`: accepts `<path>\n<content>` or JSON
// `{"root","path","content"}` and writes atomically with `0600`.
pub fn (a Adapters) handle_fs_write(msg ipc.Message) !string {
	a.require_capability(command_fs_write)!
	trimmed := msg.payload.trim_space()
	if trimmed.starts_with('{') {
		inp := json2.decode[FsRootWriteInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid fs.write JSON: ${err.msg()}')
		}
		scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .write)!
		scoped.write_bytes_atomic(rel, inp.content.bytes(), 0o600)!
		return 'ok'
	}
	path, content := split_write_payload(msg.payload)!
	scoped, rel := a.resolve_fs_scope('', path, .write)!
	scoped.write(rel, content)!
	return 'ok'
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
		scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .read)!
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
	return a.store.get(msg.payload.trim_space())!
}

// handle_storage_set handles `storage.set`: the payload is
// `<key>\n<value>` and the result is `ok`.
pub fn (a Adapters) handle_storage_set(msg ipc.Message) !string {
	a.require_capability(command_storage_set)!
	key, value := split_storage_payload(msg.payload)!
	a.store.set(key, value)!
	return 'ok'
}

// handle_storage_delete handles `storage.delete`: the payload is the
// key and the result is `ok`.
pub fn (a Adapters) handle_storage_delete(msg ipc.Message) !string {
	a.require_capability(command_storage_delete)!
	a.store.delete(msg.payload.trim_space())!
	return 'ok'
}

// handle_storage_has handles `storage.has`: validates the key and
// returns `'true'` or `'false'`.
pub fn (a Adapters) handle_storage_has(msg ipc.Message) !string {
	a.require_capability(command_storage_has)!
	key := msg.payload.trim_space()
	storage.validate_key(key)!
	return if a.store.has(key) { 'true' } else { 'false' }
}

// handle_storage_list handles `storage.list`: returns JSON-encoded list
// of stored keys.
pub fn (a Adapters) handle_storage_list(_msg ipc.Message) !string {
	a.require_capability(command_storage_list)!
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
	return json2.encode(LocalhostStatusPayload{
		running:  true
		port:     int(srv.port())
		base_url: srv.base_url()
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
		json2.decode[LocalhostStartInput](trimmed) or {
			return error('vulpi.plugins.adapters: invalid localhost.start JSON: ${err.msg()}')
		}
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
		return json2.encode(LocalhostStatusPayload{
			running:  true
			port:     int(existing.port())
			base_url: existing.base_url()
		})
	}
	st.mu.unlock()

	mut srv := localhost.new_server(localhost.ServerConfig{
		root_dir:      serve_root
		index_file:    inp.index_file
		host:          '127.0.0.1'
		port:          0
		callback_path: inp.callback_path
	})!
	port := srv.start()!
	st.mu.lock()
	st.localhost_server = srv
	st.mu.unlock()
	return json2.encode(LocalhostStatusPayload{
		running:  true
		port:     int(port)
		base_url: srv.base_url()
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
	specs << dez_command_specs()
	specs << track_c_command_specs()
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
