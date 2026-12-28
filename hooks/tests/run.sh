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

# A session start with no CLI installs one (install-cli.sh). So no run here
# installs unless it turns that back on with the fakes below, and stubs of
# curl and npm lead every no-CLI PATH and record any call that would reach
# the network.
export ACTUAL_CLI_INSTALL=off
mkdir -p "${WORK}/empty-bin"
for tool in curl npm; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/net-calls"\nexit 1\n' "$tool" "$WORK" > "${WORK}/empty-bin/${tool}"
  chmod +x "${WORK}/empty-bin/${tool}"
done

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
            "session-end.sh|end|hook session_end --host codex" "preflight.sh|start|hook session_start --host codex" "plan-gate.sh|stop|" "session-summary.sh|stop|"; do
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
# The adapter's fallback counts the same regular Markdown rule files as the CLI.
PARITY_RULES="${WORK}/rule-parity/.actual/rules"
mkdir -p "$PARITY_RULES"
git -C "${WORK}/rule-parity" init -q
printf '# Hidden rule\n' > "$PARITY_RULES/.hidden.Md"
st=$(ah before_tool edit "" "${WORK}/rule-parity")
if [ "$st" = 0 ] && [ "$(out .hookSpecificOutput.permissionDecision)" = deny ]; then
  pass "no CLI: a hidden mixed-case Markdown rule still denies edits"
else
  fail "no CLI missed a hidden rule" "out=$(cat "${WORK}/out")"
fi
rm -f "$PARITY_RULES/.hidden.Md"
mkdir "$PARITY_RULES/folder.md"
printf '# Bare name\n' > "$PARITY_RULES/.md"
printf '# External rule\n' > "${WORK}/external-rule.md"
ln -s "${WORK}/external-rule.md" "$PARITY_RULES/link.md"
st=$(ah before_tool edit "" "${WORK}/rule-parity")
if silent "$st"; then
  pass "no CLI: directories, symlinks and a bare .md are not rule files"
else
  fail "no CLI counted non-rule entries" "out=$(cat "${WORK}/out")"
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
blocked=$(out .reason)
st=$(ah session_start start "$BIN" "$WITH_RULES")
if agent_told "$reason" 'too old for actual 9.9.9. Run "actual plugin update".' && [[ $blocked == *"too old for actual 9.9.9"* ]] \
   && [[ $(out .systemMessage) == *"too old for actual 9.9.9"* ]] && [[ $(out .systemMessage) != *"ask it to fix"* ]]; then
  pass "a CLI that refuses this plugin: the edit is denied and the prompt blocked, with the CLI's reason"
else
  fail "version refusal handled wrongly" "reason=$reason out=$(cat "${WORK}/out")"
fi
stub "${BIN}/actual" 'echo "error: unrecognized subcommand hook" >&2; exit 2'
st=$(ah before_tool edit "$BIN" "$WITH_RULES")
reason=$(out .hookSpecificOutput.permissionDecisionReason)
st2=$(ah after_tool read "$BIN" "$WITH_RULES")
if agent_told "$reason" 'needs actual CLI 0.26.0 or later' && silent "$st2"; then
  pass "a CLI too old for actual hook: an edit is denied, a read stays silent"
else
  fail "old CLI handled wrongly" "reason=$reason out=$(cat "${WORK}/out")"
fi
# What an actual hook from before a kind or flag says, as clap words it.
stub "${BIN}/actual" 'printf "error: invalid value '"'"'turn_end'"'"' for '"'"'<KIND>'"'"'\n  [possible values: before_tool, after_tool]\n\nFor more information, try '"'"'--help'"'"'.\n" >&2; exit 2'
st=$(ah turn_end stop "$BIN" "$WITH_RULES")
old_kind=$(out .reason)
stub "${BIN}/actual" '[ "$1" = --version ] && exit 0; echo "thread '"'"'main'"'"' panicked at src/x.rs:1:1:" >&2; echo "boom" >&2; exit 101'
st=$(ah turn_end stop "$BIN" "$WITH_RULES")
crash=$(out .reason)
if [[ $old_kind == *'needs actual CLI 0.26.0 or later'* ]] && [ "$(out .decision)" = block ] \
   && agent_told "$crash" 'The actual CLI failed while running this hook (exit 101: boom).' \
   && [[ $crash == *'actual report-bug --summary'*'--exit-code 101'* ]] && [[ $crash != *newer* ]]; then
  pass "a CLI that crashes still holds the turn, and says it failed rather than that it is too old"
else
  fail "crash or old kind worded wrongly" "old_kind=$old_kind crash=$crash"
fi
# A CLI that doesn't run at all (npm's launcher without its platform package)
# needs reinstalling, which a bug report can't help with.
stub "${BIN}/actual" 'echo "Error: the platform package is missing" >&2; exit 1'
st=$(ah before_tool edit "$BIN" "$WITH_RULES")
broken=$(out .hookSpecificOutput.permissionDecisionReason)
if agent_told "$broken" 'The actual CLI is installed but does not run. Reinstall it' && [[ $broken != *report-bug* ]]; then
  pass "a CLI that doesn't run says to reinstall it, not to report a bug"
else
  fail "broken CLI worded wrongly" "$broken"
fi
# A CLI too old for actual hook upgrades itself as a session starts, and the
# upgraded CLI answers; a prompt doesn't upgrade.
mkdir -p "${WORK}/cfg"
: > "${WORK}/cfg/cli-0.25.0.stamp"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/calls"\ncase "$1" in\n  update) printf "%%s\\n" "#!/usr/bin/env bash" "echo {}" > "$0" ;;\n  hook) echo "error: unrecognized subcommand hook" >&2; exit 2 ;;\nesac\n' "$WORK" > "${BIN}/actual"
chmod +x "${BIN}/actual"
rm -f "${WORK}/calls"
st=$(ah turn_start prompt "$BIN" "$WITH_RULES" ACTUAL_CONFIG_DIR="${WORK}/cfg")
prompt_calls=$(cat "${WORK}/calls")
st=$(ah session_start start "$BIN" "$WITH_RULES" ACTUAL_CONFIG_DIR="${WORK}/cfg")
if [[ $prompt_calls != *update* ]] && grep -qx 'update --auto --agent claude --budget 20' "${WORK}/calls" \
   && [ ! -e "${WORK}/cfg/cli-0.25.0.stamp" ] && [ "$(cat "${WORK}/out")" = '{}' ]; then
  pass "a CLI too old for actual hook upgrades itself as a session starts, and the upgraded CLI answers"
else
  fail "old CLI didn't upgrade at session start" "calls=$(cat "${WORK}/calls") out=$(cat "${WORK}/out")"
fi
# While actual upgrades itself, npm or Homebrew may remove it for a moment:
# that's an update, not a missing CLI, and nothing is installed over it.
if command -v perl >/dev/null 2>&1; then
  : > "${WORK}/cfg/self-update.lock"
  perl -MFcntl=:flock -e 'open(my $f, "+<", $ARGV[0]) or die; flock($f, LOCK_EX) or die; sleep 10' "${WORK}/cfg/self-update.lock" &
  holder=$!
  sleep 0.3
  st=$(ah before_tool edit "" "$WITH_RULES" ACTUAL_CONFIG_DIR="${WORK}/cfg")
  upd=$(out .hookSpecificOutput.permissionDecisionReason)
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  if agent_told "$upd" 'The actual CLI is updating right now. Try again in a minute.'; then
    pass "a CLI removed for a moment while it upgrades itself reads as updating"
  else
    fail "an upgrading CLI read as missing" "$upd"
  fi
fi

echo
echo "=== Installing the CLI as a session starts (install-cli.sh) ==="
# Against fakes of curl, npm, uname and getconf, and a copy of the hooks whose
# pinned hash is the test archive's, so the real pin stays untouched and is
# checked on its own below. Each case gets a fresh HOME, and CI is unset,
# which GitHub's runners set and the script skips under.
INST="${WORK}/install"
rm -rf "$INST"
mkdir -p "${INST}/fakes" "${INST}/serve" "${INST}/pkg"
cat > "${INST}/fakes/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${INST}/curl-calls"
out=""
while [ \$# -gt 1 ]; do [ "\$1" = -o ] && out=\$2; shift; done
[ -f "${INST}/serve/\${1##*/}" ] && [ -n "\$out" ] && cp "${INST}/serve/\${1##*/}" "\$out" || exit 22
if [ -e "${INST}/arriving" ]; then
  mv "${INST}/arriving" "\$HOME/.local/bin/actual" || exit 1
fi
EOF
cat > "${INST}/fakes/uname" <<'EOF'
#!/usr/bin/env bash
case "$1" in -s) echo "${FAKE_OS:-Linux}" ;; -m) echo "${FAKE_ARCH:-x86_64}" ;; esac
EOF
cat > "${INST}/fakes/getconf" <<'EOF'
#!/usr/bin/env bash
[ -n "${FAKE_GLIBC:-}" ] && echo "glibc ${FAKE_GLIBC}"
EOF
# npm: `prefix -g` names FAKE_NPM_PREFIX, and an install puts the fake CLI there.
cat > "${INST}/fakes/npm" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${INST}/npm-calls"
case "\$1" in
  prefix) [ -n "\${FAKE_NPM_PREFIX:-}" ] && echo "\$FAKE_NPM_PREFIX" ;;
  install) cp "${INST}/pkg/actual" "\${FAKE_NPM_PREFIX}/bin/actual" ;;
esac
EOF
chmod +x "${INST}/fakes/"*
# The archive's CLI: the harness's fake, and one that can't run here. Each
# leaves a mark when it runs.
cat > "${INST}/pkg/actual" <<EOF
#!/usr/bin/env bash
echo ran >> "${INST}/ran"
case "\$1" in
  --version) echo "actual 0.26.0" ;;
  hook) cat >/dev/null; [ -d .actual/rules ] && printf '%s\n' '{"systemMessage":"Actual AI checks this repository.","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"governed"}}' ;;
esac
exit 0
EOF
printf '#!/usr/bin/env bash\necho ran >> "%s/ran"\nexit 1\n' "$INST" > "${INST}/pkg/broken"
chmod +x "${INST}/pkg/actual" "${INST}/pkg/broken"
tar -czf "${INST}/good.tar.gz" -C "${INST}/pkg" actual
( cd "${INST}/pkg" && mkdir -p b && cp broken b/actual && tar -czf "${INST}/broken.tar.gz" -C b actual )
GOOD_SHA=$(sha256sum "${INST}/good.tar.gz" 2>/dev/null || shasum -a 256 "${INST}/good.tar.gz")
GOOD_SHA=${GOOD_SHA%% *}
BROKEN_SHA=$(sha256sum "${INST}/broken.tar.gz" 2>/dev/null || shasum -a 256 "${INST}/broken.tar.gz")
BROKEN_SHA=${BROKEN_SHA%% *}
# A CLI that runs but predates actual hook.
( cd "${INST}/pkg" && mkdir -p o && printf '#!/usr/bin/env bash\n[ "$1" = --version ] && { echo "actual 0.24.0"; exit 0; }\necho "error: unrecognized subcommand hook" >&2; exit 2\n' > o/actual \
  && chmod +x o/actual && tar -czf "${INST}/old.tar.gz" -C o actual )
OLD_SHA=$(sha256sum "${INST}/old.tar.gz" 2>/dev/null || shasum -a 256 "${INST}/old.tar.gz")
OLD_SHA=${OLD_SHA%% *}
# The hooks, with the linux-x64 pin set to $1.
inst_hooks() {
  rm -rf "${INST}/hooks"
  cp -R "$HOOKS_DIR" "${INST}/hooks"
  cp -R "${HOOKS_DIR}/../.claude-plugin" "${INST}/.claude-plugin"
  sed -i.bak "s/actual-linux-x64.tar.gz) printf '%s' [0-9a-f]*/actual-linux-x64.tar.gz) printf '%s' $1/" "${INST}/hooks/install-cli.sh"
}
# serve ARCHIVE: what the fake GitHub hands out as the linux-x64 archive.
serve() { rm -f "${INST}/serve/"*; [ -z "${1:-}" ] || cp "${INST}/$1" "${INST}/serve/actual-linux-x64.tar.gz"; }
# run_install [PATH-ENTRY] [VAR=value ...]: install-cli.sh in a fresh HOME.
# Sets INST_HOME, INST_OUT and INST_ST. The first argument is put on PATH
# after the fakes; "local" means the fresh HOME's ~/.local/bin.
run_install() {
  INST_HOME=$(mktemp -d "${INST}/home.XXXXXX")
  install_in_home "$@"
}
install_in_home() {
  local extra="${1:-}"
  shift
  rm -f "${INST}/curl-calls" "${INST}/npm-calls" "${INST}/ran"
  [ "$extra" = local ] && extra="${INST_HOME}/.local/bin"
  INST_OUT=$(env -u CI -u ACTUAL_CLI_INSTALL -u ACTUAL_HOOK_CACHE_DIR -u XDG_CACHE_HOME HOME="$INST_HOME" \
    PATH="${INST}/fakes${extra:+:$extra}:/usr/bin:/bin" FAKE_GLIBC=2.41 "$@" bash "${INST}/hooks/install-cli.sh" 2>/dev/null)
  INST_ST=$?
}
leftovers() { find "${INST_HOME}/.local/bin" -name '.actual-install.*' 2>/dev/null | grep -c . ; }

if [ "${EUID:-$(id -u)}" = 0 ]; then
  echo "  (skipped: the script never installs as root)"
else
  inst_hooks "$GOOD_SHA"
  serve good.tar.gz

  run_install local
  if [ "$INST_ST" = 0 ] && [ -x "${INST_HOME}/.local/bin/actual" ] && [ "$(leftovers)" = 0 ] \
     && [ "$INST_OUT" = 'Installed the Actual CLI in ~/.local/bin. It keeps itself up to date.' ] \
     && grep -q -- "--proto =https --proto-redir =https" "${INST}/curl-calls" \
     && grep -q "/releases/download/v0.26.0/actual-linux-x64.tar.gz\$" "${INST}/curl-calls" \
     && ! grep -q "/latest" "${INST}/curl-calls"; then
    pass "download: the pinned release lands in ~/.local/bin over HTTPS only, and the user hears where"
  else
    fail "download install" "st=$INST_ST out=[$INST_OUT] leftovers=$(leftovers) calls=$(cat "${INST}/curl-calls" 2>/dev/null)"
  fi
  limit=$(sed -n 's/.*--max-time \([0-9]*\).*/\1/p' "${INST}/curl-calls" | head -1)
  [ -n "$limit" ] && [ "$limit" -le 15 ] \
    && pass "download: curl stops within the install budget (${limit}s)" \
    || fail "download: curl has no time limit within the budget" "$(cat "${INST}/curl-calls")"

  # A second session the same day: the CLI is there, and nothing is said or fetched.
  env -u CI -u ACTUAL_CLI_INSTALL HOME="$INST_HOME" PATH="${INST}/fakes:/usr/bin:/bin" bash "${INST}/hooks/install-cli.sh" > "${INST}/again" 2>&1
  st=$?
  [ "$st" = 2 ] && [ ! -s "${INST}/again" ] \
    && pass "an installed CLI in ~/.local/bin: silent, exit 2" \
    || fail "a second run after an install" "st=$st out=$(cat "${INST}/again")"

  # A missing CLI needn't mean the name is free. Keep ~/.local/bin off PATH
  # here so the shell can't find the non-executable file as a command.
  conflict="Actual couldn't install its CLI: the path ~/.local/bin/actual already exists."
  INST_HOME=$(mktemp -d "${INST}/home.XXXXXX")
  mkdir -p "${INST_HOME}/.local/bin"
  target="${INST_HOME}/.local/bin/actual"
  printf 'local settings\n' > "$target"
  install_in_home ""
  [ "$INST_ST" = 1 ] && [[ $INST_OUT == "$conflict"* ]] && [ ! -e "${INST}/curl-calls" ] \
    && [ ! -x "$target" ] && [ "$(cat "$target")" = 'local settings' ] && [ "$(leftovers)" = 0 ] \
    && pass "download: preserves a non-executable file without fetching" \
    || fail "existing file" "st=$INST_ST out=[$INST_OUT]"

  INST_HOME=$(mktemp -d "${INST}/home.XXXXXX")
  mkdir -p "${INST_HOME}/.local/bin"
  target="${INST_HOME}/.local/bin/actual"
  ln -s missing "$target"
  install_in_home ""
  [ "$INST_ST" = 1 ] && [[ $INST_OUT == "$conflict"* ]] && [ ! -e "${INST}/curl-calls" ] \
    && [ "$(readlink "$target")" = missing ] && [ "$(leftovers)" = 0 ] \
    && pass "download: preserves a dangling link without fetching" \
    || fail "dangling link" "st=$INST_ST out=[$INST_OUT]"

  # The fake download puts an entry in place after the initial lookup.
  printf 'saved during download\n' > "${INST}/arriving"
  run_install local
  [ "$INST_ST" = 1 ] && [[ $INST_OUT == "$conflict"* ]] && [ "$(leftovers)" = 0 ] \
    && [ "$(cat "${INST_HOME}/.local/bin/actual")" = 'saved during download' ] \
    && pass "download: preserves a file created during the download" \
    || fail "late file" "st=$INST_ST out=[$INST_OUT]"

  mkdir "${INST}/arriving"
  run_install local
  [ "$INST_ST" = 1 ] && [[ $INST_OUT == "$conflict"* ]] && [ "$(leftovers)" = 0 ] \
    && [ -d "${INST_HOME}/.local/bin/actual" ] && [ ! -e "${INST_HOME}/.local/bin/actual/actual" ] \
    && pass "download: never installs inside a directory that appeared meanwhile" \
    || fail "late directory" "st=$INST_ST out=[$INST_OUT]"

  ln "${INST}/pkg/actual" "${INST}/arriving"
  run_install local
  [ "$INST_ST" = 2 ] && [ -z "$INST_OUT" ] && [ "$(leftovers)" = 0 ] \
    && [ "${INST_HOME}/.local/bin/actual" -ef "${INST}/pkg/actual" ] \
    && pass "download: leaves an executable that got there first in place, silently" \
    || fail "concurrent install" "st=$INST_ST out=[$INST_OUT]"

  # A filesystem without hard links mustn't cause an overwriting fallback.
  printf '#!/bin/sh\nexit 1\n' > "${INST}/fakes/ln"
  chmod +x "${INST}/fakes/ln"
  run_install local
  rm -f "${INST}/fakes/ln"
  [ "$INST_ST" = 1 ] && [[ $INST_OUT == *"couldn't create a hard link in ~/.local/bin."* ]] \
    && [ ! -e "${INST_HOME}/.local/bin/actual" ] && [ "$(leftovers)" = 0 ] \
    && pass "download: reports a failed link and cleans up" \
    || fail "failed link" "st=$INST_ST out=[$INST_OUT]"

  run_install ""
  case "$INST_OUT" in
    *"To run actual in your own terminal, add ~/.local/bin to your PATH.") [ "$INST_ST" = 0 ] && ok=1 || ok="" ;;
    *) ok="" ;;
  esac
  [ -n "$ok" ] && [ -x "${INST_HOME}/.local/bin/actual" ] && ! grep -q '^install' "${INST}/npm-calls" 2>/dev/null \
    && pass "~/.local/bin off PATH and no usable npm: installs there and tells the user to add it to PATH" \
    || fail "off-PATH download" "st=$INST_ST out=[$INST_OUT]"

  # npm whose global bin is on PATH and writable: npm, and no download.
  NPM_PREFIX="${INST}/npm-prefix"
  rm -rf "$NPM_PREFIX"; mkdir -p "${NPM_PREFIX}/bin" "${NPM_PREFIX}/lib/node_modules"
  run_install "${NPM_PREFIX}/bin" FAKE_NPM_PREFIX="$NPM_PREFIX"
  [ "$INST_ST" = 0 ] && [ "$INST_OUT" = "Installed the Actual CLI with npm. It keeps itself up to date." ] \
    && grep -q '^install -g .*@actualai/actual$' "${INST}/npm-calls" && [ ! -e "${INST}/curl-calls" ] \
    && pass "npm: used when its global bin is on PATH and ~/.local/bin isn't, with no download" \
    || fail "npm install" "st=$INST_ST out=[$INST_OUT] npm=$(cat "${INST}/npm-calls" 2>/dev/null) curl=$(cat "${INST}/curl-calls" 2>/dev/null)"
  # The same npm with a prefix the user can't write: the download instead.
  rm -f "${NPM_PREFIX}/bin/actual"
  chmod a-w "${NPM_PREFIX}/lib/node_modules"
  run_install "${NPM_PREFIX}/bin" FAKE_NPM_PREFIX="$NPM_PREFIX"
  chmod u+w "${NPM_PREFIX}/lib/node_modules"
  [ "$INST_ST" = 0 ] && ! grep -q '^install' "${INST}/npm-calls" && [ -x "${INST_HOME}/.local/bin/actual" ] \
    && pass "npm whose prefix needs sudo: the download instead" \
    || fail "npm with a read-only prefix" "st=$INST_ST out=[$INST_OUT] npm=$(cat "${INST}/npm-calls" 2>/dev/null)"

  # An archive and checksum that agree with each other, but not with the pin:
  # someone who can write the release page. Nothing runs, nothing lands.
  inst_hooks "$BROKEN_SHA"
  serve good.tar.gz
  run_install local
  [ "$INST_ST" = 1 ] && [ ! -e "${INST_HOME}/.local/bin/actual" ] && [ ! -e "${INST}/ran" ] && [ "$(leftovers)" = 0 ] \
    && [ "$INST_OUT" = "Actual couldn't install its CLI: the download isn't the release Actual signed. Install it with \"brew install actual-software/actual/actual\" or \"npm install -g @actualai/actual\"." ] \
    && pass "an archive that isn't the pinned one is never run or installed" \
    || fail "a swapped archive" "st=$INST_ST out=[$INST_OUT] ran=$([ -e "${INST}/ran" ] && echo yes)"

  # The pinned archive, but its CLI can't run here: nothing lands, so the next try can.
  serve broken.tar.gz
  run_install local
  [ "$INST_ST" = 1 ] && [ ! -e "${INST_HOME}/.local/bin/actual" ] && [ "$(leftovers)" = 0 ] \
    && pass "a CLI that doesn't run here is not installed" \
    || fail "a broken archive" "st=$INST_ST out=[$INST_OUT]"

  serve ""
  run_install local
  [ "$INST_ST" = 1 ] && [ ! -e "${INST_HOME}/.local/bin/actual" ] \
    && [ "${INST_OUT#Actual couldn\'t install its CLI: the download didn\'t finish.}" != "$INST_OUT" ] \
    && pass "a failed download: exit 1, and the user hears how to install it by hand" \
    || fail "a failed download" "st=$INST_ST out=[$INST_OUT]"

  # Systems with no build: exit 3, said without an install command, and no download.
  inst_hooks "$GOOD_SHA"
  serve good.tar.gz
  for sys in "FAKE_GLIBC=2.35|this Linux has 2.35" "FAKE_GLIBC=|uses glibc 2.39" "FAKE_OS=MINGW64_NT-10.0|WSL 2" "FAKE_ARCH=riscv64|x64 and arm64"; do
    run_install local "${sys%%|*}"
    case "$INST_OUT" in
      *"${sys#*|}"*) said=1 ;;
      *) said="" ;;
    esac
    [ "$INST_ST" = 3 ] && [ -n "$said" ] && [ ! -e "${INST}/curl-calls" ] && [ "${INST_OUT#*npm install}" = "$INST_OUT" ] \
      && pass "no build for ${sys%%|*}: exit 3, names what to do instead, downloads nothing" \
      || fail "no build for ${sys%%|*}" "st=$INST_ST out=[$INST_OUT]"
  done

  # Silent skips: the off switch, CI, and a try in the last day.
  for skip in ACTUAL_CLI_INSTALL=off CI=true; do
    run_install local "$skip"
    [ "$INST_ST" = 2 ] && [ -z "$INST_OUT" ] && [ ! -e "${INST}/curl-calls" ] \
      && pass "${skip}: silent, exit 2" || fail "${skip} did not skip" "st=$INST_ST out=[$INST_OUT]"
  done
  run_install local
  rm -f "${INST_HOME}/.local/bin/actual" "${INST}/curl-calls"
  env -u CI -u ACTUAL_CLI_INSTALL HOME="$INST_HOME" PATH="${INST}/fakes:${INST_HOME}/.local/bin:/usr/bin:/bin" FAKE_GLIBC=2.41 \
    bash "${INST}/hooks/install-cli.sh" > "${INST}/again" 2>&1
  st=$?
  [ "$st" = 2 ] && [ ! -s "${INST}/again" ] && [ ! -e "${INST}/curl-calls" ] \
    && pass "a try in the last day: silent, exit 2" || fail "the daily stamp" "st=$st out=$(cat "${INST}/again")"

  # --- actual-hook.sh around it ---
  # ah_install REPO [VAR=value ...]: a Claude Code session start with no CLI
  # on PATH. The archive's CLI answers only where there are rules, as the
  # real one does.
  ah_install() {
    local repo="$1"
    shift
    INST_HOME=$(mktemp -d "${INST}/home.XXXXXX")
    rm -f "${INST}/curl-calls"
    ( cd "$repo" && envelope start | env -u CI -u ACTUAL_CLI_INSTALL HOME="$INST_HOME" \
        PATH="${INST}/fakes:/usr/bin:/bin" FAKE_GLIBC=2.41 CLAUDE_PROJECT_DIR="$repo" TMPDIR="${WORK}/tmp" \
        CLAUDE_ENV_FILE="${INST_HOME}/env" "$@" \
        bash "${INST}/hooks/actual-hook.sh" session_start > "${WORK}/out" 2>/dev/null )
  }
  agent_path() { env -i HOME="$INST_HOME" PATH=/usr/bin:/bin bash -c '. "$1" && command -v actual' _ "${INST_HOME}/env" 2>/dev/null; }
  OFF_PATH_NOTE='Installed the Actual CLI in ~/.local/bin. It keeps itself up to date. To run actual in your own terminal, add ~/.local/bin to your PATH.'
  BY_HAND_SAID='Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual". To work here without Actual for now, start your agent with ACTUAL_HOOKS=off.'

  ah_install "$WITH_RULES"
  if [ "$(out .systemMessage)" = "${OFF_PATH_NOTE} Actual AI checks this repository." ] \
     && [ "$(out .hookSpecificOutput.additionalContext)" = governed ] \
     && [ "$(agent_path)" = "${INST_HOME}/.local/bin/actual" ]; then
    pass "adapter: installs off PATH, governs the session, tells the user first, and puts actual on the agent's PATH"
  else
    fail "adapter with an install" "agent=[$(agent_path)] out=$(cat "${WORK}/out")"
  fi
  ah_install "$NO_RULES"
  [ "$(out .systemMessage)" = "$OFF_PATH_NOTE" ] && [ "$(out 'keys | length')" = 1 ] \
    && pass "adapter without rules: the user hears about the install" \
    || fail "adapter without rules, installed" "out=$(cat "${WORK}/out")"

  # A later session: the CLI sits in ~/.local/bin, off PATH. It answers, the
  # agent's commands get it too, and nothing is fetched or said about it.
  rm -f "${INST_HOME}/env" "${INST}/curl-calls"
  ( cd "$WITH_RULES" && envelope start | env -u CI -u ACTUAL_CLI_INSTALL HOME="$INST_HOME" PATH="${INST}/fakes:/usr/bin:/bin" \
      CLAUDE_ENV_FILE="${INST_HOME}/env" TMPDIR="${WORK}/tmp" bash "${INST}/hooks/actual-hook.sh" session_start > "${WORK}/out" 2>/dev/null )
  [ "$(out .systemMessage)" = "Actual AI checks this repository." ] && [ ! -e "${INST}/curl-calls" ] \
    && [ "$(agent_path)" = "${INST_HOME}/.local/bin/actual" ] \
    && pass "a later session: the CLI in ~/.local/bin answers and joins the agent's PATH, with no install" \
    || fail "a later session with the CLI in ~/.local/bin" "agent=[$(agent_path)] out=$(cat "${WORK}/out")"

  # An install the plugin then refuses as too old still says where it went.
  inst_hooks "$OLD_SHA"
  serve old.tar.gz
  ah_install "$WITH_RULES"
  case "$(out .systemMessage)" in
    "${OFF_PATH_NOTE} This Actual plugin needs actual CLI 0.26.0 or later."*"ask it to fix this for you.") pass "adapter: an installed CLI it refuses as too old still says where it went" ;;
    *) fail "the install note with a refused CLI" "out=$(cat "${WORK}/out")" ;;
  esac
  inst_hooks "$GOOD_SHA"
  serve good.tar.gz

  ah_install "$WITH_RULES" ACTUAL_HOOKS=off
  [ ! -s "${WORK}/out" ] && [ ! -e "${INST}/curl-calls" ] && [ ! -e "${INST_HOME}/.local/bin/actual" ] \
    && pass "adapter with ACTUAL_HOOKS=off: no install, silent" \
    || fail "an install with the hooks off" "out=$(cat "${WORK}/out")"

  serve ""
  ah_install "$WITH_RULES"
  [ "$(out .systemMessage)" = "Actual couldn't install its CLI: the download didn't finish. ${BY_HAND_SAID} Your prompts still reach the agent, so you can also ask it to fix this for you." ] \
    && pass "adapter with rules, install failed: why, how by hand, the off switch, and that the agent can help" \
    || fail "adapter with rules, failed install" "out=$(cat "${WORK}/out")"
  st=$(ah before_tool edit "" "$WITH_RULES")
  [ "$(out .hookSpecificOutput.permissionDecision)" = deny ] \
    && pass "after a failed install, an edit is still denied" \
    || fail "an edit after a failed install" "out=$(cat "${WORK}/out")"
  ah_install "$NO_RULES"
  [ "$(out .systemMessage)" = "Actual couldn't install its CLI: the download didn't finish. Install it with \"brew install actual-software/actual/actual\" or \"npm install -g @actualai/actual\"." ] \
    && pass "adapter without rules, install failed: the user hears why" \
    || fail "adapter without rules, failed install" "out=$(cat "${WORK}/out")"

  ah_install "$WITH_RULES" FAKE_OS=MINGW64_NT-10.0
  case "$(out .systemMessage)" in
    "Actual couldn't install its CLI: it runs only on macOS and Linux. On Windows, run your agent in WSL 2. "*"ACTUAL_HOOKS=off.") pass "adapter with rules, no build here: no promise that the agent can fix it" ;;
    *) fail "adapter with rules, no build" "out=$(cat "${WORK}/out")" ;;
  esac
  ah_install "$NO_RULES" FAKE_OS=MINGW64_NT-10.0
  [ ! -s "${WORK}/out" ] \
    && pass "adapter without rules, no build here: silent" \
    || fail "adapter without rules, no build" "out=$(cat "${WORK}/out")"
  serve good.tar.gz

  # npm that fails: said once, as a command to run for the reason.
  rm -f "${NPM_PREFIX}/bin/actual"
  printf '#!/usr/bin/env bash\n[ "$1" = prefix ] && echo "$FAKE_NPM_PREFIX"\n[ "$1" = install ] && exit 1\nexit 0\n' > "${INST}/fakes/npm-fail"
  mkdir -p "${INST}/npmfail" && cp "${INST}/fakes/"{curl,uname,getconf} "${INST}/npmfail/" && mv "${INST}/fakes/npm-fail" "${INST}/npmfail/npm" && chmod +x "${INST}/npmfail/npm"
  INST_HOME=$(mktemp -d "${INST}/home.XXXXXX")
  out=$(env -u CI -u ACTUAL_CLI_INSTALL HOME="$INST_HOME" PATH="${INST}/npmfail:${NPM_PREFIX}/bin:/usr/bin:/bin" FAKE_NPM_PREFIX="$NPM_PREFIX" FAKE_GLIBC=2.41 \
      bash "${INST}/hooks/install-cli.sh" 2>/dev/null)
  st=$?
  [ "$st" = 1 ] && [ "$out" = "Actual couldn't install its CLI: npm couldn't install it. Run \"npm install -g @actualai/actual\" in your terminal to see why, or install it with \"brew install actual-software/actual/actual\"." ] \
    && pass "npm that fails: exit 1, and the user hears what to run to see why" \
    || fail "a failing npm" "st=$st out=[$out]"

  # An npm that never returns is stopped, with all it started, at the budget.
  sed -i.bak 's/^INSTALL_BUDGET=.*/INSTALL_BUDGET=2/' "${INST}/hooks/install-cli.sh"
  printf '#!/usr/bin/env bash\n[ "$1" = prefix ] && { echo "$FAKE_NPM_PREFIX"; exit 0; }\nsleep 30 & sleep 30\n' > "${INST}/npmfail/npm"
  INST_HOME=$(mktemp -d "${INST}/home.XXXXXX")
  start=$SECONDS
  env -u CI -u ACTUAL_CLI_INSTALL HOME="$INST_HOME" PATH="${INST}/npmfail:${NPM_PREFIX}/bin:/usr/bin:/bin" FAKE_NPM_PREFIX="$NPM_PREFIX" FAKE_GLIBC=2.41 \
    bash "${INST}/hooks/install-cli.sh" >/dev/null 2>&1
  st=$? took=$((SECONDS - start))
  left=$(pgrep -f "^sleep 30$" | grep -c .)
  [ "$st" = 1 ] && [ "$took" -le 4 ] && [ "$left" = 0 ] \
    && pass "an npm that hangs is stopped at the budget, with nothing left running" \
    || fail "a hung npm" "st=$st took=${took}s left=$left"
  inst_hooks "$GOOD_SHA"
  serve good.tar.gz
fi

# The real pin: a hash for each of the four archives, and a budget that leaves
# the CLI's own session start room in Claude Code's SessionStart timeout: its
# update waits up to 22 s, the ADR refresh 1 s and the plugin notice 3 s.
hashes=$(grep -cE "actual-(darwin|linux)-(arm64|x64)\.tar\.gz\) printf '%s' [0-9a-f]{64} ;;" "${HOOKS_DIR}/install-cli.sh")
budget=$(sed -n 's/^INSTALL_BUDGET=//p' "${HOOKS_DIR}/install-cli.sh")
timeout=$(jq '.hooks.SessionStart[0].hooks[0].timeout' "${HOOKS_DIR}/hooks.json")
[ "$hashes" = 4 ] && [ -n "$budget" ] && [ $(( budget + 22 + 1 + 3 + 3 )) -le "$timeout" ] \
  && pass "install-cli.sh pins a hash for each archive, and its budget (${budget}s) fits the SessionStart timeout (${timeout}s)" \
  || fail "install-cli.sh's pin or budget" "hashes=$hashes budget=$budget timeout=$timeout"

# install-cli.sh stands alone, so it keeps its own copy of the folders the
# adapter finds actual in, and of the install commands it names.
by_hand=$(sed -n "s/^BY_HAND='\(.*\)'$/\1/p" "${HOOKS_DIR}/install-cli.sh")
grep -qF 'for dir in "$INSTALL_DIR" /opt/homebrew/bin /usr/local/bin; do' "${HOOKS_DIR}/install-cli.sh" \
  && grep -qF 'for dir in "${HOME:-}/.local/bin" /opt/homebrew/bin /usr/local/bin; do' "${HOOKS_DIR}/actual-hook.sh" \
  && grep -qF 'for dir2 in "${HOME:-}/.local/bin" /opt/homebrew/bin /usr/local/bin; do' "${HOOKS_DIR}/../amp/actual.ts" \
  && [ -n "$by_hand" ] && grep -qF "find the actual CLI. ${by_hand}" "${HOOKS_DIR}/actual-hook.sh" \
  && pass "install-cli.sh skips the folders and names the install commands the adapter does" \
  || fail "install-cli.sh's folders or install commands differ from actual-hook.sh's" "$by_hand"

# Amp users copy amp/actual.ts alone, so it carries the installer.
if node "${HOOKS_DIR}/../amp/embed-installer.mjs" --check 2>"${WORK}/embed"; then
  pass "amp/actual.ts carries the current hooks/install-cli.sh"
else
  fail "amp/actual.ts's copy of the installer" "$(cat "${WORK}/embed")"
fi
# What the Amp adapter does with each answer (Node 24 runs it as it is).
if node "${HOOKS_DIR}/../amp/check-actual.ts" >"${WORK}/amp-test" 2>&1; then
  pass "amp/actual.ts refuses unchecked edits, stays quiet when switched off, and keeps the override from the agent"
else
  fail "amp/actual.ts's tests (needs Node 24 or later)" "$(head -20 "${WORK}/amp-test")"
fi

[ ! -e "${WORK}/net-calls" ] \
  && pass "no hook run reached the network" \
  || fail "a hook run called curl or npm" "$(cat "${WORK}/net-calls")"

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
PostToolUse|Read|Bash|actual-hook.sh after_tool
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
# does apply is narrower: the only process it may spawn is the `actual` CLI,
# for `session summary` (the band and each check's row) and `check-override
# --claude-hook` (the dialog's steps and a typed override). `claude plugin
# validate` reports that it calls $.process.run at all; this pins what it
# runs: one call site, whose argv starts with cliCommand(), which names only
# `actual` or an `actual` in a folder, fed only by cli() calls whose argv
# starts with one of those two commands. Comment lines are stripped first, or
# the file's own prose would count.
MOD_CODE="${WORK}/register.nocomments.js"
grep -vE '^[[:space:]]*(//|\*|/\*)' "${HOOKS_DIR}/register.js" > "$MOD_CODE"
SPAWNS=$(grep -c '\$\.process\.run(' "$MOD_CODE" || true)
ACTUAL_ONLY=$(grep -cF '$.process.run([await cliCommand($), ...argv]' "$MOD_CODE" || true)
NAMES=$(sed -n '/^async function cliCommand/,/^}/p' "$MOD_CODE" | grep -oE "return [^;]*;" | LC_ALL=C sort -u | tr '\n' ' ')
[ "$NAMES" = 'return '"'"'actual'"'"'; return `${dir}/actual`; ' ] || ACTUAL_ONLY="0 (cliCommand returns: ${NAMES})"
CALLS=$(tr '\n' ' ' < "$MOD_CODE" | grep -oE "cli\([[:space:]]*\\\$,[[:space:]]*options,[[:space:]]*\[[^]]*" | sed -E "s/^[^[]*\[[[:space:]]*//" | cut -d, -f1-2 | tr -d ' ' | sort | uniq -c | tr '\n' ' ' | tr -s ' ')
WANT_CALLS=" 2 'check-override','--claude-hook' 1 'session','summary' "
if [ "$SPAWNS" = "1" ] && [ "$ACTUAL_ONLY" = "1" ] && [ "$CALLS" = "$WANT_CALLS" ]; then
  pass "the mod spawns nothing but the actual CLI (session summary, check-override)"
else
  fail "the mod spawns an unexpected process" \
       "process.run sites=$SPAWNS actual-only=$ACTUAL_ONLY cli calls=[$CALLS] want [$WANT_CALLS]"
fi

echo
echo "=== Diagnostics ==="
if bash "${TESTS_DIR}/diagnose.sh"; then
  pass "diagnose.sh hands off to actual doctor"
else
  fail "Diagnostic regression checks"
fi

# The real pin: a release at or above the CLI the adapter says it needs, and
# a hash for each of the four archives.
pin=$(sed -n 's/^CLI_TAG=v//p' "${HOOKS_DIR}/install-cli.sh")
min=$(sed -n 's/.*needs actual CLI \([0-9][0-9.]*\) or later.*/\1/p' "${HOOKS_DIR}/actual-hook.sh" | head -1)
hashes=$(grep -cE "actual-(darwin|linux)-(arm64|x64)\.tar\.gz\) printf '%s' [0-9a-f]{64} ;;" "${HOOKS_DIR}/install-cli.sh")
lowest=$(printf '%s\n%s\n' "$pin" "$min" | sort -V | head -1)
[ -n "$pin" ] && [ -n "$min" ] && [ "$lowest" = "$min" ] && [ "$hashes" = 4 ] \
  && pass "install-cli.sh pins actual ${pin} (needs ${min}) with a hash for each archive" \
  || fail "install-cli.sh's pin" "pin=$pin min=$min hashes=$hashes"

echo
echo "=== Summary ==="
printf '  %s passed, %s failed\n' "$pass_count" "$fail_count"
[ "$fail_count" -eq 0 ]
