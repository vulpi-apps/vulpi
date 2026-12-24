// Fallback watcher stub for platforms without native desktop watch APIs.
module fs

$if !linux && !darwin && !windows {
	fn platform_watch_signal_stop(_native voidptr) {}

	fn platform_start_watch(mut _w Watcher, _watch_dir string, _resolved_root string, _target_rel string, _is_file bool, _recursive bool) ! {
		return error('vulpi.plugins.fs: filesystem watching is unsupported on this platform')
	}
}
