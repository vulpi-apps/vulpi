module webview

import os
import vulpi.capabilities

fn test_file_drop_title_validation() {
	validate_drop_title('Drop a file')!
}

fn test_file_drop_invalid_title() {
	for title in ['', 'a\0b', 'a'.repeat(257)] {
		validate_drop_title(title) or {
			assert err.msg().contains('title')
			continue
		}
		assert false
	}
}

fn test_file_drop_closed_zone() {
	mut zone := FileDropZone{}
	zone.close()
	zone.close()
	assert zone.handle == unsafe { nil }
}

fn test_file_drop_event_json_and_bridge_script() {
	ev := FileDropEvent{
		kind:  .drop
		paths: ['/tmp/audio.mp3', '/tmp/café 🦊/track.wav']
		x:     128.5
		y:     256.25
	}
	payload := file_drop_event_json(ev)
	assert payload.contains('"kind":"drop"')
	assert payload.contains('/tmp/audio.mp3')
	assert payload.contains('café')
	script := bridge_file_drop_script(ev)
	assert script.contains('window.__vulpi__.emit("file_drop:event"')
	assert file_drop_kind_name(.enter) == 'enter'
	assert file_drop_kind_name(.over) == 'over'
	assert file_drop_kind_name(.leave) == 'leave'
}

fn test_grant_dropped_paths_and_dragged_pasteboard() {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_drop_grant_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer { os.rmdir_all(tmp_dir) or {} }
	file_path := os.join_path(tmp_dir, 'dropped.txt')
	drop_dir := os.join_path(tmp_dir, 'drop-folder')
	os.mkdir_all(drop_dir) or { panic(err) }
	os.write_file(file_path, 'ok') or { panic(err) }

	mut grants := capabilities.new_grant_registry()
	issued := grant_dropped_paths(mut grants, [file_path, drop_dir], 'main', false)!
	assert issued.len == 2
	assert grants.check(file_path, .read, 'main')
	assert !grants.check(file_path, .write, 'main')
	// H-5: Dropped directories grant read-only dir access (.dir_read), never write.
	assert grants.check(os.join_path(drop_dir, 'sub/item.txt'), .read, 'main')
	assert !grants.check(os.join_path(drop_dir, 'sub/item.txt'), .write, 'main')

	// Headless / idle drag pasteboard returns safely without crashing.
	_ = dragged_file_paths()

	$if linux {
		mut dummy_ctx := &BridgeContext{
			router: unsafe { nil }
		}
		emit_file_drop_event(dummy_ctx, FileDropEvent{
			kind:  .enter
			paths: [file_path, drop_dir]
			x:     10.0
			y:     20.0
		})
		assert dragged_file_paths() == [file_path, drop_dir]
		emit_file_drop_event(dummy_ctx, FileDropEvent{
			kind: .leave
		})
		assert dragged_file_paths().len == 0
	}
}

fn test_file_drop_exceeds_64_paths_without_truncation() {
	mut many_paths := []string{cap: 100}
	for i in 0 .. 100 {
		many_paths << '/tmp/file-drop-item-${i}.txt'
	}
	ev := FileDropEvent{
		kind:           .drop
		paths:          many_paths
		overflow_count: 0
	}
	payload := file_drop_event_json(ev)
	assert payload.contains('file-drop-item-99.txt')
	assert payload.contains('"overflow_count":0')

	$if linux {
		mut dummy_ctx := &BridgeContext{
			router: unsafe { nil }
		}
		emit_file_drop_event(dummy_ctx, FileDropEvent{
			kind:  .enter
			paths: many_paths
		})
		defer {
			emit_file_drop_event(dummy_ctx, FileDropEvent{
				kind: .leave
			})
		}
		dragged := dragged_file_paths()
		assert dragged.len == 100
		assert dragged[0] == '/tmp/file-drop-item-0.txt'
		assert dragged[99] == '/tmp/file-drop-item-99.txt'
	}
}
