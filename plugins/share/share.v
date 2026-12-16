// Module vulpi.plugins.share provides native OS share-sheet invocation
// (`share`, `can_share`) with strict URL/path validation and scoped Android
// `FileProvider` URI support.
module share

import json2
import sync
import vulpi.ipc
import vulpi.plugins

// ShareRequest describes content to present in the native OS share sheet.
pub struct ShareRequest {
pub:
	// title optionally specifies the share sheet title or email subject.
	title string
	// text optionally specifies plain text content to share.
	text string
	// url optionally specifies an `http`, `https`, or `mailto` URL to share.
	url string
	// files optionally lists app-sandbox file paths to attach.
	files []string
}

// ShareResult describes the outcome of presenting a native share sheet.
pub struct ShareResult {
pub:
	// shared is true when the native share sheet was launched cleanly.
	shared bool
	// platform identifies the backend (`android`, `ios`, `mock`, or `unsupported`).
	platform string
}

// UnsupportedError is returned on hosts without native share-sheet support.
pub struct UnsupportedError {
	Error
pub:
	// message describes why native sharing is unavailable.
	message string
}

// msg returns the error message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidRequestError is returned when a `ShareRequest` is empty or unsafe.
pub struct InvalidRequestError {
	Error
pub:
	// message describes the validation failure.
	message string
}

// msg returns the error message.
pub fn (e InvalidRequestError) msg() string {
	return e.message
}

// ShareDriver abstracts native share-sheet presentation for deterministic testing.
pub type ShareDriver = fn (req ShareRequest) !ShareResult

struct ShareHookState {
mut:
	mu        sync.Mutex
	can_fn    ?fn () bool
	driver_fn ?ShareDriver
}

const g_share_state = &ShareHookState{}

// set_driver_for_test installs or clears mock share callbacks (pass `none` to restore defaults).
pub fn set_driver_for_test(can_fn ?fn () bool, driver ?ShareDriver) {
	mut st := unsafe { g_share_state }
	st.mu.lock()
	st.can_fn = can_fn
	st.driver_fn = driver
	st.mu.unlock()
}

// validate_share_request validates and normalizes `req`, rejecting empty payloads,
// dangerous URL schemes (`javascript:`, `data:`, `file:`), and path traversal in `files`.
pub fn validate_share_request(req ShareRequest) !ShareRequest {
	title := req.title.trim_space()
	text := req.text.trim_space()
	url := req.url.trim_space()
	mut files := []string{}
	for raw_fp in req.files {
		fp := raw_fp.trim_space()
		if fp == '' {
			return InvalidRequestError{
				message: 'share: file path must not be empty'
			}
		}
		if fp.contains('\0') || fp.contains('\r') || fp.contains('\n') {
			return InvalidRequestError{
				message: 'share: file path contains invalid control characters'
			}
		}
		norm := fp.replace('\\', '/')
		for seg in norm.split('/') {
			if seg == '..' {
				return InvalidRequestError{
					message: 'share: path traversal denied in "${raw_fp}"'
				}
			}
		}
		files << fp
	}
	if url != '' {
		if url.contains('\0') || url.contains('\r') || url.contains('\n') {
			return InvalidRequestError{
				message: 'share: url contains invalid control characters'
			}
		}
		lower := url.to_lower()
		if !lower.starts_with('https://') && !lower.starts_with('http://')
			&& !lower.starts_with('mailto:') {
			return InvalidRequestError{
				message: 'share: url must use http://, https://, or mailto: scheme'
			}
		}
	}
	if title == '' && text == '' && url == '' && files.len == 0 {
		return InvalidRequestError{
			message: 'share: request must specify at least one of title, text, url, or files'
		}
	}
	return ShareRequest{
		title: title
		text:  text
		url:   url
		files: files
	}
}

// can_share reports whether native share sheets are available on this host.
pub fn can_share() bool {
	mut st := unsafe { g_share_state }
	st.mu.lock()
	hook := st.can_fn
	st.mu.unlock()
	if f := hook {
		return f()
	}
	$if android {
		return unsafe { C.vulpi_share_android_can_share() } != 0
	} $else $if ios {
		return unsafe { C.vulpi_share_ios_can_share() } != 0
	} $else {
		return false
	}
}

// share validates `req` and presents the native OS share sheet on Android or iOS.
pub fn share(req ShareRequest) !ShareResult {
	clean := validate_share_request(req)!
	mut st := unsafe { g_share_state }
	st.mu.lock()
	driver := st.driver_fn
	st.mu.unlock()
	if f := driver {
		return f(clean)!
	}
	$if android {
		mut c_files := []&char{cap: clean.files.len}
		for fp in clean.files {
			c_files << unsafe { &char(fp.str) }
		}
		files_ptr := if c_files.len > 0 { unsafe { &c_files[0] } } else { unsafe { nil } }
		ok := unsafe {
			C.vulpi_share_android_invoke(&char(clean.title.str), &char(clean.text.str),
				&char(clean.url.str), files_ptr, c_files.len)
		}
		if ok == 0 {
			return UnsupportedError{
				message: 'share: Android share intent failed or bridge unavailable'
			}
		}
		return ShareResult{
			shared:   true
			platform: 'android'
		}
	} $else $if ios {
		mut c_files := []&char{cap: clean.files.len}
		for fp in clean.files {
			c_files << unsafe { &char(fp.str) }
		}
		files_ptr := if c_files.len > 0 { unsafe { &c_files[0] } } else { unsafe { nil } }
		ok := unsafe {
			C.vulpi_share_ios_invoke(&char(clean.title.str), &char(clean.text.str),
				&char(clean.url.str), files_ptr, c_files.len)
		}
		if ok == 0 {
			return UnsupportedError{
				message: 'share: iOS share sheet unavailable'
			}
		}
		return ShareResult{
			shared:   true
			platform: 'ios'
		}
	} $else {
		return UnsupportedError{
			message: 'share: native share sheets are only supported on Android and iOS'
		}
	}
}

// SharePlugin implements `vulpi.plugins.Plugin` for native mobile share sheets.
pub struct SharePlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs a `SharePlugin`.
pub fn new_plugin() SharePlugin {
	return SharePlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.share`.
pub fn (p SharePlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'share'
		version:      '0.1.0'
		capabilities: ['share.share', 'share.can_share']
		trusted:      true
		description:  'Native mobile share sheet for text, URLs, and scoped files'
	}
}

// init initializes `SharePlugin` with its capability-scoped `PluginContext`.
pub fn (mut p SharePlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
}

// register_commands registers `share.share` and `share.can_share` on `router`.
pub fn (mut p SharePlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('share: plugin not initialized')
	}
	ctx := p.ctx
	router.register('share.can_share', fn [ctx] (_msg ipc.Message) !string {
		ctx.require('share.can_share')!
		return json2.encode({
			'supported': can_share()
		})
	})
	router.register('share.share', fn [ctx] (msg ipc.Message) !string {
		ctx.require('share.share')!
		parsed := parse_share_payload(msg.payload)
		res := share(parsed)!
		return json2.encode(res)
	})
}

// shutdown releases `SharePlugin` resources cleanly.
pub fn (mut p SharePlugin) shutdown() ! {
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

fn parse_share_payload(raw string) ShareRequest {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return ShareRequest{}
	}
	any := json2.decode[json2.Any](trimmed) or { return ShareRequest{} }
	m := any.as_map()
	mut files := []string{}
	if f_any := m['files'] {
		for item in f_any.as_array() {
			if item is string {
				files << item
			}
		}
	}
	return ShareRequest{
		title: if v := m['title'] {
			if v is string { v } else { '' }
		} else {
			''
		}
		text:  if v := m['text'] {
			if v is string { v } else { '' }
		} else {
			''
		}
		url:   if v := m['url'] {
			if v is string { v } else { '' }
		} else {
			''
		}
		files: files
	}
}
