import FactoryCore
import Foundation
import Testing

@Suite("Generator & PresetLoader")
struct GeneratorTests {

    private func repoRootPath() -> String {
        // Tests run inside Tools/FactoryCLI; walk up to repository root containing Templates/Presets/minimal.
        let fileURL = URL(fileURLWithPath: #filePath)
        return fileURL
            .deletingLastPathComponent() // FactoryCLITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // FactoryCLI
            .deletingLastPathComponent() // Tools
            .deletingLastPathComponent() // AppleFactory repo root
            .path
    }

    private func makeConfig(
        distribution: DistributionMode = .direct,
        sandbox: Bool = true,
        preset: PresetKind = .minimal,
        keepScaffolding: Bool = false,
        repository: RepositorySpec? = nil
    ) -> AppConfig {
        AppConfig(
            displayName: "Field Notes",
            moduleName: "FieldNotes",
            bundleID: "dev.example.FieldNotes",
            description: "Organize notes & ideas.",
            category: "public.app-category.productivity",
            copyrightHolder: "Moss & Pine",
            distribution: distribution,
            sandbox: sandbox,
            preset: preset,
            capabilities: [],
            integrations: [],
            keepScaffolding: keepScaffolding,
            repository: repository
        )
    }

    @Test("Destination path traversal, template root, and existing path collisions are rejected")
    func rejectsUnsafeDestinations() throws {
        let templateRoot = repoRootPath()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FactoryGenTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Traversal with '..'
        do {
            _ = try FileSystemSafe.validateDestinationPath("\(tempDir.path)/../escape", templateRoot: templateRoot)
            Issue.record("Expected traversal rejection")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "destination.path_traversal" })
        }

        // Inside template root
        do {
            _ = try FileSystemSafe.validateDestinationPath("\(templateRoot)/SubOutput", templateRoot: templateRoot)
            Issue.record("Expected inside-template rejection")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "destination.inside_template" })
        }

        // Existing directory collision
        let existingDir = tempDir.appendingPathComponent("Existing", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)
        do {
            _ = try FileSystemSafe.validateDestinationPath(existingDir.path, templateRoot: templateRoot)
            Issue.record("Expected existing destination rejection")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "destination.already_exists" })
        }

        // Symlink destination
        let symlinkDest = tempDir.appendingPathComponent("LinkDest")
        try FileManager.default.createSymbolicLink(at: symlinkDest, withDestinationURL: existingDir)
        do {
            _ = try FileSystemSafe.validateDestinationPath(symlinkDest.path, templateRoot: templateRoot)
            Issue.record("Expected symlink destination rejection")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "destination.symlink_forbidden" })
        }

        let nestedUnderSymlink = symlinkDest.appendingPathComponent("NewApp")
        do {
            _ = try FileSystemSafe.validateDestinationPath(nestedUnderSymlink.path, templateRoot: templateRoot)
            Issue.record("Expected symlink ancestor destination rejection")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "destination.symlink_forbidden" })
        }
    }

    @Test("Dry-run produces exact plan and creates nothing at destination")
    func dryRunLeavesDestinationUntouched() throws {
        let templateRoot = repoRootPath()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FactoryDryRun-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dest = tempDir.appendingPathComponent("FieldNotesApp")
        let config = makeConfig(distribution: .appstore, sandbox: true, preset: .minimal, keepScaffolding: false)
        let plan = try Generator.executeInit(
            config: config,
            templateRoot: templateRoot,
            rawDestination: dest.path,
            dryRun: true
        )

        #expect(plan.dryRun == true)
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        #expect(plan.filesToCreate.contains("Sources/FieldNotes/FieldNotesApp.swift"))
        #expect(plan.filesToCreate.contains("Sources/FieldNotesCore/AppIdentity.swift"))
        #expect(plan.filesToCreate.contains("Sources/FieldNotesCore/Support/AppResourceBundle.swift"))
        #expect(!plan.filesToCreate.contains { $0.contains("Greeting") })
        #expect(plan.filesToRemove.contains(".github/workflows/rebrand-smoke.yml"))
        #expect(plan.filesToRemove.contains(".github/workflows/matrix.yml"))
        #expect(plan.filesToRemove.contains(".github/workflows/release.yml"))
        #expect(plan.filesToRemove.contains("Scripts/factory"))
    }

    @Test("Every preset and integration import is reserved against module shadowing")
    func importCollisions() throws {
        let root = URL(fileURLWithPath: repoRootPath())
        let data = try Data(contentsOf: root.appendingPathComponent("Scripts/lib/template-manifest.json"))
        let inventory = try JSONDecoder().decode(TemplateManifestFile.self, from: data)
        var imports = Set<String>()
        for path in inventory.scaffoldingFiles.keys
        where path.hasSuffix(".swift") && (path.hasPrefix("Templates/Presets/") || path.hasPrefix("Templates/Integrations/")) {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            for line in source.split(separator: "\n") {
                let words = line.split(whereSeparator: \.isWhitespace)
                guard let index = words.firstIndex(of: "import"),
                      let name = words.dropFirst(index + 1).first,
                      !name.hasPrefix("__MODULE__") else { continue }
                imports.insert(String(name))
            }
        }
        #expect(imports.contains("SwiftUI"))
        #expect(imports.contains("FoundationModels"))
        for module in imports {
            #expect(ConfigValidator.moduleNameValidationError(module) != nil, "Unprotected import: \(module)")
        }
    }

    @Test("Minimal preset renders valid Swift files free of Greeting and AppTemplate")
    func minimalPresetRender() throws {
        let templateRoot = repoRootPath()
        let manifest = try PresetLoader.loadPreset(kind: .minimal, templateRoot: templateRoot)
        #expect(manifest.id == "minimal")
        #expect(manifest.supportedIntegrations.isEmpty)

        let config = makeConfig()
        let rendered = try PresetLoader.renderPresetFiles(manifest: manifest, config: config)
        let paths = Set(rendered.map(\.relativePath))
        #expect(paths.contains("Package.swift"))
        #expect(paths.contains("Sources/FieldNotes/FieldNotesApp.swift"))
        #expect(paths.contains("Sources/FieldNotes/ContentView.swift"))
        #expect(paths.contains("Sources/FieldNotesCore/AppIdentity.swift"))
        #expect(paths.contains("Sources/FieldNotesCore/Support/AppResourceBundle.swift"))
        #expect(paths.contains("Tests/FieldNotesCoreTests/AppIdentityTests.swift"))
        #expect(paths.contains("Tests/FieldNotesTests/FieldNotesAppTests.swift"))

        for file in rendered {
            let text = String(data: file.data, encoding: .utf8) ?? ""
            #expect(!text.contains("AppTemplate"))
            #expect(!text.contains("Greeting"))
            #expect(!text.contains("__MODULE__"))
            #expect(!text.contains("__BUNDLE_ID__"))
        }
    }
}
