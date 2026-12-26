#!/usr/bin/env bash
# Kept for Codex threads still running a release whose hooks named this script:
# they call it through codex-plugin/current after an update (CONTRIBUTING.md).
exec "$(dirname -- "${BASH_SOURCE[0]}")"/actual-hook.sh permission_request "${ACTUAL_HOOK_HOST:-claude-code}"
