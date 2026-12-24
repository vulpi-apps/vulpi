// Streaming binary IPC request/response transport, bounded byte channels,
// temp-file spooling, and cancellation cleanup (#213).
//
// Large binary transfers stream in bounded chunks (default 64 KiB) via
// files, readers, or credit-bounded byte channels so a 1 GiB transfer in
// either direction stays within constant memory and never stalls the UI
// thread. Existing whole-buffer `BinaryHandler` and `RawBinaryHandler`
// commands continue to work unchanged.
module ipc

import io
import os
import sync
import time

// default_stream_chunk_bytes is the default chunk size pumped per step: 64 KiB.
pub const default_stream_chunk_bytes = 64 * 1024

// default_spool_threshold_bytes is the default in-memory threshold before
// spooling a streaming request body to a temporary file: 256 KiB.
pub const default_spool_threshold_bytes = 256 * 1024

// default_byte_channel_capacity_bytes caps buffered bytes in a `BinaryByteChannel`: 1 MiB.
pub const default_byte_channel_capacity_bytes = 1024 * 1024

// default_max_active_binary_streams caps concurrently open entries in `BinaryStreamStore`.
pub const default_max_active_binary_streams = 256

// ipc_bin_stream_prefix is the custom-protocol URI prefix for streamed binary responses.
pub const ipc_bin_stream_prefix = 'vulpi://ipc-bin-stream/'

// BinaryStreamReader is a closeable byte source for streaming binary IPC payloads.
pub interface BinaryStreamReader {
mut:
	read(mut buf []u8) !int
	close()
}

// BinaryStreamResponseKind identifies how a `BinaryStreamResponse` supplies bytes.
pub enum BinaryStreamResponseKind {
	// bytes holds a direct in-memory slice with no extra copy.
	bytes
	// file streams directly from a file on disk (optional unlink on close).
	file
	// reader pumps chunks from any `BinaryStreamReader`.
	reader
	// channel streams raw bytes directly from a `BinaryByteChannel` with no Base64 or script eval.
	channel
}

// MemoryBinaryReader streams bytes out of an existing `[]u8` slice without copying it.
@[heap]
pub struct MemoryBinaryReader {
mut:
	data   []u8
	offset int
	closed bool
}

// new_memory_binary_reader wraps `data` as a `BinaryStreamReader` without duplicating the slice.
pub fn new_memory_binary_reader(data []u8) &MemoryBinaryReader {
	return &MemoryBinaryReader{
		data: data
	}
}

// read copies up to `buf.len` remaining bytes into `buf`, returning `io.Eof` when exhausted.
pub fn (mut r MemoryBinaryReader) read(mut buf []u8) !int {
	if r.closed || r.offset >= r.data.len {
		return io.Eof{}
	}
	if buf.len == 0 {
		return 0
	}
	mut n := r.data.len - r.offset
	if n > buf.len {
		n = buf.len
	}
	unsafe {
		vmemcpy(buf.data, &u8(r.data.data) + r.offset, n)
	}
	r.offset += n
	return n
}

// close marks the reader closed and releases its reference to the underlying slice.
pub fn (mut r MemoryBinaryReader) close() {
	r.closed = true
	r.data = []u8{}
	r.offset = 0
}

// FileBinaryReader streams bytes from a file on disk and optionally removes
// a temporary file when closed or cancelled.
@[heap]
pub struct FileBinaryReader {
pub:
	// path is the backing file path on disk.
	path string
	// remove_on_close deletes `path` when `close()` runs.
	remove_on_close bool
mut:
	mu     &sync.Mutex = sync.new_mutex()
	file   os.File
	opened bool
	closed bool
}

// new_file_binary_reader opens `path` read-only as a `BinaryStreamReader`.
pub fn new_file_binary_reader(path string, remove_on_close bool) !&FileBinaryReader {
	f := os.open(path) or { return error('ipc: failed to open binary stream file "${path}": ${err.msg()}') }
	return &FileBinaryReader{
		path:            path
		remove_on_close: remove_on_close
		mu:              sync.new_mutex()
		file:            f
		opened:          true
	}
}

// read reads the next chunk from the backing file into `buf`, returning `io.Eof` at EOF.
pub fn (mut r FileBinaryReader) read(mut buf []u8) !int {
	r.mu.lock()
	defer { r.mu.unlock() }
	if r.closed || !r.opened {
		return io.Eof{}
	}
	if buf.len == 0 {
		return 0
	}
	n := r.file.read(mut buf) or {
		if err is io.Eof {
			return io.Eof{}
		}
		return err
	}
	if n <= 0 {
		return io.Eof{}
	}
	return n
}

// close closes the file handle and removes the file if `remove_on_close` is true.
pub fn (mut r FileBinaryReader) close() {
	r.mu.lock()
	if r.closed {
		r.mu.unlock()
		return
	}
	r.closed = true
	if r.opened {
		r.file.close()
		r.opened = false
	}
	should_remove := r.remove_on_close
	path := r.path
	r.mu.unlock()
	if should_remove && path != '' {
		os.rm(path) or {}
	}
}

// BinaryByteChannel is a bounded, thread-safe raw byte stream channel with
// backpressure and cancellation. It routes binary chunks directly over a
// streamed response without Base64 encoding or JavaScript script evaluation.
@[heap]
pub struct BinaryByteChannel {
pub:
	// id uniquely identifies this byte channel.
	id string
	// max_buffered_bytes caps total queued bytes before `push` blocks for backpressure.
	max_buffered_bytes int = default_byte_channel_capacity_bytes
mut:
	mu           &sync.Mutex = sync.new_mutex()
	space_signal chan bool   = chan bool{cap: 1}
	data_signal  chan bool   = chan bool{cap: 1}
	queue        [][]u8
	head_offset  int
	buffered     int
	sent_total   u64
	recv_total   u64
	closed       bool
	cancelled    bool
	err_msg      string
}

// new_binary_byte_channel creates a `BinaryByteChannel` bounded at `max_buffered_bytes`
// (`<= 0` defaults to `default_byte_channel_capacity_bytes`).
pub fn new_binary_byte_channel(id string, max_buffered_bytes int) !&BinaryByteChannel {
	if id.trim_space() == '' {
		return error('ipc: binary byte channel id must not be empty')
	}
	cap_bytes := if max_buffered_bytes > 0 {
		max_buffered_bytes
	} else {
		default_byte_channel_capacity_bytes
	}
	return &BinaryByteChannel{
		id:                 id
		max_buffered_bytes: cap_bytes
		mu:                 sync.new_mutex()
		space_signal:       chan bool{cap: 1}
		data_signal:        chan bool{cap: 1}
	}
}

fn (mut c BinaryByteChannel) signal_data() {
	select {
		c.data_signal <- true {
		}
		else {
		}
	}
}

fn (mut c BinaryByteChannel) signal_space() {
	select {
		c.space_signal <- true {
		}
		else {
		}
	}
}

// push writes raw bytes into the channel, blocking with backpressure while
// buffered bytes exceed `max_buffered_bytes` (up to `timeout_ms`, default 5000ms).
// Returns an error if the channel is closed, cancelled, or times out.
pub fn (mut c BinaryByteChannel) push(chunk []u8, timeout_ms i64) ! {
	if chunk.len == 0 {
		return
	}
	wait_ms := if timeout_ms > 0 { timeout_ms } else { default_backpressure_wait_ms }
	deadline := time.now().unix_milli() + wait_ms
	for {
		c.mu.lock()
		if c.cancelled {
			c.mu.unlock()
			return error('ipc: binary byte channel "${c.id}" is cancelled')
		}
		if c.closed {
			c.mu.unlock()
			return error('ipc: binary byte channel "${c.id}" is closed')
		}
		if c.buffered == 0 || c.buffered + chunk.len <= c.max_buffered_bytes {
			c.queue << chunk.clone()
			c.buffered += chunk.len
			c.sent_total += u64(chunk.len)
			c.mu.unlock()
			c.signal_data()
			return
		}
		c.mu.unlock()
		rem := deadline - time.now().unix_milli()
		if rem <= 0 {
			return error('ipc: binary byte channel "${c.id}" backpressure wait timed out after ${wait_ms}ms')
		}
		slice := if rem < 25 { rem } else { i64(25) }
		select {
			_ := <-c.space_signal {
			}
			slice * time.millisecond {
			}
		}
	}
}

// finish closes the write side of the channel cleanly so readers drain and hit EOF.
pub fn (mut c BinaryByteChannel) finish() {
	c.mu.lock()
	c.closed = true
	c.mu.unlock()
	c.signal_data()
	c.signal_space()
}

// fail closes the channel with an error message delivered to readers.
pub fn (mut c BinaryByteChannel) fail(msg string) {
	c.mu.lock()
	c.closed = true
	c.err_msg = msg
	c.mu.unlock()
	c.signal_data()
	c.signal_space()
}

// cancel immediately cancels the channel, discards queued bytes, and wakes
// both waiting producers and consumers.
pub fn (mut c BinaryByteChannel) cancel() {
	c.mu.lock()
	c.cancelled = true
	c.closed = true
	c.queue.clear()
	c.head_offset = 0
	c.buffered = 0
	c.mu.unlock()
	c.signal_data()
	c.signal_space()
}

// read drains the next chunk of raw bytes into `buf`, blocking until data arrives
// or the channel finishes/cancels. Implements `BinaryStreamReader`.
pub fn (mut c BinaryByteChannel) read(mut buf []u8) !int {
	if buf.len == 0 {
		return 0
	}
	for {
		c.mu.lock()
		if c.cancelled {
			c.mu.unlock()
			return error('ipc: binary byte channel "${c.id}" is cancelled')
		}
		if c.queue.len > 0 {
			front := c.queue[0]
			avail := front.len - c.head_offset
			mut n := avail
			if n > buf.len {
				n = buf.len
			}
			unsafe {
				vmemcpy(buf.data, &u8(front.data) + c.head_offset, n)
			}
			c.head_offset += n
			c.buffered -= n
			c.recv_total += u64(n)
			if c.head_offset >= front.len {
				c.queue.delete(0)
				c.head_offset = 0
			}
			c.mu.unlock()
			c.signal_space()
			return n
		}
		if c.closed {
			err_msg := c.err_msg
			c.mu.unlock()
			if err_msg != '' {
				return error('ipc: binary byte channel "${c.id}" failed: ${err_msg}')
			}
			return io.Eof{}
		}
		c.mu.unlock()
		select {
			_ := <-c.data_signal {
			}
			25 * time.millisecond {
			}
		}
	}
	return io.Eof{}
}

// close cancels the channel and releases any buffered chunks.
pub fn (mut c BinaryByteChannel) close() {
	c.cancel()
}

// is_cancelled reports whether this byte channel was cancelled.
pub fn (c &BinaryByteChannel) is_cancelled() bool {
	mut ch := unsafe { c }
	ch.mu.lock()
	defer { ch.mu.unlock() }
	return ch.cancelled
}

// buffered_bytes returns the currently queued byte count.
pub fn (c &BinaryByteChannel) buffered_bytes() int {
	mut ch := unsafe { c }
	ch.mu.lock()
	defer { ch.mu.unlock() }
	return ch.buffered
}

// bytes_sent returns the cumulative raw bytes pushed into the channel.
pub fn (c &BinaryByteChannel) bytes_sent() u64 {
	mut ch := unsafe { c }
	ch.mu.lock()
	defer { ch.mu.unlock() }
	return ch.sent_total
}

// bytes_received returns the cumulative raw bytes read from the channel.
pub fn (c &BinaryByteChannel) bytes_received() u64 {
	mut ch := unsafe { c }
	ch.mu.lock()
	defer { ch.mu.unlock() }
	return ch.recv_total
}

// BinaryStreamRequest represents a streaming binary IPC request body backed
// by either a `BinaryStreamReader` or a temporary file on disk.
@[heap]
pub struct BinaryStreamRequest {
pub:
	// id correlates the streaming binary request.
	id string
	// mime_type describes the request binary content.
	mime_type string = 'application/octet-stream'
	// headers holds optional string metadata headers.
	headers map[string]string
	// args_json holds optional JSON-encoded command arguments.
	args_json string
	// content_length is the declared total byte length, or -1 if unknown.
	content_length i64 = -1
	// temp_file_path holds the backing temporary file path when spooled to disk.
	temp_file_path string
	// remove_temp_on_close removes `temp_file_path` on close or cancel.
	remove_temp_on_close bool
mut:
	mu        &sync.Mutex = sync.new_mutex()
	reader    ?BinaryStreamReader
	cancelled bool
	closed    bool
}

// new_binary_stream_request_from_reader builds a `BinaryStreamRequest` backed by `reader`.
pub fn new_binary_stream_request_from_reader(id string, mime_type string, headers map[string]string, args_json string, content_length i64, reader BinaryStreamReader) BinaryStreamRequest {
	mime := if mime_type.trim_space() != '' { mime_type } else { 'application/octet-stream' }
	return BinaryStreamRequest{
		id:             id
		mime_type:      mime
		headers:        headers
		args_json:      args_json
		content_length: content_length
		mu:             sync.new_mutex()
		reader:         reader
	}
}

// new_binary_stream_request_from_bytes builds a `BinaryStreamRequest` over an
// existing byte slice without copying it.
pub fn new_binary_stream_request_from_bytes(id string, mime_type string, headers map[string]string, args_json string, data []u8) BinaryStreamRequest {
	return new_binary_stream_request_from_reader(id, mime_type, headers, args_json, i64(data.len),
		new_memory_binary_reader(data))
}

// new_binary_stream_request_from_file builds a `BinaryStreamRequest` backed by
// a file on disk, optionally deleting it on `close()` or `cancel()`.
pub fn new_binary_stream_request_from_file(id string, mime_type string, headers map[string]string, args_json string, path string, remove_on_close bool) !BinaryStreamRequest {
	size := os.file_size(path)
	reader := new_file_binary_reader(path, remove_on_close)!
	mime := if mime_type.trim_space() != '' { mime_type } else { 'application/octet-stream' }
	return BinaryStreamRequest{
		id:                   id
		mime_type:            mime
		headers:              headers
		args_json:            args_json
		content_length:       i64(size)
		temp_file_path:       path
		remove_temp_on_close: remove_on_close
		mu:                   sync.new_mutex()
		reader:               BinaryStreamReader(reader)
	}
}

// spool_binary_stream_request reads from `src` in bounded chunks. Bodies up to
// `max_memory_bytes` stay in memory; larger bodies spill directly into a
// temporary file under `temp_dir` so peak RAM stays bounded.
pub fn spool_binary_stream_request(id string, mime_type string, headers map[string]string, args_json string, mut src BinaryStreamReader, max_memory_bytes int, max_total_bytes i64, temp_dir string) !BinaryStreamRequest {
	mem_limit := if max_memory_bytes > 0 { max_memory_bytes } else { default_spool_threshold_bytes }
	mut buf := []u8{len: default_stream_chunk_bytes}
	mut in_mem := []u8{}
	mut spooled := false
	mut temp_path := ''
	mut out_file := os.File{}
	mut total := i64(0)
	defer {
		src.close()
	}
	for {
		n := src.read(mut buf) or {
			if err is io.Eof {
				break
			}
			if spooled {
				out_file.close()
				os.rm(temp_path) or {}
			}
			return err
		}
		if n <= 0 {
			break
		}
		total += i64(n)
		if max_total_bytes > 0 && total > max_total_bytes {
			if spooled {
				out_file.close()
				os.rm(temp_path) or {}
			}
			return error('ipc: binary stream request of ${total} bytes exceeds max_total_bytes ${max_total_bytes}')
		}
		if !spooled && in_mem.len + n <= mem_limit {
			in_mem << buf[..n]
			continue
		}
		if !spooled {
			base_dir := if temp_dir.trim_space() != '' { temp_dir } else { os.temp_dir() }
			os.mkdir_all(base_dir) or {
				return error('ipc: failed to create spool dir "${base_dir}": ${err.msg()}')
			}
			tok := generate_binary_id()!
			temp_path = os.join_path(base_dir, 'vulpi-ipc-req-${tok}.bin')
			out_file = os.create(temp_path) or {
				return error('ipc: failed to create spool file "${temp_path}": ${err.msg()}')
			}
			spooled = true
			if in_mem.len > 0 {
				out_file.write(in_mem) or {
					out_file.close()
					os.rm(temp_path) or {}
					return error('ipc: failed to flush spool prefix: ${err.msg()}')
				}
				in_mem.clear()
			}
		}
		out_file.write(buf[..n]) or {
			out_file.close()
			os.rm(temp_path) or {}
			return error('ipc: failed to write spool chunk: ${err.msg()}')
		}
	}
	if spooled {
		out_file.close()
		return new_binary_stream_request_from_file(id, mime_type, headers, args_json,
			temp_path, true)
	}
	return new_binary_stream_request_from_bytes(id, mime_type, headers, args_json, in_mem)
}

// read_chunk reads up to `buf.len` bytes from the request stream, failing when
// cancelled and returning `io.Eof` once all bytes are consumed.
pub fn (mut req BinaryStreamRequest) read_chunk(mut buf []u8) !int {
	req.mu.lock()
	if req.cancelled {
		req.mu.unlock()
		return error('ipc: binary stream request "${req.id}" was cancelled')
	}
	if req.closed {
		req.mu.unlock()
		return io.Eof{}
	}
	mut rdr := req.reader or {
		req.mu.unlock()
		return io.Eof{}
	}
	req.mu.unlock()
	return rdr.read(mut buf)
}

// read_all reads the entire request stream into memory up to `max_bytes`
// (`<= 0` uses `default_max_binary_bytes`). Intended for compatibility with
// whole-buffer handlers.
pub fn (mut req BinaryStreamRequest) read_all(max_bytes int) ![]u8 {
	limit := if max_bytes > 0 { max_bytes } else { default_max_binary_bytes }
	mut out := []u8{}
	mut buf := []u8{len: default_stream_chunk_bytes}
	defer {
		req.close()
	}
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
		if out.len + n > limit {
			return error('ipc: binary stream request exceeds max_bytes ${limit}')
		}
		out << buf[..n]
	}
	return out
}

// is_cancelled reports whether the streaming request was cancelled.
pub fn (mut req BinaryStreamRequest) is_cancelled() bool {
	req.mu.lock()
	defer { req.mu.unlock() }
	return req.cancelled
}

// cancel marks the request cancelled, closes any open reader, and removes
// any backing temporary file immediately.
pub fn (mut req BinaryStreamRequest) cancel() {
	req.mu.lock()
	req.cancelled = true
	was_closed := req.closed
	req.closed = true
	mut maybe_rdr := req.reader
	req.reader = none
	should_remove := req.remove_temp_on_close
	temp_path := req.temp_file_path
	req.mu.unlock()
	if !was_closed {
		if mut rdr := maybe_rdr {
			rdr.close()
		}
	}
	if should_remove && temp_path != '' {
		os.rm(temp_path) or {}
	}
}

// close closes the underlying reader and deletes any temporary spool file.
pub fn (mut req BinaryStreamRequest) close() {
	req.mu.lock()
	if req.closed {
		req.mu.unlock()
		return
	}
	req.closed = true
	mut maybe_rdr := req.reader
	req.reader = none
	should_remove := req.remove_temp_on_close
	temp_path := req.temp_file_path
	req.mu.unlock()
	if mut rdr := maybe_rdr {
		rdr.close()
	}
	if should_remove && temp_path != '' {
		os.rm(temp_path) or {}
	}
}

// BinaryStreamResponse represents a streaming binary command response backed by
// a file, a `BinaryStreamReader`, a `BinaryByteChannel`, or an in-memory byte slice.
@[heap]
pub struct BinaryStreamResponse {
pub:
	// kind selects which backing source supplies the response bytes.
	kind BinaryStreamResponseKind = .bytes
	// mime_type describes the response binary content.
	mime_type string = 'application/octet-stream'
	// headers holds optional response headers.
	headers map[string]string
	// total_bytes holds the known byte length, or -1 if unknown/unbounded.
	total_bytes i64 = -1
	// file_path holds the disk path when `kind == .file`.
	file_path string
	// remove_file_on_close deletes `file_path` when closed or cancelled.
	remove_file_on_close bool
	// data holds direct bytes when `kind == .bytes` (no second copy).
	data []u8
mut:
	mu        &sync.Mutex = sync.new_mutex()
	reader    ?BinaryStreamReader
	channel   &BinaryByteChannel = unsafe { nil }
	cancelled bool
	closed    bool
}

// new_binary_stream_response_bytes constructs a whole-buffer response with no extra copy.
pub fn new_binary_stream_response_bytes(data []u8, mime_type string, headers map[string]string) BinaryStreamResponse {
	mime := if mime_type.trim_space() != '' { mime_type } else { 'application/octet-stream' }
	return BinaryStreamResponse{
		kind:        .bytes
		mime_type:   mime
		headers:     headers
		total_bytes: i64(data.len)
		data:        data
		mu:          sync.new_mutex()
	}
}

// new_binary_stream_response_file constructs a file-backed streaming response
// that Vulpi can stream directly from disk without buffering the file in RAM.
pub fn new_binary_stream_response_file(path string, mime_type string, headers map[string]string, remove_on_close bool) !BinaryStreamResponse {
	if !os.is_file(path) {
		return error('ipc: binary response file does not exist: "${path}"')
	}
	size := os.file_size(path)
	mime := if mime_type.trim_space() != '' { mime_type } else { 'application/octet-stream' }
	return BinaryStreamResponse{
		kind:                 .file
		mime_type:            mime
		headers:              headers
		total_bytes:          i64(size)
		file_path:            path
		remove_file_on_close: remove_on_close
		mu:                   sync.new_mutex()
	}
}

// new_binary_stream_response_reader constructs a reader-backed streaming response.
pub fn new_binary_stream_response_reader(reader BinaryStreamReader, total_bytes i64, mime_type string, headers map[string]string) BinaryStreamResponse {
	mime := if mime_type.trim_space() != '' { mime_type } else { 'application/octet-stream' }
	return BinaryStreamResponse{
		kind:        .reader
		mime_type:   mime
		headers:     headers
		total_bytes: total_bytes
		mu:          sync.new_mutex()
		reader:      reader
	}
}

// new_binary_stream_response_channel constructs a response streaming raw bytes
// directly from `ch` without Base64 encoding or evaluated script injection.
pub fn new_binary_stream_response_channel(mut ch BinaryByteChannel, mime_type string, headers map[string]string) BinaryStreamResponse {
	mime := if mime_type.trim_space() != '' { mime_type } else { 'application/octet-stream' }
	return BinaryStreamResponse{
		kind:        .channel
		mime_type:   mime
		headers:     headers
		total_bytes: -1
		mu:          sync.new_mutex()
		channel:     unsafe { ch }
	}
}

// pump_chunks pumps response bytes into `on_chunk` in bounded slices of at most
// `chunk_size` bytes (`<= 0` uses `default_stream_chunk_bytes`), reusing a single
// buffer so memory remains O(chunk_size) even for multi-gigabyte transfers.
// Always closes the underlying reader/channel and cleans up temporary files on exit.
pub fn (mut resp BinaryStreamResponse) pump_chunks(chunk_size int, on_chunk fn ([]u8) !) !u64 {
	csize := if chunk_size > 0 { chunk_size } else { default_stream_chunk_bytes }
	defer {
		resp.close()
	}
	if resp.is_cancelled() {
		return error('ipc: binary stream response was cancelled')
	}
	match resp.kind {
		.bytes {
			mut total := u64(0)
			mut off := 0
			for off < resp.data.len {
				if resp.is_cancelled() {
					return error('ipc: binary stream response was cancelled')
				}
				mut end := off + csize
				if end > resp.data.len {
					end = resp.data.len
				}
				on_chunk(resp.data[off..end])!
				total += u64(end - off)
				off = end
			}
			return total
		}
		.file {
			mut f_rdr := new_file_binary_reader(resp.file_path, resp.remove_file_on_close)!
			resp.mu.lock()
			resp.reader = f_rdr
			resp.mu.unlock()
			mut buf := []u8{len: csize}
			mut total := u64(0)
			for {
				if resp.is_cancelled() {
					return error('ipc: binary stream response was cancelled')
				}
				n := f_rdr.read(mut buf) or {
					if err is io.Eof {
						break
					}
					return err
				}
				if n <= 0 {
					break
				}
				on_chunk(buf[..n])!
				total += u64(n)
			}
			return total
		}
		.reader {
			resp.mu.lock()
			mut rdr := resp.reader or {
				resp.mu.unlock()
				return u64(0)
			}
			resp.mu.unlock()
			mut buf := []u8{len: csize}
			mut total := u64(0)
			for {
				if resp.is_cancelled() {
					return error('ipc: binary stream response was cancelled')
				}
				n := rdr.read(mut buf) or {
					if err is io.Eof {
						break
					}
					return err
				}
				if n <= 0 {
					break
				}
				on_chunk(buf[..n])!
				total += u64(n)
			}
			return total
		}
		.channel {
			resp.mu.lock()
			mut ch := resp.channel
			resp.mu.unlock()
			if isnil(ch) {
				return u64(0)
			}
			mut buf := []u8{len: csize}
			mut total := u64(0)
			for {
				if resp.is_cancelled() {
					ch.cancel()
					return error('ipc: binary stream response was cancelled')
				}
				n := ch.read(mut buf) or {
					if err is io.Eof {
						break
					}
					return err
				}
				if n <= 0 {
					break
				}
				on_chunk(buf[..n])!
				total += u64(n)
			}
			return total
		}
	}
}

// is_cancelled reports whether this streaming response has been cancelled.
pub fn (mut resp BinaryStreamResponse) is_cancelled() bool {
	resp.mu.lock()
	defer { resp.mu.unlock() }
	return resp.cancelled
}

// cancel marks the response cancelled, closes its reader or channel, and
// deletes any temporary backing file immediately.
pub fn (mut resp BinaryStreamResponse) cancel() {
	resp.mu.lock()
	resp.cancelled = true
	was_closed := resp.closed
	resp.closed = true
	mut maybe_rdr := resp.reader
	resp.reader = none
	mut ch := resp.channel
	resp.channel = unsafe { nil }
	should_remove := resp.remove_file_on_close
	path := resp.file_path
	resp.mu.unlock()
	if !was_closed {
		if mut rdr := maybe_rdr {
			rdr.close()
		}
		if !isnil(ch) {
			ch.cancel()
		}
	}
	if should_remove && path != '' {
		os.rm(path) or {}
	}
}

// close closes any open reader/channel and deletes temporary backing files.
pub fn (mut resp BinaryStreamResponse) close() {
	resp.mu.lock()
	if resp.closed {
		resp.mu.unlock()
		return
	}
	resp.closed = true
	mut maybe_rdr := resp.reader
	resp.reader = none
	mut ch := resp.channel
	resp.channel = unsafe { nil }
	should_remove := resp.remove_file_on_close
	path := resp.file_path
	resp.mu.unlock()
	if mut rdr := maybe_rdr {
		rdr.close()
	}
	if !isnil(ch) {
		ch.close()
	}
	if should_remove && path != '' {
		os.rm(path) or {}
	}
}

// StreamingBinaryHandler handles a streaming binary command request and returns
// a streaming response (file, reader, channel, or direct bytes).
pub type StreamingBinaryHandler = fn (mut req BinaryStreamRequest) !BinaryStreamResponse

// StreamingBinaryCallback delivers the asynchronous result of a streaming
// binary command submitted on `DispatchQueue`.
pub type StreamingBinaryCallback = fn (ok bool, resp BinaryStreamResponse, err_msg string)

// register_binary_stream registers a `StreamingBinaryHandler` for `command`,
// replacing any previous handler under the same name.
pub fn (mut r Router) register_binary_stream(command string, handler StreamingBinaryHandler) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.stream_binary_handlers[command] = handler
	st.handlers.delete(command)
	st.async_handlers.delete(command)
	st.binary_handlers.delete(command)
	st.raw_binary_handlers.delete(command)
}

// register_binary_stream_with_limit registers a `StreamingBinaryHandler` with a
// per-command `max_payload_bytes` limit.
pub fn (mut r Router) register_binary_stream_with_limit(command string, max_payload_bytes int, handler StreamingBinaryHandler) {
	r.register_binary_stream(command, handler)
	r.set_command_max_payload_bytes(command, max_payload_bytes)
}

// has_binary_stream_handler reports whether a `StreamingBinaryHandler` is registered for `command`.
pub fn (r Router) has_binary_stream_handler(command string) bool {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	return command in st.stream_binary_handlers
}

// dispatch_binary_stream invokes a registered `StreamingBinaryHandler` for
// `command`, or transparently adapts an existing whole-buffer `RawBinaryHandler`
// or `BinaryHandler` so legacy handlers continue to work seamlessly.
pub fn (r Router) dispatch_binary_stream(command string, mut req BinaryStreamRequest) !BinaryStreamResponse {
	if req.id != '' && r.is_cancelled(req.id) {
		req.cancel()
		return error('ipc: request "${req.id}" was cancelled')
	}
	mut st := r.ensure_state()
	st.mu.rlock()
	has_stream := command in st.stream_binary_handlers
	stream_h := if has_stream {
		st.stream_binary_handlers[command]
	} else {
		StreamingBinaryHandler(unsafe { nil })
	}
	has_raw := command in st.raw_binary_handlers
	raw_h := if has_raw {
		st.raw_binary_handlers[command]
	} else {
		RawBinaryHandler(unsafe { nil })
	}
	has_bin := command in st.binary_handlers
	bin_h := if has_bin { st.binary_handlers[command] } else { BinaryHandler(unsafe { nil }) }
	cmd_limit := st.command_max_payload_bytes[command] or { 0 }
	limit := if cmd_limit > 0 {
		cmd_limit
	} else if st.max_payload_bytes > 0 {
		st.max_payload_bytes
	} else {
		default_max_binary_bytes
	}
	st.mu.runlock()

	if has_stream {
		resp := stream_h(mut req) or {
			req.close()
			return err
		}
		return resp
	}
	if has_raw || has_bin {
		data := req.read_all(limit)!
		if has_raw {
			out := raw_h(BinaryRequest{
				id:        req.id
				mime_type: req.mime_type
				headers:   req.headers
				args_json: req.args_json
				data:      data
			})!
			return new_binary_stream_response_bytes(out, 'application/octet-stream',
				map[string]string{})
		}
		msg := Message{
			id:      req.id
			command: command
			payload: req.args_json
		}
		out := bin_h(msg)!
		return new_binary_stream_response_bytes(out, 'application/octet-stream',
			map[string]string{})
	}
	req.close()
	return error('ipc: unknown binary command "${command}"')
}

// submit_binary_stream enqueues a streaming binary request onto the worker pool
// so the UI or caller thread never blocks for the full transfer.
pub fn (mut q DispatchQueue) submit_binary_stream(command string, mut req BinaryStreamRequest, cb StreamingBinaryCallback) ! {
	q.mu.lock()
	if q.closed {
		q.mu.unlock()
		req.cancel()
		return error('ipc: dispatch queue is closed')
	}
	q.router.mark_active_request(req.id, true)
	job := &DispatchJob{
		msg:           Message{
			id:      req.id
			command: command
		}
		is_stream_bin: true
		stream_req:    unsafe { &req }
		stream_cb:     cb
	}
	select {
		q.jobs <- job {
			q.mu.unlock()
			return
		}
		else {
			q.mu.unlock()
			q.router.mark_active_request(req.id, false)
			req.cancel()
			return error('ipc: dispatch queue is full')
		}
	}
}

struct StreamStoreEntry {
	generation u64
mut:
	resp &BinaryStreamResponse = unsafe { nil }
}

// BinaryStreamStore tracks active streamed binary responses (files, readers,
// or byte channels) behind `vulpi://ipc-bin-stream/<id>` URIs without copying
// their payloads into RAM.
@[heap]
pub struct BinaryStreamStore {
pub:
	// max_entries caps the number of simultaneously registered streams.
	max_entries int = default_max_active_binary_streams
mut:
	mu      &sync.Mutex = sync.new_mutex()
	entries map[string]StreamStoreEntry
}

// new_binary_stream_store returns a `BinaryStreamStore` capped at `max_entries`.
pub fn new_binary_stream_store(max_entries int) &BinaryStreamStore {
	limit := if max_entries > 0 { max_entries } else { default_max_active_binary_streams }
	return &BinaryStreamStore{
		max_entries: limit
		mu:          sync.new_mutex()
		entries:     map[string]StreamStoreEntry{}
	}
}

// put registers `resp` under a fresh 128-bit CSPRNG token and returns `(id, uri)`.
pub fn (mut s BinaryStreamStore) put(resp BinaryStreamResponse, generation u64) !(string, string) {
	id := generate_binary_id()!
	s.mu.lock()
	if s.entries.len >= s.max_entries {
		s.mu.unlock()
		mut r := resp
		r.cancel()
		return error('ipc: binary stream store capacity ${s.max_entries} exceeded')
	}
	boxed := &BinaryStreamResponse{
		...resp
	}
	s.entries[id] = StreamStoreEntry{
		generation: generation
		resp:       boxed
	}
	s.mu.unlock()
	return id, ipc_bin_stream_prefix + id
}

// take claims and removes the streaming response registered at `id`.
pub fn (mut s BinaryStreamStore) take(id string) !&BinaryStreamResponse {
	s.mu.lock()
	entry := s.entries[id] or {
		s.mu.unlock()
		return error('ipc: unknown binary stream "${id}"')
	}
	s.entries.delete(id)
	s.mu.unlock()
	return entry.resp
}

// cancel cancels and removes the streaming response registered at `id`,
// closing its reader/channel and deleting any temporary file.
pub fn (mut s BinaryStreamStore) cancel(id string) bool {
	s.mu.lock()
	entry := s.entries[id] or {
		s.mu.unlock()
		return false
	}
	s.entries.delete(id)
	s.mu.unlock()
	if !isnil(entry.resp) {
		mut r := entry.resp
		r.cancel()
	}
	return true
}

// purge_before_generation cancels and removes all streams tagged with
// `0 < generation < min_generation`.
pub fn (mut s BinaryStreamStore) purge_before_generation(min_generation u64) int {
	if min_generation == 0 {
		return 0
	}
	s.mu.lock()
	mut victims := []&BinaryStreamResponse{}
	mut victim_ids := []string{}
	for id, entry in s.entries {
		if entry.generation > 0 && entry.generation < min_generation {
			victim_ids << id
			if !isnil(entry.resp) {
				victims << entry.resp
			}
		}
	}
	for id in victim_ids {
		s.entries.delete(id)
	}
	s.mu.unlock()
	for mut r in victims {
		r.cancel()
	}
	return victim_ids.len
}

// active_count returns the number of registered streaming responses.
pub fn (mut s BinaryStreamStore) active_count() int {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.entries.len
}
