import CoreFoundation
import Foundation

public enum InfoPlistOverrideValue: Sendable, Equatable {
    case string(String)
    case bool(Bool)
}

public struct PresetManifest: Sendable, Equatable {
    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let summary: String
    public let supportedIntegrations: [String]
    public let infoPlistOverrides: [String: InfoPlistOverrideValue]
    public let sourceDirectories: [String]
    let assets: [String]
    public let packageManifest: String?
    public let presetDirectory: String

    public init(
        schemaVersion: Int,
        id: String,
        displayName: String,
        summary: String,
        supportedIntegrations: [String],
        infoPlistOverrides: [String: InfoPlistOverrideValue],
        sourceDirectories: [String],
        assets: [String],
        packageManifest: String?,
        presetDirectory: String
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.summary = summary
        self.supportedIntegrations = supportedIntegrations
        self.infoPlistOverrides = infoPlistOverrides
        self.sourceDirectories = sourceDirectories
        self.assets = assets
        self.packageManifest = packageManifest
        self.presetDirectory = presetDirectory
    }
}

public struct RenderedPresetFile: Sendable, Equatable {
    public let relativePath: String
    public let data: Data
    public let mode: mode_t

    public init(relativePath: String, data: Data, mode: mode_t = 0o644) {
        self.relativePath = relativePath
        self.data = data
        self.mode = mode
    }
}

public enum PresetLoader {
    public static func loadPreset(
        kind: PresetKind,
        templateRoot: String
    ) throws -> PresetManifest {
        let directory = "Templates/Presets/\(kind.rawValue)"
        let presetDir = (templateRoot as NSString).appendingPathComponent(directory)
        let assets = try TemplateManifestFile.assetPaths(
            root: templateRoot, directory: directory, metadata: "preset.json"
        )
        let manifestPath = (presetDir as NSString).appendingPathComponent("preset.json")

        if !FileSystemSafe.isRealRegularFile(manifestPath) {
            throw FactoryFailure(
                code: "preset.not_installed",
                field: "preset",
                message: "Preset '\(kind.rawValue)' is not installed at Templates/Presets/\(kind.rawValue)/preset.json."
            )
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
        let raw = try JSONSerialization.jsonObject(with: data, options: [])
        guard let obj = raw as? [String: Any] else {
            throw FactoryFailure(
                code: "preset.invalid_manifest",
                message: "Preset manifest '\(manifestPath)' must be a JSON object."
            )
        }

        guard let versionNum = obj["schemaVersion"] as? NSNumber,
              CFGetTypeID(versionNum as CFTypeRef) != CFBooleanGetTypeID(),
              versionNum.intValue == 1 else {
            throw FactoryFailure(
                code: "preset.unsupported_schema",
                message: "Preset manifest '\(manifestPath)' must declare schemaVersion 1."
            )
        }

        guard let id = obj["id"] as? String, id == kind.rawValue else {
            throw FactoryFailure(
                code: "preset.id_mismatch",
                message: "Preset manifest '\(manifestPath)' id does not match '\(kind.rawValue)'."
            )
        }

        let displayName = (obj["displayName"] as? String) ?? kind.rawValue
        let summary = (obj["summary"] as? String) ?? ""
        let supportedIntegrations = (obj["supportedIntegrations"] as? [String]) ?? []
        let sourceDirectories = (obj["sourceDirectories"] as? [String]) ?? []
        let packageManifest = obj["packageManifest"] as? String

        var overrides: [String: InfoPlistOverrideValue] = [:]
        if let rawOverrides = obj["infoPlistOverrides"] as? [String: Any] {
            for key in rawOverrides.keys.sorted() {
                guard let val = rawOverrides[key] else { continue }
                if CFGetTypeID(val as CFTypeRef) == CFBooleanGetTypeID(), let b = val as? Bool {
                    overrides[key] = .bool(b)
                } else if let s = val as? String {
                    overrides[key] = .string(s)
                } else {
                    throw FactoryFailure(
                        code: "preset.invalid_plist_override",
                        message: "Preset '\(kind.rawValue)' Info.plist override '\(key)' must be a string or boolean."
                    )
                }
            }
        }

        return PresetManifest(
            schemaVersion: 1,
            id: id,
            displayName: displayName,
            summary: summary,
            supportedIntegrations: supportedIntegrations,
            infoPlistOverrides: overrides,
            sourceDirectories: sourceDirectories,
            assets: assets,
            packageManifest: packageManifest,
            presetDirectory: presetDir
        )
    }

    public static func renderPresetFiles(
        manifest: PresetManifest,
        config: AppConfig
    ) throws -> [RenderedPresetFile] {
        var rendered: [RenderedPresetFile] = []

        if let pkgRel = manifest.packageManifest {
            let pkgAbs = (manifest.presetDirectory as NSString).appendingPathComponent(pkgRel)
            guard manifest.assets.contains(pkgRel), FileSystemSafe.isRealRegularFile(pkgAbs) else {
                throw FactoryFailure(
                    code: "preset.missing_package_manifest",
                    message: "Preset '\(manifest.id)' references missing Package manifest '\(pkgRel)'."
                )
            }
            let text = try FileSystemSafe.readUTF8(pkgAbs, displayPath: pkgRel)
            let substituted = substituteTokens(in: text, config: config)
            rendered.append(RenderedPresetFile(
                relativePath: "Package.swift",
                data: Data(substituted.utf8),
                mode: FileSystemSafe.filePermissions(pkgAbs) ?? 0o644
            ))
        }

        for dirRel in manifest.sourceDirectories.sorted() {
            try FileSystemSafe.assertSafeRelativePath(dirRel)
            let files = manifest.assets.filter { $0.hasPrefix(dirRel + "/") }
            guard !files.isEmpty else {
                throw FactoryFailure(code: "template.empty_assets", message: "No declared assets in '\(dirRel)'.")
            }
            for rel in files {
                let abs = (manifest.presetDirectory as NSString).appendingPathComponent(rel)
                let targetRel = substitutePathTokens(in: rel, config: config)
                try FileSystemSafe.assertSafeRelativePath(targetRel)
                let mode = FileSystemSafe.filePermissions(abs) ?? 0o644
                let rawData = try Data(contentsOf: URL(fileURLWithPath: abs))
                if let text = String(data: rawData, encoding: .utf8) {
                    let substituted = substituteTokens(in: text, config: config)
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

        return rendered.sorted { $0.relativePath < $1.relativePath }
    }

    public static func substitutePathTokens(in path: String, config: AppConfig) -> String {
        path.replacingOccurrences(of: "__MODULE__", with: config.moduleName)
    }

    public static func substituteTokens(in text: String, config: AppConfig) -> String {
        let escapedDisplay = FileSystemSafe.swiftStringEscape(config.displayName)
        let escapedDesc = FileSystemSafe.swiftStringEscape(config.description)

        return text
            .replacingOccurrences(of: "__DISPLAY_NAME_SWIFT__", with: escapedDisplay)
            .replacingOccurrences(of: "__DESCRIPTION_SWIFT__", with: escapedDesc)
            .replacingOccurrences(of: "__DISPLAY_NAME__", with: config.displayName)
            .replacingOccurrences(of: "__DESCRIPTION__", with: config.description)
            .replacingOccurrences(of: "__BUNDLE_ID__", with: config.bundleID)
            .replacingOccurrences(of: "__BUNDLE_PREFIX__", with: config.bundlePrefix)
            .replacingOccurrences(of: "__MODULE__", with: config.moduleName)
    }
}
