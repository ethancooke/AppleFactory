# Finalizing a freshly cloned template

This is the **canonical workflow** any AI coding assistant (opencode, Cursor, Claude Code, Grok)
follows when a user explicitly asks to turn a freshly cloned or copied AppleFactory template into a
new app. Prefer generating into a fresh sibling directory with `Scripts/factory init`. Leave the
original checkout and Git history intact.

> AI assistants: see the end of this file for the tool-specific entry points
> (`.opencode/skills/`, `.cursor/rules/`, `.grok/skills/`, `CLAUDE.md`). This document is the
> single source of truth.

---

## When to run this (explicit intent only)

Run this workflow **only when both** of the following are true:

1. The user **explicitly asks** to create, set up, rebrand, or finalize a new app from this
   template, **and**
2. The repository is still in its un-rebranded template state (`Scripts/rename.sh` and
   `Sources/AppTemplate/` both exist).

**Never trigger this workflow during template review, auditing, bug fixes, maintenance,
documentation updates, or feature development on AppleFactory itself.** Maintaining the upstream
template requires keeping its placeholders and setup scripts intact; run mutating setup or rebrand
tests only inside disposable temporary directories (`mktemp -d`).

If `Sources/AppTemplate/` has already been renamed away, the repository is already finalized — do
**not** run this workflow again.

---

## Step 1 — Ask these questions

Use values the user already supplied. Resolve missing required fields before writing the config.
The remaining settings are optional.

### 1. Display Name *(required)*
The human-facing name shown in Finder, menus, `CFBundleDisplayName`, `README.md`, and docs. Spaces
and normal punctuation are fine (for example, `Field Notes`, `Plotter`, `Desk Tool`).

### 2. Module Name *(required)*
A valid Swift identifier (`[A-Za-z_][A-Za-z0-9_]*`) used for SPM targets (`<ModuleName>`,
`<ModuleName>Core`), source directories, and the compiled executable name (for example,
`FieldNotes`, `Plotter`, `DeskTool`). The app, Core and test targets must have distinct names
that avoid imported frameworks. `Scripts/factory suggest-module-name "SwiftUI"` suggests
`SwiftUIApp` without changing the display name.

### 3. Full Bundle ID *(required)*
A reverse-DNS `CFBundleIdentifier` such as `dev.example.FieldNotes` or `com.acme.MyApp`.

Apple's `CFBundleIdentifier` rules require dot-separated segments containing **only** ASCII
alphanumerics (`A-Z`, `a-z`, `0-9`) and hyphens (`-`), with at least two segments and no spaces,
underscores, or empty/leading/trailing dots. Even if a Module Name contains underscores (legal in
Swift), the Bundle ID must not — pass `--bundle-id` explicitly in that case.

### 4. One-line description *(required)*
What the app does, in one sentence. Goes into `README.md` and the `AGENTS.md` project summary
(for example, `Organize notes & ideas.`).

### 5. App category *(required)*
An `LSApplicationCategoryType` value. Common ones:
| Value | Category |
|---|---|
| `public.app-category.utilities` | Utilities |
| `public.app-category.productivity` | Productivity |
| `public.app-category.developer-tools` | Developer Tools |
| `public.app-category.graphics-design` | Graphics & Design |
| `public.app-category.music` | Music |
| `public.app-category.photography` | Photography |
| `public.app-category.video` | Video |
| `public.app-category.education` | Education |
| `public.app-category.business` | Business |
| `public.app-category.lifestyle` | Lifestyle |
| `public.app-category.finance` | Finance |
| `public.app-category.health-fitness` | Health & Fitness |
| `public.app-category.games` | Games |
| `public.app-category.social-networking` | Social Networking |
| `public.app-category.news` | News |
| `public.app-category.entertainment` | Entertainment |

### 6. Distribution channel *(required)*
- **`direct`** *(default)* — Developer ID signing + notarization for direct (non-App-Store)
  distribution.
- **`appstore`** — App Store preparation. Requires App Sandbox enabled and omits direct
  notarization/release assumptions (see [`RELEASING.md`](RELEASING.md); direct release scripts are
  not an App Store upload pipeline).

### 7. App Sandbox posture *(required, separate from distribution)*
- **`true`** *(default for both `direct` and `appstore`)* — writes
  `com.apple.security.app-sandbox = true` to `Resources/Entitlements.plist`.
- **`false`** — allowed **only** for deliberate unsandboxed `direct` utilities. Rejected when
  `--distribution appstore` is selected.

### 8. Permissions / system APIs *(optional, multi-select)*
Each selected permission adds a usage-description key to `Resources/Info.plist` (a plain sentence
explaining why the app needs access) and/or the matching entitlement key to
`Resources/Entitlements.plist`. The single source of truth is `Scripts/lib/capabilities.json`
(run `Scripts/add-permission.sh --list` for the complete list):

| Slug | Info.plist key | Entitlements.plist key | Sandbox scope |
|---|---|---|---|
| `camera` | `NSCameraUsageDescription` | `com.apple.security.device.camera` | Both |
| `microphone` | `NSMicrophoneUsageDescription` | `com.apple.security.device.audio-input` | Both |
| `system-audio` | `NSAudioCaptureUsageDescription` | `com.apple.security.device.audio-input` | Both |
| `location` | `NSLocationUsageDescription` | `com.apple.security.personal-information.location` | Both |
| `contacts` | `NSContactsUsageDescription` | `com.apple.security.personal-information.addressbook` | Both |
| `calendars-write-only` | `NSCalendarsWriteOnlyAccessUsageDescription` | `com.apple.security.personal-information.calendars` | Both |
| `calendars-full` | `NSCalendarsFullAccessUsageDescription` | `com.apple.security.personal-information.calendars` | Both |
| `reminders` | `NSRemindersFullAccessUsageDescription` | `com.apple.security.personal-information.calendars` | Both |
| `photos-add-only` | `NSPhotoLibraryAddUsageDescription` | `com.apple.security.personal-information.photos-library` | Both |
| `photos` | `NSPhotoLibraryUsageDescription` | `com.apple.security.personal-information.photos-library` | Both |
| `bluetooth` | `NSBluetoothAlwaysUsageDescription` | `com.apple.security.device.bluetooth` | Sandbox only |
| `usb` | _(none)_ | `com.apple.security.device.usb` | Sandbox only |
| `files-read-only` | _(none)_ | `com.apple.security.files.user-selected.read-only` | Sandbox only |
| `files-read-write` | _(none)_ | `com.apple.security.files.user-selected.read-write` | Sandbox only |
| `network-client` | _(none)_ | `com.apple.security.network.client` | Sandbox only |

For each chosen permission, ask the user for the one-sentence usage description (the *why*), then
apply it verbatim with `Scripts/add-permission.sh` (or in the `capabilities` array of a
`schemaVersion: 1` config) — do not paraphrase. Prefer least privilege (`files-read-only`,
`calendars-write-only`, `photos-add-only`) over broader access levels.

### 9. Copyright holder *(optional)*
Defaults to `<DisplayName> contributors` (or `<ModuleName> contributors`). Set to a company or
person (for example, `Moss & Pine`) to override.

### 10. GitHub `owner/repo` *(optional)*
For example, `acme/my-app`. When provided, replaces `ethancooke/AppleFactory` in repository links
and updates `.github/CODEOWNERS`. When omitted, `finalize.sh` removes `.github/CODEOWNERS` and
omits `ethancooke/AppleFactory` contact links from `.github/ISSUE_TEMPLATE/config.yml` cleanly
instead of leaving stale template links.

### 11. Template scaffolding mode *(optional)*

Use `"keepScaffolding": false` to omit template setup files. Set it to `true` to retain
reference guides and scripts. Generated apps exclude the factory CLI, preset assets,
template-only workflows and regression fixtures in both modes.

### 12. Preset and integrations *(optional)*

Start with `minimal` for a blank window, `desktop` for the text inspector, or `menuBar` for a
status item. Only `desktop` supports `appIntents` and `onDeviceSummarization`. Select each
integration explicitly in the `integrations` array. The legacy rename workflow retains the
upstream Greeting sample.

---

## Step 2 — Preview and generate

Prepare a schema version 1 config outside the template using the user's choices.
The following complete example uses the bundled Field Notes sample. Replace both variables
for a custom project. The destination must be new, outside the checkout and free of `..`
path components.

```bash
config="Scripts/tests/fixtures/configs/minimal-direct-sandboxed.json"
destination="$(dirname "$PWD")/FieldNotes"
Scripts/factory init --config "$config" --destination "$destination" --dry-run --json
Scripts/factory init --config "$config" --destination "$destination" --json
Scripts/factory verify --path "$destination" --quick
cd "$destination"
```

Review the preview before generating. Run subsequent checks and make any edits in the
generated project. The template remains untouched.

### Explicit in-place setup

Only when the user specifically wants to replace a clean checkout, use
`Scripts/setup.sh --in-place --preset minimal` with the chosen preset. Setup presents a file
plan and verifies a staged project before replacing template files. Keep a backup. If setup
reports local changes, use a new destination. Never refresh ownership hashes to bypass a
warning in a user's project. Setup does not replace Git history or publish a repository.

### Legacy compatibility

Use the following commands only in a separate disposable clone for the legacy Greeting sample.
They lack the staged verification and rollback provided by `Scripts/setup.sh --in-place`.

```bash
# Rebrand targets, module names, bundle ID, and display name.
# Explicit form (recommended whenever Display Name != Module Name or using a full Bundle ID):
Scripts/rename.sh \
  --module "<ModuleName>" \
  --bundle-id "<FullBundleID>" \
  --display-name "<DisplayName>"

# Legacy 2-arg form (when Display Name == Module Name and Bundle ID == <prefix>.<ModuleName>):
# Scripts/rename.sh "<ModuleName>" "<BundleIDPrefix>"

# Apply category, description, copyright, distribution, sandbox, and optional repo URL.
# Omit --repo if no GitHub repository is configured yet.
Scripts/finalize.sh \
  --app "<ModuleName>" \
  --display-name "<DisplayName>" \
  --description "<Description>" \
  --category "<category>" \
  [--repo "<owner/repo>"] \
  [--copyright "<holder>"] \
  --distribution direct|appstore \
  --sandbox true|false

# Optional (recommended): strip verified, unchanged template scaffolding.
Scripts/strip-scaffolding.sh "<ModuleName>" \
  --display-name "<DisplayName>" \
  --description "<Description>" \
  --distribution direct|appstore \
  --sandbox true|false
```

Run `rename.sh` **before** `finalize.sh`, and run `strip-scaffolding.sh` (if chosen) **after**
`finalize.sh`.

- `finalize.sh` and `Scripts/factory init` remove template-only CI
  (`.github/workflows/rebrand-smoke.yml`, `.github/workflows/matrix.yml`) in **both** retained and
  stripped modes so generated apps never inherit template-only jobs.
- `strip-scaffolding.sh` removes only verified, unchanged template-owned files and preserves custom
  files in `.cursor/`, `.opencode/`, `.grok/`, and `.claude/`.

---

## Step 3 — Review the generated app

1. **README.md & AGENTS.md** — confirm the H1, opening description, distribution/sandbox notes, and
   project summary match the user's answers accurately.
2. **Permissions (Q8)** — verify configured capabilities. For any additional permission, run
   `Scripts/add-permission.sh <permission> "<reason>"` (`Scripts/add-permission.sh --list` shows
   the slugs). Pass the user's reason verbatim — do not paraphrase. Never add XML comments to
   `Resources/Entitlements.plist` (`codesign` rejects them).
3. **PRIVACY.md** — if any permission accesses user data or makes network connections, update the
   file to disclose it accurately. Otherwise keep the offline/no-collection statement updated with
   the app's name.
4. **SECURITY.md** — confirm no stale `ethancooke/AppleFactory` references remain and that the
   reporting guidance matches the new repo (or omits broken links when `--repo` was omitted).
5. **Legacy sample code (Q12)** — only if the user chose legacy rename and asked to delete the sample, remove
   `Sources/<ModuleName>Core/Models/Greeting.swift`,
   `Sources/<ModuleName>Core/Services/GreetingService.swift`, and
   `Tests/<ModuleName>CoreTests/GreetingServiceTests.swift`, then update `ContentView` and the view
   model (and app tests) so nothing references them.

---

## Step 4 — Verify

```bash
Scripts/verify.sh    # debug build + release build + tests; prints only failures
```

(`Scripts/verify.sh --quick` skips the release build during fast inner-loop checks.)

---

## Step 5 — Hand off

Report the generated project location, selected preset, privacy choices and verification
results. Leave version control setup and publishing separate. Review the intended files with
the user before staging anything.

If they retained scaffolding, remind them they can run `Scripts/strip-scaffolding.sh "<ModuleName>"`
later to slim `AGENTS.md`/`CLAUDE.md`/`README.md` and remove template-only scripts once no longer
needed.

---

## Tool-specific entry points

These files all point back to this document and require **explicit user intent** to create or
rebrand a new app before triggering:

| Tool | Entry file | Trigger |
|---|---|---|
| opencode | `.opencode/skills/finalize-template/SKILL.md` | Triggers only when the user explicitly asks to set up, create, rebrand, or finalize a new app in an un-rebranded clone. |
| Cursor | `.cursor/rules/finalize-template.mdc` | Agent-requested rule (`alwaysApply: false`, no broad `globs`); applies only when the user explicitly requests app setup/rebranding. |
| Claude Code | `CLAUDE.md` | Read on session start; instructs Claude to finalize only on explicit app-creation intent, never during template maintenance. |
| Grok | `.grok/skills/finalize-template/SKILL.md` | Triggers only when the user explicitly asks to set up, create, rebrand, or finalize a new app in an un-rebranded clone. |
| All tools | `AGENTS.md` | "Creating a new app from this template (explicit intent only)" section points here. |
