#!/usr/bin/env bash
#
# Rebrand the AppTemplate placeholders to a real app identity.
#
# Usage:
#   Scripts/rename.sh "<ModuleName>" "<BundleIDPrefix>"
#   Scripts/rename.sh --module "<ModuleName>" --bundle-id "<FullBundleID>" [--display-name "<DisplayName>"]
#   Scripts/rename.sh --module "<ModuleName>" --bundle-prefix "<Prefix>" [--display-name "<DisplayName>"]
#
# Compatibility positional form sets displayName = ModuleName and bundleID = "<Prefix>.<ModuleName>".
# For new projects, prefer `Scripts/factory init --config <file> --destination <path>`.
# All inputs, target collisions, plists, and symlink safety are preflight-checked and staged before
# any file in the repository is modified. Only explicit template-owned paths are transformed.
#
set -euo pipefail

usage() {
    cat <<'EOF'
Usage:
  Scripts/rename.sh "<ModuleName>" "<BundleIDPrefix>"
  Scripts/rename.sh --module "<ModuleName>" --bundle-id "<FullBundleID>" [--display-name "<DisplayName>"]
  Scripts/rename.sh --module "<ModuleName>" --bundle-prefix "<Prefix>" [--display-name "<DisplayName>"]

Examples:
  Scripts/rename.sh "MyApp" "com.myapp"
  Scripts/rename.sh --module "FieldNotes" --bundle-id "dev.example.FieldNotes" --display-name "Field Notes"
EOF
}

err() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; }
log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

if [[ $# -eq 0 ]]; then
    usage >&2
    exit 2
fi

MODULE=""
BUNDLE_ID=""
BUNDLE_PREFIX=""
DISPLAY_NAME=""
POSITIONAL=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --module)
            [[ $# -ge 2 ]] || { err "--module requires a value."; exit 2; }
            MODULE="$2"
            shift 2
            ;;
        --bundle-id)
            [[ $# -ge 2 ]] || { err "--bundle-id requires a value."; exit 2; }
            BUNDLE_ID="$2"
            shift 2
            ;;
        --bundle-prefix)
            [[ $# -ge 2 ]] || { err "--bundle-prefix requires a value."; exit 2; }
            BUNDLE_PREFIX="$2"
            shift 2
            ;;
        --display-name)
            [[ $# -ge 2 ]] || { err "--display-name requires a value."; exit 2; }
            DISPLAY_NAME="$2"
            shift 2
            ;;
        --*)
            err "Unknown option: $1"
            usage >&2
            exit 2
            ;;
        *)
            POSITIONAL+=("$1")
            shift
            ;;
    esac
done

if (( ${#POSITIONAL[@]} > 0 )); then
    if [[ -n "$MODULE" || -n "$BUNDLE_ID" || -n "$BUNDLE_PREFIX" || -n "$DISPLAY_NAME" ]]; then
        err "Do not mix positional arguments with flags."
        usage >&2
        exit 2
    fi
    if (( ${#POSITIONAL[@]} != 2 )); then
        err "Positional form expects exactly 2 arguments: <ModuleName> <BundleIDPrefix>."
        usage >&2
        exit 2
    fi
    MODULE="${POSITIONAL[0]}"
    BUNDLE_PREFIX="${POSITIONAL[1]}"
    DISPLAY_NAME="$MODULE"
fi

if [[ -z "$MODULE" ]]; then
    err "--module (or positional <ModuleName>) is required."
    exit 2
fi

if [[ -n "$BUNDLE_ID" && -n "$BUNDLE_PREFIX" ]]; then
    err "Pass either --bundle-id or --bundle-prefix, not both."
    exit 2
fi

if [[ -z "$BUNDLE_ID" ]]; then
    if [[ -z "$BUNDLE_PREFIX" ]]; then
        err "Either --bundle-id or --bundle-prefix is required."
        exit 2
    fi
    BUNDLE_ID="${BUNDLE_PREFIX}.${MODULE}"
fi

if [[ -z "$DISPLAY_NAME" ]]; then
    DISPLAY_NAME="$MODULE"
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPS="$ROOT/Scripts/lib/template_ops.swift"
if [[ ! -f "$OPS" ]]; then
    err "Missing helper: $OPS"
    exit 1
fi

trap 'err "Interrupted. Exiting."; exit 130' INT TERM HUP

log "Rebranding template -> module=$MODULE, displayName=$DISPLAY_NAME, bundleID=$BUNDLE_ID"
swift "$OPS" rename \
    --root "$ROOT" \
    --module "$MODULE" \
    --bundle-id "$BUNDLE_ID" \
    --display-name "$DISPLAY_NAME"

echo
log "Rebrand complete: AppTemplate -> $MODULE ($BUNDLE_ID)"
echo "Next steps:"
echo "  swift build          # verify it compiles"
echo "  swift test           # verify tests pass"
echo "  git diff             # review the changes"
