// Unified host open-file event delivery and automatic scoped read-grant
// minting for `vulpi.runtime` (file associations across Linux, macOS, Windows,
// and Android).
module runtime

import json2
import sync
import vulpi.capabilities
import vulpi.webview

// open_file_bridge_event is the JS bridge event emitted to webviews when
// associated files are opened by the OS.
pub const open_file_bridge_event = 'app:open_file'

// OpenFilePayload describes one or more files opened via OS file associations
// together with the dynamic read grants minted for each path.
pub struct OpenFilePayload {
pub:
	// paths holds the normalized opened file paths (or Android `content://` URIs).
	paths []string
	// grant_ids holds the corresponding `capabilities.DynamicGrant.id` minted
	// in `GrantMode.read` for each path in `paths`.
	grant_ids []string
	// source identifies the activation source (`startup`, `second_instance`, or `os_event`).
	source string
}

// OpenFileHandler is a host callback invoked whenever associated files are opened.
pub type OpenFileHandler = fn (payload OpenFilePayload)

struct OpenFileHandlerRegistry {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	handlers map[u64][]OpenFileHandler
}

const g_open_file_handlers = &OpenFileHandlerRegistry{}

fn open_file_backend_key(b &WebviewBackend) u64 {
	return u64(voidptr(b))
}

// on_open_file registers a host callback invoked when associated files are
// opened at startup, via second-instance forwarding, or from an OS open event.
pub fn (mut b WebviewBackend) on_open_file(handler OpenFileHandler) {
	key := open_file_backend_key(b)
	mut reg := g_open_file_handlers
	reg.mu.@lock()
	defer { reg.mu.unlock() }
	mut list := reg.handlers[key] or { []OpenFileHandler{} }
	list << handler
	reg.handlers[key] = list
}

// clear_open_file_handlers removes all registered open-file handlers for `b`.
pub fn (mut b WebviewBackend) clear_open_file_handlers() {
	key := open_file_backend_key(b)
	mut reg := g_open_file_handlers
	reg.mu.@lock()
	defer { reg.mu.unlock() }
	reg.handlers.delete(key)
}

// deliver_open_files validates `raw_paths`, mints a scoped read-only
// `capabilities.DynamicGrant` (`GrantMode.read`, `native_path: true`) for each
// path, notifies registered host `on_open_file` callbacks, and broadcasts
// `app:open_file` to open webviews.
pub fn (mut b WebviewBackend) deliver_open_files(raw_paths []string, source string) !OpenFilePayload {
	if raw_paths.len == 0 {
		return OpenFilePayload{
			source: source
		}
	}
	mut paths := []string{cap: raw_paths.len}
	mut grant_ids := []string{cap: raw_paths.len}
	for raw in raw_paths {
		cleaned := webview.normalize_open_file_path(raw)!
		grant := b.grants.grant(capabilities.GrantRequest{
			path:        cleaned
			mode:        .read
			native_path: true
		})!
		paths << grant.path
		grant_ids << grant.id
	}
	eff_source := if source.trim_space() != '' { source.trim_space() } else { 'os_event' }
	payload := OpenFilePayload{
		paths:     paths
		grant_ids: grant_ids
		source:    eff_source
	}
	key := open_file_backend_key(b)
	mut reg := g_open_file_handlers
	reg.mu.@lock()
	handlers := (reg.handlers[key] or { []OpenFileHandler{} }).clone()
	reg.mu.unlock()
	for h in handlers {
		h(payload)
	}
	payload_json := encode_open_file_payload_json(payload)
	b.emit_all(open_file_bridge_event, payload_json) or {}
	return payload
}

// process_startup_open_files inspects `args` (or `os.args[1..]` when `args` is
// empty) against `filter` and delivers any opened files with minted read grants.
pub fn (mut b WebviewBackend) process_startup_open_files(args []string, filter webview.OpenFileFilter) !OpenFilePayload {
	matched := if args.len > 0 {
		filter.from_args(args)!
	} else {
		filter.startup_open_files()!
	}
	if matched.len == 0 {
		return OpenFilePayload{
			source: 'startup'
		}
	}
	return b.deliver_open_files(matched, 'startup')!
}

// poll_open_file_listener drains any pending second-instance open-file events
// from `listener` and delivers each batch with minted read grants.
pub fn (mut b WebviewBackend) poll_open_file_listener(mut listener webview.OpenFileListener) !OpenFilePayload {
	mut batch := []string{}
	for {
		ev := listener.take() or { break }
		if ev.kind == .received && ev.path != '' {
			batch << ev.path
		}
	}
	if batch.len == 0 {
		return OpenFilePayload{
			source: 'second_instance'
		}
	}
	return b.deliver_open_files(batch, 'second_instance')!
}

// poll_open_file_inbox drains pending macOS `kAEOpenDocuments` events from
// `inbox` and delivers them with minted read grants.
pub fn (mut b WebviewBackend) poll_open_file_inbox(inbox webview.OpenFileInbox, filter webview.OpenFileFilter) !OpenFilePayload {
	mut batch := []string{}
	for {
		ev := inbox.take_event(filter) or { break }
		if ev.kind == .received && ev.path != '' {
			batch << ev.path
		}
	}
	if batch.len == 0 {
		return OpenFilePayload{
			source: 'os_event'
		}
	}
	return b.deliver_open_files(batch, 'os_event')!
}

fn encode_open_file_payload_json(p OpenFilePayload) string {
	mut path_items := []json2.Any{cap: p.paths.len}
	for item in p.paths {
		path_items << json2.Any(item)
	}
	mut grant_items := []json2.Any{cap: p.grant_ids.len}
	for item in p.grant_ids {
		grant_items << json2.Any(item)
	}
	obj := {
		'paths':     json2.Any(path_items)
		'grant_ids': json2.Any(grant_items)
		'source':    json2.Any(p.source)
	}
	return json2.encode(obj)
}
