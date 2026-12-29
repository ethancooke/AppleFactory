#!/usr/bin/env bash
#
# Add a macOS 14+ capability to the app using the single-source capability catalog
# (Scripts/lib/capabilities.json) and typed transactional writer (Scripts/lib/privacy_tool.swift).
#
# Usage:
#   Scripts/add-permission.sh --list [--json]
#   Scripts/add-permission.sh --remove <permission> [--json]
#   Scripts/add-permission.sh --sync-disclosures [--json]
#   Scripts/add-permission.sh <permission> ["one-sentence reason"] [--replace-conflict] [--sandbox true|false] [--distribution direct|appstore] [--json]
#
# Standalone in generated apps: depends only on Scripts/lib/privacy_tool.swift and
# Scripts/lib/capabilities.json.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOL="$SCRIPT_DIR/lib/privacy_tool.swift"
CATALOG="$SCRIPT_DIR/lib/capabilities.json"

usage() {
    cat <<'EOF'
usage: Scripts/add-permission.sh --list [--json]
       Scripts/add-permission.sh --remove <permission> [--json]
       Scripts/add-permission.sh --sync-disclosures [--json]
       Scripts/add-permission.sh <permission> ["one-sentence reason"] [--replace-conflict] [--sandbox true|false] [--distribution direct|appstore] [--json]
EOF
}

if [[ ! -f "$TOOL" ]]; then
    echo "ERROR: Missing helper $TOOL" >&2
    exit 2
fi
if [[ ! -f "$CATALOG" ]]; then
    echo "ERROR: Missing capability catalog $CATALOG" >&2
    exit 2
fi

if [[ $# -eq 0 ]]; then
    usage >&2
    exit 2
fi

ACTION=add
case "$1" in
    --remove)
        [[ $# -ge 2 && "$2" != -* ]] || { usage >&2; exit 2; }
        ACTION=remove
        shift
        ;;
    --sync-disclosures)
        [[ $# -eq 1 || ( $# -eq 2 && "$2" == --json ) ]] || { usage >&2; exit 2; }
        shift
        exec swift "$TOOL" sync-disclosures --root "$ROOT" --catalog "$CATALOG" "$@"
        ;;
    -h|--help)
        usage
        exit 0
        ;;
    --list)
        shift
        LIST_ARGS=(list --catalog "$CATALOG")
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --json)
                    LIST_ARGS+=(--format json)
                    ;;
                --format)
                    [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --format" >&2; exit 2; }
                    LIST_ARGS+=(--format "$2")
                    shift
                    ;;
                *)
                    echo "ERROR: Unknown option '$1' for --list" >&2
                    exit 2
                    ;;
            esac
            shift
        done
        exec swift "$TOOL" "${LIST_ARGS[@]}"
        ;;
esac

PERM="$1"
shift

REASON=""
HAS_REASON=0
EXTRA_ARGS=()

# If the next argument does not start with '-', treat it as the positional usage-description reason.
if [[ $# -gt 0 && "$1" != -* ]]; then
    REASON="$1"
    HAS_REASON=1
    shift
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --replace-conflict)
            EXTRA_ARGS+=(--replace-conflict)
            ;;
        --json)
            EXTRA_ARGS+=(--format json)
            ;;
        --format)
            [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --format" >&2; exit 2; }
            EXTRA_ARGS+=(--format "$2")
            shift
            ;;
        --sandbox)
            [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --sandbox" >&2; exit 2; }
            EXTRA_ARGS+=(--sandbox "$2")
            shift
            ;;
        --distribution)
            [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --distribution" >&2; exit 2; }
            EXTRA_ARGS+=(--distribution "$2")
            shift
            ;;
        --reason)
            [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --reason" >&2; exit 2; }
            REASON="$2"
            HAS_REASON=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument '$1'" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

ADD_ARGS=("$ACTION" --root "$ROOT" --catalog "$CATALOG" --id "$PERM")
if [[ "$HAS_REASON" -eq 1 ]]; then
    ADD_ARGS+=(--reason "$REASON")
fi
if [[ ${#EXTRA_ARGS[@]} -gt 0 ]]; then
    ADD_ARGS+=("${EXTRA_ARGS[@]}")
fi

exec swift "$TOOL" "${ADD_ARGS[@]}"
