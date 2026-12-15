// Backend stub for platforms without a webview backend.
//
// Platforms other than Linux, macOS, Windows, Android, and iOS have
// no system webview binding. Every entry point returns an explicit
// UnsupportedError instead of failing to link or crashing, so callers
// get one typed, testable error path.
module webview

$if !linux && !darwin && !windows && !android && !ios {
	// create_backend returns UnsupportedError on platforms with no backend.
	fn create_backend(cfg Config) !WebView {
		_ := cfg
		return unsupported_error($if linux { 'linux' } $else $if darwin { 'darwin' } $else $if windows { 'windows' } $else $if android { 'android' } $else $if ios { 'ios' } $else { 'unknown' })
	}
}
