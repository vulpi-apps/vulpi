// Development-only page reload for apps that embed their front end.
//
// An app that embeds its HTML/CSS/JS at build time (`$embed_file` plus
// `register_protocol_asset`) has no dev server to reload from: every front
// end edit means a rebuild. These helpers serve the page straight from its
// source folder instead, re-read on every request, and tell the app when a
// file there changes so it can reload the page. They are refused in release
// builds (`-prod` or `-d vulpi_release`, see `release_build`), so a shipped
// binary never reads its front end from disk.
//
// Typical use, in a debug build only:
//
//	webview.dev_serve_dir(webview.DevReloadOptions{ root: 'ui' })!
//	mut watcher := webview.dev_watch_dir(webview.DevReloadOptions{ root: 'ui' }, fn () {
//		webview.dispatch_main(fn () { view.eval('location.reload()') or {} }) or {}
//	})!
//	// ... and on shutdown:
//	watcher.stop()
module webview

import hash
import os
import sync.stdatomic
import time

// DevReloadOptions configures `dev_serve_dir` and `dev_watch_dir`.
pub struct DevReloadOptions {
pub:
	// root is the folder served as the root of `vulpi://app/`.
	root string
	// skip lists path prefixes, relative to `root` with `/` separators,
	// that are neither served nor watched (a `tests/` folder, say).
	skip []string
	// interval is how often `dev_watch_dir` checks the folder.
	interval time.Duration = 250 * time.millisecond
}

// DevReloadChangeFn is called by `dev_watch_dir` on its own thread after a
// file under the root changed. Touch a WebView only through `dispatch_main`.
pub type DevReloadChangeFn = fn ()

fn dev_reload_check(opts DevReloadOptions) ! {
	if release_build() {
		return BackendError{
			message: 'webview: dev reload is disabled in release builds'
		}
	}
	if !os.is_dir(opts.root) {
		return InvalidConfigError{
			message: 'webview: dev reload root "${opts.root}" is not a directory'
		}
	}
}

// dev_reload_files lists the files under `opts.root`, as sorted paths
// relative to it with `/` separators, leaving out the `skip` prefixes.
pub fn dev_reload_files(opts DevReloadOptions) []string {
	root := os.real_path(opts.root)
	mut found := []string{}
	os.walk_with_context(root, &found, fn (mut found []string, path string) {
		found << path
	})
	mut files := []string{}
	for path in found {
		if !os.is_file(path) {
			continue
		}
		rel := path.all_after(root).trim_left('/\\').replace('\\', '/')
		if opts.skip.any(rel.starts_with(it)) {
			continue
		}
		files << rel
	}
	files.sort()
	return files
}

// dev_reload_fingerprint hashes every served file's path and contents, so
// an edit that keeps the size or lands within the same second still counts.
pub fn dev_reload_fingerprint(opts DevReloadOptions) u64 {
	root := os.real_path(opts.root)
	mut sum := u64(0)
	for rel in dev_reload_files(opts) {
		text := os.read_file(os.join_path(root, rel)) or { '' }
		sum = hash.sum64_string(text, hash.sum64_string(rel, sum))
	}
	return sum
}

// serve_dir_from_disk registers every file under `opts.root` on `r` as a
// disk-backed asset, read again on every request, and returns the paths
// it registered. Refused in release builds.
pub fn (mut r ProtocolRegistry) serve_dir_from_disk(opts DevReloadOptions) ![]string {
	dev_reload_check(opts)!
	root := os.real_path(opts.root)
	files := dev_reload_files(opts)
	for rel in files {
		r.register_file_asset(rel, os.join_path(root, rel), '')!
	}
	return files
}

// dev_serve_dir is `serve_dir_from_disk` on the default protocol registry.
pub fn dev_serve_dir(opts DevReloadOptions) ![]string {
	mut reg := default_protocol_registry()
	return reg.serve_dir_from_disk(opts)
}

// DevReloadWatcher is the handle `dev_watch_dir` returns.
@[heap]
pub struct DevReloadWatcher {
	stopped &stdatomic.AtomicVal[bool] = stdatomic.new_atomic(false)
mut:
	worker thread
}

// stop ends the watch and waits for its thread, which notices within one
// interval. `on_change` is not called after `stop` returns. Do not call
// `stop` from inside `on_change`: it waits for the thread running it.
pub fn (mut w DevReloadWatcher) stop() {
	if w.stopped.load() {
		return
	}
	w.stopped.store(true)
	w.worker.wait()
}

// dev_watch_dir starts a thread that checks `opts.root` every
// `opts.interval` and calls `on_change` after its files change. A file
// added since `dev_serve_dir` is registered on the default registry
// before `on_change` runs, so a reload can load it. Refused in release
// builds.
pub fn dev_watch_dir(opts DevReloadOptions, on_change DevReloadChangeFn) !&DevReloadWatcher {
	return default_protocol_registry().watch_dir_from_disk(opts, on_change)
}

// watch_dir_from_disk is `dev_watch_dir` registering new files on `r`.
pub fn (mut r ProtocolRegistry) watch_dir_from_disk(opts DevReloadOptions, on_change DevReloadChangeFn) !&DevReloadWatcher {
	dev_reload_check(opts)!
	if on_change == unsafe { nil } {
		return InvalidConfigError{
			message: 'webview: dev_watch_dir requires a non-nil callback'
		}
	}
	mut watcher := &DevReloadWatcher{}
	// The baseline is taken before returning, so an edit made right after
	// this call is always seen as a change.
	baseline := dev_reload_fingerprint(opts)
	watcher.worker = spawn dev_reload_watch(opts, on_change, r, watcher.stopped, baseline)
	return watcher
}

fn dev_reload_watch(opts DevReloadOptions, on_change DevReloadChangeFn, reg &ProtocolRegistry, stopped &stdatomic.AtomicVal[bool], baseline u64) {
	mut registry := unsafe { reg }
	mut last := baseline
	for !stopped.load() {
		time.sleep(opts.interval)
		if stopped.load() {
			return
		}
		now := dev_reload_fingerprint(opts)
		if now == last {
			continue
		}
		last = now
		registry.serve_dir_from_disk(opts) or {}
		on_change()
	}
}
