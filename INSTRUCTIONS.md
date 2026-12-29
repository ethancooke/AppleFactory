# Start a new Mac app

## Prerequisites

- **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain).
- **Deployment target:** Apple Silicon (`arm64`), **macOS 14 Sonoma+**.

## Preview and generate an example

Run these commands in a parent directory where `AppleFactory` and `FieldNotes` are available.
The example uses a minimal offline app, direct distribution and App Sandbox. Generation
requires no GitHub account, signing identity or network connection after checkout.

```bash
git clone https://github.com/ethancooke/AppleFactory.git
cd AppleFactory
Scripts/factory doctor
config="Scripts/tests/fixtures/configs/minimal-direct-sandboxed.json"
destination="$(dirname "$PWD")/FieldNotes"
Scripts/factory init --config "$config" --destination "$destination" --dry-run
Scripts/factory init --config "$config" --destination "$destination"
Scripts/factory verify --path "$destination" --quick
```

Preview lists the planned files and capabilities without creating a destination. For a custom
app, copy the example JSON to a file outside AppleFactory and use that file in both commands.
Choose a fresh absolute destination. See [the preset guide](docs/PRESETS.md) for `minimal`,
`desktop`, `menuBar` and the optional desktop integrations.

## Interactive setup

From the template root, choose a new folder and follow the prompts.

```bash
Scripts/setup.sh --preset minimal --destination "$(dirname "$PWD")/MyApp"
```

It asks a few questions (press Enter to accept a default):

| Question | Example | Notes |
|---|---|---|
| Display name | `Field Notes` | User-facing app name (`CFBundleDisplayName`). |
| Module name | `FieldNotes` | Valid Swift identifier — target, module, and executable name. |
| Bundle ID | `dev.example.FieldNotes` | Full reverse-DNS Apple `CFBundleIdentifier` (alphanumeric + hyphens). |
| Description | `Organize notes & ideas.` | One line; rendered into README and docs literally. |
| App Store category | `public.app-category.productivity` | Valid `LSApplicationCategoryType` (defaults to Utilities). |
| Distribution | `direct` or `appstore` | Defaults to `direct`. |
| App Sandbox | `true` or `false` | Defaults to `true` for both; App Store requires `true`. |
| Copyright holder | `Moss & Pine` | Defaults to `<DisplayName> contributors`. |
| GitHub `owner/repo` | `you/MyApp` | Optional. Omitted cleanly when blank (no stale CODEOWNERS). |

Use `--keep-scaffolding` only if you need reference copies of the template scripts and guides.
The full generator and tests stay upstream. Generate another app from the original template.

### Migrating from earlier versions

With no destination, setup creates a sibling directory named after the module. For an intentional change inside a clean template
clone, choose `Scripts/setup.sh --in-place`. Keep a backup first and resolve any preflight
warning by generating into a fresh destination. Setup leaves Git history and remotes unchanged. It never creates or publishes a repository.
A repository name sets project metadata. Review the resulting files and any existing remotes
before initializing a new Git repository or sharing the app.

In-place setup verifies a staged copy before replacing files. It checks for local edits again
before it starts replacing files and rolls back on reported errors or handled interrupts.
If a crash or power loss interrupts replacement, keep the sibling `.applefactory-<UUID>`
directory. Compare the files in `originals/` with the checkout and your backup before
recovering any missing files.

## After setup

From the generated project directory, run `Scripts/verify.sh` to check debug and release builds
and tests. Open the package with `xed .` or use `bash Scripts/dev-app.sh --no-open` for a local
signed bundle. Start with the SwiftUI entry point in `Sources/<ModuleName>/` and add UI-independent
code in `Sources/<ModuleName>Core/`. Review [development recipes](docs/DEVELOPMENT.md),
[privacy defaults](docs/PRINCIPLES.md) and [packaging](docs/RELEASING.md).

To have a coding agent create a new app, explicitly request setup in a fresh template clone.
The [agent workflow](docs/FINALIZE.md) also covers the legacy rebrand commands.

## Maintaining the upstream inventory

Only upstream maintainers should refresh `Scripts/lib/template-manifest.json`. Review the diff
and every new file first. Include shared app inputs in `generationFiles`. List generator
assets, tools and tests in `scaffoldingFiles` with an empty digest for new entries. Use
`retainedFiles` for the subset of scaffolding allowed into projects that keep reference files.
Keep local notes, secrets and caches out of all three lists. Rename or remove obsolete entries
explicitly. The manifest itself is handled separately.

Run `swift Scripts/lib/template_ops.swift refresh-manifest` in a reviewed upstream tree, then
`swift Scripts/lib/template_ops.swift verify-manifest` and `Scripts/test-rename.sh`.
Verification is read-only. Never refresh checksums to bypass an edited-file warning in an app.
