# Choosing & Customizing Presets

AppleFactory ships three native macOS presets — `minimal`, `desktop`, and `menuBar`. All three
share the same architectural foundations:

- **Deployment target:** Apple Silicon (`arm64`), **macOS 14 Sonoma** or later.
- **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain).
- **Concurrency & layering:** Swift 6 strict concurrency, Approachable Concurrency, `@MainActor`
  default isolation on the executable target, and a UI-agnostic Core library (`SwiftUI`/`AppKit`
  never imported in Core).
- **Privacy & dependencies:** Offline-by-default, zero third-party dependencies, no automatic
  clipboard reading, no background polling, and no login-item registration by default. See
  [PRINCIPLES.md](PRINCIPLES.md) and [PRIVACY.md](../PRIVACY.md).

Select `minimal`, `desktop` or `menuBar` as the `preset` in your version 1 config before
generation. Interactive setup defaults to `minimal` and creates a sibling directory named
for the module. Each generated project includes only the selected app and its requested
integrations. See the upstream template's `Templates/Presets/README.md` for the manifest schema.

---

## When to choose each preset

| Preset | Best for | Included UI & Core | Default `LSUIElement` |
|---|---|---|---|
| `minimal` | Starting from a blank canvas with no sample feature code to delete. | Single `WindowGroup`, minimal `ContentView`, `AppIdentity`, `AppLifecyclePolicy`, `AppResourceBundle`. | Not set (`false`) |
| `desktop` | Multi-window document or workspace apps that want a working reference pattern for off-main-actor async work, cancellation, accessibility, and packaged resources. | Multi-window SwiftUI text inspector, `@Observable` view model, `@concurrent` offline Core analysis, packaged resource lookup, `AppDelegate` desktop lifecycle. | Not set (`false`) |
| `menuBar` | Lightweight macOS menu bar utilities that stay out of the Dock and open on demand from the status bar. | Native `MenuBarExtra` (`.window` style), offline quick scratchpad (`QuickScratchpadModel`), `Settings` scene, `AppLifecyclePolicy`, `AppResourceBundle`. | `true` |

Choose **`minimal`** when you already know your app's screens and want the smallest possible
starting point. Choose **`desktop`** when you want an end-to-end Swift 6 async/UI/resource example
to adapt. Choose **`menuBar`** for status-bar utilities where a Dock icon or empty window at launch
would be unwanted.

---

## How to replace the example code cleanly

All presets keep `AppResourceBundle` (for portable `.app` resource resolution) in
`Sources/<Module>Core/`, and `minimal` / `menuBar` also include `AppLifecyclePolicy` (for testable
activation and window-close behavior). Keep those helpers when replacing example features.

### `minimal`

There is no sample workflow to delete:

1. Add your `Sendable` models and `actor` services alongside `AppIdentity` in
   `Sources/<Module>Core/`.
2. Replace the placeholder stack in `Sources/<Module>/ContentView.swift` with your root view.
3. Add matching Swift Testing suites in `Tests/<Module>CoreTests/` and `Tests/<Module>Tests/`.

### `desktop`

1. Replace the offline text-inspector models and analysis service in `Sources/<Module>Core/` with
   your domain types, keeping CPU-heavy work off `@MainActor`.
2. Replace the inspector views and view model in `Sources/<Module>/` while keeping the `@Observable`
   and dependency-injection patterns.
3. Remove or replace the sample bundled text resource and update `Package.swift` target resources
   if your app ships different assets.
4. Update unit tests in `Tests/<Module>CoreTests/` and `Tests/<Module>Tests/`.

### `menuBar`

1. Replace `QuickScratchpadModel.swift` in `Sources/<Module>Core/` with your utility's pure
   Foundation model/service logic.
2. Replace `MenuBarViewModel.swift` and `MenuBarContentView.swift` in `Sources/<Module>/` while
   keeping:
   - The `MenuBarExtra` label's VoiceOver accessibility label.
   - Keyboard shortcuts (`Cmd+,` for Settings, `Cmd+Q` for Quit).
   - An obvious `Quit <AppName>` button (since `LSUIElement = true` hides the standard menu bar
     application menu).
3. Adapt `SettingsView.swift` to expose only real preferences. Do not add background polling or
   `SMAppService` login-item registration unless the user explicitly opts in.
4. Update `Tests/<Module>CoreTests/` and `Tests/<Module>Tests/`.

See [ARCHITECTURE.md](ARCHITECTURE.md) and [DEVELOPMENT.md](DEVELOPMENT.md) for recipes and
layering rules.

---

## Lifecycle & activation policy by preset

`minimal` and `menuBar` model launch, activation, and close behavior in a pure Foundation value type
— `AppLifecyclePolicy` — while `desktop` encodes its multi-window lifecycle directly in
`AppDelegate` (covered by `TextInspectorViewModelTests`), so lifecycle rules stay testable in Swift
Testing without launching `NSApplication`.

| Preset | Presentation style | `Info.plist` `LSUIElement` | Terminates when last window closes | Reopens window on Dock click | Bare `swift run` activation | Packaged `.app` activation |
|---|---|---|---|---|---|---|
| `minimal` | `.standardWindow` | Omitted (`false`) | `true` | `false` | Forces `.regular` + `activate()` | System default (no override) |
| `desktop` | `.standardWindow` | Omitted (`false`) | `false` | `true` | Forces `.regular` + `activate()` | System default (no override) |
| `menuBar` | `.menuBarAccessory` | `true` | `false` | `false` | Sets `.accessory` (no Dock icon) | Sets `.accessory` (reinforces `LSUIElement`) |

### Why bare `swift run` behaves differently from a `.app` bundle

- **Bare SwiftPM execution (`swift run <Module>`)** runs a standalone Mach-O binary outside a
  `.app` bundle without an `Info.plist`. macOS treats such processes as background executables by
  default, so standard-window apps can launch behind other windows without a menu bar or Dock icon.
  `AppLifecyclePolicy.shouldForceRegularActivationOnLaunch` returns `true` **only** when
  `presentation == .standardWindow && !AppResourceBundle.isPackagedApp()`.
- **Packaged `.app` bundles** (via [Scripts/dev-app.sh](../Scripts/dev-app.sh),
  [Scripts/release.sh](../Scripts/release.sh), or Xcode) carry `Contents/Info.plist` and let
  Launch Services assign the normal activation policy. `shouldForceRegularActivationOnLaunch` is
  `false`, so packaged builds never override macOS activation behavior.
- **Menu bar utilities (`menuBar`)** set `LSUIElement = true` in `Resources/Info.plist` AND apply
  `NSApp.setActivationPolicy(.accessory)` via `AppDelegate` on launch. That guarantees no unintended
  Dock icon or empty window appears under either Finder `.app` launches or bare `swift run`, and
  closing the `Settings` window never terminates the status-bar process
  (`terminateAfterLastWindowClosed == false`).

---

## Manual verification checklist: Finder `.app` vs bare `swift run`

Automated Swift Testing suites verify `AppLifecyclePolicy`, `QuickScratchpadModel`, view models,
`Info.plist` keys, entitlements, and bundle signatures headlessly. Before shipping a release, run
this quick interactive check on an Apple Silicon Mac for both execution paths:

```bash
# Path A: Local ad-hoc signed .app bundle (tests real Info.plist, LSUIElement, and entitlements)
bash Scripts/dev-app.sh --open
# Or open the resulting .app directly from Finder.

# Path B: Bare SwiftPM executable (tests development ergonomics outside a .app bundle)
swift run <Module>
```

Verify each action for your preset under **both** Path A (Finder / `.app`) and Path B
(`swift run`):

| Check | `minimal` | `desktop` | `menuBar` |
|---|---|---|---|
| **Launch** | Main window appears in front; Dock icon visible. | Main window appears in front; Dock icon visible; no stale demo errors. | Status item appears in macOS menu bar; **no** Dock icon; **no** empty window opens. |
| **Open** | Window renders cleanly and accepts focus. | `Cmd+N` opens an independent window with its own state. | Clicking the menu bar icon opens the popover with accessible controls and keyboard focus. |
| **Close** | Closing the window (`Cmd+W` or red button) quits the app. | Closing the last window keeps the app running in the Dock. | Closing the popover (click outside or `Esc`) or closing Settings keeps the status item running. |
| **Reopen** | Relaunching from Finder opens a fresh window cleanly. | Clicking the Dock icon reopens a window when none are visible. | Clicking the status item reopens the popover immediately with current in-memory state. |
| **Settings** | N/A unless you add a `Settings` scene. | `Cmd+,` opens Settings cleanly if present. | Clicking **Settings...** or pressing `Cmd+,` inside the popover opens Settings in front; closing Settings does not quit the app or leave a Dock icon. |
| **Quit** | `Cmd+Q` or closing the window exits cleanly. | `Cmd+Q` cancels in-flight work and exits cleanly. | Clicking **Quit `<AppName>`** or pressing `Cmd+Q` inside the popover terminates the process cleanly (`pgrep <Module>` returns nothing). |

For packaging, signing, and notarization details, see [RELEASING.md](RELEASING.md) and
[GETTING_STARTED.md](GETTING_STARTED.md).
