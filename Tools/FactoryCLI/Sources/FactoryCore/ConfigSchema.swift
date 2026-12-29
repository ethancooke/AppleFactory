import CoreFoundation
import Foundation

public enum DistributionMode: String, Codable, Sendable, Equatable {
    case direct
    case appstore
}

public enum PresetKind: String, Codable, Sendable, Equatable, CaseIterable {
    case minimal
    case desktop
    case menuBar
}

public struct CapabilitySpec: Codable, Sendable, Equatable {
    public let id: String
    public let reason: String?

    public init(id: String, reason: String? = nil) {
        self.id = id
        self.reason = reason
    }
}

public struct RepositorySpec: Codable, Sendable, Equatable {
    public let owner: String
    public let name: String

    public var fullName: String { "\(owner)/\(name)" }

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }
}

public struct AppConfig: Sendable, Equatable {
    public let schemaVersion: Int
    public let displayName: String
    public let moduleName: String
    public let bundleID: String
    public let description: String
    public let category: String
    public let copyrightHolder: String
    public let distribution: DistributionMode
    public let sandbox: Bool
    public let preset: PresetKind
    public let capabilities: [CapabilitySpec]
    public let integrations: [String]
    public let keepScaffolding: Bool
    public let repository: RepositorySpec?

    public var bundlePrefix: String {
        guard let lastDot = bundleID.lastIndex(of: ".") else {
            return bundleID
        }
        return String(bundleID[..<lastDot])
    }

    public init(
        schemaVersion: Int = 1,
        displayName: String,
        moduleName: String,
        bundleID: String,
        description: String,
        category: String,
        copyrightHolder: String,
        distribution: DistributionMode,
        sandbox: Bool,
        preset: PresetKind,
        capabilities: [CapabilitySpec] = [],
        integrations: [String] = [],
        keepScaffolding: Bool = false,
        repository: RepositorySpec? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.displayName = displayName
        self.moduleName = moduleName
        self.bundleID = bundleID
        self.description = description
        self.category = category
        self.copyrightHolder = copyrightHolder
        self.distribution = distribution
        self.sandbox = sandbox
        self.preset = preset
        self.capabilities = capabilities
        self.integrations = integrations
        self.keepScaffolding = keepScaffolding
        self.repository = repository
    }
}

public enum ConfigValidator {
    public static let supportedSchemaVersion = 1

    public static let allowedTopLevelKeys: Set<String> = [
        "schemaVersion",
        "displayName",
        "moduleName",
        "bundleID",
        "description",
        "category",
        "copyrightHolder",
        "distribution",
        "sandbox",
        "preset",
        "capabilities",
        "integrations",
        "keepScaffolding",
        "repository",
    ]

    public static let allowedIntegrations: Set<String> = [
        "appIntents",
        "onDeviceSummarization",
    ]

    public static let swiftKeywords: Set<String> = [
        "_", "Any", "Self", "Swift", "actor", "any", "as", "associatedtype", "async", "await",
        "borrowing", "break", "case", "catch", "class", "consuming", "continue", "default",
        "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false",
        "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout",
        "internal", "is", "isolated", "let", "nil", "nonisolated", "open", "operator",
        "package", "precedencegroup", "private", "protocol", "public", "repeat", "rethrows",
        "return", "self", "some", "static", "struct", "subscript", "super", "switch", "throw",
        "throws", "true", "try", "typealias", "var", "where", "while",
    ]

    public static let validCategories: Set<String> = [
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

    private static let secretKeyTokens: [String] = [
        "token",
        "password",
        "passwd",
        "pwd",
        "secret",
        "apikey",
        "signingidentity",
        "signidentity",
        "certificate",
        "certp12",
        "privatekey",
        "passphrase",
        "credential",
        "authorization",
        "keychain",
        "appleid",
        "notary",
        "teamid",
        "bearer",
        "cookie",
        "sessionkey",
        "accesskey",
        "secretkey",
    ]

    public static func isSecretLikeKey(_ key: String) -> Bool {
        let normalized = key.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        if normalized == "auth" || normalized == "cert" || normalized == "p12" {
            return true
        }
        return secretKeyTokens.contains { normalized.contains($0) }
    }

    public static func loadAndValidate(
        configPath: String,
        templateRoot: String? = nil,
        validateExternalCapabilities: Bool = true
    ) throws -> AppConfig {
        guard FileSystemSafe.isRealRegularFile(configPath) else {
            throw FactoryFailure(
                code: "config.file_not_found",
                field: "config",
                message: "Configuration file '\(configPath)' does not exist or is not a regular file."
            )
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: configPath))
        } catch {
            throw FactoryFailure(
                code: "config.read_failed",
                field: "config",
                message: "Failed to read configuration file '\(configPath)': \(error.localizedDescription)"
            )
        }
        return try parseAndValidate(
            data: data,
            templateRoot: templateRoot,
            validateExternalCapabilities: validateExternalCapabilities
        )
    }

    public static func parseAndValidate(
        data: Data,
        templateRoot: String? = nil,
        validateExternalCapabilities: Bool = true
    ) throws -> AppConfig {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw FactoryFailure(
                code: "config.invalid_json",
                message: "Configuration is not valid JSON: \(error.localizedDescription)"
            )
        }
        guard let object = raw as? [String: Any] else {
            throw FactoryFailure(
                code: "config.root_not_object",
                message: "Configuration root must be a JSON object."
            )
        }

        var diagnostics: [Diagnostic] = []

        // 1. Scan all keys recursively for secret-like fields first (never echoing values).
        scanForSecretKeys(object, prefix: "", diagnostics: &diagnostics)

        // 2. Reject unknown top-level keys (excluding already flagged secret keys).
        for key in object.keys.sorted() {
            if !allowedTopLevelKeys.contains(key) && !isSecretLikeKey(key) {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.unknown_key",
                    field: key,
                    message: "Unknown top-level configuration key '\(key)'. Allowed keys: \(allowedTopLevelKeys.sorted().joined(separator: ", "))."
                ))
            }
        }

        // 3. schemaVersion
        let schemaVersion: Int?
        if let rawVersion = object["schemaVersion"] {
            if let intVal = exactJSONInt(rawVersion) {
                if intVal != supportedSchemaVersion {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "config.unsupported_schema_version",
                        field: "schemaVersion",
                        message: "Unsupported schemaVersion \(intVal). Expected \(supportedSchemaVersion)."
                    ))
                    schemaVersion = nil
                } else {
                    schemaVersion = intVal
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "schemaVersion",
                    message: "Field 'schemaVersion' must be integer \(supportedSchemaVersion)."
                ))
                schemaVersion = nil
            }
        } else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: "schemaVersion",
                message: "Required field 'schemaVersion' is missing (expected \(supportedSchemaVersion))."
            ))
            schemaVersion = nil
        }

        // 4. displayName
        let displayName = validateRequiredSingleLineString(
            object["displayName"],
            field: "displayName",
            label: "Display name",
            diagnostics: &diagnostics
        )

        // 5. moduleName
        let moduleName: String?
        if let rawMod = object["moduleName"] {
            if let str = rawMod as? String {
                if let errMsg = moduleNameValidationError(str) {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "config.invalid_module_name",
                        field: "moduleName",
                        message: errMsg
                    ))
                    moduleName = nil
                } else {
                    moduleName = str
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "moduleName",
                    message: "Field 'moduleName' must be a string."
                ))
                moduleName = nil
            }
        } else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: "moduleName",
                message: "Required field 'moduleName' is missing."
            ))
            moduleName = nil
        }

        // 6. bundleID
        let bundleID: String?
        if let rawBid = object["bundleID"] {
            if let str = rawBid as? String {
                if let errMsg = bundleIDValidationError(str) {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "config.invalid_bundle_id",
                        field: "bundleID",
                        message: errMsg
                    ))
                    bundleID = nil
                } else {
                    bundleID = str
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "bundleID",
                    message: "Field 'bundleID' must be a string."
                ))
                bundleID = nil
            }
        } else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: "bundleID",
                message: "Required field 'bundleID' is missing."
            ))
            bundleID = nil
        }

        // 7. description
        let descriptionText = validateRequiredSingleLineString(
            object["description"],
            field: "description",
            label: "Description",
            diagnostics: &diagnostics
        )

        // 8. category
        let category: String?
        if let rawCat = object["category"] {
            if let str = rawCat as? String {
                if validCategories.contains(str) {
                    category = str
                } else {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "config.invalid_category",
                        field: "category",
                        message: "Invalid LSApplicationCategoryType '\(str)'. Use a valid Apple macOS category such as 'public.app-category.utilities', 'public.app-category.productivity', or 'public.app-category.developer-tools'."
                    ))
                    category = nil
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "category",
                    message: "Field 'category' must be a string."
                ))
                category = nil
            }
        } else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: "category",
                message: "Required field 'category' is missing."
            ))
            category = nil
        }

        // 9. copyrightHolder (optional; defaults to "<displayName> contributors")
        let copyrightHolder: String?
        if let rawHolder = object["copyrightHolder"], !(rawHolder is NSNull) {
            if let str = rawHolder as? String {
                if let err = singleLineNonEmptyError(str, label: "Copyright holder") {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "config.invalid_copyright_holder",
                        field: "copyrightHolder",
                        message: err
                    ))
                    copyrightHolder = nil
                } else {
                    copyrightHolder = str
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "copyrightHolder",
                    message: "Field 'copyrightHolder' must be a string or null."
                ))
                copyrightHolder = nil
            }
        } else if let displayName {
            copyrightHolder = "\(displayName) contributors"
        } else {
            copyrightHolder = nil
        }

        // 10. distribution
        let distribution: DistributionMode?
        if let rawDist = object["distribution"] {
            if let str = rawDist as? String, let parsed = DistributionMode(rawValue: str) {
                distribution = parsed
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_distribution",
                    field: "distribution",
                    message: "Field 'distribution' must be 'direct' or 'appstore'."
                ))
                distribution = nil
            }
        } else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: "distribution",
                message: "Required field 'distribution' is missing ('direct' or 'appstore')."
            ))
            distribution = nil
        }

        // 11. sandbox
        let sandbox: Bool?
        if let rawSandbox = object["sandbox"] {
            if let boolVal = exactJSONBool(rawSandbox) {
                sandbox = boolVal
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "sandbox",
                    message: "Field 'sandbox' must be a boolean (true or false)."
                ))
                sandbox = nil
            }
        } else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: "sandbox",
                message: "Required field 'sandbox' is missing (boolean true or false)."
            ))
            sandbox = nil
        }

        if let distribution, let sandbox, distribution == .appstore && !sandbox {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.conflicting_profile",
                field: "sandbox",
                message: "Conflicting profile: distribution 'appstore' requires 'sandbox: true' (Mac App Store apps must enable App Sandbox)."
            ))
        }

        // 12. preset
        let preset: PresetKind?
        if let rawPreset = object["preset"] {
            if let str = rawPreset as? String, let parsed = PresetKind(rawValue: str) {
                preset = parsed
            } else {
                let allowed = PresetKind.allCases.map(\.rawValue).joined(separator: ", ")
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_preset",
                    field: "preset",
                    message: "Field 'preset' must be one of: \(allowed)."
                ))
                preset = nil
            }
        } else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: "preset",
                message: "Required field 'preset' is missing ('minimal', 'desktop', or 'menuBar')."
            ))
            preset = nil
        }

        // 13. capabilities
        var capabilities: [CapabilitySpec] = []
        if let rawCaps = object["capabilities"], !(rawCaps is NSNull) {
            if let arr = rawCaps as? [Any] {
                var seenIDs: Set<String> = []
                for (index, item) in arr.enumerated() {
                    let fieldPrefix = "capabilities[\(index)]"
                    if let slug = item as? String {
                        if let err = capabilityIDError(slug) {
                            diagnostics.append(Diagnostic(
                                severity: .error,
                                code: "config.invalid_capability",
                                field: fieldPrefix,
                                message: err
                            ))
                        } else if !seenIDs.insert(slug).inserted {
                            diagnostics.append(Diagnostic(
                                severity: .error,
                                code: "config.duplicate_capability",
                                field: fieldPrefix,
                                message: "Duplicate capability '\(slug)'."
                            ))
                        } else {
                            capabilities.append(CapabilitySpec(id: slug, reason: nil))
                        }
                    } else if let dict = item as? [String: Any] {
                        for key in dict.keys.sorted() {
                            if key != "id" && key != "reason" && !isSecretLikeKey(key) {
                                diagnostics.append(Diagnostic(
                                    severity: .error,
                                    code: "config.unknown_key",
                                    field: "\(fieldPrefix).\(key)",
                                    message: "Unknown capability key '\(key)'. Allowed keys: id, reason."
                                ))
                            }
                        }
                        guard let slug = dict["id"] as? String else {
                            diagnostics.append(Diagnostic(
                                severity: .error,
                                code: "config.missing_field",
                                field: "\(fieldPrefix).id",
                                message: "Capability entry must include string field 'id'."
                            ))
                            continue
                        }
                        if let err = capabilityIDError(slug) {
                            diagnostics.append(Diagnostic(
                                severity: .error,
                                code: "config.invalid_capability",
                                field: "\(fieldPrefix).id",
                                message: err
                            ))
                            continue
                        }
                        if !seenIDs.insert(slug).inserted {
                            diagnostics.append(Diagnostic(
                                severity: .error,
                                code: "config.duplicate_capability",
                                field: "\(fieldPrefix).id",
                                message: "Duplicate capability '\(slug)'."
                            ))
                            continue
                        }
                        var reason: String? = nil
                        if let rawReason = dict["reason"], !(rawReason is NSNull) {
                            if let str = rawReason as? String {
                                if let err = singleLineNonEmptyError(str, label: "Capability reason") {
                                    diagnostics.append(Diagnostic(
                                        severity: .error,
                                        code: "config.invalid_capability_reason",
                                        field: "\(fieldPrefix).reason",
                                        message: err
                                    ))
                                    continue
                                }
                                reason = str
                            } else {
                                diagnostics.append(Diagnostic(
                                    severity: .error,
                                    code: "config.invalid_type",
                                    field: "\(fieldPrefix).reason",
                                    message: "Capability 'reason' must be a string or null."
                                ))
                                continue
                            }
                        }
                        capabilities.append(CapabilitySpec(id: slug, reason: reason))
                    } else {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "config.invalid_type",
                            field: fieldPrefix,
                            message: "Each capability entry must be a string slug or object {\"id\": \"...\", \"reason\": \"...\"}."
                        ))
                    }
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "capabilities",
                    message: "Field 'capabilities' must be an array."
                ))
            }
        }

        // 14. integrations
        var integrations: [String] = []
        if let rawInt = object["integrations"], !(rawInt is NSNull) {
            if let arr = rawInt as? [Any] {
                var seen: Set<String> = []
                for (index, item) in arr.enumerated() {
                    let field = "integrations[\(index)]"
                    guard let name = item as? String else {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "config.invalid_type",
                            field: field,
                            message: "Each integration entry must be a string."
                        ))
                        continue
                    }
                    if !allowedIntegrations.contains(name) {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "config.invalid_integration",
                            field: field,
                            message: "Unknown integration '\(name)'. Allowed integrations: \(allowedIntegrations.sorted().joined(separator: ", "))."
                        ))
                        continue
                    }
                    if !seen.insert(name).inserted {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "config.duplicate_integration",
                            field: field,
                            message: "Duplicate integration '\(name)'."
                        ))
                        continue
                    }
                    integrations.append(name)
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "integrations",
                    message: "Field 'integrations' must be an array of strings."
                ))
            }
        }

        if let preset, !integrations.isEmpty {
            if preset == .minimal {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.unsupported_integration",
                    field: "integrations",
                    message: "Preset 'minimal' does not support optional integrations (\(integrations.joined(separator: ", "))). Use an empty integrations array or choose 'desktop' once Wave 4 adapters are installed."
                ))
            } else if let templateRoot {
                for (index, name) in integrations.enumerated() {
                    let adapterDir = (templateRoot as NSString).appendingPathComponent("Templates/Integrations/\(name)")
                    if !FileSystemSafe.isRealDirectory(adapterDir) {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "integration.not_installed",
                            field: "integrations[\(index)]",
                            message: "Integration '\(name)' is not installed yet (missing Templates/Integrations/\(name))."
                        ))
                    }
                }
            }
        }

        // 15. keepScaffolding (optional Bool, defaults to false)
        var keepScaffolding = false
        if let rawKeep = object["keepScaffolding"], !(rawKeep is NSNull) {
            if let boolVal = exactJSONBool(rawKeep) {
                keepScaffolding = boolVal
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "keepScaffolding",
                    message: "Field 'keepScaffolding' must be a boolean."
                ))
            }
        }

        // 16. repository (optional String or null)
        var repository: RepositorySpec? = nil
        if let rawRepo = object["repository"], !(rawRepo is NSNull) {
            if let str = rawRepo as? String {
                if !str.isEmpty {
                    switch parseRepository(str) {
                    case .success(let spec):
                        repository = spec
                    case .failure(let msg):
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "config.invalid_repository",
                            field: "repository",
                            message: msg
                        ))
                    }
                }
            } else {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "config.invalid_type",
                    field: "repository",
                    message: "Field 'repository' must be a string in 'owner/repo' format or null."
                ))
            }
        }

        // 17. Preset availability check if templateRoot is known
        if let preset, let templateRoot {
            switch preset {
            case .minimal:
                let manifest = (templateRoot as NSString).appendingPathComponent("Templates/Presets/minimal/preset.json")
                if !FileSystemSafe.isRealRegularFile(manifest) {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "preset.not_installed",
                        field: "preset",
                        message: "Preset 'minimal' is missing required manifest at Templates/Presets/minimal/preset.json."
                    ))
                }
            case .desktop:
                break
            case .menuBar:
                let manifest = (templateRoot as NSString).appendingPathComponent("Templates/Presets/menuBar/preset.json")
                if !FileSystemSafe.isRealRegularFile(manifest) {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "preset.not_installed",
                        field: "preset",
                        message: "Preset 'menuBar' is not installed yet (missing Templates/Presets/menuBar/preset.json). Choose 'minimal' or 'desktop'."
                    ))
                }
            }
        }

        if validateExternalCapabilities, !capabilities.isEmpty, diagnostics.isEmpty,
           let distribution, let sandbox {
            guard let templateRoot,
                  let tool = SubprocessRunner.privacyToolPath(projectRoot: templateRoot, templateRoot: templateRoot) else {
                throw FactoryFailure(
                    code: "capability.privacy_tool_missing",
                    field: "capabilities",
                    message: "Restore Scripts/lib/privacy_tool.swift before requesting capabilities."
                )
            }
            var groups: [String: Int] = [:]
            for (index, cap) in capabilities.enumerated() {
                let field = "capabilities[\(index)]"
                var args = [
                    "swift", tool, "validate-capability", "--id", cap.id,
                    "--distribution", distribution.rawValue, "--sandbox", sandbox ? "true" : "false",
                    "--format", "json",
                ]
                if let reason = cap.reason { args += ["--reason", reason] }
                guard let result = try? SubprocessRunner.run(executable: "/usr/bin/env", arguments: args),
                      let validation = try? JSONDecoder().decode(CapabilityValidation.self, from: Data(result.stdout.utf8)),
                      validation.command == "validate-capability", validation.exitCode == result.exitCode else {
                    throw FactoryFailure(
                        code: "capability.validation_unavailable",
                        field: field,
                        message: "Could not validate capabilities. Check Swift, Scripts/lib/privacy_tool.swift and Scripts/lib/capabilities.json."
                    )
                }
                guard result.exitCode == 0, let entry = validation.capability, entry.id == cap.id else {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "capability.validation_failed",
                        field: field,
                        message: validation.diagnostics.first(where: { $0.severity == "error" })?.message
                            ?? "Capability '\(cap.id)' was not validated."
                    ))
                    continue
                }
                if !entry.requiresReason { capabilities[index] = CapabilitySpec(id: cap.id, reason: nil) }
                if let group = entry.conflictGroup {
                    if let previous = groups[group] {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "config.conflicting_capabilities",
                            field: field,
                            message: "'\(cap.id)' conflicts with capabilities[\(previous)] '\(capabilities[previous].id)'. Select one access level."
                        ))
                    } else {
                        groups[group] = index
                    }
                }
            }
        }

        if !diagnostics.isEmpty {
            throw FactoryFailure(exitCode: 1, diagnostics: diagnostics)
        }

        guard let schemaVersion,
              let displayName,
              let moduleName,
              let bundleID,
              let descriptionText,
              let category,
              let copyrightHolder,
              let distribution,
              let sandbox,
              let preset else {
            throw FactoryFailure(
                code: "config.validation_failed",
                message: "Configuration validation failed."
            )
        }

        return AppConfig(
            schemaVersion: schemaVersion,
            displayName: displayName,
            moduleName: moduleName,
            bundleID: bundleID,
            description: descriptionText,
            category: category,
            copyrightHolder: copyrightHolder,
            distribution: distribution,
            sandbox: sandbox,
            preset: preset,
            capabilities: capabilities,
            integrations: integrations,
            keepScaffolding: keepScaffolding,
            repository: repository
        )
    }

    private static func scanForSecretKeys(
        _ value: Any,
        prefix: String,
        diagnostics: inout [Diagnostic]
    ) {
        if let dict = value as? [String: Any] {
            for key in dict.keys.sorted() {
                let path = prefix.isEmpty ? key : "\(prefix).\(key)"
                if isSecretLikeKey(key) {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "config.secret_key_forbidden",
                        field: path,
                        message: "Configuration must not contain secret, credential, or signing key '\(path)'."
                    ))
                } else if let child = dict[key] {
                    scanForSecretKeys(child, prefix: path, diagnostics: &diagnostics)
                }
            }
        } else if let arr = value as? [Any] {
            for (idx, item) in arr.enumerated() {
                scanForSecretKeys(item, prefix: "\(prefix)[\(idx)]", diagnostics: &diagnostics)
            }
        }
    }

    private static func exactJSONBool(_ value: Any) -> Bool? {
        guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else {
            return nil
        }
        return value as? Bool
    }

    private static func exactJSONInt(_ value: Any) -> Int? {
        guard CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() else {
            return nil
        }
        guard let num = value as? NSNumber else {
            return nil
        }
        let d = num.doubleValue
        if d.isNaN || d.isInfinite || floor(d) != d {
            return nil
        }
        return num.intValue
    }

    private static func validateRequiredSingleLineString(
        _ raw: Any?,
        field: String,
        label: String,
        diagnostics: inout [Diagnostic]
    ) -> String? {
        guard let raw else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.missing_field",
                field: field,
                message: "Required field '\(field)' is missing."
            ))
            return nil
        }
        guard let str = raw as? String else {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.invalid_type",
                field: field,
                message: "Field '\(field)' must be a string."
            ))
            return nil
        }
        if let err = singleLineNonEmptyError(str, label: label) {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "config.invalid_value",
                field: field,
                message: err
            ))
            return nil
        }
        return str
    }

    public static func singleLineNonEmptyError(_ value: String, label: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return "\(label) must not be empty."
        }
        for scalar in value.unicodeScalars {
            if scalar.value == 0 || scalar == "\r" || scalar == "\n" {
                return "\(label) must be a single line without NUL or newline characters."
            }
            if (scalar.value < 0x20 && scalar != "\t") || scalar.value == 0x7F {
                return "\(label) contains an unsupported control character."
            }
        }
        return nil
    }

    // Target names become paths on the default case-insensitive filesystem. Reserve the union
    // across presets so enabling an integration later cannot shadow one of its imports.
    private static let reservedModules = Set([
        "AppTemplate", "AppTemplateCore", "AppTemplateTests", "AppTemplateCoreTests",
        "Swift", "SwiftUI", "SwiftUICore", "AppKit",
        "Foundation", "FoundationModels", "Testing", "Observation", "AppIntents", "os",
        "PackageDescription", "XCTest", "Darwin", "Dispatch", "CoreFoundation",
        "CoreGraphics", "ObjectiveC", "_Concurrency",
    ].map { $0.lowercased() })

    public static func moduleNameValidationError(_ module: String) -> String? {
        guard !module.isEmpty else {
            return "Module name must not be empty."
        }
        let scalars = Array(module.unicodeScalars)
        guard let first = scalars.first, isASCIIIdentifierStart(first) else {
            return "Module name '\(module)' is not a valid Swift identifier (must start with an ASCII letter or underscore)."
        }
        for scalar in scalars.dropFirst() {
            guard isASCIIIdentifierContinue(scalar) else {
                return "Module name '\(module)' is not a valid Swift identifier (only ASCII letters, digits, and underscores are allowed)."
            }
        }
        if swiftKeywords.contains(module) {
            return "Module name '\(module)' is a reserved Swift keyword. Try '\(module)App' instead."
        }
        var used = reservedModules
        for suffix in ["", "Core", "Tests", "CoreTests"] {
            let target = module + suffix
            guard used.insert(target.lowercased()).inserted else {
                return "Generated target '\(target)' conflicts with a reserved module or target. Try '\(module)App' and keep your display name."
            }
        }
        return nil
    }

    public static func bundleIDValidationError(_ bundleID: String) -> String? {
        guard !bundleID.isEmpty else {
            return "Bundle ID must not be empty."
        }
        if bundleID == "com.example.AppTemplate" {
            return "Bundle ID 'com.example.AppTemplate' is the upstream template placeholder."
        }
        let segments = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else {
            return "Bundle ID '\(bundleID)' must contain at least two dot-separated segments (e.g. dev.example.MyApp)."
        }
        for segment in segments {
            guard !segment.isEmpty else {
                return "Bundle ID '\(bundleID)' contains an empty segment (leading, trailing, or consecutive dots are not allowed)."
            }
            let scalars = Array(segment.unicodeScalars)
            guard let first = scalars.first, let last = scalars.last,
                  isASCIIAlphanumeric(first), isASCIIAlphanumeric(last) else {
                return "Bundle ID '\(bundleID)' has invalid segment '\(segment)' (segments must start and end with an ASCII letter or digit)."
            }
            for scalar in scalars {
                guard isASCIIAlphanumeric(scalar) || scalar == "-" else {
                    if scalar == "_" {
                        return "Bundle ID '\(bundleID)' contains an underscore ('_'), which Apple CFBundleIdentifier forbids. Use hyphens instead (e.g. \(bundleID.replacingOccurrences(of: "_", with: "-")))."
                    }
                    return "Bundle ID '\(bundleID)' contains invalid character '\(scalar)' (only ASCII letters, digits, hyphens, and dots are allowed)."
                }
            }
        }
        return nil
    }

    private static func capabilityIDError(_ slug: String) -> String? {
        guard !slug.isEmpty else {
            return "Capability ID must not be empty."
        }
        let scalars = Array(slug.unicodeScalars)
        guard let first = scalars.first, isASCIIAlphanumeric(first) else {
            return "Capability ID '\(slug)' must start with an ASCII letter or digit."
        }
        for scalar in scalars {
            let ok = isASCIIAlphanumeric(scalar) || scalar == "-" || scalar == "_" || scalar == "."
            if !ok {
                return "Capability ID '\(slug)' contains invalid character '\(scalar)'."
            }
        }
        return nil
    }

    private enum RepoParseResult {
        case success(RepositorySpec)
        case failure(String)
    }

    private static func parseRepository(_ repo: String) -> RepoParseResult {
        if repo.contains("://") || repo.contains("@") || repo.contains(":") || repo.contains("?") || repo.contains("#") {
            return .failure("Repository must be in plain 'owner/repo' format without URL schemes, credentials, or query parameters.")
        }
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return .failure("Repository '\(repo)' must be in 'owner/repo' format (e.g. acme/field-notes), or null if not configured.")
        }
        let owner = String(parts[0])
        let name = String(parts[1])
        guard !owner.isEmpty, !name.isEmpty else {
            return .failure("Repository '\(repo)' must have non-empty owner and repository names.")
        }
        if owner.uppercased() == "OWNER" {
            return .failure("Repository '\(repo)' uses placeholder owner 'OWNER'. Set 'repository' to null when no repository is configured.")
        }
        guard isValidRepoComponent(owner), isValidRepoComponent(name),
              owner != ".", owner != "..", name != ".", name != ".." else {
            return .failure("Repository '\(repo)' contains invalid characters. Expected 'owner/repo' with ASCII letters, digits, '.', '_', or '-'.")
        }
        return .success(RepositorySpec(owner: owner, name: name))
    }

    private struct CapabilityValidation: Decodable {
        struct Entry: Decodable {
            let id: String
            let conflictGroup: String?
            let requiresReason: Bool
        }
        struct Finding: Decodable {
            let severity: String
            let message: String
        }
        let command: String
        let exitCode: Int32
        let capability: Entry?
        let diagnostics: [Finding]
    }

    public static func suggestModuleName(from displayName: String) -> String {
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
        if moduleNameValidationError(candidate) != nil {
            candidate += "App"
        }
        return candidate
    }

    public static func suggestBundleSegment(from moduleName: String) -> String {
        let replaced = moduleName.replacingOccurrences(of: "_", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return replaced.isEmpty ? "app" : replaced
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
}
