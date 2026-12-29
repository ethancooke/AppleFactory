#!/usr/bin/env bash
#
# Builds the debug product, assembles an ad-hoc signed local .app bundle with the project's
# entitlements and any validated PrivacyInfo.xcprivacy, verifies the signed bundle, and
# optionally launches it for interactive testing.
#
# Output lands in .build/dev-app/<AppName>.app (or --output-dir) — completely separate from dist/.
#
# Usage:
#   Scripts/dev-app.sh [--open | --no-open] [--scratch-path <dir>] [--output-dir <dir>]
#                      [--profile direct|appstore] [--allow-dependency-bundles] [--json]
#
set -euo pipefail
unset NOTARY_PASSWORD NOTARY_TEAM_ID NOTARY_APPLE_ID NOTARY_KEYCHAIN_PROFILE NOTARY_KEYCHAIN_PATH
unset CERT_PW CERT_B64 SIGN_IDENTITY

usage() {
    cat <<'EOF'
Usage:
  Scripts/dev-app.sh [options]

Options:
  --open                       Launch the signed .app bundle via `open -n`.
  --no-open                    Build, sign, verify, and print the bundle path without launching (default).
  --scratch-path <dir>         SwiftPM scratch directory (default: .build).
  --output-dir <dir>           Output directory for <AppName>.app (default: <scratch-path>/dev-app).
  --profile direct|appstore    Require the specified distribution profile (default: project setting).
  --allow-dependency-bundles   Allow copying verified dependency resource bundles into Contents/Resources.
  --json                       Emit a concise JSON summary on stdout (logs go to stderr).
  -h, --help                   Show this help message.
EOF
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# shellcheck source=lib/assemble-bundle.sh
source "$ROOT/Scripts/lib/assemble-bundle.sh"

OPEN_APP="0"
SCRATCH_PATH="$ROOT/.build"
OUTPUT_DIR=""
PROFILE="${DISTRIBUTION:-}"
ALLOW_DEP_BUNDLES="${ALLOW_DEPENDENCY_RESOURCE_BUNDLES:-0}"
JSON_MODE="0"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --open) OPEN_APP="1"; shift ;;
        --no-open) OPEN_APP="0"; shift ;;
        --scratch-path)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --scratch-path requires a directory." >&2; exit 2; }
            SCRATCH_PATH="$2"; shift 2
            ;;
        --output-dir)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --output-dir requires a directory." >&2; exit 2; }
            OUTPUT_DIR="$2"; shift 2
            ;;
        --profile)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --profile requires direct or appstore." >&2; exit 2; }
            [[ -z "$PROFILE" || "$PROFILE" == "$2" ]] || { echo "ERROR: Conflicting profiles." >&2; exit 2; }
            PROFILE="$2"; shift 2
            ;;
        --allow-dependency-bundles) ALLOW_DEP_BUNDLES="1"; shift ;;
        --json) JSON_MODE="1"; shift ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$OUTPUT_DIR" ]]; then
    OUTPUT_DIR="$SCRATCH_PATH/dev-app"
fi

INFO_PLIST="$ROOT/Resources/Info.plist"
ENTITLEMENTS="$ROOT/Resources/Entitlements.plist"
ICON="$ROOT/Resources/AppIcon.icns"

if [[ ! -f "$INFO_PLIST" ]]; then
    echo "ERROR: Missing $INFO_PLIST" >&2
    exit 1
fi
if [[ ! -f "$ENTITLEMENTS" ]]; then
    echo "ERROR: Missing $ENTITLEMENTS" >&2
    exit 1
fi

read_plist_key() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$2"
}

PROFILE="$(ab_resolve_profile "$INFO_PLIST" "$ENTITLEMENTS" "$PROFILE")"
APP_NAME="$(read_plist_key CFBundleName "$INFO_PLIST")"
EXECUTABLE="$(read_plist_key CFBundleExecutable "$INFO_PLIST")"
BUNDLE_ID="$(read_plist_key CFBundleIdentifier "$INFO_PLIST")"
VERSION="$(read_plist_key CFBundleShortVersionString "$INFO_PLIST")"
BUILD="$(read_plist_key CFBundleVersion "$INFO_PLIST")"
MIN_OS="$(read_plist_key LSMinimumSystemVersion "$INFO_PLIST")"
APP_PATH="$OUTPUT_DIR/$EXECUTABLE.app"
OUTPUT_ARGS=(dev "$OUTPUT_DIR" "$EXECUTABLE" "$BUNDLE_ID" "$VERSION" "$BUILD" "$SCRATCH_PATH")
ab_output "${OUTPUT_ARGS[@]}"

run_step() {
    if [[ "$JSON_MODE" == "1" ]]; then
        "$@" >&2
    else
        "$@"
    fi
}

log_msg() {
    if [[ "$JSON_MODE" == "1" ]]; then
        ab_log "$@" >&2
    else
        ab_log "$@"
    fi
}

log_msg "Building debug product ($EXECUTABLE) in $SCRATCH_PATH"
run_step swift build --product "$EXECUTABLE" --scratch-path "$SCRATCH_PATH"

BIN_DIR="$(swift build --show-bin-path --scratch-path "$SCRATCH_PATH")"
BIN="$BIN_DIR/$EXECUTABLE"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/applefactory-dev.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
STAGE_APP="$WORK_DIR/$EXECUTABLE.app"

run_step ab_assemble_app_bundle \
    --root "$ROOT" \
    --app-name "$EXECUTABLE" \
    --executable "$EXECUTABLE" \
    --binary "$BIN" \
    --bin-dir "$BIN_DIR" \
    --scratch-path "$SCRATCH_PATH" \
    --output-app "$STAGE_APP" \
    --info-plist "$INFO_PLIST" \
    --version "$VERSION" \
    --build "$BUILD" \
    --entitlements "$ENTITLEMENTS" \
    --icon "$ICON" \
    --allow-dependency-bundles "$ALLOW_DEP_BUNDLES" \
    --configuration debug \
    --strict-bin-dir 0 \
    --privacy-manifest "${PRIVACY_MANIFEST:-}"

run_step ab_sign_app_bundle "$STAGE_APP" "$ENTITLEMENTS" -

run_step ab_verify_signed_bundle \
    --app "$STAGE_APP" \
    --executable "$EXECUTABLE" \
    --source-info-plist "$INFO_PLIST" \
    --entitlements "$ENTITLEMENTS" \
    --version "$VERSION" \
    --build "$BUILD" \
    --min-os "$MIN_OS" \
    --profile "$PROFILE" \
    --privacy-manifest "${PRIVACY_MANIFEST:-}"

ab_output "${OUTPUT_ARGS[@]}" "$WORK_DIR"

if [[ "$OPEN_APP" == "1" ]]; then
    log_msg "Launching $APP_PATH"
    run_step open -n "$APP_PATH"
fi

if [[ "$JSON_MODE" == "1" ]]; then
    python3 - \
        "$APP_PATH" \
        "$APP_NAME" \
        "$EXECUTABLE" \
        "$BUNDLE_ID" \
        "$VERSION" \
        "$BUILD" \
        "$MIN_OS" \
        "$PROFILE" \
        "$ENTITLEMENTS" \
        "$OPEN_APP" <<'PY'
import json, os, plistlib, sys

(
    app_path,
    app_name,
    executable,
    bundle_id,
    version,
    build,
    min_os,
    profile,
    entitlements_path,
    opened_flag,
) = sys.argv[1:11]

with open(entitlements_path, "rb") as fh:
    ent = plistlib.load(fh)

payload = {
    "status": "ok",
    "mode": "dev-app",
    "publishable": False,
    "signed": "ad-hoc",
    "profile": profile,
    "appPath": os.path.abspath(app_path),
    "appName": app_name,
    "executable": executable,
    "bundleID": bundle_id,
    "version": version,
    "build": build,
    "minimumSystemVersion": min_os,
    "architecture": "arm64",
    "sandbox": bool(ent.get("com.apple.security.app-sandbox") is True),
    "privacyManifestIncluded": os.path.isfile(
        os.path.join(app_path, "Contents", "Resources", "PrivacyInfo.xcprivacy")
    ),
    "opened": opened_flag == "1",
}
print(json.dumps(payload, indent=2, sort_keys=True))
PY
else
    echo
    log_msg "Verified local dev bundle: $APP_PATH"
fi
