#!/usr/bin/env bash
#
# Regression & isolated ZIP probe suite for Wave 1 · B1 (Portable bundles and resource isolation).
# Runs entirely inside disposable mktemp directories and never writes to the upstream .build/ or dist/.
#
set -euo pipefail

UPSTREAM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$UPSTREAM_ROOT/Scripts/tests/lib-assertions.sh"
TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
TMP_ROOT="$(mktemp -d "$TMP_BASE/applefactory-b1-tests.XXXXXX")"
MOUNTED_DMG_DIR=""

cleanup() {
    local rc=$?
    if [[ -n "$MOUNTED_DMG_DIR" && -d "$MOUNTED_DMG_DIR" ]]; then
        hdiutil detach "$MOUNTED_DMG_DIR" -quiet 2>/dev/null || true
    fi
    rm -rf "$TMP_ROOT"
    exit "$rc"
}
trap cleanup EXIT

PASS_COUNT=0
FAIL_COUNT=0

log() { printf '\033[1;34m[B1]\033[0m %s\n' "$*"; }
pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf '\033[1;32mPASS:\033[0m %s\n' "$*"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf '\033[1;31mFAIL:\033[0m %s\n' "$*" >&2; exit 1; }

realpath_py() {
    python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"
}

copy_upstream_fixture() {
    local dest="$1"
    copy_template_fixture "$UPSTREAM_ROOT" "$dest" || return 1
}

# =============================================================================================
# Test 1 & Test 2 & Test 3:
#   - Contamination protection after `swift test -c release`
#   - Artifact verification (arm64 exact, codesign, hdiutil, shasum, version/build, icon, LICENSE/NOTICE)
#   - Isolated ZIP extraction with build tree hidden + test-only CLI probe
#   - Negative test: deliberately deleting required resource causes probe failure
# =============================================================================================
log "Setting up fixture: fixture-portable-app"
FIX1="$TMP_ROOT/fixture-portable-app"
copy_upstream_fixture "$FIX1"

mkdir -p "$FIX1/Sources/AppTemplateCore/Resources"
printf 'Production payload 42\n' > "$FIX1/Sources/AppTemplateCore/Resources/production-note.txt"

mkdir -p "$FIX1/Tests/AppTemplateCoreTests/Fixtures"
printf 'TEST_ONLY_SECRET\n' > "$FIX1/Tests/AppTemplateCoreTests/Fixtures/secret-test-fixture.txt"

python3 - "$FIX1/Package.swift" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text()
text = text.replace(
    'name: "AppTemplateCore",\n            dependencies: [],',
    'name: "AppTemplateCore",\n            dependencies: [],\n            resources: [.process("Resources")],'
)
text = text.replace(
    'name: "AppTemplateCoreTests",\n            dependencies: ["AppTemplateCore"],',
    'name: "AppTemplateCoreTests",\n            dependencies: ["AppTemplateCore"],\n            resources: [.copy("Fixtures")],'
)
p.write_text(text)
PY

cat > "$FIX1/Sources/AppTemplateCore/Services/FixtureResourceProbe.swift" <<'EOF'
import Foundation

public enum FixtureResourceProbe {
    public struct ProbeResult: Sendable {
        public let content: String
        public let bundlePath: String
    }

    public static func loadProductionNote() -> ProbeResult? {
        guard let bundle = AppResourceBundle.locate(
            named: "AppTemplate_AppTemplateCore",
            fallback: { Bundle.module }
        ) else {
            return nil
        }
        guard let url = bundle.url(forResource: "production-note", withExtension: "txt"),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return ProbeResult(
            content: content.trimmingCharacters(in: .whitespacesAndNewlines),
            bundlePath: bundle.bundleURL.resolvingSymlinksInPath().path
        )
    }
}
EOF

cat > "$FIX1/Sources/AppTemplate/AppTemplateApp.swift" <<'EOF'
import Foundation
import SwiftUI
import AppTemplateCore

@main
struct AppTemplateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        if CommandLine.arguments.contains("--probe-resource") {
            guard let result = FixtureResourceProbe.loadProductionNote() else {
                fputs("ERROR: production resource bundle not found\n", stderr)
                exit(2)
            }
            let mainRoot = Bundle.main.bundleURL.resolvingSymlinksInPath().path
            if AppResourceBundle.isPackagedApp() && !result.bundlePath.hasPrefix(mainRoot + "/") {
                fputs("ERROR: resolved bundle escaped app root: \(result.bundlePath)\n", stderr)
                exit(3)
            }
            print("CONTENT=\(result.content)")
            print("BUNDLE_PATH=\(result.bundlePath)")
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup("AppTemplate") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
    }
}
EOF

log "Test 1: Running swift test -c release BEFORE release.sh to seed stale test bundle in .build"
(
    cd "$FIX1"
    swift test -c release >/dev/null
)

SEEDED_TEST_BUNDLE="$FIX1/.build/arm64-apple-macosx/release/AppTemplate_AppTemplateCoreTests.bundle"
[[ -d "$SEEDED_TEST_BUNDLE" ]] || fail "Expected test bundle to be seeded in fixture .build: $SEEDED_TEST_BUNDLE"

log "Test 1: Running Scripts/release.sh with VERSION=1.2.3 BUILD=42"
(
    cd "$FIX1"
    VERSION="1.2.3" BUILD="42" bash Scripts/release.sh >/dev/null
)

DIST1="$FIX1/dist/local"
APP1="$DIST1/AppTemplate.app"
DMG1="$DIST1/AppTemplate-1.2.3.dmg"
ZIP1="$DIST1/AppTemplate-1.2.3.zip"

[[ ! -e "$FIX1/dist/release" ]] || fail "Ad-hoc local build unexpectedly created $FIX1/dist/release"

[[ -d "$APP1" ]] || fail "Missing $APP1"
[[ -f "$DMG1" && -f "$DMG1.sha256" ]] || fail "Missing DMG or DMG sha256"
[[ -f "$ZIP1" && -f "$ZIP1.sha256" ]] || fail "Missing ZIP or ZIP sha256"

(
    cd "$DIST1"
    shasum -a 256 -c "$(basename "$DMG1").sha256" >/dev/null
    shasum -a 256 -c "$(basename "$ZIP1").sha256" >/dev/null
) || fail "Checksum verification failed"

hdiutil verify "$DMG1" >/dev/null || fail "hdiutil verify failed on $DMG1"

ARCHS="$(lipo -archs "$APP1/Contents/MacOS/AppTemplate")"
[[ "$ARCHS" == "arm64" ]] || fail "Expected exact arm64 archs, got: '$ARCHS'"

codesign --verify --strict --verbose=2 "$APP1" 2>/dev/null || fail "codesign --verify --strict failed"

STAMPED_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP1/Contents/Info.plist")"
STAMPED_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP1/Contents/Info.plist")"
[[ "$STAMPED_VER" == "1.2.3" ]] || fail "Expected CFBundleShortVersionString=1.2.3, got '$STAMPED_VER'"
[[ "$STAMPED_BUILD" == "42" ]] || fail "Expected CFBundleVersion=42, got '$STAMPED_BUILD'"
[[ -f "$APP1/Contents/Resources/AppIcon.icns" ]] || fail "AppIcon.icns missing in packaged app"

MOUNTED_DMG_DIR="$TMP_ROOT/dmg-mount"
mkdir -p "$MOUNTED_DMG_DIR"
hdiutil attach "$DMG1" -nobrowse -readonly -mountpoint "$MOUNTED_DMG_DIR" -quiet
[[ -f "$MOUNTED_DMG_DIR/LICENSE" && -f "$MOUNTED_DMG_DIR/NOTICE" && -d "$MOUNTED_DMG_DIR/AppTemplate.app" ]] \
    || fail "Expected LICENSE, NOTICE, and AppTemplate.app inside DMG"
hdiutil detach "$MOUNTED_DMG_DIR" -quiet
MOUNTED_DMG_DIR=""

pass "Test 1: Clean scratch build, exact arm64, codesign, DMG/ZIP/checksums, version/icon/LICENSE/NOTICE"

log "Test 2: Extracting ZIP to isolated directory and hiding fixture build tree"
EXTRACT_DIR="$TMP_ROOT/isolated-extract"
mkdir -p "$EXTRACT_DIR"
ditto -x -k "$ZIP1" "$EXTRACT_DIR"

mv "$FIX1" "$FIX1.hidden"

EXTRACTED_APP="$EXTRACT_DIR/AppTemplate.app"
codesign --verify --strict --verbose=2 "$EXTRACTED_APP" 2>/dev/null || fail "Extracted app failed codesign verify"

PROBE_OUT="$("$EXTRACTED_APP/Contents/MacOS/AppTemplate" --probe-resource)" || fail "Relocated probe exited nonzero"
printf '%s\n' "$PROBE_OUT" | grep -qx 'CONTENT=Production payload 42' \
    || fail "Unexpected probe content: $PROBE_OUT"

RESOLVED_BUNDLE_PATH="$(realpath_py "$(printf '%s\n' "$PROBE_OUT" | sed -n 's/^BUNDLE_PATH=//p')")"
EXPECTED_RESOURCES_PREFIX="$(realpath_py "$EXTRACTED_APP/Contents/Resources")/"
[[ "$RESOLVED_BUNDLE_PATH" == "${EXPECTED_RESOURCES_PREFIX}AppTemplate_AppTemplateCore.bundle" ]] \
    || fail "Resolved bundle path '$RESOLVED_BUNDLE_PATH' not under '$EXPECTED_RESOURCES_PREFIX'"

if find "$EXTRACTED_APP" -name '*Tests.bundle' | grep -q .; then
    fail "Test bundle leaked into extracted .app"
fi
if find "$EXTRACTED_APP" -name '*secret-test-fixture*' | grep -q .; then
    fail "Test fixture file leaked into extracted .app"
fi
if grep -rn "TEST_ONLY_SECRET" "$EXTRACTED_APP" >/dev/null 2>&1; then
    fail "TEST_ONLY_SECRET content leaked into extracted .app"
fi

pass "Test 2: Isolated ZIP probe resolved production resource inside extracted app with build tree hidden; test fixture absent"

log "Test 3: Negative test — removing required resource bundle must fail the probe"
BROKEN_DIR="$TMP_ROOT/broken-app-copy"
mkdir -p "$BROKEN_DIR"
cp -R "$EXTRACTED_APP" "$BROKEN_DIR/AppTemplate.app"
rm -rf "$BROKEN_DIR/AppTemplate.app/Contents/Resources/AppTemplate_AppTemplateCore.bundle"

set +e
BROKEN_OUT="$("$BROKEN_DIR/AppTemplate.app/Contents/MacOS/AppTemplate" --probe-resource 2>&1)"
BROKEN_RC=$?
set -e
[[ "$BROKEN_RC" -ne 0 ]] || fail "Probe unexpectedly succeeded after deleting resource bundle: $BROKEN_OUT"

pass "Test 3: Negative test confirmed probe exits nonzero ($BROKEN_RC) when resource bundle is removed"

# =============================================================================================
# Test 4: Dependency resource bundle handling
#   4a: Default release.sh blocks dependency resource bundles with actionable diagnostic
#   4b: Opt-in ALLOW_DEPENDENCY_RESOURCE_BUNDLES=1 copies verified dependency bundle into
#       Contents/Resources and resolves after ZIP extraction with source & build tree hidden
# =============================================================================================
log "Test 4: Setting up fixture-dependency-resources with local SwiftPM dependency package"
DEP_PKG="$TMP_ROOT/LocalDep"
mkdir -p "$DEP_PKG/Sources/LocalDepKit/Resources"
cat > "$DEP_PKG/Package.swift" <<'EOF'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LocalDep",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LocalDepKit", targets: ["LocalDepKit"]),
    ],
    targets: [
        .target(
            name: "LocalDepKit",
            resources: [.copy("Resources/dep-payload.txt")]
        ),
    ]
)
EOF
printf 'Dependency payload 99\n' > "$DEP_PKG/Sources/LocalDepKit/Resources/dep-payload.txt"
cat > "$DEP_PKG/Sources/LocalDepKit/LocalDepKit.swift" <<'EOF'
import Foundation

public enum LocalDepKit {
    public static func loadRelocatablePayload() -> (content: String, bundlePath: String)? {
        guard let resourceDir = Bundle.main.resourceURL else { return nil }
        let bundleURL = resourceDir.appendingPathComponent("LocalDep_LocalDepKit.bundle", isDirectory: true)
        guard let bundle = Bundle(url: bundleURL),
              let fileURL = bundle.url(forResource: "dep-payload", withExtension: "txt"),
              let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return nil
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), bundle.bundleURL.resolvingSymlinksInPath().path)
    }
}
EOF

FIX4="$TMP_ROOT/fixture-dependency-resources"
copy_upstream_fixture "$FIX4"

python3 - "$FIX4/Package.swift" "$DEP_PKG" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
dep_path = sys.argv[2]
text = p.read_text()
text = text.replace(
    '    dependencies: [\n        // Add SPM dependencies here, e.g.:\n        // .package(url: "https://github.com/apple/swift-atomics.git", from: "1.2.0"),\n    ],',
    f'    dependencies: [\n        .package(path: "{dep_path}"),\n    ],'
)
text = text.replace(
    'name: "AppTemplateCore",\n            dependencies: [],',
    'name: "AppTemplateCore",\n            dependencies: [.product(name: "LocalDepKit", package: "LocalDep")],'
)
p.write_text(text)
PY

cat > "$FIX4/Sources/AppTemplateCore/Services/DepProbe.swift" <<'EOF'
import Foundation
import LocalDepKit

public enum DepProbe {
    public static func load() -> (content: String, bundlePath: String)? {
        LocalDepKit.loadRelocatablePayload()
    }
}
EOF

cat > "$FIX4/Sources/AppTemplate/AppTemplateApp.swift" <<'EOF'
import Foundation
import SwiftUI
import AppTemplateCore

@main
struct AppTemplateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        if CommandLine.arguments.contains("--probe-dep-resource") {
            guard let result = DepProbe.load() else {
                fputs("ERROR: dependency resource not found\n", stderr)
                exit(2)
            }
            print("DEP_CONTENT=\(result.content)")
            print("DEP_BUNDLE_PATH=\(result.bundlePath)")
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup("AppTemplate") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
    }
}
EOF

log "Test 4a: Verifying default release.sh detects and rejects dependency resource bundle"
set +e
DEP_BLOCK_OUT="$(cd "$FIX4" && SKIP_TESTS=1 bash Scripts/release.sh 2>&1)"
DEP_BLOCK_RC=$?
set -e
[[ "$DEP_BLOCK_RC" -ne 0 ]] || fail "Expected release.sh to reject dependency resource bundle by default"
printf '%s\n' "$DEP_BLOCK_OUT" | grep -q 'LocalDep_LocalDepKit.bundle' \
    || fail "Expected diagnostic naming LocalDep_LocalDepKit.bundle, got: $DEP_BLOCK_OUT"
printf '%s\n' "$DEP_BLOCK_OUT" | grep -q 'ALLOW_DEPENDENCY_RESOURCE_BUNDLES=1' \
    || fail "Expected actionable opt-in hint in diagnostic, got: $DEP_BLOCK_OUT"

pass "Test 4a: Default release.sh detected dependency resource bundle and failed with actionable SwiftPM Bundle.module diagnostic"

log "Test 4b: Verifying opt-in ALLOW_DEPENDENCY_RESOURCE_BUNDLES=1 packages and relocates dependency bundle"
(
    cd "$FIX4"
    SKIP_TESTS=1 ALLOW_DEPENDENCY_RESOURCE_BUNDLES=1 bash Scripts/release.sh >/dev/null
)

DEP_EXTRACT="$TMP_ROOT/dep-extract"
mkdir -p "$DEP_EXTRACT"
ditto -x -k "$FIX4/dist/local/AppTemplate-0.1.0.zip" "$DEP_EXTRACT"

mv "$FIX4" "$FIX4.hidden"
mv "$DEP_PKG" "$DEP_PKG.hidden"

DEP_PROBE_OUT="$("$DEP_EXTRACT/AppTemplate.app/Contents/MacOS/AppTemplate" --probe-dep-resource)" \
    || fail "Relocated dependency resource probe failed"
printf '%s\n' "$DEP_PROBE_OUT" | grep -qx 'DEP_CONTENT=Dependency payload 99' \
    || fail "Unexpected dependency content: $DEP_PROBE_OUT"

DEP_RESOLVED="$(realpath_py "$(printf '%s\n' "$DEP_PROBE_OUT" | sed -n 's/^DEP_BUNDLE_PATH=//p')")"
DEP_EXPECTED="$(realpath_py "$DEP_EXTRACT/AppTemplate.app/Contents/Resources")/LocalDep_LocalDepKit.bundle"
[[ "$DEP_RESOLVED" == "$DEP_EXPECTED" ]] \
    || fail "Dependency bundle path '$DEP_RESOLVED' != '$DEP_EXPECTED'"

pass "Test 4b: Opt-in dependency resource bundle packaged, verified, and resolved inside relocated app"

# =============================================================================================
# Test 5: Preserve previous dist/ outputs on release.sh failure
# =============================================================================================
log "Test 5: Setting up fixture-rollback with pre-existing dist/local/previous-release.txt"
FIX5="$TMP_ROOT/fixture-rollback"
copy_upstream_fixture "$FIX5"

mkdir -p "$FIX5/dist/local"
printf 'keep-me\n' > "$FIX5/dist/local/previous-release.txt"

# Corrupt Resources/Entitlements.plist to trigger a deterministic failure during assembly.
printf '<plist><broken' > "$FIX5/Resources/Entitlements.plist"

set +e
ROLLBACK_OUT="$(cd "$FIX5" && SKIP_TESTS=1 bash Scripts/release.sh 2>&1)"
ROLLBACK_RC=$?
set -e

[[ "$ROLLBACK_RC" -ne 0 ]] || fail "Expected release.sh to fail with malformed Entitlements.plist"
[[ -f "$FIX5/dist/local/previous-release.txt" ]] || fail "dist/local/previous-release.txt was deleted on failure!"
PREV_CONTENT="$(cat "$FIX5/dist/local/previous-release.txt")"
[[ "$PREV_CONTENT" == "keep-me" ]] || fail "dist/local/previous-release.txt content changed: '$PREV_CONTENT'"

if find "$FIX5/dist" -maxdepth 2 \( -name '.dist-staging.*' -o -name '.dist-backup.*' \) | grep -q .; then
    fail "Temporary staging or backup directories were left behind after failure"
fi

pass "Test 5: Pre-existing dist/local/previous-release.txt preserved intact on release.sh failure"

echo
log "All $PASS_COUNT B1 checks passed ($FAIL_COUNT failed)."
