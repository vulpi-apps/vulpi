// Binary IPC payload envelope, chunked binary transport, and bounded
// in-memory `BinaryStore` (`vulpi://ipc-bin/<id>`) for high-throughput
// binary transfers without open localhost TCP ports.
module ipc

import crypto.rand
import encoding.base64
import encoding.hex
import json2
import sync
import time

// command_ipc_bin is the IPC command used to transfer binary chunks.
pub const command_ipc_bin = 'ipc.bin'

// ipc_bin_prefix is the custom-protocol URI prefix for binary payloads.
pub const ipc_bin_prefix = 'vulpi://ipc-bin/'

// default_max_binary_bytes is the default cap on a binary envelope payload: 16 MiB.
pub const default_max_binary_bytes = 16 * 1024 * 1024

// default_max_binary_store_bytes is the default `BinaryStore` capacity for runtime backends: 64 MiB.
pub const default_max_binary_store_bytes = 64 * 1024 * 1024

// default_binary_chunk_bytes is the default chunk size for binary splits: 64 KiB.
pub const default_binary_chunk_bytes = 64 * 1024

const binary_base64_alphabet = make_binary_base64_alphabet()

fn make_binary_base64_alphabet() [256]u8 {
	mut valid := [256]u8{}
	for c in 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/' {
		valid[c] = 1
	}
	return valid
}

// Complete groups before the final quartet can contain only alphabet bytes.
// Leave padding and unused-bit checks to the standard library. On any error,
// retry the whole input with decode_strict to preserve its exact byte offset.
fn decode_binary_base64(data string) ![]u8 {
	if data.len < 256 || data.len % 4 != 0 {
		return base64.decode_strict(data)
	}
	last := data.len - 4
	// Combine four 0/1 lookups so each complete quartet needs one branch.
	for i := 0; i < last; i += 4 {
		valid := binary_base64_alphabet[data[i]] & binary_base64_alphabet[data[i + 1]] &
			binary_base64_alphabet[data[i + 2]] & binary_base64_alphabet[data[i + 3]]
		if valid == 0 {
			return base64.decode_strict(data)
		}
	}
	base64.decode_strict(data[last..]) or { return base64.decode_strict(data) }
	return base64.decode(data)
}

// BinaryPayload represents a typed binary IPC payload.
pub struct BinaryPayload {
pub:
	// id correlates the binary payload or chunked stream.
	id string
	// mime_type describes the binary content (for example `application/octet-stream`).
	mime_type string = 'application/octet-stream'
	// data holds the raw binary bytes.
	data []u8
	// headers holds optional metadata headers associated with the binary transfer.
	headers map[string]string
}

// BinaryRequest represents a decoded binary IPC request carrying optional
// metadata headers and JSON-encoded `args` alongside the raw binary payload.
pub struct BinaryRequest {
pub:
	// id correlates the binary request.
	id string
	// mime_type describes the binary content.
	mime_type string = 'application/octet-stream'
	// headers holds optional string metadata headers (`X-Vulpi-*`, etc.).
	headers map[string]string
	// args_json holds the JSON-encoded `args` or `meta` object if provided.
	args_json string
	// data holds the raw binary bytes.
	data []u8
}

// BinaryEnvelope is the JSON-serializable single-frame binary wire format.
pub struct BinaryEnvelope {
pub:
	// id correlates the binary payload.
	id string
	// mime_type describes the binary content.
	mime_type string
	// total_bytes records the decoded byte length.
	total_bytes int
	// data_b64 holds canonical base64-encoded bytes.
	data_b64 string
}

// BinaryChunk represents one chunk of a split binary transfer.
pub struct BinaryChunk {
pub:
	// id correlates all chunks of the same transfer.
	id string
	// index is the 0-based chunk index.
	index int
	// total_chunks is the total number of chunks in the transfer.
	total_chunks int
	// total_bytes is the total decoded byte count across all chunks.
	total_bytes int
	// mime_type describes the binary content.
	mime_type string
	// data_b64 holds canonical base64-encoded bytes for this chunk.
	data_b64 string
	// is_last is true on the final chunk (`index == total_chunks - 1`).
	is_last bool
}

// Only inline short printable ASCII metadata that needs no JSON escapes.
// Bound the extra scan for long IDs and leave Unicode handling to json2.
@[noalloc]
fn plain_binary_metadata(value string) bool {
	if value.len > 128 {
		return false
	}
	for c in value {
		if c < 0x20 || c > 0x7e || c == `"` || c == `\\` {
			return false
		}
	}
	return true
}

fn binary_envelope_prefix(id string, mime string, size int) string {
	if plain_binary_metadata(id) && plain_binary_metadata(mime) {
		return '{"id":"${id}","mime_type":"${mime}","total_bytes":${size},"data_b64":"'
	}
	return '{"id":${json2.encode(id)},"mime_type":${json2.encode(mime)},"total_bytes":${size},"data_b64":"'
}

// encode_binary_request serializes a `BinaryRequest` (raw bytes plus optional
// metadata headers and `args_json`) into a JSON object compatible with
// `decode_binary_request`.
pub fn encode_binary_request(req BinaryRequest) !string {
	id := if req.id.trim_space() != '' { req.id } else { 'ipc-bin-req' }
	mime := if req.mime_type.trim_space() != '' {
		req.mime_type
	} else {
		'application/octet-stream'
	}
	b64 := base64.encode(req.data)
	mut buf := []u8{cap: 96 + id.len + mime.len + b64.len + req.args_json.len}
	buf << '{"id":'.bytes()
	json2.encode_append(id, mut buf)
	buf << ',"mime_type":'.bytes()
	json2.encode_append(mime, mut buf)
	buf << ',"total_bytes":'.bytes()
	buf << req.data.len.str().bytes()
	buf << ',"data_b64":"'.bytes()
	buf << b64.bytes()
	buf << `"`
	if req.headers.len > 0 {
		buf << ',"headers":'.bytes()
		json2.encode_append(req.headers, mut buf)
	}
	trimmed_args := req.args_json.trim_space()
	if trimmed_args != '' {
		buf << ',"args":'.bytes()
		if _ := json2.decode_standard[json2.Any](trimmed_args) {
			buf << trimmed_args.bytes()
		} else {
			json2.encode_append(req.args_json, mut buf)
		}
	}
	buf << `}`
	return buf.bytestr()
}

// encode_binary_envelope serializes `payload` into a JSON `BinaryEnvelope`.
pub fn encode_binary_envelope(payload BinaryPayload) !string {
	if payload.id.trim_space() == '' {
		return error('ipc: binary payload id must not be empty')
	}
	mime := if payload.mime_type.trim_space() == '' {
		'application/octet-stream'
	} else {
		payload.mime_type
	}
	prefix := binary_envelope_prefix(payload.id, mime, payload.data.len)
	// Reserve four bytes per padded base64 group, two closing characters
	// and the string terminator. Check the size before narrowing to int.
	encoded_len := ((i64(payload.data.len) + 2) / 3) * 4
	size := prefix.len + encoded_len + 3
	if size > max_int {
		return error('ipc: binary envelope too large')
	}
	// The buffer belongs to the returned string. No intermediate base64
	// string or second payload-sized allocation is needed.
	unsafe {
		mut buf := malloc_noscan(int(size))
		vmemcpy(buf, prefix.str, prefix.len)
		base64.encode_in_buffer(payload.data, buf + prefix.len)
		buf[size - 3] = `"`
		buf[size - 2] = `}`
		buf[size - 1] = 0
		return tos(buf, int(size) - 1)
	}
}

// For large envelopes emitted by encode_binary_envelope, parse just the
// metadata with json2. Require its exact wire representation before using
// a borrowed view of the possible Base64 suffix. No borrowed bytes escape
// decode_binary_envelope.
fn binary_envelope_candidate(raw string) ?BinaryEnvelope {
	if raw.len < 4096 || !raw.starts_with('{"id":') || !raw.ends_with('"}') {
		return none
	}
	marker := ',"data_b64":"'
	pos := raw.substr_unsafe(0, 4096).index(marker) or { return none }
	start := pos + marker.len
	end := raw.len - 2
	if start > end {
		return none
	}
	metadata := raw[..start] + '"}'
	env := json2.decode_standard[BinaryEnvelope](metadata) or { return none }
	if json2.encode(env) != metadata {
		return none
	}
	data := raw.substr_unsafe(start, end)
	return BinaryEnvelope{ ...env, data_b64: data }
}

// decode_binary_envelope parses a JSON `BinaryEnvelope`, enforcing
// `max_bytes` before base64 decoding to bound memory allocation.
pub fn decode_binary_envelope(raw string, max_bytes int) !BinaryPayload {
	limit := if max_bytes > 0 { max_bytes } else { default_max_binary_bytes }
	// Base64 expands 3 bytes into 4 chars; allow envelope overhead while
	// bounding raw JSON input prior to decoding.
	max_wire := (limit / 3 + 1) * 4 + 4096
	if raw.len > max_wire {
		return error('ipc: binary envelope exceeds wire size limit ${max_wire}')
	}
	if raw.trim_space() == '' {
		return error('ipc: binary envelope is empty')
	}
	// Strict Base64 excludes both quotes and backslashes. Only a failed
	// candidate can contain JSON escapes or fields after data_b64.
	if candidate := binary_envelope_candidate(raw) {
		if payload := decode_binary_payload(candidate, limit) {
			return payload
		} else {
			if !candidate.data_b64.contains_any('"\\') {
				return err
			}
		}
	}
	env := json2.decode_standard[BinaryEnvelope](raw) or {
		return error('ipc: invalid binary envelope JSON: ${err.msg()}')
	}
	return decode_binary_payload(env, limit)
}

// decode_binary_request decodes a binary envelope along with optional `headers`
// and `args` / `meta` JSON metadata fields.
pub fn decode_binary_request(raw string, max_bytes int) !BinaryRequest {
	payload := decode_binary_envelope(raw, max_bytes)!
	mut headers := map[string]string{}
	mut args_json := ''
	if decoded := json2.decode[json2.Any](raw) {
		obj := decoded.as_map()
		if hdr_any := obj['headers'] {
			for k, v in hdr_any.as_map() {
				headers[k] = v.str()
			}
		}
		if args_any := obj['args'] {
			args_json = json2.encode(args_any)
		} else if meta_any := obj['meta'] {
			args_json = json2.encode(meta_any)
		}
	}
	return BinaryRequest{
		id:        payload.id
		mime_type: payload.mime_type
		headers:   headers
		args_json: args_json
		data:      payload.data
	}
}

fn decode_binary_payload(env BinaryEnvelope, limit int) !BinaryPayload {
	if env.id.trim_space() == '' {
		return error('ipc: binary envelope missing id')
	}
	if env.total_bytes < 0 || env.total_bytes > limit {
		return error('ipc: binary payload size ${env.total_bytes} exceeds max_bytes ${limit}')
	}
	decoded := decode_binary_base64(env.data_b64) or {
		return error('ipc: invalid base64 in binary envelope: ${err.msg()}')
	}
	if decoded.len > limit {
		return error('ipc: decoded binary payload ${decoded.len} exceeds max_bytes ${limit}')
	}
	if env.total_bytes > 0 && decoded.len != env.total_bytes {
		return error('ipc: binary payload size mismatch: declared ${env.total_bytes}, got ${decoded.len}')
	}
	mime := if env.mime_type.trim_space() == '' {
		'application/octet-stream'
	} else {
		env.mime_type
	}
	return BinaryPayload{
		id:        env.id
		mime_type: mime
		data:      decoded
	}
}

// chunk_binary_payload splits `payload` into ordered `BinaryChunk`s of at
// most `chunk_size` raw bytes (`<= 0` uses `default_binary_chunk_bytes`).
pub fn chunk_binary_payload(payload BinaryPayload, chunk_size int) ![]BinaryChunk {
	if payload.id.trim_space() == '' {
		return error('ipc: binary payload id must not be empty')
	}
	csize := if chunk_size > 0 { chunk_size } else { default_binary_chunk_bytes }
	mime := if payload.mime_type.trim_space() == '' {
		'application/octet-stream'
	} else {
		payload.mime_type
	}
	if payload.data.len == 0 {
		return [
			BinaryChunk{
				id:           payload.id
				index:        0
				total_chunks: 1
				total_bytes:  0
				mime_type:    mime
				data_b64:     ''
				is_last:      true
			},
		]
	}
	total_chunks := (payload.data.len + csize - 1) / csize
	mut chunks := []BinaryChunk{cap: total_chunks}
	for i := 0; i < total_chunks; i++ {
		start := i * csize
		mut end := start + csize
		if end > payload.data.len {
			end = payload.data.len
		}
		chunks << BinaryChunk{
			id:           payload.id
			index:        i
			total_chunks: total_chunks
			total_bytes:  payload.data.len
			mime_type:    mime
			data_b64:     base64.encode(payload.data[start..end])
			is_last:      i == total_chunks - 1
		}
	}
	return chunks
}

// assemblyBuffer tracks in-progress chunks for one transfer id.
struct AssemblyBuffer {
	total_chunks int
	total_bytes  int
	mime_type    string
mut:
	// Keep the contiguous prefix in arrival order. Only gaps need a map.
	ordered       [][]u8
	sparse        map[int][]u8
	received_size int
}

// BinaryAssembler reassembles chunked binary transfers with strict
// bounds, duplicate/out-of-order validation, and clean eviction.
pub struct BinaryAssembler {
pub:
	// max_bytes caps the total bytes accepted per assembled payload.
	max_bytes int = default_max_binary_bytes
mut:
	mu      &sync.Mutex = sync.new_mutex()
	pending map[string]AssemblyBuffer
}

// new_binary_assembler returns a BinaryAssembler capped at `max_bytes`
// (`<= 0` uses `default_max_binary_bytes`).
pub fn new_binary_assembler(max_bytes int) BinaryAssembler {
	limit := if max_bytes > 0 { max_bytes } else { default_max_binary_bytes }
	return BinaryAssembler{
		max_bytes: limit
		mu:        sync.new_mutex()
	}
}

// AssemblyResult reports the outcome of adding one chunk to a `BinaryAssembler`.
pub struct AssemblyResult {
pub:
	// complete is true once all chunks have arrived and `payload` is populated.
	complete bool
	// payload holds the reassembled `BinaryPayload` when `complete` is true.
	payload BinaryPayload
}

// add_chunk validates and buffers `chunk`, returning an `AssemblyResult`
// with `complete == true` once all chunks have arrived (and evicting the entry).
pub fn (mut a BinaryAssembler) add_chunk(chunk BinaryChunk) !AssemblyResult {
	if chunk.id.trim_space() == '' {
		return error('ipc: binary chunk id must not be empty')
	}
	if chunk.total_chunks <= 0 {
		return error('ipc: invalid total_chunks ${chunk.total_chunks}')
	}
	if chunk.index < 0 || chunk.index >= chunk.total_chunks {
		return error('ipc: chunk index ${chunk.index} out of bounds [0, ${chunk.total_chunks})')
	}
	if chunk.total_bytes < 0 || chunk.total_bytes > a.max_bytes {
		return error('ipc: binary transfer size ${chunk.total_bytes} exceeds max_bytes ${a.max_bytes}')
	}
	decoded := if chunk.data_b64 == '' {
		[]u8{}
	} else {
		decode_binary_base64(chunk.data_b64) or {
			return error('ipc: invalid base64 in binary chunk: ${err.msg()}')
		}
	}
	a.mu.lock()
	mut locked := true
	defer {
		if locked {
			a.mu.unlock()
		}
	}
	mut buf := a.pending[chunk.id] or {
		mime := if chunk.mime_type == '' { 'application/octet-stream' } else { chunk.mime_type }
		// Only a new transfer can finish here. An existing ID must still
		// pass the metadata checks below, even for a single chunk.
		if chunk.total_chunks == 1 {
			if decoded.len > a.max_bytes {
				return error('ipc: assembled binary payload exceeds max_bytes ${a.max_bytes}')
			}
			if decoded.len != chunk.total_bytes {
				return error('ipc: assembled size ${decoded.len} != declared ${chunk.total_bytes}')
			}
			return completed_assembly(chunk.id, mime, decoded)
		}
		AssemblyBuffer{
			total_chunks: chunk.total_chunks
			total_bytes:  chunk.total_bytes
			mime_type:    mime
		}
	}
	if buf.total_chunks != chunk.total_chunks || buf.total_bytes != chunk.total_bytes {
		return error('ipc: inconsistent chunk metadata for "${chunk.id}"')
	}
	if chunk.index < buf.ordered.len || (buf.sparse.len > 0 && chunk.index in buf.sparse) {
		return error('ipc: duplicate chunk index ${chunk.index} for "${chunk.id}"')
	}
	if decoded.len > a.max_bytes - buf.received_size {
		a.pending.delete(chunk.id)
		return error('ipc: assembled binary payload exceeds max_bytes ${a.max_bytes}')
	}
	if chunk.index == buf.ordered.len {
		buf.ordered << decoded
	} else {
		buf.sparse[chunk.index] = decoded
	}
	buf.received_size += decoded.len
	if buf.ordered.len + buf.sparse.len < buf.total_chunks {
		a.pending[chunk.id] = buf
		return AssemblyResult{}
	}
	a.pending.delete(chunk.id)
	if buf.received_size != buf.total_bytes {
		return error('ipc: assembled size ${buf.received_size} != declared ${buf.total_bytes}')
	}
	a.mu.unlock()
	locked = false
	// The completed transfer has been detached from pending. Other transfers
	// can proceed while we copy the payload into its final buffer.
	mut assembled := []u8{cap: buf.received_size}
	for part in buf.ordered {
		assembled << part
	}
	for i in buf.ordered.len .. buf.total_chunks {
		part := buf.sparse[i] or {
			return error('ipc: missing chunk ${i} for "${chunk.id}"')
		}
		assembled << part
	}
	return completed_assembly(chunk.id, buf.mime_type, assembled)
}

fn completed_assembly(id string, mime string, data []u8) AssemblyResult {
	return AssemblyResult{
		complete: true
		payload:  BinaryPayload{
			id:        id
			mime_type: mime
			data:      data
		}
	}
}

// abort discards any buffered chunks for `id`.
pub fn (mut a BinaryAssembler) abort(id string) {
	a.mu.lock()
	defer { a.mu.unlock() }
	a.pending.delete(id)
}

// pending_count returns the number of incomplete binary transfers.
pub fn (mut a BinaryAssembler) pending_count() int {
	a.mu.lock()
	defer { a.mu.unlock() }
	return a.pending.len
}

// BinaryStore is a thread-safe, memory-bounded store for `vulpi://ipc-bin/<id>`
// zero-port binary transfers.
pub struct BinaryStore {
pub:
	// max_total_bytes caps total buffered bytes across all entries.
	max_total_bytes int = default_max_binary_bytes
mut:
	mu &sync.Mutex = sync.new_mutex()
	// Keep the first transfer and its metadata inline. An empty id marks a vacant slot.
	first          BinaryPayload
	first_one_shot bool
	first_meta     BinaryEntryMeta
	entries        map[string]BinaryPayload
	one_shot       map[string]bool
	meta           map[string]BinaryEntryMeta
	total_bytes    int
}

struct BinaryEntryMeta {
	generation    u64
	created_at_ms i64
}

// generate_binary_id returns a cryptographically random 128-bit lowercase hex
// identifier suitable for `vulpi://ipc-bin/<id>` URLs.
pub fn generate_binary_id() !string {
	bytes := rand.bytes(16) or { return error('ipc: failed to generate binary id: ${err.msg()}') }
	return hex.encode(bytes)
}

// new_binary_store returns a BinaryStore bounded by `max_total_bytes`
// (`<= 0` uses `default_max_binary_bytes`).
pub fn new_binary_store(max_total_bytes int) BinaryStore {
	limit := if max_total_bytes > 0 { max_total_bytes } else { default_max_binary_bytes }
	return BinaryStore{
		max_total_bytes: limit
		mu:              sync.new_mutex()
	}
}

// Single-pass validation for BinaryStore ids without allocating.
fn validate_binary_store_id(id string) ! {
	mut has_non_space := false
	for i := 0; i < id.len; i++ {
		c := id[i]
		if c == `/` || c == `\\` {
			return error('ipc: unsafe binary store id "${id}"')
		}
		if c == `.` && i + 1 < id.len && id[i + 1] == `.` {
			return error('ipc: unsafe binary store id "${id}"')
		}
		if c != ` ` && c != `\t` && c != `\r` && c != `\n` {
			has_non_space = true
		}
	}
	if !has_non_space {
		return error('ipc: binary store id must not be empty')
	}
}

// put stores `payload` under `payload.id`, enforcing `max_total_bytes`
// and returning its `vulpi://ipc-bin/<id>` URI.
pub fn (mut s BinaryStore) put(payload BinaryPayload) !string {
	validate_binary_store_id(payload.id)!
	s.store_payload(payload, false, 0, time.ticks())!
	return ipc_bin_prefix + payload.id
}

// put_one_shot stores `payload` under `payload.id` marked for one-shot
// consumption (evicted automatically on first `get_or_consume` or `consume`).
pub fn (mut s BinaryStore) put_one_shot(payload BinaryPayload) !string {
	validate_binary_store_id(payload.id)!
	s.store_payload(payload, true, 0, time.ticks())!
	return ipc_bin_prefix + payload.id
}

// put_for_generation stores `payload` tagged with page `generation` so
// navigation reloads can purge stale entries cleanly.
pub fn (mut s BinaryStore) put_for_generation(payload BinaryPayload, generation u64, one_shot bool) !string {
	validate_binary_store_id(payload.id)!
	s.store_payload(payload, one_shot, generation, time.ticks())!
	return ipc_bin_prefix + payload.id
}

// put_random stores binary data under a fresh 128-bit CSPRNG identifier,
// returning `(id, vulpi://ipc-bin/<id>)`.
pub fn (mut s BinaryStore) put_random(mime_type string, data []u8, headers map[string]string, generation u64, one_shot bool) !(string, string) {
	id := generate_binary_id()!
	mime := if mime_type.trim_space() == '' {
		'application/octet-stream'
	} else {
		mime_type.trim_space()
	}
	payload := BinaryPayload{
		id:        id
		mime_type: mime
		data:      data
		headers:   headers
	}
	s.store_payload(payload, one_shot, generation, time.ticks())!
	return id, ipc_bin_prefix + id
}

// Keep URI allocation outside the write lock.
fn (mut s BinaryStore) store_payload(payload BinaryPayload, is_one_shot bool, generation u64, now_ms i64) ! {
	s.mu.lock()
	// Refill a vacant slot only when the map is empty so an id can
	// never be present in both places, including during replacement.
	inline_entry := s.first.id == payload.id || (s.first.id == '' && s.entries.len == 0)
	prev_len := if inline_entry {
		s.first.data.len
	} else if prev := s.entries[payload.id] {
		prev.data.len
	} else {
		0
	}
	remaining := s.total_bytes - prev_len
	if payload.data.len > s.max_total_bytes - remaining {
		s.mu.unlock()
		return error('ipc: binary store capacity ${s.max_total_bytes} exceeded')
	}
	entry_meta := BinaryEntryMeta{
		generation:    generation
		created_at_ms: now_ms
	}
	if inline_entry {
		s.first = payload
		s.first_one_shot = is_one_shot
		s.first_meta = entry_meta
	} else {
		s.entries[payload.id] = payload
		if is_one_shot {
			s.one_shot[payload.id] = true
		} else if s.one_shot.len > 0 {
			s.one_shot.delete(payload.id)
		}
		s.meta[payload.id] = entry_meta
	}
	s.total_bytes = remaining + payload.data.len
	s.mu.unlock()
}

// get returns a copy of the binary payload stored at `id`.
pub fn (mut s BinaryStore) get(id string) !BinaryPayload {
	s.mu.lock()
	if id != '' && id == s.first.id {
		payload := s.first
		s.mu.unlock()
		return payload
	}
	payload := s.entries[id] or {
		s.mu.unlock()
		return error('ipc: unknown binary payload "${id}"')
	}
	s.mu.unlock()
	return payload
}

// take returns and removes the binary payload stored at `id`.
pub fn (mut s BinaryStore) take(id string) !BinaryPayload {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.remove_locked(id) or { return error('ipc: unknown binary payload "${id}"') }
}

// consume returns and removes the binary payload stored at `id` (one-shot alias for `take`).
pub fn (mut s BinaryStore) consume(id string) !BinaryPayload {
	return s.take(id)
}

// get_or_consume removes and returns the payload if it was stored via `put_one_shot`,
// otherwise returns a copy without removing it.
pub fn (mut s BinaryStore) get_or_consume(id string) !BinaryPayload {
	if id == '' {
		return error('ipc: unknown binary payload "${id}"')
	}
	s.mu.lock()
	if id == s.first.id {
		if s.first_one_shot {
			payload := s.remove_locked(id) or {
				s.mu.unlock()
				return error('ipc: unknown binary payload "${id}"')
			}
			s.mu.unlock()
			return payload
		}
		payload := s.first
		s.mu.unlock()
		return payload
	}
	if s.one_shot.len > 0 && id in s.one_shot {
		payload := s.remove_locked(id) or {
			s.mu.unlock()
			return error('ipc: unknown binary payload "${id}"')
		}
		s.mu.unlock()
		return payload
	}
	payload := s.entries[id] or {
		s.mu.unlock()
		return error('ipc: unknown binary payload "${id}"')
	}
	s.mu.unlock()
	return payload
}

// delete removes any entry stored at `id`.
pub fn (mut s BinaryStore) delete(id string) {
	s.mu.lock()
	s.remove_locked(id)
	s.mu.unlock()
}

fn (mut s BinaryStore) remove_locked(id string) ?BinaryPayload {
	if id != '' && id == s.first.id {
		payload := s.first
		s.first = BinaryPayload{}
		s.first_one_shot = false
		s.first_meta = BinaryEntryMeta{}
		s.total_bytes -= payload.data.len
		return payload
	}
	if s.one_shot.len > 0 {
		s.one_shot.delete(id)
	}
	if s.meta.len > 0 {
		s.meta.delete(id)
	}
	if s.entries.len == 0 {
		return none
	}
	payload := s.entries[id] or { return none }
	s.entries.delete(id)
	s.total_bytes -= payload.data.len
	return payload
}

// purge_before_generation removes any entry tagged with `0 < generation < min_generation`,
// returning the number of evicted entries.
pub fn (mut s BinaryStore) purge_before_generation(min_generation u64) int {
	if min_generation == 0 {
		return 0
	}
	s.mu.lock()
	defer { s.mu.unlock() }
	mut removed := 0
	if s.first.id != '' && s.first_meta.generation > 0 && s.first_meta.generation < min_generation {
		if _ := s.remove_locked(s.first.id) {
			removed++
		}
	}
	if s.meta.len == 0 {
		return removed
	}
	mut to_remove := []string{}
	for id, m in s.meta {
		if m.generation > 0 && m.generation < min_generation {
			to_remove << id
		}
	}
	for id in to_remove {
		if _ := s.remove_locked(id) {
			removed++
		}
	}
	return removed
}

// purge_expired removes entries older than `max_age_ms` milliseconds,
// returning the number of evicted entries.
pub fn (mut s BinaryStore) purge_expired(max_age_ms i64) int {
	return s.purge_expired_at(max_age_ms, time.ticks())
}

// purge_expired_at removes entries older than `max_age_ms` relative to `now_ms`.
pub fn (mut s BinaryStore) purge_expired_at(max_age_ms i64, now_ms i64) int {
	if max_age_ms <= 0 {
		return 0
	}
	s.mu.lock()
	defer { s.mu.unlock() }
	mut removed := 0
	if s.first.id != '' && s.first_meta.created_at_ms > 0
		&& now_ms - s.first_meta.created_at_ms >= max_age_ms {
		if _ := s.remove_locked(s.first.id) {
			removed++
		}
	}
	if s.meta.len == 0 {
		return removed
	}
	mut to_remove := []string{}
	for id, m in s.meta {
		if m.created_at_ms > 0 && now_ms - m.created_at_ms >= max_age_ms {
			to_remove << id
		}
	}
	for id in to_remove {
		if _ := s.remove_locked(id) {
			removed++
		}
	}
	return removed
}

// total_bytes_used returns the total buffered byte size in the store.
pub fn (mut s BinaryStore) total_bytes_used() int {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.total_bytes
}
