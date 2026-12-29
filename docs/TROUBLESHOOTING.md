# Platform Troubleshooting

Specialized macOS, SwiftUI, AppKit, and system-daemon workarounds collected from real profiling
sessions. Keep general architecture guidance in [`DEVELOPMENT.md`](DEVELOPMENT.md) and measurement
workflows in [`PERFORMANCE.md`](PERFORMANCE.md).

## SwiftUI `Slider` with Fine-Grained `step:` Pins CPU (macOS 26+)

- **Affected versions:** macOS 26+ (Xcode 26 SDK).
- **Symptoms:** A `Slider` configured with a small `step:` across a wide range (for example
  `in: -12...12, step: 0.1`) generates hundreds of tick marks and triggers an O(N²)
  `SliderMarkLabels.LabelLayoutResolver` pass on every window layout invalidation. When any live
  animation or timer runs in the window, a CPU core can stay pinned near 100%.
- **Evidence / how to confirm:** Record with Instruments **Time Profiler** and **SwiftUI** during
  window resize or active animation and look for dominant main-thread stack frames inside
  `SliderMarkLabels.LabelLayoutResolver`.
- **Workaround:** Omit `step:` from `Slider` and snap values inside the `Binding` setter instead.

## High-Frequency (5–30 Hz) `@Observable` Readouts Cause Window Layout Churn

- **Affected versions:** macOS 14+.
- **Symptoms:** Mutating `@Observable` properties at 5–30 Hz to update SwiftUI `Text` readouts
  invalidates `NSHostingView` size constraints and forces repeated text measurement and layout
  across the hosting window.
- **Evidence / how to confirm:** Capture with Instruments **SwiftUI** (**Cause & Effect Graph** and
  **View Body Updates**) alongside **Time Profiler** and look for frequent `AttributeGraph`
  invalidations and `NSHostingView` layout passes driven by telemetry ticks.
- **Workaround:** Keep high-frequency polled values `@ObservationIgnored` and render them either in
  `Canvas` + `TimelineView` (with a shared fixed epoch and `.equatable()`) or in a fixed-frame
  AppKit `NSTextField` wrapped via `NSViewRepresentable` so live updates bypass SwiftUI's
  `AttributeGraph`.

## Blocking `@MainActor` `init()` or `deinit` on System-Daemon IPC

- **Affected versions:** macOS 14+.
- **Symptoms:** Performing synchronous hardware discovery, listener registration, or listener
  teardown on `@MainActor` hangs app launch or quit whenever a macOS system daemon (such as Core
  Audio or Bluetooth) is slow or wedged. Invoking live host daemons from unit tests causes
  intermittent hangs on headless CI runners.
- **Evidence / how to confirm:** Collect a hang trace in Instruments (**Time Profiler** / **Hangs**)
  or `sample <pid>` showing main-thread Mach IPC waits during `init()`, `deinit`, or `swift test`.
- **Workaround:** Inject a synchronous protocol/catalog boundary for unit tests, run live hardware
  discovery and listener registration/removal on a dedicated background serial queue, and use fakes
  in unit tests so `swift test` never touches live host daemons.

## Heavy Multi-Tab SwiftUI Workspaces Tear Down or Over-Composite

- **Affected versions:** macOS 14+.
- **Symptoms:** Switching between complex SwiftUI tabs using conditional branching tears down and
  rebuilds heavy view hierarchies on every click (causing noticeable switching hitches), while
  keeping all tabs alive in a `ZStack` causes continuous offscreen compositing overhead.
- **Evidence / how to confirm:** Profile tab switching and steady-state rendering with Instruments
  **SwiftUI** and **Time Profiler**, comparing view-body rebuild time against hidden-layer
  compositing cost.
- **Workaround:** Use a borderless `NSTabView` (`NSViewRepresentable`) hosting separate
  `NSHostingView` instances with `sizingOptions = []` so inactive tabs retain state without
  rebuilding on click or offscreen-compositing continuously.
