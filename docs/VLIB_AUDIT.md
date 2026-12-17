# `vlib` & Toolchain Compatibility Audit for `vulpi-apps/vulpi`

- **Audit Scope:** Strictly read-only audit of `vlib` (post-`v up`) against `vulpi-apps/vulpi`
  (`v0.15.0`).
- **Ownership Respect:** All recommendations exclude `@medvednikov`'s 14 reserved native
  capabilities/files (`tray`, `menu`, `dialogs`, `clipboard`, `notifications`, `shortcuts`,
  `sidecar`, `sql`, `secure_storage`, `deep_links`, `autostart`, `single_instance`,
  `window_bounds`, `file_drop`).

---

## 1. Post-`v up` Compiler & CI Compatibility Report

### Toolchain Snapshot

| Item                 | Upgraded CI & Local Pin                                                                                                                                                                                     | Previous CI Pin                                                      |
|----------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------|
| **`v version`**      | `V 0.5.3 4446856` (`4446856e74ef128041009d756a0edbf8967a7130`)                                                                                                                                              | `60dc7622e6bc12996707172281b0e2dc8ee8445a`                           |
| **Key Fix Included** | `eb7457dae0` (`driver: prevent nested modules from shadowing stdlib imports`, `#33865`), which stops `vlib/net/http` (`import runtime`) from resolving to `vulpi/runtime` -> `vulpi/webview` on headless builds. | Shadowed `runtime` when `updater` / `cmd/vulpi` imported `net.http`. |
| **Delta**            | **+215 commits** on `master`                                                                                                                                                                                | Retired baseline pin                                                 |

### Verification Runs under `V 0.5.3 4446856`

1. `v -no-parallel -cc gcc vet ./vulpi`: **PASS** (exit `0`, zero warnings/errors).
2. `./vulpi/bin/test --skip-examples`: **PASS** (`all gates passed`, 100% test pass).
3. `v -W -no-parallel -cc gcc test` on `bundler/`, `capabilities/`, `ipc/`, `plugins/http/`, `plugins/localhost/`, `plugins/log/`, `plugins/storage/`, `updater/`, `plugins/i18n/`, `plugins/power/`: **PASS** (exit `0`, zero warnings on Linux).

### New Deprecations, Removals & Behavioral Changes in `V 0.5.3 4446856`

1. **`os.execute(...)` deprecated (`-W` warning on macOS):**
   - `vlib/os/os_nix.c.v:415`, `vlib/os/os_windows.c.v:1189`, and `vlib/os/os.v:1563` mark
     `os.execute` / `os.execute_or_panic` as `@[deprecated: 'use os.exec with an argument array;
     command strings can allow shell injection']`.
   - **Affected non-reserved `vulpi` code (inside `$if macos`):**
     - `plugins/i18n/i18n.v:193`: `os.execute('defaults read -g AppleLocale')`
     - `plugins/power/power.v:199`: `os.execute('pmset -g batt')`
   - **Impact:** Builds clean on Linux today, but will warn under `v -W` on macOS. Replace with
     `os.exec(['defaults', 'read', '-g', 'AppleLocale'])` and `os.exec(['pmset', '-g', 'batt'])`.
2. **Legacy `vlib/json` removed; `x.json2` promoted to `json2`:**
   - `vlib/json` no longer exists; `vlib/x/json2/alias.v` is now `@[alias: '@VMODROOT/vlib/json2']`.
   - **Affected `vulpi` code:** 14+ non-reserved files import `x.json2`. Migrating to `import json2`
     aligns with `0.5.3+` while unlocking `json2.encode_append[T]` and `decode_reuse`.
3. **Notable upstream `vlib` / compiler improvements in the +215 commits:**
   - `net` / `net.http` memory & timeout fixes (`62cba3fe3b`, `h2` / `vschannel` progress-body & `stop_copying_limit` parity).
   - `os` mmap & Windows UTF-16 buffer cleanup (`c5c667282d`, `c22a7a52d4`, `4b8ba53e75`).
   - `compress.szip` pure-V implementation with `Limits` (zip-bomb protection, replaces C `miniz`).
   - `strings.Builder` / autofree optimizations (`3d7c6a3e9a`, `6883785a5b`, `87e38a116c`).

---

## 2. Exhaustive `vlib` Inventory vs `vulpi-apps/vulpi`

### Legend

- **Impact tags:** `[Perf]` Performance/Memory, `[Sec]` Security/Safety, `[Port]` Cross-platform
  Portability, `[Simp]` Code Simplicity/Maintainability.

### 2.1 `vlib` Leverage Table

| `vulpi` Module & Location                                                                                     | Current Implementation                                                                                                          | Available `vlib` Capability                                                                                                                      | Impact                             | Recommended Refactor                                                                                                 |
|---------------------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------|------------------------------------|----------------------------------------------------------------------------------------------------------------------|
| **`updater/downloader.v`**                                                                                    | Hand-rolled HTTP/1.1 client over `net.ssl.new_ssl_conn` with `pending[needed..].clone()` chunked decoder and `unsafe` pointers. | `net.http.fetch` (`stop_copying_limit: 1`, `on_progress_body`, `on_redirect` HTTPS-only, `enable_http2: true`) + `@[heap] struct DownloadState`. | `[Perf]` `[Port]` `[Sec]` `[Simp]` | Replace raw HTTP/1.1 parser & `unsafe` stack-pointer captures with `net.http.fetch` + `@[heap] struct`.              |
| **`updater/install.v`**, **`bundler/metadata.v`**                                                             | `os.read_bytes(...)` buffers full installers/artifacts in RAM before hashing.                                                   | `os.open` + fixed 64 KiB buffer loop feeding `sha256.new()`.                                                                                     | `[Perf]`                           | Stream files in 64 KiB chunks (`O(1)` RAM).                                                                          |
| **`cmd/vulpi/webview2.v`**                                                                                    | Shells out to `powershell` (`Invoke-WebRequest` + `Expand-Archive`) + `os.read_bytes(nupkg)`.                                   | `net.http.fetch` + streaming 64 KiB `sha256.new()` + `compress.szip.extract_zip_to_dir`.                                                         | `[Port]` `[Sec]` `[Perf]` `[Simp]` | Replace PowerShell shell-outs and full-file read with pure-V `net.http.fetch` + streaming SHA-256 + `compress.szip`. |
| **`bundler/linux.v`**                                                                                         | Shells out to external `tar` and mutates global CWD with `os.chdir`.                                                            | Pure-V deterministic POSIX `ustar` emitter + `compress.gzip.compress` (validated via `archive.tar.Untar`).                                       | `[Port]` `[Sec]` `[Simp]`          | Replace external `tar` + `os.chdir` with deterministic pure-V `ustar` + `compress.gzip.compress`.                    |
| **`webview/protocol.v`**, **`plugins/localhost/localhost.v`**, **`cmd/vulpi/assets.v`**                       | Three hand-rolled `ends_with` / `match` MIME tables.                                                                            | `net.http.mime` (`mime.get_mime_type(ext)` + compat overrides for legacy charset/media assertions).                                              | `[Perf]` `[Simp]`                  | Consolidate MIME lookup onto `net.http.mime` with compat overrides.                                                  |
| **`updater/updater.v`**, **`bundler/bundler.v`**, **`plugins/plugins.v`**                                     | Three hand-rolled SemVer 2.0.0 parsers/comparators.                                                                             | `vlib/semver` (`semver.from`, `<`, `==`) paired with strict dot-part guard for trailing `-`/`+`.                                                 | `[Simp]`                           | Delegate SemVer parsing/ordering to `semver.from` with strict suffix guard.                                          |
| **`plugins/oauth/oauth.v`**                                                                                   | Hand-rolls `base64url_no_pad` and `constant_time_eq`.                                                                           | `encoding.base64.url_encode` and `crypto.subtle.constant_time_compare`.                                                                          | `[Sec]` `[Simp]`                   | Adopt `base64.url_encode` and `subtle.constant_time_compare`.                                                        |
| **`plugins/localhost/localhost.v`**                                                                           | Hand-rolls query parsing and `%XX` percent decoding.                                                                            | `net.urllib.parse_query` and `net.urllib.path_unescape`.                                                                                         | `[Sec]` `[Simp]`                   | Adopt `urllib.parse_query` and `urllib.path_unescape` inside the 4-layer traversal guard.                            |
| **`bundler/bundler.v`**                                                                                       | 5-pass chained `.replace()` XML escaping.                                                                                       | `encoding.xml.escape_text`.                                                                                                                      | `[Perf]` `[Simp]`                  | Replace 5 chained `.replace()` calls with `xml.escape_text`.                                                         |
| **`plugins/storage/storage.v`**, **`plugins/http/http.v`**, **`plugins/log/log.v`**, **`cmd/vulpi/assets.v`** | `+=` string loops and custom hex parsers.                                                                                       | `json2.encode`, `strings.Builder`, `strings.repeat_string`, `strconv.parse_uint`.                                                                | `[Perf]` `[Simp]`                  | Adopt `strings.Builder`, `strings.repeat_string`, `strconv.parse_uint`, and `json2.encode`.                          |
| **`plugins/i18n/i18n.v`**, **`plugins/power/power.v`**                                                        | Deprecated `os.execute(...)` (`$if macos`).                                                                                     | `os.exec([...])`.                                                                                                                                | `[Sec]` `[Port]`                   | Replace `os.execute` with `os.exec([...])`.                                                                          |
| **`cmd/vulpi/project.v`**                                                                                     | Mutates process-wide CWD via `os.chdir` in `run_exec_in`.                                                                       | `os.new_process` + `set_work_folder(dir)`.                                                                                                       | `[Sec]` `[Port]`                   | Avoid global `os.chdir` mutation in `run_exec_in`.                                                                   |
| **`webview/protocol.v`**                                                                                      | 5ms `time.sleep` polling in `SchemeGate.wait_ready`.                                                                            | Event-driven closed-channel `select` with timeout.                                                                                               | `[Perf]`                           | Replace 5ms polling with channel close notification + `select` timeout.                                              |
| **Non-reserved `x.json2` callers**                                                                            | `import x.json2` alias across non-reserved modules.                                                                             | `import json2` (canonical in `0.5.3+`).                                                                                                          | `[Simp]`                           | Migrate non-reserved `import x.json2` to `import json2`.                                                             |

### 2.2 `vlib` Modules Audited & Explicitly Kept As-Is

- **`vlib/log` vs `plugins/log`:** Keep `plugins/log` for mandatory secret/token redaction
  (`Bearer`, `sk-`, `ghp_`, `AKIA`, KV secrets) and size-bounded log rotation.
- **`vlib/net/http.Server` vs `plugins/localhost`:** Keep `plugins/localhost` for strict loopback
  binding, symlink containment, multi-layer traversal denial, and OAuth `CallbackCapture`.
- **`cmd/vulpi/cli.v` (`parse_args`):** Keep the custom CLI parser to preserve exact subcommand
  error/help contract parity.
