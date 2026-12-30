# CodeContainer

A single-container, headless **code factory for AI agents**: Ubuntu 26.04 with
[T3 Code](https://t3.codes) driving [OpenCode](https://opencode.ai), plus a
kitchen-sink toolchain, running on hardware you own and reached over Tailscale.

The point is that agents keep working when your laptop is closed, and that they
can *show you things* even though there is no `localhost` you can see.

```
Laptop / phone
      │  Tailscale
      ▼
┌──────────────────────────── host (UnRaid) ────────────────────────────┐
│  iptables: container → tcp/22 is REJECTED (LAN + host)                │
│                                                                       │
│  ┌───────────────────────── codecontainer ─────────────────────────┐  │
│  │  T3 Code UI (:3773) ──drives──▶ OpenCode CLI                    │  │
│  │                                       └─▶ opencode serve (:4096) │  │
│  │      agents run with cwd = a project under /root/Projects           │  │
│  │                                                                 │  │
│  │  /root/Projects ◀─ bind ── /mnt/user/Projects        (rw, durable)  │  │
│  │  /tmp       ◀─ bind ── /mnt/cache/scratch/…      (wiped)        │  │
│  │  own LAN address (ipvlan)  ──▶ dev-server previews, SSH         │  │
│  │  or ports 30000-30099 ◀── published ──▶ dev-server previews     │  │
│  └─────────────────────────────────────────────────────────────────┘  │
└───────────────────────────────────────────────────────────────────────┘
```

---

## Contents

- [What it is](#what-it-is)
- [Quick start](#quick-start)
- [How it works](#how-it-works)
- [Networking](#networking)
- [Security model](#security-model)
- [Configuration](#configuration)
- [Operating it](#operating-it)
- [Agent screens and self-check](#agent-screens-and-self-check)
- [Capabilities and sidecars](#capabilities-and-sidecars)
- [Releasing a container](#releasing-a-container)
- [Pairing a device](#pairing-a-device)
- [VS Code over SSH](#vs-code-over-ssh)
- [What's inside](#whats-inside)
- [Building the image](#building-the-image)
- [Repository layout](#repository-layout)
- [Gotchas](#gotchas)

---

## What it is

Two things worth understanding before deploying:

**T3 Code is not an agent.** It is a *control surface* — a web/desktop/mobile UI
that orchestrates provider CLIs (Codex, Claude, Cursor, Grok, OpenCode). It ships
none of them. Here it drives **OpenCode**, which is the actual agent.

**There is no `localhost` you can see.** The container runs on a remote box, so
"open it in a browser" is meaningless. Agents show you work by binding `0.0.0.0`
on a port. With published ports that must be in **30000-30099**; with its own LAN
address (below) any port works. Either way you open
`http://<PREVIEW_HOST>:<port>` — the name that reaches the container, not the
public T3 hostname. Ports are direct (no reverse proxy), so HMR and websockets
behave normally.

## Networking

There are two ways to reach the container, and they change what agents may bind:

**Published ports (default).** `compose.example.yaml` publishes 30000-30099 to
the host. Agents stay in that range; `preview` filters to it, and anything bound
to `127.0.0.1` is flagged because it is unreachable from your machine.

**Its own LAN address (ipvlan/macvlan).** Give the container a static address and
it behaves like a host: any port, no `ports:` block, no mapping range. This is
what the full setup uses — SSH on 22, demos on any port, Dolphin over SFTP.
`compose.ipvlan.yaml` is an overlay for that:

```bash
docker network create -d ipvlan \
  --subnet=192.168.0.0/24 --gateway=192.168.0.1 \
  -o parent=br0 -o ipvlan_mode=l2 br0

docker compose -f compose.yaml -f compose.ipvlan.yaml up -d
```

Keep the container attached to its normal bridge network as well, so a reverse
proxy and the deploy sidecar still reach it by name. Set `PREVIEW_HOST` to the
name that resolves to that address; with `PORT_BASE`/`PORT_END` unset, `preview`
treats every listening port as reachable.

What bites with an own address:

- the **host cannot reach it** (kernel isolation), so test from another machine
- host-side firewall rules no longer see its traffic — egress filtering has to
  happen inside the container
- it sits directly on the LAN, so every port it binds is exposed to that subnet

## Quick start

On the host (this is a Linux/Docker host; UnRaid is the reference environment):

```bash
git clone https://github.com/ShadyHippo/CodeContainer.git /mnt/user/appdata/codecontainer
cd /mnt/user/appdata/codecontainer

cp compose.example.yaml compose.yaml     # compose.yaml is gitignored - see below
$EDITOR compose.yaml                     # set PROJECTS_DIR, scratch path,
                                         # BIND_IP, PUBLIC_HOST, GH_TOKEN

mkdir -p /mnt/cache/scratch/codecontainer   # create BEFORE first up (see Gotchas)
make preflight                              # must pass - checks paths, ports, bind IP
make up                                     # first build takes 15-40 min

make egress-apply                           # block SSH egress (run as root)
docker compose exec code opencode auth login   # first run, once
```

Then pair your devices — see [Pairing a device](#pairing-a-device).

If `make` isn't installed: run `./scripts/preflight.sh`,
`docker compose up -d --build`, and `./scripts/no-ssh-egress.sh apply` directly.

**First boot prepares the fast-moving tooling, with network access required.**
Everything that changes often is deliberately not baked into the image, so
updating it never needs a rebuild or redeploy. Startup order is:

1. **mise tooling** — Rust, Go, gopls/goimports/dlv, rust-analyzer, uv, bun,
   deno, typst, lua-language-server and the Node JS CLIs/LSPs — is installed
   into the `/mise` bind mount by a bounded synchronous `mise install` first
   (can take minutes on first boot; `MISE_SYNC_TIMEOUT` default `120`, TERM +
   15s kill-after, non-fatal). If that fails or times out, startup continues
   with a provisioning marker (`/tmp/codecontainer-mise-provisioning`, wiped on
   start) and a full background retry runs with `MISE_INSTALL_TIMEOUT` default
   `1800` (TERM + 30s kill-after). The marker holds `pending` during retry,
   clears on sync/retry success, or becomes `failed` if the retry also fails;
   manual `mise install` does not clear the marker itself (the next successful
   sync/retry or a restart does), and startup clears stale markers before the
   install guards. The agent-rules tooling block is rendered once synchronously
   after the bootstrap, before T3 starts; while the marker exists `tooling`
   reports pending or failed state with remediation. Automatic
   `mise up` is **opt-in** (`MISE_AUTO_UPGRADE=1`; default `0`) because it
   replaces all unpinned `latest` tools as root; when enabled it runs in the
   background after startup (including first boot, after any retry) with
   `MISE_UPGRADE_TIMEOUT` default `900` and refreshes the block again. The
   default update path is manual `mise up` inside the container — no image
   rebuild.
2. **OpenCode 2** installs with npm into the `~/.local` bind mount (where T3
   expects a provider CLI and can update it itself via Settings → Providers;
   override the first-boot version with `OPENCODE_CHANNEL`).
3. **T3 Code** installs `t3@${T3_VERSION:-latest}` with npm into the same
   persistent prefix (`npm install -g --prefix ~/.local t3@latest` updates it
   durably). Installs/upgrades are staged, validated, and rolled back if
   anything fails, keeping an existing working install; `latest` requires a
   stable release (an installed nightly/preview prerelease is replaced with
   stable), and an explicitly changed `T3_VERSION` is reconciled on boot. The
   startup recovery also restores a complete or package-only backup
   (reconstructing `bin/t3` from `package.json` if needed) and prunes stale
   `.t3-work.*` dirs after an interrupted upgrade; validation failures roll the
   package back to the retained backup. The first
   `t3 serve` also downloads the T3 runtime binary from GitHub into
   `/root/.t3code/runtime` (persisted, so a first boot needs network and later
   starts reuse it). `T3_CHANNEL` overrides the launch command via `npx` and
   skips the T3 npm install entirely. New images do not bake T3 into
   `/usr/local/bin`; `~/.local/bin/t3` is first on PATH. On upgrade from an old
   image, a legacy baked `/usr/local/bin/t3` may still exist until the next
   rebuild while the entrypoint installs the persistent copy into `~/.local`
   (which PATH resolves first).
4. **Services start**: sshd, the OpenCode HTTP server and T3 Code. The compose
   healthcheck uses `start_period: 1800s` so first-boot npm installs, the
   synchronous mise bootstrap and the first T3 runtime download are not marked
   unhealthy.

OpenCode is **not** managed by mise. T3 reports version-manager installs as
"Update available" but classifies them as manual and cannot update them, so
OpenCode stays npm-global where T3 can drive it. The mise tools (including
rust/go) are fine under mise because T3 never touches them, and manual `mise up`
keeps them current without a rebuild. Rebuilds remain for the base image, apt
packages/security updates, Node, Playwright + browsers, clangd and helper
scripts.

## How it works

**Ports**

| Port(s)       | What                          | Notes                          |
| ------------- | ----------------------------- | ------------------------------ |
| `30000-30099` | app previews                  | published-port mode only; with its own LAN address *any* port works |
| `3773`        | T3 Code UI                    | pairing token = password       |
| `4096`        | OpenCode HTTP API             | bonus; T3 uses the CLI; often disabled |

Everything else published is bound to `BIND_IP` — **set it to your Tailscale IP**
or nothing is reachable from off-host. It defaults to `127.0.0.1`.

**Storage**

| Container path        | Kind     | Purpose                                    |
| --------------------- | -------- | ------------------------------------------ |
| `/root/Projects`          | bind, rw | your projects — the **only** host path      |
| `/tmp`                | bind     | big disk scratch, wiped between sessions   |
| `/secrets`            | bind, ro | sshd `authorized_keys`; **not** where `GH_TOKEN` lives |
| `/root/.config`       | volume or bind mount | opencode config, `gh`, global git config, mise global config |
| `/root/.local`        | volume or bind mount | OpenCode, T3 Code and agent-installed tooling (survives rebuild) |
| `/mise`               | volume or bind mount | mise-managed toolchains and LSPs (survives rebuild) |
| `/root/.t3code`       | volume or bind mount | T3 Code state and downloaded runtime versions |
| `/root/go`, caches    | volume   | go / npm / cargo / pip caches              |

**The "where am I" trick.** Agents have no idea they're in a remote container
with no localhost and no Docker. `config/AGENTS.md` is baked into the image and
seeded on startup into every harness's global rules file
(`~/.config/opencode/AGENTS.md`, `~/.codex/AGENTS.md`, `~/.claude/CLAUDE.md`),
so every session starts knowing the terrain. A rebuilt image refreshes it while
the copy is still ours; a file you edited is left alone from then on. The
toolchain block inside it is rendered from live state by `bin/tooling`, so it
never drifts out of date.

## Security model

The container is given as little as possible, because the same host holds
irreplaceable data.

- **One host path for your code, read/write:** `/root/Projects`. State and
  cache bind mounts are operational (config, t3code, local, caches, scratch) and
  do not expose any other host data.
- **State files are world-writable on the host.** The default `UMASK=0000`
  applies to everything the container writes, including the state bind mounts;
  `/root` itself is `700`, so no other uid can traverse to them, and sshd
  forces `0700`/`0600`. If you keep a credential in one of those mounts (for
  example `~/.config/discforge/tmdb_token`), `chmod 600` it.
- **No Docker socket, no DinD.** The container cannot create, start, stop or
  even see other containers. It *can* build and push images with `buildah`,
  which needs no daemon — so you get image building without handing over
  control of your host's containers (and without the socket, which would be
  equivalent to root on the host).
- **Inbound SSH is key-only, and off until you provide a key.** `openssh-server`
  is installed so VS Code Remote-SSH and T3's SSH environments can reach the
  container. The entrypoint starts sshd only when a public key exists in
  `/secrets/authorized_keys` (or `SSH_AUTHORIZED_KEYS`); passwords and
  keyboard-interactive auth are disabled and root is `prohibit-password`.
  Dropbear stays pinned out. `/secrets` is for **public keys only**: it is
  mounted read-only, nothing reads anything else from it, and the entrypoint
  reports any other file it finds there on boot.
- **The browser is not root.** Chromium runs as the unprivileged `browser` user
  through the `chromium` wrapper, so it keeps its renderer sandbox (root cannot
  sandbox at all) and a compromised renderer cannot read `GH_TOKEN`,
  `~/Projects` or `~/.t3code`. Per-session screen browsers launched by
  `desktop-mcp` run under a distinct unprivileged numeric uid per screen, so
  one screen's browser profile/cookies are isolated from another's. Playwright
  launched directly from Node still runs as root; use the wrapper for anything
  you do not trust.
- **SSH egress blocked at the host.** `scripts/no-ssh-egress.sh` REJECTs
  container → tcp/22 and tcp/2222 in both `DOCKER-USER` (*other* LAN machines)
  and `INPUT` (*the host itself*). Compose cannot express this — egress
  filtering is not a Docker feature. This filters *routed* traffic: an
  ipvlan/macvlan container bypasses it entirely (see [Gotchas](#gotchas)).
- **Inbound is the published range (or every port, on its own LAN address) plus SSH.** `no-new-privileges: true`, and `NET_RAW` is dropped: raw sockets would let a compromised process sniff and ARP-spoof the segment, which in ipvlan/host mode is the whole LAN. The cost is that `ping` and `tcpdump` no longer work.
- **Git over HTTPS only**, authenticated by `GH_TOKEN` via git's credential
  helper. `GH_TOKEN`/`GITHUB_TOKEN` are read from the environment only — there
  is no file or `/secrets` fallback.

**What this does not protect against:** the agents hold your GitHub token and
your OpenCode subscription, and they can read and write everything under
`/root/Projects`. Being root inside the container is by design (the host is
root-only), and container escape is bounded by the kernel, not by anything here.

### The apt pin is best-effort, not a guarantee

An agent is root inside the container: it can delete a pin file, install another
SSH server, or `curl` a static `ssh` binary. Blocking egress at the host
(`make egress-apply`) is the part that actually holds. That rule does not survive
an UnRaid reboot unless you add it to `/boot/config/go`, and it must be
re-applied after a `docker compose down/up` because the bridge subnet can
change. It also only sees routed traffic — an ipvlan/macvlan container leaves
through the NIC and skips netfilter, so if you give the container its own LAN IP
you must filter inside the container instead.

## Configuration

**There is no `.env`.** Everything lives in `compose.yaml`, edited in place.

`compose.yaml` is **gitignored on purpose**, because it holds your PAT in
plaintext and your real host paths. The committed template is
`compose.example.yaml`:

```bash
cp compose.example.yaml compose.yaml   # or: make init
```

> **This repository is public. Never commit `compose.yaml`.** `make init` refuses
> to overwrite an existing `compose.yaml`, so pulling a newer template can't
> clobber your token.

Key settings:

| Setting                | Meaning                                              |
| ---------------------- | ---------------------------------------------------- |
| `PROJECTS_DIR`         | the one rw host path (`/root/Projects`)                  |
| scratch bind           | big disk scratch, kept off Docker storage            |
| `BIND_IP`              | interface to publish on — your Tailscale IP          |
| `PUBLIC_HOST`          | host part of pairing links (T3 Code UI, port 3773)   |
| `PREVIEW_HOST`         | address or name used for demo links. Set it to the container's own LAN address (ipvlan/macvlan) or a name that resolves to it; if unset, `preview` detects the container's default-route address |
| `GH_TOKEN`             | GitHub PAT for `gh` and git push over HTTPS          |
| `SCRATCH_WIPE_ON_START`| wipe `/tmp` on start (default `1`)                   |
| `DISCFORGE_WORK`       | encoder scratch for disc rips: a pool with room for two copies of the biggest title. Never `/tmp` (wiped on start) |
| `UMASK`                | umask for everything the container writes (default `0000` → dirs `777`, files `666`, so a sibling `nobody:users` container can move them; set `0022` for root-only output) |
| `T3_CHANNEL`           | runtime T3 Code channel override: empty (persistent npm-global build in `~/.local`), `latest` (stable), `nightly`, or a pinned version (e.g. `0.1.0`). Launches via `npx` without an image rebuild and skips the first-boot persistent T3 install |
| `T3_VERSION`           | build arg / env for the T3 Code version installed into `~/.local` on first boot (default `latest` = stable; explicit changed values are reconciled on boot via staged swap; `latest` replaces any installed prerelease with stable). Set to `nightly` for nightly builds |
| `MISE_AUTO_INSTALL`    | install the tools in `/etc/mise/config.toml` into `/mise` on boot (default `1`; `0` skips synchronous install, background retry and upgrade) |
| `MISE_AUTO_UPGRADE`    | opt-in: run `mise up` in the background after startup, including first boot, to refresh all unpinned `latest` tools (default `0`; set `1` to enable) |
| `MISE_SYNC_TIMEOUT`    | seconds allowed for the synchronous boot `mise install` before TERM (plus 15s kill-after; default `120`); failures continue startup and retry in background |
| `MISE_INSTALL_TIMEOUT` | seconds allowed for the background retry of `mise install` before TERM (plus 30s kill-after; default `1800`; first boot compiles Go tools) |
| `MISE_UPGRADE_TIMEOUT` | seconds allowed for background `mise up` before TERM (plus 30s kill-after; default `900`) |
| `SHM_SIZE`             | shared memory for headless browsers (default `4gb`)  |
| `ENABLE_SSH`           | start the key-only sshd for Remote-SSH (default `1`; off until a key is present) |
| `SSH_AUTHORIZED_KEYS_FILE` | public keys for sshd, default `/secrets/authorized_keys` |

## Durable installs (agents and you)

The image ships a large toolchain (see [What's inside](#whats-inside)), but anything
an agent adds at runtime has to land in a **bind-mounted, persistent location**
or it vanishes on the next rebuild. The rules:

| Kind of tool | Durable location | How |
| ------------ | ---------------- | --- |
| Node / JS    | `/root/.local` (bind mount) | `npm install -g <pkg>` — `NPM_CONFIG_PREFIX=/root/.local` is set, and `~/.local/bin` is first on `PATH`. OpenCode, T3 Code and agent-installed npm globals live here |
| Python       | project venv or `/root/.local` | `uv venv && uv pip install ...` inside the project (preferred), or `pip install --user` |
| Rust / Go / Java / .NET and mise tools | `/mise` (bind mount) | System defaults from `/etc/mise/config.toml` are installed on first boot; update with `mise up`. Projects pin their own with `mise use rust@stable`, `mise use java@21`, etc. (`mise.toml` / `.tool-versions`) |
| Other binaries (static builds, HandBrake, …) | `/root/.local/bin` or the project dir | download/extract there; it is already on `PATH` |
| 3D/GUI apps (Blender, OrcaSlicer, OpenSCAD, FreeCAD) | `/root/.local/opt` | `install-3d <tool>` installs the latest into `~/.local/opt/<tool>-<version>/`, links ~/.local/bin/<tool>, and keeps the previous version. No image rebuild; AppImages are extracted, so no FUSE is needed |
| apt packages (`apt-get install`) | **not durable** | lands in the container layer; fine for "right now", lost on rebuild. Add to the Dockerfile if you want it permanent |

Tool versions do not need an image rebuild: mise-managed tools update with
plain `mise up` (all configured tools) or a backend-qualified single tool such
as `mise up aqua:astral-sh/uv`, `mise up npm:pnpm` or
`mise up go:golang.org/x/tools/gopls` (`mise up uv` / `mise up pnpm` are
no-ops because config keys are backend-qualified). Automatic boot upgrade is
opt-in (`MISE_AUTO_UPGRADE=1`); OpenCode/T3/other npm globals update with
`npm install -g --prefix ~/.local <pkg>@latest`, and GUI apps with `install-3d`.
Rebuild for base/apt/security updates, Node, Playwright and browsers, clangd,
the X/screens stack or helper scripts.

**GUI apps get a screen, not an image update.** Each agent session gets a
private X display on its first `desktop-mcp` tool call; `screen_info` returns
the exact `export DISPLAY=:N` and, when Xauth is active, `export
XAUTHORITY=...` lines plus a noVNC URL. The shared `desktop` CLI remains a
throwaway X session (`Xvfb` + `openbox` + `x11vnc`) served through noVNC on a
reachable port. The image only carries the X/VNC plumbing; the apps themselves
stay in `~/.local/opt` and update with `install-3d`. The `desktop` skill holds
the workflow.

**Disc rips → Jellyfin is a supported path**, not something an agent has to
improvise. `discforge` probes a title, classifies it with `idet` (progressive /
telecined / interlaced video), encodes with the right filter chain, and then
*audits* the result against its source — frame count, fps, residual interlacing,
track preservation, freezes, and VMAF or XPSNR. A transcode that misses the bar
is retried, then quarantined; it never lands in the library silently. The
`organize-rips` skill carries the workflow, thresholds and naming rules, and ARM's
output is mounted read-only as the input directory.

The image includes `ffmpeg` (distro build: VAAPI, x265, SVT-AV1, AV1) and
`ffmpeg-vmaf` (a separate score-only build with libvmaf, because the distro
package ships without it). Encoding uses the former; VMAF scoring uses the
latter. No HandBrake: it hides the filter chain, and the audit needs to know
exactly what was applied.

Agents are root inside the container, so `apt-get` works directly — but prefer
the durable routes above unless the tool is genuinely a system package.

## Operating it

```bash
make preflight       # validate paths, ports, bind IP before deploying
make up / down       # start / stop
make logs            # follow logs
make shell           # shell into the container
make preview         # list live dev servers as host-reachable URLs
make notes           # print the agent house rules
make egress-apply    # block SSH egress (run as root)
make egress-status   # verify the block
make scratch-sweep   # clear scratch (only when the container is stopped)
```

**Scratch** is cleared two ways: on every container start (so a crashed build's
leftovers never linger), and by `scripts/scratch-sweep.sh`, which only runs while
the container is **stopped** — schedule it with UnRaid's User Scripts plugin.
Wipe-on-stop is deliberately *not* used: the entrypoint `exec`s T3 Code, so traps
never fire, and there is no cleanup on `SIGKILL`/OOM anyway.

The scratch wipe refuses to run unless it is pointed at a real mountpoint, and
refuses `/`, `/root` and `/root/Projects` by name — so a misconfigured path
cannot delete your
projects.

## Agent screens and self-check

Each agent session can have its own private screen without a shared desktop:
the `desktop-mcp` stdio MCP server exposes `screen_info`, `screenshot`,
`click`, `move`, `drag`, `type_text`, `key`, `scroll`, `windows`, `open_url`,
`launch` and `wait`. On the first desktop tool call it creates a 1440x900 X
display `:100+n` (Xvfb + openbox + x11vnc + websockify/noVNC, with a per-space
Xauthority cookie unless Xauth falls back to `-ac`; the screen browser runs
under a distinct unprivileged numeric uid per screen). Screens are created only
by `desktop-mcp`; the `screens` CLI lists, stops, views and runs the daemon.

**Lifecycle.** OpenCode shares one MCP process across sessions, so a T3 or
OpenCode session ending does **not** immediately destroy its screen. Idle TTL
(30 min default; `CODECONTAINER_SCREEN_TTL` seconds, `0` disables idle expiry)
measures MCP tool inactivity plus active viewer connections to the screen's
VNC/web port. A running GUI app with no MCP tool calls or viewers is still
idle and can be reaped after TTL — call `screen_info` (or any desktop tool) to
refresh it, or set `CODECONTAINER_SCREEN_TTL=0` to keep it. With `TTL=0`,
screens persist until MCP process exit, LRU eviction, manual `screens stop
<n>`, or daemon stop. Other teardown paths: LRU eviction when live screens
exceed 32 (`CODECONTAINER_MAX_SCREENS`), MCP process exit, daemon stop, and
`screens stop <n>`. Tool replies note when a screen is new, reclaimed or
evicted.

**OpenCode wiring.** The entrypoint registers the server as `desktop` in the
OpenCode V2 global config under `mcp.servers.desktop`:

```jsonc
"mcp": {
  "servers": {
    "desktop": { "type": "local", "command": ["/usr/local/bin/desktop-mcp"] }
  }
}
```

It adds the entry with `opencode mcp add desktop --global --
/usr/local/bin/desktop-mcp` only when no desktop entry exists, so comments and
unrelated settings are preserved and an existing custom or disabled entry is
never overwritten. Verify with `opencode mcp list` or `/mcps`; to add it by hand
on another checkout, run that same `opencode mcp add` command. OpenCode exposes
tools as `<server>_<tool>` (for example `desktop_screen_info`), grouped under
the server in Code Mode. Claude Code and Codex are not installed in the image;
if you add either, register the same stdio command (`claude mcp add --scope
user desktop -- /usr/local/bin/desktop-mcp`, or `[mcp_servers.desktop]` with
`command = "/usr/local/bin/desktop-mcp"` in `~/.codex/config.toml`).

**Shells and session keys.** Shells start headless.
`/etc/codecontainer/agent-shell.sh` (set as `BASH_ENV`) is sourced by
non-interactive bash only and finds the session key in order:
`CODECONTAINER_SESSION_KEY`, `OPENCODE_SESSION_ID`, `CLAUDE_CODE_SESSION_ID`,
`CODEX_THREAD_ID`, `T3_THREAD_ID` (`CODECONTAINER_AGENT` disambiguates nested
agents). OpenCode sends the session ID in each MCP call
(`_meta["ai.opencode/sessionID"]`), so the screen key normally matches
`OPENCODE_SESSION_ID` in shell tools. Once a screen exists for that key in
`/tmp/codecontainer-screens/by-key/`, matching bash shells export both its
`DISPLAY` and, when Xauth is active, its `XAUTHORITY`
(`spaces/<n>/Xauthority`). If the MCP process and shell have no matching key,
the hook leaves `$DISPLAY` and `$XAUTHORITY` unset; call `screen_info` and run
**both** exact export lines it returns (`export DISPLAY=:N` and `export
XAUTHORITY=...`), or prefix commands with `DISPLAY=:N XAUTHORITY=/path
app`, as the reliable path. `XAUTHORITY` is returned only when Xauth is
active; if `xauth` is unavailable the daemon falls back to unauthenticated
`Xvfb -ac`, logs a warning (`doctor` warns), and the reply omits `XAUTHORITY`
(only `DISPLAY` is needed; degraded).

`CODECONTAINER_DISPLAY` overrides `DISPLAY` for the shell hook only (for
example to point shell commands at a shared `desktop` display); it does not
supply `XAUTHORITY` and does not retarget `desktop-mcp`, which always uses
per-session screens. `CODECONTAINER_SCREEN` is the hook's guard so `env -u
DISPLAY` sticks.

**Screens CLI and viewer.** State lives in `/tmp/codecontainer-screens`
(override `CODECONTAINER_SCREENS_DIR`, mode 0700): `ctl.sock`, `by-key/<key>`,
`spaces.json` and per-screen runtime dirs. `CODECONTAINER_SCREEN_TTL` (seconds,
default 1800; `0` disables idle expiry) measures MCP tool inactivity plus
active viewer connections to the screen's VNC/web port;
`CODECONTAINER_MAX_SCREENS` (default 32) caps live screens with LRU eviction.
With `TTL=0` screens persist until MCP process exit, LRU eviction, manual
`screens stop <n>`, or daemon stop. Per-session screen browsers get distinct
managed numeric uids/gids from the `CODECONTAINER_BROWSER_UID_BASE` range
(default `30000`, 160 slots, valid base `1000..1999995904`); set another base
if that range conflicts with existing accounts or processes. `doctor` checks
that at least one slot is free.

```bash
screens list [--json]   # live screens: n, display, key, label, ports, noVNC URL, cwd
screens view [--port N] [--token TOKEN]  # run viewer (execs screens-view)
screens stop <n>        # stop one screen (stuck/owned); --all stops every screen
screens daemon          # run the screens daemon in the foreground
screens --help
```

`screens view` (execs `screens-view [--port N] [--token TOKEN]`) serves the
picker on `0.0.0.0` and prints a reachable URL with the token in the URL
fragment (`http://host:port/#token=...`). The token can also come from
`CODECONTAINER_VIEW_TOKEN`; `--token` overrides it. Run the viewer in the
background/tmux and open that **printed URL** in a Preview tab. `/` and
`/static/*` are public and contain no secrets; the page's JS moves the
fragment token into `sessionStorage`, strips it from the address bar, and
calls `/spaces.json` and `/status.json` with `Authorization: Bearer <token>`
(401 without it). No cookies are used. Framing is allowed so the T3 Preview
pane can embed the viewer. Each live screen's noVNC URL carries its random
per-space VNC password in the URL fragment (the same scheme as `desktop`);
`screen_info` returns that URL. Treat viewer tokens and noVNC URLs as secrets
and stop the viewer when done. The `desktop` CLI still provides a shared
throwaway session for manual use (plain HTTP, random per-session password in
the URL fragment; keep it short-lived). For shell commands on that shared
display, set `CODECONTAINER_DISPLAY=:N` (shell hook override only; the shared
desktop does not use Xauth; MCP tools still use per-session screens). The
`desktop` skill covers both workflows.

`doctor` is a read-only self-check (no network calls, no persistent state
changes; its daemon `ping` is a read-only socket probe), grouped by category
(binaries, mise, screens, MCP (`[mcp]`), browser, media/VMAF, GPU, buildah, SSH,
resources, env) with `PASS`/`WARN`/`FAIL` lines and a summary. Binary checks
for mise-provisioned tools (`go`, `cargo`, `rustc`, `pnpm`, `bun`, `deno`,
`typst`) only WARN when absent (check `mise install`); `java` is per-project
only and its WARN points at `mise use java@21`; baked tools still FAIL. The
`[mise]` group checks the `mise` binary, that the `/mise` data dir is a
writable mountpoint (WARN if it is writable but not a mount, since tools would
not survive a rebuild), parses the active global mise config(s) with `tomllib`
and compares configured `[tools]` keys against the offline installed set
(`MISE_OFFLINE=1 mise ls --global --installed --json`), reporting PASS only when
all configured tools are installed and WARN with installed/expected counts plus
missing names otherwise (also WARN on config parse errors or no configured
tools). A pending provisioning marker WARNs in progress. A failed marker still
runs the same completeness check: `PASS` notes that all configured tools are
installed and the failed marker is stale if complete, otherwise `WARN` reports
missing tools with remediation to run `mise install` then restart (or remove
the marker). `doctor` is read-only and never removes the marker itself. It
also checks the X
tools, `xauth` (and `-ac` fallback warnings), `setpriv`, the legacy `browser`
wrapper account, per-space browser uid range/free-slot availability
(`CODECONTAINER_BROWSER_UID_BASE`), state-dir ownership/mode, a hardened
`spaces.json` read (no symlinks/FIFOs, owner check), daemon `ping`, the
`BASH_ENV` hook (regular-file/symlink/owner checked), and whether
`desktop-mcp` is registered in the OpenCode config. `doctor --json` prints
`{checks, summary}` and it exits non-zero only when a check fails.

If the desktop tools do not appear in OpenCode, check `opencode mcp list` or
`/mcps`, confirm `mcp.servers.desktop` (or run the `opencode mcp add` command
above), and run `doctor`; a server added after a session opened may need
`/reload` or a fresh session, while config edits otherwise reload
automatically. On a pre-rebuild container `/usr/local/bin/desktop-mcp` is not
installed yet, so `opencode mcp list` can report the server failed until the
image is rebuilt. If `$DISPLAY` or `$XAUTHORITY` is empty in a shell, call
`screen_info` and run **both** export lines it returns; an `Authorization
required` or `BadAccess` X error means `XAUTHORITY` is missing or from another
screen. If `XAUTHORITY` is absent, Xauth fell back to `-ac` (see `doctor`);
only `DISPLAY` is needed in that degraded mode. A screen reaped after idle TTL
simply gets recreated on the next tool call; set `CODECONTAINER_SCREEN_TTL=0`
to keep it. If per-session screen browsers fail to allocate a uid (`no free per-space
browser uid`), check `doctor`'s browser uid range result and set
`CODECONTAINER_BROWSER_UID_BASE` to a valid conflict-free range (default
`30000`). If the viewer returns 401, open the exact printed URL with its
`#token=...` fragment; API calls need `Authorization: Bearer <token>` (check
`--token` / `CODECONTAINER_VIEW_TOKEN`).

## Capabilities and sidecars

Agents should discover capabilities from the environment, not from the user.
Two live entry points cover the sidecars on the internal Docker network; both
are tokenless by design and must stay on trusted internal networks with no
published ports:

```bash
curl -s http://docker-deploy:9000/scripts        # allowlisted deploy scripts
curl -s http://docker-deploy:9000/capabilities   # capabilities/v1 manifest
curl -s http://agent-hardware-control-bridge:9000/capabilities
curl -s http://agent-hardware-control-bridge:9000/health
```

Only containers that grant the agent actions outside the sandbox expose
`GET /capabilities` with the same `capabilities/v1` schema — `{schema,
service, version, auth, health, capabilities: [{name, summary, actions,
endpoints, limits}]}` — and keep `/health` as a healthcheck with a link to it.
`code-relay`, `agent-sandbox-port-forward`, NPM and Hermes/`hermes-model-relay`
are plumbing/host infrastructure, not agent capability providers, and are
listed below only for reachability context. Both capability endpoints were
redeployed and live-tested on 2026-12-30 (`HTTP 200`, `capabilities/v1`,
version `1.1.0`); DockerDeploy rejects `POST /run/agent-hardware-control-bridge`
with 403 reserved.

| Service | Address | Capability | Repo / host location | DockerDeploy script | Auth |
|---|---|---|---|---|---|
| docker-deploy | `http://docker-deploy:9000` | Allowlisted host deploy scripts (`GET /scripts`, `POST /run/<name>`) | `DockerDeploy` (this host stack) | none for itself | none |
| agent-hardware-control-bridge | `http://agent-hardware-control-bridge:9000` | Optical drives (tray/speed/read-only SCSI/USB reset), read-only B580 state, fixed B580 wedge reset | `/root/Projects/agent-hardware-control-bridge` | **never** — operator-managed privileged container; no script, user only | none |
| code-relay | `http://code-relay:8080` | Caddy proxy to `codecontainer:3773` (T3; `X-Forwarded-Proto: https`) | host container, no repo under `Projects` | n/a — plumbing, not agent-callable | none |
| hermes-model-relay | `http://hermes-model-relay:8090` | HAProxy relay for Hermes to the model endpoint | host container, no repo under `Projects` | n/a — plumbing, not agent-callable | none |
| hermes | not on this container's network; UI `https://hermes.datahippo.top` | Hermes agent gateway/webapp (`:9120` behind NPM) | setup in `/root/.t3code/scratch/2026-12-26-say-hi-3ad19b85/hermes-setup/` | n/a — host-user infrastructure | own Nous sign-in |
| Nginx Proxy Manager | host only | TLS for `t3code.datahippo.top` and `hermes.datahippo.top` | host container | n/a — host infrastructure | admin UI host-side |
| agent-sandbox-port-forward | no HTTP listener; LAN `192.168.0.25` | All-port IPv4 DNAT to `codecontainer` | `/root/Projects/agent-sandbox-port-forward` | n/a — plumbing, not agent-callable | none |
| automatic-ripping-machine | `http://automatic-ripping-machine:8080` (not resolvable at 2026-12-30 audit) | Disc rip jobs/logs/UI | `/root/Projects/automatic-ripping-machine` | capability provider; missing network attachment + `/capabilities` | JSON API unauthenticated; UI login configurable |

### Host-side pieces that are still missing

These cannot be added from inside the container (`/scripts` is read-only and the
host compose files are not mounted):

1. **Allowlisted deploy scripts** on Tower in
   `/mnt/user/appdata/docker_projects/DockerDeploy/scripts/` (root-owned `0755`).
   The live allowlist is `acnh, codecontainer, easyedit, fix-scripts,
   musicscan, ping`. No script exists or should exist for the bridge or
   plumbing. If another non-privileged stack should be agent-deployable, add
   the same shape with its own stack directory:

   ```bash
   #!/bin/bash
   set -euo pipefail
   cd /mnt/user/appdata/docker_projects/<stack>
   docker compose pull
   docker compose up -d
   ```

   **Never create a script for `agent-hardware-control-bridge`:** it is a
   privileged container managed only by the user; DockerDeploy also refuses the
   reserved names `agent-hardware-control-bridge` and `optical-control` with
   403. Agents must never restart, recreate, stop or redeploy it. Caddy,
   port-forward, Hermes and NPM are plumbing/host infrastructure, not agent
   capability providers, so they don't need scripts for agent use either.
   After editing run `curl -s -XPOST http://docker-deploy:9000/run/fix-scripts`
   to restore root ownership/modes; no DockerDeploy restart is needed.

2. **No `/capabilities` needed for plumbing** (`code-relay`,
   `agent-sandbox-port-forward`, NPM, Hermes/`hermes-model-relay`): they are not
   agent-callable capability providers. Only ARM is a real out-of-sandbox
   capability provider still missing an endpoint.

3. **ARM network attachment** — attach the ARM container to the CodeContainer
   network (or add its network alias) so `automatic-ripping-machine:8080`
   resolves from this container; then add a `/capabilities` route.

Current verifiable state (re-checked 2026-12-30 after redeploy): both sidecar
`/capabilities` endpoints are live (`capabilities/v1`, version `1.1.0`); the
B580 at `0000:0a:00.0` is still present but unbound from `xe` (`power_state:
D3cold`) with no `/dev/dri` nodes; no local model server is listening (`Strata`
8090, `qwen-local` 8123, `image-gen` 5199 closed); `hermes-model-relay:8090`
accepts TCP but gives no HTTP response while its backend is down;
`automatic-ripping-machine` does not resolve. Re-check rather than assuming any
of these.

## Releasing a container

The agent container has **no Docker socket**, by design: anything with the
socket can become root on the host, and the agent is the least trustworthy
process on the box — it reads untrusted code, web pages and issue text. A prompt
injected into it must not be one `docker run --privileged` away from your files.

Releases are handed to a sidecar instead: **[DockerDeploy](https://github.com/ShadyHippo/DockerDeploy)**.
It owns the socket, listens only on an internal Docker network, and will run
nothing except the scripts you wrote and dropped in its `scripts/` directory.

```bash
curl -s http://docker-deploy:9000/scripts              # what is callable
curl -s http://docker-deploy:9000/capabilities         # manifest
curl -s -XPOST http://docker-deploy:9000/run/easyedit  # run one
```

### Why a sidecar instead of a socket

- the socket is root-equivalent; a script allowlist bounds the *capability* to
  "pull and recreate this named stack", which is all a release needs
- nothing new is published: the endpoint is reachable by container name only, so
  it is not exposed to the LAN, the tailnet or the internet
- adding a service is one audited file, not a new permission for the agent
- the agent cannot add or edit scripts — `scripts/` is mounted read-only and the
  server checks ownership, mode and symlinks on every request

### Setup

1. Clone and start DockerDeploy on the host — its README has the commands.
2. Put this container on its network (below).
3. Write `scripts/<name>.sh` for each stack, `chmod 755`, done. No restart.
4. Release with `curl -XPOST http://docker-deploy:9000/run/<name>`.

```yaml
services:
  code:
    networks:
      default: {}
      deploy-net: {}

networks:
  deploy-net:
    external: true
```

A run with no new image is a no-op, because compose compares image IDs and only
recreates what changed. `codecontainer` recreates this container, so it ends the
session that asked for it — call it last.

### Shipping a change: the `send-it` skill

Agents get a `send-it` skill that does the whole loop — verify, council review,
commit, push, build, push the image, deploy — and settles the thread on
success. Its subset `prep-it` runs the same preparation — verify plus council —
and stops before the commit for the user's review. Both are seeded
into `~/.config/opencode/skills`, `~/.codex/skills`, `~/.claude/skills` and
`~/.agents/skills` from `config/skills/`.

`organize-rips` is seeded the same way, and is the one that turns a directory of
ARM rips into an audited Jellyfin library: `discforge` does the probing,
classification, encoding and gating, while the skill carries the naming rules,
quality thresholds and the "what to do when the audit fails" decisions.

The work is split so the deterministic half is testable:

```bash
ship                # build + push :latest and :<sha>, deploy after 120s
ship --no-deploy    # build and push only
ship --dry-run      # show the plan
ship --status       # read the last deploy; non-zero on a mismatch
```

`ship` refuses to run unless the worktree is clean and HEAD is already on
origin, because the image has to correspond to a real commit.

**The deploy is delayed and the verification is deferred, on purpose.** The
sidecar recreates this container, which kills the session, so nothing inside
the old container can watch the new one start. Instead:

- `ship` bakes the commit into the image (`--build-arg GIT_SHA`) and writes
  `~/.config/codecontainer/pending-deploy`;
- the entrypoint compares that marker with the commit baked into the running
  image on the next boot and appends `verified sha=…` or
  `MISMATCH expected=… running=…` to `~/.config/codecontainer/deploy.log`;
- `ship --status` (or `make ship-status`) reads that log.

The banner prints the running image commit, so "did the release land?" is also
answerable at a glance.

### Asking the council: the `council` skill

Some work wants more opinions rather than one strong one — launch copy, a plan,
a review, a trade-off call. Agents get a `council` skill for that: three fixed
seats, one per model family —

| Seat | Model |
| --- | --- |
| 1 | GLM 5.3 |
| 2 | DeepSeek V4.1 Flash |
| 3 | MiMo v2.6 Flash |

The members are free or near-free, so a long loop costs pennies and there is no
spend cap. A round is one review per seat: each scores the work out of 10 with
the findings behind it. The agent fixes what is real, then asks for a fresh
review. The loop stops when every member scores 9/10 or better, or two rounds
in a row bring no improvement — a plateau is reported honestly, not rounded up.

Members run as subagents on this agent's own provider, and review members are
read-only. The bench is fixed on purpose: three seats are three opinions, not
three checkpoints of one model. `send-it` requires a council pass before the
commit; `prep-it` runs the same preparation and stops for your review.

The `council` CLI (`council roster`, `council run ...`) is still installed and
works, but the skill no longer drives it: it discovers its own roster and
applies its own (now optional) cost guard, so a CLI run is not the same bench a
council review uses.

The bench is cheap, so agreement is a weak signal: good for finding flaws, not
for certifying quality. That caveat is in the skill.

## Pairing a device

**The container prints a ready-to-use link on every start.** It's in the logs:

```bash
docker compose logs code | sed -n '/PAIRING LINK/,/====$/p'
```

You'll get a `http://<PUBLIC_HOST>:3773/pair#token=...` link **and a QR code**.
Open the link on your laptop, or scan the QR with your phone. No commands.

The token is minted fresh on every boot and is not time-limited — T3 has no
"never" TTL, so it is issued for 10 years. Unused links minted by earlier boots
are revoked automatically, so exactly one valid link exists at a time. Paired
devices are unaffected.

Knobs (all optional): `AUTO_PAIR=0` to disable, `PAIR_TTL=30d` to change the
lifetime, `PAIR_LABEL=name` to change the label.

Mint one on demand instead:

```bash
docker compose exec -T code pair 30d phone      # TTL, label
```

**Do not use the pairing URL that T3 Code prints at startup.** It contains the
container's *internal* address (`http://172.17.0.2:3773`), which nothing on your
network can reach, and its token expires after 5 minutes. The automatic link
above is bound to `PUBLIC_HOST` instead, so both the link and its QR work.

The link is a credential: whoever holds it can operate the agents. Treat it
like a password, and use a short TTL for anything you don't control.

Manage issued tokens from inside the container:

```bash
docker compose exec code t3 auth pairing list
docker compose exec code t3 auth pairing revoke <id>
```

### Phones and HTTPS

The hosted client at `app.t3.codes` is served over HTTPS, and browsers refuse to
let an HTTPS page talk to a plain-HTTP backend. Two options:

- Browse straight to `http://<tailscale-ip>:3773` over the tailnet — works today.
- Terminate TLS on the host, e.g.
  `tailscale serve --bg --https=443 http://<tailscale-ip>:3773`, then use the
  resulting MagicDNS HTTPS URL.

`t3 serve --tailscale-serve` will **not** work here: there is deliberately no
Tailscale inside the container.

### Pairings survive restarts

Pairing state lives in `/root/.t3code` (named volume or bind mount depending on
your compose), so paired devices survive restarts, container recreation and image
rebuilds.

**Never run `docker compose down -v`.** That deletes the volumes and every
pairing with them. Plain `down`, `up`, `restart` and `make up` are all safe.

## VS Code over SSH

"Open in VS Code" in T3 Code builds
`vscode://vscode-remote/ssh-remote+<host><path>` — no port, no path translation.
It works only when the environment itself is SSH-reachable under the host T3
knows, because the path it sends is the container path (`/root/Projects/...`).

**Container side.** Put your public key in `<secrets>/authorized_keys`, start the
container, and the entrypoint starts a key-only sshd on 22. Host keys live in
`/root/.config/ssh`, so rebuilds keep the same fingerprint. Turn it off with
`ENABLE_SSH=0`.

**Reaching it.** Publish `2222:22` (as `compose.example.yaml` does), or give the
container its own LAN IP with ipvlan and use 22 directly. Either way the *name*
must resolve to the container — not to the NAS host, which also has an sshd.

**Laptop.** The alias is what hides the port from T3, because the URI carries
none:

```sshconfig
Host codecontainer
  HostName 192.168.0.25     # EDIT: the container's LAN address
  User root
  Port 22                   # 2222 if you publish 22 instead
  IdentityFile ~/.ssh/id_ed25519
  IdentitiesOnly yes
```

Check it before involving T3:

```bash
ssh codecontainer 'hostname; opencode --version'
```

**T3.** Settings → Connections → Add environment → SSH, host `codecontainer` (or
the address). T3 opens the port forward and the editor handoff then uses that
same host.

To keep your existing paired environment instead, add this name as a *route*
(**Add route**): pairing the same machine over another address adds a route
rather than a second machine.

Watch the first connect. T3 "starts or reuses a server" over SSH; this container
already runs one as PID 1, which its docs say is left alone. If you instead end
up with a second environment whose threads are empty, that's the cause, and the
route approach above is the fallback.

VS Code's remote server lives in `~/.vscode-server`, symlinked here to
`/root/.local/vscode-server` so a rebuild doesn't re-download it.

## What's inside

Ubuntu 26.04 LTS. Roughly 14 GB unpacked (~6 GB of it the Intel oneAPI
SYCL toolchain, so a SYCL engine can be built on the B580 in-image). The
fast-moving toolchains and LSPs are not in the image; they are provisioned into
the persistent `/mise` and `~/.local` bind mounts on first boot.

| Area        | Included                                                              |
| ----------- | --------------------------------------------------------------------- |
| Agents      | T3 Code (stable by default; **installs persistently into `~/.local` on first boot**, runtime downloaded on first serve); **OpenCode 2 installs on first boot** (see above); Playwright (Chromium + Firefox, baked) |
| Remote edit | `openssh-server` for VS Code Remote-SSH and T3 SSH environments — key-only, and it does not start until a public key is present |
| Languages   | Node 24 (container control plane), Python 3.14, Ruby, PHP 8.5, Elixir/Erlang, Lua 5.4, C/C++ (gcc 15, clang 21) |
| Via mise    | Provisioned into `/mise` synchronously on first boot: **Rust, Go**, gopls/goimports/dlv, rust-analyzer, uv, bun, deno, Typst, lua-language-server, and **Node JS tooling** — pnpm, yarn, TypeScript/tsc, tsx, ESLint, Prettier. Update with manual `mise up` (automatic boot upgrade is opt-in via `MISE_AUTO_UPGRADE=1`); any project can pin its own (`mise use go@1.24`, `.tool-versions`, …) |
| Build tools | make, CMake, Ninja, Meson, autotools, protobuf                        |
| Databases   | PostgreSQL 18, MariaDB 11, Redis 8, SQLite (run as processes)         |
| Docs/media  | Pandoc, TeX Live, ImageMagick, ffmpeg, Graphviz; Typst via mise       |
| Desktop/3D  | `desktop-mcp` per-session agent screens + `desktop` shared throwaway X session (Xvfb + openbox + x11vnc + noVNC in a Preview tab); `screens` CLI + token-gated `screens-view` picker; `doctor` self-check; `install-3d` installs/updates Blender, OrcaSlicer, OpenSCAD and FreeCAD into `~/.local/opt` (not baked in) |
| GPU video   | ffmpeg with vaapi/qsv/nvenc + PSNR/SSIM/XPSNR; `ffmpeg-vmaf` (libvmaf 3 built in-image) for perceptual scoring; `mediainfo`, `mkvtoolnix`, `vainfo`. Pass `/dev/dri` for hardware transcode. |
| GPU compute | Vulkan (`mesa-vulkan-drivers` + `vulkaninfo`) for llama.cpp and other GPU inference, and Intel's Level Zero / oneAPI stack (`libze1`, `libze-intel-gpu1`, `intel-opencl-icd`, `intel-ocloc`, DPC++ + oneMKL) so SYCL engines can be built and run. Source oneAPI with `. /opt/intel/oneapi/setvars.sh`; build for Battlemage with `-DSTRATA_SYCL_AOT=bmg-g21`. |
| Disc rips   | `discforge` — probe, interlace classification, encode, and an audit gate (VMAF/fps/tracks/interlace) for turning ARM rips into a Jellyfin library. See the `organize-rips` skill. |
| Build/push  | `buildah` — daemonless image builds and pushes. **No docker socket, ever.** Needs `security_opt: seccomp=unconfined`. |
| LSPs        | clangd (baked); rust-analyzer, gopls, lua-language-server, typescript-language-server, pyright, bash/yaml/json/html/css/tailwind/dockerfile via mise on first boot |
| CLI         | git + delta, gh, ripgrep, fd, fzf, bat, jq, tmux, lazygit, cloc, hyperfine, tokei, shellcheck, shfmt; via mise: uv, bun, deno, pnpm, yarn, tsc, tsx; `council` (legacy cheap-review CLI; the skill drives the loop) |

Python is locked to venvs (`PIP_REQUIRE_VIRTUALENV=1`) — a bare `pip install`
fails on purpose. Use `uv venv` or `python3 -m venv`.

## Building the image

```bash
make build                        # locally, on the host (recommended)
docker compose build --build-arg NODE_MAJOR=24
ship                              # build and push with buildah, then deploy
```

There is no CI: the image is ~14 GB unpacked, so it is built and pushed with
`buildah` where it runs, not on a hosted runner. Fast-moving tooling no longer
bakes into the image (mise tools and T3/OpenCode install into bind-mounted
storage on first boot), which keeps the build smaller and faster.

If you pull from GHCR instead of building, the package is private by default —
`docker login ghcr.io` with a `read:packages` PAT, or make it public.

## Repository layout

```
Dockerfile                 the image (distro apt layer + oneAPI layer, each cleaned in place)
entrypoint.sh              clears scratch, seeds rules/skills, installs T3/OpenCode/mise tools, wires desktop MCP, starts services
compose.example.yaml       committed template  (copy to compose.yaml)
compose.yaml               YOUR config - gitignored, never committed
compose.host.yaml          optional host-networking override
Makefile                   thin wrappers over docker compose + scripts
config/AGENTS.md           the "where you are" rules seeded into every agent
config/mise.toml           system-wide mise tools, installed into /mise on first boot
config/gitconfig           system git defaults (identity, HTTPS cred helper)
config/{bashrc,zshrc}      shell setup
config/desktop/            system GTK/X11/openbox defaults + IBM Plex theme
config/screen-viewer/      screens-view web picker assets
bin/preview                list live dev servers as reachable URLs
bin/screens                per-session agent screens (daemon + CLI)
bin/desktop-mcp            stdio MCP server driving a session's private screen
bin/screens-view           web picker with noVNC links for live screens
bin/agent-shell.sh         BASH_ENV hook: per-session DISPLAY lookup
bin/doctor                 read-only self-check (no network/persistent state changes)
bin/desktop                shared throwaway virtual desktop (Xvfb + openbox + x11vnc + noVNC)
bin/install-3d             install/update Blender, OrcaSlicer, OpenSCAD, FreeCAD in ~/.local
bin/agent-notes            print the agent rules
bin/tooling                render the live toolchain into the agent rules
scripts/preflight.sh       host checks before deploying
scripts/no-ssh-egress.sh   block container -> tcp/22 (LAN + host)
scripts/scratch-sweep.sh   clear scratch while the container is stopped
bin/ship                   build and push with buildah, deploy via DockerDeploy
```

## Gotchas

- **Missing bind sources are created on the root filesystem.** On UnRaid `/` is a
  **RAM disk**. If the scratch dir doesn't exist, Docker creates it in RAM and a
  40 GB build eats memory instead of disk. `make preflight` fails hard on this —
  run it first.
- **Put scratch on a pool, not the array.** Array writes touch parity on every
  write.
- **`BIND_IP` must exist before the container starts**, or binding fails with
  `cannot assign requested address`. Tailscale coming up after Docker is a real
  risk at boot.
- **Agents install into `~/.local`,** so `npm ls -g` won't show the image's
  globally installed tools. Intentional: image tooling is in `/usr/local`,
  mise tooling in `/mise`, and npm-global/agent-installed tooling in `~/.local`.
  OpenCode and T3 Code are installed there (`~/.local/bin/opencode`,
  `~/.local/bin/t3`) on first boot so they persist across rebuilds; `~/.local/bin`
  is ahead of `/mise/shims` on PATH so a stale shim can never shadow them.
- **First boot is ordered and needs network.** The entrypoint runs a bounded
  synchronous `mise install` first (`MISE_SYNC_TIMEOUT` default 120s, TERM +
  15s kill-after, non-fatal), then installs OpenCode via npm into `~/.local`,
  then installs T3 Code via npm (staged/validated/rolled back; skipped when
  `T3_CHANNEL` is set), renders the agent-rules tooling block once, and only
  then starts sshd/OpenCode/T3. If the sync mise install fails or times out, it
  leaves `/tmp/codecontainer-mise-provisioning` (wiped on next start), startup
  continues, and a background retry runs with `MISE_INSTALL_TIMEOUT` default
  1800s (TERM + 30s kill-after). The marker is `pending` during retry, clears on
  sync/retry success, or becomes `failed` if the retry also fails; manual
  `mise install` does not remove it itself, and stale markers are cleared at
  startup before the install guards. While pending, `tooling` adds a progress
  note and `doctor` WARNs in progress; while failed, `tooling` adds remediation
  and `doctor` still compares configured mise tools against installed ones
  (PASS noting a stale failed marker when complete, WARN with missing tools and
  restart/remove-marker remediation otherwise). The
  first `t3 serve` also downloads the T3 runtime from GitHub into the persisted
  `/root/.t3code` mount, so offline first boot has no T3 runtime until network
  returns. Later boots are fast (already-installed mise tools are skipped;
  `latest` T3 keeps a matching stable install; mismatches are staged with
  rollback). `MISE_AUTO_INSTALL=0` skips sync install, background retry and
  upgrade. Automatic `mise up` is opt-in (`MISE_AUTO_UPGRADE=1`, default `0`)
  and can run in the background after startup including first boot (after any
  retry), with `MISE_UPGRADE_TIMEOUT` 900s plus 30s kill-after. The compose
  healthcheck uses `start_period: 1800s` for this provisioning window (bounded
  installs worst case ~1185s plus the first T3 runtime download).
- **Updating tools does not need a rebuild.** mise-managed tools (Go, Rust,
  gopls/dlv/goimports, rust-analyzer, uv, bun, deno, Typst, Lua/JS/TS LSPs and
  JS CLIs) update with `mise up` inside the container for all tools, or a
  backend-qualified key for one tool (`mise up aqua:astral-sh/uv`,
  `mise up npm:pnpm`, `mise up go:golang.org/x/tools/gopls`; `mise up uv` is a
  no-op). Automatic background upgrade on boot is opt-in
  (`MISE_AUTO_UPGRADE=1`, default `0`). T3 and OpenCode update with
  `npm install -g --prefix ~/.local <pkg>@latest` (OpenCode also via Settings →
  Providers). Rebuilds are only for the base image, apt packages/security
  updates, Node, Playwright + browsers, clangd, screens/X plumbing and helper
  scripts.
- **`AGENTS.md` tracks the image until you edit it.** Rules are re-seeded when
  a new image ships them, but a copy you edited is never clobbered. To take the
  image's version back, delete the file and restart. The generated toolchain
  block is refreshed in place either way.
- **`t3 update` is not the update path for the npm install.** It downloads a
  new runtime binary into `$T3CODE_HOME/runtime/versions/<version>` (on the
  persisted `/root/.t3code` mount) and repoints standalone launchers, but with
  the npm-global launcher it only prints the new runtime's path; the `t3`
  command stays on its npm package version after restart. Update durably with
  `npm install -g --prefix ~/.local t3@latest`, or set `T3_CHANNEL=latest`
  (the entrypoint runs `npx -y t3@latest`, slower to boot, no rebuild). T3's
  in-app server self-update is for standalone/boot-service installs and is not
  offered for this npm launcher.
- **`yq` is the Python/jq wrapper**, not mikefarah's Go build: `yq '.key' file`
  works, `yq e '.'` does not.
- **Output on a shared share is owned by `root`.** The container runs as root;
  with the default `UMASK=0000` new files are `666` and directories `777`, so a
  sibling container such as Krusader (`nobody:users`) can move them — deletion
  needs write permission on the *directory*, not the file. Files copied with
  modes preserved (`rsync -a`, `cp -a`, `tar`) and directories created before
  this change can still be `755 root:root`, which blocks moves: fix with
  `chown -R 99:100 <dir>`, then `find <dir> -type d -exec chmod 777 {} +` and
  `find <dir> -type f -exec chmod 666 {} +`. Set the modes explicitly: on the
  Unraid `shfs` handoff mount `chmod -R a+rwX` was observed to leave media files
  `777` (executable). Use `99`, not `nobody`: inside this image `nobody` is
  `65534`, Unraid's is `99`.
- **Ports 30000-30099 must be free** on the host if you publish them (bridged
  mode), and must not sit inside the Linux ephemeral range (32768-60999).
  With an own LAN address there is no range to reserve.

## License

MIT — see [LICENSE](LICENSE).
