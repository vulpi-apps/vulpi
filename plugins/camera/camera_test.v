module camera

import vulpi.plugins

fn test_camera_validation_and_fail_closed_desktop() {
	cap := validate_capture_options(CaptureOptions{
		quality:    90
		max_width:  1920
		max_height: 1080
		facing:     'FRONT'
	})!
	assert cap.quality == 90
	assert cap.facing == 'front'

	pick := validate_pick_options(PickOptions{
		quality:        80
		allow_multiple: true
		limit:          5
	})!
	assert pick.limit == 5
	assert pick.allow_multiple

	bar := validate_barcode_options(BarcodeOptions{
		formats:    ['QR', 'ean13']
		timeout_ms: 8000
	})!
	assert bar.formats == ['qr', 'ean13']
	assert bar.timeout_ms == 8000

	for bad in [CaptureOptions{ quality: 101 }, CaptureOptions{ facing: 'side' }] {
		mut failed := false
		validate_capture_options(bad) or { failed = err is InvalidRequestError }
		assert failed
	}
	for bad_p in [PickOptions{ limit: 25 }, PickOptions{ quality: -1 }] {
		mut failed := false
		validate_pick_options(bad_p) or { failed = err is InvalidRequestError }
		assert failed
	}
	for bad_b in [BarcodeOptions{ timeout_ms: -1 }, BarcodeOptions{ formats: ['qr,ean13'] }] {
		mut failed := false
		validate_barcode_options(bad_b) or { failed = err is InvalidRequestError }
		assert failed
	}

	$if !android && !ios {
		mut got_cap := false
		capture_photo(CaptureOptions{}) or { got_cap = err is UnsupportedError }
		assert got_cap

		mut got_pick := false
		pick_image(PickOptions{}) or { got_pick = err is UnsupportedError }
		assert got_pick

		mut got_bar := false
		scan_barcode(BarcodeOptions{}) or { got_bar = err is UnsupportedError }
		assert got_bar
	}
}

fn test_camera_plugin_harness_and_permissions() ! {
	set_driver_for_test(CameraCaptureFn(fn (opts CaptureOptions) !CaptureResult {
		if opts.facing == 'front' {
			return PermissionDeniedError{
				message: 'camera: OS camera permission denied'
			}
		}
		return CaptureResult{
			cancelled: false
			assets:    [
				MediaAsset{
					path:       '/tmp/photo.jpg'
					mime_type:  'image/jpeg'
					width:      1280
					height:     720
					size_bytes: 4096
				},
			]
		}
	}), CameraPickFn(fn (opts PickOptions) !CaptureResult {
		if opts.limit == 20 {
			return PermissionDeniedError{
				message: 'camera: OS photo library permission denied'
			}
		}
		return CaptureResult{
			assets: [
				MediaAsset{
					path:      '/tmp/picked.png'
					mime_type: 'image/png'
				},
			]
		}
	}), CameraBarcodeFn(fn (opts BarcodeOptions) !BarcodeResult {
		if opts.facing == 'front' {
			return PermissionDeniedError{
				message: 'camera: OS camera permission denied'
			}
		}
		return BarcodeResult{
			value:  'https://vulpi-apps.github.io'
			format: if opts.formats.len > 0 { opts.formats[0] } else { 'qr' }
		}
	}))
	defer {
		set_driver_for_test(none, none, none)
	}

	// Denied capabilities fail closed.
	mut denied_h := plugins.new_plugin_test_harness('main', '')
	denied_h.register(new_plugin())!
	denied_h.start()!
	for cmd, arg in {
		'camera.capture_photo': '{}'
		'camera.pick_image':    '{}'
		'camera.scan_barcode':  '{}'
	} {
		mut blocked := false
		denied_h.invoke(cmd, arg) or { blocked = true }
		assert blocked
	}
	denied_h.stop()!

	// Permission-denied errors propagate cleanly.
	mut cap_denied := false
	capture_photo(CaptureOptions{ facing: 'front' }) or { cap_denied = err is PermissionDeniedError }
	assert cap_denied
	mut pick_denied := false
	pick_image(PickOptions{ limit: 20 }) or { pick_denied = err is PermissionDeniedError }
	assert pick_denied
	mut bar_denied := false
	scan_barcode(BarcodeOptions{ facing: 'front' }) or {
		bar_denied = err is PermissionDeniedError
	}
	assert bar_denied

	// Allowed capabilities succeed cleanly.
	mut harness := plugins.new_plugin_test_harness('main', '')
	harness.grant('camera.capture_photo')
	harness.grant('camera.pick_image')
	harness.grant('camera.scan_barcode')
	harness.register(new_plugin())!
	harness.start()!

	cap_res := harness.invoke('camera.capture_photo', '{"quality":95}')!
	assert cap_res.contains('/tmp/photo.jpg')
	pick_res := harness.invoke('camera.pick_image', '{"allow_multiple":true,"limit":3}')!
	assert pick_res.contains('/tmp/picked.png')
	bar_res := harness.invoke('camera.scan_barcode', '{"formats":["qr"]}')!
	assert bar_res.contains('https://vulpi-apps.github.io')
	harness.stop()!
}
