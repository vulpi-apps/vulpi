module adapters

import encoding.base64
import json2
import net
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.http
import vulpi.plugins.log
import vulpi.plugins.websocket as ws_plugin

fn make_wave4_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_w4_t2_ad_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or {}
	return root
}

fn grant_all_wave4(window string) capabilities.PermissionSet {
	mut perms := capabilities.new_permission_set()
	for spec in all_command_specs() {
		perms.grant(capabilities.Capability{
			window:  window
			command: spec.command
		})
	}
	return perms
}

fn test_wave4_track2_all_commands_deny_by_default() {
	root := make_wave4_test_root('deny')
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut router := ipc.new_router()
	ads.register(mut router)

	for spec in wave4_track2_command_specs() {
		mut denied := false
		router.dispatch(ipc.new_message('d', spec.command, '{}')) or {
			denied = err.msg().contains('capability denied')
		}
		assert denied, 'expected capability denied for ${spec.command}'
	}
}

struct MockSqlProvider {
mut:
	rows []string
}

fn (mut m MockSqlProvider) run_named_query_json(db_alias string, stmt_name string, _window string, _params_json string) !string {
	if db_alias != 'app' || stmt_name != 'list_items' {
		return error('sql: statement "${db_alias}:${stmt_name}" denied by manifest SQL policy')
	}
	return '{"columns":["label","big","raw"],"rows":[${m.rows.join(',')}]}'
}

fn (mut m MockSqlProvider) run_named_execute_json(db_alias string, stmt_name string, _window string, params_json string) !string {
	if db_alias != 'app' || stmt_name != 'insert_item' {
		return error('sql: statement "${db_alias}:${stmt_name}" denied by manifest SQL policy')
	}
	m.rows << params_json
	return '{"rows_affected":1,"last_insert_rowid":"${m.rows.len}"}'
}

fn (mut _m MockSqlProvider) list_allowed_statements_json(db_alias string, _window string) string {
	if db_alias != '' && db_alias != 'app' {
		return '[]'
	}
	return '[{"db":"app","name":"insert_item","kind":"execute"},{"db":"app","name":"list_items","kind":"query"}]'
}

fn (mut _m MockSqlProvider) applied_migrations_json(db_alias string, _window string) !string {
	if db_alias != 'app' {
		return error('sql: unknown db')
	}
	return '[{"version":1,"description":"create items","applied_at":1700000000}]'
}

fn (mut _m MockSqlProvider) close_all() {}

fn test_wave4_sql_adapters_typed_round_trip_and_manifest_policy() {
	root := make_wave4_test_root('sql')
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, grant_all_wave4('main'), 'main', '')
	defer { ads.close_resources() }
	ads.set_sql_provider(&MockSqlProvider{})

	mut router := ipc.new_router()
	ads.register(mut router)

	// Insert NULL label, exact 64-bit integer beyond JS MAX_SAFE_INTEGER, and binary blob with NUL.
	blob_b64 := base64.encode([u8(0x00), 0xaa, 0xbb, 0xff])
	exec_raw := router.dispatch(ipc.new_message('s1', command_sql_execute, '{"db":"app","statement":"insert_item","params":[{"type":"null"},{"type":"integer","value":"9223372036854775807"},{"type":"blob","value":"${blob_b64}"}]}'))!
	assert exec_raw.contains('"rows_affected":1')

	// Insert empty text (distinct from NULL).
	_ = router.dispatch(ipc.new_message('s2', command_sql_execute, '{"db":"app","statement":"insert_item","params":[{"type":"text","value":""},{"type":"integer","value":"-9223372036854775808"},{"type":"blob","value":""}]}'))!

	q_raw := router.dispatch(ipc.new_message('s3', command_sql_query, '{"db":"app","statement":"list_items","params":[]}'))!
	parsed := json2.decode[json2.Any](q_raw)!.as_map()
	rows := parsed['rows']!.as_array()
	assert rows.len == 2
	r0 := rows[0].as_array()
	assert r0[0].as_map()['type']!.str() == 'null'
	assert r0[1].as_map()['type']!.str() == 'integer'
	assert r0[1].as_map()['value']!.str() == '9223372036854775807'
	assert r0[2].as_map()['type']!.str() == 'blob'
	assert r0[2].as_map()['value']!.str() == blob_b64

	r1 := rows[1].as_array()
	assert r1[0].as_map()['type']!.str() == 'text'
	assert r1[0].as_map()['value']!.str() == ''
	assert r1[1].as_map()['value']!.str() == '-9223372036854775808'

	// Migrations and list_statements work.
	migs := router.dispatch(ipc.new_message('s4', command_sql_migrations, '{"db":"app"}'))!
	assert migs.contains('"version":1')
	listed := router.dispatch(ipc.new_message('s5', command_sql_list_statements, '{"db":"app"}'))!
	assert listed.contains('"insert_item"')
	assert listed.contains('"list_items"')

	// Raw SQL from page is denied.
	mut raw_denied := false
	router.dispatch(ipc.new_message('s6', command_sql_query, '{"db":"app","statement":"SELECT * FROM items"}')) or {
		raw_denied = true
	}
	assert raw_denied
}

fn test_wave4_fs_append_handles_lines_watch_and_window_cleanup() {
	root := make_wave4_test_root('fs')
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, grant_all_wave4('main'), 'main', '')
	defer { ads.close_resources() }

	mut ch_mu := sync.new_mutex()
	mut ch_frames := []string{}
	ch_ptr := &ch_frames
	ads.set_channel_emitter(fn [mut ch_mu, ch_ptr] (ch_id string, _kind ipc.ChannelEventKind, payload string) {
		ch_mu.lock()
		defer { ch_mu.unlock() }
		unsafe {
			(*ch_ptr) << '${ch_id}:${payload}'
		}
	})

	mut router := ipc.new_router()
	ads.register(mut router)

	// 1. Append
	_ = router.dispatch(ipc.new_message('f1', command_fs_append, '{"path":"log.txt","content":"lineA\\n"}'))!
	_ = router.dispatch(ipc.new_message('f2', command_fs_append, '{"path":"log.txt","content":"lineB\\n"}'))!

	// 2. Line streaming over channel
	lr := router.dispatch(ipc.new_message('f3', command_fs_read_lines, '{"path":"log.txt","channel_id":"ch-lines"}'))!
	assert lr.contains('"total_lines":2')
	ch_mu.lock()
	assert ch_frames.any(it.contains('ch-lines:') && it.contains('"lineA"'))
	assert ch_frames.any(it.contains('ch-lines:') && it.contains('"lineB"'))
	ch_mu.unlock()

	// 3. Open file handle -> write, seek, read, stat, truncate -> window cleanup closes handle
	open_res := json2.decode[json2.Any](router.dispatch(ipc.new_message('f4', command_fs_open,
		'{"path":"work.bin","read":true,"write":true,"create":true,"truncate":true}'))!)!.as_map()
	hid := open_res['handle_id']!.str()
	_ = router.dispatch(ipc.new_message('f5', command_fs_handle_write, '{"handle_id":"${hid}","text":"abcdef"}'))!
	seek_res := router.dispatch(ipc.new_message('f6', command_fs_handle_seek, '{"handle_id":"${hid}","offset":2,"whence":"start"}'))!
	assert seek_res.contains('"position":2')
	read_res := json2.decode[json2.Any](router.dispatch(ipc.new_message('f7', command_fs_handle_read,
		'{"handle_id":"${hid}","max_bytes":4}'))!)!.as_map()
	assert base64.decode_str(read_res['data_b64']!.str()) == 'cdef'
	_ = router.dispatch(ipc.new_message('f8', command_fs_handle_truncate, '{"handle_id":"${hid}","size":3}'))!
	stat_res := json2.decode[json2.Any](router.dispatch(ipc.new_message('f9', command_fs_handle_stat,
		'{"handle_id":"${hid}"}'))!)!.as_map()
	assert stat_res['size']!.int() == 3

	// 4. Watch & close_window_resources closes both watch and open handle!
	w_res := json2.decode[json2.Any](router.dispatch(ipc.new_message('f10', command_fs_watch,
		'{"path":"","immediate":true,"channel_id":"ch-watch"}'))!)!.as_map()
	assert w_res['watch_id']!.str() != ''
	ads.close_window_resources('main')

	mut closed_after_reload := false
	router.dispatch(ipc.new_message('f11', command_fs_handle_read, '{"handle_id":"${hid}","max_bytes":1}')) or {
		closed_after_reload = true
	}
	assert closed_after_reload
	assert ads.fs_watch_manager().count_for_window('main') == 0
}

fn test_wave4_json_store_cross_window_events_and_exit_flush() {
	root := make_wave4_test_root('jstore')
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// Grant store.* to 'main' and 'win-b', but NOT 'win-denied'.
	mut perms := grant_all_wave4('main')
	perms.grant(capabilities.Capability{
		window:  'win-b'
		command: command_store_get
	})
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	defer { ads.close_resources() }

	mut mu := sync.new_mutex()
	mut win_b_got := []string{}
	mut win_denied_got := []string{}
	b_ptr := &win_b_got
	d_ptr := &win_denied_got

	mut bus := ads.event_bus()
	bus.register_window_sink('win-b', fn [mut mu, b_ptr] (ev PageEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*b_ptr) << '${ev.event}:${ev.payload}'
		}
	})
	bus.register_window_sink('win-denied', fn [mut mu, d_ptr] (ev PageEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*d_ptr) << '${ev.event}:${ev.payload}'
		}
	})

	mut router := ipc.new_router()
	ads.register(mut router)

	// Load store with long debounce delay (5s) and nested defaults.
	_ = router.dispatch(ipc.new_message('j1', command_store_load, '{"name":"prefs","defaults":{"theme":"light","ui":{"zoom":1.0}},"auto_save":true,"auto_save_delay_ms":5000}'))!
	_ = router.dispatch(ipc.new_message('j2', command_store_set, '{"name":"prefs","key":"ui","value":{"zoom":1.5,"sidebar":true}}'))!

	got := json2.decode[json2.Any](router.dispatch(ipc.new_message('j3', command_store_get,
		'{"name":"prefs","key":"ui"}'))!)!.as_map()
	assert got['found']!.bool()
	assert got['value']!.as_map()['sidebar']!.bool()

	// Cross-window change event reached 'win-b' (holds capability), NOT 'win-denied'.
	mu.lock()
	assert win_b_got.len == 1
	assert win_b_got[0].contains('storage:change:')
	assert win_b_got[0].contains('"store":"prefs"')
	assert win_b_got[0].contains('"key":"ui"')
	assert win_denied_got.len == 0
	mu.unlock()

	// Normal exit path (`process.exit` cleanup hook) flushes pending autosave to disk!
	mut pm := ads.process_manager()
	pm.set_exit_handler(fn (_code int) {})
	_ = router.dispatch(ipc.new_message('j4', command_process_exit, '{"code":0}'))!

	disk_raw := os.read_file(os.join_path(root, 'storage', 'prefs.store.json'))!
	assert disk_raw.contains('"sidebar":true')
}

fn test_wave4_clipboard_html_images_clear_and_separate_capabilities() {
	root := make_wave4_test_root('clip')
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// Grant ONLY write capabilities, NOT read capabilities.
	mut write_only_perms := capabilities.new_permission_set()
	write_only_perms.grant(capabilities.Capability{
		window:  'main'
		command: command_clipboard_write_html
	})
	write_only_perms.grant(capabilities.Capability{
		window:  'main'
		command: command_clipboard_write_image
	})
	write_only_perms.grant(capabilities.Capability{
		window:  'main'
		command: command_clipboard_clear
	})

	ads_w := new_adapters(scoped, mut logger, write_only_perms, 'main', '')
	mut rt_w := ipc.new_router()
	ads_w.register(mut rt_w)

	_ = rt_w.dispatch(ipc.new_message('c1', command_clipboard_write_html, '{"html":"<b>Hi</b>","alt_text":"Hi"}'))!

	// Read must be denied when only write capability is granted.
	mut read_denied := false
	rt_w.dispatch(ipc.new_message('c2', command_clipboard_read_html, '')) or {
		read_denied = err.msg().contains('capability denied')
	}
	assert read_denied

	// Full grant round-trip for HTML, image, oversized image refusal, and clear.
	ads := new_adapters(scoped, mut logger, grant_all_wave4('main'), 'main', '')
	mut rt := ipc.new_router()
	ads.register(mut rt)

	_ = rt.dispatch(ipc.new_message('c3', command_clipboard_write_html, '{"html":"<em>Vulpi</em>","alt_text":"Vulpi"}'))!
	hr := json2.decode[json2.Any](rt.dispatch(ipc.new_message('c4', command_clipboard_read_html,
		''))!)!.as_map()
	assert hr['has_html']!.bool()
	assert hr['html']!.str() == '<em>Vulpi</em>'
	assert ads.clipboard_manager().read_text()!.text == 'Vulpi'

	// Write valid 1x1 RGBA image and read back PNG.
	rgba_b64 := base64.encode([u8(10), 20, 30, 255])
	_ = rt.dispatch(ipc.new_message('c5', command_clipboard_write_image, '{"rgba_b64":"${rgba_b64}","width":1,"height":1}'))!
	ir := json2.decode[json2.Any](rt.dispatch(ipc.new_message('c6', command_clipboard_read_image,
		''))!)!.as_map()
	assert ir['has_image']!.bool()
	assert ir['width']!.int() == 1
	assert ir['height']!.int() == 1
	assert ir['size']!.int() > 24

	// Oversized RGBA dimensions refused BEFORE decoding!
	mut huge_refused := false
	rt.dispatch(ipc.new_message('c7', command_clipboard_write_image, '{"rgba_b64":"AAAA","width":16000,"height":16000}')) or {
		huge_refused = err.msg().contains('exceed')
	}
	assert huge_refused

	_ = rt.dispatch(ipc.new_message('c8', command_clipboard_clear, ''))!
	ir2 := json2.decode[json2.Any](rt.dispatch(ipc.new_message('c9', command_clipboard_read_image,
		''))!)!.as_map()
	assert !ir2['has_image']!.bool()
}

fn test_wave4_http_upload_and_websocket_adapters() {
	root := make_wave4_test_root('net')
	defer { os.rmdir_all(root) or {} }
	scoped := fs.new_scoped_fs(root)!
	scoped.write('upload.txt', 'hello streaming upload from adapter')!

	// Upload test server
	mut up_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { up_ln.close() or {} }
	up_port := up_ln.addr()!.port()!
	up_worker := spawn fn (mut ln net.TcpListener) {
		mut c := ln.accept() or { return }
		defer { c.close() or {} }
		c.set_read_timeout(5 * time.second)
		mut buf := []u8{len: 4096}
		mut pending := []u8{}
		mut head_end := -1
		for head_end < 0 {
			n := c.read(mut buf) or { return }
			if n <= 0 {
				return
			}
			pending << buf[..n]
			for i := 0; i + 3 < pending.len; i++ {
				if pending[i] == `\r` && pending[i + 1] == `\n` && pending[i + 2] == `\r`
					&& pending[i + 3] == `\n` {
					head_end = i
					break
				}
			}
		}
		head := pending[..head_end].bytestr()
		mut cl := 0
		for line in head.split('\r\n') {
			if line.to_lower().starts_with('content-length:') {
				cl = line.all_after(':').trim_space().int()
			}
		}
		mut got_body := pending.len - (head_end + 4)
		for got_body < cl {
			n := c.read(mut buf) or { break }
			if n <= 0 {
				break
			}
			got_body += n
		}
		resp := '{"received":${got_body}}'
		c.write_string('HTTP/1.1 200 OK\r\nContent-Length: ${resp.len}\r\nConnection: close\r\n\r\n${resp}') or {}
	}(mut up_ln)

	// WebSocket echo server
	mut ws_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { ws_ln.close() or {} }
	ws_port := ws_ln.addr()!.port()!
	ws_worker := spawn fn (mut ln net.TcpListener) {
		mut c := ln.accept() or { return }
		defer { c.close() or {} }
		c.set_read_timeout(3 * time.second)
		mut buf := []u8{len: 2048}
		n := c.read(mut buf) or { return }
		raw := buf[..n].bytestr()
		mut key := ''
		for line in raw.split('\r\n') {
			if line.to_lower().starts_with('sec-websocket-key:') {
				key = line.all_after(':').trim_space()
			}
		}
		acc := ws_plugin.compute_accept_key(key)
		c.write_string('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${acc}\r\n\r\n') or {
			return
		}
		// Read masked text frame and echo it back unmasked.
		mut fbuf := []u8{len: 1024}
		fn_n := c.read(mut fbuf) or { return }
		if fn_n >= 6 {
			plen := int(fbuf[1] & 0x7f)
			mask := fbuf[2..6].clone()
			mut payload := []u8{len: plen}
			for i in 0 .. plen {
				payload[i] = fbuf[6 + i] ^ mask[i & 3]
			}
			mut reply := [u8(0x81), u8(plen)]
			reply << payload
			c.write(reply) or {}
		}
	}(mut ws_ln)

	mut logger := log.new_logger(.debug)
	ads := new_adapters_with_http(scoped, http.HttpClient{
		allowed_hosts: ['127.0.0.1']
	}, mut logger, grant_all_wave4('main'), 'main', '')
	defer { ads.close_resources() }

	mut ch_mu := sync.new_mutex()
	mut ch_events := []string{}
	ch_ptr := &ch_events
	ads.set_channel_emitter(fn [mut ch_mu, ch_ptr] (ch_id string, _kind ipc.ChannelEventKind, payload string) {
		ch_mu.lock()
		defer { ch_mu.unlock() }
		unsafe {
			(*ch_ptr) << '${ch_id}:${payload}'
		}
	})

	mut router := ipc.new_router()
	ads.register(mut router)

	// HTTP upload with progress channel.
	up_raw := router.dispatch(ipc.new_message('u1', command_http_upload, '{"url":"http://127.0.0.1:${up_port}/up","path":"upload.txt","channel_id":"ch-up"}'))!
	up_worker.wait()
	assert up_raw.contains('"status_code":200')
	assert up_raw.contains('"bytes_sent":35')
	ch_mu.lock()
	assert ch_events.any(it.starts_with('ch-up:') && it.contains('"kind":"progress"'))
	ch_mu.unlock()

	// WebSocket connect -> send text -> receive echoed text over channel -> close.
	ws_conn := json2.decode[json2.Any](router.dispatch(ipc.new_message('w1', command_websocket_connect,
		'{"url":"ws://127.0.0.1:${ws_port}/echo","headers":{"Authorization":"Bearer abc"},"channel_id":"ch-ws"}'))!)!.as_map()
	ws_id := ws_conn['id']!.str()
	_ = router.dispatch(ipc.new_message('w2', command_websocket_send, '{"id":"${ws_id}","kind":"text","text":"ping-ipc"}'))!
	for _ in 0 .. 40 {
		ch_mu.lock()
		found := ch_events.any(it.starts_with('ch-ws:') && it.contains('"ping-ipc"'))
		ch_mu.unlock()
		if found {
			break
		}
		time.sleep(25 * time.millisecond)
	}
	ch_mu.lock()
	assert ch_events.any(it.starts_with('ch-ws:') && it.contains('"ping-ipc"'))
	ch_mu.unlock()
	_ = router.dispatch(ipc.new_message('w3', command_websocket_close, '{"id":"${ws_id}","code":1000,"reason":"done"}'))!
	ws_worker.wait()
}
