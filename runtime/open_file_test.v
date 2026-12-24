module runtime

import os
import vulpi.webview

fn test_open_file_delivery_mints_scoped_read_grants_and_notifies_host() ! {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_rt_openfile_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }

	sample := os.join_path(tmp_dir, 'readme.md')
	os.write_file(sample, '# hello\n')!

	mut backend := new_webview_backend(WebviewBackendConfig{
		app_id: 'dev.vulpi.test.openfile'
	})!

	mut received := []OpenFilePayload{}
	mut received_ref := &received
	backend.on_open_file(fn [mut received_ref] (p OpenFilePayload) {
		received_ref << p
	})
	defer { backend.clear_open_file_handlers() }

	payload := backend.process_startup_open_files(['--flag', sample], webview.OpenFileFilter{
		extensions: ['md']
	})!
	assert payload.source == 'startup'
	assert payload.paths.len == 1
	assert payload.grant_ids.len == 1
	assert received.len == 1
	assert received[0].paths == payload.paths

	// Scoped read grant was minted; write access is NOT granted.
	assert backend.grants.check(sample, .read, '')
	assert !backend.grants.check(sample, .write, '')
	assert !backend.grants.check(os.join_path(tmp_dir, 'other.md'), .read, '')

	// Traversal paths are rejected without minting any grant.
	if _ := backend.deliver_open_files(['/tmp/../etc/passwd'], 'os_event') {
		assert false, 'traversal path must be rejected'
	}
}
