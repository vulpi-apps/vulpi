// Linux inotify backend for `vulpi.plugins.fs` (`#275`).
module fs

import os
import time

#include "@VMODROOT/fs/watch_linux_native.h"

struct C.VulpiInotifyEvent {
	wd     i32
	mask   u32
	cookie u32
	name   [512]u8
}

const in_attrib = u32(0x00000004)
const in_close_write = u32(0x00000008)
const in_modify = u32(0x00000002)
const in_moved_from = u32(0x00000040)
const in_moved_to = u32(0x00000080)
const in_create = u32(0x00000100)
const in_delete = u32(0x00000200)
const in_delete_self = u32(0x00000400)
const in_move_self = u32(0x00000800)
const in_isdir = u32(0x40000000)

fn C.vulpi_inotify_init() i32
fn C.vulpi_inotify_add(fd i32, path &char) i32
fn C.vulpi_inotify_rm(fd i32, wd i32) i32
fn C.vulpi_inotify_poll(fd i32, timeout_ms i32) i32
fn C.vulpi_inotify_read_batch(fd i32, out &C.VulpiInotifyEvent, max_events i32) i32

fn inotify_add_tree(ifd i32, dir string, resolved_root string, recursive bool, mut wd_map map[i32]string) {
	if os.is_link(dir) {
		return
	}
	if !is_inside(resolved_existing(dir), resolved_root) {
		return
	}
	wd := C.vulpi_inotify_add(ifd, &char(dir.str))
	if wd < 0 {
		return
	}
	wd_map[wd] = dir
	if !recursive {
		return
	}
	entries := os.ls(dir) or { return }
	for name in entries {
		child := os.join_path(dir, name)
		if os.is_link(child) {
			// Never follow symlinks when registering recursive watches.
			continue
		}
		if os.is_dir(child) {
			inotify_add_tree(ifd, child, resolved_root, true, mut wd_map)
		}
	}
}

fn classify_inotify_mask(mask u32) ?WatchEventKind {
	if (mask & (in_moved_from | in_moved_to | in_move_self)) != 0 {
		return .rename
	}
	if (mask & (in_delete | in_delete_self)) != 0 {
		return .delete
	}
	if (mask & in_create) != 0 {
		return .create
	}
	if (mask & (in_modify | in_close_write | in_attrib)) != 0 {
		return .modify
	}
	return none
}

fn platform_watch_signal_stop(_native voidptr) {}

fn platform_start_watch(mut w Watcher, watch_dir string, resolved_root string, target_rel string, is_file bool, recursive bool) ! {
	ifd := C.vulpi_inotify_init()
	if ifd < 0 {
		return error('vulpi.plugins.fs: inotify_init1 failed: ${os.posix_get_error_msg(int(C.errno))}')
	}
	mut wd_map := map[i32]string{}
	inotify_add_tree(ifd, watch_dir, resolved_root, recursive, mut wd_map)
	if wd_map.len == 0 {
		C.close(ifd)
		return error('vulpi.plugins.fs: inotify_add_watch failed for "${watch_dir}"')
	}

	spawn fn [mut w, ifd, resolved_root, target_rel, is_file, recursive] (initial_wds map[i32]string) {
		mut wd_dirs := initial_wds.clone()
		defer {
			for wd, _ in wd_dirs {
				C.vulpi_inotify_rm(ifd, wd)
			}
			C.close(ifd)
			w.done_ch <- true
		}
		mut debouncer := WatchDebouncer{}
		mut batch := []C.VulpiInotifyEvent{len: 64}
		for !w.is_stopped() {
			poll_ms := if w.delay_ms > 0 && w.delay_ms < 50 { w.delay_ms } else { 50 }
			ready := C.vulpi_inotify_poll(ifd, i32(poll_ms))
			now_ms := time.now().unix_milli()
			if ready > 0 {
				count := C.vulpi_inotify_read_batch(ifd, batch.data, i32(batch.len))
				for i := 0; i < count; i++ {
					ev := batch[i]
					dir := wd_dirs[ev.wd] or { continue }
					name := unsafe { cstring_to_vstring(&char(&ev.name[0])) }
					full_path := if name != '' { os.join_path(dir, name) } else { dir }

					// Dynamically add newly created non-symlink subdirs under recursive watches.
					if recursive && (ev.mask & (in_create | in_moved_to)) != 0
						&& (ev.mask & in_isdir) != 0 && !os.is_link(full_path)
						&& os.is_dir(full_path) {
						inotify_add_tree(ifd, full_path, resolved_root, true, mut wd_dirs)
					}

					kind := classify_inotify_mask(ev.mask) or { continue }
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
			}
			if w.delay_ms > 0 && debouncer.pending.len > 0
				&& (now_ms - debouncer.last_event_ms) >= i64(w.delay_ms) {
				debouncer.flush(w.id, now_ms, w.on_event)
			}
		}
	}(wd_map)
}
