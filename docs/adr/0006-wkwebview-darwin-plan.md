# ADR 0006: macOS WKWebView backend plan

Status: Implemented in code (Darwin backend + Objective-C shim + macOS CI
build/test job); pending macOS CI platform verification (no local macOS host).

Step 0 spike resolved on 2026-12-12: the manual `darwin-spike.yml`
workflow (run 48924674009, macos-15) reported `objc: PASS` and
`plainc: PASS`. Textual Objective-C inclusion in V's generated
translation unit works, so the shim will be written in real
Objective-C (the preferred path below); the plain-C runtime shim
remains a proven fallback.

## Context

The Linux backend (`vulpi/webview/webview_linux.v`) satisfies
`create(cfg) !WebView`, the `WebView` interface (`navigate`, `eval`,
`set_title`), and `attach_bridge`/`run`/`close` used by
`examples/bridge-probe`. The JS transport name
`window.webkit.messageHandlers.vulpi` is identical on WKWebView, so the
injected bridge script needs zero changes. One structural blocker:
`BridgeContext` is defined in the Linux-only file. It must move to
`bridge.v` so both backends share it.

## Decision (planned)

Use a small C-ABI shim (about 12 plain-C functions such as
`vulpi_darwin_create/destroy/navigate/eval/set_title/run/gui_available`
plus a message-callback registration), declared in a `.c.v` file with
the same discipline as `webview_linux.c.v`. Raw `objc_msgSend` from V
is rejected: one C symbol with about 30 call signatures cannot be cast
safely in V, and the `WKScriptMessageHandler` class cannot be created
from V at all.

Probed on the local V 0.5.3 toolchain: a sibling `.c` or `.m` file is
not auto-compiled, but textual inclusion works
(`#include "@VMODROOT/webview_darwin_shim.c"` inside the `.c.v` file).
Step 0 is a spike on a macos-15 CI job: if textual Objective-C compiles
in V's generated translation unit, write the shim in real ObjC
(preferred); otherwise write the same C ABI in plain C over
`<objc/runtime.h>` and `<objc/message.h>`. The V side is identical
either way.

Key APIs (all inside the shim): `NSApplication` lifecycle,
`NSWindow initWithContentRect:styleMask:backing:defer:`,
`WKWebViewConfiguration` and `userContentController`,
`addScriptMessageHandler:name:@"vulpi"`, `WKUserScript` at document
start for all frames, `loadRequest:`, and
`evaluateJavaScript:completionHandler:` with a nil handler. The handler
requires an `NSString` body (anything else is dropped, mirroring the
Linux string guard), `strdup`s it, and calls the V callback
synchronously. Darwin `create_backend` must not call the Linux
`ensure_display()`; the shim exposes `gui_available()` and failure
returns `NoDisplayError`, preserving the typed-error contract.

## File layout

- `vulpi/webview/webview_darwin.c.v`: `$if darwin`, `#flag darwin -framework
  Cocoa -framework WebKit`, `#flag darwin -mmacosx-version-min=11.0`, shim
  include, `fn C.vulpi_darwin_*`
- `vulpi/webview/webview_darwin_shim.c` (or `.m`, pending the spike): all
  native code; opaque handle; manual retain/release
- `vulpi/webview/webview_darwin.v`: `DarwinWebView` mirroring the Linux file's names and order
- `vulpi/webview/bridge.v`: receives `BridgeContext` from the Linux file
- `vulpi/webview/webview_unsupported.v`: guard becomes `$if !linux && !darwin`
- `examples/bridge-probe/main.v`: `$if darwin` branch asserting `DarwinWebView`

## CI (macos-15)

Compile-only gate: `v test vulpi/webview/` plus building
`examples/bridge-probe` proves the backend links. GitHub macOS runners
have a live WindowServer, so tests must never depend on display absence
and nothing in the PR gate may enter `run()`. A real GUI smoke becomes
a manual `workflow_dispatch` job with a timeout. `bin/test` stays
Linux-only; keep `VJOBS=1`.

## Top risks

1. V translation-unit language mode (spike-gated): the plain-C runtime shim is
   the fallback; it is the largest uncertainty.
2. Run-loop and close semantics: `close()` needs `stop:` plus a dummy
   `NSEvent`, or `run()` never returns; the red-button delegate must keep V
   state in sync.
3. Ownership under manual retain/release: remove the script message handler
   and disable the context before releasing, or teardown messages dereference
   freed V memory (the Darwin twin of the Linux `g_free` clone bug).
4. Headless CI determinism: `create()` may genuinely open an unseen window on
   the runner; encode exactly what the spike observes.
5. Bridge parity gaps: non-string bodies are dropped; origin stays the
   attach-time value; the undocumented `developerExtrasEnabled` KVC key must
   fail silently, never fail `create`.

## Order

Step 0 spike, shim skeleton (create, navigate, eval, set_title, run,
close), bridge handler and `attach_bridge`, then test, CI, and example
updates, then a manual GUI smoke.
