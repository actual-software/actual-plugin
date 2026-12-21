#!/usr/bin/env bash
# Usage: bash hooks/tests/diagnose.sh
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/actual-diagnose.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
# Each settings case sets the ACTUAL_* variables it tests, so start from none of
# the caller's.
for var in $(compgen -e); do
  case "$var" in ACTUAL_*) unset "$var" ;; esac
done
export HOME="$WORK" GIT_CONFIG_NOSYSTEM=1
mkdir "$WORK/bin"
cat > "$WORK/bin/actual" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  --version) echo "actual mock" ;;
  auth|status) echo ok ;;
  "config path") echo "warning: mock" >&2; echo "$CONFIG_PATH"; exit "$LOOKUP_STATUS" ;;
  "config show") echo "mock configuration" ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$WORK/bin/actual"
export PATH="$WORK/bin:$PATH"
export CONFIG_PATH="$WORK/config file" LOOKUP_STATUS=0

# Reuse an existing commit for detached HEAD without creating any history.
git clone -q --shared --no-checkout "$ROOT" "$WORK/repo"
git -C "$WORK/repo" checkout -q -B diagnostic-test HEAD
git init -q --bare "$WORK/bare.git"

failures=0
diagnose() {
  output=$(cd "$1" && bash "$ROOT/skills/actual/scripts/diagnose.sh")
}
# Run it in the clone with the variables $@ (NAME=value) set.
diagnose_with() {
  output=$(cd "$WORK/repo" && env "$@" bash "$ROOT/skills/actual/scripts/diagnose.sh")
}
check() {
  if [[ "$output" == *"$2"* && "$output" != *"$3"* ]]; then
    printf '  [PASS] %s\n' "$1"
  else
    printf '  [FAIL] %s\n         expected "%s", excluded "%s"\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

touch "$CONFIG_PATH"
chmod 600 "$CONFIG_PATH"
diagnose "$WORK/repo"
check "existing config" "Config file permissions: 600 (secure)" "using defaults"
check "lookup warning is not the path" "Config path: $CONFIG_PATH" "warning: mock"
check "normal branch" "Branch: diagnostic-test" "detached HEAD"

CONFIG_PATH="$WORK/missing"
diagnose "$WORK/repo"
check "missing config" "Config file does not exist (using defaults)" "Config file exists"

LOOKUP_STATUS=1
diagnose "$WORK/repo"
check "failed lookup" "Config path: (could not determine)" "Config file"
check "failed lookup names the command to run" "Run \`actual config path\` to see why" "Config file"
check "config show still runs" "mock configuration" "using defaults"

git -C "$WORK/repo" checkout -q --detach
diagnose "$WORK/repo"
check "detached HEAD" "Branch: (detached HEAD)" "Branch: diagnostic-test"

diagnose "$WORK/bare.git"
check "bare repository" "Bare git repository" "Inside a git repository"
check "bare repository skips branch" "Diagnostic Complete" "Branch:"
diagnose_with
check "no switches set" "No checks are switched off in this shell" "turns off:"
check "unset switch is its default" "on (default)" "ignored:"

diagnose_with ACTUAL_PLAN_CHECK=off ACTUAL_UNATTENDED=on
check "switched-off check is called out" "[WARN] ACTUAL_PLAN_CHECK=off turns off: the plan check" "No checks are switched off"
check "unattended approval is called out" "[WARN] ACTUAL_UNATTENDED=on turns on:" "No checks are switched off"
before_list=${output%%Plugin switches:*}
if [[ "$before_list" == *"Switched off, or approving plans for you, in this shell:"*"ACTUAL_PLAN_CHECK=off turns off"* && "$output" == *"Plugin switches:"* ]]; then
  printf '  [PASS] %s\n' "switched-off checks come before the full list"
else
  printf '  [FAIL] %s\n' "switched-off checks come before the full list"
  failures=$((failures + 1))
fi

diagnose_with ACTUAL_IMPL_CHECK=ON
check "invalid value is ignored" "ignored: accepts on/off" "ACTUAL_IMPL_CHECK=ON turns"
check "invalid value leaves the check on" "No checks are switched off in this shell" "turns off:"

diagnose_with ACTUAL_RULES_BRIEF=yes ACTUAL_RULES_BRIEF_LIMIT=soon
check "off-only switch names what it accepts" "ignored: accepts off" "turns off: rule briefing"
check "count switch names what it accepts" "ignored: accepts a whole number" "turns off: rule briefing"
check "the table doesn't show a count that doesn't parse" "set (not shown)  ignored: accepts a whole number" "  soon "
check "a count that doesn't parse gets a note naming it" "[WARN] ACTUAL_RULES_BRIEF_LIMIT=soon isn't a whole number, so it's ignored and the default stays in effect" "No such"

# The refresh interval is read as digits only on both hosts, so a fraction or a
# negative is ignored everywhere, not used by Claude Code.
diagnose_with ACTUAL_ADR_REFRESH_EVERY=soon
check "seconds switch names what it accepts" "ignored: accepts whole seconds" "No such"
check "seconds that don't parse get a note naming them" "[WARN] ACTUAL_ADR_REFRESH_EVERY=soon isn't a whole number of seconds, so it's ignored and the default stays in effect" "No such"
diagnose_with ACTUAL_ADR_REFRESH_EVERY=1.5
check "fractional seconds are ignored on both hosts" "[WARN] ACTUAL_ADR_REFRESH_EVERY=1.5 isn't a whole number of seconds" "used by Claude Code only"
diagnose_with ACTUAL_ADR_REFRESH_EVERY=-5
check "negative seconds are ignored on both hosts" "[WARN] ACTUAL_ADR_REFRESH_EVERY=-5 isn't a whole number of seconds" "used by Claude Code only"
diagnose_with ACTUAL_ADR_REFRESH_EVERY=0
check "zero seconds is used and gets no note" "ACTUAL_ADR_REFRESH_EVERY               0 " "isn't a whole number of seconds"

diagnose_with ACTUAL_RULES_BRIEF_LIMIT=ten ACTUAL_RULES_BRIEF_MIN_SCORE=high
check "a briefing limit that doesn't parse gets a note" "[WARN] ACTUAL_RULES_BRIEF_LIMIT=ten isn't a whole number, so it's ignored and the default stays in effect" "No such"
check "a score that doesn't parse gets a note" "[WARN] ACTUAL_RULES_BRIEF_MIN_SCORE=high isn't a number, so it's ignored" "No such"

diagnose_with ACTUAL_RULES_BRIEF_LIMIT=5 ACTUAL_RULES_BRIEF_MIN_SCORE=0.4
check "valid numbers get no note" "Plugin Settings" "isn't a whole number"
check "a valid score gets no note" "Plugin Settings" "isn't a number"
diagnose "$WORK/repo"
check "unset numbers get no note" "Plugin Settings" "so it's ignored and the default"

diagnose_with ACTUAL_RULES_BRIEF_LIMIT=sk-0123456789abcdef
check "a long value that doesn't parse is not named" "[WARN] ACTUAL_RULES_BRIEF_LIMIT (value not shown) isn't a whole number" "sk-0123456789abcdef"

diagnose_with ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS=0
check "a zero briefing budget is called out" "[WARN] ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS=0: characters briefed per session (0 turns briefing off)" "No checks are switched off"
diagnose_with ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS=00
check "a zero briefing budget written 00 is called out" "[WARN] ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS=00:" "No checks are switched off"
diagnose_with ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS=-1
check "a negative briefing budget is called out" "[WARN] ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS=-1:" "No checks are switched off"
diagnose_with ACTUAL_RULES_BRIEF_LIMIT=1.5
check "a decimal count is Claude Code's only" "used by Claude Code only" "ignored: accepts a whole number"

diagnose_with ACTUAL_RULES_BRIEF_LIMIT=12345678901234 ACTUAL_RULES_BRIEF_MIN_SCORE=1234567890.1234567
check "a long count is not shown" "used (value not shown)" "12345678901234"
check "a long score is not shown" "used (value not shown)" "1234567890.1234567"

diagnose_with ACTUAL_HOOKS=$'on\nleak-me' ACTUAL_ADR_REFRESH_EVERY=$'1\nleak-me'
check "a value with a second line is not shown" "set (not shown)" "leak-me"

diagnose_with ACTUAL_UNATENDED=on
check "a misspelled switch gets the nearest name" "[WARN] ACTUAL_UNATENDED isn't one of the plugin's switches. Did you mean ACTUAL_UNATTENDED?" "ACTUAL_UNATENDED=on"
check "a misspelled switch does nothing" "No checks are switched off in this shell" "turns on:"

diagnose_with ACTUAL_UNATENDED=hunter2-secret ACTUAL_PLAN_CHEK=off
check "a misspelled name's value is not shown" "Did you mean ACTUAL_UNATTENDED?" "hunter2-secret"
check "each misspelled name gets its own note" "ACTUAL_PLAN_CHEK isn't one of the plugin's switches. Did you mean ACTUAL_PLAN_CHECK?" "No such"

diagnose_with ACTUAL_SECRET_TOKEN=abc123 ACTUAL_RULES_DIR=/srv/private-rules ACTUAL_TOKEN=tok-xyz
check "an unknown variable's value is not shown" "Plugin Settings" "abc123"
check "a path value is not shown" "set (not shown)" "/srv/private-rules"
check "a CLI variable's value is not shown" "Plugin Settings" "tok-xyz"

diagnose_with ACTUAL_RULES_BRIEF_LIMIT=hunter2
check "a mix of letters and digits is not named" "[WARN] ACTUAL_RULES_BRIEF_LIMIT (value not shown) isn't a whole number" "hunter2"

diagnose_with ACTUAL_UNATENDD=on
check "a name two edits from a switch gets it" "ACTUAL_UNATENDD isn't one of the plugin's switches. Did you mean ACTUAL_UNATTENDED?" "No such"
diagnose_with ACTUAL_UNATT=on
check "a name three or more edits away gets no note" "Plugin Settings" "ACTUAL_UNATT isn't"
check "a variable the CLI reads gets no note" "Plugin Settings" "ACTUAL_TOKEN isn't"
check "a name far from every switch gets no note" "Plugin Settings" "ACTUAL_SECRET_TOKEN isn't"

# Without the switch table the section says so, and the rest still runs.
mkdir -p "$WORK/skill-copy"
cp "$ROOT/skills/actual/scripts/diagnose.sh" "$WORK/skill-copy/"
output=$(cd "$WORK/repo" && bash "$WORK/skill-copy/diagnose.sh")
check "a missing switch table is named" "switches.sh, is missing" "Plugin switches:"
check "a missing switch table doesn't stop the rest" "Diagnostic Complete" "No such"

# A name something else reads gets no note even a typo away from a switch. No
# real name is that close today, so the copy's table adds a switch that is.
{ cat "$ROOT/skills/actual/scripts/switches.sh"
  printf '%s\n' "PLUGIN_SWITCHES=\"\$PLUGIN_SWITCHES
ACTUAL_TOKENS|on-off|off|-|-|a switch one letter from ACTUAL_TOKEN\""
} > "$WORK/skill-copy/switches.sh"
output=$(cd "$WORK/repo" && env ACTUAL_TOKEN=tok-xyz ACTUAL_TOKENZ=on bash "$WORK/skill-copy/diagnose.sh")
check "a name the CLI reads gets no note, even near a switch" "ACTUAL_TOKENZ isn't one of the plugin's switches. Did you mean ACTUAL_TOKENS?" "ACTUAL_TOKEN isn't"

# The same for the CLI's plugin-release override, new in CLI 0.24.0.
{ cat "$ROOT/skills/actual/scripts/switches.sh"
  printf '%s\n' "PLUGIN_SWITCHES=\"\$PLUGIN_SWITCHES
ACTUAL_PLUGIN_RELEASES_URLS|on-off|off|-|-|a switch one letter from ACTUAL_PLUGIN_RELEASES_URL\""
} > "$WORK/skill-copy/switches.sh"
output=$(cd "$WORK/repo" && ACTUAL_PLUGIN_RELEASES_URL=https://example.invalid/releases bash "$WORK/skill-copy/diagnose.sh")
check "the CLI's plugin-release override gets no note" "Plugin Settings" "ACTUAL_PLUGIN_RELEASES_URL isn't"

[ "$failures" -eq 0 ]
