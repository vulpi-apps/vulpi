// Module vulpi.ipc provides typed IPC between the web interface and
// native V code for Vulpi. Messages are routed by command name and
// correlated by id; unknown commands fail closed with an error.
//
// `Router` is safe for concurrent use across threads via an internal
// `sync.Mutex`, supports bounded-timeout and async worker dispatch,
// tracks request cancellation (`ipc.cancel`) with pending eviction,
// and coordinates streaming `Channel`s, binary payloads, and canonical
// `CommandSpec` schemas.
module ipc

import json2
import strings
import sync
import time

// default_max_message_bytes is the default ceiling for raw decoded IPC
// message envelopes: 1 MiB.
pub const default_max_message_bytes = 1024 * 1024

// max_cancelled_tombstones bounds the cancellation tombstone table so
// long-running sessions never leak unbounded cancelled request IDs.
const max_cancelled_tombstones = 4096

// command_ipc_cancel is the reserved IPC command name for cancelling an
// in-flight request or stream by correlation id.
pub const command_ipc_cancel = 'ipc.cancel'

// Message is a single IPC request or response.
// The `id` correlates a response with its request, `command` names the
// handler to invoke, and `payload` carries the string payload.
// `window` and `origin` carry trusted native caller identity stamped by
// the bridge (never decoded from untrusted wire JSON).
pub struct Message {
pub:
	// id correlates a response with its request.
	id string
	// command names the registered handler to invoke.
	command string
	// payload is the string payload carried by the message.
	payload string
	// window is the authenticated caller window label stamped by the bridge.
	window string @[json: '-']
	// origin is the authenticated caller origin stamped by the bridge.
	origin string @[json: '-']
}

// Handler handles one IPC message and returns its string result.
// Returning an error propagates the failure to the dispatcher.
// Note: V does not provide `recover()` for `panic()` inside native workers;
// handlers must return `!string` errors instead of panicking.
pub type Handler = fn (msg Message) !string

// AsyncReply delivers the result or error of an asynchronous `AsyncHandler`
// back to the IPC dispatcher (`err_msg == ''` means success).
pub type AsyncReply = fn (result string, err_msg string)

// AsyncHandler handles an IPC message asynchronously without holding a
// `DispatchQueue` worker thread. The handler may invoke `reply` immediately
// or later from any thread/callback; duplicate replies are ignored.
pub type AsyncHandler = fn (msg Message, reply AsyncReply)

// BinaryHandler handles an IPC message and returns raw binary bytes.
// When a `BinaryStore` is attached to the router, the result is stored under a
// one-shot `vulpi://ipc-bin/<token>` URI; otherwise a `BinaryEnvelope` is returned.
pub type BinaryHandler = fn (msg Message) ![]u8

// RawBinaryHandler handles a raw binary IPC request carrying `data`,
// metadata `headers`, and optional `args_json` without base64 decoding.
pub type RawBinaryHandler = fn (req BinaryRequest) ![]u8

// AsyncCallback receives the outcome of an asynchronous dispatch.
// When `err_msg` is empty, `result` holds the handler return value.
pub type AsyncCallback = fn (id string, result string, err_msg string)

// AsyncUserCallback receives the outcome of an asynchronous dispatch along
// with an opaque `user_data` pointer so callers can avoid capturing closures.
pub type AsyncUserCallback = fn (user_data voidptr, id string, result string, err_msg string)

// RawBinaryCallback receives the raw bytes or error of an asynchronous binary dispatch.
pub type RawBinaryCallback = fn (data []u8, err_msg string)

// RawBinaryUserCallback receives the raw bytes or error of an asynchronous
// binary dispatch along with an opaque `user_data` pointer.
pub type RawBinaryUserCallback = fn (user_data voidptr, data []u8, err_msg string)

// CancelHook is invoked when `Router.cancel(id)` runs so attached runtimes
// can cancel active stream runs and emit a single terminal frame (`IPC-8`).
pub type CancelHook = fn (id string) bool

// StreamTerminalKind identifies the single terminal outcome of a channel stream run.
pub enum StreamTerminalKind {
	end
	error
	cancelled
}

enum DispatchKind {
	sync
	async
	binary
	raw_binary
}

struct DispatchTarget {
	kind               DispatchKind
	sync_handler       Handler          = unsafe { nil }
	async_handler      AsyncHandler     = unsafe { nil }
	binary_handler     BinaryHandler    = unsafe { nil }
	raw_binary_handler RawBinaryHandler = unsafe { nil }
	binary_store       &BinaryStore     = unsafe { nil }
	max_binary_bytes   int
}

@[heap]
struct AsyncReplyOnce {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	replied bool
}

fn (mut o AsyncReplyOnce) try_claim() bool {
	o.mu.lock()
	defer { o.mu.unlock() }
	if o.replied {
		return false
	}
	o.replied = true
	return true
}

// PendingMeta holds timing metadata for a tracked pending request.
struct PendingMeta {
	created_at_ms i64
	timeout_ms    i64
}

// DispatchResult carries the result or error of one handler execution.
struct DispatchResult {
	ok      bool
	result  string
	err_msg string
}

// DispatchJob is a single heap-allocated queued item for `DispatchQueue`.
// Passing a pointer through the channel lets workers clear payload slices
// immediately on completion so consumed channel slots never pin large bodies.
@[heap]
struct DispatchJob {
mut:
	msg           Message
	timeout_ms    i64
	cb            AsyncCallback     = unsafe { nil }
	user_data     voidptr           = unsafe { nil }
	user_cb       AsyncUserCallback = unsafe { nil }
	is_bin        bool
	bin_req       BinaryRequest
	bin_cb        RawBinaryCallback     = unsafe { nil }
	bin_user_data voidptr               = unsafe { nil }
	bin_user_cb   RawBinaryUserCallback = unsafe { nil }
	is_stream_bin bool
	stream_req    &BinaryStreamRequest    = unsafe { nil }
	stream_cb     StreamingBinaryCallback = unsafe { nil }
	stop          bool
}

fn (mut j DispatchJob) clear() {
	j.msg = Message{}
	j.cb = unsafe { nil }
	j.user_data = unsafe { nil }
	j.user_cb = unsafe { nil }
	j.bin_req = BinaryRequest{}
	j.bin_cb = unsafe { nil }
	j.bin_user_data = unsafe { nil }
	j.bin_user_cb = unsafe { nil }
	j.is_stream_bin = false
	j.stream_req = unsafe { nil }
	j.stream_cb = unsafe { nil }
}

// RouterState holds the heap-allocated, mutex-protected state shared
// across value copies of a `Router`.
@[heap]
struct RouterState {
mut:
	mu                        &sync.Mutex = sync.new_mutex()
	handlers                  map[string]Handler
	async_handlers            map[string]AsyncHandler
	binary_handlers           map[string]BinaryHandler
	raw_binary_handlers       map[string]RawBinaryHandler
	stream_binary_handlers    map[string]StreamingBinaryHandler
	binary_store              &BinaryStore = unsafe { nil }
	max_payload_bytes         int
	command_max_payload_bytes map[string]int
	pending                   map[string]Message
	pending_meta              map[string]PendingMeta
	active_requests           map[string]bool
	cancelled                 map[string]int
	cancelled_order           []string
	cancelled_head            int
	channels                  map[string]&Channel
	stream_seq                u64
	active_streams            map[string]u64
	cancel_hooks              []CancelHook
	schemas                   map[string]CommandSpec
}

// new_router_state allocates a fresh RouterState with an initialized Mutex.
fn new_router_state() &RouterState {
	return &RouterState{
		mu: sync.new_mutex()
	}
}

// Router routes IPC messages to handlers registered by command name.
// Dispatching an unregistered command returns an error, so the router
// fails closed. The router also tracks pending requests by id so a
// response can be correlated with the request that produced it, and
// supports concurrent access, cancellation, timeout eviction, channels,
// and command schema registration.
pub struct Router {
mut:
	state &RouterState = new_router_state()
}

// DispatchQueue runs IPC dispatches asynchronously on a bounded worker
// pool so slow handlers never block the UI or caller thread.
@[heap]
pub struct DispatchQueue {
mut:
	router      Router
	jobs        chan &DispatchJob
	workers     []thread
	worker_tids []u64
	worker_num  int
	queue_cap   int
	in_flight   int
	mu          &sync.Mutex = sync.new_mutex()
	closed      bool
}

// new_message returns a Message with the given id, command, and payload.
pub fn new_message(id string, command string, payload string) Message {
	return Message{
		id:      id
		command: command
		payload: payload
	}
}

// encode_message serializes `msg` to a JSON wire envelope.
pub fn encode_message(msg Message) string {
	mut sb := strings.new_builder(64 + msg.id.len + msg.command.len + msg.payload.len)
	json2.encode_append(msg, mut sb)
	return sb.str()
}

// encode_message_append appends the JSON wire envelope for `msg` directly
// into `dst` without allocating an intermediate string.
pub fn encode_message_append(msg Message, mut dst []u8) {
	json2.encode_append(msg, mut dst)
}

// decode_message parses a JSON IPC wire envelope, enforcing `max_bytes`
// (defaulting to `default_max_message_bytes` when <= 0) before decoding
// JSON and rejecting empty `id` or `command` fields.
pub fn decode_message(raw string, max_bytes int) !Message {
	limit := if max_bytes > 0 { max_bytes } else { default_max_message_bytes }
	if raw.len > limit {
		return error('ipc: message of ${raw.len} bytes exceeds max_bytes ${limit}')
	}
	if raw.trim_space() == '' {
		return error('ipc: message is empty')
	}
	msg := json2.decode_standard[Message](raw) or {
		return error('ipc: invalid message JSON: ${err.msg()}')
	}
	if msg.id.trim_space() == '' {
		return error('ipc: empty request id')
	}
	if msg.command.trim_space() == '' {
		return error('ipc: empty command')
	}
	return msg
}

// new_router returns an empty Router with no handlers registered.
// Every dispatch on an empty router fails with an unknown command error.
pub fn new_router() Router {
	return Router{
		state: new_router_state()
	}
}

// ensure_state guarantees `r.state` and its mutex are initialized.
fn (r Router) ensure_state() &RouterState {
	return r.state
}

// register registers `handler` for `command`, replacing any handler
// previously registered under the same name.
pub fn (mut r Router) register(command string, handler Handler) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.handlers[command] = handler
	if st.async_handlers.len > 0 {
		st.async_handlers.delete(command)
	}
	if st.binary_handlers.len > 0 {
		st.binary_handlers.delete(command)
	}
	if st.raw_binary_handlers.len > 0 {
		st.raw_binary_handlers.delete(command)
	}
	if st.stream_binary_handlers.len > 0 {
		st.stream_binary_handlers.delete(command)
	}
}

// register_async registers an asynchronous `AsyncHandler` for `command`,
// replacing any previous sync, async, or binary handler under `command`.
pub fn (mut r Router) register_async(command string, handler AsyncHandler) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.async_handlers[command] = handler
	if st.handlers.len > 0 {
		st.handlers.delete(command)
	}
	if st.binary_handlers.len > 0 {
		st.binary_handlers.delete(command)
	}
	if st.raw_binary_handlers.len > 0 {
		st.raw_binary_handlers.delete(command)
	}
	if st.stream_binary_handlers.len > 0 {
		st.stream_binary_handlers.delete(command)
	}
}

// register_binary registers a `BinaryHandler` returning raw `[]u8` for `command`,
// replacing any previous sync, async, or binary handler under `command`.
pub fn (mut r Router) register_binary(command string, handler BinaryHandler) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.binary_handlers[command] = handler
	if st.handlers.len > 0 {
		st.handlers.delete(command)
	}
	if st.async_handlers.len > 0 {
		st.async_handlers.delete(command)
	}
	if st.raw_binary_handlers.len > 0 {
		st.raw_binary_handlers.delete(command)
	}
	if st.stream_binary_handlers.len > 0 {
		st.stream_binary_handlers.delete(command)
	}
}

// register_binary_raw registers a `RawBinaryHandler` receiving `BinaryRequest`
// (`data`, `headers`, `args_json`) directly for `command`.
pub fn (mut r Router) register_binary_raw(command string, handler RawBinaryHandler) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.raw_binary_handlers[command] = handler
	if st.handlers.len > 0 {
		st.handlers.delete(command)
	}
	if st.async_handlers.len > 0 {
		st.async_handlers.delete(command)
	}
	if st.binary_handlers.len > 0 {
		st.binary_handlers.delete(command)
	}
	if st.stream_binary_handlers.len > 0 {
		st.stream_binary_handlers.delete(command)
	}
}

// register_with_limit registers `handler` for `command` with a per-command
// `max_payload_bytes` override (`<= 0` inherits the global limit).
pub fn (mut r Router) register_with_limit(command string, max_payload_bytes int, handler Handler) {
	r.register(command, handler)
	r.set_command_max_payload_bytes(command, max_payload_bytes)
}

// register_async_with_limit registers `handler` for `command` with a
// per-command `max_payload_bytes` override (`<= 0` inherits the global limit).
pub fn (mut r Router) register_async_with_limit(command string, max_payload_bytes int, handler AsyncHandler) {
	r.register_async(command, handler)
	r.set_command_max_payload_bytes(command, max_payload_bytes)
}

// register_binary_with_limit registers `handler` for `command` with a
// per-command `max_payload_bytes` override (`<= 0` inherits the global limit).
pub fn (mut r Router) register_binary_with_limit(command string, max_payload_bytes int, handler BinaryHandler) {
	r.register_binary(command, handler)
	r.set_command_max_payload_bytes(command, max_payload_bytes)
}

// register_binary_raw_with_limit registers `handler` for `command` with a
// per-command `max_payload_bytes` override (`<= 0` inherits the global limit).
pub fn (mut r Router) register_binary_raw_with_limit(command string, max_payload_bytes int, handler RawBinaryHandler) {
	r.register_binary_raw(command, handler)
	r.set_command_max_payload_bytes(command, max_payload_bytes)
}

// attach_binary_store attaches `store` to `r` so `register_binary` handlers
// store results under one-shot `vulpi://ipc-bin/<token>` entries.
pub fn (mut r Router) attach_binary_store(mut store BinaryStore) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.binary_store = unsafe { &store }
}

// unregister removes the handler for `command`, if one is registered.
// Later dispatches for that command fail as unknown.
pub fn (mut r Router) unregister(command string) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.handlers.delete(command)
	st.async_handlers.delete(command)
	st.binary_handlers.delete(command)
	st.raw_binary_handlers.delete(command)
	st.stream_binary_handlers.delete(command)
	st.command_max_payload_bytes.delete(command)
}

// has_handler reports whether a sync, async, or binary handler is registered for `command`.
pub fn (r Router) has_handler(command string) bool {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	return command in st.handlers || command in st.async_handlers || command in st.binary_handlers
		|| command in st.raw_binary_handlers || command in st.stream_binary_handlers
}

// has_async_handler reports whether an `AsyncHandler` is registered for `command`.
pub fn (r Router) has_async_handler(command string) bool {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	return command in st.async_handlers
}

// has_binary_handler reports whether a `BinaryHandler`, `RawBinaryHandler`, or
// `StreamingBinaryHandler` is registered for `command`.
pub fn (r Router) has_binary_handler(command string) bool {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	return command in st.binary_handlers || command in st.raw_binary_handlers
		|| command in st.stream_binary_handlers
}

// copy_handlers copies registered handlers for `commands` into `dst`, returning
// an error if any command in `commands` has no handler registered on `r`.
pub fn (r Router) copy_handlers(commands []string, mut dst Router) ! {
	mut st := r.ensure_state()
	mut dst_st := dst.ensure_state()
	if st == dst_st {
		st.mu.lock()
		defer { st.mu.unlock() }
		for cmd in commands {
			if cmd !in st.handlers && cmd !in st.async_handlers && cmd !in st.binary_handlers
				&& cmd !in st.raw_binary_handlers {
				return error('ipc: unknown command "${cmd}"')
			}
		}
		return
	}
	st.mu.lock()
	defer { st.mu.unlock() }
	dst_st.mu.lock()
	defer { dst_st.mu.unlock() }
	for cmd in commands {
		if h := st.handlers[cmd] {
			dst_st.handlers[cmd] = h
			dst_st.async_handlers.delete(cmd)
			dst_st.binary_handlers.delete(cmd)
			dst_st.raw_binary_handlers.delete(cmd)
		} else if ah := st.async_handlers[cmd] {
			dst_st.async_handlers[cmd] = ah
			dst_st.handlers.delete(cmd)
			dst_st.binary_handlers.delete(cmd)
			dst_st.raw_binary_handlers.delete(cmd)
		} else if bh := st.binary_handlers[cmd] {
			dst_st.binary_handlers[cmd] = bh
			dst_st.handlers.delete(cmd)
			dst_st.async_handlers.delete(cmd)
			dst_st.raw_binary_handlers.delete(cmd)
		} else if rbh := st.raw_binary_handlers[cmd] {
			dst_st.raw_binary_handlers[cmd] = rbh
			dst_st.handlers.delete(cmd)
			dst_st.async_handlers.delete(cmd)
			dst_st.binary_handlers.delete(cmd)
		} else {
			return error('ipc: unknown command "${cmd}"')
		}
		if limit := st.command_max_payload_bytes[cmd] {
			dst_st.command_max_payload_bytes[cmd] = limit
		}
	}
}

// set_max_payload_bytes configures the maximum binary envelope decode size for
// `r` (`<= 0` resets to `default_max_binary_bytes`).
pub fn (mut r Router) set_max_payload_bytes(max_bytes int) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.max_payload_bytes = if max_bytes > 0 { max_bytes } else { 0 }
}

// max_payload_bytes returns the configured binary envelope decode limit for `r`
// (falling back to `default_max_binary_bytes` when unset).
pub fn (r Router) max_payload_bytes() int {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	return if st.max_payload_bytes > 0 { st.max_payload_bytes } else { default_max_binary_bytes }
}

// set_command_max_payload_bytes sets a per-command payload byte ceiling for
// `command` (`<= 0` clears the override and falls back to the global default).
pub fn (mut r Router) set_command_max_payload_bytes(command string, max_bytes int) {
	if command.trim_space() == '' {
		return
	}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	if max_bytes > 0 {
		st.command_max_payload_bytes[command] = max_bytes
	} else {
		st.command_max_payload_bytes.delete(command)
	}
}

// command_max_payload_bytes returns the explicit per-command payload byte limit
// for `command`, or `0` if none is configured.
pub fn (r Router) command_max_payload_bytes(command string) int {
	if command == '' {
		return 0
	}
	mut st := r.ensure_state()
	st.mu.lock()
	if st.command_max_payload_bytes.len > 0 {
		if limit := st.command_max_payload_bytes[command] {
			if limit > 0 {
				st.mu.unlock()
				return limit
			}
		}
	}
	if st.schemas.len > 0 {
		if spec := st.schemas[command] {
			if spec.max_payload_bytes > 0 {
				st.mu.unlock()
				return spec.max_payload_bytes
			}
		}
	}
	st.mu.unlock()
	return 0
}

// effective_max_payload_bytes resolves the payload byte limit for `command`,
// preferring any per-command override over `fallback` (or `default_max_message_bytes`).
pub fn (r Router) effective_max_payload_bytes(command string, fallback int) int {
	if cmd_limit := r.command_limit_opt(command) {
		return cmd_limit
	}
	if fallback > 0 {
		return fallback
	}
	return default_max_message_bytes
}

fn (r Router) command_limit_opt(command string) ?int {
	limit := r.command_max_payload_bytes(command)
	if limit > 0 {
		return limit
	}
	return none
}

// max_registered_payload_bytes returns the largest byte limit among
// `default_limit` and all registered per-command limits.
pub fn (r Router) max_registered_payload_bytes(default_limit int) int {
	mut highest := if default_limit > 0 { default_limit } else { default_max_message_bytes }
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	for _, limit in st.command_max_payload_bytes {
		if limit > highest {
			highest = limit
		}
	}
	for _, spec in st.schemas {
		if spec.max_payload_bytes > highest {
			highest = spec.max_payload_bytes
		}
	}
	return highest
}

// command_payload_limits returns a snapshot map of all positive per-command
// payload byte limits registered via handlers or `CommandSpec`s.
pub fn (r Router) command_payload_limits() map[string]int {
	mut out := map[string]int{}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	for cmd, spec in st.schemas {
		if spec.max_payload_bytes > 0 {
			out[cmd] = spec.max_payload_bytes
		}
	}
	for cmd, limit in st.command_max_payload_bytes {
		if limit > 0 {
			out[cmd] = limit
		}
	}
	return out
}

// lookup_dispatch_target resolves the handler kind and metadata for `command`
// while verifying `id` is not cancelled, releasing the lock before invocation.
fn (r Router) lookup_dispatch_target(id string, command string) !DispatchTarget {
	if command == '' {
		return error('ipc: empty command')
	}
	mut st := r.ensure_state()
	st.mu.lock()
	if st.cancelled.len > 0 && id != '' && id in st.cancelled {
		st.mu.unlock()
		return error('ipc: request "${id}" was cancelled')
	}
	if h := st.handlers[command] {
		st.mu.unlock()
		return DispatchTarget{
			kind:         .sync
			sync_handler: h
		}
	}
	if st.async_handlers.len > 0 {
		if ah := st.async_handlers[command] {
			st.mu.unlock()
			return DispatchTarget{
				kind:          .async
				async_handler: ah
			}
		}
	}
	if st.binary_handlers.len > 0 || st.raw_binary_handlers.len > 0 {
		cmd_limit := if st.command_max_payload_bytes.len > 0 {
			st.command_max_payload_bytes[command] or { 0 }
		} else {
			0
		}
		max_bin := if cmd_limit > 0 {
			cmd_limit
		} else if st.max_payload_bytes > 0 {
			st.max_payload_bytes
		} else {
			default_max_binary_bytes
		}
		if st.binary_handlers.len > 0 {
			if bh := st.binary_handlers[command] {
				binary_store := st.binary_store
				st.mu.unlock()
				return DispatchTarget{
					kind:             .binary
					binary_handler:   bh
					binary_store:     binary_store
					max_binary_bytes: max_bin
				}
			}
		}
		if st.raw_binary_handlers.len > 0 {
			if rbh := st.raw_binary_handlers[command] {
				binary_store := st.binary_store
				st.mu.unlock()
				return DispatchTarget{
					kind:               .raw_binary
					raw_binary_handler: rbh
					binary_store:       binary_store
					max_binary_bytes:   max_bin
				}
			}
		}
	}
	st.mu.unlock()
	return error('ipc: unknown command "${command}"')
}

fn invoke_binary_target(target DispatchTarget, msg Message) !string {
	bytes := if target.kind == .raw_binary {
		limit := if target.max_binary_bytes > 0 {
			target.max_binary_bytes
		} else {
			default_max_binary_bytes
		}
		req := decode_binary_request(msg.payload, limit)!
		target.raw_binary_handler(req)!
	} else {
		target.binary_handler(msg)!
	}
	token := generate_binary_id()!
	if target.binary_store != unsafe { nil } {
		mut store := unsafe { target.binary_store }
		uri := store.put_one_shot(BinaryPayload{
			id:        token
			mime_type: 'application/octet-stream'
			data:      bytes
		})!
		return '{"__vulpi_bin_uri":"${uri}","bytes":${bytes.len}}'
	}
	return encode_binary_envelope(BinaryPayload{
		id:        if msg.id.trim_space() != '' { msg.id } else { token }
		mime_type: 'application/octet-stream'
		data:      bytes
	})
}

fn invoke_async_target_blocking(handler AsyncHandler, msg Message, timeout_ms i64) !string {
	ch := chan DispatchResult{cap: 1}
	mut once := &AsyncReplyOnce{}
	handler(msg, fn [mut once, ch] (result string, err_msg string) {
		if !once.try_claim() {
			return
		}
		ch <- DispatchResult{
			ok:      err_msg == ''
			result:  result
			err_msg: err_msg
		}
	})
	mut outcome := DispatchResult{}
	if timeout_ms <= 0 {
		outcome = <-ch
	} else {
		mut timed_out := false
		select {
			got := <-ch {
				outcome = got
			}
			timeout_ms * time.millisecond {
				timed_out = true
			}
		}
		if timed_out {
			once.try_claim()
			return error('ipc: request "${msg.id}" timed out after ${timeout_ms}ms')
		}
	}
	if !outcome.ok {
		return error(outcome.err_msg)
	}
	return outcome.result
}

fn binary_mime_from_headers(headers map[string]string) string {
	for k, v in headers {
		if k.to_lower() == 'content-type' && v.trim_space() != '' {
			return v.trim_space()
		}
	}
	return 'application/octet-stream'
}

fn has_custom_binary_headers(headers map[string]string) bool {
	for k, _ in headers {
		kl := k.to_lower()
		if kl in ['origin', 'host', 'content-type', 'content-length', 'user-agent', 'accept',
			'accept-encoding', 'accept-language', 'referer', 'connection', 'cache-control', 'pragma',
			'x-vulpi-request-id', 'x-vulpi-frame-token', 'x-vulpi-args']
			|| kl.starts_with('sec-') {
			continue
		}
		return true
	}
	return false
}

// dispatch_binary_raw invokes the `RawBinaryHandler` or `BinaryHandler`
// registered for `command`, preserving raw `data`, `headers`, and `args_json`.
pub fn (r Router) dispatch_binary_raw(command string, msg_id string, data []u8, headers map[string]string, args_json string) ![]u8 {
	target := r.lookup_dispatch_target(msg_id, command)!
	if target.kind == .raw_binary {
		return target.raw_binary_handler(BinaryRequest{
			id:        if msg_id.trim_space() != '' { msg_id } else { 'ipc-bin-raw' }
			mime_type: binary_mime_from_headers(headers)
			headers:   headers
			args_json: args_json
			data:      data
		})
	}
	if target.kind != .binary {
		return error('ipc: command "${command}" is not registered as a binary handler')
	}
	if args_json.trim_space() != '' || has_custom_binary_headers(headers) {
		encoded := encode_binary_request(BinaryRequest{
			id:        if msg_id.trim_space() != '' { msg_id } else { 'ipc-bin-raw' }
			mime_type: binary_mime_from_headers(headers)
			headers:   headers
			args_json: args_json
			data:      data
		})!
		return target.binary_handler(Message{
			id:      msg_id
			command: command
			payload: encoded
		})
	}
	return target.binary_handler(Message{
		id:      msg_id
		command: command
		payload: data.bytestr()
	})
}

// dispatch_binary invokes the `BinaryHandler` registered for `msg.command`
// and returns its raw binary byte slice directly.
pub fn (r Router) dispatch_binary(msg Message) ![]u8 {
	target := r.lookup_dispatch_target(msg.id, msg.command)!
	if target.kind == .raw_binary {
		limit := if target.max_binary_bytes > 0 {
			target.max_binary_bytes
		} else {
			default_max_binary_bytes
		}
		req := decode_binary_request(msg.payload, limit)!
		return target.raw_binary_handler(req)
	}
	if target.kind != .binary {
		return error('ipc: command "${msg.command}" is not registered as a binary handler')
	}
	return target.binary_handler(msg)
}

// dispatch invokes the handler registered for `msg.command` and returns
// its result. It returns an error for an empty command, a cancelled
// request id, or an unknown command, and it propagates any error
// returned by the handler.
pub fn (r Router) dispatch(msg Message) !string {
	if msg.command == '' {
		return error('ipc: empty command')
	}
	mut st := r.state
	st.mu.lock()
	if st.cancelled.len > 0 && msg.id != '' && msg.id in st.cancelled {
		st.mu.unlock()
		return error('ipc: request "${msg.id}" was cancelled')
	}
	if h := st.handlers[msg.command] {
		st.mu.unlock()
		return h(msg)
	}
	st.mu.unlock()
	target := r.lookup_dispatch_target(msg.id, msg.command)!
	match target.kind {
		.sync { return target.sync_handler(msg) }
		.binary, .raw_binary { return invoke_binary_target(target, msg) }
		.async { return invoke_async_target_blocking(target.async_handler, msg, 0) }
	}
}

// dispatch_with_timeout invokes the handler for `msg.command` with a
// timeout in milliseconds (`timeout_ms <= 0` runs synchronously without a
// timer). On timeout or cancellation, any pending entry for `msg.id` is
// evicted so `pending` cannot leak.
pub fn (r Router) dispatch_with_timeout(msg Message, timeout_ms i64) !string {
	r.mark_active_request(msg.id, true)
	defer {
		r.mark_active_request(msg.id, false)
	}
	target := r.lookup_dispatch_target(msg.id, msg.command)!
	if target.kind == .async {
		res := invoke_async_target_blocking(target.async_handler, msg, timeout_ms) or {
			r.evict_pending(msg.id)
			return err
		}
		if msg.id != '' && r.is_cancelled(msg.id) {
			r.evict_pending(msg.id)
			return error('ipc: request "${msg.id}" was cancelled')
		}
		return res
	}
	if timeout_ms <= 0 {
		res := if target.kind in [.binary, .raw_binary] {
			invoke_binary_target(target, msg)!
		} else {
			target.sync_handler(msg)!
		}
		if msg.id != '' && r.is_cancelled(msg.id) {
			return error('ipc: request "${msg.id}" was cancelled')
		}
		return res
	}
	ch := chan DispatchResult{cap: 1}
	spawn fn (t DispatchTarget, m Message, out chan DispatchResult) {
		res := if t.kind in [.binary, .raw_binary] {
			invoke_binary_target(t, m)
		} else {
			t.sync_handler(m)
		} or {
			out <- DispatchResult{
				ok:      false
				err_msg: err.msg()
			}
			return
		}
		out <- DispatchResult{
			ok:     true
			result: res
		}
	}(target, msg, ch)
	mut timed_out := false
	mut outcome := DispatchResult{}
	select {
		got := <-ch {
			outcome = got
		}
		timeout_ms * time.millisecond {
			timed_out = true
		}
	}
	if timed_out {
		r.evict_pending(msg.id)
		return error('ipc: request "${msg.id}" timed out after ${timeout_ms}ms')
	}
	if msg.id != '' && r.is_cancelled(msg.id) {
		r.evict_pending(msg.id)
		return error('ipc: request "${msg.id}" was cancelled')
	}
	if !outcome.ok {
		return error(outcome.err_msg)
	}
	return outcome.result
}

// dispatch_async runs `msg` asynchronously and delivers the result or error string to `cb`.
// `AsyncHandler` targets run without spawning an extra blocking thread when `timeout_ms <= 0`.
pub fn (r Router) dispatch_async(msg Message, timeout_ms i64, cb AsyncCallback) {
	if target := r.lookup_dispatch_target(msg.id, msg.command) {
		if target.kind == .async && timeout_ms <= 0 {
			mut once := &AsyncReplyOnce{}
			rt := r
			msg_id := msg.id
			rt.mark_active_request(msg_id, true)
			target.async_handler(msg, fn [mut once, cb, msg_id, rt] (result string, err_msg string) {
				if !once.try_claim() {
					return
				}
				rt.mark_active_request(msg_id, false)
				if msg_id != '' && rt.is_cancelled(msg_id) {
					rt.evict_pending(msg_id)
					if cb != unsafe { nil } {
						cb(msg_id, '', 'ipc: request "${msg_id}" was cancelled')
					}
					return
				}
				if cb != unsafe { nil } {
					cb(msg_id, result, err_msg)
				}
			})
			return
		}
	}
	r.mark_active_request(msg.id, true)
	router_copy := r
	spawn fn (rt Router, m Message, t_ms i64, callback AsyncCallback) {
		defer {
			rt.mark_active_request(m.id, false)
		}
		res := rt.dispatch_with_timeout(m, t_ms) or {
			if callback != unsafe { nil } {
				callback(m.id, '', err.msg())
			}
			return
		}
		if callback != unsafe { nil } {
			callback(m.id, res, '')
		}
	}(router_copy, msg, timeout_ms, cb)
}

// new_dispatch_queue starts a bounded worker pool of `workers` threads
// and a buffered queue of `queue_cap` jobs for asynchronous IPC
// execution without blocking callers.
pub fn new_dispatch_queue(router Router, workers int, queue_cap int) !&DispatchQueue {
	if workers <= 0 {
		return error('ipc: dispatch queue workers must be positive')
	}
	if queue_cap <= 0 {
		return error('ipc: dispatch queue capacity must be positive')
	}
	mut q := &DispatchQueue{
		router:      router
		jobs:        chan &DispatchJob{cap: queue_cap}
		worker_tids: []u64{len: workers, init: 0}
		worker_num:  workers
		queue_cap:   queue_cap
	}
	for i in 0 .. workers {
		q.workers << spawn dispatch_worker(mut q, i)
	}
	return q
}

// worker_count returns the configured number of dispatch worker threads.
pub fn (q &DispatchQueue) worker_count() int {
	return q.worker_num
}

// queue_capacity returns the configured capacity of the dispatch job queue.
pub fn (q &DispatchQueue) queue_capacity() int {
	return q.queue_cap
}

// in_flight_count returns the number of jobs currently executing on worker slots.
pub fn (q &DispatchQueue) in_flight_count() int {
	mut mq := unsafe { q }
	mq.mu.lock()
	defer { mq.mu.unlock() }
	return mq.in_flight
}

fn (mut q DispatchQueue) finish_in_flight() {
	q.mu.lock()
	if q.in_flight > 0 {
		q.in_flight--
	}
	q.mu.unlock()
}

fn notify_dispatch_reply(cb AsyncCallback, user_cb AsyncUserCallback, user_data voidptr, id string, result string, err_msg string) {
	if user_cb != unsafe { nil } {
		user_cb(user_data, id, result, err_msg)
	} else if cb != unsafe { nil } {
		cb(id, result, err_msg)
	}
}

fn run_dispatch_job(mut q DispatchQueue, router Router, mut job DispatchJob) {
	q.mu.lock()
	q.in_flight++
	q.mu.unlock()
	msg_id := job.msg.id
	defer {
		job.clear()
		q.finish_in_flight()
		router.mark_active_request(msg_id, false)
	}
	if job.is_bin {
		bin_cb := job.bin_cb
		bin_user_cb := job.bin_user_cb
		bin_user_data := job.bin_user_data
		bytes := router.dispatch_binary_raw(job.msg.command, msg_id, job.bin_req.data,
			job.bin_req.headers, job.bin_req.args_json) or {
			if bin_user_cb != unsafe { nil } {
				bin_user_cb(bin_user_data, []u8{}, err.msg())
			} else if bin_cb != unsafe { nil } {
				bin_cb([]u8{}, err.msg())
			}
			return
		}
		if bin_user_cb != unsafe { nil } {
			bin_user_cb(bin_user_data, bytes, '')
		} else if bin_cb != unsafe { nil } {
			bin_cb(bytes, '')
		}
		return
	}
	if job.is_stream_bin {
		stream_cb := job.stream_cb
		mut stream_req := job.stream_req
		if isnil(stream_req) {
			if stream_cb != unsafe { nil } {
				stream_cb(false, BinaryStreamResponse{}, 'ipc: nil binary stream request')
			}
			return
		}
		resp := router.dispatch_binary_stream(job.msg.command, mut stream_req) or {
			if stream_cb != unsafe { nil } {
				stream_cb(false, BinaryStreamResponse{}, err.msg())
			}
			return
		}
		if stream_cb != unsafe { nil } {
			stream_cb(true, resp, '')
		} else {
			mut r_close := resp
			r_close.close()
		}
		return
	}
	cb := job.cb
	user_cb := job.user_cb
	user_data := job.user_data
	target := router.lookup_dispatch_target(msg_id, job.msg.command) or {
		notify_dispatch_reply(cb, user_cb, user_data, msg_id, '', err.msg())
		return
	}
	if target.kind == .async {
		mut once := &AsyncReplyOnce{}
		if job.timeout_ms <= 0 {
			target.async_handler(job.msg, fn [mut once, cb, user_cb, user_data, msg_id, router] (result string, err_msg string) {
				if !once.try_claim() {
					return
				}
				if msg_id != '' && router.is_cancelled(msg_id) {
					router.evict_pending(msg_id)
					notify_dispatch_reply(cb, user_cb, user_data, msg_id, '',
						'ipc: request "${msg_id}" was cancelled')
					return
				}
				notify_dispatch_reply(cb, user_cb, user_data, msg_id, result, err_msg)
			})
			return
		}
		ch := chan DispatchResult{cap: 1}
		t_ms := job.timeout_ms
		target.async_handler(job.msg, fn [mut once, ch] (result string, err_msg string) {
			if !once.try_claim() {
				return
			}
			ch <- DispatchResult{
				ok:      err_msg == ''
				result:  result
				err_msg: err_msg
			}
		})
		spawn fn [mut once, ch, cb, user_cb, user_data, msg_id, router, t_ms] () {
			mut timed_out := false
			mut outcome := DispatchResult{}
			select {
				got := <-ch {
					outcome = got
				}
				t_ms * time.millisecond {
					timed_out = true
				}
			}
			if timed_out {
				once.try_claim()
				router.evict_pending(msg_id)
				notify_dispatch_reply(cb, user_cb, user_data, msg_id, '',
					'ipc: request "${msg_id}" timed out after ${t_ms}ms')
				return
			}
			if msg_id != '' && router.is_cancelled(msg_id) {
				router.evict_pending(msg_id)
				notify_dispatch_reply(cb, user_cb, user_data, msg_id, '',
					'ipc: request "${msg_id}" was cancelled')
				return
			}
			if outcome.ok {
				notify_dispatch_reply(cb, user_cb, user_data, msg_id, outcome.result, '')
			} else {
				notify_dispatch_reply(cb, user_cb, user_data, msg_id, '', outcome.err_msg)
			}
		}()
		return
	}
	res := router.dispatch_with_timeout(job.msg, job.timeout_ms) or {
		notify_dispatch_reply(cb, user_cb, user_data, msg_id, '', err.msg())
		return
	}
	notify_dispatch_reply(cb, user_cb, user_data, msg_id, res, '')
}

// dispatch_worker consumes queued IPC jobs until `jobs` closes or a stop sentinel arrives.
fn dispatch_worker(mut q DispatchQueue, worker_idx int) {
	tid := sync.thread_id()
	q.mu.lock()
	if worker_idx >= 0 && worker_idx < q.worker_tids.len {
		q.worker_tids[worker_idx] = tid
	}
	router := q.router
	jobs := q.jobs
	q.mu.unlock()
	for {
		mut job := <-jobs or { return }
		if job == unsafe { nil } || job.stop {
			return
		}
		run_dispatch_job(mut q, router, mut job)
	}
}

// submit enqueues `msg` onto the worker pool. It returns an error when
// the queue is closed or full (non-blocking backpressure).
pub fn (mut q DispatchQueue) submit(msg Message, timeout_ms i64, cb AsyncCallback) ! {
	q.mu.lock()
	if q.closed {
		q.mu.unlock()
		return error('ipc: dispatch queue is closed')
	}
	q.router.mark_active_request(msg.id, true)
	job := &DispatchJob{
		msg:        msg
		timeout_ms: timeout_ms
		cb:         cb
	}
	select {
		q.jobs <- job {
			q.mu.unlock()
			return
		}
		else {
			q.mu.unlock()
			q.router.mark_active_request(msg.id, false)
			return error('ipc: dispatch queue is full')
		}
	}
}

// submit_with_data enqueues `msg` onto the worker pool and delivers the result
// through a non-capturing `AsyncUserCallback` paired with `user_data`.
pub fn (mut q DispatchQueue) submit_with_data(msg Message, timeout_ms i64, user_data voidptr, cb AsyncUserCallback) ! {
	q.mu.lock()
	if q.closed {
		q.mu.unlock()
		return error('ipc: dispatch queue is closed')
	}
	q.router.mark_active_request(msg.id, true)
	job := &DispatchJob{
		msg:        msg
		timeout_ms: timeout_ms
		user_data:  user_data
		user_cb:    cb
	}
	select {
		q.jobs <- job {
			q.mu.unlock()
			return
		}
		else {
			q.mu.unlock()
			q.router.mark_active_request(msg.id, false)
			return error('ipc: dispatch queue is full')
		}
	}
}

// submit_binary enqueues a raw binary command execution onto the bounded worker pool (`IPC-3`).
pub fn (mut q DispatchQueue) submit_binary(command string, msg_id string, data []u8, headers map[string]string, args_json string, cb RawBinaryCallback) ! {
	q.mu.lock()
	if q.closed {
		q.mu.unlock()
		return error('ipc: dispatch queue is closed')
	}
	q.router.mark_active_request(msg_id, true)
	job := &DispatchJob{
		msg:     Message{
			id:      msg_id
			command: command
		}
		is_bin:  true
		bin_req: BinaryRequest{
			id:        msg_id
			headers:   headers
			args_json: args_json
			data:      data
		}
		bin_cb:  cb
	}
	select {
		q.jobs <- job {
			q.mu.unlock()
			return
		}
		else {
			q.mu.unlock()
			q.router.mark_active_request(msg_id, false)
			return error('ipc: dispatch queue is full')
		}
	}
}

// submit_binary_with_data enqueues a raw binary command execution and delivers
// the outcome through a non-capturing `RawBinaryUserCallback` paired with `user_data`.
pub fn (mut q DispatchQueue) submit_binary_with_data(command string, msg_id string, data []u8, headers map[string]string, args_json string, user_data voidptr, cb RawBinaryUserCallback) ! {
	q.mu.lock()
	if q.closed {
		q.mu.unlock()
		return error('ipc: dispatch queue is closed')
	}
	q.router.mark_active_request(msg_id, true)
	job := &DispatchJob{
		msg:           Message{
			id:      msg_id
			command: command
		}
		is_bin:        true
		bin_req:       BinaryRequest{
			id:        msg_id
			headers:   headers
			args_json: args_json
			data:      data
		}
		bin_user_data: user_data
		bin_user_cb:   cb
	}
	select {
		q.jobs <- job {
			q.mu.unlock()
			return
		}
		else {
			q.mu.unlock()
			q.router.mark_active_request(msg_id, false)
			return error('ipc: dispatch queue is full')
		}
	}
}

// close stops accepting new jobs, signals workers to exit, and waits
// for other workers to finish (reaping asynchronously when invoked while
// a worker task is in-flight so re-entrant `window.close` calls from a
// `DispatchQueue` worker or `dispatch_with_timeout` child thread cannot deadlock).
pub fn (mut q DispatchQueue) close() {
	q.mu.lock()
	if q.closed {
		q.mu.unlock()
		return
	}
	q.closed = true
	in_flight := q.in_flight
	caller_tid := sync.thread_id()
	mut is_worker := false
	for wtid in q.worker_tids {
		if wtid != 0 && wtid == caller_tid {
			is_worker = true
			break
		}
	}
	workers := q.workers.clone()
	mut jobs_ch := q.jobs
	q.mu.unlock()
	jobs_ch.close()
	if is_worker || in_flight > 0 {
		spawn fn (threads []thread) {
			for w in threads {
				w.wait()
			}
		}(workers)
		return
	}
	for w in workers {
		w.wait()
	}
}

// track records `msg` as a pending request under its id.
// It returns an error for an empty id or an id that is already pending,
// so two live requests can never share a correlation id.
pub fn (mut r Router) track(msg Message) ! {
	return r.track_with_timeout(msg, 0)
}

// track_with_timeout records `msg` as a pending request under its id
// with an optional timeout in milliseconds (`<= 0` means no timeout).
pub fn (mut r Router) track_with_timeout(msg Message, timeout_ms i64) ! {
	now_ms := if timeout_ms > 0 { time.utc().unix_milli() } else { i64(0) }
	r.track_with_timeout_at(msg, timeout_ms, now_ms)!
}

// track_with_timeout_at records `msg` as pending at explicit `now_ms`.
pub fn (mut r Router) track_with_timeout_at(msg Message, timeout_ms i64, now_ms i64) ! {
	if msg.id == '' {
		return error('ipc: empty request id')
	}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	if msg.id in st.pending {
		return error('ipc: duplicate request id "${msg.id}"')
	}
	st.pending[msg.id] = msg
	// Keep the expiry scan proportional to the number of timed requests.
	if timeout_ms > 0 {
		st.pending_meta[msg.id] = PendingMeta{
			created_at_ms: now_ms
			timeout_ms:    timeout_ms
		}
	}
}

// evict_pending removes `id` from the pending set if present.
fn (r Router) evict_pending(id string) {
	if id == '' {
		return
	}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.pending.delete(id)
	st.pending_meta.delete(id)
}

// Called under the router write lock. Empty slots mark cleared IDs, so
// cancelling a reused ID gives it a fresh position in FIFO order.
fn (mut st RouterState) remember_cancellation(id string) {
	if id in st.cancelled {
		return
	}
	if st.cancelled.len == max_cancelled_tombstones {
		for st.cancelled_order[st.cancelled_head] == '' {
			st.cancelled_head++
		}
		st.cancelled.delete(st.cancelled_order[st.cancelled_head])
		st.cancelled_order[st.cancelled_head] = ''
		st.cancelled_head++
	}
	// Compact in batches instead of shifting every entry on each eviction.
	// At most half the slots are live here, even after repeated clears.
	if st.cancelled_order.len == 2 * max_cancelled_tombstones {
		mut next := 0
		for i in st.cancelled_head .. st.cancelled_order.len {
			key := st.cancelled_order[i]
			if key != '' {
				st.cancelled_order[i] = ''
				st.cancelled_order[next] = key
				st.cancelled[key] = next
				next++
			}
		}
		st.cancelled_order.trim(next)
		st.cancelled_head = 0
	}
	st.cancelled[id] = st.cancelled_order.len
	st.cancelled_order << id
}

fn (r Router) mark_active_request(id string, active bool) {
	if id == '' {
		return
	}
	mut st := r.ensure_state()
	st.mu.lock()
	if active {
		st.active_requests[id] = true
	} else {
		st.active_requests.delete(id)
	}
	st.mu.unlock()
}

// begin_stream assigns a unique monotonic internal run instance token for
// streaming channel `channel_id` (`IPC-8`), superseding any prior run on the same ID.
pub fn (mut r Router) begin_stream(channel_id string) !u64 {
	if channel_id.trim_space() == '' {
		return error('ipc: stream channel_id must not be empty')
	}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.stream_seq++
	if st.stream_seq == 0 {
		st.stream_seq = 1
	}
	tok := st.stream_seq
	st.active_streams[channel_id] = tok
	return tok
}

// begin_stream_with_token binds an explicit run instance token for `channel_id` (`IPC-8`).
pub fn (mut r Router) begin_stream_with_token(channel_id string, token u64) !u64 {
	if channel_id.trim_space() == '' || token == 0 {
		return error('ipc: stream channel_id and token must be non-empty')
	}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.active_streams[channel_id] = token
	return token
}

// finish_stream atomically claims the single terminal frame (`end`, `error`, or
// `cancelled`) for `(channel_id, run_token)`. Returns true once when `run_token`
// is still the active run for `channel_id`, and false on duplicate/stale completions.
pub fn (mut r Router) finish_stream(channel_id string, run_token u64, _kind StreamTerminalKind) bool {
	if channel_id == '' || run_token == 0 {
		return false
	}
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	cur := st.active_streams[channel_id] or { return false }
	if cur != run_token {
		return false
	}
	st.active_streams.delete(channel_id)
	return true
}

// is_stream_active reports whether `run_token` (or any token when `run_token == 0`)
// is currently active for `channel_id`.
pub fn (r Router) is_stream_active(channel_id string, run_token u64) bool {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	cur := st.active_streams[channel_id] or { return false }
	return if run_token == 0 { true } else { cur == run_token }
}

// on_cancel registers a hook invoked when `Router.cancel(id)` is called (`IPC-8`).
pub fn (mut r Router) on_cancel(cb CancelHook) {
	if cb == unsafe { nil } {
		return
	}
	mut st := r.ensure_state()
	st.mu.lock()
	st.cancel_hooks << cb
	st.mu.unlock()
}

// cancel marks request `id` as cancelled, evicts it from `pending`, and
// cancels any streaming channel or active request/stream registered with `id`.
// Returns true whenever a pending request, active dispatch, or active stream was cancelled.
pub fn (mut r Router) cancel(id string) bool {
	if id == '' {
		return false
	}
	mut st := r.ensure_state()
	st.mu.lock()
	was_pending := id in st.pending
	was_active_req := id in st.active_requests
	was_stream := id in st.active_streams
	st.pending.delete(id)
	st.pending_meta.delete(id)
	st.active_requests.delete(id)
	st.active_streams.delete(id)
	st.remember_cancellation(id)
	mut ch_found := false
	mut ch := &Channel(unsafe { nil })
	if existing := st.channels[id] {
		ch = existing
		ch_found = true
		st.channels.delete(id)
	}
	hooks := st.cancel_hooks.clone()
	st.mu.unlock()
	if ch_found {
		ch.cancel()
	}
	mut hook_cancelled := false
	for h in hooks {
		if h != unsafe { nil } && h(id) {
			hook_cancelled = true
		}
	}
	return was_pending || was_active_req || was_stream || ch_found || hook_cancelled
}

// is_cancelled reports whether `id` has been marked cancelled.
pub fn (r Router) is_cancelled(id string) bool {
	if id == '' {
		return false
	}
	mut st := r.ensure_state()
	st.mu.lock()
	res := st.cancelled.len > 0 && id in st.cancelled
	st.mu.unlock()
	return res
}

// clear_cancelled removes a stale cancellation tombstone for `id`.
pub fn (mut r Router) clear_cancelled(id string) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	index := st.cancelled[id] or { return }
	st.cancelled_order[index] = ''
	if index == st.cancelled_order.len - 1 {
		st.cancelled_order.trim(index)
	}
	st.cancelled.delete(id)
	if st.cancelled.len == 0 {
		st.cancelled_head = 0
		st.cancelled_order.clear()
	}
}

// sweep_expired evicts all pending requests whose timeout has elapsed
// at the current wall-clock time and returns the evicted request ids.
pub fn (mut r Router) sweep_expired() []string {
	return r.evict_expired(time.utc().unix_milli())
}

// evict_expired evicts all pending requests whose `timeout_ms > 0`
// has elapsed at `now_ms`, returning the sorted list of evicted ids.
pub fn (mut r Router) evict_expired(now_ms i64) []string {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	mut evicted := []string{}
	for id, meta in st.pending_meta {
		if now_ms - meta.created_at_ms >= meta.timeout_ms {
			evicted << id
		}
	}
	for id in evicted {
		st.pending.delete(id)
		st.pending_meta.delete(id)
	}
	evicted.sort()
	return evicted
}

// pending_count returns the number of currently tracked pending requests.
pub fn (r Router) pending_count() int {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.pending.len
}

// is_pending reports whether a request with `id` is still pending.
pub fn (r Router) is_pending(id string) bool {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	return id in st.pending
}

// pending returns the pending request recorded under `id`, or an error
// when no request with that id is pending.
pub fn (r Router) pending(id string) !Message {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	return st.pending[id] or { return error('ipc: unknown request id "${id}"') }
}

// complete correlates `response` with its pending request by id.
// It removes the request from the pending set and returns it. It returns
// an error when no pending request has the response id, so a response
// can never be matched to a request that was not sent.
pub fn (mut r Router) complete(response Message) !Message {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	request := st.pending[response.id] or {
		return error('ipc: unknown request id "${response.id}"')
	}
	st.pending.delete(response.id)
	if st.pending_meta.len > 0 {
		st.pending_meta.delete(response.id)
	}
	return request
}

// send tracks `msg` as pending and then dispatches it.
// The request stays pending until `complete` is called with a response
// carrying the same id. A dispatch error is returned to the caller.
pub fn (mut r Router) send(msg Message) !string {
	r.track(msg)!
	return r.dispatch(msg)
}

// send_with_timeout tracks `msg` with `timeout_ms` and dispatches it
// with the same timeout, evicting the pending entry if dispatch fails,
// times out, or is cancelled.
pub fn (mut r Router) send_with_timeout(msg Message, timeout_ms i64) !string {
	r.track_with_timeout(msg, timeout_ms)!
	res := r.dispatch_with_timeout(msg, timeout_ms) or {
		r.evict_pending(msg.id)
		return err
	}
	return res
}
