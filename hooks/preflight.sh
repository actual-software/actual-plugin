#!/usr/bin/env bash
# preflight.sh - SessionStart hook: CLI bootstrap preflight.
#
# When a session starts, in any repository, the CLI first brings itself and
# this plugin up to date (`actual update --auto --agent <host> --budget 20`),
# so the session runs on the latest of both. The CLI does nothing when it is
# current, offline, under CI, root, or inside one of its own subprocesses, and
# returns within its budget either way; the watchdog below stops one that
# does not (UPDATE_CALL_TIMEOUT), inside the hook's 30-second timeout. A CLI without the subcommand
# exits at once. Under Codex the plugin's hooks are user-level entries the CLI
# writes from hooks/codex-user-hooks.json, pointed at its own copy of the
# plugin, so an update never asks the user to trust them again.
#
# A session that starts with no CLI then installs it (install-cli.sh) and
# tells the user what happened; see below.
#
# The CLI's ADR refresh runs next, as in every hook but session-end.sh
# (lib/bootstrap.sh, adr_refresh_step), and this hook hands the agent its news,
# any news the other hooks kept, and the problems a person can act on. On
# startup and resume it also hands over what the CLI found when it last checked
# a plugin update against the release Actual signed (plugin_update_notice). Past
# that it is silent in a repository without rules, apart from one offer at a
# pause where docs/adr/ holds decisions that no rule file carries yet
# (docs_adr_without_rules_notice).
#
# With rules, two things, neither of which waits on the network:
#   - A CLI that is missing, cannot run, or is older than this plugin needs
#     (cli_block_message) is shown to the user, with the news that they can
#     ask the agent to fix it (ASK_AGENT_ADVICE): turn-start.sh lets each
#     prompt through with the same message for the agent, and the gates
#     refuse edits, plans and the end of each turn until it is fixed.
#   - Otherwise, the agent is told governance is active.
#
# Registered for startup, resume, clear, compact, and fork so the message is
# restored after compaction. Each one re-reads the installed version (refresh),
# so an upgrade is seen at the next session event.
#
# After a compact or clear, in either host, it also resets the CLI's record of
# what this session was briefed and its brief budget (`rules brief
# --claude-session-start` or `--codex-session-start`): the model has lost that
# text, so the next read should brief again.

set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# Read the envelope before any early exit, so the caller never sees SIGPIPE.
envelope=$(cat)

# A subprocess actual-cli spawned is not a session to brief (see
# inside_actual_subprocess).
if hooks_off; then
  exit 0
fi

host=claude
is_codex_host && host=codex

# Before the refresh and the version check below, so both see the updated CLI.
if have_actual && is_session_startup "$envelope"; then
  # A CLI too old for this plugin upgrades now rather than when its day-old
  # registry answer runs out; the version is read again below.
  forget_update_check_if_too_old
  run_actual_within "$UPDATE_CALL_TIMEOUT" /dev/null update --auto --agent "$host" --budget 20 >/dev/null
fi

# A session that starts with no CLI installs it (install-cli.sh, at most one
# try a day), and the user reads what happened: where it went, or why it
# couldn't and how to install it by hand. Status 2 is silence.
install_note=""
install_status=2
if ! have_actual && is_session_startup "$envelope"; then
  install_note=$(bash "${SCRIPT_DIR}/install-cli.sh")
  install_status=$?
  use_actual_off_path
fi
# A CLI the hooks find only off PATH (use_actual_off_path) goes on the
# PATH of the session's own commands too, through Claude Code's
# CLAUDE_ENV_FILE, so the agent's `actual` answers and the skills don't
# install a second copy.
if [ -n "$CLI_DIR_ADDED" ] && [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  # shellcheck disable=SC2016 # $PATH is expanded by the session's shell
  printf 'export PATH="$PATH":%q\n' "$CLI_DIR_ADDED" >>"$CLAUDE_ENV_FILE" 2>/dev/null
fi

# The refresh runs before the count, so the count below takes in any rule file it just
# wrote. `recheck` asks a CLI again that the cache says has no refresh, once a
# session, as the version is read afresh below.
adr_refresh_step turn recheck

# Only where the hook goes on to hand the agent its context: the CLI records
# a note as told once it prints it.
plugin_notice=""
notice_due() {
  session_source_is "$envelope" startup || session_source_is "$envelope" resume
}

dir=$(rules_dir)
count=$(rules_count "$dir")
shown=""

if [ "$count" -eq 0 ]; then
  notice_due && plugin_notice=$(plugin_update_notice "$host")
  news=$(join_escaped "$(adr_refresh_news problems)" "$plugin_notice")
  notice=""
  if [ -n "$ADR_REFRESH_ROOT" ]; then
    files=$(docs_adr_decision_files "$ADR_REFRESH_ROOT")
    if [ "$files" -gt 0 ]; then
      installed=""
      [ "$ADR_REFRESH_STATE" = unsupported ] && installed=$(cli_version)
      notice=$(docs_adr_without_rules_notice "$files" "$ADR_REFRESH_STATE" "$installed")
    fi
  fi
  if [ -n "$notice" ] || [ -n "$news" ]; then
    [ "$install_status" -eq 3 ] && install_note=""
    emit_sessionstart_context "$notice" "$news" "$install_note"
  elif [ -n "$install_note" ] && [ "$install_status" -ne 3 ]; then
    # A system with no build (status 3) hears it only where rules need the
    # CLI: elsewhere nothing would change, every day.
    emit_stop_notice "$install_note"
  fi
  exit 0
fi

# The block is shown to the user, and the refresh's news waits on disk for the
# next hook that can hand it to the agent. An install that just failed says
# why in place of the generic missing-CLI text; on a system with no build
# (status 3) the agent can't fix it either, so that advice is left out.
if block=$(cli_block_message "$dir" refresh); then
  adr_refresh_keep_news
  if ! have_actual && [ "$install_status" -eq 1 ]; then
    block="${install_note} ${OFF_SWITCH_ADVICE} ${ASK_AGENT_ADVICE}"
  elif ! have_actual && [ "$install_status" -eq 3 ]; then
    block="${install_note} ${OFF_SWITCH_ADVICE}"
  else
    [ "$install_status" -eq 0 ] && block="${install_note} ${block}"
    block="${block} ${ASK_AGENT_ADVICE}"
  fi
  emit_version_block SessionStart "$block"
  exit 0
fi
notice_due && plugin_notice=$(plugin_update_notice "$host")

# A compact or clear empties the context the briefs lived in, so the CLI forgets
# what it briefed this session and starts the session's budget over; the mod
# resets its own budget on the same sources. The CLI ignores every other
# source, so no other one spawns it, and a CLI without the flag fails here
# unseen. Silent, and bounded by this hook's own timeout like every call above.
if session_source_is "$envelope" compact || session_source_is "$envelope" clear; then
  session_start_flag=--claude-session-start
  is_codex_host && session_start_flag=--codex-session-start
  repo_root=$(resolve_repo_root)
  printf '%s' "$envelope" 2>/dev/null \
    | actual rules brief "$session_start_flag" --repo "$repo_root" --rules-dir "$dir" >/dev/null 2>&1
fi

if is_codex_host; then
  plan_clause="the plan a Plan-mode turn proposes, when that turn ends"
  # Codex shows nothing else that says the checks are on, so the user is told
  # once as a session starts or resumes, not after every compact or clear, and
  # not when both checks are switched off.
  if { session_source_is "$envelope" startup || session_source_is "$envelope" resume; } \
    && ! { plan_check_off && impl_check_off; }; then
    adrs="ADRs"
    [ "$count" -eq 1 ] && adrs="ADR"
    shown="Actual AI checks this repository's changes against its ${count} ${adrs}."
  fi
else
  plan_clause="your implementation plan when you exit plan mode"
fi
# Only the checks that are switched on. With both off, say so: the rules still
# govern the files this session reads and writes, through briefing.
diff_clause="your accumulated diff at the end of each turn"
if plan_check_off && impl_check_off; then
  msg="Actual governance is configured for this repository (${count} rule file(s) in ${dir}), but its plan and implementation checks are switched off. Set ACTUAL_HOOKS=off to disable every Actual hook."
else
  lead="Actual governance is active"
  if plan_check_off; then
    checked="$diff_clause"
  elif impl_check_off; then
    checked="$plan_clause"
  else
    lead="Actual plan- and implementation-stage governance is active"
    checked="${plan_clause}, and against ${diff_clause}"
  fi
  msg="${lead}: ${count} rule file(s) in ${dir} will be checked against ${checked}. Set ACTUAL_HOOKS=off to disable."
fi
shown="${install_note}${install_note:+${shown:+ }}${shown}"
emit_sessionstart_context "$msg" "$(join_escaped "$(adr_refresh_news problems)" "$plugin_notice")" "${shown:-}"
