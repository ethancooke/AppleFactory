#!/usr/bin/env bash
#
# Reusable macOS .app bundle assembly, runtime resource verification, signing, and post-sign
# validation helpers. Designed to be sourced by Scripts/release.sh and Scripts/dev-app.sh.
#
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    echo "ERROR: Scripts/lib/assemble-bundle.sh is a library; source it from a caller script." >&2
    exit 64
fi

AB_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ab_log() {
    printf '\033[1;34m==>\033[0m %s\n' "$*"
}

# Preflight before compiling, then recheck the same policy with the verified stage at publish time.
# The receipt authorizes only the exact product's fixed artifact set, never arbitrary stored paths.
ab_output() {
    python3 -I - "$@" <<'PY'
import ctypes, hashlib, json, os, re, signal, subprocess, sys, tempfile
from pathlib import Path

mode, directory, product, bundle, version, build, scratch, *stage = sys.argv[1:]
receipt = ".applefactory-artifacts.json"
owner = [mode, product, bundle]

def require(ok, message):
    if not ok:
        sys.exit("ERROR: " + message)

def safe_dir(raw):
    path = Path(raw).absolute()
    require(raw and not raw.startswith("-") and ".." not in path.parts and raw.isprintable(),
            f"Unsafe directory: {raw!r}")
    for part in [*reversed(path.parents), path]:
        # macOS exposes temporary directories through these two system links.
        if str(part) in ("/var", "/tmp") and part.resolve() == Path("/private" + str(part)):
            continue
        require(not part.is_symlink() and (not part.exists() or part.is_dir()),
                f"Expected a directory without symbolic links: {part}")
        require(part.suffix.lower() != ".app", f"Cannot build inside an app: {part}")
    return path.resolve()

def artifacts(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9][A-Za-z0-9._+-]*", value), "Invalid version")
    if mode == "unsigned":
        return {product + "-unsigned.zip"}
    names = {product + ".app"}
    if mode != "dev":
        names.add("build-metadata.json")
        for ext in (".dmg", ".zip", ".dmg.sha256", ".zip.sha256"):
            names.add(f"{product}-{value}{ext}")
    return names

def fingerprint(root, names):
    digest = hashlib.sha256()
    def visit(path):
        require(not path.is_symlink(), f"Symbolic link in output: {path}")
        digest.update(os.fsencode(path.relative_to(root)) + b"\0")
        if path.is_dir():
            digest.update(b"D")
            for child in sorted(path.iterdir()):
                visit(child)
        else:
            require(path.is_file(), f"Missing or special output file: {path}")
            digest.update(f"F{path.stat().st_size}:".encode())
            with path.open("rb") as source:
                for block in iter(lambda: source.read(1024 * 1024), b""):
                    digest.update(block)
    for name in sorted(names):
        visit(root / name)
    return digest.hexdigest()

require(re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", product), "Invalid executable name")
require(re.fullmatch(r"[0-9][A-Za-z0-9._+-]*", build), "Invalid build")
names = artifacts(version)
out = safe_dir(directory)
temp = safe_dir(os.environ.get("TMPDIR") or "/tmp")
require(temp.is_dir() and temp != Path("/"), "Invalid temporary directory")
root = Path.cwd()
reserved = {root, *root.parents, Path.home().resolve(), temp, *temp.parents, Path("/private/tmp")}
require(out not in reserved, f"Unsafe output directory: {out}")
if scratch:
    work = safe_dir(scratch)
    require(work not in reserved and work != out and out not in work.parents,
            f"Unsafe scratch directory: {work}")
    if work.exists() and any(work.iterdir()):
        require((work / "workspace-state.json").is_file() or (work / "build.db").is_file(),
                f"Use an empty directory or SwiftPM scratch directory: {work}")

def previous():
    record = out / receipt
    old = set()
    if os.path.lexists(record):
        require(not record.is_symlink() and record.is_file(), f"Invalid receipt: {record}")
        data = json.loads(record.read_bytes())
        require(data.get("owner") == owner, f"Output belongs to a different build: {out}")
        old = artifacts(data["version"])
        require(fingerprint(out, old) == data["sha256"],
                f"Previous artifacts have changed. Use a fresh output directory: {out}")
        old.add(receipt)
    for name in names - old:
        require(not os.path.lexists(out / name), f"Refusing to replace an unowned artifact: {out / name}")
    return old

# Darwin RENAME_EXCL prevents a late collision from being overwritten, including during rollback.
rename = ctypes.CDLL(None, use_errno=True).renamex_np
def move(src, dst):
    if rename(os.fsencode(src), os.fsencode(dst), 0x4):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err), str(dst))

def publish():
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".stage-", dir=out) as tmp:
        new = Path(tmp)
        for name in names:
            subprocess.run(["/bin/cp", "-a", Path(stage[0]) / name, new], check=True)
        data = dict(owner=owner, version=version, sha256=fingerprint(new, names))
        (new / receipt).write_text(json.dumps(data) + "\n")
        old = previous()
        backup = Path(tempfile.mkdtemp(prefix=".backup-", dir=out))
        moved = []
        # Defer termination through the short rename transaction. On rollback failure the
        # separate backup survives cleanup, and no externally supplied path is deleted.
        signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGHUP, signal.SIGINT, signal.SIGTERM])
        try:
            for name in sorted(old):
                move(out / name, backup / name)
                moved.append((backup / name, out / name))
            for name in [*sorted(names), receipt]:
                move(new / name, out / name)
                moved.append((out / name, new / name))
        except BaseException:
            for src, dst in reversed(moved):
                move(src, dst)
            backup.rmdir()
            raise
        backup.rename(new / "previous")

try:
    if stage:
        publish()
    else:
        previous()
except (OSError, ValueError, KeyError, AttributeError, subprocess.CalledProcessError) as exc:
    sys.exit(f"ERROR: Cannot safely publish to {out}: {exc}")
PY
}

ab_resolve_profile() {
    python3 -I - "$1" "$2" "${3:-}" <<'PY'
import plistlib, sys
from pathlib import Path

info_path, ent_path, requested = sys.argv[1:]
try:
    info, ent = [plistlib.loads(Path(path).read_bytes()) for path in (info_path, ent_path)]
except (OSError, ValueError, plistlib.InvalidFileException) as error:
    sys.exit(f"ERROR: Cannot read profile inputs: {error}")
if not isinstance(info, dict) or not isinstance(ent, dict):
    sys.exit("ERROR: Expected Info.plist and Entitlements.plist dictionaries.")
sandbox = ent.get("com.apple.security.app-sandbox", False)
if type(sandbox) is not bool:
    sys.exit("ERROR: App Sandbox entitlement must be a boolean.")
if "AppleFactoryDistribution" in info or "AppleFactorySandbox" in info:
    profile = info.get("AppleFactoryDistribution")
    if profile not in ("direct", "appstore") or type(info.get("AppleFactorySandbox")) is not bool:
        sys.exit("ERROR: Missing or invalid AppleFactoryDistribution / AppleFactorySandbox pair.")
    if requested and requested != profile:
        sys.exit(f"ERROR: Requested profile '{requested}' conflicts with configured profile '{profile}'.")
    if info["AppleFactorySandbox"] != sandbox:
        sys.exit("ERROR: Sandbox entitlement differs from AppleFactorySandbox in Info.plist.")
else:
    profile = requested or "direct"
if profile not in ("direct", "appstore"):
    sys.exit(f"ERROR: Unsupported profile '{profile}'.")
if profile == "appstore" and not sandbox:
    sys.exit("ERROR: App Store profile requires com.apple.security.app-sandbox=true.")
print(profile)
PY
}

ab_audit_privacy() {
    # Audit output can include private usage descriptions. Surface diagnostic codes only.
    python3 -I - "$AB_LIB_DIR/privacy_tool.swift" "$1" "$2" <<'PY'
import json, re, subprocess, sys

tool, root, manifest = sys.argv[1:]
args = ["swift", tool, "audit", "--root", root, "--format", "json"]
if manifest:
    args.extend(["--privacy-manifest", manifest])
result = subprocess.run(args, capture_output=True)
try:
    report = json.loads(result.stdout)
    diagnostics = report["diagnostics"]
    privacy = report["privacyManifest"]
    if not isinstance(diagnostics, list) or not isinstance(privacy, dict):
        raise ValueError()
    errors = [d["code"] for d in diagnostics if d["severity"] == "error"]
    if (result.returncode != 0 or report["command"] != "audit-privacy"
            or report["schemaVersion"] != 1 or report["exitCode"] != 0
            or report["status"] not in ("ok", "warn") or errors
            or privacy["present"] is not bool(manifest)
            or (manifest and privacy.get("valid") is not True)):
        codes = sorted({code for code in errors if re.fullmatch(r"[a-z][a-z0-9-]{0,79}", code)})
        sys.exit("ERROR: Privacy audit failed before signing. " + ", ".join(codes))
except (TypeError, KeyError, ValueError):
    sys.exit("ERROR: Invalid privacy audit response. Run the privacy audit locally for details.")
PY
}

ab_run_codesign() {
    local bin="${CODESIGN_BIN:-codesign}"
    "$bin" "$@"
}

ab_run_notarytool() {
    local bin="${NOTARYTOOL_BIN:-xcrun}"
    local base
    base="$(basename "$bin")"
    if [[ "$base" == "xcrun" || "$base" == *xcrun* ]]; then
        "$bin" notarytool "$@"
    else
        "$bin" "$@"
    fi
}

ab_run_stapler() {
    local bin="${STAPLER_BIN:-xcrun}"
    local base
    base="$(basename "$bin")"
    if [[ "$base" == "xcrun" || "$base" == *xcrun* ]]; then
        "$bin" stapler "$@"
    else
        "$bin" "$@"
    fi
}

ab_run_spctl() {
    local bin="${SPCTL_BIN:-spctl}"
    "$bin" "$@"
}

ab_verify_arm64_binary() {
    local binary="$1"
    if [[ ! -f "$binary" || ! -x "$binary" ]]; then
        echo "ERROR: Expected executable binary not found: $binary" >&2
        return 1
    fi

    local archs
    archs="$(lipo -archs "$binary")"
    if [[ "$archs" != "arm64" ]]; then
        echo "ERROR: Expected exact arm64 binary at $binary, got: '$archs'" >&2
        return 1
    fi
}

ab_validate_privacy_manifest() {
    local manifest="$1"
    if [[ ! -f "$manifest" ]]; then
        echo "ERROR: Privacy manifest not found: $manifest" >&2
        return 1
    fi

    plutil -lint "$manifest" >/dev/null
    python3 - "$manifest" <<'PY'
import plistlib, sys

path = sys.argv[1]
with open(path, "rb") as fh:
    data = plistlib.load(fh)
if not isinstance(data, dict):
    sys.stderr.write(f"ERROR: Privacy manifest root must be a plist dictionary: {path}\n")
    sys.exit(1)
PY
}

# Check the exact staged executable, including after transferring an unsigned CI archive.
ab_app_intents() {
    local phase="$1" app="$2" helper="$AB_LIB_DIR/verify-appintents-metadata.sh"
    local info="$app/Contents/Info.plist" metadata="$app/Contents/Resources/Metadata.appintents"
    local enabled
    enabled="$(python3 -I - "$info" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    flag = plistlib.load(f).get("AppleFactoryAppIntents", False)
if type(flag) is not bool:
    sys.exit("ERROR: AppleFactoryAppIntents must be a boolean.")
print(int(flag))
PY
)" || return 1
    if [[ "$enabled" != 1 ]]; then
        if [[ -e "$metadata" || -L "$metadata" ]]; then
            echo "ERROR: Unexpected App Intents metadata in an app without the integration." >&2
            return 1
        fi
        return 0
    fi
    if [[ ! -f "$helper" || -L "$helper" ]]; then
        echo "ERROR: App Intents requires Scripts/lib/verify-appintents-metadata.sh." >&2
        return 1
    fi
    if [[ "$phase" == extract ]]; then
        local target
        target="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$info")"
        bash "$helper" extract --package-path "$3" --scratch-path "$4" --configuration "$5" \
            --output-dir "$app/Contents/Resources" --deployment-target "$target" || return 1
        phase=verify-staged
    fi
    bash "$helper" "$phase" --app "$app"
}

ab_assemble_app_bundle() {
    local root=""
    local app_name=""
    local executable=""
    local binary=""
    local bin_dir=""
    local scratch_path=""
    local output_app=""
    local info_plist=""
    local version=""
    local build=""
    local entitlements=""
    local icon=""
    local privacy_manifest=""
    local privacy_manifest_explicit="0"
    local allow_dep_bundles="0"
    local strict_bin_dir="1"
    local configuration="release"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --root) root="$2"; shift 2 ;;
            --app-name) app_name="$2"; shift 2 ;;
            --executable) executable="$2"; shift 2 ;;
            --binary) binary="$2"; shift 2 ;;
            --bin-dir) bin_dir="$2"; shift 2 ;;
            --scratch-path) scratch_path="$2"; shift 2 ;;
            --output-app) output_app="$2"; shift 2 ;;
            --info-plist) info_plist="$2"; shift 2 ;;
            --version) version="$2"; shift 2 ;;
            --build) build="$2"; shift 2 ;;
            --entitlements) entitlements="$2"; shift 2 ;;
            --icon) icon="$2"; shift 2 ;;
            --privacy-manifest)
                privacy_manifest="$2"
                if [[ -n "$privacy_manifest" ]]; then
                    privacy_manifest_explicit="1"
                fi
                shift 2
                ;;
            --allow-dependency-bundles) allow_dep_bundles="$2"; shift 2 ;;
            --configuration) configuration="$2"; shift 2 ;;
            --strict-bin-dir) strict_bin_dir="$2"; shift 2 ;;
            *)
                echo "ERROR: Unknown argument to ab_assemble_app_bundle: $1" >&2
                return 64
                ;;
        esac
    done

    local required_var
    for required_var in root app_name executable binary bin_dir scratch_path output_app info_plist version build entitlements; do
        if [[ -z "${!required_var}" ]]; then
            echo "ERROR: Missing required option --${required_var//_/-} for ab_assemble_app_bundle" >&2
            return 64
        fi
    done

    if [[ ! -f "$info_plist" ]]; then
        echo "ERROR: Info.plist not found: $info_plist" >&2
        return 1
    fi
    if [[ ! -f "$entitlements" ]]; then
        echo "ERROR: Entitlements.plist not found: $entitlements" >&2
        return 1
    fi

    plutil -lint "$info_plist" >/dev/null
    plutil -lint "$entitlements" >/dev/null

    if [[ "$privacy_manifest_explicit" == "1" ]]; then
        ab_validate_privacy_manifest "$privacy_manifest"
    elif [[ -f "$root/Resources/PrivacyInfo.xcprivacy" ]]; then
        privacy_manifest="$root/Resources/PrivacyInfo.xcprivacy"
        ab_validate_privacy_manifest "$privacy_manifest"
    fi

    ab_log "Verifying $executable is arm64-only"
    ab_verify_arm64_binary "$binary"

    ab_log "Resolving runtime resource bundles for product $executable"
    local -a resolver_args=(
        "$AB_LIB_DIR/resolve_runtime_bundles.swift"
        --package-path "$root"
        --product "$executable"
        --scratch-path "$scratch_path"
        --bin-dir "$bin_dir"
        --format assembly-list
    )
    if [[ "$allow_dep_bundles" == "1" ]]; then
        resolver_args+=(--allow-dependency-bundles)
    fi
    if [[ "$strict_bin_dir" == "1" ]]; then
        resolver_args+=(--strict-bin-dir)
    fi

    local bundle_list_output
    bundle_list_output="$(swift "${resolver_args[@]}")"

    ab_log "Assembling $app_name.app"
    mkdir "$output_app" || return 1
    mkdir -p "$output_app/Contents/MacOS" "$output_app/Contents/Resources"

    cp "$binary" "$output_app/Contents/MacOS/$executable"
    chmod 755 "$output_app/Contents/MacOS/$executable"

    cp "$info_plist" "$output_app/Contents/Info.plist"
    plutil -replace CFBundleShortVersionString -string "$version" "$output_app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$build" "$output_app/Contents/Info.plist"
    plutil -lint "$output_app/Contents/Info.plist" >/dev/null

    if [[ -n "$icon" && -f "$icon" ]]; then
        cp "$icon" "$output_app/Contents/Resources/AppIcon.icns"
    else
        echo "NOTE: ${icon:-AppIcon.icns} not found — the bundle will have no app icon."
    fi

    if [[ -n "$privacy_manifest" ]]; then
        ab_log "Copying validated PrivacyInfo.xcprivacy into $app_name.app"
        cp "$privacy_manifest" "$output_app/Contents/Resources/PrivacyInfo.xcprivacy"
    fi

    local -a runtime_bundles=()
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && runtime_bundles+=("$line")
    done <<< "$bundle_list_output"

    if (( ${#runtime_bundles[@]} > 0 )); then
        ab_log "Copying ${#runtime_bundles[@]} verified runtime resource bundle(s) into $app_name.app"
        local bundle_name
        for bundle_name in "${runtime_bundles[@]}"; do
            local src_bundle="$bin_dir/$bundle_name"
            if [[ ! -d "$src_bundle" ]]; then
                echo "ERROR: Verified runtime resource bundle missing at $src_bundle" >&2
                return 1
            fi
            cp -R "$src_bundle" "$output_app/Contents/Resources/"
        done
    fi

    ab_app_intents extract "$output_app" "$root" "$scratch_path" "$configuration"
    xattr -cr "$output_app"
    if [[ -n "$privacy_manifest" ]]; then
        privacy_manifest="$output_app/Contents/Resources/PrivacyInfo.xcprivacy"
    fi
    ab_audit_privacy "$root" "$privacy_manifest"
}

ab_sign_app_bundle() {
    local output_app="$1" entitlements="$2" sign_identity="$3"
    local -a codesign_args=(
        --force
        --options runtime
        --entitlements "$entitlements"
        --sign "$sign_identity"
    )
    if [[ "$sign_identity" != "-" ]]; then
        codesign_args+=(--timestamp)
    fi

    ab_log "Signing with identity: $sign_identity (hardened runtime)"
    ab_run_codesign "${codesign_args[@]}" "$output_app"
    ab_run_codesign --verify --strict --verbose=2 "$output_app"
    ab_app_intents verify "$output_app"
}

ab_verify_signed_bundle() {
    local app_path=""
    local executable=""
    local source_info_plist=""
    local entitlements=""
    local expected_version=""
    local expected_build=""
    local expected_min_os=""
    local profile="direct"
    local privacy_manifest=""
    local privacy_manifest_explicit="0"
    local expected_sandbox=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --app) app_path="$2"; shift 2 ;;
            --executable) executable="$2"; shift 2 ;;
            --source-info-plist) source_info_plist="$2"; shift 2 ;;
            --entitlements) entitlements="$2"; shift 2 ;;
            --version) expected_version="$2"; shift 2 ;;
            --build) expected_build="$2"; shift 2 ;;
            --min-os) expected_min_os="$2"; shift 2 ;;
            --profile) profile="$2"; shift 2 ;;
            --privacy-manifest)
                privacy_manifest="$2"
                if [[ -n "$privacy_manifest" ]]; then
                    privacy_manifest_explicit="1"
                fi
                shift 2
                ;;
            --expected-sandbox) expected_sandbox="$2"; shift 2 ;;
            *)
                echo "ERROR: Unknown argument to ab_verify_signed_bundle: $1" >&2
                return 64
                ;;
        esac
    done

    local required_var
    for required_var in app_path executable source_info_plist entitlements expected_version expected_build; do
        if [[ -z "${!required_var}" ]]; then
            echo "ERROR: Missing required option --${required_var//_/-} for ab_verify_signed_bundle" >&2
            return 64
        fi
    done

    if [[ "$profile" != "direct" && "$profile" != "appstore" ]]; then
        echo "ERROR: Unsupported profile '$profile' (expected direct or appstore)." >&2
        return 64
    fi
    if [[ -n "$expected_sandbox" && "$expected_sandbox" != "true" && "$expected_sandbox" != "false" ]]; then
        echo "ERROR: Unsupported --expected-sandbox value '$expected_sandbox' (expected true or false)." >&2
        return 64
    fi

    if [[ ! -d "$app_path" ]]; then
        echo "ERROR: App bundle not found: $app_path" >&2
        return 1
    fi
    if [[ ! -f "$source_info_plist" ]]; then
        echo "ERROR: Source Info.plist not found: $source_info_plist" >&2
        return 1
    fi
    if [[ ! -f "$entitlements" ]]; then
        echo "ERROR: Expected Entitlements.plist not found: $entitlements" >&2
        return 1
    fi

    local bundled_info="$app_path/Contents/Info.plist"
    if [[ ! -f "$bundled_info" ]]; then
        echo "ERROR: Bundled Info.plist missing: $bundled_info" >&2
        return 1
    fi

    ab_log "Verifying signed bundle metadata, architecture, and entitlements for $(basename "$app_path")"
    ab_run_codesign --verify --strict --verbose=2 "$app_path"
    ab_verify_arm64_binary "$app_path/Contents/MacOS/$executable"

    plutil -lint "$bundled_info" >/dev/null
    plutil -lint "$source_info_plist" >/dev/null
    plutil -lint "$entitlements" >/dev/null

    local leaked_tests
    leaked_tests="$(find "$app_path/Contents/Resources" -name '*Tests.bundle' 2>/dev/null || true)"
    if [[ -n "$leaked_tests" ]]; then
        echo "ERROR: Test bundle(s) leaked into packaged app: $leaked_tests" >&2
        return 1
    fi

    local signed_entitlements_xml
    signed_entitlements_xml="$(ab_run_codesign -d --entitlements - --xml "$app_path" 2>/dev/null)"

    if [[ "$privacy_manifest_explicit" == "0" ]]; then
        local default_manifest
        default_manifest="$(dirname "$source_info_plist")/PrivacyInfo.xcprivacy"
        if [[ -f "$default_manifest" ]]; then
            privacy_manifest="$default_manifest"
        fi
    fi

    local bundled_manifest="$app_path/Contents/Resources/PrivacyInfo.xcprivacy"
    if [[ -n "$privacy_manifest" ]]; then
        ab_validate_privacy_manifest "$privacy_manifest"
        if [[ ! -f "$bundled_manifest" ]]; then
            echo "ERROR: Expected PrivacyInfo.xcprivacy missing from bundle: $bundled_manifest" >&2
            return 1
        fi
        ab_validate_privacy_manifest "$bundled_manifest"
    fi

    AB_SIGNED_ENTITLEMENTS_XML="$signed_entitlements_xml" python3 - \
        "$bundled_info" \
        "$source_info_plist" \
        "$entitlements" \
        "$executable" \
        "$expected_version" \
        "$expected_build" \
        "$expected_min_os" \
        "$profile" \
        "$expected_sandbox" \
        "$privacy_manifest" \
        "$bundled_manifest" <<'PY'
import os, plistlib, sys

(
    bundled_info_path,
    source_info_path,
    expected_ent_path,
    expected_executable,
    expected_version,
    expected_build,
    expected_min_os,
    profile,
    expected_sandbox,
    source_manifest_path,
    bundled_manifest_path,
) = sys.argv[1:12]

signed_ent_raw = os.environ.get("AB_SIGNED_ENTITLEMENTS_XML", "").encode("utf-8")

with open(bundled_info_path, "rb") as fh:
    bundled_info = plistlib.load(fh)
with open(source_info_path, "rb") as fh:
    source_info = plistlib.load(fh)
with open(expected_ent_path, "rb") as fh:
    expected_ent = plistlib.load(fh)

if not isinstance(bundled_info, dict) or not isinstance(source_info, dict) or not isinstance(expected_ent, dict):
    sys.stderr.write("ERROR: Expected dictionary plists for Info.plist and Entitlements.plist.\n")
    sys.exit(1)

if signed_ent_raw.strip():
    signed_ent = plistlib.loads(signed_ent_raw)
    if not isinstance(signed_ent, dict):
        sys.stderr.write("ERROR: Extracted signed entitlements did not parse as a dictionary.\n")
        sys.exit(1)
else:
    signed_ent = {}

errors = []

expected_bundle_id = source_info.get("CFBundleIdentifier")
if bundled_info.get("CFBundleIdentifier") != expected_bundle_id:
    errors.append(
        f"CFBundleIdentifier mismatch: bundled={bundled_info.get('CFBundleIdentifier')!r}, expected={expected_bundle_id!r}"
    )

if bundled_info.get("CFBundleExecutable") != expected_executable:
    errors.append(
        f"CFBundleExecutable mismatch: bundled={bundled_info.get('CFBundleExecutable')!r}, expected={expected_executable!r}"
    )

if bundled_info.get("CFBundleShortVersionString") != expected_version:
    errors.append(
        f"CFBundleShortVersionString mismatch: bundled={bundled_info.get('CFBundleShortVersionString')!r}, expected={expected_version!r}"
    )

if bundled_info.get("CFBundleVersion") != expected_build:
    errors.append(
        f"CFBundleVersion mismatch: bundled={bundled_info.get('CFBundleVersion')!r}, expected={expected_build!r}"
    )

min_os = expected_min_os or source_info.get("LSMinimumSystemVersion")
if bundled_info.get("LSMinimumSystemVersion") != min_os:
    errors.append(
        f"LSMinimumSystemVersion mismatch: bundled={bundled_info.get('LSMinimumSystemVersion')!r}, expected={min_os!r}"
    )

if signed_ent != expected_ent:
    missing = sorted(set(expected_ent.keys()) - set(signed_ent.keys()))
    extra = sorted(set(signed_ent.keys()) - set(expected_ent.keys()))
    differing = sorted(
        k for k in (set(expected_ent.keys()) & set(signed_ent.keys()))
        if expected_ent[k] != signed_ent[k]
    )
    errors.append(
        f"Signed entitlements do not match {expected_ent_path} "
        f"(missing={missing}, extra={extra}, differing={differing})"
    )

signed_sandbox = bool(signed_ent.get("com.apple.security.app-sandbox") is True)
if expected_sandbox == "true" and not signed_sandbox:
    errors.append("Expected signed com.apple.security.app-sandbox=true, but sandbox is not enabled.")
elif expected_sandbox == "false" and signed_sandbox:
    errors.append("Expected signed com.apple.security.app-sandbox=false, but sandbox is enabled.")

if profile == "appstore" and not signed_sandbox:
    errors.append("App Store profile requires signed com.apple.security.app-sandbox=true.")

if source_manifest_path:
    with open(source_manifest_path, "rb") as fh:
        src_manifest = plistlib.load(fh)
    with open(bundled_manifest_path, "rb") as fh:
        bnd_manifest = plistlib.load(fh)
    if src_manifest != bnd_manifest:
        errors.append("Bundled PrivacyInfo.xcprivacy contents do not match source PrivacyInfo.xcprivacy.")

if errors:
    for err in errors:
        sys.stderr.write(f"ERROR: {err}\n")
    sys.exit(1)
PY
}

ab_verify_release_artifacts() {
    local app_path="$1"
    local executable="$2"
    local dmg_path="$3"
    local zip_path="$4"

    ab_log "Verifying staged bundle, disk image, and checksums"
    ab_verify_arm64_binary "$app_path/Contents/MacOS/$executable"
    ab_run_codesign --verify --strict --verbose=2 "$app_path"
    hdiutil verify "$dmg_path" >/dev/null

    local stage_dir
    stage_dir="$(dirname "$dmg_path")"
    (
        cd "$stage_dir"
        shasum -a 256 -c "$(basename "$dmg_path").sha256"
        shasum -a 256 -c "$(basename "$zip_path").sha256"
    )
}
