// Compile-time release guard for WebView developer tooling.
//
// Developer tools (the WebKit/WebView2 inspector) must never be reachable in
// a shipped binary, regardless of what the application passes in `Config.debug`
// or which commands it exposes. A build is a "release build" when it is
// compiled with `v -prod` or with `-d vulpi_release`. In a release build:
//
//   - `Config.debug` is ignored (see `effective_debug`),
//   - `open_devtools()` returns an error (see `devtools_allowed`),
//   - the native shims are compiled with `VULPI_RELEASE` defined, which
//     removes every developer-extras / inspector call from the C/ObjC/C++
//     sources, so the capability cannot be re-enabled at runtime.
module webview

$if prod || vulpi_release ? {
	#flag -DVULPI_RELEASE=1
}

// release_build reports whether this binary was compiled as a release build
// (`-prod` or `-d vulpi_release`).
pub fn release_build() bool {
	$if prod || vulpi_release ? {
		return true
	}
	return false
}

// devtools_allowed reports whether developer tools may be enabled at all.
// It is always false in a release build.
pub fn devtools_allowed() bool {
	return !release_build()
}

// effective_debug returns the debug setting that backends must apply:
// the requested value in development builds, always false in release builds.
pub fn effective_debug(requested bool) bool {
	return requested && devtools_allowed()
}

// devtools_disabled_error is returned by `open_devtools` in release builds.
fn devtools_disabled_error() IError {
	return BackendError{
		message: 'webview: developer tools are disabled in release builds'
	}
}
