#!/usr/bin/env bash
# actual-hook.sh <kind> [host] - the plugin's adapter onto `actual hook <kind>`.
#
# <kind> is one of session_start, turn_start, before_tool, after_tool,
# turn_end, permission_request and session_end; [host] is claude-code (the
# default) or codex. Everything about a hook kind is the CLI's: reading the
# host's envelope, the plugin's switches, the ADR refresh, the gates, the
# brief, standing down for the mod (hooks/register.js) and the reply format.
# This script only finds the CLI and says so when it can't run, which nothing
# behind the CLI can do.
#
# A CLI that answers is forwarded as it is. One that is missing, can't run
# this kind, or refuses this plugin (exit 78, with its reason on stderr) is
# never taken as a pass in a repository with rules: edits and plans are
# denied, the end of each turn is held once so the agent tells the user, the
# prompt goes through with what to fix (so the user can ask the agent to fix
# it), and the session opens with a notice. Every other kind stays silent.
#
# A session that starts with no CLI first installs it (install-cli.sh, at most
# one try a day), and the user hears what happened: where it went, or why it
# couldn't and how to install it by hand.

set -uo pipefail
kind=${1:-}
host=${2:-claude-code}

# Drain stdin first, so the host never sees a closed pipe.
payload=$(cat)

# The CLI refuses a plugin older than it supports, and one that names no
# version runs unrefused, so every call carries the host's manifest version.
manifest="$(dirname -- "${BASH_SOURCE[0]}")/../.claude-plugin/plugin.json"
[ "$host" = codex ] && manifest="$(dirname -- "${BASH_SOURCE[0]}")/../.codex-plugin/plugin.json"
{ manifest=$(<"$manifest"); } 2>/dev/null || manifest=""
# The first "version" key is the top-level one in both manifests; keep it so.
[[ $manifest =~ \"version\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && export ACTUAL_PLUGIN_VERSION="${BASH_REMATCH[1]}"

# A switch: its ACTUAL_* variable wins either way, else only a /plugin row
# saved as false turns it off. $1 is the variable's value, $2 the row's.
off() {
  case "$1" in on) return 1 ;; off) return 0 ;; esac
  [ "${2:-}" = false ]
}
hooks_off() {
  [ "${ACTUAL_PLAN_GATE:-on}" = off ] || [ "${ACTUAL_CLI_SUBPROCESS:-}" = 1 ] \
    || off "${ACTUAL_HOOKS:-}" "${CLAUDE_PLUGIN_OPTION_ALLHOOKS:-}"
}

# PATH first, then where installers put actual when it isn't on PATH.
# install-cli.sh keeps its own copy of these folders, which the tests compare.
find_cli() {
  cli=$(command -v actual 2>/dev/null)
  off_path=""
  [ -n "$cli" ] && return
  for dir in "${HOME:-}/.local/bin" /opt/homebrew/bin /usr/local/bin; do
    [ -x "$dir/actual" ] && { cli="$dir/actual"; off_path=$dir; return; }
  done
}
# The CLI's config folder, as actual-cli's config::paths::config_dir finds it.
config_dir=${ACTUAL_CONFIG_DIR:-${HOME:-}/.actualai/actual}
[ -n "${ACTUAL_CONFIG:-}" ] && config_dir=${ACTUAL_CONFIG%/*}
# True while actual upgrades itself: it holds an flock on self-update.lock
# while npm or Homebrew runs, which may remove the binary for a moment. Needs
# perl, which macOS and Linux ship; without it this is false.
updating() {
  [ -f "$config_dir/self-update.lock" ] && command -v perl >/dev/null 2>&1 || return 1
  perl -MFcntl=:flock -e 'open(my $f, "+<", $ARGV[0]) or exit 1; exit(flock($f, LOCK_EX | LOCK_NB) ? 1 : ($!{EWOULDBLOCK} ? 0 : 1))' "$config_dir/self-update.lock" 2>/dev/null
}
find_cli
if [ -z "$cli" ] && updating; then
  sleep 1
  find_cli
fi

# Status 2 is silence; see install-cli.sh for the others.
install_note=""
install_status=2
if [ "$kind" = session_start ] && [ -z "$cli" ] && ! hooks_off && ! updating \
  && [[ $payload =~ \"source\"[[:space:]]*:[[:space:]]*\"startup\" ]]; then
  install_note=$(bash "$(dirname -- "${BASH_SOURCE[0]}")/install-cli.sh" 2>/dev/null)
  install_status=$?
  find_cli
fi
# A CLI found only off PATH goes on the PATH of Claude Code's own commands
# too, so the agent's `actual` answers and the skills don't install a second.
if [ "$kind" = session_start ] && [ -n "$off_path" ] && [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  # shellcheck disable=SC2016 # $PATH is expanded by the session's shell
  printf 'export PATH="$PATH":%q\n' "$off_path" >>"$CLAUDE_ENV_FILE" 2>/dev/null
fi

refused=""
if [ -n "$cli" ]; then
  # Without a scratch file the CLI's stderr is dropped, never its answer.
  err=$(mktemp "${TMPDIR:-/tmp}/actual-hook.XXXXXX") || err=/dev/null
  trap '[ "$err" = /dev/null ] || rm -f "$err"' EXIT
  flags=(--host "$host")
  [ "$host" = claude-code ] && flags+=(--override-command /actual:override)
  ask() {
    reply=$(printf '%s' "$payload" 2>/dev/null | "$cli" hook "$kind" "${flags[@]}" 2>"$err")
    status=$?
  }
  old_cli() { [ "$status" -eq 2 ] && grep -qE "^error: (unrecognized subcommand|invalid value|unexpected argument)" "$err"; }
  ask
  # A CLI too old for this plugin upgrades itself as a session starts, as the
  # plugin before 4.0.0 had it do: forget its day-old registry answer so it
  # asks now, then ask the upgraded CLI again.
  if old_cli && [ "$kind" = session_start ] \
    && [[ $payload =~ \"source\"[[:space:]]*:[[:space:]]*\"startup\" ]]; then
    rm -f "$config_dir/update-check.yaml" "$config_dir"/cli-*.stamp 2>/dev/null
    for_agent=claude
    [ "$host" = codex ] && for_agent=codex
    "$cli" update --auto --agent "$for_agent" --budget 20 </dev/null >/dev/null 2>&1
    find_cli
    ask
  fi
  if [ "$status" -eq 0 ]; then
    if [ "$install_status" -eq 0 ]; then
      # The user hears about the install ahead of whatever the CLI tells them.
      # The CLI's JSON is compact, so this key can only be its own.
      esc=${install_note//\\/\\\\}; esc=${esc//\"/\\\"}; esc=${esc//$'\n'/ }
      if [ -z "$reply" ]; then
        reply="{\"systemMessage\":\"${esc}\"}"
      elif [[ $reply == *'"systemMessage":"'* ]]; then
        reply=${reply/\"systemMessage\":\"/\"systemMessage\":\"${esc} }
      else
        reply="{\"systemMessage\":\"${esc}\",${reply#\{}"
      fi
    fi
    [ -n "$reply" ] && printf '%s\n' "$reply"
    exit 0
  fi
  said=$(grep -v '^[[:space:]]*$' "$err" | grep -v '^[[:space:]]*\(tip:\|Usage:\|For more information\)' | tail -n 1 | tr -d '[:cntrl:]' | cut -c1-300)
  if [ "$status" -eq 78 ]; then
    # actual refused this plugin's version, or itself, and says why.
    refused=1
    problem=${said:-'The actual CLI refused to run with this Actual plugin. Run "actual self-update" and "actual plugin update", then start a new session.'}
  elif old_cli; then
    # The CLI's parser doesn't know the kind or a flag this plugin passes.
    problem='This Actual plugin needs actual CLI 0.26.0 or later. Upgrade it the way you installed it, with "actual self-update", "brew update && brew upgrade actual-software/actual/actual" or "npm install -g @actualai/actual@latest", then try again.'
  elif ! "$cli" --version </dev/null >/dev/null 2>&1; then
    # Installed but broken, such as npm's launcher without its platform package.
    if updating; then
      problem='The actual CLI is updating right now. Try again in a minute.'
    else
      problem='The actual CLI is installed but does not run. Reinstall it the way you installed it, with "brew reinstall actual-software/actual/actual" or "npm install -g @actualai/actual", then try again.'
    fi
  else
    # Anything else is a failure, not an old CLI: say so, and how to report it.
    problem="The actual CLI failed while running this hook (exit ${status}${said:+: ${said}}). To tell Actual, run actual report-bug --summary \"actual hook ${kind} failed\" --command \"hook ${kind}\" --exit-code ${status}, which shows the report and sends it only with --send."
  fi
elif [ "$install_status" -eq 1 ] || [ "$install_status" -eq 3 ]; then
  # An install that just failed says why, and how to install it by hand.
  problem=$install_note
elif updating; then
  problem='The actual CLI is updating right now. Try again in a minute.'
else
  problem='Actual can'"'"'t find the actual CLI. Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual".'
fi
problem="${problem} To work here without Actual for now, start your agent with ACTUAL_HOOKS=off."

hooks_off && exit 0

json() {
  local s=$1
  s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\t'/\\t}; s=${s//$'\r'/}; s=${s//$'\n'/\\n}
  printf '"%s"' "$s"
}

rules=${ACTUAL_RULES_DIR:-}
if [ -z "$rules" ]; then
  root=$(git rev-parse --show-toplevel 2>/dev/null) || root=""
  # Claude Code: the deeper of its project folder and the git root, as the CLI picks.
  if [ "$host" = claude-code ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ] \
    && { [ -z "$root" ] || [ "${CLAUDE_PROJECT_DIR#"$root"/}" != "$CLAUDE_PROJECT_DIR" ]; }; then
    root=$CLAUDE_PROJECT_DIR
  fi
  rules=${root:-$PWD}/.actual/rules
fi
# Keep this fallback aligned with the CLI's rule_files: regular Markdown
# files (including hidden files), but no symlinks or bare .md filename.
# set +f: an inherited noglob (SHELLOPTS) would hide every rule file.
has_rule_files() (
  set +f
  shopt -s nullglob dotglob
  for file in "$rules"/*.[mM][dD]; do
    case "${file##*/}" in .[mM][dD]) continue ;; esac
    [ -f "$file" ] && [ ! -L "$file" ] && return 0
  done
  return 1
)
if ! has_rule_files; then
  # A failed install is said here too; a system with no build (status 3) hears
  # it only where rules need the CLI, or it would hear it every day for nothing.
  if [ "$install_status" -eq 1 ]; then
    printf '{"systemMessage":%s}\n' "$(json "$install_note")"
    exit 0
  fi
  # Nothing blocks here, so a missing CLI would go unnoticed: Claude Code's
  # first prompt of each session says so, once.
  [ "$kind" = turn_start ] && [ -z "$cli" ] && [ "$host" = claude-code ] || exit 0
  [[ $payload =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] || exit 0
  marker="${TMPDIR:-/tmp}/actual-no-cli-${BASH_REMATCH[1]//\//_}"
  [ -e "$marker" ] && exit 0
  : >"$marker" 2>/dev/null
  notice='The Actual.AI Plugin is installed, but the actual CLI it runs is not on the PATH its hooks see, so the plugin checks nothing and briefs no rules. Run actual --version in your shell first: if it answers, the CLI is installed, so say nothing about this. If it does not, and the user asked you to install or set up Actual or this plugin, the CLI is part of that install, so install it now: npm install -g @actualai/actual, or brew install actual-software/actual/actual where they use Homebrew. It is a tool for the machine, not a dependency of this repository. Then check it with actual --version, and name /actual:adr-bootstrap as the next step for this repository without describing it. Every plugin option works unset, so the user needs to configure nothing. Otherwise, mention once, at the end of your next reply, that the CLI is missing and offer to install it.'
  printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":%s}}\n' "$(json "$notice")"
  exit 0
fi

agent="Actual governance is not running in this repository. Tell the user: ${problem} Do not run an install or upgrade command unless the user asks you to."
tool=""
[[ $payload =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && tool=${BASH_REMATCH[1]}
case "$kind" in
  before_tool)
    case "$tool" in
      Edit|Write|apply_patch) ;;
      ExitPlanMode) off "${ACTUAL_PLAN_CHECK:-}" "${CLAUDE_PLUGIN_OPTION_PLANCHECK:-}" && exit 0 ;;
      *) exit 0 ;;
    esac
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$(json "$agent")"
    ;;
  turn_end)
    off "${ACTUAL_IMPL_CHECK:-}" "${CLAUDE_PLUGIN_OPTION_IMPLCHECK:-}" && exit 0
    # A Stop that already follows a forced one only tells the user, so it can't loop.
    if [[ $payload =~ \"stop_hook_active\"[[:space:]]*:[[:space:]]*true ]]; then
      printf '{"systemMessage":%s}\n' "$(json "$problem")"
    else
      printf '{"decision":"block","reason":%s,"systemMessage":%s}\n' "$(json "$agent")" "$(json "$problem")"
    fi
    ;;
  turn_start)
    if [ -n "$refused" ]; then
      printf '{"decision":"block","reason":%s}\n' "$(json "$problem")"
    else
      prompt="Actual governance is not running in this repository: until the actual CLI works again, edits and plans are refused and nothing is checked against the rules. Do not work around the refusals, such as by changing files with shell commands. Tell the user in your reply: ${problem} Do not run an install or upgrade command unless the user asks you to. If they ask, run it, then check with actual --version: once that answers, their next prompt is checked as usual, with no restart."
      printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":%s}}\n' "$(json "$prompt")"
    fi
    ;;
  session_start)
    # On a system with no build, the agent can't fix it either. A CLI just
    # installed but refused still says where it went.
    # A CLI that refuses this plugin blocks prompts too.
    [ "$install_status" -ne 3 ] && [ -z "$refused" ] && problem="${problem} Your prompts still reach the agent, so you can also ask it to fix this for you."
    [ "$install_status" -eq 0 ] && problem="${install_note} ${problem}"
    printf '{"systemMessage":%s}\n' "$(json "$problem")"
    ;;
esac
exit 0
