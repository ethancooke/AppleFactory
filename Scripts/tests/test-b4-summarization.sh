#!/usr/bin/env bash
#
# End-to-end regression suite for Wave 4 / Task B4 (On-Device Summarization):
#   1. Static contracts on Templates/Integrations/onDeviceSummarization/integration.json,
#      Core framework isolation (Foundation-only), no prewarm/clipboard/network/logging leaks,
#      and docs/ON_DEVICE_AI.md markdown link integrity.
#   2. Desktop preset WITH ["onDeviceSummarization"]:
#      - dry-run plans summarization sources & DefaultInspectorExtension.swift override without creating files
#      - generation replaces DefaultInspectorExtension.swift, leaves zero __MODULE__ tokens
#      - debug & release builds compile cleanly with ZERO compiler warnings
#      - swift test executes OnDeviceSummarization + desktop + Core suites (ZERO real model calls)
#      - release binary weak-links FoundationModels (LC_LOAD_WEAK_DYLIB) if linked, preserving macOS 14 launch
#      - Scripts/dev-app.sh --no-open & Scripts/release.sh --mode local produce strict-signed arm64 sandboxed bundles
#        with ZERO network entitlements or permission keys
#      - factory audit-privacy passes with ZERO new permissions or network entitlements
#   3. Desktop preset WITHOUT integrations ([]):
#      - ZERO FoundationModels imports/references or Summarization files in Sources/ and Tests/
#      - DefaultInspectorExtension.swift returns EmptyInspectorActionExtension()
#      - debug & release builds + swift test pass cleanly with ZERO warnings
#   4. Negative cases:
#      - minimal and menuBar presets reject ["onDeviceSummarization"] cleanly without creating files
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

run_swift_zero_warnings() {
    local workdir="$1"
    local label="$2"
    shift 2
    local log_file="$WORK/swift-$(echo "$label" | tr ' /:' '---').log"

    if ! (cd "$workdir" && "$@" >"$log_file" 2>&1); then
        cat "$log_file" >&2
        fail "$label: command failed ($*)"
    fi

    if grep -E '(^| )warning:' "$log_file" >/dev/null 2>&1; then
        cat "$log_file" >&2
        fail "$label: compiler emitted warnings"
    fi
}

verify_signed_app_bundle() {
    local app_path="$1"
    local executable="$2"
    local expected_sandbox="$3"
    local label="$4"

    [[ -d "$app_path" ]] || fail "$label: missing .app bundle at $app_path"

    codesign --verify --deep --strict "$app_path" >/dev/null 2>&1 \
        || fail "$label: codesign --verify --deep --strict failed for $app_path"

    local archs
    archs="$(lipo -archs "$app_path/Contents/MacOS/$executable")"
    [[ "$archs" == "arm64" ]] || fail "$label: expected exact lipo -archs 'arm64', got '$archs'"

    local bundle_plist="$app_path/Contents/Info.plist"
    plutil -lint "$bundle_plist" >/dev/null 2>&1 || fail "$label: invalid bundle Info.plist"

    # Assert zero unexpected privacy usage description keys
    python3 - "$bundle_plist" "$label" <<'PY'
import plistlib, sys
plist_path, label = sys.argv[1:3]
with open(plist_path, "rb") as fh:
    info = plistlib.load(fh)
usage_keys = [k for k in info if k.endswith("UsageDescription")]
assert not usage_keys, f"{label}: unexpected privacy usage keys in Info.plist: {usage_keys}"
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
for net_key in ("com.apple.security.network.client", "com.apple.security.network.server"):
    assert ent.get(net_key) is not True, f"{label}: unexpected network entitlement {net_key}"
PY
    rm -f "$ent_xml"
}

assert_markdown_links() {
    local base_dir="$1"
    local rel_doc="$2"
    python3 - "$base_dir" "$rel_doc" <<'PY'
import os, re, sys

root = os.path.abspath(sys.argv[1])
rel = sys.argv[2]
path = os.path.join(root, rel)
assert os.path.isfile(path), f"Missing doc: {path}"

link_re = re.compile(r'!?\[[^\]]*\]\(([^)]+)\)')
inline_code_re = re.compile(r'`[^`]*`')
html_comment_re = re.compile(r'<!--.*?-->', re.DOTALL)

raw = open(path, encoding="utf-8").read()
cleaned = html_comment_re.sub(lambda m: "\n" * m.group(0).count("\n"), raw)
in_fence = False
fence_char = None
broken = []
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
}

# ---------------------------------------------------------------------------
# 1. Static checks on manifest, Core isolation, laziness/privacy invariants, docs
# ---------------------------------------------------------------------------
test_static_contracts() {
    local integ_dir="$ROOT/Templates/Integrations/onDeviceSummarization"
    local manifest="$integ_dir/integration.json"

    python3 -m json.tool "$manifest" >/dev/null

    python3 - "$manifest" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
assert data["schemaVersion"] == 1
assert data["id"] == "onDeviceSummarization"
assert data["supportedPresets"] == ["desktop"], data["supportedPresets"]
assert "Sources/__MODULE__Core/Integrations/Summarization" in data["sourceDirectories"]
assert "Sources/__MODULE__/Integrations/Summarization" in data["sourceDirectories"]
assert "Tests/__MODULE__Tests/Integrations/Summarization" in data["sourceDirectories"]
assert data["replaceFiles"] == [{
    "source": "Overrides/DefaultInspectorExtension.swift",
    "destination": "Sources/__MODULE__/Support/DefaultInspectorExtension.swift",
}], data["replaceFiles"]
PY

    # Core summarization contract must remain Foundation-only (no FoundationModels, SwiftUI, or AppKit)
    if grep -rnE '^\s*import\s+(FoundationModels|SwiftUI|AppKit)\b' \
        "$integ_dir/Sources/__MODULE__Core" >/dev/null 2>&1; then
        fail "Core summarization sources must not import FoundationModels, SwiftUI, or AppKit"
    fi

    # Production summarization sources must never prewarm, access clipboard/network, sleep, or log user text
    if grep -rnE '\b(prewarm|URLSession|NSPasteboard|Task\.sleep|NSLog|Logger|os_log)\b|\bprint\s*\(' \
        "$integ_dir/Sources" "$integ_dir/Overrides" >/dev/null 2>&1; then
        grep -rnE '\b(prewarm|URLSession|NSPasteboard|Task\.sleep|NSLog|Logger|os_log)\b|\bprint\s*\(' \
            "$integ_dir/Sources" "$integ_dir/Overrides" >&2 || true
        fail "Summarization sources violate lazy/no-network/no-logging/no-sleep invariants"
    fi

    # Tests must not use Task.sleep timing races
    if grep -rnE '\bTask\.sleep\b' "$integ_dir/Tests" >/dev/null 2>&1; then
        fail "Summarization tests must use deterministic continuation gates instead of Task.sleep"
    fi

    assert_markdown_links "$ROOT" "docs/ON_DEVICE_AI.md"

    pass "1. Static contracts: manifest, Core isolation, lazy/privacy/no-sleep guards, docs/ON_DEVICE_AI.md links"
}

# ---------------------------------------------------------------------------
# 2. Desktop WITH ["onDeviceSummarization"] end-to-end
# ---------------------------------------------------------------------------
test_desktop_with_summarization() {
    local cfg="$WORK/desktop-with-b4.json"
    local dry_dest="$WORK/SummaryDeskDry"
    local dest="$WORK/SummaryDesk"
    local scratch="$WORK/scratch-b4"
    local dev_scratch="$WORK/scratch-b4-dev"
    local dev_out="$WORK/out-b4-dev"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Summary Desk",
  "moduleName": "SummaryDesk",
  "bundleID": "dev.example.SummaryDesk",
  "description": "Local text inspector with optional on-device summarization.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Moss & Pine",
  "distribution": "direct",
  "sandbox": true,
  "preset": "desktop",
  "capabilities": [],
  "integrations": ["onDeviceSummarization"],
  "keepScaffolding": false,
  "repository": null
}
JSON

    # Dry run must plan integration files and create nothing on disk
    local dry_json
    dry_json="$("$FACTORY" init --config "$cfg" --destination "$dry_dest" --dry-run --json)"
    [[ ! -e "$dry_dest" ]] || fail "desktop+B4 dry-run created $dry_dest"
    python3 - "$dry_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "ok" and d["exitCode"] == 0, d
assert d["plan"]["integrations"] == ["onDeviceSummarization"], d["plan"]["integrations"]
files = set(d["plan"]["filesToCreate"])
for expected in (
    "Sources/SummaryDeskCore/Integrations/Summarization/TextSummarizing.swift",
    "Sources/SummaryDesk/Integrations/Summarization/FoundationModelsSummarizer.swift",
    "Sources/SummaryDesk/Integrations/Summarization/SummarizationViewModel.swift",
    "Sources/SummaryDesk/Integrations/Summarization/SummarizationInspectorExtension.swift",
    "Sources/SummaryDesk/Support/DefaultInspectorExtension.swift",
    "Tests/SummaryDeskTests/Integrations/Summarization/FakeTextSummarizer.swift",
    "Tests/SummaryDeskTests/Integrations/Summarization/SummarizationTests.swift",
):
    assert expected in files, f"Missing planned file: {expected}"
PY

    # Real generation
    local init_json
    init_json="$("$FACTORY" init --config "$cfg" --destination "$dest" --json)"
    printf '%s\n' "$init_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'

    assert_app_identity "$dest" "SummaryDesk" "Summary Desk" "dev.example.SummaryDesk" "public.app-category.productivity" "true"
    assert_no_template_only_ci "$dest"
    assert_no_template_markers "$dest" stripped
    assert_markdown_links "$dest" "docs/ON_DEVICE_AI.md"

    # Verify override replaced DefaultInspectorExtension.swift cleanly and zero __MODULE__ tokens remain
    grep -q 'SummarizationInspectorExtension()' "$dest/Sources/SummaryDesk/Support/DefaultInspectorExtension.swift" \
        || fail "DefaultInspectorExtension.swift was not overridden to return SummarizationInspectorExtension()"
    if grep -rn '__MODULE__\|__DISPLAY_NAME__\|__BUNDLE_ID__' "$dest/Sources" "$dest/Tests" >/dev/null 2>&1; then
        fail "Generated desktop+B4 project contains unreplaced template tokens"
    fi

    # Debug build (zero warnings)
    run_swift_zero_warnings "$dest" "desktop+B4 debug build" swift build --scratch-path "$scratch"

    # Release build (zero warnings)
    run_swift_zero_warnings "$dest" "desktop+B4 release build" swift build -c release --scratch-path "$scratch"

    # Verify weak linking of FoundationModels on the release binary when linked
    local release_bin="$scratch/release/SummaryDesk"
    [[ -x "$release_bin" ]] || fail "Missing release executable at $release_bin"
    python3 - "$release_bin" <<'PY'
import subprocess, sys
out = subprocess.check_output(["otool", "-l", sys.argv[1]], text=True)
blocks = out.split("Load command ")
for block in blocks:
    if "FoundationModels.framework" in block:
        assert "LC_LOAD_WEAK_DYLIB" in block, (
            "FoundationModels.framework must be weak-linked (LC_LOAD_WEAK_DYLIB) for macOS 14+ compatibility:\n"
            + block
        )
PY

    # Swift Testing suite (all summarization + desktop + Core tests, zero live model calls)
    local test_log="$WORK/desktop-b4-test.log"
    if ! (cd "$dest" && swift test --scratch-path "$scratch" >"$test_log" 2>&1); then
        cat "$test_log" >&2
        fail "desktop+B4 swift test failed"
    fi
    grep -q 'OnDeviceSummarization' "$test_log" \
        || { cat "$test_log" >&2; fail "Expected OnDeviceSummarization test suite to execute"; }
    grep -q 'TextInspectorViewModel' "$test_log" \
        || { cat "$test_log" >&2; fail "Expected TextInspectorViewModel test suite to execute"; }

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
    verify_signed_app_bundle "$dev_out/SummaryDesk.app" "SummaryDesk" "true" "desktop+B4 dev-app"

    # Local ad-hoc release bundle via Scripts/release.sh --mode local
    (cd "$dest" && bash Scripts/release.sh --mode local >/dev/null)
    local local_app="$dest/dist/local/SummaryDesk.app"
    verify_signed_app_bundle "$local_app" "SummaryDesk" "true" "desktop+B4 release --mode local"

    # Privacy audit must confirm zero new permissions and zero network entitlements
    local audit_json
    audit_json="$("$FACTORY" audit-privacy --path "$dest" --json)"
    python3 - "$audit_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["command"] == "audit-privacy" and d["status"] == "ok" and d["exitCode"] == 0, d
audit = d.get("audit", d)
# Assert zero capabilities / permission usage keys and zero network entitlements
for key in ("capabilities", "permissions", "usageDescriptions", "detectedCapabilities"):
    if key in audit and isinstance(audit[key], list):
        assert len(audit[key]) == 0, f"Expected no {key}, got {audit[key]}"
ent = audit.get("entitlements", {})
if isinstance(ent, dict):
    assert ent.get("com.apple.security.network.client") is not True, ent
    assert ent.get("com.apple.security.network.server") is not True, ent
PY

    pass "2. Desktop WITH onDeviceSummarization: dry-run, init, 0-warning debug+release, weak-linked FoundationModels, tests, dev-app, release --mode local, audit-privacy"
}

# ---------------------------------------------------------------------------
# 3. Desktop WITHOUT integrations ([]) contains zero FoundationModels/Summarization
# ---------------------------------------------------------------------------
test_desktop_without_integrations() {
    local cfg="$WORK/desktop-plain.json"
    local dest="$WORK/PlainDesk"
    local scratch="$WORK/scratch-plain"

    cat > "$cfg" <<'JSON'
{
  "schemaVersion": 1,
  "displayName": "Plain Desk",
  "moduleName": "PlainDesk",
  "bundleID": "dev.example.PlainDesk",
  "description": "Offline desktop text inspector without optional integrations.",
  "category": "public.app-category.productivity",
  "copyrightHolder": "Moss & Pine",
  "distribution": "direct",
  "sandbox": true,
  "preset": "desktop",
  "capabilities": [],
  "integrations": [],
  "keepScaffolding": false,
  "repository": null
}
JSON

    local init_json
    init_json="$("$FACTORY" init --config "$cfg" --destination "$dest" --json)"
    printf '%s\n' "$init_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["status"]=="ok" and d["exitCode"]==0'

    # Must contain ZERO FoundationModels or Summarization files or imports
    if find "$dest/Sources" "$dest/Tests" -iname '*Summariz*' | grep -q .; then
        fail "Desktop app without integrations must not contain Summarization files"
    fi
    if grep -rnE 'FoundationModels|Summarization|TextSummarizing' "$dest/Sources" "$dest/Tests" >/dev/null 2>&1; then
        grep -rnE 'FoundationModels|Summarization|TextSummarizing' "$dest/Sources" "$dest/Tests" >&2 || true
        fail "Desktop app without integrations must not reference FoundationModels or Summarization"
    fi
    grep -q 'EmptyInspectorActionExtension()' "$dest/Sources/PlainDesk/Support/DefaultInspectorExtension.swift" \
        || fail "Plain desktop app must keep EmptyInspectorActionExtension()"

    run_swift_zero_warnings "$dest" "plain desktop debug build" swift build --scratch-path "$scratch"
    run_swift_zero_warnings "$dest" "plain desktop release build" swift build -c release --scratch-path "$scratch"
    (cd "$dest" && swift test --scratch-path "$scratch" >/dev/null) || fail "plain desktop swift test failed"

    pass "3. Desktop WITHOUT integrations: zero FoundationModels/Summarization code, EmptyInspectorActionExtension, 0-warning build + tests"
}

# ---------------------------------------------------------------------------
# 4. Negative cases: minimal and menuBar reject onDeviceSummarization cleanly
# ---------------------------------------------------------------------------
test_unsupported_presets_rejected() {
    for preset in minimal menuBar; do
        local cfg="$WORK/bad-${preset}.json"
        local dest="$WORK/Bad-${preset}"
        cat > "$cfg" <<JSON
{
  "schemaVersion": 1,
  "displayName": "Bad ${preset}",
  "moduleName": "Bad${preset}App",
  "bundleID": "dev.example.Bad${preset}App",
  "description": "Negative integration check.",
  "category": "public.app-category.utilities",
  "copyrightHolder": "Moss & Pine",
  "distribution": "direct",
  "sandbox": true,
  "preset": "${preset}",
  "capabilities": [],
  "integrations": ["onDeviceSummarization"],
  "keepScaffolding": false,
  "repository": null
}
JSON
        local out rc=0
        out="$("$FACTORY" init --config "$cfg" --destination "$dest" --json 2>&1)" || rc=$?
        [[ "$rc" -ne 0 ]] || fail "$preset preset unexpectedly accepted onDeviceSummarization"
        [[ ! -e "$dest" ]] || fail "$preset negative case created $dest on disk"
        python3 - "$out" "$preset" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["status"] == "error" and d["exitCode"] != 0, d
codes = [diag.get("code") for diag in d.get("diagnostics", [])]
assert "config.unsupported_integration" in codes, f"{sys.argv[2]}: unexpected diagnostics {d}"
PY
    done

    pass "4. Negative cases: minimal and menuBar presets reject onDeviceSummarization cleanly with zero files created"
}

main() {
    test_static_contracts
    test_desktop_with_summarization
    test_desktop_without_integrations
    test_unsupported_presets_rejected

    printf '\n\033[1;32mALL %d WAVE 4 / B4 ON-DEVICE SUMMARIZATION CHECKS PASSED.\033[0m\n' "$PASS_COUNT"
}

main "$@"
