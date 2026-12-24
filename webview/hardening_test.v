module webview

import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc

$if linux || macos {
	fn C.fcntl(fd i32, cmd i32, ...int) i32
}

$if linux {
	fn C.g_input_stream_read(stream voidptr, buffer voidptr, count u64, cancellable voidptr, error &voidptr) i64
	fn C.g_input_stream_close(stream voidptr, cancellable voidptr, error &voidptr) bool
}

fn is_fd_open(fd int) bool {
	$if linux || macos {
		return C.fcntl(i32(fd), C.F_GETFD) != -1
	} $else {
		return false
	}
}

fn build_ftyp_box(major string, compat []string) []u8 {
	size := u32(16 + compat.len * 4)
	mut out := []u8{cap: int(size)}
	out << u8((size >> 24) & 0xFF)
	out << u8((size >> 16) & 0xFF)
	out << u8((size >> 8) & 0xFF)
	out << u8(size & 0xFF)
	out << `f`
	out << `t`
	out << `y`
	out << `p`
	for b in major.bytes() {
		out << b
	}
	out << u8(0)
	out << u8(0)
	out << u8(0)
	out << u8(0)
	for c in compat {
		for b in c.bytes() {
			out << b
		}
	}
	return out
}

// test_sniff_mime_type_heic_heif_avif_mp4_m4a_quicktime covers ISO BMFF brands (#246).
fn test_sniff_mime_type_heic_heif_avif_mp4_m4a_quicktime() {
	for brand in ['heic', 'heix', 'hevc', 'hevx'] {
		assert sniff_mime_type(build_ftyp_box(brand, ['mif1']), 'photo.heic') == 'image/heic'
		assert sniff_mime_type(build_ftyp_box(brand, []), '') == 'image/heic'
	}
	assert sniff_mime_type(build_ftyp_box('mif1', ['miaf']), 'photo.heif') == 'image/heif'
	assert sniff_mime_type(build_ftyp_box('msf1', ['miaf']), '') == 'image/heif'
	assert sniff_mime_type(build_ftyp_box('mif1', ['avif', 'miaf']), 'img.avif') == 'image/avif'
	assert sniff_mime_type(build_ftyp_box('mif1', ['heic', 'miaf']), 'img.heic') == 'image/heic'
	assert sniff_mime_type(build_ftyp_box('isom', ['iso2', 'avif']), '') == 'image/avif'
	assert sniff_mime_type(build_ftyp_box('isom', ['iso2', 'mp41']), 'clip.mp4') == 'video/mp4'
	assert sniff_mime_type(build_ftyp_box('M4A ', ['mp42']), 'track.m4a') == 'audio/mp4'
	assert sniff_mime_type(build_ftyp_box('qt  ', ['qt  ']), 'movie.mov') == 'video/quicktime'
	assert mime_type_for_path('photo.heic') == 'image/heic'
	assert mime_type_for_path('photo.heif') == 'image/heif'
}

// test_protocol_fd_streaming_with_range_and_single_close verifies descriptor-based
// file serving, range slicing, symlink immunity, and exact single-close ownership.
fn test_protocol_fd_streaming_with_range_and_single_close() ! {
	$if !windows {
		tmp := os.join_path(os.temp_dir(), 'vulpi_fd_stream_${os.getpid()}')
		os.rmdir_all(tmp) or {}
		os.mkdir_all(tmp)!
		defer { os.rmdir_all(tmp) or {} }

		orig := os.join_path(tmp, 'orig.txt')
		secret := os.join_path(tmp, 'secret.txt')
		os.write_file(orig, '0123456789ABCDEF')!
		os.write_file(secret, 'TOP_SECRET_DATA!')!

		// Open and validate descriptor first, then swap path to a symlink pointing at secret.
		fd := open_protocol_fd_nofollow(orig)!
		os.rm(orig)!
		os.symlink(secret, orig)!

		mut reg := new_protocol_registry()
		reg.register_scheme_handler('fdtest', fn [fd] (req ProtocolRequest) !ProtocolResponse {
			return ProtocolResponse{
				status:    200
				reason:    'OK'
				mime_type: 'text/plain; charset=utf-8'
				file_fd:   fd
			}
		})!
		mut r206 := reg.resolve_request(ProtocolRequest{
			uri:    'fdtest://localhost/file'
			method: 'GET'
			range:  'bytes=4-9'
		})!
		assert r206.status == 206
		assert r206.file_fd == fd
		assert is_fd_open(fd)
		slice := read_protocol_response_slice(r206)!
		assert slice.bytestr() == '456789'
		r206.close_file_fd()
		assert r206.file_fd == -1
		assert !is_fd_open(fd)

		// HEAD closes the descriptor immediately during finalization.
		os.rm(orig)!
		os.write_file(orig, '0123456789ABCDEF')!
		fd_head := open_protocol_fd_nofollow(orig)!
		r_head := stream_protocol_fd(fd_head, 'text/plain', 'HEAD', '', {})!
		assert r_head.status == 200
		assert r_head.file_fd == -1
		assert !is_fd_open(fd_head)

		// 416 unsatisfiable range closes the descriptor immediately.
		fd_416 := open_protocol_fd_nofollow(orig)!
		r_416 := stream_protocol_fd(fd_416, 'text/plain', 'GET', 'bytes=999-1000', {})!
		assert r_416.status == 416
		assert r_416.file_fd == -1
		assert !is_fd_open(fd_416)

		// Duplicate SchemeResponder.reply closes any extra descriptor immediately.
		mut responder := new_scheme_responder(fn (_r ProtocolResponse) {}, fn (_e string) {})
		responder.reply(ProtocolResponse{
			status: 200
			body:   'ok'.bytes()
		})
		fd_dup := open_protocol_fd_nofollow(orig)!
		responder.reply(ProtocolResponse{
			status:  200
			file_fd: fd_dup
		})
		assert !is_fd_open(fd_dup)

		$if linux {
			// Linux VulpiBoundedStream closes fd on normal read + unref AND on early cancel.
			fd_ok := open_protocol_fd_nofollow(orig)!
			stream_ok := C.vulpi_gtk_open_bounded_fd_stream(i32(fd_ok), 2, 4)
			assert stream_ok != unsafe { nil }
			mut buf := [4]u8{}
			mut gerr := unsafe { nil }
			n := unsafe { C.g_input_stream_read(stream_ok, &buf[0], 4, nil, &gerr) }
			assert n == 4
			assert buf[..4].bytestr() == '2345'
			unsafe { C.g_object_unref(stream_ok) }
			assert !is_fd_open(fd_ok)

			// Cancel before reading anything: unref must still close fd exactly once.
			fd_cancel := open_protocol_fd_nofollow(orig)!
			stream_cancel := C.vulpi_gtk_open_bounded_fd_stream(i32(fd_cancel), 0, 16)
			assert stream_cancel != unsafe { nil }
			unsafe { C.g_object_unref(stream_cancel) }
			assert !is_fd_open(fd_cancel)
		}
	}
}

// test_asset_registry_symlink_swap_after_validation_refused ensures swapping a
// validated asset path for a symlink between validation and open serves nothing.
fn test_asset_registry_symlink_swap_after_validation_refused() ! {
	$if windows {
		return
	}
	tmp := os.join_path(os.temp_dir(), 'vulpi_toctou_swap_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }

	p := os.join_path(tmp, 'public.txt')
	secret := os.join_path(tmp, 'secret.txt')
	os.write_file(p, 'PUBLIC_CONTENT')!
	os.write_file(secret, 'PRIVATE_SECRET')!

	mut reg := new_asset_registry()
	asset := reg.register_asset(path: p)!
	mut proto := new_protocol_registry()
	reg.install(mut proto, 'asset')!

	// Step 1: Validation resolves the file and pins nofollow + dev/inode.
	resp := proto.resolve_request(ProtocolRequest{
		uri:    asset.url
		method: 'GET'
	})!
	assert resp.status == 200
	assert resp.file_nofollow
	assert resp.file_dev == asset.dev
	assert resp.file_inode == asset.inode

	// Step 2: Attacker swaps validated path for a symlink after validation.
	os.rm(p)!
	os.symlink(secret, p)!

	// Step 3: Neither V slice reader nor native Linux bounded stream serves secret.
	mut slice_failed := false
	_ := read_protocol_response_slice(resp) or {
		slice_failed = true
		[]u8{}
	}
	assert slice_failed

	$if linux {
		native_stream := C.vulpi_gtk_open_bounded_file_stream_ex(resp.file_path.str,
			resp.range_start, resp.total_size, 1, resp.file_dev, resp.file_inode)
		assert native_stream == unsafe { nil }
	}
}

// test_strict_guards_refusal_and_missing_features verifies guard verification logic.
fn test_strict_guards_refusal_and_missing_features() ! {
	strict_cfg := Config{
		disable_link_preconnect: true
		disable_webrtc:          true
		strict_guards:           true
	}
	// Missing preconnect guard must fail when strict_guards is true.
	mut refused_preconnect := false
	enforce_webview_strict_guards(strict_cfg, GuardStatus{
		disable_preconnect_active: false
		disable_webrtc_active:     true
	}, 'TestEngine') or {
		refused_preconnect = err.msg().contains('disable_link_preconnect')
	}
	assert refused_preconnect

	// Missing WebRTC guard must fail when strict_guards is true.
	mut refused_webrtc := false
	enforce_webview_strict_guards(strict_cfg, GuardStatus{
		disable_preconnect_active: true
		disable_webrtc_active:     false
	}, 'TestEngine') or {
		refused_webrtc = err.msg().contains('disable_webrtc')
	}
	assert refused_webrtc

	// Non-strict allows inactive guards.
	enforce_webview_strict_guards(Config{
		disable_link_preconnect: true
		disable_webrtc:          true
		strict_guards:           false
	}, GuardStatus{}, 'TestEngine')!

	$if linux {
		if !has_display() {
			return
		}
		// Non-strict invalid content rules must open the window and report failure.
		mut cb_done := false
		mut cb_ok := true
		mut cb_err := ''
		cb_done_ptr := &cb_done
		cb_ok_ptr := &cb_ok
		cb_err_ptr := &cb_err
		mut wv := new_linux_webview(Config{
			app_id:                    'dev.vulpi.guardtest'
			title:                     'GuardTest'
			url:                       'about:blank'
			visible:                   false
			disable_link_preconnect:   true
			disable_webrtc:            true
			strict_guards:             false
			content_rules_json:        '{"not":"a valid rule array"}'
			on_content_rules_compiled: fn [cb_done_ptr, cb_ok_ptr, cb_err_ptr] (_wid int, ok bool, msg string) {
				unsafe {
					*cb_ok_ptr = ok
					*cb_err_ptr = msg
					*cb_done_ptr = true
				}
			}
		}) or {
			if err is NoDisplayError {
				return
			}
			return error('non-strict invalid content_rules_json must not fail creation: ${err}')
		}
		defer { wv.close() }

		timer := time.new_stopwatch()
		for !cb_done && timer.elapsed() < 3 * time.second {
			unsafe { C.g_main_context_iteration(nil, false) }
			time.sleep(2 * time.millisecond)
		}
		assert cb_done
		assert !cb_ok
		assert cb_err != ''
		assert !wv.guard_status().content_rules_active

		// A renamed/missing LinkPreconnect feature must yield inactive (0), never active (1).
		unsafe {
			settings := C.webkit_web_view_get_settings(wv.view)
			assert settings != nil
			missing_mask := C.vulpi_gtk_settings_harden_with_features(settings, 1, 0,
				c'RenamedLinkPreconnectFeature', c'PeerConnectionEnabled')
			assert (missing_mask & 1) == 0, 'missing preconnect feature must report inactive'
			ok_mask := C.vulpi_gtk_settings_harden_with_features(settings, 1, 1,
				c'LinkPreconnect', c'PeerConnectionEnabled')
			assert (ok_mask & 1) != 0, 'LinkPreconnect must verify disabled on WebKitGTK'
			assert (ok_mask & 2) != 0, 'WebRTC must verify disabled on WebKitGTK'
		}

		// strict_guards: true with invalid content rules must refuse to start.
		mut strict_failed := false
		mut wv_strict := new_linux_webview(Config{
			app_id:             'dev.vulpi.strictfail'
			title:              'StrictFail'
			url:                'about:blank'
			visible:            false
			strict_guards:      true
			content_rules_json: '{"not":"a valid rule array"}'
		}) or {
			if err is NoDisplayError {
				return
			}
			strict_failed = true
			LinuxWebView{
				bridge_ctx: unsafe { nil }
			}
		}
		if !strict_failed {
			wv_strict.close()
		}
		assert strict_failed
	}
}

// test_request_body_error_length_mismatch_and_413_cors verifies #212.
fn test_request_body_error_length_mismatch_and_413_cors() ! {
	base_req := ProtocolRequest{
		uri:            'vulpi://ipc-bin/__invoke/save'
		method:         'POST'
		headers:        {
			'Origin':         'vulpi://app'
			'Content-Length': '2048'
		}
		request_origin: 'vulpi://app'
	}
	resp_413 := finalize_native_body_error(base_req, 413, 'Payload Too Large',
		format_payload_too_large_message(base_req, 1024), 'payload_too_large')
	assert resp_413.status == 413
	assert resp_413.headers['Access-Control-Allow-Origin'] != ''
	assert resp_413.headers['Access-Control-Expose-Headers'].contains('X-Vulpi-Error-Code')
	assert resp_413.headers['X-Vulpi-Error-Code'] == 'payload_too_large'
	body_413 := resp_413.body.bytestr()
	assert body_413.contains('2048') && body_413.contains('1024')

	// Truncated body vs Content-Length must fail closed with 400 + CORS.
	trunc_req := ProtocolRequest{
		...base_req
		body: 'short'.bytes()
	}
	if err_resp := validate_request_body_length(trunc_req) {
		assert err_resp.status == 400
		assert err_resp.headers['Access-Control-Allow-Origin'] != ''
		assert err_resp.headers['X-Vulpi-Error-Code'] == 'content_length_mismatch'
	} else {
		assert false, 'expected Content-Length mismatch to be rejected'
	}

	// Exact match passes.
	ok_req := ProtocolRequest{
		uri:     'vulpi://ipc-bin/__invoke/save'
		method:  'POST'
		headers: {
			'Content-Length': '5'
		}
		body:    'hello'.bytes()
	}
	assert validate_request_body_length(ok_req) == none

	$if linux {
		// Simulated stream read error (reading from a closed GInputStream) must
		// report read_error == 1 rather than silently returning EOF.
		unsafe {
			mem := C.g_memory_input_stream_new_from_data(c'abcdef', 6, nil)
			assert mem != nil
			mut gerr := voidptr(nil)
			assert C.g_input_stream_close(mem, nil, &gerr)
			if gerr != nil {
				C.g_error_free(gerr)
			}
			mut out_len := i32(0)
			mut too_large := i32(0)
			mut read_err := i32(0)
			raw := C.vulpi_gtk_read_bounded_stream(mem, 1024, &out_len, &too_large, &read_err)
			assert raw == nil
			assert read_err == 1
			assert too_large == 0
			assert out_len == 0
			C.g_object_unref(mem)
		}
	}
}

@[heap]
struct TestBoolChanBox {
	ch chan bool
}

// test_binary_ipc_responder_no_done_ch_and_pool_cleanup verifies #209 and #210.
fn test_binary_ipc_responder_no_done_ch_and_pool_cleanup() ! {
	mut got_count := 0
	mut mu := sync.new_mutex()
	done_box := &TestBoolChanBox{
		ch: chan bool{cap: 16}
	}

	mut pool := new_scheme_worker_pool(fn (req ProtocolRequest) !ProtocolResponse {
		return ProtocolResponse{
			status:    200
			reason:    'OK'
			mime_type: 'application/octet-stream'
			body:      'len=${req.body.len}'.bytes()
		}
	}, SchemeWorkerPoolConfig{
		workers:   2
		queue_cap: 32
	})!

	for i in 0 .. 16 {
		mut sr := new_internal_scheme_responder_raw('POST', '', '*', voidptr(done_box),
			fn (ud voidptr, resp ProtocolResponse) {
				assert resp.status == 200
				assert resp.body.len > 0
				b := &TestBoolChanBox(ud)
				b.ch <- true
			}, fn (_ud voidptr, _reason string) {
				assert false
			}, false)
		assert !sr.has_done_ch
		pool.submit(ProtocolRequest{
			uri:    'test://localhost/${i}'
			method: 'POST'
			body:   []u8{len: 256 * 1024, init: u8(i)}
		}, mut sr)
	}
	for _ in 0 .. 16 {
		_ := <-done_box.ch
		mu.lock()
		got_count++
		mu.unlock()
	}
	assert got_count == 16
	pool.close()
}

// test_invoke_binary_single_transport_and_exposed_error_header verifies #211.
fn test_invoke_binary_single_transport_and_exposed_error_header() {
	assert default_exposed_cors_headers.contains('X-Vulpi-Error-Code')
	js := bridge_script()
	assert js.contains('resp.status === 501 && errCode === "not_binary_handler"')
	assert !js.contains('if (errCode !== "unknown_command")')
	assert !js.contains('if (resp.status === 405 || resp.status === 501)')
}

// test_linux_event_stream_fifo_and_live_delivery verifies #220.
fn test_linux_event_stream_fifo_and_live_delivery() ! {
	line_str := format_event_stream_line('tick', '{"n":1}', false)
	assert line_str == '{"e":"tick","p":{"n":1}}\n'
	line_raw := format_event_stream_line('tick', '{"n":2}', true)
	assert line_raw == '{"e":"tick","p":{"n":2}}\n'

	$if linux {
		stream := unsafe { C.vulpi_gtk_event_stream_new() }
		assert stream != unsafe { nil }
		assert unsafe { C.vulpi_gtk_event_stream_push(stream, line_str.str, u64(line_str.len)) == 1 }
		assert unsafe { C.vulpi_gtk_event_stream_push(stream, line_raw.str, u64(line_raw.len)) == 1 }
		mut buf := []u8{len: 256}
		mut gerr := unsafe { nil }
		n := unsafe { C.g_input_stream_read(stream, buf.data, u64(buf.len), nil, &gerr) }
		assert n == i64(line_str.len + line_raw.len)
		assert buf[..int(n)].bytestr() == line_str + line_raw
		unsafe { C.vulpi_gtk_event_stream_close_and_unref(stream) }
	}
}

// test_live_webkit_cors_413_error_code_once_and_event_stream exercises #211, #212, #219, #220 live.
fn test_live_webkit_cors_413_error_code_once_and_event_stream() ! {
	$if linux {
		if !has_display() {
			return
		}
		mut view := new_linux_webview(Config{
			visible:           false
			max_payload_bytes: 512
		}) or {
			if err is NoDisplayError {
				return
			}
			return err
		}
		defer { view.close() }

		mut router := ipc.new_router()
		mut fail_calls := 0
		fail_calls_ptr := &fail_calls
		router.register_binary_raw('fail_once', fn [fail_calls_ptr] (_req ipc.BinaryRequest) ![]u8 {
			unsafe {
				*fail_calls_ptr = *fail_calls_ptr + 1
			}
			return error('side-effect-failed')
		})
		report := chan string{cap: 1}
		ready := chan bool{cap: 1}
		router.register('ready', fn [ready] (_msg ipc.Message) !string {
			ready <- true
			return 'ok'
		})
		router.register('report', fn [report] (msg ipc.Message) !string {
			report <- msg.payload
			return ''
		})
		mut perms := capabilities.new_permission_set()
		for cmd in ['fail_once', 'ready', 'report', 'no_such'] {
			perms.grant(capabilities.Capability{
				window:  'main'
				command: cmd
				scopes:  ['vulpi://app']
			})
		}
		view.attach_bridge(mut router, perms, 'main', 'vulpi://app')
		mut queue := ipc.new_dispatch_queue(router, 2, 16)!
		view.attach_async_queue(mut queue)
		defer { queue.close() }

		view.load_html('<!doctype html><script>
(async function () {
  const b = window.__vulpi__;
  try {
    // 1. Cross-origin fetch must expose X-Vulpi-Error-Code on 404.
    const r404 = await fetch("vulpi://ipc-bin/__invoke/no_such", {
      method: "POST",
      headers: { "X-Vulpi-Frame-Token": b.frameToken },
      body: new Uint8Array([1, 2])
    });
    if (r404.status !== 404) throw Error("expected 404, got " + r404.status);
    if (r404.headers.get("X-Vulpi-Error-Code") !== "unknown_command") {
      throw Error("missing exposed X-Vulpi-Error-Code: " + r404.headers.get("X-Vulpi-Error-Code"));
    }

    // 2. Oversized body (>512 bytes) must be visible as status 413 with message & error code.
    const big = new Uint8Array(1024);
    const r413 = await fetch("vulpi://ipc-bin/__invoke/fail_once", {
      method: "POST",
      headers: { "X-Vulpi-Frame-Token": b.frameToken },
      body: big
    });
    if (r413.status !== 413) throw Error("expected 413, got " + r413.status);
    if (r413.headers.get("X-Vulpi-Error-Code") !== "payload_too_large") {
      throw Error("expected payload_too_large code, got " + r413.headers.get("X-Vulpi-Error-Code"));
    }
    const msg413 = await r413.text();
    if (!msg413.includes("512")) throw Error("missing limit in 413 text: " + msg413);

    // 3. Failing binary handler invoked via invokeBinary must reject and NEVER retry.
    let failed = false;
    try {
      await b.invokeBinary("fail_once", new Uint8Array([9]));
    } catch (e) {
      failed = String(e).includes("side-effect-failed");
    }
    if (!failed) throw Error("expected fail_once rejection");

    // 4. Listen for 10 streamed native events in order.
    const received = [];
    const donePromise = new Promise((resolve) => {
      b.listen("stream-tick", (p) => {
        received.push(p.n);
        if (received.length === 10) resolve();
      });
    });
    await b.invoke("ready", "");
    await donePromise;
    for (let i = 0; i < 10; i++) {
      if (received[i] !== i) throw Error("event order mismatch at " + i + ": " + received[i]);
    }
    await b.invoke("report", "ok");
  } catch (err) {
    await b.invoke("report", String(err));
  }
})();
</script>')!

		mut emitted := false
		timer := time.new_stopwatch()
		for report.len == 0 && timer.elapsed() < 10 * time.second {
			unsafe { C.g_main_context_iteration(nil, false) }
			if !emitted && ready.len > 0 {
				_ = <-ready
				for i in 0 .. 10 {
					emit_event(view, 'stream-tick', '{"n":${i}}')!
				}
				emitted = true
			}
			time.sleep(time.millisecond)
		}
		assert report.len == 1
		result := <-report
		assert result == 'ok'
		assert fail_calls == 1, 'expected failing binary handler to run once, ran ${fail_calls} times'
	}
}
