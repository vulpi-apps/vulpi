module fs

import os
import sync
import time

fn make_wave4_fs_root(name string) string {
	dir := os.join_path(os.temp_dir(), 'vulpi_fs_w4_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or {}
	return dir
}

fn test_fs_append_and_append_bytes() {
	root := make_wave4_fs_root('append')
	outside := make_wave4_fs_root('append_out')
	defer {
		os.rmdir_all(root) or {}
		os.rmdir_all(outside) or {}
	}

	scoped := new_scoped_fs(root)!
	scoped.append('logs/app.log', 'line1\n')!
	scoped.append('logs/app.log', 'line2\n')!
	scoped.append_bytes('logs/app.log', 'line3\n'.bytes())!
	assert scoped.read('logs/app.log')! == 'line1\nline2\nline3\n'

	// Symlink escape on append must be denied.
	$if !windows {
		secret := os.join_path(outside, 'secret.txt')
		os.write_file(secret, 'keep')!
		os.symlink(secret, os.join_path(root, 'escape.log'))!
		mut blocked := false
		scoped.append('escape.log', 'pwn') or { blocked = true }
		assert blocked
		assert os.read_file(secret)! == 'keep'
	}
}

fn test_fs_file_handles_read_write_seek_stat_truncate_and_window_cleanup() {
	root := make_wave4_fs_root('handles')
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!

	mut reg := new_handle_registry()
	reg.set_limits(2, 4)

	h_id := reg.open('win-a', scoped, 'data.bin', OpenOptions{
		read:     true
		write:    true
		create:   true
		truncate: true
	})!

	mut h := reg.get('win-a', h_id)!
	assert h.write('hello world'.bytes())! == 11
	h.sync()!

	st := h.stat()!
	assert st.is_file
	assert st.size == 11

	// Seek back to 6 and overwrite "world" -> "vulpi".
	assert h.seek(6, .start)! == 6
	assert h.write('vulpi'.bytes())! == 5
	assert h.seek(0, .start)! == 0
	assert h.read(32)!.bytestr() == 'hello vulpi'

	// Seek relative to end and truncate to 5 bytes ("hello").
	assert h.seek(-5, .end)! == 6
	h.truncate(5)!
	assert h.stat()!.size == 5
	assert h.seek(0, .start)! == 0
	assert h.read(32)!.bytestr() == 'hello'

	// Cross-window access must be denied.
	mut cross_denied := false
	reg.get('win-b', h_id) or { cross_denied = err.msg().contains('another window') }
	assert cross_denied

	// Enforce per-window handle limit (2).
	h2_id := reg.open('win-a', scoped, 'data.bin', OpenOptions{ read: true })!
	assert h2_id != h_id
	mut limit_hit := false
	reg.open('win-a', scoped, 'data.bin', OpenOptions{ read: true }) or {
		limit_hit = err.msg().contains('limit')
	}
	assert limit_hit
	assert reg.count_for_window('win-a') == 2

	// Closing window (reload / window close) closes all handles owned by win-a.
	assert reg.close_window('win-a') == 2
	assert reg.count_for_window('win-a') == 0
	assert !h.is_open()

	mut closed_err := false
	h.read(4) or { closed_err = err.msg().contains('closed') }
	assert closed_err
}

fn test_fs_line_streaming_lf_crlf_and_limit() {
	root := make_wave4_fs_root('lines')
	defer { os.rmdir_all(root) or {} }
	scoped := new_scoped_fs(root)!
	scoped.write('notes.txt', 'alpha\nbeta\r\ngamma\nlast-without-nl')!

	mut got := []string{}
	got_ptr := &got
	count := scoped.read_lines_stream('notes.txt', 1024, fn [got_ptr] (line string) !bool {
		unsafe {
			(*got_ptr) << line
		}
		return true
	})!
	assert count == 4
	assert got == ['alpha', 'beta', 'gamma', 'last-without-nl']

	// Early stop after 2 lines.
	mut partial := []string{}
	partial_ptr := &partial
	pcount := scoped.read_lines_stream('notes.txt', 1024, fn [partial_ptr] (line string) !bool {
		unsafe {
			(*partial_ptr) << line
		}
		return unsafe { (*partial_ptr).len < 2 }
	})!
	assert pcount == 2
	assert partial == ['alpha', 'beta']

	// Exceeding max_line_bytes returns an error.
	scoped.write('long.txt', 'x'.repeat(200))!
	mut too_long := false
	scoped.read_lines_stream('long.txt', 64, fn (_line string) !bool {
		return true
	}) or { too_long = err.msg().contains('max_line_bytes') }
	assert too_long
}

fn test_fs_watch_create_modify_rename_delete_and_symlink_containment() {
	root := make_wave4_fs_root('watch')
	outside := make_wave4_fs_root('watch_out')
	defer {
		os.rmdir_all(root) or {}
		os.rmdir_all(outside) or {}
	}
	scoped := new_scoped_fs(root)!

	// Place a symlink inside root pointing outside; watch MUST NOT emit outside paths.
	$if !windows {
		os.write_file(os.join_path(outside, 'ext.txt'), 'init')!
		os.symlink(outside, os.join_path(root, 'escape_dir'))!
	}

	mut mu := sync.new_mutex()
	mut events := []WatchEvent{}
	events_ptr := &events

	mut wm := new_watch_manager()
	wid := wm.watch('main', scoped, '', WatchOptions{
		recursive: true
		immediate: true
		delay_ms:  0
	}, fn [mut mu, events_ptr] (ev WatchEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*events_ptr) << ev
		}
	})!
	defer {
		wm.unwatch_all()
	}

	// Give native watcher a moment to arm on CI runners.
	time.sleep(80 * time.millisecond)

	// Trigger outside modification (must never appear in scoped watch events).
	os.write_file(os.join_path(outside, 'ext.txt'), 'changed-outside')!

	// Trigger create, modify, rename, delete inside scope.
	f1 := os.join_path(root, 'alpha.txt')
	f2 := os.join_path(root, 'beta.txt')
	os.write_file(f1, 'one')!
	time.sleep(60 * time.millisecond)
	os.write_file(f1, 'one-two')!
	time.sleep(60 * time.millisecond)
	os.mv(f1, f2)!
	time.sleep(60 * time.millisecond)
	os.rm(f2)!

	// Poll up to 2 seconds for all four event kinds.
	mut saw_create := false
	mut saw_modify := false
	mut saw_rename := false
	mut saw_delete := false
	for _ in 0 .. 40 {
		mu.lock()
		for ev in events {
			for p in ev.paths {
				assert !p.contains('ext.txt'), 'watch leaked outside symlink path: ${p}'
				assert !p.contains('..'), 'watch leaked traversal path: ${p}'
			}
			match ev.kind {
				.create { saw_create = true }
				.modify { saw_modify = true }
				.rename { saw_rename = true }
				.delete { saw_delete = true }
			}
		}
		mu.unlock()
		if saw_create && saw_modify && saw_rename && saw_delete {
			break
		}
		time.sleep(50 * time.millisecond)
	}
	assert saw_create, 'expected create watch event'
	assert saw_modify, 'expected modify watch event'
	assert saw_rename, 'expected rename watch event'
	assert saw_delete, 'expected delete watch event'

	// Unwatching window cleans up the watch.
	assert wm.unwatch_window('main') == 1
	assert wm.count_for_window('main') == 0
	_ = wid
}
