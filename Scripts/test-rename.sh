#!/usr/bin/env bash
#
# Smoke test for the template's core promise: a fresh clone, rebranded, finalized, and stripped of
# scaffolding, still builds and tests. Copies the working tree to a temp dir, runs rename.sh +
# finalize.sh + strip-scaffolding.sh with throwaway values, verifies identity, links, attribution,
# and absence of template markers/CI, then runs `swift build` and `swift test` with a temporary
# scratch path. Never touches the real repo or its .build/ directory.
#
# Run locally before releasing template changes, and in CI (see .github/workflows/rebrand-smoke.yml).
#
# Usage: Scripts/test-rename.sh
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=Scripts/tests/lib-assertions.sh
source "$ROOT/Scripts/tests/lib-assertions.sh"

NEW_NAME="SmokeApp"
NEW_PREFIX="com.smoketest"
NEW_BUNDLE_ID="${NEW_PREFIX}.${NEW_NAME}"
NEW_CATEGORY="public.app-category.productivity"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FIXTURE="$TMP/project"
SCRATCH="$TMP/scratch"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
err() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; }

log "Copying working tree to $FIXTURE (excluding VCS, build caches, node_modules, roadmap.md)"
copy_template_fixture "$ROOT" "$FIXTURE"

cd "$FIXTURE"

log "Sanity: template must be in its un-renamed state"
[[ -d "Sources/AppTemplate" ]] || { err "Sources/AppTemplate missing — not a fresh template?"; exit 1; }

log "rename.sh \"$NEW_NAME\" \"$NEW_PREFIX\""
Scripts/rename.sh "$NEW_NAME" "$NEW_PREFIX"

log "finalize.sh (direct distribution, default sandbox, throwaway repo/category/copyright)"
Scripts/finalize.sh \
    --app "$NEW_NAME" \
    --repo "smoketest/$NEW_NAME" \
    --category "$NEW_CATEGORY" \
    --copyright "Smoke Test"

log "strip-scaffolding.sh \"$NEW_NAME\" (simulating setup.sh's scaffolding removal)"
Scripts/strip-scaffolding.sh "$NEW_NAME"

log "Running shared assertions on the rebranded, stripped project"
assert_app_identity "$FIXTURE" "$NEW_NAME" "$NEW_NAME" "$NEW_BUNDLE_ID" "$NEW_CATEGORY" "true"
assert_no_template_only_ci "$FIXTURE"
assert_no_template_markers "$FIXTURE" stripped
assert_repo_metadata "$FIXTURE" "smoketest/$NEW_NAME"
assert_attribution_preserved "$FIXTURE"
assert_markdown_links_survive "$FIXTURE"

log "swift build && swift test on the rebranded, stripped project (scratch=$SCRATCH)"
assert_working_build_and_tests "$FIXTURE" "$SCRATCH"

echo
log "Smoke test passed: rename + finalize + strip produce a building, tested $NEW_NAME."
