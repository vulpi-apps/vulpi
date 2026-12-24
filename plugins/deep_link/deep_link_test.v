module deep_link

import sync

fn test_deep_link_scheme_validation_and_reserved_rejection() ! {
	// Reserved schemes are denied.
	for bad in ['http', 'https', 'file', 'javascript', 'vulpi', 'data'] {
		mut failed := false
		SchemeRule{
			scheme: bad
		}.validate() or { failed = true }
		assert failed, 'reserved scheme ${bad} must be rejected'
	}

	// Valid custom scheme + exact authority.
	route := SchemeRule{
		scheme:    'vulpinotes'
		authority: 'open'
	}
	route.validate()!
	assert route.accepts('vulpinotes://open/doc/42')
	assert route.accepts('vulpinotes://open?id=1')
	assert !route.accepts('vulpinotes://evil/doc/42')
	assert !route.accepts('other://open/doc/42')
	assert !route.accepts('vulpinotes://open/bad\\path')
	assert !route.accepts('vulpinotes://open/has space')

	// Scheme-only declaration accepts any authority under that scheme.
	any_auth := SchemeRule{
		scheme: 'myapp'
	}
	any_auth.validate()!
	assert any_auth.accepts('myapp://workspace/123')
	assert !any_auth.accepts('myapp://')
}

fn test_deep_link_cold_start_queue_flush_and_runtime_push_without_polling() ! {
	mut mgr := new_manager([
		SchemeRule{
			scheme:    'myapp'
			authority: 'open'
		},
	])!

	// Cold start arrives before page is ready: valid URL queued, undeclared URL rejected.
	cold := mgr.record_cold_start([
		'--flag',
		'myapp://open/note/1',
		'evil://open/note/2',
		'https://phishing.example.com/callback',
	])
	assert cold == ['myapp://open/note/1']
	assert mgr.pending_count() == 1
	assert mgr.rejected_count() == 2

	// Attach JS page sink before readiness: nothing flushed yet.
	mut pushed_to_page := [][]string{}
	page_ptr := &pushed_to_page
	mut mu := sync.new_mutex()
	mgr.set_page_sink(fn [mut mu, page_ptr] (urls []string) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*page_ptr) << urls
		}
	})
	mu.lock()
	assert pushed_to_page.len == 0
	mu.unlock()

	// get_current() returns cold-start URLs and flushes queued pre-ready links.
	cur := mgr.get_current()
	assert cur == ['myapp://open/note/1']
	assert mgr.pending_count() == 0
	mu.lock()
	assert pushed_to_page.len == 1
	assert pushed_to_page[0] == ['myapp://open/note/1']
	mu.unlock()

	// While running (page already ready), new deep links push immediately without polling.
	got := mgr.deliver_urls(['myapp://open/note/99', 'undeclared://x'])
	assert got == ['myapp://open/note/99']
	assert mgr.rejected_count() == 3

	mu.lock()
	assert pushed_to_page.len == 2
	assert pushed_to_page[1] == ['myapp://open/note/99']
	mu.unlock()
}
