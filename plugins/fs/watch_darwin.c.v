// macOS FSEvents backend for `vulpi.plugins.fs` (`#275`).
module fs

import time

#flag darwin -framework CoreServices
#include "@VMODROOT/fs/watch_darwin_native.h"

fn C.vulpi_darwin_watch_start(path &char) voidptr
fn C.vulpi_darwin_watch_pop(handle voidptr, out_kind &i32, out_path &char, out_path_len i32) i32
fn C.vulpi_darwin_watch_stop(handle voidptr)

fn darwin_kind_from_int(k i32) WatchEventKind {
	return match k {
		0 { WatchEventKind.create }
		1 { WatchEventKind.modify }
		2 { WatchEventKind.rename }
		else { WatchEventKind.delete }
	}
}

fn platform_watch_signal_stop(_native voidptr) {}

fn platform_start_watch(mut w Watcher, watch_dir string, resolved_root string, target_rel string, is_file bool, recursive bool) ! {
	handle := C.vulpi_darwin_watch_start(&char(watch_dir.str))
	if handle == unsafe { nil } {
		return error('vulpi.plugins.fs: FSEvents start failed for "${watch_dir}"')
	}
	w.native = handle

	spawn fn [mut w, handle, resolved_root, target_rel, is_file, recursive] () {
		defer {
			C.vulpi_darwin_watch_stop(handle)
			w.done_ch <- true
		}
		mut debouncer := WatchDebouncer{}
		mut path_buf := []u8{len: 1024}
		for !w.is_stopped() {
			mut got_any := false
			now_ms := time.now().unix_milli()
			for {
				mut kind_int := i32(0)
				if C.vulpi_darwin_watch_pop(handle, &kind_int, &char(path_buf.data),
					i32(path_buf.len)) == 0 {
					break
				}
				got_any = true
				raw_path := unsafe { cstring_to_vstring(&char(path_buf.data)) }
				kind := darwin_kind_from_int(kind_int)
				rel := sanitize_watch_event_path(resolved_root, target_rel, is_file,
					recursive, raw_path) or { continue }
				if w.delay_ms <= 0 {
					w.on_event(WatchEvent{
						watch_id:     w.id
						kind:         kind
						paths:        [rel]
						timestamp_ms: now_ms
					})
				} else {
					debouncer.push(rel, kind, now_ms)
				}
			}
			if w.delay_ms > 0 && debouncer.pending.len > 0
				&& (now_ms - debouncer.last_event_ms) >= i64(w.delay_ms) {
				debouncer.flush(w.id, now_ms, w.on_event)
			}
			if !got_any {
				time.sleep(25 * time.millisecond)
			}
		}
	}()
}
