// Host-owned open-file activation, single-instance path forwarding (Linux/Windows),
// and macOS kAEOpenDocuments inbox for file associations.
module webview

import crypto.sha256
import os
import vulpi.capabilities

// OpenFileEventKind classifies an OpenFileEvent.
pub enum OpenFileEventKind {
	// received carries a validated opened file path.
	received
	// rejected reports that an invalid, malformed, or foreign activation arrived.
	rejected
}

// OpenFileEvent is one open-file activation observed by an `OpenFileListener`
// or `OpenFileInbox`.
pub struct OpenFileEvent {
pub:
	// kind reports whether `path` is set (`received`) or rejected (`rejected`).
	kind OpenFileEventKind
	// path is the normalized local file path (or `content://` URI on Android).
	path string
	// reason is a stable rejection code (`invalid_path`, `disallowed_ext`,
	// `oversize`, `incomplete`, `too_many`, or `foreign_peer`).
	reason string
}

// OpenFileFilter restricts accepted open-file activations by extension.
// An empty `extensions` list accepts any syntactically safe local file path.
pub struct OpenFileFilter {
pub:
	// extensions lists permitted file extensions (with or without leading `.`,
	// case-insensitive, for example `['md', 'txt']`).
	extensions []string
}

const max_open_file_paths = 32
const max_open_file_path_len = 4096
const max_pending_open_file_events = 64

// normalize_open_file_path validates and normalizes a raw open-file argument
// (converting `file://` URLs to local paths and rejecting control chars, NUL
// bytes, non-file URL schemes, and `..` traversal segments).
pub fn normalize_open_file_path(raw string) !string {
	if raw == '' || raw.len > max_open_file_path_len {
		return error('open file: path length out of range')
	}
	for ch in raw {
		if ch < 0x20 || ch == 0x7f {
			return error('open file: path contains control character')
		}
	}
	if capabilities.is_content_uri(raw) {
		return capabilities.clean_content_uri(raw)!
	}
	if capabilities.is_file_uri(raw) {
		return capabilities.file_uri_to_path(raw)!
	}
	// Reject non-file URL schemes (handled by DeepLinkRoute instead).
	if raw.contains('://') {
		return error('open file: non-file URL scheme rejected')
	}
	return capabilities.clean_native_grant_path(raw)!
}

// accepts reports whether `raw` is a valid file path matching `f.extensions`.
pub fn (f OpenFileFilter) accepts(raw string) bool {
	cleaned := normalize_open_file_path(raw) or { return false }
	if f.extensions.len == 0 {
		return true
	}
	lower_path := cleaned.to_lower()
	for ext in f.extensions {
		clean_ext := ext.trim_space().trim_left('.').to_lower()
		if clean_ext == '' {
			continue
		}
		if lower_path.ends_with('.${clean_ext}') {
			return true
		}
	}
	return false
}

// from_args extracts valid opened file paths from an argv slice (skipping
// CLI flags starting with `-` and custom URL schemes).
pub fn (f OpenFileFilter) from_args(args []string) ![]string {
	mut out := []string{}
	mut after_double_dash := false
	for arg in args {
		if !after_double_dash {
			if arg == '--' {
				after_double_dash = true
				continue
			}
			if arg.starts_with('-') {
				continue
			}
		}
		if !f.accepts(arg) {
			continue
		}
		cleaned := normalize_open_file_path(arg) or { continue }
		if out.len >= max_open_file_paths {
			return error('open file: too many activation paths (max ${max_open_file_paths})')
		}
		if cleaned !in out {
			out << cleaned
		}
	}
	return out
}

// startup_open_files extracts matching opened file paths from `os.args[1..]`.
pub fn (f OpenFileFilter) startup_open_files() ![]string {
	if os.args.len <= 1 {
		return []string{}
	}
	return f.from_args(os.args[1..])
}

fn open_file_channel_name(app_id string) string {
	return 'of-' + sha256.hexhash(app_id)[..32]
}

fn encode_open_file_payload(paths []string) !string {
	if paths.len == 0 || paths.len > max_open_file_paths {
		return error('open file: expected 1 to ${max_open_file_paths} paths to forward')
	}
	mut lines := []string{cap: paths.len}
	for p in paths {
		cleaned := normalize_open_file_path(p)!
		if cleaned.contains('\n') || cleaned.contains('\r') {
			return error('open file: path contains newline')
		}
		lines << cleaned
	}
	return lines.join('\n') + '\n'
}

fn parse_open_file_forward_payload(filter OpenFileFilter, payload string, truncated bool) []OpenFileEvent {
	mut events := []OpenFileEvent{}
	if payload == '' && !truncated {
		return events
	}
	mut lines := payload.split('\n')
	tail := lines.last()
	lines = lines[..lines.len - 1].clone()
	for line in lines {
		if events.len >= max_open_file_paths {
			events << OpenFileEvent{
				kind:   .rejected
				reason: 'too_many'
			}
			return events
		}
		if line.len > max_open_file_path_len {
			events << OpenFileEvent{
				kind:   .rejected
				reason: 'oversize'
			}
			continue
		}
		cleaned := normalize_open_file_path(line) or {
			events << OpenFileEvent{
				kind:   .rejected
				reason: 'invalid_path'
			}
			continue
		}
		if !filter.accepts(cleaned) {
			events << OpenFileEvent{
				kind:   .rejected
				reason: 'disallowed_ext'
			}
			continue
		}
		events << OpenFileEvent{
			kind: .received
			path: cleaned
		}
	}
	if truncated {
		events << OpenFileEvent{
			kind:   .rejected
			reason: 'oversize'
		}
	} else if tail != '' {
		events << OpenFileEvent{
			kind:   .rejected
			reason: 'incomplete'
		}
	}
	return events
}

// OpenFileListener receives file paths forwarded by second-instance launches
// on Linux and Windows over the private per-user IPC endpoint.
pub struct OpenFileListener {
	filter OpenFileFilter
mut:
	handle  voidptr
	pending []OpenFileEvent
}

// open_open_file_listener starts accepting forwarded open-file paths for
// `app_id` on Linux and Windows. On macOS, use `open_open_file_inbox`.
pub fn open_open_file_listener(app_id string, filter OpenFileFilter) !&OpenFileListener {
	validate_instance_id(app_id)!
	$if linux || windows {
		handle := native_deep_link_listen(deep_link_channel_dir(), open_file_channel_name(app_id))!
		mut listener := &OpenFileListener{
			filter: filter
			handle: handle
		}
		$if windows {
			// Arm the initial overlapped ConnectNamedPipe so an immediate
			// second-instance sender connects without waiting for the first poll.
			_ = listener.take()
		}
		return listener
	} $else {
		return error('open file: use open_open_file_inbox on this platform')
	}
}

// take returns the next open-file event or `none` when nothing is waiting.
pub fn (mut l OpenFileListener) take() ?OpenFileEvent {
	if l.handle == unsafe { nil } {
		return none
	}
	if l.pending.len == 0 {
		$if linux || windows {
			for _ in 0 .. 4 {
				payload, flags, got := native_deep_link_take(l.handle)
				if !got {
					break
				}
				l.enqueue(parse_open_file_forward_payload(l.filter, payload, flags & 1 != 0))
				if flags & 2 != 0 {
					l.enqueue([
						OpenFileEvent{
							kind:   .rejected
							reason: 'foreign_peer'
						},
					])
				}
				if l.pending.len > 0 {
					break
				}
			}
		}
	}
	if l.pending.len == 0 {
		return none
	}
	ev := l.pending[0]
	l.pending.delete(0)
	return ev
}

fn (mut l OpenFileListener) enqueue(events []OpenFileEvent) {
	for ev in events {
		if l.pending.len >= max_pending_open_file_events {
			return
		}
		l.pending << ev
	}
}

// close stops listening and removes the forwarding endpoint. Idempotent.
pub fn (mut l OpenFileListener) close() {
	if l.handle == unsafe { nil } {
		return
	}
	$if linux || windows {
		native_deep_link_listener_close(l.handle)
	}
	l.handle = unsafe { nil }
	l.pending.clear()
}

// forward_open_files sends opened file paths from a second-instance process to
// the running primary instance of `app_id` on Linux and Windows.
pub fn forward_open_files(app_id string, paths []string) ! {
	validate_instance_id(app_id)!
	payload := encode_open_file_payload(paths)!
	$if linux || windows {
		native_deep_link_send(deep_link_channel_dir(), open_file_channel_name(app_id), payload)!
	} $else {
		return error('open file: use open_open_file_inbox on this platform')
	}
}

// forward_startup_open_files forwards launch arguments matching `filter` to
// the running primary instance of `app_id`. Returns `false` when no arguments
// matched.
pub fn forward_startup_open_files(app_id string, filter OpenFileFilter) !bool {
	paths := filter.startup_open_files()!
	if paths.len == 0 {
		return false
	}
	forward_open_files(app_id, paths)!
	return true
}

// OpenFileInbox owns the macOS `kAEOpenDocuments` Apple event receiver.
pub struct OpenFileInbox {
mut:
	handle voidptr
}

// open_open_file_inbox registers the macOS `kAEOpenDocuments` receiver on the
// main thread. On Linux and Windows, use `startup_open_files` and
// `open_open_file_listener`.
pub fn open_open_file_inbox() !OpenFileInbox {
	$if darwin {
		return native_open_file_inbox()
	} $else {
		return error('open file: use startup_open_files and open_open_file_listener on this platform')
	}
}

// take_event returns the next validated macOS open-file event or `none` when
// the inbox is empty.
pub fn (inbox OpenFileInbox) take_event(filter OpenFileFilter) ?OpenFileEvent {
	if inbox.handle == unsafe { nil } {
		return none
	}
	$if darwin {
		raw := native_open_file_inbox_take(inbox.handle) or { return none }
		cleaned := normalize_open_file_path(raw) or {
			return OpenFileEvent{
				kind:   .rejected
				reason: 'invalid_path'
			}
		}
		if !filter.accepts(cleaned) {
			return OpenFileEvent{
				kind:   .rejected
				reason: 'disallowed_ext'
			}
		}
		return OpenFileEvent{
			kind: .received
			path: cleaned
		}
	}
	return none
}

// close removes the macOS `kAEOpenDocuments` handler. Idempotent.
pub fn (mut inbox OpenFileInbox) close() {
	if inbox.handle == unsafe { nil } {
		return
	}
	$if darwin {
		native_open_file_inbox_close(inbox.handle)
	}
	inbox.handle = unsafe { nil }
}
