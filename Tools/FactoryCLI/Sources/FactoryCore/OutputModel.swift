import Foundation

public enum DiagnosticSeverity: String, Codable, Sendable, Equatable {
    case info
    case warning
    case error
}

public struct Diagnostic: Codable, Sendable, Equatable {
    public let severity: DiagnosticSeverity
    public let code: String
    public let field: String?
    public let message: String

    public init(
        severity: DiagnosticSeverity,
        code: String,
        field: String? = nil,
        message: String
    ) {
        self.severity = severity
        self.code = code
        self.field = field
        self.message = message
    }
}

public struct CapabilityChange: Codable, Sendable, Equatable {
    public let id: String
    public let reasonPresent: Bool
    public let action: String

    public init(id: String, reasonPresent: Bool, action: String) {
        self.id = id
        self.reasonPresent = reasonPresent
        self.action = action
    }
}

public struct GenerationPlan: Codable, Sendable, Equatable {
    public let dryRun: Bool
    public let displayName: String
    public let moduleName: String
    public let bundleID: String
    public let category: String
    public let copyrightHolder: String
    public let distribution: String
    public let sandbox: Bool
    public let preset: String
    public let keepScaffolding: Bool
    public let repository: String?
    public let capabilities: [CapabilityChange]
    public let integrations: [String]
    public let filesToCreate: [String]
    public let filesToUpdate: [String]
    public let filesToRemove: [String]

    public init(
        dryRun: Bool,
        displayName: String,
        moduleName: String,
        bundleID: String,
        category: String,
        copyrightHolder: String,
        distribution: String,
        sandbox: Bool,
        preset: String,
        keepScaffolding: Bool,
        repository: String?,
        capabilities: [CapabilityChange],
        integrations: [String],
        filesToCreate: [String],
        filesToUpdate: [String],
        filesToRemove: [String]
    ) {
        self.dryRun = dryRun
        self.displayName = displayName
        self.moduleName = moduleName
        self.bundleID = bundleID
        self.category = category
        self.copyrightHolder = copyrightHolder
        self.distribution = distribution
        self.sandbox = sandbox
        self.preset = preset
        self.keepScaffolding = keepScaffolding
        self.repository = repository
        self.capabilities = capabilities
        self.integrations = integrations
        self.filesToCreate = filesToCreate
        self.filesToUpdate = filesToUpdate
        self.filesToRemove = filesToRemove
    }
}

public struct DoctorCheck: Codable, Sendable, Equatable {
    public let name: String
    public let status: String
    public let required: Bool
    public let detail: String
    public let path: String?

    public init(
        name: String,
        status: String,
        required: Bool,
        detail: String,
        path: String? = nil
    ) {
        self.name = name
        self.status = status
        self.required = required
        self.detail = detail
        self.path = path
    }
}

public struct HostInfo: Codable, Sendable, Equatable {
    public let architecture: String
    public let appleSilicon: Bool
    public let osVersion: String
    public let osBuild: String
    public let swiftVersion: String
    public let swiftToolsCompatible: Bool
    public let xcodeVersion: String?

    public init(
        architecture: String,
        appleSilicon: Bool,
        osVersion: String,
        osBuild: String,
        swiftVersion: String,
        swiftToolsCompatible: Bool,
        xcodeVersion: String?
    ) {
        self.architecture = architecture
        self.appleSilicon = appleSilicon
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.swiftVersion = swiftVersion
        self.swiftToolsCompatible = swiftToolsCompatible
        self.xcodeVersion = xcodeVersion
    }
}

public struct CommandSummary: Codable, Sendable, Equatable {
    public let delegatedCommand: String?
    public let delegatedExitCode: Int32?
    public let details: [String: String]

    public init(
        delegatedCommand: String? = nil,
        delegatedExitCode: Int32? = nil,
        details: [String: String] = [:]
    ) {
        self.delegatedCommand = delegatedCommand
        self.delegatedExitCode = delegatedExitCode
        self.details = details
    }
}

public struct CLIResponse: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let command: String
    public let status: String
    public let exitCode: Int32
    public let paths: [String: String]
    public let diagnostics: [Diagnostic]
    public let plan: GenerationPlan?
    public let host: HostInfo?
    public let checks: [DoctorCheck]?
    public let summary: CommandSummary?

    public init(
        schemaVersion: Int = 1,
        command: String,
        status: String,
        exitCode: Int32,
        paths: [String: String] = [:],
        diagnostics: [Diagnostic] = [],
        plan: GenerationPlan? = nil,
        host: HostInfo? = nil,
        checks: [DoctorCheck]? = nil,
        summary: CommandSummary? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.command = command
        self.status = status
        self.exitCode = exitCode
        self.paths = paths
        self.diagnostics = diagnostics
        self.plan = plan
        self.host = host
        self.checks = checks
        self.summary = summary
    }

    public func encodeJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let text = String(data: data, encoding: .utf8) else {
            return "{}\n"
        }
        return text + "\n"
    }
}

public struct FactoryFailure: Error, Sendable {
    public let exitCode: Int32
    public let diagnostics: [Diagnostic]

    public init(exitCode: Int32 = 1, diagnostics: [Diagnostic]) {
        self.exitCode = exitCode
        self.diagnostics = diagnostics
    }

    public init(
        exitCode: Int32 = 1,
        code: String,
        field: String? = nil,
        message: String
    ) {
        self.exitCode = exitCode
        self.diagnostics = [
            Diagnostic(severity: .error, code: code, field: field, message: message)
        ]
    }
}
