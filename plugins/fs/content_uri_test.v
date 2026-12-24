module fs

import os
import vulpi.capabilities

struct MemoryContentProvider {
mut:
	files map[string][]u8
	dirs  map[string][]string
}

fn (mut p MemoryContentProvider) read_bytes(uri string) ![]u8 {
	if data := p.files[uri] {
		return data.clone()
	}
	return error('not found: ${uri}')
}

fn (mut p MemoryContentProvider) write_bytes(uri string, data []u8) ! {
	p.files[uri] = data.clone()
}

fn (mut p MemoryContentProvider) stat(uri string) !FileStat {
	if data := p.files[uri] {
		return FileStat{
			size:        i64(data.len)
			is_file:     true
			modified_at: 1700000000
			mode:        0o600
		}
	}
	if _ := p.dirs[uri] {
		return FileStat{
			is_dir:      true
			modified_at: 1700000000
			mode:        0o700
		}
	}
	return error('not found: ${uri}')
}

fn (mut p MemoryContentProvider) list(uri string) ![]string {
	if entries := p.dirs[uri] {
		return entries.clone()
	}
	return error('not a directory: ${uri}')
}

fn (mut p MemoryContentProvider) exists(uri string) bool {
	return uri in p.files || uri in p.dirs
}

fn (mut p MemoryContentProvider) remove(uri string) ! {
	if uri in p.files {
		p.files.delete(uri)
		return
	}
	return error('not found: ${uri}')
}

fn test_content_uri_read_write_through_grant_registry() ! {
	mut prov := &MemoryContentProvider{
		files: {
			'content://com.android.externalstorage.documents/document/primary%3ADocs%2Fhello.txt': 'initial'.bytes()
		}
		dirs:  {
			'content://com.android.externalstorage.documents/tree/primary%3ADocs': [
				'hello.txt',
				'notes.md',
			]
		}
	}
	set_content_uri_test_handler(prov)
	defer { set_content_uri_test_handler(none) }

	doc_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocs%2Fhello.txt'
	tree_uri := 'content://com.android.externalstorage.documents/tree/primary%3ADocs'
	ungranted_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocs%2Fsecret.txt'

	tmp := os.join_path(os.temp_dir(), 'vulpi_content_uri_fs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }

	mut grants := capabilities.new_grant_registry()
	mut mr := new_multi_root_fs(RootConfig{
		app_dir: tmp
	})
	mr.attach_grants(grants)

	// Ungranted content:// URI must fail closed.
	mut denied := false
	mr.resolve_access('', ungranted_uri, .read, 'main') or { denied = true }
	assert denied

	// Grant read_write to picked document URI and verify read/write/stat/exists/remove.
	_ := grants.grant_dialog_paths([doc_uri], .read_write, 'main', false)!
	r_fs, r_rel := mr.resolve_access('', doc_uri, .read, 'main')!
	assert r_fs.is_content_uri()
	assert r_fs.read(r_rel)! == 'initial'
	assert r_fs.exists(r_rel)
	st := r_fs.stat(r_rel)!
	assert st.is_file
	assert st.size == 7

	w_fs, w_rel := mr.resolve_access('', doc_uri, .write, 'main')!
	w_fs.write_bytes_atomic(w_rel, 'updated-via-grant'.bytes(), 0o600)!
	assert r_fs.read(r_rel)! == 'updated-via-grant'

	// Grant read-only SAF tree URI: listing works, writing denied.
	_ := grants.grant_dialog_paths([tree_uri], .read, 'main', false)!
	t_fs, t_rel := mr.resolve_access('', tree_uri, .read, 'main')!
	assert t_fs.list(t_rel)! == ['hello.txt', 'notes.md']
	mut tree_write_denied := false
	mr.resolve_access('', tree_uri, .write, 'main') or { tree_write_denied = true }
	assert tree_write_denied

	// Export from app root to granted content:// destination.
	app_fs := mr.fs_for('app')!
	app_fs.write('src.txt', 'exported-body')!
	dest_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocs%2Fexport.txt'
	_ := grants.grant_dialog_paths([dest_uri], .read_write, 'main', false)!
	exported := mr.export_file('app', 'src.txt', dest_uri, ExportOptions{ overwrite: true },
		'main')!
	assert exported == dest_uri
	assert prov.files[dest_uri].bytestr() == 'exported-body'
}

fn test_file_uri_security_scoped_read_write_through_grant() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_file_uri_fs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }

	picked := os.join_path(tmp, 'picked note.txt')
	tmp_norm := tmp.replace('\\', '/')
	file_url := if tmp_norm.starts_with('/') {
		'file://${tmp_norm}/picked%20note.txt'
	} else {
		'file:///${tmp_norm}/picked%20note.txt'
	}

	mut grants := capabilities.new_grant_registry()
	mut mr := new_multi_root_fs(RootConfig{
		app_dir: tmp
	})
	mr.attach_grants(grants)

	_ := grants.grant_dialog_paths([file_url], .read_write, 'main', false)!
	w_fs, w_rel := mr.resolve_access('', file_url, .write, 'main')!
	w_fs.write(w_rel, 'ios-security-scoped-ok')!

	r_fs, r_rel := mr.resolve_access('', picked, .read, 'main')!
	assert r_fs.read(r_rel)! == 'ios-security-scoped-ok'
}
