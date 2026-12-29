import CoreFoundation
import Foundation

public struct IntegrationFileReplacement: Sendable, Equatable {
    public let source: String
    public let destination: String

    public init(source: String, destination: String) {
        self.source = source
        self.destination = destination
    }
}

public struct IntegrationManifest: Sendable, Equatable {
    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let summary: String
    public let supportedPresets: [String]
    public let sourceDirectories: [String]
    let assets: [String]
    public let replaceFiles: [IntegrationFileReplacement]
    public let integrationDirectory: String

    public init(
        schemaVersion: Int,
        id: String,
        displayName: String,
        summary: String,
        supportedPresets: [String],
        sourceDirectories: [String],
        assets: [String],
        replaceFiles: [IntegrationFileReplacement],
        integrationDirectory: String
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.summary = summary
        self.supportedPresets = supportedPresets
        self.sourceDirectories = sourceDirectories
        self.assets = assets
        self.replaceFiles = replaceFiles
        self.integrationDirectory = integrationDirectory
    }
}

public enum IntegrationLoader {
    public static func loadIntegration(
        id: String,
        templateRoot: String
    ) throws -> IntegrationManifest {
        let directory = "Templates/Integrations/\(id)"
        let integrationDir = (templateRoot as NSString).appendingPathComponent(directory)
        let assets = try TemplateManifestFile.assetPaths(
            root: templateRoot, directory: directory, metadata: "integration.json"
        )
        let manifestPath = (integrationDir as NSString).appendingPathComponent("integration.json")

        guard FileSystemSafe.isRealRegularFile(manifestPath) else {
            throw FactoryFailure(
                code: "integration.not_installed",
                field: "integrations",
                message: "Integration '\(id)' is not installed at Templates/Integrations/\(id)/integration.json."
            )
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
        let raw = try JSONSerialization.jsonObject(with: data, options: [])
        guard let obj = raw as? [String: Any] else {
            throw FactoryFailure(
                code: "integration.invalid_manifest",
                message: "Integration manifest '\(manifestPath)' must be a JSON object."
            )
        }

        guard let versionNum = obj["schemaVersion"] as? NSNumber,
              CFGetTypeID(versionNum as CFTypeRef) != CFBooleanGetTypeID(),
              versionNum.intValue == 1 else {
            throw FactoryFailure(
                code: "integration.unsupported_schema",
                message: "Integration manifest '\(manifestPath)' must declare schemaVersion 1."
            )
        }

        guard let manifestID = obj["id"] as? String, manifestID == id else {
            throw FactoryFailure(
                code: "integration.id_mismatch",
                message: "Integration manifest '\(manifestPath)' id does not match '\(id)'."
            )
        }

        let displayName = (obj["displayName"] as? String) ?? id
        let summary = (obj["summary"] as? String) ?? ""
        let supportedPresets = (obj["supportedPresets"] as? [String]) ?? []
        let sourceDirectories = (obj["sourceDirectories"] as? [String]) ?? []

        var replacements: [IntegrationFileReplacement] = []
        if let rawReplacements = obj["replaceFiles"] as? [[String: Any]] {
            for entry in rawReplacements {
                guard let src = entry["source"] as? String,
                      let dst = entry["destination"] as? String,
                      !src.isEmpty, !dst.isEmpty else {
                    throw FactoryFailure(
                        code: "integration.invalid_replacement",
                        message: "Integration '\(id)' has an invalid replaceFiles entry."
                    )
                }
                replacements.append(IntegrationFileReplacement(source: src, destination: dst))
            }
        }

        return IntegrationManifest(
            schemaVersion: 1,
            id: manifestID,
            displayName: displayName,
            summary: summary,
            supportedPresets: supportedPresets,
            sourceDirectories: sourceDirectories,
            assets: assets,
            replaceFiles: replacements,
            integrationDirectory: integrationDir
        )
    }

    public static func renderIntegrationFiles(
        manifest: IntegrationManifest,
        config: AppConfig
    ) throws -> [RenderedPresetFile] {
        var rendered: [RenderedPresetFile] = []

        for dirRel in manifest.sourceDirectories.sorted() {
            try FileSystemSafe.assertSafeRelativePath(dirRel)
            let files = manifest.assets.filter { $0.hasPrefix(dirRel + "/") }
            guard !files.isEmpty else {
                throw FactoryFailure(code: "template.empty_assets", message: "No declared assets in '\(dirRel)'.")
            }
            for rel in files {
                let abs = (manifest.integrationDirectory as NSString).appendingPathComponent(rel)
                let targetRel = PresetLoader.substitutePathTokens(in: rel, config: config)
                try FileSystemSafe.assertSafeRelativePath(targetRel)
                let mode = FileSystemSafe.filePermissions(abs) ?? 0o644
                let rawData = try Data(contentsOf: URL(fileURLWithPath: abs))
                if let text = String(data: rawData, encoding: .utf8) {
                    let substituted = PresetLoader.substituteTokens(in: text, config: config)
                    rendered.append(RenderedPresetFile(
                        relativePath: targetRel,
                        data: Data(substituted.utf8),
                        mode: mode
                    ))
                } else {
                    rendered.append(RenderedPresetFile(
                        relativePath: targetRel,
                        data: rawData,
                        mode: mode
                    ))
                }
            }
        }

        for replacement in manifest.replaceFiles {
            let srcAbs = (manifest.integrationDirectory as NSString).appendingPathComponent(replacement.source)
            guard manifest.assets.contains(replacement.source), FileSystemSafe.isRealRegularFile(srcAbs) else {
                throw FactoryFailure(
                    code: "integration.missing_replacement_source",
                    message: "Integration '\(manifest.id)' references missing override file '\(replacement.source)'."
                )
            }
            let targetRel = PresetLoader.substitutePathTokens(in: replacement.destination, config: config)
            try FileSystemSafe.assertSafeRelativePath(targetRel)
            let mode = FileSystemSafe.filePermissions(srcAbs) ?? 0o644
            let rawData = try Data(contentsOf: URL(fileURLWithPath: srcAbs))
            if let text = String(data: rawData, encoding: .utf8) {
                let substituted = PresetLoader.substituteTokens(in: text, config: config)
                rendered.append(RenderedPresetFile(
                    relativePath: targetRel,
                    data: Data(substituted.utf8),
                    mode: mode
                ))
            } else {
                rendered.append(RenderedPresetFile(
                    relativePath: targetRel,
                    data: rawData,
                    mode: mode
                ))
            }
        }

        return rendered.sorted { $0.relativePath < $1.relativePath }
    }
}
