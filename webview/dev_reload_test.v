module webview

import os
import sync.stdatomic
import time

fn dev_reload_test_root(name string) string {
	root := os.join_path(os.vtmp_dir(), 'vulpi_dev_reload_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'js')) or { panic(err) }
	os.mkdir_all(os.join_path(root, 'tests')) or { panic(err) }
	os.write_file(os.join_path(root, 'index.html'), '<p>one</p>') or { panic(err) }
	os.write_file(os.join_path(root, 'js', 'app.js'), 'let a = 1') or { panic(err) }
	os.write_file(os.join_path(root, 'tests', 'app_test.js'), 'test') or { panic(err) }
	return root
}

fn dev_reload_test_body(mut reg ProtocolRegistry, path string) string {
	resp := reg.resolve_uri('vulpi://app/${path}') or { return 'error: ${err.msg()}' }
	if resp.file_path != '' {
		return os.read_file(resp.file_path) or { '' }
	}
	return resp.body.bytestr()
}

fn test_dev_reload_files_are_relative_sorted_and_skip_prefixes() {
	root := dev_reload_test_root('files')
	defer {
		os.rmdir_all(root) or {}
	}
	files := dev_reload_files(DevReloadOptions{
		root: root
		skip: ['tests/']
	})
	assert files == ['index.html', 'js/app.js']
}

fn test_serve_dir_from_disk_serves_the_current_file_contents() {
	root := dev_reload_test_root('serve')
	defer {
		os.rmdir_all(root) or {}
	}
	mut reg := new_protocol_registry()
	served := reg.serve_dir_from_disk(DevReloadOptions{
		root: root
		skip: ['tests/']
	})!
	assert served == ['index.html', 'js/app.js']
	assert dev_reload_test_body(mut reg, 'index.html') == '<p>one</p>'
	// The asset is read on every request, so an edit shows without
	// registering again.
	os.write_file(os.join_path(root, 'index.html'), '<p>two</p>')!
	assert dev_reload_test_body(mut reg, 'index.html') == '<p>two</p>'
	assert dev_reload_test_body(mut reg, 'tests/app_test.js') != 'test'
}

fn test_serve_dir_from_disk_refuses_a_missing_root() {
	mut reg := new_protocol_registry()
	reg.serve_dir_from_disk(DevReloadOptions{
		root: os.join_path(os.vtmp_dir(), 'vulpi_dev_reload_missing_${os.getpid()}')
	}) or {
		assert err.msg().contains('is not a directory')
		return
	}
	assert false, 'a missing root must be refused'
}

fn test_dev_reload_fingerprint_changes_on_a_same_size_edit() {
	root := dev_reload_test_root('fingerprint')
	defer {
		os.rmdir_all(root) or {}
	}
	opts := DevReloadOptions{
		root: root
	}
	before := dev_reload_fingerprint(opts)
	assert dev_reload_fingerprint(opts) == before
	os.write_file(os.join_path(root, 'js', 'app.js'), 'let a = 2')!
	assert dev_reload_fingerprint(opts) != before
}

fn test_watch_dir_from_disk_reports_changes_and_serves_new_files() {
	root := dev_reload_test_root('watch')
	defer {
		os.rmdir_all(root) or {}
	}
	opts := DevReloadOptions{
		root:     root
		interval: 10 * time.millisecond
	}
	mut reg := new_protocol_registry()
	reg.serve_dir_from_disk(opts)!
	changes := stdatomic.new_atomic(0)
	mut watcher := reg.watch_dir_from_disk(opts, fn [changes] () {
		changes.add(1)
	})!
	os.write_file(os.join_path(root, 'extra.css'), 'p {}')!
	deadline := time.now().add(2 * time.second)
	for changes.load() == 0 && time.now() < deadline {
		time.sleep(5 * time.millisecond)
	}
	watcher.stop()
	assert changes.load() >= 1
	// The file added after start-up is registered before the callback runs.
	assert dev_reload_test_body(mut reg, 'extra.css') == 'p {}'
	// Nothing is reported after stop.
	seen := changes.load()
	os.write_file(os.join_path(root, 'index.html'), '<p>late</p>')!
	time.sleep(50 * time.millisecond)
	assert changes.load() == seen
}
