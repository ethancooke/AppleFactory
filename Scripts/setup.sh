#!/usr/bin/env bash
#
# One-command interactive bootstrap: turn the AppleFactory template into your own app.
#
# Routes all configuration validation, preset materialization, plist updates, and documentation
# rendering through the same schemaVersion 1 configuration and generator engine as `Scripts/factory`.
#
# Usage:
#   Scripts/setup.sh [--destination <path> | --in-place] [--preset minimal|desktop|menuBar] [--keep-scaffolding]
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FACTORY="$ROOT/Scripts/factory"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; }

usage() {
    cat <<'EOF'
Usage:
  Scripts/setup.sh [--destination <path> | --in-place] [--preset minimal|desktop|menuBar] [--keep-scaffolding]

By default setup creates a sibling directory named after your Swift module.
Setup leaves Git history and remotes alone.

Options:
  --destination <path>   Generate into a specific new directory outside the template.
  --in-place             Replace verified template files in this checkout after staging and testing.
  --preset <name>        Preset to materialize: minimal (default), desktop, or menuBar.
  --keep-scaffolding     Retain reference scaffolding in the generated app.
  -h, --help             Show this help message.
EOF
}

DESTINATION=""
PRESET="minimal"
IN_PLACE=0
KEEP_SCAFFOLDING="false"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --destination)
            [[ $# -ge 2 && -n "${2:-}" && "$2" != --* ]] || { err "--destination requires a path."; exit 2; }
            DESTINATION="$2"; shift 2
            ;;
        --in-place)
            IN_PLACE=1; shift
            ;;
        --preset)
            [[ $# -ge 2 ]] || { err "--preset requires a value (minimal, desktop, or menuBar)."; exit 2; }
            PRESET="$2"; shift 2
            ;;
        --keep-scaffolding)
            KEEP_SCAFFOLDING="true"; shift
            ;;
        *)
            err "Unknown argument: $1"
            usage >&2
            exit 2
            ;;
    esac
done

if [[ "$IN_PLACE" == 1 && -n "$DESTINATION" ]]; then
    err "--destination and --in-place are mutually exclusive."
    exit 2
fi

TMP_CONFIG=""
SETUP_PID=""
interrupt_setup() {
    trap '' INT TERM HUP
    if [[ -n "$SETUP_PID" ]]; then
        kill -TERM "$SETUP_PID" 2>/dev/null || true
        wait "$SETUP_PID" || true
    fi
    err "Interrupted. Exiting."
    exit 130
}
cleanup_tmp() {
    if [[ -n "$TMP_CONFIG" && -f "$TMP_CONFIG" ]]; then
        rm -f "$TMP_CONFIG"
    fi
}
trap interrupt_setup INT TERM HUP
trap 'cleanup_tmp' EXIT

ask() {  # ask "prompt" "default" -> prints literal answer (default if empty/EOF)
    local prompt="$1" default="${2:-}" reply=""
    if [[ -n "$default" ]]; then
        printf '%s [%s]: ' "$prompt" "$default" >&2
    else
        printf '%s: ' "$prompt" >&2
    fi
    IFS= read -r reply || true
    if [[ -n "$reply" ]]; then
        printf '%s' "$reply"
    else
        printf '%s' "$default"
    fi
}

confirm() {  # confirm "prompt" -> returns 0 on yes; default No
    local reply=""
    printf '%s [y/N]: ' "$1" >&2
    IFS= read -r reply || true
    [[ "${reply:-}" =~ ^[Yy] ]]
}

# --- Guard: must be a fresh template -------------------------------------------------------------
if [[ ! -d "Sources/AppTemplate" ]]; then
    err "This doesn't look like a fresh AppleFactory template (Sources/AppTemplate is gone)."
    err "setup.sh is meant to run once on an un-rebranded template."
    exit 1
fi

if [[ ! -x "$FACTORY" || ! -f "$ROOT/Tools/FactoryCLI/Package.swift" ]]; then
    err "Setup requires Scripts/factory and Tools/FactoryCLI in a complete template."
    exit 1
fi

bold "Set up your app from the AppleFactory template"
echo "Answer a few questions. Press Enter to accept a [default]."
echo

# --- Gather and validate answers (ZERO file writes until confirmed) ------------------------------
DISPLAY_NAME="$(ask 'App display name (e.g. Field Notes or MyApp)')"
[[ -n "$DISPLAY_NAME" ]] || { err "Display name is required."; exit 2; }
DEFAULT_MODULE="$("$FACTORY" suggest-module-name "$DISPLAY_NAME")"
MODULE="$(ask 'Swift module/target name (valid Swift identifier)' "$DEFAULT_MODULE")"
[[ -n "$MODULE" ]] || { err "Module name is required."; exit 2; }
DEFAULT_SEG="$("$FACTORY" suggest-bundle-segment "$MODULE")"
BUNDLE_INPUT="$(ask "Bundle ID (full reverse-DNS, e.g. dev.example.${DEFAULT_SEG}; or prefix ending in '.')")"
[[ -n "$BUNDLE_INPUT" ]] || { err "Bundle ID is required."; exit 2; }
if [[ "$BUNDLE_INPUT" == *. ]]; then
    BUNDLE_ID="${BUNDLE_INPUT}${DEFAULT_SEG}"
else
    BUNDLE_ID="$BUNDLE_INPUT"
fi

DESC="$(ask 'One-line description' 'A native macOS app.')"
CATEGORY="$(ask 'App Store category (LSApplicationCategoryType)' 'public.app-category.utilities')"

DISTRIBUTION="$(ask 'Distribution: direct or appstore' 'direct')"
SANDBOX="$(ask 'Enable App Sandbox: true or false (required for appstore)' 'true')"

[[ "$SANDBOX" == true || "$SANDBOX" == false ]] || { err "Sandbox must be true or false."; exit 2; }

COPYRIGHT="$(ask 'Copyright holder' "${DISPLAY_NAME} contributors")"
REPO="$(ask 'Your GitHub owner/repo (e.g. you/MyApp), or blank to set up git later' '')"

# Build frozen schemaVersion 1 configuration JSON and validate via Scripts/factory before writing.
TMP_CONFIG="$(mktemp "${TMPDIR:-/tmp}/applefactory-setup-config.XXXXXX")"
python3 - "$TMP_CONFIG" \
    "$DISPLAY_NAME" "$MODULE" "$BUNDLE_ID" "$DESC" "$CATEGORY" \
    "$COPYRIGHT" "$DISTRIBUTION" "$SANDBOX" "$PRESET" "$KEEP_SCAFFOLDING" "$REPO" <<'PY'
import json, sys

(
    out_path,
    display_name,
    module_name,
    bundle_id,
    description,
    category,
    copyright_holder,
    distribution,
    sandbox_str,
    preset,
    keep_str,
    repo,
) = sys.argv[1:13]

cfg = {
    "schemaVersion": 1,
    "displayName": display_name,
    "moduleName": module_name,
    "bundleID": bundle_id,
    "description": description,
    "category": category,
    "copyrightHolder": copyright_holder if copyright_holder else None,
    "distribution": distribution,
    "sandbox": sandbox_str == "true",
    "preset": preset,
    "capabilities": [],
    "integrations": [],
    "keepScaffolding": keep_str == "true",
    "repository": repo if repo else None,
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, sort_keys=True, ensure_ascii=False)
    f.write("\n")
PY

"$FACTORY" validate-config --config "$TMP_CONFIG" >/dev/null
if [[ "$IN_PLACE" == 0 && -z "$DESTINATION" ]]; then
    DESTINATION="$(dirname "$ROOT")/$MODULE"
fi

echo
bold "Summary"
printf '  Display name ...... %s\n' "$DISPLAY_NAME"
printf '  Module name ....... %s\n' "$MODULE"
printf '  Bundle ID ......... %s\n' "$BUNDLE_ID"
printf '  Description ....... %s\n' "$DESC"
printf '  Category .......... %s\n' "$CATEGORY"
printf '  Preset ............ %s\n' "$PRESET"
printf '  Distribution ...... %s\n' "$DISTRIBUTION"
printf '  App Sandbox ....... %s\n' "$SANDBOX"
printf '  Copyright ......... %s\n' "$COPYRIGHT"
printf '  GitHub repo ....... %s\n' "${REPO:-<none — git set up later>}"
if [[ "$IN_PLACE" == 1 ]]; then
    printf '  In-place setup .... %s\n' "$ROOT"
    "$FACTORY" apply-in-place --dry-run --config "$TMP_CONFIG" --root "$ROOT"
else
    printf '  Destination ....... %s\n' "$DESTINATION"
fi
echo
confirm "Proceed with these values?" || { echo "Aborted. Nothing changed."; exit 0; }

if [[ "$IN_PLACE" == 1 ]]; then
    log "Staging and verifying $MODULE before replacing template files"
    "$FACTORY" apply-in-place --config "$TMP_CONFIG" --root "$ROOT" &
    SETUP_PID=$!
    wait "$SETUP_PID"
    SETUP_PID=""
    DESTINATION="$ROOT"
else
    log "Generating $DISPLAY_NAME ($MODULE) into $DESTINATION via Scripts/factory init"
    "$FACTORY" init --config "$TMP_CONFIG" --destination "$DESTINATION"
fi

echo
bold "Done — $DISPLAY_NAME ($MODULE) is ready at $DESTINATION."
echo "Next:"
printf '  cd %q\n' "$DESTINATION"
echo "  Scripts/verify.sh"
echo "  xed ."
