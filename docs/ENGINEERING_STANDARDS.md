# Engineering Standards (Core Repository Summary)

Canonical specification:
[`vulpi-apps/.github/ENGINEERING_STANDARDS.md`](https://github.com/vulpi-apps/.github/blob/main/ENGINEERING_STANDARDS.md)

## Key Enforcement Rules in `vulpi-apps/vulpi`

1. **Root `v.mod` & Layout:** Single root `v.mod` (`name: 'vulpi'`,
   `license: 'MIT'`). Top-level directories must remain within `.github`,
   `assets`, `bin`, `bundler`, `capabilities`, `cmd`, `docs`, `examples`, `ipc`,
   `platform`, `plugins`, `runtime`, `tools`, `updater`, `webview`, `window`.
2. **Formatting & Docs:** Pass `v -no-parallel fmt -verify`,
   `missing_public_docs=0` (`tools/audit_public_docs.vsh`), and
   `v -no-parallel check-md -hide-warnings`.
3. **Sequential Testing:** Run `./bin/test` sequentially (`VJOBS=1`,
   `-no-parallel`) with `-cc gcc` (`-prod -cflags -fno-lto` on Linux) and
   `-cc clang` on macOS. Never chain `or { return }` blocks that suppress test
   failures.
4. **Workstation vs CI:** Locally wrap V runs with `pgrep -a -x v` + `flock` +
   2 GiB `systemd-run`; never include `systemd-run` inside
   `.github/workflows/` or `bin/test`.
5. **CI Pinning & Gates:** Pin GitHub Actions to 40-char commit SHAs and V to
   exact commit SHAs, exposing `CI Gate` and `V Lint Gate` on `main`.
