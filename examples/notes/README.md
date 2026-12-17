# Notes example

A small notes application example. It registers two typed runtime
commands through the real `vulpi.runtime`: `notes.save` (payload is
the note text, result is `ok`) and `notes.list` (payload is ignored,
result is the saved notes joined by `\n`). Both handlers are backed
by a shared persistent `NotesStore` and first check a
`vulpi.capabilities.PermissionSet` for their command, the `main`
window, and the `file://` origin, mirroring the deny-by-default
`require_capability` pattern in `vulpi.plugins.adapters`. Only those
two commands are granted in `build_app`; the capability checks are
unchanged by persistence.

## Persistence

Notes persist through the `vulpi.plugins.storage` plugin. That
plugin is a file-backed key-value store (one JSON file per key
inside a single root directory, keys validated as a single safe
segment with resolved-path containment via `vulpi.plugins.fs`), so
it fits notes directly with no new file format: note *i* is stored
under key `note-<i>` and the ordered count under key `count`. The
note file is written before the count, so an interrupted save can
only leave an uncounted orphan, never a counted missing note.
Ordering beyond the saved count, indexing, search, and deletion are
out of scope for this example.

By default `main.v` runs headless through `runtime.MockBackend`: it
creates the app over a data directory, saves two fixed notes,
dispatches `notes.list`, shuts down, then simulates a restart by
constructing a fresh backend, app, and store over the same data
directory, lists again, and prints a deterministic summary showing
the count is still 2 after the restart. No display, window, or real
webview is opened.

### Choosing a data directory

The default headless run uses a per-process directory under the
system temp dir (`vulpi-notes-<pid>` under `os.temp_dir()`), never
the repo tree, and starts it empty so CI output is deterministic.
Set `VULPI_NOTES_DATA_DIR` to keep notes in one chosen directory
across runs.

A real application would choose a stable per-user application data
directory once (for example `$XDG_DATA_HOME/vulpi-notes` or
`~/.local/share/vulpi-notes` on Linux, `~/Library/Application
Support/Vulpi Notes` on macOS, or `%APPDATA%\Vulpi Notes` on
Windows), create it, and pass that same path to `build_app` (or
`new_notes_store`) on every launch, so notes survive real restarts.
It would not use a temp dir or a directory inside the repo tree.

`index.html` is a plain frontend for a live webview host: it uses
the bridge invoke pattern (`window.__vulpi__.invoke('notes.save',
...)` and `window.__vulpi__.invoke('notes.list', '')`), the same
shape as `examples/bridge-probe/page.html`. The headless `main.v`
does not load it.

## Run

```bash
v run examples/notes/
# or build first:
v examples/notes/ -o /tmp/vulpi-notes && /tmp/vulpi-notes
```

Expected output is a single summary line:

```text
notes: count=2 notes="First note|Second note" after_restart_count=2 after_restart_notes="First note|Second note" state=stopped created=1 destroyed=1 (headless, no window opened, persistent via storage plugin)
```

On this machine, follow the local V resource rule in `AGENTS.md`
(check `pgrep -a -x v`, one V command at a time, `VJOBS=1` under a
2 GiB `systemd-run --user --scope`).

## Verified and not verified

Verified headless at level 4 (unit tested) only: the real
`vulpi.runtime` lifecycle and command dispatch run on
`MockBackend`, `notes.save` appends and persists through the
storage plugin, a fresh app/store over the same directory lists
the same two notes after the simulated restart (`main_test.v`
covers persistence across a fresh store, blank-note rejection,
and capability denial without a grant), and the capability check
runs before each handler touches the store. Persistence is
therefore verified headless.

Not verified: any live GUI. `index.html` is not loaded by the
headless run, no real webview window, native bridge transport, or
display was exercised, and no sync, multi-process concurrency, or
production security property is claimed beyond the storage and fs
plugins' documented level-4 containment (including their
check-then-open TOCTOU limit) or the attach-time `file://` origin.
