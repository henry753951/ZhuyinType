#!/bin/bash
# Only for clients that already have a complete offline resource kit. Keep an emergency
# lexicon and reading channel so a damaged or removed kit never disables basic typing.
set -euo pipefail
cd "$(dirname "$0")/../../.."
source_app=dist/ZhuyinType.app
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_app/Contents/Info.plist")
out=${1:-dist/core-update}
mkdir -p "$out"
stage=$(mktemp -d "$out/.stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/ZhuyinType.app"
mkdir -p "$app/Contents/Resources"
for item in "$source_app/Contents/"*; do
    case ${item##*/} in Resources|_CodeSignature) continue ;; esac
    ditto --norsrc "$item" "$app/Contents/${item##*/}"
done
for item in "$source_app/Contents/Resources/"*; do
    case ${item##*/} in lm|lm_chat|reranker|v3|manifest.json) continue ;; esac
    ditto --norsrc "$item" "$app/Contents/Resources/${item##*/}"
done
uv run --locked --project ml python - "$source_app" "$app" <<'PY'
import json
import sys
from pathlib import Path

source, dest = [Path(p) / "Contents/Resources" for p in sys.argv[1:]]
manifest = json.loads((source / "manifest.json").read_text())
manifest["files"] = {name: digest for name, digest in manifest["files"].items() if (dest / name).is_file()}
manifest["assets"] = {"lexicon": manifest["assets"]["lexicon"]}
assert (dest / "lexicon.bin").stat().st_size > 0 and (dest / "channel.bin").stat().st_size > 0
(dest / "manifest.json").write_text(json.dumps(manifest, indent=1))
PY
codesign --force --deep --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/ZhuyinType-Core-$version.zip"
