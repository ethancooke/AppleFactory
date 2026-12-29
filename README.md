# AppleFactory

A **macOS app template** for Apple Silicon. Generate a SwiftUI app with Swift 6 strict
concurrency, local tests and a signed app bundle. Start with a minimal window, a desktop
text inspector or a menu bar app. New projects use App Sandbox and run offline by default.

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#whats-baked-in)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-orange?logo=apple)](#whats-baked-in)
[![Swift 6](https://img.shields.io/badge/Swift-6-orange?logo=swift)](Package.swift)

## Start your own app

Clone AppleFactory and run this example from a directory with room for two new folders.
It previews, generates and tests a sandboxed **Field Notes** app in a sibling directory.
No credentials are needed.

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

For your own app, copy the sample config outside the template and customize the app identity,
description and destination before previewing. For interactive setup, run this from AppleFactory
and choose a fresh destination.

```bash
Scripts/setup.sh --preset minimal --destination "$(dirname "$PWD")/MyApp"
```

Choose from three presets (`minimal`, `desktop`, `menuBar` — see [`docs/PRESETS.md`](docs/PRESETS.md))
and optional desktop integrations (`appIntents`, `onDeviceSummarization`). Full walkthrough and
migration notes: **[`INSTRUCTIONS.md`](INSTRUCTIONS.md)**.

### Prefer an AI to do it?

Open the template in Claude Code, Cursor, Grok, or opencode and **explicitly ask** to create or
set up a new app (agent entry points require explicit app-creation intent and never trigger
automatically during maintenance or review). Entry points live in
[opencode](.opencode/skills/finalize-template/SKILL.md),
[Cursor](.cursor/rules/finalize-template.mdc), [Grok](.grok/skills/finalize-template/SKILL.md),
and [Claude Code](CLAUDE.md); the canonical workflow is [`docs/FINALIZE.md`](docs/FINALIZE.md).

### Legacy in-place rebrand

Use these compatibility commands only in a separate, disposable template clone.

```bash
Scripts/rename.sh --module "MyApp" --bundle-id "com.myapp.MyApp" --display-name "My App"
Scripts/finalize.sh --app "MyApp" --category "public.app-category.utilities" \
  --distribution direct --sandbox true
Scripts/strip-scaffolding.sh "MyApp"
swift build && swift test
```

From the generated app directory, run the matching product with `swift run FieldNotes`
(or `swift run MyApp` in the legacy example), build an ad-hoc
signed local `.app` with `bash Scripts/dev-app.sh --open`, or open in Xcode with `xed .`.

## What's baked in

- **Swift Package Manager** layout (`Package.swift`) — no committed `.xcodeproj`. Builds from the
  CLI (`swift build`/`swift test`/`swift run`) and opens in Xcode with `xed .`.
- **Swift 6 strict concurrency** — `actor` for mutable state, `Sendable` value types for models,
  `@MainActor @Observable` view models. The app target matches Xcode 26's Approachable
  Concurrency defaults (`defaultIsolation(MainActor.self)`); the core library stays nonisolated.
- **SwiftUI-first** with `@main` `App`; AppKit only where SwiftUI is insufficient.
- **macOS 14 Sonoma+** deployment target (enables the `@Observable` macro, modern concurrency).
- **Apple Silicon only (arm64)** — CI rejects `x86_64` slices.
- **Multi-module**: `AppTemplate` (executable, UI) + `AppTemplateCore` (library, UI-agnostic logic).
- **Unified generator (`Scripts/factory`)** — `schemaVersion: 1` JSON config validation, dry-run
  preview, deterministic generation, offline `doctor`, `verify`, `audit-privacy`, and `package`.
- **Three native presets** (`minimal`, `desktop`, `menuBar`) plus optional desktop integrations
  (`appIntents`, `onDeviceSummarization`) — zero third-party dependencies in default apps.
- **Privacy & capability catalog** (`Scripts/lib/capabilities.json`, `Scripts/add-permission.sh`,
  `Scripts/lib/privacy_tool.swift`) — macOS 14+ plist and entitlement mappings, conflict
  guards, atomic dual-plist rollback, `PrivacyInfo.xcprivacy` audit, and opt-in Keychain/OSLog
  recipes.
- **Default sandboxed posture & safe distribution** ([`Scripts/dev-app.sh`](Scripts/dev-app.sh),
  [`Scripts/release.sh`](Scripts/release.sh)): defaults to **direct distribution with App Sandbox
  enabled** (`sandbox: true`), explicit opt-out for unsandboxed direct utilities, and App Store
  preparation (`sandbox: true`, Xcode Archive). Separates non-publishable local ad-hoc bundles
  (`dist/local/`) from notarized distributable releases (`dist/release/`).
- **CI** (`.github/workflows/`): `build.yml` (build + test + arm64 verify + clean artifact-consumer
  bundle probe), `release.yml` (3-job least-privilege SHA-pinned workflow), plus template-only
  `rebrand-smoke.yml` and `matrix.yml`.
- **Community files**: `LICENSE` (Apache 2.0), `NOTICE`, `CONTRIBUTING.md`, `PRIVACY.md`,
  `SECURITY.md`, `AGENTS.md`, issue/PR templates, and `dependabot.yml`.
- **Design compass**: [`docs/PRINCIPLES.md`](docs/PRINCIPLES.md) — privacy-first, offline-by-default,
  least-privilege, safe-by-default principles that guide how apps built on this template are designed.
- **Docs**: [`docs/PRESETS.md`](docs/PRESETS.md), [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md),
  [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md), [`docs/PERFORMANCE.md`](docs/PERFORMANCE.md),
  [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md),
  [`docs/PRIVACY_RECIPES.md`](docs/PRIVACY_RECIPES.md), [`docs/SHORTCUTS.md`](docs/SHORTCUTS.md),
  [`docs/ON_DEVICE_AI.md`](docs/ON_DEVICE_AI.md), [`docs/RELEASING.md`](docs/RELEASING.md),
  [`docs/GETTING_STARTED.md`](docs/GETTING_STARTED.md),
  [`docs/MAINTAINING.md`](docs/MAINTAINING.md), [`docs/PRINCIPLES.md`](docs/PRINCIPLES.md).

## Repository layout

```
AppleFactory/
├── Package.swift                # SPM manifest (Swift 6.2 tools, macOS 14+)
├── README.md  INSTRUCTIONS.md  CONTRIBUTING.md  PRIVACY.md  SECURITY.md  AGENTS.md
├── CLAUDE.md                    # AI finalize entry point (Claude Code); see also .opencode/ .cursor/ .grok/
├── LICENSE  NOTICE              # Apache 2.0 + attribution
├── .gitignore  .editorconfig    # ignore rules + editor defaults
├── .swift-format                # swift-format config (optional formatting)
├── .github/                     # CI workflows, issue/PR templates, dependabot
│   ├── workflows/build.yml      #   build + test + arm64-only verify
│   ├── workflows/release.yml    #   sign + notarize + draft GitHub release (opt-in)
│   ├── workflows/rebrand-smoke.yml #  rebrand + finalize + strip smoke test (finalize scaffolding)
│   └── ISSUE_TEMPLATE/  PULL_REQUEST_TEMPLATE.md  dependabot.yml  CODEOWNERS
├── opencode.json  .claude/      # agent bash-permission allowlists (opencode / Claude Code)
├── .opencode/  .cursor/  .grok/ # per-tool finalize entry points (point back to docs/FINALIZE.md)
├── Scripts/
│   ├── setup.sh                 # interactive project generation
│   ├── rename.sh                # rebrand the template placeholders to your app name
│   ├── finalize.sh              # post-rename: repo URL, category, copyright, sandbox
│   ├── strip-scaffolding.sh     # finalize cleanup: slim CLAUDE/AGENTS/README, remove scaffolding
│   ├── add-permission.sh        # add an NS*UsageDescription + entitlement from a baked-in table
│   ├── verify.sh                # quiet build + release build + test gate
│   ├── test-rename.sh           # smoke test: rename + finalize + strip build clean, assert no dangling refs
│   ├── format.sh                # optional Swift formatting (swift format; not a CI gate)
│   ├── check-updates.sh         # maintenance audit: deprecations, stale CI/actions, toolchain drift
│   └── release.sh               # build → assemble .app → sign → notarize → dmg/zip + checksums
├── Resources/
│   ├── Info.plist               # app bundle metadata
│   ├── Entitlements.plist       # hardened-runtime entitlements (App Sandbox enabled by default)
│   ├── AppIcon.icns             # placeholder app icon
│   └── AppIcon-source-1024.png  # editable icon source
├── Sources/
│   ├── AppTemplate/             # @main SwiftUI app (executable target)
│   │   ├── AppTemplateApp.swift #   App + lifecycle
│   │   ├── ContentView.swift    #   sample view
│   │   ├── ViewModels/          #   @MainActor @Observable view model
│   │   └── Support/             #   app delegate (activation policy, quit handling)
│   └── AppTemplateCore/         # UI-agnostic logic (library target — no SwiftUI/AppKit)
│       ├── Models/              #   Sendable value-type models
│       └── Services/            #   actor-isolated services
├── Tests/
│   ├── AppTemplateCoreTests/    # Swift Testing suites for the core library
│   └── AppTemplateTests/        # Swift Testing suites for the app target (view model)
└── docs/
    ├── ARCHITECTURE.md          # layering + concurrency model
    ├── DEVELOPMENT.md           # recipes + anti-patterns for adding features
    ├── RELEASING.md             # signing, notarization, CI release setup
    ├── GETTING_STARTED.md       # build, run, test, open in Xcode
    ├── FINALIZE.md              # canonical AI-guided rebrand/finalize workflow
    ├── MAINTAINING.md           # keeping the template current (toolchain, CI, deps, Apple guidance)
    └── PRINCIPLES.md            # design compass: privacy-first, least privilege, safe-by-default
```

## Building the upstream sample

- **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain).
- **Deployment target:** Apple Silicon (`arm64`), **macOS 14 Sonoma+**.

```bash
swift build                      # debug
swift build -c release           # release
swift test                       # unit tests
swift run AppTemplate            # launch bare GUI executable (not a .app bundle)
bash Scripts/dev-app.sh --open   # build, ad-hoc sign, verify, and launch local .app
```

Use `bash Scripts/release.sh --mode local` for local ad-hoc builds in `dist/local/`.
Developer ID releases require explicit `--mode release` and credentials. See [release
instructions](docs/RELEASING.md).

Keep each output directory's hidden `.applefactory-artifacts.json` receipt. For older or
edited artifacts, pass a fresh `--output-dir` to preserve the existing build.

## License

[Apache License 2.0](LICENSE).
