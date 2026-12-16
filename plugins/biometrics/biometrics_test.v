module biometrics

import vulpi.plugins

fn test_biometrics_validation_and_fail_closed_desktop() {
	clean := validate_auth_request(AuthRequest{
		reason:                  ' Unlock vault '
		allow_device_credential: true
	})!
	assert clean.reason == 'Unlock vault'
	assert clean.allow_device_credential

	for bad in ['', '   ', 'bad\nreason'] {
		mut failed := false
		validate_auth_request(AuthRequest{ reason: bad }) or {
			failed = err is InvalidRequestError
		}
		assert failed
	}

	$if !android && !ios {
		avail := is_available()
		assert !avail.available
		assert avail.biometry_type == 'none'

		mut got_unsup := false
		authenticate(AuthRequest{ reason: 'Confirm payment' }) or {
			got_unsup = err is UnsupportedError
		}
		assert got_unsup
	}
}

fn test_biometrics_plugin_harness_and_permissions() ! {
	set_driver_for_test(BiometricsAvailFn(fn () BiometricAvailability {
		return BiometricAvailability{
			available:     true
			enrolled:      true
			biometry_type: 'face_id'
		}
	}), BiometricsAuthFn(fn (req AuthRequest) !AuthResult {
		return AuthResult{
			authenticated: req.reason == 'Confirm login'
		}
	}))
	defer {
		set_driver_for_test(none, none)
	}

	// Denied capabilities fail closed.
	mut denied_h := plugins.new_plugin_test_harness('main', '')
	denied_h.register(new_plugin())!
	denied_h.start()!
	mut d_avail := false
	denied_h.invoke('biometrics.is_available', '{}') or { d_avail = true }
	assert d_avail
	mut d_auth := false
	denied_h.invoke('biometrics.authenticate', '{"reason":"Confirm login"}') or { d_auth = true }
	assert d_auth
	denied_h.stop()!

	// Allowed capabilities succeed cleanly.
	mut harness := plugins.new_plugin_test_harness('main', '')
	harness.grant('biometrics.is_available')
	harness.grant('biometrics.authenticate')
	harness.register(new_plugin())!
	harness.start()!
	avail_res := harness.invoke('biometrics.is_available', '{}')!
	assert avail_res.contains('"biometry_type":"face_id"')
	auth_res := harness.invoke('biometrics.authenticate', '{"reason":"Confirm login","allow_device_credential":true}')!
	assert auth_res.contains('"authenticated":true')
	harness.stop()!
}
