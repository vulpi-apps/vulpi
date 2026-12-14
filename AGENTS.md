# AGENTS.md — Vulpi

Agent and contributor instructions for `vulpi-apps/vulpi` (core desktop
framework and canonical `vulpi` CLI). Vulpi follows the organization standards
defined in [`vulpi-apps/.github/ENGINEERING_STANDARDS.md`](https://github.com/vulpi-apps/.github/blob/main/ENGINEERING_STANDARDS.md)
and [`vulpi-apps/.github/OWNERSHIP_MATRIX.md`](https://github.com/vulpi-apps/.github/blob/main/OWNERSHIP_MATRIX.md).

## Project facts

- **Language & License:** V (no Electron, Tauri, Rust, Go, or Bun core
  runtime) — MIT License.
- **Module & Release Version:** Single source of truth in [`v.mod`](v.mod)
  (`name: 'vulpi'`; see [GitHub Releases](https://github.com/vulpi-apps/vulpi/releases)
  and [`CHANGELOG.md`](CHANGELOG.md)).
- **System WebView Backends:** Linux WebKitGTK 4.1 (`webview_linux.c.v`),
  macOS WKWebView (`webview_darwin_shim.m`), Windows WebView2
  (`webview_windows_shim.cpp`).
- **Security Model:** Deny-by-default capabilities (`capabilities`) and
  fail-closed typed IPC (`ipc`, `webview/bridge.v`).
- **Ecosystem Repositories (`vulpi-apps`):** `vulpi`, `js`, `examples`,
  `benchmarks`, `conformance`, `website`, `vulpi-apps.github.io`, `.github`.
- **Honest Maturity Ledger:** Always verify implementation claims against
  [`STATUS.md`](STATUS.md) and [`BLOCKERS.md`](BLOCKERS.md).

## Ownership Boundaries (`@medvednikov` Reserved Capabilities)

`@medvednikov` exclusively owns extending the native API for **14 reserved
native capabilities** and active draft PRs **`vulpi-apps/vulpi#6`**
(`feat/linux-system-tray`) and **`vulpi-apps/vulpi#8`**
(`feat/native-menus-desktop`):

- System tray (`#6`), native menus (`#8`), dialogs, clipboard, notifications,
  global shortcuts, shell/sidecars, SQL/SQLite plugin, secure storage, deep
  links, autostart, single instance, persistent window state, and OS
  drag-and-drop integration.

**Hard Rules:**

- **Never** push commits, edit, rebase, merge without request, or interfere
  with PR `#6` or PR `#8`.
- **Never** implement competing production V modules or npm packages for any
  of the 14 reserved capabilities.
- Keep `runtime.MockBackend` and `*_test.v` interface test doubles strictly
  test-only.
- See [`docs/OWNERSHIP_MATRIX.md`](docs/OWNERSHIP_MATRIX.md) for coordination
  rules on `webview.Config`, `webview.WebView`, and `window.__vulpi__.emit`.

## Repository Layout & Module Standards

- **Root `v.mod`:** `vulpi` uses a root `v.mod` (`name: 'vulpi'`) so external
  consumers install via `v install --git https://github.com/vulpi-apps/vulpi`
  and import `vulpi.<module>`.
- **Canonical Top-Level Directories (`knownTopLevelDirs`):**
  `.github`, `assets`, `bin`, `bundler`, `capabilities`, `cmd`, `docs`,
  `examples`, `ipc`, `platform`, `plugins`, `runtime`, `tools`, `updater`,
  `webview`, `window`.
  Do not add unapproved top-level directories or new nested `*/v.mod` files
  (only `webview/v.mod` for `@VMODROOT` C shims and `plugins/v.mod` +
  `plugins/adapters/v.mod` for V `0.5.3` submodule isolation are allowlisted).
- **Exact Pins:** Pin CI toolchains and actions to exact 40-char commit SHAs
  and exact V commit SHAs (V `0.5.3`: `4446856e74ef128041009d756a0edbf8967a7130`).
- **Public Documentation (`missing_public_docs = 0`):** Every public module
  symbol (`pub fn`, `pub struct`, `pub interface`, `pub enum`, `pub type`,
  `pub const`) outside tests/examples/C shims carries a leading `//` doc
  comment.
- **Tests:** Focused `fn test_*` per failure mode; never chain `or { return }`
  blocks that skip assertions; `v fmt -verify` and `v check-md` must stay clean.

## Local V Resource Rule (Workstation Safety)

On the local Linux workstation:

1. Check for active V processes first: `pgrep -a -x v` (wait if any V process
   is running).
2. Execute local V commands from `/home/ulisesjcf/.vmodules` (where `vulpi`
   symlink resolves), serialized with `flock /tmp/vlang_science_v.lock` and
   bounded with `systemd-run`:

   ```bash
   cd /home/ulisesjcf/.vmodules && \
     flock /tmp/vlang_science_v.lock \
     systemd-run --user --scope --quiet \
       -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=150% \
       /usr/bin/env VJOBS=1 ./vulpi/bin/test
   ```

On GitHub-hosted CI, run `./bin/test` or `v` directly with `VJOBS=1` /
`-no-parallel` — never use `systemd-run` inside `.github/workflows/`.
