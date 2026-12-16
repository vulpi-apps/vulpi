// Mobile transport contracts for Android (JNI single-method
// JavascriptInterface) and iOS (WKUserContentController UIKit/WKWebView shim)
// and mobile lifecycle event mappings per ADR-0009.
module platform

// MobileLifecycleEvent identifies an Android Activity or iOS UIApplication
// lifecycle callback mapped onto `runtime.App` events without adding extra
// states to `runtime.LifecycleState` (ADR-0009).
pub enum MobileLifecycleEvent {
	on_create
	on_start
	on_resume
	on_pause
	on_stop
	on_destroy
	on_low_memory
}

// mobile_lifecycle_event_from_code decodes a native JNI/ObjC lifecycle code (`0..6`).
pub fn mobile_lifecycle_event_from_code(code int) ?MobileLifecycleEvent {
	return match code {
		0 { MobileLifecycleEvent.on_create }
		1 { MobileLifecycleEvent.on_start }
		2 { MobileLifecycleEvent.on_resume }
		3 { MobileLifecycleEvent.on_pause }
		4 { MobileLifecycleEvent.on_stop }
		5 { MobileLifecycleEvent.on_destroy }
		6 { MobileLifecycleEvent.on_low_memory }
		else { none }
	}
}

// mobile_lifecycle_event_name returns the canonical `runtime.App` event name
// for `event` (`mobile:create`, `mobile:start`, `mobile:resume`, `mobile:pause`,
// `mobile:stop`, `mobile:destroy`, `mobile:low_memory`).
pub fn mobile_lifecycle_event_name(event MobileLifecycleEvent) string {
	return match event {
		.on_create { 'mobile:create' }
		.on_start { 'mobile:start' }
		.on_resume { 'mobile:resume' }
		.on_pause { 'mobile:pause' }
		.on_stop { 'mobile:stop' }
		.on_destroy { 'mobile:destroy' }
		.on_low_memory { 'mobile:low_memory' }
	}
}

// mobile_lifecycle_should_shutdown reports whether `event` triggers `App.shutdown`.
pub fn mobile_lifecycle_should_shutdown(event MobileLifecycleEvent) bool {
	return event == .on_destroy
}

// AndroidJniContract freezes the Android WebView JNI bridge contract (ADR-0009).
pub struct AndroidJniContract {
pub:
	// object_name is the JS global name registered via `addJavascriptInterface`.
	object_name string = 'vulpiAndroid'
	// method_name is the single exposed `@JavascriptInterface` method.
	method_name string = 'postMessage'
	// single_method_only enforces that no additional Java/Kotlin methods are exposed.
	single_method_only bool = true
	// sync_utf8_copy requires JNI to copy UTF-8 string payloads synchronously before returning.
	sync_utf8_copy bool = true
	// native_entry_prefix is the C ABI prefix mirroring desktop shims (`vulpi_android_*`).
	native_entry_prefix string = 'vulpi_android_'
	// bridge_target names the unchanged V bridge dispatcher (`handle_bridge_message`).
	bridge_target string = 'handle_bridge_message'
	// ndk_required marks that linking requires an external Android NDK toolchain.
	ndk_required bool = true
	// device_verified reports whether Android device/emulator tests have executed.
	device_verified bool
}

// IosWkWebViewContract freezes the iOS WKWebView bridge contract (ADR-0009).
pub struct IosWkWebViewContract {
pub:
	// handler_name is the `WKUserContentController` script message handler name.
	handler_name string = 'vulpi'
	// injection_time specifies document-start script injection.
	injection_time string = 'at_document_start'
	// for_main_frame_only restricts bridge injection to top-level frames by default.
	for_main_frame_only bool = true
	// reuses_darwin_shim records that iOS reuses the Darwin Objective-C message handler.
	reuses_darwin_shim bool = true
	// darwin_shim_path is the shared Objective-C shim path in the repository.
	darwin_shim_path string = 'webview/webview_darwin_shim.m'
	// ui_container is the UIKit container hosting `WKWebView`.
	ui_container string = 'UIViewController'
	// xcode_sdk_required marks that linking requires an external Xcode/iOS SDK.
	xcode_sdk_required bool = true
	// device_verified reports whether iOS simulator/device tests have executed.
	device_verified bool
}

// MobileTransportSummary summarizes the mobile bridge contract for `.android`/`.ios`.
pub struct MobileTransportSummary {
pub:
	// os is `.android` or `.ios`.
	os OS
	// engine is the target mobile system webview engine name.
	engine string
	// transport_api is the JS-to-native bridge mechanism.
	transport_api string
	// codegen_scaffolding_only is true when only C-codegen scaffolding exists.
	codegen_scaffolding_only bool
	// device_verified is false until physical/emulator verification runs.
	device_verified bool
}

// android_jni_contract returns the canonical Android JNI bridge contract.
pub fn android_jni_contract() AndroidJniContract {
	return AndroidJniContract{}
}

// validate_android_jni_contract verifies the security invariants of `c`.
pub fn validate_android_jni_contract(c AndroidJniContract) ! {
	if c.object_name.trim_space() == '' {
		return error('vulpi.platform: Android JNI object_name must not be empty')
	}
	if c.method_name != 'postMessage' {
		return error('vulpi.platform: Android JavascriptInterface must expose postMessage only')
	}
	if !c.single_method_only {
		return error('vulpi.platform: Android JavascriptInterface must enforce single_method_only')
	}
	if !c.sync_utf8_copy {
		return error('vulpi.platform: Android JNI bridge must copy UTF-8 payloads synchronously')
	}
	if c.bridge_target != 'handle_bridge_message' {
		return error('vulpi.platform: Android bridge must route into handle_bridge_message')
	}
}

// android_bridge_transport_js builds the reviewed Android transport snippet
// connecting `window.__vulpi__` to the single-method `JavascriptInterface`.
pub fn android_bridge_transport_js(c AndroidJniContract) !string {
	validate_android_jni_contract(c)!
	return '(function(){var iface=window["${c.object_name}"];if(!iface||typeof iface.${c.method_name}!=="function"){throw new Error("vulpi: android bridge unavailable");}return function(msg){iface.${c.method_name}(JSON.stringify(msg));};})()'
}

// ios_wkwebview_contract returns the canonical iOS WKWebView bridge contract.
pub fn ios_wkwebview_contract() IosWkWebViewContract {
	return IosWkWebViewContract{}
}

// validate_ios_wkwebview_contract verifies the security and reuse invariants of `c`.
pub fn validate_ios_wkwebview_contract(c IosWkWebViewContract) ! {
	if c.handler_name != 'vulpi' {
		return error('vulpi.platform: iOS WKUserContentController handler_name must be "vulpi"')
	}
	if !c.for_main_frame_only {
		return error('vulpi.platform: iOS WKUserScript must default to for_main_frame_only')
	}
	if !c.reuses_darwin_shim {
		return error('vulpi.platform: iOS backend must reuse the Darwin WKUserContentController shim')
	}
}

// mobile_transport_summary returns the mobile bridge summary for `.android` or `.ios`.
pub fn mobile_transport_summary(os OS) !MobileTransportSummary {
	return match os {
		.android {
			MobileTransportSummary{
				os:                       .android
				engine:                   webview_engine_for(.android)!
				transport_api:            'JavascriptInterface(vulpiAndroid.postMessage)'
				codegen_scaffolding_only: false
				device_verified:          false
			}
		}
		.ios {
			MobileTransportSummary{
				os:                       .ios
				engine:                   webview_engine_for(.ios)!
				transport_api:            'WKUserContentController(window.webkit.messageHandlers.vulpi)'
				codegen_scaffolding_only: false
				device_verified:          false
			}
		}
		else {
			return error('vulpi.platform: ${os} is not a mobile target')
		}
	}
}

// mobile_back_pressed_event is the bridge event emitted when the Android hardware or gesture back button is pressed.
pub const mobile_back_pressed_event = 'mobile:back_pressed'

// deep_link_new_url_event is the bridge event emitted when a mobile app is launched or re-entered via a custom URL scheme.
pub const deep_link_new_url_event = 'deep-link://new-url'

// MobileStatusBarStyle controls mobile status-bar foreground icon and text brightness.
pub enum MobileStatusBarStyle {
	auto
	light
	dark
}

// MobileStatusBarConfig configures mobile status-bar appearance and safe-area overlay behavior.
pub struct MobileStatusBarConfig {
pub:
	// style controls light/dark foreground appearance (`auto`, `light`, `dark`).
	style MobileStatusBarStyle = .auto
	// background optionally sets a hex color (`#RRGGBB` or `#AARRGGBB`).
	background string
	// overlay keeps web content behind the translucent status bar with safe-area insets.
	overlay bool = true
}

// SafeAreaInsets represents physical display cutout and system-bar insets in CSS pixels.
pub struct SafeAreaInsets {
pub:
	// top is the top safe-area inset in logical CSS pixels.
	top f64
	// right is the right safe-area inset in logical CSS pixels.
	right f64
	// bottom is the bottom safe-area inset in logical CSS pixels.
	bottom f64
	// left is the left safe-area inset in logical CSS pixels.
	left f64
}

// parse_mobile_status_bar_style parses a status-bar style string (`auto`, `light`, `dark`).
pub fn parse_mobile_status_bar_style(raw string) !MobileStatusBarStyle {
	normalized := raw.trim_space().to_lower()
	return match normalized {
		'', 'auto', 'default' { MobileStatusBarStyle.auto }
		'light', 'light_content', 'light-content' { MobileStatusBarStyle.light }
		'dark', 'dark_content', 'dark-content' { MobileStatusBarStyle.dark }
		else { error('vulpi.platform: unsupported status_bar.style "${raw}"') }
	}
}

// is_valid_hex_color returns true when `raw` is empty or `#RGB`/`#RRGGBB`/`#AARRGGBB`.
fn is_valid_hex_color(raw string) bool {
	if raw == '' {
		return true
	}
	if !raw.starts_with('#') {
		return false
	}
	hex := raw[1..]
	if hex.len !in [3, 6, 8] {
		return false
	}
	for ch in hex {
		is_digit := ch >= `0` && ch <= `9`
		is_lower := ch >= `a` && ch <= `f`
		is_upper := ch >= `A` && ch <= `F`
		if !is_digit && !is_lower && !is_upper {
			return false
		}
	}
	return true
}

// validate_mobile_status_bar_config validates mobile status-bar configuration values.
pub fn validate_mobile_status_bar_config(cfg MobileStatusBarConfig) ! {
	if !is_valid_hex_color(cfg.background.trim_space()) {
		return error('vulpi.platform: invalid status_bar.background "${cfg.background}" (expected #RRGGBB or #AARRGGBB)')
	}
}

// safe_area_insets_css returns CSS custom property declarations for the given safe-area insets.
pub fn safe_area_insets_css(insets SafeAreaInsets) string {
	return '--vulpi-safe-area-top:${insets.top}px;--vulpi-safe-area-right:${insets.right}px;--vulpi-safe-area-bottom:${insets.bottom}px;--vulpi-safe-area-left:${insets.left}px;'
}
