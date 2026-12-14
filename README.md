# Vulpi

[![Latest Release](https://img.shields.io/github/v/release/vulpi-apps/vulpi)](https://github.com/vulpi-apps/vulpi/releases/latest)

> Web technologies. Native power. Built with V.

Vulpi is a cross-platform application framework written in V. It lets you
build desktop applications with web technologies for the interface and V
for native logic, without a Rust or Go core.

## Maturity

| Area | Maturity (1-10 scale in STATUS.md) |
|------|--------|
| Design | 2 Designed |
| Implementation | 3 Implemented, 4 Unit tested (Linux) |
| Release | [GitHub Releases](https://github.com/vulpi-apps/vulpi/releases) (`v.mod` SSOT, cross-platform CLI archives) |

Vulpi has tagged releases (see [GitHub Releases](https://github.com/vulpi-apps/vulpi/releases),
[CHANGELOG.md](CHANGELOG.md), and [STATUS.md](STATUS.md) — with cross-platform
CLI archives, `SHA256SUMS`, CycloneDX SBOM, and build provenance attestations)
but no production-ready guarantee yet. Core modules (capabilities, ipc, platform,
window, runtime, Linux WebKitGTK webview) and the `vulpi` CLI are implemented
with unit tests on Linux. The macOS WKWebView and Windows WebView2 backends are
platform-verified in CI and manual smokes per STATUS.md; physical Windows
hardware is not yet verified.

## Design principles

- **System webview by default** — no bundled browser engine.
  - Linux: WebKitGTK 4.1
  - macOS: WKWebView
  - Windows: WebView2
- **Deny-by-default capabilities** — an application receives no native
  capability unless it explicitly declares and is granted one.
- **Typed IPC** — communication between the web interface and native V
  code is typed, not ad-hoc string messaging.
- **No Rust or Go core** — the core is V.
- **MIT licensed** — see [LICENSE](LICENSE).

## Local environment (reference)

The skeleton was scaffolded against this local toolchain. These are
observations, not yet exact pins enforced by CI:

- V 0.5.3
- gtk+-3.0 3.24.52
- webkit2gtk-4.1 2.54.4

Exact dependency pins will be recorded per module as implementation lands,
following the standards in [AGENTS.md](AGENTS.md).

### Linux rendering on virtual displays

On X11 hosts without `/dev/dri` or `/dev/nvidiactl`, Vulpi turns off
accelerated compositing for each WebView. This reduces memory use on
software-rendered displays such as Xvfb. Graphics-heavy pages may render
more slowly. Wayland and hosts with either device path keep WebKit's defaults.

To let WebKit choose the policy on a virtual display, launch the app with
`WEBKIT_DISABLE_COMPOSITING_MODE=0`. Vulpi leaves the policy alone whenever
`WEBKIT_DISABLE_COMPOSITING_MODE` or `WEBKIT_DISABLE_DMABUF_RENDERER` is set.

## Installing

### npm (CLI & JS/TS SDK)

Install the native `vulpi` CLI (`@vulpi-apps/cli` with pre-staged platform
binaries, zero `postinstall`) and typed runtime SDK
(`@vulpi-apps/api`) directly from `registry.npmjs.org`:

```bash
npm install --save-dev @vulpi-apps/cli @vulpi-apps/api
npx vulpi doctor
```

Or scaffold a new desktop app with Create-Node-App:

```bash
npx create-awesome-node-app my-app --template vulpi-vite-starter
```

### V Module (VPM / Source)

The repository root is the `vulpi` module (root `v.mod`, name `vulpi`),
so it installs directly:

```bash
v install --git https://github.com/vulpi-apps/vulpi
```

That makes `import vulpi.ipc`, `import vulpi.platform`, and the other
`vulpi.*` modules available. Alternatively, link the repository root
itself (not a `vulpi/` subdirectory) as `~/.vmodules/vulpi`:

```bash
ln -s /path/to/vulpi ~/.vmodules/vulpi
```

Breaking change: existing `~/.vmodules/vulpi` links that pointed at the
old nested `vulpi/` directory inside the checkout must be re-pointed at
the repository root, or replaced by `v install --git` above.

CLI commands: `doctor`, `info`, `capabilities`, `build`, `dev`, `check`, and
`bundle [path]` (bundles a built project into `target/bundle/`; run `build`
first, `--json` prints the plan only).

## Repository layout

The root `v.mod` declares module `vulpi`; each module directory at the
repository root is a submodule. Each submodule also keeps its own
`v.mod` (needed for `@VMODROOT` in the webview `.c.v` files), with a
`name` matching its import path.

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

Note: in-repo examples resolve `vulpi.*` because V resolves the parent
module from the checkout when the checkout directory is named `vulpi`
(as in CI). A checkout under a different name needs the install or the
`~/.vmodules/vulpi` link above.

## System tray (desktop)

Opt in with `webview.run_with_tray` to keep a window alive when it is
closed, restore it from a native tray menu and quit explicitly. Linux
uses GTK 3 XEmbed on X11 and StatusNotifierItem/dbusmenu on Wayland,
macOS uses NSStatusItem, and Windows uses Shell_NotifyIconW.
Linux requires a compatible tray host; without one, closing the window
exits normally (a missing Wayland session bus is a setup error).

```v ignore
import vulpi.webview

fn main() {
	mut view := webview.create(title: 'Vulpi Tray', url: 'about:blank') or { panic(err) }
	webview.run_with_tray(mut view, tooltip: 'Vulpi Tray') or { panic(err) }
}
```

Run the complete example with `v run examples/tray/` (see Windows build
requirements in the example). See the [system tray guide](docs/system_tray.md)
for API defaults, platform requirements, ownership and errors, and the
[tray example](examples/tray/README.md) for manual acceptance steps.
The new backends have not yet been live GUI verified.

## Website

The official bilingual documentation portal, architecture hub, and JSON
Schemas are hosted on GitHub Pages at <https://vulpi-apps.github.io>.
(There is no `vulpi.dev` site; `vulpi.dev` is unrelated to this project.)

## License

MIT — see [LICENSE](LICENSE). Copyright (c) 2026 Vulpi Contributors.

## Native menus

See [Native menus](webview/MENUS.md) for the application and context menu
API, selection events, limitations, and desktop verification instructions.
