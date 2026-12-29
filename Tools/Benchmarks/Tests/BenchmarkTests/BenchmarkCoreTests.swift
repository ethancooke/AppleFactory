import BenchmarkCore
import Foundation
import Testing

@Suite("BenchmarkCore")
struct BenchmarkCoreTests {

    @Test("BenchmarkCore sources stay identical to desktop preset Core sources")
    func benchmarkCoreMatchesDesktopPresetSources() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // BenchmarkTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Tools/Benchmarks
        let repoRoot = packageRoot
            .deletingLastPathComponent() // Tools
            .deletingLastPathComponent() // AppleFactory

        let desktopCore = repoRoot.appendingPathComponent("Templates/Presets/desktop/Sources/__MODULE__Core")
        guard FileManager.default.fileExists(atPath: desktopCore.path) else {
            return
        }

        let pairs: [(URL, URL)] = [
            (
                packageRoot.appendingPathComponent("Sources/BenchmarkCore/TextAnalysis.swift"),
                desktopCore.appendingPathComponent("Models/TextAnalysis.swift")
            ),
            (
                packageRoot.appendingPathComponent("Sources/BenchmarkCore/TextAnalyzing.swift"),
                desktopCore.appendingPathComponent("Services/TextAnalyzing.swift")
            ),
        ]

        for (benchFile, presetFile) in pairs {
            let benchData = try Data(contentsOf: benchFile)
            let presetData = try Data(contentsOf: presetFile)
            #expect(benchData == presetData, "\(benchFile.lastPathComponent) drifted from desktop preset source")
        }
    }

    @Test("LocalTextAnalyzer analyzes synthetic text deterministically")
    func analyzesDeterministicInput() async throws {
        let analyzer = LocalTextAnalyzer()
        let sample = String(repeating: "offline analysis keeps notes fast and local.\n", count: 200)
        let first = try await analyzer.analyze(sample)
        let second = try await analyzer.analyze(sample)
        #expect(first == second)
        #expect(first.lineCount == 200)
        #expect(first.wordCount == 1400)
    }
}
