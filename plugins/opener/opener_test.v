module opener

import os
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
