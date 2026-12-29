import Darwin
import Foundation

public struct TemplateManifestFile: Codable, Sendable {
    public let schemaVersion: Int
    public let generationFiles: [String]
    public let retainedFiles: [String]
    public let generationHashes: [String: String]
    public let scaffoldingFiles: [String: String]
    public let pruneDirectories: [String]

    static let path = "Scripts/lib/template-manifest.json"

    static func load(root: String) throws -> Self {
        try requireFile(path, root: root)
        let url = URL(fileURLWithPath: root).appendingPathComponent(path)
        let manifest = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard manifest.schemaVersion == 1,
              Set(manifest.generationFiles).isDisjoint(with: manifest.scaffoldingFiles.keys),
              Set(manifest.retainedFiles).isSubset(of: manifest.scaffoldingFiles.keys) else {
            throw FactoryFailure(code: "template.invalid_inventory", message: "Invalid template inventory in \(path).")
        }
        return manifest
    }

    static func requireFile(_ relativePath: String, root: String) throws {
        try FileSystemSafe.assertNoSymlink(root: root, relativePath: relativePath)
        let path = (root as NSString).appendingPathComponent(relativePath)
        guard FileSystemSafe.isRealRegularFile(path) else {
            throw FactoryFailure(
                code: "template.missing_input",
                message: "Expected a regular template file at '\(relativePath)'."
            )
        }
    }

    // A source directory selects declared assets. It never authorizes copying other files beside them.
    static func assetPaths(root: String, directory: String, metadata: String) throws -> [String] {
        let prefix = directory + "/"
        let inventory = try load(root: root)
        let files = inventory.scaffoldingFiles.keys.filter { $0.hasPrefix(prefix) }.sorted()
        guard files.contains(prefix + metadata) else {
            throw FactoryFailure(code: "template.unknown_asset", message: "Missing inventory entry for \(prefix + metadata).")
        }
        for file in files {
            try requireFile(file, root: root)
        }
        return files.map { String($0.dropFirst(prefix.count)) }
    }
}

public enum Generator {
    private static let pruneDirectoriesOrder: [String] = [
        ".cursor/rules",
        ".cursor",
        ".grok/skills/finalize-template",
        ".grok/skills",
        ".grok",
        ".opencode/skills/finalize-template",
        ".opencode/skills",
        ".opencode",
        "Scripts/tests/fixtures/configs",
        "Scripts/tests/fixtures",
        "Scripts/tests",
    ]

    private static let operationalTextFiles: [String] = [
        "Package.swift",
        "Scripts/release.sh",
        "Scripts/verify.sh",
        "CONTRIBUTING.md",
        ".github/workflows/build.yml",
        ".github/workflows/release.yml",
        ".github/dependabot.yml",
        ".github/ISSUE_TEMPLATE/bug_report.md",
        ".github/ISSUE_TEMPLATE/feature_request.md",
        ".github/PULL_REQUEST_TEMPLATE.md",
        "docs/DEVELOPMENT.md",
        "docs/PRINCIPLES.md",
    ]

    private static let removedScriptTokens: [String] = [
        "test-rename.sh",
        "rename.sh",
        "finalize.sh",
        "setup.sh",
        "strip-scaffolding.sh",
        "Scripts/factory",
    ]

    // MARK: - Init (new destination)

    public static func planInit(
        config: AppConfig,
        templateRoot: String,
        destinationURL: URL,
        dryRun: Bool
    ) throws -> GenerationPlan {
        try prepareGeneration(config: config, templateRoot: templateRoot, dryRun: dryRun).plan
    }

    private struct GenerationInputs {
        let plan: GenerationPlan
        let commonFiles: [String]
        let preset: PresetManifest
        let rendered: [RenderedPresetFile]
    }

    private static func prepareGeneration(
        config: AppConfig,
        templateRoot: String,
        dryRun: Bool,
        existingFiles: Set<String>? = nil
    ) throws -> GenerationInputs {
        if let message = ConfigValidator.moduleNameValidationError(config.moduleName) {
            throw FactoryFailure(code: "config.invalid_module_name", field: "moduleName", message: message)
        }
        let inventory = try TemplateManifestFile.load(root: templateRoot)
        let preset = try PresetLoader.loadPreset(kind: config.preset, templateRoot: templateRoot)
        try validatePresetIntegrations(config: config, manifest: preset)
        let integrations = try loadIntegrations(config: config, templateRoot: templateRoot)

        var commonFiles: [String] = []
        var filesToRemove: Set<String> = [
            ".github/workflows/rebrand-smoke.yml",
            ".github/workflows/matrix.yml",
            "Scripts/factory",
        ]
        var inputs = inventory.generationFiles
        let retained = inventory.retainedFiles + [TemplateManifestFile.path]
        if config.keepScaffolding {
            inputs += retained
        } else {
            filesToRemove.formUnion(retained)
        }
        for rel in inputs {
            if isTemplateSourcePath(rel) || isExcludedIntegrationFile(rel, config: config) { continue }
            if (config.distribution == .appstore && rel == ".github/workflows/release.yml")
                || (config.repository == nil && rel == ".github/CODEOWNERS") {
                filesToRemove.insert(rel)
                continue
            }
            try TemplateManifestFile.requireFile(rel, root: templateRoot)
            commonFiles.append(rel)
        }

        var rendered = try PresetLoader.renderPresetFiles(manifest: preset, config: config)
        for integration in integrations {
            rendered += try IntegrationLoader.renderIntegrationFiles(manifest: integration, config: config)
        }
        var filesToUpdate = Set(rendered.map(\.relativePath))
        var filesToCreate = Set(commonFiles).union(filesToUpdate)

        let renderedDocPaths = [
            "README.md",
            "AGENTS.md",
            "CLAUDE.md",
            "PRIVACY.md",
            "SECURITY.md",
            "NOTICE",
            "LICENSE",
            "docs/GETTING_STARTED.md",
            "docs/RELEASING.md",
            "docs/ARCHITECTURE.md",
            "docs/MAINTAINING.md",
            "Resources/Info.plist",
            "Resources/Entitlements.plist",
            ".github/ISSUE_TEMPLATE/config.yml",
        ]
        for doc in renderedDocPaths {
            filesToCreate.insert(doc)
            filesToUpdate.insert(doc)
        }
        if config.repository != nil {
            filesToUpdate.insert(".github/CODEOWNERS")
        }
        if !config.keepScaffolding {
            filesToUpdate.insert("opencode.json")
            filesToUpdate.insert(".claude/settings.json")
        }

        if let existingFiles {
            filesToRemove = existingFiles.subtracting(filesToCreate)
            filesToUpdate = existingFiles.intersection(filesToCreate)
            filesToCreate.subtract(existingFiles)
        }

        let capabilityChanges = config.capabilities.sorted(by: { $0.id < $1.id }).map { cap in
            CapabilityChange(id: cap.id, reasonPresent: cap.reason != nil, action: "add")
        }

        let plan = GenerationPlan(
            dryRun: dryRun,
            displayName: config.displayName,
            moduleName: config.moduleName,
            bundleID: config.bundleID,
            category: config.category,
            copyrightHolder: config.copyrightHolder,
            distribution: config.distribution.rawValue,
            sandbox: config.sandbox,
            preset: config.preset.rawValue,
            keepScaffolding: config.keepScaffolding,
            repository: config.repository?.fullName,
            capabilities: capabilityChanges,
            integrations: config.integrations.sorted(),
            filesToCreate: filesToCreate.sorted(),
            filesToUpdate: filesToUpdate.sorted(),
            filesToRemove: filesToRemove.sorted()
        )
        return GenerationInputs(plan: plan, commonFiles: commonFiles, preset: preset, rendered: rendered)
    }

    public static func executeInit(
        config: AppConfig,
        templateRoot: String,
        rawDestination: String,
        dryRun: Bool
    ) throws -> GenerationPlan {
        let destURL = try FileSystemSafe.validateDestinationPath(rawDestination, templateRoot: templateRoot)
        let inputs = try prepareGeneration(config: config, templateRoot: templateRoot, dryRun: dryRun)
        if dryRun { return inputs.plan }

        let parentURL = destURL.deletingLastPathComponent()
        let parentExistedBefore = FileManager.default.fileExists(atPath: parentURL.path)
        if !parentExistedBefore {
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        }

        let stagingName = ".\(destURL.lastPathComponent).staging.\(UUID().uuidString)"
        let stagingURL = parentURL.appendingPathComponent(stagingName, isDirectory: true)
        try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: true)

        var committed = false
        defer {
            if !committed {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }

        try render(inputs, config: config, templateRoot: templateRoot, stagingURL: stagingURL)

        if renamex_np(stagingURL.path, destURL.path, UInt32(RENAME_EXCL)) != 0 {
            let errStr = String(cString: strerror(errno))
            throw FactoryFailure(
                code: "init.atomic_commit_failed",
                message: "Failed to atomically move staged project to '\(destURL.path)': \(errStr)"
            )
        }
        committed = true
        return inputs.plan
    }

    private static func render(
        _ inputs: GenerationInputs,
        config: AppConfig,
        templateRoot: String,
        stagingURL: URL
    ) throws {
        for rel in inputs.commonFiles {
            let srcPath = (templateRoot as NSString).appendingPathComponent(rel)
            let dstPath = stagingURL.appendingPathComponent(rel).path
            let data = try Data(contentsOf: URL(fileURLWithPath: srcPath))
            let mode = FileSystemSafe.filePermissions(srcPath) ?? 0o644
            try FileSystemSafe.atomicWriteData(data, toPath: dstPath, mode: mode)
        }

        for item in inputs.rendered {
            let dstPath = stagingURL.appendingPathComponent(item.relativePath).path
            try FileSystemSafe.atomicWriteData(item.data, toPath: dstPath, mode: item.mode)
        }

        try transformOperationalFiles(in: stagingURL.path, config: config, presetHasPackage: inputs.preset.packageManifest != nil)
        try updatePlists(in: stagingURL.path, config: config, presetOverrides: inputs.preset.infoPlistOverrides)

        try applyCapabilities(in: stagingURL.path, templateRoot: templateRoot, config: config)
        try updateRepoOwnershipFiles(in: stagingURL.path, config: config)
        try writeRenderedDocs(in: stagingURL.path, config: config)
        if !config.keepScaffolding {
            try scrubAgentConfigs(in: stagingURL.path)
            try cleanAddPermissionComment(in: stagingURL.path)
            pruneEmptyScaffoldingDirs(in: stagingURL.path)
        }

        if ProcessInfo.processInfo.environment["APPLEFACTORY_FAIL_AFTER_STAGE"] == "1" {
            throw FactoryFailure(
                code: "init.fault_injected",
                message: "Simulated failure after staging (APPLEFACTORY_FAIL_AFTER_STAGE=1); staging cleaned up and destination untouched."
            )
        }
    }

    // MARK: - In-place setup

    @discardableResult
    public static func applyInPlace(
        config: AppConfig,
        root: String,
        dryRun: Bool = false,
        checkCancellation: (DispatchTime) throws -> Void = { _ in }
    ) throws -> GenerationPlan {
        let transaction = try InPlaceTransaction(root: root, config: config)
        let inputs = try prepareGeneration(
            config: config, templateRoot: root, dryRun: dryRun, existingFiles: transaction.ownedFiles
        )
        if !dryRun {
            try transaction.run(plan: inputs.plan, checkCancellation: checkCancellation) { stagingURL in
                try render(inputs, config: config, templateRoot: root, stagingURL: stagingURL)
            }
        }
        return inputs.plan
    }

    // MARK: - Helpers

    private static func validatePresetIntegrations(
        config: AppConfig,
        manifest: PresetManifest
    ) throws {
        let supported = Set(manifest.supportedIntegrations)
        for (idx, integration) in config.integrations.enumerated() where !supported.contains(integration) {
            throw FactoryFailure(
                code: "config.unsupported_integration",
                field: "integrations[\(idx)]",
                message: "Preset '\(manifest.id)' does not support integration '\(integration)'."
            )
        }
    }

    private static func loadIntegrations(
        config: AppConfig,
        templateRoot: String
    ) throws -> [IntegrationManifest] {
        var manifests: [IntegrationManifest] = []
        for (idx, id) in config.integrations.sorted().enumerated() {
            let manifest = try IntegrationLoader.loadIntegration(id: id, templateRoot: templateRoot)
            if !manifest.supportedPresets.contains(config.preset.rawValue) {
                throw FactoryFailure(
                    code: "config.unsupported_integration",
                    field: "integrations[\(idx)]",
                    message: "Integration '\(id)' does not support preset '\(config.preset.rawValue)'."
                )
            }
            manifests.append(manifest)
        }
        return manifests
    }

    private static func isTemplateSourcePath(_ rel: String) -> Bool {
        rel.hasPrefix("Sources/AppTemplate/") ||
        rel.hasPrefix("Sources/AppTemplateCore/") ||
        rel.hasPrefix("Tests/AppTemplateCoreTests/") ||
        rel.hasPrefix("Tests/AppTemplateTests/")
    }

    private static func isExcludedIntegrationFile(_ rel: String, config: AppConfig) -> Bool {
        if !config.integrations.contains("appIntents") {
            if rel == "docs/SHORTCUTS.md" || rel == "Scripts/lib/verify-appintents-metadata.sh" {
                return true
            }
        }
        if !config.integrations.contains("onDeviceSummarization") {
            if rel == "docs/ON_DEVICE_AI.md" {
                return true
            }
        }
        return false
    }

    private static func transformOperationalFiles(
        in root: String,
        config: AppConfig,
        presetHasPackage: Bool
    ) throws {
        for rel in operationalTextFiles {
            if presetHasPackage && rel == "Package.swift" { continue }
            let abs = (root as NSString).appendingPathComponent(rel)
            guard FileSystemSafe.isRealRegularFile(abs) else { continue }
            let orig = try FileSystemSafe.readUTF8(abs, displayPath: rel)
            var updated: String
            if rel == "Package.swift" {
                updated = orig
                    .replacingOccurrences(of: "com.example.AppTemplate", with: config.bundleID)
                    .replacingOccurrences(of: "com.example", with: config.bundlePrefix)
                    .replacingOccurrences(of: "AppTemplate", with: config.moduleName)
                updated = cleanPackageHeader(updated)
            } else {
                updated = DocRenderer.replaceRepoReferences(orig, config: config)
            }
            if updated != orig {
                try FileSystemSafe.atomicWriteData(Data(updated.utf8), toPath: abs)
            }
        }
    }

    private static func updatePlists(
        in root: String,
        config: AppConfig,
        presetOverrides: [String: InfoPlistOverrideValue]
    ) throws {
        let infoPlist = (root as NSString).appendingPathComponent("Resources/Info.plist")
        let entPlist = (root as NSString).appendingPathComponent("Resources/Entitlements.plist")

        // Batch Info.plist so adding fields doesn't start a new Swift interpreter for each one.
        var fields: [String: Any] = [
            "CFBundleName": config.displayName,
            "CFBundleDisplayName": config.displayName,
            "CFBundleExecutable": config.moduleName,
            "CFBundleIdentifier": config.bundleID,
            "LSApplicationCategoryType": config.category,
            "NSHumanReadableCopyright": DocRenderer.infoPlistCopyright(holder: config.copyrightHolder),
            "AppleFactoryDistribution": config.distribution.rawValue,
            "AppleFactorySandbox": config.sandbox,
        ]
        if config.integrations.contains("appIntents") {
            fields["AppleFactoryAppIntents"] = true
        }
        for (key, value) in presetOverrides {
            guard fields[key] == nil else {
                throw FactoryFailure(code: "preset.reserved_key", message: "Preset cannot override the configured \(key).")
            }
            switch value {
            case .string(let string): fields[key] = string
            case .bool(let flag): fields[key] = flag
            }
        }
        let json = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        try SubprocessRunner.runPlistTool(root: root, arguments: ["set-values", infoPlist, String(decoding: json, as: UTF8.self)])
        try SubprocessRunner.runPlistTool(
            root: root,
            arguments: ["set-bool", entPlist, "com.apple.security.app-sandbox", config.sandbox ? "true" : "false", "--no-comments"]
        )
    }

    private static func applyCapabilities(
        in root: String,
        templateRoot: String,
        config: AppConfig
    ) throws {
        guard !config.capabilities.isEmpty else { return }
        guard let privacyTool = SubprocessRunner.privacyToolPath(projectRoot: root, templateRoot: templateRoot) else {
            throw FactoryFailure(
                code: "capability.privacy_tool_missing",
                field: "capabilities",
                message: "Capabilities were requested, but Scripts/lib/privacy_tool.swift is not installed."
            )
        }

        for cap in config.capabilities.sorted(by: { $0.id < $1.id }) {
            var args = [
                "swift", privacyTool, "add",
                "--root", root,
                "--id", cap.id,
                "--distribution", config.distribution.rawValue,
                "--sandbox", config.sandbox ? "true" : "false",
                "--format", "json",
            ]
            if let reason = cap.reason {
                args.append(contentsOf: ["--reason", reason])
            }
            let res = try SubprocessRunner.run(executable: "/usr/bin/env", arguments: args)
            if res.exitCode != 0 {
                let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw FactoryFailure(
                    code: "capability.apply_failed",
                    field: "capabilities",
                    message: detail.isEmpty ? "Failed to apply capability '\(cap.id)' via privacy_tool.swift." : detail
                )
            }
        }
    }

    private static func updateRepoOwnershipFiles(in root: String, config: AppConfig) throws {
        let codeownersAbs = (root as NSString).appendingPathComponent(".github/CODEOWNERS")
        if let repo = config.repository {
            if FileSystemSafe.isRealRegularFile(codeownersAbs) {
                let orig = try FileSystemSafe.readUTF8(codeownersAbs, displayPath: ".github/CODEOWNERS")
                let updated = orig.replacingOccurrences(of: "@ethancooke", with: "@\(repo.owner)")
                try FileSystemSafe.atomicWriteData(Data(updated.utf8), toPath: codeownersAbs)
            }
        } else if FileSystemSafe.isRealRegularFile(codeownersAbs) {
            try FileManager.default.removeItem(atPath: codeownersAbs)
        }

        let issueCfgAbs = (root as NSString).appendingPathComponent(".github/ISSUE_TEMPLATE/config.yml")
        if FileSystemSafe.isRealRegularFile(issueCfgAbs) {
            let updated: String
            if let repo = config.repository {
                let orig = try FileSystemSafe.readUTF8(issueCfgAbs, displayPath: ".github/ISSUE_TEMPLATE/config.yml")
                updated = orig
                    .replacingOccurrences(of: "ethancooke/AppleFactory", with: repo.fullName)
                    .replacingOccurrences(of: "AppleFactory", with: config.displayName)
            } else {
                updated = "blank_issues_enabled: true\n"
            }
            try FileSystemSafe.atomicWriteData(Data(updated.utf8), toPath: issueCfgAbs)
        }
    }

    private static func writeRenderedDocs(in root: String, config: AppConfig) throws {
        let context = RenderedDocContext(
            hasDevAppScript: FileSystemSafe.isRealRegularFile((root as NSString).appendingPathComponent("Scripts/dev-app.sh")),
            hasPrivacyTool: FileSystemSafe.isRealRegularFile((root as NSString).appendingPathComponent("Scripts/lib/privacy_tool.swift")),
            hasAssembleBundle: FileSystemSafe.isRealRegularFile((root as NSString).appendingPathComponent("Scripts/lib/assemble-bundle.sh"))
        )

        let docsToWrite: [(String, String)] = [
            ("README.md", DocRenderer.renderReadme(config: config, context: context)),
            ("CLAUDE.md", DocRenderer.renderClaude(config: config)),
            ("AGENTS.md", DocRenderer.renderAgents(config: config, context: context)),
            ("PRIVACY.md", DocRenderer.renderPrivacy(config: config)),
            ("SECURITY.md", DocRenderer.renderSecurity(config: config)),
            ("NOTICE", DocRenderer.renderNotice(config: config)),
            ("docs/GETTING_STARTED.md", DocRenderer.renderGettingStarted(config: config, context: context)),
            ("docs/RELEASING.md", DocRenderer.renderReleasing(config: config)),
            ("docs/ARCHITECTURE.md", DocRenderer.renderArchitecture(config: config)),
        ]

        for (rel, content) in docsToWrite {
            let abs = (root as NSString).appendingPathComponent(rel)
            try FileSystemSafe.atomicWriteData(Data(content.utf8), toPath: abs)
        }

        let licenseAbs = (root as NSString).appendingPathComponent("LICENSE")
        if FileSystemSafe.isRealRegularFile(licenseAbs) {
            let orig = try FileSystemSafe.readUTF8(licenseAbs, displayPath: "LICENSE")
            let updated = DocRenderer.renderLicense(from: orig, config: config)
            try FileSystemSafe.atomicWriteData(Data(updated.utf8), toPath: licenseAbs)
        }

        let maintainingAbs = (root as NSString).appendingPathComponent("docs/MAINTAINING.md")
        if FileSystemSafe.isRealRegularFile(maintainingAbs) {
            let orig = try FileSystemSafe.readUTF8(maintainingAbs, displayPath: "docs/MAINTAINING.md")
            let updated = DocRenderer.cleanMaintainingDoc(orig, config: config)
            try FileSystemSafe.atomicWriteData(Data(updated.utf8), toPath: maintainingAbs)
        }
    }

    private static func cleanPackageHeaderIfPresent(in root: String) throws {
        let pkgAbs = (root as NSString).appendingPathComponent("Package.swift")
        guard FileSystemSafe.isRealRegularFile(pkgAbs) else { return }
        let orig = try FileSystemSafe.readUTF8(pkgAbs, displayPath: "Package.swift")
        let cleaned = cleanPackageHeader(orig)
        if cleaned != orig {
            try FileSystemSafe.atomicWriteData(Data(cleaned.utf8), toPath: pkgAbs)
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

    private static func containsRemovedScriptToken(_ text: String) -> Bool {
        removedScriptTokens.contains { text.contains($0) }
    }

    private static func scrubAgentConfigs(in root: String) throws {
        let opencodeAbs = (root as NSString).appendingPathComponent("opencode.json")
        if FileSystemSafe.isRealRegularFile(opencodeAbs) {
            let data = try Data(contentsOf: URL(fileURLWithPath: opencodeAbs))
            if var rootObj = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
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
                try FileSystemSafe.atomicWriteData(out, toPath: opencodeAbs)
            }
        }

        let claudeAbs = (root as NSString).appendingPathComponent(".claude/settings.json")
        if FileSystemSafe.isRealRegularFile(claudeAbs) {
            let data = try Data(contentsOf: URL(fileURLWithPath: claudeAbs))
            if var rootObj = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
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
                try FileSystemSafe.atomicWriteData(out, toPath: claudeAbs)
            }
        }
    }

    private static func cleanAddPermissionComment(in root: String) throws {
        let abs = (root as NSString).appendingPathComponent("Scripts/add-permission.sh")
        guard FileSystemSafe.isRealRegularFile(abs) else { return }
        let orig = try FileSystemSafe.readUTF8(abs, displayPath: "Scripts/add-permission.sh")
        let cleaned = orig.replacingOccurrences(of: "table from docs/FINALIZE.md, ", with: "")
        if cleaned != orig {
            try FileSystemSafe.atomicWriteData(Data(cleaned.utf8), toPath: abs)
        }
    }

    private static func pruneEmptyScaffoldingDirs(in root: String) {
        for dirRel in pruneDirectoriesOrder {
            let abs = (root as NSString).appendingPathComponent(dirRel)
            if FileSystemSafe.isRealDirectory(abs) {
                _ = rmdir(abs)
            }
        }
    }
}
