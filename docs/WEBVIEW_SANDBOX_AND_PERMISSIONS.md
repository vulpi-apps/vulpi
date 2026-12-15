# WebView Sandbox and Permission Handling

This page covers two Linux (WebKitGTK) hardening controls in `vulpi.webview`:
the web process sandbox check and the deny-by-default web permission handler.

## Web process sandbox

WebKitGTK confines its web processes with bubblewrap (`bwrap`) and Linux user
namespaces. That confinement is what limits the damage of a renderer exploit.

The sandbox is off when any of these is true:

- the `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS` environment variable is set (to
  anything other than `0`);
- `bwrap` is not installed or not on `PATH`;
- `bwrap` cannot create a user namespace (for example unprivileged user
  namespaces are disabled by the kernel or by a security policy).

### Detecting it

```v ignore
import vulpi.webview

status := webview.sandbox_status()
if !status.is_enabled() {
	eprintln(status.summary())
}
```

`webview.create` also logs a warning to stderr whenever the sandbox is
disabled. `SandboxStatus.state` is `enabled`, `disabled`, or `not_applicable`
(macOS and Windows, where the system engine is always sandboxed). `reasons`
lists every condition found.

### Refusing to start

Set `require_sandbox: true` to make `webview.create` return a `SandboxError`
instead of opening a window with an unconfined renderer:

```v ignore
wv := webview.create(webview.Config{
	url:             'vulpi://app/index.html'
	require_sandbox: true
})!
```

Use this for any application that loads content you do not fully control.

### Never ship `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS`

Do not set this variable in a shipped application, launcher script, desktop
file, container image, systemd unit, or CI image used to run production code.
The name is a warning: with it set, a renderer compromise is no longer
contained.

If the sandbox cannot start on a host, fix the host instead:

- install `bubblewrap` (and `xdg-dbus-proxy` where the distribution packages it
  separately);
- enable unprivileged user namespaces, or ship the app as a Flatpak or Snap
  where the packaging provides the sandbox;
- inside containers, grant the capabilities the container runtime needs for
  nested user namespaces rather than disabling the sandbox.

The variable is acceptable only for local debugging on a developer machine.

## Web content permission requests

Pages can ask the host for geolocation, camera, microphone, screen capture,
notifications, pointer lock, media device enumeration, DRM key systems, and
third-party storage access. Vulpi answers every request itself from
`Config.permissions` (a `capabilities.PermissionSet`) and denies by default.

A request is granted only when all of these hold:

- an allow capability has the command `webview.permission.<kind>`, exactly
  (see `PermissionKind.command`): `geolocation`, `notifications`,
  `microphone`, `camera`, `screen_capture`, `pointer_lock`, `device_info`,
  `media_key_system`, or `website_data_access`;
- its `window` matches `Config.permission_window` (default `main`);
- its `scopes` contain the origin of the requesting page, for example
  `https://example.com`;
- it has not expired and no deny capability matches.

A blanket `command: '*'` grant used for IPC never grants a web permission, so
widening IPC access cannot silently turn on the camera. Unknown request types
and pages with an empty or opaque origin are always denied. A request for
several kinds at once (camera plus microphone) needs every kind granted.

```v ignore
import vulpi.capabilities
import vulpi.webview

mut perms := capabilities.new_permission_set()
perms.grant(capabilities.Capability{
	window:  'main'
	command: 'webview.permission.camera'
	scopes:  ['https://example.com']
})
wv := webview.create(webview.Config{
	url:         'https://example.com/call'
	permissions: perms
})!
```

The origin is taken from the page that owns the view; WebKitGTK does not
report the requesting frame, so a request from an iframe is attributed to the
top-level page. Currently the handler is enforced on Linux; other platforms
use their engine defaults.
