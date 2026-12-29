#!/usr/bin/env swift
import CoreFoundation
import CryptoKit
import Darwin
import Foundation

enum TemplateOpsError: Error, CustomStringConvertible {
    case usage(String)
    case validation(String)
    case preflight(String)
    case io(String)
    case subprocess(String)

    var description: String {
        switch self {
        case .usage(let msg), .validation(let msg), .preflight(let msg), .io(let msg), .subprocess(let msg):
            return msg
        }
    }

    var exitCode: Int32 {
        switch self {
        case .usage:
            return 2
        case .validation, .preflight, .io, .subprocess:
            return 1
        }
    }
}

struct TemplateManifest: Codable {
    var schemaVersion: Int
    var generationFiles: [String] = []
    var retainedFiles: [String] = []
    var generationHashes: [String: String]?
    var scaffoldingFiles: [String: String]
    var pruneDirectories: [String]
}

struct TemplateOps {
    private static let swiftKeywords: Set<String> = [
        "_", "Any", "Self", "Swift", "actor", "any", "as", "associatedtype", "async", "await",
        "borrowing", "break", "case", "catch", "class", "consuming", "continue", "default",
        "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false",
        "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout",
        "internal", "is", "isolated", "let", "nil", "nonisolated", "open", "operator",
        "package", "precedencegroup", "private", "protocol", "public", "repeat", "rethrows",
        "return", "self", "some", "static", "struct", "subscript", "super", "switch", "throw",
        "throws", "true", "try", "typealias", "var", "where", "while",
    ]

    private static let validCategories: Set<String> = [
        "public.app-category.action-games",
        "public.app-category.adventure-games",
        "public.app-category.arcade-games",
        "public.app-category.board-games",
        "public.app-category.business",
        "public.app-category.card-games",
        "public.app-category.casino-games",
        "public.app-category.developer-tools",
        "public.app-category.dice-games",
        "public.app-category.education",
        "public.app-category.educational-games",
        "public.app-category.entertainment",
        "public.app-category.family-games",
        "public.app-category.finance",
        "public.app-category.games",
        "public.app-category.graphics-design",
        "public.app-category.health-fitness",
        "public.app-category.healthcare-fitness",
        "public.app-category.kids-games",
        "public.app-category.lifestyle",
        "public.app-category.medical",
        "public.app-category.music",
        "public.app-category.music-games",
        "public.app-category.news",
        "public.app-category.photography",
        "public.app-category.productivity",
        "public.app-category.puzzle-games",
        "public.app-category.racing-games",
        "public.app-category.reference",
        "public.app-category.role-playing-games",
        "public.app-category.simulation-games",
        "public.app-category.social-networking",
        "public.app-category.sports",
        "public.app-category.sports-games",
        "public.app-category.strategy-games",
        "public.app-category.travel",
        "public.app-category.trivia-games",
        "public.app-category.utilities",
        "public.app-category.video",
        "public.app-category.weather",
        "public.app-category.word-games",
    ]

    private static let renameOwnedTextFiles: [String] = [
        "Package.swift",
        "Scripts/release.sh",
        "Scripts/verify.sh",
        "README.md",
        "CONTRIBUTING.md",
        "NOTICE",
        "LICENSE",
        "PRIVACY.md",
        "SECURITY.md",
        "AGENTS.md",
        "docs/ARCHITECTURE.md",
        "docs/DEVELOPMENT.md",
        "docs/GETTING_STARTED.md",
        "docs/MAINTAINING.md",
        "docs/RELEASING.md",
        ".github/workflows/build.yml",
        ".github/workflows/release.yml",
        ".github/dependabot.yml",
        ".github/ISSUE_TEMPLATE/bug_report.md",
        ".github/ISSUE_TEMPLATE/feature_request.md",
        ".github/ISSUE_TEMPLATE/config.yml",
        ".github/PULL_REQUEST_TEMPLATE.md",
    ]

    private static let finalizeOwnedRepoFiles: [String] = [
        "README.md",
        "CONTRIBUTING.md",
        "SECURITY.md",
        "PRIVACY.md",
        "AGENTS.md",
        "docs/ARCHITECTURE.md",
        "docs/DEVELOPMENT.md",
        "docs/GETTING_STARTED.md",
        "docs/MAINTAINING.md",
        "docs/RELEASING.md",
        ".github/ISSUE_TEMPLATE/bug_report.md",
        ".github/ISSUE_TEMPLATE/feature_request.md",
        ".github/PULL_REQUEST_TEMPLATE.md",
    ]

    private static let canonicalScaffoldingFiles: [String] = [
        ".cursor/rules/finalize-template.mdc",
        ".github/workflows/matrix.yml",
        ".github/workflows/rebrand-smoke.yml",
        ".grok/skills/finalize-template/SKILL.md",
        ".opencode/skills/finalize-template/SKILL.md",
        "INSTRUCTIONS.md",
        "Scripts/factory",
        "Scripts/finalize.sh",
        "Scripts/lib/template_ops.swift",
        "Scripts/rename.sh",
        "Scripts/setup.sh",
        "Scripts/strip-scaffolding.sh",
        "Scripts/test-rename.sh",
        "Scripts/tests/test-a1-safe-setup.sh",
        "docs/FINALIZE.md",
        "docs/PRIVACY_RECIPES.md",
    ]

    private static let canonicalPruneDirectories: [String] = [
        ".cursor/rules",
        ".cursor",
        ".grok/skills/finalize-template",
        ".grok/skills",
        ".grok",
        ".opencode/skills/finalize-template",
        ".opencode/skills",
        ".opencode",
        "Scripts/tests",
    ]

    private static let manifestRelativePath = "Scripts/lib/template-manifest.json"
    private static let plistToolRelativePath = "Scripts/lib/plist_tool.swift"

    static func main() {
        do {
            try run(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch let error as TemplateOpsError {
            writeStderr("ERROR: \(error.description)\n")
            exit(error.exitCode)
        } catch {
            writeStderr("ERROR: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    static func run(arguments: [String]) throws {
        guard let command = arguments.first else {
            throw TemplateOpsError.usage(usageText)
        }
        let rest = Array(arguments.dropFirst())

        switch command {
        case "-h", "--help":
            print(usageText)

        case "validate-display-name":
            guard rest.count == 1 else {
                throw TemplateOpsError.usage("Usage: template_ops.swift validate-display-name <name>")
            }
            try validateDisplayName(rest[0])

        case "validate-module-name":
            guard rest.count == 1 else {
                throw TemplateOpsError.usage("Usage: template_ops.swift validate-module-name <module>")
            }
            try validateModuleName(rest[0])

        case "validate-bundle-id":
            guard rest.count == 1 else {
                throw TemplateOpsError.usage("Usage: template_ops.swift validate-bundle-id <bundle-id>")
            }
            try validateBundleID(rest[0])

        case "validate-category":
            guard rest.count == 1 else {
                throw TemplateOpsError.usage("Usage: template_ops.swift validate-category <category>")
            }
            try validateCategory(rest[0])

        case "validate-distribution-sandbox":
            guard rest.count == 2 else {
                throw TemplateOpsError.usage(
                    "Usage: template_ops.swift validate-distribution-sandbox <direct|appstore> <true|false>"
                )
            }
            _ = try validateDistributionAndSandbox(distribution: rest[0], sandboxString: rest[1])

        case "validate-repo":
            guard rest.count == 1 else {
                throw TemplateOpsError.usage("Usage: template_ops.swift validate-repo <owner/repo>")
            }
            if !rest[0].isEmpty {
                _ = try validateRepo(rest[0])
            }

        case "suggest-module-name":
            guard rest.count == 1 else {
                throw TemplateOpsError.usage("Usage: template_ops.swift suggest-module-name <display-name>")
            }
            print(suggestModuleName(from: rest[0]))

        case "suggest-bundle-segment":
            guard rest.count == 1 else {
                throw TemplateOpsError.usage("Usage: template_ops.swift suggest-bundle-segment <module-name>")
            }
            print(suggestBundleSegment(from: rest[0]))

        case "refresh-manifest", "verify-manifest":
            let root = try parseRootOnly(rest)
            try refreshManifest(root: root, verifyOnly: command == "verify-manifest")

        case "rename":
            try handleRename(rest)

        case "finalize":
            try handleFinalize(rest)

        case "strip":
            try handleStrip(rest)

        default:
            throw TemplateOpsError.usage("Unknown subcommand '\(command)'.\n\(usageText)")
        }
    }

    private static var usageText: String {
        """
        Usage: template_ops.swift <subcommand> [options]

        Subcommands:
          rename --root <dir> --module <Module> --bundle-id <ID> [--display-name <Name>]
          finalize --root <dir> --app <Module> --category <Cat> [--display-name <Name>]
                   [--description <Desc>] [--repo <owner/repo>] [--copyright <Holder>]
                   [--distribution direct|appstore] [--sandbox true|false]
          strip --root <dir> --app <Module> [--display-name <Name>] [--description <Desc>]
                [--distribution direct|appstore] [--sandbox true|false] [--force]
          refresh-manifest [--root <dir>]
          verify-manifest [--root <dir>]
          validate-display-name <name>
          validate-module-name <module>
          validate-bundle-id <bundle-id>
          validate-category <category>
          validate-distribution-sandbox <direct|appstore> <true|false>
          validate-repo <owner/repo>
          suggest-module-name <display-name>
          suggest-bundle-segment <module-name>
        """
    }

    // MARK: - Validators

    static func validateDisplayName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw TemplateOpsError.validation("Display name must not be empty.")
        }
        try validateSingleLineText(name, field: "Display name")
    }

    static func validateSingleLineText(_ value: String, field: String) throws {
        for scalar in value.unicodeScalars {
            if scalar.value == 0 || scalar == "\r" || scalar == "\n" {
                throw TemplateOpsError.validation("\(field) must be a single line without NUL or newline characters.")
            }
            if scalar.value < 0x20 && scalar != "\t" {
                throw TemplateOpsError.validation("\(field) contains an unsupported control character.")
            }
            if scalar.value == 0x7F {
                throw TemplateOpsError.validation("\(field) contains an unsupported control character.")
            }
        }
    }

    // Legacy rebranding must also reject shadowed imports on case-insensitive volumes.
    private static func conflictsWithModule(_ name: String) -> Bool {
        let reserved: Set<String> = [
            "swift", "swiftui", "swiftuicore", "appkit", "foundation", "foundationmodels",
            "testing", "observation", "appintents", "os", "packagedescription", "xctest",
            "darwin", "dispatch", "corefoundation", "coregraphics", "objectivec", "_concurrency",
            "apptemplate", "apptemplatecore", "apptemplatetests", "apptemplatecoretests",
        ]
        return ["", "core", "tests", "coretests"].contains { reserved.contains(name.lowercased() + $0) }
    }

    static func validateModuleName(_ module: String) throws {
        guard !module.isEmpty else {
            throw TemplateOpsError.validation("Module name must not be empty.")
        }
        let scalars = Array(module.unicodeScalars)
        guard let first = scalars.first, isASCIIIdentifierStart(first) else {
            throw TemplateOpsError.validation(
                "Module name '\(module)' is not a valid Swift identifier (must start with an ASCII letter or underscore)."
            )
        }
        for scalar in scalars.dropFirst() {
            guard isASCIIIdentifierContinue(scalar) else {
                throw TemplateOpsError.validation(
                    "Module name '\(module)' is not a valid Swift identifier (only ASCII letters, digits, and underscores are allowed)."
                )
            }
        }
        if conflictsWithModule(module) {
            throw TemplateOpsError.validation(
                "Module name '\(module)' conflicts with an imported or template module. Try '\(module)App' and keep the display name."
            )
        }
        if swiftKeywords.contains(module) {
            throw TemplateOpsError.validation(
                "Module name '\(module)' is a reserved Swift keyword and cannot be used as a module name."
            )
        }
    }

    static func validateBundleID(_ bundleID: String) throws {
        guard !bundleID.isEmpty else {
            throw TemplateOpsError.validation("Bundle ID must not be empty.")
        }
        let segments = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else {
            throw TemplateOpsError.validation(
                "Bundle ID '\(bundleID)' must contain at least two dot-separated segments (e.g. com.example.MyApp)."
            )
        }
        for segment in segments {
            guard !segment.isEmpty else {
                throw TemplateOpsError.validation(
                    "Bundle ID '\(bundleID)' contains an empty segment (leading, trailing, or consecutive dots are not allowed)."
                )
            }
            let scalars = Array(segment.unicodeScalars)
            guard let first = scalars.first, let last = scalars.last,
                  isASCIIAlphanumeric(first), isASCIIAlphanumeric(last) else {
                throw TemplateOpsError.validation(
                    "Bundle ID '\(bundleID)' has invalid segment '\(segment)' (segments must start and end with an ASCII letter or digit)."
                )
            }
            for scalar in scalars {
                guard isASCIIAlphanumeric(scalar) || scalar == "-" else {
                    if scalar == "_" {
                        throw TemplateOpsError.validation(
                            "Bundle ID '\(bundleID)' contains an underscore ('_'), which Apple CFBundleIdentifier forbids. Use hyphens instead (e.g. --bundle-id \(bundleID.replacingOccurrences(of: "_", with: "-")))."
                        )
                    }
                    throw TemplateOpsError.validation(
                        "Bundle ID '\(bundleID)' contains invalid character '\(scalar)' (only ASCII letters, digits, hyphens, and dots are allowed)."
                    )
                }
            }
        }
    }

    static func validateCategory(_ category: String) throws {
        guard validCategories.contains(category) else {
            throw TemplateOpsError.validation(
                "Invalid LSApplicationCategoryType '\(category)'. Use a valid Apple macOS category such as 'public.app-category.utilities', 'public.app-category.productivity', or 'public.app-category.developer-tools'."
            )
        }
    }

    static func validateDistributionAndSandbox(
        distribution: String,
        sandboxString: String
    ) throws -> (distribution: String, sandbox: Bool) {
        guard distribution == "direct" || distribution == "appstore" else {
            throw TemplateOpsError.validation(
                "Distribution must be 'direct' or 'appstore' (got '\(distribution)')."
            )
        }
        let sandbox: Bool
        switch sandboxString {
        case "true": sandbox = true
        case "false": sandbox = false
        default:
            throw TemplateOpsError.validation(
                "Sandbox must be 'true' or 'false' (got '\(sandboxString)')."
            )
        }
        if distribution == "appstore" && !sandbox {
            throw TemplateOpsError.validation(
                "Conflicting profile: --distribution appstore requires --sandbox true (Mac App Store apps must be sandboxed)."
            )
        }
        return (distribution, sandbox)
    }

    static func validateRepo(_ repo: String) throws -> (owner: String, name: String) {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw TemplateOpsError.validation(
                "Repository '\(repo)' must be in 'owner/repo' format (e.g. acme/my-app), or omit --repo if not set yet."
            )
        }
        let owner = String(parts[0])
        let name = String(parts[1])
        guard !owner.isEmpty, !name.isEmpty else {
            throw TemplateOpsError.validation(
                "Repository '\(repo)' must have non-empty owner and repo names."
            )
        }
        if owner.uppercased() == "OWNER" {
            throw TemplateOpsError.validation(
                "Repository '\(repo)' uses placeholder owner 'OWNER'. Omit --repo instead when no repository is configured yet."
            )
        }
        guard isValidRepoComponent(owner), isValidRepoComponent(name),
              owner != ".", owner != "..", name != ".", name != ".." else {
            throw TemplateOpsError.validation(
                "Repository '\(repo)' contains invalid characters. Expected 'owner/repo' with letters, digits, '.', '_', or '-'."
            )
        }
        return (owner, name)
    }

    private static func isValidRepoComponent(_ component: String) -> Bool {
        for scalar in component.unicodeScalars {
            let ok = isASCIIAlphanumeric(scalar) || scalar == "-" || scalar == "_" || scalar == "."
            if !ok { return false }
        }
        return true
    }

    private static func isASCIIIdentifierStart(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z") || scalar == "_"
    }

    private static func isASCIIIdentifierContinue(_ scalar: UnicodeScalar) -> Bool {
        isASCIIIdentifierStart(scalar) || (scalar >= "0" && scalar <= "9")
    }

    private static func isASCIIAlphanumeric(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
    }

    static func suggestModuleName(from displayName: String) -> String {
        let words = displayName.unicodeScalars.split { !isASCIIAlphanumeric($0) }
        var candidate = ""
        for word in words {
            let str = String(word)
            guard let first = str.first else { continue }
            candidate += String(first).uppercased() + str.dropFirst()
        }
        if candidate.isEmpty {
            return "MyApp"
        }
        if let firstScalar = candidate.unicodeScalars.first, !isASCIIIdentifierStart(firstScalar) {
            candidate = "App" + candidate
        }
        if swiftKeywords.contains(candidate) || conflictsWithModule(candidate) {
            candidate += "App"
        }
        return candidate
    }

    static func suggestBundleSegment(from moduleName: String) -> String {
        let replaced = moduleName.replacingOccurrences(of: "_", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return replaced.isEmpty ? "app" : replaced
    }

    // MARK: - Filesystem Safety & Plist Helpers

    static func assertSafeRelativePath(_ relPath: String) throws {
        guard !relPath.isEmpty, !relPath.hasPrefix("/") else {
            throw TemplateOpsError.preflight("Invalid relative path '\(relPath)'.")
        }
        let parts = relPath.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                throw TemplateOpsError.preflight("Unsafe path traversal component in '\(relPath)'.")
            }
        }
    }

    static func assertNoSymlink(root: String, relativePath: String) throws {
        try assertSafeRelativePath(relativePath)
        let components = relativePath.split(separator: "/").map(String.init)
        var current = root
        for component in components {
            current = (current as NSString).appendingPathComponent(component)
            var st = stat()
            if lstat(current, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw TemplateOpsError.preflight(
                        "Refusing to operate through symbolic link at '\(relativePath)' (component '\(component)')."
                    )
                }
            } else if errno != ENOENT {
                let errStr = String(cString: strerror(errno))
                throw TemplateOpsError.io("Cannot inspect '\(relativePath)': \(errStr)")
            }
        }
    }

    static func pathExistsNoFollow(_ fullPath: String) -> Bool {
        var st = stat()
        return lstat(fullPath, &st) == 0
    }

    static func isRealDirectory(_ fullPath: String) -> Bool {
        var st = stat()
        guard lstat(fullPath, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func isRealRegularFile(_ fullPath: String) -> Bool {
        var st = stat()
        guard lstat(fullPath, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    static func collectRegularFilesSafely(root: String, relativeDir: String) throws -> [String] {
        try assertNoSymlink(root: root, relativePath: relativeDir)
        let fullDir = (root as NSString).appendingPathComponent(relativeDir)
        guard isRealDirectory(fullDir) else {
            throw TemplateOpsError.preflight("Expected directory '\(relativeDir)' is missing or not a directory.")
        }

        var results: [String] = []
        func walk(_ rel: String) throws {
            let abs = (root as NSString).appendingPathComponent(rel)
            let entries: [String]
            do {
                entries = try FileManager.default.contentsOfDirectory(atPath: abs).sorted()
            } catch {
                throw TemplateOpsError.io("Failed listing '\(rel)': \(error.localizedDescription)")
            }
            for entry in entries {
                let childRel = (rel as NSString).appendingPathComponent(entry)
                let childAbs = (root as NSString).appendingPathComponent(childRel)
                var st = stat()
                if lstat(childAbs, &st) != 0 {
                    let errStr = String(cString: strerror(errno))
                    throw TemplateOpsError.io("Cannot stat '\(childRel)': \(errStr)")
                }
                let kind = st.st_mode & S_IFMT
                if kind == S_IFLNK {
                    throw TemplateOpsError.preflight("Refusing to traverse symbolic link at '\(childRel)'.")
                } else if kind == S_IFDIR {
                    try walk(childRel)
                } else if kind == S_IFREG {
                    results.append(childRel)
                }
            }
        }
        try walk(relativeDir)
        return results
    }

    static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func atomicWriteData(_ data: Data, toPath path: String, mode: mode_t? = nil) throws {
        let targetURL = URL(fileURLWithPath: path)
        let parentURL = targetURL.deletingLastPathComponent()
        let tempURL = parentURL.appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)")

        var fileMode: mode_t = mode ?? 0o644
        if mode == nil {
            var st = stat()
            if lstat(path, &st) == 0 {
                fileMode = st.st_mode & 0o777
            }
        }

        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY, fileMode)
        if fd < 0 {
            let errStr = String(cString: strerror(errno))
            throw TemplateOpsError.io("Failed to create temp file near '\(path)': \(errStr)")
        }

        var cleanupTemp = true
        defer {
            if cleanupTemp {
                unlink(tempURL.path)
            }
        }

        var fdOpen = true
        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < rawBuffer.count {
                    let n = write(fd, base.advanced(by: written), rawBuffer.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        let errStr = String(cString: strerror(errno))
                        throw TemplateOpsError.io("Failed writing '\(tempURL.path)': \(errStr)")
                    }
                    written += n
                }
            }
            if fsync(fd) != 0 {
                let errStr = String(cString: strerror(errno))
                throw TemplateOpsError.io("Failed fsyncing '\(tempURL.path)': \(errStr)")
            }
            fdOpen = false
            if close(fd) != 0 {
                let errStr = String(cString: strerror(errno))
                throw TemplateOpsError.io("Failed closing '\(tempURL.path)': \(errStr)")
            }
        } catch {
            if fdOpen {
                _ = close(fd)
            }
            throw error
        }

        if Darwin.rename(tempURL.path, path) != 0 {
            let errStr = String(cString: strerror(errno))
            throw TemplateOpsError.io("Failed atomically replacing '\(path)': \(errStr)")
        }
        cleanupTemp = false
    }

    @discardableResult
    static func runPlistTool(root: String, arguments: [String]) throws -> String {
        let toolPath = (root as NSString).appendingPathComponent(plistToolRelativePath)
        guard isRealRegularFile(toolPath) else {
            throw TemplateOpsError.preflight("Required helper '\(plistToolRelativePath)' is missing.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", toolPath] + arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw TemplateOpsError.subprocess("Failed to launch plist_tool.swift: \(error.localizedDescription)")
        }

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TemplateOpsError.subprocess(
                detail.isEmpty ? "plist_tool.swift exited with status \(process.terminationStatus)" : detail
            )
        }
        return stdout.hasSuffix("\n") ? String(stdout.dropLast()) : stdout
    }

    static func plistToolHasKey(root: String, plistPath: String, key: String) throws -> Bool {
        let toolPath = (root as NSString).appendingPathComponent(plistToolRelativePath)
        guard isRealRegularFile(toolPath) else {
            throw TemplateOpsError.preflight("Required helper '\(plistToolRelativePath)' is missing.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", toolPath, "has", plistPath, key]

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        try process.run()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if process.terminationStatus == 0 {
            return true
        } else if process.terminationStatus == 1 {
            return false
        } else {
            let detail = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw TemplateOpsError.subprocess(
                detail.isEmpty ? "plist_tool.swift has failed with status \(process.terminationStatus)" : detail
            )
        }
    }

    // MARK: - Transaction with Rollback

    final class FileTransaction {
        private let root: String
        private let backupDir: URL
        private var backedUpFiles: [(relPath: String, backupURL: URL, mode: mode_t)] = []
        private var backedUpRelSet: Set<String> = []
        private var movedDirs: [(from: String, to: String)] = []
        private var renamedFiles: [(from: String, to: String)] = []
        private var committed = false

        init(root: String) throws {
            self.root = root
            let base = FileManager.default.temporaryDirectory
            self.backupDir = base.appendingPathComponent("applefactory-tx-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        }

        func backupIfNeeded(relPath: String) throws {
            guard !backedUpRelSet.contains(relPath) else { return }
            let absPath = (root as NSString).appendingPathComponent(relPath)
            guard TemplateOps.isRealRegularFile(absPath) else { return }

            var st = stat()
            guard lstat(absPath, &st) == 0 else { return }
            let mode = st.st_mode & 0o777

            let data = try Data(contentsOf: URL(fileURLWithPath: absPath))
            let backupFile = backupDir.appendingPathComponent("\(backedUpFiles.count).bak")
            try data.write(to: backupFile)
            backedUpFiles.append((relPath: relPath, backupURL: backupFile, mode: mode))
            backedUpRelSet.insert(relPath)
        }

        func moveDirectory(fromRel: String, toRel: String) throws {
            let fromAbs = (root as NSString).appendingPathComponent(fromRel)
            let toAbs = (root as NSString).appendingPathComponent(toRel)
            if Darwin.rename(fromAbs, toAbs) != 0 {
                let errStr = String(cString: strerror(errno))
                throw TemplateOpsError.io("Failed moving '\(fromRel)' -> '\(toRel)': \(errStr)")
            }
            movedDirs.append((from: fromRel, to: toRel))
        }

        func renameFile(fromRel: String, toRel: String) throws {
            let fromAbs = (root as NSString).appendingPathComponent(fromRel)
            let toAbs = (root as NSString).appendingPathComponent(toRel)
            if renamex_np(fromAbs, toAbs, UInt32(RENAME_EXCL)) != 0 {
                let errStr = String(cString: strerror(errno))
                throw TemplateOpsError.io("Failed renaming '\(fromRel)' -> '\(toRel)': \(errStr)")
            }
            renamedFiles.append((from: fromRel, to: toRel))
        }

        func writeFile(relPath: String, data: Data) throws {
            try backupIfNeeded(relPath: relPath)
            let absPath = (root as NSString).appendingPathComponent(relPath)
            try TemplateOps.atomicWriteData(data, toPath: absPath)
        }

        func deleteFile(relPath: String) throws {
            let absPath = (root as NSString).appendingPathComponent(relPath)
            guard TemplateOps.isRealRegularFile(absPath) else { return }
            try backupIfNeeded(relPath: relPath)
            if unlink(absPath) != 0 {
                let errStr = String(cString: strerror(errno))
                throw TemplateOpsError.io("Failed removing '\(relPath)': \(errStr)")
            }
        }

        func commit() {
            committed = true
            try? FileManager.default.removeItem(at: backupDir)
        }

        func rollback() {
            guard !committed else { return }
            for item in renamedFiles.reversed() {
                let fromAbs = (root as NSString).appendingPathComponent(item.to)
                let toAbs = (root as NSString).appendingPathComponent(item.from)
                _ = Darwin.rename(fromAbs, toAbs)
            }
            for item in movedDirs.reversed() {
                let fromAbs = (root as NSString).appendingPathComponent(item.to)
                let toAbs = (root as NSString).appendingPathComponent(item.from)
                _ = Darwin.rename(fromAbs, toAbs)
            }
            for item in backedUpFiles.reversed() {
                let absPath = (root as NSString).appendingPathComponent(item.relPath)
                let parent = (absPath as NSString).deletingLastPathComponent
                try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                if let data = try? Data(contentsOf: item.backupURL) {
                    try? TemplateOps.atomicWriteData(data, toPath: absPath, mode: item.mode)
                }
            }
            try? FileManager.default.removeItem(at: backupDir)
        }
    }

    // MARK: - refresh-manifest

    static func parseRootOnly(_ args: [String]) throws -> String {
        if args.isEmpty {
            return FileManager.default.currentDirectoryPath
        }
        if args.count == 2 && args[0] == "--root" {
            return args[1]
        }
        throw TemplateOpsError.usage("Expected [--root <dir>] after the manifest command.")
    }

    static func refreshManifest(root: String, verifyOnly: Bool) throws {
        try assertNoSymlink(root: root, relativePath: manifestRelativePath)
        let absManifest = (root as NSString).appendingPathComponent(manifestRelativePath)
        let existing = try JSONDecoder().decode(
            TemplateManifest.self, from: Data(contentsOf: URL(fileURLWithPath: absManifest))
        )
        let generation = Set(existing.generationFiles)
        let scaffolding = Set(existing.scaffoldingFiles.keys)
        guard existing.schemaVersion == 1, !generation.isEmpty, !scaffolding.isEmpty,
              generation.count == existing.generationFiles.count,
              existing.retainedFiles.count == Set(existing.retainedFiles).count,
              Set(existing.retainedFiles).isSubset(of: scaffolding),
              generation.isDisjoint(with: scaffolding), generation.contains(plistToolRelativePath),
              !generation.contains(manifestRelativePath), !scaffolding.contains(manifestRelativePath) else {
            throw TemplateOpsError.validation("Invalid or overlapping file inventories in \(manifestRelativePath).")
        }

        // Refresh only reviewed entries. Scanning the working tree could mistakenly authorize
        // a new private file for copying into generated apps or deletion during cleanup.
        func digests(_ files: Set<String>) throws -> [String: String] {
            var result: [String: String] = [:]
            for rel in files.sorted() {
                try assertNoSymlink(root: root, relativePath: rel)
                let path = (root as NSString).appendingPathComponent(rel)
                guard isRealRegularFile(path) else {
                    throw TemplateOpsError.validation("Missing inventory file: \(rel)")
                }
                result[rel] = sha256Hex(of: try Data(contentsOf: URL(fileURLWithPath: path)))
            }
            return result
        }

        let hashes = try digests(scaffolding)
        var pruneDirSet = Set(canonicalPruneDirectories)
        for rel in scaffolding where ["Scripts/tests/", "Tools/", "Templates/"].contains(where: rel.hasPrefix) {
            var parent = (rel as NSString).deletingLastPathComponent
            while !parent.isEmpty && parent != "Scripts" {
                pruneDirSet.insert(parent)
                parent = (parent as NSString).deletingLastPathComponent
            }
        }

        let orderedPruneDirs = pruneDirSet.sorted { lhs, rhs in
            let lDepth = lhs.split(separator: "/").count
            let rDepth = rhs.split(separator: "/").count
            if lDepth != rDepth { return lDepth > rDepth }
            return lhs < rhs
        }

        let manifest = TemplateManifest(
            schemaVersion: 1,
            generationFiles: generation.sorted(),
            retainedFiles: existing.retainedFiles.sorted(),
            generationHashes: try digests(generation),
            scaffoldingFiles: hashes,
            pruneDirectories: orderedPruneDirs
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(manifest)
        data.append(Data("\n".utf8))

        if verifyOnly {
            guard try Data(contentsOf: URL(fileURLWithPath: absManifest)) == data else {
                let expected = manifest.scaffoldingFiles.merging(manifest.generationHashes ?? [:]) { a, _ in a }
                let stored = existing.scaffoldingFiles.merging(existing.generationHashes ?? [:]) { a, _ in a }
                let changed = expected.keys.filter { expected[$0] != stored[$0] }.sorted()
                throw TemplateOpsError.validation(
                    "Stale \(manifestRelativePath). Review the inventory and changes before refreshing. " +
                    changed.joined(separator: ", ")
                )
            }
            return
        }
        try atomicWriteData(data, toPath: absManifest)

        let decoded = try JSONDecoder().decode(TemplateManifest.self, from: Data(contentsOf: URL(fileURLWithPath: absManifest)))
        guard decoded.schemaVersion == 1, decoded.scaffoldingFiles == hashes,
              decoded.generationHashes == manifest.generationHashes else {
            throw TemplateOpsError.io("Manifest verification failed after writing \(manifestRelativePath).")
        }
    }

    // MARK: - rename

    static func handleRename(_ args: [String]) throws {
        var root = FileManager.default.currentDirectoryPath
        var moduleName: String?
        var bundleID: String?
        var displayName: String?

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--root":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--root requires a value") }
                root = args[i + 1]; i += 2
            case "--module":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--module requires a value") }
                moduleName = args[i + 1]; i += 2
            case "--bundle-id":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--bundle-id requires a value") }
                bundleID = args[i + 1]; i += 2
            case "--display-name":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--display-name requires a value") }
                displayName = args[i + 1]; i += 2
            default:
                throw TemplateOpsError.usage("Unknown argument '\(args[i])' for rename.")
            }
        }

        guard let module = moduleName, !module.isEmpty else {
            throw TemplateOpsError.usage("rename requires --module <ModuleName>.")
        }
        guard let fullBundleID = bundleID, !fullBundleID.isEmpty else {
            throw TemplateOpsError.usage("rename requires --bundle-id <FullBundleID>.")
        }
        let resolvedDisplayName = displayName ?? module

        // Phase 1: Preflight & Staging (ZERO writes to repo)
        try validateModuleName(module)
        try validateBundleID(fullBundleID)
        try validateDisplayName(resolvedDisplayName)

        if module == "AppTemplate" {
            throw TemplateOpsError.preflight(
                "Target module name 'AppTemplate' collides with the template placeholder Sources/AppTemplate."
            )
        }

        let requiredSourceDirs = [
            "Sources/AppTemplate",
            "Sources/AppTemplateCore",
            "Tests/AppTemplateCoreTests",
        ]
        for dir in requiredSourceDirs {
            try assertNoSymlink(root: root, relativePath: dir)
            let abs = (root as NSString).appendingPathComponent(dir)
            guard isRealDirectory(abs) else {
                throw TemplateOpsError.preflight(
                    "\(dir) not found. Has the template already been renamed?"
                )
            }
        }

        let hasAppTestsDir: Bool
        try assertNoSymlink(root: root, relativePath: "Tests/AppTemplateTests")
        let appTestsAbs = (root as NSString).appendingPathComponent("Tests/AppTemplateTests")
        if pathExistsNoFollow(appTestsAbs) {
            guard isRealDirectory(appTestsAbs) else {
                throw TemplateOpsError.preflight("Tests/AppTemplateTests exists but is not a directory.")
            }
            hasAppTestsDir = true
        } else {
            hasAppTestsDir = false
        }

        var dirMoves: [(from: String, to: String)] = [
            ("Sources/AppTemplate", "Sources/\(module)"),
            ("Sources/AppTemplateCore", "Sources/\(module)Core"),
            ("Tests/AppTemplateCoreTests", "Tests/\(module)CoreTests"),
        ]
        if hasAppTestsDir {
            dirMoves.append(("Tests/AppTemplateTests", "Tests/\(module)Tests"))
        }

        for (_, destRel) in dirMoves {
            try assertNoSymlink(root: root, relativePath: destRel)
            let destAbs = (root as NSString).appendingPathComponent(destRel)
            if pathExistsNoFollow(destAbs) {
                throw TemplateOpsError.preflight(
                    "Target collision: '\(destRel)' already exists. Aborting without modifying any files."
                )
            }
        }

        try assertNoSymlink(root: root, relativePath: "Resources/Info.plist")
        let infoPlistAbs = (root as NSString).appendingPathComponent("Resources/Info.plist")
        guard isRealRegularFile(infoPlistAbs) else {
            throw TemplateOpsError.preflight("Resources/Info.plist not found.")
        }

        try assertNoSymlink(root: root, relativePath: plistToolRelativePath)

        // Collect all files inside the template source/test dirs and check for symlinks.
        var sourceTreeFiles: [(oldDir: String, newDir: String, relPath: String)] = []
        for move in dirMoves {
            let files = try collectRegularFilesSafely(root: root, relativeDir: move.from)
            for rel in files {
                sourceTreeFiles.append((oldDir: move.from, newDir: move.to, relPath: rel))
            }
        }

        // Check all explicit owned template files for symlinks.
        var existingOwnedFiles: [String] = []
        for rel in renameOwnedTextFiles {
            try assertNoSymlink(root: root, relativePath: rel)
            let abs = (root as NSString).appendingPathComponent(rel)
            if pathExistsNoFollow(abs) {
                guard isRealRegularFile(abs) else {
                    throw TemplateOpsError.preflight("Owned path '\(rel)' is not a regular file.")
                }
                existingOwnedFiles.append(rel)
            }
        }

        // Derive bundle prefix (everything before the last '.').
        guard let lastDot = fullBundleID.lastIndex(of: ".") else {
            throw TemplateOpsError.validation("Bundle ID '\(fullBundleID)' must contain at least one dot.")
        }
        let bundlePrefix = String(fullBundleID[..<lastDot])

        // Stage Info.plist transformation & validation in a temp directory first.
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("applefactory-stage-rename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let stagedInfoPlist = stagingDir.appendingPathComponent("Info.plist").path
        try Data(contentsOf: URL(fileURLWithPath: infoPlistAbs)).write(to: URL(fileURLWithPath: stagedInfoPlist))
        _ = try runPlistTool(root: root, arguments: ["validate", stagedInfoPlist])

        let updatedCopyright: String?
        if try plistToolHasKey(root: root, plistPath: stagedInfoPlist, key: "NSHumanReadableCopyright") {
            let currentCopyright = try runPlistTool(root: root, arguments: ["get", stagedInfoPlist, "NSHumanReadableCopyright"])
            updatedCopyright = currentCopyright.replacingOccurrences(of: "AppTemplate", with: resolvedDisplayName)
        } else {
            updatedCopyright = nil
        }

        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfoPlist, "CFBundleName", resolvedDisplayName])
        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfoPlist, "CFBundleDisplayName", resolvedDisplayName])
        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfoPlist, "CFBundleExecutable", module])
        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfoPlist, "CFBundleIdentifier", fullBundleID])
        if let updatedCopyright {
            _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfoPlist, "NSHumanReadableCopyright", updatedCopyright])
        }

        // Stage all text transformations in memory/staging before committing anything.
        var stagedSourceUpdates: [(postMoveRelPath: String, renamedRelPath: String, data: Data)] = []
        let escapedDisplay = swiftStringEscape(resolvedDisplayName)

        for item in sourceTreeFiles {
            let abs = (root as NSString).appendingPathComponent(item.relPath)
            let originalData = try Data(contentsOf: URL(fileURLWithPath: abs))
            guard var text = String(data: originalData, encoding: .utf8) else {
                throw TemplateOpsError.preflight("Source file '\(item.relPath)' is not valid UTF-8.")
            }

            if item.relPath == "Sources/AppTemplate/AppTemplateApp.swift" {
                text = text.replacingOccurrences(
                    of: "WindowGroup(\"AppTemplate\")",
                    with: "WindowGroup(\"\(escapedDisplay)\")"
                )
            } else if item.relPath == "Sources/AppTemplateCore/Services/GreetingService.swift" {
                text = text.replacingOccurrences(
                    of: "Hello from AppTemplate",
                    with: "Hello from \(escapedDisplay)"
                )
            }

            text = text.replacingOccurrences(of: "com.example.AppTemplate", with: fullBundleID)
            text = text.replacingOccurrences(of: "com.example", with: bundlePrefix)
            text = text.replacingOccurrences(of: "AppTemplate", with: module)

            let suffix = String(item.relPath.dropFirst(item.oldDir.count))
            let postMoveRel = item.newDir + suffix
            let dirPart = (postMoveRel as NSString).deletingLastPathComponent
            let basePart = (postMoveRel as NSString).lastPathComponent
            let newBase = basePart.replacingOccurrences(of: "AppTemplate", with: module)
            let renamedRel = dirPart.isEmpty ? newBase : (dirPart as NSString).appendingPathComponent(newBase)

            stagedSourceUpdates.append((
                postMoveRelPath: postMoveRel,
                renamedRelPath: renamedRel,
                data: Data(text.utf8)
            ))
        }

        var stagedOwnedUpdates: [(relPath: String, data: Data)] = []
        for rel in existingOwnedFiles {
            let abs = (root as NSString).appendingPathComponent(rel)
            let originalData = try Data(contentsOf: URL(fileURLWithPath: abs))
            guard var text = String(data: originalData, encoding: .utf8) else {
                throw TemplateOpsError.preflight("Owned file '\(rel)' is not valid UTF-8.")
            }

            if rel == "NOTICE" {
                text = transformNoticeForRename(text, displayName: resolvedDisplayName)
            } else if rel == "LICENSE" {
                text = text.replacingOccurrences(of: "AppTemplate contributors", with: "\(resolvedDisplayName) contributors")
            } else {
                text = text.replacingOccurrences(of: "com.example.AppTemplate", with: fullBundleID)
                text = text.replacingOccurrences(of: "com.example", with: bundlePrefix)
                text = text.replacingOccurrences(of: "AppTemplate", with: module)
            }

            let newData = Data(text.utf8)
            if newData != originalData {
                stagedOwnedUpdates.append((relPath: rel, data: newData))
            }
        }

        // Phase 2: Commit with automatic rollback on failure
        let tx = try FileTransaction(root: root)
        do {
            // Back up all source files before moving directories so rollback is exact.
            for item in sourceTreeFiles {
                try tx.backupIfNeeded(relPath: item.relPath)
            }
            for item in stagedOwnedUpdates {
                try tx.backupIfNeeded(relPath: item.relPath)
            }
            try tx.backupIfNeeded(relPath: "Resources/Info.plist")

            for move in dirMoves {
                try tx.moveDirectory(fromRel: move.from, toRel: move.to)
            }

            for update in stagedSourceUpdates {
                if update.postMoveRelPath != update.renamedRelPath {
                    try tx.renameFile(fromRel: update.postMoveRelPath, toRel: update.renamedRelPath)
                }
                let abs = (root as NSString).appendingPathComponent(update.renamedRelPath)
                try atomicWriteData(update.data, toPath: abs)
            }

            for update in stagedOwnedUpdates {
                let abs = (root as NSString).appendingPathComponent(update.relPath)
                try atomicWriteData(update.data, toPath: abs)
            }

            _ = try runPlistTool(root: root, arguments: ["set-string", infoPlistAbs, "CFBundleName", resolvedDisplayName])
            _ = try runPlistTool(root: root, arguments: ["set-string", infoPlistAbs, "CFBundleDisplayName", resolvedDisplayName])
            _ = try runPlistTool(root: root, arguments: ["set-string", infoPlistAbs, "CFBundleExecutable", module])
            _ = try runPlistTool(root: root, arguments: ["set-string", infoPlistAbs, "CFBundleIdentifier", fullBundleID])
            if let updatedCopyright {
                _ = try runPlistTool(root: root, arguments: ["set-string", infoPlistAbs, "NSHumanReadableCopyright", updatedCopyright])
            }

            tx.commit()
        } catch {
            tx.rollback()
            throw error
        }
    }

    private static func transformNoticeForRename(_ text: String, displayName: String) -> String {
        var lines = text.components(separatedBy: "\n")
        if let first = lines.first, first == "AppTemplate" {
            lines[0] = displayName
        }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: "AppTemplate contributors", with: "\(displayName) contributors")
    }

    private static func swiftStringEscape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: - finalize

    private static func requireLegacyRename(root: String, app: String) throws {
        let info = "Resources/Info.plist"
        for path in ["Scripts/factory", "Sources/\(app)", info] {
            try assertNoSymlink(root: root, relativePath: path)
        }
        guard isRealRegularFile((root as NSString).appendingPathComponent("Scripts/factory")),
              isRealDirectory((root as NSString).appendingPathComponent("Sources/\(app)")),
              try runPlistTool(root: root, arguments: [
                  "get", (root as NSString).appendingPathComponent(info), "CFBundleExecutable",
              ]) == app else {
            throw TemplateOpsError.preflight(
                "Expected a legacy template renamed to '\(app)'. Setup files retained by generated apps are reference copies only."
            )
        }
    }

    static func handleFinalize(_ args: [String]) throws {
        var root = FileManager.default.currentDirectoryPath
        var appName: String?
        var explicitDisplayName: String?
        var descriptionText: String?
        var repoArg: String?
        var categoryArg: String?
        var copyrightArg: String?
        var distribution = "direct"
        var sandboxString = "true"

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--root":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--root requires a value") }
                root = args[i + 1]; i += 2
            case "--app":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--app requires a value") }
                appName = args[i + 1]; i += 2
            case "--display-name":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--display-name requires a value") }
                explicitDisplayName = args[i + 1]; i += 2
            case "--description":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--description requires a value") }
                descriptionText = args[i + 1]; i += 2
            case "--repo":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--repo requires a value") }
                repoArg = args[i + 1]; i += 2
            case "--category":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--category requires a value") }
                categoryArg = args[i + 1]; i += 2
            case "--copyright":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--copyright requires a value") }
                copyrightArg = args[i + 1]; i += 2
            case "--distribution":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--distribution requires a value") }
                distribution = args[i + 1]; i += 2
            case "--sandbox":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--sandbox requires a value") }
                sandboxString = args[i + 1]; i += 2
            default:
                throw TemplateOpsError.usage("Unknown argument '\(args[i])' for finalize.")
            }
        }

        guard let app = appName, !app.isEmpty else {
            throw TemplateOpsError.usage("finalize requires --app <ModuleName>.")
        }
        guard let category = categoryArg, !category.isEmpty else {
            throw TemplateOpsError.usage("finalize requires --category <LSApplicationCategoryType>.")
        }

        // Phase 1: Preflight ALL inputs & files before writing anything
        try validateModuleName(app)
        try requireLegacyRename(root: root, app: app)
        try validateCategory(category)
        let (validatedDistribution, sandbox) = try validateDistributionAndSandbox(
            distribution: distribution,
            sandboxString: sandboxString
        )

        if let desc = descriptionText, !desc.isEmpty {
            try validateSingleLineText(desc, field: "Description")
        }
        if let holder = copyrightArg, !holder.isEmpty {
            try validateSingleLineText(holder, field: "Copyright holder")
        }

        let parsedRepo: (owner: String, name: String, full: String)?
        if let rawRepo = repoArg, !rawRepo.isEmpty {
            let r = try validateRepo(rawRepo)
            parsedRepo = (owner: r.owner, name: r.name, full: "\(r.owner)/\(r.name)")
        } else {
            parsedRepo = nil
        }

        // Check symlink safety on all owned paths touched by finalize.
        let finalizePathsToCheck = [
            "Resources/Info.plist",
            "Resources/Entitlements.plist",
            "LICENSE",
            "NOTICE",
            ".github/CODEOWNERS",
            ".github/ISSUE_TEMPLATE/config.yml",
            ".github/workflows/rebrand-smoke.yml",
            ".github/workflows/matrix.yml",
            plistToolRelativePath,
        ] + finalizeOwnedRepoFiles

        for rel in finalizePathsToCheck {
            try assertNoSymlink(root: root, relativePath: rel)
        }

        let infoPlistAbs = (root as NSString).appendingPathComponent("Resources/Info.plist")
        let entitlementsAbs = (root as NSString).appendingPathComponent("Resources/Entitlements.plist")
        guard isRealRegularFile(infoPlistAbs) else {
            throw TemplateOpsError.preflight("Resources/Info.plist not found.")
        }
        guard isRealRegularFile(entitlementsAbs) else {
            throw TemplateOpsError.preflight("Resources/Entitlements.plist not found.")
        }

        // Stage & validate both plists using plist_tool.swift BEFORE touching repo files.
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("applefactory-stage-finalize-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let stagedInfo = stagingDir.appendingPathComponent("Info.plist").path
        let stagedEntitlements = stagingDir.appendingPathComponent("Entitlements.plist").path
        try Data(contentsOf: URL(fileURLWithPath: infoPlistAbs)).write(to: URL(fileURLWithPath: stagedInfo))
        try Data(contentsOf: URL(fileURLWithPath: entitlementsAbs)).write(to: URL(fileURLWithPath: stagedEntitlements))

        _ = try runPlistTool(root: root, arguments: ["validate", stagedInfo])
        _ = try runPlistTool(root: root, arguments: ["validate", stagedEntitlements, "--no-comments"])

        // Resolve displayName: explicit flag > existing Info.plist CFBundleDisplayName (if not placeholder) > --app.
        let resolvedDisplayName: String
        if let explicit = explicitDisplayName {
            try validateDisplayName(explicit)
            resolvedDisplayName = explicit
        } else if try plistToolHasKey(root: root, plistPath: stagedInfo, key: "CFBundleDisplayName") {
            let existing = try runPlistTool(root: root, arguments: ["get", stagedInfo, "CFBundleDisplayName"])
            if !existing.isEmpty && existing != "AppTemplate" {
                try validateDisplayName(existing)
                resolvedDisplayName = existing
            } else {
                resolvedDisplayName = app
            }
        } else {
            resolvedDisplayName = app
        }

        // Compute new NSHumanReadableCopyright if --copyright provided.
        let newInfoCopyright: String?
        if let holder = copyrightArg, !holder.isEmpty {
            let current: String
            if try plistToolHasKey(root: root, plistPath: stagedInfo, key: "NSHumanReadableCopyright") {
                current = try runPlistTool(root: root, arguments: ["get", stagedInfo, "NSHumanReadableCopyright"])
            } else {
                current = "Copyright 2026 \(app) contributors. Apache License 2.0."
            }
            newInfoCopyright = replaceCopyrightHolder(
                in: current,
                app: app,
                displayName: resolvedDisplayName,
                holder: holder,
                avoidDoublePeriodBeforeApache: true
            )
        } else {
            newInfoCopyright = nil
        }

        // Test all plist mutations on staged copies first!
        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfo, "LSApplicationCategoryType", category])
        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfo, "AppleFactoryDistribution", validatedDistribution])
        _ = try runPlistTool(root: root, arguments: ["set-bool", stagedInfo, "AppleFactorySandbox", sandbox ? "true" : "false"])
        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfo, "CFBundleName", resolvedDisplayName])
        _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfo, "CFBundleDisplayName", resolvedDisplayName])
        if let newInfoCopyright {
            _ = try runPlistTool(root: root, arguments: ["set-string", stagedInfo, "NSHumanReadableCopyright", newInfoCopyright])
        }
        _ = try runPlistTool(
            root: root,
            arguments: ["set-bool", stagedEntitlements, "com.apple.security.app-sandbox", sandbox ? "true" : "false", "--no-comments"]
        )
        let stagedSandboxReadback = try runPlistTool(root: root, arguments: ["get", stagedEntitlements, "com.apple.security.app-sandbox"])
        guard stagedSandboxReadback == (sandbox ? "true" : "false") else {
            throw TemplateOpsError.preflight("Staged sandbox verification failed.")
        }

        // Stage text file updates in memory before touching anything on disk.
        var stagedWrites: [(relPath: String, data: Data)] = []
        var filesToDelete: [String] = []

        // Always remove template-only CI workflows in both retained and stripped modes.
        for templateWorkflow in [".github/workflows/rebrand-smoke.yml", ".github/workflows/matrix.yml"] {
            if isRealRegularFile((root as NSString).appendingPathComponent(templateWorkflow)) {
                filesToDelete.append(templateWorkflow)
            }
        }

        // LICENSE
        let licenseAbs = (root as NSString).appendingPathComponent("LICENSE")
        if isRealRegularFile(licenseAbs), let holder = copyrightArg, !holder.isEmpty {
            let orig = try readUTF8File(licenseAbs, relPath: "LICENSE")
            let updated = replaceCopyrightHolder(
                in: orig,
                app: app,
                displayName: resolvedDisplayName,
                holder: holder,
                avoidDoublePeriodBeforeApache: false
            )
            if updated != orig {
                stagedWrites.append(("LICENSE", Data(updated.utf8)))
            }
        }

        // NOTICE (preserve AppleFactory acknowledgement!)
        let noticeAbs = (root as NSString).appendingPathComponent("NOTICE")
        if isRealRegularFile(noticeAbs) {
            let orig = try readUTF8File(noticeAbs, relPath: "NOTICE")
            var lines = orig.components(separatedBy: "\n")
            if let first = lines.first, first == app || first == "AppTemplate" {
                lines[0] = resolvedDisplayName
            }
            var updated = lines.joined(separator: "\n")
            if let holder = copyrightArg, !holder.isEmpty {
                updated = replaceCopyrightHolder(
                    in: updated,
                    app: app,
                    displayName: resolvedDisplayName,
                    holder: holder,
                    avoidDoublePeriodBeforeApache: false
                )
            }
            if updated != orig {
                stagedWrites.append(("NOTICE", Data(updated.utf8)))
            }
        }

        // .github/CODEOWNERS
        let codeownersAbs = (root as NSString).appendingPathComponent(".github/CODEOWNERS")
        if isRealRegularFile(codeownersAbs) {
            if let repo = parsedRepo {
                let orig = try readUTF8File(codeownersAbs, relPath: ".github/CODEOWNERS")
                let updated = orig.replacingOccurrences(of: "@ethancooke", with: "@\(repo.owner)")
                if updated != orig {
                    stagedWrites.append((".github/CODEOWNERS", Data(updated.utf8)))
                }
            } else {
                filesToDelete.append(".github/CODEOWNERS")
            }
        }

        // .github/ISSUE_TEMPLATE/config.yml
        let issueConfigAbs = (root as NSString).appendingPathComponent(".github/ISSUE_TEMPLATE/config.yml")
        if isRealRegularFile(issueConfigAbs) {
            let orig = try readUTF8File(issueConfigAbs, relPath: ".github/ISSUE_TEMPLATE/config.yml")
            let updated: String
            if let repo = parsedRepo {
                updated = orig
                    .replacingOccurrences(of: "ethancooke/AppleFactory", with: repo.full)
                    .replacingOccurrences(of: "AppleFactory", with: resolvedDisplayName)
            } else {
                updated = "blank_issues_enabled: true\n"
            }
            if updated != orig {
                stagedWrites.append((".github/ISSUE_TEMPLATE/config.yml", Data(updated.utf8)))
            }
        }

        // Owned docs & community files (README, AGENTS, CONTRIBUTING, SECURITY, PRIVACY, docs/*, templates)
        for rel in finalizeOwnedRepoFiles {
            let abs = (root as NSString).appendingPathComponent(rel)
            guard isRealRegularFile(abs) else { continue }
            let orig = try readUTF8File(abs, relPath: rel)
            var updated = orig

            if let repo = parsedRepo {
                updated = updated.replacingOccurrences(of: "ethancooke/AppleFactory", with: repo.full)
            } else {
                updated = updated.replacingOccurrences(of: "https://github.com/ethancooke/AppleFactory.git", with: "<your-repo-url>")
                updated = updated.replacingOccurrences(of: "https://github.com/ethancooke/AppleFactory", with: "<your-repo-url>")
                updated = updated.replacingOccurrences(of: "ethancooke/AppleFactory", with: "<your-owner>/\(app)")
            }

            if validatedDistribution == "appstore" {
                updated = updated.replacingOccurrences(of: ".github/workflows/release.yml", with: ".github/workflows/release.yml.disabled")
            }
            if rel == "README.md" {
                updated = updateReadmeForFinalize(
                    updated,
                    app: app,
                    displayName: resolvedDisplayName,
                    description: descriptionText
                )
            } else if rel == "AGENTS.md" {
                updated = updateAgentsForFinalize(
                    updated,
                    app: app,
                    displayName: resolvedDisplayName,
                    description: descriptionText,
                    distribution: validatedDistribution,
                    sandbox: sandbox
                )
            }

            updated = updated.replacingOccurrences(of: "cd AppleFactory", with: "cd \(app)")
            updated = updated.replacingOccurrences(of: "AppleFactory", with: resolvedDisplayName)

            if updated != orig {
                stagedWrites.append((rel, Data(updated.utf8)))
            }
        }

        // Phase 2: Atomic Commit with Rollback
        let tx = try FileTransaction(root: root)
        do {
            try tx.backupIfNeeded(relPath: "Resources/Info.plist")
            try tx.backupIfNeeded(relPath: "Resources/Entitlements.plist")

            for (rel, data) in stagedWrites {
                try tx.writeFile(relPath: rel, data: data)
            }
            for rel in filesToDelete {
                try tx.deleteFile(relPath: rel)
            }

            if validatedDistribution == "appstore" {
                let workflow = ".github/workflows/release.yml"
                try assertNoSymlink(root: root, relativePath: workflow)
                if isRealRegularFile((root as NSString).appendingPathComponent(workflow)) {
                    try tx.renameFile(fromRel: workflow, toRel: workflow + ".disabled")
                }
            }
            try tx.writeFile(relPath: "Resources/Info.plist", data: Data(contentsOf: URL(fileURLWithPath: stagedInfo)))
            try tx.writeFile(relPath: "Resources/Entitlements.plist", data: Data(contentsOf: URL(fileURLWithPath: stagedEntitlements)))

            // Final read-back verification on committed plists
            let finalSandbox = try runPlistTool(root: root, arguments: ["get", entitlementsAbs, "com.apple.security.app-sandbox"])
            guard finalSandbox == (sandbox ? "true" : "false") else {
                throw TemplateOpsError.io("Post-commit sandbox verification failed.")
            }

            tx.commit()
        } catch {
            tx.rollback()
            throw error
        }
    }

    private static func replaceCopyrightHolder(
        in text: String,
        app: String,
        displayName: String,
        holder: String,
        avoidDoublePeriodBeforeApache: Bool
    ) -> String {
        var result = text
        let targets = Array(Set(["\(displayName) contributors", "\(app) contributors", "AppTemplate contributors"]))
            .sorted { $0.count > $1.count }
        for target in targets {
            if result.contains(target) {
                result = result.replacingOccurrences(of: target, with: holder)
                break
            }
        }
        if avoidDoublePeriodBeforeApache && holder.hasSuffix(".") {
            result = result.replacingOccurrences(of: "\(holder). Apache", with: "\(holder) Apache")
        }
        return result
    }

    private static func updateReadmeForFinalize(
        _ content: String,
        app: String,
        displayName: String,
        description: String?
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        if let first = lines.first, first == "# AppleFactory" || first == "# \(app)" || first == "# AppTemplate" {
            lines[0] = "# \(displayName)"
        }

        if let desc = description, !desc.isEmpty {
            // Find the opening template paragraph starting with "A **macOS app template**" (or line 2 if already single-line).
            if let startIdx = lines.firstIndex(where: { $0.hasPrefix("A **macOS app template**") }) {
                var endIdx = startIdx
                while endIdx + 1 < lines.count && !lines[endIdx + 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    endIdx += 1
                }
                lines.replaceSubrange(startIdx...endIdx, with: [desc])
            } else if lines.count >= 3, lines[0] == "# \(displayName)", lines[1].isEmpty,
                      !lines[2].hasPrefix("#"), !lines[2].hasPrefix("[!["), !lines[2].hasPrefix("---") {
                lines[2] = desc
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func updateAgentsForFinalize(
        _ content: String,
        app: String,
        displayName: String,
        description: String?,
        distribution: String,
        sandbox: Bool
    ) -> String {
        var result = content

        let projectBody: String
        if let desc = description, !desc.isEmpty {
            projectBody = """
            \(displayName) — \(desc)

            Native macOS app (Apple Silicon, macOS 14+). Swift 6 strict concurrency.
            SwiftUI-first. Swift Package Manager layout.
            """
        } else {
            projectBody = """
            \(displayName) is a **native macOS app** (Apple Silicon, macOS 14+). Swift 6 strict concurrency.
            SwiftUI-first. Swift Package Manager layout.
            """
        }
        result = replaceMarkdownSection(in: result, heading: "## Project", newBody: projectBody)

        let distBody = distributionSummaryMarkdown(distribution: distribution, sandbox: sandbox)
        result = replaceMarkdownSection(in: result, heading: "## Distribution", newBody: distBody)

        return result
    }

    private static func replaceMarkdownSection(in content: String, heading: String, newBody: String) -> String {
        var lines = content.components(separatedBy: "\n")
        guard let headingIdx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == heading }) else {
            return content
        }
        var nextHeadingIdx = lines.count
        for idx in (headingIdx + 1)..<lines.count {
            if lines[idx].hasPrefix("## ") {
                nextHeadingIdx = idx
                break
            }
        }
        let replacement = [heading, ""] + newBody.components(separatedBy: "\n") + [""]
        lines.replaceSubrange(headingIdx..<nextHeadingIdx, with: replacement)
        return lines.joined(separator: "\n")
    }

    private static func distributionSummaryMarkdown(distribution: String, sandbox: Bool) -> String {
        if distribution == "appstore" {
            return """
            The shipped app targets **Mac App Store preparation with App Sandbox** enabled
            (`com.apple.security.app-sandbox = true` in `Resources/Entitlements.plist`). Direct
            Developer ID notarization and DMG publishing do not apply to App Store builds; see
            [`docs/RELEASING.md`](docs/RELEASING.md) for App Store archiving guidance.
            """
        }
        if sandbox {
            return """
            The shipped app uses **direct distribution with App Sandbox and hardened runtime**
            (`com.apple.security.app-sandbox = true`), signed with a Developer ID and notarized for
            direct (non-App-Store) distribution. `Scripts/release.sh` assembles the `.app` from the SPM
            release binary, signs it, optionally notarizes + staples, and packages a `.dmg`/`.zip`. It
            uses local ad-hoc signing by default. Select `--mode release` for distribution. See
            [`docs/RELEASING.md`](docs/RELEASING.md).
            """
        }
        return """
        The shipped app uses **direct distribution (non-sandboxed) with hardened runtime**
        (`com.apple.security.app-sandbox = false`), signed with a Developer ID and notarized for
        direct (non-App-Store) distribution. `Scripts/release.sh` assembles the `.app` from the SPM
        release binary, signs it, optionally notarizes + staples, and packages a `.dmg`/`.zip`. It
        uses local ad-hoc signing by default. Select `--mode release` for distribution. See
        [`docs/RELEASING.md`](docs/RELEASING.md).
        """
    }

    // MARK: - strip

    static func handleStrip(_ args: [String]) throws {
        var root = FileManager.default.currentDirectoryPath
        var appName: String?
        var explicitDisplayName: String?
        var explicitDescription: String?
        var distribution: String?
        var explicitSandboxString: String?
        var force = false

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--root":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--root requires a value") }
                root = args[i + 1]; i += 2
            case "--app":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--app requires a value") }
                appName = args[i + 1]; i += 2
            case "--display-name":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--display-name requires a value") }
                explicitDisplayName = args[i + 1]; i += 2
            case "--description":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--description requires a value") }
                explicitDescription = args[i + 1]; i += 2
            case "--distribution":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--distribution requires a value") }
                distribution = args[i + 1]; i += 2
            case "--sandbox":
                guard i + 1 < args.count else { throw TemplateOpsError.usage("--sandbox requires a value") }
                explicitSandboxString = args[i + 1]; i += 2
            case "--force":
                force = true; i += 1
            default:
                throw TemplateOpsError.usage("Unknown argument '\(args[i])' for strip.")
            }
        }

        guard let app = appName, !app.isEmpty else {
            throw TemplateOpsError.usage("strip requires --app <ModuleName>.")
        }

        // Phase 1: Preflight EVERYTHING before touching or deleting a single file
        try validateModuleName(app)
        try requireLegacyRename(root: root, app: app)
        if let desc = explicitDescription, !desc.isEmpty {
            try validateSingleLineText(desc, field: "Description")
        }

        let stripOwnedTargets = [
            "CLAUDE.md",
            "AGENTS.md",
            "README.md",
            "docs/GETTING_STARTED.md",
            "Package.swift",
            "opencode.json",
            ".claude/settings.json",
            "Scripts/add-permission.sh",
            "docs/MAINTAINING.md",
            "Resources/Info.plist",
            "Resources/Entitlements.plist",
            manifestRelativePath,
            plistToolRelativePath,
        ]
        for rel in stripOwnedTargets {
            try assertNoSymlink(root: root, relativePath: rel)
        }

        // Load manifest and verify hashes of ALL existing template-owned scaffolding files.
        let manifestAbs = (root as NSString).appendingPathComponent(manifestRelativePath)
        let manifest: TemplateManifest
        if isRealRegularFile(manifestAbs) {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: manifestAbs))
                manifest = try JSONDecoder().decode(TemplateManifest.self, from: data)
                guard manifest.schemaVersion == 1 else {
                    throw TemplateOpsError.preflight(
                        "Unsupported template-manifest.json schemaVersion \(manifest.schemaVersion)."
                    )
                }
            } catch let e as TemplateOpsError {
                throw e
            } catch {
                throw TemplateOpsError.preflight(
                    "Malformed \(manifestRelativePath): \(error.localizedDescription)"
                )
            }
        } else if force {
            manifest = TemplateManifest(
                schemaVersion: 1,
                scaffoldingFiles: Dictionary(uniqueKeysWithValues: canonicalScaffoldingFiles.map { ($0, "") }),
                pruneDirectories: canonicalPruneDirectories
            )
        } else {
            throw TemplateOpsError.preflight(
                "Missing \(manifestRelativePath); cannot verify template-owned scaffolding files safely (pass --force to override)."
            )
        }

        // Never allow plist_tool.swift to be deleted even if someone edited the manifest.
        var filesToRemove: [String] = []
        var modifiedFiles: [String] = []

        for rel in manifest.scaffoldingFiles.keys.sorted() {
            if rel == plistToolRelativePath { continue }
            try assertNoSymlink(root: root, relativePath: rel)
            let abs = (root as NSString).appendingPathComponent(rel)
            guard pathExistsNoFollow(abs) else { continue }
            guard isRealRegularFile(abs) else {
                throw TemplateOpsError.preflight("Scaffolding path '\(rel)' is not a regular file.")
            }
            if !force {
                let expectedHash = manifest.scaffoldingFiles[rel] ?? ""
                let actualHash = sha256Hex(of: try Data(contentsOf: URL(fileURLWithPath: abs)))
                if actualHash != expectedHash {
                    modifiedFiles.append(rel)
                }
            }
            filesToRemove.append(rel)
        }

        if !modifiedFiles.isEmpty {
            let list = modifiedFiles.map { "  - \($0)" }.joined(separator: "\n")
            throw TemplateOpsError.preflight(
                "Refusing to delete modified template-owned file(s):\n\(list)\nRevert or back up these files, or re-run with --force to remove them anyway."
            )
        }

        // Resolve display name from flag or Info.plist
        let infoPlistAbs = (root as NSString).appendingPathComponent("Resources/Info.plist")
        let resolvedDisplayName: String
        if let explicit = explicitDisplayName {
            try validateDisplayName(explicit)
            resolvedDisplayName = explicit
        } else if isRealRegularFile(infoPlistAbs),
                  (try? plistToolHasKey(root: root, plistPath: infoPlistAbs, key: "CFBundleDisplayName")) == true,
                  let fromPlist = try? runPlistTool(root: root, arguments: ["get", infoPlistAbs, "CFBundleDisplayName"]),
                  !fromPlist.isEmpty, fromPlist != "AppTemplate" {
            try validateDisplayName(fromPlist)
            resolvedDisplayName = fromPlist
        } else {
            resolvedDisplayName = app
        }

        // Resolve sandbox from flag or Entitlements.plist
        let entitlementsAbs = (root as NSString).appendingPathComponent("Resources/Entitlements.plist")
        let sandboxString: String
        if let explicitSandbox = explicitSandboxString {
            sandboxString = explicitSandbox
        } else if isRealRegularFile(entitlementsAbs),
                  (try? plistToolHasKey(root: root, plistPath: entitlementsAbs, key: "com.apple.security.app-sandbox")) == true,
                  let fromPlist = try? runPlistTool(root: root, arguments: ["get", entitlementsAbs, "com.apple.security.app-sandbox"]),
                  (fromPlist == "true" || fromPlist == "false") {
            sandboxString = fromPlist
        } else {
            sandboxString = "true"
        }

        if try plistToolHasKey(root: root, plistPath: infoPlistAbs, key: "AppleFactoryDistribution") {
            let stored = try runPlistTool(root: root, arguments: ["get", infoPlistAbs, "AppleFactoryDistribution"])
            let expected = try runPlistTool(root: root, arguments: ["get", infoPlistAbs, "AppleFactorySandbox"])
            guard distribution == nil || distribution == stored, sandboxString == expected else {
                throw TemplateOpsError.preflight("Strip options disagree with the finalized distribution or sandbox.")
            }
            distribution = stored
        }
        let (validatedDistribution, sandbox) = try validateDistributionAndSandbox(
            distribution: distribution ?? "direct",
            sandboxString: sandboxString
        )

        // Resolve description from flag or existing README.md line 3
        let readmeAbs = (root as NSString).appendingPathComponent("README.md")
        let resolvedDescription: String
        if let explicit = explicitDescription, !explicit.isEmpty {
            resolvedDescription = explicit
        } else if isRealRegularFile(readmeAbs),
                  let existingReadme = try? readUTF8File(readmeAbs, relPath: "README.md") {
            let lines = existingReadme.components(separatedBy: "\n")
            let candidate = lines.count >= 3 ? lines[2].trimmingCharacters(in: .whitespaces) : ""
            if candidate.isEmpty || candidate.contains("macOS app template") || candidate.hasPrefix("> **This is a template") || candidate.hasPrefix("[![") {
                resolvedDescription = "A native macOS app."
            } else {
                resolvedDescription = candidate
            }
        } else {
            resolvedDescription = "A native macOS app."
        }

        // Stage all rewritten/updated files before mutating anything!
        var stagedWrites: [(relPath: String, data: Data)] = []

        stagedWrites.append(("CLAUDE.md", Data(renderSlimClaude(displayName: resolvedDisplayName).utf8)))
        stagedWrites.append(("AGENTS.md", Data(renderSlimAgents(
            app: app,
            displayName: resolvedDisplayName,
            description: resolvedDescription,
            distribution: validatedDistribution,
            sandbox: sandbox
        ).utf8)))
        stagedWrites.append(("README.md", Data(renderSlimReadme(
            app: app,
            displayName: resolvedDisplayName,
            description: resolvedDescription,
            distribution: validatedDistribution,
            sandbox: sandbox
        ).utf8)))
        stagedWrites.append(("docs/GETTING_STARTED.md", Data(renderSlimGettingStarted(
            app: app,
            displayName: resolvedDisplayName
        ).utf8)))

        let packageAbs = (root as NSString).appendingPathComponent("Package.swift")
        if isRealRegularFile(packageAbs) {
            let orig = try readUTF8File(packageAbs, relPath: "Package.swift")
            let cleaned = cleanPackageHeader(orig)
            if cleaned != orig {
                stagedWrites.append(("Package.swift", Data(cleaned.utf8)))
            }
        }

        let opencodeAbs = (root as NSString).appendingPathComponent("opencode.json")
        if isRealRegularFile(opencodeAbs) {
            let scrubbed = try scrubOpencodeJSON(atPath: opencodeAbs)
            stagedWrites.append(("opencode.json", scrubbed))
        }

        let claudeSettingsAbs = (root as NSString).appendingPathComponent(".claude/settings.json")
        if isRealRegularFile(claudeSettingsAbs) {
            let scrubbed = try scrubClaudeSettingsJSON(atPath: claudeSettingsAbs)
            stagedWrites.append((".claude/settings.json", scrubbed))
        }

        let addPermAbs = (root as NSString).appendingPathComponent("Scripts/add-permission.sh")
        if isRealRegularFile(addPermAbs) {
            let orig = try readUTF8File(addPermAbs, relPath: "Scripts/add-permission.sh")
            let cleaned = orig.replacingOccurrences(of: "table from docs/FINALIZE.md, ", with: "")
            if cleaned != orig {
                stagedWrites.append(("Scripts/add-permission.sh", Data(cleaned.utf8)))
            }
        }

        let maintainingAbs = (root as NSString).appendingPathComponent("docs/MAINTAINING.md")
        if isRealRegularFile(maintainingAbs) {
            let orig = try readUTF8File(maintainingAbs, relPath: "docs/MAINTAINING.md")
            let cleaned = cleanMaintainingDoc(orig, displayName: resolvedDisplayName)
            if cleaned != orig {
                stagedWrites.append(("docs/MAINTAINING.md", Data(cleaned.utf8)))
            }
        }

        // Order deletions so self-owned script/helper/manifest are removed LAST.
        let removeLast: Set<String> = [
            "Scripts/strip-scaffolding.sh",
            "Scripts/lib/template_ops.swift",
            manifestRelativePath,
        ]
        var orderedDeletions = filesToRemove.filter { !removeLast.contains($0) }
        for tail in ["Scripts/lib/template_ops.swift", manifestRelativePath, "Scripts/strip-scaffolding.sh"] {
            if tail == manifestRelativePath {
                if isRealRegularFile(manifestAbs) {
                    orderedDeletions.append(tail)
                }
            } else if filesToRemove.contains(tail) {
                orderedDeletions.append(tail)
            }
        }

        // Phase 2: Commit with rollback on error
        let tx = try FileTransaction(root: root)
        do {
            for (rel, data) in stagedWrites {
                try tx.writeFile(relPath: rel, data: data)
            }
            for rel in orderedDeletions {
                try tx.deleteFile(relPath: rel)
            }

            // Prune empty scaffolding parent directories ONLY via rmdir (never rm -rf).
            for dirRel in manifest.pruneDirectories {
                try assertSafeRelativePath(dirRel)
                let dirAbs = (root as NSString).appendingPathComponent(dirRel)
                if isRealDirectory(dirAbs) {
                    _ = rmdir(dirAbs)
                }
            }

            tx.commit()
        } catch {
            tx.rollback()
            throw error
        }
    }

    private static func cleanPackageHeader(_ content: String) -> String {
        let lines = content.components(separatedBy: "\n")
        var out: [String] = []
        for line in lines {
            if line.hasPrefix("// This is a TEMPLATE: clone, then run") { continue }
            if line == "// every target, module, and bundle identifier in one step." { continue }
            if line == "//" { continue }
            out.append(line.replacingOccurrences(of: " app template.", with: " app."))
        }
        return out.joined(separator: "\n")
    }

    private static func cleanMaintainingDoc(_ content: String, displayName: String) -> String {
        var lines = content.components(separatedBy: "\n")
        for idx in lines.indices {
            if lines[idx] == "# Maintaining the template" {
                lines[idx] = "# Maintaining \(displayName)"
            } else if lines[idx].hasPrefix("How to keep ") && lines[idx].contains(" current") {
                if let range = lines[idx].range(of: " current") {
                    lines[idx] = "How to keep \(displayName)" + String(lines[idx][range.lowerBound...])
                }
            }
            lines[idx] = lines[idx].replacingOccurrences(
                of: "the template still reflects",
                with: "the project still reflects"
            )
        }
        return lines.joined(separator: "\n")
    }

    private static let removedScriptTokens = [
        "test-rename.sh",
        "rename.sh",
        "finalize.sh",
        "setup.sh",
        "strip-scaffolding.sh",
    ]

    private static func containsRemovedScriptToken(_ text: String) -> Bool {
        removedScriptTokens.contains { text.contains($0) }
    }

    private static func scrubOpencodeJSON(atPath path: String) throws -> Data {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw TemplateOpsError.preflight("Malformed JSON in opencode.json: \(error.localizedDescription)")
        }
        guard var rootObj = raw as? [String: Any] else {
            throw TemplateOpsError.preflight("opencode.json root must be a JSON object.")
        }
        if var permission = rootObj["permission"] as? [String: Any],
           var bash = permission["bash"] as? [String: Any] {
            for key in Array(bash.keys) where containsRemovedScriptToken(key) {
                bash.removeValue(forKey: key)
            }
            permission["bash"] = bash
            rootObj["permission"] = permission
        }
        var out = try JSONSerialization.data(
            withJSONObject: rootObj,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        out.append(Data("\n".utf8))
        _ = try JSONSerialization.jsonObject(with: out, options: [])
        return out
    }

    private static func scrubClaudeSettingsJSON(atPath path: String) throws -> Data {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw TemplateOpsError.preflight("Malformed JSON in .claude/settings.json: \(error.localizedDescription)")
        }
        guard var rootObj = raw as? [String: Any] else {
            throw TemplateOpsError.preflight(".claude/settings.json root must be a JSON object.")
        }
        if var permissions = rootObj["permissions"] as? [String: Any] {
            for listKey in ["allow", "deny", "ask"] {
                if let entries = permissions[listKey] as? [String] {
                    permissions[listKey] = entries.filter { !containsRemovedScriptToken($0) }
                }
            }
            rootObj["permissions"] = permissions
        }
        var out = try JSONSerialization.data(
            withJSONObject: rootObj,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        out.append(Data("\n".utf8))
        _ = try JSONSerialization.jsonObject(with: out, options: [])
        return out
    }

    private static func renderSlimClaude(displayName: String) -> String {
        """
        # CLAUDE.md

        Guidance for Claude Code working on **\(displayName)**.

        - Build/test commands, Swift 6 conventions, and the layout cheat sheet: [AGENTS.md](AGENTS.md).
        - How to add features (recipes + anti-patterns): [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
        - Product/design decisions (privacy-first, least privilege, safe-by-default): [docs/PRINCIPLES.md](docs/PRINCIPLES.md).

        Run `Scripts/verify.sh` (build + release build + tests) before finishing a task.
        """ + "\n"
    }

    private static func renderSlimAgents(
        app: String,
        displayName: String,
        description: String,
        distribution: String,
        sandbox: Bool
    ) -> String {
        let distText = distributionSummaryMarkdown(distribution: distribution, sandbox: sandbox)
        return """
        # AGENTS.md — guidance for AI coding agents (opencode, etc.)

        ## Project

        \(displayName) — \(description)

        Native macOS app (Apple Silicon, macOS 14+). Swift 6 strict concurrency.
        SwiftUI-first. Swift Package Manager layout.

        ## Commands

        - Build (debug): `swift build`
        - Build (release): `swift build -c release`
        - Run the GUI: `swift run \(app)`
        - Run all tests: `swift test`
        - Run a single suite: `swift test --filter \(app)CoreTests`
        - Open in Xcode: `xed .`
        - Verify (build + release build + test, quiet): `Scripts/verify.sh` (`--quick` skips the release build)
        - Maintenance audit (deprecations, stale CI/actions, toolchain drift): `Scripts/check-updates.sh` (see [`docs/MAINTAINING.md`](docs/MAINTAINING.md))
        - Add a permission (Info.plist + entitlement, from a baked-in table): `Scripts/add-permission.sh <permission> "<reason>"` (`--list` shows slugs)
        - Format Swift (optional, not a gate): `Scripts/format.sh` (`--lint` to check only)
        - Ad-hoc release build: `bash Scripts/release.sh`

        The only hard gate is the Swift 6 compiler in strict concurrency mode (`swift build`) — there is no
        lint gate. Formatting via `Scripts/format.sh` (toolchain `swift format`, config `.swift-format`) is
        available but optional and not enforced by CI. Always ensure `swift build` and `swift test` pass
        before finishing a task.

        ## Conventions

        - **Swift 6 strict concurrency**: prefer `actor` for mutable state; make model types `Sendable`
          structs/enums. No global mutable state. The app target defaults to `@MainActor` isolation
          (Xcode 26 / Swift 6.2); `\(app)Core` stays nonisolated.
        - **UI uses the `@Observable` macro** (macOS 14+) — not `ObservableObject`/`@Published`.
        - **No comments in source unless they explain non-obvious *why*.** No emoji in source.
        - **Keep the core UI-agnostic**: `\(app)Core` must not import `SwiftUI`/`AppKit`. UI lives only
          in the `\(app)` executable target.
        - Match the density and idiom of the surrounding code.
        - **Adding a feature?** See [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) for where things go, worked
          recipes (model / service / screen / dependency / permission / test), the definition of done, and
          the anti-patterns to avoid.
        - **Product/design decisions** (privacy, permissions, networking, persistence, destructive actions)
          follow the compass in [`docs/PRINCIPLES.md`](docs/PRINCIPLES.md): privacy-first, offline-by-default,
          least privilege, safe-by-default. Cross a default only deliberately, minimally, and with disclosed consent.

        ## Layout cheat sheet

        - `Sources/\(app)` — `@main` SwiftUI app + views + `@Observable` view model + app delegate.
        - `Sources/\(app)Core` — UI-agnostic models + actor-isolated services (no `SwiftUI`/`AppKit`).
        - `Tests/\(app)CoreTests` — Swift Testing suites for the core library.
        - `Tests/\(app)Tests` — Swift Testing suites for the app target (e.g. the `@MainActor` view model).
        - `Resources/` — `Info.plist`, `Entitlements.plist`, app icon for the hand-assembled `.app`.
        - `Scripts/` — `add-permission.sh` (Info.plist + entitlement from a table), `lib/plist_tool.swift`
          (typed plist validator/writer), `verify.sh` (quiet build+test gate), `format.sh` (optional Swift
          formatting), `check-updates.sh` (maintenance audit), `social-preview.swift` (1280x640 banner
          generator), and `release.sh` (distributable build).
        - `docs/` — architecture, development (recipes), releasing, getting started, maintaining, principles (design compass).

        ## Distribution

        \(distText)

        ## When extending

        - Add SPM dependencies in `Package.swift` and list their licenses in `NOTICE`.
        - Add new library targets beside `\(app)Core` and keep them UI-agnostic.
        - Add usage-description keys to `Resources/Info.plist` for any permissioned API (camera, mic,
          location, etc.) and the matching entitlements in `Resources/Entitlements.plist`.
        """ + "\n"
    }

    private static func renderSlimReadme(
        app: String,
        displayName: String,
        description: String,
        distribution: String,
        sandbox: Bool
    ) -> String {
        let postureNote: String
        if distribution == "appstore" {
            postureNote = "Configured for **Mac App Store preparation** with App Sandbox enabled — see [`docs/RELEASING.md`](docs/RELEASING.md)."
        } else if sandbox {
            postureNote = "Configured for **direct distribution** with App Sandbox and hardened runtime. To produce a signed, notarized `.app`/`.dmg`, run [`Scripts/release.sh`](Scripts/release.sh) — see [`docs/RELEASING.md`](docs/RELEASING.md)."
        } else {
            postureNote = "Configured for **direct distribution (non-sandboxed)** with hardened runtime. To produce a signed, notarized `.app`/`.dmg`, run [`Scripts/release.sh`](Scripts/release.sh) — see [`docs/RELEASING.md`](docs/RELEASING.md)."
        }

        return """
        # \(displayName)

        \(description)

        [![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)
        [![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#building-from-source)
        [![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-orange?logo=apple)](#building-from-source)
        [![Swift 6](https://img.shields.io/badge/Swift-6-orange?logo=swift)](Package.swift)

        ---

        ## Screenshot

        _Drop a screenshot or GIF of your app here:_

        <!-- ![\(displayName)](docs/screenshot.png) -->

        ---

        ## Building from source

        Requires an Apple Silicon Mac, macOS 14+, and Xcode 26+ (Swift 6.2 toolchain).

        ```bash
        swift build            # debug
        swift build -c release # release
        swift test             # unit tests
        swift run \(app)         # launch the GUI (CLI-built; not a .app bundle)
        xed .                  # open in Xcode
        ```

        \(postureNote)

        See [`docs/GETTING_STARTED.md`](docs/GETTING_STARTED.md) for a fuller walkthrough and
        [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) for feature recipes.

        ## License

        [Apache License 2.0](LICENSE).
        """ + "\n"
    }

    private static func renderSlimGettingStarted(app: String, displayName: String) -> String {
        """
        # Getting started

        A fast walkthrough for building and running **\(displayName)**.

        ## Requirements

        - **Apple Silicon** Mac (arm64).
        - **macOS 14 Sonoma+**.
        - **Xcode 26+** (Swift 6.2 toolchain).

        ## 1. Build & run

        ```bash
        swift build          # build all targets (debug)
        swift test           # run the unit tests
        swift run \(app)       # launch the GUI
        ```

        Open in Xcode:

        ```bash
        xed .
        ```

        > **Note:** `swift run` launches the SwiftUI app as a bare executable (not a `.app` bundle). The
        > `AppDelegate` sets a regular activation policy so the window comes to the front. To produce a
        > real, signed, distributable `.app`, use the release script below.

        ## 2. Write your app

        - Replace the sample `Greeting` model and `GreetingService` actor in
          `Sources/\(app)Core/` with your real domain types.
        - Replace `ContentView` and `AppViewModel` in `Sources/\(app)/` with your UI.
        - Add `NS*UsageDescription` keys to `Resources/Info.plist` for any permissioned API (camera, mic,
          location, ...) and the matching entitlements in `Resources/Entitlements.plist`.
        - Add SPM dependencies in `Package.swift` and list their licenses in `NOTICE`.
        - Add more library targets beside `\(app)Core` for larger subsystems; keep them UI-agnostic.

        See [`ARCHITECTURE.md`](ARCHITECTURE.md) for the layering rules and [`AGENTS.md`](../AGENTS.md) for
        the conventions (Swift 6 strict concurrency, `@Observable`, no comments in source).

        ## 3. Release

        ```bash
        # ad-hoc (local testing only — Gatekeeper blocks it elsewhere):
        bash Scripts/release.sh

        # signed + notarized + stapled (distributable):
        SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \\
        NOTARY_KEYCHAIN_PROFILE="myapp-notary" \\
        bash Scripts/release.sh
        ```

        Artifacts land in `dist/` (`\(app)-<version>.dmg` + `.zip` + checksums). For CI release setup and
        the full signing/notarization guide, see [`RELEASING.md`](RELEASING.md).
        """ + "\n"
    }

    private static func readUTF8File(_ path: String, relPath: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let str = String(data: data, encoding: .utf8) else {
            throw TemplateOpsError.preflight("File '\(relPath)' is not valid UTF-8.")
        }
        return str
    }

    private static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}

TemplateOps.main()
