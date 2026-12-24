module ipc

import encoding.base64
import json2
import time

// echo_handler returns the payload prefixed with `echo:`.
fn echo_handler(msg Message) !string {
	return 'echo:${msg.payload}'
}

// fail_handler always returns an error.
fn fail_handler(_msg Message) !string {
	return error('handler failed')
}

// slow_handler sleeps briefly before returning.
fn slow_handler(msg Message) !string {
	time.sleep(80 * time.millisecond)
	return 'slow:${msg.payload}'
}

// test_dispatch_registered_command covers routing to a known handler.
fn test_dispatch_registered_command() {
	mut router := new_router()
	router.register('echo', echo_handler)
	assert router.has_handler('echo')
	result := router.dispatch(new_message('1', 'echo', 'hello'))!
	assert result == 'echo:hello'
}

// test_dispatch_unknown_command_fails_closed covers the unknown
// command error on an empty and on a populated router.
fn test_dispatch_unknown_command_fails_closed() {
	mut router := new_router()
	router.dispatch(new_message('1', 'nope', '')) or {
		assert err.msg().contains('unknown command')
	}
	router.register('echo', echo_handler)
	router.dispatch(new_message('2', 'nope', '')) or {
		assert err.msg().contains('unknown command')
		return
	}
	assert false, 'expected unknown command error'
}

// test_dispatch_empty_command_fails covers the empty command error.
fn test_dispatch_empty_command_fails() {
	router := new_router()
	router.dispatch(new_message('1', '', '')) or {
		assert err.msg().contains('empty command')
		return
	}
	assert false, 'expected empty command error'
}

// test_dispatch_propagates_handler_error covers handler error propagation.
fn test_dispatch_propagates_handler_error() {
	mut router := new_router()
	router.register('fail', fail_handler)
	router.dispatch(new_message('1', 'fail', '')) or {
		assert err.msg().contains('handler failed')
		return
	}
	assert false, 'expected handler error'
}

// test_unregister_removes_handler covers removal then fail-closed dispatch.
fn test_unregister_removes_handler() {
	mut router := new_router()
	router.register('echo', echo_handler)
	router.unregister('echo')
	assert !router.has_handler('echo')
	router.dispatch(new_message('1', 'echo', 'x')) or {
		assert err.msg().contains('unknown command')
		return
	}
	assert false, 'expected unknown command error'
}

// test_correlation_by_id covers tracking and completing a request by id.
fn test_correlation_by_id() {
	mut router := new_router()
	router.register('echo', echo_handler)
	result := router.send(new_message('req-1', 'echo', 'ping'))!
	assert result == 'echo:ping'
	assert router.is_pending('req-1')
	pending := router.pending('req-1')!
	assert pending.command == 'echo'
	request := router.complete(new_message('req-1', 'echo', 'pong'))!
	assert request.id == 'req-1'
	assert request.payload == 'ping'
	assert !router.is_pending('req-1')
}

// test_complete_unknown_id_fails covers correlation failure for an
// id that was never tracked.
fn test_complete_unknown_id_fails() {
	mut router := new_router()
	router.complete(new_message('missing', 'echo', '')) or {
		assert err.msg().contains('unknown request id')
		return
	}
	assert false, 'expected unknown request id error'
}

// test_track_rejects_duplicate_and_empty_id covers correlation id rules.
fn test_track_rejects_duplicate_and_empty_id() {
	mut router := new_router()
	router.track(new_message('req-1', 'echo', ''))!
	router.track(new_message('req-1', 'echo', '')) or {
		assert err.msg().contains('duplicate request id')
	}
	router.track(new_message('', 'echo', '')) or {
		assert err.msg().contains('empty request id')
		return
	}
	assert false, 'expected empty request id error'
}

// test_router_concurrent_dispatch_and_tracking covers thread-safety across workers.
fn test_router_concurrent_dispatch_and_tracking() {
	mut router := new_router()
	router.register('echo', echo_handler)
	mut threads := []thread bool{}
	for w in 0 .. 8 {
		threads << spawn fn (mut r Router, worker int) bool {
			for i in 0 .. 25 {
				id := 'w-${worker}-${i}'
				res := r.send(new_message(id, 'echo', '${i}')) or { return false }
				if res != 'echo:${i}' {
					return false
				}
				r.complete(new_message(id, 'echo', 'ok')) or { return false }
			}
			return true
		}(mut router, w)
	}
	for t in threads {
		ok := t.wait()
		assert ok
	}
	assert router.pending_count() == 0
}

// test_timeout_and_pending_eviction covers timeout dispatch and leak-free eviction.
fn test_timeout_and_pending_eviction() {
	mut router := new_router()
	router.register('slow', slow_handler)
	router.register('echo', echo_handler)
	assert router.dispatch_with_timeout(new_message('fast-1', 'echo', 'ok'), 200)! == 'echo:ok'

	mut got_timeout := false
	router.send_with_timeout(new_message('slow-1', 'slow', 'x'), 15) or {
		got_timeout = err.msg().contains('timed out')
	}
	assert got_timeout
	assert !router.is_pending('slow-1')
	assert router.pending_count() == 0

	// Deterministic sweep_expired via explicit timestamps.
	router.track_with_timeout_at(new_message('t1', 'echo', ''), 100, 1000)!
	router.track_with_timeout_at(new_message('t2', 'echo', ''), 500, 1000)!
	evicted_early := router.evict_expired(1100)
	assert evicted_early == ['t1']
	assert !router.is_pending('t1')
	assert router.is_pending('t2')
	evicted_later := router.evict_expired(1600)
	assert evicted_later == ['t2']
	assert router.pending_count() == 0
}

fn test_expiry_scan_tracks_only_positive_timeouts() ! {
	mut router := new_router()
	plain := new_message('plain', 'echo', 'a')
	negative := new_message('negative', 'echo', 'b')
	router.track(plain)!
	router.track_with_timeout(negative, -1)!
	router.track_with_timeout_at(new_message('timed', 'echo', ''), 25, 100)!
	assert router.pending_count() == 3
	assert router.state.pending_meta.len == 1
	assert router.evict_expired(125) == ['timed']
	assert router.complete(plain)! == plain
	assert router.complete(negative)! == negative
	assert router.pending_count() == 0
}

fn test_completed_request_id_can_be_reused_without_timeout() ! {
	mut router := new_router()
	msg := new_message('reused', 'echo', 'a')
	router.track_with_timeout_at(msg, 10, 100)!
	assert router.complete(msg)! == msg
	router.track_with_timeout_at(msg, 0, 105)!
	assert router.state.pending_meta.len == 0
	assert router.evict_expired(110).len == 0
	assert router.complete(msg)! == msg
}

// test_cancellation_evicts_pending_and_stops_dispatch covers ipc.cancel semantics.
fn test_cancellation_evicts_pending_and_stops_dispatch() {
	mut router := new_router()
	router.register('echo', echo_handler)
	router.track(new_message('c-1', 'echo', 'hi'))!
	assert router.cancel('c-1')
	assert !router.is_pending('c-1')
	assert router.is_cancelled('c-1')
	mut denied := false
	router.dispatch(new_message('c-1', 'echo', 'hi')) or {
		denied = err.msg().contains('cancelled')
	}
	assert denied
	router.clear_cancelled('c-1')
	assert !router.is_cancelled('c-1')
	assert router.dispatch(new_message('c-1', 'echo', 'hi'))! == 'echo:hi'

	// Bounded cancellation table evicts oldest tombstones past max_cancelled_tombstones.
	for i in 0 .. max_cancelled_tombstones + 64 {
		router.cancel('bound-${i}')
	}
	assert !router.is_cancelled('bound-0')
	assert router.is_cancelled('bound-${max_cancelled_tombstones + 63}')
}

// test_async_dispatch_queue covers bounded worker pool execution and close.
fn test_async_dispatch_queue() {
	mut router := new_router()
	router.register('echo', echo_handler)
	mut queue := new_dispatch_queue(router, 2, 16)!
	done := chan string{cap: 4}
	// Exercise dispatch_async directly first.
	router.dispatch_async(new_message('a-0', 'echo', 'direct'), 200, fn [done] (id string, res string, err_msg string) {
		done <- '${id}:${res}:${err_msg}'
	})
	got_direct := <-done
	assert got_direct == 'a-0:echo:direct:'

	mut results := []string{}
	for i in 0 .. 4 {
		queue.submit(new_message('q-${i}', 'echo', '${i}'), 200, fn [done] (id string, res string, err_msg string) {
			done <- '${id}=${res}:${err_msg}'
		})!
	}
	for _ in 0 .. 4 {
		entry := <-done
		assert entry.ends_with(':')
		results << entry
	}
	queue.close()
	assert results.len == 4
}

fn test_streaming_channel_reuses_event_names_across_credit_windows() {
	mut ch := new_channel('feed:α', 1)!
	first := ch.send_data('one')!
	ack := ch.ack_credits(1)!
	second := ch.send_data('two')!
	next_ack := ch.ack_credits(1)!
	assert first.event == 'channel:feed:α:data'
	assert ack.event == 'channel:feed:α:ack'
	assert first.event.str == second.event.str
	assert ack.event.str == next_ack.event.str
	assert second.seq == 3
	assert next_ack.seq == 4
	assert ch.buffered_frames() == [first, second]
}

// test_streaming_channel_backpressure_and_cancel covers Channel frames, acks, and cancel.
fn test_streaming_channel_backpressure_and_cancel() {
	mut router := new_router()
	mut ch := router.open_channel('stream-1', 2)!
	assert router.channel_count() == 1
	f1 := ch.send_data('chunk-1')!
	assert f1.event == 'channel:stream-1:data'
	assert f1.seq == 1
	assert ch.available_credits() == 1
	f2 := ch.send_data('chunk-2')!
	assert f2.seq == 2
	assert ch.available_credits() == 0

	mut blocked := false
	ch.send_data('chunk-3') or { blocked = err.msg().contains('backpressure') }
	assert blocked

	ack := router.ack_channel('stream-1', 2)!
	assert ack.event == 'channel:stream-1:ack'
	assert ch.available_credits() == 2
	f3 := ch.send_data('chunk-3')!
	assert f3.payload == 'chunk-3'

	end_frame := router.close_channel('stream-1')!
	assert end_frame.event == 'channel:stream-1:end'
	assert ch.is_closed()
	assert router.channel_count() == 0

	// Cancellation closes channel and prevents further sends.
	mut ch2 := router.open_channel('stream-2', 4)!
	assert router.cancel('stream-2')
	assert ch2.is_cancelled()
	assert ch2.is_closed()
	assert router.channel_count() == 0

	// Fail emits channel:<id>:error.
	mut ch3 := new_channel('stream-3', 4)!
	err_frame := ch3.fail('boom')!
	assert err_frame.event == 'channel:stream-3:error'
	assert err_frame.payload == 'boom'
	encoded := encode_channel_frame(err_frame)
	decoded := decode_channel_frame(encoded, 4096)!
	assert decoded.channel_id == 'stream-3'
	assert decoded.payload == 'boom'
}

// test_binary_envelope_chunking_and_store covers binary IPC transport.
fn test_binary_envelope_chunking_and_store() {
	raw_bytes := [u8(0), 1, 2, 255, 128, 64, 32, 16, 8, 4]
	payload := BinaryPayload{
		id:        'bin-1'
		mime_type: 'application/octet-stream'
		data:      raw_bytes
	}
	wire := encode_binary_envelope(payload)!
	decoded := decode_binary_envelope(wire, 1024)!
	assert decoded.id == 'bin-1'
	assert decoded.data == raw_bytes

	// Oversized envelope is rejected before base64 decode.
	mut oversize := false
	decode_binary_envelope(wire, 4) or { oversize = err.msg().contains('exceeds') }
	assert oversize

	// Chunk and reassemble out-of-order.
	chunks := chunk_binary_payload(payload, 3)!
	assert chunks.len == 4
	mut assembler := new_binary_assembler(1024)
	step1 := assembler.add_chunk(chunks[2])!
	assert !step1.complete
	step2 := assembler.add_chunk(chunks[0])!
	assert !step2.complete
	step3 := assembler.add_chunk(chunks[3])!
	assert !step3.complete
	step4 := assembler.add_chunk(chunks[1])!
	assert step4.complete
	assert step4.payload.data == raw_bytes
	assert assembler.pending_count() == 0

	// BinaryStore tracks capacity and cleans up on take().
	mut store := new_binary_store(16)
	uri := store.put(payload)!
	assert uri == 'vulpi://ipc-bin/bin-1'
	assert store.total_bytes_used() == 10
	mut full := false
	store.put(BinaryPayload{ id: 'bin-2', data: [u8(1), 2, 3, 4, 5, 6, 7] }) or {
		full = err.msg().contains('capacity')
	}
	assert full
	taken := store.take('bin-1')!
	assert taken.data == raw_bytes
	assert store.total_bytes_used() == 0
}

fn test_single_chunk_assembly_returns_decoded_bytes_and_mime() {
	mut assembler := new_binary_assembler(3)
	result := assembler.add_chunk(BinaryChunk{
		id:           'one'
		total_chunks: 1
		total_bytes:  3
		mime_type:    'text/plain'
		data_b64:     'YWJj'
		is_last:      true
	})!
	assert result.complete
	assert result.payload.id == 'one'
	assert result.payload.mime_type == 'text/plain'
	assert result.payload.data == 'abc'.bytes()
	assert assembler.pending_count() == 0
}

fn test_empty_chunk_assembly_uses_default_mime() {
	mut assembler := new_binary_assembler(1)
	result := assembler.add_chunk(BinaryChunk{ id: 'empty', total_chunks: 1, is_last: true })!
	assert result.complete
	assert result.payload.data.len == 0
	assert result.payload.mime_type == 'application/octet-stream'
	assert assembler.pending_count() == 0
}

fn test_single_chunk_rejects_decoded_size_over_limit() {
	mut assembler := new_binary_assembler(2)
	mut rejected := false
	assembler.add_chunk(BinaryChunk{
		id:           'oversize'
		total_chunks: 1
		total_bytes:  2
		data_b64:     'YWJj'
	}) or { rejected = err.msg().contains('exceeds max_bytes') }
	assert rejected
	assert assembler.pending_count() == 0
}

fn test_single_chunk_cannot_replace_pending_transfer() {
	mut assembler := new_binary_assembler(4)
	payload := BinaryPayload{ id: 'same', data: 'abcd'.bytes() }
	parts := chunk_binary_payload(payload, 2)!
	whole := chunk_binary_payload(payload, 4)!
	assert !assembler.add_chunk(parts[1])!.complete
	mut rejected := false
	assembler.add_chunk(whole[0]) or { rejected = err.msg().contains('inconsistent chunk metadata') }
	assert rejected
	assert assembler.pending_count() == 1
	result := assembler.add_chunk(parts[0])!
	assert result.complete
	assert result.payload.data == payload.data
	assert assembler.pending_count() == 0
}

// test_schema_and_typescript_codegen covers CommandSpec, JSON Schema, and TS generation.
fn test_schema_and_typescript_codegen() {
	mut router := new_router()
	spec_read := CommandSpec{
		command:         'fs.read'
		description:     'Read a scoped text file.'
		capability:      'fs.read'
		payload_format:  'text'
		input_type_name: 'FsReadInput'
		input_fields:    [
			FieldSpec{
				name: 'path'
				kind: .string_type
			},
		]
		output_kind:     .string_type
	}
	spec_os := CommandSpec{
		command:          'os.info'
		description:      'Return host operating system info.'
		capability:       'os.info'
		payload_format:   'empty'
		output_type_name: 'OsInfo'
		output_fields:    [
			FieldSpec{
				name: 'os_name'
				kind: .string_type
			},
			FieldSpec{
				name: 'arch'
				kind: .string_type
			},
		]
	}
	router.register_spec(spec_os)!
	router.register_spec(spec_read)!
	// Specs must be returned deterministically sorted by command.
	specs := router.specs()
	assert specs.len == 2
	assert specs[0].command == 'fs.read'
	assert specs[1].command == 'os.info'

	schema_json := export_json_schema(specs)
	decoded := json2.decode[json2.Any](schema_json)!
	assert decoded.as_map()['title']!.str() == 'Vulpi IPC Command Schema'

	ts_a := generate_typescript_bindings(specs)
	ts_b := generate_typescript_bindings([spec_read, spec_os])
	assert ts_a == ts_b
	assert ts_a.contains('export interface OsInfo')
	assert ts_a.contains("'fs.read': { input: FsReadInput; output: string };")
	assert ts_a.contains('async fsRead(input: FsReadInput): Promise<string>')
	assert ts_a.contains('async osInfo(): Promise<OsInfo>')

	dts := generate_typescript_dts(specs)
	assert dts.contains('export declare function createTypedClient(invoker: VulpiInvoker): VulpiTypedClient;')
}

fn test_dispatch_queue_close_from_inside_worker_does_not_deadlock() {
	mut router := new_router()
	mut queue := new_dispatch_queue(router, 2, 8)!
	mut queue_ptr := queue
	done := chan string{cap: 1}
	router.register('self.close', fn [mut queue_ptr] (_msg Message) !string {
		queue_ptr.close()
		return 'closed-from-worker'
	})
	queue.submit(new_message('sc-1', 'self.close', '{}'), 1000, fn [done] (_id string, res string, err_msg string) {
		done <- '${res}:${err_msg}'
	})!
	select {
		got := <-done {
			assert got == 'closed-from-worker:'
		}
		2000 * time.millisecond {
			assert false, 'DispatchQueue.close() deadlocked when invoked from inside a worker'
		}
	}
	// Second close call from caller thread must also be idempotent and non-blocking.
	queue.close()
}

fn test_binary_envelope_matches_json_wire_format() {
	id := 'blob"\\\n\tα'
	mime := 'text/plain; charset="utf-8"'
	for data in [[]u8{}, [u8(255)], [u8(251), 255], [u8(251), 255, 0], []u8{len: 256, init: u8(index)}] {
		wire := encode_binary_envelope(BinaryPayload{
			id:        id
			mime_type: mime
			data:      data
		})!
		assert wire == json2.encode(BinaryEnvelope{
			id:          id
			mime_type:   mime
			total_bytes: data.len
			data_b64:    base64.encode(data)
		})
		decoded := decode_binary_envelope(wire, 1024)!
		assert decoded.id == id
		assert decoded.mime_type == mime
		assert decoded.data == data
	}
}

fn test_binary_envelope_metadata_matches_json_for_every_ascii_byte() ! {
	for byte in 0 .. 128 {
		value := [u8(97), u8(byte), u8(98)].bytestr()
		for field in ['id', 'mime'] {
			id := if field == 'id' { value } else { 'blob' }
			mime := if field == 'mime' { value } else { 'text/plain' }
			wire := encode_binary_envelope(BinaryPayload{ id: id, mime_type: mime })!
			assert wire == json2.encode(BinaryEnvelope{ id: id, mime_type: mime })
		}
	}
}

fn test_binary_envelope_metadata_length_boundary() ! {
	for size in [128, 129] {
		id := 'x'.repeat(size)
		wire := encode_binary_envelope(BinaryPayload{ id: id, mime_type: 'image/png' })!
		assert wire == json2.encode(BinaryEnvelope{ id: id, mime_type: 'image/png' })
	}
}

fn test_binary_envelope_blank_mime_defaults_to_octet_stream() {
	wire := encode_binary_envelope(BinaryPayload{
		id:        'blob'
		mime_type: '  '
		data:      [u8(0)]
	})!
	assert wire == '{"id":"blob","mime_type":"application/octet-stream","total_bytes":1,"data_b64":"AA=="}'
}

fn test_async_handler_frees_dispatch_worker_immediately() {
	mut router := new_router()
	started := chan string{cap: 6}
	release := chan bool{cap: 6}
	router.register_async('slow.async', fn [started, release] (msg Message, reply AsyncReply) {
		started <- msg.id
		spawn fn [msg, reply, release] () {
			_ = <-release
			reply('async:${msg.payload}', '')
			// Duplicate replies must be safely ignored.
			reply('duplicate', 'err')
		}()
	})
	assert router.has_handler('slow.async')
	assert router.has_async_handler('slow.async')

	// Only 1 worker thread, yet 4 async requests can be active concurrently
	// because the async handler frees the worker immediately.
	mut q := new_dispatch_queue(router, 1, 8)!
	assert q.worker_count() == 1
	assert q.queue_capacity() == 8
	defer { q.close() }

	done := chan string{cap: 4}
	for i in 0 .. 4 {
		q.submit(new_message('ar-${i}', 'slow.async', '${i}'), 0, fn [done] (id string, res string, err_msg string) {
			done <- '${id}=${res}:${err_msg}'
		})!
	}
	for _ in 0 .. 4 {
		select {
			_ := <-started {
			}
			2000 * time.millisecond {
				assert false, 'async handler blocked dispatch worker'
			}
		}
	}
	for _ in 0 .. 4 {
		release <- true
	}
	mut got := []string{}
	for _ in 0 .. 4 {
		got << <-done
	}
	got.sort()
	assert got == ['ar-0=async:0:', 'ar-1=async:1:', 'ar-2=async:2:', 'ar-3=async:3:']
	assert q.in_flight_count() == 0
}

fn test_dispatch_queue_releases_slot_on_handler_error() {
	mut router := new_router()
	router.register('fail', fail_handler)
	mut q := new_dispatch_queue(router, 1, 4)!
	defer { q.close() }
	done := chan string{cap: 2}
	q.submit(new_message('e-1', 'fail', ''), 200, fn [done] (id string, _res string, err_msg string) {
		done <- '${id}:${err_msg}'
	})!
	q.submit(new_message('e-2', 'missing', ''), 200, fn [done] (id string, _res string, err_msg string) {
		done <- '${id}:${err_msg}'
	})!
	first := <-done
	second := <-done
	assert first.contains('handler failed')
	assert second.contains('unknown command')
	time.sleep(10 * time.millisecond)
	assert q.in_flight_count() == 0
}

fn test_register_binary_one_shot_store_and_metadata_headers() {
	mut store := new_binary_store(default_max_binary_store_bytes)
	mut router := new_router()
	router.attach_binary_store(mut store)
	router.register_binary('bytes.echo', fn (msg Message) ![]u8 {
		return msg.payload.bytes()
	})
	assert router.has_handler('bytes.echo')
	assert router.has_binary_handler('bytes.echo')

	raw_direct := router.dispatch_binary(new_message('b-1', 'bytes.echo', 'raw-ok'))!
	assert raw_direct == 'raw-ok'.bytes()

	uri_json := router.dispatch(new_message('b-2', 'bytes.echo', 'one-shot'))!
	assert uri_json.contains('"__vulpi_bin_uri":"vulpi://ipc-bin/')
	assert uri_json.contains('"bytes":8')
	token := uri_json.all_after('vulpi://ipc-bin/').all_before('"')
	assert token.len == 32
	assert !token.starts_with('res-')
	for ch in token {
		assert (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`)
	}
	got := store.get_or_consume(token)!
	assert got.data == 'one-shot'.bytes()
	assert store.total_bytes_used() == 0

	// Second consume fails because one-shot entry was evicted on first read.
	mut missing := false
	store.consume(token) or { missing = true }
	assert missing

	// decode_binary_request extracts optional headers and args metadata cleanly.
	req_json := '{"id":"r1","mime_type":"image/png","total_bytes":3,"data_b64":"YWJj","headers":{"X-Root":"app","X-Path":"a.png"},"args":{"overwrite":true}}'
	req := decode_binary_request(req_json, 1024)!
	assert req.id == 'r1'
	assert req.mime_type == 'image/png'
	assert req.data == 'abc'.bytes()
	assert req.headers['X-Root'] == 'app'
	assert req.headers['X-Path'] == 'a.png'
	assert req.args_json.contains('"overwrite":true')

	// dispatch_binary_raw preserves raw data, headers, and args_json for both RawBinaryHandler and BinaryHandler.
	router.register_binary_raw('bytes.raw', fn (breq BinaryRequest) ![]u8 {
		mut out := breq.data.clone()
		out << `|`
		out << breq.args_json.bytes()
		out << `|`
		out << (breq.headers['X-Custom'] or { '' }).bytes()
		return out
	})
	raw_res := router.dispatch_binary_raw('bytes.raw', 'r-raw', [u8(1), 2, 0, 3], {
		'X-Custom': 'v1'
	}, '{"mode":"bin"}')!
	assert raw_res == [u8(1), 2, 0, 3, `|`, `{`, `"`, `m`, `o`, `d`, `e`, `"`, `:`, `"`, `b`, `i`,
		`n`, `"`, `}`, `|`, `v`, `1`]

	router.register_binary('bytes.env', fn (msg Message) ![]u8 {
		breq := decode_binary_request(msg.payload, default_max_binary_bytes)!
		mut out := breq.data.clone()
		out << `:`
		out << breq.args_json.bytes()
		out << `:`
		out << (breq.headers['X-Custom'] or { '' }).bytes()
		return out
	})
	env_res := router.dispatch_binary_raw('bytes.env', 'r-env', [u8(9), 8], {
		'X-Custom': 'v2'
	}, '{"flag":true}')!
	assert env_res == [u8(9), 8, `:`, `{`, `"`, `f`, `l`, `a`, `g`, `"`, `:`, `t`, `r`, `u`, `e`,
		`}`, `:`, `v`, `2`]
}

// test_raw_binary_decode_failure_never_reaches_handler verifies #211.
fn test_raw_binary_decode_failure_never_reaches_handler() ! {
	mut router := new_router()
	router.set_max_payload_bytes(64)
	assert router.max_payload_bytes() == 64

	mut calls := 0
	calls_ptr := &calls
	router.register_binary_raw('write', fn [calls_ptr] (req BinaryRequest) ![]u8 {
		unsafe {
			*calls_ptr = *calls_ptr + 1
		}
		return req.data
	})

	// Malformed JSON envelope must fail in both dispatch and dispatch_binary.
	mut failed_dispatch := false
	_ := router.dispatch(new_message('m1', 'write', '{not-valid-json')) or {
		failed_dispatch = true
		''
	}
	assert failed_dispatch
	assert calls == 0

	mut failed_bin := false
	_ := router.dispatch_binary(new_message('m2', 'write', '{not-valid-json')) or {
		failed_bin = true
		[]u8{}
	}
	assert failed_bin
	assert calls == 0

	// Oversized valid envelope exceeding max_payload_bytes must fail and never reach handler.
	oversized := encode_binary_request(BinaryRequest{
		id:        'm3'
		mime_type: 'application/octet-stream'
		data:      []u8{len: 128, init: u8(0x41)}
	})!
	mut failed_over := false
	_ := router.dispatch(new_message('m3', 'write', oversized)) or {
		failed_over = true
		''
	}
	assert failed_over
	assert calls == 0

	// Raising max_payload_bytes allows payloads above the default 16 MiB limit.
	router.set_max_payload_bytes(20 * 1024 * 1024)
	assert router.max_payload_bytes() == 20 * 1024 * 1024
	small := encode_binary_request(BinaryRequest{
		id:        'm4'
		mime_type: 'application/octet-stream'
		data:      [u8(1), 2, 3]
	})!
	out := router.dispatch_binary(new_message('m4', 'write', small))!
	assert out == [u8(1), 2, 3]
	assert calls == 1
}

@[heap]
struct TestIntChanBox {
	ch chan int
}

// test_dispatch_queue_clears_bodies_after_completion verifies #210.
fn test_dispatch_queue_clears_bodies_after_completion() ! {
	mut router := new_router()
	router.register_binary_raw('size', fn (req BinaryRequest) ![]u8 {
		return '${req.data.len}'.bytes()
	})
	mut q := new_dispatch_queue(router, 2, 64)!
	box := &TestIntChanBox{
		ch: chan int{cap: 16}
	}
	for i in 0 .. 16 {
		q.submit_binary_with_data('size', 'b-${i}', []u8{len: 128 * 1024, init: u8(i)},
			{}, '', voidptr(box), fn (ud voidptr, data []u8, err_msg string) {
				assert err_msg == ''
				b := &TestIntChanBox(ud)
				b.ch <- data.bytestr().int()
			})!
	}
	for _ in 0 .. 16 {
		got := <-box.ch
		assert got == 128 * 1024
	}
	q.close()
}

// test_per_command_payload_limits_and_schema_codegen verifies #215 in vulpi.ipc.
fn test_per_command_payload_limits_and_schema_codegen() ! {
	mut router := new_router()
	router.set_max_payload_bytes(1024)
	router.register_with_limit('tiny.cmd', 128, fn (msg Message) !string {
		return msg.payload
	})
	router.register_binary_raw_with_limit('clip.upload', 8 * 1024 * 1024, fn (req BinaryRequest) ![]u8 {
		return req.data
	})
	router.register_spec(CommandSpec{
		command:           'spec.limited'
		description:       'Command with spec-level limit'
		capability:        'spec.limited'
		payload_format:    'json'
		max_payload_bytes: 512
		input_fields:      [
			FieldSpec{
				name: 'text'
				kind: .string_type
			},
		]
	})!

	assert router.command_max_payload_bytes('tiny.cmd') == 128
	assert router.command_max_payload_bytes('clip.upload') == 8 * 1024 * 1024
	assert router.command_max_payload_bytes('spec.limited') == 512
	assert router.command_max_payload_bytes('unlisted') == 0

	assert router.effective_max_payload_bytes('tiny.cmd', 1024) == 128
	assert router.effective_max_payload_bytes('clip.upload', 1024) == 8 * 1024 * 1024
	assert router.effective_max_payload_bytes('unlisted', 1024) == 1024
	assert router.max_registered_payload_bytes(1024) == 8 * 1024 * 1024

	limits := router.command_payload_limits()
	assert limits['tiny.cmd'] == 128
	assert limits['clip.upload'] == 8 * 1024 * 1024
	assert limits['spec.limited'] == 512

	// Clearing a limit falls back to the global default.
	router.set_command_max_payload_bytes('tiny.cmd', 0)
	assert router.effective_max_payload_bytes('tiny.cmd', 1024) == 1024

	// Schema JSON and TypeScript bindings export per-command limits and preflight checks.
	specs := router.specs()
	schema := export_json_schema(specs)
	assert schema.contains('"max_payload_bytes": 512')
	dts := generate_typescript_dts(specs)
	assert dts.contains('VULPI_COMMAND_LIMITS')
	ts := generate_typescript_bindings(specs)
	assert ts.contains('VULPI_COMMAND_LIMITS')
	assert ts.contains("'spec.limited': 512")
	assert ts.contains('__payload.length > 512')
}

// test_channel_backpressure_policies_and_window_ownership verifies #216 in vulpi.ipc.
fn test_channel_backpressure_policies_and_window_ownership() ! {
	mut router := new_router()
	mut ch_fail := router.open_channel_for_window('ch-fail', 2, 'main')!
	assert ch_fail.consume_credit(.fail, 0)!
	assert ch_fail.consume_credit(.fail, 0)!
	mut failed := false
	ch_fail.consume_credit(.fail, 0) or { failed = err.msg().contains('backpressure') }
	assert failed

	// Cross-window ack must be denied; owning window ack replenishes credits.
	mut cross_denied := false
	router.ack_channel_for_window('ch-fail', 1, 'other') or {
		cross_denied = err.msg().contains('owned by window "main"')
	}
	assert cross_denied
	assert ch_fail.available_credits() == 0

	_ = router.ack_channel_for_window('ch-fail', 1, 'main')!
	assert ch_fail.available_credits() == 1
	assert ch_fail.consume_credit(.fail, 0)!

	// `.drop` policy drops silently and increments `dropped_count`.
	mut ch_drop := router.open_channel_for_window('ch-drop', 1, 'main')!
	assert ch_drop.consume_credit(.drop, 0)!
	assert !ch_drop.consume_credit(.drop, 0)!
	assert ch_drop.dropped_count() == 1

	// `.wait` policy blocks a fast producer until a slow consumer acks credits.
	mut ch_wait := router.open_channel_for_window('ch-wait', 1, 'main')!
	assert ch_wait.consume_credit(.wait, 500)!
	unblocked := chan bool{cap: 1}
	spawn fn [mut ch_wait, unblocked] () {
		ok := ch_wait.consume_credit(.wait, 2000) or { false }
		unblocked <- ok
	}()
	time.sleep(30 * time.millisecond)
	assert unblocked.len == 0
	_ = router.ack_channel_for_window('ch-wait', 1, 'main')!
	select {
		ok := <-unblocked {
			assert ok
		}
		2000 * time.millisecond {
			assert false, 'producer remained blocked after consumer ack'
		}
	}
}
