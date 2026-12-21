#!/usr/bin/env bash
# diagnose.sh - the environment check, which the actual CLI runs as
# `actual doctor`. Read-only, and it never prints a secret. Kept so the skill's
# instructions and older links still work. Without a CLI that has the command,
# it says what to install, which is the first thing to fix.
if command -v actual >/dev/null 2>&1 && actual doctor --help >/dev/null 2>&1; then
  exec actual doctor
fi
printf '\n=== actual CLI ===\n'
if command -v actual >/dev/null 2>&1; then
  printf '  [FAIL] This actual CLI (%s) has no doctor command. Upgrade it to 0.26.0 or later: brew upgrade actual-software/actual/actual, or npm install -g @actualai/actual@latest.\n' "$(actual --version 2>&1 | head -1)"
else
  printf '  [FAIL] actual is not on the PATH. Install it: brew install actual-software/actual/actual, or npm install -g @actualai/actual.\n'
fi
