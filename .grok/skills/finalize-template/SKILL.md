---
name: finalize-template
description: Use ONLY when the user explicitly asks to create, set up, rebrand, or finalize a new app from a freshly cloned AppleFactory template (e.g. "set up this template", "create a new app from AppleFactory", "rebrand/finalize this clone"). Never trigger during template review, auditing, bug fixes, maintenance, documentation updates, or feature development on AppleFactory itself.
---

# Finalize a freshly cloned AppleFactory template (explicit intent only)

The single canonical workflow — questions, identifier rules, script arguments, category/permission
tables, and verification steps — lives in **[`docs/FINALIZE.md`](docs/FINALIZE.md)**. Read it
first, then execute it.

## When to trigger

Trigger **only when both** conditions are met:

1. The user **explicitly asks** to create, set up, rebrand, or finalize a new app from this
   template, **and**
2. The repository is still in its un-rebranded state (`Scripts/rename.sh` and
   `Sources/AppTemplate/` both exist).

**Never trigger** during template review, auditing, bug fixes, maintenance, documentation updates,
or feature development on AppleFactory itself. Do not run if `Sources/AppTemplate/` has already
been renamed away.

## How to run it

1. **Gather answers first** (`docs/FINALIZE.md` § Step 1): batch independent questions with
   `ask_user_question` before modifying any files — display name, module name, full bundle ID,
   one-line description, category, preset (`minimal`, `desktop`, or `menuBar`), distribution
   (`direct` or `appstore`), sandbox posture (`true` default; `false` only for deliberate
   unsandboxed direct utilities), optional permissions, optional desktop integrations, optional
   copyright holder, optional GitHub `owner/repo`, and destination path / scaffolding preference.
2. **Preview and generate** (`docs/FINALIZE.md` § Step 2) via `run_terminal_command`: write a
   `schemaVersion: 1` config JSON, run
   `Scripts/factory init --config <file> --destination <path> --dry-run --json` to preview exact
   changes without touching disk, then run `Scripts/factory init --config <file> --destination <path>`
   (or use the legacy in-place `rename.sh`/`finalize.sh` scripts if rebranding in place).
3. **Permissions & privacy** (`docs/FINALIZE.md` § Step 3): use `Scripts/add-permission.sh` with
   verbatim user reasons for any added permissions, update `PRIVACY.md` honestly, and keep
   `Resources/Entitlements.plist` free of XML comments.
4. **Verify and hand off** (`docs/FINALIZE.md` § Steps 4–5): run `Scripts/verify.sh` and
   `Scripts/factory audit-privacy`, fix any failures, and hand off for review and commit.
