module main

import time

struct DevDirWatcher {}

fn new_dev_dir_watcher(_project_dir string, _watch_paths []string, _watch_ignore []string) DevDirWatcher {
	return DevDirWatcher{}
}

fn (mut _w DevDirWatcher) refresh_dirs(_project_dir string, _watch_paths []string, _watch_ignore []string) {}

fn (mut _w DevDirWatcher) wait_tick(timeout_ms int) bool {
	time.sleep(time.millisecond * timeout_ms)
	return true
}

fn (mut _w DevDirWatcher) close() {}
