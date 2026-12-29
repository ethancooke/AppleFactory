import FactoryCore
import Foundation
import Testing

@Suite("DocRenderer")
struct DocRendererTests {

    private func sampleConfig(
        distribution: DistributionMode = .direct,
        sandbox: Bool = true,
        preset: PresetKind = .minimal,
        capabilities: [CapabilitySpec] = [],
        repository: RepositorySpec? = nil
    ) -> AppConfig {
        AppConfig(
            displayName: "Field Notes",
            moduleName: "FieldNotes",
            bundleID: "dev.example.FieldNotes",
            description: "Organize notes & ideas. \"Fast\" | C:\\path Café",
            category: "public.app-category.productivity",
            copyrightHolder: "Moss & Pine",
            distribution: distribution,
            sandbox: sandbox,
            preset: preset,
            capabilities: capabilities,
            integrations: [],
            keepScaffolding: false,
            repository: repository
        )
    }

    @Test("Minimal direct sandboxed docs preserve literal metadata and omit Greeting")
    func minimalDirectSandboxedDocs() {
        let cfg = sampleConfig()
        let readme = DocRenderer.renderReadme(config: cfg)
        let agents = DocRenderer.renderAgents(config: cfg)
        let privacy = DocRenderer.renderPrivacy(config: cfg)
        let security = DocRenderer.renderSecurity(config: cfg)
        let notice = DocRenderer.renderNotice(config: cfg)
        let gettingStarted = DocRenderer.renderGettingStarted(config: cfg)
        let architecture = DocRenderer.renderArchitecture(config: cfg)
        let releasing = DocRenderer.renderReleasing(config: cfg)

        #expect(readme.contains("# Field Notes"))
        #expect(readme.contains("Organize notes & ideas. \"Fast\" | C:\\path Café"))
        #expect(readme.contains("Moss & Pine"))
        #expect(readme.contains("Deployment target:"))
        #expect(readme.contains("Build host:"))

        #expect(agents.contains("FieldNotes"))
        #expect(agents.contains("`minimal`"))
        #expect(!agents.contains("Greeting"))

        #expect(privacy.contains("com.apple.security.app-sandbox = true"))
        #expect(privacy.contains("offline-by-default"))

        #expect(security.contains("Moss & Pine"))
        #expect(!security.contains("ethancooke/AppleFactory"))
        #expect(!security.contains("OWNER/"))

        #expect(notice.contains("Field Notes"))
        #expect(notice.contains("Copyright 2026 Moss & Pine"))
        #expect(notice.contains("AppleFactory"))
        #expect(notice.contains("Apache License, Version 2.0"))

        #expect(!gettingStarted.contains("Greeting"))
        #expect(gettingStarted.contains("Build host:"))
        #expect(gettingStarted.contains("Deployment target:"))

        #expect(!architecture.contains("Greeting"))
        #expect(architecture.contains("AppIdentity"))
        #expect(architecture.contains("AppResourceBundle"))

        #expect(releasing.contains(".github/workflows/release.yml"))
        #expect(releasing.contains("com.apple.security.app-sandbox = true"))
    }

    @Test("App Store docs omit release workflow link and state manual Xcode Archive")
    func appStoreDocs() {
        let cfg = sampleConfig(
            distribution: .appstore,
            sandbox: true,
            repository: RepositorySpec(owner: "moss-pine", name: "field-notes")
        )
        let releasing = DocRenderer.renderReleasing(config: cfg)
        let security = DocRenderer.renderSecurity(config: cfg)
        let readme = DocRenderer.renderReadme(config: cfg)

        #expect(releasing.contains("Mac App Store preparation"))
        #expect(releasing.contains("App Store Connect"))
        #expect(releasing.contains("Product ▸ Archive"))
        #expect(!releasing.contains("](../.github/workflows/release.yml)"))
        #expect(!security.contains("](.github/workflows/release.yml)"))
        #expect(security.contains("https://github.com/moss-pine/field-notes/security/advisories/new"))
        #expect(readme.contains("App Store Connect"))
    }

    @Test("Direct unsandboxed privacy doc accurately discloses disabled sandbox")
    func directUnsandboxedPrivacyDoc() {
        let cfg = sampleConfig(
            distribution: .direct,
            sandbox: false,
            capabilities: [CapabilitySpec(id: "camera", reason: "Scan printed pages.")]
        )
        let privacy = DocRenderer.renderPrivacy(config: cfg)
        #expect(privacy.contains("com.apple.security.app-sandbox = false"))
        #expect(privacy.contains("`camera`"))
        #expect(privacy.contains("Scan printed pages."))
    }

    @Test("Info.plist copyright avoids double period when holder ends with period")
    func trailingPeriodCopyright() {
        #expect(DocRenderer.infoPlistCopyright(holder: "Acme Inc.") == "Copyright 2026 Acme Inc. Apache License 2.0.")
        #expect(DocRenderer.infoPlistCopyright(holder: "Moss & Pine") == "Copyright 2026 Moss & Pine. Apache License 2.0.")
    }
}
