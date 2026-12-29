# Privacy recipes (opt-in)

AppleFactory keeps minimal generated apps small, offline, and free of unused helpers. Optional
privacy building blocks live in the standalone SwiftPM package
[`Templates/Recipes/Privacy/`](../Templates/Recipes/Privacy/Package.swift), outside the root
`Package.swift`. Copy only the files your app actually needs into your core library target.

## App behavior vs. OS enforcement

- **OS enforcement** restricts what macOS allows a signed process to reach:
  - **App Sandbox** (`com.apple.security.app-sandbox = true`, enabled by default) isolates the app
    in its container and blocks outbound networking, arbitrary files, and protected hardware unless
    explicitly entitled in [`Resources/Entitlements.plist`](../Resources/Entitlements.plist).
  - **Hardened Runtime** protects process memory and enforces hardware/personal-data entitlements
    even for unsandboxed direct-distribution apps.
  - **TCC** prompts the user using the literal `NS*UsageDescription` string in
    [`Resources/Info.plist`](../Resources/Info.plist).
- **App behavior** is what your code actually reads, persists, transmits, or logs. Even inside a
  sandbox, your code is responsible for keeping secrets out of plain files, keeping user text out
  of logs, honoring permission denial, and keeping [`PRIVACY.md`](../PRIVACY.md) honest.

## Capabilities, prompts, denial, and revocation

1. **Choose least privilege from [`Scripts/lib/capabilities.json`](../Scripts/lib/capabilities.json):**
   - Run `Scripts/add-permission.sh --list` to inspect macOS 14+ capabilities, access levels, and
     sandbox applicability.
   - Prefer `files-read-only` over `files-read-write`, `calendars-write-only` over
     `calendars-full`, and `photos-add-only` over `photos`.
   - Use `--replace-conflict` only when intentionally upgrading or downgrading within a conflict
     group (e.g. `files-read-only` -> `files-read-write`).
2. **Prompt lazily and degrade gracefully:** Request access only after an explicit user action.
   If the user denies access, keep the rest of the app functional and explain how to re-enable it.
3. **Handle revocation:** Users can revoke any permission at any time in
   **System Settings > Privacy & Security**. Check current authorization status before performing
   protected work rather than caching a one-time grant.
4. **Storage, retention, and deletion:** Store regenerable data in Caches, user data in Application
   Support, and secrets only in the Keychain. Document retention periods and provide an explicit
   delete/reset control.

## Recipe 1: Keychain-backed secret storage

Files:
- [`Templates/Recipes/Privacy/Sources/PrivacyRecipes/SecretStore.swift`](../Templates/Recipes/Privacy/Sources/PrivacyRecipes/SecretStore.swift)
- [`Templates/Recipes/Privacy/Sources/PrivacyRecipes/KeychainSecretStore.swift`](../Templates/Recipes/Privacy/Sources/PrivacyRecipes/KeychainSecretStore.swift)

Design rules:
- Inject the `SecretStore` protocol (`Sendable`) into services instead of calling Security APIs
  directly from views or actors.
- Use `KeychainSecretStore(service: "<your-bundle-id>")` in production. It stores generic password
  items with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and `kSecUseDataProtectionKeychain`
  enabled so credentials stay encrypted on the local Mac and are not silently synced off-device.
- Never store tokens, API keys, or passwords in `UserDefaults`, configuration files, `Info.plist`,
  or repository fixtures.
- Use `InMemorySecretStore` in unit tests so tests remain deterministic and never touch the
  developer's login Keychain.

## Recipe 2: Privacy-aware OSLog logging

File:
- [`Templates/Recipes/Privacy/Sources/PrivacyRecipes/PrivacyLogger.swift`](../Templates/Recipes/Privacy/Sources/PrivacyRecipes/PrivacyLogger.swift)

Design rules:
- Log structured events with explicit `.publicMetadata(key:value:)` for safe operational counters
  (status codes, durations, state transitions) and `.redacted(key:value: RedactedText(...))` for
  any user content, secrets, prompts, or model completions.
- `RedactedText` records only UTF-8 byte length (`<redacted:42B>`); its `description` and
  `debugDescription` never expose the original string.
- `LogSanitizer` scrubs common accidental credential patterns (`Bearer ...`, `sk-...`,
  `api_key=...`) as a defense-in-depth guardrail.
- Use `OSLogSink(subsystem: "<your-bundle-id>")` in production and `RecordingLogSink` in tests to
  assert that raw user input, secrets, prompts, and completions never appear in emitted logs.

## Running the recipe tests and privacy audit

Run the standalone recipe suite without touching the root package's `.build/` directory:

```sh
TMP_SCRATCH="$(mktemp -d)"
swift test --package-path Templates/Recipes/Privacy --scratch-path "$TMP_SCRATCH/scratch"
rm -rf "$TMP_SCRATCH"
```

Audit a project (and optionally its signed `.app` bundle and `PrivacyInfo.xcprivacy` manifest):

```sh
swift Scripts/lib/privacy_tool.swift audit --root .
swift Scripts/lib/privacy_tool.swift audit --root . --app path/to/MyApp.app --privacy-manifest Resources/PrivacyInfo.xcprivacy --format json
```

Automated auditing validates plist syntax, entitlements, usage descriptions, and Apple
required-reason API declarations, and lists items requiring human review. It never invents
required-reason codes and never claims automatic App Store or legal compliance.
