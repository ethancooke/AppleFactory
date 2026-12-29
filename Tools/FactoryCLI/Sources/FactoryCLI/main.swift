import Darwin
import FactoryCore
import Foundation

struct FactoryCLIRunner {
    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let jsonMode = rawArgs.contains("--json")
        var templateRoot = ProcessInfo.processInfo.environment["APPLEFACTORY_TEMPLATE_ROOT"]
            ?? FileManager.default.currentDirectoryPath

        var args: [String] = []
        var idx = 0
        while idx < rawArgs.count {
            if rawArgs[idx] == "--template-root", idx + 1 < rawArgs.count {
                templateRoot = rawArgs[idx + 1]
                idx += 2
            } else {
                args.append(rawArgs[idx])
                idx += 1
            }
        }

        let commandName = args.first ?? "help"

        do {
            let response = try dispatch(args: args, templateRoot: templateRoot, jsonMode: jsonMode)
            if let response {
                emit(response: response, jsonMode: jsonMode)
                exit(response.exitCode)
            }
            exit(0)
        } catch let failure as FactoryFailure {
            let response = CLIResponse(
                command: commandName,
                status: "error",
                exitCode: failure.exitCode,
                paths: ["templateRoot": templateRoot],
                diagnostics: failure.diagnostics
            )
            emit(response: response, jsonMode: jsonMode)
            exit(failure.exitCode)
        } catch {
            let response = CLIResponse(
                command: commandName,
                status: "error",
                exitCode: 1,
                paths: ["templateRoot": templateRoot],
                diagnostics: [
                    Diagnostic(
                        severity: .error,
                        code: "factory.unexpected_error",
                        message: error.localizedDescription
                    )
                ]
            )
            emit(response: response, jsonMode: jsonMode)
            exit(1)
        }
    }

    private static func dispatch(
        args: [String],
        templateRoot: String,
        jsonMode: Bool
    ) throws -> CLIResponse? {
        guard let command = args.first else {
            if jsonMode {
                throw FactoryFailure(
                    exitCode: 2,
                    code: "cli.missing_command",
                    message: "Missing subcommand. Available commands: init, doctor, verify, audit-privacy, package, validate-config."
                )
            }
            print(usageText)
            return nil
        }

        let rest = Array(args.dropFirst())
        switch command {
        case "-h", "--help", "help":
            if jsonMode {
                return CLIResponse(
                    command: "help",
                    status: "ok",
                    exitCode: 0,
                    paths: ["templateRoot": templateRoot],
                    diagnostics: [
                        Diagnostic(
                            severity: .info,
                            code: "cli.help",
                            message: "Commands: init, doctor, verify, audit-privacy, package, validate-config."
                        )
                    ]
                )
            }
            print(usageText)
            return nil

        case "init":
            return try handleInit(rest, templateRoot: templateRoot)

        case "doctor":
            return try handleDoctor(rest, templateRoot: templateRoot)

        case "verify":
            return try handleVerify(rest, templateRoot: templateRoot)

        case "audit-privacy":
            return try handleAuditPrivacy(rest, templateRoot: templateRoot)

        case "package":
            return try handlePackage(rest, templateRoot: templateRoot)

        case "validate-config":
            return try handleValidateConfig(rest, templateRoot: templateRoot)

        case "apply-in-place":
            return try handleApplyInPlace(rest, templateRoot: templateRoot)

        case "strip-in-place":
            throw FactoryFailure(
                exitCode: 2, code: "setup.retired_strip",
                message: "Separate cleanup is retired. Generate with keepScaffolding=false in a fresh destination."
            )

        case "suggest-module-name":
            guard rest.count == 1 else {
                throw FactoryFailure(
                    exitCode: 2,
                    code: "cli.usage",
                    message: "Usage: factory suggest-module-name <display-name>"
                )
            }
            print(ConfigValidator.suggestModuleName(from: rest[0]))
            return nil

        case "suggest-bundle-segment":
            guard rest.count == 1 else {
                throw FactoryFailure(
                    exitCode: 2,
                    code: "cli.usage",
                    message: "Usage: factory suggest-bundle-segment <module-name>"
                )
            }
            print(ConfigValidator.suggestBundleSegment(from: rest[0]))
            return nil

        default:
            throw FactoryFailure(
                exitCode: 2,
                code: "cli.unknown_command",
                message: "Unknown command '\(command)'. Available commands: init, doctor, verify, audit-privacy, package, validate-config."
            )
        }
    }

    // MARK: - Subcommands

    private static func handleInit(_ args: [String], templateRoot: String) throws -> CLIResponse {
        var configPath: String?
        var destination: String?
        var dryRun = false

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--config":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "config", message: "--config requires a path.")
                }
                configPath = args[i + 1]; i += 2
            case "--destination":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "destination", message: "--destination requires a path.")
                }
                destination = args[i + 1]; i += 2
            case "--dry-run":
                dryRun = true; i += 1
            case "--json":
                i += 1
            default:
                throw FactoryFailure(exitCode: 2, code: "cli.unknown_option", message: "Unknown option '\(args[i])' for 'init'.")
            }
        }

        guard let configPath else {
            throw FactoryFailure(exitCode: 2, code: "cli.missing_option", field: "config", message: "init requires --config <file>.")
        }
        guard let destination else {
            throw FactoryFailure(exitCode: 2, code: "cli.missing_option", field: "destination", message: "init requires --destination <path>.")
        }

        let config = try ConfigValidator.loadAndValidate(
            configPath: configPath,
            templateRoot: templateRoot
        )
        let plan = try Generator.executeInit(
            config: config,
            templateRoot: templateRoot,
            rawDestination: destination,
            dryRun: dryRun
        )

        var diagnostics: [Diagnostic] = []
        if dryRun {
            diagnostics.append(Diagnostic(
                severity: .info,
                code: "init.dry_run",
                message: "Dry run complete; no files were created or modified at '\(destination)'."
            ))
        } else {
            diagnostics.append(Diagnostic(
                severity: .info,
                code: "init.completed",
                message: "Generated '\(config.displayName)' (\(config.moduleName), preset=\(config.preset.rawValue)) at '\(destination)'."
            ))
        }

        return CLIResponse(
            command: "init",
            status: "ok",
            exitCode: 0,
            paths: [
                "config": configPath,
                "destination": destination,
                "templateRoot": templateRoot,
            ],
            diagnostics: diagnostics,
            plan: plan
        )
    }

    private static func handleDoctor(_ args: [String], templateRoot: String) throws -> CLIResponse {
        for arg in args {
            if arg != "--json" {
                throw FactoryFailure(exitCode: 2, code: "cli.unknown_option", message: "Unknown option '\(arg)' for 'doctor'.")
            }
        }
        let report = Doctor.run(templateRoot: templateRoot)
        return CLIResponse(
            command: "doctor",
            status: report.ok ? "ok" : "error",
            exitCode: report.ok ? 0 : 1,
            paths: ["templateRoot": templateRoot],
            diagnostics: report.diagnostics,
            host: report.host,
            checks: report.checks
        )
    }

    // Resolve before changing to the project directory so relative paths retain the caller's meaning.
    private static func absolutePath(_ value: String, field: String) throws -> String {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FactoryFailure(exitCode: 2, code: "cli.usage", field: field, message: "--\(field) requires a path.")
        }
        return URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    private static func handleVerify(_ args: [String], templateRoot: String) throws -> CLIResponse {
        var projectPath = FileManager.default.currentDirectoryPath
        var quick = false
        var scratchPath: String?

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--path":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "path", message: "--path requires a directory.")
                }
                projectPath = try absolutePath(args[i + 1], field: "path"); i += 2
            case "--quick":
                quick = true; i += 1
            case "--scratch-path":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "scratch-path", message: "--scratch-path requires a directory.")
                }
                scratchPath = try absolutePath(args[i + 1], field: "scratch-path"); i += 2
            case "--json":
                i += 1
            default:
                throw FactoryFailure(exitCode: 2, code: "cli.unknown_option", message: "Unknown option '\(args[i])' for 'verify'.")
            }
        }

        guard FileSystemSafe.isRealDirectory(projectPath) else {
            throw FactoryFailure(code: "verify.missing_path", field: "path", message: "Project path '\(projectPath)' does not exist.")
        }

        if let scratchPath {
            var steps: [(name: String, args: [String])] = [
                ("build-debug", ["swift", "build", "--scratch-path", scratchPath]),
            ]
            if !quick {
                steps.append(("build-release", ["swift", "build", "-c", "release", "--scratch-path", scratchPath]))
            }
            steps.append(("test", ["swift", "test", "--scratch-path", scratchPath]))

            var details: [String: String] = ["mode": quick ? "quick" : "full"]
            for step in steps {
                let res = try SubprocessRunner.run(
                    executable: "/usr/bin/env",
                    arguments: step.args,
                    workingDirectory: projectPath
                )
                details[step.name] = res.exitCode == 0 ? "pass" : "fail(\(res.exitCode))"
                if res.exitCode != 0 {
                    let msg = summarizeSubprocessFailure(step: step.name, result: res)
                    return CLIResponse(
                        command: "verify",
                        status: "error",
                        exitCode: res.exitCode,
                        paths: ["project": projectPath, "scratch": scratchPath],
                        diagnostics: [Diagnostic(severity: .error, code: "verify.step_failed", message: msg)],
                        summary: CommandSummary(delegatedCommand: step.args.joined(separator: " "), delegatedExitCode: res.exitCode, details: details)
                    )
                }
            }
            return CLIResponse(
                command: "verify",
                status: "ok",
                exitCode: 0,
                paths: ["project": projectPath, "scratch": scratchPath],
                diagnostics: [Diagnostic(severity: .info, code: "verify.passed", message: "All verification steps passed.")],
                summary: CommandSummary(delegatedCommand: "swift build/test --scratch-path", delegatedExitCode: 0, details: details)
            )
        }

        let verifyScript = (projectPath as NSString).appendingPathComponent("Scripts/verify.sh")
        guard FileSystemSafe.isRealRegularFile(verifyScript) else {
            throw FactoryFailure(
                code: "verify.missing_script",
                message: "Expected verification script at '\(verifyScript)'."
            )
        }
        var scriptArgs = [verifyScript]
        if quick {
            scriptArgs.append("--quick")
        }
        let res = try SubprocessRunner.run(
            executable: "/usr/bin/env",
            arguments: ["bash"] + scriptArgs,
            workingDirectory: projectPath
        )
        let ok = (res.exitCode == 0)
        let diag = ok
            ? Diagnostic(severity: .info, code: "verify.passed", message: "Scripts/verify.sh passed.")
            : Diagnostic(severity: .error, code: "verify.failed", message: summarizeSubprocessFailure(step: "Scripts/verify.sh", result: res))
        return CLIResponse(
            command: "verify",
            status: ok ? "ok" : "error",
            exitCode: res.exitCode,
            paths: ["project": projectPath, "script": verifyScript],
            diagnostics: [diag],
            summary: CommandSummary(
                delegatedCommand: "Scripts/verify.sh" + (quick ? " --quick" : ""),
                delegatedExitCode: res.exitCode,
                details: ["mode": quick ? "quick" : "full"]
            )
        )
    }

    private static func handleAuditPrivacy(_ args: [String], templateRoot: String) throws -> CLIResponse {
        var projectPath = FileManager.default.currentDirectoryPath
        var appPath: String?
        var privacyManifest: String?
        var jsonRequested = false

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--path":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "path", message: "--path requires a directory.")
                }
                projectPath = try absolutePath(args[i + 1], field: "path"); i += 2
            case "--app":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "app", message: "--app requires a path.")
                }
                appPath = try absolutePath(args[i + 1], field: "app"); i += 2
            case "--privacy-manifest":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "privacy-manifest", message: "--privacy-manifest requires a path.")
                }
                privacyManifest = try absolutePath(args[i + 1], field: "privacy-manifest"); i += 2
            case "--json":
                jsonRequested = true; i += 1
            default:
                throw FactoryFailure(exitCode: 2, code: "cli.unknown_option", message: "Unknown option '\(args[i])' for 'audit-privacy'.")
            }
        }

        guard FileSystemSafe.isRealDirectory(projectPath) else {
            throw FactoryFailure(code: "audit.missing_path", field: "path", message: "Project path '\(projectPath)' does not exist.")
        }

        var paths: [String: String] = ["project": projectPath]
        if let appPath { paths["app"] = appPath }
        if let privacyManifest { paths["privacyManifest"] = privacyManifest }

        guard let privacyTool = SubprocessRunner.privacyToolPath(projectRoot: projectPath, templateRoot: templateRoot) else {
            throw FactoryFailure(code: "audit.privacy_tool_not_installed", field: "path",
                message: "Restore Scripts/lib/privacy_tool.swift and capabilities.json to run the privacy audit.")
        }
        paths["privacyTool"] = privacyTool
        var toolArgs = ["swift", privacyTool, "audit", "--root", projectPath, "--format", "json"]
        if let appPath { toolArgs += ["--app", appPath] }
        if let privacyManifest { toolArgs += ["--privacy-manifest", privacyManifest] }
        let res = try SubprocessRunner.run(executable: "/usr/bin/env", arguments: toolArgs)
        struct Report: Decodable {
            struct Finding: Decodable {
                let severity: String
                let code: String
                let path: String?
                let message: String
            }
            let command: String
            let exitCode: Int32
            let diagnostics: [Finding]
        }
        guard let report = try? JSONDecoder().decode(Report.self, from: Data(res.stdout.utf8)),
              report.command == "audit-privacy", report.exitCode == res.exitCode else {
            throw FactoryFailure(code: "audit.unavailable", field: "path",
                message: "Could not run the privacy audit. Check Swift, Scripts/lib/privacy_tool.swift and capabilities.json.")
        }
        var diagnostics = report.diagnostics.map {
            Diagnostic(severity: $0.severity == "error" ? .error : .warning,
                       code: $0.code, field: $0.path, message: $0.message)
        }
        var details = ["delegated": "privacy_tool.swift"]
        if res.exitCode == 0 {
            diagnostics.append(Diagnostic(severity: .info, code: "audit.passed", message: "Privacy audit passed."))
            if jsonRequested { details["toolOutput"] = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return CLIResponse(
            command: "audit-privacy",
            status: res.exitCode == 0 ? "ok" : "error",
            exitCode: res.exitCode,
            paths: paths,
            diagnostics: diagnostics,
            summary: CommandSummary(delegatedCommand: "swift Scripts/lib/privacy_tool.swift audit",
                                    delegatedExitCode: res.exitCode, details: details)
        )
    }

    private static func handlePackage(_ args: [String], templateRoot: String) throws -> CLIResponse {
        var projectPath = FileManager.default.currentDirectoryPath
        var mode = "local"

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--path":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "path", message: "--path requires a directory.")
                }
                projectPath = try absolutePath(args[i + 1], field: "path"); i += 2
            case "--mode":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "mode", message: "--mode requires 'local' or 'release'.")
                }
                mode = args[i + 1]; i += 2
            case "--json":
                i += 1
            default:
                throw FactoryFailure(exitCode: 2, code: "cli.unknown_option", message: "Unknown option '\(args[i])' for 'package'.")
            }
        }

        guard mode == "local" || mode == "release" else {
            throw FactoryFailure(
                exitCode: 2,
                code: "package.invalid_mode",
                field: "mode",
                message: "--mode must be 'local' or 'release' (got '\(mode)')."
            )
        }

        guard FileSystemSafe.isRealDirectory(projectPath) else {
            throw FactoryFailure(code: "package.missing_path", field: "path", message: "Project path '\(projectPath)' does not exist.")
        }
        let releaseScript = (projectPath as NSString).appendingPathComponent("Scripts/release.sh")
        guard FileSystemSafe.isRealRegularFile(releaseScript) else {
            throw FactoryFailure(
                code: "package.missing_release_script",
                message: "Expected packaging script at '\(releaseScript)'."
            )
        }

        let scriptContents = (try? String(contentsOfFile: releaseScript, encoding: .utf8)) ?? ""
        let supportsModeFlag = scriptContents.contains("--mode")

        var cmdArgs = ["bash", releaseScript]
        if supportsModeFlag {
            cmdArgs.append(contentsOf: ["--mode", mode])
        } else if mode == "release" {
            let env = ProcessInfo.processInfo.environment
            let hasIdentity = !(env["SIGN_IDENTITY"] ?? "").isEmpty
            let hasNotary = !(env["NOTARY_KEYCHAIN_PROFILE"] ?? "").isEmpty
                || (!(env["NOTARY_APPLE_ID"] ?? "").isEmpty
                    && !(env["NOTARY_TEAM_ID"] ?? "").isEmpty
                    && !(env["NOTARY_PASSWORD"] ?? "").isEmpty)
            if !hasIdentity || !hasNotary {
                throw FactoryFailure(
                    code: "package.missing_credentials",
                    message: "Release packaging requires SIGN_IDENTITY and notarization credentials (NOTARY_KEYCHAIN_PROFILE or NOTARY_APPLE_ID/NOTARY_TEAM_ID/NOTARY_PASSWORD). Use '--mode local' for an ad-hoc local bundle."
                )
            }
        }

        let res = try SubprocessRunner.run(
            executable: "/usr/bin/env",
            arguments: cmdArgs,
            workingDirectory: projectPath
        )
        let ok = (res.exitCode == 0)
        let diag = ok
            ? Diagnostic(severity: .info, code: "package.completed", message: "Packaging (\(mode)) succeeded.")
            : Diagnostic(severity: .error, code: "package.failed", message: summarizeSubprocessFailure(step: "Scripts/release.sh", result: res))

        return CLIResponse(
            command: "package",
            status: ok ? "ok" : "error",
            exitCode: res.exitCode,
            paths: ["project": projectPath, "script": releaseScript],
            diagnostics: [diag],
            summary: CommandSummary(
                delegatedCommand: supportsModeFlag ? "Scripts/release.sh --mode \(mode)" : "Scripts/release.sh",
                delegatedExitCode: res.exitCode,
                details: ["mode": mode]
            )
        )
    }

    private static func handleValidateConfig(_ args: [String], templateRoot: String) throws -> CLIResponse {
        var configPath: String?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--config":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "config", message: "--config requires a path.")
                }
                configPath = args[i + 1]; i += 2
            case "--json":
                i += 1
            default:
                throw FactoryFailure(exitCode: 2, code: "cli.unknown_option", message: "Unknown option '\(args[i])' for 'validate-config'.")
            }
        }
        guard let configPath else {
            throw FactoryFailure(exitCode: 2, code: "cli.missing_option", field: "config", message: "validate-config requires --config <file>.")
        }

        let config = try ConfigValidator.loadAndValidate(configPath: configPath, templateRoot: templateRoot)
        return CLIResponse(
            command: "validate-config",
            status: "ok",
            exitCode: 0,
            paths: ["config": configPath, "templateRoot": templateRoot],
            diagnostics: [
                Diagnostic(
                    severity: .info,
                    code: "config.valid",
                    message: "Configuration valid for '\(config.displayName)' (\(config.moduleName), \(config.bundleID))."
                )
            ]
        )
    }

    private static func handleApplyInPlace(_ args: [String], templateRoot: String) throws -> CLIResponse {
        var configPath: String?
        var rootPath = templateRoot
        var dryRun = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--config":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "config", message: "--config requires a path.")
                }
                configPath = args[i + 1]; i += 2
            case "--root":
                guard i + 1 < args.count else {
                    throw FactoryFailure(exitCode: 2, code: "cli.usage", field: "root", message: "--root requires a directory.")
                }
                rootPath = args[i + 1]; i += 2
            case "--dry-run":
                dryRun = true; i += 1
            case "--json":
                i += 1
            default:
                throw FactoryFailure(exitCode: 2, code: "cli.unknown_option", message: "Unknown option '\(args[i])' for 'apply-in-place'.")
            }
        }
        guard let configPath else {
            throw FactoryFailure(exitCode: 2, code: "cli.missing_option", field: "config", message: "apply-in-place requires --config <file>.")
        }

        let config = try ConfigValidator.loadAndValidate(configPath: configPath, templateRoot: rootPath)
        let interrupted = DispatchSemaphore(value: 0)
        let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { interrupted.signal() }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        let plan = try Generator.applyInPlace(config: config, root: rootPath, dryRun: dryRun) { deadline in
            if interrupted.wait(timeout: deadline) == .success {
                throw FactoryFailure(exitCode: 130, code: "setup.interrupted", message: "Interrupted. No setup changes committed.")
            }
        }
        return CLIResponse(
            command: "apply-in-place",
            status: "ok",
            exitCode: 0,
            paths: ["config": configPath, "root": rootPath],
            plan: plan
        )
    }

    // MARK: - Formatting

    private static func emit(response: CLIResponse, jsonMode: Bool) {
        if jsonMode {
            if let encoded = try? response.encodeJSON() {
                FileHandle.standardOutput.write(Data(encoded.utf8))
            } else {
                FileHandle.standardOutput.write(Data("{\"schemaVersion\":1,\"status\":\"error\",\"exitCode\":1}\n".utf8))
            }
            return
        }

        if let host = response.host, let checks = response.checks {
            print("AppleFactory Doctor")
            print("  Architecture: \(host.architecture) (Apple Silicon: \(host.appleSilicon ? "yes" : "no"))")
            print("  macOS:        \(host.osVersion) (\(host.osBuild))")
            print("  Swift:        \(host.swiftVersion)")
            if let xcode = host.xcodeVersion {
                print("  Xcode:        \(xcode)")
            }
            print("")
            for check in checks {
                let tag = check.status.uppercased()
                let pathNote = check.path.map { " (\($0))" } ?? ""
                print("  [\(tag)] \(check.name): \(check.detail)\(pathNote)")
            }
        }

        if let plan = response.plan {
            let header = plan.dryRun ? "Dry-run generation plan" : "Generation summary"
            print("\(header): \(plan.displayName) (\(plan.moduleName))")
            print("  Bundle ID:       \(plan.bundleID)")
            print("  Category:        \(plan.category)")
            print("  Preset:          \(plan.preset)")
            print("  Distribution:    \(plan.distribution) (sandbox=\(plan.sandbox ? "true" : "false"))")
            print("  Keep scaffold:   \(plan.keepScaffolding ? "true" : "false")")
            print("  Repository:      \(plan.repository ?? "<none>")")
            print("  Capabilities:    \(plan.capabilities.isEmpty ? "<none>" : plan.capabilities.map(\.id).joined(separator: ", "))")
            print("  Files to create: \(plan.filesToCreate.count)")
            print("  Files to update: \(plan.filesToUpdate.count)")
            print("  Files to remove: \(plan.filesToRemove.count)")
            if plan.dryRun {
                if response.command == "apply-in-place" {
                    for rel in plan.filesToCreate { print("    + create: \(rel)") }
                    for rel in plan.filesToUpdate { print("    ~ update: \(rel)") }
                }
                for rel in plan.filesToRemove {
                    print("    - remove: \(rel)")
                }
            }
        }

        for diag in response.diagnostics {
            let fieldPrefix = diag.field.map { "[\($0)] " } ?? ""
            let line = "\(diag.severity.rawValue.uppercased()) (\(diag.code)): \(fieldPrefix)\(diag.message)\n"
            if diag.severity == .error {
                FileHandle.standardError.write(Data(line.utf8))
            } else {
                FileHandle.standardOutput.write(Data(line.utf8))
            }
        }
    }

    private static func summarizeSubprocessFailure(step: String, result: ProcessResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = !stderr.isEmpty ? stderr : stdout
        if combined.isEmpty {
            return "\(step) exited with status \(result.exitCode)."
        }
        let lines = combined.components(separatedBy: "\n").suffix(12).joined(separator: "\n")
        return "\(step) exited with status \(result.exitCode):\n\(lines)"
    }

    private static var usageText: String {
        """
        Usage: Scripts/factory <command> [options]

        Paths are relative to the calling directory. Use a fresh absolute sibling destination without '..'.

        Commands:
          init --config <file> --destination <path> [--dry-run] [--json]
              Preview or generate a new macOS app from a schemaVersion 1 JSON config.

          doctor [--json]
              Check local macOS toolchain, architecture, and packaging prerequisites offline.

          verify [--path <dir>] [--quick] [--scratch-path <dir>] [--json]
              Run build and Swift Testing verification against a project directory.

          audit-privacy [--path <dir>] [--app <app>] [--privacy-manifest <file>] [--json]
              Audit plists, entitlements, and privacy manifest via Scripts/lib/privacy_tool.swift.

          package [--path <dir>] [--mode local|release] [--json]
              Package an app bundle via Scripts/release.sh.

          validate-config --config <file> [--json]
              Validate a schemaVersion 1 configuration JSON file without writing files.
        """
    }
}

FactoryCLIRunner.main()
