# Releasing AppTemplate

AppTemplate is built from a SwiftPM package (no `.xcodeproj`). [`Scripts/release.sh`](../Scripts/release.sh)
builds the release binary, assembles `AppTemplate.app`, signs it, optionally notarizes + staples it,
and packages a `.dmg` and `.zip` with SHA-256 checksums. The same script runs locally and in CI
([`.github/workflows/release.yml`](../.github/workflows/release.yml)).

## Signing posture

The shipped app is **non-sandboxed + hardened runtime**, signed for **direct (non-App-Store)
distribution**. Notarization requires the hardened runtime, not the sandbox, so a non-sandboxed app
notarizes fine. It is signed with [`Resources/Entitlements.plist`](../Resources/Entitlements.plist)
(intentionally minimal — a bare empty `<dict>`). Add entitlements only as your app needs them.

> **Keep `Entitlements.plist` free of XML comments.** `codesign`'s entitlements parser
> (`AMFIUnserializeXML`) rejects `<!-- -->` comments with a syntax error, so the file must contain
> only the plist itself. Put guidance in this file (or `AGENTS.md`), not in the plist.

The script **degrades gracefully**: with no signing identity it ad-hoc signs (runs locally,
Gatekeeper-blocked elsewhere); with a Developer ID identity + notary credentials it produces a
fully notarized, stapled, distributable build.

## Prerequisites (for a distributable build)

- An **Apple Developer Program** membership.
- A **Developer ID Application** certificate installed in your login keychain
  (Xcode ▸ Settings ▸ Accounts ▸ Manage Certificates ▸ + ▸ Developer ID Application, or the
  Apple Developer portal). Find its identity string with:
  ```bash
  security find-identity -v -p codesigning
  # e.g. "Developer ID Application: Your Name (TEAMID)"
  ```
- *(Only if your app also ships a `.pkg` installer, e.g. for a HAL audio driver or helper)* A
  **Developer ID Installer** certificate as well. Xcode's *Manage Certificates* UI frequently
  rejects creating `Developer ID Installer` certs with a bogus *"only be performed by the Account
  Holder"* error — bypass it by creating a CSR in **Keychain Access ▸ Certificate Assistant ▸
  Request a Certificate From a Certificate Authority** (save to disk), uploading it at
  `developer.apple.com/account/resources/certificates/add`, and double-clicking the downloaded
  `.cer`. Export **both** Developer ID certs together into one `.p12` for CI. Note that
  `Developer ID Installer` appears under `security find-identity -v -p basic` (not `-p codesigning`)
  and requires Apple's **Developer ID G2** intermediate CA (`DeveloperIDG2CA.cer`, which
  `.github/workflows/release.yml` imports automatically).
- Notarization credentials — an **app-specific password** (appleid.apple.com ▸ Sign-In & Security
  ▸ App-Specific Passwords). Store them once as a `notarytool` keychain profile:
  ```bash
  xcrun notarytool store-credentials apptemplate-notary \
    --apple-id "you@example.com" --team-id "TEAMID" --password "app-specific-password"
  ```

## Local release

```bash
# Ad-hoc (quick local build; not distributable):
bash Scripts/release.sh

# Fully signed + notarized + stapled:
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_KEYCHAIN_PROFILE="apptemplate-notary" \
bash Scripts/release.sh
```

Artifacts land in `dist/`:

```
AppTemplate-<version>.dmg   AppTemplate-<version>.dmg.sha256
AppTemplate-<version>.zip   AppTemplate-<version>.zip.sha256
```

Verify a notarized build:

```bash
spctl --assess --type execute -vv dist/AppTemplate.app   # should say: accepted, source=Notarized Developer ID
xcrun stapler validate dist/AppTemplate-<version>.dmg
```

Useful env vars: `VERSION` (marketing version → `CFBundleShortVersionString`), `BUILD` (build
number → `CFBundleVersion`), `SKIP_TESTS=1` (skip `swift test`), and `NOTARY_APPLE_ID` /
`NOTARY_TEAM_ID` / `NOTARY_PASSWORD` instead of the keychain profile. `VERSION`/`BUILD` are stamped
into the bundle's `Info.plist`; the source `Info.plist` is left untouched.

## CI release (GitHub Actions)

The `Release` workflow runs on a `v*` tag push (or manual dispatch) and uploads a **draft**
GitHub release with the `.dmg` / `.zip` and their checksums. Signing is **opt-in**:

1. Add a repository **variable** `SIGNING_ENABLED` = `true`
   (Settings ▸ Secrets and variables ▸ Actions ▸ Variables).
2. Add these repository **secrets**:
   | Secret | What it is |
   |---|---|
   | `MACOS_CERT_P12_BASE64` | Base64 of your Developer ID Application cert + key, exported from Keychain as a `.p12`: `base64 -i DeveloperID.p12 \| pbcopy` |
   | `MACOS_CERT_PASSWORD` | Password you set when exporting the `.p12` |
   | `NOTARY_APPLE_ID` | Apple ID email for notarization |
   | `NOTARY_TEAM_ID` | Your Developer Team ID |
   | `NOTARY_PASSWORD` | App-specific password |
   You can configure all 5 secrets and the variable from the repo root via `gh` (run the prompted
   lines one at a time so passwords stay out of shell history):
   ```bash
   base64 -i DeveloperID.p12 | gh secret set MACOS_CERT_P12_BASE64
   gh secret set MACOS_CERT_PASSWORD
   gh secret set NOTARY_APPLE_ID
   gh secret set NOTARY_PASSWORD
   gh secret set NOTARY_TEAM_ID --body "TEAMID"
   gh variable set SIGNING_ENABLED --body "true"
   ```
   *(In release/CI scripts, always read plist keys with `/usr/libexec/PlistBuddy -c "Print :Key" path/Info.plist` — `defaults read` fails on relative paths.)*
3. Cut a release:
   ```bash
   git tag v0.1.0
   git push origin v0.1.0
   ```
   CI derives the version from the tag: `CFBundleShortVersionString` becomes the tag minus its
   leading `v` (so `v0.1.0` → `0.1.0`), and `CFBundleVersion` becomes the commit count (a monotonic
   build number). No manual `Info.plist` bump is needed for tagged releases.
4. Review the draft release the workflow creates, then publish it.

Without `SIGNING_ENABLED=true`, the workflow still runs and produces an **ad-hoc** `.dmg`/`.zip`
(handy for smoke-testing the pipeline) — just not a distributable, notarized build.

## Versioning

For **CI releases**, just tag `v<version>` — the workflow stamps the version (from the tag) and
build number (commit count) into the bundle automatically (see the CI section above).

For **local release builds**, the version defaults to `CFBundleShortVersionString` /
`CFBundleVersion` in [`Resources/Info.plist`](../Resources/Info.plist); override per build with the
`VERSION` / `BUILD` env vars. Bump the `Info.plist` values when you want a new local default.

## App Store instead of direct distribution

1. Enable App Sandbox in `Resources/Entitlements.plist` (`com.apple.security.app-sandbox: true`)
   and add any sandbox-compatible entitlements your app needs.
2. Use an Xcode-generated archive / App Store signing instead of `release.sh`'s Developer ID +
   notarization path (the App Store signs for you; notarization is not used).

## Shipping `.pkg` installers / HAL audio drivers safely

If you extend this template with a `.pkg` installer or `/Library/Audio/Plug-Ins/HAL/*.driver`:

- **Skip restarting system daemons on unchanged reinstalls:** Re-signing changes Mach-O signatures
  every build even when driver source did not change. Compute a deterministic SHA-256 of the
  driver's source inputs and stamp it into `Info.plist` *before* `codesign`. Have `preinstall`
  record the existing digest, signing `TeamIdentifier`, and whether the driver is already loaded,
  and have `postinstall` skip restarting daemons when nothing changed.
- **Never kill `coreaudiod` alone on macOS 26+:** Restarting `coreaudiod` while `AirPlayXPCHelper`
  stays running can trigger an infinite `AirPlayXPCHelper` remote-driver re-registration loop that
  spikes CPU across every audio app on the Mac and freezes volume keys. Always record the existing
  PIDs of **both** `AirPlayXPCHelper` and `coreaudiod`, send polite `SIGTERM` to both together, and
  only send `SIGKILL` to stubborn *original* PIDs after a short timeout.
- **Don't mutate shared device-wide audio settings unnecessarily:** Read current sample rate and
  buffer frame size first, and keep them if they are already within your acceptable range.

## Pre-public launch checklist

Before flipping a new app repo from **Private** to **Public**:

1. **Secrets & history scan:** Verify no `.p12`, `.cer`, `.key`, `.pem`, `.env`, API tokens, or
   hardcoded `/Users/...` paths exist in tracked files or full git history (`git log --all`).
2. **Privacy & security docs:** Confirm `PRIVACY.md` accurately covers every shipped permission,
   local persistence path, and in-memory buffer, and that `LICENSE` / `NOTICE` list all dependencies.
3. **Branch hygiene:** Prune old merged feature branches so visitors see a clean `main` + tags.
4. **GitHub metadata & Social Preview:** Set the repo description + topics, generate a crisp
   `1280×640` banner with `Scripts/social-preview.swift`, and upload it under
   **Settings ▸ General ▸ Social preview** so GitHub/Discord/X/LinkedIn embeds look polished.
