module adapters

import encoding.base64
import json2
import os
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.confinement
import vulpi.plugins.fs
import vulpi.plugins.hosts
import vulpi.plugins.http
import vulpi.plugins.idle
import vulpi.plugins.opener
import vulpi.plugins.paths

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
	root string
	path string
}

struct FsRootWriteInput {
	root    string
	path    string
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
	overwrite bool
}

struct FsReadBytesInput {
	root   string
	path   string
	binary bool
}

struct FsWriteBytesV2Input {
mut:
	root        string
	path        string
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
	url                string
	root               string
	path               string
	method             string = 'GET'
	headers            map[string]string
	redirects          string = 'follow'
	redirect_policy    string
	max_redirects      int = 10
	max_bytes          u64
	content_types      []string
	timeout_ms         int
	request_timeout_ms int
	connect_timeout_ms int
	proxy_url          string
	auto_decompress    ?bool
}

struct OpenerUrlInput {
	url       string
	open_with string
}

struct OpenerPathInput {
	root      string
	path      string
	open_with string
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
// roots or dynamic-granted absolute paths.
fn (a Adapters) resolve_fs_scope(root_name string, path string, mode capabilities.GrantMode) !(fs.ScopedFs, string) {
	trimmed_root := root_name.trim_space()
	if trimmed_root == '' && !os.is_abs_path(path) {
		return a.scoped, path
	}
	mr := a.multi_root()
	return mr.resolve_access(trimmed_root, path, mode, a.window)
}

// register_dez_plugins registers all Track B+D+F IPC commands on `router`.
pub fn register_dez_plugins(mut router ipc.Router, a Adapters) {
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

// register_dez_plugins_with_specs registers all Track B+D+F and Track C-2
// `sidecar.*` IPC handlers and canonical `ipc.CommandSpec` descriptors on `router`.
pub fn register_dez_plugins_with_specs(mut router ipc.Router, a Adapters) ! {
	register_dez_plugins(mut router, a)
	for spec in dez_command_specs() {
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
		&& !os.is_abs_path(inp.src) && !os.is_abs_path(inp.dst) {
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
		&& !os.is_abs_path(inp.src) && !os.is_abs_path(inp.dst) {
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
	if inp.root.trim_space() == '' && !os.is_abs_path(inp.src) {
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

// handle_fs_read_bytes_v2 supports legacy string paths, multi-root JSON, and `BinaryStore`.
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
	scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .read)!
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

// handle_fs_write_bytes_v2 supports multi-root JSON, `invokeBinary` metadata
// (`args` / `meta` / top-level `BinaryEnvelope`), Base64, and `BinaryStore` (`vulpi://ipc-bin/`).
fn (a Adapters) handle_fs_write_bytes_v2(msg ipc.Message) !string {
	inp := decode_fs_write_bytes_v2_input(msg.payload)!
	if inp.path.trim_space() == '' {
		return error('vulpi.plugins.adapters: fs.write_bytes path must not be empty')
	}
	scoped, rel := a.resolve_fs_scope(inp.root, inp.path, .write)!
	mut raw := []u8{}
	if inp.binary_url != '' || inp.binary_id != '' {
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
	} else if inp.data_b64 != '' {
		raw = base64.decode_strict(inp.data_b64) or {
			return error('vulpi.plugins.adapters: invalid base64 in fs.write_bytes: ${err.msg()}')
		}
		if inp.total_bytes >= 0 && raw.len != inp.total_bytes {
			return error('vulpi.plugins.adapters: fs.write_bytes byte length mismatch (${raw.len} != ${inp.total_bytes})')
		}
	}
	scoped.write_bytes_atomic(rel, raw, 0o600)!
	return 'ok'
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
	method := http.parse_method(if method_raw == '' { 'GET' } else { method_raw })!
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
	timeout_ms := if t := obj['timeout_ms'] {
		v := t.int()
		if v > 0 {
			v
		} else if rt := obj['request_timeout_ms'] {
			rt.int()
		} else {
			0
		}
	} else if rt := obj['request_timeout_ms'] {
		rt.int()
	} else {
		0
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
		method:               method
		url:                  url
		headers:              hdrs
		raw_headers:          raw_hdrs
		body:                 legacy_body
		body_v2:              body_v2
		redirect_policy:      redir_policy
		max_redirects:        max_redir
		timeout_ms:           timeout_ms
		connect_timeout_ms:   connect_timeout_ms
		max_bytes:            max_bytes
		raw_compressed:       raw_compressed
		max_response_headers: max_response_headers
		max_header_bytes:     max_header_bytes
		proxy_url:            proxy_url
	}, channel_id, stream_id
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
					'kind':    json2.Any('error')
					'message': json2.Any(ev.message)
					'code':    json2.Any(ev.code)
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
	method := http.parse_method(if inp.method == '' { 'GET' } else { inp.method })!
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
		'inherit' { http.RedirectPolicy.inherit }
		'manual' { http.RedirectPolicy.manual }
		'error' { http.RedirectPolicy.error }
		else { http.RedirectPolicy.follow }
	}
	max_redir := if inp.max_redirects > 0 {
		inp.max_redirects
	} else if a.http_client.max_redirects > 0 {
		a.http_client.max_redirects
	} else {
		10
	}
	timeout := if inp.timeout_ms > 0 { inp.timeout_ms } else { inp.request_timeout_ms }
	res := a.http_client.download(http.DownloadOptions{
		method:             method
		url:                inp.url
		headers:            inp.headers
		redirect_policy:    redir
		max_redirects:      max_redir
		timeout_ms:         timeout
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
		allowed_open_with: allowed
	}
	if d := disp {
		cfg.dispatch = d
	}
	return opener.new_opener(cfg)
}

// handle_opener_open_url handles `opener.open_url`.
pub fn (a Adapters) handle_opener_open_url(msg ipc.Message) !string {
	a.require_capability(command_opener_open_url)!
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
	a.make_opener_for(command_opener_open_url).open_url(inp.url, inp.open_with)!
	return 'ok'
}

// handle_opener_open_path handles `opener.open_path`.
pub fn (a Adapters) handle_opener_open_path(msg ipc.Message) !string {
	a.require_capability(command_opener_open_path)!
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
	return a.make_opener_for(command_opener_open_path).open_path(inp.root, inp.path, inp.open_with,
		a.window)
}

// handle_opener_reveal_in_dir handles `opener.reveal_in_dir`.
pub fn (a Adapters) handle_opener_reveal_in_dir(msg ipc.Message) !string {
	a.require_capability(command_opener_reveal_in_dir)!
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
	return a.make_opener_for(command_opener_reveal_in_dir).reveal_in_dir(inp.root, inp.path,
		a.window)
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

// dez_command_specs returns `ipc.CommandSpec` descriptors for all Track B+D+F commands.
pub fn dez_command_specs() []ipc.CommandSpec {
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
			description:      'Atomically export a scoped file to an approved destination path.'
			capability:       command_fs_export_file
			payload_format:   'json'
			input_type_name:  'FsExportInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'root', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'src', kind: .string_type },
				ipc.FieldSpec{ name: 'dst', kind: .string_type },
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
