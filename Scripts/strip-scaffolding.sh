#!/usr/bin/env bash
#
# Remove verified, unchanged template-owned scaffolding files (including Scripts/factory,
# Tools/FactoryCLI, Templates/, and template-only tests) and rewrite project docs/agent configs
# for the generated app. Never deletes user-created files in .cursor/, .opencode/, .grok/, .claude/,
# or elsewhere, and refuses to delete modified template-owned files unless --force is passed.
# Preserves runtime maintenance scripts and Scripts/lib/plist_tool.swift.
#
# Usage:
#   Scripts/strip-scaffolding.sh "<ModuleName>" \
#     [--display-name "<DisplayName>"] \
#     [--description "<Description>"] \
#     [--distribution direct|appstore] \
#     [--sandbox true|false] \
#     [--force]
#
set -euo pipefail

usage() {
    cat <<'EOF'
Usage:
  Scripts/strip-scaffolding.sh "<ModuleName>" \
    [--display-name "<DisplayName>"] \
    [--description "<Description>"] \
    [--distribution direct|appstore] \
    [--sandbox true|false] \
    [--force]
EOF
}

err() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; }
log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

if [[ $# -eq 0 ]]; then
    usage >&2
    exit 2
fi

APP=""
DISPLAY_NAME=""
HAS_DISPLAY_NAME=0
DESCRIPTION=""
HAS_DESCRIPTION=0
DISTRIBUTION=""
HAS_DISTRIBUTION=0
SANDBOX=""
HAS_SANDBOX=0
FORCE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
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
        --distribution)
            [[ $# -ge 2 ]] || { err "--distribution requires a value."; exit 2; }
            DISTRIBUTION="$2"; HAS_DISTRIBUTION=1; shift 2
            ;;
        --sandbox)
            [[ $# -ge 2 ]] || { err "--sandbox requires a value."; exit 2; }
            SANDBOX="$2"; HAS_SANDBOX=1; shift 2
            ;;
        --force)
            FORCE=1; shift
            ;;
        --*)
            err "Unknown argument: $1"
            usage >&2
            exit 2
            ;;
        *)
            if [[ -z "$APP" ]]; then
                APP="$1"
                shift
            else
                err "Unexpected positional argument: $1"
                usage >&2
                exit 2
            fi
            ;;
    esac
done

if [[ -z "$APP" ]]; then
    err "<ModuleName> is required."
    usage >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPS="$ROOT/Scripts/lib/template_ops.swift"
if [[ ! -f "$OPS" ]]; then
    err "Missing helper: $OPS"
    exit 1
fi

ARGS=(
    strip
    --root "$ROOT"
    --app "$APP"
)

if [[ "$HAS_DISPLAY_NAME" == "1" ]]; then
    ARGS+=(--display-name "$DISPLAY_NAME")
fi
if [[ "$HAS_DESCRIPTION" == "1" ]]; then
    ARGS+=(--description "$DESCRIPTION")
fi
if [[ "$HAS_DISTRIBUTION" == "1" ]]; then
    ARGS+=(--distribution "$DISTRIBUTION")
fi
if [[ "$HAS_SANDBOX" == "1" ]]; then
    ARGS+=(--sandbox "$SANDBOX")
fi
if [[ "$FORCE" == "1" ]]; then
    ARGS+=(--force)
fi

log "Stripping verified template scaffolding for $APP"
swift "$OPS" "${ARGS[@]}"

# Prune any empty nested scaffolding directories left behind (rmdir only — never deletes user files).
for empty_dir in \
    "Scripts/tests/fixtures/configs" \
    "Scripts/tests/fixtures" \
    "Scripts/tests" \
    "Templates/Presets/minimal/Sources/__MODULE__/Support" \
    "Templates/Presets/minimal/Sources/__MODULE__" \
    "Templates/Presets/minimal/Sources/__MODULE__Core/Support" \
    "Templates/Presets/minimal/Sources/__MODULE__Core" \
    "Templates/Presets/minimal/Sources" \
    "Templates/Presets/minimal/Tests/__MODULE__CoreTests" \
    "Templates/Presets/minimal/Tests/__MODULE__Tests" \
    "Templates/Presets/minimal/Tests" \
    "Templates/Presets/minimal" \
    "Templates/Presets" \
    "Templates/Recipes/Privacy/Sources/PrivacyRecipes" \
    "Templates/Recipes/Privacy/Sources" \
    "Templates/Recipes/Privacy/Tests/PrivacyRecipesTests" \
    "Templates/Recipes/Privacy/Tests" \
    "Templates/Recipes/Privacy" \
    "Templates/Recipes" \
    "Templates" \
    "Tools/FactoryCLI/Sources/FactoryCLI" \
    "Tools/FactoryCLI/Sources/FactoryCore" \
    "Tools/FactoryCLI/Sources" \
    "Tools/FactoryCLI/Tests/FactoryCLITests" \
    "Tools/FactoryCLI/Tests" \
    "Tools/FactoryCLI" \
    "Tools"; do
    if [[ -d "$ROOT/$empty_dir" && ! -L "$ROOT/$empty_dir" ]]; then
        rmdir "$ROOT/$empty_dir" 2>/dev/null || true
    fi
done
