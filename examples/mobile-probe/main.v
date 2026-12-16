// Example mobile-probe verifies real WebviewBackend bridge dispatch for
// Android, iOS Simulator, iOS device, and desktop targets.
//
// It serves `vulpi://app/index.html` and `vulpi://app/probe.js` (strict default CSP, no inline script) that invokes:
//   - `os.info` (granted for `vulpi://app`)
//   - `fs.read` (denied by the default deny-by-default PermissionSet)
//   - `probe.done` (granted for `vulpi://app`), printing `MOBILE_PROBE_BRIDGE_OK`
module main

import json2
import os
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.osinfo
import vulpi.runtime

const mobile_probe_html = '<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Vulpi Mobile Probe</title>
</head>
<body>
<h1>Vulpi Mobile Probe</h1>
<pre id="status">probing bridge...</pre>
<script src="/probe.js"></script>
</body>
</html>'

const mobile_probe_js = 'window.addEventListener("load", async function () {
  var out = { granted: null, denied: null };
  try {
    var osInfoRes = await window.__vulpi__.invoke("os.info", {});
    out.granted = (typeof osInfoRes === "string") ? osInfoRes : JSON.stringify(osInfoRes);
  } catch (e) {
    out.granted = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    out.denied = await window.__vulpi__.invoke("fs.read", { path: "/etc/passwd" });
  } catch (e) {
    out.denied = "DENIED:" + (e && e.message ? e.message : String(e));
  }
  var el = document.getElementById("status");
  if (el) {
    el.textContent = JSON.stringify(out);
  }
  try {
    await window.__vulpi__.invoke("probe.done", JSON.stringify(out));
  } catch (_err) {}
});
'

// handle_os_info returns host OS metadata as JSON for the granted probe command.
fn handle_os_info(_msg ipc.Message) !string {
	return json2.encode(osinfo.info())
}

// probe_done records the bridge verification report and prints the probe marker.
fn probe_done(msg ipc.Message) !string {
	decoded := json2.decode[json2.Any](msg.payload) or {
		return error('mobile-probe: invalid probe.done payload: ${err.msg()}')
	}
	report := decoded.as_map()
	granted := (report['granted'] or { json2.Any('') }).str()
	denied := (report['denied'] or { json2.Any('') }).str()
	if granted == '' || granted.starts_with('ERROR:') {
		return error('mobile-probe: expected granted os.info result, got "${granted}"')
	}
	if !denied.starts_with('DENIED:') {
		return error('mobile-probe: expected denied fs.read result, got "${denied}"')
	}
	result_path := os.join_path(os.temp_dir(), 'vulpi-mobile-probe.json')
	os.write_file(result_path, msg.payload) or {}
	// Write directly to fd 1 because V's println on `-os ios` routes via
	// WrappedNSLog (NSLog) rather than fd 1 captured by `simctl --stdout`.
	os.fd_write(1, 'MOBILE_PROBE_BRIDGE_OK\nMOBILE_PROBE_PAYLOAD=${msg.payload}\n')
	println('MOBILE_PROBE_BRIDGE_OK')
	println('MOBILE_PROBE_PAYLOAD=${msg.payload}')
	flush_stdout()
	return 'ok'
}

// main builds and starts the mobile probe WebviewBackend.
fn main() {
	mut perms := capabilities.new_permission_set()
	for cmd in ['os.info', 'probe.done'] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
			scopes:  ['vulpi://app', 'vulpi://']
		})
	}
	mut wb := runtime.new_webview_backend(runtime.WebviewBackendConfig{
		window_name:                'main'
		url:                        'vulpi://app/index.html'
		origin:                     'vulpi://app'
		app_id:                     'dev.vulpi.mobileprobe'
		perms:                      perms
		exit_on_last_window_closed: true
		assets:                     {
			'index.html': mobile_probe_html.bytes()
			'probe.js':   mobile_probe_js.bytes()
		}
	}) or { panic(err) }

	wb.register_command('os.info', handle_os_info)
	wb.register_command('probe.done', probe_done)

	_ = wb.create_window('Vulpi Mobile Probe', 420, 840) or { panic(err) }
	wb.run() or { panic(err) }
}
