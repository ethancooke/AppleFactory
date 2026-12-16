# Development recipes

How to add to an app built on this template so the result matches the architecture on the first
try. Pairs with [`ARCHITECTURE.md`](ARCHITECTURE.md) (the why) and [`AGENTS.md`](../AGENTS.md) (the
conventions). For product/design judgment, see [`PRINCIPLES.md`](PRINCIPLES.md).

## Where things go

| You're adding… | Put it in… | Notes |
|---|---|---|
| A domain type / data model | `Sources/AppTemplateCore/Models/` | `Sendable` `struct`/`enum`. No `SwiftUI`/`AppKit`. |
| Business logic / stateful service | `Sources/AppTemplateCore/Services/` | `actor` if it owns mutable state; otherwise a plain type. |
| A view / screen | `Sources/AppTemplate/` (or a `Views/` subfolder) | SwiftUI. May import `AppKit` only where SwiftUI can't. |
| A view model | `Sources/AppTemplate/ViewModels/` | `@MainActor @Observable final class`, service injected via `init`. |
| App-lifecycle / AppKit glue | `Sources/AppTemplate/Support/` | e.g. the app delegate. |
| Core logic tests | `Tests/AppTemplateCoreTests/` | Swift Testing. |
| View-model / app-target tests | `Tests/AppTemplateTests/` | Swift Testing; `@MainActor` where the type is. |

**The load-bearing rule:** `AppTemplateCore` never imports `SwiftUI`/`AppKit`. Logic that would
force such an import belongs in the app target, not the core.

## Recipes

### Add a model
Create a `Sendable` value type in `Core/Models/`. It crosses actor boundaries freely.

### Add a service
Create it in `Core/Services/`. Use an `actor` when it holds mutable state (Swift 6 then guarantees
no data races); use a plain `struct`/`enum` when it's stateless. Expose `async` methods.

### Add a screen and its view model
1. `@MainActor @Observable final class FooViewModel` in `ViewModels/`, taking its dependencies via
   `init(service: …)` (see `AppViewModel` for the pattern — inject, don't hardcode). The app
   target already defaults to `@MainActor`; keep the annotation so the isolation is obvious.
2. A SwiftUI `FooView` that holds `@State private var viewModel = FooViewModel()` and calls into it.
3. Never mutate UI state off the main actor; bridge async core results through the view model.

### Add a dependency to a view model
Inject it through `init` and default it (`init(service: GreetingService = GreetingService())`) so
production stays terse and tests can pass a stub/configured instance.

### Add an SPM package dependency
Add it under `dependencies:` in `Package.swift`, then to the target's `dependencies:`. Commit the
updated `Package.resolved`, and list the dependency + its license in [`NOTICE`](../NOTICE). Fewer
dependencies = smaller attack surface (see PRINCIPLES §6).

### Add a system permission
Run `Scripts/add-permission.sh <permission> "<why>"` — it writes the `NS*UsageDescription` and the
matching entitlement from a baked-in table. **Do not hand-edit the plists** (the script guards
against the codesign no-comments footgun). Then disclose it in [`PRIVACY.md`](../PRIVACY.md) if it
touches user data or the network.

### Add tests
Mirror the target under `Tests/`. Use Swift Testing (`@Test`, `#expect`, `@Suite`). For
`@MainActor` types, mark the suite/test `@MainActor`.

## Definition of done

- `Scripts/verify.sh` passes (debug build + release build + tests, clean under Swift 6 strict
  concurrency).
- New behavior has a test.
- Any new permission/network/persistence is reflected in `PRIVACY.md` and follows `PRINCIPLES.md`
  (opt-in, disclosed, least data).
- Optional: `Scripts/format.sh` for consistent formatting (not a gate).

## Anti-patterns (don't)

- **Don't import `SwiftUI`/`AppKit` in `AppTemplateCore`.** Keep the core UI-agnostic.
- **Don't use `ObservableObject`/`@Published`.** Use the `@Observable` macro (macOS 14+).
- **Don't introduce global mutable state or singletons.** Inject dependencies.
- **Don't hand-edit `Info.plist`/`Entitlements.plist` for permissions.** Use `add-permission.sh`.
- **Don't put XML comments in `Entitlements.plist`.** `codesign` rejects them.
- **Don't add network calls, telemetry, or persistence silently.** They are opt-in and disclosed
  (PRINCIPLES §1).
- **Don't leave the build with warnings.** Fix deprecations as they appear.
- **Don't add comments that restate the code.** Comment only non-obvious *why*.
- **Don't pass a fine-grained `step:` to SwiftUI `Slider` on macOS 26+.** A slider like
  `in: -12...12, step: 0.1` generates hundreds of tick marks and triggers an O(N²)
  `SliderMarkLabels.LabelLayoutResolver` on every window layout pass (pinning a CPU core at 100%
  whenever any live animation or timer runs). Omit `step:` and snap inside the `Binding` setter
  instead.
- **Don't drive 5–30 Hz live readouts through `@Observable` SwiftUI `Text`.** Updating `@Observable`
  telemetry at 10 Hz invalidates `NSHostingView` size constraints and re-measures text across the
  entire window. Keep polled values `@ObservationIgnored` and render either in `Canvas` +
  `TimelineView` (shared fixed epoch + `.equatable()`) or a fixed-frame AppKit `NSTextField`
  (`NSViewRepresentable`) so live updates never touch SwiftUI's `AttributeGraph`.
- **Don't block `@MainActor` `init()` or `deinit` on system-daemon IPC.** Keep an injectable
  synchronous catalog for unit tests, and run `.live` hardware discovery, listener registration,
  and listener removal on a background serial queue so a slow or wedged macOS daemon (Core Audio,
  Bluetooth, etc.) can never hang launch or quit.
- **Don't call live host hardware/daemons from unit tests.** Mock hardware boundaries so `swift test`
  stays deterministic on headless CI runners and never hangs if a local daemon is busy.
- **For heavy multi-tab macOS workspaces**, prefer a borderless `NSTabView` (`NSViewRepresentable`)
  hosting separate `NSHostingView`s (`sizingOptions = []`) instead of tearing down/rebuilding heavy
  SwiftUI tabs on click or offscreen-compositing both in a `ZStack`.
