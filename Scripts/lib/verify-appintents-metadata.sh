#!/usr/bin/env bash
#
# Extracts and/or verifies App Intents metadata (Metadata.appintents/extract.actionsdata and
# version.json) for a SwiftPM-built macOS app using Xcode's swiftc constant-value emission and
# appintentsmetadataprocessor.
#
# Bare `swift build` does not invoke appintentsmetadataprocessor automatically. This helper
# provides a reproducible CLI extraction step and a strict validator for packaged .app bundles.
#
set -euo pipefail

usage() {
    cat <<'EOF'
Usage:
  Scripts/lib/verify-appintents-metadata.sh extract [options]
  Scripts/lib/verify-appintents-metadata.sh verify  [options]

Commands:
  extract   Emit Swift constant-value metadata and run Xcode's appintentsmetadataprocessor
            to generate Metadata.appintents in a new location before signing.
  verify    Validate a Metadata.appintents directory or signed .app bundle.
  verify-staged   Check the unsigned product during assembly, before the signature exists.

Options (extract):
  --package-path <dir>     SwiftPM package root (default: script parent repo root).
  --module <name>          Executable module name (default: inferred from Resources/Info.plist).
  --scratch-path <dir>     SwiftPM scratch directory containing built module products.
  --configuration <cfg>    Build configuration: debug or release (default: release).
  --output-dir <dir>       Parent directory where Metadata.appintents will be written.
  --deployment-target <v>  macOS deployment target (default: 14.0).
  --json                   Emit concise JSON summary on stdout (logs go to stderr).

Options (verify):
  --app <path.app>         Packaged .app bundle to inspect.
  --metadata-dir <dir>     Direct path to Metadata.appintents directory.
  --module <name>          Expected Swift module name (optional; inferred from --app Info.plist).
  --json                   Emit concise JSON summary on stdout.
  -h, --help               Show this help message.
EOF
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

if [[ $# -lt 1 ]]; then
    usage >&2
    exit 2
fi

SUBCMD="$1"
shift

case "$SUBCMD" in
    -h|--help)
        usage
        exit 0
        ;;
    extract|verify|verify-staged)
        ;;
    *)
        echo "ERROR: Unknown command '$SUBCMD' (expected extract or verify)." >&2
        usage >&2
        exit 2
        ;;
esac

PACKAGE_PATH="$DEFAULT_ROOT"
MODULE_NAME=""
SCRATCH_PATH=""
CONFIGURATION="release"
OUTPUT_DIR=""
APP_PATH=""
METADATA_DIR=""
DEPLOYMENT_TARGET="14.0"
JSON_MODE="0"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --package-path)
            [[ $# -ge 2 ]] || { echo "ERROR: --package-path requires a directory." >&2; exit 2; }
            PACKAGE_PATH="$2"; shift 2
            ;;
        --module)
            [[ $# -ge 2 ]] || { echo "ERROR: --module requires a name." >&2; exit 2; }
            MODULE_NAME="$2"; shift 2
            ;;
        --scratch-path)
            [[ $# -ge 2 ]] || { echo "ERROR: --scratch-path requires a directory." >&2; exit 2; }
            SCRATCH_PATH="$2"; shift 2
            ;;
        --configuration)
            [[ $# -ge 2 ]] || { echo "ERROR: --configuration requires debug or release." >&2; exit 2; }
            CONFIGURATION="$2"; shift 2
            ;;
        --output-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --output-dir requires a directory." >&2; exit 2; }
            OUTPUT_DIR="$2"; shift 2
            ;;
        --app)
            [[ $# -ge 2 ]] || { echo "ERROR: --app requires a .app bundle path." >&2; exit 2; }
            APP_PATH="$2"; shift 2
            ;;
        --metadata-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --metadata-dir requires a directory." >&2; exit 2; }
            METADATA_DIR="$2"; shift 2
            ;;
        --resign|--entitlements|--sign-identity)
            echo "ERROR: Rebuild the app with dev-app.sh or release.sh to embed metadata before signing." >&2
            exit 2
            ;;
        --deployment-target)
            [[ $# -ge 2 ]] || { echo "ERROR: --deployment-target requires a version." >&2; exit 2; }
            DEPLOYMENT_TARGET="$2"; shift 2
            ;;
        --json)
            JSON_MODE="1"; shift
            ;;
        -h|--help)
            usage; exit 0
            ;;
        *)
            echo "ERROR: Unknown option '$1'." >&2
            usage >&2
            exit 2
            ;;
    esac
done

log() {
    if [[ "$JSON_MODE" == "1" ]]; then
        printf '==> %s\n' "$*" >&2
    else
        printf '==> %s\n' "$*"
    fi
}

infer_module_from_plist() {
    local plist="$1"
    if [[ -f "$plist" ]]; then
        /usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist" 2>/dev/null || true
    fi
}

verify_metadata_payload() {
    local meta_dir="$1"
    local expected_module="$2"
    local app_bundle="$3"
    local json_out="$4"

    local actions_file="$meta_dir/extract.actionsdata"
    local version_file="$meta_dir/version.json"

    if [[ ! -d "$meta_dir" || ! -f "$actions_file" || ! -f "$version_file" ||
          -L "$meta_dir" || -L "$actions_file" || -L "$version_file" ]]; then
        if [[ "$json_out" == "1" ]]; then
            python3 - "$meta_dir" "$app_bundle" <<'PY'
import json, sys
meta_dir, app_bundle = sys.argv[1:3]
print(json.dumps({
    "status": "error",
    "code": "appintents.metadata_missing",
    "metadataDir": meta_dir,
    "appPath": app_bundle or None,
    "message": (
        "Metadata.appintents (extract.actionsdata + version.json) is missing. "
        "Bare SwiftPM builds do not run Xcode's appintentsmetadataprocessor automatically; "
        "rebuild with Scripts/dev-app.sh or Scripts/release.sh."
    ),
}, indent=2, sort_keys=True))
PY
        else
            echo "ERROR: Metadata.appintents is missing at $meta_dir (expected extract.actionsdata and version.json)." >&2
            echo "       Bare SwiftPM builds do not run Xcode's appintentsmetadataprocessor automatically." >&2
            echo "       Rebuild with Scripts/dev-app.sh or Scripts/release.sh." >&2
        fi
        return 1
    fi

    local linked_appintents="null"
    local binary_has_symbol="null"
    local codesign_valid="null"
    local executable_path=""

    if [[ -n "$app_bundle" ]]; then
        local exec_name="$expected_module"
        if [[ -z "$exec_name" ]]; then
            exec_name="$(infer_module_from_plist "$app_bundle/Contents/Info.plist")"
        fi
        if [[ "$exec_name" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ && -x "$app_bundle/Contents/MacOS/$exec_name" &&
              ! -L "$app_bundle/Contents/MacOS/$exec_name" ]]; then
            executable_path="$app_bundle/Contents/MacOS/$exec_name"
            if otool -L "$executable_path" 2>/dev/null | grep -Fq "AppIntents.framework"; then
                linked_appintents="true"
            else
                linked_appintents="false"
            fi
        else
            echo "ERROR: App Intents requires the packaged executable." >&2
            return 1
        fi
        if [[ "$SUBCMD" != verify-staged ]]; then
            if codesign --verify --strict "$app_bundle" >/dev/null 2>&1; then
                codesign_valid="true"
            else
                codesign_valid="false"
            fi
        fi
    fi

    python3 - \
        "$meta_dir" \
        "$actions_file" \
        "$version_file" \
        "$expected_module" \
        "$app_bundle" \
        "$executable_path" \
        "$linked_appintents" \
        "$codesign_valid" \
        "$json_out" <<'PY'
import json, subprocess, sys

(
    meta_dir,
    actions_file,
    version_file,
    expected_module,
    app_bundle,
    executable_path,
    linked_appintents,
    codesign_valid,
    json_out,
) = sys.argv[1:10]

errors = []

try:
    with open(version_file, "r", encoding="utf-8") as fh:
        version_data = json.load(fh)
except Exception as exc:
    errors.append(f"Invalid version.json: {exc}")
    version_data = {}

try:
    with open(actions_file, "r", encoding="utf-8") as fh:
        actions_data = json.load(fh)
except Exception as exc:
    errors.append(f"Invalid extract.actionsdata: {exc}")
    actions_data = {}

if not isinstance(version_data, dict) or not version_data.get("version"):
    errors.append("version.json must declare a non-empty 'version' string.")

actions = actions_data.get("actions") if isinstance(actions_data, dict) else None
entities = actions_data.get("entities") if isinstance(actions_data, dict) else None
auto_shortcuts = actions_data.get("autoShortcuts") if isinstance(actions_data, dict) else None

intent = actions.get("AnalyzeTextIntent") if isinstance(actions, dict) else None
if not isinstance(intent, dict):
    errors.append("extract.actionsdata is missing action 'AnalyzeTextIntent'.")
else:
    if intent.get("isDiscoverable") is not True:
        errors.append("AnalyzeTextIntent.isDiscoverable must be true.")
    if intent.get("openAppWhenRun") is not False:
        errors.append("AnalyzeTextIntent.openAppWhenRun must be false.")
    title_key = (intent.get("title") or {}).get("key")
    if title_key != "Analyze Text":
        errors.append(f"AnalyzeTextIntent.title.key expected 'Analyze Text', got {title_key!r}.")
    if expected_module:
        expected_fq = f"{expected_module}.AnalyzeTextIntent"
        actual_fq = intent.get("fullyQualifiedTypeName")
        if actual_fq != expected_fq:
            errors.append(f"AnalyzeTextIntent.fullyQualifiedTypeName expected {expected_fq!r}, got {actual_fq!r}.")
    params = intent.get("parameters") or []
    text_params = [p for p in params if isinstance(p, dict) and p.get("name") == "text"]
    if not text_params:
        errors.append("AnalyzeTextIntent is missing required 'text' parameter.")
    elif text_params[0].get("isOptional") is not False:
        errors.append("AnalyzeTextIntent 'text' parameter must be non-optional.")
    output_entity = (((intent.get("outputType") or {}).get("entity") or {}).get("wrapper") or {}).get("typeName")
    if output_entity != "TextAnalysisIntentResult":
        errors.append(
            f"AnalyzeTextIntent outputType entity expected 'TextAnalysisIntentResult', got {output_entity!r}."
        )

entity = entities.get("TextAnalysisIntentResult") if isinstance(entities, dict) else None
expected_props = [
    "wordCount",
    "characterCount",
    "lineCount",
    "estimatedReadingTimeSeconds",
    "readingTimeSummary",
    "repeatedWords",
    "summary",
]
if not isinstance(entity, dict):
    errors.append("extract.actionsdata is missing entity 'TextAnalysisIntentResult'.")
else:
    if entity.get("transient") is not True:
        errors.append("TextAnalysisIntentResult.transient must be true.")
    entity_discoverable = (
        entity.get("isDiscoverable") is True
        or (entity.get("visibilityMetadata") or {}).get("isDiscoverable") is True
    )
    if not entity_discoverable:
        errors.append("TextAnalysisIntentResult visibilityMetadata.isDiscoverable must be true.")
    prop_ids = [p.get("identifier") for p in (entity.get("properties") or []) if isinstance(p, dict)]
    missing_props = [p for p in expected_props if p not in prop_ids]
    if missing_props:
        errors.append(f"TextAnalysisIntentResult missing properties: {missing_props}")

matching_shortcuts = [
    s for s in (auto_shortcuts or [])
    if isinstance(s, dict) and s.get("actionIdentifier") == "AnalyzeTextIntent"
]
if not matching_shortcuts:
    errors.append("extract.actionsdata autoShortcuts missing entry for AnalyzeTextIntent.")
else:
    phrases = [
        p.get("key", "")
        for p in (matching_shortcuts[0].get("phraseTemplates") or [])
        if isinstance(p, dict)
    ]
    if not any("${applicationName}" in phrase for phrase in phrases):
        errors.append(f"AppShortcut phrases must reference ${{applicationName}}, got {phrases!r}.")

mangled_intent = intent.get("mangledTypeName") if isinstance(intent, dict) else None
binary_has_symbol = None
if executable_path and (not isinstance(mangled_intent, str) or not mangled_intent):
    errors.append("Missing mangled AnalyzeTextIntent type name.")
elif executable_path:
    proc = subprocess.run(["nm", executable_path], capture_output=True, text=True)
    binary_has_symbol = (proc.returncode == 0 and mangled_intent in proc.stdout)
    if not binary_has_symbol:
        errors.append(
            f"Mach-O executable {executable_path} is missing expected Swift metadata symbol '{mangled_intent}'."
        )

if linked_appintents == "false":
    errors.append(f"Mach-O executable {executable_path} does not link AppIntents.framework.")
if codesign_valid == "false":
    errors.append(f"codesign --verify --strict failed for {app_bundle}.")

payload = {
    "status": "ok" if not errors else "error",
    "metadataDir": meta_dir,
    "appPath": app_bundle or None,
    "metadataVersion": version_data.get("version"),
    "toolsVersion": version_data.get("toolsVersion"),
    "actions": sorted(actions.keys()) if isinstance(actions, dict) else [],
    "entities": sorted(entities.keys()) if isinstance(entities, dict) else [],
    "autoShortcutCount": len(matching_shortcuts),
    "openAppWhenRun": intent.get("openAppWhenRun") if isinstance(intent, dict) else None,
    "isDiscoverable": intent.get("isDiscoverable") if isinstance(intent, dict) else None,
    "linkedAppIntentsFramework": (
        True if linked_appintents == "true" else (False if linked_appintents == "false" else None)
    ),
    "binaryContainsIntentSymbol": binary_has_symbol,
    "codesignStrictValid": (
        True if codesign_valid == "true" else (False if codesign_valid == "false" else None)
    ),
    "errors": errors,
}

if json_out == "1":
    print(json.dumps(payload, indent=2, sort_keys=True))
else:
    if errors:
        for err in errors:
            sys.stderr.write(f"ERROR: {err}\n")
    else:
        print(
            f"Verified Metadata.appintents (version={payload['metadataVersion']}, "
            f"tools={payload['toolsVersion']}, actions={payload['actions']}, "
            f"entities={payload['entities']}, autoShortcuts={payload['autoShortcutCount']})."
        )

sys.exit(0 if not errors else 1)
PY
}

if [[ "$SUBCMD" == verify || "$SUBCMD" == verify-staged ]]; then
    if [[ "$SUBCMD" == verify-staged && -z "$APP_PATH" ]]; then
        echo "ERROR: verify-staged requires --app." >&2
        exit 2
    fi
    if [[ -n "$APP_PATH" ]]; then
        if [[ ! -d "$APP_PATH" ]]; then
            echo "ERROR: App bundle not found: $APP_PATH" >&2
            exit 1
        fi
        if [[ -n "$METADATA_DIR" ]]; then
            echo "ERROR: --app and --metadata-dir are mutually exclusive." >&2
            exit 2
        fi
        METADATA_DIR="$APP_PATH/Contents/Resources/Metadata.appintents"
        executable="$(infer_module_from_plist "$APP_PATH/Contents/Info.plist")"
        if [[ -z "$executable" || ( -n "$MODULE_NAME" && "$MODULE_NAME" != "$executable" ) ]]; then
            echo "ERROR: Missing or mismatched bundle executable." >&2
            exit 1
        fi
        MODULE_NAME="$executable"
    fi

    if [[ -z "$METADATA_DIR" ]]; then
        echo "ERROR: verify requires --app <path.app> or --metadata-dir <dir>." >&2
        exit 2
    fi

    verify_metadata_payload "$METADATA_DIR" "$MODULE_NAME" "$APP_PATH" "$JSON_MODE"
    exit $?
fi

# --- extract subcommand ----------------------------------------------------------------------
if [[ "$CONFIGURATION" != "debug" && "$CONFIGURATION" != "release" ]]; then
    echo "ERROR: --configuration must be debug or release (got '$CONFIGURATION')." >&2
    exit 2
fi

if [[ -z "$MODULE_NAME" ]]; then
    MODULE_NAME="$(infer_module_from_plist "$PACKAGE_PATH/Resources/Info.plist")"
fi

if [[ -z "$OUTPUT_DIR" || -n "$APP_PATH" || -n "$METADATA_DIR" ]]; then
    echo "ERROR: extract requires a fresh --output-dir. Rebuild the app with dev-app.sh or release.sh to embed metadata." >&2
    exit 2
fi
if [[ ! "$MODULE_NAME" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
    echo "ERROR: Invalid executable module name." >&2
    exit 2
fi

# Never remove an existing metadata directory. Recheck the destination after extraction.
publish_metadata() {
    python3 -I - "$OUTPUT_DIR" "${1:-}" <<'PY'
import os, shutil, sys
from pathlib import Path

raw, source = sys.argv[1:]
directory = Path(raw).absolute()
if ".." in directory.parts or not raw.isprintable() or directory in (Path("/"), Path.home(), Path.cwd()):
    sys.exit("ERROR: Unsafe metadata output directory.")
for path in [*reversed(directory.parents), directory]:
    if str(path) in ("/tmp", "/var") and path.resolve() == Path("/private" + str(path)):
        continue
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        sys.exit("ERROR: Metadata output must use real directories.")
    if path.suffix.lower() == ".app" and (path / "Contents/_CodeSignature").exists():
        sys.exit("ERROR: Cannot modify a signed app. Rebuild it instead.")
target = directory / "Metadata.appintents"
if os.path.lexists(target):
    sys.exit("ERROR: Refusing to overwrite Metadata.appintents. Use a fresh --output-dir.")
if source:
    shutil.copytree(source, target)
PY
}
publish_metadata

PROCESSOR_BIN="$(xcrun --find appintentsmetadataprocessor 2>/dev/null || true)"
if [[ -z "$PROCESSOR_BIN" || ! -x "$PROCESSOR_BIN" ]]; then
    echo "ERROR: appintentsmetadataprocessor not found via xcrun. Install full Xcode and select it with xcode-select." >&2
    exit 1
fi

XCODE_DEV="$(xcode-select -p)"
TOOLCHAIN="$XCODE_DEV/Toolchains/XcodeDefault.xctoolchain"
SDK_ROOT="$(xcrun --sdk macosx --show-sdk-path)"
XCODE_BUILD="$(xcodebuild -version 2>/dev/null | awk '/Build version/{print $3}')"
XCODE_BUILD="${XCODE_BUILD:-17000}"
SRC_PROTOS="$TOOLCHAIN/usr/share/swift/SwiftConstantValues/AppIntents.json"

if [[ ! -f "$SRC_PROTOS" ]]; then
    echo "ERROR: Missing Xcode AppIntents protocol list at $SRC_PROTOS" >&2
    exit 1
fi

SOURCES_DIR="$PACKAGE_PATH/Sources/$MODULE_NAME"
if [[ ! -d "$SOURCES_DIR" ]]; then
    echo "ERROR: Target source directory not found: $SOURCES_DIR" >&2
    exit 1
fi

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
WORK_DIR="$(mktemp -d "$TMP_BASE/applefactory-appintents.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

if [[ -z "$SCRATCH_PATH" ]]; then
    SCRATCH_PATH="$WORK_DIR/swiftpm-scratch"
    log "Building $MODULE_NAME ($CONFIGURATION) in disposable scratch path"
    swift build -c "$CONFIGURATION" --package-path "$PACKAGE_PATH" --product "$MODULE_NAME" --scratch-path "$SCRATCH_PATH" >&2
fi

BIN_DIR="$(swift build -c "$CONFIGURATION" --package-path "$PACKAGE_PATH" --scratch-path "$SCRATCH_PATH" --show-bin-path)"
if [[ ! -d "$BIN_DIR" ]]; then
    echo "ERROR: SwiftPM bin directory not found at $BIN_DIR. Build the package first or omit --scratch-path." >&2
    exit 1
fi

CONST_PROTOS="$WORK_DIR/const-protocols.json"
python3 - "$SRC_PROTOS" "$CONST_PROTOS" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
protocols = data.get("constValueProtocols") if isinstance(data, dict) else data
if not isinstance(protocols, list) or not protocols:
    sys.stderr.write("ERROR: Invalid constValueProtocols in AppIntents.json\n")
    sys.exit(1)
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    json.dump(protocols, fh)
PY

SOURCE_FILES=()
while IFS= read -r -d '' file; do
    SOURCE_FILES+=("$file")
done < <(find "$SOURCES_DIR" -name '*.swift' -type f -print0 | LC_ALL=C sort -z)

if (( ${#SOURCE_FILES[@]} == 0 )); then
    echo "ERROR: No Swift source files found under $SOURCES_DIR" >&2
    exit 1
fi

SWIFTC_INPUTS=("${SOURCE_FILES[@]}")
DERIVED_ACCESSOR="$BIN_DIR/${MODULE_NAME}.build/DerivedSources/resource_bundle_accessor.swift"
if [[ -f "$DERIVED_ACCESSOR" ]]; then
    SWIFTC_INPUTS+=("$DERIVED_ACCESSOR")
fi

CONST_VAL_FILE="$WORK_DIR/${MODULE_NAME}.swiftconstvalues"
TARGET_TRIPLE="arm64-apple-macosx${DEPLOYMENT_TARGET}"

if [[ "$CONFIGURATION" == debug ]]; then
    SWIFTC_INPUTS+=("-DDEBUG")
fi
log "Emitting Swift constant values for module $MODULE_NAME ($TARGET_TRIPLE)"
xcrun swiftc \
    -parse-as-library \
    -emit-module \
    -whole-module-optimization \
    -o "$WORK_DIR/${MODULE_NAME}.swiftmodule" \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_ROOT" \
    -swift-version 6 \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature InferIsolatedConformances \
    -default-isolation MainActor \
    -module-name "$MODULE_NAME" \
    -I "$BIN_DIR/Modules" \
    -I "$BIN_DIR" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$CONST_PROTOS" \
    -emit-const-values-path "$CONST_VAL_FILE" \
    "${SWIFTC_INPUTS[@]}"

if [[ ! -f "$CONST_VAL_FILE" ]]; then
    echo "ERROR: swiftc did not emit constant-value metadata at $CONST_VAL_FILE" >&2
    exit 1
fi

SOURCES_LIST="$WORK_DIR/sources.list"
printf '%s\n' "${SOURCE_FILES[@]}" > "$SOURCES_LIST"
CONSTVALS_LIST="$WORK_DIR/constvals.list"
printf '%s\n' "$CONST_VAL_FILE" > "$CONSTVALS_LIST"

STAGE_OUT="$WORK_DIR/stage"
mkdir -p "$STAGE_OUT"

log "Running appintentsmetadataprocessor for module $MODULE_NAME"
"$PROCESSOR_BIN" \
    --output "$STAGE_OUT" \
    --toolchain-dir "$TOOLCHAIN" \
    --module-name "$MODULE_NAME" \
    --sdk-root "$SDK_ROOT" \
    --xcode-version "$XCODE_BUILD" \
    --platform-family macOS \
    --deployment-target "$DEPLOYMENT_TARGET" \
    --target-triple "$TARGET_TRIPLE" \
    --source-file-list "$SOURCES_LIST" \
    --swift-const-vals-list "$CONSTVALS_LIST" \
    --force \
    --no-app-shortcuts-localization >&2

STAGED_META="$STAGE_OUT/Metadata.appintents"
verify_metadata_payload "$STAGED_META" "$MODULE_NAME" "" "0" >&2

publish_metadata "$STAGED_META"
verify_metadata_payload "$OUTPUT_DIR/Metadata.appintents" "$MODULE_NAME" "" "$JSON_MODE"
