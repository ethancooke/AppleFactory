# AppleFactory Presets Contract

This directory defines the pluggable preset contract used by `Scripts/factory init` and
`Scripts/setup.sh`. The `minimal`, `desktop` and `menuBar` presets share one layout and metadata
contract. Only paths listed in `scaffoldingFiles` in `Scripts/lib/template-manifest.json` are
eligible for rendering. When adding preset files, include each reviewed path in that inventory
and follow [the maintenance guide](../../docs/MAINTAINING.md).

## Directory Layout

Each preset lives under `Templates/Presets/<preset-id>/`, where `<preset-id>` is one of the frozen
schema values (`minimal`, `desktop`, `menuBar`):

```text
Templates/Presets/<preset-id>/
├── preset.json
├── Package.swift
├── Sources/
│   ├── __MODULE__/
│   │   ├── __MODULE__App.swift
│   │   ├── ...
│   │   └── Support/
│   │       └── AppDelegate.swift
│   └── __MODULE__Core/
│       ├── ...
│       └── Support/
│           └── AppResourceBundle.swift
└── Tests/
    ├── __MODULE__CoreTests/
    │   └── ...
    └── __MODULE__Tests/
        └── ...
```

## `preset.json` Schema (`schemaVersion: 1`)

```json
{
  "schemaVersion": 1,
  "id": "minimal",
  "displayName": "Minimal",
  "summary": "Short single-line description of what this preset includes.",
  "supportedIntegrations": [],
  "infoPlistOverrides": {},
  "sourceDirectories": [
    "Sources/__MODULE__",
    "Sources/__MODULE__Core",
    "Tests/__MODULE__CoreTests",
    "Tests/__MODULE__Tests"
  ],
  "packageManifest": "Package.swift"
}
```

### Fields

- `schemaVersion` (`Int`, required): Must be `1`.
- `id` (`String`, required): Must match the directory name (`minimal`, `desktop`, or `menuBar`).
- `displayName` (`String`, required): Human-readable preset title for docs and summaries.
- `summary` (`String`, required): Single-line description of the preset.
- `supportedIntegrations` (`[String]`, required): Subset of `["appIntents", "onDeviceSummarization"]`
  allowed for this preset. The generator rejects any requested integration not listed here.
- `infoPlistOverrides` (`[String: Bool | String]`, required): Optional typed `Resources/Info.plist`
  keys applied via `Scripts/lib/plist_tool.swift` after standard identity keys (for example,
  `"LSUIElement": true` for `menuBar`).
- `sourceDirectories` (`[String]`, required): Preset-relative source and test directories.
  Only inventory-listed assets within these directories are rendered.
- `packageManifest` (`String`, optional): Relative path to a preset-specific `Package.swift`
  template. If omitted, the generator transforms the root `Package.swift`.

## Placeholder Substitution Tokens

The preset loader performs literal, deterministic token substitution on both relative file/directory
paths and UTF-8 file contents:

| Token | Value | Notes |
|---|---|---|
| `__MODULE__` | `config.moduleName` | Valid Swift identifier (for example `FieldNotes`) |
| `__DISPLAY_NAME__` | `config.displayName` | Raw display name (for prose/docs/comments) |
| `__DISPLAY_NAME_SWIFT__` | Swift-escaped `config.displayName` | Safe inside Swift double-quoted string literals (`\"`, `\\`, `\t`) |
| `__BUNDLE_ID__` | `config.bundleID` | Full Apple `CFBundleIdentifier` |
| `__BUNDLE_PREFIX__` | Prefix before last `.` in `config.bundleID` | Reverse-DNS prefix |
| `__DESCRIPTION__` | `config.description` | Raw single-line app description |
| `__DESCRIPTION_SWIFT__` | Swift-escaped `config.description` | Safe inside Swift double-quoted string literals |

## Invariants for All Presets

- **Swift 6.2 tools & Swift 6 strict concurrency**: `Package.swift` uses `swift-tools-version: 6.2`,
  macOS 14 deployment target (`.macOS(.v14)`), Approachable Concurrency flags, `@MainActor` default
  isolation on the executable and app-test targets, and nonisolated Core.
- **UI-agnostic Core**: `Sources/__MODULE__Core/` must never import `SwiftUI` or `AppKit`.
- **Portable resources**: Keep `Sources/__MODULE__Core/Support/AppResourceBundle.swift` so packaged
  `.app` builds resolve resources inside `Contents/Resources` without touching developer build paths.
- **Zero third-party dependencies by default**: Base presets link only Apple system frameworks.
- **No template scaffolding leaks**: Presets must never contain `AppTemplate`, `com.example.AppTemplate`,
  or references to removed template scripts.
