# System tray and background applications

Vulpi can keep a desktop WebView alive when its window is closed, expose
native Show and Quit actions, and restore the same window without
recreating the WebView. This behavior is opt-in: ordinary applications
keep their existing lifecycle. The tray is not exposed to web IPC.

## Quick start

```v ignore
import vulpi.webview

fn main() {
	mut view := webview.create(title: 'Vulpi Tray', url: 'about:blank') or { panic(err) }
	webview.run_with_tray(mut view, tooltip: 'Vulpi Tray') or { panic(err) }
}
```

Use the [complete example](../examples/tray/main.v), which also cleans up
the view on tray setup failure:

```sh
v run examples/tray/
```

On Windows, first build the WebView2 C++ shim against the SDK pinned in
the [CI workflow](../.github/workflows/ci.yml), and put WebView2Loader.dll
beside the executable. Use `v -cc gcc` when compiling on Windows.

## API

V's trailing-struct argument syntax lets callers omit the configuration
type and braces. Omitted fields use their defaults.

```v ignore
mut view := webview.create(title: 'My app', url: 'https://example.com') or { panic(err) }
webview.run_with_tray(mut view, tooltip: 'My app') or { panic(err) }
```

| `webview.create` option | Default | Meaning                                        |
|-------------------------|---------|------------------------------------------------|
| title                   | Vulpi   | Initial native window title                    |
| url                     | Empty   | Initial URL; use about:blank for an empty page |
| width                   | 1024    | Initial width, 1–16384 pixels                  |
| height                  | 768     | Initial height, 1–16384 pixels                 |
| debug                   | false   | Developer tools where supported                |

| `webview.run_with_tray` option | Default                  | Meaning                                                          |
|--------------------------------|--------------------------|------------------------------------------------------------------|
| id                             | vulpi                    | Tray item identifier (StatusNotifierItem Id on Linux)            |
| icon_name                      | application-x-executable | Native icon name (not a file path)                               |
| icon_png                       | empty                    | Optional PNG bytes for custom app tray icon (falls back to name) |
| tooltip                        | Vulpi                    | Native hover text                                                |
| menu                           | empty (Show + Quit)      | Custom `[]TrayMenuItem` entries (action, separator, label)       |
| on_action                      | nil                      | Callback `fn (id string)` invoked when custom actions are clicked|
| close_to_tray                  | true                     | Hide window to tray on close when a tray host is active          |

Live tray controls (safe to call from any thread while `run_with_tray` is active):
`webview.tray_set_menu(items)`, `webview.tray_set_tooltip(text)`,
`webview.tray_set_close_to_tray(enabled)`, `webview.tray_show_window()`,
`webview.tray_hide_window()`, `webview.tray_toggle_window()`,
`webview.tray_quit()`, and `webview.tray_is_active()`.

`create()` and `run_with_tray(mut view)` use the default configurations.
Passing a `webview.Config` or `webview.TrayConfig` value explicitly is
also supported, including existing callers. The URL scheme validation,
window bounds, and other configuration checks are unchanged.

### Lifecycle and ownership

- Create the view and attach any application bridge before entering the
  tray loop. All these operations run on the main thread.
- `run_with_tray` blocks until Quit or normal window close. Closing the
  window hides it only while the native backend has a usable tray.
- Show restores the same WebView; window state and attached bridge are
  retained. On Linux, losing the host restores a hidden window.
- On successful return, the function has closed the view and released
  the tray. On setup error, the caller still owns the view; use the
  backend's `close()` as in the complete example.
- No service installation, autostart, daemon or background OS permission
  is implied. The process only lives until the user quits it.
- No new commands are registered in the IPC router and no capabilities
  are granted to web content.

### Errors

`InvalidConfigError` is returned for malformed configuration (for
example an empty icon name, a file path or a NUL byte).
`BackendError` covers an unusable icon, closed view, or failed native
setup. `UnsupportedError` is returned for unsupported backends.
A missing Linux tray host is not a setup error: closing the window exits
normally. A missing Wayland session bus is a setup error.

## Platform support

| Platform      | Implementation                                 | Session requirements                                    |
|---------------|------------------------------------------------|---------------------------------------------------------|
| Linux X11     | GTK 3 GtkStatusIcon                            | XEmbed notification area                                |
| Linux Wayland | StatusNotifierItem and dbusmenu over GIO D-Bus | Session bus and registered watcher/host                 |
| macOS         | NSStatusItem and NSMenu                        | macOS 11+ graphical session                             |
| Windows       | Shell_NotifyIconW and Win32 popup menu         | Explorer notification area, WebView2 runtime and loader |

`platform.supports(.tray)` reports framework platform support, not the
presence of a working tray host in the current session.

Linux accepts GTK theme icon names. Wayland uses the same themed icon
and a pixmap representation; KDE Plasma and GNOME with a compatible
extension can provide the required host. GTK chooses the backend based
on the actual display type. X11-only StatusNotifierItem panels without
XEmbed are not covered. Allow the Wayland watcher to confirm registration
before closing the window to tray.

On macOS, use an SF Symbol or NSImage name. The default is mapped to
`app.fill`. Show and Quit are available from the menu-bar item's menu.
On Windows, supported names are `application-x-executable`,
`dialog-information`, `dialog-warning` and `dialog-error`; these use
stock system icons. Long Windows tooltips are truncated to the native
limit. The Windows backend attempts to re-register the icon after an
Explorer restart and restores the window if a usable tray is lost.

## Verification

See the [example acceptance checklist](../examples/tray/README.md) for
manual hide/restore, host-loss and Quit tests, and [STATUS.md](../STATUS.md)
for maturity. Source implementation and headless tests do not establish
live GUI compatibility; real-session verification is still required.
