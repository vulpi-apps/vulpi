---
name: vulpi-migrate
description: >-
  Step-by-step playbook for AI coding agents to migrate desktop applications from
  Tauri (v1/v2), Electron, Wails, Neutralinojs, Electrobun, NW.js, Qt, Flutter
  Desktop, Avalonia, or Capacitor to Vulpi and V.
---

# Vulpi Migration Playbook

Use this skill when migrating an existing desktop application to
[Vulpi](https://vulpi-apps.github.io/) (V + OS system webview + `@vulpi-apps/*`).
This workflow is grounded in real production migrations including `vulpi-apps/dez`,
`veasel`, and `vlang-science/studio`.

Read [references/api-mapping.md](references/api-mapping.md) for side-by-side API
equivalents across Tauri v2, Electron, Wails, and Neutralinojs.

## Phase 1 — Baseline Audit & Parity Contract

Before editing application code:

1. **Preserve provenance and licensing**: keep the original `LICENSE`, copyright
   notices, and upstream attribution intact.
2. **Tag or record the baseline**: note the exact pre-migration commit SHA or git
   tag so parity, binary size, and startup time remain measurable.
3. **Create `MIGRATION_PARITY.md`** in the repository root listing:
   - Every IPC command / RPC endpoint and its request/response payload shape.
   - Custom URI schemes, local media streaming endpoints, and deep links.
   - Native integrations: dialogs, tray, menus, clipboard, notifications, opener,
     SQLite/storage, auto-updater, and bundled sidecars.
   - Packaging targets (`.deb`, AppImage, `.dmg`, NSIS/MSI) and CI workflows.
4. **Run the automated analyzer** for supported frameworks:

```bash
vulpi migrate . --from tauri
vulpi migrate . --from electron
vulpi migrate . --from wails
vulpi migrate . --from neutralino
```

Use `--json` for structured output and inspect the report before writing files.

## Phase 2 — Scaffold Manifests, V Module, and JS SDK

1. **Generate or author `vulpi.config.json` and `vulpi.capabilities.json`** with
   canonical `$schema` URLs for IDE validation and `vulpi check`:

```json
{
  "$schema": "https://vulpi-apps.github.io/schemas/v1/vulpi.config.schema.json",
  "name": "my-app",
  "version": "0.1.0",
  "identifier": "com.example.myapp",
  "frontend": {
    "devUrl": "http://localhost:5173",
    "distDir": "dist"
  }
}
```

```json
{
  "$schema": "https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json",
  "version": "1",
  "capabilities": [
    {
      "id": "main-window-core",
      "windows": ["main"],
      "origins": ["vulpi://localhost", "http://localhost:5173"],
      "permissions": [
        { "command": "app:ping" }
      ]
    }
  ]
}
```

2. **Pin `v.mod` to `vulpi` `v0.16.10+`** and install the V module:

```bash
v install --git https://github.com/vulpi-apps/vulpi
```

3. **Replace legacy frontend bridges with `@vulpi-apps/*` (`^0.16.10`)**:

```bash
npm install --save-dev @vulpi-apps/cli@^0.16.10
npm install @vulpi-apps/api@^0.16.10
```

4. **Keep the frontend UI unchanged where possible**: swap only the bridge adapter
   layer (`@tauri-apps/api`, `window.electronAPI`, Wails runtime, or `Neutralino.*`)
   for `@vulpi-apps/api`. For Qt, Flutter Desktop, or Avalonia migrations, preserve
   domain logic in V modules and build the UI layer in HTML/CSS/TypeScript.

## Phase 3 — Backend Commands, Protocols, Media & Sidecars

### Typed IPC & Router

Register every backend command on `ipc.Router` and gate it with a deny-by-default
`capabilities.PermissionSet`. Attach the bridge with `webview.attach_view_bridge`.

```v ignore
import vulpi.capabilities
import vulpi.ipc
import vulpi.webview

mut router := ipc.new_router()
router.register('app:ping', fn (_msg ipc.Message) !string {
	return '{"ok":true}'
})

mut perms := capabilities.new_permission_set()
perms.grant(capabilities.Capability{
	command: 'app:ping'
	window:  'main'
	origin:  'vulpi://localhost'
})

webview.attach_view_bridge(mut view, mut router, perms, 'main', 'vulpi://localhost')!
```

On the frontend, call commands via `@vulpi-apps/api`:

```ts
import { invoke, listen } from '@vulpi-apps/api';

const res = await invoke<{ ok: boolean }>('app:ping');
```

### Custom Protocols & Raw URI Routing

- Use `ProtocolRegistry.register_scheme_handler(scheme, handler)` for standard
  custom schemes where Vulpi normalizes paths and enforces traversal checks.
- When migrating apps that pass host-less or verbatim URIs (such as encoded local
  paths or custom app URLs like `dezapp://...`), use
  `register_scheme_handler_with_options` with `CustomSchemeOptions{ allow_raw_uri: true }`
  and validate every parsed segment explicitly inside the handler.

### Media Streaming (`asset://`) & Binary Transfers (`BinaryStore`)

- Use `webview.new_asset_registry()` (`asset://`) for local media playback. It
  supports HTTP `206 Partial Content` range streaming and explicit path grants via
  `GrantRegistry` instead of exposing the whole filesystem.
- For large binary payloads between V and JS (audio buffers, images, exports),
  attach an `ipc.BinaryStore` with `webview.attach_protocol_binary_store` and fetch
  via `vulpi://ipc-bin/<id>` / `invokeBinary()` rather than Base64-encoding JSON.

### Sidecars, Confinement & Cross-Platform FS

- Replace `tauri-plugin-shell` or `child_process.spawn()` with
  `vulpi.plugins.sidecar` paired with `vulpi.plugins.confinement`
  (`ConfinementPolicy` enforcing Linux Landlock/Seccomp, macOS Seatbelt, or
  Windows Job Objects/AppContainer).
- Replace platform-specific `os.stat` / POSIX assumptions with `vulpi.plugins.fs`
  helpers so Windows and POSIX metadata, path containment, and symlink checks
  behave identically across OSes.

## Phase 4 — Bundling, Sidecars & CI Pipelines

1. **Resolve sidecar binaries by target triple** (e.g. `x86_64-unknown-linux-gnu`,
   `aarch64-apple-darwin`, `x86_64-pc-windows-msvc`) and declare them in
   `vulpi.config.json` so `vulpi bundle` packages the exact host binary.
2. **Verify Git LFS and asset manifests strictly** in CI: fail fast if a bundled
   sidecar or icon is an unresolved Git LFS pointer file instead of a real binary.
3. **Add `.github/workflows/` CI** covering:
   - Linux, macOS, and Windows build & unit tests.
   - `vulpi check .` manifest and capability schema validation.
   - WebKitWebDriver E2E tests on Linux (headless/Xvfb) exercising real IPC calls.
   - **Out-of-repo packaged artifact verification**: copy or install the built
     bundle into a clean temp directory outside the git checkout and launch a
     smoke check to catch missing assets, relative-path leaks, or broken sidecars.

## Phase 5 — Security Hardening & Verification Checklist

Before declaring migration parity complete:

- [ ] Run `vulpi doctor` and `vulpi check .` with zero errors.
- [ ] Write headless V unit tests using `runtime.MockBackend` for every IPC
      command and capability denial path.
- [ ] Confirm `vulpi.capabilities.json` has no wildcard commands or overly broad
      filesystem scopes (run the `vulpi-security` skill for a full audit).
- [ ] Update `MIGRATION_PARITY.md` with verified checkmarks and before/after
      metrics (binary size, build time, startup time, disk cache footprint).
- [ ] Remove legacy framework directories (`src-tauri/`, Electron `preload.js`,
      Wails bindings) only after all parity items and CI checks are green.
