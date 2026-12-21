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
# The switch table, shared with whatever else describes the switches.
switch_table="$(dirname "${BASH_SOURCE[0]:-$0}")/switches.sh"
PLUGIN_SWITCHES=""
OTHER_ACTUAL_NAMES=""
# shellcheck source=switches.sh
[ -f "$switch_table" ] && . "$switch_table"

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
      if [[ $value =~ ^[0-9]+$ ]]; then
        SETTING_EFFECT="$value"
      elif [[ $value =~ $number ]]; then
        # Claude Code reads any number here; Codex only a whole one.
        SETTING_EFFECT="used by Claude Code only"
      else
        SETTING_EFFECT="ignored: accepts a whole number"
      fi
      ;;
    seconds:*)
      # adr_refresh_stamp in hooks/lib/bootstrap.sh reads digits only, on
      # both hosts, and uses the default for anything else.
      if [[ $value =~ ^[0-9]+$ ]]; then
        SETTING_EFFECT="$value"
      else
        SETTING_EFFECT="ignored: accepts whole seconds"
      fi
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

if [ -z "$PLUGIN_SWITCHES" ]; then
  warn "The switch table, $switch_table, is missing, so the plugin's settings can't be listed"
else
switched_off=0
printf "  Switched off, or approving plans for you, in this shell:\n"
while IFS='|' read -r name accepts default row flag what; do
  value="${!name:-}"
  # Claude Code reads a count as a number, so 00, 0.0 or -1 turns briefing off
  # as 0 does.
  shown="$flag"
  if [ "$accepts" = count ] && [[ $value =~ ^(-[0-9]+([.][0-9]+)?|0+([.]0+)?)$ ]]; then
    is_short_setting "$value" && shown="$value"
    value=0
  fi
  if [ "$flag" != "-" ] && [ "$value" = "$flag" ]; then
    case "$flag" in
      on) warn "$name=on turns on: $what" ;;
      off) warn "$name=off turns off: $what" ;;
      *) warn "$name=$shown: $what" ;;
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
    # The effect column mustn't show what the value column hides.
    if [ "$SETTING_EFFECT" = "$value" ]; then SETTING_EFFECT="used (value not shown)"; fi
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

# A number setting that doesn't parse is never used (is_count and is_score
# in hooks/lib/bootstrap.sh, and adr_refresh_stamp there for seconds), so the
# default stays in effect. The value is named only when it is a short word or
# short number-like text, since a setting can hold anything, and a mix of
# letters and digits could be a secret.
while IFS='|' read -r name accepts default row flag what; do
  case "$accepts" in count|seconds|score) ;; *) continue ;; esac
  value="${!name:-}"
  [ -n "$value" ] || continue
  switch_effect "$value" "$accepts" "$default"
  case "$SETTING_EFFECT" in ignored:*) ;; *) continue ;; esac
  if [[ $value =~ ^([A-Za-z]{1,12}|[0-9.,+-]{1,12})$ ]]; then shown="$name=$value"; else shown="$name (value not shown)"; fi
  case "$accepts" in
    count) kind="a whole number" ;;
    seconds) kind="a whole number of seconds" ;;
    *) kind="a number" ;;
  esac
  warn "$shown isn't $kind, so it's ignored and the default stays in effect"
done <<< "$PLUGIN_SWITCHES"

# Names only: ${!ACTUAL_@} expands to the names of the ACTUAL_* variables this
# script inherited. A value could be a token, so none is read here. A name that
# no switch and nothing else uses, and that is a typo or two from a switch, gets
# a note naming that switch. Any other name could be the user's own.
switch_names=" "
while IFS='|' read -r name _; do switch_names="$switch_names$name "; done <<< "$PLUGIN_SWITCHES"
known_names="$switch_names $(printf '%s' "$OTHER_ACTUAL_NAMES" | tr '\n' ' ') "
for name in ${!ACTUAL_@}; do
  case "$name" in ACTUAL_TEST_*|ACTUAL_CLI_TEST_*) continue ;; esac
  case "$known_names" in *" $name "*) continue ;; esac
  suggestion=""
  closest=3
  for known in $switch_names; do
    edit_distance "$name" "$known"
    if [ "$EDIT_DISTANCE" -lt "$closest" ]; then
      closest=$EDIT_DISTANCE
      suggestion=$known
    fi
  done
  if [ -n "$suggestion" ]; then
    warn "$name isn't one of the plugin's switches. Did you mean $suggestion?"
  fi
done
fi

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
info "Review [FAIL] items above for issues to resolve."
info "[WARN] items switch a check off or approve plans for you, or name a setting that is ignored or misspelled; change them only if that isn't what you want."
info "For detailed error help, see references/error-catalog.md"
