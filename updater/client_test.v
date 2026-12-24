module updater

import crypto.sha256
import encoding.hex
import os
import sync
import time

struct MockUpdaterTransport {
mut:
	manifest_by_url map[string]string
	fail_urls       map[string]string
	artifact_by_url map[string][]u8
	seen_headers    map[string]string
	seen_proxy      string
	chunk_size      int = 8
	on_chunk_hook   ?fn (chunk_idx int)
}

fn (t MockUpdaterTransport) fetch_manifest(req ManifestFetchRequest) !string {
	if reason := t.fail_urls[req.url] {
		return error(reason)
	}
	if body := t.manifest_by_url[req.url] {
		return body
	}
	return error('mock: 404 for ${req.url}')
}

fn (t MockUpdaterTransport) stream_get(url string, _timeout_ms int, on_chunk ChunkReceiver) !int {
	data := t.artifact_by_url[url] or { return error('mock: artifact not found for ${url}') }
	step := if t.chunk_size > 0 { t.chunk_size } else { data.len }
	mut idx := 0
	for off := 0; off < data.len; off += step {
		end := if off + step < data.len { off + step } else { data.len }
		if hook := t.on_chunk_hook {
			hook(idx)
		}
		on_chunk(data[off..end], i64(data.len), 200)!
		idx++
	}
	return 200
}

fn test_expand_endpoint_template_substitutes_vars_and_rejects_bad_urls() ! {
	vars := EndpointVars{
		target:          'linux'
		arch:            'x86_64'
		current_version: '1.0.0'
		channel:         'beta'
	}
	got := expand_endpoint_template('https://updates.example.com/{{channel}}/{{target}}/{{arch}}/{{current_version}}/latest.json',
		vars)!
	assert got == 'https://updates.example.com/beta/linux/x86_64/1.0.0/latest.json'

	// Plain HTTP rejected.
	mut rejected := false
	expand_endpoint_template('http://updates.example.com/{{target}}/latest.json', vars) or {
		rejected = true
	}
	assert rejected

	// Unresolved placeholder rejected.
	rejected = false
	expand_endpoint_template('https://updates.example.com/{{unknown}}/latest.json', vars) or {
		rejected = true
	}
	assert rejected
}

fn test_config_from_vulpi_json_applies_updater_section() ! {
	kp := generate_keypair()!
	raw := '{
		"name": "demo",
		"version": "1.0.0",
		"updater": {
			"active": true,
			"channel": "beta",
			"endpoints": [
				"https://primary.example.com/{{target}}/{{arch}}/{{current_version}}.json",
				"https://backup.example.com/{{target}}/{{arch}}/latest.json"
			],
			"pubkey": "${kp.public_key_hex}",
			"auto_check": false,
			"dialog": true
		}
	}'
	cfg := config_from_vulpi_json(raw, '')!
	assert cfg.current_version == '1.0.0'
	assert cfg.channel == 'beta'
	assert cfg.endpoints.len == 2
	assert cfg.pubkey == kp.public_key_hex
	assert cfg.auto_check == false
	assert cfg.dialog == true
	keys := cfg.resolved_trusted_keys()!
	assert keys[kp.key_id] == kp.public_key_hex
}

fn test_detect_install_format_covers_package_managers_appimage_bundle_and_windows() ! {
	// Flatpak
	fp := detect_install_format_with_env('/app/bin/vulpi', {
		'FLATPAK_ID': 'dev.vulpi.App'
	}, none)
	assert fp.format == .linux_flatpak
	assert fp.managed_by_package_manager
	assert !fp.self_updatable
	assert fp.reason.contains('managed by the system package manager')

	// Snap
	sn := detect_install_format_with_env('/snap/vulpi/current/bin/vulpi', {
		'SNAP': '/snap/vulpi/current'
	}, none)
	assert sn.format == .linux_snap
	assert sn.managed_by_package_manager
	assert !sn.self_updatable

	// .deb (dpkg)
	deb := detect_install_format_with_env('/usr/bin/vulpi', map[string]string{}, fn (_p string) string {
		return 'dpkg'
	})
	assert deb.format == .linux_deb
	assert deb.managed_by_package_manager
	assert deb.package_manager == 'dpkg'
	assert deb.reason.contains('managed by the system package manager')

	// .rpm
	rpm := detect_install_format_with_env('/usr/bin/vulpi', map[string]string{}, fn (_p string) string {
		return 'rpm'
	})
	assert rpm.format == .linux_rpm
	assert rpm.managed_by_package_manager
	assert rpm.package_manager == 'rpm'

	// AppImage
	ai := detect_install_format_with_env('/tmp/.mount_vulpi/usr/bin/vulpi', {
		'APPIMAGE': '/home/user/Apps/Vulpi.AppImage'
	}, none)
	assert ai.format == .linux_appimage
	assert ai.self_updatable
	assert ai.strategy == 'appimage_replace'
	assert ai.install_root == '/home/user/Apps/Vulpi.AppImage'

	// macOS .app bundle
	mac := detect_install_format_with_env('/Applications/Vulpi.app/Contents/MacOS/Vulpi',
		map[string]string{}, none)
	assert mac.format == .macos_app_bundle
	assert mac.self_updatable
	assert mac.strategy == 'app_bundle_swap'
	assert mac.install_root == '/Applications/Vulpi.app'

	// Windows NSIS / MSI installer plan
	nsis_plan := build_installer_plan('C:\\Temp\\vulpi-1.0.1-setup.exe')!
	assert nsis_plan.format == .windows_nsis
	assert nsis_plan.command == ['C:\\Temp\\vulpi-1.0.1-setup.exe', '/S']

	msi_plan := build_installer_plan('C:\\Temp\\vulpi-1.0.1.msi')!
	assert msi_plan.format == .windows_msi
	assert msi_plan.command[0] == 'msiexec'
	assert '/qn' in msi_plan.command
}

fn test_updater_ordered_endpoints_failover_security_rejection_cancel_and_rollback() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-updater-client-test-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	kp := generate_keypair()!
	other_kp := generate_keypair()!
	now := i64(1_750_000_000)

	v100_bytes := 'VULPI_BIN_1_0_0'.bytes()
	v101_bytes := 'VULPI_BIN_1_0_1_UPGRADED_PAYLOAD_DATA'.bytes()
	v101_sha := hex.encode(sha256.sum(v101_bytes))

	ep1_url := 'https://down.example.com/linux/x86_64/1.0.0.json'
	ep2_url := 'https://mirror.example.com/linux/x86_64/1.0.0.json'
	art_url := 'https://mirror.example.com/releases/1.0.1/app.bin'

	raw_manifest := '{"version":"1.0.1","url":"${art_url}","sha256":"${v101_sha}","channel":"stable","platform":"linux","arch":"x86_64","notes":"Bug fixes","pub_date":"2026-01-01T00:00:00Z"}'
	signed_manifest := sign_manifest_json_with(raw_manifest, kp.seed_hex,
		format_version: manifest_format_v2
		now:            now - 10
		ttl_sec:        3600
	)!

	target_exe := os.join_path(root, 'bin', 'app')
	os.mkdir_all(os.dir(target_exe))!
	os.write_file(target_exe, v100_bytes.bytestr())!
	stage_dir := os.join_path(root, 'stage')
	state_dir := os.join_path(root, 'state')

	mut tr := MockUpdaterTransport{
		fail_urls:       {
			ep1_url: 'connection refused'
		}
		manifest_by_url: {
			ep2_url: signed_manifest
		}
		artifact_by_url: {
			art_url: v101_bytes
		}
	}

	mut u := new_updater_with_transport(UpdaterConfig{
		current_version:         '1.0.0'
		channel:                 'stable'
		endpoints:               [
			'https://down.example.com/{{target}}/{{arch}}/{{current_version}}.json',
			'https://mirror.example.com/{{target}}/{{arch}}/{{current_version}}.json',
		]
		pubkey:                  kp.public_key_hex
		target_platform:         'linux'
		target_arch:             'x86_64'
		staging_dir:             stage_dir
		state_dir:               state_dir
		target_path:             target_exe
		now_override:            now
		install_format_override: InstallFormatInfo{
			format:         .standalone_binary
			strategy:       'atomic_swap'
			self_updatable: true
			install_root:   target_exe
			reason:         'standalone binary'
		}
	}, tr)!

	// 1. Ordered endpoint failover succeeds via mirror.
	avail := u.check()!
	assert avail.available
	assert avail.version == '1.0.1'
	assert avail.endpoint == ep2_url
	assert avail.notes == 'Bug fixes'
	assert avail.pub_date == '2026-01-01T00:00:00Z'

	// 2. Progress callback receives started -> progress -> finished.
	mut events := []string{}
	events_ptr := &events
	mut mu := sync.new_mutex()
	staged := u.download(avail, fn [mut mu, events_ptr] (ev UpdateProgressEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*events_ptr) << ev.event
		}
	})!
	assert events.len >= 3
	assert events.first() == 'started'
	assert events.last() == 'finished'

	// 3. Install, fail health check -> automatic rollback to 1.0.0.
	res := u.install(staged)!
	assert res.installed
	assert res.version == '1.0.1'
	assert res.requires_relaunch
	assert os.read_bytes(target_exe)! == v101_bytes

	b1 := u.check_startup_rollback()!
	assert b1.had_pending_marker && !b1.rolled_back
	// Simulate crash before confirm_healthy(): second launch rolls back.
	b2 := u.check_startup_rollback()!
	assert b2.had_pending_marker && b2.rolled_back
	assert b2.restored_version == '1.0.0'
	assert os.read_bytes(target_exe)! == v100_bytes

	// 4. Cancellation aborts download cleanly.
	mut cancel_box := []&Updater{}
	cancel_box_ptr := &cancel_box
	cancel_tr := MockUpdaterTransport{
		manifest_by_url: tr.manifest_by_url
		artifact_by_url: tr.artifact_by_url
		chunk_size:      4
		on_chunk_hook:   fn [cancel_box_ptr] (idx int) {
			if idx == 1 {
				unsafe {
					if (*cancel_box_ptr).len > 0 {
						mut target_u := (*cancel_box_ptr)[0]
						target_u.cancel()
					}
				}
			}
		}
	}
	mut u_cancel := new_updater_with_transport(UpdaterConfig{
		current_version: '1.0.0'
		channel:         'stable'
		endpoints:       [ep2_url]
		pubkey:          kp.public_key_hex
		target_platform: 'linux'
		target_arch:     'x86_64'
		staging_dir:     stage_dir
		state_dir:       state_dir
		target_path:     target_exe
		now_override:    now
	}, cancel_tr)!
	cancel_box << u_cancel
	mut was_cancelled := false
	u_cancel.download(avail, none) or {
		was_cancelled = err.msg().contains('cancelled')
	}
	assert was_cancelled

	// 5. Security rejections: bad signature, wrong platform, downgrade, expired manifest.
	bad_sig_manifest := sign_manifest_json_with(raw_manifest, other_kp.seed_hex,
		format_version: manifest_format_v2
		now:            now - 10
		ttl_sec:        3600
	)!
	mut bad_sig_u := new_updater_with_transport(UpdaterConfig{
		current_version: '1.0.0'
		channel:         'stable'
		endpoints:       [ep2_url]
		pubkey:          kp.public_key_hex
		target_platform: 'linux'
		target_arch:     'x86_64'
		now_override:    now
	}, MockUpdaterTransport{
		manifest_by_url: {
			ep2_url: bad_sig_manifest
		}
	})!
	mut rejected := false
	bad_sig_u.check() or { rejected = true }
	assert rejected, 'bad signature must be refused'

	// Wrong platform
	mut wrong_plat_u := new_updater_with_transport(UpdaterConfig{
		current_version: '1.0.0'
		channel:         'stable'
		endpoints:       [ep2_url]
		pubkey:          kp.public_key_hex
		target_platform: 'darwin'
		target_arch:     'aarch64'
		now_override:    now
	}, MockUpdaterTransport{
		manifest_by_url: {
			'https://mirror.example.com/linux/x86_64/1.0.0.json': signed_manifest
		}
	})!
	rejected = false
	wrong_plat_u.check() or { rejected = true }
	assert rejected, 'wrong platform must be refused'

	// Downgrade (running 2.0.0, manifest offers 1.0.1)
	mut downgrade_u := new_updater_with_transport(UpdaterConfig{
		current_version: '2.0.0'
		channel:         'stable'
		endpoints:       [ep2_url]
		pubkey:          kp.public_key_hex
		target_platform: 'linux'
		target_arch:     'x86_64'
		now_override:    now
	}, MockUpdaterTransport{
		manifest_by_url: {
			ep2_url: signed_manifest
		}
	})!
	rejected = false
	downgrade_u.check() or { rejected = err.msg().contains('downgrade') }
	assert rejected, 'downgrade must be refused'

	// Expired manifest
	mut expired_u := new_updater_with_transport(UpdaterConfig{
		current_version: '1.0.0'
		channel:         'stable'
		endpoints:       [ep2_url]
		pubkey:          kp.public_key_hex
		target_platform: 'linux'
		target_arch:     'x86_64'
		now_override:    now + 7200
	}, MockUpdaterTransport{
		manifest_by_url: {
			ep2_url: signed_manifest
		}
	})!
	rejected = false
	expired_u.check() or { rejected = err.msg().contains('expired') }
	assert rejected, 'expired manifest must be refused'

	// System package manager refusal returns clean InstallResult.
	mut pkg_u := new_updater_with_transport(UpdaterConfig{
		current_version:         '1.0.0'
		channel:                 'stable'
		endpoints:               [ep2_url]
		pubkey:                  kp.public_key_hex
		target_platform:         'linux'
		target_arch:             'x86_64'
		staging_dir:             stage_dir
		state_dir:               state_dir
		target_path:             '/usr/bin/vulpi'
		now_override:            now
		install_format_override: InstallFormatInfo{
			format:                     .linux_deb
			strategy:                   'system_package_manager'
			self_updatable:             false
			managed_by_package_manager: true
			package_manager:            'dpkg'
			install_root:               '/usr/bin/vulpi'
			reason:                     'managed by the system package manager (dpkg/.deb)'
		}
	}, tr)!
	staged_pkg := pkg_u.download(avail, none)!
	pkg_res := pkg_u.install(staged_pkg)!
	assert !pkg_res.installed
	assert pkg_res.managed_by_package_manager
	assert pkg_res.detail.contains('managed by the system package manager')
	_ = time.now()
}
