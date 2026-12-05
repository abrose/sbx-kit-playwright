# sbx-kit-playwright

A [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) kit (schema 3, mixin). It gives the agent in a sandbox a
headless Chromium, through the [Playwright MCP server](https://github.com/microsoft/playwright-mcp). The agent
tests a change of a website with it: the rendered page, the console messages, the failed requests, a screenshot.

The browser and the server run **inside the VM**, under the network rules of the sandbox. Nothing of the kit runs
on your machine, and the browser has no profile, cookie or session of yours.

## What the kit does

| Part | What |
|---|---|
| Install | The MCP server `@playwright/mcp` in a pinned version, the Chromium build that this server wants, the system libraries of Chromium, and `certutil` |
| Server | Claude gets the user-scope MCP server `playwright`. The server starts a headless Chromium at the first tool call and ends it when the server ends. Each client (Claude, a subagent) has a browser of its own |
| Profile | A new temporary folder in `/tmp` for each browser (`--isolated`). The server removes the folder when the browser ends. A startup hook removes the folder of a browser that was killed |
| Sandbox of Chromium | On (`--sandbox`). The kit never passes `--no-sandbox` |
| Trust | The certificate authority of the sbx proxy goes into the NSS database of `agent`. An allowed HTTPS host loads. A host with no rule shows the `403 Forbidden` of the proxy, not a certificate error |
| Files | Snapshots and files with no name go to `/home/agent/.cache/sbx-playwright` on the VM disk, not into the workspace |
| Instructions | Claude gets five lines on when and how to use the tools |

The kit keeps no process alive and opens no port.

`/tmp` is on the VM disk. A stop of the sandbox with an open page kills the browser, and its profile folder (with
the cookies of its pages) stays until the next boot. A template that you save in that state holds the folder
until the first boot of a sandbox made from it.

## What the kit does not do

- **No live view** of the VM's browser on your machine. Follow along through the published port of the dev server
  (below), or ask the agent for a screenshot in the workspace.
- **No runtime network rule.** The browser reaches what the sandbox may reach. An outside host needs a rule of the
  project.
- **No test runner.** A project with its own `@playwright/test` suite pins its own Playwright version, and that
  version wants its own browser build. This kit does not serve that.
- No Firefox, no WebKit, no headed browser.

## Use

In the project file:

```yaml
kits:
  - source: git+https://github.com/<kit owner>/sbx-kit-playwright.git
ports:
  - sandbox: 4321          # the dev server of the project; open http://localhost:4321 on your machine
    host: 4321
```

Without `#ref=`, each create takes the newest commit of the default branch. To keep one commit, add
`#ref=<40-hex sha>`: the install hook of the kit runs as root in the VM, so pin the kit when other people can push to
its repo.

`kit.allowedSources` in the sbx settings must allow the source. The dev server must listen on the network interface
of the VM, not only on its loopback (for example `astro dev --host`), or the published port answers with a
connection reset. The agent's browser uses `localhost` inside the VM and needs no published port.

The page that you open on the published port comes from the agent. Open it in a browser profile with no logins.

> [!WARNING]
> Do not enable the official `playwright` plugin of Claude Code in a sandbox with this kit. The plugin adds a second
> server with the same tools. That server is `@playwright/mcp@latest` from npm at each start, with none of the
> options of this kit: no new profile for each browser and no fixed output folder.

## Arg

| Arg | Default | Meaning |
|---|---|---|
| `mcpVersion` | `0.0.85` | The version of `@playwright/mcp`, or the word `latest` |

With `latest`, the install hook asks the npm registry for the newest version at each create and installs that
server and its browser. A sandbox made from a saved template gets the update too. A stop and a start does not
update: the install hosts are closed for the running agent.

```yaml
kits:
  - source: git+https://github.com/<kit owner>/sbx-kit-playwright.git
    args:
      mcpVersion: latest
```

> [!NOTE]
> `latest` can break a create: a new server version can change an option that this kit passes, or want a system
> library from a host that the kit does not allow. The check of the kit runs with the pinned default.
> `bash tests/check.sh latest` tells you if the newest version works today.

## Network rules

Install phase only. The running agent gets none of them.

| Host | Allowed | For |
|---|---|---|
| `registry.npmjs.org` | `GET`, `HEAD` | the MCP server |
| `cdn.playwright.dev` | `GET`, `HEAD` | the browser download |
| `storage.googleapis.com` | `GET`, `HEAD` on `/chrome-for-testing-public/**` | the Playwright CDN redirects the browser build there |
| `deb.debian.org`, `dhi.io` | `GET`, `HEAD` | the apt archive of the base image, for the system libraries of Chromium |

Another kit can carry the same apt archive rule: sbx v0.55.0 takes the same rule in two kits. `sbx-kit-node` has
`registry.npmjs.org` as a runtime rule; sbx takes both kits in one sandbox.

Two blocked hosts in `sbx policy log` are known and harmless. Do not approve them:

- `playwright.download.prss.microsoft.com:443` at create. The FFmpeg download asks there first and then takes the
  Playwright CDN.
- `connectivitycheck.gstatic.com:80` at runtime, after a page with a certificate error. Chromium then tests for a
  captive portal.

## Cost

About 1 GB on the sandbox disk and about 45 s more for a create. A sandbox from a saved template keeps the disk:
the install hook finds its work done and ends at once.

## What the check proved (sbx v0.53.0, 2026-11-14)

| Fact | Proved by |
|---|---|
| The install works from an install hook with only the rules above, and the install hosts are closed afterwards | `tests/check.sh` |
| `claude mcp get playwright` says "Connected", also after 3 stops and starts | `tests/check.sh` |
| A local page loads; an allowed HTTPS host loads; a host with no rule shows the 403 of the proxy; `curl` agrees | `tests/check.sh` |
| The browser runs with its own sandbox. It refuses a page with a certificate that no authority signed | `tests/check.sh` |
| Two servers at the same time both work. No browser process stays. No new port listens, also not while the browser runs | `tests/check.sh` |
| A screenshot with no file name goes to the output folder of the kit. No file of the workspace is new or changed. Root leaves no file in `/home/agent` | `tests/check.sh` |
| The profile folder is gone when the server ends. The folder of a killed browser is gone after the next boot. The hook leaves the folder of a running browser | `tests/check.sh` |
| The register script puts a removed or a changed server entry back, also in an image with no `jq` | `tests/check.sh` |
| In a sandbox from a saved template that holds the marker and a browser folder of an older install, the install hook installs the pinned server and removes the older folder | `tests/check.sh template` |
| A wrong certificate under the kit's name in the NSS database is replaced; a broken one does not fail the boot | `tests/check.sh` |
| sbx takes this kit and `sbx-kit-node` in one sandbox | `tests/check.sh node` |
| `mcpVersion: latest` installs the newest server, and the browser works | `tests/check.sh latest` |

Not proved: an update over a real older server package. The template phase plants only the marker and a browser
folder of an older install.

## The check

`tests/check.sh` creates the sandbox `check-playwright` on the base image `sbx-stack-base`, asserts, and removes
it. It needs no secret. One phase takes 1 to 2 minutes when the images are in the local cache.

```bash
bash tests/check.sh           # the kit with the pinned server
bash tests/check.sh node      # the kit beside sbx-kit-node; needs the folder ../sbx-kit-node
bash tests/check.sh latest    # the kit with mcpVersion=latest; needs npm on your machine
bash tests/check.sh template  # the kit on a sandbox from a saved template with an older install
```

## License

MIT. See [LICENSE](LICENSE).
