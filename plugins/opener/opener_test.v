module opener

import os
import time
import vulpi.capabilities
import vulpi.plugins.fs

@[heap]
struct RecordedCall {
mut:
	action    OpenerAction
	target    string
	open_with string
}

// test_validate_external_url verifies scheme allowlisting and hygiene.
fn test_validate_external_url() {
	assert validate_external_url('https://example.com/path?a=1')! == 'https://example.com/path?a=1'
	assert validate_external_url('https://example.com/path?email=a@b.com')! == 'https://example.com/path?email=a@b.com'
	assert validate_external_url('http://localhost:8080/cb')! == 'http://localhost:8080/cb'
	assert validate_external_url('mailto:support@example.com')! == 'mailto:support@example.com'

	for bad in [
		'',
		'file:///etc/passwd',
		'javascript:alert(1)',
		'smb://evil.local/share',
		'ftp://example.com/file',
		'https://example.com/\n',
		'https://' + 'user:pass@example.com/',
		'http://' + 'token@example.com/path',
		'https://user@example.com#frag',
		'mailto://user@example.com',
	] {
		mut denied := false
		validate_external_url(bad) or { denied = true }
		assert denied, 'expected URL denial for "${bad}"'
	}
}

// test_opener_dispatch_and_path_scoping verifies open_url, open_path, and reveal_in_dir.
fn test_opener_dispatch_and_path_scoping() {
	base := os.join_path(os.temp_dir(), 'vulpi_opener_${os.getpid()}')
	outside := os.join_path(os.temp_dir(), 'vulpi_opener_outside_${os.getpid()}')
	os.rmdir_all(base) or {}
	os.rmdir_all(outside) or {}
	defer { os.rmdir_all(base) or {} }
	defer { os.rmdir_all(outside) or {} }

	app_data := os.join_path(base, 'appdata')
	os.mkdir_all(app_data)!
	os.mkdir_all(outside)!
	os.write_file(os.join_path(app_data, 'report.pdf'), 'pdf')!
	ext_file := os.join_path(outside, 'secret.txt')
	os.write_file(ext_file, 'secret')!

	mut recorded := &RecordedCall{}
	mut grants := capabilities.new_grant_registry()
	mut cfg := OpenerConfig{
		root_config: fs.RootConfig{
			app_id:       'demo'
			app_dir:      os.join_path(base, 'app')
			app_data_dir: app_data
		}
		grants:      grants
		dispatch:    fn [mut recorded] (action OpenerAction, target string, open_with string) ! {
			recorded.action = action
			recorded.target = target
			recorded.open_with = open_with
		}
	}
	op := new_opener(cfg)

	op.open_url('https://vulpi.dev/docs', '')!
	assert recorded.action == .open_url
	assert recorded.target == 'https://vulpi.dev/docs'

	resolved_doc := op.open_path('AppData', 'report.pdf', '', 'wv-1')!
	assert recorded.action == .open_path
	assert resolved_doc == os.real_path(os.join_path(app_data, 'report.pdf'))

	// Outside absolute path without grant must fail closed
	mut denied := false
	op.reveal_in_dir('', ext_file, 'wv-1') or { denied = true }
	assert denied

	// Once granted, reveal_in_dir resolves canonical path and dispatches
	_ = grants.grant(capabilities.GrantRequest{
		path:       ext_file
		mode:       .read
		webview_id: 'wv-1'
	})!
	revealed := op.reveal_in_dir('', ext_file, 'wv-1')!
	assert recorded.action == .reveal_in_dir
	assert revealed == os.real_path(ext_file)
}

// test_opener_open_with_allowlist_and_windows_exec_denylist verifies C-1 remediation.
fn test_opener_open_with_allowlist_and_windows_exec_denylist() {
	base := os.join_path(os.temp_dir(), 'vulpi_opener_c1_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	app_data := os.join_path(base, 'appdata')
	os.mkdir_all(app_data)!
	os.write_file(os.join_path(app_data, 'report.pdf'), 'pdf')!

	mut recorded := &RecordedCall{}
	mut cfg := OpenerConfig{
		root_config: fs.RootConfig{
			app_id:       'demo'
			app_dir:      os.join_path(base, 'app')
			app_data_dir: app_data
		}
		dispatch:    fn [mut recorded] (action OpenerAction, target string, open_with string) ! {
			recorded.action = action
			recorded.target = target
			recorded.open_with = open_with
		}
	}
	op := new_opener(cfg)

	// Default empty allowed_open_with fails closed for arbitrary executables.
	for bad_app in ['/bin/sh', 'powershell.exe', 'cmd.exe', '/usr/bin/python3'] {
		mut url_denied := false
		op.open_url('https://vulpi.dev/docs', bad_app) or { url_denied = true }
		assert url_denied, 'expected open_url denial for open_with="${bad_app}"'

		mut path_denied := false
		op.open_path('AppData', 'report.pdf', bad_app, 'wv-1') or { path_denied = true }
		assert path_denied, 'expected open_path denial for open_with="${bad_app}"'
	}

	// Explicit host allowlist permits only approved viewers.
	cfg.allowed_open_with = ['evince', 'Preview']
	op_allow := new_opener(cfg)
	op_allow.open_path('AppData', 'report.pdf', 'evince', 'wv-1')!
	assert recorded.open_with == 'evince'
	mut unapproved_denied := false
	op_allow.open_path('AppData', 'report.pdf', '/bin/sh', 'wv-1') or { unapproved_denied = true }
	assert unapproved_denied

	// Windows executable/script extensions must be rejected by validate_windows_open_path.
	for bad_file in [
		'C:\\Temp\\payload.exe',
		'C:\\Temp\\run.bat',
		'C:\\Temp\\run.CMD',
		'C:\\Temp\\run.com',
		'C:\\Temp\\script.ps1',
		'C:\\Temp\\script.vbs',
		'C:\\Temp\\script.js',
		'C:\\Temp\\installer.msi',
		'C:\\Temp\\app.hta',
		'C:\\Temp\\saver.scr',
		'C:\\Temp\\shortcut.lnk',
		'C:\\Temp\\legacy.pif',
		'C:\\Temp\\panel.cpl',
		'C:\\Temp\\trailing.bat . ',
	] {
		mut win_denied := false
		validate_windows_open_path(bad_file) or { win_denied = true }
		assert win_denied, 'expected Windows executable denial for "${bad_file}"'
	}
	validate_windows_open_path('C:\\Users\\Alice\\report.pdf')!
	validate_windows_open_path('C:\\Users\\Alice\\notes.txt')!
}

fn test_file_uri_encoding_and_gdbus_reveal_args() {
	uri := file_uri_for_path('/tmp/My Reports, #1 (100%).pdf')
	assert uri == 'file:///tmp/My%20Reports%2C%20%231%20%28100%25%29.pdf'
	assert !uri.contains(',')
	assert !uri.contains('#')
	assert !uri.contains(' ')

	args := build_reveal_gdbus_args('/tmp/dir, with spaces/file#2.txt')
	assert args[0] == 'call'
	assert '--session' in args
	assert '--timeout' in args
	assert 'org.freedesktop.FileManager1.ShowItems' in args
	assert args[args.len - 2] == '["file:///tmp/dir%2C%20with%20spaces/file%232.txt"]'
	assert args[args.len - 1] == '""'

	$if !windows {
		backslash_uri := file_uri_for_path('/tmp/foo\\bar.txt')
		assert backslash_uri == 'file:///tmp/foo%5Cbar.txt'
	}
}

fn test_opener_policy_url_and_path_restrictions() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_opener_policy_${os.getpid()}')
	os.mkdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	app_data := os.join_path(tmp, 'app_data')
	allowed_sub := os.join_path(app_data, 'exports')
	blocked_sub := os.join_path(app_data, 'secrets')
	cache_dir := os.join_path(tmp, 'cache')
	os.mkdir_all(allowed_sub)!
	os.mkdir_all(blocked_sub)!
	os.mkdir_all(cache_dir)!
	os.write_file(os.join_path(allowed_sub, 'ok.txt'), 'ok')!
	os.write_file(os.join_path(blocked_sub, 'secret.txt'), 'no')!
	os.write_file(os.join_path(cache_dir, 'cached.txt'), 'no')!

	mut recorded := &RecordedCall{}
	op := new_opener(OpenerConfig{
		root_config: fs.RootConfig{
			app_id:        'vulpi_test'
			app_dir:       app_data
			app_data_dir:  app_data
			app_cache_dir: cache_dir
			temp_dir:      tmp
		}
		policy:      capabilities.OpenerPolicy{
			allowed_roots:       ['AppData']
			allowed_paths:       [allowed_sub]
			allowed_url_schemes: ['https']
			allowed_url_hosts:   ['docs.example.com', '*.trusted.dev']
		}
		dispatch:    fn [mut recorded] (action OpenerAction, target string, open_with string) ! {
			recorded.action = action
			recorded.target = target
			recorded.open_with = open_with
		}
	})

	op.open_url('https://docs.example.com/guide', '')!
	assert recorded.target == 'https://docs.example.com/guide'
	op.open_url('https://sub.trusted.dev/path', '')!
	assert recorded.target == 'https://sub.trusted.dev/path'

	mut scheme_denied := false
	op.open_url('http://docs.example.com/guide', '') or { scheme_denied = true }
	assert scheme_denied

	mut host_denied := false
	op.open_url('https://evil.example.org/', '') or { host_denied = true }
	assert host_denied

	opened := op.open_path('AppData', 'exports/ok.txt', '', 'wv-1')!
	assert opened.ends_with(os.join_path('exports', 'ok.txt'))

	mut root_denied := false
	op.open_path('AppCache', 'cached.txt', '', 'wv-1') or { root_denied = true }
	assert root_denied

	mut path_denied := false
	op.open_path('AppData', 'secrets/secret.txt', '', 'wv-1') or { path_denied = true }
	assert path_denied

	// Symlinked allowed_paths entry (e.g. macOS /tmp -> /private/tmp) must match
	// canonicalized targets inside the real directory.
	$if !windows {
		alias_sub := os.join_path(tmp, 'exports_alias')
		os.symlink(allowed_sub, alias_sub)!
		op_sym := new_opener(OpenerConfig{
			root_config: fs.RootConfig{
				app_id:       'vulpi_test'
				app_dir:      app_data
				app_data_dir: app_data
				temp_dir:     tmp
			}
			policy:      capabilities.OpenerPolicy{
				allowed_roots: ['AppData']
				allowed_paths: [alias_sub]
			}
			dispatch:    fn (_action OpenerAction, _target string, _open_with string) ! {}
		})
		assert op_sym.open_path('AppData', 'exports/ok.txt', '', 'wv-1')!.ends_with('exports/ok.txt')
	}
}

fn test_spawn_detached_no_shell_does_not_block() ! {
	$if !windows {
		if sleep_bin := os.find_abs_path_of_executable('sleep') {
			sw := time.new_stopwatch()
			spawn_detached_no_shell(sleep_bin, ['2'])!
			elapsed_ms := sw.elapsed().milliseconds()
			assert elapsed_ms < 500
		}
	}
}

$if !windows {
	#include <signal.h>

	fn C.pipe(fds &i32) i32
	fn C.signal(sig i32, handler voidptr) voidptr
}

// test_desk3_tel_exact_paths_public_policy_and_host_env verifies DESK-3:
// `tel:` scheme, `exact_paths` without prefix descent, undeclared absolute
// paths under policy, public `_with_policy` helpers, and AppImage host env restoration.
fn test_desk3_tel_exact_paths_public_policy_and_host_env() ! {
	assert validate_external_url('tel:+1-555-010-9988')! == 'tel:+1-555-010-9988'
	assert validate_external_url('tel:00441234567890')! == 'tel:00441234567890'
	for bad_tel in ['tel:', 'tel://+15551234', 'tel:abc', 'tel:+1;rm -rf /', 'tel:123$(id)'] {
		mut denied := false
		validate_external_url(bad_tel) or { denied = true }
		assert denied, 'expected tel denial for "${bad_tel}"'
	}

	tmp := os.join_path(os.temp_dir(), 'vulpi_opener_desk3_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }
	own_dir := os.join_path(tmp, 'own_data')
	child_file := os.join_path(own_dir, 'secret.txt')
	os.mkdir_all(own_dir)!
	os.write_file(child_file, 'secret')!

	mut recorded := &RecordedCall{}
	cfg := OpenerConfig{
		root_config: fs.RootConfig{
			app_id:       'demo'
			app_dir:      tmp
			app_data_dir: tmp
		}
		exact_paths: [own_dir]
		policy:      capabilities.OpenerPolicy{
			allowed_url_schemes: ['https', 'tel']
			allowed_url_hosts:   ['docs.example.com']
		}
		dispatch:    fn [mut recorded] (action OpenerAction, target string, open_with string) ! {
			recorded.action = action
			recorded.target = target
			recorded.open_with = open_with
		}
	}

	open_url_with_policy('tel:+15550109988', '', cfg)!
	assert recorded.action == .open_url
	assert recorded.target == 'tel:+15550109988'

	// Undeclared absolute path matching `exact_paths` succeeds without GrantRegistry.
	opened_dir := open_path_with_policy('', own_dir, '', 'wv-1', cfg)!
	assert opened_dir == os.real_path(own_dir)
	revealed_dir := reveal_in_dir_with_policy('', own_dir, 'wv-1', cfg)!
	assert revealed_dir == os.real_path(own_dir)

	// Child file beneath `exact_paths` directory must be denied (no prefix descent).
	mut child_denied := false
	open_path_with_policy('', child_file, '', 'wv-1', cfg) or { child_denied = true }
	assert child_denied

	// AppImage host env restoration via LaunchOptions.
	restored := build_child_env_map({
		'APPDIR':                       '/tmp/.mount_DemoXYZ'
		'LD_LIBRARY_PATH':              '/tmp/.mount_DemoXYZ/usr/lib:/custom/lib'
		'VULPI_HOST_LD_LIBRARY_PATH':   '/usr/lib/host'
		'PATH':                         '/tmp/.mount_DemoXYZ/usr/bin:/usr/bin'
		'VULPI_HOST_PATH':              '/usr/local/bin:/usr/bin'
		'XDG_DATA_DIRS':                '/tmp/.mount_DemoXYZ/usr/share:/usr/share'
		'VULPI_HOST_XDG_DATA_DIRS':     ''
		'VULPI_HOST_XDG_DATA_DIRS_SET': '0'
	}, LaunchOptions{
		env:              {
			'VULPI_CUSTOM_ARG': '1'
		}
		restore_host_env: true
	})
	assert restored['LD_LIBRARY_PATH'] == '/usr/lib/host'
	assert restored['PATH'] == '/usr/local/bin:/usr/bin'
	assert 'XDG_DATA_DIRS' !in restored
	assert restored['VULPI_CUSTOM_ARG'] == '1'
}

// test_sec7_life4_cloexec_and_sig_dfl_on_posix verifies SEC-7, V-4, LIFE-4, and
// LaunchOptions cwd/env in child processes.
fn test_sec7_life4_cloexec_and_sig_dfl_on_posix() ! {
	$if !windows {
		sh := os.find_abs_path_of_executable('sh') or { return }
		tmp := os.join_path(os.temp_dir(), 'vulpi_opener_spawn_${os.getpid()}')
		os.rmdir_all(tmp) or {}
		defer { os.rmdir_all(tmp) or {} }
		os.mkdir_all(tmp)!

		// Open a non-CLOEXEC pipe FD in the parent process.
		mut fds := [2]i32{}
		assert C.pipe(&fds[0]) == 0
		leak_r := int(fds[0])
		leak_w := int(fds[1])
		defer {
			os.fd_close(leak_r)
			os.fd_close(leak_w)
		}

		// Verify child preserves stdio (0,1,2), does NOT inherit leak_r/leak_w, and honors cwd + env.
		out_file := os.join_path(tmp, 'child_check.txt')
		script := 'pwd > "${out_file}"; echo "ENV=\$VULPI_TEST_VAR" >> "${out_file}"; ' +
			'if (: <&0 >&1 >&2) 2>/dev/null; then echo "STDIO=1" >> "${out_file}"; else echo "STDIO=0" >> "${out_file}"; fi; ' +
			'if (: <&${leak_r}) 2>/dev/null; then echo "LEAK=1" >> "${out_file}"; else echo "LEAK=0" >> "${out_file}"; fi'
		code := run_command_with_options(sh, ['-c', script], LaunchOptions{
			cwd: tmp
			env: {
				'VULPI_TEST_VAR': 'ok_val'
			}
		})!
		assert code == 0
		report := os.read_file(out_file)!
		assert report.contains(os.real_path(tmp)) || report.contains(tmp)
		assert report.contains('ENV=ok_val')
		assert report.contains('STDIO=1')
		assert report.contains('LEAK=0')

		// Verify LIFE-4: SIGTERM/SIGINT reset to SIG_DFL even when parent ignores SIGTERM.
		prev_term := C.signal(i32(os.Signal.term), voidptr(1)) // SIG_IGN = (void*)1
		defer {
			C.signal(i32(os.Signal.term), prev_term)
		}
		sig_code := run_command_with_options(sh, ['-c', 'kill -TERM \$\$'], LaunchOptions{})!
		assert sig_code == 128 + int(os.Signal.term)
	}
}
