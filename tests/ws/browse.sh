#!/usr/bin/env bash
# Part of the check, runs in the VM as agent, in the workspace: serves tests/ws/site on the loopback, drives the
# browser through mcp-nav.sh, and leaves the results in /tmp/sbx-playwright-check for the assertions.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=/tmp/sbx-playwright-check
shots=$HOME/.cache/sbx-playwright
rm -rf "$out"
mkdir -p "$out"

listeners() { ss -ltnH | awk '{print $4}' | sort; }

python3 -m http.server 8099 --bind 127.0.0.1 --directory "$here/site" >/dev/null 2>&1 &
site=$!
# A page with a certificate that no authority signed: the browser must refuse it.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$out/self.key" -out "$out/self.pem" -subj /CN=localhost -days 1 \
  2>/dev/null
openssl s_server -accept 127.0.0.1:8443 -cert "$out/self.pem" -key "$out/self.key" -www >/dev/null 2>&1 &
selfsigned=$!
for _ in $(seq 20); do
  curl -fsS -o /dev/null http://127.0.0.1:8099/ && curl -fsSk -o /dev/null https://127.0.0.1:8443/ && break
  sleep 0.5
done

listeners >"$out/listen-before.txt"
touch "$out/stamp"

MCP_NAV_DURING="bash $here/during.sh $out" bash "$here/mcp-nav.sh" --shot \
  http://localhost:8099/ https://example.com/ https://www.wikipedia.org/ >"$out/nav.txt" 2>&1
bash "$here/mcp-nav.sh" https://localhost:8443/ >"$out/cert.txt" 2>&1

bash "$here/mcp-nav.sh" http://localhost:8099/ >"$out/two-a.txt" 2>&1 &
first=$!
bash "$here/mcp-nav.sh" http://localhost:8099/ >"$out/two-b.txt" 2>&1
wait "$first"

sleep 1
pgrep -a -f '^/opt/ms-playwright' >"$out/left.txt"
listeners >"$out/listen-after.txt"
find "$shots" -type f -newer "$out/stamp" >"$out/shots.txt" 2>/dev/null

# The profile folder of the browser, from its command line: it must be gone when the server has ended.
profile=$(sed -n 's/^browser flags: .*--user-data-dir=\([^ ]*\).*/\1/p' "$out/nav.txt")
if [ -z "$profile" ]; then
  echo unknown >"$out/profile.txt"
elif [ -e "$profile" ]; then
  echo "left $profile" >"$out/profile.txt"
else
  echo gone >"$out/profile.txt"
fi

kill "$site" "$selfsigned"
wait "$site" "$selfsigned" 2>/dev/null
cat "$out/nav.txt" "$out/cert.txt"
