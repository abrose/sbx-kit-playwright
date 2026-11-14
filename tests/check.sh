#!/usr/bin/env bash
# The check of sbx-kit-playwright: creates the sandbox check-playwright, asserts, removes it.
#   bash tests/check.sh          the kit with the pinned MCP server
#   bash tests/check.sh node     the kit beside sbx-kit-node (needs ../sbx-kit-node)
#   bash tests/check.sh latest   the kit with mcpVersion=latest (needs npm on the Mac)
# The single-quoted check commands expand in the sandbox's shell, not here.
# shellcheck disable=SC2016
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
phase=${1:-default}
name=check-playwright
env_file=$repo/tests/sbxenv.yaml
version=0.0.85
lib=/usr/local/lib/sbx-playwright
browsers=/opt/ms-playwright
log=$(mktemp)
fails=0

remove_sandbox() {
  sbx env rm --force --no-input --name "$name" "$env_file" >/dev/null 2>&1 || true
}

cleanup() {
  remove_sandbox
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <what> <command>: the command runs in the sandbox as agent, in the workspace
check() {
  local what=$1
  shift
  if sbx exec "$name" sh -c "$*" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# mac <what> <command...>: the command runs on the Mac
mac() {
  local what=$1
  shift
  if "$@" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# create [<kit arg as name=value>]
create() {
  if ! sbx env create --force --no-input --name "$name" ${1:+--kit-arg "$1"} "$env_file" >"$log" 2>&1; then
    tail -30 "$log"
    echo "FAIL create $name"
    exit 1
  fi
}

# The end of each phase: keep the log of a failed run, remove the sandbox, set the exit status.
finish() {
  mkdir -p "$repo/scratchpad"
  if [ "$fails" -ne 0 ]; then
    cp "$log" "$repo/scratchpad/check.log"
  fi
  remove_sandbox
  if sbx ls 2>/dev/null | grep -q "^$name "; then
    fail "no check sandbox is left"
  else
    pass "no check sandbox is left"
  fi
  [ "$fails" -eq 0 ]
}

valid_arg() { sbx kit validate "$repo" --kit-arg "mcpVersion=$1"; }
invalid_arg() { ! valid_arg "$1"; }

# closed <url>: the sbx proxy refuses the request
closed() {
  check "closed for the running agent: $1" \
    '[ "$(curl -sS -o /dev/null -m 15 -w "%{http_code}" '"$1"')" = 403 ]'
}

install_checks() {
  local when=$1
  check "$when: the MCP server is the pinned version" "playwright-mcp --version | grep -qF $version"
  check "$when: the marker names the pinned version" '[ "$(cat '"$browsers"'/.sbx-mcp-version)" = '"$version"' ]'
  check "$when: one chrome binary that agent can run" \
    '[ "$(find '"$browsers"' -type f -name chrome -perm -005 | wc -l)" -eq 1 ]'
  check "$when: certutil is there" 'command -v certutil'
  check "$when: no file of root in the home of agent" '[ -z "$(find /home/agent -xdev -user root 2>/dev/null | head -1)" ]'
  check "$when: the npm cache of agent works" 'npm cache verify'
  check "$when: the install script finds its work done, with the install hosts closed" \
    "timeout 5 sudo -n $lib/install.sh $version"
  closed https://registry.npmjs.org/
  closed https://cdn.playwright.dev/
  closed https://storage.googleapis.com/chrome-for-testing-public/
}

# The browser through the real server. browse.sh leaves its results in $r of the VM.
r=/tmp/sbx-playwright-check
browse_checks() {
  local when=$1
  check "$when: the browse run ends" 'bash browse.sh'
  check "$when: the local page loads" "grep -q '^http://localhost:8099/ | .*local page' $r/nav.txt"
  check "$when: the allowed host loads in the browser" "grep -q '^https://example.com/ | .*Example Domain' $r/nav.txt"
  check "$when: curl agrees, the allowed host is open" \
    '[ "$(curl -sS -o /dev/null -m 15 -w "%{http_code}" https://example.com/)" = 200 ]'
  check "$when: a host with no rule shows the 403 of the proxy in the browser" \
    "grep '^https://www.wikipedia.org/ | ' $r/nav.txt | grep -q 'HTTP status: 403'"
  check "$when: no page shows a certificate error" "! grep -q ERR_CERT $r/nav.txt"
  closed https://www.wikipedia.org/
  check "$when: the browser is the Chromium of the kit" "grep -q '^browser flags: /opt/ms-playwright/' $r/nav.txt"
  check "$when: the sandbox of Chromium is on" "! grep '^browser flags:' $r/nav.txt | grep -q -e '--no-sandbox'"
  check "$when: the certificate check is on" "! grep '^browser flags:' $r/nav.txt | grep -q ignore-certificate-errors"
  check "$when: the server ends when its input closes" "grep -qx 'server ended: yes' $r/nav.txt"
  check "$when: two servers at the same time both load the page" \
    "grep -q 'local page' $r/two-a.txt && grep -q 'local page' $r/two-b.txt"
  check "$when: no browser process is left" "! test -s $r/left.txt"
  check "$when: no new listening port" "cmp $r/listen-before.txt $r/listen-after.txt"
  authority_once "$when"
}

authority_once() {
  check "$1: the proxy authority stands once in the NSS database" \
    '[ "$(certutil -L -d sql:$HOME/.pki/nssdb | grep -c "^sbx-proxy ")" -eq 1 ]'
}

trust_checks() {
  check "the startup hook got the proxy authority" "sudo -n grep -q 'sbx-playwright: trust: .* the proxy authority' /var/log/sbx-kit-startup.log"
  check "the trust script replaces a wrong authority (a template can hold an older one)" '
    db=sql:$HOME/.pki/nssdb
    openssl req -x509 -newkey rsa:2048 -nodes -keyout /tmp/fake.key -out /tmp/fake.pem -subj /CN=fake -days 1 2>/dev/null &&
    certutil -d $db -D -n sbx-proxy &&
    certutil -d $db -A -t C,, -n sbx-proxy -i /tmp/fake.pem &&
    '"$lib"'/trust.sh &&
    [ "$(certutil -d $db -L | grep -c "^sbx-proxy ")" -eq 1 ] &&
    want=$(printf %s "$PROXY_CA_CERT_B64" | base64 -d | openssl x509 -noout -fingerprint -sha256) &&
    have=$(certutil -d $db -L -n sbx-proxy -a | openssl x509 -noout -fingerprint -sha256) &&
    [ "$want" = "$have" ]'
  check "a broken authority does not fail the boot, and leaves one log line" '
    line=$(PROXY_CA_CERT_B64=garbage '"$lib"'/trust.sh) &&
    case "$line" in "sbx-playwright: "*) ;; *) exit 1 ;; esac'
}

# What Claude gets: the server entry at the user scope, and the lines on how to use it.
register_checks() {
  local when=$1
  check "$when: Claude has the playwright server with the command of the kit" '
    want="/usr/local/bin/playwright-mcp --headless --isolated --browser chromium --sandbox --output-dir /home/agent/.cache/sbx-playwright" &&
    have=$(jq -r ".mcpServers.playwright | [.command] + .args | join(\" \")" "$HOME/.claude.json") &&
    [ "$have" = "$want" ]'
  check "$when: the server entry names the browser folder" \
    '[ "$(jq -r .mcpServers.playwright.env.PLAYWRIGHT_BROWSERS_PATH "$HOME/.claude.json")" = '"$browsers"' ]'
  check "$when: claude finds the server" 'claude mcp get playwright'
  check "$when: the register script finds its work done" \
    "$lib/register.sh | grep -qx 'sbx-playwright: register: found the MCP server playwright in place'"
  # sbx puts the lines of a kit into a file of its own and names that file in Claude's CLAUDE.md.
  check "$when: the lines of the kit are in the kit file of Claude" \
    'grep -q "use the playwright tools" "$HOME/.claude/kits-agent-context/sbx-kit-playwright.md"'
  check "$when: the CLAUDE.md of Claude names the kit file once" \
    '[ "$(grep -c "kits-agent-context/sbx-kit-playwright.md" "$HOME/.claude/CLAUDE.md")" -eq 1 ]'
  check "$when: the guidance of sbx is still in the CLAUDE.md" \
    'grep -q "sbx:guidance start" "$HOME/.claude/CLAUDE.md"'
}

ws_list() { (cd "$repo/tests/ws" && find . | sort); }

if [ "$phase" = node ]; then
  if [ ! -d "$repo/../sbx-kit-node" ]; then
    echo "SKIP the kit beside sbx-kit-node: no folder ../sbx-kit-node"
    exit 0
  fi
  env_file=$repo/tests/sbxenv-node.yaml
  create
  pass "sbx takes both kits: registry.npmjs.org at runtime in one, at install in the other"
  check "pnpm of sbx-kit-node answers" 'pnpm --version'
  check "the MCP server answers" "playwright-mcp --version | grep -qF $version"
  finish
  exit
fi

# mcpVersion: latest. The newest server can break the kit: this phase tells the owner so; the default stays pinned.
if [ "$phase" = latest ]; then
  newest=$(npm view @playwright/mcp version)
  echo "the newest @playwright/mcp is $newest"
  create sbx-kit-playwright.mcpVersion=latest
  check "the install hook asked the registry for the newest version" \
    "sudo -n grep -rqF 'sbx-playwright: the newest MCP server is $newest' /var/log/sbx-kits/"
  check "the marker names the newest version" '[ "$(cat '"$browsers"'/.sbx-mcp-version)" = '"$newest"' ]'
  check "the MCP server is the newest version" "playwright-mcp --version | grep -qF $newest"
  check "claude finds the server" 'claude mcp get playwright'
  check "the browse run ends" 'bash browse.sh'
  check "the local page loads" "grep -q '^http://localhost:8099/ | .*local page' $r/nav.txt"
  check "the allowed host loads in the browser" "grep -q '^https://example.com/ | .*Example Domain' $r/nav.txt"
  check "the sandbox of Chromium is on" "! grep '^browser flags:' $r/nav.txt | grep -q -e '--no-sandbox'"
  check "no browser process is left" "! test -s $r/left.txt"
  finish
  exit
fi

mac "the arg takes a version number" valid_arg 0.0.85
mac "the arg takes latest" valid_arg latest
mac "the arg refuses a shell character" invalid_arg '1.0.0;id'
mac "the arg refuses a quote" invalid_arg "1.0.0'"

ws_before=$(ws_list)
create

check "the sandbox runs on the base image" test -f /usr/local/share/sbx-stack/VERSION
install_checks "after the create"
register_checks "after the create"
browse_checks "after the create"
trust_checks

for round in 1 2 3; do
  sbx stop "$name" >>"$log" 2>&1
  authority_once "stop and start $round"
done
install_checks "after the stops and starts"
register_checks "after the stops and starts"
browse_checks "after the stops and starts"

# Known noise: the Claude kit's own apt refresh over plain HTTP, the hosts that this check asks for on purpose, and
# the first source of the FFmpeg download (the installer then takes the Playwright CDN). Chromium itself sometimes asks
# connectivitycheck.gstatic.com on port 80 (its captive portal test); the proxy refuses that request.
mkdir -p "$repo/scratchpad"
sbx policy log "$name" --json --limit 0 >"$repo/scratchpad/policy.json"
jq -r '[.blocked[]?.host] | unique | .[]' "$repo/scratchpad/policy.json" >"$repo/scratchpad/blocked.txt"
blocked=$(grep -vxF -e connectivitycheck.gstatic.com:80 \
  -e deb.debian.org:80 -e dhi.io:80 \
  -e registry.npmjs.org:443 -e cdn.playwright.dev:443 -e storage.googleapis.com:443 \
  -e playwright.download.prss.microsoft.com:443 -e www.wikipedia.org:443 \
  "$repo/scratchpad/blocked.txt" | tr '\n' ' ' || true)
if [ -z "$blocked" ]; then
  pass "the network policy blocks nothing the kit needs"
else
  fail "the network policy blocks: $blocked"
fi

if [ "$(ws_list)" = "$ws_before" ]; then
  pass "the kit and the server write no file into the workspace"
else
  fail "the kit and the server write no file into the workspace"
fi

finish
