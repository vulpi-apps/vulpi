// Module vulpi.ipc provides typed IPC between the web interface and
// native V code for Vulpi. Messages are routed by command name and
// correlated by id; unknown commands fail closed with an error.
//
// `Router` is safe for concurrent use across threads via an internal
// `sync.RwMutex`, supports bounded-timeout and async worker dispatch,
// tracks request cancellation (`ipc.cancel`) with pending eviction,
// and coordinates streaming `Channel`s, binary payloads, and canonical
// `CommandSpec` schemas.
module ipc

import json2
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
pub struct Message {
pub:
	// id correlates a response with its request.
	id string
	// command names the registered handler to invoke.
	command string
	// payload is the string payload carried by the message.
	payload string
}

// Handler handles one IPC message and returns its string result.
// Returning an error propagates the failure to the dispatcher.
pub type Handler = fn (msg Message) !string

// AsyncCallback receives the outcome of an asynchronous dispatch.
// When `err_msg` is empty, `result` holds the handler return value.
pub type AsyncCallback = fn (id string, result string, err_msg string)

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

// DispatchJob is a single queued item for `DispatchQueue`.
struct DispatchJob {
	msg        Message
	timeout_ms i64
	cb         AsyncCallback = unsafe { nil }
	stop       bool
}

// RouterState holds the heap-allocated, mutex-protected state shared
// across value copies of a `Router`.
@[heap]
struct RouterState {
mut:
	mu              &sync.RwMutex = sync.new_rwmutex()
	handlers        map[string]Handler
	pending         map[string]Message
	pending_meta    map[string]PendingMeta
	cancelled       map[string]int
	cancelled_order []string
	cancelled_head  int
	channels        map[string]&Channel
	schemas         map[string]CommandSpec
}

// new_router_state allocates a fresh RouterState with an initialized RwMutex.
fn new_router_state() &RouterState {
	return &RouterState{
		mu: sync.new_rwmutex()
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
	jobs        chan DispatchJob
	workers     []thread
	worker_tids []u64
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
	return json2.encode(msg)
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
	msg := json2.decode[Message](raw) or {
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
}

// unregister removes the handler for `command`, if one is registered.
// Later dispatches for that command fail as unknown.
pub fn (mut r Router) unregister(command string) {
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	st.handlers.delete(command)
}

// has_handler reports whether a handler is registered for `command`.
pub fn (r Router) has_handler(command string) bool {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	return command in st.handlers
}

// lookup_handler returns the handler for `command` and checks whether
// `id` has been cancelled, releasing the lock before invocation.
fn (r Router) lookup_handler(id string, command string) !Handler {
	if command == '' {
		return error('ipc: empty command')
	}
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	if id != '' && id in st.cancelled {
		return error('ipc: request "${id}" was cancelled')
	}
	handler := st.handlers[command] or {
		return error('ipc: unknown command "${command}"')
	}
	return handler
}

// dispatch invokes the handler registered for `msg.command` and returns
// its result. It returns an error for an empty command, a cancelled
// request id, or an unknown command, and it propagates any error
// returned by the handler.
pub fn (r Router) dispatch(msg Message) !string {
	handler := r.lookup_handler(msg.id, msg.command)!
	return handler(msg)
}

// dispatch_with_timeout invokes the handler for `msg.command` with a
// timeout in milliseconds (`timeout_ms <= 0` runs synchronously without a
// timer). On timeout or cancellation, any pending entry for `msg.id` is
// evicted so `pending` cannot leak.
pub fn (r Router) dispatch_with_timeout(msg Message, timeout_ms i64) !string {
	handler := r.lookup_handler(msg.id, msg.command)!
	if timeout_ms <= 0 {
		res := handler(msg)!
		if msg.id != '' && r.is_cancelled(msg.id) {
			return error('ipc: request "${msg.id}" was cancelled')
		}
		return res
	}
	ch := chan DispatchResult{cap: 1}
	spawn fn (h Handler, m Message, out chan DispatchResult) {
		res := h(m) or {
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
	}(handler, msg, ch)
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

// dispatch_async runs `dispatch_with_timeout` on a background thread and
// delivers the result or error string to `cb`.
pub fn (r Router) dispatch_async(msg Message, timeout_ms i64, cb AsyncCallback) {
	router_copy := r
	spawn fn (rt Router, m Message, t_ms i64, callback AsyncCallback) {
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
		jobs:        chan DispatchJob{cap: queue_cap}
		worker_tids: []u64{len: workers, init: 0}
	}
	for i in 0 .. workers {
		q.workers << spawn dispatch_worker(mut q, i)
	}
	return q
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
		job := <-jobs or { return }
		if job.stop {
			return
		}
		q.mu.lock()
		q.in_flight++
		q.mu.unlock()
		res := router.dispatch_with_timeout(job.msg, job.timeout_ms) or {
			if job.cb != unsafe { nil } {
				job.cb(job.msg.id, '', err.msg())
			}
			q.mu.lock()
			if q.in_flight > 0 {
				q.in_flight--
			}
			q.mu.unlock()
			continue
		}
		if job.cb != unsafe { nil } {
			job.cb(job.msg.id, res, '')
		}
		q.mu.lock()
		if q.in_flight > 0 {
			q.in_flight--
		}
		q.mu.unlock()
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
	job := DispatchJob{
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

// cancel marks request `id` as cancelled, evicts it from `pending`, and
// cancels any streaming channel registered with the same `id`. It
// returns true if a pending request or active channel was cancelled.
pub fn (mut r Router) cancel(id string) bool {
	if id == '' {
		return false
	}
	mut st := r.ensure_state()
	st.mu.lock()
	was_pending := id in st.pending
	st.pending.delete(id)
	st.pending_meta.delete(id)
	st.remember_cancellation(id)
	mut ch_found := false
	mut ch := &Channel(unsafe { nil })
	if existing := st.channels[id] {
		ch = existing
		ch_found = true
		st.channels.delete(id)
	}
	st.mu.unlock()
	if ch_found {
		ch.cancel()
	}
	return was_pending || ch_found
}

// is_cancelled reports whether `id` has been marked cancelled.
pub fn (r Router) is_cancelled(id string) bool {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	return id in st.cancelled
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
	st.mu.rlock()
	defer { st.mu.runlock() }
	return st.pending.len
}

// is_pending reports whether a request with `id` is still pending.
pub fn (r Router) is_pending(id string) bool {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	return id in st.pending
}

// pending returns the pending request recorded under `id`, or an error
// when no request with that id is pending.
pub fn (r Router) pending(id string) !Message {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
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
	st.pending_meta.delete(response.id)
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
