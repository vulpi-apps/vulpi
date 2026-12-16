module updater

import crypto.sha256
import encoding.hex
import json2
import net.http as nethttp
import os
import sync
import time

struct UpdaterE2EServerState {
mut:
	manifest_json string
	artifact_data []u8
	tampered_data []u8
}

struct UpdaterE2EHandler {
mut:
	mu    &sync.RwMutex = sync.new_rwmutex()
	state &UpdaterE2EServerState
}

fn (mut h UpdaterE2EHandler) handle(req nethttp.Request) nethttp.Response {
	h.mu.rlock()
	st := UpdaterE2EServerState{
		manifest_json: h.state.manifest_json
		artifact_data: h.state.artifact_data
		tampered_data: h.state.tampered_data
	}
	h.mu.runlock()

	if req.url == '/latest.json' {
		return nethttp.new_response(
			status: .ok
			header: nethttp.new_header(key: .content_type, value: 'application/json')
			body:   st.manifest_json
		)
	}
	if req.url == '/releases/v2.0.0/app.bin' {
		return nethttp.new_response(
			status: .ok
			header: nethttp.new_header(key: .content_type, value: 'application/octet-stream')
			body:   st.artifact_data.bytestr()
		)
	}
	if req.url == '/releases/v2.0.0/tampered.bin' {
		return nethttp.new_response(
			status: .ok
			header: nethttp.new_header(key: .content_type, value: 'application/octet-stream')
			body:   st.tampered_data.bytestr()
		)
	}
	return nethttp.new_response(status: .not_found, body: 'not found')
}

struct LoopbackHttpsRewriteTransport {
	upstream_origin string
	loopback_origin string
}

fn (t LoopbackHttpsRewriteTransport) stream_get(url string, _timeout_ms int, on_chunk ChunkReceiver) !int {
	if !url.starts_with(t.upstream_origin) {
		return error('unexpected download origin: ${url}')
	}
	target := t.loopback_origin + url[t.upstream_origin.len..]
	resp := nethttp.get(target)!
	if resp.status_code >= 200 && resp.status_code < 300 {
		raw := resp.body.bytes()
		mid := raw.len / 2
		if mid > 0 {
			on_chunk(raw[..mid], i64(raw.len), resp.status_code)!
		}
		if mid < raw.len {
			on_chunk(raw[mid..], i64(raw.len), resp.status_code)!
		}
	}
	return resp.status_code
}

fn test_updater_v2_loopback_e2e_verify_stage_rollback_and_confirm() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-updater-e2e-v2-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	kp := generate_keypair()!
	trusted := {
		kp.key_id: kp.public_key_hex
	}

	v1_bytes := 'VULPI_APP_V1_0_0'.bytes()
	v2_bytes := 'VULPI_APP_V2_0_0_VERIFIED_BINARY_PAYLOAD'.bytes()
	tampered_bytes := 'VULPI_APP_V2_0_0_TAMPERED_BINARY_PAYLOAD'.bytes()
	v2_sha := hex.encode(sha256.sum(v2_bytes))

	plat := current_platform()
	arch := current_arch()
	now := time.now().unix()
	raw_manifest := '{"version":"2.0.0","url":"https://updates.example.com/releases/v2.0.0/app.bin","sha256":"${v2_sha}","channel":"stable","platform":"${plat}","arch":"${arch}"}'
	signed_json := sign_manifest_json_with(raw_manifest, kp.seed_hex,
		format_version: manifest_format_v2
		now:            now - 30
		ttl_sec:        3600
	)!

	st := &UpdaterE2EServerState{
		manifest_json: signed_json
		artifact_data: v2_bytes
		tampered_data: tampered_bytes
	}
	mut handler := &UpdaterE2EHandler{
		state: st
	}
	mut srv := &nethttp.Server{
		addr:                 '127.0.0.1:0'
		handler:              handler
		accept_timeout:       150 * time.millisecond
		read_timeout:         5 * time.second
		write_timeout:        5 * time.second
		show_startup_message: false
	}
	worker := spawn srv.listen_and_serve()
	srv.wait_till_running(max_retries: 200, retry_period_ms: 10)!
	defer {
		srv.stop()
		worker.wait()
		srv.close()
	}
	port := srv.addr.all_after_last(':').int()
	assert port > 0
	base := 'http://127.0.0.1:${port}'

	// 1. Fetch & verify v2 signed manifest over loopback HTTP
	manifest_resp := nethttp.get('${base}/latest.json')!
	assert manifest_resp.status_code == 200
	manifest := json2.decode[UpdateManifest](manifest_resp.body)!
	policy := VerifyPolicy{
		channel:          'stable'
		platform:         plat
		arch:             arch
		now:              now
		max_validity_sec: 7200
	}
	assert verify_signed_with('1.0.0', manifest, trusted, policy)! == true

	// Tampered manifest bindings must fail closed
	mut wrong_url := UpdateManifest{
		...manifest
		url: 'https://evil.example.com/app.bin'
	}
	mut rej := false
	verify_signed_with('1.0.0', wrong_url, trusted, policy) or { rej = true }
	assert rej, 'tampered URL must fail Ed25519 signature check'

	rej = false
	verify_signed_with('1.0.0', manifest, trusted, VerifyPolicy{
		...policy
		platform: 'plan9'
	}) or { rej = true }
	assert rej, 'mismatched platform must be rejected'

	rej = false
	verify_signed_with('1.0.0', manifest, trusted, VerifyPolicy{
		...policy
		now: now + 7200
	}) or { rej = true }
	assert rej, 'expired v2 manifest must be rejected'

	// 2. Download verified v2 artifact (and verify tampered bytes fail closed)
	transport := LoopbackHttpsRewriteTransport{
		upstream_origin: 'https://updates.example.com'
		loopback_origin: base
	}
	bad_dl := os.join_path(root, 'dl-bad.bin')
	mut dl_failed := false
	download_with_transport(DownloadConfig{
		url:             'https://updates.example.com/releases/v2.0.0/tampered.bin'
		expected_sha256: manifest.sha256
		dest_path:       bad_dl
	}, transport) or { dl_failed = true }
	assert dl_failed
	assert !os.exists(bad_dl)

	dl_path := os.join_path(root, 'dl-v2.bin')
	dl_res := download_with_transport(DownloadConfig{
		url:             manifest.url
		expected_sha256: manifest.sha256
		dest_path:       dl_path
	}, transport)!
	assert dl_res.sha256 == v2_sha
	assert dl_res.bytes_written == i64(v2_bytes.len)

	// 3. Stage, atomic-swap, simulate post-swap crash, and verify automatic rollback
	target_exe := os.join_path(root, 'install', 'vulpi-app')
	os.mkdir_all(os.dir(target_exe))!
	os.write_file(target_exe, v1_bytes.bytestr())!
	stage_dir := os.join_path(root, 'stage')
	state_dir := os.join_path(root, 'state')

	staged1 := stage_update(dl_path, stage_dir, manifest.version, manifest.sha256)!
	_ = apply_atomic_swap(staged1, target_exe, '1.0.0', state_dir)!
	assert os.read_bytes(target_exe)! == v2_bytes

	// First startup after swap marks attempt 1/1; simulating crash before confirm_update_healthy
	boot1 := check_and_recover_rollback(state_dir)!
	assert boot1.had_pending_marker && !boot1.rolled_back
	// Second startup observes unconfirmed boot attempt -> automatic rollback to 1.0.0
	boot2 := check_and_recover_rollback(state_dir)!
	assert boot2.had_pending_marker && boot2.rolled_back
	assert boot2.restored_version == '1.0.0'
	assert os.read_bytes(target_exe)! == v1_bytes

	// 4. Re-apply and confirm healthy upgrade cleans backup & rollback marker
	staged2 := stage_update(dl_path, stage_dir, manifest.version, manifest.sha256)!
	_ = apply_atomic_swap(staged2, target_exe, '1.0.0', state_dir)!
	boot_ok := check_and_recover_rollback(state_dir)!
	assert boot_ok.had_pending_marker && !boot_ok.rolled_back
	confirm_update_healthy(state_dir)!
	assert os.read_bytes(target_exe)! == v2_bytes
	assert !os.exists(os.join_path(state_dir, rollback_marker_file))
	assert !os.exists('${target_exe}.bak')
}
