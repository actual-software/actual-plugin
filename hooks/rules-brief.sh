#!/usr/bin/env bash
# Kept for Codex threads still running a release whose hooks named this script:
# they call it through codex-plugin/current after an update (CONTRIBUTING.md).
payload=$(cat)
kind=after_tool
[[ $payload =~ \"hook_event_name\"[[:space:]]*:[[:space:]]*\"PreToolUse\" ]] && kind=before_tool
printf '%s' "$payload" | "$(dirname -- "${BASH_SOURCE[0]}")"/actual-hook.sh "$kind" "${ACTUAL_HOOK_HOST:-claude-code}"
