# Ownership Matrix (Core Repository Summary)

Canonical specification:
[`vulpi-apps/.github/OWNERSHIP_MATRIX.md`](https://github.com/vulpi-apps/.github/blob/main/OWNERSHIP_MATRIX.md)

## `@medvednikov` Reserved Native Capabilities & Draft PRs

`@medvednikov` holds exclusive native API ownership over **14 reserved
capabilities** and two active draft PRs:

- **`vulpi-apps/vulpi#6`** (`feat/linux-system-tray`) — cross-platform system
  tray
- **`vulpi-apps/vulpi#8`** (`feat/native-menus-desktop`) — native application
  bar and context menus
- Remaining reserved capabilities: dialogs, clipboard, notifications, global
  shortcuts, shell/sidecars, SQL/SQLite plugin, secure storage, deep links,
  autostart, single instance, persistent window bounds/state, and OS
  drag-and-drop integration.

## Non-Interference & Interface Seams

1. Never edit, rebase, merge without request, or close `vulpi#6` or `vulpi#8`.
2. Never add competing production implementations in `plugins/`, `webview/`, or
   `@vulpi-apps/plugin-*` for any of the 14 reserved capabilities.
3. Preserve `webview.Config` field ordering and `@[params]` compatibility;
   extend `webview.WebView` via optional sub-interfaces or
   `runtime.WebviewBackend` adapters so PR `#8`'s `set_menu` /
   `show_context_menu` additions remain mergeable.
4. Keep `window.__vulpi__.emit(JSON.stringify(event), JSON.stringify(payload))`
   aligned with PR `#8` (`menu:action`).
5. Keep `runtime.MockBackend` and `MockWebView` strictly test-only (`*_test.v`
   and headless examples).

## Pending Track C Additive Extensions (`@medvednikov` Modules)

To complete full desktop parity without altering or competing with the 14
reserved modules, the following additive extensions belong in `@medvednikov`'s
ownership scope:

- **`sidecar` (`plugins/sidecar`)**: expose `confinement.ConfinementPolicy`
  integration on sidecar spawn (`setpgid`/Job Object tree termination and
  stdout/stderr streaming channels).
- **`file_drop` (`webview/file_drop*`)**: issue temporary read `DynamicGrant`
  entries in `capabilities.GrantRegistry` when users drop files onto a
  webview, scoped to that webview ID.
- **`menu` (`webview/menu*`)**: expose dynamic menu item check/enable mutation
  and submenu update commands matching `@vulpi-apps/api`.
- **`dialogs` (`webview/dialogs*`)**: optionally mint scoped read/write
  `DynamicGrant` tokens for paths returned by native Open/Save dialogs.
- **`notifications` (`webview/notifications*`)**: expose action-button and
  reply callback events back through `window.__vulpi__.emit`.
