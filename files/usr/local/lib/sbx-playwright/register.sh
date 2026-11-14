#!/usr/bin/env bash
# Install hook and startup hook of sbx-kit-playwright. Runs as agent.
# Registers the Playwright MCP server for Claude at the user scope. sbx writes ~/.claude.json new at each create, so
# the entry is made at install time and checked again at each boot. Never fails the boot: each result is one line.
#
# The server starts its own headless Chromium at the first tool call and ends it when the server ends:
#   --isolated   each browser gets a new temporary profile folder in /tmp; the server removes it when the browser ends
#   --sandbox    the sandbox of Chromium stays on
#   --output-dir snapshots go to the VM disk, not into the workspace
set -uo pipefail

name=playwright
bin=/usr/local/bin/playwright-mcp
browsers=/opt/ms-playwright
out=$HOME/.cache/sbx-playwright
config=$HOME/.claude.json
options=(--headless --isolated --browser chromium --sandbox --output-dir "$out")

say() { echo "sbx-playwright: register: $*"; }

register() {
  local claude want have
  claude=$(command -v claude || echo "$HOME/.local/bin/claude")
  if [ ! -x "$claude" ]; then
    say "no claude binary"
    return
  fi
  if [ ! -x "$bin" ]; then
    say "no $bin, the install hook did not run"
    return
  fi
  mkdir -p "$out"

  # The options go in on stdin: jq reads a positional value that starts with "--" as an option of its own.
  want=$(printf '%s\n' "${options[@]}" | jq -cRnS --arg bin "$bin" --arg browsers "$browsers" \
    '{command: $bin, args: [inputs], env: {PLAYWRIGHT_BROWSERS_PATH: $browsers}}')
  have=$(jq -cS --arg name "$name" '.mcpServers[$name] | {command, args, env}' "$config" 2>/dev/null)
  # With no jq in the image both values are empty: the entry is then written new, never taken for right.
  if [ -n "$want" ] && [ "$have" = "$want" ]; then
    say "found the MCP server $name in place"
    return
  fi

  "$claude" mcp remove --scope user "$name" >/dev/null 2>&1
  if "$claude" mcp add --scope user "$name" -e "PLAYWRIGHT_BROWSERS_PATH=$browsers" -- "$bin" "${options[@]}" >/dev/null 2>&1; then
    say "added the MCP server $name"
  else
    say "claude cannot add the MCP server $name"
  fi
}

register
exit 0
