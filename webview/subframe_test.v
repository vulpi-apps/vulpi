module webview

import time
import vulpi.capabilities
import vulpi.ipc

// Host policy used by the sub-frame tests: `vulpi://app` is main-frame only,
// `frametest://localhost/blocked.html` is never allowed inside a sub-frame.
fn subframe_policy(target_url string, is_main_frame bool) bool {
	if target_url.starts_with('vulpi://app') {
		return is_main_frame
	}
	if target_url == 'frametest://localhost/blocked.html' {
		return is_main_frame
	}
	return true
}

fn subframe_test_cfg() Config {
	return Config{
		url:               'vulpi://app/index.html'
		custom_schemes:    ['frametest']
		navigation_filter: subframe_policy
	}
}

fn test_frame_decision_known_kinds_use_that_kind_only() {
	cfg := subframe_test_cfg()
	assert navigation_frame_decision('vulpi://app/index.html', cfg, .main_frame) == .allow
	assert navigation_frame_decision('vulpi://app/index.html', cfg, .sub_frame) == .deny
	assert navigation_frame_decision('frametest://localhost/blocked.html', cfg, .main_frame) == .allow
	assert navigation_frame_decision('frametest://localhost/blocked.html', cfg, .sub_frame) == .deny
	assert navigation_frame_decision('frametest://localhost/ok.html', cfg, .sub_frame) == .allow
}

fn test_frame_decision_unknown_kind_is_never_assumed_main() {
	cfg := subframe_test_cfg()
	// Allowed only as a main frame: must not be allowed outright (that was the
	// bug), the backend has to enforce it once the frame kind is known.
	assert navigation_frame_decision('vulpi://app/index.html', cfg, .unknown) == .defer
	assert navigation_frame_decision('frametest://localhost/blocked.html', cfg, .unknown) == .defer
	// Agreement in both frame kinds needs no deferral.
	assert navigation_frame_decision('frametest://localhost/ok.html', cfg, .unknown) == .allow
	assert navigation_frame_decision('data:text/html,hi', cfg, .unknown) == .deny
	assert navigation_frame_decision('javascript:alert(1)', cfg, .unknown) == .deny
	assert navigation_frame_decision('', cfg, .unknown) == .deny
}

fn test_frame_decision_unknown_about_url_fails_closed() {
	cfg := Config{
		url:               'vulpi://app/index.html'
		navigation_filter: fn (target_url string, is_main_frame bool) bool {
			return is_main_frame || !target_url.starts_with('about:')
		}
	}
	// `about:` loads have no response phase to defer to.
	assert navigation_frame_decision('about:blank', cfg, .unknown) == .deny
	assert navigation_frame_decision('about:blank', cfg, .main_frame) == .allow
	assert navigation_frame_decision('about:blank', cfg, .sub_frame) == .deny
}

fn test_frame_decision_without_filter_matches_check_navigation() {
	cfg := Config{
		url:            'vulpi://app/index.html'
		custom_schemes: ['frametest']
	}
	assert navigation_frame_decision('frametest://localhost/ok.html', cfg, .unknown) == .allow
	assert navigation_frame_decision('https://evil.example/', cfg, .unknown) == .deny
}

// Live WebKitGTK check: an `<iframe src>` load, which WebKitGTK reports with an
// empty frame name exactly like a top-level load, must reach the host filter as
// `is_main_frame == false`, and a policy-denied sub-frame must not render.
fn test_linux_iframe_navigation_reaches_filter_as_subframe() ! {
	$if linux {
		if !has_display() {
			return
		}
		seen := chan string{cap: 256}
		cfg := Config{
			url:               'vulpi://app/index.html'
			visible:           false
			custom_schemes:    ['frametest']
			navigation_filter: fn [seen] (target_url string, is_main_frame bool) bool {
				_ = seen.try_push('${target_url}|${is_main_frame}')
				return subframe_policy(target_url, is_main_frame)
			}
		}
		mut reg := default_protocol_registry()
		reg.register_scheme_handler('frametest', fn (req ProtocolRequest) !ProtocolResponse {
			// `req.uri` is the full URI; each frame loads its own script so the
			// top page can tell which sub-frames actually rendered.
			is_js := req.uri.ends_with('.js')
			body := match req.uri {
				'frametest://localhost/ok.html' {
					'<!doctype html><script src="ok.js"></script>'
				}
				'frametest://localhost/blocked.html' {
					'<!doctype html><script src="blocked.js"></script>'
				}
				'frametest://localhost/ok.js' {
					'parent.postMessage("ok","*")'
				}
				'frametest://localhost/blocked.js' {
					'parent.postMessage("blocked","*")'
				}
				else {
					'<!doctype html><title>top</title>'
				}
			}
			content_type := if is_js { 'text/javascript' } else { 'text/html; charset=utf-8' }
			return ProtocolResponse{
				status:    200
				mime_type: content_type
				body:      body.bytes()
				headers:   {
					'Content-Type': content_type
				}
			}
		})!
		defer { reg.unregister_scheme_handler('frametest') }
		mut view := new_linux_webview(cfg)!
		defer { view.close() }
		mut router := ipc.new_router()
		report := chan string{cap: 1}
		router.register('report', fn [report] (msg ipc.Message) !string {
			report <- msg.payload
			return ''
		})
		mut perms := capabilities.new_permission_set()
		perms.grant(capabilities.Capability{
			window:  'main'
			command: 'report'
			scopes:  ['vulpi://app']
		})
		view.attach_bridge(mut router, perms, 'main', 'vulpi://app')
		view.load_html('<!doctype html><body>
<iframe src="frametest://localhost/ok.html"></iframe>
<iframe src="frametest://localhost/blocked.html"></iframe>
<script>
const got = [];
addEventListener("message", e => got.push(e.data));
setTimeout(() => window.__vulpi__.invoke("report", got.sort().join(",")), 2500);
</script>')!
		timer := time.new_stopwatch()
		for report.len == 0 && timer.elapsed() < 15 * time.second {
			unsafe { C.g_main_context_iteration(nil, false) }
			time.sleep(time.millisecond)
		}
		assert report.len == 1, 'page never reported'
		reported := <-report
		assert reported == 'ok', 'only the allowed sub-frame may render, got: ${reported}'
		mut log := []string{}
		for seen.len > 0 {
			log << <-seen
		}
		// The last verdict per URL is the response-phase one, made with the
		// real frame kind reported by WebKit.
		assert last_seen(log, 'frametest://localhost/ok.html') == 'frametest://localhost/ok.html|false', log.str()
		assert last_seen(log, 'frametest://localhost/blocked.html') == 'frametest://localhost/blocked.html|false', log.str()

		// A top-level navigation to the same scheme is still a main frame.
		view.navigate('frametest://localhost/top.html')!
		seen_top := time.new_stopwatch()
		mut top_log := []string{}
		for seen_top.elapsed() < 3 * time.second {
			unsafe { C.g_main_context_iteration(nil, false) }
			time.sleep(time.millisecond)
		}
		for seen.len > 0 {
			top_log << <-seen
		}
		assert last_seen(top_log, 'frametest://localhost/top.html') == 'frametest://localhost/top.html|true', top_log.str()
	}
}

fn last_seen(log []string, url string) string {
	mut found := ''
	for entry in log {
		if entry.starts_with(url + '|') {
			found = entry
		}
	}
	return found
}
