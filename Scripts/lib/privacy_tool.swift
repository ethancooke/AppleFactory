#!/usr/bin/env swift
import CoreFoundation
import Darwin
import Foundation

// MARK: - Models

struct CapabilityCatalog: Codable {
    let schemaVersion: Int
    let platform: String
    let capabilities: [CapabilityEntry]
    let legacyAliases: [String: LegacyAlias]
}

struct CapabilityEntry: Codable {
    let id: String
    let displayName: String
    let infoPlistKey: String?
    let entitlementKey: String?
    let accessLevel: String
    let conflictGroup: String?
    let sandboxApplicability: String
    let requiresReason: Bool
    let privacyDisclosure: String
    let notes: String
}

struct LegacyAlias: Codable {
    let message: String
    let replacements: [String]
}

struct Diagnostic: Codable {
    let severity: String
    let code: String
    let message: String
    let path: String?

    init(severity: String, code: String, message: String, path: String? = nil) {
        self.severity = severity
        self.code = code
        self.message = message
        self.path = path
    }
}

struct ListResponse: Codable {
    let schemaVersion: Int
    let command: String
    let status: String
    let exitCode: Int32
    let platform: String
    let capabilities: [CapabilityEntry]
    let legacyAliases: [String: LegacyAlias]
}

struct ValidateCapabilityResponse: Codable {
    let schemaVersion: Int
    let command: String
    let status: String
    let exitCode: Int32
    let capability: CapabilityEntry?
    let distribution: String
    let sandbox: Bool
    let diagnostics: [Diagnostic]
}

struct AddCapabilityResponse: Codable {
    let schemaVersion: Int
    let command: String
    let status: String
    let exitCode: Int32
    let root: String
    let capability: CapabilityEntry?
    let distribution: String
    let sandbox: Bool
    let infoPlistUpdated: Bool
    let entitlementsPlistUpdated: Bool
    let replacedKeys: [String]
    let privacyDisclosureUpdated: Bool
    let diagnostics: [Diagnostic]
}

struct PrivacyManifestAudit: Codable {
    let present: Bool
    let path: String?
    let valid: Bool?
    let tracking: Bool?
    let trackingDomains: [String]
    let collectedDataTypeCount: Int
    let declaredAPICategories: [String]
    let detectedAPICategories: [String: [String]]
    let undeclaredAPICategories: [String]
    let unusedDeclaredAPICategories: [String]
}

struct AppBundleAudit: Codable {
    let path: String
    let signedEntitlements: [String: Bool]
    let entitlementsMatch: Bool
    let usageDescriptionsMatch: Bool
    let bundledPrivacyManifestPresent: Bool
}

struct AuditResponse: Codable {
    let schemaVersion: Int
    let command: String
    let status: String
    let exitCode: Int32
    let sandboxEnabled: Bool
    let osEnforcementSummary: String
    let entitlements: [String: Bool]
    let usageDescriptions: [String: String]
    let privacyManifest: PrivacyManifestAudit
    let appBundle: AppBundleAudit?
    let diagnostics: [Diagnostic]
    let humanReviewRequired: [String]
}

// MARK: - Errors

enum PrivacyToolError: Error, CustomStringConvertible {
    case usage(String)
    case io(String)
    case parse(String)
    case validation(String)

    var description: String {
        switch self {
        case .usage(let msg), .io(let msg), .parse(let msg), .validation(let msg):
            return msg
        }
    }

    var exitCode: Int32 {
        switch self {
        case .validation:
            return 1
        case .usage, .io, .parse:
            return 2
        }
    }
}

enum OutputFormat: String {
    case text
    case json
}

// MARK: - Apple Required-Reason API Registry (verified against Xcode 26.5 DVTCorePlistStructDefs)

private let requiredReasonAPIs: [String: Set<String>] = [
    "NSPrivacyAccessedAPICategoryFileTimestamp": ["DDA9.1", "C617.1", "3B52.1", "0A2A.1"],
    "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1", "8FFB.1", "3D61.1"],
    "NSPrivacyAccessedAPICategoryDiskSpace": ["85F4.1", "E174.1", "7D9E.1", "B728.1"],
    "NSPrivacyAccessedAPICategoryActiveKeyboards": ["3EC4.1", "54BD.1"],
    "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1", "1C8F.1", "C56D.1", "AC6B.1"],
]

private let allowedPrivacyManifestTopKeys: Set<String> = [
    "NSPrivacyTracking",
    "NSPrivacyTrackingDomains",
    "NSPrivacyCollectedDataTypes",
    "NSPrivacyAccessedAPITypes",
]

private let deprecatedUsageKeys: [String: String] = [
    "NSCalendarsUsageDescription": "Deprecated on macOS 14+. Use NSCalendarsWriteOnlyAccessUsageDescription (calendars-write-only) or NSCalendarsFullAccessUsageDescription (calendars-full).",
    "NSRemindersUsageDescription": "Deprecated on macOS 14+. Use NSRemindersFullAccessUsageDescription (reminders).",
]

private let iosOnlyLocationKeys: Set<String> = [
    "NSLocationWhenInUseUsageDescription",
    "NSLocationAlwaysAndWhenInUseUsageDescription",
    "NSLocationAlwaysUsageDescription",
]

// MARK: - Tool Implementation

struct PrivacyTool {
    private static let commentMarker = Data("<!--".utf8)

    static func main() {
        do {
            let exitCode = try run(arguments: Array(CommandLine.arguments.dropFirst()))
            exit(exitCode)
        } catch let error as PrivacyToolError {
            writeStderr("ERROR: \(error.description)\n")
            exit(error.exitCode)
        } catch {
            writeStderr("ERROR: \(error.localizedDescription)\n")
            exit(2)
        }
    }

    static func run(arguments: [String]) throws -> Int32 {
        guard let command = arguments.first else {
            throw PrivacyToolError.usage(usageText)
        }

        let rest = Array(arguments.dropFirst())
        switch command {
        case "-h", "--help":
            writeStdout(usageText + "\n")
            return 0
        case "list":
            return try runList(args: rest)
        case "validate-capability":
            return try runValidateCapability(args: rest)
        case "add", "remove", "sync-disclosures":
            return try runAdd(args: rest, action: command)
        case "audit":
            return try runAudit(args: rest)
        default:
            throw PrivacyToolError.usage("Unknown subcommand '\(command)'.\n\(usageText)")
        }
    }

    private static var usageText: String {
        """
        Usage:
          privacy_tool.swift list [--format text|json] [--catalog <path>]
          privacy_tool.swift validate-capability --id <slug> [--reason <text>] [--distribution direct|appstore] [--sandbox true|false] [--format text|json] [--catalog <path>]
          privacy_tool.swift add --root <dir> --id <slug> [--reason <text>] [--distribution direct|appstore] [--sandbox true|false] [--replace-conflict] [--format text|json] [--catalog <path>]
          privacy_tool.swift remove --root <dir> --id <slug> [--format text|json]
          privacy_tool.swift sync-disclosures --root <dir> [--format text|json]
          privacy_tool.swift audit --root <dir> [--app <path/to/App.app>] [--privacy-manifest <path>] [--format text|json] [--catalog <path>]
        """
    }

    // MARK: - Catalog Loading

    private static func defaultCatalogPath() -> String {
        let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        return scriptURL.deletingLastPathComponent().appendingPathComponent("capabilities.json").path
    }

    private static func loadCatalog(atPath path: String?) throws -> CapabilityCatalog {
        let resolvedPath = path ?? defaultCatalogPath()
        let url = URL(fileURLWithPath: resolvedPath)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PrivacyToolError.io("Cannot read capability catalog at \(resolvedPath): \(error.localizedDescription)")
        }
        do {
            let catalog = try JSONDecoder().decode(CapabilityCatalog.self, from: data)
            guard Set(catalog.capabilities.map(\.id)).count == catalog.capabilities.count,
                  Set(catalog.capabilities.map(\.id)).isDisjoint(with: catalog.legacyAliases.keys) else {
                throw PrivacyToolError.parse("Capability IDs must be unique and distinct from legacy aliases.")
            }
            guard catalog.schemaVersion == 1 else {
                throw PrivacyToolError.parse("Unsupported capability catalog schemaVersion \(catalog.schemaVersion).")
            }
            return catalog
        } catch let err as PrivacyToolError {
            throw err
        } catch {
            throw PrivacyToolError.parse("Malformed capability catalog at \(resolvedPath): \(error.localizedDescription)")
        }
    }

    // MARK: - Subcommand: list

    private static func runList(args: [String]) throws -> Int32 {
        var format: OutputFormat = .text
        var catalogPath: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--format":
                format = try parseFormat(nextValue(args, index: &i, flag: "--format"))
            case "--json":
                format = .json
            case "--catalog":
                catalogPath = try nextValue(args, index: &i, flag: "--catalog")
            case "-h", "--help":
                writeStdout("Usage: privacy_tool.swift list [--format text|json] [--catalog <path>]\n")
                return 0
            default:
                throw PrivacyToolError.usage("Unknown argument '\(arg)' for 'list'.")
            }
            i += 1
        }

        let catalog = try loadCatalog(atPath: catalogPath)
        let response = ListResponse(
            schemaVersion: 1,
            command: "list",
            status: "ok",
            exitCode: 0,
            platform: catalog.platform,
            capabilities: catalog.capabilities,
            legacyAliases: catalog.legacyAliases
        )

        switch format {
        case .json:
            try writeJSON(response)
        case .text:
            var lines: [String] = []
            lines.append(
                String(
                    format: "%-22s %-11s %-13s %-42s %s",
                    ("CAPABILITY" as NSString).utf8String!,
                    ("ACCESS" as NSString).utf8String!,
                    ("SANDBOX" as NSString).utf8String!,
                    ("INFO.PLIST KEY" as NSString).utf8String!,
                    ("ENTITLEMENT" as NSString).utf8String!
                )
            )
            for cap in catalog.capabilities {
                let info = cap.infoPlistKey ?? "-"
                let ent = cap.entitlementKey ?? "-"
                lines.append(
                    String(
                        format: "%-22s %-11s %-13s %-42s %s",
                        (cap.id as NSString).utf8String!,
                        (cap.accessLevel as NSString).utf8String!,
                        (cap.sandboxApplicability as NSString).utf8String!,
                        (info as NSString).utf8String!,
                        (ent as NSString).utf8String!
                    )
                )
            }
            if !catalog.legacyAliases.isEmpty {
                lines.append("")
                lines.append("Legacy aliases (choose a specific macOS 14+ capability):")
                for key in catalog.legacyAliases.keys.sorted() {
                    if let alias = catalog.legacyAliases[key] {
                        lines.append("  \(key) -> \(alias.replacements.joined(separator: " | "))")
                    }
                }
            }
            writeStdout(lines.joined(separator: "\n") + "\n")
        }
        return 0
    }

    // MARK: - Subcommand: validate-capability

    private static func runValidateCapability(args: [String]) throws -> Int32 {
        var id: String?
        var reason: String?
        var distribution = "direct"
        var sandbox = true
        var format: OutputFormat = .text
        var catalogPath: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--id":
                id = try nextValue(args, index: &i, flag: "--id")
            case "--reason":
                reason = try nextValue(args, index: &i, flag: "--reason")
            case "--distribution":
                distribution = try nextValue(args, index: &i, flag: "--distribution")
            case "--sandbox":
                sandbox = try parseBoolFlag(nextValue(args, index: &i, flag: "--sandbox"), flag: "--sandbox")
            case "--format":
                format = try parseFormat(nextValue(args, index: &i, flag: "--format"))
            case "--json":
                format = .json
            case "--catalog":
                catalogPath = try nextValue(args, index: &i, flag: "--catalog")
            case "-h", "--help":
                writeStdout("Usage: privacy_tool.swift validate-capability --id <slug> [--reason <text>] [--distribution direct|appstore] [--sandbox true|false] [--format text|json]\n")
                return 0
            default:
                throw PrivacyToolError.usage("Unknown argument '\(arg)' for 'validate-capability'.")
            }
            i += 1
        }

        guard let slug = id, !slug.isEmpty else {
            throw PrivacyToolError.usage("Missing required '--id <slug>' for 'validate-capability'.")
        }

        let catalog = try loadCatalog(atPath: catalogPath)
        let (cap, diagnostics) = validateCapability(
            slug: slug,
            reason: reason,
            distribution: distribution,
            sandbox: sandbox,
            catalog: catalog
        )
        let (status, exitCode) = summarizeStatus(diagnostics)

        let response = ValidateCapabilityResponse(
            schemaVersion: 1,
            command: "validate-capability",
            status: status,
            exitCode: exitCode,
            capability: cap,
            distribution: distribution,
            sandbox: sandbox,
            diagnostics: diagnostics
        )

        switch format {
        case .json:
            try writeJSON(response)
        case .text:
            if status == "ok", let cap = cap {
                writeStdout("OK: capability '\(cap.id)' is valid for distribution=\(distribution), sandbox=\(sandbox).\n")
            } else {
                for d in diagnostics {
                    let prefix = d.severity.uppercased()
                    if d.severity == "error" {
                        writeStderr("\(prefix) [\(d.code)]: \(d.message)\n")
                    } else {
                        writeStdout("\(prefix) [\(d.code)]: \(d.message)\n")
                    }
                }
            }
        }
        return exitCode
    }

    private static func validateCapability(
        slug: String,
        reason: String?,
        distribution: String,
        sandbox: Bool,
        catalog: CapabilityCatalog
    ) -> (CapabilityEntry?, [Diagnostic]) {
        var diagnostics: [Diagnostic] = []

        if distribution != "direct" && distribution != "appstore" {
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "invalid-distribution",
                    message: "Distribution must be 'direct' or 'appstore' (got '\(distribution)')."
                )
            )
        }
        if distribution == "appstore" && !sandbox {
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "appstore-requires-sandbox",
                    message: "App Store distribution requires App Sandbox (sandbox must be true)."
                )
            )
        }

        if let alias = catalog.legacyAliases[slug] {
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "legacy-capability-alias",
                    message: "\(alias.message) Valid replacements: \(alias.replacements.joined(separator: ", "))."
                )
            )
            return (nil, diagnostics)
        }

        guard let cap = catalog.capabilities.first(where: { $0.id == slug }) else {
            let valid = catalog.capabilities.map(\.id).joined(separator: ", ")
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "unknown-capability",
                    message: "Unknown capability '\(slug)'. Valid capabilities: \(valid)."
                )
            )
            return (nil, diagnostics)
        }

        if cap.requiresReason {
            let trimmed = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "missing-reason",
                        message: "Capability '\(cap.id)' requires a non-empty usage description for \(cap.infoPlistKey ?? "Info.plist")."
                    )
                )
            }
        } else if let suppliedReason = reason, !suppliedReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            diagnostics.append(
                Diagnostic(
                    severity: "warn",
                    code: "unused-reason",
                    message: "Capability '\(cap.id)' does not use an Info.plist usage description; ignoring supplied reason."
                )
            )
        }

        if cap.sandboxApplicability == "sandbox-only" && !sandbox {
            let entName = cap.entitlementKey ?? cap.id
            var msg = "Capability '\(cap.id)' uses App Sandbox entitlement '\(entName)', which is not applicable when App Sandbox is disabled (sandbox=false). Enable App Sandbox or omit this sandbox-only capability."
            if let infoKey = cap.infoPlistKey {
                msg += " For an unsandboxed app, only '\(infoKey)' in Info.plist is needed for TCC."
            }
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "unsupported-profile",
                    message: msg
                )
            )
        }

        return (cap, diagnostics)
    }

    // MARK: - Subcommand: add

    private static func runAdd(args: [String], action: String) throws -> Int32 {
        let removing = action == "remove"
        let syncing = action == "sync-disclosures"
        var disclosureUpdated = false
        var rootPath: String?
        var id: String?
        var reason: String?
        var distribution = ""
        var explicitSandbox: Bool?
        var replaceConflict = false
        var format: OutputFormat = .text
        var catalogPath: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--root":
                rootPath = try nextValue(args, index: &i, flag: "--root")
            case "--id":
                id = try nextValue(args, index: &i, flag: "--id")
            case "--reason":
                reason = try nextValue(args, index: &i, flag: "--reason")
            case "--distribution":
                distribution = try nextValue(args, index: &i, flag: "--distribution")
            case "--sandbox":
                explicitSandbox = try parseBoolFlag(nextValue(args, index: &i, flag: "--sandbox"), flag: "--sandbox")
            case "--replace-conflict":
                replaceConflict = true
            case "--format":
                format = try parseFormat(nextValue(args, index: &i, flag: "--format"))
            case "--json":
                format = .json
            case "--catalog":
                catalogPath = try nextValue(args, index: &i, flag: "--catalog")
            case "-h", "--help":
                writeStdout("Usage: privacy_tool.swift add --root <dir> --id <slug> [--reason <text>] [--distribution direct|appstore] [--sandbox true|false] [--replace-conflict] [--format text|json]\n")
                return 0
            default:
                throw PrivacyToolError.usage("Unknown argument '\(arg)' for 'add'.")
            }
            i += 1
        }

        guard let root = rootPath, !root.isEmpty else {
            throw PrivacyToolError.usage("Missing required '--root <dir>' for 'add'.")
        }
        let slug = id ?? ""
        guard syncing ? id == nil : !slug.isEmpty,
              action == "add" || (reason == nil && !replaceConflict) else {
            throw PrivacyToolError.usage(usageText)
        }

        let catalog = try loadCatalog(atPath: catalogPath)
        let infoPath = (root as NSString).appendingPathComponent("Resources/Info.plist")
        let entPath = (root as NSString).appendingPathComponent("Resources/Entitlements.plist")

        let docPath = (root as NSString).appendingPathComponent("PRIVACY.md")
        var diagnostics: [Diagnostic] = []

        func emitAddResult(
            cap: CapabilityEntry?,
            sandbox: Bool,
            infoUpdated: Bool,
            entUpdated: Bool,
            replacedKeys: [String]
        ) throws -> Int32 {
            let (status, exitCode) = summarizeStatus(diagnostics)
            let resp = AddCapabilityResponse(
                schemaVersion: 1,
                command: syncing ? action : "\(action)-capability",
                status: status,
                exitCode: exitCode,
                root: root,
                capability: cap,
                distribution: distribution,
                sandbox: sandbox,
                infoPlistUpdated: infoUpdated,
                entitlementsPlistUpdated: entUpdated,
                replacedKeys: replacedKeys,
                privacyDisclosureUpdated: disclosureUpdated,
                diagnostics: diagnostics
            )
            switch format {
            case .json:
                try writeJSON(resp)
            case .text:
                if status != "error" {
                    if let cap, !removing {
                        if let key = cap.infoPlistKey { writeStdout("==> Info.plist: set \(key)\n") }
                        if let key = cap.entitlementKey { writeStdout("==> Entitlements.plist: set \(key) = true\n") }
                    }
                    for removed in replacedKeys { writeStdout("==> Removed \(removed)\n") }
                    if disclosureUpdated { writeStdout("==> Updated generated permissions in PRIVACY.md\n") }
                    for d in diagnostics {
                        writeStdout("\(d.severity.uppercased()) [\(d.code)]: \(d.message)\n")
                    }
                    writeStdout("==> Review with: git diff Resources/ PRIVACY.md\n")
                } else {
                    for d in diagnostics {
                        if d.severity == "error" {
                            writeStderr("ERROR [\(d.code)]: \(d.message)\n")
                        } else {
                            writeStdout("\(d.severity.uppercased()) [\(d.code)]: \(d.message)\n")
                        }
                    }
                }
            }
            return exitCode
        }

        // Step 1: Preflight BOTH plists before mutating either.
        var infoDict: [String: Any]
        var entDict: [String: Any]
        var infoOriginalData: Data
        var entOriginalData: Data
        do {
            try assertRegularFile(atPath: infoPath, label: "Resources/Info.plist")
            (infoDict, infoOriginalData) = try loadPlistDictionary(atPath: infoPath, rejectComments: false)
        } catch {
            diagnostics.append(Diagnostic(severity: "error", code: "invalid-info-plist", message: "\(error)", path: infoPath))
            return try emitAddResult(cap: nil, sandbox: explicitSandbox ?? true, infoUpdated: false, entUpdated: false, replacedKeys: [])
        }

        do {
            try assertRegularFile(atPath: entPath, label: "Resources/Entitlements.plist")
            (entDict, entOriginalData) = try loadPlistDictionary(atPath: entPath, rejectComments: true)
        } catch {
            diagnostics.append(Diagnostic(severity: "error", code: "invalid-entitlements-plist", message: "\(error)", path: entPath))
            return try emitAddResult(cap: nil, sandbox: explicitSandbox ?? true, infoUpdated: false, entUpdated: false, replacedKeys: [])
        }

        // Determine effective sandbox posture from explicit flag or Entitlements.plist.
        let plistSandbox = entDict["com.apple.security.app-sandbox"].flatMap(exactBool(from:)) ?? false
        let effectiveSandbox = plistSandbox
        let profile = infoDict["AppleFactoryDistribution"] as? String
        if distribution.isEmpty { distribution = profile ?? "direct" }
        if (profile != nil && profile != distribution)
            || (explicitSandbox != nil && explicitSandbox != plistSandbox)
            || (infoDict["AppleFactorySandbox"] != nil && infoDict["AppleFactorySandbox"].flatMap(exactBool(from:)) != plistSandbox) {
            diagnostics.append(Diagnostic(severity: "error", code: "profile-mismatch",
                message: "Match distribution and sandbox flags to Resources/Info.plist and Entitlements.plist."))
            return try emitAddResult(cap: nil, sandbox: effectiveSandbox, infoUpdated: false, entUpdated: false, replacedKeys: [])
        }

        if syncing {
            do {
                let change = try disclosureChange(path: docPath, info: infoDict, entitlements: entDict, catalog: catalog)
                guard let change else {
                    throw PrivacyToolError.validation("PRIVACY.md has no generated permissions section. Review custom disclosures manually.")
                }
                try change.commit()
                disclosureUpdated = change.hasChanges
            } catch {
                diagnostics.append(Diagnostic(severity: "error", code: "privacy-disclosure-sync-failed", message: "\(error)"))
            }
            return try emitAddResult(cap: nil, sandbox: effectiveSandbox, infoUpdated: false, entUpdated: false, replacedKeys: [])
        }

        let (maybeCap, valDiags) = validateCapability(
            slug: slug,
            reason: reason,
            distribution: distribution,
            sandbox: effectiveSandbox,
            catalog: catalog
        )
        diagnostics += valDiags.filter { !removing || !["missing-reason", "unsupported-profile"].contains($0.code) }
        guard let cap = maybeCap, !diagnostics.contains(where: { $0.severity == "error" }) else {
            return try emitAddResult(cap: maybeCap, sandbox: effectiveSandbox, infoUpdated: false, entUpdated: false, replacedKeys: [])
        }

        // Step 2: Check conflictGroup against existing Info.plist & Entitlements.plist.
        var newInfoDict = infoDict
        var newEntDict = entDict
        var replacedKeys: [String] = []
        var conflictErrors: [Diagnostic] = []

        if !removing, let group = cap.conflictGroup {
            let peers = catalog.capabilities.filter { $0.conflictGroup == group && $0.id != cap.id }
            for peer in peers {
                var peerConflicts = false
                if let peerInfoKey = peer.infoPlistKey, peerInfoKey != cap.infoPlistKey, newInfoDict[peerInfoKey] != nil {
                    peerConflicts = true
                }
                if let peerEntKey = peer.entitlementKey, peerEntKey != cap.entitlementKey,
                   newEntDict[peerEntKey].flatMap(exactBool(from:)) == true {
                    peerConflicts = true
                }

                if peerConflicts {
                    if !replaceConflict {
                        conflictErrors.append(
                            Diagnostic(
                                severity: "error",
                                code: "conflicting-capability",
                                message: "Capability '\(cap.id)' conflicts with existing '\(peer.id)' in group '\(group)'. Re-run with --replace-conflict to replace '\(peer.id)' with '\(cap.id)'."
                            )
                        )
                    } else {
                        if let peerInfoKey = peer.infoPlistKey, peerInfoKey != cap.infoPlistKey, newInfoDict[peerInfoKey] != nil {
                            newInfoDict.removeValue(forKey: peerInfoKey)
                            replacedKeys.append("Info.plist:\(peerInfoKey)")
                        }
                        if let peerEntKey = peer.entitlementKey, peerEntKey != cap.entitlementKey,
                           newEntDict[peerEntKey] != nil {
                            newEntDict.removeValue(forKey: peerEntKey)
                            replacedKeys.append("Entitlements.plist:\(peerEntKey)")
                        }
                    }
                }
            }
        }

        // Also check deprecated legacy calendar/reminder keys when adding modern EventKit capabilities.
        if !removing, cap.conflictGroup == "calendars", newInfoDict["NSCalendarsUsageDescription"] != nil {
            if !replaceConflict {
                conflictErrors.append(
                    Diagnostic(
                        severity: "error",
                        code: "conflicting-legacy-key",
                        message: "Legacy key 'NSCalendarsUsageDescription' is present in Info.plist. Re-run with --replace-conflict to replace it with '\(cap.infoPlistKey ?? cap.id)'."
                    )
                )
            } else {
                newInfoDict.removeValue(forKey: "NSCalendarsUsageDescription")
                replacedKeys.append("Info.plist:NSCalendarsUsageDescription")
            }
        }
        if !removing, cap.id == "reminders", newInfoDict["NSRemindersUsageDescription"] != nil {
            if !replaceConflict {
                conflictErrors.append(
                    Diagnostic(
                        severity: "error",
                        code: "conflicting-legacy-key",
                        message: "Legacy key 'NSRemindersUsageDescription' is present in Info.plist. Re-run with --replace-conflict to replace it with 'NSRemindersFullAccessUsageDescription'."
                    )
                )
            } else {
                newInfoDict.removeValue(forKey: "NSRemindersUsageDescription")
                replacedKeys.append("Info.plist:NSRemindersUsageDescription")
            }
        }

        if !conflictErrors.isEmpty {
            diagnostics.append(contentsOf: conflictErrors)
            return try emitAddResult(cap: cap, sandbox: effectiveSandbox, infoUpdated: false, entUpdated: false, replacedKeys: [])
        }

        if removing {
            if let key = cap.infoPlistKey, newInfoDict.removeValue(forKey: key) != nil {
                replacedKeys.append("Info.plist:\(key)")
            }
            // Microphone and system audio, and EventKit permissions, share entitlements.
            if let key = cap.entitlementKey,
               !catalog.capabilities.contains(where: { peer in
                   peer.id != cap.id && peer.entitlementKey == key
                       && peer.infoPlistKey.map { newInfoDict[$0] != nil } == true
               }), newEntDict.removeValue(forKey: key) != nil {
                replacedKeys.append("Entitlements.plist:\(key)")
            }
        } else {
            if let key = cap.infoPlistKey, let reason { newInfoDict[key] = reason }
            if let key = cap.entitlementKey { newEntDict[key] = true }
        }
        let infoNeedsWrite = (!removing && cap.infoPlistKey != nil) || replacedKeys.contains { $0.hasPrefix("Info.plist:") }
        let entNeedsWrite = (!removing && cap.entitlementKey != nil) || replacedKeys.contains { $0.hasPrefix("Entitlements.plist:") }

        do {
            let disclosure = try disclosureChange(path: docPath, info: newInfoDict, entitlements: newEntDict, catalog: catalog)
            if disclosure != nil,
               try disclosureChange(path: docPath, info: infoDict, entitlements: entDict, catalog: catalog)?.hasChanges == true {
                throw PrivacyToolError.validation("Review PRIVACY.md, preserve manual edits outside the markers, then run Scripts/add-permission.sh --sync-disclosures.")
            }
            if disclosure == nil {
                diagnostics.append(Diagnostic(severity: "warn", code: "manual-privacy-disclosure",
                    message: "Review PRIVACY.md manually. No generated permissions section was found."))
            }
            try transactionalDualPlistCommit(
                infoPath: infoPath,
                infoOriginalData: infoOriginalData,
                newInfoDict: infoNeedsWrite ? newInfoDict : nil,
                entPath: entPath,
                entOriginalData: entOriginalData,
                newEntDict: entNeedsWrite ? newEntDict : nil,
                expectedInfoKey: cap.infoPlistKey,
                expectedInfoValue: cap.infoPlistKey != nil ? reason : nil,
                expectedEntKey: removing ? nil : cap.entitlementKey,
                removedKeys: replacedKeys,
                disclosure: disclosure
            )
            disclosureUpdated = disclosure?.hasChanges == true
        } catch {
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "transactional-write-failed",
                    message: "Failed to update plists atomically (changes rolled back): \(error)"
                )
            )
            return try emitAddResult(cap: cap, sandbox: effectiveSandbox, infoUpdated: false, entUpdated: false, replacedKeys: [])
        }

        return try emitAddResult(
            cap: cap,
            sandbox: effectiveSandbox,
            infoUpdated: infoNeedsWrite,
            entUpdated: entNeedsWrite,
            replacedKeys: replacedKeys
        )
    }

    private static func transactionalDualPlistCommit(
        infoPath: String,
        infoOriginalData: Data,
        newInfoDict: [String: Any]?,
        entPath: String,
        entOriginalData: Data,
        newEntDict: [String: Any]?,
        expectedInfoKey: String?,
        expectedInfoValue: String?,
        expectedEntKey: String?,
        removedKeys: [String],
        disclosure: DisclosureChange?
    ) throws {
        var tempFiles: [String] = []
        defer {
            for path in tempFiles {
                unlink(path)
            }
        }

        let infoMode = fileMode(atPath: infoPath)
        let entMode = fileMode(atPath: entPath)

        var stagedInfoTemp: String?
        var infoBackupTemp: String?
        if let dict = newInfoDict {
            let serialized = try serializeXMLPlist(dict, path: infoPath)
            let temp = try writeAndSyncTempFile(nextTo: infoPath, data: serialized, mode: infoMode)
            tempFiles.append(temp)
            _ = try loadPlistDictionary(atPath: temp, rejectComments: false)
            stagedInfoTemp = temp

            let backup = try writeAndSyncTempFile(nextTo: infoPath, data: infoOriginalData, mode: infoMode)
            tempFiles.append(backup)
            infoBackupTemp = backup
        }

        var stagedEntTemp: String?
        var entBackupTemp: String?
        if let dict = newEntDict {
            let serialized = try serializeXMLPlist(dict, path: entPath)
            let temp = try writeAndSyncTempFile(nextTo: entPath, data: serialized, mode: entMode)
            tempFiles.append(temp)
            _ = try loadPlistDictionary(atPath: temp, rejectComments: true)
            stagedEntTemp = temp

            let backup = try writeAndSyncTempFile(nextTo: entPath, data: entOriginalData, mode: entMode)
            tempFiles.append(backup)
            entBackupTemp = backup
        }

        var infoSwapped = false
        var entSwapped = false

        func rollback() {
            if infoSwapped, let backup = infoBackupTemp {
                if Darwin.rename(backup, infoPath) == 0 {
                    tempFiles.removeAll { $0 == backup }
                }
            }
            if entSwapped, let backup = entBackupTemp {
                if Darwin.rename(backup, entPath) == 0 {
                    tempFiles.removeAll { $0 == backup }
                }
            }
        }

        do {
            if let temp = stagedInfoTemp {
                if Darwin.rename(temp, infoPath) != 0 {
                    throw PrivacyToolError.io("Failed to replace \(infoPath): \(String(cString: strerror(errno)))")
                }
                tempFiles.removeAll { $0 == temp }
                infoSwapped = true
            }

            // Fault injection hook for transactional rollback verification in automated tests.
            if ProcessInfo.processInfo.environment["PRIVACY_TOOL_FAIL_ON_SECOND_WRITE"] == "1" {
                throw PrivacyToolError.io("Simulated second plist write failure (PRIVACY_TOOL_FAIL_ON_SECOND_WRITE=1).")
            }

            if let temp = stagedEntTemp {
                if Darwin.rename(temp, entPath) != 0 {
                    throw PrivacyToolError.io("Failed to replace \(entPath): \(String(cString: strerror(errno)))")
                }
                tempFiles.removeAll { $0 == temp }
                entSwapped = true
            }

            // Read-back verification of both plists from disk.
            let (verifiedInfo, _) = try loadPlistDictionary(atPath: infoPath, rejectComments: false)
            let (verifiedEnt, _) = try loadPlistDictionary(atPath: entPath, rejectComments: true)

            if let key = expectedInfoKey, let expected = expectedInfoValue {
                guard let actual = verifiedInfo[key] as? String, actual == expected else {
                    throw PrivacyToolError.validation("Read-back verification failed for Info.plist key '\(key)'.")
                }
            }
            if let key = expectedEntKey {
                guard verifiedEnt[key].flatMap(exactBool(from:)) == true else {
                    throw PrivacyToolError.validation("Read-back verification failed for Entitlements.plist key '\(key)'.")
                }
            }
            for removed in removedKeys {
                if removed.hasPrefix("Info.plist:") {
                    let k = String(removed.dropFirst("Info.plist:".count))
                    if verifiedInfo[k] != nil {
                        throw PrivacyToolError.validation("Read-back verification failed: removed Info.plist key '\(k)' still present.")
                    }
                } else if removed.hasPrefix("Entitlements.plist:") {
                    let k = String(removed.dropFirst("Entitlements.plist:".count))
                    if verifiedEnt[k] != nil {
                        throw PrivacyToolError.validation("Read-back verification failed: removed Entitlements.plist key '\(k)' still present.")
                    }
                }
            }
            // Publish the disclosure last so a failed rename still rolls back both plists.
            try disclosure?.commit()
        } catch {
            rollback()
            throw error
        }
    }

    private struct DisclosureChange {
        let path: String
        let original: String
        let updated: String

        var hasChanges: Bool { original != updated }

        func commit() throws {
            guard hasChanges else { return }
            let temp = try writeAndSyncTempFile(nextTo: path, data: Data(updated.utf8), mode: fileMode(atPath: path))
            defer { unlink(temp) }
            try assertRegularFile(atPath: path, label: "PRIVACY.md")
            guard try Data(contentsOf: URL(fileURLWithPath: path)) == Data(original.utf8) else {
                throw PrivacyToolError.validation("PRIVACY.md changed during the update. Review edits and retry.")
            }
            guard Darwin.rename(temp, path) == 0 else {
                throw PrivacyToolError.io("Cannot update PRIVACY.md. Check directory permissions.")
            }
        }
    }

    private static func disclosureChange(
        path: String, info: [String: Any], entitlements: [String: Any], catalog: CapabilityCatalog
    ) throws -> DisclosureChange? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        try assertRegularFile(atPath: path, label: "PRIVACY.md")
        let original = try String(contentsOfFile: path, encoding: .utf8)
        let start = "<!-- BEGIN GENERATED PERMISSIONS -->"
        let end = "<!-- END GENERATED PERMISSIONS -->"
        guard original.contains(start) || original.contains(end) else { return nil }
        guard let opening = original.range(of: start), let closing = original.range(of: end),
              opening.upperBound <= closing.lowerBound,
              original.range(of: start, options: .backwards) == opening,
              original.range(of: end, options: .backwards) == closing else {
            throw PrivacyToolError.validation("Restore one matching pair of generated permissions markers in PRIVACY.md.")
        }

        let permissions = catalog.capabilities.sorted { $0.id < $1.id }.compactMap { cap -> String? in
            if let key = cap.infoPlistKey {
                guard let reason = info[key] as? String else { return nil }
                let purpose = reason.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                    .components(separatedBy: .newlines).joined(separator: " ")
                return "- `\(cap.id)` — \(purpose)"
            }
            guard let key = cap.entitlementKey, entitlements[key].flatMap(exactBool(from:)) == true else { return nil }
            return "- `\(cap.id)`"
        }
        var network: [String] = []
        if entitlements["com.apple.security.network.client"].flatMap(exactBool(from:)) == true {
            network.append("The network client entitlement permits outgoing connections.")
        }
        if entitlements["com.apple.security.network.server"].flatMap(exactBool(from:)) == true {
            network.append("The network server entitlement permits incoming connections.")
        }
        let summary = network.isEmpty ? "No network entitlements are enabled." : network.joined(separator: " ")
        let list = permissions.isEmpty ? "No catalog permissions are configured." : permissions.joined(separator: "\n")
        var updated = original
        updated.replaceSubrange(opening.upperBound..<closing.lowerBound, with: "\n\(summary)\n\n\(list)\n")
        return DisclosureChange(path: path, original: original, updated: updated)
    }

    // MARK: - Subcommand: audit

    private static func runAudit(args: [String]) throws -> Int32 {
        var rootPath: String?
        var appPath: String?
        var explicitManifestPath: String?
        var format: OutputFormat = .text
        var catalogPath: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--root":
                rootPath = try nextValue(args, index: &i, flag: "--root")
            case "--app":
                appPath = try nextValue(args, index: &i, flag: "--app")
            case "--privacy-manifest":
                explicitManifestPath = try nextValue(args, index: &i, flag: "--privacy-manifest")
            case "--format":
                format = try parseFormat(nextValue(args, index: &i, flag: "--format"))
            case "--json":
                format = .json
            case "--catalog":
                catalogPath = try nextValue(args, index: &i, flag: "--catalog")
            case "-h", "--help":
                writeStdout("Usage: privacy_tool.swift audit --root <dir> [--app <path/to/App.app>] [--privacy-manifest <path>] [--format text|json]\n")
                return 0
            default:
                throw PrivacyToolError.usage("Unknown argument '\(arg)' for 'audit'.")
            }
            i += 1
        }

        guard let root = rootPath, !root.isEmpty else {
            throw PrivacyToolError.usage("Missing required '--root <dir>' for 'audit'.")
        }

        let catalog = try loadCatalog(atPath: catalogPath)
        let infoPath = (root as NSString).appendingPathComponent("Resources/Info.plist")
        let entPath = (root as NSString).appendingPathComponent("Resources/Entitlements.plist")
        let privacyDocPath = (root as NSString).appendingPathComponent("PRIVACY.md")

        var diagnostics: [Diagnostic] = []
        var humanReview: [String] = []

        var infoDict: [String: Any] = [:]
        var entDict: [String: Any] = [:]

        // 1. Validate Info.plist and Entitlements.plist.
        do {
            try assertRegularFile(atPath: infoPath, label: "Resources/Info.plist")
            (infoDict, _) = try loadPlistDictionary(atPath: infoPath, rejectComments: false)
        } catch {
            diagnostics.append(Diagnostic(severity: "error", code: "invalid-info-plist", message: "\(error)", path: infoPath))
        }

        do {
            try assertRegularFile(atPath: entPath, label: "Resources/Entitlements.plist")
            (entDict, _) = try loadPlistDictionary(atPath: entPath, rejectComments: true)
        } catch {
            diagnostics.append(Diagnostic(severity: "error", code: "invalid-entitlements-plist", message: "\(error)", path: entPath))
        }

        // 2. Extract entitlements and usage descriptions.
        var entitlementsMap: [String: Bool] = [:]
        for (key, value) in entDict {
            if let b = exactBool(from: value) {
                entitlementsMap[key] = b
            }
        }
        let sandboxEnabled = entitlementsMap["com.apple.security.app-sandbox"] == true
        let osEnforcementSummary: String
        if sandboxEnabled {
            osEnforcementSummary = "App Sandbox is enabled (com.apple.security.app-sandbox = true). macOS enforces container isolation and blocks outbound networking, user files, and protected hardware unless explicitly entitled."
        } else {
            osEnforcementSummary = "App Sandbox is disabled (com.apple.security.app-sandbox is false or absent). macOS does not enforce sandbox container or network/file entitlements; privacy boundaries rely on Hardened Runtime, TCC prompts, and app code behavior."
            diagnostics.append(
                Diagnostic(
                    severity: "warn",
                    code: "sandbox-disabled",
                    message: "App Sandbox is disabled. Valid only for deliberate unsandboxed direct-distribution utilities; App Store requires App Sandbox.",
                    path: entPath
                )
            )
            humanReview.append("App Sandbox is disabled: review app source code directly to verify offline/file-access behavior, because macOS sandboxd does not block outbound connections or filesystem access.")
        }

        var usageDescriptions: [String: String] = [:]
        for (key, value) in infoDict where key.hasSuffix("UsageDescription") {
            if let str = value as? String {
                usageDescriptions[key] = str
            } else {
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "invalid-usage-description-type",
                        message: "Info.plist key '\(key)' must be a string.",
                        path: infoPath
                    )
                )
            }
        }

        // 3. Cross-check entitlements vs usage descriptions, placeholders, conflicts, and network posture.
        let enabledEntitlements = Set(entitlementsMap.compactMap { $0.value ? $0.key : nil })

        // Check every usage description for empty/placeholder/deprecated/iOS-only keys.
        for key in usageDescriptions.keys.sorted() {
            let value = usageDescriptions[key] ?? ""
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "empty-usage-description",
                        message: "Info.plist key '\(key)' is empty. Provide a plain-language reason explaining why the app needs access.",
                        path: infoPath
                    )
                )
            } else if isPlaceholderReason(trimmed) {
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "placeholder-usage-description",
                        message: "Info.plist key '\(key)' contains placeholder text ('\(trimmed)'). Replace with an honest user-facing explanation.",
                        path: infoPath
                    )
                )
            }

            if let depMsg = deprecatedUsageKeys[key] {
                diagnostics.append(
                    Diagnostic(severity: "warn", code: "deprecated-usage-description", message: "\(key): \(depMsg)", path: infoPath)
                )
            }
            if iosOnlyLocationKeys.contains(key) && usageDescriptions["NSLocationUsageDescription"] == nil {
                diagnostics.append(
                    Diagnostic(
                        severity: "warn",
                        code: "ios-only-location-key",
                        message: "'\(key)' is an iOS-oriented key; macOS uses 'NSLocationUsageDescription'.",
                        path: infoPath
                    )
                )
            }

            // If catalog maps this Info.plist key to a required entitlement, ensure it is enabled.
            if let cap = catalog.capabilities.first(where: { $0.infoPlistKey == key }),
               let reqEnt = cap.entitlementKey {
                let entRequired = (cap.sandboxApplicability == "both") || (cap.sandboxApplicability == "sandbox-only" && sandboxEnabled)
                if entRequired && !enabledEntitlements.contains(reqEnt) {
                    diagnostics.append(
                        Diagnostic(
                            severity: "error",
                            code: "missing-entitlement-for-usage-description",
                            message: "Info.plist declares '\(key)' (\(cap.id)) without matching entitlement '\(reqEnt)' in Entitlements.plist.",
                            path: entPath
                        )
                    )
                }
            }
        }

        // Check every enabled cataloged entitlement that requires a usage description.
        let entitlementsByKey = Dictionary(grouping: catalog.capabilities.filter { $0.entitlementKey != nil }, by: { $0.entitlementKey! })
        for entKey in enabledEntitlements.sorted() {
            guard let caps = entitlementsByKey[entKey] else { continue }

            // Warn if sandbox-only entitlement is present while sandbox is disabled.
            if !sandboxEnabled && caps.allSatisfy({ $0.sandboxApplicability == "sandbox-only" }) {
                diagnostics.append(
                    Diagnostic(
                        severity: "warn",
                        code: "sandbox-only-entitlement-without-sandbox",
                        message: "Entitlement '\(entKey)' only applies under App Sandbox, which is currently disabled.",
                        path: entPath
                    )
                )
            }

            // Require at least one matching NS*UsageDescription when all capabilities sharing this entitlement require a reason.
            let expectedInfoKeys = caps.compactMap(\.infoPlistKey)
            if !expectedInfoKeys.isEmpty && caps.allSatisfy(\.requiresReason) {
                let hasAny = expectedInfoKeys.contains { usageDescriptions[$0] != nil }
                if !hasAny {
                    diagnostics.append(
                        Diagnostic(
                            severity: "error",
                            code: "missing-usage-description",
                            message: "Entitlement '\(entKey)' requires a matching usage description in Info.plist (\(expectedInfoKeys.joined(separator: " or "))).",
                            path: infoPath
                        )
                    )
                }
            }
        }

        // Check conflictGroups for conflicting simultaneous access levels.
        let groupedCaps = Dictionary(grouping: catalog.capabilities.filter { $0.conflictGroup != nil }, by: { $0.conflictGroup! })
        for group in groupedCaps.keys.sorted() {
            let members = groupedCaps[group] ?? []
            var activeMembers: [CapabilityEntry] = []
            for m in members {
                if let infoKey = m.infoPlistKey {
                    if usageDescriptions[infoKey] != nil {
                        activeMembers.append(m)
                    }
                } else if let entKey = m.entitlementKey {
                    if enabledEntitlements.contains(entKey) {
                        activeMembers.append(m)
                    }
                }
            }
            if activeMembers.count > 1 {
                let names = activeMembers.map(\.id).joined(separator: ", ")
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "conflicting-access-levels",
                        message: "Conflicting access levels enabled in group '\(group)': \(names). Keep only the least-privilege level required."
                    )
                )
            }
        }

        // Check network entitlements & PRIVACY.md consistency.
        let hasNetworkClient = enabledEntitlements.contains("com.apple.security.network.client")
        let hasNetworkServer = enabledEntitlements.contains("com.apple.security.network.server")
        do {
            if let change = try disclosureChange(path: privacyDocPath, info: infoDict, entitlements: entDict, catalog: catalog) {
                if change.hasChanges {
                    diagnostics.append(Diagnostic(
                        severity: "error", code: "privacy-disclosure-drift",
                        message: "Generated permissions differ from the plists. Review PRIVACY.md and move custom edits outside the markers, then run Scripts/add-permission.sh --sync-disclosures.",
                        path: privacyDocPath
                    ))
                }
            } else if !usageDescriptions.isEmpty || !enabledEntitlements.isSubset(of: ["com.apple.security.app-sandbox"]) {
                humanReview.append("Review custom PRIVACY.md against enabled entitlements and usage descriptions. No generated permissions section was found.")
                if let doc = try? String(contentsOfFile: privacyDocPath, encoding: .utf8),
                   (!usageDescriptions.isEmpty && doc.contains("**System permissions:** None configured"))
                    || ((hasNetworkClient || hasNetworkServer) && doc.contains("**Network access:** None.")) {
                    diagnostics.append(Diagnostic(severity: "warn", code: "legacy-privacy-disclosure",
                        message: "Review older default claims in PRIVACY.md against configured permissions and networking.",
                        path: privacyDocPath))
                }
            }
        } catch {
            diagnostics.append(Diagnostic(severity: "error", code: "invalid-privacy-disclosure",
                message: "\(error)", path: privacyDocPath))
        }
        if !FileManager.default.fileExists(atPath: privacyDocPath) {
            diagnostics.append(
                Diagnostic(
                    severity: "warn",
                    code: "missing-privacy-md",
                    message: "PRIVACY.md not found at project root. Document data access, storage, retention, deletion, and permissions.",
                    path: privacyDocPath
                )
            )
        }
        if hasNetworkClient || hasNetworkServer {
            diagnostics.append(
                Diagnostic(
                    severity: "warn",
                    code: "network-entitlement-enabled",
                    message: "Network entitlement is enabled; this crosses AppleFactory's offline-by-default posture and must be explicitly disclosed in PRIVACY.md.",
                    path: entPath
                )
            )
            humanReview.append("Network entitlement enabled: verify PRIVACY.md accurately discloses all endpoints, payloads, retention, and opt-out controls.")
        }

        // 4. Scan Sources/ for required-reason APIs and validate PrivacyInfo.xcprivacy if present/supplied.
        let detectedAPIs = scanSourcesForRequiredReasonAPIs(root: root)
        let defaultManifestPath = (root as NSString).appendingPathComponent("Resources/PrivacyInfo.xcprivacy")
        let resolvedManifestPath: String?
        if let explicit = explicitManifestPath {
            resolvedManifestPath = explicit
        } else if FileManager.default.fileExists(atPath: defaultManifestPath) {
            resolvedManifestPath = defaultManifestPath
        } else {
            resolvedManifestPath = nil
        }

        let manifestAudit = auditPrivacyManifest(
            manifestPath: resolvedManifestPath,
            explicitlySupplied: explicitManifestPath != nil,
            detectedAPIs: detectedAPIs,
            diagnostics: &diagnostics,
            humanReview: &humanReview
        )

        // 5. Optional signed .app bundle inspection.
        var appAudit: AppBundleAudit?
        if let app = appPath {
            appAudit = auditAppBundle(
                appPath: app,
                expectedEntitlements: entitlementsMap,
                expectedUsageDescriptions: usageDescriptions,
                expectBundledPrivacyManifest: manifestAudit.present,
                diagnostics: &diagnostics
            )
        }

        humanReview.append("Static audit verifies plist structure, entitlements, and declared privacy metadata (OS enforcement), not runtime app behavior or legal/App Store review compliance.")

        let (status, exitCode) = summarizeStatus(diagnostics)
        let response = AuditResponse(
            schemaVersion: 1,
            command: "audit-privacy",
            status: status,
            exitCode: exitCode,
            sandboxEnabled: sandboxEnabled,
            osEnforcementSummary: osEnforcementSummary,
            entitlements: entitlementsMap,
            usageDescriptions: exitCode == 0 ? usageDescriptions : [:],
            privacyManifest: manifestAudit,
            appBundle: appAudit,
            diagnostics: diagnostics,
            humanReviewRequired: humanReview
        )

        switch format {
        case .json:
            try writeJSON(response)
        case .text:
            var lines: [String] = []
            lines.append("Privacy Audit: \(status.uppercased())")
            lines.append("  Sandbox (OS enforcement): \(sandboxEnabled ? "enabled" : "disabled")")
            let enabledList = enabledEntitlements.sorted()
            lines.append("  Enabled entitlements: \(enabledList.isEmpty ? "(none)" : enabledList.joined(separator: ", "))")
            let usageList = usageDescriptions.keys.sorted()
            lines.append("  Usage descriptions: \(usageList.isEmpty ? "(none)" : usageList.joined(separator: ", "))")
            lines.append("  PrivacyInfo.xcprivacy: \(manifestAudit.present ? (manifestAudit.path ?? "present") : "not present")")
            if let appAudit = appAudit {
                lines.append("  Signed app bundle: \(appAudit.path) (entitlementsMatch=\(appAudit.entitlementsMatch), usageDescriptionsMatch=\(appAudit.usageDescriptionsMatch))")
            }
            if !diagnostics.isEmpty {
                lines.append("")
                lines.append("Diagnostics:")
                for d in diagnostics {
                    let loc = d.path.map { " (\($0))" } ?? ""
                    lines.append("  [\(d.severity.uppercased())] \(d.code)\(loc): \(d.message)")
                }
            }
            if !humanReview.isEmpty {
                lines.append("")
                lines.append("Human review required:")
                for item in humanReview {
                    lines.append("  - \(item)")
                }
            }
            writeStdout(lines.joined(separator: "\n") + "\n")
        }

        return exitCode
    }

    // MARK: - Privacy Manifest & Source Scanning

    private static func scanSourcesForRequiredReasonAPIs(root: String) -> [String: [String]] {
        let sourcesDir = (root as NSString).appendingPathComponent("Sources")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourcesDir, isDirectory: &isDir), isDir.boolValue else {
            return [:]
        }

        let patterns: [(category: String, needles: [String])] = [
            ("NSPrivacyAccessedAPICategoryUserDefaults", ["UserDefaults", "@AppStorage", "NSUserDefaults"]),
            ("NSPrivacyAccessedAPICategoryFileTimestamp", [
                "fileModificationDate",
                "fileCreationDate",
                "contentModificationDateKey",
                "creationDateKey",
                "NSFileModificationDate",
                "NSFileCreationDate",
                "stat(",
                "lstat(",
                "fstat(",
            ]),
            ("NSPrivacyAccessedAPICategoryDiskSpace", [
                "volumeAvailableCapacity",
                "volumeTotalCapacity",
                "systemFreeSize",
                "systemSize",
                "statfs(",
                "statvfs(",
            ]),
            ("NSPrivacyAccessedAPICategorySystemBootTime", [
                "systemUptime",
                "mach_absolute_time",
                "mach_continuous_time",
                "CACurrentMediaTime",
            ]),
            ("NSPrivacyAccessedAPICategoryActiveKeyboards", [
                "activeInputModes",
                "TISCopyCurrentKeyboardInputSource",
            ]),
        ]

        var matches: [String: Set<String>] = [:]
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: sourcesDir),
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }

        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "swift" else { continue }
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  vals.isRegularFile == true, vals.isSymbolicLink != true else {
                continue
            }
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let codeOnly = stripLineComments(from: content)
            let relPath = relativePath(of: fileURL.path, under: root)
            for (category, needles) in patterns {
                if needles.contains(where: { codeOnly.contains($0) }) {
                    matches[category, default: []].insert(relPath)
                }
            }
        }

        var result: [String: [String]] = [:]
        for (k, v) in matches {
            result[k] = v.sorted()
        }
        return result
    }

    private static func stripLineComments(from source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                if let range = line.range(of: "//") {
                    return line[..<range.lowerBound]
                }
                return line
            }
            .joined(separator: "\n")
    }

    private static func auditPrivacyManifest(
        manifestPath: String?,
        explicitlySupplied: Bool,
        detectedAPIs: [String: [String]],
        diagnostics: inout [Diagnostic],
        humanReview: inout [String]
    ) -> PrivacyManifestAudit {
        guard let path = manifestPath else {
            if !detectedAPIs.isEmpty {
                let cats = detectedAPIs.keys.sorted().joined(separator: ", ")
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "detected-required-reason-apis-without-manifest",
                        message: "Detected potential required-reason API usage in Sources/ (\(cats)) with no Resources/PrivacyInfo.xcprivacy manifest."
                    )
                )
                humanReview.append("Sources/ references APIs in required-reason categories (\(cats)). If distributing on the App Store or shipping an SDK, add a truthful Resources/PrivacyInfo.xcprivacy after reviewing Apple's required-reason documentation.")
            }
            return PrivacyManifestAudit(
                present: false,
                path: nil,
                valid: nil,
                tracking: nil,
                trackingDomains: [],
                collectedDataTypeCount: 0,
                declaredAPICategories: [],
                detectedAPICategories: detectedAPIs,
                undeclaredAPICategories: detectedAPIs.keys.sorted(),
                unusedDeclaredAPICategories: []
            )
        }

        if !FileManager.default.fileExists(atPath: path) {
            if explicitlySupplied {
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "missing-privacy-manifest",
                        message: "Specified PrivacyInfo.xcprivacy not found at \(path).",
                        path: path
                    )
                )
            }
            return PrivacyManifestAudit(
                present: false,
                path: path,
                valid: false,
                tracking: nil,
                trackingDomains: [],
                collectedDataTypeCount: 0,
                declaredAPICategories: [],
                detectedAPICategories: detectedAPIs,
                undeclaredAPICategories: detectedAPIs.keys.sorted(),
                unusedDeclaredAPICategories: []
            )
        }

        let dict: [String: Any]
        do {
            try assertRegularFile(atPath: path, label: "PrivacyInfo.xcprivacy")
            (dict, _) = try loadPlistDictionary(atPath: path, rejectComments: false)
        } catch {
            diagnostics.append(
                Diagnostic(severity: "error", code: "invalid-privacy-manifest", message: "\(error)", path: path)
            )
            return PrivacyManifestAudit(
                present: true,
                path: path,
                valid: false,
                tracking: nil,
                trackingDomains: [],
                collectedDataTypeCount: 0,
                declaredAPICategories: [],
                detectedAPICategories: detectedAPIs,
                undeclaredAPICategories: detectedAPIs.keys.sorted(),
                unusedDeclaredAPICategories: []
            )
        }

        var manifestValid = true

        for key in dict.keys.sorted() where !allowedPrivacyManifestTopKeys.contains(key) {
            diagnostics.append(
                Diagnostic(
                    severity: "warn",
                    code: "unknown-privacy-manifest-key",
                    message: "Unexpected top-level key '\(key)' in PrivacyInfo.xcprivacy.",
                    path: path
                )
            )
        }

        var tracking: Bool?
        if let rawTracking = dict["NSPrivacyTracking"] {
            if let b = exactBool(from: rawTracking) {
                tracking = b
            } else {
                manifestValid = false
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "invalid-privacy-tracking-type",
                        message: "NSPrivacyTracking in PrivacyInfo.xcprivacy must be a boolean.",
                        path: path
                    )
                )
            }
        }

        var trackingDomains: [String] = []
        if let rawDomains = dict["NSPrivacyTrackingDomains"] {
            if let arr = rawDomains as? [String] {
                trackingDomains = arr
            } else {
                manifestValid = false
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "invalid-privacy-tracking-domains",
                        message: "NSPrivacyTrackingDomains in PrivacyInfo.xcprivacy must be an array of strings.",
                        path: path
                    )
                )
            }
        }

        if tracking == true && trackingDomains.isEmpty {
            diagnostics.append(
                Diagnostic(
                    severity: "warn",
                    code: "tracking-enabled-without-domains",
                    message: "NSPrivacyTracking is true, but NSPrivacyTrackingDomains is empty.",
                    path: path
                )
            )
        }

        var collectedCount = 0
        if let rawCollected = dict["NSPrivacyCollectedDataTypes"] {
            if let arr = rawCollected as? [[String: Any]] {
                collectedCount = arr.count
            } else {
                manifestValid = false
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "invalid-privacy-collected-data-types",
                        message: "NSPrivacyCollectedDataTypes in PrivacyInfo.xcprivacy must be an array of dictionaries.",
                        path: path
                    )
                )
            }
        }

        var declaredCategories = Set<String>()
        if let rawAPIs = dict["NSPrivacyAccessedAPITypes"] {
            guard let entries = rawAPIs as? [[String: Any]] else {
                manifestValid = false
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "invalid-privacy-accessed-api-types",
                        message: "NSPrivacyAccessedAPITypes in PrivacyInfo.xcprivacy must be an array of dictionaries.",
                        path: path
                    )
                )
                return PrivacyManifestAudit(
                    present: true,
                    path: path,
                    valid: false,
                    tracking: tracking,
                    trackingDomains: trackingDomains,
                    collectedDataTypeCount: collectedCount,
                    declaredAPICategories: [],
                    detectedAPICategories: detectedAPIs,
                    undeclaredAPICategories: detectedAPIs.keys.sorted(),
                    unusedDeclaredAPICategories: []
                )
            }

            for (idx, entry) in entries.enumerated() {
                guard let category = entry["NSPrivacyAccessedAPIType"] as? String, !category.isEmpty else {
                    manifestValid = false
                    diagnostics.append(
                        Diagnostic(
                            severity: "error",
                            code: "missing-api-category",
                            message: "NSPrivacyAccessedAPITypes[\(idx)] is missing string key 'NSPrivacyAccessedAPIType'.",
                            path: path
                        )
                    )
                    continue
                }

                guard let allowedReasons = requiredReasonAPIs[category] else {
                    manifestValid = false
                    diagnostics.append(
                        Diagnostic(
                            severity: "error",
                            code: "unknown-required-reason-category",
                            message: "Unknown required-reason API category in NSPrivacyAccessedAPITypes[\(idx)]. Valid categories: \(requiredReasonAPIs.keys.sorted().joined(separator: ", ")).",
                            path: path
                        )
                    )
                    continue
                }

                declaredCategories.insert(category)

                guard let reasons = entry["NSPrivacyAccessedAPITypeReasons"] as? [String], !reasons.isEmpty else {
                    manifestValid = false
                    diagnostics.append(
                        Diagnostic(
                            severity: "error",
                            code: "missing-required-reason-codes",
                            message: "Category '\(category)' in NSPrivacyAccessedAPITypes[\(idx)] must declare at least one reason code in NSPrivacyAccessedAPITypeReasons.",
                            path: path
                        )
                    )
                    continue
                }

                for reasonCode in reasons {
                    if !allowedReasons.contains(reasonCode) {
                        manifestValid = false
                        diagnostics.append(
                            Diagnostic(
                                severity: "error",
                                code: "invalid-required-reason-code",
                                message: "Invalid reason in NSPrivacyAccessedAPITypes[\(idx)]. Valid Apple reason codes for \(category): \(allowedReasons.sorted().joined(separator: ", ")).",
                                path: path
                            )
                        )
                    }
                }
            }
        }

        let detectedSet = Set(detectedAPIs.keys)
        let undeclared = detectedSet.subtracting(declaredCategories).sorted()
        let unusedDeclared = declaredCategories.subtracting(detectedSet).sorted()

        for cat in undeclared {
            let files = (detectedAPIs[cat] ?? []).joined(separator: ", ")
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "undeclared-required-reason-api",
                    message: "Sources/ uses APIs in '\(cat)' (\(files)), which is not declared in PrivacyInfo.xcprivacy. Review actual usage and add the truthful Apple reason code manually (this tool never invents reason codes).",
                    path: path
                )
            )
            humanReview.append("Inspect \(files) for '\(cat)' usage and declare only an accurate Apple reason code in PrivacyInfo.xcprivacy.")
        }

        for cat in unusedDeclared {
            diagnostics.append(
                Diagnostic(
                    severity: "warn",
                    code: "unused-declared-required-reason-api",
                    message: "PrivacyInfo.xcprivacy declares '\(cat)', but no direct usage was detected in Sources/. Confirm whether a dependency or indirect API requires it, or remove unused declarations.",
                    path: path
                )
            )
            humanReview.append("Verify whether declared required-reason category '\(cat)' is actually used by the app or a linked SDK.")
        }

        humanReview.append("PrivacyInfo.xcprivacy syntax and reason codes were validated, but human review is required to confirm every declared reason, collected data type, and third-party SDK manifest is truthful; validation does not guarantee App Store compliance.")

        return PrivacyManifestAudit(
            present: true,
            path: path,
            valid: manifestValid && undeclared.isEmpty,
            tracking: tracking,
            trackingDomains: trackingDomains,
            collectedDataTypeCount: collectedCount,
            declaredAPICategories: declaredCategories.sorted(),
            detectedAPICategories: detectedAPIs,
            undeclaredAPICategories: undeclared,
            unusedDeclaredAPICategories: unusedDeclared
        )
    }

    // MARK: - Signed App Bundle Inspection

    private static func auditAppBundle(
        appPath: String,
        expectedEntitlements: [String: Bool],
        expectedUsageDescriptions: [String: String],
        expectBundledPrivacyManifest: Bool,
        diagnostics: inout [Diagnostic]
    ) -> AppBundleAudit {
        let bundledInfoPath = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
        let bundledManifestPath = (appPath as NSString).appendingPathComponent("Contents/Resources/PrivacyInfo.xcprivacy")

        var signedMap: [String: Bool] = [:]
        var entitlementsMatch = false
        var usageMatch = false
        let manifestPresent = FileManager.default.fileExists(atPath: bundledManifestPath)

        guard FileManager.default.fileExists(atPath: appPath) else {
            diagnostics.append(
                Diagnostic(severity: "error", code: "missing-app-bundle", message: "App bundle not found at \(appPath).", path: appPath)
            )
            return AppBundleAudit(
                path: appPath,
                signedEntitlements: [:],
                entitlementsMatch: false,
                usageDescriptionsMatch: false,
                bundledPrivacyManifestPresent: false
            )
        }

        // Extract actual signed entitlements via codesign -d --entitlements :-
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-d", "--entitlements", ":-", appPath]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()

            if proc.terminationStatus != 0 {
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "codesign failed"
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "codesign-entitlements-failed",
                        message: "Failed to inspect signed entitlements for \(appPath): \(errText)",
                        path: appPath
                    )
                )
            } else {
                let trimmed = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !trimmed.isEmpty {
                    let raw = try PropertyListSerialization.propertyList(from: outData, options: [], format: nil)
                    if let dict = raw as? [String: Any] {
                        for (k, v) in dict {
                            if let b = exactBool(from: v) {
                                signedMap[k] = b
                            }
                        }
                    } else {
                        diagnostics.append(
                            Diagnostic(
                                severity: "error",
                                code: "invalid-signed-entitlements",
                                message: "Signed entitlements output from codesign is not a plist dictionary.",
                                path: appPath
                            )
                        )
                    }
                }

                // Compare Resources/Entitlements.plist vs signed entitlements.
                var mismatchReasons: [String] = []
                for (key, expectedVal) in expectedEntitlements.sorted(by: { $0.key < $1.key }) {
                    let actualVal = signedMap[key]
                    if actualVal != expectedVal {
                        mismatchReasons.append("\(key): expected \(expectedVal), signed has \(actualVal.map(String.init) ?? "absent")")
                    }
                }
                for (key, actualVal) in signedMap.sorted(by: { $0.key < $1.key }) {
                    if expectedEntitlements[key] == nil {
                        if key == "com.apple.security.get-task-allow" {
                            diagnostics.append(
                                Diagnostic(
                                    severity: "warn",
                                    code: "debug-entitlement-in-signed-app",
                                    message: "Signed app includes debug entitlement 'com.apple.security.get-task-allow' (do not ship this in release builds).",
                                    path: appPath
                                )
                            )
                        } else if actualVal {
                            mismatchReasons.append("\(key): unexpected extra signed entitlement (true)")
                        }
                    }
                }

                if mismatchReasons.isEmpty {
                    entitlementsMatch = true
                } else {
                    diagnostics.append(
                        Diagnostic(
                            severity: "error",
                            code: "signed-entitlements-mismatch",
                            message: "Signed app entitlements do not match Resources/Entitlements.plist: \(mismatchReasons.joined(separator: "; ")).",
                            path: appPath
                        )
                    )
                }
            }
        } catch {
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "codesign-execution-failed",
                    message: "Unable to execute codesign on \(appPath): \(error.localizedDescription)",
                    path: appPath
                )
            )
        }

        // Verify bundled Contents/Info.plist usage descriptions match Resources/Info.plist.
        if let (bundledInfo, _) = try? loadPlistDictionary(atPath: bundledInfoPath, rejectComments: false) {
            var bundledUsage: [String: String] = [:]
            for (k, v) in bundledInfo where k.hasSuffix("UsageDescription") {
                if let s = v as? String {
                    bundledUsage[k] = s
                }
            }
            if bundledUsage == expectedUsageDescriptions {
                usageMatch = true
            } else {
                diagnostics.append(
                    Diagnostic(
                        severity: "error",
                        code: "bundled-usage-descriptions-mismatch",
                        message: "Bundled Contents/Info.plist usage descriptions do not match Resources/Info.plist.",
                        path: bundledInfoPath
                    )
                )
            }
        } else {
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "missing-bundled-info-plist",
                    message: "Cannot read bundled Contents/Info.plist inside \(appPath).",
                    path: bundledInfoPath
                )
            )
        }

        if expectBundledPrivacyManifest && !manifestPresent {
            diagnostics.append(
                Diagnostic(
                    severity: "error",
                    code: "missing-bundled-privacy-manifest",
                    message: "Project has PrivacyInfo.xcprivacy, but \(bundledManifestPath) is missing from the app bundle.",
                    path: bundledManifestPath
                )
            )
        }

        return AppBundleAudit(
            path: appPath,
            signedEntitlements: signedMap,
            entitlementsMatch: entitlementsMatch,
            usageDescriptionsMatch: usageMatch,
            bundledPrivacyManifestPresent: manifestPresent
        )
    }

    // MARK: - Helpers

    private static func isPlaceholderReason(_ text: String) -> Bool {
        let lower = text.lowercased()
        let exactPlaceholders: Set<String> = [
            "todo", "tbd", "fixme", "placeholder", "reason", "description", "n/a", "none", "...",
        ]
        if exactPlaceholders.contains(lower) {
            return true
        }
        if lower.hasPrefix("todo:") || lower.hasPrefix("tbd:") || lower.hasPrefix("fixme:")
            || lower.contains("<reason>") || lower.contains("replace me") || lower.contains("insert reason") {
            return true
        }
        return false
    }

    private static func summarizeStatus(_ diagnostics: [Diagnostic]) -> (String, Int32) {
        if diagnostics.contains(where: { $0.severity == "error" }) {
            return ("error", 1)
        }
        if diagnostics.contains(where: { $0.severity == "warn" }) {
            return ("warn", 0)
        }
        return ("ok", 0)
    }

    private static func assertRegularFile(atPath path: String, label: String) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw PrivacyToolError.io("\(label) not found at \(path).")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw PrivacyToolError.validation("\(label) at \(path) must be a regular file, not a symlink.")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw PrivacyToolError.validation("\(label) at \(path) is not a regular file.")
        }
    }

    private static func loadPlistDictionary(atPath path: String, rejectComments: Bool) throws -> ([String: Any], Data) {
        let url = URL(fileURLWithPath: path)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PrivacyToolError.io("Cannot read plist at \(path): \(error.localizedDescription)")
        }
        if rejectComments && data.range(of: commentMarker) != nil {
            throw PrivacyToolError.validation(
                "\(path) contains an XML comment ('<!--'), which codesign rejects in entitlements."
            )
        }
        let raw: Any
        do {
            raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw PrivacyToolError.parse("Malformed plist at \(path): \(error.localizedDescription)")
        }
        guard let dict = raw as? [String: Any] else {
            throw PrivacyToolError.parse("Plist root at \(path) must be a dictionary.")
        }
        return (dict, data)
    }

    private static func serializeXMLPlist(_ dict: [String: Any], path: String) throws -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        } catch {
            throw PrivacyToolError.parse("Failed to serialize plist for \(path): \(error.localizedDescription)")
        }
    }

    private static func fileMode(atPath path: String) -> mode_t {
        var st = stat()
        if lstat(path, &st) == 0 {
            return st.st_mode & 0o777
        }
        return 0o644
    }

    private static func writeAndSyncTempFile(nextTo targetPath: String, data: Data, mode: mode_t) throws -> String {
        let targetURL = URL(fileURLWithPath: targetPath)
        let parentURL = targetURL.deletingLastPathComponent()
        let tempURL = parentURL.appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)")

        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY, mode)
        if fd < 0 {
            throw PrivacyToolError.io("Failed to create temp file near \(targetPath): \(String(cString: strerror(errno)))")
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
                        throw PrivacyToolError.io("Failed writing temp file \(tempURL.path): \(String(cString: strerror(errno)))")
                    }
                    written += n
                }
            }
            if fsync(fd) != 0 {
                throw PrivacyToolError.io("Failed to fsync temp file \(tempURL.path): \(String(cString: strerror(errno)))")
            }
            fdOpen = false
            if close(fd) != 0 {
                throw PrivacyToolError.io("Failed to close temp file \(tempURL.path): \(String(cString: strerror(errno)))")
            }
            return tempURL.path
        } catch {
            if fdOpen {
                _ = close(fd)
            }
            unlink(tempURL.path)
            throw error
        }
    }

    private static func relativePath(of fullPath: String, under root: String) -> String {
        let stdRoot = URL(fileURLWithPath: root).standardizedFileURL.path
        let stdFull = URL(fileURLWithPath: fullPath).standardizedFileURL.path
        if stdFull.hasPrefix(stdRoot + "/") {
            return String(stdFull.dropFirst(stdRoot.count + 1))
        }
        return stdFull
    }

    private static func exactBool(from value: Any) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func nextValue(_ args: [String], index: inout Int, flag: String) throws -> String {
        guard index + 1 < args.count else {
            throw PrivacyToolError.usage("Missing value for '\(flag)'.")
        }
        index += 1
        return args[index]
    }

    private static func parseFormat(_ raw: String) throws -> OutputFormat {
        guard let fmt = OutputFormat(rawValue: raw) else {
            throw PrivacyToolError.usage("Invalid format '\(raw)'. Expected 'text' or 'json'.")
        }
        return fmt
    }

    private static func parseBoolFlag(_ raw: String, flag: String) throws -> Bool {
        switch raw {
        case "true": return true
        case "false": return false
        default:
            throw PrivacyToolError.usage("Invalid boolean for '\(flag)': expected 'true' or 'false' (got '\(raw)').")
        }
    }

    private static func writeJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }

    private static func writeStdout(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    private static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}

PrivacyTool.main()
