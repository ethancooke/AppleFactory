import Foundation
import Testing

@testable import AppTemplateCore

@Suite("AppResourceBundle")
struct AppResourceBundleTests {

    @Test("Detects packaged .app bundles by path extension")
    func detectsPackagedApp() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appURL = try makeSyntheticApp(in: tempRoot, name: "SampleApp")
        let appBundle = try #require(Bundle(url: appURL))
        #expect(AppResourceBundle.isPackagedApp(mainBundle: appBundle))

        let bareDir = tempRoot.appendingPathComponent("BareBuildDir", isDirectory: true)
        try FileManager.default.createDirectory(at: bareDir, withIntermediateDirectories: true)
        let bareBundle = try #require(Bundle(url: bareDir))
        #expect(!AppResourceBundle.isPackagedApp(mainBundle: bareBundle))
    }

    @Test("Locates resource bundle inside Contents/Resources of a packaged .app")
    func locatesBundleInsidePackagedApp() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appURL = try makeSyntheticApp(in: tempRoot, name: "SampleApp")
        let resourcesURL = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let expectedBundleURL = try makeResourceBundle(
            in: resourcesURL,
            name: "SampleApp_SampleCore",
            files: ["note.txt": "packaged payload"]
        )

        let appBundle = try #require(Bundle(url: appURL))
        var fallbackCalled = false
        let located = AppResourceBundle.locate(
            named: "SampleApp_SampleCore",
            mainBundle: appBundle,
            fallback: {
                fallbackCalled = true
                return nil
            }
        )

        #expect(!fallbackCalled)
        #expect(located?.bundleURL.resolvingSymlinksInPath() == expectedBundleURL.resolvingSymlinksInPath())

        let locatedWithSuffix = AppResourceBundle.locateURL(
            named: "SampleApp_SampleCore.bundle",
            mainBundle: appBundle
        )
        #expect(locatedWithSuffix?.resolvingSymlinksInPath() == expectedBundleURL.resolvingSymlinksInPath())

        let noteURL = try #require(
            AppResourceBundle.url(
                forResource: "note",
                withExtension: "txt",
                inBundleNamed: "SampleApp_SampleCore",
                mainBundle: appBundle
            )
        )
        let content = try String(contentsOf: noteURL, encoding: .utf8)
        #expect(content == "packaged payload")
    }

    @Test("Returns nil without calling fallback when missing inside a packaged .app")
    func missingBundleInsidePackagedAppNeverCallsFallback() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appURL = try makeSyntheticApp(in: tempRoot, name: "SampleApp")
        let outsideBundleURL = try makeResourceBundle(
            in: tempRoot,
            name: "SampleApp_SampleCore",
            files: ["note.txt": "developer build payload"]
        )
        let outsideBundle = try #require(Bundle(url: outsideBundleURL))

        let appBundle = try #require(Bundle(url: appURL))
        var fallbackCalled = false
        let located = AppResourceBundle.locate(
            named: "SampleApp_SampleCore",
            mainBundle: appBundle,
            fallback: {
                fallbackCalled = true
                return outsideBundle
            }
        )

        #expect(located == nil)
        #expect(!fallbackCalled)
    }

    @Test("Rejects symlink escaping a packaged .app bundle")
    func rejectsEscapingSymlinkInsidePackagedApp() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appURL = try makeSyntheticApp(in: tempRoot, name: "SampleApp")
        let outsideBundleURL = try makeResourceBundle(
            in: tempRoot,
            name: "SampleApp_SampleCore",
            files: ["note.txt": "outside payload"]
        )
        let symlinkURL = appURL
            .appendingPathComponent("Contents/Resources/SampleApp_SampleCore.bundle")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideBundleURL)

        let appBundle = try #require(Bundle(url: appURL))
        let located = AppResourceBundle.locate(
            named: "SampleApp_SampleCore",
            mainBundle: appBundle
        )
        #expect(located == nil)
    }

    @Test("Resolves bare build directory bundle and supports fallback outside a .app")
    func resolvesBareDirectoryAndFallback() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let bareDir = tempRoot.appendingPathComponent("BareBuildDir", isDirectory: true)
        try FileManager.default.createDirectory(at: bareDir, withIntermediateDirectories: true)
        let adjacentBundleURL = try makeResourceBundle(
            in: bareDir,
            name: "Bare_Core",
            files: ["note.txt": "bare payload"]
        )

        let bareBundle = try #require(Bundle(url: bareDir))
        var fallbackCalled = false
        let located = AppResourceBundle.locate(
            named: "Bare_Core",
            mainBundle: bareBundle,
            fallback: {
                fallbackCalled = true
                return nil
            }
        )
        #expect(!fallbackCalled)
        #expect(located?.bundleURL.resolvingSymlinksInPath() == adjacentBundleURL.resolvingSymlinksInPath())

        let fallbackTargetURL = try makeResourceBundle(
            in: tempRoot,
            name: "Fallback_Core",
            files: ["note.txt": "fallback payload"]
        )
        let fallbackBundle = try #require(Bundle(url: fallbackTargetURL))
        let viaFallback = AppResourceBundle.locate(
            named: "Fallback_Core",
            mainBundle: bareBundle,
            fallback: {
                fallbackCalled = true
                return fallbackBundle
            }
        )
        #expect(fallbackCalled)
        #expect(viaFallback?.bundleURL.resolvingSymlinksInPath() == fallbackTargetURL.resolvingSymlinksInPath())
    }

    @Test("Rejects invalid bundle names")
    func rejectsInvalidBundleNames() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let bareBundle = try #require(Bundle(url: tempRoot))
        for invalid in ["", "   ", ".", "..", "../Escape", "Nested/Name", ".bundle"] {
            var fallbackCalled = false
            let result = AppResourceBundle.locate(
                named: invalid,
                mainBundle: bareBundle,
                fallback: {
                    fallbackCalled = true
                    return nil
                }
            )
            #expect(result == nil)
            #expect(!fallbackCalled)
        }
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppResourceBundleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSyntheticApp(in root: URL, name: String) throws -> URL {
        let appURL = root.appendingPathComponent("\(name).app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key>
            <string>\(name)</string>
            <key>CFBundleIdentifier</key>
            <string>com.example.\(name)</string>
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

    private func makeResourceBundle(
        in directory: URL,
        name: String,
        files: [String: String]
    ) throws -> URL {
        let bundleURL = directory.appendingPathComponent("\(name).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        for (fileName, contents) in files {
            try contents.write(
                to: bundleURL.appendingPathComponent(fileName),
                atomically: true,
                encoding: .utf8
            )
        }
        return bundleURL
    }
}
