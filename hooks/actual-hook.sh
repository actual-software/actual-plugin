#!/usr/bin/env bash
# actual-hook.sh <kind> - Claude Code's adapter onto `actual hook <kind>`.
#
# Everything about a hook kind is the CLI's: reading Claude Code's envelope,
# the rule brief, the plugin's switches, standing down for the mod
# (hooks/register.js) and the reply format. This script only finds the CLI and
# says so when it can't run, which nothing behind the CLI can do.
#
# Advisory, like the brief it carries: an answer is forwarded as it is, and
# any failure is silence, except before an edit in a repository with rules,
# where a CLI that is missing or can't answer denies the edit with what to fix.
# The gates block in that case too, so a session never edits ungoverned
# without being told.

set -uo pipefail
kind=${1:-}

# Drain stdin first, so Claude Code never sees a closed pipe.
payload=$(cat)

# PATH first, then where installers put actual when it isn't on PATH.
cli=$(command -v actual 2>/dev/null)
if [ -z "$cli" ]; then
  for dir in "${HOME:-}/.local/bin" /opt/homebrew/bin /usr/local/bin; do
    [ -x "$dir/actual" ] && { cli="$dir/actual"; break; }
  done
fi

if [ -n "$cli" ]; then
  err=$(mktemp "${TMPDIR:-/tmp}/actual-hook.XXXXXX") || exit 0
  trap 'rm -f "$err"' EXIT
  reply=$(printf '%s' "$payload" | "$cli" hook "$kind" --host claude-code 2>"$err")
  status=$?
  if [ "$status" -eq 0 ]; then
    printf '%s\n' "$reply"
    exit 0
  fi
  case "$status" in
    # actual refused this plugin's version, and says why.
    78) problem=$(head -n 1 "$err") ;;
    *) problem='This Actual plugin needs a newer actual CLI. Run "actual self-update", then try again.' ;;
  esac
else
  problem='Actual can'"'"'t find the actual CLI. Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual".'
fi

# Only an edit is refused, only in a repository with rules, and only while
# the person hasn't switched Actual's hooks off.
[ "$kind" = before_tool ] || exit 0
[ "${ACTUAL_PLAN_GATE:-on}" = off ] || [ "${ACTUAL_CLI_SUBPROCESS:-}" = 1 ] && exit 0
case "${ACTUAL_HOOKS:-}:${CLAUDE_PLUGIN_OPTION_ALLHOOKS:-}" in
  off:*|:false) exit 0 ;;
esac
rules=${ACTUAL_RULES_DIR:-${CLAUDE_PROJECT_DIR:-$PWD}/.actual/rules}
compgen -G "$rules/*.[mM][dD]" >/dev/null || exit 0

reason="Actual governance is not running in this repository. Tell the user: ${problem} To work here without Actual for now, start your agent with ACTUAL_HOOKS=off. Do not run an install or upgrade command unless the user asks you to."
reason=${reason//\\/\\\\}
reason=${reason//\"/\\\"}
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$reason"
