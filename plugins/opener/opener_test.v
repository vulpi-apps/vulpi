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
		'https://user:pass@example.com/',
		'http://token@example.com/path',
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
