module ipc

import io
import os
import sync
import time

@[heap]
struct StreamTestCounter {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	bytes     u64
	chunks    int
	max_chunk int
	tid       u64
}

// SyntheticPatternReader generates `total_bytes` of deterministic bytes in
// bounded chunks without ever allocating the full payload in memory.
@[heap]
struct SyntheticPatternReader {
	total_bytes u64
mut:
	produced u64
	closed   bool
	max_buf  int
}

fn (mut r SyntheticPatternReader) read(mut buf []u8) !int {
	if r.closed || r.produced >= r.total_bytes {
		return io.Eof{}
	}
	if buf.len > r.max_buf {
		r.max_buf = buf.len
	}
	mut rem := r.total_bytes - r.produced
	mut n := u64(buf.len)
	if n > rem {
		n = rem
	}
	for i := 0; i < int(n); i++ {
		buf[i] = u8((r.produced + u64(i)) & 0xff)
	}
	r.produced += n
	return int(n)
}

fn (mut r SyntheticPatternReader) close() {
	r.closed = true
}

fn test_1gib_request_and_response_stream_with_bounded_memory() ! {
	one_gib := u64(1024) * u64(1024) * u64(1024)

	// Direction 1: 1 GiB streaming request consumed in bounded 64 KiB chunks.
	mut req_src := &SyntheticPatternReader{
		total_bytes: one_gib
	}
	mut router := new_router()
	router.register_binary_stream('stream.count_and_echo', fn [one_gib] (mut req BinaryStreamRequest) !BinaryStreamResponse {
		mut buf := []u8{len: default_stream_chunk_bytes}
		mut seen := u64(0)
		mut checksum := u64(0)
		for {
			n := req.read_chunk(mut buf) or {
				if err is io.Eof {
					break
				}
				return err
			}
			if n <= 0 {
				break
			}
			assert buf[0] == u8(seen & 0xff)
			assert buf[n - 1] == u8((seen + u64(n - 1)) & 0xff)
			checksum += u64(buf[0]) + u64(buf[n - 1])
			seen += u64(n)
		}
		assert seen == one_gib
		assert checksum > 0
		req.close()
		// Direction 2: 1 GiB streaming response pumped in bounded 64 KiB chunks.
		mut resp_src := &SyntheticPatternReader{
			total_bytes: one_gib
		}
		return new_binary_stream_response_reader(resp_src, i64(one_gib),
			'application/octet-stream', {
				'X-Vulpi-Count': '${seen}'
			})
	})

	mut req := new_binary_stream_request_from_reader('req-1gib', 'application/octet-stream',
		map[string]string{}, '', i64(one_gib), req_src)
	mut resp := router.dispatch_binary_stream('stream.count_and_echo', mut req)!
	assert resp.headers['X-Vulpi-Count'] == '${one_gib}'
	assert req_src.closed
	assert req_src.max_buf <= default_stream_chunk_bytes

	mut ctr := &StreamTestCounter{
		mu: sync.new_mutex()
	}
	pumped := resp.pump_chunks(default_stream_chunk_bytes, fn [mut ctr] (chunk []u8) ! {
		if chunk.len > ctr.max_chunk {
			ctr.max_chunk = chunk.len
		}
		assert chunk[0] == u8(ctr.bytes & 0xff)
		ctr.bytes += u64(chunk.len)
	})!
	assert pumped == one_gib
	assert ctr.bytes == one_gib
	assert ctr.max_chunk <= default_stream_chunk_bytes
}

fn test_streaming_binary_dispatch_runs_off_caller_thread() ! {
	mut router := new_router()
	caller_tid := sync.thread_id()
	mut ctr := &StreamTestCounter{
		mu: sync.new_mutex()
	}

	router.register_binary_stream('stream.slow', fn [mut ctr] (mut req BinaryStreamRequest) !BinaryStreamResponse {
		ctr.mu.lock()
		ctr.tid = sync.thread_id()
		ctr.mu.unlock()
		time.sleep(40 * time.millisecond)
		data := req.read_all(1024)!
		return new_binary_stream_response_bytes(data, 'application/octet-stream',
			map[string]string{})
	})

	mut q := new_dispatch_queue(router, 2, 16)!
	defer {
		q.close()
	}

	done := chan []u8{cap: 1}
	mut req := new_binary_stream_request_from_bytes('off-ui-1', 'application/octet-stream',
		map[string]string{}, '', 'hello-off-ui'.bytes())
	t0 := time.now()
	q.submit_binary_stream('stream.slow', mut req, fn [done] (ok bool, resp BinaryStreamResponse, err_msg string) {
		assert ok, 'expected ok, got ${err_msg}'
		done <- resp.data
	})!
	submit_elapsed_ms := (time.now() - t0).milliseconds()
	// Submitting returns immediately without blocking the caller/UI thread for the 40ms work.
	assert submit_elapsed_ms < 30

	got := <-done
	assert got.bytestr() == 'hello-off-ui'
	ctr.mu.lock()
	ran_on := ctr.tid
	ctr.mu.unlock()
	assert ran_on != 0
	assert ran_on != caller_tid
}

fn test_cancellation_closes_reader_and_removes_temp_file() ! {
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_ipc_stream_cancel_${os.getpid()}')
	os.rmdir_all(tmp_dir) or {}
	os.mkdir_all(tmp_dir)!
	defer {
		os.rmdir_all(tmp_dir) or {}
	}

	// 1. Spooled temp-file request removes temp file on cancel().
	payload := []u8{len: 128 * 1024, init: u8(index & 0xff)}
	mut src := new_memory_binary_reader(payload)
	mut spooled_req := spool_binary_stream_request('cancel-req', 'application/octet-stream',
		map[string]string{}, '', mut src, 16 * 1024, 0, tmp_dir)!
	assert spooled_req.temp_file_path != ''
	assert os.is_file(spooled_req.temp_file_path)
	spool_path := spooled_req.temp_file_path
	spooled_req.cancel()
	assert spooled_req.is_cancelled()
	assert !os.is_file(spool_path)

	// 2. Reader-backed response closes reader on cancel mid-stream.
	mut rdr := &SyntheticPatternReader{
		total_bytes: 10 * 1024 * 1024
	}
	mut resp := &BinaryStreamResponse{
		...new_binary_stream_response_reader(rdr, 10 * 1024 * 1024, 'application/octet-stream',
			map[string]string{})
	}
	mut ctr := &StreamTestCounter{
		mu: sync.new_mutex()
	}
	mut err_seen := false
	resp.pump_chunks(32 * 1024, fn [mut ctr, mut resp] (_chunk []u8) ! {
		ctr.chunks++
		if ctr.chunks == 2 {
			resp.cancel()
		}
	}) or { err_seen = true }
	assert err_seen
	assert ctr.chunks == 2
	assert rdr.closed

	// 3. Temp-file response removes temp file on cancel() via BinaryStreamStore.
	resp_file := os.join_path(tmp_dir, 'resp_temp.bin')
	os.write_file(resp_file, 'temporary binary response payload')!
	assert os.is_file(resp_file)
	file_resp := new_binary_stream_response_file(resp_file, 'application/octet-stream',
		map[string]string{}, true)!
	mut store := new_binary_stream_store(8)
	id, uri := store.put(file_resp, 1)!
	assert uri == ipc_bin_stream_prefix + id
	assert store.active_count() == 1
	assert store.cancel(id)
	assert store.active_count() == 0
	assert !os.is_file(resp_file)
}

fn test_binary_byte_channel_streams_raw_bytes_with_backpressure_and_cancel() ! {
	mut ch := new_binary_byte_channel('bin-ch-1', 16 * 1024)!
	mut resp := new_binary_stream_response_channel(mut ch, 'application/octet-stream',
		map[string]string{})
	total_chunks := 32
	chunk_size := 4096
	expected_total := u64(total_chunks * chunk_size)

	producer := spawn fn [mut ch, total_chunks, chunk_size] () {
		mut part := []u8{len: chunk_size}
		for i := 0; i < total_chunks; i++ {
			for j := 0; j < chunk_size; j++ {
				part[j] = u8((i + j) & 0xff)
			}
			ch.push(part, 5000) or { return }
		}
		ch.finish()
	}()

	mut ctr := &StreamTestCounter{
		mu: sync.new_mutex()
	}
	pumped := resp.pump_chunks(8192, fn [mut ctr] (slice []u8) ! {
		ctr.bytes += u64(slice.len)
	})!
	producer.wait()
	assert pumped == expected_total
	assert ctr.bytes == expected_total
	assert ch.bytes_sent() == expected_total
	assert ch.bytes_received() == expected_total
	assert ch.buffered_bytes() == 0

	// Cancelled channel wakes blocked producer immediately.
	mut ch2 := new_binary_byte_channel('bin-ch-cancel', 1024)!
	ch2.push([]u8{len: 1024}, 1000)!
	cancel_err := chan string{cap: 1}
	spawn fn [mut ch2, cancel_err] () {
		ch2.push([]u8{len: 1024}, 5000) or {
			cancel_err <- err.msg()
			return
		}
		cancel_err <- ''
	}()
	time.sleep(20 * time.millisecond)
	ch2.cancel()
	got_err := <-cancel_err
	assert got_err.contains('cancelled')
	assert ch2.is_cancelled()
}

fn test_existing_whole_buffer_binary_handlers_keep_working() ! {
	mut router := new_router()
	router.register_binary('legacy.bin', fn (msg Message) ![]u8 {
		return 'legacy:${msg.payload}'.bytes()
	})
	router.register_binary_raw('legacy.raw', fn (req BinaryRequest) ![]u8 {
		mut out := 'raw:'.bytes()
		out << req.data
		return out
	})

	// Legacy dispatch paths keep working unchanged.
	assert router.dispatch_binary(new_message('m1', 'legacy.bin', 'ok'))!.bytestr() == 'legacy:ok'
	assert router.dispatch_binary_raw('legacy.raw', 'm2', 'abc'.bytes(), map[string]string{},
		'')!.bytestr() == 'raw:abc'

	// Streaming dispatch transparently adapts whole-buffer handlers too.
	mut req1 := new_binary_stream_request_from_bytes('m3', 'application/octet-stream',
		map[string]string{}, 'ok2', []u8{})
	resp1 := router.dispatch_binary_stream('legacy.bin', mut req1)!
	assert resp1.kind == .bytes
	assert resp1.data.bytestr() == 'legacy:ok2'

	mut req2 := new_binary_stream_request_from_bytes('m4', 'application/octet-stream',
		map[string]string{}, '', 'xyz'.bytes())
	resp2 := router.dispatch_binary_stream('legacy.raw', mut req2)!
	assert resp2.kind == .bytes
	assert resp2.data.bytestr() == 'raw:xyz'
}
