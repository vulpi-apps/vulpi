module updater

import crypto.sha256
import encoding.hex
import os
import vulpi.updater as core

struct PluginTestTransport {
	manifest string
	artifact []u8
}

fn (t PluginTestTransport) fetch_manifest(_req core.ManifestFetchRequest) !string {
	return t.manifest
}

fn (t PluginTestTransport) stream_get(_url string, _timeout_ms int, on_chunk core.ChunkReceiver) !int {
	on_chunk(t.artifact, i64(t.artifact.len), 200)!
	return 200
}

fn test_plugin_updater_manager_lifecycle() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-plugin-updater-test-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	kp := core.generate_keypair()!
	now := i64(1_750_000_000)
	v100 := 'APP_1_0_0'.bytes()
	v101 := 'APP_1_0_1'.bytes()
	v101_sha := hex.encode(sha256.sum(v101))
	manifest := core.sign_manifest_json_with('{"version":"1.0.1","url":"https://updates.example.com/app.bin","sha256":"${v101_sha}","channel":"stable","platform":"linux","arch":"x86_64"}',
		kp.seed_hex,
		format_version: core.manifest_format_v2
		now:            now - 10
		ttl_sec:        3600
	)!

	target := os.join_path(root, 'app')
	os.write_file(target, v100.bytestr())!
	u := core.new_updater_with_transport(core.UpdaterConfig{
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
		install_format_override: core.InstallFormatInfo{
			format:         .standalone_binary
			strategy:       'atomic_swap'
			self_updatable: true
			install_root:   target
			reason:         'standalone binary'
		}
	}, PluginTestTransport{
		manifest: manifest
		artifact: v101
	})!

	mut mgr := new_manager(u)
	mut relaunched := false
	rel_ptr := &relaunched
	mgr.set_relaunch_handler(fn [rel_ptr] () ! {
		unsafe {
			*rel_ptr = true
		}
	})

	avail := mgr.check()!
	assert avail.available
	assert avail.version == '1.0.1'

	staged := mgr.download(none)!
	assert staged.version == '1.0.1'

	res := mgr.install()!
	assert res.installed
	assert os.read_bytes(target)! == v101

	cmd := mgr.relaunch()!
	assert relaunched
	assert cmd == [target]

	_ = mgr.check_startup_rollback()!
	mgr.confirm_healthy()!
}
