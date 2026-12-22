module main

import time

#flag -I @DIR
#include "watch_linux_native.h"

fn C.vulpi_inotify_open() i32
fn C.vulpi_inotify_add(fd i32, path &char) i32
fn C.vulpi_inotify_wait(fd i32, timeout_ms i32) i32
fn C.vulpi_inotify_close(fd i32)

struct DevDirWatcher {
mut:
	fd           i32 = -1
	watched_dirs map[string]bool
}

fn new_dev_dir_watcher(project_dir string, watch_paths []string, watch_ignore []string) DevDirWatcher {
	fd := C.vulpi_inotify_open()
	mut w := DevDirWatcher{
		fd:           fd
		watched_dirs: map[string]bool{}
	}
	if fd >= 0 {
		w.refresh_dirs(project_dir, watch_paths, watch_ignore)
	}
	return w
}

fn (mut w DevDirWatcher) refresh_dirs(project_dir string, watch_paths []string, watch_ignore []string) {
	if w.fd < 0 {
		return
	}
	dirs := collect_watch_dirs(project_dir, watch_paths, watch_ignore)
	for d in dirs {
		if d !in w.watched_dirs {
			if C.vulpi_inotify_add(w.fd, &char(d.str)) >= 0 {
				w.watched_dirs[d] = true
			}
		}
	}
}

fn (mut w DevDirWatcher) wait_tick(timeout_ms int) bool {
	if w.fd < 0 {
		time.sleep(time.millisecond * timeout_ms)
		return false
	}
	rc := C.vulpi_inotify_wait(w.fd, i32(timeout_ms))
	if rc < 0 {
		time.sleep(time.millisecond * timeout_ms)
		return false
	}
	return rc > 0
}

fn (mut w DevDirWatcher) close() {
	if w.fd >= 0 {
		C.vulpi_inotify_close(w.fd)
		w.fd = -1
	}
}
