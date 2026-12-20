#!/usr/bin/env bash
# Usage: bash hooks/tests/diagnose.sh
# skills/actual/scripts/diagnose.sh hands off to `actual doctor`, whose checks
# are the CLI's and tested there. This covers the hand-off: a CLI with the
# command runs it, and without one the script says what to install.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/actual-diagnose.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/new" "$WORK/old" "$WORK/none"
cat > "$WORK/new/actual" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  "doctor --help") exit 0 ;;
  doctor) echo "=== doctor ran ===" ;;
  *) exit 1 ;;
esac
MOCK
cat > "$WORK/old/actual" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  --version) echo "actual 0.23.0" ;;
  *) echo "error: unrecognized subcommand" >&2; exit 2 ;;
esac
MOCK
chmod +x "$WORK/new/actual" "$WORK/old/actual"

failures=0
check() {
  local output
  output=$(PATH="$WORK/$2:/usr/bin:/bin" bash "$ROOT/skills/actual/scripts/diagnose.sh")
  if [[ "$output" == *"$3"* ]]; then
    printf '  [PASS] %s\n' "$1"
  else
    printf '  [FAIL] %s\n         expected "%s", got "%s"\n' "$1" "$3" "$output"
    failures=$((failures + 1))
  fi
}
check "a CLI with doctor runs it" new "=== doctor ran ==="
check "an older CLI is named, with how to upgrade" old "This actual CLI (actual 0.23.0) has no doctor command. Upgrade it"
check "no CLI says how to install it" none "actual is not on the PATH. Install it"
[ "$failures" -eq 0 ]
