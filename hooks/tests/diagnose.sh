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

git -C "$WORK/repo" remote set-url origin "https://x-access-token:ghp_FAKE123@github.com/acme/app.git"
diagnose "$WORK/repo"
check "a token in the origin URL is hidden" "Origin: https://***@github.com/acme/app.git" "ghp_FAKE123"
git -C "$WORK/repo" remote set-url origin "https://user:p@ss@example.com:8443/acme/app.git"
diagnose "$WORK/repo"
check "a password with @ in the origin URL is hidden" "Origin: https://***@example.com:8443/acme/app.git" "p@ss"
git -C "$WORK/repo" remote set-url origin "git@example.com:acme/app.git"
diagnose "$WORK/repo"
check "an SSH origin prints as is" "Origin: git@example.com:acme/app.git" "***"
git -C "$WORK/repo" remote set-url origin "https://github.com/acme/app.git"
diagnose "$WORK/repo"
check "an origin URL without credentials prints as is" "Origin: https://github.com/acme/app.git" "***"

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

diagnose_with ACTUAL_RULES_BRIEF=yes ACTUAL_ADR_REFRESH_EVERY=soon
check "off-only switch names what it accepts" "ignored: accepts off" "turns off: rule briefing"
check "count switch names what it accepts" "ignored: accepts a whole number" "soon"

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
check "an unknown name is not listed" "Plugin Settings" "ACTUAL_UNATENDED"
check "a misspelled switch does nothing" "No checks are switched off in this shell" "turns on:"

diagnose_with ACTUAL_SECRET_TOKEN=abc123 ACTUAL_RULES_DIR=/srv/private-rules ACTUAL_TOKEN=tok-xyz
check "an unknown variable's value is not shown" "Plugin Settings" "abc123"
check "a path value is not shown" "set (not shown)" "/srv/private-rules"
check "a CLI variable's value is not shown" "Plugin Settings" "tok-xyz"

[ "$failures" -eq 0 ]
