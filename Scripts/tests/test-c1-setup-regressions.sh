#!/usr/bin/env bash
#
# Wave 1 (C1) setup, finalization, and template-intent regression suite.
#
# Runs every mutating test inside fresh disposable temporary directories (never mutating the
# upstream checkout or writing to repo-root .build/ or dist/).
#
# Cases:
#   case1  Direct smoke / stripped scaffolding (custom user files preserved, sandbox default true)
#   case2  Retained scaffolding, no repo, unsandboxed direct (distinct display/module/bundle ID,
#          template-only CI removed, CODEOWNERS omitted, setup.sh rerun refused)
#   case3  Interactive Scripts/setup.sh via piped stdin (cancel leaves workspace untouched;
#          accept produces building, verified app)
#   case4  Upstream agent intent guards, tightened allowlists, and upstream markdown links
#   case5  Assertion library negative & positive unit self-checks (synthetic fixtures)
#
#   case6  Legacy App Store profile persists through cleanup, conflicting flags fail closed
#
# Usage:
#   Scripts/tests/test-c1-setup-regressions.sh            # run all cases
#   Scripts/tests/test-c1-setup-regressions.sh case4      # run one or more named cases
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=Scripts/tests/lib-assertions.sh
source "$ROOT/Scripts/tests/lib-assertions.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

PASSED=0
FAILED=0
FAILED_NAMES=()

section() {
    printf '\n\033[1;34m==> %s\033[0m\n' "$*"
}

seed_custom_user_files() {
    local fixture="$1"
    mkdir -p "$fixture/.cursor/rules" "$fixture/.claude" "$fixture/.opencode" "$fixture/.grok"
    cat > "$fixture/.cursor/rules/custom-user.mdc" <<'EOF'
---
description: User custom Cursor rule that must never be deleted by template tooling.
alwaysApply: false
---
Keep this file byte-for-byte intact. Mentions AppTemplate intentionally.
EOF
    printf 'Personal Claude note mentioning AppTemplate and com.example.\n' > "$fixture/.claude/custom-user-notes.md"
    printf 'Custom opencode user data.\n' > "$fixture/.opencode/custom-user-config.txt"
    printf 'Custom grok user data.\n' > "$fixture/.grok/custom-user-note.txt"
    printf '# User Notes\n\nReferences AppTemplate as unrelated user prose.\n' > "$fixture/UserNotes.md"
}

run_setup_with_pipe() {
    local fixture="$1"
    local mode="$2" # cancel | accept
    python3 - "$fixture" "$mode" <<'PY'
import os
import select
import subprocess
import sys
import time

fixture, mode = sys.argv[1], sys.argv[2]

env = os.environ.copy()
# Avoid interactive gh auth or global git hooks interfering inside disposable fixture.
env["GIT_TERMINAL_PROMPT"] = "0"

proc = subprocess.Popen(
    ["bash", "Scripts/setup.sh", "--in-place"],
    cwd=fixture,
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    env=env,
    bufsize=0,
)

os.set_blocking(proc.stdout.fileno(), False)
os.set_blocking(proc.stderr.fileno(), False)

stdout_buf = bytearray()
stderr_buf = bytearray()
pending_err = ""
transcript = []
deadline = time.monotonic() + 240.0

def choose_answer(prompt_line: str) -> str:
    low = prompt_line.lower()
    if "proceed" in low:
        return "y" if mode == "accept" else "n"
    if "scaffolding" in low:
        return "y"
    if "git history" in low or "create github" in low or "push" in low:
        return "n"
    if "display name" in low:
        return "PipeNotes"
    if "module" in low or "app name" in low:
        return "PipeNotes"
    if "full reverse-dns" in low or ("bundle id" in low and "bundle id prefix" not in low):
        return "com.pipetest.PipeNotes"
    if "prefix" in low:
        return "com.pipetest"
    if "bundle identifier" in low:
        return "com.pipetest.PipeNotes"
    if "description" in low:
        return "Notes & ideas."
    if "category" in low:
        return "public.app-category.utilities"
    if "distribution" in low:
        return "direct"
    if "sandbox" in low:
        if "[y/n]" in low or "[n/y]" in low:
            return "y"
        return "true"
    if "copyright" in low:
        return "Pipe Test"
    if "github" in low or "owner/repo" in low:
        return "pipetest/PipeNotes"
    # Safe fallback: accept default / No
    return ""

while True:
    if time.monotonic() > deadline:
        proc.kill()
        print("[FAIL] setup.sh timed out. Transcript:\n" + "\n".join(transcript), file=sys.stderr)
        sys.exit(124)

    rlist = [s for s in (proc.stdout, proc.stderr) if not s.closed]
    ready, _, _ = select.select(rlist, [], [], 0.1)

    got_data = False
    for stream in ready:
        try:
            chunk = os.read(stream.fileno(), 4096)
        except BlockingIOError:
            continue
        if not chunk:
            continue
        got_data = True
        if stream is proc.stdout:
            stdout_buf.extend(chunk)
        else:
            stderr_buf.extend(chunk)
            pending_err += chunk.decode("utf-8", errors="replace")

    if not got_data:
        # Check whether setup.sh is blocked waiting for input on a prompt ending with ": "
        lines = pending_err.splitlines(keepends=True)
        tail = lines[-1] if lines else ""
        if tail and not tail.endswith("\n") and tail.rstrip().endswith(":"):
            ans = choose_answer(tail)
            transcript.append(f"PROMPT: {tail!r} -> ANSWER: {ans!r}")
            try:
                proc.stdin.write((ans + "\n").encode("utf-8"))
                proc.stdin.flush()
            except BrokenPipeError:
                pass
            pending_err = ""
            continue

    if proc.poll() is not None:
        # Drain remaining output
        for stream, buf in ((proc.stdout, stdout_buf), (proc.stderr, stderr_buf)):
            while True:
                try:
                    chunk = os.read(stream.fileno(), 4096)
                except (BlockingIOError, OSError):
                    break
                if not chunk:
                    break
                buf.extend(chunk)
        break

rc = proc.returncode
if rc != 0:
    print(f"[FAIL] setup.sh exited with code {rc} in mode={mode}", file=sys.stderr)
    print("--- transcript ---", file=sys.stderr)
    print("\n".join(transcript), file=sys.stderr)
    print("--- stdout ---", file=sys.stderr)
    print(stdout_buf.decode("utf-8", errors="replace"), file=sys.stderr)
    print("--- stderr ---", file=sys.stderr)
    print(stderr_buf.decode("utf-8", errors="replace"), file=sys.stderr)
    sys.exit(rc)
PY
}

# --- Case 1: Direct smoke / stripped scaffolding -------------------------------------------------
case1() {
    section "Case 1: Direct smoke / stripped scaffolding + custom user file preservation"
    local fixture="$TMP_ROOT/case1-project"
    local scratch="$TMP_ROOT/case1-scratch"
    copy_template_fixture "$ROOT" "$fixture"
    seed_custom_user_files "$fixture"

    local sha_cursor sha_claude sha_opencode sha_grok sha_notes
    sha_cursor="$(file_sha256 "$fixture/.cursor/rules/custom-user.mdc")"
    sha_claude="$(file_sha256 "$fixture/.claude/custom-user-notes.md")"
    sha_opencode="$(file_sha256 "$fixture/.opencode/custom-user-config.txt")"
    sha_grok="$(file_sha256 "$fixture/.grok/custom-user-note.txt")"
    sha_notes="$(file_sha256 "$fixture/UserNotes.md")"

    (
        cd "$fixture"
        Scripts/rename.sh "SmokeApp" "com.smoketest"
        Scripts/finalize.sh \
            --app "SmokeApp" \
            --repo "smoketest/SmokeApp" \
            --category "public.app-category.productivity" \
            --copyright "Smoke Test"
        Scripts/strip-scaffolding.sh "SmokeApp"
    )

    assert_app_identity "$fixture" "SmokeApp" "SmokeApp" "com.smoketest.SmokeApp" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$fixture"
    assert_no_template_markers "$fixture" stripped
    assert_repo_metadata "$fixture" "smoketest/SmokeApp"
    assert_attribution_preserved "$fixture"
    assert_markdown_links_survive "$fixture"

    assert_file_unchanged "$fixture/.cursor/rules/custom-user.mdc" "$sha_cursor"
    assert_file_unchanged "$fixture/.claude/custom-user-notes.md" "$sha_claude"
    assert_file_unchanged "$fixture/.opencode/custom-user-config.txt" "$sha_opencode"
    assert_file_unchanged "$fixture/.grok/custom-user-note.txt" "$sha_grok"
    assert_file_unchanged "$fixture/UserNotes.md" "$sha_notes"

    assert_working_build_and_tests "$fixture" "$scratch"
}

# --- Case 2: Retained scaffolding, no repo, unsandboxed direct -----------------------------------
case2() {
    section "Case 2: Retained scaffolding, no repo, unsandboxed direct, rerun refusal"
    local fixture="$TMP_ROOT/case2-project"
    local scratch="$TMP_ROOT/case2-scratch"
    copy_template_fixture "$ROOT" "$fixture"
    seed_custom_user_files "$fixture"

    local sha_cursor sha_notes
    sha_cursor="$(file_sha256 "$fixture/.cursor/rules/custom-user.mdc")"
    sha_notes="$(file_sha256 "$fixture/UserNotes.md")"

    (
        cd "$fixture"
        Scripts/rename.sh \
            --module "FieldNotes" \
            --bundle-id "dev.example.FieldNotes" \
            --display-name "Field Notes"
        Scripts/finalize.sh \
            --app "FieldNotes" \
            --display-name "Field Notes" \
            --description "Organize notes & ideas." \
            --category "public.app-category.productivity" \
            --copyright "Moss & Pine" \
            --distribution direct \
            --sandbox false
    )

    assert_app_identity "$fixture" "FieldNotes" "Field Notes" "dev.example.FieldNotes" "public.app-category.productivity" "false"
    assert_no_template_only_ci "$fixture"
    assert_repo_metadata "$fixture" ""
    assert_no_template_markers "$fixture" retained
    assert_attribution_preserved "$fixture"
    assert_markdown_links_survive "$fixture"
    assert_file_unchanged "$fixture/.cursor/rules/custom-user.mdc" "$sha_cursor"
    assert_file_unchanged "$fixture/UserNotes.md" "$sha_notes"

    # Retained scaffolding: setup.sh still exists, but MUST refuse to rerun on an already-renamed app.
    local sha_pkg sha_info
    sha_pkg="$(file_sha256 "$fixture/Package.swift")"
    sha_info="$(file_sha256 "$fixture/Resources/Info.plist")"
    if (cd "$fixture" && printf '\n\n\n\n\n\n\n\n' | Scripts/setup.sh >/dev/null 2>&1); then
        assert_fail "Scripts/setup.sh unexpectedly succeeded when rerun on an already-renamed app"
        return 1
    fi
    assert_pass "Scripts/setup.sh refused to rerun on already-renamed app"
    assert_file_unchanged "$fixture/Package.swift" "$sha_pkg"
    assert_file_unchanged "$fixture/Resources/Info.plist" "$sha_info"
    assert_file_unchanged "$fixture/.cursor/rules/custom-user.mdc" "$sha_cursor"
    assert_file_unchanged "$fixture/UserNotes.md" "$sha_notes"

    assert_working_build_and_tests "$fixture" "$scratch"
}

# --- Case 3: Actual Scripts/setup.sh via piped stdin (cancel + accept) ---------------------------
case3() {
    section "Case 3a: Scripts/setup.sh confirmation cancel leaves workspace untouched"
    local cancel_fixture="$TMP_ROOT/case3-cancel"
    copy_template_fixture "$ROOT" "$cancel_fixture"
    seed_custom_user_files "$cancel_fixture"

    local sha_pkg sha_info sha_ent sha_cursor sha_notes
    sha_pkg="$(file_sha256 "$cancel_fixture/Package.swift")"
    sha_info="$(file_sha256 "$cancel_fixture/Resources/Info.plist")"
    sha_ent="$(file_sha256 "$cancel_fixture/Resources/Entitlements.plist")"
    sha_cursor="$(file_sha256 "$cancel_fixture/.cursor/rules/custom-user.mdc")"
    sha_notes="$(file_sha256 "$cancel_fixture/UserNotes.md")"

    run_setup_with_pipe "$cancel_fixture" "cancel"

    [[ -d "$cancel_fixture/Sources/AppTemplate" ]] || {
        assert_fail "Cancel run unexpectedly mutated Sources/AppTemplate"
        return 1
    }
    assert_file_unchanged "$cancel_fixture/Package.swift" "$sha_pkg"
    assert_file_unchanged "$cancel_fixture/Resources/Info.plist" "$sha_info"
    assert_file_unchanged "$cancel_fixture/Resources/Entitlements.plist" "$sha_ent"
    assert_file_unchanged "$cancel_fixture/.cursor/rules/custom-user.mdc" "$sha_cursor"
    assert_file_unchanged "$cancel_fixture/UserNotes.md" "$sha_notes"

    section "Case 3b: Scripts/setup.sh confirmation accept via piped stdin"
    local accept_fixture="$TMP_ROOT/case3-accept"
    local accept_scratch="$TMP_ROOT/case3-scratch"
    copy_template_fixture "$ROOT" "$accept_fixture"
    seed_custom_user_files "$accept_fixture"

    local a_cursor a_notes
    a_cursor="$(file_sha256 "$accept_fixture/.cursor/rules/custom-user.mdc")"
    a_notes="$(file_sha256 "$accept_fixture/UserNotes.md")"

    run_setup_with_pipe "$accept_fixture" "accept"

    assert_app_identity "$accept_fixture" "PipeNotes" "PipeNotes" "com.pipetest.PipeNotes" "public.app-category.utilities" "true"
    assert_no_template_only_ci "$accept_fixture"
    assert_no_template_markers "$accept_fixture" stripped
    assert_repo_metadata "$accept_fixture" "pipetest/PipeNotes"
    assert_attribution_preserved "$accept_fixture"
    assert_markdown_links_survive "$accept_fixture"
    assert_file_unchanged "$accept_fixture/.cursor/rules/custom-user.mdc" "$a_cursor"
    assert_file_unchanged "$accept_fixture/UserNotes.md" "$a_notes"
    assert_working_build_and_tests "$accept_fixture" "$accept_scratch"
}

# --- Case 4: Upstream agent intent guards & tightened allowlists ---------------------------------
case4() {
    section "Case 4: Upstream agent intent guards, tightened allowlists, and upstream links"
    assert_agent_intent_guards "$ROOT"
    assert_attribution_preserved "$ROOT"
    assert_markdown_links_survive "$ROOT"
}

# --- Case 5: Assertion library positive & negative unit self-checks ------------------------------
case5() {
    section "Case 5: Assertion library positive & negative self-checks (synthetic fixtures)"
    local synth="$TMP_ROOT/case5-synth"
    mkdir -p "$synth/Sources/DemoApp" "$synth/Sources/DemoAppCore" "$synth/Tests/DemoAppCoreTests" \
             "$synth/Resources" "$synth/.github/workflows" "$synth/.github/ISSUE_TEMPLATE" "$synth/docs"

    cat > "$synth/Package.swift" <<'EOF'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "DemoApp",
    targets: [
        .executableTarget(name: "DemoApp"),
        .target(name: "DemoAppCore"),
        .testTarget(name: "DemoAppCoreTests"),
    ]
)
EOF
    cat > "$synth/Resources/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Demo App</string>
  <key>CFBundleDisplayName</key><string>Demo App</string>
  <key>CFBundleExecutable</key><string>DemoApp</string>
  <key>CFBundleIdentifier</key><string>dev.example.DemoApp</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
</dict></plist>
EOF
    cat > "$synth/Resources/Entitlements.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
</dict></plist>
EOF
    cat > "$synth/NOTICE" <<'EOF'
Demo App
Licensed under the Apache License, Version 2.0.
Scaffolded from the AppleFactory macOS app template.
EOF
    printf 'Apache License\nVersion 2.0\n' > "$synth/LICENSE"
    printf '# Demo App\n\nSee [guide](docs/GUIDE.md).\n' > "$synth/README.md"
    printf '# Guide\n\nBack to [README](../README.md).\n' > "$synth/docs/GUIDE.md"
    printf 'blank_issues_enabled: true\n' > "$synth/.github/ISSUE_TEMPLATE/config.yml"
    printf 'User notes mentioning AppTemplate intentionally.\n' > "$synth/UserNotes.md"

    # Positive checks on valid synthetic fixture
    assert_app_identity "$synth" "DemoApp" "Demo App" "dev.example.DemoApp" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$synth"
    assert_no_template_markers "$synth" stripped
    assert_repo_metadata "$synth" ""
    assert_attribution_preserved "$synth"
    assert_markdown_links_survive "$synth"

    # Negative check 1: wrong sandbox expectation must fail
    if assert_app_identity "$synth" "DemoApp" "Demo App" "dev.example.DemoApp" "public.app-category.productivity" "false" >/dev/null 2>&1; then
        assert_fail "Expected assert_app_identity to fail when sandbox is true but false was expected"
        return 1
    fi
    assert_pass "Negative check: assert_app_identity rejects sandbox mismatch"

    # Negative check 2: XML comment in Entitlements.plist must fail
    cat > "$synth/Resources/Entitlements.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <!-- codesign rejects XML comments -->
  <key>com.apple.security.app-sandbox</key><true/>
</dict></plist>
EOF
    if assert_app_identity "$synth" "DemoApp" "Demo App" "dev.example.DemoApp" "public.app-category.productivity" "true" >/dev/null 2>&1; then
        assert_fail "Expected assert_app_identity to reject XML comments in Entitlements.plist"
        return 1
    fi
    assert_pass "Negative check: assert_app_identity rejects XML comments in Entitlements.plist"

    # Negative check 3: surviving template-only CI must fail
    printf 'name: smoke\n' > "$synth/.github/workflows/rebrand-smoke.yml"
    if assert_no_template_only_ci "$synth" >/dev/null 2>&1; then
        assert_fail "Expected assert_no_template_only_ci to fail when rebrand-smoke.yml exists"
        return 1
    fi
    rm -f "$synth/.github/workflows/rebrand-smoke.yml"
    assert_pass "Negative check: assert_no_template_only_ci catches surviving rebrand-smoke.yml"

    # Negative check 4: broken relative markdown link must fail
    printf '\nBroken [link](docs/DOES_NOT_EXIST.md).\n' >> "$synth/README.md"
    if assert_markdown_links_survive "$synth" >/dev/null 2>&1; then
        assert_fail "Expected assert_markdown_links_survive to catch broken relative link"
        return 1
    fi
    assert_pass "Negative check: assert_markdown_links_survive catches broken relative link"

    # Negative check 5: permissive allowlist in synthetic upstream copy must fail
    local bad_agent="$TMP_ROOT/case5-bad-agent"
    copy_template_fixture "$ROOT" "$bad_agent"
    python3 - "$bad_agent/.claude/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["permissions"]["allow"].append("Bash(swift run:*)")
json.dump(d, open(p, "w"), indent=2)
PY
    if assert_agent_intent_guards "$bad_agent" >/dev/null 2>&1; then
        assert_fail "Expected assert_agent_intent_guards to reject Bash(swift run:*) in .claude/settings.json"
        return 1
    fi
    assert_pass "Negative check: assert_agent_intent_guards rejects permissive swift run allowlist"

    # Negative check 6: missing explicit-intent guard in AGENTS.md must fail
    local bad_intent="$TMP_ROOT/case5-bad-intent"
    copy_template_fixture "$ROOT" "$bad_intent"
    printf '# AGENTS.md\n\n## Fresh-clone finalization (do this first)\nRun finalize before any other work.\n' > "$bad_intent/AGENTS.md"
    if assert_agent_intent_guards "$bad_intent" >/dev/null 2>&1; then
        assert_fail "Expected assert_agent_intent_guards to reject auto-trigger AGENTS.md"
        return 1
    fi
    assert_pass "Negative check: assert_agent_intent_guards rejects auto-trigger AGENTS.md"

    # Negative check 7: stale CODEOWNERS when repo is omitted must fail
    printf '* @ethancooke\n' > "$synth/.github/CODEOWNERS"
    if assert_repo_metadata "$synth" "" >/dev/null 2>&1; then
        assert_fail "Expected assert_repo_metadata to reject CODEOWNERS when repo is omitted"
        return 1
    fi
    rm -f "$synth/.github/CODEOWNERS"
    assert_pass "Negative check: assert_repo_metadata catches stale CODEOWNERS when repo is omitted"

    # Negative check 8: invalid bundle ID with underscore must fail
    if assert_app_identity "$synth" "DemoApp" "Demo App" "dev.example.Demo_App" "public.app-category.productivity" "true" >/dev/null 2>&1; then
        assert_fail "Expected assert_app_identity to reject bundle ID containing underscore"
        return 1
    fi
    assert_pass "Negative check: assert_app_identity rejects invalid underscore bundle ID"

    # Negative check 9: template marker in Package.swift must fail while UserNotes.md is allowed
    local bad_marker="$TMP_ROOT/case5-bad-marker"
    cp -R "$synth" "$bad_marker"
    printf '// AppTemplate leftover\n' >> "$bad_marker/Package.swift"
    if assert_no_template_markers "$bad_marker" stripped >/dev/null 2>&1; then
        assert_fail "Expected assert_no_template_markers to reject AppTemplate in Package.swift"
        return 1
    fi
    assert_pass "Negative check: assert_no_template_markers catches AppTemplate in Package.swift while ignoring UserNotes.md"
}

case6() {
    section "Case 6: Legacy App Store profile and conflicting flags"
    local fixture="$TMP_ROOT/case6"
    copy_template_fixture "$ROOT" "$fixture"
    (
        cd "$fixture"
        Scripts/rename.sh --module StoreTest --bundle-id dev.example.StoreTest --display-name "Store Test"
        Scripts/finalize.sh --app StoreTest --category public.app-category.utilities --distribution appstore --sandbox true
        source Scripts/lib/assemble-bundle.sh
        [[ "$(ab_resolve_profile Resources/Info.plist Resources/Entitlements.plist)" == appstore ]]
        [[ ! -e .github/workflows/release.yml && -f .github/workflows/release.yml.disabled ]]
        if Scripts/strip-scaffolding.sh StoreTest --distribution direct; then
            assert_fail "Strip silently changed the saved App Store profile"
        fi
        Scripts/strip-scaffolding.sh StoreTest
        grep -q 'Mac App Store preparation' AGENTS.md
        assert_markdown_links_survive "$fixture"
    )
}

run_case() {
    local name="$1"
    local rc=0
    # Disable errexit in parent around the subshell so the subshell is NOT in a conditional
    # context (in Bash, `if func` or `subshell || rc=$?` suppresses `set -e` inside the body).
    set +e
    (
        set -euo pipefail
        "$name"
    )
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        FAILED_NAMES+=("$name")
    fi
}

CASES=("$@")
if [[ ${#CASES[@]} -eq 0 ]]; then
    CASES=(case1 case2 case3 case4 case5 case6)
fi

for c in "${CASES[@]}"; do
    case "$c" in
        case1|case2|case3|case4|case5|case6) run_case "$c" ;;
        *) echo "ERROR: unknown test case '$c' (expected case1..case6)" >&2; exit 2 ;;
    esac
done

printf '\n========================================\n'
printf 'C1 regression summary: %d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed cases: %s\n' "${FAILED_NAMES[*]}" >&2
    exit 1
fi
