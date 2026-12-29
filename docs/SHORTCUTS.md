# App Intents & Shortcuts Guide

This guide documents the optional **App Intents** integration (`appIntents`) available for the
**desktop** preset. Ordinary apps generated with `"integrations": []` contain no `AppIntents`
source files, framework imports, or Shortcuts metadata.

> **Shortcuts discovery is experimental.** The local tests check the intent, its packaged
> metadata and the signed artifacts. Verify discovery and execution in Shortcuts with the app
> both open and closed before shipping. See the [manual checklist](#manual-gui-check).

---

## 1. Enabling the integration

Enable `"appIntents"` in your generation config when using the `desktop` preset:

```json
{
  "preset": "desktop",
  "integrations": ["appIntents"]
}
```

The `minimal` and `menuBar` presets intentionally reject `"appIntents"` so lightweight apps stay
free of optional example actions.

Generation adds the boolean `AppleFactoryAppIntents` with value `true` to `Resources/Info.plist`.
It also includes the metadata helper and these Swift files.

- `Sources/<Module>/Integrations/AppIntents/AnalyzeTextIntent.swift`
- `Tests/<Module>Tests/Integrations/AppIntents/AnalyzeTextIntentTests.swift`

---

## 2. Exposed action and architecture

`AnalyzeTextIntent` shares the exact same Core service (`LocalTextAnalyzer` in `<Module>Core`) as
the desktop inspector UI, with zero UI or model dependencies:

- **Action title:** `Analyze Text` (`AnalyzeTextIntent`)
- **Input parameter:** `text: String` (explicitly provided by the caller or Shortcuts workflow)
- **Background mode:** `openAppWhenRun = false` so Shortcuts can execute the intent without
  opening a window or instantiating `TextInspectorViewModel`
- **Typed result:** `TextAnalysisIntentResult` (`TransientAppEntity`) exposing:
  - `wordCount` (`Int`)
  - `characterCount` (`Int`)
  - `lineCount` (`Int`)
  - `estimatedReadingTimeSeconds` (`Int`)
  - `readingTimeSummary` (`String`)
  - `repeatedWords` (`[String]`, formatted `"word (count)"` in stable Core order)
  - `summary` (`String`, accessible spoken/display summary also returned in `IntentDialog`)
- **App Shortcuts provider:** `<Module>ShortcutsProvider` (`AppShortcutsProvider`) offering starter
  phrases referencing `\(.applicationName)`:
  - `"Analyze text in \(.applicationName)"`
  - `"Count words with \(.applicationName)"`
- **Testability:** `AnalyzeTextIntent.execute(text:analyzer:)` and `perform(using:)` accept any
  `TextAnalyzing` conforming type, allowing deterministic unit tests for custom limits and
  cooperative cancellation without launching Shortcuts or opening windows.

---

## 3. Privacy boundaries

Consistent with [PRINCIPLES.md](PRINCIPLES.md) and [../PRIVACY.md](../PRIVACY.md):

- **Explicit input only:** `AnalyzeTextIntent` analyzes only the `text` parameter passed to it. It
  never reads the clipboard, inspects open windows, or persists input to disk.
- **Offline and dependency-free:** Execution runs locally through `LocalTextAnalyzer` on a
  non-main-actor `@concurrent` boundary with no network calls and no AI/model frameworks.
- **No new permissions or entitlements:** Adding `appIntents` adds zero `Info.plist` usage
  descriptions and zero new entitlements (default App Sandbox remains the only entitlement).
- **Privacy-safe errors:** `AnalyzeTextIntentError` (`emptyInput`, `inputTooLarge`,
  `invalidConfiguration`) reports only validation status and character counts — never raw user
  text — and cooperative `CancellationError` propagates cleanly.

---

## 4. Metadata extraction (`Metadata.appintents`)

macOS discovers App Intents from a packaged `.app` bundle via
`Contents/Resources/Metadata.appintents/extract.actionsdata` and `version.json`, paired with the
compiled Mach-O binary linking `AppIntents.framework`.

### Building with the packaging scripts

Select full Xcode with the App Intents metadata processor installed. A bare `swift build`
compiles the Swift code only. For opted-in projects, both packaging scripts extract metadata
using the current build configuration, scratch products and deployment target. They check
the staged executable against the metadata before signing and verify the signed bundle
again. A missing helper or processor stops assembly and preserves the prior build.

Run these commands from the generated project root.

```sh
bash Scripts/dev-app.sh --no-open
bash Scripts/release.sh --mode local
bash Scripts/lib/verify-archives.sh dist/local
```

The last command verifies the original ZIP and mounts the DMG read-only. To inspect a single
signed app, including one copied away from the build machine, run the following command.

```sh
module="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' Resources/Info.plist)"
bash Scripts/lib/verify-appintents-metadata.sh verify --app "dist/local/$module.app" --json
```

Verification reads the bundle without running SwiftPM, writing metadata or re-signing.
The isolated signing job also checks the staged archive against its executable before
applying the Developer ID signature. See [RELEASING.md](RELEASING.md) for distribution.

Earlier templates instructed developers to run `extract --app ... --resign`. Rebuild from
the project instead. For standalone metadata inspection, use `extract --output-dir` with
a fresh directory. Extraction refuses to replace existing metadata or modify a signed app.

### What `verify` checks

`Scripts/lib/verify-appintents-metadata.sh verify` fails fast when metadata is absent or invalid,
and checks:

1. `Metadata.appintents/version.json` and `extract.actionsdata` exist and parse as valid JSON.
2. `actions.AnalyzeTextIntent` declares `isDiscoverable == true`, `openAppWhenRun == false`,
   non-optional `text` parameter, and `TextAnalysisIntentResult` output entity.
3. `entities.TextAnalysisIntentResult` declares `transient == true`, discoverability enabled, and
   all seven expected properties.
4. `autoShortcuts` registers `AnalyzeTextIntent` with phrases containing `${applicationName}`.
5. When given `--app`, the executable links `AppIntents.framework`, contains the extracted Swift
   mangled type symbol, and passes `codesign --verify --strict`.

---

## 5. Verification status and manual Shortcuts checklist

### Automatically verified (headless CI / local Mac)

Verified on Apple Silicon macOS 26.6.2 with Xcode 26.5 (Swift 6.3.2) targeting `.macOS(.v14)`:

- Debug and release builds under Swift 6 strict concurrency + Approachable Concurrency with zero
  warnings.
- Unit tests (`AnalyzeTextIntentTests`): valid text metrics and dialog, singular summary
  formatting, blank/whitespace rejection, oversized rejection without raw text leakage, in-flight
  cancellation, pre-cancellation, and headless detached execution off `@MainActor`.
- CLI metadata extraction producing `Metadata.appintents` (`version: "3.0"`, `toolsVersion:
  "17F42"`) matching macOS system app bundle layout, embedded into `Contents/Resources/` and
  passing `codesign --verify --deep --strict`.
- Privacy audit confirming zero added permissions or entitlements.

### Manual GUI check

Automated headless tests cannot safely mutate a developer's Shortcuts library or prove LaunchServices
indexing across user accounts. Before shipping an App Intents feature to end users, verify
interactively on a Mac:

1. Build with `bash Scripts/dev-app.sh --no-open` and open the signed app in Finder once
   to register the bundle with LaunchServices.
2. **App closed:** Quit the app completely, open **Shortcuts.app**, search for **Analyze Text**
   under the app's name, pass sample text, and run it. Confirm it returns the structured metrics
   and spoken/display summary **without** opening a main window.
3. **App open:** Launch the app with an inspector window open, run the shortcut again with
   different text, and confirm the shortcut result does not overwrite or disturb the window's
   editor state.
4. **Error handling:** Run the shortcut with blank text (`"   "`) and confirm Shortcuts displays
   `"Provide non-empty text to analyze."` cleanly.

See [ARCHITECTURE.md](ARCHITECTURE.md) and [DEVELOPMENT.md](DEVELOPMENT.md) for overall project
structure and testing conventions.
