import Foundation

public enum AppResourceBundle {
    public static func isPackagedApp(mainBundle: Bundle = .main) -> Bool {
        mainBundle.bundleURL.pathExtension.lowercased() == "app"
    }

    public static func locate(
        named bundleName: String,
        mainBundle: Bundle = .main,
        bundleClass: AnyClass? = nil,
        fallback: () -> Bundle? = { nil }
    ) -> Bundle? {
        guard let fileName = normalizedFileName(for: bundleName) else {
            return nil
        }

        if isPackagedApp(mainBundle: mainBundle) {
            return locateInsidePackagedApp(fileName: fileName, mainBundle: mainBundle)
        }

        return locateOutsidePackagedApp(
            fileName: fileName,
            mainBundle: mainBundle,
            bundleClass: bundleClass,
            fallback: fallback
        )
    }

    public static func locateURL(
        named bundleName: String,
        mainBundle: Bundle = .main,
        bundleClass: AnyClass? = nil,
        fallback: () -> Bundle? = { nil }
    ) -> URL? {
        locate(
            named: bundleName,
            mainBundle: mainBundle,
            bundleClass: bundleClass,
            fallback: fallback
        )?.bundleURL
    }

    public static func url(
        forResource name: String?,
        withExtension ext: String?,
        subdirectory: String? = nil,
        inBundleNamed bundleName: String,
        mainBundle: Bundle = .main,
        bundleClass: AnyClass? = nil,
        fallback: () -> Bundle? = { nil }
    ) -> URL? {
        locate(
            named: bundleName,
            mainBundle: mainBundle,
            bundleClass: bundleClass,
            fallback: fallback
        )?.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
    }

    // Packaged .app builds must resolve resources strictly inside the bundle and never invoke
    // SwiftPM's generated Bundle.module fallback, which embeds a hardcoded developer build path.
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

        if let privateFrameworksURL = mainBundle.privateFrameworksURL {
            searchRoots.append(privateFrameworksURL)
        }

        for directory in searchRoots {
            let candidate = directory.appendingPathComponent(fileName, isDirectory: true)
            guard isContained(candidate, within: appRoot) else {
                continue
            }
            if let bundle = loadBundle(at: candidate) {
                return bundle
            }
        }

        return nil
    }

    private static func locateOutsidePackagedApp(
        fileName: String,
        mainBundle: Bundle,
        bundleClass: AnyClass?,
        fallback: () -> Bundle?
    ) -> Bundle? {
        var candidates: [URL] = []

        if let resourceURL = mainBundle.resourceURL {
            candidates.append(resourceURL.appendingPathComponent(fileName, isDirectory: true))
        }
        if let executableDir = mainBundle.executableURL?.deletingLastPathComponent() {
            candidates.append(executableDir.appendingPathComponent(fileName, isDirectory: true))
        }
        candidates.append(mainBundle.bundleURL.appendingPathComponent(fileName, isDirectory: true))

        if let bundleClass {
            let classBundle = Bundle(for: bundleClass)
            if let classResourceURL = classBundle.resourceURL {
                candidates.append(classResourceURL.appendingPathComponent(fileName, isDirectory: true))
            }
            candidates.append(classBundle.bundleURL.appendingPathComponent(fileName, isDirectory: true))
            candidates.append(
                classBundle.bundleURL
                    .deletingLastPathComponent()
                    .appendingPathComponent(fileName, isDirectory: true)
            )
        }

        for candidate in candidates {
            if let bundle = loadBundle(at: candidate) {
                return bundle
            }
        }

        return fallback()
    }

    private static func normalizedFileName(for bundleName: String) -> String? {
        let trimmed = bundleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmed.hasSuffix(".bundle")
            ? String(trimmed.dropLast(".bundle".count))
            : trimmed
        guard !baseName.isEmpty,
              !baseName.contains("/"),
              !baseName.contains("\\"),
              baseName != ".",
              baseName != ".." else {
            return nil
        }
        return "\(baseName).bundle"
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
