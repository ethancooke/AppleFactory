#!/usr/bin/env bash
#
# Regression suite for Wave 1 / Task A1: Safe generation, literal text preservation,
# typed plist/sandbox round-trips, symlink/collision/dirty-file protection, and safe cleanup.
#
# Runs exclusively inside disposable mktemp -d workspaces and uses isolated SwiftPM scratch paths.
# Never mutates the upstream checkout or writes to the repo root's .build/ or dist/.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/Scripts/tests/lib-assertions.sh"
WORK_ROOT="$(mktemp -d)"
trap 'rm -rf "$WORK_ROOT"' EXIT

PASS_COUNT=0
FAIL_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '\033[1;32m[PASS]\033[0m %s\n' "$1"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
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

assert_contains_literal() {
    local file="$1" needle="$2" label="$3"
    if ! grep -Fq -- "$needle" "$file"; then
        printf '  missing literal string [%s] in %s\n' "$needle" "$file" >&2
        fail "$label"
    fi
}

assert_not_contains_literal() {
    local file="$1" needle="$2" label="$3"
    if grep -Fq -- "$needle" "$file"; then
        printf '  unexpected string [%s] found in %s\n' "$needle" "$file" >&2
        fail "$label"
    fi
}

# Copy only checked-in sources + intentional new files into a fresh temp dir.
# Never copies .git, .build, .swiftpm, dist, .opencode/node_modules, or roadmap.md.
new_fixture() {
    local name="$1"
    local dir="$WORK_ROOT/$name"
    copy_template_fixture "$ROOT" "$dir" || return 1
    printf '%s' "$dir"
}

# Deterministic content + structure fingerprint (follows no symlinks; records symlink targets).
tree_fingerprint() {
    local dir="$1"
    python3 - "$dir" <<'PY'
import hashlib, os, sys

root = sys.argv[1]
entries = []
for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
    dirnames.sort()
    filenames.sort()
    rel_dir = os.path.relpath(dirpath, root)
    for d in dirnames:
        full = os.path.join(dirpath, d)
        rel = os.path.normpath(os.path.join(rel_dir, d))
        if os.path.islink(full):
            entries.append(f"L {rel} -> {os.readlink(full)}")
        else:
            entries.append(f"D {rel}")
    for f in filenames:
        full = os.path.join(dirpath, f)
        rel = os.path.normpath(os.path.join(rel_dir, f))
        if os.path.islink(full):
            entries.append(f"L {rel} -> {os.readlink(full)}")
        else:
            h = hashlib.sha256(open(full, "rb").read()).hexdigest()
            entries.append(f"F {rel} {h}")

print(hashlib.sha256("\n".join(entries).encode("utf-8")).hexdigest())
PY
}

# ---------------------------------------------------------------------------
# 1. Direct plist_tool.swift contract tests
# ---------------------------------------------------------------------------
run_plist_tool_tests() {
    local dir="$WORK_ROOT/plist-tool"
    mkdir -p "$dir"
    cp "$ROOT/Resources/Info.plist" "$dir/Info.plist"
    cp "$ROOT/Resources/Entitlements.plist" "$dir/Entitlements.plist"
    local pt="$ROOT/Scripts/lib/plist_tool.swift"

    swift "$pt" validate "$dir/Info.plist"
    swift "$pt" validate "$dir/Entitlements.plist" --no-comments

    # Info.plist has an XML comment in upstream template; --no-comments must reject it.
    if swift "$pt" validate "$dir/Info.plist" --no-comments >/dev/null 2>&1; then
        fail "plist_tool validate --no-comments should reject Info.plist containing XML comment"
    fi

    # has exit codes: 0 present, 1 absent, 2 malformed
    swift "$pt" has "$dir/Info.plist" CFBundleIdentifier
    set +e
    swift "$pt" has "$dir/Info.plist" NonExistentKey
    local rc_absent=$?
    printf 'not a plist <<<' > "$dir/Broken.plist"
    swift "$pt" has "$dir/Broken.plist" CFBundleIdentifier >/dev/null 2>&1
    local rc_malformed=$?
    set -e
    assert_eq "$rc_absent" "1" "plist_tool has absent key returns 1"
    if [[ "$rc_malformed" -le 1 ]]; then
        fail "plist_tool has malformed plist must return >1 (got $rc_malformed)"
    fi

    # set-string with special characters
    local special='Organize notes & ideas. "Fast" | C:\path Café — naïve'
    swift "$pt" set-string "$dir/Info.plist" NSHumanReadableCopyright "$special"
    local got
    got="$(swift "$pt" get "$dir/Info.plist" NSHumanReadableCopyright)"
    assert_eq "$got" "$special" "plist_tool set-string preserves special characters literally"

    # set-bool absent -> false -> true -> false -> delete
    swift "$pt" set-bool "$dir/Entitlements.plist" com.apple.security.app-sandbox false --no-comments
    assert_eq "$(swift "$pt" get "$dir/Entitlements.plist" com.apple.security.app-sandbox)" "false" "plist_tool set-bool false"
    swift "$pt" set-bool "$dir/Entitlements.plist" com.apple.security.app-sandbox true --no-comments
    assert_eq "$(swift "$pt" get "$dir/Entitlements.plist" com.apple.security.app-sandbox)" "true" "plist_tool set-bool overwrites false->true"
    swift "$pt" set-bool "$dir/Entitlements.plist" com.apple.security.app-sandbox false --no-comments
    assert_eq "$(swift "$pt" get "$dir/Entitlements.plist" com.apple.security.app-sandbox)" "false" "plist_tool set-bool overwrites true->false"
    swift "$pt" delete "$dir/Entitlements.plist" com.apple.security.app-sandbox --no-comments
    if swift "$pt" has "$dir/Entitlements.plist" com.apple.security.app-sandbox; then
        fail "plist_tool delete should remove key"
    fi

    # XML comment rejection on Entitlements.plist
    cat > "$dir/Commented.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- forbidden comment -->
</dict>
</plist>
PLIST
    if swift "$pt" set-bool "$dir/Commented.plist" com.apple.security.app-sandbox true --no-comments >/dev/null 2>&1; then
        fail "plist_tool set-bool --no-comments should reject commented plist"
    fi

    plutil -lint "$dir/Info.plist" "$dir/Entitlements.plist" >/dev/null
    pass "1. plist_tool.swift contract (validate, get, has, set-string, set-bool, delete, comments, malformed)"
}

# ---------------------------------------------------------------------------
# 2. Literal special characters + no-repo + preservation + build/test
# ---------------------------------------------------------------------------
run_literal_preservation_and_build_test() {
    local fx
    fx="$(new_fixture "field-notes-preserved")"
    cd "$fx"

    # Seed custom user files across agent directories and unrelated user content.
    mkdir -p .cursor/rules .opencode .grok .claude Scripts/tests
    local custom_cursor='User custom cursor rule mentioning AppTemplate and com.example'
    local custom_opencode='User opencode notes & "quotes" | \slash'
    local custom_grok='User grok notes'
    local custom_claude='{"localOverride": true}'
    local unrelated_notes='AppTemplate and com.example and AppleFactory'
    local custom_test='#!/usr/bin/env bash
echo user test'

    printf '%s\n' "$custom_cursor" > .cursor/rules/my-custom.mdc
    printf '%s\n' "$custom_opencode" > .opencode/custom.txt
    printf '%s\n' "$custom_grok" > .grok/custom.txt
    printf '%s\n' "$custom_claude" > .claude/settings.local.json
    printf '%s\n' "$unrelated_notes" > notes.txt
    printf '%s\n' "$custom_test" > Scripts/tests/my-custom-test.sh

    local h_cursor h_opencode h_grok h_claude h_notes h_ctest
    h_cursor="$(shasum -a 256 .cursor/rules/my-custom.mdc | awk '{print $1}')"
    h_opencode="$(shasum -a 256 .opencode/custom.txt | awk '{print $1}')"
    h_grok="$(shasum -a 256 .grok/custom.txt | awk '{print $1}')"
    h_claude="$(shasum -a 256 .claude/settings.local.json | awk '{print $1}')"
    h_notes="$(shasum -a 256 notes.txt | awk '{print $1}')"
    h_ctest="$(shasum -a 256 Scripts/tests/my-custom-test.sh | awk '{print $1}')"

    local display_name='Field Notes'
    local module_name='FieldNotes'
    local bundle_id='dev.example.FieldNotes'
    local description='Organize notes & ideas. "Fast" | C:\path Café'
    local copyright='Moss & Pine'

    Scripts/rename.sh --module "$module_name" --bundle-id "$bundle_id" --display-name "$display_name" >/dev/null

    # Pre-seed com.apple.security.app-sandbox = false to prove finalize overwrites false -> true!
    swift Scripts/lib/plist_tool.swift set-bool Resources/Entitlements.plist com.apple.security.app-sandbox false --no-comments

    Scripts/finalize.sh \
        --app "$module_name" \
        --display-name "$display_name" \
        --description "$description" \
        --category "public.app-category.productivity" \
        --copyright "$copyright" \
        --distribution direct \
        --sandbox true >/dev/null

    # Check retained-mode state (after finalize, before strip):
    [[ ! -e .github/workflows/rebrand-smoke.yml ]] || fail "finalize must remove rebrand-smoke.yml"
    [[ ! -e .github/CODEOWNERS ]] || fail "finalize without --repo must remove .github/CODEOWNERS"
    assert_not_contains_literal .github/ISSUE_TEMPLATE/config.yml "ethancooke/AppleFactory" "no-repo config.yml has no template repo"
    assert_contains_literal .github/ISSUE_TEMPLATE/config.yml "blank_issues_enabled: true" "no-repo config.yml keeps blank_issues_enabled"
    assert_not_contains_literal README.md "ethancooke/AppleFactory" "no-repo README has no template repo"
    assert_not_contains_literal CONTRIBUTING.md "ethancooke/AppleFactory" "no-repo CONTRIBUTING has no template repo"
    assert_contains_literal NOTICE "This project was scaffolded from the AppleFactory macOS app template." "NOTICE keeps AppleFactory attribution"

    # Literal text checks before strip:
    assert_contains_literal README.md "# $display_name" "README heading has display name (pre-strip)"
    assert_contains_literal README.md "$description" "README preserves special-char description literally (pre-strip)"
    assert_contains_literal AGENTS.md "$description" "AGENTS preserves special-char description literally (pre-strip)"
    assert_contains_literal NOTICE "Copyright 2026 $copyright" "NOTICE preserves Moss & Pine literally"
    assert_contains_literal LICENSE "Copyright 2026 $copyright" "LICENSE preserves Moss & Pine literally"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist CFBundleName)" "$display_name" "Info.plist CFBundleName"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist CFBundleDisplayName)" "$display_name" "Info.plist CFBundleDisplayName"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist CFBundleExecutable)" "$module_name" "Info.plist CFBundleExecutable"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist CFBundleIdentifier)" "$bundle_id" "Info.plist CFBundleIdentifier"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist LSApplicationCategoryType)" "public.app-category.productivity" "Info.plist category"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist NSHumanReadableCopyright)" "Copyright 2026 Moss & Pine. Apache License 2.0." "Info.plist copyright literal"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Entitlements.plist com.apple.security.app-sandbox)" "true" "Entitlements sandbox overwritten false->true"

    # Now strip scaffolding (without re-passing --display-name/--description/--sandbox to test auto-preservation too)
    Scripts/strip-scaffolding.sh "$module_name" >/dev/null

    # Assert literal text still exact after strip:
    assert_contains_literal README.md "# $display_name" "README heading has display name (post-strip)"
    assert_contains_literal README.md "$description" "README preserves special-char description literally (post-strip)"
    assert_contains_literal AGENTS.md "$description" "AGENTS preserves special-char description literally (post-strip)"
    assert_contains_literal CLAUDE.md "**$display_name**" "CLAUDE.md has display name"

    # Assert ALL custom user files are byte-for-byte identical:
    assert_eq "$(shasum -a 256 .cursor/rules/my-custom.mdc | awk '{print $1}')" "$h_cursor" "custom cursor rule preserved byte-for-byte"
    assert_eq "$(shasum -a 256 .opencode/custom.txt | awk '{print $1}')" "$h_opencode" "custom opencode file preserved byte-for-byte"
    assert_eq "$(shasum -a 256 .grok/custom.txt | awk '{print $1}')" "$h_grok" "custom grok file preserved byte-for-byte"
    assert_eq "$(shasum -a 256 .claude/settings.local.json | awk '{print $1}')" "$h_claude" "custom claude local settings preserved byte-for-byte"
    assert_eq "$(shasum -a 256 notes.txt | awk '{print $1}')" "$h_notes" "unrelated notes.txt preserved byte-for-byte"
    assert_eq "$(shasum -a 256 Scripts/tests/my-custom-test.sh | awk '{print $1}')" "$h_ctest" "custom user test file preserved byte-for-byte"

    # Assert plist_tool.swift survived and template scaffolding was removed:
    [[ -f Scripts/lib/plist_tool.swift ]] || fail "Scripts/lib/plist_tool.swift must survive strip-scaffolding.sh"
    for removed in \
        .cursor/rules/finalize-template.mdc \
        .grok/skills/finalize-template/SKILL.md \
        .opencode/skills/finalize-template/SKILL.md \
        docs/FINALIZE.md \
        INSTRUCTIONS.md \
        Scripts/rename.sh \
        Scripts/finalize.sh \
        Scripts/setup.sh \
        Scripts/strip-scaffolding.sh \
        Scripts/test-rename.sh \
        Scripts/lib/template_ops.swift \
        Scripts/lib/template-manifest.json \
        Scripts/tests/test-a1-safe-setup.sh; do
        [[ ! -e "$removed" ]] || fail "scaffolding file should have been removed: $removed"
    done
    # Empty subdirectories pruned while parent dirs with custom files survive:
    [[ ! -d .grok/skills ]] || fail "empty .grok/skills should be pruned"
    [[ ! -d .opencode/skills ]] || fail "empty .opencode/skills should be pruned"

    # Validate JSON & plists:
    python3 -m json.tool opencode.json >/dev/null
    python3 -m json.tool .claude/settings.json >/dev/null
    assert_not_contains_literal opencode.json "test-rename.sh" "opencode.json scrubbed test-rename.sh"
    assert_not_contains_literal .claude/settings.json "test-rename.sh" ".claude/settings.json scrubbed test-rename.sh"
    plutil -lint Resources/Info.plist Resources/Entitlements.plist >/dev/null

    # Build and test generated app in isolated scratch path!
    local scratch="$WORK_ROOT/scratch-fieldnotes"
    swift build --scratch-path "$scratch" >/dev/null
    swift test --scratch-path "$scratch" >/dev/null

    pass "2. Literal special chars, preservation, no-repo cleanup, strip-scaffolding, and swift build/test ($module_name)"
}

# ---------------------------------------------------------------------------
# 3. Clean strip (without custom files) prunes empty tool dirs completely
# ---------------------------------------------------------------------------
run_clean_prune_and_with_repo_test() {
    local fx
    fx="$(new_fixture "clean-with-repo")"
    cd "$fx"

    # Test legacy 2-arg positional rename.sh compatibility too!
    Scripts/rename.sh "DeskPad" "com.acme" >/dev/null
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist CFBundleIdentifier)" "com.acme.DeskPad" "legacy positional rename bundleID"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist CFBundleDisplayName)" "DeskPad" "legacy positional rename displayName"

    # Test with --repo + sandbox=false direct profile
    Scripts/finalize.sh \
        --app "DeskPad" \
        --repo "acme/deskpad" \
        --category "public.app-category.utilities" \
        --copyright "Acme Inc." \
        --distribution direct \
        --sandbox false >/dev/null

    assert_contains_literal .github/CODEOWNERS "* @acme" "with-repo CODEOWNERS updated"
    assert_not_contains_literal .github/CODEOWNERS "@ethancooke" "with-repo CODEOWNERS removes @ethancooke"
    assert_contains_literal .github/ISSUE_TEMPLATE/config.yml "acme/deskpad" "with-repo ISSUE_TEMPLATE updated"
    assert_not_contains_literal .github/ISSUE_TEMPLATE/config.yml "ethancooke/AppleFactory" "with-repo ISSUE_TEMPLATE removes template repo"
    [[ ! -e .github/workflows/rebrand-smoke.yml ]] || fail "with-repo finalize removes rebrand-smoke.yml"
    assert_contains_literal NOTICE "This project was scaffolded from the AppleFactory macOS app template." "with-repo NOTICE keeps attribution"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Info.plist NSHumanReadableCopyright)" "Copyright 2026 Acme Inc. Apache License 2.0." "trailing-period copyright avoids double period"
    assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Entitlements.plist com.apple.security.app-sandbox)" "false" "direct unsandboxed writes false"

    Scripts/strip-scaffolding.sh "DeskPad" >/dev/null
    assert_contains_literal AGENTS.md "non-sandboxed" "AGENTS.md reflects unsandboxed posture"
    [[ ! -d .cursor ]] || fail "empty .cursor should be pruned"
    [[ ! -d .grok ]] || fail "empty .grok should be pruned"
    [[ ! -d .opencode ]] || fail "empty .opencode should be pruned"
    [[ ! -d Scripts/tests ]] || fail "empty Scripts/tests should be pruned"
    [[ -d .claude ]] && [[ -f .claude/settings.json ]] || fail ".claude/settings.json should remain"
    [[ -f Scripts/lib/plist_tool.swift ]] || fail "plist_tool.swift must remain"

    pass "3. Legacy positional rename, with-repo ownership, direct sandbox=false, and empty-dir pruning"
}

# ---------------------------------------------------------------------------
# 4. Invalid bundle IDs, module names, categories, distributions, plists,
#    collisions, and symlinks — EVERY case must fail with ZERO mutations!
# ---------------------------------------------------------------------------
assert_fails_unchanged() {
    local fx="$1" label="$2"
    shift 2
    local before after
    before="$(tree_fingerprint "$fx")"
    if ( cd "$fx" && "$@" ) >/dev/null 2>&1; then
        fail "$label (expected failure, but succeeded)"
    fi
    after="$(tree_fingerprint "$fx")"
    assert_eq "$after" "$before" "$label left workspace byte-for-byte unchanged"
}

run_negative_preflight_tests() {
    local fx
    fx="$(new_fixture "negative-rename")"

    # Invalid bundle IDs even when module name is legal (My_App)
    assert_fails_unchanged "$fx" "reject underscore bundle ID via --bundle-id" \
        Scripts/rename.sh --module "My_App" --bundle-id "com.example.My_App"
    assert_fails_unchanged "$fx" "reject underscore bundle ID via positional prefix + My_App" \
        Scripts/rename.sh "My_App" "com.example"
    assert_fails_unchanged "$fx" "reject double-dot bundle ID" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "com.example..App"
    assert_fails_unchanged "$fx" "reject single-label bundle ID" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "singlelabel"
    assert_fails_unchanged "$fx" "reject leading-hyphen segment bundle ID" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "-bad.id"
    assert_fails_unchanged "$fx" "reject trailing-hyphen segment bundle ID" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "com.bad-.id"

    assert_fails_unchanged "$fx" "reject framework shadowing in legacy rename" \
        Scripts/rename.sh --module SwiftUI --bundle-id dev.example.App
    assert_eq "$(swift "$fx/Scripts/lib/template_ops.swift" suggest-module-name 'SwiftUI')" SwiftUIApp "safe framework suggestion"

    # Invalid Swift module names
    assert_fails_unchanged "$fx" "reject reserved Swift keyword 'class'" \
        Scripts/rename.sh --module "class" --bundle-id "dev.example.App"
    assert_fails_unchanged "$fx" "reject hyphenated module name" \
        Scripts/rename.sh --module "Field-Notes" --bundle-id "dev.example.FieldNotes"
    assert_fails_unchanged "$fx" "reject blank display name" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "dev.example.FieldNotes" --display-name "   "

    # Target directory collision
    local fx_col
    fx_col="$(new_fixture "negative-collision")"
    mkdir -p "$fx_col/Sources/FieldNotes"
    printf 'existing\n' > "$fx_col/Sources/FieldNotes/Keep.swift"
    assert_fails_unchanged "$fx_col" "reject target directory collision" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "dev.example.FieldNotes"

    # Symlink in owned path (both top-level owned file and inside Sources/AppTemplate)
    local fx_sym
    fx_sym="$(new_fixture "negative-symlink")"
    printf 'outside\n' > "$WORK_ROOT/outside-target.txt"
    rm -f "$fx_sym/README.md"
    ln -s "$WORK_ROOT/outside-target.txt" "$fx_sym/README.md"
    assert_fails_unchanged "$fx_sym" "reject symlinked owned file README.md" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "dev.example.FieldNotes"

    local fx_sym2
    fx_sym2="$(new_fixture "negative-symlink-src")"
    ln -s "$WORK_ROOT/outside-target.txt" "$fx_sym2/Sources/AppTemplate/EvilLink.swift"
    assert_fails_unchanged "$fx_sym2" "reject symlink inside Sources/AppTemplate" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "dev.example.FieldNotes"

    # Malformed Info.plist in rename
    local fx_badinfo
    fx_badinfo="$(new_fixture "negative-badinfo")"
    printf 'not xml plist\n' > "$fx_badinfo/Resources/Info.plist"
    assert_fails_unchanged "$fx_badinfo" "reject malformed Info.plist in rename" \
        Scripts/rename.sh --module "FieldNotes" --bundle-id "dev.example.FieldNotes"

    # Prepare a renamed fixture for finalize preflight failure tests
    local fx_fin
    fx_fin="$(new_fixture "negative-finalize")"
    ( cd "$fx_fin" && Scripts/rename.sh --module "FieldNotes" --bundle-id "dev.example.FieldNotes" --display-name "Field Notes" >/dev/null )

    assert_fails_unchanged "$fx_fin" "reject invalid category" \
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.invalid-xyz"
    assert_fails_unchanged "$fx_fin" "reject invalid distribution" \
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.productivity" --distribution "homebrew"
    assert_fails_unchanged "$fx_fin" "reject conflicting appstore + sandbox=false" \
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.productivity" --distribution appstore --sandbox false
    assert_fails_unchanged "$fx_fin" "reject placeholder OWNER repo" \
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.productivity" --repo "OWNER/FieldNotes"

    # XML comment in Entitlements.plist
    local fx_comm
    fx_comm="$(new_fixture "negative-ent-comment")"
    ( cd "$fx_comm" && Scripts/rename.sh "FieldNotes" "dev.example" >/dev/null )
    cat > "$fx_comm/Resources/Entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- forbidden xml comment -->
</dict>
</plist>
PLIST
    assert_fails_unchanged "$fx_comm" "reject XML comment in Entitlements.plist" \
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.productivity"

    # Malformed Entitlements.plist
    local fx_badent
    fx_badent="$(new_fixture "negative-ent-malformed")"
    ( cd "$fx_badent" && Scripts/rename.sh "FieldNotes" "dev.example" >/dev/null )
    printf '<plist><broken\n' > "$fx_badent/Resources/Entitlements.plist"
    assert_fails_unchanged "$fx_badent" "reject malformed Entitlements.plist" \
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.productivity"

    # App Store with pre-existing false sandbox succeeds and sets true
    local fx_store
    fx_store="$(new_fixture "appstore-sandbox-overwrite")"
    (
        cd "$fx_store"
        Scripts/rename.sh "FieldNotes" "dev.example" >/dev/null
        swift Scripts/lib/plist_tool.swift set-bool Resources/Entitlements.plist com.apple.security.app-sandbox false --no-comments
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.productivity" --distribution appstore --sandbox true >/dev/null
        assert_eq "$(swift Scripts/lib/plist_tool.swift get Resources/Entitlements.plist com.apple.security.app-sandbox)" "true" "appstore overwrote false->true"
    )

    pass "4. All negative preflight checks (invalid IDs, keywords, categories, profiles, plists, collisions, symlinks) leave zero mutations"
}

# ---------------------------------------------------------------------------
# 5. Modified template-owned file protection in strip-scaffolding.sh
# ---------------------------------------------------------------------------
run_modified_scaffolding_protection_test() {
    local fx
    fx="$(new_fixture "modified-scaffolding")"
    (
        cd "$fx"
        Scripts/rename.sh "FieldNotes" "dev.example" >/dev/null
        Scripts/finalize.sh --app FieldNotes --category "public.app-category.productivity" >/dev/null
        printf '\n# Local user note\n' >> docs/FINALIZE.md
        printf '\n# Local cursor tweak\n' >> .cursor/rules/finalize-template.mdc
    )

    local before after err_out
    before="$(tree_fingerprint "$fx")"
    set +e
    err_out="$(cd "$fx" && Scripts/strip-scaffolding.sh "FieldNotes" 2>&1)"
    local rc=$?
    set -e

    if [[ "$rc" -eq 0 ]]; then
        fail "strip-scaffolding.sh must refuse when template-owned files are modified"
    fi
    after="$(tree_fingerprint "$fx")"
    assert_eq "$after" "$before" "strip-scaffolding refusal left workspace byte-for-byte unchanged"

    printf '%s\n' "$err_out" | grep -Fq "docs/FINALIZE.md" \
        || fail "refusal error must name docs/FINALIZE.md"
    printf '%s\n' "$err_out" | grep -Fq ".cursor/rules/finalize-template.mdc" \
        || fail "refusal error must name .cursor/rules/finalize-template.mdc"

    # --force overrides cleanly when explicitly requested
    ( cd "$fx" && Scripts/strip-scaffolding.sh "FieldNotes" --force >/dev/null )
    [[ ! -e "$fx/docs/FINALIZE.md" ]] || fail "--force should remove docs/FINALIZE.md"
    [[ -f "$fx/Scripts/lib/plist_tool.swift" ]] || fail "--force must still preserve plist_tool.swift"

    pass "5. Modified template-owned file protection refuses cleanly without deleting anything (and --force overrides)"
}

# ---------------------------------------------------------------------------
# 6. setup.sh cancellation leaves workspace unchanged
# ---------------------------------------------------------------------------
run_setup_cancellation_test() {
    local fx
    fx="$(new_fixture "setup-cancel")"
    local before after
    before="$(tree_fingerprint "$fx")"

    (
        cd "$fx"
        printf '%s\n' \
            'Field Notes' \
            'FieldNotes' \
            'dev.example.FieldNotes' \
            'Organize notes & ideas.' \
            'public.app-category.productivity' \
            'direct' \
            'true' \
            'Moss & Pine' \
            '' \
            'n' \
            | Scripts/setup.sh >/dev/null 2>&1
    )

    after="$(tree_fingerprint "$fx")"
    assert_eq "$after" "$before" "setup.sh decline at confirmation left workspace byte-for-byte unchanged"

    # Also test invalid bundle ID in setup.sh fails before touching anything
    if (
        cd "$fx"
        printf '%s\n' \
            'My_App' \
            'My_App' \
            'com.example.My_App' \
            | Scripts/setup.sh >/dev/null 2>&1
    ); then
        fail "setup.sh should reject invalid underscore bundle ID"
    fi
    after="$(tree_fingerprint "$fx")"
    assert_eq "$after" "$before" "setup.sh validation failure left workspace byte-for-byte unchanged"

    pass "6. setup.sh cancellation and preflight validation failure leave workspace untouched"
}

expect_setup_refusal() {
    local fx="$1" config="$2" expected="$3" before
    before="$(tree_fingerprint "$fx")"
    if "$ROOT/Scripts/factory" apply-in-place --root "$fx" --config "$config" --json >"$WORK_ROOT/error.json"; then
        fail "In-place setup should have refused $expected"
    fi
    assert_contains_literal "$WORK_ROOT/error.json" "$expected" "Expected refusal for $expected"
    assert_eq "$(tree_fingerprint "$fx")" "$before" "Failure changed the checkout ($expected)"
}

run_transaction_tests() {
    local fx config before tree pid rel
    export APPLEFACTORY_CLI_CACHE="$WORK_ROOT/cli-cache"
    fx="$(new_fixture transaction)"
    config="$ROOT/Scripts/tests/fixtures/configs/minimal-direct-sandboxed.json"
    mkdir "$fx/.git"
    printf 'synthetic git sentinel\n' > "$fx/.git/keep"
    printf 'unrelated note\n' > "$fx/UserNotes.md"
    before="$(tree_fingerprint "$fx")"

    assert_fails_unchanged "$fx" "retired cleanup cannot bypass setup preflight" \
        Scripts/factory strip-in-place --root "$fx" --config "$config" --force
    assert_fails_unchanged "$fx" "legacy cleanup refuses unrenamed checkout" \
        Scripts/strip-scaffolding.sh FieldNotes
    assert_fails_unchanged "$fx" "legacy finalize refuses unrenamed checkout" \
        Scripts/finalize.sh --app FieldNotes --category public.app-category.utilities

    for tree in Sources/AppTemplate Sources/AppTemplateCore Tests/AppTemplateTests Tests/AppTemplateCoreTests; do
        printf 'preserve me\n' > "$fx/$tree/KeepMe.txt"
        expect_setup_refusal "$fx" "$config" setup.extra_source
        rm "$fx/$tree/KeepMe.txt"
    done
    for rel in README.md Scripts/setup.sh Resources/Info.plist Sources/AppTemplate/ContentView.swift; do
        printf '\nlocal edit\n' >> "$fx/$rel"
        expect_setup_refusal "$fx" "$config" setup.modified_input
        cp -p "$ROOT/$rel" "$fx/$rel"
    done
    mkdir "$fx/Sources/FieldNotes"
    expect_setup_refusal "$fx" "$config" setup.target_collision
    rmdir "$fx/Sources/FieldNotes"
    mv "$fx/Resources" "$WORK_ROOT/original-resources"
    ln -s "$WORK_ROOT/original-resources" "$fx/Resources"
    expect_setup_refusal "$fx" "$config" path.symlink_forbidden
    unlink "$fx/Resources"
    mv "$WORK_ROOT/original-resources" "$fx/Resources"

    APPLEFACTORY_FAIL_AFTER_STAGE=1 expect_setup_refusal "$fx" "$config" init.fault_injected
    mkdir "$WORK_ROOT/fake-tools"
    cat >"$WORK_ROOT/fake-tools/swift" <<'STUB'
#!/bin/bash
if [[ "$1" == build && "$PWD" == */.applefactory-*/project ]]; then
    echo "Simulated staged build failure"
    exit 42
fi
exec "$REAL_SWIFT" "$@"
STUB
    chmod +x "$WORK_ROOT/fake-tools/swift"
    REAL_SWIFT="$(command -v swift)" PATH="$WORK_ROOT/fake-tools:$PATH" expect_setup_refusal "$fx" "$config" setup.verify_failed
    assert_not_contains_literal "$WORK_ROOT/error.json" "Simulated staged build failure" "Verification diagnostics leaked build output"

    "$ROOT/Scripts/factory" apply-in-place --dry-run --root "$fx" --config "$config" --json >"$WORK_ROOT/preview.json"
    python3 - "$WORK_ROOT/preview.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1]))["plan"]
assert plan["dryRun"]
assert "README.md" in plan["filesToUpdate"]
assert "Sources/AppTemplate/AppTemplateApp.swift" in plan["filesToRemove"]
assert "Sources/FieldNotes/FieldNotesApp.swift" in plan["filesToCreate"]
assert not any("UserNotes.md" in plan[k] or ".git/keep" in plan[k] for k in ("filesToUpdate","filesToRemove","filesToCreate"))
PY
    assert_eq "$(tree_fingerprint "$fx")" "$before" "Preview changed the checkout"

    local conflict
    conflict="$(new_fixture concurrent-edit)"
    for tree in "$fx" "$conflict"; do
        APPLEFACTORY_PAUSE_DURING_COMMIT=1 "$ROOT/Scripts/factory" apply-in-place --root "$tree" --config "$config" --json >"$WORK_ROOT/interrupt.json" &
        pid=$!
        for ((i=0; i<1800; i++)); do
            [[ -f "$tree/Sources/FieldNotes/ContentView.swift" ]] && break
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.1
        done
        if [[ "$tree" == "$conflict" ]]; then
            printf 'local concurrent edit\n' >> "$tree/Sources/FieldNotes/ContentView.swift"
        fi
        kill -TERM "$pid" || fail "Could not interrupt commit"
        if wait "$pid"; then fail "Interrupted commit unexpectedly succeeded"; fi
        if [[ "$tree" == "$conflict" ]]; then
            assert_contains_literal "$WORK_ROOT/interrupt.json" "setup.rollback_blocked" "Expected protected recovery"
            assert_contains_literal "$tree/Sources/FieldNotes/ContentView.swift" "local concurrent edit" "Rollback discarded a concurrent edit"
        else
            assert_contains_literal "$WORK_ROOT/interrupt.json" "setup.interrupted" "Commit interruption was handled"
            if compgen -G "$WORK_ROOT/.applefactory-*" >/dev/null; then fail "Left transaction staging behind"; fi
        fi
    done
    assert_eq "$(tree_fingerprint "$fx")" "$before" "Interrupted commit did not restore the checkout"

    printf '%s\n' 'Field Notes' 'FieldNotes' 'dev.example.FieldNotes' '' '' 'direct' 'true' '' '' 'y' \
        | "$fx/Scripts/setup.sh" >"$WORK_ROOT/default.log" 2>&1
    [[ -f "$WORK_ROOT/FieldNotes/Sources/FieldNotes/FieldNotesApp.swift" ]] || fail "Setup did not default to a sibling"
    assert_eq "$(tree_fingerprint "$fx")" "$before" "Default setup modified its source template"

    python3 - "$config" "$WORK_ROOT/desktop.json" <<'PY'
import json, sys
config = json.load(open(sys.argv[1]))
config.update(preset="desktop", integrations=["appIntents", "onDeviceSummarization"], distribution="appstore")
with open(sys.argv[2], "w") as f:
    json.dump(config, f)
PY
    config="$WORK_ROOT/desktop.json"
    "$ROOT/Scripts/factory" init --config "$config" --destination "$WORK_ROOT/desktop" >/dev/null
    "$ROOT/Scripts/factory" apply-in-place --root "$fx" --config "$config" >/dev/null
    assert_eq "$(cat "$fx/.git/keep")" "synthetic git sentinel" "Git data changed"
    assert_eq "$(cat "$fx/UserNotes.md")" "unrelated note" "Local note changed"
    diff -r -x .git -x UserNotes.md "$WORK_ROOT/desktop" "$fx" || fail "In-place and destination generation diverged"
    python3 - "$fx/Resources/Info.plist" <<'PY'
import plistlib, sys
profile = plistlib.load(open(sys.argv[1], "rb"))
assert profile["AppleFactoryDistribution"] == "appstore"
assert profile["AppleFactorySandbox"] is True
PY
    pass "7. Transactional setup preflight, failure, SIGTERM rollback, sibling default and integrated desktop parity"
}

run_transaction_tests
if [[ "${1:-}" == "--transaction-only" ]]; then exit 0; fi
run_plist_tool_tests
run_literal_preservation_and_build_test
run_clean_prune_and_with_repo_test
run_negative_preflight_tests
run_modified_scaffolding_protection_test
run_setup_cancellation_test

echo
printf '\033[1;32mAll %d A1 regression test groups passed.\033[0m\n' "$PASS_COUNT"
