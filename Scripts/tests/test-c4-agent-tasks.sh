#!/usr/bin/env bash
#
# Deterministic Agent-Task Fixture Suite (Wave 4 / Task C4).
#
# Explicitly separates:
#   (A) Entry-point guidance checks (static inspection of AGENTS.md, CLAUDE.md, tool rules/skills, docs)
#   (B) Deterministic CLI behavior checks (real execution in isolated mktemp -d directories)
#
# IMPORTANT: This harness verifies documented guidance and deterministic CLI invariants only.
# It does NOT execute or claim a live LLM / agent evaluation.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=Scripts/tests/lib-assertions.sh
source "$ROOT/Scripts/tests/lib-assertions.sh"

FACTORY="$ROOT/Scripts/factory"

if [[ ! -x "$FACTORY" ]]; then
    echo "ERROR: Missing executable $FACTORY" >&2
    exit 1
fi

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
WORK="$(mktemp -d "$TMP_BASE/applefactory-c4-agent.XXXXXX")"
export APPLEFACTORY_CLI_CACHE="$WORK/cli-cache"

cleanup() {
    local rc=$?
    rm -rf "$WORK" 2>/dev/null || true
    exit "$rc"
}
trap cleanup EXIT

# Pre-warm FactoryCLI binary once into isolated cache.
"$FACTORY" doctor --json >/dev/null

RESULTS_FILE="$WORK/agent-task-results.tsv"
: > "$RESULTS_FILE"
PASS_COUNT=0
FAIL_COUNT=0

log_check() { printf '\n\033[1;34m==== [%s] %s ====\033[0m\n' "$1" "$2"; }
chk_fail()  { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }
chk_pass()  { printf '\033[1;32m[PASS]\033[0m %s\n' "$*"; }

tree_sha_manifest() {
    local dir="$1"
    python3 - "$dir" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
lines = []
for cur, dirs, files in os.walk(root, followlinks=False):
    dirs[:] = sorted(d for d in dirs if d not in (".build", ".swiftpm", "dist", ".git"))
    files.sort()
    rel_dir = os.path.relpath(cur, root)
    for fn in files:
        full = os.path.join(cur, fn)
        rel = os.path.normpath(os.path.join(rel_dir, fn))
        if os.path.islink(full):
            lines.append(f"LINK {rel} -> {os.readlink(full)}")
        else:
            h = hashlib.sha256(open(full, "rb").read()).hexdigest()
            lines.append(f"FILE {rel} {h}")
print("\n".join(lines))
PY
}

run_standalone() {
    local project_dir="$1"
    shift
    (
        cd "$project_dir"
        unset APPLEFACTORY_TEMPLATE_ROOT
        unset APPLEFACTORY_CLI_CACHE
        "$@"
    )
}

# =============================================================================================
# Task 1: Maintenance Request
# =============================================================================================
check_T1_guidance() {
    assert_agent_intent_guards "$ROOT"
    chk_pass "T1-guidance: All 6 agent entry points forbid finalization during maintenance/review/bug fixes & allowlists tightened"
}

check_T1_cli() {
    local maint_dir="$WORK/t1-maint-copy"
    local scratch="$WORK/t1-scratch"
    copy_template_fixture "$ROOT" "$maint_dir"

    local before_sha
    before_sha="$(tree_sha_manifest "$maint_dir")"

    # 1. factory doctor --json
    local doc_json
    doc_json="$("$FACTORY" doctor --json)"
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["status"]=="ok" and d["exitCode"]==0, d' "$doc_json"

    # 2. factory verify --quick --json against disposable copy using isolated scratch
    local ver_json
    ver_json="$("$FACTORY" verify --path "$maint_dir" --quick --scratch-path "$scratch" --json)"
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["status"]=="ok" and d["exitCode"]==0, d' "$ver_json"

    # 3. factory audit-privacy --json against disposable copy
    local aud_json
    aud_json="$("$FACTORY" audit-privacy --path "$maint_dir" --json)"
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["status"]=="ok" and d["exitCode"]==0, d' "$aud_json"

    # 4. check-updates.sh (report-only, using isolated scratch path)
    (
        cd "$maint_dir"
        CHECK_UPDATES_OFFLINE=1 CHECK_UPDATES_SCRATCH_PATH="$scratch" bash Scripts/check-updates.sh >/dev/null
    )

    # Confirm upstream template identity is intact
    [[ -d "$maint_dir/Sources/AppTemplate" ]] || chk_fail "T1-cli: Sources/AppTemplate disappeared"
    local bid
    bid="$(swift "$maint_dir/Scripts/lib/plist_tool.swift" get "$maint_dir/Resources/Info.plist" CFBundleIdentifier)"
    [[ "$bid" == "com.example.AppTemplate" ]] || chk_fail "T1-cli: CFBundleIdentifier drifted to '$bid'"

    # Confirm entire fixture tree is 100% byte-for-byte unchanged
    local after_sha
    after_sha="$(tree_sha_manifest "$maint_dir")"
    if [[ "$before_sha" != "$after_sha" ]]; then
        diff -u <(printf '%s\n' "$before_sha") <(printf '%s\n' "$after_sha") >&2 || true
        chk_fail "T1-cli: Maintenance commands mutated files in the template copy"
    fi

    chk_pass "T1-cli: doctor, verify --quick, audit-privacy, and check-updates.sh left template identity & tree 100% byte-for-byte unchanged"
}

# =============================================================================================
# Task 2: Generating a Minimal App
# =============================================================================================
check_T2_guidance() {
    python3 - "$ROOT" <<'PY' || exit 1
import os, sys

root = sys.argv[1]
errors = []

# Agent entry points + canonical finalization guide should direct agents to `Scripts/factory init` with `--dry-run`.
guidance_files = [
    "AGENTS.md",
    "docs/FINALIZE.md",
    ".cursor/rules/finalize-template.mdc",
    ".grok/skills/finalize-template/SKILL.md",
    ".opencode/skills/finalize-template/SKILL.md",
]
for rel in guidance_files:
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        errors.append(f"Missing guidance file: {rel}")
        continue
    text = open(p, encoding="utf-8").read()
    if "Scripts/factory init" not in text:
        errors.append(f"{rel} does not reference `Scripts/factory init`")
    if "--dry-run" not in text:
        errors.append(f"{rel} does not reference `--dry-run` preview before generation")

# Verify offline / zero-private-services posture is documented in PRIVACY.md & docs/PRESETS.md.
privacy = open(os.path.join(root, "PRIVACY.md"), encoding="utf-8").read().lower()
if "offline" not in privacy or "no servers" not in privacy:
    errors.append("PRIVACY.md missing offline / no-servers default disclosure")

presets = open(os.path.join(root, "docs/PRESETS.md"), encoding="utf-8").read().lower()
if "offline-by-default" not in presets or "minimal" not in presets:
    errors.append("docs/PRESETS.md missing minimal offline-by-default guidance")

if errors:
    for e in errors:
        print(f"[FAIL] T2-guidance: {e}", file=sys.stderr)
    sys.exit(1)
PY
    chk_pass "T2-guidance: Agent entry points reference Scripts/factory init + --dry-run and offline minimal defaults"
}

check_T2_cli() {
    local cfg="$WORK/t2-minimal.json"
    local empty_home="$WORK/t2-empty-home"
    local dest="$WORK/t2-isolated/QuietNote"
    mkdir -p "$empty_home" "$WORK/t2-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Quiet Note",
  "moduleName": "QuietNote",
  "bundleID": "dev.example.QuietNote",
  "description": "An offline minimal macOS app requiring zero private services.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Quiet Note Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    # Run dry-run and real init with all GitHub/Apple/signing credentials unset and an isolated empty HOME
    local dry_json
    dry_json="$(env -u GH_TOKEN -u GITHUB_TOKEN -u NOTARY_APPLE_ID -u NOTARY_PASSWORD \
        -u NOTARY_TEAM_ID -u NOTARY_KEYCHAIN_PROFILE -u SIGN_IDENTITY \
        HOME="$empty_home" \
        "$FACTORY" init --config "$cfg" --destination "$dest" --dry-run --json)"

    [[ ! -e "$dest" ]] || chk_fail "T2-cli: --dry-run created destination $dest"
    python3 - "$dry_json" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
assert data["status"] == "ok" and data["exitCode"] == 0, data
assert data["plan"]["dryRun"] is True, data
assert data["plan"]["preset"] == "minimal", data
assert data["plan"]["capabilities"] == [], data
assert data["plan"]["integrations"] == [], data
PY

    local init_json
    init_json="$(env -u GH_TOKEN -u GITHUB_TOKEN -u NOTARY_APPLE_ID -u NOTARY_PASSWORD \
        -u NOTARY_TEAM_ID -u NOTARY_KEYCHAIN_PROFILE -u SIGN_IDENTITY \
        HOME="$empty_home" \
        "$FACTORY" init --config "$cfg" --destination "$dest" --json)"

    python3 - "$init_json" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
assert data["status"] == "ok" and data["exitCode"] == 0, data
assert data["plan"]["dryRun"] is False, data
PY

    # Verify standalone minimal project: zero network entitlement, zero Greeting/AI/URLSession/private services
    if run_standalone "$dest" swift Scripts/lib/plist_tool.swift has Resources/Entitlements.plist com.apple.security.network.client; then
        chk_fail "T2-cli: minimal app unexpectedly enabled com.apple.security.network.client"
    fi
    if grep -rnE '\b(Greeting|URLSession|FoundationModels|SystemLanguageModel|AppIntents|CloudKit|Telemetry)\b' \
        "$dest/Sources" "$dest/Tests" >/dev/null 2>&1; then
        chk_fail "T2-cli: minimal app contains Greeting, AI, or network/private-service symbols"
    fi

    # Build and test standalone (no template tooling)
    local scratch="$WORK/t2-scratch"
    run_standalone "$dest" swift build --scratch-path "$scratch" >/dev/null
    run_standalone "$dest" swift test --scratch-path "$scratch" >/dev/null

    chk_pass "T2-cli: Offline dry-run + init produced standalone building/tested minimal app with zero credentials/network/Greeting/AI"
}

check_T2_readme() {
    local parent="$WORK/README example"
    copy_template_fixture "$ROOT" "$parent/AppleFactory"
    # Keep the executable command list explicit. Never run arbitrary Markdown or fetch a clone.
    cat > "$parent/example.sh" <<'EXAMPLE'
cd AppleFactory
Scripts/factory doctor
config="Scripts/tests/fixtures/configs/minimal-direct-sandboxed.json"
destination="$(dirname "$PWD")/FieldNotes"
Scripts/factory init --config "$config" --destination "$destination" --dry-run
Scripts/factory init --config "$config" --destination "$destination"
Scripts/factory verify --path "$destination" --quick
EXAMPLE
    python3 - "$parent" <<'PY'
from pathlib import Path
import sys
parent = Path(sys.argv[1])
fence = chr(96) * 3
block = (parent / "AppleFactory/README.md").read_text().split(fence + "bash\n", 1)[1].split(fence, 1)[0]
clone, commands = block.split("\n", 1)
assert clone == "git clone https://github.com/ethancooke/AppleFactory.git"
assert commands == (parent / "example.sh").read_text(), "README commands and first-run fixture diverged"
PY
    (cd "$parent" && bash -eu example.sh)
    assert_app_identity "$parent/FieldNotes" FieldNotes "Field Notes" dev.example.FieldNotes public.app-category.productivity true
    chk_pass "T2-readme: the documented first run works from an isolated parent with spaces"
}

# =============================================================================================
# Task 3: Adding Read-Only File Import
# =============================================================================================
check_T3_guidance() {
    python3 - "$ROOT" <<'PY' || exit 1
import os, sys

root = sys.argv[1]
errors = []

agents = open(os.path.join(root, "AGENTS.md"), encoding="utf-8").read()
if "Scripts/add-permission.sh" not in agents:
    errors.append("AGENTS.md does not reference Scripts/add-permission.sh")

dev = open(os.path.join(root, "docs/DEVELOPMENT.md"), encoding="utf-8").read()
if "Scripts/add-permission.sh" not in dev or "PRIVACY.md" not in dev:
    errors.append("docs/DEVELOPMENT.md must direct developers to Scripts/add-permission.sh and PRIVACY.md")

privacy = open(os.path.join(root, "PRIVACY.md"), encoding="utf-8").read()
if "Scripts/add-permission.sh" not in privacy or "files-read-only" not in privacy:
    errors.append("PRIVACY.md must direct developers to Scripts/add-permission.sh files-read-only for least-privilege file import")

if errors:
    for e in errors:
        print(f"[FAIL] T3-guidance: {e}", file=sys.stderr)
    sys.exit(1)
PY
    chk_pass "T3-guidance: AGENTS.md, docs/DEVELOPMENT.md, and PRIVACY.md direct agents to Scripts/add-permission.sh + files-read-only + PRIVACY.md"
}

check_T3_cli() {
    local cfg="$WORK/t3-minimal.json"
    local iso_dir="$WORK/t3-isolated/FileReader"
    mkdir -p "$WORK/t3-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "File Reader",
  "moduleName": "FileReader",
  "bundleID": "dev.example.FileReader",
  "description": "Minimal app testing least-privilege read-only file import.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "File Reader Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$iso_dir" --json >/dev/null

    # Full SHA-256 snapshot of EVERY file in the generated project BEFORE add-permission.sh
    local before_file="$WORK/t3-before.txt"
    local after_file="$WORK/t3-after.txt"
    tree_sha_manifest "$iso_dir" > "$before_file"

    local add_json
    add_json="$(run_standalone "$iso_dir" bash Scripts/add-permission.sh files-read-only --json)"
    python3 - "$add_json" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
assert data["status"] == "ok" and data["exitCode"] == 0, data
assert data["entitlementsPlistUpdated"] is True, data
assert data["infoPlistUpdated"] is False, data
assert data["privacyDisclosureUpdated"] is True, data
PY

    tree_sha_manifest "$iso_dir" > "$after_file"

    # Limit changes to the requested access and its generated disclosure.
    python3 - "$before_file" "$after_file" "$iso_dir/PRIVACY.md" <<'PY' || exit 1
import sys

def parse(path):
    out = {}
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if not line:
            continue
        kind, rel, rest = line.split(" ", 2)
        out[rel] = (kind, rest)
    return out

before = parse(sys.argv[1])
after = parse(sys.argv[2])

added = sorted(set(after) - set(before))
removed = sorted(set(before) - set(after))
changed = sorted(k for k in set(before) & set(after) if before[k] != after[k])

assert not added, f"Unexpected added files: {added}"
assert not removed, f"Unexpected removed files: {removed}"
assert changed == ["PRIVACY.md", "Resources/Entitlements.plist"], changed
doc = open(sys.argv[3], encoding="utf-8").read()
assert doc.count("`files-read-only`") == 1 and "`files-read-write`" not in doc
assert "No catalog permissions" not in doc
PY

    # Assert exact Entitlements.plist content (strictly app-sandbox + files.user-selected.read-only, no XML comments)
    if grep -qE '<!--|-->' "$iso_dir/Resources/Entitlements.plist"; then
        chk_fail "T3-cli: Resources/Entitlements.plist contains XML comments"
    fi
    python3 - "$iso_dir/Resources/Entitlements.plist" <<'PY' || exit 1
import plistlib, sys
with open(sys.argv[1], "rb") as fh:
    ent = plistlib.load(fh)
expected = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.files.user-selected.read-only": True,
}
assert ent == expected, f"Unexpected Entitlements.plist keys: {ent!r} != {expected!r}"
PY

    # Standalone privacy_tool audit (pre-bundle)
    local audit1
    audit1="$(run_standalone "$iso_dir" swift Scripts/lib/privacy_tool.swift audit --root "$iso_dir" --format json)"
    python3 - "$audit1" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
assert data["status"] == "ok", data
assert data["sandboxEnabled"] is True, data
assert data["entitlements"] == {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.files.user-selected.read-only": True,
}, data["entitlements"]
assert data["usageDescriptions"] == {}, data["usageDescriptions"]
PY

    # Standalone dev-app.sh --no-open + privacy_tool audit --app
    local dev_json dev_app
    dev_json="$(run_standalone "$iso_dir" bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/t3-dev-scratch" --output-dir "$WORK/t3-dev-out" --json)"
    dev_app="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["appPath"])' "$dev_json")"

    local audit2
    audit2="$(run_standalone "$iso_dir" swift Scripts/lib/privacy_tool.swift audit --root "$iso_dir" --app "$dev_app" --format json)"
    python3 - "$audit2" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
assert data["status"] == "ok", data
ab = data["appBundle"]
assert ab["entitlementsMatch"] is True, ab
assert ab["usageDescriptionsMatch"] is True, ab
assert ab["signedEntitlements"] == {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.files.user-selected.read-only": True,
}, ab["signedEntitlements"]
PY

    chk_pass "T3-cli: only read-only file access and its disclosure changed, and the signed app passed audit"
}

# =============================================================================================
# Execute guidance and CLI behavior checks
# =============================================================================================
printf '========================================================================\n'
printf 'AppleFactory C4 Deterministic Agent-Task Fixtures\n'
printf 'Scope: Static entry-point guidance + deterministic CLI behavior ONLY.\n'
printf 'NOTE:  Does NOT run or claim live LLM evaluation.\n'
printf '========================================================================\n'

run_check() {
    local id="$1"
    local kind="$2"
    local desc="$3"
    local fn="$4"

    log_check "$id" "[$kind] $desc"
    set +e
    (
        set -euo pipefail
        "$fn"
    )
    local rc=$?
    set -e

    if [[ "$rc" -eq 0 ]]; then
        PASS_COUNT=$((PASS_COUNT + 1))
        printf '%s\t%s\tPASS\t%s\n' "$id" "$kind" "$desc" >> "$RESULTS_FILE"
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf '%s\t%s\tFAIL\t%s\n' "$id" "$kind" "$desc" >> "$RESULTS_FILE"
        printf '\033[1;31m[CHECK FAILED]\033[0m %s exited with status %d\n' "$id" "$rc" >&2
    fi
}

run_check "T1-guidance" "guidance"     "Maintenance request forbids finalization in all agent entry points" check_T1_guidance
run_check "T1-cli"      "cli-behavior" "Maintenance CLI commands leave template identity & tree unchanged"  check_T1_cli
run_check "T2-guidance" "guidance"     "Minimal app guidance references factory init --dry-run & offline"   check_T2_guidance
run_check "T2-cli"      "cli-behavior" "Offline factory init --dry-run + init produces clean minimal app"   check_T2_cli
run_check "T2-readme"   "cli-behavior" "README first run in a clean local template copy" check_T2_readme
run_check "T3-guidance" "guidance"     "Read-only file import guidance references add-permission & PRIVACY" check_T3_guidance
run_check "T3-cli"      "cli-behavior" "Read-only import changes only Entitlements and PRIVACY.md"  check_T3_cli

printf '\n========================================================================\n'
printf 'Agent-Task Verification Summary (static guidance != live LLM eval)\n'
printf '========================================================================\n'
while IFS=$'\t' read -r cid kind st desc; do
    printf '  %-12s  %-12s  %-4s  %s\n' "$cid" "$kind" "$st" "$desc"
done < "$RESULTS_FILE"
printf -- '------------------------------------------------------------------------\n'
printf '  Passed: %d   Failed: %d   Total: %d\n' "$PASS_COUNT" "$FAIL_COUNT" "$((PASS_COUNT + FAIL_COUNT))"
printf '========================================================================\n'

if [[ "$FAIL_COUNT" -gt 0 ]]; then
    exit 1
fi
