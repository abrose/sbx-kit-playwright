#!/usr/bin/env bash
# Part of the check, runs in the VM as agent, in the workspace: kills the server and its browser in the middle of a
# run, as a stop of the sandbox with an open page does. Prints the profile folder that the browser leaves in /tmp.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
python3 -m http.server 8099 --bind 127.0.0.1 --directory "$here/site" >/dev/null 2>&1 &
site=$!
sleep 1
bash "$here/mcp-nav.sh" http://localhost:8099/ https://example.com/ https://www.wikipedia.org/ https://example.com/ \
  >/dev/null 2>&1 &
for _ in $(seq 80); do
  pgrep -f '^/opt/ms-playwright' >/dev/null && break
  sleep 0.25
done
profile=$(pgrep -a -f '^/opt/ms-playwright' | sed -n 's/.*--user-data-dir=\([^ ]*\).*/\1/p' | head -1)
pkill -9 -f '/usr/local/bin/playwright-mcp --headless'
pkill -9 -f '^/opt/ms-playwright'
kill "$site"
sleep 1
echo "$profile"
