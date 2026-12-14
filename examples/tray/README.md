# Desktop system tray example

This native V example is an opt-in desktop background app, not a service,
autostart entry or web-accessible IPC command. It uses existing system
libraries only. Read the [system tray guide](../../docs/system_tray.md)
for API options, ownership, and troubleshooting.

## Quick start

The example uses V's short trailing-struct syntax:

```v ignore
import vulpi.webview

fn main() {
	mut view := webview.create(title: 'Vulpi Tray', url: 'about:blank') or { panic(err) }
	webview.run_with_tray(mut view, tooltip: 'Vulpi Tray') or { panic(err) }
}
```

The complete [main.v](main.v) also checks platform support and releases
its webview on tray setup errors. From the repository root, in a graphical
desktop session:

```sh
v run examples/tray/
```

On Windows first compile the WebView2 C++ shim and provide WebView2Loader.dll
as described in the Windows webview CI job; build with `v -cc gcc`.

| Platform      | Backend                             | Requirements                                                                                  |
|---------------|-------------------------------------|-----------------------------------------------------------------------------------------------|
| Linux X11     | GTK 3 GtkStatusIcon                 | XEmbed notification area                                                                      |
| Linux Wayland | D-Bus StatusNotifierItem + dbusmenu | Session bus, compatible watcher and host (e.g. KDE Plasma or GNOME with a suitable extension) |
| macOS         | NSStatusItem + NSMenu               | macOS 11+                                                                                     |
| Windows       | Shell_NotifyIconW                   | Explorer notification area                                                                    |

The default icon name selects the application icon on each backend. Linux accepts GTK theme
icon names, macOS accepts SF Symbol or NSImage names, and Windows accepts
application-x-executable, dialog-information, dialog-warning, dialog-error.
Tooltip text on Windows is limited by NOTIFYICONDATAW. A missing or invalid
icon produces BackendError; the caller retains its webview on setup failure.
A Linux session without a registered tray host closes normally instead of
hiding. Wayland tray readiness is confirmed asynchronously by checking the
watcher's registration and host properties. A missing session bus is a setup
error. Linux X11 continues using XEmbed; X11-only StatusNotifierItem panels
without XEmbed are not covered.

## Manual acceptance checklist (not yet executed)

1. Launch and verify the window and native tray icon appear; inspect tooltip.
   On Wayland wait for the StatusNotifierItem host to register the icon.
2. Close via the title-bar button. With a usable tray, the same process and
   webview should stay alive and hidden.
3. Choose Show or activate the tray icon (macOS uses its menu).
   Repeat hide/restore several times; confirm the same webview state.
4. On Linux remove the host while hidden; confirm restoration. Test KDE
   Wayland with a real watcher and a hostless session. On Windows restart
   Explorer and verify the icon reappears or the hidden window restores.
5. Choose Quit from the native menu. Verify process and icon exit.
6. Verify an ordinary app that does not call run_with_tray is unchanged.
7. Verify invalid icon configuration and closed webview return typed errors.
8. Verify Wayland menu properties/layout, Show/Quit clicks and watcher
   replacement with the intended real desktop shell.

The main application explicitly calls `webview.run_with_tray` on the
main thread instead of the ordinary event loop. The tray is not registered
with the IPC router; web content receives no additional native privileges.
Live GUI verification remains pending; see [STATUS.md](../../STATUS.md)
for recorded maturity and evidence.
