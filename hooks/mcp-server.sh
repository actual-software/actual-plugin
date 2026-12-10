#!/usr/bin/env bash
# mcp-server.sh - the plugin's MCP server (.mcp.json): runs `actual mcp`, the
# CLI's read-only checks over stdio (impl_check, plan_check, rules_list,
# adr_list, stats), when the user turned it on.
#
# Off by default: ACTUAL_MCP=on or the `mcpServer` row under /plugin turns it
# on (see mcp_server_on), and ACTUAL_MCP=off wins over the row. Off, it says so
# on stderr and exits, so Claude Code lists the server as not running and the
# agent sees no tools. A CLI too old for `actual mcp`, or no CLI at all, is
# reported the same way. Inside a model call the CLI made
# (inside_actual_subprocess) it never starts.
#
# It is not a hook, but it lives with them so it shares lib/bootstrap.sh.
set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

if inside_actual_subprocess; then
  exit 0
fi
if ! mcp_server_on; then
  echo "actual: the MCP server is off. Turn on the mcpServer row under /plugin, or set ACTUAL_MCP=on." >&2
  exit 0
fi
if ! have_actual; then
  echo "actual: the MCP server needs the actual CLI on PATH. See https://docs.actual.ai/cli/install" >&2
  exit 1
fi
if ! actual mcp --help >/dev/null 2>&1; then
  echo "actual: this actual CLI ($(cli_version 2>/dev/null || echo unknown version)) has no \`actual mcp\`. Run \`actual self-update\`." >&2
  exit 1
fi
exec actual mcp
