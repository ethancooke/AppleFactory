# AGENTS.md — guidance for AI coding agents (opencode, etc.)

## Creating a new app from this template (explicit intent only)

Only run the finalization workflow in [`docs/FINALIZE.md`](docs/FINALIZE.md) when **both** of the
following are true:

1. The user **explicitly asks** to create, set up, rebrand, or finalize a new app from this
   template, **and**
2. This repository is still in its un-rebranded template state (`Scripts/rename.sh` and
   `Sources/AppTemplate/` both exist).

**Never trigger finalization or rebranding during template review, auditing, bug fixes,
maintenance, documentation updates, or feature development on AppleFactory itself.** When working
on AppleFactory itself, preserve its template name, placeholders (`AppTemplate`,
`com.example.AppTemplate`), and setup scripts, and run any mutating setup or rebrand tests only
inside disposable temporary directories (`mktemp -d`).

If `Sources/AppTemplate/` has already been renamed away or the finalization scripts are gone, the
template is already finalized — skip this section.

## Project

AppTemplate is a **macOS app template** (deployment target: Apple Silicon, macOS 14+; build host:
Apple Silicon, Xcode 26+ / Swift 6.2+). Swift 6 strict concurrency. SwiftUI-first. Swift Package
Manager layout. Preview and generate a new app into a clean destination with
`Scripts/factory init --config <file> --destination <path> --dry-run` (or interactively with
`Scripts/setup.sh`), choosing the `minimal`, `desktop`, or `menuBar` preset.

## Commands

- Build (debug): `swift build`
- Build (release): `swift build -c release`
- Run the GUI (bare executable): `swift run AppTemplate` (after generation, use your module name)
- Local ad-hoc signed `.app` bundle (with entitlements & `PrivacyInfo.xcprivacy`): `bash Scripts/dev-app.sh --no-open` (or `--open`)
- Run all tests: `swift test`
- Run a single suite: `swift test --filter AppTemplateCoreTests`
- Open in Xcode: `xed .`
- Verify (build + release build + test, quiet): `Scripts/verify.sh` (`--quick` skips the release build)
- Check local toolchain & prerequisites offline: `Scripts/factory doctor --json`
- Preview a new app without writing files: `Scripts/factory init --config <file> --destination <path> --dry-run --json`
- Generate a new app into a new directory: `Scripts/factory init --config <file> --destination <path>`
- Audit permissions, entitlements, and privacy manifest: `Scripts/factory audit-privacy --json`
- Maintenance audit (deprecations, stale CI/actions, toolchain drift): `Scripts/check-updates.sh` (see [`docs/MAINTAINING.md`](docs/MAINTAINING.md))
- Add a permission (Info.plist + entitlement, from `Scripts/lib/capabilities.json`): `Scripts/add-permission.sh <permission> "<reason>"` (`--list` shows slugs)
- Interactive bootstrap (delegates to `Scripts/factory`): `Scripts/setup.sh` (see [`INSTRUCTIONS.md`](INSTRUCTIONS.md))
- Legacy in-place rebrand: `Scripts/rename.sh --module "MyApp" --bundle-id "com.myapp.MyApp" --display-name "My App"`
- Smoke-test the rebrand: `Scripts/test-rename.sh`
- Cross-project acceptance matrix (M1–M10): `Scripts/tests/test-matrix.sh --mode pr` (or `--mode full`)
- Format Swift (optional, not a gate): `Scripts/format.sh` (`--lint` to check only)
- Local ad-hoc `.dmg`/`.zip` package (non-publishable, `dist/local/`): `bash Scripts/release.sh --mode local`
- Distributable signed + notarized release (`dist/release/`): `bash Scripts/release.sh --mode release`

The only hard gate is the Swift 6 compiler in strict concurrency mode (`swift build`) — there is no
lint gate. Formatting via `Scripts/format.sh` (toolchain `swift format`, config `.swift-format`) is
available but optional and not enforced by CI. Always ensure `swift build` and `swift test` pass
before finishing a task.

### Agent tool permissions

Committed defaults in [`opencode.json`](opencode.json) and [`.claude/settings.json`](.claude/settings.json)
allow only read-only and verification commands (`swift build`, `swift test`, `swift package describe`,
`swift package show-dependencies`, `swift format`, `Scripts/verify.sh`, `Scripts/format.sh`,
`Scripts/check-updates.sh`, `Scripts/test-rename.sh`, `git status`, `git diff`, `git log`, `git show`).
Commands that execute compiled code, modify permissions, change branches, or launch Xcode
(`swift run`, `Scripts/add-permission.sh`, `git branch`, `xed`) require explicit confirmation by
default. To opt into broader local permissions without weakening repository defaults, copy
[`.claude/settings.local.json.example`](.claude/settings.local.json.example) to
`.claude/settings.local.json` (git-ignored) or add user-level overrides in your local opencode config.

## Conventions

- **Swift 6 strict concurrency**: prefer `actor` for mutable state; make model types `Sendable`
  structs/enums. No global mutable state. The app target defaults to `@MainActor` isolation
  (Xcode 26 / Swift 6.2 Approachable Concurrency); `AppTemplateCore` stays nonisolated.
- **UI uses the `@Observable` macro** (macOS 14+) — not `ObservableObject`/`@Published`.
- **No comments in source unless they explain non-obvious *why*.** No emoji in source.
- **Keep the core UI-agnostic**: `AppTemplateCore` must not import `SwiftUI`/`AppKit`. UI lives only
  in the `AppTemplate` executable target.
- Match the density and idiom of the surrounding code.
- **Adding a feature?** See [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) for where things go, worked
  recipes (model / service / screen / dependency / permission / test), the definition of done, and
  the anti-patterns to avoid.
- **Product/design decisions** (privacy, permissions, networking, persistence, destructive actions)
  follow the compass in [`docs/PRINCIPLES.md`](docs/PRINCIPLES.md): privacy-first, offline-by-default,
  least privilege, safe-by-default. Cross a default only deliberately, minimally, and with disclosed consent.

## Layout cheat sheet

- `Sources/AppTemplate` — `@main` SwiftUI app + views + `@Observable` view model + app delegate.
- `Sources/AppTemplateCore` — UI-agnostic models + actor-isolated services (no `SwiftUI`/`AppKit`).
- `Tests/AppTemplateCoreTests` — Swift Testing suites for the core library.
- `Tests/AppTemplateTests` — Swift Testing suites for the app target (e.g. the `@MainActor` view model).
- `Resources/` — `Info.plist`, `Entitlements.plist`, app icon for the hand-assembled `.app`.
- `Scripts/` — `factory` (unified config-driven generator & CLI), `setup.sh` (interactive wrapper),
  `rename.sh` / `finalize.sh` / `strip-scaffolding.sh` (legacy in-place rebrand & safe cleanup),
  `add-permission.sh` (SDK-verified capability catalog writer), `dev-app.sh` (local ad-hoc signed
  debug `.app`), `release.sh` (separated `dist/local/` vs `dist/release/` packager), `verify.sh`,
  `test-rename.sh`, `format.sh`, `check-updates.sh`, `social-preview.swift`, `lib/` (shared Swift
  & shell helpers), and `tests/` (template-only regression & matrix suites).
- `Templates/` — pluggable presets (`Presets/minimal`, `Presets/desktop`, `Presets/menuBar`),
  optional desktop integrations (`Integrations/appIntents`, `Integrations/onDeviceSummarization`),
  and standalone privacy recipes (`Recipes/Privacy`).
- `Tools/` — template-only `FactoryCLI` generator package and `Benchmarks` release harness (kept
  outside root `Package.swift` and excluded from generated apps).
- `docs/` — architecture, presets, development (recipes), performance, troubleshooting, privacy
  recipes, shortcuts, on-device AI, releasing, getting started, maintaining, principles.

## Distribution

Newly generated apps default to **direct distribution with App Sandbox enabled**
(`"distribution": "direct", "sandbox": true`), signed with a Developer ID + hardened runtime and
notarized for direct (non-App-Store) distribution. Direct utilities may opt out of sandboxing
explicitly (`"sandbox": false`), while App Store preparation requires App Sandbox enabled
(`"distribution": "appstore", "sandbox": true`) and uses Xcode Archive / App Store Connect rather
than direct publishing scripts. Local ad-hoc builds land in `dist/local/` (`publishable: false`);
distributable direct releases require full Developer ID + notarization + Gatekeeper verification and
land in `dist/release/` (`publishable: true`). See [`docs/RELEASING.md`](docs/RELEASING.md).

## When extending

- Add SPM dependencies in `Package.swift` and list their licenses in `NOTICE`.
- Add new library targets beside `AppTemplateCore` and keep them UI-agnostic.
- Add usage-description keys to `Resources/Info.plist` for any permissioned API (camera, mic,
  location, etc.) and the matching entitlements in `Resources/Entitlements.plist`.
- If you target the App Store instead of direct distribution, enable App Sandbox in
  `Entitlements.plist` and drop the notarization step from the release pipeline.
