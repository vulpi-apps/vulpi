module share

import vulpi.plugins

fn test_share_request_validation() {
	clean := validate_share_request(ShareRequest{
		title: ' Report '
		text:  ' Summary '
		url:   'https://vulpi.dev/docs'
		files: ['notes/a.txt']
	})!
	assert clean.title == 'Report'
	assert clean.url == 'https://vulpi.dev/docs'
	assert clean.files == ['notes/a.txt']

	for bad in [
		ShareRequest{},
		ShareRequest{ url: 'javascript:alert(1)' },
		ShareRequest{ url: 'file:///etc/passwd' },
		ShareRequest{ files: ['../secret.txt'] },
		ShareRequest{ files: [''] },
	] {
		mut failed := false
		validate_share_request(bad) or { failed = err is InvalidRequestError }
		assert failed
	}
}

fn test_share_plugin_harness_and_permissions() ! {
	$if !android && !ios {
		assert !can_share()
		mut got_unsup := false
		share(ShareRequest{ text: 'hello' }) or { got_unsup = err is UnsupportedError }
		assert got_unsup
	}

	mut captured := ''
	mut cap_ref := &captured
	set_driver_for_test(fn () bool {
		return true
	}, ShareDriver(fn [mut cap_ref] (req ShareRequest) !ShareResult {
		unsafe {
			*cap_ref = '${req.title}|${req.text}|${req.url}'
		}
		return ShareResult{
			shared:   true
			platform: 'mock'
		}
	}))
	defer {
		set_driver_for_test(none, none)
	}

	// Denied capability must fail.
	mut denied_h := plugins.new_plugin_test_harness('main', '')
	denied_h.register(new_plugin())!
	denied_h.start()!
	mut denied_share := false
	denied_h.invoke('share.share', '{"text":"hi"}') or { denied_share = true }
	assert denied_share
	mut denied_can := false
	denied_h.invoke('share.can_share', '{}') or { denied_can = true }
	assert denied_can
	denied_h.stop()!

	// Allowed capability invokes driver cleanly.
	mut harness := plugins.new_plugin_test_harness('main', '')
	harness.grant('share.can_share')
	harness.grant('share.share')
	harness.register(new_plugin())!
	harness.start()!
	can_res := harness.invoke('share.can_share', '{}')!
	assert can_res.contains('"supported":true')
	res := harness.invoke('share.share', '{"title":"T","text":"Body","url":"https://vulpi.dev"}')!
	assert res.contains('"shared":true')
	assert captured == 'T|Body|https://vulpi.dev'
	harness.stop()!
}
