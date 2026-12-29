#!/usr/bin/env bash
#
# Shared assertion library for AppleFactory template generation, finalization, and regression tests.
# Intended to be sourced by Scripts/test-rename.sh, Scripts/tests/test-c1-setup-regressions.sh,
# and Wave 2-4 matrix suites.
#
# All assertion functions return 0 on pass and 1 on failure (without calling exit directly), so
# callers can both fail fast under `set -e` and exercise negative cases safely.
#

assert_info() {
    printf '[info] %s\n' "$*"
}

assert_pass() {
    printf '[PASS] %s\n' "$*"
}

assert_fail() {
    printf '[FAIL] %s\n' "$*" >&2
    return 1
}

# Include the test-only scaffolding and assets as well as the distributable app inputs.
copy_template_fixture() {
    python3 - "$1" "$2" <<'PYTHON'
import json
from pathlib import Path
import shutil
import sys

source, destination = map(Path, sys.argv[1:])
manifest = "Scripts/lib/template-manifest.json"

def checked_file(relative):
    path = source
    for component in relative.split("/"):
        if component in ("", ".", ".."):
            raise SystemExit(f"Unsafe fixture path: {relative}")
        path = path / component
        if path.is_symlink():
            raise SystemExit(f"Refusing symbolic link in fixture input: {relative}")
    if not path.is_file():
        raise SystemExit(f"Missing fixture input: {relative}")
    return path

inventory = json.loads(checked_file(manifest).read_text())
if inventory["schemaVersion"] != 1:
    raise SystemExit("Unsupported template inventory version")
paths = set(inventory["generationFiles"]) | set(inventory["scaffoldingFiles"]) | {manifest}
inputs = [(checked_file(path), destination / path) for path in sorted(paths)]
if destination.is_symlink() or (destination.exists() and any(destination.iterdir())):
    raise SystemExit("Expected an empty fixture destination")
for src, dst in inputs:
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)
PYTHON
}

file_sha256() {
    local file="$1"
    [[ -f "$file" ]] || { assert_fail "file_sha256: missing file $file"; return 1; }
    shasum -a 256 "$file" | awk '{print $1}'
}

assert_file_unchanged() {
    local file="$1"
    local expected_sha="$2"
    if [[ ! -f "$file" ]]; then
        assert_fail "Expected preserved file is missing: $file"
        return 1
    fi
    local actual_sha
    actual_sha="$(file_sha256 "$file")" || return 1
    if [[ "$actual_sha" != "$expected_sha" ]]; then
        assert_fail "File was modified: $file (expected sha256=$expected_sha, actual=$actual_sha)"
        return 1
    fi
    assert_pass "File unchanged: $file"
}

assert_app_identity() {
    local dir="$1"
    local module_name="$2"
    local display_name="$3"
    local bundle_id="$4"
    local category="$5"
    local expected_sandbox="$6"

    if [[ "$expected_sandbox" != "true" && "$expected_sandbox" != "false" ]]; then
        assert_fail "assert_app_identity: expected_sandbox must be 'true' or 'false' (got '$expected_sandbox')"
        return 1
    fi

    local pkg="$dir/Package.swift"
    local info_plist="$dir/Resources/Info.plist"
    local ent_plist="$dir/Resources/Entitlements.plist"

    [[ -f "$pkg" ]] || { assert_fail "Missing Package.swift in $dir"; return 1; }
    [[ -d "$dir/Sources/$module_name" ]] || { assert_fail "Missing Sources/$module_name in $dir"; return 1; }
    [[ -d "$dir/Sources/${module_name}Core" ]] || { assert_fail "Missing Sources/${module_name}Core in $dir"; return 1; }
    [[ -d "$dir/Tests/${module_name}CoreTests" ]] || { assert_fail "Missing Tests/${module_name}CoreTests in $dir"; return 1; }

    if [[ "$module_name" != "AppTemplate" ]]; then
        [[ ! -e "$dir/Sources/AppTemplate" ]] || { assert_fail "Stale Sources/AppTemplate still exists in $dir"; return 1; }
        [[ ! -e "$dir/Sources/AppTemplateCore" ]] || { assert_fail "Stale Sources/AppTemplateCore still exists in $dir"; return 1; }
        [[ ! -e "$dir/Tests/AppTemplateCoreTests" ]] || { assert_fail "Stale Tests/AppTemplateCoreTests still exists in $dir"; return 1; }
    fi

    python3 - "$pkg" "$module_name" <<'PY' || return 1
import re
import sys

pkg_path, module_name = sys.argv[1], sys.argv[2]
text = open(pkg_path, encoding="utf-8").read()

required = [
    f'name: "{module_name}"',
    f'name: "{module_name}Core"',
    f'name: "{module_name}CoreTests"',
]
missing = [item for item in required if item not in text]
if missing:
    print(f"[FAIL] Package.swift missing expected target/package declarations: {missing}", file=sys.stderr)
    sys.exit(1)
PY

    [[ -f "$info_plist" ]] || { assert_fail "Missing Resources/Info.plist in $dir"; return 1; }
    if ! plutil -lint "$info_plist" >/dev/null 2>&1; then
        assert_fail "Resources/Info.plist failed plutil -lint: $info_plist"
        return 1
    fi

    [[ -f "$ent_plist" ]] || { assert_fail "Missing Resources/Entitlements.plist in $dir"; return 1; }
    if ! plutil -lint "$ent_plist" >/dev/null 2>&1; then
        assert_fail "Resources/Entitlements.plist failed plutil -lint: $ent_plist"
        return 1
    fi

    if grep -qE '<!--|-->' "$ent_plist"; then
        assert_fail "Resources/Entitlements.plist contains XML comments (rejected by codesign): $ent_plist"
        return 1
    fi

    python3 - "$info_plist" "$ent_plist" "$module_name" "$display_name" "$bundle_id" "$category" "$expected_sandbox" <<'PY' || return 1
import plistlib
import re
import sys

info_path, ent_path, module_name, display_name, bundle_id, category, expected_sandbox = sys.argv[1:8]

if not re.fullmatch(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", bundle_id):
    print(f"[FAIL] Expected bundle_id '{bundle_id}' does not match Apple CFBundleIdentifier rules", file=sys.stderr)
    sys.exit(1)

with open(info_path, "rb") as f:
    info = plistlib.load(f)

errors = []
actual_exec = info.get("CFBundleExecutable")
if actual_exec != module_name:
    errors.append(f"CFBundleExecutable={actual_exec!r}, expected {module_name!r}")

actual_display = info.get("CFBundleDisplayName")
if actual_display != display_name:
    errors.append(f"CFBundleDisplayName={actual_display!r}, expected {display_name!r}")

actual_name = info.get("CFBundleName")
if actual_name not in (display_name, module_name):
    errors.append(f"CFBundleName={actual_name!r}, expected {display_name!r} or {module_name!r}")

actual_bid = info.get("CFBundleIdentifier")
if actual_bid != bundle_id:
    errors.append(f"CFBundleIdentifier={actual_bid!r}, expected {bundle_id!r}")
elif not re.fullmatch(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", str(actual_bid)):
    errors.append(f"CFBundleIdentifier={actual_bid!r} violates Apple CFBundleIdentifier rules")

actual_cat = info.get("LSApplicationCategoryType")
if actual_cat != category:
    errors.append(f"LSApplicationCategoryType={actual_cat!r}, expected {category!r}")

with open(ent_path, "rb") as f:
    ent = plistlib.load(f)

sandbox_key = "com.apple.security.app-sandbox"
has_sandbox = sandbox_key in ent
sandbox_val = ent.get(sandbox_key)

if expected_sandbox == "true":
    if not has_sandbox or sandbox_val is not True:
        errors.append(f"Entitlements {sandbox_key}={sandbox_val!r} (present={has_sandbox}), expected bool True")
else:
    if has_sandbox and sandbox_val is not False:
        errors.append(f"Entitlements {sandbox_key}={sandbox_val!r}, expected absent or bool False")

if errors:
    for e in errors:
        print(f"[FAIL] App identity mismatch: {e}", file=sys.stderr)
    sys.exit(1)
PY

    assert_pass "App identity verified: module=$module_name display='$display_name' bundleID=$bundle_id sandbox=$expected_sandbox"
}

assert_no_template_only_ci() {
    local dir="$1"
    local template_wf
    for template_wf in ".github/workflows/rebrand-smoke.yml" ".github/workflows/matrix.yml"; do
        if [[ -e "$dir/$template_wf" ]]; then
            assert_fail "Template-only CI workflow survived: $dir/$template_wf"
            return 1
        fi
    done

    if [[ -d "$dir/.github/workflows" ]]; then
        local wf
        while IFS= read -r -d '' wf; do
            ruby -ryaml -e 'YAML.safe_load(File.read(ARGV[0]))' "$wf" >/dev/null 2>&1 || {
                assert_fail "Invalid workflow YAML: $wf"
                return 1
            }
            if grep -qE 'Scripts/test-rename\.sh|Scripts/tests/test-c1-setup-regressions\.sh|Scripts/tests/test-matrix\.sh|Scripts/tests/test-c4-agent-tasks\.sh' "$wf"; then
                assert_fail "Surviving workflow references template-only test script: $wf"
                return 1
            fi
        done < <(find "$dir/.github/workflows" -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) -print0)
    fi

    assert_pass "Template-only CI removed and surviving workflows clean"
}

assert_no_template_markers() {
    local dir="$1"
    local mode="${2:-stripped}"

    if [[ "$mode" != "stripped" && "$mode" != "retained" ]]; then
        assert_fail "assert_no_template_markers: mode must be 'stripped' or 'retained' (got '$mode')"
        return 1
    fi

    python3 - "$dir" "$mode" <<'PY' || return 1
import os
import sys

root, mode = sys.argv[1], sys.argv[2]
errors = []

def read_text_safe(path):
    try:
        with open(path, "rb") as f:
            data = f.read()
        if b"\x00" in data:
            return None
        return data.decode("utf-8", errors="replace")
    except OSError:
        return None

def collect_tree(rel_dir):
    base = os.path.join(root, rel_dir)
    out = []
    if not os.path.isdir(base):
        return out
    for cur, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if d not in (".git", ".build", ".swiftpm", "node_modules")]
        for fn in files:
            out.append(os.path.join(cur, fn))
    return out

# 1. Operational code, manifests, resources, and CI workflows (strict in both modes).
operational_files = [
    os.path.join(root, "Package.swift"),
    os.path.join(root, "Resources", "Info.plist"),
    os.path.join(root, "Resources", "Entitlements.plist"),
    os.path.join(root, "opencode.json"),
    os.path.join(root, ".claude", "settings.json"),
    os.path.join(root, "README.md"),
    os.path.join(root, "PRIVACY.md"),
    os.path.join(root, "SECURITY.md"),
    os.path.join(root, "CONTRIBUTING.md"),
    os.path.join(root, "LICENSE"),
    os.path.join(root, ".github", "PULL_REQUEST_TEMPLATE.md"),
    os.path.join(root, ".github", "dependabot.yml"),
    os.path.join(root, ".github", "CODEOWNERS"),
    os.path.join(root, "docs", "ARCHITECTURE.md"),
    os.path.join(root, "docs", "DEVELOPMENT.md"),
    os.path.join(root, "docs", "MAINTAINING.md"),
    os.path.join(root, "docs", "PRINCIPLES.md"),
    os.path.join(root, "docs", "RELEASING.md"),
    os.path.join(root, "Scripts", "add-permission.sh"),
    os.path.join(root, "Scripts", "check-updates.sh"),
    os.path.join(root, "Scripts", "format.sh"),
    os.path.join(root, "Scripts", "release.sh"),
    os.path.join(root, "Scripts", "social-preview.swift"),
    os.path.join(root, "Scripts", "verify.sh"),
]
operational_files.extend(collect_tree("Sources"))
operational_files.extend(collect_tree(os.path.join(".github", "workflows")))
operational_files.extend(collect_tree(os.path.join(".github", "ISSUE_TEMPLATE")))

if mode == "stripped":
    operational_files.extend([
        os.path.join(root, "AGENTS.md"),
        os.path.join(root, "CLAUDE.md"),
        os.path.join(root, "docs", "GETTING_STARTED.md"),
    ])

forbidden_markers = ["AppTemplate", "com.example", "ethancooke/AppleFactory", "OWNER/"]
seen = set()
for path in operational_files:
    if path in seen or not os.path.isfile(path):
        continue
    seen.add(path)
    text = read_text_safe(path)
    if text is None:
        continue
    rel = os.path.relpath(path, root)
    for marker in forbidden_markers:
        if marker in text:
            errors.append(f"Template marker '{marker}' found in {rel}")

# Test targets must not reference AppTemplate or template bundle/repo IDs, while allowing
# RFC 2606 synthetic fixture identifiers such as "com.example.<SyntheticApp>".
test_forbidden_markers = ["AppTemplate", "com.example.AppTemplate", "ethancooke/AppleFactory", "OWNER/"]
for path in collect_tree("Tests"):
    if path in seen or not os.path.isfile(path):
        continue
    seen.add(path)
    text = read_text_safe(path)
    if text is None:
        continue
    rel = os.path.relpath(path, root)
    for marker in test_forbidden_markers:
        if marker in text:
            errors.append(f"Template marker '{marker}' found in {rel}")

# NOTICE legitimately retains AppleFactory attribution, but must not retain AppTemplate/com.example.
notice_path = os.path.join(root, "NOTICE")
if os.path.isfile(notice_path):
    notice_text = read_text_safe(notice_path) or ""
    for marker in ("AppTemplate", "com.example"):
        if marker in notice_text:
            errors.append(f"Template marker '{marker}' found in NOTICE")

# 2. Stripped-mode assertions: removed template files and dangling scaffolding references.
if mode == "stripped":
    removed_files = [
        "Scripts/rename.sh",
        "Scripts/finalize.sh",
        "Scripts/setup.sh",
        "Scripts/strip-scaffolding.sh",
        "Scripts/test-rename.sh",
        "docs/FINALIZE.md",
        "INSTRUCTIONS.md",
        ".github/workflows/rebrand-smoke.yml",
    ]
    for rel in removed_files:
        if os.path.exists(os.path.join(root, rel)):
            errors.append(f"Stripped scaffolding file still exists: {rel}")

    removed_patterns = [
        "Scripts/test-rename.sh",
        "Scripts/rename.sh",
        "Scripts/finalize.sh",
        "Scripts/setup.sh",
        "Scripts/strip-scaffolding.sh",
        "docs/FINALIZE.md",
        "INSTRUCTIONS.md",
        ".github/workflows/rebrand-smoke.yml",
        "This is a TEMPLATE",
    ]
    for path in sorted(seen):
        text = read_text_safe(path)
        if text is None:
            continue
        rel = os.path.relpath(path, root)
        for pat in removed_patterns:
            if pat in text:
                errors.append(f"Dangling scaffolding reference '{pat}' in {rel}")

if errors:
    for e in errors:
        print(f"[FAIL] {e}", file=sys.stderr)
    sys.exit(1)
PY

    assert_pass "No template markers in operational files (mode=$mode)"
}

assert_repo_metadata() {
    local dir="$1"
    local repo="${2:-}"

    local codeowners="$dir/.github/CODEOWNERS"
    local issue_cfg="$dir/.github/ISSUE_TEMPLATE/config.yml"

    if [[ -z "$repo" ]]; then
        if [[ -e "$codeowners" ]]; then
            assert_fail "Expected .github/CODEOWNERS to be removed when --repo is omitted"
            return 1
        fi
        if [[ -f "$issue_cfg" ]]; then
            ruby -ryaml -e 'YAML.safe_load(File.read(ARGV[0]))' "$issue_cfg" >/dev/null 2>&1 || {
                assert_fail "Invalid YAML in $issue_cfg"
                return 1
            }
            if grep -qE 'ethancooke/AppleFactory|@ethancooke|OWNER/' "$issue_cfg"; then
                assert_fail "Unconfigured .github/ISSUE_TEMPLATE/config.yml still contains template/placeholder repo link"
                return 1
            fi
        fi
        local doc
        for doc in README.md SECURITY.md CONTRIBUTING.md; do
            if [[ -f "$dir/$doc" ]] && grep -qE 'ethancooke/AppleFactory|OWNER/' "$dir/$doc"; then
                assert_fail "$doc still contains template/placeholder repo link when --repo was omitted"
                return 1
            fi
        done
        assert_pass "Unconfigured repo metadata cleanly omitted"
    else
        local owner="${repo%%/*}"
        if [[ ! -f "$codeowners" ]]; then
            assert_fail "Expected .github/CODEOWNERS to exist for repo '$repo'"
            return 1
        fi
        if ! grep -q "@${owner}" "$codeowners"; then
            assert_fail ".github/CODEOWNERS does not mention @${owner}"
            return 1
        fi
        if [[ "$owner" != "ethancooke" ]] && grep -q '@ethancooke' "$codeowners"; then
            assert_fail ".github/CODEOWNERS still contains @ethancooke"
            return 1
        fi
        if [[ ! -f "$issue_cfg" ]]; then
            assert_fail "Expected .github/ISSUE_TEMPLATE/config.yml to exist for repo '$repo'"
            return 1
        fi
        ruby -ryaml -e 'YAML.safe_load(File.read(ARGV[0]))' "$issue_cfg" >/dev/null 2>&1 || {
            assert_fail "Invalid YAML in $issue_cfg"
            return 1
        }
        if ! grep -q "https://github.com/${repo}" "$issue_cfg"; then
            assert_fail ".github/ISSUE_TEMPLATE/config.yml does not reference https://github.com/${repo}"
            return 1
        fi
        if [[ "$repo" != "ethancooke/AppleFactory" ]] && grep -qE 'ethancooke/AppleFactory|OWNER/' "$issue_cfg"; then
            assert_fail ".github/ISSUE_TEMPLATE/config.yml still contains template/placeholder repo link"
            return 1
        fi
        assert_pass "Repo metadata verified for $repo"
    fi
}

assert_attribution_preserved() {
    local dir="$1"
    local notice="$dir/NOTICE"
    local license="$dir/LICENSE"

    [[ -f "$notice" ]] || { assert_fail "Missing NOTICE in $dir"; return 1; }
    [[ -f "$license" ]] || { assert_fail "Missing LICENSE in $dir"; return 1; }

    grep -q 'AppleFactory' "$notice" || {
        assert_fail "NOTICE lost AppleFactory attribution"
        return 1
    }
    grep -q 'Apache License' "$notice" || {
        assert_fail "NOTICE lost Apache License notice"
        return 1
    }
    grep -q 'Version 2.0' "$notice" || {
        assert_fail "NOTICE lost Apache 2.0 version text"
        return 1
    }
    grep -q 'Apache License' "$license" || {
        assert_fail "LICENSE does not contain Apache License text"
        return 1
    }

    assert_pass "Apache 2.0 license and AppleFactory attribution preserved"
}

assert_markdown_links_survive() {
    local dir="$1"

    python3 - "$dir" <<'PY' || return 1
import os
import re
import sys

root = os.path.abspath(sys.argv[1])
targets = []
for name in ("README.md", "AGENTS.md", "CLAUDE.md"):
    p = os.path.join(root, name)
    if os.path.isfile(p):
        targets.append(p)

docs_dir = os.path.join(root, "docs")
if os.path.isdir(docs_dir):
    for fn in sorted(os.listdir(docs_dir)):
        if fn.endswith(".md"):
            p = os.path.join(docs_dir, fn)
            if os.path.isfile(p):
                targets.append(p)

link_re = re.compile(r'!?\[[^\]]*\]\(([^)]+)\)')
inline_code_re = re.compile(r'`[^`]*`')
html_comment_re = re.compile(r'<!--.*?-->', re.DOTALL)

broken = []
for path in targets:
    raw = open(path, encoding="utf-8").read()
    # Replace HTML comments with matching newline counts to keep line numbers accurate.
    cleaned = html_comment_re.sub(lambda m: "\n" * m.group(0).count("\n"), raw)
    in_fence = False
    fence_char = None
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        stripped = line.lstrip()
        if stripped.startswith("```") or stripped.startswith("~~~"):
            ch = stripped[:3]
            if not in_fence:
                in_fence = True
                fence_char = ch
            elif ch == fence_char:
                in_fence = False
                fence_char = None
            continue
        if in_fence:
            continue

        scan_line = inline_code_re.sub("", line)
        for m in link_re.finditer(scan_line):
            dest = m.group(1).strip()
            if not dest:
                continue
            # Strip optional title: (path "title")
            if dest.startswith("<") and ">" in dest:
                dest = dest[1:dest.index(">")]
            else:
                dest = dest.split()[0]

            if dest.startswith(("#", "http://", "https://", "mailto:", "ftp://", "tel:")):
                continue

            dest_path = dest.split("#", 1)[0].split("?", 1)[0]
            if not dest_path:
                continue

            resolved = os.path.normpath(os.path.join(os.path.dirname(path), dest_path))
            if not os.path.exists(resolved):
                rel_src = os.path.relpath(path, root)
                broken.append(f"{rel_src}:{lineno} -> {dest} (resolved: {os.path.relpath(resolved, root)})")

if broken:
    for item in broken:
        print(f"[FAIL] Broken markdown link: {item}", file=sys.stderr)
    sys.exit(1)
PY

    assert_pass "All relative markdown links in README/AGENTS/CLAUDE/docs resolve"
}

assert_working_build_and_tests() {
    local dir="$1"
    local scratch_dir="$2"

    if [[ -z "$scratch_dir" ]]; then
        assert_fail "assert_working_build_and_tests requires an explicit temporary scratch_dir"
        return 1
    fi

    mkdir -p "$scratch_dir"
    if ! (cd "$dir" && swift build --scratch-path "$scratch_dir"); then
        assert_fail "swift build failed in $dir"
        return 1
    fi
    if ! (cd "$dir" && swift test --scratch-path "$scratch_dir"); then
        assert_fail "swift test failed in $dir"
        return 1
    fi
    assert_pass "swift build and swift test passed in $dir (scratch=$scratch_dir)"
}

assert_agent_intent_guards() {
    local dir="$1"

    python3 - "$dir" <<'PY' || return 1
import json
import os
import re
import sys

root = sys.argv[1]
errors = []

entry_files = [
    "AGENTS.md",
    "CLAUDE.md",
    ".cursor/rules/finalize-template.mdc",
    ".grok/skills/finalize-template/SKILL.md",
    ".opencode/skills/finalize-template/SKILL.md",
    "docs/FINALIZE.md",
]

forbidden_phrases = [
    "Fresh-clone finalization (do this first)",
    "before doing anything else",
    "before any other work",
    "or when Sources/AppTemplate/ still exists",
]

for rel in entry_files:
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        errors.append(f"Missing agent entry point: {rel}")
        continue
    text = open(path, encoding="utf-8").read()
    lower = text.lower()

    if not re.search(r"explicit(ly)?\s+(asks?|requests?|intent|user\s+intent)", lower):
        errors.append(f"{rel} does not require explicit user intent before finalizing")

    if not (
        re.search(r"never\s+(trigger|apply|run)", lower)
        and re.search(r"(maintenance|review|bug\s+fix|audit)", lower)
    ):
        errors.append(f"{rel} does not forbid triggering on template review/maintenance/bug fixes")

    for phrase in forbidden_phrases:
        if phrase.lower() in lower:
            errors.append(f"{rel} still contains auto-trigger phrase: {phrase!r}")

# Cursor rule specific checks: must not auto-attach via broad globs: ["*"]
cursor_rule = os.path.join(root, ".cursor/rules/finalize-template.mdc")
if os.path.isfile(cursor_rule):
    ctext = open(cursor_rule, encoding="utf-8").read()
    if re.search(r'^\s*globs\s*:', ctext, re.MULTILINE) and re.search(r'["\']\*["\']', ctext):
        errors.append(".cursor/rules/finalize-template.mdc still declares broad wildcard globs")
    if "alwaysApply: false" not in ctext:
        errors.append(".cursor/rules/finalize-template.mdc must set alwaysApply: false")

# Tool allowlist checks: opencode.json and .claude/settings.json
banned_patterns = ["swift run", "Scripts/add-permission.sh", "git branch", "xed"]
required_patterns = ["swift build", "swift test", "Scripts/verify.sh", "git status", "git diff", "git log", "git show"]

opencode_path = os.path.join(root, "opencode.json")
if not os.path.isfile(opencode_path):
    errors.append("Missing opencode.json")
else:
    try:
        oc = json.load(open(opencode_path, encoding="utf-8"))
        bash_perms = oc.get("permission", {}).get("bash", {})
        allowed_keys = [k for k, v in bash_perms.items() if v == "allow"]
        for banned in banned_patterns:
            if any(banned in k for k in allowed_keys):
                errors.append(f"opencode.json still allows '{banned}'")
        for req in required_patterns:
            if not any(req in k for k in allowed_keys):
                errors.append(f"opencode.json missing expected safe allowlist entry '{req}'")
    except Exception as exc:
        errors.append(f"opencode.json invalid JSON: {exc}")

claude_path = os.path.join(root, ".claude/settings.json")
if not os.path.isfile(claude_path):
    errors.append("Missing .claude/settings.json")
else:
    try:
        cs = json.load(open(claude_path, encoding="utf-8"))
        allowed = cs.get("permissions", {}).get("allow", [])
        for banned in banned_patterns:
            if any(banned in entry for entry in allowed):
                errors.append(f".claude/settings.json still allows '{banned}'")
        for req in required_patterns:
            if not any(req in entry for entry in allowed):
                errors.append(f".claude/settings.json missing expected safe allowlist entry '{req}'")
    except Exception as exc:
        errors.append(f".claude/settings.json invalid JSON: {exc}")

example_path = os.path.join(root, ".claude/settings.local.json.example")
if os.path.isfile(example_path):
    try:
        json.load(open(example_path, encoding="utf-8"))
    except Exception as exc:
        errors.append(f".claude/settings.local.json.example invalid JSON: {exc}")

if errors:
    for e in errors:
        print(f"[FAIL] {e}", file=sys.stderr)
    sys.exit(1)
PY

    assert_pass "Agent intent guards and tightened allowlists verified"
}
