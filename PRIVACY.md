# Privacy

**This template collects nothing.** It is an offline, local macOS starting point with App Sandbox
enabled and no network or protected-resource entitlements by default.

Replace or update this file whenever you add capabilities, persistence, network requests, or
third-party dependencies.

## App behavior vs. OS enforcement

Trustworthy privacy disclosures separate **what the app code actually does** from **what macOS
enforces at runtime**:

- **App behavior (code responsibility):** By default, this template has no servers, no user
  accounts, no telemetry, no analytics, no crash reporting, and makes no network connections.
  It processes only data explicitly provided by the user in memory. Code reviews and tests
  verify app behavior; plist metadata alone cannot prove what code does.
- **OS enforcement (platform boundary):**
  - **App Sandbox (`com.apple.security.app-sandbox = true`):** Enabled by default in
    [`Resources/Entitlements.plist`](Resources/Entitlements.plist). macOS enforces container
    isolation and blocks outbound networking, arbitrary filesystem access, and protected
    hardware unless explicitly entitled. If you deliberately opt out of App Sandbox for a
    direct-distribution utility (`sandbox: false`), macOS no longer enforces those sandbox
    boundaries — app behavior and honest disclosure carry full responsibility.
  - **Hardened Runtime:** Enabled during release signing to protect process memory and require
    explicit resource-access entitlements (camera, microphone, location, contacts, calendars,
    photos) even outside the App Sandbox.
  - **macOS TCC (Transparency, Consent, and Control):** For sensitive resources (camera,
    microphone, system audio, location, contacts, calendars, reminders, photos, Bluetooth),
    macOS displays a system permission prompt quoting the matching `NS*UsageDescription` string
    from [`Resources/Info.plist`](Resources/Info.plist).

## Data accessed (default posture)

- **Protected personal or device data:** None. No `NS*UsageDescription` keys or hardware/personal
  entitlements are configured by default.
- **Files:** None outside the app's standard macOS container. When file import is needed,
  prefer least-privilege read-only user-selected files (`Scripts/add-permission.sh files-read-only`)
  over read/write access.
- **Network:** No outbound or inbound network connections, and no `com.apple.security.network.client`
  entitlement.

## Storage, retention, and deletion

- **Default storage:** None persisted to disk beyond standard macOS system metadata for the app
  container (`~/Library/Containers/<bundle-id>/` when sandboxed).
- **When you add persistence:** Store user data only in standard macOS locations via `FileManager`
  (Application Support for user data, Caches for regenerable data, temporary directory cleaned on
  exit). Store secrets (API keys, tokens, credentials) in the macOS Keychain — never in
  `UserDefaults`, plain files, configuration JSON, or logs. See
  [`docs/PRIVACY_RECIPES.md`](docs/PRIVACY_RECIPES.md).
- **Retention & deletion:** Document how long stored data is retained and provide clear user
  controls to delete or export it. For destructive actions, move user files to Trash
  (`FileManager.trashItem`) by default after explicit confirmation.

## Permission prompts, denial, and revocation

When your app adds a capability with [`Scripts/add-permission.sh`](Scripts/add-permission.sh)
(backed by [`Scripts/lib/capabilities.json`](Scripts/lib/capabilities.json)):

- **Prompts:** Request permissions only in direct response to a user action that requires them,
  never blindly at launch. Provide a clear, literal plain-language `NS*UsageDescription` string
  explaining *why* the access is needed.
- **Least privilege:** Prefer scoped macOS 14+ capabilities where available — for example,
  `files-read-only` over `files-read-write`, `calendars-write-only` over `calendars-full`, and
  `photos-add-only` over `photos`.
- **Denial & graceful degradation:** If the user denies a macOS TCC prompt, disable only the
  dependent action, explain what is unavailable and how to enable it, and keep the rest of the
  app working without crashing or nagging.
- **Revocation:** Users can revoke any granted permission at any time in
  **System Settings > Privacy & Security** (Camera, Microphone, Location Services, Contacts,
  Calendars, Reminders, Photos, Bluetooth, System Audio Recording Only). Handle authorization
  changes cleanly at runtime without assuming a prior grant remains valid.

## Privacy manifest (`PrivacyInfo.xcprivacy`) and auditing

- Run `swift Scripts/lib/privacy_tool.swift audit --root .` (optionally with `--app <path/to/App.app>`
  and `--privacy-manifest <path>`) to audit `Resources/Info.plist`, `Resources/Entitlements.plist`,
  signed `.app` entitlements, and any supplied `PrivacyInfo.xcprivacy`.
- If you distribute on the App Store or use Apple required-reason APIs (`UserDefaults`, file
  timestamps, disk space, system boot time, active keyboards), add a `Resources/PrivacyInfo.xcprivacy`
  declaring only truthful, human-verified Apple reason codes.
- **No automatic compliance claims:** Automated tooling checks plist syntax, required-reason
  category/code validity, and obvious source-level mismatches, and reports items requiring human
  review. It cannot guarantee App Store review approval or legal privacy compliance — verify every
  disclosure, third-party SDK manifest (listed in [`NOTICE`](NOTICE)), and runtime data flow
  before shipping.
