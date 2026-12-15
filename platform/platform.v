// Module vulpi.platform provides the OS platform abstraction for Vulpi.
//
// It detects the host operating system at compile time and answers
// capability questions with a deny-by-default stance: an unknown OS
// supports nothing, and callers that require a capability receive an
// explicit error instead of a silent fallback.
module platform

// OS identifies an operating system known to Vulpi.
pub enum OS {
	unknown
	linux
	macos
	windows
	android
	ios
}

// RendererKind identifies a rendering backend strategy (ADR 0002).
pub enum RendererKind {
	system_webview
	cef
	mock
}

// RendererCapabilities describes the discovered capabilities of a renderer
// backend on a target operating system (ADR 0002 & ADR 0009).
pub struct RendererCapabilities {
pub:
	// kind identifies the renderer backend family.
	kind RendererKind
	// engine_name is the underlying rendering engine name.
	engine_name string
	// engine_version is the target engine version or `'system'`/`'optional'`.
	engine_version string
	// supports_custom_protocol reports whether `vulpi://` custom URI schemes work.
	supports_custom_protocol bool
	// supports_per_frame_origin reports whether per-message/frame origin checks work.
	supports_per_frame_origin bool
	// supports_devtools reports whether developer tooling can be enabled.
	supports_devtools bool
	// available reports whether this renderer has a live implementation on the OS.
	available bool
}

// Capability identifies a native capability an application may request.
// Capabilities are deny-by-default; see `supports` and `require`.
pub enum Capability {
	webview
	multi_window
	tray
	notifications
	clipboard
	filesystem
	shell
}

// detect returns the operating system selected at compile time via
// `$if android`, `$if ios`, `$if linux`, `$if macos`, or `$if windows`.
// Any other target is reported as `.unknown`.
pub fn detect() OS {
	$if android {
		return .android
	} $else $if ios {
		return .ios
	} $else $if linux {
		return .linux
	} $else $if macos {
		return .macos
	} $else $if windows {
		return .windows
	} $else {
		return .unknown
	}
}

// supports reports whether the detected operating system supports `cap`.
pub fn supports(cap Capability) bool {
	return supports_on(detect(), cap)
}

// supports_on reports whether `os` supports `cap`. It is the testable
// core of `supports`: `.unknown` fails closed, mobile targets (`.android`,
// `.ios`) support `.webview` while desktop-only capabilities (`.multi_window`,
// `.tray`, `.notifications`, `.clipboard`, `.filesystem`, `.shell`) fail closed
// on `platform.supports_on`, and every known desktop OS supports all listed
// capabilities. A true tray result does not guarantee an available desktop tray host.
pub fn supports_on(os OS, cap Capability) bool {
	return match os {
		.linux, .macos, .windows { true }
		.android, .ios { cap == .webview }
		.unknown { false }
	}
}

// require returns an explicit error when the detected operating system
// does not support `cap`.
pub fn require(cap Capability) ! {
	require_on(detect(), cap)!
}

// require_on returns an explicit error when `os` does not support `cap`.
pub fn require_on(os OS, cap Capability) ! {
	if !supports_on(os, cap) {
		return error('vulpi.platform: unsupported capability ${cap} on ${os}')
	}
}

// webview_engine returns the system webview engine for the detected OS.
pub fn webview_engine() !string {
	return webview_engine_for(detect())!
}

// webview_engine_for returns the system webview engine for `os`:
// WebKitGTK 4.1 on Linux, WKWebView on macOS/iOS, WebView2 on Windows,
// and Android WebView on Android. It returns an explicit error for `.unknown`.
pub fn webview_engine_for(os OS) !string {
	return match os {
		.linux { 'WebKitGTK 4.1' }
		.macos { 'WKWebView' }
		.windows { 'WebView2' }
		.android { 'Android WebView' }
		.ios { 'WKWebView' }
		.unknown { return error('vulpi.platform: no system webview for ${os}') }
	}
}

// renderer_capabilities discovers the capabilities of the default
// system webview renderer on the current host OS.
pub fn renderer_capabilities() RendererCapabilities {
	return renderer_capabilities_for(detect(), .system_webview)
}

// renderer_capabilities_for discovers the capabilities of `kind` on `os`.
// Desktop and mobile `system_webview` targets report live capabilities,
// `mock` reports test-double capabilities, `cef` reports an optional
// unimplemented backend, and `.unknown` targets fail closed (`available: false`).
pub fn renderer_capabilities_for(os OS, kind RendererKind) RendererCapabilities {
	return match kind {
		.system_webview {
			match os {
				.linux {
					RendererCapabilities{
						kind:                      .system_webview
						engine_name:               'WebKitGTK'
						engine_version:            '4.1'
						supports_custom_protocol:  true
						supports_per_frame_origin: true
						supports_devtools:         true
						available:                 true
					}
				}
				.macos {
					RendererCapabilities{
						kind:                      .system_webview
						engine_name:               'WKWebView'
						engine_version:            'system'
						supports_custom_protocol:  true
						supports_per_frame_origin: true
						supports_devtools:         true
						available:                 true
					}
				}
				.windows {
					RendererCapabilities{
						kind:                      .system_webview
						engine_name:               'WebView2'
						engine_version:            '1.0.4370.26'
						supports_custom_protocol:  true
						supports_per_frame_origin: true
						supports_devtools:         true
						available:                 true
					}
				}
				.android {
					RendererCapabilities{
						kind:                      .system_webview
						engine_name:               'Android WebView'
						engine_version:            'system'
						supports_custom_protocol:  true
						supports_per_frame_origin: true
						supports_devtools:         true
						available:                 true
					}
				}
				.ios {
					RendererCapabilities{
						kind:                      .system_webview
						engine_name:               'WKWebView'
						engine_version:            'system'
						supports_custom_protocol:  true
						supports_per_frame_origin: true
						supports_devtools:         true
						available:                 true
					}
				}
				.unknown {
					RendererCapabilities{
						kind:        .system_webview
						engine_name: 'none'
					}
				}
			}
		}
		.cef {
			RendererCapabilities{
				kind:           .cef
				engine_name:    'Chromium Embedded Framework'
				engine_version: 'optional'
			}
		}
		.mock {
			RendererCapabilities{
				kind:                      .mock
				engine_name:               'MockRenderer'
				engine_version:            'test'
				supports_custom_protocol:  true
				supports_per_frame_origin: true
				available:                 true
			}
		}
	}
}
