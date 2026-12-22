module ipc

import json2
import sync
import time

fn test_binary_dispatch_uses_128bit_csprng_ids() ! {
	mut router := new_router()
	mut store := new_binary_store(1024 * 1024)
	router.attach_binary_store(mut store)
	router.register_binary('bin.echo', fn (msg Message) ![]u8 {
		return msg.payload.bytes()
	})
	raw1 := router.dispatch(new_message('b1', 'bin.echo', 'hello'))!
	raw2 := router.dispatch(new_message('b2', 'bin.echo', 'world'))!
	m1 := json2.decode[json2.Any](raw1)!.as_map()
	m2 := json2.decode[json2.Any](raw2)!.as_map()
	uri1 := m1['__vulpi_bin_uri']!.str()
	uri2 := m2['__vulpi_bin_uri']!.str()
	assert uri1.starts_with(ipc_bin_prefix)
	assert uri2.starts_with(ipc_bin_prefix)
	id1 := uri1[ipc_bin_prefix.len..]
	id2 := uri2[ipc_bin_prefix.len..]
	assert id1 != id2
	assert !id1.starts_with('res-')
	assert id1.len == 32
	assert id2.len == 32
	for ch in id1 {
		assert (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`)
	}
}

fn test_stream_run_tokens_single_terminal_and_cancel_returns_true() ! {
	mut router := new_router()
	tok1 := router.begin_stream('ch-1')!
	assert tok1 > 0
	assert router.is_stream_active('ch-1', tok1)

	// Only one terminal completion succeeds for a given run token.
	fin1 := router.finish_stream('ch-1', tok1, .end)
	assert fin1
	fin1_dup := router.finish_stream('ch-1', tok1, .error)
	assert !fin1_dup
	assert !router.is_stream_active('ch-1', tok1)

	// Reusing the same channel ID yields a distinct run token; old token cannot finish new run.
	tok2 := router.begin_stream('ch-1')!
	assert tok2 != tok1
	assert router.is_stream_active('ch-1', tok2)
	fin_stale := router.finish_stream('ch-1', tok1, .end)
	assert !fin_stale
	assert router.is_stream_active('ch-1', tok2)

	// Cancelling an active stream returns true and prevents duplicate terminal emission.
	cancelled_ch1 := router.cancel('ch-1')
	assert cancelled_ch1
	assert !router.is_stream_active('ch-1', tok2)
	fin_after_cancel := router.finish_stream('ch-1', tok2, .end)
	assert !fin_after_cancel

	// Cancelling an unknown/inactive ID returns false.
	cancelled_missing := router.cancel('never-opened')
	assert !cancelled_missing

	// Registered cancel hook is invoked and can report cancellation.
	mut hook_seen := []string{}
	hook_ptr := &hook_seen
	router.on_cancel(fn [hook_ptr] (id string) bool {
		unsafe {
			(*hook_ptr) << id
		}
		return id == 'ext-stream'
	})
	ext_ok := router.cancel('ext-stream')
	assert ext_ok
	other_ok := router.cancel('other-missing')
	assert !other_ok
	assert hook_seen == ['ext-stream', 'other-missing']
}

fn test_dispatch_queue_submit_binary_and_cancel_active_request() ! {
	caller_tid := sync.thread_id()
	mut router := new_router()
	started := chan bool{cap: 1}
	release := chan bool{cap: 1}

	router.register_binary_raw('bin.worker', fn [caller_tid] (req BinaryRequest) ![]u8 {
		worker_tid := sync.thread_id()
		assert worker_tid != caller_tid
		mut out := req.data.clone()
		out << `:`
		out << req.args_json.bytes()
		return out
	})
	router.register('slow.sync', fn [started, release] (msg Message) !string {
		started <- true
		_ := <-release
		return msg.payload
	})

	mut q := new_dispatch_queue(router, 2, 16)!
	defer { q.close() }

	bin_done := chan []u8{cap: 1}
	q.submit_binary('bin.worker', 'req-bin-1', 'abc'.bytes(), {
		'X-Test': '1'
	}, '{"k":2}', fn [bin_done] (data []u8, err_msg string) {
		assert err_msg == ''
		bin_done <- data
	})!
	got_bin := <-bin_done
	assert got_bin.bytestr() == 'abc:{"k":2}'

	// In-flight DispatchQueue request can be cancelled and cancel() returns true.
	req_done := chan string{cap: 1}
	q.submit(new_message('in-flight-1', 'slow.sync', 'ok'), 0, fn [req_done] (_id string, res string, err_msg string) {
		req_done <- '${res}|${err_msg}'
	})!
	_ := <-started
	in_flight_cancelled := router.cancel('in-flight-1')
	assert in_flight_cancelled
	release <- true
	select {
		_ := <-req_done {
		}
		500 * time.millisecond {
			assert false, 'timed out waiting for slow.sync'
		}
	}
}
