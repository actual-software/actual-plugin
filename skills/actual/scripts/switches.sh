# shellcheck shell=bash
# shellcheck disable=SC2034 # read by the scripts that source this file
# switches.sh - the plugin's ACTUAL_* switches, as data.
#
# One table, sourced by diagnose.sh, so every script that describes the
# switches agrees as switches are added. It defines variables only and runs
# nothing, so a hook can source it too. The names don't start with ACTUAL_, so
# they never show up among a shell's ACTUAL_* settings.
#
# One line per switch: name|accepts|default|/plugin row|value that turns a check
# off or approves for the user (- for none)|what it controls. accepts is on-off, off (only
# "off" does anything; "on" is the same as unset), count (whole number), seconds
# (whole number that both hosts read as digits only), score (decimal number) or
# path. Keep it in step with hooks/lib/bootstrap.sh,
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
ACTUAL_ADR_REFRESH_EVERY|seconds|300|-|-|seconds between refreshes on tool calls
ACTUAL_RULES_BRIEF_NOTICE|off|on|-|-|Codex only: the line that says what a brief carried
ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS|count|48000|maxSessionChars|0|characters briefed per session (0 turns briefing off)
ACTUAL_RULES_BRIEF_LIMIT|count|CLI default|limit|-|decisions per brief
ACTUAL_RULES_BRIEF_RULES_PER_DECISION|count|CLI default|rulesPerDecision|-|rules per decision in a brief
ACTUAL_RULES_BRIEF_MAX_CHARS|count|CLI default|maxChars|-|characters per brief
ACTUAL_RULES_BRIEF_MIN_SCORE|score|repository default|minScore|-|lowest rule score a brief keeps
ACTUAL_RULES_DIR|path|.actual/rules|-|-|the rules directory the checks and briefing read'

# The other ACTUAL_* names something reads: the CLI's own variables, and ones
# the hooks and the CLI set for themselves. None of them is a misspelled switch,
# so diagnose.sh never suggests a switch for one. Some hold secrets, such as
# ACTUAL_TOKEN; only their names are listed here. ACTUAL_TEST_* and
# ACTUAL_CLI_TEST_* names are tests' and are skipped by prefix.
OTHER_ACTUAL_NAMES='ACTUAL_API_URL ACTUAL_AUTH_URL ACTUAL_CLI_SUBPROCESS
ACTUAL_CODEX_PLUGIN ACTUAL_CONFIG ACTUAL_CONFIG_DIR ACTUAL_ENFORCEMENT_LOG
ACTUAL_HOOK_CACHE_DIR ACTUAL_HOOK_DEBUG ACTUAL_HOOK_HOST ACTUAL_HOOK_PROC_DIR
ACTUAL_IMPL_CHECK_MAX_ROUNDS ACTUAL_NO_TELEMETRY ACTUAL_NO_UPDATE_CHECK
ACTUAL_OAUTH_CLIENT_ID ACTUAL_OAUTH_SCOPES ACTUAL_OTLP_FILE
ACTUAL_OTLP_LOGS_ENDPOINT ACTUAL_PLAN_CHECK_MAX_ROUNDS ACTUAL_PLUGIN_RELEASES_URL
ACTUAL_PLUGIN_VERSION
ACTUAL_PROMPT_RANK ACTUAL_RELEASE_BUILD ACTUAL_SEMGREP_CORE_PATH
ACTUAL_SERVICE_ACCOUNT_ID ACTUAL_SERVICE_ACCOUNT_KEY
ACTUAL_SERVICE_ACCOUNT_KEY_FILE ACTUAL_SERVICE_ACCOUNT_KID
ACTUAL_SKILL_MOD_SESSION ACTUAL_TELEMETRY_DEBUG ACTUAL_TELEMETRY_DEBUG_ID
ACTUAL_TOKEN ACTUAL_TURN_START_LOG ACTUAL_UPDATE_REGISTRY_URL'
