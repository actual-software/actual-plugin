#!/usr/bin/env bash
# Kept for Codex threads still running a release whose hooks named this script:
# they call it through codex-plugin/current after an update (CONTRIBUTING.md).
# Codex's one Stop kind now runs the plan check too, and the summary line.
exec "$(dirname -- "${BASH_SOURCE[0]}")"/actual-hook.sh turn_end "${ACTUAL_HOOK_HOST:-claude-code}"
