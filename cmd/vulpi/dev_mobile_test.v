module main

import crypto.sha256
import net.http
import os

fn test_lan_ipv4_detection_and_host_resolution() {
	ip := detect_lan_ipv4()
	assert ip != ''
	assert ip != '0.0.0.0'
	assert ip.split('.').len == 4

	assert resolve_advertise_host('192.168.1.55', false) == '192.168.1.55'
	assert resolve_advertise_host('0.0.0.0', true) == '127.0.0.1'
	assert resolve_advertise_host('', true) == '127.0.0.1'
	assert resolve_advertise_host('', false) != '0.0.0.0'
}

fn test_mobile_dev_plan_json_requires_no_sdk_or_sockets() {
	root := os.join_path(os.temp_dir(), 'vulpi-dev-mobile-plan-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(root)!
	os.write_file(os.join_path(root, 'v.mod'),
		"Module {\n\tname: 'mobile_demo'\n\tversion: '0.17.0'\n}\n")!
	os.write_file(os.join_path(root, 'main.v'), 'fn main() {}\n')!
	os.write_file(os.join_path(root, 'vulpi.config.json'),
		'{"name":"mobile_demo","version":"0.17.0","mobile":{"bundle_id":"dev.vulpi.mobiledemo"}}')!

	plan := make_mobile_dev_plan(root, 'android', '', 9090, true, false)!
	assert plan.target == 'android'
	assert plan.app_id == 'dev.vulpi.mobiledemo'
	assert plan.host == '127.0.0.1'
	assert plan.port == 9090
	assert plan.install_url == 'http://127.0.0.1:9090/install?token=vulpi-plan'
	assert plan.qr_payload == plan.install_url
	assert plan.qr_ascii.contains('##')
	assert plan.devtools

	js := mobile_dev_plan_json(plan)
	assert js.contains('"command":"dev"')
	assert js.contains('"target":"android"')
	assert js.contains('"plan_only":true')
	assert js.contains('"install_url":"http://127.0.0.1:9090/install?token=vulpi-plan"')
	assert js.contains('"qr_payload":')
	assert js.contains('"qr_ascii":')
}

fn test_mobile_dev_server_android_e2e_and_clean_shutdown() {
	fake_apk := 'PK\x03\x04vulpi-fake-apk-payload-bytes'.bytes()
	want_sha := sha256.hexhash(fake_apk.bytestr())

	mut srv := new_mobile_dev_server(
		target:         'android'
		app_name:       'ProbeApp'
		app_id:         'dev.vulpi.probe'
		version:        '0.17.0'
		bind_host:      '127.0.0.1'
		advertise_host: '127.0.0.1'
		port:           0
		token:          'tok123'
		devtools:       true
		artifact_bytes: fake_apk
	)!
	srv.start()!
	defer {
		srv.stop()
	}

	assert srv.install_url().ends_with('/install?token=tok123')
	assert srv.qr_payload() == srv.install_url()
	qr := qr_encode(srv.qr_payload())!
	assert qr.size >= 21

	// Token enforcement on /install
	bad_resp := http.get('${srv.url()}/install?token=wrong')!
	assert bad_resp.status_code == 403
	missing_resp := http.get('${srv.url()}/install')!
	assert missing_resp.status_code == 403

	// Valid /install
	install_resp := http.get(srv.install_url())!
	assert install_resp.status_code == 200
	assert install_resp.body.contains('/app.apk')
	assert install_resp.body.contains(want_sha)

	// /status.json
	status_resp := http.get('${srv.url()}/status.json')!
	assert status_resp.status_code == 200
	assert status_resp.body.contains('"app_id":"dev.vulpi.probe"')
	assert status_resp.body.contains('"target":"android"')
	assert status_resp.body.contains('"build_seq":1')
	assert status_resp.body.contains('"sha256":"${want_sha}"')

	// /app.apk
	apk_resp := http.get('${srv.url()}/app.apk')!
	assert apk_resp.status_code == 200
	assert (apk_resp.header.get(.content_type) or { '' }).contains('application/vnd.android.package-archive')
	assert (apk_resp.header.get(.content_disposition) or { '' }).contains('attachment;')
	assert apk_resp.body.bytes() == fake_apk
	assert sha256.hexhash(apk_resp.body) == want_sha

	// /manifest.plist returns 404 on Android target
	plist_resp := http.get('${srv.url()}/manifest.plist')!
	assert plist_resp.status_code == 404

	// Live artifact update increments build_seq
	updated := 'PK\x03\x04updated-apk'.bytes()
	srv.update_artifact(updated, 'probe-dev.apk')
	status2 := http.get('${srv.url()}/status.json')!
	assert status2.body.contains('"build_seq":2')
	assert status2.body.contains('"sha256":"${sha256.hexhash(updated.bytestr())}"')
}

fn test_mobile_dev_server_ios_manifest_and_ipa_e2e() {
	fake_ipa := 'PK\x03\x04vulpi-fake-ipa-payload'.bytes()
	mut srv := new_mobile_dev_server(
		target:         'ios'
		app_name:       'IosProbe'
		app_id:         'dev.vulpi.iosprobe'
		version:        '0.17.0'
		bind_host:      '127.0.0.1'
		advertise_host: '127.0.0.1'
		port:           0
		token:          'iostok'
		artifact_bytes: fake_ipa
	)!
	srv.start()!
	defer {
		srv.stop()
	}

	install_resp := http.get(srv.install_url())!
	assert install_resp.status_code == 200
	assert install_resp.body.contains('/app.ipa')
	assert install_resp.body.contains('/manifest.plist')
	assert install_resp.body.contains('HTTPS')

	plist_resp := http.get('${srv.url()}/manifest.plist')!
	assert plist_resp.status_code == 200
	assert (plist_resp.header.get(.content_type) or { '' }).contains('text/xml')
	assert plist_resp.body.contains('<string>software-package</string>')
	assert plist_resp.body.contains('${srv.url()}/app.ipa')
	assert plist_resp.body.contains('dev.vulpi.iosprobe')

	ipa_resp := http.get('${srv.url()}/app.ipa')!
	assert ipa_resp.status_code == 200
	assert (ipa_resp.header.get(.content_type) or { '' }).contains('application/octet-stream')
	assert ipa_resp.body.bytes() == fake_ipa
}
