// Pure bridge dispatch for vulpi.webview.
//
// This file holds every bridge decision that does not need a display
// or a native WebKitGTK handle: parsing the JSON wire message posted
// by `bridge_script_source`, gating it through
// `vulpi.capabilities.PermissionSet.check`, dispatching it through
// `vulpi.ipc.Router`, and preparing the result for either a native
// reply or a JavaScript callback.
module webview

import encoding.utf8
import json2
import vulpi.capabilities
import vulpi.ipc

// BridgeContext is the heap state shared with the native script
// message callback of a platform backend.
//
// It is pinned in `WindowManager` (`retain_bridge_context`) for the life
// of the view so V's GC never collects it while native callbacks hold
// its pointer. `enabled` is false until `attach_bridge` supplies a
// router, so messages posted before that are dropped without dispatch.
// Per-message sender origin is extracted from the native webview/frame
// and verified against `origin` and `allow_subframe_origins`.
@[heap]
struct BridgeContext {
mut:
	// view is the native view (or backend handle) that responses are evaluated on.
	view voidptr
	// router dispatches gated messages; nil until attached.
	router &ipc.Router
	// perms gates every command before dispatch.
	perms capabilities.PermissionSet
	// window is the window name passed to the capability check.
	window string
	// origin is the origin passed to the capability check.
	origin string
	// enabled records whether a router has been attached.
	enabled bool
	// native_closed records destruction of the borrowed GTK window.
	native_closed bool
	// view_id identifies the window in `WindowManager` and `ProtocolRegistry`.
	view_id u64
	// max_payload_bytes caps incoming bridge message JSON byte length.
	max_payload_bytes int = ipc.default_max_message_bytes
	// allow_subframe_origins lists explicit iframe origins permitted to call IPC.
	allow_subframe_origins []string
	// dispatch_queue runs slow IPC commands on background workers when non-nil.
	dispatch_queue &ipc.DispatchQueue = unsafe { nil }
	// eval_script_fn marshals response scripts back to the native view on the main thread.
	eval_script_fn fn (voidptr, string) = unsafe { nil }
	// frame_token holds the per-view secret token used on Linux WebKitGTK 4.1
	// to verify per-frame bridge origin against child-frame spoofing.
	frame_token string
	// file_drop_cb receives main-webview native drag-and-drop transitions when set.
	file_drop_cb FileDropCallback = unsafe { nil }
}

// Match only the compact JSON.stringify layout emitted by invoke. Bound the
// extra scan when an escaped or differently formatted message needs json2.
fn plain_bridge_message(raw string) ?ipc.Message {
	id_prefix := '{"id":"'
	command_prefix := '","command":"'
	payload_prefix := '","payload":"'
	if raw.len > 256 || raw.contains_u8(`\\`) || !raw.starts_with(id_prefix) {
		return none
	}
	id_end := plain_field_end(raw, id_prefix.len, command_prefix)?
	command_start := id_end + command_prefix.len
	command_end := plain_field_end(raw, command_start, payload_prefix)?
	payload_start := command_end + payload_prefix.len
	payload_end := plain_field_end(raw, payload_start, '"}')?
	if payload_end + 2 != raw.len {
		return none
	}
	// The native input can be released as soon as the callback returns.
	return ipc.Message{
		id:      raw.substr(id_prefix.len, id_end)
		command: raw.substr(command_start, command_end)
		payload: raw.substr(payload_start, payload_end)
	}
}

fn plain_field_end(raw string, start int, delimiter string) ?int {
	mut non_ascii := false
	for i in start .. raw.len {
		c := raw[i]
		if c == `"` {
			if !raw.substr_unsafe(i, raw.len).starts_with(delimiter) {
				return none
			}
			if non_ascii && !utf8.validate_str(raw.substr_unsafe(start, i)) {
				return none
			}
			return i
		}
		if c >= 0x80 {
			non_ascii = true
		} else if c < 0x20 {
			return none
		}
	}
	return none
}

// parse_bridge_message parses one raw bridge message, enforcing the
// default 1 MiB envelope limit (`ipc.default_max_message_bytes`) before
// decoding JSON.
pub fn parse_bridge_message(raw string) !ipc.Message {
	return parse_bridge_message_with_limit(raw, ipc.default_max_message_bytes)
}

// parse_bridge_message_with_limit parses one raw bridge message after
// verifying `raw.len <= max_bytes` (`<= 0` uses `ipc.default_max_message_bytes`).
// It returns an error for oversized input, empty input, malformed JSON,
// an empty `id`, or an empty `command`.
pub fn parse_bridge_message_with_limit(raw string, max_bytes int) !ipc.Message {
	limit := if max_bytes > 0 { max_bytes } else { ipc.default_max_message_bytes }
	if raw.len > limit {
		return error('webview: bridge message of ${raw.len} bytes exceeds max_payload_bytes ${limit}')
	}
	if msg := plain_bridge_message(raw) {
		return validate_bridge_message(msg)
	}
	if raw.trim_space() == '' {
		return error('webview: bridge message is empty')
	}
	msg := json2.decode_standard[ipc.Message](raw) or {
		return error('webview: bridge message is not valid JSON: ${err.msg()}')
	}
	return validate_bridge_message(msg)
}

fn validate_bridge_message(msg ipc.Message) !ipc.Message {
	if msg.id == '' {
		return error('webview: bridge message has an empty id')
	}
	if msg.command == '' {
		return error('webview: bridge message has an empty command')
	}
	return msg
}

// BridgeOutcome is the result of handling one bridge message.
//
// When `ok` is true, `result` holds the handler result. Otherwise
// `error_msg` says why the message was rejected: oversized payload,
// malformed JSON, origin mismatch, failed capability check, unknown
// command, or handler error. `id` is empty only when the message could
// not be parsed at all.
pub struct BridgeOutcome {
pub:
	// id correlates the outcome with its request.
	id string
	// ok reports whether dispatch succeeded.
	ok bool
	// result is the handler result when `ok` is true.
	result string
	// error_msg describes the rejection when `ok` is false.
	error_msg string
}

// handle_bridge_message parses, gates, and dispatches one raw bridge
// message from `window` at `origin`.
//
// The capability check runs before dispatch: when
// `perms.check(msg.command, window, origin)` is false the message is
// rejected and `router` is never called, so the bridge grants no
// capability by itself.
pub fn handle_bridge_message(raw string, router ipc.Router, perms capabilities.PermissionSet, window string, origin string) BridgeOutcome {
	return handle_bridge_message_with_limits(raw, router, perms, window, origin,
		ipc.default_max_message_bytes)
}

// handle_bridge_message_with_limits enforces `max_payload_bytes` before
// JSON decoding, verifies capability grants, handles `ipc.cancel`, and
// dispatches through `router`.
pub fn handle_bridge_message_with_limits(raw string, router ipc.Router, perms capabilities.PermissionSet, window string, origin string, max_payload_bytes int) BridgeOutcome {
	msg := parse_bridge_message_with_limit(raw, max_payload_bytes) or {
		return BridgeOutcome{
			error_msg: err.msg()
		}
	}
	if msg.command == ipc.command_ipc_cancel {
		mut rt := router
		cancelled := rt.cancel(msg.payload)
		return BridgeOutcome{
			id:     msg.id
			ok:     true
			result: if cancelled { 'true' } else { 'false' }
		}
	}
	if !perms.check(msg.command, window, origin) {
		return BridgeOutcome{
			id:        msg.id
			error_msg: 'webview: capability denied for command "${msg.command}"'
		}
	}
	result := router.dispatch(msg) or {
		return BridgeOutcome{
			id:        msg.id
			error_msg: err.msg()
		}
	}
	return BridgeOutcome{
		id:     msg.id
		ok:     true
		result: result
	}
}

// handle_bridge_context_message verifies payload size and per-message
// `sender_origin` against `ctx` before parsing, capability checking,
// and dispatching synchronously or via `ctx.dispatch_queue` (marshaling
// async results back to the main thread via `dispatch_main`).
pub fn handle_bridge_context_message(ctx &BridgeContext, raw string, sender_origin string) string {
	return bridge_response_script(dispatch_bridge_message(ctx, raw, sender_origin))
}

// An empty id means the message was dropped or queued for later completion.
fn dispatch_bridge_message(ctx &BridgeContext, raw string, sender_origin string) BridgeOutcome {
	if ctx == unsafe { nil } || !ctx.enabled || ctx.view == unsafe { nil }
		|| ctx.router == unsafe { nil } {
		return BridgeOutcome{}
	}
	limit := if ctx.max_payload_bytes > 0 {
		ctx.max_payload_bytes
	} else {
		ipc.default_max_message_bytes
	}
	if raw.len > limit {
		return BridgeOutcome{}
	}
	msg := parse_bridge_message_with_limit(raw, limit) or { return BridgeOutcome{} }
	if !is_bridge_origin_allowed(sender_origin, ctx.origin, ctx.allow_subframe_origins) {
		return BridgeOutcome{
			id:        msg.id
			error_msg: 'webview: origin "${sender_origin}" denied for bridge message'
		}
	}
	if msg.command == ipc.command_ipc_cancel {
		mut rt := unsafe { ctx.router }
		cancelled := rt.cancel(msg.payload)
		return BridgeOutcome{
			id:     msg.id
			ok:     true
			result: if cancelled { 'true' } else { 'false' }
		}
	}
	effective_origin := if sender_origin != '' { sender_origin } else { ctx.origin }
	if !ctx.perms.check(msg.command, ctx.window, effective_origin) {
		return BridgeOutcome{
			id:        msg.id
			error_msg: 'webview: capability denied for command "${msg.command}"'
		}
	}
	if ctx.dispatch_queue != unsafe { nil } && ctx.eval_script_fn != unsafe { nil } {
		mut q := unsafe { ctx.dispatch_queue }
		view_ptr := ctx.view
		view_id := ctx.view_id
		eval_fn := ctx.eval_script_fn
		router_ptr := ctx.router
		q.submit(msg, 0, fn [view_ptr, view_id, eval_fn, router_ptr] (id string, result string, err_msg string) {
			if router_ptr != unsafe { nil } {
				mut rt := unsafe { router_ptr }
				rt.clear_cancelled(id)
			}
			script := if err_msg == '' {
				bridge_resolve_script(id, result)
			} else {
				bridge_reject_script(id, err_msg)
			}
			dispatch_main(fn [view_ptr, view_id, eval_fn, script] () {
				if view_id != 0 {
					mut mgr := unsafe { g_window_manager }
					mgr.mu.lock()
					still_open := view_id in mgr.open_windows
					mgr.mu.unlock()
					if !still_open {
						return
					}
				}
				eval_fn(view_ptr, script)
			}) or {}
		}) or {
			return BridgeOutcome{
				id:        msg.id
				error_msg: err.msg()
			}
		}
		return BridgeOutcome{}
	}
	result := ctx.router.dispatch(msg) or {
		return BridgeOutcome{
			id:        msg.id
			error_msg: err.msg()
		}
	}
	return BridgeOutcome{
		id:     msg.id
		ok:     true
		result: result
	}
}

// escape_js_json_literal escapes `</`, U+2028, and U+2029 in a JSON-encoded
// string or structured JSON literal so it can never break out of inline `<script>`
// tags or JS string literals during script evaluation.
fn escape_js_json_literal(encoded string) string {
	// string.replace clones even on a miss. Reuse ordinary JSON literals.
	if !encoded.contains('</') && !encoded.contains('\u2028') && !encoded.contains('\u2029') {
		return encoded
	}
	return encoded.replace('</', '<\\/').replace('\u2028', '\\u2028').replace('\u2029', '\\u2029')
}

// Short IDs and replies often need only the surrounding JSON quotes.
// Bound the scan so large strings go straight to the JSON encoder.
fn js_string_literal(value string) string {
	if value.len <= 32 {
		for b in value {
			if b < 0x20 || b > 0x7e || b in [`"`, `\\`, `<`] {
				return escape_js_json_literal(json2.encode(value))
			}
		}
		return '"${value}"'
	}
	return escape_js_json_literal(json2.encode(value))
}

// serialize_emit_payload_js formats `payload` for `window.__vulpi__.emit(event, payload)`.
// When `payload` is valid structured JSON (`{...}`, `[...]`, JSON string, number,
// boolean, or `null`) with no trailing code, it is emitted as a validated JS
// JSON literal so JS listeners receive objects directly (avoiding double-encoded
// JSON strings). Plain non-JSON strings fall back to JSON-quoted string literals.
fn serialize_emit_payload_js(payload string) string {
	trimmed := payload.trim_space()
	if trimmed == '' {
		return js_string_literal(payload)
	}
	parsed := json2.decode_standard[json2.Any](trimmed) or {
		return js_string_literal(payload)
	}
	return escape_js_json_literal(parsed.json_str())
}

// bridge_emit_script builds the JavaScript that delivers a native-to-JS
// event through `window.__vulpi__.emit(event, payload)`, delivering
// structured JSON payloads (`ChannelFrame`, `window:moved`, etc.) as JS objects
// rather than double-encoded JSON strings.
pub fn bridge_emit_script(event string, payload string) string {
	safe_event := js_string_literal(event)
	return 'window.__vulpi__ && window.__vulpi__.emit(${safe_event}, ${serialize_emit_payload_js(payload)});'
}

// bridge_resolve_script builds the JavaScript that resolves the
// pending `invoke` promise for `id` with `result`.
//
// Both values are JSON-encoded and escaped for inline JS safety, so quotes,
// backslashes, `</script>`, and U+2028/U+2029 line terminators can never break out.
pub fn bridge_resolve_script(id string, result string) string {
	safe_id := js_string_literal(id)
	safe_result := js_string_literal(result)
	return 'window.__vulpi__ && window.__vulpi__._resolve(${safe_id}, ${safe_result});'
}

// bridge_reject_script builds the JavaScript that rejects the pending
// `invoke` promise for `id` with `error_msg`.
//
// Both values are JSON-encoded and escaped for the same reason as in
// `bridge_resolve_script`.
pub fn bridge_reject_script(id string, error_msg string) string {
	safe_id := js_string_literal(id)
	safe_err := js_string_literal(error_msg)
	return 'window.__vulpi__ && window.__vulpi__._reject(${safe_id}, ${safe_err});'
}

// bridge_response_script builds the JavaScript response for `outcome`.
//
// It returns an empty string when `outcome.id` is empty, because an
// unparseable message has no pending promise to settle.
pub fn bridge_response_script(outcome BridgeOutcome) string {
	if outcome.id == '' {
		return ''
	}
	if outcome.ok {
		return bridge_resolve_script(outcome.id, outcome.result)
	}
	return bridge_reject_script(outcome.id, outcome.error_msg)
}
