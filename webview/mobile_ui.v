// Mobile UI, safe-area insets, status bar, deep-link, and back-button helpers for `vulpi.webview`.
module webview

import sync
import x.json2
import vulpi.platform

// StatusBarStyle controls mobile status-bar foreground text and icon brightness.
pub enum StatusBarStyle {
	auto
	light
	dark
}

// StatusBarConfig configures mobile status-bar styling and edge-to-edge overlay behavior.
pub struct StatusBarConfig {
pub:
	// style controls light/dark foreground appearance (`auto`, `light`, `dark`).
	style StatusBarStyle = .auto
	// background optionally sets a hex color (`#RGB`, `#RRGGBB`, or `#AARRGGBB`).
	background string
	// overlay draws web content edge-to-edge beneath the status bar while exposing safe-area insets.
	overlay bool = true
	// visible shows (`true`) or hides (`false`) the status bar.
	visible bool = true
}

// SafeAreaInsets represents display cutout and system-bar insets in CSS pixels.
pub struct SafeAreaInsets {
pub:
	// top is the top safe-area inset in CSS pixels.
	top f64
	// right is the right safe-area inset in CSS pixels.
	right f64
	// bottom is the bottom safe-area inset in CSS pixels.
	bottom f64
	// left is the left safe-area inset in CSS pixels.
	left f64
}

// StatusBarHost is an optional sub-interface implemented by mobile WebView
// backends that support runtime status-bar styling.
pub interface StatusBarHost {
	// set_status_bar applies `cfg` to the active mobile window/view controller.
	set_status_bar(cfg StatusBarConfig) !
}

// parse_status_bar_style parses `'auto'`, `'light'`, or `'dark'`.
pub fn parse_status_bar_style(raw string) !StatusBarStyle {
	s := platform.parse_mobile_status_bar_style(raw) or {
		return InvalidConfigError{
			message: err.msg()
		}
	}
	return match s {
		.auto { StatusBarStyle.auto }
		.light { StatusBarStyle.light }
		.dark { StatusBarStyle.dark }
	}
}

// status_bar_style_name returns `'auto'`, `'light'`, or `'dark'`.
pub fn status_bar_style_name(style StatusBarStyle) string {
	return match style {
		.auto { 'auto' }
		.light { 'light' }
		.dark { 'dark' }
	}
}

// status_bar_style_code encodes `StatusBarStyle` as an integer for native FFI (0=auto, 1=light, 2=dark).
pub fn status_bar_style_code(style StatusBarStyle) int {
	return match style {
		.auto { 0 }
		.light { 1 }
		.dark { 2 }
	}
}

// validate_status_bar_config validates `cfg` (hex color syntax, style).
pub fn validate_status_bar_config(cfg StatusBarConfig) ! {
	mapped := platform.MobileStatusBarConfig{
		style:      match cfg.style {
			.auto { .auto }
			.light { .light }
			.dark { .dark }
		}
		background: cfg.background
		overlay:    cfg.overlay
	}
	platform.validate_mobile_status_bar_config(mapped) or {
		return InvalidConfigError{
			message: err.msg()
		}
	}
}

// parse_hex_color_argb parses `#RGB`, `#RRGGBB`, or `#AARRGGBB` into an ARGB u32.
// Returns `none` when `raw` is empty.
pub fn parse_hex_color_argb(raw string) !u32 {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return InvalidConfigError{
			message: 'webview: status_bar.background is empty'
		}
	}
	if !trimmed.starts_with('#') {
		return InvalidConfigError{
			message: 'webview: invalid hex color "${raw}"'
		}
	}
	hex := trimmed[1..]
	mut full := ''
	if hex.len == 3 {
		full = 'FF${hex[0..1]}${hex[0..1]}${hex[1..2]}${hex[1..2]}${hex[2..3]}${hex[2..3]}'
	} else if hex.len == 6 {
		full = 'FF${hex}'
	} else if hex.len == 8 {
		full = hex
	} else {
		return InvalidConfigError{
			message: 'webview: invalid hex color length "${raw}"'
		}
	}
	mut val := u32(0)
	for ch in full {
		mut nibble := u32(0)
		if ch >= `0` && ch <= `9` {
			nibble = u32(ch - `0`)
		} else if ch >= `a` && ch <= `f` {
			nibble = u32(ch - `a` + 10)
		} else if ch >= `A` && ch <= `F` {
			nibble = u32(ch - `A` + 10)
		} else {
			return InvalidConfigError{
				message: 'webview: invalid hex digit in "${raw}"'
			}
		}
		val = (val << 4) | nibble
	}
	return val
}

// set_view_status_bar validates `cfg` and applies it to `view` if it implements `StatusBarHost`.
pub fn set_view_status_bar(view WebView, cfg StatusBarConfig) ! {
	validate_status_bar_config(cfg)!
	if view is StatusBarHost {
		view.set_status_bar(cfg)!
		return
	}
	return UnsupportedError{
		message: 'webview: backend does not implement StatusBarHost'
	}
}

// safe_area_css_js generates deterministic JS setting `--vulpi-safe-area-{top,right,bottom,left}`
// custom CSS properties on `document.documentElement`.
pub fn safe_area_css_js(insets SafeAreaInsets) string {
	top := if insets.top < 0 { 0.0 } else { insets.top }
	right := if insets.right < 0 { 0.0 } else { insets.right }
	bottom := if insets.bottom < 0 { 0.0 } else { insets.bottom }
	left := if insets.left < 0 { 0.0 } else { insets.left }
	return '(function(){try{var s=document&&document.documentElement&&document.documentElement.style;if(!s)return;s.setProperty("--vulpi-safe-area-top","${top:.2f}px");s.setProperty("--vulpi-safe-area-right","${right:.2f}px");s.setProperty("--vulpi-safe-area-bottom","${bottom:.2f}px");s.setProperty("--vulpi-safe-area-left","${left:.2f}px");}catch(_e){}})();'
}

// viewport_fit_cover_js generates deterministic JS ensuring `<meta name="viewport">`
// exists and includes `viewport-fit=cover` so `env(safe-area-inset-*)` activates.
pub fn viewport_fit_cover_js() string {
	return '(function(){try{var d=document;if(!d||!d.head)return;var m=d.querySelector("meta[name=\\"viewport\\"]");if(!m){m=d.createElement("meta");m.name="viewport";m.content="width=device-width, initial-scale=1.0, viewport-fit=cover";d.head.appendChild(m);return;}var c=String(m.content||"");if(c.indexOf("viewport-fit=cover")===-1){m.content=(c.length>0?c+", ":"")+"viewport-fit=cover";}}catch(_e){}})();'
}

// validate_mobile_deep_link_url validates an incoming mobile deep-link URL, rejecting
// dangerous schemes and enforcing `allowed_schemes` when provided.
pub fn validate_mobile_deep_link_url(raw_url string, allowed_schemes []string) !string {
	trimmed := raw_url.trim_space()
	if trimmed == '' {
		return InvalidConfigError{
			message: 'webview: empty mobile deep-link URL'
		}
	}
	if trimmed.len > 4096 || trimmed.contains('\r') || trimmed.contains('\n') || trimmed.contains('\0') {
		return InvalidConfigError{
			message: 'webview: invalid characters or length in deep-link URL'
		}
	}
	colon := trimmed.index(':') or {
		return InvalidConfigError{
			message: 'webview: deep-link URL missing scheme'
		}
	}
	scheme := trimmed[..colon].to_lower()
	if !is_valid_custom_scheme(scheme) && scheme !in ['http', 'https'] {
		return InvalidConfigError{
			message: 'webview: invalid deep-link scheme "${scheme}"'
		}
	}
	if scheme in ['javascript', 'vbscript', 'data', 'blob', 'file', 'about'] {
		return InvalidConfigError{
			message: 'webview: blocked deep-link scheme "${scheme}"'
		}
	}
	if allowed_schemes.len > 0 {
		mut matched := false
		for s in allowed_schemes {
			if s.trim_space().to_lower() == scheme {
				matched = true
				break
			}
		}
		if !matched {
			return InvalidConfigError{
				message: 'webview: deep-link scheme "${scheme}" is not in url_schemes'
			}
		}
	}
	return trimmed
}

struct MobileDeepLinkPayload {
	url string
}

struct MobileViewTarget {
	view            voidptr
	eval_fn         fn (voidptr, string) = unsafe { nil }
	allowed_schemes []string
}

struct MobileEventRegistry {
mut:
	mu                 sync.Mutex
	targets            map[u64]MobileViewTarget
	pending_deep_links []string
	last_deep_link     string
}

const g_mobile_events = &MobileEventRegistry{}

// register_mobile_view_target registers an active mobile view handle for deep-link delivery.
pub fn register_mobile_view_target(view_id u64, view voidptr, eval_fn fn (voidptr, string), allowed_schemes []string) {
	if view_id == 0 || view == unsafe { nil } || eval_fn == unsafe { nil } {
		return
	}
	mut reg := unsafe { g_mobile_events }
	reg.mu.lock()
	reg.targets[view_id] = MobileViewTarget{
		view:            view
		eval_fn:         eval_fn
		allowed_schemes: allowed_schemes.clone()
	}
	reg.mu.unlock()
}

// unregister_mobile_view_target removes a closed mobile view handle from deep-link delivery.
pub fn unregister_mobile_view_target(view_id u64) {
	mut reg := unsafe { g_mobile_events }
	reg.mu.lock()
	reg.targets.delete(view_id)
	reg.mu.unlock()
}

// dispatch_mobile_deep_link validates and emits `deep-link://new-url` to active mobile views,
// or queues it for cold-start flush when no active view is registered yet.
pub fn dispatch_mobile_deep_link(raw_url string) bool {
	mut reg := unsafe { g_mobile_events }
	reg.mu.lock()
	mut targets := []MobileViewTarget{}
	for _, t in reg.targets {
		targets << t
	}
	if targets.len == 0 {
		cleaned := validate_mobile_deep_link_url(raw_url, []string{}) or {
			reg.mu.unlock()
			return false
		}
		reg.last_deep_link = cleaned
		if reg.pending_deep_links.len < 32 {
			reg.pending_deep_links << cleaned
		}
		reg.mu.unlock()
		return true
	}
	reg.mu.unlock()

	mut delivered := false
	for t in targets {
		cleaned := validate_mobile_deep_link_url(raw_url, t.allowed_schemes) or { continue }
		reg.mu.lock()
		reg.last_deep_link = cleaned
		reg.mu.unlock()
		payload := json2.encode(MobileDeepLinkPayload{
			url: cleaned
		})
		script := bridge_emit_script(platform.deep_link_new_url_event, payload)
		t.eval_fn(t.view, script)
		delivered = true
	}
	return delivered
}

// flush_pending_mobile_deep_links delivers any queued cold-start deep links to `view_id`.
pub fn flush_pending_mobile_deep_links(view_id u64) int {
	mut reg := unsafe { g_mobile_events }
	reg.mu.lock()
	target := reg.targets[view_id] or {
		reg.mu.unlock()
		return 0
	}
	pending := reg.pending_deep_links.clone()
	reg.pending_deep_links.clear()
	reg.mu.unlock()

	mut sent := 0
	for raw in pending {
		cleaned := validate_mobile_deep_link_url(raw, target.allowed_schemes) or { continue }
		payload := json2.encode(MobileDeepLinkPayload{
			url: cleaned
		})
		script := bridge_emit_script(platform.deep_link_new_url_event, payload)
		target.eval_fn(target.view, script)
		sent++
	}
	return sent
}

// last_mobile_deep_link returns the most recently accepted mobile deep-link URL.
pub fn last_mobile_deep_link() string {
	mut reg := unsafe { g_mobile_events }
	reg.mu.lock()
	url := reg.last_deep_link
	reg.mu.unlock()
	return url
}

// clear_mobile_deep_link_state resets queued and last deep-link state (primarily for tests).
pub fn clear_mobile_deep_link_state() {
	mut reg := unsafe { g_mobile_events }
	reg.mu.lock()
	reg.targets.clear()
	reg.pending_deep_links.clear()
	reg.last_deep_link = ''
	reg.mu.unlock()
}
