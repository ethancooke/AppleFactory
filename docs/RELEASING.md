# Releasing AppTemplate

AppTemplate is built from a SwiftPM package (no `.xcodeproj`). Shared bundle assembly lives in
[`Scripts/lib/assemble-bundle.sh`](../Scripts/lib/assemble-bundle.sh) and powers both:

- [`Scripts/dev-app.sh`](../Scripts/dev-app.sh) — local ad-hoc signed debug `.app` bundle for
  interactive development with real entitlements and privacy manifests.
- [`Scripts/release.sh`](../Scripts/release.sh) — release binary build, bundle assembly, signing,
  optional notarization + stapling + Gatekeeper assessment, `.dmg`/`.zip` packaging, SHA-256
  checksums, and post-sign verification.

## Signing & sandbox posture

Newly finalized apps default to **direct distribution with App Sandbox enabled**
(`--distribution direct --sandbox true`), signed with a **Developer ID Application** certificate +
hardened runtime and notarized by Apple.

- **Direct sandboxed (default):** `com.apple.security.app-sandbox` is `true` in
  [`Resources/Entitlements.plist`](../Resources/Entitlements.plist), signed with Developer ID +
  hardened runtime and notarized for direct download outside the Mac App Store.
- **Direct unsandboxed (explicit opt-out):** utilities that intentionally require unsandboxed access
  can opt out (`--sandbox false`). Hardened runtime is still enabled and notarization still works.
- **Mac App Store (`--distribution appstore --sandbox true`):** requires App Sandbox enabled and
  uses Xcode Archive / App Store Connect rather than `Scripts/release.sh --mode release` (see
  [App Store preparation](#app-store-preparation) below).

> **Keep `Entitlements.plist` free of XML comments.** `codesign`'s entitlements parser
> (`AMFIUnserializeXML`) rejects `<!-- -->` comments with a syntax error, so the file must contain
> only the plist itself. Put guidance in this file (or `AGENTS.md`), not in the plist.

Generated projects store `AppleFactoryDistribution` and `AppleFactorySandbox` in
`Resources/Info.plist`. Packaging, debug builds and CI check them against
`Resources/Entitlements.plist` before compiling. An explicit `--profile`, `--distribution` or
`DISTRIBUTION` must agree with the project. Older projects and this template with both keys
absent use direct distribution unless you request the App Store profile. To migrate an older
project, add both keys together as a string (`direct` or `appstore`) and a boolean matching
the entitlement. Keep App Sandbox enabled for App Store projects.

Both assembly scripts run the privacy audit on the staged manifest before signing.
`PRIVACY_MANIFEST` selects an explicit file instead of `Resources/PrivacyInfo.xcprivacy`.
An invalid manifest, a missing explicit path or missing required API declarations stop the
build. Review the declarations against actual app behavior and SDKs before distribution.

## Local bundled development (`Scripts/dev-app.sh`)

Running `swift run` executes a bare binary without a `.app` bundle or embedded entitlements. When
testing sandboxed file access, permissions, privacy manifests, or app lifecycle behavior locally,
build and launch a signed debug bundle instead:

```bash
# Build, assemble, ad-hoc sign, and verify into .build/dev-app/<AppName>.app (does not launch):
bash Scripts/dev-app.sh --no-open

# Build, verify, and launch interactively via `open -n`:
bash Scripts/dev-app.sh --open

# Machine-readable JSON summary (logs go to stderr):
bash Scripts/dev-app.sh --no-open --json
```

`Scripts/dev-app.sh` writes to `.build/dev-app/` (or `--output-dir`), completely separate from
`dist/`. It uses the same runtime resource bundle resolver as `Scripts/release.sh` so test bundles
are never copied into the `.app`, and verifies signed entitlements, bundle identifier, version,
minimum macOS version (`LSMinimumSystemVersion`), and exact `arm64` architecture.

## Local ad-hoc vs distributable releases

**Migration from earlier templates.** A signing identity alone now produces a local build.
Use `--mode release` or `RELEASE_MODE=release` explicitly for Developer ID releases.
Local mode always uses ad-hoc signing, even if `SIGN_IDENTITY` is present.

Debug and release output directories retain unrelated files. A hidden
`.applefactory-artifacts.json` receipt records the owned artifacts and their digest.
Rebuilds replace only unchanged outputs from the same project and mode. If an earlier
build predates the receipt, or you changed an artifact, use a fresh `--output-dir` or
move the previous artifacts and any receipt together to a backup location. The receipt
records local ownership and belongs outside the app and published archives.
The bundle filename uses the executable name, independent of its display name.

`Scripts/release.sh` keeps local ad-hoc builds and distributable releases in **separate output
directories** and records the build posture in `build-metadata.json`:

| Mode | Command | Output directory | `publishable` | Signing / Notarization |
|---|---|---|---|---|
| Local ad-hoc | `bash Scripts/release.sh` (or `--mode local`) | `dist/local/` | `false` | Ad-hoc signed (`-`); runs locally, Gatekeeper-blocked on other Macs |
| Distributable direct | `bash Scripts/release.sh --mode release` | `dist/release/` | `true` | Requires Developer ID Application + notarization acceptance + stapling + validation + `spctl` pass |

In `--mode release` (or `RELEASE_MODE=distributable`), `Scripts/release.sh` enforces every gate
before touching `dist/release/` (and preserves any previous `dist/release/` intact on failure):

1. Rejects `--distribution appstore` (direct Developer ID distribution only).
2. Requires `SIGN_IDENTITY` to be a real `Developer ID Application:` identity (rejects empty or `-`).
3. Requires complete notarization credentials (`NOTARY_KEYCHAIN_PROFILE`, or all three of
   `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`, and `NOTARY_PASSWORD`).
4. Submits the app archive and `.dmg` to `notarytool --wait --output-format json` and requires
   explicit `"status": "Accepted"` (any `Invalid` / `Rejected` status fails even if `notarytool`
   exits 0).
5. Runs `xcrun stapler staple` **and** `xcrun stapler validate` on both the `.app` and `.dmg`.
6. Runs `spctl --assess --type execute -vv` on the `.app` and fails on any Gatekeeper error.
7. Verifies signed entitlements, `Info.plist` version/build/bundle ID/minimum OS, exact `arm64`
   architecture, `PrivacyInfo.xcprivacy` (when present), `hdiutil verify`, and SHA-256 checksums.

## Prerequisites (for a distributable direct build)

- An **Apple Developer Program** membership.
- A **Developer ID Application** certificate installed in your login keychain
  (Xcode ▸ Settings ▸ Accounts ▸ Manage Certificates ▸ + ▸ Developer ID Application, or the
  Apple Developer portal). Find its identity string with:
  ```bash
  security find-identity -v -p codesigning
  # e.g. "Developer ID Application: Your Name (TEAMID)"
  ```
- *(Only if your app also ships a `.pkg` installer, e.g. for a HAL audio driver or helper)* A
  **Developer ID Installer** certificate as well. Export both Developer ID certs together into one
  `.p12` for CI. `Developer ID Installer` appears under `security find-identity -v -p basic` and
  requires Apple's **Developer ID G2** intermediate CA (`DeveloperIDG2CA.cer`, which
  `.github/workflows/release.yml` imports automatically).
- Notarization credentials — an **app-specific password** (appleid.apple.com ▸ Sign-In & Security
  ▸ App-Specific Passwords). Store them once as a `notarytool` keychain profile:
  ```bash
  xcrun notarytool store-credentials apptemplate-notary \
    --apple-id "you@example.com" --team-id "TEAMID" --password "app-specific-password"
  ```

## Local packaging commands

```bash
# Local ad-hoc package -> dist/local/ (publishable=false):
bash Scripts/release.sh --mode local

# Distributable direct release -> dist/release/ (publishable=true):
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_KEYCHAIN_PROFILE="apptemplate-notary" \
bash Scripts/release.sh --mode release
```

Artifacts produced in `dist/local/` or `dist/release/`:

```
AppTemplate.app
AppTemplate-<version>.dmg   AppTemplate-<version>.dmg.sha256
AppTemplate-<version>.zip   AppTemplate-<version>.zip.sha256
build-metadata.json
```

Useful flags & env vars: `--version` / `VERSION` (`CFBundleShortVersionString`), `--build` /
`BUILD` (`CFBundleVersion`), `--skip-tests` / `SKIP_TESTS=1`, `--output-dir` / `DIST_DIR`,
`--distribution direct|appstore`, `--allow-dependency-bundles` /
`ALLOW_DEPENDENCY_RESOURCE_BUNDLES=1`, and `NOTARY_APPLE_ID` / `NOTARY_TEAM_ID` /
`NOTARY_PASSWORD` instead of `NOTARY_KEYCHAIN_PROFILE`. `VERSION`/`BUILD` are stamped into the
assembled bundle's `Info.plist`; the source `Resources/Info.plist` is left untouched.

## CI workflows (GitHub Actions)

All third-party GitHub Actions in [`.github/workflows/build.yml`](../.github/workflows/build.yml)
and [`.github/workflows/release.yml`](../.github/workflows/release.yml) are pinned to verified
immutable commit SHAs and updated weekly via [`.github/dependabot.yml`](../.github/dependabot.yml).

### Build & portable bundle verification (`build.yml`)

- Runs with `permissions: contents: read`.
- `build-test`: runs debug build, release build, `swift test`, exact `arm64` check,
  `Scripts/dev-app.sh --no-open`, and `Scripts/release.sh --mode local --skip-tests`.
- `verify-portable-bundle` downloads both archives on a clean macOS runner. It checks
  SHA-256 sidecars and project settings, extracts the ZIP and mounts the DMG read-only.
  It verifies the two app signatures, matching executables, architecture, entitlements,
  privacy manifest and any requested App Intents metadata. Repeat the same check locally
  with `bash Scripts/lib/verify-archives.sh dist/local`.

### Distributable release pipeline (`release.yml`)

The `Release` workflow runs on a `v*` tag push (or manual `workflow_dispatch`) across three
least-privilege jobs:

1. `build-and-test` runs without signing secrets. It builds, tests, checks `arm64` and
   assembles the complete unsigned app with `--prepare-unsigned`. The ZIP goes to a
   short-lived workflow artifact. The SHA-256 digest travels separately as a job output.
2. `sign-notarize-package` verifies that digest on a clean runner before importing the
   certificate. A separate credential step stores the notarization profile in the
   temporary keychain. Packaging verifies the ZIP again with `--prepared-zip` and
   `--prepared-sha256`, checks the version and manifest, and signs without running
   SwiftPM or resolving packages. Cleanup removes the temporary keychain even on failure.
   Only use a digest from a trusted, audited build. Never derive it from a downloaded
   archive in the signing job.
3. `publish-draft-release` (`contents: write` **only on this job**): runs only for `v*` tags when
   `SIGNING_ENABLED=true`, verifies `build-metadata.json` (`"publishable": true`) and SHA-256
   checksums, and creates a **draft** GitHub release.

Tagged releases (`v*`) **fail cleanly** if `SIGNING_ENABLED` is not `true`, preventing ad-hoc
builds from ever being published to GitHub Releases. Manual `workflow_dispatch` without signing
produces a non-publishable `dist/local/` smoke artifact and skips release publishing.

To enable CI signing:

1. Add a repository **variable** `SIGNING_ENABLED` = `true`
   (Settings ▸ Secrets and variables ▸ Actions ▸ Variables).
2. Add these repository **secrets**:
   | Secret | What it is |
   |---|---|
   | `MACOS_CERT_P12_BASE64` | Base64 of your Developer ID Application cert + key: `base64 -i DeveloperID.p12 \| pbcopy` |
   | `MACOS_CERT_PASSWORD` | Password set when exporting the `.p12` |
   | `NOTARY_APPLE_ID` | Apple ID email for notarization |
   | `NOTARY_TEAM_ID` | Your Developer Team ID |
   | `NOTARY_PASSWORD` | App-specific password |
   ```bash
   base64 -i DeveloperID.p12 | gh secret set MACOS_CERT_P12_BASE64
   gh secret set MACOS_CERT_PASSWORD
   gh secret set NOTARY_APPLE_ID
   gh secret set NOTARY_PASSWORD
   gh secret set NOTARY_TEAM_ID --body "TEAMID"
   gh variable set SIGNING_ENABLED --body "true"
   ```
3. Cut a release:
   ```bash
   git tag v0.1.0
   git push origin v0.1.0
   ```
   CI sets `CFBundleShortVersionString` from the tag (`v0.1.0` -> `0.1.0`) and `CFBundleVersion`
   from the commit count.
4. Review the draft release, then publish it.

## Versioning

- **CI releases:** tag `v<version>` — the workflow stamps `VERSION` (tag minus `v`) and `BUILD`
  (commit count) into the bundle automatically.
- **Local builds:** defaults to `CFBundleShortVersionString` / `CFBundleVersion` in
  [`Resources/Info.plist`](../Resources/Info.plist); override per run with `--version` / `--build`
  or `VERSION` / `BUILD`.

## App Store preparation

`Scripts/release.sh --mode release` and `.github/workflows/release.yml` support **direct Developer
ID distribution only**. No automated Mac App Store upload pipeline is included in this template.

When preparing an app for the Mac App Store:

1. Keep App Sandbox enabled (`com.apple.security.app-sandbox: true`) in
   `Resources/Entitlements.plist` and add only sandbox-compatible entitlements.
2. Verify the local sandboxed bundle and entitlements with:
   ```bash
   bash Scripts/dev-app.sh --no-open
   bash Scripts/release.sh --mode local
   ```
3. For App Store submission, create an Xcode project/scheme (or Xcode-managed archive) with Apple
   Distribution signing and archive/upload through **Xcode ▸ Product ▸ Archive** or
   `xcodebuild archive` + App Store Connect (notarization is not used for App Store builds).

## Shipping `.pkg` installers / HAL audio drivers safely

If you extend this template with a `.pkg` installer or `/Library/Audio/Plug-Ins/HAL/*.driver`:

- **Skip restarting system daemons on unchanged reinstalls:** compute a deterministic SHA-256 of
  driver source inputs and stamp it into `Info.plist` *before* `codesign`. Have `preinstall` record
  the existing digest, signing `TeamIdentifier`, and load state, and have `postinstall` skip
  restarting daemons when nothing changed.
- **Never kill `coreaudiod` alone on macOS 26+:** record existing PIDs of both `AirPlayXPCHelper`
  and `coreaudiod`, send polite `SIGTERM` to both together, and only send `SIGKILL` to stubborn
  original PIDs after a short timeout.
- **Avoid mutating shared device-wide audio settings unnecessarily:** read current sample rate and
  buffer frame size first, and keep them when already within range.

## Pre-public launch checklist

Before flipping a new app repo from **Private** to **Public**:

1. **Secrets & history scan:** verify no `.p12`, `.cer`, `.key`, `.pem`, `.env`, API tokens, or
   hardcoded `/Users/...` paths exist in tracked files or full git history (`git log --all`).
2. **Privacy & security docs:** confirm `PRIVACY.md` accurately covers every shipped permission,
   local persistence path, and in-memory buffer, and that `LICENSE` / `NOTICE` list all dependencies.
3. **Branch hygiene:** prune merged feature branches so visitors see a clean `main` + tags.
4. **GitHub metadata & Social Preview:** set the repo description + topics, generate a `1280x640`
   banner with `Scripts/social-preview.swift`, and upload it under **Settings ▸ General ▸ Social
   preview**.
