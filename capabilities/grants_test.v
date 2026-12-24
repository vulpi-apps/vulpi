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

fn test_exact_picked_target_token_issue_mismatch_and_replay() ! {
	mut reg := new_grant_registry()
	exact_path := '/tmp/exports/report-final.pdf'
	tok := reg.grant_exact_picked_target_at(exact_path, .write, 'main', 2000, 1000)!
	assert tok.token.len == 32
	assert tok.raw_path == exact_path

	// Directory-prefix mode is rejected for exact picked target tokens.
	mut dir_rejected := false
	reg.grant_exact_picked_target('/tmp/exports', .dir_read_write, 'main', 0) or {
		dir_rejected = true
	}
	assert dir_rejected

	// Equivalent normalized path ('/tmp/exports/./report-final.pdf') or different path fails exact match.
	mut norm_mismatch := false
	reg.consume_picked_target_token_at(tok.token, '/tmp/exports/./report-final.pdf', 1100) or {
		norm_mismatch = err.msg().contains('mismatch')
	}
	assert norm_mismatch

	mut other_mismatch := false
	reg.consume_picked_target_token_at(tok.token, '/tmp/exports/other.pdf', 1100) or {
		other_mismatch = err.msg().contains('mismatch')
	}
	assert other_mismatch

	// Exact string succeeds once.
	consumed := reg.consume_picked_target_token_at(tok.token, exact_path, 1200)!
	assert consumed.raw_path == exact_path
	assert consumed.mode == .write

	// Replay is rejected after consumption.
	mut replay_denied := false
	reg.consume_picked_target_token_at(tok.token, exact_path, 1201) or {
		replay_denied = err.msg().contains('unknown or already consumed')
	}
	assert replay_denied

	// Scoped token enforces webview_id, mode, and expiry.
	tok2 := reg.grant_exact_picked_target_at('/tmp/out.txt', .read, 'editor', 1500, 1000)!
	mut wrong_wv := false
	reg.consume_picked_target_token_scoped(tok2.token, '/tmp/out.txt', .read, 'other',
		1100) or {
		wrong_wv = err.msg().contains('webview mismatch')
	}
	assert wrong_wv

	mut wrong_mode := false
	reg.consume_picked_target_token_scoped(tok2.token, '/tmp/out.txt', .write, 'editor',
		1100) or {
		wrong_mode = err.msg().contains('mode denied')
	}
	assert wrong_mode

	mut expired := false
	reg.consume_picked_target_token_scoped(tok2.token, '/tmp/out.txt', .read, 'editor',
		1500) or {
		expired = err.msg().contains('expired')
	}
	assert expired

	// revoke_webview clears remaining picked target tokens for that webview.
	tok3 := reg.grant_exact_picked_target_at('/tmp/rev.txt', .write, 'wv-rev', 0, 1000)!
	_ = reg.revoke_webview('wv-rev')
	mut revoked_err := false
	reg.consume_picked_target_token_at(tok3.token, '/tmp/rev.txt', 1001) or {
		revoked_err = true
	}
	assert revoked_err

	// consume_picked_target_token_by_id_at resolves raw_path when expected_raw_path is omitted,
	// rejects mismatched expected_raw_path without consuming, and consumes once on valid access.
	tok4 := reg.grant_exact_picked_target_at('/tmp/by-id.txt', .write, 'main', 2000, 1000)!
	mut id_mismatch := false
	reg.consume_picked_target_token_by_id_at(tok4.token, '/tmp/other.txt', .write, 'main',
		1100) or {
		id_mismatch = err.msg().contains('mismatch')
	}
	assert id_mismatch
	resolved := reg.consume_picked_target_token_by_id_at(tok4.token, '', .write, 'main',
		1150)!
	assert resolved.raw_path == '/tmp/by-id.txt'
	mut id_replay := false
	reg.consume_picked_target_token_by_id_at(tok4.token, '', .write, 'main', 1151) or {
		id_replay = err.msg().contains('unknown or already consumed')
	}
	assert id_replay
}

fn test_content_uri_and_file_uri_grants() ! {
	doc_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocuments%2Fnote.txt'
	tree_uri := 'content://com.android.externalstorage.documents/tree/primary%3ADocuments'
	child_uri := 'content://com.android.externalstorage.documents/tree/primary%3ADocuments/document/primary%3ADocuments%2Fsub.txt'
	other_tree_uri := 'content://com.android.externalstorage.documents/tree/primary%3ADownloads/document/primary%3ADownloads%2Fsecret.txt'

	assert is_content_uri(doc_uri)
	assert !is_content_uri('/tmp/foo.txt')
	assert clean_grant_path(doc_uri)! == doc_uri

	// Reject malformed content:// URIs and traversal.
	for bad in ['content://', 'content:///no-authority', 'content://auth/a/../b',
		'content://auth/a/%2e%2e/b', 'content://auth/has space', 'content://auth/a\x00b'] {
		mut rejected := false
		clean_grant_path(bad) or { rejected = true }
		assert rejected, 'expected bad content URI to be rejected: ${bad}'
	}

	mut reg := new_grant_registry()
	issued := reg.grant_dialog_paths([doc_uri], .read_write, 'main', true)!
	assert issued.len == 1
	assert issued[0].path == doc_uri
	assert reg.check(doc_uri, .read, 'main')
	assert reg.check(doc_uri, .write, 'main')
	assert !reg.check(doc_uri, .read, 'other-wv')
	assert !reg.check(other_tree_uri, .read, 'main')

	// SAF tree grant via dialog read-only must grant dir_read (never write).
	tree_ro := reg.grant_dialog_paths([tree_uri], .read, 'main', false)!
	assert tree_ro.len == 1
	assert tree_ro[0].mode == 'dir_read'
	assert reg.check(child_uri, .read, 'main')
	assert !reg.check(child_uri, .write, 'main')
	assert !reg.check(other_tree_uri, .read, 'main')
	assert !reg.check('/tmp/etc/passwd', .read, 'main')

	// Security-scoped file:// URLs normalize and match both file:// and POSIX path.
	assert is_file_uri('file:///tmp/my%20doc.txt')
	assert file_uri_to_path('file:///tmp/my%20doc.txt')! == '/tmp/my doc.txt'
	assert file_uri_to_path('file://localhost/tmp/doc.txt')! == '/tmp/doc.txt'

	mut remote_rejected := false
	file_uri_to_path('file://evil.example/etc/passwd') or { remote_rejected = true }
	assert remote_rejected

	mut trav_rejected := false
	file_uri_to_path('file:///tmp/%2e%2e/etc/passwd') or { trav_rejected = true }
	assert trav_rejected

	_ := reg.grant_dialog_paths(['file:///tmp/scoped%20file.txt'], .read_write, 'main', false)!
	assert reg.check('file:///tmp/scoped%20file.txt', .read, 'main')
	assert reg.check('/tmp/scoped file.txt', .write, 'main')

	// Persistent save/load preserves content:// grants verbatim.
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_content_grants_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }
	store_file := os.join_path(tmp_dir, 'grants.json')
	reg.save_persistent(store_file)!
	mut reg2 := new_grant_registry()
	loaded := reg2.load_persistent(store_file)!
	assert loaded == 1
	assert reg2.check(doc_uri, .write, 'main')
}

// test_native_picker_and_drop_preserve_spaces_and_literal_percent2e verifies #232:
// real OS paths with trailing spaces or literal `%2e%2e%2f` sequences are accepted
// from native pickers/drops while page-supplied traversal remains strictly denied.
fn test_native_picker_and_drop_preserve_spaces_and_literal_percent2e() ! {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_grants_232_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }

	mut reg := new_grant_registry()

	// 1. Literal `%2e%2e%2f` filename granted via native dialog and drop.
	pct_file := os.join_path(tmp_dir, 'report%2e%2e%2fv1.txt')
	os.write_file(pct_file, 'literal-percent')!
	issued_pct := reg.grant_dialog_paths([pct_file], .read, 'main', true)!
	assert issued_pct.len == 1
	assert issued_pct[0].native_path
	assert reg.check(pct_file, .read, 'main')
	assert !reg.check(os.join_path(tmp_dir, '../v1.txt'), .read, 'main')

	// 2. Filename with trailing space (POSIX; Windows strips trailing spaces on NTFS).
	$if !windows {
		space_file := os.join_path(tmp_dir, 'notes ')
		os.write_file(space_file, 'trailing-space')!
		issued_space := reg.grant_dropped_paths([space_file], 'main', true)!
		assert issued_space.len == 1
		assert issued_space[0].path.ends_with('notes ')
		assert reg.check(space_file, .read, 'main')
		// Must not match the different filename without the trailing space.
		assert !reg.check(os.join_path(tmp_dir, 'notes'), .read, 'main')

		// Persistence preserves native_path flag and trailing spaces / literal %2e.
		store_file := os.join_path(tmp_dir, 'native_grants.json')
		reg.save_persistent(store_file)!
		mut reg2 := new_grant_registry()
		loaded := reg2.load_persistent(store_file)!
		assert loaded == 2
		assert reg2.check(pct_file, .read, 'main')
		assert reg2.check(space_file, .read, 'main')
		assert !reg2.check(os.join_path(tmp_dir, 'notes'), .read, 'main')
		assert reg2.revoke(space_file)
		assert !reg2.check(space_file, .read, 'main')
	}

	// 3. Page-supplied percent-encoded and literal traversal remain strictly rejected.
	mut page_pct_rejected := false
	reg.grant(GrantRequest{
		path:       '${tmp_dir}/%2e%2e/secret.txt'
		mode:       .read
		webview_id: 'main'
	}) or { page_pct_rejected = true }
	assert page_pct_rejected

	// Even when a directory is natively granted, traversal inside it is rejected.
	_ := reg.grant_dialog_paths([tmp_dir], .read, 'main', false)!
	assert !reg.check('${tmp_dir}/%2e%2e/secret.txt', .read, 'main')
	assert !reg.check('${tmp_dir}/../secret.txt', .read, 'main')
}
