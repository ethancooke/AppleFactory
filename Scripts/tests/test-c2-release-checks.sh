#!/usr/bin/env bash
#
# Verification & failure-matrix test suite for Wave 2 · C2 (Bundled development and release checks).
# Runs entirely inside disposable mktemp directories using local fakes — never uses real signing
# credentials and never writes to the upstream .build/ or dist/ directories.
#
set -euo pipefail
unset SIGN_IDENTITY NOTARY_APPLE_ID NOTARY_TEAM_ID NOTARY_PASSWORD NOTARY_KEYCHAIN_PROFILE
unset RELEASE_MODE DISTRIBUTION DIST_DIR VERSION BUILD PRIVACY_MANIFEST

UPSTREAM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$UPSTREAM_ROOT/Scripts/tests/lib-assertions.sh"
TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
TMP_ROOT="$(mktemp -d "$TMP_BASE/applefactory-c2-tests.XXXXXX")"

cleanup() {
    local rc=$?
    rm -rf "$TMP_ROOT"
    exit "$rc"
}
trap cleanup EXIT

PASS_COUNT=0
FAIL_COUNT=0

log() { printf '\033[1;34m[C2]\033[0m %s\n' "$*"; }
pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf '\033[1;32mPASS:\033[0m %s\n' "$*"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf '\033[1;31mFAIL:\033[0m %s\n' "$*" >&2; exit 1; }

copy_upstream_fixture() {
    local dest="$1"
    copy_template_fixture "$UPSTREAM_ROOT" "$dest" || return 1
}

write_sandboxed_entitlements() {
    local target="$1"
    cat > "$target" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
</dict>
</plist>
EOF
}

write_valid_privacy_manifest() {
    local target="$1"
    cat > "$target" <<'EOF'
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
EOF
}

# =============================================================================================
# Build local fake signing/notarization/stapler/Gatekeeper tools in $TMP_ROOT/fakes
# =============================================================================================
FAKES_DIR="$TMP_ROOT/fakes"
mkdir -p "$FAKES_DIR"

cat > "$FAKES_DIR/fake-codesign" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${NOTARY_PASSWORD:-}" || -n "${NOTARY_APPLE_ID:-}" ]]; then
    echo "Notary credentials leaked to codesign" >&2
    exit 91
fi
if [[ "${FAKE_CODESIGN_FAIL:-0}" == "1" ]]; then
    echo "fake-codesign: simulated signing failure" >&2
    exit 1
fi

args=()
expect_sign_arg=0
rewritten_to_adhoc=0
for arg in "$@"; do
    if [[ "$expect_sign_arg" == "1" ]]; then
        if [[ "$arg" == "Developer ID Application:"* ]]; then
            args+=("-")
            rewritten_to_adhoc=1
        else
            args+=("$arg")
        fi
        expect_sign_arg=0
        continue
    fi
    case "$arg" in
        --sign|-s)
            args+=("$arg")
            expect_sign_arg=1
            ;;
        --timestamp)
            # Strip --timestamp when rewriting a fake Developer ID identity to ad-hoc signing.
            ;;
        *)
            args+=("$arg")
            ;;
    esac
done

exec /usr/bin/codesign "${args[@]}"
EOF
chmod +x "$FAKES_DIR/fake-codesign"

cat > "$FAKES_DIR/fake-notarytool" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mode="${FAKE_NOTARY_MODE:-accepted}"
case "$mode" in
    accepted)
        printf '{"id":"00000000-1111-2222-3333-444444444444","message":"Successfully uploaded file","status":"Accepted"}\n'
        exit 0
        ;;
    invalid_exit0)
        printf '{"id":"00000000-1111-2222-3333-555555555555","message":"Package Invalid","status":"Invalid"}\n'
        exit 0
        ;;
    rejected_exit0)
        printf '{"id":"00000000-1111-2222-3333-666666666666","message":"Rejected","status":"Rejected"}\n'
        exit 0
        ;;
    exit_error)
        echo "fake-notarytool: simulated network/auth error" >&2
        exit 69
        ;;
    *)
        echo "fake-notarytool: unknown mode $mode" >&2
        exit 2
        ;;
esac
EOF
chmod +x "$FAKES_DIR/fake-notarytool"

cat > "$FAKES_DIR/fake-stapler" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
subcmd="${1:-}"
if [[ -n "${FAKE_STAPLER_FAIL_SUBCMD:-}" && "$subcmd" == "$FAKE_STAPLER_FAIL_SUBCMD" ]]; then
    echo "fake-stapler: simulated failure on '$subcmd'" >&2
    exit 65
fi
echo "fake-stapler: $subcmd OK for ${2:-<unknown>}"
exit 0
EOF
chmod +x "$FAKES_DIR/fake-stapler"

cat > "$FAKES_DIR/fake-spctl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${FAKE_SPCTL_FAIL:-0}" == "1" ]]; then
    echo "fake-spctl: rejected (simulated Gatekeeper failure)" >&2
    exit 3
fi
echo "fake-spctl: accepted, source=Notarized Developer ID (simulated)"
exit 0
EOF
chmod +x "$FAKES_DIR/fake-spctl"

# =============================================================================================
# Test 1: Bundled debug launcher (Scripts/dev-app.sh --no-open)
# =============================================================================================
log "Test 1: Setting up fixture-dev-app with sandbox entitlements, PrivacyInfo.xcprivacy, and seeded test bundle"
FIX1="$TMP_ROOT/fixture-dev-app"
copy_upstream_fixture "$FIX1"
plutil -insert AppleFactoryDistribution -string appstore "$FIX1/Resources/Info.plist"
plutil -insert AppleFactorySandbox -bool true "$FIX1/Resources/Info.plist"

write_sandboxed_entitlements "$FIX1/Resources/Entitlements.plist"
write_valid_privacy_manifest "$FIX1/Resources/PrivacyInfo.xcprivacy"

mkdir -p "$FIX1/Tests/AppTemplateCoreTests/Fixtures"
printf 'DEV_TEST_ONLY\n' > "$FIX1/Tests/AppTemplateCoreTests/Fixtures/dev-only.txt"
python3 - "$FIX1/Package.swift" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text()
text = text.replace(
    'name: "AppTemplateCoreTests",\n            dependencies: ["AppTemplateCore"],',
    'name: "AppTemplateCoreTests",\n            dependencies: ["AppTemplateCore"],\n            resources: [.copy("Fixtures")],'
)
p.write_text(text)
PY

DEV_SCRATCH="$TMP_ROOT/dev-scratch"
DEV_OUT="$TMP_ROOT/dev-app-out"

(
    cd "$FIX1"
    swift test --scratch-path "$DEV_SCRATCH" >/dev/null
)

DEV_JSON="$(cd "$FIX1" && bash Scripts/dev-app.sh \
    --no-open \
    --scratch-path "$DEV_SCRATCH" \
    --output-dir "$DEV_OUT" \
    --json)"

python3 - "$DEV_JSON" "$DEV_OUT/AppTemplate.app" <<'PY'
import json, os, sys
data = json.loads(sys.argv[1])
expected_app = os.path.abspath(sys.argv[2])
assert data["status"] == "ok", data
assert data["mode"] == "dev-app", data
assert data["profile"] == "appstore", data
assert data["publishable"] is False, data
assert data["signed"] == "ad-hoc", data
assert data["sandbox"] is True, data
assert data["privacyManifestIncluded"] is True, data
assert data["architecture"] == "arm64", data
assert data["opened"] is False, data
assert data["appPath"] == expected_app, (data["appPath"], expected_app)
PY

DEV_APP="$DEV_OUT/AppTemplate.app"
[[ -d "$DEV_APP" ]] || fail "Expected dev app bundle at $DEV_APP"
[[ ! -e "$FIX1/dist" ]] || fail "dev-app.sh must not create or touch dist/"
[[ -f "$DEV_APP/Contents/Resources/PrivacyInfo.xcprivacy" ]] || fail "PrivacyInfo.xcprivacy missing in dev app"
plutil -lint "$DEV_APP/Contents/Resources/PrivacyInfo.xcprivacy" >/dev/null
if find "$DEV_APP" -name '*Tests.bundle' | grep -q .; then
    fail "Test bundle leaked into dev-app bundle"
fi

pass "Test 1a: Scripts/dev-app.sh --no-open built, signed, verified sandbox + PrivacyInfo.xcprivacy + arm64 with zero test bundles"

# A successful receipt and signed app must survive semantic audit failures.
DEV_RECEIPT_SHA="$(file_sha256 "$DEV_OUT/.applefactory-artifacts.json")"
BAD_MANIFEST="$TMP_ROOT/bad.xcprivacy"
write_valid_privacy_manifest "$BAD_MANIFEST"
plutil -replace NSPrivacyTracking -string wrong-type "$BAD_MANIFEST"
for input in default explicit missing; do
    write_valid_privacy_manifest "$FIX1/Resources/PrivacyInfo.xcprivacy"
    path=""
    case "$input" in
        default) cp "$BAD_MANIFEST" "$FIX1/Resources/PrivacyInfo.xcprivacy" ;;
        explicit) path="$BAD_MANIFEST" ;;
        missing) path="$TMP_ROOT/no-such-manifest" ;;
    esac
    if (cd "$FIX1" && PRIVACY_MANIFEST="$path" CODESIGN_BIN=/usr/bin/false bash Scripts/dev-app.sh \
        --no-open --scratch-path "$DEV_SCRATCH" --output-dir "$DEV_OUT") >"$TMP_ROOT/audit.log" 2>&1; then
        fail "Unexpected success with $input invalid manifest"
    fi
    if [[ "$input" == missing ]]; then
        grep -q 'Privacy manifest not found' "$TMP_ROOT/audit.log" || fail "Missing manifest not diagnosed"
    else
        grep -q 'invalid-privacy-tracking-type' "$TMP_ROOT/audit.log" || fail "Semantic audit not reached for $input"
    fi
    ! grep -q 'Signing with identity' "$TMP_ROOT/audit.log" || fail "Signed an unaudited bundle"
    assert_file_unchanged "$DEV_OUT/.applefactory-artifacts.json" "$DEV_RECEIPT_SHA"
    codesign --verify --strict "$DEV_APP"
done
write_valid_privacy_manifest "$FIX1/Resources/PrivacyInfo.xcprivacy"
if (cd "$FIX1" && PRIVACY_MANIFEST="$BAD_MANIFEST" CODESIGN_BIN=/usr/bin/false \
    bash Scripts/release.sh --mode local --skip-tests) >"$TMP_ROOT/audit.log" 2>&1; then
    fail "Local release embedded a malformed explicit privacy manifest"
fi
grep -q 'invalid-privacy-tracking-type' "$TMP_ROOT/audit.log" || fail "Release skipped semantic privacy audit"
[[ ! -e "$FIX1/dist" ]] || fail "Failed release changed output"
# A zero exit code alone is insufficient. Never echo usage descriptions or raw tool stderr.
mkdir "$TMP_ROOT/fake-audit"
cat > "$TMP_ROOT/fake-audit/swift" <<'SH'
#!/usr/bin/env bash
echo synthetic-private-text >&2
echo '{"schemaVersion":1,"command":"audit-privacy","status":"error","exitCode":0,"usageDescriptions":{"camera":"synthetic-private-text"},"privacyManifest":{"present":false},"diagnostics":[{"severity":"error","code":"invalid-privacy-tracking-type"}]}'
SH
chmod +x "$TMP_ROOT/fake-audit/swift"
if (source "$FIX1/Scripts/lib/assemble-bundle.sh"; PATH="$TMP_ROOT/fake-audit:$PATH" ab_audit_privacy "$FIX1" "") \
    >"$TMP_ROOT/zero.log" 2>&1; then
    fail "Accepted a false-success privacy audit"
fi
grep -q 'invalid-privacy-tracking-type' "$TMP_ROOT/zero.log" || fail "Missing privacy diagnostic code"
! grep -q 'synthetic-private-text' "$TMP_ROOT/zero.log" || fail "Exposed private audit details"

pass "Semantic default and explicit privacy validation runs before signing"

profile_failure() {
    local pattern="$1"
    shift
    if (cd "$FIX1" && "$@") >"$TMP_ROOT/profile.log" 2>&1; then
        fail "Unexpected success: $*"
    fi
    grep -q "$pattern" "$TMP_ROOT/profile.log" || fail "Missing profile error $pattern in $*"
    ! grep -q 'Building ' "$TMP_ROOT/profile.log" || fail "Profile mismatch reached build: $*"
}
profile_failure 'conflicts with' bash Scripts/dev-app.sh --profile direct
profile_failure 'conflicts with' bash Scripts/release.sh --mode local --distribution direct
profile_failure 'App Store builds' bash Scripts/release.sh --mode release
plutil -remove AppleFactorySandbox "$FIX1/Resources/Info.plist"
profile_failure 'AppleFactorySandbox' bash Scripts/dev-app.sh
plutil -insert AppleFactorySandbox -bool true "$FIX1/Resources/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :com.apple.security.app-sandbox' "$FIX1/Resources/Entitlements.plist"
profile_failure 'Sandbox entitlement differs' bash Scripts/release.sh --mode local
profile_failure 'Sandbox entitlement differs' bash Scripts/dev-app.sh
write_sandboxed_entitlements "$FIX1/Resources/Entitlements.plist"
pass "Persisted distribution and sandbox checks reject contradictory or incomplete settings"

# Negative test 1b: malformed PrivacyInfo.xcprivacy must fail dev-app.sh
printf '<plist><broken' > "$FIX1/Resources/PrivacyInfo.xcprivacy"
set +e
BAD_MANIFEST_OUT="$(cd "$FIX1" && bash Scripts/dev-app.sh --no-open --scratch-path "$DEV_SCRATCH" --output-dir "$DEV_OUT" 2>&1)"
BAD_MANIFEST_RC=$?
set -e
[[ "$BAD_MANIFEST_RC" -ne 0 ]] || fail "Expected dev-app.sh to fail on malformed PrivacyInfo.xcprivacy: $BAD_MANIFEST_OUT"

# Negative test 1c: --profile appstore with sandbox disabled must fail verification
write_valid_privacy_manifest "$FIX1/Resources/PrivacyInfo.xcprivacy"
cat > "$FIX1/Resources/Entitlements.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
</dict>
</plist>
EOF
set +e
BAD_PROFILE_OUT="$(cd "$FIX1" && bash Scripts/dev-app.sh --no-open --scratch-path "$DEV_SCRATCH" --output-dir "$DEV_OUT" --profile appstore 2>&1)"
BAD_PROFILE_RC=$?
set -e
[[ "$BAD_PROFILE_RC" -ne 0 ]] || fail "Expected dev-app.sh --profile appstore to fail without app-sandbox=true: $BAD_PROFILE_OUT"

pass "Test 1b-c: dev-app.sh rejects malformed PrivacyInfo.xcprivacy and unsandboxed appstore profile"

# =============================================================================================
# Test 2 & Test 3: Local ad-hoc release (dist/local/) + clean consumer verification
# =============================================================================================
log "Test 2: Setting up fixture-local-release"
FIX2="$TMP_ROOT/fixture-local-release"
copy_upstream_fixture "$FIX2"
plutil -insert AppleFactoryDistribution -string appstore "$FIX2/Resources/Info.plist"
plutil -insert AppleFactorySandbox -bool true "$FIX2/Resources/Info.plist"
write_sandboxed_entitlements "$FIX2/Resources/Entitlements.plist"
write_valid_privacy_manifest "$FIX2/Resources/PrivacyInfo.xcprivacy"

(
    cd "$FIX2"
    SIGN_IDENTITY="Developer ID Application: Must be ignored" VERSION="1.4.0" BUILD="77" \
        PRIVACY_MANIFEST="$FIX2/Resources/PrivacyInfo.xcprivacy" bash Scripts/release.sh --skip-tests >/dev/null
)

[[ -d "$FIX2/dist/local" ]] || fail "Expected dist/local directory"
[[ ! -e "$FIX2/dist/release" ]] || fail "Local mode must never create dist/release/"
[[ -f "$FIX2/dist/local/build-metadata.json" ]] || fail "Missing dist/local/build-metadata.json"
[[ -f "$FIX2/dist/local/AppTemplate-1.4.0.zip" ]] || fail "Missing local ZIP"
[[ -f "$FIX2/dist/local/AppTemplate-1.4.0.zip.sha256" ]] || fail "Missing local ZIP sha256"
[[ -f "$FIX2/dist/local/AppTemplate-1.4.0.dmg" ]] || fail "Missing local DMG"
[[ -f "$FIX2/dist/local/AppTemplate-1.4.0.dmg.sha256" ]] || fail "Missing local DMG sha256"

python3 - "$FIX2/dist/local/build-metadata.json" <<'PY'
import json, sys
meta = json.load(open(sys.argv[1], "r", encoding="utf-8"))
assert meta["mode"] == "local", meta
assert meta["distribution"] == "appstore", meta
assert meta["publishable"] is False, meta
assert meta["signed"] == "ad-hoc", meta
assert meta["notarized"] is False, meta
assert meta["sandbox"] is True, meta
assert meta["privacyManifestIncluded"] is True, meta
assert meta["architecture"] == "arm64", meta
assert meta["version"] == "1.4.0", meta
assert meta["build"] == "77", meta
PY

pass "Test 2: Scripts/release.sh --mode local wrote dist/local/ with publishable=false and never touched dist/release/"

log "Test 3: Clean artifact-consumer verification without producer source or build tree"
CONSUMER_DIR="$TMP_ROOT/clean-consumer"
mkdir -p "$CONSUMER_DIR/bundle" "$CONSUMER_DIR/extracted" "$CONSUMER_DIR/meta"
cp "$FIX2/dist/local/AppTemplate-1.4.0.zip" "$CONSUMER_DIR/bundle/"
cp "$FIX2/dist/local/AppTemplate-1.4.0.zip.sha256" "$CONSUMER_DIR/bundle/"
cp "$FIX2/dist/local/build-metadata.json" "$CONSUMER_DIR/bundle/"
cp "$FIX2/Resources/Info.plist" "$CONSUMER_DIR/meta/"
cp "$FIX2/Resources/Entitlements.plist" "$CONSUMER_DIR/meta/"
cp "$FIX2/Resources/PrivacyInfo.xcprivacy" "$CONSUMER_DIR/meta/"
cp "$FIX2/Scripts/lib/assemble-bundle.sh" "$CONSUMER_DIR/meta/"

# Hide producer entirely so consumer cannot depend on any producer path or .build tree.
mv "$FIX2" "$FIX2.hidden"

(
    cd "$CONSUMER_DIR/bundle"
    shasum -a 256 -c "AppTemplate-1.4.0.zip.sha256" >/dev/null
)
ditto -x -k "$CONSUMER_DIR/bundle/AppTemplate-1.4.0.zip" "$CONSUMER_DIR/extracted"

(
    source "$CONSUMER_DIR/meta/assemble-bundle.sh"
    ab_verify_signed_bundle \
        --app "$CONSUMER_DIR/extracted/AppTemplate.app" \
        --executable "AppTemplate" \
        --source-info-plist "$CONSUMER_DIR/meta/Info.plist" \
        --entitlements "$CONSUMER_DIR/meta/Entitlements.plist" \
        --version "1.4.0" \
        --build "77" \
        --profile "appstore" \
        --expected-sandbox "true" >/dev/null
)

pass "Test 3: Clean artifact-consumer verified checksum, codesign, arm64, entitlements, Info.plist, and PrivacyInfo.xcprivacy without producer tree"

# =============================================================================================
# Test 4: Distributable release failure matrix & happy path (local fakes only)
# =============================================================================================
log "Test 4: Setting up fixture-distributable-matrix"
FIX4="$TMP_ROOT/fixture-distributable-matrix"
copy_upstream_fixture "$FIX4"
write_sandboxed_entitlements "$FIX4/Resources/Entitlements.plist"
write_valid_privacy_manifest "$FIX4/Resources/PrivacyInfo.xcprivacy"

mkdir -p "$FIX4/dist/release"
printf 'keep-prior-release\n' > "$FIX4/dist/release/prior-release.txt"

assert_prior_release_preserved() {
    local label="$1"
    [[ -f "$FIX4/dist/release/prior-release.txt" ]] || fail "$label: prior dist/release/prior-release.txt was lost!"
    [[ "$(cat "$FIX4/dist/release/prior-release.txt")" == "keep-prior-release" ]] || fail "$label: prior-release.txt content changed!"
    if find "$FIX4/dist" -maxdepth 1 \( -name '.release-staging.*' -o -name '.release-backup.*' \) | grep -q .; then
        fail "$label: leftover staging/backup directory in dist/"
    fi
}

run_release_expect_fail() {
    local label="$1"
    local expected_pattern="$2"
    shift 2
    set +e
    local out
    out="$(cd "$FIX4" && env "$@" 2>&1)"
    local rc=$?
    set -e
    if [[ "$rc" -eq 0 ]]; then
        fail "$label: unexpectedly exited 0: $out"
    fi
    if [[ -n "$expected_pattern" ]] && ! printf '%s\n' "$out" | grep -Eiq "$expected_pattern"; then
        fail "$label: error output did not match '$expected_pattern': $out"
    fi
    assert_prior_release_preserved "$label"
}

FAKE_IDENTITY="Developer ID Application: Synthetic Test (TEAM123456)"
COMMON_FAKES=(
    "CODESIGN_BIN=$FAKES_DIR/fake-codesign"
    "NOTARYTOOL_BIN=$FAKES_DIR/fake-notarytool"
    "STAPLER_BIN=$FAKES_DIR/fake-stapler"
    "SPCTL_BIN=$FAKES_DIR/fake-spctl"
)
COMMON_CREDS=(
    "SIGN_IDENTITY=$FAKE_IDENTITY"
    "NOTARY_APPLE_ID=dev@example.com"
    "NOTARY_TEAM_ID=TEAM123456"
    "NOTARY_PASSWORD=synthetic-app-pw"
)

# 4a: Missing SIGN_IDENTITY / SIGN_IDENTITY="-"
run_release_expect_fail "4a missing SIGN_IDENTITY" "Developer ID Application" \
    SIGN_IDENTITY="-" bash Scripts/release.sh --mode release --skip-tests

# 4b: Wrong identity prefix
run_release_expect_fail "4b non-Developer-ID identity" "Developer ID Application" \
    SIGN_IDENTITY="Apple Development: Test (TEAM123456)" NOTARY_KEYCHAIN_PROFILE="synthetic" \
    bash Scripts/release.sh --mode release --skip-tests

# 4c: Missing notarization credentials
run_release_expect_fail "4c missing notary creds" "notarization credentials" \
    SIGN_IDENTITY="$FAKE_IDENTITY" bash Scripts/release.sh --mode release --skip-tests

# 4d: Incomplete notarization credentials (missing NOTARY_PASSWORD)
run_release_expect_fail "4d incomplete notary creds" "notarization credentials" \
    SIGN_IDENTITY="$FAKE_IDENTITY" NOTARY_APPLE_ID="dev@example.com" NOTARY_TEAM_ID="TEAM123456" \
    bash Scripts/release.sh --mode release --skip-tests

# 4e: App Store distribution with --mode release
run_release_expect_fail "4e appstore in release mode" "Xcode|App Store" \
    "${COMMON_CREDS[@]}" bash Scripts/release.sh --mode release --distribution appstore --skip-tests

pass "Test 4a-e: Preflight rejected missing/wrong identity, missing/incomplete notary creds, and appstore release mode"

# Build once with no credentials, then hide package inputs and fail on any Swift invocation.
UNSIGNED="$TMP_ROOT/unsigned/AppTemplate-unsigned.zip"
(
    cd "$FIX4"
    env "${COMMON_FAKES[@]}" FAKE_CODESIGN_FAIL=1 VERSION=2.0.0 BUILD=101 \
        bash Scripts/release.sh --prepare-unsigned --output-dir "$TMP_ROOT/unsigned" --skip-tests
)
DIGEST="$(file_sha256 "$UNSIGNED")"
mv "$FIX4/Package.swift" "$FIX4/Package.swift.hidden"
cat > "$FAKES_DIR/swift" <<'SH'
#!/usr/bin/env bash
echo 'Unexpected Swift in signing job' >&2
exit 93
SH
chmod +x "$FAKES_DIR/swift"
COMMON_FAKES+=("PATH=$FAKES_DIR:$PATH" "VERSION=2.0.0" "BUILD=101")
PREPARED=(bash Scripts/release.sh --mode release --prepared-zip "$UNSIGNED" --prepared-sha256 "$DIGEST")
run_release_expect_fail "checksum mismatch" "checksum mismatch" \
    "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_CODESIGN_FAIL=1 \
    bash Scripts/release.sh --mode release --prepared-zip "$UNSIGNED" --prepared-sha256 "$(printf '%064d' 0)"
run_release_expect_fail "version mismatch" "Info.plist differs" \
    "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_CODESIGN_FAIL=1 VERSION=2.1.0 "${PREPARED[@]}"
pass "Signing verifies unsigned archive digest and release inputs before invoking codesign"

# 4f: Fake codesign failure
run_release_expect_fail "4f fake codesign failure" "simulated signing failure" \
    "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_CODESIGN_FAIL=1 \
    "${PREPARED[@]}"

# 4g: Fake notarytool returning status=Invalid with exit code 0
run_release_expect_fail "4g rejected notarization (exit 0)" "NOT accepted|Invalid" \
    "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_NOTARY_MODE=invalid_exit0 \
    "${PREPARED[@]}"

# 4h: Fake stapler validate failure
run_release_expect_fail "4h stapler validate failure" "simulated failure on 'validate'" \
    "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_NOTARY_MODE=accepted FAKE_STAPLER_FAIL_SUBCMD=validate \
    "${PREPARED[@]}"

# 4i: Fake spctl Gatekeeper assessment failure
run_release_expect_fail "4i spctl assessment failure" "Gatekeeper failure|rejected" \
    "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_NOTARY_MODE=accepted FAKE_SPCTL_FAIL=1 \
    "${PREPARED[@]}"

pass "Test 4f-i: Failed signing, Invalid notarization (exit 0), stapler validate failure, and spctl failure all aborted and preserved prior dist/release/"

# 4j: Verify zero dist/release directory is created on failure when none existed before
rm -rf "$FIX4/dist"
set +e
ZERO_OUT="$(cd "$FIX4" && env "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_NOTARY_MODE=invalid_exit0 \
    "${PREPARED[@]}" 2>&1)"
ZERO_RC=$?
set -e
[[ "$ZERO_RC" -ne 0 ]] || fail "4j: Expected failure on invalid_exit0"
[[ ! -e "$FIX4/dist/release" ]] || fail "4j: Failing release must not create dist/release/"

pass "Test 4j: Failing release with no prior dist/release creates zero release artifacts"

# 4k: Happy path with local fakes
(
    cd "$FIX4"
    env "${COMMON_FAKES[@]}" "${COMMON_CREDS[@]}" FAKE_NOTARY_MODE=accepted \
        VERSION="2.0.0" BUILD="101" \
        "${PREPARED[@]}" >/dev/null
)

REL_DIR="$FIX4/dist/release"
[[ -d "$REL_DIR/AppTemplate.app" ]] || fail "4k: Missing dist/release/AppTemplate.app"
[[ -f "$REL_DIR/AppTemplate-2.0.0.dmg" && -f "$REL_DIR/AppTemplate-2.0.0.dmg.sha256" ]] || fail "4k: Missing release DMG or checksum"
[[ -f "$REL_DIR/AppTemplate-2.0.0.zip" && -f "$REL_DIR/AppTemplate-2.0.0.zip.sha256" ]] || fail "4k: Missing release ZIP or checksum"
[[ -f "$REL_DIR/build-metadata.json" ]] || fail "4k: Missing dist/release/build-metadata.json"
[[ ! -e "$FIX4/dist/local" ]] || fail "4k: Release mode must not touch dist/local/"

python3 - "$REL_DIR/build-metadata.json" <<'PY'
import json, sys
meta = json.load(open(sys.argv[1], "r", encoding="utf-8"))
assert meta["mode"] == "distributable", meta
assert meta["publishable"] is True, meta
assert meta["signed"] == "developer-id", meta
assert meta["notarized"] is True, meta
assert meta["stapled"] is True, meta
assert meta["gatekeeperAssessed"] is True, meta
assert meta["sandbox"] is True, meta
assert meta["privacyManifestIncluded"] is True, meta
assert meta["architecture"] == "arm64", meta
assert meta["version"] == "2.0.0", meta
assert meta["build"] == "101", meta
PY

(
    cd "$REL_DIR"
    shasum -a 256 -c "AppTemplate-2.0.0.dmg.sha256" >/dev/null
    shasum -a 256 -c "AppTemplate-2.0.0.zip.sha256" >/dev/null
)

pass "Test 4k: Distributable release happy path (with local fakes) produced verified dist/release/ with publishable=true"

# =============================================================================================
# Test 5: Workflow YAML, SHA-pinning, least-privilege permissions, bash -n, check-updates.sh
# =============================================================================================
log "Test 5: Validating workflows, Dependabot, shell scripts, and check-updates.sh"

ruby -e '
require "yaml"
%w[
  .github/workflows/build.yml
  .github/workflows/release.yml
  .github/dependabot.yml
].each do |path|
  full = File.join(ARGV[0], path)
  parsed = YAML.load_file(full)
  raise "Empty YAML: #{path}" unless parsed.is_a?(Hash)
end
' "$UPSTREAM_ROOT"

python3 - "$UPSTREAM_ROOT/.github/workflows/build.yml" "$UPSTREAM_ROOT/.github/workflows/release.yml" <<'PY'
import pathlib, re, sys

sha_pin_re = re.compile(r'^\s*(?:-\s*)?uses:\s*[^\s@#]+/[^\s@#]+@[0-9a-f]{40}\s+#\s*v[0-9]+(?:\.[0-9]+)*\s*$')
any_uses_re = re.compile(r'^\s*(?:-\s*)?uses:\s*')

for wf_path in sys.argv[1:]:
    text = pathlib.Path(wf_path).read_text(encoding="utf-8")
    uses_lines = [line for line in text.splitlines() if any_uses_re.match(line)]
    assert uses_lines, f"No uses: lines found in {wf_path}"
    for line in uses_lines:
        assert sha_pin_re.match(line), f"Action is not pinned to 40-char commit SHA with version comment in {wf_path}: {line!r}"
PY

ruby -e '
require "yaml"
build_wf = YAML.load_file(File.join(ARGV[0], ".github/workflows/build.yml"))
release_wf = YAML.load_file(File.join(ARGV[0], ".github/workflows/release.yml"))

raise "build.yml top permissions must be contents: read" unless build_wf["permissions"] == {"contents" => "read"}
raise "build.yml must define verify-portable-bundle job" unless build_wf["jobs"].key?("verify-portable-bundle")
raise "verify-portable-bundle must need build-test" unless build_wf["jobs"]["verify-portable-bundle"]["needs"] == "build-test"

raise "release.yml top permissions must be contents: read" unless release_wf["permissions"] == {"contents" => "read"}
jobs = release_wf["jobs"]
raise "release.yml must separate build-and-test, sign-notarize-package, publish-draft-release" unless %w[build-and-test sign-notarize-package publish-draft-release].all? { |j| jobs.key?(j) }
raise "build-and-test must have contents: read" unless jobs["build-and-test"]["permissions"] == {"contents" => "read"}
raise "sign-notarize-package must have contents: read" unless jobs["sign-notarize-package"]["permissions"] == {"contents" => "read"}
raise "publish-draft-release must have contents: write" unless jobs["publish-draft-release"]["permissions"] == {"contents" => "write"}

build_yaml_text = jobs["build-and-test"].to_s
secret_reference = /\$\{\{[^}]*\bsecrets\s*(?:\.|\[)/i
raise "build-and-test must not reference secrets" if build_yaml_text.match?(secret_reference)

sign_steps = jobs["sign-notarize-package"]["steps"]
raise "missing unsigned build" unless build_yaml_text.include?("--prepare-unsigned")
raise "SwiftPM in signing job" if sign_steps.to_s.match?(/swift (build|test|package)/)
verify = sign_steps.index { |s| s["run"].to_s.include?("archive digest mismatch") }
cert = sign_steps.index { |s| s.to_s.include?("secrets.MACOS_CERT") }
notary = sign_steps.index { |s| s.to_s.include?("secrets.NOTARY_PASSWORD") }
package = sign_steps.index { |s| s["run"].to_s.include?("--prepared-zip") }
raise "invalid signing order" unless verify < cert && cert < notary && notary < package
raise "raw secrets in packaging" if sign_steps[package].to_s.match?(secret_reference)
sign_steps.each_with_index do |step, index|
  next if [cert, notary].include?(index)
  raise "secrets outside keychain setup" if step.to_s.match?(secret_reference)
end
raise "missing digest verification" unless sign_steps[package]["run"].include?("--prepared-sha256")
cleanup_step = sign_steps.find { |s| s["if"].to_s.include?("always()") && s["run"].to_s.include?("security delete-keychain") }
raise "sign-notarize-package missing if: always() keychain cleanup step" unless cleanup_step
' "$UPSTREAM_ROOT"

for script in lib/assemble-bundle.sh dev-app.sh release.sh check-updates.sh tests/test-c2-release-checks.sh; do
    bash -n "$UPSTREAM_ROOT/Scripts/$script"
done

CHECK_OUT="$(cd "$UPSTREAM_ROOT" && CHECK_UPDATES_OFFLINE=1 CHECK_UPDATES_SCRATCH_PATH="$TMP_ROOT/check-updates-scratch" bash Scripts/check-updates.sh 2>&1)"
printf '%s\n' "$CHECK_OUT" | grep -q 'Pinned GitHub Actions' || fail "check-updates.sh missing Pinned GitHub Actions section"
printf '%s\n' "$CHECK_OUT" | grep -q 'swift build: clean' || fail "check-updates.sh swift build did not report clean: $CHECK_OUT"
if printf '%s\n' "$CHECK_OUT" | grep -q 'newer major available'; then
    fail "check-updates.sh falsely flagged a newer major on SHA-pinned actions: $CHECK_OUT"
fi

pass "Test 5: Workflows valid YAML, SHA-pinned, least-privilege, bash -n clean, and check-updates.sh clean on SHA-pinned actions"

echo
log "All $PASS_COUNT C2 checks passed ($FAIL_COUNT failed)."
