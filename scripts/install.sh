#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$PROJECT_DIR/scripts/build-app.sh"

for application in 'Sift:com.oiloil.sift' 'OilFind:com.oiloil.find' 'MacEverything:com.mali.maceverything'; do
    process_name="${application%%:*}"
    bundle_id="${application#*:}"
    if pgrep -x "$process_name" >/dev/null; then
        osascript -e "quit app id \"$bundle_id\"" &
        QUIT_REQUEST_PID=$!
        for ((attempt = 0; attempt < 50; attempt++)); do
            if ! pgrep -x "$process_name" >/dev/null; then break; fi
            sleep 0.1
        done
        if kill -0 "$QUIT_REQUEST_PID" 2>/dev/null; then kill "$QUIT_REQUEST_PID" 2>/dev/null || true; fi
        wait "$QUIT_REQUEST_PID" 2>/dev/null || true
        if pgrep -x "$process_name" >/dev/null; then
            printf '%s did not quit within 5 seconds.\n' "$process_name" >&2
            exit 1
        fi
    fi
done

# Migrate existing local index and settings smoothly when upgrading from older bundle names.
NEW_SUPPORT="$HOME/Library/Application Support/Everything"
PREV_SUPPORT="$HOME/Library/Application Support/Mac Everything"
OLD_SUPPORT="$HOME/Library/Application Support/Oil Find"
if [[ -d "$PREV_SUPPORT" && ! -d "$NEW_SUPPORT" ]]; then
    mv "$PREV_SUPPORT" "$NEW_SUPPORT"
elif [[ -d "$OLD_SUPPORT" && ! -f "$NEW_SUPPORT/index.maceverything" ]]; then
    mkdir -p "$NEW_SUPPORT"
    [[ -f "$OLD_SUPPORT/index.oilfind" ]] && cp "$OLD_SUPPORT/index.oilfind" "$NEW_SUPPORT/index.maceverything"
    [[ -f "$OLD_SUPPORT/frecency.json" ]] && cp "$OLD_SUPPORT/frecency.json" "$NEW_SUPPORT/frecency.json"
    [[ -f "$OLD_SUPPORT/topics.sqlite" ]] && cp "$OLD_SUPPORT/topics.sqlite" "$NEW_SUPPORT/topics.sqlite"
fi

LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
for legacy_app in "/Applications/Oil Find.app" "/Applications/Mac Everything.app"; do
    if [[ -d "$legacy_app" ]]; then
        [[ -x "$LSREG" ]] && "$LSREG" -u "$legacy_app" 2>/dev/null || true
        rm -rf "$legacy_app"
    fi
done
rm -rf "/Applications/Sift.app" "$HOME/Library/Application Support/Sift" "$HOME/Library/Caches/Sift"
if defaults read com.oiloil.sift >/dev/null 2>&1; then
    defaults delete com.oiloil.sift
fi
rm -rf "/Applications/Everything.app"
ditto "$PROJECT_DIR/build/Everything.app" "/Applications/Everything.app"
if [[ -x "$LSREG" ]]; then
    "$LSREG" -u "$PROJECT_DIR/build/Everything.app" 2>/dev/null || true
    "$LSREG" -u "$PROJECT_DIR/build/debug/Everything.app" 2>/dev/null || true
    "$LSREG" -f "/Applications/Everything.app" 2>/dev/null || true
fi
rm -rf "$PROJECT_DIR/build"
for ((attempt = 1; attempt <= 5; attempt++)); do
    if open "/Applications/Everything.app"; then exit 0; fi
    if ((attempt < 5)); then sleep 1; fi
done
printf '%s\n' 'Everything could not be opened after 5 attempts.' >&2
exit 1
