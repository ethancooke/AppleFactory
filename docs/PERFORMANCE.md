# Performance and Offline Analysis

This guide covers the desktop preset's offline text analysis design, reproducible release-mode
benchmarking, measured baselines, Instruments profiling recipes, and criteria for adopting
specialized Apple frameworks.

**Build host vs. deployment target:** Benchmarks and profiling use a macOS build host with Xcode 26
and Swift 6.2+ tooling. Shipping binaries target **Apple Silicon (`arm64`) on macOS 14+** with no
third-party dependencies.

## Offline Analysis Design (`LocalTextAnalyzer`)

The `desktop` preset's Core target (`Sources/<Module>Core/`) implements `LocalTextAnalyzer` using
Foundation alone (no `SwiftUI` or `AppKit` imports):

- **Deterministic tokenization & ordering**:
  - Configuration is validated before scanning (`maximumCharacters > 0`, `wordsPerMinute > 0`,
    `maxRepeatedWords >= 0`, `minimumRepeatedWordLength >= 1`).
  - Blank or whitespace-only inputs fail immediately with `TextAnalysisError.emptyInput` using a
    zero-allocation Unicode scalar check.
  - Character count and line count run in a single linear pass (handling `\n`, `\r\n`, `\r`, and
    trailing newlines identically to Foundation line enumeration), rejecting inputs above
    `maximumCharacters` (default `200_000`) with exact character counts.
  - Word tokenization uses `String.enumerateSubstrings(in:options: [.byWords])` for locale-independent
    Unicode UAX #29 word boundaries (handling contractions, punctuation, accented Latin, CJK, and
    symbols consistently).
  - Repeated words normalize via deterministic `lowercased()`, filter by `count >= 2` and
    `word.count >= minimumRepeatedWordLength` (default `3`), sort stably by count descending then
    Unicode code-point ascending (`lhs.word < rhs.word`), and cap output at `maxRepeatedWords`
    (default `10`).
  - Estimated reading time is `0` for zero-word inputs and otherwise
    `max(1, ceil(wordCount * 60 / wordsPerMinute))` seconds (default `225` WPM).
- **Explicit off-main-actor execution (`@concurrent`)**:
  - Under Swift 6.2 Approachable Concurrency (`NonisolatedNonsendingByDefault`), adding `async` alone
    keeps a `nonisolated` function on the caller's actor — meaning a call from `@MainActor` stays on
    the main thread. See [Swift caller isolation](https://docs.swift.org/latest/documentation/diagnostics/nonisolated-nonsending-by-default/).
  - `LocalTextAnalyzer.analyze(_:)` is annotated with `@concurrent` so CPU-bound tokenization hops
    onto the global concurrent executor whether called directly or through `any TextAnalyzing`.
- **Cooperative cancellation & lazy resource use**:
  - `Task.checkCancellation()` runs before work begins, every `4,096` characters during character and
    line counting, and every `256` words during tokenization.
  - Startup is lazy: no eager static caches, no background timers or polling, no unbounded memo
    tables, and no detached tasks that outlive their owning view or window.

## Reproducible Release-Mode Benchmark

The standalone benchmark package lives under `Tools/Benchmarks/` in the upstream AppleFactory
repository so the default root `Package.swift` stays lightweight. It mirrors the desktop preset's
`TextAnalysis.swift`
and `TextAnalyzing.swift` (checked for byte-for-byte parity by `BenchmarkCoreTests`) and generates
three deterministic synthetic corpora (`small-1k`, `medium-25k`, and `large-150k`).

Run the release benchmark using a temporary scratch directory:

```sh
TMP_BENCH="$(mktemp -d)"
swift run -c release --package-path Tools/Benchmarks --scratch-path "$TMP_BENCH/scratch" TextAnalysisBench
rm -rf "$TMP_BENCH"
```

Useful options:

- `--iterations <N>`: measured iterations per workload (default `50`)
- `--warmup <N>`: warmup iterations per workload before timing (default `5`)
- `--cancel-iterations <N>`: iterations for cancellation latency checks (default `20`)
- `--json`: emit structured JSON suitable for archiving or diffing

Always run performance measurements in `-c release`. Debug builds disable optimizations and produce
misleading timings.

## Recorded Measured Baseline

Measured on a single Apple Silicon host with the exact release command above (`--iterations 50`,
`--warmup 5`, `--cancel-iterations 20`):

| Metadata | Measured Value |
|---|---|
| Host CPU | Apple M4 Pro (`arm64`, 12 logical CPUs) |
| Physical Memory | 24.0 GiB |
| Operating System | macOS 26.6.2 (Build 25G83) |
| Xcode | Xcode 26.5 (Build 17F42) |
| Swift Toolchain | Apple Swift 6.3.2 (`swiftlang-6.3.2.1.108 clang-2100.1.1.101`) |
| Build Configuration | `release` |
| Sample Size | 50 measured iterations (5 warmup) per corpus; 20 iterations per cancellation test |

### Analysis Workloads

| Workload | Characters | Words | Lines | Min (ms) | Median (ms) | p95 (ms) | Max (ms) | Median Throughput |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `small-1k` | 1,000 | 145 | 9 | 0.239 | 0.250 | 0.292 | 0.373 | 4.0 Mchars/s |
| `medium-25k` | 25,000 | 3,581 | 219 | 2.134 | 2.208 | 2.279 | 2.349 | 11.3 Mchars/s |
| `large-150k` | 150,000 | 21,402 | 1,305 | 11.566 | 12.144 | 12.472 | 12.647 | 12.4 Mchars/s |

### Cancellation Latency (`large-150k`)

| Scenario | Canceled | Median (ms) | p95 (ms) | Max (ms) |
|---|---:|---:|---:|---:|
| `pre-canceled-large-150k` | 20 / 20 | 0.010 | 0.014 | 0.033 |
| `mid-flight-cancel-large-150k (300us delay)` | 20 / 20 | 0.252 | 0.328 | 0.366 |

### Process Memory Footprint

| Metric | Measured Value |
|---|---:|
| Resident memory before workloads (`mach_task_basic_info`) | 8.00 MiB |
| Resident memory after all workloads | 18.02 MiB |
| Peak resident set size (`getrusage` `ru_maxrss`) | 18.73 MiB |

> **No universal pass/fail timing thresholds.** Execution speed depends on CPU generation, thermal
> state, power mode, and OS version. Treat these numbers as a reference baseline for this hardware
> and measure before/after deltas on the same machine before claiming a speedup.

## Instruments Profiling Recipe

Profile the packaged release `.app` bundle (built via `Scripts/release.sh` or `Scripts/dev-app.sh`
for local development) rather than a debug SwiftPM binary.

1. **Launch (`App Launch` template)**
   - Record a cold launch of the packaged `.app`.
   - Inspect pre-`main` dyld loading, `@main` initialization, and initial window creation.
   - Verify no analysis work, large file reads, or model loading occur on launch.
2. **Large analysis (`Time Profiler` + `Swift Concurrency` templates)**
   - Paste a ~150,000-character draft and trigger Analyze.
   - Confirm in `Swift Concurrency` and thread call trees that `LocalTextAnalyzer.analyze(_:)`
     executes on a cooperative worker thread rather than the main thread.
   - Inspect `Time Profiler` call weights to separate Unicode boundary scanning from allocations.
3. **Window resize and live typing (`SwiftUI` template)**
   - Follow [WWDC25 session 306: Optimize SwiftUI performance with Instruments](https://developer.apple.com/videos/play/wwdc2025/306/).
   - Record while resizing the window rapidly and typing continuously in the editor.
   - Check the **Long View Body Updates** lane, **Cause & Effect Graph**, and **Hitches** track so
     typing does not trigger redundant layout passes across unaffected result panels.
4. **Cancellation (`Swift Concurrency` + `Time Profiler`)**
   - Trigger Analyze on a 150,000-character input and immediately cancel or start a new analysis.
   - Verify canceled tasks exit promptly at the next 256-word checkpoint and never overwrite newer
     view-model state.
5. **Idle CPU (`Time Profiler` / Activity Monitor)**
   - Leave the app open and untouched for 60 seconds after an analysis finishes.
   - Verify 0.0% sustained CPU and zero repeating timers or polling wakeups.
6. **Memory (`Allocations` + `Leaks` templates)**
   - Repeatedly load a 150,000-character draft, analyze, clear, and open/close multiple windows.
   - Use **Mark Generation** between cycles to confirm transient strings and frequency dictionaries
     return to baseline and no window view models or `Task` closures leak.
7. **Energy (`Energy Log` / `Power Profiler`)**
   - Confirm negligible idle energy impact and brief, bounded CPU bursts strictly tied to explicit
     user-initiated analysis.

For known platform-specific SwiftUI, AppKit, and daemon-IPC regressions encountered during profiling,
see [`TROUBLESHOOTING.md`](TROUBLESHOOTING.md).

## When Profiling Justifies Accelerate, Metal, or Core ML

Default Swift + Foundation code already analyzes 150,000 characters in ~12 ms on Apple Silicon with
zero extra dependencies. Do not adopt specialized frameworks speculatively; wait for profiler data
showing a real bottleneck:

- **Accelerate (`vDSP`, `vImage`, `BLAS`)**: Reach for Accelerate when `Time Profiler` shows tight
  loops over dense numeric buffers, audio DSP, linear algebra, or pixel-buffer transforms saturating
  CPU cores.
- **Metal**: Reach for Metal when profiling shows GPU-friendly data-parallel workloads (custom
  shaders, high-frame-rate canvas/image pipelines, or massive parallel array passes) where command
  encoding and buffer transfer overhead are smaller than CPU compute time.
- **Core ML**: Reach for Core ML when your feature requires a custom, domain-specific on-device
  model (for example, bespoke embeddings, classification, or specialized vision/audio inference)
  where model size and maintenance are justified over deterministic Foundation logic or system
  frameworks such as `FoundationModels`.
