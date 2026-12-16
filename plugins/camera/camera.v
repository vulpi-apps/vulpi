// Module vulpi.plugins.camera provides mobile camera photo capture, photo library
// image picking, and native QR/barcode scanning (`capture_photo`, `pick_image`,
// `scan_barcode`) backed by Android `Camera2`/system intents and iOS
// `UIImagePickerController`/`AVCaptureMetadataOutput` without external CocoaPods,
// failing closed on desktop hosts and when OS permissions are denied.
module camera

import json2
import sync
import vulpi.ipc
import vulpi.plugins

// CaptureOptions configures `camera.capture_photo`.
pub struct CaptureOptions {
pub:
	// quality is JPEG compression quality (`1..100`, default 85).
	quality int = 85
	// max_width optionally caps captured image width in pixels (`0` = unscaled).
	max_width int
	// max_height optionally caps captured image height in pixels (`0` = unscaled).
	max_height int
	// facing selects `'back'` (default) or `'front'` camera.
	facing string = 'back'
	// allow_editing optionally allows OS crop/edit UI after capture.
	allow_editing bool
}

// PickOptions configures `camera.pick_image`.
pub struct PickOptions {
pub:
	// quality is JPEG compression quality (`1..100`, default 85).
	quality int = 85
	// max_width optionally caps picked image width in pixels (`0` = unscaled).
	max_width int
	// max_height optionally caps picked image height in pixels (`0` = unscaled).
	max_height int
	// allow_multiple permits selecting multiple images when true.
	allow_multiple bool
	// limit caps maximum selected images (`1..20`, default 1).
	limit int = 1
}

// BarcodeOptions configures `camera.scan_barcode`.
pub struct BarcodeOptions {
pub:
	// formats optionally filters accepted barcode symbologies (`qr`, `ean13`, `code128`, etc.).
	formats []string
	// timeout_ms bounds scanner session duration in milliseconds (`1..120000`, default 15000).
	timeout_ms int = 15000
	// facing selects `'back'` (default) or `'front'` camera.
	facing string = 'back'
}

// MediaAsset describes one captured or picked image file.
pub struct MediaAsset {
pub:
	// path is the app-sandbox file path of the captured or picked image.
	path string
	// mime_type is the image MIME type (e.g. `image/jpeg`, `image/png`).
	mime_type string
	// width is image width in pixels (`0` if unknown).
	width int
	// height is image height in pixels (`0` if unknown).
	height int
	// size_bytes is the file size in bytes.
	size_bytes i64
	// data_b64 optionally holds base64-encoded bytes when returned inline.
	data_b64 string
}

// CaptureResult holds the outcome of `capture_photo` or `pick_image`.
pub struct CaptureResult {
pub:
	// cancelled is true when the user dismissed the camera or picker.
	cancelled bool
	// assets holds zero or more captured/picked images.
	assets []MediaAsset
}

// BarcodeResult holds the outcome of `scan_barcode`.
pub struct BarcodeResult {
pub:
	// cancelled is true when the user cancelled scanning before a code was read.
	cancelled bool
	// value is the decoded barcode or QR payload string.
	value string
	// format is the matched symbology identifier (e.g. `qr`, `ean13`, `code128`).
	format string
}

// CameraCaptureFn abstracts `capture_photo` for deterministic unit tests.
pub type CameraCaptureFn = fn (opts CaptureOptions) !CaptureResult

// CameraPickFn abstracts `pick_image` for deterministic unit tests.
pub type CameraPickFn = fn (opts PickOptions) !CaptureResult

// CameraBarcodeFn abstracts `scan_barcode` for deterministic unit tests.
pub type CameraBarcodeFn = fn (opts BarcodeOptions) !BarcodeResult

// UnsupportedError is returned on hosts without mobile camera/barcode hardware.
pub struct UnsupportedError {
	Error
pub:
	// message describes why camera operations are unavailable.
	message string
}

// msg returns the error message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidRequestError is returned when camera options are invalid.
pub struct InvalidRequestError {
	Error
pub:
	// message describes the invalid request.
	message string
}

// msg returns the error message.
pub fn (e InvalidRequestError) msg() string {
	return e.message
}

// PermissionDeniedError is returned when OS camera or photo library access is denied.
pub struct PermissionDeniedError {
	Error
pub:
	// message describes the permission denial.
	message string
}

// msg returns the error message.
pub fn (e PermissionDeniedError) msg() string {
	return e.message
}

struct CameraHookState {
mut:
	mu         sync.Mutex
	capture_fn ?CameraCaptureFn
	pick_fn    ?CameraPickFn
	barcode_fn ?CameraBarcodeFn
}

const g_camera_state = &CameraHookState{}

// set_driver_for_test installs or clears mock camera callbacks (pass `none` to restore defaults).
pub fn set_driver_for_test(capture_fn ?CameraCaptureFn, pick_fn ?CameraPickFn, barcode_fn ?CameraBarcodeFn) {
	mut st := unsafe { g_camera_state }
	st.mu.lock()
	st.capture_fn = capture_fn
	st.pick_fn = pick_fn
	st.barcode_fn = barcode_fn
	st.mu.unlock()
}

// validate_capture_options validates `opts`, returning normalized defaults.
pub fn validate_capture_options(opts CaptureOptions) !CaptureOptions {
	eff_q := if opts.quality == 0 { 85 } else { opts.quality }
	if eff_q < 1 || eff_q > 100 {
		return InvalidRequestError{
			message: 'camera: quality must be between 1 and 100, got ${opts.quality}'
		}
	}
	if opts.max_width < 0 || opts.max_height < 0 {
		return InvalidRequestError{
			message: 'camera: max_width and max_height must be non-negative'
		}
	}
	facing := if opts.facing.trim_space() == '' {
		'back'
	} else {
		opts.facing.trim_space().to_lower()
	}
	if facing !in ['back', 'front'] {
		return InvalidRequestError{
			message: 'camera: facing must be "back" or "front", got "${opts.facing}"'
		}
	}
	return CaptureOptions{
		quality:       eff_q
		max_width:     opts.max_width
		max_height:    opts.max_height
		facing:        facing
		allow_editing: opts.allow_editing
	}
}

// validate_pick_options validates `opts`, returning normalized defaults.
pub fn validate_pick_options(opts PickOptions) !PickOptions {
	eff_q := if opts.quality == 0 { 85 } else { opts.quality }
	if eff_q < 1 || eff_q > 100 {
		return InvalidRequestError{
			message: 'camera: quality must be between 1 and 100, got ${opts.quality}'
		}
	}
	if opts.max_width < 0 || opts.max_height < 0 {
		return InvalidRequestError{
			message: 'camera: max_width and max_height must be non-negative'
		}
	}
	eff_limit := if opts.limit == 0 { 1 } else { opts.limit }
	if eff_limit < 1 || eff_limit > 20 {
		return InvalidRequestError{
			message: 'camera: limit must be between 1 and 20, got ${opts.limit}'
		}
	}
	return PickOptions{
		quality:        eff_q
		max_width:      opts.max_width
		max_height:     opts.max_height
		allow_multiple: opts.allow_multiple
		limit:          eff_limit
	}
}

// validate_barcode_options validates `opts`, returning normalized defaults.
pub fn validate_barcode_options(opts BarcodeOptions) !BarcodeOptions {
	eff_t := if opts.timeout_ms == 0 { 15000 } else { opts.timeout_ms }
	if eff_t < 1 || eff_t > 120000 {
		return InvalidRequestError{
			message: 'camera: timeout_ms must be between 1 and 120000, got ${opts.timeout_ms}'
		}
	}
	facing := if opts.facing.trim_space() == '' {
		'back'
	} else {
		opts.facing.trim_space().to_lower()
	}
	if facing !in ['back', 'front'] {
		return InvalidRequestError{
			message: 'camera: facing must be "back" or "front", got "${opts.facing}"'
		}
	}
	mut clean_formats := []string{cap: opts.formats.len}
	for f in opts.formats {
		norm := f.trim_space().to_lower()
		if norm == '' || norm.contains('\0') || norm.contains(',') {
			return InvalidRequestError{
				message: 'camera: invalid barcode format "${f}"'
			}
		}
		clean_formats << norm
	}
	return BarcodeOptions{
		formats:    clean_formats
		timeout_ms: eff_t
		facing:     facing
	}
}

// capture_photo opens the native mobile camera capture flow and returns the saved asset.
pub fn capture_photo(opts CaptureOptions) !CaptureResult {
	clean := validate_capture_options(opts)!
	mut st := unsafe { g_camera_state }
	st.mu.lock()
	hook := st.capture_fn
	st.mu.unlock()
	if f := hook {
		return f(clean)!
	}
	$if android {
		mut path_buf := []u8{len: 1024}
		mut w := 0
		mut h := 0
		mut sz := i64(0)
		rc := unsafe {
			C.vulpi_camera_android_capture(clean.quality, if clean.facing == 'front' {
				1
			} else {
				0
			},
				clean.max_width, clean.max_height, &char(&path_buf[0]), path_buf.len, &w, &h, &sz)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'camera: Android camera permission denied'
			}
		}
		if rc == 3 {
			return CaptureResult{
				cancelled: true
			}
		}
		if rc != 1 {
			return error('camera: Android photo capture failed')
		}
		path_str := unsafe { cstring_to_vstring(&char(&path_buf[0])) }
		return CaptureResult{
			cancelled: false
			assets:    [
				MediaAsset{
					path:       path_str
					mime_type:  'image/jpeg'
					width:      w
					height:     h
					size_bytes: sz
				},
			]
		}
	} $else $if ios {
		mut path_buf := []u8{len: 1024}
		mut w := 0
		mut h := 0
		mut sz := i64(0)
		rc := unsafe {
			C.vulpi_camera_ios_capture(clean.quality, if clean.facing == 'front' { 1 } else { 0 },
				if clean.allow_editing { 1 } else { 0 }, clean.max_width, clean.max_height,
				&char(&path_buf[0]), path_buf.len, &w, &h, &sz)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'camera: iOS camera permission denied'
			}
		}
		if rc == 3 {
			return CaptureResult{
				cancelled: true
			}
		}
		if rc != 1 {
			return error('camera: iOS photo capture failed')
		}
		path_str := unsafe { cstring_to_vstring(&char(&path_buf[0])) }
		return CaptureResult{
			cancelled: false
			assets:    [
				MediaAsset{
					path:       path_str
					mime_type:  'image/jpeg'
					width:      w
					height:     h
					size_bytes: sz
				},
			]
		}
	} $else {
		return UnsupportedError{
			message: 'camera: photo capture is only supported on Android and iOS'
		}
	}
}

// pick_image opens the native mobile photo picker and returns selected image assets.
pub fn pick_image(opts PickOptions) !CaptureResult {
	clean := validate_pick_options(opts)!
	mut st := unsafe { g_camera_state }
	st.mu.lock()
	hook := st.pick_fn
	st.mu.unlock()
	if f := hook {
		return f(clean)!
	}
	$if android {
		mut path_buf := []u8{len: 4096}
		rc := unsafe {
			C.vulpi_camera_android_pick(clean.quality, if clean.allow_multiple { 1 } else { 0 },
				clean.limit, &char(&path_buf[0]), path_buf.len)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'camera: Android photo library permission denied'
			}
		}
		if rc == 3 {
			return CaptureResult{
				cancelled: true
			}
		}
		if rc != 1 {
			return error('camera: Android image pick failed')
		}
		raw_paths := unsafe { cstring_to_vstring(&char(&path_buf[0])) }
		return decode_picked_paths_result(raw_paths)
	} $else $if ios {
		mut path_buf := []u8{len: 4096}
		rc := unsafe {
			C.vulpi_camera_ios_pick(clean.quality, if clean.allow_multiple { 1 } else { 0 },
				clean.limit, &char(&path_buf[0]), path_buf.len)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'camera: iOS photo library permission denied'
			}
		}
		if rc == 3 {
			return CaptureResult{
				cancelled: true
			}
		}
		if rc != 1 {
			return error('camera: iOS image pick failed')
		}
		raw_paths := unsafe { cstring_to_vstring(&char(&path_buf[0])) }
		return decode_picked_paths_result(raw_paths)
	} $else {
		return UnsupportedError{
			message: 'camera: image picking is only supported on Android and iOS'
		}
	}
}

fn decode_picked_paths_result(raw string) CaptureResult {
	mut assets := []MediaAsset{}
	for line in raw.split('\n') {
		p := line.trim_space()
		if p != '' {
			mime := if p.to_lower().ends_with('.png') { 'image/png' } else { 'image/jpeg' }
			assets << MediaAsset{
				path:      p
				mime_type: mime
			}
		}
	}
	return CaptureResult{
		cancelled: assets.len == 0
		assets:    assets
	}
}

// scan_barcode opens the native mobile barcode/QR scanner and returns the decoded payload.
pub fn scan_barcode(opts BarcodeOptions) !BarcodeResult {
	clean := validate_barcode_options(opts)!
	mut st := unsafe { g_camera_state }
	st.mu.lock()
	hook := st.barcode_fn
	st.mu.unlock()
	if f := hook {
		return f(clean)!
	}
	formats_csv := clean.formats.join(',')
	$if android {
		mut val_buf := []u8{len: 4096}
		mut fmt_buf := []u8{len: 128}
		rc := unsafe {
			C.vulpi_camera_android_scan_barcode(&char(formats_csv.str), clean.timeout_ms,
				if clean.facing == 'front' { 1 } else { 0 }, &char(&val_buf[0]), val_buf.len,
				&char(&fmt_buf[0]), fmt_buf.len)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'camera: Android camera permission denied for barcode scan'
			}
		}
		if rc == 3 {
			return BarcodeResult{
				cancelled: true
			}
		}
		if rc != 1 {
			return error('camera: Android barcode scanner unavailable')
		}
		return BarcodeResult{
			cancelled: false
			value:     unsafe { cstring_to_vstring(&char(&val_buf[0])) }
			format:    unsafe { cstring_to_vstring(&char(&fmt_buf[0])) }
		}
	} $else $if ios {
		mut val_buf := []u8{len: 4096}
		mut fmt_buf := []u8{len: 128}
		rc := unsafe {
			C.vulpi_camera_ios_scan_barcode(&char(formats_csv.str), clean.timeout_ms,
				if clean.facing == 'front' { 1 } else { 0 }, &char(&val_buf[0]), val_buf.len,
				&char(&fmt_buf[0]), fmt_buf.len)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'camera: iOS camera permission denied for barcode scan'
			}
		}
		if rc == 3 {
			return BarcodeResult{
				cancelled: true
			}
		}
		if rc != 1 {
			return error('camera: iOS barcode scanner unavailable')
		}
		return BarcodeResult{
			cancelled: false
			value:     unsafe { cstring_to_vstring(&char(&val_buf[0])) }
			format:    unsafe { cstring_to_vstring(&char(&fmt_buf[0])) }
		}
	} $else {
		return UnsupportedError{
			message: 'camera: barcode scanning is only supported on Android and iOS'
		}
	}
}

// CameraPlugin implements `vulpi.plugins.Plugin` for mobile camera & barcode scanning.
pub struct CameraPlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs a `CameraPlugin`.
pub fn new_plugin() CameraPlugin {
	return CameraPlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.camera`.
pub fn (p CameraPlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'camera'
		version:      '0.1.0'
		capabilities: ['camera.capture_photo', 'camera.pick_image', 'camera.scan_barcode']
		trusted:      true
		description:  'Mobile photo capture, library picker, and native QR/barcode scanning'
	}
}

// init initializes `CameraPlugin` with its capability-scoped `PluginContext`.
pub fn (mut p CameraPlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
}

// register_commands registers `camera.capture_photo`, `camera.pick_image`, and `camera.scan_barcode`.
pub fn (mut p CameraPlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('camera: plugin not initialized')
	}
	ctx := p.ctx
	router.register('camera.capture_photo', fn [ctx] (msg ipc.Message) !string {
		ctx.require('camera.capture_photo')!
		opts := parse_capture_options_json(msg.payload)!
		res := capture_photo(opts)!
		return json2.encode(res)
	})
	router.register('camera.pick_image', fn [ctx] (msg ipc.Message) !string {
		ctx.require('camera.pick_image')!
		opts := parse_pick_options_json(msg.payload)!
		res := pick_image(opts)!
		return json2.encode(res)
	})
	router.register('camera.scan_barcode', fn [ctx] (msg ipc.Message) !string {
		ctx.require('camera.scan_barcode')!
		opts := parse_barcode_options_json(msg.payload)!
		res := scan_barcode(opts)!
		return json2.encode(res)
	})
}

// shutdown releases `CameraPlugin` resources cleanly.
pub fn (mut p CameraPlugin) shutdown() ! {
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

// parse_capture_options_json decodes `CaptureOptions` JSON with defaults.
pub fn parse_capture_options_json(raw string) !CaptureOptions {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return CaptureOptions{}
	}
	return json2.decode[CaptureOptions](trimmed) or {
		return InvalidRequestError{
			message: 'camera: invalid capture_photo JSON: ${err.msg()}'
		}
	}
}

// parse_pick_options_json decodes `PickOptions` JSON with defaults.
pub fn parse_pick_options_json(raw string) !PickOptions {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return PickOptions{}
	}
	return json2.decode[PickOptions](trimmed) or {
		return InvalidRequestError{
			message: 'camera: invalid pick_image JSON: ${err.msg()}'
		}
	}
}

// parse_barcode_options_json decodes `BarcodeOptions` JSON with defaults.
pub fn parse_barcode_options_json(raw string) !BarcodeOptions {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return BarcodeOptions{}
	}
	return json2.decode[BarcodeOptions](trimmed) or {
		return InvalidRequestError{
			message: 'camera: invalid scan_barcode JSON: ${err.msg()}'
		}
	}
}
