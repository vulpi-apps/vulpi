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
import net.urllib
import strings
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
	// page_generation tracks the monotonic main-frame navigation generation.
	page_generation u64
	// bridge_main_frame_only restricts bridge registration and injection to the main frame.
	bridge_main_frame_only bool = true
	// require_frame_token requires `X-Vulpi-Frame-Token` on `vulpi://ipc-bin/__invoke/` calls.
	require_frame_token bool
	// on_page_load receives main-frame navigation phase transitions (`started`, `committed`, `finished`).
	on_page_load ?fn (window_id int, ev PageLoadEvent)
	// on_page_load_error receives main-frame load failures.
	on_page_load_error ?fn (window_id int, ev PageLoadErrorEvent)
	// on_web_process_terminated receives unexpected web process exit notices.
	on_web_process_terminated ?fn (window_id int, ev WebProcessTerminatedEvent)
	// on_close_requested is invoked before closing the window; returning true vetoes close.
	on_close_requested ?fn (window_id int) bool
	// graceful_signal_quit enables OS signal quit handling via the main loop.
	graceful_signal_quit bool = true
	// graceful_webdriver_quit enables quitting the main loop when a WebDriver session ends.
	graceful_webdriver_quit bool = true
	// runtime_window_id records the runtime window ID associated with this view.
	runtime_window_id int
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

// Parse compact bridge messages whose payload is a raw JSON value (object,
// array, boolean, null, or number) emitted by single-stringify `invoke()`,
// extracting the exact JSON payload slice without decoding/re-encoding JSON.
fn raw_payload_bridge_message(raw string) ?ipc.Message {
	id_prefix := '{"id":"'
	command_prefix := '","command":"'
	payload_key := '","payload":'
	if !raw.starts_with(id_prefix) {
		return none
	}
	id_end := plain_field_end(raw, id_prefix.len, command_prefix)?
	command_start := id_end + command_prefix.len
	command_end := plain_field_end(raw, command_start, payload_key)?
	payload_start := scan_json_ws(raw, command_end + payload_key.len)
	if payload_start >= raw.len || raw[payload_start] == `"` {
		return none
	}
	payload_end := scan_json_value(raw, payload_start, 0)
	if payload_end < 0 {
		return none
	}
	close_pos := scan_json_ws(raw, payload_end)
	if close_pos >= raw.len || raw[close_pos] != `}` {
		return none
	}
	if scan_json_ws(raw, close_pos + 1) != raw.len {
		return none
	}
	return ipc.Message{
		id:      raw.substr(id_prefix.len, id_end)
		command: raw.substr(command_start, command_end)
		payload: raw.substr(payload_start, payload_end)
	}
}

// decode_bridge_message_any handles fallback decoding when `payload` is a raw
// JSON value (object/array/bool/number/null) rather than a quoted string.
fn decode_bridge_message_fallback(raw string) !ipc.Message {
	if msg := json2.decode_standard[ipc.Message](raw) {
		return validate_bridge_message(msg)
	}
	any_val := json2.decode_standard[json2.Any](raw) or {
		return error('webview: bridge message is not valid JSON: ${err.msg()}')
	}
	if any_val !is map[string]json2.Any {
		return error('webview: bridge message is not a JSON object')
	}
	obj := any_val.as_map()
	id_val := obj['id'] or { return error('webview: bridge message has an empty id') }
	cmd_val := obj['command'] or { return error('webview: bridge message has an empty command') }
	id := if id_val is string { id_val } else { '' }
	cmd := if cmd_val is string { cmd_val } else { '' }
	payload := if p := obj['payload'] {
		if p is string {
			p
		} else {
			p.json_str()
		}
	} else {
		''
	}
	return validate_bridge_message(ipc.Message{
		id:      id
		command: cmd
		payload: payload
	})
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
	if msg := raw_payload_bridge_message(raw) {
		return validate_bridge_message(msg)
	}
	if raw.trim_space() == '' {
		return error('webview: bridge message is empty')
	}
	return decode_bridge_message_fallback(raw)
}

fn validate_bridge_message(msg ipc.Message) !ipc.Message {
	if msg.id == '' {
		return error('webview: bridge message has an empty id')
	}
	if msg.command == '' {
		return error('webview: bridge message has an empty command')
	}
	// Strip any untrusted caller-supplied window/origin fields; only native
	// bridge dispatch may stamp authenticated window identity.
	return ipc.Message{
		id:      msg.id
		command: msg.command
		payload: msg.payload
	}
}

// extract_bridge_message_id extracts the `"id"` field from the leading bytes
// of a raw or wrapped bridge message without decoding the full payload.
// Returns `''` when no valid non-empty `"id"` field is found within the scan window.
pub fn extract_bridge_message_id(raw string) string {
	return extract_bridge_header_field(raw, 'id')
}

// extract_bridge_message_command extracts the `"command"` field from the leading
// bytes of a raw or wrapped bridge message without decoding the full payload.
// Returns `''` when no valid non-empty `"command"` field is found within the scan window.
pub fn extract_bridge_message_command(raw string) string {
	return extract_bridge_header_field(raw, 'command')
}

fn extract_bridge_header_field(raw string, field_name string) string {
	if raw.len == 0 {
		return ''
	}
	scan_len := if raw.len < 1024 { raw.len } else { 1024 }
	head := raw[..scan_len]
	if val := scan_json_id_field(head, '"${field_name}"', '"') {
		return val
	}
	if val := scan_json_id_field(head, '\\"${field_name}\\"', '\\"') {
		return val
	}
	return ''
}

// resolve_bridge_command_limit returns the effective payload byte ceiling for
// `command` by checking per-command overrides on `router` before `default_limit`.
pub fn resolve_bridge_command_limit(router &ipc.Router, command string, default_limit int) int {
	fallback := if default_limit > 0 { default_limit } else { ipc.default_max_message_bytes }
	if router != unsafe { nil } && command != '' {
		return router.effective_max_payload_bytes(command, fallback)
	}
	return fallback
}

// effective_scheme_body_limit resolves the maximum request body size in bytes
// before buffering a native scheme request, honoring per-command payload limits
// on `vulpi://ipc-bin/__invoke/<cmd>`.
pub fn effective_scheme_body_limit(ctx &BridgeContext, raw_uri string, default_limit int) int {
	base := if default_limit > 0 {
		default_limit
	} else if ctx != unsafe { nil } && ctx.max_payload_bytes > 0 {
		ctx.max_payload_bytes
	} else {
		ipc.default_max_message_bytes
	}
	if ctx == unsafe { nil } || ctx.router == unsafe { nil } {
		return base
	}
	scheme, host, path, _ := split_uri_raw(raw_uri) or { return base }
	if scheme.to_lower() != 'vulpi' || host.to_lower() != 'ipc-bin' {
		return base
	}
	clean_path := path.trim_left('/')
	if !clean_path.starts_with('__invoke/') {
		return base
	}
	raw_cmd := clean_path['__invoke/'.len..]
	cmd := urllib.path_unescape(raw_cmd) or { raw_cmd }
	return resolve_bridge_command_limit(ctx.router, cmd.trim_space(), base)
}

// encode_command_limits_json deterministically serializes positive per-command
// payload limits into a compact JSON object literal.
pub fn encode_command_limits_json(limits map[string]int) string {
	mut keys := []string{}
	for k, v in limits {
		if k != '' && v > 0 {
			keys << k
		}
	}
	keys.sort()
	mut b := strings.new_builder(keys.len * 24 + 2)
	b.write_u8(`{`)
	for i, k in keys {
		if i > 0 {
			b.write_u8(`,`)
		}
		b.write_string(js_string_literal(k))
		b.write_u8(`:`)
		b.write_string(limits[k].str())
	}
	b.write_u8(`}`)
	return b.str()
}

// bridge_command_limits_script returns the JavaScript call that updates the
// page-side per-command preflight limits map on `window.__vulpi__`.
pub fn bridge_command_limits_script(limits map[string]int) string {
	return 'window.__vulpi__ && window.__vulpi__._setCommandLimits(${encode_command_limits_json(limits)});'
}

fn scan_json_id_field(head string, key_token string, quote_token string) ?string {
	mut pos := 0
	for {
		idx := head.index_after(key_token, pos) or { return none }
		mut i := idx + key_token.len
		for i < head.len && head[i] in [` `, `\t`, `\r`, `\n`] {
			i++
		}
		if i >= head.len || head[i] != `:` {
			pos = idx + key_token.len
			continue
		}
		i++
		for i < head.len && head[i] in [` `, `\t`, `\r`, `\n`] {
			i++
		}
		if i + quote_token.len > head.len || !head[i..].starts_with(quote_token) {
			pos = idx + key_token.len
			continue
		}
		val_start := i + quote_token.len
		mut cur := val_start
		mut out := []u8{}
		for cur < head.len {
			if quote_token == '"' {
				ch := head[cur]
				if ch == `"` {
					val := out.bytestr()
					return if val.trim_space() != '' { val } else { none }
				}
				if ch == `\\` && cur + 1 < head.len {
					next := head[cur + 1]
					match next {
						`"`, `\\`, `/` { out << next }
						`n` { out << `\n` }
						`r` { out << `\r` }
						`t` { out << `\t` }
						else { out << next }
					}
					cur += 2
					continue
				}
				if ch < 0x20 {
					return none
				}
				out << ch
				cur++
			} else {
				if head[cur..].starts_with(r'\"') {
					val := out.bytestr()
					return if val.trim_space() != '' { val } else { none }
				}
				if head[cur..].starts_with(r'\\') && cur + 2 < head.len {
					if head[cur + 2..].starts_with(r'\"') {
						out << `"`
						cur += 4
						continue
					}
					out << `\\`
					cur += 2
					continue
				}
				if head[cur] < 0x20 {
					return none
				}
				out << head[cur]
				cur++
			}
		}
		return none
	}
	return none
}

// bridge_payload_too_large_script builds a `_reject(id, ...)` JS call for an
// oversized bridge payload when a correlation `"id"` can be extracted from `raw`.
pub fn bridge_payload_too_large_script(raw string, size int, limit int) string {
	id := extract_bridge_message_id(raw)
	if id == '' {
		return ''
	}
	return bridge_reject_script(id, 'payload_too_large: message of ${size} bytes exceeds max_payload_bytes ${limit}')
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

fn capability_denied_error_msg_with_release(cmd string, is_registered bool, is_release bool) string {
	if !is_release && !is_registered {
		return 'webview: capability denied for command "${cmd}" (ipc: unknown command)'
	}
	return 'webview: capability denied for command "${cmd}"'
}

fn capability_denied_error_msg(cmd string, router &ipc.Router) string {
	is_reg := router != unsafe { nil }
		&& (router.has_handler(cmd) || router.has_binary_handler(cmd))
	return capability_denied_error_msg_with_release(cmd, is_reg, release_build())
}

// handle_bridge_message_with_limits enforces `max_payload_bytes` (and any
// per-command override registered on `router`) before JSON decoding, verifies
// capability grants, handles `ipc.cancel`, and dispatches through `router`.
pub fn handle_bridge_message_with_limits(raw string, router ipc.Router, perms capabilities.PermissionSet, window string, origin string, max_payload_bytes int) BridgeOutcome {
	cmd_hint := extract_bridge_message_command(raw)
	effective_limit := resolve_bridge_command_limit(&router, cmd_hint, max_payload_bytes)
	msg := parse_bridge_message_with_limit(raw, effective_limit) or {
		return BridgeOutcome{
			error_msg: err.msg()
		}
	}
	final_limit := resolve_bridge_command_limit(&router, msg.command, max_payload_bytes)
	if raw.len > final_limit {
		return BridgeOutcome{
			id:        msg.id
			error_msg: 'payload_too_large: message of ${raw.len} bytes exceeds max_payload_bytes ${final_limit}'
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
			error_msg: capability_denied_error_msg(msg.command, &router)
		}
	}
	scoped_msg := ipc.Message{
		id:      msg.id
		command: msg.command
		payload: msg.payload
		window:  window
		origin:  origin
	}
	result := router.dispatch(scoped_msg) or {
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
	default_limit := if ctx.max_payload_bytes > 0 {
		ctx.max_payload_bytes
	} else {
		ipc.default_max_message_bytes
	}
	cmd_hint := extract_bridge_message_command(raw)
	limit := resolve_bridge_command_limit(ctx.router, cmd_hint, default_limit)
	if raw.len > limit {
		id := extract_bridge_message_id(raw)
		if id != '' {
			return BridgeOutcome{
				id:        id
				error_msg: 'payload_too_large: message of ${raw.len} bytes exceeds max_payload_bytes ${limit}'
			}
		}
		return BridgeOutcome{}
	}
	msg := parse_bridge_message_with_limit(raw, limit) or { return BridgeOutcome{} }
	final_limit := if msg.command == cmd_hint {
		limit
	} else {
		resolve_bridge_command_limit(ctx.router, msg.command, default_limit)
	}
	if raw.len > final_limit {
		return BridgeOutcome{
			id:        msg.id
			error_msg: 'payload_too_large: message of ${raw.len} bytes exceeds max_payload_bytes ${final_limit}'
		}
	}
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
			error_msg: capability_denied_error_msg(msg.command, ctx.router)
		}
	}
	scoped_msg := ipc.Message{
		id:      msg.id
		command: msg.command
		payload: msg.payload
		window:  ctx.window
		origin:  effective_origin
	}
	if ctx.dispatch_queue != unsafe { nil } && ctx.eval_script_fn != unsafe { nil } {
		mut q := unsafe { ctx.dispatch_queue }
		q.submit_with_data(scoped_msg, 0, voidptr(ctx), on_bridge_queue_reply) or {
			return BridgeOutcome{
				id:        msg.id
				error_msg: err.msg()
			}
		}
		return BridgeOutcome{}
	}
	result := ctx.router.dispatch(scoped_msg) or {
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

// sanitize_utf8_lossy replaces any invalid UTF-8 byte sequence in `value` with
// U+FFFD (`0xEF 0xBF 0xBD`) so JS evaluation scripts never fail silently on
// malformed UTF-8 bytes from handlers or external tools (`SEC-3`).
pub fn sanitize_utf8_lossy(value string) string {
	if value.len == 0 || value.is_pure_ascii() || utf8.validate_str(value) {
		return value
	}
	bytes := value.bytes()
	mut out := []u8{cap: bytes.len + 16}
	mut i := 0
	for i < bytes.len {
		b0 := bytes[i]
		if b0 < 0x80 {
			out << b0
			i++
			continue
		}
		if b0 >= 0xC2 && b0 <= 0xDF {
			if i + 1 < bytes.len {
				b1 := bytes[i + 1]
				if (b1 & 0xC0) == 0x80 {
					out << b0
					out << b1
					i += 2
					continue
				}
			}
		} else if b0 >= 0xE0 && b0 <= 0xEF {
			if i + 2 < bytes.len {
				b1 := bytes[i + 1]
				b2 := bytes[i + 2]
				valid_b1 := match b0 {
					0xE0 { b1 >= 0xA0 && b1 <= 0xBF }
					0xED { b1 >= 0x80 && b1 <= 0x9F }
					else { (b1 & 0xC0) == 0x80 }
				}
				if valid_b1 && (b2 & 0xC0) == 0x80 {
					out << b0
					out << b1
					out << b2
					i += 3
					continue
				}
			}
		} else if b0 >= 0xF0 && b0 <= 0xF4 {
			if i + 3 < bytes.len {
				b1 := bytes[i + 1]
				b2 := bytes[i + 2]
				b3 := bytes[i + 3]
				valid_b1 := match b0 {
					0xF0 { b1 >= 0x90 && b1 <= 0xBF }
					0xF4 { b1 >= 0x80 && b1 <= 0x8F }
					else { (b1 & 0xC0) == 0x80 }
				}
				if valid_b1 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 {
					out << b0
					out << b1
					out << b2
					out << b3
					i += 4
					continue
				}
			}
		}
		out << u8(0xEF)
		out << u8(0xBF)
		out << u8(0xBD)
		i++
	}
	return out.bytestr()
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

// json_string_literal encodes `value` as a JSON string literal in a single
// allocation-light pass, matching `json2.encode(string)` output while also
// sanitizing invalid UTF-8 and escaping `</`, U+2028, and U+2029 for inline JS.
pub fn json_string_literal(value string) string {
	return js_string_literal(value)
}

// Single-pass JSON/JS string literal encoder without `json2.encode` reflection
// overhead, preserving byte-for-byte parity with `escape_js_json_literal(json2.encode(...))`.
fn append_js_string_literal(mut b strings.Builder, value string) {
	clean := sanitize_utf8_lossy(value)
	// Fast scan: if no byte needs escaping, wrap in quotes directly.
	mut needs_escape := false
	mut i := 0
	for i < clean.len {
		b_ch := clean[i]
		if b_ch < 0x20 || b_ch == `"` || b_ch == `\\` {
			needs_escape = true
			break
		}
		if b_ch == `<` && i + 1 < clean.len && clean[i + 1] == `/` {
			needs_escape = true
			break
		}
		if b_ch == 0xe2 && i + 2 < clean.len && clean[i + 1] == 0x80
			&& (clean[i + 2] == 0xa8 || clean[i + 2] == 0xa9) {
			needs_escape = true
			break
		}
		i++
	}
	if !needs_escape {
		b.write_u8(`"`)
		b.write_string(clean)
		b.write_u8(`"`)
		return
	}
	b.write_u8(`"`)
	mut seg_start := 0
	i = 0
	for i < clean.len {
		ch := clean[i]
		if ch == `"` {
			if i > seg_start {
				b.write_string(clean[seg_start..i])
			}
			b.write_string('\\"')
			i++
			seg_start = i
		} else if ch == `\\` {
			if i > seg_start {
				b.write_string(clean[seg_start..i])
			}
			b.write_string('\\\\')
			i++
			seg_start = i
		} else if ch == `<` && i + 1 < clean.len && clean[i + 1] == `/` {
			if i > seg_start {
				b.write_string(clean[seg_start..i])
			}
			b.write_string('<\\/')
			i += 2
			seg_start = i
		} else if ch == 0xe2 && i + 2 < clean.len && clean[i + 1] == 0x80
			&& (clean[i + 2] == 0xa8 || clean[i + 2] == 0xa9) {
			if i > seg_start {
				b.write_string(clean[seg_start..i])
			}
			if clean[i + 2] == 0xa8 {
				b.write_string('\\u2028')
			} else {
				b.write_string('\\u2029')
			}
			i += 3
			seg_start = i
		} else if ch < 0x20 {
			if i > seg_start {
				b.write_string(clean[seg_start..i])
			}
			match ch {
				`\b` { b.write_string('\\b') }
				`\f` { b.write_string('\\f') }
				`\n` { b.write_string('\\n') }
				`\r` { b.write_string('\\r') }
				`\t` { b.write_string('\\t') }
				else {
					hex := '0123456789abcdef'
					b.write_string('\\u00')
					b.write_u8(hex[ch >> 4])
					b.write_u8(hex[ch & 0x0f])
				}
			}
			i++
			seg_start = i
		} else {
			i++
		}
	}
	if seg_start < clean.len {
		b.write_string(clean[seg_start..])
	}
	b.write_u8(`"`)
}

fn js_string_literal(value string) string {
	mut b := strings.new_builder(value.len + 2)
	append_js_string_literal(mut b, value)
	return b.str()
}

// serialize_emit_payload_js formats `payload` for `window.__vulpi__.emit(event, payload)`.
// When `payload` is valid structured JSON (`{...}`, `[...]`, JSON string, number,
// boolean, or `null`) with no trailing code, it is validated via the allocation-free
// `is_valid_json_syntax` scanner and spliced directly without a `json2.decode` +
// `json2.encode` roundtrip. Plain or invalid strings fall back to JSON-quoted
// string literals so invalid JSON can never be injected into evaluated JS.
fn serialize_emit_payload_js(payload string) string {
	clean := sanitize_utf8_lossy(payload)
	trimmed := clean.trim_space()
	if trimmed != '' && is_valid_json_syntax(trimmed) {
		return escape_js_json_literal(trimmed)
	}
	return js_string_literal(clean)
}

// bridge_emit_script builds the JavaScript that delivers a native-to-JS
// event through `window.__vulpi__.emit(event, payload)`, delivering
// structured JSON payloads (`ChannelFrame`, `window:moved`, etc.) as JS objects
// rather than double-encoded JSON strings.
pub fn bridge_emit_script(event string, payload string) string {
	safe_event := js_string_literal(event)
	return 'window.__vulpi__ && window.__vulpi__.emit(${safe_event}, ${serialize_emit_payload_js(payload)});'
}

// bridge_emit_raw_script builds the JavaScript that delivers an already-encoded
// JSON object/array/value payload directly to `window.__vulpi__.emit` without a
// full `json2.decode` + `json2.encode` roundtrip. Trailing tokens or invalid JSON
// safely fall back to a quoted JS string literal.
pub fn bridge_emit_raw_script(event string, raw_json string) string {
	safe_event := js_string_literal(event)
	return 'window.__vulpi__ && window.__vulpi__.emit(${safe_event}, ${serialize_emit_payload_js(raw_json)});'
}

// is_valid_json_syntax verifies RFC 8259 JSON syntax in a single pass with zero
// heap allocations so pre-serialized JSON payloads cannot smuggle trailing JS tokens.
pub fn is_valid_json_syntax(s string) bool {
	end := scan_json_value(s, 0, 0)
	if end < 0 {
		return false
	}
	mut pos := scan_json_ws(s, end)
	return pos == s.len
}

@[noalloc]
fn scan_json_ws(s string, start int) int {
	mut pos := start
	for pos < s.len {
		c := s[pos]
		if c != ` ` && c != `\t` && c != `\r` && c != `\n` {
			break
		}
		pos++
	}
	return pos
}

@[noalloc]
fn scan_json_value(s string, start int, depth int) int {
	if depth > 64 {
		return -1
	}
	mut pos := scan_json_ws(s, start)
	if pos >= s.len {
		return -1
	}
	match s[pos] {
		`"` {
			return scan_json_string(s, pos)
		}
		`{` {
			pos = scan_json_ws(s, pos + 1)
			if pos < s.len && s[pos] == `}` {
				return pos + 1
			}
			for {
				pos = scan_json_ws(s, pos)
				pos = scan_json_string(s, pos)
				if pos < 0 {
					return -1
				}
				pos = scan_json_ws(s, pos)
				if pos >= s.len || s[pos] != `:` {
					return -1
				}
				pos = scan_json_value(s, pos + 1, depth + 1)
				if pos < 0 {
					return -1
				}
				pos = scan_json_ws(s, pos)
				if pos >= s.len {
					return -1
				}
				if s[pos] == `}` {
					return pos + 1
				}
				if s[pos] != `,` {
					return -1
				}
				pos++
			}
		}
		`[` {
			pos = scan_json_ws(s, pos + 1)
			if pos < s.len && s[pos] == `]` {
				return pos + 1
			}
			for {
				pos = scan_json_value(s, pos, depth + 1)
				if pos < 0 {
					return -1
				}
				pos = scan_json_ws(s, pos)
				if pos >= s.len {
					return -1
				}
				if s[pos] == `]` {
					return pos + 1
				}
				if s[pos] != `,` {
					return -1
				}
				pos++
			}
		}
		`t` {
			if pos + 4 <= s.len && s[pos + 1] == `r` && s[pos + 2] == `u` && s[pos + 3] == `e` {
				return pos + 4
			}
			return -1
		}
		`f` {
			if pos + 5 <= s.len && s[pos + 1] == `a` && s[pos + 2] == `l` && s[pos + 3] == `s`
				&& s[pos + 4] == `e` {
				return pos + 5
			}
			return -1
		}
		`n` {
			if pos + 4 <= s.len && s[pos + 1] == `u` && s[pos + 2] == `l` && s[pos + 3] == `l` {
				return pos + 4
			}
			return -1
		}
		`-`, `0`...`9` {
			return scan_json_number(s, pos)
		}
		else {
			return -1
		}
	}
	return -1
}

@[noalloc]
fn scan_json_string(s string, start int) int {
	if start >= s.len || s[start] != `"` {
		return -1
	}
	mut pos := start + 1
	for pos < s.len {
		ch := s[pos]
		if ch == `"` {
			return pos + 1
		}
		if ch == `\\` {
			pos++
			if pos >= s.len {
				return -1
			}
			esc := s[pos]
			if esc == `"` || esc == `\\` || esc == `/` || esc == `b` || esc == `f`
				|| esc == `n` || esc == `r` || esc == `t` {
				pos++
			} else if esc == `u` {
				if pos + 4 >= s.len {
					return -1
				}
				for k in 1 .. 5 {
					h := s[pos + k]
					if !((h >= `0` && h <= `9`) || (h >= `a` && h <= `f`)
						|| (h >= `A` && h <= `F`)) {
						return -1
					}
				}
				pos += 5
			} else {
				return -1
			}
			continue
		}
		if ch < 0x20 {
			return -1
		}
		pos++
	}
	return -1
}

@[noalloc]
fn scan_json_number(s string, start int) int {
	mut pos := start
	if pos < s.len && s[pos] == `-` {
		pos++
	}
	if pos >= s.len {
		return -1
	}
	if s[pos] == `0` {
		pos++
	} else if s[pos] >= `1` && s[pos] <= `9` {
		for pos < s.len && s[pos] >= `0` && s[pos] <= `9` {
			pos++
		}
	} else {
		return -1
	}
	if pos < s.len && s[pos] == `.` {
		pos++
		if pos >= s.len || s[pos] < `0` || s[pos] > `9` {
			return -1
		}
		for pos < s.len && s[pos] >= `0` && s[pos] <= `9` {
			pos++
		}
	}
	if pos < s.len && (s[pos] == `e` || s[pos] == `E`) {
		pos++
		if pos < s.len && (s[pos] == `+` || s[pos] == `-`) {
			pos++
		}
		if pos >= s.len || s[pos] < `0` || s[pos] > `9` {
			return -1
		}
		for pos < s.len && s[pos] >= `0` && s[pos] <= `9` {
			pos++
		}
	}
	return pos
}

// bridge_resolve_script builds the JavaScript that resolves the
// pending `invoke` promise for `id` with `result`.
//
// Both values are JSON-encoded and escaped for inline JS safety, so quotes,
// backslashes, `</script>`, and U+2028/U+2029 line terminators can never break out.
pub fn bridge_resolve_script(id string, result string) string {
	mut b := strings.new_builder(64 + id.len + result.len)
	b.write_string('window.__vulpi__ && window.__vulpi__._resolve(')
	append_js_string_literal(mut b, id)
	b.write_string(', ')
	append_js_string_literal(mut b, result)
	b.write_string(');')
	return b.str()
}

// bridge_reject_script builds the JavaScript that rejects the pending
// `invoke` promise for `id` with `error_msg`.
//
// Both values are JSON-encoded and escaped for the same reason as in
// `bridge_resolve_script`.
pub fn bridge_reject_script(id string, error_msg string) string {
	mut b := strings.new_builder(64 + id.len + error_msg.len)
	b.write_string('window.__vulpi__ && window.__vulpi__._reject(')
	append_js_string_literal(mut b, id)
	b.write_string(', ')
	append_js_string_literal(mut b, error_msg)
	b.write_string(');')
	return b.str()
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

fn bridge_token_match(a string, b string) bool {
	if a.len == 0 || a.len != b.len {
		return false
	}
	mut diff := u8(0)
	for i in 0 .. a.len {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}

fn bridge_ipc_bin_error(status int, reason string, msg string, err_code string) ProtocolResponse {
	mut hdrs := map[string]string{}
	if err_code != '' {
		hdrs['X-Vulpi-Error-Code'] = err_code
	}
	return ProtocolResponse{
		status:    status
		reason:    reason
		mime_type: 'text/plain; charset=utf-8'
		body:      msg.bytes()
		headers:   hdrs
	}
}

// validate_bridge_ipc_bin_invoke validates BridgeContext attachment, command syntax,
// Origin, child-frame isolation (`SEC-8`, `SEC-10`), `X-Vulpi-Frame-Token`,
// `max_payload_bytes`, `PermissionSet`, and binary handler registration.
fn validate_bridge_ipc_bin_invoke(ctx &BridgeContext, req ProtocolRequest) ?ProtocolResponse {
	if ctx == unsafe { nil } || !ctx.enabled || ctx.router == unsafe { nil } {
		return bridge_ipc_bin_error(403, 'Forbidden', 'Forbidden: bridge is not attached',
			'capability_denied')
	}
	cmd := req.path.trim_space()
	if cmd == '' || cmd.contains('..') || cmd.contains('\0') || cmd.contains('\\')
		|| cmd.contains('/') {
		return bridge_ipc_bin_error(400, 'Bad Request', 'webview: invalid ipc-bin invoke command "${req.path}"',
			'bad_request')
	}
	req_origin := req.header('Origin').trim_space()
	if req_origin == '' || req_origin.to_lower() == 'null'
		|| !is_bridge_origin_allowed(req_origin, ctx.origin, ctx.allow_subframe_origins) {
		return bridge_ipc_bin_error(403, 'Forbidden', 'webview: origin "${req_origin}" denied for ipc-bin invoke',
			'capability_denied')
	}
	sec_fetch_dest := req.header('Sec-Fetch-Dest').trim_space().to_lower()
	is_child_frame := req.frame_kind == .child
		|| sec_fetch_dest in ['iframe', 'frame', 'embed', 'object']
	if is_child_frame {
		mut subframe_allowed := false
		if !ctx.bridge_main_frame_only {
			for allowed in ctx.allow_subframe_origins {
				if allowed.trim_space() == req_origin {
					subframe_allowed = true
					break
				}
			}
		}
		if !subframe_allowed {
			return bridge_ipc_bin_error(403, 'Forbidden', 'webview: child frames are not allowed to invoke ipc-bin',
				'capability_denied')
		}
	}
	req_tok := req.header('X-Vulpi-Frame-Token').trim_space()
	if ctx.require_frame_token {
		if ctx.frame_token.trim_space() == '' || req_tok == ''
			|| !bridge_token_match(req_tok, ctx.frame_token) {
			return bridge_ipc_bin_error(403, 'Forbidden', 'webview: missing or invalid frame token for ipc-bin invoke',
				'capability_denied')
		}
	} else if req_tok != '' && (ctx.frame_token.trim_space() == ''
		|| !bridge_token_match(req_tok, ctx.frame_token)) {
		return bridge_ipc_bin_error(403, 'Forbidden', 'webview: invalid frame token for ipc-bin invoke',
			'capability_denied')
	}
	default_limit := if ctx.max_payload_bytes > 0 {
		ctx.max_payload_bytes
	} else {
		ipc.default_max_message_bytes
	}
	limit := resolve_bridge_command_limit(ctx.router, cmd, default_limit)
	if req.body.len > limit {
		return bridge_ipc_bin_error(413, 'Payload Too Large', 'payload_too_large: binary payload of ${req.body.len} bytes exceeds max_payload_bytes ${limit}',
			'payload_too_large')
	}
	if !ctx.perms.check(cmd, ctx.window, req_origin) {
		return bridge_ipc_bin_error(403, 'Forbidden', capability_denied_error_msg(cmd,
			ctx.router), 'capability_denied')
	}
	router := unsafe { ctx.router }
	if !router.has_binary_handler(cmd) {
		if router.has_handler(cmd) {
			return bridge_ipc_bin_error(501, 'Not Implemented', 'webview: command "${cmd}" is not a binary handler',
				'not_binary_handler')
		}
		return bridge_ipc_bin_error(404, 'Not Found', 'ipc: unknown command "${cmd}"',
			'unknown_command')
	}
	return none
}

fn bridge_ipc_bin_ok_response(raw_bytes []u8) ProtocolResponse {
	return ProtocolResponse{
		status:     200
		reason:     'OK'
		mime_type:  'application/octet-stream'
		body:       raw_bytes
		headers:    {
			'Content-Length': '${raw_bytes.len}'
		}
		total_size: u64(raw_bytes.len)
	}
}

// handle_bridge_ipc_bin_invoke enforces per-view Origin, child-frame policy,
// required `X-Vulpi-Frame-Token`, `max_payload_bytes`, and `PermissionSet` gates
// for direct `POST`/`PUT` `vulpi://ipc-bin/__invoke/<cmd>` calls on a view's
// `BridgeContext`, returning `501` for non-binary handlers so `invokeBinary`
// falls back cleanly.
fn handle_bridge_ipc_bin_invoke(ctx &BridgeContext, req ProtocolRequest) ProtocolResponse {
	if err_resp := validate_bridge_ipc_bin_invoke(ctx, req) {
		return err_resp
	}
	cmd := req.path.trim_space()
	mut msg_id := req.header('X-Vulpi-Request-Id').trim_space()
	if msg_id == '' {
		msg_id = 'ipc-bin-invoke'
	}
	args_json := req.header('X-Vulpi-Args')
	router := unsafe { ctx.router }
	raw_bytes := router.dispatch_binary_raw(cmd, msg_id, req.body, req.headers, args_json) or {
		return bridge_ipc_bin_error(500, 'Internal Server Error', err.msg(), 'handler_error')
	}
	return bridge_ipc_bin_ok_response(raw_bytes)
}

@[heap]
struct BridgeEvalDispatchData {
mut:
	view_ptr voidptr = unsafe { nil }
	view_id  u64
	eval_fn  fn (voidptr, string) = unsafe { nil }
	script   string
}

fn run_bridge_eval_dispatch(ptr voidptr) {
	if ptr == unsafe { nil } {
		return
	}
	mut d := &BridgeEvalDispatchData(ptr)
	view_ptr := d.view_ptr
	view_id := d.view_id
	eval_fn := d.eval_fn
	script := d.script
	d.view_ptr = unsafe { nil }
	d.eval_fn = unsafe { nil }
	d.script = ''
	if view_id != 0 {
		mut mgr := unsafe { g_window_manager }
		mgr.mu.lock()
		still_open := view_id in mgr.open_windows
		mgr.mu.unlock()
		if !still_open {
			return
		}
	}
	if eval_fn != unsafe { nil } {
		eval_fn(view_ptr, script)
	}
}

fn on_bridge_queue_reply(user_data voidptr, id string, result string, err_msg string) {
	if user_data == unsafe { nil } {
		return
	}
	ctx := &BridgeContext(user_data)
	if ctx.router != unsafe { nil } {
		mut rt := unsafe { ctx.router }
		rt.clear_cancelled(id)
	}
	script := if err_msg == '' {
		bridge_resolve_script(id, result)
	} else {
		bridge_reject_script(id, err_msg)
	}
	data := &BridgeEvalDispatchData{
		view_ptr: ctx.view
		view_id:  ctx.view_id
		eval_fn:  ctx.eval_script_fn
		script:   script
	}
	dispatch_main_with_data(run_bridge_eval_dispatch, voidptr(data)) or {}
}

fn on_bridge_ipc_bin_reply(user_data voidptr, raw_bytes []u8, err_msg string) {
	if user_data == unsafe { nil } {
		return
	}
	mut resp_ptr := &SchemeResponder(user_data)
	if err_msg != '' {
		resp_ptr.reply(bridge_ipc_bin_error(500, 'Internal Server Error', err_msg,
			'handler_error'))
		return
	}
	resp_ptr.reply(bridge_ipc_bin_ok_response(raw_bytes))
}

// handle_bridge_ipc_bin_invoke_async enforces per-view Origin, child-frame policy,
// `X-Vulpi-Frame-Token`, `max_payload_bytes`, and `PermissionSet` gates, then
// offloads execution onto `ctx.dispatch_queue.submit_binary_with_data(...)` when
// configured (`IPC-3`) before replying via `responder` without capturing closures.
pub fn handle_bridge_ipc_bin_invoke_async(ctx &BridgeContext, req ProtocolRequest, mut responder SchemeResponder) {
	if err_resp := validate_bridge_ipc_bin_invoke(ctx, req) {
		responder.reply(err_resp)
		return
	}
	cmd := req.path.trim_space()
	mut msg_id := req.header('X-Vulpi-Request-Id').trim_space()
	if msg_id == '' {
		msg_id = 'ipc-bin-invoke'
	}
	args_json := req.header('X-Vulpi-Args')
	if ctx.dispatch_queue != unsafe { nil } {
		mut queue := unsafe { ctx.dispatch_queue }
		queue.submit_binary_with_data(cmd, msg_id, req.body, req.headers, args_json,
			voidptr(&responder), on_bridge_ipc_bin_reply) or {
			responder.reply(bridge_ipc_bin_error(503, 'Service Unavailable', err.msg(),
				'queue_unavailable'))
		}
		return
	}
	router := unsafe { ctx.router }
	raw_bytes := router.dispatch_binary_raw(cmd, msg_id, req.body, req.headers, args_json) or {
		responder.reply(bridge_ipc_bin_error(500, 'Internal Server Error', err.msg(),
			'handler_error'))
		return
	}
	responder.reply(bridge_ipc_bin_ok_response(raw_bytes))
}
