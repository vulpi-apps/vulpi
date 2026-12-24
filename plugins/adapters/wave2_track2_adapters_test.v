module adapters

import crypto.sha256
import encoding.base64
import encoding.hex
import json2
import os
import sync
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.deep_link
import vulpi.plugins.fs
import vulpi.plugins.log
import vulpi.plugins.single_instance
import vulpi.plugins.tray
import vulpi.plugins.updater as updater_plugin
import vulpi.updater

struct AdapterUpdaterTransport {
	manifest string
	artifact []u8
}

fn (t AdapterUpdaterTransport) fetch_manifest(_req updater.ManifestFetchRequest) !string {
	return t.manifest
}

fn (t AdapterUpdaterTransport) stream_get(_url string, _timeout_ms int, on_chunk updater.ChunkReceiver) !int {
	on_chunk(t.artifact, i64(t.artifact.len), 200)!
	return 200
}

fn make_w2_t2_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_w2_t2_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	return root
}

fn grant_all_w2_t2(window string) capabilities.PermissionSet {
	mut perms := capabilities.new_permission_set()
	for spec in all_command_specs() {
		perms.grant(capabilities.Capability{
			window:  window
			command: spec.command
		})
	}
	return perms
}

fn test_tray_ipc_adapters_capability_gated_and_emit_events() ! {
	root := make_w2_t2_test_root('tray')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// Deny-by-default check.
	denied := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut denied_rt := ipc.new_router()
	denied.register(mut denied_rt)
	mut blocked := false
	denied_rt.dispatch(ipc.new_message('t0', command_tray_create, '{"id":"main"}')) or {
		blocked = err.msg().contains('capability denied')
	}
	assert blocked

	// Granted path with PNG icon, custom menu, runtime updates, and bridge events.
	ads := new_adapters(scoped, mut logger, grant_all_w2_t2('main'), 'main', '')
	mut router := ipc.new_router()
	ads.register(mut router)

	mut seen := []PageEvent{}
	seen_ptr := &seen
	mut mu := sync.new_mutex()
	mut bus := ads.event_bus()
	bus.on_event(tray.tray_event_name, fn [mut mu, seen_ptr] (ev PageEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*seen_ptr) << ev
		}
	})

	png := [u8(0x89), `P`, `N`, `G`, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d]
	png_b64 := base64.encode(png)
	create_payload := '{"id":"app-tray","title":"Ready","tooltip":"Vulpi Notes","icon":{"png_b64":"${png_b64}","is_template":true},"menu":[{"kind":"action","id":"open","label":"Open"},{"kind":"separator"}]}'
	create_raw := router.dispatch(ipc.new_message('t1', command_tray_create, create_payload))!
	created := json2.decode[TrayCreateResult](create_raw)!
	assert created.id == 'app-tray'
	assert created.visible

	_ = router.dispatch(ipc.new_message('t2', command_tray_set_title, '{"id":"app-tray","title":"Busy"}'))!
	_ = router.dispatch(ipc.new_message('t3', command_tray_set_tooltip, '{"id":"app-tray","tooltip":"Syncing"}'))!
	_ = router.dispatch(ipc.new_message('t4', command_tray_set_visible, '{"id":"app-tray","visible":false}'))!
	_ = router.dispatch(ipc.new_message('t5', command_tray_set_menu, '{"id":"app-tray","items":[{"kind":"action","id":"quit","label":"Quit"}]}'))!
	_ = router.dispatch(ipc.new_message('t6', command_tray_set_icon, '{"id":"app-tray","icon":{"name":"document-open"}}'))!
	host_raw := router.dispatch(ipc.new_message('t7', command_tray_host_status, ''))!
	_ = json2.decode[tray.TrayHostStatus](host_raw)!

	mut tmgr := ads.tray_manager()
	tmgr.dispatch_event(tray.TrayEvent{
		tray_id:      'app-tray'
		kind:         .menu_action
		menu_item_id: 'quit'
	})!
	mu.lock()
	assert seen.len == 1
	assert seen[0].payload.contains('"quit"')
	mu.unlock()

	_ = router.dispatch(ipc.new_message('t8', command_tray_remove, '{"id":"app-tray"}'))!
}

fn test_deep_link_and_single_instance_ipc_adapters() ! {
	root := make_w2_t2_test_root('dl_si')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, grant_all_w2_t2('main'), 'main', '')
	defer { ads.close_resources() }

	mut dl := deep_link.new_manager([
		deep_link.SchemeRule{
			scheme:    'vulpiapp'
			authority: 'open'
		},
	])!
	ads.set_deep_link_manager(dl)

	mut dl_events := []PageEvent{}
	dl_ptr := &dl_events
	mut mu := sync.new_mutex()
	mut bus := ads.event_bus()
	bus.on_event(deep_link.deep_link_event_name, fn [mut mu, dl_ptr] (ev PageEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*dl_ptr) << ev
		}
	})

	_ = dl.record_cold_start(['vulpiapp://open/item/7', 'evil://ignored'])

	mut router := ipc.new_router()
	ads.register(mut router)

	cur_raw := router.dispatch(ipc.new_message('d1', command_deep_link_get_current, ''))!
	cur := json2.decode[DeepLinkCurrentPayload](cur_raw)!
	assert cur.urls == ['vulpiapp://open/item/7']

	sch_raw := router.dispatch(ipc.new_message('d2', command_deep_link_schemes, ''))!
	sch := json2.decode[DeepLinkSchemesPayload](sch_raw)!
	assert sch.routes.len == 1
	assert sch.routes[0].scheme == 'vulpiapp'

	st_raw := router.dispatch(ipc.new_message('s1', command_single_instance_status, ''))!
	st := json2.decode[single_instance.Status](st_raw)!
	assert !st.active

	mu.lock()
	assert dl_events.len == 1
	assert dl_events[0].payload.contains('vulpiapp://open/item/7')
	mu.unlock()
}

fn test_updater_ipc_adapters_enforce_build_time_keys_and_run_full_flow() ! {
	root := make_w2_t2_test_root('updater')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, grant_all_w2_t2('main'), 'main', '')

	kp := updater.generate_keypair()!
	now := i64(1_750_000_000)
	v100 := 'BIN_1_0_0'.bytes()
	v101 := 'BIN_1_0_1'.bytes()
	v101_sha := hex.encode(sha256.sum(v101))
	manifest := updater.sign_manifest_json_with('{"version":"1.0.1","url":"https://updates.example.com/app.bin","sha256":"${v101_sha}","channel":"stable","platform":"linux","arch":"x86_64","notes":"Ready"}',
		kp.seed_hex,
		format_version: updater.manifest_format_v2
		now:            now - 10
		ttl_sec:        3600
	)!
	target := os.join_path(root, 'app')
	os.write_file(target, v100.bytestr())!

	u := updater.new_updater_with_transport(updater.UpdaterConfig{
		current_version:         '1.0.0'
		channel:                 'stable'
		endpoints:               ['https://updates.example.com/latest.json']
		pubkey:                  kp.public_key_hex
		target_platform:         'linux'
		target_arch:             'x86_64'
		staging_dir:             os.join_path(root, 'stage')
		state_dir:               os.join_path(root, 'state')
		target_path:             target
		now_override:            now
		install_format_override: updater.InstallFormatInfo{
			format:         .standalone_binary
			strategy:       'atomic_swap'
			self_updatable: true
			install_root:   target
			reason:         'standalone binary'
		}
	}, AdapterUpdaterTransport{
		manifest: manifest
		artifact: v101
	})!
	mut umgr := updater_plugin.new_manager(u)
	umgr.set_relaunch_handler(fn () ! {})
	ads.set_updater_manager(umgr)

	mut router := ipc.new_router()
	ads.register(mut router)

	// Security invariant: page MUST NOT supply pubkey or endpoints.
	mut page_key_rejected := false
	router.dispatch(ipc.new_message('u0', command_updater_check, '{"pubkey":"00"}')) or {
		page_key_rejected = err.msg().contains('cannot be supplied by web content')
	}
	assert page_key_rejected

	// Full check -> download -> install -> confirm_healthy -> relaunch flow.
	chk_raw := router.dispatch(ipc.new_message('u1', command_updater_check, '{}'))!
	chk := json2.decode[UpdaterCheckPayload](chk_raw)!
	assert chk.available
	assert chk.version == '1.0.1'

	dl_raw := router.dispatch(ipc.new_message('u2', command_updater_download, '{}'))!
	dl_res := json2.decode[UpdaterDownloadPayload](dl_raw)!
	assert dl_res.staged
	assert dl_res.version == '1.0.1'

	inst_raw := router.dispatch(ipc.new_message('u3', command_updater_install, ''))!
	inst := json2.decode[UpdaterInstallPayload](inst_raw)!
	assert inst.installed
	assert inst.version == '1.0.1'
	assert os.read_bytes(target)! == v101

	_ = router.dispatch(ipc.new_message('u4', command_updater_confirm_healthy, ''))!
	rel_raw := router.dispatch(ipc.new_message('u5', command_updater_relaunch, ''))!
	rel := json2.decode[UpdaterRelaunchPayload](rel_raw)!
	assert rel.ok

	can_raw := router.dispatch(ipc.new_message('u6', command_updater_cancel, ''))!
	can := json2.decode[UpdaterCancelPayload](can_raw)!
	assert can.ok && can.cancelled
}
