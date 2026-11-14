#!/usr/bin/env bash
# The check of sbx-kit-playwright: creates the sandbox check-playwright, asserts, removes it.
#   bash tests/check.sh          the kit with the pinned MCP server
#   bash tests/check.sh node     the kit beside sbx-kit-node (needs ../sbx-kit-node)
#   bash tests/check.sh latest   the kit with mcpVersion=latest (needs npm on the Mac)
#   bash tests/check.sh template the kit on a sandbox from a saved template that holds an older install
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
template=sbx-kit-playwright-check:template
# The policy log of sbx is kept for the sandbox name, over each remove and create: only entries from now on count.
started=$(date +%FT%T)

remove_sandbox() {
  sbx env rm --force --no-input --name "$name" "$env_file" >/dev/null 2>&1 || true
}

cleanup() {
  remove_sandbox
  if [ "$phase" = template ]; then
    sbx template rm --force "$template" >/dev/null 2>&1 || true
  fi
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
  local list
  if list=$(sbx ls 2>&1) && ! grep -q "^$name " <<<"$list"; then
    pass "no check sandbox is left"
  else
    fail "no check sandbox is left"
  fi
  [ "$fails" -eq 0 ]
}

valid_arg() { sbx kit validate "$repo" --kit-arg "mcpVersion=$1"; }
invalid_arg() { ! valid_arg "$1"; }

# closed <url>: the sbx proxy refuses the request. The text tells the proxy from an origin that answers 403 itself.
closed() {
  check "closed for the running agent: $1" \
    '[ "$(curl -sS -o /tmp/closed.txt -m 15 -w "%{http_code}" '"$1"')" = 403 ] &&
     grep -q "Approval required for" /tmp/closed.txt'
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
  check "$when: the browser refuses a page with a certificate that no authority signed" \
    "grep -q '^https://localhost:8443/ | .*ERR_CERT' $r/cert.txt"
  check "$when: the server ends when its input closes" "grep -qx 'server ended: yes' $r/nav.txt"
  check "$when: two servers at the same time both load the page" \
    "grep -q 'local page' $r/two-a.txt && grep -q 'local page' $r/two-b.txt"
  check "$when: no browser process is left" "! test -s $r/left.txt"
  check "$when: no new listening port while the browser runs" \
    "test -s $r/listen-during.txt && cmp $r/listen-before.txt $r/listen-during.txt"
  check "$when: no new listening port after the run" "cmp $r/listen-before.txt $r/listen-after.txt"
  check "$when: a screenshot with no name goes to the output folder of the kit" "grep -q '\\.png\$' $r/shots.txt"
  check "$when: the profile folder of the browser is gone when the server ends" "grep -qx gone $r/profile.txt"
  check "$when: the clean script leaves the profile folder of a running browser" \
    "grep -qx kept $r/profile-live.txt && grep -q '^sbx-playwright: clean: stale profile folders' $r/clean-live.txt"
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
  local added="sbx-playwright: register: added the MCP server playwright"
  check "$when: the register script puts a removed entry back" \
    "claude mcp remove --scope user playwright >/dev/null && $lib/register.sh | grep -qx '$added'"
  check "$when: the register script replaces a changed entry" \
    "claude mcp remove --scope user playwright >/dev/null &&
     claude mcp add --scope user playwright -- /bin/false >/dev/null &&
     $lib/register.sh | grep -qx '$added'"
  check "$when: with no jq the register script writes the entry new" '
    mkdir -p /tmp/nojq && printf "#!/bin/sh\nexit 127\n" >/tmp/nojq/jq && chmod +x /tmp/nojq/jq &&
    claude mcp remove --scope user playwright >/dev/null &&
    PATH=/tmp/nojq:$PATH '"$lib"'/register.sh | grep -qx "'"$added"'"'
  check "$when: Claude has the playwright server with the command of the kit" '
    want="/usr/local/bin/playwright-mcp --headless --isolated --browser chromium --sandbox --output-dir /home/agent/.cache/sbx-playwright" &&
    have=$(jq -r ".mcpServers.playwright | [.command] + .args | join(\" \")" "$HOME/.claude.json") &&
    [ "$have" = "$want" ]'
  check "$when: the server entry names the browser folder" \
    '[ "$(jq -r .mcpServers.playwright.env.PLAYWRIGHT_BROWSERS_PATH "$HOME/.claude.json")" = '"$browsers"' ]'
  check "$when: claude connects to the server" 'claude mcp get playwright | grep -q "Status: .*Connected"'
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

# Each path of the test workspace, and the checksum of each file.
ws_list() { (cd "$repo/tests/ws" && find . | sort && find . -type f | sort | xargs shasum); }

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
  register_checks "latest"
  browse_checks "latest"
  finish
  exit
fi

# A sandbox from a saved template keeps the disk and runs the install hook again. The template here holds the marker
# and one browser folder of an older install: the hook must install the pinned server and remove the old folder.
if [ "$phase" = template ]; then
  create
  check "an older install is on the disk (planted)" \
    "sudo -n sh -c 'echo 0.0.1 >$browsers/.sbx-mcp-version && mkdir $browsers/chromium-0001'"
  mac "the sandbox stops" sbx stop "$name"
  mac "sbx saves the sandbox as a template" sbx template save "$name" "$template"
  remove_sandbox
  env_file=$repo/tests/sbxenv-template.yaml
  create
  check "the browser folder of the older install is gone" "! test -e $browsers/chromium-0001"
  install_checks "from the template"
  register_checks "from the template"
  browse_checks "from the template"
  remove_sandbox
  sbx template rm --force "$template" >>"$log" 2>&1 || true
  if list=$(sbx template ls 2>&1) && ! grep -q "sbx-kit-playwright-check " <<<"$list"; then
    pass "no check template is left"
  else
    fail "no check template is left"
  fi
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

# A stop of the sandbox kills a browser with an open page. Its profile folder stays in /tmp, on the VM disk. The
# startup hook removes the folder at the next boot.
check "a killed browser leaves its profile folder" \
  'bash kill.sh >/tmp/sbx-playwright-stale.txt && test -d "$(cat /tmp/sbx-playwright-stale.txt)"'
for round in 1 2 3; do
  sbx stop "$name" >>"$log" 2>&1
  authority_once "stop and start $round"
done
check "the startup hook removed the profile folder of the killed browser" \
  'stale=$(cat /tmp/sbx-playwright-stale.txt) && [ -n "$stale" ] && [ ! -e "$stale" ]'
check "the startup log has the line of the clean script" \
  "sudo -n grep -q 'sbx-playwright: clean: stale profile folders' /var/log/sbx-kit-startup.log"
install_checks "after the stops and starts"
register_checks "after the stops and starts"
browse_checks "after the stops and starts"

# The policy log, entries of this run only. The hosts that this check asks for on purpose must be there: that proves
# that the log is not empty and that the proxy, not the origin, refused them. Known noise beside them: the Claude kit's
# own apt refresh over plain HTTP, and the first source of the FFmpeg download (the installer then takes the
# Playwright CDN). After a certificate error Chromium tests for a captive portal: it asks
# connectivitycheck.gstatic.com on port 80. This check loads a page with a bad certificate on purpose.
mkdir -p "$repo/scratchpad"
asked=(registry.npmjs.org:443 cdn.playwright.dev:443 storage.googleapis.com:443 www.wikipedia.org:443)
known=(deb.debian.org:80 dhi.io:80 playwright.download.prss.microsoft.com:443 connectivitycheck.gstatic.com:80
  "${asked[@]}")
if sbx policy log "$name" --json --limit 0 >"$repo/scratchpad/policy.json" 2>>"$log" &&
  jq -r --arg started "$started" '[.blocked[] | select(.last_seen >= $started) | .host] | unique | .[]' \
    "$repo/scratchpad/policy.json" >"$repo/scratchpad/blocked.txt"; then
  pass "the policy log of this run reads"
else
  fail "the policy log of this run reads"
  : >"$repo/scratchpad/blocked.txt"
fi
for host in "${asked[@]}"; do
  if grep -qxF "$host" "$repo/scratchpad/blocked.txt"; then
    pass "the proxy refused $host in this run"
  else
    fail "the proxy refused $host in this run"
  fi
done
blocked=$(grep -vxF -f <(printf '%s\n' "${known[@]}") "$repo/scratchpad/blocked.txt" | tr '\n' ' ' || true)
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
