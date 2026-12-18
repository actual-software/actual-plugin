#!/usr/bin/env bash
# mcp-server.sh - the plugin's MCP server (.mcp.json): runs `actual mcp`, the
# CLI's read-only checks over stdio (impl_check, plan_check, rules_list,
# adr_list, stats), when the user turned it on.
#
# Off by default: ACTUAL_MCP=on or the `mcpServer` row under /plugin turns it
# on (see mcp_server_on), and ACTUAL_MCP=off wins over the row. Claude Code
# gives an MCP server none of the CLAUDE_PLUGIN_OPTION_* variables it gives
# hooks, so .mcp.json passes the row in as CLAUDE_PLUGIN_OPTION_MCPSERVER with
# ${user_config.mcpServer}. Off, it says so on stderr and serves no tools
# (serve_off), so the agent sees none and /mcp shows no failure. A CLI too old
# for `actual mcp`, or no CLI at all, fails with what to do. Inside a model
# call the CLI made (inside_actual_subprocess) it never starts.
#
# It is not a hook, but it lives with them so it shares lib/bootstrap.sh.
set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

if inside_actual_subprocess; then
  exit 0
fi
OFF_NOTICE="actual: the MCP server is off. Turn on the mcpServer row under /plugin, or set ACTUAL_MCP=on."

# Off, answer MCP with no tools instead of exiting: a server that exits is
# "Failed to connect" in /mcp and `claude mcp list`, which every user who never
# turned it on would see. This one connects, offers nothing, and its
# instructions say how to turn it on. It echoes each request's id and the
# client's protocolVersion as they came (json_member_value returns raw JSON),
# ignores notifications (no id), and answers any other method with an error.
serve_off() {
  local line id method params version notice
  notice=$(json_escape "$OFF_NOTICE")
  while IFS= read -r line || [ -n "$line" ]; do
    id=$(json_member_value "$line" id) || continue
    method=$(json_member_value "$line" method) || method=
    case "$method" in
      '"initialize"')
        params=$(json_member_value "$line" params) || params='{}'
        version=$(json_member_value "$params" protocolVersion) || version='"2025-06-18"'
        printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":%s,"capabilities":{"tools":{}},"serverInfo":{"name":"actual","version":"off"},"instructions":"%s"}}\n' "$id" "$version" "$notice"
        ;;
      '"tools/list"') printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[]}}\n' "$id" ;;
      '"ping"') printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "$id" ;;
      *) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"%s"}}\n' "$id" "$notice" ;;
    esac
  done
}

if ! mcp_server_on; then
  echo "$OFF_NOTICE" >&2
  serve_off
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
