module webview

import os
import sync
import time
import vulpi.ipc

@[heap]
struct PumpCollector {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	collected int
}

fn test_protocol_response_from_file_binary_stream_is_zero_copy() ! {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_webview_stream_test_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer {
		os.rmdir_all(tmp_dir) or {}
	}

	file_path := os.join_path(tmp_dir, 'payload.bin')
	content := 'zero-copy file backed binary payload'
	os.write_file(file_path, content)!

	mut stream_resp := ipc.new_binary_stream_response_file(file_path, 'application/octet-stream',
		{
			'X-Test': '1'
		}, false)!
	proto_resp := protocol_response_from_binary_stream(mut stream_resp, tmp_dir)!
	assert proto_resp.status == 200
	assert proto_resp.file_path == file_path
	assert proto_resp.body.len == 0
	assert proto_resp.total_size == u64(content.len)
	assert proto_resp.headers['X-Test'] == '1'
	assert proto_resp.headers['Content-Length'] == '${content.len}'
}

fn test_protocol_response_from_channel_spools_cleanly() ! {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_webview_spool_ch_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer {
		os.rmdir_all(tmp_dir) or {}
	}

	mut ch := ipc.new_binary_byte_channel('wv-spool-ch', 32 * 1024)!
	mut stream_resp := ipc.new_binary_stream_response_channel(mut ch, 'application/octet-stream',
		map[string]string{})
	spawn fn [mut ch] () {
		ch.push('hello-'.bytes(), 2000) or { return }
		ch.push('streamed-channel'.bytes(), 2000) or { return }
		ch.finish()
	}()
	proto_resp := protocol_response_from_binary_stream(mut stream_resp, tmp_dir)!
	assert proto_resp.status == 200
	assert proto_resp.file_path != ''
	assert os.read_file(proto_resp.file_path)! == 'hello-streamed-channel'
	assert proto_resp.total_size == u64(22)
}

fn test_spool_protocol_request_body_spills_large_payload_and_cleans_on_cancel() ! {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_webview_spool_req_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer {
		os.rmdir_all(tmp_dir) or {}
	}

	large_body := []u8{len: 64 * 1024, init: u8(index & 0xff)}
	proto_req := ProtocolRequest{
		method:  'POST'
		uri:     'vulpi://ipc-bin/__invoke/test.upload'
		headers: {
			'content-type': 'application/octet-stream'
		}
		body:    large_body
	}
	mut stream_req := spool_protocol_request_body('req-1', proto_req, '{}', 8 * 1024,
		tmp_dir)!
	assert stream_req.temp_file_path != ''
	assert os.is_file(stream_req.temp_file_path)
	spool_path := stream_req.temp_file_path
	stream_req.cancel()
	assert !os.is_file(spool_path)
}

fn test_binary_stream_pump_runs_off_ui_thread() ! {
	caller_tid := sync.thread_id()
	mut ch := ipc.new_binary_byte_channel('wv-pump-ch', 32 * 1024)!
	mut resp := ipc.new_binary_stream_response_channel(mut ch, 'application/octet-stream',
		map[string]string{})
	spawn fn [mut ch] () {
		for _ in 0 .. 4 {
			ch.push('chunk-data-'.bytes(), 2000) or { return }
			time.sleep(5 * time.millisecond)
		}
		ch.finish()
	}()

	mut col := &PumpCollector{
		mu: sync.new_mutex()
	}
	mut pump := start_binary_stream_pump(mut resp, 4096, fn [mut col] (slice []u8) ! {
		col.mu.lock()
		col.collected += slice.len
		col.mu.unlock()
	})
	total, worker_tid := pump.wait()!
	assert total == u64(44)
	assert col.collected == 44
	assert worker_tid != 0
	assert worker_tid != caller_tid
}
