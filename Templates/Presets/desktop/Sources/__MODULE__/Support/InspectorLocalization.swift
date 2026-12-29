import Foundation

private struct StringCatalog: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        struct Localization: Decodable, Sendable {
            struct StringUnit: Decodable, Sendable {
                let value: String
            }

            let stringUnit: StringUnit?
        }

        let localizations: [String: Localization]?
    }

    let sourceLanguage: String
    let strings: [String: Entry]
}

enum InspectorResources {
    static let bundleName = "__MODULE_____MODULE__"

    static var bundle: Bundle {
        locateBundle(mainBundle: .main) ?? .main
    }

    private static let cachedCatalog: StringCatalog? = loadStringCatalog(from: bundle)

    static func locateBundle(
        mainBundle: Bundle = .main,
        fallback: () -> Bundle? = { Bundle.module }
    ) -> Bundle? {
        let fileName = "\(bundleName).bundle"

        if mainBundle.bundleURL.pathExtension.lowercased() == "app" {
            // Packaged .app builds must resolve strictly inside the app bundle and never invoke
            // SwiftPM's generated Bundle.module fallback, which references the build machine path.
            return locateInsidePackagedApp(fileName: fileName, mainBundle: mainBundle)
        }

        var candidates: [URL] = []
        if let resourceURL = mainBundle.resourceURL {
            candidates.append(resourceURL.appendingPathComponent(fileName, isDirectory: true))
        }
        if let executableDir = mainBundle.executableURL?.deletingLastPathComponent() {
            candidates.append(executableDir.appendingPathComponent(fileName, isDirectory: true))
        }
        candidates.append(mainBundle.bundleURL.appendingPathComponent(fileName, isDirectory: true))

        for candidate in candidates {
            if let loaded = loadBundle(at: candidate) {
                return loaded
            }
        }

        return fallback()
    }

    static func string(
        _ key: String,
        locale: Locale = .current,
        defaultValue: String? = nil,
        bundle: Bundle? = nil
    ) -> String {
        let targetBundle = bundle ?? Self.bundle
        let languageCode = locale.language.languageCode?.identifier

        // Prefer compiled .lproj tables when built by Xcode; fall back to parsing Localizable.xcstrings
        // directly when built via bare SwiftPM (which copies .xcstrings without compiling it).
        if let languageCode,
           let lprojPath = targetBundle.path(forResource: languageCode, ofType: "lproj"),
           let localizedBundle = Bundle(path: lprojPath) {
            let sentinel = "\u{0007}__MISSING__"
            let resolved = localizedBundle.localizedString(forKey: key, value: sentinel, table: nil)
            if resolved != sentinel {
                return resolved
            }
        }

        let catalog: StringCatalog? = (bundle == nil) ? cachedCatalog : loadStringCatalog(from: targetBundle)
        if let catalog, let entry = catalog.strings[key], let localizations = entry.localizations {
            if let languageCode,
               let value = localizations[languageCode]?.stringUnit?.value {
                return value
            }
            if let value = localizations[catalog.sourceLanguage]?.stringUnit?.value {
                return value
            }
            if let value = localizations["en"]?.stringUnit?.value {
                return value
            }
        }

        return defaultValue ?? key
    }

    static func localizedString(_ key: String, defaultValue: String? = nil) -> String {
        string(key, locale: .current, defaultValue: defaultValue)
    }

    private static func loadStringCatalog(from bundle: Bundle) -> StringCatalog? {
        guard let url = bundle.url(forResource: "Localizable", withExtension: "xcstrings"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(StringCatalog.self, from: data)
    }

    private static func locateInsidePackagedApp(
        fileName: String,
        mainBundle: Bundle
    ) -> Bundle? {
        let appRoot = mainBundle.bundleURL
        var searchRoots: [URL] = []

        if let resourceURL = mainBundle.resourceURL {
            searchRoots.append(resourceURL)
        }

        let contentsResources = appRoot
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        if !searchRoots.contains(where: { $0.standardizedFileURL == contentsResources.standardizedFileURL }) {
            searchRoots.append(contentsResources)
        }

        for directory in searchRoots {
            let candidate = directory.appendingPathComponent(fileName, isDirectory: true)
            guard isContained(candidate, within: appRoot) else {
                continue
            }
            if let loaded = loadBundle(at: candidate) {
                return loaded
            }
        }

        return nil
    }

    private static func isContained(_ candidate: URL, within root: URL) -> Bool {
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        return resolvedCandidate.hasPrefix(prefix)
    }

    private static func loadBundle(at url: URL) -> Bundle? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return Bundle(url: url)
    }
}

enum ReadingTimeFormatter {
    static func format(seconds: Int, locale: Locale = .current) -> String {
        let clamped = max(0, seconds)
        if clamped == 0 {
            return InspectorResources.string("inspector.readingTime.zero", locale: locale, defaultValue: "0 sec")
        }
        if clamped < 60 {
            return InspectorResources.string(
                "inspector.readingTime.lessThanMinute",
                locale: locale,
                defaultValue: "< 1 min"
            )
        }

        let minutes = clamped / 60
        let remainingSeconds = clamped % 60
        let minUnit = InspectorResources.string("inspector.readingTime.minShort", locale: locale, defaultValue: "min")
        let secUnit = InspectorResources.string("inspector.readingTime.secShort", locale: locale, defaultValue: "sec")

        if remainingSeconds == 0 {
            return "\(minutes) \(minUnit)"
        }
        return "\(minutes) \(minUnit) \(remainingSeconds) \(secUnit)"
    }
}
