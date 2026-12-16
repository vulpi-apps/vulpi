# WebView Engine Version Gate

Vulpi ships no browser engine. It renders with the engine the operating system
provides: WebKitGTK 4.1 on Linux, WKWebView on macOS, and the WebView2 runtime on
Windows. The security patch level of that engine is therefore decided by the end
user's distribution or OS, not by the app. Distributions that package an old
WebKitGTK can lag months behind upstream security advisories.

The `webview` module reads the engine version at startup, exposes it to the app,
and enforces a configurable minimum with a policy.

## API

```v ignore
import vulpi.webview

// Inspect the engine (safe before `create`, needs no display).
info := webview.engine_info()
if info.detected {
	println('${info.version.engine} ${info.version.raw}')
}

// Enforce a minimum.
view := webview.create(
	url:                'vulpi://app/index.html'
	min_engine_version: '2.54.3'
	engine_policy:      .block_remote
)!
```

| Config field | Default | Meaning |
| --- | --- | --- |
| `min_engine_version` | `''` (platform default floor) | Dotted minimum version. `0` disables the check. |
| `engine_policy` | `.warn` | Action when the engine is older than the minimum. |

| Policy | Behavior when the engine is below the minimum |
| --- | --- |
| `.warn` | Print a warning to stderr and continue. |
| `.block_remote` | Local content keeps working; remote navigation and popups are disabled; a remote initial `url` fails `create` with `EngineTooOldError`. |
| `.refuse` | `create` fails with `EngineTooOldError` before any native window is created. |

A malformed `min_engine_version` fails `Config.validate` with
`InvalidConfigError`.

## Detection per platform

| Platform | Source | Version compared |
| --- | --- | --- |
| Linux | `webkit_get_major/minor/micro_version` of the loaded runtime library | WebKitGTK `major.minor.micro` |
| Windows | `GetAvailableCoreWebView2BrowserVersionString` | WebView2 runtime `a.b.c.d` |
| macOS | `NSProcessInfo` OS version (WKWebView is updated with the OS) | macOS `major.minor.patch` |
| Android, iOS, other | not available | not checked; `engine_info().detected` is false |

When the version cannot be detected, no policy is applied. Apps that require a
guarantee should treat `detected == false` as they see fit.

## Default floors

| Engine | Default minimum |
| --- | --- |
| WebKitGTK | `2.44.0` |
| WebView2 | `120.0.0.0` |
| macOS (WKWebView) | `12.0.0` |

The defaults are intentionally conservative so that the default `.warn` policy
flags clearly unmaintained engines without stranding mainstream LTS
distributions. They are a floor for warning, not a statement that anything above
them is current. Apps that load remote or untrusted content should set a higher
`min_engine_version` and use `.block_remote` or `.refuse`. For WebKitGTK, track
the upstream WebKitGTK security advisories (`WSA-*`) and raise the minimum to
the release that contains the fixes you depend on (for example `2.54.3`).

## Supported distribution guidance

- Prefer distributions that ship current WebKitGTK security updates for the
  `webkit2gtk-4.1` package, and keep the system updated. Check what a target
  distribution ships with `pkg-config --modversion webkit2gtk-4.1`.
- Bundled-content apps (only `vulpi://` and loopback) have a smaller exposure
  and can keep the default `.warn`.
- Apps that render remote content should require a recent WebKitGTK and choose
  `.block_remote` or `.refuse`, and document the supported distribution releases
  for their users.
- Windows uses the evergreen WebView2 runtime, which updates itself; the gate
  mainly catches machines where updates are disabled.
- On macOS keep the OS on a supported release.

## Testing

`webview/engine_version_test.v` covers version parsing and ordering, the default
floors, every policy outcome, config validation, and the live probe on Linux.
