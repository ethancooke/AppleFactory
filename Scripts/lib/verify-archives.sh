#!/usr/bin/env bash
# Inspect an unmodified local package using only its archives, the source plists and verification tools.
set -euo pipefail
[[ $# == 1 && -d "$1" ]] || { echo "Usage: verify-archives.sh <local-artifacts-directory>" >&2; exit 2; }
DIST="$(cd "$1" && pwd -P)"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$ROOT"
source Scripts/lib/assemble-bundle.sh
INFO=Resources/Info.plist
ENT=Resources/Entitlements.plist
PROFILE="$(ab_resolve_profile "$INFO" "$ENT")"

# Derive expected artifact names from the project and validated version. Never execute paths
# supplied by a sidecar or follow a checksum file to a different archive.
fields="$(python3 -I - "$DIST" "$INFO" "$PROFILE" "$ENT" <<'PY'
import hashlib, json, plistlib, re, sys
from pathlib import Path

folder, info, profile, entitlements = sys.argv[1:]
folder = Path(folder)
source = plistlib.loads(Path(info).read_bytes())
sandbox = plistlib.loads(Path(entitlements).read_bytes()).get("com.apple.security.app-sandbox", False)
metadata = json.loads((folder / "build-metadata.json").read_bytes())
module = source["CFBundleExecutable"]
version, build = metadata["version"], metadata["build"]
if not re.fullmatch(r"[a-zA-Z_][a-zA-Z_0-9]*", module) or not all(
    re.fullmatch(r"[0-9][a-zA-Z0-9._+-]*", v) for v in (version, build)
):
    sys.exit("Invalid product, version or build.")
expected = dict(mode="local", distribution=profile, signed="ad-hoc", executable=module,
                appName=module, bundleID=source["CFBundleIdentifier"], architecture="arm64",
                minimumSystemVersion=source["LSMinimumSystemVersion"])
if (metadata["schemaVersion"] != 1 or any(metadata[k] != v for k, v in expected.items())
        or metadata["publishable"] is not False or metadata["sandbox"] is not sandbox
        or metadata["privacyManifestIncluded"] is not Path(info).with_name("PrivacyInfo.xcprivacy").is_file()):
    sys.exit("Package metadata disagrees with the local project.")
for ext in ("zip", "dmg"):
    name = f"{module}-{version}.{ext}"
    if any(p.is_symlink() or not p.is_file() for p in [folder/name, folder/(name+".sha256")]):
        sys.exit(f"Missing or linked artifact for {name}.")
    if metadata["artifacts"][ext] != name or metadata["artifacts"][ext+"Sha256"] != name+".sha256":
        sys.exit("Unexpected artifact names.")
    digest = hashlib.sha256()
    with (folder / name).open("rb") as archive:
        for chunk in iter(lambda: archive.read(1024*1024), b""):
            digest.update(chunk)
    if (folder / (name+".sha256")).read_text().split() != [digest.hexdigest(), name]:
        sys.exit(f"Checksum mismatch for {name}.")
intents = source.get("AppleFactoryAppIntents", False)
if type(intents) is not bool:
    sys.exit("Invalid App Intents setting.")
print(module, version, build, source["LSMinimumSystemVersion"], int(intents))
PY
)"
read -r module version build min_os intents <<< "$fields"
work="$(mktemp -d)"
mounted=0
cleanup() {
    if [[ "$mounted" == 1 ]]; then
        hdiutil detach "$work/disk" -quiet || return 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

verify_archive_app() {
    local app="$1"
    [[ -d "$app" && ! -L "$app" ]] || { echo "Missing archived app." >&2; return 1; }
    ab_verify_signed_bundle --app "$app" --executable "$module" --source-info-plist "$INFO" \
        --entitlements "$ENT" --version "$version" --build "$build" --min-os "$min_os" --profile "$PROFILE"
    python3 -I - "$INFO" "$app/Contents/Info.plist" "$version" "$build" <<'PY'
import plistlib, sys
from pathlib import Path

source, bundled, version, build = sys.argv[1:]
expected = plistlib.loads(Path(source).read_bytes())
expected.update(CFBundleShortVersionString=version, CFBundleVersion=build)
if plistlib.loads(Path(bundled).read_bytes()) != expected:
    sys.exit("Archived Info.plist does not match the project.")
PY
    if [[ "$intents" == 1 ]]; then
        bash Scripts/lib/verify-appintents-metadata.sh verify --app "$app" --json
    elif [[ -e "$app/Contents/Resources/Metadata.appintents" ]]; then
        echo "Unexpected App Intents metadata." >&2
        return 1
    fi
}

mkdir "$work/zip" "$work/disk"
ditto -x -k "$DIST/$module-$version.zip" "$work/zip"
verify_archive_app "$work/zip/$module.app"
hdiutil attach "$DIST/$module-$version.dmg" -readonly -nobrowse -mountpoint "$work/disk" -quiet
mounted=1
verify_archive_app "$work/disk/$module.app"
diff -qr "$work/zip/$module.app" "$work/disk/$module.app"
echo "Verified local ZIP and DMG for $module $version ($build)."
