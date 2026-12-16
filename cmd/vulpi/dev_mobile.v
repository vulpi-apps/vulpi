// Mobile development LAN HTTP server, cross-platform LAN IPv4 detection,
// QR-code install flow, and live-rebuild loop for Android and iOS targets.
module main

import crypto.rand as crand
import crypto.sha256
import encoding.hex
import net
import net.http
import net.urllib
import os
import sync
import time
import vulpi.bundler

// MobileDevPlan is the pure, testable plan for `vulpi dev --target <android|ios|ios-sim>`.
pub struct MobileDevPlan {
pub:
	// command is the subcommand name (`dev`).
	command string = 'dev'
	// target is `android`, `ios`, or `ios-sim`.
	target string
	// project_dir is the absolute project directory.
	project_dir string
	// project_name is the identifier-safe project name.
	project_name string
	// app_id is the resolved reverse-DNS application identifier.
	app_id string
	// version is the project version string.
	version string
	// host is the advertised LAN/loopback host (never `0.0.0.0`).
	host string
	// port is the configured port (or `8787` placeholder in plan-only mode).
	port int = 8787
	// token is the session token protecting `/install`.
	token string
	// install_url is `http://<host>:<port>/install?token=<token>`.
	install_url string
	// qr_payload is the string encoded into the terminal QR matrix.
	qr_payload string
	// qr_ascii is the pure-ASCII QR rendering for plan-only inspection.
	qr_ascii string
	// devtools enables webview developer tools when true.
	devtools bool
	// no_qr suppresses terminal QR output in live mode.
	no_qr bool
}

// MobileDevServerConfig configures `MobileDevServer` decoupled from NDK/Xcode.
pub struct MobileDevServerConfig {
pub:
	// target is `android`, `ios`, or `ios-sim`.
	target string = 'android'
	// app_name is the human-readable application name.
	app_name string = 'Vulpi'
	// app_id is the reverse-DNS bundle/application identifier.
	app_id string = 'dev.vulpi.app'
	// version is the semantic application version.
	version string = '0.1.0'
	// bind_host is the TCP bind address (`127.0.0.1` in tests or `0.0.0.0` in LAN dev).
	bind_host string = '0.0.0.0'
	// advertise_host is the host placed into `install_url()` / `qr_payload()`.
	advertise_host string
	// port is the TCP listen port (`0` for ephemeral OS-assigned port).
	port int
	// token is the session token checked by `GET /install?token=<t>`.
	token string
	// devtools records whether webview devtools are active.
	devtools bool
	// artifact_path optionally points to a built `.apk` or `.ipa` file.
	artifact_path string
	// artifact_bytes optionally provides raw `.apk`/`.ipa` bytes in memory.
	artifact_bytes []u8
}

struct MobileDevState {
mut:
	target         string
	app_name       string
	app_id         string
	version        string
	token          string
	devtools       bool
	build_seq      int    = 1
	asset_seq      int    = 1
	reload_reason  string = 'initial'
	sha256         string
	artifact_bytes []u8
	artifact_name  string
	base_url       string
}

struct MobileDevHandler {
mut:
	mu    &sync.RwMutex = sync.new_rwmutex()
	state &MobileDevState
}

// MobileDevServer serves `/`, `/install?token=<t>`, `/events`, `/app.apk`,
// `/app.ipa`, `/manifest.plist`, and `/status.json` over pure-V `net.http.Server`.
pub struct MobileDevServer {
pub mut:
	// cfg holds the initial server configuration.
	cfg MobileDevServerConfig
mut:
	state          &MobileDevState
	handler        &MobileDevHandler
	server         &http.Server = unsafe { nil }
	worker         thread
	running        bool
	bound_port     int
	advertise_host string
}

// detect_lan_ipv4 resolves the host's outbound LAN IPv4 address using a
// non-sending UDP socket connect (`192.0.2.1:9`) + `getsockname()`, falling
// back cleanly to `127.0.0.1` offline or in sandboxed CI environments.
pub fn detect_lan_ipv4() string {
	mut conn := net.dial_udp('192.0.2.1:9') or { return '127.0.0.1' }
	defer {
		conn.close() or {}
	}
	addr := conn.sock.address() or { return '127.0.0.1' }
	if addr.family() != .ip {
		return '127.0.0.1'
	}
	ip := addr.str().all_before_last(':').trim_space()
	if ip == '' || ip == '0.0.0.0' || ip.starts_with('<') {
		return '127.0.0.1'
	}
	return ip
}

// resolve_advertise_host normalizes `explicit_host` for URLs/QR payloads,
// falling back to `detect_lan_ipv4()` (or `127.0.0.1` in deterministic mode)
// and never returning `0.0.0.0`.
pub fn resolve_advertise_host(explicit_host string, deterministic bool) string {
	trimmed := explicit_host.trim_space()
	if trimmed != '' && trimmed != '0.0.0.0' {
		return trimmed
	}
	if deterministic {
		return '127.0.0.1'
	}
	detected := detect_lan_ipv4()
	if detected == '' || detected == '0.0.0.0' {
		return '127.0.0.1'
	}
	return detected
}

// generate_dev_token returns a short URL-safe random hex token for `/install`.
pub fn generate_dev_token() string {
	mut buf := []u8{len: 12}
	crand.read(mut buf) or { return 'vulpi-dev-token' }
	return hex.encode(buf)
}

// make_mobile_dev_plan builds a deterministic `MobileDevPlan` without opening
// sockets or requiring Android NDK / Xcode SDKs.
pub fn make_mobile_dev_plan(dir string, target string, explicit_host string, explicit_port int, devtools bool, no_qr bool) !MobileDevPlan {
	if target !in ['android', 'ios', 'ios-sim'] {
		return error('unknown mobile dev target "${target}" (want android, ios, or ios-sim)')
	}
	abs_dir, name, cfg, _ := resolve_project_details(dir)!
	app_id := if cfg.mobile.bundle_id != '' {
		cfg.mobile.bundle_id
	} else if cfg.app_id != '' {
		cfg.app_id
	} else {
		'dev.vulpi.${name.to_lower()}'
	}
	version := if cfg.version != '' { cfg.version } else { '0.1.0' }
	host := resolve_advertise_host(explicit_host, true)
	port := if explicit_port > 0 { explicit_port } else { 8787 }
	token := 'vulpi-plan'
	install_url := 'http://${host}:${port}/install?token=${token}'
	qr := qr_encode(install_url)!
	qr_ascii := qr_terminal_ascii(qr)
	return MobileDevPlan{
		target:       target
		project_dir:  abs_dir
		project_name: name
		app_id:       app_id
		version:      version
		host:         host
		port:         port
		token:        token
		install_url:  install_url
		qr_payload:   install_url
		qr_ascii:     qr_ascii
		devtools:     devtools
		no_qr:        no_qr
	}
}

// mobile_dev_plan_json renders a `MobileDevPlan` as deterministic plan-only JSON.
pub fn mobile_dev_plan_json(plan MobileDevPlan) string {
	return '{"command":"dev","target":"${json_escape(plan.target)}","project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","app_id":"${json_escape(plan.app_id)}","version":"${json_escape(plan.version)}","host":"${json_escape(plan.host)}","port":${plan.port},"install_url":"${json_escape(plan.install_url)}","qr_payload":"${json_escape(plan.qr_payload)}","qr_ascii":"${json_escape(plan.qr_ascii)}","devtools":${plan.devtools},"no_qr":${plan.no_qr},"plan_only":true}'
}

// new_mobile_dev_server constructs a `MobileDevServer` from `cfg`.
pub fn new_mobile_dev_server(cfg MobileDevServerConfig) !&MobileDevServer {
	if cfg.target !in ['android', 'ios', 'ios-sim'] {
		return error('unsupported mobile dev server target: ${cfg.target}')
	}
	mut bytes := cfg.artifact_bytes.clone()
	mut art_name := if cfg.target == 'android' {
		'${cfg.app_name}.apk'
	} else {
		'${cfg.app_name}.ipa'
	}
	if cfg.artifact_path != '' && os.is_file(cfg.artifact_path) {
		bytes = os.read_bytes(cfg.artifact_path)!
		art_name = os.base(cfg.artifact_path)
	}
	digest := if bytes.len > 0 { sha256.hexhash(bytes.bytestr()) } else { '' }
	token := if cfg.token.trim_space() != '' {
		cfg.token.trim_space()
	} else {
		generate_dev_token()
	}
	adv_host := resolve_advertise_host(cfg.advertise_host, cfg.bind_host == '127.0.0.1')
	state := &MobileDevState{
		target:         cfg.target
		app_name:       cfg.app_name
		app_id:         cfg.app_id
		version:        cfg.version
		token:          token
		devtools:       cfg.devtools
		build_seq:      1
		sha256:         digest
		artifact_bytes: bytes
		artifact_name:  art_name
	}
	handler := &MobileDevHandler{
		state: state
	}
	return &MobileDevServer{
		cfg:            cfg
		state:          state
		handler:        handler
		advertise_host: adv_host
	}
}

// start binds the HTTP server and waits until it is actively listening.
pub fn (mut s MobileDevServer) start() ! {
	if s.running {
		return
	}
	bind_host := if s.cfg.bind_host.trim_space() != '' { s.cfg.bind_host } else { '0.0.0.0' }
	port := if s.cfg.port >= 0 { s.cfg.port } else { 0 }
	mut srv := &http.Server{
		addr:                 '${bind_host}:${port}'
		handler:              s.handler
		accept_timeout:       150 * time.millisecond
		read_timeout:         5 * time.second
		write_timeout:        10 * time.second
		worker_num:           2
		show_startup_message: false
	}
	s.server = srv
	s.worker = spawn srv.listen_and_serve()
	srv.wait_till_running(max_retries: 300, retry_period_ms: 10) or {
		srv.stop()
		s.worker.wait()
		srv.close()
		return error('mobile dev server failed to start on ${bind_host}:${port}: ${err.msg()}')
	}
	actual_port := srv.addr.all_after_last(':').int()
	if actual_port <= 0 {
		srv.stop()
		s.worker.wait()
		srv.close()
		return error('mobile dev server bound invalid port from "${srv.addr}"')
	}
	s.bound_port = actual_port
	s.running = true
	s.handler.mu.@lock()
	s.state.base_url = s.url()
	s.handler.mu.unlock()
}

// stop shuts down the HTTP server cleanly and joins its listener thread.
pub fn (mut s MobileDevServer) stop() {
	if !s.running {
		return
	}
	s.running = false
	if s.server != unsafe { nil } {
		s.server.stop()
		s.worker.wait()
		s.server.close()
	}
}

// url returns the base HTTP URL (`http://<host>:<port>`).
pub fn (s &MobileDevServer) url() string {
	return 'http://${s.advertise_host}:${s.bound_port}'
}

// install_url returns the tokenized install landing page URL.
pub fn (s &MobileDevServer) install_url() string {
	return '${s.url()}/install?token=${s.state.token}'
}

// qr_payload returns the payload encoded into the QR code (identical to `install_url()`).
pub fn (s &MobileDevServer) qr_payload() string {
	return s.install_url()
}

// update_artifact refreshes the served artifact bytes and increments `build_seq`.
pub fn (mut s MobileDevServer) update_artifact(bytes []u8, filename string) {
	digest := if bytes.len > 0 { sha256.hexhash(bytes.bytestr()) } else { '' }
	s.handler.mu.@lock()
	s.state.artifact_bytes = bytes.clone()
	if filename != '' {
		s.state.artifact_name = filename
	}
	s.state.sha256 = digest
	s.state.build_seq++
	s.state.reload_reason = 'native_rebuild'
	s.handler.mu.unlock()
}

// notify_asset_reload increments `asset_seq` and updates `reload_reason`
// so connected `/events` SSE and `/status.json` clients trigger a WebView reload.
pub fn (mut s MobileDevServer) notify_asset_reload(reason string) {
	clean_reason := if reason.trim_space() != '' { reason.trim_space() } else { 'asset_change' }
	s.handler.mu.@lock()
	s.state.asset_seq++
	s.state.reload_reason = clean_reason
	s.handler.mu.unlock()
}

// asset_seq returns the current live asset reload sequence counter.
pub fn (mut s MobileDevServer) asset_seq() int {
	s.handler.mu.rlock()
	seq := s.state.asset_seq
	s.handler.mu.runlock()
	return seq
}

// classify_mobile_change inspects snapshot differences between `before` and
// `after` and returns `'none'`, `'assets'`, or `'native'`.
pub fn classify_mobile_change(before map[string]string, after map[string]string, asset_dirs []string) string {
	mut changed := []string{}
	for path, mtime in after {
		if path !in before || before[path] != mtime {
			changed << path
		}
	}
	for path, _ in before {
		if path !in after {
			changed << path
		}
	}
	if changed.len == 0 {
		return 'none'
	}
	mut normalized_dirs := ['dist', 'frontend', 'public', 'assets']
	for d in asset_dirs {
		clean := d.trim_space().trim_right('/')
		if clean != '' && clean !in normalized_dirs {
			normalized_dirs << clean
		}
	}
	for rel in changed {
		norm := rel.replace('\\', '/').trim_left('./')
		mut is_asset := false
		for dir in normalized_dirs {
			if norm == dir || norm.starts_with('${dir}/') {
				is_asset = true
				break
			}
		}
		if !is_asset {
			lower := norm.to_lower()
			if lower.ends_with('.html') || lower.ends_with('.css') || lower.ends_with('.js')
				|| lower.ends_with('.mjs') || lower.ends_with('.svg') {
				is_asset = true
			}
		}
		if !is_asset {
			return 'native'
		}
	}
	return 'assets'
}

// handle serves `/`, `/install`, `/app.apk`, `/app.ipa`, `/manifest.plist`, and `/status.json`.
pub fn (mut h MobileDevHandler) handle(req http.Request) http.Response {
	parsed := urllib.parse(req.url) or {
		return http.new_response(status: .bad_request, body: 'invalid request URL')
	}
	path := if parsed.path == '' { '/' } else { parsed.path }
	query := parsed.query()
	token_param := query.get('token') or { '' }

	h.mu.@lock()
	st := MobileDevState{
		target:         h.state.target
		app_name:       h.state.app_name
		app_id:         h.state.app_id
		version:        h.state.version
		token:          h.state.token
		devtools:       h.state.devtools
		build_seq:      h.state.build_seq
		asset_seq:      h.state.asset_seq
		reload_reason:  h.state.reload_reason
		sha256:         h.state.sha256
		artifact_bytes: h.state.artifact_bytes
		artifact_name:  h.state.artifact_name
		base_url:       h.state.base_url
	}
	h.mu.unlock()

	match path {
		'/' {
			html := render_mobile_root_html(st)
			return http.new_response(
				status: .ok
				header: http.new_header(key: .content_type, value: 'text/html; charset=utf-8')
				body:   html
			)
		}
		'/install' {
			if st.token != '' && token_param != st.token {
				return http.new_response(
					status: .forbidden
					header: http.new_header(key: .content_type, value: 'text/plain; charset=utf-8')
					body:   'forbidden: invalid or missing install token'
				)
			}
			html := render_mobile_install_html(st)
			return http.new_response(
				status: .ok
				header: http.new_header(key: .content_type, value: 'text/html; charset=utf-8')
				body:   html
			)
		}
		'/status.json' {
			body := '{"app_id":"${json_escape(st.app_id)}","version":"${json_escape(st.version)}","target":"${json_escape(st.target)}","build_seq":${st.build_seq},"asset_seq":${st.asset_seq},"reload_reason":"${json_escape(st.reload_reason)}","sha256":"${json_escape(st.sha256)}","devtools":${st.devtools}}'
			return http.new_response(
				status: .ok
				header: http.new_header(
					key:   .content_type
					value: 'application/json; charset=utf-8'
				)
				body:   body
			)
		}
		'/events' {
			ev_json := '{"build_seq":${st.build_seq},"asset_seq":${st.asset_seq},"reason":"${json_escape(st.reload_reason)}","target":"${json_escape(st.target)}"}'
			sse_body := 'id: ${st.build_seq}:${st.asset_seq}\nevent: reload\nretry: 1500\ndata: ${ev_json}\n\n'
			mut hdr := http.new_header(
				key:   .content_type
				value: 'text/event-stream; charset=utf-8'
			)
			hdr.add(.cache_control, 'no-cache')
			return http.new_response(
				status: .ok
				header: hdr
				body:   sse_body
			)
		}
		'/app.apk' {
			if st.target != 'android' || st.artifact_bytes.len == 0 {
				return http.new_response(
					status: .not_found
					header: http.new_header(key: .content_type, value: 'text/plain; charset=utf-8')
					body:   'APK artifact not available'
				)
			}
			mut hdr := http.new_header(
				key:   .content_type
				value: 'application/vnd.android.package-archive'
			)
			hdr.add(.content_disposition, 'attachment; filename="${st.artifact_name}"')
			hdr.add(.content_length, '${st.artifact_bytes.len}')
			return http.new_response(
				status: .ok
				header: hdr
				body:   st.artifact_bytes.bytestr()
			)
		}
		'/app.ipa' {
			if st.target !in ['ios', 'ios-sim'] || st.artifact_bytes.len == 0 {
				return http.new_response(
					status: .not_found
					header: http.new_header(key: .content_type, value: 'text/plain; charset=utf-8')
					body:   'IPA artifact not available'
				)
			}
			mut hdr := http.new_header(
				key:   .content_type
				value: 'application/octet-stream'
			)
			hdr.add(.content_disposition, 'attachment; filename="${st.artifact_name}"')
			hdr.add(.content_length, '${st.artifact_bytes.len}')
			return http.new_response(
				status: .ok
				header: hdr
				body:   st.artifact_bytes.bytestr()
			)
		}
		'/manifest.plist' {
			if st.target !in ['ios', 'ios-sim'] {
				return http.new_response(
					status: .not_found
					header: http.new_header(key: .content_type, value: 'text/plain; charset=utf-8')
					body:   'manifest.plist is only available for iOS targets'
				)
			}
			ipa_url := '${st.base_url}/app.ipa'
			plist := bundler.ios_ota_manifest_plist(ipa_url, st.app_id, st.version, st.app_name)
			return http.new_response(
				status: .ok
				header: http.new_header(key: .content_type, value: 'text/xml; charset=utf-8')
				body:   plist
			)
		}
		else {
			return http.new_response(
				status: .not_found
				header: http.new_header(key: .content_type, value: 'text/plain; charset=utf-8')
				body:   'not found'
			)
		}
	}
}

fn html_escape_text(s string) string {
	return s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;').replace('"',
		'&quot;')
}

fn render_mobile_root_html(st MobileDevState) string {
	return '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${html_escape_text(st.app_name)} - Vulpi Mobile Dev</title></head>' +
		'<body style="font-family:system-ui,sans-serif;max-width:560px;margin:2rem auto;padding:1rem">' +
		'<h1>${html_escape_text(st.app_name)}</h1>' +
		'<p>Target: <code>${html_escape_text(st.target)}</code> &middot; Version: <code>${html_escape_text(st.version)}</code> &middot; Build #${st.build_seq}</p>' +
		'<p>Scan the terminal QR code or open the tokenized <code>/install?token=...</code> URL to download.</p>' +
		'</body></html>'
}

fn render_mobile_install_html(st MobileDevState) string {
	action_block := if st.target == 'android' {
		'<p><a href="/app.apk" style="display:inline-block;padding:0.75rem 1.25rem;background:#111;color:#fff;text-decoration:none;border-radius:8px;font-weight:600">Download Android APK (${html_escape_text(st.artifact_name)})</a></p>' +
			'<p style="color:#444;font-size:0.9rem">Or install via USB/emulator: <code>adb install -r ${html_escape_text(st.artifact_name)}</code></p>'
	} else {
		'<p><a href="/app.ipa" style="display:inline-block;padding:0.75rem 1.25rem;background:#111;color:#fff;text-decoration:none;border-radius:8px;font-weight:600">Download iOS .ipa (${html_escape_text(st.artifact_name)})</a></p>' +
			'<p><a href="/manifest.plist">View OTA manifest.plist</a></p>' +
			'<p style="color:#444;font-size:0.9rem"><strong>iOS note:</strong> Apple <code>itms-services://</code> OTA installation requires an HTTPS server with a trusted certificate. On local LAN HTTP, install via Xcode Simulator (<code>xcrun simctl</code>), AltStore/Sideloadly, or Apple Configurator.</p>'
	}
	sha_line := if st.sha256 != '' {
		'<p style="font-size:0.8rem;word-break:break-all;color:#555">SHA-256: <code>${html_escape_text(st.sha256)}</code></p>'
	} else {
		''
	}
	return '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Install ${html_escape_text(st.app_name)}</title></head>' +
		'<body style="font-family:system-ui,sans-serif;max-width:560px;margin:2rem auto;padding:1rem">' +
		'<h1>${html_escape_text(st.app_name)}</h1>' +
		'<p>App ID: <code>${html_escape_text(st.app_id)}</code> &middot; Version: <code>${html_escape_text(st.version)}</code> &middot; Build #<span id="seq">${st.build_seq}</span></p>' +
		'${action_block}${sha_line}' +
		'<script>(function(){var curBuild=${st.build_seq},curAsset=${st.asset_seq};function onData(d){if(d&&(d.build_seq>curBuild||d.asset_seq>curAsset)){location.reload();}}if(typeof EventSource!=="undefined"){try{var es=new EventSource("/events");es.addEventListener("reload",function(ev){try{onData(JSON.parse(ev.data));}catch(_e){}});return;}catch(_err){}}setInterval(function(){fetch("/status.json").then(function(r){return r.json();}).then(onData).catch(function(){});},2500);})();</script>' +
		'</body></html>'
}

// run_mobile_dev_loop builds the mobile target, optionally pushes to `adb` or
// `xcrun simctl`, starts the LAN `MobileDevServer`, renders the terminal QR
// code (unless `no_qr`), and watches source files for live rebuilds.
pub fn run_mobile_dev_loop(plan MobileDevPlan, explicit_host string, explicit_port int) int {
	cfg := load_project_config(plan.project_dir) or { VulpiProjectConfig{} }
	entry_arg := if cfg.entry != '' { cfg.entry } else { '.' }
	mbuild := make_mobile_build_plan_with_version(plan.project_dir, plan.project_name,
		entry_arg, 'dev', plan.target, plan.version) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	println('building ${plan.project_name} for ${plan.target} -> ${mbuild.output}')
	mut artifact_path := build_mobile_artifact(mbuild) or {
		eprintln('error: ${err.msg()}')
		return 1
	}

	// Best-effort local simulator/device push when available
	if plan.target == 'android' {
		maybe_adb_install(artifact_path)
	} else if plan.target == 'ios-sim' {
		maybe_simctl_launch(artifact_path, plan.app_id)
	}

	mut serve_target := plan.target
	mut serve_artifact := artifact_path
	if plan.target == 'ios-sim' && os.is_dir(artifact_path) {
		// Package an `.ipa` alongside for LAN download inspection if desired
		ipa_tmp := os.join_path(os.dir(artifact_path), '${plan.project_name}-${plan.version}-sim.ipa')
		if built_ipa := bundler.package_ios_ipa(artifact_path, ipa_tmp) {
			serve_artifact = built_ipa
		} else {
			serve_artifact = ''
		}
	}

	adv_host := resolve_advertise_host(explicit_host, false)
	mut srv := new_mobile_dev_server(
		target:         serve_target
		app_name:       plan.project_name
		app_id:         plan.app_id
		version:        plan.version
		bind_host:      '0.0.0.0'
		advertise_host: adv_host
		port:           explicit_port
		devtools:       plan.devtools
		artifact_path:  serve_artifact
	) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	srv.start() or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	defer {
		srv.stop()
	}

	println('Vulpi mobile dev server listening at ${srv.url()}')
	println('Install URL: ${srv.install_url()}')
	if !plan.no_qr {
		if qr := qr_encode(srv.qr_payload()) {
			println('')
			print(qr_terminal_unicode(qr))
			println('')
		}
	}
	println('Watching ${plan.project_dir} for changes (Ctrl+C to stop)...')

	mut asset_dirs := ['dist', 'frontend', 'public', 'assets']
	if cfg.dist_dir != '' && cfg.dist_dir !in asset_dirs {
		asset_dirs << cfg.dist_dir
	}
	mut snap := collect_watch_snapshot(plan.project_dir)
	for {
		time.sleep(750 * time.millisecond)
		next_snap := collect_watch_snapshot(plan.project_dir)
		kind := classify_mobile_change(snap, next_snap, asset_dirs)
		if kind == 'assets' {
			snap = next_snap.clone()
			srv.notify_asset_reload('asset_change')
			println('asset change detected; signaling live reload (asset_seq=${srv.asset_seq()})')
		} else if kind == 'native' {
			snap = next_snap.clone()
			println('change detected; rebuilding ${plan.project_name} (${plan.target})...')
			new_artifact := build_mobile_artifact(mbuild) or {
				eprintln('rebuild failed: ${err.msg()}')
				continue
			}
			artifact_path = new_artifact
			if plan.target == 'android' {
				maybe_adb_install(artifact_path)
				maybe_adb_reverse(srv.bound_port)
				if bytes := os.read_bytes(artifact_path) {
					srv.update_artifact(bytes, os.base(artifact_path))
				}
			} else if plan.target == 'ios-sim' {
				maybe_simctl_launch(artifact_path, plan.app_id)
				if os.is_dir(artifact_path) {
					ipa_tmp := os.join_path(os.dir(artifact_path), '${plan.project_name}-${plan.version}-sim.ipa')
					if built_ipa := bundler.package_ios_ipa(artifact_path, ipa_tmp) {
						if bytes := os.read_bytes(built_ipa) {
							srv.update_artifact(bytes, os.base(built_ipa))
						}
					}
				}
			} else if os.is_file(artifact_path) {
				if bytes := os.read_bytes(artifact_path) {
					srv.update_artifact(bytes, os.base(artifact_path))
				}
			}
			println('rebuild complete; install at ${srv.install_url()}')
		}
	}
	return 0
}

fn maybe_adb_install(apk_path string) {
	adb := os.find_abs_path_of_executable('adb') or { return }
	devs := os.exec([adb, 'devices'])
	if devs.exit_code != 0 {
		return
	}
	mut ready := 0
	for line in devs.output.split('\n') {
		trimmed := line.trim_space()
		if trimmed == '' || trimmed.starts_with('List of devices') {
			continue
		}
		if trimmed.ends_with('\tdevice') || trimmed.ends_with(' device') {
			ready++
		}
	}
	if ready == 1 {
		println('adb: installing ${os.base(apk_path)} to attached Android device...')
		res := os.exec([adb, 'install', '-r', apk_path])
		if res.exit_code == 0 {
			println('adb: install succeeded')
		} else {
			eprintln('adb: install failed: ${res.output.trim_space()}')
		}
	} else if ready > 1 {
		println('adb: ${ready} devices attached; scan QR or run `adb -s <serial> install -r ${apk_path}`')
	}
}

fn maybe_adb_reverse(port int) {
	if port <= 0 {
		return
	}
	adb := os.find_abs_path_of_executable('adb') or { return }
	devs := os.exec([adb, 'devices'])
	if devs.exit_code != 0 {
		return
	}
	mut ready := 0
	for line in devs.output.split('\n') {
		trimmed := line.trim_space()
		if trimmed == '' || trimmed.starts_with('List of devices') {
			continue
		}
		if trimmed.ends_with('\tdevice') || trimmed.ends_with(' device') {
			ready++
		}
	}
	if ready == 1 {
		_ = os.exec([adb, 'reverse', 'tcp:${port}', 'tcp:${port}'])
	}
}

fn maybe_simctl_launch(app_path string, bundle_id string) {
	$if !macos {
		return
	}
	xcrun := os.find_abs_path_of_executable('xcrun') or { return }
	res := os.exec([xcrun, 'simctl', 'install', 'booted', app_path])
	if res.exit_code == 0 {
		println('simctl: installed ${os.base(app_path)} on booted iOS Simulator')
		os.exec([xcrun, 'simctl', 'launch', 'booted', bundle_id])
	}
}
