module single_instance

import os
import sync
import time
import vulpi.plugins.deep_link
import vulpi.plugins.hosts

struct MockFocusWindowHost {
mut:
	mu      sync.Mutex
	shown   int
	focused int
}

fn (mut h MockFocusWindowHost) set_window_title(_window_id int, _title string) ! {}

fn (mut h MockFocusWindowHost) show_window(_window_id int) ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	h.shown++
}

fn (mut h MockFocusWindowHost) hide_window(_window_id int) ! {}

fn (mut h MockFocusWindowHost) focus_window(_window_id int) ! {
	h.mu.lock()
	defer { h.mu.unlock() }
	h.focused++
}

fn (mut h MockFocusWindowHost) is_window_focused(_window_id int) !bool {
	return true
}

fn (mut h MockFocusWindowHost) set_window_size(_window_id int, _w int, _h int, _logical bool) ! {}

fn (mut h MockFocusWindowHost) set_window_position(_window_id int, _x int, _y int, _logical bool) ! {}

fn (mut h MockFocusWindowHost) maximize_window(_window_id int) ! {}

fn (mut h MockFocusWindowHost) unmaximize_window(_window_id int) ! {}

fn (mut h MockFocusWindowHost) minimize_window(_window_id int) ! {}

fn (mut h MockFocusWindowHost) is_window_maximized(_window_id int) !bool {
	return false
}

fn (mut h MockFocusWindowHost) is_window_minimized(_window_id int) !bool {
	return false
}

fn (mut h MockFocusWindowHost) is_window_fullscreen(_window_id int) !bool {
	return false
}

fn (mut h MockFocusWindowHost) set_window_fullscreen(_window_id int, _enabled bool) ! {}

fn (mut h MockFocusWindowHost) window_inner_size(_window_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{}
}

fn (mut h MockFocusWindowHost) window_outer_size(_window_id int) !hosts.WindowSizePayload {
	return hosts.WindowSizePayload{}
}

fn (mut h MockFocusWindowHost) window_outer_position(_window_id int) !hosts.WindowPositionPayload {
	return hosts.WindowPositionPayload{}
}

fn (mut h MockFocusWindowHost) window_scale_factor(_window_id int) !f64 {
	return 1.0
}

fn (mut h MockFocusWindowHost) available_monitors(_window_id int) ![]hosts.WindowMonitorPayload {
	return []hosts.WindowMonitorPayload{}
}

fn (mut h MockFocusWindowHost) primary_monitor(_window_id int) !hosts.WindowMonitorPayload {
	return hosts.WindowMonitorPayload{}
}

fn (mut h MockFocusWindowHost) open_devtools(_window_id int) ! {}

fn (mut h MockFocusWindowHost) gdk_backend(_window_id int) string {
	return 'wayland'
}

fn (mut h MockFocusWindowHost) close_window(_window_id int) ! {}

fn test_single_instance_forwards_args_cwd_focuses_window_and_pushes_deep_links() ! {
	app_id := 'dev.vulpi.si_test_${os.getpid()}'
	sock_dir := os.join_path(os.temp_dir(), 'vulpi-si-t-${os.getpid()}')
	os.mkdir_all(os.temp_dir())!
	os.rmdir_all(sock_dir) or {}
	defer { os.rmdir_all(sock_dir) or {} }

	mut wh := &MockFocusWindowHost{}
	mut dl := deep_link.new_manager([
		deep_link.SchemeRule{
			scheme:    'vulpiapp'
			authority: 'open'
		},
	])!

	mut page_links := [][]string{}
	page_links_ptr := &page_links
	mut mu := sync.new_mutex()
	dl.set_page_sink(fn [mut mu, page_links_ptr] (urls []string) {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			(*page_links_ptr) << urls
		}
	})

	mut received_args := []string{}
	mut received_cwd := ''
	args_ptr := &received_args
	cwd_ptr := &received_cwd

	mut primary := new_manager()
	defer { primary.close() }

	st1 := primary.start(
		app_id:              app_id
		args:                ['vulpiapp://open/cold-start']
		has_explicit_args:   true
		cwd:                 '/tmp'
		focus_main_window:   true
		window_host:         wh
		deep_links:          dl
		socket_dir_override: sock_dir
		on_second_instance:  fn [mut mu, args_ptr, cwd_ptr] (args []string, cwd string) {
			mu.lock()
			defer { mu.unlock() }
			unsafe {
				*args_ptr = args.clone()
				*cwd_ptr = cwd
			}
		}
	)!
	assert st1.active && st1.is_primary && !st1.forwarded

	// Cold-start link is queued until get_current() marks the page ready.
	assert dl.pending_count() == 1
	assert dl.get_current() == ['vulpiapp://open/cold-start']
	mu.lock()
	assert page_links.len == 1
	assert page_links[0] == ['vulpiapp://open/cold-start']
	mu.unlock()

	// Second instance forwards args, cwd, and a deep link (plus an undeclared scheme).
	mut secondary := new_manager()
	st2 := secondary.start(
		app_id:              app_id
		args:                ['--open', 'file.md', 'vulpiapp://open/from-second', 'evil://inject']
		has_explicit_args:   true
		cwd:                 '/work/project'
		socket_dir_override: sock_dir
	)!
	assert st2.active && !st2.is_primary && st2.forwarded

	// Wait briefly for the push listener thread (zero polling by user code).
	for _ in 0 .. 50 {
		mu.lock()
		done := received_cwd != ''
		mu.unlock()
		if done {
			break
		}
		time.sleep(20 * time.millisecond)
	}

	mu.lock()
	assert received_cwd == '/work/project'
	assert received_args == ['--open', 'file.md', 'vulpiapp://open/from-second', 'evil://inject']
	assert page_links.len == 2
	assert page_links[1] == ['vulpiapp://open/from-second']
	mu.unlock()

	wh.mu.lock()
	assert wh.shown >= 1
	assert wh.focused >= 1
	wh.mu.unlock()
	assert dl.rejected_count() == 1
}

fn test_single_instance_rejects_oversize_and_invalid_payloads() ! {
	// Over-limit argument count rejected.
	mut big_args := []string{cap: max_forwarded_args + 2}
	for i in 0 .. max_forwarded_args + 2 {
		big_args << 'a${i}'
	}
	mut rejected := false
	encode_payload(SecondInstancePayload{
		args: big_args
		cwd:  '/tmp'
	}) or { rejected = true }
	assert rejected

	// Truncated/oversize wire payload rejected by decoder.
	rejected = false
	decode_payload('{"args":[]}', true) or { rejected = err.msg() == 'oversize' }
	assert rejected

	// Invalid app_id rejected.
	rejected = false
	validate_app_id('NoDotsOrCaps') or { rejected = true }
	assert rejected
}
