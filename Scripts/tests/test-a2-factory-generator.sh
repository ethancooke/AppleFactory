#!/usr/bin/env bash
#
# End-to-end regression suite for Wave 2 / Task A2:
#   - Scripts/factory doctor, init (--dry-run + real), verify, audit-privacy, package, validate-config
#   - Stable --json output envelopes and nonzero failure codes
#   - Determinism across two clean generations
#   - Minimal preset across direct-sandboxed, direct-unsandboxed, appstore, and rich metadata profiles
#   - Negative validation, secret-key protection, path traversal, collision, symlink, and halfway failure
#   - Interactive Scripts/setup.sh vs Scripts/factory init equivalence
#
# Runs exclusively in disposable mktemp -d directories and never writes to repo-root .build/ or dist/.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=Scripts/tests/lib-assertions.sh
source "$ROOT/Scripts/tests/lib-assertions.sh"

FACTORY="$ROOT/Scripts/factory"
FIXTURES="$ROOT/Scripts/tests/fixtures/configs"

WORK="$(mktemp -d)"
export APPLEFACTORY_CLI_CACHE="$WORK/cli-cache"
trap 'rm -rf "$WORK"' EXIT

PASS_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '\033[1;32m[PASS]\033[0m %s\n' "$1"
}

fail() {
    printf '\033[1;31m[FAIL]\033[0m %s\n' "$1" >&2
    exit 1
}

tree_manifest_sha() {
    local dir="$1"
    python3 - "$dir" <<'PY'
import hashlib, os, sys

root = sys.argv[1]
lines = []
for cur, dirs, files in os.walk(root, followlinks=False):
    dirs[:] = sorted(d for d in dirs if d not in (".build", ".swiftpm", "dist"))
    files.sort()
    rel_dir = os.path.relpath(cur, root)
    for fn in files:
        full = os.path.join(cur, fn)
        rel = os.path.normpath(os.path.join(rel_dir, fn))
        h = hashlib.sha256(open(full, "rb").read()).hexdigest()
        lines.append(f"{rel} {h}")
print("\n".join(lines))
PY
}

assert_no_greeting_anywhere() {
    local dir="$1"
    if grep -rn "Greeting" "$dir/Sources" "$dir/Tests" "$dir/README.md" "$dir/AGENTS.md" "$dir/docs/ARCHITECTURE.md" "$dir/docs/GETTING_STARTED.md" >/dev/null 2>&1; then
        grep -rn "Greeting" "$dir/Sources" "$dir/Tests" "$dir/README.md" "$dir/AGENTS.md" "$dir/docs/ARCHITECTURE.md" "$dir/docs/GETTING_STARTED.md" >&2 || true
        fail "Minimal preset project in $dir contains stale 'Greeting' reference"
    fi
}

assert_no_template_tooling_leaked() {
    local dir="$1"
    local mode="$2" # stripped | retained
    for forbidden in Tools Templates Scripts/factory .github/workflows/rebrand-smoke.yml roadmap.md .git .build dist; do
        if [[ -e "$dir/$forbidden" ]]; then
            fail "Template-only path leaked into generated project ($mode): $forbidden"
        fi
    done
    if [[ "$mode" == "stripped" ]]; then
        for stripped in \
            Scripts/setup.sh \
            Scripts/rename.sh \
            Scripts/finalize.sh \
            Scripts/strip-scaffolding.sh \
            Scripts/test-rename.sh \
            Scripts/lib/template_ops.swift \
            Scripts/lib/template-manifest.json \
            Scripts/tests \
            docs/FINALIZE.md \
            INSTRUCTIONS.md; do
            if [[ -e "$dir/$stripped" ]]; then
                fail "Scaffolding path survived stripped generation: $stripped"
            fi
        done
    fi
}

assert_maintenance_scripts_intact() {
    local dir="$1"
    for script in Scripts/verify.sh Scripts/add-permission.sh Scripts/release.sh Scripts/format.sh Scripts/check-updates.sh; do
        [[ -f "$dir/$script" ]] || fail "Missing maintenance script in generated app: $script"
        bash -n "$dir/$script" || fail "Syntax error in generated $script"
    done
    [[ -f "$dir/Scripts/lib/plist_tool.swift" ]] || fail "Missing Scripts/lib/plist_tool.swift in generated app"
    [[ -f "$dir/Scripts/lib/assemble-bundle.sh" ]] || fail "Missing Scripts/lib/assemble-bundle.sh in generated app"
    bash -n "$dir/Scripts/lib/assemble-bundle.sh" || fail "Syntax error in generated assemble-bundle.sh"
    [[ -f "$dir/Scripts/lib/resolve_runtime_bundles.swift" ]] || fail "Missing Scripts/lib/resolve_runtime_bundles.swift"
}

# ---------------------------------------------------------------------------
# 1. factory doctor (human + --json)
# ---------------------------------------------------------------------------
test_doctor() {
    local human_out json_out
    human_out="$("$FACTORY" doctor)"
    printf '%s\n' "$human_out" | grep -Fq "AppleFactory Doctor" || fail "doctor human output missing header"

    json_out="$("$FACTORY" doctor --json)"
    python3 - "$json_out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["schemaVersion"] == 1
assert data["command"] == "doctor"
assert data["status"] == "ok", data
assert data["exitCode"] == 0
assert data["host"]["appleSilicon"] is True
assert data["host"]["swiftToolsCompatible"] is True
names = {c["name"] for c in data["checks"]}
for req in ("architecture", "macos", "swift", "codesign", "lipo", "plutil", "hdiutil", "shasum", "ditto"):
    assert req in names, f"missing doctor check: {req}"
PY
    pass "1. factory doctor (human + --json)"
}

# ---------------------------------------------------------------------------
# 2. factory init --dry-run (human + --json) leaves destination untouched
# ---------------------------------------------------------------------------
test_dry_run() {
    local dest="$WORK/dry-run-should-not-exist"
    local human_out json_out
    human_out="$("$FACTORY" init --config "$FIXTURES/minimal-direct-sandboxed.json" --destination "$dest" --dry-run)"
    printf '%s\n' "$human_out" | grep -Fq "Dry-run generation plan" || fail "dry-run human output missing header"
    [[ ! -e "$dest" ]] || fail "dry-run (human) created destination $dest"

    json_out="$("$FACTORY" init --config "$FIXTURES/minimal-appstore.json" --destination "$dest" --dry-run --json)"
    [[ ! -e "$dest" ]] || fail "dry-run (--json) created destination $dest"
    python3 - "$json_out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["schemaVersion"] == 1
assert data["command"] == "init"
assert data["status"] == "ok"
assert data["exitCode"] == 0
plan = data["plan"]
assert plan["dryRun"] is True
assert plan["preset"] == "minimal"
assert plan["distribution"] == "appstore"
assert plan["sandbox"] is True
assert "Sources/PocketLedger/PocketLedgerApp.swift" in plan["filesToCreate"]
assert ".github/workflows/release.yml" in plan["filesToRemove"]
assert ".github/workflows/rebrand-smoke.yml" in plan["filesToRemove"]
assert "Scripts/factory" in plan["filesToRemove"]
PY
    pass "2. factory init --dry-run (human + --json) creates zero files"
}

# ---------------------------------------------------------------------------
# 3. Determinism: two clean init runs produce byte-for-byte identical trees
# ---------------------------------------------------------------------------
test_determinism() {
    local dest_a="$WORK/det-run-a"
    local dest_b="$WORK/det-run-b"

    "$FACTORY" init --config "$FIXTURES/minimal-direct-sandboxed.json" --destination "$dest_a" --json >/dev/null
    "$FACTORY" init --config "$FIXTURES/minimal-direct-sandboxed.json" --destination "$dest_b" --json >/dev/null

    local sha_a sha_b
    sha_a="$(tree_manifest_sha "$dest_a")"
    sha_b="$(tree_manifest_sha "$dest_b")"

    if [[ "$sha_a" != "$sha_b" ]]; then
        diff -u <(printf '%s\n' "$sha_a") <(printf '%s\n' "$sha_b") >&2 || true
        fail "Two clean factory init runs were not byte-for-byte deterministic"
    fi
    pass "3. Determinism: two clean factory init runs match byte-for-byte"
}

# ---------------------------------------------------------------------------
# 4. Profile 1 (M1): minimal + direct + sandbox=true + no repo + stripped
#    Also verifies standalone Scripts/verify.sh, factory verify, audit-privacy, package
# ---------------------------------------------------------------------------
test_profile_direct_sandboxed() {
    local dest="$WORK/profile direct sandboxed"
    local scratch="$WORK/scratch direct sandboxed"

    local init_json
    init_json="$("$FACTORY" init --config "$FIXTURES/minimal-direct-sandboxed.json" --destination "$dest" --json)"
    printf '%s\n' "$init_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'

    assert_app_identity "$dest" "FieldNotes" "Field Notes" "dev.example.FieldNotes" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$dest"
    assert_no_template_markers "$dest" stripped
    assert_repo_metadata "$dest" ""
    assert_attribution_preserved "$dest"
    assert_markdown_links_survive "$dest"
    assert_no_greeting_anywhere "$dest"
    assert_no_template_tooling_leaked "$dest" stripped
    assert_maintenance_scripts_intact "$dest"

    # Build + test via factory verify (--scratch-path) and JSON check
    local verify_json
    verify_json="$("$FACTORY" verify --path "$dest" --quick --scratch-path "$scratch" --json)"
    printf '%s\n' "$verify_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'

    # Both delegated scripts and scratch paths must resolve relative to the caller, even with spaces.
    (
        cd "$WORK"
        "$FACTORY" verify --path "${dest##*/}" --quick --scratch-path "${scratch##*/}" --json >relative-scratch.json
        "$FACTORY" verify --path "${dest##*/}" --quick --json >relative-verify.json
        python3 - "$dest" "$scratch" <<'PY'
import json, pathlib, sys
dest, scratch = (pathlib.Path(p).resolve() for p in sys.argv[1:])
for file, key, target in (("relative-scratch.json", "scratch", scratch), ("relative-verify.json", "script", dest / "Scripts/verify.sh")):
    response = json.load(open(file))
    assert response["status"] == "ok" and response["exitCode"] == 0
    for field, expected in (("project", dest), (key, target)):
        path = pathlib.Path(response["paths"][field])
        assert path.is_absolute() and path.resolve() == expected
assert scratch.is_dir() and not (dest / scratch.name).exists()
PY
    )
    (cd "$dest" && Scripts/verify.sh --quick >/dev/null)

    # audit-privacy --json
    local audit_json
    audit_json="$("$FACTORY" audit-privacy --path "$dest" --json)"
    printf '%s\n' "$audit_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["command"]=="audit-privacy" and d["status"]=="ok"'

    # package --mode release MUST fail without credentials (valid JSON + nonzero exit)
    local rel_err_json rel_rc=0
    set +e
    rel_err_json="$(env -u SIGN_IDENTITY -u NOTARY_KEYCHAIN_PROFILE -u NOTARY_APPLE_ID -u NOTARY_TEAM_ID -u NOTARY_PASSWORD \
        "$FACTORY" package --path "$dest" --mode release --json)"
    rel_rc=$?
    set -e
    [[ "$rel_rc" -ne 0 ]] || fail "factory package --mode release must fail without signing credentials"
    printf '%s\n' "$rel_err_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="error" and d["exitCode"]!=0'

    # package --mode local succeeds inside disposable generated project
    local pkg_json
    pkg_json="$(cd "$WORK" && "$FACTORY" package --path "${dest##*/}" --mode local --json)"
    printf '%s\n' "$pkg_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'
    python3 - "$pkg_json" "$dest" <<'PY'
import json, pathlib, sys
paths = json.loads(sys.argv[1])["paths"]
script = pathlib.Path(paths["script"])
assert script.is_absolute() and script.resolve() == pathlib.Path(sys.argv[2]).resolve() / "Scripts/release.sh"
PY
    if [[ ! -d "$dest/dist/local/FieldNotes.app" && ! -d "$dest/dist/FieldNotes.app" ]]; then
        fail "factory package --mode local did not emit FieldNotes.app under dist/ or dist/local/"
    fi

    pass "4. Profile 1 (M1): minimal direct sandboxed stripped + verify + audit-privacy + package"
}

# ---------------------------------------------------------------------------
# 5. Profile 2 (M2): minimal + direct + sandbox=false + keepScaffolding=true
# ---------------------------------------------------------------------------
test_profile_direct_unsandboxed_retained() {
    local dest="$WORK/profile-direct-unsandboxed"
    local scratch="$WORK/scratch-direct-unsandboxed"

    "$FACTORY" init --config "$FIXTURES/minimal-direct-unsandboxed.json" --destination "$dest" >/dev/null

    assert_app_identity "$dest" "DeskUtility" "Desk Utility" "dev.example.DeskUtility" "public.app-category.utilities" "false"
    assert_no_template_only_ci "$dest"
    assert_no_template_markers "$dest" retained
    assert_repo_metadata "$dest" ""
    assert_attribution_preserved "$dest"
    assert_markdown_links_survive "$dest"
    assert_no_greeting_anywhere "$dest"
    assert_no_template_tooling_leaked "$dest" retained
    assert_maintenance_scripts_intact "$dest"

    grep -Fq "com.apple.security.app-sandbox = false" "$dest/PRIVACY.md" || fail "PRIVACY.md missing disabled sandbox disclosure"
    [[ -f "$dest/Scripts/setup.sh" ]] || fail "keepScaffolding=true should retain reference Scripts/setup.sh"
    if (cd "$dest" && printf '\n\n\n\n\n\n\n\n\n\n' | Scripts/setup.sh >/dev/null 2>&1); then
        fail "Retained Scripts/setup.sh must refuse to rerun on already-generated app"
    fi

    assert_working_build_and_tests "$dest" "$scratch"
    pass "5. Profile 2 (M2): minimal direct unsandboxed keepScaffolding=true"
}

# ---------------------------------------------------------------------------
# 6. Profile 3: minimal + appstore + sandbox=true + with repo + stripped
# ---------------------------------------------------------------------------
test_profile_appstore() {
    local dest="$WORK/profile-appstore"
    local scratch="$WORK/scratch-appstore"

    "$FACTORY" init --config "$FIXTURES/minimal-appstore.json" --destination "$dest" >/dev/null

    assert_app_identity "$dest" "PocketLedger" "Pocket Ledger" "dev.example.PocketLedger" "public.app-category.finance" "true"
    assert_no_template_only_ci "$dest"
    assert_no_template_markers "$dest" stripped
    assert_repo_metadata "$dest" "harborworks/pocket-ledger"
    assert_attribution_preserved "$dest"
    assert_markdown_links_survive "$dest"
    assert_no_greeting_anywhere "$dest"
    assert_no_template_tooling_leaked "$dest" stripped
    assert_maintenance_scripts_intact "$dest"

    [[ ! -e "$dest/.github/workflows/release.yml" ]] || fail "App Store profile must omit .github/workflows/release.yml"
    grep -Fq "App Store Connect" "$dest/docs/RELEASING.md" || fail "App Store docs/RELEASING.md missing App Store Connect instructions"
    grep -Fq "Product ▸ Archive" "$dest/docs/RELEASING.md" || fail "App Store docs/RELEASING.md missing Xcode Archive instructions"
    grep -Fq "https://github.com/harborworks/pocket-ledger/security/advisories/new" "$dest/SECURITY.md" || fail "SECURITY.md missing repo security URL"

    assert_working_build_and_tests "$dest" "$scratch"
    pass "6. Profile 3: minimal appstore sandbox=true with repo (release.yml omitted, honest archive docs)"
}

# ---------------------------------------------------------------------------
# 7. Profile 4: minimal + rich metadata (&, quotes, pipe, backslash, Unicode)
# ---------------------------------------------------------------------------
test_profile_rich_metadata() {
    local dest="$WORK/profile-rich"
    local scratch="$WORK/scratch-rich"

    "$FACTORY" init --config "$FIXTURES/minimal-rich-metadata.json" --destination "$dest" >/dev/null

    assert_app_identity "$dest" "AtelierCafe" "Atelier Café" "dev.example.Atelier-Cafe" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$dest"
    assert_no_template_markers "$dest" stripped
    assert_repo_metadata "$dest" "moss-pine/atelier-cafe"
    assert_attribution_preserved "$dest"
    assert_markdown_links_survive "$dest"
    assert_no_greeting_anywhere "$dest"

    grep -Fq 'Organize notes & ideas. "Fast" | C:\path Café' "$dest/README.md" || fail "README.md lost literal rich description"
    grep -Fq 'Copyright 2026 Moss & Pine' "$dest/NOTICE" || fail "NOTICE lost literal Moss & Pine"
    grep -Fq 'Copyright 2026 Moss & Pine' "$dest/LICENSE" || fail "LICENSE lost literal Moss & Pine"

    assert_working_build_and_tests "$dest" "$scratch"
    pass "7. Profile 4: minimal rich metadata literal round-trip + build & test"
}

# ---------------------------------------------------------------------------
# 8. Negative tests: bad configs, secrets, traversal, collisions, symlinks,
#    and halfway fault injection (APPLEFACTORY_FAIL_AFTER_STAGE=1)
# ---------------------------------------------------------------------------
assert_init_fails_json() {
    local cfg="$1" dest="$2" expected_code="$3" expected_field="$4" label="$5"
    local out rc=0
    set +e
    out="$("$FACTORY" init --config "$cfg" --destination "$dest" --json 2>&1)"
    rc=$?
    set -e
    [[ "$rc" -ne 0 ]] || fail "$label: expected nonzero exit code"
    python3 - "$out" "$expected_code" "$expected_field" "$label" <<'PY'
import json, sys
raw, code, field, label = sys.argv[1:5]
data = json.loads(raw)
assert data["status"] == "error", f"{label}: status not error"
assert data["exitCode"] != 0, f"{label}: exitCode == 0"
diags = data["diagnostics"]
assert any(d["code"] == code and (not field or d.get("field") == field) for d in diags), (
    f"{label}: expected diagnostic code={code} field={field}, got {diags}"
)
PY
}

test_module_name_collision() {
    local dest="$WORK/collision-should-never-exist" config="$WORK/module collision.json"
    python3 - "$FIXTURES/minimal-direct-sandboxed.json" "$config" <<'PY'
import json, sys
config = json.load(open(sys.argv[1]))
config.update(displayName="SwiftUI", moduleName="SwiftUI")
with open(sys.argv[2], "w") as f:
    json.dump(config, f)
PY
    assert_init_fails_json "$config" "$dest" config.invalid_module_name moduleName "framework import collision"
    [[ ! -e "$dest" ]] || fail "Rejected module created an output directory"
    [[ "$("$FACTORY" suggest-module-name SwiftUI)" == SwiftUIApp ]] || fail "Expected a safe module suggestion"
    pass "Framework module names rejected before writing the project"
}

test_negative_cases() {
    local unused_dest="$WORK/neg-should-never-exist"

    assert_init_fails_json "$FIXTURES/invalid-schema-version.json" "$unused_dest" "config.unsupported_schema_version" "schemaVersion" "unknown schemaVersion"
    assert_init_fails_json "$FIXTURES/invalid-bundle-id.json" "$unused_dest" "config.invalid_bundle_id" "bundleID" "invalid underscore bundleID"
    assert_init_fails_json "$FIXTURES/invalid-appstore-unsandboxed.json" "$unused_dest" "config.conflicting_profile" "sandbox" "appstore+unsandboxed"
    assert_init_fails_json "$FIXTURES/invalid-unknown-key.json" "$unused_dest" "config.unknown_key" "unknownField" "unknown top-level key"
    assert_init_fails_json "$FIXTURES/invalid-minimal-integration.json" "$unused_dest" "config.unsupported_integration" "integrations" "minimal integration"

    # Secret-key test: MUST fail AND MUST NOT echo the secret payload anywhere!
    local secret_out secret_rc=0
    set +e
    secret_out="$("$FACTORY" init --config "$FIXTURES/invalid-secret-key.json" --destination "$unused_dest" --json 2>&1)"
    secret_rc=$?
    set -e
    [[ "$secret_rc" -ne 0 ]] || fail "secret key config must fail"
    if printf '%s\n' "$secret_out" | grep -Fq "DO_NOT_ECHO_SYNTHETIC_SECRET_VALUE"; then
        fail "Secret value was echoed in diagnostics!"
    fi
    printf '%s\n' "$secret_out" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert any(x["code"]=="config.secret_key_forbidden" for x in d["diagnostics"])'

    # Path traversal destination
    assert_init_fails_json "$FIXTURES/minimal-direct-sandboxed.json" "$WORK/sub/../escape" "destination.path_traversal" "destination" "path traversal"

    # Inside template root
    assert_init_fails_json "$FIXTURES/minimal-direct-sandboxed.json" "$ROOT/ShouldNotCreateInsideTemplate" "destination.inside_template" "destination" "destination inside template root"
    [[ ! -e "$ROOT/ShouldNotCreateInsideTemplate" ]] || fail "Destination inside template root was created!"

    # Existing destination collision
    local existing_dir="$WORK/existing-collision"
    mkdir -p "$existing_dir"
    printf 'keep me\n' > "$existing_dir/sentinel.txt"
    local sentinel_before
    sentinel_before="$(file_sha256 "$existing_dir/sentinel.txt")"
    assert_init_fails_json "$FIXTURES/minimal-direct-sandboxed.json" "$existing_dir" "destination.already_exists" "destination" "existing destination collision"
    assert_file_unchanged "$existing_dir/sentinel.txt" "$sentinel_before"

    # Symlink destination
    local symlink_dest="$WORK/symlink-dest"
    ln -s "$existing_dir" "$symlink_dest"
    assert_init_fails_json "$FIXTURES/minimal-direct-sandboxed.json" "$symlink_dest" "destination.symlink_forbidden" "destination" "symlink destination"

    # Halfway failure (APPLEFACTORY_FAIL_AFTER_STAGE=1) cleans up staging and leaves destination absent
    local fault_parent="$WORK/fault-parent"
    mkdir -p "$fault_parent"
    local fault_dest="$fault_parent/HalfwayApp"
    local fault_out fault_rc=0
    set +e
    fault_out="$(APPLEFACTORY_FAIL_AFTER_STAGE=1 "$FACTORY" init --config "$FIXTURES/minimal-direct-sandboxed.json" --destination "$fault_dest" --json 2>&1)"
    fault_rc=$?
    set -e
    [[ "$fault_rc" -ne 0 ]] || fail "APPLEFACTORY_FAIL_AFTER_STAGE=1 must fail"
    [[ ! -e "$fault_dest" ]] || fail "Halfway failure left destination present at $fault_dest"
    local leftovers
    leftovers="$(ls -A "$fault_parent")"
    [[ -z "$leftovers" ]] || fail "Halfway failure left staging leftovers in $fault_parent: $leftovers"
    printf '%s\n' "$fault_out" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert any(x["code"]=="init.fault_injected" for x in d["diagnostics"])'

    [[ ! -e "$unused_dest" ]] || fail "Negative tests unexpectedly created $unused_dest"
    pass "8. All negative tests (schema, secrets, bundleID, appstore conflict, traversal, collision, symlink, halfway fault)"
}

# ---------------------------------------------------------------------------
# 9. Interactive Scripts/setup.sh vs Scripts/factory init equivalence
# ---------------------------------------------------------------------------
test_setup_factory_equivalence() {
    local factory_dest="$WORK/equiv-factory"
    local setup_dest="$WORK/equiv-setup-dest"
    local setup_inplace="$WORK/equiv-setup-inplace"

    # 9a. Generate via factory init
    "$FACTORY" init --config "$FIXTURES/minimal-direct-sandboxed.json" --destination "$factory_dest" >/dev/null

    # 9b. Generate via interactive setup.sh --destination --preset minimal
    printf '%s\n' \
        'Field Notes' \
        'FieldNotes' \
        'dev.example.FieldNotes' \
        'Organize notes & ideas.' \
        'public.app-category.productivity' \
        'direct' \
        'true' \
        'Moss & Pine' \
        '' \
        'y' \
        | "$ROOT/Scripts/setup.sh" --destination "$setup_dest" --preset minimal >/dev/null 2>&1

    local sha_factory sha_setup_dest
    sha_factory="$(tree_manifest_sha "$factory_dest")"
    sha_setup_dest="$(tree_manifest_sha "$setup_dest")"
    if [[ "$sha_factory" != "$sha_setup_dest" ]]; then
        diff -u <(printf '%s\n' "$sha_factory") <(printf '%s\n' "$sha_setup_dest") >&2 || true
        fail "Interactive setup.sh --destination diverged from Scripts/factory init"
    fi

    # 9c. Generate via interactive setup.sh in-place inside a fresh template copy
    copy_template_fixture "$ROOT" "$setup_inplace"
    (
        cd "$setup_inplace"
        printf '%s\n' \
            'Field Notes' \
            'FieldNotes' \
            'dev.example.FieldNotes' \
            'Organize notes & ideas.' \
            'public.app-category.productivity' \
            'direct' \
            'true' \
            'Moss & Pine' \
            '' \
            'y' \
            | Scripts/setup.sh --in-place --preset minimal >/dev/null 2>&1
    )

    # Compare all rendered metadata, plists, and docs between in-place setup.sh and factory init!
    for rel in \
        Package.swift \
        Resources/Info.plist \
        Resources/Entitlements.plist \
        README.md \
        AGENTS.md \
        CLAUDE.md \
        PRIVACY.md \
        SECURITY.md \
        NOTICE \
        LICENSE \
        docs/GETTING_STARTED.md \
        docs/RELEASING.md \
        docs/ARCHITECTURE.md \
        Sources/FieldNotes/FieldNotesApp.swift \
        Sources/FieldNotesCore/AppIdentity.swift; do
        if ! cmp -s "$factory_dest/$rel" "$setup_inplace/$rel"; then
            diff -u "$factory_dest/$rel" "$setup_inplace/$rel" >&2 || true
            fail "In-place setup.sh diverged from factory init on $rel"
        fi
    done

    pass "9. Interactive Scripts/setup.sh (--destination and in-place) matches Scripts/factory init"
}

# ---------------------------------------------------------------------------
# 10. Capability delegation to B2 privacy_tool.swift (when installed)
# ---------------------------------------------------------------------------
test_capability_delegation() {
    if [[ ! -f "$ROOT/Scripts/lib/privacy_tool.swift" ]]; then
        printf '[info] Skipping capability delegation check (privacy_tool.swift not installed)\n'
        return 0
    fi

    local cap_cfg="$WORK/cap-config.json"
    local cap_dest="$WORK/cap-app"
    cat > "$cap_cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Scan Desk",
  "moduleName": "ScanDesk",
  "bundleID": "dev.example.ScanDesk",
  "description": "Scan local documents.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Scan Desk Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [
    "files-read-only",
    { "id": "camera", "reason": "Capture \"document\" scans locally." }
  ],
  "integrations": [],
  "keepScaffolding": false,
  "repository": null
}
JSON

    "$FACTORY" init --config "$cap_cfg" --destination "$cap_dest" --json >/dev/null
    assert_app_identity "$cap_dest" "ScanDesk" "Scan Desk" "dev.example.ScanDesk" "public.app-category.productivity" "true"

    local cam_reason files_ro
    cam_reason="$(swift "$cap_dest/Scripts/lib/plist_tool.swift" get "$cap_dest/Resources/Info.plist" NSCameraUsageDescription)"
    [[ "$cam_reason" == 'Capture "document" scans locally.' ]] || fail "Camera reason mismatch: $cam_reason"
    files_ro="$(swift "$cap_dest/Scripts/lib/plist_tool.swift" get "$cap_dest/Resources/Entitlements.plist" com.apple.security.files.user-selected.read-only)"
    [[ "$files_ro" == "true" ]] || fail "Expected files-read-only entitlement true, got $files_ro"

    grep -Fq '`camera`' "$cap_dest/PRIVACY.md" || fail "PRIVACY.md missing camera capability"
    grep -Fq '`files-read-only`' "$cap_dest/PRIVACY.md" || fail "PRIVACY.md missing files-read-only capability"

    local audit_json
    audit_json="$("$FACTORY" audit-privacy --path "$cap_dest" --json)"
    printf '%s\n' "$audit_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'

    pass "10. Capability delegation via Scripts/lib/privacy_tool.swift (files-read-only + quoted camera reason)"
}

test_generation_inventory() {
    local src="$WORK/source-no-git" fixture="$WORK/second-fixture" mode dest config rel
    copy_template_fixture "$ROOT" "$src"
    [[ ! -e "$src/.git" ]] || fail "Fixture must work without Git"

    local canaries=(
        ".env" "PersonalNotes.txt" "Resources/Signing.p12" "Scripts/lib/private/token"
        ".cursor/rules/personal.mdc" ".claude/settings.local.json" ".build/cache"
        "Sources/AppTemplate/Private.swift" "Scripts/tests/fixtures/configs/local.json"
        "Templates/Presets/minimal/Sources/__MODULE__/private.key"
        "Templates/Integrations/appIntents/Sources/__MODULE__/Integrations/AppIntents/.env"
    )
    for rel in "${canaries[@]}"; do
        mkdir -p "$(dirname "$src/$rel")"
        printf '%s\n' 'synthetic-inventory-canary' > "$src/$rel"
    done
    mkdir -p "$src/local"
    cp "$FIXTURES/minimal-direct-sandboxed.json" "$src/local/stripped.json"
    python3 - "$src/local" <<'PYTHON'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
config = json.loads((root / "stripped.json").read_text())
config.update(preset="desktop", keepScaffolding=True, integrations=["appIntents"])
(root / "retained.json").write_text(json.dumps(config))
PYTHON
    copy_template_fixture "$src" "$fixture"
    for rel in "${canaries[@]}" local/{retained,stripped}.json; do
        [[ ! -e "$fixture/$rel" ]] || fail "Fixture copied local file: $rel"
    done
    for mode in stripped retained; do
        dest="$WORK/inventory-$mode"
        config="$src/local/$mode.json"
        "$src/Scripts/factory" init --config "$config" --destination "$dest" --dry-run --json >"$WORK/plan.json"
        [[ ! -e "$dest" ]] || fail "Dry run created $dest"
        "$src/Scripts/factory" init --config "$config" --destination "$dest" --json >"$WORK/result.json"
        assert_no_template_tooling_leaked "$dest" "$mode"
        [[ ! -e "$dest/Scripts/tests" ]] || fail "Template-only tests leaked into $mode app"
        python3 - "$WORK" "$dest" "$mode" "${canaries[@]}" <<'PYTHON'
import json, pathlib, sys
work, dest = map(pathlib.Path, sys.argv[1:3])
mode = sys.argv[3]
unlisted = set(sys.argv[4:]) | {"local/stripped.json", "local/retained.json"}
unlisted.update({"Sources/FieldNotes/private.key", "Sources/FieldNotes/Integrations/AppIntents/.env"})
actual = {str(p.relative_to(dest)) for p in dest.rglob("*") if p.is_file()}
for name in ("plan.json", "result.json"):
    plan = json.loads((work / name).read_text())["plan"]
    planned = set(plan["filesToCreate"])
    assert planned == actual, (mode, name, planned ^ actual)
    for key in ("filesToCreate", "filesToUpdate", "filesToRemove"):
        assert not unlisted.intersection(plan[key]), (name, key, unlisted.intersection(plan[key]))
assert not any(b"synthetic-inventory-canary" in (dest / p).read_bytes() for p in actual)
assert "Scripts/lib/assemble-bundle.sh" in actual
if mode == "retained":
    assert "Scripts/setup.sh" in actual
    assert "Sources/FieldNotes/Integrations/AppIntents/AnalyzeTextIntent.swift" in actual
else:
    assert "Sources/FieldNotesCore/AppIdentity.swift" in actual
PYTHON
    done
    for rel in "${canaries[@]}"; do
        [[ "$(cat "$src/$rel")" == synthetic-inventory-canary ]] || fail "Input changed: $rel"
    done

    local asset="$src/Templates/Presets/minimal/Sources/__MODULE__/ContentView.swift"
    mv "$asset" "$asset.original"
    ln -s "$src/PersonalNotes.txt" "$asset"
    if copy_template_fixture "$src" "$WORK/linked-fixture" 2>"$WORK/fixture-error"; then
        fail "Fixture followed a symbolic link at an inventoried path"
    fi
    if "$src/Scripts/factory" init --config "$src/local/stripped.json" --destination "$WORK/linked" --json >"$WORK/linked.json" 2>&1; then
        fail "Generation followed a symbolic link at an inventoried path"
    fi
    grep -q 'path.symlink_forbidden' "$WORK/linked.json" || fail "Expected symlink rejection"
    [[ ! -e "$WORK/linked" ]] || fail "Failed generation left output"
    pass "Inventory isolates fixtures, dry runs and generated apps from unlisted files"
}

if [[ "${1:-}" == "--paths-only" ]]; then
    test_module_name_collision
    test_profile_direct_sandboxed
    exit 0
fi
test_generation_inventory
if [[ "${1:-}" == "--inventory-only" ]]; then exit 0; fi
test_doctor
test_dry_run
test_determinism
test_profile_direct_sandboxed
test_profile_direct_unsandboxed_retained
test_profile_appstore
test_profile_rich_metadata
test_module_name_collision
test_negative_cases
test_setup_factory_equivalence
test_capability_delegation

echo
printf '\033[1;32mAll %d A2 factory generator test groups passed.\033[0m\n' "$PASS_COUNT"
