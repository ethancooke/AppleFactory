import BenchmarkCore
import Foundation

struct WorkloadMetrics: Codable, Sendable {
    let name: String
    let characters: Int
    let words: Int
    let lines: Int
    let repeatedWordCount: Int
    let iterations: Int
    let minMs: Double
    let medianMs: Double
    let p95Ms: Double
    let maxMs: Double
    let medianCharsPerSecond: Double
}

struct CancellationMetrics: Codable, Sendable {
    let name: String
    let iterations: Int
    let canceledCount: Int
    let medianMs: Double
    let p95Ms: Double
    let maxMs: Double
}

struct BenchmarkReport: Codable, Sendable {
    let host: HostMetadata
    let warmupIterations: Int
    let measuredIterations: Int
    let workloads: [WorkloadMetrics]
    let cancellation: [CancellationMetrics]
    let memoryBefore: MemorySnapshot
    let memoryAfter: MemorySnapshot
}

@main
struct TextAnalysisBenchCLI {
    static func main() async throws {
        let options = try parseOptions(Array(CommandLine.arguments.dropFirst()))
        if options.showHelp {
            printUsage()
            return
        }

        let host = SystemMetadata.collectHostMetadata()
        let memoryBefore = SystemMetadata.collectMemorySnapshot()
        let analyzer = LocalTextAnalyzer()
        let workloads = SyntheticCorpus.standardWorkloads()

        var workloadMetrics: [WorkloadMetrics] = []
        for workload in workloads {
            for _ in 0..<options.warmupIterations {
                _ = try await analyzer.analyze(workload.text)
            }

            var samplesMs: [Double] = []
            samplesMs.reserveCapacity(options.measuredIterations)
            var lastResult: TextAnalysisResult?

            for _ in 0..<options.measuredIterations {
                let start = ContinuousClock.now
                let result = try await analyzer.analyze(workload.text)
                let elapsed = ContinuousClock.now - start
                samplesMs.append(durationMilliseconds(elapsed))
                lastResult = result
            }

            let sorted = samplesMs.sorted()
            let median = percentile(sorted, p: 0.50)
            let p95 = percentile(sorted, p: 0.95)
            let result = lastResult!
            let throughput = median > 0 ? (Double(result.characterCount) / (median / 1_000.0)) : 0

            workloadMetrics.append(
                WorkloadMetrics(
                    name: workload.name,
                    characters: result.characterCount,
                    words: result.wordCount,
                    lines: result.lineCount,
                    repeatedWordCount: result.repeatedWords.count,
                    iterations: options.measuredIterations,
                    minMs: sorted.first ?? 0,
                    medianMs: median,
                    p95Ms: p95,
                    maxMs: sorted.last ?? 0,
                    medianCharsPerSecond: throughput
                )
            )
        }

        let largeWorkload = workloads.last!
        let preCancelMetrics = await measurePreCanceled(
            analyzer: analyzer,
            text: largeWorkload.text,
            iterations: options.cancelIterations
        )
        let midFlightMetrics = await measureMidFlightCancellation(
            analyzer: analyzer,
            text: largeWorkload.text,
            iterations: options.cancelIterations
        )
        let memoryAfter = SystemMetadata.collectMemorySnapshot()

        let report = BenchmarkReport(
            host: host,
            warmupIterations: options.warmupIterations,
            measuredIterations: options.measuredIterations,
            workloads: workloadMetrics,
            cancellation: [preCancelMetrics, midFlightMetrics],
            memoryBefore: memoryBefore,
            memoryAfter: memoryAfter
        )

        if options.emitJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            if let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } else {
            printHumanReport(report)
        }
    }

    private static func measurePreCanceled(
        analyzer: LocalTextAnalyzer,
        text: String,
        iterations: Int
    ) async -> CancellationMetrics {
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(iterations)
        var canceledCount = 0

        for _ in 0..<iterations {
            let start = ContinuousClock.now
            let task = Task {
                try await analyzer.analyze(text)
            }
            task.cancel()
            do {
                _ = try await task.value
            } catch is CancellationError {
                canceledCount += 1
            } catch {
                // Unexpected error does not increment canceledCount.
            }
            samplesMs.append(durationMilliseconds(ContinuousClock.now - start))
        }

        let sorted = samplesMs.sorted()
        return CancellationMetrics(
            name: "pre-canceled-large-150k",
            iterations: iterations,
            canceledCount: canceledCount,
            medianMs: percentile(sorted, p: 0.50),
            p95Ms: percentile(sorted, p: 0.95),
            maxMs: sorted.last ?? 0
        )
    }

    private static func measureMidFlightCancellation(
        analyzer: LocalTextAnalyzer,
        text: String,
        iterations: Int
    ) async -> CancellationMetrics {
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(iterations)
        var canceledCount = 0

        for _ in 0..<iterations {
            let task = Task {
                try await analyzer.analyze(text)
            }
            try? await Task.sleep(for: .microseconds(300))
            let cancelStart = ContinuousClock.now
            task.cancel()
            do {
                _ = try await task.value
            } catch is CancellationError {
                canceledCount += 1
                samplesMs.append(durationMilliseconds(ContinuousClock.now - cancelStart))
            } catch {
                // Ignore non-cancellation errors in timing samples.
            }
        }

        let sorted = samplesMs.sorted()
        return CancellationMetrics(
            name: "mid-flight-cancel-large-150k (300us delay)",
            iterations: iterations,
            canceledCount: canceledCount,
            medianMs: percentile(sorted, p: 0.50),
            p95Ms: percentile(sorted, p: 0.95),
            maxMs: sorted.last ?? 0
        )
    }

    private static func durationMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[index]
    }

    private static func formatMiB(_ bytes: UInt64) -> String {
        String(format: "%.2f MiB", Double(bytes) / (1024.0 * 1024.0))
    }

    private static func printHumanReport(_ report: BenchmarkReport) {
        let host = report.host
        print("AppleFactory LocalTextAnalyzer Benchmark")
        print("========================================")
        print("Host CPU:        \(host.cpuBrand) (\(host.architecture), \(host.logicalCPUs) logical CPUs)")
        print("Physical Memory: \(String(format: "%.1f GiB", Double(host.physicalMemoryBytes) / (1024.0 * 1024.0 * 1024.0)))")
        print("macOS:           \(host.macOSVersion)")
        print("Swift:           \(host.swiftVersion)")
        print("Xcode:           \(host.xcodeVersion)")
        print("Build Config:    \(host.buildConfiguration)")
        print("Sample Size:     \(report.measuredIterations) measured iterations (\(report.warmupIterations) warmup)")
        print("")
        print("Analysis Workloads")
        print("------------------")
        for item in report.workloads {
            let line = String(
                format: "%-12s chars=%7d words=%6d lines=%4d | min=%6.3f ms median=%6.3f ms p95=%6.3f ms max=%6.3f ms | %.1f Mchars/s",
                (item.name as NSString).utf8String!,
                item.characters,
                item.words,
                item.lines,
                item.minMs,
                item.medianMs,
                item.p95Ms,
                item.maxMs,
                item.medianCharsPerSecond / 1_000_000.0
            )
            print(line)
        }
        print("")
        print("Cancellation Latency")
        print("--------------------")
        for item in report.cancellation {
            let line = String(
                format: "%-42s canceled=%2d/%-2d | median=%6.3f ms p95=%6.3f ms max=%6.3f ms",
                (item.name as NSString).utf8String!,
                item.canceledCount,
                item.iterations,
                item.medianMs,
                item.p95Ms,
                item.maxMs
            )
            print(line)
        }
        print("")
        print("Memory Footprint")
        print("----------------")
        print("Resident (before): \(formatMiB(report.memoryBefore.residentBytes))")
        print("Resident (after):  \(formatMiB(report.memoryAfter.residentBytes))")
        print("Peak RSS (maxrss): \(formatMiB(report.memoryAfter.peakRSSBytes))")
    }

    private struct CLIOptions {
        var warmupIterations = 5
        var measuredIterations = 50
        var cancelIterations = 20
        var emitJSON = false
        var showHelp = false
    }

    private enum CLIError: Error, CustomStringConvertible {
        case invalidArgument(String)

        var description: String {
            switch self {
            case let .invalidArgument(message):
                return "Argument error: \(message)"
            }
        }
    }

    private static func parseOptions(_ args: [String]) throws -> CLIOptions {
        var options = CLIOptions()
        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--help", "-h":
                options.showHelp = true
            case "--json":
                options.emitJSON = true
            case "--iterations":
                index += 1
                guard index < args.count, let value = Int(args[index]), value > 0 else {
                    throw CLIError.invalidArgument("--iterations requires a positive integer")
                }
                options.measuredIterations = value
            case "--warmup":
                index += 1
                guard index < args.count, let value = Int(args[index]), value >= 0 else {
                    throw CLIError.invalidArgument("--warmup requires a non-negative integer")
                }
                options.warmupIterations = value
            case "--cancel-iterations":
                index += 1
                guard index < args.count, let value = Int(args[index]), value > 0 else {
                    throw CLIError.invalidArgument("--cancel-iterations requires a positive integer")
                }
                options.cancelIterations = value
            default:
                throw CLIError.invalidArgument("Unknown option: \(arg)")
            }
            index += 1
        }
        return options
    }

    private static func printUsage() {
        print("""
        Usage: TextAnalysisBench [--iterations N] [--warmup N] [--cancel-iterations N] [--json]
        """)
    }
}
