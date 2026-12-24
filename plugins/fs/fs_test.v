module fs

import net.unix
import os
import time
import vulpi.capabilities

$if !windows {
	fn C.mkfifo(path &char, mode u32) i32
}

// make_test_root returns a unique temporary root and ensures it is empty.
fn make_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_plugins_fs_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	return root
}

// test_write_read_and_list covers the scoped happy path in /tmp.
fn test_write_read_and_list() {
	root := make_test_root('happy')
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!
	scoped.write('sub/hello.txt', 'hello')!
	assert scoped.read('sub/hello.txt')! == 'hello'
	assert scoped.read('./sub//hello.txt')! == 'hello'
	assert scoped.exists('sub/hello.txt')
	assert !scoped.exists('missing.txt')
	assert scoped.list('')! == ['sub']
	assert scoped.list('sub')! == ['hello.txt']
}

// test_denies_traversal covers `..` and absolute-path denial.
fn test_denies_traversal() {
	root := make_test_root('deny')
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!
	for path in ['../escape.txt', 'sub/../../escape.txt', '..', '/etc/passwd', 'C:/escape.txt',
		'a\x00b.txt'] {
		scoped.write(path, 'x') or { continue }
		assert false, 'expected traversal to be denied: ${path}'
	}
	for path in ['../secret', '/etc/passwd', 'a\x00b'] {
		scoped.read(path) or { continue }
		assert false, 'expected traversal read to be denied: ${path}'
	}
	scoped.list('..') or { return }
	assert false, 'expected traversal list to be denied'
}

// test_clean_relative_and_resolve covers the pure cleaning logic.
fn test_clean_relative_and_resolve() {
	assert clean_relative('a/./b//c.txt')! == 'a/b/c.txt'
	assert clean_relative('')! == ''
	assert clean_relative('a\\b.txt')! == 'a/b.txt'
	clean_relative('../x') or {
		assert err.msg().contains('traversal')
		scoped := new_scoped_fs('/tmp/root')!
		assert scoped.resolve('a.txt')! == '/tmp/root/a.txt'
		assert scoped.resolve('')! == '/tmp/root'
		return
	}
	assert false, 'expected traversal to be denied'
}

// test_symlink_escape_denied covers descriptor-relative containment: a
// symlink inside the root pointing outside must be rejected for read,
// write, list, stat, copy, and remove, the outside file must stay
// unchanged, and normal in-root symlinks must work.
fn test_symlink_escape_denied() {
	$if !windows {
		root := make_test_root('symlink')
		outside := os.join_path(os.temp_dir(), 'vulpi_plugins_fs_outside_${os.getpid()}')
		os.rmdir_all(outside) or {}
		defer { os.rmdir_all(root) or {} }
		defer { os.rmdir_all(outside) or {} }
		os.mkdir_all(outside)!
		os.write_file(os.join_path(outside, 'secret.txt'), 'outside')!
		scoped := new_scoped_fs(root)!
		scoped.write('real.txt', 'inside')!
		assert scoped.read('real.txt')! == 'inside'
		os.symlink(outside, os.join_path(root, 'link'))!
		os.symlink(os.join_path(outside, 'secret.txt'), os.join_path(root, 'filelink.txt'))!
		for escaped in ['link/secret.txt', 'filelink.txt'] {
			scoped.read(escaped) or { continue }
			assert false, 'expected symlink read to be denied: ${escaped}'
		}
		for escaped in ['link/secret.txt', 'link/new.txt', 'filelink.txt'] {
			scoped.write(escaped, 'pwned') or { continue }
			assert false, 'expected symlink write to be denied: ${escaped}'
		}
		for escaped in ['link/secret.txt', 'filelink.txt', 'link'] {
			scoped.stat(escaped) or { continue }
			assert false, 'expected symlink stat to be denied: ${escaped}'
		}
		scoped.remove('filelink.txt') or {
			scoped.list('link') or {
				assert os.read_file(os.join_path(outside, 'secret.txt'))! == 'outside'
				assert !os.exists(os.join_path(outside, 'new.txt'))
				assert !scoped.exists('link/secret.txt')
				scoped.write('after.txt', 'still works')!
				assert scoped.read('after.txt')! == 'still works'
				os.symlink(os.join_path(root, 'real.txt'), os.join_path(root, 'inner.txt'))!
				assert scoped.read('inner.txt')! == 'inside'
				// Relative symlink inside a subdir pointing to ../real.txt works too.
				scoped.mkdir('sub')!
				os.symlink('../real.txt', os.join_path(root, 'sub/rel.txt'))!
				assert scoped.read('sub/rel.txt')! == 'inside'
				// Relative symlink escaping root via ../.. is denied.
				os.symlink('../../outside.txt', os.join_path(root, 'sub/badrel.txt'))!
				mut bad_rel_denied := false
				scoped.read('sub/badrel.txt') or { bad_rel_denied = true }
				assert bad_rel_denied
				return
			}
			assert false, 'expected symlink list to be denied'
		}
		assert false, 'expected symlink remove to be denied'
	}
}

// test_stat_mkdir_copy_remove_and_binary covers extended fs operations.
fn test_stat_mkdir_copy_remove_and_binary() {
	root := make_test_root('extended')
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!
	scoped.mkdir('assets/bin')!
	dir_st := scoped.stat('assets/bin')!
	assert dir_st.is_dir
	assert !dir_st.is_file

	raw := [u8(0), 1, 2, 127, 128, 255]
	scoped.write_bytes('assets/bin/blob.dat', raw)!
	got := scoped.read_bytes('assets/bin/blob.dat')!
	assert got == raw

	file_st := scoped.stat('assets/bin/blob.dat')!
	assert file_st.is_file
	assert !file_st.is_dir
	assert file_st.size == 6

	scoped.copy('assets/bin/blob.dat', 'assets/copy.dat')!
	assert scoped.read_bytes('assets/copy.dat')! == raw

	scoped.remove('assets/copy.dat')!
	assert !scoped.exists('assets/copy.dat')
	scoped.remove('assets/bin/blob.dat')!
	scoped.remove('assets/bin')!
	assert !scoped.exists('assets/bin')
}

// test_new_scoped_fs_denies_empty_root covers empty-root denial.
fn test_new_scoped_fs_denies_empty_root() {
	new_scoped_fs('  ') or {
		assert err.msg().contains('root')
		return
	}
	assert false, 'expected empty root to be denied'
}

// test_atomic_move_tree_canonical_and_export covers Track B hardened fs operations.
fn test_atomic_move_tree_canonical_and_export() {
	root := make_test_root('trackb')
	export_dir := make_test_root('export')
	defer { os.rmdir_all(root) or {} }
	defer { os.rmdir_all(export_dir) or {} }

	scoped := new_scoped_fs(root)!
	scoped.write_bytes_atomic('cfg/secret.json', '{"k":"v"}'.bytes(), 0o600)!
	assert scoped.read('cfg/secret.json')! == '{"k":"v"}'

	$if !windows {
		st := scoped.stat('cfg/secret.json')!
		assert st.mode == 0o600
	}

	assert !(scoped.has_link_below('cfg/secret.json')!)
	$if !windows {
		os.symlink(os.join_path(root, 'cfg/secret.json'), os.join_path(root, 'cfg/alias.json'))!
		assert scoped.has_link_below('cfg/alias.json')!
		scoped.remove('cfg/alias.json')!
	}

	// Move file into another subdir
	scoped.move('cfg/secret.json', 'archive/secret.json')!
	assert !scoped.exists('cfg/secret.json')
	assert scoped.read('archive/secret.json')! == '{"k":"v"}'

	// Canonical path stays inside real_path(root)
	canon := scoped.canonical_path('archive/secret.json')!
	assert canon.starts_with(os.real_path(root))
	assert canon.ends_with('/archive/secret.json') || canon.ends_with('\\archive\\secret.json')

	// Tree with depth and max_entries
	scoped.write('archive/nested/deep.txt', '1234')!
	shallow := scoped.tree('', TreeOptions{ depth: 1, max_entries: 100 })!
	assert shallow.any(it.path == 'archive' && it.is_dir)
	assert !shallow.any(it.path == 'archive/secret.json')

	deep := scoped.tree('', TreeOptions{ depth: 4, max_entries: 100 })!
	assert deep.any(it.path == 'archive/nested/deep.txt' && !it.is_dir && it.size == 4
		&& it.modified_ms > 0)

	capped := scoped.tree('', TreeOptions{ depth: 4, max_entries: 2 })!
	assert capped.len == 2

	// Export file respects overwrite=false and overwrite=true
	dst_file := os.join_path(export_dir, 'out.json')
	exported := scoped.export_file('archive/secret.json', dst_file, ExportOptions{})!
	assert os.read_file(exported)! == '{"k":"v"}'
	mut second_denied := false
	scoped.export_file('archive/secret.json', dst_file, ExportOptions{ overwrite: false }) or {
		second_denied = true
	}
	assert second_denied
	scoped.export_file('archive/nested/deep.txt', dst_file, ExportOptions{ overwrite: true })!
	assert os.read_file(dst_file)! == '1234'
}

// test_multi_root_and_dynamic_grants verifies named roots and GrantRegistry checks.
fn test_multi_root_and_dynamic_grants() {
	base := make_test_root('multiroot')
	granted_dir := make_test_root('granted')
	defer { os.rmdir_all(base) or {} }
	defer { os.rmdir_all(granted_dir) or {} }
	os.mkdir_all(granted_dir)!

	cfg := RootConfig{
		app_id:         'demo'
		app_dir:        os.join_path(base, 'app')
		app_data_dir:   os.join_path(base, 'appdata')
		app_config_dir: os.join_path(base, 'appconfig')
		app_cache_dir:  os.join_path(base, 'appcache')
		app_log_dir:    os.join_path(base, 'applog')
		cache_dir:      os.join_path(base, 'cache')
		config_dir:     os.join_path(base, 'config')
		data_dir:       os.join_path(base, 'data')
		resource_dir:   os.join_path(base, 'resource')
		home_dir:       os.join_path(base, 'home')
		temp_dir:       os.join_path(base, 'temp')
	}
	mut grants := capabilities.new_grant_registry()
	mut mr := new_multi_root_fs(cfg)
	mr.attach_grants(grants)

	app_data := mr.fs_for('AppData')!
	app_data.write('note.txt', 'hello-root')!
	mr.copy_between('AppData', 'note.txt', 'AppCache', 'cached.txt', 'wv-1')!
	assert mr.fs_for('AppCache')!.read('cached.txt')! == 'hello-root'
	mr.move_between('AppCache', 'cached.txt', 'Temp', 'moved.txt', 'wv-1')!
	assert mr.fs_for('Temp')!.read('moved.txt')! == 'hello-root'
	assert mr.temp_folders().len >= 1

	// Absolute path without grant must fail closed
	ext_file := os.join_path(granted_dir, 'ext.txt')
	os.write_file(ext_file, 'secret')!
	mut denied := false
	mr.resolve_access('', ext_file, .read, 'wv-1') or { denied = true }
	assert denied

	// Grant dir access for wv-1 -> succeeds for wv-1 on child files, denied for wv-2
	_ = grants.grant(capabilities.GrantRequest{
		path:       granted_dir
		mode:       .dir
		webview_id: 'wv-1'
	})!
	ext_fs, ext_rel := mr.resolve_access('', ext_file, .read, 'wv-1')!
	assert ext_fs.read(ext_rel)! == 'secret'

	mut wrong_wv := false
	mr.resolve_access('', ext_file, .read, 'wv-2') or { wrong_wv = true }
	assert wrong_wv
}

// test_cross_platform_stat_lstat_unicode_and_atomic_overwrite verifies stat,
// lstat, stat_path, lstat_path, Unicode paths, and atomic overwrite on Linux,
// macOS, and Windows.
fn test_cross_platform_stat_lstat_unicode_and_atomic_overwrite() {
	root := make_test_root('stat-lstat-unicode')
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!

	// 1. Unicode file + atomic write + atomic overwrite
	uni_rel := 'docs/café-日本語.txt'
	scoped.write_bytes_atomic(uni_rel, 'first-v1'.bytes(), 0o600)!
	assert scoped.read(uni_rel)! == 'first-v1'
	scoped.write_bytes_atomic(uni_rel, 'second-version-longer'.bytes(), 0o600)!
	assert scoped.read(uni_rel)! == 'second-version-longer'

	// 2. ScopedFs.stat and ScopedFs.lstat on regular file and directory
	st_file := scoped.stat(uni_rel)!
	assert st_file.is_file
	assert !st_file.is_dir
	assert !st_file.is_link
	assert st_file.size == i64('second-version-longer'.len)
	assert st_file.modified_at > 0

	lst_file := scoped.lstat(uni_rel)!
	assert lst_file.is_file
	assert !lst_file.is_link
	assert lst_file.size == st_file.size

	st_dir := scoped.stat('docs')!
	assert st_dir.is_dir
	assert !st_dir.is_file
	assert !st_dir.is_link

	// 3. Standalone stat_path / lstat_path on Unicode path
	abs_uni := os.join_path(root, 'docs', 'café-日本語.txt')
	sp := stat_path(abs_uni)!
	assert sp.is_file
	assert !sp.is_dir
	assert sp.size == i64('second-version-longer'.len)
	assert sp.modified_at > 0

	lsp := lstat_path(abs_uni)!
	assert lsp.is_file
	assert !lsp.is_link

	// 4. Missing path errors cleanly (never returns Unsupported OS)
	mut miss_err := ''
	lstat_path(os.join_path(root, 'nope.txt')) or { miss_err = err.msg() }
	assert miss_err != ''
	assert !miss_err.to_lower().contains('unsupported')

	// 5. Symlink detection via lstat vs stat on POSIX
	$if !windows {
		link_abs := os.join_path(root, 'docs', 'link.txt')
		os.symlink(abs_uni, link_abs)!
		lst_link := scoped.lstat('docs/link.txt')!
		assert lst_link.is_link
		assert !lst_link.is_file
		assert !lst_link.is_dir

		st_link := scoped.stat('docs/link.txt')!
		assert st_link.is_link
		assert st_link.is_file
		assert st_link.size == i64('second-version-longer'.len)

		lsp_link := lstat_path(link_abs)!
		assert lsp_link.is_link
		assert !lsp_link.is_file

		sp_link := stat_path(link_abs)!
		assert sp_link.is_link
		assert sp_link.is_file
	}
}

fn test_multi_root_fs_policy_enforcement() ! {
	base := make_test_root('fs_policy')
	app_data := os.join_path(base, 'app_data')
	app_cache := os.join_path(base, 'app_cache')
	app_config := os.join_path(base, 'app_config')
	os.mkdir_all(app_data)!
	os.mkdir_all(app_cache)!
	os.mkdir_all(app_config)!
	defer {
		os.rmdir_all(base) or {}
	}

	os.write_file(os.join_path(app_data, 'seed.txt'), 'seed')!

	// Enforced empty FsPolicy denies ungranted named-root writes, permits reads.
	mut reg := capabilities.new_grant_registry()
	mut mr_default := new_multi_root_fs(RootConfig{
		app_id:            'vulpi_test'
		app_dir:           app_data
		app_data_dir:      app_data
		app_cache_dir:     app_cache
		app_config_dir:    app_config
		enforce_fs_policy: true
	})
	mr_default.attach_grants(reg)

	mut ungranted_write_denied := false
	mr_default.copy_between('AppData', 'seed.txt', 'AppCache', 'out.txt', 'wv-1') or {
		ungranted_write_denied = true
	}
	assert ungranted_write_denied

	// Granting the destination path allows the named-root write.
	_ = reg.grant(capabilities.GrantRequest{
		path:       os.join_path(app_cache, 'out.txt')
		mode:       .write
		webview_id: 'wv-1'
	})!
	mr_default.copy_between('AppData', 'seed.txt', 'AppCache', 'out.txt', 'wv-1')!
	assert mr_default.fs_for('AppCache')!.read('out.txt')! == 'seed'

	// Explicit writable_roots + read_only_roots enforcement.
	mr_default.attach_policy(capabilities.FsPolicy{
		writable_roots:  ['AppCache']
		read_only_roots: ['AppConfig']
	})
	mr_default.resolve_access('AppCache', 'direct.txt', .write, 'wv-1')!

	mut ro_denied := false
	mr_default.resolve_access('AppConfig', 'locked.txt', .write, 'wv-1') or {
		ro_denied = true
	}
	assert ro_denied
}

// test_fifo_socket_device_rejected_with_typed_error verifies #245: reading or
// copying a FIFO, Unix socket, device, or directory fails immediately with
// NonRegularFileError instead of hanging an IPC worker.
fn test_fifo_socket_device_rejected_with_typed_error() ! {
	root := make_test_root('nonreg')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!
	scoped.mkdir('sub')!

	// Directory returns NonRegularFileError.
	mut dir_typed := false
	scoped.read_bytes('sub') or {
		if err is NonRegularFileError {
			dir_typed = err.file_type == 'directory'
		}
	}
	assert dir_typed

	$if !windows {
		// 1. Named pipe (FIFO) with no writer must fail immediately, never hang.
		fifo_path := os.join_path(root, 'pipe.fifo')
		assert C.mkfifo(&char(fifo_path.str), 0o600) == 0

		mut fifo_read_typed := false
		scoped.read_bytes('pipe.fifo') or {
			if err is NonRegularFileError {
				fifo_read_typed = err.file_type == 'fifo'
			}
		}
		assert fifo_read_typed

		mut fifo_copy_typed := false
		scoped.copy('pipe.fifo', 'out.bin') or {
			if err is NonRegularFileError {
				fifo_copy_typed = err.file_type == 'fifo'
			}
		}
		assert fifo_copy_typed

		// 2. Unix domain socket must fail immediately with NonRegularFileError.
		sock_path := os.join_path(root, 'test.sock')
		mut listener := unix.listen_stream(sock_path)!
		defer { listener.close() or {} }
		mut sock_typed := false
		scoped.read_bytes('test.sock') or {
			if err is NonRegularFileError {
				sock_typed = err.file_type == 'socket'
			}
		}
		assert sock_typed

		// 3. Character device (/dev/null) must fail immediately with NonRegularFileError.
		if os.exists('/dev/null') {
			dev_fs := new_scoped_fs('/dev')!
			mut dev_typed := false
			dev_fs.read_bytes('null') or {
				if err is NonRegularFileError {
					dev_typed = err.file_type == 'char_device'
				}
			}
			assert dev_typed
		}
	}
}

// test_stat_and_tree_subsecond_modified_ms verifies #245: FileStat.modified_ms
// and FileTreeNode.modified_ms preserve millisecond precision so two writes
// within the same second are distinguishable.
fn test_stat_and_tree_subsecond_modified_ms() ! {
	root := make_test_root('mtime_ms')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!

	scoped.write('a.txt', 'v1')!
	st1 := scoped.stat('a.txt')!
	assert st1.modified_at > 0
	assert st1.modified_ms >= st1.modified_at * 1000
	assert st1.modified_ms < (st1.modified_at + 1) * 1000

	time.sleep(25 * time.millisecond)
	scoped.write('a.txt', 'v2')!
	st2 := scoped.stat('a.txt')!
	assert st2.modified_ms > st1.modified_ms, 'expected st2.modified_ms (${st2.modified_ms}) > st1.modified_ms (${st1.modified_ms})'

	nodes := scoped.tree('', TreeOptions{ depth: 2, max_entries: 16 })!
	mut found := false
	for n in nodes {
		if n.path == 'a.txt' {
			found = true
			assert n.modified_ms == st2.modified_ms
		}
	}
	assert found
}
