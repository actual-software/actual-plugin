#!/usr/bin/env bash
# preflight.sh [host] - SessionStart: the session-start kind of actual-hook.sh,
# which brings the CLI and this plugin up to date and tells the agent whether
# governance is on. [host] is claude-code (the default) or codex.
exec "$(dirname -- "${BASH_SOURCE[0]}")/actual-hook.sh" session_start "$@"
