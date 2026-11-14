#!/usr/bin/env bash
# The check of sbx-kit-playwright: creates the sandbox check-playwright, asserts, removes it.
#   bash tests/check.sh          the kit with the pinned MCP server
#   bash tests/check.sh node     the kit beside sbx-kit-node (needs ../sbx-kit-node)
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

create() {
  if ! sbx env create --force --no-input --name "$name" "$env_file" >"$log" 2>&1; then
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

mac "the arg takes a version number" valid_arg 0.0.85
mac "the arg takes latest" valid_arg latest
mac "the arg refuses a shell character" invalid_arg '1.0.0;id'
mac "the arg refuses a quote" invalid_arg "1.0.0'"

create

check "the sandbox runs on the base image" test -f /usr/local/share/sbx-stack/VERSION
install_checks "after the create"

sbx stop "$name" >>"$log" 2>&1
install_checks "after a stop and a start"

# Known noise: the Claude kit's own apt refresh over plain HTTP, the hosts that this check asks for on purpose, and
# the first source of the FFmpeg download (the installer then takes the Playwright CDN).
mkdir -p "$repo/scratchpad"
sbx policy log "$name" --json --limit 0 | jq -r '[.blocked[]?.host] | unique | .[]' >"$repo/scratchpad/blocked.txt"
blocked=$(grep -vxF \
  -e deb.debian.org:80 -e dhi.io:80 \
  -e registry.npmjs.org:443 -e cdn.playwright.dev:443 -e storage.googleapis.com:443 \
  -e playwright.download.prss.microsoft.com:443 \
  "$repo/scratchpad/blocked.txt" | tr '\n' ' ' || true)
if [ -z "$blocked" ]; then
  pass "the network policy blocks nothing the kit needs"
else
  fail "the network policy blocks: $blocked"
fi

finish
