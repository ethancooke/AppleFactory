#!/usr/bin/env bash
#
# End-to-end regression suite for Wave 4 / Task A4: App Intents.
#   1. Static checks: integration.json schema, AnalyzeTextIntent UI/model isolation,
#      verify-appintents-metadata.sh syntax, docs/SHORTCUTS.md links.
#   2. Desktop WITH ["appIntents"]: factory init (dry-run + real), debug & release builds,
#      Swift Testing suite (AnalyzeTextIntentTests), dev-app.sh --no-open, release.sh --mode local,
#      original ZIP and DMG verification, unsigned handoff, failure paths, and privacy audit.
#   3. Desktop WITHOUT integrations ([]): zero AppIntents files or imports, clean build & test.
#   4. Negative cases: minimal and menuBar presets reject "appIntents" cleanly without writing output.
#
# Runs exclusively in disposable mktemp -d directories and never writes to repo-root .build/ or dist/.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FACTORY="$ROOT/Scripts/factory"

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

check_markdown_links() {
    local md_file="$1"
    local base_root="$2"
    python3 - "$md_file" "$base_root" <<'PY'
import os, re, sys

md_file, base_root = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
text = open(md_file, encoding="utf-8").read()
link_re = re.compile(r'!?\[[^\]]*\]\(([^)]+)\)')
inline_code_re = re.compile(r'`[^`]*`')

in_fence = False
broken = []
for lineno, line in enumerate(text.splitlines(), 1):
    stripped = line.lstrip()
    if stripped.startswith("```") or stripped.startswith("~~~"):
        in_fence = not in_fence
        continue
    if in_fence:
        continue
    scrubbed = inline_code_re.sub("", line)
    for match in link_re.finditer(scrubbed):
        target = match.group(1).strip()
        if target.startswith(("http://", "https://", "mailto:", "#")):
            continue
        target_path = target.split("#", 1)[0]
        if not target_path:
            continue
        resolved = os.path.normpath(os.path.join(os.path.dirname(md_file), target_path))
        if not os.path.exists(resolved):
            broken.append(f"{md_file}:{lineno} -> {target} (resolved {resolved})")

if broken:
    for item in broken:
        sys.stderr.write(f"BROKEN LINK: {item}\n")
    sys.exit(1)
PY
}

# =============================================================================================
# 1. Static manifest, boundary, script, and documentation checks
# =============================================================================================
MANIFEST="$ROOT/Templates/Integrations/appIntents/integration.json"
INTENT_SRC="$ROOT/Templates/Integrations/appIntents/Sources/__MODULE__/Integrations/AppIntents/AnalyzeTextIntent.swift"
INTENT_TEST="$ROOT/Templates/Integrations/appIntents/Tests/__MODULE__Tests/Integrations/AppIntents/AnalyzeTextIntentTests.swift"
VERIFY_SCRIPT="$ROOT/Scripts/lib/verify-appintents-metadata.sh"
SHORTCUTS_DOC="$ROOT/docs/SHORTCUTS.md"

[[ -f "$MANIFEST" ]] || fail "Missing $MANIFEST"
[[ -f "$INTENT_SRC" ]] || fail "Missing $INTENT_SRC"
[[ -f "$INTENT_TEST" ]] || fail "Missing $INTENT_TEST"
[[ -x "$VERIFY_SCRIPT" ]] || fail "Missing or non-executable $VERIFY_SCRIPT"
[[ -f "$SHORTCUTS_DOC" ]] || fail "Missing $SHORTCUTS_DOC"

python3 -m json.tool "$MANIFEST" >/dev/null || fail "Invalid JSON in $MANIFEST"
python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schemaVersion"] == 1
assert data["id"] == "appIntents"
assert data["supportedPresets"] == ["desktop"]
assert data["sourceDirectories"] == [
    "Sources/__MODULE__/Integrations/AppIntents",
    "Tests/__MODULE__Tests/Integrations/AppIntents",
]
assert data["replaceFiles"] == []
PY

for forbidden in "import SwiftUI" "import AppKit" "import FoundationModels" "import CoreML" "TextInspectorViewModel"; do
    if grep -Fq "$forbidden" "$INTENT_SRC"; then
        fail "AnalyzeTextIntent.swift must not reference '$forbidden'"
    fi
done

bash -n "$VERIFY_SCRIPT" || fail "bash -n failed for $VERIFY_SCRIPT"
check_markdown_links "$SHORTCUTS_DOC" "$ROOT" || fail "Broken relative link in upstream $SHORTCUTS_DOC"

pass "1. Static manifest, UI/model isolation, helper script syntax, and docs/SHORTCUTS.md links"

# =============================================================================================
# 2. Desktop WITH ["appIntents"]: init, build, test, dev-app, release, metadata, privacy
# =============================================================================================
CFG_WITH="$WORK/desktop-with-appintents.json"
cat > "$CFG_WITH" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Intent Lab",
  "moduleName": "IntentLab",
  "bundleID": "dev.example.IntentLab",
  "description": "Local text inspection with App Intents.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Example Studio",
  "distribution": "direct",
  "sandbox": true,
  "preset": "desktop",
  "capabilities": [],
  "integrations": ["appIntents"],
  "keepScaffolding": false
}
JSON

DEST_WITH="$WORK/IntentLab"
"$FACTORY" init --config "$CFG_WITH" --destination "$DEST_WITH" --dry-run --json > "$WORK/dry-run.json"
[[ ! -e "$DEST_WITH" ]] || fail "Dry-run must not create destination directory"
python3 - "$WORK/dry-run.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "ok"
assert data["plan"]["integrations"] == ["appIntents"]
created = set(data["plan"]["filesToCreate"])
assert "Sources/IntentLab/Integrations/AppIntents/AnalyzeTextIntent.swift" in created
assert "Tests/IntentLabTests/Integrations/AppIntents/AnalyzeTextIntentTests.swift" in created
PY

"$FACTORY" init --config "$CFG_WITH" --destination "$DEST_WITH" --json > "$WORK/init-with.json"
[[ -f "$DEST_WITH/Sources/IntentLab/Integrations/AppIntents/AnalyzeTextIntent.swift" ]] \
    || fail "Generated AnalyzeTextIntent.swift missing"
[[ -f "$DEST_WITH/Tests/IntentLabTests/Integrations/AppIntents/AnalyzeTextIntentTests.swift" ]] \
    || fail "Generated AnalyzeTextIntentTests.swift missing"
[[ -f "$DEST_WITH/Scripts/lib/verify-appintents-metadata.sh" ]] \
    || fail "Generated verify-appintents-metadata.sh missing"
[[ -f "$DEST_WITH/docs/SHORTCUTS.md" ]] \
    || fail "Generated docs/SHORTCUTS.md missing"

check_markdown_links "$DEST_WITH/docs/SHORTCUTS.md" "$DEST_WITH" \
    || fail "Broken relative link in generated docs/SHORTCUTS.md"

pass "2. Desktop + appIntents dry-run, generation, and generated docs/SHORTCUTS.md links"

SCRATCH_WITH="$WORK/scratch-with"
swift build --package-path "$DEST_WITH" --scratch-path "$SCRATCH_WITH" >/dev/null
swift build -c release --package-path "$DEST_WITH" --scratch-path "$SCRATCH_WITH" >/dev/null
TEST_LOG="$WORK/test-with.log"
swift test --package-path "$DEST_WITH" --scratch-path "$SCRATCH_WITH" >"$TEST_LOG" 2>&1 \
    || { cat "$TEST_LOG" >&2; fail "swift test failed for Desktop + appIntents"; }

grep -Fq 'Suite "AnalyzeTextIntent" passed' "$TEST_LOG" \
    || { cat "$TEST_LOG" >&2; fail "AnalyzeTextIntent test suite did not pass"; }

pass "3. Desktop + appIntents debug build, release build, and Swift Testing suite"

DEV_OUT="$WORK/dev-app-out"
(cd "$DEST_WITH" && bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/dev-scratch" --output-dir "$DEV_OUT" --json > "$WORK/dev-app.json")
python3 - "$WORK/dev-app.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "ok"
assert data["architecture"] == "arm64"
assert data["sandbox"] is True
PY

DIST_LOCAL="$WORK/dist-local"
(cd "$DEST_WITH" && bash Scripts/release.sh --mode local --skip-tests --output-dir "$DIST_LOCAL" >/dev/null)
APP_PATH="$DIST_LOCAL/IntentLab.app"
[[ -d "$APP_PATH" ]] || fail "Missing packaged app at $APP_PATH"
[[ "$(lipo -archs "$APP_PATH/Contents/MacOS/IntentLab")" == "arm64" ]] \
    || fail "Packaged app is not arm64-only"
codesign --verify --deep --strict "$APP_PATH" >/dev/null 2>&1 \
    || fail "Packaged app failed codesign --verify --deep --strict"

pass "4. Desktop + appIntents dev-app.sh --no-open and release.sh --mode local"

HELPER="$DEST_WITH/Scripts/lib/verify-appintents-metadata.sh"
DEV_APP="$DEV_OUT/IntentLab.app"
bash "$HELPER" verify --app "$DEV_APP" --json >"$WORK/verify-debug.json"
bash "$HELPER" verify --app "$APP_PATH" --json >"$WORK/verify-release.json"
python3 - "$WORK/verify-debug.json" "$WORK/verify-release.json" <<'PY'
import json, sys
for path in sys.argv[1:]:
    data = json.load(open(path, encoding="utf-8"))
    assert data["status"] == "ok", f"{path}: {data}"
    assert data["actions"] == ["AnalyzeTextIntent"], f"{path}: {data}"
    assert data["entities"] == ["TextAnalysisIntentResult"], f"{path}: {data}"
    assert data["autoShortcutCount"] == 1, f"{path}: {data}"
    assert data["openAppWhenRun"] is False, f"{path}: {data}"
    assert data["isDiscoverable"] is True, f"{path}: {data}"
    assert data["linkedAppIntentsFramework"] is True, f"{path}: {data}"
    assert data["binaryContainsIntentSymbol"] is True, f"{path}: {data}"
    assert data["codesignStrictValid"] is True, f"{path}: {data}"
PY

# A consumer receives only verification tools, project resources and untouched artifacts.
CONSUMER="$WORK/consumer"
mkdir -p "$CONSUMER/Scripts/lib" "$CONSUMER/artifacts"
cp "$DEST_WITH/Scripts/lib/"{verify-archives,assemble-bundle,verify-appintents-metadata}.sh "$CONSUMER/Scripts/lib/"
cp -R "$DEST_WITH/Resources" "$CONSUMER/"
cp "$DIST_LOCAL"/*.{zip,dmg,sha256,json} "$CONSUMER/artifacts/"
bash "$CONSUMER/Scripts/lib/verify-archives.sh" "$CONSUMER/artifacts" >"$WORK/archive-check.log" \
    || { cat "$WORK/archive-check.log"; fail "Original ZIP or DMG did not verify"; }
[[ "$(grep -c '"binaryContainsIntentSymbol": true' "$WORK/archive-check.log")" == 2 ]] \
    || fail "ZIP and DMG must both contain metadata matching the packaged executable"

# Failure paths must not repair or replace the last successful app.
mkdir -p "$WORK/fakes" "$WORK/protected/Metadata.appintents"
echo sentinel > "$WORK/protected/Metadata.appintents/keep"
ln -s "$WORK/protected" "$WORK/link"
for path in "$WORK/protected" "$WORK/link" "$DEV_APP/Contents/Resources"; do
    if bash "$HELPER" extract --package-path "$DEST_WITH" --output-dir "$path" >"$WORK/collision.log" 2>&1; then
        fail "Metadata extraction accepted an unsafe destination"
    fi
    grep -Eq 'Refusing to overwrite|real directories|Cannot modify a signed app' "$WORK/collision.log" || fail "Unexpected extraction error"
    grep -qx sentinel "$WORK/protected/Metadata.appintents/keep"
done

cat > "$WORK/fakes/xcrun" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == "--find appintentsmetadataprocessor" ]]; then exit 1; fi
exec /usr/bin/xcrun "$@"
SH
chmod +x "$WORK/fakes/xcrun"
dev_again=(bash Scripts/dev-app.sh --no-open --scratch-path "$WORK/dev-scratch" --output-dir "$DEV_OUT")
if (cd "$DEST_WITH" && PATH="$WORK/fakes:$PATH" "${dev_again[@]}") >"$WORK/no-processor.log" 2>&1; then
    fail "Missing metadata processor did not fail the build"
fi
grep -q 'appintentsmetadataprocessor not found' "$WORK/no-processor.log" || { cat "$WORK/no-processor.log"; fail "Missing processor diagnostic"; }
mv "$HELPER" "$WORK/helper"
if (cd "$DEST_WITH" && "${dev_again[@]}") >"$WORK/no-helper.log" 2>&1; then
    fail "Missing metadata helper did not fail the build"
fi
grep -q 'App Intents requires' "$WORK/no-helper.log" || fail "Missing helper diagnostic"
mv "$WORK/helper" "$HELPER"
bash "$HELPER" verify --app "$DEV_APP" --json >"$WORK/verify-preserved.json"
cmp "$WORK/verify-debug.json" "$WORK/verify-preserved.json"

# Recheck the prepared product on an isolated signer that cannot run SwiftPM or sign for real.
(cd "$DEST_WITH" && bash Scripts/release.sh --prepare-unsigned --output-dir "$WORK/prepared" --skip-tests >/dev/null)
UNSIGNED="$WORK/prepared/IntentLab-unsigned.zip"
cat > "$WORK/fakes/swift" <<'SH'
#!/usr/bin/env bash
echo "Unexpected Swift invocation" >&2
exit 97
SH
chmod +x "$WORK/fakes/swift"
prepared_check() {
    local digest
    digest="$(shasum -a 256 "$UNSIGNED" | awk '{print $1}')"
    if (cd "$DEST_WITH" && PATH="$WORK/fakes:$PATH" SIGN_IDENTITY="Developer ID Application: Synthetic" \
        NOTARY_KEYCHAIN_PROFILE=synthetic CODESIGN_BIN=/usr/bin/false NOTARYTOOL_BIN=/usr/bin/false \
        bash Scripts/release.sh --mode release --prepared-zip "$UNSIGNED" --prepared-sha256 "$digest") \
        >"$WORK/prepared.log" 2>&1; then
        fail "Unexpected success with signing disabled"
    fi
    ! grep -q 'Unexpected Swift invocation' "$WORK/prepared.log" || fail "Swift invoked on signing runner"
}
prepared_check
grep -q 'Verified Metadata.appintents' "$WORK/prepared.log" || fail "Signing job did not verify metadata"
grep -q 'Signing with identity' "$WORK/prepared.log" || fail "Valid prepared product did not reach fake signer"
zip -qd "$UNSIGNED" 'IntentLab.app/Contents/Resources/Metadata.appintents/*'
prepared_check
grep -q 'Metadata.appintents is missing' "$WORK/prepared.log" || fail "Missing prepared metadata not detected"
! grep -q 'Signing with identity' "$WORK/prepared.log" || fail "Incomplete product reached signer"

# Missing and tampered metadata are detected on separate disposable copies.
cp -R "$APP_PATH" "$WORK/Missing.app"
mv "$WORK/Missing.app/Contents/Resources/Metadata.appintents" "$WORK/removed-metadata"
if bash "$HELPER" verify --app "$WORK/Missing.app" --json >"$WORK/missing.json"; then
    fail "Missing metadata passed verification"
fi
grep -q 'appintents.metadata_missing' "$WORK/missing.json" || fail "Missing diagnostic"
# Negative metadata check on a disposable tampered copy
TAMPER_APP="$WORK/TamperedIntentLab.app"
cp -R "$APP_PATH" "$TAMPER_APP"
python3 - "$TAMPER_APP/Contents/Resources/Metadata.appintents/extract.actionsdata" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path, encoding="utf-8"))
data["actions"] = {}
json.dump(data, open(path, "w", encoding="utf-8"))
PY
if "$DEST_WITH/Scripts/lib/verify-appintents-metadata.sh" verify --app "$TAMPER_APP" --json >/dev/null 2>&1; then
    fail "Tampered Metadata.appintents should have failed verification"
fi

pass "5. Original archive metadata, prepared signing, missing tools, protected outputs, and tamper detection"

# Privacy audit (zero new permissions, sandbox-only entitlements)
AUDIT_JSON="$WORK/audit-privacy.json"
"$FACTORY" audit-privacy --path "$DEST_WITH" --app "$APP_PATH" --json > "$AUDIT_JSON"
python3 - "$AUDIT_JSON" <<'PY'
import json, sys
outer = json.load(open(sys.argv[1], encoding="utf-8"))
assert outer["status"] == "ok", outer
inner = json.loads(outer["summary"]["details"]["toolOutput"])
assert inner["status"] == "ok", inner
assert inner["entitlements"] == {"com.apple.security.app-sandbox": True}, inner["entitlements"]
assert inner["usageDescriptions"] == {}, inner["usageDescriptions"]
assert inner["appBundle"]["entitlementsMatch"] is True, inner["appBundle"]
assert inner["appBundle"]["usageDescriptionsMatch"] is True, inner["appBundle"]
assert inner["appBundle"]["signedEntitlements"] == {"com.apple.security.app-sandbox": True}, inner["appBundle"]
PY

pass "6. Privacy audit confirms zero new permissions and sandbox-only signed entitlements"

# =============================================================================================
# 3. Desktop WITHOUT integrations ([]): zero AppIntents files or imports
# =============================================================================================
CFG_NONE="$WORK/desktop-no-integrations.json"
cat > "$CFG_NONE" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Plain Desk",
  "moduleName": "PlainDesk",
  "bundleID": "dev.example.PlainDesk",
  "description": "Local text inspection without integrations.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Example Studio",
  "distribution": "direct",
  "sandbox": true,
  "preset": "desktop",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false
}
JSON

DEST_NONE="$WORK/PlainDesk"
"$FACTORY" init --config "$CFG_NONE" --destination "$DEST_NONE" >/dev/null

if find "$DEST_NONE/Sources" "$DEST_NONE/Tests" -iname '*AppIntents*' -o -iname '*AnalyzeTextIntent*' | grep -q .; then
    fail "Desktop without integrations must not contain AppIntents files"
fi
if grep -rn "import AppIntents" "$DEST_NONE/Sources" "$DEST_NONE/Tests" >/dev/null 2>&1; then
    fail "Desktop without integrations must not import AppIntents"
fi

if plutil -extract AppleFactoryAppIntents raw "$DEST_NONE/Resources/Info.plist" >/dev/null 2>&1; then
    fail "Opt-out project contains App Intents build flag"
fi
[[ ! -e "$DEST_NONE/Scripts/lib/verify-appintents-metadata.sh" ]] || fail "Opt-out project contains metadata processor helper"
SCRATCH_NONE="$WORK/scratch-none"
swift build --package-path "$DEST_NONE" --scratch-path "$SCRATCH_NONE" >/dev/null
swift test --package-path "$DEST_NONE" --scratch-path "$SCRATCH_NONE" >/dev/null

pass "7. Desktop without integrations has zero AppIntents files/imports and builds/tests cleanly"

# =============================================================================================
# 4. Negative cases: minimal and menuBar presets reject "appIntents"
# =============================================================================================
for preset in minimal menuBar; do
    BAD_CFG="$WORK/bad-${preset}-appintents.json"
    BAD_DEST="$WORK/Bad${preset}"
    cat > "$BAD_CFG" <<JSON
{
  "schemaVersion": 1,
  "displayName": "Bad Preset",
  "moduleName": "BadPreset",
  "bundleID": "dev.example.BadPreset",
  "description": "Should reject appIntents.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Example Studio",
  "distribution": "direct",
  "sandbox": true,
  "preset": "${preset}",
  "capabilities": [],
  "integrations": ["appIntents"],
  "keepScaffolding": false
}
JSON

    BAD_OUT="$WORK/bad-${preset}.json"
    if "$FACTORY" init --config "$BAD_CFG" --destination "$BAD_DEST" --json > "$BAD_OUT" 2>&1; then
        fail "Expected preset '${preset}' to reject 'appIntents'"
    fi
    [[ ! -e "$BAD_DEST" ]] || fail "Rejected preset '${preset}' must not create destination directory"
    python3 - "$BAD_OUT" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "error"
codes = [d.get("code") for d in data.get("diagnostics", [])]
assert "config.unsupported_integration" in codes, codes
PY
done

pass "8. minimal and menuBar presets cleanly reject 'appIntents' without creating files"

echo
printf '\033[1;32mAll %d A4 App Intents checks passed.\033[0m\n' "$PASS_COUNT"
