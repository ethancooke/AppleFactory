import Foundation

public struct RenderedDocContext: Sendable {
    public let hasDevAppScript: Bool
    public let hasPrivacyTool: Bool
    public let hasAssembleBundle: Bool

    public init(
        hasDevAppScript: Bool = false,
        hasPrivacyTool: Bool = false,
        hasAssembleBundle: Bool = true
    ) {
        self.hasDevAppScript = hasDevAppScript
        self.hasPrivacyTool = hasPrivacyTool
        self.hasAssembleBundle = hasAssembleBundle
    }
}

public enum DocRenderer {
    public static func copyrightLine(holder: String, year: String = "2026") -> String {
        "Copyright \(year) \(holder)"
    }

    public static func infoPlistCopyright(holder: String, year: String = "2026") -> String {
        if holder.hasSuffix(".") {
            return "Copyright \(year) \(holder) Apache License 2.0."
        }
        return "Copyright \(year) \(holder). Apache License 2.0."
    }

    public static func renderReadme(config: AppConfig, context: RenderedDocContext = RenderedDocContext()) -> String {
        let postureLine: String
        if config.distribution == .appstore {
            postureLine = "Configured for **Mac App Store preparation** with App Sandbox enabled (`com.apple.security.app-sandbox = true`). App Store builds must be archived in Xcode and uploaded via App Store Connect — see [`docs/RELEASING.md`](docs/RELEASING.md)."
        } else if config.sandbox {
            postureLine = "Configured for **direct distribution** with App Sandbox (`com.apple.security.app-sandbox = true`) and hardened runtime. To produce a signed, notarized `.app`/`.dmg`, run [`Scripts/release.sh`](Scripts/release.sh) — see [`docs/RELEASING.md`](docs/RELEASING.md)."
        } else {
            postureLine = "Configured for **direct distribution (non-sandboxed)** (`com.apple.security.app-sandbox = false`) with hardened runtime. To produce a signed, notarized `.app`/`.dmg`, run [`Scripts/release.sh`](Scripts/release.sh) — see [`docs/RELEASING.md`](docs/RELEASING.md)."
        }

        let devAppLine = context.hasDevAppScript
            ? "\nbash Scripts/dev-app.sh --open # launch a local ad-hoc signed .app bundle"
            : ""

        return """
        # \(config.displayName)

        \(config.description)

        [![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)
        [![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#requirements)
        [![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-orange?logo=apple)](#requirements)
        [![Swift 6](https://img.shields.io/badge/Swift-6-orange?logo=swift)](Package.swift)

        ---

        ## Requirements

        - **Deployment target:** Apple Silicon Mac (`arm64`) running **macOS 14 Sonoma** or later.
        - **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain).

        ## Building from source

        ```bash
        swift build             # debug build
        swift build -c release  # release build
        swift test              # Swift Testing unit suites
        swift run \(config.moduleName)          # launch bare executable (not a .app bundle)\(devAppLine)
        Scripts/verify.sh       # quiet debug + release + test gate
        xed .                   # open in Xcode
        ```

        ## Distribution & privacy

        - **Preset:** `\(config.preset.rawValue)`
        - **Distribution:** \(postureLine)

        See [`PRIVACY.md`](PRIVACY.md) for privacy disclosures, [`docs/GETTING_STARTED.md`](docs/GETTING_STARTED.md)
        for a local walkthrough, [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) for feature recipes, and
        [`docs/RELEASING.md`](docs/RELEASING.md) for distribution instructions.

        ## License

        \(copyrightLine(holder: config.copyrightHolder)). Licensed under [Apache License 2.0](LICENSE).
        """ + "\n"
    }

    public static func renderClaude(config: AppConfig) -> String {
        """
        # CLAUDE.md

        Guidance for Claude Code working on **\(config.displayName)**.

        - Build/test commands, Swift 6 conventions, and the layout cheat sheet: [AGENTS.md](AGENTS.md).
        - How to add features (recipes + anti-patterns): [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
        - Product/design decisions (privacy-first, least privilege, safe-by-default): [docs/PRINCIPLES.md](docs/PRINCIPLES.md).
        - Privacy disclosures and declared capabilities: [PRIVACY.md](PRIVACY.md).

        Run `Scripts/verify.sh` (build + release build + tests) before finishing a task.
        """ + "\n"
    }

    public static func renderAgents(config: AppConfig, context: RenderedDocContext = RenderedDocContext()) -> String {
        let distText = distributionSummaryMarkdown(config: config, releasingLink: "docs/RELEASING.md")

        let devAppCmd = context.hasDevAppScript
            ? "\n- Run bundled debug `.app` (local ad-hoc signed): `Scripts/dev-app.sh --open`"
            : ""

        let releaseCmd: String
        if config.distribution == .appstore {
            releaseCmd = "- Local `.app` bundle inspection (not for App Store upload): `bash Scripts/release.sh` (use Xcode Archive for App Store Connect)"
        } else {
            releaseCmd = "- Build a local package with `bash Scripts/release.sh --mode local`. For Developer ID distribution use `--mode release`."
        }

        let sourceLayoutLine: String
        let coreLayoutLine: String
        let testLayoutLine: String
        switch config.preset {
        case .minimal:
            sourceLayoutLine = "- `Sources/\(config.moduleName)` — `@main` SwiftUI app (`\(config.moduleName)App`), minimal `ContentView`, and `Support/AppDelegate`."
            coreLayoutLine = "- `Sources/\(config.moduleName)Core` — UI-agnostic `AppIdentity` value type and `Support/AppResourceBundle` (no `SwiftUI`/`AppKit`)."
            testLayoutLine = "- `Tests/\(config.moduleName)Tests` — `@MainActor` Swift Testing suites for the app target."
        case .desktop:
            sourceLayoutLine = "- `Sources/\(config.moduleName)` — `@main` SwiftUI app, views, `@Observable` view models, and `Support/AppDelegate`."
            coreLayoutLine = "- `Sources/\(config.moduleName)Core` — UI-agnostic models, actor-isolated services, and `Support/AppResourceBundle` (no `SwiftUI`/`AppKit`)."
            testLayoutLine = "- `Tests/\(config.moduleName)Tests` — `@MainActor` Swift Testing suites for the app target."
        case .menuBar:
            sourceLayoutLine = "- `Sources/\(config.moduleName)` — `@main` menu bar SwiftUI app, views, and lifecycle support."
            coreLayoutLine = "- `Sources/\(config.moduleName)Core` — UI-agnostic models, services, and `Support/AppResourceBundle` (no `SwiftUI`/`AppKit`)."
            testLayoutLine = "- `Tests/\(config.moduleName)Tests` — `@MainActor` Swift Testing suites for the app target."
        }

        var scriptEntries = [
            "`add-permission.sh` (Info.plist + entitlement from catalog)",
            "`lib/plist_tool.swift` (typed plist validator/writer)",
        ]
        if context.hasPrivacyTool {
            scriptEntries.append("`lib/privacy_tool.swift` (capability & privacy audit)")
        }
        if context.hasAssembleBundle {
            scriptEntries.append("`lib/assemble-bundle.sh` (portable `.app` assembly)")
        }
        if context.hasDevAppScript {
            scriptEntries.append("`dev-app.sh` (local bundled debug launcher)")
        }
        scriptEntries.append(contentsOf: [
            "`verify.sh` (quiet build+test gate)",
            "`format.sh` (optional Swift formatting)",
            "`check-updates.sh` (maintenance audit)",
            "`social-preview.swift` (1280x640 banner generator)",
            "`release.sh` (bundle packaging)",
        ])
        let scriptsLine = "- `Scripts/` — " + scriptEntries.joined(separator: ", ") + "."

        return """
        # AGENTS.md — guidance for AI coding agents

        ## Project

        \(config.displayName) — \(config.description)

        - **Preset:** `\(config.preset.rawValue)`
        - **Deployment target:** Apple Silicon (`arm64`), macOS 14+.
        - **Build host:** Apple Silicon Mac with Xcode 26+ (Swift 6.2+ toolchain).
        - **Architecture:** Swift 6 strict concurrency, SwiftUI-first, Swift Package Manager layout.

        ## Commands

        - Build (debug): `swift build`
        - Build (release): `swift build -c release`
        - Run the GUI (bare executable): `swift run \(config.moduleName)`\(devAppCmd)
        - Run all tests: `swift test`
        - Run core tests only: `swift test --filter \(config.moduleName)CoreTests`
        - Open in Xcode: `xed .`
        - Verify (build + release build + test, quiet): `Scripts/verify.sh` (`--quick` skips release build)
        - Maintenance audit: `Scripts/check-updates.sh` (see [`docs/MAINTAINING.md`](docs/MAINTAINING.md))
        - Add a permission: `Scripts/add-permission.sh <permission> "<reason>"` (`--list` shows supported slugs)
        - Format Swift (optional, not a gate): `Scripts/format.sh` (`--lint` to check only)
        \(releaseCmd)

        The only hard gate is the Swift 6 compiler in strict concurrency mode (`swift build`) and passing
        Swift Testing suites (`swift test`). Always ensure `swift build` and `swift test` pass before
        finishing a task.

        ## Conventions

        - **Swift 6 strict concurrency**: prefer `actor` for mutable state; make model types `Sendable`
          structs/enums. No global mutable state. The app target defaults to `@MainActor` isolation
          (Xcode 26 / Swift 6.2); `\(config.moduleName)Core` stays nonisolated.
        - **UI uses the `@Observable` macro** (macOS 14+) — not `ObservableObject`/`@Published`.
        - **No comments in source unless they explain non-obvious *why*.** No emoji in source.
        - **Keep the core UI-agnostic**: `\(config.moduleName)Core` must not import `SwiftUI`/`AppKit`.
          UI lives only in the `\(config.moduleName)` executable target.
        - **No XML comments in `Resources/Entitlements.plist`** (`codesign` rejects them).
        - **Adding a feature?** See [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md).
        - **Product/design decisions** follow [`docs/PRINCIPLES.md`](docs/PRINCIPLES.md): privacy-first,
          offline-by-default, least privilege, safe-by-default.

        ## Layout cheat sheet

        \(sourceLayoutLine)
        \(coreLayoutLine)
        - `Tests/\(config.moduleName)CoreTests` — Swift Testing suites for the core library.
        \(testLayoutLine)
        - `Resources/` — `Info.plist`, `Entitlements.plist`, and app icon for the assembled `.app`.
        \(scriptsLine)
        - `docs/` — architecture, development recipes, releasing, getting started, maintaining, principles.

        ## Distribution

        \(distText)

        ## Capabilities

        See [PRIVACY.md](PRIVACY.md) for the current permissions and network access.

        ## When extending

        - Add SPM dependencies in `Package.swift` and list their licenses in `NOTICE`.
        - Add new library targets beside `\(config.moduleName)Core` and keep them UI-agnostic.
        - Use `Scripts/add-permission.sh` to add matching `NS*UsageDescription` keys in
          `Resources/Info.plist` and entitlements in `Resources/Entitlements.plist`, and update
          [`PRIVACY.md`](PRIVACY.md).
        """ + "\n"
    }

    public static func renderPrivacy(config: AppConfig) -> String {
        let sandboxBehavior: String
        if config.sandbox {
            sandboxBehavior = "OS-level **App Sandbox** is **enabled** (`com.apple.security.app-sandbox = true` in `Resources/Entitlements.plist`). macOS restricts file system, hardware, and network access to explicitly granted entitlements and user-approved permissions."
        } else {
            sandboxBehavior = "OS-level **App Sandbox** is **disabled** (`com.apple.security.app-sandbox = false` in `Resources/Entitlements.plist`) for direct non-sandboxed utility distribution. The app still follows least-privilege behavior by making no network requests and collecting no user data by default, but OS sandbox containment is not enforced."
        }

        let distributionText = config.distribution == .appstore
            ? "Mac App Store preparation (`appstore`, sandbox enabled)"
            : (config.sandbox ? "Direct distribution (`direct`, sandbox enabled)" : "Direct distribution (`direct`, sandbox disabled)")

        let permissions = config.capabilities.sorted { $0.id < $1.id }.map { cap in
            let purpose = cap.reason.map {
                $0.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
            }
            return "- `\(cap.id)`" + (purpose.map { " — " + $0 } ?? "")
        }
        let network = config.capabilities.contains { $0.id == "network-client" }
            ? "The network client entitlement permits outgoing connections."
            : "No network entitlements are enabled."

        return """
        # Privacy Policy — \(config.displayName)

        \(config.displayName) is built to be **offline-by-default** and **private by design**.

        ## App behavior vs. OS enforcement

        - **Distribution profile:** \(distributionText).
        - **OS enforcement:** \(sandboxBehavior)
        - **App behavior:** \(config.displayName) runs locally on your Mac and does not transmit user data to external servers unless you explicitly add and disclose network functionality.

        ## Data accessed & declared capabilities

        These declarations describe allowed access. Review actual data use separately.
        The starter app collects no analytics or telemetry.

        <!-- BEGIN GENERATED PERMISSIONS -->
        \(network)

        \(permissions.isEmpty ? "No catalog permissions are configured." : permissions.joined(separator: "\n"))
        <!-- END GENERATED PERMISSIONS -->

        Keep custom disclosures outside the generated section. Use `Scripts/add-permission.sh`
        to change permissions or `Scripts/add-permission.sh --remove <slug>` to revoke one.
        Review any network destinations, payloads, retention and user controls before release.

        ## Storage, retention, and deletion

        - By default, \(config.displayName) stores no user content outside standard macOS application state.
        - If you add persistence, document where files are stored, how long they are kept, and how users can export or delete them.

        ## Permissions, denial, and revocation

        - macOS prompts users before granting protected capabilities declared in `Resources/Info.plist`.
        - Users can deny any permission prompt or revoke access at any time in **System Settings ▸ Privacy & Security**.
        - Keep this document and any `PrivacyInfo.xcprivacy` manifest accurate whenever you add capabilities, network connections, or third-party SDKs (listed in [`NOTICE`](NOTICE)).
        """ + "\n"
    }

    public static func renderSecurity(config: AppConfig) -> String {
        let reportSection: String
        if let repo = config.repository {
            reportSection = """
            Please report security issues privately using GitHub's **private vulnerability reporting** at
            `https://github.com/\(repo.fullName)/security/advisories/new` (the repository's **Security** tab
            -> **"Report a vulnerability"**) rather than opening a public issue.
            """
        } else {
            reportSection = """
            Please report security vulnerabilities privately to **\(config.copyrightHolder)** rather than
            filing a public issue, so a fix can be prepared before public disclosure. Configure your
            repository's private vulnerability reporting channel once hosting is set up.
            """
        }

        let scopeLines: String
        if config.distribution == .appstore {
            scopeLines = """
            - Vulnerabilities in `\(config.displayName)` source code (`Sources/\(config.moduleName)/` and `Sources/\(config.moduleName)Core/`).
            - Misconfigured entitlements in [`Resources/Entitlements.plist`](Resources/Entitlements.plist) or `Resources/Info.plist` that weaken App Sandbox isolation.
            - Local packaging defects in [`Scripts/release.sh`](Scripts/release.sh).
            """
        } else {
            scopeLines = """
            - Vulnerabilities in `\(config.displayName)` source code (`Sources/\(config.moduleName)/` and `Sources/\(config.moduleName)Core/`).
            - Weaknesses in [`Scripts/release.sh`](Scripts/release.sh) or [`.github/workflows/release.yml`](.github/workflows/release.yml) that could produce a mis-signed or mis-notarized bundle.
            - Incorrect entitlements or hardened-runtime configuration in [`Resources/Entitlements.plist`](Resources/Entitlements.plist).
            """
        }

        return """
        # Security Policy — \(config.displayName)

        ## Reporting a vulnerability

        \(reportSection)

        ## Scope

        \(scopeLines)

        ## Supported versions

        Only the **latest** release of \(config.displayName) is supported with security fixes.
        """ + "\n"
    }

    public static func renderNotice(config: AppConfig) -> String {
        """
        \(config.displayName)
        \(copyrightLine(holder: config.copyrightHolder))

        This product is licensed under the Apache License, Version 2.0 (the "License"); you may not use
        this product except in compliance with the License. A copy of the License is in the LICENSE file
        and at http://www.apache.org/licenses/LICENSE-2.0.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, express or implied (see Apache
        License sections 7-8).

        ----------------------------------------------------------------------
        Third-party code
        ----------------------------------------------------------------------

        This application bundles no third-party source or binary dependencies by default. It links only
        against Apple system frameworks (Foundation, SwiftUI, AppKit). When you add dependencies, list
        them here with their licenses and attribution.

        ----------------------------------------------------------------------
        Acknowledgements
        ----------------------------------------------------------------------

        This project was scaffolded from the AppleFactory macOS app template.
        """ + "\n"
    }

    public static func renderLicense(from existingLicense: String, config: AppConfig) -> String {
        let holder = config.copyrightHolder
        var result = existingLicense
        let targets = Array(Set([
            "\(config.displayName) contributors",
            "\(config.moduleName) contributors",
            "AppTemplate contributors",
        ])).sorted { $0.count > $1.count }
        for target in targets {
            if result.contains(target) {
                result = result.replacingOccurrences(of: target, with: holder)
                break
            }
        }
        return result
    }

    public static func renderGettingStarted(
        config: AppConfig,
        context: RenderedDocContext = RenderedDocContext()
    ) -> String {
        let writeSection: String
        switch config.preset {
        case .minimal:
            writeSection = """
            - Add your domain models and actor-isolated services alongside `AppIdentity` in
              `Sources/\(config.moduleName)Core/` (keep Core free of `SwiftUI`/`AppKit`).
            - Build your interface starting from `ContentView` in `Sources/\(config.moduleName)/`.
            - Use `Scripts/add-permission.sh <slug> "<reason>"` to add `NS*UsageDescription` keys to
              `Resources/Info.plist` and matching entitlements to `Resources/Entitlements.plist`.
            - Add SPM dependencies in `Package.swift` and list their licenses in [`NOTICE`](../NOTICE).
            """
        case .desktop:
            writeSection = """
            - Extend or replace the core types in `Sources/\(config.moduleName)Core/` (keep Core free of
              `SwiftUI`/`AppKit`).
            - Update the SwiftUI scenes and views in `Sources/\(config.moduleName)/`.
            - Use `Scripts/add-permission.sh <slug> "<reason>"` to add `NS*UsageDescription` keys to
              `Resources/Info.plist` and matching entitlements to `Resources/Entitlements.plist`.
            - Add SPM dependencies in `Package.swift` and list their licenses in [`NOTICE`](../NOTICE).
            """
        case .menuBar:
            writeSection = """
            - Extend the core types in `Sources/\(config.moduleName)Core/` (keep Core free of
              `SwiftUI`/`AppKit`).
            - Customize the status item menu and settings views in `Sources/\(config.moduleName)/`.
            - Use `Scripts/add-permission.sh <slug> "<reason>"` for any permissioned APIs and update
              [`PRIVACY.md`](../PRIVACY.md).
            """
        }

        let devBundleBlock = context.hasDevAppScript
            ? """

            For interactive testing inside a real `.app` bundle (with entitlements applied):

            ```bash
            bash Scripts/dev-app.sh --open
            ```
            """
            : ""

        let releaseSection: String
        if config.distribution == .appstore {
            releaseSection = """
            ## 3. App Store preparation

            \(config.displayName) is configured for **Mac App Store preparation** with App Sandbox enabled
            (`com.apple.security.app-sandbox = true`). Automated App Store upload is intentionally not
            included in CI. Open the project in Xcode (`xed .`), configure your Mac App Store signing
            certificate and provisioning profile, create an **Archive**, and upload via **Xcode Organizer**
            to App Store Connect.

            See [`RELEASING.md`](RELEASING.md) for full App Store preparation details.
            """
        } else {
            releaseSection = """
            ## 3. Release (direct distribution)

            ```bash
            # Local ad-hoc build (runs locally; Gatekeeper blocks on other Macs):
            bash Scripts/release.sh --mode local

            # Signed + notarized + stapled (distributable):
            SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \\
            NOTARY_KEYCHAIN_PROFILE="my-notary-profile" \\
            bash Scripts/release.sh --mode release
            ```

            Artifacts land in `dist/local/` or `dist/release/` (`\(config.moduleName)-<version>.dmg` + `.zip` + `.sha256` checksums).
            See [`RELEASING.md`](RELEASING.md) for signing, notarization, and GitHub Actions setup.
            """
        }

        return """
        # Getting started with \(config.displayName)

        A quick walkthrough for building, testing, and running **\(config.displayName)**.

        ## Requirements

        - **Deployment target:** Apple Silicon Mac (`arm64`), **macOS 14 Sonoma** or later.
        - **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain).

        ## 1. Build & run

        ```bash
        swift build             # build all targets (debug)
        swift test              # run Swift Testing suites
        swift run \(config.moduleName)          # launch bare executable (not a .app bundle)
        Scripts/verify.sh       # debug + release + test gate
        ```

        Open in Xcode:

        ```bash
        xed .
        ```\(devBundleBlock)

        > **Note:** `swift run` launches a bare executable outside a `.app` bundle. `AppDelegate`
        > activates the window for bare SwiftPM runs. Use a packaged `.app` bundle when testing bundle
        > resources, signing, or sandboxed behavior.

        ## 2. Build your app

        \(writeSection)

        See [`ARCHITECTURE.md`](ARCHITECTURE.md) for layering rules and [`AGENTS.md`](../AGENTS.md) for
        Swift 6 strict concurrency conventions.

        \(releaseSection)
        """ + "\n"
    }

    public static func renderReleasing(config: AppConfig) -> String {
        if config.distribution == .appstore {
            return """
            # Releasing \(config.displayName) (Mac App Store Preparation)

            \(config.displayName) is configured for **Mac App Store preparation** with **App Sandbox enabled**
            (`com.apple.security.app-sandbox = true` in [`Resources/Entitlements.plist`](../Resources/Entitlements.plist)).

            ## Important: App Store upload is manual via Xcode

            - This repository intentionally **omits** direct Developer ID release automation
              (`.github/workflows/release.yml`), because Mac App Store distribution requires App Store
              signing, provisioning profiles, and Xcode Archive submission rather than Developer ID
              notarization and `.dmg` publishing.
            - Run `bash Scripts/release.sh --mode local` for an ad-hoc package in `dist/local/`.
              The saved App Store profile requires sandboxing and blocks Developer ID release mode.

            ## Requirements

            - **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain) and an active
              Apple Developer Program membership.
            - **Deployment target:** Apple Silicon Mac (`arm64`), **macOS 14 Sonoma** or later.

            ## Signing & sandbox posture

            - **Bundle Identifier:** `\(config.bundleID)`
            - **Category:** `\(config.category)`
            - **App Sandbox:** enabled (`com.apple.security.app-sandbox = true`).
            - **Keep `Resources/Entitlements.plist` free of XML comments.** `codesign` rejects `<!-- -->`
              comments in entitlements plists.

            ## Archiving and submitting to App Store Connect

            1. Run `Scripts/verify.sh` to confirm debug builds, release builds, and all tests pass.
            2. Audit [`Resources/Info.plist`](../Resources/Info.plist),
               [`Resources/Entitlements.plist`](../Resources/Entitlements.plist), and
               [`PRIVACY.md`](../PRIVACY.md) to ensure every declared capability has an accurate user-facing
               disclosure and required privacy manifest (`PrivacyInfo.xcprivacy`) if needed.
            3. Open the project in Xcode (`xed .`) or wrap the SwiftPM package in an Xcode App Store
               distribution target configured with:
               - Bundle identifier `\(config.bundleID)`
               - Signing certificate: **Apple Distribution** (Mac App Store)
               - App Sandbox enabled with the exact entitlements in `Resources/Entitlements.plist`
               - `arm64` Apple Silicon architecture and macOS 14.0 deployment target
            4. Create an archive (**Product ▸ Archive**), validate it in **Xcode Organizer**, and upload
               to **App Store Connect** for TestFlight and App Review.

            ## Versioning

            Update `CFBundleShortVersionString` (marketing version) and `CFBundleVersion` (monotonic build
            number) in [`Resources/Info.plist`](../Resources/Info.plist) before each App Store Connect upload.
            """ + "\n"
        }

        let sandboxNote: String
        if config.sandbox {
            sandboxNote = """
            The shipped app uses **direct distribution with App Sandbox and hardened runtime**
            (`com.apple.security.app-sandbox = true` in [`Resources/Entitlements.plist`](../Resources/Entitlements.plist)),
            signed with a **Developer ID Application** certificate and notarized for direct (non-App-Store)
            distribution.
            """
        } else {
            sandboxNote = """
            The shipped app uses **direct distribution (non-sandboxed) with hardened runtime**
            (`com.apple.security.app-sandbox = false` in [`Resources/Entitlements.plist`](../Resources/Entitlements.plist)),
            signed with a **Developer ID Application** certificate and notarized for direct (non-App-Store)
            distribution. Notarization requires the hardened runtime; keep entitlements minimal and
            enable App Sandbox if your app does not require unsandboxed access.
            """
        }

        return """
        # Releasing \(config.displayName) (Direct Distribution)

        \(config.displayName) is built from a SwiftPM package. [`Scripts/release.sh`](../Scripts/release.sh)
        builds the release binary, assembles `\(config.moduleName).app`, signs it, optionally notarizes and
        staples it, and packages a `.dmg` and `.zip` with SHA-256 checksums. The same pipeline runs in CI
        via [`.github/workflows/release.yml`](../.github/workflows/release.yml).

        ## Requirements

        - **Build host:** Apple Silicon Mac with **Xcode 26+** (**Swift 6.2+** toolchain).
        - **Deployment target:** Apple Silicon Mac (`arm64`), **macOS 14 Sonoma** or later.

        ## Signing posture

        \(sandboxNote)

        > **Keep `Resources/Entitlements.plist` free of XML comments.** `codesign`'s entitlements parser
        > rejects `<!-- -->` comments with a syntax error.

        ## Prerequisites (for a distributable build)

        - An **Apple Developer Program** membership.
        - A **Developer ID Application** certificate in your login keychain:
          ```bash
          security find-identity -v -p codesigning
          ```
        - Notarization credentials stored as a `notarytool` keychain profile:
          ```bash
          xcrun notarytool store-credentials my-notary-profile
          ```

        ## Local build & release

        ```bash
        # Local ad-hoc build (testing on this Mac only; Gatekeeper blocks elsewhere):
        bash Scripts/release.sh --mode local

        # Signed + notarized + stapled (distributable):
        SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \\
        NOTARY_KEYCHAIN_PROFILE="my-notary-profile" \\
        bash Scripts/release.sh --mode release
        ```

        Artifacts land in `dist/local/` or `dist/release/`:

        ```text
        \(config.moduleName)-<version>.dmg   \(config.moduleName)-<version>.dmg.sha256
        \(config.moduleName)-<version>.zip   \(config.moduleName)-<version>.zip.sha256
        ```

        Keep the hidden `.applefactory-artifacts.json` receipt with each output directory.
        If outputs are edited or predate receipts, use a fresh `--output-dir`.

        Verify a notarized build:

        ```bash
        codesign --verify --deep --strict dist/release/\(config.moduleName).app
        spctl --assess --type execute -vv dist/release/\(config.moduleName).app
        xcrun stapler validate dist/release/\(config.moduleName)-*.dmg
        ```

        ## CI release (GitHub Actions)

        Configure `SIGNING_ENABLED=true` (repository variable) and the five signing/notarization secrets
        (`MACOS_CERT_P12_BASE64`, `MACOS_CERT_PASSWORD`, `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`,
        `NOTARY_PASSWORD`), then push a `v*` tag (for example `git tag v0.1.0 && git push origin v0.1.0`)
        to produce a draft GitHub release.
        """ + "\n"
    }

    public static func renderArchitecture(config: AppConfig) -> String {
        let diagram: String
        let coreNote: String
        switch config.preset {
        case .minimal:
            diagram = """
            ```text
            ┌─────────────────────────────────────────────────────────────────────┐
            │ \(config.moduleName)  (executable target — SwiftUI + AppKit)
            │   \(config.moduleName)App (@main App) · ContentView
            │   Support: AppDelegate (bare-executable activation, lifecycle)
            └───────────────────────────────▲─────────────────────────────────────┘
                                            │  Sendable value types
            ┌───────────────────────────────┴─────────────────────────────────────┐
            │ \(config.moduleName)Core  (library target — UI-agnostic, no SwiftUI/AppKit)
            │   AppIdentity (Sendable value type)
            │   Support: AppResourceBundle (portable .app resource lookup)
            └─────────────────────────────────────────────────────────────────────┘
            ```
            """
            coreNote = "Start adding your domain models and actor-isolated services alongside `AppIdentity` inside `\(config.moduleName)Core`."
        case .desktop:
            diagram = """
            ```text
            ┌─────────────────────────────────────────────────────────────────────┐
            │ \(config.moduleName)  (executable target — SwiftUI + AppKit)
            │   \(config.moduleName)App (@main App) · ContentView
            │   ViewModels: @Observable @MainActor state
            │   Support: AppDelegate (activation policy, lifecycle)
            └───────────────────────────────▲─────────────────────────────────────┘
                                            │  async calls + Sendable value types
            ┌───────────────────────────────┴─────────────────────────────────────┐
            │ \(config.moduleName)Core  (library target — UI-agnostic, no SwiftUI/AppKit)
            │   Models (Sendable value types) · Services (actors)
            │   Support: AppResourceBundle (portable .app resource lookup)
            └─────────────────────────────────────────────────────────────────────┘
            ```
            """
            coreNote = "Keep all domain models and actor-isolated services inside `\(config.moduleName)Core` with zero UI imports."
        case .menuBar:
            diagram = """
            ```text
            ┌─────────────────────────────────────────────────────────────────────┐
            │ \(config.moduleName)  (executable target — SwiftUI MenuBarExtra + AppKit)
            │   \(config.moduleName)App (@main App) · menu views · lifecycle support
            └───────────────────────────────▲─────────────────────────────────────┘
                                            │  async calls + Sendable value types
            ┌───────────────────────────────┴─────────────────────────────────────┐
            │ \(config.moduleName)Core  (library target — UI-agnostic, no SwiftUI/AppKit)
            │   Models & services · Support/AppResourceBundle
            └─────────────────────────────────────────────────────────────────────┘
            ```
            """
            coreNote = "Keep all domain logic inside `\(config.moduleName)Core` with zero UI imports."
        }

        let distSection = distributionSummaryMarkdown(config: config, releasingLink: "RELEASING.md")

        return """
        # \(config.displayName) Architecture

        \(config.description)

        - **Deployment target:** Apple Silicon (`arm64`), macOS 14+.
        - **Build host:** Apple Silicon Mac with Xcode 26+ (Swift 6.2+ toolchain).
        - **Preset:** `\(config.preset.rawValue)`

        ## Layers

        \(diagram)

        The split is deliberate and load-bearing:

        - **`\(config.moduleName)Core`** has no UI dependencies (`SwiftUI`/`AppKit` are forbidden), so it
          remains unit-testable in isolation and reusable from tests or companion tools. \(coreNote)
        - **`\(config.moduleName)`** is the only target that imports `SwiftUI`/`AppKit`. It depends on
          `\(config.moduleName)Core` and renders views and `@Observable` state.

        ## Concurrency model

        - **The app target defaults to `@MainActor` isolation** (Swift 6.2 `defaultIsolation`, matching
          Xcode 26 new-app projects). `\(config.moduleName)Core` stays nonisolated so actors and `Sendable`
          value types remain the default there.
        - **Approachable Concurrency** is enabled on every target (`NonisolatedNonsendingByDefault`,
          `InferIsolatedConformances`).
        - **Actors own mutable state.** Models are `Sendable` value types (`struct`/`enum`).
        - **No global mutable state.** Prefer dependency injection over singletons.

        ## Resource lookup

        [`AppResourceBundle`](../Sources/\(config.moduleName)Core/Support/AppResourceBundle.swift) resolves
        packaged SwiftPM resource bundles strictly inside `Contents/Resources` when running from a `.app`
        bundle, avoiding hardcoded developer build paths.

        ## Distribution shape

        \(distSection)

        ## Extension points

        - Add SPM dependencies in `Package.swift` and list their licenses in [`NOTICE`](../NOTICE).
        - Use `Scripts/add-permission.sh` to add `NS*UsageDescription` keys to `Resources/Info.plist` and
          matching entitlements to `Resources/Entitlements.plist`.
        - Add library targets beside `\(config.moduleName)Core` for larger subsystems and keep them
          UI-agnostic.
        """ + "\n"
    }

    public static func cleanMaintainingDoc(_ content: String, config: AppConfig) -> String {
        var lines = content.components(separatedBy: "\n")
        for idx in lines.indices {
            if lines[idx] == "# Maintaining the template" {
                lines[idx] = "# Maintaining \(config.displayName)"
            } else if lines[idx].hasPrefix("How to keep ") && lines[idx].contains(" current") {
                if let range = lines[idx].range(of: " current") {
                    lines[idx] = "How to keep \(config.displayName)" + String(lines[idx][range.lowerBound...])
                }
            }
            lines[idx] = lines[idx].replacingOccurrences(
                of: "the template still reflects",
                with: "the project still reflects"
            )
        }
        return replaceRepoReferences(
            lines.joined(separator: "\n"),
            config: config
        )
    }

    public static func replaceRepoReferences(_ content: String, config: AppConfig) -> String {
        var updated = content
        if let repo = config.repository {
            updated = updated.replacingOccurrences(of: "ethancooke/AppleFactory", with: repo.fullName)
        } else {
            updated = updated.replacingOccurrences(
                of: "https://github.com/ethancooke/AppleFactory.git",
                with: "<your-repo-url>"
            )
            updated = updated.replacingOccurrences(
                of: "https://github.com/ethancooke/AppleFactory",
                with: "<your-repo-url>"
            )
            updated = updated.replacingOccurrences(
                of: "ethancooke/AppleFactory",
                with: "<your-owner>/\(config.moduleName)"
            )
        }
        updated = updated.replacingOccurrences(of: "cd AppleFactory", with: "cd \(config.moduleName)")
        updated = updated.replacingOccurrences(of: "com.example.AppTemplate", with: config.bundleID)
        updated = updated.replacingOccurrences(of: "com.example", with: config.bundlePrefix)
        updated = updated.replacingOccurrences(of: "AppTemplate", with: config.moduleName)
        updated = updated.replacingOccurrences(of: "AppleFactory", with: config.displayName)
        return updated
    }

    private static func distributionSummaryMarkdown(config: AppConfig, releasingLink: String) -> String {
        if config.distribution == .appstore {
            return """
            The app targets **Mac App Store preparation with App Sandbox** enabled
            (`com.apple.security.app-sandbox = true` in `Resources/Entitlements.plist`). Direct
            Developer ID notarization and `.github/workflows/release.yml` are omitted; archive and
            submit through Xcode Organizer. See [`\(releasingLink)`](\(releasingLink)).
            """
        }
        if config.sandbox {
            return """
            The shipped app uses **direct distribution with App Sandbox and hardened runtime**
            (`com.apple.security.app-sandbox = true`), signed with a Developer ID and notarized for
            direct (non-App-Store) distribution. `Scripts/release.sh` assembles the `.app` from the SPM
            release binary, signs it, optionally notarizes and staples it, and packages a `.dmg`/`.zip`.
            See [`\(releasingLink)`](\(releasingLink)).
            """
        }
        return """
        The shipped app uses **direct distribution (non-sandboxed) with hardened runtime**
        (`com.apple.security.app-sandbox = false`), signed with a Developer ID and notarized for
        direct (non-App-Store) distribution. `Scripts/release.sh` assembles the `.app` from the SPM
        release binary, signs it, optionally notarizes and staples it, and packages a `.dmg`/`.zip`.
        See [`\(releasingLink)`](\(releasingLink)).
        """
    }
}
