# cmd/vulpi

Entry point for the native `vulpi` CLI, written in pure V (`cli_version` synced with root `v.mod`).

## Build

```bash
v cmd/vulpi -o /tmp/vulpi
```

On constrained Linux workstations, follow the local V resource rule in `AGENTS.md`:
check `pgrep -a -x v`, run one V command at a time, and keep `VJOBS=1` under a
2 GiB `systemd-run --user --scope`.

On Linux, `vulpi build --profile release` keeps V's `-prod` mode and uses
`-Os -ffunction-sections -fdata-sections -fno-lto` with
`-Wl,--gc-sections,--no-export-dynamic,--as-needed` for GCC and Clang,
dropping unused sections and shared library entries before stripping the host
binary when `strip` is available.

## Commands

```text
vulpi doctor [--json]               Check V, WebKitGTK/WKWebView/WebView2, Wayland/X11 display,
                                    Node/npm, and packaging tools
vulpi info [--json]                 Print framework metadata and synced CLI version
vulpi capabilities [--json]         Print deny-by-default capability policy
vulpi version [--json]              Print CLI version (also --version / -V)
vulpi init [name] [flags]           Delegate project scaffolding strictly to create-vlang-app or create-node-app
vulpi build [path] [flags]          Build V binary (--profile dev|release, --target <os|os-arch|mobile>), run frontend build,
                                    embed dist/ into vulpi://app/, stage WebView2 DLL
vulpi dev [path] [--devtools]       Watch source/native files, coordinate .vulpi/dev-url HMR, rebuild, and restart
vulpi run [path] [--json]           Run the built application (building first if missing)
vulpi test [path] [--prod] [--json] Run project tests
vulpi check [path] [--json]         Validate JSON schemas, verify formatting, and run project tests
vulpi lint [path] [--json]          Run v fmt, v vet, tools/audit_public_docs.vsh, and capability manifest checks
vulpi bundle [path] [flags]         Bundle into target/bundle or target/package
                                    (--format bundle|deb|appimage|rpm|tar.gz|app|dmg|pkg|windows|nsis|msi)
vulpi package [path] [flags]        Build OS packages + SHA256SUMS + CycloneDX/SPDX SBOMs
vulpi inspect [path] [--json]       Print project metadata, granted capabilities, bundle plan, and platform backend
vulpi plugin <action>               Manage official non-reserved plugins (list, search, add, remove, update)
vulpi permissions <action>          Validate, inspect, or scaffold vulpi.capabilities.json
vulpi update <action>               Ed25519 keygen, sign, verify, and check (ADR 0008; v2 manifests bind url/platform/arch/expiry; production keys kept external)
vulpi migrate [path] [flags]        Analyze Tauri/Electron/Wails/Neutralino projects and generate Vulpi config
vulpi benchmark [path] [--json]     Report binary/source metrics or delegate to bench.py
vulpi clean [path] [--json]         Remove target/, .vulpi/, and generated asset files
vulpi codegen [path] [flags]        Generate TypeScript bindings, .d.ts, or JSON Schema from IPC specs
vulpi schema [name] [flags]         Print or export embedded Draft 2020-12 JSON Schemas
vulpi completion <bash|zsh|fish|pwsh>  Print shell completion script
vulpi help                          Print usage text
```

## macOS release builds

When building on macOS for macOS, the default release plan uses Clang ThinLTO
with `-Os` and linker dead stripping to reduce executable size. ThinLTO can
increase link time. Development builds and cross-compilation keep their existing
compiler flags.

## Tests

```bash
v test cmd/vulpi/
```
