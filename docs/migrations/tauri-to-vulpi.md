# Migrating from Tauri (v1/v2) to Vulpi

## Automated Analysis (`vulpi migrate`)

Run the built-in migration inspector inside your Tauri repository:

```bash
vulpi migrate /path/to/tauri-app --from tauri --write
```

This scans `src-tauri/tauri.conf.json` and `src-tauri/capabilities/*.json`,
flags wildcard capabilities (`allow-all`, `withGlobalTauri`, `shell:allow`),
maps `bundle.externalBin` entries, and generates starter `vulpi.config.json`
and `vulpi.capabilities.json` manifests.

## API & Architecture Mapping

| Tauri v1/v2                     | Vulpi Equivalent                                                       |
|---------------------------------|------------------------------------------------------------------------|
| `convertFileSrc(path)`          | `convertFileSrc(path)` + `asset.register` (`asset://`)                 |
| `plugin-fs` (`BaseDirectory.*`) | `@vulpi-apps/plugin-fs` (`fs.*` + `root` + grants)                     |
| `plugin-http` (`fetch`)         | `@vulpi-apps/plugin-http` (`http.request`, `stream`, `download`)       |
| `plugin-opener`                 | `@vulpi-apps/plugin-opener` (`open_url`, `open_path`, `reveal_in_dir`) |
| `@tauri-apps/api/path`          | `paths.*` (`app_data_dir`, `resolve_resource`, ...)                    |
| `src-tauri/capabilities/*.json` | `vulpi.capabilities.json` (deny-by-default per window/origin)          |
| `bundle.externalBin`            | `bundle.external_bins` (`Contents/MacOS/` and `usr/bin/`)              |
| `Channel<T>`                    | `@vulpi-apps/api` `Channel<T>` + `WebviewBackend.emit_channel`         |

## Security Model Differences

- Vulpi's bridge injects `window.__vulpi__` exclusively into top-level
  allowlisted frames (subframes are blocked unless explicitly opted in).
- HTTP requests enforce deny-by-default SSRF and DNS-rebinding checks across
  private IPv4/IPv6/link-local/cloud-metadata ranges unless opted in.
- Filesystem access uses descriptor-relative `openat` + `O_NOFOLLOW` on
  POSIX and atomic `0600` temp+fsync+rename writes.
