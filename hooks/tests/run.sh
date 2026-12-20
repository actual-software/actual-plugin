#!/usr/bin/env bash
# run.sh - Test harness for the plugin's hooks.
#
# Every hook kind's behavior is the CLI's (`actual hook <kind>`, tested in
# actual-cli). What the plugin ships around it is tested here: the adapter
# that finds the CLI and fails closed when it can't run, the registrations in
# both hosts, the manifests, and what the mod may spawn. A stub stands in for
# the CLI, so nothing here needs the network or an installed Actual CLI.
#
# Unlike the shipped hooks, this harness may use jq -- it is a development tool.
# The hooks themselves must stay dependency-free; the dependency-hygiene check
# below enforces that.
#
# Usage: bash hooks/tests/run.sh

set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
  printf 'Error: jq is required to run the hook tests. Please install jq and try again.\n' >&2
  exit 1
fi

TESTS_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
HOOKS_DIR=$(cd -- "${TESTS_DIR}/.." && pwd)

# Start from none of the caller's switches: an agent shell's ACTUAL_HOOKS=off,
# or a saved plugin option, would otherwise reach every case.
for var in $(compgen -e); do
  case "$var" in ACTUAL_*|CLAUDE_PLUGIN_OPTION_*|CLAUDE_PROJECT_DIR) unset "$var" ;; esac
done

pass_count=0
fail_count=0

pass() { printf '  [PASS] %s\n' "$1"; pass_count=$((pass_count + 1)); }
fail() { printf '  [FAIL] %s\n' "$1"; printf '         %s\n' "${2:-}"; fail_count=$((fail_count + 1)); }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/actual-hook-tests.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
WORK=$(cd "$WORK" && pwd -P) || exit 1

WITH_RULES="${WORK}/with-rules"
NO_RULES="${WORK}/no-rules"
mkdir -p "${WITH_RULES}/.actual/rules" "${WITH_RULES}/sub" "$NO_RULES" "${WORK}/empty-bin" "${WORK}/tmp"
git -C "$WITH_RULES" init -q
git -C "$NO_RULES" init -q
printf '# Persistence\n\n**R-001** MUST: all persistence goes through the repository layer.\n' \
  > "${WITH_RULES}/.actual/rules/persistence.md"

echo
echo "=== actual-hook.sh: forwarding to actual hook <kind> ==="
AH="${HOOKS_DIR}/actual-hook.sh"
BIN="${WORK}/bin"
AH_HOME="${WORK}/home"
mkdir -p "$BIN" "${AH_HOME}/.local/bin"

# A stub CLI at $1 that records its argv and stdin, then runs $2.
stub() {
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > "%s/argv"; printf "%%s" "${ACTUAL_PLUGIN_VERSION-unset}" > "%s/version"; cat > "%s/stdin"\n%s\n' "$WORK" "$WORK" "$WORK" "$2" > "$1"
  chmod +x "$1"
}
envelope() {
  case "$1" in
    edit) printf '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":"a.ts"}}' ;;
    patch) printf '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{}}' ;;
    plan) printf '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"ExitPlanMode","tool_input":{"plan":"x"}}' ;;
    bash) printf '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}' ;;
    read) printf '{"session_id":"s1","hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"a.ts"}}' ;;
    prompt) printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","prompt":"hi"}' "${2:-s1}" ;;
    stop) printf '{"session_id":"s1","hook_event_name":"Stop","stop_hook_active":false}' ;;
    stop-again) printf '{"session_id":"s1","hook_event_name":"Stop","stop_hook_active": true}' ;;
    start) printf '{"session_id":"s1","hook_event_name":"SessionStart","source":"startup"}' ;;
    end) printf '{"session_id":"s1","hook_event_name":"SessionEnd","reason":"exit"}' ;;
    permission) printf '{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"ExitPlanMode"}' ;;
  esac
}
# ah <args> <envelope> <bin dir or ""> <cwd> [VAR=value...]: runs the adapter
# with the stub in <bin dir> on PATH (none when empty), from <cwd>.
ah() {
  local args="$1" env_name="$2" bin="$3" cwd="$4"
  shift 4
  rm -f "${WORK}/argv" "${WORK}/stdin"
  # shellcheck disable=SC2086 # $args is the adapter's words.
  ( cd "$cwd" && envelope $env_name | env PATH="${bin:+$bin:}${WORK}/empty-bin:/usr/bin:/bin" \
      HOME="${WORK}/no-home" TMPDIR="${WORK}/tmp" "$@" \
      bash "$AH" $args > "${WORK}/out" 2> "${WORK}/err" )
  printf '%s' "$?"
}
out() { jq -r "$1" "${WORK}/out" 2>/dev/null; }
silent() { [ "$1" = 0 ] && [ ! -s "${WORK}/out" ]; }

stub "${BIN}/actual" 'printf "%s\n" "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"additionalContext\":\"R-001\"}}"'
st=$(ah before_tool edit "$BIN" "$WITH_RULES")
if [ "$st" = 0 ] && [ "$(cat "${WORK}/argv")" = "hook before_tool --host claude-code --override-command /actual:override" ] \
   && [ "$(cat "${WORK}/stdin")" = "$(envelope edit)" ] && [ "$(out .hookSpecificOutput.additionalContext)" = R-001 ] \
   && [ "$(cat "${WORK}/version")" = "$(jq -r .version "${HOOKS_DIR}/../.claude-plugin/plugin.json")" ]; then
  pass "Claude Code: passes the envelope and the plugin's version to actual hook <kind>, and forwards its answer"
else
  fail "the adapter did not forward to the CLI" "status=$st argv=$(cat "${WORK}/argv" 2>/dev/null) out=$(cat "${WORK}/out")"
fi
st=$(ah "turn_end codex" stop "$BIN" "$WITH_RULES")
if [ "$st" = 0 ] && [ "$(cat "${WORK}/argv")" = "hook turn_end --host codex" ] \
   && [ "$(cat "${WORK}/version")" = "$(jq -r .version "${HOOKS_DIR}/../.codex-plugin/plugin.json")" ]; then
  pass "Codex: names the host, no override command, and Codex's plugin version"
else
  fail "Codex argv wrong" "argv=$(cat "${WORK}/argv" 2>/dev/null)"
fi
stub "${BIN}/actual" 'exit 0'
st=$(ah turn_end stop "$BIN" "$WITH_RULES")
if silent "$st"; then
  pass "a CLI that answers nothing leaves the hook silent, not an empty line"
else
  fail "silence was not forwarded as silence" "out=$(od -c "${WORK}/out" | head -2)"
fi
st=$(ah "session_start codex" start "$BIN" "$WITH_RULES")
[ "$(cat "${WORK}/argv")" = "hook session_start --host codex" ] && st2=0 || st2=1
( cd "$WITH_RULES" && envelope start | env PATH="${BIN}:/usr/bin:/bin" bash "${HOOKS_DIR}/preflight.sh" codex >/dev/null 2>&1 )
if [ "$st2" = 0 ] && [ "$(cat "${WORK}/argv")" = "hook session_start --host codex" ]; then
  pass "preflight.sh hands SessionStart to the adapter with its host"
else
  fail "preflight.sh did not hand over" "argv=$(cat "${WORK}/argv" 2>/dev/null)"
fi

# A Codex thread that started before an update keeps calling the scripts the
# released template named (CONTRIBUTING.md), so each one still answers.
legacy=""
for pair in "turn-start.sh|prompt|hook turn_start --host codex" "rules-brief.sh|patch|hook before_tool --host codex" \
            "rules-brief.sh|read|hook after_tool --host codex" "report-use-allow.sh|bash|hook permission_request --host codex" \
            "gate-answer.sh|read|hook after_tool --host codex" "impl-gate.sh|stop|hook turn_end --host codex" \
            "session-end.sh|end|hook session_end --host codex" "plan-gate.sh|stop|" "session-summary.sh|stop|"; do
  IFS='|' read -r script env_name want <<<"$pair"
  rm -f "${WORK}/argv"
  ( cd "$WITH_RULES" && envelope "$env_name" | env PATH="${BIN}:/usr/bin:/bin" ACTUAL_HOOK_HOST=codex \
      bash "${HOOKS_DIR}/${script}" >/dev/null 2>&1 )
  got=$(cat "${WORK}/argv" 2>/dev/null)
  [ "$got" = "$want" ] || legacy="${legacy} ${script}(${env_name}): '${got}'"
done
if [ -z "$legacy" ]; then
  pass "the scripts an earlier Codex template named hand over to the adapter, and Stop answers once"
else
  fail "an earlier Codex template's script answers wrongly" "$legacy"
fi

rm -f "${BIN}/actual"
stub "${AH_HOME}/.local/bin/actual" 'exit 0'
st=$(ah after_tool read "" "$WITH_RULES" HOME="$AH_HOME")
if [ "$st" = 0 ] && [ "$(cat "${WORK}/argv" 2>/dev/null)" = "hook after_tool --host claude-code --override-command /actual:override" ]; then
  pass "finds a CLI in ~/.local/bin that isn't on PATH"
else
  fail "the adapter missed ~/.local/bin/actual" "status=$st"
fi

echo
echo "=== actual-hook.sh: a CLI that can't run is never a pass ==="
agent_told() { [[ $1 == *"Actual governance is not running in this repository"* ]] && [[ $1 == *"$2"* ]] && [[ $1 == *ACTUAL_HOOKS=off* ]]; }
missing="can't find the actual CLI"

st=$(ah before_tool edit "" "$WITH_RULES")
reason=$(out '.hookSpecificOutput | select(.permissionDecision == "deny") | .permissionDecisionReason')
if [ "$st" = 0 ] && agent_told "$reason" "$missing"; then
  pass "no CLI: an edit is denied with what to fix"
else
  fail "no CLI did not deny the edit" "out=$(cat "${WORK}/out")"
fi
st=$(ah "before_tool codex" patch "" "${WITH_RULES}/sub")
if [ "$(out .hookSpecificOutput.permissionDecision)" = deny ]; then
  pass "no CLI: Codex's apply_patch is denied, from a folder below the root"
else
  fail "no CLI did not deny apply_patch" "out=$(cat "${WORK}/out")"
fi
st=$(ah before_tool plan "" "$WITH_RULES" ACTUAL_PLAN_CHECK=off)
silent "$st" && off_silent=1 || off_silent=""
st=$(ah before_tool plan "" "$WITH_RULES")
if [ "$(out .hookSpecificOutput.permissionDecision)" = deny ] && [ -n "$off_silent" ]; then
  pass "no CLI: a plan is denied, unless the plan check is off"
else
  fail "no CLI: plan handled wrongly" "out=$(cat "${WORK}/out") off=$st2"
fi
st=$(ah turn_end stop "" "$WITH_RULES")
if [ "$(out .decision)" = block ] && agent_told "$(out .reason)" "$missing" && [[ $(out .systemMessage) == *"$missing"* ]]; then
  pass "no CLI: the turn is held once so the agent tells the user, who is told too"
else
  fail "no CLI: Stop not blocked" "out=$(cat "${WORK}/out")"
fi
st=$(ah turn_end stop-again "" "$WITH_RULES")
if [ "$(out '.decision // "none"')" = none ] && [[ $(out .systemMessage) == *"$missing"* ]]; then
  pass "no CLI: a Stop that follows a forced one only tells the user, so it can't loop"
else
  fail "no CLI: stop_hook_active not honored" "out=$(cat "${WORK}/out")"
fi
st=$(ah turn_end stop "" "$WITH_RULES" ACTUAL_IMPL_CHECK=off)
if silent "$st"; then pass "no CLI: no Stop block with the implementation check off"; else fail "Stop blocked with the check off" "out=$(cat "${WORK}/out")"; fi
st=$(ah turn_start prompt "" "$WITH_RULES")
ctx=$(out .hookSpecificOutput.additionalContext)
if [ "$(out '.decision // "none"')" = none ] && [[ $ctx == *"edits and plans are refused"* ]] && [[ $ctx == *"$missing"* ]]; then
  pass "no CLI: the prompt goes through, telling the agent what to fix"
else
  fail "no CLI: prompt handled wrongly" "out=$(cat "${WORK}/out")"
fi
st=$(ah session_start start "" "$WITH_RULES")
if [[ $(out .systemMessage) == *"$missing"*"ask it to fix this"* ]]; then
  pass "no CLI: the session opens with a notice the user sees"
else
  fail "no CLI: no session notice" "out=$(cat "${WORK}/out")"
fi
for args in "after_tool|read|$WITH_RULES|" "before_tool|bash|$WITH_RULES|" "permission_request|permission|$WITH_RULES|" \
            "session_end|end|$WITH_RULES|" "before_tool|edit|$NO_RULES|" "turn_end|stop|$NO_RULES|" \
            "before_tool|edit|$WITH_RULES|ACTUAL_HOOKS=off" "turn_end|stop|$WITH_RULES|ACTUAL_PLAN_GATE=off" \
            "before_tool|edit|$WITH_RULES|CLAUDE_PLUGIN_OPTION_ALLHOOKS=false" "turn_end|stop|$WITH_RULES|ACTUAL_CLI_SUBPROCESS=1"; do
  IFS='|' read -r kind env_name repo setting <<<"$args"
  st=$(ah "$kind" "$env_name" "" "$repo" ${setting:+"$setting"})
  if silent "$st"; then
    pass "no CLI: silent for ${kind} (${env_name}) in ${repo##*/}${setting:+ with $setting}"
  else
    fail "no CLI: expected silence for ${kind} (${env_name}) in ${repo##*/}${setting:+ with $setting}" "out=$(cat "${WORK}/out")"
  fi
done
st=$(ah before_tool edit "" "$WITH_RULES" ACTUAL_HOOKS=on CLAUDE_PLUGIN_OPTION_ALLHOOKS=false)
if [ "$(out .hookSpecificOutput.permissionDecision)" = deny ]; then
  pass "ACTUAL_HOOKS=on wins over a /plugin row saved as off"
else
  fail "ACTUAL_HOOKS=on did not win" "out=$(cat "${WORK}/out")"
fi
st=$(ah before_tool edit "" "$NO_RULES" ACTUAL_RULES_DIR="${WITH_RULES}/.actual/rules")
if [ "$(out .hookSpecificOutput.permissionDecision)" = deny ]; then
  pass "ACTUAL_RULES_DIR names the rules that govern"
else
  fail "ACTUAL_RULES_DIR ignored" "out=$(cat "${WORK}/out")"
fi
# The project folder of another repository isn't below this one's root.
st=$(ah before_tool edit "" "$WITH_RULES" CLAUDE_PROJECT_DIR="$NO_RULES")
inside=$(out .hookSpecificOutput.permissionDecision)
mkdir -p "${NO_RULES}/pkg/.actual/rules" && cp "${WITH_RULES}/.actual/rules/persistence.md" "${NO_RULES}/pkg/.actual/rules/"
st=$(ah before_tool edit "" "$NO_RULES" CLAUDE_PROJECT_DIR="${NO_RULES}/pkg")
below=$(out .hookSpecificOutput.permissionDecision)
rm -rf "${NO_RULES}/pkg"
if [ "$inside" = deny ] && [ "$below" = deny ]; then
  pass "Claude Code: the deeper of the project folder and the git root governs"
else
  fail "wrong root" "inside=$inside below=$below"
fi

# In a repository without rules nothing blocks, so the first prompt of each
# Claude Code session says the CLI is missing, once.
st=$(ah turn_start "prompt s9" "" "$NO_RULES")
first=$(out .hookSpecificOutput.additionalContext)
st=$(ah turn_start "prompt s9" "" "$NO_RULES"); again=$(cat "${WORK}/out")
st=$(ah "turn_start codex" "prompt s8" "" "$NO_RULES"); codex=$(cat "${WORK}/out")
if [[ $first == *"actual CLI it runs is not on the PATH"* ]] && [ -z "$again" ] && [ -z "$codex" ]; then
  pass "no CLI, no rules: Claude Code's first prompt of a session says so, once"
else
  fail "no-CLI notice wrong" "first=$first again=$again codex=$codex"
fi

stub "${BIN}/actual" 'echo "warning: x" >&2; echo "Your Actual plugin 3.0.0 is too old for actual 9.9.9. Run \"actual plugin update\"." >&2; exit 78'
st=$(ah before_tool edit "$BIN" "$WITH_RULES")
reason=$(out .hookSpecificOutput.permissionDecisionReason)
st=$(ah turn_start prompt "$BIN" "$WITH_RULES")
if agent_told "$reason" 'too old for actual 9.9.9. Run "actual plugin update".' && [ "$(out .decision)" = block ] \
   && [[ $(out .reason) == *"too old for actual 9.9.9"* ]]; then
  pass "a CLI that refuses this plugin: the edit is denied and the prompt blocked, with the CLI's reason"
else
  fail "version refusal handled wrongly" "reason=$reason out=$(cat "${WORK}/out")"
fi
stub "${BIN}/actual" 'echo "error: unrecognized subcommand hook" >&2; exit 2'
st=$(ah before_tool edit "$BIN" "$WITH_RULES")
reason=$(out .hookSpecificOutput.permissionDecisionReason)
st2=$(ah after_tool read "$BIN" "$WITH_RULES")
if agent_told "$reason" 'needs a newer actual CLI' && silent "$st2"; then
  pass "a CLI too old for actual hook: an edit is denied, a read stays silent"
else
  fail "old CLI handled wrongly" "reason=$reason out=$(cat "${WORK}/out")"
fi
# What an actual hook from before a kind or flag says, as clap words it.
stub "${BIN}/actual" 'printf "error: invalid value '"'"'turn_end'"'"' for '"'"'<KIND>'"'"'\n  [possible values: before_tool, after_tool]\n\nFor more information, try '"'"'--help'"'"'.\n" >&2; exit 2'
st=$(ah turn_end stop "$BIN" "$WITH_RULES")
old_kind=$(out .reason)
stub "${BIN}/actual" 'echo "thread '"'"'main'"'"' panicked at src/x.rs:1:1:" >&2; echo "boom" >&2; exit 101'
st=$(ah turn_end stop "$BIN" "$WITH_RULES")
crash=$(out .reason)
if [[ $old_kind == *'needs a newer actual CLI'* ]] && [ "$(out .decision)" = block ] \
   && agent_told "$crash" 'The actual CLI failed while running this hook (exit 101: boom).' \
   && [[ $crash == *'actual report-bug --summary'*'--exit-code 101'* ]] && [[ $crash != *newer* ]]; then
  pass "a CLI that crashes still holds the turn, and says it failed rather than that it is too old"
else
  fail "crash or old kind worded wrongly" "old_kind=$old_kind crash=$crash"
fi

echo
echo "=== plugin manifest ==="

# hooks/hooks.json is loaded automatically by convention. Declaring it again via the
# manifest's `hooks` key registers it twice, which Claude Code reports as
# "Duplicate hooks file detected" and marks the whole plugin hook-load-failed.
# The manifest may only point at ADDITIONAL hook files.
MANIFEST="${HOOKS_DIR}/../.claude-plugin/plugin.json"
if grep -qE '"hooks"[[:space:]]*:' "$MANIFEST" 2>/dev/null; then
  fail "manifest re-declares hooks/hooks.json" "the conventional path is auto-loaded; declaring it again fails plugin hook loading"
else
  pass "manifest does not re-declare the conventional hooks/hooks.json"
fi

if [ -f "${HOOKS_DIR}/hooks.json" ]; then
  pass "hooks/hooks.json exists at the conventional auto-loaded path"
else
  fail "hooks/hooks.json missing from the conventional path" ""
fi

# Every event goes to the one adapter with its hook kind, and Codex's entries
# name the host. Stop has no matcher support, so its entry has none.
registrations() {
  jq -r '.hooks | to_entries[] | .key as $e | .value[] | "\($e)|\(.matcher // "-")|\(.hooks | map(.command | sub("^\"\\$\\{[A-Z_]+\\}\"/hooks/"; "")) | join(","))"' "$1" 2>/dev/null
}
want_claude='SessionStart|startup|resume|clear|compact|fork|preflight.sh
UserPromptSubmit|-|actual-hook.sh turn_start
PreToolUse|ExitPlanMode|actual-hook.sh before_tool
PreToolUse|Edit|Write|actual-hook.sh before_tool
PreToolUse|Bash|actual-hook.sh before_tool
PermissionRequest|ExitPlanMode|actual-hook.sh permission_request
PostToolUse|Read|actual-hook.sh after_tool
Stop|-|actual-hook.sh turn_end
SessionEnd|-|actual-hook.sh session_end'
want_codex='SessionStart|startup|resume|clear|compact|fork|preflight.sh codex
UserPromptSubmit|-|actual-hook.sh turn_start codex
PreToolUse|Edit|Write|actual-hook.sh before_tool codex
PermissionRequest|Bash|actual-hook.sh permission_request codex
PostToolUse|Bash|actual-hook.sh after_tool codex
PostToolUse|request_user_input|actual-hook.sh after_tool codex
Stop|-|actual-hook.sh turn_end codex
SessionEnd|-|actual-hook.sh session_end codex'
for pair in "hooks.json|$want_claude" "codex-user-hooks.json|$want_codex"; do
  file=${pair%%|*}
  got=$(registrations "${HOOKS_DIR}/${file}")
  if [ "$got" = "${pair#*|}" ]; then
    pass "${file} sends each event to actual-hook.sh with its hook kind"
  else
    fail "${file} registrations changed" "$got"
  fi
done

# Codex loads no hooks from the plugin, so an update never turns them off until
# they are trusted again: the manifest names hooks/codex-hooks.json, which
# declares none. Without the key Codex falls back to Claude Code's
# hooks/hooks.json and warns on every session that it can't parse it (and
# actual-cli reads a missing key the same way, so it writes no user entries).
# The CLI writes hooks/codex-user-hooks.json into the user's
# $CODEX_HOME/hooks.json instead, so that file is held to the shape Codex reads.
CODEX_MANIFEST="${HOOKS_DIR}/../.codex-plugin/plugin.json"
CODEX_HOOKS="${HOOKS_DIR}/codex-user-hooks.json"
if [ "$(jq -r '.hooks' "$CODEX_MANIFEST" 2>/dev/null)" = "./hooks/codex-hooks.json" ] \
   && [ "$(jq -c '.hooks' "${HOOKS_DIR}/codex-hooks.json" 2>/dev/null)" = "{}" ]; then
  pass "Codex manifest names hooks/codex-hooks.json, which declares no hooks"
else
  fail "Codex must load no plugin hooks and must not fall back to hooks/hooks.json" "manifest=$(jq -c '.hooks' "$CODEX_MANIFEST" 2>/dev/null) file=$(jq -c '.hooks' "${HOOKS_DIR}/codex-hooks.json" 2>/dev/null)"
fi

if [ -f "$CODEX_HOOKS" ] \
   && [ "$(jq -c 'keys - ["description","hooks"]' "$CODEX_HOOKS" 2>/dev/null)" = "[]" ] \
   && [ "$(jq -r '.hooks | type' "$CODEX_HOOKS" 2>/dev/null)" = "object" ]; then
  pass "Codex hooks file has only the top-level keys Codex accepts (description, hooks)"
else
  fail "Codex hooks file has keys Codex rejects, or no hooks object" "$(jq -c 'keys' "$CODEX_HOOKS" 2>/dev/null)"
fi

# The ids in the install lines, `/plugin install actual@actual-ai` in Claude Code
# and `codex plugin add actual@actual-ai` in Codex. Codex reads the same
# marketplace file and refuses a plugin.json named differently from its entry.
MARKETPLACE="${HOOKS_DIR}/../.claude-plugin/marketplace.json"
ids=$(jq -r '"\(.name) \(.plugins | length) \(.plugins[0].name)"' "$MARKETPLACE" 2>/dev/null)
names=$(jq -rs 'map(.name) | join(" ")' "$MANIFEST" "$CODEX_MANIFEST" 2>/dev/null)
if [ "$ids" = "actual-ai 1 actual" ] && [ "$names" = "actual actual" ]; then
  pass "the marketplace is actual-ai, its one plugin entry is actual, and both plugin.json files name actual"
else
  fail "the plugin ids disagree" "marketplace=$ids plugin.json names=$names"
fi

# The entry pins a release, so people install the commit a v* tag names and
# never main. It's a "url" source: Codex has no "github" source type and skips
# an entry it can't read. The tag must name the SHA. A local clone without the
# tag skips that comparison; CI fetches tags, so there a missing tag fails.
PIN_PATTERN='^url https://github\.com/actual-software/actual-plugin\.git v[0-9]+\.[0-9]+\.[0-9]+ [0-9a-f]{40}$'
pin=$(jq -r '.plugins[0].source | if type == "object" then "\(.source) \(.url) \(.ref) \(.sha)" else "path \(.)" end' "$MARKETPLACE" 2>/dev/null)
pin_ref=$(printf '%s' "$pin" | cut -d' ' -f3)
pin_sha=$(printf '%s' "$pin" | cut -d' ' -f4)
tag_sha=$(git -C "${HOOKS_DIR}/.." rev-parse -q --verify "refs/tags/${pin_ref}^{commit}" 2>/dev/null)
if ! [[ $pin =~ $PIN_PATTERN ]]; then
  fail "the marketplace entry must be a url source pinned to a v* tag and its full commit SHA" "source=$pin"
elif [ -z "$tag_sha" ] && [ -n "${CI:-}" ]; then
  fail "the marketplace entry's tag isn't in this clone, so its sha can't be checked" "${pin_ref} not found; tag the release before pinning it"
elif [ -n "$tag_sha" ] && [ "$tag_sha" != "$pin_sha" ]; then
  fail "the marketplace entry's sha is not the commit its tag names" "${pin_ref} is ${tag_sha}, the entry says ${pin_sha}"
else
  pass "the marketplace entry pins ${pin_ref} and its commit"
fi

# So a change to the marketplace file alone runs this harness in CI.
if grep -qxF "      - '.claude-plugin/marketplace.json'" "${HOOKS_DIR}/../.github/workflows/hooks.yml"; then
  pass "hooks.yml runs the harness on a change to marketplace.json"
else
  fail "hooks.yml does not list .claude-plugin/marketplace.json in its paths" ""
fi


echo
echo "=== dependency hygiene ==="
if grep -nE '(^|[^-_[:alnum:]])(jq|python3?|node)([^-_[:alnum:]]|$)' "${HOOKS_DIR}"/*.sh \
     | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' > "${WORK}/deps" 2>/dev/null; then
  fail "shipped hooks reference a JSON/runtime dependency" "$(cat "${WORK}/deps")"
else
  pass "shipped hooks reference no jq/python/node"
fi
for f in "${HOOKS_DIR}"/*.sh; do
  if [ -x "$f" ]; then pass "$(basename "$f") is executable"; else fail "$(basename "$f") is not executable" ""; fi
  # The hosts run each script by its path, so without this line /bin/sh would.
  if [ "$(head -1 "$f")" = '#!/usr/bin/env bash' ]; then pass "$(basename "$f") starts with a bash shebang"; else fail "$(basename "$f") has no bash shebang" "$(head -1 "$f")"; fi
done

# The mod is not shell, so the jq/python/node rule does not apply to it -- it
# runs inside Claude Code and adds no system dependency. The invariant that
# does apply is narrower: the only processes it may spawn are the `actual` CLI
# (the brief itself, the once-a-session `rules brief --help` probe for the
# subcommand, `session summary` for the count above the prompt, and
# `check-override --claude-hook` to record an override the user chose in the
# dialog or typed, and to list the denying gate's blocking rules for that
# dialog; and `whoami`, which reads the sign-in, to word that
# dialog's "why" question) and the one read-only `git` query it needs --
# `rev-parse` for the repository root. The check-override and whoami argvs are
# built in override-dialog.js (overrideCall, blockingCall, whoamiCall), so that
# file is pinned too.
# `claude plugin validate` reports that it calls $.process.run at all; this
# pins what it runs. Comment lines are stripped first, or the file's own
# prose about $.process.run would count as a call site.
MOD_CODE="${WORK}/register.nocomments.js"
grep -vE '^[[:space:]]*(//|\*|/\*)' "${HOOKS_DIR}/register.js" > "$MOD_CODE"
SPAWNS=$(grep -c '\$\.process\.run(' "$MOD_CODE" || true)
ALLOWED=$(grep -cE "'actual', 'rules', 'brief'|'actual', 'session', 'summary'|'git', 'rev-parse'|\\\$\\.process\\.run\\(argv, init\\)" "$MOD_CODE" || true)
DIALOG_CODE="${WORK}/override-dialog.nocomments.js"
grep -vE '^[[:space:]]*(//|\*|/\*)' "${HOOKS_DIR}/override-dialog.js" > "$DIALOG_CODE"
DIALOG_ARGV=$(grep -cE "'actual', 'check-override', '--claude-hook'" "$DIALOG_CODE" || true)
DIALOG_WHOAMI=$(grep -cE "argv: \\['actual', 'whoami'\\]" "$DIALOG_CODE" || true)
DIALOG_OTHER=$(grep -cE "\\\$\\.|argv *= *\\[" "$DIALOG_CODE" || true)
if [ "$SPAWNS" = "7" ] && [ "$ALLOWED" = "7" ] && [ "$DIALOG_ARGV" = "2" ] && [ "$DIALOG_WHOAMI" = "1" ] && [ "$DIALOG_OTHER" = "1" ]; then
  pass "the mod spawns nothing but the actual CLI (brief, summary, check-override, whoami) and git rev-parse"
else
  fail "the mod spawns an unexpected process" \
       "process.run sites=$SPAWNS allowed=$ALLOWED check-override argv=$DIALOG_ARGV whoami argv=$DIALOG_WHOAMI other argv/\$ in override-dialog.js=$DIALOG_OTHER"
fi

# The check above counts `$.process.run(argv, init)` sites but not where their
# argv comes from, so a call site that took its argv from any other function
# would still pass. Pin it: each such site must take `{ argv, init }`, on the
# line just before, from one of override-dialog.js's builders, and each
# builder must feed exactly one site. Blank and comment-only lines between the
# two don't count; a line that has code after a `*/` does. The builder line
# must be that one statement with plain arguments, and the site's line may name
# argv and init only in the call, so neither line can change them on the side.
# Each builder name must come from the plain import list from
# ./override-dialog.js and appear nowhere else, so no alias or local function
# can stand in for it. This reads register.js itself, since $MOD_CODE drops a
# `/* ... */ code` line whole.
BUILDER_SITES=$(awk '
  NF == 0 { next }
  /^[[:space:]]*(\/\/|\*|\/\*)/ && !/\*\/[[:space:]]*[^[:space:]]/ { next }
  { r = $0; uses += gsub(/(^|[^[:alnum:]_$])(overrideCall|blockingCall|whoamiCall)([^[:alnum:]_$]|$)/, "", r) }
  /^import \{[[:space:]]*$/ { inblk = 1; block = "" }
  inblk && /^[[:space:]]*(overrideCall|blockingCall|whoamiCall),[[:space:]]*$/ { n = $0; gsub(/[[:space:],]/, "", n); block = block " " n }
  /^\} from .\.\/override-dialog\.js.;[[:space:]]*$/ { k = split(block, a, " "); for (i = 1; i <= k; i++) print "import:" a[i] }
  /^\}/ { inblk = 0 }
  /\$\.process\.run\(argv, init\)/ {
    b = "UNPINNED"
    r = $0
    names = gsub(/(^|[^[:alnum:]_$])(argv|init)([^[:alnum:]_$]|$)/, "", r)
    if (names == 2 && prev ~ /^[[:space:]]*const \{ argv, init \} = (overrideCall|blockingCall|whoamiCall)\([[:alnum:]_$, ]*\);[[:space:]]*$/) {
      b = prev; sub(/^.*= /, "", b); sub(/\(.*/, "", b)
    }
    print b
  }
  { prev = $0 }
  END { print "uses=" uses }
' "${HOOKS_DIR}/register.js" | LC_ALL=C sort | tr '\n' ' ')
WANT_BUILDERS="blockingCall import:blockingCall import:overrideCall import:whoamiCall overrideCall uses=6 whoamiCall "
if [ "$BUILDER_SITES" = "$WANT_BUILDERS" ]; then
  pass "each process.run(argv, init) takes its argv from its own override-dialog.js builder"
else
  fail "a process.run(argv, init) site takes its argv from somewhere other than a pinned builder" \
       "got: ${BUILDER_SITES:-none}(want $WANT_BUILDERS)"
fi


echo
echo "=== Diagnostics ==="
if bash "${TESTS_DIR}/diagnose.sh"; then
  pass "Configuration and Git diagnostics"
else
  fail "Diagnostic regression checks"
fi

echo
echo "=== Summary ==="
printf '  %s passed, %s failed\n' "$pass_count" "$fail_count"
[ "$fail_count" -eq 0 ]
