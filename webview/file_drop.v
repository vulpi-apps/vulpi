// Native host-owned file drop inboxes and integrated main-webview DnD events.
module webview

import vulpi.capabilities
import x.json2

// file_drop_event is the bridge event emitted on main-webview OS file drags.
pub const file_drop_event = 'file_drop:event'

$if linux {
	fn C.vulpi_linux_set_dragged_paths(paths &&char, count i32)
	fn C.vulpi_linux_clear_dragged_paths()
}

// FileDropEventKind identifies the phase of a native OS file drag-and-drop.
pub enum FileDropEventKind {
	enter
	over
	drop
	leave
}

// file_drop_kind_name returns the canonical lowercase wire phase name.
pub fn file_drop_kind_name(kind FileDropEventKind) string {
	return match kind {
		.enter { 'enter' }
		.over { 'over' }
		.drop { 'drop' }
		.leave { 'leave' }
	}
}

// FileDropEvent describes a native OS file drag transition inside a webview.
pub struct FileDropEvent {
pub:
	// kind is the drag phase (`enter`, `over`, `drop`, or `leave`).
	kind FileDropEventKind
	// paths lists dropped or dragged local filesystem paths.
	paths []string
	// x is the horizontal logical coordinate relative to the webview content area.
	x f64
	// y is the vertical logical coordinate relative to the webview content area.
	y f64
	// overflow_count records how many extra paths were omitted if the safety cap was hit (`DESK-5`).
	overflow_count int
}

// FileDropEventPayload is the JSON-serializable wire representation of `FileDropEvent`.
struct FileDropEventPayload {
	kind           string
	paths          []string
	x              f64
	y              f64
	overflow_count int
}

// FileDropCallback receives native main-webview drag-and-drop transitions.
pub type FileDropCallback = fn (event FileDropEvent)

// FileDropHost is an optional sub-interface implemented by webviews that
// deliver native drag-and-drop transitions directly to host callbacks.
pub interface FileDropHost {
mut:
	// on_file_drop registers `cb` for main-webview OS drag-and-drop events.
	on_file_drop(cb FileDropCallback)
}

// file_drop_event_json encodes `event` as canonical JSON.
pub fn file_drop_event_json(event FileDropEvent) string {
	return json2.encode(FileDropEventPayload{
		kind:           file_drop_kind_name(event.kind)
		paths:          event.paths
		x:              event.x
		y:              event.y
		overflow_count: event.overflow_count
	})
}

// bridge_file_drop_script builds the safe `window.__vulpi__.emit` call for `event`.
pub fn bridge_file_drop_script(event FileDropEvent) string {
	return bridge_emit_script(file_drop_event, file_drop_event_json(event))
}

// dragged_file_paths inspects the current OS drag pasteboard (`NSPasteboardNameDrag`
// on macOS) and returns valid local file URL paths when an OS drag is active.
pub fn dragged_file_paths() []string {
	$if linux || darwin || windows {
		return native_dragged_file_paths()
	} $else {
		return []string{}
	}
}

// grant_dropped_paths issues dynamic filesystem grants for host-delivered
// dropped paths (`.dir` for directories, `.read` for files) inside `grants`.
pub fn grant_dropped_paths(mut grants capabilities.GrantRegistry, paths []string, webview_id string, persistent bool) ![]capabilities.DynamicGrant {
	return grants.grant_dropped_paths(paths, webview_id, persistent)
}

// set_file_drop_handler registers `cb` on `view` if `view` implements `FileDropHost`.
pub fn set_file_drop_handler(mut view WebView, cb FileDropCallback) ! {
	if mut view is FileDropHost {
		view.on_file_drop(cb)
		return
	}
	return unsupported_error('file drop host')
}

// emit_file_drop_event notifies `ctx.file_drop_cb` and pushes `file_drop:event`
// to JS listeners when the bridge is enabled.
fn emit_file_drop_event(ctx &BridgeContext, event FileDropEvent) {
	if ctx == unsafe { nil } || ctx.native_closed {
		return
	}
	$if linux {
		match event.kind {
			.enter, .over {
				if event.paths.len > 0 {
					mut c_ptrs := []&char{cap: event.paths.len}
					for p in event.paths {
						c_ptrs << &char(p.str)
					}
					unsafe {
						C.vulpi_linux_set_dragged_paths(&&char(c_ptrs.data), i32(c_ptrs.len))
					}
				}
			}
			.drop, .leave {
				C.vulpi_linux_clear_dragged_paths()
			}
		}
	}
	if ctx.file_drop_cb != unsafe { nil } {
		ctx.file_drop_cb(event)
	}
	if !ctx.enabled || ctx.view == unsafe { nil } || ctx.eval_script_fn == unsafe { nil } {
		return
	}
	script := bridge_file_drop_script(event)
	ctx.eval_script_fn(ctx.view, script)
}

// FileDropZone owns one native file-drop panel. Do not copy it.
pub struct FileDropZone {
mut:
	handle voidptr
}

// FileDrop describes a pending user-dropped local filesystem path.
pub struct FileDrop {
pub:
	// found is true when an item was available.
	found bool
	// path is an untrusted local path supplied by the desktop.
	path string
}

// open_file_drop_zone opens a separate native file-drop panel on the
// UI thread. The host must keep the GUI event loop running. No file
// is read or granted to web content by the panel.
pub fn open_file_drop_zone(title string) !FileDropZone {
	assert_main_thread()!
	validate_drop_title(title)!
	$if linux || darwin || windows {
		return native_file_drop_open(title)
	} $else {
		return unsupported_error('file drop')
	}
}

fn validate_drop_title(title string) ! {
	if title.trim_space() == '' || title.len > 256 || title.contains('\0') {
		return error('file drop: invalid panel title')
	}
}

// take consumes one pending path. Empty queues return found=false.
// The host must independently authorize and validate filesystem access.
pub fn (zone FileDropZone) take() !FileDrop {
	assert_main_thread()!
	if zone.handle == unsafe { nil } {
		return error('file drop: panel is closed')
	}
	$if linux || darwin || windows {
		return native_file_drop_take(zone.handle)
	} $else {
		return unsupported_error('file drop')
	}
}

// overflow_count returns how many dropped paths exceeded the safety limit (`DESK-5`).
pub fn (zone FileDropZone) overflow_count() int {
	if zone.handle == unsafe { nil } {
		return 0
	}
	$if linux || darwin || windows {
		return native_file_drop_overflow_count(zone.handle)
	} $else {
		return 0
	}
}

// close discards queued paths and destroys the native panel. Idempotent;
// call on the UI thread.
pub fn (mut zone FileDropZone) close() {
	if zone.handle == unsafe { nil } {
		return
	}
	$if linux || darwin || windows {
		native_file_drop_close(zone.handle)
	}
	zone.handle = unsafe { nil }
}
