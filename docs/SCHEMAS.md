# Vulpi JSON Schemas

Vulpi publishes versioned **Draft 2020-12** JSON Schemas for every
configuration and release manifest parsed by `vulpi` and `cmd/vulpi`:

| Manifest                                         | Canonical `$id` (v1)                                                    | Alias                                   |
|--------------------------------------------------|-------------------------------------------------------------------------|-----------------------------------------|
| `vulpi.config.json`                              | `https://vulpi-apps.github.io/schemas/v1/vulpi.config.schema.json`      | `schemas/vulpi.config.schema.json`      |
| `vulpi.capabilities.json`, `capabilities/*.json` | `https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json`      | `schemas/capabilities.schema.json`      |
| `latest.json` (updater)                          | `https://vulpi-apps.github.io/schemas/v1/updater.schema.json`           | `schemas/updater.schema.json`           |
| `manifest.json` (resource integrity)             | `https://vulpi-apps.github.io/schemas/v1/resource-manifest.schema.json` | `schemas/resource-manifest.schema.json` |

All Vulpi JSON parsers explicitly accept (and preserve across signing) the
standard `"$schema"` key. Generated files from `vulpi migrate`,
`vulpi permissions scaffold`, and `vulpi plugin add` include `"$schema"` by
default.

## Offline CLI Access (`vulpi schema`)

All four Draft 2020-12 schemas are compiled into the `vulpi` CLI via
`$embed_file`, so editor setups and CI checks work offline:

```bash
# List available schemas
vulpi schema

# Print a specific schema to stdout
vulpi schema config > .vulpi/vulpi.config.schema.json
vulpi schema capabilities
vulpi schema updater
vulpi schema resource-manifest

# Export all four v1 schemas to a directory
vulpi schema --out ./schemas-cache
```

Run structural schema validation directly alongside formatting and tests:

```bash
vulpi check .
vulpi lint .
```

## Editor Setup

### Using `$schema` Inline (VS Code, Zed, JetBrains)

Add `"$schema"` at the top of any JSON manifest:

```json
{
  "$schema": "https://vulpi-apps.github.io/schemas/v1/vulpi.config.schema.json",
  "app_id": "dev.vulpi.myapp",
  "name": "myapp",
  "version": "0.1.0",
  "entry": "main.v",
  "distDir": "dist"
}
```

### VS Code (`settings.json`)

Map filenames globally or use exported offline files:

```json
{
  "json.schemas": [
    {
      "fileMatch": ["vulpi.config.json"],
      "url": "https://vulpi-apps.github.io/schemas/v1/vulpi.config.schema.json"
    },
    {
      "fileMatch": ["vulpi.capabilities.json", "capabilities/*.json"],
      "url": "https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json"
    },
    {
      "fileMatch": ["latest.json"],
      "url": "https://vulpi-apps.github.io/schemas/v1/updater.schema.json"
    }
  ]
}
```

### Zed (`~/.config/zed/settings.json`)

Zed's built-in `vscode-json-languageserver` reads both inline `"$schema"`
and `lsp.json.settings.json.schemas`:

```json
{
  "lsp": {
    "json-language-server": {
      "settings": {
        "json": {
          "schemas": [
            {
              "fileMatch": ["vulpi.config.json"],
              "url": "https://vulpi-apps.github.io/schemas/v1/vulpi.config.schema.json"
            },
            {
              "fileMatch": ["vulpi.capabilities.json", "capabilities/*.json"],
              "url": "https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json"
            }
          ]
        }
      }
    }
  }
}
```

### JetBrains IDEs (IntelliJ / WebStorm / RustRover)

1. Open **Settings | Languages & Frameworks | Schemas and DTDs | JSON Schema
   Mappings**.
2. Add a mapping pointing to either the published URL or an exported file
   from `vulpi schema config --out .vulpi/vulpi.config.schema.json`.
3. Select **JSON Schema Draft 2020-12** and add file path patterns such as
   `vulpi.config.json` and `capabilities/*.json`.

### Neovim (`nvim-lspconfig` + `jsonls`)

Configure `jsonls` (optionally with `b0o/SchemaStore.nvim`):

```lua
require('lspconfig').jsonls.setup({
  settings = {
    json = {
      schemas = {
        {
          fileMatch = { 'vulpi.config.json' },
          url = 'https://vulpi-apps.github.io/schemas/v1/vulpi.config.schema.json',
        },
        {
          fileMatch = { 'vulpi.capabilities.json', 'capabilities/*.json' },
          url = 'https://vulpi-apps.github.io/schemas/v1/capabilities.schema.json',
        },
        {
          fileMatch = { 'latest.json' },
          url = 'https://vulpi-apps.github.io/schemas/v1/updater.schema.json',
        },
      },
      validate = { enable = true },
    },
  },
})
```
