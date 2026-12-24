# Native sidecars

The trusted V host may register a fixed, application-owned executable
and its literal arguments with `vulpi.plugins.sidecar.Registry`, then
invoke it by name using `run(name)`. The executable is resolved to an
absolute path at registration. The host must protect the installed
executable against replacement. Only native EXE files are accepted on
Windows; do not register interpreters or untrusted programs.

The V standard library and OS process runners start the executable directly,
without a shell command string. Run blocking invocations outside the GUI thread.
The host controls the registered command profile and allowed arguments, not
the frontend. There is no shell interpreter, PATH search, arbitrary executable
override, or automatic capability grant.

`vulpi.plugins.sidecar` supports both synchronous runs (`Registry.run`) and
managed streaming execution via `SidecarManager`:

- **Streaming stdout/stderr & stdin:** `SidecarManager.spawn_streaming` captures
  live stdout/stderr chunks and supports writing to child stdin via `write_stdin`
  (see [`#257`](https://github.com/vulpi-apps/vulpi/issues/257) for bounded
  non-blocking stdin writes).
- **Cancellation & listing:** `SidecarManager.cancel_run` terminates an active
  run by ID, `list_runs` inspects active runs, and `shutdown` stops remaining
  children on app exit/relaunch.
- **Capability-gated IPC adapters:** `sidecar.run`, `sidecar.write_stdin`,
  `sidecar.cancel`, and `sidecar.list` in `vulpi.plugins.adapters` are all
  deny-by-default and require explicit capability grants.
- **Packaging:** Declare sidecar binaries under `bundle.external_bins` in
  `vulpi.config.json` (and optional per-binary macOS entitlements via
  `bundle.external_bin_entitlements`) so `vulpi bundle` / `vulpi package`
  stages and signs them alongside the app binary.

To smoke-test on Linux, macOS and Windows, register a trusted local test
executable that exits with a known code; check success, nonzero exit,
cancellation, and missing-executable errors.

## Whole-payload integrity

`SidecarProfile.expected_sha256` pins only the main executable. A sidecar
that ships a runtime (scripts, shared libraries, data files) can instead
declare its whole payload:

- `payload_dir`: directory containing the payload; the executable must be
  inside it.
- `payload_manifest`: text file with one `<sha256-hex>  <relative/path>`
  line per payload file (`generate_payload_manifest` emits it at build time).
- `payload_manifest_sha256`: digest of the manifest file, compiled into the
  host so the manifest cannot be swapped together with the payload.

All three must be set together. Verification runs at registration and again
before every spawn, and fails closed on modified, missing, unlisted, or
symlinked files. Signature verification of the manifest is not implemented;
the pinned digest is the trust anchor.

## Resource directory override

`VULPI_RESOURCES_DIR` redirects where bundled resources and sidecar binaries
are discovered. Debug builds honor it unconditionally. Release builds only
honor it when it resolves inside the installation root of the running
executable (the parent of the directory containing it), so an attacker
controlled environment cannot point the host at an arbitrary payload.
