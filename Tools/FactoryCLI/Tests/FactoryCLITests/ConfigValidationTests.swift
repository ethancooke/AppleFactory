import FactoryCore
import Foundation
import Testing

@Suite("ConfigSchema Validation")
struct ConfigValidationTests {

    private func baseConfigJSON(_ overrides: [String: Any] = [:]) throws -> Data {
        var obj: [String: Any] = [
            "schemaVersion": 1,
            "displayName": "Field Notes",
            "moduleName": "FieldNotes",
            "bundleID": "dev.example.FieldNotes",
            "description": "Organize notes & ideas.",
            "category": "public.app-category.productivity",
            "copyrightHolder": "Moss & Pine",
            "distribution": "direct",
            "sandbox": true,
            "preset": "minimal",
            "capabilities": [],
            "integrations": [],
            "keepScaffolding": false,
            "repository": NSNull(),
        ]
        for (k, v) in overrides {
            obj[k] = v
        }
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }

    @Test("Valid minimal direct sandboxed config passes validation")
    func validMinimalConfig() throws {
        let data = try baseConfigJSON()
        let config = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
        #expect(config.schemaVersion == 1)
        #expect(config.displayName == "Field Notes")
        #expect(config.moduleName == "FieldNotes")
        #expect(config.bundleID == "dev.example.FieldNotes")
        #expect(config.bundlePrefix == "dev.example")
        #expect(config.copyrightHolder == "Moss & Pine")
        #expect(config.distribution == .direct)
        #expect(config.sandbox == true)
        #expect(config.preset == .minimal)
        #expect(config.keepScaffolding == false)
        #expect(config.repository == nil)
    }

    @Test("Omitted or null copyrightHolder defaults to displayName contributors")
    func defaultCopyrightHolder() throws {
        let data = try baseConfigJSON(["copyrightHolder": NSNull()])
        let config = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
        #expect(config.copyrightHolder == "Field Notes contributors")
    }

    @Test("Accepts capabilities as bare string and typed object")
    func capabilitiesFormats() throws {
        let data = try baseConfigJSON([
            "capabilities": [
                "network-client",
                ["id": "camera", "reason": "Capture \"document\" scans."],
            ]
        ])
        let config = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
        #expect(config.capabilities.count == 2)
        #expect(config.capabilities[0] == CapabilitySpec(id: "network-client", reason: nil))
        #expect(config.capabilities[1] == CapabilitySpec(id: "camera", reason: "Capture \"document\" scans."))
    }

    @Test("Rejects unsupported schemaVersion and non-integer schemaVersion")
    func rejectsInvalidSchemaVersion() throws {
        for bad in [2 as Any, 0, "1", true] {
            let data = try baseConfigJSON(["schemaVersion": bad])
            do {
                _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
                Issue.record("Expected failure for schemaVersion=\(bad)")
            } catch let err as FactoryFailure {
                #expect(err.diagnostics.contains { $0.field == "schemaVersion" })
            }
        }
    }

    @Test("Rejects unknown top-level keys with actionable field error")
    func rejectsUnknownTopLevelKeys() throws {
        let data = try baseConfigJSON(["unexpectedField": "hello"])
        do {
            _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
            Issue.record("Expected unknown key rejection")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "config.unknown_key" && $0.field == "unexpectedField" })
        }
    }

    @Test("Rejects secret-like keys without echoing secret values")
    func rejectsSecretKeysWithoutEchoingValues() throws {
        let secretPayload = "ghp_SUPER_SECRET_DO_NOT_ECHO_12345"
        for key in ["token", "password", "secret", "apiKey", "signingIdentity", "certificate", "notaryPassword"] {
            let data = try baseConfigJSON([key: secretPayload])
            do {
                _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
                Issue.record("Expected secret key rejection for \(key)")
            } catch let err as FactoryFailure {
                #expect(err.diagnostics.contains { $0.code == "config.secret_key_forbidden" && $0.field == key })
                for diag in err.diagnostics {
                    #expect(!diag.message.contains(secretPayload))
                }
            }
        }
    }

    @Test("Rejects invalid bundle IDs even when moduleName is valid")
    func rejectsInvalidBundleIDs() throws {
        for badID in ["com.example.My_App", "singlelabel", "com..example.App", "-bad.id", "com.bad-.id", "com.example.AppTemplate"] {
            let data = try baseConfigJSON(["moduleName": "My_App", "bundleID": badID])
            do {
                _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
                Issue.record("Expected invalid bundleID rejection for \(badID)")
            } catch let err as FactoryFailure {
                #expect(err.diagnostics.contains { $0.code == "config.invalid_bundle_id" && $0.field == "bundleID" })
            }
        }
    }

    @Test("Rejects invalid module names including Swift keywords and AppTemplate")
    func rejectsInvalidModuleNames() throws {
        for badMod in ["class", "struct", "AppTemplate", "Field-Notes", "123App", ""] {
            let data = try baseConfigJSON(["moduleName": badMod])
            do {
                _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
                Issue.record("Expected invalid moduleName rejection for \(badMod)")
            } catch let err as FactoryFailure {
                #expect(err.diagnostics.contains { $0.code == "config.invalid_module_name" && $0.field == "moduleName" })
            }
        }
    }

    @Test("Module collisions offer a buildable alternative without renaming the product")
    func rejectsModuleCollisions() throws {
        for name in ["SwiftUI", "swiftui", "AppKit", "Foundation", "AppIntents", "FoundationModels",
                     "Testing", "Observation", "OS", "XCTest", "AppTemplateCore", "AppTemplateTests"] {
            let invalid = try baseConfigJSON(["moduleName": name, "displayName": name])
            do {
                _ = try ConfigValidator.parseAndValidate(data: invalid, validateExternalCapabilities: false)
                Issue.record("Expected module collision for \(name)")
            } catch let failure as FactoryFailure {
                #expect(failure.diagnostics.contains {
                    $0.field == "moduleName" && $0.code == "config.invalid_module_name" && $0.message.contains(name + "App")
                })
            }
            let suggested = ConfigValidator.suggestModuleName(from: name)
            let valid = try baseConfigJSON(["moduleName": suggested, "displayName": name])
            let config = try ConfigValidator.parseAndValidate(data: valid, validateExternalCapabilities: false)
            #expect(config.displayName == name)
        }
    }

    @Test("Rejects appstore distribution with sandbox false")
    func rejectsAppStoreUnsandboxed() throws {
        let data = try baseConfigJSON(["distribution": "appstore", "sandbox": false])
        do {
            _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
            Issue.record("Expected conflicting profile error")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "config.conflicting_profile" && $0.field == "sandbox" })
        }
    }

    @Test("Rejects non-boolean sandbox value")
    func rejectsNonBoolSandbox() throws {
        let data = try baseConfigJSON(["sandbox": 1])
        do {
            _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
            Issue.record("Expected type error for numeric sandbox")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "config.invalid_type" && $0.field == "sandbox" })
        }
    }

    @Test("Rejects integrations on minimal preset and unknown integration names")
    func rejectsInvalidIntegrations() throws {
        let minimalInt = try baseConfigJSON(["preset": "minimal", "integrations": ["appIntents"]])
        do {
            _ = try ConfigValidator.parseAndValidate(data: minimalInt, validateExternalCapabilities: false)
            Issue.record("Expected minimal preset integration error")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "config.unsupported_integration" && $0.field == "integrations" })
        }

        let unknownInt = try baseConfigJSON(["preset": "desktop", "integrations": ["cloudSync"]])
        do {
            _ = try ConfigValidator.parseAndValidate(data: unknownInt, validateExternalCapabilities: false)
            Issue.record("Expected unknown integration error")
        } catch let err as FactoryFailure {
            #expect(err.diagnostics.contains { $0.code == "config.invalid_integration" && $0.field == "integrations[0]" })
        }
    }

    @Test("Rejects malformed or placeholder repositories")
    func rejectsBadRepositories() throws {
        for badRepo in ["OWNER/FieldNotes", "https://token@github.com/acme/app", "acme/app/extra", "../evil"] {
            let data = try baseConfigJSON(["repository": badRepo])
            do {
                _ = try ConfigValidator.parseAndValidate(data: data, validateExternalCapabilities: false)
                Issue.record("Expected invalid repository rejection for \(badRepo)")
            } catch let err as FactoryFailure {
                #expect(err.diagnostics.contains { $0.code == "config.invalid_repository" && $0.field == "repository" })
            }
        }
    }

    @Test("Suggests valid Swift module names and bundle segments")
    func suggestions() {
        #expect(ConfigValidator.suggestModuleName(from: "Field Notes") == "FieldNotes")
        #expect(ConfigValidator.suggestModuleName(from: "123 Notes") == "App123Notes")
        #expect(ConfigValidator.suggestModuleName(from: "AppTemplate") == "AppTemplateApp")
        #expect(ConfigValidator.suggestBundleSegment(from: "My_App") == "My-App")
    }
}
