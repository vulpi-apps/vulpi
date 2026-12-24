# ADR 0013: IPC Isolation Pattern, Build-Time CSP Hashes, and Response Headers

- Status: Accepted
- Date: 2026-12-24

## Context

Desktop webview frameworks face two classes of renderer-side threats:

1. **Markup injection / inline script & style execution** inside bundled local
   app documents (`vulpi://app/`), especially when default CSP policies allow
   `'unsafe-inline'` for styles or require manual hash maintenance.
2. **Compromised frontend dependencies (supply-chain npm packages or XSS)**
   attempting to invoke privileged native IPC commands or pollute JavaScript
   built-in prototypes (`Object.prototype`).

Additionally, modern web workloads such as threaded WebAssembly and
`SharedArrayBuffer` require cross-origin isolation
(`crossOriginIsolated === true`), which depends on configurable HTTP response
headers (`Cross-Origin-Opener-Policy`, `Cross-Origin-Embedder-Policy`,
`Cross-Origin-Resource-Policy`) on app content responses.

Tauri v2 addresses renderer hardening with four mechanisms:

- Build-time CSP hashes and nonces on bundled scripts and styles.
- Configurable app response headers.
- `freezePrototype` to freeze built-in JS prototypes before app code runs.
- An **Isolation Pattern**: routing every IPC call through a hidden sandboxed
  `<iframe>` that inspects, validates, and AES-GCM encrypts payloads using a
  runtime key before forwarding them to the native host.

## Evaluation of the Isolation Pattern in Vulpi

Before adopting Tauri's sandboxed-iframe encryption layer, we evaluated the
security boundary Vulpi already enforces on native IPC:

1. **Deny-by-default capability enforcement (`capabilities`)**: Every IPC
   command is denied unless explicitly granted for the exact window, origin,
   platform, and scoped resource (`paths`, `http_allowed_hosts`,
   `GrantRegistry` tokens). Wildcards are discouraged via named permission sets
   and read-only plugin defaults.
2. **Typed native validation (`ipc.Router`)**: Native handlers validate typed
   arguments and per-command payload byte limits on the V host side before
   executing any OS operation.
3. **Unexportable per-frame bridge sealing (`webview/origin.v`)**: Outgoing
   messages on Linux WebKitGTK and Windows WebView2 are sealed inside a closed
   IIFE with a CSPRNG per-view frame token, top-frame check, and JS origin
   verification; macOS WKWebView verifies `WKFrameInfo.isMainFrame` and
   `securityOrigin` natively. Opaque-origin frames (`window.origin === "null"`)
   and unauthorized subframes cannot reach the native bridge.
4. **Main-frame-only bridge injection**: Subframes receive no native bridge
   binding by default (`bridge_main_frame_only: true`).

### Tradeoffs of Tauri-style Encrypted Iframe Isolation

- **What it adds**: An application-supplied JavaScript filter running in a
  separate opaque-origin iframe can inspect or reject IPC calls even when the
  main document's JS realm is compromised by a rogue npm dependency, and
  prevents direct forging of raw `postMessage` frames without passing through
  the filter.
- **What it costs**:
  - Adds two `postMessage` hops plus WebCrypto AES-GCM key-generation and
    per-message encryption/decryption latency on every IPC invocation,
    conflicting with Vulpi's sub-millisecond binary/typed IPC performance goals.
  - Does not protect against a compromised dependency that issues a syntactically
    valid IPC request permitted by the app's own isolation hook (which native
    capability scopes and `GrantRegistry` already bound).
  - Increases webview startup complexity across WebKitGTK, WKWebView, WebView2,
    Android WebView, and iOS WKWebView, including subtle interactions with
    `frame-src` CSP rules and `Cross-Origin-Embedder-Policy: require-corp`.

## Decision

1. **Adopt build-time CSP SHA-256 hashes and per-response nonces now**:
   - `vulpi build` scans bundled HTML documents for inline `<script>` and
     `<style>` blocks, computes `'sha256-...'` digests at build time, and emits
     a strict CSP policy with zero `'unsafe-inline'` for scripts or styles.
   - `ProtocolRegistry` optionally stamps per-response cryptographic nonces
     (`security.csp_nonces: true`) onto HTML documents served via `vulpi://app/`.
2. **Adopt configurable app response headers now**:
   - `security.headers` in `vulpi.config.json` and
     `ProtocolRegistry.set_response_headers(...)` allow apps to configure
     response headers such as `Cross-Origin-Opener-Policy: same-origin` and
     `Cross-Origin-Embedder-Policy: require-corp` (plus convenience helper
     `enable_cross_origin_isolation()`), enabling `crossOriginIsolated === true`
     and `SharedArrayBuffer` where supported by the engine.
   - Header names and values are validated to reject CRLF/NUL injection and
     transport-framing overrides (`Content-Length`, `Transfer-Encoding`, `Host`,
     `Set-Cookie`).
3. **Adopt opt-in `security.freeze_prototype` now**:
   - Setting `security.freeze_prototype: true` (or `freezePrototype: true`)
     injects a document-start script freezing core built-in prototypes
     (`Object.prototype`, `Array.prototype`, `Function.prototype`,
     `Map.prototype`, `Set.prototype`, `Promise.prototype`) before application
     scripts execute.
4. **Defer Tauri-style encrypted iframe IPC isolation**:
   - Vulpi will NOT introduce a mandatory or default sandboxed-iframe AES-GCM
     IPC proxy in v0.24.0. Native deny-by-default capabilities, per-window
     permission sets, typed argument validation, per-frame token sealing, and
     strict build-time CSP provide stronger guarantees with zero IPC hop
     overhead.

## Revisit Triggers

Re-open this decision and implement an optional isolated-frame JS pre-filter if
any of the following become first-class Vulpi requirements:

1. Apps routinely host untrusted third-party JS plugins in the main webview
   realm that require dynamic, app-defined semantic filtering of otherwise
   authorized IPC commands.
2. Compliance audits explicitly mandate an in-renderer JS mediation layer
   separate from native capability enforcement.
