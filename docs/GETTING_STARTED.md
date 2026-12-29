# Getting started

A fast walkthrough from clone to running app.

## Requirements

- **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain).
- **Deployment target:** Apple Silicon (`arm64`), **macOS 14 Sonoma+**.

## 1. Preview and generate a new app

From a directory with room for two new folders, generate the sandboxed Field Notes example.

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

For your own project, copy the sample config outside the template, edit the identity fields
and choose a fresh absolute destination outside the template. The generator rejects paths
containing `..` and existing destinations.

For interactive setup, run `Scripts/setup.sh --preset minimal` from AppleFactory. It creates a
sibling named after the module. Use `--destination` for a different location. Reserve
`--in-place` for a clean, disposable clone that you intend to replace. See
[PRESETS.md](PRESETS.md) for the three presets.

A display name such as `SwiftUI` is fine. Use a distinct module name such as `SwiftUIApp`
so the app and its Core and test targets can import their dependencies.

## 2. Build and run

From the template directory after generating Field Notes, switch to the new project.

```bash
cd "$destination"
swift build
swift test
swift run FieldNotes
```

Use `xed .` to open this directory in Xcode. The bare executable launched by `swift run`
does not carry the bundle's entitlements. Test actual permission behavior with a signed
`.app` as described below.

## 3. Write your app

- Add models and actor services alongside `AppIdentity` in `Sources/FieldNotesCore/`.
- Replace the placeholder view in `Sources/FieldNotes/ContentView.swift`.
- Test behavior in `Tests/FieldNotesCoreTests/` and `Tests/FieldNotesTests/`.
- Review `Scripts/add-permission.sh --list` before introducing a permissioned API.
  Document each capability and its purpose in `PRIVACY.md`.
- Add SwiftPM dependencies in `Package.swift` and list their licenses in `NOTICE`.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the layering rules and [AGENTS.md](../AGENTS.md)
for the coding conventions.

## 4. Local bundle & release

```bash
# local ad-hoc signed debug .app (.build/dev-app/, interactive testing with entitlements):
bash Scripts/dev-app.sh --open

# local ad-hoc .dmg/.zip (non-publishable, lands in dist/local/):
bash Scripts/release.sh --mode local

# signed + notarized + stapled direct release (lands in dist/release/):
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_KEYCHAIN_PROFILE="myapp-notary" \
bash Scripts/release.sh --mode release
```

Local ad-hoc artifacts land in `dist/local/` (`publishable: false`); distributable direct releases
land in `dist/release/` (`publishable: true`). For CI release setup and App Store Archive
preparation, see [`RELEASING.md`](RELEASING.md).
