import FactoryCore
import Foundation
import Testing

@Suite("Doctor and JSON Output")
struct DoctorAndOutputTests {

    @Test("Parses Swift version strings accurately")
    func parsesSwiftVersions() {
        let v1 = Doctor.parseSwiftVersion(from: "Apple Swift version 6.3.2 (swiftlang-6.3.2.1.108)")
        #expect(v1?.major == 6 && v1?.minor == 3)

        let v2 = Doctor.parseSwiftVersion(from: "Swift version 6.2 (swift-6.2-RELEASE)")
        #expect(v2?.major == 6 && v2?.minor == 2)

        let v3 = Doctor.parseSwiftVersion(from: "not a swift version")
        #expect(v3 == nil)
    }

    @Test("Doctor checks local host offline")
    func doctorRunsOffline() {
        let report = Doctor.run()
        #expect(!report.host.architecture.isEmpty)
        #expect(!report.host.osVersion.isEmpty)
        #expect(!report.checks.isEmpty)
        #expect(report.checks.contains { $0.name == "codesign" })
        #expect(report.checks.contains { $0.name == "plutil" })
        #expect(report.checks.contains { $0.name == "lipo" })
        #expect(report.checks.contains { $0.name == "hdiutil" })
        #expect(report.checks.contains { $0.name == "shasum" })
        #expect(report.checks.contains { $0.name == "ditto" })
    }

    @Test("CLIResponse encodes stable deterministic JSON")
    func responseJSONEnvelope() throws {
        let resp = CLIResponse(
            command: "validate-config",
            status: "error",
            exitCode: 1,
            paths: ["config": "/tmp/example.json"],
            diagnostics: [
                Diagnostic(severity: .error, code: "config.invalid_bundle_id", field: "bundleID", message: "Invalid bundle ID.")
            ]
        )
        let json1 = try resp.encodeJSON()
        let json2 = try resp.encodeJSON()
        #expect(json1 == json2)

        let parsed = try JSONSerialization.jsonObject(with: Data(json1.utf8)) as? [String: Any]
        #expect(parsed?["schemaVersion"] as? Int == 1)
        #expect(parsed?["command"] as? String == "validate-config")
        #expect(parsed?["status"] as? String == "error")
        #expect(parsed?["exitCode"] as? Int == 1)
    }

    @Test("SubprocessRunner preserves exact NFC UTF-8 arguments without NFD decomposition")
    func subprocessPreservesNFCUnicode() throws {
        let input = "Atelier Café"
        let res = try SubprocessRunner.run(
            executable: "/bin/echo",
            arguments: ["-n", input]
        )
        #expect(res.exitCode == 0)
        #expect(Array(res.stdout.utf8) == Array(input.utf8))
    }
}
