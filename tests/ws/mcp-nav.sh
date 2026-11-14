#!/usr/bin/env bash
# Part of the check, runs in the VM as agent: a small MCP client for the Playwright server.
#   mcp-nav.sh <url>...
# Starts the server that Claude has registered, over stdio, and sends one browser_navigate for each URL. Prints for
# each URL one line
# "<url> | <what the server says about the page>", then "browser flags: <command line of the browser>" and
# "server ended: yes|no".
set -uo pipefail

# The server command is the one that Claude has: the env, the command and the options of the user-scope entry.
mapfile -t server < <(jq -r '.mcpServers.playwright |
  ((.env // {}) | to_entries[] | "\(.key)=\(.value)"), .command, .args[]' "$HOME/.claude.json" 2>/dev/null)
if [ "${#server[@]}" -eq 0 ]; then
  echo "no MCP server playwright in ~/.claude.json"
  exit 1
fi
server=(env "${server[@]}")

coproc SERVER { "${server[@]}" 2>/dev/null; }
to=${SERVER[1]}
from=${SERVER[0]}
pid=$SERVER_PID

request() { printf '%s\n' "$1" >&"$to"; }

# answer <id>: the response line with this id; the server's other lines are skipped
answer() {
  local line
  while IFS= read -r -t 90 line <&"$from"; do
    if [ "$(jq -r '.id // empty' <<<"$line" 2>/dev/null)" = "$1" ]; then
      printf '%s\n' "$line"
      return 0
    fi
  done
  return 1
}

request '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"check","version":"0"}}}'
if ! answer 1 >/dev/null; then
  echo "the server does not answer the initialize request"
  exit 1
fi
request '{"jsonrpc":"2.0","method":"notifications/initialized"}'

id=1
flags=
for url in "$@"; do
  id=$((id + 1))
  request "$(jq -cn --argjson id "$id" --arg url "$url" \
    '{jsonrpc: "2.0", id: $id, method: "tools/call", params: {name: "browser_navigate", arguments: {url: $url}}}')"
  if text=$(answer "$id"); then
    summary=$(jq -r '.result.content[0].text // .error.message // "no text"' <<<"$text" |
      grep -E 'Page Title:|HTTP status:|ERR_|Error' | sed 's/^- //' | tr '\n' ' ')
  else
    summary="no answer in 90 s"
  fi
  echo "$url | $summary"
  if [ -z "$flags" ]; then
    flags=$(pgrep -a -P "$pid" -f /opt/ms-playwright | head -1 | cut -d' ' -f2-)
    [ -n "$flags" ] || flags=$(pgrep -a -f '^/opt/ms-playwright' | head -1 | cut -d' ' -f2-)
  fi
done
echo "browser flags: $flags"

# The server ends when its input closes, and takes its browser with it.
exec {to}>&-
ended=no
for _ in $(seq 40); do
  if ! kill -0 "$pid" 2>/dev/null; then
    ended=yes
    break
  fi
  sleep 0.5
done
echo "server ended: $ended"
