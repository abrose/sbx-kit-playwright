#!/usr/bin/env bash
# Startup hook of sbx-kit-playwright. Runs as agent at each boot.
# The server gives each browser a temporary profile folder in /tmp and removes it when the browser ends. A browser
# that was killed (a stop of the sandbox with a page open) leaves its folder, with the cookies of its pages. /tmp is
# on the VM disk, so the folder stays over a stop. This hook removes each such folder that no running browser uses.
# Never fails the boot: the result is one line.
set -uo pipefail

removed=0
for dir in /tmp/playwright_chromiumdev_profile-*; do
  # Only a real folder of this user: not a link, and not a folder of another user.
  if [ -L "$dir" ] || [ ! -d "$dir" ] || [ ! -O "$dir" ]; then
    continue
  fi
  if pgrep -f -- "--user-data-dir=$dir( |\$)" >/dev/null; then
    continue
  fi
  if rm -rf "$dir"; then
    removed=$((removed + 1))
  fi
done
echo "sbx-playwright: clean: stale profile folders of the browser removed: $removed"
exit 0
