#!/usr/bin/env bash
#
# Regression and negative test suite for Wave 2 / Task B2:
#   - Single-source capability catalog (Scripts/lib/capabilities.json)
#   - Typed transactional capability manager & privacy auditor (Scripts/lib/privacy_tool.swift)
#   - Thin wrapper (Scripts/add-permission.sh)
#   - Default sandboxed Resources/Entitlements.plist & PRIVACY.md
#   - PrivacyInfo.xcprivacy validation & signed .app entitlement inspection
#
# Runs exclusively inside disposable mktemp -d workspaces. Never mutates upstream files or
# writes to the repo root's .build/ or dist/.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK_ROOT="$(mktemp -d)"
trap 'rm -rf "$WORK_ROOT"' EXIT

PASS_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '\033[1;32m[PASS]\033[0m %s\n' "$1"
}

fail() {
    printf '\033[1;31m[FAIL]\033[0m %s\n' "$1" >&2
    exit 1
}

assert_eq() {
    local actual="$1" expected="$2" label="$3"
    if [[ "$actual" != "$expected" ]]; then
        printf '  expected: [%s]\n  actual:   [%s]\n' "$expected" "$actual" >&2
        fail "$label"
    fi
}

file_sha256() {
    shasum -a 256 "$1" | awk '{print $1}'
}

new_project_fixture() {
    local name="$1"
    local dir="$WORK_ROOT/$name"
    mkdir -p "$dir/Scripts/lib" "$dir/Resources" "$dir/Sources/AppTemplate"
    cp "$ROOT/Scripts/add-permission.sh" "$dir/Scripts/"
    cp "$ROOT/Scripts/lib/privacy_tool.swift" "$dir/Scripts/lib/"
    cp "$ROOT/Scripts/lib/capabilities.json" "$dir/Scripts/lib/"
    cp "$ROOT/Scripts/lib/plist_tool.swift" "$dir/Scripts/lib/"
    cp "$ROOT/Resources/Info.plist" "$dir/Resources/"
    cp "$ROOT/Resources/Entitlements.plist" "$dir/Resources/"
    cp "$ROOT/PRIVACY.md" "$dir/"
    printf 'import Foundation\npublic struct CleanFixture: Sendable {}\n' > "$dir/Sources/AppTemplate/CleanFixture.swift"
    printf '%s' "$dir"
}

# ---------------------------------------------------------------------------
# 1. Upstream defaults & syntax checks
# ---------------------------------------------------------------------------
test_upstream_defaults() {
    bash -n "$ROOT/Scripts/add-permission.sh"
    python3 -m json.tool "$ROOT/Scripts/lib/capabilities.json" >/dev/null
    plutil -lint "$ROOT/Resources/Info.plist" "$ROOT/Resources/Entitlements.plist" >/dev/null

    # Entitlements.plist must be comment-free, sandbox=true, no network/permissioned keys.
    if grep -q '<!--' "$ROOT/Resources/Entitlements.plist"; then
        fail "Resources/Entitlements.plist must not contain XML comments"
    fi
    local sb
    sb="$(swift "$ROOT/Scripts/lib/plist_tool.swift" get "$ROOT/Resources/Entitlements.plist" com.apple.security.app-sandbox)"
    assert_eq "$sb" "true" "default Entitlements.plist enables App Sandbox"

    if swift "$ROOT/Scripts/lib/plist_tool.swift" has "$ROOT/Resources/Entitlements.plist" com.apple.security.network.client; then
        fail "default Entitlements.plist must not enable network-client"
    fi

    pass "1. Upstream defaults (syntax, comment-free sandbox=true Entitlements.plist, no networking)"
}

# ---------------------------------------------------------------------------
# 2. --list (text and --json) driven from capabilities.json
# ---------------------------------------------------------------------------
test_list_commands() {
    local fx
    fx="$(new_project_fixture "list-check")"

    local text_out
    text_out="$("$fx/Scripts/add-permission.sh" --list)"
    grep -Fq "files-read-only" <<< "$text_out" || fail "--list text missing files-read-only"
    grep -Fq "calendars-write-only" <<< "$text_out" || fail "--list text missing calendars-write-only"
    grep -Fq "calendars-full" <<< "$text_out" || fail "--list text missing calendars-full"
    grep -Fq "NSCalendarsWriteOnlyAccessUsageDescription" <<< "$text_out" || fail "--list text missing write-only calendar key"
    grep -Fq "NSRemindersFullAccessUsageDescription" <<< "$text_out" || fail "--list text missing macOS 14+ reminders key"
    grep -Fq "NSLocationUsageDescription" <<< "$text_out" || fail "--list text missing macOS location key"
    grep -Fq "com.apple.security.personal-information.photos-library" <<< "$text_out" || fail "--list text missing photos-library entitlement"

    local json_out
    json_out="$("$fx/Scripts/add-permission.sh" --list --json)"
    python3 - "$json_out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["schemaVersion"] == 1
assert data["command"] == "list"
assert data["status"] == "ok"
caps = {c["id"]: c for c in data["capabilities"]}
assert caps["files-read-only"]["conflictGroup"] == "user-selected-files"
assert caps["files-read-write"]["conflictGroup"] == "user-selected-files"
assert caps["calendars-write-only"]["infoPlistKey"] == "NSCalendarsWriteOnlyAccessUsageDescription"
assert caps["calendars-full"]["infoPlistKey"] == "NSCalendarsFullAccessUsageDescription"
assert caps["calendars-write-only"]["conflictGroup"] == "calendars"
assert caps["calendars-full"]["conflictGroup"] == "calendars"
assert caps["reminders"]["infoPlistKey"] == "NSRemindersFullAccessUsageDescription"
assert caps["location"]["infoPlistKey"] == "NSLocationUsageDescription"
assert caps["photos"]["entitlementKey"] == "com.apple.security.personal-information.photos-library"
assert caps["network-client"]["sandboxApplicability"] == "sandbox-only"
assert caps["camera"]["sandboxApplicability"] == "both"
assert "calendars" in data["legacyAliases"]
assert "calendars-write-only" in data["legacyAliases"]["calendars"]["replacements"]
assert "calendars-full" in data["legacyAliases"]["calendars"]["replacements"]
PY

    pass "2. --list text and --json catalog contract verified"
}

# ---------------------------------------------------------------------------
# 3. Camera with quotes & special chars + idempotent update
# ---------------------------------------------------------------------------
test_camera_literal_and_idempotent() {
    local fx
    fx="$(new_project_fixture "camera-literal")"

    local reason='Field Notes uses the camera to scan "receipts" & notes | C:\scans Café.'
    "$fx/Scripts/add-permission.sh" camera "$reason" >/dev/null

    local stored
    stored="$(swift "$fx/Scripts/lib/plist_tool.swift" get "$fx/Resources/Info.plist" NSCameraUsageDescription)"
    assert_eq "$stored" "$reason" "NSCameraUsageDescription preserves quotes, &, |, \\, and Unicode literally"

    local ent
    ent="$(swift "$fx/Scripts/lib/plist_tool.swift" get "$fx/Resources/Entitlements.plist" com.apple.security.device.camera)"
    assert_eq "$ent" "true" "com.apple.security.device.camera set to true"

    # Idempotent update with a second reason
    local reason2='Updated "camera" reason & barcode scan.'
    "$fx/Scripts/add-permission.sh" camera "$reason2" >/dev/null
    local stored2
    stored2="$(swift "$fx/Scripts/lib/plist_tool.swift" get "$fx/Resources/Info.plist" NSCameraUsageDescription)"
    assert_eq "$stored2" "$reason2" "idempotent re-run updates NSCameraUsageDescription"

    # Verify single entitlement key occurrence and valid plists
    local count
    count="$(grep -c "com.apple.security.device.camera" "$fx/Resources/Entitlements.plist")"
    assert_eq "$count" "1" "single entitlement key after duplicate run"
    plutil -lint "$fx/Resources/Info.plist" "$fx/Resources/Entitlements.plist" >/dev/null

    pass "3. Camera literal quotes/special chars round-trip and idempotent update"
}

# ---------------------------------------------------------------------------
# 4. Least-privilege files-read-only (no Info.plist touch)
# ---------------------------------------------------------------------------
test_files_read_only() {
    local fx
    fx="$(new_project_fixture "files-ro")"
    local info_sha_before
    info_sha_before="$(file_sha256 "$fx/Resources/Info.plist")"

    "$fx/Scripts/add-permission.sh" files-read-only >/dev/null

    local info_sha_after
    info_sha_after="$(file_sha256 "$fx/Resources/Info.plist")"
    assert_eq "$info_sha_after" "$info_sha_before" "files-read-only does not touch Info.plist"

    local ent
    ent="$(swift "$fx/Scripts/lib/plist_tool.swift" get "$fx/Resources/Entitlements.plist" com.apple.security.files.user-selected.read-only)"
    assert_eq "$ent" "true" "files-read-only sets com.apple.security.files.user-selected.read-only"

    pass "4. files-read-only adds least-privilege entitlement without modifying Info.plist"
}

# ---------------------------------------------------------------------------
# 5. Missing reason fails cleanly without touching either plist
# ---------------------------------------------------------------------------
test_missing_reason_fails_cleanly() {
    local fx
    fx="$(new_project_fixture "missing-reason")"
    local info_sha ent_sha
    info_sha="$(file_sha256 "$fx/Resources/Info.plist")"
    ent_sha="$(file_sha256 "$fx/Resources/Entitlements.plist")"

    if "$fx/Scripts/add-permission.sh" camera >/dev/null 2>&1; then
        fail "camera without reason must fail"
    fi
    if "$fx/Scripts/add-permission.sh" camera "   " >/dev/null 2>&1; then
        fail "camera with whitespace-only reason must fail"
    fi

    assert_eq "$(file_sha256 "$fx/Resources/Info.plist")" "$info_sha" "Info.plist unchanged on missing reason"
    assert_eq "$(file_sha256 "$fx/Resources/Entitlements.plist")" "$ent_sha" "Entitlements.plist unchanged on missing reason"

    pass "5. Missing or blank reason fails cleanly without modifying either plist"
}

# ---------------------------------------------------------------------------
# 6. Conflicting access levels & --replace-conflict (files + calendars + photos)
# ---------------------------------------------------------------------------
test_conflict_groups() {
    local fx
    fx="$(new_project_fixture "conflicts")"

    # User-selected files: read-only -> read-write conflicts without --replace-conflict
    "$fx/Scripts/add-permission.sh" files-read-only >/dev/null
    local ent_sha
    ent_sha="$(file_sha256 "$fx/Resources/Entitlements.plist")"
    if "$fx/Scripts/add-permission.sh" files-read-write >/dev/null 2>&1; then
        fail "files-read-write must conflict with existing files-read-only without --replace-conflict"
    fi
    assert_eq "$(file_sha256 "$fx/Resources/Entitlements.plist")" "$ent_sha" "Entitlements.plist unchanged on conflict refusal"

    "$fx/Scripts/add-permission.sh" files-read-write --replace-conflict >/dev/null
    if swift "$fx/Scripts/lib/plist_tool.swift" has "$fx/Resources/Entitlements.plist" com.apple.security.files.user-selected.read-only; then
        fail "files-read-only should be removed after --replace-conflict"
    fi
    assert_eq "$(swift "$fx/Scripts/lib/plist_tool.swift" get "$fx/Resources/Entitlements.plist" com.apple.security.files.user-selected.read-write)" "true" "files-read-write active after --replace-conflict"

    # Calendars: write-only -> full conflicts without --replace-conflict
    "$fx/Scripts/add-permission.sh" calendars-write-only "Create project deadlines in your calendar." >/dev/null
    local info_sha
    info_sha="$(file_sha256 "$fx/Resources/Info.plist")"
    if "$fx/Scripts/add-permission.sh" calendars-full "Read and update project deadlines." >/dev/null 2>&1; then
        fail "calendars-full must conflict with existing calendars-write-only without --replace-conflict"
    fi
    assert_eq "$(file_sha256 "$fx/Resources/Info.plist")" "$info_sha" "Info.plist unchanged on calendar conflict refusal"

    "$fx/Scripts/add-permission.sh" calendars-full "Read and update project deadlines." --replace-conflict >/dev/null
    if swift "$fx/Scripts/lib/plist_tool.swift" has "$fx/Resources/Info.plist" NSCalendarsWriteOnlyAccessUsageDescription; then
        fail "NSCalendarsWriteOnlyAccessUsageDescription should be removed after --replace-conflict"
    fi
    assert_eq "$(swift "$fx/Scripts/lib/plist_tool.swift" get "$fx/Resources/Info.plist" NSCalendarsFullAccessUsageDescription)" "Read and update project deadlines." "calendars-full key active after --replace-conflict"
    assert_eq "$(swift "$fx/Scripts/lib/plist_tool.swift" get "$fx/Resources/Entitlements.plist" com.apple.security.personal-information.calendars)" "true" "calendars entitlement preserved"

    pass "6. Conflict groups (user-selected-files and calendars) reject conflicts and upgrade cleanly with --replace-conflict"
}

# ---------------------------------------------------------------------------
# 7. Legacy calendars alias migration guidance
# ---------------------------------------------------------------------------
test_legacy_alias_migration() {
    local fx
    fx="$(new_project_fixture "legacy-alias")"
    local info_sha ent_sha
    info_sha="$(file_sha256 "$fx/Resources/Info.plist")"
    ent_sha="$(file_sha256 "$fx/Resources/Entitlements.plist")"

    local err_out rc=0
    err_out="$("$fx/Scripts/add-permission.sh" calendars "Sync events." 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "legacy 'calendars' slug must fail with migration hint"
    grep -Fq "calendars-write-only" <<< "$err_out" || fail "legacy hint must mention calendars-write-only"
    grep -Fq "calendars-full" <<< "$err_out" || fail "legacy hint must mention calendars-full"
    assert_eq "$(file_sha256 "$fx/Resources/Info.plist")" "$info_sha" "Info.plist unchanged on legacy alias"
    assert_eq "$(file_sha256 "$fx/Resources/Entitlements.plist")" "$ent_sha" "Entitlements.plist unchanged on legacy alias"

    # Also verify validate-capability JSON output
    local val_json val_rc=0
    val_json="$(swift "$fx/Scripts/lib/privacy_tool.swift" validate-capability --id calendars --reason "Sync events." --format json)" || val_rc=$?
    [[ "$val_rc" -ne 0 ]] || fail "validate-capability on legacy calendars must fail"
    python3 - "$val_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error"
assert any(diag["code"] == "legacy-capability-alias" for diag in d["diagnostics"])
PY

    pass "7. Legacy 'calendars' alias fails cleanly with migration guidance"
}

# ---------------------------------------------------------------------------
# 8. Unsupported profile checks (sandbox-only entitlement when sandbox=false, appstore+sandbox=false)
# ---------------------------------------------------------------------------
test_unsupported_profiles() {
    local fx
    fx="$(new_project_fixture "unsupported-profile")"

    # Set Entitlements.plist sandbox=false
    swift "$fx/Scripts/lib/plist_tool.swift" set-bool "$fx/Resources/Entitlements.plist" com.apple.security.app-sandbox false --no-comments
    local ent_sha
    ent_sha="$(file_sha256 "$fx/Resources/Entitlements.plist")"

    local out rc=0
    out="$("$fx/Scripts/add-permission.sh" files-read-only --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "files-read-only must fail when sandbox=false"
    python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error"
assert any(diag["code"] == "unsupported-profile" for diag in d["diagnostics"])
PY
    assert_eq "$(file_sha256 "$fx/Resources/Entitlements.plist")" "$ent_sha" "Entitlements.plist unchanged on unsupported profile"

    rc=0
    "$fx/Scripts/add-permission.sh" network-client --sandbox false >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || fail "network-client must fail when --sandbox false"

    rc=0
    out="$(swift "$fx/Scripts/lib/privacy_tool.swift" validate-capability --id camera --reason "Scan documents." --distribution appstore --sandbox false --format json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "appstore with sandbox=false must fail"
    python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error"
assert any(diag["code"] == "appstore-requires-sandbox" for diag in d["diagnostics"])
PY

    pass "8. Unsupported profiles (sandbox-only with sandbox=false, appstore with sandbox=false) rejected cleanly"
}

# ---------------------------------------------------------------------------
# 9. Partial write failure rollback (PRIVACY_TOOL_FAIL_ON_SECOND_WRITE=1)
# ---------------------------------------------------------------------------
test_transactional_rollback() {
    local fx
    fx="$(new_project_fixture "rollback")"
    local info_sha ent_sha
    info_sha="$(file_sha256 "$fx/Resources/Info.plist")"
    ent_sha="$(file_sha256 "$fx/Resources/Entitlements.plist")"

    local rc=0
    PRIVACY_TOOL_FAIL_ON_SECOND_WRITE=1 "$fx/Scripts/add-permission.sh" camera 'Scan "docs" & receipts.' >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || fail "PRIVACY_TOOL_FAIL_ON_SECOND_WRITE=1 must fail"

    assert_eq "$(file_sha256 "$fx/Resources/Info.plist")" "$info_sha" "Info.plist rolled back byte-for-byte after second-write failure"
    assert_eq "$(file_sha256 "$fx/Resources/Entitlements.plist")" "$ent_sha" "Entitlements.plist untouched after second-write failure"

    # Confirm no stale temp files left in Resources/
    if find "$fx/Resources" -name "*.tmp.*" | grep -q .; then
        fail "Leftover temporary files found in Resources/ after rollback"
    fi

    pass "9. Transactional rollback preserves both plists byte-for-byte on partial write failure"
}

# ---------------------------------------------------------------------------
# 10. Malformed plist & XML comment in Entitlements.plist rejected preflight
# ---------------------------------------------------------------------------
test_malformed_and_commented_plists() {
    # Case A: XML comment in Entitlements.plist
    local fx_comm
    fx_comm="$(new_project_fixture "commented-ent")"
    cat > "$fx_comm/Resources/Entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- forbidden XML comment -->
    <key>com.apple.security.app-sandbox</key>
    <true/>
</dict>
</plist>
PLIST
    local info_sha ent_sha
    info_sha="$(file_sha256 "$fx_comm/Resources/Info.plist")"
    ent_sha="$(file_sha256 "$fx_comm/Resources/Entitlements.plist")"
    if "$fx_comm/Scripts/add-permission.sh" camera "Scan documents." >/dev/null 2>&1; then
        fail "XML comment in Entitlements.plist must fail before modifying Info.plist"
    fi
    assert_eq "$(file_sha256 "$fx_comm/Resources/Info.plist")" "$info_sha" "Info.plist untouched when Entitlements.plist has XML comment"
    assert_eq "$(file_sha256 "$fx_comm/Resources/Entitlements.plist")" "$ent_sha" "Entitlements.plist untouched when commented"

    # Case B: Malformed Entitlements.plist
    local fx_badent
    fx_badent="$(new_project_fixture "malformed-ent")"
    printf '<plist><broken' > "$fx_badent/Resources/Entitlements.plist"
    info_sha="$(file_sha256 "$fx_badent/Resources/Info.plist")"
    if "$fx_badent/Scripts/add-permission.sh" camera "Scan documents." >/dev/null 2>&1; then
        fail "Malformed Entitlements.plist must fail before touching Info.plist"
    fi
    assert_eq "$(file_sha256 "$fx_badent/Resources/Info.plist")" "$info_sha" "Info.plist untouched when Entitlements.plist is malformed"

    # Case C: Malformed Info.plist
    local fx_badinfo
    fx_badinfo="$(new_project_fixture "malformed-info")"
    printf 'not a valid plist <<<' > "$fx_badinfo/Resources/Info.plist"
    ent_sha="$(file_sha256 "$fx_badinfo/Resources/Entitlements.plist")"
    if "$fx_badinfo/Scripts/add-permission.sh" files-read-only >/dev/null 2>&1; then
        fail "Malformed Info.plist must fail before touching Entitlements.plist"
    fi
    assert_eq "$(file_sha256 "$fx_badinfo/Resources/Entitlements.plist")" "$ent_sha" "Entitlements.plist untouched when Info.plist is malformed"

    pass "10. Malformed plists and XML comments in Entitlements.plist fail preflight with zero mutations"
}

# ---------------------------------------------------------------------------
# 11. Standalone execution in stripped generated app layout
# ---------------------------------------------------------------------------
test_standalone_stripped_layout() {
    local dir="$WORK_ROOT/stripped-standalone"
    mkdir -p "$dir/Scripts/lib" "$dir/Resources" "$dir/Sources/FieldNotes"
    cp "$ROOT/Scripts/add-permission.sh" "$dir/Scripts/"
    cp "$ROOT/Scripts/lib/privacy_tool.swift" "$dir/Scripts/lib/"
    cp "$ROOT/Scripts/lib/capabilities.json" "$dir/Scripts/lib/"
    cp "$ROOT/Resources/Info.plist" "$dir/Resources/"
    cp "$ROOT/Resources/Entitlements.plist" "$dir/Resources/"
    cp "$ROOT/PRIVACY.md" "$dir/"
    # Intentionally NO plist_tool.swift, NO template_ops.swift, NO setup.sh!

    "$dir/Scripts/add-permission.sh" files-read-only >/dev/null
    local audit_json
    audit_json="$(swift "$dir/Scripts/lib/privacy_tool.swift" audit --root "$dir" --format json)"
    python3 - "$audit_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "ok", d
assert d["entitlements"]["com.apple.security.files.user-selected.read-only"] is True
PY

    pass "11. add-permission.sh and privacy_tool.swift operate standalone in stripped app layout"
}

# ---------------------------------------------------------------------------
# 12. Audit tests: clean default, missing reason, PrivacyInfo.xcprivacy, source scan, signed .app
# ---------------------------------------------------------------------------
test_audit_and_privacy_manifest_and_signed_app() {
    # 12a. Clean default project passes
    local fx_clean
    fx_clean="$(new_project_fixture "audit-clean")"
    local json_clean
    json_clean="$(swift "$fx_clean/Scripts/lib/privacy_tool.swift" audit --root "$fx_clean" --format json)"
    python3 - "$json_clean" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["schemaVersion"] == 1
assert d["command"] == "audit-privacy"
assert d["status"] == "ok", d
assert d["exitCode"] == 0
assert d["sandboxEnabled"] is True
assert d["entitlements"] == {"com.apple.security.app-sandbox": True}
assert d["usageDescriptions"] == {}
assert d["privacyManifest"]["present"] is False
assert len(d["humanReviewRequired"]) >= 1
PY

    # 12b. Missing usage description fails audit
    local fx_missing_desc
    fx_missing_desc="$(new_project_fixture "audit-missing-desc")"
    swift "$fx_missing_desc/Scripts/lib/plist_tool.swift" set-bool "$fx_missing_desc/Resources/Entitlements.plist" com.apple.security.device.camera true --no-comments
    local json_missing rc=0
    json_missing="$(swift "$fx_missing_desc/Scripts/lib/privacy_tool.swift" audit --root "$fx_missing_desc" --format json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "audit must fail when camera entitlement lacks NSCameraUsageDescription"
    python3 - "$json_missing" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error"
assert any(diag["code"] == "missing-usage-description" for diag in d["diagnostics"])
PY

    # 12c. Valid PrivacyInfo.xcprivacy matching UserDefaults usage passes with humanReviewRequired
    local fx_manifest
    fx_manifest="$(new_project_fixture "audit-manifest-ok")"
    cat > "$fx_manifest/Sources/AppTemplate/Prefs.swift" <<'SWIFT'
import Foundation
struct Prefs {
    func save() {
        UserDefaults.standard.set(true, forKey: "compactMode")
    }
}
SWIFT
    cat > "$fx_manifest/Resources/PrivacyInfo.xcprivacy" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key>
    <false/>
    <key>NSPrivacyTrackingDomains</key>
    <array/>
    <key>NSPrivacyCollectedDataTypes</key>
    <array/>
    <key>NSPrivacyAccessedAPITypes</key>
    <array>
        <dict>
            <key>NSPrivacyAccessedAPIType</key>
            <string>NSPrivacyAccessedAPICategoryUserDefaults</string>
            <key>NSPrivacyAccessedAPITypeReasons</key>
            <array>
                <string>CA92.1</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST
    local json_manifest
    json_manifest="$(swift "$fx_manifest/Scripts/lib/privacy_tool.swift" audit --root "$fx_manifest" --format json)"
    python3 - "$json_manifest" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "ok", d
assert d["privacyManifest"]["present"] is True
assert d["privacyManifest"]["valid"] is True
assert d["privacyManifest"]["declaredAPICategories"] == ["NSPrivacyAccessedAPICategoryUserDefaults"]
assert "NSPrivacyAccessedAPICategoryUserDefaults" in d["privacyManifest"]["detectedAPICategories"]
assert d["privacyManifest"]["undeclaredAPICategories"] == []
assert any("human review" in item.lower() for item in d["humanReviewRequired"])
PY

    # 12d. Invalid required-reason code fails audit
    local fx_bad_code
    fx_bad_code="$(new_project_fixture "audit-bad-reason-code")"
    cat > "$fx_bad_code/Resources/PrivacyInfo.xcprivacy" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key>
    <false/>
    <key>NSPrivacyTrackingDomains</key>
    <array/>
    <key>NSPrivacyCollectedDataTypes</key>
    <array/>
    <key>NSPrivacyAccessedAPITypes</key>
    <array>
        <dict>
            <key>NSPrivacyAccessedAPIType</key>
            <string>NSPrivacyAccessedAPICategoryUserDefaults</string>
            <key>NSPrivacyAccessedAPITypeReasons</key>
            <array>
                <string>9999.1</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST
    local json_bad_code
    rc=0
    json_bad_code="$(swift "$fx_bad_code/Scripts/lib/privacy_tool.swift" audit --root "$fx_bad_code" --format json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "audit must fail on invalid required-reason code"
    python3 - "$json_bad_code" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error"
assert any(diag["code"] == "invalid-required-reason-code" for diag in d["diagnostics"])
PY

    # 12e. Undeclared UserDefaults usage in Sources/ when PrivacyInfo.xcprivacy omits UserDefaults
    local fx_undeclared
    fx_undeclared="$(new_project_fixture "audit-undeclared-api")"
    cat > "$fx_undeclared/Sources/AppTemplate/SettingsStore.swift" <<'SWIFT'
import Foundation
final class SettingsStore {
    let defaults = UserDefaults.standard
}
SWIFT
    cat > "$fx_undeclared/Resources/PrivacyInfo.xcprivacy" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key>
    <false/>
    <key>NSPrivacyTrackingDomains</key>
    <array/>
    <key>NSPrivacyCollectedDataTypes</key>
    <array/>
    <key>NSPrivacyAccessedAPITypes</key>
    <array/>
</dict>
</plist>
PLIST
    local json_undeclared
    rc=0
    json_undeclared="$(swift "$fx_undeclared/Scripts/lib/privacy_tool.swift" audit --root "$fx_undeclared" --format json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "audit must fail when UserDefaults is used in Sources/ but undeclared in PrivacyInfo.xcprivacy"
    python3 - "$json_undeclared" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error"
assert "NSPrivacyAccessedAPICategoryUserDefaults" in d["privacyManifest"]["undeclaredAPICategories"]
assert any(diag["code"] == "undeclared-required-reason-api" for diag in d["diagnostics"])
PY

    # 12f. Signed ad-hoc .app inspection (matching vs mismatched entitlements + missing manifest)
    local stub_src="$WORK_ROOT/stub.swift"
    local stub_bin="$WORK_ROOT/AppTemplateStub"
    printf 'import Foundation\nexit(0)\n' > "$stub_src"
    swiftc "$stub_src" -o "$stub_bin"

    local app_ok="$WORK_ROOT/AppTemplateOK.app"
    mkdir -p "$app_ok/Contents/MacOS" "$app_ok/Contents/Resources"
    cp "$stub_bin" "$app_ok/Contents/MacOS/AppTemplate"
    cp "$fx_manifest/Resources/Info.plist" "$app_ok/Contents/Info.plist"
    cp "$fx_manifest/Resources/PrivacyInfo.xcprivacy" "$app_ok/Contents/Resources/PrivacyInfo.xcprivacy"
    codesign --force --sign - --entitlements "$fx_manifest/Resources/Entitlements.plist" "$app_ok" >/dev/null 2>&1

    local json_app_ok
    json_app_ok="$(swift "$fx_manifest/Scripts/lib/privacy_tool.swift" audit --root "$fx_manifest" --app "$app_ok" --format json)"
    python3 - "$json_app_ok" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "ok", d
assert d["appBundle"]["entitlementsMatch"] is True
assert d["appBundle"]["usageDescriptionsMatch"] is True
assert d["appBundle"]["bundledPrivacyManifestPresent"] is True
assert d["appBundle"]["signedEntitlements"]["com.apple.security.app-sandbox"] is True
PY

    # Mismatched signed entitlements (signed with an extra network entitlement not in Resources/Entitlements.plist)
    local wrong_ent="$WORK_ROOT/WrongEntitlements.plist"
    cat > "$wrong_ent" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <key>com.apple.security.network.client</key>
    <true/>
</dict>
</plist>
PLIST
    local app_bad="$WORK_ROOT/AppTemplateBad.app"
    cp -R "$app_ok" "$app_bad"
    rm -f "$app_bad/Contents/Resources/PrivacyInfo.xcprivacy"
    codesign --force --sign - --entitlements "$wrong_ent" "$app_bad" >/dev/null 2>&1

    local json_app_bad
    rc=0
    json_app_bad="$(swift "$fx_manifest/Scripts/lib/privacy_tool.swift" audit --root "$fx_manifest" --app "$app_bad" --format json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "audit --app must fail when signed entitlements mismatch and privacy manifest is not bundled"
    python3 - "$json_app_bad" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error"
assert d["appBundle"]["entitlementsMatch"] is False
assert d["appBundle"]["bundledPrivacyManifestPresent"] is False
codes = {diag["code"] for diag in d["diagnostics"]}
assert "signed-entitlements-mismatch" in codes, codes
assert "missing-bundled-privacy-manifest" in codes, codes
PY

    pass "12. Privacy audit (clean default, missing reason, PrivacyInfo.xcprivacy, undeclared API detection, signed .app inspection)"
}

test_generation_and_disclosures() {
    local fx
    fx="$(new_project_fixture "capability-preflight")"
    mkdir -p "$fx/Templates/Presets/minimal"
    cp "$ROOT/Templates/Presets/minimal/preset.json" "$fx/Templates/Presets/minimal/"
    python3 - "$ROOT" "$WORK_ROOT" "$fx" <<'PY'
import json, pathlib, plistlib, subprocess, sys

root, work, fixture = map(pathlib.Path, sys.argv[1:])
factory = root / "Scripts/factory"
destination = work / "Generated Project"
config = work / "config.json"
base = json.loads((root / "Scripts/tests/fixtures/configs/minimal-direct-sandboxed.json").read_text())

def run(*args, failure=False):
    result = subprocess.run(args, text=True, capture_output=True)
    assert (result.returncode != 0) == failure, (args, result.stdout, result.stderr)
    return result.stdout + result.stderr if "--json" not in args else json.loads(result.stdout)

def snapshot(directory):
    return {p.relative_to(directory): p.read_bytes() for p in directory.rglob("*") if p.is_file()}

before = snapshot(fixture)
for capabilities, code in [
    (["files-read-only", "files-read-write"], "config.conflicting_capabilities"),
    (["files-read-only", {"id": "files-read-only"}], "config.duplicate_capability"),
    (["calendars"], "capability.validation_failed"),
]:
    config.write_text(json.dumps(dict(base, capabilities=capabilities)))
    for command in [
        ["validate-config"],
        ["init", "--destination", destination, "--dry-run"],
        ["init", "--destination", destination],
        ["apply-in-place", "--root", fixture],
    ]:
        error = run(factory, *command, "--config", config, "--json", failure=True)
        assert any(d["code"] == code and d["field"].startswith("capabilities[")
                   for d in error["diagnostics"]), error
        assert not destination.exists() and snapshot(fixture) == before

config.write_text(json.dumps(dict(base, capabilities=[
    {"id": "camera", "reason": "Scan documents & receipts."}, "files-read-only"
])))
helper = fixture / "Scripts/lib/privacy_tool.swift"
helper.unlink()
for code in ["capability.privacy_tool_missing", "capability.validation_unavailable"]:
    error = run(factory, "--template-root", fixture, "validate-config", "--config", config, "--json", failure=True)
    assert error["diagnostics"][0]["code"] == code, error
    helper.write_text('print("{}")\n')

for command in [["validate-config"], ["init", "--destination", destination, "--dry-run"],
                ["init", "--destination", destination]]:
    assert run(factory, *command, "--config", config, "--json")["status"] == "ok"
doc = destination / "PRIVACY.md"
policy = doc.read_text()
assert "Scan documents &amp; receipts." in policy and "files-read-only" in policy
assert "None configured" not in policy
doc.write_text("Custom introduction\n" + policy + "\nManual disclosure\n")
add = destination / "Scripts/add-permission.sh"
audit = [factory, "audit-privacy", "--path", destination]
assert run(*audit, "--json")["status"] == "ok"
run(add, "camera", "Capture a receipt.")
assert "Capture a receipt." in doc.read_text() and "Scan documents" not in doc.read_text()
run(add, "files-read-write", "--replace-conflict")
assert "files-read-write" in doc.read_text() and "files-read-only" not in doc.read_text()
run(add, "--remove", "camera")
assert "Capture a receipt." not in doc.read_text() and "camera" not in doc.read_text()
run(add, "camera", "Private fixture reason.")
assert "Private fixture reason." in doc.read_text()
run(add, "network-client")
assert "permits outgoing connections" in doc.read_text()
assert "No network entitlements" not in doc.read_text()
assert any(d["code"] == "network-entitlement-enabled" for d in run(*audit, "--json")["diagnostics"])
run(add, "--remove", "network-client")
assert "No network entitlements" in doc.read_text() and "network-client" not in doc.read_text()
assert doc.read_text().startswith("Custom introduction\n") and doc.read_text().endswith("Manual disclosure\n")
run(add, "microphone", "Record voice notes.")
run(add, "system-audio", "Record audio playback.")
run(add, "--remove", "microphone")
entitlements = plistlib.loads((destination / "Resources/Entitlements.plist").read_bytes())
assert entitlements["com.apple.security.device.audio-input"] is True
assert "system-audio" in doc.read_text() and "microphone" not in doc.read_text()

doc.write_text(doc.read_text().replace("Private fixture reason.", "Manual edit to preserve."))
before = snapshot(destination)
assert "privacy-disclosure-drift" in run(*audit, failure=True)
error = run(*audit, "--json", failure=True)
assert any(d["code"] == "privacy-disclosure-drift" for d in error["diagnostics"]), error
assert "Private fixture reason." not in json.dumps(error)
run(add, "--remove", "camera", failure=True)
assert snapshot(destination) == before
run(add, "--sync-disclosures")
assert "Private fixture reason." in doc.read_text()
assert doc.read_text().endswith("Manual disclosure\n")

manifest = destination / "Resources/PrivacyInfo.xcprivacy"
manifest.write_bytes(plistlib.dumps({"NSPrivacyTracking": "wrong-type"}))
for extra in [[], ["--privacy-manifest", manifest]]:
    error = run(*audit, *extra, "--json", failure=True)
    assert any(d["code"] == "invalid-privacy-tracking-type" for d in error["diagnostics"]), error
    assert "Private fixture reason." not in json.dumps(error)
manifest.write_bytes(plistlib.dumps({"NSPrivacyTracking": False}))
assert run(*audit, "--json")["status"] == "ok"

custom = "Older policy\n- **System permissions:** None configured\n"
doc.write_text(custom)
assert any(d["code"] == "legacy-privacy-disclosure" for d in run(*audit, "--json")["diagnostics"])
run(add, "--remove", "camera")
assert doc.read_text() == custom
doc.write_text("Our own privacy policy.\n")
assert run(*audit, "--json")["status"] == "ok"
PY
    pass "13. Capability set preflight, generated disclosures, shared entitlements and semantic audit"
}

test_upstream_defaults
test_list_commands
test_camera_literal_and_idempotent
test_files_read_only
test_missing_reason_fails_cleanly
test_conflict_groups
test_legacy_alias_migration
test_unsupported_profiles
test_transactional_rollback
test_malformed_and_commented_plists
test_standalone_stripped_layout
test_audit_and_privacy_manifest_and_signed_app
test_generation_and_disclosures

printf '\n\033[1;32mALL B2 CAPABILITY & PRIVACY TESTS PASSED (%d/%d).\033[0m\n' "$PASS_COUNT" "$PASS_COUNT"
