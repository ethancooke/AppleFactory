#!/usr/bin/env bash
#
# End-to-end regression suite for Wave 3 / Task C3:
#   - Preset manifests (Templates/Presets/menuBar/preset.json, Templates/Presets/minimal/preset.json)
#   - Core UI-independence & menuBar privacy/lifecycle static guards
#   - menuBar preset (M5): dry-run, generation, LSUIElement=true, no stray desktop assets,
#     debug + release builds, Swift Testing suites, dev-app.sh --no-open, release.sh --mode local,
#     codesign --verify --strict, exact arm64, signed sandbox=true, factory audit-privacy
#   - minimal preset (M1): generation, no Greeting/inspector/menuBar/LSUIElement bloat,
#     AppLifecyclePolicy + tests, debug + release builds, Swift Testing suites, dev-app.sh,
#     release.sh --mode local, codesign --verify --strict, exact arm64, factory audit-privacy
#   - Negative case: menuBar rejects unsupported integrations without creating files
#   - Markdown link verification in docs/PRESETS.md (both upstream and generated projects)
#
# Runs exclusively in disposable mktemp -d directories and never writes to repo-root .build/ or dist/.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=Scripts/tests/lib-assertions.sh
source "$ROOT/Scripts/tests/lib-assertions.sh"

FACTORY="$ROOT/Scripts/factory"

WORK="$(mktemp -d)"
export APPLEFACTORY_CLI_CACHE="$WORK/cli-cache"
trap 'rm -rf "$WORK"' EXIT

PASS_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '\033[1;32m[PASS]\033[0m %s\n' "$1"
}

fail() {
    printf '\033[1;31m[FAIL]\033[0m %s\n' "$1" >&2
    exit 1
}

verify_signed_app_bundle() {
    local app_path="$1"
    local executable="$2"
    local expected_lsui="$3"   # true | absent
    local expected_sandbox="$4" # true | false
    local label="$5"

    [[ -d "$app_path" ]] || fail "$label: missing .app bundle at $app_path"

    codesign --verify --deep --strict "$app_path" >/dev/null 2>&1 \
        || fail "$label: codesign --verify --deep --strict failed for $app_path"

    local archs
    archs="$(lipo -archs "$app_path/Contents/MacOS/$executable")"
    [[ "$archs" == "arm64" ]] || fail "$label: expected exact lipo -archs 'arm64', got '$archs'"

    local bundle_plist="$app_path/Contents/Info.plist"
    plutil -lint "$bundle_plist" >/dev/null 2>&1 || fail "$label: invalid bundle Info.plist"

    python3 - "$bundle_plist" "$expected_lsui" "$label" <<'PY'
import plistlib, sys
plist_path, expected_lsui, label = sys.argv[1:4]
with open(plist_path, "rb") as fh:
    info = plistlib.load(fh)
if expected_lsui == "true":
    assert info.get("LSUIElement") is True, f"{label}: expected LSUIElement=True, got {info.get('LSUIElement')!r}"
elif expected_lsui == "absent":
    assert info.get("LSUIElement") is not True, f"{label}: expected LSUIElement absent/false, got {info.get('LSUIElement')!r}"
else:
    raise ValueError(f"Unsupported expected_lsui: {expected_lsui}")
PY

    local ent_xml="$WORK/signed-entitlements-$$.plist"
    codesign -d --entitlements :- "$app_path" >"$ent_xml" 2>/dev/null \
        || fail "$label: failed to read signed entitlements from $app_path"

    python3 - "$ent_xml" "$expected_sandbox" "$label" <<'PY'
import plistlib, sys
ent_path, expected_sandbox, label = sys.argv[1:4]
with open(ent_path, "rb") as fh:
    ent = plistlib.load(fh)
actual = ent.get("com.apple.security.app-sandbox")
if expected_sandbox == "true":
    assert actual is True, f"{label}: expected signed sandbox True, got {actual!r}"
else:
    assert actual is not True, f"{label}: expected signed sandbox False/absent, got {actual!r}"
PY
    rm -f "$ent_xml"
}

assert_generated_core_markdown_links() {
    local dir="$1"
    python3 - "$dir" <<'PY'
import os, re, sys

root = os.path.abspath(sys.argv[1])
candidates = [
    "README.md",
    "AGENTS.md",
    "CLAUDE.md",
    "docs/PRESETS.md",
    "docs/ARCHITECTURE.md",
    "docs/DEVELOPMENT.md",
    "docs/GETTING_STARTED.md",
    "docs/MAINTAINING.md",
    "docs/PRINCIPLES.md",
    "docs/RELEASING.md",
]
link_re = re.compile(r'!?\[[^\]]*\]\(([^)]+)\)')
inline_code_re = re.compile(r'`[^`]*`')
html_comment_re = re.compile(r'<!--.*?-->', re.DOTALL)

broken = []
for rel in candidates:
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        continue
    raw = open(path, encoding="utf-8").read()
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
        for m in link_re.finditer(inline_code_re.sub("", line)):
            dest = m.group(1).strip()
            if not dest:
                continue
            dest = dest[1:dest.index(">")] if (dest.startswith("<") and ">" in dest) else dest.split()[0]
            if dest.startswith(("#", "http://", "https://", "mailto:", "ftp://", "tel:")):
                continue
            dest_path = dest.split("#", 1)[0].split("?", 1)[0]
            if not dest_path:
                continue
            resolved = os.path.normpath(os.path.join(os.path.dirname(path), dest_path))
            if not os.path.exists(resolved):
                broken.append(f"{rel}:{lineno} -> {dest}")

if broken:
    for item in broken:
        print(f"[FAIL] Broken markdown link: {item}", file=sys.stderr)
    sys.exit(1)
PY
    assert_pass "All relative markdown links in core generated docs + docs/PRESETS.md resolve"
}

# ---------------------------------------------------------------------------
# 1. Static checks on preset manifests, Core isolation, and menuBar invariants
# ---------------------------------------------------------------------------
test_static_preset_contracts() {
    python3 -m json.tool "$ROOT/Templates/Presets/menuBar/preset.json" >/dev/null
    python3 -m json.tool "$ROOT/Templates/Presets/minimal/preset.json" >/dev/null

    python3 - "$ROOT/Templates/Presets/menuBar/preset.json" "$ROOT/Templates/Presets/minimal/preset.json" <<'PY'
import json, sys

with open(sys.argv[1], encoding="utf-8") as fh:
    mb = json.load(fh)
assert mb["schemaVersion"] == 1
assert mb["id"] == "menuBar"
assert mb["supportedIntegrations"] == []
assert mb["infoPlistOverrides"] == {"LSUIElement": True}, mb["infoPlistOverrides"]
assert mb["packageManifest"] == "Package.swift"

with open(sys.argv[2], encoding="utf-8") as fh:
    mi = json.load(fh)
assert mi["schemaVersion"] == 1
assert mi["id"] == "minimal"
assert mi["supportedIntegrations"] == []
assert mi["infoPlistOverrides"] == {}, mi["infoPlistOverrides"]
assert mi["packageManifest"] == "Package.swift"
PY

    # Core libraries must NEVER import SwiftUI or AppKit
    for preset in menuBar minimal; do
        if grep -rnE '^\s*import\s+(SwiftUI|AppKit)\b' "$ROOT/Templates/Presets/$preset/Sources/__MODULE__Core" >/dev/null 2>&1; then
            fail "$preset Core target must not import SwiftUI or AppKit"
        fi
    done

    # menuBar sources must NOT poll, read clipboard, register login items, or declare a WindowGroup
    if grep -rnE '\b(NSPasteboard|SMAppService|Timer\.scheduledTimer|Timer\.publish|Task\.sleep|WindowGroup)\b' \
        "$ROOT/Templates/Presets/menuBar/Sources" >/dev/null 2>&1; then
        grep -rnE '\b(NSPasteboard|SMAppService|Timer\.scheduledTimer|Timer\.publish|Task\.sleep|WindowGroup)\b' \
            "$ROOT/Templates/Presets/menuBar/Sources" >&2 || true
        fail "menuBar preset violates offline/no-polling/no-login-item/no-WindowGroup invariants"
    fi

    # Upstream docs/PRESETS.md must exist and resolve all relative links
    [[ -f "$ROOT/docs/PRESETS.md" ]] || fail "Missing docs/PRESETS.md"
    python3 - "$ROOT/docs/PRESETS.md" "$ROOT" <<'PY'
import os, re, sys
doc_path, root = sys.argv[1], os.path.abspath(sys.argv[2])
raw = open(doc_path, encoding="utf-8").read()
link_re = re.compile(r'!?\[[^\]]*\]\(([^)]+)\)')
inline_code_re = re.compile(r'`[^`]*`')
in_fence = False
for lineno, line in enumerate(raw.splitlines(), 1):
    s = line.lstrip()
    if s.startswith("```") or s.startswith("~~~"):
        in_fence = not in_fence
        continue
    if in_fence:
        continue
    for m in link_re.finditer(inline_code_re.sub("", line)):
        dest = m.group(1).strip().split()[0]
        if dest.startswith(("#", "http://", "https://")):
            continue
        dest_path = dest.split("#", 1)[0]
        resolved = os.path.normpath(os.path.join(os.path.dirname(doc_path), dest_path))
        assert os.path.exists(resolved), f"Broken link in docs/PRESETS.md:{lineno} -> {dest}"
PY

    pass "1. Static preset manifests, Core UI-independence, menuBar invariants, and docs/PRESETS.md links"
}

# ---------------------------------------------------------------------------
# 2. menuBar preset end-to-end (M5)
# ---------------------------------------------------------------------------
test_menubar_preset_e2e() {
    local cfg="$WORK/menubar-direct-sandboxed.json"
    local dry_dest="$WORK/menubar-dry-should-not-exist"
    local dest="$WORK/ClipNote"
    local scratch="$WORK/scratch-menubar"
    local dev_scratch="$WORK/scratch-menubar-dev"
    local dev_out="$WORK/out-menubar-dev"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Clip Note",
  "moduleName": "ClipNote",
  "bundleID": "dev.example.ClipNote",
  "description": "Quick offline scratchpad in the menu bar.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Clip Note Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "menuBar",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false,
  "repository": null
}
JSON

    # Dry run creates zero files
    local dry_json
    dry_json="$("$FACTORY" init --config "$cfg" --destination "$dry_dest" --dry-run --json)"
    [[ ! -e "$dry_dest" ]] || fail "menuBar dry-run created $dry_dest"
    python3 - "$dry_json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["status"] == "ok" and data["exitCode"] == 0
assert data["plan"]["preset"] == "menuBar"
assert "Sources/ClipNote/ClipNoteApp.swift" in data["plan"]["filesToCreate"]
assert "Sources/ClipNote/MenuBarContentView.swift" in data["plan"]["filesToCreate"]
assert "Sources/ClipNoteCore/AppLifecyclePolicy.swift" in data["plan"]["filesToCreate"]
assert "Sources/ClipNoteCore/QuickScratchpadModel.swift" in data["plan"]["filesToCreate"]
PY

    # Real generation
    local init_json
    init_json="$("$FACTORY" init --config "$cfg" --destination "$dest" --json)"
    printf '%s\n' "$init_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'

    assert_app_identity "$dest" "ClipNote" "Clip Note" "dev.example.ClipNote" "public.app-category.utilities" "true"
    assert_no_template_only_ci "$dest"
    assert_no_template_markers "$dest" stripped
    assert_repo_metadata "$dest" ""
    assert_attribution_preserved "$dest"
    assert_generated_core_markdown_links "$dest"

    # Verify LSUIElement == true in Resources/Info.plist
    local lsui_val
    lsui_val="$(swift "$dest/Scripts/lib/plist_tool.swift" get "$dest/Resources/Info.plist" LSUIElement)"
    [[ "$lsui_val" == "true" ]] || fail "menuBar Resources/Info.plist LSUIElement expected 'true', got '$lsui_val'"

    # Verify zero stray desktop/template assets
    if grep -rnE '\b(Greeting|SampleGuide|TextInspector|WindowGroup)\b' "$dest/Sources" "$dest/Tests" >/dev/null 2>&1; then
        grep -rnE '\b(Greeting|SampleGuide|TextInspector|WindowGroup)\b' "$dest/Sources" "$dest/Tests" >&2 || true
        fail "menuBar generated project contains stray desktop/template symbols"
    fi

    # Debug build, release build, and Swift Testing suites
    (cd "$dest" && swift build --scratch-path "$scratch") || fail "menuBar debug build failed"
    (cd "$dest" && swift build -c release --scratch-path "$scratch") || fail "menuBar release build failed"
    (cd "$dest" && swift test --scratch-path "$scratch") || fail "menuBar swift test failed"

    # Bundled debug app via Scripts/dev-app.sh --no-open
    local dev_json
    dev_json="$(cd "$dest" && bash Scripts/dev-app.sh --no-open --scratch-path "$dev_scratch" --output-dir "$dev_out" --json)"
    python3 - "$dev_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "ok", d
assert d["architecture"] == "arm64", d
assert d["sandbox"] is True, d
assert d["opened"] is False, d
PY
    verify_signed_app_bundle "$dev_out/ClipNote.app" "ClipNote" "true" "true" "menuBar dev-app"

    # Local ad-hoc release bundle via Scripts/release.sh --mode local
    (cd "$dest" && bash Scripts/release.sh --mode local >/dev/null)
    local local_app="$dest/dist/local/ClipNote.app"
    verify_signed_app_bundle "$local_app" "ClipNote" "true" "true" "menuBar release --mode local"

    # factory audit-privacy
    local audit_json
    audit_json="$("$FACTORY" audit-privacy --path "$dest" --json)"
    printf '%s\n' "$audit_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["command"]=="audit-privacy" and d["status"]=="ok" and d["exitCode"]==0'

    pass "2. menuBar preset (M5): dry-run, init, LSUIElement=true, debug+release+test, dev-app, release --mode local, audit-privacy"
}

# ---------------------------------------------------------------------------
# 3. minimal preset end-to-end (M1) with AppLifecyclePolicy & zero bloat
# ---------------------------------------------------------------------------
test_minimal_preset_e2e() {
    local cfg="$WORK/minimal-direct-sandboxed.json"
    local dest="$WORK/TinyPad"
    local scratch="$WORK/scratch-minimal"
    local dev_scratch="$WORK/scratch-minimal-dev"
    local dev_out="$WORK/out-minimal-dev"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Tiny Pad",
  "moduleName": "TinyPad",
  "bundleID": "dev.example.TinyPad",
  "description": "Minimal native macOS canvas.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Tiny Pad Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "minimal",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false,
  "repository": null
}
JSON

    local init_json
    init_json="$("$FACTORY" init --config "$cfg" --destination "$dest" --json)"
    printf '%s\n' "$init_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'

    assert_app_identity "$dest" "TinyPad" "Tiny Pad" "dev.example.TinyPad" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$dest"
    assert_no_template_markers "$dest" stripped
    assert_repo_metadata "$dest" ""
    assert_attribution_preserved "$dest"
    assert_generated_core_markdown_links "$dest"

    # Verify minimal has AppLifecyclePolicy + tests and ZERO bloat
    [[ -f "$dest/Sources/TinyPadCore/AppLifecyclePolicy.swift" ]] || fail "minimal missing AppLifecyclePolicy.swift"
    [[ -f "$dest/Tests/TinyPadCoreTests/AppLifecyclePolicyTests.swift" ]] || fail "minimal missing AppLifecyclePolicyTests.swift"

    if grep -rnE '\b(Greeting|TextInspector|MenuBarExtra|QuickScratchpad|SampleGuide|FoundationModels|AppIntents)\b' \
        "$dest/Sources" "$dest/Tests" >/dev/null 2>&1; then
        grep -rnE '\b(Greeting|TextInspector|MenuBarExtra|QuickScratchpad|SampleGuide|FoundationModels|AppIntents)\b' \
            "$dest/Sources" "$dest/Tests" >&2 || true
        fail "minimal preset contains disallowed bloat or integration references"
    fi

    # Verify LSUIElement is NOT set to true in minimal Info.plist
    python3 - "$dest/Resources/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as fh:
    info = plistlib.load(fh)
assert info.get("LSUIElement") is not True, f"minimal preset must not set LSUIElement=True: {info.get('LSUIElement')!r}"
PY

    # Debug build, release build, and Swift Testing suites
    (cd "$dest" && swift build --scratch-path "$scratch") || fail "minimal debug build failed"
    (cd "$dest" && swift build -c release --scratch-path "$scratch") || fail "minimal release build failed"
    (cd "$dest" && swift test --scratch-path "$scratch") || fail "minimal swift test failed"

    # Bundled debug app via Scripts/dev-app.sh --no-open
    local dev_json
    dev_json="$(cd "$dest" && bash Scripts/dev-app.sh --no-open --scratch-path "$dev_scratch" --output-dir "$dev_out" --json)"
    python3 - "$dev_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "ok", d
assert d["architecture"] == "arm64", d
assert d["sandbox"] is True, d
assert d["opened"] is False, d
PY
    verify_signed_app_bundle "$dev_out/TinyPad.app" "TinyPad" "absent" "true" "minimal dev-app"

    # Local ad-hoc release bundle via Scripts/release.sh --mode local
    (cd "$dest" && bash Scripts/release.sh --mode local >/dev/null)
    local local_app="$dest/dist/local/TinyPad.app"
    verify_signed_app_bundle "$local_app" "TinyPad" "absent" "true" "minimal release --mode local"

    # factory audit-privacy
    local audit_json
    audit_json="$("$FACTORY" audit-privacy --path "$dest" --json)"
    printf '%s\n' "$audit_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["command"]=="audit-privacy" and d["status"]=="ok" and d["exitCode"]==0'

    pass "3. minimal preset (M1): init, lifecycle policy, zero bloat, debug+release+test, dev-app, release --mode local, audit-privacy"
}

# ---------------------------------------------------------------------------
# 4. Negative check: menuBar rejects unsupported integrations
# ---------------------------------------------------------------------------
test_menubar_rejects_unsupported_integration() {
    local cfg="$WORK/invalid-menubar-integration.json"
    local dest="$WORK/invalid-menubar-dest"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Bad Menu",
  "moduleName": "BadMenu",
  "bundleID": "dev.example.BadMenu",
  "description": "Should fail validation.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Bad Menu Contributors",
  "distribution": "direct",
  "sandbox": true,
  "preset": "menuBar",
  "capabilities": [],
  "integrations": ["appIntents"],
  "keepScaffolding": false,
  "repository": null
}
JSON

    local out rc=0
    set +e
    out="$("$FACTORY" init --config "$cfg" --destination "$dest" --json 2>&1)"
    rc=$?
    set -e

    [[ "$rc" -ne 0 ]] || fail "menuBar with unsupported integration must fail"
    [[ ! -e "$dest" ]] || fail "Failed menuBar init created destination $dest"
    python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error" and d["exitCode"] != 0
allowed_codes = {"config.unsupported_integration", "integration.not_installed"}
assert any(x["code"] in allowed_codes for x in d["diagnostics"]), d["diagnostics"]
PY

    pass "4. Negative check: menuBar rejects unsupported integration without creating destination"
}

test_static_preset_contracts
test_menubar_preset_e2e
test_minimal_preset_e2e
test_menubar_rejects_unsupported_integration

echo
printf '\033[1;32mAll %d C3 preset and lifecycle test groups passed.\033[0m\n' "$PASS_COUNT"
