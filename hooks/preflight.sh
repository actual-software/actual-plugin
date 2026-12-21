#!/usr/bin/env bash
# preflight.sh [host] - SessionStart: the session-start kind of actual-hook.sh,
# which brings the CLI and this plugin up to date and tells the agent whether
# governance is on. [host] is claude-code (the default) or codex.
# A Codex thread started before plugin 4.0.0 calls this with no argument and
# ACTUAL_HOOK_HOST=codex, as the other older hook scripts are called.
exec "$(dirname -- "${BASH_SOURCE[0]}")/actual-hook.sh" session_start "${1:-${ACTUAL_HOOK_HOST:-claude-code}}"
