#!/usr/bin/env bash
# diagnose.sh - Comprehensive environment diagnostic for the actual CLI.
# Read-only: never modifies files, config, or state.
# Never prints secrets: only prints "set" or "not set" for sensitive values.
# Portable: works on macOS and Linux (requires only bash, which, command).
# Exit 0 on diagnostic findings; exit 1 only on script errors.

set -euo pipefail

# --- Helpers ---

pass() { printf "  [PASS] %s\n" "$1"; }
fail() { printf "  [FAIL] %s\n" "$1"; }
info() { printf "  [INFO] %s\n" "$1"; }
warn() { printf "  [WARN] %s\n" "$1"; }
section() { printf "\n=== %s ===\n" "$1"; }

check_binary() {
  local name="$1"
  local path
  if path=$(command -v "$name" 2>/dev/null); then
    pass "$name found at $path"
    return 0
  else
    fail "$name not found in PATH"
    return 1
  fi
}

check_env_var() {
  local var_name="$1"
  local value="${!var_name:-}"
  if [ -n "$value" ]; then
    pass "$var_name is set"
  else
    fail "$var_name is not set"
  fi
}

# --- Section 1: actual CLI ---

section "actual CLI"

if check_binary "actual"; then
  version_output=$(actual --version 2>&1) || version_output="(could not get version)"
  info "Version: $version_output"
else
  fail "actual CLI is not installed. Remaining checks may be limited."
fi

# --- Section 2: Runner Binaries ---

section "Runner Binaries"

check_binary "claude"  || true
check_binary "codex"   || true
check_binary "agent"   || true

# --- Section 3: Authentication ---

section "Authentication"

if command -v actual >/dev/null 2>&1; then
  auth_output=$(actual auth 2>&1) || true
  # Print each line as info
  while IFS= read -r line; do
    [ -n "$line" ] && info "$line"
  done <<< "$auth_output"
else
  info "Skipping auth check (actual CLI not found)"
fi

# --- Section 4: Environment Variables ---

section "Environment Variables"

check_env_var "ANTHROPIC_API_KEY"
check_env_var "OPENAI_API_KEY"
check_env_var "CURSOR_API_KEY"
check_env_var "ACTUAL_CONFIG"
check_env_var "ACTUAL_CONFIG_DIR"
check_env_var "ACTUAL_AUTH_URL"
check_env_var "ACTUAL_API_URL"

# --- Section 5: Plugin Settings ---
#
# The plugin's ACTUAL_* switches as this shell sees them, and what each value
# does. The hooks read the same variables from the agent's environment, which
# is this shell's when the agent runs this script. In Claude Code, a switch that
# isn't set here follows its /plugin row, if it has one; Claude Code hands those
# rows to the hooks alone, so this script can't see them and never guesses.
#
# One line per switch: name|accepts|default|/plugin row|value that turns a check
# off or approves for the user (- for none)|what it controls. accepts is on-off, off (only
# "off" does anything; "on" is the same as unset), count (whole number), score
# (decimal number) or path. Keep it in step with hooks/lib/bootstrap.sh,
# hooks/rules-brief.sh and hooks/register.js, which read these variables.
PLUGIN_SWITCHES='ACTUAL_HOOKS|on-off|on|allHooks|off|all of the plugin'"'"'s hooks, both checks included
ACTUAL_PLAN_GATE|off|on|-|off|all of the plugin'"'"'s hooks (old name for ACTUAL_HOOKS)
ACTUAL_PLAN_CHECK|on-off|on|planCheck|off|the plan check
ACTUAL_IMPL_CHECK|on-off|on|implCheck|off|the check of each turn'"'"'s changes
ACTUAL_UNATTENDED|on-off|off|unattended|on|approving plans for an agent nobody is watching
ACTUAL_RULES_BRIEF|off|on|-|off|rule briefing on reads and writes
ACTUAL_RULES_BRIEF_READS|on-off|on|briefReads|off|rule briefing on file reads
ACTUAL_RULES_BRIEF_WRITES|on-off|on|briefWrites|off|rule briefing on file writes
ACTUAL_OVERRIDE_DIALOG|on-off|on|overrideDialog|-|asking you how to handle a denial
ACTUAL_CODEX_PICKER|off|on|-|-|Codex only: a denial'"'"'s choices shown as a picker
ACTUAL_GATE_RANK|off|on|-|-|ranking the rules before each check'"'"'s judge
ACTUAL_PRINT_MODE|on-off|auto|-|-|treating the session as claude -p at the end of a turn
ACTUAL_ADR_REFRESH|off|on|-|-|refreshing the rule files before checks and briefing
ACTUAL_ADR_REFRESH_EVERY|count|300|-|-|seconds between refreshes on tool calls
ACTUAL_RULES_BRIEF_NOTICE|off|on|-|-|Codex only: the line that says what a brief carried
ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS|count|48000|maxSessionChars|0|characters briefed per session (0 turns briefing off)
ACTUAL_RULES_BRIEF_LIMIT|count|CLI default|limit|-|decisions per brief
ACTUAL_RULES_BRIEF_RULES_PER_DECISION|count|CLI default|rulesPerDecision|-|rules per decision in a brief
ACTUAL_RULES_BRIEF_MAX_CHARS|count|CLI default|maxChars|-|characters per brief
ACTUAL_RULES_BRIEF_MIN_SCORE|score|repository default|minScore|-|lowest rule score a brief keeps
ACTUAL_RULES_DIR|path|.actual/rules|-|-|the rules directory the checks and briefing read'

# Other ACTUAL_* names that aren't unknown: the CLI's own variables, and ones the
# hooks and the CLI set for themselves or for tests. ACTUAL_TEST_* and
# ACTUAL_CLI_TEST_* are tests' too.
KNOWN_OTHER_NAMES=' ACTUAL_CONFIG ACTUAL_CONFIG_DIR ACTUAL_AUTH_URL ACTUAL_API_URL
ACTUAL_TOKEN ACTUAL_OAUTH_CLIENT_ID ACTUAL_OAUTH_SCOPES ACTUAL_NO_TELEMETRY
ACTUAL_NO_UPDATE_CHECK ACTUAL_UPDATE_REGISTRY_URL ACTUAL_OTLP_FILE
ACTUAL_OTLP_LOGS_ENDPOINT ACTUAL_SEMGREP_CORE_PATH ACTUAL_SERVICE_ACCOUNT_ID
ACTUAL_SERVICE_ACCOUNT_KEY ACTUAL_SERVICE_ACCOUNT_KEY_FILE ACTUAL_SERVICE_ACCOUNT_KID
ACTUAL_ENFORCEMENT_LOG ACTUAL_TELEMETRY_DEBUG ACTUAL_TELEMETRY_DEBUG_ID
ACTUAL_PROMPT_RANK ACTUAL_PLAN_CHECK_MAX_ROUNDS ACTUAL_IMPL_CHECK_MAX_ROUNDS
ACTUAL_HOOK_DEBUG ACTUAL_TURN_START_LOG ACTUAL_CLI_SUBPROCESS ACTUAL_SKILL_MOD_SESSION
ACTUAL_HOOK_HOST ACTUAL_HOOK_CACHE_DIR ACTUAL_HOOK_PROC_DIR ACTUAL_PLUGIN_VERSION
ACTUAL_CODEX_PLUGIN ACTUAL_RELEASE_BUILD '

# Whether value $1 is safe to print: on, off, true, false, yes or no in any case,
# or a short number. Anything else could be a path or a token.
is_short_setting() {
  local number='^-?[0-9]{1,9}([.][0-9]{1,6})?$'
  case "$1" in
    [Oo][Nn]|[Oo][Ff][Ff]|[Tt][Rr][Uu][Ee]|[Ff][Aa][Ll][Ss][Ee]|[Yy][Ee][Ss]|[Nn][Oo]) return 0 ;;
  esac
  [[ $1 =~ $number ]]
}

# What value $1 does for a switch that accepts $2 with default $3, in SETTING_EFFECT.
switch_effect() {
  local value="$1" accepts="$2" default="$3" number='^-?[0-9]+([.][0-9]+)?$'
  if [ -z "$value" ]; then
    case "$default" in
      *default) SETTING_EFFECT="$default" ;;
      *) SETTING_EFFECT="$default (default)" ;;
    esac
    return 0
  fi
  case "$accepts:$value" in
    on-off:on|on-off:off|off:off) SETTING_EFFECT="$value" ;;
    off:on) SETTING_EFFECT="on (same as not set)" ;;
    on-off:*) SETTING_EFFECT="ignored: accepts on/off" ;;
    off:*) SETTING_EFFECT="ignored: accepts off" ;;
    count:*)
      case "$value" in
        *[!0-9]*) SETTING_EFFECT="ignored: accepts a whole number" ;;
        *) SETTING_EFFECT="$value" ;;
      esac
      ;;
    score:*)
      if [[ $value =~ $number ]]; then
        SETTING_EFFECT="$value"
      else
        SETTING_EFFECT="ignored: accepts a number"
      fi
      ;;
    *) SETTING_EFFECT="used instead of $default" ;;
  esac
}

# Edit distance between $1 and $2, in EDIT_DISTANCE; 3 or more counts as 3.
edit_distance() {
  local a="$1" b="$2" i j cost best step
  local -a row next
  if [ $(( ${#a} - ${#b} )) -gt 2 ] || [ $(( ${#b} - ${#a} )) -gt 2 ]; then
    EDIT_DISTANCE=3
    return 0
  fi
  for ((j = 0; j <= ${#b}; j++)); do row[j]=$j; done
  for ((i = 1; i <= ${#a}; i++)); do
    next=("$i")
    for ((j = 1; j <= ${#b}; j++)); do
      cost=1
      if [ "${a:i-1:1}" = "${b:j-1:1}" ]; then cost=0; fi
      best=$((row[j - 1] + cost))
      step=$((row[j] + 1))
      if [ "$step" -lt "$best" ]; then best=$step; fi
      step=$((next[j - 1] + 1))
      if [ "$step" -lt "$best" ]; then best=$step; fi
      next[j]=$best
    done
    row=("${next[@]}")
  done
  EDIT_DISTANCE=${row[${#b}]}
  if [ "$EDIT_DISTANCE" -gt 3 ]; then EDIT_DISTANCE=3; fi
}

section "Plugin Settings"

switch_names=" "
switched_off=0
printf "  Checks switched off in this shell:\n"
while IFS='|' read -r name accepts default row flag what; do
  switch_names="$switch_names$name "
  value="${!name:-}"
  if [ "$flag" != "-" ] && [ "$value" = "$flag" ]; then
    case "$flag" in
      on) warn "$name=on turns on: $what" ;;
      off) warn "$name=off turns off: $what" ;;
      *) warn "$name=$flag: $what" ;;
    esac
    switched_off=$((switched_off + 1))
  fi
done <<< "$PLUGIN_SWITCHES"
if [ "$switched_off" -eq 0 ]; then
  pass "No checks are switched off in this shell, and nothing approves plans for you"
  info "(A /plugin row can still do either; see below.)"
fi

printf "\n  Plugin switches:\n"
while IFS='|' read -r name accepts default row flag what; do
  value="${!name:-}"
  switch_effect "$value" "$accepts" "$default"
  if [ -z "$value" ]; then
    shown="not set"
  elif [ "$accepts" != "path" ] && is_short_setting "$value"; then
    shown="$value"
  else
    shown="set (not shown)"
  fi
  # Unset, or a value the plugin ignores, leaves the /plugin row in charge.
  case "$SETTING_EFFECT" in
    *default*|ignored:*)
      if [ "$row" != "-" ]; then what="$what; the /plugin row $row can change this"; fi
      ;;
  esac
  printf "  [INFO] %-38s %-16s %-32s %s\n" "$name" "$shown" "$SETTING_EFFECT" "$what"
done <<< "$PLUGIN_SWITCHES"
info "A /plugin row is set in Claude Code and isn't visible to this script."
info "A variable set in this shell wins over its row; Codex has no rows."

# Names only: ${!ACTUAL_@} expands to the names of the ACTUAL_* variables, which
# in this script are the ones it inherited. A value could be a token, so it is
# never read here.
unknown=0
for name in ${!ACTUAL_@}; do
  case "$name" in ACTUAL_TEST_*|ACTUAL_CLI_TEST_*) continue ;; esac
  case "$switch_names$KNOWN_OTHER_NAMES" in *[[:space:]]"$name"[[:space:]]*) continue ;; esac
  if [ "$unknown" -eq 0 ]; then printf "\n  Unknown ACTUAL_ names in this shell:\n"; fi
  unknown=$((unknown + 1))
  suggestion=""
  closest=3
  for known in $switch_names $KNOWN_OTHER_NAMES; do
    edit_distance "$name" "$known"
    if [ "$EDIT_DISTANCE" -lt "$closest" ]; then
      closest=$EDIT_DISTANCE
      suggestion=$known
    fi
  done
  if [ -n "$suggestion" ]; then
    warn "$name isn't a setting this script knows the plugin or the CLI to read. Did you mean $suggestion?"
  else
    warn "$name isn't a setting this script knows the plugin or the CLI to read"
  fi
done

# --- Section 6: Configuration ---

section "Configuration"

check_config_file() {
  local config_path
  if ! config_path=$(actual config path 2>/dev/null); then
    info "Config path: (could not determine)"
    info "Run \`actual config path\` to see why"
    return 0
  fi
  info "Config path: $config_path"

  if [ -f "$config_path" ]; then
    pass "Config file exists"
    # Check permissions (Unix only)
    if command -v stat >/dev/null 2>&1; then
      if [[ "$OSTYPE" == darwin* ]]; then
        perms=$(stat -f "%Lp" "$config_path" 2>/dev/null) || perms="unknown"
      else
        perms=$(stat -c "%a" "$config_path" 2>/dev/null) || perms="unknown"
      fi
      if [ "$perms" = "600" ]; then
        pass "Config file permissions: $perms (secure)"
      else
        info "Config file permissions: $perms (expected 600 for files with API keys)"
      fi
    fi
  else
    info "Config file does not exist (using defaults)"
  fi
}

if command -v actual >/dev/null 2>&1; then
  check_config_file

  # Show config (non-sensitive fields only)
  config_output=$(actual config show 2>&1) || config_output="(could not read config)"
  while IFS= read -r line; do
    # Skip lines that look like they contain API key values
    case "$line" in
      *api_key*:*sk-*|*api_key*:*key-*)
        # Redact actual key values but show the field exists
        field=$(echo "$line" | cut -d: -f1)
        info "$field: [REDACTED]"
        ;;
      *)
        [ -n "$line" ] && info "$line"
        ;;
    esac
  done <<< "$config_output"
else
  info "Skipping config check (actual CLI not found)"
fi

# --- Section 7: Output Files ---

section "Output Files"

check_output_file() {
  local file="$1"
  local format="$2"
  if [ -f "$file" ]; then
    pass "$file exists ($format format)"
    # Check for managed section markers
    if grep -q "managed:actual-start" "$file" 2>/dev/null; then
      pass "$file has managed section markers"
      # Extract last-synced timestamp if present
      synced=$(grep -o 'last-synced: [^-]*[^ ]*' "$file" 2>/dev/null | head -1) || true
      [ -n "$synced" ] && info "$synced"
      # Extract version if present
      ver=$(grep -o 'version: [0-9]*' "$file" 2>/dev/null | head -1) || true
      [ -n "$ver" ] && info "$ver"
    else
      info "$file exists but has no managed section markers"
    fi
  else
    info "$file does not exist"
  fi
}

check_output_file "CLAUDE.md" "claude-md"
check_output_file "AGENTS.md" "agents-md"
check_output_file ".cursor/rules/actual-policies.mdc" "cursor-rules"

# --- Section 8: Git Repository ---

section "Git Repository"

if command -v git >/dev/null 2>&1 && [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; then
  pass "Inside a git repository"
  branch=$(git branch --show-current 2>/dev/null) || branch=""
  info "Branch: ${branch:-(detached HEAD)}"
  remote=$(git remote get-url origin 2>/dev/null) || remote="(no origin remote)"
  info "Origin: $remote"
elif [ "$(git rev-parse --is-bare-repository 2>/dev/null)" = true ]; then
  info "Bare git repository (no working tree)"
else
  info "Not inside a git repository (analysis caching will be disabled)"
fi

# --- Section 9: Status ---

section "Status"

if command -v actual >/dev/null 2>&1; then
  status_output=$(actual status 2>&1) || true
  while IFS= read -r line; do
    [ -n "$line" ] && info "$line"
  done <<< "$status_output"
else
  info "Skipping status check (actual CLI not found)"
fi

# --- Summary ---

section "Diagnostic Complete"
info "Review [FAIL] and [WARN] items above for issues to resolve."
info "For detailed error help, see references/error-catalog.md"
