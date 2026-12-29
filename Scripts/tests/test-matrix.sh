#!/usr/bin/env bash
#
# Independent Cross-Project Acceptance Matrix Runner (Wave 4 / Task C4).
# Exercises matrix rows M1-M10 via public commands in clean isolated mktemp -d directories
# without access to template tooling inside generated projects, and never writes to the
# upstream repository's .build/ or dist/ directories.
#
# Usage:
#   Scripts/tests/test-matrix.sh [--mode pr|full] [--only M1,M4,...]
#
# Modes:
#   pr    Fast PR subset: M1, M4, M6, M7, M10
#   full  Complete matrix: M1, M2, M3, M4, M5, M6, M7, M8, M9, M10 (default)
#
# Environment:
#   APPLEFACTORY_MATRIX_EXPORT  Fresh directory for M9 archives and reference plists.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=Scripts/tests/lib-assertions.sh
source "$ROOT/Scripts/tests/lib-assertions.sh"

FACTORY="$ROOT/Scripts/factory"

MODE="full"
ONLY_RAW=""

usage() {
    cat <<'EOF'
Usage:
  Scripts/tests/test-matrix.sh [--mode pr|full] [--only M1,M4,...]

Options:
  --mode pr|full    pr runs M1,M4,M6,M7,M10; full runs M1-M10 (default: full).
  --only LIST       Comma-separated matrix row IDs to execute (overrides --mode).
  -h, --help        Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            [[ $# -ge 2 ]] || { echo "ERROR: --mode requires pr or full." >&2; exit 2; }
            MODE="$2"; shift 2
            ;;
        --only)
            [[ $# -ge 2 ]] || { echo "ERROR: --only requires a comma-separated list of row IDs." >&2; exit 2; }
            ONLY_RAW="$2"; shift 2
            ;;
        -h|--help)
            usage; exit 0
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case "$MODE" in
    pr|full) ;;
    *)
        echo "ERROR: Unsupported --mode '$MODE' (expected pr or full)." >&2
        exit 2
        ;;
esac

if [[ ! -x "$FACTORY" ]]; then
    echo "ERROR: Missing executable $FACTORY" >&2
    exit 1
fi

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
WORK="$(mktemp -d "$TMP_BASE/applefactory-matrix.XXXXXX")"
export APPLEFACTORY_CLI_CACHE="$WORK/cli-cache"

cleanup() {
    local rc=$?
    rm -rf "$WORK" 2>/dev/null || true
    exit "$rc"
}
trap cleanup EXIT

# Pre-warm FactoryCLI binary once into the isolated temp cache before running rows.
"$FACTORY" doctor --json >/dev/null

PASS_ROWS=()
FAIL_ROWS=()
RESULTS_FILE="$WORK/matrix-results.tsv"
: > "$RESULTS_FILE"

log_row() { printf '\n\033[1;34m==== [%s] %s ====\033[0m\n' "$1" "$2"; }
row_fail() { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }
row_pass() { printf '\033[1;32m[PASS]\033[0m %s\n' "$*"; }
row_note() { printf '\033[1;33m[NOTE]\033[0m %s\n' "$*"; }

# Snapshot SHA-256 of all regular files in a directory (excluding ephemeral build/dist dirs).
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

# Move generated project into a clean standalone parent dir and run a command with
# APPLEFACTORY_TEMPLATE_ROOT unset so generated scripts cannot depend on template tooling.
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

assert_no_template_leaks() {
    local dir="$1"
    local mode="$2" # stripped | retained

    local always_forbidden=(
        "roadmap.md"
        "Tools"
        "Templates"
        "Scripts/factory"
        ".github/workflows/rebrand-smoke.yml"
        ".github/workflows/matrix.yml"
        ".git"
        ".build"
        "dist"
    )
    local item
    for item in "${always_forbidden[@]}"; do
        if [[ -e "$dir/$item" ]]; then
            row_fail "Template-only path leaked into generated project ($mode): $item"
        fi
    done

    if [[ "$mode" == "stripped" ]]; then
        local stripped_forbidden=(
            "Scripts/setup.sh"
            "Scripts/rename.sh"
            "Scripts/finalize.sh"
            "Scripts/strip-scaffolding.sh"
            "Scripts/test-rename.sh"
            "Scripts/lib/template_ops.swift"
            "Scripts/lib/template-manifest.json"
            "Scripts/tests"
            "docs/FINALIZE.md"
            "INSTRUCTIONS.md"
        )
        for item in "${stripped_forbidden[@]}"; do
            if [[ -e "$dir/$item" ]]; then
                row_fail "Scaffolding path survived stripped generation: $item"
            fi
        done
    fi
}

verify_signed_app_contract() {
    local app_path="$1"
    local executable="$2"
    local expected_sandbox="$3"     # true | false
    local expect_no_network="$4"    # yes | no
    local expected_lsui="$5"        # true | absent | any
    local label="$6"

    [[ -d "$app_path" ]] || row_fail "$label: missing .app bundle at $app_path"

    codesign --verify --deep --strict "$app_path" >/dev/null 2>&1 \
        || row_fail "$label: codesign --verify --deep --strict failed for $app_path"

    local bin="$app_path/Contents/MacOS/$executable"
    [[ -x "$bin" ]] || row_fail "$label: missing executable $bin"
    local archs
    archs="$(lipo -archs "$bin")"
    [[ "$archs" == "arm64" ]] || row_fail "$label: expected exact lipo -archs 'arm64', got '$archs'"

    local info_plist="$app_path/Contents/Info.plist"
    plutil -lint "$info_plist" >/dev/null 2>&1 || row_fail "$label: bundled Info.plist failed plutil -lint"

    if [[ "$expected_lsui" != "any" ]]; then
        python3 - "$info_plist" "$expected_lsui" "$label" <<'PY' || exit 1
import plistlib, sys
info_path, expected_lsui, label = sys.argv[1:4]
with open(info_path, "rb") as fh:
    info = plistlib.load(fh)
if expected_lsui == "true":
    assert info.get("LSUIElement") is True, f"{label}: expected LSUIElement=True, got {info.get('LSUIElement')!r}"
elif expected_lsui == "absent":
    assert info.get("LSUIElement") is not True, f"{label}: expected LSUIElement absent/false, got {info.get('LSUIElement')!r}"
PY
    fi

    local ent_tmp="$WORK/ent-$(basename "$app_path" .app)-$$.plist"
    codesign -d --entitlements :- "$app_path" >"$ent_tmp" 2>/dev/null \
        || row_fail "$label: failed to extract signed entitlements from $app_path"

    python3 - "$ent_tmp" "$expected_sandbox" "$expect_no_network" "$label" <<'PY' || exit 1
import plistlib, sys
ent_path, expected_sandbox, expect_no_network, label = sys.argv[1:5]
with open(ent_path, "rb") as fh:
    ent = plistlib.load(fh)

actual_sb = ent.get("com.apple.security.app-sandbox")
if expected_sandbox == "true":
    assert actual_sb is True, f"{label}: expected signed app-sandbox True, got {actual_sb!r}"
else:
    assert actual_sb is not True, f"{label}: expected signed app-sandbox False/absent, got {actual_sb!r}"

if expect_no_network == "yes":
    assert ent.get("com.apple.security.network.client") is not True, f"{label}: unexpected network.client entitlement"
    assert ent.get("com.apple.security.network.server") is not True, f"{label}: unexpected network.server entitlement"
PY
    rm -f "$ent_tmp"

    if find "$app_path" -name '*Tests.bundle' | grep -q .; then
        row_fail "$label: leaked *Tests.bundle inside $app_path"
    fi
}

audit_standalone_app() {
    local project_dir="$1"
    local app_path="$2"
    local expected_sandbox="$3" # true | false
    local label="$4"

    local audit_json
    audit_json="$(run_standalone "$project_dir" swift Scripts/lib/privacy_tool.swift audit \
        --root "$project_dir" \
        --app "$app_path" \
        --format json)"

    python3 - "$audit_json" "$expected_sandbox" "$label" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
expected_sb = sys.argv[2] == "true"
label = sys.argv[3]
assert data["exitCode"] == 0, f"{label}: privacy audit exited nonzero: {data}"
if expected_sb:
    assert data["status"] == "ok", f"{label}: expected privacy audit status='ok', got: {data}"
else:
    assert data["status"] in ("ok", "warn"), f"{label}: unexpected privacy audit status for unsandboxed app: {data}"
    codes = {d["code"] for d in data.get("diagnostics", [])}
    assert "sandbox-disabled" in codes, f"{label}: expected sandbox-disabled warning diagnostic, got: {codes}"
assert data["sandboxEnabled"] is expected_sb, f"{label}: sandboxEnabled={data['sandboxEnabled']} expected {expected_sb}"
ab = data.get("appBundle")
assert ab is not None, f"{label}: missing appBundle audit section"
assert ab["entitlementsMatch"] is True, f"{label}: signed entitlements mismatch: {ab}"
assert ab["usageDescriptionsMatch"] is True, f"{label}: usage descriptions mismatch: {ab}"
PY
}

verify_clean_consumer() {
    local project="$1" module="$2" intents="$3" output="$4"
    shift 4
    local payload="$output/$module"
    mkdir "$payload"
    mkdir -p "$payload/Resources" "$payload/dist/local"
    cp "$project"/Resources/{Info,Entitlements}.plist "$payload/Resources/"
    if [[ -f "$project/Resources/PrivacyInfo.xcprivacy" ]]; then
        cp "$project/Resources/PrivacyInfo.xcprivacy" "$payload/Resources/"
    fi
    cp "$project"/dist/local/{*.zip,*.dmg,*.sha256,build-metadata.json} "$payload/dist/local/"
    bash "$ROOT/Scripts/tests/test-archive-consumer.sh" "$payload" "$intents" "$@"
}

# =============================================================================================
# M1: Minimal, direct sandboxed, no repo, stripped
# =============================================================================================
run_M1() {
    local cfg="$WORK/m1-config.json"
    local dry_dest="$WORK/m1-dry-should-not-exist"
    local gen_dest="$WORK/m1-generated/CleanSlate"
    local iso_dir="$WORK/m1-isolated/CleanSlate"
    mkdir -p "$WORK/m1-generated" "$WORK/m1-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Clean Slate",
  "moduleName": "CleanSlate",
  "bundleID": "dev.example.CleanSlate",
  "description": "A minimal offline macOS utility.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Clean Slate Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$dry_dest" --dry-run --json >/dev/null
    [[ ! -e "$dry_dest" ]] || row_fail "M1: --dry-run created destination $dry_dest"

    "$FACTORY" init --config "$cfg" --destination "$gen_dest" --json >/dev/null
    mv "$gen_dest" "$iso_dir"

    assert_no_template_leaks "$iso_dir" stripped
    assert_app_identity "$iso_dir" "CleanSlate" "Clean Slate" "dev.example.CleanSlate" "public.app-category.utilities" "true"
    assert_no_template_only_ci "$iso_dir"
    assert_no_template_markers "$iso_dir" stripped
    assert_repo_metadata "$iso_dir" ""
    assert_attribution_preserved "$iso_dir"
    assert_markdown_links_survive "$iso_dir"

    local interactive="$WORK/m1-interactive"
    copy_template_fixture "$ROOT" "$interactive"
    printf '%s\n' 'Clean Slate' 'CleanSlate' 'dev.example.CleanSlate' 'A minimal offline macOS utility.' \
        'public.app-category.utilities' 'direct' 'true' 'Clean Slate Contributors' '' 'y' \
        | "$interactive/Scripts/setup.sh" --preset minimal --destination "$WORK/m1-from-setup" >/dev/null
    diff -r "$iso_dir" "$WORK/m1-from-setup" || row_fail "M1: interactive and config generation diverged"

    python3 - "$iso_dir" "$ROOT/Templates/Presets/minimal" <<'PY'
from pathlib import Path
import sys
app, preset = map(Path, sys.argv[1:])
sources = {str(path.relative_to(app)) for path in (app / "Sources").rglob("*") if path.is_file()}
expected = {str(path.relative_to(preset)).replace("__MODULE__", "CleanSlate")
            for path in (preset / "Sources").rglob("*") if path.is_file()}
assert sources == expected, sources ^ expected
print(f"Minimal preset: {len(sources)} source files, {sum((app / item).stat().st_size for item in sources)} bytes")
PY

    # Must contain no Greeting/sample/desktop bloat or network entitlement
    if grep -rnE '\b(Greeting|TextInspector|SampleGuide|LocalTextAnalyzer|FoundationModels|AppIntents)\b' \
        "$iso_dir/Sources" "$iso_dir/Tests" "$iso_dir/README.md" "$iso_dir/AGENTS.md" >/dev/null 2>&1; then
        row_fail "M1: minimal app contains stale sample/desktop/integration reference"
    fi
    if run_standalone "$iso_dir" swift Scripts/lib/plist_tool.swift has Resources/Entitlements.plist com.apple.security.network.client; then
        row_fail "M1: minimal app unexpectedly enabled com.apple.security.network.client"
    fi

    # Standalone build + tests + verify.sh --quick (inside isolated dir, no template root)
    local m1_scratch="$WORK/m1-scratch"
    assert_working_build_and_tests "$iso_dir" "$m1_scratch"
    run_standalone "$iso_dir" bash Scripts/verify.sh --quick >/dev/null

    # Standalone dev-app.sh
    local dev_out="$WORK/m1-dev-out"
    local dev_json
    dev_json="$(run_standalone "$iso_dir" bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/m1-dev-scratch" --output-dir "$dev_out" --json)"
    local dev_app
    dev_app="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["appPath"])' "$dev_json")"
    verify_signed_app_contract "$dev_app" "CleanSlate" "true" "yes" "absent" "M1 dev-app"
    audit_standalone_app "$iso_dir" "$dev_app" "true" "M1 dev-app"

    # Standalone release.sh --mode local
    run_standalone "$iso_dir" bash Scripts/release.sh --mode local --skip-tests >/dev/null
    local rel_app
    rel_app="$(python3 -c 'import json,os,sys; m=json.load(open(sys.argv[1])); assert m["publishable"] is False; print(os.path.join(os.path.dirname(sys.argv[1]), m["appName"] + ".app"))' "$iso_dir/dist/local/build-metadata.json")"
    verify_signed_app_contract "$rel_app" "CleanSlate" "true" "yes" "absent" "M1 release-local"
    audit_standalone_app "$iso_dir" "$rel_app" "true" "M1 release-local"
    verify_clean_consumer "$iso_dir" CleanSlate no "$WORK" --negative-probes

    row_pass "M1: Minimal direct sandboxed (stripped, standalone build/test/dev-app/release/audit)"
}

# =============================================================================================
# M2: Minimal, direct unsandboxed, retain reference scaffolding
# =============================================================================================
run_M2() {
    local cfg="$WORK/m2-config.json"
    local iso_dir="$WORK/m2-isolated/OpenTool"
    mkdir -p "$WORK/m2-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Open Tool",
  "moduleName": "OpenTool",
  "bundleID": "dev.example.OpenTool",
  "description": "Direct unsandboxed utility with retained scaffolding.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Open Tool Contributors",
  "distribution": "direct",
  "sandbox": false,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": true
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$iso_dir" --json >/dev/null

    assert_no_template_leaks "$iso_dir" retained
    assert_app_identity "$iso_dir" "OpenTool" "Open Tool" "dev.example.OpenTool" "public.app-category.utilities" "false"
    assert_no_template_only_ci "$iso_dir"
    assert_no_template_markers "$iso_dir" retained
    assert_attribution_preserved "$iso_dir"

    # Explicit sandbox=false preserved in Entitlements.plist
    local sb_val
    sb_val="$(run_standalone "$iso_dir" swift Scripts/lib/plist_tool.swift get Resources/Entitlements.plist com.apple.security.app-sandbox)"
    [[ "$sb_val" == "false" ]] || row_fail "M2: expected Entitlements.plist app-sandbox=false, got '$sb_val'"

    # Accurate PRIVACY.md disclosure for unsandboxed posture
    grep -Fq "com.apple.security.app-sandbox = false" "$iso_dir/PRIVACY.md" \
        || row_fail "M2: PRIVACY.md missing explicit unsandboxed disclosure"
    grep -qi "disabled" "$iso_dir/PRIVACY.md" \
        || row_fail "M2: PRIVACY.md must state App Sandbox is disabled"

    assert_working_build_and_tests "$iso_dir" "$WORK/m2-scratch"

    local dev_json dev_app
    dev_json="$(run_standalone "$iso_dir" bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/m2-dev-scratch" --output-dir "$WORK/m2-dev-out" --json)"
    dev_app="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["appPath"])' "$dev_json")"
    verify_signed_app_contract "$dev_app" "OpenTool" "false" "yes" "absent" "M2 dev-app"
    audit_standalone_app "$iso_dir" "$dev_app" "false" "M2 dev-app"

    run_standalone "$iso_dir" bash Scripts/release.sh --mode local --skip-tests >/dev/null
    local rel_app
    rel_app="$(python3 -c 'import json,os,sys; m=json.load(open(sys.argv[1])); print(os.path.join(os.path.dirname(sys.argv[1]), m["appName"] + ".app"))' "$iso_dir/dist/local/build-metadata.json")"
    verify_signed_app_contract "$rel_app" "OpenTool" "false" "yes" "absent" "M2 release-local"
    audit_standalone_app "$iso_dir" "$rel_app" "false" "M2 release-local"
    verify_clean_consumer "$iso_dir" OpenTool no "$WORK"

    # Retained-mode user-file preservation + refusal to rerun setup.sh on an already-renamed app
    local retained_fx="$WORK/m2-retained-user-files"
    copy_template_fixture "$ROOT" "$retained_fx"
    mkdir -p "$retained_fx/.cursor/rules" "$retained_fx/.opencode/skills/custom" "$retained_fx/.grok/skills/custom" "$retained_fx/.claude"
    printf 'custom cursor rule\n' > "$retained_fx/.cursor/rules/custom-user.mdc"
    printf 'custom opencode skill\n' > "$retained_fx/.opencode/skills/custom/SKILL.md"
    printf 'custom grok skill\n' > "$retained_fx/.grok/skills/custom/SKILL.md"
    printf 'custom claude note\n' > "$retained_fx/.claude/custom-note.md"

    local s1 s2 s3 s4
    s1="$(file_sha256 "$retained_fx/.cursor/rules/custom-user.mdc")"
    s2="$(file_sha256 "$retained_fx/.opencode/skills/custom/SKILL.md")"
    s3="$(file_sha256 "$retained_fx/.grok/skills/custom/SKILL.md")"
    s4="$(file_sha256 "$retained_fx/.claude/custom-note.md")"

    (
        cd "$retained_fx"
        bash Scripts/rename.sh --module "OpenTool" --bundle-id "dev.example.OpenTool" --display-name "Open Tool" >/dev/null
        bash Scripts/finalize.sh --app "OpenTool" --display-name "Open Tool" \
            --description "Direct unsandboxed utility." \
            --category "public.app-category.utilities" \
            --distribution direct --sandbox false >/dev/null
    )
    assert_file_unchanged "$retained_fx/.cursor/rules/custom-user.mdc" "$s1"
    assert_file_unchanged "$retained_fx/.opencode/skills/custom/SKILL.md" "$s2"
    assert_file_unchanged "$retained_fx/.grok/skills/custom/SKILL.md" "$s3"
    assert_file_unchanged "$retained_fx/.claude/custom-note.md" "$s4"
    [[ ! -e "$retained_fx/.github/workflows/rebrand-smoke.yml" ]] \
        || row_fail "M2 retained finalize.sh left .github/workflows/rebrand-smoke.yml behind"

    if (cd "$retained_fx" && bash Scripts/setup.sh </dev/null >/dev/null 2>&1); then
        row_fail "M2: setup.sh unexpectedly succeeded on already-renamed retained project"
    fi

    row_pass "M2: Minimal direct unsandboxed + retained scaffolding + custom user files preserved"
}

# =============================================================================================
# M3: Desktop, Store preparation, previously false sandbox
# =============================================================================================
run_M3() {
    local cfg="$WORK/m3-config.json"
    local iso_dir="$WORK/m3-isolated/StoreNotes"
    mkdir -p "$WORK/m3-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Store Notes",
  "moduleName": "StoreNotes",
  "bundleID": "dev.example.StoreNotes",
  "description": "Offline writing workspace prepared for the Mac App Store.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Store Notes Contributors",
  "distribution": "appstore",
  "sandbox": true,
  "preset": "desktop",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$iso_dir" --json >/dev/null

    assert_no_template_leaks "$iso_dir" stripped
    assert_app_identity "$iso_dir" "StoreNotes" "Store Notes" "dev.example.StoreNotes" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$iso_dir"
    assert_no_template_markers "$iso_dir" stripped
    assert_markdown_links_survive "$iso_dir"

    # Direct release workflow MUST be omitted for App Store preparation
    [[ ! -e "$iso_dir/.github/workflows/release.yml" ]] \
        || row_fail "M3: .github/workflows/release.yml must be omitted for distribution=appstore"

    # Honest Xcode Archive instructions in docs/RELEASING.md
    grep -Fq "Archive" "$iso_dir/docs/RELEASING.md" \
        || row_fail "M3: docs/RELEASING.md missing Xcode Archive instructions"
    grep -Fq "App Store Connect" "$iso_dir/docs/RELEASING.md" \
        || row_fail "M3: docs/RELEASING.md missing App Store Connect guidance"

    # release.sh --mode release MUST be rejected cleanly
    set +e
    local rej_out
    rej_out="$(run_standalone "$iso_dir" bash Scripts/release.sh --mode release 2>&1)"
    local rej_rc=$?
    set -e
    [[ "$rej_rc" -ne 0 ]] || row_fail "M3: release.sh --mode release unexpectedly succeeded"
    grep -qi "Xcode" <<< "$rej_out" || row_fail "M3: rejection error missing Xcode guidance: $rej_out"

    assert_working_build_and_tests "$iso_dir" "$WORK/m3-scratch"

    local dev_json dev_app
    dev_json="$(run_standalone "$iso_dir" bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/m3-dev-scratch" --output-dir "$WORK/m3-dev-out" --json)"
    dev_app="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["profile"]=="appstore"; print(d["appPath"])' "$dev_json")"
    verify_signed_app_contract "$dev_app" "StoreNotes" "true" "yes" "absent" "M3 dev-app"
    audit_standalone_app "$iso_dir" "$dev_app" "true" "M3 dev-app"

    run_standalone "$iso_dir" bash Scripts/release.sh --mode local --skip-tests >/dev/null
    local rel_app
    rel_app="$(python3 -c 'import json,os,sys; m=json.load(open(sys.argv[1])); assert m["publishable"] is False and m["distribution"]=="appstore"; print(os.path.join(os.path.dirname(sys.argv[1]), m["appName"] + ".app"))' "$iso_dir/dist/local/build-metadata.json")"
    verify_signed_app_contract "$rel_app" "StoreNotes" "true" "yes" "absent" "M3 release-local"
    audit_standalone_app "$iso_dir" "$rel_app" "true" "M3 release-local"
    verify_clean_consumer "$iso_dir" StoreNotes no "$WORK"

    if run_standalone "$iso_dir" bash Scripts/release.sh --mode local --distribution direct --skip-tests >"$WORK/override.log" 2>&1; then
        row_fail "M3: contradictory direct distribution was accepted"
    fi
    grep -qi 'conflict' "$WORK/override.log" || row_fail "M3: contradictory profile lacked a diagnostic"
    swift "$iso_dir/Scripts/lib/plist_tool.swift" set-bool "$iso_dir/Resources/Entitlements.plist" com.apple.security.app-sandbox false --no-comments
    if run_standalone "$iso_dir" bash Scripts/dev-app.sh --no-open >"$WORK/drift.log" 2>&1; then
        row_fail "M3: sandbox drift was accepted"
    fi
    grep -qi 'sandbox' "$WORK/drift.log" || row_fail "M3: missing diagnostic for sandbox drift"

    # Part B: finalize.sh --distribution appstore --sandbox true on a fixture with pre-existing sandbox=false
    local false_fx="$WORK/m3-previously-false-sandbox"
    copy_template_fixture "$ROOT" "$false_fx"
    swift "$false_fx/Scripts/lib/plist_tool.swift" set-bool "$false_fx/Resources/Entitlements.plist" com.apple.security.app-sandbox false --no-comments >/dev/null
    local before_sb
    before_sb="$(swift "$false_fx/Scripts/lib/plist_tool.swift" get "$false_fx/Resources/Entitlements.plist" com.apple.security.app-sandbox)"
    [[ "$before_sb" == "false" ]] || row_fail "M3 Part B: failed to seed sandbox=false"

    (
        cd "$false_fx"
        bash Scripts/rename.sh --module "StoreUpgrade" --bundle-id "dev.example.StoreUpgrade" --display-name "Store Upgrade" >/dev/null
        bash Scripts/finalize.sh --app "StoreUpgrade" --display-name "Store Upgrade" \
            --description "Upgraded from sandbox false to true." \
            --category "public.app-category.productivity" \
            --distribution appstore --sandbox true >/dev/null
    )
    local after_sb
    after_sb="$(swift "$false_fx/Scripts/lib/plist_tool.swift" get "$false_fx/Resources/Entitlements.plist" com.apple.security.app-sandbox)"
    [[ "$after_sb" == "true" ]] || row_fail "M3 Part B: finalize.sh failed to overwrite sandbox=false -> true (got '$after_sb')"

    local up_json up_app
    up_json="$(run_standalone "$false_fx" bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/m3-up-scratch" --output-dir "$WORK/m3-up-out" --json)"
    up_app="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["profile"]=="appstore"; print(d["appPath"])' "$up_json")"
    verify_signed_app_contract "$up_app" "StoreUpgrade" "true" "yes" "absent" "M3 Part B upgraded"

    row_pass "M3: Desktop App Store prep (release.yml omitted, honest archive docs, false->true sandbox flip verified)"
}

# =============================================================================================
# M4: Desktop, direct sandboxed, rich metadata, with repo + relocated ZIP resource resolution
# =============================================================================================
run_M4() {
    local cfg="$WORK/m4-config.json"
    local iso_dir="$WORK/m4-isolated/FieldNotes"
    mkdir -p "$WORK/m4-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Field Notes",
  "moduleName": "FieldNotes",
  "bundleID": "dev.example.FieldNotes",
  "description": "Organize notes & ideas.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Moss & Pine",
  "distribution": "direct",
  "sandbox": true,
  "preset": "desktop",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false,
  "repository": "mosspine/field-notes"
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$iso_dir" --json >/dev/null

    assert_no_template_leaks "$iso_dir" stripped
    assert_app_identity "$iso_dir" "FieldNotes" "Field Notes" "dev.example.FieldNotes" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$iso_dir"
    assert_no_template_markers "$iso_dir" stripped
    assert_repo_metadata "$iso_dir" "mosspine/field-notes"
    assert_attribution_preserved "$iso_dir"
    assert_markdown_links_survive "$iso_dir"

    # Literal metadata round-trip checks
    python3 - "$iso_dir" <<'PY' || exit 1
import os, plistlib, sys
root = sys.argv[1]

def read(rel):
    return open(os.path.join(root, rel), encoding="utf-8").read()

for rel in ("README.md", "AGENTS.md"):
    txt = read(rel)
    assert "Field Notes" in txt, f"{rel} missing literal 'Field Notes'"
    assert "Organize notes & ideas." in txt, f"{rel} missing literal 'Organize notes & ideas.'"

for rel in ("NOTICE", "LICENSE"):
    txt = read(rel)
    assert "Moss & Pine" in txt, f"{rel} missing literal 'Moss & Pine'"

with open(os.path.join(root, "Resources/Info.plist"), "rb") as fh:
    info = plistlib.load(fh)
assert info["CFBundleDisplayName"] == "Field Notes", info
assert info["CFBundleName"] == "Field Notes", info
assert info["CFBundleExecutable"] == "FieldNotes", info
assert info["CFBundleIdentifier"] == "dev.example.FieldNotes", info
assert "Moss & Pine" in info["NSHumanReadableCopyright"], info
PY

    assert_working_build_and_tests "$iso_dir" "$WORK/m4-scratch"

    run_standalone "$iso_dir" bash Scripts/release.sh --mode local --skip-tests >/dev/null
    local meta="$iso_dir/dist/local/build-metadata.json"
    local zip_name zip_sha app_name
    zip_name="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["artifacts"]["zip"])' "$meta")"
    zip_sha="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["artifacts"]["zipSha256"])' "$meta")"
    app_name="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["appName"])' "$meta")"

    # Verify ZIP checksum before moving away source tree
    (cd "$iso_dir/dist/local" && shasum -a 256 -c "$zip_sha" >/dev/null)

    local extract_dir="$WORK/m4-relocated-extract"
    mkdir -p "$extract_dir"
    ditto -x -k "$iso_dir/dist/local/$zip_name" "$extract_dir"

    verify_clean_consumer "$iso_dir" FieldNotes no "$WORK"

    # Hide source & build directories completely before verifying relocated .app
    mv "$iso_dir" "$WORK/m4-hidden-source"
    mv "$WORK/m4-scratch" "$WORK/m4-hidden-scratch"

    local relocated_app="$extract_dir/$app_name.app"
    verify_signed_app_contract "$relocated_app" "FieldNotes" "true" "yes" "absent" "M4 relocated ZIP"

    # Verify desktop runtime resources (SampleGuide.txt + localization bundle) inside extracted .app
    local core_bundle="$relocated_app/Contents/Resources/FieldNotes_FieldNotesCore.bundle"
    local app_bundle="$relocated_app/Contents/Resources/FieldNotes_FieldNotes.bundle"
    [[ -d "$core_bundle" ]] || row_fail "M4: missing Core resource bundle at $core_bundle"
    [[ -f "$core_bundle/SampleGuide.txt" ]] || row_fail "M4: SampleGuide.txt missing inside $core_bundle"
    [[ -s "$core_bundle/SampleGuide.txt" ]] || row_fail "M4: SampleGuide.txt is empty"

    [[ -d "$app_bundle" ]] || row_fail "M4: missing App resource bundle at $app_bundle"
    if ! find "$app_bundle" \( -name 'Localizable.xcstrings' -o -name 'Localizable.strings' -o -name '*.lproj' \) | grep -q .; then
        row_fail "M4: localization resources (Localizable.xcstrings / .strings) missing inside $app_bundle"
    fi

    # Verify zero test bundles or test fixtures leaked
    if find "$relocated_app" \( -name '*Tests.bundle' -o -name '*FakeTextAnalyzer*' \) | grep -q .; then
        row_fail "M4: test bundle or fixture leaked into relocated .app"
    fi

    row_pass "M4: Desktop rich metadata + repo + relocated ZIP resources verified with source/build hidden"
}

# =============================================================================================
# M5: Menu bar, direct sandboxed
# =============================================================================================
run_M5() {
    local cfg="$WORK/m5-config.json"
    local iso_dir="$WORK/m5-isolated/ClipNote"
    mkdir -p "$WORK/m5-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Clip Note",
  "moduleName": "ClipNote",
  "bundleID": "dev.example.ClipNote",
  "description": "Quick offline menu bar scratchpad.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Clip Note Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "menuBar",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$iso_dir" --json >/dev/null

    assert_no_template_leaks "$iso_dir" stripped
    assert_app_identity "$iso_dir" "ClipNote" "Clip Note" "dev.example.ClipNote" "public.app-category.utilities" "true"
    assert_no_template_only_ci "$iso_dir"
    assert_no_template_markers "$iso_dir" stripped
    assert_markdown_links_survive "$iso_dir"

    # LSUIElement == true in source Info.plist
    local lsui
    lsui="$(run_standalone "$iso_dir" swift Scripts/lib/plist_tool.swift get Resources/Info.plist LSUIElement)"
    [[ "$lsui" == "true" ]] || row_fail "M5: expected source Info.plist LSUIElement=true, got '$lsui'"

    # Launch/quit checklist in docs/PRESETS.md
    [[ -f "$iso_dir/docs/PRESETS.md" ]] || row_fail "M5: missing docs/PRESETS.md"
    grep -Fq "Launch" "$iso_dir/docs/PRESETS.md" || row_fail "M5: docs/PRESETS.md missing Launch checklist"
    grep -Fq "Quit" "$iso_dir/docs/PRESETS.md" || row_fail "M5: docs/PRESETS.md missing Quit checklist"

    # No stray desktop assets or Greeting sample
    if find "$iso_dir/Sources" "$iso_dir/Tests" \( -name 'SampleGuide.txt' -o -name '*TextInspector*' -o -name '*Greeting*' \) | grep -q .; then
        row_fail "M5: stray desktop or Greeting asset found in menuBar project"
    fi

    # Build + tests (specifically verifying AppLifecyclePolicy tests run and pass)
    assert_working_build_and_tests "$iso_dir" "$WORK/m5-scratch"
    local lifecycle_out
    lifecycle_out="$(run_standalone "$iso_dir" swift test --scratch-path "$WORK/m5-scratch" --filter AppLifecyclePolicyTests 2>&1)"
    grep -qi "passed" <<< "$lifecycle_out" || row_fail "M5: AppLifecyclePolicyTests did not report passed"

    local dev_json dev_app
    dev_json="$(run_standalone "$iso_dir" bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/m5-dev-scratch" --output-dir "$WORK/m5-dev-out" --json)"
    dev_app="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["appPath"])' "$dev_json")"
    verify_signed_app_contract "$dev_app" "ClipNote" "true" "yes" "true" "M5 dev-app"
    audit_standalone_app "$iso_dir" "$dev_app" "true" "M5 dev-app"

    run_standalone "$iso_dir" bash Scripts/release.sh --mode local --skip-tests >/dev/null
    local rel_app
    rel_app="$(python3 -c 'import json,os,sys; m=json.load(open(sys.argv[1])); print(os.path.join(os.path.dirname(sys.argv[1]), m["appName"] + ".app"))' "$iso_dir/dist/local/build-metadata.json")"
    verify_signed_app_contract "$rel_app" "ClipNote" "true" "yes" "true" "M5 release-local"
    audit_standalone_app "$iso_dir" "$rel_app" "true" "M5 release-local"
    verify_clean_consumer "$iso_dir" ClipNote no "$WORK"

    row_pass "M5: Menu bar direct sandboxed (LSUIElement=true, AppLifecyclePolicy tests, checklist, signed sandbox=true)"
}

# =============================================================================================
# M6: Negative safety & atomicity cases
# =============================================================================================
run_M6() {
    # 6a. Invalid bundle ID (underscore)
    local bad_bid="$WORK/m6-bad-bid.json"
    local bad_bid_dest="$WORK/m6-bad-bid-out"
    cat > "$bad_bid" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Bad ID",
  "moduleName": "Bad_ID",
  "bundleID": "dev.example.Bad_ID",
  "description": "Invalid bundle id with underscore.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Test",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON
    if "$FACTORY" init --config "$bad_bid" --destination "$bad_bid_dest" --json >/dev/null 2>&1; then
        row_fail "M6a: invalid bundle ID with underscore was accepted"
    fi
    [[ ! -e "$bad_bid_dest" ]] || row_fail "M6a: destination created on invalid bundle ID"

    # 6b. Conflicting profile (appstore + sandbox: false)
    local conflict_cfg="$WORK/m6-conflict.json"
    local conflict_dest="$WORK/m6-conflict-out"
    cat > "$conflict_cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Conflict App",
  "moduleName": "ConflictApp",
  "bundleID": "dev.example.ConflictApp",
  "description": "Conflicting appstore + sandbox false.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Test",
  "distribution": "appstore",
  "sandbox": false,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON
    if "$FACTORY" init --config "$conflict_cfg" --destination "$conflict_dest" --json >/dev/null 2>&1; then
        row_fail "M6b: conflicting profile (appstore + sandbox:false) was accepted"
    fi
    [[ ! -e "$conflict_dest" ]] || row_fail "M6b: destination created on conflicting profile"

    # 6c. Malformed plist in disposable fixture leaves user files byte-for-byte unchanged
    local mal_fx="$WORK/m6-malformed-plist"
    copy_template_fixture "$ROOT" "$mal_fx"
    printf 'precious user data\n' > "$mal_fx/USER_NOTE.txt"
    printf '<plist><broken' > "$mal_fx/Resources/Entitlements.plist"
    local mal_before
    mal_before="$(tree_sha_manifest "$mal_fx")"
    if (cd "$mal_fx" && bash Scripts/finalize.sh --app "AppTemplate" --category "public.app-category.utilities" --distribution direct --sandbox true >/dev/null 2>&1); then
        row_fail "M6c: finalize.sh succeeded on malformed Entitlements.plist"
    fi
    local mal_after
    mal_after="$(tree_sha_manifest "$mal_fx")"
    [[ "$mal_before" == "$mal_after" ]] || row_fail "M6c: malformed plist failure mutated fixture files"

    # Valid minimal config for collision, symlink, and halfway failure tests
    local valid_cfg="$WORK/m6-valid.json"
    cat > "$valid_cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Safe App",
  "moduleName": "SafeApp",
  "bundleID": "dev.example.SafeApp",
  "description": "Safety probe app.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Safe App Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    # 6d. Destination collision preserves existing sentinel file byte-for-byte
    local col_dest="$WORK/m6-collision"
    mkdir -p "$col_dest"
    printf 'DO NOT OVERWRITE\n' > "$col_dest/sentinel.txt"
    local col_before
    col_before="$(tree_sha_manifest "$col_dest")"
    if "$FACTORY" init --config "$valid_cfg" --destination "$col_dest" --json >/dev/null 2>&1; then
        row_fail "M6d: destination collision was accepted"
    fi
    local col_after
    col_after="$(tree_sha_manifest "$col_dest")"
    [[ "$col_before" == "$col_after" ]] || row_fail "M6d: destination collision mutated existing directory"

    # 6e. Symlink in destination path rejected without touching target
    local real_target="$WORK/m6-symlink-target"
    mkdir -p "$real_target"
    printf 'SYMLINK TARGET SAFE\n' > "$real_target/keep.txt"
    local sym_parent="$WORK/m6-symlink-parent"
    ln -s "$real_target" "$sym_parent"
    local sym_before
    sym_before="$(tree_sha_manifest "$real_target")"
    if "$FACTORY" init --config "$valid_cfg" --destination "$sym_parent/NewApp" --json >/dev/null 2>&1; then
        row_fail "M6e: symlink in destination path was accepted"
    fi
    local sym_after
    sym_after="$(tree_sha_manifest "$real_target")"
    [[ "$sym_before" == "$sym_after" ]] || row_fail "M6e: symlink target was modified"

    # 6f. Halfway failure (APPLEFACTORY_FAIL_AFTER_STAGE=1) cleans staging and leaves destination absent
    local fail_parent="$WORK/m6-halfway"
    mkdir -p "$fail_parent"
    local fail_dest="$fail_parent/SafeApp"
    if APPLEFACTORY_FAIL_AFTER_STAGE=1 "$FACTORY" init --config "$valid_cfg" --destination "$fail_dest" --json >/dev/null 2>&1; then
        row_fail "M6f: APPLEFACTORY_FAIL_AFTER_STAGE=1 unexpectedly succeeded"
    fi
    [[ ! -e "$fail_dest" ]] || row_fail "M6f: destination exists after halfway failure"
    if find "$fail_parent" -maxdepth 1 -name '*.staging.*' | grep -q .; then
        row_fail "M6f: staging directory leaked after halfway failure"
    fi

    # 6g. Interactive setup.sh cancellation leaves fixture byte-for-byte unchanged
    local cancel_fx="$WORK/m6-setup-cancel"
    copy_template_fixture "$ROOT" "$cancel_fx"
    printf 'UNTOUCHED USER FILE\n' > "$cancel_fx/custom.txt"
    local cancel_before
    cancel_before="$(tree_sha_manifest "$cancel_fx")"

    (
        cd "$cancel_fx"
        printf 'Cancel App\nCancelApp\ndev.example.CancelApp\nCancel description.\npublic.app-category.utilities\ndirect\ntrue\nCancel Holder\n\nn\n' \
            | bash Scripts/setup.sh >/dev/null 2>&1
    ) || true

    local cancel_after
    cancel_after="$(tree_sha_manifest "$cancel_fx")"
    [[ "$cancel_before" == "$cancel_after" ]] || row_fail "M6g: setup.sh cancellation modified files"

    # A real in-place apply must reject user edits before staging any replacements.
    printf 'Manual edit\n' >> "$cancel_fx/README.md"
    printf 'Private note\n' > "$cancel_fx/Sources/AppTemplate/KeepMe.txt"
    local edited_before
    edited_before="$(tree_sha_manifest "$cancel_fx")"
    if "$FACTORY" apply-in-place --root "$cancel_fx" --config "$valid_cfg" --json >"$WORK/m6-edits.json"; then
        row_fail "M6h: edited template accepted for destructive in-place setup"
    fi
    [[ "$edited_before" == "$(tree_sha_manifest "$cancel_fx")" ]] || row_fail "M6h: edited template mutated"

    row_pass "M6: Negative safety and atomicity probes preserved local files"
}

# =============================================================================================
# M7: Permissions & privacy (quotes, least privilege, idempotence, conflicts, audit, PRIVACY.md)
# =============================================================================================
run_M7() {
    local cfg="$WORK/m7-config.json"
    local iso_dir="$WORK/m7-isolated/PermCheck"
    mkdir -p "$WORK/m7-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Perm Check",
  "moduleName": "PermCheck",
  "bundleID": "dev.example.PermCheck",
  "description": "Permission and privacy verification app.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Perm Check Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$iso_dir" --json >/dev/null
    assert_no_template_leaks "$iso_dir" stripped

    # 7a. Camera reason with literal quotes
    local cam_reason='Perm Check uses the camera to scan "receipts" & notes.'
    run_standalone "$iso_dir" bash Scripts/add-permission.sh camera "$cam_reason" --json >/dev/null
    local stored_reason
    stored_reason="$(run_standalone "$iso_dir" swift Scripts/lib/plist_tool.swift get Resources/Info.plist NSCameraUsageDescription)"
    [[ "$stored_reason" == "$cam_reason" ]] || row_fail "M7a: camera reason mismatch: got '$stored_reason'"
    local cam_ent
    cam_ent="$(run_standalone "$iso_dir" swift Scripts/lib/plist_tool.swift get Resources/Entitlements.plist com.apple.security.device.camera)"
    [[ "$cam_ent" == "true" ]] || row_fail "M7a: camera entitlement not set to true"

    # 7b. Least-privilege files-read-only (must NOT touch Info.plist or add read-write)
    local info_sha_before
    info_sha_before="$(file_sha256 "$iso_dir/Resources/Info.plist")"
    run_standalone "$iso_dir" bash Scripts/add-permission.sh files-read-only --json >/dev/null
    local info_sha_after
    info_sha_after="$(file_sha256 "$iso_dir/Resources/Info.plist")"
    [[ "$info_sha_before" == "$info_sha_after" ]] || row_fail "M7b: files-read-only unexpectedly modified Info.plist"

    local fro_ent
    fro_ent="$(run_standalone "$iso_dir" swift Scripts/lib/plist_tool.swift get Resources/Entitlements.plist com.apple.security.files.user-selected.read-only)"
    [[ "$fro_ent" == "true" ]] || row_fail "M7b: files-read-only entitlement missing"
    if run_standalone "$iso_dir" swift Scripts/lib/plist_tool.swift has Resources/Entitlements.plist com.apple.security.files.user-selected.read-write; then
        row_fail "M7b: files-read-write unexpectedly present"
    fi

    # 7c. Idempotent repeat commands
    run_standalone "$iso_dir" bash Scripts/add-permission.sh files-read-only --json >/dev/null
    run_standalone "$iso_dir" bash Scripts/add-permission.sh camera "$cam_reason" --json >/dev/null
    [[ "$(grep -c 'com.apple.security.device.camera' "$iso_dir/Resources/Entitlements.plist")" == "1" ]] \
        || row_fail "M7c: duplicate camera entitlement key after idempotent rerun"
    [[ "$(grep -c 'com.apple.security.files.user-selected.read-only' "$iso_dir/Resources/Entitlements.plist")" == "1" ]] \
        || row_fail "M7c: duplicate files-read-only entitlement key after idempotent rerun"

    # 7d. Conflict rejection (files-read-write without --replace-conflict) leaves plists untouched
    local pre_info pre_ent
    pre_info="$(file_sha256 "$iso_dir/Resources/Info.plist")"
    pre_ent="$(file_sha256 "$iso_dir/Resources/Entitlements.plist")"
    if run_standalone "$iso_dir" bash Scripts/add-permission.sh files-read-write --json >/dev/null 2>&1; then
        row_fail "M7d: conflicting files-read-write was accepted without --replace-conflict"
    fi
    assert_file_unchanged "$iso_dir/Resources/Info.plist" "$pre_info"
    assert_file_unchanged "$iso_dir/Resources/Entitlements.plist" "$pre_ent"

    # 7e. Build dev bundle + privacy_tool audit --app verifies signed entitlements match Entitlements.plist
    local dev_json dev_app
    dev_json="$(run_standalone "$iso_dir" bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/m7-dev-scratch" --output-dir "$WORK/m7-dev-out" --json)"
    dev_app="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["appPath"])' "$dev_json")"

    local audit_json
    audit_json="$(run_standalone "$iso_dir" swift Scripts/lib/privacy_tool.swift audit --root "$iso_dir" --app "$dev_app" --format json)"
    python3 - "$audit_json" "$cam_reason" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
cam_reason = sys.argv[2]
assert data["status"] == "ok", data
assert data["entitlements"].get("com.apple.security.device.camera") is True, data["entitlements"]
assert data["entitlements"].get("com.apple.security.files.user-selected.read-only") is True, data["entitlements"]
assert data["usageDescriptions"].get("NSCameraUsageDescription") == cam_reason, data["usageDescriptions"]
ab = data["appBundle"]
assert ab["entitlementsMatch"] is True, ab
assert ab["usageDescriptionsMatch"] is True, ab
assert ab["signedEntitlements"].get("com.apple.security.device.camera") is True, ab
assert ab["signedEntitlements"].get("com.apple.security.files.user-selected.read-only") is True, ab
PY

    # 7f. Exercise the generated disclosure independently of the audit implementation.
    python3 - "$iso_dir/PRIVACY.md" "$cam_reason" <<'PY'
import html, sys
from pathlib import Path
doc = html.unescape(Path(sys.argv[1]).read_text())
assert doc.count("`camera`") == 1 and sys.argv[2] in doc
assert doc.count("`files-read-only`") == 1 and "`files-read-write`" not in doc
assert "None configured" not in doc and "No catalog permissions" not in doc
PY
    grep -qi "deny" "$iso_dir/PRIVACY.md" || row_fail "M7f: PRIVACY.md missing denial guidance"
    grep -qi "revoke" "$iso_dir/PRIVACY.md" || row_fail "M7f: PRIVACY.md missing revocation guidance"
    grep -Fq "Privacy & Security" "$iso_dir/PRIVACY.md" || row_fail "M7f: PRIVACY.md missing System Settings > Privacy & Security path"

    row_pass "M7: Camera quotes, least-privilege files-read-only, idempotence, conflict rejection, signed audit, PRIVACY.md"
}

# =============================================================================================
# M8: Packaging & release failure checks (B1 portable bundle probe + C2 fake-tool failure matrix)
# =============================================================================================
run_M8() {
    bash "$ROOT/Scripts/tests/test-b1-portable-bundle.sh"
    bash "$ROOT/Scripts/tests/test-c2-release-checks.sh"
    row_pass "M8: B1 portable bundle / missing-asset probe + C2 fake-tool release failure matrix passed"
}

# =============================================================================================
# M9: Desktop integrations matrix ([], [appIntents], [onDeviceSummarization], both)
# =============================================================================================
run_M9() {
    local export_root="${APPLEFACTORY_MATRIX_EXPORT:-$WORK/m9-artifacts}"
    mkdir "$export_root"
    mkdir "$WORK/m9-isolated"

    test_integration_combo() {
        local mod="$1" integrations="$2" intents="$3" summary="$4"
        local cfg="$WORK/m9-$mod.json" dir="$WORK/m9-isolated/$mod"
        python3 - "$ROOT/Scripts/tests/fixtures/configs/minimal-direct-sandboxed.json" "$mod" "$integrations" >"$cfg" <<'PY'
import json, sys
from pathlib import Path
fixture, module, integrations = sys.argv[1:]
config = json.loads(Path(fixture).read_text())
config.update(displayName=module, moduleName=module, bundleID="dev.example."+module,
              preset="desktop", integrations=json.loads(integrations))
print(json.dumps(config))
PY
        "$FACTORY" init --config "$cfg" --destination "$dir" --json >/dev/null
        if [[ "$mod" == FullDesk ]]; then
            local in_place="$WORK/m9-in-place"
            copy_template_fixture "$ROOT" "$in_place"
            "$FACTORY" apply-in-place --root "$in_place" --config "$cfg" --json >/dev/null
            diff -r "$dir" "$in_place" || row_fail "M9: combined integrations differ across generation paths"
            dir="$in_place"
        fi
        assert_no_template_leaks "$dir" stripped
        assert_markdown_links_survive "$dir"
        python3 - "$dir" "$intents" "$summary" <<'PY'
import sys
from pathlib import Path
project = Path(sys.argv[1])
intents, summary = [value == "yes" for value in sys.argv[2:]]
assert (project / "docs/SHORTCUTS.md").is_file() == intents
assert (project / "Scripts/lib/verify-appintents-metadata.sh").is_file() == intents
assert (project / "docs/ON_DEVICE_AI.md").is_file() == summary
for folder in ["Sources", "Tests"]:
    code = "\n".join(path.read_text() for path in (project / folder).rglob("*.swift"))
    assert ("AppIntent" in code) == intents, (project, folder, "AppIntent")
    assert ("Summarization" in code) == summary, (project, folder, "Summarization")
PY
        assert_working_build_and_tests "$dir" "$WORK/m9-$mod-scratch"
        run_standalone "$dir" bash Scripts/release.sh --mode local --skip-tests >/dev/null
        verify_signed_app_contract "$dir/dist/local/$mod.app" "$mod" true yes absent "M9($mod)"
        verify_clean_consumer "$dir" "$mod" "$intents" "$export_root"
        row_pass "M9($mod): generated, tested and verified the original ZIP and DMG"
    }

    test_integration_combo PlainDesk '[]' no no
    test_integration_combo IntentDesk '["appIntents"]' yes no
    test_integration_combo SummaryDesk '["onDeviceSummarization"]' no yes
    test_integration_combo FullDesk '["appIntents","onDeviceSummarization"]' yes yes
    row_note "UNVERIFIED: live Shortcuts discovery and on-device inference"
}

# =============================================================================================
# M10: Platform metadata & host evidence
# =============================================================================================
run_M10() {
    local cfg="$WORK/m10-config.json"
    local iso_dir="$WORK/m10-isolated/PlatCheck"
    mkdir -p "$WORK/m10-isolated"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Plat Check",
  "moduleName": "PlatCheck",
  "bundleID": "dev.example.PlatCheck",
  "description": "Platform deployment metadata probe.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Plat Check Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

    "$FACTORY" init --config "$cfg" --destination "$iso_dir" --json >/dev/null
    grep -Fq ".macOS(.v14)" "$iso_dir/Package.swift" \
        || row_fail "M10: Package.swift missing .macOS(.v14) deployment target"

    run_standalone "$iso_dir" bash Scripts/release.sh --mode local --skip-tests >/dev/null
    local rel_app
    rel_app="$(python3 -c 'import json,os,sys; m=json.load(open(sys.argv[1])); print(os.path.join(os.path.dirname(sys.argv[1]), m["appName"] + ".app"))' "$iso_dir/dist/local/build-metadata.json")"
    local bin="$rel_app/Contents/MacOS/PlatCheck"

    # 1. Info.plist LSMinimumSystemVersion == 14.0
    local min_os
    min_os="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$rel_app/Contents/Info.plist")"
    [[ "$min_os" == "14.0" ]] || row_fail "M10: expected LSMinimumSystemVersion=14.0, got '$min_os'"

    # 2. Exact arm64 Mach-O binary
    local archs
    archs="$(lipo -archs "$bin")"
    [[ "$archs" == "arm64" ]] || row_fail "M10: expected exact arm64 Mach-O binary, got '$archs'"

    # 3. Mach-O LC_BUILD_VERSION minos == 14.0 via vtool -show-build (and fallback otool -l)
    local build_ver_out minos
    if command -v vtool >/dev/null 2>&1; then
        build_ver_out="$(vtool -show-build "$bin")"
        minos="$(printf '%s\n' "$build_ver_out" | awk '/minos/ {print $2; exit}')"
    else
        build_ver_out="$(otool -l "$bin")"
        minos="$(printf '%s\n' "$build_ver_out" | awk '/LC_BUILD_VERSION/,/ntools/ {if ($1=="minos") {print $2; exit}}')"
    fi
    [[ "$minos" == "14.0" ]] || row_fail "M10: expected Mach-O LC_BUILD_VERSION minos=14.0, got '$minos'"

    # 4. Record current Apple Silicon host evidence & explicitly mark macOS 14 physical host pending
    local host_os host_build host_arch host_swift host_xcode
    host_os="$(sw_vers -productVersion)"
    host_build="$(sw_vers -buildVersion)"
    host_arch="$(uname -m)"
    host_swift="$(swift --version 2>&1 | head -n 1)"
    host_xcode="$(xcodebuild -version 2>&1 | tr '\n' ' ' | sed 's/ *$//')"

    printf '  Host OS:       macOS %s (%s) on %s\n' "$host_os" "$host_build" "$host_arch"
    printf '  Swift:         %s\n' "$host_swift"
    printf '  Xcode:         %s\n' "$host_xcode"
    printf '  Mach-O arch:   %s (minos=%s, LSMinimumSystemVersion=%s)\n' "$archs" "$minos" "$min_os"
    row_note "UNVERIFIED: app launch on physical macOS 14 hardware. M10 checks deployment metadata only."

    row_pass "M10: Platform metadata verified (.macOS(.v14), LSMinimumSystemVersion=14.0, arm64, minos=14.0) + host evidence recorded"
}

# =============================================================================================
# Row dispatch
# =============================================================================================
if [[ -n "$ONLY_RAW" ]]; then
    IFS=',' read -r -a SELECTED_ROWS <<< "$ONLY_RAW"
elif [[ "$MODE" == "pr" ]]; then
    SELECTED_ROWS=(M1 M4 M6 M7 M10)
else
    SELECTED_ROWS=(M1 M2 M3 M4 M5 M6 M7 M8 M9 M10)
fi

row_description() {
    case "$1" in
        M1)  echo "Minimal, direct sandboxed, no repo, stripped" ;;
        M2)  echo "Minimal, direct unsandboxed, retain reference scaffolding" ;;
        M3)  echo "Desktop, Store preparation, previously false sandbox" ;;
        M4)  echo "Desktop, direct sandboxed, rich metadata + repo + relocated ZIP" ;;
        M5)  echo "Menu bar, direct sandboxed" ;;
        M6)  echo "Negative safety & atomicity cases" ;;
        M7)  echo "Permissions & privacy (quotes, least privilege, idempotence, conflicts, audit)" ;;
        M8)  echo "Packaging & release failure checks (B1 + C2)" ;;
        M9)  echo "Desktop integrations matrix ([], appIntents, onDeviceSummarization, both)" ;;
        M10) echo "Platform metadata & host evidence" ;;
        *)   echo "Unknown row" ;;
    esac
}

for row in "${SELECTED_ROWS[@]}"; do
    row="$(printf '%s' "$row" | tr -d '[:space:]')"
    [[ -n "$row" ]] || continue
    if ! declare -F "run_${row}" >/dev/null 2>&1; then
        echo "ERROR: Unknown matrix row '$row' (expected M1..M10)." >&2
        exit 2
    fi

    desc="$(row_description "$row")"
    log_row "$row" "$desc"

    set +e
    (
        set -euo pipefail
        "run_${row}"
    )
    rc=$?
    set -e

    if [[ "$rc" -eq 0 ]]; then
        PASS_ROWS+=("$row")
        printf '%s\tPASS\t%s\n' "$row" "$desc" >> "$RESULTS_FILE"
    else
        FAIL_ROWS+=("$row")
        printf '%s\tFAIL\t%s\n' "$row" "$desc" >> "$RESULTS_FILE"
        printf '\033[1;31m[ROW FAILED]\033[0m %s exited with status %d\n' "$row" "$rc" >&2
    fi
done

printf '\n=================================================================\n'
printf 'AppleFactory Cross-Project Acceptance Matrix Summary (mode=%s)\n' "$MODE"
printf '=================================================================\n'
while IFS=$'\t' read -r r st d; do
    printf '  %-4s  %-4s  %s\n' "$r" "$st" "$d"
done < "$RESULTS_FILE"
printf -- '-----------------------------------------------------------------\n'
printf '  Passed: %d   Failed: %d   Total: %d\n' "${#PASS_ROWS[@]}" "${#FAIL_ROWS[@]}" "$((${#PASS_ROWS[@]} + ${#FAIL_ROWS[@]}))"
printf '=================================================================\n'

if [[ ${#FAIL_ROWS[@]} -gt 0 ]]; then
    exit 1
fi
