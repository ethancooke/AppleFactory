#!/usr/bin/env bash
# Accept only original archives, sidecars and reference plists. Use verification code from checkout.
set -euo pipefail
[[ $# -ge 2 && $# -le 3 && "$2" =~ ^(yes|no)$ ]] || {
    echo 'Usage: test-archive-consumer.sh <module-directory> yes|no [--negative-probes]' >&2
    exit 2
}
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
PAYLOAD="$(cd "$1" && pwd -P)"
MODULE="$(basename "$PAYLOAD")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unset APPLEFACTORY_TEMPLATE_ROOT APPLEFACTORY_CLI_CACHE
cd "$WORK"

python3 -I - "$PAYLOAD" "$MODULE" "$2" <<'PY'
import plistlib, sys, zipfile
from pathlib import Path

root = Path(sys.argv[1])
module, intents = sys.argv[2], sys.argv[3] == "yes"
assert not any(p.is_symlink() for p in root.rglob("*")), "Unexpected link in payload"
assert {p.name for p in root.iterdir()} == {"Resources", "dist"}
assert {p.name for p in (root / "dist").iterdir()} == {"local"}
dist = root / "dist/local"
archive, = dist.glob("*.zip")
image, = dist.glob("*.dmg")
assert {p.name for p in dist.iterdir()} == {
    archive.name, image.name, archive.name + ".sha256", image.name + ".sha256", "build-metadata.json"
}
with zipfile.ZipFile(archive) as package:
    contents = f"{module}.app/Contents/"
    info = plistlib.loads(package.read(contents + "Info.plist"))
    assert info["CFBundleExecutable"] == module
    assert info.get("AppleFactoryAppIntents", False) is intents, (module, intents)
    metadata = contents + "Resources/Metadata.appintents/"
    if intents:
        for name in ["extract.actionsdata", "version.json"]:
            assert package.getinfo(metadata + name).file_size > 0, (module, name)
    else:
        assert not any(name.startswith(metadata) for name in package.namelist()), module
PY

mkdir -p Scripts/lib dist
cp "$ROOT"/Scripts/lib/{verify-archives.sh,assemble-bundle.sh,verify-appintents-metadata.sh} Scripts/lib/
cp -R "$PAYLOAD/Resources" .
cp -R "$PAYLOAD/dist/local" dist/
[[ ! -e .build && ! -e Sources && ! -e Package.swift ]]
bash Scripts/lib/verify-archives.sh dist/local
diff -r "$PAYLOAD/dist/local" dist/local
echo "PASS $MODULE clean consumer. App Intents metadata expected $2."

if [[ "$#" == 3 ]]; then
    [[ "$3" == --negative-probes ]] || exit 2
    reject() {
        if bash Scripts/lib/verify-archives.sh dist/local >rejected.log 2>&1; then
            echo "Verifier accepted a modified $1" >&2
            exit 1
        fi
        grep -Fq "$2" rejected.log || { cat rejected.log >&2; exit 1; }
    }
    for archive in dist/local/*.zip dist/local/*.dmg; do
        printf 'corruption\n' >> "$archive"
        reject "$archive" "Checksum mismatch for $(basename "$archive")"
        cp "$PAYLOAD/$archive" "$archive"
    done
    python3 -I - <<'PY'
import json
from pathlib import Path
path = Path("dist/local/build-metadata.json")
data = json.loads(path.read_text())
data["publishable"] = True
path.write_text(json.dumps(data))
PY
    reject "metadata claim" "Package metadata disagrees"
    echo "PASS $MODULE rejected corrupted ZIP, DMG and publishability claim."
fi
