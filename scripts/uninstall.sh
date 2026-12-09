#!/bin/bash
set -euo pipefail
PURGE=false
case "${1:-}" in
    '') [[ $# -eq 0 ]] || exit 2 ;;
    --purge) [[ $# -eq 1 ]] || exit 2; PURGE=true ;;
    *) printf '%s\n' 'Usage: scripts/uninstall.sh [--purge]' >&2; exit 2 ;;
esac

printf '%s\n' 'The following will be deleted:' \
    '/Applications/Everything.app' \
    "$HOME/Library/Application Support/Everything" \
    'Settings: com.mali.maceverything' \
    'Legacy authorization item: com.mali.maceverything.trial'
if [[ "$PURGE" == true ]]; then
    printf '%s\n' 'Pro trial anchors will also be deleted.'
else
    printf '%s\n' 'Pro trial anchors will be kept.'
fi
read -r -p 'Continue? [y/N] ' confirmation
[[ "$confirmation" == y ]] || exit 0

if pgrep -x MacEverything >/dev/null; then
    osascript -e 'quit app id "com.mali.maceverything"' &
    QUIT_REQUEST_PID=$!
    for ((attempt = 0; attempt < 50; attempt++)); do
        if ! pgrep -x MacEverything >/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$QUIT_REQUEST_PID" 2>/dev/null; then kill "$QUIT_REQUEST_PID" 2>/dev/null || true; fi
    wait "$QUIT_REQUEST_PID" 2>/dev/null || true
    if pgrep -x MacEverything >/dev/null; then
        printf '%s\n' 'Everything did not quit within 5 seconds.' >&2
        exit 1
    fi
fi

rm -rf "/Applications/Everything.app" "$HOME/Library/Application Support/Everything" "$HOME/Library/LaunchAgents/com.mali.maceverything.plist"
# Retain both opt-in evaluation anchors across a normal reinstall.
PRO_EVALUATION_START="$(defaults read com.mali.maceverything proEvaluationStartedAt 2>/dev/null || true)"
PRO_EVALUATION_SEEN="$(defaults read com.mali.maceverything proEvaluationLastSeenAt 2>/dev/null || true)"
PRO_EVALUATION_ENDED="$(defaults read com.mali.maceverything proEvaluationEndedAt 2>/dev/null || true)"
defaults delete com.mali.maceverything >/dev/null 2>&1 || true
if [[ "$PURGE" == false ]]; then
    if [[ -n "$PRO_EVALUATION_START" && -n "$PRO_EVALUATION_SEEN" ]]; then
        defaults write com.mali.maceverything proEvaluationStartedAt -float "$PRO_EVALUATION_START"
        defaults write com.mali.maceverything proEvaluationLastSeenAt -float "$PRO_EVALUATION_SEEN"
        if [[ -n "$PRO_EVALUATION_ENDED" ]]; then
            defaults write com.mali.maceverything proEvaluationEndedAt -float "$PRO_EVALUATION_ENDED"
        fi
    fi
else
    security delete-generic-password -s com.mali.maceverything.pro.evaluation >/dev/null 2>&1 || true
fi
security delete-generic-password -s com.mali.maceverything.trial >/dev/null 2>&1 || true
