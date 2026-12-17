<div align="center">

<a href="https://vulpi-apps.github.io/">
  <img src="https://raw.githubusercontent.com/vulpi-apps/.github/main/assets/vulpi-hero-banner.png" width="780" alt="Vulpi — Web technologies. Native power. Built with V." />
</a>

<h1>Vulpi</h1>

<p><strong>Web technologies. Native power. Built with V.</strong><br />
A cozy, lightweight cross-platform desktop &amp; mobile framework —<br />
built in V, no bundled Chromium.</p>

<p>
  <a href="https://github.com/vulpi-apps/vulpi/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/vulpi-apps/vulpi/ci.yml?branch=main&style=flat-square&label=CI" alt="CI" /></a>
  <a href="https://github.com/vulpi-apps/vulpi/actions/workflows/codeql.yml"><img src="https://img.shields.io/github/actions/workflow/status/vulpi-apps/vulpi/codeql.yml?branch=main&style=flat-square&label=CodeQL" alt="CodeQL" /></a>
  <a href="https://securityscorecards.dev/viewer/?uri=github.com/vulpi-apps/vulpi"><img src="https://api.securityscorecards.dev/projects/github.com/vulpi-apps/vulpi/badge?style=flat-square" alt="OpenSSF Scorecard" /></a>
  <a href="https://www.bestpractices.dev/projects/18268"><img src="https://www.bestpractices.dev/projects/18268/badge" alt="OpenSSF Best Practices" /></a>
  <a href="https://github.com/vulpi-apps/vulpi/releases/latest"><img src="https://img.shields.io/github/v/release/vulpi-apps/vulpi?style=flat-square&color=E67E22" alt="Latest Release" /></a>
  <a href="https://github.com/vulpi-apps/js/tree/main/packages/cli"><img src="https://img.shields.io/npm/v/@vulpi-apps/cli?style=flat-square&label=npm%20%40vulpi-apps%2Fcli&color=CB3837" alt="npm @vulpi-apps/cli" /></a>
  <a href="https://aur.archlinux.org/packages/vulpi"><img src="https://img.shields.io/aur/version/vulpi?style=flat-square&label=AUR&color=1793D1" alt="AUR vulpi" /></a>
  <a href="https://vlang.io"><img src="https://img.shields.io/badge/V-0.5.3%2B-5D87BF?style=flat-square" alt="V 0.5.3+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2EA44F?style=flat-square" alt="License MIT" /></a>
</p>

<p>
  <a href="https://vulpi-apps.github.io/"><strong>Website</strong></a> ·
  <a href="https://vulpi-apps.github.io/docs/"><strong>Docs Hub</strong></a> ·
  <a href="https://vulpi-apps.github.io/docs/security/"><strong>Security Posture</strong></a> ·
  <a href="https://vulpi-apps.github.io/benchmarks/"><strong>Benchmarks</strong></a> ·
  <a href="https://vulpi-apps.github.io/blog/migrating-dez-from-tauri-to-vulpi/"><strong>Dez Case Study Blog</strong></a> ·
  <a href="https://github.com/vulpi-apps/examples"><strong>Examples</strong></a>
</p>

</div>

---

Vulpi lets you build crisp native desktop and mobile applications using web technologies for
the UI and [V](https://vlang.io) for native logic — **built in V, no bundled Chromium**,
and without a Rust or Go core. Your app renders through the operating system's native
webview (WebKitGTK 4.1 on Linux, WKWebView on macOS/iOS, WebView2 on Windows,
`android.webkit.WebView` on Android) behind a deny-by-default capability boundary and typed IPC.

## Real Measured Highlights

All numbers below are reproducible CI measurements for Vulpi `v0.17.1` from
[`vulpi-apps/benchmarks`](https://github.com/vulpi-apps/benchmarks)
([live dashboard](https://vulpi-apps.github.io/benchmarks/)) and the
[Dez migration case study](https://vulpi-apps.github.io/blog/migrating-dez-from-tauri-to-vulpi/):

| Metric                                                                                                |         Vulpi |         Comparison | Highlight                                         |
|-------------------------------------------------------------------------------------------------------|--------------:|-------------------:|---------------------------------------------------|
| Minimal release binary                                                                                |  **1.02 MiB** | Tauri (3.43 MiB)   | **3.3× smaller** native executable, zero Chromium |
| Dev workspace footprint                                                                               |  **1.72 MiB** | Tauri (983.6 MiB)  | **573× smaller** dev workspace                    |
| Clean release build time                                                                              |  **12.977 s** | Tauri (156.315 s)  | **12.0× faster** clean release build              |
| E2E IPC round-trip latency (p50)                                                                      | **178.57 µs** |                  — | **5,425 ops/s** over typed capability bridge      |
| Real-app binary ([Dez](https://vulpi-apps.github.io/blog/migrating-dez-from-tauri-to-vulpi/))         |  **6.14 MiB** | Tauri (16.74 MiB)  | **2.7× smaller** binary & **14.0× less** disk     |

## Quickstart

Vulpi uses an **npm-first workflow** so you can scaffold, validate, and run the
native CLI immediately without installing `vulpi` or `v` globally up front.

### 1. Scaffold a new app (recommended — npm-first)

```bash
npx create-awesome-node-app my-app --template vulpi-vite-starter
cd my-app
npm install
npx vulpi doctor
npx vulpi dev
```

### 2. Add Vulpi to an existing JS/TS project (zero `postinstall`)

```bash
npm install --save-dev @vulpi-apps/cli
npm install @vulpi-apps/api
# Optional plugin packages: @vulpi-apps/plugin-fs, @vulpi-apps/plugin-dialog, ...
npx vulpi doctor
npx vulpi check .
npx vulpi dev
npx vulpi build --profile release
npx vulpi bundle
```

Or run a one-shot environment check without installing anything:

```bash
npx @vulpi-apps/cli doctor
```

> **Toolchain note:** `@vulpi-apps/cli` ships the prebuilt native Vulpi binary
> with zero `postinstall` scripts, so `npx vulpi doctor` and `npx vulpi check .`
> work immediately without V installed. When compiling native V backend code
> (`npx vulpi dev` / `npx vulpi build`), `npx vulpi doctor` detects whether
> V `0.5.3+` and OS WebView dev headers are present and prints the exact install
> command if missing.

### V-First & Package Managers (Secondary)

For V-first developers or teams who prefer a global CLI binary (global installs
can omit `npx`):

```bash
# V-first desktop starter (create-vlang-app)
cva my-app --template vulpi-starter

# Homebrew (macOS / Linux)
brew install vulpi-apps/tap/vulpi

# Arch Linux (AUR)
yay -S vulpi
```

### AI Agent Skills

Give your AI coding agent (Claude Code, Cursor, Antigravity, OpenCode, Codex,
Windsurf, or `agent-toolkit`) official Vulpi playbooks in one command:

```bash
npx skills add vulpi-apps/vulpi
```

- [`vulpi-migrate`](skills/vulpi-migrate/SKILL.md) — Step-by-step migration
  playbook from Tauri, Electron, Wails, Neutralinojs, and other desktop
  frameworks to Vulpi.
- [`vulpi-build`](skills/vulpi-build/SKILL.md) — Idiomatic patterns for building,
  testing (`MockBackend`), bundling, and shipping Ed25519-signed Vulpi apps.
- [`vulpi-security`](skills/vulpi-security/SKILL.md) — Security audit checklist
  for capabilities, IPC origins, CSP, symlink-safe FS, sidecar confinement, and
  updaters.

See the [AI Agent Skills guide](https://vulpi-apps.github.io/migrate/#ai-agent-skills)
for manual installation and ready-to-paste migration prompts.

## Design Principles

- **System webview by default** — no bundled browser engine.
  - Linux: WebKitGTK 4.1
  - macOS: WKWebView
  - Windows: WebView2
  - Android: `android.webkit.WebView` (JNI + NDK APK/AAB packager)
  - iOS: `UIKit` + `WKWebView` (Simulator `.app` + `.ipa` packager)
- **Deny-by-default capabilities** — an application receives no native
  capability unless it explicitly declares and is granted one.
- **Typed IPC** — communication between the web interface and native V
  code is typed, not ad-hoc string messaging.
- **No Rust or Go core** — the core is pure V.
- **MIT licensed** — see [LICENSE](LICENSE).

## Maturity

| Area           | Maturity (1–10 scale in [STATUS.md](STATUS.md))                                                             |
|----------------|-------------------------------------------------------------------------------------------------------------|
| Design         | 2 Designed                                                                                                  |
| Implementation | 3 Implemented, 4 Unit tested (Linux)                                                                        |
| Release        | [GitHub Releases](https://github.com/vulpi-apps/vulpi/releases) (`v.mod` SSOT, cross-platform CLI archives) |

Vulpi has tagged releases (see [GitHub Releases](https://github.com/vulpi-apps/vulpi/releases),
[CHANGELOG.md](CHANGELOG.md), and [STATUS.md](STATUS.md) — with cross-platform CLI archives,
`SHA256SUMS`, CycloneDX SBOM, and build provenance attestations) but no production-ready
guarantee yet. Core modules (`capabilities`, `ipc`, `platform`, `window`, `runtime`, Linux
WebKitGTK webview) and the `vulpi` CLI are implemented with unit tests on Linux. The macOS
WKWebView and Windows WebView2 backends are platform-verified in CI and manual smokes per
[STATUS.md](STATUS.md); physical Windows hardware is not yet verified. Android and iOS
webview backends, APK/Simulator `.app`/`.ipa` bundlers, and QR-code mobile `vulpi dev`
workflows are unit-tested and wired into CI (`mobile-android` and `mobile-ios`); physical
mobile devices and store signing remain external.

## Installing from Source / V Module (VPM)

The repository root is the `vulpi` module (root `v.mod`, name `vulpi`), so it installs
directly:

```bash
v install --git https://github.com/vulpi-apps/vulpi
```

That makes `import vulpi.ipc`, `import vulpi.platform`, and the other `vulpi.*` modules
available. Alternatively, link the repository root itself (not a `vulpi/` subdirectory)
as `~/.vmodules/vulpi`:

```bash
ln -s /path/to/vulpi ~/.vmodules/vulpi
```

> **Note:** Existing `~/.vmodules/vulpi` links that pointed at the old nested `vulpi/`
> directory inside the checkout must be re-pointed at the repository root, or replaced
> by `v install --git` above.

CLI commands: `doctor` (including `--target android|ios --json`), `info`, `capabilities`, `build`
(including `--target android|ios|ios-sim`), `dev` (including `--target android|ios-sim` with QR
LAN install server and `/events` SSE live reload), `check`, `plugin`, `update`, and `bundle` /
`package` (with declarative `bundle.resources` and `bundle.resource_dirs` staging across desktop
and mobile formats).

## Local Environment (Reference)

The skeleton was scaffolded against this local toolchain. These are observations,
not yet exact pins enforced by CI:

- V 0.5.3
- `gtk+-3.0` 3.24.52
- `webkit2gtk-4.1` 2.54.4

Exact dependency pins are recorded per module as implementation lands, following
the standards in [AGENTS.md](AGENTS.md).

### Linux Rendering on Virtual Displays

On X11 hosts without `/dev/dri` or `/dev/nvidiactl`, Vulpi turns off accelerated
compositing for each WebView. This reduces memory use on software-rendered displays
such as Xvfb. Graphics-heavy pages may render more slowly. Wayland and hosts with
either device path keep WebKit's defaults.

To let WebKit choose the policy on a virtual display, launch the app with
`WEBKIT_DISABLE_COMPOSITING_MODE=0`. Vulpi leaves the policy alone whenever
`WEBKIT_DISABLE_COMPOSITING_MODE` or `WEBKIT_DISABLE_DMABUF_RENDERER` is set.

### Linux WebView Sandbox

WebKitGTK sandboxes its web processes with `bwrap`. Never ship
`WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS`. Vulpi logs a warning when the sandbox is
disabled, `webview.sandbox_status()` exposes the state, and `Config.require_sandbox`
makes `create` fail instead. Web permission requests (camera, microphone, geolocation, ...)
are denied unless granted per origin through `Config.permissions`. Details:
[`docs/WEBVIEW_SANDBOX_AND_PERMISSIONS.md`](docs/WEBVIEW_SANDBOX_AND_PERMISSIONS.md).

## Repository Layout

The root `v.mod` declares module `vulpi`; each module directory at the repository
root is a submodule. Each submodule also keeps its own `v.mod` (needed for `@VMODROOT`
in the webview `.c.v` files), with a `name` matching its import path.

```text
.
├── v.mod                 # root module: name 'vulpi'
├── cmd/
│   └── vulpi/            # vulpi command entry point
├── docs/
│   ├── system_tray.md    # Desktop tray guide
│   └── adr/              # Architecture Decision Records
├── examples/
│   ├── bridge-probe/     # Bridge dispatch probe
│   ├── minimal/          # Minimal example application
│   ├── mobile-probe/     # Mobile WebviewBackend bridge probe (Android, iOS, desktop)
│   ├── notes/            # Storage persistence verified with MockBackend only (live GUI unverified)
│   └── tray/             # Desktop system tray and background lifecycle
├── capabilities/         # vulpi.capabilities — deny-by-default capability model
├── ipc/                  # vulpi.ipc — typed IPC between web UI and V
├── platform/             # vulpi.platform — OS platform abstraction
├── plugins/              # vulpi.plugins (+ fs/log/osinfo/storage/i18n/http/adapters)
├── runtime/              # vulpi.runtime — application runtime and lifecycle
├── updater/              # vulpi.updater
├── bundler/              # vulpi.bundler
├── webview/              # vulpi.webview — system webview bindings
└── window/               # vulpi.window — native window management
```

Each `<name>/` directory contains:

- `v.mod` — module manifest; its `name` matches the import path
  (for example `vulpi.platform`).
- `<name>.v` — module implementation with documented public APIs.
- `<name>_test.v` — unit tests. Run `bin/test` for the full gate.

Note: in-repo examples resolve `vulpi.*` because V resolves the parent module from
the checkout when the checkout directory is named `vulpi` (as in CI). A checkout
under a different name needs the install or the `~/.vmodules/vulpi` link above.

## Desktop Features

### System Tray

Opt in with `webview.run_with_tray` to keep a window alive when it is closed, restore
it from a native tray menu, and quit explicitly. Linux uses GTK 3 XEmbed on X11 and
StatusNotifierItem/dbusmenu on Wayland, macOS uses `NSStatusItem`, and Windows uses
`Shell_NotifyIconW`. Linux requires a compatible tray host; without one, closing the
window exits normally (a missing Wayland session bus is a setup error).

```v ignore
import vulpi.webview

fn main() {
	mut view := webview.create(title: 'Vulpi Tray', url: 'about:blank') or { panic(err) }
	webview.run_with_tray(mut view, tooltip: 'Vulpi Tray') or { panic(err) }
}
```

Run the complete example with `v run examples/tray/` (see Windows build requirements
in the example). See the [system tray guide](docs/system_tray.md) for API defaults,
platform requirements, ownership and errors, and the
[tray example](examples/tray/README.md) for manual acceptance steps. The new backends
have not yet been live GUI verified.

### Native Menus

See [Native menus](webview/MENUS.md) for the application and context menu API,
selection events, limitations, and desktop verification instructions.

### Mobile Capabilities & Native Snapshots

- **Official mobile plugins**: `permissions`, `haptics`, `share`, `biometrics`,
  `geolocation` (with streaming `watch_position`), `keyboard` (viewport resize modes +
  `keyboard:will_show`/`keyboard:will_hide`), and `camera` (photo capture, library picker,
  native QR/barcode scanning without external CocoaPods).
- **Native viewport snapshots**: `webview.capture_snapshot` (and capability-gated IPC command
  `webview.capture_snapshot`) captures PNG/JPEG screenshots across WebKitGTK, WKWebView,
  WebView2, Android WebView, and iOS WKWebView.
- **Release engineering & crash safety**: declarative `bundle.resource_dirs` staging across
  Linux (`.deb`, AppImage, `.rpm`, `.tar.gz`), macOS (`.app`, `.dmg`), Windows (NSIS, WiX MSI),
  Android, and iOS; sanitized `runtime.on_crash` panic & signal envelopes; and Ed25519-signed
  v2 updater manifests with SHA-256 verification and automatic crash rollback.

## Architecture & Security

- **Architecture & Docs**: Explore the full architecture guides, plugin references,
  and JSON Schemas on the [Docs Hub](https://vulpi-apps.github.io/docs/) and in
  `docs/adr/`.
- **Security Posture**: Vulpi enforces deny-by-default capabilities, strict origin and
  frame boundaries, and signed release provenance. See the
  [Security Posture](https://vulpi-apps.github.io/docs/security/) guide and our
  [Security Policy](https://github.com/vulpi-apps/.github/blob/main/SECURITY.md) for
  vulnerability reporting.
- **Website**: Official documentation, architecture hub, and JSON Schemas live at
  <https://vulpi-apps.github.io>. (There is no `vulpi.dev` site; `vulpi.dev` is
  unrelated to this project.)

## Contributing

Contributions are welcome! Please read the
[Contributing Guide](https://github.com/vulpi-apps/.github/blob/main/CONTRIBUTING.md)
and [AGENTS.md](AGENTS.md) before opening a pull request.

## License

MIT — see [LICENSE](LICENSE). Copyright (c) 2026 Vulpi Contributors.
