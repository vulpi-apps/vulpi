module capabilities

import os

// test_grant_registry_modes_expiry_and_webview_scoping verifies GrantRegistry lifecycle.
fn test_grant_registry_modes_expiry_and_webview_scoping() {
	mut reg := new_grant_registry()
	g_read := reg.grant_at(GrantRequest{
		path:       '/tmp/app/song.mp3'
		mode:       .read
		webview_id: 'player'
		expires_at: 2000
	}, 1000)!
	assert g_read.id != ''
	assert reg.check_at('/tmp/app/song.mp3', .read, 'player', 1500)
	assert !reg.check_at('/tmp/app/song.mp3', .write, 'player', 1500)
	assert !reg.check_at('/tmp/app/song.mp3', .read, 'other', 1500)
	assert !reg.check_at('/tmp/app/song.mp3', .read, '', 1500)
	// Expired grant fails closed.
	assert !reg.check_at('/tmp/app/song.mp3', .read, 'player', 2000)

	// Directory grant covers descendants and blocks traversal.
	_ := reg.grant_at(GrantRequest{
		path: '/tmp/media'
		mode: .dir
	}, 1000)!
	assert reg.check_at('/tmp/media/sub/clip.mp4', .read, 'any', 1500)
	assert reg.check_at('/tmp/media/sub/clip.mp4', .write, 'any', 1500)
	assert !reg.check_at('/tmp/media/../secret.txt', .read, 'any', 1500)

	// Revocation by id and by webview.
	assert reg.revoke(g_read.id)
	assert !reg.check_at('/tmp/app/song.mp3', .read, 'player', 1500)
	_ := reg.grant_at(GrantRequest{ path: '/tmp/w1.txt', mode: .read, webview_id: 'wv1' },
		1000)!
	assert reg.revoke_webview('wv1') == 1
	assert !reg.check_at('/tmp/w1.txt', .read, 'wv1', 1500)
}

// test_grant_registry_persistence_and_windows_paths verifies save/load and Windows paths.
fn test_grant_registry_persistence_and_windows_paths() {
	$if windows {
		assert clean_grant_path('C:\\Users\\Alice\\movie.mkv')! == 'C:/Users/Alice/movie.mkv'
	} $else {
		assert clean_grant_path('/tmp/sub\\dir')! == '/tmp/sub\\dir'
	}
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_grants_test_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }

	store_path := os.join_path(tmp_dir, 'grants.json')
	mut reg := new_grant_registry()
	_ := reg.grant(GrantRequest{
		path:       '/tmp/persist.txt'
		mode:       .read_write
		persistent: true
	})!
	_ := reg.grant(GrantRequest{
		path:       '/tmp/temp.txt'
		mode:       .read
		persistent: false
	})!
	reg.save_persistent(store_path)!

	mut reg2 := new_grant_registry()
	loaded := reg2.load_persistent(store_path)!
	assert loaded == 1
	assert reg2.check('/tmp/persist.txt', .write, '')
	assert !reg2.check('/tmp/temp.txt', .read, '')
}

// test_dropped_and_readonly_dialog_dirs_never_escalate_to_write verifies H-5 remediation.
fn test_dropped_and_readonly_dialog_dirs_never_escalate_to_write() {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_grants_h5_${os.getpid()}')
	drop_dir := os.join_path(tmp_dir, 'dropped')
	dialog_ro_dir := os.join_path(tmp_dir, 'dialog_ro')
	dialog_rw_dir := os.join_path(tmp_dir, 'dialog_rw')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(drop_dir)!
	os.mkdir_all(dialog_ro_dir)!
	os.mkdir_all(dialog_rw_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }

	mut reg := new_grant_registry()

	// Dropped directory grants read-only dir access (.dir_read), never write/read_write.
	dropped := reg.grant_dropped_paths([drop_dir], 'wv-1', false)!
	assert dropped.len == 1
	assert dropped[0].mode == 'dir_read'
	assert reg.check(os.join_path(drop_dir, 'note.txt'), .read, 'wv-1')
	assert !reg.check(os.join_path(drop_dir, 'note.txt'), .write, 'wv-1')
	assert !reg.check(os.join_path(drop_dir, 'note.txt'), .read_write, 'wv-1')

	// Read-only dialog directory grants .dir_read, never write/read_write.
	ro := reg.grant_dialog_paths([dialog_ro_dir], .read, 'wv-1', false)!
	assert ro.len == 1
	assert ro[0].mode == 'dir_read'
	assert reg.check(os.join_path(dialog_ro_dir, 'file.md'), .read, 'wv-1')
	assert !reg.check(os.join_path(dialog_ro_dir, 'file.md'), .write, 'wv-1')
	assert !reg.check(os.join_path(dialog_ro_dir, 'file.md'), .read_write, 'wv-1')

	// Explicit read_write dialog directory grants .dir_read_write.
	rw := reg.grant_dialog_paths([dialog_rw_dir], .read_write, 'wv-1', false)!
	assert rw.len == 1
	assert rw[0].mode == 'dir_read_write'
	assert reg.check(os.join_path(dialog_rw_dir, 'out.txt'), .read, 'wv-1')
	assert reg.check(os.join_path(dialog_rw_dir, 'out.txt'), .write, 'wv-1')
}

// test_grant_backslash_is_literal_on_posix verifies BUG-3: on POSIX, a backslash
// in a granted directory path is a literal filename character, not a `/`, so
// granting `${tmp}/sub\dir` never authorizes `${tmp}/sub/dir/secret.txt`.
fn test_grant_backslash_is_literal_on_posix() {
	$if !windows {
		tmp_dir := os.join_path(os.temp_dir(), 'vulpi_grants_bug3_${os.getpid()}')
		sub_dir := os.join_path(tmp_dir, 'sub', 'dir')
		os.rmdir_all(tmp_dir) or {}
		os.mkdir_all(sub_dir)!
		defer { os.rmdir_all(tmp_dir) or {} }

		mut reg := new_grant_registry()
		_ := reg.grant(GrantRequest{
			path: '${tmp_dir}/sub\\dir'
			mode: .dir_read
		})!
		assert !reg.check('${sub_dir}/secret.txt', .read, '')
		assert reg.check('${tmp_dir}/sub\\dir/ok.txt', .read, '')
	}
}
