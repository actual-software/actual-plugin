#!/usr/bin/env bash
# report-use-allow.sh - PreToolUse hook on Bash: lets the agent answer the Stop
# hook's ADR question without a permission prompt.
#
# After a turn that changed files, impl-gate.sh asks the agent which of the
# session's ADRs it used, and the agent answers by running
# `actual rules report-use ...`. In Claude Code's default mode that Bash call
# would ask the user's permission every turn. This hook allows exactly that
# command and nothing else: the words `actual rules report-use`, then only the
# flags report-use takes, each value made of letters, digits and `._/:=@+,-`.
# The CLI quotes a path outside that set, so --repo and --rules-dir may also
# take `'<path>'`: one pair of single quotes around a path with no `'` in it,
# then a space or the end. A command holding anything else outside such a
# path -- a pipe, `;`, `&&`, `$(...)`, a redirect, any other quote, a glob, a
# newline, an env assignment, another flag -- gets no decision from this hook,
# so Claude Code's normal permission flow applies.
#
# The grant is also scoped to the question it answers: --repo must be this
# session's repository root, --rules-dir (when given) must sit inside it, both
# must be absolute with no `..` component (the CLI never writes one),
# --claude-session must be this session's id, and the repository must have
# committed rules, since a repository without them is never asked. Anything
# else gets no decision.
#
# It answers only when the user turned it on, with ACTUAL_REPORT_USE_ALLOW=on
# or the `reportUseAllow` row under /plugin (see report_use_allow_on). Off, the
# command goes through Claude Code's or Codex's permission flow like any other,
# so in a default-mode session the user approves it, or adds it to their own
# allow list.
#
# It runs on every Bash call, so a payload that cannot hold the command, or one
# too large for it, is turned away before any per-character work.
#
# Codex (ACTUAL_HOOK_HOST=codex) registers it on PermissionRequest for Bash
# instead, which Codex raises only when it is about to ask the user. It raises it
# for a shell escalation, whose tool_input.description is the agent's
# justification, and for a managed-network approval, which arrives as tool_name
# "Bash" with tool_input.description "network-access <target>". Only the
# escalation is answered, for the exact report-use command. A network approval's
# command is the call Codex attributed the request to: when a request carries no
# execution id, Codex picks the single active call, so the request may come from
# another process and go to any host. It gets no decision, so the user sees it,
# and so does an envelope with more than one description key. The checks are
# otherwise the same; only the envelope's event and the reply differ.
# Codex's PreToolUse documents no plain allow, and its PermissionRequest
# reply is {"hookSpecificOutput":{"hookEventName":"PermissionRequest",
# "decision":{"behavior":"allow"}}}, with no key Codex does not know (its parser
# fails a hook run on one). Any other event under Codex gets no decision.
#
# The payload is scanned, never parsed (dependency-free, like every hook here),
# so the same guards render_stop_verdict relies on come first: no \uXXXX escape
# anywhere, exactly one "command" key, and no backslash in its value. A JSON
# escape in the command means it holds a character this hook never allows.

set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

payload=$(cat)

if hooks_off; then
  exit 0
fi

# The CLI's ADR refresh runs first, on a tool call's time box, as in every hook
# but session-end.sh (lib/bootstrap.sh). Its news waits for the next prompt.
adr_refresh_first tool

# Larger than any answer the CLI asks for, and small enough that the scan
# below stays well inside the hook's timeout.
REPORT_USE_MAX_PAYLOAD=8192

# True when $1 names the key $2 exactly once.
has_one_key() {
  local key="\"$2\"" rest
  rest="${1#*"$key"}"
  [ "$rest" != "$1" ] && [ "${rest#*"$key"}" = "$rest" ]
}

# True when $1 is an absolute path with no `..` component.
plain_absolute_path() {
  case "$1" in /*) ;; *) return 1 ;; esac
  case "$1" in */..|*/../*) return 1 ;; esac
}

# Splits $1, the words after `actual rules report-use `, into the caller's
# array `words`, left to right. A word is plain, or a `'<path>'` right after
# --repo or --rules-dir. Returns 1 for anything else.
split_words() {
  local rest="$1" prev="" word plain='^[A-Za-z0-9._/:=@+,-]+' q="'"
  words=()
  while [ -n "$rest" ]; do
    if [ "${rest:0:1}" = "$q" ]; then
      case "$prev" in --repo|--rules-dir) ;; *) return 1 ;; esac
      rest="${rest:1}"
      word="${rest%%"$q"*}"
      [ "$word" != "$rest" ] || return 1
      rest="${rest:${#word}+1}"
    elif [[ "$rest" =~ $plain ]]; then
      word="${BASH_REMATCH[0]}"
      rest="${rest:${#word}}"
    else
      return 1
    fi
    words+=("$word")
    prev="$word"
    [ -z "$rest" ] && return 0
    [ "${rest:0:1}" = " " ] && [ -n "${rest:1}" ] || return 1
    rest="${rest:1}"
  done
}

# Prints the allow decision when $1, the raw payload, is a Bash call of exactly
# the report-use form. Returns 1, printing nothing, otherwise.
allow_report_use() {
  local LC_ALL=C
  local payload="$1" tool command word flag i
  local -a words
  case "$payload" in
    *'"command":"actual rules report-use '*|*'"command": "actual rules report-use '*) ;;
    *) return 1 ;;
  esac
  [ "${#payload}" -le "$REPORT_USE_MAX_PAYLOAD" ] || return 1
  has_unicode_escape "$payload" && return 1
  tool=$(extract_json_string_field "$payload" "tool_name") || return 1
  [ "$tool" = "Bash" ] || return 1
  if is_codex_host; then
    has_one_key "$payload" "hook_event_name" || return 1
    [ "$(extract_json_string_field "$payload" "hook_event_name")" = "PermissionRequest" ] || return 1
    # A managed-network approval names the call Codex attributed the request
    # to, which need not be the one that made it, so it stays with the user.
    case "$payload" in
      *'"description"'*)
        has_one_key "$payload" "description" || return 1
        case "$(extract_json_string_field "$payload" "description")" in
          'network-access '*) return 1 ;;
        esac
        ;;
    esac
  fi
  has_one_key "$payload" "command" || return 1
  has_one_key "$payload" "session_id" || return 1
  command=$(extract_json_string_field "$payload" "command") || return 1
  case "$command" in *\\*) return 1 ;; esac

  case "$command" in 'actual rules report-use '*) ;; *) return 1 ;; esac
  split_words "${command#actual rules report-use }" || return 1

  local session="" turn="" repo="" rules=""
  i=0
  while [ "$i" -lt "${#words[@]}" ]; do
    flag="${words[$i]}"
    case "$flag" in
      --none)
        i=$((i + 1))
        continue
        ;;
      --claude-session|--turn|--repo|--rules-dir|--claim|--plan-claim) ;;
      *) return 1 ;;
    esac
    word="${words[$((i + 1))]:-}"
    case "$word" in ''|-*) return 1 ;; esac
    case "$flag" in
      --claude-session) [ -z "$session" ] || return 1; session="$word" ;;
      --turn) [ -z "$turn" ] || return 1; turn="$word" ;;
      --repo) [ -z "$repo" ] || return 1; repo="$word" ;;
      --rules-dir) [ -z "$rules" ] || return 1; rules="$word" ;;
    esac
    i=$((i + 2))
  done
  [ -n "$session" ] && [ -n "$turn" ] && [ -n "$repo" ] || return 1

  local session_id root canon
  session_id=$(extract_json_string_field "$payload" "session_id") || return 1
  [ "$session" = "$session_id" ] || return 1

  plain_absolute_path "$repo" || return 1
  root=$(canonical_dir "$(resolve_repo_root)") || return 1
  canon=$(canonical_dir "$repo") || return 1
  [ "$canon" = "$root" ] || return 1
  if [ -n "$rules" ]; then
    plain_absolute_path "$rules" || return 1
    canon=$(canonical_dir "$rules") || return 1
    is_within "$root" "$canon" || return 1
  fi
  rules_present "$(rules_dir "$root")" || return 1

  if is_codex_host; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    return 0
  fi
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"Actual: the agent is recording which ADRs shaped this turn (actual rules report-use)."}}'
}

# Answering a permission check for the user goes past what they chose in their
# own permission settings, so it waits for them to turn it on. The refresh
# above runs either way, as it does on every tool call.
if ! report_use_allow_on; then
  exit 0
fi

allow_report_use "$payload"
exit 0
