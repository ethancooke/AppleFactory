#!/usr/bin/env bash
#
# Builds, signs, optionally notarizes/staples, verifies, and packages the app into a .dmg and .zip.
#
# Local ad-hoc builds and distributable direct releases are strictly separated:
#   - Local mode (`--mode local`, default even with SIGN_IDENTITY set):
#       Ad-hoc signed for local testing on this Mac. Writes to dist/local/ with
#       build-metadata.json reporting `"publishable": false`. Never published to Releases.
#   - Distributable mode (`--mode release` or RELEASE_MODE=distributable):
#       Requires a Developer ID Application identity and complete notarization credentials,
#       explicit notarization acceptance, stapling + validation on both app and DMG, and
#       Gatekeeper assessment (`spctl --assess`). Writes to dist/release/ with
#       build-metadata.json reporting `"publishable": true`.
#   - App Store builds (`--distribution appstore`):
#       Rejected in `--mode release` (use Xcode Archive / App Store Connect; see docs/RELEASING.md).
#       Allowed in `--mode local` to assemble and verify a local sandboxed .app bundle.
#
# Environment:
#   RELEASE_MODE                      "local" or "release" / "distributable"
#   DISTRIBUTION                      Require "direct" or "appstore" (default: project setting)
#   DIST_DIR                          Override output directory (default: dist/local or dist/release)
#   SIGN_IDENTITY                     Developer ID Application identity, or "-" for ad-hoc (default "-").
#   NOTARY_KEYCHAIN_PROFILE           `notarytool store-credentials` profile (preferred for local use).
#   NOTARY_APPLE_ID                   Apple ID for notarization (alternative to the profile).
#   NOTARY_TEAM_ID                    Developer Team ID (with NOTARY_APPLE_ID).
#   NOTARY_PASSWORD                   App-specific password (with NOTARY_APPLE_ID).
#   VERSION                           Override marketing version (default: Info.plist CFBundleShortVersionString).
#   BUILD                             Override build number (default: Info.plist CFBundleVersion).
#   SKIP_TESTS                        Set to 1 to skip `swift test`.
#   ALLOW_DEPENDENCY_RESOURCE_BUNDLES Set to 1 to allow copying verified dependency resource bundles.
#   PRIVACY_MANIFEST                  Optional explicit path to PrivacyInfo.xcprivacy (auto-detected if present).
#
set -euo pipefail

usage() {
    cat <<'EOF'
Usage:
  Scripts/release.sh [options]

Options:
  --mode local|release         Packaging mode (alias: distributable for release).
                               Default: local. A signing identity alone never enables release mode.
  --distribution direct|appstore
                               Require the specified profile (default: project setting).
  --prepare-unsigned          Produce only an unsigned ZIP for the isolated signing job.
  --prepared-zip <path>       Sign an already assembled ZIP without running SwiftPM.
  --prepared-sha256 <digest>  Required trusted digest for --prepared-zip.
  --output-dir <dir>           Override output directory (default: dist/local or dist/release).
  --version <version>          Override CFBundleShortVersionString.
  --build <number>             Override CFBundleVersion.
  --skip-tests                 Skip running `swift test` before packaging.
  --allow-dependency-bundles   Allow verified dependency resource bundles in Contents/Resources.
  -h, --help                   Show this help message.
EOF
}

# Raw notary credentials must not propagate to SwiftPM, plugins, or signing tools.
export -n NOTARY_PASSWORD NOTARY_TEAM_ID NOTARY_APPLE_ID NOTARY_KEYCHAIN_PROFILE NOTARY_KEYCHAIN_PATH
export -n CERT_PW CERT_B64 SIGN_IDENTITY

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# shellcheck source=lib/assemble-bundle.sh
source "$ROOT/Scripts/lib/assemble-bundle.sh"

APP_NAME="AppTemplate"
EXECUTABLE="AppTemplate"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ALLOW_DEPENDENCY_RESOURCE_BUNDLES="${ALLOW_DEPENDENCY_RESOURCE_BUNDLES:-0}"
SKIP_TESTS="${SKIP_TESTS:-0}"
RAW_MODE="${RELEASE_MODE:-}"
DISTRIBUTION="${DISTRIBUTION:-}"
PREPARE_UNSIGNED=0
PREPARED_ZIP=""
PREPARED_SHA256=""
OUTPUT_DIR="${DIST_DIR:-}"
VERSION_OVERRIDE="${VERSION:-}"
BUILD_OVERRIDE="${BUILD:-}"
EXPLICIT_PRIVACY_MANIFEST="${PRIVACY_MANIFEST:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            [[ $# -ge 2 ]] || { echo "ERROR: --mode requires local or release." >&2; exit 2; }
            RAW_MODE="$2"; shift 2
            ;;
        --distribution)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --distribution requires direct or appstore." >&2; exit 2; }
            [[ -z "$DISTRIBUTION" || "$DISTRIBUTION" == "$2" ]] || { echo "ERROR: Conflicting profiles." >&2; exit 2; }
            DISTRIBUTION="$2"; shift 2
            ;;
        --prepare-unsigned) PREPARE_UNSIGNED=1; shift ;;
        --prepared-zip|--prepared-sha256)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: $1 requires a value." >&2; exit 2; }
            if [[ "$1" == "--prepared-zip" ]]; then PREPARED_ZIP="$2"; else PREPARED_SHA256="$2"; fi
            shift 2
            ;;
        --output-dir)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --output-dir requires a directory." >&2; exit 2; }
            OUTPUT_DIR="$2"; shift 2
            ;;
        --version)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --version requires a value." >&2; exit 2; }
            VERSION_OVERRIDE="$2"; shift 2
            ;;
        --build)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --build requires a value." >&2; exit 2; }
            BUILD_OVERRIDE="$2"; shift 2
            ;;
        --skip-tests)
            SKIP_TESTS="1"; shift
            ;;
        --allow-dependency-bundles)
            ALLOW_DEPENDENCY_RESOURCE_BUNDLES="1"; shift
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

case "${RAW_MODE:-local}" in
    local) MODE="local" ;;
    release|distributable) MODE="release" ;;
    *)
        echo "ERROR: Unsupported --mode '$RAW_MODE' (expected local or release)." >&2
        exit 2
        ;;
esac

if [[ "$PREPARE_UNSIGNED" == 1 ]]; then
    [[ -z "$RAW_MODE" && -n "$OUTPUT_DIR" ]] || { echo "ERROR: --prepare-unsigned requires --output-dir and no --mode." >&2; exit 2; }
    MODE=unsigned
fi
if [[ "$MODE" != release ]]; then
    SIGN_IDENTITY="-"
fi
if [[ -n "$PREPARED_ZIP" || -n "$PREPARED_SHA256" ]]; then
    if [[ "$MODE" != release || ! -f "$PREPARED_ZIP" || -L "$PREPARED_ZIP" || ! "$PREPARED_SHA256" =~ ^[a-f0-9]{64}$ ]]; then
        echo "ERROR: Prepared signing requires release mode, a regular --prepared-zip and --prepared-sha256." >&2
        exit 2
    fi
fi

if [[ -n "$OUTPUT_DIR" ]]; then
    DIST="$OUTPUT_DIR"
elif [[ "$MODE" == "release" ]]; then
    DIST="$ROOT/dist/release"
else
    DIST="$ROOT/dist/local"
fi

INFO_PLIST="$ROOT/Resources/Info.plist"
ENTITLEMENTS="$ROOT/Resources/Entitlements.plist"
ICON="$ROOT/Resources/AppIcon.icns"

have_notary_creds() {
    [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]] || \
    [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_TEAM_ID:-}" && -n "${NOTARY_PASSWORD:-}" ]]
}

# --- Preflight release policy BEFORE building or touching dist/ ------------------------------
DISTRIBUTION="$(ab_resolve_profile "$INFO_PLIST" "$ENTITLEMENTS" "$DISTRIBUTION")"
if [[ "$DISTRIBUTION" == "appstore" && "$MODE" != "local" ]]; then
    cat >&2 <<'EOF'
ERROR: App Store builds cannot be signed or notarized with Scripts/release.sh --mode release.
       Direct Developer ID signing and notarization apply only to --distribution direct.
       For Mac App Store submission, archive and sign in Xcode (Product -> Archive / App Store Connect).
       To assemble and verify a local ad-hoc sandboxed bundle, run:
         bash Scripts/release.sh --mode local --distribution appstore
       See docs/RELEASING.md for details.
EOF
    exit 1
fi

if [[ "$MODE" == "release" ]]; then
    if [[ -z "$SIGN_IDENTITY" || "$SIGN_IDENTITY" == "-" ]]; then
        echo "ERROR: Distributable release mode requires SIGN_IDENTITY set to a 'Developer ID Application:' identity (got '${SIGN_IDENTITY:-<empty>}')." >&2
        echo "       For local ad-hoc testing, run: bash Scripts/release.sh --mode local" >&2
        exit 1
    fi
    if [[ "$SIGN_IDENTITY" != "Developer ID Application:"* ]]; then
        echo "ERROR: Distributable release mode requires a 'Developer ID Application:' signing identity, got: '$SIGN_IDENTITY'." >&2
        exit 1
    fi
    if ! have_notary_creds; then
        echo "ERROR: Distributable release mode requires complete notarization credentials:" >&2
        echo "       set NOTARY_KEYCHAIN_PROFILE, OR set all three of NOTARY_APPLE_ID, NOTARY_TEAM_ID, and NOTARY_PASSWORD." >&2
        exit 1
    fi
fi

if [[ ! -f "$INFO_PLIST" ]]; then
    echo "ERROR: Info.plist not found: $INFO_PLIST" >&2
    exit 1
fi
if [[ ! -f "$ENTITLEMENTS" ]]; then
    echo "ERROR: Entitlements.plist not found: $ENTITLEMENTS" >&2
    exit 1
fi

VERSION="${VERSION_OVERRIDE:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")}"
BUILD="${BUILD_OVERRIDE:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST")}"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO_PLIST")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO_PLIST")"

OUTPUT_ARGS=("$MODE" "$DIST" "$EXECUTABLE" "$BUNDLE_ID" "$VERSION" "$BUILD" "")
ab_output "${OUTPUT_ARGS[@]}"

log() { ab_log "$@"; }

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
WORK_DIR="$(mktemp -d "$TMP_BASE/applefactory-release.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

TEST_SCRATCH="$WORK_DIR/test-scratch"
BUILD_SCRATCH="$WORK_DIR/build-scratch"
STAGE_DIST="$WORK_DIR/dist"
STAGE_APP="$STAGE_DIST/$APP_NAME.app"
STAGE_DMG="$STAGE_DIST/$APP_NAME-$VERSION.dmg"
STAGE_ZIP="$STAGE_DIST/$APP_NAME-$VERSION.zip"
STAGE_META="$STAGE_DIST/build-metadata.json"

mkdir -p "$STAGE_DIST"

# --- Notarization helper (strictly requires explicit Accepted status) ------------------------
notarize_and_require_accepted() {
    local artifact="$1"
    local notary_out=""
    local notary_rc=0

    if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
        local -a profile_args=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
        if [[ -n "${NOTARY_KEYCHAIN_PATH:-}" ]]; then
            profile_args+=(--keychain "$NOTARY_KEYCHAIN_PATH")
        fi
        set +e
        notary_out="$(ab_run_notarytool submit "$artifact" \
            "${profile_args[@]}" \
            --wait --output-format json 2>&1)"
        notary_rc=$?
        set -e
    elif [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_TEAM_ID:-}" && -n "${NOTARY_PASSWORD:-}" ]]; then
        set +e
        notary_out="$(ab_run_notarytool submit "$artifact" \
            --apple-id "$NOTARY_APPLE_ID" \
            --team-id "$NOTARY_TEAM_ID" \
            --password "$NOTARY_PASSWORD" \
            --wait --output-format json 2>&1)"
        notary_rc=$?
        set -e
    else
        echo "ERROR: Notarization credentials are missing." >&2
        return 1
    fi

    if [[ "$notary_rc" -ne 0 ]]; then
        echo "ERROR: notarytool failed (exit $notary_rc) for $(basename "$artifact"):" >&2
        printf '%s\n' "$notary_out" >&2
        return 1
    fi

    AB_NOTARY_OUTPUT="$notary_out" python3 - "$(basename "$artifact")" <<'PY'
import json, os, re, sys

artifact = sys.argv[1]
raw = os.environ.get("AB_NOTARY_OUTPUT", "").strip()
if not raw:
    sys.stderr.write(f"ERROR: notarytool returned empty output for {artifact}.\n")
    sys.exit(1)

status = None
submission_id = None

# Parse JSON payload (tolerate leading non-JSON lines if any precede the final JSON object).
json_candidate = raw
if not json_candidate.startswith("{"):
    brace = raw.find("{")
    if brace != -1:
        json_candidate = raw[brace:]

try:
    data = json.loads(json_candidate)
    if isinstance(data, dict):
        status = data.get("status")
        submission_id = data.get("id")
except json.JSONDecodeError:
    match = re.search(r'(?im)^\s*status:\s*([A-Za-z ]+?)\s*$', raw)
    if match:
        status = match.group(1).strip()

if status != "Accepted":
    sys.stderr.write(
        f"ERROR: Notarization was NOT accepted for {artifact} "
        f"(status={status!r}, id={submission_id!r}).\n{raw}\n"
    )
    sys.exit(1)
PY
}

# Signing consumes a ZIP whose digest comes through the CI job output, outside the archive.
# This branch never runs Swift, evaluates a package manifest, or resolves dependencies.
if [[ -n "$PREPARED_ZIP" ]]; then
    cp "$PREPARED_ZIP" "$WORK_DIR/unsigned.zip"
    python3 -I - "$WORK_DIR/unsigned.zip" "$PREPARED_SHA256" "$APP_NAME.app" <<'PY'
import hashlib, stat, sys, zipfile

archive, expected, app = sys.argv[1:]
digest = hashlib.sha256()
with open(archive, "rb") as source:
    for block in iter(lambda: source.read(1024 * 1024), b""):
        digest.update(block)
if digest.hexdigest() != expected:
    sys.exit("ERROR: Prepared archive checksum mismatch.")
with zipfile.ZipFile(archive) as z:
    for entry in z.infolist():
        parts = entry.filename.rstrip("/").split("/")
        mode = entry.external_attr >> 16
        if parts[0] != app or any(x in ("", ".", "..") for x in parts) or not (
            stat.S_ISREG(mode) or stat.S_ISDIR(mode)
        ):
            sys.exit(f"ERROR: Unsafe prepared archive entry: {entry.filename!r}")
PY
    ditto -x -k "$WORK_DIR/unsigned.zip" "$STAGE_DIST"
    ab_verify_arm64_binary "$STAGE_APP/Contents/MacOS/$EXECUTABLE"
    python3 -I - "$STAGE_APP" "$INFO_PLIST" "$VERSION" "$BUILD" "$EXPLICIT_PRIVACY_MANIFEST" <<'PY'
import plistlib, sys
from pathlib import Path

app, info, version, build, manifest = sys.argv[1:]
contents = Path(app) / "Contents"
expected = plistlib.loads(Path(info).read_bytes())
expected.update(CFBundleShortVersionString=version, CFBundleVersion=build)
if plistlib.loads((contents / "Info.plist").read_bytes()) != expected:
    sys.exit("ERROR: Prepared bundle Info.plist differs from this release.")
source = Path(manifest) if manifest else Path(info).with_name("PrivacyInfo.xcprivacy")
embedded = contents / "Resources" / "PrivacyInfo.xcprivacy"
if (manifest and not source.is_file()) or source.exists() != embedded.exists() or (
    source.exists() and source.read_bytes() != embedded.read_bytes()
):
    sys.exit("ERROR: Prepared privacy manifest differs from this release.")
PY
    ab_app_intents verify-staged "$STAGE_APP"
else
    # --- Test & Build in isolated scratch directories --------------------------------------------
    if [[ "$SKIP_TESTS" != "1" ]]; then
        log "Running tests"
        swift test --scratch-path "$TEST_SCRATCH"
    fi

    log "Building release ($APP_NAME $VERSION, mode=$MODE, distribution=$DISTRIBUTION) in clean scratch directory"
    swift build -c release --product "$EXECUTABLE" --scratch-path "$BUILD_SCRATCH"
    BIN_DIR="$(swift build -c release --show-bin-path --scratch-path "$BUILD_SCRATCH")"
    BIN="$BIN_DIR/$EXECUTABLE"

    # --- Assemble .app inside staging directory -------------------------------------------
    ASSEMBLE_ARGS=(
        --root "$ROOT"
        --app-name "$APP_NAME"
        --executable "$EXECUTABLE"
        --binary "$BIN"
        --bin-dir "$BIN_DIR"
        --scratch-path "$BUILD_SCRATCH"
        --output-app "$STAGE_APP"
        --info-plist "$INFO_PLIST"
        --version "$VERSION"
        --build "$BUILD"
        --entitlements "$ENTITLEMENTS"
        --icon "$ICON"
        --allow-dependency-bundles "$ALLOW_DEPENDENCY_RESOURCE_BUNDLES"
        --strict-bin-dir 1
    )
    if [[ -n "$EXPLICIT_PRIVACY_MANIFEST" ]]; then
        ASSEMBLE_ARGS+=(--privacy-manifest "$EXPLICIT_PRIVACY_MANIFEST")
    fi
    ab_assemble_app_bundle "${ASSEMBLE_ARGS[@]}"

    if [[ "$MODE" == unsigned ]]; then
        ditto -c -k --norsrc --keepParent "$STAGE_APP" "$STAGE_DIST/$APP_NAME-unsigned.zip"
        ab_output "${OUTPUT_ARGS[@]}" "$STAGE_DIST"
        log "Prepared unsigned archive for isolated signing in $DIST"
        exit 0
    fi
fi
ab_sign_app_bundle "$STAGE_APP" "$ENTITLEMENTS" "$SIGN_IDENTITY"

VERIFY_ARGS=(
    --app "$STAGE_APP"
    --executable "$EXECUTABLE"
    --source-info-plist "$INFO_PLIST"
    --entitlements "$ENTITLEMENTS"
    --version "$VERSION"
    --build "$BUILD"
    --min-os "$MIN_OS"
    --profile "$DISTRIBUTION"
)
if [[ -n "$EXPLICIT_PRIVACY_MANIFEST" ]]; then
    VERIFY_ARGS+=(--privacy-manifest "$EXPLICIT_PRIVACY_MANIFEST")
fi
ab_verify_signed_bundle "${VERIFY_ARGS[@]}"

# --- Notarize, staple, validate, and Gatekeeper-assess (distributable release mode) ----------
NOTARIZED=0
STAPLED=0
GATEKEEPER_ASSESSED=0

if [[ "$MODE" == "release" ]]; then
    log "Notarizing $(basename "$STAGE_APP")"
    APPZIP="$WORK_DIR/$APP_NAME-notarize.zip"
    ditto -c -k --keepParent "$STAGE_APP" "$APPZIP"
    notarize_and_require_accepted "$APPZIP"
    rm -f "$APPZIP"

    log "Stapling and validating $(basename "$STAGE_APP")"
    ab_run_stapler staple "$STAGE_APP"
    ab_run_stapler validate "$STAGE_APP"

    log "Running Gatekeeper assessment on $(basename "$STAGE_APP")"
    ab_run_spctl --assess --type execute -vv "$STAGE_APP"

    NOTARIZED=1
    STAPLED=1
    GATEKEEPER_ASSESSED=1
fi

# --- Package: .dmg + .zip inside staging directory -------------------------------------------
log "Building $(basename "$STAGE_DMG")"
DMG_STAGE="$WORK_DIR/dmg-stage"
mkdir -p "$DMG_STAGE"
cp -R "$STAGE_APP" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$DMG_STAGE/"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$STAGE_DMG" >/dev/null
rm -rf "$DMG_STAGE"

if [[ "$MODE" == "release" ]]; then
    log "Signing, notarizing, stapling, and validating $(basename "$STAGE_DMG")"
    ab_run_codesign --force --timestamp --sign "$SIGN_IDENTITY" "$STAGE_DMG"
    notarize_and_require_accepted "$STAGE_DMG"
    ab_run_stapler staple "$STAGE_DMG"
    ab_run_stapler validate "$STAGE_DMG"
fi

log "Building $(basename "$STAGE_ZIP")"
ditto -c -k --keepParent "$STAGE_APP" "$STAGE_ZIP"

# --- Checksums -------------------------------------------------------------------------------
( cd "$STAGE_DIST" && shasum -a 256 "$(basename "$STAGE_DMG")" | tee "$(basename "$STAGE_DMG").sha256" )
( cd "$STAGE_DIST" && shasum -a 256 "$(basename "$STAGE_ZIP")" | tee "$(basename "$STAGE_ZIP").sha256" )

# --- Final verification of staged bundle, DMG, ZIP, and checksums ----------------------------
ab_verify_signed_bundle "${VERIFY_ARGS[@]}"
ab_verify_release_artifacts "$STAGE_APP" "$EXECUTABLE" "$STAGE_DMG" "$STAGE_ZIP"

# --- Emit structured build-metadata.json -----------------------------------------------------
python3 - \
    "$STAGE_META" \
    "$MODE" \
    "$DISTRIBUTION" \
    "$NOTARIZED" \
    "$STAPLED" \
    "$GATEKEEPER_ASSESSED" \
    "$APP_NAME" \
    "$EXECUTABLE" \
    "$BUNDLE_ID" \
    "$VERSION" \
    "$BUILD" \
    "$MIN_OS" \
    "$ENTITLEMENTS" \
    "$STAGE_APP" \
    "$(basename "$STAGE_DMG")" \
    "$(basename "$STAGE_ZIP")" <<'PY'
import json, os, plistlib, sys

(
    meta_path,
    mode,
    distribution,
    notarized,
    stapled,
    gatekeeper_assessed,
    app_name,
    executable,
    bundle_id,
    version,
    build,
    min_os,
    entitlements_path,
    stage_app,
    dmg_name,
    zip_name,
) = sys.argv[1:17]

with open(entitlements_path, "rb") as fh:
    ent = plistlib.load(fh)

is_release = (mode == "release")
signed_label = "developer-id" if is_release else "ad-hoc"

payload = {
    "schemaVersion": 1,
    "mode": "distributable" if is_release else "local",
    "publishable": bool(is_release and notarized == "1" and stapled == "1" and gatekeeper_assessed == "1"),
    "distribution": distribution,
    "signed": signed_label,
    "notarized": notarized == "1",
    "stapled": stapled == "1",
    "gatekeeperAssessed": gatekeeper_assessed == "1",
    "appName": app_name,
    "executable": executable,
    "bundleID": bundle_id,
    "version": version,
    "build": build,
    "minimumSystemVersion": min_os,
    "architecture": "arm64",
    "sandbox": bool(ent.get("com.apple.security.app-sandbox") is True),
    "privacyManifestIncluded": os.path.isfile(
        os.path.join(stage_app, "Contents", "Resources", "PrivacyInfo.xcprivacy")
    ),
    "artifacts": {
        "app": f"{app_name}.app",
        "dmg": dmg_name,
        "dmgSha256": f"{dmg_name}.sha256",
        "zip": zip_name,
        "zipSha256": f"{zip_name}.sha256",
    },
}

with open(meta_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY

ab_output "${OUTPUT_ARGS[@]}" "$STAGE_DIST"

echo
log "Done ($MODE). Artifacts in $DIST:"
ls -1 "$DIST"
if [[ "$MODE" != "release" ]]; then
    echo
    echo "NOTE: Local non-publishable build (publishable=false)."
    echo "      For a distributable release in dist/release/, set SIGN_IDENTITY + notarization credentials"
    echo "      and run: bash Scripts/release.sh --mode release (see docs/RELEASING.md)."
fi
