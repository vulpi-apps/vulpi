module adapters

import encoding.base64
import json2
import os
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.hosts
import vulpi.plugins.log

struct MobileDialogMockHost {
	UnboundDesktopHost
mut:
	open_paths []string
	save_path  string
}

fn (mut h MobileDialogMockHost) dialog_open(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	return hosts.DesktopDialogPayload{
		path:  if h.open_paths.len > 0 { h.open_paths[0] } else { '' }
		paths: h.open_paths.clone()
	}
}

fn (mut h MobileDialogMockHost) dialog_save(_inp hosts.DesktopDialogInput) !hosts.DesktopDialogPayload {
	return hosts.DesktopDialogPayload{
		path:  h.save_path
		paths: [h.save_path]
	}
}

struct AdapterMemoryContentProvider {
mut:
	files map[string][]u8
}

fn (mut p AdapterMemoryContentProvider) read_bytes(uri string) ![]u8 {
	if data := p.files[uri] {
		return data.clone()
	}
	return error('not found: ${uri}')
}

fn (mut p AdapterMemoryContentProvider) write_bytes(uri string, data []u8) ! {
	p.files[uri] = data.clone()
}

fn (mut p AdapterMemoryContentProvider) stat(uri string) !fs.FileStat {
	if data := p.files[uri] {
		return fs.FileStat{
			size:    i64(data.len)
			is_file: true
			mode:    0o600
		}
	}
	return error('not found: ${uri}')
}

fn (mut p AdapterMemoryContentProvider) list(uri string) ![]string {
	return error('not a directory: ${uri}')
}

fn (mut p AdapterMemoryContentProvider) exists(uri string) bool {
	return uri in p.files
}

fn (mut p AdapterMemoryContentProvider) remove(uri string) ! {
	p.files.delete(uri)
}

fn test_mobile_dialog_content_and_file_uri_grants_ipc() ! {
	base := os.join_path(os.temp_dir(), 'vulpi_mobile_dlg_ipc_${os.getpid()}')
	sandbox_dir := os.join_path(base, 'sandbox')
	picked_dir := os.join_path(base, 'picked')
	os.rmdir_all(base) or {}
	os.mkdir_all(sandbox_dir)!
	os.mkdir_all(picked_dir)!
	defer { os.rmdir_all(base) or {} }

	open_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocs%2Finput.txt'
	save_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocs%2Foutput.txt'
	exact_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocs%2Fexact.txt'
	picked_norm := picked_dir.replace('\\', '/')
	file_url := if picked_norm.starts_with('/') {
		'file://${picked_norm}/ios%20note.txt'
	} else {
		'file:///${picked_norm}/ios%20note.txt'
	}

	mut prov := &AdapterMemoryContentProvider{
		files: {
			open_uri: 'from-android-saf'.bytes()
		}
	}
	fs.set_content_uri_test_handler(prov)
	defer { fs.set_content_uri_test_handler(none) }

	scoped := fs.new_scoped_fs(sandbox_dir)!
	mut logger := log.new_logger(.info)
	mut perms := capabilities.new_permission_set()
	for cmd in [command_dialog_open, command_dialog_save, command_fs_read, command_fs_write,
		command_fs_read_bytes, command_fs_write_bytes, command_fs_stat] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
		})
	}
	ads := new_adapters_with_options(
		fs_root: scoped
		logger:  logger
		perms:   perms
		window:  'main'
	)
	mut gr := capabilities.new_grant_registry()
	ads.set_grants(mut gr)
	mut host := &MobileDialogMockHost{
		open_paths: [open_uri]
		save_path:  save_uri
	}
	ads.set_desktop_host(host)

	mut router := ipc.new_router()
	ads.register_with_specs(mut router)!

	// 1. dialog.open returning an Android SAF content:// URI grants read access.
	open_raw := router.dispatch(ipc.new_message('o1', command_dialog_open, '{"grant":true}'))!
	open_res := json2.decode[DesktopDialogPayload](open_raw)!
	assert open_res.path == open_uri
	assert open_res.granted_ids.len == 1
	read_text := router.dispatch(ipc.new_message('r1', command_fs_read, json2.encode({
		'path': json2.Any(open_uri)
	})))!
	assert read_text == 'from-android-saf'

	// Read-only open grant denies write.
	mut ro_denied := false
	router.dispatch(ipc.new_message('w-denied', command_fs_write, json2.encode({
		'path':    json2.Any(open_uri)
		'content': json2.Any('nope')
	}))) or { ro_denied = true }
	assert ro_denied

	// 2. dialog.save returning a content:// URI grants read_write access.
	save_raw := router.dispatch(ipc.new_message('s1', command_dialog_save, '{"grant":true}'))!
	save_res := json2.decode[DesktopDialogPayload](save_raw)!
	assert save_res.path == save_uri
	assert save_res.granted_ids.len == 1
	_ = router.dispatch(ipc.new_message('w1', command_fs_write, json2.encode({
		'path':    json2.Any(save_uri)
		'content': json2.Any('written-to-saf')
	})))!
	assert router.dispatch(ipc.new_message('r2', command_fs_read, json2.encode({
		'path': json2.Any(save_uri)
	})))! == 'written-to-saf'

	// Binary read/write via content:// grant.
	_ = router.dispatch(ipc.new_message('wb1', command_fs_write_bytes, json2.encode({
		'path':     json2.Any(save_uri)
		'data_b64': json2.Any(base64.encode('bin-saf'.bytes()))
	})))!
	rb_raw := router.dispatch(ipc.new_message('rb1', command_fs_read_bytes, json2.encode({
		'path': json2.Any(save_uri)
	})))!
	rb := json2.decode[BinaryReadPayload](rb_raw)!
	assert base64.decode(rb.data_b64).bytestr() == 'bin-saf'

	// 3. dialog.save(exact: true) with content:// URI issues one-time write token.
	host.save_path = exact_uri
	ex_raw := router.dispatch(ipc.new_message('s2', command_dialog_save, '{"exact":true}'))!
	ex_res := json2.decode[DesktopDialogPayload](ex_raw)!
	assert ex_res.token.len == 32
	_ = router.dispatch(ipc.new_message('w2', command_fs_write, json2.encode({
		'token':   json2.Any(ex_res.token)
		'content': json2.Any('exact-saf-write')
	})))!
	assert prov.files[exact_uri].bytestr() == 'exact-saf-write'

	// Replay of exact token fails.
	mut replay_denied := false
	router.dispatch(ipc.new_message('w2-replay', command_fs_write, json2.encode({
		'token':   json2.Any(ex_res.token)
		'content': json2.Any('second')
	}))) or { replay_denied = true }
	assert replay_denied

	// 4. dialog.save returning an iOS file:// security-scoped URL allows write + read.
	host.save_path = file_url
	ios_raw := router.dispatch(ipc.new_message('s3', command_dialog_save, '{"grant":true}'))!
	ios_res := json2.decode[DesktopDialogPayload](ios_raw)!
	assert ios_res.path == file_url
	_ = router.dispatch(ipc.new_message('w3', command_fs_write, json2.encode({
		'path':    json2.Any(file_url)
		'content': json2.Any('ios-scoped-doc')
	})))!
	assert router.dispatch(ipc.new_message('r3', command_fs_read, json2.encode({
		'path': json2.Any(file_url)
	})))! == 'ios-scoped-doc'
	assert os.read_file(os.join_path(picked_dir, 'ios note.txt'))! == 'ios-scoped-doc'
}
