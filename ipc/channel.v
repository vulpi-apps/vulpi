// Streaming channel protocol for vulpi.ipc with credit-based
// backpressure windowing, cancellation, and deterministic event naming
// (`channel:<id>:data`, `channel:<id>:end`, `channel:<id>:error`,
// `channel:<id>:ack`).
module ipc

import json2
import sync
import time

// default_channel_window is the default number of unacknowledged data
// frames a producer may emit before backpressure blocks or fails.
pub const default_channel_window = 64

// default_backpressure_wait_ms is the default maximum wait duration in
// milliseconds when `BackpressurePolicy.wait` blocks for consumer credits.
pub const default_backpressure_wait_ms = i64(5000)

// BackpressurePolicy selects how a producer reacts when a streaming channel's
// credit window is exhausted.
pub enum BackpressurePolicy {
	// fail returns an error immediately when no credits remain.
	fail
	// drop silently drops the data frame when no credits remain.
	drop
	// wait blocks until a consumer `ack_credits` replenishes the window or timeout elapses.
	wait
}

// ChannelEventKind identifies a streaming channel lifecycle event.
pub enum ChannelEventKind {
	// data carries one streamed payload chunk.
	data
	// end signals clean completion of the stream.
	end
	// error signals stream failure with an error message.
	error
	// ack replenishes consumer backpressure credits.
	ack
}

// ChannelFrame is a single serialized frame emitted on a stream.
pub struct ChannelFrame {
pub:
	// channel_id identifies the stream.
	channel_id string
	// event is the canonical event name (`channel:<id>:<kind>`).
	event string
	// kind is the frame event kind.
	kind ChannelEventKind
	// seq is the monotonically increasing 1-based frame sequence number.
	seq u64
	// payload carries chunk data, error message, or empty on end/ack.
	payload string
	// credits carries acknowledged credit count for `ack` frames.
	credits int
}

// Channel is a thread-safe streaming IPC channel with credit-based
// backpressure windowing and cancellation support.
@[heap]
pub struct Channel {
pub:
	// id is the unique channel identifier.
	id string
	// window_size is the maximum credit window allowed for this channel.
	window_size int
mut:
	mu            &sync.RwMutex = sync.new_rwmutex()
	credit_signal chan bool     = chan bool{cap: 1}
	owner_window  string
	credits       int
	seq           u64
	dropped       u64
	closed        bool
	cancelled     bool
	frames        []ChannelFrame
	// Lazily initialized under mu. All frames of a kind share the same name.
	data_event string
	ack_event  string
}

// channel_event_name returns the canonical streaming event name for
// `id` and `kind`: `channel:<id>:data`, `channel:<id>:end`,
// `channel:<id>:error`, or `channel:<id>:ack`.
pub fn channel_event_name(id string, kind ChannelEventKind) string {
	suffix := match kind {
		.data { 'data' }
		.end { 'end' }
		.error { 'error' }
		.ack { 'ack' }
	}
	return 'channel:${id}:${suffix}'
}

// encode_channel_frame serializes `frame` to JSON.
pub fn encode_channel_frame(frame ChannelFrame) string {
	return json2.encode(frame)
}

// decode_channel_frame parses a JSON-encoded `ChannelFrame`, enforcing
// `max_bytes` before decoding and validating required fields.
pub fn decode_channel_frame(raw string, max_bytes int) !ChannelFrame {
	limit := if max_bytes > 0 { max_bytes } else { default_max_message_bytes }
	if raw.len > limit {
		return error('ipc: channel frame of ${raw.len} bytes exceeds max_bytes ${limit}')
	}
	if raw.trim_space() == '' {
		return error('ipc: channel frame is empty')
	}
	frame := json2.decode[ChannelFrame](raw) or {
		return error('ipc: invalid channel frame JSON: ${err.msg()}')
	}
	if frame.channel_id.trim_space() == '' {
		return error('ipc: channel frame missing channel_id')
	}
	if frame.event.trim_space() == '' {
		return error('ipc: channel frame missing event')
	}
	return frame
}

// new_channel creates a streaming Channel with initial credit window
// `window_size` (`<= 0` defaults to `default_channel_window`).
pub fn new_channel(id string, window_size int) !&Channel {
	return new_channel_for_window(id, window_size, '')
}

// new_channel_for_window creates a streaming Channel owned by `owner_window`
// (empty means unscoped) with initial credit window `window_size`.
pub fn new_channel_for_window(id string, window_size int, owner_window string) !&Channel {
	if id.trim_space() == '' {
		return error('ipc: channel id must not be empty')
	}
	win := if window_size > 0 { window_size } else { default_channel_window }
	return &Channel{
		id:            id
		window_size:   win
		credits:       win
		owner_window:  owner_window.trim_space()
		mu:            sync.new_rwmutex()
		credit_signal: chan bool{cap: 1}
	}
}

fn (mut c Channel) notify_waiters() {
	select {
		c.credit_signal <- true {
		}
		else {
		}
	}
}

// owner_window returns the window label that owns this channel, or `''` if unscoped.
pub fn (c &Channel) owner_window() string {
	mut ch := unsafe { c }
	ch.mu.rlock()
	defer { ch.mu.runlock() }
	return ch.owner_window
}

// set_owner_window binds `window` as the channel owner if not already bound.
pub fn (mut c Channel) set_owner_window(window string) {
	trimmed := window.trim_space()
	if trimmed == '' {
		return
	}
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.owner_window == '' {
		c.owner_window = trimmed
	}
}

// dropped_count returns how many data frames were dropped under `.drop` backpressure.
pub fn (c &Channel) dropped_count() u64 {
	mut ch := unsafe { c }
	ch.mu.rlock()
	defer { ch.mu.runlock() }
	return ch.dropped
}

// consume_credit consumes one send credit from `c` according to `policy`
// (`timeout_ms <= 0` uses `default_backpressure_wait_ms` for `.wait`).
// Returns `true` when a credit was consumed, `false` when dropped under `.drop`,
// or an error when closed, cancelled, exhausted under `.fail`, or timed out under `.wait`.
pub fn (mut c Channel) consume_credit(policy BackpressurePolicy, timeout_ms i64) !bool {
	wait_ms := if timeout_ms > 0 { timeout_ms } else { default_backpressure_wait_ms }
	mut deadline_ms := i64(0)
	if policy == .wait {
		deadline_ms = time.now().unix_milli() + wait_ms
	}
	for {
		c.mu.lock()
		if c.cancelled {
			c.mu.unlock()
			return error('ipc: channel "${c.id}" is cancelled')
		}
		if c.closed {
			c.mu.unlock()
			return error('ipc: channel "${c.id}" is closed')
		}
		if c.credits > 0 {
			c.credits--
			c.mu.unlock()
			return true
		}
		if policy == .drop {
			c.dropped++
			c.mu.unlock()
			return false
		}
		if policy == .fail {
			c.mu.unlock()
			return error('ipc: channel "${c.id}" backpressure window exhausted')
		}
		c.mu.unlock()
		remaining := deadline_ms - time.now().unix_milli()
		if remaining <= 0 {
			return error('ipc: channel "${c.id}" backpressure wait timed out after ${wait_ms}ms')
		}
		slice := if remaining < 50 { remaining } else { i64(50) }
		select {
			_ := <-c.credit_signal {
			}
			slice * time.millisecond {
			}
		}
	}
	return false
}

// available_credits returns the remaining send credits before
// backpressure engages.
pub fn (c &Channel) available_credits() int {
	mut ch := unsafe { c }
	ch.mu.rlock()
	defer { ch.mu.runlock() }
	return ch.credits
}

// is_closed reports whether the channel has ended, errored, or been cancelled.
pub fn (c &Channel) is_closed() bool {
	mut ch := unsafe { c }
	ch.mu.rlock()
	defer { ch.mu.runlock() }
	return ch.closed
}

// is_cancelled reports whether the channel was cancelled.
pub fn (c &Channel) is_cancelled() bool {
	mut ch := unsafe { c }
	ch.mu.rlock()
	defer { ch.mu.runlock() }
	return ch.cancelled
}

// buffered_frames returns a snapshot of recorded frames in emission order.
pub fn (c &Channel) buffered_frames() []ChannelFrame {
	mut ch := unsafe { c }
	ch.mu.rlock()
	defer { ch.mu.runlock() }
	return ch.frames.clone()
}

// send_data emits one `channel:<id>:data` frame if the channel is open
// and has remaining backpressure credits. Returns an error on closed,
// cancelled, or exhausted credit window.
pub fn (mut c Channel) send_data(payload string) !ChannelFrame {
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.cancelled {
		return error('ipc: channel "${c.id}" is cancelled')
	}
	if c.closed {
		return error('ipc: channel "${c.id}" is closed')
	}
	if c.credits <= 0 {
		return error('ipc: channel "${c.id}" backpressure window exhausted')
	}
	c.credits--
	c.seq++
	if c.data_event == '' {
		c.data_event = channel_event_name(c.id, .data)
	}
	frame := ChannelFrame{
		channel_id: c.id
		event:      c.data_event
		kind:       .data
		seq:        c.seq
		payload:    payload
	}
	c.frames << frame
	return frame
}

// ack_credits replenishes `credits` in the channel backpressure window,
// capped at `window_size`.
pub fn (mut c Channel) ack_credits(credits int) !ChannelFrame {
	if credits <= 0 {
		return error('ipc: ack credits must be positive')
	}
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.cancelled {
		return error('ipc: channel "${c.id}" is cancelled')
	}
	if c.closed {
		return error('ipc: channel "${c.id}" is closed')
	}
	next_credits := c.credits + credits
	c.credits = if next_credits > c.window_size { c.window_size } else { next_credits }
	c.seq++
	if c.ack_event == '' {
		c.ack_event = channel_event_name(c.id, .ack)
	}
	frame := ChannelFrame{
		channel_id: c.id
		event:      c.ack_event
		kind:       .ack
		seq:        c.seq
		credits:    credits
	}
	c.notify_waiters()
	return frame
}

// end closes the channel cleanly and emits `channel:<id>:end`.
pub fn (mut c Channel) end() !ChannelFrame {
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.closed {
		return error('ipc: channel "${c.id}" is already closed')
	}
	c.closed = true
	c.seq++
	frame := ChannelFrame{
		channel_id: c.id
		event:      channel_event_name(c.id, .end)
		kind:       .end
		seq:        c.seq
	}
	c.frames << frame
	c.notify_waiters()
	return frame
}

// fail closes the channel with an error and emits `channel:<id>:error`.
pub fn (mut c Channel) fail(err_msg string) !ChannelFrame {
	c.mu.lock()
	defer { c.mu.unlock() }
	if c.closed {
		return error('ipc: channel "${c.id}" is already closed')
	}
	c.closed = true
	c.seq++
	frame := ChannelFrame{
		channel_id: c.id
		event:      channel_event_name(c.id, .error)
		kind:       .error
		seq:        c.seq
		payload:    err_msg
	}
	c.frames << frame
	c.notify_waiters()
	return frame
}

// cancel marks the channel cancelled and closed so producers stop.
pub fn (mut c Channel) cancel() {
	c.mu.lock()
	c.cancelled = true
	c.closed = true
	c.mu.unlock()
	c.notify_waiters()
}

// open_channel creates and registers a streaming channel under `id` on
// the router. Returns an error when `id` is empty or already open.
pub fn (mut r Router) open_channel(id string, window_size int) !&Channel {
	return r.open_channel_for_window(id, window_size, '')
}

// open_channel_for_window creates and registers a streaming channel owned by
// `owner_window` under `id` on the router.
pub fn (mut r Router) open_channel_for_window(id string, window_size int, owner_window string) !&Channel {
	ch := new_channel_for_window(id, window_size, owner_window)!
	mut st := r.ensure_state()
	st.mu.lock()
	defer { st.mu.unlock() }
	if id in st.channels {
		return error('ipc: channel "${id}" already exists')
	}
	st.channels[id] = ch
	return ch
}

// get_channel returns the active streaming channel registered under `id`.
pub fn (r Router) get_channel(id string) !&Channel {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	return st.channels[id] or { return error('ipc: unknown channel "${id}"') }
}

// ack_channel replenishes consumer backpressure credits for channel `id`.
pub fn (mut r Router) ack_channel(id string, credits int) !ChannelFrame {
	mut ch := r.get_channel(id)!
	return ch.ack_credits(credits)
}

// ack_channel_for_window verifies that `caller_window` owns channel `id`
// (when ownership is recorded) before replenishing backpressure credits.
pub fn (mut r Router) ack_channel_for_window(id string, credits int, caller_window string) !ChannelFrame {
	mut ch := r.get_channel(id)!
	owner := ch.owner_window()
	caller := caller_window.trim_space()
	if owner != '' && caller != '' && owner != caller {
		return error('ipc: channel "${id}" is owned by window "${owner}", ack from "${caller}" denied')
	}
	return ch.ack_credits(credits)
}

// close_channel ends and unregisters channel `id`.
pub fn (mut r Router) close_channel(id string) !ChannelFrame {
	mut st := r.ensure_state()
	st.mu.lock()
	mut ch := st.channels[id] or {
		st.mu.unlock()
		return error('ipc: unknown channel "${id}"')
	}
	st.channels.delete(id)
	st.mu.unlock()
	return ch.end()
}

// fail_channel fails and unregisters channel `id`.
pub fn (mut r Router) fail_channel(id string, err_msg string) !ChannelFrame {
	mut st := r.ensure_state()
	st.mu.lock()
	mut ch := st.channels[id] or {
		st.mu.unlock()
		return error('ipc: unknown channel "${id}"')
	}
	st.channels.delete(id)
	st.mu.unlock()
	return ch.fail(err_msg)
}

// cancel_channel cancels and unregisters channel `id`, waking any waiting producer.
pub fn (mut r Router) cancel_channel(id string) bool {
	mut st := r.ensure_state()
	st.mu.lock()
	mut ch := st.channels[id] or {
		st.mu.unlock()
		return false
	}
	st.channels.delete(id)
	st.mu.unlock()
	ch.cancel()
	return true
}

// channel_count returns the number of active channels on the router.
pub fn (r Router) channel_count() int {
	mut st := r.ensure_state()
	st.mu.rlock()
	defer { st.mu.runlock() }
	return st.channels.len
}
