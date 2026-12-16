# Deep links

Declare an application-owned custom scheme and exact callback authority
with `webview.DeepLinkRoute`. On Linux and Windows call
`route.startup_links()` on launch; on macOS call
`open_deep_link_inbox()` before entering the application event loop,
then periodically call `inbox.take(route)` on the main thread. Close
the inbox on shutdown. A delivery with found=false indicates no matching URL.
The raw URL is delivered only to the host.

Register the scheme as part of the app installer, with the user's
consent. The application does not silently change system associations.
Declare the scheme once in `bundler.PackageConfig.url_schemes` and the
packagers emit the platform metadata:

- Linux: desktop entry with `MimeType=x-scheme-handler/myapp;` and an
  `Exec=<binary> %u` line. The user's desktop selects the default handler.
- macOS: `CFBundleURLTypes` / `CFBundleURLSchemes` in the generated
  `Info.plist`; Launch Services delivers kAEGetURL Apple events.
- Windows: per-user (`HKCU\Software\Classes\<scheme>`) application protocol
  registration with `URL Protocol` and a quoted open command taking one URL
  argument, in both the NSIS and WiX outputs. Uninstall removes the key.

Schemes must be lower-case, 2 to 64 characters and not reserved
(`http`, `https`, `file`, `data`, `javascript`, `about`, `vulpi`).

## Single-instance URL forwarding

When the OS launches a second process for a URL, forward it to the running
instance instead of starting another one:

```v ignore
claim := webview.claim_instance('com.example.myapp')!
if !claim.acquired {
	webview.forward_startup_links('com.example.myapp', route)!
	return
}
mut listener := webview.open_deep_link_listener('com.example.myapp', route)!
// In the main loop:
for {
	event := listener.take() or { break }
	match event.kind {
		.received { /* validate path, state and PKCE, then act */ }
		.rejected { /* observable, but must not touch pending flows */ }
	}
}
```

The channel is private to the current user. Linux uses a `0600` unix socket in
a `0700` directory under `XDG_RUNTIME_DIR` and checks the peer uid with
`SO_PEERCRED` on both ends. Windows uses a named pipe whose name embeds the
user SID and whose DACL grants only the current user. On macOS the running
instance receives URLs through `open_deep_link_inbox()`; use
`inbox.take_event(route)` to receive the same `DeepLinkEvent` values.

Every URL is validated again by the receiver. A forged, malformed, oversize,
unterminated or foreign-peer delivery is reported as a `rejected` event (the
rejected input is never echoed) and never cancels, completes or consumes
application state. Keep your own pending-flow state and complete a flow only
when a received URL passes your own checks. Other processes running as the
same user are not defended against.

Not covered yet: Windows and macOS paths are compiled and type-checked in CI
codegen but only Linux is exercised by unit tests; a live smoke test on an
installed app is still required on each platform.

Custom scheme delivery does not authenticate the sender. OAuth clients
must independently verify the exact callback path, single-use state,
PKCE and the authorization server's response. Do not log tokens or
forward raw callback URLs to an untrusted page.

Tests verify scheme/authority matching, forwarding, framing limits and rejection. Desktop smoke
tests require an installed test app registered for its own scheme.
