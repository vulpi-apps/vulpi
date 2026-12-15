---
name: vulpi-build
description: >-
  Idiomatic best practices for AI coding agents building new cross-platform
  desktop applications with Vulpi (V + @vulpi-apps/*), covering scaffolding,
  typed IPC, deny-by-default capabilities, MockBackend testing, release builds,
  bundling, and Ed25519 updates.
---

# Building Desktop Apps with Vulpi

Use this skill when creating a new cross-platform desktop application with
[Vulpi](https://vulpi-apps.github.io/) or adding features to an existing Vulpi
codebase.

## 1. Project Scaffolding

Start from an official template or install the CLI and V module directly:

```bash
# Vite + TypeScript + Vulpi starter
npx create-awesome-node-app my-app --template vulpi-vite-starter

# Or V-first desktop starter
cva my-app --template vulpi-starter
```

Verify the workstation environment before coding:

```bash
vulpi doctor
vulpi check .
```

Pin both ecosystems cleanly:
- `v.mod`: depend on `vulpi` (`v0.16.10+`).
- `package.json`: install `@vulpi-apps/cli@^0.16.10` (dev) and
  `@vulpi-apps/api@^0.16.10`.
- Include `$schema` headers in `vulpi.config.json` and `vulpi.capabilities.json`
  pointing to `https://vulpi-apps.github.io/schemas/v1/*.schema.json`.

## 2. Typed IPC & State Architecture

Keep business logic in testable V modules separated from the WebView lifecycle:

- Register explicit, namespaced commands on `ipc.Router` (e.g. `notes:list`,
  `notes:save`, `media:probe`).
- Use `ipc.new_dispatch_queue` or `dispatch_async` for long-running I/O so the
  UI event loop never stalls.
- Stream large binary data through `ipc.BinaryStore` (`vulpi://ipc-bin/<id>`) or
  `webview.new_asset_registry()` (`asset://` with HTTP 206 Range support) instead
  of Base64-encoded JSON strings.
- Push backend events to the UI via `webview.emit_event(view, event, json)`.

```v ignore
import vulpi.capabilities
import vulpi.ipc
import vulpi.webview

fn setup_app() ! {
	mut router := ipc.new_router()
	router.register('notes:list', fn (_msg ipc.Message) !string {
		return '[]'
	})

	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		command: 'notes:list'
		window:  'main'
		origin:  'vulpi://localhost'
	})

	mut view := webview.create(
		title:  'Notes'
		url:    'vulpi://localhost/'
		width:  1024
		height: 720
	)!
	webview.attach_view_bridge(mut view, mut router, perms, 'main', 'vulpi://localhost')!
	webview.run_view(view)!
}
```

## 3. Deny-by-Default Capabilities

Vulpi grants zero native access unless declared:

- Scope every capability to the exact `window`, `origin`, and `command`.
- Never grant wildcard commands or root filesystem paths.
- Use `vulpi.plugins.fs` for path-contained reads/writes and `vulpi.plugins.opener`
  with an explicit `allowed_open_with` allowlist when launching external apps.
- Run `vulpi capabilities` to inspect the resolved capability matrix.

## 4. Headless Testing with `MockBackend`

Test command handlers, capability enforcement, and state transitions in pure V
without requiring a GUI display:

```v ignore
import vulpi.capabilities
import vulpi.ipc
import vulpi.runtime

fn test_notes_list_requires_capability() {
	mut backend := runtime.MockBackend{}
	mut router := ipc.new_router()
	router.register('notes:list', fn (_msg ipc.Message) !string {
		return '["hello"]'
	})

	perms := capabilities.new_permission_set()
	assert !perms.check('notes:list', 'main', 'vulpi://localhost')
	_ = backend
}
```

Add WebKitWebDriver E2E tests in CI for full webview + bridge roundtrips.

## 5. Release Builds & Cross-Platform Bundling

Build optimized binaries and native installers via the Vulpi CLI:

```bash
vulpi check .
vulpi build --release
vulpi bundle .
```

- `vulpi bundle` outputs platform packages under `target/bundle/` (`.deb`,
  AppImage, `.dmg`, NSIS, MSI).
- Use `vulpi bundle --json` in CI to inspect the bundle plan before packaging.
- Always smoke-test the packaged artifact from a clean directory outside the git
  repository to verify embedded assets and sidecar resolution.

## 6. Signed Auto-Updates (Ed25519)

When shipping auto-updates:

- Use `vulpi.updater` and verify release manifests with
  `updater.verify_manifest_json(current, manifest_json, trusted_keys, channel)`.
- Embed only the Ed25519 public key(s) in the application binary; keep signing
  keys in CI hardware/OIDC-protected secrets.
- Validate update manifest JSON against
  `https://vulpi-apps.github.io/schemas/v1/updater.schema.json`.
