#!/usr/bin/env swift

import Foundation

struct CLIOptions {
    var packagePath: String = FileManager.default.currentDirectoryPath
    var product: String = ""
    var scratchPath: String? = nil
    var binDir: String? = nil
    var format: String = "json"
    var allowDependencyBundles: Bool = false
    var strictBinDir: Bool = false
}

struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = "\(intValue)"
        self.intValue = intValue
    }
}

struct ProductTypeDescriptor: Decodable {
    let isExecutable: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        if let key = DynamicCodingKey(stringValue: "executable") {
            self.isExecutable = container.contains(key)
        } else {
            self.isExecutable = false
        }
    }
}

struct ProductDescriptor: Decodable {
    let name: String
    let targets: [String]
    let type: ProductTypeDescriptor
}

struct ResourceDescriptor: Decodable {
    let path: String
}

struct TargetDescriptor: Decodable {
    let name: String
    let type: String
    let resources: [ResourceDescriptor]?
    let targetDependencies: [String]?
    let productDependencies: [String]?

    enum CodingKeys: String, CodingKey {
        case name
        case type
        case resources
        case targetDependencies = "target_dependencies"
        case productDependencies = "product_dependencies"
    }
}

struct PackageDescribeOutput: Decodable {
    let name: String
    let path: String
    let products: [ProductDescriptor]
    let targets: [TargetDescriptor]
}

struct DependencyNode: Decodable {
    let identity: String
    let name: String
    let path: String
    let dependencies: [DependencyNode]?
}

struct BundleEntry: Codable, Hashable, Comparable {
    let bundleName: String
    let packageName: String
    let targetName: String

    static func < (lhs: BundleEntry, rhs: BundleEntry) -> Bool {
        lhs.bundleName < rhs.bundleName
    }
}

struct BinDirAudit: Codable {
    let presentOwnedBundles: [String]
    let missingOwnedBundles: [String]
    let presentDependencyBundles: [String]
    let missingDependencyBundles: [String]
    let presentTestBundles: [String]
    let unexpectedBundles: [String]
}

struct ResolutionReport: Codable {
    let packageName: String
    let product: String
    let ownedBundles: [BundleEntry]
    let dependencyBundles: [BundleEntry]
    let excludedTestBundles: [String]
    let binDirAudit: BinDirAudit?
}

enum ResolverError: Error, CustomStringConvertible {
    case usage(String)
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case invalidJSON(context: String, detail: String)
    case productNotFound(String, available: [String])
    case productNotExecutable(String)
    case invalidGraph(String)
    case missingBundles([String])
    case disallowedDependencyBundles([BundleEntry])
    case strictBinDirViolation(testBundles: [String], unexpectedBundles: [String])

    var exitCode: Int32 {
        switch self {
        case .usage: return 64
        case .missingBundles: return 2
        case .disallowedDependencyBundles: return 3
        case .strictBinDirViolation: return 4
        default: return 1
        }
    }

    var description: String {
        switch self {
        case .usage(let message):
            return """
            ERROR: \(message)
            Usage: resolve_runtime_bundles.swift --product <name> [--package-path <dir>] [--scratch-path <dir>] [--bin-dir <dir>] [--format json|assembly-list] [--allow-dependency-bundles] [--strict-bin-dir]
            """
        case .commandFailed(let command, let code, let stderr):
            return "ERROR: Command failed (exit \(code)): \(command)\n\(stderr)"
        case .invalidJSON(let context, let detail):
            return "ERROR: Failed to parse JSON for \(context): \(detail)"
        case .productNotFound(let name, let available):
            let list = available.isEmpty ? "(none)" : available.joined(separator: ", ")
            return "ERROR: Executable product '\(name)' not found in package. Available executable products: \(list)"
        case .productNotExecutable(let name):
            return "ERROR: Product '\(name)' is not an executable product."
        case .invalidGraph(let detail):
            return "ERROR: Invalid target dependency graph: \(detail)"
        case .missingBundles(let missing):
            return "ERROR: Expected runtime resource bundle(s) missing from build output directory: \(missing.joined(separator: ", "))"
        case .disallowedDependencyBundles(let entries):
            let details = entries
                .map { "  - \($0.bundleName) (package '\($0.packageName)', target '\($0.targetName)')" }
                .joined(separator: "\n")
            return """
            ERROR: Unsupported SwiftPM dependency resource bundle layout detected:
            \(details)

            SwiftPM generates `Bundle.module` accessors that search `<App>.app/<Bundle>.bundle` (rejected by
            `codesign --verify --strict` as unsealed bundle root contents) and fall back to the developer's
            hardcoded build directory, which fails after the `.app` is moved to another Mac.

            How to resolve:
              1. For third-party dependencies that rely on SwiftPM's generated `Bundle.module`, build and
                 package via Xcode or a framework bundle instead of hand-assembling a bare SwiftPM executable.
              2. For owned/local dependencies that locate resources inside `Bundle.main.resourceURL` (for
                 example using `AppResourceBundle`), opt in with `ALLOW_DEPENDENCY_RESOURCE_BUNDLES=1`
                 (or `--allow-dependency-bundles`) and verify execution from a relocated ZIP archive.
            """
        case .strictBinDirViolation(let testBundles, let unexpectedBundles):
            var lines = ["ERROR: Build output directory contains non-runtime bundle(s):"]
            if !testBundles.isEmpty {
                lines.append("  Test bundles: \(testBundles.joined(separator: ", "))")
            }
            if !unexpectedBundles.isEmpty {
                lines.append("  Unexpected bundles: \(unexpectedBundles.joined(separator: ", "))")
            }
            return lines.joined(separator: "\n")
        }
    }
}

func stderrPrint(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

func parseArgs(_ args: [String]) throws -> CLIOptions {
    var options = CLIOptions()
    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--package-path":
            i += 1
            guard i < args.count else { throw ResolverError.usage("Missing value for --package-path") }
            options.packagePath = args[i]
        case "--product":
            i += 1
            guard i < args.count else { throw ResolverError.usage("Missing value for --product") }
            options.product = args[i]
        case "--scratch-path":
            i += 1
            guard i < args.count else { throw ResolverError.usage("Missing value for --scratch-path") }
            options.scratchPath = args[i]
        case "--bin-dir":
            i += 1
            guard i < args.count else { throw ResolverError.usage("Missing value for --bin-dir") }
            options.binDir = args[i]
        case "--format":
            i += 1
            guard i < args.count else { throw ResolverError.usage("Missing value for --format") }
            options.format = args[i]
        case "--allow-dependency-bundles":
            options.allowDependencyBundles = true
        case "--strict-bin-dir":
            options.strictBinDir = true
        case "--help", "-h":
            throw ResolverError.usage("Help requested")
        default:
            throw ResolverError.usage("Unknown argument: \(arg)")
        }
        i += 1
    }

    guard !options.product.isEmpty else {
        throw ResolverError.usage("--product is required")
    }
    guard options.format == "json" || options.format == "assembly-list" else {
        throw ResolverError.usage("Unsupported --format '\(options.format)' (expected json or assembly-list)")
    }
    if options.format == "assembly-list" && options.binDir == nil {
        throw ResolverError.usage("--bin-dir is required when using --format assembly-list")
    }
    return options
}

func runSwiftPackage(
    packagePath: String,
    scratchPath: String,
    subcommandArgs: [String]
) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    let args = [
        "swift", "package",
        "--scratch-path", scratchPath,
        "--package-path", packagePath,
    ] + subcommandArgs
    process.arguments = args

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    var stdoutData = Data()
    var stderrData = Data()
    let group = DispatchGroup()

    try process.run()

    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }

    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }

    process.waitUntilExit()
    group.wait()

    if process.terminationStatus != 0 {
        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
        throw ResolverError.commandFailed(
            command: args.joined(separator: " "),
            exitCode: process.terminationStatus,
            stderr: stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    return stdoutData
}

func describePackage(packagePath: String, scratchPath: String) throws -> PackageDescribeOutput {
    let data = try runSwiftPackage(
        packagePath: packagePath,
        scratchPath: scratchPath,
        subcommandArgs: ["describe", "--type", "json"]
    )
    do {
        return try JSONDecoder().decode(PackageDescribeOutput.self, from: data)
    } catch {
        throw ResolverError.invalidJSON(context: "describe(\(packagePath))", detail: "\(error)")
    }
}

func collectDependencyPaths(from root: DependencyNode, rootPath: String) -> [(identity: String, path: String)] {
    let resolvedRoot = URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL.path
    var visitedPaths: Set<String> = [resolvedRoot]
    var results: [(identity: String, path: String)] = []

    func walk(_ node: DependencyNode) {
        let resolved = URL(fileURLWithPath: node.path).resolvingSymlinksInPath().standardizedFileURL.path
        if !visitedPaths.contains(resolved) {
            visitedPaths.insert(resolved)
            results.append((identity: node.identity, path: node.path))
        }
        for child in node.dependencies ?? [] {
            walk(child)
        }
    }

    for child in root.dependencies ?? [] {
        walk(child)
    }
    return results
}

func inspectBinDir(
    binDir: String,
    ownedBundles: [BundleEntry],
    dependencyBundles: [BundleEntry],
    excludedTestBundles: [String]
) -> BinDirAudit {
    let fm = FileManager.default
    let entries = (try? fm.contentsOfDirectory(atPath: binDir)) ?? []
    var actualBundles: Set<String> = []
    for entry in entries where entry.hasSuffix(".bundle") {
        var isDir: ObjCBool = false
        let fullPath = (binDir as NSString).appendingPathComponent(entry)
        if fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue {
            actualBundles.insert(entry)
        }
    }

    let ownedSet = Set(ownedBundles.map(\.bundleName))
    let depSet = Set(dependencyBundles.map(\.bundleName))
    let testSet = Set(excludedTestBundles)

    let presentOwned = ownedSet.intersection(actualBundles).sorted()
    let missingOwned = ownedSet.subtracting(actualBundles).sorted()
    let presentDeps = depSet.intersection(actualBundles).sorted()
    let missingDeps = depSet.subtracting(actualBundles).sorted()
    let presentTests = testSet.intersection(actualBundles).sorted()
    let known = ownedSet.union(depSet).union(testSet)
    let unexpected = actualBundles.subtracting(known).sorted()

    return BinDirAudit(
        presentOwnedBundles: presentOwned,
        missingOwnedBundles: missingOwned,
        presentDependencyBundles: presentDeps,
        missingDependencyBundles: missingDeps,
        presentTestBundles: presentTests,
        unexpectedBundles: unexpected
    )
}

func resolve(options: CLIOptions) throws -> ResolutionReport {
    let fm = FileManager.default
    let ephemeralScratch: URL?
    let scratchPath: String
    if let provided = options.scratchPath {
        scratchPath = provided
        ephemeralScratch = nil
    } else {
        let tmp = fm.temporaryDirectory.appendingPathComponent("resolve-bundles-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        scratchPath = tmp.path
        ephemeralScratch = tmp
    }
    defer {
        if let ephemeralScratch {
            try? fm.removeItem(at: ephemeralScratch)
        }
    }

    let rootPkg = try describePackage(packagePath: options.packagePath, scratchPath: scratchPath)

    guard let product = rootPkg.products.first(where: { $0.name == options.product }) else {
        let executables = rootPkg.products.filter(\.type.isExecutable).map(\.name).sorted()
        throw ResolverError.productNotFound(options.product, available: executables)
    }
    guard product.type.isExecutable else {
        throw ResolverError.productNotExecutable(options.product)
    }

    let rootTargetsByName = Dictionary(uniqueKeysWithValues: rootPkg.targets.map { ($0.name, $0) })

    let excludedTestBundles: [String] = rootPkg.targets
        .filter { $0.type == "test" && !($0.resources ?? []).isEmpty }
        .map { "\(rootPkg.name)_\($0.name).bundle" }
        .sorted()

    var visitedRootTargets: Set<String> = []
    var rootQueue: [String] = product.targets
    var ownedBundles: Set<BundleEntry> = []
    var neededProducts: [String] = []
    var enqueuedProducts: Set<String> = []

    while !rootQueue.isEmpty {
        let targetName = rootQueue.removeFirst()
        guard visitedRootTargets.insert(targetName).inserted else { continue }
        guard let target = rootTargetsByName[targetName] else {
            throw ResolverError.invalidGraph("Target '\(targetName)' referenced by product '\(product.name)' not found")
        }
        if target.type == "test" {
            throw ResolverError.invalidGraph("Executable product '\(product.name)' unexpectedly reaches test target '\(targetName)'")
        }
        if !(target.resources ?? []).isEmpty {
            ownedBundles.insert(
                BundleEntry(
                    bundleName: "\(rootPkg.name)_\(target.name).bundle",
                    packageName: rootPkg.name,
                    targetName: target.name
                )
            )
        }
        for depTarget in target.targetDependencies ?? [] {
            rootQueue.append(depTarget)
        }
        for depProduct in target.productDependencies ?? [] {
            if enqueuedProducts.insert(depProduct).inserted {
                neededProducts.append(depProduct)
            }
        }
    }

    var dependencyBundles: Set<BundleEntry> = []
    if !neededProducts.isEmpty {
        let depsData = try runSwiftPackage(
            packagePath: options.packagePath,
            scratchPath: scratchPath,
            subcommandArgs: ["show-dependencies", "--format", "json"]
        )
        let depTree: DependencyNode
        do {
            depTree = try JSONDecoder().decode(DependencyNode.self, from: depsData)
        } catch {
            throw ResolverError.invalidJSON(context: "show-dependencies", detail: "\(error)")
        }

        let depPaths = collectDependencyPaths(from: depTree, rootPath: rootPkg.path)
        var depPackages: [PackageDescribeOutput] = []
        let depScratchBase = URL(fileURLWithPath: scratchPath).appendingPathComponent("dep-describe", isDirectory: true)
        for (index, dep) in depPaths.enumerated() {
            let depScratch = depScratchBase.appendingPathComponent("\(index)-\(dep.identity)", isDirectory: true)
            try fm.createDirectory(at: depScratch, withIntermediateDirectories: true)
            let desc = try describePackage(packagePath: dep.path, scratchPath: depScratch.path)
            depPackages.append(desc)
        }

        var productsToPackages: [String: [(PackageDescribeOutput, ProductDescriptor)]] = [:]
        for pkg in depPackages {
            for prod in pkg.products {
                productsToPackages[prod.name, default: []].append((pkg, prod))
            }
        }

        var visitedDepTargets: Set<String> = []
        var productIndex = 0
        while productIndex < neededProducts.count {
            let prodName = neededProducts[productIndex]
            productIndex += 1

            guard let providers = productsToPackages[prodName] else {
                continue
            }

            for (depPkg, depProd) in providers {
                let targetsByName = Dictionary(uniqueKeysWithValues: depPkg.targets.map { ($0.name, $0) })
                var targetQueue = depProd.targets
                while !targetQueue.isEmpty {
                    let targetName = targetQueue.removeFirst()
                    let visitKey = "\(depPkg.path)::\(targetName)"
                    guard visitedDepTargets.insert(visitKey).inserted else { continue }
                    guard let target = targetsByName[targetName], target.type != "test" else { continue }

                    if !(target.resources ?? []).isEmpty {
                        dependencyBundles.insert(
                            BundleEntry(
                                bundleName: "\(depPkg.name)_\(target.name).bundle",
                                packageName: depPkg.name,
                                targetName: target.name
                            )
                        )
                    }
                    for nestedTarget in target.targetDependencies ?? [] {
                        targetQueue.append(nestedTarget)
                    }
                    for nestedProduct in target.productDependencies ?? [] {
                        if enqueuedProducts.insert(nestedProduct).inserted {
                            neededProducts.append(nestedProduct)
                        }
                    }
                }
            }
        }
    }

    let sortedOwned = ownedBundles.sorted()
    let sortedDeps = dependencyBundles.sorted()
    let audit = options.binDir.map {
        inspectBinDir(
            binDir: $0,
            ownedBundles: sortedOwned,
            dependencyBundles: sortedDeps,
            excludedTestBundles: excludedTestBundles
        )
    }

    return ResolutionReport(
        packageName: rootPkg.name,
        product: product.name,
        ownedBundles: sortedOwned,
        dependencyBundles: sortedDeps,
        excludedTestBundles: excludedTestBundles,
        binDirAudit: audit
    )
}

do {
    let options = try parseArgs(CommandLine.arguments)
    let report = try resolve(options: options)

    if options.format == "json" {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        if let json = String(data: data, encoding: .utf8) {
            print(json)
        }
    } else {
        guard let audit = report.binDirAudit else {
            throw ResolverError.usage("--bin-dir is required for assembly-list")
        }

        if !audit.missingOwnedBundles.isEmpty {
            throw ResolverError.missingBundles(audit.missingOwnedBundles)
        }

        if !report.dependencyBundles.isEmpty {
            if !options.allowDependencyBundles {
                throw ResolverError.disallowedDependencyBundles(report.dependencyBundles)
            }
            if !audit.missingDependencyBundles.isEmpty {
                throw ResolverError.missingBundles(audit.missingDependencyBundles)
            }
            let depNames = report.dependencyBundles.map(\.bundleName).joined(separator: ", ")
            stderrPrint("WARNING: Including dependency resource bundle(s) via opt-in: \(depNames). Verify that each dependency locates resources via Bundle.main.resourceURL after relocation.")
        }

        if options.strictBinDir && (!audit.presentTestBundles.isEmpty || !audit.unexpectedBundles.isEmpty) {
            throw ResolverError.strictBinDirViolation(
                testBundles: audit.presentTestBundles,
                unexpectedBundles: audit.unexpectedBundles
            )
        }

        var verifiedBundles = report.ownedBundles.map(\.bundleName)
        if options.allowDependencyBundles {
            verifiedBundles.append(contentsOf: report.dependencyBundles.map(\.bundleName))
        }
        for name in verifiedBundles.sorted() {
            print(name)
        }
    }
} catch let error as ResolverError {
    stderrPrint(error.description)
    exit(error.exitCode)
} catch {
    stderrPrint("ERROR: \(error)")
    exit(1)
}
