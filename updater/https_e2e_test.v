module updater

import crypto.sha256
import encoding.hex
import net
import net.mbedtls
import os
import sync
import time

fn find_openssl_binary() string {
	if os.exists_in_system_path('openssl') {
		return 'openssl'
	}
	$if windows {
		for cand in ['C:\\Program Files\\Git\\usr\\bin\\openssl.exe',
			'C:\\Program Files\\Git\\mingw64\\bin\\openssl.exe',
			'C:\\Program Files\\OpenSSL-Win64\\bin\\openssl.exe'] {
			if os.is_file(cand) {
				return cand
			}
		}
	}
	return ''
}

fn generate_ephemeral_localhost_cert(dir string) !(string, string, string) {
	openssl_bin := find_openssl_binary()
	if openssl_bin == '' {
		return error('openssl not found')
	}
	cert_path := os.join_path(dir, 'localhost.crt')
	key_path := os.join_path(dir, 'localhost.key')
	cfg_path := os.join_path(dir, 'openssl.cnf')
	os.write_file(cfg_path, '[req]\ndistinguished_name=dn\nx509_extensions=v3_req\nprompt=no\n[dn]\nCN=127.0.0.1\n[v3_req]\nbasicConstraints=CA:TRUE\nkeyUsage=digitalSignature,keyEncipherment,keyCertSign\nextendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1,DNS:localhost\n')!
	mut p := os.new_process(openssl_bin)
	p.set_args(['req', '-x509', '-newkey', 'rsa:2048', '-keyout', key_path, '-out', cert_path,
		'-days', '2', '-nodes', '-config', cfg_path])
	p.set_redirect_stdio()
	p.wait()
	if p.code != 0 {
		err_out := p.stderr_slurp()
		p.close()
		return error('openssl req failed: ${err_out}')
	}
	p.close()
	cert_pem := os.read_file(cert_path)!
	return cert_path, key_path, cert_pem
}

struct HttpsTestState {
mut:
	mu            sync.Mutex
	stop          bool
	manifest_json string
	artifact_data []u8
}

fn serve_local_https_loop(mut listener mbedtls.SSLListener, mut state HttpsTestState) {
	for {
		state.mu.lock()
		should_stop := state.stop
		state.mu.unlock()
		if should_stop {
			break
		}
		mut conn := listener.accept_with_timeout(100 * time.millisecond) or { continue }
		mut buf := []u8{len: 8192}
		n := conn.read(mut buf) or {
			conn.shutdown() or {}
			continue
		}
		req_text := buf[..n].bytestr()
		first_line := req_text.all_before('\r\n')
		parts := first_line.split(' ')
		path := if parts.len >= 2 { parts[1] } else { '/' }

		state.mu.lock()
		manifest := state.manifest_json
		artifact := state.artifact_data.clone()
		state.mu.unlock()

		if path.ends_with('/latest.json') || path == '/latest.json' {
			resp := 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${manifest.len}\r\nConnection: close\r\n\r\n${manifest}'
			conn.write_string(resp) or {}
		} else if path == '/releases/1.0.1/app.bin' {
			header := 'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: ${artifact.len}\r\nConnection: close\r\n\r\n'
			mut wire := header.bytes()
			wire << artifact
			conn.write(wire) or {}
		} else {
			resp := 'HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nnot found'
			conn.write_string(resp) or {}
		}
		conn.shutdown() or {}
	}
}

// test_updater_https_e2e_1_0_0_to_1_0_1 exercises a complete 1.0.0 -> 1.0.1
// update against a live local HTTPS (TLS) server using `NetUpdaterTransport`
// with TLS certificate validation enabled, config loaded from `vulpi.config.json`,
// atomic swap, rollback on failed health check, and healthy confirmation.
fn test_updater_https_e2e_1_0_0_to_1_0_1() ! {
	root := os.join_path(os.temp_dir(), 'vulpi-updater-https-e2e-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or {} }

	cert_path, key_path, cert_pem := generate_ephemeral_localhost_cert(root) or {
		// Fail loudly on CI where openssl is always installed.
		return error('failed to generate ephemeral TLS cert: ${err.msg()}')
	}

	mut probe_ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := probe_ln.addr()!.port()!
	probe_ln.close()!
	assert port > 0
	mut listener := mbedtls.new_ssl_listener('127.0.0.1:${port}', mbedtls.SSLConnectConfig{
		cert:     cert_path
		cert_key: key_path
	})!

	kp := generate_keypair()!
	v100_bytes := 'VULPI_APP_BINARY_VERSION_1_0_0'.bytes()
	v101_bytes := 'VULPI_APP_BINARY_VERSION_1_0_1_HTTPS_VERIFIED'.bytes()
	v101_sha := hex.encode(sha256.sum(v101_bytes))
	plat := current_platform()
	arch := current_arch()
	now := time.now().unix()

	raw_manifest := '{"version":"1.0.1","url":"https://127.0.0.1:${port}/releases/1.0.1/app.bin","sha256":"${v101_sha}","channel":"stable","platform":"${plat}","arch":"${arch}","notes":"HTTPS E2E release"}'
	signed_manifest := sign_manifest_json_with(raw_manifest, kp.seed_hex,
		format_version: manifest_format_v2
		now:            now - 15
		ttl_sec:        3600
	)!

	mut state := &HttpsTestState{
		manifest_json: signed_manifest
		artifact_data: v101_bytes
	}
	server_thread := spawn serve_local_https_loop(mut listener, mut state)
	defer {
		state.mu.lock()
		state.stop = true
		state.mu.unlock()
		server_thread.wait()
		listener.shutdown() or {}
	}

	// Build UpdaterConfig from vulpi.config.json (proving the config section takes effect).
	vulpi_cfg_json := '{
		"name": "vulpi-e2e",
		"version": "1.0.0",
		"updater": {
			"active": true,
			"channel": "stable",
			"endpoints": ["https://127.0.0.1:${port}/{{target}}/{{arch}}/{{current_version}}/latest.json"],
			"pubkey": "${kp.public_key_hex}",
			"auto_check": true,
			"dialog": false
		}
	}'
	parsed_cfg := config_from_vulpi_json(vulpi_cfg_json, '')!
	target_exe := os.join_path(root, 'install', 'vulpi-app')
	os.mkdir_all(os.dir(target_exe))!
	os.write_file(target_exe, v100_bytes.bytestr())!
	stage_dir := os.join_path(root, 'stage')
	state_dir := os.join_path(root, 'state')

	cfg := UpdaterConfig{
		...parsed_cfg
		staging_dir:             stage_dir
		state_dir:               state_dir
		target_path:             target_exe
		install_format_override: InstallFormatInfo{
			format:         .standalone_binary
			strategy:       'atomic_swap'
			self_updatable: true
			install_root:   target_exe
			reason:         'standalone binary'
		}
	}
	transport := NetUpdaterTransport{
		verify_ca_pem: cert_pem
	}
	mut u := new_updater_with_transport(cfg, transport)!

	// 1. Check over real HTTPS with TLS certificate verification.
	avail := u.check()!
	assert avail.available
	assert avail.current_version == '1.0.0'
	assert avail.version == '1.0.1'
	assert avail.notes == 'HTTPS E2E release'

	// 2. Download and install 1.0.1 over real HTTPS.
	mut saw_finished := false
	fin_ptr := &saw_finished
	res := u.download_and_install(avail, fn [fin_ptr] (ev UpdateProgressEvent) {
		if ev.event == 'finished' {
			unsafe {
				*fin_ptr = true
			}
		}
	})!
	assert saw_finished
	assert res.installed
	assert res.version == '1.0.1'
	assert os.read_bytes(target_exe)! == v101_bytes

	// 3. Simulate boot failure -> rollback to 1.0.0.
	first_boot := u.check_startup_rollback()!
	assert first_boot.had_pending_marker && !first_boot.rolled_back
	second_boot := u.check_startup_rollback()!
	assert second_boot.had_pending_marker && second_boot.rolled_back
	assert second_boot.restored_version == '1.0.0'
	assert os.read_bytes(target_exe)! == v100_bytes

	// 4. Re-install and confirm healthy -> clears rollback marker and backup.
	res2 := u.download_and_install(avail, none)!
	assert res2.installed
	_ = u.check_startup_rollback()!
	u.confirm_healthy()!
	assert os.read_bytes(target_exe)! == v101_bytes
	assert !os.exists(os.join_path(state_dir, rollback_marker_file))
}
