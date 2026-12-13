#!/usr/bin/env bash
# Usage: bash hooks/tests/diagnose.sh
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/actual-diagnose.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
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
[ "$failures" -eq 0 ]
