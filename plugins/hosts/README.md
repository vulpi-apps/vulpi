# Plugin host interfaces

`vulpi.runtime` depends on `vulpi.plugins.hosts` for the interfaces and payloads
it shares with IPC adapters. Keep this module free of concrete plugins. This
lets an application that registers its own IPC commands build without compiling
the HTTP plugin and caching its TLS objects.

Applications that use `adapters.new_adapters` can keep calling
`backend.bind_window_adapters(ads)` or `backend.register_adapters(ads)` as before.
The latter also registers the commands and their specifications.

## Custom hosts

If you implement `WindowHost`, `DesktopHost` or `AssetHost`, import
`vulpi.plugins.hosts` and use its payload types in your method signatures.
For example, `window_inner_size` returns `!hosts.WindowSizePayload`.
V checks interface method signatures against the defining module, so an
implementation returning `!adapters.WindowSizePayload` may fail to compile.
The aliases in `vulpi.plugins.adapters` remain available for constructing and
decoding payloads. The IPC command names and JSON fields are unchanged.
