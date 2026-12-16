module platform

// test_android_jni_contract_enforces_single_method_invariant verifies ADR-0009 Android rules.
fn test_android_jni_contract_enforces_single_method_invariant() {
	c := android_jni_contract()
	validate_android_jni_contract(c)!
	assert !c.device_verified
	assert c.ndk_required
	js := android_bridge_transport_js(c)!
	assert js.contains('vulpiAndroid')
	assert js.contains('postMessage')

	validate_android_jni_contract(AndroidJniContract{ single_method_only: false }) or {
		assert err.msg().contains('single_method_only')
		validate_android_jni_contract(AndroidJniContract{ method_name: 'exec' }) or {
			assert err.msg().contains('postMessage')
			return
		}
		assert false, 'expected arbitrary method name rejection'
	}
	assert false, 'expected non-single-method rejection'
}

// test_ios_wkwebview_contract_and_mobile_summary verifies ADR-0009 iOS rules and honesty flags.
fn test_ios_wkwebview_contract_and_mobile_summary() {
	ios_c := ios_wkwebview_contract()
	validate_ios_wkwebview_contract(ios_c)!
	assert ios_c.reuses_darwin_shim
	assert ios_c.for_main_frame_only
	assert !ios_c.device_verified

	android_sum := mobile_transport_summary(.android)!
	assert android_sum.engine == 'Android WebView'
	assert !android_sum.codegen_scaffolding_only
	assert !android_sum.device_verified

	ios_sum := mobile_transport_summary(.ios)!
	assert ios_sum.engine == 'WKWebView'
	assert !ios_sum.codegen_scaffolding_only
	assert !ios_sum.device_verified

	mobile_transport_summary(.linux) or {
		assert err.msg().contains('not a mobile target')
		return
	}
	assert false, 'expected non-mobile target to fail'
}

// test_mobile_lifecycle_event_mapping verifies JNI/ObjC code decoding and event names.
fn test_mobile_lifecycle_event_mapping() {
	assert mobile_lifecycle_event_from_code(0)? == .on_create
	assert mobile_lifecycle_event_from_code(1)? == .on_start
	assert mobile_lifecycle_event_from_code(2)? == .on_resume
	assert mobile_lifecycle_event_from_code(3)? == .on_pause
	assert mobile_lifecycle_event_from_code(4)? == .on_stop
	assert mobile_lifecycle_event_from_code(5)? == .on_destroy
	assert mobile_lifecycle_event_from_code(6)? == .on_low_memory
	assert mobile_lifecycle_event_from_code(-1) == none
	assert mobile_lifecycle_event_from_code(99) == none

	assert mobile_lifecycle_event_name(.on_resume) == 'mobile:resume'
	assert mobile_lifecycle_event_name(.on_pause) == 'mobile:pause'
	assert mobile_lifecycle_event_name(.on_low_memory) == 'mobile:low_memory'
	assert mobile_lifecycle_event_name(.on_destroy) == 'mobile:destroy'
	assert mobile_lifecycle_should_shutdown(.on_destroy)
	assert !mobile_lifecycle_should_shutdown(.on_pause)
	assert !mobile_lifecycle_should_shutdown(.on_resume)
}

fn test_mobile_status_bar_and_safe_area_helpers() {
	assert mobile_back_pressed_event == 'mobile:back_pressed'
	assert deep_link_new_url_event == 'deep-link://new-url'

	assert parse_mobile_status_bar_style('')! == .auto
	assert parse_mobile_status_bar_style('light')! == .light
	assert parse_mobile_status_bar_style('DARK-CONTENT')! == .dark
	if _ := parse_mobile_status_bar_style('neon') {
		assert false, 'expected invalid style to fail'
	}

	validate_mobile_status_bar_config(MobileStatusBarConfig{
		style:      .dark
		background: '#0f172a'
		overlay:    true
	})!
	if _ := validate_mobile_status_bar_config(MobileStatusBarConfig{
		background: 'not-a-color'
	})
	{
		assert false, 'expected invalid color to fail'
	}

	css := safe_area_insets_css(SafeAreaInsets{
		top:    47
		right:  0
		bottom: 34
		left:   0
	})
	assert css.contains('--vulpi-safe-area-top:47')
	assert css.contains('--vulpi-safe-area-bottom:34')
}
