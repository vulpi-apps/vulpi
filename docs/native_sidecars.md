# Native sidecars

The trusted V host may register a fixed, application-owned executable
and its literal arguments with `vulpi.plugins.sidecar.Registry`, then
invoke it by name using `run(name)`. The executable is resolved to an
absolute path at registration. The host must protect the installed
executable against replacement. Only native EXE files are accepted on
Windows; do not register interpreters or untrusted programs.

The V standard library process API starts the executable directly,
without a shell command string. It inherits standard streams and
returns the exit code after waiting. Run it outside the GUI thread.
The host controls the command and all arguments, not the frontend.
There is no default IPC adapter, shell interpreter, PATH search,
arbitrary argument override or automatic capability grant. Register
only explicit, user-authorized app actions through the capability
router if exposing a sidecar to a page.

This initial implementation supports synchronous invocation, not
stream capture, cancellation or packaging of sidecar binaries.
The unit tests exercise registry validation and denial by default.
To smoke-test on Linux, macOS and Windows, register a trusted local
test executable that exits with a known code; check success, nonzero
exit and missing-executable errors.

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
