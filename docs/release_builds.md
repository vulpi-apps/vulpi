# Release Builds and Developer Tools

Developer tools (the WebKitGTK inspector, the WKWebView inspector, and WebView2 DevTools) must
never be reachable in a shipped binary. A runtime flag alone is not enough: an application that
passes `debug: true` in `webview.Config`, or exposes a flag or command that does, would otherwise
ship a working inspector.

Vulpi therefore enforces this at compile time.

## What counts as a release build

A binary is a release build when it is compiled with either of:

- `v -prod ...`
- `v -d vulpi_release ...`

`vulpi build` (profile `release`, the default) passes both `-prod` and `-d vulpi_release`, as do
the mobile release build plans. `vulpi dev` and `--profile dev|debug` builds do neither.

## What changes in a release build

| Layer                       | Behavior                                                                                      |
|:----------------------------|:----------------------------------------------------------------------------------------------|
| `webview.Config.debug`      | Ignored. `webview.effective_debug(requested)` always returns `false`.                          |
| `WebView.open_devtools()`   | Returns an error (`developer tools are disabled in release builds`) on every backend.          |
| `webview.dev_serve_dir`, `dev_watch_dir` | Return an error (`dev reload is disabled in release builds`); see [dev_reload.md](dev_reload.md). |
| Linux shim (C)              | `vulpi_gtk_open_devtools` compiled to a no-op; developer extras are never enabled.             |
| macOS shim (Objective-C)    | `developerExtrasEnabled` / `inspectable` are never set, and `open_devtools` is a no-op.        |
| Windows shim (C++)          | `AreDevToolsEnabled` is set to `FALSE` explicitly (WebView2 enables it by default).            |

The native shims are compiled with `-DVULPI_RELEASE=1` (set by `webview/release_build.v` whenever
`-prod` or `-d vulpi_release` is active), so the inspector calls are removed from the compiled
code rather than merely skipped at runtime.

## Notes

- `webview.release_build()` and `webview.devtools_allowed()` let applications query the mode, for
  example to hide a "Developer tools" menu entry.
- If you build with plain `v` instead of `vulpi build`, pass `-prod` or `-d vulpi_release` for
  anything you distribute.
- The WebDriver automation flag also enables the inspector in development builds; in release
  builds it no longer does.
