// Compile-time release guard for WebView developer tooling.
//
// Developer tools (the WebKit/WebView2 inspector) must never be reachable in
// a shipped binary, regardless of what the application passes in `Config.debug`
// or which commands it exposes. A build is a "release build" when it is
// compiled with `v -prod` or with `-d vulpi_release`. In a release build:
//
//   - `Config.debug` is ignored (see `effective_debug`),
//   - `open_devtools()` returns an error (see `devtools_allowed`),
//   - the native shims are compiled with `VULPI_RELEASE` defined, which
//     removes every developer-extras / inspector call from the C/ObjC/C++
//     sources, so the capability cannot be re-enabled at runtime.
module webview

import os

$if (prod || vulpi_release ?) && !vulpi_allow_devtools ? {
	#flag -DVULPI_RELEASE=1
}

// release_build reports whether this binary was compiled as a release build
// (`-prod` or `-d vulpi_release`).
pub fn release_build() bool {
	$if prod || vulpi_release ? {
		return true
	}
	return false
}

// devtools_allowed reports whether developer tools may be enabled at all.
// It is false in release builds unless explicitly opted in at compile time
// with `-d vulpi_allow_devtools`.
pub fn devtools_allowed() bool {
	$if vulpi_allow_devtools ? {
		return true
	}
	return !release_build()
}

// automation_allowed reports whether WebDriver automation and test dialog
// overrides are allowed. It is false in release builds unless explicitly
// opted in at compile time with `-d vulpi_allow_automation`.
pub fn automation_allowed() bool {
	$if vulpi_allow_automation ? {
		return true
	}
	return !release_build()
}

fn is_truthy_env(raw string) bool {
	val := raw.trim_space().to_lower()
	return val == '1' || val == 'true' || val == 'yes'
}

// devtools_env_requested reports whether `VULPI_DEVTOOLS` is set to a truthy value.
pub fn devtools_env_requested() bool {
	return is_truthy_env(os.getenv('VULPI_DEVTOOLS'))
}

// effective_debug returns the debug setting that backends must apply:
// the requested value in development builds (or opted-in `-d vulpi_allow_devtools`
// builds), always false in standard release builds.
pub fn effective_debug(requested bool) bool {
	return requested && devtools_allowed()
}

// effective_debug_for_config returns the debug setting that backends must apply
// for `cfg`, honoring `cfg.allow_devtools_release` when devtools are compiled in
// and `VULPI_DEVTOOLS=1` in non-release builds.
pub fn effective_debug_for_config(cfg Config) bool {
	return effective_debug_for_config_with_env(cfg, release_build(), devtools_allowed(),
		os.getenv('VULPI_DEVTOOLS'))
}

fn effective_debug_for_config_with_env(cfg Config, is_release bool, allow_devtools bool, devtools_env string) bool {
	if !allow_devtools {
		return false
	}
	if is_release {
		return cfg.debug || cfg.allow_devtools_release
	}
	return cfg.debug || is_truthy_env(devtools_env)
}

// effective_devtools_shortcut_enabled reports whether the built-in devtools
// shortcut (`Ctrl+Shift+I` / `Cmd+Option+I`) should be active for `cfg`.
pub fn effective_devtools_shortcut_enabled(cfg Config) bool {
	return cfg.devtools_shortcut_enabled && effective_debug_for_config(cfg)
}

// devtools_disabled_error is returned by `open_devtools` in release builds.
fn devtools_disabled_error() IError {
	return BackendError{
		message: 'webview: developer tools are disabled in release builds'
	}
}

// hardened_release_defaults returns a copy of `base` with Vulpi's hardened
// production security profile enabled: DevTools and WebDriver automation off,
// remote navigation / insecure HTTP / subframe bridge injection disabled,
// strict default CSP installed when `base.csp` is empty, `require_sandbox`
// enabled, speculative preconnect and WebRTC disabled, and `engine_policy`
// upgraded from `.warn` to `.refuse` (preserving `.block_remote` if chosen).
pub fn hardened_release_defaults(base Config) Config {
	return Config{
		...base
		debug:                   false
		allow_subframe_origins:  []string{}
		navigation_allowlist:    []string{}
		allow_remote_navigation: false
		allow_insecure_http:     false
		csp:                     if base.csp.trim_space() != '' {
			base.csp
		} else {
			default_csp_header
		}
		automation:              false
		disable_link_preconnect: true
		disable_webrtc:          true
		engine_policy:           if base.engine_policy == .warn {
			EnginePolicy.refuse
		} else {
			base.engine_policy
		}
		require_sandbox:         true
		allow_devtools_release:  false
		csp_disabled:            false
		bridge_main_frame_only:  true
	}
}
