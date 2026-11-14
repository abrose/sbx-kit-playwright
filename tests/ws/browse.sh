#!/usr/bin/env bash
# Part of the check, runs in the VM as agent, in the workspace: serves tests/ws/site on the loopback, drives the
# browser through mcp-nav.sh, and leaves the results in /tmp/sbx-playwright-check for the assertions.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=/tmp/sbx-playwright-check
rm -rf "$out"
mkdir -p "$out"

listeners() { ss -ltnH | awk '{print $4}' | sort; }

listeners >"$out/listen-before.txt"
python3 -m http.server 8099 --bind 127.0.0.1 --directory "$here/site" >/dev/null 2>&1 &
site=$!
for _ in $(seq 20); do
  curl -fsS -o /dev/null http://127.0.0.1:8099/ && break
  sleep 0.5
done

bash "$here/mcp-nav.sh" http://localhost:8099/ https://example.com/ https://www.wikipedia.org/ >"$out/nav.txt" 2>&1

bash "$here/mcp-nav.sh" http://localhost:8099/ >"$out/two-a.txt" 2>&1 &
first=$!
bash "$here/mcp-nav.sh" http://localhost:8099/ >"$out/two-b.txt" 2>&1
wait "$first"

kill "$site"
wait "$site" 2>/dev/null
sleep 1
pgrep -a -f '^/opt/ms-playwright' >"$out/left.txt"
listeners >"$out/listen-after.txt"
cat "$out/nav.txt"
