// Per-frame origin extraction, bridge origin verification, navigation
// policy enforcement, WebKit content rule list helpers, Linux per-frame
// token sealing, and Content-Security-Policy helpers for vulpi.webview.
module webview

import crypto.rand
import encoding.hex
import json2
import net.urllib

// default_csp_header is the default Content-Security-Policy applied to
// `vulpi://app/` documents when no explicit `Config.csp` is set, and injected
// (as a `<meta http-equiv>` policy) into documents served from an origin listed
// in `Config.trusted_origins`.
//
// Scripts are restricted to same-origin files: inline `<script>` blocks and
// inline event handlers are blocked. Apps that need an inline script should
// move it to a same-origin file, or set `Config.csp` to a policy carrying a
// per-response nonce/hash. Styles still allow `'unsafe-inline'` because many
// UI toolkits inject `style` attributes at runtime.
pub const default_csp_header = "default-src 'self' vulpi:; script-src 'self' vulpi:; style-src 'self' 'unsafe-inline' vulpi:; img-src 'self' data: blob: vulpi:; font-src 'self' data: vulpi:; connect-src 'self' vulpi:; object-src 'none'; base-uri 'self' vulpi:; frame-ancestors 'none'"

// legacy_inline_csp_header is the documented opt-out for apps that still rely on
// inline scripts. It matches the previous default and is weaker: any markup
// injection becomes script execution. Opt in explicitly with
// `Config.csp = webview.legacy_inline_csp_header` (or `ProtocolRegistry.set_csp`).
pub const legacy_inline_csp_header = "default-src 'self' vulpi:; script-src 'self' 'unsafe-inline' vulpi:; style-src 'self' 'unsafe-inline' vulpi:; img-src 'self' data: blob: vulpi:; font-src 'self' data: vulpi:; connect-src 'self' vulpi:; object-src 'none'; base-uri 'self' vulpi:; frame-ancestors 'none'"

// default_child_frame_block_rules_json returns a WebKit Content Blocker JSON
// rule list blocking third-party `http(s)://` and `ws(s)://` subresource
// requests from untrusted child frames (`WKContentRuleListStore` /
// `WebKitUserContentFilterStore` / WebView2 resource filter).
pub fn default_child_frame_block_rules_json() string {
	return '[{"trigger":{"url-filter":"^https?://.*","load-type":["third-party"]},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://.*","load-type":["third-party"]},"action":{"type":"block"}}]'
}

// ContentRuleTrigger represents the parsed trigger fields of a WebKit Content
// Blocker JSON entry used for cross-platform validation and WebView2 enforcement.
pub struct ContentRuleTrigger {
pub:
	// url_filter is the regex/prefix filter string (`url-filter`).
	url_filter string @[json: 'url-filter']
	// load_type restricts matching to `first-party` or `third-party` (`load-type`).
	load_type []string @[json: 'load-type']
	// resource_type restricts matching by WebKit resource type (`resource-type`).
	resource_type []string @[json: 'resource-type']
	// if_domain restricts matching to specific target hostnames (`if-domain`).
	if_domain []string @[json: 'if-domain']
	// unless_domain excludes specific target hostnames (`unless-domain`).
	unless_domain []string @[json: 'unless-domain']
	// if_top_url restricts matching to specific top-frame URL prefixes (`if-top-url`).
	if_top_url []string @[json: 'if-top-url']
	// unless_top_url excludes specific top-frame URL prefixes (`unless-top-url`).
	unless_top_url []string @[json: 'unless-top-url']
}

// ContentRuleAction represents the action object of a WebKit Content Blocker rule.
pub struct ContentRuleAction {
pub:
	// kind is the action type (`block`, `block-cookies`, `ignore-previous-rules`).
	kind string @[json: 'type']
}

// ContentRule represents one parsed WebKit Content Blocker rule entry.
pub struct ContentRule {
pub:
	// trigger specifies when the rule fires.
	trigger ContentRuleTrigger
	// action specifies the action to take when `trigger` matches.
	action ContentRuleAction
}

// parse_content_rules parses and validates a WebKit Content Blocker JSON array.
pub fn parse_content_rules(rules_json string) ![]ContentRule {
	trimmed := rules_json.trim_space()
	if trimmed == '' {
		return []ContentRule{}
	}
	rules := json2.decode_standard[[]ContentRule](trimmed) or {
		return error('webview.origin: invalid content_rules_json: ${err.msg()}')
	}
	for rule in rules {
		if rule.trigger.url_filter.trim_space() == '' {
			return error('webview.origin: content rule missing trigger.url-filter')
		}
		if rule.action.kind.trim_space() == '' {
			return error('webview.origin: content rule missing action.type')
		}
	}
	return rules
}

// is_request_blocked_by_rules evaluates parsed WebKit Content Blocker rules for
// a target URL, resource type (`document`, `script`, `raw`, etc.), and top-frame URL.
pub fn is_request_blocked_by_rules(rules_json string, target_url string, resource_type string, top_url string) bool {
	rules := parse_content_rules(rules_json) or { return false }
	if rules.len == 0 {
		return false
	}
	mut blocked := false
	target_lower := target_url.trim_space().to_lower()
	res_lower := resource_type.trim_space().to_lower()
	top_lower := top_url.trim_space().to_lower()
	target_host := extract_host_only(target_lower)
	top_origin := extract_origin(top_lower)
	target_origin := extract_origin(target_lower)
	is_third_party := top_origin != '' && target_origin != '' && top_origin != target_origin

	for rule in rules {
		if !content_url_filter_matches(rule.trigger.url_filter, target_lower) {
			continue
		}
		if rule.trigger.load_type.len > 0 {
			lt := if is_third_party { 'third-party' } else { 'first-party' }
			if lt !in rule.trigger.load_type {
				continue
			}
		}
		if rule.trigger.resource_type.len > 0 && res_lower != '' {
			if res_lower !in rule.trigger.resource_type {
				continue
			}
		}
		if rule.trigger.if_domain.len > 0 && !domain_list_matches(rule.trigger.if_domain, target_host) {
			continue
		}
		if rule.trigger.unless_domain.len > 0
			&& domain_list_matches(rule.trigger.unless_domain, target_host) {
			continue
		}
		if rule.trigger.if_top_url.len > 0 && !prefix_list_matches(rule.trigger.if_top_url, top_lower) {
			continue
		}
		if rule.trigger.unless_top_url.len > 0
			&& prefix_list_matches(rule.trigger.unless_top_url, top_lower) {
			continue
		}
		if rule.action.kind == 'block' {
			blocked = true
		} else if rule.action.kind == 'ignore-previous-rules' {
			blocked = false
		}
	}
	return blocked
}

fn content_url_filter_matches(filter string, target_lower string) bool {
	f := filter.trim_space().to_lower()
	if f == '.*' || f == '*' {
		return true
	}
	if f == '^https?://' || f == '^https?://.*' {
		return target_lower.starts_with('http://') || target_lower.starts_with('https://')
	}
	if f == '^wss?://' || f == '^wss?://.*' {
		return target_lower.starts_with('ws://') || target_lower.starts_with('wss://')
	}
	clean := f.trim_left('^').trim_right('.*$')
	if clean == '' {
		return true
	}
	if f.starts_with('^') {
		return target_lower.starts_with(clean)
	}
	return target_lower.contains(clean)
}

fn extract_host_only(raw_url string) string {
	parsed := urllib.parse(raw_url) or { return '' }
	return strip_origin_port(parsed.host).to_lower()
}

fn domain_list_matches(patterns []string, host string) bool {
	if host == '' {
		return false
	}
	for pat in patterns {
		p := pat.trim_space().to_lower()
		if p == '' {
			continue
		}
		if p.starts_with('*') {
			suffix := p[1..]
			if host == suffix.trim_left('.') || host.ends_with(suffix) {
				return true
			}
		} else if host == p {
			return true
		}
	}
	return false
}

fn prefix_list_matches(prefixes []string, url string) bool {
	for pref in prefixes {
		p := pref.trim_space().to_lower()
		if p != '' && url.starts_with(p) {
			return true
		}
	}
	return false
}

// LinuxBridgeEnvelope wraps a Linux WebKitGTK script message with a per-view
// non-exportable frame token, JS `window.origin`, frame URL, and top-frame flag.
struct LinuxBridgeEnvelope {
	token     string @[json: '__vulpi_t']
	is_top    bool   @[json: '__vulpi_top']
	url       string @[json: '__vulpi_u']
	js_origin string @[json: '__vulpi_o']
	msg       string @[json: '__vulpi_m']
}

// WindowsBridgeEnvelope wraps a Windows WebView2 script message with a per-view
// non-exportable frame token, JS `window.origin`, frame URL, and top-frame flag.
struct WindowsBridgeEnvelope {
	token     string @[json: '__vulpi_t']
	is_top    bool   @[json: '__vulpi_top']
	url       string @[json: '__vulpi_u']
	js_origin string @[json: '__vulpi_o']
	msg       string @[json: '__vulpi_m']
}

// generate_bridge_frame_token generates a cryptographically random per-view
// hex token used to seal bridge messages against subframe/opaque-origin spoofing.
// Fails closed if the OS CSPRNG is unavailable.
fn generate_bridge_frame_token() !string {
	bytes := rand.bytes(16) or {
		return error('webview.origin: failed generating cryptographic bridge token: ${err.msg()}')
	}
	return hex.encode(bytes)
}

// wrap_windows_bridge_script seals outgoing WebView2 bridge messages with an
// IIFE-private per-view token and frame metadata, refusing to expose the seal
// or `window.webkit` adapter to disallowed subframes or opaque-origin frames
// (such as `<iframe sandbox="allow-scripts" src="vulpi://app/...">`).
pub fn wrap_windows_bridge_script(source string, token string, allow_subframes bool) string {
	if token.trim_space() == '' {
		if allow_subframes {
			return 'window.__vulpi_allow_subframe__=true;\n' + source
		}
		return source
	}
	tok_json := json2.encode(token)
	allow_flag := if allow_subframes { 'true' } else { 'false' }
	prelude := '(function () {
  "use strict";
  var __tok = ' + tok_json + ';
  var __allowSub = ' + allow_flag + ';
  var __isTop = (window === window.top);
  var __frameUrl = String((window.location && window.location.href) || "");
  var __proto = String((window.location && window.location.protocol) || "");
  var __jsOrigin = (typeof window.origin === "string") ? window.origin : "";
  var __isOpaque = (__jsOrigin === "" || __jsOrigin === "null");
  var __isLocalTop = (__isTop && (__proto === "file:" || __frameUrl === "about:blank"));
  var __permitted = (__isTop && (!__isOpaque || __isLocalTop)) || (!__isTop && __allowSub && !__isOpaque);
  if (!__permitted) {
    return;
  }
  var __json = JSON.stringify;
  var __str = String;
  var __topStr = __isTop ? "true" : "false";
  var __cwv = window.chrome && window.chrome.webview;
  var __boundPost = (__cwv && typeof __cwv.postMessage === "function") ? __cwv.postMessage.bind(__cwv) : null;
  var __prefix = "{\\"__vulpi_t\\":" + __json(__str(__tok)) + ",\\"__vulpi_top\\":" + __topStr + ",\\"__vulpi_u\\":" + __json(__str(__frameUrl)) + ",\\"__vulpi_o\\":" + __json(__str(__jsOrigin)) + ",\\"__vulpi_m\\":";
  function __sealedPost(payload) {
    if (!__boundPost) {
      throw new Error("vulpi: vulpi message handler is not available");
    }
    var wrapped = __prefix + __json(__str(payload)) + "}";
    return __boundPost(wrapped);
  }
  try {
    var __wk = Object.freeze({ messageHandlers: Object.freeze({ vulpi: Object.freeze({ postMessage: __sealedPost }) }) });
    Object.defineProperty(window, "webkit", { value: __wk, writable: false, configurable: false });
  } catch (_e) {
    window.webkit = { messageHandlers: { vulpi: { postMessage: __sealedPost } } };
  }
  if (__cwv && typeof __cwv.postMessage === "function") {
    try {
      Object.defineProperty(__cwv, "postMessage", {
        value: __sealedPost,
        writable: false,
        configurable: false
      });
    } catch (_e2) {}
  }
})();
'
	if allow_subframes {
		return prelude + 'window.__vulpi_allow_subframe__=true;\n' + source
	}
	return prelude + source
}

// unwrap_windows_bridge_message validates the per-view `expected_token` on
// Windows WebView2 and rejects unsealed messages, opaque-origin frames
// (`window.origin === "null"` such as `<iframe sandbox="allow-scripts">`),
// and unauthorized subframes.
pub fn unwrap_windows_bridge_message(raw string, expected_token string, source_url string, top_url string, allow_subframe_origins []string) !(string, string) {
	if expected_token.trim_space() == '' {
		return error('webview.origin: missing Windows bridge frame token')
	}
	env := json2.decode_standard[WindowsBridgeEnvelope](raw) or {
		return error('webview.origin: missing Windows bridge frame envelope')
	}
	if env.token == '' || env.token != expected_token {
		return error('webview.origin: invalid or forged frame token')
	}
	js_orig := env.js_origin.trim_space().to_lower()
	native_src := source_url.trim_space()
	native_top := top_url.trim_space()
	if env.is_top {
		top_target := if native_top != '' {
			native_top
		} else if native_src != '' {
			native_src
		} else {
			env.url
		}
		resolved_top := extract_origin(top_target)
		if resolved_top == '' {
			return error('webview.origin: top frame has empty/unsafe origin')
		}
		// An identical native URL already went through extract_origin above.
		if native_src != '' && native_src != top_target {
			src_orig := extract_origin(native_src)
			if src_orig != '' && src_orig != resolved_top {
				return error('webview.origin: source URL origin "${src_orig}" does not match top origin "${resolved_top}"')
			}
		}
		if js_orig == '' || js_orig == 'null' {
			if resolved_top != 'file://' && resolved_top != 'about:blank' {
				return error('webview.origin: opaque top-frame origin denied')
			}
		} else if js_orig != resolved_top {
			return error('webview.origin: top-frame JS origin "${js_orig}" does not match "${resolved_top}"')
		}
		return env.msg, resolved_top
	}
	if allow_subframe_origins.len == 0 {
		return error('webview.origin: subframe bridge call denied')
	}
	if js_orig == '' || js_orig == 'null' {
		return error('webview.origin: opaque subframe origin denied')
	}
	sub_target := if native_src != '' { native_src } else { env.url }
	sub_origin := extract_origin(sub_target)
	if sub_origin == '' || sub_origin == 'about:blank' {
		return error('webview.origin: subframe has empty/unsafe origin')
	}
	if js_orig != sub_origin {
		return error('webview.origin: subframe JS origin "${js_orig}" does not match "${sub_origin}"')
	}
	return env.msg, sub_origin
}

// wrap_linux_bridge_script seals outgoing `window.webkit.messageHandlers.vulpi`
// messages on Linux WebKitGTK 4.1 with an IIFE-private per-view token and the
// executing frame's `window === window.top` / `location.href` / `window.origin`
// metadata so untrusted or opaque-origin child frames cannot spoof the parent origin.
pub fn wrap_linux_bridge_script(source string, token string) string {
	if token.trim_space() == '' {
		return source
	}
	tok_json := json2.encode(token)
	prelude := '(function () {
  "use strict";
  var __tok = ' + tok_json + ';
  var __str = String;
  var __isTop = (window === window.top);
  var __frameUrl = __str((window.location && window.location.href) || "");
  var __proto = __str((window.location && window.location.protocol) || "");
  var __jsOrigin = (typeof window.origin === "string") ? window.origin : "";
  var __isOpaque = (__jsOrigin === "" || __jsOrigin === "null");
  var __isLocalTop = (__isTop && (__proto === "file:" || __frameUrl === "about:blank"));
  if (__isOpaque && !__isLocalTop) {
    return;
  }
  var __json = JSON.stringify;
  var __topStr = __isTop ? "true" : "false";
  var __handlers = window.webkit && window.webkit.messageHandlers;
  var __orig = __handlers && __handlers.vulpi;
  if (__orig && typeof __orig.postMessage === "function") {
    var __boundPost = __orig.postMessage.bind(__orig);
    var __prefix = "{\\"__vulpi_t\\":" + __json(__str(__tok)) + ",\\"__vulpi_top\\":" + __topStr + ",\\"__vulpi_u\\":" + __json(__str(__frameUrl)) + ",\\"__vulpi_o\\":" + __json(__str(__jsOrigin)) + ",\\"__vulpi_m\\":";
    try {
      Object.defineProperty(__orig, "postMessage", {
        value: function (payload) {
          var wrapped = __prefix + __json(__str(payload)) + "}";
          return __boundPost(wrapped);
        },
        writable: false,
        configurable: false
      });
    } catch (_e) {}
    try {
      Object.defineProperty(window, "__vulpi_handler_root__", {
        value: Object.freeze([window.webkit, __handlers, __orig]),
        enumerable: false,
        writable: false,
        configurable: false
      });
    } catch (_e2) {}
  }
})();
'
	return prelude + source
}

// unwrap_linux_bridge_message validates the per-view `expected_token` on Linux,
// rejects opaque-origin sandboxed frames (`window.origin === "null"`), and
// resolves the real sender origin: top-frame messages use `top_frame_uri`
// (read directly from WebKitWebView in C), while opted-in subframe messages use
// the subframe's origin and reject unless listed in `allow_subframe_origins`.
pub fn unwrap_linux_bridge_message(raw string, expected_token string, top_frame_uri string, allow_subframe_origins []string) !(string, string) {
	if expected_token.trim_space() == '' {
		return raw, extract_origin(top_frame_uri)
	}
	env := json2.decode_standard[LinuxBridgeEnvelope](raw) or {
		return error('webview.origin: missing Linux bridge frame envelope')
	}
	if env.token == '' || env.token != expected_token {
		return error('webview.origin: invalid or forged frame token')
	}
	js_orig := env.js_origin.trim_space().to_lower()
	if env.is_top {
		resolved_top := extract_origin(top_frame_uri)
		if resolved_top == '' {
			return error('webview.origin: top frame has empty/unsafe origin')
		}
		if js_orig == '' || js_orig == 'null' {
			if resolved_top != 'file://' && resolved_top != 'about:blank' {
				return error('webview.origin: opaque top-frame origin denied')
			}
		} else if js_orig != resolved_top {
			return error('webview.origin: top-frame JS origin "${js_orig}" does not match "${resolved_top}"')
		}
		return env.msg, resolved_top
	}
	if allow_subframe_origins.len == 0 {
		return error('webview.origin: subframe bridge call denied')
	}
	if js_orig == '' || js_orig == 'null' {
		return error('webview.origin: opaque subframe origin denied')
	}
	sub_origin := extract_origin(env.url)
	if sub_origin == '' || sub_origin == 'about:blank' {
		return error('webview.origin: subframe has empty/unsafe origin')
	}
	if js_orig != sub_origin {
		return error('webview.origin: subframe JS origin "${js_orig}" does not match "${sub_origin}"')
	}
	return env.msg, sub_origin
}

// extract_origin normalizes a full URL into its security origin string:
//   - `https://example.com:8443/app` -> `https://example.com:8443`
//   - `http://localhost:5173/` -> `http://localhost:5173`
//   - `vulpi://app/index.html` -> `vulpi://app`
//   - `dezapp://localhost/index.html` -> `dezapp://localhost`
//   - `file:///tmp/page.html` -> `file://`
//   - `about:blank` -> `about:blank`
// Dangerous or unparseable URLs (`javascript:`, `data:`, `vbscript:`,
// null bytes, embedded credentials) return `''` (fail closed).
pub fn extract_origin(raw_url string) string {
	trimmed := raw_url.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return ''
	}
	lower := trimmed.to_lower()
	if lower.starts_with('javascript:') || lower.starts_with('data:')
		|| lower.starts_with('vbscript:') {
		return ''
	}
	if lower.starts_with('about:') {
		return 'about:blank'
	}
	if lower.starts_with('file://') {
		return 'file://'
	}
	parsed := urllib.parse(trimmed) or { return '' }
	if has_credentials_in_authority(trimmed) {
		return ''
	}
	scheme := parsed.scheme // urllib.parse already lowercases the scheme.
	host := parsed.host.to_lower()
	if scheme == '' || host == '' || !is_safe_origin_host(host) {
		return ''
	}
	return '${scheme}://${host}'
}

// is_safe_origin_host reports whether a parsed (already percent-decoded)
// host is safe to embed in an origin string. urllib decodes escapes such as
// `%00`, `%2f` and `%40` inside the authority, so the decoded host must be
// re-checked for control characters, whitespace and URL delimiters.
fn is_safe_origin_host(host string) bool {
	for ch in host {
		if ch <= 32 || ch >= 127
			|| ch in [`/`, `\\`, `?`, `#`, `@`, `%`, `^`, u8(96), `{`, `}`, `|`, `<`, `>`, `"`] {
			return false
		}
	}
	return true
}

// is_bridge_origin_allowed verifies that the real per-message `sender_origin`
// reported by the native webview matches the expected `attach_origin` or
// an explicit `allow_subframe_origins` opt-in. Empty `sender_origin` fails
// closed whenever `attach_origin` is non-empty.
pub fn is_bridge_origin_allowed(sender_origin string, attach_origin string, allow_subframe_origins []string) bool {
	sender := sender_origin.trim_space()
	expected := attach_origin.trim_space()
	if expected == '*' {
		return sender != ''
	}
	if sender == '' {
		return expected == ''
	}
	if expected != '' && sender == expected {
		return true
	}
	for opt in allow_subframe_origins {
		allowed := opt.trim_space()
		if allowed == '*' || (allowed != '' && sender == allowed) {
			return true
		}
	}
	return false
}

// is_custom_scheme_allowed reports whether `scheme` is enabled via `cfg.custom_schemes`,
// `cfg.allowed_schemes`, or currently registered on the global `ProtocolRegistry`.
fn is_custom_scheme_allowed(scheme string, cfg Config) bool {
	norm := scheme.trim_space().to_lower()
	if norm == '' {
		return false
	}
	for s in cfg.custom_schemes {
		if s.trim_space().to_lower() == norm {
			return true
		}
	}
	for s in cfg.allowed_schemes {
		if s.trim_space().to_lower() == norm {
			return true
		}
	}
	for s in default_protocol_registry().registered_schemes() {
		if s == norm {
			return true
		}
	}
	return false
}

// check_navigation reports whether top-level navigation to `target_url`
// is allowed under `cfg`.
pub fn check_navigation(target_url string, cfg Config) bool {
	return check_navigation_frame(target_url, cfg, true)
}

// NavFrameKind is what a backend can prove about the frame targeted by a
// navigation action.
pub enum NavFrameKind {
	// unknown means the backend cannot tell the main frame from a sub-frame
	// (for example WebKitGTK, which only reports a frame name for navigations
	// that target a named frame).
	unknown
	main_frame
	sub_frame
}

// NavVerdict is the outcome of `navigation_frame_decision`.
pub enum NavVerdict {
	allow
	deny
	// defer lets the navigation proceed but requires the backend to re-check
	// the resource in the response phase, where the frame kind is reliable.
	defer
}

// navigation_frame_decision resolves `target_url` against `cfg` for a frame
// of kind `kind`. It never guesses: when the frame kind is unknown the URL is
// evaluated as both a main-frame and a sub-frame navigation. It is allowed or
// denied only if both evaluations agree. If they differ the verdict is
// `defer` (the backend must enforce `check_navigation_frame` once the frame
// kind is known), except for `about:` URLs, which have no response phase and
// are denied.
pub fn navigation_frame_decision(target_url string, cfg Config, kind NavFrameKind) NavVerdict {
	match kind {
		.main_frame {
			return if check_navigation_frame(target_url, cfg, true) {
				NavVerdict.allow
			} else {
				NavVerdict.deny
			}
		}
		.sub_frame {
			return if check_navigation_frame(target_url, cfg, false) {
				NavVerdict.allow
			} else {
				NavVerdict.deny
			}
		}
		.unknown {
			as_main := check_navigation_frame(target_url, cfg, true)
			as_sub := check_navigation_frame(target_url, cfg, false)
			if as_main && as_sub {
				return .allow
			}
			if !as_main && !as_sub {
				return .deny
			}
			if target_url.trim_space().to_lower().starts_with('about:') {
				return .deny
			}
			return .defer
		}
	}
}

// check_navigation_frame reports whether navigation to `target_url` in
// main-frame (`is_main_frame == true`) or subframe (`false`) context is
// allowed under `cfg`. Dangerous schemes (`javascript:`, `data:`,
// `vbscript:`), null bytes, embedded credentials, and host `cfg.navigation_filter`
// rejections are denied before `about:blank`, `vulpi://`, or `cfg.custom_schemes`
// checks.
pub fn check_navigation_frame(target_url string, cfg Config, is_main_frame bool) bool {
	trimmed := target_url.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return false
	}
	lower := trimmed.to_lower()
	if lower.starts_with('javascript:') || lower.starts_with('data:')
		|| lower.starts_with('vbscript:') {
		return false
	}
	if has_credentials_in_authority(trimmed) {
		return false
	}
	if cfg.navigation_filter != unsafe { nil } && !cfg.navigation_filter(trimmed, is_main_frame) {
		return false
	}
	if lower == 'about:blank' {
		return true
	}
	parsed := urllib.parse(trimmed) or { return false }
	scheme := parsed.scheme.to_lower()
	if scheme == 'vulpi' {
		host := parsed.host.to_lower()
		return host == 'app' || host == 'localhost' || host == 'ipc-bin'
	}
	if is_custom_scheme_allowed(scheme, cfg) {
		return parsed.host.trim_space() != '' || trimmed.starts_with('${scheme}://')
	}
	if scheme == 'file' {
		if cfg.url.to_lower().starts_with('file://') {
			return true
		}
		return matches_nav_allowlist(trimmed, cfg.navigation_allowlist)
	}
	if scheme == 'http' || scheme == 'https' {
		target_origin := extract_origin(trimmed)
		if target_origin == '' {
			return false
		}
		// Allow initial configured URL and same-origin navigation for dev servers.
		if cfg.url != '' {
			cfg_origin := extract_origin(cfg.url)
			if cfg_origin != '' && target_origin == cfg_origin {
				return true
			}
		}
		if !cfg.allow_remote_navigation {
			return false
		}
		host := strip_origin_port(parsed.host).to_lower()
		is_loopback := host == 'localhost' || host == '127.0.0.1'
		if scheme == 'http' && !cfg.allow_insecure_http && !is_loopback {
			return false
		}
		return matches_nav_allowlist(trimmed, cfg.navigation_allowlist)
			|| matches_nav_allowlist(target_origin, cfg.navigation_allowlist)
	}
	return false
}

// should_allow_popup reports whether a `target=_blank` / new-window request
// to `target_url` should be permitted. External popups are denied by default
// unless `cfg.allow_remote_navigation` is true and `target_url` explicitly
// matches `cfg.navigation_allowlist`.
pub fn should_allow_popup(target_url string, cfg Config) bool {
	trimmed := target_url.trim_space()
	if trimmed == '' {
		return false
	}
	if cfg.navigation_filter != unsafe { nil } && !cfg.navigation_filter(trimmed, false) {
		return false
	}
	if !cfg.allow_remote_navigation {
		return false
	}
	return matches_nav_allowlist(trimmed, cfg.navigation_allowlist)
}

// effective_csp returns `''` when `cfg.csp_disabled` is true, `cfg.csp` if
// non-empty, otherwise `default_csp_header`.
pub fn effective_csp(cfg Config) string {
	if cfg.csp_disabled {
		return ''
	}
	if cfg.csp.trim_space() != '' {
		return cfg.csp.trim_space()
	}
	return default_csp_header
}

// has_credentials_in_authority reports whether `url` embeds `@` in its authority.
fn has_credentials_in_authority(url string) bool {
	idx := url.index('://') or { return false }
	for i in idx + 3 .. url.len {
		match url[i] {
			`@` { return true }
			`/`, `?`, `#` { return false }
			else {}
		}
	}
	return false
}

// strip_origin_port removes `:port` from `host`, preserving IPv6 brackets.
fn strip_origin_port(host string) string {
	trimmed := host.trim_space()
	if trimmed.starts_with('[') {
		if end := trimmed.index(']') {
			return trimmed[..end + 1]
		}
		return trimmed
	}
	if colon := trimmed.last_index(':') {
		return trimmed[..colon]
	}
	return trimmed
}

// matches_nav_allowlist checks if `url` equals or shares a path/origin prefix
// with an entry in `allowlist`.
fn matches_nav_allowlist(url string, allowlist []string) bool {
	for entry in allowlist {
		t := entry.trim_space()
		if t == '' {
			continue
		}
		if url == t {
			return true
		}
		if t.ends_with('/') && url.starts_with(t) {
			return true
		}
		if url.starts_with('${t}/') || url.starts_with('${t}?') {
			return true
		}
	}
	return false
}

// normalize_trusted_origin validates one `Config.trusted_origins` entry and
// returns its canonical `scheme://host[:port]` form. Only `https://` origins
// and loopback `http://` origins (`127.0.0.1`, `localhost`, `[::1]`) are
// accepted; credentials, paths, queries and fragments are rejected.
pub fn normalize_trusted_origin(origin string) !string {
	raw := origin.trim_space()
	if raw == '' {
		return error('webview.origin: empty trusted origin')
	}
	u := urllib.parse(raw) or { return error('webview.origin: invalid trusted origin "${raw}"') }
	scheme := u.scheme.to_lower()
	if scheme != 'http' && scheme != 'https' {
		return error('webview.origin: trusted origin "${raw}" must use http or https')
	}
	if raw.contains('@') {
		return error('webview.origin: trusted origin "${raw}" must not contain credentials')
	}
	if (u.path != '' && u.path != '/') || u.raw_query != '' || u.fragment != ''
		|| raw.contains('?') || raw.contains('#') {
		return error('webview.origin: trusted origin "${raw}" must not contain a path, query or fragment')
	}
	host := strip_origin_port(u.host).to_lower()
	if host == '' {
		return error('webview.origin: trusted origin "${raw}" has no host')
	}
	if scheme == 'http' && host !in ['127.0.0.1', 'localhost', '[::1]'] {
		return error('webview.origin: plain http trusted origin "${raw}" must be loopback')
	}
	return '${scheme}://${u.host.to_lower()}'
}

// effective_trusted_origins returns the validated, de-duplicated
// `cfg.trusted_origins`. Invalid entries are skipped (config validation
// rejects them before a window is created).
pub fn effective_trusted_origins(cfg Config) []string {
	mut out := []string{}
	for entry in cfg.trusted_origins {
		norm := normalize_trusted_origin(entry) or { continue }
		if norm !in out {
			out << norm
		}
	}
	return out
}

// effective_content_rules_json returns `cfg.content_rules_json` when set.
// Otherwise, when `cfg.trusted_origins` is non-empty, it returns
// `default_child_frame_block_rules_json()` so third-party child-frame
// subresources are blocked for apps that load a trusted http(s) origin.
pub fn effective_content_rules_json(cfg Config) string {
	if cfg.content_rules_json.trim_space() != '' {
		return cfg.content_rules_json
	}
	if effective_trusted_origins(cfg).len > 0 {
		return default_child_frame_block_rules_json()
	}
	return ''
}

// trusted_origin_csp_script returns JavaScript that, in the top frame of a
// document whose origin is listed in `cfg.trusted_origins`, installs the
// effective CSP as a `<meta http-equiv="Content-Security-Policy">` element at
// document start. It returns an empty string when no trusted origin is set.
// `frame-ancestors` is dropped because browsers ignore it in meta policies.
pub fn trusted_origin_csp_script(cfg Config) string {
	if cfg.csp_disabled {
		return ''
	}
	csp_policy := effective_csp(cfg)
	if csp_policy == '' {
		return ''
	}
	origins := effective_trusted_origins(cfg)
	if origins.len == 0 {
		return ''
	}
	mut parts := []string{}
	for o in origins {
		parts << json2.encode(o)
	}
	mut directives := []string{}
	for d in csp_policy.split(';') {
		t := d.trim_space()
		if t != '' && !t.to_lower().starts_with('frame-ancestors') {
			directives << t
		}
	}
	csp_json := json2.encode(directives.join('; '))
	return '(function () {
  "use strict";
  if (window !== window.top) { return; }
  var origins = [' +
		parts.join(',') +
		'];
  if (origins.indexOf(String(window.location.origin)) < 0) { return; }
  var csp = ' +
		csp_json +
		';
  function install() {
    var head = document.head;
    if (!head) { return false; }
    var meta = document.createElement("meta");
    meta.httpEquiv = "Content-Security-Policy";
    meta.content = csp;
    head.insertBefore(meta, head.firstChild);
    return true;
  }
  if (!install()) {
    var obs = new MutationObserver(function () {
      if (install()) { obs.disconnect(); }
    });
    obs.observe(document, { childList: true, subtree: true });
  }
})();
'
}

// extract_envelope_id_prefix safely scans the bounded prefix of an oversized
// bridge envelope for `"id":"..."` without parsing the entire payload.
fn extract_envelope_id_prefix(raw string) string {
	limit := if raw.len > 4096 { 4096 } else { raw.len }
	head := raw[..limit]
	idx := head.index('\\"id\\":\\"') or {
		plain_idx := head.index('"id":"') or { return '' }
		start := plain_idx + 6
		mut end := start
		for end < head.len && head[end] != `"` && head[end] != `\\` {
			end++
		}
		return head[start..end]
	}
	start := idx + 8
	mut end := start
	for end < head.len && head[end] != `\\` && head[end] != `"` {
		end++
	}
	return head[start..end]
}
