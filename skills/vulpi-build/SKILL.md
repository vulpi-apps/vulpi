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

## 1. Project Scaffolding (npm-First)

Default to the published npm packages so no global `vulpi` or `v` installation
is required up front:

```bash
# Recommended: Vite + TypeScript + Vulpi starter (npm-first)
npx create-awesome-node-app my-app --template vulpi-vite-starter
cd my-app
npm install
npx vulpi doctor
npx vulpi check .
```

Or add Vulpi to an existing JS/TS frontend repository (or run a one-shot check
with `npx @vulpi-apps/cli doctor`):

```bash
npm install --save-dev @vulpi-apps/cli
npm install @vulpi-apps/api
# Add optional plugin wrappers (e.g. @vulpi-apps/plugin-fs) as needed
npx vulpi doctor
npx vulpi check .
```

**Toolchain transparency**: `@vulpi-apps/cli` ships the prebuilt native Vulpi
binary with zero `postinstall` scripts, so `npx vulpi doctor` and
`npx vulpi check .` work immediately without V installed. When compiling native
V backend code (`npx vulpi dev` or `npx vulpi build --profile release`),
`npx vulpi doctor` detects whether V `0.5.3+` and OS WebView dev headers are
present and prints the exact install command if missing.

**Secondary options (V-first & global CLI installs)**:

```bash
# V-first desktop starter (create-vlang-app)
cva my-app --template vulpi-starter

# Global CLI via Homebrew (macOS / Linux) or AUR (Arch Linux) — omit `npx`
brew install vulpi-apps/tap/vulpi
yay -S vulpi
```

Pin both ecosystems cleanly:
- `package.json`: install `@vulpi-apps/cli` (dev), `@vulpi-apps/api`, and any
  required `@vulpi-apps/plugin-*` packages.
- `v.mod`: depend on `vulpi` (`v0.16.10+`).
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
- Run `npx vulpi capabilities` to inspect the resolved capability matrix.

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

Build optimized binaries and native installers via the Vulpi CLI (`npx vulpi`
from `@vulpi-apps/cli`, or `vulpi` when installed globally):

```bash
npx vulpi check .
npx vulpi build --profile release
npx vulpi bundle .
```

- `npx vulpi bundle` outputs platform packages under `target/bundle/` (`.deb`,
  AppImage, `.dmg`, NSIS, MSI).
- Use `npx vulpi bundle --json` in CI to inspect the bundle plan before packaging.
- Always smoke-test the packaged artifact from a clean directory outside the git
  repository to verify embedded assets and sidecar resolution.

## 6. Signed Auto-Updates (Ed25519)

When shipping auto-updates:

- Use `vulpi.updater` and verify release manifests with
  `updater.verify_manifest_json_with(current, manifest_json, trusted_keys, policy)`
  with a `VerifyPolicy` (`channel`, `current_platform()`, `current_arch()`) on
  v2 manifests (`vulpi update sign --manifest-format 2 --ttl <seconds>`).
- Embed only the Ed25519 public key(s) in the application binary; keep signing
  keys in CI hardware/OIDC-protected secrets.
- Validate update manifest JSON against
  `https://vulpi-apps.github.io/schemas/v1/updater.schema.json`.
