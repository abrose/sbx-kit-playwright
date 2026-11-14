#!/usr/bin/env bash
# Part of the check, runs in the VM as agent while a browser of the server is up (mcp-nav.sh starts it).
#   during.sh <results folder>
# Records the listening ports of the VM. Then runs the clean script of the kit and records if the profile folder of
# the running browser is still there.
set -uo pipefail

out=$1
ss -ltnH | awk '{print $4}' | sort >"$out/listen-during.txt"

live=$(pgrep -a -f '^/opt/ms-playwright' | sed -n 's/.*--user-data-dir=\([^ ]*\).*/\1/p' | head -1)
/usr/local/lib/sbx-playwright/clean.sh >"$out/clean-live.txt" 2>&1
if [ -n "$live" ] && [ -d "$live" ]; then
  echo kept >"$out/profile-live.txt"
else
  echo "removed or unknown: $live" >"$out/profile-live.txt"
fi
