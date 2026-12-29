# On-Device AI & Foundation Models Guide

AppleFactory keeps ordinary apps lightweight, offline, and free of AI frameworks or bundled
models. When you explicitly opt into `"integrations": ["onDeviceSummarization"]` on the `desktop`
preset, AppleFactory adds an optional macOS 26 Foundation Models summarization accessory while
preserving full offline local text analysis on macOS 14 and later.

## Architecture and separation of concerns

- **Core stays framework-free**: `Sources/<Module>Core/Integrations/Summarization/TextSummarizing.swift`
  imports only `Foundation`. It defines `TextSummarizing`, `SummarizationConfiguration`,
  `SummarizationAvailability`, `SummarizationError`, and `SummaryProposal`. Neither `FoundationModels`,
  `SwiftUI`, nor `AppKit` is imported in Core.
- **Adapter lives in the app target**: `FoundationModelsSummarizer` sits in the executable target,
  wrapped in `#if canImport(FoundationModels)` and `if #available(macOS 26.0, *)`, and conforms to
  `TextSummarizing` as an explicitly `nonisolated` `Sendable` struct.
- **UI stays decoupled via the extension point**: `SummarizationInspectorExtension` plugs into
  `ContentView`'s `InspectorActionExtending` hook through `DefaultInspectorExtension.swift`, leaving
  `minimal`, `menuBar`, and base `desktop` apps untouched when the integration is not enabled.

## Build-host vs. deployment requirements

- **Deployment target**: Generated apps remain `.macOS(.v14)` (Apple Silicon, `arm64`).
- **Build host**: Compiling with `FoundationModels` enabled requires Xcode 26 / the macOS 26 SDK.
  When built against the macOS 26 SDK with a macOS 14 deployment target, `FoundationModels` is
  weak-linked automatically and all Foundation Models symbols are guarded behind
  `#if canImport(FoundationModels)` and `if #available(macOS 26.0, *)`.
- **Runtime fallback**: On macOS 14–15, or when Apple Intelligence is ineligible, disabled, still
  downloading assets, or unsupported for the user's locale, `checkAvailability(for:)` returns a
  structured `SummarizationAvailability` state with a concise status caption, and local text
  analysis continues working fully offline.

## Runtime availability, language gating, and lazy startup

`FoundationModelsSummarizer.init()` stores only its `SummarizationConfiguration` and allocates no
`LanguageModelSession`, triggers no `prewarm()`, and loads no model weights at app launch.

Before any generation call, `checkAvailability(for:)` verifies in order:

1. **SDK & OS version**: `#if canImport(FoundationModels)` and `if #available(macOS 26.0, *)`.
2. **System model readiness**: `SystemLanguageModel.default.availability` maps `.deviceNotEligible`,
   `.appleIntelligenceNotEnabled`, `.modelNotReady`, and unknown future reasons to explicit
   `SummarizationAvailability` cases.
3. **Locale support**: `SystemLanguageModel.default.supportsLocale(locale)` ensures the active
   locale is supported before starting a session.

## Privacy, safety, and reviewable edits

This integration follows [PRINCIPLES.md](PRINCIPLES.md) and requires zero new entitlements, zero
permission prompts, and zero network access (see [PRIVACY.md](../PRIVACY.md)):

- With a selection, **Summarize Selection Locally** sends only the highlighted passage to the
  on-device model. A blank, invalid or multi-range selection disables the action. With a caret,
  **Summarize Full Input Locally** uses the entire document. Generation requires an explicit click.
- **Ephemeral sessions, zero retained history**: Each invocation creates a fresh
  `LanguageModelSession` off `MainActor` (`@concurrent`), awaits one bounded response, and discards
  the session immediately so no transcript or model history persists across calls.
- **Zero cloud fallback or content logging**: If on-device inference is unavailable or fails, the
  adapter fails cleanly with a sanitized error message. Raw user text, prompts, and completions are
  never logged, persisted, or sent off-device.
- **Bounded input and output**: Inputs are validated against `maximumInputCharacters` (default
  12,000) before touching model APIs. Model output is bounded via
  `GenerationOptions(maximumResponseTokens:)` and trimmed cleanly to `maximumOutputCharacters`
  (default 1,200), rejecting empty or unusable responses.
- Each window tracks its own document revision and selection. Edits, selection changes, loading a
  sample, clearing the editor and closing the window cancel pending work and invalidate drafts.
  Even if a provider ignores cancellation, the inspector discards late successes and errors.
- In **Review Summary**, **Prepend to Selection** and **Replace Selection** preserve surrounding
  text. With no selection, the corresponding buttons target the full input. **Dismiss** leaves the
  document untouched. Apply checks the original window, revision and text before making one native
  edit. Press Command-Z to undo it.
- The editor uses AppKit’s `NSTextView` for selection and undo on macOS 14 and later. On systems
  without Foundation Models the editor and local text analysis remain usable, and the inspector
  explains why summarization is unavailable.

## Deterministic testing without live models

CI and local test runs must never download models, require Apple accounts, or invoke live
`FoundationModels` inference.

- Inject `FakeTextSummarizer` (an actor backed by `CheckedContinuation` gates, with no
  `Task.sleep` timing races) into `SummarizationViewModel` to test success, unavailability reasons,
  unsupported locales, cancellation, stale result/error races, input/output bounds, empty/unusable
  responses, sanitized failures, and reviewable apply/dismiss flows.
- Test `FoundationModelsSummarizer` directly only for lazy initialization and input bounds checks
  that fail before touching system model APIs.

## When a custom Core ML adapter is justified

Core ML is **not** a default dependency in AppleFactory because shipping model weights increases
app bundle size, memory usage, and licensing obligations. Consider adding a custom Core ML adapter
conforming to `TextSummarizing` (or a domain-specific protocol in Core) only when one of these
holds:

- **macOS 14–15 runtime requirement**: You need on-device inference on Macs running macOS 14 or 15
  where macOS 26 Foundation Models is unavailable.
- **Task-specific models**: Your feature needs deterministic classification, embeddings,
  structured tagging, audio, or vision inference rather than general text generation.
- **Version-pinned reproducibility**: Product correctness depends on identical weights and output
  distributions across macOS updates rather than the system-managed language model.
- **Measured latency or memory constraints**: Profiling (see [DEVELOPMENT.md](DEVELOPMENT.md) and
  [ARCHITECTURE.md](ARCHITECTURE.md)) demonstrates that a small, quantized task model meets
  strict latency or energy budgets better than a general language model.

If you introduce a Core ML adapter:

1. Keep it behind a `Foundation`-only Core protocol and load the compiled `.mlmodelc` lazily on
   first explicit use (never during app startup).
2. Bound input sizes, run inference off `MainActor`, support cancellation, and release memory when
   idle.
3. Document the model source, size, data handling, and third-party license in
   [PRIVACY.md](../PRIVACY.md) and [NOTICE](../NOTICE).
