import Foundation

public struct DoctorReport: Sendable, Equatable {
    public let host: HostInfo
    public let checks: [DoctorCheck]
    public let diagnostics: [Diagnostic]
    public let ok: Bool

    public init(
        host: HostInfo,
        checks: [DoctorCheck],
        diagnostics: [Diagnostic],
        ok: Bool
    ) {
        self.host = host
        self.checks = checks
        self.diagnostics = diagnostics
        self.ok = ok
    }
}

public enum Doctor {
    private static let requiredTools = [
        "codesign",
        "lipo",
        "plutil",
        "hdiutil",
        "shasum",
        "ditto",
    ]

    public static func run(templateRoot: String? = nil) -> DoctorReport {
        var checks: [DoctorCheck] = []
        var diagnostics: [Diagnostic] = []

        // 1. Architecture
        let arch = runTrimmed("/usr/bin/uname", ["-m"]) ?? "unknown"
        let appleSilicon = (arch == "arm64")
        checks.append(DoctorCheck(
            name: "architecture",
            status: appleSilicon ? "pass" : "fail",
            required: true,
            detail: appleSilicon ? "Apple Silicon (arm64)" : "Unsupported architecture '\(arch)' (Apple Silicon arm64 required)."
        ))
        if !appleSilicon {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "doctor.unsupported_arch",
                message: "Host architecture is '\(arch)'; AppleFactory targets Apple Silicon (arm64)."
            ))
        }

        // 2. macOS version
        let osVersion = runTrimmed("/usr/bin/sw_vers", ["-productVersion"]) ?? "unknown"
        let osBuild = runTrimmed("/usr/bin/sw_vers", ["-buildVersion"]) ?? "unknown"
        let osMajor = parseMajorMinor(osVersion)?.major ?? 0
        let osSupported = osMajor >= 14
        checks.append(DoctorCheck(
            name: "macos",
            status: osSupported ? "pass" : "fail",
            required: true,
            detail: "macOS \(osVersion) (\(osBuild))"
        ))
        if !osSupported {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "doctor.unsupported_os",
                message: "Host macOS version '\(osVersion)' is below the macOS 14 minimum deployment target."
            ))
        }

        // 3. Swift version >= 6.2
        let swiftRaw = runTrimmed("/usr/bin/env", ["swift", "--version"]) ?? ""
        let swiftFirstLine = swiftRaw.components(separatedBy: "\n").first ?? "not found"
        let parsedSwift = parseSwiftVersion(from: swiftRaw)
        let swiftCompatible: Bool
        if let v = parsedSwift {
            swiftCompatible = (v.major > 6) || (v.major == 6 && v.minor >= 2)
        } else {
            swiftCompatible = false
        }
        checks.append(DoctorCheck(
            name: "swift",
            status: swiftCompatible ? "pass" : "fail",
            required: true,
            detail: swiftFirstLine
        ))
        if !swiftCompatible {
            diagnostics.append(Diagnostic(
                severity: .error,
                code: "doctor.swift_too_old",
                message: "Swift 6.2+ toolchain is required (detected: '\(swiftFirstLine)'). Install Xcode 26+."
            ))
        }

        // 4. Xcode version
        let xcodeRaw = runTrimmed("/usr/bin/xcodebuild", ["-version"])
        let xcodeLine = xcodeRaw?.components(separatedBy: "\n").joined(separator: " / ")
        let xcodeOK = (xcodeLine != nil && !(xcodeLine?.isEmpty ?? true))
        checks.append(DoctorCheck(
            name: "xcodebuild",
            status: xcodeOK ? "pass" : "warn",
            required: false,
            detail: xcodeLine ?? "xcodebuild unavailable (Command Line Tools only?)"
        ))
        if !xcodeOK {
            diagnostics.append(Diagnostic(
                severity: .warning,
                code: "doctor.xcode_missing",
                message: "xcodebuild is unavailable. Install Xcode 26+ for App Store archiving, Instruments, and SwiftUI previews."
            ))
        }

        // 5. Required macOS packaging/signing utilities
        for tool in requiredTools {
            if let path = locateTool(tool) {
                checks.append(DoctorCheck(
                    name: tool,
                    status: "pass",
                    required: true,
                    detail: "available",
                    path: path
                ))
            } else {
                checks.append(DoctorCheck(
                    name: tool,
                    status: "fail",
                    required: true,
                    detail: "missing"
                ))
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "doctor.missing_tool",
                    message: "Required macOS tool '\(tool)' was not found in PATH."
                ))
            }
        }

        // 6. Optional template-root sanity checks
        if let templateRoot {
            let plistTool = (templateRoot as NSString).appendingPathComponent("Scripts/lib/plist_tool.swift")
            let minimalPreset = (templateRoot as NSString).appendingPathComponent("Templates/Presets/minimal/preset.json")
            let hasPlistTool = FileSystemSafe.isRealRegularFile(plistTool)
            let hasMinimal = FileSystemSafe.isRealRegularFile(minimalPreset)
            checks.append(DoctorCheck(
                name: "template.plist_tool",
                status: hasPlistTool ? "pass" : "warn",
                required: false,
                detail: hasPlistTool ? "installed" : "not found",
                path: hasPlistTool ? plistTool : nil
            ))
            checks.append(DoctorCheck(
                name: "template.preset.minimal",
                status: hasMinimal ? "pass" : "warn",
                required: false,
                detail: hasMinimal ? "installed" : "not found",
                path: hasMinimal ? minimalPreset : nil
            ))
        }

        let allRequiredPass = checks.filter(\.required).allSatisfy { $0.status == "pass" }
        let host = HostInfo(
            architecture: arch,
            appleSilicon: appleSilicon,
            osVersion: osVersion,
            osBuild: osBuild,
            swiftVersion: swiftFirstLine,
            swiftToolsCompatible: swiftCompatible,
            xcodeVersion: xcodeLine
        )

        return DoctorReport(
            host: host,
            checks: checks,
            diagnostics: diagnostics,
            ok: allRequiredPass
        )
    }

    public static func parseSwiftVersion(from output: String) -> (major: Int, minor: Int)? {
        let pattern = #"Swift version (\d+)\.(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: output,
                  range: NSRange(output.startIndex..., in: output)
              ),
              let majorRange = Range(match.range(at: 1), in: output),
              let minorRange = Range(match.range(at: 2), in: output),
              let major = Int(output[majorRange]),
              let minor = Int(output[minorRange]) else {
            return nil
        }
        return (major, minor)
    }

    public static func parseMajorMinor(_ version: String) -> (major: Int, minor: Int)? {
        let parts = version.split(separator: ".")
        guard let first = parts.first, let major = Int(first) else { return nil }
        let minor = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        return (major, minor)
    }

    private static func runTrimmed(_ executable: String, _ args: [String]) -> String? {
        guard let res = try? SubprocessRunner.run(executable: executable, arguments: args),
              res.exitCode == 0 else {
            return nil
        }
        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func locateTool(_ name: String) -> String? {
        if let res = try? SubprocessRunner.run(executable: "/usr/bin/which", arguments: [name]),
           res.exitCode == 0 {
            let path = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty { return path }
        }
        return nil
    }
}
