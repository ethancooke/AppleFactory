#!/usr/bin/env bash
# Exercises real ad-hoc publication twice in a disposable fixture. Never use developer credentials.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/Scripts/tests/lib-assertions.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
copy_template_fixture "$ROOT" "$WORK/project"
cd "$WORK/project"
export SIGN_IDENTITY=-
unset VERSION BUILD DIST_DIR RELEASE_MODE CODESIGN_BIN PRIVACY_MANIFEST
DEV="$WORK/debug output"
DIST="$WORK/release output"
mkdir "$DEV" "$DIST" "$WORK/tools"
echo sentinel > "$DEV/keep.txt"
echo sentinel > "$DIST/keep.txt"
ln -s "$DEV" "$WORK/link"
ln -s "$WORK/nonexistent" "$WORK/dangling"
echo sentinel > "$WORK/file"
cat > "$WORK/tools/swift" <<'SH'
#!/bin/bash
echo invoked > "$SWIFT_LOG"
if [[ "${CANCEL:-}" == 1 ]]; then
    kill -TERM "$PPID"
fi
exit 7
SH
chmod +x "$WORK/tools/swift"
export SWIFT_LOG="$WORK/swift-invoked"

reject() {
    if PATH="$WORK/tools:$PATH" "$@" >"$WORK/result" 2>&1; then
        assert_fail "Unsafe destination accepted by $*"
    fi
    [[ ! -f "$SWIFT_LOG" ]] || assert_fail "Unsafe destination reached the compiler: $*"
    grep -q 'ERROR:' "$WORK/result" || { cat "$WORK/result"; assert_fail "Missing diagnostic from $*"; }
}

for script in Scripts/dev-app.sh Scripts/release.sh; do
    for path in "" / "$WORK" "$WORK/project" "$WORK/file" "$WORK/dangling" "$WORK/link/sub" "$WORK/link" "$WORK/x/../out"; do
        reject bash "$script" --output-dir "$path"
    done
done
reject env DIST_DIR="$WORK/file" bash Scripts/release.sh
reject env VERSION="../../escape" bash Scripts/release.sh
reject env BUILD="../invalid" bash Scripts/release.sh
reject env TMPDIR="$WORK/link" bash Scripts/release.sh
reject bash Scripts/dev-app.sh --scratch-path ""
reject bash Scripts/dev-app.sh --scratch-path "$WORK/link/build"
reject bash Scripts/dev-app.sh --scratch-path "$WORK/project"
grep -qx sentinel "$WORK/file"

mkdir "$DEV/AppTemplate.app"
echo sentinel > "$DEV/AppTemplate.app/keep.txt"
reject bash Scripts/dev-app.sh --output-dir "$DEV"
grep -qx sentinel "$DEV/AppTemplate.app/keep.txt"
mv "$DEV/AppTemplate.app" "$WORK/unowned.app"
ln -s "$WORK/unowned.app" "$DIST/AppTemplate.app"
reject bash Scripts/release.sh --output-dir "$DIST"
unlink "$DIST/AppTemplate.app"
echo sentinel > "$DIST/build-metadata.json"
reject bash Scripts/release.sh --output-dir "$DIST"
grep -qx sentinel "$DIST/build-metadata.json"
mv "$DIST/build-metadata.json" "$WORK/unowned.json"
assert_pass "Unsafe paths, ancestors, symlinks, and collisions rejected before compilation"

# A display name containing a path separator is metadata only.
plutil -replace CFBundleName -string "../Display Name" Resources/Info.plist
dev=(bash Scripts/dev-app.sh --no-open --output-dir "$DEV")
local_package=(bash Scripts/release.sh --mode local --skip-tests --output-dir "$DIST")
for round in 1 2; do
    "${dev[@]}" >"$WORK/dev.log"
    SIGN_IDENTITY="Developer ID Application: Must be ignored" "${local_package[@]}" --version "1.0.$round" >"$WORK/release.log"
    for dir in "$DEV" "$DIST"; do
        grep -qx sentinel "$dir/keep.txt"
        codesign --verify --deep --strict "$dir/AppTemplate.app"
    done
    [[ -f "$DIST/AppTemplate-1.0.$round.dmg" && -f "$DIST/AppTemplate-1.0.$round.zip" ]]
done
[[ ! -e "$DIST/AppTemplate-1.0.1.zip" && ! -e "$WORK/Display Name.app" ]]
assert_pass "Repeat verified ad-hoc builds replace only owned artifacts"

snapshot() {
    find "$DEV" "$DIST" -type f -exec shasum -a 256 {} + | LC_ALL=C sort
}
snapshot > "$WORK/before"
for script in dev release; do
    if [[ "$script" == dev ]]; then
        command_args=("${dev[@]}")
    else
        command_args=("${local_package[@]}")
    fi
    rm -f "$SWIFT_LOG"
    status=0
    env PATH="$WORK/tools:$PATH" CANCEL=1 "${command_args[@]}" > "$WORK/cancel.log" 2>&1 || status=$?
    [[ -f "$SWIFT_LOG" && "$status" == 143 ]] || assert_fail "Cancellation did not reach $script"
    snapshot | cmp "$WORK/before" -
done
if CODESIGN_BIN=/usr/bin/false "${dev[@]}" >"$WORK/fail.log" 2>&1; then
    assert_fail "Failed signature published an app"
fi
grep -q 'Signing with identity' "$WORK/fail.log"
snapshot | cmp "$WORK/before" -
rm -f "$SWIFT_LOG"
echo sentinel > "$DEV/AppTemplate.app/keep.txt"
reject "${dev[@]}"
grep -qx sentinel "$DEV/AppTemplate.app/keep.txt"
echo sentinel > "$DIST/AppTemplate-1.0.2.zip"
reject "${local_package[@]}"
grep -qx sentinel "$DIST/AppTemplate-1.0.2.zip"
assert_pass "Cancellation, failed signing and modified output preserve prior files"
