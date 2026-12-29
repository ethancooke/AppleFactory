import Darwin
import Foundation

struct InPlaceTransaction {
    private let root: URL
    private let originals: [String: String]
    private let targets: [String]

    var ownedFiles: Set<String> { Set(originals.keys) }

    init(root path: String, config: AppConfig) throws {
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard FileSystemSafe.isRealDirectory(root.path), root.path != "/" else {
            throw FactoryFailure(code: "setup.invalid_root", message: "Expected a real template directory.")
        }
        var ancestor = root.deletingLastPathComponent()
        while ancestor.path != "/" {
            if FileSystemSafe.isSymlink(ancestor.path) && !["/tmp", "/var", "/etc"].contains(ancestor.path) {
                throw FactoryFailure(code: "setup.invalid_root", message: "Refusing a symlinked template ancestor.")
            }
            ancestor = ancestor.deletingLastPathComponent()
        }

        let inventory = try TemplateManifestFile.load(root: root.path)
        guard Set(inventory.generationHashes.keys) == Set(inventory.generationFiles),
              inventory.generationFiles.contains("Sources/AppTemplate/AppTemplateApp.swift") else {
            throw FactoryFailure(code: "setup.invalid_inventory", message: "Missing generation hashes for in-place setup.")
        }
        var expected = inventory.generationHashes.merging(inventory.scaffoldingFiles) { current, _ in current }
        let manifest = TemplateManifestFile.path
        expected[manifest] = try Self.digest(root.appendingPathComponent(manifest))
        self.root = root
        self.originals = expected
        self.targets = [
            "Sources/\(config.moduleName)", "Sources/\(config.moduleName)Core",
            "Tests/\(config.moduleName)Tests", "Tests/\(config.moduleName)CoreTests",
        ]
        try preflight()
    }

    private static func digest(_ url: URL) throws -> String {
        FileSystemSafe.sha256Hex(of: try Data(contentsOf: url))
    }

    private func checkOriginal(_ path: String) throws {
        try TemplateManifestFile.requireFile(path, root: root.path)
        guard try Self.digest(root.appendingPathComponent(path)) == originals[path] else {
            throw FactoryFailure(
                code: "setup.modified_input",
                message: "Template file '\(path)' has local changes. Generate into a new directory to preserve them."
            )
        }
    }

    private func preflight() throws {
        for path in targets {
            try FileSystemSafe.assertNoSymlink(root: root.path, relativePath: path)
            if FileSystemSafe.pathExistsNoFollow(root.appendingPathComponent(path).path) {
                throw FactoryFailure(code: "setup.target_collision", message: "Target directory '\(path)' already exists.")
            }
        }
        for path in originals.keys.sorted() {
            try checkOriginal(path)
        }
        // Stray source entries can change what SwiftPM builds, even if we avoid overwriting them.
        for dir in ["Sources/AppTemplate", "Sources/AppTemplateCore", "Tests/AppTemplateTests", "Tests/AppTemplateCoreTests"] {
            try checkSourceTree(dir)
        }
    }

    private func checkSourceTree(_ directory: String) throws {
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(directory).path)
        for name in entries {
            let path = directory + "/" + name
            if originals[path] != nil { continue }
            guard originals.keys.contains(where: { $0.hasPrefix(path + "/") }),
                  FileSystemSafe.isRealDirectory(root.appendingPathComponent(path).path) else {
                throw FactoryFailure(code: "setup.extra_source", message: "Unexpected source entry '\(path)'. Use a new destination.")
            }
            try checkSourceTree(path)
        }
    }

    func run(
        plan: GenerationPlan,
        checkCancellation: (DispatchTime) throws -> Void,
        render: (URL) throws -> Void
    ) throws {
        try checkCancellation(.now())
        let workspace = root.deletingLastPathComponent().appendingPathComponent(".applefactory-\(UUID().uuidString)")
        let stage = workspace.appendingPathComponent("project")
        let backup = workspace.appendingPathComponent("originals")
        guard mkdir(workspace.path, 0o700) == 0 else {
            throw FactoryFailure(code: "setup.staging_failed", message: "Cannot create a private staging directory beside the template.")
        }
        var preserveBackup = false
        defer {
            if !preserveBackup { try? FileManager.default.removeItem(at: workspace) }
        }
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        try render(stage)
        try checkCancellation(.now())

        let result = try SubprocessRunner.run(
            executable: "/bin/bash", arguments: ["Scripts/verify.sh", "--quick"], workingDirectory: stage.path
        )
        try checkCancellation(.now())
        guard result.exitCode == 0 else {
            throw FactoryFailure(
                code: "setup.verify_failed",
                message: "Staged build or tests failed (exit \(result.exitCode)). To inspect logs, generate into a new directory and run Scripts/verify.sh --quick."
            )
        }

        // Verification can take minutes. Recheck the live checkout before moving even one file.
        try preflight()
        var stagedHashes: [String: String] = [:]
        for path in plan.filesToCreate + plan.filesToUpdate {
            try TemplateManifestFile.requireFile(path, root: stage.path)
            stagedHashes[path] = try Self.digest(stage.appendingPathComponent(path))
        }
        var saved: [String] = []
        var installed: [String] = []
        var newDirectories: [URL] = []
        do {
            for path in plan.filesToUpdate + plan.filesToRemove {
                try checkCancellation(.now())
                try checkOriginal(path)
                let original = root.appendingPathComponent(path)
                let savedURL = backup.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: savedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.move(original, to: savedURL)
                saved.append(path)
            }
            for path in plan.filesToCreate + plan.filesToUpdate {
                try checkCancellation(.now())
                try FileSystemSafe.assertNoSymlink(root: root.path, relativePath: path)
                var parent = root
                for component in path.split(separator: "/").dropLast() {
                    parent.appendPathComponent(String(component))
                    if !FileSystemSafe.isRealDirectory(parent.path) {
                        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                        newDirectories.append(parent)
                    }
                }
                try Self.move(stage.appendingPathComponent(path), to: root.appendingPathComponent(path))
                installed.append(path)
                if installed.count == 1 && ProcessInfo.processInfo.environment["APPLEFACTORY_PAUSE_DURING_COMMIT"] == "1" {
                    try checkCancellation(.now() + .seconds(10))
                }
            }
            // Editors can still write through an open file handle after its path has moved.
            for path in saved {
                guard try Self.digest(backup.appendingPathComponent(path)) == originals[path] else {
                    throw FactoryFailure(code: "setup.concurrent_edit", message: "Template file '\(path)' changed during setup.")
                }
            }
            try checkCancellation(.now())
        } catch {
            // Never replace an unexpected file during rollback. Keep all originals for recovery if blocked.
            var restored = true
            for path in installed.reversed() {
                do {
                    try TemplateManifestFile.requireFile(path, root: root.path)
                    guard try Self.digest(root.appendingPathComponent(path)) == stagedHashes[path] else {
                        restored = false
                        continue
                    }
                    let stagedURL = stage.appendingPathComponent(path)
                    try Self.move(root.appendingPathComponent(path), to: stagedURL)
                    if try Self.digest(stagedURL) != stagedHashes[path] { restored = false }
                } catch { restored = false }
            }
            for path in saved.reversed() {
                do {
                    try FileSystemSafe.assertNoSymlink(root: root.path, relativePath: path)
                    try Self.move(backup.appendingPathComponent(path), to: root.appendingPathComponent(path))
                } catch { restored = false }
            }
            for directory in newDirectories.reversed() {
                _ = rmdir(directory.path)
            }
            if !restored {
                preserveBackup = true
                throw FactoryFailure(code: "setup.rollback_blocked", message: "Rollback was blocked. Recovery files remain at \(workspace.path).")
            }
            throw error
        }

        // Drop empty directories only after the final cancellation point. User files keep their parents.
        var obsolete = Set<String>()
        for path in plan.filesToRemove {
            var directory = (path as NSString).deletingLastPathComponent
            while !directory.isEmpty {
                obsolete.insert(directory)
                directory = (directory as NSString).deletingLastPathComponent
            }
        }
        for directory in obsolete.sorted(by: { $0.count > $1.count }) {
            if (try? FileSystemSafe.assertNoSymlink(root: root.path, relativePath: directory)) != nil {
                _ = rmdir(root.appendingPathComponent(directory).path)
            }
        }
    }

    private static func move(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let reason = String(cString: strerror(errno))
            throw FactoryFailure(code: "setup.move_failed", message: "Cannot move '\(source.path)' to '\(destination.path)' (\(reason)).")
        }
    }
}
