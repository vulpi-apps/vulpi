// Streaming binary IPC protocol bridge helpers for `vulpi.webview` (#213).
//
// Isolated in its own file so custom URI scheme streaming integrates cleanly
// with `ipc.BinaryStreamRequest` and `ipc.BinaryStreamResponse` without
// modifying unrelated webview backend files.
module webview

import os
import sync
import vulpi.ipc

// default_protocol_spool_threshold_bytes is the request body size above which
// `spool_protocol_request_body` spills into a temporary file instead of RAM.
pub const default_protocol_spool_threshold_bytes = ipc.default_spool_threshold_bytes

@[heap]
struct BinarySpoolWriter {
mut:
	file    os.File
	err_msg string
}

// protocol_response_from_binary_stream converts an `ipc.BinaryStreamResponse`
// into a `ProtocolResponse`:
// - `.file` responses map directly to `ProtocolResponse.file_path` (zero-copy
//   streaming via the OS file-backed scheme path).
// - `.bytes` responses reuse `resp.data` directly with no extra copy.
// - `.reader` and `.channel` responses pump in bounded chunks into a temporary
//   spool file so the UI thread never buffers a multi-gigabyte payload in RAM.
pub fn protocol_response_from_binary_stream(mut resp ipc.BinaryStreamResponse, temp_dir string) !ProtocolResponse {
	mut hdrs := resp.headers.clone()
	mime := if resp.mime_type.trim_space() != '' {
		resp.mime_type
	} else {
		'application/octet-stream'
	}
	if 'Cache-Control' !in hdrs && 'cache-control' !in hdrs {
		hdrs['Cache-Control'] = 'no-store'
	}
	match resp.kind {
		.file {
			size := if resp.total_bytes >= 0 {
				u64(resp.total_bytes)
			} else {
				os.file_size(resp.file_path)
			}
			hdrs['Content-Length'] = '${size}'
			return ProtocolResponse{
				status:      200
				reason:      'OK'
				mime_type:   mime
				headers:     hdrs
				file_path:   resp.file_path
				total_size:  size
				range_start: 0
				range_end:   if size > 0 { size - 1 } else { 0 }
			}
		}
		.bytes {
			hdrs['Content-Length'] = '${resp.data.len}'
			return ProtocolResponse{
				status:     200
				reason:     'OK'
				mime_type:  mime
				body:       resp.data
				headers:    hdrs
				total_size: u64(resp.data.len)
			}
		}
		.reader, .channel {
			base_dir := if temp_dir.trim_space() != '' { temp_dir } else { os.temp_dir() }
			os.mkdir_all(base_dir) or {
				resp.cancel()
				return error('vulpi.webview: failed to create binary stream dir "${base_dir}": ${err.msg()}')
			}
			tok := ipc.generate_binary_id() or {
				resp.cancel()
				return err
			}
			spool_path := os.join_path(base_dir, 'vulpi-ipc-resp-${tok}.bin')
			f := os.create(spool_path) or {
				resp.cancel()
				return error('vulpi.webview: failed to create binary stream spool "${spool_path}": ${err.msg()}')
			}
			mut sw := &BinarySpoolWriter{
				file: f
			}
			total := resp.pump_chunks(ipc.default_stream_chunk_bytes, fn [mut sw] (chunk []u8) ! {
				sw.file.write(chunk) or {
					sw.err_msg = err.msg()
					return err
				}
			}) or {
				sw.file.close()
				os.rm(spool_path) or {}
				if sw.err_msg != '' {
					return error('vulpi.webview: binary stream spool write failed: ${sw.err_msg}')
				}
				return err
			}
			sw.file.close()
			hdrs['Content-Length'] = '${total}'
			return ProtocolResponse{
				status:      200
				reason:      'OK'
				mime_type:   mime
				headers:     hdrs
				file_path:   spool_path
				total_size:  total
				range_start: 0
				range_end:   if total > 0 { total - 1 } else { 0 }
			}
		}
	}
}

// spool_protocol_request_body wraps a `ProtocolRequest` body as an
// `ipc.BinaryStreamRequest`, spilling payloads larger than `max_memory_bytes`
// into a temporary file under `temp_dir` with automatic unlink on close/cancel.
pub fn spool_protocol_request_body(id string, req ProtocolRequest, args_json string, max_memory_bytes int, temp_dir string) !ipc.BinaryStreamRequest {
	mime := req.header('content-type')
	effective_mime := if mime != '' { mime } else { 'application/octet-stream' }
	mem_limit := if max_memory_bytes > 0 {
		max_memory_bytes
	} else {
		default_protocol_spool_threshold_bytes
	}
	if req.body.len <= mem_limit {
		return ipc.new_binary_stream_request_from_bytes(id, effective_mime, req.headers,
			args_json, req.body)
	}
	base_dir := if temp_dir.trim_space() != '' { temp_dir } else { os.temp_dir() }
	os.mkdir_all(base_dir) or {
		return error('vulpi.webview: failed to create request spool dir "${base_dir}": ${err.msg()}')
	}
	tok := ipc.generate_binary_id()!
	spool_path := os.join_path(base_dir, 'vulpi-webview-req-${tok}.bin')
	os.write_file_array(spool_path, req.body) or {
		os.rm(spool_path) or {}
		return error('vulpi.webview: failed to write request spool "${spool_path}": ${err.msg()}')
	}
	return ipc.new_binary_stream_request_from_file(id, effective_mime, req.headers, args_json,
		spool_path, true)
}

// BinaryStreamPump executes a streaming binary response pump asynchronously on
// a worker thread so the UI thread never blocks for large transfers.
@[heap]
pub struct BinaryStreamPump {
mut:
	mu        &sync.Mutex               = sync.new_mutex()
	resp      &ipc.BinaryStreamResponse = unsafe { nil }
	done      chan bool                 = chan bool{cap: 1}
	bytes     u64
	err_msg   string
	worker_id u64
	started   bool
	finished  bool
}

// start_binary_stream_pump spawns a background pump for `resp`, delivering
// bounded chunks to `on_chunk` without blocking the calling UI thread.
pub fn start_binary_stream_pump(mut resp ipc.BinaryStreamResponse, chunk_size int, on_chunk fn ([]u8) !) &BinaryStreamPump {
	mut pump := &BinaryStreamPump{
		mu:      sync.new_mutex()
		resp:    unsafe { &resp }
		done:    chan bool{cap: 1}
		started: true
	}
	spawn fn [mut pump, chunk_size, on_chunk] () {
		tid := sync.thread_id()
		pump.mu.lock()
		pump.worker_id = tid
		mut r := pump.resp
		pump.mu.unlock()
		total := r.pump_chunks(chunk_size, on_chunk) or {
			pump.mu.lock()
			pump.err_msg = err.msg()
			pump.finished = true
			pump.mu.unlock()
			select {
				pump.done <- true {
				}
				else {
				}
			}
			return
		}
		pump.mu.lock()
		pump.bytes = total
		pump.finished = true
		pump.mu.unlock()
		select {
			pump.done <- true {
			}
			else {
			}
		}
	}()
	return pump
}

// cancel aborts the in-flight pump, closing its reader and removing any temp file.
pub fn (mut p BinaryStreamPump) cancel() {
	p.mu.lock()
	mut r := p.resp
	p.mu.unlock()
	if !isnil(r) {
		r.cancel()
	}
}

// wait blocks until the background pump finishes and returns `(bytes_pumped, worker_tid)`.
pub fn (mut p BinaryStreamPump) wait() !(u64, u64) {
	_ := <-p.done
	p.mu.lock()
	defer { p.mu.unlock() }
	if p.err_msg != '' {
		return error(p.err_msg)
	}
	return p.bytes, p.worker_id
}
