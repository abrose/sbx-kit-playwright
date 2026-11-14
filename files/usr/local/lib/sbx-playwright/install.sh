#!/usr/bin/env bash
# Install hook of sbx-kit-playwright. Runs as root at each create, also on a sandbox made from a template.
#   install.sh <mcpVersion>     a version number of @playwright/mcp, or "latest"
# Puts in the Playwright MCP server, the Chromium that this server wants, and certutil. Ends at once when the marker
# names the wanted version.
set -euo pipefail

wanted=${1:?usage: install.sh <mcpVersion>}
prefix=/usr/local
browsers=/opt/ms-playwright
marker=$browsers/.sbx-mcp-version

# Root keeps its own home and npm cache: a file of root in /home/agent breaks npm for the agent.
export HOME=/root npm_config_cache=/root/.npm PLAYWRIGHT_BROWSERS_PATH=$browsers
export npm_config_update_notifier=false npm_config_fund=false npm_config_audit=false
export DEBIAN_FRONTEND=noninteractive

say() { echo "sbx-playwright: $*"; }

# Root reads no config from a folder that the agent can write: npm takes a .npmrc from the working folder.
cd /

if [ "$wanted" = latest ]; then
  wanted=$(npm view @playwright/mcp version)
  say "the newest MCP server is $wanted"
fi
if ! [[ $wanted =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
  say "not a version number: $wanted"
  exit 1
fi

if [ -f "$marker" ] && [ "$(cat "$marker")" = "$wanted" ]; then
  say "the MCP server $wanted and its browser are installed"
  exit 0
fi

# The marker goes away first and comes back last: a broken install is never taken for a whole one.
rm -f "$marker"
npm install --global --prefix "$prefix" "@playwright/mcp@$wanted"

cli=$prefix/lib/node_modules/@playwright/mcp/node_modules/playwright/cli.js
if [ ! -f "$cli" ]; then
  say "@playwright/mcp@$wanted has no Playwright inside: $cli"
  exit 1
fi

# Browser builds of an older server version would stay for ever.
rm -rf "$browsers"
# The server starts the full chrome binary, so the headless shell stays out.
node "$cli" install --with-deps --no-shell chromium
apt-get install -y --no-install-recommends libnss3-tools
chmod -R a+rX "$browsers"
rm -rf /root/.npm

printf '%s\n' "$wanted" >"$marker"
say "installed the MCP server $wanted"
