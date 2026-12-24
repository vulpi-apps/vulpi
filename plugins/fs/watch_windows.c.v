// Windows ReadDirectoryChangesW backend for `vulpi.plugins.fs` (`#275`).
module fs

import os
import time

#include "@VMODROOT/fs/watch_windows_native.h"

struct C.VulpiWinWatchEvent {
	kind     i32
	rel_path [1024]u8
}

fn C.vulpi_win_watch_open(dir_w &u16, recursive i32) voidptr
fn C.vulpi_win_watch_signal_stop(handle voidptr)
fn C.vulpi_win_watch_poll(handle voidptr, timeout_ms i32, out &C.VulpiWinWatchEvent, max_events i32) i32
fn C.vulpi_win_watch_close(handle voidptr)

fn win_kind_from_int(k i32) WatchEventKind {
	return match k {
		0 { WatchEventKind.create }
		1 { WatchEventKind.modify }
		2 { WatchEventKind.rename }
		else { WatchEventKind.delete }
	}
}

fn platform_watch_signal_stop(native voidptr) {
	if native != unsafe { nil } {
		C.vulpi_win_watch_signal_stop(native)
	}
}

fn platform_start_watch(mut w Watcher, watch_dir string, resolved_root string, target_rel string, is_file bool, recursive bool) ! {
	handle := C.vulpi_win_watch_open(watch_dir.to_wide(), if recursive { i32(1) } else { i32(0) })
	if handle == unsafe { nil } {
		return error('vulpi.plugins.fs: ReadDirectoryChangesW open failed for "${watch_dir}"')
	}
	w.native = handle

	spawn fn [mut w, handle, watch_dir, resolved_root, target_rel, is_file, recursive] () {
		defer {
			C.vulpi_win_watch_close(handle)
			w.done_ch <- true
		}
		mut debouncer := WatchDebouncer{}
		mut batch := []C.VulpiWinWatchEvent{len: 64}
		for !w.is_stopped() {
			poll_ms := if w.delay_ms > 0 && w.delay_ms < 50 { w.delay_ms } else { 50 }
			count := C.vulpi_win_watch_poll(handle, i32(poll_ms), batch.data, i32(batch.len))
			if count == -2 || count < 0 {
				break
			}
			now_ms := time.now().unix_milli()
			for i := 0; i < count; i++ {
				ev := batch[i]
				sub := unsafe { cstring_to_vstring(&char(&ev.rel_path[0])) }
				full_path := os.join_path(watch_dir, sub)
				kind := win_kind_from_int(ev.kind)
				rel := sanitize_watch_event_path(resolved_root, target_rel, is_file,
					recursive, full_path) or { continue }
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
		}
	}()
}
