---
name: desktop
description: Use a screen or the throwaway virtual desktop (Blender, FreeCAD, OpenSCAD, slicers) with a real pointer and live visual feedback, or install/update those apps without a container rebuild. Each agent session gets a private screen via desktop-mcp tools (the default for visible GUI/browser work); use headless Chrome/Playwright for tests. Use for GUI-only work, 3D modeling, CAD, 3D printing, preparing STL/3MF files, or whenever a task needs an app window on screen rather than a headless CLI.
---

# Screens, virtual desktop and 3D apps

The container has no physical display. There are two ways to get one:

- **Per-session screens (default):** `desktop-mcp` gives each agent session a
  private X display (`:100+n`, Xvfb 1440x900 + openbox + x11vnc + noVNC, with a
  per-space Xauthority cookie unless Xauth falls back to `-ac`; the screen
  browser launched by `open_url` runs under a distinct unprivileged numeric uid
  per screen for cross-space isolation). It is wired into OpenCode as the
  `desktop` local MCP server; tools may appear prefixed as `desktop_<tool>`
  (for example `desktop_screen_info`) or grouped under the desktop server in
  Code Mode.
- **Shared throwaway desktop (manual fallback):** `desktop` starts a named
  session you can open in a Preview tab and drive with the Preview tools. Still
  available for manual or shared sessions when you are not using MCP.

**Lifecycle.** A screen is created only by a `desktop-mcp` tool call. OpenCode
shares one MCP process across sessions, so a T3/OpenCode session ending does
**not** immediately destroy its screen. Idle TTL (30 min default,
`CODECONTAINER_SCREEN_TTL` seconds, `0` disables idle expiry) measures MCP tool
inactivity plus active viewer connections to the screen's VNC/web port. A
screen with a running GUI app but no MCP tool calls or viewers is still idle
and can be reaped after TTL — call `screen_info` (or any desktop tool) to
refresh it, or set `CODECONTAINER_SCREEN_TTL=0`. Other teardown paths: LRU
eviction beyond 32 live sessions (`CODECONTAINER_MAX_SCREENS`), MCP process
exit, daemon stop, and `screens stop <n>`. With `TTL=0` screens persist until
MCP process exit, LRU eviction, manual `screens stop <n>`, or daemon stop.
Tool replies note when a screen is new, reclaimed or evicted.

Shells start headless. The hook `/etc/codecontainer/agent-shell.sh` (installed
as `BASH_ENV`) is sourced by non-interactive bash only. It finds the session
key in order — `CODECONTAINER_SESSION_KEY`, `OPENCODE_SESSION_ID`,
`CLAUDE_CODE_SESSION_ID`, `CODEX_THREAD_ID`, `T3_THREAD_ID` (with
`CODECONTAINER_AGENT` picking the inner agent when nested) — and, once a
screen exists for that key in `/tmp/codecontainer-screens/by-key/`, exports
both its `DISPLAY` and, when Xauth is active, its `XAUTHORITY`
(`spaces/<n>/Xauthority`). OpenCode sends the session ID in each MCP call
(`_meta["ai.opencode/sessionID"]`), so the screen key normally matches the
shell's `OPENCODE_SESSION_ID`. If the MCP process and shell have no matching
session key, the hook leaves `$DISPLAY`/`$XAUTHORITY` unset: that is expected.
`screen_info` returns the exact `export DISPLAY=:N` and — when Xauth is active
— `export XAUTHORITY=...` lines; run both (or prefix commands with
`DISPLAY=:N XAUTHORITY=/path/to/Xauthority`) as the reliable path. If Xauth is
unavailable the daemon falls back to unauthenticated `Xvfb -ac`, logs a
warning, and the reply omits `XAUTHORITY` (only `DISPLAY` is needed; degraded;
see `doctor`).

`CODECONTAINER_DISPLAY` overrides `DISPLAY` for the shell hook only — useful to
point shell commands at a shared display such as a `desktop start` session. It
does **not** retarget `desktop-mcp`, which always uses the per-session screens
daemon, and it does not supply `XAUTHORITY` (use the screen's own export lines
for an Xauth-protected display). `CODECONTAINER_SCREEN` is the hook's guard so
`env -u DISPLAY` sticks. Headless tests do not need a screen: use headless
Chrome/Playwright (preinstalled under `/ms-playwright`; the unprivileged
`chromium` wrapper is on PATH), and `env -u DISPLAY <command>` if a display was
inherited. Use a screen only for a visible app, real window inspection, or a
human login/takeover.

## Per-session screen workflow

1. Call `screen_info` first (in OpenCode: `desktop_screen_info`). Wait for the
   reply; the daemon creates your private screen on this first tool call. The
   reply includes the exact `export DISPLAY=:N` and (when Xauth is active)
   `export XAUTHORITY=...` lines, plus a password-bearing noVNC URL for a
   person to watch or take over; the `-ac` fallback omits `XAUTHORITY`. Check
   `echo "$DISPLAY"` and `echo "$XAUTHORITY"` in the next shell; if they differ
   or are empty, run both export lines or prefix the app with
   `DISPLAY=:N XAUTHORITY=...`.
2. Start the app with `launch` (or `setsid -f` from a shell for an app that must
   outlive the shell command), or open a page with `open_url`.
3. Inspect and drive with `screenshot`, `windows`, `click`, `move`, `drag`,
   `type_text`, `key`, `scroll`. Screenshot again after each action. At a login
   page, ask your user to sign in on your screen using the noVNC URL from
   `screen_info`, not in chat.
4. Use `wait` for loading or animations. Screens outlive the session turn:
   idle TTL measures MCP tool inactivity plus active viewer connections
   (default 30 min; `0` disables), and teardown also happens on max-session
   LRU eviction, MCP process exit, daemon stop, or manual removal — ending a
   T3/OpenCode session does not immediately destroy the shared MCP process's
   screen. A running GUI app alone does not keep a screen alive: call
   `screen_info` or another desktop tool to refresh it, or set
   `CODECONTAINER_SCREEN_TTL=0`. Tool replies carry notices when a screen was
   recreated or evicted. Stop a screen you no longer need or one that is stuck
   with `screens stop <n>` (`screens stop --all` stops every screen).

`desktop-mcp` tools: `screen_info`, `screenshot`, `click`, `move`, `drag`,
`type_text`, `key`, `scroll`, `windows`, `open_url`, `launch`, `wait`.

### Registration

OpenCode registration is automatic: `entrypoint.sh` ensures
`mcp.servers.desktop` is `{ "type": "local", "command":
["/usr/local/bin/desktop-mcp"] }` in `~/.config/opencode/opencode.jsonc` (or
`opencode.json`) through `opencode mcp add`, and never overwrites an existing
desktop entry. Empty or comment-only config files are treated as empty and
wired; invalid non-empty config is left untouched with a warning. Check the
connection with `opencode mcp list` or `/mcps`. Manual add (preserves
unrelated config and comments):

```bash
opencode mcp add desktop --global -- /usr/local/bin/desktop-mcp
```

Other harnesses (not installed in this image): Claude Code —
`claude mcp add --scope user desktop -- /usr/local/bin/desktop-mcp`; Codex —
add `[mcp_servers.desktop]` with `command = "/usr/local/bin/desktop-mcp"` to
`~/.codex/config.toml`.

## Screens CLI and viewer

State lives in `/tmp/codecontainer-screens` (override with
`CODECONTAINER_SCREENS_DIR`, mode 0700): `ctl.sock`, `by-key/<key>`,
`spaces.json`, per-screen runtime dirs. `CODECONTAINER_SCREEN_TTL` (seconds,
default 1800; `0` disables idle expiry) measures MCP tool inactivity plus
active viewer connections to the screen's VNC/web port;
`CODECONTAINER_MAX_SCREENS` (default 32) caps live screens with LRU eviction.
With `TTL=0` screens persist until MCP process exit, LRU eviction, manual
`screens stop <n>`, or daemon stop. Screen browsers get distinct managed
numeric uids/gids from `CODECONTAINER_BROWSER_UID_BASE` (default `30000`, 160
slots, valid base `1000..1999995904`); `doctor` checks for free slots.

```bash
screens list [--json]   # live screens: n, display, key, label, ports, noVNC URL, cwd
screens view [--port N] [--token TOKEN]  # run viewer (execs screens-view)
screens stop <n>        # stop one screen (use for stuck/owned screens)
screens stop --all      # stop every screen
screens daemon          # run the screens daemon in the foreground
screens --help
```

`desktop-mcp` is the only thing that creates screens; the `screens` CLI lists,
stops, views and runs the daemon. `screens list` auto-starts the daemon when
needed. `screens view` (or `screens-view [--port N] [--token TOKEN]` directly)
serves the picker on `0.0.0.0` and prints a reachable URL with the token in
the URL fragment (`http://host:port/#token=...`); the token can also come from
`CODECONTAINER_VIEW_TOKEN`. Run it in the background/tmux and open the
**printed URL** in a Preview tab (never localhost). The page and `/static/*`
are public and carry no secrets; the JS moves the fragment token into
`sessionStorage`, strips it from the address bar, and calls `/spaces.json` and
`/status.json` with `Authorization: Bearer <token>` (401 otherwise). There are
no cookies. Framing is allowed so the T3 Preview pane can embed the viewer.
Each screen's noVNC URL carries that screen's random per-space VNC password in
the URL fragment; treat the viewer token and noVNC URLs as secrets and stop
the viewer when done.

## Shared throwaway desktop (manual fallback)

`desktop start` (optional `--name NAME`, `--size 1600x1000`) starts
Xvfb + openbox + x11vnc + websockify and prints `URL=...` (an auto-connect
noVNC link with a random per-session password in the URL fragment) plus
`DISPLAY=:N`. Open the URL in a Preview tab. Run an app on that display with
`desktop run [--name NAME] -- blender --gpu-backend opengl model.blend`; use a
background/tmux shell for long-running apps. `desktop status` shows the session;
`desktop stop [--name NAME|--all]` tears it down. State lives in
`/tmp/codecontainer-desktop` and is wiped on container restart. Sessions are
plain HTTP with only the random password, so keep them short-lived: stop what
you started, then close the Preview tab. For shell commands on that shared
display, set `CODECONTAINER_DISPLAY=:N` (shell hook override only; the shared
desktop does not use Xauth; MCP tools still use per-session screens).

Rendered GL is software (Mesa llvmpipe): Workbench/solid viewports are usable;
Cycles/Eevee renders are slow. Blender 5.x defaults to its Vulkan backend and
fails to start on llvmpipe here (`Unable to parse built-ins`); launch it with
`--gpu-backend opengl`. Blender 4.5 LTS works without the flag.

Each click or drag is a round-trip: fine for menus, orbiting, numeric entry and
short drags, too slow for freehand sculpting. For scripted input inside the
session, `desktop run -- xdotool ...` and `xclip` are available. For precision,
type exact values or script the geometry (Blender Python, OpenSCAD, CadQuery in
a project `uv` venv) and use the viewport to verify.

## Apps: install or update without a rebuild

```
install-3d list
install-3d blender        # latest Blender release -> ~/.local/opt/blender-<ver>
install-3d orcaslicer     # latest stable OrcaSlicer AppImage
install-3d openscad       # latest published OpenSCAD AppImage (currently a prerelease)
install-3d freecad        # latest stable FreeCAD AppImage
```

Each writes `/root/.local/bin/<name>` (already first on PATH), extracts the
AppImage (no FUSE needed) and keeps the previous version for rollback. Do not
`apt-get install` GUI apps and do not add them to the image; the image ships
only the X/VNC plumbing. Run `install-3d <tool>` when a task needs a newer
version - never edit the image for that.

## Working on printable models

- Study high-resolution references first; make crops and orthographic boards,
  and compare renders from matching camera angles rather than from memory.
- Iterate in the live viewport at blockout, detail and joint stages. Inspect
  joints with a cutaway and move the part in the viewport: a ball floating in a
  hollow passes extents math and fails to print.
- Validate printability in a slicer (OrcaSlicer): slice it, inspect supports
  and the layer preview, and export G-code. Never claim "prints without
  supports" from a render alone.
- Finish with manifold/watertight/interference checks on the exported mesh
  (`trimesh`, `manifold3d`, `pymeshlab` in a project venv). Report clearly that
  a design is geometrically verified, not physically test-printed.

## Troubleshooting

Run `doctor` (or `doctor --json`) for read-only, grouped PASS/WARN/FAIL checks
of binaries (mise-provisioned tools only WARN when absent; Java is per-project),
mise (binary, writable `/mise` mountpoint, provisioning marker state, offline
expected-vs-installed tool completeness with missing tools listed; failed
marker still checks completeness and notes stale marker when complete),
screens (X tools, `xauth` and `-ac` fallback warnings,
state-dir ownership/mode, hardened `spaces.json` read, daemon ping, `BASH_ENV`
hook), MCP registration, browser (`setpriv`, legacy `browser` wrapper account,
per-space uid range from `CODECONTAINER_BROWSER_UID_BASE`), media/VMAF, GPU,
buildah, SSH, resources and environment; it exits non-zero only on FAIL. Check
`screens list [--json]`, `opencode mcp list` / `/mcps`, and `desktop status`.

If the desktop tools are missing, verify `mcp.servers.desktop` in
`~/.config/opencode/opencode.jsonc` and `/usr/local/bin/desktop-mcp --help`;
on a pre-rebuild container `opencode mcp list` may report the server failed
because the binary is only in the repo until the image is rebuilt. If
`$DISPLAY` or `$XAUTHORITY` is empty in a shell, call `screen_info` and run
both of its export lines; `Authorization required` / `BadAccess` means
`XAUTHORITY` is missing or from another screen. If `XAUTHORITY` is absent
because Xauth fell back to `-ac` (see `doctor`), only `DISPLAY` is needed. A
screen reaped after idle TTL gets recreated on the next tool call; set
`CODECONTAINER_SCREEN_TTL=0` to keep it. A screens daemon WARN from `doctor`
just means no screen has been started yet. If a screen has no free per-space
browser uid, set `CODECONTAINER_BROWSER_UID_BASE` to a valid conflict-free
range (default `30000`; see `doctor`). If the viewer returns 401, open the
exact printed URL (`#token=...`); API calls need `Authorization: Bearer
<token>` (token from `--token` or `CODECONTAINER_VIEW_TOKEN`).
