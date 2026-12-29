# CLAUDE.md

Guidance for Claude Code working in this repository.

## Creating a new app (explicit intent only)

Follow the canonical workflow in **[`docs/FINALIZE.md`](docs/FINALIZE.md)** **only when** the user
**explicitly asks** to create, set up, rebrand, or finalize a new app from this template **and**
the repository is still in its un-rebranded template state (`Scripts/rename.sh` and
`Sources/AppTemplate/` both exist).

**Never trigger finalization or rebranding during template review, auditing, bug fixes,
maintenance, documentation updates, or feature development on AppleFactory itself.** When working
on the upstream template, keep its placeholders and setup scripts intact and run mutating tests
only inside disposable temporary directories (`mktemp -d`).

If `Sources/AppTemplate/` has already been renamed away, the template is already finalized — skip
this and proceed with normal development.

## Tool permissions & local overrides

The committed allowlist in [`.claude/settings.json`](.claude/settings.json) permits only read-only
and verification commands by default. Mutating or code-executing commands (`swift run`,
`Scripts/add-permission.sh`, `git branch`, `xed`) require approval unless you opt in locally by
copying [`.claude/settings.local.json.example`](.claude/settings.local.json.example) to
`.claude/settings.local.json` (git-ignored).

## Everyday commands & conventions

See [`AGENTS.md`](AGENTS.md) for build/test commands, Swift 6 strict-concurrency conventions, the
UI-agnostic core rule, and the layout cheat sheet. When adding features, follow the recipes and
anti-patterns in [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md).

When making product/design decisions on an app built from this template — anything touching
privacy, permissions, networking, data persistence, or destructive actions — follow the compass in
[`docs/PRINCIPLES.md`](docs/PRINCIPLES.md) (privacy-first, offline-by-default, least privilege,
safe-by-default). Deviate from a default only deliberately, minimally, and with disclosed user consent.
