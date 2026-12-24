module runtime

import os
import sync
import time
import vulpi.plugins.window_state
import vulpi.webview

fn test_close_requested_veto_allow_and_timeout_recovery() {
	mut b := new_webview_backend(WebviewBackendConfig{
		url: 'vulpi://app/'
	})!

	// 1. Default (no page handler): close is allowed immediately (returns false).
	assert b.handle_window_close_requested(1, 'main') == false

	mut closed_ids := []int{}
	mut closed_mu := sync.new_mutex()
	mut closed_ptr := &closed_ids
	mut mu_ptr := closed_mu
	mut w4 := b.wave4_state()
	w4.on_force_close = fn [mut closed_ptr, mut mu_ptr] (wid int) {
		mu_ptr.lock()
		unsafe {
			(*closed_ptr) << wid
		}
		mu_ptr.unlock()
	}

	// 2. Handler enabled + page vetoes close.
	b.set_window_close_handler(1, true, 150)!
	assert b.handle_window_close_requested(1, 'main') == true
	w4.mu.lock()
	keys1 := w4.pending_closes.keys()
	w4.mu.unlock()
	assert keys1.len == 1
	b.respond_window_close_request(1, keys1[0], true)!
	time.sleep(220 * time.millisecond)
	closed_mu.lock()
	assert closed_ids.len == 0
	closed_mu.unlock()

	// 3. Handler enabled + page allows close.
	assert b.handle_window_close_requested(1, 'main') == true
	w4.mu.lock()
	keys2 := w4.pending_closes.keys()
	w4.mu.unlock()
	assert keys2.len == 1
	b.respond_window_close_request(1, keys2[0], false)!
	closed_mu.lock()
	assert closed_ids == [1]
	closed_mu.unlock()

	// 4. Handler enabled + crashed/hung page never responds -> timeout forces close!
	b.set_window_close_handler(2, true, 120)!
	assert b.handle_window_close_requested(2, 'editor') == true
	time.sleep(260 * time.millisecond)
	closed_mu.lock()
	assert 2 in closed_ids
	closed_mu.unlock()
}

fn test_window_state_config_embedded_and_pre_show_restore() {
	tmp := os.join_path(os.temp_dir(), 'vulpi-rt-winstate-${os.getpid()}.json')
	defer { os.rm(tmp) or {} }

	mut store := window_state.new_store(tmp)
	store.put(window_state.SavedWindowState{
		label:        'main'
		x:            120
		y:            80
		width:        1100
		height:       720
		has_position: true
		maximized:    true
		fullscreen:   false
		visible:      true
		decorations:  false
	})!

	// Embedded config parses window_state: true.
	emb := parse_embedded_config_json('{"app_id":"dev.vulpi.state","window_state":true}')!
	assert emb.window_state == true

	mut b := new_webview_backend(WebviewBackendConfig{
		url:               'vulpi://app/'
		window_state:      true
		window_state_path: tmp
	})!
	base := webview.Config{
		title:  'Demo'
		width:  800
		height: 600
	}
	applied := b.apply_saved_window_state_to_config('main', base)
	assert applied.width == 1100
	assert applied.height == 720
	assert applied.x == 120
	assert applied.y == 80
	assert applied.has_position == true
	assert applied.maximized == true
	assert applied.decorations == false
}
