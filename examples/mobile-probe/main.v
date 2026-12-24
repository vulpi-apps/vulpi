// Example mobile-probe verifies real WebviewBackend bridge dispatch, plugin
// registration, safe-area/status-bar CSS, runtime permission gating, and mobile
// deep-link forwarding across Android, iOS Simulator, iOS device, and desktop.
module main

import json2
import os
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.biometrics
import vulpi.plugins.connectivity
import vulpi.plugins.fs
import vulpi.plugins.haptics
import vulpi.plugins.hosts
import vulpi.plugins.osinfo
import vulpi.plugins.power
import vulpi.plugins.share
import vulpi.plugins.storage
import vulpi.runtime
import vulpi.webview

const mobile_probe_html = '<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Vulpi Mobile Probe</title>
</head>
<body>
<h1>Vulpi Mobile Probe</h1>
<pre id="status">probing bridge...</pre>
<script src="/probe.js"></script>
</body>
</html>'

const mobile_probe_js = 'window.addEventListener("load", async function () {
  var out = {
    granted: null,
    denied: null,
    storage: null,
    power: null,
    connectivity: null,
    perm_denied: null,
    status_bar: null,
    haptics: null,
    can_share: null,
    biometrics: null,
    clipboard: null,
    notification: null,
    dialog_grant_rw: null,
    viewport: ""
  };
  if (window.__vulpi__ && typeof window.__vulpi__.listen === "function") {
    window.__vulpi__.listen("deep-link://new-url", function (payload) {
      var u = payload && typeof payload.url === "string" ? payload.url : String(payload || "");
      window.__vulpi__.invoke("probe.deeplink", JSON.stringify({ url: u })).catch(function () {});
    });
  }
  try {
    var osInfoRes = await window.__vulpi__.invoke("os.info", {});
    out.granted = (typeof osInfoRes === "string") ? osInfoRes : JSON.stringify(osInfoRes);
  } catch (e) {
    out.granted = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    await window.__vulpi__.invoke("storage.set", "probe_key\\nprobe_val");
    out.storage = await window.__vulpi__.invoke("storage.get", "probe_key");
  } catch (e) {
    out.storage = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    out.power = await window.__vulpi__.invoke("power.info", {});
  } catch (e) {
    out.power = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    out.connectivity = await window.__vulpi__.invoke("connectivity.info", {});
  } catch (e) {
    out.connectivity = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    var permRes = await window.__vulpi__.invoke("permissions.check", { permission: "camera" });
    var permObj = (typeof permRes === "string") ? JSON.parse(permRes) : permRes;
    out.perm_denied = permObj && permObj.state ? permObj.state : "";
  } catch (e) {
    out.perm_denied = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    out.status_bar = await window.__vulpi__.invoke("window.set_status_bar", { style: "light", background: "#0f172a", overlay: true });
  } catch (e) {
    out.status_bar = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    out.haptics = await window.__vulpi__.invoke("haptics.impact", { style: "light" });
  } catch (e) {
    out.haptics = "UNSUPPORTED:" + (e && e.message ? e.message : String(e));
  }
  try {
    out.can_share = await window.__vulpi__.invoke("share.can_share", {});
  } catch (e) {
    out.can_share = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    out.biometrics = await window.__vulpi__.invoke("biometrics.is_available", {});
  } catch (e) {
    out.biometrics = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    await window.__vulpi__.invoke("clipboard.write_text", { text: "vulpi-mobile-clip-ok" });
    var clipRes = await window.__vulpi__.invoke("clipboard.read_text", {});
    var clipObj = (typeof clipRes === "string") ? JSON.parse(clipRes) : clipRes;
    out.clipboard = (clipObj && clipObj.has_text && clipObj.text === "vulpi-mobile-clip-ok")
      ? "ok" : ("MISMATCH:" + JSON.stringify(clipObj));
  } catch (e) {
    out.clipboard = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    var notifRes = await window.__vulpi__.invoke("notification.show", {
      id: "probe-local-notif",
      title: "Vulpi Mobile Probe",
      body: "Local notification smoke test"
    });
    var notifObj = (typeof notifRes === "string") ? JSON.parse(notifRes) : notifRes;
    out.notification = (notifObj && notifObj.id === "probe-local-notif")
      ? "ok" : ("BAD:" + JSON.stringify(notifObj));
  } catch (e) {
    out.notification = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    var rwRes = await window.__vulpi__.invoke("probe.dialog_grant_rw", {});
    out.dialog_grant_rw = rwRes;
  } catch (e) {
    out.dialog_grant_rw = "ERROR:" + (e && e.message ? e.message : String(e));
  }
  try {
    var meta = document.querySelector("meta[name=\\"viewport\\"]");
    out.viewport = meta ? String(meta.content || "") : "";
  } catch (_e) {}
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

fn emit_probe_line(line string) {
	os.fd_write(1, line + '\n')
	println(line)
	flush_stdout()
}

fn handle_os_info(_msg ipc.Message) !string {
	return json2.encode(osinfo.info())
}

fn handle_power_info(_msg ipc.Message) !string {
	return json2.encode(power.info())
}

fn handle_connectivity_info(_msg ipc.Message) !string {
	return json2.encode(connectivity.info())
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
	emit_probe_line('MOBILE_PROBE_BRIDGE_OK')
	emit_probe_line('MOBILE_PROBE_PAYLOAD=${msg.payload}')
	return 'ok'
}

// probe_deeplink records received deep-link URLs and prints the deep-link marker.
fn probe_deeplink(msg ipc.Message) !string {
	decoded := json2.decode[json2.Any](msg.payload) or {
		return error('mobile-probe: invalid probe.deeplink payload: ${err.msg()}')
	}
	m := decoded.as_map()
	url := (m['url'] or { json2.Any('') }).str()
	if !url.starts_with('vulpiprobe://') {
		return error('mobile-probe: unexpected deep-link url "${url}"')
	}
	dl_path := os.join_path(os.temp_dir(), 'vulpi-mobile-deeplink.json')
	os.write_file(dl_path, msg.payload) or {}
	emit_probe_line('MOBILE_PROBE_DEEPLINK_OK url=${url}')
	return 'ok'
}

// main builds and starts the mobile probe WebviewBackend.
fn main() {
	mut perms := capabilities.new_permission_set()
	for cmd in ['os.info', 'storage.set', 'storage.get', 'power.info', 'connectivity.info',
		'permissions.check', 'window.set_status_bar', 'haptics.impact', 'share.can_share',
		'biometrics.is_available', 'clipboard.write_text', 'clipboard.read_text', 'notification.show',
		'dialog.open', 'dialog.save', 'dialog.message', 'probe.dialog_grant_rw', 'probe.done',
		'probe.deeplink'] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
			scopes:  ['vulpi://app', 'vulpi://']
		})
	}
	dirs := osinfo.standard_dirs()
	probe_root := os.join_path(if dirs.data_dir != '' { dirs.data_dir } else { os.temp_dir() },
		'vulpi-mobile-probe')
	os.mkdir_all(probe_root) or {}
	mut kv := storage.new_store(os.join_path(probe_root, 'storage')) or { storage.Store{} }

	mut wb := runtime.new_webview_backend(runtime.WebviewBackendConfig{
		window_name:                'main'
		url:                        'vulpi://app/index.html'
		origin:                     'vulpi://app'
		app_id:                     'dev.vulpi.mobileprobe'
		perms:                      perms
		exit_on_last_window_closed: true
		url_schemes:                ['vulpiprobe']
		status_bar:                 webview.StatusBarConfig{
			style:      .light
			background: '#0f172a'
			overlay:    true
			visible:    true
		}
		assets:                     {
			'index.html': mobile_probe_html.bytes()
			'probe.js':   mobile_probe_js.bytes()
		}
	}) or { panic(err) }

	mut mob := wb.as_mobile_host()
	wb.register_command('os.info', handle_os_info)
	wb.register_command('power.info', handle_power_info)
	wb.register_command('connectivity.info', handle_connectivity_info)
	wb.register_command('storage.set', fn [mut kv] (msg ipc.Message) !string {
		nl := msg.payload.index('\n') or { return error('storage.set requires key\\nvalue') }
		kv.set(msg.payload[..nl].trim_space(), msg.payload[nl + 1..])!
		return 'ok'
	})
	wb.register_command('storage.get', fn [kv] (msg ipc.Message) !string {
		return kv.get(msg.payload.trim_space())!
	})
	wb.register_command('permissions.check', fn [mut mob] (msg ipc.Message) !string {
		any := json2.decode[json2.Any](msg.payload) or { json2.Any(map[string]json2.Any{}) }
		m := any.as_map()
		perm := (m['permission'] or { json2.Any('camera') }).str()
		return json2.encode(mob.check_os_permission(perm)!)
	})
	wb.register_command('window.set_status_bar', fn [mut mob] (msg ipc.Message) !string {
		inp := json2.decode[hosts.MobileStatusBarInput](msg.payload) or {
			hosts.MobileStatusBarInput{}
		}
		mob.set_status_bar(inp)!
		return 'ok'
	})
	wb.register_command('haptics.impact', fn (msg ipc.Message) !string {
		any := json2.decode[json2.Any](msg.payload) or { json2.Any(map[string]json2.Any{}) }
		m := any.as_map()
		st := haptics.parse_impact_style((m['style'] or { json2.Any('medium') }).str())!
		haptics.impact(st)!
		return '{"ok":true}'
	})
	wb.register_command('share.can_share', fn (_msg ipc.Message) !string {
		return json2.encode({
			'supported': share.can_share()
		})
	})
	wb.register_command('biometrics.is_available', fn (_msg ipc.Message) !string {
		return json2.encode(biometrics.is_available())
	})
	wb.register_command('clipboard.write_text', fn (msg ipc.Message) !string {
		any := json2.decode[json2.Any](msg.payload) or { json2.Any(map[string]json2.Any{}) }
		m := any.as_map()
		text := (m['text'] or { json2.Any('') }).str()
		webview.write_clipboard_text(text)!
		return 'ok'
	})
	wb.register_command('clipboard.read_text', fn (_msg ipc.Message) !string {
		res := webview.read_clipboard_text()!
		return json2.encode(res)
	})
	wb.register_command('notification.show', fn (msg ipc.Message) !string {
		any := json2.decode[json2.Any](msg.payload) or { json2.Any(map[string]json2.Any{}) }
		m := any.as_map()
		mut ticket := webview.show_notification(webview.NotificationOptions{
			id:    (m['id'] or { json2.Any('') }).str()
			title: (m['title'] or { json2.Any('') }).str()
			body:  (m['body'] or { json2.Any('') }).str()
		})!
		nid := ticket.notification_id()
		ticket.close()
		return json2.encode({
			'id': nid
		})
	})
	wb.register_command('dialog.open', fn (msg ipc.Message) !string {
		any := json2.decode[json2.Any](msg.payload) or { json2.Any(map[string]json2.Any{}) }
		m := any.as_map()
		res := webview.pick_path(webview.DialogOptions{
			kind:     .open_file
			title:    (m['title'] or { json2.Any('') }).str()
			multiple: (m['multiple'] or { json2.Any(false) }).bool()
		})!
		return json2.encode(res)
	})
	wb.register_command('dialog.save', fn (msg ipc.Message) !string {
		any := json2.decode[json2.Any](msg.payload) or { json2.Any(map[string]json2.Any{}) }
		m := any.as_map()
		res := webview.pick_path(webview.DialogOptions{
			kind:         .save_file
			title:        (m['title'] or { json2.Any('') }).str()
			default_name: (m['default_name'] or { json2.Any('') }).str()
		})!
		return json2.encode(res)
	})
	wb.register_command('dialog.message', fn (msg ipc.Message) !string {
		any := json2.decode[json2.Any](msg.payload) or { json2.Any(map[string]json2.Any{}) }
		m := any.as_map()
		res := webview.show_message_dialog(webview.MessageDialogOptions{
			title:   (m['title'] or { json2.Any('') }).str()
			message: (m['message'] or { json2.Any('') }).str()
		})!
		return json2.encode(res)
	})
	wb.register_command('probe.dialog_grant_rw', fn [probe_root] (_msg ipc.Message) !string {
		mut grants := capabilities.new_grant_registry()
		doc_path := os.join_path(probe_root, 'picked-doc.txt')
		doc_norm := doc_path.replace('\\', '/')
		file_url := if doc_norm.starts_with('/') {
			'file://${doc_norm}'
		} else {
			'file:///${doc_norm}'
		}
		_ := grants.grant_dialog_paths([file_url], .read_write, 'main', false)!
		content_uri := 'content://com.android.externalstorage.documents/document/primary%3ADocuments%2Fprobe.txt'
		_ := grants.grant_dialog_paths([content_uri], .read_write, 'main', false)!
		if !grants.check(content_uri, .read, 'main') || !grants.check(content_uri, .write, 'main') {
			return error('content:// grant check failed')
		}
		mut mr := fs.new_multi_root_fs(fs.RootConfig{
			app_dir: probe_root
		})
		mr.attach_grants(grants)
		w_scoped, w_rel := mr.resolve_access('', file_url, .write, 'main')!
		w_scoped.write(w_rel, 'granted-mobile-doc-ok')!
		r_scoped, r_rel := mr.resolve_access('', file_url, .read, 'main')!
		got := r_scoped.read(r_rel)!
		if got != 'granted-mobile-doc-ok' {
			return error('unexpected content: ${got}')
		}
		return 'ok'
	})
	wb.register_command('probe.done', probe_done)
	wb.register_command('probe.deeplink', probe_deeplink)

	_ = wb.create_window('Vulpi Mobile Probe', 420, 840) or { panic(err) }
	wb.run() or { panic(err) }
}
