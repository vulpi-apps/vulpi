module storage

import json2
import os
import sync
import time

fn make_json_store_root(name string) string {
	dir := os.join_path(os.temp_dir(), 'vulpi_jstore_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or {}
	return dir
}

fn test_json_store_nested_types_round_trip_and_collections() {
	root := make_json_store_root('types')
	defer { os.rmdir_all(root) or {} }

	mut st := new_json_store(root, 'settings', JsonStoreOptions{
		defaults_json:      '{"theme":"light","retries":3,"flags":{"beta":false}}'
		auto_save:          true
		auto_save_delay_ms: 0
	})!

	assert st.length() == 3
	assert st.has('theme')
	assert st.keys() == ['flags', 'retries', 'theme']
	assert (st.get_json('theme') or { '' }) == '"light"'
	assert (st.get_json('retries') or { '' }) == '3'

	// Store nested object, array, boolean, float, integer, string, and null.
	st.set_json('profile', '{"name":"Ada","scores":[10,20.5,true,null,{"nested":true}]}',
		'main')!
	st.set_json('nullable', 'null', 'main')!
	assert st.length() == 5

	// Reopen from disk and verify exact JSON types survived atomic persistence.
	mut reopened := new_json_store(root, 'settings', JsonStoreOptions{
		defaults_json: '{"theme":"light","retries":3,"flags":{"beta":false}}'
	})!
	profile := (reopened.get('profile') or { panic('missing profile') }).as_map()
	assert (profile['name'] or { panic('missing name') }).str() == 'Ada'
	scores := (profile['scores'] or { panic('missing scores') }).as_array()
	assert scores.len == 5
	assert scores[0].int() == 10
	assert scores[1].f64() == 20.5
	assert scores[2].bool() == true
	assert scores[3] is json2.Null
	assert (scores[4].as_map()['nested'] or { panic('missing nested') }).bool() == true
	assert (reopened.get('nullable') or { panic('missing nullable') }) is json2.Null

	// entries(), values(), delete(), reset(), clear().
	entries := reopened.entries_json()
	assert entries.len == 5
	assert reopened.values().len == 5
	assert reopened.delete('nullable')! == true
	assert reopened.delete('nullable')! == false
	assert !reopened.has('nullable')

	reopened.set_json('theme', '"dark"', 'main')!
	assert (reopened.get_json('theme') or { '' }) == '"dark"'
	reopened.reset()!
	assert (reopened.get_json('theme') or { '' }) == '"light"'
	assert !reopened.has('profile')
	assert reopened.length() == 3

	reopened.clear()!
	assert reopened.length() == 0
}

fn test_json_store_debounced_autosave_and_flush_on_close() {
	root := make_json_store_root('autosave')
	defer { os.rmdir_all(root) or {} }

	mut mgr := new_json_store_manager(root)!
	mut st := mgr.load('prefs', JsonStoreOptions{
		auto_save:          true
		auto_save_delay_ms: 5000 // Long debounce so close_all must flush synchronously.
	})!
	st.set_json('volume', '85', 'main')!
	assert st.is_dirty()

	// Normal exit flush flushes pending autosave immediately.
	mgr.flush_all()!
	assert !st.is_dirty()

	mut check := new_json_store(root, 'prefs', JsonStoreOptions{})!
	assert (check.get_json('volume') or { '' }) == '85'

	// Also verify short debounce autosave fires automatically.
	mut fast := new_json_store(root, 'fast', JsonStoreOptions{
		auto_save:          true
		auto_save_delay_ms: 40
	})!
	fast.set_json('k', '"v"', 'main')!
	for _ in 0 .. 20 {
		if !fast.is_dirty() {
			break
		}
		time.sleep(25 * time.millisecond)
	}
	assert !fast.is_dirty()
	mut fast_check := new_json_store(root, 'fast', JsonStoreOptions{})!
	assert (fast_check.get_json('k') or { '' }) == '"v"'
}

fn test_json_store_corrupt_file_error_and_defaults_backup() {
	root := make_json_store_root('corrupt')
	defer { os.rmdir_all(root) or {} }

	corrupt_path := os.join_path(root, 'broken.store.json')
	os.write_file(corrupt_path, '{not valid json!!!')!

	// Default policy (.error_out) returns an error and leaves corrupt file untouched.
	mut errored := false
	_ = new_json_store(root, 'broken', JsonStoreOptions{
		defaults_json:  '{"safe":true}'
		corrupt_policy: .error_out
	}) or {
		errored = err.msg().contains('corrupt')
		&JsonStore{}
	}
	assert errored
	assert os.read_file(corrupt_path)! == '{not valid json!!!'

	// .use_defaults policy backs up the corrupt file and returns defaults.
	mut recovered := new_json_store(root, 'broken', JsonStoreOptions{
		defaults_json:  '{"safe":true}'
		corrupt_policy: .use_defaults
	})!
	assert recovered.was_corrupt_recovered()
	assert (recovered.get_json('safe') or { '' }) == 'true'
	files := os.ls(root)!
	assert files.any(it.starts_with('broken.store.json.corrupt.'))
}

fn test_json_store_change_events_and_key_listeners() {
	root := make_json_store_root('events')
	defer { os.rmdir_all(root) or {} }

	mut mu := sync.new_mutex()
	mut all_events := []StoreChangeEvent{}
	mut theme_events := []StoreChangeEvent{}
	all_ptr := &all_events
	theme_ptr := &theme_events

	mut mgr := new_json_store_manager(root)!
	mgr.on_change(fn [mut mu, all_ptr] (ev StoreChangeEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*all_ptr) << ev
		}
	})

	mut st := mgr.load('ui', JsonStoreOptions{
		auto_save_delay_ms: 0
	})!
	st.on_key_change('theme', fn [mut mu, theme_ptr] (ev StoreChangeEvent) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*theme_ptr) << ev
		}
	})

	st.set_json('theme', '"dark"', 'win-a')!
	st.set_json('zoom', '1.25', 'win-a')!
	st.delete_with_source('theme', 'win-b')!

	mu.lock()
	defer { mu.unlock() }
	assert all_events.len == 3
	assert all_events[0].store == 'ui'
	assert all_events[0].key == 'theme'
	assert all_events[0].value_json == '"dark"'
	assert all_events[0].exists == true
	assert all_events[0].source_window == 'win-a'

	assert theme_events.len == 2
	assert theme_events[1].exists == false
	assert theme_events[1].source_window == 'win-b'
}
