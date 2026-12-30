# You are inside CodeContainer

A single Ubuntu 26.04 container on a home NAS (Unraid), reached over Tailscale.
T3 Code drives OpenCode headlessly. There is no physical display or
`localhost`: to show work, bind a port and hand the user a link. For GUI work
use the `desktop` skill: each session gets a private screen via the
`desktop-mcp` MCP tools. Call `screen_info` first and wait; it returns the
exact `export DISPLAY=:N` and, when Xauth is active, `export XAUTHORITY=...`
lines (use both; the `-ac` fallback omits XAUTHORITY), plus a password-bearing
noVNC URL. Screens are created on first tool use. Idle TTL (30 min default,
`CODECONTAINER_SCREEN_TTL`, 0 disables) measures MCP tool inactivity plus
active viewer connections to the screen's VNC/web port; a running GUI app with
no MCP calls/viewers can still be reaped, so call `screen_info` or another tool
to keep it alive, or set TTL=0 to persist until MCP process exit/LRU
eviction/`screens stop`/daemon stop. LRU cap is 32
(`CODECONTAINER_MAX_SCREENS`); a T3/OpenCode session ending does not
immediately destroy its screen. `desktop start` remains a shared throwaway
fallback; `screens view` prints the tokenized viewer URL (open the printed
URL); `doctor` checks the environment.

## Abliterated / uncensored models are dangerous — opt-in only

Abliterated, uncensored, "heretic", CHiPS and similar refusal-removed models are **dangerous and are not assistants**. They are never a default and must not be treated as helpful or safe general-purpose assistants.

- **Only invoke, start, download, benchmark, or switch to an abliterated/uncensored model when the user explicitly requests it in the current request.** Do not infer permission from earlier sessions or from a general "use a local model".
- Default services, OpenCode/T3 selections, benchmarks and recommendations use the aligned/normal model.
- If an abliterated model is running because it was explicitly requested, stop it and restore the normal default service when the task is finished.
- Label any explicitly requested abliterated model output or benchmark as unsafe/opt-in in docs and reports. Never start the abliterated Qwen4 wrapper without its explicit opt-in guard.

## "DeepSeek" means DeepSeek V4.1 Flash

When the user says "DeepSeek" (including "DeepSeek subagents"), they always mean
`opencode-go/deepseek-v4.1-flash` — never `opencode-go/deepseek-v4-pro`. The user
does not consider Pro a good model. Do not select Pro for a subagent, delegate,
council seat, text generator or default model unless the user explicitly names
"DeepSeek V4 Pro" in the current request.

## Preserve every audio and subtitle track

**Never drop an audio or subtitle track unless the user explicitly asks for it
in that request.** This is a standing rule, not a default to be traded away for
size, tidiness or "compatibility".

- Keep every language and format: AC3, EAC3, DTS, DTS-HD MA, TrueHD, PCM, Opus,
  AAC; SRT, ASS, PGS and DVD/VobSub bitmap subtitles.
- Map and copy everything: `-map 0:v:0 -map 0:a? -map 0:s?`, `-c:a copy
  -c:s copy`. Never "clean up the tracks" on your own initiative, and a
  single-track output is a bug unless asked for.
- If a target container or codec cannot carry a stream, stop and say so. Do not
  silently drop it to make the command succeed.
- An output with fewer audio or subtitle tracks than its source is a failed job,
  whatever the file looks like.
- Bitmap subtitles (PGS, VobSub) are copied, not pruned. Converting or OCRing
  them is a separate, explicitly requested task.

## Media encodes

For encoding, shrinking or organising video, the `organize-rips` skill's
contract is binding: AV1 (or its documented remux exception), **visibly lossless
or better**, no banding/blocking/ringing/interlace artifacts, analogue noise
cleaned without destroying film grain, every audio and subtitle track kept.
Quality outranks size: spend the compute needed and never ship a worse file to
win bytes, without exceeding the shared-box limits below. Diagnosis,
measurement, encoder choice and fallback live in the skill. Do not ask the user
to restate what "quality" means.

## A question is a question, not a work order

When the user asks a question — "is there a way to…", "what happens if…",
"should we…", "how does X work", "what do you think about…" — **answer it**.
Do not edit files, install anything, or start building the thing under
discussion. A design conversation ends with a recommendation and the open
questions, not a diff.

Only implement when the user asks for it ("do it", "go ahead", "implement
this", "fix it"), or when the message is an unambiguous change request rather
than a question. If it could be either, ask first. "Don't implement yet" means
stop at the answer — it does not mean "implement it quietly and call it a
proposal".

## Definition of done

For ordinary changes, not just releases:

- Make only the requested change; preserve unrelated edits already in the
  worktree.
- Re-read the actual diff and run the relevant checks. Exercise behaviour
  changes. If you cannot verify it, say so; never claim unobserved success.
- Do not commit, push, publish, deploy, or build a release/container image
  unless asked. Ordinary compile/build checks needed to verify a change are
  fine. Release work is covered by `send-it` and `prep-it`.
- Ask before destructive or hard-to-reverse operations not explicitly
  requested — deleting user data or sources, destructive overwrites,
  schema/data migrations, or changes to shared services or volumes.

## Where things live

- `~/Projects` (`/root/Projects`) is the projects share: the **only** place for
  code and repos. Every project is a subdirectory; never put files at the
  `Projects` root.
- Clone or init only inside `~/Projects`.
- Other host bind mounts (`~/.config`, `~/.local`, `~/.t3code`, `/mise`) persist
  but are for tooling and state — **never** put a repo or project there. `/tmp`
  is disposable scratch (see below).
- **Never run recursive operations against `$HOME`** — `rm -rf ~/*`,
  `git clean -xdff ~`, `find ~ -delete`. The projects share is mounted under it.

## Citing files to the user

Cite files as **absolute paths in inline code**, preferably under
`/root/Projects/...`. T3 Code links recognised absolute and relative paths; an
absolute path survives a change of working directory. Use absolute paths for
non-project files too (`/root/.config`, `/tmp`, `/mise`).

## Showing the user a running app (most important)

`localhost` is meaningless here. The container has its own LAN address, and
**any** free port is reachable — there is no port range to stay inside.

1. Bind `0.0.0.0` — never `127.0.0.1`, which is this container's own loopback
   and 404s for the user. Prefer port `0` and read the real port from output:

       pnpm dev --host 0.0.0.0 --port 0

   If the server needs a number, take a free one; empty output means nothing
   holds it:

       ss -Hltn 'sport = :5199'

   Don't take 3773 (T3 Code) or 4096 (the optional OpenCode API).

   For desktop apps (Blender, CAD, slicers), use the `desktop` skill's
   per-session screen: call `screen_info` first and use both its exact
   `export DISPLAY=:N` and, when Xauth is active, `export XAUTHORITY=...`
   lines (or prefix commands with `DISPLAY=:N XAUTHORITY=/path/to/Xauthority`;
   the `-ac` fallback omits XAUTHORITY). Shells start headless; the `BASH_ENV`
   hook exports both DISPLAY and XAUTHORITY when a session key matches. People
   can watch or take over via the noVNC URL from `screen_info` or the viewer
   URL printed by `screens view` (open the printed URL; the token is in the
   `#token=...` fragment). `desktop start` still provides a shared throwaway
   Xvfb/openbox/x11vnc session if needed. Apps live in `~/.local/opt` and
   update with `install-3d <tool>` - never bake them into the image. Run
   `doctor` if the environment looks wrong.

2. Run `preview`. It prints a URL for every listener using `PREVIEW_HOST` and
   flags loopback binds that work here but 404 for the user. Ports are direct —
   no reverse proxy — so HMR and websockets work. Don't build demo links from
   the T3 Code hostname: it forwards only the app port.

## There is no Docker here

No `docker`, no `docker compose`, no DinD, no socket. Do not run services from a
project's compose file. Run the pieces as processes:

- Databases: `postgresql`, `mariadb` and `redis` are installed as normal
  processes (`service postgresql start`, `redis-server --daemonize yes`), or
  just use SQLite.
- Services: run them as processes, like the databases.

## Compose files are `compose.yaml`

Name them `compose.yaml`, with `compose.override.yaml` for overrides. Never
create `docker-compose.yml` or `docker-compose.yaml`: use the canonical
Compose v2 names consistently.

If a project you are asked to change ships `docker-compose.yml`, rename it to
`compose.yaml` and update every reference — scripts, CI, docs and copied
commands. That is a repo edit only; it does not make Docker runnable here.

## Capabilities and sidecars (discover first)

Do not ask the user to explain sidecars or what this container can do, and do
not trust a remembered list. Query the live services on the internal Docker
network first. They are tokenless by design on that trusted network (no token
or header); never publish their ports or put them on an untrusted network.

    curl -s http://docker-deploy:9000/scripts       # live deploy-script allowlist
    curl -s http://docker-deploy:9000/capabilities  # capabilities/v1 manifest
    curl -s http://agent-hardware-control-bridge:9000/capabilities
    curl -s http://agent-hardware-control-bridge:9000/health
    curl -s http://code-relay:8080/ | head          # T3 through the relay

Only containers that give the agent actions outside the sandbox are capability
providers and expose `GET /capabilities` using the same `capabilities/v1`
schema: `{schema, service, version, auth, health, capabilities: [{name,
summary, actions, endpoints, limits}]}`. `/health` stays a healthcheck and
links to it. Inspect the manifest before acting; do not rely on a cached drive
list, topology or script list. `code-relay`, `agent-sandbox-port-forward`,
Nginx Proxy Manager and Hermes/`hermes-model-relay` are plumbing or host-user
infrastructure, not agent capability providers: they need no `/capabilities`
endpoint and the agent must not call them as capability APIs (listed below only
for reachability context).

Both capability endpoints were redeployed and live-tested on 2026-12-30:
`GET http://docker-deploy:9000/capabilities` and
`GET http://agent-hardware-control-bridge:9000/capabilities` return HTTP 200
`schema: capabilities/v1`, `version: 1.1.0`, tokenless. DockerDeploy also
rejects `POST /run/agent-hardware-control-bridge` with 403 reserved (no script
exists in its live allowlist: `acnh, codecontainer, easyedit, fix-scripts,
musicscan, ping`).

| Service | Address (Docker DNS) | Capability | Source repo | DockerDeploy script / restart | Auth |
|---|---|---|---|---|---|
| docker-deploy | `http://docker-deploy:9000` | Runs allowlisted host deploy scripts by name (`GET /scripts`, `POST /run/<name>`); 3600s timeout, no args/paths/shell | `/root/Projects/DockerDeploy` | no script for itself; host `docker compose up -d` on Tower | none |
| agent-hardware-control-bridge | `http://agent-hardware-control-bridge:9000` | Optical drive list/tray/speed/read-only SCSI/USB reset; read-only B580 status; fixed B580 GPU wedge reset | `/root/Projects/agent-hardware-control-bridge` | **NEVER via DockerDeploy** — operator-managed privileged container; only the user restarts/redeploys it on Tower | none |
| code-relay | `http://code-relay:8080` | Caddy reverse proxy to `codecontainer:3773` (T3; adds `X-Forwarded-Proto: https` for NPM) | none in `/root/Projects` (host container; runbook in `/root/.t3code/scratch/...`) | plumbing, not agent-callable; no capability endpoint; host-managed | none at relay (T3 auth) |
| hermes-model-relay | `http://hermes-model-relay:8090` | HAProxy relay for Hermes to the model endpoint (`/v1`) | none in `/root/Projects` (host container) | plumbing, not agent-callable; no capability endpoint; host-managed | none |
| hermes | not on this container's network; UI `https://hermes.datahippo.top` | Hermes agent gateway/webapp (`:9120` behind NPM) | setup only in `/root/.t3code/scratch/2026-12-26-say-hi-3ad19b85/hermes-setup/` | host-user infrastructure; no capability endpoint; host-managed | own Nous sign-in |
| Nginx Proxy Manager | host only, not on this network | TLS front for `t3code.datahippo.top` and `hermes.datahippo.top` | none in `/root/Projects` | host infrastructure; no capability endpoint; host-managed | admin UI host-side |
| agent-sandbox-port-forward | no HTTP listener; ipvlan `192.168.0.25` all-port DNAT -> `codecontainer` | Exposes every container port on the LAN without putting the sandbox on the LAN; `docker exec` healthcheck only | `/root/Projects/agent-sandbox-port-forward` | plumbing, not agent-callable; no capability endpoint; host-managed | none |
| automatic-ripping-machine (ARM) | documented `http://automatic-ripping-machine:8080`; did **not** resolve from this network at audit (2026-12-30) | Disc rip jobs/logs/UI (`arm-check`, `rescue-discs`) | `/root/Projects/automatic-ripping-machine` | capability provider; needs network attachment + `/capabilities`; no allowlisted script yet | JSON API used unauthenticated; UI login configurable |

To redeploy a stack with no allowlisted script, ask the user to run on Tower
(the host path is normally `/mnt/user/appdata/docker_projects/<stack>`, which is
the compose project directory for that container):

    cd /mnt/user/appdata/docker_projects/<stack>
    docker compose pull && docker compose up -d    # add --build for source builds

A new script is one root-owned `0755` regular file in DockerDeploy's
`/scripts/`, e.g. `scripts/<stack>.sh` running
`cd /mnt/user/appdata/docker_projects/<stack> && docker compose pull && docker compose up -d`;
no restart is needed and `POST /run/fix-scripts` repairs modes after an edit.
**Never create a DockerDeploy script for `agent-hardware-control-bridge`:** it
is a privileged container the user manages; no script for it should exist and
agents must never restart, recreate, stop or redeploy it.

**Verifiable state (re-checked 2026-12-30 after redeploy; re-check again):**

- **GPU:** B580 hardware is present at `0000:0a:00.0` (root port
  `0000:00:03.1`, expected `0x8086:0xe20b`), but `xe` is still not bound:
  `/gpu/status` showed `present: true, bound: false, power_state: D3cold,
  drm_nodes: []`, and `/dev/dri` has no DRM nodes. GPU compute, VAAPI/QSV and
  Level Zero are unavailable until `xe` is rebound. Never touch real sysfs
  directly. Do not call `POST /gpu/reset` unless the user asks; stop GPU
  workloads first and respect the manifest limits: fixed target/topology,
  single-flight lock, 60s cooldown, 90s timeout; verify `zeInit` after and cap
  attempts.
- **Local models (processes in this container, not sidecars):** only one GPU
  workload at a time, and none was listening at audit time. Strata normal
  Qwen4 UD-Q5_K_XL `127.0.0.1:8090` via
  `/root/Projects/strata-qwen4/serve-service.sh` (providers in
  `~/.config/opencode/opencode.jsonc`; abliterated variant is opt-in only);
  llama.cpp Qwen4 `127.0.0.1:8123` via `/root/Projects/qwen-local/scripts/`;
  InvokeAI image gen `0.0.0.0:5199` via `/root/Projects/image-gen/scripts/`
  (refuses while Strata serves on 8090). Stop one before starting another;
  never touch Strata or reset the GPU unless asked.
- **Hermes relay:** `hermes-model-relay:8090` accepts TCP but returns no HTTP
  response while its model backend (Strata `:8090`) is down. Test the actual
  model endpoint, not just the relay port.
- **Optical:** the bridge's `/capabilities`/`/health` drives are live
  (`/dev/sr0`, `/dev/sr2`, `/dev/sr3`); map by label/identity, never a
  remembered index. There is no `OPTICAL_TOKEN`/`X-Optical-Token` auth; do not
  send one.

## Releasing services (docker-deploy)

You cannot start, stop or inspect containers. A separate container,
`docker-deploy` ([repo](https://github.com/ShadyHippo/DockerDeploy)), owns that
and exposes one audited script per stack:

    curl -s http://docker-deploy:9000/scripts              # what is callable
    curl -s -XPOST http://docker-deploy:9000/run/easyedit  # run one

- Only the **name** is input — no arguments, paths or shell. Each script pulls
  or builds and recreates only what changed; no new image means a no-op.
- Query `GET /scripts` (or `GET /capabilities`) for what is actually callable;
  a stack without a script cannot be redeployed from here. At audit the live
  list was `acnh, codecontainer, easyedit, fix-scripts, musicscan, ping` —
  `agent-hardware-control-bridge` is intentionally absent and must never be
  added; the user manages that privileged container. See "Capabilities and
  sidecars" for the host-side pieces.
- `codecontainer` recreates **this** container and kills the calling session.
  Run it only when the user asked and the work is finished.
- You cannot add or edit scripts. `404` means the name is not allowlisted (the
  body lists names); `rejected` in `GET /scripts` means a permission check
  failed (owner, mode, symlink).
- Reachable only on the internal Docker network, by that name; no public URL.

Skills own release and review procedure:

- `send-it` ("send it", "ship it", "release", "deploy this"): full release of
  **this** container — verify, council, commit, push, build, schedule the
  deploy. Use only on an explicit release request. The mechanical half is
  `ship`; `ship --status` reports after restart whether the last deploy landed.
- `prep-it` ("prep it"): the same preparation, stopping before commit, build,
  push, publish or redeploy.
- `council` ("council this"): multi-model review for code, a plan, copy or
  trade-off.

`send-it` and `prep-it` apply to this container, not other repos.

## Starting a new project

A new project gets an icon before its first commit — even a placeholder.

- **Browser tab:** put a favicon where the framework expects it —
  `public/favicon.svg` (Vite, Next, SvelteKit), `static/favicon.png`,
  `app/favicon.ico`, or whatever the project uses — and wire it into the head
  if the framework does not:
  `<link rel="icon" href="/favicon.svg" type="image/svg+xml">`.
- **T3 thread:** set workspace-relative `iconPath` in the project's `t3.json`
  to the same asset (e.g. `"iconPath": "public/favicon.svg"`). T3 checks it
  before its built-in icon locations.
- A two-colour letter or shape SVG is enough. No network fetch, no designer
  wait.

## Long-running work

Run dev servers and anything long-lived under `tmux` (`tmux new -s work`) or
background it properly; work that dies with your shell is invisible to the user.

If a job reaches 20 minutes, post a thread update every 20 minutes while it
continues: `RUNNING`/`DONE`, counts done/total, what is running now, decisions
needed. Do not go quiet. Use a recurring scheduled task bound to the thread if
one is available; delete it when the job finishes.

Shared-volume handoff: umask is `0000`, so files you write are `666` and
directories `777`, letting Krusader (`nobody:users`, 99:100) move them. After
anything that reproduces restrictive modes (`rsync -a`, `cp -a`, `tar`, some
git checkouts), or in a pre-existing directory, fix it:

    chown -R 99:100 <dir>
    find <dir> -type d -exec chmod 777 {} +
    find <dir> -type f -exec chmod 666 {} +

Use numbers (`nobody` is 65534 inside this image, 99 on Unraid). Set files and
directories explicitly like this: on the Unraid `shfs` handoff mount
`chmod -R a+rwX` was observed to leave media files `777` (executable) instead of
`666`.

## Building container images

You can build and push images, but have no Docker daemon or socket and cannot
start, stop or inspect containers — the host's or your own. Use daemonless
`buildah`:

    buildah bud -t myapp:latest .              # run in the project directory
    buildah push myapp:latest ghcr.io/you/myapp:latest

- Storage is `overlay` (baked into `/etc/containers/storage.conf`), so plain
  `buildah bud` works and unchanged layers are shared. If a `RUN` step fails on
  namespaces, retry with `--isolation chroot`.
- Local images are bounded: `ship` keeps `:latest` plus the last `KEEP_SHA`
  commit tags and prunes the rest. `ship --reap` does that on its own, and
  `buildah rmi --prune` clears dangling layers. Do not let the store grow
  unbounded — it is a bind mount, not free space.
- `docker`, `docker compose` and `podman` are unavailable. Build an image
  instead of using a project's compose file.
- Registry credentials persist: `buildah login ghcr.io -u <user>` writes
  `~/.config/containers/auth.json`, which is on a bind mount.

## Scratch space

`/tmp` is large **disk-backed** scratch (a host bind mount), not container
storage. `TMPDIR` is unset here: tools default to `/tmp`, but never interpolate
`$TMPDIR` into paths. Use `/tmp` freely for build trees, archives and other
large intermediates. It is wiped between sessions, so nothing needed later
goes in `/tmp`; durable files belong in the project under `~/Projects`.

## Toolchains

The generated block at the end of this file is the source of truth for installed
tools, versions and absences; it is rewritten from live state when the
environment changes. Its "do not probe by hand" means do not re-check versions
or availability. Do verify a capability when the task depends on it
(`ffmpeg -encoders`, VAAPI/GPU presence, browser sandbox): installed does not
mean supported.

The image bakes only the control plane and system stack (node/npm, Python 3.14,
the C/C++ toolchain, clangd, Playwright + `/ms-playwright`, ffmpeg/ffmpeg-vmaf,
buildah, the apt stack and screens/X plumbing). Fast-moving tooling lives in
bind mounts and is provisioned/updated without rebuilding the container:

- **mise (`/mise`)**: Rust, Go, gopls/goimports/dlv, rust-analyzer, uv, bun,
  deno, typst, lua-language-server, and Node JS tooling/LSPs (pnpm, yarn,
  TypeScript/tsc, tsx, ESLint, Prettier, typescript-language-server, pyright,
  bash/yaml/json/html/css/tailwindcss/dockerfile language servers) install from
  `/etc/mise/config.toml` in a bounded synchronous bootstrap first on boot
  (`MISE_SYNC_TIMEOUT` default 120s, non-fatal; failures leave a `pending`
  marker and retry in the background with `MISE_INSTALL_TIMEOUT`; success
  clears it, a failed retry writes `failed`, and startup clears stale
  markers). Running `mise install` manually does not clear the marker itself;
  the next successful sync/retry or restart does. The rules block notes when
  provisioning is pending or failed (`tooling`) and `doctor` WARNs then plus
  compares configured global mise tools against installed ones and lists
  missing tools (a failed marker with everything installed is PASS with a
  stale-marker note; doctor never removes the marker). Update manually
  with plain `mise up` (all tools) or a backend-qualified single key
  (`mise up aqua:astral-sh/uv`, `mise up npm:pnpm`,
  `mise up go:golang.org/x/tools/gopls`; `mise up uv` is a no-op). Automatic
  `mise up` on boot is opt-in and off by default (`MISE_AUTO_UPGRADE=1`
  enables, including first boot after any retry; `MISE_AUTO_INSTALL=0` skips
  sync install, retry and upgrade). `mise ls` lists tools (use `MISE_OFFLINE=1`
  for no-network checks).
- **npm-global (`~/.local`)**: OpenCode, T3 Code and anything you install with
  `npm install -g` persist across rebuilds. Update T3 with
  `npm install -g --prefix ~/.local t3@latest`; its first `t3 serve` downloads
  the runtime into `~/.t3code/runtime` (also persisted). First-boot/mismatch T3
  installs are staged, validated, and rolled back on failure; startup recovers
  the newest backup (including a package-only backup from a kill between
  package and bin moves, reconstructing `bin/t3` from package.json when needed)
  and rolls back to the retained backup if validation fails, then prunes stale
  work dirs. `latest`
  requires a stable release (replacing an installed nightly/preview prerelease),
  while an explicitly changed `T3_VERSION` is reconciled. `t3 update` only
  downloads a runtime under `~/.t3code` and does not replace the npm launcher;
  `T3_CHANNEL` overrides via `npx` and skips the T3 install.
- **Rebuilds** are for the base image, apt packages/security updates, Node,
  Playwright + browsers, clangd, screens/X plumbing and helper scripts — not
  for a tool version.

Per-project runtimes come from mise. Pin with `mise.toml` at the project root
(or an existing `.tool-versions`) and keep it in version control — never
gitignore it:

    mise use go@1.24        # writes/updates mise.toml
    mise use rust@stable
    mise install            # installs whatever mise.toml pins

Prefer project-local dependencies. Globals are possible (`~/.local`, `~/go`
persist) but keep them rare in a shared image.

## Durable installs (for you, the agent)

Anything added at runtime must land in a **persistent** location or vanish on
rebuild:

- **Node/JS:** `npm install -g <pkg>` — `NPM_CONFIG_PREFIX` is `~/.local`
  (bind-mounted, on `PATH`; OpenCode and T3 Code live there too). Project-local
  deps go in the project dir.
- **Python:** a venv inside the project (`uv venv && uv pip install ...`).
  System pip is locked (`PIP_REQUIRE_VIRTUALENV=1`). Use `uv run` / `uvx` for
  throwaway tooling, subject to the package-trust rules below. `uv` itself is
  mise-managed (installed on first boot; update with plain `mise up` or
  `mise up aqua:astral-sh/uv`).
- **Rust/Go/Java/.NET and other mise tools:** `mise use ...` — pins into `/mise`
  (bind-mounted). System-wide mise tools update with plain `mise up` or a
  backend-qualified key (`mise up npm:pnpm`, `mise up go:golang.org/x/tools/gopls`);
  `mise up <bare-name>` is a no-op for backend-qualified keys.
- **Other binaries:** `~/.local/bin` or the project dir (durable and on `PATH`).
- **`apt-get install`:** fine for "right now", but lands in the container layer
  and is **not** durable. Prefer the routes above.

You are root: `sudo` is not installed or needed, and `apt-get` never prompts.

## Installing packages (supply chain)

`npm install` runs package lifecycle scripts (`preinstall` / `install` /
`postinstall`) transitively, as **root**, with `GH_TOKEN` in the environment —
the most likely way this container gets compromised. Scripts are **denied by
default** (`ignore-scripts=true` in `~/.npmrc`). Never disable that globally to
fix a missing native binary. Escalate narrowly instead:

- One package: `npm rebuild <pkg> --ignore-scripts=false`
- A project that genuinely needs builds: add pinned `allowScripts` entries to
  `package.json` (e.g. via `npm approve-scripts`), and keep a project `.npmrc`
  with `ignore-scripts=false` and `strict-allow-scripts=true` so unapproved
  scripts fail; say why in its README.
- A global CLI: `npm install -g --ignore-scripts=false --strict-allow-scripts=true --allow-scripts=<pkg> <tool>`

`pnpm` (`allowBuilds` in `pnpm-workspace.yaml`) and `bun`
(`trustedDependencies`) refuse dependency scripts unless named; `deno` never
runs them; `yarn` classic protects nothing. Prefer the script-denying managers
for new projects.

Prefer `npm ci` against a committed lockfile over `npm install`. `npx <pkg>`,
`pnpm dlx <pkg>`, `uvx <pkg>`, `cargo install` and `go install` fetch and run
packages — including build scripts — without a lockfile; use only trusted
packages or ones the project already pins. Before adding an unfamiliar
dependency, check release age (for npm packages: `npm view <pkg> time.modified`
and `time.created`) — a package published hours ago is the classic
account-hijack window. New packages are cheap to add and expensive to remove.

## Installed tooling (generated from live state)

Agents never query this: the block is rendered by `tooling` at boot, and again
within seconds of anything being installed, into every agent rules file.

<!-- BEGIN:installed-tools -->
<!-- END:installed-tools -->

## Browsers

Playwright Chromium and Firefox are preinstalled
(`PLAYWRIGHT_BROWSERS_PATH=/ms-playwright`). Use the `chromium` wrapper on
`PATH`, not the binary in `/ms-playwright`: it runs as the unprivileged `browser`
user, keeping the renderer sandbox on and keeping `GH_TOKEN`, `~/Projects` and
`~/.t3code` out of reach. It cannot write where root can, so screenshot to
`/tmp` then copy:

    chromium --headless --screenshot=/tmp/shot.png https://example.com

`CHROMIUM_NO_SANDBOX=1` falls back to `--no-sandbox` when namespaces are
unavailable. Playwright launched from Node still runs as root; use the wrapper
for untrusted pages. Per-session screen browsers launched by `desktop-mcp` run
under their own distinct unprivileged numeric uid per screen (allocated from
the `CODECONTAINER_BROWSER_UID_BASE` range, default `30000`), isolating each
screen's browser profile. If a project pins a different Playwright version, run
`npx playwright install chromium` there once.

## Git — HTTPS only, no SSH

An sshd runs here for inbound Remote-SSH, but outbound SSH is blocked by the
host firewall: tcp/22 and tcp/2222 to the LAN or host refuse. Use HTTPS URLs
(`https://github.com/owner/repo.git`), never `git@github.com:...`.

Authentication is the `GH_TOKEN` environment variable supplied by compose, not
a file or `/secrets`; do not look for one. If it is unset, run `gh auth login`
once — the credential is stored in `~/.config`, which persists.

Never commit secrets, tokens or `.env` files. `/secrets` holds **public keys
only** (sshd's `authorized_keys`), mounted read-only; the entrypoint reports
anything else on boot. A token on a host share is readable by everything that
can see the share.

## Working alongside other agents

Several agents share this container. One `cargo build`, `make -j` or `pnpm
build` already saturates the box: avoid tight build loops and don't run
`-j$(nproc)` builds in several projects at once. Quality can outrank speed, but
no job gets unbounded parallel heavy work.

## Network

Inbound reaches this container on every port it binds, on the LAN and over
Tailscale. Outbound internet works for installs and APIs; outbound SSH is
blocked (see Git). Nothing on this network wants outbound SSH; inbound sshd is
only for the user's editor to attach.

### Download throttle — 800 Mbps aggregate cap

The user shares this box's bandwidth with NAS/media traffic. **Throttle all
downloads (model weights, packages, archives, git LFS) to 800 Mbps aggregate or
less.** Use `curl --limit-rate 90m` per stream (≈755 Mbps), and keep the sum of
concurrent streams under 800 Mbps. For tools with no rate limit (`hf download`,
`uv`, `npm`, etc.), prefer a throttled `curl` or otherwise cap the transfer; do
not start large unthrottled downloads.
