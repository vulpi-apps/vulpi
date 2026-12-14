module updater

import crypto.ed25519
import crypto.sha256
import encoding.hex
import os

// valid_manifest returns a well-formed manifest for `version`.
fn valid_manifest(version string) UpdateManifest {
	return UpdateManifest{
		version: version
		url:     'https://example.com/vulpi-${version}.zip'
		sha256:  'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
		channel: 'stable'
	}
}

// test_check_offers_newer_version covers the upgrade path.
fn test_check_offers_newer_version() {
	assert check('1.2.3', valid_manifest('1.2.4'))!
	assert check('1.2.3', valid_manifest('2.0.0'))!
	assert check('0.9.9', valid_manifest('1.0.0'))!
}

// test_check_equal_version_offers_nothing covers the no-op path.
fn test_check_equal_version_offers_nothing() {
	assert !check('1.2.3', valid_manifest('1.2.3'))!
}

// test_check_rejects_downgrade covers anti-rollback denial.
fn test_check_rejects_downgrade() {
	for version in ['1.2.2', '1.1.9', '0.9.0'] {
		check('1.2.3', valid_manifest(version)) or {
			assert err.msg().contains('downgrade')
			continue
		}
		assert false, 'expected downgrade to ${version} to be denied'
	}
}

// test_check_rejects_http_url covers non-HTTPS denial.
fn test_check_rejects_http_url() {
	m := UpdateManifest{
		version: '2.0.0'
		url:     'http://example.com/vulpi-2.0.0.zip'
		sha256:  'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
		channel: 'stable'
	}
	check('1.0.0', m) or {
		assert err.msg().contains('https')
		return
	}
	assert false, 'expected http url to be denied'
}

// test_check_rejects_empty_sha256 covers empty-digest denial.
fn test_check_rejects_empty_sha256() {
	m := UpdateManifest{
		version: '2.0.0'
		url:     'https://example.com/vulpi-2.0.0.zip'
		channel: 'stable'
	}
	check('1.0.0', m) or {
		assert err.msg().contains('sha256')
		return
	}
	assert false, 'expected empty sha256 to be denied'
}

// test_check_rejects_bad_versions covers semver-ish denial on both
// the current version and the manifest version.
fn test_check_rejects_bad_versions() {
	check('1.2', valid_manifest('2.0.0')) or {
		assert err.msg().contains('current version')
		check('1.0.0', valid_manifest('two')) or {
			assert err.msg().contains('version')
			return
		}
		assert false, 'expected bad manifest version to be denied'
	}
	assert false, 'expected bad current version to be denied'
}

// test_compare_versions covers SemVer 2.0.0 core and prerelease ordering.
fn test_compare_versions() {
	assert compare_versions('1.2.3', '1.2.3')! == 0
	assert compare_versions('1.2.4', '1.2.3')! == 1
	assert compare_versions('1.2.3', '1.2.4')! == -1
	assert compare_versions('2.0.0', '1.9.9')! == 1
	assert compare_versions('1.0.0', '2.0.0')! == -1
	assert compare_versions('1.2.3-beta.1', '1.2.3')! == -1
	assert compare_versions('1.0.0-alpha.1', '1.0.0')! == -1
	assert compare_versions('1.0.0-alpha.1', '1.0.0-beta.1')! == -1
	assert compare_versions('1.0.0-rc.1', '1.0.0')! == -1
	assert compare_versions('1.0.0', '1.0.0-rc.1')! == 1
	assert compare_versions('1.0.0-alpha', '1.0.0-alpha.1')! == -1
	assert compare_versions('1.0.0-alpha.1', '1.0.0-alpha.beta')! == -1
	assert compare_versions('1.0.0-alpha.beta', '1.0.0-beta')! == -1
	assert compare_versions('1.0.0-beta', '1.0.0-beta.2')! == -1
	assert compare_versions('1.0.0-beta.2', '1.0.0-beta.11')! == -1
	assert compare_versions('1.0.0-1', '1.0.0-alpha')! == -1
	assert compare_versions('1.0.0+build.1', '1.0.0+build.2')! == 0
	assert check('1.0.0-rc.1', valid_manifest('1.0.0'))!
}

// test_verify_hash_matches covers SHA-256 hex verification with the
// published digest of "abc" and of the empty input.
fn test_verify_hash_matches() {
	assert verify_hash('abc'.bytes(), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
	assert verify_hash('abc'.bytes(), 'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD')
	assert verify_hash([]u8{}, 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')
}

// RFC 8032 section 7.1 TEST 2 key material, reused across signed tests.
const test_seed_hex = '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb'
const test_public_hex = '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c'
const test_key_id = '39f713d0a644253f'

fn trusted_map() map[string]string {
	return {
		test_key_id: test_public_hex
	}
}

fn signed_manifest(version string) UpdateManifest {
	return sign_manifest(valid_manifest(version), test_seed_hex) or { panic(err) }
}

// test_ed25519_rfc8032_known_answer checks the V stdlib against a
// published RFC 8032 vector (TEST 2: one-byte message 0x72).
fn test_ed25519_rfc8032_known_answer() {
	seed := hex.decode(test_seed_hex) or { panic(err) }
	priv := ed25519.new_key_from_seed(seed)
	assert hex.encode(priv.public_key()) == test_public_hex
	msg := hex.decode('72') or { panic(err) }
	sig := hex.decode('92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00') or {
		panic(err)
	}
	assert ed25519.sign(priv, msg) or { panic(err) } == sig
	assert ed25519.verify(priv.public_key(), msg, sig) or { panic(err) }
	assert key_id_for_public_key(test_public_hex) or { panic(err) } == test_key_id
}

// test_canonical_payload_exact pins the ADR byte string.
fn test_canonical_payload_exact() {
	m := UpdateManifest{
		version: '1.2.4'
		url:     'https://example.com/x.zip'
		sha256:  'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD'
		channel: 'stable'
	}
	assert canonical_payload(m) == 'vulpi-update-manifest-v1\nversion=1.2.4\nsha256=ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\nchannel=stable\n'
}

// test_sign_then_verify_round_trip covers the happy signed path.
fn test_sign_then_verify_round_trip() {
	signed := signed_manifest('1.2.4')
	assert signed.key_id == test_key_id
	assert signed.signature != ''
	assert verify_signed('1.2.3', signed, trusted_map(), 'stable')!
	assert check_signed('1.2.3', signed, trusted_map(), 'stable')!
	assert !verify_signed('1.2.4', signed, trusted_map(), 'stable')!
}

// test_verify_signed_rejects_tampered_payload mutates signed fields.
fn test_verify_signed_rejects_tampered_payload() {
	base := signed_manifest('1.2.4')
	tampered := UpdateManifest{
		version:   base.version
		url:       base.url
		sha256:    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
		channel:   base.channel
		key_id:    base.key_id
		signature: base.signature
	}
	verify_signed('1.2.3', tampered, trusted_map(), 'stable') or {
		assert err.msg().contains('signature')
		retitled := UpdateManifest{
			version:   '1.2.5'
			url:       base.url
			sha256:    base.sha256
			channel:   base.channel
			key_id:    base.key_id
			signature: base.signature
		}
		verify_signed('1.2.3', retitled, trusted_map(), 'stable') or {
			assert err.msg().contains('signature')
			return
		}
		assert false, 'expected retitled version to be denied'
	}
	assert false, 'expected tampered sha256 to be denied'
}

// test_verify_signed_rejects_unknown_key covers an untrusted key_id.
fn test_verify_signed_rejects_unknown_key() {
	base := signed_manifest('1.2.4')
	signed := UpdateManifest{
		version:   base.version
		url:       base.url
		sha256:    base.sha256
		channel:   base.channel
		key_id:    '0000000000000000'
		signature: base.signature
	}
	verify_signed('1.2.3', signed, trusted_map(), 'stable') or {
		assert err.msg().contains('unknown key_id')
		return
	}
	assert false, 'expected unknown key to be denied'
}

// test_verify_signed_rejects_wrong_channel covers channel binding.
fn test_verify_signed_rejects_wrong_channel() {
	signed := signed_manifest('1.2.4')
	verify_signed('1.2.3', signed, trusted_map(), 'beta') or {
		assert err.msg().contains('channel')
		return
	}
	assert false, 'expected wrong channel to be denied'
}

// test_verify_signed_rejects_downgrade covers signed anti-rollback.
fn test_verify_signed_rejects_downgrade() {
	signed := signed_manifest('1.2.2')
	verify_signed('1.2.3', signed, trusted_map(), 'stable') or {
		assert err.msg().contains('downgrade')
		return
	}
	assert false, 'expected signed downgrade to be denied'
}

// test_verify_signed_rejects_unsigned covers empty key/signature.
fn test_verify_signed_rejects_unsigned() {
	verify_signed('1.2.3', valid_manifest('1.2.4'), trusted_map(), 'stable') or {
		assert err.msg().contains('key_id')
		return
	}
	assert false, 'expected unsigned manifest to be denied'
}

// test_verify_hash_rejects_mismatch covers wrong, empty, and
// non-hex expected digests.
fn test_verify_hash_rejects_mismatch() {
	assert !verify_hash('abc'.bytes(), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')
	assert !verify_hash('abd'.bytes(), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
	assert !verify_hash('abc'.bytes(), '')
	assert !verify_hash('abc'.bytes(), 'not-hex')
}

struct MockStreamTransport {
	chunks      [][]u8
	status_code int = 200
	fail_msg    string
}

fn (m MockStreamTransport) stream_get(url string, _timeout_ms int, on_chunk ChunkReceiver) !int {
	if !url.starts_with('https://') {
		return error('updater.download: url must use https')
	}
	if m.fail_msg != '' {
		return error(m.fail_msg)
	}
	mut total := i64(0)
	for c in m.chunks {
		total += i64(c.len)
	}
	for c in m.chunks {
		on_chunk(c, total, m.status_code)!
	}
	return m.status_code
}

fn test_download_with_transport_streams_and_verifies_sha256() {
	root := os.join_path(os.temp_dir(), 'vulpi-updater-dl-ok')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	payload := 'hello-vulpi-update-payload'.bytes()
	want := hex.encode(sha256.sum(payload))
	dest := os.join_path(root, 'stage', 'app.bin')
	mut events := []i64{}
	events_ref := &events
	transport := MockStreamTransport{
		chunks: ['hello-'.bytes(), 'vulpi-'.bytes(), 'update-payload'.bytes()]
	}
	res := download_with_transport(DownloadConfig{
		url:             'https://updates.example.com/app.bin'
		expected_sha256: want
		dest_path:       dest
		max_bytes:       1024
		on_progress:     fn [events_ref] (downloaded i64, _total i64) {
			unsafe {
				events_ref << downloaded
			}
		}
	}, transport)!
	assert res.bytes_written == i64(payload.len)
	assert res.sha256 == want
	assert events == [i64(6), 12, 26]
	assert os.read_bytes(dest)! == payload
	assert !os.exists('${dest}.part')
}

fn test_download_with_transport_enforces_max_bytes_and_hash_mismatch() {
	root := os.join_path(os.temp_dir(), 'vulpi-updater-dl-err')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	dest := os.join_path(root, 'app.bin')
	want := hex.encode(sha256.sum('1234567890'.bytes()))
	download_with_transport(DownloadConfig{
		url:             'https://updates.example.com/app.bin'
		expected_sha256: want
		dest_path:       dest
		max_bytes:       5
	}, MockStreamTransport{
		chunks: ['1234'.bytes(), '5678'.bytes()]
	}) or {
		assert err.msg().contains('max_bytes')
		assert !os.exists(dest)
		assert !os.exists('${dest}.part')
		download_with_transport(DownloadConfig{
			url:             'https://updates.example.com/app.bin'
			expected_sha256: want
			dest_path:       dest
			max_bytes:       1024
		}, MockStreamTransport{
			chunks: ['tampered'.bytes()]
		}) or {
			assert err.msg().contains('sha256 mismatch')
			assert !os.exists(dest)
			assert !os.exists('${dest}.part')
			return
		}
		assert false, 'expected sha256 mismatch error'
	}
	assert false, 'expected max_bytes error'
}

fn test_stage_swap_and_crash_rollback_simulation() {
	root := os.join_path(os.temp_dir(), 'vulpi-updater-swap')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	state_dir := os.join_path(root, 'state')
	staging_dir := os.join_path(root, 'staging')
	target := os.join_path(root, 'bin', 'myapp')
	os.mkdir_all(os.dir(target))!
	os.write_file(target, 'old-v1.0.0-binary')!

	new_bytes := 'new-v1.1.0-binary'.bytes()
	new_hash := hex.encode(sha256.sum(new_bytes))
	raw_dl := os.join_path(root, 'dl', 'myapp')
	os.mkdir_all(os.dir(raw_dl))!
	os.write_file_array(raw_dl, new_bytes)!

	staged := stage_update(raw_dl, staging_dir, '1.1.0', new_hash)!
	marker := apply_atomic_swap(staged, target, '1.0.0', state_dir)!
	assert marker.pending_verify
	assert os.read_file(target)! == 'new-v1.1.0-binary'
	assert os.read_file(marker.backup_path)! == 'old-v1.0.0-binary'

	// First launch registers boot attempt (1/1) without rolling back yet.
	r1 := check_and_recover_rollback(state_dir)!
	assert r1.had_pending_marker && !r1.rolled_back

	// Second launch simulates crash before confirm_update_healthy -> auto-rollback!
	r2 := check_and_recover_rollback(state_dir)!
	assert r2.had_pending_marker && r2.rolled_back
	assert r2.restored_version == '1.0.0'
	assert os.read_file(target)! == 'old-v1.0.0-binary'
	assert !os.is_file(os.join_path(state_dir, rollback_marker_file))
}

fn test_stage_swap_and_confirm_healthy_cleans_backup() {
	root := os.join_path(os.temp_dir(), 'vulpi-updater-healthy')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	state_dir := os.join_path(root, 'state')
	staging_dir := os.join_path(root, 'staging')
	app_bundle := os.join_path(root, 'MyApp.app')
	os.mkdir_all(os.join_path(app_bundle, 'Contents', 'MacOS'))!
	os.write_file(os.join_path(app_bundle, 'Contents', 'MacOS', 'myapp'), 'old-app')!

	new_bundle := os.join_path(root, 'dl', 'MyApp.app')
	os.mkdir_all(os.join_path(new_bundle, 'Contents', 'MacOS'))!
	os.write_file(os.join_path(new_bundle, 'Contents', 'MacOS', 'myapp'), 'new-app')!

	staged := stage_update(new_bundle, staging_dir, '2.0.0', 'dir')!
	assert staged.is_bundle
	marker := apply_atomic_swap(staged, app_bundle, '1.0.0', state_dir)!
	r1 := check_and_recover_rollback(state_dir)!
	assert r1.had_pending_marker && !r1.rolled_back
	confirm_update_healthy(state_dir)!
	assert !os.exists(marker.backup_path)
	assert !os.exists(os.join_path(state_dir, rollback_marker_file))
	assert os.read_file(os.join_path(app_bundle, 'Contents', 'MacOS', 'myapp'))! == 'new-app'
}

fn test_build_windows_swap_plan() {
	plan := build_windows_swap_plan('C:\\stage\\app.exe', 'C:\\Program Files\\App\\app.exe',
		'C:\\state', 4242, true)!
	assert plan.script_body.contains('TargetPid = 4242')
	assert plan.script_body.contains('Move-Item -Force')
	assert plan.script_body.contains('Start-Process')
	assert plan.command.contains('powershell')
}

fn test_generate_keypair_and_json_sign_verify() {
	kp := generate_keypair()!
	assert kp.key_id.len == 16
	assert kp.public_key_hex.len == 64
	assert kp.seed_hex.len == 64
	raw := '{"version":"2.0.0","url":"https://example.com/app.tar.gz","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","channel":"stable"}'
	signed_json := sign_manifest_json(raw, kp.seed_hex)!
	trusted := trusted_keys_from_json('{"${kp.key_id}":"${kp.public_key_hex}"}')!
	assert verify_manifest_json('1.9.0', signed_json, trusted, 'stable')!
}

fn test_parse_http_response_headers() {
	code, hdrs := parse_http_response_headers('HTTP/1.1 200 OK\r\nContent-Length: 42\r\nTransfer-Encoding: chunked')!
	assert code == 200
	assert hdrs['content-length'] == '42'
	assert hdrs['transfer-encoding'] == 'chunked'
}

fn test_json_manifest_and_trusted_keys_preserve_dollar_schema() {
	kp := generate_keypair()!
	schema_uri := 'https://vulpi-apps.github.io/schemas/v1/updater.schema.json'
	raw := '{"\$schema":"${schema_uri}","version":"2.1.0","pub_date":"2026-12-01T12:00:00Z","notes":"Schema release","url":"https://example.com/app.tar.gz","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","channel":"stable"}'
	signed_json := sign_manifest_json(raw, kp.seed_hex)!
	assert signed_json.contains(schema_uri)
	assert signed_json.contains('Schema release')
	trusted := trusted_keys_from_json('{"\$schema":"https://vulpi-apps.github.io/schemas/v1/updater.schema.json","${kp.key_id}":"${kp.public_key_hex}"}')!
	assert trusted.len == 1
	assert verify_manifest_json('2.0.0', signed_json, trusted, 'stable')!
}

fn test_json_manifest_signs_and_verifies_platforms_and_requires_top_level_url() {
	kp := generate_keypair()!
	trusted := trusted_keys_from_json('{"${kp.key_id}":"${kp.public_key_hex}"}')!
	// Platforms-only without top-level url/sha256 must fail closed.
	platforms_only := '{"version":"2.2.0","channel":"stable","platforms":{"linux-x86_64":{"url":"https://example.com/app-linux.tar.gz","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}}}'
	mut missing_top := false
	sign_manifest_json(platforms_only, kp.seed_hex) or { missing_top = true }
	assert missing_top

	// Full manifest with platforms signs and verifies all platform entries.
	full := '{"version":"2.2.0","url":"https://example.com/app.tar.gz","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","channel":"stable","platforms":{"linux-x86_64":{"url":"https://example.com/app-linux.tar.gz","sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}}}'
	signed := sign_manifest_json(full, kp.seed_hex)!
	assert verify_manifest_json('2.1.0', signed, trusted, 'stable')!

	// Tampering with a platform entry sha256 must fail verification.
	tampered := signed.replace('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
		'0000000000000000000000000000000000000000000000000000000000000000')
	mut plat_tampered := false
	verify_manifest_json('2.1.0', tampered, trusted, 'stable') or {
		assert err.msg().contains('platform "linux-x86_64"')
		plat_tampered = true
	}
	assert plat_tampered
}

// test_windows_swap_plan_rejects_control_chars verifies L-4 remediation.
fn test_windows_swap_plan_rejects_control_chars() {
	for bad in ['C:\\app\\vulpi.exe\nStart-Process calc', 'C:\\app\\vulpi.exe\rwhoami',
		'C:\\app\\vulpi\0.exe'] {
		mut target_denied := false
		build_windows_swap_plan('C:\\stage\\vulpi.exe', bad, 'C:\\state', 1234, true) or {
			target_denied = true
		}
		assert target_denied, 'expected target_exe rejection for "${bad}"'

		mut staged_denied := false
		build_windows_swap_plan(bad, 'C:\\app\\vulpi.exe', 'C:\\state', 1234, true) or {
			staged_denied = true
		}
		assert staged_denied, 'expected staged_exe rejection for "${bad}"'
	}
}
