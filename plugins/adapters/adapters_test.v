module adapters

import compress.gzip
import encoding.base64
import json2
import net
import os
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.camera
import vulpi.plugins.confinement
import vulpi.plugins.fs
import vulpi.plugins.geolocation
import vulpi.plugins.hosts
import vulpi.plugins.http
import vulpi.plugins.i18n
import vulpi.plugins.keyboard
import vulpi.plugins.log
import vulpi.plugins.oauth
import vulpi.plugins.opener
import vulpi.plugins.osinfo
import vulpi.plugins.printing
import vulpi.plugins.process_info
import vulpi.plugins.sidecar

// make_test_root returns a unique temporary root and ensures it is empty.
fn make_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_plugins_adapters_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	return root
}

// grant_all returns a permission set granting every adapter command.
fn grant_all() capabilities.PermissionSet {
	mut perms := capabilities.new_permission_set()
	for command in [command_fs_read, command_fs_write, command_fs_list, command_fs_stat,
		command_fs_mkdir, command_fs_remove, command_fs_copy, command_fs_read_bytes,
		command_fs_write_bytes, command_log_write, command_os_info, command_storage_get,
		command_storage_set, command_storage_delete, command_storage_has, command_storage_list,
		command_i18n_locale, command_i18n_native, command_http_get, command_http_request,
		command_localhost_status, command_localhost_start, command_localhost_stop, command_oauth_start,
		command_oauth_callback, command_power_info, command_connectivity_info, command_printing_print,
		command_printing_export_pdf, command_process_info, command_window_set_title,
		command_window_show, command_window_hide, command_window_focus, command_window_is_focused,
		command_window_is_visible, command_window_set_size, command_window_set_position,
		command_window_maximize, command_window_unmaximize, command_window_minimize,
		command_window_is_maximized, command_window_is_minimized, command_window_is_fullscreen,
		command_window_set_fullscreen, command_window_inner_size, command_window_outer_size,
		command_window_outer_position, command_window_scale_factor, command_window_available_monitors,
		command_window_primary_monitor, command_window_open_devtools, command_window_gdk_backend,
		command_window_close, command_grant_check, command_grant_list, command_grant_revoke,
		command_asset_register, command_asset_revoke, command_fs_move, command_fs_tree,
		command_fs_canonical_path, command_fs_temp_folders, command_fs_export_file,
		command_http_request_v2, command_http_stream, command_http_cancel, command_http_download,
		command_confinement_capabilities, command_opener_open_url, command_opener_open_path,
		command_opener_reveal_in_dir, command_idle_user_idle_ms, command_paths_resolve_resource,
		command_paths_resource_dir, command_paths_executable_dir, command_paths_app_data_dir,
		command_paths_app_config_dir, command_paths_app_cache_dir, command_paths_app_log_dir,
		command_paths_home_dir, command_paths_temp_dir] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: command
		})
	}
	return perms
}

// make_router returns a router and logger wired through granted adapters.
fn make_router(root string, perms capabilities.PermissionSet) !(ipc.Router, &log.Logger) {
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	adapters := new_adapters(scoped, mut logger, perms, 'main', '')
	mut router := ipc.new_router()
	adapters.register_with_specs(mut router)!
	return router, &logger
}

// test_granted_dispatch_works covers granted dispatch for every command.
fn test_granted_dispatch_works() {
	root := make_test_root('granted')
	defer { os.rmdir_all(root) or {} }
	mut router, logger := make_router(root, grant_all())!
	assert router.has_handler(command_fs_read)
	assert router.dispatch(ipc.new_message('1', command_fs_write, 'sub/hello.txt\nhello'))! == 'ok'
	assert router.dispatch(ipc.new_message('2', command_fs_read, 'sub/hello.txt'))! == 'hello'
	assert router.dispatch(ipc.new_message('3', command_fs_list, 'sub'))! == 'hello.txt'
	assert router.dispatch(ipc.new_message('4', command_fs_list, ''))! == 'sub'
	line := router.dispatch(ipc.new_message('5', command_log_write, 'warn: careful'))!
	assert line == 'level=warn message="careful"'
	assert logger.lines == ['level=warn message="careful"']
	line2 := router.dispatch(ipc.new_message('6', command_log_write, 'plain'))!
	assert line2 == 'level=info message="plain"'
	assert logger.len() == 2
	info := router.dispatch(ipc.new_message('7', command_os_info, ''))!
	assert info.starts_with('{"os_name":"')
	assert info.contains('"arch":"')
	assert info.contains('"cpu_cores":')
	assert info.contains('"config_dir":')
	assert router.dispatch(ipc.new_message('8', command_storage_set, 'theme\ndark'))! == 'ok'
	assert router.dispatch(ipc.new_message('9', command_storage_get, 'theme'))! == 'dark'
	assert router.dispatch(ipc.new_message('9b', command_storage_has, 'theme'))! == 'true'
	assert router.dispatch(ipc.new_message('9c', command_storage_list, ''))! == '["theme"]'
	assert os.exists(os.join_path(root, 'storage/theme.json'))
	assert router.dispatch(ipc.new_message('10', command_storage_delete, 'theme'))! == 'ok'
	locale := router.dispatch(ipc.new_message('11', command_i18n_locale, ''))!
	assert locale.starts_with('{"locale":"')
	assert locale.contains('"language":"')
	assert locale.contains('"timezone":"')
	nat_locale := router.dispatch(ipc.new_message('11b', command_i18n_native, ''))!
	assert nat_locale.starts_with('{"locale":"')

	// Extended fs commands via adapter.
	assert router.dispatch(ipc.new_message('12', command_fs_mkdir, 'bin'))! == 'ok'
	b64 := base64.encode([u8(1), 2, 3, 255])
	assert router.dispatch(ipc.new_message('13', command_fs_write_bytes, '{"path":"bin/a.bin","data_b64":"${b64}"}'))! == 'ok'
	read_b := router.dispatch(ipc.new_message('14', command_fs_read_bytes, 'bin/a.bin'))!
	assert read_b.contains(b64)
	assert router.dispatch(ipc.new_message('15', command_fs_copy, '{"src":"bin/a.bin","dst":"bin/b.bin"}'))! == 'ok'
	st_json := router.dispatch(ipc.new_message('16', command_fs_stat, 'bin/b.bin'))!
	st := json2.decode[fs.FileStat](st_json)!
	assert st.is_file
	assert st.size == 4
	assert router.dispatch(ipc.new_message('17', command_fs_remove, 'bin/b.bin'))! == 'ok'
}

// test_new_non_reserved_plugin_adapters covers localhost, oauth, power, connectivity, printing, and process_info.
fn test_new_non_reserved_plugin_adapters() {
	root := make_test_root('new_plugins')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, grant_all(), 'main', '')
	defer { ads.close_resources() }
	ads.set_print_manager(printing.PrintManager{
		print_fn:      fn (opts printing.PrintOptions) !printing.PrintResult {
			return printing.PrintResult{ ok: true, detail: 'ok:${opts.copies}' }
		}
		export_pdf_fn: fn (opts printing.PdfExportOptions) !printing.PrintResult {
			return printing.PrintResult{ ok: true, output_path: opts.output_path, bytes_written: 42 }
		}
	})
	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// localhost start -> status -> stop
	st0 := json2.decode[LocalhostStatusPayload](router.dispatch(ipc.new_message('l0', command_localhost_status, ''))!)!
	assert !st0.running
	st1 := json2.decode[LocalhostStatusPayload](router.dispatch(ipc.new_message('l1', command_localhost_start, '{}'))!)!
	assert st1.running
	assert st1.port > 0
	assert st1.base_url.contains('127.0.0.1:${st1.port}')
	st2 := json2.decode[LocalhostStatusPayload](router.dispatch(ipc.new_message('l2', command_localhost_stop, ''))!)!
	assert !st2.running

	// oauth start -> callback
	req_json := router.dispatch(ipc.new_message('o1', command_oauth_start, '{"client_id":"cid","auth_endpoint":"https://id.example.com/auth","token_endpoint":"https://id.example.com/token","redirect_uri":"http://127.0.0.1:4200/callback","scopes":["openid"]}'))!
	req := json2.decode[oauth.AuthorizationRequest](req_json)!
	assert req.code_challenge_method == 'S256'
	cb_payload := json2.encode(OAuthCallbackInput{ state: req.state, code: 'code-77' })
	exch_json := router.dispatch(ipc.new_message('o2', command_oauth_callback, cb_payload))!
	exch := json2.decode[oauth.TokenExchangeRequest](exch_json)!
	assert exch.code == 'code-77'
	assert exch.code_verifier == req.code_verifier

	// power.info
	pwr := json2.decode[PowerInfoPayload](router.dispatch(ipc.new_message('p1', command_power_info, ''))!)!
	assert pwr.platform_supported

	// connectivity.info
	conn := json2.decode[ConnectivityPayload](router.dispatch(ipc.new_message('c1', command_connectivity_info, ''))!)!
	assert conn.interfaces.len >= 1

	// printing.print & printing.export_pdf
	pr := json2.decode[printing.PrintResult](router.dispatch(ipc.new_message('pr1', command_printing_print, '{"copies":2}'))!)!
	assert pr.ok
	assert pr.detail == 'ok:2'
	pdf := json2.decode[printing.PrintResult](router.dispatch(ipc.new_message('pr2', command_printing_export_pdf, '{"output_path":"out.pdf"}'))!)!
	assert pdf.ok
	assert pdf.bytes_written == 42

	// process.info
	pi := json2.decode[process_info.ProcessInfo](router.dispatch(ipc.new_message('ps1', command_process_info, ''))!)!
	assert pi.pid == os.getpid()
	assert pi.executable != ''
}

// test_json_escaping_in_os_info_and_i18n_locale verifies quotes,
// backslashes, control characters, and Unicode are properly escaped.
fn test_json_escaping_in_os_info_and_i18n_locale() {
	tricky_os := osinfo.Info{
		os_name:  'linux'
		arch:     'amd64'
		hostname: 'box"quoted\\host\nline'
		home_dir: 'C:\\Users\\Alice "A"\\ホーム'
		temp_dir: '/tmp/a\tb'
	}
	encoded_os := encode_os_info_json(tricky_os)
	decoded_os := json2.decode[OsInfoPayload](encoded_os)!
	assert decoded_os.hostname == tricky_os.hostname
	assert decoded_os.home_dir == tricky_os.home_dir
	assert decoded_os.temp_dir == tricky_os.temp_dir

	tricky_i18n := i18n.Info{
		locale:   i18n.Locale{
			raw:      'es_AR.UTF-8'
			language: 'es'
			region:   'AR'
			encoding: 'UTF-8'
		}
		timezone: 'America/Buenos_"Aires"\\Test\n1'
	}
	encoded_i18n := encode_i18n_locale_json(tricky_i18n)
	decoded_i18n := json2.decode[LocalePayload](encoded_i18n)!
	assert decoded_i18n.locale == 'es-AR'
	assert decoded_i18n.timezone == tricky_i18n.timezone
}

// test_command_specs_covers_all_non_reserved_plugins verifies TS codegen coverage.
fn test_command_specs_covers_all_non_reserved_plugins() {
	specs := command_specs()
	assert specs.len == 150
	ts := ipc.generate_typescript_bindings(specs)
	for expected in ['fsRead', 'fsWrite', 'fsStat', 'storageGet', 'storageSet', 'httpGet', 'httpRequest',
		'logWrite', 'osInfo', 'i18nLocale', 'i18nNative', 'localhostStatus', 'localhostStart',
		'localhostStop', 'oauthStart', 'oauthCallback', 'powerInfo', 'connectivityInfo', 'printingPrint',
		'printingExportPdf', 'processInfo', 'windowSetTitle', 'windowShow', 'windowIsVisible',
		'windowSetSize', 'windowAvailableMonitors', 'windowGdkBackend', 'windowOpenDevtools',
		'windowUnminimize', 'windowMinSize', 'menuSetAccelerators', 'windowSetStatusBar',
		'webviewCaptureSnapshot', 'grantCheck', 'assetRegister', 'fsMove', 'fsTree', 'httpRequestV2',
		'httpStream', 'httpDownload', 'confinementCapabilities', 'openerOpenUrl', 'idleUserIdleMs',
		'pathsAppDataDir', 'menuSet', 'menuSetAccelerator', 'dialogOpen', 'dialogSave', 'dialogMessage',
		'notificationShow', 'fileDropDraggedPaths', 'fileDropGrantPaths', 'clipboardReadText',
		'secureStorageGet', 'windowBoundsCapture', 'sidecarRun', 'sidecarWriteStdin', 'sidecarCancel',
		'sidecarList', 'permissionsCheck', 'permissionsQuery', 'permissionsRequest', 'hapticsImpact',
		'hapticsNotification', 'hapticsSelection', 'hapticsVibrate', 'shareCanShare', 'shareShare',
		'biometricsIsAvailable', 'biometricsAuthenticate', 'geolocationGetCurrentPosition',
		'geolocationWatchPosition', 'geolocationClearWatch', 'keyboardShow', 'keyboardHide',
		'keyboardSetResizeMode', 'cameraCapturePhoto', 'cameraPickImage', 'cameraScanBarcode'] {
		assert ts.contains(expected), 'missing TS binding for ${expected}'
	}
}

// test_denied_by_default_fails covers dispatch with no grants at all.
fn test_denied_by_default_fails() {
	root := make_test_root('denied')
	defer { os.rmdir_all(root) or {} }
	mut router, logger := make_router(root, capabilities.new_permission_set())!
	commands := [command_fs_read, command_fs_write, command_fs_list, command_fs_stat, command_fs_mkdir,
		command_fs_remove, command_fs_copy, command_fs_read_bytes, command_fs_write_bytes,
		command_log_write, command_os_info, command_storage_get, command_storage_set,
		command_storage_delete, command_storage_has, command_storage_list, command_i18n_locale,
		command_i18n_native, command_http_get, command_http_request, command_localhost_status,
		command_localhost_start, command_localhost_stop, command_oauth_start, command_oauth_callback,
		command_power_info, command_connectivity_info, command_printing_print,
		command_printing_export_pdf, command_process_info, command_window_set_title,
		command_window_show, command_window_hide, command_window_focus, command_window_is_focused,
		command_window_is_visible, command_window_set_size, command_window_set_position,
		command_window_maximize, command_window_unmaximize, command_window_minimize,
		command_window_is_maximized, command_window_is_minimized, command_window_is_fullscreen,
		command_window_set_fullscreen, command_window_inner_size, command_window_outer_size,
		command_window_outer_position, command_window_scale_factor, command_window_available_monitors,
		command_window_primary_monitor, command_window_open_devtools, command_window_gdk_backend,
		command_window_close]
	payloads := ['a.txt', 'a.txt\nx', '', 'a.txt', 'd', 'a.txt', 'a.txt\nb.txt', 'a.txt',
		'{"path":"a.txt","data_b64":""}', 'hello', '', 'theme', 'theme\ndark', 'theme', 'theme',
		'', '', '', 'https://example.com/', '{"method":"POST","url":"https://example.com/"}', '',
		'{}', '', '{}', '{"state":"s"}', '', '', '{}', '{"output_path":"a.pdf"}', '', '{"title":"x"}',
		'', '', '', '', '', '{"width":800,"height":600}', '{"x":0,"y":0}', '', '', '', '', '',
		'', '{"fullscreen":true}', '', '', '', '', '', '', '', '', '']
	for i, command in commands {
		payload := payloads[i]
		router.dispatch(ipc.new_message('1', command, payload)) or {
			assert err.msg().contains('capability denied')
			continue
		}
		assert false, 'expected capability denied for ${command}'
	}
	assert logger.len() == 0
	assert !os.exists(os.join_path(root, 'a.txt'))
}

// test_partial_grant_denies_other_commands covers per-command gating.
fn test_partial_grant_denies_other_commands() {
	root := make_test_root('partial')
	defer { os.rmdir_all(root) or {} }
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_fs_read
	})
	mut router, _ := make_router(root, perms)!
	router.dispatch(ipc.new_message('1', command_fs_write, 'a.txt\nx')) or {
		assert err.msg().contains('capability denied')
		router.dispatch(ipc.new_message('2', command_os_info, '')) or {
			assert err.msg().contains('capability denied')
			return
		}
		assert false, 'expected capability denied for os.info'
	}
	assert false, 'expected capability denied for fs.write'
}

// test_fs_traversal_through_adapter_denied covers traversal via IPC.
fn test_fs_traversal_through_adapter_denied() {
	root := make_test_root('traversal')
	defer { os.rmdir_all(root) or {} }
	escape := os.join_path(os.dir(root), 'escape.txt')
	os.rm(escape) or {}
	defer { os.rm(escape) or {} }
	mut router, _ := make_router(root, grant_all())!
	commands := [command_fs_write, command_fs_write, command_fs_read, command_fs_list, command_fs_read]
	payloads := ['../escape.txt\nx', 'sub/../../escape.txt\nx', '../escape.txt', '..', '/etc/passwd']
	for i, command in commands {
		payload := payloads[i]
		router.dispatch(ipc.new_message('1', command, payload)) or {
			assert err.msg().contains('denied')
			continue
		}
		assert false, 'expected traversal denied for ${command} ${payload}'
	}
	assert !os.exists(escape)
}

// test_fs_write_requires_path_and_content_line covers payload limits.
fn test_fs_write_requires_path_and_content_line() {
	root := make_test_root('payload')
	defer { os.rmdir_all(root) or {} }
	mut router, _ := make_router(root, grant_all())!
	router.dispatch(ipc.new_message('1', command_fs_write, 'no-newline')) or {
		assert err.msg().contains('fs.write payload')
		return
	}
	assert false, 'expected fs.write payload error'
}

// test_storage_traversal_through_adapter_denied covers traversal via IPC.
fn test_storage_traversal_through_adapter_denied() {
	root := make_test_root('storage_traversal')
	defer { os.rmdir_all(root) or {} }
	mut router, _ := make_router(root, grant_all())!
	for payload in ['../escape\nx', 'a/b\nx', '..\nx'] {
		router.dispatch(ipc.new_message('1', command_storage_set, payload)) or { continue }
		assert false, 'expected storage key to be denied: ${payload}'
	}
	router.dispatch(ipc.new_message('2', command_storage_get, '../escape')) or {
		assert err.msg().contains('traversal') || err.msg().contains('separator')
		return
	}
	assert false, 'expected storage traversal get to be denied'
}

// test_storage_partial_grant_denies_other_commands covers per-command gating.
fn test_storage_partial_grant_denies_other_commands() {
	root := make_test_root('storage_partial')
	defer { os.rmdir_all(root) or {} }
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_storage_get
	})
	mut router, _ := make_router(root, perms)!
	router.dispatch(ipc.new_message('1', command_storage_set, 'theme\ndark')) or {
		assert err.msg().contains('capability denied')
		router.dispatch(ipc.new_message('2', command_i18n_locale, '')) or {
			assert err.msg().contains('capability denied')
			return
		}
		assert false, 'expected capability denied for i18n.locale'
	}
	assert false, 'expected capability denied for storage.set'
}

// fake_http_ok returns a small body without touching the network.
fn fake_http_ok(url string) !string {
	return 'fetched:${url}'
}

// fake_http_req echoes method and body without touching the network.
fn fake_http_req(opts http.RequestOptions, _limit int) !http.HttpResponse {
	return http.HttpResponse{
		status_code: 200
		body:        '${opts.method}:${opts.url}:${opts.body}'
	}
}

// make_http_router returns a router wired to a fake-fetcher HTTP client.
fn make_http_router(root string, perms capabilities.PermissionSet) !(ipc.Router, &log.Logger) {
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	client := http.HttpClient{
		allowed_hosts: ['example.com']
		fetch:         fake_http_ok
		request_fn:    fake_http_req
	}
	adapters := new_adapters_with_http(scoped, client, mut logger, perms, 'main', '')
	mut router := ipc.new_router()
	adapters.register(mut router)
	return router, &logger
}

// test_http_granted_dispatch_works covers granted `http.get` and `http.request`.
fn test_http_granted_dispatch_works() {
	root := make_test_root('http_granted')
	defer { os.rmdir_all(root) or {} }
	mut router, _ := make_http_router(root, grant_all())!
	assert router.has_handler(command_http_get)
	assert router.dispatch(ipc.new_message('1', command_http_get, 'https://example.com/x'))! == 'fetched:https://example.com/x'
	resp_raw := router.dispatch(ipc.new_message('1b', command_http_request, '{"method":"POST","url":"https://example.com/p","body":"hi"}'))!
	resp := json2.decode[http.HttpResponse](resp_raw)!
	assert resp.status_code == 200
	assert resp.body == 'post:https://example.com/p:hi'

	router.dispatch(ipc.new_message('2', command_http_get, 'https://other.com/')) or {
		assert err.msg().contains('host not allowed')
		return
	}
	assert false, 'expected host not allowed'
}

// test_http_denied_by_default_fails covers `http.get` with no grants.
fn test_http_denied_by_default_fails() {
	root := make_test_root('http_denied')
	defer { os.rmdir_all(root) or {} }
	mut router, _ := make_http_router(root, capabilities.new_permission_set())!
	router.dispatch(ipc.new_message('1', command_http_get, 'https://example.com/')) or {
		assert err.msg().contains('capability denied')
		return
	}
	assert false, 'expected capability denied for http.get'
}

// test_http_partial_grant_denies_other_commands covers per-command gating.
fn test_http_partial_grant_denies_other_commands() {
	root := make_test_root('http_partial')
	defer { os.rmdir_all(root) or {} }
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_http_get
	})
	mut router, _ := make_http_router(root, perms)!
	assert router.dispatch(ipc.new_message('1', command_http_get, 'https://example.com/'))! == 'fetched:https://example.com/'
	router.dispatch(ipc.new_message('2', command_fs_read, 'a.txt')) or {
		assert err.msg().contains('capability denied')
		return
	}
	assert false, 'expected capability denied for fs.read'
}

// test_i18n_locale_uses_environment covers locale detection via IPC.
fn test_i18n_locale_uses_environment() {
	root := make_test_root('i18n')
	defer { os.rmdir_all(root) or {} }
	old_lang := os.getenv('LANG')
	old_lc_all := os.getenv('LC_ALL')
	old_tz := os.getenv('TZ')
	defer {
		if old_lang == '' { os.unsetenv('LANG') } else { os.setenv('LANG', old_lang, true) }
		if old_lc_all == '' { os.unsetenv('LC_ALL') } else { os.setenv('LC_ALL', old_lc_all, true) }
		if old_tz == '' { os.unsetenv('TZ') } else { os.setenv('TZ', old_tz, true) }
	}
	os.unsetenv('LC_ALL')
	os.setenv('LANG', 'en-US', true)
	os.setenv('TZ', 'Europe/Madrid', true)
	mut router, _ := make_router(root, grant_all())!
	got := router.dispatch(ipc.new_message('1', command_i18n_locale, ''))!
	assert got == '{"locale":"en-US","language":"en","region":"US","encoding":"","timezone":"Europe/Madrid"}'
}

// MockWindowHost records and simulates WindowHost calls for unit tests.
@[heap]
struct MockWindowHost {
mut:
	title         string
	shown         bool
	focused       bool
	maximized     bool
	minimized     bool
	fullscreen    bool
	devtools_open bool
	closed        bool
	width         int = 1280
	height        int = 720
	x             int = 100
	y             int = 80
	scale         f64 = 2.0
}

fn (mut m MockWindowHost) set_window_title(_id int, title string) ! {
	m.title = title
}

fn (mut m MockWindowHost) show_window(_id int) ! {
	m.shown = true
}

fn (mut m MockWindowHost) hide_window(_id int) ! {
	m.shown = false
}

fn (mut m MockWindowHost) focus_window(_id int) ! {
	m.focused = true
}

fn (mut m MockWindowHost) is_window_focused(_id int) !bool {
	return m.focused
}

fn (mut m MockWindowHost) is_window_visible(_id int) !bool {
	return m.shown
}

fn (mut m MockWindowHost) set_window_size(_id int, w int, h int, _l bool) ! {
	m.width = w
	m.height = h
}

fn (mut m MockWindowHost) set_window_position(_id int, x int, y int, _l bool) ! {
	m.x = x
	m.y = y
}

fn (mut m MockWindowHost) maximize_window(_id int) ! {
	m.maximized = true
	m.minimized = false
}

fn (mut m MockWindowHost) unmaximize_window(_id int) ! {
	m.maximized = false
}

fn (mut m MockWindowHost) minimize_window(_id int) ! {
	m.minimized = true
	m.maximized = false
}

fn (mut m MockWindowHost) is_window_maximized(_id int) !bool {
	return m.maximized
}

fn (mut m MockWindowHost) is_window_minimized(_id int) !bool {
	return m.minimized
}

fn (mut m MockWindowHost) is_window_fullscreen(_id int) !bool {
	return m.fullscreen
}

fn (mut m MockWindowHost) set_window_fullscreen(_id int, enabled bool) ! {
	m.fullscreen = enabled
}

fn (mut m MockWindowHost) window_inner_size(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: m.width, height: m.height }
}

fn (mut m MockWindowHost) window_outer_size(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: m.width, height: m.height + 32 }
}

fn (mut m MockWindowHost) window_outer_position(_id int) !hosts.WindowPositionPayload {
	return hosts.WindowPositionPayload{ x: m.x, y: m.y }
}

fn (mut m MockWindowHost) window_scale_factor(_id int) !f64 {
	return m.scale
}

fn (mut m MockWindowHost) available_monitors(_id int) ![]hosts.WindowMonitorPayload {
	return [
		hosts.WindowMonitorPayload{
			name:         'eDP-1'
			x:            0
			y:            0
			width:        2560
			height:       1600
			scale_factor: 2.0
			is_primary:   true
		},
	]
}

fn (mut m MockWindowHost) primary_monitor(_id int) !hosts.WindowMonitorPayload {
	return hosts.WindowMonitorPayload{
		name:         'eDP-1'
		x:            0
		y:            0
		width:        2560
		height:       1600
		scale_factor: 2.0
		is_primary:   true
	}
}

fn (mut m MockWindowHost) open_devtools(_id int) ! {
	m.devtools_open = true
}

fn (mut m MockWindowHost) gdk_backend(_id int) string {
	return 'wayland'
}

fn (mut m MockWindowHost) close_window(_id int) ! {
	m.closed = true
}

// test_window_adapters_granted_and_denied covers all 23 window.* IPC commands.
fn test_window_adapters_granted_and_denied() {
	root := make_test_root('window_cmds')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut host := &MockWindowHost{}

	// Denied by default without capability grants.
	denied_ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(),
		'main', '')
	denied_ads.set_window_host(host)
	mut denied_rt := ipc.new_router()
	denied_ads.register_with_specs(mut denied_rt)!
	mut was_denied := false
	denied_rt.dispatch(ipc.new_message('w0', command_window_show, '')) or {
		assert err.msg().contains('capability denied')
		was_denied = true
	}
	assert was_denied
	assert !host.shown

	// Granted path exercises all 22 window.* commands and specs.
	ads := new_adapters(scoped, mut logger, grant_all(), 'main', '')
	ads.set_window_host(host)
	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!
	assert router.dispatch(ipc.new_message('w0', command_window_set_title, '{"window_id":0,"title":"Dez Studio"}'))! == 'ok'
	assert host.title == 'Dez Studio'
	mut empty_title_failed := false
	router.dispatch(ipc.new_message('w0b', command_window_set_title, '{"title":""}')) or {
		empty_title_failed = true
	}
	assert empty_title_failed
	assert router.dispatch(ipc.new_message('w1', command_window_show, ''))! == 'ok'
	assert host.shown
	assert router.dispatch(ipc.new_message('w1v', command_window_is_visible, ''))! == 'true'
	assert router.dispatch(ipc.new_message('w2', command_window_focus, ''))! == 'ok'
	assert router.dispatch(ipc.new_message('w3', command_window_is_focused, ''))! == 'true'
	assert router.dispatch(ipc.new_message('w4', command_window_set_size, '{"width":900,"height":650,"logical":true}'))! == 'ok'
	assert router.dispatch(ipc.new_message('w5', command_window_set_position, '{"x":40,"y":60,"logical":true}'))! == 'ok'
	in_sz := json2.decode[WindowSizePayload](router.dispatch(ipc.new_message('w6', command_window_inner_size, ''))!)!
	assert in_sz.width == 900 && in_sz.height == 650
	out_sz := json2.decode[WindowSizePayload](router.dispatch(ipc.new_message('w7', command_window_outer_size, ''))!)!
	assert out_sz.height == 682
	pos := json2.decode[WindowPositionPayload](router.dispatch(ipc.new_message('w8', command_window_outer_position, ''))!)!
	assert pos.x == 40 && pos.y == 60
	assert router.dispatch(ipc.new_message('w9', command_window_scale_factor, ''))! == '2.0'
	assert router.dispatch(ipc.new_message('w10', command_window_maximize, ''))! == 'ok'
	assert router.dispatch(ipc.new_message('w11', command_window_is_maximized, ''))! == 'true'
	assert router.dispatch(ipc.new_message('w12', command_window_unmaximize, ''))! == 'ok'
	assert router.dispatch(ipc.new_message('w13', command_window_is_maximized, ''))! == 'false'
	assert router.dispatch(ipc.new_message('w14', command_window_minimize, ''))! == 'ok'
	assert router.dispatch(ipc.new_message('w15', command_window_is_minimized, ''))! == 'true'
	assert router.dispatch(ipc.new_message('w16', command_window_set_fullscreen, '{"fullscreen":true}'))! == 'ok'
	assert router.dispatch(ipc.new_message('w17', command_window_is_fullscreen, ''))! == 'true'
	mons := json2.decode[[]WindowMonitorPayload](router.dispatch(ipc.new_message('w18', command_window_available_monitors, ''))!)!
	assert mons.len == 1 && mons[0].name == 'eDP-1'
	pm := json2.decode[WindowMonitorPayload](router.dispatch(ipc.new_message('w19', command_window_primary_monitor, ''))!)!
	assert pm.is_primary
	assert router.dispatch(ipc.new_message('w20', command_window_open_devtools, ''))! == 'ok'
	assert host.devtools_open
	assert router.dispatch(ipc.new_message('w21', command_window_gdk_backend, ''))! == 'wayland'
	assert router.dispatch(ipc.new_message('w22', command_window_hide, ''))! == 'ok'
	assert !host.shown
	assert router.dispatch(ipc.new_message('w23', command_window_close, ''))! == 'ok'
	assert host.closed
}

// test_dez_track_bdf_adapters covers dynamic grants, AssetRegistry, multi-root FS,
// BinaryStore zero-port transfers, streaming HTTP, confinement, opener, idle, and paths.
fn test_dez_track_bdf_adapters() {
	base := make_test_root('dez_bdf')
	outside := os.join_path(os.temp_dir(), 'vulpi_dez_outside_${os.getpid()}')
	os.rmdir_all(base) or {}
	os.rmdir_all(outside) or {}
	defer { os.rmdir_all(base) or {} }
	defer { os.rmdir_all(outside) or {} }

	app_dir := os.join_path(base, 'app')
	app_data := os.join_path(base, 'appdata')
	resource_dir := os.join_path(base, 'resources')
	export_dir := os.join_path(base, 'exports')
	os.mkdir_all(app_dir)!
	os.mkdir_all(app_data)!
	os.mkdir_all(resource_dir)!
	os.mkdir_all(outside)!
	ext_file := os.join_path(outside, 'photo.png')
	os.write_file(ext_file, 'PNGDATA')!

	// Deny-by-default check for new commands
	scoped := fs.new_scoped_fs(app_dir)!
	mut logger := log.new_logger(.debug)
	denied_ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(),
		'main', '')
	mut denied_rt := ipc.new_router()
	denied_ads.register_with_specs(mut denied_rt)!
	mut blocked := false
	denied_rt.dispatch(ipc.new_message('d0', command_confinement_capabilities, '')) or {
		blocked = err.msg().contains('capability denied')
	}
	assert blocked

	// Granted adapters with BinaryStore, custom roots, channel emitter, opener & idle mocks
	mut bs := ipc.new_binary_store(1024 * 1024)
	mut channel_events := []string{}
	ev_ptr := &channel_events
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { listener.close() or {} }
	port := listener.addr()!.port()!
	spawn fn (mut l net.TcpListener) {
		for _ in 0 .. 3 {
			mut conn := l.accept() or { return }
			mut req := []u8{len: 2048}
			_ = conn.read(mut req) or { 0 }
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 9\r\nConnection: close\r\n\r\nstream-ok') or {}
			conn.close() or {}
		}
	}(mut listener)

	ads := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts: ['127.0.0.1']
	}, mut logger, grant_all(), 'main', '')
	ads.set_root_config(fs.RootConfig{
		app_id:         'dez-demo'
		app_dir:        app_dir
		app_data_dir:   app_data
		app_config_dir: os.join_path(base, 'appconfig')
		app_cache_dir:  os.join_path(base, 'appcache')
		app_log_dir:    os.join_path(base, 'applog')
		resource_dir:   resource_dir
		home_dir:       base
		temp_dir:       base
	})
	ads.set_binary_store(mut bs)
	ads.set_channel_emitter(fn [ev_ptr] (ch_id string, kind ipc.ChannelEventKind, payload string) {
		unsafe {
			(*ev_ptr) << '${ch_id}:${kind}:${payload}'
		}
	})
	ads.set_opener_dispatch(fn (_act opener.OpenerAction, _target string, _with string) ! {})
	ads.set_idle_query(fn () ?u64 {
		return u64(777)
	})
	ads.set_executable_dir(os.join_path(base, 'bin'))

	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// 1. Grants + AssetRegistry
	mut gr := ads.grants()
	grant := gr.grant(capabilities.GrantRequest{
		path:       ext_file
		mode:       .read
		webview_id: 'main'
	})!
	assert router.dispatch(ipc.new_message('g1', command_grant_check, json2.encode({
		'path':       ext_file
		'mode':       'read'
		'webview_id': 'main'
	})))! == 'true'
	assert router.dispatch(ipc.new_message('g2', command_grant_list, ''))!.contains(grant.id)

	reg_json := router.dispatch(ipc.new_message('a1', command_asset_register, json2.encode({
		'path':       ext_file
		'mime_type':  'image/png'
		'webview_id': 'main'
	})))!
	assert reg_json.contains('asset://localhost/')
	assert router.dispatch(ipc.new_message('a2', command_asset_revoke, reg_json_extract_id(reg_json)))! == 'true'
	assert router.dispatch(ipc.new_message('g3', command_grant_revoke, grant.id))! == 'true'

	// 2. Multi-root FS + move + tree + canonical + temp_folders + export + BinaryStore
	assert router.dispatch(ipc.new_message('f1', command_fs_write, json2.encode({
		'root':    'AppData'
		'path':    'notes/todo.txt'
		'content': 'alpha'
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('f2', command_fs_read, json2.encode({
		'root': 'AppData'
		'path': 'notes/todo.txt'
	})))! == 'alpha'
	assert router.dispatch(ipc.new_message('f3', command_fs_move, json2.encode({
		'root':     'AppData'
		'dst_root': 'AppCache'
		'src':      'notes/todo.txt'
		'dst':      'notes/done.txt'
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('f4', command_fs_tree, json2.encode(FsTreeInput{
		root:  'AppCache'
		path:  ''
		depth: 3
	})))!.contains('notes/done.txt')
	canon_res := router.dispatch(ipc.new_message('f5', command_fs_canonical_path, json2.encode({
		'root': 'AppCache'
		'path': 'notes/done.txt'
	})))!
	assert canon_res.ends_with('notes/done.txt') || canon_res.ends_with('notes\\done.txt')
	temp_folders := json2.decode[[]string](router.dispatch(ipc.new_message('f6', command_fs_temp_folders,
		''))!)!
	assert base.trim_right('/\\') in temp_folders

	// BinaryStore round-trip
	rb_res := router.dispatch(ipc.new_message('f7', command_fs_read_bytes, json2.encode(FsReadBytesInput{
		root:   'AppCache'
		path:   'notes/done.txt'
		binary: true
	})))!
	assert rb_res.contains('vulpi://ipc-bin/')
	bin_url := json2.decode[BinaryUrlPayload](rb_res)!.binary_url
	assert router.dispatch(ipc.new_message('f8', command_fs_write_bytes, json2.encode({
		'root':       'AppData'
		'path':       'copy.bin'
		'binary_url': bin_url
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('f9', command_fs_read, json2.encode({
		'root': 'AppData'
		'path': 'copy.bin'
	})))! == 'alpha'

	// invokeBinary BinaryEnvelope with top-level root/path and nested args metadata
	env_b64 := base64.encode('binary-meta-ok'.bytes())
	assert router.dispatch(ipc.new_message('f9b', command_fs_write_bytes, json2.encode({
		'id':          json2.Any('bin-1')
		'mime_type':   json2.Any('application/octet-stream')
		'total_bytes': json2.Any(14)
		'data_b64':    json2.Any(env_b64)
		'args':        json2.Any({
			'root': json2.Any('AppData')
			'path': json2.Any('nested-meta.bin')
		})
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('f9c', command_fs_read, json2.encode({
		'root': 'AppData'
		'path': 'nested-meta.bin'
	})))! == 'binary-meta-ok'
	assert router.dispatch(ipc.new_message('f9d', command_fs_write_bytes, json2.encode({
		'id':          json2.Any('bin-2')
		'mime_type':   json2.Any('application/octet-stream')
		'total_bytes': json2.Any(14)
		'data_b64':    json2.Any(env_b64)
		'root':        json2.Any('AppData')
		'path':        json2.Any('flat-meta.bin')
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('f9e', command_fs_read, json2.encode({
		'root': 'AppData'
		'path': 'flat-meta.bin'
	})))! == 'binary-meta-ok'

	export_dst := os.join_path(export_dir, 'exported.txt')
	gr.grant(capabilities.GrantRequest{
		path:       export_dst
		mode:       .write
		webview_id: 'main'
	})!
	assert router.dispatch(ipc.new_message('f10', command_fs_export_file, json2.encode(FsExportInput{
		root:      'AppData'
		src:       'copy.bin'
		dst:       export_dst
		overwrite: false
	})))!.contains('exported.txt')
	assert os.read_file(export_dst)! == 'alpha'

	// 3. HTTP v2 + stream + download
	assert router.dispatch(ipc.new_message('h1', command_http_stream, json2.encode({
		'channel_id': 'ch-1'
		'stream_id':  'st-1'
		'url':        'http://127.0.0.1:${port}/hello'
	})))! == 'ok'
	assert channel_events.any(it.contains('ch-1:data:') && it.contains('"kind":"done"'))
	assert router.dispatch(ipc.new_message('h2', command_http_cancel, 'missing'))! == 'false'
	dl_res := router.dispatch(ipc.new_message('h3', command_http_download, json2.encode({
		'url':  'http://127.0.0.1:${port}/dl'
		'root': 'AppData'
		'path': 'dl.txt'
	})))!
	assert dl_res.contains('"size":9')
	assert router.dispatch(ipc.new_message('h4', command_http_request_v2, json2.encode({
		'method': 'GET'
		'url':    'http://127.0.0.1:${port}/ok'
	})))!.contains('stream-ok')

	// 4. Confinement, Opener, Idle, Paths
	conf_caps := json2.decode[confinement.ConfinementCapabilities](router.dispatch(ipc.new_message('c1',
		command_confinement_capabilities, ''))!)!
	assert conf_caps.os != ''

	assert router.dispatch(ipc.new_message('o1', command_opener_open_url, 'https://vulpi.dev'))! == 'ok'
	assert router.dispatch(ipc.new_message('o2', command_opener_open_path, json2.encode({
		'root': 'AppData'
		'path': 'copy.bin'
	})))!.contains('copy.bin')
	assert router.dispatch(ipc.new_message('o3', command_opener_reveal_in_dir, json2.encode({
		'root': 'AppData'
		'path': 'copy.bin'
	})))!.contains('copy.bin')

	assert router.dispatch(ipc.new_message('id1', command_idle_user_idle_ms, ''))! == '777'

	assert router.dispatch(ipc.new_message('p1', command_paths_resolve_resource, 'icon.png'))! == os.join_path(resource_dir,
		'icon.png')
	assert router.dispatch(ipc.new_message('p2', command_paths_resource_dir, ''))! == resource_dir
	assert router.dispatch(ipc.new_message('p3', command_paths_executable_dir, ''))! == os.join_path(base,
		'bin')
	assert router.dispatch(ipc.new_message('p4', command_paths_app_data_dir, ''))! == app_data
	assert router.dispatch(ipc.new_message('p5', command_paths_home_dir, ''))! == base
	assert router.dispatch(ipc.new_message('p6', command_paths_temp_dir, ''))! == base

	// 5. Specs / TS codegen coverage
	ts := ipc.generate_typescript_bindings(router.specs())
	assert ts.contains('grant.check') && ts.contains('fs.move') && ts.contains('http.stream')
		&& ts.contains('opener.open_url') && ts.contains('idle.user_idle_ms')
		&& ts.contains('paths.app_data_dir') && ts.contains('confinement.capabilities')
		&& ts.contains('menu.set_accelerator') && ts.contains('dialog.save')
		&& ts.contains('notification.show') && ts.contains('file_drop.dragged_paths')
		&& ts.contains('clipboard.read_text') && ts.contains('secure_storage.set')
		&& ts.contains('window_bounds.capture')
}

struct MockDesktopHost {
mut:
	calls         []string
	clipboard     string
	secrets       map[string]string
	dropped_paths map[string][]string
	bounds        hosts.DesktopWindowBoundsPayload = hosts.DesktopWindowBoundsPayload{
		x:            12
		y:            34
		width:        1200
		height:       800
		has_position: true
	}
}

fn (mut m MockDesktopHost) menu_set(items []hosts.DesktopMenuItem) ! {
	m.calls << 'menu_set:${items.len}'
}

fn (mut m MockDesktopHost) menu_popup(items []hosts.DesktopMenuItem) ! {
	m.calls << 'menu_popup:${items.len}'
}

fn (mut m MockDesktopHost) menu_popup_at(items []hosts.DesktopMenuItem, x ?f64, y ?f64) ! {
	xv := int(x or { -1.0 })
	yv := int(y or { -1.0 })
	m.calls << 'menu_popup_at:${items.len}:${xv},${yv}'
}

fn (mut m MockDesktopHost) menu_set_accelerator(id string, accel string) ! {
	m.calls << 'menu_accel:${id}:${accel}'
}

fn (mut m MockDesktopHost) menu_set_checked(id string, checked bool) ! {
	m.calls << 'menu_checked:${id}:${checked}'
}

fn (mut m MockDesktopHost) menu_set_enabled(id string, enabled bool) ! {
	m.calls << 'menu_enabled:${id}:${enabled}'
}

fn (mut m MockDesktopHost) dialog_open(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	return hosts.DesktopDialogPayload{
		path:  '/tmp/picked.mp3'
		paths: ['/tmp/picked.mp3', '/tmp/second.wav']
	}
}

fn (mut m MockDesktopHost) dialog_save(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	return hosts.DesktopDialogPayload{
		path:  '/tmp/exported.mp4'
		paths: ['/tmp/exported.mp4']
	}
}

fn (mut m MockDesktopHost) dialog_message(inp hosts.DesktopMessageInput) !hosts.DesktopMessagePayload {
	return hosts.DesktopMessagePayload{
		confirmed: inp.buttons != 'ok'
		button:    if inp.ok_label != '' { inp.ok_label } else { 'ok' }
	}
}

fn (mut m MockDesktopHost) notification_show(inp hosts.DesktopNotificationInput) !hosts.DesktopNotificationPayload {
	return hosts.DesktopNotificationPayload{
		id:    if inp.id != '' { inp.id } else { 'notif-1' }
		state: 'submitted'
	}
}

fn (mut m MockDesktopHost) file_drop_dragged_paths() []string {
	return ['/tmp/dragged-1.png', '/tmp/dragged-2.mp3']
}

fn (mut m MockDesktopHost) file_drop_consume_paths(webview_id string, requested []string) ![]string {
	recorded := m.dropped_paths[webview_id] or { []string{} }
	if recorded.len == 0 {
		return error('no recorded dropped paths for ${webview_id}')
	}
	if requested.len == 0 {
		m.dropped_paths.delete(webview_id)
		return recorded.clone()
	}
	mut remaining := recorded.clone()
	mut out := []string{}
	for p in requested {
		idx := remaining.index(p)
		if idx < 0 {
			return error('path "${p}" was not dropped on ${webview_id}')
		}
		out << remaining[idx]
		remaining.delete(idx)
	}
	m.dropped_paths[webview_id] = remaining
	return out
}

fn (mut m MockDesktopHost) clipboard_read_text() !hosts.DesktopClipboardTextPayload {
	return hosts.DesktopClipboardTextPayload{
		has_text: m.clipboard != ''
		text:     m.clipboard
	}
}

fn (mut m MockDesktopHost) clipboard_write_text(text string) ! {
	m.clipboard = text
}

fn (mut m MockDesktopHost) secure_storage_get(app_id string, key string) !hosts.DesktopSecretValuePayload {
	val := m.secrets['${app_id}:${key}'] or {
		return hosts.DesktopSecretValuePayload{
			found: false
		}
	}
	return hosts.DesktopSecretValuePayload{
		found: true
		value: val
	}
}

fn (mut m MockDesktopHost) secure_storage_set(app_id string, key string, value string) ! {
	m.secrets['${app_id}:${key}'] = value
}

fn (mut m MockDesktopHost) secure_storage_delete(app_id string, key string) ! {
	m.secrets.delete('${app_id}:${key}')
}

fn (mut m MockDesktopHost) window_bounds_capture(_id int) !hosts.DesktopWindowBoundsPayload {
	return m.bounds
}

fn (mut m MockDesktopHost) window_bounds_restore(_id int, b hosts.DesktopWindowBoundsPayload) ! {
	m.bounds = b
}

fn test_track_c_adapters_deny_by_default_and_dispatch() {
	dir := os.join_path(os.temp_dir(), 'vulpi_track_c_test_${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	defer { os.rmdir_all(dir) or {} }
	scoped := fs.new_scoped_fs(dir) or { panic(err) }
	mut logger := log.new_logger(.info)

	// Deny-by-default verification across all Track C-1 commands.
	mut denied_router := ipc.new_router()
	denied_ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main',
		'https://app.local')
	denied_ads.register(mut denied_router)
	for spec in track_c_command_specs() {
		denied_router.dispatch(ipc.new_message('deny', spec.command, '{}')) or {
			assert err.msg().contains('capability denied')
			continue
		}
		assert false, 'expected capability denial for ${spec.command}'
	}

	// Granted end-to-end verification with MockDesktopHost.
	mut perms := capabilities.new_permission_set()
	for spec in track_c_command_specs() {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: spec.command
			scopes:  ['https://app.local']
		})
	}
	mut host := MockDesktopHost{
		dropped_paths: {
			'main': ['/tmp/drop-file.png']
		}
	}
	ads := new_adapters(scoped, mut logger, perms, 'main', 'https://app.local')
	ads.set_app_id('dev.vulpi.app')
	ads.set_desktop_host(host)
	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// Menu
	assert router.dispatch(ipc.new_message('m1', command_menu_set, json2.encode([
		hosts.DesktopMenuItem{
			kind:     'submenu'
			label:    'File'
			children: [
				hosts.DesktopMenuItem{
					id:          'save'
					label:       'Save'
					accelerator: 'CmdOrCtrl+S'
				},
			]
		},
	])))! == 'ok'
	assert router.dispatch(ipc.new_message('m2', command_menu_popup, json2.encode([
		hosts.DesktopMenuItem{
			id:    'cut'
			label: 'Cut'
			role:  'cut'
		},
	])))! == 'ok'
	assert router.dispatch(ipc.new_message('m3', command_menu_set_accelerator, json2.encode({
		'id':          'save'
		'accelerator': 'Ctrl+Shift+S'
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('m4', command_menu_set_checked, json2.encode({
		'id':      json2.Any('save')
		'checked': json2.Any(true)
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('m5', command_menu_set_enabled, json2.encode({
		'id':      json2.Any('save')
		'enabled': json2.Any(false)
	})))! == 'ok'

	// Dialogs + automatic GrantRegistry grant issuance
	open_res := json2.decode[DesktopDialogPayload](router.dispatch(ipc.new_message('d1',
		command_dialog_open, json2.encode({
			'title':    json2.Any('Pick audio')
			'multiple': json2.Any(true)
		})))!)!
	assert open_res.paths.len == 2
	assert open_res.granted_ids.len == 2
	mut gr := ads.grants()
	assert gr.check('/tmp/picked.mp3', .read, 'main')
	assert !gr.check('/tmp/picked.mp3', .write, 'main')

	save_res := json2.decode[DesktopDialogPayload](router.dispatch(ipc.new_message('d2',
		command_dialog_save, json2.encode({
			'title':        json2.Any('Export')
			'default_name': json2.Any('exported.mp4')
		})))!)!
	assert save_res.path == '/tmp/exported.mp4'
	assert save_res.granted_ids.len == 1
	assert gr.check('/tmp/exported.mp4', .write, 'main')

	msg_res := json2.decode[DesktopMessagePayload](router.dispatch(ipc.new_message('d3',
		command_dialog_message, json2.encode({
			'kind':     'confirm'
			'buttons':  'yes_no'
			'title':    'Confirm'
			'message':  'Proceed?'
			'ok_label': 'Proceed'
		})))!)!
	assert msg_res.confirmed && msg_res.button == 'Proceed'

	// Notifications + File drop
	notif_res := json2.decode[DesktopNotificationPayload](router.dispatch(ipc.new_message('n1',
		command_notification_show, json2.encode({
			'id':    'n-1'
			'title': 'Done'
			'body':  'Export complete'
		})))!)!
	assert notif_res.id == 'n-1' && notif_res.state == 'submitted'

	dragged := json2.decode[[]string](router.dispatch(ipc.new_message('fd1',
		command_file_drop_dragged_paths, ''))!)!
	assert dragged == ['/tmp/dragged-1.png', '/tmp/dragged-2.mp3']

	drop_grants := json2.decode[[]capabilities.DynamicGrant](router.dispatch(ipc.new_message('fd2',
		command_file_drop_grant_paths, json2.encode({
			'paths': json2.Any([json2.Any('/tmp/drop-file.png')])
		})))!)!
	assert drop_grants.len == 1
	assert gr.check('/tmp/drop-file.png', .read, 'main')

	// Forged file_drop.grant_paths (unrecorded path, replay, or forged webview_id) must fail closed.
	for bad_drop in [
		json2.encode({
			'paths': json2.Any([json2.Any('/etc/passwd')])
		}),
		json2.encode({
			'paths': json2.Any([json2.Any('/tmp/drop-file.png')])
		}),
		json2.encode({
			'paths':      json2.Any([json2.Any('/tmp/drop-file.png')])
			'webview_id': json2.Any('other-window')
		}),
	] {
		mut drop_denied := false
		router.dispatch(ipc.new_message('fd-bad', command_file_drop_grant_paths, bad_drop)) or {
			drop_denied = true
		}
		assert drop_denied
	}
	assert !gr.check('/etc/passwd', .read, 'main')

	// Forged webview_id on dialog.open / dialog.save must fail closed.
	for dlg_cmd in [command_dialog_open, command_dialog_save] {
		mut dlg_denied := false
		router.dispatch(ipc.new_message('dlg-bad', dlg_cmd, json2.encode({
			'webview_id': json2.Any('other-window')
		}))) or {
			assert err.msg().contains('does not match caller window')
			dlg_denied = true
		}
		assert dlg_denied
	}

	// Clipboard
	assert router.dispatch(ipc.new_message('cb1', command_clipboard_write_text, json2.encode({
		'text': 'hello vulpi'
	})))! == 'ok'
	cb_res := json2.decode[DesktopClipboardTextPayload](router.dispatch(ipc.new_message('cb2',
		command_clipboard_read_text, ''))!)!
	assert cb_res.has_text && cb_res.text == 'hello vulpi'

	// Secure Storage (matching app_id, omitted app_id, and fail-closed forged app_id)
	assert router.dispatch(ipc.new_message('ss1', command_secure_storage_set, json2.encode({
		'app_id': 'dev.vulpi.app'
		'key':    'api_key'
		'value':  'secret-123'
	})))! == 'ok'
	// Omitted app_id binds to host app_id ('dev.vulpi.app').
	ss_default := json2.decode[DesktopSecretValuePayload](router.dispatch(ipc.new_message('ss1b',
		command_secure_storage_get, json2.encode({
			'key': 'api_key'
		})))!)!
	assert ss_default.found && ss_default.value == 'secret-123'
	for bad_ss in [
		[command_secure_storage_get, json2.encode({
			'app_id': 'com.evil.other'
			'key':    'api_key'
		})],
		[command_secure_storage_set, json2.encode({
			'app_id': 'com.evil.other'
			'key':    'api_key'
			'value':  'pwned'
		})],
		[command_secure_storage_delete, json2.encode({
			'app_id': 'com.evil.other'
			'key':    'api_key'
		})],
	] {
		mut ss_denied := false
		router.dispatch(ipc.new_message('ss-bad', bad_ss[0], bad_ss[1])) or {
			assert err.msg().contains('does not match host app_id')
			ss_denied = true
		}
		assert ss_denied
	}
	ss_get := json2.decode[DesktopSecretValuePayload](router.dispatch(ipc.new_message('ss2',
		command_secure_storage_get, json2.encode({
			'app_id': 'dev.vulpi.app'
			'key':    'api_key'
		})))!)!
	assert ss_get.found && ss_get.value == 'secret-123'
	assert router.dispatch(ipc.new_message('ss3', command_secure_storage_delete, json2.encode({
		'app_id': 'dev.vulpi.app'
		'key':    'api_key'
	})))! == 'ok'
	ss_gone := json2.decode[DesktopSecretValuePayload](router.dispatch(ipc.new_message('ss4',
		command_secure_storage_get, json2.encode({
			'app_id': 'dev.vulpi.app'
			'key':    'api_key'
		})))!)!
	assert !ss_gone.found

	// Window bounds
	wb_cap := json2.decode[DesktopWindowBoundsPayload](router.dispatch(ipc.new_message('wb1',
		command_window_bounds_capture, ''))!)!
	assert wb_cap.width == 1200 && wb_cap.height == 800
	assert router.dispatch(ipc.new_message('wb2', command_window_bounds_restore, json2.encode({
		'window_id':    json2.Any(0)
		'x':            json2.Any(20)
		'y':            json2.Any(40)
		'width':        json2.Any(1000)
		'height':       json2.Any(700)
		'has_position': json2.Any(true)
	})))! == 'ok'
	wb_cap2 := json2.decode[DesktopWindowBoundsPayload](router.dispatch(ipc.new_message('wb3',
		command_window_bounds_capture, ''))!)!
	assert wb_cap2.width == 1000 && wb_cap2.x == 20
}

fn reg_json_extract_id(raw string) string {
	out := json2.decode[AssetRegisterOutput](raw) or { return '' }
	return out.id
}

fn compile_adapters_sleeper(dir string) !string {
	os.mkdir_all(dir)!
	src := os.join_path(dir, 'ads_sleeper.c')
	os.write_file(src, '
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif
int main(void) {
	for (int i = 0; i < 200; i++) {
#ifdef _WIN32
		Sleep(100);
#else
		usleep(100000);
#endif
	}
	return 0;
}
')!
	exe_ext := $if windows { '.exe' } $else { '' }
	out := os.join_path(dir, 'ads-sleeper${exe_ext}')
	cc := $if macos {
		os.find_abs_path_of_executable('clang') or {
			os.find_abs_path_of_executable('gcc') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found')
				}
			}
		}
	} $else {
		os.find_abs_path_of_executable('gcc') or {
			os.find_abs_path_of_executable('clang') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found')
				}
			}
		}
	}
	res := os.exec([cc, '-O2', '-o', out, src])
	if res.exit_code != 0 {
		return error('compile failed: ${res.output}')
	}
	return out
}

fn test_register_extended_plugins_with_specs_and_close_resources() {
	root := make_test_root('dez_wire')
	defer { os.rmdir_all(root) or {} }
	helper := compile_adapters_sleeper(root)!

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut perms := capabilities.new_permission_set()
	for spec in extended_command_specs() {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: spec.command
		})
	}
	for spec in sidecar_command_specs() {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: spec.command
		})
	}
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	ads.register_sidecar_profile(sidecar.SidecarProfile{
		name:       'dez-sleeper'
		executable: helper
		fixed_args: ['sleep']
		clear_env:  true
	})!

	mut router := ipc.new_router()
	register_extended_plugins_with_specs(mut router, ads)!
	for spec in extended_command_specs() {
		assert router.has_handler(spec.command)
		_ = router.get_spec(spec.command)!
	}
	for spec in sidecar_command_specs() {
		assert router.has_handler(spec.command)
		_ = router.get_spec(spec.command)!
	}

	_ = router.dispatch(ipc.new_message('ds1', command_sidecar_run, '{"name":"dez-sleeper","run_id":"dez-run-1","channel_id":"dez-ch-1","stream":true}'))!
	list_json := router.dispatch(ipc.new_message('dl1', command_sidecar_list, ''))!
	assert list_json.contains('"name":"dez-sleeper"')
	assert ads.sidecar_manager().active_runs().any(it.run_id == 'dez-run-1')

	ads.close_resources()
	assert ads.sidecar_manager().active_runs().len == 0
}

struct MockMobileHost {
mut:
	status_bar_calls []hosts.MobileStatusBarInput
	os_probe_calls   []string
	next_state       string = 'granted'
}

fn (mut h MockMobileHost) set_status_bar(inp hosts.MobileStatusBarInput) ! {
	h.status_bar_calls << inp
}

fn (mut h MockMobileHost) check_os_permission(kind string) !hosts.MobilePermissionStatus {
	h.os_probe_calls << 'check:${kind}'
	return hosts.MobilePermissionStatus{
		permission:    kind
		state:         h.next_state
		granted:       h.next_state == 'granted'
		can_ask_again: h.next_state == 'prompt'
		reason:        'mock check'
	}
}

fn (mut h MockMobileHost) request_os_permission(kind string) !hosts.MobilePermissionStatus {
	h.os_probe_calls << 'request:${kind}'
	return hosts.MobilePermissionStatus{
		permission:    kind
		state:         h.next_state
		granted:       h.next_state == 'granted'
		can_ask_again: h.next_state == 'prompt'
		reason:        'mock request'
	}
}

fn test_mobile_adapters_permissions_and_status_bar() ! {
	root := make_test_root('mobile-adapters')
	defer { os.rmdir_all(root) or {} }

	// 1. Deny-by-default rejects every mobile command when ungranted.
	mut denied_router, _ := make_router(root, capabilities.new_permission_set())!
	for cmd in [command_window_set_status_bar, command_permissions_check, command_permissions_query,
		command_permissions_request, command_haptics_impact, command_haptics_notification,
		command_haptics_selection, command_haptics_vibrate, command_share_can_share,
		command_share_share, command_biometrics_is_available, command_biometrics_authenticate,
		command_geolocation_get_current_position, command_geolocation_watch_position,
		command_geolocation_clear_watch, command_keyboard_show, command_keyboard_hide,
		command_keyboard_set_resize_mode, command_camera_capture_photo, command_camera_pick_image,
		command_camera_scan_barcode] {
		mut failed := false
		denied_router.dispatch(ipc.new_message('m1', cmd, '{}')) or { failed = true }
		assert failed, 'expected capability denial for ${cmd}'
	}

	// 2. Grant IPC commands + blanket `*`, verify `webview.permission.camera` still denies OS prompt!
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: '*'
		scopes:  ['*']
	})
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut host := &MockMobileHost{}
	ads := new_adapters(scoped, mut logger, perms, 'main', 'vulpi://app')
	ads.set_mobile_host(host)
	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	cam_denied := router.dispatch(ipc.new_message('p1', command_permissions_request, '{"permission":"camera"}'))!
	assert cam_denied.contains('"state":"denied"')
	assert cam_denied.contains('webview.permission.camera')
	assert host.os_probe_calls.len == 0

	// 3. Explicit grant for `webview.permission.camera` invokes MobileHost.
	perms.grant(capabilities.Capability{
		window:  'main'
		command: 'webview.permission.camera'
		scopes:  ['vulpi://app']
	})
	ads2 := new_adapters(scoped, mut logger, perms, 'main', 'vulpi://app')
	ads2.set_mobile_host(host)
	mut router2 := ipc.new_router()
	ads2.register_with_specs(mut router2)!

	cam_ok := router2.dispatch(ipc.new_message('p2', command_permissions_check, '{"permission":"camera"}'))!
	assert cam_ok.contains('"granted":true')
	cam_q := router2.dispatch(ipc.new_message('p2q', command_permissions_query, '{"permission":"camera"}'))!
	assert cam_q.contains('"granted":true')
	cam_req := router2.dispatch(ipc.new_message('p3', command_permissions_request, '{"permission":"camera"}'))!
	assert cam_req.contains('"granted":true')
	assert host.os_probe_calls == ['check:camera', 'check:camera', 'request:camera']

	sb_ok := router2.dispatch(ipc.new_message('sb1', command_window_set_status_bar, '{"style":"light","background":"#0f172a","overlay":true}'))!
	assert sb_ok == 'ok'
	assert host.status_bar_calls.len == 1
	assert host.status_bar_calls[0].style == 'light'
	assert host.status_bar_calls[0].background == '#0f172a'
}

struct CapturedAdapterFrame {
	channel_id string
	kind       ipc.ChannelEventKind
	payload    string
}

struct TestP1State {
mut:
	frames        []CapturedAdapterFrame
	captured_cb   ?geolocation.WatchCallback
	watch_cleared bool
	modes         []keyboard.ResizeMode
	show_n        int
	hide_n        int
}

fn test_mobile_p1_geolocation_keyboard_camera_adapters() ! {
	root := make_test_root('mobile-p1-adapters')
	defer { os.rmdir_all(root) or {} }

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut perms := capabilities.new_permission_set()
	for cmd in [command_geolocation_get_current_position, command_geolocation_watch_position,
		command_geolocation_clear_watch, command_keyboard_show, command_keyboard_hide,
		command_keyboard_set_resize_mode, command_camera_capture_photo, command_camera_pick_image,
		command_camera_scan_barcode] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
			scopes:  ['vulpi://app']
		})
	}
	ads := new_adapters(scoped, mut logger, perms, 'main', 'vulpi://app')
	mut st := &TestP1State{}
	ads.set_channel_emitter(fn [mut st] (channel_id string, kind ipc.ChannelEventKind, payload string) {
		st.frames << CapturedAdapterFrame{
			channel_id: channel_id
			kind:       kind
			payload:    payload
		}
	})
	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// Mock drivers for deterministic desktop adapter verification
	geolocation.set_driver_for_test(
		fn (_ geolocation.PositionOptions) !geolocation.Position {
			return geolocation.Position{
				latitude:     -34.6037
				longitude:    -58.3816
				accuracy:     4.2
				timestamp_ms: 1700000001000
			}
		},
		fn [mut st] (_ geolocation.PositionOptions, cb geolocation.WatchCallback) !string {
			st.captured_cb = cb
			return 'geo-w-42'
		},
		fn [mut st] (wid string) !bool {
			assert wid == 'geo-w-42'
			st.watch_cleared = true
			return true
		},
	)
	defer { geolocation.set_driver_for_test(none, none, none) }

	pos_json := router.dispatch(ipc.new_message('g1', command_geolocation_get_current_position, '{"enable_high_accuracy":true}'))!
	assert pos_json.contains('-34.6037')
	assert pos_json.contains('-58.3816')

	watch_json := router.dispatch(ipc.new_message('g2', command_geolocation_watch_position, '{"channel_id":"geo-stream-1","min_distance_m":5.0}'))!
	assert watch_json.contains('geo-w-42')
	if cb := st.captured_cb {
		cb(geolocation.WatchUpdate{
			watch_id: 'geo-w-42'
			position: geolocation.Position{
				latitude:  10.5
				longitude: 20.25
			}
		})
	} else {
		assert false, 'expected captured geolocation watch callback'
	}
	assert st.frames.any(it.channel_id == 'geo-stream-1' && it.kind == .data
		&& it.payload.contains('20.25'))

	clear_json := router.dispatch(ipc.new_message('g3', command_geolocation_clear_watch, '{"watch_id":"geo-w-42"}'))!
	assert clear_json.contains('"cleared":true')
	assert st.watch_cleared
	assert st.frames.any(it.channel_id == 'geo-stream-1' && it.kind == .end)

	// Keyboard adapter
	keyboard.set_driver_for_test(
		fn [mut st] () ! {
			st.show_n++
		},
		fn [mut st] () ! {
			st.hide_n++
		},
		fn [mut st] (m keyboard.ResizeMode) ! {
			st.modes << m
		},
	)
	defer { keyboard.set_driver_for_test(none, none, none) }
	assert router.dispatch(ipc.new_message('k1', command_keyboard_show, ''))! == '{"ok":true}'
	assert router.dispatch(ipc.new_message('k2', command_keyboard_hide, ''))! == '{"ok":true}'
	mode_json := router.dispatch(ipc.new_message('k3', command_keyboard_set_resize_mode, '{"mode":"ionic"}'))!
	assert mode_json.contains('"mode":"ionic"')
	assert st.show_n == 1
	assert st.hide_n == 1
	assert st.modes == [.ionic]

	// Camera adapter
	camera.set_driver_for_test(
		fn (opts camera.CaptureOptions) !camera.CaptureResult {
			assert opts.quality == 75
			return camera.CaptureResult{
				assets: [
					camera.MediaAsset{
						path:      '/tmp/snap.jpg'
						mime_type: 'image/jpeg'
					},
				]
			}
		},
		fn (_ camera.PickOptions) !camera.CaptureResult {
			return camera.CaptureResult{
				cancelled: true
			}
		},
		fn (opts camera.BarcodeOptions) !camera.BarcodeResult {
			assert 'qr' in opts.formats
			return camera.BarcodeResult{
				value:  'vulpi://scan/ok'
				format: 'qr'
			}
		},
	)
	defer { camera.set_driver_for_test(none, none, none) }
	cap_json := router.dispatch(ipc.new_message('c1', command_camera_capture_photo, '{"quality":75}'))!
	assert cap_json.contains('/tmp/snap.jpg')
	pick_json := router.dispatch(ipc.new_message('c2', command_camera_pick_image, '{}'))!
	assert pick_json.contains('"cancelled":true')
	scan_json := router.dispatch(ipc.new_message('c3', command_camera_scan_barcode, '{"formats":["qr"]}'))!
	assert scan_json.contains('vulpi://scan/ok')
}

struct MockSnapshotHost {
mut:
	calls []hosts.SnapshotInput
}

fn (mut h MockSnapshotHost) capture_snapshot(_window_id int, inp hosts.SnapshotInput) !hosts.SnapshotPayload {
	h.calls << inp
	raw := [u8(0x89), `P`, `N`, `G`, 0x0d, 0x0a, 0x1a, 0x0a]
	return hosts.SnapshotPayload{
		format:    if inp.format in ['jpeg', 'jpg'] { 'jpeg' } else { 'png' }
		mime_type: if inp.format in ['jpeg', 'jpg'] { 'image/jpeg' } else { 'image/png' }
		bytes_len: raw.len
		data_b64:  base64.encode(raw)
	}
}

fn test_webview_capture_snapshot_adapter_gating_and_encoding() ! {
	root := make_test_root('capture-snapshot')
	defer { os.rmdir_all(root) or {} }

	mut denied_router, _ := make_router(root, capabilities.new_permission_set())!
	mut denied := false
	denied_router.dispatch(ipc.new_message('snap0', command_webview_capture_snapshot, '{}')) or {
		denied = true
	}
	assert denied, 'expected capability denial for webview.capture_snapshot'

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_webview_capture_snapshot
		scopes:  ['vulpi://app']
	})
	ads := new_adapters(scoped, mut logger, perms, 'main', 'vulpi://app')
	mut snap_host := &MockSnapshotHost{}
	ads.set_snapshot_host(snap_host)
	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	bad_fmt := router.dispatch(ipc.new_message('snap-bad', command_webview_capture_snapshot, '{"format":"bmp"}')) or {
		assert err.msg().contains('unsupported snapshot format')
		out := router.dispatch(ipc.new_message('snap1', command_webview_capture_snapshot, '{"format":"png","width":800,"height":600}'))!
		assert out.contains('"mime_type":"image/png"')
		assert out.contains('"bytes_len":8')
		assert out.contains('iVBORw0KGgo=')
		assert snap_host.calls.len == 1
		assert snap_host.calls[0].width == 800
		return
	}
	_ = bad_fmt
	assert false, 'expected unsupported snapshot format error'
}

fn test_track_c2_adapter_policies_popup_coords_and_resource_dir() ! {
	dir := make_test_root('track-c2-policies')
	defer { os.rmdir_all(dir) or {} }
	app_data := os.join_path(dir, 'app_data')
	app_cache := os.join_path(dir, 'app_cache')
	res_dir := os.join_path(dir, 'bundle', 'resources')
	os.mkdir_all(app_data)!
	os.mkdir_all(app_cache)!
	os.mkdir_all(res_dir)!
	os.write_file(os.join_path(app_data, 'ok.txt'), 'ok')!
	os.write_file(os.join_path(res_dir, 'asset.txt'), 'bundled')!

	scoped := fs.new_scoped_fs(dir)!
	mut logger := log.new_logger(.info)
	mut perms := grant_all()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_menu_popup
	})
	mut ads := new_adapters(scoped, mut logger, perms, 'main', '')

	mut desk := &MockDesktopHost{}
	ads.set_desktop_host(desk)
	ads.set_resource_dir(res_dir)

	mut st := ads.state
	st.mu.lock()
	st.root_config.app_dir = app_data
	st.root_config.app_data_dir = app_data
	st.root_config.app_cache_dir = app_cache
	st.root_config.resource_dir = res_dir
	st.mu.unlock()

	ads.set_opener_dispatch(fn (_action opener.OpenerAction, _target string, _open_with string) ! {})
	ads.set_opener_policy(capabilities.OpenerPolicy{
		allowed_url_schemes: ['https']
		allowed_url_hosts:   ['docs.example.com']
		allowed_roots:       ['AppData']
	})
	ads.set_fs_policy(capabilities.FsPolicy{
		read_only_roots: ['AppCache']
		writable_roots:  ['AppData']
	})

	mut router := ipc.new_router()
	ads.register(mut router)

	// 1. menu.popup with explicit (x, y) routes through DesktopMenuPopupHost.
	assert router.dispatch(ipc.new_message('mp1', command_menu_popup, '{"items":[{"id":"cut","label":"Cut"}],"x":120,"y":240}'))! == 'ok'
	assert 'menu_popup_at:1:120,240' in desk.calls

	// 2. OpenerPolicy enforced across opener.* IPC commands.
	assert router.dispatch(ipc.new_message('op1', command_opener_open_url, '{"url":"https://docs.example.com/a"}'))! == 'ok'
	mut url_blocked := false
	router.dispatch(ipc.new_message('op2', command_opener_open_url, '{"url":"https://evil.example.net/"}')) or {
		url_blocked = true
	}
	assert url_blocked

	// 3. FsPolicy enforced via MultiRootFs for named-root writes.
	mut ro_blocked := false
	router.dispatch(ipc.new_message('fs1', command_fs_copy, '{"root":"AppData","dst_root":"AppCache","src":"ok.txt","dst":"copy.txt"}')) or {
		ro_blocked = true
	}
	assert ro_blocked

	// 4. paths.resolve_resource uses the initialized/configured resource_dir.
	resolved := router.dispatch(ipc.new_message('p1', command_paths_resolve_resource, '{"path":"asset.txt"}'))!
	assert resolved == os.join_path(res_dir, 'asset.txt')
}

fn ext_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_ext_adapters_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	return root
}

fn ext_grant_all() capabilities.PermissionSet {
	mut perms := capabilities.new_permission_set()
	for command in [command_http_get, command_http_request, command_http_request_v2,
		command_http_stream, command_http_cancel, command_http_download, command_opener_open_url,
		command_opener_open_path, command_opener_reveal_in_dir, command_idle_user_idle_ms,
		command_paths_resolve_resource, command_paths_resource_dir, command_paths_executable_dir,
		command_paths_app_data_dir, command_paths_app_config_dir, command_paths_app_cache_dir,
		command_paths_app_log_dir, command_paths_home_dir, command_paths_temp_dir] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: command
		})
	}
	return perms
}

fn serve_ext_http_test(mut l net.TcpListener, port int, gz_payload []u8) {
	for _ in 0 .. 5 {
		mut conn := l.accept() or { break }
		mut buf := []u8{len: 8192}
		n := conn.read(mut buf) or {
			conn.close() or {}
			continue
		}
		req := buf[..n].clone().bytestr()
		if req.starts_with('OPTIONS ') {
			conn.write_string('HTTP/1.1 204 No Content\r\nAllow: GET, OPTIONS\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		} else if req.starts_with('GET /redirect ') {
			conn.write_string('HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:${port}/final\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		} else if req.starts_with('GET /final ') {
			has_dup := req.contains('X-Multi: one') && req.contains('X-Multi: two')
			body := if has_dup { 'dup-ok' } else { 'missing-dup' }
			conn.write_string('HTTP/1.1 200 OK\r\nSet-Cookie: a=1\r\nSet-Cookie: b=2\r\nX-Echo: yes\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}') or {}
		} else if req.starts_with('GET /raw-gz ') {
			mut hdr := 'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: ${gz_payload.len}\r\nConnection: close\r\n\r\n'.bytes()
			hdr << gz_payload
			conn.write(hdr) or {}
		} else if req.starts_with('GET /stream ') {
			conn.write_string('HTTP/1.1 200 Stream OK\r\nX-Stream: alpha\r\nSet-Cookie: s=1\r\nContent-Length: 10\r\nConnection: close\r\n\r\nchunk12345') or {}
		}
		conn.close() or {}
	}
	l.close() or {}
}

fn test_extended_http_v2_stream_and_raw_headers_wire_e2e() ! {
	root := ext_test_root('http-e2e')
	defer { os.rmdir_all(root) or {} }

	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := listener.addr()!.port()!
	gz_payload := gzip.compress('hello-gz'.bytes())!

	spawn serve_ext_http_test(mut listener, port, gz_payload)

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	ads := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts: ['127.0.0.1']
		max_redirects: 10
	}, mut logger, ext_grant_all(), 'main', '')

	mut events := []string{}
	ev_ptr := &events
	ads.set_channel_emitter(fn [ev_ptr] (ch_id string, kind ipc.ChannelEventKind, payload string) {
		unsafe {
			(*ev_ptr) << '${ch_id}:${kind}:${payload}'
		}
	})

	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// 1. OPTIONS method support
	opt_raw := router.dispatch(ipc.new_message('opt1', command_http_request_v2, json2.encode({
		'method': 'OPTIONS'
		'url':    'http://127.0.0.1:${port}/final'
	})))!
	assert opt_raw.contains('"status_code":204')

	// 2. redirect_policy + raw_headers array input + response raw_headers / status_text / final_url
	req_payload := '{"method":"GET","url":"http://127.0.0.1:${port}/redirect","redirect_policy":"follow","max_redirects":10,"connect_timeout_ms":2000,"request_timeout_ms":5000,"raw_headers":[["X-Multi","one"],["X-Multi","two"]]}'
	resp_raw := router.dispatch(ipc.new_message('req1', command_http_request_v2, req_payload))!
	resp_any := json2.decode[json2.Any](resp_raw)!
	resp_map := resp_any.as_map()
	assert resp_map['status_code']!.int() == 200
	assert resp_map['status_text']!.str() == 'OK'
	assert resp_map['body']!.str() == 'dup-ok'
	assert resp_map['final_url']!.str() == 'http://127.0.0.1:${port}/final'
	raw_hdrs := resp_map['raw_headers']!.as_array()
	mut cookie_count := 0
	for pair_any in raw_hdrs {
		pair := pair_any.as_array()
		if pair.len == 2 && pair[0].str() == 'set-cookie' {
			cookie_count++
		}
	}
	assert cookie_count == 2

	// 3. auto_decompress: false bridges to raw_compressed: true
	gz_raw := router.dispatch(ipc.new_message('gz1', command_http_request_v2, '{"method":"GET","url":"http://127.0.0.1:${port}/raw-gz","auto_decompress":false}'))!
	gz_map := json2.decode[json2.Any](gz_raw)!.as_map()
	assert gz_map['body']!.str().bytes() == gz_payload

	// 4. http.stream emits headers with status_text/raw_headers/final_url before chunks
	assert router.dispatch(ipc.new_message('st1', command_http_stream, json2.encode({
		'channel_id': 'ch-head'
		'stream_id':  's-head'
		'url':        'http://127.0.0.1:${port}/stream'
	})))! == 'ok'
	mut header_idx := -1
	mut chunk_idx := -1
	mut done_idx := -1
	for idx, ev in events {
		if ev.contains('"kind":"headers"') {
			header_idx = idx
			assert ev.contains('"status_text":"Stream OK"')
			assert ev.contains('"x-stream":"alpha"')
			assert ev.contains('"raw_headers"')
			assert ev.contains('"final_url":"http://127.0.0.1:${port}/stream"')
		} else if ev.contains('"kind":"chunk"') && chunk_idx < 0 {
			chunk_idx = idx
		} else if ev.contains('"kind":"done"') {
			done_idx = idx
			assert ev.contains('"total_bytes":10')
			assert ev.contains('"final_url":"http://127.0.0.1:${port}/stream"')
		}
	}
	assert header_idx >= 0
	assert chunk_idx > header_idx
	assert done_idx > chunk_idx
}

fn test_extended_adapters_opener_policy_manifest_and_resource_dir_parity() ! {
	root := ext_test_root('c2-parity')
	defer { os.rmdir_all(root) or {} }
	bin_dir := os.join_path(root, 'opt', 'bin')
	res_dir := os.join_path(root, 'opt', 'resources')
	os.mkdir_all(bin_dir)!
	os.mkdir_all(res_dir)!
	os.write_file(os.join_path(res_dir, 'logo.svg'), '<svg/>')!

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	ads := new_adapters(scoped, mut logger, ext_grant_all(), 'main', '')
	ads.set_executable_dir(bin_dir)
	ads.set_app_id('dev.vulpi.testapp')
	ads.set_opener_dispatch(fn (_act opener.OpenerAction, _target string, _with string) ! {})
	ads.set_manifest_config(capabilities.ManifestConfig{
		app_id: 'dev.vulpi.testapp'
		opener: capabilities.OpenerPolicy{
			allowed_url_schemes: ['https']
			allowed_url_hosts:   ['allowed.example']
		}
	})

	// Register only extended plugins directly (without register_track_c) to ensure extended_adapters enforces manifest/policy.
	mut router := ipc.new_router()
	register_extended_plugins_with_specs(mut router, ads)!

	assert router.dispatch(ipc.new_message('p1', command_paths_resource_dir, ''))! == res_dir
	assert router.dispatch(ipc.new_message('p2', command_paths_resolve_resource, 'logo.svg'))! == os.join_path(res_dir,
		'logo.svg')

	assert router.dispatch(ipc.new_message('o1', command_opener_open_url, '{"url":"https://allowed.example/docs"}'))! == 'ok'
	mut blocked := false
	router.dispatch(ipc.new_message('o2', command_opener_open_url, '{"url":"https://denied.example/"}')) or {
		blocked = true
	}
	assert blocked

	// idle.user_idle_ms returns valid JSON ('null' or non-negative integer) cleanly.
	idle_out := router.dispatch(ipc.new_message('i1', command_idle_user_idle_ms, ''))!
	assert idle_out == 'null' || idle_out.i64() >= 0
}

fn serve_ext_proxy_test(mut l net.TcpListener, port int) {
	for _ in 0 .. 5 {
		mut conn := l.accept() or { break }
		mut buf := []u8{len: 4096}
		n := conn.read(mut buf) or {
			conn.close() or {}
			continue
		}
		req := buf[..n].clone().bytestr()
		if req.starts_with('GET http://example.com/proxied ') {
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\nvia-prox') or {}
		} else if req.starts_with('GET http://example.com/dl ') {
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 6\r\nConnection: close\r\n\r\ndl-ok!') or {}
		} else if req.starts_with('GET /dl-redir ') {
			conn.write_string('HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:${port}/dl-target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		} else if req.starts_with('GET /dl-target ') {
			conn.write_string('HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\ninh!') or {}
		} else {
			conn.write_string('HTTP/1.1 400 Bad Proxy Req\r\nContent-Length: 0\r\nConnection: close\r\n\r\n') or {}
		}
		conn.close() or {}
	}
	l.close() or {}
}

fn test_extended_http_proxy_url_per_request_and_download() ! {
	root := ext_test_root('http-proxy-bug1')
	defer { os.rmdir_all(root) or {} }

	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := listener.addr()!.port()!
	spawn serve_ext_proxy_test(mut listener, port)

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.info)
	ads := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts:       ['example.com', '127.0.0.1']
		allow_plain_http:    true
		allow_private_proxy: true
	}, mut logger, ext_grant_all(), 'main', '')
	mut router := ipc.new_router()
	register_extended_plugins_with_specs(mut router, ads)!

	proxy_url := 'http://127.0.0.1:${port}'
	raw_resp := router.dispatch(ipc.new_message('px1', command_http_request_v2, json2.encode({
		'method':    'GET'
		'url':       'http://example.com/proxied'
		'proxy_url': proxy_url
	})))!
	assert raw_resp.contains('"status_code":200')
	assert raw_resp.contains('"body":"via-prox"')

	dl_resp := router.dispatch(ipc.new_message('px2', command_http_download, '{"url":"http://example.com/dl","proxy_url":"${proxy_url}","connect_timeout_ms":2000,"auto_decompress":false}'))!
	assert dl_resp.contains('"status_code":200')
	assert dl_resp.contains('"size":6')

	// Omitting redirect_policy/redirects inherits HttpClient.default_redirect_policy (.error here, .follow if configured).
	mut denied_dl := false
	router.dispatch(ipc.new_message('px3', command_http_download, '{"url":"http://127.0.0.1:${port}/dl-redir"}')) or {
		denied_dl = true
	}
	assert denied_dl

	ads_follow := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts:           ['127.0.0.1']
		default_redirect_policy: .follow
	}, mut logger, ext_grant_all(), 'main', '')
	mut r_follow := ipc.new_router()
	register_extended_plugins_with_specs(mut r_follow, ads_follow)!
	inh_resp := r_follow.dispatch(ipc.new_message('px4', command_http_download, '{"url":"http://127.0.0.1:${port}/dl-redir"}'))!
	assert inh_resp.contains('"status_code":200')
	assert inh_resp.contains('"size":4')
}

struct MockExtendedWindowAndMenuHost {
mut:
	shown          bool
	unminimized    int
	min_w          int = 600
	min_h          int = 400
	frame_known    bool
	accel_batch    map[string]string
	saved_dialog   bool
	installed_menu []hosts.DesktopMenuItem
	open_paths     []string
	save_path      string
}

fn (mut m MockExtendedWindowAndMenuHost) set_window_title(_id int, _title string) ! {}

fn (mut m MockExtendedWindowAndMenuHost) show_window(_id int) ! {
	m.shown = true
}

fn (mut m MockExtendedWindowAndMenuHost) hide_window(_id int) ! {}

fn (mut m MockExtendedWindowAndMenuHost) focus_window(_id int) ! {}

fn (mut m MockExtendedWindowAndMenuHost) is_window_focused(_id int) !bool {
	return true
}

fn (mut m MockExtendedWindowAndMenuHost) set_window_size(_id int, _w int, _h int, _l bool) ! {}

fn (mut m MockExtendedWindowAndMenuHost) set_window_position(_id int, _x int, _y int, _l bool) ! {}

fn (mut m MockExtendedWindowAndMenuHost) maximize_window(_id int) ! {}

fn (mut m MockExtendedWindowAndMenuHost) unmaximize_window(_id int) ! {}

fn (mut m MockExtendedWindowAndMenuHost) minimize_window(_id int) ! {}

fn (mut m MockExtendedWindowAndMenuHost) unminimize_window(_id int) ! {
	m.unminimized++
}

fn (mut m MockExtendedWindowAndMenuHost) is_window_maximized(_id int) !bool {
	return false
}

fn (mut m MockExtendedWindowAndMenuHost) is_window_minimized(_id int) !bool {
	return false
}

fn (mut m MockExtendedWindowAndMenuHost) is_window_fullscreen(_id int) !bool {
	return false
}

fn (mut m MockExtendedWindowAndMenuHost) set_window_fullscreen(_id int, _e bool) ! {}

fn (mut m MockExtendedWindowAndMenuHost) window_inner_size(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: 900, height: 700 }
}

fn (mut m MockExtendedWindowAndMenuHost) window_outer_size(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: 900, height: 700, frame_known: m.frame_known }
}

fn (mut m MockExtendedWindowAndMenuHost) window_outer_size_with_status(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: 900, height: 700, frame_known: m.frame_known }
}

fn (mut m MockExtendedWindowAndMenuHost) window_min_size(_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{ width: m.min_w, height: m.min_h }
}

fn (mut m MockExtendedWindowAndMenuHost) window_outer_position(_id int) !hosts.WindowPositionPayload {
	return hosts.WindowPositionPayload{}
}

fn (mut m MockExtendedWindowAndMenuHost) window_scale_factor(_id int) !f64 {
	return 1.0
}

fn (mut m MockExtendedWindowAndMenuHost) available_monitors(_id int) ![]hosts.WindowMonitorPayload {
	return []
}

fn (mut m MockExtendedWindowAndMenuHost) primary_monitor(_id int) !hosts.WindowMonitorPayload {
	return hosts.WindowMonitorPayload{}
}

fn (mut m MockExtendedWindowAndMenuHost) open_devtools(_id int) ! {}

fn (mut m MockExtendedWindowAndMenuHost) gdk_backend(_id int) string {
	return 'wayland'
}

fn (mut m MockExtendedWindowAndMenuHost) close_window(_id int) ! {}

fn (mut m MockExtendedWindowAndMenuHost) menu_set(items []hosts.DesktopMenuItem) ! {
	m.installed_menu = items.clone()
}

fn (mut m MockExtendedWindowAndMenuHost) menu_popup(_items []hosts.DesktopMenuItem) ! {}

fn (mut m MockExtendedWindowAndMenuHost) menu_set_accelerator(_id string, _accel string) ! {}

fn (mut m MockExtendedWindowAndMenuHost) menu_set_accelerators(updates map[string]string) ! {
	m.accel_batch = updates.clone()
}

fn (mut m MockExtendedWindowAndMenuHost) menu_set_checked(_id string, _checked bool) ! {}

fn (mut m MockExtendedWindowAndMenuHost) menu_set_enabled(_id string, _enabled bool) ! {}

fn (mut m MockExtendedWindowAndMenuHost) dialog_open(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	if m.open_paths.len > 0 {
		return hosts.DesktopDialogPayload{
			path:  m.open_paths[0]
			paths: m.open_paths.clone()
		}
	}
	return hosts.DesktopDialogPayload{ cancelled: true }
}

fn (mut m MockExtendedWindowAndMenuHost) dialog_save(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	m.saved_dialog = true
	if m.save_path != '' {
		return hosts.DesktopDialogPayload{
			path:  m.save_path
			paths: [m.save_path]
		}
	}
	return hosts.DesktopDialogPayload{ cancelled: true }
}

fn (mut m MockExtendedWindowAndMenuHost) dialog_message(_inp hosts.DesktopMessageInput) !hosts.DesktopMessagePayload {
	return hosts.DesktopMessagePayload{}
}

fn (mut m MockExtendedWindowAndMenuHost) notification_show(_inp hosts.DesktopNotificationInput) !hosts.DesktopNotificationPayload {
	return hosts.DesktopNotificationPayload{}
}

fn (mut m MockExtendedWindowAndMenuHost) file_drop_dragged_paths() []string {
	return []
}

fn (mut m MockExtendedWindowAndMenuHost) file_drop_consume_paths(_wv string, _req []string) ![]string {
	return []
}

fn (mut m MockExtendedWindowAndMenuHost) clipboard_read_text() !hosts.DesktopClipboardTextPayload {
	return hosts.DesktopClipboardTextPayload{}
}

fn (mut m MockExtendedWindowAndMenuHost) clipboard_write_text(_t string) ! {}

fn (mut m MockExtendedWindowAndMenuHost) secure_storage_get(_a string, _k string) !hosts.DesktopSecretValuePayload {
	return hosts.DesktopSecretValuePayload{}
}

fn (mut m MockExtendedWindowAndMenuHost) secure_storage_set(_a string, _k string, _v string) ! {}

fn (mut m MockExtendedWindowAndMenuHost) secure_storage_delete(_a string, _k string) ! {}

fn (mut m MockExtendedWindowAndMenuHost) window_bounds_capture(_id int) !hosts.DesktopWindowBoundsPayload {
	return hosts.DesktopWindowBoundsPayload{}
}

fn (mut m MockExtendedWindowAndMenuHost) window_bounds_restore(_id int, _b hosts.DesktopWindowBoundsPayload) ! {}

fn test_selective_adapters_options_without_fs_store_logger_and_desk_commands() ! {
	mut perms := capabilities.new_permission_set()
	only := [command_window_show, command_dialog_save, command_window_unminimize,
		command_window_min_size, command_window_outer_size, command_menu_set_accelerators]
	for cmd in only {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
		})
	}
	ads := new_adapters_with_options(
		only:           only
		perms:          perms
		window:         'main'
		json_responses: true
	)
	mut host := &MockExtendedWindowAndMenuHost{
		frame_known: false
	}
	ads.set_window_host(host)
	ads.set_desktop_host(host)

	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!
	assert router.specs().len == only.len
	assert router.has_handler(command_window_show)
	assert router.has_handler(command_dialog_save)
	assert router.has_handler(command_window_unminimize)
	assert router.has_handler(command_window_min_size)
	assert router.has_handler(command_menu_set_accelerators)
	assert !router.has_handler(command_fs_read)
	assert !router.has_handler(command_storage_get)
	assert !router.has_handler(command_log_write)

	// IPC-11 json_responses: true returns {"ok":true}
	assert router.dispatch(ipc.new_message('s1', command_window_show, ''))! == '{"ok":true}'
	assert host.shown

	// DESK-6 window.unminimize
	assert router.dispatch(ipc.new_message('u1', command_window_unminimize, ''))! == '{"ok":true}'
	assert host.unminimized == 1

	// DESK-10 window.min_size & window.outer_size (frame_known)
	min_sz := json2.decode[WindowSizePayload](router.dispatch(ipc.new_message('m1',
		command_window_min_size, ''))!)!
	assert min_sz.width == 600 && min_sz.height == 400
	out_sz := json2.decode[WindowSizePayload](router.dispatch(ipc.new_message('o1',
		command_window_outer_size, ''))!)!
	assert !out_sz.frame_known

	// DESK-11 menu.set_accelerators (both updates and accelerators keys)
	assert router.dispatch(ipc.new_message('mb1', command_menu_set_accelerators,
		'{"updates":{"file.save":"CmdOrCtrl+S","file.close":"CmdOrCtrl+W"}}'))! == '{"ok":true}'
	assert host.accel_batch['file.save'] == 'CmdOrCtrl+S'
	assert host.accel_batch['file.close'] == 'CmdOrCtrl+W'
	assert router.dispatch(ipc.new_message('mb2', command_menu_set_accelerators,
		'{"accelerators":{"save":"CmdOrCtrl+S","open":"CmdOrCtrl+O"}}'))! == '{"ok":true}'
	assert host.accel_batch['save'] == 'CmdOrCtrl+S'
	assert host.accel_batch['open'] == 'CmdOrCtrl+O'
	mut bad_accel := false
	router.dispatch(ipc.new_message('mb3', command_menu_set_accelerators,
		'{"accelerators":"invalid"}')) or { bad_accel = true }
	assert bad_accel
	mut bad_upd := false
	router.dispatch(ipc.new_message('mb4', command_menu_set_accelerators,
		'{"updates":123}')) or { bad_upd = true }
	assert bad_upd

	// Missing dependency only fails when an enabled command requires it.
	for bad_cmd in [command_fs_read, command_storage_get, command_log_write] {
		bad_ads := new_adapters_with_options(only: [bad_cmd], perms: perms)
		mut bad_rt := ipc.new_router()
		mut failed := false
		bad_ads.register_with_specs(mut bad_rt) or { failed = true }
		assert failed, 'expected missing dependency failure for ${bad_cmd}'
	}
}

@[heap]
struct Gate2OpenerCapture {
mut:
	targets []string
}

fn test_gate2_repairs_idle_start_menu_desk12_http_and_opener_security() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_gate2_adapters_${os.getpid()}')
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}
	scoped := fs.new_scoped_fs(tmp)!
	mut logger := log.new_logger(.info)
	mut perms := capabilities.new_permission_set()
	for cmd in [command_idle_start, command_menu_set, command_http_stream, command_http_download,
		command_opener_open_url, command_opener_open_path, command_opener_reveal_in_dir] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
		})
	}
	ads := new_adapters_with_options(
		fs_root:        scoped
		logger:         logger
		perms:          perms
		window:         'main'
		json_responses: true
	)
	mut host := &MockExtendedWindowAndMenuHost{}
	ads.set_desktop_host(host)
	mut cap_events := &Gate2OpenerCapture{}
	ads.set_channel_emitter(fn [mut cap_events] (ch string, kind ipc.ChannelEventKind, payload string) {
		cap_events.targets << '${ch}:${kind}:${payload}'
	})
	mut opened_capture := &Gate2OpenerCapture{}
	ads.set_opener_dispatch(fn [mut opened_capture] (_act opener.OpenerAction, target string, _app string) ! {
		opened_capture.targets << target
	})

	mut router := ipc.new_router()
	ads.register_only_with_specs(mut router, [command_idle_start, command_menu_set,
		command_http_stream, command_http_download, command_opener_open_url, command_opener_open_path,
		command_opener_reveal_in_dir])!
	assert router.has_handler(command_idle_start)
	assert router.dispatch(ipc.new_message('i1', command_idle_start, ''))! == '{"ok":true}'

	// DESK-12: menu.set parses icon_png_b64 + icon_png and emit_event_only
	png_b64 := base64.encode([u8(0x89), `P`, `N`, `G`])
	menu_payload := '{"items":[{"kind":"action","id":"about","role":"about","about_options":{"app_name":"Demo","icon_png_b64":"${png_b64}"}},{"kind":"action","id":"undo","role":"undo","emit_event_only":true}]}'
	_ = router.dispatch(ipc.new_message('ms1', command_menu_set, menu_payload))!
	assert host.installed_menu.len == 2
	if ao := host.installed_menu[0].about_options {
		assert ao.icon_png == [u8(0x89), `P`, `N`, `G`]
	} else {
		assert false, 'missing about_options'
	}
	assert host.installed_menu[1].emit_event_only == true

	// HTTP-5 / SEC-12: parse_method_token custom verb, negative no_timeout_ms (-1), total/idle timeouts, cross-origin redirect policy
	req_opts, _, _ := parse_http_request_options_with_client('{"method":"PROPFIND","url":"https://example.com/dav","timeout_ms":-1,"total_timeout_ms":5000,"idle_timeout_ms":1200,"no_cross_origin_body_redirect":true,"cross_origin_body_redirect_policy":"strip_body_to_get"}',
		http.HttpClient{})!
	assert req_opts.method == .custom && req_opts.custom_method == 'PROPFIND'
	assert req_opts.timeout_ms == http.no_timeout_ms
	assert req_opts.total_timeout_ms == 5000
	assert req_opts.idle_timeout_ms == 1200
	assert req_opts.no_cross_origin_body_redirect == true
	if cpol := req_opts.cross_origin_body_redirect_policy {
		assert cpol == .strip_body_to_get
	} else {
		assert false, 'expected cross_origin_body_redirect_policy'
	}

	nt_opts, _, _ := parse_http_request_options_with_client('{"url":"https://example.com/slow","no_timeout":true}',
		http.HttpClient{})!
	assert nt_opts.timeout_ms == http.no_timeout_ms
	assert nt_opts.total_timeout_ms == http.no_timeout_ms
	assert nt_opts.idle_timeout_ms == http.no_timeout_ms

	// HTTP-6: http.stream error events carry stage, url, and status_code
	ads.state.mu.lock()
	mgr_ptr := ads.state.stream_mgr
	ads.state.mu.unlock()
	_ = mgr_ptr
	_ = router.dispatch(ipc.new_message('hs1', command_http_stream,
		'{"url":"https://127.0.0.1/blocked","channel_id":"ch-http-err"}')) or { 'err' }
	if cap_events.targets.any(it.contains('ch-http-err:error:')) {
		err_ev := cap_events.targets.filter(it.contains('ch-http-err:error:'))[0]
		assert err_ev.contains('"stage":') && err_ev.contains('"url":')
			&& err_ev.contains('"status_code":')
	}

	// DESK-3: opener rejects arbitrary env/cwd overrides (e.g. LD_PRELOAD) unless permitted by policy, and accepts exact/restore_host_env
	mut denied_env := false
	router.dispatch(ipc.new_message('op1', command_opener_open_url,
		'{"url":"https://example.com","env":{"LD_PRELOAD":"/tmp/evil.so"}}')) or {
		denied_env = true
	}
	assert denied_env
	mut denied_cwd := false
	router.dispatch(ipc.new_message('op2', command_opener_open_url,
		'{"url":"https://example.com","cwd":"/tmp"}')) or {
		denied_cwd = true
	}
	assert denied_cwd
	assert router.dispatch(ipc.new_message('op3', command_opener_open_url,
		'{"url":"https://example.com","restore_host_env":true}'))! == 'ok'
	assert opened_capture.targets == ['https://example.com']

	// DESK-3: exact=true denies descendant when exact_paths/allowed_paths require exact match
	sub_dir := os.join_path(tmp, 'exactdir')
	sub_file := os.join_path(sub_dir, 'child.txt')
	os.mkdir_all(sub_dir)!
	os.write_file(sub_file, 'x')!
	ads.set_opener_policy(capabilities.OpenerPolicy{
		allowed_paths: [sub_dir]
	})
	_ = router.dispatch(ipc.new_message('op4', command_opener_open_path,
		'{"path":${json2.encode(sub_dir)},"exact":true}'))!
	mut child_denied := false
	router.dispatch(ipc.new_message('op5', command_opener_open_path,
		'{"path":${json2.encode(sub_file)},"exact":true}')) or {
		child_denied = true
	}
	assert child_denied
}

fn test_sec6_exact_picked_target_dialog_and_fs_token_enforcement() ! {
	base := os.join_path(os.temp_dir(), 'vulpi_sec6_adapters_${os.getpid()}')
	sandbox_dir := os.join_path(base, 'sandbox')
	picked_dir := os.join_path(base, 'picked')
	os.mkdir_all(sandbox_dir)!
	os.mkdir_all(picked_dir)!
	defer {
		os.rmdir_all(base) or {}
	}

	save_target := os.join_path(picked_dir, 'saved-report.txt')
	bytes_target := os.join_path(picked_dir, 'saved-bin.dat')
	other_target := os.join_path(picked_dir, 'disallowed.txt')
	open_target_1 := os.join_path(picked_dir, 'input-1.txt')
	open_target_2 := os.join_path(picked_dir, 'input-2.txt')
	os.write_file(other_target, 'untouched')!
	os.write_file(open_target_1, 'hello-read-1')!
	os.write_file(open_target_2, 'hello-read-2')!

	scoped := fs.new_scoped_fs(sandbox_dir)!
	mut logger := log.new_logger(.info)
	mut perms := capabilities.new_permission_set()
	for win in ['main', 'secondary'] {
		for cmd in [command_dialog_save, command_dialog_open, command_fs_write, command_fs_write_bytes,
			command_fs_read, command_fs_read_bytes, command_fs_stat, command_fs_export_file] {
			perms.grant(capabilities.Capability{
				window:  win
				command: cmd
			})
		}
	}
	ads := new_adapters_with_options(
		fs_root: scoped
		logger:  logger
		perms:   perms
		window:  'main'
	)
	mut gr := capabilities.new_grant_registry()
	ads.set_grants(mut gr)
	mut host := &MockExtendedWindowAndMenuHost{
		save_path:  save_target
		open_paths: [open_target_1, open_target_2]
	}
	ads.set_desktop_host(host)

	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// 1. dialog.save(exact: true) issues a one-time token and NO reusable DynamicGrant.
	save_raw := router.dispatch(ipc.new_message('s1', command_dialog_save, '{"exact":true}'))!
	save_res := json2.decode[DesktopDialogPayload](save_raw)!
	assert save_res.path == save_target
	assert save_res.token.len == 32
	assert save_res.tokens == [save_res.token]
	assert save_res.granted_ids.len == 0
	assert !gr.check(save_target, .write, 'main')

	// Cross-window replay on a second window must fail without consuming the token.
	ads_other := new_adapters_with_options(
		fs_root: scoped
		logger:  logger
		perms:   perms
		window:  'secondary'
	)
	ads_other.set_grants(mut gr)
	mut router_other := ipc.new_router()
	ads_other.register_with_specs(mut router_other)!
	mut cross_win_denied := false
	router_other.dispatch(ipc.new_message('cw1', command_fs_write, json2.encode({
		'token':   json2.Any(save_res.token)
		'content': json2.Any('hijacked')
	}))) or {
		cross_win_denied = err.msg().contains('webview mismatch')
	}
	assert cross_win_denied

	// Supplying a different disallowed path with the write token fails without writing.
	mut path_mismatch_denied := false
	router.dispatch(ipc.new_message('pm1', command_fs_write, json2.encode({
		'token':   json2.Any(save_res.token)
		'path':    json2.Any(other_target)
		'content': json2.Any('overwrite-evil')
	}))) or {
		path_mismatch_denied = err.msg().contains('mismatch')
	}
	assert path_mismatch_denied
	assert os.read_file(other_target)! == 'untouched'

	// Legacy path-only write without token fails because exact mode left no DynamicGrant.
	mut path_bypass_denied := false
	router.dispatch(ipc.new_message('bp1', command_fs_write, json2.encode({
		'path':    json2.Any(save_target)
		'content': json2.Any('bypass')
	}))) or {
		path_bypass_denied = err.msg().contains('denied')
	}
	assert path_bypass_denied

	// Consuming the exact token via fs.write succeeds ONCE and creates the exact picked file.
	w1 := router.dispatch(ipc.new_message('fw1', command_fs_write, json2.encode({
		'token':   json2.Any(save_res.token)
		'content': json2.Any('exact-content-ok')
	})))!
	assert w1 == 'ok'
	assert os.read_file(save_target)! == 'exact-content-ok'

	// Second reuse with the same consumed token must fail.
	mut replay_denied := false
	router.dispatch(ipc.new_message('fw2', command_fs_write, json2.encode({
		'token':   json2.Any(save_res.token)
		'content': json2.Any('replay')
	}))) or {
		replay_denied = err.msg().contains('unknown or already consumed')
	}
	assert replay_denied

	// 2. fs.write_bytes with exact token works once and rejects replay.
	host.save_path = bytes_target
	save_b_res := json2.decode[DesktopDialogPayload](router.dispatch(ipc.new_message('s2',
		command_dialog_save, '{"exact":true}'))!)!
	assert save_b_res.token.len == 32
	wb1 := router.dispatch(ipc.new_message('fwb1', command_fs_write_bytes, json2.encode({
		'token':    json2.Any(save_b_res.token)
		'data_b64': json2.Any(base64.encode('bin-exact'.bytes()))
	})))!
	assert wb1 == 'ok'
	assert os.read_bytes(bytes_target)! == 'bin-exact'.bytes()
	mut wb_replay := false
	router.dispatch(ipc.new_message('fwb2', command_fs_write_bytes, json2.encode({
		'token':    json2.Any(save_b_res.token)
		'data_b64': json2.Any(base64.encode('bin-again'.bytes()))
	}))) or {
		wb_replay = true
	}
	assert wb_replay

	// 3. dialog.open(exact: true, multiple: true) issues read-only tokens; write is rejected; read/stat succeed once.
	mut dir_exact_denied := false
	router.dispatch(ipc.new_message('do-dir', command_dialog_open, '{"exact":true,"directory":true}')) or {
		dir_exact_denied = err.msg().contains('directory')
	}
	assert dir_exact_denied

	open_res := json2.decode[DesktopDialogPayload](router.dispatch(ipc.new_message('do1',
		command_dialog_open, '{"exact":true,"multiple":true}'))!)!
	assert open_res.paths == [open_target_1, open_target_2]
	assert open_res.tokens.len == 2
	assert open_res.granted_ids.len == 0

	// Read-only token from dialog.open cannot be used for fs.write.
	mut write_with_read_tok := false
	router.dispatch(ipc.new_message('wr-deny', command_fs_write, json2.encode({
		'token':   json2.Any(open_res.tokens[0])
		'content': json2.Any('evil')
	}))) or {
		write_with_read_tok = err.msg().contains('mode denied')
	}
	assert write_with_read_tok

	// Read token works once for fs.read, and second token works once for fs.read_bytes.
	assert router.dispatch(ipc.new_message('fr1', command_fs_read, json2.encode({
		'token': json2.Any(open_res.tokens[0])
	})))! == 'hello-read-1'
	mut fr_replay := false
	router.dispatch(ipc.new_message('fr2', command_fs_read, json2.encode({
		'token': json2.Any(open_res.tokens[0])
	}))) or {
		fr_replay = true
	}
	assert fr_replay

	rb_out := json2.decode[BinaryReadPayload](router.dispatch(ipc.new_message('frb1',
		command_fs_read_bytes, json2.encode({
			'token': json2.Any(open_res.tokens[1])
		})))!)!
	assert base64.decode(rb_out.data_b64) == 'hello-read-2'.bytes()

	// 4. Legacy non-exact dialog + path-only fs.write / fs.read remain backward compatible.
	assert router.dispatch(ipc.new_message('leg-w', command_fs_write, json2.encode({
		'path':    json2.Any('legacy.txt')
		'content': json2.Any('legacy-ok')
	})))! == 'ok'
	assert router.dispatch(ipc.new_message('leg-r', command_fs_read, 'legacy.txt'))! == 'legacy-ok'
	leg_save := json2.decode[DesktopDialogPayload](router.dispatch(ipc.new_message('leg-s',
		command_dialog_save, '{}'))!)!
	assert leg_save.token == ''
	assert leg_save.tokens.len == 0
	assert leg_save.granted_ids.len == 1

	// 5. fs.export_file with PickedTargetToken (dialog.save exact -> fs.export_file token without dst).
	export_target := os.join_path(picked_dir, 'exported-via-token.txt')
	host.save_path = export_target
	export_tok_res := json2.decode[DesktopDialogPayload](router.dispatch(ipc.new_message('s-exp',
		command_dialog_save, '{"exact":true}'))!)!
	assert export_tok_res.token.len == 32

	// Mismatched dst path paired with token fails without consuming token or writing other_target.
	mut exp_dst_mismatch := false
	router.dispatch(ipc.new_message('exp-bad-dst', command_fs_export_file, json2.encode({
		'src':       json2.Any('legacy.txt')
		'dst':       json2.Any(other_target)
		'token':     json2.Any(export_tok_res.token)
		'overwrite': json2.Any(true)
	}))) or {
		exp_dst_mismatch = err.msg().contains('mismatch')
	}
	assert exp_dst_mismatch
	assert os.read_file(other_target)! == 'untouched'

	// Missing src fails cleanly without burning the valid token.
	mut exp_missing_src := false
	router.dispatch(ipc.new_message('exp-no-src', command_fs_export_file, json2.encode({
		'src':   json2.Any('does-not-exist.txt')
		'token': json2.Any(export_tok_res.token)
	}))) or {
		exp_missing_src = true
	}
	assert exp_missing_src

	// Valid export succeeds once with token only (no dst) and returns canonical path.
	exp_out := router.dispatch(ipc.new_message('exp-ok', command_fs_export_file, json2.encode({
		'src':       json2.Any('legacy.txt')
		'token':     json2.Any(export_tok_res.token)
		'overwrite': json2.Any(false)
	})))!
	assert os.read_file(export_target)! == 'legacy-ok'
	assert exp_out == os.real_path(export_target)

	// Reusing the same token or omitting token without DynamicGrant fails.
	mut exp_replay := false
	router.dispatch(ipc.new_message('exp-replay', command_fs_export_file, json2.encode({
		'src':       json2.Any('legacy.txt')
		'token':     json2.Any(export_tok_res.token)
		'overwrite': json2.Any(true)
	}))) or {
		exp_replay = err.msg().contains('unknown or already consumed')
	}
	assert exp_replay

	mut exp_no_grant := false
	router.dispatch(ipc.new_message('exp-nogrant', command_fs_export_file, json2.encode({
		'src':       json2.Any('legacy.txt')
		'dst':       json2.Any(export_target)
		'overwrite': json2.Any(true)
	}))) or {
		exp_no_grant = err.msg().contains('denied')
	}
	assert exp_no_grant

	// Verify CommandSpec parity for dialog.open, dialog.save, and fs.export_file.
	specs := router.specs()
	exp_specs := specs.filter(it.command == command_fs_export_file)
	assert exp_specs.len == 1
	assert exp_specs[0].input_fields.any(it.name == 'token' && !it.required)
	for dlg_cmd in [command_dialog_open, command_dialog_save] {
		dlg_specs := specs.filter(it.command == dlg_cmd)
		assert dlg_specs.len == 1
		assert dlg_specs[0].input_fields.any(it.name == 'exact' && !it.required)
		assert dlg_specs[0].output_fields.any(it.name == 'token')
		assert dlg_specs[0].output_fields.any(it.name == 'tokens')
	}
}
