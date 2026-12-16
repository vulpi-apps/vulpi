// Runtime web engine version detection and minimum-version policy.
//
// Vulpi ships no browser engine. The patch level of the engine that renders
// the app therefore depends on the end user's OS or distribution: WebKitGTK
// on Linux, WebView2 on Windows, and the OS-provided WKWebView on macOS.
// Distributions that lag behind upstream security releases leave users on an
// engine with known, fixed vulnerabilities.
//
// This file contains the platform-independent half: the `EngineVersion`
// value, parsing and comparison, the default floors, and the policy
// evaluation used by `create`. The per-platform probes live next to each
// backend (`linux_engine_version`, `windows_engine_version`,
// `darwin_engine_version`).
module webview

// EnginePolicy selects what `create` does when the detected engine is older
// than the configured minimum version.
pub enum EnginePolicy {
	// warn writes a warning to stderr and continues. This is the default.
	warn
	// block_remote keeps loading local content (`vulpi://`, custom schemes,
	// loopback) but disables remote navigation and popups, and rejects a
	// remote initial `url`. Use it for apps that render only bundled content.
	block_remote
	// refuse makes `create` fail with `EngineTooOldError`.
	refuse
}

// EngineVersion describes the web engine backing a WebView.
pub struct EngineVersion {
pub:
	// engine is `webkitgtk`, `webview2`, `wkwebview`, `android_webview`, or `ios_wkwebview`.
	engine string
	// major, minor, micro and patch are the numeric version components.
	// Components absent from the platform version are zero. On macOS the
	// version is the OS version, because WKWebView is updated with the OS.
	major int
	minor int
	micro int
	patch int
	// raw is the version string as reported by the platform.
	raw string
}

// str returns the dotted version without the engine name.
pub fn (v EngineVersion) str() string {
	return '${v.major}.${v.minor}.${v.micro}.${v.patch}'
}

// compare returns -1, 0, or 1 when `v` is older than, equal to, or newer
// than `other`.
pub fn (v EngineVersion) compare(other EngineVersion) int {
	a := [v.major, v.minor, v.micro, v.patch]
	b := [other.major, other.minor, other.micro, other.patch]
	for i in 0 .. 4 {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	return 0
}

// at_least reports whether `v` is the same as or newer than `minimum`.
pub fn (v EngineVersion) at_least(minimum EngineVersion) bool {
	return v.compare(minimum) >= 0
}

// EngineInfo is the engine detection result for the running process.
pub struct EngineInfo {
pub:
	// detected is false when the platform exposes no engine version
	// (Android, iOS, unsupported platforms, or a failed probe).
	detected bool
	// version is the detected engine version; zero when `detected` is false.
	version EngineVersion
}

// EngineTooOldError is returned by `create` when the policy is `refuse` (or
// `block_remote` with a remote initial URL) and the engine is below the
// configured minimum.
pub struct EngineTooOldError {
pub:
	message  string
	detected string
	minimum  string
}

// msg returns the error message.
pub fn (e EngineTooOldError) msg() string {
	return e.message
}

// code returns the stable numeric error code.
pub fn (e EngineTooOldError) code() int {
	return 5
}

// default floors for each engine. They enforce modern, non-EOL security
// baselines while still allowing per-app overrides via `Config.min_engine_version`
// (see docs/SECURITY_POSTURE.md).
const default_min_webkitgtk = '2.46.0'
const default_min_webview2 = '130.0.0.0'
const default_min_wkwebview = '13.0.0'
const default_min_android_webview = '130.0.0.0'
const default_min_ios_wkwebview = '16.0.0'

// default_min_engine_version returns the documented default minimum for
// `engine` (`webkitgtk`, `webview2`, `wkwebview`, `android_webview`, or
// `ios_wkwebview`), or '' for an unknown engine.
pub fn default_min_engine_version(engine string) string {
	return match engine {
		'webkitgtk' { default_min_webkitgtk }
		'webview2' { default_min_webview2 }
		'wkwebview' { default_min_wkwebview }
		'android_webview' { default_min_android_webview }
		'ios_wkwebview' { default_min_ios_wkwebview }
		else { '' }
	}
}

// parse_engine_version parses a dotted numeric version with one to four
// components (`2.54.3`, `131.0.2903.51`). Trailing text after the last digit
// of a component group, such as the channel suffix in `131.0.2903.51 beta`,
// is ignored. It fails when no leading numeric component is present or a
// component exceeds 9 digits.
pub fn parse_engine_version(engine string, raw string) !EngineVersion {
	text := raw.trim_space()
	mut parts := []int{}
	mut cur := ''
	for ch in text {
		if ch >= `0` && ch <= `9` {
			cur += ch.ascii_str()
			if cur.len > 9 {
				return error('webview: engine version component too long in "${raw}"')
			}
			continue
		}
		if ch == `.` && cur != '' && parts.len < 3 {
			parts << cur.int()
			cur = ''
			continue
		}
		break
	}
	if cur != '' {
		parts << cur.int()
	}
	if parts.len == 0 {
		return error('webview: invalid engine version "${raw}"')
	}
	for parts.len < 4 {
		parts << 0
	}
	return EngineVersion{
		engine: engine
		major:  parts[0]
		minor:  parts[1]
		micro:  parts[2]
		patch:  parts[3]
		raw:    text
	}
}

// engine_info probes the platform engine. It is safe to call before `create`
// and from headless processes; it never initialises a display.
pub fn engine_info() EngineInfo {
	v := platform_engine_version() or { return EngineInfo{} }
	return EngineInfo{
		detected: true
		version:  v
	}
}

// effective_min_engine_version resolves `cfg.min_engine_version` for `engine`:
// empty selects the default floor, and `0` (or any all-zero version) disables
// the check.
fn effective_min_engine_version(cfg Config, engine string) !EngineVersion {
	spec := cfg.min_engine_version.trim_space()
	value := if spec == '' { default_min_engine_version(engine) } else { spec }
	return parse_engine_version(engine, value)!
}

// is_remote_http_url reports whether `url` is an http(s) URL that is not
// loopback.
fn is_remote_http_url(url string) bool {
	lower := url.trim_space().to_lower()
	if !lower.starts_with('http://') && !lower.starts_with('https://') {
		return false
	}
	return extract_origin(lower) != '' && !is_loopback_origin(extract_origin(lower))
}

// is_loopback_origin reports whether `origin` is localhost or 127.0.0.1.
fn is_loopback_origin(origin string) bool {
	host := strip_origin_port(origin.all_after('://')).to_lower()
	return host == 'localhost' || host == '127.0.0.1'
}

// apply_engine_policy checks `detected` against the configured minimum and
// returns the Config that `create` must hand to the backend. When the engine
// is new enough, the version is unknown, or the check is disabled, `cfg` is
// returned unchanged. Warnings are returned through `warning` so callers and
// tests control where they are written.
fn apply_engine_policy(cfg Config, info EngineInfo) !(Config, string) {
	if !info.detected {
		return cfg, ''
	}
	minimum := effective_min_engine_version(cfg, info.version.engine) or {
		return InvalidConfigError{
			message: 'webview: invalid min_engine_version "${cfg.min_engine_version}": ${err.msg()}'
		}
	}
	if info.version.at_least(minimum) {
		return cfg, ''
	}
	detail := '${info.version.engine} ${info.version.raw} is older than the configured minimum ${minimum.str()}; update the system web engine to receive security fixes'
	match cfg.engine_policy {
		.warn {
			return cfg, 'webview: warning: ${detail}'
		}
		.refuse {
			return EngineTooOldError{
				message:  'webview: refusing to start: ${detail}'
				detected: info.version.raw
				minimum:  minimum.str()
			}
		}
		.block_remote {
			if is_remote_http_url(cfg.url) {
				return EngineTooOldError{
					message:  'webview: refusing to load remote url: ${detail}'
					detected: info.version.raw
					minimum:  minimum.str()
				}
			}
			restricted := Config{
				...cfg
				allow_remote_navigation: false
				navigation_allowlist:    []string{}
			}
			return restricted, 'webview: warning: remote content disabled: ${detail}'
		}
	}
}

// platform_engine_version dispatches to the backend probe for this platform.
// Unsupported platforms expose no engine version.
fn platform_engine_version() ?EngineVersion {
	$if android {
		return android_engine_version()
	} $else $if ios {
		return ios_engine_version()
	} $else $if linux {
		return linux_engine_version()
	} $else $if windows {
		return windows_engine_version()
	} $else $if darwin {
		return darwin_engine_version()
	} $else {
		return none
	}
}
