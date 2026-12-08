#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"
CONFIGURATION=release
APP_PATH="$PROJECT_DIR/build/Everything.app"
case "${1:-}" in
    '') [[ $# -eq 0 ]] || exit 2 ;;
    --debug) [[ $# -eq 1 ]] || exit 2; CONFIGURATION=debug; APP_PATH="$PROJECT_DIR/build/debug/Everything.app" ;;
    *) printf '%s\n' 'Usage: scripts/build-app.sh [--debug]' >&2; exit 2 ;;
esac
swift build -c "$CONFIGURATION"
BINARY_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BINARY_DIR/MacEverything" "$APP_PATH/Contents/MacOS/MacEverything"
if [[ -f "$BINARY_DIR/maceverything-mcp" ]]; then
    cp "$BINARY_DIR/maceverything-mcp" "$APP_PATH/Contents/MacOS/maceverything-mcp"
fi
if [[ "$CONFIGURATION" == release ]]; then
    # Release bundles omit debug symbols containing local source paths.
    strip -S "$APP_PATH/Contents/MacOS/MacEverything"
    if [[ -f "$APP_PATH/Contents/MacOS/maceverything-mcp" ]]; then
        strip -S "$APP_PATH/Contents/MacOS/maceverything-mcp"
    fi
fi
cp "Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
if [[ "$CONFIGURATION" == debug ]]; then
    python3 - "$APP_PATH/Contents/Info.plist" <<'PY'
import plistlib, sys
path = sys.argv[1]
with open(path, 'rb') as source:
    info = plistlib.load(source)
info['CFBundleIdentifier'] += '.debug'
info['CFBundleName'] = 'Everything Debug'
info['CFBundleDisplayName'] = 'Everything Debug'
info.pop('CFBundleURLTypes', None)
with open(path, 'wb') as target:
    plistlib.dump(info, target)
PY
fi
if [[ -f "Resources/AppIcon.icns" ]]; then
    cp "Resources/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"
fi
# Copy only resource bundles declared by the active package, including optional targets.
swift package describe --type json | python3 -c '
import json, pathlib, shutil, sys
package = json.load(sys.stdin)
binary, resources = map(pathlib.Path, sys.argv[1:])
for old in resources.glob(package["name"] + "_*.bundle"):
    shutil.rmtree(old)
for target in package["targets"]:
    if target.get("resources"):
        name = package["name"] + "_" + target["c99name"] + ".bundle"
        shutil.copytree(binary / name, resources / name)
' "$BINARY_DIR" "$APP_PATH/Contents/Resources"
SELF_SIGNED="Mac Everything Self-Signed"
if [[ "$CONFIGURATION" == debug ]]; then
    [[ -f "$APP_PATH/Contents/MacOS/maceverything-mcp" ]] && codesign --force --sign - "$APP_PATH/Contents/MacOS/maceverything-mcp"
    codesign --force --sign - --identifier com.mali.maceverything.debug "$APP_PATH"
elif [[ -n "${MACEVERYTHING_SIGN_IDENTITY:-}" ]]; then
    [[ -f "$APP_PATH/Contents/MacOS/maceverything-mcp" ]] && codesign --force --sign "$MACEVERYTHING_SIGN_IDENTITY" --options runtime --timestamp "$APP_PATH/Contents/MacOS/maceverything-mcp"
    codesign --force --sign "$MACEVERYTHING_SIGN_IDENTITY" --identifier com.mali.maceverything --options runtime --timestamp "$APP_PATH"
elif security find-identity -v -p codesigning | grep -q "\"$SELF_SIGNED\""; then
    # Stable identity: macOS keeps Full Disk Access across updates. See scripts/create-signing-cert.sh.
    [[ -f "$APP_PATH/Contents/MacOS/maceverything-mcp" ]] && codesign --force --sign "$SELF_SIGNED" "$APP_PATH/Contents/MacOS/maceverything-mcp"
    codesign --force --sign "$SELF_SIGNED" --identifier com.mali.maceverything "$APP_PATH"
else
    [[ -f "$APP_PATH/Contents/MacOS/maceverything-mcp" ]] && codesign --force --sign - "$APP_PATH/Contents/MacOS/maceverything-mcp"
    codesign --force --sign - --identifier com.mali.maceverything "$APP_PATH"
fi
if [[ "$CONFIGURATION" == debug ]]; then
    python3 Tests/Scripts/test_debug_launch.py "$APP_PATH"
fi
printf '%s\n' "$APP_PATH"
