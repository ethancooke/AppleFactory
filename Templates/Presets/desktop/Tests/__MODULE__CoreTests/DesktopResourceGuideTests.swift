import Foundation
import Testing

@testable import __MODULE__Core

@Suite("DesktopResourceGuide")
struct DesktopResourceGuideTests {

    @Test("Loads bundled SampleGuide.txt in SwiftPM test execution")
    func loadsSampleText() async throws {
        let sample = try #require(DesktopResourceGuide.loadSampleText())
        #expect(!sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(sample.contains("Local text inspection"))

        let analyzer = LocalTextAnalyzer()
        let result = try await analyzer.analyze(sample)
        #expect(result.wordCount >= 80)
        #expect(result.lineCount >= 4)
        #expect(result.estimatedReadingTimeSeconds >= 1)
        #expect(!result.repeatedWords.isEmpty)
    }

    @Test("Loads SampleGuide.txt strictly from Contents/Resources inside a packaged .app")
    func loadsFromPackagedAppOnly() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("DesktopResourceGuideTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appURL = try makeSyntheticApp(in: tempRoot, name: "RelocatedDesktop")
        let bundleDir = appURL
            .appendingPathComponent("Contents/Resources/\(DesktopResourceGuide.bundleName).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        try "Packaged sample guide payload.".write(
            to: bundleDir.appendingPathComponent("SampleGuide.txt"),
            atomically: true,
            encoding: .utf8
        )

        let appBundle = try #require(Bundle(url: appURL))
        let loaded = DesktopResourceGuide.loadSampleText(mainBundle: appBundle)
        #expect(loaded == "Packaged sample guide payload.")

        try FileManager.default.removeItem(at: bundleDir)
        let missing = DesktopResourceGuide.loadSampleText(mainBundle: appBundle)
        #expect(missing == nil)
    }

    private func makeSyntheticApp(in root: URL, name: String) throws -> URL {
        let appURL = root.appendingPathComponent("\(name).app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(
            at: contentsURL.appendingPathComponent("Resources", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: contentsURL.appendingPathComponent("MacOS", isDirectory: true),
            withIntermediateDirectories: true
        )
        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key>
            <string>\(name)</string>
            <key>CFBundleIdentifier</key>
            <string>__BUNDLE_ID__</string>
            <key>CFBundleName</key>
            <string>\(name)</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
        </dict>
        </plist>
        """
        try infoPlist.write(
            to: contentsURL.appendingPathComponent("Info.plist"),
            atomically: true,
            encoding: .utf8
        )
        return appURL
    }
}
