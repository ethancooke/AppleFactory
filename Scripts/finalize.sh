#!/usr/bin/env bash
#
# Post-rename finalization for a freshly cloned AppleFactory template.
# Run AFTER Scripts/rename.sh (or prefer `Scripts/factory init --config <file> --destination <path>`).
# Updates category, copyright holder, display name, description, distribution/sandbox entitlements,
# and repository ownership safely via structured writers.
#
# Usage:
#   Scripts/finalize.sh \
#     --app "<ModuleName>" \
#     --category "<LSApplicationCategoryType>" \
#     [--display-name "<DisplayName>"] \
#     [--description "<Description>"] \
#     [--repo "<owner/repo>"] \
#     [--copyright "<CopyrightHolder>"] \
#     [--distribution direct|appstore] \
#     [--sandbox true|false]
#
set -euo pipefail

usage() {
    cat <<'EOF'
Usage:
  Scripts/finalize.sh \
    --app "<ModuleName>" \
    --category "<LSApplicationCategoryType>" \
    [--display-name "<DisplayName>"] \
    [--description "<Description>"] \
    [--repo "<owner/repo>"] \
    [--copyright "<CopyrightHolder>"] \
    [--distribution direct|appstore] \
    [--sandbox true|false]

Defaults:
  --distribution  direct
  --sandbox       true  (required when --distribution appstore)
  --repo          omitted (removes template CODEOWNERS and cleans template repo links)
EOF
}

err() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; }
log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

APP=""
DISPLAY_NAME=""
HAS_DISPLAY_NAME=0
DESCRIPTION=""
HAS_DESCRIPTION=0
REPO=""
CATEGORY=""
COPYRIGHT=""
HAS_COPYRIGHT=0
DISTRIBUTION="direct"
SANDBOX="true"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            [[ $# -ge 2 ]] || { err "--app requires a value."; exit 2; }
            APP="$2"; shift 2
            ;;
        --display-name)
            [[ $# -ge 2 ]] || { err "--display-name requires a value."; exit 2; }
            DISPLAY_NAME="$2"; HAS_DISPLAY_NAME=1; shift 2
            ;;
        --description)
            [[ $# -ge 2 ]] || { err "--description requires a value."; exit 2; }
            DESCRIPTION="$2"; HAS_DESCRIPTION=1; shift 2
            ;;
        --repo)
            [[ $# -ge 2 ]] || { err "--repo requires a value."; exit 2; }
            REPO="$2"; shift 2
            ;;
        --category)
            [[ $# -ge 2 ]] || { err "--category requires a value."; exit 2; }
            CATEGORY="$2"; shift 2
            ;;
        --copyright)
            [[ $# -ge 2 ]] || { err "--copyright requires a value."; exit 2; }
            COPYRIGHT="$2"; HAS_COPYRIGHT=1; shift 2
            ;;
        --distribution)
            [[ $# -ge 2 ]] || { err "--distribution requires a value."; exit 2; }
            DISTRIBUTION="$2"; shift 2
            ;;
        --sandbox)
            [[ $# -ge 2 ]] || { err "--sandbox requires a value."; exit 2; }
            SANDBOX="$2"; shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            err "Unknown argument: $1"
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$APP" || -z "$CATEGORY" ]]; then
    err "--app and --category are required."
    usage >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPS="$ROOT/Scripts/lib/template_ops.swift"
if [[ ! -f "$OPS" ]]; then
    err "Missing helper: $OPS"
    exit 1
fi

trap 'err "Interrupted. Exiting."; exit 130' INT TERM HUP

ARGS=(
    finalize
    --root "$ROOT"
    --app "$APP"
    --category "$CATEGORY"
    --distribution "$DISTRIBUTION"
    --sandbox "$SANDBOX"
)

if [[ "$HAS_DISPLAY_NAME" == "1" ]]; then
    ARGS+=(--display-name "$DISPLAY_NAME")
fi
if [[ "$HAS_DESCRIPTION" == "1" ]]; then
    ARGS+=(--description "$DESCRIPTION")
fi
if [[ -n "$REPO" ]]; then
    ARGS+=(--repo "$REPO")
fi
if [[ "$HAS_COPYRIGHT" == "1" ]]; then
    ARGS+=(--copyright "$COPYRIGHT")
fi

log "Finalizing $APP (category=$CATEGORY, distribution=$DISTRIBUTION, sandbox=$SANDBOX)"
swift "$OPS" "${ARGS[@]}"

echo
log "Finalization complete. Verify it builds:"
echo "  swift build && swift test"
