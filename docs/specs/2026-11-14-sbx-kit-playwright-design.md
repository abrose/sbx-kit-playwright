# The layer kit sbx-kit-playwright

**Status:** approved by the owner on 2026-11-14, with the option `mcpVersion: latest` added on the owner's word.

History of the choice: the owner first chose a browser in the VM with a live view through a debug port. The
builder check found that the live view needs a helper process, a forwarder, a published port and a viewer on the
Mac that talks to an endpoint under the control of the agent. The owner then said: the live view "isn't that
important, if it makes the setup much simpler, we can drop it for now". It does, so version 0.1 has no live view.

## Intent and why

An agent that changes a website must see the result: the rendered page, the console errors, the failed requests.
The agent runs in a sandbox so that nothing of the owner is in its reach, and the browser must not undo that. So
the browser runs in the VM, under the network rules of the sandbox.

The owner follows along in another way: the project file publishes the port of the dev server, and the owner opens
that page in a browser on the Mac. The agent can also save a screenshot into the workspace.

## Goals

1. The agent drives a headless Chromium in the VM through the tools of the Playwright MCP server: navigate, read
   the page snapshot, click, type, read console messages and network requests, take a screenshot.
2. The agent reaches the project's dev server on `localhost` of the VM, and outside hosts only when the network
   rules of the sandbox allow them.
3. The kit works on the base image `sbx-stack-base` with no other layer kit.
4. The MCP server version is pinned, and the browser is the build that this server version wants. The apt packages
   are not pinned: the kit says "pinned versions", not "repeatable build".

## Non-goals

- A live view of the VM's browser on the Mac (see "Later").
- Firefox and WebKit.
- A headed browser, a virtual display, VNC.
- The test runner `@playwright/test` for a project's own end-to-end tests. A project pins its own Playwright
  version, and that version wants its own browser build. Version 0.1 does not serve that.
- Lighthouse, video recording, PDF output as features of the kit. They can work; the kit does not test them.
- Any use of the sbx MCP gateway (`sbx mcp add`). It runs a local server on the Mac.

## Anti-goals

These are failures even when the browser works:

- A browser, an MCP server or any process of this kit on the Mac.
- The owner's browser profile, cookies or sessions in reach of the agent.
- A path around the network rules: the browser reaches a host that `curl` in the same sandbox cannot reach.
- A port of the browser or of the MCP server that listens outside the loopback of the VM.
- A browser flag that weakens the certificate check or turns off Chromium's own sandbox.
- A file in the workspace that the kit or the MCP server writes by itself (snapshots, traces, profiles).
- A file in `/home/agent` that root owns.

## Constraints

- sbx v0.53.0, kit schema 3, `kind: mixin`. The base image is Debian 13 (trixie), arm64, node 24, npm 11, python3.
- Install hooks run as root at create and again on a sandbox made from a template: "check, then install".
- Startup hooks run at every boot and must be idempotent.
- A hook sees only the env variables that its `env:` list names.
- sbx writes `~/.claude.json` and `~/.claude/settings.json` new at each create.
- sbx refuses the same network rule in two kits.

## What the probes found (2026-11-14, sandbox `probe-playwright`, removed)

Probe 2 ran the design of this document. Its scripts are `install2.sh` and `mcp2.sh` in
`scratchpad/playwright-probe/ws/`.

| Question | Result |
|---|---|
| `npm install -g @playwright/mcp@0.0.85` as root with `HOME=/root` | works. The binary is `/usr/local/share/npm-global/bin/playwright-mcp`: on the `PATH` of `agent`, not on the `PATH` of `sudo` |
| The Playwright inside that package | `1.66.0-alpha-2026-11-09`, at `<package>/node_modules/playwright/cli.js` |
| `node <that cli.js> install --with-deps chromium` on the base image | works: 51 s for all installs, 697 MB of browsers (Chromium 158, build 1254), about 400 MB of apt libraries |
| Hosts of the install | `registry.npmjs.org`, `cdn.playwright.dev`, `deb.debian.org`, `dhi.io`, and `storage.googleapis.com` with the path `/chrome-for-testing-public/**` (the CDN redirects the browser build there) |
| `playwright.download.prss.microsoft.com` | not needed. The FFmpeg download tries it two times, gets the proxy's 403, and then takes `cdn.playwright.dev/builds/ffmpeg/...` |
| Root-owned files in `/home/agent` after the install | none, with `HOME=/root`. (Probe 1 used `sudo -E npx` and broke the npm cache of `agent`.) |
| The server starts its own browser: `playwright-mcp --headless --isolated --browser chromium --sandbox --output-dir <dir>` | works as `agent` over stdio. The browser is the full `chrome` binary of `/opt/ms-playwright` |
| Chromium's own sandbox | on: the command line of the browser has no `--no-sandbox` |
| A page of a local server | `browser_navigate` returns the title and the snapshot |
| An outside page before the trust setup | `ERR_CERT_AUTHORITY_INVALID`: Chromium does not trust the certificate authority of the sbx proxy |
| The fix | the authority (env `PROXY_CA_CERT_B64`) goes into the NSS database of the user (`certutil`, package `libnss3-tools`). Then an allowed host loads, and a host that is not allowed gives "HTTP status: 403 Forbidden" from the proxy |
| Two servers at the same time | both work: each one starts a browser of its own, 4 of 4 calls with no error in each |
| Files | none in the working folder of the server; the snapshots go to the output folder. No browser process stays after the server ends |

## Approaches

| Approach | Trade-off | Verdict |
|---|---|---|
| A. Browser and MCP server in the VM, live view through a published debug port | The owner watches the agent's browser. It needs a wrapper that keeps a browser and a forwarder alive, a lock, a published port, and a viewer on the Mac that trusts an endpoint the agent controls | first chosen, then dropped by the owner for now |
| **B. Browser and MCP server in the VM, no live view** | The server starts its own browser. No helper process, no port, nothing new in reach of the Mac. The owner sees the dev server page and screenshots | **this design** |
| C. Playwright MCP on the Mac through the sbx MCP gateway | Least work, a real window. The browser is outside the network rules, reads the Mac's files, and one of its tools runs code on the Mac | rejected: an anti-goal |
| D. The owner's Chrome through claude-in-chrome | The owner's sessions are in reach of the agent | rejected: an anti-goal |

## The design

**1. The server and its browser.** Claude starts the pinned MCP server as a stdio process:
`playwright-mcp --headless --isolated --browser chromium --sandbox --output-dir /home/agent/.cache/sbx-playwright`,
with `PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright` in its env. The server starts a headless Chromium at the first
tool call and ends it when the server ends. `--isolated` gives each browser a new temporary profile folder in `/tmp`, on the VM disk, and the server removes
it when the browser ends (corrected after the review: the folder is not in memory; see the last section). `--sandbox` keeps Chromium's own sandbox on. Each client (Claude, a subagent) gets
a server and a browser of its own. There is no wrapper, no daemon, no debug port and no listening port.

**2. The install (install hooks, root, "check, then install").** The server goes in with
`npm install -g @playwright/mcp@<mcpVersion>`. The browser and its system libraries go in with the Playwright that
is inside that package (`node <package>/node_modules/playwright/cli.js install --with-deps chromium`), into
`/opt/ms-playwright`, readable for all. So the browser is always the build that the server wants, and the kit has
one version arg: `mcpVersion`, default `0.0.85`. Its pattern takes a version number or the word `latest`.
`libnss3-tools` goes in with apt. Root uses its own home and npm cache in these hooks (`HOME=/root`) and removes
the cache at the end. The hook writes a marker file with the version number that it installed; "check, then
install" compares the marker with the wanted version.

**`mcpVersion: latest` (the owner asked for it on 2026-11-14).** The install hook asks the npm registry for the
newest version number and takes that as the wanted version. So a sandbox gets the newest server and its browser at
each create, and also when it is made from a saved template with an older install. It does not update at a stop
and a start: the install hosts are closed for the running agent. With `latest`, a create can break when a new
server version changes its options or wants a system library that the kit does not know. The default stays the
pinned version, and the kit's check runs with the default.

**3. The network rules.** Install phase only: `registry.npmjs.org`, `cdn.playwright.dev`,
`storage.googleapis.com` with `/chrome-for-testing-public/**`, `deb.debian.org` and `dhi.io`, each with `GET` and
`HEAD`. The running agent gets none of them. The kit has no runtime rule: the browser reaches what the sandbox may
reach. This kit is the first one that needs apt, so it owns the apt archive rule for now (the owner agreed). When a
second kit needs apt, the rule moves to a kit of its own.

**4. Trust for the proxy.** A startup hook as `agent` puts the certificate authority of the sbx proxy into
`~/.pki/nssdb`. When the entry is there and equal, the hook does nothing. When the entry differs (a template can
hold an older authority), the hook replaces it. The hook ends with `exit 0` and a log line. With that, an allowed
HTTPS host loads, and a blocked host shows the 403 of the proxy and not a certificate error. The browser never
gets `--ignore-https-errors`.

**5. Claude finds the server.** The kit registers the server as a user-scope MCP server with the name `playwright`
(`claude mcp add --scope user`), with the full path of the binary: in an install hook as `agent`, and again in a
startup hook that does nothing when the entry is there. The Claude kit registers its own MCP gateway in the same
two places, so that the first Claude session cannot come before the entry.

The kit does **not** install the official `playwright` plugin (my call; it replaces the house rule "the layer kit
installs and enables the plugin" for this layer). The reason: that plugin starts `npx @playwright/mcp@latest` with
no options. So the version floats, each start needs the npm registry at runtime, and the kit cannot set
`--isolated`, `--sandbox` or the output folder. A project must not enable the official plugin in addition; that
adds a second `playwright` server.

**6. Agent instructions.** A few lines: test a change with the `playwright` tools; the dev server is on
`localhost`; the browser is headless; outside hosts need a network rule; a screenshot for the owner goes into the
workspace with an explicit path.

**7. Nothing in the workspace by itself.** Snapshots and files with no explicit name go to the output folder on
the VM disk. The agent can still save a file into the workspace when it gives a name.

**8. The check.** `tests/check.sh` creates `check-playwright` on the base image, with a small test kit
(`tests/allow/allow.yaml`) that allows `example.com` with `GET` and `HEAD`. It asserts, and asserts again after a
stop and a start:

- The MCP server has the pinned version, and the marker file agrees.
- `claude mcp get playwright` shows the server.
- A `browser_navigate` call over stdio to a local page returns the page title.
- The allowed HTTPS host loads in the browser; a host that is not allowed gives the proxy's 403, not a certificate
  error; `curl` and the browser agree on both.
- The command line of the browser has no `--no-sandbox` and no flag that weakens the certificate check.
- Two servers at the same time both answer.
- After the server ends, no browser process is left and nothing listens on a new port.
- The workspace has no new file, `/home/agent` has no file of root, and `npm` works for `agent`.
- The install hosts are closed for the running agent.
- The proxy blocked no host that the kit does not name, with the filter of `sbx-kit-github/tests/check.sh` for the
  known noise.

## Gates: the builder probes these before the kit relies on them

1. **The hook env.** Does a startup hook get `PROXY_CA_CERT_B64` when its `env:` list names it? If not, the hook
   reads the authority from the file that `SSL_CERT_FILE` or `NODE_EXTRA_CA_CERTS` names in a login shell.
2. **The registration.** Does the entry of `claude mcp add` from the install hook survive the moment when sbx
   writes `~/.claude.json`? Does it survive a stop and a start? If not, the kit ships a small local plugin with the
   MCP entry and enables it.
3. **The install with the kit's own rules.** The probes used runtime rules from a shell with the full env. The kit
   uses install rules, from a hook that sees only the env that it names. npm, the Playwright downloader and apt
   each need the proxy env and trust in the proxy's authority there. The FFmpeg download asks for
   `playwright.download.prss.microsoft.com` first. The builder avoids that request when the installer has an option
   for it; if not, the check's filter names that one blocked host. The host does not go into the rules.
4. **The same host in two kits.** `sbx-kit-node` allows `registry.npmjs.org` at runtime; this kit wants it in the
   install phase. A website project loads both kits. Nobody probed whether sbx refuses that. If sbx refuses, a rule
   must move between kits, and that goes back to the owner.
5. **Agent instructions of a mixin in schema 3.** The house rules show no syntax for it. The builder reads the
   spec, and the check asserts that the text reaches Claude and that the base image's own instructions stay.

A gate that fails comes back to the owner when its fallback changes what the owner gets.

## Left to the builder

- Whether the install leaves out parts that the server does not use (the headless shell, FFmpeg), when the
  installer has an option for it. The probe showed that the server uses the full `chrome` binary.
- Extra flags of the server, as long as no flag weakens the certificate check, turns off the sandbox, opens a port
  or allows file access outside the workspace roots.
- The text of the agent instructions and of the README.

## Later

A live view of the VM's browser, when the owner wants it. What a later design must hold:

- The endpoint on the Mac side is under the control of the agent (root in the VM). The viewer must be a Chrome
  profile with no logins. The owner does that already for each browser that an agent connects to.
- A debug port has no login. It must not be reachable from another sandbox or from the network.
- A watch-only viewer that shows pictures and loads nothing is the safer form.

## What it costs

About 1.1 GB on the sandbox disk and about one minute more per create. A sandbox made from a saved template keeps
the disk, so the install hooks find their work done.

## What the build found (2026-11-14)

- All five gates passed. Gate 1: a startup hook with `env: [PROXY_CA_CERT_B64]` gets the authority; no fallback is
  built. Gate 2: the entry of the install hook stays. Gate 3: the install works from a hook with no env list.
  Gate 4: sbx takes this kit and `sbx-kit-node` in one sandbox. Gate 5: `agent-context@2` with a body only works;
  sbx writes the body to `~/.claude/kits-agent-context/sbx-kit-playwright.md` and names that file in a managed
  section of `~/.claude/CLAUDE.md`.
- The server goes in with `npm install --global --prefix /usr/local`, so the binary is
  `/usr/local/bin/playwright-mcp`. A root install into the npm prefix of `agent` leaves folders of root there.
- The install leaves out the headless shell (`--no-shell`): the server starts the full `chrome` binary. The
  installer has no option to leave out FFmpeg, so its first download source shows as one blocked host at create.
- After a page with a certificate error, Chromium asks `connectivitycheck.gstatic.com` on port 80 (its captive
  portal test). The proxy refuses it; nothing breaks.

## What the review found (2026-11-14)

- The profile of `--isolated` is not in memory. Each browser gets a folder `/tmp/playwright_chromiumdev_profile-*`
  on the VM disk. The server removes it when the browser ends. A killed browser (a stop of the sandbox with an open
  page) leaves it. The kit got a third startup hook, `clean.sh`, which removes each such folder that no running
  browser uses. A template saved in that state holds the folder until the first boot of a sandbox made from it.
- The register script took an empty comparison for "in place" in an image with no `jq`. It now writes the entry new.
- The install script changes to `/` first: npm reads a `.npmrc` from the working folder.
- The check got real assertions for the certificate check, the ports while the browser runs, the output folder,
  the profile folder, the server connection and the policy log, and a `template` phase for the update path.
